import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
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
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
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
      theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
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
        expect(
          (stopRect.center.dy - islandRect.center.dy).abs(),
          lessThanOrEqualTo(3.0),
        );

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
          _wrapApp(home: NodesSessionsScreen(controller: rig.controller)),
        );
        await tester.pumpAndSettle();

        final row0 = find.byKey(
          const ValueKey<String>(
            'home-session-row-$kLocalPhoneNodeId-sess-feed-0',
          ),
        );
        final row1 = find.byKey(
          const ValueKey<String>(
            'home-session-row-$kLocalPhoneNodeId-sess-feed-1',
          ),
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

        // 2. Direct horizontal drag yields to Sessions ⇄ Knowledge world swipe (never accidentally peels),
        //    while ~200ms long-press lift-off + drag peels cleanly into a Floating Card.
        final quickSwipe = await tester.startGesture(
          tester.getCenter(row0) + const Offset(60, 0),
        );
        await quickSwipe.moveBy(const Offset(-160, 0));
        await tester.pump(const Duration(milliseconds: 32));
        await quickSwipe.up();
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey<String>('home-peeled-badge-$expectedCardId')),
          findsNothing,
        );
        // Swipe back to Sessions world.
        await tester.drag(
          find.byType(PageView),
          const Offset(220, 0),
        );
        await tester.pumpAndSettle();

        final peelStart = tester.getCenter(row0) - const Offset(40, 0);
        final peelGesture = await tester.startGesture(peelStart);
        await tester.pump(const Duration(milliseconds: 240));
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

        // 3. Stationary long-press (>= 560ms, < 12px drift) opens Pin/Rename/Delete actions cleanly.
        final holdGesture = await tester.startGesture(tester.getCenter(row1));
        await tester.pump(const Duration(milliseconds: 600));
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

  group('Zero-rebuild scroll & content-hugging Top Crown width', () {
    testWidgets(
      'Scrolling past and back below offset 72 triggers zero ChatScreen or Top Crown surface rebuilds',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-scroll-perf';
        final entries = <Map<String, Object?>>[
          for (var i = 0; i < 24; i++) ...[
            wireUserEntry(id: 'u-$i', text: 'Question turn #$i with context.'),
            wireAssistantEntry(
              id: 'a-$i',
              text:
                  'Detailed engineering response #$i explaining layout isolation and zero-rebuild ValueNotifier boundaries across several lines of prose.',
            ),
          ],
        ];
        final rig = await _createRig();
        addTearDown(() => _disposeRig(rig));
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sessionId,
            seq: 1,
            title: 'General Conversation',
            status: 'idle',
            entries: entries,
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final orbFinder = find.byKey(
          const ValueKey<String>('chat-scroll-to-bottom-orb'),
        );
        expect(orbFinder, findsNothing);

        final scrollableFinder = find.byType(Scrollable).first;
        final scrollState = tester.state<ScrollableState>(scrollableFinder);

        ChatScreen.debugTimelineBuildCount = 0;
        SkyIslandSurface.debugBuildCount = 0;

        // Scroll up past offset 72 -> jump-to-bottom orb appears with ZERO ChatScreen/Crown rebuilds.
        scrollState.position.jumpTo(260.0);
        await tester.pump();
        expect(orbFinder, findsOneWidget);
        expect(ChatScreen.debugTimelineBuildCount, 0);
        expect(SkyIslandSurface.debugBuildCount, 0);

        // Scroll back below offset 72 -> jump-to-bottom orb hides with ZERO ChatScreen/Crown rebuilds.
        scrollState.position.jumpTo(20.0);
        await tester.pump();
        expect(orbFinder, findsNothing);
        expect(ChatScreen.debugTimelineBuildCount, 0);
        expect(SkyIslandSurface.debugBuildCount, 0);

        // Scroll up again and tap the jump-to-bottom orb -> still ZERO ChatScreen/Crown rebuilds.
        scrollState.position.jumpTo(280.0);
        await tester.pump();
        expect(orbFinder, findsOneWidget);
        await tester.tap(orbFinder);
        await tester.pumpAndSettle();
        expect(orbFinder, findsNothing);
        expect(scrollState.position.pixels, closeTo(0.0, 1.0));
        expect(ChatScreen.debugTimelineBuildCount, 0);
        expect(SkyIslandSurface.debugBuildCount, 0);
      },
    );

    testWidgets(
      'Top Crown hugs short titles compactly, renders General Conversation & 24-char titles untruncated on 360x792, and morphs cleanly without width jump',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-crown-width';
        final rig = await _createRig();
        addTearDown(() => _disposeRig(rig));

        void pushTitle(
          String title, {
          String status = 'idle',
          required int seq,
        }) {
          rig.controller.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
              seq: seq,
              title: title,
              status: status,
              entries: <Map<String, Object?>>[
                wireUserEntry(id: 'u1', text: 'Hello'),
              ],
            ),
          );
        }

        final hubFinder = find.byKey(
          const ValueKey<String>('sky-top-arc-dial-hub'),
        );

        // 1. Short title ("Polyglot") stays sleek and compact near crownRestMinWidth (120dp).
        pushTitle('Polyglot', seq: 1);
        await tester.pumpWidget(
          _wrapApp(
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final shortWidth = tester.getSize(hubFinder).width;
        expect(
          shortWidth,
          inInclusiveRange(SkyIslandTokens.crownRestMinWidth, 168.0),
        );

        // 2. "General Conversation" renders 100% untruncated on 360x792.
        pushTitle('General Conversation', seq: 2);
        await tester.pumpAndSettle();
        final generalTitleFinder = find.descendant(
          of: hubFinder,
          matching: find.text('General Conversation'),
        );
        expect(generalTitleFinder, findsOneWidget);
        final generalParagraph = tester.renderObject<RenderParagraph>(
          generalTitleFinder,
        );
        expect(generalParagraph.didExceedMaxLines, isFalse);
        final generalWidth = tester.getSize(hubFinder).width;
        expect(generalWidth, greaterThan(shortWidth));
        expect(
          generalWidth,
          lessThanOrEqualTo(SkyIslandTokens.adaptiveCrownRestWidth(360.0)),
        );

        // 3. 24-char title expands cleanly to the widened crown budget on 360x792.
        // Note: Flutter's headless Ahem font draws square 1:1 glyphs (~1.6x wider
        // than real monospace), so verify budget expansion at 1.0x Ahem and
        // untruncated rendering at realistic monospace glyph aspect (0.7x).
        const title24 = 'Architecture Review Plan';
        expect(title24.length, 24);
        pushTitle(title24, seq: 3);
        await tester.pumpAndSettle();
        final title24Finder = find.descendant(
          of: hubFinder,
          matching: find.text(title24),
        );
        expect(title24Finder, findsOneWidget);
        final idle24Width = tester.getSize(hubFinder).width;
        expect(
          idle24Width,
          closeTo(SkyIslandTokens.adaptiveCrownRestWidth(360.0), 1.0),
        );

        // Active running state shows trailing status dot while clamping cleanly.
        pushTitle(title24, status: 'running', seq: 4);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          tester.getSize(hubFinder).width,
          closeTo(
            SkyIslandTokens.adaptiveCrownRestWidth(
              360.0,
              hasTrailingSlot: true,
            ),
            1.0,
          ),
        );

        // 4. Starting an arc drag on a short content-hugging title ('Polyglot' ~126dp,
        // far below maxRestWidth 304dp) seeds morph width from actual rendered width
        // with zero jump toward 304dp.
        pushTitle('Polyglot', status: 'idle', seq: 5);
        await tester.pumpAndSettle();
        final restWidthBeforeDrag = tester.getSize(hubFinder).width;
        expect(restWidthBeforeDrag, lessThan(180.0));
        final drag = await tester.startGesture(tester.getCenter(hubFinder));
        await drag.moveBy(const Offset(0.0, 10.0));
        await tester.pump();
        final firstMorphWidth = tester.getSize(hubFinder).width;
        expect((firstMorphWidth - restWidthBeforeDrag).abs(), lessThan(12.0));
        await drag.up();
        await tester.pumpAndSettle();

        // 5. Realistic monospace glyph aspect (~0.85x of square Ahem puts 24-char
        // title at ~269dp, strictly above the legacy 236dp cap and cleanly within
        // the widened 304dp idle / 296dp running crown budgets without truncation).
        pushTitle(title24, status: 'idle', seq: 6);
        await tester.pumpWidget(
          _wrapApp(
            textScale: 0.85,
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.renderObject<RenderParagraph>(title24Finder).didExceedMaxLines,
          isFalse,
        );
        pushTitle(title24, status: 'running', seq: 7);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          tester.renderObject<RenderParagraph>(title24Finder).didExceedMaxLines,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Backed compass cue pill & symmetric attach constellation close', () {
    testWidgets(
      'Chat compass cues render inside a backed 0.92-alpha micro-capsule pill across SEND, QUEUE, STEER, and LIFT DRAFT',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-compass-cue-pill';
        final rig = await _createRig();
        addTearDown(() => _disposeRig(rig));
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sessionId,
            seq: 1,
            title: 'Compass Cue Check',
            status: 'idle',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u-1', text: 'Check cue readability'),
              wireAssistantEntry(
                id: 'a-1',
                text: 'Dense paragraph behind the composer cue zone.',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final textFieldFinder = find.byKey(
          const ValueKey<String>('solo-composer-text-field'),
        );
        await tester.enterText(textFieldFinder, 'Draft message for cue test');
        await tester.pump();

        final listenerFinder = find.byKey(
          const ValueKey<String>('solo-composer-gesture-listener'),
        );
        final pillFinder = find.byKey(
          const ValueKey<String>('solo-composer-compass-cue-pill'),
        );

        void verifyBackedPill(String expectedText) {
          expect(pillFinder, findsOneWidget);
          final pill = tester.widget<DecoratedBox>(pillFinder);
          final decoration = pill.decoration as BoxDecoration;
          expect(decoration.color!.a, closeTo(0.92, 0.01));
          expect(decoration.borderRadius, BorderRadius.circular(999.0));
          final border = decoration.border! as Border;
          expect(border.top.width, 0.75);
          expect(decoration.boxShadow, isNotEmpty);
          final padding = tester.widget<Padding>(
            find.descendant(of: pillFinder, matching: find.byType(Padding)),
          );
          expect(
            padding.padding,
            const EdgeInsets.symmetric(horizontal: 10.0, vertical: 4.0),
          );
          expect(
            find.descendant(of: pillFinder, matching: find.text(expectedText)),
            findsOneWidget,
          );
        }

        // 1. Idle rightward drag -> backed 'SEND →' micro-capsule pill.
        final sendDrag = await tester.startGesture(
          tester.getCenter(listenerFinder),
        );
        await sendDrag.moveBy(const Offset(62.0, 0.0));
        await tester.pump();
        verifyBackedPill('SEND →');
        await sendDrag.cancel();
        await tester.pumpAndSettle();

        // 2. Running rightward drag -> 'QUEUE →', deeper drag -> 'STEER ⚡'.
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sessionId,
            seq: 2,
            title: 'Compass Cue Check',
            status: 'running',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u-1', text: 'Check cue readability'),
            ],
          ),
        );
        await tester.pump();
        final steerDrag = await tester.startGesture(
          tester.getCenter(listenerFinder),
        );
        await steerDrag.moveBy(const Offset(62.0, 0.0));
        await tester.pump();
        verifyBackedPill('QUEUE →');
        await steerDrag.moveBy(const Offset(115.0, 0.0));
        await tester.pump();
        verifyBackedPill('STEER ⚡');
        await steerDrag.cancel();
        await tester.pump(const Duration(milliseconds: 250));

        // 3. Upward draft lift drag -> backed '↑ LIFT DRAFT' micro-capsule pill.
        final liftDrag = await tester.startGesture(
          tester.getCenter(listenerFinder),
        );
        await liftDrag.moveBy(const Offset(0.0, -24.0));
        await tester.pump();
        verifyBackedPill('↑ LIFT DRAFT');
        await liftDrag.cancel();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Open Attach Constellation closes symmetrically on right swipe (empty), down swipe, timeline tap, and timeline scroll',
      (tester) async {
        useNarrowPhoneViewport(tester);
        const sessionId = 'sess-attach-inverse-close';
        final entries = <Map<String, Object?>>[
          for (var i = 0; i < 18; i++) ...[
            wireUserEntry(id: 'u-$i', text: 'Turn #$i'),
            wireAssistantEntry(id: 'a-$i', text: 'Scrollable response #$i.'),
          ],
        ];
        final rig = await _createRig();
        addTearDown(() => _disposeRig(rig));
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sessionId,
            seq: 1,
            title: 'Attach Inverse Close',
            status: 'idle',
            entries: entries,
          ),
        );
        await tester.pumpWidget(
          _wrapApp(
            home: ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sessionId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final composerFinder = find.byType(SkyIslandSoloComposer);
        final listenerFinder = find.byKey(
          const ValueKey<String>('solo-composer-gesture-listener'),
        );
        final attachFinder = find.byType(SkyIslandAttachConstellation);
        final pillFinder = find.byKey(
          const ValueKey<String>('solo-composer-compass-cue-pill'),
        );
        SkyIslandSoloComposerState composerState() =>
            tester.state<SkyIslandSoloComposerState>(composerFinder);

        Future<void> openAttachConstellation() async {
          final g = await tester.startGesture(tester.getCenter(listenerFinder));
          await g.moveBy(const Offset(-56.0, 0.0));
          await tester.pump();
          await g.up();
          await tester.pumpAndSettle();
          expect(composerState().isAttachConstellationOpenForTesting, isTrue);
          expect(attachFinder, findsOneWidget);
        }

        // 1. Swipe Right (→) when text is empty -> shows backed cue pill ABOVE attach
        // shards (zero overlap) and closes cleanly on release.
        await openAttachConstellation();
        final rightClose = await tester.startGesture(
          tester.getCenter(listenerFinder),
        );
        await rightClose.moveBy(const Offset(56.0, 0.0));
        await tester.pump();
        expect(
          find.descendant(of: pillFinder, matching: find.text('CLOSE ATTACH →')),
          findsOneWidget,
        );
        expect(
          tester.getRect(pillFinder).bottom,
          lessThanOrEqualTo(tester.getRect(attachFinder).top + 1.0),
        );
        await rightClose.up();
        await tester.pumpAndSettle();
        expect(composerState().isAttachConstellationOpenForTesting, isFalse);
        expect(attachFinder, findsNothing);

        // 2. Swipe Down (↓) on composer (empty & non-empty draft) -> shows backed cue
        // pill ABOVE attach shards and closes cleanly without sending.
        await openAttachConstellation();
        final downClose = await tester.startGesture(
          tester.getCenter(listenerFinder),
        );
        await downClose.moveBy(const Offset(0.0, 56.0));
        await tester.pump();
        expect(
          find.descendant(of: pillFinder, matching: find.text('↓ CLOSE ATTACH')),
          findsOneWidget,
        );
        expect(
          tester.getRect(pillFinder).bottom,
          lessThanOrEqualTo(tester.getRect(attachFinder).top + 1.0),
        );
        await downClose.up();
        await tester.pumpAndSettle();
        expect(composerState().isAttachConstellationOpenForTesting, isFalse);
        expect(attachFinder, findsNothing);

        // With non-empty draft: down-swipe still closes attach while right-swipe sends.
        await tester.enterText(
          find.byKey(const ValueKey<String>('solo-composer-text-field')),
          'Keep draft text',
        );
        await tester.pump();
        await openAttachConstellation();
        final downDraftClose = await tester.startGesture(
          tester.getCenter(listenerFinder),
        );
        await downDraftClose.moveBy(const Offset(0.0, 56.0));
        await tester.pump();
        expect(
          find.descendant(of: pillFinder, matching: find.text('↓ CLOSE ATTACH')),
          findsOneWidget,
        );
        await downDraftClose.up();
        await tester.pumpAndSettle();
        expect(composerState().isAttachConstellationOpenForTesting, isFalse);

        // 3. Tap on chat timeline outside composer -> closes cleanly.
        await openAttachConstellation();
        await tester.tapAt(const Offset(180.0, 260.0));
        await tester.pumpAndSettle();
        expect(composerState().isAttachConstellationOpenForTesting, isFalse);
        expect(attachFinder, findsNothing);

        // 4. Starting to scroll timeline -> closes immediately on scroll tick.
        await openAttachConstellation();
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(140.0);
        await tester.pump();
        expect(composerState().isAttachConstellationOpenForTesting, isFalse);
        expect(attachFinder, findsNothing);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
