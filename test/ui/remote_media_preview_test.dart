import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_remote_media_cache.dart';
import 'package:polyglot_mobile/ui/widgets/inline_image_lightbox.dart';
import 'package:polyglot_mobile/ui/widgets/remote_media_image.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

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

Widget _wrap360({required Widget child}) {
  return MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    ),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: child,
      ),
    ),
  );
}

VoidCallback? _onFakeAsyncMicrotask;

/// Runs a widget test inside a child [Zone] of Flutter's `FakeAsync` zone so
/// real `dart:io` completions that schedule microtasks back into `FakeAsync`
/// immediately wake [_pumpUntil] without sleep loops or fixed step caps.
void _observedTestWidgets(
  String description,
  Future<void> Function(WidgetTester tester) body,
) {
  testWidgets(description, (tester) async {
    await runZoned(
      () => body(tester),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (self, parent, zone, fn) {
          parent.scheduleMicrotask(zone, fn);
          _onFakeAsyncMicrotask?.call();
        },
      ),
    );
  });
}

/// Waits for [condition] by waking whenever real async IO schedules a
/// `FakeAsync` microtask and pumping a frame, bounded only by [timeout].
/// Throws a descriptive [TimeoutException] instead of returning silently.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String description,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final stopwatch = Stopwatch()..start();
  await tester.pump();
  if (!condition() && tester.binding.hasScheduledFrame) {
    await tester.pump();
  }
  while (!condition()) {
    final remaining = timeout - stopwatch.elapsed;
    if (remaining <= Duration.zero) {
      throw TimeoutException(
        'Timed out after ${timeout.inSeconds}s waiting for $description',
        timeout,
      );
    }
    if (tester.binding.microtaskCount > 0) {
      await tester.pump();
      if (!condition() && tester.binding.hasScheduledFrame) {
        await tester.pump();
      }
      continue;
    }
    final timedOut = await tester.runAsync<bool>(() async {
      final wake = Completer<void>();
      void trigger() {
        if (!wake.isCompleted) wake.complete();
      }

      _onFakeAsyncMicrotask = trigger;
      try {
        if (condition() || tester.binding.microtaskCount > 0) {
          return false;
        }
        await wake.future.timeout(remaining);
        return false;
      } on TimeoutException {
        return true;
      } finally {
        if (identical(_onFakeAsyncMicrotask, trigger)) {
          _onFakeAsyncMicrotask = null;
        }
      }
    });
    if (timedOut ?? false) {
      throw TimeoutException(
        'Timed out after ${timeout.inSeconds}s waiting for $description',
        timeout,
      );
    }
    await tester.pump();
    if (!condition() && tester.binding.hasScheduledFrame) {
      await tester.pump();
    }
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pda_remote_media_ui_');
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows may briefly retain an image decoder handle until GC.
      }
    }
  });

  _observedTestWidgets(
    'renders remote Markdown absolute and relative images at 360x792 and upgrades lightbox to full-res',
    (tester) async {
      tester.view.physicalSize = const Size(360, 792);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final calls = <({String nodeId, String path, String? ws, int? maxWidth})>[];
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async {
          calls.add((
            nodeId: nodeId,
            path: path,
            ws: workspacePath,
            maxWidth: maxWidth,
          ));
          return HubRemoteFileBytesResult(
            bytes: _kPngBytes,
            mimeType: 'image/png',
          );
        },
      );

      final remoteCtx = PdaRemoteMediaContext(
        nodeId: 'desktop-win',
        workspacePath: 'C:/Users/chen/project',
        cache: cache,
      );

      final entry = HubRemoteTranscriptEntry(
        id: 'e-img-1',
        type: 'assistant_message',
        timestamp: DateTime.utc(2026, 12, 28),
        text:
            'Here are the charts:\n\n'
            '![Plot](file:///C:/Users/chen/project/out/plot.png)\n\n'
            '![Relative](assets/chart.png)',
      );

      await tester.pumpWidget(
        _wrap360(
          child: TranscriptEntryCard(
            entry: entry,
            remoteMediaContext: remoteCtx,
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(
                  const ValueKey<String>(
                    'inline-remote-image-C:/Users/chen/project/out/plot.png',
                  ),
                )
                .evaluate()
                .isNotEmpty &&
            find
                .byKey(
                  const ValueKey<String>(
                    'inline-remote-image-assets/chart.png',
                  ),
                )
                .evaluate()
                .isNotEmpty,
        description: 'both absolute and relative inline remote images to render',
      );

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(
          const ValueKey<String>(
            'inline-remote-image-C:/Users/chen/project/out/plot.png',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey<String>('inline-remote-image-assets/chart.png'),
        ),
        findsOneWidget,
      );
      expect(
        calls.where((c) => c.maxWidth == kRemoteMediaThumbMaxWidth).length,
        2,
      );

      // Tap first image -> opens full-screen lightbox and triggers full-res fetch.
      await tester.tap(
        find.byKey(
          const ValueKey<String>(
            'inline-remote-image-C:/Users/chen/project/out/plot.png',
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find.byType(InlineImageLightbox).evaluate().isNotEmpty &&
            calls.any(
              (c) =>
                  c.path == 'C:/Users/chen/project/out/plot.png' &&
                  c.maxWidth == null,
            ),
        description: 'InlineImageLightbox and full-resolution fetch for plot.png',
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(InlineImageLightbox), findsOneWidget);
      expect(
        calls.any(
          (c) =>
              c.path == 'C:/Users/chen/project/out/plot.png' &&
              c.maxWidth == null,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    },
  );

  _observedTestWidgets(
    'renders remote animated GIF without cacheWidth and preserves original bytes on lightbox',
    (tester) async {
      tester.view.physicalSize = const Size(360, 792);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var fetchCount = 0;
      var notModifiedCount = 0;
      int? lastMaxWidth = 999;
      String? lastIfNoneMatch;
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async {
          fetchCount++;
          lastMaxWidth = maxWidth;
          lastIfNoneMatch = ifNoneMatch;
          if (ifNoneMatch == '"gif-v1"') {
            notModifiedCount++;
            return HubRemoteFileBytesResult(
              bytes: Uint8List(0),
              mimeType: 'image/gif',
              etag: '"gif-v1"',
              notModified: true,
            );
          }
          return HubRemoteFileBytesResult(
            bytes: _kGifBytes,
            mimeType: 'image/gif',
            etag: '"gif-v1"',
          );
        },
      );

      final remoteCtx = PdaRemoteMediaContext(
        nodeId: 'desktop-win',
        workspacePath: 'C:/Users/chen/project',
        cache: cache,
      );

      final entry = HubRemoteTranscriptEntry(
        id: 'e-gif-1',
        type: 'assistant_message',
        timestamp: DateTime.utc(2026, 12, 28, 0, 1),
        text: '![Spinning demo](demos/anim.gif)',
      );

      await tester.pumpWidget(
        _wrap360(
          child: TranscriptEntryCard(
            entry: entry,
            remoteMediaContext: remoteCtx,
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(
              const ValueKey<String>('inline-remote-image-demos/anim.gif'),
            )
            .evaluate()
            .isNotEmpty,
        description: 'inline remote animated GIF demos/anim.gif to render',
      );

      expect(fetchCount, 1);
      expect(lastMaxWidth, isNull);
      final imgFinder = find.descendant(
        of: find.byKey(
          const ValueKey<String>('inline-remote-image-demos/anim.gif'),
        ),
        matching: find.byType(Image),
      );
      expect(imgFinder, findsOneWidget);
      final imageWidget = tester.widget<Image>(imgFinder);
      // Native GIF animation requires FileImage (not ResizeImage wrapper).
      expect(imageWidget.image, isA<FileImage>());

      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline-remote-image-demos/anim.gif'),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            find.byType(InlineImageLightbox).evaluate().isNotEmpty &&
            notModifiedCount == 1,
        description: 'InlineImageLightbox and conditional 304 check for anim.gif',
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(InlineImageLightbox), findsOneWidget);
      // Lightbox performs a lightweight conditional If-None-Match check (304)
      // without re-streaming unchanged GIF bytes.
      expect(lastIfNoneMatch, '"gif-v1"');
      expect(notModifiedCount, 1);
      expect(fetchCount, 2);
      expect(tester.takeException(), isNull);
    },
  );

  _observedTestWidgets(
    'renders remote user image attachment badge at 360x792 and opens lightbox on tap',
    (tester) async {
      tester.view.physicalSize = const Size(360, 792);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final requestedWidths = <int?>[];
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async {
          requestedWidths.add(maxWidth);
          return HubRemoteFileBytesResult(
            bytes: _kPngBytes,
            mimeType: 'image/png',
          );
        },
      );

      final remoteCtx = PdaRemoteMediaContext(
        nodeId: 'desktop-win',
        workspacePath: 'C:/Users/chen/project',
        cache: cache,
      );

      const attachment = PdaEntryAttachmentSummary(
        kind: 'image',
        displayName: 'desktop_capture.png',
        path: 'C:/Users/chen/project/desktop_capture.png',
        sizeLabel: '128 KB',
        mimeType: 'image/png',
      );
      final entry = HubRemoteTranscriptEntry(
        id: 'u-att-1',
        type: 'user_prompt',
        timestamp: DateTime.utc(2026, 12, 28, 0, 2),
        text: 'Inspect this screenshot please.',
      );

      await tester.pumpWidget(
        _wrap360(
          child: TranscriptEntryCard(
            entry: entry,
            attachments: const <PdaEntryAttachmentSummary>[attachment],
            remoteMediaContext: remoteCtx,
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.byType(Image).evaluate().isNotEmpty,
        description: 'remote user image attachment thumbnail to render',
      );

      final badgeFinder = find.byKey(
        const ValueKey<String>(
          'remote-attachment-image-C:/Users/chen/project/desktop_capture.png',
        ),
      );
      expect(badgeFinder, findsOneWidget);
      expect(requestedWidths, <int?>[kRemoteMediaThumbMaxWidth]);

      await tester.tap(badgeFinder);
      await _pumpUntil(
        tester,
        () =>
            find.byType(InlineImageLightbox).evaluate().isNotEmpty &&
            requestedWidths.length == 2,
        description: 'InlineImageLightbox and full-res fetch for attachment',
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(InlineImageLightbox), findsOneWidget);
      expect(requestedWidths, <int?>[kRemoteMediaThumbMaxWidth, null]);
      expect(tester.takeException(), isNull);
    },
  );

  _observedTestWidgets(
    'shows graceful error fallback when remote node is offline and recovers on retry tap',
    (tester) async {
      tester.view.physicalSize = const Size(360, 792);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var attempt = 0;
      final cache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async {
          attempt++;
          if (attempt == 1) {
            throw const HubRelayException(
              'Node offline',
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

      final remoteCtx = PdaRemoteMediaContext(
        nodeId: 'desktop-win',
        workspacePath: 'C:/Users/chen/project',
        cache: cache,
      );

      final entry = HubRemoteTranscriptEntry(
        id: 'e-err-1',
        type: 'assistant_message',
        timestamp: DateTime.utc(2026, 12, 28, 0, 3),
        text: '![Offline shot](C:/Users/chen/offline.png)',
      );

      await tester.pumpWidget(
        _wrap360(
          child: TranscriptEntryCard(
            entry: entry,
            remoteMediaContext: remoteCtx,
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find
            .byKey(
              const ValueKey<String>(
                'inline-remote-image-error-C:/Users/chen/offline.png',
              ),
            )
            .evaluate()
            .isNotEmpty,
        description: 'offline error fallback card for offline.png',
      );

      final errorFinder = find.byKey(
        const ValueKey<String>(
          'inline-remote-image-error-C:/Users/chen/offline.png',
        ),
      );
      expect(errorFinder, findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(errorFinder);
      await _pumpUntil(
        tester,
        () => find
            .byKey(
              const ValueKey<String>(
                'inline-remote-image-C:/Users/chen/offline.png',
              ),
            )
            .evaluate()
            .isNotEmpty,
        description: 'recovered inline remote image after retry tap',
      );

      expect(attempt, 2);
      expect(
        find.byKey(
          const ValueKey<String>(
            'inline-remote-image-C:/Users/chen/offline.png',
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  _observedTestWidgets(
    'disk cache renders immediately and stale-while-revalidate swaps overwritten GIF on 200',
    (tester) async {
      tester.view.physicalSize = const Size(360, 792);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final gifV2 = Uint8List.fromList(<int>[..._kGifBytes]);
      // Pre-populate disk cache as if loaded in a previous session.
      final seedCache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async => HubRemoteFileBytesResult(
          bytes: _kGifBytes,
          mimeType: 'image/gif',
          etag: '"chibi-v1"',
        ),
      );
      await tester.runAsync(
        () => seedCache.fetch(
          nodeId: 'desktop-win',
          path: 'chibi/mood.gif',
          workspacePath: 'C:/Users/chen/project',
        ),
      );

      final seenIfNoneMatch = <String?>[];
      final liveCache = PdaRemoteMediaCache(
        cacheDirProvider: () async => tempDir,
        fetcher: ({
          required nodeId,
          required path,
          workspacePath,
          maxWidth,
          ifNoneMatch,
        }) async {
          seenIfNoneMatch.add(ifNoneMatch);
          return HubRemoteFileBytesResult(
            bytes: gifV2,
            mimeType: 'image/gif',
            etag: '"chibi-v2"',
          );
        },
      );

      final entry = HubRemoteTranscriptEntry(
        id: 'e-swr-1',
        type: 'assistant_message',
        timestamp: DateTime.utc(2026, 12, 28, 0, 4),
        text: '![Chibi](chibi/mood.gif)',
      );

      await tester.pumpWidget(
        _wrap360(
          child: TranscriptEntryCard(
            entry: entry,
            remoteMediaContext: PdaRemoteMediaContext(
              nodeId: 'desktop-win',
              workspacePath: 'C:/Users/chen/project',
              cache: liveCache,
            ),
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(
                  const ValueKey<String>(
                    'inline-remote-img-pixels-chibi/mood.gif-1',
                  ),
                )
                .evaluate()
                .isNotEmpty,
        description:
            'stale-while-revalidate to swap overwritten GIF to revision 1',
      );

      expect(seenIfNoneMatch, <String?>['"chibi-v1"']);
      expect(
        find.byKey(
          const ValueKey<String>('inline-remote-img-pixels-chibi/mood.gif-1'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'resolveMarkdownImagePath blocks UNC, protocol-relative, Win32 device, and percent-encoded bypass prefixes',
    () {
      const blocked = <String>[
        r'\\192.0.2.1\share\leak.png',
        '//192.0.2.1/share/leak.png',
        'file://192.0.2.1/share/leak.png',
        'file:////192.0.2.1/share/leak.png',
        r'\\.\pipe\ntlm',
        r'\\?\C:\Windows\win.ini',
        r'\??\C:\Windows\win.ini',
        r'/\192.0.2.1/share/leak.png',
        r'\/192.0.2.1/share/leak.png',
        // Percent-encoded relative bypasses must be rejected post-decode.
        '%5C%5C192.0.2.1%5Cshare%5Cleak.png',
        '%2F%2F192.0.2.1/share/leak.png',
        '%5C%3F%3F%5CC:/Windows/win.ini',
        '%20//192.0.2.1/share/leak.png',
        '%66%69%6C%65://192.0.2.1/share/leak.png',
        '%2Fetc/passwd',
        'C%3A/Windows/win.ini',
        'innocent%00.png',
        '/tmp/img%00.png',
        'C:/repo/img%00.png',
        r'\Device\Mup\192.0.2.1\share\a.png',
        r'\Windows\win.ini',
        '%5CDevice%5CMup%5C192.0.2.1%5Cshare%5Ca.png',
      ];
      for (final raw in blocked) {
        expect(
          resolveMarkdownImagePath(raw, allowRelative: true),
          isNull,
          reason: 'Expected UNC/device path to be rejected: $raw',
        );
        expect(
          resolveLocalMarkdownImagePath(raw),
          isNull,
          reason: 'Expected local UNC/device path to be rejected: $raw',
        );
      }

      // Legitimate local POSIX, Windows drive, file://localhost, and relative paths still work.
      expect(
        resolveMarkdownImagePath('/tmp/photo.png', allowRelative: true),
        '/tmp/photo.png',
      );
      expect(
        resolveMarkdownImagePath(r'C:\repo\shot.png', allowRelative: true),
        r'C:\repo\shot.png',
      );
      expect(
        resolveMarkdownImagePath(
          'file:///C:/repo/shot.png',
          allowRelative: true,
        ),
        'C:/repo/shot.png',
      );
      expect(
        resolveMarkdownImagePath('assets/plot.png', allowRelative: true),
        'assets/plot.png',
      );
    },
  );
}
