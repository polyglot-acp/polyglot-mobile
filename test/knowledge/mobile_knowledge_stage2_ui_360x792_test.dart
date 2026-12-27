import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_card_pill.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_compaction_sheet.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_floating_island.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_index_lens.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_jump_breadcrumb.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_semantic_scrubber.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/wire_fixtures.dart';

Widget _wrapNarrowApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
  EdgeInsets viewInsets = EdgeInsets.zero,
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
          viewInsets: viewInsets,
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
  bool isRoomMode = false,
}) async {
  final store = MobileKnowledgeStore(clock: clockMs);
  final knowledge = MobileKnowledgeService(
    store: store,
    clock: clockMs,
  );
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        uiMode: isRoomMode ? PdaSettings.uiModeRoom : PdaSettings.uiModeStudio,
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

List<Map<String, Object?>> _buildLongEntries({
  required String prefix,
  required int turnPairs,
  bool includeTools = false,
}) {
  final entries = <Map<String, Object?>>[];
  for (var i = 1; i <= turnPairs; i++) {
    entries.add(
      wireUserEntry(
        id: '${prefix}_u$i',
        text: 'Turn $i question about Raft consensus and WAL durability.',
      ),
    );
    if (includeTools && i.isOdd) {
      entries.add(
        wireToolCallEntry(
          id: '${prefix}_t$i',
          title: 'Inspecting wal_segment_$i.log',
          kind: 'read',
        ),
      );
    }
    entries.add(
      wireAssistantEntry(
        id: '${prefix}_a$i',
        text:
            'Turn $i detailed answer explaining `MobileKnowledgeStore` compaction '
            'invariants, index checkpoints, and deterministic recovery steps for '
            'segment $i across multiple lines so the timeline scrolls cleanly.',
      ),
    );
  }
  return entries;
}

void main() {
  group('ADR 0016 Stage 2 · Mobile Sky Islands KB UI (360x792dp Gate)', () {
    testWidgets(
      '1. Black Hole -> Crystallize -> KB runs zero-modal, shows non-chat pill (0 synthetic bubbles), inspects graph, and reverts in 1-tap Undo',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 10, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-black-hole-kb';
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            title: 'Raft WAL Architecture',
            entries: <Map<String, Object?>>[
              wireUserEntry(
                id: 'u1',
                text: 'Summarize our WAL fsync strategy in MobileKnowledgeStore.',
              ),
              wireAssistantEntry(
                id: 'a1',
                text:
                    'Use `MobileKnowledgeStore` write-ahead batching with `SourceAnchor` '
                    'dedup in `kb_store.dart` before promoting snapshots.',
              ),
            ],
          ),
        );

        // Pre-collect an excerpt into the Black Hole stash (representing a
        // peeled card sucked into the Singularity).
        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          const WorkspaceCardItem(
            id: '$kLocalPhoneNodeId::$sid::a1',
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            sessionTitle: 'Raft WAL Architecture',
            entryId: 'a1',
            role: 'assistant',
            kind: WorkspaceCardKind.assistant,
            title: 'WAL fsync batching',
            preview: 'Use MobileKnowledgeStore write-ahead batching',
            fullText:
                'Use `MobileKnowledgeStore` write-ahead batching with `SourceAnchor` '
                'dedup in `kb_store.dart` before promoting snapshots.',
          ),
        ]);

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
        expect(tester.takeException(), isNull);

        final initialBubbles =
            find.byType(TranscriptEntryCard).evaluate().length;
        expect(initialBubbles, 2);

        // Open Black Hole deck by tapping the Singularity mass slot.
        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('singularity-deck-sheet')),
          findsOneWidget,
        );
        final crystallizeBtn = find.byKey(
          const ValueKey<String>('deck-crystallize-kb'),
        );
        expect(crystallizeBtn, findsOneWidget);

        // Tap Crystallize -> KB: zero blocking modal forms!
        await tester.tap(crystallizeBtn);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Black Hole is released immediately and deck closes.
        expect(rig.controller.singularityWorkspace.collected, isEmpty);
        expect(
          find.byKey(const ValueKey<String>('singularity-deck-sheet')),
          findsNothing,
        );

        // Compact non-chat Knowledge Card Pill appears with 1-tap Undo & Inspect.
        expect(find.byType(KnowledgeCardPill), findsOneWidget);
        expect(find.text('Crystallized'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('knowledge-card-pill-undo')),
          findsOneWidget,
        );
        final pillRect = tester.getRect(
          find.byKey(const ValueKey<String>('knowledge-card-pill')),
        );
        expect(pillRect.left, greaterThanOrEqualTo(0.0));
        expect(pillRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));

        // Hard red line #1: strictly zero fake conversation bubbles injected!
        expect(
          find.byType(TranscriptEntryCard).evaluate().length,
          initialBubbles,
        );

        // Verify persisted card carries verbatim entities and exact SourceAnchor.
        final cards = rig.knowledge.listCards();
        expect(cards.length, 1);
        final card = cards.single;
        expect(card.entities, contains('MobileKnowledgeStore'));
        expect(card.entities, contains('SourceAnchor'));
        expect(card.anchors.single.sessionId, sid);
        expect(card.anchors.single.entryId, 'a1');

        // Tap Inspect on the pill -> opens KnowledgeCardSheet cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-card-pill-inspect')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-card-sheet-scroll')),
          findsOneWidget,
        );
        expect(find.text('MobileKnowledgeStore'), findsOneWidget);
        expect(find.text('Atomic'), findsOneWidget);

        // Close sheet, then tap 1-tap Undo on the pill.
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('knowledge-card-sheet-scroll')),
          ),
        ).pop();
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-card-pill-undo')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Card reverted & pill dismissed cleanly.
        expect(rig.knowledge.listCards(), isEmpty);
        expect(find.byType(KnowledgeCardPill), findsNothing);
      },
    );

    testWidgets(
      '2. Bottom Index Lens supports FTS/kind filtering and horizontal tear-off gesture into draggable 2D Floating Knowledge Island',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 11, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        final raftRes = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-raft',
          title: 'Raft Leader Election Notes',
          summary: 'Randomized election timeouts prevent split-vote livelock.',
          entities: const <String>['RequestVoteRPC', 'electionTimeoutMs'],
          topicTags: const <String>['distributed-systems'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-index-chat',
              entryId: 'u1',
            ),
          ],
        );
        expect(raftRes.ok, isTrue, reason: raftRes.error);
        final mocRes = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-moc-dist',
          kind: KnowledgeCardKind.moc,
          title: 'Distributed Consensus MOC',
          summary:
              '- Randomized election timeouts prevent split-vote livelock [#kcard-raft].',
          topicTags: const <String>['distributed-systems'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-index-chat',
            ),
          ],
        );
        expect(mocRes.ok, isTrue, reason: mocRes.error);
        final tennisRes = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-tennis',
          title: 'First Serve Toss Height',
          summary: 'Consistent contact point above front shoulder.',
          topicTags: const <String>['tennis'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-index-chat',
              entryId: 'u1',
            ),
          ],
        );
        expect(tennisRes.ok, isTrue, reason: tennisRes.error);
        final edgeRes = await rig.knowledge.linkEdge(
          fromCardId: 'kcard-raft',
          toCardId: 'kcard-moc-dist',
          kind: KnowledgeEdgeKind.belongsToMoc,
        );
        expect(edgeRes.ok, isTrue, reason: edgeRes.error);

        const sid = 'sess-index-chat';
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            title: 'Consensus Study',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Compare Raft election timeouts.'),
              wireAssistantEntry(id: 'a1', text: 'Randomized bounds avoid split votes.'),
            ],
          ),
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

        // Open Bottom Index Lens via KB chip beside SessionCurationPill.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-index-lens')),
          findsOneWidget,
        );
        expect(find.text('Raft Leader Election Notes'), findsOneWidget);
        expect(find.text('Distributed Consensus MOC'), findsOneWidget);
        expect(find.text('First Serve Toss Height'), findsOneWidget);

        // Filter to Auto-MOC only.
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-filter-moc')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Distributed Consensus MOC'), findsOneWidget);
        expect(find.text('Raft Leader Election Notes'), findsNothing);

        // Switch back to All and search via FTS query.
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-filter-all')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('kb-lens-search-input')),
          'RequestVoteRPC',
        );
        await tester.pumpAndSettle();
        expect(find.text('Raft Leader Election Notes'), findsOneWidget);
        expect(find.text('First Serve Toss Height'), findsNothing);

        // Horizontal tear-off gesture detaches card into a 2D Floating Island.
        final tearOffRow = find.byKey(
          const ValueKey<String>('kb-lens-card-kcard-raft'),
        );
        expect(tearOffRow, findsOneWidget);
        await tester.drag(tearOffRow, const Offset(140, 0));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Index Lens closes and Floating Knowledge Island renders over chat.
        expect(
          find.byKey(const ValueKey<String>('knowledge-index-lens')),
          findsNothing,
        );
        final floatingIsland = find.byKey(
          const ValueKey<String>('kb-floating-island-kcard-raft'),
        );
        expect(floatingIsland, findsOneWidget);
        expect(find.byType(KnowledgeFloatingIslandOverlay), findsOneWidget);

        // Drag Floating Island in 2D and verify movement stays within 360x792.
        final beforeRect = tester.getRect(floatingIsland);
        await tester.drag(
          find.byKey(const ValueKey<String>('kb-floating-drag-kcard-raft')),
          const Offset(44, 38),
        );
        await tester.pumpAndSettle();
        final afterRect = tester.getRect(floatingIsland);
        expect(afterRect.left, greaterThan(beforeRect.left));
        expect(afterRect.top, greaterThan(beforeRect.top));
        expect(afterRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));

        // Expand floating island to inspect entities, then dismiss cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-floating-toggle-kcard-raft')),
        );
        await tester.pumpAndSettle();
        expect(find.text('RequestVoteRPC'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('kb-floating-close-kcard-raft')),
        );
        await tester.pumpAndSettle();
        expect(floatingIsland, findsNothing);
      },
    );

    testWidgets(
      '3. Invisible Semantic Scrubber renders gold/blue/white landmarks, scrubs timeline on drag, and settles to strictly 0 active idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 12, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-scrubber-long';
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 30,
            title: 'Long Timeline Session',
            entries: _buildLongEntries(
              prefix: 'sc',
              turnPairs: 14,
              includeTools: true,
            ),
          ),
        );

        // Anchor a Knowledge Card to an early entry so listCardsForSession
        // emits a gold landmark tick on the Semantic Scrubber.
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-scrubber-gold',
          title: 'Early WAL Checkpoint',
          summary: 'Checkpointing anchor at turn 2.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'sc_a2',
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
        expect(tester.takeException(), isNull);

        // Verify scrubber has gold (KB), blue (tool), and white (user) ticks.
        final scrubberFinder = find.byType(KnowledgeSemanticScrubber);
        expect(scrubberFinder, findsOneWidget);
        final scrubberWidget =
            tester.widget<KnowledgeSemanticScrubber>(scrubberFinder);
        expect(
          scrubberWidget.landmarks.any(
            (l) => l.kind == SemanticScrubberLandmarkKind.knowledgeCard,
          ),
          isTrue,
        );
        expect(
          scrubberWidget.landmarks.any(
            (l) => l.kind == SemanticScrubberLandmarkKind.toolOrBranch,
          ),
          isTrue,
        );
        expect(
          scrubberWidget.landmarks.any(
            (l) => l.kind == SemanticScrubberLandmarkKind.userTurn,
          ),
          isTrue,
        );

        // Hard red line #2: strictly invisible and 0 active tickers at rest.
        final scrubberState = tester.state<KnowledgeSemanticScrubberState>(
          scrubberFinder,
        );
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.hasPendingIdleTimerForTesting, isFalse);
        expect(
          find.byKey(const ValueKey<String>('knowledge-semantic-scrubber-rail')),
          findsNothing,
        );

        // Drag on the right-edge hit zone toward the top (older entries).
        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        expect(hitZone, findsOneWidget);
        final zoneRect = tester.getRect(hitZone);
        final gesture = await tester.startGesture(
          Offset(zoneRect.center.dx, zoneRect.bottom - 20.0),
        );
        await tester.pump(const Duration(milliseconds: 80));
        await gesture.moveTo(
          Offset(zoneRect.center.dx, zoneRect.top + 24.0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        // Scrubber rail and landmark callout are visible during drag, and
        // timeline scrolled away from bottom (offset > 0).
        expect(scrubberState.visibilityForTesting, greaterThan(0.5));
        expect(
          find.byKey(
            const ValueKey<String>('knowledge-semantic-scrubber-callout'),
          ),
          findsOneWidget,
        );
        final listScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(listScrollable.position.pixels, greaterThan(0.0));

        // Release drag -> wait past idleFadeDelay + pumpAndSettle -> strictly
        // 0 active tickers and fully faded out!
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.hasPendingIdleTimerForTesting, isFalse);
      },
    );

    testWidgets(
      '4. SourceAnchor jump pushes Jump Breadcrumb return stack for both same-session and cross-session 1-tap return',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 13, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const originSid = 'sess-origin';
        const targetSid = 'sess-target';
        rig.controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: const <HubRemoteSession>[
              HubRemoteSession(
                id: originSid,
                nodeId: kLocalPhoneNodeId,
                title: 'Origin Design Chat',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: targetSid,
                nodeId: kLocalPhoneNodeId,
                title: 'Target Implementation Chat',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: originSid,
            seq: 20,
            title: 'Origin Design Chat',
            entries: _buildLongEntries(prefix: 'orig', turnPairs: 12),
          ),
        );
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: targetSid,
            seq: 12,
            title: 'Target Implementation Chat',
            entries: _buildLongEntries(prefix: 'tgt', turnPairs: 8),
          ),
        );

        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-same-jump',
          title: 'Same-Session Early Spec',
          summary: 'Jump back to early design turn orig_u1.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: originSid,
              entryId: 'orig_u1',
            ),
          ],
        );
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-cross-jump',
          title: 'Cross-Session Implementation Proof',
          summary: 'Jump across sessions to tgt_a1.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: targetSid,
              entryId: 'tgt_a1',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: originSid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // A. Same-session SourceAnchor jump -> breadcrumb appears -> 1-tap return.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-card-kcard-same-jump')),
        );
        await tester.pumpAndSettle();
        final sameAnchorFinder = find.byKey(
          const ValueKey<String>(
            'kb-sheet-anchor-$kLocalPhoneNodeId::$originSid::orig_u1',
          ),
        );
        await tester.ensureVisible(sameAnchorFinder);
        await tester.tap(sameAnchorFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(find.byType(KnowledgeJumpBreadcrumb), findsOneWidget);
        expect(find.text('Back to origin'), findsOneWidget);
        final listScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(listScrollable.position.pixels, greaterThan(0.0));

        // 1-tap return restores origin scroll offset (0.0) and clears breadcrumb.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();
        expect(listScrollable.position.pixels, closeTo(0.0, 1.0));
        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);

        // B. Cross-session SourceAnchor jump -> pushes Target ChatScreen ->
        // breadcrumb shows origin title -> 1-tap return pops back to Origin!
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-card-kcard-cross-jump')),
        );
        await tester.pumpAndSettle();
        final crossAnchorFinder = find.byKey(
          const ValueKey<String>(
            'kb-sheet-anchor-$kLocalPhoneNodeId::$targetSid::tgt_a1',
          ),
        );
        await tester.ensureVisible(crossAnchorFinder);
        await tester.tap(crossAnchorFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(find.text('Target Implementation Chat'), findsOneWidget);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsOneWidget);
        expect(find.text('Back to Origin Design Chat'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Origin Design Chat'), findsOneWidget);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);
      },
    );

    testWidgets(
      '5. Enforces FolderScope.isolated visual isolation, runs Stage 2 Auto-MOC dryRun/apply/Undo, and passes 360x792dp with 260dp keyboard inset',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 14, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await rig.knowledge.upsertFolder(
          folderId: 'fld-vault',
          name: 'Private Vault',
          scope: FolderScope.isolated,
          radarEligible: false,
        );
        await rig.knowledge.upsertFolder(
          folderId: 'fld-mesh',
          name: 'Shared Research',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );

        await rig.knowledge.fileSession(
          sessionId: 'sess-isolated',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-vault',
        );
        await rig.knowledge.fileSession(
          sessionId: 'sess-mesh',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-mesh',
        );

        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-vault-secret',
          folderId: 'fld-vault',
          title: 'Vault Secret Credentials Policy',
          summary: 'Strictly isolated vault note that must never bleed.',
          topicTags: const <String>['security'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-isolated',
              entryId: 'v1',
            ),
          ],
        );

        // Seed 4 personalMesh atomic cards sharing a canonical tag so local
        // Stage 2 Auto-MOC consolidation meets the >= 4 hysteresis threshold.
        for (var i = 1; i <= 4; i++) {
          await rig.knowledge.crystallizeCard(
            cardId: 'kcard-mesh-$i',
            folderId: 'fld-mesh',
            title: 'Consensus Invariant #$i',
            summary: 'Mesh research card $i covering deterministic commit logs.',
            topicTags: const <String>['consensus'],
            anchors: <SourceAnchor>[
              SourceAnchor(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-mesh',
                entryId: 'm$i',
              ),
            ],
          );
        }

        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-mesh',
            seq: 2,
            title: 'Shared Mesh Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'm1', text: 'Inspect mesh consensus cards.'),
              wireAssistantEntry(id: 'a1', text: 'Ready.'),
            ],
          ),
        );
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-isolated',
            seq: 2,
            title: 'Vault Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'v1', text: 'Inspect isolated vault.'),
              wireAssistantEntry(id: 'va1', text: 'Scoped strictly to vault.'),
            ],
          ),
        );

        // A. Non-isolated session opens Index Lens: zero bleed from isolated vault!
        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-mesh',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Consensus Invariant #1'), findsOneWidget);
        expect(find.text('Vault Secret Credentials Policy'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('kb-lens-isolated-banner')),
          findsNothing,
        );

        // Close sheet, then mount isolated session under 260dp keyboard inset!
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('knowledge-index-lens')),
          ),
        ).pop();
        await tester.pumpAndSettle();

        // B. Isolated session opens Index Lens with 260dp keyboard inset:
        // shows visual Isolated Vault banner + vault card, hides mesh cards,
        // and suffers zero RenderFlex overflow on 360x792dp!
        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: KnowledgeIndexLensBody(
                knowledgeService: rig.knowledge,
                callerFolderId: 'fld-vault',
              ),
            ),
            viewInsets: const EdgeInsets.only(bottom: 260),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('kb-lens-isolated-banner')),
          findsOneWidget,
        );
        expect(find.text('Vault Secret Credentials Policy'), findsOneWidget);
        expect(find.text('Consensus Invariant #1'), findsNothing);

        // C. Home -> Topics -> Compaction Sheet -> Stage 2 Auto-MOC
        // dryRun -> apply -> 1-tap Undo under 360x792dp!
        rig.controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: const <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-mesh',
                nodeId: kLocalPhoneNodeId,
                title: 'Shared Mesh Session',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);

        await tester.pumpWidget(
          _wrapNarrowApp(NodesSessionsScreen(controller: rig.controller)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-view-topics')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-compact-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('kb-consolidation-section')),
          findsOneWidget,
        );

        // Dry run preview -> proposes Auto-MOC without mutating store.
        final previewBtn = find.byKey(
          const ValueKey<String>('kb-consolidation-dry-run-btn'),
        );
        await tester.ensureVisible(previewBtn);
        await tester.tap(previewBtn);
        await tester.pumpAndSettle();
        expect(
          rig.knowledge.listCards().where((c) => c.isMoc),
          isEmpty,
        );

        // Apply consolidation -> synthesizes Auto-MOC reversibly.
        final applyBtn = find.byKey(
          const ValueKey<String>('kb-consolidation-apply-btn'),
        );
        await tester.ensureVisible(applyBtn);
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          rig.knowledge.listCards().where((c) => c.isMoc).length,
          greaterThanOrEqualTo(1),
        );

        // 1-tap Undo inside consolidation section reverts Auto-MOC cleanly.
        final undoBtn = find.byKey(
          const ValueKey<String>('kb-consolidation-inline-undo-btn'),
        );
        await tester.ensureVisible(undoBtn);
        await tester.tap(undoBtn);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          rig.knowledge.listCards().where((c) => c.isMoc),
          isEmpty,
        );

        // S1: Close Compaction Sheet and confirm Home's KnowledgeCardPill was
        // automatically cleared when the Auto-MOC patch was reverted inline!
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('kb-consolidation-section')),
          ),
        ).pop();
        await tester.pumpAndSettle();
        expect(find.byType(KnowledgeCardPill), findsNothing);
      },
    );

    testWidgets(
      '6. R1 & R2: Async uncached initialAnchorEntryId jumps once snapshot arrives, and system Back unwinds Jump Breadcrumb stack symmetrically',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 15, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const originSid = 'sess-r1-origin';
        const targetSid = 'sess-r1-uncached';
        const hop3Sid = 'sess-r2-hop3';
        rig.controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: const <HubRemoteSession>[
              HubRemoteSession(
                id: originSid,
                nodeId: kLocalPhoneNodeId,
                title: 'Origin Spec Session',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: targetSid,
                nodeId: kLocalPhoneNodeId,
                title: 'Uncached Target Session',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: hop3Sid,
                nodeId: kLocalPhoneNodeId,
                title: 'Third Hop Deep Session',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: originSid,
            seq: 12,
            title: 'Origin Spec Session',
            entries: _buildLongEntries(prefix: 'ro', turnPairs: 6),
          ),
        );
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: hop3Sid,
            seq: 8,
            title: 'Third Hop Deep Session',
            entries: _buildLongEntries(prefix: 'h3', turnPairs: 4),
          ),
        );
        // Intentionally do NOT seed targetSid mirror yet!

        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-r1-cross',
          title: 'Uncached Target Anchor',
          summary: 'Jumps into an uncached session before snapshot arrives.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: targetSid,
              entryId: 'rt_u1',
            ),
          ],
        );
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-r2-hop3',
          title: 'Third Hop Anchor',
          summary: 'Second cross-session hop B -> C to test monotonic tokens.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: hop3Sid,
              entryId: 'h3_u1',
            ),
          ],
        );
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-r2-same-in-target',
          title: 'Mid Target Anchor',
          summary: 'Same-session hop inside target session to test stack unwind.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: targetSid,
              entryId: 'rt_u5',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: originSid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Jump cross-session to uncached targetSid.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-jump-kcard-r1-cross')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Back to Origin Spec Session'), findsOneWidget);

        // Now deliver the snapshot asynchronously AFTER navigation!
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: targetSid,
            seq: 28,
            title: 'Uncached Target Session',
            entries: _buildLongEntries(prefix: 'rt', turnPairs: 14),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // R1: Timeline automatically jumped up to rt_u1 (pixels > 0)!
        final targetScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(targetScrollable.position.pixels, greaterThan(0.0));

        // R2-delta: 2-hop cross-session chain A -> B -> C; Breadcrumb Back
        // from C -> B must preserve B's "Back to Origin Spec Session" pill!
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-jump-kcard-r2-hop3')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Third Hop Deep Session'), findsOneWidget);
        expect(find.text('Back to Uncached Target Session'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Uncached Target Session'), findsOneWidget);
        expect(find.text('Back to Origin Spec Session'), findsOneWidget);

        // Perform a same-session jump inside targetSid (stack depth 2).
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>('kb-lens-jump-kcard-r2-same-in-target'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Back to origin'), findsOneWidget);

        // R2: Pop via system Navigator.pop() instead of breadcrumb Back ->
        // origin screen must have ZERO ghost breadcrumb left over!
        Navigator.of(
          tester.element(find.byType(KnowledgeJumpBreadcrumb)),
        ).pop();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Origin Spec Session'), findsOneWidget);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);
      },
    );

    testWidgets(
      '7. R3: Fail-closed FolderScope.isolated guards block cross-vault Black Hole crystallize and exclude vault patches/cards from mesh compaction',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 16, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await rig.knowledge.upsertFolder(
          folderId: 'fld-vault-r3',
          name: 'Strict Vault',
          scope: FolderScope.isolated,
          radarEligible: false,
        );
        await rig.knowledge.upsertFolder(
          folderId: 'fld-mesh-r3',
          name: 'Open Mesh',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );
        await rig.knowledge.fileSession(
          sessionId: 'sess-vault-r3',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-vault-r3',
        );
        await rig.knowledge.fileSession(
          sessionId: 'sess-mesh-r3',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-mesh-r3',
        );
        final vaultCardRes = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-vault-r3',
          folderId: 'fld-vault-r3',
          title: 'Secret Vault Keyring',
          summary: 'Must never appear in mesh undo list or card count.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-vault-r3',
              entryId: 'v1',
            ),
          ],
        );
        expect(vaultCardRes.ok, isTrue);

        // R3: Mesh callerFolderId ('') excludes the isolated vault patch!
        final meshUndoable = listUndoableKnowledgePatches(
          rig.knowledge,
          callerFolderId: '',
        );
        expect(
          meshUndoable.any((e) => e.patch.patchId == vaultCardRes.patchId),
          isFalse,
        );
        // Vault callerFolderId ('fld-vault-r3') DOES see its own vault patch.
        final vaultUndoable = listUndoableKnowledgePatches(
          rig.knowledge,
          callerFolderId: 'fld-vault-r3',
        );
        expect(
          vaultUndoable.any((e) => e.patch.patchId == vaultCardRes.patchId),
          isTrue,
        );

        // Pre-collect a vault excerpt in Black Hole, then open mesh ChatScreen.
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-mesh-r3',
            seq: 2,
            title: 'Open Mesh Chat',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'm1', text: 'Regular mesh discussion.'),
              wireAssistantEntry(id: 'ma1', text: 'Noted.'),
            ],
          ),
        );
        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          const WorkspaceCardItem(
            id: '$kLocalPhoneNodeId::sess-vault-r3::v1',
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-vault-r3',
            sessionTitle: 'Strict Vault Session',
            entryId: 'v1',
            role: 'assistant',
            kind: WorkspaceCardKind.assistant,
            title: 'Vault secret excerpt',
            preview: 'Do not leak outside vault',
            fullText: 'Do not leak `VaultMasterKey` outside strict vault.',
          ),
        ]);

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-mesh-r3',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('deck-crystallize-kb')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Blocked fail-closed: still only 1 card, shows KB Guard pill.
        expect(rig.knowledge.listCards().length, 1);
        expect(find.text('Isolated vault boundary'), findsOneWidget);

        // Mesh Compaction Sheet excludes isolated vault card from card count.
        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => showKnowledgeCompactionSheet(
                    ctx,
                    knowledgeService: rig.knowledge,
                    callerFolderId: '',
                  ),
                  child: const Text('Open Compaction'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open Compaction'));
        await tester.pumpAndSettle();
        expect(find.text('0 cards'), findsOneWidget);
        expect(
          find.byKey(
            ValueKey<String>('compaction-undo-btn-${vaultCardRes.patchId}'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      '8. R4: Semantic Scrubber tracks scroll thumb, keeps scroll-to-bottom orb unoccluded, and never fires premature drag cancel',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 17, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-r4-scrubber';
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 28,
            title: 'Scrubber Geometry Chat',
            entries: _buildLongEntries(
              prefix: 'r4',
              turnPairs: 14,
              includeTools: true,
            ),
          ),
        );
        await rig.knowledge.crystallizeCard(
          cardId: 'kcard-r4-gold',
          title: 'Early Anchor Milestone',
          summary: 'Gold tick near oldest entries.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'r4_a2',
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

        final scrubberFinder = find.byType(KnowledgeSemanticScrubber);
        final scrubberState = tester.state<KnowledgeSemanticScrubberState>(
          scrubberFinder,
        );
        expect(scrubberState.activeFractionForTesting, 1.0);

        // Scroll timeline upward -> scroll-to-bottom orb appears & thumb moves!
        await tester.drag(find.byType(ListView).first, const Offset(0, 360));
        await tester.pump(const Duration(milliseconds: 220));
        expect(scrubberState.activeFractionForTesting, lessThan(0.95));

        final orbFinder = find.byKey(
          const ValueKey<String>('chat-scroll-to-bottom-orb'),
        );
        final hitZoneFinder = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        expect(orbFinder, findsOneWidget);
        expect(hitZoneFinder, findsOneWidget);

        // R4: Strictly zero overlap between scrubber hit zone and bottom orb!
        final orbRect = tester.getRect(orbFinder);
        final zoneRect = tester.getRect(hitZoneFinder);
        expect(orbRect.overlaps(zoneRect), isFalse);

        // Tapping the scroll-to-bottom orb works unobstructed.
        await tester.tap(orbFinder);
        await tester.pumpAndSettle();
        final listScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(listScrollable.position.pixels, closeTo(0.0, 2.0));

        // Wait past idleFadeDelay -> strictly 0 active idle tickers.
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pumpAndSettle();
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.visibilityForTesting, 0.0);
      },
    );

    testWidgets(
      '9. S3: Home Black Hole Crystallize -> Pill -> Undo parity and 260dp keyboard inset geometry gate for Floating Island, modal Index Lens, and Card Sheet',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 18, 0).millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs++);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        const sid = 'sess-s3-home';
        rig.controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: const <HubRemoteSession>[
              HubRemoteSession(
                id: sid,
                nodeId: kLocalPhoneNodeId,
                title: 'Home Parity Session',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            title: 'Home Parity Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Test Home Black Hole crystallize.'),
              wireAssistantEntry(
                id: 'a1',
                text:
                    'Distilled note covering `KnowledgeFloatingIslandOverlay` '
                    'height caps and keyboard inset clamping.',
              ),
            ],
          ),
        );

        // A. Home Black Hole -> Crystallize -> KB -> Home Pill -> 1-tap Undo!
        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          const WorkspaceCardItem(
            id: '$kLocalPhoneNodeId::$sid::a1',
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            sessionTitle: 'Home Parity Session',
            entryId: 'a1',
            role: 'assistant',
            kind: WorkspaceCardKind.assistant,
            title: 'Home Floating Height Cap',
            preview: 'KnowledgeFloatingIslandOverlay height caps',
            fullText:
                'Distilled note covering `KnowledgeFloatingIslandOverlay` '
                'height caps and keyboard inset clamping.',
          ),
        ]);

        await tester.pumpWidget(
          _wrapNarrowApp(NodesSessionsScreen(controller: rig.controller)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('deck-crystallize-kb')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(find.byType(KnowledgeCardPill), findsOneWidget);
        expect(rig.knowledge.listCards().length, 1);

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-card-pill-undo')),
        );
        await tester.pumpAndSettle();
        expect(rig.knowledge.listCards(), isEmpty);
        expect(find.byType(KnowledgeCardPill), findsNothing);

        // B. Seed a long-summary card, tear off into Floating Island, expand,
        // and verify 260dp keyboard inset geometry across ChatScreen, real
        // modal showKnowledgeIndexLensSheet, and showKnowledgeCardSheet!
        final longCardRes = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-s3-long',
          title: 'Very Long Floating Knowledge Card Title For Narrow Viewport',
          summary: List<String>.filled(
            18,
            'Long paragraph sentence verifying bounded scrolling inside the expanded 2D Floating Knowledge Island without overflowing 360x792dp.',
          ).join(' '),
          entities: const <String>[
            'KnowledgeFloatingIslandOverlay',
            'SourceAnchor',
            'MobileKnowledgeStore',
          ],
          topicTags: const <String>['layout', 'mobile-ui'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'a1',
            ),
          ],
        );
        expect(longCardRes.ok, isTrue);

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
        expect(tester.takeException(), isNull);

        // Open real modal showKnowledgeIndexLensSheet, then raise 260dp
        // keyboard (as happens when focusing the lens search input) -> 0 overflow!
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-index-lens')),
          findsOneWidget,
        );

        // Tear off via button -> floats card over ChatScreen, then expand.
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-lens-float-btn-kcard-s3-long')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final islandFinder = find.byKey(
          const ValueKey<String>('kb-floating-island-kcard-s3-long'),
        );
        expect(islandFinder, findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('kb-floating-toggle-kcard-s3-long')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Now raise 260dp soft keyboard over ChatScreen with expanded Floating
        // Knowledge Island -> strictly <= 228.0dp tall & clamped above keyboard!
        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
            viewInsets: const EdgeInsets.only(bottom: 260),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final islandRect = tester.getRect(islandFinder);
        expect(islandRect.height, lessThanOrEqualTo(228.5));
        expect(islandRect.bottom, lessThanOrEqualTo(792.0 - 260.0));

        // Open real modal showKnowledgeCardSheet from floating island while
        // 260dp keyboard inset is active -> zero overflow!
        await tester.tap(
          find.byKey(
            const ValueKey<String>('kb-floating-inspect-kcard-s3-long'),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-card-sheet-scroll')),
          findsOneWidget,
        );
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('knowledge-card-sheet-scroll')),
          ),
        ).pop();
        await tester.pumpAndSettle();

        // Also verify real modal showKnowledgeIndexLensSheet under 260dp
        // keyboard inset on 360x792dp -> zero overflow!
        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Center(
                child: Builder(
                  builder: (ctx) => ElevatedButton(
                    onPressed: () => showKnowledgeIndexLensSheet(
                      ctx,
                      knowledgeService: rig.knowledge,
                      callerFolderId: '',
                    ),
                    child: const Text('Open Modal Lens'),
                  ),
                ),
              ),
            ),
            viewInsets: const EdgeInsets.only(bottom: 260),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open Modal Lens'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-index-lens')),
          findsOneWidget,
        );
      },
    );
  });
}
