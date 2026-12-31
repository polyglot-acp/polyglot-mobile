import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat/chat_knowledge_layers.dart';
import 'package:polyglot_mobile/ui/chat/chat_timeline_controller.dart';
import 'package:polyglot_mobile/ui/chat/chat_timeline_models.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/chat_timeline_stability.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_semantic_scrubber.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/wire_fixtures.dart';

Widget _wrapNarrowApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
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
          size: kNarrowPhoneViewport,
          padding: padding,
          viewPadding: padding,
        ),
        child: child!,
      ),
      home: home,
    ),
  );
}

Future<({PdaController controller, MobileKnowledgeService knowledge})>
_makeRig({
  required FakeVoiceAudioBridge bridge,
  required int Function() clockMs,
}) async {
  final store = MobileKnowledgeStore(clock: clockMs);
  final knowledge = MobileKnowledgeService(store: store, clock: clockMs);
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        uiMode: PdaSettings.uiModeStudio,
        spatialWorkspaceEnabled: true,
      ),
    ),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    knowledgeService: knowledge,
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return (controller: controller, knowledge: knowledge);
}

HubRemoteTranscriptEntry _entry({
  required String id,
  required String type,
  String text = '',
  bool isStreaming = false,
  DateTime? timestamp,
}) => HubRemoteTranscriptEntry(
  id: id,
  type: type,
  text: text,
  isStreaming: isStreaming,
  timestamp: timestamp ?? DateTime.utc(2026, 12, 31, 10, 0),
);

void main() {
  group('Track A · Scrubber non-hijacking, coordinates, accuracy & O(1) perf', () {
    test('SemanticScrubberTrackGeometry round-trips fraction <-> dy with 8dp inset', () {
      const geometry = SemanticScrubberTrackGeometry(railHeight: 516.0);
      expect(geometry.verticalPaddingDp, 8.0);
      expect(geometry.usableHeight, 500.0);
      expect(geometry.fractionToDy(0.0), 8.0);
      expect(geometry.fractionToDy(0.5), 258.0);
      expect(geometry.fractionToDy(1.0), 508.0);
      expect(geometry.dyToFraction(8.0), closeTo(0.0, 1e-9));
      expect(geometry.dyToFraction(258.0), closeTo(0.5, 1e-9));
      expect(geometry.dyToFraction(508.0), closeTo(1.0, 1e-9));
      expect(geometry.dyToFraction(0.0), 0.0);
      expect(geometry.dyToFraction(516.0), 1.0);
    });

    testWidgets(
      'hidden/faded-out scrubber does NOT intercept right-edge swipes (ListView scrolls naturally)',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final scrubCalls = <double>[];
        final commitCalls = <double>[];
        final selected = <SemanticScrubberLandmark>[];

        final landmarks = <SemanticScrubberLandmark>[
          const SemanticScrubberLandmark(
            fraction: 0.15,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Early Note',
            cardId: 'c1',
            entryId: 'e1',
          ),
          for (var i = 0; i < 20; i++)
            SemanticScrubberLandmark(
              fraction: i / 19.0,
              kind: SemanticScrubberLandmarkKind.userTurn,
              label: 'Turn $i',
              entryId: 'u_$i',
            ),
        ];

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Stack(
                children: [
                  ListView.builder(
                    controller: scrollController,
                    reverse: true,
                    itemCount: 80,
                    itemBuilder: (_, idx) => SizedBox(
                      height: 64,
                      child: Text('Row $idx'),
                    ),
                  ),
                  Positioned(
                    right: 2,
                    top: 60,
                    bottom: 60,
                    child: KnowledgeSemanticScrubber(
                      scrollController: scrollController,
                      landmarks: landmarks,
                      surface: PolyglotSurfaceTheme.room(
                        RoomStyle.editorialNight,
                      ),
                      isDark: true,
                      scrubOnlyOnRelease: true,
                      onScrubToFraction: scrubCalls.add,
                      onCommitScrub: commitCalls.add,
                      onSelectLandmark: selected.add,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrubberState = tester.state<KnowledgeSemanticScrubberState>(
          find.byType(KnowledgeSemanticScrubber),
        );
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.isInteractiveForTesting, isFalse);

        // Painted rail sits inside a dedicated RepaintBoundary.
        expect(
          find.byKey(
            const ValueKey<String>(
              'knowledge-semantic-scrubber-repaint-boundary',
            ),
          ),
          findsOneWidget,
        );

        // Swipe vertically directly on the right edge (x = 345, inside the 26dp
        // right-edge rail region) while the scrubber is hidden.
        const rightEdgeStart = Offset(345, 300);
        await tester.dragFrom(rightEdgeStart, const Offset(0, 220));
        await tester.pump(const Duration(milliseconds: 80));

        // Underlying ListView scrolled naturally (positive pixels on reverse list),
        // and the hidden scrubber did NOT hijack or emit any scrub/commit calls!
        expect(scrollController.offset, greaterThan(50.0));
        expect(scrubCalls, isEmpty);
        expect(commitCalls, isEmpty);
        expect(selected, isEmpty);
        expect(
          find.byKey(
            const ValueKey<String>('knowledge-semantic-scrubber-callout'),
          ),
          findsNothing,
        );

        // Let the revealed scrubber fade back out completely.
        await tester.pump(const Duration(milliseconds: 1400));
        await tester.pumpAndSettle();
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.isInteractiveForTesting, isFalse);

        // A second right-edge swipe after fading out must STILL pass through
        // cleanly to the ListView!
        final offsetBeforeSecondDrag = scrollController.offset;
        await tester.dragFrom(rightEdgeStart, const Offset(0, 180));
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          scrollController.offset,
          greaterThan(offsetBeforeSecondDrag + 40.0),
        );
        expect(scrubCalls, isEmpty);
        expect(commitCalls, isEmpty);
        expect(selected, isEmpty);

        await tester.pump(const Duration(milliseconds: 1400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'coordinate alignment: tapping visible ticks honors 8dp inset; tapping empty track or un-aggregated landmarks does NOT jump',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final selected = <SemanticScrubberLandmark>[];
        final committed = <double>[];

        final landmarks = const <SemanticScrubberLandmark>[
          SemanticScrubberLandmark(
            fraction: 0.0,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Top Edge Note',
            cardId: 'card-top',
            entryId: 'e-top',
          ),
          // Suppressed toolOrBranch at 0.25 must never be tappable.
          SemanticScrubberLandmark(
            fraction: 0.25,
            kind: SemanticScrubberLandmarkKind.toolOrBranch,
            label: 'Suppressed Tool',
            entryId: 't-mid',
          ),
          // Gold note at 0.50 + a second colliding gold note at 0.505 dropped
          // by aggregation.
          SemanticScrubberLandmark(
            fraction: 0.50,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Middle Gold Note',
            cardId: 'card-mid',
            entryId: 'e-mid',
          ),
          SemanticScrubberLandmark(
            fraction: 0.505,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Colliding Dropped Note',
            cardId: 'card-dropped',
            entryId: 'e-dropped',
          ),
          SemanticScrubberLandmark(
            fraction: 1.0,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Bottom Edge Note',
            cardId: 'card-bottom',
            entryId: 'e-bottom',
          ),
        ];

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Stack(
                children: [
                  ListView.builder(
                    controller: scrollController,
                    reverse: true,
                    itemCount: 80,
                    itemBuilder: (_, idx) => SizedBox(
                      height: 60,
                      child: Text('Item $idx'),
                    ),
                  ),
                  Positioned(
                    right: 2,
                    top: 60,
                    bottom: 60,
                    child: KnowledgeSemanticScrubber(
                      scrollController: scrollController,
                      landmarks: landmarks,
                      surface: PolyglotSurfaceTheme.room(
                        RoomStyle.editorialNight,
                      ),
                      isDark: true,
                      scrubOnlyOnRelease: true,
                      onScrubToFraction: committed.add,
                      onSelectLandmark: selected.add,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Reveal scrubber by scrolling slightly.
        scrollController.jumpTo(40.0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        final rect = tester.getRect(hitZone);
        final geometry = SemanticScrubberTrackGeometry(railHeight: rect.height);

        // 1. Tap empty track / suppressed tool landmark at fraction 0.25 -> NO jump!
        await tester.tapAt(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.25)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        expect(selected, isEmpty);
        expect(committed, isEmpty);

        // 2. Tap empty track at 0.75 -> NO jump!
        await tester.tapAt(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.75)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        expect(selected, isEmpty);
        expect(committed, isEmpty);

        // 3. Tap exact painted top inset (dy = 8.0 -> fraction 0.0) -> selects card-top.
        await tester.tapAt(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.0)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        expect(selected.map((l) => l.cardId), <String?>['card-top']);
        expect(committed.last, 0.0);

        // 4. Tap exact painted bottom inset (dy = height - 8.0 -> fraction 1.0) -> selects card-bottom.
        await tester.tapAt(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(1.0)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        expect(selected.map((l) => l.cardId), <String?>[
          'card-top',
          'card-bottom',
        ]);
        expect(committed.last, 1.0);

        // 5. Tap middle visible tick (0.50) -> selects surviving aggregated card-mid.
        await tester.tapAt(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.50)),
        );
        await tester.pump(const Duration(milliseconds: 32));
        expect(selected.last.cardId, 'card-mid');

        await tester.pump(const Duration(milliseconds: 1400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'unanchored KB cards are NOT plotted at fake 0.5 fraction in ChatScreen scrubber',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 31, 10, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-no-fake-half';
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 4,
            title: 'No Fake Dot Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'First question'),
              wireAssistantEntry(id: 'a1', text: 'First answer'),
              wireUserEntry(id: 'u2', text: 'Second question'),
              wireAssistantEntry(id: 'a2', text: 'Second answer'),
            ],
          ),
        );

        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-unloaded-anchor',
          title: 'Older Unloaded Note',
          summary: 'Points to an older unloaded entry.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'unloaded_entry_999',
            ),
          ],
        );
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-null-entry-anchor',
          title: 'Session-Level Note',
          summary: 'No entryId attached.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ],
        );
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-loaded-anchor',
          title: 'Loaded Anchor Note',
          summary: 'Points to a1.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'a1',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrubber = tester.widget<KnowledgeSemanticScrubber>(
          find.byType(KnowledgeSemanticScrubber),
        );
        final kbLandmarks = scrubber.landmarks
            .where((l) => l.kind == SemanticScrubberLandmarkKind.knowledgeCard)
            .toList(growable: false);
        expect(kbLandmarks, hasLength(1));
        expect(kbLandmarks.single.cardId, 'kcard-loaded-anchor');
        expect(kbLandmarks.single.entryId, 'a1');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'variable-height long chat scrubber jump brings selected target entry into view on 360x792dp',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 31, 11, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-variable-height-jump';
        final entries = <Map<String, Object?>>[];
        // Extreme height skew: early turns 1..30 are short 1-line turns, while
        // recent turns 31..60 are very tall multi-paragraph turns so a naive
        // index-fraction jump against estimated maxScrollExtent misses wildly.
        for (var i = 1; i <= 60; i++) {
          entries.add(
            wireUserEntry(
              id: 'vh_u$i',
              text: i == 5
                  ? 'UNIQUE_TARGET_EARLY_TURN_005'
                  : 'Short turn $i',
            ),
          );
          final body = i <= 30
              ? 'Compact reply $i.'
              : List<String>.generate(
                  10,
                  (p) =>
                      'Long variable-height paragraph $p for recent turn $i '
                      'describing distributed storage checkpoints, compaction '
                      'windows, and layout sizing behavior across mobile viewports.',
                ).join('\n\n');
          entries.add(wireAssistantEntry(id: 'vh_a$i', text: body));
        }

        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: entries.length,
            title: 'Variable Height Jump',
            entries: entries,
          ),
        );

        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-target-vh-u5',
          title: 'Early Target Landmark',
          summary: 'Anchored to vh_u5.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'vh_u5',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially at bottom: early target entry vh_u5 is NOT mounted/visible.
        expect(find.text('UNIQUE_TARGET_EARLY_TURN_005'), findsNothing);

        // Reveal scrubber by scrolling slightly.
        await tester.drag(find.byType(ListView).first, const Offset(0, 140));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        final scrubberState = tester.state<KnowledgeSemanticScrubberState>(
          find.byType(KnowledgeSemanticScrubber),
        );
        expect(scrubberState.isInteractiveForTesting, isTrue);

        final targetTick = scrubberState.renderedTicksForTesting.firstWhere(
          (l) => l.cardId == 'kcard-target-vh-u5',
        );
        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        final zoneRect = tester.getRect(hitZone);
        final geometry = SemanticScrubberTrackGeometry(
          railHeight: zoneRect.height,
        );

        // Tap the gold tick for vh_u5.
        await tester.tapAt(
          Offset(
            zoneRect.center.dx,
            zoneRect.top + geometry.fractionToDy(targetTick.fraction),
          ),
        );
        // Pump bounded post-frame convergence passes.
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 24));
        }

        // Target entry vh_u5 MUST actually be mounted and visible in viewport!
        final targetFinder = find.text('UNIQUE_TARGET_EARLY_TURN_005');
        expect(targetFinder, findsOneWidget);
        final targetRect = tester.getRect(targetFinder);
        expect(targetRect.bottom, greaterThan(0.0));
        expect(targetRect.top, lessThan(kNarrowPhoneViewport.height));

        await tester.pump(const Duration(milliseconds: 1400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'streaming text deltas on last assistant message reuse cached landmarks (0 full rescans) while interior user_prompt mutation and KB mutations invalidate cleanly',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 31, 12, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-landmark-cache';
        final timelineController = ChatTimelineController(
          controller: rig.controller,
          nodeId: kLocalPhoneNodeId,
          sessionId: sid,
          onCloseAttachConstellation: () {},
        );
        addTearDown(timelineController.dispose);

        final coordinator = ChatKnowledgeCoordinator(
          controller: rig.controller,
          nodeId: kLocalPhoneNodeId,
          sessionId: sid,
          timelineController: timelineController,
          buildSessionRoute: ChatScreen.buildSessionRoute,
          onCollapseWorkspaceOverlays: () {},
          onLaunchKnowledgeCard: (
            card, {
            String? folderName,
            String? sessionTitle,
          }) {},
        );
        addTearDown(coordinator.dispose);

        late BuildContext capturedContext;
        await tester.pumpWidget(
          _wrapNarrowApp(
            Builder(
              builder: (context) {
                capturedContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        final baseTime = DateTime.utc(2026, 12, 31, 12, 0);
        final wireEntries = <Map<String, Object?>>[
          for (var i = 0; i < 400; i++) ...[
            wireUserEntry(
              id: 'u_$i',
              text: 'User prompt   with   whitespace   #$i',
              timestamp: baseTime
                  .add(Duration(seconds: i * 2))
                  .toIso8601String(),
            ),
            wireAssistantEntry(
              id: 'a_$i',
              text: 'Settled assistant reply #$i',
              timestamp: baseTime
                  .add(Duration(seconds: i * 2 + 1))
                  .toIso8601String(),
            ),
          ],
          wireAssistantEntry(
            id: 'a_stream_live',
            text: 'Token 0',
            isStreaming: true,
            timestamp: baseTime
                .add(const Duration(seconds: 2000))
                .toIso8601String(),
          ),
        ];

        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 1,
            title: 'Landmark Cache Session',
            status: 'running',
            entries: wireEntries,
          ),
        );

        List<ChatTimelineItem> resolveTimelineItems() {
          final frame = ChatSessionFrame.resolve(
            capturedContext,
            controller: rig.controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            dockHeight: 68.0,
            replyBranchId: null,
            branchActionInFlight: false,
            workspaceStage: null,
            voiceStoreEpoch: timelineController.voiceStoreEpoch,
          );
          return timelineController
              .resolveViewportForFrame(
                frame,
                viewportBuilder: (_) => const SizedBox.shrink(),
              )
              .timelineItems;
        }

        final initialItems = resolveTimelineItems();
        expect(timelineController.timelineBuilder.settledPrefixItemCount, 800);
        final initialLandmarks = coordinator.buildSemanticScrubberLandmarks(
          initialItems,
        );
        expect(coordinator.debugLandmarkBuildCount, 1);
        expect(initialLandmarks.length, 400);

        // Stream 25 token deltas on the last assistant message: each delta
        // allocates a new List<ChatTimelineItem> via IncrementalTimelineBuilder
        // (prefix cache hit), yet coordinator MUST reuse cached landmarks with
        // 0 full rescans!
        var seq = 2;
        for (var delta = 1; delta <= 25; delta++) {
          rig.controller.mirrorStore.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              seq: seq++,
              ops: <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a_stream_live',
                  'delta': ' +tok$delta',
                  'isStreaming': true,
                },
              ],
            ),
          );
          final nextItems = resolveTimelineItems();
          expect(identical(nextItems, initialItems), isFalse);
          final cached = coordinator.buildSemanticScrubberLandmarks(nextItems);
          expect(identical(cached, initialLandmarks), isTrue);
          expect(coordinator.debugLandmarkBuildCount, 1);
        }

        // Blocker 2 regression: mutating an interior user_prompt (index 10,
        // NOT at 0 / mid / tail) in a new list MUST invalidate cache (zero
        // false cache hits!).
        final interiorMutated = List<ChatTimelineItem>.of(
          timelineController.cachedTimelineItems,
        );
        interiorMutated[10] = ChatEntryTimelineItem(
          ChatTranscriptRow(
            entry: _entry(
              id: 'u_5',
              type: 'user_prompt',
              text: 'Edited interior prompt #5',
              timestamp: baseTime.add(const Duration(seconds: 10)),
            ),
            showSpeakerHeader: false,
          ),
        );
        final afterInteriorEdit = coordinator.buildSemanticScrubberLandmarks(
          interiorMutated,
        );
        expect(coordinator.debugLandmarkBuildCount, 2);
        expect(
          afterInteriorEdit.any((l) => l.label == 'Edited interior prompt #5'),
          isTrue,
        );

        // Appending a new user prompt via delta invalidates cleanly.
        rig.controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: seq++,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireUserEntry(
                  id: 'u_401',
                  text: 'Brand new user turn',
                  timestamp: baseTime
                      .add(const Duration(seconds: 2100))
                      .toIso8601String(),
                ),
              },
            ],
          ),
        );
        final itemsWithNewUser = resolveTimelineItems();
        final afterNewUser = coordinator.buildSemanticScrubberLandmarks(
          itemsWithNewUser,
        );
        expect(coordinator.debugLandmarkBuildCount, 3);
        expect(afterNewUser.length, 401);
        expect(afterNewUser.last.entryId, 'u_401');

        // Crystallizing a new KB card anchored to a loaded entry invalidates
        // the cache cleanly even when timelineItems reference is unchanged!
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-live-cache-inv',
          title: 'Freshly Crystallized Note',
          summary: 'Anchored to a_10.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'a_10',
            ),
          ],
        );
        final afterKbCard = coordinator.buildSemanticScrubberLandmarks(
          itemsWithNewUser,
        );
        expect(coordinator.debugLandmarkBuildCount, 4);
        expect(
          afterKbCard.any((l) => l.cardId == 'kcard-live-cache-inv'),
          isTrue,
        );
      },
    );

    testWidgets(
      'Blocker 1 & Minors 4-5: padded ListView.custom(reverse: true, padding: 100/140) lands target inside visible viewport, tracks entryId across mid-convergence appends, and cancels on single-frame user scroll',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 31, 13, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-padded-convergence';
        final timelineController = ChatTimelineController(
          controller: rig.controller,
          nodeId: kLocalPhoneNodeId,
          sessionId: sid,
          onCloseAttachConstellation: () {},
        );
        addTearDown(timelineController.dispose);

        final wireEntries = <Map<String, Object?>>[
          for (var i = 1; i <= 50; i++) ...[
            wireUserEntry(
              id: 'pad_u$i',
              text: i == 6 ? 'PADDED_TARGET_ENTRY_006' : 'Prompt $i',
            ),
            wireAssistantEntry(
              id: 'pad_a$i',
              text: i <= 25 ? 'Short $i' : 'Tall $i',
            ),
          ],
        ];
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 1,
            title: 'Padded Variable Height',
            entries: wireEntries,
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: ListenableBuilder(
                listenable: rig.controller.sessionListenableFor(
                  kLocalPhoneNodeId,
                  sid,
                ),
                builder: (context, _) {
                  final frame = ChatSessionFrame.resolve(
                    context,
                    controller: rig.controller,
                    nodeId: kLocalPhoneNodeId,
                    sessionId: sid,
                    dockHeight: 112.0,
                    replyBranchId: null,
                    branchActionInFlight: false,
                    workspaceStage: null,
                    voiceStoreEpoch: timelineController.voiceStoreEpoch,
                  );
                  final snap = timelineController.resolveViewportForFrame(
                    frame,
                    viewportBuilder: (res) => ListView.custom(
                      controller: timelineController.scrollController,
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(14, 100, 14, 140),
                      childrenDelegate: SliverChildBuilderDelegate(
                        (context, reverseIndex) {
                          final item =
                              res.timelineItems[res.timelineItems.length -
                                  1 -
                                  reverseIndex];
                          final entry = (item as ChatEntryTimelineItem).row.entry;
                          final isTall =
                              entry.type == 'assistant_message' &&
                              entry.text.startsWith('Tall');
                          return KeyedSubtree(
                            key: ValueKey<String>(item.stableId),
                            child: SizedBox(
                              height: isTall ? 420.0 : 52.0,
                              child: Text(entry.text),
                            ),
                          );
                        },
                        childCount: res.timelineItems.length,
                      ),
                    ),
                  );
                  return snap.viewport;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Blocker 1: Verify viewport-global coordinate frame includes bottom
        // padding (140.0) and reports full viewportDimension (792.0).
        final initialWindow = timelineController.scrollController
            .measureReverseSliverWindow(targetReverseIndex: 0);
        expect(initialWindow, isNotNull);
        expect(initialWindow!.precedingScrollExtent, closeTo(140.0, 0.5));
        expect(initialWindow.viewportExtent, closeTo(792.0, 0.5));
        expect(initialWindow.targetBottomOffset, closeTo(140.0, 0.5));

        // Start jump to early entry pad_u6, then append 5 new messages mid-
        // convergence (Minor 4: entryId re-resolved on every pass).
        expect(timelineController.scrollToEntryId('pad_u6'), isTrue);
        await tester.pump(const Duration(milliseconds: 16));
        rig.controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            ops: <Map<String, Object?>>[
              for (var k = 1; k <= 5; k++)
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': wireAssistantEntry(
                    id: 'pad_live_$k',
                    text: 'Tall live append $k',
                  ),
                },
            ],
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 24));
        }

        // Target pad_u6 MUST be rendered genuinely inside the unobscured
        // visible viewport band (not hidden behind 100dp top / 140dp bottom
        // padding or stranded in cacheExtent!).
        final targetFinder = find.text('PADDED_TARGET_ENTRY_006');
        expect(targetFinder, findsOneWidget);
        final targetRect = tester.getRect(targetFinder);
        expect(targetRect.top, greaterThanOrEqualTo(80.0));
        expect(targetRect.bottom, lessThanOrEqualTo(792.0 - 120.0));

        // Minor 5: Single-frame user scroll gesture cancels active convergence.
        timelineController.scrollController.jumpTo(0.0);
        await tester.pumpAndSettle();
        final epochBefore = timelineController.scrollController.userScrollEpoch;
        // Jump toward mid-list pad_u25 (where initial fractional estimate lands
        // far from the actual offset and would normally trigger multi-pass
        // convergence jumps to bring 'Prompt 25' into view).
        expect(timelineController.scrollToEntryId('pad_u25'), isTrue);
        // Perform a single-frame drag (down -> move -> up before next pump),
        // which invokes applyUserOffset -> increments userScrollEpoch and
        // cancels remaining convergence passes even after the finger lifts.
        await tester.drag(find.byType(ListView).first, const Offset(0, -60));
        expect(
          timelineController.scrollController.userScrollEpoch,
          greaterThan(epochBefore),
        );
        expect(timelineController.scrollController.isUserDragging, isFalse);
        await tester.pumpAndSettle();
        // Convergence stayed cancelled: the user's downward flick was NOT
        // overridden by subsequent convergence passes pulling back to pad_u25.
        expect(find.text('Prompt 25'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Blocker 3 & Minor 7: emptying landmarks or collapsing railHeight < 48 mid-drag cleanly clears _isDragging, _isInteractive, timers, and cached ticks',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        var activeLandmarks = const <SemanticScrubberLandmark>[
          SemanticScrubberLandmark(
            fraction: 0.20,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Mid-Drag Gold Note',
            cardId: 'card-mid-drag',
            entryId: 'e-mid-drag',
          ),
          SemanticScrubberLandmark(
            fraction: 0.80,
            kind: SemanticScrubberLandmarkKind.userTurn,
            label: 'Late Turn',
            entryId: 'u-late',
          ),
        ];
        var railContainerHeight = 600.0;
        late StateSetter rebuildHost;

        await tester.pumpWidget(
          _wrapNarrowApp(
            StatefulBuilder(
              builder: (context, setState) {
                rebuildHost = setState;
                return Scaffold(
                  body: Stack(
                    children: [
                      ListView.builder(
                        controller: scrollController,
                        reverse: true,
                        itemCount: 80,
                        itemBuilder: (_, idx) => SizedBox(
                          height: 60,
                          child: Text('Row $idx'),
                        ),
                      ),
                      Positioned(
                        right: 2,
                        top: 60,
                        height: railContainerHeight,
                        child: KnowledgeSemanticScrubber(
                          scrollController: scrollController,
                          landmarks: activeLandmarks,
                          surface: PolyglotSurfaceTheme.room(
                            RoomStyle.editorialNight,
                          ),
                          isDark: true,
                          onScrubToFraction: (_) {},
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrubberState = tester.state<KnowledgeSemanticScrubberState>(
          find.byType(KnowledgeSemanticScrubber),
        );

        // Case A: Reveal -> start drag -> empty landmarks mid-drag!
        scrollController.jumpTo(40.0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        expect(scrubberState.isInteractiveForTesting, isTrue);
        expect(scrubberState.renderedTicksForTesting, isNotEmpty);

        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        final rect = tester.getRect(hitZone);
        final geometry = SemanticScrubberTrackGeometry(railHeight: rect.height);
        final dragA = await tester.startGesture(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.80)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await dragA.moveTo(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.20)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(scrubberState.isDraggingForTesting, isTrue);

        rebuildHost(() => activeLandmarks = const <SemanticScrubberLandmark>[]);
        await tester.pump();
        await dragA.up();
        await tester.pump();

        expect(scrubberState.isDraggingForTesting, isFalse);
        expect(scrubberState.isInteractiveForTesting, isFalse);
        expect(scrubberState.renderedTicksForTesting, isEmpty);
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.hasPendingIdleTimerForTesting, isFalse);
        expect(scrubberState.hasPendingThrottleTimerForTesting, isFalse);

        // Case B: Restore landmarks -> reveal -> start drag -> collapse
        // railHeight < 48.0 mid-drag (e.g. keyboard open)!
        rebuildHost(() {
          activeLandmarks = const <SemanticScrubberLandmark>[
            SemanticScrubberLandmark(
              fraction: 0.25,
              kind: SemanticScrubberLandmarkKind.knowledgeCard,
              label: 'Restored Note',
              cardId: 'card-restored',
              entryId: 'e-restored',
            ),
          ];
        });
        await tester.pump();

        scrollController.jumpTo(120.0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        expect(scrubberState.isInteractiveForTesting, isTrue);

        final rectB = tester.getRect(hitZone);
        final geomB = SemanticScrubberTrackGeometry(railHeight: rectB.height);
        final dragB = await tester.startGesture(
          Offset(rectB.center.dx, rectB.top + geomB.fractionToDy(0.25)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await dragB.moveTo(
          Offset(rectB.center.dx, rectB.top + geomB.fractionToDy(0.30)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(scrubberState.isDraggingForTesting, isTrue);

        rebuildHost(() => railContainerHeight = 32.0);
        await tester.pump();
        await tester.pump();
        await dragB.up();
        await tester.pump();

        expect(scrubberState.isDraggingForTesting, isFalse);
        expect(scrubberState.isInteractiveForTesting, isFalse);
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.hasPendingIdleTimerForTesting, isFalse);
        expect(scrubberState.hasPendingThrottleTimerForTesting, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'ChatTimelineExpansionController O(1) per-key subscriptions notify ONLY toggled keys, handle batch add/remove with zero leaks, and reset notifies affected keys',
      () {
        final controller = ChatTimelineExpansionController();
        addTearDown(controller.dispose);

        final entryNotifications = <String, int>{};
        final groupNotifications = <String, int>{};
        final entryCallbacks = <String, VoidCallback>{};
        final groupCallbacks = <String, VoidCallback>{};
        var globalNotifications = 0;
        controller.addListener(() => globalNotifications++);

        // Register 2,000 per-entry listeners and 500 per-group listeners.
        for (var i = 0; i < 2000; i++) {
          final id = 'e_$i';
          void cb() =>
              entryNotifications[id] = (entryNotifications[id] ?? 0) + 1;
          entryCallbacks[id] = cb;
          controller.addEntryListener(id, cb);
        }
        for (var i = 0; i < 500; i++) {
          final id = 'g_$i';
          void cb() =>
              groupNotifications[id] = (groupNotifications[id] ?? 0) + 1;
          groupCallbacks[id] = cb;
          controller.addGroupListener(id, cb);
        }
        expect(controller.entryListenerKeyCountForTesting, 2000);
        expect(controller.groupListenerKeyCountForTesting, 500);

        // Toggle single standalone entry e_42 -> ONLY e_42 (+ global) notified.
        final e42 = _entry(id: 'e_42', type: 'tool_call');
        controller.setStepExpanded(e42, true);
        expect(entryNotifications, <String, int>{'e_42': 1});
        expect(groupNotifications, isEmpty);
        expect(globalNotifications, 1);

        // Toggle single group g_17 -> ONLY g_17 (+ global) notified.
        controller.setGroupExpanded('g_17', true);
        expect(entryNotifications, <String, int>{'e_42': 1});
        expect(groupNotifications, <String, int>{'g_17': 1});
        expect(globalNotifications, 2);

        // Toggle step e_99 belonging to group g_17 -> ONLY e_99 & g_17 notified.
        final e99 = _entry(id: 'e_99', type: 'thought', isStreaming: true);
        controller.setStepExpanded(e99, true, owningGroupAnchorId: 'g_17');
        expect(entryNotifications, <String, int>{'e_42': 1, 'e_99': 1});
        expect(groupNotifications, <String, int>{'g_17': 2});
        expect(globalNotifications, 3);

        // Pin thought e_100 in group g_18 -> ONLY e_100 & g_18 notified.
        controller.pinThoughtOnEngagement('e_100', owningGroupAnchorId: 'g_18');
        expect(entryNotifications, <String, int>{
          'e_42': 1,
          'e_99': 1,
          'e_100': 1,
        });
        expect(groupNotifications, <String, int>{'g_17': 2, 'g_18': 1});
        expect(globalNotifications, 4);

        // reset(notify: true) notifies affected entries & groups while leaving
        // untouched entry listeners un-notified!
        entryNotifications.clear();
        groupNotifications.clear();
        controller.reset(notify: true);
        expect(entryNotifications.keys.toSet(), <String>{
          'e_42',
          'e_99',
          'e_100',
        });
        // Because e_42 was expanded without owningGroupAnchorId (unmapped),
        // group listeners conservatively receive reset notification so no
        // group inheriting e_42's expansion can stay stale.
        expect(groupNotifications['g_17'], 1);
        expect(groupNotifications['g_18'], 1);

        // When all expanded steps carry owningGroupAnchorId, reset(notify: true)
        // notifies ONLY those mapped groups (never unrelated groups!).
        entryNotifications.clear();
        groupNotifications.clear();
        controller.setStepExpanded(e99, true, owningGroupAnchorId: 'g_17');
        entryNotifications.clear();
        groupNotifications.clear();
        controller.reset(notify: true);
        expect(entryNotifications, <String, int>{'e_99': 1});
        expect(groupNotifications, <String, int>{'g_17': 1});

        // Value-equal keyed listenables do not thrash ListenableBuilder.
        expect(
          controller.listenableForGroup('g_17'),
          equals(controller.listenableForGroup('g_17')),
        );
        expect(
          controller.listenableForEntry('e_42'),
          isNot(equals(controller.listenableForGroup('e_42'))),
        );

        // Minor 6: pinThoughtOnEngagement without owningGroupAnchorId still
        // notifies previously associated groups (symmetric with setStepExpanded).
        final e55 = _entry(id: 'e_55', type: 'thought', isStreaming: true);
        controller.setStepExpanded(e55, true, owningGroupAnchorId: 'g_10');
        controller.setStepExpanded(e55, false, owningGroupAnchorId: 'g_10');
        // Clear user-collapsed mark via re-expand/reset, or associate via
        // tool-style step then test pinThoughtOnEngagement on a fresh thought
        // that was associated via pinThoughtOnEngagement(owningGroupAnchorId).
        controller.reset(notify: false);
        final e56 = _entry(id: 'e_56', type: 'thought', isStreaming: true);
        controller.setStepExpanded(e56, true, owningGroupAnchorId: 'g_10');
        controller.reset(notify: false);
        // Associate e_57 -> g_10 via non-thought step or thought toggle:
        final e57 = _entry(id: 'e_57', type: 'tool_call');
        controller.setStepExpanded(e57, true, owningGroupAnchorId: 'g_10');
        controller.setStepExpanded(e57, false, owningGroupAnchorId: 'g_10');
        entryNotifications.clear();
        groupNotifications.clear();
        controller.pinThoughtOnEngagement('e_57');
        expect(entryNotifications, <String, int>{'e_57': 1});
        expect(groupNotifications, <String, int>{'g_10': 1});

        // Batch remove all 2,500 listeners -> O(1) removal & 0 leaked map keys.
        for (final entry in entryCallbacks.entries) {
          controller.removeEntryListener(entry.key, entry.value);
        }
        for (final entry in groupCallbacks.entries) {
          controller.removeGroupListener(entry.key, entry.value);
        }
        expect(controller.entryListenerKeyCountForTesting, 0);
        expect(controller.groupListenerKeyCountForTesting, 0);
      },
    );
  });
}
