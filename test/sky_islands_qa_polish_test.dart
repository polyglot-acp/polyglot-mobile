import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_islands.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/fake_audio_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

const Size _kNarrowViewport = Size(360.0, 792.0);

final class _QaPolishRig {
  _QaPolishRig({
    required this.dir,
    required this.engineHarness,
    required this.audioBridge,
    required this.controller,
  });

  final Directory dir;
  final FakeLocalEngineHarness engineHarness;
  final FakeVoiceAudioBridge audioBridge;
  final PdaController controller;

  static const String sessionId = 'sess-qa-polish';

  static Future<_QaPolishRig> create({
    String title = 'Architecture Review & Deep Dive',
    String status = 'idle',
  }) async {
    final dir = Directory.systemTemp.createTempSync('polyglot_sky_qa_polish_');
    final engineHarness = FakeLocalEngineHarness(supportDir: dir);
    final audioBridge = FakeVoiceAudioBridge();
    final controller = PdaController(
      settingsStore: MemoryPdaSettingsStore(
        const PdaSettings(
          serverUrl: 'https://hub.example.com',
          token: 'pgt_example0001',
          uiMode: PdaSettings.uiModeRoom,
        ),
      ),
      localAcpdService: engineHarness.service,
      voiceAudioBridge: audioBridge,
      voiceSecretStore: MemoryPdaVoiceSecretStore(),
      autoReconnect: false,
      enableLocalAcpd: true,
    );
    await controller.init(autoConnect: false);

    controller.mirrorStore.handleSessionSnapshot(
      wireSnapshotEnvelope(
        nodeId: kLocalPhoneNodeId,
        sessionId: sessionId,
        seq: 1,
        title: title,
        status: status,
        entries: <Map<String, Object?>>[
          wireUserEntry(id: 'u-1', text: 'Check 120Hz smoothness & model fission.'),
          wireAssistantEntry(
            id: 'a-1',
            text: 'Verified timeline RepaintBoundary, transient crown badge, and progressive 2x2 fission.',
          ),
        ],
        extraPayload: <String, Object?>{
          'configOptions': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'model',
              'category': 'model',
              'name': 'Model',
              'currentValue': 'orch-neon',
              'options': const <Map<String, Object?>>[
                <String, Object?>{'value': 'orch-neon', 'name': 'Orchestrator (Neon)'},
                <String, Object?>{'value': 'orch-carbon', 'name': 'Orchestrator (Carbon)'},
                <String, Object?>{'value': 'gemini-neon', 'name': 'Gemini Neon'},
                <String, Object?>{'value': 'gemini-carbon', 'name': 'Gemini Carbon'},
                <String, Object?>{'value': 'gemini-helium', 'name': 'Gemini Helium'},
                <String, Object?>{'value': 'gemini-hydrogen', 'name': 'Gemini Hydrogen'},
                <String, Object?>{'value': 'claude-opus', 'name': 'Claude Opus 5.5'},
                <String, Object?>{'value': 'claude-sonnet', 'name': 'Claude Sonnet 5'},
              ],
            },
            <String, Object?>{
              'id': 'reasoning_effort',
              'category': 'thought_level',
              'name': 'Reasoning Effort',
              'currentValue': 'medium',
              'options': const <Map<String, Object?>>[
                <String, Object?>{'value': 'low', 'name': 'Low'},
                <String, Object?>{'value': 'medium', 'name': 'Medium'},
                <String, Object?>{'value': 'high', 'name': 'High'},
              ],
            },
          ],
        },
      ),
    );

    return _QaPolishRig(
      dir: dir,
      engineHarness: engineHarness,
      audioBridge: audioBridge,
      controller: controller,
    );
  }

  void dispose() {
    controller.dispose();
    audioBridge.dispose();
    engineHarness.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

Widget _wrapChat({
  required PdaController controller,
  required String sessionId,
  Brightness brightness = Brightness.dark,
  Size viewport = _kNarrowViewport,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: viewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: child!,
      ),
      home: ChatScreen(
        controller: controller,
        nodeId: kLocalPhoneNodeId,
        sessionId: sessionId,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Sky Islands QA Polish · Pure contracts', () {
    test(
      'adaptiveCrownRestWidth leaves clean edge margins on 360dp phone and caps on tablet',
      () {
        expect(SkyIslandTokens.adaptiveCrownRestWidth(360.0), 304.0);
        expect(
          SkyIslandTokens.adaptiveCrownRestWidth(360.0, hasTrailingSlot: true),
          296.0,
        );
        expect(
          SkyIslandTokens.adaptiveCrownRestWidth(768.0),
          SkyIslandTokens.crownRestMaxWidth,
        );
        expect(
          SkyIslandTokens.adaptiveCrownRestWidth(160.0),
          SkyIslandTokens.crownRestMinWidth,
        );
      },
    );

    test('formatShardLabel prevents identical truncation across sibling models', () {
      final orchNeon = SkyFissionGeometrySolver.formatShardLabel(
        'Orchestrator (Neon)',
      );
      final orchCarbon = SkyFissionGeometrySolver.formatShardLabel(
        'Orchestrator (Carbon)',
      );
      expect(orchNeon.kicker, 'ORCH');
      expect(orchNeon.title, 'Neon');
      expect(orchCarbon.kicker, 'ORCH');
      expect(orchCarbon.title, 'Carbon');

      final opus = SkyFissionGeometrySolver.formatShardLabel('Claude Opus 5.5');
      expect(opus.kicker, 'CLAUDE');
      expect(opus.title, 'Opus 5.5');

      final gemini = SkyFissionGeometrySolver.formatShardLabel('Gemini Neon');
      expect(gemini.kicker, 'GEMINI');
      expect(gemini.title, 'Neon');
    });
  });

  group('Sky Islands QA Polish · 360x792 Light & Dark Gate', () {
    for (final brightness in const <Brightness>[
      Brightness.light,
      Brightness.dark,
    ]) {
      testWidgets(
        '5-point polish end-to-end (${brightness.name}): adaptive transient crown, 0 timeline rebuilds, 2x2 model fission + focus hide, scrim & buoy backing',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final rig = await _QaPolishRig.create();
          addTearDown(rig.dispose);

          await tester.pumpWidget(
            _wrapChat(
              controller: rig.controller,
              sessionId: _QaPolishRig.sessionId,
              brightness: brightness,
            ),
          );
          await tester.pumpAndSettle();

          // 1. Content-hugging crown width (bounded by 120..304dp on 360dp) + hidden ROOM/STUDIO badge at rest.
          final hubFinder = find.byKey(
            const ValueKey<String>('sky-top-arc-dial-hub'),
          );
          expect(
            tester.getSize(hubFinder).width,
            inInclusiveRange(
              SkyIslandTokens.crownRestMinWidth,
              SkyIslandTokens.adaptiveCrownRestWidth(360.0),
            ),
          );
          expect(find.text('ROOM'), findsNothing);
          expect(find.text('STUDIO'), findsNothing);
          expect(find.text('Architecture Review & Deep Dive'), findsOneWidget);

          // Timeline is isolated behind a dedicated RepaintBoundary.
          expect(
            find.byKey(const ValueKey<String>('chat-timeline-repaint-boundary')),
            findsOneWidget,
          );

          // 2. Dragging top arc & toggling SETTINGS must NOT rebuild ChatScreen's timeline rows.
          ChatScreen.debugTimelineBuildCount = 0;

          final dialCenter = tester.getCenter(hubFinder);
          final previewDrag = await tester.startGesture(dialCenter);
          await previewDrag.moveBy(const Offset(0.0, 24.0));
          await tester.pump(const Duration(milliseconds: 16));
          await previewDrag.moveBy(const Offset(0.0, 12.0));
          await tester.pump(const Duration(milliseconds: 16));
          // Cancel drag before Stage-1 commit so mode stays unchanged.
          await previewDrag.moveBy(const Offset(0.0, -32.0));
          await tester.pump(const Duration(milliseconds: 16));
          await previewDrag.up();
          await tester.pumpAndSettle();
          expect(ChatScreen.debugTimelineBuildCount, 0);

          // Open SETTINGS via tap -> 0 timeline rebuilds, and tapping MODEL
          // mid-bloom (slotT < 0.999) survives bloom settle without unmounting
          // SkyIslandFissionChoiceState or locking siblings hidden (R1).
          await tester.tap(hubFinder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 160));
          expect(ChatScreen.debugTimelineBuildCount, 0);
          expect(
            find.byKey(
              const ValueKey<String>('chat-settings-constellation-overlay'),
            ),
            findsOneWidget,
          );

          // 4. Progressive 2x2 Model Fission (8 models -> 3 + MORE (+5)) + sibling focus hide.
          await tester.tap(
            find.byKey(const ValueKey<String>('settings-model-fission')),
          );
          await tester.pumpAndSettle();

          // 3. Light-mode scrim opacity strengthened & buoy legibility backing present.
          final scrimBox = tester.widget<ColoredBox>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('chat-settings-scrim')),
              matching: find.byType(ColoredBox),
            ),
          );
          final expectedScrimAlpha = brightness == Brightness.light
              ? SkyIslandTokens.settingsScrimAlphaLight
              : SkyIslandTokens.settingsScrimAlphaDark;
          expect(scrimBox.color.a, closeTo(expectedScrimAlpha, 0.02));
          expect(
            find.byKey(const ValueKey<String>('sky-constellation-buoy-backing')),
            findsOneWidget,
          );

          // Initially 3 models + MORE (+5) with distinct double-line titles.
          expect(find.text('MORE (+5)'), findsOneWidget);
          expect(find.text('ORCH'), findsNWidgets(2));
          expect(find.text('Neon'), findsNWidgets(2)); // Orch (Neon) + Gemini Neon
          expect(find.text('Carbon'), findsOneWidget);
          expect(find.text('Opus 5.5'), findsNothing);

          // Sibling tiles & buoys fade completely to opacity 0.0 and ignore pointers.
          final modeOpacity = tester.widget<AnimatedOpacity>(
            find
                .ancestor(
                  of: find.byKey(
                    const ValueKey<String>('settings-mode-flip-tile'),
                  ),
                  matching: find.byType(AnimatedOpacity),
                )
                .first,
          );
          expect(modeOpacity.opacity, 0.0);
          final buoyOpacity = tester.widget<AnimatedOpacity>(
            find
                .ancestor(
                  of: find.byKey(
                    const ValueKey<String>('sky-constellation-buoy-backing'),
                  ),
                  matching: find.byType(AnimatedOpacity),
                )
                .first,
          );
          expect(buoyOpacity.opacity, 0.0);

          // Tap MORE (+5) -> full 8 models + LESS affordance.
          await tester.tap(
            find.byKey(const ValueKey<String>('sky-fission-shard-more')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Opus 5.5'), findsOneWidget);
          expect(find.text('Sonnet 5'), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('sky-fission-shard-less')),
            findsOneWidget,
          );

          // Tap LESS -> collapses cleanly back to 2x2.
          await tester.tap(
            find.byKey(const ValueKey<String>('sky-fission-shard-less')),
          );
          await tester.pumpAndSettle();
          expect(find.text('MORE (+5)'), findsOneWidget);
          expect(find.text('Opus 5.5'), findsNothing);

          // Pick Orchestrator (Carbon) -> re-fuses & siblings restore to 1.0,
          // with ZERO ChatScreen timeline rebuilds (optimistic config decoupled).
          ChatScreen.debugTimelineBuildCount = 0;
          await tester.tap(
            find.byKey(
              const ValueKey<String>(
                'sky-fission-shard-Orchestrator (Carbon)',
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(ChatScreen.debugTimelineBuildCount, 0);
          final restoredModeOpacity = tester.widget<AnimatedOpacity>(
            find
                .ancestor(
                  of: find.byKey(
                    const ValueKey<String>('settings-mode-flip-tile'),
                  ),
                  matching: find.byType(AnimatedOpacity),
                )
                .first,
          );
          expect(restoredModeOpacity.opacity, 1.0);

          // Switching EFFORT (tap & drag-release) and toggling BYPASS update
          // optimistically with ZERO ChatScreen timeline rebuilds.
          ChatScreen.debugTimelineBuildCount = 0;
          final effortFinder = find.byKey(
            const ValueKey<String>('settings-effort-lever'),
          );
          await tester.tap(effortFinder);
          await tester.pumpAndSettle();
          expect(ChatScreen.debugTimelineBuildCount, 0);
          expect(
            find.descendant(of: effortFinder, matching: find.text('HIGH')),
            findsOneWidget,
          );

          final effortDrag = await tester.startGesture(
            tester.getCenter(effortFinder),
          );
          await effortDrag.moveBy(const Offset(52.0, 0.0));
          await tester.pump();
          await effortDrag.up();
          await tester.pumpAndSettle();
          expect(ChatScreen.debugTimelineBuildCount, 0);
          expect(
            find.descendant(of: effortFinder, matching: find.text('MEDIUM')),
            findsOneWidget,
          );

          final bypassFinder = find.byKey(
            const ValueKey<String>('settings-bypass-flip-tile'),
          );
          await tester.tap(bypassFinder);
          await tester.pumpAndSettle();
          expect(ChatScreen.debugTimelineBuildCount, 0);
          expect(
            find.descendant(of: bypassFinder, matching: find.text('BYPASS')),
            findsOneWidget,
          );

          // Close SETTINGS via crown collapse -> 0 timeline rebuilds.
          ChatScreen.debugTimelineBuildCount = 0;
          await tester.tap(
            find.byKey(const ValueKey<String>('sky-constellation-crown-collapse')),
          );
          await tester.pumpAndSettle();
          expect(ChatScreen.debugTimelineBuildCount, 0);

          // 5. Stage-1 drag ROOM -> STUDIO reveals transient STUDIO badge for ~1.8s then collapses.
          final switchDrag = await tester.startGesture(
            tester.getCenter(hubFinder),
          );
          await switchDrag.moveBy(const Offset(0.0, 72.0));
          await tester.pump(const Duration(milliseconds: 32));
          await switchDrag.up();
          await tester.pumpAndSettle();

          expect(rig.controller.isRoomMode, isFalse);
          expect(find.text('STUDIO'), findsOneWidget);

          // After 1.8s transient window expires, STUDIO badge collapses cleanly.
          await tester.pump(SkyIslandTokens.crownModeBadgeDuration);
          await tester.pumpAndSettle();
          expect(find.text('STUDIO'), findsNothing);
          expect(find.text('ROOM'), findsNothing);

          // Zero idle tickers on the top arc dial after settling.
          final dialState = tester.state<SkyIslandTopArcDialState>(
            find.byKey(const ValueKey<String>('chat-top-arc-dial')),
          );
          expect(dialState.isTickerActiveForTesting, isFalse);
          expect(dialState.isTransientModeBadgeVisibleForTesting, isFalse);

          // Active thinking/running status lives inline inside Solo Composer so
          // the Top Crown keeps full unobstructed title width.
          rig.controller.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: _QaPolishRig.sessionId,
              seq: 2,
              title: 'Architecture Review & Deep Dive',
              status: 'running',
            ),
          );
          await tester.pump(const Duration(milliseconds: 250));
          final activeStatus = rig.controller.resolveRunStatus(
            kLocalPhoneNodeId,
            _QaPolishRig.sessionId,
          );
          expect(activeStatus.isActive, isTrue);
          expect(
            find.descendant(
              of: hubFinder,
              matching: find.text(activeStatus.label),
            ),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('solo-composer-live-status-dot')),
            findsOneWidget,
          );
          final composerField = tester.widget<TextField>(
            find.byKey(const ValueKey<String>('solo-composer-text-field')),
          );
          expect(composerField.decoration?.hintText, activeStatus.label);

          // Pending approval blocks SETTINGS latch so clearing approval does
          // not spuriously auto-open SETTINGS (R2).
          rig.controller.mirrorStore.handleApprovalRequested(
            HubEnvelope(
              type: HubMessageType.approvalRequested,
              nodeId: kLocalPhoneNodeId,
              payload: const <String, Object?>{
                'approvalId': 'req-r2-guard',
                'nodeId': kLocalPhoneNodeId,
                'sessionId': _QaPolishRig.sessionId,
                'kind': 'permission',
                'permission': <String, Object?>{
                  'toolName': 'shell',
                  'title': 'Confirm command',
                },
              },
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(hubFinder);
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            find.byKey(
              const ValueKey<String>('chat-settings-constellation-overlay'),
            ),
            findsNothing,
          );
          rig.controller.mirrorStore.handleApprovalResolved(
            HubEnvelope(
              type: HubMessageType.approvalResolved,
              nodeId: kLocalPhoneNodeId,
              payload: const <String, Object?>{
                'approvalId': 'req-r2-guard',
                'nodeId': kLocalPhoneNodeId,
                'sessionId': _QaPolishRig.sessionId,
              },
            ),
          );
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            find.byKey(
              const ValueKey<String>('chat-settings-constellation-overlay'),
            ),
            findsNothing,
          );

          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
