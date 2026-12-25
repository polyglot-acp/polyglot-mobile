
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: brightness,
        accentId: 'supernova',
      ),
      home: disableAnimations
          ? MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: child,
            )
          : child,
    ),
  );
}

List<InlineSpan> _collectSpans(InlineSpan root) {
  final result = <InlineSpan>[root];
  if (root is TextSpan && root.children != null) {
    for (final child in root.children!) {
      result.addAll(_collectSpans(child));
    }
  }
  return result;
}

List<TextSpan> _collectAllTextSpans(WidgetTester tester) {
  final spans = <TextSpan>[];
  for (final element in find.bySubtype<RichText>().evaluate()) {
    final rt = element.widget as RichText;
    for (final span in _collectSpans(rt.text)) {
      if (span is TextSpan) {
        spans.add(span);
      }
    }
  }
  return spans;
}

void main() {
  group('Deliverable D: Safe allowlisted inline HTML, highlighter & shimmer', () {
    test(
      'parseSanitizedHexColor and parseSanitizedInlineStyle validate, clamp, and reject unsafe CSS',
      () {
        // Strict hex validation.
        expect(parseSanitizedHexColor('#abc'), const Color(0xFFAABBCC));
        expect(parseSanitizedHexColor('#E8B4A0'), const Color(0xFFE8B4A0));
        expect(parseSanitizedHexColor('red'), isNull);
        expect(parseSanitizedHexColor('rgb(255, 0, 0)'), isNull);
        expect(parseSanitizedHexColor('#12345678'), isNull);

        // Valid declarations with clamping.
        final parsed = parseSanitizedInlineStyle(
          'color: #E8B4A0; opacity: 0.05; font-size: 2.5em; letter-spacing: 9px; '
          'background-color: #A8C3BC; position: fixed; background-image: url(https://evil.example/a.png);',
          allowBackgroundColor: false,
        );
        expect(parsed.color, const Color(0xFFE8B4A0));
        expect(parsed.opacity, 0.25); // clamped floor
        expect(parsed.fontSizeScale, 1.35); // clamped ceiling
        expect(parsed.letterSpacingPx, 3.0); // clamped ceiling
        expect(parsed.backgroundColor, isNull); // blocked when not allowed

        // Clamping lower bounds & background-color when allowed.
        final markStyle = parseSanitizedInlineStyle(
          'background-color: #A8C3BC; opacity: 2.0; font-size: 0.2em; letter-spacing: -4px;',
          allowBackgroundColor: true,
        );
        expect(markStyle.backgroundColor, const Color(0xFFA8C3BC));
        expect(markStyle.opacity, 1.0);
        expect(markStyle.fontSizeScale, 0.75);
        expect(markStyle.letterSpacingPx, -0.5);

        // Disallowed CSS units & injection attempts rejected.
        final unsafe = parseSanitizedInlineStyle(
          'font-size: 48px; color: expression(alert(1)); '
          'letter-spacing: javascript:void(0); opacity: NaN;',
          allowBackgroundColor: true,
        );
        expect(unsafe.isEmpty, isTrue);

        // Shimmer attribute detection.
        expect(
          isShimmerSpanAttributes(const <String, String>{
            'data-effect': 'shimmer',
          }),
          isTrue,
        );
        expect(
          isShimmerSpanAttributes(const <String, String>{
            'data-shimmer': 'iridescent',
          }),
          isTrue,
        );
        expect(
          isShimmerSpanAttributes(const <String, String>{
            'data-shimmer': 'none',
          }),
          isFalse,
        );
      },
    );

    testWidgets(
      'RichInlineMarkdown renders allowlisted span/mark/small alongside Markdown and rejects XSS/remote images',
      (tester) async {
        final tappedLinks = <String>[];
        const sample = '''
Normal **bold** and *italic* with `inline_code` and [safe link](https://example.com).

<span style="color:#E8B4A0; opacity:0.8; font-size:1.15em; letter-spacing:1.2px">Warm ink</span>
<mark>Default wash</mark>
<mark style="background-color:#A8C3BC">Morandi wash</mark>
<small>Quiet whisper</small>
<script>alert("xss")</script>
<img src="https://evil.example/pixel.png" alt="tracker" />
<a href="javascript:alert(1)">unsafe anchor</a>
<span style="color:#FFF">unclosed graceful fallback
''';

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                child: RichInlineMarkdown(
                  data: sample,
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                  onTapLink: (url, _) => tappedLinks.add(url),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final spans = _collectAllTextSpans(tester);
        final combinedText = spans.map((s) => s.text ?? '').join();

        // Standard Markdown & safe inline HTML content preserved.
        expect(combinedText, contains('bold'));
        expect(combinedText, contains('Warm ink'));
        expect(combinedText, contains('Default wash'));
        expect(combinedText, contains('Morandi wash'));
        expect(combinedText, contains('Quiet whisper'));
        expect(combinedText, contains('unclosed graceful fallback'));

        // <script> content completely stripped.
        expect(combinedText, isNot(contains('alert("xss")')));

        // Zero Image widgets spawned from raw HTML <img>.
        expect(find.byType(Image), findsNothing);

        // Verify styled span attributes applied.
        final warmSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Warm ink'),
        );
        expect(warmSpan.style?.letterSpacing, 1.2);
        expect(warmSpan.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));

        // Verify <mark> renders with hand-drawn ChiselTipHighlightPainter & sanitized color.
        final markWidgets = tester
            .widgetList<RichInlineChiselMark>(find.byType(RichInlineChiselMark))
            .toList(growable: false);
        expect(markWidgets.length, 2);
        final morandiMark = markWidgets.firstWhere(
          (w) => w.seedText.contains('Morandi wash'),
        );
        expect(morandiMark.markerColor.r, closeTo(0xA8 / 255.0, 0.02));

        // Verify <small> reduces font size to ~0.84x.
        final smallSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Quiet whisper'),
        );
        expect(smallSpan.style?.fontSize, lessThan(14.0));

        // No unsafe link triggered.
        expect(tappedLinks, isEmpty);
      },
    );

    testWidgets(
      'RichInlineMarkdown bounds nested font-size, preserves inner colors & Markdown links inside mark/span, blocks table/img URL leakage, and skips empty shimmer',
      (tester) async {
        final tappedLinks = <String>[];
        const baseFontSize = 14.0;
        const payload = '''
<span style="font-size:1.35em"><span style="font-size:1.35em"><span style="font-size:1.35em"><span style="font-size:1.35em">Bounded size</span></span></span></span>

<small><span style="color:#E8B4A0">Inner wins</span></small>

<mark>[Docs Link](https://example.com/docs)</mark>

<a href="https://evil.example/phish">Plain anchor label</a>

<img src="https://evil.example/hidden.png" />

<table><tr><td colspan="100">Cell A</td></tr></table>

<span data-effect="shimmer"></span>
''';

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                child: RichInlineMarkdown(
                  data: payload,
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                  baseTextStyle: const TextStyle(
                    fontSize: baseFontSize,
                    color: Color(0xFFE4DFD7),
                  ),
                  onTapLink: (url, _) => tappedLinks.add(url),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final spans = _collectAllTextSpans(tester);
        final combinedText = spans.map((s) => s.text ?? '').join();

        // Nested 1.35em^4 must stay strictly clamped <= 1.35 * baseFontSize.
        final boundedSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Bounded size'),
        );
        expect(
          boundedSpan.style?.fontSize,
          lessThanOrEqualTo(baseFontSize * 1.35 + 0.01),
        );

        // Inner span color is preserved inside outer <small>.
        final innerSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Inner wins'),
        );
        expect(innerSpan.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));

        // Markdown link inside <mark> keeps its LinkTextSpan & tap handler.
        final linkSpans = spans.whereType<LinkTextSpan>().toList();
        expect(
          linkSpans.any((l) => l.url == 'https://example.com/docs'),
          isTrue,
        );
        final docsLink = linkSpans.firstWhere(
          (l) => l.url == 'https://example.com/docs',
        );
        expect(docsLink.onTap, isNotNull);
        docsLink.onTap!.call();
        expect(tappedLinks, contains('https://example.com/docs'));

        // Raw <a> strips href cleanly; <img> is hidden with zero URL leakage.
        expect(combinedText, contains('Plain anchor label'));
        expect(combinedText, isNot(contains('evil.example/phish')));
        expect(combinedText, isNot(contains('evil.example/hidden.png')));
        expect(
          linkSpans.any((l) => l.url.contains('evil.example')),
          isFalse,
        );

        // Empty shimmer span mounts zero AnimationControllers.
        expect(find.byType(RichInlineShimmerText), findsNothing);
      },
    );

    testWidgets(
      'RoomStyle value equality, cached Room Markdown theme identity, and nested color+opacity preservation',
      (tester) async {
        const pack = PdaRoomPackData(
          colors: <String, int>{'accentWarm': 0xFFE8B4A0},
          ambientWhisper: 'Quiet stream',
        );
        final styleA = RoomStyle.fromPack(pack, brightness: Brightness.dark);
        final styleB = RoomStyle.fromPack(pack, brightness: Brightness.dark);
        expect(styleA, equals(styleB));
        expect(styleA.hashCode, equals(styleB.hashCode));

        late GptMarkdownThemeData theme1;
        late GptMarkdownThemeData theme2;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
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
                        '<span style="color:#E8B4A0"><span style="opacity:0.6">Soft rose</span></span>',
                    isRoomMode: true,
                    roomStyle: RoomStyle.editorialNight,
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Identical Room Mode theme instance preserves GptMarkdown's segment cache.
        expect(identical(theme1, theme2), isTrue);

        // Nested opacity-only inner span keeps outer RGB color + inner alpha.
        final spans = _collectAllTextSpans(tester);
        final softRose = spans.firstWhere(
          (s) => (s.text ?? '').contains('Soft rose'),
        );
        expect(softRose.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));
        expect(softRose.style?.color?.a, closeTo(0.6, 0.05));
      },
    );

    testWidgets(
      'RichInlineShimmerText animates smoothly, respects disableAnimations, and disposes cleanly',
      (tester) async {
        // 1. Active shimmer animation + clean disposal on unmount.
        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: RichInlineMarkdown(
                data:
                    'Hold <span data-effect="shimmer">starlight</span> and '
                    '<span data-shimmer="iridescent">prism</span>.',
                isRoomMode: true,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byType(RichInlineShimmerText), findsNWidgets(2));
        expect(
          find.byKey(const ValueKey<String>('rich-inline-shimmer-active')),
          findsNWidgets(2),
        );

        // Advance animation several frames and unmount to verify clean dispose.
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        await tester.pumpAndSettle();
        expect(find.byType(RichInlineShimmerText), findsNothing);

        // 2. Respects MediaQuery.disableAnimationsOf(context) == true.
        await tester.pumpWidget(
          _wrapApp(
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

        expect(
          find.byKey(const ValueKey<String>('rich-inline-shimmer-static')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('rich-inline-shimmer-active')),
          findsNothing,
        );
      },
    );
  });
}
