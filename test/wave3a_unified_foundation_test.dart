import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/pda_app.dart';
import 'package:polyglot_mobile/ui/settings/settings_screen.dart';
import 'package:polyglot_mobile/ui/terminal_screen.dart';
import 'package:polyglot_mobile/ui/widgets/liquid_spring_physics.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(
  Widget home, {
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
              child: home,
            )
          : home,
    ),
  );
}

final class _PassThroughHttpOverrides extends HttpOverrides {}

Future<({int statusCode, String body})> _postJson(
  Uri url, {
  required String authHeader,
  required Map<String, Object?> payload,
}) async {
  return HttpOverrides.runWithHttpOverrides(() async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(url);
      req.headers.set(HttpHeaders.authorizationHeader, authHeader);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.write(jsonEncode(payload));
      final resp = await req.close();
      final body = await utf8.decoder.bind(resp).join();
      return (statusCode: resp.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }, _PassThroughHttpOverrides());
}

Map<String, Object?> _decodeToolResultJson(String rpcBody) {
  final rpc = jsonDecode(rpcBody) as Map<String, Object?>;
  final result = rpc['result'] as Map<String, Object?>?;
  final content = result?['content'] as List<Object?>?;
  final first = content?.first as Map<String, Object?>?;
  final text = first?['text'] as String? ?? '{}';
  return jsonDecode(text) as Map<String, Object?>;
}

void main() {
  group('Wave 3A-A: Single global uiMode, migration & CoT coupling', () {
    test(
      'migrates legacy homeMode/sessionUiModes JSON gracefully and couples default CoT visibility',
      () async {
        // 1. Fresh defaults: Room mode with CoT hidden.
        const fresh = PdaSettings();
        expect(fresh.uiMode, PdaSettings.uiModeRoom);
        expect(fresh.showChainOfThought, isFalse);

        // 2. Legacy settings with homeMode='studio' & sessionUiModes migrates cleanly.
        final legacyStudio = PdaSettings.fromJson(const <String, Object?>{
          'homeMode': 'studio',
          'sessionUiModes': <String, Object?>{
            'local-phone::s1': 'room',
            'node-1::s2': 'studio',
          },
          'showChainOfThought': true,
        });
        expect(legacyStudio.uiMode, PdaSettings.uiModeStudio);
        expect(legacyStudio.showChainOfThought, isTrue);

        // 3. Legacy settings with homeMode='room' and legacy default showChainOfThought=true
        //    adopts new Room-coupled default (hidden) because uiMode was absent.
        final legacyRoom = PdaSettings.fromJson(const <String, Object?>{
          'homeMode': 'room',
          'showChainOfThought': true,
        });
        expect(legacyRoom.uiMode, PdaSettings.uiModeRoom);
        expect(legacyRoom.showChainOfThought, isFalse);

        // 4. Legacy explicit opt-out showChainOfThought=false is preserved even in Studio.
        final legacyStudioHidden = PdaSettings.fromJson(const <String, Object?>{
          'homeMode': 'studio',
          'showChainOfThought': false,
        });
        expect(legacyStudioHidden.uiMode, PdaSettings.uiModeStudio);
        expect(legacyStudioHidden.showChainOfThought, isFalse);

        // 5. New uiMode field takes precedence over legacy homeMode.
        final modernPrecedence = PdaSettings.fromJson(const <String, Object?>{
          'uiMode': 'room',
          'homeMode': 'studio',
          'showChainOfThoughtOverride': true,
        });
        expect(modernPrecedence.uiMode, PdaSettings.uiModeRoom);
        expect(modernPrecedence.showChainOfThought, isTrue);

        // 6. Corrupted non-string uiMode/homeMode values degrade safely without TypeError
        //    and do not treat legacy showChainOfThought=true as a modern override.
        final corrupted = PdaSettings.fromJson(const <String, Object?>{
          'uiMode': 42,
          'homeMode': true,
          'showChainOfThought': true,
        });
        expect(corrupted.uiMode, PdaSettings.uiModeRoom);
        expect(corrupted.showChainOfThought, isFalse);
      },
    );

    test(
      'explicit CoT override persists until uiMode switches, then resets cleanly to new mode default',
      () async {
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(controller.showChainOfThought, isFalse);

        // Explicit CoT override in Room Mode.
        await controller.setShowChainOfThought(true);
        expect(controller.showChainOfThought, isTrue);
        expect(store.current.showChainOfThoughtOverride, isTrue);

        // Switching uiMode without explicit showCot resets override to Studio default (true).
        await controller.setUiMode(PdaSettings.uiModeStudio);
        expect(controller.uiMode, PdaSettings.uiModeStudio);
        expect(controller.showChainOfThought, isTrue);
        expect(store.current.showChainOfThoughtOverride, isNull);

        // Switching back to Room resets CoT back to hidden (false).
        await controller.setUiMode(PdaSettings.uiModeRoom);
        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(controller.showChainOfThought, isFalse);
      },
    );
  });

  group('Wave 3A-B: polyglot_set_ui_mode MCP tool & manual-override respect', () {
    test(
      'registers tool, switches uiMode + optional showCot, and respects 120s manual override unless force=true',
      () async {
        var now = DateTime.utc(2026, 12, 24, 10, 0, 0);
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
          clock: () => now,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        final mcpServer = controller.mcpServerForTesting;
        await mcpServer.ensureStarted();

        final url = Uri.parse('http://127.0.0.1:${mcpServer.port}/mcp/s1');
        final auth = 'Bearer ${mcpServer.authTokenForTesting}';

        // 1. Tool appears in tools/list.
        final listResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/list',
          },
        );
        expect(listResp.statusCode, HttpStatus.ok);
        final listRpc = jsonDecode(listResp.body) as Map<String, Object?>;
        final tools = ((listRpc['result'] as Map<String, Object?>)['tools']
                as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          tools.any((t) => t['name'] == 'polyglot_set_ui_mode'),
          isTrue,
        );

        // 2. MCP switches Room -> Studio cleanly when no recent manual toggle.
        final toStudioResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'studio'},
            },
          },
        );
        final toStudio = _decodeToolResultJson(toStudioResp.body);
        expect(toStudio['ok'], isTrue);
        expect(toStudio['applied'], isTrue);
        expect(toStudio['currentMode'], PdaSettings.uiModeStudio);
        expect(toStudio['showChainOfThought'], isTrue);
        expect(controller.uiMode, PdaSettings.uiModeStudio);
        expect(controller.showChainOfThought, isTrue);

        // 3. MCP switches Studio -> Room with explicit showCot=true override.
        final toRoomOverrideResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{
                'mode': 'room',
                'showCot': true,
              },
            },
          },
        );
        final toRoomOverride = _decodeToolResultJson(toRoomOverrideResp.body);
        expect(toRoomOverride['ok'], isTrue);
        expect(toRoomOverride['applied'], isTrue);
        expect(toRoomOverride['currentMode'], PdaSettings.uiModeRoom);
        expect(toRoomOverride['showChainOfThought'], isTrue);
        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(controller.showChainOfThought, isTrue);

        // 4. User manually toggles to Studio -> MCP call within 120s without force is politely skipped.
        await controller.setUiMode(PdaSettings.uiModeStudio, isManual: true);
        expect(controller.lastManualUiMode, PdaSettings.uiModeStudio);
        expect(controller.manualUiModeAt, now);

        now = now.add(const Duration(seconds: 45));
        final blockedResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 4,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room'},
            },
          },
        );
        final blocked = _decodeToolResultJson(blockedResp.body);
        expect(blocked['ok'], isTrue);
        expect(blocked['applied'], isFalse);
        expect(blocked['reason'], 'recent_manual_override');
        expect(blocked['currentMode'], PdaSettings.uiModeStudio);
        expect(controller.uiMode, PdaSettings.uiModeStudio);

        // 5. Passing force=true overrides the recent manual toggle.
        final forcedResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 5,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room', 'force': true},
            },
          },
        );
        final forced = _decodeToolResultJson(forcedResp.body);
        expect(forced['ok'], isTrue);
        expect(forced['applied'], isTrue);
        expect(forced['currentMode'], PdaSettings.uiModeRoom);
        expect(controller.uiMode, PdaSettings.uiModeRoom);

        // 6. After 120s window expires, non-forced MCP call applies again.
        await controller.setUiMode(PdaSettings.uiModeStudio, isManual: true);
        now = now.add(const Duration(seconds: 121));
        final afterWindowResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 6,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room'},
            },
          },
        );
        final afterWindow = _decodeToolResultJson(afterWindowResp.body);
        expect(afterWindow['ok'], isTrue);
        expect(afterWindow['applied'], isTrue);
        expect(controller.uiMode, PdaSettings.uiModeRoom);

        // 7. Invalid mode returns error payload over MCP and fails safely via direct Dart call.
        final badResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 7,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'invalid'},
            },
          },
        );
        final badRpc = jsonDecode(badResp.body) as Map<String, Object?>;
        final badResult = badRpc['result'] as Map<String, Object?>?;
        expect(badResult?['isError'], isTrue);

        final directBad = await controller.setUiModeFromMcp(mode: 'invalid');
        expect(directBad['ok'], isFalse);
        expect(directBad['applied'], isFalse);
        expect(directBad['reason'], 'invalid_mode');
        expect(controller.uiMode, PdaSettings.uiModeRoom);
      },
    );
  });

  group('Wave 3A-C: PolyglotSurfaceTheme.lerp & AnimatedTheme', () {
    test('lerp interpolates smoothly between Room and Studio palettes', () {
      final studioColors = buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ).extension<PolyglotColors>()!;
      final room = PolyglotSurfaceTheme.room(RoomStyle.editorialNight);
      final studio = PolyglotSurfaceTheme.studio(studioColors);

      final at0 = room.lerp(studio, 0.0);
      final atHalf = room.lerp(studio, 0.5);
      final at1 = room.lerp(studio, 1.0);

      expect(at0.paperBackground, room.paperBackground);
      expect(at0.accent, room.accent);
      expect(at1.paperBackground, studio.paperBackground);
      expect(at1.accent, studio.accent);

      expect(
        atHalf.paperBackground,
        Color.lerp(room.paperBackground, studio.paperBackground, 0.5),
      );
      expect(
        atHalf.cardSurface,
        Color.lerp(room.cardSurface, studio.cardSurface, 0.5),
      );
      expect(
        atHalf.inkPrimary,
        Color.lerp(room.inkPrimary, studio.inkPrimary, 0.5),
      );
      expect(
        atHalf.hairlineBorder,
        Color.lerp(room.hairlineBorder, studio.hairlineBorder, 0.5),
      );
      expect(
        atHalf.accent,
        Color.lerp(room.accent, studio.accent, 0.5),
      );
      expect(atHalf.modeBlend, closeTo(0.5, 1e-6));

      final copied = room.copyWith(paperBackground: const Color(0xFF123456));
      expect(copied.paperBackground, const Color(0xFF123456));
      expect(copied.inkPrimary, room.inkPrimary);
    });

    testWidgets(
      'PdaApp wraps app chrome in AnimatedTheme and morphs PolyglotSurfaceTheme on uiMode switch',
      (tester) async {
        final store = MemoryPdaSettingsStore(
          const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            deviceName: 'Test Phone',
            uiMode: PdaSettings.uiModeRoom,
          ),
        );
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        await tester.pumpWidget(PdaApp(controller: controller));
        await tester.pumpAndSettle();

        final animatedFinder = find.byKey(
          const ValueKey<String>('pda-surface-animated-theme'),
        );
        expect(animatedFinder, findsOneWidget);
        final animatedTheme = tester.widget<AnimatedTheme>(animatedFinder);
        expect(animatedTheme.duration, const Duration(milliseconds: 320));
        expect(animatedTheme.curve, Curves.easeOutCubic);

        final roomCtx = tester.element(find.byType(NodesSessionsScreen));
        final roomSurface = Theme.of(roomCtx).extension<PolyglotSurfaceTheme>();
        expect(roomSurface, isNotNull);
        expect(roomSurface!.paperBackground, RoomStyle.editorialNight.paperBg);

        await controller.setUiMode(PdaSettings.uiModeStudio);
        await tester.pumpAndSettle();

        final studioCtx = tester.element(find.byType(NodesSessionsScreen));
        final studioSurface = Theme.of(
          studioCtx,
        ).extension<PolyglotSurfaceTheme>();
        final studioColors = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        ).extension<PolyglotColors>()!;
        expect(studioSurface, isNotNull);
        expect(studioSurface!.paperBackground, studioColors.bgCanvas);
      },
    );
  });

  group('Wave 3A-D: LiquidSpringPhysics math & pull/tug gestures', () {
    test('asymptotic rubber-band curve is bounded, smooth, and monotonic', () {
      expect(LiquidSpringPhysics.rubberBand(0), 0.0);
      expect(LiquidSpringPhysics.rubberBand(-25), 0.0);

      var prev = 0.0;
      const maxPull = 96.0;
      for (final dy in const <double>[5, 15, 30, 60, 120, 300, 1000]) {
        final d = LiquidSpringPhysics.rubberBand(dy, maxPull: maxPull);
        expect(d, greaterThan(prev));
        expect(d, lessThan(maxPull));
        prev = d;
      }

      // Progressive resistance: first 20dp pulls further than next 20dp.
      final delta1 = LiquidSpringPhysics.rubberBand(20);
      final delta2 = LiquidSpringPhysics.rubberBand(40) - delta1;
      expect(delta2, lessThan(delta1));
    });

    test('volume-preserving squash-and-stretch and spring rebound math', () {
      final rest = LiquidSpringPhysics.squashAndStretch(0.0);
      expect(rest.scaleX, 1.0);
      expect(rest.scaleY, 1.0);

      final mid = LiquidSpringPhysics.squashAndStretch(0.5);
      expect(mid.scaleY, lessThan(1.0));
      expect(mid.scaleX, greaterThan(1.0));
      expect(mid.scaleX * mid.scaleY, closeTo(1.0, 0.03));

      final full = LiquidSpringPhysics.squashAndStretch(1.0);
      expect(full.scaleY, lessThan(mid.scaleY));
      expect(full.scaleX, greaterThan(mid.scaleX));

      final sim = LiquidSpringPhysics.createReboundSimulation(
        start: 48.0,
        velocity: 180.0,
      );
      expect(sim.x(0.0), closeTo(48.0, 1e-4));
      expect(sim.isDone(0.0), isFalse);
      // Underdamped spring settles to 0 well within 1.5s.
      expect(sim.isDone(1.5), isTrue);
      expect(sim.x(1.5).abs(), lessThan(0.5));
    });

    testWidgets(
      'LiquidAppBarPullSwitch is idle at rest, isolates RepaintBoundary, ignores sub-threshold drag, triggers past threshold, and supports reduced motion + semantics',
      (tester) async {
        var triggers = 0;

        Widget buildHarness({bool disableAnimations = false}) {
          return _wrapApp(
            Scaffold(
              appBar: LiquidAppBarPullSwitch(
                key: const ValueKey<String>('test-pull-switch'),
                isRoomMode: true,
                idleColor: RoomStyle.editorialNight.inkMuted,
                armedColor: RoomStyle.editorialNight.accentWarm,
                beadHighlightColor: RoomStyle.editorialNight.inkPrimary,
                onToggleMode: () => triggers++,
                child: AppBar(title: const Text('Pull Test')),
              ),
              body: const Center(child: Text('Body')),
            ),
            disableAnimations: disableAnimations,
          );
        }

        await tester.pumpWidget(buildHarness());
        await tester.pumpAndSettle();

        // 0 background frames at rest and isolated inside RepaintBoundary.
        expect(tester.binding.transientCallbackCount, 0);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('test-pull-switch')),
            matching: find.byType(RepaintBoundary),
          ),
          findsWidgets,
        );

        // Sub-threshold pull springs back without triggering toggle.
        await tester.drag(
          find.byKey(const ValueKey<String>('test-pull-switch')),
          const Offset(0, 24),
        );
        await tester.pumpAndSettle();
        expect(triggers, 0);
        expect(tester.binding.transientCallbackCount, 0);

        // Crossing threshold (~52dp rubber-banded -> ~140dp raw drag) triggers once.
        await tester.drag(
          find.byKey(const ValueKey<String>('test-pull-switch')),
          const Offset(0, 140),
        );
        await tester.pumpAndSettle();
        expect(triggers, 1);
        expect(tester.binding.transientCallbackCount, 0);

        // Interrupting an in-flight post-trigger rebound with an upward drag
        // must never double-trigger onToggleMode.
        final pullCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('test-pull-switch')),
        );
        final firstGesture = await tester.startGesture(pullCenter);
        await firstGesture.moveBy(const Offset(0, 140));
        await tester.pump();
        await firstGesture.up();
        await tester.pump(const Duration(milliseconds: 16));
        expect(triggers, 2);

        final interruptGesture = await tester.startGesture(pullCenter);
        await interruptGesture.moveBy(const Offset(0, -18));
        await tester.pump();
        await interruptGesture.up();
        await tester.pumpAndSettle();
        expect(triggers, 2);

        // Reduced-motion mode still switches cleanly with zero animation errors.
        await tester.pumpWidget(buildHarness(disableAnimations: true));
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey<String>('test-pull-switch')),
          const Offset(0, 140),
        );
        await tester.pumpAndSettle();
        expect(triggers, 3);

        // TalkBack / VoiceOver custom semantics action toggles without drag.
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pump();
          final node = tester.getSemantics(
            find.byKey(const ValueKey<String>('test-pull-switch')),
          );
          final customActionIds = node.getSemanticsData().customSemanticsActionIds;
          expect(customActionIds, isNotNull);
          expect(customActionIds, isNotEmpty);
          node.owner!.performAction(
            node.id,
            SemanticsAction.customAction,
            customActionIds!.first,
          );
          await tester.pumpAndSettle();
          expect(triggers, 4);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'ChatScreen bottom composer downward tug toggles global uiMode without conflicting with typing',
      (tester) async {
        final store = MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeRoom),
        );
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-tug-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-tug-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Tug Test',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-tug-1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.isRoomMode, isTrue);
        expect(
          find.byKey(const ValueKey<String>('chat-ui-mode-toggle')),
          findsNothing,
        );

        // Typing into the composer TextField works normally without triggering mode switch.
        final textField = find.byType(TextField);
        expect(textField, findsOneWidget);
        await tester.enterText(textField, 'hello world');
        await tester.pumpAndSettle();
        expect(find.text('hello world'), findsOneWidget);
        expect(controller.isRoomMode, isTrue);
        await tester.enterText(textField, '');
        await tester.pumpAndSettle();

        // Gentle downward tug on idle bottom composer toggles Room -> Studio.
        await tester.drag(
          find.byKey(const ValueKey<String>('chat-composer-tug-wrapper')),
          const Offset(0, 96),
        );
        await tester.pumpAndSettle();
        expect(controller.isStudioMode, isTrue);

        // Tug again toggles Studio -> Room.
        await tester.drag(
          find.byKey(const ValueKey<String>('chat-composer-tug-wrapper')),
          const Offset(0, 96),
        );
        await tester.pumpAndSettle();
        expect(controller.isRoomMode, isTrue);
      },
    );

    testWidgets(
      'LiquidBubbleTugWrapper respects synchronous canStartDrag guard before rebuild',
      (tester) async {
        var triggers = 0;
        var allowDrag = false;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: LiquidBubbleTugWrapper(
                  key: const ValueKey<String>('sync-guard-tug'),
                  enabled: true,
                  canStartDrag: () => allowDrag,
                  onToggleMode: () => triggers++,
                  child: const SizedBox(
                    width: 240,
                    height: 64,
                    child: Center(child: Text('Composer')),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.drag(
          find.byKey(const ValueKey<String>('sync-guard-tug')),
          const Offset(0, 96),
        );
        await tester.pumpAndSettle();
        expect(triggers, 0);

        allowDrag = true;
        final tugCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('sync-guard-tug')),
        );
        final firstTug = await tester.startGesture(tugCenter);
        await firstTug.moveBy(const Offset(0, 96));
        await tester.pump();
        await firstTug.up();
        await tester.pump(const Duration(milliseconds: 16));
        expect(triggers, 1);

        // Interrupting rebound mid-flight with an upward nudge must not double-trigger.
        final interruptTug = await tester.startGesture(tugCenter);
        await interruptTug.moveBy(const Offset(0, -14));
        await tester.pump();
        await interruptTug.up();
        await tester.pumpAndSettle();
        expect(triggers, 1);
      },
    );
  });

  group('Wave 3A-E: RoomActionWhitelist & RoomActionStatusPill', () {
    HubRemoteTranscriptEntry tool({
      required String id,
      required String title,
      String? kind,
      String status = 'in_progress',
      List<String> diffFiles = const <String>[],
      String? command,
    }) {
      return HubRemoteTranscriptEntry(
        id: id,
        type: 'tool_call',
        title: title,
        kind: kind,
        status: status,
        diffFiles: diffFiles,
        command: command,
        timestamp: DateTime.utc(2026, 12, 24, 10, 0, 0),
      );
    }

    test('silently hides read-only housekeeping and surfaces high-impact actions', () {
      // Hidden routine housekeeping:
      expect(
        RoomActionWhitelist.shouldDisplayInRoomMode(
          tool(id: 'h1', title: 'read_file', status: 'completed'),
        ),
        isFalse,
      );
      expect(
        RoomActionWhitelist.shouldDisplayInRoomMode(
          tool(id: 'h2', title: 'polyglot_list_sessions', status: 'completed'),
        ),
        isFalse,
      );
      expect(
        RoomActionWhitelist.shouldDisplayInRoomMode(
          tool(id: 'h3', title: 'polyglot_read_session', status: 'completed'),
        ),
        isFalse,
      );
      expect(
        RoomActionWhitelist.shouldDisplayInRoomMode(
          tool(id: 'h4', title: 'polyglot_list_nodes', status: 'completed'),
        ),
        isFalse,
      );
      expect(
        RoomActionWhitelist.shouldDisplayInRoomMode(
          tool(id: 'h5', title: 'update_steps', status: 'completed'),
        ),
        isFalse,
      );

      // High-impact actions always surfaced:
      expect(
        RoomActionWhitelist.classify(tool(id: 'd1', title: 'pu_screenshot')),
        RoomActionCategory.device,
      );
      expect(
        RoomActionWhitelist.classify(tool(id: 'd2', title: 'pu_click')),
        RoomActionCategory.device,
      );
      expect(
        RoomActionWhitelist.classify(tool(id: 'f1', title: 'edit_file')),
        RoomActionCategory.fileMutation,
      );
      expect(
        RoomActionWhitelist.classify(tool(id: 'f2', title: 'write_file')),
        RoomActionCategory.fileMutation,
      );
      expect(
        RoomActionWhitelist.classify(tool(id: 's1', title: 'run_command')),
        RoomActionCategory.shell,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(id: 'g1', title: 'polyglot_send_to_session'),
        ),
        RoomActionCategory.delegation,
      );
      expect(
        RoomActionWhitelist.classify(tool(id: 'g2', title: 'invoke_subagent')),
        RoomActionCategory.delegation,
      );
      expect(
        RoomActionWhitelist.classify(tool(id: 'w1', title: 'search_web')),
        RoomActionCategory.web,
      );

      // MCP double-underscore namespaced tools unwrap cleanly (>41 chars too),
      // even when adapters label readOnlyHint tools with `kind: 'read'`.
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'm1',
            kind: 'read',
            title: 'mcp__phone_use__pu_screenshot',
          ),
        ),
        RoomActionCategory.device,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'm2',
            title: 'mcp__polyglot_app__polyglot_send_to_session',
          ),
        ),
        RoomActionCategory.delegation,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'm3',
            kind: 'read',
            title: 'read_url_content https://example.com',
          ),
        ),
        RoomActionCategory.web,
      );

      // Colon-delimited `"<tool>: <details>"` titles strip trailing colon cleanly.
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'c1',
            kind: 'read',
            title: 'read_url_content: https://example.com',
          ),
        ),
        RoomActionCategory.web,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(id: 'c2', title: 'edit_file: lib/main.dart'),
        ),
        RoomActionCategory.fileMutation,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(id: 'c3', title: 'polyglot_send_to_session: hi'),
        ),
        RoomActionCategory.delegation,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'c4',
            kind: 'read',
            title: 'read_file: lib/state/pu_service.dart',
            status: 'completed',
          ),
        ),
        isNull,
      );
      final colonScreenEntry = tool(
        id: 'c5',
        kind: 'read',
        title: 'mcp__phone_use__pu_screenshot: capturing',
        status: 'in_progress',
      );
      expect(
        RoomActionWhitelist.classify(colonScreenEntry),
        RoomActionCategory.device,
      );
      expect(
        RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
          colonScreenEntry,
        ]).label,
        'Viewing screen…',
      );

      // Read-only housekeeping referencing file paths with `pu_` / `edit_file`
      // must remain silently hidden (zero false positives).
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'fp1',
            kind: 'read',
            title: 'read_file lib/state/pu_service.dart',
            status: 'completed',
          ),
        ),
        isNull,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'fp2',
            kind: 'read',
            title: 'Read edit_file_dialog.dart',
            status: 'completed',
          ),
        ),
        isNull,
      );
      expect(
        RoomActionWhitelist.classify(
          tool(
            id: 'fp3',
            kind: 'read',
            title: 'pu_notes.dart',
            status: 'completed',
          ),
        ),
        isNull,
      );
    });

    test('merges concurrent calls into concise copy and honors room_pack overrides', () {
      final viewSummary = RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
        tool(id: 'p1', title: 'pu_screenshot', status: 'in_progress'),
      ]);
      expect(viewSummary.label, 'Viewing screen…');
      expect(viewSummary.isActive, isTrue);

      final editSummary = RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
        tool(
          id: 'e1',
          title: 'edit_file',
          status: 'in_progress',
          diffFiles: const <String>['lib/a.dart'],
        ),
        tool(
          id: 'e2',
          title: 'edit_file',
          status: 'completed',
          diffFiles: const <String>['lib/b.dart'],
        ),
      ]);
      expect(editSummary.label, 'Updating 2 files…');
      expect(editSummary.isActive, isTrue);

      final doneEditSummary = RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
        tool(
          id: 'e1',
          title: 'edit_file',
          status: 'completed',
          diffFiles: const <String>['lib/a.dart'],
        ),
        tool(
          id: 'e2',
          title: 'edit_file',
          status: 'completed',
          diffFiles: const <String>['lib/b.dart'],
        ),
      ]);
      expect(doneEditSummary.label, 'Updated 2 files');
      expect(doneEditSummary.isActive, isFalse);

      final customPack = PdaRoomPackData.tryParseJsonString(
        jsonEncode(<String, Object?>{
          'strings': <String, String>{
            'room.action.delegation_active': 'Handing off to desktop…',
          },
        }),
      );
      final customStyle = RoomStyle.fromPack(customPack);
      final delegationSummary = RoomActionWhitelist.summarizeGroup(
        <HubRemoteTranscriptEntry>[
          tool(id: 'g1', title: 'polyglot_send_to_session', status: 'in_progress'),
        ],
        roomStyle: customStyle,
      );
      expect(delegationSummary.label, 'Handing off to desktop…');
    });

    testWidgets(
      'RoomActionStatusPill softens on completion and expands inline on tap',
      (tester) async {
        final entries = <HubRemoteTranscriptEntry>[
          tool(
            id: 'pill-1',
            title: 'run_command',
            status: 'completed',
            command: 'flutter analyze',
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: RoomActionStatusPill(
                entries: entries,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Ran command'), findsOneWidget);
        expect(find.text('flutter analyze'), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey<String>('room-action-pill-pill-1')),
        );
        await tester.pumpAndSettle();
        expect(find.text('flutter analyze'), findsOneWidget);

        // Pending approval detail row highlights with warm pulsing StatusDot.
        final approvalEntry = tool(
          id: 'pill-appr',
          title: 'run_command',
          status: 'needsPermission',
        );
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: RoomActionStatusPill(
                key: const ValueKey<String>('approval-pill-widget'),
                entries: <HubRemoteTranscriptEntry>[approvalEntry],
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('room-action-pill-pill-appr')),
        );
        await tester.pump();
        final detailCard = find.byKey(
          const ValueKey<String>('room-action-details-pill-appr'),
        );
        expect(detailCard, findsOneWidget);
        final detailDot = tester.widget<StatusDot>(
          find
              .descendant(of: detailCard, matching: find.byType(StatusDot))
              .first,
        );
        expect(detailDot.color, RoomStyle.editorialNight.accentWarm);
        expect(detailDot.pulsing, isTrue);

        // File chips render even when paths exist only in entry.diffs (empty diffFiles).
        final diffOnlyEntry = HubRemoteTranscriptEntry(
          id: 'pill-diff-only',
          type: 'tool_call',
          title: 'edit_file',
          status: 'completed',
          diffs: const <HubRemoteDiff>[
            HubRemoteDiff(path: 'lib/ui/pda_app.dart', newText: '// updated'),
          ],
          timestamp: DateTime.utc(2026, 12, 24, 10, 0, 0),
        );
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: RoomActionStatusPill(
                key: const ValueKey<String>('diff-only-pill-widget'),
                entries: <HubRemoteTranscriptEntry>[diffOnlyEntry],
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('room-action-pill-pill-diff-only')),
        );
        await tester.pumpAndSettle();
        expect(find.text('pda_app.dart'), findsOneWidget);
      },
    );
  });

  group('Wave 3A-F: Pruned Studio Home IA & Settings -> Runtime & Advanced', () {
    testWidgets(
      'Studio Home removes Terminal/Providers/Mode pill while Settings exposes Interface Mode & Runtime & Advanced',
      (tester) async {
        final store = MemoryPdaSettingsStore(
          const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            deviceName: 'Test Phone',
            uiMode: PdaSettings.uiModeStudio,
          ),
        );
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        // Top-level Studio Home chrome is pruned cleanly.
        expect(
          find.byKey(const ValueKey<String>('home-ui-mode-toggle')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('local-terminal-button')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('local-providers-button')),
          findsNothing,
        );

        // Open Settings -> verify Interface Mode toggle and Runtime & Advanced.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        // Interface Mode accessible fallback in Settings works.
        final modeSegmented = find.byKey(
          const ValueKey<String>('settings-ui-mode-segmented'),
        );
        expect(modeSegmented, findsOneWidget);
        await tester.tap(
          find.descendant(of: modeSegmented, matching: find.text('Room')),
        );
        await tester.pumpAndSettle();
        expect(controller.isRoomMode, isTrue);

        // Scroll to Runtime & Advanced -> Local Providers, Linux Terminal, Developer & Diagnostics.
        final scrollable = find.byType(Scrollable).last;
        await tester.scrollUntilVisible(
          find.text('Runtime & Advanced'),
          250,
          scrollable: scrollable,
        );
        expect(find.text('Runtime & Advanced'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey<String>('settings-local-terminal-row')),
          250,
          scrollable: scrollable,
        );
        expect(
          find.byKey(const ValueKey<String>('settings-local-providers-row')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('settings-local-terminal-row')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('settings-developer-diagnostics-row'),
          ),
          findsOneWidget,
        );

        // Tapping Linux Terminal navigates to TerminalScreen cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('settings-local-terminal-row')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(TerminalScreen), findsOneWidget);
      },
    );
  });
}
