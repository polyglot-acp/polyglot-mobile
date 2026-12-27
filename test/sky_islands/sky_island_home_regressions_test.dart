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
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

Widget _wrapHomeApp(PdaController controller) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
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
    File voiceFile,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
>
_createRig({
  bool withLocalAgents = true,
  List<HubRemoteProject> localProjects = const <HubRemoteProject>[],
  List<HubRemoteSession> localSessions = const <HubRemoteSession>[],
  List<HubNodeInfo> extraRemoteNodes = const <HubNodeInfo>[],
}) async {
  final dir = Directory.systemTemp.createTempSync('sky_home_regressions_');
  final voiceFile = File('${dir.path}/voice_clip.m4a')
    ..writeAsBytesSync(List<int>.filled(512, 7));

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
    defaultSessionId: 'created-reg-1',
  );
  final bridge = FakeVoiceAudioBridge(
    stopRecordingArtifact: VoiceRecordingArtifact(
      localPath: voiceFile.path,
      codec: 'aac',
      mimeType: 'audio/mp4',
      durationMs: 1600,
      byteSize: 512,
      sha256: 'aabbccddeeff0011',
      waveformPeaks: const <int>[22, 46, 68, 40],
    ),
  );
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Pixel Regression',
        uiMode: PdaSettings.uiModeStudio,
        spatialWorkspaceEnabled: true,
      ),
    ),
    localAcpdService: harness.service,
    voiceStore: PdaVoiceStore(directoryProvider: () async => dir),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  if (extraRemoteNodes.isNotEmpty) {
    controller.setNodesForTesting(<HubNodeInfo>[localNode, ...extraRemoteNodes]);
  }
  return (
    dir: dir,
    voiceFile: voiceFile,
    harness: harness,
    bridge: bridge,
    controller: controller,
  );
}

void _disposeRig(
  ({
    Directory dir,
    File voiceFile,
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
      // Ignore transient Windows temp lock during cleanup.
    }
  }
}

void main() {
  group('Baton 2 Spear x Shield Regression Matrix (R1-R5, N5)', () {
    testWidgets(
      'R1: HomeProjectsOverlay rename dialog Cancel & Save complete animated exit with zero disposed-controller crash',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createRig(
          extraRemoteNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: 'node-pc',
              name: 'Workstation',
              kind: 'desktop',
              online: true,
              projects: <HubRemoteProject>[
                HubRemoteProject(
                  id: 'pc-proj-1',
                  rootPath: r'C:\Users\example\Code\demo-app',
                  displayName: 'demo-app',
                ),
              ],
            ),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        // Open Settings Constellation -> Projects Overlay.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-projects-island')),
        );
        await tester.pumpAndSettle();

        // 1. Open Rename dialog and Cancel -> animated reverse fade stays exception-free.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('home-project-rename-node-pc-pc-proj-1'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-project-rename-cancel')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('demo-app'), findsOneWidget);

        // 2. Open Rename dialog, edit name, and Save -> animated reverse fade stays exception-free and updates name.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('home-project-rename-node-pc-pc-proj-1'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-project-rename-field')),
          'demo-app-renamed',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('home-project-rename-confirm')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('demo-app-renamed'), findsOneWidget);
      },
    );

    testWidgets(
      'R2: Attaching >= 2 cards sharing the same sessionId renders unique keys & avoids mislabeling non-session excerpts',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createRig();
        addTearDown(() => _disposeRig(rig));

        // Pre-stash two distinct assistant cards from the SAME sessionId into the app-wide Black Hole.
        const cardA = WorkspaceCardItem(
          id: 'node-pc::sess-shared::entry-1::b0',
          nodeId: 'node-pc',
          nodeName: 'Workstation',
          sessionId: 'sess-shared',
          sessionTitle: 'Shared Session',
          entryId: 'entry-1',
          role: 'assistant',
          kind: WorkspaceCardKind.assistant,
          title: 'First Key Point',
          preview: 'First excerpt preview',
          fullText: 'First excerpt body',
          blockIndex: 0,
        );
        const cardB = WorkspaceCardItem(
          id: 'node-pc::sess-shared::entry-2::b1',
          nodeId: 'node-pc',
          nodeName: 'Workstation',
          sessionId: 'sess-shared',
          sessionTitle: 'Shared Session',
          entryId: 'entry-2',
          role: 'assistant',
          kind: WorkspaceCardKind.assistant,
          title: 'Second Key Point',
          preview: 'Second excerpt preview',
          fullText: 'Second excerpt body',
          blockIndex: 1,
        );
        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          cardA,
        ]);
        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          cardB,
        ]);

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        // Open Singularity Deck on Home and ↓ Swipe Down both cards onto Omnibar.
        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(
            const ValueKey<String>(
              'deck-card-node-pc::sess-shared::entry-2::b1',
            ),
          ),
          const Offset(0, 110),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(
            const ValueKey<String>(
              'deck-card-node-pc::sess-shared::entry-1::b0',
            ),
          ),
          const Offset(0, 110),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-ref-chip-node-pc::sess-shared::entry-1::b0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-ref-chip-node-pc::sess-shared::entry-2::b1')),
          findsOneWidget,
        );
        // Non-session excerpts show their concise titles, NOT '@session · ...'.
        expect(find.text('First Key Point'), findsOneWidget);
        expect(find.text('Second Key Point'), findsOneWidget);
        expect(find.textContaining('@session · '), findsNothing);

        // Tearing off the first chip removes ONLY the first card cleanly.
        expect(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('home-omnibar-session-refs-strip'),
            ),
            matching: find.byIcon(Icons.close_rounded),
          ),
          findsNothing,
        );
        // Vertical drag inside the stacked tray scrolls instead of dismissing.
        await tester.drag(
          find.byKey(
            const ValueKey<String>(
              'home-omnibar-ref-tear-off-node-pc::sess-shared::entry-1::b0',
            ),
          ),
          const Offset(0, -64),
        );
        await tester.pumpAndSettle();
        expect(find.text('First Key Point'), findsOneWidget);

        // Horizontal tear-off on the first chip removes ONLY the first card cleanly.
        await tester.drag(
          find.byKey(
            const ValueKey<String>(
              'home-omnibar-ref-tear-off-node-pc::sess-shared::entry-1::b0',
            ),
          ),
          const Offset(72, 0),
        );
        await tester.pumpAndSettle();
        expect(find.text('First Key Point'), findsNothing);
        expect(find.text('Second Key Point'), findsOneWidget);
      },
    );

    testWidgets(
      'R3: Voice hold-to-send preserves inline clip as SkyIslandStagedVoiceChip when target cannot start immediately',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createRig(withLocalAgents: false);
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        // Hold Omnibar top rim >= 160ms, then release to send -> zero local agents opens LocalProvidersSheet AND preserves voice clip staged above Omnibar!
        final islandRect = tester.getRect(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        final voiceGesture = await tester.startGesture(
          Offset(islandRect.center.dx, islandRect.top + 4.0),
        );
        await tester.pump(const Duration(milliseconds: 220));
        expect(rig.bridge.startRecordingCalls, 1);
        await voiceGesture.up();
        await tester.pumpAndSettle();

        expect(find.text('Local Providers'), findsOneWidget);
        Navigator.of(tester.element(find.text('Local Providers'))).pop();
        await tester.pumpAndSettle();

        expect(find.byType(SkyIslandStagedVoiceChip), findsOneWidget);
        expect(rig.voiceFile.existsSync(), isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'R4: Expanded HomeTargetConstellation with 20+ projects stays height-bounded, scrollable, and keeps Node pills visible',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final manyProjects = List<HubRemoteProject>.generate(
          22,
          (i) => HubRemoteProject(
            id: 'proj-$i',
            rootPath: '/data/local/workspaces/project-$i',
            displayName: 'Project $i',
          ),
        );
        final rig = await _createRig(localProjects: manyProjects);
        addTearDown(() => _disposeRig(rig));

        final errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          errors.add(details);
          prevOnError?.call(details);
        };
        addTearDown(() => FlutterError.onError = prevOnError);

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        // Swipe up on Home Omnibar -> tap MORE (+N) to expand all 22 projects.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(0, -90),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-target-fission-more')),
        );
        await tester.pumpAndSettle();

        final scrollFinder = find.byKey(
          const ValueKey<String>('home-target-project-grid-scroll'),
        );
        expect(scrollFinder, findsOneWidget);
        final scrollRect = tester.getRect(scrollFinder);
        expect(scrollRect.height, lessThanOrEqualTo(320.5));

        final nodePillRect = tester.getRect(
          find.byKey(
            const ValueKey<String>('home-target-node-$kLocalPhoneNodeId'),
          ),
        );
        expect(nodePillRect.top, greaterThanOrEqualTo(0.0));
        expect(errors, isEmpty);
      },
    );

    testWidgets(
      'R5: Multiline overflowing Omnibar draft blocks inner upward drag from hijacking into Target Constellation, while outer-rim drag still blooms it',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createRig(
          localProjects: const <HubRemoteProject>[
            HubRemoteProject(
              id: 'p1',
              rootPath: '/w/p1',
              displayName: 'Alpha',
            ),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        final multilineDraft = List<String>.generate(
          10,
          (i) => 'Line ${i + 1}: reviewing Sky Islands Omnibar multiline scroll guard',
        ).join('\n');
        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          multilineDraft,
        );
        await tester.pumpAndSettle();

        final islandRect = tester.getRect(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        // 1. Inner upward drag on overflowing multiline draft must NOT bloom Target Constellation.
        await tester.dragFrom(islandRect.center, const Offset(0, -90));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsNothing,
        );

        // 2. Outer top-rim upward drag still blooms Target Constellation cleanly.
        await tester.dragFrom(
          Offset(islandRect.center.dx, islandRect.top + 4.0),
          const Offset(0, -90),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'N5: Overlay mutual exclusion closes Target Constellation when opening Singularity Deck and vice versa',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createRig();
        addTearDown(() => _disposeRig(rig));

        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          WorkspaceCardItem.fromHomeSession(
            nodeId: kLocalPhoneNodeId,
            nodeName: 'Phone',
            sessionId: 'sess-ex-1',
            title: 'Pinned Audit',
            excerpt: 'Summary',
          ),
        ]);

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        // Open Target Constellation via swipe up.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(0, -90),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsOneWidget,
        );

        // Tapping SingularityMassSlot opens Deck and closes Target Constellation.
        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('singularity-deck-sheet')),
          findsOneWidget,
        );

        // Swiping up on Home Omnibar while Deck is open closes Deck and blooms Target Constellation.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          const Offset(0, -90),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('singularity-deck-sheet')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsOneWidget,
        );

        // Opening Top Crown Settings while Target Constellation is open closes Target Constellation cleanly.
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
          find.byKey(const ValueKey<String>('home-target-constellation')),
          findsNothing,
        );
      },
    );
  });
}
