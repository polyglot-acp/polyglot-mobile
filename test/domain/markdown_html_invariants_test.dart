import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_record.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/home/home_session_models.dart';
import 'package:polyglot_mobile/ui/widgets/assistant_markdown_blocks.dart';
import 'package:polyglot_mobile/ui/widgets/chat_session_actions_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/inline_image_lightbox.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/wire_fixtures.dart';
import 'domain_test_helpers.dart';

final List<int> _kTinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

List<TextSpan> _collectAllTextSpans(WidgetTester tester) {
  List<InlineSpan> walk(InlineSpan root) {
    final out = <InlineSpan>[root];
    if (root is TextSpan && root.children != null) {
      for (final c in root.children!) {
        out.addAll(walk(c));
      }
    }
    return out;
  }

  final spans = <TextSpan>[];
  for (final element in find.bySubtype<RichText>().evaluate()) {
    final rt = element.widget as RichText;
    for (final span in walk(rt.text)) {
      if (span is TextSpan) spans.add(span);
    }
  }
  return spans;
}

void main() {
  group('Inline HTML sanitization, XSS defense & Chisel-Tip highlight', () {
    test('parseSanitizedHexColor, parseSanitizedInlineStyle & shimmer attributes clamp and reject unsafe CSS', () {
      expect(parseSanitizedHexColor('#abc'), const Color(0xFFAABBCC));
      expect(parseSanitizedHexColor('#E8B4A0'), const Color(0xFFE8B4A0));
      expect(parseSanitizedHexColor('red'), isNull);
      expect(parseSanitizedHexColor('#12345678'), isNull);

      final parsed = parseSanitizedInlineStyle(
        'color: #E8B4A0; opacity: 0.05; font-size: 2.5em; letter-spacing: 9px; '
        'background-color: #A8C3BC; position: fixed; background-image: url(https://evil.example/a.png);',
        allowBackgroundColor: false,
      );
      expect(parsed.color, const Color(0xFFE8B4A0));
      expect(parsed.opacity, 0.25);
      expect(parsed.fontSizeScale, 1.35);
      expect(parsed.letterSpacingPx, 3.0);
      expect(parsed.backgroundColor, isNull);

      final markStyle = parseSanitizedInlineStyle(
        'background-color: #A8C3BC; opacity: 2.0; font-size: 0.2em; letter-spacing: -4px;',
        allowBackgroundColor: true,
      );
      expect(markStyle.backgroundColor, const Color(0xFFA8C3BC));
      expect(markStyle.opacity, 1.0);
      expect(markStyle.fontSizeScale, 0.75);
      expect(markStyle.letterSpacingPx, -0.5);

      expect(
        parseSanitizedInlineStyle(
          'font-size: 48px; color: expression(alert(1)); opacity: NaN;',
          allowBackgroundColor: true,
        ).isEmpty,
        isTrue,
      );

      expect(isShimmerSpanAttributes(const <String, String>{'data-effect': 'shimmer'}), isTrue);
      expect(isShimmerSpanAttributes(const <String, String>{'data-shimmer': 'iridescent'}), isTrue);
      expect(isShimmerSpanAttributes(const <String, String>{'data-shimmer': 'none'}), isFalse);
    });

    test('parseShimmerColors, parseShimmerSpeed, resolveShimmerColors & resolveShimmerDuration enforce gradient/velocity contract', () {
      // Default gilded shimmer stays 100% backwards-compatible.
      final defaultCfg = parseShimmerConfig(const <String, String>{
        'data-effect': 'shimmer',
      });
      expect(defaultCfg.customColors, isNull);
      expect(defaultCfg.speed, 1.0);
      expect(RichInlineShimmerText.resolveShimmerDuration(defaultCfg.speed), const Duration(milliseconds: 5500));

      final defaultNightStops = RichInlineShimmerText.resolveShimmerColors(
        RoomStyle.editorialNight,
        isDark: true,
      );
      expect(defaultNightStops, hasLength(3));
      expect(defaultNightStops.first, equals(defaultNightStops.last));
      expect(
        RichInlineShimmerText.resolveShimmerColors(
          RoomStyle.editorialNight,
          isDark: true,
          customColors: null,
        ),
        equals(defaultNightStops),
      );

      // 2, 3, and 4 valid 6-digit hex colors (case-insensitive, trimmed).
      final two = parseShimmerColors(' #a8c3bc , #E8B4A0 ');
      expect(two, const <Color>[Color(0xFFA8C3BC), Color(0xFFE8B4A0)]);
      final twoLoop = RichInlineShimmerText.resolveShimmerColors(
        RoomStyle.editorialNight,
        isDark: true,
        customColors: two,
      );
      expect(twoLoop, const <Color>[
        Color(0xFFA8C3BC),
        Color(0xFFE8B4A0),
        Color(0xFFA8C3BC),
      ]);

      final three = parseShimmerColors('#FF6B6B,#ffd93d,#6BCB77');
      expect(three, const <Color>[
        Color(0xFFFF6B6B),
        Color(0xFFFFD93D),
        Color(0xFF6BCB77),
      ]);
      final threeLoop = RichInlineShimmerText.resolveShimmerColors(
        RoomStyle.editorialNight,
        isDark: true,
        customColors: three,
      );
      expect(threeLoop, const <Color>[
        Color(0xFFFF6B6B),
        Color(0xFFFFD93D),
        Color(0xFF6BCB77),
        Color(0xFFFF6B6B),
      ]);

      final four = parseShimmerColors('#6366F1, #EC4899, #F59E0B, #10B981');
      expect(four, hasLength(4));
      final fourLoop = RichInlineShimmerText.resolveShimmerColors(
        RoomStyle.editorialNight,
        isDark: true,
        customColors: four,
      );
      expect(fourLoop, hasLength(5));
      expect(fourLoop.first, equals(fourLoop.last));

      // Already-closed loop does not append a redundant duplicate stop.
      final closedLoop = RichInlineShimmerText.resolveShimmerColors(
        RoomStyle.editorialNight,
        isDark: true,
        customColors: const <Color>[
          Color(0xFF6366F1),
          Color(0xFFEC4899),
          Color(0xFF6366F1),
        ],
      );
      expect(closedLoop, hasLength(3));
      expect(closedLoop.first, equals(closedLoop.last));

      // Malformed / fewer than 2 / more than 4 colors gracefully fall back.
      expect(parseShimmerColors(null), isNull);
      expect(parseShimmerColors(''), isNull);
      expect(parseShimmerColors('   '), isNull);
      expect(parseShimmerColors('#6366F1'), isNull);
      expect(parseShimmerColors('#abc,#def'), isNull);
      expect(parseShimmerColors('#11223344,#55667788'), isNull);
      expect(parseShimmerColors('red,blue'), isNull);
      expect(parseShimmerColors('#6366F1,bad,#EC4899'), isNull);
      expect(parseShimmerColors('#6366F1,'), isNull);
      expect(parseShimmerColors('#111111,#222222,#333333,#444444,#555555'), isNull);
      expect(parseShimmerColors('#6366F1,url(https://evil.example)'), isNull);
      expect(
        RichInlineShimmerText.resolveShimmerColors(
          RoomStyle.editorialNight,
          isDark: true,
          customColors: const <Color>[Color(0xFF6366F1)],
        ),
        equals(defaultNightStops),
      );

      // Speed parsing & [0.3, 2.0] clamping + invalid/non-finite fallback to 1.0.
      expect(parseShimmerSpeed(null), 1.0);
      expect(parseShimmerSpeed(''), 1.0);
      expect(parseShimmerSpeed('  0.5  '), 0.5);
      expect(parseShimmerSpeed('1.2'), 1.2);
      expect(parseShimmerSpeed('0.3'), 0.3);
      expect(parseShimmerSpeed('2.0'), 2.0);
      expect(parseShimmerSpeed('0.05'), 0.3);
      expect(parseShimmerSpeed('5.0'), 2.0);
      expect(parseShimmerSpeed('0'), 1.0);
      expect(parseShimmerSpeed('-1.5'), 1.0);
      expect(parseShimmerSpeed('NaN'), 1.0);
      expect(parseShimmerSpeed('Infinity'), 1.0);
      expect(parseShimmerSpeed('-Infinity'), 1.0);
      expect(parseShimmerSpeed('fast'), 1.0);
      expect(parseShimmerSpeed('1.5x'), 1.0);

      expect(RichInlineShimmerText.resolveShimmerDuration(0.5), const Duration(milliseconds: 11000));
      expect(RichInlineShimmerText.resolveShimmerDuration(2.0), const Duration(milliseconds: 2750));
      expect(RichInlineShimmerText.resolveShimmerDuration(0.1), Duration(milliseconds: (5500 / 0.3).round()));
      expect(RichInlineShimmerText.resolveShimmerDuration(9.0), const Duration(milliseconds: 2750));
      expect(RichInlineShimmerText.resolveShimmerDuration(double.nan), const Duration(milliseconds: 5500));
      expect(RichInlineShimmerText.resolveShimmerDuration(-2.0), const Duration(milliseconds: 5500));
    });

    test('ChiselTipHighlightPainter geometry is deterministic and bounded', () {
      const rect = Rect.fromLTWH(0, 0, 120, 22);
      final g1 = ChiselTipHighlightPainter.buildLineStrokeGeometry(
        lineRect: rect,
        seedText: 'Golden ratio highlight',
        lineIndex: 0,
      );
      final g2 = ChiselTipHighlightPainter.buildLineStrokeGeometry(
        lineRect: rect,
        seedText: 'Golden ratio highlight',
        lineIndex: 0,
      );
      final gOther = ChiselTipHighlightPainter.buildLineStrokeGeometry(
        lineRect: rect,
        seedText: 'Different phrase',
        lineIndex: 0,
      );
      expect(g1, equals(g2));
      expect(g1, isNot(equals(gOther)));
      expect(g1.slantDegrees, inInclusiveRange(8.0, 14.0));
      expect(g1.overshootLeft, inInclusiveRange(2.0, 4.0));
      for (final wobble in <double>[...g1.topControlOffsets, ...g1.bottomControlOffsets]) {
        expect(wobble, inInclusiveRange(-1.2, 1.2));
      }
    });

    testWidgets(
      'RichInlineMarkdown renders allowlisted tags, blocks XSS/img/href leakage, clamps nested em, and preserves links in <mark>',
      (tester) async {
        final tappedLinks = <String>[];
        const baseFontSize = 14.0;
        const payload = '''
Normal **bold** with [safe](https://example.com).
<span style="color:#E8B4A0; opacity:0.8; letter-spacing:1.2px">Warm ink</span>
<span style="font-size:1.35em"><span style="font-size:1.35em"><span style="font-size:1.35em">Bounded size</span></span></span>
<span style="color:#E8B4A0"><span style="opacity:0.6">Soft rose</span></span>
<mark style="background-color:#A8C3BC">[Docs Link](https://example.com/docs)</mark>
<small>Quiet whisper</small>
<script>alert("xss")</script>
<img src="https://evil.example/pixel.png" alt="tracker" />
<a href="https://evil.example/phish">Plain anchor label</a>
<span data-effect="shimmer"></span>
''';

        await tester.pumpWidget(
          wrapDomainTestApp(
            Scaffold(
              body: SingleChildScrollView(
                child: RichInlineMarkdown(
                  data: payload,
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                  baseTextStyle: const TextStyle(fontSize: baseFontSize, color: Color(0xFFE4DFD7)),
                  onTapLink: (url, _) => tappedLinks.add(url),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final spans = _collectAllTextSpans(tester);
        final combinedText = spans.map((s) => s.text ?? '').join();

        expect(combinedText, contains('Warm ink'));
        expect(combinedText, contains('Quiet whisper'));
        expect(combinedText, contains('Plain anchor label'));
        expect(combinedText, isNot(contains('alert("xss")')));
        expect(combinedText, isNot(contains('evil.example')));
        expect(find.byType(Image), findsNothing);
        expect(find.byType(RichInlineShimmerText), findsNothing);

        final bounded = spans.firstWhere((s) => (s.text ?? '').contains('Bounded size'));
        expect(bounded.style?.fontSize, lessThanOrEqualTo(baseFontSize * 1.35 + 0.01));

        final softRose = spans.firstWhere((s) => (s.text ?? '').contains('Soft rose'));
        expect(softRose.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));
        expect(softRose.style?.color?.a, closeTo(0.6, 0.05));

        final smallSpan = spans.firstWhere((s) => (s.text ?? '').contains('Quiet whisper'));
        expect(smallSpan.style?.fontSize, lessThan(baseFontSize));

        final linkSpans = spans.whereType<LinkTextSpan>().toList();
        expect(linkSpans.any((l) => l.url.contains('evil.example')), isFalse);
        final docsLink = linkSpans.firstWhere((l) => l.url == 'https://example.com/docs');
        docsLink.onTap!.call();
        expect(tappedLinks, contains('https://example.com/docs'));

        final markWidget = tester.widget<RichInlineChiselMark>(find.byType(RichInlineChiselMark));
        expect(markWidget.markerColor.r, closeTo(0xA8 / 255.0, 0.02));
      },
    );

    testWidgets(
      'RichInlineShimmerText animates, honors disableAnimations, caches Room Markdown theme, and wraps multi-line <mark> cleanly',
      (tester) async {
        const pack = PdaRoomPackData(colors: <String, int>{'accentWarm': 0xFFE8B4A0});
        final styleA = RoomStyle.fromPack(pack, brightness: Brightness.dark);
        final styleB = RoomStyle.fromPack(pack, brightness: Brightness.dark);
        late GptMarkdownThemeData theme1;
        late GptMarkdownThemeData theme2;

        await tester.pumpWidget(
          wrapDomainTestApp(
            Scaffold(
              body: SizedBox(
                width: 180,
                child: Builder(
                  builder: (context) {
                    theme1 = buildAssistantMarkdownTheme(
                      context,
                      colors: context.colors,
                      isDark: true,
                      isRoomMode: true,
                      roomStyle: styleA,
                    );
                    theme2 = buildAssistantMarkdownTheme(
                      context,
                      colors: context.colors,
                      isDark: true,
                      isRoomMode: true,
                      roomStyle: styleB,
                    );
                    return const RichInlineMarkdown(
                      data:
                          '<mark>Long wrapped phrase with **bold** and \$x^2\$ plus '
                          '<span data-effect="shimmer">starlight</span></mark>',
                      isRoomMode: true,
                      roomStyle: RoomStyle.editorialNight,
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(identical(theme1, theme2), isTrue);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey<String>('rich-inline-shimmer-active')), findsOneWidget);
        expect(tester.getSize(find.byType(RichInlineChiselMark)).width, lessThanOrEqualTo(180.0));

        // Unmount disposes cleanly; disableAnimations renders static span.
        await tester.pumpWidget(
          wrapDomainTestApp(
            const Scaffold(
              body: RichInlineMarkdown(
                data: '<span data-effect="shimmer">still starlight</span>',
                isRoomMode: true,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('rich-inline-shimmer-static')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('rich-inline-shimmer-active')), findsNothing);
      },
    );

    testWidgets(
      'RichInlineShimmerText supports custom gradients, clamped velocity, viewport-aware pausing & clean dispose',
      (tester) async {
        const markdown =
            '<span data-effect="shimmer">gilded</span> '
            '<span data-effect="shimmer" data-colors="#6366F1, #ec4899, #F59E0B" data-speed="1.5">prism</span> '
            '<span data-effect="shimmer" data-colors="#112233" data-speed="8.0">clamped</span> '
            '<span data-effect="shimmer" data-colors="not-hex" data-speed="NaN">fallback</span>';

        await tester.pumpWidget(
          wrapDomainTestApp(
            const Scaffold(
              body: RichInlineMarkdown(
                data: markdown,
                isRoomMode: true,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);

        final widgets = tester
            .widgetList<RichInlineShimmerText>(find.byType(RichInlineShimmerText))
            .toList(growable: false);
        expect(widgets, hasLength(4));

        // 1) Default gilded
        expect(widgets[0].customColors, isNull);
        expect(widgets[0].speed, 1.0);

        // 2) Custom 3-color gradient + 1.5x speed
        expect(widgets[1].customColors, const <Color>[
          Color(0xFF6366F1),
          Color(0xFFEC4899),
          Color(0xFFF59E0B),
        ]);
        expect(widgets[1].speed, 1.5);

        // 3) Single color falls back to gilded; speed 8.0 clamps to 2.0
        expect(widgets[2].customColors, isNull);
        expect(widgets[2].speed, 2.0);

        // 4) Malformed color & NaN speed fall back cleanly
        expect(widgets[3].customColors, isNull);
        expect(widgets[3].speed, 1.0);

        // RepaintBoundary isolates each active shimmer span.
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey<String>('rich-inline-shimmer-active')).first,
            matching: find.byType(RepaintBoundary),
          ),
          findsWidgets,
        );

        // Viewport-aware pausing: off-screen shimmer inside ScrollView stops
        // ticking until scrolled into view, then pauses again when scrolled out.
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        await tester.pumpWidget(
          wrapDomainTestApp(
            Scaffold(
              body: SizedBox(
                height: 300,
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(height: 1200),
                      RichInlineMarkdown(
                        data:
                            '<span data-effect="shimmer" data-colors="#6366F1,#EC4899" data-speed="0.5">below fold</span>',
                        isRoomMode: true,
                        roomStyle: RoomStyle.editorialNight,
                      ),
                      SizedBox(height: 600),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        // Pump one frame to let the post-frame viewport check settle.
        await tester.pump();
        final shimmerFinder = find.byType(RichInlineShimmerText);
        final shimmerState = tester.state<RichInlineShimmerTextState>(shimmerFinder);
        expect(shimmerState.durationForTesting, const Duration(milliseconds: 11000));
        expect(shimmerState.isAnimatingForTesting, isFalse);

        // Scroll into view -> resumes smoothly.
        scrollController.jumpTo(1100);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(shimmerState.isAnimatingForTesting, isTrue);

        // Scroll back off-screen -> pauses cleanly.
        scrollController.jumpTo(0);
        await tester.pump();
        expect(shimmerState.isAnimatingForTesting, isFalse);

        // Dynamic speed update + clean unmount/dispose stability.
        await tester.pumpWidget(
          wrapDomainTestApp(
            const Scaffold(
              body: RichInlineShimmerText(
                spans: <InlineSpan>[TextSpan(text: 'velocity shift')],
                baseStyle: TextStyle(fontSize: 14),
                roomStyle: RoomStyle.editorialNight,
                isDark: true,
                customColors: <Color>[Color(0xFF6366F1), Color(0xFF10B981)],
                speed: 2.0,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        final directState = tester.state<RichInlineShimmerTextState>(
          find.byType(RichInlineShimmerText),
        );
        expect(directState.durationForTesting, const Duration(milliseconds: 2750));
        expect(directState.isAnimatingForTesting, isTrue);

        await tester.pumpWidget(
          wrapDomainTestApp(
            const Scaffold(
              body: RichInlineShimmerText(
                spans: <InlineSpan>[TextSpan(text: 'velocity shift')],
                baseStyle: TextStyle(fontSize: 14),
                roomStyle: RoomStyle.editorialNight,
                isDark: true,
                customColors: <Color>[Color(0xFF6366F1), Color(0xFF10B981)],
                speed: 0.4,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          directState.durationForTesting,
          Duration(milliseconds: (5500 / 0.4).round()),
        );
        expect(directState.isAnimatingForTesting, isTrue);

        // Unmount cleans up listeners & ticker with zero exceptions.
        await tester.pumpWidget(wrapDomainTestApp(const Scaffold(body: SizedBox.shrink())));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Assistant Markdown block parsing, local image lightbox & text formatters', () {
    test('resolveLocalMarkdownImagePath & parseAssistantMarkdownBlocks enforce CommonMark safety rules', () {
      expect(resolveLocalMarkdownImagePath('/tmp/photo.jpg'), '/tmp/photo.jpg');
      expect(resolveLocalMarkdownImagePath('file:///tmp/my%20photo.jpg?v=1#p'), '/tmp/my photo.jpg');
      expect(resolveLocalMarkdownImagePath('file://localhost/tmp/photo.jpg'), '/tmp/photo.jpg');
      expect(resolveLocalMarkdownImagePath(r'C:\Users\demo\pic.png'), r'C:\Users\demo\pic.png');
      expect(resolveLocalMarkdownImagePath('file:///C:/Users/demo/my%20pic.png'), 'C:/Users/demo/my pic.png');
      expect(resolveLocalMarkdownImagePath('</var/tmp/with spaces.png>'), '/var/tmp/with spaces.png');
      expect(resolveLocalMarkdownImagePath('/tmp/chart_(1).png "Annual chart"'), '/tmp/chart_(1).png');
      expect(resolveLocalMarkdownImagePath('https://example.com/a.png'), isNull);
      expect(resolveLocalMarkdownImagePath('data:image/png;base64,abc'), isNull);
      expect(resolveLocalMarkdownImagePath('images/relative.png'), isNull);
      expect(resolveLocalMarkdownImagePath('file://[::bad'), isNull);

      final blocks = parseAssistantMarkdownBlocks(
        'Intro.\n\n![Night sky](/tmp/sky.png)\n\n```md\n![Inside fence](/tmp/ignored.png)\n```\n\nClosing.',
      );
      expect(blocks, hasLength(4));
      expect((blocks[1] as AssistantImageBlock).localPath, '/tmp/sky.png');
      expect(blocks[2], isA<AssistantCodeBlock>());

      expect(
        parseAssistantMarkdownBlocks('```inline``` text.\n\nSecond paragraph.'),
        everyElement(isA<AssistantProseBlock>()),
      );
      expect(
        parseAssistantMarkdownBlocks(r'Use `![a](/tmp/a.png)` or \![b](/tmp/b.png).').single,
        isA<AssistantProseBlock>(),
      );
      expect(
        (parseAssistantMarkdownBlocks('![Chart](/tmp/img_(1).png "Title")').single as AssistantImageBlock).localPath,
        '/tmp/img_(1).png',
      );
      expect(parseAssistantMarkdownBlocks('\$\$\na = 1\n\nb = 2\n\$\$'), hasLength(1));

      final refBlocks = parseAssistantMarkdownBlocks(
        'Read [Docs][docs].\n\nSecond.\n\n[docs]: https://example.com/docs',
      );
      expect(refBlocks, hasLength(2));
      expect((refBlocks[0] as AssistantProseBlock).rawMarkdown, contains('[docs]: https://example.com/docs'));
      expect((refBlocks[0] as AssistantProseBlock).quoteText, 'Read [Docs][docs].');

      expect(
        parseAssistantMarkdownBlocks('[![Thumb](/tmp/a.png)](https://example.com)').single,
        isA<AssistantProseBlock>(),
      );
      expect(
        parseAssistantMarkdownBlocks('- ![A](/tmp/a.png)\n> ![B](/tmp/b.png)'),
        everyElement(isA<AssistantImageBlock>()),
      );
      expect(
        parseAssistantMarkdownBlocks('| Label | Preview |\n| --- | --- |\n| Item | ![img](/tmp/a.png) |').single,
        isA<AssistantProseBlock>(),
      );
    });

    test('formatTranscriptAsMarkdown, session preview extraction, temporal buckets & UTF-16 safe truncation', () {
      final md = formatTranscriptAsMarkdown(
        title: 'Release Checklist',
        nodeName: kLocalPhoneNodeName,
        modelLabel: 'Gemini Pro',
        workspacePath: '/home/dev/app',
        entries: <HubRemoteTranscriptEntry>[
          HubRemoteTranscriptEntry(id: '1', type: kWireUserPrompt, text: 'Run tests', timestamp: DateTime.utc(2026, 12, 22, 12, 0)),
          HubRemoteTranscriptEntry(id: '2', type: kWireToolCall, title: 'flutter test', status: 'completed', timestamp: DateTime.utc(2026, 12, 22, 12, 1)),
          HubRemoteTranscriptEntry(id: '3', type: kWireAssistantMessage, text: 'Passed.', timestamp: DateTime.utc(2026, 12, 22, 12, 2)),
        ],
      );
      expect(md, contains('# Release Checklist'));
      expect(md, contains('### Tool: flutter test'));
      expect(md, contains('Passed.'));

      final preview = extractLatestSessionPreviewFromMaps(const <Map<String, Object?>>[
        <String, Object?>{'type': kWireThought, 'text': 'Hidden thought'},
        <String, Object?>{'type': kWireAssistantMessage, 'text': '## Ready\n\nAll `42` checks passed on [Hub](https://hub.example.com).'},
      ]);
      expect(preview, contains('Ready'));
      expect(preview, isNot(contains('##')));
      expect(preview, isNot(contains('https://hub.example.com')));

      final ref = DateTime(2026, 12, 24, 15, 0);
      expect(classifyHomeTemporalBucket(DateTime(2026, 12, 24, 9, 0), now: ref), HomeTemporalBucket.today);
      expect(classifyHomeTemporalBucket(DateTime(2026, 12, 23, 22, 0), now: ref), HomeTemporalBucket.yesterday);
      expect(classifyHomeTemporalBucket(null, now: ref), HomeTemporalBucket.earlier);

      // Must never split UTF-16 surrogate pair.
      final excerpt = sanitizeSessionExcerpt('aaaa😀bbbb', maxChars: 6);
      expect(excerpt, 'aaaa…');
      expect(excerpt!.codeUnits.any((u) => u >= 0xD800 && u <= 0xDFFF), isFalse);
    });

    testWidgets('renders valid local image with lightbox and falls back gracefully for empty/missing files', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('domain_inline_img_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final existingFile = File(p.join(tmp.path, 'sample.png'))..writeAsBytesSync(_kTinyPngBytes, flush: true);
      final zeroByteFile = File(p.join(tmp.path, 'empty.png'))..writeAsBytesSync(const <int>[], flush: true);
      final missingPath = p.join(tmp.path, 'missing.png');
      final existingUri = Uri.file(existingFile.path).toString();
      final zeroByteUri = Uri.file(zeroByteFile.path).toString();

      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.init(autoConnect: false));

      controller.mirrorStore.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'sessionId': 'sess-img',
            'seq': 1,
            'header': <String, Object?>{'id': 'sess-img', 'nodeId': kLocalPhoneNodeId, 'title': 'Gallery', 'agentId': 'agy', 'status': 'idle'},
            'entries': <Object?>[
              <String, Object?>{
                'id': 'a-img',
                'type': kWireAssistantMessage,
                'text': '![Sample]($existingUri)\n\n![Empty]($zeroByteUri)\n\n![Missing]($missingPath)',
              },
            ],
          },
        ),
      );

      await tester.pumpWidget(
        wrapDomainTestApp(ChatScreen(controller: controller, nodeId: kLocalPhoneNodeId, sessionId: 'sess-img')),
      );
      await tester.pumpAndSettle();

      final resolvedExisting = resolveLocalMarkdownImagePath(existingUri)!;
      final resolvedZero = resolveLocalMarkdownImagePath(zeroByteUri)!;
      final imageCard = find.byKey(ValueKey<String>('inline-local-image-$resolvedExisting'));
      expect(imageCard, findsOneWidget);
      expect(find.byKey(ValueKey<String>('inline-local-image-missing-$resolvedZero')), findsOneWidget);
      expect(find.byKey(ValueKey<String>('inline-local-image-missing-$missingPath')), findsOneWidget);

      await tester.tap(imageCard);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('inline-image-lightbox')), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('inline-image-lightbox-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('inline-image-lightbox')), findsNothing);
    });
  });
}
