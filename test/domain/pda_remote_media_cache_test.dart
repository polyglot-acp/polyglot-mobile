import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_remote_media_cache.dart';

// Minimal valid 1x1 PNG bytes.
final Uint8List _kPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

// Minimal valid 1x1 GIF89a bytes.
final Uint8List _kGifBytes = Uint8List.fromList(const <int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00,
  0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00,
  0xFF, 0xFF, 0xFF, 0x21, 0xF9, 0x04, 0x01, 0x00,
  0x00, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00,
  0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44,
  0x01, 0x00, 0x3B,
]);

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pda_remote_media_cache_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('deduplicates concurrent in-flight requests for identical keys', () async {
    var fetchCalls = 0;
    final gate = Completer<HubRemoteFileBytesResult>();

    final cache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) {
        fetchCalls++;
        return gate.future;
      },
    );

    final f1 = cache.fetch(
      nodeId: 'desktop-1',
      path: 'assets/chart.png',
      workspacePath: 'C:/repo',
      maxWidth: 720,
    );
    final f2 = cache.fetch(
      nodeId: 'desktop-1',
      path: 'assets/chart.png',
      workspacePath: 'C:/repo',
      maxWidth: 720,
    );
    final f3 = cache.fetch(
      nodeId: 'desktop-1',
      path: 'assets/chart.png',
      workspacePath: 'C:/repo',
      maxWidth: 720,
    );

    expect(identical(f1, f2), isTrue);
    expect(identical(f2, f3), isTrue);
    expect(cache.inFlightCount, 1);

    gate.complete(
      HubRemoteFileBytesResult(
        bytes: _kPngBytes,
        mimeType: 'image/png',
        etag: '"v1"',
      ),
    );

    final results = await Future.wait(<Future<PdaCachedRemoteMedia>>[
      f1,
      f2,
      f3,
    ]);
    expect(fetchCalls, 1);
    expect(cache.inFlightCount, 0);
    expect(cache.activeFetchCount, 0);
    expect(results[0].file.path, results[1].file.path);
    expect(results[1].file.path, results[2].file.path);
    expect(results[0].file.readAsBytesSync(), _kPngBytes);
    expect(results[0].isAnimatedGif, isFalse);
  });

  test('enforces maxConcurrent = 3 semaphore cap across distinct images', () async {
    var currentActive = 0;
    var peakActive = 0;
    final threeStarted = Completer<void>();
    final sixStarted = Completer<void>();
    final releaseGates = <Completer<HubRemoteFileBytesResult>>[];

    final cache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      maxConcurrent: 3,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) async {
        currentActive++;
        if (currentActive > peakActive) peakActive = currentActive;
        final release = Completer<HubRemoteFileBytesResult>();
        releaseGates.add(release);
        if (releaseGates.length == 3 && !threeStarted.isCompleted) {
          threeStarted.complete();
        }
        if (releaseGates.length == 6 && !sixStarted.isCompleted) {
          sixStarted.complete();
        }
        try {
          return await release.future;
        } finally {
          currentActive--;
        }
      },
    );

    final futures = <Future<PdaCachedRemoteMedia>>[
      for (var i = 0; i < 6; i++)
        cache.fetch(
          nodeId: 'desktop-1',
          path: 'C:/images/img_$i.png',
          maxWidth: 720,
        ),
    ];

    await threeStarted.future;
    await Future<void>.value();

    expect(cache.activeFetchCount, 3);
    expect(releaseGates.length, 3);
    expect(peakActive, 3);

    // Release first wave; remaining 3 should enter without exceeding cap.
    for (var i = 0; i < 3; i++) {
      releaseGates[i].complete(
        HubRemoteFileBytesResult(bytes: _kPngBytes, mimeType: 'image/png'),
      );
    }

    await sixStarted.future;
    expect(releaseGates.length, 6);
    expect(peakActive, 3);

    for (var i = 3; i < 6; i++) {
      releaseGates[i].complete(
        HubRemoteFileBytesResult(bytes: _kPngBytes, mimeType: 'image/png'),
      );
    }

    final results = await Future.wait(futures);
    expect(results.length, 6);
    expect(peakActive, 3);
    expect(cache.activeFetchCount, 0);
  });

  test('disk cache hit returns immediately with zero second network fetch', () async {
    var fetchCalls = 0;
    final firstCache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) async {
        fetchCalls++;
        return HubRemoteFileBytesResult(
          bytes: _kPngBytes,
          mimeType: 'image/png',
        );
      },
    );

    final first = await firstCache.fetch(
      nodeId: 'desktop-1',
      path: 'C:/shots/hero.png',
      maxWidth: 720,
    );
    expect(fetchCalls, 1);
    expect(first.file.existsSync(), isTrue);

    // Cold instance pointing at the same cache directory must hit disk directly.
    final secondCache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) async {
        fetchCalls++;
        throw StateError('Should not fetch on disk cache hit');
      },
    );

    final hit = await secondCache.fetch(
      nodeId: 'desktop-1',
      path: 'C:/shots/hero.png',
      maxWidth: 720,
    );
    expect(fetchCalls, 1);
    expect(hit.file.path, first.file.path);
    expect(hit.mimeType, 'image/png');
    expect(hit.byteSize, _kPngBytes.length);
  });

  test('preserves animated GIFs unresized by clearing maxWidth', () async {
    int? capturedMaxWidth = 999;
    final cache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) async {
        capturedMaxWidth = maxWidth;
        return HubRemoteFileBytesResult(
          bytes: _kGifBytes,
          mimeType: 'image/gif',
        );
      },
    );

    final media = await cache.fetch(
      nodeId: 'desktop-1',
      path: 'demos/spin.gif',
      maxWidth: 720,
    );
    expect(capturedMaxWidth, isNull);
    expect(media.isAnimatedGif, isTrue);
    expect(media.mimeType, 'image/gif');
    expect(media.file.readAsBytesSync(), _kGifBytes);
  });

  test('recovers cleanly on retry after transient fetch error', () async {
    var attempts = 0;
    final cache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) async {
        attempts++;
        if (attempts == 1) {
          throw const HubRelayException(
            'Remote node offline',
            code: 'http_504',
            statusCode: 504,
          );
        }
        return HubRemoteFileBytesResult(
          bytes: _kPngBytes,
          mimeType: 'image/png',
        );
      },
    );

    await expectLater(
      cache.fetch(nodeId: 'desktop-1', path: 'C:/a.png', maxWidth: 720),
      throwsA(isA<HubRelayException>()),
    );
    expect(cache.inFlightCount, 0);
    expect(cache.activeFetchCount, 0);

    final recovered = await cache.fetch(
      nodeId: 'desktop-1',
      path: 'C:/a.png',
      maxWidth: 720,
    );
    expect(attempts, 2);
    expect(recovered.file.readAsBytesSync(), _kPngBytes);
  });

  test('evicts oldest cached files when exceeding maxCacheFiles', () async {
    final cache = PdaRemoteMediaCache(
      cacheDirProvider: () async => tempDir,
      maxCacheFiles: 2,
      fetcher: ({
        required nodeId,
        required path,
        workspacePath,
        maxWidth,
        ifNoneMatch,
      }) async => HubRemoteFileBytesResult(
        bytes: _kPngBytes,
        mimeType: 'image/png',
        etag: '"etag-$path"',
      ),
    );

    final m1 = await cache.fetch(nodeId: 'n', path: '1.png');
    m1.file.setLastModifiedSync(DateTime(2026, 1, 1));
    final m2 = await cache.fetch(nodeId: 'n', path: '2.png');
    m2.file.setLastModifiedSync(DateTime(2026, 1, 2));
    final m3 = await cache.fetch(nodeId: 'n', path: '3.png');

    final mediaDir = Directory(p.join(tempDir.path, 'remote_media'));
    final remaining = mediaDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.bin'))
        .map((f) => f.path)
        .toList();
    expect(remaining.length, 2);
    expect(remaining, isNot(contains(m1.file.path)));
    expect(remaining, contains(m3.file.path));
    // Verify evicted entry's .etag sidecar was also deleted cleanly.
    final m1Etag = File(
      '${m1.file.path.substring(0, m1.file.path.length - 4)}.etag',
    );
    expect(m1Etag.existsSync(), isFalse);
  });

  test(
    'revalidate sends stored ETag, keeps cached bytes on 304, and replaces bytes on 200 overwrite',
    () async {
      final pngV1 = Uint8List.fromList(<int>[..._kPngBytes]);
      final pngV2 = Uint8List.fromList(<int>[..._kPngBytes, 0x00, 0x01, 0x02]);
      var currentEtag = '"67-1000-w720"';
      var currentBytes = pngV1;
      final seenIfNoneMatch = <String?>[];

      Future<HubRemoteFileBytesResult> fakeFetcher({
        required String nodeId,
        required String path,
        String? workspacePath,
        int? maxWidth,
        String? ifNoneMatch,
      }) async {
        seenIfNoneMatch.add(ifNoneMatch);
        if (ifNoneMatch != null && ifNoneMatch == currentEtag) {
          return HubRemoteFileBytesResult(
            bytes: Uint8List(0),
            mimeType: 'image/png',
            etag: currentEtag,
            notModified: true,
          );
        }
        return HubRemoteFileBytesResult(
          bytes: currentBytes,
          mimeType: 'image/png',
          etag: currentEtag,
        );
      }

      // 1) Initial session caches v1 + its ETag on disk.
      final session1 = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: fakeFetcher,
      );
      final initial = await session1.fetch(
        nodeId: 'desktop-1',
        path: 'chibi/happy.png',
        maxWidth: 720,
      );
      expect(initial.etag, '"67-1000-w720"');
      expect(initial.file.readAsBytesSync(), pngV1);
      expect(
        session1.needsRevalidation(
          nodeId: 'desktop-1',
          path: 'chibi/happy.png',
          maxWidth: 720,
        ),
        isFalse,
      );

      // 2) Fresh session hits disk immediately with zero network wait, then
      // revalidates with stored ETag -> 304 keeps cached bytes verbatim.
      final session2 = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: fakeFetcher,
      );
      expect(
        await session2.hasCachedFile(
          nodeId: 'desktop-1',
          path: 'chibi/happy.png',
          maxWidth: 720,
        ),
        isTrue,
      );
      final diskHit = await session2.fetch(
        nodeId: 'desktop-1',
        path: 'chibi/happy.png',
        maxWidth: 720,
      );
      expect(diskHit.etag, '"67-1000-w720"');
      expect(diskHit.file.readAsBytesSync(), pngV1);
      expect(
        session2.needsRevalidation(
          nodeId: 'desktop-1',
          path: 'chibi/happy.png',
          maxWidth: 720,
        ),
        isTrue,
      );

      final notModifiedUpdate = await session2.revalidate(
        nodeId: 'desktop-1',
        path: 'chibi/happy.png',
        maxWidth: 720,
      );
      expect(notModifiedUpdate, isNull);
      expect(seenIfNoneMatch.last, '"67-1000-w720"');
      expect(diskHit.file.readAsBytesSync(), pngV1);
      expect(
        session2.needsRevalidation(
          nodeId: 'desktop-1',
          path: 'chibi/happy.png',
          maxWidth: 720,
        ),
        isFalse,
      );

      // 3) Remote file is overwritten in-place (new bytes + new ETag).
      currentEtag = '"70-2000-w720"';
      currentBytes = pngV2;
      final refreshed = await session2.revalidate(
        nodeId: 'desktop-1',
        path: 'chibi/happy.png',
        maxWidth: 720,
      );
      expect(refreshed, isNotNull);
      expect(seenIfNoneMatch.last, '"67-1000-w720"');
      expect(refreshed!.etag, '"70-2000-w720"');
      expect(refreshed.file.readAsBytesSync(), pngV2);

      // 4) Subsequent revalidate sends the new ETag and short-circuits 304.
      final postRefresh304 = await session2.revalidate(
        nodeId: 'desktop-1',
        path: 'chibi/happy.png',
        maxWidth: 720,
      );
      expect(postRefresh304, isNull);
      expect(seenIfNoneMatch.last, '"70-2000-w720"');
    },
  );
}
