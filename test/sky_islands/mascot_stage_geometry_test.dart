import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mascot_controller.dart';
import 'package:polyglot_mobile/state/pda_mascot_models.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/mascot/mascot_composer_anchor.dart';
import 'package:polyglot_mobile/ui/mascot/mascot_top_curtain_actor.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_arc_dial.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_top_crown.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/wire_fixtures.dart';

final List<int> _kTestPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

PdaMascotPackConfig _buildDiskPack(Directory dir) {
  final clips = <PdaMascotSlot, PdaMascotClipSpec>{};
  for (final slot in PdaMascotSlot.values) {
    final file = File(p.join(dir.path, '${slot.jsonKey}.png'))
      ..writeAsBytesSync(_kTestPngBytes);
    final stat = file.statSync();
    clips[slot] = PdaMascotClipSpec(
      slot: slot,
      resolvedPath: file.path,
      fileLength: stat.size,
      modifiedEpochMs: stat.modified.millisecondsSinceEpoch,
    );
  }
  return PdaMascotPackConfig(
    baseSizeDp: 92.0,
    composerAlignX: 0.84,
    clips: clips,
  );
}

void main() {
  group('Mascot stage geometry & physics coupling on 360x792 viewport', () {
    testWidgets(
      'keeps sprite within 360dp bounds, responds to tap poke & island offset, preserves TopArcDial State across tug pulse, and hides on overlay/reduced motion',
      (tester) async {
        tester.view.physicalSize = const Size(360, 792);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmp = Directory.systemTemp.createTempSync('widget_mascot_stage_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final pack = _buildDiskPack(tmp);

        var now = DateTime(2026, 12, 28, 10, 0, 0);
        final mascotController = PdaMascotController(clock: () => now);
        addTearDown(mascotController.dispose);
        final islandOffset = ValueNotifier<Offset>(Offset.zero);
        addTearDown(islandOffset.dispose);
        final crownImpulseCount = ValueNotifier<int>(0);
        addTearDown(crownImpulseCount.dispose);

        void syncState({
          bool isRoomMode = true,
          bool isComposerFocused = false,
          bool hasDraftText = false,
          bool overlaysBlocking = false,
          bool disableAnimations = false,
        }) {
          mascotController.syncInput(
            PdaMascotStageInput(
              pack: pack,
              isRoomMode: isRoomMode,
              isThinking: false,
              isRateLimited429: false,
              isComposerFocused: isComposerFocused,
              hasDraftText: hasDraftText,
              whisperPeekProgress: 0.0,
              overlaysBlocking: overlaysBlocking,
              animationsDisabled: disableAnimations,
            ),
          );
        }

        syncState();

        var disableAnimations = false;
        late StateSetter setHostState;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return MaterialApp(
                theme: buildPolyglotTheme(
                  brightness: Brightness.dark,
                  accentId: 'supernova',
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(360, 792),
                    disableAnimations: disableAnimations,
                  ),
                  child: Scaffold(
                    body: Stack(
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 50,
                          child: ListenableBuilder(
                            listenable: mascotController,
                            builder: (context, _) => MascotTopCurtainActor(
                              state: mascotController.state,
                              onCrownTugImpulse: () {
                                crownImpulseCount.value++;
                              },
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          child: ValueListenableBuilder<int>(
                            valueListenable: crownImpulseCount,
                            builder: (context, pulseEpoch, _) =>
                                SkyIslandTopCrown(
                                  surface: PolyglotSurfaceTheme.room(
                                    RoomStyle.editorialNight,
                                  ),
                                  isRoomMode: true,
                                  title: 'Sample Room',
                                  statusDotColor: const Color(0xFFF0C674),
                                  statusPulsing: false,
                                  statusAttention: false,
                                  externalTugPulseEpoch: pulseEpoch,
                                  onModeChanged: (SkyIslandMode _) {},
                                  onOpenSettings: (_) {},
                                ),
                          ),
                        ),
                        Positioned(
                          left: 240,
                          bottom: 72,
                          width: 92,
                          height: 134,
                          child: ListenableBuilder(
                            listenable: mascotController,
                            builder: (context, _) => MascotComposerAnchor(
                              state: mascotController.state,
                              islandOffsetListenable: islandOffset,
                              onTap: mascotController.registerTap,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump(const Duration(milliseconds: 32));

        // Capture SkyIslandTopArcDial State identity before any tug pulse.
        final dialStateBefore = tester.state(find.byType(SkyIslandTopArcDial));

        // 1. Resting idleSit fits strictly inside 360x792 viewport.
        final tapFinder = find.byKey(const ValueKey<String>('mascot-composer-tap'));
        expect(tapFinder, findsOneWidget);
        final rect = tester.getRect(tapFinder);
        expect(rect.left, greaterThanOrEqualTo(0.0));
        expect(rect.right, lessThanOrEqualTo(360.0));
        expect(rect.bottom, lessThanOrEqualTo(792.0));
        expect(tester.takeException(), isNull);

        // 2. Composer island drag offset moves mascot sprite 1:1.
        islandOffset.value = const Offset(14.0, -6.0);
        await tester.pump();
        final shiftedRect = tester.getRect(tapFinder);
        expect(shiftedRect.left, closeTo(rect.left + 14.0, 0.5));
        expect(shiftedRect.top, closeTo(rect.top - 6.0, 0.5));
        islandOffset.value = Offset.zero;
        await tester.pump();

        // 3. Rapid double-tap escalates into tailPoked429.
        await tester.tap(tapFinder);
        await tester.pump(const Duration(milliseconds: 80));
        now = now.add(const Duration(milliseconds: 250));
        await tester.tap(tapFinder);
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          mascotController.state.composerClip?.slot,
          PdaMascotSlot.tailPoked429,
        );

        // 4. Curtain tug drops below top crown, fires impulse at 550ms, and
        // preserves SkyIslandTopArcDial State identity (never unmounts mid-pulse).
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsNothing);
        mascotController.observeUiModeEpoch(1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsOneWidget);
        expect(crownImpulseCount.value, 0);

        await tester.pump(const Duration(milliseconds: 500));
        expect(crownImpulseCount.value, 1);
        await tester.pump(const Duration(milliseconds: 32));
        expect(
          identical(
            dialStateBefore,
            tester.state(find.byType(SkyIslandTopArcDial)),
          ),
          isTrue,
        );

        // Let cooldowns and springs settle cleanly; State identity still intact.
        await tester.pump(const Duration(milliseconds: 3000));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsNothing);
        expect(
          identical(
            dialStateBefore,
            tester.state(find.byType(SkyIslandTopArcDial)),
          ),
          isTrue,
        );

        // 5. Blocking overlay retracts mascot to zero hit-test footprint.
        syncState(overlaysBlocking: true);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('mascot-composer-tap')), findsNothing);

        // 6. Reduced motion renders zero mascot widgets.
        setHostState(() => disableAnimations = true);
        syncState(overlaysBlocking: false, disableAnimations: true);
        await tester.pump();
        expect(find.byKey(const ValueKey<String>('mascot-composer-anchor')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders zero mascot widgets when PdaMascotResolvedState.hidden is supplied',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  MascotComposerAnchor(
                    state: PdaMascotResolvedState.hidden,
                    onTap: _noop,
                  ),
                  MascotTopCurtainActor(
                    state: PdaMascotResolvedState.hidden,
                    onCrownTugImpulse: _noop,
                  ),
                ],
              ),
            ),
          ),
        );
        expect(find.byKey(const ValueKey<String>('mascot-composer-anchor')), findsNothing);
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsNothing);
      },
    );

    testWidgets(
      'SkyIslandSoloComposer defers islandOffsetNotifier sync during build phase when disableAnimations toggles mid-rebound',
      (tester) async {
        final textController = TextEditingController();
        final focusNode = FocusNode();
        final playbackNotifier = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        final islandOffsetNotifier = ValueNotifier<Offset>(Offset.zero);
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          playbackNotifier.dispose();
          islandOffsetNotifier.dispose();
        });

        var disableAnimations = false;
        late StateSetter setHostState;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return MaterialApp(
                theme: buildPolyglotTheme(
                  brightness: Brightness.dark,
                  accentId: 'supernova',
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: kNarrowPhoneViewport,
                    disableAnimations: disableAnimations,
                  ),
                  child: Scaffold(
                    body: Stack(
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: SkyIslandSoloComposer(
                            surface: PolyglotSurfaceTheme.room(
                              RoomStyle.editorialNight,
                            ),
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
                            hintText: 'Write…',
                            voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
                            isVoiceStarting: false,
                            voicePlaybackListenable: playbackNotifier,
                            islandOffsetNotifier: islandOffsetNotifier,
                            onPickAttachmentSource: (_) {},
                            onSend: ({dispatchModeOverride}) {},
                            onStop: _noop,
                            onVoiceHoldStart: (_) {},
                            onVoicePointerMove: (_) {},
                            onVoicePointerUp: (_) {},
                            onVoicePointerCancel: (_) {},
                            onVoiceCancel: _noop,
                            onVoiceSend: _noop,
                            onVoiceStageClip: _noop,
                            onVoiceLockHandsFree: _noop,
                          ),
                        ),
                        // Sibling listener mirroring MascotComposerAnchor
                        // subscribing to islandOffsetNotifier during build.
                        Positioned(
                          right: 16,
                          bottom: 80,
                          child: ValueListenableBuilder<Offset>(
                            valueListenable: islandOffsetNotifier,
                            builder: (context, offset, _) => SizedBox(
                              width: 10,
                              height: 10,
                              key: ValueKey<String>('offset-${offset.dx.round()}'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();

        // Drag the composer island horizontally, release to trigger spring
        // rebound, then flip disableAnimations during build (didChangeDependencies).
        final islandCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('solo-composer-island')),
        );
        final gesture = await tester.startGesture(islandCenter);
        await gesture.moveBy(const Offset(42, 0));
        await tester.pump();
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 16));

        setHostState(() => disableAnimations = true);
        await tester.pump();
        await tester.pump();

        expect(islandOffsetNotifier.value, Offset.zero);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ChatScreen on 360x792 enforces geometry & safe areas, couples symmetric MCP room<->studio curtain tug, ducks under Settings, and handles live workspace toggle & dispose cleanly',
      (tester) async {
        tester.view.physicalSize = kNarrowPhoneViewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmp = Directory.systemTemp.createTempSync('chat_mascot_360_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final mascotDir = Directory(p.join(tmp.path, 'mascot'))
          ..createSync(recursive: true);
        for (final slot in PdaMascotSlot.values) {
          File(p.join(mascotDir.path, '${slot.jsonKey}.png'))
              .writeAsBytesSync(_kTestPngBytes);
        }
        final packFile = File(p.join(tmp.path, 'room_pack.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'mascot': <String, Object?>{
                'enabled': true,
                'assetsDir': 'mascot',
                'clips': <String, Object?>{
                  for (final slot in PdaMascotSlot.values)
                    slot.jsonKey: '${slot.jsonKey}.png',
                },
              },
            }),
          );

        Future<(PdaController, Rect)> mountAndMeasure({
          required bool withMascotPack,
          bool spatialWorkspaceEnabled = false,
        }) async {
          final loader = PdaRoomPackLoader(
            candidateFilesOverride: () async =>
                withMascotPack ? <File>[packFile] : const <File>[],
          );
          await tester.runAsync(loader.reloadIfChanged);
          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              PdaSettings(
                serverUrl: 'https://hub.example.com',
                token: 'pgt_example0001',
                deviceName: 'Test Phone',
                uiMode: PdaSettings.uiModeRoom,
                spatialWorkspaceEnabled: spatialWorkspaceEnabled,
              ),
            ),
            voiceStore: PdaVoiceStore(directoryProvider: () async => tmp),
            voiceAudioBridge: FakeVoiceAudioBridge(),
            voiceSecretStore: MemoryPdaVoiceSecretStore(),
            knowledgeSupportDirProvider: () async => tmp,
            roomPackLoader: loader,
            autoReconnect: false,
            enableLocalAcpd: false,
          );
          await tester.runAsync(() => controller.init(autoConnect: false));
          controller.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-mascot-1',
              seq: 1,
              title: 'Sample Room',
              status: 'idle',
            ),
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
                home: MediaQuery(
                  data: const MediaQueryData(
                    size: kNarrowPhoneViewport,
                    padding: EdgeInsets.only(top: 44, bottom: 24),
                    viewPadding: EdgeInsets.only(top: 44, bottom: 24),
                  ),
                  child: ChatScreen(
                    controller: controller,
                    nodeId: kLocalPhoneNodeId,
                    sessionId: 'sess-mascot-1',
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final composerRect = tester.getRect(
            find.byKey(const ValueKey<String>('solo-composer-island')),
          );
          return (controller, composerRect);
        }

        final (plainController, plainComposerRect) = await mountAndMeasure(
          withMascotPack: false,
        );
        expect(
          find.byKey(const ValueKey<String>('mascot-composer-anchor')),
          findsNothing,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        plainController.dispose();

        final (mascotController, mascotComposerRect) = await mountAndMeasure(
          withMascotPack: true,
          spatialWorkspaceEnabled: true,
        );
        addTearDown(mascotController.dispose);

        // 1. Single-line empty composer height is strictly invariant.
        expect(mascotComposerRect.height, closeTo(plainComposerRect.height, 0.5));

        // 2. Mascot sits cleanly within horizontal & vertical safe areas,
        // anchored at the composer island rim.
        final tapFinder = find.byKey(
          const ValueKey<String>('mascot-composer-tap'),
        );
        expect(tapFinder, findsOneWidget);
        final mascotRect = tester.getRect(tapFinder);
        expect(mascotRect.left, greaterThanOrEqualTo(0.0));
        expect(mascotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
        expect(mascotRect.top, greaterThanOrEqualTo(44.0));
        expect(
          mascotRect.bottom,
          lessThanOrEqualTo(kNarrowPhoneViewport.height - 24.0),
        );
        expect(
          (mascotRect.bottom - mascotComposerRect.top).abs(),
          lessThanOrEqualTo(16.0),
        );

        // 3. Opening real Settings Constellation via top arc dial ducks mascot away.
        await tester.tap(find.byKey(const ValueKey<String>('chat-top-arc-dial')));
        await tester.pumpAndSettle();
        expect(tapFinder, findsNothing);
        expect(tester.takeException(), isNull);

        // Dismiss Settings Constellation -> idleSit springs back cleanly.
        await tester.tap(find.text('SETTINGS'));
        await tester.pumpAndSettle();
        expect(tapFinder, findsOneWidget);

        // 4. Symmetric MCP transitions: room -> studio AND studio -> room both
        // drop the top curtain actor inside safe area beneath the crown.
        await mascotController.setUiModeFromMcp(mode: 'studio');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        final curtainFinder = find.byKey(
          const ValueKey<String>('mascot-top-curtain-actor'),
        );
        expect(curtainFinder, findsOneWidget);
        final studioCurtainRect = tester.getRect(curtainFinder);
        expect(studioCurtainRect.top, greaterThanOrEqualTo(44.0));
        expect(studioCurtainRect.left, greaterThanOrEqualTo(0.0));
        expect(
          studioCurtainRect.right,
          lessThanOrEqualTo(kNarrowPhoneViewport.width),
        );
        await tester.pump(const Duration(milliseconds: 2800));
        await tester.pumpAndSettle();
        expect(curtainFinder, findsNothing);

        await mascotController.setUiModeFromMcp(mode: 'room');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(curtainFinder, findsOneWidget);
        // Single-character invariant: composer mascot ducks away while top
        // curtain actor is active.
        await tester.pump(const Duration(milliseconds: 600));
        expect(tapFinder, findsNothing);
        await tester.pump(const Duration(milliseconds: 2200));
        await tester.pumpAndSettle();
        expect(curtainFinder, findsNothing);

        // 4b. Running state (Stop Pebble visible): thinkingTea stays strictly
        // inside the narrowed glass composer island right edge.
        mascotController.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-mascot-1',
            seq: 2,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'running',
                'activityState': 'thinking',
              },
            ],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        final runningComposerRect = tester.getRect(
          find.byKey(const ValueKey<String>('solo-composer-island')),
        );
        final thinkingMascotRect = tester.getRect(tapFinder);
        expect(
          thinkingMascotRect.right,
          lessThanOrEqualTo(runningComposerRect.right + 1.0),
        );
        mascotController.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-mascot-1',
            seq: 3,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          ),
        );
        await tester.pumpAndSettle();

        // 5. Toggling spatialWorkspaceEnabled true -> false -> true live and
        // disposing ChatScreen never touches a disposed deckOpenListenable (R3).
        await mascotController.setSpatialWorkspaceEnabled(false);
        await tester.pumpAndSettle();
        await mascotController.setSpatialWorkspaceEnabled(true);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  });
}

void _noop() {}
