import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_home_filter_bar.dart';
import 'package:polyglot_mobile/ui/knowledge/session_curation_pill.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/widgets/aerospace_controls.dart';
import 'package:polyglot_mobile/ui/widgets/chat_floating_header.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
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

void main() {
  group('ADR 0016 N6 · Mobile Sky Islands Knowledge UI (360x792dp Gate)', () {
    testWidgets(
      'Home switches Recent/Dynamic Time <-> Topic Folders, renders digest & pin badge, creates folder, and folds alias filters with zero overflow & zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final now = DateTime.now();
        final clockMs = now.millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => clockMs);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        // Seed two folders (isolated + personalMesh), canonical tag + alias,
        // and session overlays with 1-line digest + userPinned.
        await rig.knowledge.upsertFolder(
          folderId: 'fld-work-infra',
          name: 'Cluster Ops',
          scope: FolderScope.isolated,
          radarEligible: false,
          anchorTags: const <String>['kubernetes'],
          userPinned: true,
        );
        await rig.knowledge.upsertFolder(
          folderId: 'fld-tennis',
          name: 'Tennis Notes',
          scope: FolderScope.personalMesh,
          radarEligible: true,
          anchorTags: const <String>['tennis'],
        );
        // Add synonym alias k8s -> tag-kubernetes directly into catalog.
        rig.knowledge.store.upsertAlias(
          TagAlias(
            aliasNormalized: 'k8s',
            canonicalTagId: 'tag-kubernetes',
            createdAtMs: clockMs,
            reason: 'synonym_seed',
          ),
        );
        await rig.knowledge.fileSession(
          sessionId: 'sess-today',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-work-infra',
          tags: const <String>['kubernetes'],
          digestSummary: 'Resolved ingress timeout by tuning keep-alive.',
          userPinned: true,
        );
        await rig.knowledge.fileSession(
          sessionId: 'sess-week',
          sourceNodeId: 'node-desktop-1',
          folderId: 'fld-tennis',
          tags: const <String>['tennis'],
          digestSummary: 'Ball toss height drill for consistent first serve.',
        );

        rig.controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-today',
                nodeId: kLocalPhoneNodeId,
                title: 'Ingress Timeout Investigation',
                agentId: 'demo-acp',
                status: 'idle',
                updatedAt: now.subtract(const Duration(minutes: 20)),
              ),
              HubRemoteSession(
                id: 'sess-earlier-inbox',
                nodeId: kLocalPhoneNodeId,
                title: 'Old Unfiled Scratch Chat',
                agentId: 'demo-acp',
                status: 'idle',
                updatedAt: now.subtract(const Duration(days: 45)),
              ),
            ],
          ),
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            arch: 'x86_64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-week',
                nodeId: 'node-desktop-1',
                title: 'Serve Practice Review',
                agentId: 'demo-acp',
                status: 'idle',
                updatedAt: now.subtract(const Duration(days: 3)),
              ),
            ],
          ),
        ]);

        await tester.pumpWidget(
          _wrapNarrowApp(NodesSessionsScreen(controller: rig.controller)),
        );
        // pumpAndSettle proves zero continuous idle tickers/animations.
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Filter bar stays strictly inside 360dp viewport width.
        expect(find.byType(KnowledgeHomeFilterBar), findsOneWidget);
        final filterBarRect = tester.getRect(
          find.byKey(const ValueKey<String>('knowledge-home-filter-bar')),
        );
        expect(filterBarRect.left, greaterThanOrEqualTo(0.0));
        expect(filterBarRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));

        // 1-line digestSummary and subtle userPinned badge render on feed rows
        // without injecting SkyIslandSurface into editorial rows.
        expect(
          find.text('Resolved ingress timeout by tuning keep-alive.'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-row-knowledge-pin-sess-today')),
          findsOneWidget,
        );
        final editorialRow = find.byKey(
          const ValueKey<String>(
            'home-session-row-$kLocalPhoneNodeId-sess-today',
          ),
        );
        expect(
          find.descendant(
            of: editorialRow,
            matching: find.byType(SkyIslandSurface),
          ),
          findsNothing,
        );

        // Zero raw internal IDs leak into visible text.
        expect(find.textContaining('tag-kubernetes'), findsNothing);
        expect(find.textContaining('__inbox__'), findsNothing);
        expect(find.textContaining('fld-work-infra'), findsNothing);

        // Dynamic Time filter: Today hides 3-day-old & 45-day-old sessions.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-time-chip-today')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Ingress Timeout Investigation'), findsOneWidget);
        expect(find.text('Serve Practice Review'), findsNothing);
        expect(find.text('Old Unfiled Scratch Chat'), findsNothing);

        // Reset back to All time.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-time-chip-all')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Old Unfiled Scratch Chat'), findsOneWidget);

        // Switch Recent -> Topics view.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-view-topics')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Verify isolated vs personalMesh policy indicators exist on folder chips.
        expect(
          find.byKey(
            const ValueKey<String>(
              'knowledge-folder-policy-fld-work-infra-isolated',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>(
              'knowledge-folder-policy-fld-tennis-personalMesh',
            ),
          ),
          findsOneWidget,
        );

        // Filter to Inbox -> only unfiled session remains.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-folder-chip-inbox')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Old Unfiled Scratch Chat'), findsOneWidget);
        expect(find.text('Ingress Timeout Investigation'), findsNothing);
        expect(find.text('Serve Practice Review'), findsNothing);

        // Filter to Cluster Ops folder -> only filed session remains.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('knowledge-folder-chip-fld-work-infra'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Ingress Timeout Investigation'), findsOneWidget);
        expect(find.text('Old Unfiled Scratch Chat'), findsNothing);

        // Switch back to All folders, then filter by alias "k8s" -> folds to
        // canonical "#kubernetes" and matches only the kubernetes session.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-folder-chip-all')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey<String>('knowledge-tag-alias-input-toggle'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('knowledge-tag-alias-input')),
          'k8s',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-tag-alias-apply-btn')),
        );
        await tester.pumpAndSettle();
        expect(find.text('#kubernetes ×'), findsOneWidget);
        expect(find.text('Ingress Timeout Investigation'), findsOneWidget);
        expect(find.text('Serve Practice Review'), findsNothing);

        // Clear tag filter, then create a new Topic Folder via sheet.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-tag-chip-tag-kubernetes')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-new-folder-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.enterText(
          find.byKey(const ValueKey<String>('knowledge-folder-name-input')),
          'Coffee Lab',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('knowledge-folder-save-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-folder-save-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          rig.knowledge
              .listFolders()
              .any((f) => f.name == 'Coffee Lab'),
          isTrue,
        );
      },
    );

    testWidgets(
      'ChatScreen SessionCurationPill files session, toggles userPinned, folds alias tags, saves digest, shows offline outbox badge, and injects zero chat bubbles on 360x792',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final clockMs = DateTime.now().millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(
          bridge: bridge,
          clockMs: () => clockMs,
          isRoomMode: true,
        );
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await rig.knowledge.upsertFolder(
          folderId: 'fld-architecture',
          name: 'Architecture',
          scope: FolderScope.isolated,
        );
        rig.knowledge.store.upsertAlias(
          TagAlias(
            aliasNormalized: 'k8s',
            canonicalTagId: 'tag-kubernetes',
            createdAtMs: clockMs,
          ),
        );

        const sid = 'sess-curation-chat';
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            title: 'ADR 0016 Mobile Review',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Verify non-chat curation pill.'),
              wireAssistantEntry(
                id: 'a1',
                text: 'Transcript remains clean with zero synthetic filing bubbles.',
              ),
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
        expect(tester.takeException(), isNull);

        final initialTranscriptCards =
            find.byType(TranscriptEntryCard).evaluate().length;
        expect(initialTranscriptCards, 2);

        // Curation pill renders cleanly within 360x792 bounds and does not
        // collide with ChatFloatingHeader or SkyIslandSoloComposer.
        expect(find.byType(SessionCurationPill), findsOneWidget);
        final pillFinder = find.byKey(
          const ValueKey<String>('session-curation-pill-$sid'),
        );
        expect(pillFinder, findsOneWidget);
        final pillRect = tester.getRect(pillFinder);
        final headerRect = tester.getRect(find.byType(ChatFloatingHeader));
        final composerRect = tester.getRect(find.byType(SkyIslandSoloComposer));
        expect(pillRect.left, greaterThanOrEqualTo(0.0));
        expect(pillRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(pillRect.top, greaterThanOrEqualTo(headerRect.bottom - 12.0));
        expect(pillRect.bottom, lessThan(composerRect.top));

        // Tap pill to open Session Curation Sheet.
        await tester.tap(pillFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Select Architecture folder, toggle userPinned, add alias tag "k8s",
        // and write 1-line digestSummary.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('curation-sheet-folder-fld-architecture'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('curation-sheet-pin-toggle')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey<String>('curation-sheet-tag-input')),
          'k8s',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('curation-sheet-tag-add-btn')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('curation-sheet-alias-note')),
          findsOneWidget,
        );
        expect(find.text('#kubernetes'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey<String>('curation-sheet-digest-input')),
          'Verified compact non-chat curation pill on narrow phone viewport.',
        );
        await tester.pumpAndSettle();

        // Scroll Save button into view and save.
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('curation-sheet-save-btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('curation-sheet-save-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Verify persisted overlay & offline outbox badge on pill.
        final overlay = rig.knowledge.findOverlayForSessionId(
          sid,
          preferredNodeId: kLocalPhoneNodeId,
        );
        expect(overlay, isNotNull);
        expect(overlay!.folderId, 'fld-architecture');
        expect(overlay.userPinned, isTrue);
        expect(overlay.topicTags, contains('tag-kubernetes'));
        expect(
          overlay.digestSummary,
          'Verified compact non-chat curation pill on narrow phone viewport.',
        );

        expect(find.text('Architecture'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('curation-pill-pin-icon')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('curation-pill-outbox-badge')),
          findsOneWidget,
        );

        // Hard guardrail: zero synthetic chat bubbles injected into transcript.
        expect(
          find.byType(TranscriptEntryCard).evaluate().length,
          initialTranscriptCards,
        );
      },
    );

    testWidgets(
      'Compaction sheet executes dryRun preview, applies autoWithUndo compaction, and reverts cleanly via 1-tap Undo on 360x792',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final now = DateTime.now();
        final nowMs = now.millisecondsSinceEpoch;
        final oldMs = now
            .subtract(const Duration(days: 45))
            .millisecondsSinceEpoch;
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge, clockMs: () => nowMs);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        // Seed 1 cold single-use orphan tag (>30d old) and 4 unfiled Inbox
        // sessions sharing "gardening" so compaction proposes both pruning
        // the orphan tag and promoting "Gardening" into a TopicFolder.
        rig.knowledge.store.replaceFromSnapshot(
          KnowledgeSnapshot(
            rev: 1,
            authorityNodeId: 'node-desktop-1',
            tags: <TagEntry>[
              TagEntry(
                id: 'tag-stale-note',
                canonicalName: 'stale-note',
                usageCount: 1,
                lastUsedAtMs: oldMs,
                status: TagStatus.active,
              ),
              TagEntry(
                id: 'tag-gardening',
                canonicalName: 'gardening',
                usageCount: 4,
                lastUsedAtMs: nowMs,
                status: TagStatus.active,
              ),
            ],
            overlays: <SessionOverlay>[
              for (var i = 1; i <= 4; i++)
                SessionOverlay(
                  anchor: SourceAnchor(
                    nodeId: kLocalPhoneNodeId,
                    sessionId: 'sess-garden-$i',
                  ),
                  topicTags: const <String>['tag-gardening'],
                  updatedAtMs: nowMs,
                ),
            ],
            generatedAtMs: nowMs,
          ),
        );

        rig.controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: <HubRemoteSession>[
              for (var i = 1; i <= 4; i++)
                HubRemoteSession(
                  id: 'sess-garden-$i',
                  nodeId: kLocalPhoneNodeId,
                  title: 'Garden Session $i',
                  agentId: 'demo-acp',
                  status: 'idle',
                  updatedAt: now.subtract(Duration(hours: i)),
                ),
            ],
          ),
        ]);

        await tester.pumpWidget(
          _wrapNarrowApp(NodesSessionsScreen(controller: rig.controller)),
        );
        await tester.pumpAndSettle();

        // Switch to Topics bar -> tap Tidy button to open Compaction sheet.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-view-topics')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-compact-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 1. Dry Run preview inspects proposals without mutating state.
        await tester.tap(
          find.byKey(const ValueKey<String>('compaction-dry-run-btn')),
        );
        await tester.pumpAndSettle();
        final previewCard = find.byKey(
          const ValueKey<String>('compaction-preview-card'),
        );
        expect(
          find.descendant(
            of: previewCard,
            matching: find.textContaining('#stale-note'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: previewCard,
            matching: find.textContaining('Gardening'),
          ),
          findsOneWidget,
        );
        // Zero raw internal tag- prefix leaked.
        expect(find.textContaining('tag-stale-note'), findsNothing);
        // State is still unmutated after dryRun.
        expect(
          rig.knowledge.store.getTag('tag-stale-note')?.status,
          TagStatus.active,
        );
        expect(rig.knowledge.listFolders(), isEmpty);

        // 2. Apply compaction (autoWithUndo).
        await tester.tap(
          find.byKey(const ValueKey<String>('compaction-apply-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(
          rig.knowledge.store.getTag('tag-stale-note')?.status,
          TagStatus.pruned,
        );
        expect(
          rig.knowledge.listFolders().any((f) => f.name == 'Gardening'),
          isTrue,
        );
        expect(find.text('Taxonomy Compaction'), findsOneWidget);

        // 3. 1-tap Undo reverts compaction cleanly.
        final undoBtn = find.widgetWithText(OutlinedButton, 'Undo').first;
        await tester.ensureVisible(undoBtn);
        await tester.tap(undoBtn);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(
          rig.knowledge.store.getTag('tag-stale-note')?.status,
          TagStatus.active,
        );
        expect(
          rig.knowledge.listFolders().any((f) => f.name == 'Gardening'),
          isFalse,
        );
      },
    );

    testWidgets(
      'R5 & Watch 1: SessionCurationSheet preserves Hub device anchor without duplicating overlays, fits under keyboard insets, and AerospacePillOption works in unbounded horizontal Row',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final clockMs = DateTime.now().millisecondsSinceEpoch;
        final store = MobileKnowledgeStore(clock: () => clockMs);
        final knowledge = MobileKnowledgeService(
          store: store,
          localHubDeviceIdProvider: () => 'dev-phone-1',
          clock: () => clockMs,
        );
        addTearDown(knowledge.dispose);

        await knowledge.upsertFolder(
          folderId: 'fld-long',
          name: 'Very Long Cross-Node Architecture Topic Folder Name',
          scope: FolderScope.personalMesh,
        );
        // Existing overlay synced from Primary using the phone's Hub deviceId.
        await knowledge.fileSession(
          sessionId: 'sess-hub-anchor',
          sourceNodeId: 'dev-phone-1',
          folderId: 'fld-long',
          digestSummary: 'Initial Primary digest.',
        );
        expect(knowledge.listOverlays().length, 1);

        // Render SessionCurationSheet under keyboard insets on 360x792.
        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Column(
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        AerospacePillOption(
                          label: 'Unbounded Horizontal Pill',
                          selected: true,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                  Builder(
                    builder: (ctx) => FilledButton(
                      key: const ValueKey<String>('open-r5-sheet-btn'),
                      onPressed: () => showSessionCurationSheet(
                        ctx,
                        knowledgeService: knowledge,
                        nodeId: kLocalPhoneNodeId,
                        sessionId: 'sess-hub-anchor',
                        sessionTitle: 'Hub Anchor Session',
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ],
              ),
            ),
            viewInsets: const EdgeInsets.only(bottom: 260),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const ValueKey<String>('open-r5-sheet-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.enterText(
          find.byKey(const ValueKey<String>('curation-sheet-digest-input')),
          'Updated digest without duplicating anchor.',
        );
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('curation-sheet-save-btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('curation-sheet-save-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Must update dev-phone-1::sess-hub-anchor in place — zero duplicate twin!
        expect(knowledge.listOverlays().length, 1);
        final updated = knowledge.getOverlay('dev-phone-1', 'sess-hub-anchor');
        expect(updated, isNotNull);
        expect(
          updated!.digestSummary,
          'Updated digest without duplicating anchor.',
        );
        expect(knowledge.getOverlay(kLocalPhoneNodeId, 'sess-hub-anchor'), isNull);
      },
    );
  });
}
