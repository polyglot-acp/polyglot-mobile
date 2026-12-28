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

/// Fetches raw binary file bytes from a remote Relay Hub node over HTTP.
typedef RemoteFileBytesFetcher =
    Future<HubRemoteFileBytesResult> Function({
      required String nodeId,
      required String path,
      String? workspacePath,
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

/// Bounded on-device remote media loader and SHA-256 LRU disk cache.
///
/// Streams binary image payloads via [RemoteFileBytesFetcher] (zero Base64),
/// deduplicates concurrent in-flight requests for identical keys, enforces a
/// strict concurrency semaphore ([maxConcurrent], default 3), persists bytes
/// atomically under `<cacheDir>/remote_media/`, and evicts least-recently-used
/// entries above [maxCacheBytes] or [maxCacheFiles].
final class PdaRemoteMediaCache {
  PdaRemoteMediaCache({
    required this.fetcher,
    Future<Directory> Function()? cacheDirProvider,
    this.maxConcurrent = 3,
    this.maxCacheBytes = 100 * 1024 * 1024,
    this.maxCacheFiles = 200,
  }) : assert(maxConcurrent > 0),
       assert(maxCacheBytes > 0),
       assert(maxCacheFiles > 0),
       _cacheDirProvider = cacheDirProvider ?? getTemporaryDirectory;

  static const String _kSubdirName = 'remote_media';

  /// Underlying HTTP binary stream fetcher used on disk cache misses.
  final RemoteFileBytesFetcher fetcher;
  final Future<Directory> Function() _cacheDirProvider;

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
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _activeFetches = 0;
  int _tmpSeq = 0;
  bool _evicting = false;
  Directory? _resolvedDir;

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
    final cacheFile = File(p.join(cacheDir.path, '$key.bin'));
    return cacheFile.existsSync() && cacheFile.statSync().size > 0;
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

    final existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    late final Future<PdaCachedRemoteMedia> future;
    future = _resolveOrFetch(
      key: key,
      nodeId: cleanNodeId,
      path: cleanPath,
      workspacePath: (cleanWorkspace != null && cleanWorkspace.isNotEmpty)
          ? cleanWorkspace
          : null,
      maxWidth: effectiveWidth,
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
    required String nodeId,
    required String path,
    required String? workspacePath,
    required int? maxWidth,
    required void Function() onDone,
  }) async {
    try {
      final cacheDir = await _ensureCacheDir();
      final cacheFile = File(p.join(cacheDir.path, '$key.bin'));
      final etagFile = File(p.join(cacheDir.path, '$key.etag'));

      // Fast path: disk cache hit returns immediately without taking a network
      // semaphore slot (stale-while-revalidate happens asynchronously).
      if (cacheFile.existsSync()) {
        final stat = cacheFile.statSync();
        if (stat.size > 0) {
          _touchBestEffort(cacheFile);
          final header = await _readHeaderBytes(cacheFile, 16);
          final sniffedMime = sniffImageMimeType(header, fallbackPath: path);
          return PdaCachedRemoteMedia(
            file: cacheFile,
            mimeType: sniffedMime,
            byteSize: stat.size,
            isAnimatedGif: isGifMimeOrBytes(sniffedMime, header, path: path),
            etag: _readStoredEtag(etagFile),
          );
        }
      }

      await _acquireSlot();
      try {
        // Re-check disk in case another call populated the file while queued.
        if (cacheFile.existsSync()) {
          final stat = cacheFile.statSync();
          if (stat.size > 0) {
            _touchBestEffort(cacheFile);
            final header = await _readHeaderBytes(cacheFile, 16);
            final sniffedMime = sniffImageMimeType(header, fallbackPath: path);
            return PdaCachedRemoteMedia(
              file: cacheFile,
              mimeType: sniffedMime,
              byteSize: stat.size,
              isAnimatedGif: isGifMimeOrBytes(sniffedMime, header, path: path),
              etag: _readStoredEtag(etagFile),
            );
          }
        }

        final result = await fetcher(
          nodeId: nodeId,
          path: path,
          workspacePath: workspacePath,
          maxWidth: maxWidth,
        );
        final bytes = result.bytes;
        if (bytes.isEmpty) {
          throw const FormatException(
            'Remote file stream returned empty body.',
          );
        }

        await _writeAtomicBytes(cacheDir, key, cacheFile, bytes);
        _writeStoredEtag(etagFile, result.etag);
        _validatedKeysThisSession.add(key);

        await _evictIfNeeded(cacheDir);

        final normalizedMime = _resolveMimeType(
          declaredMime: result.mimeType,
          bytes: bytes,
          path: path,
        );
        return PdaCachedRemoteMedia(
          file: cacheFile,
          mimeType: normalizedMime,
          byteSize: bytes.length,
          isAnimatedGif: isGifMimeOrBytes(normalizedMime, bytes, path: path),
          etag: result.etag,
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
  /// the cached disk bytes untouched), or returns the refreshed
  /// [PdaCachedRemoteMedia] when the remote file changed and streamed `200`.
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
      final cacheFile = File(p.join(cacheDir.path, '$key.bin'));
      final etagFile = File(p.join(cacheDir.path, '$key.etag'));
      final storedEtag = _readStoredEtag(etagFile);

      await _acquireSlot();
      try {
        final result = await fetcher(
          nodeId: nodeId,
          path: path,
          workspacePath: workspacePath,
          maxWidth: maxWidth,
          ifNoneMatch: storedEtag,
        );

        if (result.notModified) {
          if (cacheFile.existsSync()) {
            _touchBestEffort(cacheFile);
          }
          if (result.etag != null && result.etag!.trim().isNotEmpty) {
            _writeStoredEtag(etagFile, result.etag);
          }
          _validatedKeysThisSession.add(key);
          return null;
        }

        final bytes = result.bytes;
        if (bytes.isEmpty) {
          throw const FormatException(
            'Remote file stream returned empty body.',
          );
        }

        await _writeAtomicBytes(cacheDir, key, cacheFile, bytes);
        _writeStoredEtag(etagFile, result.etag);
        _validatedKeysThisSession.add(key);
        await _evictIfNeeded(cacheDir);

        final normalizedMime = _resolveMimeType(
          declaredMime: result.mimeType,
          bytes: bytes,
          path: path,
        );
        return PdaCachedRemoteMedia(
          file: cacheFile,
          mimeType: normalizedMime,
          byteSize: bytes.length,
          isAnimatedGif: isGifMimeOrBytes(normalizedMime, bytes, path: path),
          etag: result.etag,
        );
      } finally {
        _releaseSlot();
      }
    } finally {
      onDone();
    }
  }

  Future<void> _writeAtomicBytes(
    Directory cacheDir,
    String key,
    File cacheFile,
    List<int> bytes,
  ) async {
    final tmpFile = File(p.join(cacheDir.path, '$key.bin.tmp.${++_tmpSeq}'));
    await tmpFile.writeAsBytes(bytes, flush: true);
    try {
      await tmpFile.rename(cacheFile.path);
    } on FileSystemException {
      // Windows rename fails if the target already exists; replace cleanly.
      if (cacheFile.existsSync()) {
        await cacheFile.delete();
      }
      await tmpFile.rename(cacheFile.path);
    }
  }

  static String? _readStoredEtag(File etagFile) {
    try {
      if (!etagFile.existsSync()) return null;
      final raw = etagFile.readAsStringSync().trim();
      return raw.isNotEmpty ? raw : null;
    } on FileSystemException {
      return null;
    }
  }

  static void _writeStoredEtag(File etagFile, String? etag) {
    final clean = etag?.trim() ?? '';
    try {
      if (clean.isEmpty) {
        if (etagFile.existsSync()) {
          etagFile.deleteSync();
        }
        return;
      }
      etagFile.writeAsStringSync(clean, flush: true);
    } on FileSystemException {
      // Best-effort sidecar write; disk bytes remain valid even without ETag.
    }
  }

  Future<Directory> _ensureCacheDir() async {
    final existing = _resolvedDir;
    if (existing != null && existing.existsSync()) {
      return existing;
    }
    final root = await _cacheDirProvider();
    final dir = Directory(p.join(root.path, _kSubdirName));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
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

  Future<void> _evictIfNeeded(Directory cacheDir) async {
    if (_evicting) return;
    _evicting = true;
    try {
      if (!cacheDir.existsSync()) return;
      final List<FileSystemEntity> listed;
      try {
        listed = cacheDir.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      final entries = <({File file, int size, DateTime modified})>[];
      var totalBytes = 0;
      for (final entity in listed) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!name.endsWith('.bin')) continue;
        try {
          final stat = entity.statSync();
          totalBytes += stat.size;
          entries.add((file: entity, size: stat.size, modified: stat.modified));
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
        try {
          entry.file.deleteSync();
          final sidecar = File(
            '${entry.file.path.substring(0, entry.file.path.length - 4)}.etag',
          );
          if (sidecar.existsSync()) {
            sidecar.deleteSync();
          }
          totalBytes -= entry.size;
          remainingCount--;
        } on FileSystemException {
          // Ignore concurrently deleted files.
        }
      }
    } finally {
      _evicting = false;
    }
  }

  static void _touchBestEffort(File file) {
    try {
      file.setLastModifiedSync(DateTime.now());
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
    if (_hasGifSuffix(path)) return null;
    return requestedMaxWidth;
  }

  static bool _hasGifSuffix(String path) =>
      path.trim().toLowerCase().endsWith('.gif');

  static String _resolveMimeType({
    required String declaredMime,
    required List<int> bytes,
    required String path,
  }) {
    final cleanDeclared = declaredMime.split(';').first.trim().toLowerCase();
    if (cleanDeclared.startsWith('image/')) {
      return cleanDeclared;
    }
    return sniffImageMimeType(bytes, fallbackPath: path);
  }

  /// Sniffs common raster image MIME types from magic header bytes.
  static String sniffImageMimeType(List<int> bytes, {String? fallbackPath}) {
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return 'image/gif';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return 'image/bmp';
    }
    if (fallbackPath != null && _hasGifSuffix(fallbackPath)) {
      return 'image/gif';
    }
    return 'application/octet-stream';
  }

  /// Returns true when the asset represents a GIF image by MIME, magic bytes,
  /// or path suffix.
  static bool isGifMimeOrBytes(
    String mimeType,
    List<int> bytes, {
    String? path,
  }) {
    if (mimeType.toLowerCase() == 'image/gif') return true;
    if (sniffImageMimeType(bytes) == 'image/gif') return true;
    return path != null && _hasGifSuffix(path);
  }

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
