import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/home/home_omnibar.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_flip_tile.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tear_off_chip.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/widgets/composer_attachments.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

Widget _wrapApp({
  required Widget home,
  Brightness brightness = Brightness.light,
  TargetPlatform platform = TargetPlatform.android,
  bool disableAnimations = false,
  double viewInsetBottom = 0.0,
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
      ).copyWith(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          viewInsets: EdgeInsets.only(bottom: viewInsetBottom),
          disableAnimations: disableAnimations,
        ),
        child: child!,
      ),
      home: home,
    ),
  );
}

WorkspaceCardItem _sessionRef(int index) => WorkspaceCardItem(
  id: 'ref-$index',
  nodeId: kLocalPhoneNodeId,
  nodeName: 'Local Phone',
  sessionId: 'sess-ref-$index',
  sessionTitle: 'Long Session Title Number $index With Clear Readability',
  entryId: 'session:sess-ref-$index',
  role: 'session',
  kind: WorkspaceCardKind.session,
  title: 'Long Session Title Number $index With Clear Readability',
  preview: 'Session preview $index',
  fullText: '@session:sess-ref-$index',
  blockIndex: 0,
);

PdaPendingAttachment _fileAttachment(int index) => PdaPendingAttachment(
  id: 'att-$index',
  kind: 'file',
  displayName: 'architecture_notes_revision_$index.md',
  mimeType: 'text/markdown',
  byteSize: 2048 + index,
  localPath: '/tmp/document_$index.md',
  uploadStatus: PdaAttachmentUploadStatus.ready,
);

Future<
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
>
_createControllerRig({
  String uiMode = PdaSettings.uiModeStudio,
  Map<String, Object?>? roomPackJson,
  String? seedSessionId,
  List<Map<String, Object?>> seedEntries = const <Map<String, Object?>>[],
  List<Map<String, Object?>> configOptions = const <Map<String, Object?>>[],
}) async {
  final dir = Directory.systemTemp.createTempSync('sky_stack_flip_peek_');
  final packDir = Directory(p.join(dir.path, 'pack'))..createSync();
  if (roomPackJson != null) {
    File(p.join(packDir.path, 'room_pack.json')).writeAsStringSync(
      jsonEncode(roomPackJson),
    );
  }
  final roomPackLoader = PdaRoomPackLoader(
    runtimeHomeDirProvider: () => null,
    supportDirProvider: () async => packDir,
  );
  await roomPackLoader.reloadIfChanged();

  final localNode = HubNodeInfo(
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
    sessions: seedSessionId == null
        ? const <HubRemoteSession>[]
        : <HubRemoteSession>[
            HubRemoteSession(
              id: seedSessionId,
              nodeId: kLocalPhoneNodeId,
              title: 'Polished Session',
              agentId: 'demo-acp',
              status: 'idle',
              workspacePath: '/tmp/polyglot-mobile',
            ),
          ],
  );

  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode: localNode,
    defaultSessionId: seedSessionId ?? 'sess-default-1',
  );
  final bridge = FakeVoiceAudioBridge();
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Pixel Verify',
        uiMode: uiMode,
        spatialWorkspaceEnabled: true,
      ),
    ),
    localAcpdService: harness.service,
    voiceStore: PdaVoiceStore(directoryProvider: () async => dir),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    roomPackLoader: roomPackLoader,
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  if (seedSessionId != null) {
    controller.mirrorStore.handleSessionSnapshot(
      wireSnapshotEnvelope(
        nodeId: kLocalPhoneNodeId,
        sessionId: seedSessionId,
        seq: 1,
        title: 'Polished Session',
        status: 'idle',
        entries: seedEntries,
        extraPayload: <String, Object?>{
          if (configOptions.isNotEmpty) 'configOptions': configOptions,
        },
      ),
    );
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
      // Ignore transient Windows file lock during cleanup.
    }
  }
}

void main() {
  group('1 · Vertical pre-composer chip tray & orthogonal horizontal tear-off', () {
    testWidgets(
      'HomeOmnibar stacks 10 session refs vertically, caps height <= 50% viewport, scrolls vertically, and dismisses via horizontal tear-off',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final searchController = TextEditingController();
        final searchFocusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          searchController.dispose();
          searchFocusNode.dispose();
          playback.dispose();
        });

        var refs = List<WorkspaceCardItem>.generate(10, _sessionRef);
        final removed = <String>[];
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.dark,
            home: Scaffold(
              body: StatefulBuilder(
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
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: HomeOmnibar(
                      surface: surface,
                      roomStyle: roomStyle,
                      isRoomMode: false,
                      nodes: const <HubNodeInfo>[],
                      target: null,
                      textController: textController,
                      focusNode: focusNode,
                      isFocused: false,
                      isSending: false,
                      isSearchMode: false,
                      searchController: searchController,
                      searchFocusNode: searchFocusNode,
                      isTargetConstellationOpen: false,
                      attachedSessionRefs: refs,
                      voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                      isVoiceStarting: false,
                      voicePlaybackListenable: playback,
                      onSend: () {},
                      onEnterSearchMode: () {},
                      onExitSearchMode: () {},
                      onSearchChanged: (_) {},
                      onToggleTargetConstellation: (_) {},
                      onSelectTarget: (_) {},
                      onManageProjects: () {},
                      onRemoveAttachedRef: (id) {
                        removed.add(id);
                        setHostState(() {
                          refs = refs.where((r) => r.id != id).toList();
                        });
                      },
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
          ),
        );
        await tester.pumpAndSettle();

        final trayFinder = find.byKey(
          const ValueKey<String>('home-omnibar-staged-tray'),
        );
        expect(trayFinder, findsOneWidget);
        final trayRect = tester.getRect(trayFinder);
        expect(
          trayRect.height,
          lessThanOrEqualTo(kNarrowPhoneViewport.height * 0.50),
        );

        // Chips stack vertically at generous full-row width.
        final chip0 = find.byKey(
          const ValueKey<String>('home-omnibar-ref-chip-ref-0'),
        );
        final chip1 = find.byKey(
          const ValueKey<String>('home-omnibar-ref-chip-ref-1'),
        );
        final rect0 = tester.getRect(chip0);
        final rect1 = tester.getRect(chip1);
        expect(rect0.width, greaterThanOrEqualTo(240.0));
        expect(rect1.top, greaterThanOrEqualTo(rect0.bottom));

        // Vertical drag inside the tray scrolls instead of dismissing.
        final tear0 = find.byKey(
          const ValueKey<String>('home-omnibar-ref-tear-off-ref-0'),
        );
        await tester.drag(tear0, const Offset(0.0, -90.0));
        await tester.pumpAndSettle();
        expect(removed, isEmpty);

        // Scroll back to top and dismiss chip 0 via rightward tear-off.
        await tester.drag(trayFinder, const Offset(0.0, 120.0));
        await tester.pumpAndSettle();
        await tester.drag(tear0, const Offset(76.0, 0.0));
        await tester.pumpAndSettle();
        expect(removed, <String>['ref-0']);

        // Dismiss chip 1 via leftward tear-off.
        final tear1 = find.byKey(
          const ValueKey<String>('home-omnibar-ref-tear-off-ref-1'),
        );
        await tester.drag(tear1, const Offset(-76.0, 0.0));
        await tester.pumpAndSettle();
        expect(removed, <String>['ref-0', 'ref-1']);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SkyIslandSoloComposer combines quotes + 8 attachments in a <= 50% scrollable vertical tray with horizontal tear-off, while standalone chip still supports upward tear-off',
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

        var attachments = List<PdaPendingAttachment>.generate(
          8,
          _fileAttachment,
        );
        var quoteDismissed = 0;
        final removedAttachments = <String>[];
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.light,
            home: Scaffold(
              body: StatefulBuilder(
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
                      hasPendingAttachments: attachments.isNotEmpty,
                      inSideBranch: false,
                      inShellMode: false,
                      shellMode: PdaComposerShellMode.none,
                      hintText: 'Ask anything…',
                      voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                      isVoiceStarting: false,
                      voicePlaybackListenable: playback,
                      quotedContextSlot: QuotedContextPill(
                        segments: const <QuotedPromptSegment>[
                          QuotedPromptSegment(
                            source: 'Assistant',
                            title: 'Design contract',
                            body: 'Quoted paragraph inside stacked tray.',
                          ),
                        ],
                        isRoomMode: false,
                        roomStyle: roomStyle,
                        allowVerticalScrollCoexistence: true,
                        onDismiss: () => quoteDismissed++,
                      ),
                      attachmentStripSlot: ComposerAttachmentStrip(
                        attachments: attachments,
                        scrollable: false,
                        onRemove: (id) {
                          removedAttachments.add(id);
                          setHostState(() {
                            attachments = attachments
                                .where((a) => a.id != id)
                                .toList();
                          });
                        },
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
          ),
        );
        await tester.pumpAndSettle();

        final trayFinder = find.byKey(
          const ValueKey<String>('solo-composer-staged-tray'),
        );
        expect(trayFinder, findsOneWidget);
        expect(
          tester.getRect(trayFinder).height,
          lessThanOrEqualTo(kNarrowPhoneViewport.height * 0.50),
        );

        // Vertical drag scrolls tray without dismissing the quote pill.
        final quoteTear = find.byKey(
          const ValueKey<String>('quoted-context-pill-tear-off'),
        );
        await tester.drag(quoteTear, const Offset(0.0, -80.0));
        await tester.pumpAndSettle();
        expect(quoteDismissed, 0);

        // Horizontal tear-off on attachment 0 dismisses cleanly.
        await tester.drag(trayFinder, const Offset(0.0, 120.0));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey<String>('tear-off-attachment-att-0')),
          const Offset(76.0, 0.0),
        );
        await tester.pumpAndSettle();
        expect(removedAttachments, <String>['att-0']);

        // Standalone non-scrollable tear-off chip still supports upward tear-off.
        var standaloneDismissed = 0;
        await tester.pumpWidget(
          _wrapApp(
            home: Scaffold(
              body: Center(
                child: SkyIslandTearOffChip(
                  key: const ValueKey<String>('standalone-chip'),
                  borderRadius: 12.0,
                  dismissSemanticLabel: 'Remove standalone',
                  onDismiss: () => standaloneDismissed++,
                  child: const SizedBox(
                    width: 140.0,
                    height: 36.0,
                    child: Center(child: Text('Standalone')),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey<String>('standalone-chip')),
          const Offset(0.0, -64.0),
        );
        await tester.pumpAndSettle();
        expect(standaloneDismissed, 1);
      },
    );
  });

  group('2 · PERMISSIONS flip smoothness & zero timeline rebuilds', () {
    testWidgets(
      'Flipping PERMISSIONS (ASK -> BYPASS) triggers zero ChatScreen timeline rebuilds and settles with zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-perm-flip';
        final rig = (await tester.runAsync(
          () => _createControllerRig(
            uiMode: PdaSettings.uiModeStudio,
            seedSessionId: sessionId,
            seedEntries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Check permissions flip.'),
              wireAssistantEntry(id: 'a1', text: 'Ready to flip smoothly.'),
            ],
            configOptions: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'mode',
                'name': 'Permission Mode',
                'category': 'mode',
                'currentValue': 'ask',
                'options': <Map<String, Object?>>[
                  <String, Object?>{'value': 'ask', 'name': 'Ask'},
                  <String, Object?>{
                    'value': 'bypassPermissions',
                    'name': 'Bypass Permissions',
                  },
                ],
              },
            ],
          ),
        ))!;
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.dark,
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Settings Constellation via Top Crown tap.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
        );
        await tester.pumpAndSettle();

        final bypassTile = find.byKey(
          const ValueKey<String>('settings-bypass-flip-tile'),
        );
        expect(bypassTile, findsOneWidget);
        expect(
          tester.widget<SkyIslandFlipTile>(bypassTile).value,
          isFalse,
        );

        final buildsBeforeFlip = ChatScreen.debugTimelineBuildCount;

        // Tap PERMISSIONS tile to flip ASK -> BYPASS.
        await tester.tap(bypassTile);
        // Mid-flip frames: zero timeline rebuilds & deferred IPC not sent yet.
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pump(const Duration(milliseconds: 100));
        expect(ChatScreen.debugTimelineBuildCount, buildsBeforeFlip);
        expect(
          rig.harness.sent.where(
            (e) => e.type == HubMessageType.sessionConfigSet,
          ),
          isEmpty,
        );

        // Simulate a backend config_options_replace delta arriving mid-flip ->
        // still zero timeline rebuilds because entries/branches did not change.
        rig.controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sessionId,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'config_options_replace',
                'configOptions': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'mode',
                    'name': 'Permission Mode',
                    'category': 'mode',
                    'currentValue': 'bypassPermissions',
                    'options': <Map<String, Object?>>[
                      <String, Object?>{'value': 'ask', 'name': 'Ask'},
                      <String, Object?>{
                        'value': 'bypassPermissions',
                        'name': 'Bypass Permissions',
                      },
                    ],
                  },
                ],
              },
            ],
          ),
        );
        await tester.pump(const Duration(milliseconds: 140));
        await tester.pumpAndSettle();

        expect(ChatScreen.debugTimelineBuildCount, buildsBeforeFlip);
        expect(
          rig.harness.sent.where(
            (e) => e.type == HubMessageType.sessionConfigSet,
          ),
          hasLength(1),
        );
        expect(
          tester.widget<SkyIslandFlipTile>(bypassTile).value,
          isTrue,
        );
        expect(find.text('BYPASS'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('3 · Home top crown title strict Studio vs Room separation', () {
    testWidgets(
      'Studio Mode always renders Polyglot while Room Mode renders room_pack home.title',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = (await tester.runAsync(
          () => _createControllerRig(
            uiMode: PdaSettings.uiModeStudio,
            roomPackJson: const <String, Object?>{
              'strings': <String, Object?>{'home.title': 'Private Harbor'},
            },
          ),
        ))!;
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.light,
            home: NodesSessionsScreen(controller: rig.controller),
          ),
        );
        await tester.pumpAndSettle();

        // Studio Mode MUST NOT leak private room_pack home.title.
        expect(find.text('Polyglot'), findsOneWidget);
        expect(find.text('Private Harbor'), findsNothing);

        // Switch to Room Mode -> renders room_pack home.title.
        await rig.controller.setUiMode(PdaSettings.uiModeRoom);
        await tester.pumpAndSettle();
        expect(find.text('Private Harbor'), findsOneWidget);
        expect(find.text('Polyglot'), findsNothing);

        // Switch back to Studio Mode -> restores Polyglot immediately.
        await rig.controller.setUiMode(PdaSettings.uiModeStudio);
        await tester.pumpAndSettle();
        expect(find.text('Polyglot'), findsOneWidget);
        expect(find.text('Private Harbor'), findsNothing);
      },
    );
  });

  group('4 · Studio vs Room atmospheric color temperature & morphology', () {
    testWidgets(
      'Studio (cool architectural) and Room (warm literary) paper canvas, frosted island tints, and radii are measurably distinct in light & dark themes',
      (tester) async {
        for (final brightness in <Brightness>[
          Brightness.light,
          Brightness.dark,
        ]) {
          late PolyglotSurfaceTheme studioSurface;
          late PolyglotSurfaceTheme roomSurface;
          late Color studioIslandTint;
          late Color roomIslandTint;

          await tester.pumpWidget(
            _wrapApp(
              brightness: brightness,
              home: Builder(
                builder: (context) {
                  final roomStyle = RoomStyle.fromPack(
                    null,
                    brightness: brightness,
                  );
                  studioSurface = context.surfaceThemeFor(
                    isRoomMode: false,
                    roomStyle: roomStyle,
                  );
                  roomSurface = context.surfaceThemeFor(
                    isRoomMode: true,
                    roomStyle: roomStyle,
                  );
                  final palette = SkyIslandPalette.of(context);
                  studioIslandTint = palette.frostedIslandBase(
                    isRoomMode: false,
                  );
                  roomIslandTint = palette.frostedIslandBase(isRoomMode: true);
                  return const SizedBox.shrink();
                },
              ),
            ),
          );

          // Studio paper leans cool (blue > red); Room paper leans warm (red > blue).
          expect(
            studioSurface.paperBackground.b,
            greaterThan(studioSurface.paperBackground.r),
          );
          expect(
            roomSurface.paperBackground.r,
            greaterThan(roomSurface.paperBackground.b),
          );
          expect(
            studioSurface.paperBackground,
            isNot(equals(roomSurface.paperBackground)),
          );
          expect(studioSurface.accent, isNot(equals(roomSurface.accent)));

          // Frosted island glass base reflects cool vs warm tint distinctly.
          expect(studioIslandTint, isNot(equals(roomIslandTint)));
          expect(studioIslandTint.b, greaterThan(studioIslandTint.r));
          expect(roomIslandTint.r, greaterThan(roomIslandTint.b));
        }

        // Studio sleek 18dp squircle vs Room soft 24dp capsule.
        expect(SkyIslandTokens.radiusStudioRest, 18.0);
        expect(SkyIslandTokens.composerStudioRadius, 18.0);
        expect(SkyIslandTokens.radiusRoomRest, 24.0);
        expect(SkyIslandTokens.composerRoomRadius, 24.0);
      },
    );
  });

  group('5 · RoomFooterMark empty display + active bottom overscroll peek', () {
    const sampleRoomPack = <String, Object?>{
      'ambientWhisper': 'quiet midnight tea',
      'footerStrokes': <Object?>[
        <String, Object?>{
          'd': 'M 4 12 L 16 4 L 28 12',
          'color': '#CFA97C',
          'smooth': true,
        },
      ],
    };

    testWidgets(
      'Empty Room chat renders RoomFooterMark centered at rest',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-empty-room';
        final rig = (await tester.runAsync(
          () => _createControllerRig(
            uiMode: PdaSettings.uiModeRoom,
            roomPackJson: sampleRoomPack,
            seedSessionId: sessionId,
            seedEntries: const <Map<String, Object?>>[],
          ),
        ))!;
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.light,
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(RoomFooterMark), findsOneWidget);
        expect(find.text('quiet midnight tea'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Active Room chat gives 0 dp resting height to RoomFooterMark, reveals peek band on bottom overscroll with zero timeline rebuilds, and retracts cleanly on release',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-active-room';
        final rig = (await tester.runAsync(
          () => _createControllerRig(
            uiMode: PdaSettings.uiModeRoom,
            roomPackJson: sampleRoomPack,
            seedSessionId: sessionId,
            seedEntries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Good evening.'),
              wireAssistantEntry(id: 'a1', text: 'A quiet room awaits.'),
            ],
          ),
        ))!;
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapApp(
            brightness: Brightness.light,
            platform: TargetPlatform.android,
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // At rest in an active Room chat: RoomFooterMark is NOT mounted (0 dp).
        expect(find.byType(RoomFooterMark), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsNothing,
        );

        final buildsBeforePeek = ChatScreen.debugTimelineBuildCount;

        // Pull upward past the bottom boundary of the reverse:true timeline
        // on Android ClampingScrollPhysics -> OverscrollNotification (< 0)
        // reveals the tucked whisper peek band without rebuilding timeline.
        final listFinder = find.byType(ListView);
        expect(listFinder, findsOneWidget);
        final listCenter = tester.getCenter(listFinder);
        final peekGesture = await tester.startGesture(listCenter);
        await peekGesture.moveBy(const Offset(0.0, -30.0));
        await tester.pump();
        await peekGesture.moveBy(const Offset(0.0, -70.0));
        await tester.pump();

        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsOneWidget,
        );
        expect(find.byType(RoomFooterMark), findsOneWidget);
        expect(find.text('quiet midnight tea'), findsOneWidget);
        expect(ChatScreen.debugTimelineBuildCount, buildsBeforePeek);

        // Release -> springs smoothly back to 0.0 and unmounts peek band.
        await peekGesture.up();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsNothing,
        );
        expect(find.byType(RoomFooterMark), findsNothing);
        expect(ChatScreen.debugTimelineBuildCount, buildsBeforePeek);

        // Switching from Room Mode to Studio Mode while overscroll peek is
        // actively held must NOT throw setState()-during-build and hides cleanly.
        final modeSwitchPeek = await tester.startGesture(listCenter);
        await modeSwitchPeek.moveBy(const Offset(0.0, -30.0));
        await tester.pump();
        await modeSwitchPeek.moveBy(const Offset(0.0, -70.0));
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsOneWidget,
        );
        await rig.controller.setUiMode(PdaSettings.uiModeStudio);
        await tester.pump();
        await modeSwitchPeek.up();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Pre-composer tray height subtracts soft keyboard viewInsets.bottom cleanly',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final searchController = TextEditingController();
        final searchFocusNode = FocusNode();
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          searchController.dispose();
          searchFocusNode.dispose();
          playback.dispose();
        });

        const keyboardHeight = 320.0;
        await tester.pumpWidget(
          _wrapApp(
            viewInsetBottom: keyboardHeight,
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  final roomStyle = RoomStyle.fromPack(
                    null,
                    brightness: Theme.of(context).brightness,
                  );
                  final surface = context.surfaceThemeFor(
                    isRoomMode: false,
                    roomStyle: roomStyle,
                  );
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: HomeOmnibar(
                      surface: surface,
                      roomStyle: roomStyle,
                      isRoomMode: false,
                      nodes: const <HubNodeInfo>[],
                      target: null,
                      textController: textController,
                      focusNode: focusNode,
                      isFocused: false,
                      isSending: false,
                      isSearchMode: false,
                      searchController: searchController,
                      searchFocusNode: searchFocusNode,
                      isTargetConstellationOpen: false,
                      attachedSessionRefs: List<WorkspaceCardItem>.generate(
                        10,
                        _sessionRef,
                      ),
                      voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                      isVoiceStarting: false,
                      voicePlaybackListenable: playback,
                      onSend: () {},
                      onEnterSearchMode: () {},
                      onExitSearchMode: () {},
                      onSearchChanged: (_) {},
                      onToggleTargetConstellation: (_) {},
                      onSelectTarget: (_) {},
                      onManageProjects: () {},
                      onRemoveAttachedRef: (_) {},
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
          ),
        );
        await tester.pumpAndSettle();

        final trayRect = tester.getRect(
          find.byKey(const ValueKey<String>('home-omnibar-staged-tray')),
        );
        final expectedCap =
            (kNarrowPhoneViewport.height - keyboardHeight) *
                SkyIslandTokens.preComposerTrayMaxHeightFraction +
            10.0;
        expect(trayRect.height, lessThanOrEqualTo(expectedCap));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
