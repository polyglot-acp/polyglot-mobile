import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/async_test_helpers.dart';
import 'support/fake_audio_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/fake_mcp_delegate.dart';
import 'support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

/// Authentic loopback Hub server speaking `/v1/nodes` + `/v1/ws` for
/// `prompt.queue.control` wire-contract & state-transition verification.
final class _QueueControlLoopbackHub {
  static const String remoteNodeId = 'node-desktop-1';
  static const String remoteSessionId = 'sess-remote-q1';

  late final HttpServer server;
  final List<HubEnvelope> received = <HubEnvelope>[];
  bool failNextControl = false;

  int _seq = 2;
  bool _isPaused = true;
  String? _pauseReason = 'Turn cancelled by user';
  final List<Map<String, Object?>> _queue = <Map<String, Object?>>[
    <String, Object?>{'id': 'q-1', 'text': 'Follow-up prompt one'},
    <String, Object?>{'id': 'q-2', 'text': 'Follow-up prompt two'},
  ];

  String get baseUrl => 'http://127.0.0.1:${server.port}';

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
                'nodeId': remoteNodeId,
                'name': 'Desktop Lab',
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
                    'id': remoteSessionId,
                    'nodeId': remoteNodeId,
                    'title': 'Remote Paused Queue',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': '/home/dev/project',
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

  void _onEnvelope(WebSocket ws, HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.sessionSubscribe:
        final sid = (env.payload['sessionId'] as String?) ?? remoteSessionId;
        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: remoteNodeId,
            payload: <String, Object?>{
              'nodeId': remoteNodeId,
              'sessionId': sid,
              'seq': _seq,
              'totalEntryCount': 2,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': <String, Object?>{
                'id': sid,
                'nodeId': remoteNodeId,
                'title': 'Remote Paused Queue',
                'agentId': 'demo-acp',
                'status': 'idle',
                'workspacePath': '/home/dev/project',
              },
              'entries': <Map<String, Object?>>[
                wireUserEntry(id: 'u-1', seq: 1, text: 'Initial prompt'),
                wireAssistantEntry(id: 'a-1', seq: 2, text: 'Stopped mid-turn.'),
              ],
              'queuedPrompts': List<Map<String, Object?>>.from(_queue),
              'isQueuePaused': _isPaused,
              if (_pauseReason != null) 'queuePauseReason': _pauseReason,
            },
          ),
        );
      case HubMessageType.promptQueueControl:
        if (failNextControl) {
          failNextControl = false;
          _send(
            ws,
            HubEnvelope(
              type: HubMessageType.error,
              nodeId: remoteNodeId,
              correlationId: env.id,
              payload: const <String, Object?>{
                'code': 'queue_control_failed',
                'message': 'Simulated host failure',
              },
            ),
          );
          return;
        }
        final sid = (env.payload['sessionId'] as String?) ?? remoteSessionId;
        final action = (env.payload['action'] as String?) ?? '';
        final itemId = env.payload['itemId'] as String?;
        final text = env.payload['text'] as String?;
        final pauseReason = env.payload['pauseReason'] as String?;

        switch (action) {
          case 'pause':
            _isPaused = true;
            _pauseReason = pauseReason ?? 'Paused by user';
          case 'resume':
            _isPaused = false;
            _pauseReason = null;
          case 'remove':
            _queue.removeWhere((item) => item['id'] == itemId);
          case 'update':
            for (final item in _queue) {
              if (item['id'] == itemId && text != null) {
                item['text'] = text;
              }
            }
          case 'clear':
            _queue.clear();
            _isPaused = false;
            _pauseReason = null;
        }

        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: remoteNodeId,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
        _seq++;
        _send(
          ws,
          wireDeltaEnvelope(
            nodeId: remoteNodeId,
            sessionId: sid,
            seq: _seq,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'queue_replace',
                'queuedPrompts': List<Map<String, Object?>>.from(_queue),
                'isPaused': _isPaused,
                if (_pauseReason != null) 'pauseReason': _pauseReason,
              },
            ],
          ),
        );
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Remote prompt.queue.control Dual-Track Backbone', () {
    test(
      'controlPromptQueue forwards pause/resume/update/remove/clear over Relay WS, '
      'updates mirror state, surfaces host errors, and rejects when offline',
      () async {
        HttpOverrides.global = _DirectHttpOverrides();
        addTearDown(() => HttpOverrides.global = null);

        final hub = _QueueControlLoopbackHub();
        await hub.start();
        addTearDown(hub.close);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(serverUrl: hub.baseUrl, token: 'pgt_example0001'),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);

          // Offline guard surfaces clean HubRelayException instead of UnsupportedError.
          await expectLater(
            controller.controlPromptQueue(
              nodeId: _QueueControlLoopbackHub.remoteNodeId,
              sessionId: _QueueControlLoopbackHub.remoteSessionId,
              action: 'resume',
            ),
            throwsA(isA<HubRelayException>()),
          );

        PdaSessionRuntimeState currentRt() => controller.mirrorStore.runtimeStateFor(
          _QueueControlLoopbackHub.remoteNodeId,
          _QueueControlLoopbackHub.remoteSessionId,
        );

        await controller.connect();
        controller.subscribeSession(
          _QueueControlLoopbackHub.remoteNodeId,
          _QueueControlLoopbackHub.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await waitForListenable(
          controller,
          () => currentRt().queuedPrompts.length == 2 && currentRt().isQueuePaused,
          reason: 'initial remote paused queue snapshot did not arrive',
        );

        final initialRt = currentRt();
        expect(initialRt.isQueuePaused, isTrue);
        expect(initialRt.queuedPrompts.length, 2);

        // 1. Resume paused remote queue.
        await controller.controlPromptQueue(
          nodeId: _QueueControlLoopbackHub.remoteNodeId,
          sessionId: _QueueControlLoopbackHub.remoteSessionId,
          action: 'resume',
        );
        await waitForListenable(
          controller,
          () => !currentRt().isQueuePaused,
          reason: 'queue resume delta did not update mirror',
        );
        expect(currentRt().isQueuePaused, isFalse);

        // 2. Pause with pauseReason.
        await controller.controlPromptQueue(
          nodeId: _QueueControlLoopbackHub.remoteNodeId,
          sessionId: _QueueControlLoopbackHub.remoteSessionId,
          action: 'pause',
          pauseReason: 'Reviewing plan',
        );
        await waitForListenable(
          controller,
          () =>
              currentRt().isQueuePaused &&
              currentRt().queuePauseReason == 'Reviewing plan',
          reason: 'queue pause delta did not update mirror',
        );
        final pausedRt = currentRt();
        expect(pausedRt.isQueuePaused, isTrue);
        expect(pausedRt.queuePauseReason, 'Reviewing plan');

        // 3. Update & Remove single item.
        await controller.controlPromptQueue(
          nodeId: _QueueControlLoopbackHub.remoteNodeId,
          sessionId: _QueueControlLoopbackHub.remoteSessionId,
          action: 'update',
          itemId: 'q-2',
          text: 'Edited follow-up two',
        );
        await controller.controlPromptQueue(
          nodeId: _QueueControlLoopbackHub.remoteNodeId,
          sessionId: _QueueControlLoopbackHub.remoteSessionId,
          action: 'remove',
          itemId: 'q-1',
        );
        await waitForListenable(
          controller,
          () =>
              currentRt().queuedPrompts.length == 1 &&
              currentRt().queuedPrompts.single.text == 'Edited follow-up two',
          reason: 'queue update/remove delta did not update mirror',
        );
        final afterRemove = currentRt();
        expect(afterRemove.queuedPrompts.map((e) => e.id), <String>['q-2']);
        expect(afterRemove.queuedPrompts.single.text, 'Edited follow-up two');

        // 4. Clear queue.
        await controller.controlPromptQueue(
          nodeId: _QueueControlLoopbackHub.remoteNodeId,
          sessionId: _QueueControlLoopbackHub.remoteSessionId,
          action: 'clear',
        );
        await waitForListenable(
          controller,
          () => currentRt().queuedPrompts.isEmpty && !currentRt().isQueuePaused,
          reason: 'queue clear delta did not update mirror',
        );
        final cleared = currentRt();
        expect(cleared.queuedPrompts, isEmpty);
        expect(cleared.isQueuePaused, isFalse);

        // 5. Host RPC error surfaces cleanly via correlated error envelope.
        hub.failNextControl = true;
        await expectLater(
          controller.controlPromptQueue(
            nodeId: _QueueControlLoopbackHub.remoteNodeId,
            sessionId: _QueueControlLoopbackHub.remoteSessionId,
            action: 'resume',
          ),
          throwsA(
            predicate<Object>(
              (e) => e.toString().contains('Simulated host failure'),
            ),
          ),
        );

        // Verify canonical wire contract matches polyglot-server PromptQueueControlPayload.
        final controlEnvs = hub.received
            .where((e) => e.type == HubMessageType.promptQueueControl)
            .toList();
        expect(controlEnvs.length, 6);
        expect(controlEnvs[0].nodeId, _QueueControlLoopbackHub.remoteNodeId);
        expect(controlEnvs[0].payload, <String, Object?>{
          'nodeId': _QueueControlLoopbackHub.remoteNodeId,
          'sessionId': _QueueControlLoopbackHub.remoteSessionId,
          'action': 'resume',
        });
        expect(controlEnvs[1].payload['pauseReason'], 'Reviewing plan');
        expect(controlEnvs[2].payload['itemId'], 'q-2');
        expect(controlEnvs[2].payload['text'], 'Edited follow-up two');
        expect(controlEnvs[3].payload['itemId'], 'q-1');
        expect(controlEnvs[4].payload['action'], 'clear');
      },
    );

    testWidgets(
      'ChatScreen exposes Resume, Pause, Remove, and Clear controls for remote '
      'Relay sessions on 360x792 viewport with zero overflow',
      (tester) async {
        HttpOverrides.global = _DirectHttpOverrides();
        addTearDown(() => HttpOverrides.global = null);

        useNarrowPhoneViewport(tester);
        final hub = _QueueControlLoopbackHub();
        await tester.runAsync(hub.start);
        addTearDown(() => tester.runAsync(hub.close));

        final voiceBridge = FakeVoiceAudioBridge();
        addTearDown(voiceBridge.dispose);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'pgt_example0001',
              uiMode: PdaSettings.uiModeStudio,
            ),
          ),
          voiceAudioBridge: voiceBridge,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        PdaSessionRuntimeState currentRt() => controller.mirrorStore.runtimeStateFor(
          _QueueControlLoopbackHub.remoteNodeId,
          _QueueControlLoopbackHub.remoteSessionId,
        );

        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.connect();
          controller.subscribeSession(
            _QueueControlLoopbackHub.remoteNodeId,
            _QueueControlLoopbackHub.remoteSessionId,
            trigger: HubSubscribeTrigger.manual,
          );
          await waitForListenable(
            controller,
            () => currentRt().queuedPrompts.length == 2 && currentRt().isQueuePaused,
            reason: 'initial remote paused queue snapshot did not arrive',
          );
        });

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
              home: ChatScreen(
                controller: controller,
                nodeId: _QueueControlLoopbackHub.remoteNodeId,
                sessionId: _QueueControlLoopbackHub.remoteSessionId,
              ),
            ),
          ),
        );
        await tester.runAsync(flushEventQueue);
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        // Remote paused queue starts as dynamic 1D anchor and expands on tap
        // to expose Resume, Clear, and per-item Remove.
        final anchor = find.byKey(const ValueKey<String>('sky-queue-anchor-badge'));
        expect(anchor, findsOneWidget);
        await tester.tap(anchor);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey<String>('chat-prompt-queue-strip')), findsOneWidget);
        expect(find.text('Resume'), findsAtLeastNWidgets(1));
        expect(find.text('Clear'), findsOneWidget);
        expect(find.byIcon(Icons.close_rounded), findsNWidgets(2));

        // Tap Resume inside queue strip -> sends prompt.queue.control(resume) -> switches to Pause.
        final strip = find.byKey(const ValueKey<String>('chat-prompt-queue-strip'));
        await tester.tap(find.descendant(of: strip, matching: find.text('Resume')));
        await tester.runAsync(
          () => waitForListenable(
            controller,
            () => !currentRt().isQueuePaused,
            reason: 'queue resume delta did not arrive after tapping Resume',
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.descendant(of: strip, matching: find.text('Pause')), findsOneWidget);

        // Tap per-item Remove on first queued prompt -> leaves 1 queued prompt.
        await tester.tap(
          find.descendant(of: strip, matching: find.byIcon(Icons.close_rounded)).first,
        );
        await tester.runAsync(
          () => waitForListenable(
            controller,
            () => currentRt().queuedPrompts.length == 1,
            reason: 'queue remove delta did not arrive after tapping Remove',
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(of: strip, matching: find.byIcon(Icons.close_rounded)),
          findsOneWidget,
        );

        // Tap Clear -> empties remote queue and dismisses strip.
        await tester.tap(find.descendant(of: strip, matching: find.text('Clear')));
        await tester.runAsync(
          () => waitForListenable(
            controller,
            () => currentRt().queuedPrompts.isEmpty,
            reason: 'queue clear delta did not arrive after tapping Clear',
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey<String>('chat-prompt-queue-strip')), findsNothing);

        final actions = hub.received
            .where((e) => e.type == HubMessageType.promptQueueControl)
            .map((e) => e.payload['action'])
            .toList();
        expect(actions, <Object?>['resume', 'remove', 'clear']);
      },
    );

    test(
      'PdaRelayHostBridge validates and forwards inbound prompt.queue.control '
      'symmetrically to local acpd-ffi and relays ack + queue_replace delta back',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('pda_host_qctrl_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });
        await harness.service.init();

        final mcp = PdaMcpServer(delegate: FakeMcpDelegate());
        final hubOut = <HubEnvelope>[];
        final hubOutSignal = TestSignal();
        addTearDown(hubOutSignal.dispose);
        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => harness.service,
          getMcpServer: () => mcp,
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          isShareEnabled: () => true,
          getLocalNodeId: () => 'dev_phone_host',
          getLocalDeviceName: () => 'Pixel Host',
          getAppVersion: () => '0.1.0+1',
          isPhoneUseExposed: () => false,
          sendEnvelope: (env) {
            hubOut.add(env);
            hubOutSignal.emit();
          },
          sendCorrelatedRpc:
              (env, {Duration? timeout, String? timeoutMessage}) async =>
                  const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({String? workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({String? agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
        );
        addTearDown(bridge.dispose);

        final localSub = harness.service.envelopeStream.listen(
          bridge.handleLocalEngineEnvelope,
        );
        addTearDown(localSub.cancel);

        // 1. Malformed inbound payload (missing action) returns invalid_payload error.
        final handledBad = bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-bad-1',
            type: HubMessageType.promptQueueControl,
            nodeId: 'dev_phone_host',
            payload: const <String, Object?>{'sessionId': 'phone-sess-1'},
          ),
        );
        expect(handledBad, isTrue);
        expect(hubOut.last.type, HubMessageType.error);
        expect(hubOut.last.correlationId, 'req-bad-1');
        expect(hubOut.last.payload['code'], 'invalid_payload');
        expect(
          harness.sent.where((e) => e.type == HubMessageType.promptQueueControl),
          isEmpty,
        );

        // 2. Valid inbound prompt.queue.control forwards to local acpd-ffi,
        // relays correlated ack back, and forwards resulting queue_replace delta.
        harness.customHandler = (env) {
          if (env.type == HubMessageType.promptQueueControl) {
            harness.emitAck(env.correlationId ?? env.id, detail: 'queue_resumed');
            harness.emitDelta(
              sessionId: (env.payload['sessionId'] as String?) ?? 'phone-sess-1',
              seq: 3,
              ops: const <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': <Object?>[],
                  'isPaused': false,
                },
              ],
            );
          }
        };

        hubOut.clear();
        final handledOk = bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-ok-1',
            type: HubMessageType.promptQueueControl,
            nodeId: 'dev_phone_host',
            payload: const <String, Object?>{
              'nodeId': 'dev_phone_host',
              'sessionId': 'phone-sess-1',
              'action': 'resume',
            },
          ),
        );
        expect(handledOk, isTrue);
        await waitForListenable(
          hubOutSignal,
          () =>
              hubOut.any((e) => e.type == HubMessageType.ack) &&
              hubOut.any((e) => e.type == HubMessageType.sessionDelta),
          reason: 'bridge did not relay ack and queue_replace delta',
        );

        final forwarded = harness.sent
            .where((e) => e.type == HubMessageType.promptQueueControl)
            .single;
        expect(forwarded.nodeId, kLocalPhoneNodeId);
        expect(forwarded.payload['nodeId'], kLocalPhoneNodeId);
        expect(forwarded.payload['sessionId'], 'phone-sess-1');
        expect(forwarded.payload['action'], 'resume');

        expect(
          hubOut.any(
            (e) =>
                e.type == HubMessageType.ack &&
                e.correlationId == 'req-ok-1' &&
                e.nodeId == 'dev_phone_host',
          ),
          isTrue,
        );
        expect(
          hubOut.any(
            (e) =>
                e.type == HubMessageType.sessionDelta &&
                e.nodeId == 'dev_phone_host' &&
                e.payload['sessionId'] == 'phone-sess-1',
          ),
          isTrue,
        );
      },
    );
  });
}
