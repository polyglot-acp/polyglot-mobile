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

String _buildTallWideTable(int rowCount) {
  final buf = StringBuffer()
    ..writeln('| Service | Status | Latency | Owner | Docs |')
    ..writeln('| :--- | :---: | ---: | :--- | :--- |');
  for (var i = 0; i < rowCount; i++) {
    final name = i == 0 ? 'Svc0' : 'Service-$i';
    buf.writeln(
      '| $name | `OK` | ${10 + i}ms | Owner-$i | [Link-$i](https://example.com/s/$i) |',
    );
  }
  return buf.toString();
}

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
      'splitMarkdownWithWideTables leaves 2-3 col & fenced tables untouched, unescapes GFM code-span pipes, and preserves prose ref-links',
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
See [Architecture][arch] before inspecting:

| Service | Expr | Escaped | Ref |
| :--- | :---: | ---: | :--- |
| Auth | `cmd \\| grep` | x \\| y | [Guide][g] |

Follow up in [Architecture][arch].

[arch]: https://example.com/arch
[g]: https://example.com/guide
''';
        final segments = splitMarkdownWithWideTables(mixed);
        expect(segments, hasLength(3));
        expect(segments[0], isA<MarkdownProseSegment>());
        expect(segments[1], isA<MarkdownWideTableSegment>());
        expect(segments[2], isA<MarkdownProseSegment>());

        // R1: Prose segments retain needed link reference definitions.
        expect(
          (segments[0] as MarkdownProseSegment).markdown,
          contains('[arch]: https://example.com/arch'),
        );
        expect(
          (segments[2] as MarkdownProseSegment).markdown,
          contains('[arch]: https://example.com/arch'),
        );

        final table = (segments[1] as MarkdownWideTableSegment).table;
        expect(table.columnCount, 4);
        expect(table.alignments, const <TextAlign>[
          TextAlign.left,
          TextAlign.center,
          TextAlign.right,
          TextAlign.left,
        ]);
        expect(table.rows, hasLength(1));
        // R3: GFM §4.10 Example 200 unescapes `\|` inside inline code spans.
        expect(table.rows.first, const <String>[
          'Auth',
          '`cmd | grep`',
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
      '4+-col table auto-pivots into key-value cards on 360dp preserving inline markdown/code/links, unescaped code pipes, and omitting em-dash cells',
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

        // R3: Code span pipe unescaped cleanly (`cmd | grep`, no backslash).
        expect(find.textContaining('cmd | grep', findRichText: true), findsOneWidget);
        expect(find.textContaining(r'cmd \| grep', findRichText: true), findsNothing);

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
      'Expand Table opens Altitude-2 lightbox with frozen Col 1, sticky header on vertical scroll, blocks click-through behind Col 1, keeps top bar non-dismissing, and closes via button/backdrop/Back',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final tappedLinks = <String>[];
        final tallTable = _buildTallWideTable(18);

        await tester.pumpWidget(
          _wrapViewportApp(
            RichInlineMarkdown(
              data: tallTable,
              isRoomMode: true,
              roomStyle: RoomStyle.editorialNight,
              onTapLink: (url, _) => tappedLinks.add(url),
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
        final lightboxFinder = find.byKey(
          const ValueKey<String>('responsive-table-lightbox'),
        );
        expect(lightboxFinder, findsOneWidget);
        expect(tester.takeException(), isNull);

        // S2: Tapping blank whitespace on lightbox top bar must NOT dismiss.
        final topBarRect = tester.getRect(
          find.byKey(
            const ValueKey<String>('responsive-table-lightbox-topbar'),
          ),
        );
        await tester.tapAt(
          Offset(topBarRect.center.dx, topBarRect.center.dy),
        );
        await tester.pumpAndSettle();
        expect(lightboxFinder, findsOneWidget);

        // 2. Horizontal scroll: prove Col 1 stays frozen while Col 3 scrolls.
        final col1Finder = find.descendant(
          of: find.byKey(const ValueKey<String>('responsive-table-lightbox-row-0')),
          matching: find.text('Svc0'),
        );
        final col3Finder = find.descendant(
          of: find.byKey(const ValueKey<String>('responsive-table-lightbox-row-0')),
          matching: find.text('10ms'),
        );
        expect(col1Finder, findsOneWidget);
        expect(col3Finder, findsOneWidget);

        final col1LeftBefore = tester.getRect(col1Finder).left;
        final col3LeftBefore = tester.getRect(col3Finder).left;

        await tester.drag(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-hscroll')),
          const Offset(-280, 0),
        );
        await tester.pumpAndSettle();

        final col1LeftAfter = tester.getRect(col1Finder).left;
        final col3LeftAfter = tester.getRect(col3Finder).left;
        expect((col1LeftAfter - col1LeftBefore).abs(), lessThan(1.0));
        expect(col3LeftAfter, lessThan(col3LeftBefore - 40.0));

        // R2: Scroll further so Col 5 link slides behind opaque frozen Col 1;
        // tapping unoccupied whitespace in frozen Col 1 must NOT click Link-0.
        await tester.drag(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-hscroll')),
          const Offset(-300, 0),
        );
        await tester.pumpAndSettle();
        final row0Rect = tester.getRect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-row-0')),
        );
        final col1Rect = tester.getRect(col1Finder);
        // Tap right of the short 'Svc0' label, still inside frozen Col 1 cell.
        await tester.tapAt(
          Offset(col1Rect.right + 16, row0Rect.center.dy),
        );
        await tester.pumpAndSettle();
        expect(tappedLinks, isEmpty);

        // S5: Vertical scroll: prove header row stays pinned while body scrolls.
        final headerRowFinder = find.byKey(
          const ValueKey<String>('responsive-table-lightbox-header-row'),
        );
        final headerTopBefore = tester.getRect(headerRowFinder).top;
        final row0TopBefore = tester.getRect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-row-0')),
        ).top;
        await tester.drag(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-vscroll')),
          const Offset(0, -180),
        );
        await tester.pumpAndSettle();
        final headerTopAfter = tester.getRect(headerRowFinder).top;
        final row0TopAfter = tester.getRect(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-row-0')),
        ).top;
        expect((headerTopAfter - headerTopBefore).abs(), lessThan(1.0));
        expect(row0TopAfter, lessThan(row0TopBefore - 40.0));

        // 3. Close via close button.
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-lightbox-close')),
        );
        await tester.pumpAndSettle();
        expect(lightboxFinder, findsNothing);

        // 4. Re-open and close via backdrop tap.
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
        );
        await tester.pumpAndSettle();
        expect(lightboxFinder, findsOneWidget);
        await tester.tapAt(const Offset(180, 12));
        await tester.pumpAndSettle();
        expect(lightboxFinder, findsNothing);

        // 5. Re-open and close via Android Back (Navigator.maybePop).
        await tester.tap(
          find.byKey(const ValueKey<String>('responsive-table-expand-trigger')),
        );
        await tester.pumpAndSettle();
        final navState = tester.state<NavigatorState>(find.byType(Navigator));
        await navState.maybePop();
        await tester.pumpAndSettle();
        expect(lightboxFinder, findsNothing);
      },
    );

    testWidgets(
      '360x792 safe-area geometry bounds, zero-overflow & zero-idle-ticker check across Light & Dark themes in AssistantMarkdownBody',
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

          final pivotFinder = find.byKey(
            const ValueKey<String>('responsive-table-pivot-cards'),
          );
          expect(pivotFinder, findsOneWidget);
          final pivotRect = tester.getRect(pivotFinder);
          expect(pivotRect.left, greaterThanOrEqualTo(0.0));
          expect(pivotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));

          // Open lightbox and verify safe-area containment inside 360x792
          // (top padding 44dp, bottom padding 24dp -> [44, 768]).
          await tester.tap(
            find.byKey(
              const ValueKey<String>('responsive-table-expand-trigger'),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final cardRect = tester.getRect(
            find.byKey(
              const ValueKey<String>('responsive-table-lightbox-card'),
            ),
          );
          expect(cardRect.left, greaterThanOrEqualTo(0.0));
          expect(cardRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
          expect(cardRect.top, greaterThanOrEqualTo(44.0));
          expect(cardRect.bottom, lessThanOrEqualTo(kNarrowPhoneViewport.height - 24.0));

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
