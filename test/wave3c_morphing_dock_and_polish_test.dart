
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/widgets/chat_floating_header.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/fake_audio_bridge.dart';
import 'support/wire_fixtures.dart';

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) {
  final base = buildPolyglotTheme(
    brightness: brightness,
    accentId: 'supernova',
  );
  final surface = PolyglotSurfaceTheme.resolve(
    isRoomMode: true,
    roomStyle: brightness == Brightness.light
        ? RoomStyle.editorialLight
        : RoomStyle.editorialNight,
    colors: base.extension<PolyglotColors>()!,
  );
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: base.copyWith(
        extensions: <ThemeExtension<dynamic>>[
          base.extension<PolyglotColors>()!,
          surface,
        ],
      ),
      home: disableAnimations
          ? MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: child,
            )
          : child,
    ),
  );
}

void main() {
  group('Wave 3C-A (Upgraded Baton 1): SkyIslandSoloComposer state machine & reduced motion', () {
    test('SoloComposerCompassSolver.resolveMode and computeVoiceRmsLevel are deterministic', () {
      expect(
        SoloComposerCompassSolver.resolveMode(
          isRecording: false,
          isHandsFree: false,
          hasDraftOrContext: false,
          isFocused: false,
        ),
        SoloComposerMode.idle,
      );
      expect(
        SoloComposerCompassSolver.resolveMode(
          isRecording: false,
          isHandsFree: false,
          hasDraftOrContext: true,
          isFocused: false,
        ),
        SoloComposerMode.typing,
      );
      expect(
        SoloComposerCompassSolver.resolveMode(
          isRecording: false,
          isHandsFree: false,
          hasDraftOrContext: false,
          isFocused: true,
        ),
        SoloComposerMode.typing,
      );
      expect(
        SoloComposerCompassSolver.resolveMode(
          isRecording: true,
          isHandsFree: false,
          hasDraftOrContext: true,
          isFocused: true,
        ),
        SoloComposerMode.recording,
      );
      expect(
        SoloComposerCompassSolver.resolveMode(
          isRecording: true,
          isHandsFree: true,
          hasDraftOrContext: false,
          isFocused: false,
        ),
        SoloComposerMode.handsFree,
      );

      expect(SoloComposerCompassSolver.computeVoiceRmsLevel(const <int>[]), 0.0);
      expect(
        SoloComposerCompassSolver.computeVoiceRmsLevel(const <int>[10, 40, 80, 100]),
        closeTo(0.575, 1e-6),
      );
      expect(
        SoloComposerCompassSolver.computeVoiceRmsLevel(const <int>[200, 200]),
        1.0,
      );
    });

    testWidgets(
      'Morphs in-place across resting <-> typing <-> recording <-> hands-free with ephemeral Stop Pebble and honors disableAnimations',
      (tester) async {
        final textCtrl = TextEditingController();
        final focusNode = FocusNode();
        final playbackNotifier = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textCtrl.dispose();
          focusNode.dispose();
          playbackNotifier.dispose();
        });

        const isRoomMode = true;
        var isRunning = false;
        var canceled = 0;
        var sentVoice = 0;
        var stagedVoice = 0;
        var stopped = 0;
        var snapshot = PdaVoiceRecordingSnapshot.inactive;

        Widget buildHarness({bool disableAnimations = false}) {
          final surface = PolyglotSurfaceTheme.room(RoomStyle.editorialNight);
          return _wrapApp(
            Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SkyIslandSoloComposer(
                  surface: surface,
                  roomStyle: RoomStyle.editorialNight,
                  isRoomMode: isRoomMode,
                  textController: textCtrl,
                  focusNode: focusNode,
                  isFocused: focusNode.hasFocus,
                  isRunning: isRunning,
                  isSending: false,
                  isPickingAttachment: false,
                  hasPendingAttachments: false,
                  inSideBranch: false,
                  inShellMode: false,
                  shellMode: PdaComposerShellMode.none,
                  hintText: 'Write quietly…',
                  voiceSnapshot: snapshot,
                  isVoiceStarting: false,
                  voicePlaybackListenable: playbackNotifier,
                  onPickAttachmentSource: (_) {},
                  onSend: ({dispatchModeOverride}) {},
                  onStop: () => stopped++,
                  onVoiceHoldStart: (_) {},
                  onVoicePointerMove: (_) {},
                  onVoicePointerUp: (_) {},
                  onVoicePointerCancel: (_) {},
                  onVoiceCancel: () => canceled++,
                  onVoiceSend: () => sentVoice++,
                  onVoiceStageClip: () => stagedVoice++,
                  onVoiceLockHandsFree: () {},
                ),
              ),
            ),
            disableAnimations: disableAnimations,
          );
        }

        // 1. Resting state: lone translucent Room capsule, zero resting buttons.
        await tester.pumpWidget(buildHarness());
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        expect(islandFinder, findsOneWidget);
        final restingSurface = tester.widget<SkyIslandSurface>(islandFinder);
        expect(restingSurface.radius, SkyIslandTokens.composerRoomRadius);
        expect(restingSurface.opacity, SkyIslandTokens.surfaceOpacityCrownDark);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
          findsNothing,
        );

        // 2. Typing state: entering draft firms opacity & shows quiet send glyph.
        await tester.enterText(
          find.byKey(const ValueKey<String>('solo-composer-text-field')),
          'Draft message',
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<SkyIslandSurface>(islandFinder).opacity,
          SkyIslandTokens.surfaceOpacityActiveDark,
        );
        expect(
          find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
          findsOneWidget,
        );

        // 3. Running state: Stop Pebble springs out independently & fires onStop.
        textCtrl.clear();
        focusNode.unfocus();
        await tester.pump();
        isRunning = true;
        await tester.pumpWidget(buildHarness());
        await tester.pumpAndSettle();
        final stopPebble = find.byKey(
          const ValueKey<String>('solo-composer-stop-pebble'),
        );
        expect(stopPebble, findsOneWidget);
        await tester.tap(stopPebble);
        expect(stopped, 1);

        // 4. Recording state: exterior acoustic halo + interior live ASR replace
        //    typing row cleanly inside the frosted island (zero floating caption).
        isRunning = false;
        snapshot = const PdaVoiceRecordingSnapshot(
          isRecording: true,
          elapsedMs: 4000,
          confirmedText: 'Checking live ',
          interimStash: 'transcript',
          sttConnected: true,
          livePeaks: <int>[25, 65, 85, 72],
        );
        await tester.pumpWidget(buildHarness());
        await tester.pump(const Duration(milliseconds: 60));

        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<SkyIslandAcousticHalo>(
                find.byKey(
                  const ValueKey<String>('solo-composer-acoustic-halo'),
                ),
              )
              .active,
          isTrue,
        );
        expect(find.text('00:04'), findsOneWidget);
        // Live ASR caption lives strictly INSIDE the frosted composer island!
        expect(
          find.descendant(
            of: islandFinder,
            matching: find.byKey(
              const ValueKey<String>('voice-recorder-live-caption'),
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('voice-recorder-live-caption')),
          findsOneWidget,
        );
        expect(find.byType(OutlinedButton), findsNothing);
        expect(find.byType(FilledButton), findsNothing);

        // Empty-transcript recording shows quiet minimal status copy inside island.
        snapshot = const PdaVoiceRecordingSnapshot(
          isRecording: true,
          elapsedMs: 2000,
          sttConnected: false,
          livePeaks: <int>[18, 30],
        );
        await tester.pumpWidget(buildHarness());
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('Direct audio…'), findsOneWidget);
        snapshot = snapshot.copyWith(sttConnected: true);
        await tester.pumpWidget(buildHarness());
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('Listening…'), findsOneWidget);

        // Locked hands-free gestures: swipe right sends, swipe left cancels, tap stages clip.
        snapshot = snapshot.copyWith(isLocked: true);
        await tester.pumpWidget(buildHarness());
        await tester.pump(const Duration(milliseconds: 60));
        await tester.drag(islandFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        expect(canceled, 1);
        await tester.drag(islandFinder, const Offset(90, 0));
        await tester.pumpAndSettle();
        expect(sentVoice, 1);
        await tester.tap(islandFinder);
        await tester.pumpAndSettle();
        expect(stagedVoice, 1);

        // Returning to idle settles cleanly with zero lingering tickers.
        snapshot = PdaVoiceRecordingSnapshot.inactive;
        await tester.pumpWidget(buildHarness());
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
        final settledState = tester.state<SkyIslandSoloComposerState>(
          find.byType(SkyIslandSoloComposer),
        );
        expect(settledState.isReboundAnimatingForTesting, isFalse);

        // 5. Reduced-motion compliance: zero lingering animation frames.
        final reducedSnap = ValueNotifier<PdaVoiceRecordingSnapshot>(
          const PdaVoiceRecordingSnapshot(
            isRecording: true,
            elapsedMs: 1000,
            livePeaks: <int>[50, 70],
          ),
        );
        final reducedRunning = ValueNotifier<bool>(false);
        addTearDown(() {
          reducedSnap.dispose();
          reducedRunning.dispose();
        });
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ListenableBuilder(
                  listenable: Listenable.merge(<Listenable>[
                    reducedSnap,
                    reducedRunning,
                  ]),
                  builder: (context, _) => SkyIslandSoloComposer(
                    surface: PolyglotSurfaceTheme.room(RoomStyle.editorialNight),
                    roomStyle: RoomStyle.editorialNight,
                    isRoomMode: isRoomMode,
                    textController: textCtrl,
                    focusNode: focusNode,
                    isFocused: false,
                    isRunning: reducedRunning.value,
                    isSending: false,
                    isPickingAttachment: false,
                    hasPendingAttachments: false,
                    inSideBranch: false,
                    inShellMode: false,
                    shellMode: PdaComposerShellMode.none,
                    hintText: 'Write quietly…',
                    voiceSnapshot: reducedSnap.value,
                    isVoiceStarting: false,
                    voicePlaybackListenable: playbackNotifier,
                    onPickAttachmentSource: (_) {},
                    onSend: ({dispatchModeOverride}) {},
                    onStop: () => stopped++,
                    onVoiceHoldStart: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                    onVoiceCancel: () => canceled++,
                    onVoiceSend: () => sentVoice++,
                    onVoiceStageClip: () => stagedVoice++,
                    onVoiceLockHandsFree: () {},
                  ),
                ),
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();
        reducedSnap.value = PdaVoiceRecordingSnapshot.inactive;
        await tester.pump();
        await tester.pump();
        expect(tester.binding.transientCallbackCount, 0);

        reducedRunning.value = true;
        await tester.pump();
        await tester.pump();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'Preserves gesture Listener RenderObject across Studio typing -> recording and avoids overflow on 360dp phones at 1.35x text scale',
      (tester) async {
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final textCtrl = TextEditingController(text: 'Studio draft');
        final focusNode = FocusNode();
        final snapNotifier = ValueNotifier<PdaVoiceRecordingSnapshot>(
          PdaVoiceRecordingSnapshot.inactive,
        );
        final disableAnimNotifier = ValueNotifier<bool>(false);
        final playbackNotifier = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textCtrl.dispose();
          focusNode.dispose();
          snapNotifier.dispose();
          disableAnimNotifier.dispose();
          playbackNotifier.dispose();
        });

        final studioTheme = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        );
        final studioSurface = PolyglotSurfaceTheme.studio(
          studioTheme.extension<PolyglotColors>()!,
        );

        await tester.pumpWidget(
          _wrapApp(
            ValueListenableBuilder<bool>(
              valueListenable: disableAnimNotifier,
              builder: (context, disableAnim, _) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.35),
                  disableAnimations: disableAnim,
                ),
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: ValueListenableBuilder<PdaVoiceRecordingSnapshot>(
                      valueListenable: snapNotifier,
                      builder: (context, snap, _) => SkyIslandSoloComposer(
                        surface: studioSurface,
                        roomStyle: RoomStyle.editorialNight,
                        isRoomMode: false,
                        textController: textCtrl,
                        focusNode: focusNode,
                        isFocused: true,
                        isRunning: false,
                        isSending: false,
                        isPickingAttachment: false,
                        hasPendingAttachments: false,
                        inSideBranch: false,
                        inShellMode: false,
                        shellMode: PdaComposerShellMode.none,
                        hintText: 'Ask anything…',
                        voiceSnapshot: snap,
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
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listenerFinder = find.byKey(
          const ValueKey<String>('solo-composer-gesture-listener'),
        );
        expect(listenerFinder, findsOneWidget);
        final beforeRenderObject = tester.renderObject(listenerFinder);

        // Transition Studio typing -> hold recording.
        snapNotifier.value = const PdaVoiceRecordingSnapshot(
          isRecording: true,
          elapsedMs: 2500,
          livePeaks: <int>[40, 75, 90],
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        // Exact same RenderPointerListener stays mounted to preserve active pointer.
        expect(
          identical(beforeRenderObject, tester.renderObject(listenerFinder)),
          isTrue,
        );
        expect(tester.takeException(), isNull);

        disableAnimNotifier.value = true;
        await tester.pump();
        final midState = tester.state<SkyIslandSoloComposerState>(
          find.byType(SkyIslandSoloComposer),
        );
        expect(midState.isReboundAnimatingForTesting, isFalse);

        // Hands-free ribbon fits 360dp at 1.35x text scale with zero overflow.
        snapNotifier.value = const PdaVoiceRecordingSnapshot(
          isRecording: true,
          isLocked: true,
          elapsedMs: 5000,
          livePeaks: <int>[55, 80],
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Wave 3C-B: Decoupled ChatFloatingHeader & ChatScreen timeline clearance', () {
    testWidgets(
      'Renders decoupled floating orbs (zero AppBar slab), unclipped top-bar pull toggle, Studio right cluster via IslandReveal, TalkBack semantics, and dock scroll clearance',
      (tester) async {
        final bridge = FakeVoiceAudioBridge();
        final store = MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeRoom),
        );
        final controller = PdaController(
          settingsStore: store,
          voiceAudioBridge: bridge,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });
        await controller.init(autoConnect: false);

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-w3c-header',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-w3c-header',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Floating Header Session',
                'agentId': 'agy',
                'currentModelLabel': 'Gemini',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'e1',
                  'type': 'user_prompt',
                  'text': 'Hello floating world',
                  'timestamp': '2026-12-24T12:00:00Z',
                },
                <String, Object?>{
                  'id': 'e2',
                  'type': kWireAssistantMessage,
                  'text': 'Floating header and morphing dock online.',
                  'timestamp': '2026-12-24T12:00:05Z',
                },
              ],
            },
          ),
        );

        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapApp(
              ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-w3c-header',
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Zero traditional docked AppBar slab; ChatFloatingHeader owns top chrome.
          expect(find.byType(AppBar), findsNothing);
          expect(find.byType(ChatFloatingHeader), findsOneWidget);
          expect(find.byType(SkyIslandSoloComposer), findsOneWidget);

          // Zero floating Back orb; SkyIslandTopArcDial sits dead-center as a lone crown.
          expect(
            find.byKey(const ValueKey<String>('chat-back-button')),
            findsNothing,
          );
          expect(find.bySemanticsLabel('Back'), findsNothing);
          final topArcDial = find.byKey(
            const ValueKey<String>('chat-top-arc-dial'),
          );
          expect(topArcDial, findsOneWidget);
          final headerRect = tester.getRect(find.byType(ChatFloatingHeader));
          final dialRect = tester.getRect(topArcDial);
          expect(dialRect.center.dx, closeTo(headerRect.center.dx, 0.5));
          expect(
            find.byKey(const ValueKey<String>('chat-toggle-cot')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('chat-resync-button')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('chat-session-actions-btn')),
            findsNothing,
          );

          // Timeline ListView has generous top & bottom padding clearing both floating bars.
          final listView = tester.widget<ListView>(find.byType(ListView));
          final pad = listView.padding! as EdgeInsets;
          expect(pad.top, greaterThanOrEqualTo(60.0));
          expect(pad.bottom, greaterThanOrEqualTo(80.0));

          // Stage-1 drag on Top Arc dial flips to Studio cleanly.
          await tester.drag(topArcDial, const Offset(0, 72));
          await tester.pumpAndSettle();

          expect(controller.isStudioMode, isTrue);
          expect(
            find.byKey(const ValueKey<String>('chat-toggle-cot')),
            findsNothing,
          );
          expect(find.bySemanticsLabel('Back'), findsNothing);

          // Tapping Top Arc crown opens borderless SETTINGS constellation with Resync & More buoys.
          await tester.tap(topArcDial);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('settings-buoy-resync')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('settings-buoy-more')),
            findsOneWidget,
          );

          // Tapping ROOM/STUDIO flip tile inside SETTINGS switches back to Room.
          await tester.tap(
            find.byKey(const ValueKey<String>('settings-mode-flip-tile')),
          );
          await tester.pumpAndSettle();
          expect(controller.isRoomMode, isTrue);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'System back via Navigator/PopScope dismisses SETTINGS first and then pops ChatScreen cleanly',
      (tester) async {
        final bridge = FakeVoiceAudioBridge();
        final store = MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeRoom),
        );
        final controller = PdaController(
          settingsStore: store,
          voiceAudioBridge: bridge,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });
        await controller.init(autoConnect: false);

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-w3c-pop',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-w3c-pop',
                'nodeId': kLocalPhoneNodeId,
                'title': 'PopScope Chat',
                'agentId': 'agy',
                'currentModelLabel': 'Gemini',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'e1',
                  'type': kWireAssistantMessage,
                  'text': 'Ready to pop via system back.',
                  'timestamp': '2026-12-24T12:00:05Z',
                },
              ],
            },
          ),
        );

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          _wrapApp(
            Navigator(
              key: navKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(
                  body: Center(child: Text('Home Route')),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final routeFuture = navKey.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-w3c-pop',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ChatScreen), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('chat-back-button')),
          findsNothing,
        );

        // Open SETTINGS, then trigger system back — PopScope dismisses SETTINGS without popping route.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('settings-buoy-resync')),
          findsOneWidget,
        );

        await navKey.currentState!.maybePop();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('settings-buoy-resync')),
          findsNothing,
        );
        expect(find.byType(ChatScreen), findsOneWidget);

        // Next system back pops ChatScreen cleanly back to Home Route.
        await navKey.currentState!.maybePop();
        await tester.pumpAndSettle();
        await routeFuture;
        expect(find.byType(ChatScreen), findsNothing);
        expect(find.text('Home Route'), findsOneWidget);
      },
    );
  });

  group('Wave 3C-C: Organic Bio-Rhythm RoomFooterMark', () {
    final testRoomStyle = RoomStyle.fromPack(
      const PdaRoomPackData(
        ambientWhisper: 'Quiet stillness',
        footerStrokes: <PdaRoomStrokeData>[
          PdaRoomStrokeData(
            points: <({double x, double y})>[
              (x: 6.0, y: 14.0),
              (x: 11.0, y: 3.0),
              (x: 16.0, y: 14.0),
            ],
            smooth: true,
          ),
          PdaRoomStrokeData(
            points: <({double x, double y})>[
              (x: 30.0, y: 14.0),
              (x: 35.0, y: 3.0),
              (x: 40.0, y: 14.0),
            ],
            smooth: true,
          ),
        ],
      ),
      brightness: Brightness.dark,
    );

    test('RoomFooterPainter.partitionStrokeGroups splits left and right halves around horizontal center', () {
      final part = RoomFooterPainter.partitionStrokeGroups(
        testRoomStyle.footerStrokes,
        const Size(46, 16),
      );
      expect(part.leftStrokes, hasLength(1));
      expect(part.rightStrokes, hasLength(1));
      expect(part.leftPivot.dx, closeTo(11.0, 0.5));
      expect(part.leftPivot.dy, closeTo(14.0, 0.5));
      expect(part.rightPivot.dx, closeTo(35.0, 0.5));
      expect(part.rightPivot.dy, closeTo(14.0, 0.5));
    });

    testWidgets(
      'Rests at 0fps, fires asymmetric spring micro-twitch on activity & tap, runs rare idle perk, disposes timers cleanly, and obeys disableAnimations',
      (tester) async {
        // 1. Mount with animations enabled.
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: RoomFooterMark(
                  roomStyle: testRoomStyle,
                  activityPulseCount: 1,
                  lastEntryId: 'e1',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Resting silently at zero background frames.
        expect(tester.binding.transientCallbackCount, 0);
        RoomFooterPainter currentPainter() {
          final cp = tester.widget<CustomPaint>(
            find.byKey(const ValueKey<String>('room-footer-strokes')),
          );
          return cp.painter! as RoomFooterPainter;
        }

        expect(currentPainter().leftAngleRad, 0.0);
        expect(currentPainter().rightAngleRad, 0.0);

        // 2. Activity pulse triggers asymmetric twitch on one half only.
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: RoomFooterMark(
                  roomStyle: testRoomStyle,
                  activityPulseCount: 2,
                  lastEntryId: 'e2',
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 55));
        final midPulse = currentPainter();
        final leftMoved = midPulse.leftAngleRad.abs() > 0.05;
        final rightMoved = midPulse.rightAngleRad.abs() > 0.05;
        expect(leftMoved != rightMoved, isTrue);

        // Settles cleanly back to 0.0 with zero lingering ticker.
        await tester.pumpAndSettle();
        expect(currentPainter().leftAngleRad, closeTo(0.0, 0.005));
        expect(currentPainter().rightAngleRad, closeTo(0.0, 0.005));
        expect(tester.binding.transientCallbackCount, 0);

        // 3. Gentle tap triggers playful micro-twitch on the other side.
        await tester.tap(
          find.byKey(const ValueKey<String>('room-footer-mark-tap')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 55));
        final midTap = currentPainter();
        expect(
          (midTap.leftAngleRad.abs() > 0.05) !=
              (midTap.rightAngleRad.abs() > 0.05),
          isTrue,
        );
        await tester.pumpAndSettle();

        // 4. Rare idle micro-perk fires after ~16–28s and settles cleanly.
        await tester.pump(const Duration(seconds: 26));
        await tester.pump(const Duration(milliseconds: 55));
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);

        // 5. Reduced motion: zero motion & zero timers!
        final pulseNotifier = ValueNotifier<int>(2);
        addTearDown(pulseNotifier.dispose);
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: ValueListenableBuilder<int>(
                  valueListenable: pulseNotifier,
                  builder: (context, pulse, _) => RoomFooterMark(
                    roomStyle: testRoomStyle,
                    activityPulseCount: pulse,
                    lastEntryId: 'e$pulse',
                  ),
                ),
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();
        pulseNotifier.value = 3;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 55));
        expect(currentPainter().leftAngleRad, 0.0);
        expect(currentPainter().rightAngleRad, 0.0);
        expect(tester.binding.transientCallbackCount, 0);

        // Tap under disableAnimations causes zero motion.
        await tester.tap(
          find.byKey(const ValueKey<String>('room-footer-mark-tap')),
        );
        await tester.pump(const Duration(milliseconds: 55));
        expect(currentPainter().leftAngleRad, 0.0);
        expect(currentPainter().rightAngleRad, 0.0);

        // Clean dispose with zero pending timers.
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        await tester.pumpAndSettle();
      },
    );
  });

}
