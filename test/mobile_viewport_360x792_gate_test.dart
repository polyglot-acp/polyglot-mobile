import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_top_crown.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/fake_audio_bridge.dart';
import 'support/wire_fixtures.dart';

Widget _wrapNarrowPhoneApp(
  Widget home, {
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
        brightness: Brightness.dark,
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

Future<PdaController> _makeController({
  required FakeVoiceAudioBridge bridge,
  bool isRoomMode = true,
  bool spatialWorkspaceEnabled = true,
}) async {
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        uiMode: isRoomMode ? PdaSettings.uiModeRoom : PdaSettings.uiModeStudio,
        spatialWorkspaceEnabled: spatialWorkspaceEnabled,
      ),
    ),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('Narrow-Device 360x792 Mobile Geometry Gate', () {
    testWidgets(
      'ChatScreen keeps single-line composer height, safe-area & IME containment, '
      'and overlay z-order without blocking composer tap on 360x792',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final controller = await _makeController(bridge: bridge);
        addTearDown(controller.dispose);

        const sid = 'sess-vp-chat';
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            title: '360dp Geometry Gate',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Check 360x792 geometry bounds.'),
              wireAssistantEntry(
                id: 'a1',
                text:
                    'Canonical assistant_message reply rendered inside 360x792 phone viewport.',
              ),
            ],
          ),
        );
        // Seed a stashed singularity card so the overlay chip renders alongside composer.
        final card = WorkspaceCardItem.fromTranscriptEntry(
          nodeId: kLocalPhoneNodeId,
          sessionId: sid,
          sessionTitle: '360dp Geometry Gate',
          entry: HubRemoteTranscriptEntry.fromJson(
            wireAssistantEntry(
              id: 'a1',
              text: 'Canonical assistant_message snippet.',
            ),
          ),
        );
        expect(card, isNotNull);
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          card!,
        ]);

        // 1. Idle with safe-area padding (top 44dp, bottom 24dp).
        await tester.pumpWidget(
          _wrapNarrowPhoneApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        final dockFinder = find.byType(SkyIslandSoloComposer);
        final fieldFinder = find.byType(TextField);
        expect(dockFinder, findsOneWidget);
        expect(fieldFinder, findsOneWidget);

        final dockRect = tester.getRect(dockFinder);
        final fieldRect = tester.getRect(fieldFinder);
        expect(dockRect.left, greaterThanOrEqualTo(0));
        expect(dockRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(dockRect.bottom, lessThanOrEqualTo(kNarrowPhoneViewport.height));
        // Empty composer stays single-line bounded (no 4-line hint wrap regression).
        expect(fieldRect.height, lessThanOrEqualTo(64));

        // Overlay chip stays within viewport and never blocks composer tap/typing.
        final slotFinder = find.byType(SingularityMassSlot);
        if (slotFinder.evaluate().isNotEmpty) {
          final slotRect = tester.getRect(slotFinder);
          expect(slotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
          expect(slotRect.bottom, lessThanOrEqualTo(kNarrowPhoneViewport.height));
        }
        await tester.tap(fieldFinder);
        await tester.enterText(fieldFinder, 'hello 360dp');
        await tester.pump();
        expect(find.text('hello 360dp'), findsOneWidget);

        // 2. Soft keyboard open (viewInsets.bottom = 300): dock lifts above keyboard cleanly.
        await tester.pumpWidget(
          _wrapNarrowPhoneApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
            viewInsets: const EdgeInsets.only(bottom: 300),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        final liftedDockRect = tester.getRect(dockFinder);
        expect(
          liftedDockRect.bottom,
          lessThanOrEqualTo(kNarrowPhoneViewport.height - 300 + 2),
        );
      },
    );

    testWidgets(
      'Archipelago Home (NodesSessionsScreen) stays overflow-free & contained within 360x792 across Room <-> Studio',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final controller = await _makeController(bridge: bridge);
        addTearDown(controller.dispose);

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-home-local',
                nodeId: kLocalPhoneNodeId,
                title: 'On-Device Narrow Viewport Session With Long Title',
                agentId: 'demo-acp',
                status: 'idle',
                workspacePath: '/tmp/polyglot-mobile',
              ),
            ],
          ),
          HubNodeInfo(
            nodeId: 'node-remote-studio',
            name: 'Workstation-Lab',
            kind: 'desktop',
            platform: 'linux',
            arch: 'x86_64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-home-remote',
                nodeId: 'node-remote-studio',
                title: 'Remote Workstation Session',
                agentId: 'demo-acp',
                status: 'running',
                workspacePath: '/home/dev/project',
              ),
            ],
          ),
        ]);

        await tester.pumpWidget(
          _wrapNarrowPhoneApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pump(const Duration(milliseconds: 250));

        final screenRect = tester.getRect(find.byType(NodesSessionsScreen));
        expect(screenRect.width, kNarrowPhoneViewport.width);
        expect(screenRect.height, kNarrowPhoneViewport.height);

        // SkyIslandTopCrown, single-line HomeOmnibar (<= 64dp), and SingularityMassSlot stay bounded on 360x792.
        expect(find.byType(SkyIslandTopCrown), findsOneWidget);
        final crownDialRect = tester.getRect(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
        );
        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final omnibarRect = tester.getRect(omnibarFinder);
        final slotRect = tester.getRect(find.byType(SingularityMassSlot));
        expect(crownDialRect.left, greaterThanOrEqualTo(0.0));
        expect(crownDialRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(omnibarRect.left, greaterThanOrEqualTo(0.0));
        expect(omnibarRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(omnibarRect.height, lessThanOrEqualTo(64.0));
        expect(slotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(slotRect.left, greaterThanOrEqualTo(omnibarRect.right - 1.0));

        // Switch Room -> Studio -> Room symmetrically on 360x792 with zero overflow.
        await controller.setUiMode(PdaSettings.uiModeStudio);
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        expect(tester.getRect(omnibarFinder).height, lessThanOrEqualTo(64.0));

        await controller.setUiMode(PdaSettings.uiModeRoom);
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        // IME keyboard lift keeps HomeOmnibar cleanly above 300dp keyboard.
        await tester.pumpWidget(
          _wrapNarrowPhoneApp(
            NodesSessionsScreen(controller: controller),
            viewInsets: const EdgeInsets.only(bottom: 300),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(omnibarFinder).bottom,
          lessThanOrEqualTo(kNarrowPhoneViewport.height - 300 + 2),
        );
      },
    );

    testWidgets(
      'Voice Dock recording state fits cleanly within 360x792 safe-area bounds with zero overflow',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final playbackNotifier = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          playbackNotifier.dispose();
        });

        final theme = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        );
        final surface = PolyglotSurfaceTheme.resolve(
          isRoomMode: true,
          roomStyle: RoomStyle.editorialNight,
          colors: theme.extension<PolyglotColors>()!,
        );

        await tester.pumpWidget(
          _wrapNarrowPhoneApp(
            Scaffold(
              body: SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: SkyIslandSoloComposer(
                    surface: surface,
                    roomStyle: RoomStyle.editorialNight,
                    isRoomMode: true,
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
                    hintText: 'Message…',
                    voiceSnapshot: const PdaVoiceRecordingSnapshot(
                      isRecording: true,
                      isLocked: true,
                      elapsedMs: 12000,
                      livePeaks: <int>[12, 48, 72, 36, 64, 80, 28, 52],
                      confirmedText:
                          'Streaming a longer multi-line voice transcript on a '
                          '360dp narrow viewport so we verify maxHeight clamp, '
                          'scrollable interior ASR isolation, bottom-right '
                          'timer spacing, and exterior acoustic halo margins ',
                      interimStash: 'without any viewport overflow or clipping',
                      sttConnected: true,
                    ),
                    isVoiceStarting: false,
                    voicePlaybackListenable: playbackNotifier,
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
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        final dockRect = tester.getRect(find.byType(SkyIslandSoloComposer));
        final islandRect = tester.getRect(
          find.byKey(const ValueKey<String>('solo-composer-island')),
        );
        expect(dockRect.left, greaterThanOrEqualTo(0));
        expect(dockRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(
          dockRect.bottom,
          lessThanOrEqualTo(kNarrowPhoneViewport.height - 24 + 1),
        );
        // Interior live ASR clamps cleanly at composerVoiceMaxHeight (112dp)
        // and leaves horizontal room for the 10dp exterior acoustic halo.
        expect(
          islandRect.height,
          lessThanOrEqualTo(SkyIslandTokens.composerVoiceMaxHeight + 1.0),
        );
        expect(
          islandRect.left,
          greaterThanOrEqualTo(SkyIslandTokens.composerAcousticHaloMaxExpand),
        );
        expect(
          islandRect.right,
          lessThanOrEqualTo(
            kNarrowPhoneViewport.width -
                SkyIslandTokens.composerAcousticHaloMaxExpand,
          ),
        );
      },
    );
  });
}
