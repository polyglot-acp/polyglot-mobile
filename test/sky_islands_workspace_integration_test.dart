
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/settings/settings_screen.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/peelable_message_wrapper.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_deck_sheet.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_overlay_layers.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_painters.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/fake_audio_bridge.dart';
import 'support/wire_fixtures.dart';

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool isRoomMode = true,
}) {
  final base = buildPolyglotTheme(
    brightness: brightness,
    accentId: 'supernova',
  );
  final surface = PolyglotSurfaceTheme.resolve(
    isRoomMode: isRoomMode,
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
      home: child,
    ),
  );
}

void _seedSession(
  PdaController controller, {
  required String sessionId,
  required String title,
  required List<Map<String, Object?>> entries,
}) {
  controller.mirrorStore.handleSessionSnapshot(
    HubEnvelope(
      type: HubMessageType.sessionSnapshot,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'seq': 1,
        'header': <String, Object?>{
          'id': sessionId,
          'nodeId': kLocalPhoneNodeId,
          'title': title,
          'agentId': 'agy',
          'currentModelLabel': 'Gemini',
          'status': 'idle',
        },
        'entries': entries,
      },
    ),
  );
}

WorkspaceCardItem _syntheticCard(
  int index, {
  String sessionId = 'sess-alpha',
  String sessionTitle = 'Alpha Session',
}) {
  return WorkspaceCardItem(
    id: '$kLocalPhoneNodeId::$sessionId::item-$index',
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    sessionTitle: sessionTitle,
    entryId: 'item-$index',
    role: index.isEven ? 'assistant' : 'user',
    kind: index.isEven ? WorkspaceCardKind.assistant : WorkspaceCardKind.user,
    title: 'Alpha Card #$index',
    preview: 'Important context note #$index from $sessionTitle.',
    fullText: 'Important context note #$index from $sessionTitle.',
    timestamp: '10:${index.toString().padLeft(2, '0')}',
  );
}

Future<PdaController> _buildController({
  required FakeVoiceAudioBridge bridge,
  bool spatialWorkspaceEnabled = true,
  String uiMode = PdaSettings.uiModeRoom,
}) async {
  final store = MemoryPdaSettingsStore(
    PdaSettings(
      serverUrl: 'https://hub.example.com',
      token: 'pgt_example0001',
      uiMode: uiMode,
      spatialWorkspaceEnabled: spatialWorkspaceEnabled,
    ),
  );
  final controller = PdaController(
    settingsStore: store,
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('Wave 4A Integration: Zero-Lift Peel, Singularity Deck & Cross-Session Flow', () {
    testWidgets(
      'Zero-Lift horizontal peel -> Black Hole swallow keeps timeline placeholder dimmed with zero bright flash',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-peel',
          title: 'Peel Verification',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'e-peel-1',
              'type': kWireAssistantMessage,
              'text': 'Peel this exact message into the bottom-right black hole.',
              'timestamp': '2026-12-25T10:00:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-peel',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // When stash is empty, composer mass slot collapses completely to 0px.
        expect(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
          findsNothing,
        );

        final cardId = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-peel',
          entryId: 'e-peel-1',
        );
        final accentBarFinder = find.byKey(
          ValueKey<String>('peeled-accent-bar-$cardId'),
        );
        final badgeFinder = find.byKey(
          ValueKey<String>('peeled-badge-$cardId'),
        );
        expect(accentBarFinder, findsNothing);
        expect(badgeFinder, findsNothing);

        // Start a continuous Zero-Lift horizontal drag across the peel threshold
        // and carry the capsule straight into the bottom-right Black Hole.
        final msgFinder = find.textContaining('Peel this exact message');
        expect(msgFinder, findsOneWidget);
        final startPos = tester.getCenter(msgFinder);

        final gesture = await tester.startGesture(startPos);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }

        // Capsule is floating while timeline keeps lossless original text
        // accented by the 2px warm-gold bar and quiet micro-badge.
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(accentBarFinder, findsOneWidget);
        expect(badgeFinder, findsOneWidget);

        // Drag directly into the bottom-right capture throat and release.
        await gesture.moveTo(const Offset(350, 770));
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up();

        // Step frame-by-frame through the entire infall spiral and post-swallow
        // settlement: lossless accent bar MUST stay mounted on EVERY SINGLE
        // FRAME with zero flash back to unpeeled state.
        for (var frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            accentBarFinder,
            findsOneWidget,
            reason: 'Timeline lossless accent bar flickered off on frame $frame',
          );
        }

        await tester.pumpAndSettle();
        expect(controller.singularityWorkspace.totalCardCount, 1);
        expect(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
          findsOneWidget,
        );
        expect(find.text('黑洞'), findsOneWidget);
      },
    );

    testWidgets(
      'Cross-session Black Hole persistence keeps ◉ N alive across session switch while isolating floating cards',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-alpha',
          title: 'Alpha Architecture',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'a1',
              'type': kWireAssistantMessage,
              'text': 'Alpha constraint: keep release manifest HTTPS-only.',
              'timestamp': '2026-12-25T09:00:00Z',
            },
          ],
        );
        _seedSession(
          controller,
          sessionId: 'sess-beta',
          title: 'Beta Implementation',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'b1',
              'type': kWireAssistantMessage,
              'text': 'Beta draft ready for cross-session review.',
              'timestamp': '2026-12-25T09:10:00Z',
            },
          ],
        );

        // Stash 2 cards collected from Session A into App-scoped Singularity.
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(
            1,
            sessionId: 'sess-alpha',
            sessionTitle: 'Alpha Architecture',
          ),
        ]);
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(
            2,
            sessionId: 'sess-alpha',
            sessionTitle: 'Alpha Architecture',
          ),
        ]);

        final sessionIdNotifier = ValueNotifier<String>('sess-alpha');
        addTearDown(sessionIdNotifier.dispose);

        await tester.pumpWidget(
          _wrapApp(
            ValueListenableBuilder<String>(
              valueListenable: sessionIdNotifier,
              builder: (context, sid, _) => ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: sid,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Eject 1 card onto Session A's stage (↑ swipe up) so 1 floats + 1 remains in Black Hole.
        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsOneWidget);
        await tester.drag(
          find.byKey(
            ValueKey<String>(
              'deck-card-$kLocalPhoneNodeId::sess-alpha::item-2',
            ),
          ),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(controller.singularityWorkspace.totalCardCount, 1);

        // Switch active ChatScreen to Session B!
        sessionIdNotifier.value = 'sess-beta';
        await tester.pumpAndSettle();

        // Session A's floating capsule is strictly cleared (session isolated),
        // while App-scoped Black Hole stash survives with ◉ 1!
        expect(find.byType(FreeFloatingIslandCard), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
          findsOneWidget,
        );
        expect(controller.singularityWorkspace.totalCardCount, 1);

        // Open Singularity Deck inside Session B: cross-session source label
        // "Alpha Architecture" is visible, and ↑ swipe up spawns it on B.
        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();
        expect(find.text('Alpha Architecture'), findsOneWidget);

        await tester.drag(
          find.byKey(
            ValueKey<String>(
              'deck-card-$kLocalPhoneNodeId::sess-alpha::item-1',
            ),
          ),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(controller.singularityWorkspace.totalCardCount, 0);
      },
    );

    testWidgets(
      'Real「带去引用」wires Singularity Deck into native RoomQuoteStrip with zero fake KB buttons',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-quote',
          title: 'Current Chat',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'q1',
              'type': kWireAssistantMessage,
              'text': 'Ready to receive quoted cross-session context.',
              'timestamp': '2026-12-25T10:30:00Z',
            },
          ],
        );

        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(
            1,
            sessionId: 'sess-origin',
            sessionTitle: 'Origin Spec',
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-quote',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();

        // Zero-button isomorphic deck: zero legacy action buttons or stubs.
        expect(find.textContaining('沉淀入库'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('deck-crystallize-kb')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('deck-quote-all')),
          findsNothing,
        );

        // ↓ Swipe Down on the card quotes directly into bottom composer & closes deck.
        await tester.drag(
          find.byKey(
            ValueKey<String>(
              'deck-card-$kLocalPhoneNodeId::sess-origin::item-1',
            ),
          ),
          const Offset(0, 110),
        );
        await tester.pumpAndSettle();

        // Deck closes and native collapsible QuotedContextPill appears with real source-attributed context!
        expect(find.byType(SingularityDeckSheet), findsNothing);
        final quotePillFinder = find.byKey(
          const ValueKey<String>('composer-quoted-context-pill'),
        );
        expect(quotePillFinder, findsOneWidget);
        final pill = tester.widget<QuotedContextPill>(
          find.byType(QuotedContextPill),
        );
        expect(pill.segments, hasLength(1));
        expect(pill.segments.single.source, contains('Origin Spec'));
        expect(pill.segments.single.body, contains('Important context note #1'));

        final outgoing = formatPromptWithQuote(
          'Compare this plan',
          '[来自 Origin Spec] Important context note #1',
        );
        expect(outgoing, startsWith('> '));
        expect(outgoing, contains('Compare this plan'));
      },
    );

    testWidgets(
      'Singularity Deck scrolls 22 items, upward ratchet & long-press rapid-fire eject cleanly, and gold 全部喷出 launches salvo',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-salvo',
          title: 'Salvo Stress',
          entries: const <Map<String, Object?>>[],
        );

        for (var i = 1; i <= 22; i++) {
          controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
            _syntheticCard(i, sessionId: 'sess-salvo', sessionTitle: 'Salvo Stress'),
          ]);
        }

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-salvo',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final slotFinder = find.byKey(
          const ValueKey<String>('composer-mass-slot'),
        );
        expect(slotFinder, findsOneWidget);
        expect(find.text('22'), findsOneWidget);

        // 1. Upward ratchet pull (account for 18dp touch slop + 6dp + 2x28dp -> 3 cards).
        final slotCenter = tester.getCenter(slotFinder);
        final pull = await tester.startGesture(slotCenter);
        await tester.pump();
        for (var s = 0; s < 10; s++) {
          await pull.moveBy(const Offset(0, -10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await pull.up();
        await tester.pumpAndSettle();
        expect(controller.singularityWorkspace.totalCardCount, lessThanOrEqualTo(19));
        expect(find.byType(FreeFloatingIslandCard).evaluate().length, greaterThanOrEqualTo(3));

        // 2. Long-press rapid-fire (initial pop + 260ms cadence).
        final countBeforeHold = controller.singularityWorkspace.totalCardCount;
        final hold = await tester.startGesture(tester.getCenter(slotFinder));
        await tester.pump(const Duration(milliseconds: 600)); // triggers longPress
        await tester.pump(const Duration(milliseconds: 300)); // triggers 2nd pop
        await hold.up();
        await tester.pumpAndSettle();
        expect(
          controller.singularityWorkspace.totalCardCount,
          lessThanOrEqualTo(countBeforeHold - 2),
        );

        // 3. Open deck, verify zero-overflow rendering with many items, then test salvo eject.
        await tester.tap(slotFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('singularity-deck-list')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Close deck, clear stash, and seed 4 items for crisp 75ms salvo verification.
        await tester.tap(find.byKey(const ValueKey<String>('deck-close')));
        await tester.pumpAndSettle();
        controller.singularityWorkspace.clear();
        await tester.pumpAndSettle();
        expect(controller.singularityWorkspace.totalCardCount, 0);

        for (var i = 101; i <= 104; i++) {
          controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
            _syntheticCard(i, sessionId: 'sess-salvo', sessionTitle: 'Salvo Stress'),
          ]);
        }
        await tester.pumpAndSettle();

        await tester.tap(slotFinder);
        await tester.pumpAndSettle();
        tester
            .widget<SkyIslandsDeckOverlay>(find.byType(SkyIslandsDeckOverlay))
            .stageController
            .ejectAllFromSingularity();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(controller.singularityWorkspace.totalCardCount, 0);
        expect(find.byType(SingularityDeckSheet), findsNothing);
      },
    );

    testWidgets(
      'Settings toggle Spatial Workspace off completely unmounts workspace layers with zero overhead',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-toggle',
          title: 'Settings Toggle Test',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 't1',
              'type': kWireAssistantMessage,
              'text': 'Toggle Spatial Workspace off to restore classic chat.',
              'timestamp': '2026-12-25T11:00:00Z',
            },
          ],
        );
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(1, sessionId: 'sess-toggle', sessionTitle: 'Settings Toggle Test'),
        ]);

        // 1. Toggle switch off via real SettingsScreen under Runtime & Advanced.
        await tester.pumpWidget(_wrapApp(SettingsScreen(controller: controller)));
        await tester.pumpAndSettle();

        final switchFinder = find.byKey(
          const ValueKey<String>('settings-spatial-workspace-switch'),
        );
        await tester.scrollUntilVisible(
          switchFinder,
          260,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(switchFinder, findsOneWidget);
        expect(controller.spatialWorkspaceEnabled, isTrue);

        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(controller.spatialWorkspaceEnabled, isFalse);

        // 2. Mount ChatScreen while disabled: 100% zero workspace widgets mounted!
        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-toggle',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PeelableMessageWrapper), findsNothing);
        expect(find.byType(SingularityMassSlot), findsNothing);
        expect(find.byType(SkyIslandsPhysicsStageOverlay), findsNothing);
        expect(find.byType(SkyIslandsDeckOverlay), findsNothing);
        expect(find.byType(GravitationalLensBackdrop), findsNothing);
        expect(tester.binding.transientCallbackCount, 0);

        // 3. Re-enable dynamically -> workspace mounts cleanly again.
        await controller.setSpatialWorkspaceEnabled(true);
        await tester.pumpAndSettle();
        expect(find.byType(PeelableMessageWrapper), findsOneWidget);
        expect(find.byType(SingularityMassSlot), findsOneWidget);
        expect(find.byType(SkyIslandsPhysicsStageOverlay), findsOneWidget);
        expect(find.byType(SkyIslandsDeckOverlay), findsOneWidget);
      },
    );

    testWidgets(
      'FreeFloatingIslandCard supports 2-finger pinch-apart split and disables outer double-tap while expanded',
      (tester) async {
        final base = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        );
        final surface = PolyglotSurfaceTheme.resolve(
          isRoomMode: true,
          roomStyle: RoomStyle.editorialNight,
          colors: base.extension<PolyglotColors>()!,
        );

        final groupBody = SkyIslandBody(
          id: 'pinch-0',
          card: _syntheticCard(0),
          members: <WorkspaceCardItem>[_syntheticCard(0), _syntheticCard(1)],
          position: const Offset(200, 200),
        )..scale = 1.0;

        var scatteredCount = 0;
        var doubleTapCount = 0;

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: FreeFloatingIslandCard(
                  body: groupBody,
                  surface: surface,
                  isDark: true,
                  isPlayingVoice: false,
                  onToggleVoice: null,
                  onTapToggleExpand: () {},
                  onDragStart: (_) {},
                  onDragUpdate: (_) {},
                  onDragEnd: (_) {},
                  onDoubleTap: () => doubleTapCount++,
                  onScatterGroup: () => scatteredCount++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final center = tester.getCenter(find.byType(FreeFloatingIslandCard));
        final p1 = await tester.startGesture(center + const Offset(-16, 0));
        final p2 = await tester.startGesture(center + const Offset(16, 0));
        await tester.pump();
        await p1.moveBy(const Offset(-45, 0));
        await p2.moveBy(const Offset(45, 0));
        await tester.pump();
        await p1.up();
        await p2.up();
        await tester.pumpAndSettle();

        expect(scatteredCount, 1);

        // Expanded single card must disable outer double-tap so inspecting text
        // never accidentally recalls the card.
        final singleExpanded = SkyIslandBody(
          id: 'single-exp',
          card: _syntheticCard(9),
          position: const Offset(200, 200),
        )
          ..scale = 1.0
          ..isExpanded = true;

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: FreeFloatingIslandCard(
                  body: singleExpanded,
                  surface: surface,
                  isDark: true,
                  isPlayingVoice: false,
                  onToggleVoice: null,
                  onTapToggleExpand: () {},
                  onDragStart: (_) {},
                  onDragUpdate: (_) {},
                  onDragEnd: (_) {},
                  onDoubleTap: () => doubleTapCount++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cardCenter = tester.getCenter(find.byType(FreeFloatingIslandCard));
        await tester.tapAt(cardCenter);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(cardCenter);
        await tester.pumpAndSettle();
        expect(doubleTapCount, 0);
      },
    );

    testWidgets(
      'Disabling Spatial Workspace live while ChatScreen is mounted with mid-swallow infall flushes stash without crashing',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-live-off',
          title: 'Live Off Safety',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'live-1',
              'type': kWireAssistantMessage,
              'text': 'Peel and fling into black hole then toggle off mid-infall.',
              'timestamp': '2026-12-25T11:30:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-live-off',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final msgCenter = tester.getCenter(
          find.textContaining('Peel and fling into black hole'),
        );
        final gesture = await tester.startGesture(msgCenter);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);

        // Release inside Black Hole capture throat to begin infall spiral.
        await gesture.moveTo(const Offset(350, 770));
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up();
        // Advance just 2 frames (mid-infall, NOT yet exited bezel).
        await tester.pump(const Duration(milliseconds: 32));

        // Toggle Spatial Workspace OFF mid-infall while ChatScreen is mounted!
        await controller.setSpatialWorkspaceEnabled(false);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(SkyIslandsPhysicsStageOverlay), findsNothing);
        expect(tester.binding.transientCallbackCount, 0);
        // Card was flushed safely into cross-session Singularity stash (zero data loss!).
        expect(controller.singularityWorkspace.totalCardCount, 1);
      },
    );

  });
}
