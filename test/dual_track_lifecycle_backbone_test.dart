import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';

import 'support/async_test_helpers.dart';
import 'support/fake_keep_alive_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

/// Minimal real loopback Hub Relay HTTP + WebSocket test server.
///
/// Speaks the authentic `/v1/nodes` REST and `/v1/ws` WebSocket wire contract
/// without mocking internal [HubClientTransport] or [HubRelayClient] code.
final class _LoopbackHubServer {
  late final HttpServer server;
  final List<HubEnvelope> received = <HubEnvelope>[];
  final TestSignal _receivedSignal = TestSignal();
  WebSocket? activeSocket;
  bool dropPromptCancel = false;
  bool _closed = false;
  int wsConnectCount = 0;

  Future<void> waitForEnvelopeCount(String type, int count) =>
      waitForListenable(
        _receivedSignal,
        () => received.where((e) => e.type == type).length >= count,
        reason: 'Timed out waiting for $count "$type" envelopes on loopback hub',
      );

  static const String remoteNodeId = 'node-relay-1';
  static const String remoteSessionId = 'sess-remote-1';

  int _remoteSeq = 1;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handleRequest);
  }

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> _handleRequest(HttpRequest req) async {
    if (req.uri.path == '/v1/nodes') {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': remoteNodeId,
                'name': 'Remote Workstation',
                'kind': 'desktop',
                'platform': 'linux',
                'arch': 'x86_64',
                'online': true,
                'agents': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'demo-acp',
                    'name': 'Demo ACP',
                    'installed': true,
                    'authStatus': 'signed_in',
                  },
                ],
                'sessions': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': remoteSessionId,
                    'nodeId': remoteNodeId,
                    'title': 'Remote Relay Session',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': '/home/dev/remote-repo',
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
      wsConnectCount++;
      activeSocket = ws;
      ws.listen((raw) {
        if (_closed || raw is! String) return;
        final decoded = (jsonDecode(raw) as Map<Object?, Object?>)
            .cast<String, Object?>();
        final env = HubEnvelope.fromJson(decoded);
        received.add(env);
        _onEnvelope(ws, env);
        _receivedSignal.emit();
      });
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _onEnvelope(WebSocket ws, HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.sessionSubscribe:
        final sid = (env.payload['sessionId'] as String?) ?? remoteSessionId;
        sendEnvelope(
          ws,
          wireSnapshotEnvelope(
            nodeId: remoteNodeId,
            sessionId: sid,
            seq: _remoteSeq,
            status: 'idle',
            title: 'Remote Relay Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'ru-0', text: 'Initial remote turn'),
              wireAssistantEntry(id: 'ra-0', text: 'Remote baseline reply'),
            ],
          ),
        );
      case HubMessageType.promptSend:
        final sid = (env.payload['sessionId'] as String?) ?? remoteSessionId;
        sendEnvelope(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: remoteNodeId,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
        _remoteSeq++;
        sendEnvelope(
          ws,
          wireDeltaEnvelope(
            nodeId: remoteNodeId,
            sessionId: sid,
            seq: _remoteSeq,
            ops: <Map<String, Object?>>[
              const <String, Object?>{
                'op': 'status_update',
                'status': 'running',
                'activityState': 'talking',
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireAssistantEntry(
                  id: 'ra-stream',
                  text: 'Remote streaming reply...',
                  isStreaming: true,
                ),
              },
            ],
          ),
        );
      case HubMessageType.promptCancel:
        if (!dropPromptCancel) {
          sendEnvelope(
            ws,
            HubEnvelope(
              type: HubMessageType.ack,
              nodeId: remoteNodeId,
              correlationId: env.id,
              payload: const <String, Object?>{'ok': true},
            ),
          );
        }
      default:
        break;
    }
  }

  void sendEnvelope(WebSocket ws, HubEnvelope env) {
    if (_closed || ws.readyState != WebSocket.open || ws.closeCode != null) {
      return;
    }
    try {
      ws.add(jsonEncode(env.toJson()));
    } on StateError {
      // Ignore concurrent sink close during forced drop or teardown.
    }
  }

  Future<void> forceDropSocket() async {
    final ws = activeSocket;
    activeSocket = null;
    if (ws != null) {
      await ws.close(WebSocketStatus.goingAway, 'simulated drop');
    }
  }

  Future<void> close() async {
    _closed = true;
    await forceDropSocket();
    await server.close(force: true);
    _receivedSignal.dispose();
  }
}

void main() {
  test(
    'Local FFI <-> Relay WS Dual-Track Lifecycle Backbone: '
    'create -> prompt/queue -> forward switch -> cancel watchdog -> compaction -> '
    'reconnect/hydrate -> symmetric return -> teardown',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final httpOverrides = _DirectHttpOverrides();
      await HttpOverrides.runZoned(() async {
        final tmpDir = Directory.systemTemp.createTempSync('dual_track_bb_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final hub = _LoopbackHubServer();
        await hub.start();
        addTearDown(hub.close);

        final localHarness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          localHarness.dispose();
          await localHarness.service.flushPersistedSessions();
        });

        final keepAliveBridge = FakeKeepAliveBridge();
        final keepAlive = PdaKeepAliveCoordinator(
          bridge: keepAliveBridge,
          idleGraceDuration: Duration.zero,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'pgt_example0001',
              deviceId: 'dev_mobile_01',
              deviceName: 'Test PDA',
            ),
          ),
          localAcpdService: localHarness.service,
          keepAliveCoordinator: keepAlive,
          autoReconnect: false,
          enableLocalAcpd: true,
          cancelRecoveryTimeout: const Duration(milliseconds: 80),
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        // 1. Connect dual-track: Local FFI + real loopback Relay WS both online.
        await controller.init(autoConnect: false);
        await localHarness.service.init();
        await controller.connect();
        expect(controller.isConnected, isTrue);
        expect(hub.wsConnectCount, 1);
        final nodeIds = controller.nodes.map((n) => n.nodeId).toList();
        expect(nodeIds.first, kLocalPhoneNodeId);
        expect(nodeIds, contains(_LoopbackHubServer.remoteNodeId));

        // 2. Local FFI track: create -> stream assistant_message -> FIFO queue -> keep-alive active.
        final localSession = await controller.createRemoteSession(
          nodeId: kLocalPhoneNodeId,
          agentId: 'demo-acp',
          title: 'Local Track Session',
        );
        final localSid = localSession.id;
        controller.subscribeSession(
          kLocalPhoneNodeId,
          localSid,
          trigger: HubSubscribeTrigger.manual,
        );
        localHarness.emitDelta(
          sessionId: localSid,
          seq: 2,
          ops: <Map<String, Object?>>[
            const <String, Object?>{'op': 'status_update', 'status': 'running'},
            <String, Object?>{
              'op': 'entry_append',
              'entry': wireAssistantEntry(
                id: 'la-1',
                text: 'Local FFI reply preserved across switches.',
                isStreaming: true,
              ),
            },
            const <String, Object?>{
              'op': 'queue_replace',
              'queuedPrompts': <Map<String, Object?>>[
                <String, Object?>{'id': 'q-1', 'text': 'Queued local follow-up'},
              ],
            },
          ],
        );
        await waitForListenable(
          controller,
          () =>
              controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive &&
              controller
                      .runtimeStateFor(kLocalPhoneNodeId, localSid)
                      .queuedPrompts
                      .length ==
                  1,
          reason: 'local FFI delta did not activate session and populate queue',
        );
        expect(
          controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive,
          isTrue,
        );
        expect(
          controller.runtimeStateFor(kLocalPhoneNodeId, localSid).queuedPrompts,
          hasLength(1),
        );

        // 3. Forward switch (Local FFI -> Relay WS): open & prompt remote session over real WS.
        controller.subscribeSession(
          _LoopbackHubServer.remoteNodeId,
          _LoopbackHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _LoopbackHubServer.remoteNodeId,
                    _LoopbackHubServer.remoteSessionId,
                  )
                  ?.entries
                  .any((e) => e.id == 'ra-0') ??
              false,
          reason: 'remote session baseline snapshot did not arrive',
        );
        expect(
          controller
              .mirrorFor(
                _LoopbackHubServer.remoteNodeId,
                _LoopbackHubServer.remoteSessionId,
              )
              ?.entries
              .any((e) => e.id == 'ra-0'),
          isTrue,
        );

        await controller.sendMessage(
          nodeId: _LoopbackHubServer.remoteNodeId,
          sessionId: _LoopbackHubServer.remoteSessionId,
          rawInput: 'Run remote task',
        );
        await waitForListenable(
          controller,
          () => controller
              .resolveRunStatus(
                _LoopbackHubServer.remoteNodeId,
                _LoopbackHubServer.remoteSessionId,
              )
              .isActive,
          reason: 'remote session did not transition to active after sendMessage',
        );
        expect(
          controller
              .resolveRunStatus(
                _LoopbackHubServer.remoteNodeId,
                _LoopbackHubServer.remoteSessionId,
              )
              .isActive,
          isTrue,
        );

        // 4. Cancel + bounded watchdog recovery on unresponsive Relay track (local track unaffected!).
        hub.dropPromptCancel = true;
        final preWatchdogSubscribes = hub.received
            .where((e) => e.type == HubMessageType.sessionSubscribe)
            .length;
        controller.cancelTurn(
          _LoopbackHubServer.remoteNodeId,
          _LoopbackHubServer.remoteSessionId,
        );
        await hub.waitForEnvelopeCount(
          HubMessageType.sessionSubscribe,
          preWatchdogSubscribes + 1,
        );
        await waitForListenable(
          controller,
          () {
            final mirror = controller.mirrorFor(
              _LoopbackHubServer.remoteNodeId,
              _LoopbackHubServer.remoteSessionId,
            );
            return !controller
                    .resolveRunStatus(
                      _LoopbackHubServer.remoteNodeId,
                      _LoopbackHubServer.remoteSessionId,
                    )
                    .isActive &&
                mirror != null &&
                !mirror.entries.any((e) => e.id == 'ra-stream');
          },
          reason: 'bounded cancel watchdog did not settle unresponsive remote session',
        );
        expect(
          controller
              .resolveRunStatus(
                _LoopbackHubServer.remoteNodeId,
                _LoopbackHubServer.remoteSessionId,
              )
              .isActive,
          isFalse,
        );
        expect(
          controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive,
          isTrue,
          reason: 'Remote watchdog recovery must never clobber local FFI session',
        );

        // 5. Compaction lifecycle on Local FFI track: active -> finalized -> settled.
        localHarness.emitDelta(
          sessionId: localSid,
          seq: 3,
          ops: <Map<String, Object?>>[
            const <String, Object?>{
              'op': 'usage_update',
              'usage': <String, Object?>{'compactionInProgress': true},
            },
            <String, Object?>{
              'op': 'entry_append',
              'entry': wireCompactionEntry(id: 'lcmp-1', status: 'in_progress'),
            },
          ],
        );
        await waitForListenable(
          controller,
          () => controller
              .runtimeStateFor(kLocalPhoneNodeId, localSid)
              .compactionInProgress,
          reason: 'local compactionInProgress delta did not apply',
        );
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, localSid)
              .compactionInProgress,
          isTrue,
        );
        localHarness.emitDelta(
          sessionId: localSid,
          seq: 4,
          ops: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_finalize',
              'entryId': 'lcmp-1',
              'status': 'completed',
            },
            <String, Object?>{'op': 'queue_replace', 'queuedPrompts': <Object?>[]},
            <String, Object?>{'op': 'status_update', 'status': 'idle'},
          ],
        );
        await waitForListenable(
          controller,
          () =>
              !controller
                  .runtimeStateFor(kLocalPhoneNodeId, localSid)
                  .compactionInProgress &&
              !controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive,
          reason: 'local compaction finalize delta did not settle session',
        );
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, localSid)
              .compactionInProgress,
          isFalse,
        );
        expect(
          controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive,
          isFalse,
        );

        // 6. Reconnect / hydrate continuity: unexpected Relay drop marks remote resync
        // without tainting local mirror; reconnect automatically re-subscribes remote.
        await hub.forceDropSocket();
        await waitForListenable(
          controller,
          () => !controller.isConnected,
          reason: 'controller did not observe forced Relay WS disconnect',
        );
        expect(controller.isConnected, isFalse);
        expect(
          controller.mirrorStore.isAwaitingResync(kLocalPhoneNodeId, localSid),
          isFalse,
        );

        final preReconnectSubscribes = hub.received
            .where((e) => e.type == HubMessageType.sessionSubscribe)
            .length;
        await controller.connect(preserveMirrors: true);
        await hub.waitForEnvelopeCount(
          HubMessageType.sessionSubscribe,
          preReconnectSubscribes + 1,
        );
        await waitForListenable(
          controller,
          () => !controller.mirrorStore.isAwaitingResync(
            _LoopbackHubServer.remoteNodeId,
            _LoopbackHubServer.remoteSessionId,
          ),
          reason: 'remote session did not finish resync after reconnect',
        );
        expect(controller.isConnected, isTrue);
        expect(hub.wsConnectCount, 2);
        expect(
          hub.received.where((e) => e.type == HubMessageType.sessionSubscribe).length,
          greaterThanOrEqualTo(2),
        );

        // 7. Symmetric return (Relay WS -> Local FFI): local transcript continuity intact.
        final localMirror = controller.mirrorFor(kLocalPhoneNodeId, localSid);
        expect(localMirror, isNotNull);
        expect(
          localMirror!.entries.any(
            (e) =>
                e.id == 'la-1' &&
                e.type == kWireAssistantMessage &&
                e.text.contains('preserved across switches'),
          ),
          isTrue,
        );
        await controller.disconnect();
        expect(controller.isConnected, isFalse);
      }, createHttpClient: httpOverrides.createHttpClient);
    },
  );
}
