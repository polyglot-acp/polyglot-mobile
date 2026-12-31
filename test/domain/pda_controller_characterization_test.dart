import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_self_updater.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';

import '../support/async_test_helpers.dart';
import '../support/fake_audio_bridge.dart';
import '../support/fake_keep_alive_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/fake_phone_use_backend.dart';
import '../support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

TextByteSlice _fullTextSlice(String text) {
  final byteLen = utf8.encode(text).length;
  return TextByteSlice(
    offsetBytes: 0,
    lengthBytes: byteLen,
    totalBytes: byteLen,
    isComplete: true,
  );
}

HubEnvelope _textAppendDelta({
  required String nodeId,
  required String sessionId,
  required int seq,
  required String entryId,
  required String delta,
}) => wireDeltaEnvelope(
  nodeId: nodeId,
  sessionId: sessionId,
  seq: seq,
  ops: <Map<String, Object?>>[
    <String, Object?>{
      'op': 'text_append',
      'entryId': entryId,
      'field': 'text',
      'delta': delta,
    },
  ],
);

/// Minimal loopback Hub Relay HTTP + WebSocket test server implementing the
/// v1 REST (`/v1/health`, `/v1/pair`, `/v1/nodes`) and `/v1/ws` wire contract.
final class _CharacterizationHubServer {
  late final HttpServer _server;
  final List<HubEnvelope> received = <HubEnvelope>[];
  final List<Map<String, Object?>> pairRequests = <Map<String, Object?>>[];
  final TestSignal receivedSignal = TestSignal();
  WebSocket? activeSocket;

  static const String remoteNodeId = 'node-remote-1';
  static const String remoteSessionId = 'sess-remote-1';

  int healthRequestCount = 0;
  int nodesRequestCount = 0;
  int wsConnectCount = 0;
  int wsDisconnectCount = 0;

  Completer<void>? healthGate;
  Completer<void>? pairGate;
  int healthStatusCode = HttpStatus.ok;
  int pairStatusCode = HttpStatus.ok;
  String pairErrorMessage = 'Invalid or expired pairing code';
  String issuedDeviceId = 'dev-mobile-01';
  String issuedDeviceName = 'Paired PDA';
  String issuedToken = 'tok_example0001';

  bool dropPromptCancel = false;
  bool respondToSubscribe = true;
  int subscribeSnapshotSeq = 1;
  int deleteSessionStatusCode = HttpStatus.ok;
  String deleteSessionError = 'Delete failed on remote node';

  bool _closed = false;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  List<HubEnvelope> envelopesOfType(String type) =>
      received.where((e) => e.type == type).toList(growable: false);

  Future<void> waitForEnvelopeCount(String type, int count) =>
      waitForListenable(
        receivedSignal,
        () => envelopesOfType(type).length >= count,
        reason: 'Timed out waiting for $count "$type" envelope(s)',
      );

  Future<void> waitForNodesRequestCount(int count) => waitForListenable(
    receivedSignal,
    () => nodesRequestCount >= count,
    reason: 'Timed out waiting for $count /v1/nodes request(s)',
  );

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handleRequest);
  }

  Future<void> _handleRequest(HttpRequest req) async {
    if (req.uri.path == '/v1/health') {
      healthRequestCount++;
      final gate = healthGate;
      if (gate != null && !gate.isCompleted) {
        await gate.future;
      }
      if (healthStatusCode != HttpStatus.ok) {
        req.response
          ..statusCode = healthStatusCode
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(const <String, Object?>{
              'error': 'service_unavailable',
              'message': 'Hub health probe failed',
            }),
          );
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(const <String, Object?>{
            'ok': true,
            'service': 'polyglot-hub',
            'version': '1.2.3',
            'protocolVersion': kHubProtocolVersion,
            'onlineNodes': 1,
          }),
        );
      await req.response.close();
      return;
    }

    if (req.uri.path == '/v1/pair') {
      final rawBody = await utf8.decoder.bind(req).join();
      final decoded = (jsonDecode(rawBody) as Map<Object?, Object?>)
          .cast<String, Object?>();
      pairRequests.add(decoded);
      final gate = pairGate;
      if (gate != null && !gate.isCompleted) {
        await gate.future;
      }
      if (pairStatusCode != HttpStatus.ok) {
        req.response
          ..statusCode = pairStatusCode
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{
              'error': 'invalid_pairing_code',
              'message': pairErrorMessage,
            }),
          );
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'deviceId': issuedDeviceId,
            'deviceName': issuedDeviceName,
            'role': decoded['role'] ?? 'dual',
            'token': issuedToken,
            'issuedAt': '2026-12-30T00:00:00Z',
          }),
        );
      await req.response.close();
      return;
    }

    if (req.uri.path == '/v1/nodes') {
      nodesRequestCount++;
      receivedSignal.emit();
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
                    'title': 'Remote Session',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': '/workspace/demo',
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
      ws.listen(
        (raw) {
          if (_closed || raw is! String) return;
          final decoded = (jsonDecode(raw) as Map<Object?, Object?>)
              .cast<String, Object?>();
          final env = HubEnvelope.fromJson(decoded);
          received.add(env);
          _onEnvelope(ws, env);
          receivedSignal.emit();
        },
        onDone: () {
          wsDisconnectCount++;
          if (identical(activeSocket, ws)) {
            activeSocket = null;
          }
          receivedSignal.emit();
        },
      );
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _onEnvelope(WebSocket ws, HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.nodeRegister:
        sendEnvelope(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: env.nodeId,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
      case HubMessageType.sessionSubscribe:
        if (!respondToSubscribe) return;
        final sid = (env.payload['sessionId'] as String?) ?? remoteSessionId;
        sendEnvelope(
          ws,
          wireSnapshotEnvelope(
            nodeId: remoteNodeId,
            sessionId: sid,
            seq: subscribeSnapshotSeq,
            status: 'idle',
            title: 'Remote Session',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'ra-0', text: 'Remote baseline reply'),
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
      case HubMessageType.sessionConfigSet:
        sendEnvelope(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: env.nodeId ?? remoteNodeId,
            correlationId: env.id,
            payload: const <String, Object?>{'ok': true},
          ),
        );
      case HubMessageType.nodeMcpCall:
        final toolName = env.payload['toolName'] as String? ?? '';
        if (toolName == 'polyglot_delete_session') {
          final isError = deleteSessionStatusCode >= 400;
          sendEnvelope(
            ws,
            HubEnvelope(
              type: HubMessageType.ack,
              nodeId: env.nodeId ?? remoteNodeId,
              correlationId: env.id,
              payload: <String, Object?>{
                'ok': !isError,
                'statusCode': deleteSessionStatusCode,
                'body': isError
                    ? <String, Object?>{'ok': false, 'error': deleteSessionError}
                    : const <String, Object?>{'ok': true},
              },
            ),
          );
        } else {
          sendEnvelope(
            ws,
            HubEnvelope(
              type: HubMessageType.ack,
              nodeId: env.nodeId ?? remoteNodeId,
              correlationId: env.id,
              payload: const <String, Object?>{
                'ok': true,
                'statusCode': 200,
                'body': <String, Object?>{'ok': true},
              },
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
      // Ignore concurrent close races during forced drops or teardown.
    }
  }

  void pushToActiveSocket(HubEnvelope env) {
    final ws = activeSocket;
    if (ws != null) {
      sendEnvelope(ws, env);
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
    await _server.close(force: true);
    receivedSignal.dispose();
  }
}

Future<T> _withLoopbackHttp<T>(Future<T> Function() body) {
  final overrides = _DirectHttpOverrides();
  return HttpOverrides.runZoned(
    body,
    createHttpClient: overrides.createHttpClient,
  );
}

Directory _createTempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pairing, unpair, hub health, local-only mode & relay node toggle', () {
    test(
      'pairAndConnect succeeds: clears localOnlyMode, persists dual token, switches knowledge tenant, and connects',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_pair_ok_');
        final hub = _CharacterizationHubServer()
          ..pairGate = Completer<void>()
          ..issuedDeviceId = 'dev-mobile-42'
          ..issuedDeviceName = 'Field PDA'
          ..issuedToken = 'tok_dual_example0001';
        await hub.start();
        addTearDown(hub.close);

        final settingsStore = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: settingsStore,
          diagnosticsLog: PdaDiagnosticsLog(),
          knowledgeSupportDirProvider: () async => tmpDir,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await controller.init(autoConnect: false);
        controller.enterLocalOnlyMode();
        expect(controller.localOnlyMode, isTrue);

        final pairFuture = controller.pairAndConnect(
          serverUrl: hub.baseUrl,
          pairingCode: '  PAIR-1234  ',
          deviceName: 'Field PDA',
        );
        expect(controller.pairingInFlight, isTrue);

        hub.pairGate!.complete();
        final ok = await pairFuture;

        expect(ok, isTrue);
        expect(controller.pairingInFlight, isFalse);
        expect(controller.actionError, isNull);
        expect(controller.localOnlyMode, isFalse);
        expect(controller.isPaired, isTrue);
        expect(controller.isConnected, isTrue);
        expect(controller.settings.serverUrl, hub.baseUrl);
        expect(controller.settings.token, 'tok_dual_example0001');
        expect(controller.settings.deviceId, 'dev-mobile-42');
        expect(controller.settings.deviceName, 'Field PDA');

        expect(hub.pairRequests, hasLength(1));
        expect(hub.pairRequests.single['role'], 'dual');
        expect(hub.pairRequests.single['pairingCode'], 'PAIR-1234');
        expect(hub.pairRequests.single['deviceName'], 'Field PDA');

        final persisted = await settingsStore.load();
        expect(persisted.token, 'tok_dual_example0001');
        expect(persisted.deviceId, 'dev-mobile-42');
        expect(persisted.serverUrl, hub.baseUrl);

        expect(controller.knowledgeService.tenant.hubServerUrl, hub.baseUrl);
        expect(controller.knowledgeService.tenant.userId, 'dev-mobile-42');
        expect(hub.wsConnectCount, 1);
      }),
    );

    test(
      'pairAndConnect handles HubRelayException: sets actionError, resets pairingInFlight, and remains unpaired',
      () => _withLoopbackHttp(() async {
        final hub = _CharacterizationHubServer()
          ..pairStatusCode = HttpStatus.unauthorized
          ..pairErrorMessage = 'Pairing code expired';
        await hub.start();
        addTearDown(hub.close);

        final settingsStore = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: settingsStore,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);
        final ok = await controller.pairAndConnect(
          serverUrl: hub.baseUrl,
          pairingCode: 'BAD-CODE',
          deviceName: 'Test PDA',
        );

        expect(ok, isFalse);
        expect(controller.pairingInFlight, isFalse);
        expect(controller.isPaired, isFalse);
        expect(controller.isConnected, isFalse);
        expect(controller.actionError, contains('invalid_pairing_code'));

        var settingsNotifies = 0;
        void onSettings() => settingsNotifies++;
        controller.settingsListenable.addListener(onSettings);
        addTearDown(
          () => controller.settingsListenable.removeListener(onSettings),
        );

        controller.clearActionError();
        expect(controller.actionError, isNull);
        expect(settingsNotifies, 1);
      }),
    );

    test(
      'unpair clears remote mirrors, lastHealth, and pairing credentials while preserving local mirrors and resetting knowledge tenant',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_unpair_');
        final hub = _CharacterizationHubServer();
        await hub.start();
        addTearDown(hub.close);

        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final settingsStore = MemoryPdaSettingsStore(
          PdaSettings(
            serverUrl: hub.baseUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
            deviceName: 'Test PDA',
            shareAsRelayNode: false,
          ),
        );
        final controller = PdaController(
          settingsStore: settingsStore,
          localAcpdService: harness.service,
          diagnosticsLog: PdaDiagnosticsLog(),
          knowledgeSupportDirProvider: () async => tmpDir,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);
        await controller.connect();
        await waitForListenable(
          controller,
          () => controller.knowledgeService.tenant.userId == 'dev-mobile-01',
          reason: 'paired knowledge tenant should be configured after init',
        );

        final health = await controller.testHubHealth(hub.baseUrl);
        expect(health?.ok, isTrue);
        expect(controller.lastHealth, isNotNull);

        harness.emitSnapshot(
          sessionId: 'local-keep-1',
          seq: 1,
          title: 'Local Retained',
          entries: <Map<String, Object?>>[
            wireAssistantEntry(id: 'la-keep', text: 'Local message stays'),
          ],
        );
        controller.subscribeSession(
          _CharacterizationHubServer.remoteNodeId,
          _CharacterizationHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await waitForListenable(
          controller,
          () =>
              controller.mirrorFor(kLocalPhoneNodeId, 'local-keep-1') != null &&
              controller.mirrorFor(
                    _CharacterizationHubServer.remoteNodeId,
                    _CharacterizationHubServer.remoteSessionId,
                  ) !=
                  null,
          reason: 'both local and remote mirrors should be populated',
        );

        await controller.unpair();

        expect(controller.isConnected, isFalse);
        expect(controller.isPaired, isFalse);
        expect(controller.localOnlyMode, isFalse);
        expect(controller.lastHealth, isNull);
        expect(controller.actionError, isNull);

        final persisted = await settingsStore.load();
        expect(persisted.isPaired, isFalse);
        expect(persisted.token, isEmpty);
        expect(persisted.deviceId, isEmpty);
        expect(persisted.serverUrl, hub.baseUrl);

        expect(
          controller.mirrorFor(
            _CharacterizationHubServer.remoteNodeId,
            _CharacterizationHubServer.remoteSessionId,
          ),
          isNull,
        );
        final preservedLocal = controller.mirrorFor(
          kLocalPhoneNodeId,
          'local-keep-1',
        );
        expect(preservedLocal, isNotNull);
        expect(preservedLocal!.entries.single.text, 'Local message stays');

        expect(controller.knowledgeService.tenant.hubServerUrl, isEmpty);
        expect(controller.knowledgeService.tenant.userId, isEmpty);
      }),
    );

    test(
      'testHubHealth tracks healthCheckInFlight on success/error and enterLocalOnlyMode toggles idempotently',
      () => _withLoopbackHttp(() async {
        final hub = _CharacterizationHubServer()
          ..healthGate = Completer<void>();
        await hub.start();
        addTearDown(hub.close);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        var nodesNotifies = 0;
        var settingsNotifies = 0;
        void onNodes() => nodesNotifies++;
        void onSettings() => settingsNotifies++;
        controller.nodesListenable.addListener(onNodes);
        controller.settingsListenable.addListener(onSettings);
        addTearDown(() {
          controller.nodesListenable.removeListener(onNodes);
          controller.settingsListenable.removeListener(onSettings);
        });

        // enterLocalOnlyMode / exitLocalOnlyMode toggle and are idempotent.
        expect(controller.localOnlyMode, isFalse);
        controller.enterLocalOnlyMode();
        expect(controller.localOnlyMode, isTrue);
        expect(nodesNotifies, 1);
        expect(settingsNotifies, 1);

        controller.enterLocalOnlyMode();
        expect(nodesNotifies, 1);
        expect(settingsNotifies, 1);

        controller.exitLocalOnlyMode();
        expect(controller.localOnlyMode, isFalse);
        expect(nodesNotifies, 2);
        expect(settingsNotifies, 2);

        controller.exitLocalOnlyMode();
        expect(nodesNotifies, 2);
        expect(settingsNotifies, 2);

        // testHubHealth success path with in-flight observation.
        final okFuture = controller.testHubHealth(hub.baseUrl);
        expect(controller.healthCheckInFlight, isTrue);
        hub.healthGate!.complete();
        final info = await okFuture;

        expect(info, isNotNull);
        expect(info!.ok, isTrue);
        expect(info.version, '1.2.3');
        expect(controller.lastHealth?.version, '1.2.3');
        expect(controller.healthCheckInFlight, isFalse);
        expect(controller.actionError, isNull);

        // testHubHealth failure path populates actionError and resets flag.
        hub
          ..healthGate = null
          ..healthStatusCode = HttpStatus.serviceUnavailable;
        final failed = await controller.testHubHealth(hub.baseUrl);
        expect(failed, isNull);
        expect(controller.healthCheckInFlight, isFalse);
        expect(controller.actionError, contains('service_unavailable'));
      }),
    );

    test(
      'setShareAsRelayNode(false) while registered as relay node triggers disconnect -> reconnect as client-only',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_share_relay_');
        final hub = _CharacterizationHubServer();
        await hub.start();
        addTearDown(hub.close);

        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final settingsStore = MemoryPdaSettingsStore(
          PdaSettings(
            serverUrl: hub.baseUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-host',
            deviceName: 'Relay Phone',
            shareAsRelayNode: true,
          ),
        );
        final controller = PdaController(
          settingsStore: settingsStore,
          localAcpdService: harness.service,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);
        await controller.connect();

        await waitForListenable(
          controller,
          () => controller.isRegisteredAsRelayNode,
          reason: 'controller should register as relay node when enabled',
        );
        expect(hub.wsConnectCount, 1);
        expect(hub.envelopesOfType(HubMessageType.nodeRegister), hasLength(1));

        harness.emitSnapshot(
          sessionId: 'local-host-1',
          seq: 1,
          title: 'Local Host Session',
        );
        await waitForListenable(
          controller,
          () => controller.mirrorFor(kLocalPhoneNodeId, 'local-host-1') != null,
          reason: 'local mirror should exist before toggling relay share',
        );

        await controller.setShareAsRelayNode(false);

        expect(controller.shareAsRelayNode, isFalse);
        expect(controller.isConnected, isTrue);
        expect(controller.isRegisteredAsRelayNode, isFalse);
        expect(hub.wsConnectCount, 2);
        expect(hub.wsDisconnectCount, greaterThanOrEqualTo(1));
        expect(hub.envelopesOfType(HubMessageType.nodeRegister), hasLength(1));

        final persisted = await settingsStore.load();
        expect(persisted.shareAsRelayNode, isFalse);
        expect(
          controller.mirrorFor(kLocalPhoneNodeId, 'local-host-1'),
          isNotNull,
        );
      }),
    );
  });

  group('Dual-track envelope routing & self-echo suppression', () {
    test(
      'separates remote Hub and local engine envelopes, suppresses self-node echoes, and passes through orchestration.child_completed',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_dual_routing_');
        final hub = _CharacterizationHubServer();
        await hub.start();
        addTearDown(hub.close);

        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        const selfDeviceId = 'dev-phone-self';
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok_example0001',
              deviceId: selfDeviceId,
              deviceName: 'Self PDA',
              shareAsRelayNode: false,
            ),
          ),
          localAcpdService: harness.service,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: true,
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);
        await controller.connect();

        // 1. Local engine track updates local mirror exclusively.
        harness.emitSnapshot(
          sessionId: 'local-s1',
          seq: 1,
          title: 'Local Original Title',
          entries: <Map<String, Object?>>[
            wireAssistantEntry(id: 'la-1', text: 'Local engine text'),
          ],
        );
        await waitForListenable(
          controller,
          () => controller.mirrorFor(kLocalPhoneNodeId, 'local-s1') != null,
          reason: 'local engine snapshot should populate local mirror',
        );

        // 2. Remote Hub track updates remote mirror exclusively.
        hub.pushToActiveSocket(
          wireSnapshotEnvelope(
            nodeId: _CharacterizationHubServer.remoteNodeId,
            sessionId: _CharacterizationHubServer.remoteSessionId,
            seq: 1,
            title: 'Remote Peer Title',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'ra-1', text: 'Remote hub text'),
            ],
          ),
        );
        await waitForListenable(
          controller,
          () =>
              controller.mirrorFor(
                _CharacterizationHubServer.remoteNodeId,
                _CharacterizationHubServer.remoteSessionId,
              ) !=
              null,
          reason: 'remote Hub snapshot should populate remote mirror',
        );

        // 3. Self-node echoes from Hub (both paired deviceId & kLocalPhoneNodeId)
        // must be suppressed and never overwrite local mirrors or spawn shadow mirrors.
        hub.pushToActiveSocket(
          wireSnapshotEnvelope(
            nodeId: selfDeviceId,
            sessionId: 'local-s1',
            seq: 99,
            title: 'Poisoned Self Echo',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'echo-1', text: 'Should be ignored'),
            ],
          ),
        );
        hub.pushToActiveSocket(
          wireSnapshotEnvelope(
            nodeId: selfDeviceId,
            sessionId: 'echo-only-sess',
            seq: 1,
            title: 'Shadow Self Session',
          ),
        );
        hub.pushToActiveSocket(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'local-s1',
            seq: 100,
            title: 'Poisoned LocalId Echo',
          ),
        );

        // Send a sentinel remote delta after the echoes so waiting for it proves
        // all preceding self-echo frames were already processed on the WS stream.
        hub.pushToActiveSocket(
          wireDeltaEnvelope(
            nodeId: _CharacterizationHubServer.remoteNodeId,
            sessionId: _CharacterizationHubServer.remoteSessionId,
            seq: 2,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireAssistantEntry(
                  id: 'ra-sentinel',
                  seq: 2,
                  text: 'Sentinel remote delta',
                ),
              },
            ],
          ),
        );
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _CharacterizationHubServer.remoteNodeId,
                    _CharacterizationHubServer.remoteSessionId,
                  )
                  ?.entries
                  .any((e) => e.id == 'ra-sentinel') ??
              false,
          reason: 'sentinel remote delta should arrive after self-echoes',
        );

        final localMirror = controller.mirrorFor(kLocalPhoneNodeId, 'local-s1')!;
        expect(localMirror.header?.title, 'Local Original Title');
        expect(localMirror.entries.single.text, 'Local engine text');
        expect(controller.mirrorFor(selfDeviceId, 'local-s1'), isNull);
        expect(controller.mirrorFor(selfDeviceId, 'echo-only-sess'), isNull);

        // 4. orchestration.child_completed stamped with selfDeviceId must pass
        // through BOTH _relayHostBridge (forwarding to local engine) AND
        // _handleEnvelope (updating the local parent mirror runtime state).
        final forwardedToLocal = Completer<HubEnvelope>();
        harness.customHandler = (env) {
          if (env.type == HubMessageType.orchestrationChildCompleted &&
              !forwardedToLocal.isCompleted) {
            forwardedToLocal.complete(env);
          }
        };

        hub.pushToActiveSocket(
          HubEnvelope(
            type: HubMessageType.orchestrationChildCompleted,
            nodeId: selfDeviceId,
            payload: const <String, Object?>{
              'parentNodeId': selfDeviceId,
              'parentSessionId': 'local-s1',
              'childSessionId': 'child-remote-9',
              'sourceNodeId': _CharacterizationHubServer.remoteNodeId,
              'sourceSessionId': 'child-remote-9',
              'status': 'completed',
              'summary': 'Child task finished cleanly',
              'completedAt': '2026-12-30T10:00:00Z',
              'notifyParentOnComplete': true,
            },
          ),
        );

        final forwarded = await forwardedToLocal.future.timeout(
          const Duration(seconds: 5),
        );
        await waitForListenable(
          controller,
          () => controller
              .runtimeStateFor(kLocalPhoneNodeId, 'local-s1')
              .childCompletions
              .any((c) => c.childSessionId == 'child-remote-9'),
          reason: 'child completion should pass through to local mirror state',
        );

        expect(forwarded.payload['parentNodeId'], kLocalPhoneNodeId);
        expect(forwarded.payload['parentSessionId'], 'local-s1');
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'local-s1')
              .childCompletions
              .single
              .summary,
          'Child task finished cleanly',
        );
      }),
    );
  });

  group('cancelTurn watchdog recovery (FakeAsync & remote disconnect isolation)', () {
    testWidgets(
      'local cancelTurn watchdog fires only after cancelRecoveryTimeout, disconnecting local session and clearing detached tasks',
      (tester) async {
        final tmpDir = _createTempDir('pda_cancel_local_');
        final harness = FakeLocalEngineHarness(
          supportDir: tmpDir,
          // Keep disk persistence inert inside FakeAsync so async file I/O
          // never crosses the FakeAsync/root zone boundary.
          sessionStore: LocalSessionStore()..dispose(),
        );

        final log = PdaDiagnosticsLog();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: harness.service,
          diagnosticsLog: log,
          autoReconnect: false,
          enableLocalAcpd: true,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(seconds: 4),
        );

        try {
          await tester.runAsync(() async {
            await harness.service.init();
            await controller.init(autoConnect: false);
          });

          const sid = 'local-cancel-timeout';
          harness.emitSnapshot(
            sessionId: sid,
            seq: 1,
            status: 'running',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'a-stream',
                text: 'Working...',
                isStreaming: true,
              ),
            ],
            extraPayload: const <String, Object?>{
              'backgroundTasks': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'bg-task-1',
                  'kind': 'subagent',
                  'title': 'Worker 1',
                  'status': 'running',
                },
              ],
            },
          );
          await tester.pump();
          expect(
            controller.resolveRunStatus(kLocalPhoneNodeId, sid).isActive,
            isTrue,
          );
          expect(
            controller.runtimeStateFor(kLocalPhoneNodeId, sid).backgroundTasks,
            hasLength(1),
          );

          harness.sent.clear();
          controller.cancelTurn(kLocalPhoneNodeId, sid);

          expect(
            harness.sent.where((e) => e.type == HubMessageType.promptCancel),
            hasLength(1),
          );

          // One millisecond before deadline: still active, no disconnect sent.
          await tester.pump(const Duration(milliseconds: 3999));
          expect(
            controller.resolveRunStatus(kLocalPhoneNodeId, sid).isActive,
            isTrue,
          );
          expect(
            harness.sent.where(
              (e) => e.type == LocalHubMessageType.sessionDisconnect,
            ),
            isEmpty,
          );

          // Cross the exact 4000ms deadline: watchdog recovers local session.
          await tester.pump(const Duration(milliseconds: 1));

          final disconnects = harness.sent
              .where((e) => e.type == LocalHubMessageType.sessionDisconnect)
              .toList(growable: false);
          expect(disconnects, hasLength(1));
          expect(disconnects.single.payload['sessionId'], sid);
          expect(disconnects.single.payload['evict'], isFalse);

          expect(
            controller.resolveRunStatus(kLocalPhoneNodeId, sid).isActive,
            isFalse,
          );
          expect(
            controller
                .runtimeStateFor(kLocalPhoneNodeId, sid)
                .backgroundTasks
                .where((t) => t.isRunning),
            isEmpty,
          );
          expect(
            log.entries.any(
              (e) => e.message.contains(
                'Cancel recovery watchdog triggered for $kLocalPhoneNodeId/$sid',
              ),
            ),
            isTrue,
          );
        } finally {
          await tester.runAsync(() async {
            controller.dispose();
            harness.dispose();
            await harness.service.flushPersistedSessions();
            await controller.knowledgeService.flush();
          });
        }
      },
    );

    testWidgets(
      'local cancelTurn watchdog is cancelled by early convergence or a subsequent sendMessage',
      (tester) async {
        final tmpDir = _createTempDir('pda_cancel_disarm_');
        final harness = FakeLocalEngineHarness(
          supportDir: tmpDir,
          // Keep disk persistence inert inside FakeAsync so async file I/O
          // never crosses the FakeAsync/root zone boundary.
          sessionStore: LocalSessionStore()..dispose(),
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: harness.service,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: true,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(seconds: 4),
        );

        try {
          await tester.runAsync(() async {
            await harness.service.init();
            await controller.init(autoConnect: false);
          });

          // Case A: Early convergence settles before deadline -> watchdog disarmed.
          const sidConverge = 'local-cancel-converge';
          harness.emitSnapshot(
            sessionId: sidConverge,
            seq: 1,
            status: 'running',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'a-1', text: 'Busy', isStreaming: true),
            ],
          );
          await tester.pump();
          harness.sent.clear();

          controller.cancelTurn(kLocalPhoneNodeId, sidConverge);
          await tester.pump(const Duration(seconds: 1));
          harness.emitDelta(
            sessionId: sidConverge,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{'op': 'entry_finalize', 'entryId': 'a-1'},
              <String, Object?>{'op': 'status_update', 'status': 'idle'},
            ],
          );
          await tester.pump(const Duration(seconds: 10));

          expect(
            harness.sent.where(
              (e) => e.type == LocalHubMessageType.sessionDisconnect,
            ),
            isEmpty,
          );

          // Case B: New sendMessage disarms pending cancel watchdog.
          const sidResend = 'local-cancel-resend';
          harness.emitSnapshot(
            sessionId: sidResend,
            seq: 1,
            status: 'running',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'a-2',
                text: 'Still running',
                isStreaming: true,
              ),
            ],
          );
          await tester.pump();
          harness.sent.clear();

          controller.cancelTurn(kLocalPhoneNodeId, sidResend);
          await tester.pump(const Duration(seconds: 1));

          final sendFuture = controller.sendMessage(
            nodeId: kLocalPhoneNodeId,
            sessionId: sidResend,
            rawInput: 'Continue with new instruction',
          );
          await tester.pump(const Duration(seconds: 10));
          await sendFuture;

          expect(
            harness.sent.where((e) => e.type == HubMessageType.promptSend),
            hasLength(1),
          );
          expect(
            harness.sent.where(
              (e) => e.type == LocalHubMessageType.sessionDisconnect,
            ),
            isEmpty,
          );
          expect(
            controller.resolveRunStatus(kLocalPhoneNodeId, sidResend).isActive,
            isTrue,
          );
        } finally {
          await tester.runAsync(() async {
            controller.dispose();
            harness.dispose();
            await harness.service.flushPersistedSessions();
            await controller.knowledgeService.flush();
          });
        }
      },
    );

    test(
      'remote cancelTurn watchdog fires forceSettleCancelled and forceFullSnapshot resubscribe on timeout',
      () => _withLoopbackHttp(() async {
        final hub = _CharacterizationHubServer()
          ..dropPromptCancel = true
          ..respondToSubscribe = false;
        await hub.start();
        addTearDown(hub.close);

        final log = PdaDiagnosticsLog();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
              deviceName: 'Test PDA',
            ),
          ),
          diagnosticsLog: log,
          autoReconnect: false,
          enableLocalAcpd: false,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(milliseconds: 60),
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);
        await controller.connect();

        hub.pushToActiveSocket(
          wireSnapshotEnvelope(
            nodeId: _CharacterizationHubServer.remoteNodeId,
            sessionId: _CharacterizationHubServer.remoteSessionId,
            seq: 5,
            status: 'running',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'ra-stuck',
                text: 'Hung stream',
                isStreaming: true,
              ),
            ],
          ),
        );
        await waitForListenable(
          controller,
          () => controller
              .resolveRunStatus(
                _CharacterizationHubServer.remoteNodeId,
                _CharacterizationHubServer.remoteSessionId,
              )
              .isActive,
          reason: 'remote session should be active before cancelTurn',
        );

        final beforeSubscribes = hub
            .envelopesOfType(HubMessageType.sessionSubscribe)
            .length;
        controller.cancelTurn(
          _CharacterizationHubServer.remoteNodeId,
          _CharacterizationHubServer.remoteSessionId,
        );

        await hub.waitForEnvelopeCount(
          HubMessageType.sessionSubscribe,
          beforeSubscribes + 1,
        );
        await waitForListenable(
          controller,
          () => !controller
              .resolveRunStatus(
                _CharacterizationHubServer.remoteNodeId,
                _CharacterizationHubServer.remoteSessionId,
              )
              .isActive,
          reason: 'remote cancel watchdog should force-settle active mirror',
        );

        final resyncSub = hub
            .envelopesOfType(HubMessageType.sessionSubscribe)
            .last;
        expect(
          resyncSub.payload['sessionId'],
          _CharacterizationHubServer.remoteSessionId,
        );
        expect(resyncSub.payload['trigger'], HubSubscribeTrigger.auto.wireValue);
        expect(
          resyncSub.payload.containsKey('fromSeq'),
          isFalse,
          reason: 'forceFullSnapshot resubscribe must omit fromSeq',
        );

        final settledMirror = controller.mirrorFor(
          _CharacterizationHubServer.remoteNodeId,
          _CharacterizationHubServer.remoteSessionId,
        )!;
        expect(
          settledMirror.entries.any((e) => e.isStreaming),
          isFalse,
        );
        expect(
          log.entries.any(
            (e) => e.message.contains(
              'Cancel recovery watchdog triggered for '
              '${_CharacterizationHubServer.remoteNodeId}/'
              '${_CharacterizationHubServer.remoteSessionId}',
            ),
          ),
          isTrue,
        );
      }),
    );

    test(
      'unexpected remote disconnect clears only remote cancelTurn watchdog and preserves local watchdog',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_cancel_disconnect_');
        final hub = _CharacterizationHubServer()
          ..dropPromptCancel = true
          ..respondToSubscribe = false;
        await hub.start();
        addTearDown(hub.close);

        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final log = PdaDiagnosticsLog();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
              deviceName: 'Test PDA',
              shareAsRelayNode: false,
            ),
          ),
          localAcpdService: harness.service,
          diagnosticsLog: log,
          autoReconnect: false,
          enableLocalAcpd: true,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(milliseconds: 220),
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);
        await controller.connect();

        const localSid = 'local-running-wd';
        harness.emitSnapshot(
          sessionId: localSid,
          seq: 1,
          status: 'running',
          entries: <Map<String, Object?>>[
            wireAssistantEntry(
              id: 'la-run',
              text: 'Local active',
              isStreaming: true,
            ),
          ],
        );
        hub.pushToActiveSocket(
          wireSnapshotEnvelope(
            nodeId: _CharacterizationHubServer.remoteNodeId,
            sessionId: _CharacterizationHubServer.remoteSessionId,
            seq: 1,
            status: 'running',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'ra-run',
                text: 'Remote active',
                isStreaming: true,
              ),
            ],
          ),
        );
        await waitForListenable(
          controller,
          () =>
              controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive &&
              controller
                  .resolveRunStatus(
                    _CharacterizationHubServer.remoteNodeId,
                    _CharacterizationHubServer.remoteSessionId,
                  )
                  .isActive,
          reason: 'both local and remote sessions should be active',
        );

        harness.sent.clear();
        controller.cancelTurn(
          _CharacterizationHubServer.remoteNodeId,
          _CharacterizationHubServer.remoteSessionId,
        );
        controller.cancelTurn(kLocalPhoneNodeId, localSid);

        // Immediately drop the Hub WS -> clears remote watchdog only.
        await hub.forceDropSocket();
        await waitForListenable(
          controller,
          () => !controller.isConnected,
          reason: 'controller should observe unexpected Hub disconnect',
        );

        // Wait for the preserved local watchdog to fire and settle local session.
        await waitForListenable(
          controller,
          () => !controller.resolveRunStatus(kLocalPhoneNodeId, localSid).isActive,
          reason: 'preserved local cancel watchdog should still fire after WS drop',
        );

        expect(
          harness.sent.where(
            (e) =>
                e.type == LocalHubMessageType.sessionDisconnect &&
                e.payload['sessionId'] == localSid &&
                e.payload['evict'] == false,
          ),
          hasLength(1),
        );
        expect(
          log.entries.any(
            (e) => e.message.contains(
              'Cancel recovery watchdog triggered for $kLocalPhoneNodeId/$localSid',
            ),
          ),
          isTrue,
        );
        expect(
          log.entries.any(
            (e) => e.message.contains(
              'Cancel recovery watchdog triggered for '
              '${_CharacterizationHubServer.remoteNodeId}/'
              '${_CharacterizationHubServer.remoteSessionId}',
            ),
          ),
          isFalse,
        );
        final remoteMirror = controller.mirrorFor(
          _CharacterizationHubServer.remoteNodeId,
          _CharacterizationHubServer.remoteSessionId,
        )!;
        expect(remoteMirror.status, 'running');
        expect(remoteMirror.entries.single.isStreaming, isTrue);
      }),
    );
  });

  group('App background/resume lifecycle & reconnect resubscribe', () {
    test(
      'handleAppBackgrounded increments voiceCancelEpoch, stops playback/recording, and flushes local sessions',
      () async {
        final tmpDir = _createTempDir('pda_bg_lifecycle_');
        final sessionsDir = p.join(tmpDir.path, 'local_sessions');
        final sessionStore = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: const Duration(hours: 1),
        );
        final harness = FakeLocalEngineHarness(
          supportDir: tmpDir,
          sessionStore: sessionStore,
        );
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final audioBridge = FakeVoiceAudioBridge();
        addTearDown(audioBridge.dispose);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: harness.service,
          voiceAudioBridge: audioBridge,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);

        audioBridge.emitPlayback(
          const PdaVoicePlaybackState(
            voiceId: 'voice-1',
            status: 'playing',
            positionMs: 1200,
            durationMs: 5000,
          ),
        );
        await waitForListenable(
          controller.voicePlaybackListenable,
          () => controller.voicePlaybackState.isPlayingVoice('voice-1'),
          reason: 'playback state should become playing before backgrounding',
        );

        const sid = 'local-flush-1';
        harness.emitSnapshot(
          sessionId: sid,
          seq: 1,
          status: 'running',
          title: 'Dirty Local Session',
          entries: <Map<String, Object?>>[
            wireAssistantEntry(
              id: 'a-flush',
              seq: 1,
              text: 'Baseline text',
              isStreaming: true,
            ),
          ],
        );
        await waitForListenable(
          controller,
          () => controller.mirrorFor(kLocalPhoneNodeId, sid) != null,
          reason: 'local snapshot should populate store and mirror',
        );
        // Snapshot flushes immediately; drain initial baseline write first.
        await harness.service.flushPersistedSessions();

        final sessionFile = File(
          p.join(sessionStore.sessionsDir, '$sid.json'),
        );
        expect(sessionFile.existsSync(), isTrue);
        expect(
          sessionFile.readAsStringSync(),
          isNot(contains(' [flushed on background]')),
        );

        // Streaming text_append coalesces behind the 1-hour debounce timer.
        harness.emitDelta(
          sessionId: sid,
          seq: 2,
          ops: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'text_append',
              'entryId': 'a-flush',
              'delta': ' [flushed on background]',
            },
          ],
        );
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(kLocalPhoneNodeId, sid)
                  ?.entries
                  .single
                  .text
                  .contains(' [flushed on background]') ??
              false,
          reason: 'local mirror should apply streaming text_append',
        );
        expect(
          sessionStore.hasPendingDebouncedFlush(sid),
          isTrue,
          reason: '1-hour debounce must defer text_append write until background flush',
        );
        expect(
          sessionFile.readAsStringSync(),
          isNot(contains(' [flushed on background]')),
        );
        expect(controller.voiceCancelEpoch.value, 0);

        expect(
          sessionStore.records[sid]?.seq,
          2,
          reason: 'store record seq should advance to 2 on text_append',
        );
        expect(
          sessionStore.records[sid]?.entries.single['text'],
          'Baseline text [flushed on background]',
          reason: 'store record text should include appended delta before flush',
        );
        controller.handleAppBackgrounded();
        expect(
          sessionStore.hasPendingDebouncedFlush(sid),
          isFalse,
          reason: 'handleAppBackgrounded must immediately drain debounced local writes',
        );
        await waitForListenable(
          controller.voicePlaybackListenable,
          () => controller.voicePlaybackState == PdaVoicePlaybackState.idle,
          reason: 'handleAppBackgrounded should stop active voice playback',
        );
        // Await completion of the async file write already enqueued by handleAppBackgrounded.
        await harness.service.flushPersistedSessions();

        expect(
          PdaDiagnosticsLog.instance.entries
              .where((e) => e.message.contains('Failed persisting'))
              .map((e) => e.message)
              .toList(),
          isEmpty,
        );

        expect(controller.voiceCancelEpoch.value, 1);
        expect(controller.voicePlaybackState, PdaVoicePlaybackState.idle);
        expect(audioBridge.stopAudioCalls, 1);
        expect(audioBridge.cancelRecordingCalls, 1);
        expect(sessionFile.existsSync(), isTrue);
        expect(
          sessionFile.readAsStringSync(),
          contains(' [flushed on background]'),
        );
      },
    );

    test(
      'handleAppResumed refreshes services, re-subscribes active remote sessions with app_resumed when online, and reconnects when offline',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_resume_lifecycle_');
        final hub = _CharacterizationHubServer()..subscribeSnapshotSeq = 4;
        await hub.start();
        addTearDown(hub.close);

        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final keepAliveBridge = FakeKeepAliveBridge();
        final keepAlive = PdaKeepAliveCoordinator(
          bridge: keepAliveBridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(keepAlive.dispose);

        final phoneUseBackend = FakePhoneUseBackend();
        final phoneUse = PhoneUseService(backend: phoneUseBackend);
        addTearDown(phoneUse.dispose);

        var versionLoads = 0;
        final versionLoadSignal = TestSignal();
        addTearDown(versionLoadSignal.dispose);
        final selfUpdater = PdaSelfUpdater(
          versionLoader: () async {
            versionLoads++;
            versionLoadSignal.emit();
            return const PdaAppVersionInfo(
              versionName: '1.0.0',
              versionCode: 10,
            );
          },
        );
        addTearDown(selfUpdater.dispose);

        final log = PdaDiagnosticsLog();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
              deviceName: 'Test PDA',
              shareAsRelayNode: false,
            ),
          ),
          localAcpdService: harness.service,
          keepAliveCoordinator: keepAlive,
          phoneUseService: phoneUse,
          selfUpdater: selfUpdater,
          diagnosticsLog: log,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);
        await controller.connect();

        // Populate BOTH a local mirror and an active remote mirror (seq = 4).
        harness.emitSnapshot(sessionId: 'local-resume-1', seq: 2);
        controller.subscribeSession(
          _CharacterizationHubServer.remoteNodeId,
          _CharacterizationHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await waitForListenable(
          controller,
          () =>
              controller.mirrorFor(kLocalPhoneNodeId, 'local-resume-1') !=
                  null &&
              controller
                      .mirrorFor(
                        _CharacterizationHubServer.remoteNodeId,
                        _CharacterizationHubServer.remoteSessionId,
                      )
                      ?.lastSeq ==
                  4,
          reason: 'both local and remote mirrors should be synced',
        );

        // Case 1: Online resume refreshes platform status, nodes, and re-subscribes
        // active remote sessions only (never sending local node to Hub).
        final beforeGetStatus = keepAliveBridge.getStatusCount;
        final beforeKeepAliveSync = controller.keepAliveSyncCountForTesting;
        final beforeVersionLoads = versionLoads;
        final beforeNodesRequests = hub.nodesRequestCount;
        final beforeSubscribes = hub
            .envelopesOfType(HubMessageType.sessionSubscribe)
            .length;

        controller.handleAppResumed();

        await hub.waitForEnvelopeCount(
          HubMessageType.sessionSubscribe,
          beforeSubscribes + 1,
        );
        await hub.waitForNodesRequestCount(beforeNodesRequests + 1);
        await waitForListenable(
          versionLoadSignal,
          () => versionLoads > beforeVersionLoads,
          reason: 'handleAppResumed should reload local app version',
        );
        await waitForListenable(
          keepAlive,
          () => keepAliveBridge.getStatusCount > beforeGetStatus,
          reason: 'handleAppResumed should refresh keep-alive platform status',
        );

        expect(keepAliveBridge.getStatusCount, greaterThan(beforeGetStatus));
        expect(
          controller.keepAliveSyncCountForTesting,
          greaterThan(beforeKeepAliveSync),
        );
        expect(versionLoads, greaterThan(beforeVersionLoads));
        expect(hub.nodesRequestCount, greaterThan(beforeNodesRequests));

        final resumeSubscribes = hub
            .envelopesOfType(HubMessageType.sessionSubscribe)
            .sublist(beforeSubscribes);
        expect(resumeSubscribes, hasLength(1));
        expect(
          resumeSubscribes.single.nodeId,
          _CharacterizationHubServer.remoteNodeId,
        );
        expect(
          resumeSubscribes.single.payload['sessionId'],
          _CharacterizationHubServer.remoteSessionId,
        );
        expect(
          resumeSubscribes.single.payload['trigger'],
          HubSubscribeTrigger.auto.wireValue,
        );
        expect(resumeSubscribes.single.payload['fromSeq'], 4);
        expect(
          log.entries.any(
            (e) => e.message.contains('App resumed; re-subscribing'),
          ),
          isTrue,
        );

        // Case 2: Disconnected resume reconnects while preserving mirrors and
        // automatically re-subscribes the preserved remote mirror.
        await hub.forceDropSocket();
        await waitForListenable(
          controller,
          () => !controller.isConnected,
          reason: 'controller should observe forced WS disconnect',
        );
        final beforeReconnectSubscribes = hub
            .envelopesOfType(HubMessageType.sessionSubscribe)
            .length;

        controller.handleAppResumed();

        await waitForListenable(
          controller,
          () => controller.isConnected,
          reason: 'handleAppResumed while disconnected should reconnect',
        );
        await hub.waitForEnvelopeCount(
          HubMessageType.sessionSubscribe,
          beforeReconnectSubscribes + 1,
        );

        expect(hub.wsConnectCount, 2);
        expect(
          controller.mirrorFor(
            _CharacterizationHubServer.remoteNodeId,
            _CharacterizationHubServer.remoteSessionId,
          ),
          isNotNull,
        );
      }),
    );
  });

  group('Non-structural streaming delta slice isolation & deleteSession cleanup', () {
    testWidgets(
      'non-structural text_append isolates nodes, settings, and sibling session slices in FakeAsync and prunes detached slices',
      (tester) async {
        const nodeId = 'node-slice-1';
        const targetSid = 'sess-target';
        const siblingSid = 'sess-sibling';

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: false,
          streamingCoalesceWindow: const Duration(milliseconds: 24),
        );
        addTearDown(controller.dispose);

        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
        });

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: targetSid,
            seq: 1,
            status: 'running',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'a-1',
                seq: 1,
                text: '',
                isStreaming: true,
              ),
            ],
          ),
        );

        var nodesNotifies = 0;
        var settingsNotifies = 0;
        var targetNotifies = 0;
        var siblingNotifies = 0;
        var rootNotifies = 0;

        void onNodes() => nodesNotifies++;
        void onSettings() => settingsNotifies++;
        void onTarget() => targetNotifies++;
        void onSibling() => siblingNotifies++;
        void onRoot() => rootNotifies++;

        final targetSlice = controller.sessionListenableFor(nodeId, targetSid);
        final siblingSlice = controller.sessionListenableFor(nodeId, siblingSid);
        controller.nodesListenable.addListener(onNodes);
        controller.settingsListenable.addListener(onSettings);
        targetSlice.addListener(onTarget);
        siblingSlice.addListener(onSibling);
        controller.addListener(onRoot);
        addTearDown(() {
          controller.nodesListenable.removeListener(onNodes);
          controller.settingsListenable.removeListener(onSettings);
          targetSlice.removeListener(onTarget);
          siblingSlice.removeListener(onSibling);
          controller.removeListener(onRoot);
        });

        expect(controller.activeSessionSliceCount, 2);

        for (var i = 0; i < 8; i++) {
          controller.mirrorStore.handleSessionDelta(
            _textAppendDelta(
              nodeId: nodeId,
              sessionId: targetSid,
              seq: 2 + i,
              entryId: 'a-1',
              delta: 'c$i ',
            ),
          );
        }

        // Before the coalesce window expires: zero slice notifications.
        await tester.pump(const Duration(milliseconds: 23));
        expect(targetNotifies, 0);
        expect(nodesNotifies, 0);
        expect(settingsNotifies, 0);
        expect(siblingNotifies, 0);
        expect(rootNotifies, 0);

        // At 24ms: only target session slice and root notify; nodes/settings/sibling stay quiet.
        await tester.pump(const Duration(milliseconds: 1));
        expect(targetNotifies, 1);
        expect(rootNotifies, 1);
        expect(nodesNotifies, 0);
        expect(settingsNotifies, 0);
        expect(siblingNotifies, 0);

        // Structural status_update flushes immediately at 0ms to nodes + target + root only.
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: targetSid,
            seq: 10,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          ),
        );
        expect(nodesNotifies, 1);
        expect(targetNotifies, 2);
        expect(rootNotifies, 2);
        expect(settingsNotifies, 0);
        expect(siblingNotifies, 0);

        // Removing all listeners prunes per-session slices cleanly.
        targetSlice.removeListener(onTarget);
        siblingSlice.removeListener(onSibling);
        expect(controller.activeSessionSliceCount, 0);
      },
    );

    test(
      'remote deleteSession clears detailManager cache, mirror, ackedConfigOverrides, and voiceStore (and aborts cleanup on remote error)',
      () => _withLoopbackHttp(() async {
        final tmpDir = _createTempDir('pda_delete_remote_');
        final hub = _CharacterizationHubServer();
        await hub.start();
        addTearDown(hub.close);

        final voiceStore = PdaVoiceStore(directoryProvider: () async => tmpDir);
        addTearDown(voiceStore.dispose);

        var detailFetchCount = 0;
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
              deviceName: 'Test PDA',
            ),
          ),
          voiceStore: voiceStore,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: false,
          streamingCoalesceWindow: Duration.zero,
          remoteEntryDetailFetcherOverride: ({
            required String nodeId,
            required String sessionId,
            required DetailTarget target,
            List<DetailKind>? kinds,
            DetailPageCursor? cursor,
            String? ifNoneMatchTag,
            HubRelayCancellationToken? cancelToken,
          }) async {
            detailFetchCount++;
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'thought-th-1',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ThoughtDetailItem(
                  partIndex: 0,
                  partGeneration: 'g1',
                  replaced: false,
                  text: 'Expanded thought detail',
                  slice: _fullTextSlice('Expanded thought detail'),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);
        await controller.connect();

        const nodeId = _CharacterizationHubServer.remoteNodeId;
        const targetSid = _CharacterizationHubServer.remoteSessionId;
        const siblingSid = 'sess-keep-voice';

        HubEnvelope buildCatalogSnapshot() => wireSnapshotEnvelope(
          nodeId: nodeId,
          sessionId: targetSid,
          seq: 1,
          status: 'idle',
          entries: <Map<String, Object?>>[
            wireCatalogThoughtEntry(
              id: 'th-1',
              seq: 1,
              detailTag: 'thought-th-1',
            ),
          ],
          extraPayload: const <String, Object?>{
            'configOptions': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'model',
                'name': 'Model',
                'category': 'model',
                'currentValue': 'model-a',
                'options': <Map<String, Object?>>[
                  <String, Object?>{'value': 'model-a', 'name': 'Model A'},
                  <String, Object?>{'value': 'model-b', 'name': 'Model B'},
                ],
              },
            ],
          },
        );

        // Seed mirror, detailManager cache, ackedConfigOverride, and voiceStore.
        hub.pushToActiveSocket(buildCatalogSnapshot());
        await waitForListenable(
          controller,
          () => controller.mirrorFor(nodeId, targetSid) != null,
          reason: 'remote catalog snapshot should populate mirror',
        );

        await controller.requestEntryDetail(
          nodeId: nodeId,
          sessionId: targetSid,
          entryId: 'th-1',
        );
        expect(detailFetchCount, 1);
        // Second call serves from detailManager cache (0 extra fetches).
        await controller.requestEntryDetail(
          nodeId: nodeId,
          sessionId: targetSid,
          entryId: 'th-1',
        );
        expect(detailFetchCount, 1);

        await controller.setSessionConfig(
          nodeId: nodeId,
          sessionId: targetSid,
          configId: 'model',
          value: 'model-b',
        );
        expect(
          controller.sessionConfigOptionsFor(nodeId, targetSid).single.currentValue,
          'model-b',
        );

        final targetAudio = File(p.join(tmpDir.path, 'target.m4a'))
          ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
        final siblingAudio = File(p.join(tmpDir.path, 'sibling.m4a'))
          ..writeAsBytesSync(const <int>[5, 6, 7, 8]);
        final now = DateTime.utc(2026, 12, 30, 12, 0, 0);
        await voiceStore.upsert(
          PdaVoiceRecord(
            voiceId: 'voice-target',
            sessionId: targetSid,
            nodeId: nodeId,
            localPath: targetAudio.path,
            storageState: VoiceStorageState.hot,
            codec: 'aac',
            mimeType: 'audio/mp4',
            durationMs: 1000,
            byteSize: 4,
            waveformPeaks: const <int>[50],
            transcript: 'Target voice',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: now,
            lastPlayedAt: now,
          ),
        );
        await voiceStore.upsert(
          PdaVoiceRecord(
            voiceId: 'voice-sibling',
            sessionId: siblingSid,
            nodeId: nodeId,
            localPath: siblingAudio.path,
            storageState: VoiceStorageState.hot,
            codec: 'aac',
            mimeType: 'audio/mp4',
            durationMs: 1000,
            byteSize: 4,
            waveformPeaks: const <int>[50],
            transcript: 'Sibling voice',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: now,
            lastPlayedAt: now,
          ),
        );

        // Sub-case A: Remote delete failure throws and preserves all local caches.
        hub.deleteSessionStatusCode = HttpStatus.internalServerError;
        await expectLater(
          controller.deleteSession(nodeId: nodeId, sessionId: targetSid),
          throwsA(isA<StateError>()),
        );
        expect(controller.mirrorFor(nodeId, targetSid), isNotNull);
        expect(
          controller.sessionConfigOptionsFor(nodeId, targetSid).single.currentValue,
          'model-b',
        );
        expect(voiceStore.recordsForSession(targetSid), hasLength(1));

        // Sub-case B: Remote delete success cleans all 4 subsystems together.
        hub.deleteSessionStatusCode = HttpStatus.ok;
        await controller.deleteSession(nodeId: nodeId, sessionId: targetSid);

        expect(controller.mirrorFor(nodeId, targetSid), isNull);
        await waitForListenable(
          voiceStore,
          () => voiceStore.recordsForSession(targetSid).isEmpty,
          reason: 'deleteSession should remove voice records for deleted session',
        );
        expect(targetAudio.existsSync(), isFalse);
        expect(voiceStore.recordsForSession(siblingSid), hasLength(1));
        expect(siblingAudio.existsSync(), isTrue);

        // Re-seed identical snapshot -> ackedConfigOverrides and detailManager
        // must have been cleared (no stale 'model-b' overlay, detail fetches again).
        hub.pushToActiveSocket(buildCatalogSnapshot());
        await waitForListenable(
          controller,
          () => controller.mirrorFor(nodeId, targetSid) != null,
          reason: 're-seeded snapshot should populate fresh mirror',
        );
        expect(
          controller.sessionConfigOptionsFor(nodeId, targetSid).single.currentValue,
          'model-a',
        );
        await controller.requestEntryDetail(
          nodeId: nodeId,
          sessionId: targetSid,
          entryId: 'th-1',
        );
        expect(detailFetchCount, 2);
      }),
    );

    test(
      'local deleteSession delegates to LocalAcpdService, removes mirror, clears voiceStore, and updates keep-alive workload',
      () async {
        final tmpDir = _createTempDir('pda_delete_local_');
        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final keepAliveBridge = FakeKeepAliveBridge();
        final keepAlive = PdaKeepAliveCoordinator(
          bridge: keepAliveBridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(keepAlive.dispose);

        final voiceStore = PdaVoiceStore(directoryProvider: () async => tmpDir);
        addTearDown(voiceStore.dispose);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: harness.service,
          keepAliveCoordinator: keepAlive,
          voiceStore: voiceStore,
          diagnosticsLog: PdaDiagnosticsLog(),
          autoReconnect: false,
          enableLocalAcpd: true,
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await harness.service.init();
        await controller.init(autoConnect: false);

        const localSid = 'local-del-1';
        harness.emitSnapshot(
          sessionId: localSid,
          seq: 1,
          status: 'running',
          entries: <Map<String, Object?>>[
            wireAssistantEntry(
              id: 'la-del',
              text: 'Active local turn',
              isStreaming: true,
            ),
          ],
        );
        await waitForListenable(
          controller,
          () => keepAlive.hasActiveWork,
          reason: 'running local session should activate keep-alive workload',
        );

        final clipFile = File(p.join(tmpDir.path, 'local_clip.m4a'))
          ..writeAsBytesSync(const <int>[9, 8, 7]);
        final now = DateTime.utc(2026, 12, 30, 12, 0, 0);
        await voiceStore.upsert(
          PdaVoiceRecord(
            voiceId: 'voice-local-del',
            sessionId: localSid,
            nodeId: kLocalPhoneNodeId,
            localPath: clipFile.path,
            storageState: VoiceStorageState.hot,
            codec: 'aac',
            mimeType: 'audio/mp4',
            durationMs: 800,
            byteSize: 3,
            waveformPeaks: const <int>[40],
            transcript: 'Local clip',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: now,
            lastPlayedAt: now,
          ),
        );

        harness.sent.clear();
        await controller.deleteSession(
          nodeId: kLocalPhoneNodeId,
          sessionId: localSid,
        );

        expect(
          harness.sent.where(
            (e) =>
                e.type == LocalHubMessageType.sessionDelete &&
                e.payload['sessionId'] == localSid,
          ),
          hasLength(1),
        );
        expect(controller.mirrorFor(kLocalPhoneNodeId, localSid), isNull);
        expect(keepAlive.hasActiveWork, isFalse);

        await waitForListenable(
          voiceStore,
          () => voiceStore.recordsForSession(localSid).isEmpty,
          reason: 'local deleteSession should purge session voice clips',
        );
        expect(clipFile.existsSync(), isFalse);
      },
    );
  });
}
