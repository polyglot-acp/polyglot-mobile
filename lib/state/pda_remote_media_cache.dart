// Async dart:io calls are intentional in this disk cache so directory scans,
// stat/exists probes, and LRU eviction never block the Flutter UI isolate.
// ignore_for_file: avoid_slow_async_io

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_image_magic_sniffer.dart' as magic;

/// Fetches raw binary file bytes from a remote Relay Hub node over HTTP.
typedef RemoteFileBytesFetcher =
    Future<HubRemoteFileBytesResult> Function({
      required String nodeId,
      required String path,
      String? workspacePath,
      int? maxWidth,
      String? ifNoneMatch,
    });

/// Fetches raw binary image asset bytes for an expanded ADR 0007
/// `ImageAssetRef` from a remote Relay Hub node over HTTP (`entry_asset`).
typedef RemoteEntryAssetBytesFetcher =
    Future<HubRemoteFileBytesResult> Function({
      required String nodeId,
      required String sessionId,
      required String entryId,
      required String assetId,
      String? traceEntryId,
      int? maxWidth,
      String? ifNoneMatch,
    });

/// Cached remote media payload stored on local disk.
@immutable
final class PdaCachedRemoteMedia {
  const PdaCachedRemoteMedia({
    required this.file,
    required this.mimeType,
    required this.byteSize,
    required this.isAnimatedGif,
    this.etag,
  });

  /// Local disk cache file holding the streamed raw bytes.
  final File file;

  /// Resolved MIME type of the cached asset.
  final String mimeType;

  /// Byte length of the cached file on disk.
  final int byteSize;

  /// True when the asset is an animated/static GIF whose original bytes must
  /// not be downscaled or stripped of animation frames.
  final bool isAnimatedGif;

  /// Optional ETag header returned by the Relay Hub stream.
  final String? etag;
}

final class _CachedEntryMeta {
  const _CachedEntryMeta({required this.generation, this.etag});

  final int generation;
  final String? etag;
}

/// Bounded on-device remote media loader and SHA-256 LRU disk cache.
///
/// Streams binary image payloads via [RemoteFileBytesFetcher] (zero Base64),
/// verifies image MIME and magic header bytes before persisting, writes
/// immutable `<key>.<gen>.bin` versioned files so Flutter's `ImageCache` never
/// serves stale textures across any decode width, deduplicates concurrent
/// in-flight requests, enforces a concurrency semaphore ([maxConcurrent],
/// default 3), and evicts least-recently-used entries asynchronously above
/// [maxCacheBytes] or [maxCacheFiles].
final class PdaRemoteMediaCache {
  PdaRemoteMediaCache({
    required this.fetcher,
    this.entryAssetFetcher,
    Future<Directory> Function()? cacheDirProvider,
    this.maxConcurrent = 3,
    this.maxCacheBytes = 100 * 1024 * 1024,
    this.maxCacheFiles = 200,
    @visibleForTesting Future<void> Function(File tmpFile, File targetFile)?
    atomicRenameForTest,
  }) : assert(maxConcurrent > 0),
       assert(maxCacheBytes > 0),
       assert(maxCacheFiles > 0),
       _cacheDirProvider = cacheDirProvider ?? getTemporaryDirectory,
       _atomicRenameOverride = atomicRenameForTest;

  static const String _kSubdirName = 'remote_media';
  static final RegExp _versionedBinNameRe = RegExp(
    r'^([0-9a-fA-F]{64})\.(\d+)\.bin$',
  );

  // Process-wide monotonic generation counter (O(1) memory) so every new
  // versioned `<key>.<gen>.bin` path is strictly unique within the process even
  // after LRU eviction deletes the disk metadata sidecar.
  static int _monotonicGen = 0;

  /// Underlying HTTP binary stream fetcher used on disk cache misses.
  final RemoteFileBytesFetcher fetcher;

  /// Optional HTTP binary stream fetcher for ADR 0007 `entry_asset` images.
  final RemoteEntryAssetBytesFetcher? entryAssetFetcher;
  final Future<Directory> Function() _cacheDirProvider;
  final Future<void> Function(File tmpFile, File targetFile)?
  _atomicRenameOverride;

  /// Maximum simultaneous HTTP binary stream fetches allowed on this device.
  final int maxConcurrent;

  /// Maximum total byte footprint retained in `<cacheDir>/remote_media/`.
  final int maxCacheBytes;

  /// Maximum file count retained in `<cacheDir>/remote_media/`.
  final int maxCacheFiles;

  final Map<String, Future<PdaCachedRemoteMedia>> _inFlight =
      <String, Future<PdaCachedRemoteMedia>>{};
  final Map<String, Future<PdaCachedRemoteMedia?>> _revalidating =
      <String, Future<PdaCachedRemoteMedia?>>{};
  final Set<String> _validatedKeysThisSession = <String>{};
  final Map<String, int> _protectedFileRefCounts = <String, int>{};
  final Set<String> _activeTmpNames = <String>{};
  final Map<String, Future<void>> _persistChainByKey = <String, Future<void>>{};
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  Future<void>? _evictionChain;
  int _activeFetches = 0;
  int _tmpSeq = 0;
  Directory? _resolvedDir;

  /// Resets the process-wide monotonic generation counter for cold-restart
  /// regression tests.
  @visibleForTesting
  static void resetGenerationCounterForTest() {
    _monotonicGen = 0;
  }

  /// Number of HTTP fetches currently executing inside the semaphore.
  @visibleForTesting
  int get activeFetchCount => _activeFetches;

  /// Number of distinct deduplicated fetch futures currently in flight.
  @visibleForTesting
  int get inFlightCount => _inFlight.length;

  /// Returns true when the cached entry for this request has not yet been
  /// validated against the remote node during this app session.
  bool needsRevalidation({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
  }) {
    final cleanNodeId = nodeId.trim();
    final cleanPath = path.trim();
    if (cleanNodeId.isEmpty || cleanPath.isEmpty) return false;
    final key = cacheKeyFor(
      nodeId: cleanNodeId,
      path: cleanPath,
      workspacePath: workspacePath?.trim(),
      maxWidth: maxWidth,
    );
    return !_validatedKeysThisSession.contains(key);
  }

  /// Reports whether a non-empty cached media file already exists on disk for
  /// this remote request.
  Future<bool> hasCachedFile({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanPath = path.trim();
    if (cleanNodeId.isEmpty || cleanPath.isEmpty) return false;
    final key = cacheKeyFor(
      nodeId: cleanNodeId,
      path: cleanPath,
      workspacePath: workspacePath?.trim(),
      maxWidth: maxWidth,
    );
    final cacheDir = await _ensureCacheDir();
    final active = await _resolveActiveCachedEntry(cacheDir, key);
    return active != null;
  }

  /// Computes the deterministic SHA-256 cache key for a remote file request.
  String cacheKeyFor({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
  }) {
    final normalizedPath = path.trim();
    final normalizedWs = workspacePath?.trim() ?? '';
    final effectiveWidth = _effectiveMaxWidth(normalizedPath, maxWidth);
    final raw =
        '${nodeId.trim()}\u0000$normalizedWs\u0000$normalizedPath\u0000${effectiveWidth ?? 'orig'}';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  /// Computes the deterministic SHA-256 cache key for an ADR 0007
  /// `entry_asset` image request.
  String entryAssetCacheKeyFor({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
  }) {
    final effectiveWidth = (maxWidth != null && maxWidth > 0) ? maxWidth : null;
    final raw =
        'entry_asset\u0000${nodeId.trim()}\u0000${sessionId.trim()}\u0000'
        '${entryId.trim()}\u0000${traceEntryId?.trim() ?? ''}\u0000'
        '${assetId.trim()}\u0000${effectiveWidth ?? 'orig'}';
    return sha256.convert(utf8.encode(raw)).toString();
  }

  /// Resolves an expanded remote `ImageAssetRef` (`entry_asset`) from the
  /// local disk cache or streams it over HTTP via [entryAssetFetcher].
  Future<PdaCachedRemoteMedia> fetchEntryAsset({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
  }) {
    final cleanNodeId = nodeId.trim();
    final cleanSessionId = sessionId.trim();
    final cleanEntryId = entryId.trim();
    final cleanAssetId = assetId.trim();
    final cleanTraceId = traceEntryId?.trim();
    if (cleanNodeId.isEmpty ||
        cleanSessionId.isEmpty ||
        cleanEntryId.isEmpty ||
        cleanAssetId.isEmpty) {
      return Future<PdaCachedRemoteMedia>.error(
        ArgumentError('nodeId, sessionId, entryId, and assetId must be non-empty'),
      );
    }
    final assetFetcher = entryAssetFetcher;
    if (assetFetcher == null) {
      return Future<PdaCachedRemoteMedia>.error(
        const HubRelayException(
          'Remote entry asset loader is not configured.',
          code: 'unsupported_transport',
        ),
      );
    }

    final effectiveWidth = (maxWidth != null && maxWidth > 0) ? maxWidth : null;
    final key = entryAssetCacheKeyFor(
      nodeId: cleanNodeId,
      sessionId: cleanSessionId,
      entryId: cleanEntryId,
      assetId: cleanAssetId,
      traceEntryId: cleanTraceId,
      maxWidth: effectiveWidth,
    );
    return _fetchSingleFlight(
      key: key,
      pathLabel: cleanAssetId,
      fetchBytes: () => assetFetcher(
        nodeId: cleanNodeId,
        sessionId: cleanSessionId,
        entryId: cleanEntryId,
        assetId: cleanAssetId,
        traceEntryId: (cleanTraceId != null && cleanTraceId.isNotEmpty)
            ? cleanTraceId
            : null,
        maxWidth: effectiveWidth,
      ),
    );
  }

  /// Resolves a remote media file from the local disk cache or streams it from
  /// the Relay Hub over HTTP when absent.
  ///
  /// Animated GIF paths automatically clear [maxWidth] so original frames are
  /// preserved verbatim.
  Future<PdaCachedRemoteMedia> fetch({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
  }) {
    final cleanNodeId = nodeId.trim();
    final cleanPath = path.trim();
    final cleanWorkspace = workspacePath?.trim();
    if (cleanNodeId.isEmpty || cleanPath.isEmpty) {
      return Future<PdaCachedRemoteMedia>.error(
        ArgumentError('nodeId and path must be non-empty'),
      );
    }

    final effectiveWidth = _effectiveMaxWidth(cleanPath, maxWidth);
    final key = cacheKeyFor(
      nodeId: cleanNodeId,
      path: cleanPath,
      workspacePath: cleanWorkspace,
      maxWidth: effectiveWidth,
    );

    return _fetchSingleFlight(
      key: key,
      pathLabel: cleanPath,
      fetchBytes: () => fetcher(
        nodeId: cleanNodeId,
        path: cleanPath,
        workspacePath: (cleanWorkspace != null && cleanWorkspace.isNotEmpty)
            ? cleanWorkspace
            : null,
        maxWidth: effectiveWidth,
      ),
    );
  }

  Future<PdaCachedRemoteMedia> _fetchSingleFlight({
    required String key,
    required String pathLabel,
    required Future<HubRemoteFileBytesResult> Function() fetchBytes,
  }) {
    final existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    late final Future<PdaCachedRemoteMedia> future;
    future = _resolveOrFetch(
      key: key,
      pathLabel: pathLabel,
      fetchBytes: fetchBytes,
      onDone: () {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
      },
    );
    _inFlight[key] = future;
    return future;
  }

  Future<PdaCachedRemoteMedia> _resolveOrFetch({
    required String key,
    required String pathLabel,
    required Future<HubRemoteFileBytesResult> Function() fetchBytes,
    required void Function() onDone,
  }) async {
    try {
      final cacheDir = await _ensureCacheDir();

      // Fast path: disk cache hit returns immediately without taking a network
      // semaphore slot (stale-while-revalidate happens asynchronously).
      final fastHit = await _readCachedMediaIfPresent(cacheDir, key, pathLabel);
      if (fastHit != null) {
        return fastHit;
      }

      await _acquireSlot();
      try {
        // Re-check disk in case another call populated the file while queued.
        final queuedHit = await _readCachedMediaIfPresent(
          cacheDir,
          key,
          pathLabel,
        );
        if (queuedHit != null) {
          return queuedHit;
        }

        final result = await fetchBytes();
        return await _persistValidatedResult(
          cacheDir: cacheDir,
          key: key,
          path: pathLabel,
          result: result,
        );
      } finally {
        _releaseSlot();
      }
    } finally {
      onDone();
    }
  }

  /// Revalidates a cached remote media entry against the target node using
  /// HTTP `If-None-Match`.
  ///
  /// Returns `null` when the remote node responds `304 Not Modified` (leaving
  /// the cached disk bytes untouched), or writes a brand-new immutable
  /// `<key>.<gen+1>.bin` file and returns the refreshed [PdaCachedRemoteMedia]
  /// when the remote file changed and streamed `200`.
  Future<PdaCachedRemoteMedia?> revalidate({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
  }) {
    final cleanNodeId = nodeId.trim();
    final cleanPath = path.trim();
    final cleanWorkspace = workspacePath?.trim();
    if (cleanNodeId.isEmpty || cleanPath.isEmpty) {
      return Future<PdaCachedRemoteMedia?>.value(null);
    }

    final effectiveWidth = _effectiveMaxWidth(cleanPath, maxWidth);
    final key = cacheKeyFor(
      nodeId: cleanNodeId,
      path: cleanPath,
      workspacePath: cleanWorkspace,
      maxWidth: effectiveWidth,
    );

    final existing = _revalidating[key];
    if (existing != null) {
      return existing;
    }

    late final Future<PdaCachedRemoteMedia?> future;
    future = _runRevalidate(
      key: key,
      nodeId: cleanNodeId,
      path: cleanPath,
      workspacePath: (cleanWorkspace != null && cleanWorkspace.isNotEmpty)
          ? cleanWorkspace
          : null,
      maxWidth: effectiveWidth,
      onDone: () {
        if (identical(_revalidating[key], future)) {
          _revalidating.remove(key);
        }
      },
    );
    _revalidating[key] = future;
    return future;
  }

  Future<PdaCachedRemoteMedia?> _runRevalidate({
    required String key,
    required String nodeId,
    required String path,
    required String? workspacePath,
    required int? maxWidth,
    required void Function() onDone,
  }) async {
    try {
      final cacheDir = await _ensureCacheDir();
      final metaFile = _metaFileFor(cacheDir, key);
      final storedMeta = await _readStoredMeta(metaFile);

      await _acquireSlot();
      try {
        final result = await fetcher(
          nodeId: nodeId,
          path: path,
          workspacePath: workspacePath,
          maxWidth: maxWidth,
          ifNoneMatch: storedMeta?.etag,
        );

        if (result.notModified) {
          if (storedMeta != null) {
            final currentFile = _versionedFileFor(
              cacheDir,
              key,
              storedMeta.generation,
            );
            final incomingEtag = result.etag?.trim();
            await _withKeyPersistLock(key, () async {
              final latestMeta = await _readStoredMeta(metaFile);
              if (latestMeta == null ||
                  latestMeta.generation != storedMeta.generation ||
                  !await currentFile.exists()) {
                return;
              }
              await _touchBestEffort(currentFile);
              if (incomingEtag != null &&
                  incomingEtag.isNotEmpty &&
                  latestMeta.etag != incomingEtag) {
                await _writeStoredMeta(
                  cacheDir,
                  key,
                  generation: latestMeta.generation,
                  etag: incomingEtag,
                );
              }
            });
          }
          _validatedKeysThisSession.add(key);
          return null;
        }

        return await _persistValidatedResult(
          cacheDir: cacheDir,
          key: key,
          path: path,
          result: result,
        );
      } finally {
        _releaseSlot();
      }
    } finally {
      onDone();
    }
  }

  Future<PdaCachedRemoteMedia> _persistValidatedResult({
    required Directory cacheDir,
    required String key,
    required String path,
    required HubRemoteFileBytesResult result,
  }) async {
    final bytes = result.bytes;
    if (bytes.isEmpty) {
      throw const FormatException('Remote file stream returned empty body.');
    }

    final verifiedMime = _validateImagePayload(
      declaredMime: result.mimeType,
      bytes: bytes,
    );

    String? protectedFileName;
    var handedOffToEviction = false;
    try {
      final persisted = await _withKeyPersistLock(key, () async {
        final metaFile = _metaFileFor(cacheDir, key);
        final prevMeta = await _readStoredMeta(metaFile);
        final nextGen = _nextGeneration(prevMeta?.generation ?? 0);
        final newFileName = '$key.$nextGen.bin';
        final newFile = File(p.join(cacheDir.path, newFileName));

        // Protect the target filename BEFORE writing it to disk so a concurrent
        // eviction from another fetch can never delete it between rename and
        // metadata commit.
        _protectFile(newFileName);
        protectedFileName = newFileName;

        await _writeAtomicBytes(cacheDir, newFile, bytes);
        final metaOk = await _writeStoredMeta(
          cacheDir,
          key,
          generation: nextGen,
          etag: result.etag,
        );
        if (!metaOk) {
          await _deleteBestEffort(newFile);
          throw FileSystemException(
            'Failed to persist remote media metadata index.',
            metaFile.path,
          );
        }
        _validatedKeysThisSession.add(key);

        if (prevMeta != null && prevMeta.generation != nextGen) {
          final prevFile = _versionedFileFor(
            cacheDir,
            key,
            prevMeta.generation,
          );
          unawaited(_deleteBestEffort(prevFile));
        }
        // Sweep any legacy unversioned files left by older app builds.
        unawaited(_deleteBestEffort(File(p.join(cacheDir.path, '$key.bin'))));
        unawaited(_deleteBestEffort(File(p.join(cacheDir.path, '$key.etag'))));

        return (file: newFile, fileName: newFileName);
      });

      handedOffToEviction = true;
      await _scheduleEviction(
        cacheDir,
        protectedFileName: persisted.fileName,
        alreadyProtected: true,
      );

      return PdaCachedRemoteMedia(
        file: persisted.file,
        mimeType: verifiedMime,
        byteSize: bytes.length,
        isAnimatedGif: isGifMimeOrBytes(verifiedMime, bytes, path: path),
        etag: result.etag,
      );
    } finally {
      if (protectedFileName != null && !handedOffToEviction) {
        _unprotectFile(protectedFileName!);
      }
    }
  }

  Future<T> _withKeyPersistLock<T>(String key, Future<T> Function() action) {
    final prev = _persistChainByKey[key];
    final Future<T> run = prev == null
        ? action()
        : prev.then((_) => action(), onError: (_, _) => action());
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_, _) {}).whenComplete(() {
      if (identical(_persistChainByKey[key], tail)) {
        _persistChainByKey.remove(key);
      }
    });
    _persistChainByKey[key] = tail;
    return run;
  }

  Future<PdaCachedRemoteMedia?> _readCachedMediaIfPresent(
    Directory cacheDir,
    String key,
    String path,
  ) async {
    final active = await _resolveActiveCachedEntry(cacheDir, key);
    if (active == null) return null;
    await _touchBestEffort(active.file);
    final header = await _readHeaderBytes(active.file, 512);
    final sniffedMime = sniffImageMimeType(header, fallbackPath: path);
    return PdaCachedRemoteMedia(
      file: active.file,
      mimeType: sniffedMime,
      byteSize: active.size,
      isAnimatedGif: isGifMimeOrBytes(sniffedMime, header, path: path),
      etag: active.etag,
    );
  }

  Future<({File file, int size, int generation, String? etag})?>
  _resolveActiveCachedEntry(Directory cacheDir, String key) async {
    final meta = await _readStoredMeta(_metaFileFor(cacheDir, key));
    if (meta == null || meta.generation <= 0) return null;
    final file = _versionedFileFor(cacheDir, key, meta.generation);
    try {
      if (!await file.exists()) return null;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
        return null;
      }
      return (
        file: file,
        size: stat.size,
        generation: meta.generation,
        etag: meta.etag,
      );
    } on FileSystemException {
      return null;
    }
  }

  static void _observeGeneration(int gen) {
    if (gen > _monotonicGen) {
      _monotonicGen = gen;
    }
  }

  static int _nextGeneration(int existingDiskGen) {
    _observeGeneration(existingDiskGen);
    _monotonicGen++;
    return _monotonicGen;
  }

  static File _versionedFileFor(Directory cacheDir, String key, int gen) =>
      File(p.join(cacheDir.path, '$key.$gen.bin'));

  static File _metaFileFor(Directory cacheDir, String key) =>
      File(p.join(cacheDir.path, '$key.meta'));

  Future<void> _writeAtomicBytes(
    Directory cacheDir,
    File targetFile,
    List<int> bytes,
  ) async {
    final baseName = p.basename(targetFile.path);
    final tmpName = '$baseName.tmp.${++_tmpSeq}';
    final tmpFile = File(p.join(cacheDir.path, tmpName));
    _activeTmpNames.add(tmpName);
    var renamed = false;
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      await _renameAtomic(tmpFile, targetFile);
      renamed = true;
    } finally {
      if (!renamed) {
        await _deleteBestEffort(tmpFile);
      }
      _activeTmpNames.remove(tmpName);
    }
  }

  Future<void> _renameAtomic(File tmpFile, File targetFile) async {
    final override = _atomicRenameOverride;
    if (override != null) {
      await override(tmpFile, targetFile);
      return;
    }
    try {
      await tmpFile.rename(targetFile.path);
    } on FileSystemException {
      // Windows rename fails if the target already exists; replace cleanly.
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(targetFile.path);
    }
  }

  Future<_CachedEntryMeta?> _readStoredMeta(File metaFile) async {
    try {
      if (!await metaFile.exists()) return null;
      final raw = (await metaFile.readAsString()).trim();
      if (raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final genRaw = decoded['gen'];
      final gen = genRaw is int ? genRaw : (genRaw is num ? genRaw.toInt() : 0);
      if (gen <= 0) return null;
      _observeGeneration(gen);
      final etagRaw = decoded['etag'];
      final etag = etagRaw is String && etagRaw.trim().isNotEmpty
          ? etagRaw.trim()
          : null;
      return _CachedEntryMeta(generation: gen, etag: etag);
    } on Object {
      return null;
    }
  }

  Future<bool> _writeStoredMeta(
    Directory cacheDir,
    String key, {
    required int generation,
    required String? etag,
  }) async {
    final metaFile = _metaFileFor(cacheDir, key);
    final cleanEtag = etag?.trim();
    final payload = jsonEncode(<String, Object?>{
      'gen': generation,
      if (cleanEtag != null && cleanEtag.isNotEmpty) 'etag': cleanEtag,
    });
    final tmpName = '$key.meta.tmp.${++_tmpSeq}';
    final tmpFile = File(p.join(cacheDir.path, tmpName));
    _activeTmpNames.add(tmpName);
    var renamed = false;
    try {
      await tmpFile.writeAsString(payload, flush: true);
      await _renameAtomic(tmpFile, metaFile);
      renamed = true;
      return true;
    } on FileSystemException {
      return false;
    } finally {
      if (!renamed) {
        await _deleteBestEffort(tmpFile);
      }
      _activeTmpNames.remove(tmpName);
    }
  }

  Future<Directory> _ensureCacheDir() async {
    final existing = _resolvedDir;
    if (existing != null && await existing.exists()) {
      return existing;
    }
    final root = await _cacheDirProvider();
    final dir = Directory(p.join(root.path, _kSubdirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _resolvedDir = dir;
    return dir;
  }

  Future<void> _acquireSlot() async {
    if (_activeFetches < maxConcurrent) {
      _activeFetches++;
      return;
    }
    final completer = Completer<void>();
    _waiters.addLast(completer);
    await completer.future;
  }

  void _releaseSlot() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeFirst();
      next.complete();
      return;
    }
    if (_activeFetches > 0) {
      _activeFetches--;
    }
  }

  void _protectFile(String fileName) {
    _protectedFileRefCounts[fileName] =
        (_protectedFileRefCounts[fileName] ?? 0) + 1;
  }

  void _unprotectFile(String fileName) {
    final current = _protectedFileRefCounts[fileName];
    if (current == null || current <= 1) {
      _protectedFileRefCounts.remove(fileName);
    } else {
      _protectedFileRefCounts[fileName] = current - 1;
    }
  }

  bool _isProtectedFile(String fileName) =>
      (_protectedFileRefCounts[fileName] ?? 0) > 0;

  Future<void> _scheduleEviction(
    Directory cacheDir, {
    required String protectedFileName,
    bool alreadyProtected = false,
  }) {
    if (!alreadyProtected) {
      _protectFile(protectedFileName);
    }
    final prev = _evictionChain;
    final Future<void> run = prev == null
        ? _runEviction(cacheDir)
        : prev.then(
            (_) => _runEviction(cacheDir),
            onError: (_, _) => _runEviction(cacheDir),
          );
    late final Future<void> tracked;
    tracked = run.whenComplete(() {
      _unprotectFile(protectedFileName);
      if (identical(_evictionChain, tracked)) {
        _evictionChain = null;
      }
    });
    _evictionChain = tracked;
    return tracked;
  }

  Future<void> _runEviction(Directory cacheDir) async {
    try {
      if (!await cacheDir.exists()) return;
      final entries =
          <({File file, String name, String? key, int? gen, int size, DateTime modified})>[];
      var totalBytes = 0;

      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.contains('.tmp.')) {
          if (!_activeTmpNames.contains(name)) {
            await _deleteBestEffort(entity);
          }
          continue;
        }
        if (!name.endsWith('.bin')) continue;

        final match = _versionedBinNameRe.firstMatch(name);
        final key = match?.group(1);
        final gen = match != null ? int.tryParse(match.group(2)!) : null;
        if (gen != null && gen > 0) {
          _observeGeneration(gen);
        }
        try {
          final stat = await entity.stat();
          totalBytes += stat.size;
          entries.add((
            file: entity,
            name: name,
            key: key,
            gen: gen,
            size: stat.size,
            modified: stat.modified,
          ));
        } on FileSystemException {
          // Ignore concurrently removed files.
        }
      }

      if (entries.length <= maxCacheFiles && totalBytes <= maxCacheBytes) {
        return;
      }

      entries.sort((a, b) => a.modified.compareTo(b.modified));
      var remainingCount = entries.length;
      for (final entry in entries) {
        if (remainingCount <= maxCacheFiles && totalBytes <= maxCacheBytes) {
          break;
        }
        if (_isProtectedFile(entry.name)) {
          continue;
        }
        try {
          await entry.file.delete();
          totalBytes -= entry.size;
          remainingCount--;

          if (entry.key != null && entry.gen != null) {
            final entryKey = entry.key!;
            final entryGen = entry.gen!;
            await _withKeyPersistLock(entryKey, () async {
              final metaFile = _metaFileFor(cacheDir, entryKey);
              final stored = await _readStoredMeta(metaFile);
              if (stored == null || stored.generation == entryGen) {
                await _deleteBestEffort(metaFile);
              }
            });
          } else {
            final legacyEtag = File(
              '${entry.file.path.substring(0, entry.file.path.length - 4)}.etag',
            );
            await _deleteBestEffort(legacyEtag);
          }
        } on FileSystemException {
          // Ignore concurrently deleted files.
        }
      }
    } on Object {
      // Ignore transient cache directory I/O failures during eviction.
    }
  }

  static Future<void> _deleteBestEffort(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Best-effort cleanup; ignore locked or already-deleted files.
    }
  }

  static Future<void> _touchBestEffort(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException {
      // Best-effort LRU touch; ignore read-only or race failures.
    }
  }

  static Future<Uint8List> _readHeaderBytes(File file, int maxLen) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final bytes = await raf.read(maxLen);
      return bytes;
    } on FileSystemException {
      return Uint8List(0);
    } finally {
      await raf?.close();
    }
  }

  static int? _effectiveMaxWidth(String path, int? requestedMaxWidth) {
    if (requestedMaxWidth == null || requestedMaxWidth <= 0) return null;
    if (magic.hasGifPathSuffix(path)) return null;
    return requestedMaxWidth;
  }

  static String _validateImagePayload({
    required String declaredMime,
    required List<int> bytes,
  }) => magic.validateRemoteImagePayload(
    declaredMime: declaredMime,
    bytes: bytes,
  );

  /// Validates and returns the real image MIME type from [bytes] magic headers
  /// (PNG, JPEG, GIF, WebP, BMP, ICO, AVIF/HEIF, or SVG root tag), or `null`
  /// when the payload is not a recognized image format.
  static String? sniffValidatedImageMimeType(List<int> bytes) =>
      magic.sniffValidatedImageMimeType(bytes);

  /// Sniffs common image MIME types from magic header bytes, falling back to
  /// optional [fallbackPath] GIF suffix or `application/octet-stream`.
  static String sniffImageMimeType(List<int> bytes, {String? fallbackPath}) =>
      magic.sniffImageMimeType(bytes, fallbackPath: fallbackPath);

  /// Returns true when the asset represents a GIF image by MIME, magic bytes,
  /// or path suffix.
  static bool isGifMimeOrBytes(
    String mimeType,
    List<int> bytes, {
    String? path,
  }) => magic.isGifMimeOrBytes(mimeType, bytes, path: path);

  /// Checks whether an HTTP `If-None-Match` header matches [currentEtag] using
  /// weak comparison (RFC 9110 §13.1.2).
  static bool etagMatchesIfNoneMatch(String ifNoneMatch, String currentEtag) {
    final trimmed = ifNoneMatch.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed == '*') return true;
    final normalizedCurrent = _stripWeakPrefix(currentEtag.trim());
    for (final candidate in trimmed.split(',')) {
      if (_stripWeakPrefix(candidate.trim()) == normalizedCurrent) {
        return true;
      }
    }
    return false;
  }

  static String _stripWeakPrefix(String tag) {
    if (tag.startsWith('W/') || tag.startsWith('w/')) {
      return tag.substring(2).trim();
    }
    return tag;
  }
}
