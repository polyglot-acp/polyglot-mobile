import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pda_secret_store.dart';
import 'pda_voice_models.dart';

/// Result summary from a sliding-window eviction or session orphan GC sweep.
@immutable
final class VoiceCacheEvictionResult {
  const VoiceCacheEvictionResult({
    this.evictedCount = 0,
    this.freedBytes = 0,
  });

  final int evictedCount;
  final int freedBytes;
}

/// Atomic JSON-indexed local voice asset metadata store with configurable
/// sliding-window LRU eviction, pin exemption, and session-delete orphan GC
/// (ADR 0013).
///
/// Audio files themselves live on disk under `media/voice/YYYY-MM/<sha>.m4a`
/// outside SQLite blobs. When LRU eviction frees disk space, the record
/// transitions to [VoiceStorageState.cold] while preserving `transcript`,
/// `durationMs`, and `waveformPeaks`.
final class PdaVoiceStore extends ChangeNotifier {
  PdaVoiceStore({
    Future<Directory> Function()? directoryProvider,
    DateTime Function()? clock,
    int maxBudgetBytes = kDefaultVoiceCacheMaxMb * 1024 * 1024,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationSupportDirectory,
       _clock = clock ?? DateTime.now,
       _maxBudgetBytes = maxBudgetBytes.clamp(1024, 1 << 30);

  static const String _indexFileName = 'pda_voice_index.json';
  static const int _schemaVersion = 1;

  final Future<Directory> Function() _directoryProvider;
  final DateTime Function() _clock;
  int _maxBudgetBytes;

  final Map<String, PdaVoiceRecord> _records = <String, PdaVoiceRecord>{};
  Future<void> _writeQueue = Future<void>.value();
  Future<void>? _loadFuture;
  int _writeSeq = 0;
  bool _loaded = false;
  bool _disposed = false;

  bool get loaded => _loaded;
  int get maxBudgetBytes => _maxBudgetBytes;

  List<PdaVoiceRecord> get allRecords =>
      List<PdaVoiceRecord>.unmodifiable(_records.values);

  int get hotFileCount => _records.values
      .where((r) => r.storageState == VoiceStorageState.hot && r.hasLocalAudio)
      .length;

  int get pinnedFileCount => _records.values
      .where(
        (r) => r.storageState == VoiceStorageState.pinned && r.hasLocalAudio,
      )
      .length;

  /// Total bytes occupied by local (`hot` + `pinned`) audio files tracked in
  /// the index.
  int get totalCachedBytes {
    final countedPaths = <String>{};
    var total = 0;
    for (final rec in _records.values) {
      if (!rec.hasLocalAudio) continue;
      final path = rec.localPath!;
      if (countedPaths.add(path)) {
        total += rec.byteSize;
      }
    }
    return total;
  }

  /// Total bytes occupied specifically by unpinned (`hot`) audio files.
  int get unpinnedCachedBytes {
    final pinnedPaths = <String>{
      for (final rec in _records.values)
        if (rec.isPinned && rec.hasLocalAudio) rec.localPath!,
    };
    final countedPaths = <String>{};
    var total = 0;
    for (final rec in _records.values) {
      if (rec.storageState != VoiceStorageState.hot || !rec.hasLocalAudio) {
        continue;
      }
      final path = rec.localPath!;
      if (!pinnedPaths.contains(path) && countedPaths.add(path)) {
        total += rec.byteSize;
      }
    }
    return total;
  }

  Future<File> _resolveIndexFile() async {
    final dir = await _directoryProvider();
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, _indexFileName));
  }

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    try {
      final file = await _resolveIndexFile();
      if (!file.existsSync()) {
        _loaded = true;
        return;
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        await backupCorruptJsonFile(file);
        _loaded = true;
        return;
      }
      final rawRecords = decoded['records'];
      var reconciled = false;
      if (rawRecords is List) {
        for (final item in rawRecords) {
          if (item is! Map<Object?, Object?>) continue;
          var rec = PdaVoiceRecord.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (rec.voiceId.isEmpty) continue;
          if (rec.hasLocalAudio && !File(rec.localPath!).existsSync()) {
            rec = rec.copyWith(
              clearLocalPath: true,
              storageState: VoiceStorageState.cold,
            );
            reconciled = true;
          }
          // Preserve any newer record upserted in memory while initial load was awaiting disk I/O.
          _records.putIfAbsent(rec.voiceId, () => rec);
        }
      }
      _loaded = true;
      if (reconciled) {
        await _persist();
      }
      _notifyIfAlive();
    } on FormatException {
      final file = await _resolveIndexFile();
      await backupCorruptJsonFile(file);
      _loaded = true;
    } catch (_) {
      _loaded = true;
    }
  }

  PdaVoiceRecord? findByVoiceId(String voiceId) {
    final clean = voiceId.trim();
    if (clean.isEmpty) return null;
    return _records[clean];
  }

  /// Resolves a voice record by exact local path, basename match, or embedded
  /// content hash prefix (so remote paths or workspace copies still resolve to
  /// local waveform/playback metadata).
  PdaVoiceRecord? findByAttachment({
    String? voiceId,
    String? path,
    String? displayName,
  }) {
    if (voiceId != null && voiceId.trim().isNotEmpty) {
      final direct = _records[voiceId.trim()];
      if (direct != null) return direct;
    }
    final cleanPath = path?.trim() ?? '';
    final cleanName = displayName?.trim() ?? '';
    final pathBase = cleanPath.isNotEmpty ? p.basename(cleanPath) : '';

    for (final rec in _records.values) {
      final recPath = rec.localPath?.trim() ?? '';
      if (cleanPath.isNotEmpty && recPath == cleanPath) return rec;
      if (pathBase.isNotEmpty &&
          recPath.isNotEmpty &&
          p.basename(recPath) == pathBase) {
        return rec;
      }
      if (cleanName.isNotEmpty &&
          (cleanName.contains(rec.voiceId) ||
              (recPath.isNotEmpty && cleanName == p.basename(recPath)))) {
        return rec;
      }
      if (pathBase.isNotEmpty && pathBase.contains(rec.voiceId)) {
        return rec;
      }
    }
    return null;
  }

  List<PdaVoiceRecord> recordsForSession(String sessionId) {
    final clean = sessionId.trim();
    if (clean.isEmpty) return const <PdaVoiceRecord>[];
    return _records.values
        .where((r) => r.sessionId == clean)
        .toList(growable: false);
  }

  /// Updates the sliding-window budget and immediately trims unpinned files if
  /// over budget.
  Future<VoiceCacheEvictionResult> setMaxBudgetBytes(int maxBytes) async {
    await load();
    _maxBudgetBytes = maxBytes.clamp(1024, 1 << 30);
    return enforceBudget();
  }

  /// Inserts or updates [record], persists atomically, and enforces the local
  /// sliding-window LRU budget.
  ///
  /// When [protectRecord] is `true` (default), [record] itself is never
  /// immediately self-evicted during its own upsert even if pinned clips
  /// already fill [maxBudgetBytes].
  Future<VoiceCacheEvictionResult> upsert(
    PdaVoiceRecord record, {
    bool protectRecord = true,
  }) async {
    if (record.voiceId.isEmpty) return const VoiceCacheEvictionResult();
    await load();
    _records[record.voiceId] = record;
    final eviction = await _evictOverBudgetLocked(
      maxBytes: _maxBudgetBytes,
      protectedVoiceId: protectRecord ? record.voiceId : null,
    );
    await _persist();
    _notifyIfAlive();
    return eviction;
  }

  /// Updates `lastPlayedAt` for LRU tracking when the user plays a voice clip.
  Future<void> recordPlayback(String voiceId) async {
    await load();
    final existing = _records[voiceId.trim()];
    if (existing == null) return;
    _records[existing.voiceId] = existing.copyWith(
      lastPlayedAt: _clock().toUtc(),
    );
    await _persist();
    _notifyIfAlive();
  }

  /// Toggles pin exemption for [voiceId]. Unpinning triggers a budget check.
  Future<PdaVoiceRecord?> togglePin(String voiceId) async {
    await load();
    final existing = _records[voiceId.trim()];
    if (existing == null) return null;
    if (existing.isCold) return existing;
    final nextState = existing.isPinned
        ? VoiceStorageState.hot
        : VoiceStorageState.pinned;
    final updated = existing.copyWith(storageState: nextState);
    _records[existing.voiceId] = updated;
    if (nextState == VoiceStorageState.hot) {
      await _evictOverBudgetLocked(maxBytes: _maxBudgetBytes);
    }
    await _persist();
    _notifyIfAlive();
    return _records[existing.voiceId];
  }

  /// Runs sliding-window LRU eviction on unpinned (`hot`) audio files until
  /// local cache usage fits within [maxBytes] (or no unpinned files remain).
  ///
  /// Preserves `transcript`, `durationMs`, and `waveformPeaks` on evicted
  /// records (transitioned to [VoiceStorageState.cold]).
  Future<VoiceCacheEvictionResult> enforceBudget({int? maxBytes}) async {
    await load();
    final budget = maxBytes ?? _maxBudgetBytes;
    final result = await _evictOverBudgetLocked(maxBytes: budget);
    if (result.evictedCount > 0) {
      await _persist();
      _notifyIfAlive();
    }
    return result;
  }

  Future<VoiceCacheEvictionResult> _evictOverBudgetLocked({
    required int maxBytes,
    String? protectedVoiceId,
  }) async {
    var currentBytes = totalCachedBytes;
    if (currentBytes <= maxBytes) {
      return const VoiceCacheEvictionResult();
    }

    final candidates = _records.values
        .where(
          (r) =>
              r.storageState == VoiceStorageState.hot &&
              r.hasLocalAudio &&
              (protectedVoiceId == null || r.voiceId != protectedVoiceId),
        )
        .toList()
      ..sort((a, b) {
        final byPlayed = a.lastPlayedAt.compareTo(b.lastPlayedAt);
        if (byPlayed != 0) return byPlayed;
        return a.createdAt.compareTo(b.createdAt);
      });

    var evictedCount = 0;
    var freedBytes = 0;

    for (final candidate in candidates) {
      if (currentBytes <= maxBytes) break;
      final path = candidate.localPath;
      _records[candidate.voiceId] = candidate.copyWith(
        clearLocalPath: true,
        storageState: VoiceStorageState.cold,
      );
      evictedCount++;
      if (path != null && path.isNotEmpty && !_isPathReferencedByAny(path)) {
        final deletedBytes = await _deleteFileQuietly(path, candidate.byteSize);
        freedBytes += deletedBytes;
        currentBytes = (currentBytes - deletedBytes).clamp(0, 1 << 30);
      }
    }

    return VoiceCacheEvictionResult(
      evictedCount: evictedCount,
      freedBytes: freedBytes,
    );
  }

  /// Deletes all voice metadata records owned by [sessionId] and garbage-
  /// collects any orphaned local audio files no longer referenced by other
  /// sessions.
  Future<VoiceCacheEvictionResult> deleteForSession(String sessionId) async {
    final clean = sessionId.trim();
    if (clean.isEmpty) return const VoiceCacheEvictionResult();
    await load();

    final toRemove = _records.values
        .where((r) => r.sessionId == clean)
        .toList(growable: false);
    if (toRemove.isEmpty) return const VoiceCacheEvictionResult();

    for (final rec in toRemove) {
      _records.remove(rec.voiceId);
    }

    var deletedCount = 0;
    var freedBytes = 0;
    final triedPaths = <String>{};
    for (final rec in toRemove) {
      final path = rec.localPath;
      if (path == null || path.isEmpty) continue;
      if (!triedPaths.add(path)) continue;
      if (_isPathReferencedByAny(path)) continue;
      freedBytes += await _deleteFileQuietly(path, rec.byteSize);
      deletedCount++;
    }

    await _persist();
    _notifyIfAlive();
    return VoiceCacheEvictionResult(
      evictedCount: deletedCount,
      freedBytes: freedBytes,
    );
  }

  bool _isPathReferencedByAny(String path) => _records.values.any(
    (r) => r.hasLocalAudio && r.localPath == path,
  );

  Future<int> _deleteFileQuietly(String path, int fallbackSize) async {
    try {
      final file = File(path);
      if (file.existsSync()) {
        final len = file.lengthSync();
        await file.delete();
        return len > 0 ? len : fallbackSize;
      }
    } catch (err) {
      debugPrint('[PdaVoiceStore] Failed deleting audio file $path: $err');
    }
    return fallbackSize;
  }

  Future<void> _persist() {
    final snapshot = _records.values.map((r) => r.toJson()).toList();
    final next = _writeQueue.then((_) => _writeAtomic(snapshot));
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writeAtomic(List<Map<String, Object?>> serializedRecords) async {
    final file = await _resolveIndexFile();
    final tmp = File('${file.path}.${++_writeSeq}.tmp');
    final payload = <String, Object?>{
      'version': _schemaVersion,
      'records': serializedRecords,
    };
    final encoded = const JsonEncoder.withIndent('  ').convert(payload);
    await tmp.writeAsString(encoded, flush: true);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      if (file.existsSync()) {
        await file.delete();
      }
      await tmp.rename(file.path);
    }
  }

  void _notifyIfAlive() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
