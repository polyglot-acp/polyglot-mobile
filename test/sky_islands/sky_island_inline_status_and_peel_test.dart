import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/widgets/chat_floating_header.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

Widget _wrapApp({
  required Widget home,
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
  double textScale = 1.0,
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
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: home,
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
_createRig({
  List<HubRemoteSession> sessions = const <HubRemoteSession>[],
  String? seedSnapshotSessionId,
  String seedTitle = 'General Conversation',
  String seedStatus = 'idle',
  List<Map<String, Object?>> seedEntries = const <Map<String, Object?>>[],
}) async {
  final dir = Directory.systemTemp.createTempSync('sky_inline_status_peel_');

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
    sessions: sessions,
  );

  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode: localNode,
    defaultSessionId: seedSnapshotSessionId ?? 'sess-inline-1',
  );
  final bridge = FakeVoiceAudioBridge();
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Pixel Test',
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
  if (seedSnapshotSessionId != null) {
    controller.mirrorStore.handleSessionSnapshot(
      wireSnapshotEnvelope(
        nodeId: kLocalPhoneNodeId,
        sessionId: seedSnapshotSessionId,
        seq: 1,
        title: seedTitle,
        status: seedStatus,
        entries: seedEntries,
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
      // Ignore transient Windows file lock during test temp cleanup.
    }
  }
}

void main() {
  group('Fix 1 & 2 · Inline live status, clean Top Crown & inline Stop Pebble', () {
    testWidgets(
      'Thinking/working renders inside composer with zero floating status banner, zero Top Crown truncation badge, and inline Stop Pebble baseline',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-inline-live';
        final rig = await _createRig(
          seedSnapshotSessionId: sessionId,
          seedTitle: 'General Conversation',
          seedStatus: 'running',
          seedEntries: <Map<String, Object?>>[
            wireUserEntry(id: 'u1', text: 'Summarize the architecture.'),
          ],
        );
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapApp(
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));

        // 1. Zero legacy floating live-status banner above composer.
        expect(
          find.byKey(const ValueKey<String>('chat-live-status-banner')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('chat-live-status-banner-slot')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('chat-attention-status-card')),
          findsNothing,
        );

        // 2. Top Crown has full unobstructed title width (badgeText == null during thinking).
        final crownHeader = tester.widget<ChatFloatingHeader>(
          find.byType(ChatFloatingHeader),
        );
        expect(crownHeader.title, 'General Conversation');
        expect(crownHeader.badgeText, isNull);
        expect(crownHeader.statusPulsing, isTrue);

        // 3. Inline live status renders directly INSIDE the lone composer island.
        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final dotFinder = find.byKey(
          const ValueKey<String>('solo-composer-live-status-dot'),
        );
        expect(
          find.descendant(of: islandFinder, matching: dotFinder),
          findsOneWidget,
        );
        final textField = tester.widget<TextField>(
          find.byKey(const ValueKey<String>('solo-composer-text-field')),
        );
        expect(textField.decoration?.hintText, 'Thinking…');

        // 4. Typing a follow-up keeps the micro-dot quietly at the leading edge.
        await tester.enterText(
          find.byKey(const ValueKey<String>('solo-composer-text-field')),
          'Also check memory usage',
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          find.descendant(of: islandFinder, matching: dotFinder),
          findsOneWidget,
        );
        expect(find.text('Also check memory usage'), findsOneWidget);

        // 5. Stop Pebble shares the EXACT same horizontal row / vertical baseline as the composer island.
        final stopFinder = find.byKey(
          const ValueKey<String>('solo-composer-stop-pebble'),
        );
        expect(stopFinder, findsOneWidget);
        final islandRect = tester.getRect(islandFinder);
        final stopRect = tester.getRect(stopFinder);
        expect(stopRect.left, greaterThanOrEqualTo(islandRect.right));
        expect((stopRect.center.dy - islandRect.center.dy).abs(), lessThanOrEqualTo(3.0));

        // 6. Opening [PHOTOS][CAMERA][FILES] places it snugly (~8dp) directly above the composer island with ZERO 44dp vertical gap!
        await tester.enterText(
          find.byKey(const ValueKey<String>('solo-composer-text-field')),
          '',
        );
        await tester.pump(const Duration(milliseconds: 100));
        final attachDrag = await tester.startGesture(
          tester.getCenter(islandFinder) + const Offset(40, 0),
        );
        await attachDrag.moveBy(const Offset(-72, 0));
        await tester.pump(const Duration(milliseconds: 40));
        await attachDrag.up();
        await tester.pump(const Duration(milliseconds: 220));

        final attachRect = tester.getRect(
          find.byKey(const ValueKey<String>('attach-shard-photos')),
        );
        final updatedIslandRect = tester.getRect(islandFinder);
        final verticalGap = updatedIslandRect.top - attachRect.bottom;
        expect(verticalGap, greaterThanOrEqualTo(0.0));
        expect(verticalGap, lessThanOrEqualTo(16.0));

        // 7. Genuine error state still surfaces compact alert in Top Crown + attention card.
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sessionId,
            seq: 2,
            title: 'General Conversation',
            status: 'error',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Summarize the architecture.'),
            ],
          ),
        );
        await tester.pumpAndSettle();
        final errHeader = tester.widget<ChatFloatingHeader>(
          find.byType(ChatFloatingHeader),
        );
        expect(errHeader.badgeText, 'Error');
        expect(
          find.byKey(const ValueKey<String>('chat-attention-status-card')),
          findsOneWidget,
        );
        expect(stopFinder, findsNothing);
        expect(dotFinder, findsNothing);
      },
    );

    for (final brightness in const <Brightness>[
      Brightness.dark,
      Brightness.light,
    ]) {
      testWidgets(
        '360x792 ${brightness.name} viewport zero-overflow gate while running with inline status, inline Stop Pebble, and attach constellation',
        (tester) async {
          useNarrowPhoneViewport(tester);
          const sessionId = 'sess-viewport-running';
          final rig = await _createRig(
            seedSnapshotSessionId: sessionId,
            seedTitle: 'General Conversation',
            seedStatus: 'running',
            seedEntries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Run diagnostics'),
              wireToolCallEntry(
                id: 'tc1',
                title: 'flutter_analyze_workspace',
                status: 'in_progress',
              ),
            ],
          );
          // Seed 1 stashed card so SingularityMassSlot shares the narrow 360dp row alongside Stop Pebble.
          rig.controller.singularityWorkspace.collectMembers(
            <WorkspaceCardItem>[
              WorkspaceCardItem.fromHomeSession(
                nodeId: kLocalPhoneNodeId,
                nodeName: kLocalPhoneNodeName,
                sessionId: 'sess-stashed-1',
                title: 'Stashed Context',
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
            _wrapApp(
              brightness: brightness,
              disableAnimations: true,
              textScale: 1.15,
              home: ChatScreen(
                controller: rig.controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: sessionId,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final islandFinder = find.byKey(
            const ValueKey<String>('solo-composer-island'),
          );
          // Open attach constellation while running to verify tight 8dp vertical gap & zero overflow.
          final openAttach = await tester.startGesture(
            tester.getCenter(islandFinder) + const Offset(30, 0),
          );
          await openAttach.moveBy(const Offset(-68, 0));
          await tester.pump(const Duration(milliseconds: 32));
          await openAttach.up();
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('attach-shard-photos')),
            findsOneWidget,
          );

          final singleLineIslandRect = tester.getRect(islandFinder);
          final singleLineStopRect = tester.getRect(
            find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
          );
          expect(
            (singleLineStopRect.center.dy - singleLineIslandRect.center.dy)
                .abs(),
            lessThanOrEqualTo(3.0),
          );

          // Type follow-up so [dot + text + sendGlyph] + StopPebble + SingularityMassSlot all fit in 360dp.
          await tester.enterText(
            find.byKey(const ValueKey<String>('solo-composer-text-field')),
            'Verify narrowest row fit',
          );
          await tester.pumpAndSettle();

          final islandRect = tester.getRect(islandFinder);
          final stopRect = tester.getRect(
            find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
          );
          final slotRect = tester.getRect(find.byType(SingularityMassSlot));
          expect(islandRect.left, greaterThanOrEqualTo(0.0));
          expect(stopRect.left, greaterThanOrEqualTo(islandRect.right));
          expect(slotRect.left, greaterThanOrEqualTo(stopRect.right - 1.0));
          expect(slotRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
          expect(
            (stopRect.bottom - islandRect.bottom).abs(),
            lessThanOrEqualTo(4.0),
          );

          // Returning to idle restores full width & zero lingering tickers.
          rig.controller.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
              seq: 2,
              title: 'General Conversation',
              status: 'idle',
              entries: <Map<String, Object?>>[
                wireUserEntry(id: 'u1', text: 'Run diagnostics'),
              ],
            ),
          );
          await tester.pumpAndSettle();

          final idleIslandRect = tester.getRect(
            find.byKey(const ValueKey<String>('solo-composer-island')),
          );
          expect(idleIslandRect.width, greaterThan(islandRect.width + 40.0));
          expect(overflowErrors, isEmpty);
          expect(tester.binding.transientCallbackCount, 0);
        },
      );
    }
  });

  group('Fix 3 · Home instant horizontal peel unified with Chat', () {
    testWidgets(
      'Immediate horizontal drag (>= 52dp, zero hold wait) peels cleanly while vertical drag scrolls, stationary long-press opens actions, and tap opens ChatScreen',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final now = DateTime.now();
        final sessions = <HubRemoteSession>[
          for (var i = 0; i < 14; i++)
            HubRemoteSession(
              id: 'sess-feed-$i',
              nodeId: kLocalPhoneNodeId,
              title: 'Session Thread #$i',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: now.subtract(Duration(minutes: i * 10 + 1)),
            ),
        ];
        final rig = await _createRig(sessions: sessions);
        addTearDown(() => _disposeRig(rig));

        await tester.pumpWidget(
          _wrapApp(
            home: NodesSessionsScreen(controller: rig.controller),
          ),
        );
        await tester.pumpAndSettle();

        final row0 = find.byKey(
          const ValueKey<String>('home-session-row-$kLocalPhoneNodeId-sess-feed-0'),
        );
        final row1 = find.byKey(
          const ValueKey<String>('home-session-row-$kLocalPhoneNodeId-sess-feed-1'),
        );
        final listFinder = find.byKey(
          const ValueKey<String>('home-archipelago-list'),
        );

        // 1. Vertical drag scrolls the ListView cleanly without peeling.
        final row0TopBeforeScroll = tester.getTopLeft(row0).dy;
        await tester.drag(listFinder, const Offset(0, -180));
        await tester.pumpAndSettle();
        expect(rig.controller.singularityWorkspace.totalCardCount, 0);
        // Scroll back to top so row0 & row1 are visible.
        await tester.drag(listFinder, const Offset(0, 220));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(row0).dy, closeTo(row0TopBeforeScroll, 4.0));

        // 1b. Android 24dp edge-back exclusion zone (dx = 10) does NOT peel.
        final row0CenterY = tester.getCenter(row0).dy;
        final edgeDrag = await tester.startGesture(Offset(10.0, row0CenterY));
        await edgeDrag.moveBy(const Offset(72, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await edgeDrag.up();
        await tester.pumpAndSettle();
        final expectedCardId = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-feed-0',
          entryId: 'session_ref',
        );
        expect(
          find.byKey(ValueKey<String>('home-peeled-badge-$expectedCardId')),
          findsNothing,
        );

        // 2. Direct single-finger horizontal drag (52dp, ZERO 220ms wait!) peels immediately into a Floating Card.
        final peelStart = tester.getCenter(row0) - const Offset(40, 0);
        final peelGesture = await tester.startGesture(peelStart);
        await peelGesture.moveBy(const Offset(24, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await peelGesture.moveBy(const Offset(34, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await peelGesture.up();
        await tester.pumpAndSettle();

        // Card detached cleanly and stayed on Home (tap was suppressed).
        expect(find.byType(ChatScreen), findsNothing);
        expect(
          find.byKey(ValueKey<String>('home-peeled-badge-$expectedCardId')),
          findsOneWidget,
        );

        // 3. Stationary long-press (>= 380ms, < 12px drift) opens Pin/Rename/Delete actions cleanly.
        final holdGesture = await tester.startGesture(tester.getCenter(row1));
        await tester.pump(const Duration(milliseconds: 420));
        await holdGesture.up();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('home-session-action-rename')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-session-action-pin')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-session-action-delete')),
          findsOneWidget,
        );
        // Dismiss bottom sheet.
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('home-session-action-rename')),
          ),
        ).pop();
        await tester.pumpAndSettle();

        // 4. Clean tap opens ChatScreen.
        await tester.tap(row1);
        await tester.pumpAndSettle();
        expect(find.byType(ChatScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
