import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_top_crown.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

Widget _wrapHomeApp({
  required PdaController controller,
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
  double textScale = 1.0,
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
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          viewInsets: viewInsets,
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: NodesSessionsScreen(controller: controller),
    ),
  );
}

Future<
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
>
_createHomeRig({
  String uiMode = PdaSettings.uiModeStudio,
  bool withLocalAgents = true,
  List<HubRemoteProject> localProjects = const <HubRemoteProject>[],
  List<HubRemoteSession> localSessions = const <HubRemoteSession>[],
  List<HubNodeInfo> extraRemoteNodes = const <HubNodeInfo>[],
  bool spatialWorkspaceEnabled = true,
}) async {
  final dir = Directory.systemTemp.createTempSync('sky_home_unification_');
  final voiceFile = File('${dir.path}/voice.m4a')
    ..writeAsBytesSync(List<int>.filled(512, 5));

  final localNode = HubNodeInfo(
    nodeId: kLocalPhoneNodeId,
    name: kLocalPhoneNodeName,
    kind: 'local',
    platform: 'android',
    arch: 'aarch64',
    online: true,
    agents: withLocalAgents
        ? const <HubRemoteAgent>[
            HubRemoteAgent(
              id: 'demo-acp',
              name: 'Demo ACP',
              installed: true,
              authStatus: 'signed_in',
            ),
          ]
        : const <HubRemoteAgent>[],
    projects: localProjects,
    sessions: localSessions,
  );

  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode: localNode,
    defaultSessionId: 'created-sess-99',
  );
  final bridge = FakeVoiceAudioBridge(
    stopRecordingArtifact: VoiceRecordingArtifact(
      localPath: voiceFile.path,
      codec: 'aac',
      mimeType: 'audio/mp4',
      durationMs: 1800,
      byteSize: 512,
      sha256: '1122334455667788',
      waveformPeaks: const <int>[18, 42, 74, 52, 30],
    ),
  );
  final voiceStore = PdaVoiceStore(directoryProvider: () async => dir);
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Pixel Test',
        uiMode: uiMode,
        spatialWorkspaceEnabled: spatialWorkspaceEnabled,
      ),
    ),
    localAcpdService: harness.service,
    voiceStore: voiceStore,
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  if (extraRemoteNodes.isNotEmpty) {
    controller.setNodesForTesting(<HubNodeInfo>[localNode, ...extraRemoteNodes]);
  }
  return (dir: dir, harness: harness, bridge: bridge, controller: controller);
}

void _disposeRig(
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
  rig,
) {
  PaintingBinding.instance.imageCache.clear();
  rig.controller.dispose();
  rig.bridge.dispose();
  rig.harness.dispose();
  if (rig.dir.existsSync()) {
    try {
      rig.dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Ignore transient Windows temp directory lock during cleanup.
    }
  }
}

void main() {
  group('Baton 2 Pillar 2 · Top Crown, Projects, Omnibar & Cross-Page Black Hole', () {
    testWidgets(
      'Top Crown & Home Omnibar share translucent chrome, Studio/Room radii, and Settings Constellation + Projects fail-closed contract',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final now = DateTime.now();
        final rig = await _createHomeRig(
          uiMode: PdaSettings.uiModeStudio,
          localProjects: const <HubRemoteProject>[
            HubRemoteProject(
              id: 'local-proj-1',
              rootPath: '/data/local/workspaces/notes',
              displayName: 'Phone Notes',
            ),
          ],
          localSessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-pinned',
              nodeId: kLocalPhoneNodeId,
              title: 'Pinned Focus Thread',
              agentId: 'demo-acp',
              status: 'idle',
              pinned: true,
              updatedAt: now.subtract(const Duration(minutes: 4)),
            ),
            HubRemoteSession(
              id: 'sess-approval',
              nodeId: kLocalPhoneNodeId,
              title: 'Needs Approval Task',
              agentId: 'demo-acp',
              status: 'needsPermission',
              hasPendingPermission: true,
              updatedAt: now.subtract(const Duration(minutes: 8)),
            ),
            HubRemoteSession(
              id: 'sess-today',
              nodeId: kLocalPhoneNodeId,
              title: 'Calm History Row',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: now.subtract(const Duration(hours: 1)),
            ),
          ],
          extraRemoteNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: 'node-pc',
              name: 'Workstation',
              kind: 'desktop',
              platform: 'windows',
              online: true,
              projects: <HubRemoteProject>[
                HubRemoteProject(
                  id: 'pc-proj-1',
                  rootPath: r'C:\Users\example\Code\polyglot-mobile',
                  displayName: 'polyglot-mobile',
                ),
              ],
            ),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapHomeApp(controller: rig.controller, brightness: Brightness.dark),
        );
        await tester.pumpAndSettle();

        // Zero legacy topbar/search/chip-strip/FAB clutter & zero resting Omnibar buttons.
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('home-new-chat-button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-send-glyph')),
          findsNothing,
        );

        // Top Crown and Home Omnibar both rest at 0.60 dark opacity and Studio chamfered radius.
        final crownSurface = tester.widget<SkyIslandSurface>(
          find.descendant(
            of: find.byType(SkyIslandTopCrown),
            matching: find.byType(SkyIslandSurface),
          ),
        );
        final omnibarSurface = tester.widget<SkyIslandSurface>(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        expect(crownSurface.opacity, SkyIslandTokens.surfaceOpacityCrownDark);
        expect(
          crownSurface.frostedBlurSigma,
          SkyIslandTokens.frostedBlurSigmaChrome,
        );
        expect(omnibarSurface.opacity, SkyIslandTokens.surfaceOpacityCrownDark);
        expect(
          omnibarSurface.frostedBlurSigma,
          SkyIslandTokens.frostedBlurSigmaChrome,
        );
        expect(omnibarSurface.radius, SkyIslandTokens.composerStudioRadius);
        expect(
          find.descendant(
            of: find.byType(SkyIslandTopCrown),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('home-omnibar-island')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );

        // Only Alive sessions (Needs-Approval / Pinned) elevate into SkyIslandSurface; regular history stays frameless.
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-alive-island-$kLocalPhoneNodeId-sess-approval',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-alive-island-$kLocalPhoneNodeId-sess-pinned',
            ),
          ),
          findsOneWidget,
        );
        final editorialRow = find.byKey(
          const ValueKey<String>(
            'home-session-row-$kLocalPhoneNodeId-sess-today',
          ),
        );
        expect(editorialRow, findsOneWidget);
        expect(
          find.descendant(
            of: editorialRow,
            matching: find.byType(SkyIslandSurface),
          ),
          findsNothing,
        );

        // Tap Top Crown -> Home Settings Constellation blooms with DEVICE, MODE, PROJECTS, and all 4 buoys.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('home-settings-constellation-overlay'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-settings-device-fission')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-settings-mode-flip-tile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-settings-projects-island')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-buoy-providers')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-buoy-pairing')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-buoy-settings')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-buoy-app-update')),
          findsOneWidget,
        );
        // Home Settings Constellation tiles remain zero-blur 120Hz.
        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('home-settings-constellation-overlay'),
            ),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
        );

        // Open Projects overlay -> Phone local is add-only (no rename/remove buttons), Desktop exposes rename/remove.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-projects-island')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-projects-overlay')),
          findsOneWidget,
        );
        expect(find.text('Phone Notes'), findsOneWidget);
        expect(find.text('polyglot-mobile'), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-project-rename-$kLocalPhoneNodeId-local-proj-1',
            ),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey<String>(
              'home-project-remove-$kLocalPhoneNodeId-local-proj-1',
            ),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey<String>('home-project-rename-node-pc-pc-proj-1'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('home-project-remove-node-pc-pc-proj-1'),
          ),
          findsOneWidget,
        );

        // Add local phone project sends projects.add envelope to embedded acpd.
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-projects-add-btn-$kLocalPhoneNodeId',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-projects-path-field')),
          '${rig.dir.path}/workspaces/inbox-app',
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-projects-name-field')),
          'Inbox App',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('home-projects-submit-btn')),
        );
        await tester.pumpAndSettle();
        expect(
          rig.harness.sent.any(
            (e) =>
                e.type == LocalHubMessageType.projectsAdd &&
                e.payload['name'] == 'Inbox App',
          ),
          isTrue,
        );

        // Close Projects overlay & toggle Room mode -> Omnibar morphs to Room capsule radius.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-projects-close-crown')),
        );
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
          const Offset(0, 72),
        );
        await tester.pumpAndSettle();
        expect(rig.controller.isRoomMode, isTrue);
        final roomOmnibar = tester.widget<SkyIslandSurface>(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        expect(roomOmnibar.radius, SkyIslandTokens.composerRoomRadius);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Home Omnibar instant create-and-send (→ swipe right), ← Search, ↑ 2x2 Target Constellation fission, and voice cancel',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(
          uiMode: PdaSettings.uiModeStudio,
          localProjects: const <HubRemoteProject>[
            HubRemoteProject(id: 'p1', rootPath: '/w/p1', displayName: 'Alpha'),
            HubRemoteProject(id: 'p2', rootPath: '/w/p2', displayName: 'Beta'),
            HubRemoteProject(id: 'p3', rootPath: '/w/p3', displayName: 'Gamma'),
            HubRemoteProject(id: 'p4', rootPath: '/w/p4', displayName: 'Delta'),
            HubRemoteProject(id: 'p5', rootPath: '/w/p5', displayName: 'Epsilon'),
          ],
          localSessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-alpha',
              nodeId: kLocalPhoneNodeId,
              title: 'Alpha Parser Audit',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: DateTime.now(),
            ),
            HubRemoteSession(
              id: 'sess-beta',
              nodeId: kLocalPhoneNodeId,
              title: 'Beta Theme Tweaks',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: DateTime.now().subtract(const Duration(minutes: 10)),
            ),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapHomeApp(controller: rig.controller, brightness: Brightness.dark),
        );
        await tester.pumpAndSettle();

        // 1. Swipe Left (←) morphs inline Search, filters live, and Swipe Right (→) exits back to Omnibar.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(-110, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-search-field')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-search-field')),
          'Parser',
        );
        await tester.pumpAndSettle();
        expect(find.text('Alpha Parser Audit'), findsOneWidget);
        expect(find.text('Beta Theme Tweaks'), findsNothing);

        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(110, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-search-field')),
          findsNothing,
        );
        expect(find.text('Beta Theme Tweaks'), findsOneWidget);

        // 2. Swipe Up (↑) blooms Target Constellation with 2x2 progressive fission + MORE (+N).
        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(0, -95),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsOneWidget,
        );
        expect(find.text('MORE (+3)'), findsOneWidget);
        await tester.tap(find.text('MORE (+3)'));
        await tester.pumpAndSettle();
        expect(find.text('Epsilon'), findsOneWidget);
        await tester.tap(find.text('Epsilon'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsNothing,
        );

        // 3. Border long-press activates exterior acoustic halo + interior voice transcript; slide left cancels cleanly without creating a session.
        final omnibarIslandFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final islandRect = tester.getRect(omnibarIslandFinder);
        final borderStart = Offset(islandRect.center.dx, islandRect.top + 4.0);
        final voiceGesture = await tester.startGesture(borderStart);
        await tester.pump(const Duration(milliseconds: 220));
        expect(rig.bridge.startRecordingCalls, 1);
        expect(
          tester
              .widget<SkyIslandAcousticHalo>(
                find.byKey(const ValueKey<String>('home-omnibar-acoustic-halo')),
              )
              .active,
          isTrue,
        );
        expect(
          find.descendant(
            of: omnibarIslandFinder,
            matching: find.byKey(const ValueKey<String>('voice-recorder-timer')),
          ),
          findsOneWidget,
        );
        await voiceGesture.moveBy(const Offset(-110, 0));
        await tester.pump(const Duration(milliseconds: 80));
        await voiceGesture.up();
        await tester.pumpAndSettle();
        expect(rig.bridge.cancelRecordingCalls, 1);
        expect(
          rig.harness.sent.where((e) => e.type == HubMessageType.sessionCreate),
          isEmpty,
        );

        // 4. 120Hz perf invariant: dragging Omnibar horizontally with text does NOT rebuild SkyIslandSurface per frame.
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          'Ship Baton 2 cleanly',
        );
        await tester.pumpAndSettle();

        final buildsBeforeDrag = SkyIslandSurface.debugBuildCount;
        final dragCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        final sendDrag = await tester.startGesture(dragCenter);
        for (var i = 0; i < 6; i++) {
          await sendDrag.moveBy(const Offset(18, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(SkyIslandSurface.debugBuildCount, buildsBeforeDrag);

        // Releasing right swipe past threshold immediately creates session anchored to Epsilon & dispatches message into ChatScreen!
        await sendDrag.up();
        await tester.pumpAndSettle();

        expect(find.byType(ChatScreen), findsOneWidget);
        final createEnv = rig.harness.sent.firstWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(createEnv.payload['projectId'], 'p5');
        expect(createEnv.payload['workspacePath'], '/w/p5');
        final promptEnv = rig.harness.sent.firstWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(promptEnv.payload['prompt'], 'Ship Baton 2 cleanly');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Cross-Page Black Hole: peel Home session -> drop into Black Hole persists into ChatScreen (@session:<id>) AND drop onto Home Omnibar pre-attaches @session:<id>',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final now = DateTime.now();
        final rig = await _createHomeRig(
          uiMode: PdaSettings.uiModeStudio,
          localSessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-ref-1',
              nodeId: kLocalPhoneNodeId,
              title: 'Architecture Audit',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: now.subtract(const Duration(minutes: 3)),
            ),
            HubRemoteSession(
              id: 'sess-ref-2',
              nodeId: kLocalPhoneNodeId,
              title: 'Existing Chat Target',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: now.subtract(const Duration(minutes: 15)),
            ),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapHomeApp(controller: rig.controller, brightness: Brightness.dark),
        );
        await tester.pumpAndSettle();

        // 1. Symmetrical ~200ms long-press lift-off peels Home session row into a Floating Session Reference Card and drops it into Home's bottom-right Black Hole.
        final row1 = find.byKey(
          const ValueKey<String>(
            'home-session-row-$kLocalPhoneNodeId-sess-ref-1',
          ),
        );
        final blackHoleCenter = tester.getCenter(
          find.byType(SingularityMassSlot),
        );
        final peelToHole = await tester.startGesture(
          tester.getCenter(row1) - const Offset(40, 0),
        );
        await tester.pump(const Duration(milliseconds: 240));
        await peelToHole.moveBy(const Offset(24, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await peelToHole.moveBy(const Offset(36, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await peelToHole.moveTo(blackHoleCenter);
        await tester.pump(const Duration(milliseconds: 32));
        await peelToHole.up();
        await tester.pumpAndSettle();

        expect(rig.controller.singularityWorkspace.totalCardCount, 1);
        final stashed =
            rig.controller.singularityWorkspace.collected.first.members.first;
        expect(stashed.kind, WorkspaceCardKind.session);
        expect(stashed.sessionReferenceToken, '@session:sess-ref-1');

        // 2. Open an existing ChatScreen -> Black Hole still carries the stashed Home session card!
        await tester.tap(
          find.byKey(
            const ValueKey<String>(
              'home-session-row-$kLocalPhoneNodeId-sess-ref-2',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ChatScreen), findsOneWidget);
        expect(rig.controller.singularityWorkspace.totalCardCount, 1);

        // Open Singularity deck inside ChatScreen and ↓ swipe down to quote -> injects @session:sess-ref-1 cleanly.
        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(ValueKey<String>('deck-card-${stashed.id}')),
          const Offset(0, 110),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('@session:sess-ref-1'), findsOneWidget);

        // Pop back to Home.
        Navigator.of(tester.element(find.byType(ChatScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(NodesSessionsScreen), findsOneWidget);

        // 3. Symmetrical ~200ms long-press lift-off and drop directly onto Home's Omnibar island -> floating @session chip attaches above Omnibar!
        final omnibarCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        final peelToOmnibar = await tester.startGesture(
          tester.getCenter(row1) - const Offset(40, 0),
        );
        await tester.pump(const Duration(milliseconds: 240));
        await peelToOmnibar.moveBy(const Offset(24, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await peelToOmnibar.moveBy(const Offset(36, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await peelToOmnibar.moveTo(omnibarCenter);
        await tester.pump(const Duration(milliseconds: 32));
        await peelToOmnibar.up();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('home-omnibar-session-refs-strip')),
          findsOneWidget,
        );
        expect(find.textContaining('Architecture Audit'), findsWidgets);

        // Typing + tapping send glyph creates a fresh session whose dispatched prompt includes @session:sess-ref-1!
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          'Follow up on audit',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-omnibar-send-glyph')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ChatScreen), findsOneWidget);
        final promptEnv = rig.harness.sent.firstWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        final promptText = promptEnv.payload['prompt'] as String? ?? '';
        expect(promptText, contains('@session:sess-ref-1'));
        expect(promptText, contains('Follow up on audit'));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Local zero-agent Omnibar submit opens LocalProvidersSheet while preserving draft',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(
          uiMode: PdaSettings.uiModeRoom,
          withLocalAgents: false,
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapHomeApp(controller: rig.controller, brightness: Brightness.dark),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          'Keep my unsent draft',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-omnibar-send-glyph')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Local Providers'), findsOneWidget);
        expect(
          rig.harness.sent.where((e) => e.type == HubMessageType.sessionCreate),
          isEmpty,
        );

        Navigator.of(tester.element(find.text('Local Providers'))).pop();
        await tester.pumpAndSettle();
        expect(find.text('Keep my unsent draft'), findsOneWidget);
      },
    );
  });

  group('Baton 2 Pillar 3 · 360x792 Light & Dark Viewport Backbone Gate', () {
    for (final brightness in const <Brightness>[
      Brightness.dark,
      Brightness.light,
    ]) {
      testWidgets(
        'One-pass Sky Islands Home journey (${brightness.name}) passes 360x792 zero-overflow & zero-idle-ticker gate',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final now = DateTime.now();
          final rig = await _createHomeRig(
            uiMode: PdaSettings.uiModeStudio,
            localProjects: const <HubRemoteProject>[
              HubRemoteProject(
                id: 'p-1',
                rootPath: '/data/local/workspaces/polyglot-notes',
                displayName: 'Polyglot Notes Workspace',
              ),
            ],
            localSessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-pin-1',
                nodeId: kLocalPhoneNodeId,
                title: 'Long Pinned Conversation Title For Narrow Viewport Check',
                agentId: 'demo-acp',
                status: 'idle',
                pinned: true,
                updatedAt: now.subtract(const Duration(minutes: 2)),
              ),
              HubRemoteSession(
                id: 'sess-hist-1',
                nodeId: kLocalPhoneNodeId,
                title: 'Editorial History Row With Extra Long Description',
                agentId: 'demo-acp',
                status: 'idle',
                updatedAt: now.subtract(const Duration(hours: 2)),
              ),
            ],
            extraRemoteNodes: const <HubNodeInfo>[
              HubNodeInfo(
                nodeId: 'node-pc',
                name: 'Desktop Lab',
                kind: 'desktop',
                online: true,
                projects: <HubRemoteProject>[
                  HubRemoteProject(
                    id: 'pc-1',
                    rootPath: r'C:\Users\example\Code\polyglot-mobile',
                    displayName: 'polyglot-mobile',
                  ),
                ],
              ),
            ],
          );
          addTearDown(() => _disposeRig(rig));

          final overflowErrors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = (details) {
            overflowErrors.add(details);
            prevOnError?.call(details);
          };
          addTearDown(() => FlutterError.onError = prevOnError);

          await tester.pumpWidget(
            _wrapHomeApp(
              controller: rig.controller,
              brightness: brightness,
              textScale: 1.15,
            ),
          );
          await tester.pumpAndSettle();

          // Resting opacity matches Light (0.70) vs Dark (0.60) tokens.
          final expectedRestOpacity = brightness == Brightness.light
              ? SkyIslandTokens.surfaceOpacityCrownLight
              : SkyIslandTokens.surfaceOpacityCrownDark;
          final omnibarFinder = find.byKey(
            const ValueKey<String>('home-omnibar-island'),
          );
          final omnibar = tester.widget<SkyIslandSurface>(omnibarFinder);
          expect(omnibar.opacity, expectedRestOpacity);

          // Explicit 360x792 viewport geometry & non-overlap checks.
          final crownDialRect = tester.getRect(
            find.byKey(const ValueKey<String>('home-top-arc-dial')),
          );
          final firstRowRect = tester.getRect(
            find.byKey(
              const ValueKey<String>(
                'home-session-row-$kLocalPhoneNodeId-sess-pin-1',
              ),
            ),
          );
          final omnibarRect = tester.getRect(omnibarFinder);
          final slotRect = tester.getRect(find.byType(SingularityMassSlot));

          expect(crownDialRect.left, greaterThanOrEqualTo(0.0));
          expect(crownDialRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
          expect(firstRowRect.top, greaterThanOrEqualTo(crownDialRect.bottom));
          expect(omnibarRect.left, greaterThanOrEqualTo(0.0));
          expect(omnibarRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
          expect(omnibarRect.height, lessThanOrEqualTo(64.0));
          expect(slotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
          expect(slotRect.left, greaterThanOrEqualTo(omnibarRect.right - 1.0));

          // Tapping/typing into Home Omnibar works unobstructed beside SingularityMassSlot.
          await tester.enterText(
            find.byKey(const ValueKey<String>('home-omnibar-text-field')),
            'Narrow viewport draft',
          );
          await tester.pumpAndSettle();
          expect(find.text('Narrow viewport draft'), findsOneWidget);
          await tester.enterText(
            find.byKey(const ValueKey<String>('home-omnibar-text-field')),
            '',
          );
          await tester.pumpAndSettle();

          // Open Home Settings Constellation -> open Projects Overlay -> close.
          await tester.tap(
            find.byKey(const ValueKey<String>('home-top-arc-dial')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('home-settings-projects-island')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('home-projects-close-crown')),
          );
          await tester.pumpAndSettle();

          // Open Target Constellation via swipe up -> dismiss via selecting General.
          await tester.drag(omnibarFinder, const Offset(0, -90));
          await tester.pumpAndSettle();
          await tester.tap(find.text('General'));
          await tester.pumpAndSettle();

          // IME keyboard lift keeps Home Omnibar above the 300dp keyboard with zero overflow.
          await tester.pumpWidget(
            _wrapHomeApp(
              controller: rig.controller,
              brightness: brightness,
              textScale: 1.15,
              viewInsets: const EdgeInsets.only(bottom: 300),
            ),
          );
          await tester.pumpAndSettle();
          final liftedOmnibarRect = tester.getRect(omnibarFinder);
          expect(
            liftedOmnibarRect.bottom,
            lessThanOrEqualTo(kNarrowPhoneViewport.height - 300 + 2),
          );

          // Zero overflow errors & zero lingering tickers at rest.
          expect(overflowErrors, isEmpty);
          expect(tester.binding.transientCallbackCount, 0);
        },
      );
    }
  });
}
