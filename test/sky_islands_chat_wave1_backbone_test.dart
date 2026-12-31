import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/approval_sheet_card.dart';
import 'package:polyglot_mobile/ui/widgets/chat_settings_constellation_overlay.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_deck_sheet.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/fake_audio_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/fake_mcp_delegate.dart';
import 'support/wire_fixtures.dart';

const Size _kNarrowViewport = Size(360, 792);

final class _DirectHttpOverrides extends HttpOverrides {}

/// Loopback Hub server speaking `/v1/nodes` + `/v1/ws` for 1D Queue Atomic
/// Swap verification (`prompt.send` -> append to FIFO tail; `prompt.queue.control`
/// -> remove) with configurable fault injection.
final class _Wave1LoopbackHub {
  static const String nodeId = 'node-example0001';
  static const String sessionId = 'sess-wave1-001';

  late final HttpServer server;
  WebSocket? _activeWs;
  final List<HubEnvelope> received = <HubEnvelope>[];
  bool failNextRemove = false;

  void pushRemoteQueueClear() {
    _queue.clear();
    _isPaused = false;
    final ws = _activeWs;
    if (ws != null) {
      _sendQueueDelta(ws, sessionId);
    }
  }

  int _seq = 2;
  int _nextId = 3;
  bool _isPaused = true;
  final List<Map<String, Object?>> _queue = <Map<String, Object?>>[
    <String, Object?>{'id': 'q-1', 'text': 'Queued follow-up one'},
    <String, Object?>{'id': 'q-2', 'text': 'Queued follow-up two'},
  ];

  String get baseUrl => 'http://127.0.0.1:${server.port}';
  List<String> get queueTexts =>
      _queue.map((item) => item['text']! as String).toList(growable: false);

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    if (req.uri.path == '/v1/nodes') {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': nodeId,
                'name': 'Hub Example',
                'kind': 'desktop',
                'platform': 'linux',
                'arch': 'x86_64',
                'online': true,
                'agents': const <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'demo-acp',
                    'name': 'Demo ACP',
                    'installed': true,
                    'authStatus': 'signed_in',
                  },
                ],
                'sessions': const <Map<String, Object?>>[
                  <String, Object?>{
                    'id': sessionId,
                    'nodeId': nodeId,
                    'title': 'Wave 1 Backbone',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': '/workspace/example',
                  },
                ],
              },
            ],
          }),
        );
      await req.response.close();
      return;
    }

    if (req.uri.path == '/v1/ws') {
      final ws = await WebSocketTransformer.upgrade(req);
      _activeWs = ws;
      ws.listen((raw) {
        if (raw is! String) return;
        final env = HubEnvelope.fromJson(
          (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>(),
        );
        received.add(env);
        _onEnvelope(ws, env);
      });
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _send(WebSocket ws, HubEnvelope env) => ws.add(jsonEncode(env.toJson()));

  void _sendQueueDelta(WebSocket ws, String sid) {
    _seq++;
    _send(
      ws,
      wireDeltaEnvelope(
        nodeId: nodeId,
        sessionId: sid,
        seq: _seq,
        ops: <Map<String, Object?>>[
          <String, Object?>{
            'op': 'queue_replace',
            'queuedPrompts': List<Map<String, Object?>>.from(_queue),
            'isPaused': _isPaused,
            'pauseReason': 'Paused for edit',
          },
        ],
      ),
    );
  }

  void _onEnvelope(WebSocket ws, HubEnvelope env) {
    final sid = (env.payload['sessionId'] as String?) ?? sessionId;
    switch (env.type) {
      case HubMessageType.sessionSubscribe:
        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: nodeId,
            payload: <String, Object?>{
              'nodeId': nodeId,
              'sessionId': sid,
              'seq': _seq,
              'totalEntryCount': 2,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': <String, Object?>{
                'id': sid,
                'nodeId': nodeId,
                'title': 'Wave 1 Backbone',
                'agentId': 'demo-acp',
                'status': 'idle',
                'workspacePath': '/workspace/example',
              },
              'entries': <Map<String, Object?>>[
                wireUserEntry(id: 'u-1', seq: 1, text: 'Initial prompt'),
                wireAssistantEntry(id: 'a-1', seq: 2, text: 'Standing by.'),
              ],
              'queuedPrompts': List<Map<String, Object?>>.from(_queue),
              'isQueuePaused': _isPaused,
              'queuePauseReason': 'Paused for edit',
            },
          ),
        );
      case HubMessageType.promptSend:
        final text = (env.payload['prompt'] as String?) ?? '';
        _queue.add(<String, Object?>{'id': 'q-${_nextId++}', 'text': text});
        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: nodeId,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
        _sendQueueDelta(ws, sid);
      case HubMessageType.promptQueueControl:
        final action = (env.payload['action'] as String?) ?? '';
        final itemId = env.payload['itemId'] as String?;
        if (action == 'remove' && failNextRemove) {
          failNextRemove = false;
          _send(
            ws,
            HubEnvelope(
              type: HubMessageType.error,
              nodeId: nodeId,
              correlationId: env.id,
              payload: const <String, Object?>{
                'code': 'queue_remove_failed',
                'message': 'Simulated remove failure',
              },
            ),
          );
          return;
        }
        if (action == 'remove' && itemId != null) {
          _queue.removeWhere((item) => item['id'] == itemId);
        }
        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: nodeId,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
        _sendQueueDelta(ws, sid);
      default:
        break;
    }
  }
}

final class _LocalBackboneRig {
  _LocalBackboneRig({
    required this.dir,
    required this.engineHarness,
    required this.audioBridge,
    required this.controller,
  });

  final Directory dir;
  final FakeLocalEngineHarness engineHarness;
  final FakeVoiceAudioBridge audioBridge;
  final PdaController controller;

  List<HubEnvelope> get sent => engineHarness.sent;

  static const String sessionId = 'sess-local-backbone';

  static Future<_LocalBackboneRig> create({
    String initialUiMode = PdaSettings.uiModeRoom,
    List<Map<String, Object?>> initialEntries = const <Map<String, Object?>>[],
    bool includeConfigOptions = true,
  }) async {
    final dir = Directory.systemTemp.createTempSync('polyglot_wave1_backbone_');
    final engineHarness = FakeLocalEngineHarness(supportDir: dir);
    final audioBridge = FakeVoiceAudioBridge();
    final controller = PdaController(
      settingsStore: MemoryPdaSettingsStore(
        PdaSettings(
          serverUrl: 'https://hub.example.com',
          token: 'pgt_example0001',
          uiMode: initialUiMode,
        ),
      ),
      localAcpdService: engineHarness.service,
      voiceAudioBridge: audioBridge,
      voiceSecretStore: MemoryPdaVoiceSecretStore(),
      autoReconnect: false,
      enableLocalAcpd: true,
    );
    await controller.init(autoConnect: false);

    final configOptions = includeConfigOptions
        ? <Map<String, Object?>>[
            <String, Object?>{
              'id': 'model',
              'category': 'model',
              'name': 'Model',
              'currentValue': 'gemini-4-pro',
              'options': <Map<String, Object?>>[
                <String, Object?>{
                  'value': 'gemini-4-pro',
                  'name': 'Gemini 4 Pro',
                },
                <String, Object?>{
                  'value': 'gemini-4-flash',
                  'name': 'Gemini 4 Flash',
                },
                <String, Object?>{
                  'value': 'gemini-4-ultra',
                  'name': 'Gemini 4 Ultra',
                },
              ],
            },
            <String, Object?>{
              'id': 'reasoning_effort',
              'category': 'thought_level',
              'name': 'Reasoning Effort',
              'currentValue': 'medium',
              'options': <Map<String, Object?>>[
                <String, Object?>{'value': 'off', 'name': 'Off'},
                <String, Object?>{'value': 'low', 'name': 'Low'},
                <String, Object?>{'value': 'medium', 'name': 'Medium'},
                <String, Object?>{'value': 'high', 'name': 'High'},
              ],
            },
            <String, Object?>{
              'id': 'mode',
              'category': 'mode',
              'name': 'Mode',
              'currentValue': 'default',
              'options': <Map<String, Object?>>[
                <String, Object?>{'value': 'default', 'name': 'Ask'},
                <String, Object?>{
                  'value': 'bypass-permissions',
                  'name': 'Bypass Permissions',
                },
              ],
            },
          ]
        : const <Map<String, Object?>>[];

    controller.mirrorStore.handleSessionSnapshot(
      wireSnapshotEnvelope(
        nodeId: kLocalPhoneNodeId,
        sessionId: sessionId,
        seq: 1,
        title: 'Sky Islands Session',
        status: 'idle',
        entries: initialEntries,
        extraPayload: <String, Object?>{'configOptions': configOptions},
      ),
    );

    return _LocalBackboneRig(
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
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  }
}

Widget _wrapChatApp({
  required PdaController controller,
  required String nodeId,
  required String sessionId,
  Brightness brightness = Brightness.dark,
  EdgeInsets viewInsets = EdgeInsets.zero,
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
          size: _kNarrowViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          viewInsets: viewInsets,
        ),
        child: child!,
      ),
      home: ChatScreen(
        controller: controller,
        nodeId: nodeId,
        sessionId: sessionId,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pillar 1 · Contract SoT (TD-006 & TD-008a)', () {
    test(
      'polyglot_set_cot_visibility is completely deleted from MCP tools and rejected with -32602',
      () async {
        HttpOverrides.global = _DirectHttpOverrides();
        addTearDown(() => HttpOverrides.global = null);

        final localNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
          activeSessionCount: 0,
          sessions: const <HubRemoteSession>[],
        );
        final server = PdaMcpServer(
          delegate: FakeMcpDelegate(
            localNode: localNode,
            allNodes: <HubNodeInfo>[localNode],
          ),
        );
        await server.ensureStarted();
        addTearDown(server.close);

        final client = HttpClient();
        addTearDown(() => client.close(force: true));

        Future<Map<String, Object?>> rpc(Map<String, Object?> body) async {
          final uri = Uri.parse('http://127.0.0.1:${server.port}/mcp');
          final req = await client.postUrl(uri);
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer ${server.authTokenForTesting}',
          );
          req.headers.contentType = ContentType.json;
          req.write(jsonEncode(body));
          final res = await req.close();
          final raw = await utf8.decoder.bind(res).join();
          return (jsonDecode(raw) as Map<Object?, Object?>)
              .cast<String, Object?>();
        }

        final listResp = await rpc(const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
          'params': <String, Object?>{},
        });
        final tools =
            ((listResp['result']! as Map<Object?, Object?>)['tools']!
                    as List<Object?>)
                .cast<Map<Object?, Object?>>();
        final names = tools.map((t) => t['name']! as String).toSet();
        expect(names, isNot(contains('polyglot_set_cot_visibility')));
        expect(names, contains('polyglot_set_ui_mode'));

        final callResp = await rpc(const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_set_cot_visibility',
            'arguments': <String, Object?>{'visible': true},
          },
        });
        final err = callResp['error']! as Map<Object?, Object?>;
        expect(err['code'], -32602);
      },
    );

    test(
      'ChatSettingsConstellationOverlay.allowedEffortChoices filters all disabling values',
      () {
        const option = HubRemoteConfigOption(
          id: 'reasoning_effort',
          name: 'Reasoning Effort',
          category: 'thought_level',
          currentValue: 'medium',
          options: <HubRemoteConfigChoice>[
            HubRemoteConfigChoice(value: 'off', name: 'Off'),
            HubRemoteConfigChoice(value: 'none', name: 'None'),
            HubRemoteConfigChoice(value: '0', name: 'No Reasoning'),
            HubRemoteConfigChoice(value: 'disabled', name: 'Disabled'),
            HubRemoteConfigChoice(value: 'low', name: 'Low'),
            HubRemoteConfigChoice(value: 'medium', name: 'Medium'),
            HubRemoteConfigChoice(value: 'high', name: 'High'),
            HubRemoteConfigChoice(value: 'xhigh', name: 'XHigh'),
          ],
        );
        final allowed = ChatSettingsConstellationOverlay.allowedEffortChoices(
          option,
        );
        expect(
          allowed.map((c) => c.value).toList(),
          equals(<String>['low', 'medium', 'high', 'xhigh']),
        );
      },
    );

    testWidgets(
      'ROOM hides CoT completely; STUDIO shows streaming thought and auto-collapses settled thought into 1-line pill on 360dp',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final rig = await _LocalBackboneRig.create(
          initialUiMode: PdaSettings.uiModeRoom,
          initialEntries: <Map<String, Object?>>[
            wireUserEntry(id: 'u-1', text: 'Audit this architecture.'),
            <String, Object?>{
              'id': 'th-1',
              'type': 'agent_thought',
              'text': 'Inspecting Sky Islands Altitude-2 focus layer invariants.',
              'isStreaming': true,
              'timestamp': DateTime.utc(2026, 12, 26, 1, 1).toIso8601String(),
            },
            wireAssistantEntry(
              id: 'a-1',
              text: 'Architecture verified cleanly.',
            ),
          ],
        );
        addTearDown(rig.dispose);

        await tester.pumpWidget(
          _wrapChatApp(
            controller: rig.controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: _LocalBackboneRig.sessionId,
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        // ROOM mode: thought completely hidden; zero standalone CoT button.
        expect(find.textContaining('Inspecting Sky Islands'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('thought-pill-th-1')),
          findsNothing,
        );
        expect(find.byTooltip('Chain of thought'), findsNothing);

        // Switch to STUDIO via sole cognitive mode switch.
        await rig.controller.setUiMode(PdaSettings.uiModeStudio);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.textContaining('Inspecting Sky Islands'), findsOneWidget);

        // Settle the streaming thought -> auto-collapses to compact 1-line pill.
        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: _LocalBackboneRig.sessionId,
            seq: 2,
            title: 'Sky Islands Session',
            status: 'idle',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u-1', text: 'Audit this architecture.'),
              <String, Object?>{
                'id': 'th-1',
                'type': 'agent_thought',
                'text':
                    'Inspecting Sky Islands Altitude-2 focus layer invariants.',
                'isStreaming': false,
                'timestamp': DateTime.utc(2026, 12, 26, 1, 1).toIso8601String(),
              },
              wireAssistantEntry(
                id: 'a-1',
                text: 'Architecture verified cleanly.',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final pill = find.byKey(const ValueKey<String>('thought-pill-th-1'));
        expect(pill, findsOneWidget);
        expect(tester.getSize(pill).height, lessThanOrEqualTo(48.0));

        // Manual tap expands the settled thought cleanly.
        await tester.tap(pill);
        await tester.pumpAndSettle();
        expect(find.textContaining('Inspecting Sky Islands'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Pillar 2 · Finite Async/UI Transitions & Fault Modes', () {
    testWidgets(
      '1D Queue Atomic Swap moves half-typed draft to FIFO tail with zero dialog and preserves text on remove failure',
      (tester) async {
        useNarrowPhoneViewport(tester);
        HttpOverrides.global = _DirectHttpOverrides();
        addTearDown(() => HttpOverrides.global = null);

        final hub = _Wave1LoopbackHub();
        await tester.runAsync(hub.start);
        addTearDown(() => tester.runAsync(hub.close));

        final voiceBridge = FakeVoiceAudioBridge();
        addTearDown(voiceBridge.dispose);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(serverUrl: hub.baseUrl, token: 'pgt_example0001'),
          ),
          voiceAudioBridge: voiceBridge,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.connect();
          controller.subscribeSession(
            _Wave1LoopbackHub.nodeId,
            _Wave1LoopbackHub.sessionId,
            trigger: HubSubscribeTrigger.manual,
          );
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });

        await tester.pumpWidget(
          _wrapChatApp(
            controller: controller,
            nodeId: _Wave1LoopbackHub.nodeId,
            sessionId: _Wave1LoopbackHub.sessionId,
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 250));

        // Type half-typed draft into composer.
        final textField = find.byKey(
          const ValueKey<String>('solo-composer-text-field'),
        );
        await tester.enterText(textField, 'Half-typed draft');
        await tester.pump();

        // Expand 1D Queue Rail (assert >= 44dp single-thumb hit targets).
        final anchorBadge = find.byKey(
          const ValueKey<String>('sky-queue-anchor-badge'),
        );
        expect(tester.getSize(anchorBadge).height, greaterThanOrEqualTo(44.0));
        await tester.tap(anchorBadge);
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey<String>('sky-queue-collapse-button')),
              )
              .height,
          greaterThanOrEqualTo(44.0),
        );
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey<String>('sky-queue-item-remove-q-1')),
              )
              .height,
          greaterThanOrEqualTo(44.0),
        );

        final q1Row = find.byKey(
          const ValueKey<String>('sky-queue-item-q-1'),
        );
        expect(q1Row, findsOneWidget);

        // Drag q-1 downward (>= 42dp) toward composer dock for atomic swap.
        final drag1 = await tester.startGesture(tester.getCenter(q1Row));
        await drag1.moveBy(const Offset(0, 26));
        await tester.pump(const Duration(milliseconds: 16));
        await drag1.moveBy(const Offset(0, 32));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          find.byKey(const ValueKey<String>('composer-magnetic-lip-hint')),
          findsOneWidget,
        );
        await drag1.up();

        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          final field = tester.widget<TextField>(textField);
          if (field.controller?.text == 'Queued follow-up one') break;
        }

        // Zero confirmation dialogs; exact send-before-remove ordering.
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(Dialog), findsNothing);
        expect(
          tester.widget<TextField>(textField).controller?.text,
          'Queued follow-up one',
        );
        expect(
          hub.queueTexts,
          equals(<String>['Queued follow-up two', 'Half-typed draft']),
        );
        final sendIdx = hub.received.indexWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        final removeIdx = hub.received.indexWhere(
          (e) => e.type == HubMessageType.promptQueueControl,
        );
        expect(sendIdx, greaterThanOrEqualTo(0));
        expect(removeIdx, greaterThan(sendIdx));

        // Fault injection: remove ACK fails after draft was already enqueued ->
        // draft lives safely at FIFO tail and composer clears locally so retry
        // never duplicates the prompt, while SnackBar reports partial status.
        hub.failNextRemove = true;
        await tester.enterText(textField, 'Must never be lost');
        await tester.pump();

        final q2Row = find.byKey(
          const ValueKey<String>('sky-queue-item-q-2'),
        );
        final dragFail = await tester.startGesture(tester.getCenter(q2Row));
        await dragFail.moveBy(const Offset(0, 56));
        await tester.pump(const Duration(milliseconds: 16));
        await dragFail.up();

        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(hub.queueTexts.last, 'Must never be lost');
        expect(tester.widget<TextField>(textField).controller?.text, isEmpty);
        expect(
          find.textContaining(
            'Draft moved to queue; failed to pull queued item:',
          ),
          findsOneWidget,
        );

        // Next swap succeeds cleanly (_queueSwapInFlight properly reset) and
        // does not duplicate 'Must never be lost'.
        await tester.enterText(textField, 'Retry draft text');
        await tester.pump();
        final dragRecover = await tester.startGesture(
          tester.getCenter(q2Row),
        );
        await dragRecover.moveBy(const Offset(0, 56));
        await tester.pump(const Duration(milliseconds: 16));
        await dragRecover.up();
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (tester.widget<TextField>(textField).controller?.text ==
              'Queued follow-up two') {
            break;
          }
        }
        expect(
          tester.widget<TextField>(textField).controller?.text,
          'Queued follow-up two',
        );
        expect(
          hub.queueTexts.where((t) => t == 'Must never be lost').length,
          1,
        );
        expect(hub.queueTexts.last, 'Retry draft text');

        // P0-2 / SHIELD-2 regression: holding a queued item dragged downward
        // (arming _queueDropArmed) while the queue remotely clears must unmount
        // cleanly without throwing a widget-tree-locked FlutterError.
        final remainingRow = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('sky-queue-item-') &&
              !(w.key! as ValueKey<String>).value.startsWith(
                'sky-queue-item-remove-',
              ),
        );
        expect(remainingRow, findsWidgets);
        final midDrag = await tester.startGesture(
          tester.getCenter(remainingRow.first),
        );
        await midDrag.moveBy(const Offset(0, 52));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          find.byKey(const ValueKey<String>('composer-magnetic-lip-hint')),
          findsOneWidget,
        );
        hub.pushRemoteQueueClear();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('chat-prompt-queue-strip')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('composer-magnetic-lip-hint')),
          findsNothing,
        );
        final queueRpcsBeforeMidDragUp = hub.received
            .where((e) => e.type == HubMessageType.promptQueueControl)
            .length;
        await midDrag.up();
        await tester.pump(const Duration(seconds: 5));
        expect(
          hub.received
              .where((e) => e.type == HubMessageType.promptQueueControl)
              .length,
          queueRpcsBeforeMidDragUp,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ADR 0014 Altitude-2 safety: IME dismisses SETTINGS, Approval overrides SETTINGS, Android Back pops SETTINGS before route',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final rig = await _LocalBackboneRig.create(
          initialUiMode: PdaSettings.uiModeRoom,
        );
        addTearDown(rig.dispose);

        var chatPopped = false;
        final navKey = GlobalKey<NavigatorState>();
        var imeBottom = 0.0;
        var activeSessionId = _LocalBackboneRig.sessionId;
        late StateSetter rebuildRoot;
        late StateSetter rebuildChatRoute;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setRootState) {
              rebuildRoot = setRootState;
              return PolyglotWindowScope(
                isWindowFocused: true,
                glowEnabled: false,
                fileIconThemeId: 'catppuccin',
                accentId: 'supernova',
                child: MaterialApp(
                  navigatorKey: navKey,
                  theme: buildPolyglotTheme(
                    brightness: Brightness.dark,
                    accentId: 'supernova',
                  ),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      size: _kNarrowViewport,
                      padding: const EdgeInsets.only(top: 44, bottom: 24),
                      viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
                      viewInsets: EdgeInsets.only(bottom: imeBottom),
                    ),
                    child: child!,
                  ),
                  home: Builder(
                    builder: (homeCtx) => Scaffold(
                      body: Center(
                        child: ElevatedButton(
                          onPressed: () {
                            Navigator.of(homeCtx)
                                .push<void>(
                                  MaterialPageRoute<void>(
                                    builder: (_) => StatefulBuilder(
                                      builder: (_, setRouteState) {
                                        rebuildChatRoute = setRouteState;
                                        return ChatScreen(
                                          controller: rig.controller,
                                          nodeId: kLocalPhoneNodeId,
                                          sessionId: activeSessionId,
                                        );
                                      },
                                    ),
                                  ),
                                )
                                .then((_) => chatPopped = true);
                          },
                          child: const Text('Open Chat'),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.tap(find.text('Open Chat'));
        await tester.pumpAndSettle();

        final settingsFinder = find.byKey(
          const ValueKey<String>('chat-settings-constellation-overlay'),
        );
        final arcFinder = find.byKey(
          const ValueKey<String>('chat-top-arc-dial'),
        );

        // 1. Android Back pops SETTINGS first without popping ChatScreen.
        await tester.tap(arcFinder);
        await tester.pumpAndSettle();
        expect(settingsFinder, findsOneWidget);

        await navKey.currentState!.maybePop();
        await tester.pumpAndSettle();
        expect(settingsFinder, findsNothing);
        expect(chatPopped, isFalse);

        // 1b. SHIELD-1: Tapping empty dimmed scrim below constellation closes SETTINGS.
        await tester.tap(arcFinder);
        await tester.pumpAndSettle();
        expect(settingsFinder, findsOneWidget);
        await tester.tapAt(const Offset(180, 740));
        await tester.pumpAndSettle();
        expect(settingsFinder, findsNothing);

        // 1c. P0-1: Android Back pops Altitude-2 Singularity Deck before ChatScreen.
        rig.controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          const WorkspaceCardItem(
            id: 'back-test-card-1',
            nodeId: kLocalPhoneNodeId,
            sessionId: _LocalBackboneRig.sessionId,
            sessionTitle: 'Sky Islands Session',
            entryId: 'e-1',
            role: 'assistant',
            kind: WorkspaceCardKind.note,
            title: 'Back Test Note',
            fullText: 'Collected note for back-button pop test.',
            preview: 'Collected note for back-button pop test.',
          ),
        ]);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsOneWidget);

        await navKey.currentState!.maybePop();
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsNothing);
        expect(chatPopped, isFalse);

        // 2. IME rising auto-dismisses SETTINGS.
        await tester.tap(arcFinder);
        await tester.pumpAndSettle();
        expect(settingsFinder, findsOneWidget);

        rebuildRoot(() => imeBottom = 300.0);
        await tester.pumpAndSettle();
        expect(settingsFinder, findsNothing);
        rebuildRoot(() => imeBottom = 0.0);
        await tester.pumpAndSettle();

        // 3. Altitude-2 Priority Override: pending Approval auto-collapses
        // SETTINGS and suppresses SkyQueueRailIsland (P1-3).
        await tester.tap(arcFinder);
        await tester.pumpAndSettle();
        expect(settingsFinder, findsOneWidget);

        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: _LocalBackboneRig.sessionId,
            seq: 2,
            status: 'needs_permission',
            extraPayload: <String, Object?>{
              'queuedPrompts': <Map<String, Object?>>[
                <String, Object?>{'id': 'q-bg', 'text': 'Queued behind approval'},
              ],
              'pendingApprovals': <Map<String, Object?>>[
                <String, Object?>{
                  'approvalId': 'perm-override-1',
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': _LocalBackboneRig.sessionId,
                  'kind': 'permission',
                  'receivedAt': DateTime.utc(2026, 12, 26).toIso8601String(),
                  'permission': <String, Object?>{
                    'toolCallId': 'tc-1',
                    'toolName': 'run_command',
                    'title': 'Run command',
                    'options': <Map<String, Object?>>[
                      <String, Object?>{
                        'optionId': 'opt-once',
                        'name': 'Allow Once',
                        'kind': 'allow_once',
                      },
                    ],
                  },
                },
              ],
            },
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(settingsFinder, findsNothing);
        expect(
          find.byKey(const ValueKey<String>('sky-queue-anchor-badge')),
          findsNothing,
        );
        expect(find.byType(ApprovalSheetCard), findsOneWidget);

        // 4. R1-P1-1: switching sessionId while Singularity Deck is open calls
        // resetSessionStage(notify: false); deckOpenListenable must still sync
        // so Android Back pops ChatScreen cleanly instead of wedging PopScope.
        await tester.tap(find.byType(SingularityMassSlot));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(SingularityDeckSheet), findsOneWidget);

        rebuildChatRoute(() => activeSessionId = 'sess-local-switched');
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
        expect(find.byType(SingularityDeckSheet), findsNothing);

        await navKey.currentState!.maybePop();
        await tester.pump(const Duration(milliseconds: 350));
        expect(chatPopped, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group(
    'Pillar 3 · One-Pass Canonical Backbone + 360x792 Light & Dark Gate',
    () {
      for (final brightness in const <Brightness>[
        Brightness.dark,
        Brightness.light,
      ]) {
        testWidgets(
          'full TD-005..008a journey (${brightness.name}) passes zero-overflow & zero-idle-ticker gate',
          (tester) async {
            useNarrowPhoneViewport(tester);

            final rig = await _LocalBackboneRig.create(
              initialUiMode: PdaSettings.uiModeRoom,
              initialEntries: <Map<String, Object?>>[
                wireUserEntry(
                  id: 'u-1',
                  text: 'Walk me through the spatial design.',
                ),
                wireAssistantEntry(
                  id: 'a-1',
                  text:
                      'Sky Islands keeps every control floating cleanly.\n\n'
                      'Drag any peeled note directly onto the composer magnetic lip.',
                ),
              ],
            );
            addTearDown(rig.dispose);

            await tester.pumpWidget(
              _wrapChatApp(
                controller: rig.controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: _LocalBackboneRig.sessionId,
                brightness: brightness,
              ),
            );
            await tester.pumpAndSettle();

            // Verify legacy chrome / CoT button / tap-a-paragraph quote bar absent.
            expect(find.byTooltip('Chain of thought'), findsNothing);
            expect(
              find.byKey(const ValueKey<String>('room-paragraph-float-btn')),
              findsNothing,
            );
            expect(
              find.byKey(const ValueKey<String>('code-quick-bar')),
              findsNothing,
            );

            // 1. Open borderless SETTINGS via Top Arc tap.
            final arcDial = find.byKey(
              const ValueKey<String>('chat-top-arc-dial'),
            );
            await tester.tap(arcDial);
            await tester.pumpAndSettle();
            expect(
              find.byKey(
                const ValueKey<String>('chat-settings-constellation-overlay'),
              ),
              findsOneWidget,
            );

            // 2. Small-control-only destructive tear-off invariant (<= 88dp).
            final deleteTile = find.byKey(
              const ValueKey<String>('settings-delete-tear-off'),
            );
            expect(deleteTile, findsOneWidget);
            expect(
              tester.getSize(deleteTile).height,
              lessThanOrEqualTo(88.0),
            );

            // 3. Model Fission: tap to fracture -> pick Gemini 4 Flash
            // (formatted with double-line GEMINI kicker + 4 Flash title).
            final modelFission = find.byKey(
              const ValueKey<String>('settings-model-fission'),
            );
            await tester.tap(modelFission);
            await tester.pumpAndSettle();
            expect(find.text('4 Flash'), findsOneWidget);
            await tester.tap(
              find.byKey(
                const ValueKey<String>('sky-fission-shard-Gemini 4 Flash'),
              ),
            );
            await tester.pumpAndSettle();
            expect(
              rig.sent.any(
                (e) =>
                    e.type == HubMessageType.sessionConfigSet &&
                    e.payload['configId'] == 'model' &&
                    e.payload['value'] == 'gemini-4-flash',
              ),
              isTrue,
            );

            // 4. Effort Lever: tap cycles forward (medium -> high).
            final effortLever = find.byKey(
              const ValueKey<String>('settings-effort-lever'),
            );
            await tester.tap(effortLever);
            await tester.pumpAndSettle();
            expect(
              rig.sent.any(
                (e) =>
                    e.type == HubMessageType.sessionConfigSet &&
                    e.payload['configId'] == 'reasoning_effort' &&
                    e.payload['value'] == 'high',
              ),
              isTrue,
            );

            // 5. 4-way Flip Tiles: ROOM -> STUDIO & BYPASS PERMISSIONS.
            await tester.tap(
              find.byKey(const ValueKey<String>('settings-mode-flip-tile')),
            );
            await tester.pumpAndSettle();
            expect(rig.controller.isRoomMode, isFalse);

            await tester.tap(
              find.byKey(const ValueKey<String>('settings-bypass-flip-tile')),
            );
            await tester.pumpAndSettle();
            expect(
              rig.sent.any(
                (e) =>
                    e.type == HubMessageType.sessionConfigSet &&
                    e.payload['configId'] == 'mode' &&
                    e.payload['value'] == 'bypass-permissions',
              ),
              isTrue,
            );

            // 6. Hydraulic Press: hold COMPACT >= 560ms -> dispatches `/compact`.
            final compactTile = find.byKey(
              const ValueKey<String>('settings-compact-press'),
            );
            final hold = await tester.startGesture(
              tester.getCenter(compactTile),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 620));
            await hold.up();
            await tester.pump(const Duration(milliseconds: 900));
            await tester.pumpAndSettle();
            expect(
              rig.sent.any((e) => e.type == HubMessageType.sessionCompact),
              isTrue,
            );
            expect(
              find.byKey(
                const ValueKey<String>('chat-settings-constellation-overlay'),
              ),
              findsNothing,
            );

            // 7. Direct 2D floating card -> Composer Dock magnetic lip attach.
            final para = find.byKey(
              const ValueKey<String>('assistant-paragraph-a-1::0'),
            );
            expect(para, findsOneWidget);
            final peel = await tester.startGesture(tester.getCenter(para));
            await tester.pump();
            for (var i = 0; i < 6; i++) {
              await peel.moveBy(const Offset(24, 0));
              await tester.pump(const Duration(milliseconds: 16));
            }
            await peel.up();
            await tester.pumpAndSettle();
            expect(find.byType(FreeFloatingIslandCard), findsOneWidget);

            // Drag floating card down onto composer dock magnetic lip & release.
            final dockCenter = tester.getCenter(
              find.byKey(const ValueKey<String>('solo-composer-island')),
            );
            final cardDrag = await tester.startGesture(
              tester.getCenter(find.byType(FreeFloatingIslandCard)),
            );
            await cardDrag.moveTo(dockCenter);
            await tester.pump(const Duration(milliseconds: 24));
            expect(
              find.byKey(const ValueKey<String>('composer-magnetic-lip-hint')),
              findsOneWidget,
            );
            await cardDrag.up();
            await tester.pumpAndSettle();

            expect(find.byType(QuotedContextPill), findsOneWidget);
            expect(
              find.byKey(const ValueKey<String>('composer-quoted-context-pill')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey<String>('quoted-context-pill-tear-off')),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: find.byType(QuotedContextPill),
                matching: find.byIcon(Icons.close_rounded),
              ),
              findsNothing,
            );

            // 8. Round-trip Top Arc Stage-1 drag: STUDIO -> ROOM.
            final arcDrag = await tester.startGesture(
              tester.getCenter(arcDial),
            );
            await arcDrag.moveBy(const Offset(0, 72));
            await tester.pump(const Duration(milliseconds: 32));
            await arcDrag.up();
            await tester.pumpAndSettle();
            expect(rig.controller.isRoomMode, isTrue);

            // Zero overflow / zero uncaught exceptions / zero idle tickers.
            expect(tester.takeException(), isNull);
          },
        );
      }
    },
  );
}
