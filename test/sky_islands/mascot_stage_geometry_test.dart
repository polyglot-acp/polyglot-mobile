import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/mascot/mascot_stage.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_arc_dial.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_top_crown.dart';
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
    enabled: true,
    baseSizeDp: 92.0,
    composerAlignX: 0.84,
    clips: clips,
  );
}

void main() {
  group('Mascot stage geometry & physics coupling on 360x792 viewport', () {
    testWidgets(
      'keeps sprite within 360dp bounds, responds to tap poke & island offset, hides on overlay/reduced motion, and pulses top crown on curtain tug',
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

        // 4. Curtain tug drops below top crown and fires crown tug impulse at 550ms.
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsNothing);
        mascotController.observeUiModeCue(
          const PdaUiModeTransitionCue(
            epoch: 1,
            targetMode: 'studio',
            triggeredByMcp: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsOneWidget);
        expect(crownImpulseCount.value, 0);

        await tester.pump(const Duration(milliseconds: 500));
        expect(crownImpulseCount.value, 1);

        // Let cooldowns and springs settle cleanly.
        await tester.pump(const Duration(milliseconds: 3000));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('mascot-top-curtain-actor')), findsNothing);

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
        expect(SkyIslandTokens.composerHorizontalMargin, greaterThan(0));
      },
    );

    testWidgets(
      'ChatScreen on 360x792 preserves single-line composer height with mascot enabled and couples MCP mode toggle to top curtain actor',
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

        Future<(PdaController, double)> mountAndMeasure({
          required bool withMascotPack,
        }) async {
          final loader = PdaRoomPackLoader(
            candidateFilesOverride: () async =>
                withMascotPack ? <File>[packFile] : const <File>[],
          );
          await tester.runAsync(loader.reloadIfChanged);
          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              const PdaSettings(
                serverUrl: 'https://hub.example.com',
                token: 'pgt_example0001',
                deviceName: 'Test Phone',
                uiMode: PdaSettings.uiModeRoom,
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
          return (controller, composerRect.height);
        }

        final (plainController, plainHeight) = await mountAndMeasure(
          withMascotPack: false,
        );
        expect(
          find.byKey(const ValueKey<String>('mascot-composer-anchor')),
          findsNothing,
        );
        plainController.dispose();

        final (mascotController, mascotHeight) = await mountAndMeasure(
          withMascotPack: true,
        );
        addTearDown(mascotController.dispose);

        // Single-line empty composer height is strictly invariant.
        expect(mascotHeight, closeTo(plainHeight, 0.5));
        final tapFinder = find.byKey(
          const ValueKey<String>('mascot-composer-tap'),
        );
        expect(tapFinder, findsOneWidget);
        final mascotRect = tester.getRect(tapFinder);
        expect(mascotRect.left, greaterThanOrEqualTo(0.0));
        expect(mascotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));

        // MCP room -> studio switch drops top curtain actor beneath crown.
        await mascotController.setUiModeFromMcp(mode: 'studio');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          find.byKey(const ValueKey<String>('mascot-top-curtain-actor')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 2800));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('mascot-top-curtain-actor')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}

void _noop() {}
