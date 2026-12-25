import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/ui/widgets/assistant_markdown_blocks.dart';
import 'package:polyglot_mobile/ui/widgets/responsive_markdown_table.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/wire_fixtures.dart';

const String _kCompact3ColTable = '''
| Metric | Value | Note |
| :--- | :---: | ---: |
| Latency | `12ms` | **OK** |
| Memory | `48MB` | Steady |
''';

const String _kWide5ColTable = '''
| Service | Status | Latency | Owner | Docs |
| :--- | :---: | ---: | :--- | :--- |
| **API Gateway** | `OK` | 12ms | Alice | [Runbook](https://example.com/api) |
| Worker Fleet | `WARN` | — | Bob | `cmd \\| grep` |
| Billing Engine | `OK` | 41ms | — | [Spec](https://example.com/billing) |
''';

Widget _wrapViewportApp(
  Widget body, {
  required Size size,
  Brightness brightness = Brightness.dark,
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: size,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: body,
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('TD-011: Responsive Wide Markdown Table Auto-Pivot & Sticky Lightbox', () {
    test(
      'splitMarkdownWithWideTables leaves 2-3 col & fenced tables untouched and parses 4+ col tables accurately',
      () {
        final compactSegments = splitMarkdownWithWideTables(_kCompact3ColTable);
        expect(compactSegments, hasLength(1));
        expect(compactSegments.single, isA<MarkdownProseSegment>());

        const fencedWide = '''
```markdown
| A | B | C | D |
| --- | --- | --- | --- |
| 1 | 2 | 3 | 4 |
```
''';
        final fencedSegments = splitMarkdownWithWideTables(fencedWide);
        expect(fencedSegments, hasLength(1));
        expect(fencedSegments.single, isA<MarkdownProseSegment>());

        const mixed = '''
Summary header:

| Service | Expr | Escaped | Ref |
| :--- | :---: | ---: | :--- |
| Auth | `a | b` | x \\| y | [Guide][g] |

Closing note.

[g]: https://example.com/guide
''';
        final segments = splitMarkdownWithWideTables(mixed);
        expect(segments, hasLength(3));
        expect(segments[0], isA<MarkdownProseSegment>());
        expect(segments[1], isA<MarkdownWideTableSegment>());
        expect(segments[2], isA<MarkdownProseSegment>());

        final table = (segments[1] as MarkdownWideTableSegment).table;
        expect(table.columnCount, 4);
        expect(table.alignments, const <TextAlign>[
          TextAlign.left,
          TextAlign.center,
          TextAlign.right,
          TextAlign.left,
        ]);
        expect(table.rows, hasLength(1));
        expect(table.rows.first, const <String>[
          'Auth',
          '`a | b`',
          'x | y',
          '[Guide][g]',
        ]);
        expect(table.linkRefDefs['g'], '[g]: https://example.com/guide');
      },
    );

    testWidgets(
      '3-col table stays native Table on 360dp narrow viewport',
      (tester) async {
        useNarrowPhoneViewport(tester);
        await tester.pumpWidget(
          _wrapViewportApp(
            const RichInlineMarkdown(
              data: _kCompact3ColTable,
              isRoomMode: true,
              roomStyle: RoomStyle.editorialNight,
            ),
            size: kNarrowPhoneViewport,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(Table), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('responsive-table-pivot-cards')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
          findsNothing,
        );
      },
    );

    testWidgets(
      '4+-col table auto-pivots into key-value cards on 360dp preserving inline markdown/code/links and omitting em-dash cells',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final tappedLinks = <String>[];

        await tester.pumpWidget(
          _wrapViewportApp(
            RichInlineMarkdown(
              data: _kWide5ColTable,
              isRoomMode: true,
              roomStyle: RoomStyle.editorialNight,
              onTapLink: (url, _) => tappedLinks.add(url),
            ),
            size: kNarrowPhoneViewport,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(Table), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('responsive-table-pivot-cards')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('responsive-table-row-card-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('responsive-table-row-card-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('responsive-table-row-card-2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
          findsOneWidget,
        );

        // Em-dash empty cells are omitted in pivoted cards.
        expect(find.text('—'), findsNothing);

        // Inline Markdown link inside pivoted card remains clickable.
        final runbookFinder = find.textContaining('Runbook', findRichText: true);
        expect(runbookFinder, findsOneWidget);
        await tester.tap(runbookFinder);
        await tester.pumpAndSettle();
        expect(tappedLinks, contains('https://example.com/api'));
      },
    );

    testWidgets(
      '4+-col table stays normal native Table on wide viewport (>= 420dp)',
      (tester) async {
        const wideViewport = Size(600, 800);
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = wideViewport;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _wrapViewportApp(
            const RichInlineMarkdown(
              data: _kWide5ColTable,
              isRoomMode: false,
            ),
            size: wideViewport,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(Table), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('responsive-table-pivot-cards')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Expand Table opens Altitude-2 fullscreen lightbox with frozen Col 1 and closes via button, backdrop tap, and Back',
      (tester) async {
        useNarrowPhoneViewport(tester);

        await tester.pumpWidget(
          _wrapViewportApp(
            const RichInlineMarkdown(
              data: _kWide5ColTable,
              isRoomMode: true,
              roomStyle: RoomStyle.editorialNight,
            ),
            size: kNarrowPhoneViewport,
          ),
        );
        await tester.pumpAndSettle();

        // 1. Open lightbox via Expand Table trigger.
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // 2. Scroll horizontally and prove Col 1 stays frozen while Col 3 scrolls.
        final col1Finder = find.descendant(
          of: find.byKey(const ValueKey<String>('responsive-table-lightbox-row-1')),
          matching: find.text('Worker Fleet'),
        );
        final col3Finder = find.descendant(
          of: find.byKey(const ValueKey<String>('responsive-table-lightbox-row-0')),
          matching: find.text('12ms'),
        );
        expect(col1Finder, findsOneWidget);
        expect(col3Finder, findsOneWidget);

        final col1LeftBefore = tester.getRect(col1Finder).left;
        final col3LeftBefore = tester.getRect(col3Finder).left;

        await tester.drag(
          find.byKey(
            const ValueKey<String>('responsive-table-lightbox-hscroll'),
          ),
          const Offset(-160, 0),
        );
        await tester.pumpAndSettle();

        final col1LeftAfter = tester.getRect(col1Finder).left;
        final col3LeftAfter = tester.getRect(col3Finder).left;
        expect((col1LeftAfter - col1LeftBefore).abs(), lessThan(1.0));
        expect(col3LeftAfter, lessThan(col3LeftBefore - 40.0));

        // 3. Close via close button.
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-close')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox')),
          findsNothing,
        );

        // 4. Re-open and close via backdrop tap.
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox')),
          findsOneWidget,
        );
        await tester.tapAt(const Offset(180, 12));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox')),
          findsNothing,
        );

        // 5. Re-open and close via Android Back (Navigator.maybePop).
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
        );
        await tester.pumpAndSettle();
        final navState = tester.state<NavigatorState>(find.byType(Navigator));
        await navState.maybePop();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox')),
          findsNothing,
        );
      },
    );

    testWidgets(
      '360x792 zero-overflow & zero-idle-ticker check across Light & Dark themes in AssistantMarkdownBody',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const combinedMarkdown = '''
Comparison report:

$_kCompact3ColTable

$_kWide5ColTable
''';

        for (final brightness in const <Brightness>[
          Brightness.dark,
          Brightness.light,
        ]) {
          final isDark = brightness == Brightness.dark;
          await tester.pumpWidget(
            _wrapViewportApp(
              AssistantMarkdownBody(
                entryId: 'entry-td011-$brightness',
                data: combinedMarkdown,
                isStreaming: false,
                isRoomMode: isDark,
                roomStyle: isDark
                    ? RoomStyle.editorialNight
                    : RoomStyle.editorialLight,
              ),
              size: kNarrowPhoneViewport,
              brightness: brightness,
            ),
          );
          // pumpAndSettle verifies zero infinite/idle tickers and zero overflows.
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(Table), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('responsive-table-pivot-cards')),
            findsOneWidget,
          );

          // Open and verify lightbox renders cleanly with zero overflow in both themes.
          await tester.tap(
            find.byKey(
              const ValueKey<String>('responsive-table-expand-trigger'),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey<String>('responsive-table-lightbox')),
            findsOneWidget,
          );

          await tester.tap(
            find.byKey(
              const ValueKey<String>('responsive-table-lightbox-close'),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
