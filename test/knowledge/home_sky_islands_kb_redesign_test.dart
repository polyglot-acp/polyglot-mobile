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
import 'package:polyglot_mobile/ui/home/home_session_feed_rows.dart';
import 'package:polyglot_mobile/ui/knowledge/floating_tag_island.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_arc_dial.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/wire_fixtures.dart';

const List<String> _kBannedJargonTerms = <String>[
  'Knowledge Index Lens',
  'Atomic',
  'Auto-MOC',
  'Crystallize KB',
  'Verbatim Entities',
  'Canonical Tags',
  'Source Anchors',
];

Widget _wrapNarrowHome(
  PdaController controller, {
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          disableAnimations: disableAnimations,
        ),
        child: child!,
      ),
      home: NodesSessionsScreen(controller: controller),
    ),
  );
}

Future<({PdaController controller, MobileKnowledgeService knowledge})>
_seedRedesignRig({
  required FakeVoiceAudioBridge bridge,
  bool isRoomMode = false,
}) async {
  final now = DateTime.now();
  final clockMs = now.millisecondsSinceEpoch;
  final store = MobileKnowledgeStore(clock: () => clockMs);
  final knowledge = MobileKnowledgeService(
    store: store,
    clock: () => clockMs,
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

  // Seed logical folders (personalMesh + isolated).
  await knowledge.upsertFolder(
    folderId: 'fld-infra',
    name: 'Cloud Ops',
    scope: FolderScope.personalMesh,
    radarEligible: true,
    anchorTags: const <String>['kubernetes', 'infra'],
  );
  await knowledge.upsertFolder(
    folderId: 'fld-hobby',
    name: 'Astronomy',
    scope: FolderScope.personalMesh,
    radarEligible: true,
    anchorTags: const <String>['optics'],
  );

  // Seed alias k8s -> tag-kubernetes.
  knowledge.store.upsertAlias(
    TagAlias(
      aliasNormalized: 'k8s',
      canonicalTagId: 'tag-kubernetes',
      createdAtMs: clockMs,
      reason: 'synonym_seed',
    ),
  );

  // File sessions with overlapping tags for AND intersection checks.
  await knowledge.fileSession(
    sessionId: 'sess-k8s-infra',
    sourceNodeId: kLocalPhoneNodeId,
    folderId: 'fld-infra',
    tags: const <String>['kubernetes', 'infra'],
    digestSummary: 'Tuned ingress keep-alive and HPA metrics.',
  );
  await knowledge.fileSession(
    sessionId: 'sess-k8s-only',
    sourceNodeId: kLocalPhoneNodeId,
    folderId: 'fld-infra',
    tags: const <String>['kubernetes'],
    digestSummary: 'Pod scheduling affinity checklist.',
  );
  await knowledge.fileSession(
    sessionId: 'sess-astro',
    sourceNodeId: kLocalPhoneNodeId,
    folderId: 'fld-hobby',
    tags: const <String>['optics'],
    digestSummary: 'Collimation guide for wide-field refractor.',
  );

  // Seed Knowledge Cards (atomic + overview/MOC) including raw Markdown syntax
  // to verify Home strips Markdown cleanly.
  final k8sInfraRes = await knowledge.crystallizeCard(
    cardId: 'card-k8s-infra',
    title: '## Ingress **Keep-Alive** Playbook',
    summary: '- Keep **upstream** idle timeout above `65s`\n- Avoid 502 resets',
    topicTags: const <String>['kubernetes', 'infra'],
    folderId: 'fld-infra',
    anchors: const <SourceAnchor>[
      SourceAnchor(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-k8s-infra',
        entryId: 'entry-1',
      ),
    ],
  );
  expect(k8sInfraRes.ok, isTrue, reason: k8sInfraRes.error);
  final k8sOnlyRes = await knowledge.crystallizeCard(
    cardId: 'card-k8s-only',
    title: 'Pod Affinity Notes',
    summary: 'Prefer zone anti-affinity for stateless API pods.',
    topicTags: const <String>['kubernetes'],
    folderId: 'fld-infra',
    anchors: const <SourceAnchor>[
      SourceAnchor(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-k8s-only',
        entryId: 'entry-2',
      ),
    ],
  );
  expect(k8sOnlyRes.ok, isTrue, reason: k8sOnlyRes.error);
  final astroLeafRes = await knowledge.crystallizeCard(
    cardId: 'card-astro-leaf',
    title: 'Wide-Field Refractor Notes',
    summary: 'Check focuser tilt before dark frames.',
    topicTags: const <String>['optics'],
    folderId: 'fld-hobby',
    anchors: const <SourceAnchor>[
      SourceAnchor(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-astro',
        entryId: 'entry-3',
      ),
    ],
  );
  expect(astroLeafRes.ok, isTrue, reason: astroLeafRes.error);
  final astroMocRes = await knowledge.crystallizeCard(
    cardId: 'moc-astro-overview',
    title: 'Star Field Optics Map',
    summary:
        '- Consolidated calibration notes across night sessions [#card-astro-leaf].',
    topicTags: const <String>['optics'],
    folderId: 'fld-hobby',
    kind: KnowledgeCardKind.moc,
    anchors: const <SourceAnchor>[
      SourceAnchor(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-astro',
        entryId: 'entry-3',
      ),
    ],
  );
  expect(astroMocRes.ok, isTrue, reason: astroMocRes.error);

  controller.setNodesForTesting(<HubNodeInfo>[
    HubNodeInfo(
      nodeId: kLocalPhoneNodeId,
      name: kLocalPhoneNodeName,
      kind: 'local',
      platform: 'android',
      arch: 'aarch64',
      online: true,
      agents: const <HubRemoteAgent>[
        HubRemoteAgent(
          id: 'demo-acp',
          name: 'Demo ACP',
          installed: true,
          authStatus: 'signed_in',
        ),
      ],
      sessions: <HubRemoteSession>[
        HubRemoteSession(
          id: 'sess-k8s-infra',
          nodeId: kLocalPhoneNodeId,
          title: 'Ingress Timeout Fix',
          agentId: 'demo-acp',
          status: 'idle',
          updatedAt: now.subtract(const Duration(minutes: 10)),
        ),
        HubRemoteSession(
          id: 'sess-k8s-only',
          nodeId: kLocalPhoneNodeId,
          title: 'Scheduler Affinity Review',
          agentId: 'demo-acp',
          status: 'idle',
          updatedAt: now.subtract(const Duration(hours: 2)),
        ),
        HubRemoteSession(
          id: 'sess-astro',
          nodeId: kLocalPhoneNodeId,
          title: 'Refractor Collimation',
          agentId: 'demo-acp',
          status: 'idle',
          updatedAt: now.subtract(const Duration(days: 1)),
        ),
      ],
    ),
  ]);

  return (controller: controller, knowledge: knowledge);
}

void _expectNoBannedJargonVisible() {
  for (final term in _kBannedJargonTerms) {
    expect(
      find.textContaining(term),
      findsNothing,
      reason: 'Banned internal jargon "$term" leaked into Home UI.',
    );
  }
}

void main() {
  group('Track C · Home De-Materialization, Peer Worlds & Floating Tag Islands (360x792dp)', () {
    testWidgets(
      'Eliminates Material 3 chip clutter, swipes Sessions ⇄ Knowledge cleanly, strips Markdown, and preserves zero banned jargon & zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _seedRedesignRig(bridge: bridge);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await tester.pumpWidget(_wrapNarrowHome(rig.controller));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Zero Material 3 clutter rows or legacy floating KB overlay on Home.
        expect(find.byType(FilterChip), findsNothing);
        expect(find.byType(SegmentedButton<Object?>), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('knowledge-home-filter-bar')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('knowledge-view-recent')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('knowledge-view-topics')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('knowledge-folder-chip-strip')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('knowledge-tag-chip-strip')),
          findsNothing,
        );
        _expectNoBannedJargonVisible();

        // Top pill starts in Sessions world ("Polyglot").
        final dialFinder = find.byKey(
          const ValueKey<String>('home-top-arc-dial'),
        );
        expect(dialFinder, findsOneWidget);
        expect(
          find.descendant(of: dialFinder, matching: find.text('Polyglot')),
          findsOneWidget,
        );
        expect(find.text('Ingress Timeout Fix'), findsOneWidget);

        // Horizontal swipe left across Home list switches smoothly to Knowledge world.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-world-pager')),
          const Offset(-280, 0),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Top pill morphs to "Knowledge" and Knowledge cards render cleanly.
        expect(
          find.descendant(of: dialFinder, matching: find.text('Knowledge')),
          findsOneWidget,
        );
        expect(find.text('Ingress Keep-Alive Playbook'), findsOneWidget);
        expect(
          find.text('Keep upstream idle timeout above 65s Avoid 502 resets'),
          findsOneWidget,
        );
        expect(find.textContaining('##'), findsNothing);
        expect(find.textContaining('**'), findsNothing);

        // Overview (MOC) card uses ONLY a subtle gold star (no "Auto-MOC" / "Atomic" labels).
        expect(
          find.byKey(const ValueKey<String>('home-kb-moc-star-moc-astro-overview')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-kb-moc-star-card-k8s-infra')),
          findsNothing,
        );
        _expectNoBannedJargonVisible();

        // Tapping a Knowledge Card opens KnowledgeCardSheet cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-kb-card-row-card-k8s-infra')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-card-sheet-scroll')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-title')),
          findsOneWidget,
        );
        // Dismiss sheet via Navigator.pop.
        Navigator.of(
          tester.element(find.byKey(const ValueKey<String>('home-world-pager'))),
        ).pop();
        await tester.pumpAndSettle();

        // Horizontal swipe right returns cleanly to Sessions world.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-world-pager')),
          const Offset(280, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: dialFinder, matching: find.text('Polyglot')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Top pill preserves 360° pull mode toggle AND opens Settings Constellation with spatial Folder cluster filtering both worlds',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _seedRedesignRig(bridge: bridge);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await tester.pumpWidget(_wrapNarrowHome(rig.controller));
        await tester.pumpAndSettle();

        final dialHub = find.byKey(
          const ValueKey<String>('sky-top-arc-dial-hub'),
        );
        final dialFinder = find.byKey(
          const ValueKey<String>('home-top-arc-dial'),
        );
        expect(rig.controller.isRoomMode, isFalse);

        // 1. Stage-1 drag on top pill toggles Studio -> Room (360° pull preserved).
        final arcGesture = await tester.startGesture(tester.getCenter(dialHub));
        await arcGesture.moveBy(const Offset(56, 0));
        await tester.pump(const Duration(milliseconds: 24));
        await arcGesture.up();
        await tester.pumpAndSettle();
        expect(rig.controller.isRoomMode, isTrue);

        // 2. Tap top pill opens HomeSettingsConstellationOverlay with Folder cluster.
        await tester.tap(dialHub);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('home-settings-constellation-overlay')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-settings-folder-fission')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-settings-new-folder-island')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-settings-organize-island')),
          findsOneWidget,
        );
        _expectNoBannedJargonVisible();

        // 3. Select "CLOUD OPS" folder inside FOLDER fission choice.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-folder-fission')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('CLOUD OPS'));
        await tester.pumpAndSettle();

        // Close Settings Constellation by tapping scrim.
        await tester.tapAt(const Offset(12, 700));
        await tester.pumpAndSettle();

        // Top pill morphs to "Cloud Ops" and Sessions list filters to Cloud Ops only.
        expect(
          find.descendant(of: dialFinder, matching: find.text('Cloud Ops')),
          findsOneWidget,
        );
        expect(find.text('Ingress Timeout Fix'), findsOneWidget);
        expect(find.text('Refractor Collimation'), findsNothing);

        // Swipe to Knowledge world -> top pill morphs to "Cloud Ops · Knowledge"
        // and filters Knowledge cards to Cloud Ops only!
        await tester.drag(
          find.byKey(const ValueKey<String>('home-world-pager')),
          const Offset(-280, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: dialFinder,
            matching: find.text('Cloud Ops · Knowledge'),
          ),
          findsOneWidget,
        );
        expect(find.text('Ingress Keep-Alive Playbook'), findsOneWidget);
        expect(find.text('Star Field Optics Map'), findsNothing);
      },
    );

    testWidgets(
      'Symmetrical ~200ms long-press lift-off peels BOTH Sessions and Knowledge onto _workspaceStage while fast horizontal swipe switches pages without misfiring peel',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _seedRedesignRig(bridge: bridge);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await tester.pumpWidget(_wrapNarrowHome(rig.controller));
        await tester.pumpAndSettle();

        final sessionRow = find.byKey(
          const ValueKey<String>(
            'home-session-row-$kLocalPhoneNodeId-sess-k8s-infra',
          ),
        );
        expect(sessionRow, findsOneWidget);

        // 1. Immediate horizontal drag directly on a Session row WITHOUT 200ms
        // hold switches to Knowledge world instead of peeling!
        await tester.drag(sessionRow, const Offset(-260, 0));
        await tester.pumpAndSettle();

        final dialFinder = find.byKey(
          const ValueKey<String>('home-top-arc-dial'),
        );
        expect(
          find.descendant(of: dialFinder, matching: find.text('Knowledge')),
          findsOneWidget,
        );
        expect(rig.controller.singularityWorkspace.isEmpty, isTrue);
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-peeled-badge-$kLocalPhoneNodeId::sess-k8s-infra::session_ref',
            ),
          ),
          findsNothing,
        );

        // 2. On Knowledge world, hold a Knowledge Card for ~220ms -> lifts up,
        // then drag into bottom-right Black Hole -> spawns native WorkspaceCardKind.knowledge!
        final kbRow = find.byKey(
          const ValueKey<String>('home-kb-card-row-card-k8s-infra'),
        );
        expect(kbRow, findsOneWidget);
        final blackHoleCenter = tester.getCenter(
          find.byType(SingularityMassSlot),
        );

        final kbPeel = await tester.startGesture(tester.getCenter(kbRow));
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          find.byKey(const ValueKey<String>('home-peel-lifted-kb::card-k8s-infra')),
          findsOneWidget,
        );
        await kbPeel.moveBy(const Offset(24, 10));
        await tester.pump(const Duration(milliseconds: 16));
        await kbPeel.moveTo(blackHoleCenter);
        await tester.pump(const Duration(milliseconds: 24));
        await kbPeel.up();
        await tester.pumpAndSettle();

        expect(rig.controller.singularityWorkspace.totalCardCount, 1);
        final stashedKb = rig.controller.singularityWorkspace.collected.first.head;
        expect(stashedKb.isKnowledgeCard, isTrue);
        expect(stashedKb.knowledgeCardId, 'card-k8s-infra');
        expect(
          find.byKey(const ValueKey<String>('home-peeled-badge-kb::card-k8s-infra')),
          findsOneWidget,
        );

        // 3. Fast swipe right on Knowledge world returns to Sessions without misfiring peel.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-world-pager')),
          const Offset(280, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: dialFinder, matching: find.text('Polyglot')),
          findsOneWidget,
        );

        // 4. On Sessions world, hold a Session row for ~220ms -> lifts up,
        // then drag -> peels cleanly onto _workspaceStage!
        final sessionPeel = await tester.startGesture(
          tester.getCenter(sessionRow),
        );
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-peel-lifted-$kLocalPhoneNodeId::sess-k8s-infra::session_ref',
            ),
          ),
          findsOneWidget,
        );
        await sessionPeel.moveBy(const Offset(26, 8));
        await tester.pump(const Duration(milliseconds: 16));
        await sessionPeel.moveTo(const Offset(180, 320));
        await tester.pump(const Duration(milliseconds: 24));
        await sessionPeel.up();
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const ValueKey<String>(
              'home-peeled-badge-$kLocalPhoneNodeId::sess-k8s-infra::session_ref',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Omnibar tag selection spawns Floating Tag Island, magnetically fuses 2 tags for AND filtering across both worlds, splits 1 tag on tap, and flings off-edge to dismiss cleanly',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _seedRedesignRig(bridge: bridge);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await tester.pumpWidget(_wrapNarrowHome(rig.controller));
        await tester.pumpAndSettle();

        // 1. Focus Omnibar and type alias "#k8s" -> suggests "#kubernetes".
        final omnibarField = find.byKey(
          const ValueKey<String>('home-omnibar-text-field'),
        );
        await tester.tap(omnibarField);
        await tester.pumpAndSettle();
        await tester.enterText(omnibarField, '#k8s');
        await tester.pumpAndSettle();

        final k8sSuggestion = find.byKey(
          const ValueKey<String>('home-omnibar-tag-suggestion-tag-kubernetes'),
        );
        expect(k8sSuggestion, findsOneWidget);

        // Tap "#kubernetes" -> spawns single FloatingTagIsland and clears "#k8s".
        await tester.tap(k8sSuggestion);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(
          find.byKey(const ValueKey<String>('floating-tag-island-single')),
          findsOneWidget,
        );
        expect(find.text('#kubernetes'), findsOneWidget);
        // Both kubernetes sessions visible; optics session hidden.
        expect(find.text('Ingress Timeout Fix'), findsOneWidget);
        expect(find.text('Scheduler Affinity Review'), findsOneWidget);
        expect(find.text('Refractor Collimation'), findsNothing);

        // Verify FloatingTagIsland does NOT occlude the first visible session row!
        final islandRect = tester.getRect(
          find.byKey(const ValueKey<String>('floating-tag-island')),
        );
        final firstRowRect = tester.getRect(
          find.byKey(
            const ValueKey<String>(
              'home-session-row-$kLocalPhoneNodeId-sess-k8s-infra',
            ),
          ),
        );
        expect(firstRowRect.top, greaterThanOrEqualTo(islandRect.bottom - 1.0));

        // 2. Select a second tag "#infra" -> magnetically fuses into compound AND island!
        final infraSuggestion = find.byKey(
          const ValueKey<String>('home-omnibar-tag-suggestion-tag-infra'),
        );
        expect(infraSuggestion, findsOneWidget);
        await tester.tap(infraSuggestion);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('floating-tag-island-compound')),
          findsOneWidget,
        );
        final tagIslandState = tester.state<FloatingTagIslandState>(
          find.byType(FloatingTagIsland),
        );
        expect(tagIslandState.isTickerActiveForTesting, isFalse);
        expect(find.text('∩'), findsOneWidget);
        // Strict AND intersection on Sessions: only sess-k8s-infra has BOTH tags.
        expect(find.text('Ingress Timeout Fix'), findsOneWidget);
        expect(find.text('Scheduler Affinity Review'), findsNothing);

        // Swipe to Knowledge world -> strict AND intersection applies there too!
        await tester.drag(
          find.byKey(const ValueKey<String>('home-world-pager')),
          const Offset(-280, 0),
        );
        await tester.pumpAndSettle();
        expect(find.text('Ingress Keep-Alive Playbook'), findsOneWidget);
        expect(find.text('Pod Affinity Notes'), findsNothing);
        expect(find.text('Star Field Optics Map'), findsNothing);

        // 3. Tap individual "#infra" pill inside compound island -> splits/removes "#infra"!
        await tester.tap(
          find.byKey(const ValueKey<String>('floating-tag-pill-tag-infra')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('floating-tag-island-single')),
          findsOneWidget,
        );
        expect(find.text('Ingress Keep-Alive Playbook'), findsOneWidget);
        expect(find.text('Pod Affinity Notes'), findsOneWidget);
        expect(find.text('Star Field Optics Map'), findsNothing);

        // 4. Fling FloatingTagIsland off-edge -> dismisses entire tag filter cleanly!
        await tester.fling(
          find.byKey(const ValueKey<String>('floating-tag-island')),
          const Offset(180, 0),
          900,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(
          find.byKey(const ValueKey<String>('floating-tag-island')),
          findsNothing,
        );
        // All Knowledge cards restored.
        expect(find.text('Star Field Optics Map'), findsOneWidget);

        // Verify zero idle tickers on SkyIslandTopArcDial at rest.
        final dialState = tester.state<SkyIslandTopArcDialState>(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        expect(dialState.isTickerActiveForTesting, isFalse);
      },
    );

    testWidgets(
      'R5: Unmounting HomePeelableSessionWrapper while lifted defers unlock cleanly with zero widget-tree-locked exception',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final liftLock = ValueNotifier<bool>(false);
        final showRow = ValueNotifier<bool>(true);
        addTearDown(() {
          liftLock.dispose();
          showRow.dispose();
        });

        const item = WorkspaceCardItem(
          id: 'peel-unmount-card',
          nodeId: 'n1',
          sessionId: 's1',
          sessionTitle: 'Unmount While Lifted',
          entryId: '__session__',
          role: 'session',
          kind: WorkspaceCardKind.session,
          title: 'Unmount While Lifted',
          preview: 'Should dispose cleanly while lifted.',
          fullText: 'Should dispose cleanly while lifted.',
        );

        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'supernova',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'supernova',
              ),
              home: Scaffold(
                body: ValueListenableBuilder<bool>(
                  valueListenable: liftLock,
                  builder: (context, locked, _) => ValueListenableBuilder<bool>(
                    valueListenable: showRow,
                    builder: (context, visible, _) {
                      if (!visible) {
                        return Text('Locked: $locked');
                      }
                      return Center(
                        child: HomePeelableSessionWrapper(
                          cardItem: item,
                          surface: PolyglotSurfaceTheme.studio(context.colors),
                          isFloating: false,
                          isInBlackHole: false,
                          onPeelStart: (_, _, _) {},
                          onTapDetached: () {},
                          onLiftStateChanged: (v) => liftLock.value = v,
                          childBuilder: (_, _) => const SizedBox(
                            width: 240,
                            height: 56,
                            child: Text('Lift Target Row'),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hold 220ms to enter lifted state (_lifted == true, liftLock == true).
        final hold = await tester.startGesture(
          tester.getCenter(find.text('Lift Target Row')),
        );
        await tester.pump(const Duration(milliseconds: 240));
        expect(liftLock.value, isTrue);

        // Unmount the row mid-hold -> must NOT throw locked-tree assertion!
        showRow.value = false;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(liftLock.value, isFalse);

        await hold.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
