
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_deck_sheet.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_overlay_layers.dart';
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
  group('Wave 4A Integration: Gestures, Multi-Touch & Wire Parity', () {
    testWidgets(
      'Gesture orthogonality: edge-back swipe & vertical scroll never trigger peel while paragraph tap-to-quote stays intact',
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
          sessionId: 'sess-ortho',
          title: 'Gesture Orthogonality',
          entries: <Map<String, Object?>>[
            for (var i = 0; i < 6; i++)
              <String, Object?>{
                'id': 'o-$i',
                'type': kWireAssistantMessage,
                'text': 'Paragraph #$i for verifying gesture orthogonality in Room mode.',
                'timestamp': '2026-12-25T11:4$i:00Z',
              },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-ortho',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final targetMsg = find.textContaining('Paragraph #5');
        expect(targetMsg, findsOneWidget);
        final rect = tester.getRect(targetMsg);

        // 1. Android left edge-back swipe (x = 16 < 24dp exclusion zone) must NEVER peel!
        final edgeSwipe = await tester.startGesture(Offset(16, rect.center.dy));
        await tester.pump();
        for (var i = 0; i < 7; i++) {
          await edgeSwipe.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await edgeSwipe.up();
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsNothing);

        // 2. Curved diagonal-to-vertical thumb scroll must NEVER peel!
        final diagScroll = await tester.startGesture(rect.center);
        await tester.pump();
        await diagScroll.moveBy(const Offset(20, 8));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 0; i < 6; i++) {
          await diagScroll.moveBy(const Offset(2, 24));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await diagScroll.up();
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsNothing);

        // 3. Quick tap on paragraph does NOT peel or open retired tap-to-quote bar (TD-007).
        await tester.tap(find.byKey(const ValueKey<String>('assistant-paragraph-o-5::0')));
        await tester.pumpAndSettle();
        expect(find.text('Quote & ask'), findsNothing);
        expect(find.byType(FreeFloatingIslandCard), findsNothing);

        // 4. Stationary 500ms long-press followed by >= 24px horizontal drag
        //    must NEVER peel (yields cleanly to long-press text selection).
        final hold = await tester.startGesture(rect.center);
        await tester.pump(const Duration(milliseconds: 520));
        for (var i = 0; i < 6; i++) {
          await hold.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await hold.up();
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsNothing);
      },
    );

    testWidgets(
      'Horizontal code-block scroll inside PeelableMessageWrapper stays intact without peeling or remounting',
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

        final wideCode =
            '```dart\nfinal veryLongHorizontalScrollableIdentifier = "0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz";\n```';
        _seedSession(
          controller,
          sessionId: 'sess-code',
          title: 'Wide Code Block',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'code-1',
              'type': kWireAssistantMessage,
              'text': wideCode,
              'timestamp': '2026-12-25T11:50:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-code',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final codeFinder = find.textContaining('veryLongHorizontalScrollableIdentifier');
        expect(codeFinder, findsOneWidget);
        final cardElementBefore = tester.element(
          find.byKey(const ValueKey<String>('code-1')),
        );

        // Drag horizontally inside the wide code block -> horizontal scroller
        // absorbs it, zero peel triggers, and TranscriptEntryCard never remounts.
        final drag = await tester.startGesture(tester.getCenter(codeFinder));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await drag.moveBy(const Offset(-24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await drag.up();
        await tester.pumpAndSettle();

        expect(find.byType(FreeFloatingIslandCard), findsNothing);
        expect(
          identical(
            cardElementBefore,
            tester.element(find.byKey(const ValueKey<String>('code-1'))),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'Dragging an expanded fused group by its top header bar collapses cleanly without stranding Ticker',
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
          sessionId: 'sess-exp-group',
          title: 'Expanded Group Drag',
          entries: const <Map<String, Object?>>[],
        );

        // Seed a 2-card fused group in the Singularity and jet it onto stage.
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(1, sessionId: 'sess-exp-group', sessionTitle: 'Expanded Group Drag'),
          _syntheticCard(2, sessionId: 'sess-exp-group', sessionTitle: 'Expanded Group Drag'),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-exp-group',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Eject fused group via Singularity Deck (↑ swipe up).
        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(
            ValueKey<String>(
              'deck-card-$kLocalPhoneNodeId::sess-exp-group::item-1',
            ),
          ),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();

        // Tap group pill to expand it (wait past kDoubleTapTimeout 300ms).
        await tester.tap(find.byType(FreeFloatingIslandCard));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        final headerText = find.textContaining('临时组合 · 2/6');
        expect(headerText, findsOneWidget);

        // Drag the expanded group by its top header bar and release cleanly.
        final start = tester.getCenter(headerText);
        final drag = await tester.startGesture(start);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await drag.moveBy(const Offset(14, 10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await drag.up();

        // Must collapse, follow the finger, release cleanly, and settle to 0
        // active tickers (would hang pumpAndSettle if isDragging stranded!).
        await tester.pumpAndSettle();
        expect(find.textContaining('临时组合 · 2/6'), findsNothing);
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'Disposing SingularityMassSlot mid long-press rapid-fire throws zero setState-after-dispose errors',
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
        var popCalls = 0;

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: SingularityMassSlot(
                  surface: surface,
                  isDark: true,
                  collectedCount: 3,
                  massPulse: 0.0,
                  deckOpen: false,
                  onTap: () {},
                  onWhiteHoleJetPop: () => popCalls++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final slotFinder = find.byKey(
          const ValueKey<String>('composer-mass-slot'),
        );
        final hold = await tester.startGesture(tester.getCenter(slotFinder));
        // Hold past long-press threshold so _isPressingMass == true & timer active.
        await tester.pump(const Duration(milliseconds: 620));
        expect(popCalls, greaterThanOrEqualTo(1));

        // Immediately unmount widget tree while finger is still held down!
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        await hold.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Multi-touch background tap before expanded-group header drag & simultaneous second-finger peel never strand Ticker',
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
          sessionId: 'sess-multitouch',
          title: 'Multi-Touch Safety',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'mt-1',
              'type': kWireAssistantMessage,
              'text': 'First peelable message for concurrent multi-touch test.',
              'timestamp': '2026-12-25T12:00:00Z',
            },
            <String, Object?>{
              'id': 'mt-2',
              'type': kWireAssistantMessage,
              'text': 'Second peelable message for concurrent multi-touch test.',
              'timestamp': '2026-12-25T12:01:00Z',
            },
          ],
        );

        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(1, sessionId: 'sess-multitouch', sessionTitle: 'Multi-Touch Safety'),
          _syntheticCard(2, sessionId: 'sess-multitouch', sessionTitle: 'Multi-Touch Safety'),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-multitouch',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Eject & expand fused group (↑ swipe up on card).
        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(
            ValueKey<String>(
              'deck-card-$kLocalPhoneNodeId::sess-multitouch::item-1',
            ),
          ),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FreeFloatingIslandCard));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        final headerText = find.textContaining('临时组合 · 2/6');
        expect(headerText, findsOneWidget);

        // Finger A rests on expanded header; Finger B taps & lifts elsewhere;
        // Finger A then drags header and lifts -> must NOT bind to stale Finger B!
        final fingerA = await tester.startGesture(tester.getCenter(headerText));
        await tester.pump();
        final fingerB = await tester.startGesture(const Offset(320, 420));
        await tester.pump();
        await fingerB.up();
        await tester.pump();

        for (var i = 0; i < 6; i++) {
          await fingerA.moveBy(const Offset(12, 8));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await fingerA.up();
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);

        // 2. Simultaneous second-finger peel while Finger 1 carries a peeled card.
        final msg1 = tester.getCenter(find.textContaining('First peelable'));
        final msg2 = tester.getCenter(find.textContaining('Second peelable'));
        final peel1 = await tester.startGesture(msg1);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await peel1.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        final peel2 = await tester.startGesture(msg2);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await peel2.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await peel1.up();
        await peel2.up();
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'Studio Light Mode renders SingularityMassSlot, SingularityDeckSheet & floating capsules cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = FakeVoiceAudioBridge();
        final controller = await _buildController(
          bridge: bridge,
          uiMode: PdaSettings.uiModeStudio,
        );
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-studio-light',
          title: 'Studio Light Parity',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'sl-1',
              'type': kWireAssistantMessage,
              'text': 'Studio light surface parity verification.',
              'timestamp': '2026-12-25T12:15:00Z',
            },
          ],
        );
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(1, sessionId: 'sess-studio-light', sessionTitle: 'Studio Light Parity'),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-studio-light',
            ),
            brightness: Brightness.light,
            isRoomMode: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey<String>('composer-mass-slot')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsOneWidget);
        await tester.drag(
          find.byKey(
            ValueKey<String>(
              'deck-card-$kLocalPhoneNodeId::sess-studio-light::item-1',
            ),
          ),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Multi-touch tap on head member detached placeholder while dragging a fused group keeps group intact and never strands Ticker',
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
          sessionId: 'sess-drag-placeholder',
          title: 'Placeholder Guard',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'dp-1',
              'type': kWireAssistantMessage,
              'text': 'Head card inside a fused group.',
              'timestamp': '2026-12-25T12:20:00Z',
            },
            <String, Object?>{
              'id': 'dp-2',
              'type': kWireAssistantMessage,
              'text': 'Second card inside the same fused group.',
              'timestamp': '2026-12-25T12:21:00Z',
            },
          ],
        );

        final headId = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-drag-placeholder',
          entryId: 'dp-1',
        );
        final secondId = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-drag-placeholder',
          entryId: 'dp-2',
        );
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          WorkspaceCardItem(
            id: headId,
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-drag-placeholder',
            sessionTitle: 'Placeholder Guard',
            entryId: 'dp-1',
            kind: WorkspaceCardKind.assistant,
            role: 'Assistant',
            title: 'Head card inside a fused group.',
            preview: 'Head card inside a fused group.',
            fullText: 'Head card inside a fused group.',
          ),
          WorkspaceCardItem(
            id: secondId,
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-drag-placeholder',
            sessionTitle: 'Placeholder Guard',
            entryId: 'dp-2',
            kind: WorkspaceCardKind.assistant,
            role: 'Assistant',
            title: 'Second card inside the same fused group.',
            preview: 'Second card inside the same fused group.',
            fullText: 'Second card inside the same fused group.',
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-drag-placeholder',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Eject fused group onto the stage (↑ swipe up).
        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(ValueKey<String>('deck-card-$headId')),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();

        final groupFinder = find.byType(FreeFloatingIslandCard);
        final badgeFinder = find.byKey(
          ValueKey<String>('peeled-badge-$headId'),
        );
        expect(groupFinder, findsOneWidget);
        expect(badgeFinder, findsOneWidget);

        // Finger 1 drags the collapsed fused group (holding it away from badge).
        final finger1 = await tester.startGesture(tester.getCenter(groupFinder));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await finger1.moveBy(const Offset(18, 12));
          await tester.pump(const Duration(milliseconds: 16));
        }

        // Finger 2 taps the head member's detached micro-badge mid-drag.
        final finger2 = await tester.startGesture(
          tester.getCenter(badgeFinder),
        );
        await tester.pump();
        await finger2.up();
        await tester.pump();

        // Release Finger 1: group must stay intact (×2) and Ticker must sleep.
        await finger1.up();
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(find.text('×2'), findsOneWidget);
      },
    );

    testWidgets(
      'Rapid same-frame double tap on Eject All never strands cancelled _salvoTimer or Ticker',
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
          sessionId: 'sess-salvo-double',
          title: 'Salvo Idempotency',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'sd-1',
              'type': kWireAssistantMessage,
              'text': 'Salvo double-tap regression check.',
              'timestamp': '2026-12-25T12:30:00Z',
            },
          ],
        );
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(
            1,
            sessionId: 'sess-salvo-double',
            sessionTitle: 'Salvo Idempotency',
          ),
        ]);
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(
            2,
            sessionId: 'sess-salvo-double',
            sessionTitle: 'Salvo Idempotency',
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-salvo-double',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('composer-mass-slot')));
        await tester.pumpAndSettle();

        // Invoke ejectAllFromSingularity twice synchronously before the next
        // frame rebuild (verifying salvo timer idempotency & zero stranded Ticker).
        final stage = tester
            .widget<SkyIslandsDeckOverlay>(find.byType(SkyIslandsDeckOverlay))
            .stageController;
        stage.ejectAllFromSingularity();
        stage.ejectAllFromSingularity();

        await tester.pumpAndSettle();
        expect(controller.singularityWorkspace.isEmpty, isTrue);
        expect(find.byType(FreeFloatingIslandCard), findsNWidgets(2));
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'Real wire assistant_message with Markdown SelectionArea peels via Zero-Lift into Black Hole',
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
          sessionId: 'sess-wire-assistant',
          title: 'Wire Assistant Reply',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'wa-u1',
              'type': 'user_prompt',
              'text': 'Summarize the deployment rollout steps.',
              'timestamp': '2026-12-25T13:00:00Z',
            },
            <String, Object?>{
              'id': 'wa-a1',
              'type': 'assistant_message',
              'text':
                  '## Rollout Checklist\n\nVerify **canary health** and promote `hub.example.com` after checks pass.',
              'timestamp': '2026-12-25T13:00:05Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-wire-assistant',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final blockCardId = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-wire-assistant',
          entryId: 'wa-a1',
          blockIndex: 1,
        );
        final accentBarFinder = find.byKey(
          ValueKey<String>('peeled-accent-bar-$blockCardId'),
        );
        expect(accentBarFinder, findsNothing);

        final replyFinder = find.textContaining('canary health', findRichText: true);
        expect(replyFinder, findsOneWidget);

        // Continuous Zero-Lift horizontal peel on real wire assistant_message
        // block 1 (multi-block Markdown reply peels fine-grained per block).
        final gesture = await tester.startGesture(tester.getCenter(replyFinder));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(accentBarFinder, findsOneWidget);
        // Lossless peel: original Markdown text remains fully readable in timeline.
        final timelineList = find.byType(ListView);
        expect(
          find.descendant(
            of: timelineList,
            matching: find.textContaining('Rollout Checklist', findRichText: true),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: timelineList, matching: replyFinder),
          findsOneWidget,
        );

        // Drop straight into bottom-right Black Hole capture throat.
        await gesture.moveTo(const Offset(350, 770));
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up();
        await tester.pumpAndSettle();

        expect(controller.singularityWorkspace.totalCardCount, 1);
        final collectedCard =
            controller.singularityWorkspace.collected.single.members.single;
        expect(collectedCard.entryId, 'wa-a1');
        expect(collectedCard.blockIndex, 1);
        expect(collectedCard.kind, WorkspaceCardKind.assistant);
        expect(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
          findsOneWidget,
        );
      },
    );

    test(
      'WorkspaceCardItem.fromTranscriptEntry supports all canonical assistant/user/thought wire types',
      () {
        WorkspaceCardItem? adapt(String type) =>
            WorkspaceCardItem.fromTranscriptEntry(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-enum',
              sessionTitle: 'Wire Enum Coverage',
              entry: HubRemoteTranscriptEntry.fromJson(<String, Object?>{
                'id': 'entry-$type',
                'type': type,
                'text': 'Synthetic wire payload for $type.',
                'timestamp': '2026-12-25T13:05:00Z',
              }),
            );

        for (final assistantType in const <String>[
          'assistant_message',
          kWireLegacyAgentMessage,
          'assistant',
        ]) {
          final item = adapt(assistantType);
          expect(item, isNotNull, reason: '$assistantType must be peelable');
          expect(item!.kind, WorkspaceCardKind.assistant);
          expect(item.role, 'assistant');
        }

        for (final userType in const <String>['user_prompt', 'user']) {
          final item = adapt(userType);
          expect(item, isNotNull, reason: '$userType must be peelable');
          expect(item!.kind, WorkspaceCardKind.user);
          expect(item.role, 'user');
        }

        for (final thoughtType in const <String>['thought', 'agent_thought']) {
          final item = adapt(thoughtType);
          expect(item, isNotNull, reason: '$thoughtType must be peelable');
          expect(item!.kind, WorkspaceCardKind.thought);
          expect(item.role, 'thought');
        }

        for (final nonPeelable in const <String>[
          'tool_call',
          'local_shell',
          'compaction',
          'system',
        ]) {
          expect(
            adapt(nonPeelable),
            isNull,
            reason: '$nonPeelable should not peel as a conversation bubble',
          );
        }
      },
    );
  });
}
