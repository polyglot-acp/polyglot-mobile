import 'dart:async';
import 'dart:io';

/// Per-path serialized asynchronous atomic file write & delete queue.
///
/// Guarantees:
/// - Never blocks the UI isolate with synchronous disk writes.
/// - Rapid dirty mutations targeting the same file path coalesce so only the
///   latest payload is persisted when an in-flight write completes.
/// - Atomic write via `<target>.tmp` + `rename` with safe Windows overwrite
///   fallback.
/// - Deletes are serialized on the same per-path lane so an in-flight write
///   can never resurrect a deleted file.
/// - Write/delete errors are reported via [onError] without wedging subsequent
///   operations for that path.
final class AsyncFileWriteQueue {
  AsyncFileWriteQueue({
    this.onError,
    this.writeFileOverride,
  });

  final void Function(String filePath, Object error, StackTrace stackTrace)?
  onError;
  final Future<void> Function(File target, String payload)? writeFileOverride;

  final Map<String, ({String payload, void Function()? onWritten})>
  _pendingPayloads =
      <String, ({String payload, void Function()? onWritten})>{};
  final Set<String> _pendingDeletes = <String>{};
  final Map<String, Future<void>> _inFlight = <String, Future<void>>{};

  bool get hasPendingWork =>
      _inFlight.isNotEmpty ||
      _pendingPayloads.isNotEmpty ||
      _pendingDeletes.isNotEmpty;

  bool isPendingDelete(String filePath) =>
      _pendingDeletes.contains(_normalize(filePath));

  /// Returns `true` when [filePath] currently has a queued or in-flight write
  /// or delete operation on this queue.
  bool hasPendingWorkForPath(String filePath) {
    final key = _normalize(filePath);
    return _inFlight.containsKey(key) ||
        _pendingPayloads.containsKey(key) ||
        _pendingDeletes.contains(key);
  }

  static String _normalize(String filePath) => filePath.replaceAll('\\', '/');

  /// Enqueues an atomic UTF-8 write for [filePath], superseding any queued
  /// payload or pending delete for the same path.
  ///
  /// When provided, [onWritten] fires only after this exact write finishes
  /// without error (never when superseded or when disk I/O fails).
  void enqueueWrite(
    String filePath,
    String payload, {
    void Function()? onWritten,
  }) {
    final key = _normalize(filePath);
    _pendingDeletes.remove(key);
    _pendingPayloads[key] = (payload: payload, onWritten: onWritten);
    _ensureDraining(key, filePath);
  }

  /// Enqueues deletion of [filePath], cancelling any unsent queued payload for
  /// the same path and waiting for any in-flight write before unlinking.
  void enqueueDelete(String filePath) {
    final key = _normalize(filePath);
    _pendingPayloads.remove(key);
    _pendingDeletes.add(key);
    _ensureDraining(key, filePath);
  }

  /// Awaits completion of every currently queued or in-flight write/delete.
  Future<void> flush() async {
    while (hasPendingWork) {
      final pendingPaths = <String>{
        ..._pendingPayloads.keys,
        ..._pendingDeletes,
      };
      for (final key in pendingPaths) {
        _ensureDraining(key, key);
      }
      final active = _inFlight.values.toList(growable: false);
      if (active.isEmpty) break;
      await Future.wait<void>(active);
    }
  }

  void _ensureDraining(String key, String rawPath) {
    if (_inFlight.containsKey(key)) return;
    final future = _drainKey(key, rawPath);
    _inFlight[key] = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
        if (_pendingPayloads.containsKey(key) ||
            _pendingDeletes.contains(key)) {
          _ensureDraining(key, rawPath);
        }
      }),
    );
  }

  Future<void> _drainKey(String key, String rawPath) async {
    while (_pendingPayloads.containsKey(key) || _pendingDeletes.contains(key)) {
      if (_pendingDeletes.remove(key)) {
        try {
          await _deleteIfPresent(File(rawPath));
          await _deleteIfPresent(File('$rawPath.tmp'));
        } catch (err, st) {
          onError?.call(rawPath, err, st);
        }
        continue;
      }
      if (_pendingPayloads.containsKey(key)) {
        final item = _pendingPayloads.remove(key)!;
        try {
          final writer = writeFileOverride ?? _atomicWrite;
          await writer(File(rawPath), item.payload);
          item.onWritten?.call();
        } catch (err, st) {
          onError?.call(rawPath, err, st);
        }
      }
    }
  }

  static Future<void> _atomicWrite(File target, String payload) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    try {
      await tmp.rename(target.path);
    } on FileSystemException {
      await _deleteIfPresent(target);
      await tmp.rename(target.path);
    }
  }

  static Future<void> _deleteIfPresent(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // Already absent.
    }
  }
}
