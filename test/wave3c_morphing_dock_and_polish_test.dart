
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
import 'package:polyglot_mobile/ui/widgets/chat_floating_header.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/floating_island.dart';
import 'package:polyglot_mobile/ui/widgets/morphing_bubble_dock.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/voice_recorder_overlay.dart';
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
  group('Wave 3C-A: MorphingBubbleDock state machine, deformation & reduced motion', () {
    test('resolveMorphDockState and computeVoiceRmsLevel are deterministic', () {
      expect(
        resolveMorphDockState(
          isRecording: false,
          hasDraftOrContext: false,
          isFocused: false,
          isRunning: false,
        ),
        MorphDockState.idle,
      );
      expect(
        resolveMorphDockState(
          isRecording: false,
          hasDraftOrContext: true,
          isFocused: false,
          isRunning: false,
        ),
        MorphDockState.typing,
      );
      expect(
        resolveMorphDockState(
          isRecording: false,
          hasDraftOrContext: false,
          isFocused: true,
          isRunning: true,
        ),
        MorphDockState.typing,
      );
      expect(
        resolveMorphDockState(
          isRecording: false,
          hasDraftOrContext: false,
          isFocused: false,
          isRunning: true,
        ),
        MorphDockState.working,
      );
      expect(
        resolveMorphDockState(
          isRecording: true,
          hasDraftOrContext: true,
          isFocused: true,
          isRunning: true,
        ),
        MorphDockState.recording,
      );

      expect(computeVoiceRmsLevel(const <int>[]), 0.0);
      expect(computeVoiceRmsLevel(const <int>[10, 40, 80, 100]), closeTo(0.575, 1e-6));
      expect(computeVoiceRmsLevel(const <int>[200, 200]), 1.0);
    });

    testWidgets(
      'Morphs in-place across idle <-> typing <-> working <-> recording, supports downward tug & tap-to-lock, and honors disableAnimations',
      (tester) async {
        final textCtrl = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textCtrl.dispose();
          focusNode.dispose();
        });

        const isRoomMode = true;
        var isRunning = false;
        var locked = 0;
        var canceled = 0;
        var sentVoice = 0;
        var stopped = 0;
        var snapshot = PdaVoiceRecordingSnapshot.inactive;

        Widget buildHarness({bool disableAnimations = false}) {
          final surface = PolyglotSurfaceTheme.room(RoomStyle.editorialNight);
          return _wrapApp(
            Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: MorphingBubbleDock(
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
                  steerSelected: false,
                  hintText: 'Write quietly…',
                  voiceSnapshot: snapshot,
                  isVoiceStarting: false,
                  isVoicePointerDown: false,
                  isVoiceLiveSttReady: true,
                  onPickAttachment: () {},
                  onSend: () {},
                  onStop: () => stopped++,
                  onVoiceCancel: () => canceled++,
                  onVoiceSend: () => sentVoice++,
                  onVoiceLockHandsFree: () => locked++,
                  onVoicePointerDown: (_) {},
                  onVoicePointerMove: (_) {},
                  onVoicePointerUp: (_) {},
                  onVoicePointerCancel: (_) {},
                ),
              ),
            ),
            disableAnimations: disableAnimations,
          );
        }

        // 1. Idle state: calm floating capsule (radius 999), accent voice orb, no stacked overlay.
        await tester.pumpWidget(buildHarness());
        await tester.pumpAndSettle();

        final dockFinder = find.byKey(
          const ValueKey<String>('morphing-bubble-dock'),
        );
        expect(dockFinder, findsOneWidget);
        expect(
          tester.widget<FloatingIsland>(dockFinder).borderRadius,
          BorderRadius.circular(999),
        );
        expect(find.byType(VoiceRecorderOverlay), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('morph-dock-send-button')),
          findsNothing,
        );

        // 2. Typing state: entering draft text expands bubble in place & reveals Send orb.
        await tester.enterText(
          find.byKey(const ValueKey<String>('morph-dock-text-field')),
          'Draft message',
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<FloatingIsland>(dockFinder).borderRadius,
          BorderRadius.circular(24),
        );
        expect(
          find.byKey(const ValueKey<String>('morph-dock-send-button')),
          findsOneWidget,
        );

        // 3. Working state: clear draft & unfocus while isRunning = true.
        textCtrl.clear();
        focusNode.unfocus();
        await tester.pump();
        isRunning = true;
        await tester.pumpWidget(buildHarness());
        // Working state renders a continuously pulsing StatusDot; pump finite morph.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.widget<FloatingIsland>(dockFinder).borderRadius,
          BorderRadius.circular(26),
        );
        expect(
          find.byKey(const ValueKey<String>('morph-dock-stop-button')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('morph-dock-stop-button')),
        );
        expect(stopped, 1);

        // 4. Recording state: deforms in place inside the exact same FloatingIsland.
        isRunning = false;
        snapshot = const PdaVoiceRecordingSnapshot(
          isRecording: true,
          elapsedMs: 4000,
          confirmedText: 'Checking live ',
          interimStash: 'waveform',
          sttConnected: true,
          livePeaks: <int>[25, 65, 85, 72],
        );
        await tester.pumpWidget(buildHarness());
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.byType(VoiceRecorderOverlay), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('morph-dock-recording-panel')),
          findsOneWidget,
        );
        expect(find.text('0:04'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('voice-recorder-live-caption')),
          findsOneWidget,
        );

        // Tap-to-lock affordance fires callback.
        await tester.tap(
          find.byKey(const ValueKey<String>('voice-tap-lock-button')),
        );
        expect(locked, 1);

        // Locked hands-free buttons render inside the same island.
        snapshot = snapshot.copyWith(isLocked: true);
        await tester.pumpWidget(buildHarness());
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(
          find.byKey(const ValueKey<String>('voice-locked-cancel')),
        );
        expect(canceled, 1);
        await tester.tap(
          find.byKey(const ValueKey<String>('voice-locked-send')),
        );
        expect(sentVoice, 1);

        // Returning to idle springs cleanly back to exact identity scale with zero lingering tickers.
        snapshot = PdaVoiceRecordingSnapshot.inactive;
        await tester.pumpWidget(buildHarness());
        await tester.pumpAndSettle();
        expect(
          tester.widget<FloatingIsland>(dockFinder).borderRadius,
          BorderRadius.circular(999),
        );
        expect(tester.binding.transientCallbackCount, 0);
        final dynamic settledState = tester.state(
          find.byType(MorphingBubbleDock),
        );
        expect((settledState.deformValueForTesting as double).abs(), lessThanOrEqualTo(0.001));
        expect(settledState.isDeformAnimatingForTesting, isFalse);

        // 5. Reduced-motion compliance: zero animation duration & zero spring rebound frames.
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
                  builder: (context, _) => MorphingBubbleDock(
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
                    steerSelected: false,
                    hintText: 'Write quietly…',
                    voiceSnapshot: reducedSnap.value,
                    isVoiceStarting: false,
                    isVoicePointerDown: false,
                    isVoiceLiveSttReady: true,
                    onPickAttachment: () {},
                    onSend: () {},
                    onStop: () => stopped++,
                    onVoiceCancel: () => canceled++,
                    onVoiceSend: () => sentVoice++,
                    onVoiceLockHandsFree: () => locked++,
                    onVoicePointerDown: (_) {},
                    onVoicePointerMove: (_) {},
                    onVoicePointerUp: (_) {},
                    onVoicePointerCancel: (_) {},
                  ),
                ),
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<FloatingIsland>(dockFinder).duration,
          Duration.zero,
        );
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
      'Preserves voice Listener RenderObject across Studio typing -> recording and avoids overflow on 360dp phones at 1.35x text scale',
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
        addTearDown(() {
          textCtrl.dispose();
          focusNode.dispose();
          snapNotifier.dispose();
          disableAnimNotifier.dispose();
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
                      builder: (context, snap, _) => MorphingBubbleDock(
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
                        steerSelected: false,
                        hintText: 'Ask anything…',
                        voiceSnapshot: snap,
                        isVoiceStarting: false,
                        isVoicePointerDown: snap.isRecording,
                        isVoiceLiveSttReady: true,
                        onPickAttachment: () {},
                        onSend: () {},
                        onStop: () {},
                        onVoiceCancel: () {},
                        onVoiceSend: () {},
                        onVoiceLockHandsFree: () {},
                        onVoicePointerDown: (_) {},
                        onVoicePointerMove: (_) {},
                        onVoicePointerUp: (_) {},
                        onVoicePointerCancel: (_) {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final micFinder = find.byKey(
          const ValueKey<String>('chat-voice-mic-button'),
        );
        expect(micFinder, findsOneWidget);
        final beforeRenderObject = tester.renderObject(micFinder);

        // Transition Studio typing (Send orb visible) -> hold recording (Send orb removed).
        snapNotifier.value = const PdaVoiceRecordingSnapshot(
          isRecording: true,
          elapsedMs: 2500,
          livePeaks: <int>[40, 75, 90],
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        // Exact same RenderPointerListener must stay mounted to preserve active drag pointer.
        expect(
          identical(beforeRenderObject, tester.renderObject(micFinder)),
          isTrue,
        );
        expect(tester.takeException(), isNull);

        // Flipping disableAnimations mid-spring stops and zeroes deformation immediately.
        disableAnimNotifier.value = true;
        await tester.pump();
        final dynamic midState = tester.state(find.byType(MorphingBubbleDock));
        expect(midState.isDeformAnimatingForTesting, isFalse);
        expect(midState.deformValueForTesting, 0.0);

        // Locked action row must also fit 360dp at 1.35x text scale with zero RenderFlex overflow.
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
          expect(find.byType(MorphingBubbleDock), findsOneWidget);
          expect(find.byType(VoiceRecorderOverlay), findsNothing);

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
