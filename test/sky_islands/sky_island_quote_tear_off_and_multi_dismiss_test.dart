import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tear_off_chip.dart';
import 'package:polyglot_mobile/ui/widgets/composer_attachments.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/wire_fixtures.dart';

Widget _wrapHarness({
  required Widget child,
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
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: inner!,
      ),
      home: Scaffold(body: child),
    ),
  );
}

PdaPendingAttachment _sampleAttachment(int index) => PdaPendingAttachment(
  id: 'att-$index',
  kind: 'file',
  displayName: 'artifact-$index.log',
  mimeType: 'text/plain',
  byteSize: 2048,
  localPath: '',
  uploadStatus: PdaAttachmentUploadStatus.ready,
);

const String _kThreeSegmentSnippet = '''
[Assistant · 10:01]
First quoted passage describing the architecture contract.

[User · 10:02]
Second quoted passage in the middle with extra context.

[Assistant · 10:03]
Third quoted passage summarizing the rollout checklist.
''';

void main() {
  group('Quoted snippet segment serialization & removal', () {
    test(
      'removeQuotedSnippetSegment removes middle, collapses to single, then null, and guards out-of-range indices',
      () {
        final initial = parseQuotedSnippetSegments(_kThreeSegmentSnippet);
        expect(initial, hasLength(3));

        // Out-of-range indices are no-ops.
        expect(
          removeQuotedSnippetSegment(_kThreeSegmentSnippet, -1),
          _kThreeSegmentSnippet,
        );
        expect(
          removeQuotedSnippetSegment(_kThreeSegmentSnippet, 3),
          _kThreeSegmentSnippet,
        );
        expect(removeQuotedSnippetSegment(null, 0), isNull);

        // Remove middle segment -> 2 segments remain intact.
        final afterMiddle = removeQuotedSnippetSegment(
          _kThreeSegmentSnippet,
          1,
        );
        expect(afterMiddle, isNotNull);
        final twoSegments = parseQuotedSnippetSegments(afterMiddle!);
        expect(twoSegments, hasLength(2));
        expect(twoSegments[0].source, 'Assistant · 10:01');
        expect(
          twoSegments[0].body,
          'First quoted passage describing the architecture contract.',
        );
        expect(twoSegments[1].source, 'Assistant · 10:03');
        expect(
          twoSegments[1].body,
          'Third quoted passage summarizing the rollout checklist.',
        );

        // Remove first remaining segment -> 1 segment remains intact.
        final afterFirst = removeQuotedSnippetSegment(afterMiddle, 0);
        expect(afterFirst, isNotNull);
        final oneSegment = parseQuotedSnippetSegments(afterFirst!);
        expect(oneSegment, hasLength(1));
        expect(oneSegment.single.source, 'Assistant · 10:03');

        // Remove last segment -> collapses to null.
        expect(removeQuotedSnippetSegment(afterFirst, 0), isNull);
      },
    );

    test('serializeQuotedSnippetSegments handles headerless + headed quotes', () {
      const segments = <QuotedPromptSegment>[
        QuotedPromptSegment(
          source: '',
          title: 'Legacy note',
          body: 'Legacy note paragraph',
        ),
        QuotedPromptSegment(
          source: 'Assistant · 11:00',
          title: 'Headed note',
          body: 'Line one\nLine two',
        ),
      ];
      final serialized = serializeQuotedSnippetSegments(segments);
      expect(serialized, isNotNull);
      final reparsed = parseQuotedSnippetSegments(serialized!);
      expect(reparsed, hasLength(2));
      expect(reparsed[0].source, isEmpty);
      expect(reparsed[0].body, 'Legacy note paragraph');
      expect(reparsed[1].source, 'Assistant · 11:00');
      expect(reparsed[1].body, 'Line one\nLine two');
      expect(serializeQuotedSnippetSegments(const <QuotedPromptSegment>[]), isNull);
    });
  });

  group('360x792dp Single-Quote Sideways Tear-Off Clipping Fix', () {
    testWidgets(
      'Single wide quote pill tilts above y = 0 without top-clipping and dismisses cleanly with zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          playback.dispose();
        });

        String? quotedSnippet =
            '[Assistant · 09:42]\nLong wide single quote pill that spans the full 332dp composer tray width when dragging sideways.';

        await tester.pumpWidget(
          _wrapHarness(
            child: StatefulBuilder(
              builder: (context, setState) {
                final roomStyle = RoomStyle.fromPack(
                  null,
                  brightness: Theme.of(context).brightness,
                );
                final surface = context.surfaceThemeFor(
                  isRoomMode: false,
                  roomStyle: roomStyle,
                );
                final segments = quotedSnippet != null
                    ? parseQuotedSnippetSegments(quotedSnippet!)
                    : const <QuotedPromptSegment>[];
                return Align(
                  alignment: Alignment.bottomCenter,
                  child: SkyIslandSoloComposer(
                    surface: surface,
                    roomStyle: roomStyle,
                    isRoomMode: false,
                    textController: textController,
                    focusNode: focusNode,
                    isFocused: false,
                    isRunning: false,
                    isSending: false,
                    isPickingAttachment: false,
                    hasPendingAttachments: false,
                    inSideBranch: false,
                    inShellMode: false,
                    shellMode: PdaComposerShellMode.none,
                    hintText: 'Ask anything…',
                    voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                    isVoiceStarting: false,
                    voicePlaybackListenable: playback,
                    hasContextStrips: segments.isNotEmpty,
                    quotedContextSlot: segments.isEmpty
                        ? null
                        : KeyedSubtree(
                            key: const ValueKey<String>(
                              'composer-quoted-context-pill',
                            ),
                            child: QuotedContextPill(
                              segments: segments,
                              isRoomMode: false,
                              roomStyle: roomStyle,
                              allowVerticalScrollCoexistence: true,
                              onDismiss: () => setState(() {
                                quotedSnippet = null;
                              }),
                              onDismissSegment: (index) => setState(() {
                                quotedSnippet = removeQuotedSnippetSegment(
                                  quotedSnippet,
                                  index,
                                );
                              }),
                            ),
                          ),
                    onPickAttachmentSource: (_) {},
                    onSend: ({dispatchModeOverride}) {},
                    onStop: () {},
                    onVoiceHoldStart: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                    onVoiceCancel: () {},
                    onVoiceSend: () {},
                    onVoiceStageClip: () {},
                    onVoiceLockHandsFree: () {},
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final trayClipFinder = find.descendant(
          of: find.byKey(const ValueKey<String>('solo-composer-staged-tray')),
          matching: find.byType(SkyIslandVerticalTearOffClip),
        );
        expect(trayClipFinder, findsOneWidget);

        final trayClipWidgets = tester
            .widgetList<ClipRect>(
              find.descendant(
                of: trayClipFinder,
                matching: find.byType(ClipRect),
              ),
            )
            .toList();
        final clipRectWidget = trayClipWidgets.first;
        // Verify no inner descendant ClipRect hard-clips the quote pill above
        // y = 0 (e.g. from StretchingOverscrollIndicator or ScrollView).
        for (final innerClip in trayClipWidgets.skip(1)) {
          expect(
            innerClip.clipBehavior,
            Clip.none,
            reason:
                'Unexpected inner ClipRect inside pre-composer tray with '
                'clipBehavior=${innerClip.clipBehavior} clipper=${innerClip.clipper}',
          );
        }
        final traySize = tester.getSize(trayClipFinder);
        final clipBounds = clipRectWidget.clipper!.getClip(traySize);
        expect(
          clipBounds.top,
          lessThanOrEqualTo(-SkyIslandVerticalTearOffClip.defaultTopHeadroom),
        );
        expect(
          clipBounds.bottom,
          greaterThanOrEqualTo(
            traySize.height +
                SkyIslandVerticalTearOffClip.defaultBottomHeadroom,
          ),
        );
        expect(clipBounds.left, lessThan(0.0));
        expect(clipBounds.right, greaterThan(traySize.width));

        // Drag sideways + slightly upward so the wide (~332dp) pill rotates
        // and lifts above y = 0 in tray coordinates.
        final tearOffFinder = find.byKey(
          const ValueKey<String>('quoted-context-pill-tear-off'),
        );
        final pillSize = tester.getSize(tearOffFinder);
        expect(pillSize.width, greaterThan(280.0));

        final drag = await tester.startGesture(tester.getCenter(tearOffFinder));
        await drag.moveBy(const Offset(84.0, -24.0));
        await tester.pump(const Duration(milliseconds: 16));

        final chipState = tester.state<SkyIslandTearOffChipState>(
          tearOffFinder,
        );
        expect(chipState.isDraggingForTesting, isTrue);
        expect(chipState.isArmedForTesting, isTrue);
        expect(
          find.byKey(const ValueKey<String>('tear-off-release-cue')),
          findsOneWidget,
        );

        // Verify the rotated + translated pill corners cross y < 0 yet stay
        // strictly inside the clipper headroom (zero top/bottom slicing).
        final pillRenderBox = tester.renderObject<RenderBox>(
          find.byKey(const ValueKey<String>('user-quote-pill-single')),
        );
        final clipRenderBox = tester.renderObject<RenderBox>(trayClipFinder);
        final corners = <Offset>[
          Offset.zero,
          Offset(pillRenderBox.size.width, 0.0),
          Offset(0.0, pillRenderBox.size.height),
          Offset(pillRenderBox.size.width, pillRenderBox.size.height),
        ].map(
          (corner) => clipRenderBox.globalToLocal(
            pillRenderBox.localToGlobal(corner),
          ),
        );
        final minY = corners.map((p) => p.dy).reduce(math.min);
        final maxY = corners.map((p) => p.dy).reduce(math.max);
        expect(minY, lessThan(0.0));
        expect(minY, greaterThan(clipBounds.top));
        expect(maxY, lessThan(clipBounds.bottom));

        // Release -> shatter dismisses cleanly and settles with zero tickers.
        await drag.up();
        await tester.pumpAndSettle();

        expect(quotedSnippet, isNull);
        expect(find.byType(QuotedContextPill), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('tear-off-release-cue')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Overflowing pre-composer tray keeps top headroom at scroll top and tightens edges when scrolled',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          playback.dispose();
        });

        await tester.pumpWidget(
          _wrapHarness(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Builder(
                builder: (context) {
                  final roomStyle = RoomStyle.fromPack(
                    null,
                    brightness: Theme.of(context).brightness,
                  );
                  final surface = context.surfaceThemeFor(
                    isRoomMode: false,
                    roomStyle: roomStyle,
                  );
                  return SkyIslandSoloComposer(
                    surface: surface,
                    roomStyle: roomStyle,
                    isRoomMode: false,
                    textController: textController,
                    focusNode: focusNode,
                    isFocused: false,
                    isRunning: false,
                    isSending: false,
                    isPickingAttachment: false,
                    hasPendingAttachments: true,
                    inSideBranch: false,
                    inShellMode: false,
                    shellMode: PdaComposerShellMode.none,
                    hintText: 'Ask anything…',
                    voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                    isVoiceStarting: false,
                    voicePlaybackListenable: playback,
                    hasContextStrips: true,
                    quotedContextSlot: QuotedContextPill(
                      segments: const <QuotedPromptSegment>[
                        QuotedPromptSegment(
                          source: 'Assistant · 10:00',
                          title: 'Top quote in overflowing tray',
                          body: 'Top quote body.',
                        ),
                      ],
                      isRoomMode: false,
                      roomStyle: roomStyle,
                      allowVerticalScrollCoexistence: true,
                      onDismiss: () {},
                    ),
                    attachmentStripSlot: ComposerAttachmentStrip(
                      attachments: List<PdaPendingAttachment>.generate(
                        10,
                        _sampleAttachment,
                      ),
                      scrollable: false,
                      onRemove: (_) {},
                    ),
                    onPickAttachmentSource: (_) {},
                    onSend: ({dispatchModeOverride}) {},
                    onStop: () {},
                    onVoiceHoldStart: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                    onVoiceCancel: () {},
                    onVoiceSend: () {},
                    onVoiceStageClip: () {},
                    onVoiceLockHandsFree: () {},
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final trayClipFinder = find.descendant(
          of: find.byKey(const ValueKey<String>('solo-composer-staged-tray')),
          matching: find.byType(SkyIslandVerticalTearOffClip),
        );
        final traySize = tester.getSize(trayClipFinder);

        // At scroll top with overflow below: top stays generous for the top
        // quote pill while bottom clips cleanly at viewport height.
        final topClip = tester
            .widgetList<ClipRect>(
              find.descendant(
                of: trayClipFinder,
                matching: find.byType(ClipRect),
              ),
            )
            .first
            .clipper!
            .getClip(traySize);
        expect(
          topClip.top,
          lessThanOrEqualTo(-SkyIslandVerticalTearOffClip.defaultTopHeadroom),
        );
        expect(topClip.bottom, closeTo(traySize.height, 0.01));

        // Scroll down -> top edge tightens to 0.0 so scrolled-off chips do not
        // bleed above the tray.
        await tester.drag(
          find.byKey(
            const ValueKey<String>('solo-composer-staged-tray-scroll'),
          ),
          const Offset(0.0, -90.0),
        );
        await tester.pumpAndSettle();

        final scrolledClip = tester
            .widgetList<ClipRect>(
              find.descendant(
                of: trayClipFinder,
                matching: find.byType(ClipRect),
              ),
            )
            .first
            .clipper!
            .getClip(traySize);
        expect(scrolledClip.top, closeTo(0.0, 0.01));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('360x792dp Multi-Quote Individual Per-Segment Tear-Off Removal', () {
    for (final brightness in <Brightness>[Brightness.dark, Brightness.light]) {
      testWidgets(
        '3 quotes: expand, tear off middle -> 2 quotes -> 1-segment pill -> null, plus bundle header tear-off (${brightness.name})',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final textController = TextEditingController();
          final focusNode = FocusNode();
          final playback = ValueNotifier<PdaVoicePlaybackState>(
            PdaVoicePlaybackState.idle,
          );
          addTearDown(() {
            textController.dispose();
            focusNode.dispose();
            playback.dispose();
          });

          String? quotedSnippet = _kThreeSegmentSnippet;
          late StateSetter setHostState;

          await tester.pumpWidget(
            _wrapHarness(
              brightness: brightness,
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  final roomStyle = RoomStyle.fromPack(
                    null,
                    brightness: Theme.of(context).brightness,
                  );
                  final surface = context.surfaceThemeFor(
                    isRoomMode: false,
                    roomStyle: roomStyle,
                  );
                  final segments = quotedSnippet != null
                      ? parseQuotedSnippetSegments(quotedSnippet!)
                      : const <QuotedPromptSegment>[];
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: SkyIslandSoloComposer(
                      surface: surface,
                      roomStyle: roomStyle,
                      isRoomMode: false,
                      textController: textController,
                      focusNode: focusNode,
                      isFocused: false,
                      isRunning: false,
                      isSending: false,
                      isPickingAttachment: false,
                      hasPendingAttachments: false,
                      inSideBranch: false,
                      inShellMode: false,
                      shellMode: PdaComposerShellMode.none,
                      hintText: 'Ask anything…',
                      voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                      isVoiceStarting: false,
                      voicePlaybackListenable: playback,
                      hasContextStrips: segments.isNotEmpty,
                      quotedContextSlot: segments.isEmpty
                          ? null
                          : KeyedSubtree(
                              key: const ValueKey<String>(
                                'composer-quoted-context-pill',
                              ),
                              child: QuotedContextPill(
                                segments: segments,
                                isRoomMode: false,
                                roomStyle: roomStyle,
                                allowVerticalScrollCoexistence: true,
                                onDismiss: () => setState(() {
                                  quotedSnippet = null;
                                }),
                                onDismissSegment: (index) => setState(() {
                                  quotedSnippet = removeQuotedSnippetSegment(
                                    quotedSnippet,
                                    index,
                                  );
                                }),
                              ),
                            ),
                      onPickAttachmentSource: (_) {},
                      onSend: ({dispatchModeOverride}) {},
                      onStop: () {},
                      onVoiceHoldStart: (_) {},
                      onVoicePointerMove: (_) {},
                      onVoicePointerUp: (_) {},
                      onVoicePointerCancel: (_) {},
                      onVoiceCancel: () {},
                      onVoiceSend: () {},
                      onVoiceStageClip: () {},
                      onVoiceLockHandsFree: () {},
                    ),
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Starts collapsed as `引用 3 段上下文 ▾` with zero close icons.
          expect(find.text('引用 3 段上下文 ▾'), findsOneWidget);
          expect(find.byIcon(Icons.close), findsNothing);
          expect(find.byIcon(Icons.close_rounded), findsNothing);

          // Tap badge to expand the 3-card stack.
          await tester.tap(
            find.byKey(const ValueKey<String>('user-quote-pill-multi')),
          );
          await tester.pumpAndSettle();

          expect(find.text('引用 3 段上下文 ▴'), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('user-quote-pill-expanded-list')),
            findsOneWidget,
          );
          expect(
            find.text(
              'First quoted passage describing the architecture contract.',
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              'Second quoted passage in the middle with extra context.',
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              'Third quoted passage summarizing the rollout checklist.',
            ),
            findsOneWidget,
          );

          // Tear off middle segment (#2, index 1) sideways -> collapses to 2
          // quotes with remaining segments #1 & #3 intact and visible.
          final middleCard = find.byKey(
            const ValueKey<String>('user-quote-pill-segment-card-1'),
          );
          final middleDrag = await tester.startGesture(
            tester.getCenter(middleCard),
          );
          await middleDrag.moveBy(const Offset(72.0, 0.0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            find.byKey(const ValueKey<String>('tear-off-release-cue')),
            findsOneWidget,
          );
          await middleDrag.up();
          await tester.pumpAndSettle();

          expect(find.text('引用 2 段上下文 ▴'), findsOneWidget);
          expect(
            find.text(
              'Second quoted passage in the middle with extra context.',
            ),
            findsNothing,
          );
          expect(
            find.text(
              'First quoted passage describing the architecture contract.',
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              'Third quoted passage summarizing the rollout checklist.',
            ),
            findsOneWidget,
          );

          // Both surviving segment tear-off chips must remain at opacity 1.0
          // (no stale shattered state recycled onto surviving cards).
          for (final cardIndex in <int>[0, 1]) {
            final chipFinder = find.ancestor(
              of: find.byKey(
                ValueKey<String>('user-quote-pill-segment-card-$cardIndex'),
              ),
              matching: find.byType(SkyIslandTearOffChip),
            );
            final chipState = tester.state<SkyIslandTearOffChipState>(
              chipFinder,
            );
            expect(chipState.opacityForTesting, 1.0);
            expect(chipState.isTickerActiveForTesting, isFalse);
          }

          // Tear off the second remaining segment (original #3) -> collapses
          // cleanly into the compact 1-segment pill showing original #1.
          final secondRemainingCard = find.byKey(
            const ValueKey<String>('user-quote-pill-segment-card-1'),
          );
          await tester.drag(secondRemainingCard, const Offset(-72.0, 0.0));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('user-quote-pill-single')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('user-quote-pill-multi')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('user-quote-pill-expanded-body')),
            findsNothing,
          );
          expect(parseQuotedSnippetSegments(quotedSnippet!), hasLength(1));
          expect(
            parseQuotedSnippetSegments(quotedSnippet!).single.source,
            'Assistant · 10:01',
          );

          // Tear off the last remaining 1-segment pill -> collapses to null.
          await tester.drag(
            find.byKey(const ValueKey<String>('quoted-context-pill-tear-off')),
            const Offset(72.0, 0.0),
          );
          await tester.pumpAndSettle();

          expect(quotedSnippet, isNull);
          expect(find.byType(QuotedContextPill), findsNothing);

          // Re-stage 3 quotes, expand list, and tear off the top
          // `引用 3 段上下文` bundle header -> dismisses all 3 quotes at once.
          setHostState(() {
            quotedSnippet = _kThreeSegmentSnippet;
          });
          await tester.pumpAndSettle();
          expect(find.text('引用 3 段上下文 ▾'), findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey<String>('user-quote-pill-multi')),
          );
          await tester.pumpAndSettle();
          expect(find.text('引用 3 段上下文 ▴'), findsOneWidget);

          final headerTearOff = find.byKey(
            const ValueKey<String>('quoted-context-pill-tear-off'),
          );
          final bundleDrag = await tester.startGesture(
            tester.getCenter(headerTearOff),
          );
          await bundleDrag.moveBy(const Offset(72.0, 0.0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            find.byKey(const ValueKey<String>('tear-off-release-cue')),
            findsOneWidget,
          );
          await bundleDrag.up();
          await tester.pumpAndSettle();

          expect(quotedSnippet, isNull);
          expect(find.byType(QuotedContextPill), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('tear-off-release-cue')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'Duplicate-content multi-quotes keep surviving chip opacity 1.0 when first duplicate is torn off',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var segments = <QuotedPromptSegment>[
          const QuotedPromptSegment(
            source: 'Assistant · 12:00',
            title: 'Identical passage',
            body: 'Identical passage',
          ),
          const QuotedPromptSegment(
            source: 'Assistant · 12:00',
            title: 'Identical passage',
            body: 'Identical passage',
          ),
          const QuotedPromptSegment(
            source: 'Assistant · 12:01',
            title: 'Distinct passage',
            body: 'Distinct passage',
          ),
        ];

        await tester.pumpWidget(
          _wrapHarness(
            child: StatefulBuilder(
              builder: (context, setState) {
                final roomStyle = RoomStyle.fromPack(
                  null,
                  brightness: Theme.of(context).brightness,
                );
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: QuotedContextPill(
                      segments: segments,
                      isRoomMode: false,
                      roomStyle: roomStyle,
                      allowVerticalScrollCoexistence: true,
                      onDismiss: () => setState(() => segments = const []),
                      onDismissSegment: (index) => setState(() {
                        segments = <QuotedPromptSegment>[
                          for (var i = 0; i < segments.length; i++)
                            if (i != index) segments[i],
                        ];
                      }),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('user-quote-pill-multi')),
        );
        await tester.pumpAndSettle();

        // Tear off index 0 (first duplicate).
        await tester.drag(
          find.byKey(const ValueKey<String>('user-quote-pill-segment-card-0')),
          const Offset(72.0, 0.0),
        );
        await tester.pumpAndSettle();

        expect(segments, hasLength(2));
        expect(find.text('引用 2 段上下文 ▴'), findsOneWidget);
        for (final idx in <int>[0, 1]) {
          final chipFinder = find.ancestor(
            of: find.byKey(
              ValueKey<String>('user-quote-pill-segment-card-$idx'),
            ),
            matching: find.byType(SkyIslandTearOffChip),
          );
          final state = tester.state<SkyIslandTearOffChipState>(chipFinder);
          expect(state.opacityForTesting, 1.0);
          expect(state.isTickerActiveForTesting, isFalse);
        }
        expect(tester.takeException(), isNull);
      },
    );
  });
}
