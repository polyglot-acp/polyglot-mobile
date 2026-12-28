import 'dart:async';
import 'dart:convert';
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
    // Verify evicted entry's .meta sidecar was also deleted cleanly.
    final m1Key = cache.cacheKeyFor(nodeId: 'n', path: '1.png');
    final m1Meta = File(p.join(mediaDir.path, '$m1Key.meta'));
    expect(m1Meta.existsSync(), isFalse);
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
      // 5) Versioned immutable filenames: SWR 200 writes a distinct <key>.<gen>.bin path.
      expect(refreshed.file.path, isNot(initial.file.path));
      expect(refreshed.file.existsSync(), isTrue);
    },
  );

  test(
    'rejects non-image payloads (PEM keys, text, spoofed MIME) without persisting to disk',
    () async {
      final pemKeyBytes = Uint8List.fromList(
        '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjE=\n-----END OPENSSH PRIVATE KEY-----\n'
            .codeUnits,
      );
      final svgBytes = Uint8List.fromList(
        '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"></svg>'
            .codeUnits,
      );
      final avifBytes = Uint8List.fromList(const <int>[
        0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, // ftyp box
        0x61, 0x76, 0x69, 0x66, // major brand: avif
        0x00, 0x00, 0x00, 0x00,
        0x6D, 0x69, 0x66, 0x31, 0x61, 0x76, 0x69, 0x66,
      ]);

      var nextBytes = pemKeyBytes;
      var nextMime = 'image/png';
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: nextBytes,
          mimeType: nextMime,
        ),
      );

      // 1. PEM key with spoofed image/png MIME -> rejected before disk write.
      await expectLater(
        cache.fetch(nodeId: 'n', path: 'fake.png'),
        throwsA(isA<FormatException>()),
      );

      // 2. Valid PNG bytes with text/plain MIME -> rejected.
      nextBytes = _kPngBytes;
      nextMime = 'text/plain';
      await expectLater(
        cache.fetch(nodeId: 'n', path: 'wrong_mime.png'),
        throwsA(isA<FormatException>()),
      );

      // 3. SVG bytes claiming image/png -> rejected.
      nextBytes = svgBytes;
      nextMime = 'image/png';
      await expectLater(
        cache.fetch(nodeId: 'n', path: 'spoofed.svg'),
        throwsA(isA<FormatException>()),
      );

      final mediaDir = Directory(p.join(tempDir.path, 'remote_media'));
      final persistedBins = mediaDir.existsSync()
          ? mediaDir
                .listSync()
                .whereType<File>()
                .where((f) => f.path.endsWith('.bin'))
                .toList()
          : const <File>[];
      expect(persistedBins, isEmpty);

      // 4. Genuine SVG with image/svg+xml MIME succeeds.
      nextBytes = svgBytes;
      nextMime = 'image/svg+xml';
      final svgMedia = await cache.fetch(nodeId: 'n', path: 'icon.svg');
      expect(svgMedia.mimeType, 'image/svg+xml');
      expect(svgMedia.file.existsSync(), isTrue);

      // 5. Genuine AVIF ISO-BMFF with image/avif MIME succeeds.
      nextBytes = avifBytes;
      nextMime = 'image/avif';
      final avifMedia = await cache.fetch(nodeId: 'n', path: 'photo.avif');
      expect(avifMedia.mimeType, 'image/avif');
      expect(avifMedia.file.existsSync(), isTrue);
    },
  );

  test(
    'bumps immutable <key>.<gen>.bin version across SWR 200 and post-LRU eviction re-fetch',
    () async {
      var version = 1;
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        maxCacheFiles: 1,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: Uint8List.fromList(<int>[..._kPngBytes, version]),
          mimeType: 'image/png',
          etag: '"v$version"',
        ),
      );

      final v1 = await cache.fetch(nodeId: 'n', path: 'hero.png', maxWidth: 720);
      final key = cache.cacheKeyFor(nodeId: 'n', path: 'hero.png', maxWidth: 720);
      expect(
        RegExp('^$key\\.\\d+\\.bin\$').hasMatch(p.basename(v1.file.path)),
        isTrue,
      );

      // SWR 200 produces a strictly newer immutable generation path.
      version = 2;
      final v2 = await cache.revalidate(
        nodeId: 'n',
        path: 'hero.png',
        maxWidth: 720,
      );
      expect(v2, isNotNull);
      expect(v2!.file.path, isNot(v1.file.path));
      expect(v2.file.existsSync(), isTrue);

      // Force LRU eviction of hero.png by caching another file (maxCacheFiles=1).
      v2.file.setLastModifiedSync(DateTime(2026, 1, 1));
      final other = await cache.fetch(
        nodeId: 'n',
        path: 'other.png',
        maxWidth: 720,
      );
      expect(other.file.existsSync(), isTrue);
      expect(v2.file.existsSync(), isFalse);

      // Post-LRU re-fetch of hero.png MUST STILL produce a brand-new generation
      // path distinct from both v1 and v2 so Flutter ImageCache never reuses
      // stale textures at 160, 720, or full-res widths.
      other.file.setLastModifiedSync(DateTime(2026, 1, 1));
      version = 3;
      final v3 = await cache.fetch(nodeId: 'n', path: 'hero.png', maxWidth: 720);
      expect(v3.file.path, isNot(v1.file.path));
      expect(v3.file.path, isNot(v2.file.path));
      expect(v3.file.existsSync(), isTrue);
    },
  );

  test(
    'cleans up .tmp file on atomic rename failure, sweeps stale .tmp orphans, and never self-evicts protected file',
    () async {
      // 1. Atomic rename failure must clean up its .tmp.* file cleanly.
      final failingCache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        atomicRenameForTest: (tmpFile, targetFile) async {
          throw const FileSystemException('Simulated rename failure');
        },
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: _kPngBytes,
          mimeType: 'image/png',
        ),
      );

      await expectLater(
        failingCache.fetch(nodeId: 'n', path: 'fail.png'),
        throwsA(isA<FileSystemException>()),
      );
      final mediaDir = Directory(p.join(tempDir.path, 'remote_media'));
      final leftovers = mediaDir
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).contains('.tmp.'))
          .toList();
      expect(leftovers, isEmpty);

      // 2. Seed a stale crash-leftover .tmp.* file and verify eviction sweeps it,
      // AND a just-written file exceeding maxCacheBytes is never self-evicted.
      final staleTmp = File(p.join(mediaDir.path, 'deadbeef.1.bin.tmp.999'))
        ..writeAsBytesSync(const <int>[1, 2, 3]);
      final tinyQuotaCache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        maxCacheBytes: 1, // Smaller than _kPngBytes so only protected guard saves it.
        maxCacheFiles: 1,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: _kPngBytes,
          mimeType: 'image/png',
        ),
      );

      final saved = await tinyQuotaCache.fetch(nodeId: 'n', path: 'protected.png');
      expect(saved.file.existsSync(), isTrue);
      expect(staleTmp.existsSync(), isFalse);
    },
  );

  test(
    'cold-restart high-generation entry never collides after LRU eviction and re-fetch',
    () async {
      // Simulate an app restart where disk already holds generation 5 for key A,
      // while the in-process static counter starts fresh at 0.
      PdaRemoteMediaCache.resetGenerationCounterForTest();
      final mediaDir = Directory(p.join(tempDir.path, 'remote_media'))
        ..createSync(recursive: true);

      var version = 1;
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        maxCacheFiles: 1,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: Uint8List.fromList(<int>[..._kPngBytes, version]),
          mimeType: 'image/png',
          etag: '"v$version"',
        ),
      );

      final key = cache.cacheKeyFor(nodeId: 'n', path: 'hero.png', maxWidth: 720);
      final seededFile = File(p.join(mediaDir.path, '$key.5.bin'))
        ..writeAsBytesSync(_kPngBytes)
        ..setLastModifiedSync(DateTime(2026, 1, 1));
      File(p.join(mediaDir.path, '$key.meta')).writeAsStringSync(
        '{"gen":5,"etag":"\\"v0\\""}',
      );

      // 1. Cold-start disk hit observes generation 5.
      final diskHit = await cache.fetch(
        nodeId: 'n',
        path: 'hero.png',
        maxWidth: 720,
      );
      expect(diskHit.file.path, seededFile.path);
      diskHit.file.setLastModifiedSync(DateTime(2026, 1, 1));

      // 2. Evict hero.png via another entry (maxCacheFiles=1).
      version = 2;
      final other = await cache.fetch(
        nodeId: 'n',
        path: 'other.png',
        maxWidth: 720,
      );
      expect(other.file.existsSync(), isTrue);
      expect(seededFile.existsSync(), isFalse);
      other.file.setLastModifiedSync(DateTime(2026, 1, 1));

      // 3. Re-fetch hero.png -> MUST allocate generation > 5 (never reuse gen 5!).
      version = 3;
      final refetched = await cache.fetch(
        nodeId: 'n',
        path: 'hero.png',
        maxWidth: 720,
      );
      expect(refetched.file.path, isNot(seededFile.path));
      final genMatch = RegExp(r'\.(\d+)\.bin$').firstMatch(refetched.file.path);
      expect(genMatch, isNotNull);
      expect(int.parse(genMatch!.group(1)!), greaterThan(5));
    },
  );

  test(
    'preserves previous cached version and deletes orphan .bin when .meta atomic rename fails',
    () async {
      var failMetaRename = false;
      var etag = '"v1"';
      var payload = _kPngBytes;
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        atomicRenameForTest: (tmpFile, targetFile) async {
          if (failMetaRename && targetFile.path.endsWith('.meta')) {
            throw const FileSystemException('Simulated .meta rename failure');
          }
          if (targetFile.existsSync()) {
            targetFile.deleteSync();
          }
          tmpFile.renameSync(targetFile.path);
        },
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: payload,
          mimeType: 'image/png',
          etag: etag,
        ),
      );

      final v1 = await cache.fetch(nodeId: 'n', path: 'stable.png');
      expect(v1.file.existsSync(), isTrue);

      // Revalidate 200 with failing .meta write -> must throw, remove new .bin,
      // and leave v1 intact on disk as active entry.
      failMetaRename = true;
      etag = '"v2"';
      payload = Uint8List.fromList(<int>[..._kPngBytes, 0x99]);
      await expectLater(
        cache.revalidate(nodeId: 'n', path: 'stable.png'),
        throwsA(isA<FileSystemException>()),
      );

      expect(v1.file.existsSync(), isTrue);
      final mediaDir = Directory(p.join(tempDir.path, 'remote_media'));
      final bins = mediaDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.bin'))
          .toList();
      expect(bins.map((f) => f.path), <String>[v1.file.path]);
    },
  );

  test(
    'accepts SVG whose multi-byte UTF-8 content straddles the 512-byte sniff window',
    () {
      // `<svg ...>` opens well before byte 512, and a 3-byte UTF-8 character
      // (`猫`, 0xE7 0x8C 0xAB) straddles bytes 511..513 so `sublist(0, 512)`
      // ends with a truncated UTF-8 sequence.
      const header = '<svg xmlns="http://www.w3.org/2000/svg"><!-- ';
      final padLen = 511 - header.length;
      final svgStraddling512 = '$header${'a' * padLen}猫 --></svg>';
      final bytes = utf8.encode(svgStraddling512);
      expect(bytes.length, greaterThan(512));
      expect(
        PdaRemoteMediaCache.sniffValidatedImageMimeType(bytes),
        'image/svg+xml',
      );
    },
  );

  test(
    'in-flight 304 Not Modified never rolls back .meta to an evicted generation',
    () async {
      final revalidateStarted = Completer<void>();
      final release304 = Completer<void>();
      var v2Fetched = false;

      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        maxCacheFiles: 1,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async {
          if (path == 'hero.png' && ifNoneMatch == '"v1"') {
            if (!revalidateStarted.isCompleted) {
              revalidateStarted.complete();
            }
            await release304.future;
            return HubRemoteFileBytesResult(
              bytes: Uint8List(0),
              mimeType: 'image/png',
              etag: '"v1-weak"',
              notModified: true,
            );
          }
          if (path == 'other.png') {
            return HubRemoteFileBytesResult(
              bytes: _kPngBytes,
              mimeType: 'image/png',
              etag: '"other"',
            );
          }
          if (v2Fetched) {
            return HubRemoteFileBytesResult(
              bytes: Uint8List.fromList(<int>[..._kPngBytes, 0x22]),
              mimeType: 'image/png',
              etag: '"v2"',
            );
          }
          return HubRemoteFileBytesResult(
            bytes: _kPngBytes,
            mimeType: 'image/png',
            etag: '"v1"',
          );
        },
      );

      // 1. Seed hero.png at gen 1 with ETag "v1".
      final v1 = await cache.fetch(nodeId: 'n', path: 'hero.png');
      v1.file.setLastModifiedSync(DateTime(2026, 1, 1));

      // 2. Start revalidate(hero.png) which sends If-None-Match: "v1" and pauses.
      final revalFuture = cache.revalidate(nodeId: 'n', path: 'hero.png');
      await revalidateStarted.future;

      // 3. While 304 is in flight, evict hero.png via other.png, then fetch fresh v2.
      final other = await cache.fetch(nodeId: 'n', path: 'other.png');
      other.file.setLastModifiedSync(DateTime(2026, 1, 1));
      expect(v1.file.existsSync(), isFalse);

      v2Fetched = true;
      final v2 = await cache.fetch(nodeId: 'n', path: 'hero.png');
      expect(v2.etag, '"v2"');
      expect(v2.file.existsSync(), isTrue);

      // 4. Release the stale 304 response -> must NOT roll .meta back to deleted gen 1!
      release304.complete();
      await revalFuture;

      final afterRace = await cache.fetch(nodeId: 'n', path: 'hero.png');
      expect(afterRace.file.path, v2.file.path);
      expect(afterRace.etag, '"v2"');
      expect(afterRace.file.existsSync(), isTrue);
    },
  );

  test(
    'concurrent fetch protects freshly written .bin from parallel eviction between rename and .meta commit',
    () async {
      final bBinRenamed = Completer<void>();
      final releaseBMeta = Completer<void>();
      late String bKey;

      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        maxCacheFiles: 1,
        maxConcurrent: 2,
        atomicRenameForTest: (tmpFile, targetFile) async {
          if (targetFile.path.contains(bKey) &&
              targetFile.path.endsWith('.meta')) {
            // Pause right before B's .meta commit while A finishes & runs eviction.
            await releaseBMeta.future;
          }
          if (targetFile.existsSync()) {
            targetFile.deleteSync();
          }
          tmpFile.renameSync(targetFile.path);
          if (targetFile.path.contains(bKey) &&
              targetFile.path.endsWith('.bin')) {
            if (!bBinRenamed.isCompleted) {
              bBinRenamed.complete();
            }
          }
        },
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
      bKey = cache.cacheKeyFor(nodeId: 'n', path: 'b.png');

      // Start B first; wait until B's .bin is renamed onto disk (pre-.meta).
      final bFuture = cache.fetch(nodeId: 'n', path: 'b.png');
      await bBinRenamed.future;

      // Now run A to completion, which triggers LRU eviction (maxCacheFiles=1)
      // while B's .bin is already on disk awaiting its .meta commit.
      final aMedia = await cache.fetch(nodeId: 'n', path: 'a.png');
      expect(aMedia.file.existsSync(), isTrue);

      // Release B's .meta commit -> B's freshly persisted file MUST NOT have
      // been evicted by A's parallel eviction pass!
      releaseBMeta.complete();
      final bMedia = await bFuture;
      expect(bMedia.file.existsSync(), isTrue);
    },
  );
}
