import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Atomic, timestamped Phone Use screenshot cache with bounded LRU eviction.
///
/// Writes each capture to a unique `pu_shot_<epochMs>_<seq>.jpg` via a sibling
/// `.tmp` file + atomic `rename()`, guaranteeing concurrent readers never see
/// torn/half-written JPEGs or overwritten ring slots.
final class PuScreenshotCache {
  PuScreenshotCache({
    this.maxFiles = defaultMaxFiles,
    DateTime Function()? clock,
  }) : assert(maxFiles > 0),
       _clock = clock ?? DateTime.now;

  static const int defaultMaxFiles = 8;
  static const String filePrefix = 'pu_shot_';
  static const String fileExtension = '.jpg';
  static const String tmpSuffix = '.tmp';

  static final RegExp _timestampedRe = RegExp(r'^pu_shot_(\d+)_(\d+)\.jpg$');
  static final RegExp _legacyRe = RegExp(r'^pu_shot_\d+\.jpg$');

  final int maxFiles;
  final DateTime Function() _clock;
  int _sequence = 0;
  final Set<String> _activeTmpPaths = <String>{};
  Future<void> _pruneTail = Future<void>.value();

  /// Atomically writes [bytes] into [cacheDir] and evicts older screenshots
  /// beyond [maxFiles] plus any stray `.tmp` artifacts.
  Future<String?> write(Directory cacheDir, Uint8List bytes) async {
    if (bytes.isEmpty) return null;

    final epochMs = _clock().millisecondsSinceEpoch;
    final seq = ++_sequence;
    final finalPath = p.join(
      cacheDir.path,
      '$filePrefix${epochMs}_$seq$fileExtension',
    );
    final tmpPath = '$finalPath$tmpSuffix';

    _activeTmpPaths.add(tmpPath);
    try {
      await cacheDir.create(recursive: true);
      final tmpFile = File(tmpPath);
      await tmpFile.writeAsBytes(bytes, flush: true);
      await tmpFile.rename(finalPath);
    } finally {
      _activeTmpPaths.remove(tmpPath);
      final leftover = File(tmpPath);
      if (leftover.existsSync()) {
        await _safeDelete(leftover);
      }
    }

    await _enqueuePrune(cacheDir);
    return finalPath;
  }

  Future<void> _enqueuePrune(Directory cacheDir) {
    final next = _pruneTail.then((_) => _pruneDirectory(cacheDir));
    _pruneTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _pruneDirectory(Directory cacheDir) async {
    if (!cacheDir.existsSync()) return;

    final entries = <({File file, bool legacy, int epochMs, int seq})>[];
    for (final entity in await cacheDir.list(followLinks: false).toList()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);

      if (name.endsWith(tmpSuffix)) {
        if (!_activeTmpPaths.contains(entity.path)) {
          await _safeDelete(entity);
        }
        continue;
      }

      final tsMatch = _timestampedRe.firstMatch(name);
      if (tsMatch != null) {
        entries.add((
          file: entity,
          legacy: false,
          epochMs: int.tryParse(tsMatch.group(1)!) ?? 0,
          seq: int.tryParse(tsMatch.group(2)!) ?? 0,
        ));
      } else if (_legacyRe.hasMatch(name)) {
        entries.add((
          file: entity,
          legacy: true,
          epochMs: _safeModifiedMs(entity),
          seq: 0,
        ));
      }
    }

    if (entries.length <= maxFiles) return;

    // Newest first: timestamped entries always rank ahead of legacy fixed-slot
    // `pu_shot_0..5.jpg` files, ordered deterministically by (epochMs, seq).
    entries.sort((a, b) {
      if (a.legacy != b.legacy) return a.legacy ? 1 : -1;
      final epochCmp = b.epochMs.compareTo(a.epochMs);
      return epochCmp != 0 ? epochCmp : b.seq.compareTo(a.seq);
    });

    for (var i = maxFiles; i < entries.length; i++) {
      await _safeDelete(entries[i].file);
    }
  }

  int _safeModifiedMs(File file) {
    try {
      return file.statSync().modified.millisecondsSinceEpoch;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _safeDelete(File file) async {
    try {
      await file.delete();
    } catch (_) {
      // Already deleted concurrently or inaccessible.
    }
  }
}
