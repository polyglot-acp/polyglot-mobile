import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'async_file_write_queue.dart';
import 'local_session_index.dart';
import 'local_session_record.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';
import 'tool_call_normalizer.dart';
import 'transcript_entry_lifecycle.dart';

export 'local_session_index.dart' show LocalSessionIndexEntry;
export 'local_session_record.dart' show LocalSessionRecord;

/// Debounce window for coalescing rapid streaming `text_append` writes before
/// atomically flushing a local session JSON file to disk.
const Duration kLocalSessionFlushDebounce = Duration(milliseconds: 500);

/// Debounce window for coalescing lightweight `sessions_index.json` updates.
const Duration kLocalSessionIndexFlushDebounce = Duration(milliseconds: 250);

/// Maximum number of full [LocalSessionRecord] transcripts retained in memory
/// concurrently when loading cold sessions on demand (Track B2 bounded LRU).
const int kDefaultMaxLoadedLocalRecords = 3;

/// Event-driven atomic JSON persistence store for on-device local sessions.
///
/// Writes one file per session under `<sessionsDir>/<safeSessionId>.json` plus
/// a lightweight `<sessionsDir>/sessions_index.json` header index so cold start
/// populates Home, MCP, and Hub inventories without parsing multi-MB
/// transcripts into RAM.
final class LocalSessionStore {
  LocalSessionStore({
    String? sessionsDir,
    this.flushDebounce = kLocalSessionFlushDebounce,
    this.indexFlushDebounce = kLocalSessionIndexFlushDebounce,
    this.maxLoadedRecords = kDefaultMaxLoadedLocalRecords,
    @visibleForTesting
    Future<void> Function(File target, String payload)? writeFileOverride,
    @visibleForTesting
    Future<void> Function(File target, String payload)? indexWriteFileOverride,
  }) : _sessionsDir = sessionsDir ?? '' {
    _writeQueue = AsyncFileWriteQueue(
      onError: (filePath, err, _) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Failed persisting local session file ${p.basename(filePath)}: $err',
        );
      },
      writeFileOverride: writeFileOverride,
    );
    _indexWriteQueue = AsyncFileWriteQueue(
      onError: (filePath, err, _) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Failed persisting local session index ${p.basename(filePath)}: $err',
        );
      },
      writeFileOverride: indexWriteFileOverride,
    );
  }

  static const String _providerConfigCacheFileName =
      'provider_config_cache.json';
  static const String _sessionsIndexFileName = 'sessions_index.json';

  final Duration flushDebounce;
  final Duration indexFlushDebounce;
  final int maxLoadedRecords;
  late final AsyncFileWriteQueue _writeQueue;
  late final AsyncFileWriteQueue _indexWriteQueue;

  String _sessionsDir;
  final Map<String, LocalSessionIndexEntry> _index =
      <String, LocalSessionIndexEntry>{};
  final Map<String, LocalSessionRecord> _records =
      <String, LocalSessionRecord>{};
  final LinkedHashSet<String> _recordLru = LinkedHashSet<String>();
  final Map<String, Map<String, int>> _entryIndexBySession =
      <String, Map<String, int>>{};
  final Map<String, List<Map<String, Object?>>> _providerConfigCache =
      <String, List<Map<String, Object?>>>{};
  final Set<String> _persistedOnDisk = <String>{};
  final Map<String, int> _persistedSeqBySession = <String, int>{};
  final Map<String, int> _writeGenerationBySession = <String, int>{};
  final Set<String> _dirtyIds = <String>{};
  final Map<String, Timer> _flushTimers = <String, Timer>{};
  Timer? _indexFlushTimer;
  bool _indexDirty = false;
  bool _retainAllRecordsForLoadAll = false;
  int _directoryEpoch = 0;
  int _diskWriteEnqueueCount = 0;
  int _indexWriteEnqueueCount = 0;
  int _fullDiskReadCount = 0;
  int _skippedNoOpSnapshotCount = 0;
  bool _disposed = false;

  String get sessionsDir => _sessionsDir;

  /// Total number of session JSON / provider config cache write operations
  /// enqueued on [_writeQueue].
  @visibleForTesting
  int get diskWriteEnqueueCountForTesting => _diskWriteEnqueueCount;

  /// Total number of lightweight `sessions_index.json` writes enqueued on
  /// [_indexWriteQueue].
  @visibleForTesting
  int get indexWriteEnqueueCountForTesting => _indexWriteEnqueueCount;

  /// Total number of full `<sessionId>.json` disk parses performed by this
  /// store instance (used to verify O(1) cold-start index hits).
  @visibleForTesting
  int get fullDiskReadCountForTesting => _fullDiskReadCount;

  /// Total number of incoming `session.snapshot` envelopes whose persisted
  /// fields matched the clean on-disk record and skipped disk re-encoding.
  @visibleForTesting
  int get skippedNoOpSnapshotCountForTesting => _skippedNoOpSnapshotCount;

  /// Currently loaded full session records in memory (bounded LRU when opened
  /// lazily via [loadIndex] + [loadRecord]).
  Map<String, LocalSessionRecord> get records =>
      Map<String, LocalSessionRecord>.unmodifiable(_records);

  /// Lightweight header index for all known local sessions (strictly O(1),
  /// zero disk I/O, no transcript `entries` payload).
  Map<String, LocalSessionIndexEntry> get indexEntries =>
      Map<String, LocalSessionIndexEntry>.unmodifiable(_index);

  /// Returns `true` when [sessionId] exists in either the lightweight index or
  /// the loaded record cache (strictly O(1), zero disk I/O).
  bool hasSession(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return false;
    return _index.containsKey(cleanId) || _records.containsKey(cleanId);
  }

  /// Returns the lightweight [LocalSessionIndexEntry] for [sessionId] in O(1)
  /// without reading disk.
  LocalSessionIndexEntry? indexEntryFor(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return null;
    return _index[cleanId];
  }

  /// Returns the full [LocalSessionRecord] for [sessionId] if currently loaded
  /// in memory (never touches disk).
  LocalSessionRecord? getLoadedRecord(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return null;
    final rec = _records[cleanId];
    if (rec != null) {
      _touchRecordLru(cleanId);
    }
    return rec;
  }

  /// Returns `true` when [sessionId] has unsaved in-memory mutations or a
  /// queued/in-flight disk write or delete operation.
  bool isRecordDirtyOrPendingWrite(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return false;
    if (_dirtyIds.contains(cleanId) || _flushTimers.containsKey(cleanId)) {
      return true;
    }
    if (_records.containsKey(cleanId) && !_persistedOnDisk.contains(cleanId)) {
      return true;
    }
    if (_sessionsDir.isNotEmpty &&
        _writeQueue.hasPendingWorkForPath(_sessionFilePath(cleanId))) {
      return true;
    }
    return false;
  }

  /// $O(1)$ in-memory lookup for a local session's latest human-readable
  /// message excerpt (never triggers disk I/O).
  String? latestPreviewFor(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return null;
    return _records[cleanId]?.cachedLatestPreview ??
        _index[cleanId]?.cachedLatestPreview;
  }

  String _sessionFilePath(String sessionId) =>
      p.join(_sessionsDir, safeFileNameForSession(sessionId));

  void _touchRecordLru(String sessionId) {
    _recordLru.remove(sessionId);
    _recordLru.add(sessionId);
  }

  bool _isRecordCleanForEviction(String sessionId) {
    if (!_records.containsKey(sessionId)) return false;
    if (_dirtyIds.contains(sessionId) || _flushTimers.containsKey(sessionId)) {
      return false;
    }
    if (!_persistedOnDisk.contains(sessionId)) return false;
    if (_sessionsDir.isNotEmpty &&
        _writeQueue.hasPendingWorkForPath(_sessionFilePath(sessionId))) {
      return false;
    }
    return true;
  }

  void _syncIndexFromRecord(
    LocalSessionRecord rec, {
    int? fileSizeBytes,
    int? fileModifiedMs,
  }) {
    final prev = _index[rec.sessionId];
    _index[rec.sessionId] = LocalSessionIndexEntry.fromRecord(
      rec,
      fileSizeBytes: fileSizeBytes ?? prev?.fileSizeBytes ?? 0,
      fileModifiedMs: fileModifiedMs ?? prev?.fileModifiedMs ?? 0,
    );
  }

  /// Evicts [sessionId]'s full [LocalSessionRecord] from [_records] ONLY when
  /// cleanly persisted on disk (never dirty or pending write), preserving its
  /// lightweight [LocalSessionIndexEntry] in [_index].
  bool evictRecordIfClean(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty || !_isRecordCleanForEviction(cleanId)) return false;
    final rec = _records.remove(cleanId);
    if (rec != null) {
      _syncIndexFromRecord(rec);
    }
    _entryIndexBySession.remove(cleanId);
    _recordLru.remove(cleanId);
    return true;
  }

  void _evictOverflowRecordsIfClean({String? excludeSessionId}) {
    if (maxLoadedRecords <= 0 || _records.length <= maxLoadedRecords) return;
    final order = _recordLru.toList(growable: false);
    for (final id in order) {
      if (_records.length <= maxLoadedRecords) break;
      if (excludeSessionId != null && id == excludeSessionId) continue;
      evictRecordIfClean(id);
    }
  }

  /// Loads a single persisted [LocalSessionRecord] from disk on demand into the
  /// bounded in-memory LRU cache if not already loaded.
  LocalSessionRecord? loadRecord(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return null;
    final existing = _records[cleanId];
    if (existing != null) {
      _touchRecordLru(cleanId);
      return existing;
    }
    if (_sessionsDir.isEmpty) return null;
    final file = File(_sessionFilePath(cleanId));
    if (!file.existsSync() || _writeQueue.isPendingDelete(file.path)) {
      return null;
    }
    try {
      final stat = file.statSync();
      final raw = file.readAsStringSync();
      _fullDiskReadCount++;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      final rec = LocalSessionRecord.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
      if (rec == null || rec.sessionId.isEmpty) return null;
      final migrated = rec.migrateIfNeeded();
      _records[rec.sessionId] = rec;
      _rebuildEntryIndex(rec.sessionId, rec);
      _touchRecordLru(rec.sessionId);

      final prevIndex = _index[rec.sessionId];
      final size = stat.size;
      final mtimeMs = stat.modified.millisecondsSinceEpoch;
      _syncIndexFromRecord(rec, fileSizeBytes: size, fileModifiedMs: mtimeMs);
      if (prevIndex == null ||
          prevIndex.fileSizeBytes != size ||
          prevIndex.fileModifiedMs != mtimeMs) {
        _markIndexDirty(immediate: false);
      }

      if (migrated) {
        _markDirtyAndFlush(rec.sessionId, immediate: true);
      } else {
        _writeGenerationBySession[rec.sessionId] =
            (_writeGenerationBySession[rec.sessionId] ?? 0) + 1;
        _persistedOnDisk.add(rec.sessionId);
        _persistedSeqBySession[rec.sessionId] = rec.seq;
      }
      _evictOverflowRecordsIfClean(excludeSessionId: rec.sessionId);
      return rec;
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Skipped unreadable local session file ${p.basename(file.path)}: $err',
      );
      return null;
    }
  }

  /// Reads a single persisted [LocalSessionRecord] for transient inspection
  /// (e.g. `polyglot_search_sessions`) without inserting cold files into
  /// [_records] or disturbing the bounded LRU cache.
  LocalSessionRecord? readRecordTransient(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return null;
    final loaded = _records[cleanId];
    if (loaded != null) return loaded;
    if (_sessionsDir.isEmpty) return null;
    final file = File(_sessionFilePath(cleanId));
    if (!file.existsSync() || _writeQueue.isPendingDelete(file.path)) {
      return null;
    }
    try {
      final raw = file.readAsStringSync();
      _fullDiskReadCount++;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      final rec = LocalSessionRecord.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
      if (rec == null || rec.sessionId.isEmpty) return null;
      rec.migrateIfNeeded();
      return rec;
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Skipped unreadable local session file ${p.basename(file.path)}: $err',
      );
      return null;
    }
  }

  /// Configures the backing directory (e.g. `<supportDir>/local_sessions`).
  void configureDirectory(String sessionsDir) {
    final trimmed = sessionsDir.trim();
    if (_sessionsDir != trimmed) {
      _directoryEpoch++;
      _persistedOnDisk.clear();
      _persistedSeqBySession.clear();
      _sessionsDir = trimmed;
    }
    _loadProviderConfigCache();
  }

  /// Returns a deep copy of the most recently observed ACP `configOptions`
  /// (models, reasoning levels, modes) for [agentId], or an empty list if none
  /// have been cached yet.
  List<Map<String, Object?>> cachedConfigOptionsForAgent(String agentId) {
    final cleanId = agentId.trim();
    if (cleanId.isEmpty) return const <Map<String, Object?>>[];
    final cached = _providerConfigCache[cleanId];
    if (cached != null && cached.isNotEmpty) {
      return _copyMapList(cached);
    }
    // Fallback to newest loaded session record or lightweight index entry for
    // the same provider (zero disk I/O).
    DateTime? newestTs;
    List<Map<String, Object?>>? newestOpts;
    for (final rec in _records.values) {
      if (rec.agentId.trim() != cleanId || rec.configOptions.isEmpty) continue;
      final ts = rec.sortTimestamp();
      if (newestTs == null || ts.isAfter(newestTs)) {
        newestTs = ts;
        newestOpts = rec.configOptions;
      }
    }
    for (final entry in _index.values) {
      if (entry.agentId.trim() != cleanId || entry.configOptions.isEmpty) {
        continue;
      }
      final ts = entry.sortTimestamp();
      if (newestTs == null || ts.isAfter(newestTs)) {
        newestTs = ts;
        newestOpts = entry.configOptions;
      }
    }
    if (newestOpts == null) return const <Map<String, Object?>>[];
    return _copyMapList(newestOpts);
  }

  void _cacheProviderConfigOptions(
    String agentId,
    List<Map<String, Object?>> configOptions,
  ) {
    final cleanId = agentId.trim();
    if (_disposed || cleanId.isEmpty || configOptions.isEmpty) return;
    final existing = _providerConfigCache[cleanId];
    if (existing != null && _jsonMapListEquals(existing, configOptions)) {
      return;
    }
    _providerConfigCache[cleanId] = _copyMapList(configOptions);
    _enqueueProviderConfigCacheWrite();
  }

  void _loadProviderConfigCache() {
    if (_sessionsDir.isEmpty) return;
    final file = File(p.join(_sessionsDir, _providerConfigCacheFileName));
    if (!file.existsSync()) return;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<Object?, Object?>) return;
      for (final entry in decoded.entries) {
        final agentId = entry.key.toString().trim();
        if (agentId.isEmpty) continue;
        final list = _copyMapList(entry.value);
        if (list.isNotEmpty) {
          _providerConfigCache[agentId] = list;
        }
      }
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Skipped unreadable $_providerConfigCacheFileName: $err',
      );
    }
  }

  void _enqueueProviderConfigCacheWrite() {
    if (_sessionsDir.isEmpty || _providerConfigCache.isEmpty) return;
    _diskWriteEnqueueCount++;
    _writeQueue.enqueueWrite(
      p.join(_sessionsDir, _providerConfigCacheFileName),
      jsonEncode(_providerConfigCache),
    );
  }

  /// Computes a path-traversal-safe filename for [sessionId].
  static String safeFileNameForSession(String sessionId) {
    final trimmed = sessionId.trim();
    final safe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$');
    if (safe.hasMatch(trimmed) && !trimmed.contains('..')) {
      return '$trimmed.json';
    }
    final digest = sha256.convert(utf8.encode(trimmed)).toString();
    return 'sess_${digest.substring(0, 24)}.json';
  }

  Map<String, LocalSessionIndexEntry> _readPersistedIndexByFileName() {
    final out = <String, LocalSessionIndexEntry>{};
    if (_sessionsDir.isEmpty) return out;
    final file = File(p.join(_sessionsDir, _sessionsIndexFileName));
    if (!file.existsSync()) return out;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<Object?, Object?>) return out;
      final version = decoded['indexVersion'] is num
          ? (decoded['indexVersion']! as num).toInt()
          : 0;
      if (version != LocalSessionIndexEntry.currentIndexSchemaVersion) {
        return out;
      }
      final rawEntries = decoded['entries'];
      if (rawEntries is! List) return out;
      for (final raw in rawEntries) {
        if (raw is! Map) continue;
        final parsed = LocalSessionIndexEntry.fromJson(
          raw.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (parsed == null || parsed.sessionId.isEmpty) continue;
        out[safeFileNameForSession(parsed.sessionId)] = parsed;
      }
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Skipped unreadable $_sessionsIndexFileName: $err',
      );
    }
    return out;
  }

  /// Loads lightweight session metadata from `sessions_index.json`, reconciling
  /// against directory filenames + `mtime`/`size` and parsing ONLY missing or
  /// modified `<sessionId>.json` files (dropping full `entries` immediately
  /// after indexing). Returns entries sorted newest-first.
  List<LocalSessionIndexEntry> loadIndex() {
    _retainAllRecordsForLoadAll = false;
    if (_sessionsDir.isEmpty) return const <LocalSessionIndexEntry>[];
    final dir = Directory(_sessionsDir);
    if (!dir.existsSync()) return const <LocalSessionIndexEntry>[];

    _loadProviderConfigCache();
    final indexFile = File(p.join(_sessionsDir, _sessionsIndexFileName));
    final indexFileExisted = indexFile.existsSync();
    final cachedByFileName = _readPersistedIndexByFileName();

    final seenIds = <String>{};
    var indexChanged = false;

    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      if (_writeQueue.isPendingDelete(entity.path)) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.json') ||
          name == _providerConfigCacheFileName ||
          name == _sessionsIndexFileName) {
        continue;
      }
      try {
        final stat = entity.statSync();
        final size = stat.size;
        final mtimeMs = stat.modified.millisecondsSinceEpoch;
        final cached = cachedByFileName[name];
        if (cached != null &&
            cached.fileSizeBytes == size &&
            cached.fileModifiedMs == mtimeMs &&
            cached.schemaVersion >= LocalSessionRecord.currentSchemaVersion) {
          _index[cached.sessionId] = cached;
          seenIds.add(cached.sessionId);
          continue;
        }

        // Index miss or stale file stat: parse this single file, migrate if
        // needed, index its lightweight header, and drop full entries unless a
        // v1->v2 migration needs to flush.
        final raw = entity.readAsStringSync();
        _fullDiskReadCount++;
        final decoded = jsonDecode(raw);
        if (decoded is! Map<Object?, Object?>) continue;
        final rec = LocalSessionRecord.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (rec == null || rec.sessionId.isEmpty) continue;
        final migrated = rec.migrateIfNeeded();
        if (migrated) {
          _records[rec.sessionId] = rec;
          _rebuildEntryIndex(rec.sessionId, rec);
          _touchRecordLru(rec.sessionId);
          _syncIndexFromRecord(
            rec,
            fileSizeBytes: size,
            fileModifiedMs: mtimeMs,
          );
          _markDirtyAndFlush(rec.sessionId, immediate: true);
        } else {
          _index[rec.sessionId] = LocalSessionIndexEntry.fromRecord(
            rec,
            fileSizeBytes: size,
            fileModifiedMs: mtimeMs,
          );
        }
        seenIds.add(rec.sessionId);
        indexChanged = true;
      } catch (err) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Skipped unreadable local session file $name: $err',
        );
      }
    }

    // Prune stale index entries whose backing JSON files were removed on disk.
    final staleIds = <String>[
      for (final id in _index.keys)
        if (!seenIds.contains(id) && !_dirtyIds.contains(id)) id,
    ];
    for (final id in staleIds) {
      _index.remove(id);
      indexChanged = true;
    }

    final sorted = _index.values.toList()
      ..sort((a, b) {
        final cmp = b.sortTimestamp().compareTo(a.sortTimestamp());
        return cmp != 0 ? cmp : a.sessionId.compareTo(b.sessionId);
      });

    var seededCache = false;
    for (final entry in sorted) {
      final agentId = entry.agentId.trim();
      if (agentId.isNotEmpty &&
          entry.configOptions.isNotEmpty &&
          !_providerConfigCache.containsKey(agentId)) {
        _providerConfigCache[agentId] = _copyMapList(entry.configOptions);
        seededCache = true;
      }
    }
    if (seededCache) {
      _enqueueProviderConfigCacheWrite();
    }
    if (indexChanged || (!indexFileExisted && sorted.isNotEmpty)) {
      _markIndexDirty(immediate: true);
    }
    return List<LocalSessionIndexEntry>.unmodifiable(sorted);
  }

  /// Loads all persisted session records from disk, sorted newest-first.
  List<LocalSessionRecord> loadAll() {
    _retainAllRecordsForLoadAll = true;
    if (_sessionsDir.isEmpty) return const <LocalSessionRecord>[];
    final dir = Directory(_sessionsDir);
    if (!dir.existsSync()) return const <LocalSessionRecord>[];

    _loadProviderConfigCache();
    final loaded = <LocalSessionRecord>[];
    final seenIds = <String>{};
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      if (_writeQueue.isPendingDelete(entity.path)) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.json') ||
          name == _providerConfigCacheFileName ||
          name == _sessionsIndexFileName) {
        continue;
      }
      try {
        final stat = entity.statSync();
        final raw = entity.readAsStringSync();
        _fullDiskReadCount++;
        final decoded = jsonDecode(raw);
        if (decoded is! Map<Object?, Object?>) continue;
        final rec = LocalSessionRecord.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (rec == null || rec.sessionId.isEmpty) continue;
        final migrated = rec.migrateIfNeeded();
        _records[rec.sessionId] = rec;
        _rebuildEntryIndex(rec.sessionId, rec);
        _touchRecordLru(rec.sessionId);
        _syncIndexFromRecord(
          rec,
          fileSizeBytes: stat.size,
          fileModifiedMs: stat.modified.millisecondsSinceEpoch,
        );
        seenIds.add(rec.sessionId);
        if (migrated) {
          _markDirtyAndFlush(rec.sessionId, immediate: true);
        } else {
          _writeGenerationBySession[rec.sessionId] =
              (_writeGenerationBySession[rec.sessionId] ?? 0) + 1;
          _persistedOnDisk.add(rec.sessionId);
          _persistedSeqBySession[rec.sessionId] = rec.seq;
        }
        loaded.add(rec);
      } catch (err) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Skipped unreadable local session file $name: $err',
        );
      }
    }

    _index.removeWhere((id, _) => !seenIds.contains(id) && !_dirtyIds.contains(id));

    loaded.sort((a, b) => b.sortTimestamp().compareTo(a.sortTimestamp()));
    var seededCache = false;
    for (final rec in loaded) {
      final agentId = rec.agentId.trim();
      if (agentId.isNotEmpty &&
          rec.configOptions.isNotEmpty &&
          !_providerConfigCache.containsKey(agentId)) {
        _providerConfigCache[agentId] = _copyMapList(rec.configOptions);
        seededCache = true;
      }
    }
    if (seededCache) {
      _enqueueProviderConfigCacheWrite();
    }
    return List<LocalSessionRecord>.unmodifiable(loaded);
  }

  /// Persists a freshly created local session immediately so even empty
  /// sessions survive app restarts.
  void recordCreatedSession(
    HubRemoteSession session, {
    bool bypassPermissions = false,
    List<Map<String, Object?>> configOptions = const <Map<String, Object?>>[],
  }) {
    if (_disposed || session.id.isEmpty) return;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existing = _records[session.id] ?? loadRecord(session.id);
    if (existing != null) {
      if (session.title.trim().isNotEmpty &&
          existing.authoritativeCustomTitle == null) {
        existing.title = session.title.trim();
      }
      if (session.agentId.trim().isNotEmpty) {
        existing.agentId = session.agentId.trim();
      }
      if (session.workspacePath.trim().isNotEmpty) {
        existing.workspacePath = session.workspacePath.trim();
      }
      if (session.projectId != null && session.projectId!.trim().isNotEmpty) {
        existing.projectId = session.projectId!.trim();
      }
      if (bypassPermissions) {
        existing.bypassPermissions = true;
      }
      if (configOptions.isNotEmpty && existing.configOptions.isEmpty) {
        existing.configOptions = _copyMapList(configOptions);
      }
      if (existing.updatedAt == null || existing.updatedAt!.trim().isEmpty) {
        existing.updatedAt =
            session.updatedAt?.toUtc().toIso8601String() ?? nowIso;
      }
      _syncIndexFromRecord(existing);
    } else {
      final created = LocalSessionRecord(
        sessionId: session.id,
        agentId: session.agentId,
        projectId: session.projectId,
        workspacePath: session.workspacePath,
        title: session.title,
        createdAt: session.updatedAt?.toUtc().toIso8601String() ?? nowIso,
        updatedAt: session.updatedAt?.toUtc().toIso8601String() ?? nowIso,
        bypassPermissions: bypassPermissions,
        configOptions: _copyMapList(configOptions),
      );
      _records[session.id] = created;
      _touchRecordLru(session.id);
      _syncIndexFromRecord(created);
    }
    _markDirtyAndFlush(session.id, immediate: true);
    _markIndexDirty(immediate: false);
  }

  /// Persists an updated config option override (especially permission mode /
  /// `bypass-permissions`) immediately.
  void recordConfigOverride(
    String sessionId, {
    required String configId,
    required String value,
  }) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId] ?? loadRecord(sessionId);
    if (rec == null) return;
    final lower = configId.toLowerCase();
    if (lower == 'mode' ||
        lower == 'permission_mode' ||
        lower.contains('permission')) {
      rec.bypassPermissions = value == 'bypass-permissions';
    }
    for (final opt in rec.configOptions) {
      if (opt['id'] == configId) {
        opt['currentValue'] = value;
      }
    }
    rec.updatedAt = DateTime.now().toUtc().toIso8601String();
    _syncIndexFromRecord(rec);
    _markDirtyAndFlush(sessionId, immediate: true);
    _markIndexDirty(immediate: false);
  }

  /// Persists an updated execution plan (e.g. from `polyglot_plan:update_plan`).
  void recordPlanUpdate(
    String sessionId,
    List<Map<String, Object?>> steps,
  ) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId] ?? loadRecord(sessionId);
    if (rec == null) return;
    rec.plan = _copyMapList(steps);
    rec.updatedAt = DateTime.now().toUtc().toIso8601String();
    _syncIndexFromRecord(rec);
    _markDirtyAndFlush(sessionId, immediate: true);
    _markIndexDirty(immediate: false);
  }

  /// Persists updated session title and/or pinned state immediately.
  void recordMetadataUpdate(
    String sessionId, {
    String? title,
    bool? pinned,
  }) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId] ?? loadRecord(sessionId);
    if (rec == null) {
      final idxEntry = _index[sessionId];
      if (idxEntry == null) return;
      final clean = title?.trim();
      _index[sessionId] = idxEntry.copyWith(
        title: (clean != null && clean.isNotEmpty) ? clean : idxEntry.title,
        customTitle: title != null
            ? (clean != null && clean.isNotEmpty ? clean : null)
            : idxEntry.customTitle,
        clearCustomTitle: title != null && (clean == null || clean.isEmpty),
        pinned: pinned ?? idxEntry.pinned,
      );
      _markIndexDirty(immediate: false);
      return;
    }
    if (title != null) {
      final clean = title.trim();
      rec.title = clean.isNotEmpty ? clean : rec.title;
      rec.customTitle = clean.isNotEmpty ? clean : null;
    }
    if (pinned != null) {
      rec.pinned = pinned;
    }
    if (rec.updatedAt == null || rec.updatedAt!.trim().isEmpty) {
      rec.updatedAt = DateTime.now().toUtc().toIso8601String();
    }
    _syncIndexFromRecord(rec);
    _markDirtyAndFlush(sessionId, immediate: true);
    _markIndexDirty(immediate: false);
  }

  /// Force-settles all open active entries and usage flags for [sessionId]
  /// into a terminal state and flushes immediately (used on cancel recovery /
  /// forced disconnect so persisted JSON never retains stale `in_progress`).
  void settleSessionAsTerminal(String sessionId, {bool failed = true}) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId] ?? loadRecord(sessionId);
    if (rec == null) return;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    var changed = settleOpenRawTranscriptEntries(
      rec.entries,
      mode: failed ? EntrySettleMode.failed : EntrySettleMode.completed,
      nowIso: nowIso,
      includeSideBranches: true,
      includeDetached: true,
    );
    for (final branch in rec.sideBranches) {
      final turnStatus =
          (branch['turnStatus'] as String?)?.trim().toLowerCase() ?? '';
      if (turnStatus == 'running') {
        branch['turnStatus'] = 'idle';
        changed = true;
      }
    }
    for (final subagent in rec.subagents) {
      final status =
          (subagent['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status == 'running') {
        subagent['status'] = failed ? 'failed' : 'cancelled';
        changed = true;
      }
    }
    if (isUsageCompactionInProgress(rec.usage)) {
      rec.usage = settleUsageForTerminalState(rec.usage);
      changed = true;
    }
    if (changed) {
      if (rec.updatedAt == null || rec.updatedAt!.trim().isEmpty) {
        rec.updatedAt = nowIso;
      }
      _syncIndexFromRecord(rec);
      _markDirtyAndFlush(sessionId, immediate: true);
      _markIndexDirty(immediate: false);
    }
  }

  /// Ingests an outbound `acpd-core` envelope (`session.snapshot`,
  /// `session.delta`, or `node.inventory`) to keep disk state synchronized.
  void ingestEnvelope(HubEnvelope env) {
    if (_disposed) return;
    switch (env.type) {
      case HubMessageType.sessionSnapshot:
        _ingestSnapshot(env.payload);
      case HubMessageType.sessionDelta:
        _ingestDelta(env.payload);
      case HubMessageType.nodeInventory:
        _ingestInventory(env.payload);
    }
  }

  void _ingestSnapshot(Map<String, Object?> payload) {
    final headerRaw = payload['header'];
    final header = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final sessionId =
        ((header['id'] as String?) ?? (payload['sessionId'] as String?) ?? '')
            .trim();
    if (sessionId.isEmpty) return;

    final existing = _records[sessionId] ?? loadRecord(sessionId);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final agentId =
        (header['agentId'] as String?)?.trim() ?? existing?.agentId ?? '';
    final existingCustomTitle = existing?.authoritativeCustomTitle;
    final title = existingCustomTitle != null
        ? (existing!.title.trim().isNotEmpty
              ? existing.title
              : existingCustomTitle)
        : ((header['title'] as String?) ?? existing?.title ?? '');
    final customTitle = existingCustomTitle ??
        (header['customTitle'] as String?) ??
        existing?.customTitle;
    final workspacePath =
        (header['workspacePath'] as String?) ?? existing?.workspacePath ?? '';
    final projectId = (header['projectId'] as String?) ?? existing?.projectId;
    final pinned = existing != null
        ? existing.pinned
        : (header.containsKey('pinned') ? header['pinned'] == true : false);
    final existingCreatedAt = existing?.createdAt?.trim();
    final createdAt =
        (existingCreatedAt != null && existingCreatedAt.isNotEmpty)
        ? existingCreatedAt
        : ((header['createdAt'] as String?) ?? nowIso);
    final seq = payload['seq'] is num
        ? (payload['seq']! as num).toInt()
        : (existing?.seq ?? 0);
    final bypass = payload.containsKey('bypassPermissions')
        ? payload['bypassPermissions'] == true
        : (header['currentModeId'] == 'bypass-permissions' ||
              (existing?.bypassPermissions ?? false));
    final isQueuePaused = payload.containsKey('isQueuePaused')
        ? payload['isQueuePaused'] == true
        : (existing?.isQueuePaused ?? false);
    final rawPauseReason = payload.containsKey('queuePauseReason')
        ? payload['queuePauseReason'] as String?
        : existing?.queuePauseReason;
    final cleanPauseReason = rawPauseReason?.trim();
    final queuePauseReason =
        (isQueuePaused &&
            cleanPauseReason != null &&
            cleanPauseReason.isNotEmpty)
        ? cleanPauseReason
        : null;

    final hasEntriesField = payload.containsKey('entries');
    final rawEntries = hasEntriesField ? payload['entries'] : null;
    final int incomingEntryCount;
    if (!hasEntriesField) {
      incomingEntryCount = existing?.entries.length ?? 0;
    } else if (rawEntries is List) {
      var count = 0;
      for (final item in rawEntries) {
        if (item is Map) count++;
      }
      incomingEntryCount = count;
    } else {
      incomingEntryCount = 0;
    }

    final headerUpdatedAt = (header['updatedAt'] as String?)?.trim();
    final existingUpdatedAt = existing?.updatedAt?.trim();
    final hasNewActivity =
        existing == null ||
        seq > existing.seq ||
        incomingEntryCount > existing.entries.length;
    final String updatedAt;
    if (existingUpdatedAt != null &&
        existingUpdatedAt.isNotEmpty &&
        !hasNewActivity) {
      updatedAt = existingUpdatedAt;
    } else if (headerUpdatedAt != null && headerUpdatedAt.isNotEmpty) {
      updatedAt = headerUpdatedAt;
    } else if (existing != null && hasNewActivity) {
      updatedAt = nowIso;
    } else {
      updatedAt =
          (header['createdAt'] as String?) ?? existing?.createdAt ?? nowIso;
    }

    final headerStatus =
        (header['status'] as String?)?.trim().toLowerCase() ?? '';
    final isFailedHeaderStatus =
        headerStatus == 'error' ||
        headerStatus == 'cancelled' ||
        headerStatus == 'canceled';

    // Conservative no-op fast path: skip deep-copying entries, rebuilding the
    // entry index, and synchronously JSON-encoding multi-MB transcripts when
    // reopening a clean, already-persisted session whose snapshot matches disk.
    final canSkipDiskRewrite =
        existing != null &&
        existing.schemaVersion == LocalSessionRecord.currentSchemaVersion &&
        _persistedOnDisk.contains(sessionId) &&
        _persistedSeqBySession[sessionId] == seq &&
        !_dirtyIds.contains(sessionId) &&
        !_flushTimers.containsKey(sessionId);

    if (canSkipDiskRewrite &&
        !isFailedHeaderStatus &&
        _snapshotMatchesExistingRecord(
          existing: existing,
          payload: payload,
          hasEntriesField: hasEntriesField,
          rawEntries: rawEntries,
          incomingEntryCount: incomingEntryCount,
          agentId: agentId,
          projectId: projectId,
          workspacePath: workspacePath,
          title: title,
          customTitle: customTitle,
          pinned: pinned,
          createdAt: createdAt,
          updatedAt: updatedAt,
          seq: seq,
          bypassPermissions: bypass,
          isQueuePaused: isQueuePaused,
          queuePauseReason: queuePauseReason,
        )) {
      if (existing.agentId.isNotEmpty && existing.configOptions.isNotEmpty) {
        _cacheProviderConfigOptions(existing.agentId, existing.configOptions);
      }
      _skippedNoOpSnapshotCount++;
      return;
    }

    final entries = hasEntriesField
        ? _copyMapList(rawEntries)
        : (existing != null
              ? (isFailedHeaderStatus
                    ? _copyMapList(existing.entries)
                    : existing.entries)
              : <Map<String, Object?>>[]);
    for (final entry in entries) {
      normalizeRawToolCallEntryInPlace(entry);
    }

    final rec = LocalSessionRecord(
      sessionId: sessionId,
      agentId: agentId,
      projectId: projectId,
      workspacePath: workspacePath,
      title: title,
      customTitle: customTitle,
      pinned: pinned,
      createdAt: createdAt,
      updatedAt: updatedAt,
      seq: seq,
      bypassPermissions: bypass,
      entries: entries,
      plan: payload.containsKey('plan')
          ? _copyMapList(payload['plan'])
          : (existing?.plan ?? <Map<String, Object?>>[]),
      configOptions: payload.containsKey('configOptions')
          ? _copyMapList(payload['configOptions'])
          : (existing?.configOptions ?? <Map<String, Object?>>[]),
      availableCommands: payload.containsKey('availableCommands')
          ? _copyMapList(payload['availableCommands'])
          : (existing?.availableCommands ?? <Map<String, Object?>>[]),
      providerAffinities: payload.containsKey('providerAffinities')
          ? _copyStringMap(payload['providerAffinities'])
          : (existing?.providerAffinities ?? <String, Object?>{}),
      // Authoritative `session.snapshot` omits empty `sideBranches` and
      // `queuedPrompts` (`#[serde(skip_serializing_if = "Vec::is_empty")]`),
      // so absence must reset to empty instead of retaining stale records.
      sideBranches: _copyMapList(payload['sideBranches']),
      subagents: _copyMapList(payload['subagents']),
      queuedPrompts: _copyMapList(payload['queuedPrompts']),
      isQueuePaused: isQueuePaused,
      queuePauseReason: queuePauseReason,
      usage: payload['usage'] is Map
          ? _copyStringMap(payload['usage'])
          : existing?.usage,
    );

    if (isFailedHeaderStatus) {
      settleOpenRawTranscriptEntries(
        rec.entries,
        mode: EntrySettleMode.failed,
        nowIso: nowIso,
      );
      if (isUsageCompactionInProgress(rec.usage)) {
        rec.usage = settleUsageForTerminalState(rec.usage);
      }
      if (canSkipDiskRewrite && _recordsStructurallyEqual(existing, rec)) {
        if (existing.agentId.isNotEmpty && existing.configOptions.isNotEmpty) {
          _cacheProviderConfigOptions(existing.agentId, existing.configOptions);
        }
        _skippedNoOpSnapshotCount++;
        return;
      }
    }

    _records[sessionId] = rec;
    _rebuildEntryIndex(sessionId, rec);
    _touchRecordLru(sessionId);
    _syncIndexFromRecord(rec);
    if (rec.agentId.isNotEmpty && rec.configOptions.isNotEmpty) {
      _cacheProviderConfigOptions(rec.agentId, rec.configOptions);
    }
    _markDirtyAndFlush(sessionId, immediate: true);
    _markIndexDirty(immediate: false);
    _evictOverflowRecordsIfClean(excludeSessionId: sessionId);
  }

  void _rebuildEntryIndex(String sessionId, LocalSessionRecord rec) {
    final index = <String, int>{};
    for (var i = 0; i < rec.entries.length; i++) {
      final id = rec.entries[i]['id'];
      if (id is String && id.isNotEmpty) {
        index[id] = i;
      }
    }
    _entryIndexBySession[sessionId] = index;
  }

  int _findEntryIndex(
    String sessionId,
    LocalSessionRecord rec,
    String? entryId,
  ) {
    if (entryId == null || entryId.isEmpty) return -1;
    final cache = _entryIndexBySession[sessionId];
    if (cache != null) {
      final cachedIdx = cache[entryId];
      if (cachedIdx != null &&
          cachedIdx >= 0 &&
          cachedIdx < rec.entries.length &&
          rec.entries[cachedIdx]['id'] == entryId) {
        return cachedIdx;
      }
    }
    for (var i = rec.entries.length - 1; i >= 0; i--) {
      if (rec.entries[i]['id'] == entryId) {
        (_entryIndexBySession[sessionId] ??= <String, int>{})[entryId] = i;
        return i;
      }
    }
    return -1;
  }

  void _indexEntry(String sessionId, String entryId, int idx) {
    if (entryId.isEmpty) return;
    (_entryIndexBySession[sessionId] ??= <String, int>{})[entryId] = idx;
  }

  static bool _entryTouchesActivityTimestamp(Map<String, Object?> entry) =>
      HostTurnMeta.tryFromJson(entry['turnMeta'])?.shouldTouchActivityTimestamp ??
      true;

  static const Set<String> _streamableTextTypes = <String>{
    'assistant',
    'assistant_message',
    'agent_message',
    'thought',
    'agent_thought',
  };

  void _ingestDelta(Map<String, Object?> payload) {
    final sessionId = (payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final rawOps = payload['ops'];
    if (rawOps is! List || rawOps.isEmpty) return;

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final loaded = _records[sessionId] ?? loadRecord(sessionId);
    final rec = loaded ??
        _records.putIfAbsent(
          sessionId,
          () => LocalSessionRecord(
            sessionId: sessionId,
            agentId: '',
            createdAt: nowIso,
            updatedAt: nowIso,
          ),
        );
    _touchRecordLru(sessionId);

    final rawSeq = payload['seq'];
    if (rawSeq is num && rawSeq.toInt() > rec.seq) {
      rec.seq = rawSeq.toInt();
    }

    var changed = false;
    var bumpUpdatedAt = false;
    var flushImmediately = false;

    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      final rawOpName = (op['op'] as String?)?.trim();
      final kind = HubDeltaOpKind.tryParse(
        rawOpName == 'thought_append'
            ? HubDeltaOpKind.textAppend.wireName
            : rawOpName == 'plan_update'
            ? HubDeltaOpKind.planReplace.wireName
            : rawOpName,
      );
      if (kind == null) {
        if (rawOpName == 'tool_output_append') {
          final delta =
              (op['delta'] as String?) ?? (op['terminalOutputDelta'] as String?) ?? '';
          final toolCallId = op['toolCallId'] as String?;
          if (delta.isNotEmpty) {
            var idx = _findEntryIndex(sessionId, rec, op['entryId'] as String?);
            if (idx < 0 && toolCallId != null && toolCallId.isNotEmpty) {
              idx = rec.entries.lastIndexWhere((e) => e['toolCallId'] == toolCallId);
            }
            if (idx >= 0) {
              final cur = rec.entries[idx];
              final field = (op['field'] as String?)?.trim();
              final targetField = (field != null && field.isNotEmpty) ? field : 'rawOutput';
              cur[targetField] = '${cur[targetField] is String ? cur[targetField]! as String : ''}$delta';
              if (cur['type'] == 'tool_call' && targetField != 'output') {
                cur['output'] = '${cur['output'] is String ? cur['output']! as String : ''}$delta';
              }
              changed = true;
              if (_entryTouchesActivityTimestamp(cur)) {
                bumpUpdatedAt = true;
              }
            }
          }
        }
        continue;
      }
      switch (kind) {
        case HubDeltaOpKind.entryAppend:
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final entry = _copyStringMap(rawEntry);
            normalizeRawToolCallEntryInPlace(entry);
            final entryId = (entry['id'] as String?) ?? '';
            final idx = _findEntryIndex(sessionId, rec, entryId);
            if (idx >= 0) {
              rec.entries[idx] = entry;
            } else {
              final targetBranch = normalizeBranchId(entry['branchId'] as String?);
              for (final prev in rec.entries) {
                if (prev['isStreaming'] == true &&
                    normalizeBranchId(prev['branchId'] as String?) == targetBranch &&
                    _streamableTextTypes.contains(prev['type'])) {
                  prev['isStreaming'] = false;
                }
              }
              rec.entries.add(entry);
              _indexEntry(sessionId, entryId, rec.entries.length - 1);
            }
            changed = true;
            if (_entryTouchesActivityTimestamp(entry)) {
              bumpUpdatedAt = true;
            }
            final isMain = normalizeBranchId(entry['branchId'] as String?) == null;
            final isLand = (entry['summaryOfBranchId'] as String?)?.trim().isNotEmpty ?? false;
            if (isLand || (isMain && (entry['type'] == 'user_prompt' ||
                entry['type'] == 'local_shell' || entry['type'] == 'child_completion'))) {
              flushImmediately = true;
            }
          }
        case HubDeltaOpKind.textAppend:
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final field = (op['field'] as String?)?.trim();
          final targetField = (field != null && field.isNotEmpty)
              ? field
              : 'text';
          final idx = _findEntryIndex(sessionId, rec, entryId);
          if (idx >= 0) {
            final cur = rec.entries[idx];
            final prev = (cur[targetField] as String?) ?? '';
            cur[targetField] = '$prev$delta';
            if (op['isStreaming'] is bool) {
              cur['isStreaming'] = op['isStreaming'];
            }
            changed = true;
            if (_entryTouchesActivityTimestamp(cur)) {
              bumpUpdatedAt = true;
            }
          }
        case HubDeltaOpKind.entryFinalize:
          final entryId = op['entryId'] as String?;
          final idx = _findEntryIndex(sessionId, rec, entryId);
          if (idx >= 0) {
            final cur = rec.entries[idx];
            final type = (cur['type'] as String?) ?? '';
            if (isShellTranscriptEntryType(type)) {
              cur['isRunning'] = false;
              if (op['exitCode'] is num) {
                cur['exitCode'] = (op['exitCode']! as num).toInt();
              }
              if (op['durationMs'] is num) {
                cur['durationMs'] = (op['durationMs']! as num).toInt();
              }
            } else if (isThoughtTranscriptEntryType(type)) {
              cur['isStreaming'] = false;
              if (op['completedAt'] is String) {
                cur['completedAt'] = op['completedAt'];
              } else {
                cur['completedAt'] ??= nowIso;
              }
            } else {
              cur['isStreaming'] = false;
              if (op['turnUsage'] is Map) {
                cur['turnUsage'] = _copyStringMap(op['turnUsage']);
              }
              if (op['turnDurationMs'] is num) {
                cur['turnDurationMs'] = (op['turnDurationMs']! as num).toInt();
              }
            }
            settleRawTranscriptEntryInPlace(
              cur,
              mode: EntrySettleMode.completed,
              nowIso: nowIso,
            );
            changed = true;
            if (_entryTouchesActivityTimestamp(cur)) {
              bumpUpdatedAt = true;
            }
            if (normalizeBranchId(cur['branchId'] as String?) == null &&
                !isThoughtTranscriptEntryType(type)) {
              flushImmediately = true;
            }
          }
        case HubDeltaOpKind.thoughtPatch:
          final idx = _findEntryIndex(sessionId, rec, op['entryId'] as String?);
          if (idx >= 0) {
            final cur = rec.entries[idx];
            if (op['completedAt'] is String) {
              cur['completedAt'] = op['completedAt'];
              cur['isStreaming'] = false;
            }
            if (op['durationMs'] is num) {
              cur['durationMs'] = (op['durationMs']! as num).toInt();
            }
            changed = true;
            if (_entryTouchesActivityTimestamp(cur)) {
              bumpUpdatedAt = true;
            }
          }
        case HubDeltaOpKind.toolCallPatch:
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final idx = rec.entries.lastIndexWhere(
            (e) =>
                (entryId != null && e['id'] == entryId) ||
                (toolCallId != null && e['toolCallId'] == toolCallId),
          );
          if (idx >= 0) {
            final cur = rec.entries[idx];
            applyRawToolCallPatchInPlace(cur, op);
            changed = true;
            if (_entryTouchesActivityTimestamp(cur)) {
              bumpUpdatedAt = true;
            }
            if (normalizeBranchId(cur['branchId'] as String?) == null &&
                (op['status'] == 'completed' || op['status'] == 'failed')) {
              flushImmediately = true;
            }
          }
        case HubDeltaOpKind.localShellPatch:
          final entryId = op['entryId'] as String?;
          final idx = _findEntryIndex(sessionId, rec, entryId);
          if (idx >= 0) {
            final cur = rec.entries[idx];
            if (op['exitCode'] is num) {
              cur['exitCode'] = (op['exitCode']! as num).toInt();
            }
            if (op['isRunning'] is bool) {
              cur['isRunning'] = op['isRunning'];
            }
            if (op['durationMs'] is num) {
              cur['durationMs'] = (op['durationMs']! as num).toInt();
            }
            changed = true;
            bumpUpdatedAt = true;
          }
        case HubDeltaOpKind.entryUpdate:
          final entryId = op['entryId'] as String?;
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final entry = _copyStringMap(rawEntry);
            normalizeRawToolCallEntryInPlace(entry);
            final targetId = entryId ?? (entry['id'] as String?);
            final idx = _findEntryIndex(sessionId, rec, targetId);
            if (idx >= 0) {
              rec.entries[idx] = entry;
            } else {
              rec.entries.add(entry);
              if (targetId != null && targetId.isNotEmpty) {
                _indexEntry(sessionId, targetId, rec.entries.length - 1);
              }
            }
            changed = true;
            if (_entryTouchesActivityTimestamp(entry)) {
              bumpUpdatedAt = true;
            }
            if (normalizeBranchId(entry['branchId'] as String?) == null ||
                ((entry['summaryOfBranchId'] as String?)?.trim().isNotEmpty ?? false)) {
              flushImmediately = true;
            }
          }
        case HubDeltaOpKind.planReplace:
          final parsedPlan = StreamingDeltaCoalescer.parsePlanSteps(
            op['entries'] ?? op['steps'] ?? op['plan'],
          );
          if (parsedPlan != null) {
            rec.plan = _copyMapList(parsedPlan);
            changed = true;
            bumpUpdatedAt = true;
          }
        case HubDeltaOpKind.usageUpdate:
          if (op['usage'] is Map) {
            rec.usage = _copyStringMap(op['usage']);
            changed = true;
          }
        case HubDeltaOpKind.configOptionsReplace:
          if (op['configOptions'] is List) {
            rec.configOptions = _copyMapList(op['configOptions']);
            for (final opt in rec.configOptions) {
              final id = (opt['id'] as String?)?.toLowerCase() ?? '';
              final cat = (opt['category'] as String?)?.toLowerCase() ?? '';
              if (id == 'mode' || cat == 'mode') {
                if (opt['currentValue'] == 'bypass-permissions') {
                  rec.bypassPermissions = true;
                }
              }
            }
            if (rec.agentId.isNotEmpty && rec.configOptions.isNotEmpty) {
              _cacheProviderConfigOptions(rec.agentId, rec.configOptions);
            }
            changed = true;
            flushImmediately = true;
          }
        case HubDeltaOpKind.commandsReplace:
          if (op['commands'] is List) {
            rec.availableCommands = _copyMapList(op['commands']);
            changed = true;
          }
        case HubDeltaOpKind.titleUpdate:
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null &&
              nextTitle.isNotEmpty &&
              rec.authoritativeCustomTitle == null) {
            rec.title = nextTitle;
            changed = true;
            flushImmediately = true;
          }
        case HubDeltaOpKind.sessionMetaUpdate:
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null &&
              nextTitle.isNotEmpty &&
              rec.authoritativeCustomTitle == null) {
            rec.title = nextTitle;
            changed = true;
            flushImmediately = true;
          }
          if (op['pinned'] is bool && rec.pinned != op['pinned']) {
            rec.pinned = op['pinned']! as bool;
            changed = true;
            flushImmediately = true;
          }
        case HubDeltaOpKind.statusUpdate:
          final nextStatus = op['status'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null &&
              nextTitle.isNotEmpty &&
              rec.authoritativeCustomTitle == null) {
            rec.title = nextTitle;
            changed = true;
          }
          if (isTerminalSessionStatus(nextStatus)) {
            final failed =
                nextStatus != null && nextStatus.trim().toLowerCase() != 'idle';
            final settled = settleOpenRawTranscriptEntries(
              rec.entries,
              mode: failed ? EntrySettleMode.failed : EntrySettleMode.completed,
              nowIso: nowIso,
            );
            var usageSettled = false;
            if (isUsageCompactionInProgress(rec.usage)) {
              rec.usage = settleUsageForTerminalState(rec.usage);
              usageSettled = true;
            }
            if (settled || usageSettled || _dirtyIds.contains(sessionId) || changed) {
              changed = true;
              flushImmediately = true;
            }
          }
        case HubDeltaOpKind.queueReplace:
          rec.queuedPrompts = _copyMapList(op['queuedPrompts']);
          rec.isQueuePaused = op['isPaused'] == true;
          final reason = (op['pauseReason'] as String?)?.trim();
          rec.queuePauseReason =
              (rec.isQueuePaused && reason != null && reason.isNotEmpty)
              ? reason
              : null;
          changed = true;
          flushImmediately = true;
        case HubDeltaOpKind.affinitiesReplace:
          if (op['providerAffinities'] is Map) {
            rec.providerAffinities = _copyStringMap(op['providerAffinities']);
            changed = true;
            flushImmediately = true;
          }
        case HubDeltaOpKind.sideBranchesReplace:
          final rawBranches = op['sideBranches'];
          if (rawBranches == null || rawBranches is List) {
            final prevBranches = rec.sideBranches;
            final nextBranches = _copyMapList(rawBranches);
            rec.sideBranches = nextBranches;
            changed = true;
            bumpUpdatedAt = true;
            if (hasNewlyLandedRawBranch(prevBranches, nextBranches)) {
              flushImmediately = true;
            }
          }
        case HubDeltaOpKind.subagentsReplace:
          final rawSubagents = op['subagents'];
          if (rawSubagents == null || rawSubagents is List) {
            rec.subagents = _copyMapList(rawSubagents);
            changed = true;
            bumpUpdatedAt = true;
          }
        case HubDeltaOpKind.steerStateUpdate ||
            HubDeltaOpKind.backgroundTasksReplace ||
            HubDeltaOpKind.goalUpdate ||
            HubDeltaOpKind.mainlineReset ||
            HubDeltaOpKind.mainlineUndoReset ||
            HubDeltaOpKind.branchHandlesReplace:
          break;
      }
    }

    if (changed) {
      rec.refreshLatestPreview();
      if (bumpUpdatedAt ||
          rec.updatedAt == null ||
          rec.updatedAt!.trim().isEmpty) {
        rec.updatedAt = nowIso;
      }
      _syncIndexFromRecord(rec);
      _markDirtyAndFlush(sessionId, immediate: flushImmediately);
      _markIndexDirty(immediate: false);
    }
  }

  void _ingestInventory(Map<String, Object?> payload) {
    final rawSessions = payload['sessions'];
    if (rawSessions is! List) return;
    for (final raw in rawSessions) {
      if (raw is! Map) continue;
      final map = raw.map((k, v) => MapEntry(k.toString(), v));
      final id = (map['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) continue;
      // Only mutate already-loaded records; never load cold sessions from disk
      // for non-authoritative `node.inventory` broadcasts.
      final rec = _records[id];
      if (rec != null && rec.applyInventoryHeader(map)) {
        _syncIndexFromRecord(rec);
        _markDirtyAndFlush(id, immediate: false);
        _markIndexDirty(immediate: false);
      }
    }
  }

  /// Removes [sessionId] from memory and schedules deletion of its JSON file.
  void deleteSession(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return;
    _flushTimers.remove(trimmed)?.cancel();
    _dirtyIds.remove(trimmed);
    _writeGenerationBySession[trimmed] =
        (_writeGenerationBySession[trimmed] ?? 0) + 1;
    _persistedOnDisk.remove(trimmed);
    _persistedSeqBySession.remove(trimmed);
    _records.remove(trimmed);
    _recordLru.remove(trimmed);
    _entryIndexBySession.remove(trimmed);
    final removedIndex = _index.remove(trimmed) != null;
    if (_sessionsDir.isEmpty) return;
    _writeQueue.enqueueDelete(
      p.join(_sessionsDir, safeFileNameForSession(trimmed)),
    );
    if (removedIndex) {
      _markIndexDirty(immediate: true);
    }
  }

  /// Flushes all pending dirty session records and lightweight index metadata
  /// and awaits queued async disk I/O.
  Future<void> flush() async {
    for (final timer in _flushTimers.values) {
      timer.cancel();
    }
    _flushTimers.clear();
    final pending = _dirtyIds.toList(growable: false);
    _dirtyIds.clear();
    for (final id in pending) {
      _enqueueSessionWrite(id);
    }
    await _writeQueue.flush();
    _indexFlushTimer?.cancel();
    _indexFlushTimer = null;
    if (_indexDirty) {
      _indexDirty = false;
      _enqueueIndexWrite();
    }
    await _indexWriteQueue.flush();
  }

  /// Backward-compatible alias for [flush].
  Future<void> flushAll() => flush();

  /// Returns `true` when [sessionId] still has an unflushed debounced write
  /// waiting in memory rather than already handed off to the async write queue.
  @visibleForTesting
  bool hasPendingDebouncedFlush(String sessionId) =>
      _flushTimers.containsKey(sessionId) || _dirtyIds.contains(sessionId);

  void _markIndexDirty({required bool immediate}) {
    if (_disposed || _sessionsDir.isEmpty) return;
    _indexDirty = true;
    if (immediate || indexFlushDebounce <= Duration.zero) {
      _indexFlushTimer?.cancel();
      _indexFlushTimer = null;
      _indexDirty = false;
      _enqueueIndexWrite();
      return;
    }
    _indexFlushTimer?.cancel();
    _indexFlushTimer = Timer(indexFlushDebounce, () {
      _indexFlushTimer = null;
      if (_disposed || !_indexDirty) return;
      _indexDirty = false;
      _enqueueIndexWrite();
    });
  }

  void _enqueueIndexWrite() {
    if (_sessionsDir.isEmpty) return;
    final payload = jsonEncode(<String, Object?>{
      'indexVersion': LocalSessionIndexEntry.currentIndexSchemaVersion,
      'entries': _index.values
          .map((e) => e.toJson())
          .toList(growable: false),
    });
    _indexWriteEnqueueCount++;
    _indexWriteQueue.enqueueWrite(
      p.join(_sessionsDir, _sessionsIndexFileName),
      payload,
    );
  }

  void _markDirtyAndFlush(String sessionId, {required bool immediate}) {
    if (_disposed || _sessionsDir.isEmpty) return;
    _writeGenerationBySession[sessionId] =
        (_writeGenerationBySession[sessionId] ?? 0) + 1;
    _persistedOnDisk.remove(sessionId);
    _dirtyIds.add(sessionId);
    if (immediate || flushDebounce <= Duration.zero) {
      _flushTimers.remove(sessionId)?.cancel();
      _dirtyIds.remove(sessionId);
      _enqueueSessionWrite(sessionId);
      return;
    }
    _flushTimers[sessionId]?.cancel();
    _flushTimers[sessionId] = Timer(flushDebounce, () {
      _flushTimers.remove(sessionId);
      if (_disposed) return;
      if (_dirtyIds.remove(sessionId)) {
        _enqueueSessionWrite(sessionId);
      }
    });
  }

  void _enqueueSessionWrite(String sessionId) {
    final rec = _records[sessionId];
    if (rec == null || _sessionsDir.isEmpty) return;
    final gen = _writeGenerationBySession[sessionId] ?? 0;
    final dirEpoch = _directoryEpoch;
    final writtenSeq = rec.seq;
    final filePath = _sessionFilePath(sessionId);
    _diskWriteEnqueueCount++;
    _writeQueue.enqueueWrite(
      filePath,
      jsonEncode(rec.toJson()),
      onWritten: () {
        if (_disposed || _directoryEpoch != dirEpoch) return;
        if (_writeGenerationBySession[sessionId] == gen &&
            !_dirtyIds.contains(sessionId) &&
            !_flushTimers.containsKey(sessionId) &&
            _records.containsKey(sessionId)) {
          _persistedOnDisk.add(sessionId);
          _persistedSeqBySession[sessionId] = writtenSeq;
          final currentRec = _records[sessionId];
          if (currentRec != null) {
            try {
              final stat = File(filePath).statSync();
              _syncIndexFromRecord(
                currentRec,
                fileSizeBytes: stat.size,
                fileModifiedMs: stat.modified.millisecondsSinceEpoch,
              );
              _markIndexDirty(immediate: false);
            } catch (_) {
              // Best-effort stat update (e.g. virtual test write overrides).
            }
          }
          if (!_retainAllRecordsForLoadAll) {
            _evictOverflowRecordsIfClean();
          }
        }
      },
    );
  }

  void dispose() {
    if (_disposed) return;
    unawaited(flush());
    _indexFlushTimer?.cancel();
    _indexFlushTimer = null;
    _entryIndexBySession.clear();
    _recordLru.clear();
    _disposed = true;
  }
}

bool _snapshotMatchesExistingRecord({
  required LocalSessionRecord existing,
  required Map<String, Object?> payload,
  required bool hasEntriesField,
  required Object? rawEntries,
  required int incomingEntryCount,
  required String agentId,
  required String? projectId,
  required String workspacePath,
  required String title,
  required String? customTitle,
  required bool pinned,
  required String createdAt,
  required String updatedAt,
  required int seq,
  required bool bypassPermissions,
  required bool isQueuePaused,
  required String? queuePauseReason,
}) {
  // Fast O(1) short-circuit on sequence, counts, and scalar metadata.
  if (existing.seq != seq ||
      existing.entries.length != incomingEntryCount ||
      existing.agentId != agentId ||
      _normNullableString(existing.projectId) != _normNullableString(projectId) ||
      existing.workspacePath != workspacePath ||
      existing.title != title ||
      _normNullableString(existing.customTitle) !=
          _normNullableString(customTitle) ||
      existing.pinned != pinned ||
      !_isoTimestampsEqual(existing.createdAt, createdAt) ||
      !_isoTimestampsEqual(existing.updatedAt, updatedAt) ||
      existing.bypassPermissions != bypassPermissions ||
      existing.isQueuePaused != isQueuePaused ||
      _normNullableString(existing.queuePauseReason) !=
          _normNullableString(queuePauseReason)) {
    return false;
  }

  // Compare small metadata collections before scanning transcript entries.
  if (payload.containsKey('plan') &&
      !_rawMapListEquals(existing.plan, payload['plan'])) {
    return false;
  }
  if (payload.containsKey('configOptions') &&
      !_rawMapListEquals(
        existing.configOptions,
        payload['configOptions'],
        defaultValues: _kDefaultConfigOptionValues,
      )) {
    return false;
  }
  if (payload.containsKey('availableCommands') &&
      !_rawMapListEquals(
        existing.availableCommands,
        payload['availableCommands'],
      )) {
    return false;
  }
  if (payload.containsKey('providerAffinities') &&
      !_rawStringMapEquals(
        existing.providerAffinities,
        payload['providerAffinities'],
      )) {
    return false;
  }
  if (!_rawMapListEquals(existing.sideBranches, payload['sideBranches'])) {
    return false;
  }
  if (!_rawMapListEquals(existing.subagents, payload['subagents'])) {
    return false;
  }
  if (!_rawMapListEquals(existing.queuedPrompts, payload['queuedPrompts'])) {
    return false;
  }
  final rawUsage = payload['usage'];
  if (rawUsage is Map) {
    final existingUsage = existing.usage;
    if (existingUsage == null || !_usageEquals(existingUsage, rawUsage)) {
      return false;
    }
  }

  if (!hasEntriesField) return true;
  return _rawEntriesListEquals(existing.entries, rawEntries);
}

bool _recordsStructurallyEqual(
  LocalSessionRecord existing,
  LocalSessionRecord next,
) {
  if (existing.seq != next.seq ||
      existing.entries.length != next.entries.length ||
      existing.agentId != next.agentId ||
      _normNullableString(existing.projectId) !=
          _normNullableString(next.projectId) ||
      existing.workspacePath != next.workspacePath ||
      existing.title != next.title ||
      _normNullableString(existing.customTitle) !=
          _normNullableString(next.customTitle) ||
      existing.pinned != next.pinned ||
      !_isoTimestampsEqual(existing.createdAt, next.createdAt) ||
      !_isoTimestampsEqual(existing.updatedAt, next.updatedAt) ||
      existing.bypassPermissions != next.bypassPermissions ||
      existing.isQueuePaused != next.isQueuePaused ||
      _normNullableString(existing.queuePauseReason) !=
          _normNullableString(next.queuePauseReason)) {
    return false;
  }
  if (!_jsonMapListEquals(existing.plan, next.plan) ||
      !_jsonMapListEquals(
        existing.configOptions,
        next.configOptions,
        defaultValues: _kDefaultConfigOptionValues,
      ) ||
      !_jsonMapListEquals(existing.availableCommands, next.availableCommands) ||
      !_jsonMapEquals(existing.providerAffinities, next.providerAffinities) ||
      !_jsonMapListEquals(existing.sideBranches, next.sideBranches) ||
      !_jsonMapListEquals(existing.subagents, next.subagents) ||
      !_jsonMapListEquals(existing.queuedPrompts, next.queuedPrompts)) {
    return false;
  }
  if (existing.usage == null) {
    if (next.usage != null) return false;
  } else if (next.usage == null ||
      !_usageEquals(existing.usage!, next.usage!)) {
    return false;
  }
  final len = existing.entries.length;
  if (len == 0) return true;
  if (!_jsonMapEquals(
    existing.entries[len - 1],
    next.entries[len - 1],
    defaultFalseKeys: _kDefaultFalseEntryKeys,
  )) {
    return false;
  }
  for (var i = 0; i < len - 1; i++) {
    if (!_jsonMapEquals(
      existing.entries[i],
      next.entries[i],
      defaultFalseKeys: _kDefaultFalseEntryKeys,
    )) {
      return false;
    }
  }
  return true;
}

bool _rawEntriesListEquals(
  List<Map<String, Object?>> existing,
  Object? rawIncoming,
) {
  if (rawIncoming is! List) return existing.isEmpty;
  if (rawIncoming.length != existing.length) return false;
  final len = existing.length;
  if (len == 0) return true;
  // Check the tail entry first for O(1) fast-fail on live turn updates.
  if (!_rawEntryEqualsExisting(existing[len - 1], rawIncoming[len - 1])) {
    return false;
  }
  for (var i = 0; i < len - 1; i++) {
    if (!_rawEntryEqualsExisting(existing[i], rawIncoming[i])) {
      return false;
    }
  }
  return true;
}

bool _rawEntryEqualsExisting(
  Map<String, Object?> existingEntry,
  Object? rawIncoming,
) {
  if (rawIncoming is! Map) return false;
  if (rawIncoming['type'] == 'tool_call') {
    final normalized = <String, Object?>{
      for (final e in rawIncoming.entries) e.key.toString(): e.value,
    };
    normalizeRawToolCallEntryInPlace(normalized);
    return _jsonMapEquals(
      existingEntry,
      normalized,
      defaultFalseKeys: _kDefaultFalseEntryKeys,
    );
  }
  return _jsonMapEquals(
    existingEntry,
    rawIncoming,
    defaultFalseKeys: _kDefaultFalseEntryKeys,
  );
}

bool _rawMapListEquals(
  List<Map<String, Object?>> existing,
  Object? rawIncoming, {
  Map<String, Object?>? defaultValues,
}) {
  if (rawIncoming is! List) return existing.isEmpty;
  if (rawIncoming.length != existing.length) return false;
  for (var i = 0; i < existing.length; i++) {
    final item = rawIncoming[i];
    if (item is! Map ||
        !_jsonMapEquals(existing[i], item, defaultValues: defaultValues)) {
      return false;
    }
  }
  return true;
}

bool _rawStringMapEquals(
  Map<String, Object?> existing,
  Object? rawIncoming,
) {
  if (rawIncoming is! Map) return existing.isEmpty;
  return _jsonMapEquals(existing, rawIncoming);
}

bool _jsonMapListEquals(
  List<Map<String, Object?>> a,
  List<Map<String, Object?>> b, {
  Map<String, Object?>? defaultValues,
}) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_jsonMapEquals(a[i], b[i], defaultValues: defaultValues)) return false;
  }
  return true;
}

const Set<String> _kDefaultFalseEntryKeys = <String>{
  'isStreaming',
  'isRunning',
  'detached',
  'isError',
  'contextDelivered',
};

const Map<String, Object?> _kDefaultConfigOptionValues = <String, Object?>{
  'type': 'select',
};

const Set<String> _kDefaultFalseUsageKeys = <String>{
  'compactionInProgress',
  'compaction_in_progress',
  'contextUsagePendingRefresh',
  'context_usage_pending_refresh',
};

String? _normNullableString(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

bool _isoTimestampsEqual(String? a, String? b) {
  if (a == b) return true;
  final na = _normNullableString(a);
  final nb = _normNullableString(b);
  if (na == nb) return true;
  if (na == null || nb == null) return false;
  final pa = DateTime.tryParse(na);
  final pb = DateTime.tryParse(nb);
  if (pa == null || pb == null) return false;
  return pa.toUtc() == pb.toUtc();
}

bool _usageEquals(Map<Object?, Object?> a, Map<Object?, Object?> b) =>
    _jsonMapEquals(a, b, defaultFalseKeys: _kDefaultFalseUsageKeys);

bool _isOmittedEquivalent(
  Object? key,
  Object? value,
  Set<String>? defaultFalseKeys,
  Map<String, Object?>? defaultValues,
) {
  if (value == null) return true;
  if (value is List && value.isEmpty) return true;
  if (value is Map && value.isEmpty) return true;
  if (key is String) {
    if (defaultFalseKeys != null &&
        value == false &&
        defaultFalseKeys.contains(key)) {
      return true;
    }
    if (defaultValues != null &&
        defaultValues.containsKey(key) &&
        defaultValues[key] == value) {
      return true;
    }
  }
  return false;
}

bool _jsonMapEquals(
  Map<Object?, Object?> a,
  Map<Object?, Object?> b, {
  Set<String>? defaultFalseKeys,
  Map<String, Object?>? defaultValues,
}) {
  if (identical(a, b)) return true;
  var aSignificant = 0;
  for (final entry in a.entries) {
    final key = entry.key;
    final aVal = entry.value;
    if (_isOmittedEquivalent(key, aVal, defaultFalseKeys, defaultValues)) {
      continue;
    }
    aSignificant++;
    final bVal = b[key];
    if (bVal == null || !_jsonValueEquals(aVal, bVal)) {
      return false;
    }
  }
  var bSignificant = 0;
  for (final entry in b.entries) {
    if (_isOmittedEquivalent(
      entry.key,
      entry.value,
      defaultFalseKeys,
      defaultValues,
    )) {
      continue;
    }
    bSignificant++;
    if (bSignificant > aSignificant) return false;
  }
  return aSignificant == bSignificant;
}

bool _jsonListEquals(List<Object?> a, List<Object?> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_jsonValueEquals(a[i], b[i])) return false;
  }
  return true;
}

bool _jsonValueEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  if (a is Map && b is Map) return _jsonMapEquals(a, b);
  if (a is List && b is List) return _jsonListEquals(a, b);
  if (a == b) return true;
  if (a is String &&
      b is String &&
      a.length >= 19 &&
      b.length >= 19 &&
      a.contains('T') &&
      b.contains('T')) {
    final pa = DateTime.tryParse(a);
    final pb = DateTime.tryParse(b);
    if (pa != null && pb != null) {
      return pa.toUtc() == pb.toUtc();
    }
  }
  return false;
}

Map<String, Object?> _copyStringMap(Object? raw) =>
    copyLocalSessionStringMap(raw);

List<Map<String, Object?>> _copyMapList(Object? raw) =>
    copyLocalSessionMapList(raw);
