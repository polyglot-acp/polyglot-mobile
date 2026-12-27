import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_definitions.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';

import '../support/fake_local_engine.dart';
import '../support/fake_mcp_delegate.dart';
import 'domain_test_helpers.dart';

/// Minimal in-process Hub WebSocket server for bidirectional Mobile callback tests.
final class _MiniHubServer {
  _MiniHubServer._(this._server);

  final HttpServer _server;
  WebSocket? clientSocket;
  final Completer<void> clientConnected = Completer<void>();
  final List<Map<String, Object?>> receivedEnvelopes = <Map<String, Object?>>[];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_MiniHubServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _MiniHubServer._(server);
    unawaited(hub._serve());
    return hub;
  }

  Future<void> _serve() async {
    await for (final req in _server) {
      if (req.uri.path == '/v1/nodes') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': 'desktop-hub-001',
                'name': 'Desktop Host',
                'kind': 'desktop',
                'platform': 'windows',
                'online': true,
                'sessions': const <Object?>[],
              },
            ],
          }),
        );
        await req.response.close();
        continue;
      }
      if (req.uri.path == '/v1/ws') {
        final ws = await WebSocketTransformer.upgrade(req);
        clientSocket = ws;
        if (!clientConnected.isCompleted) {
          clientConnected.complete();
        }
        ws.listen((raw) {
          final env = (jsonDecode(raw as String) as Map<Object?, Object?>)
              .cast<String, Object?>();
          receivedEnvelopes.add(env);
          final type = env['type'] as String? ?? '';
          final id = env['id'] as String?;
          if (type == HubMessageType.nodeMcpCall) {
            clientSocket?.add(
              jsonEncode(<String, Object?>{
                'version': kHubProtocolVersion,
                'id': 'ack_$id',
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{
                  'ok': true,
                  'statusCode': 200,
                  'body': <String, Object?>{
                    'ok': true,
                    'sessionId': 'sess-desktop-child-1',
                    'dispatched': true,
                  },
                },
              }),
            );
          } else if (type == HubMessageType.nodeRegister) {
            clientSocket?.add(
              jsonEncode(<String, Object?>{
                'version': kHubProtocolVersion,
                'id': 'ack_$id',
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'ok': true},
              }),
            );
          }
        }, onDone: () => unawaited(ws.close()));
        continue;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    }
  }

  void pushToClient(Map<String, Object?> envelope) {
    clientSocket?.add(jsonEncode(envelope));
  }

  Future<void> close() async {
    await clientSocket?.close();
    await _server.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Symmetric Cross-Device orchestration.child_completed (Mobile)', () {
    test(
      'outbound remote MCP calls stamp paired Hub deviceId as callerNodeId and preserve callerSessionId',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final hub = await _MiniHubServer.start();
        final tmp = Directory.systemTemp.createTempSync('mobile_cb_out_');
        final harness = FakeLocalEngineHarness(supportDir: tmp);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok-phone-1',
              deviceId: 'phone-hub-001',
              deviceName: 'Pixel Phone',
              shareAsRelayNode: false,
            ),
          ),
          localAcpdService: harness.service,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() async {
          controller.dispose();
          harness.dispose();
          await hub.close();
          await pumpEventQueue();
          if (tmp.existsSync()) {
            try {
              tmp.deleteSync(recursive: true);
            } catch (_) {}
          }
          HttpOverrides.global = prevOverrides;
        });

        await controller.init(autoConnect: true);
        await hub.clientConnected.future.timeout(const Duration(seconds: 5));
        await pumpEventQueue();

        final mcpServer = controller.mcpServer;
        await mcpServer.ensureStarted();
        final token = mcpServer.authTokenForTesting!;
        final port = mcpServer.port!;

        // 1. polyglot_create_session(initialPrompt) -> remote Desktop node
        await postMcpRpc(
          port: port,
          token: token,
          path: '/mcp/sess-phone-parent-1',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'nodeId': 'desktop-hub-001',
                'workspacePath': r'C:\repo',
                'initialPrompt': 'Run checks on desktop',
              },
            },
          },
        );

        // 2. polyglot_send_to_session -> remote Desktop node
        await postMcpRpc(
          port: port,
          token: token,
          path: '/mcp/sess-phone-parent-1',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_send_to_session',
              'arguments': <String, Object?>{
                'nodeId': 'desktop-hub-001',
                'sessionId': 'sess-desktop-child-1',
                'prompt': 'Follow up on desktop',
              },
            },
          },
        );

        final mcpCalls = hub.receivedEnvelopes
            .where((e) => e['type'] == HubMessageType.nodeMcpCall)
            .toList(growable: false);
        expect(mcpCalls, hasLength(2));
        for (final call in mcpCalls) {
          final payload = (call['payload']! as Map).cast<String, Object?>();
          expect(payload['callerNodeId'], 'phone-hub-001');
          expect(payload['callerSessionId'], 'sess-phone-parent-1');
          expect(payload['delegationChain'], contains('phone-hub-001'));
        }

        // 3. Inbound orchestration.child_completed arrives while Phone is
        // client-only (`shareAsRelayNode: false`): MUST wake local acpd-ffi
        // with `parentNodeId == kLocalPhoneNodeId` AND update UI mirror!
        harness.emitSnapshot(
          sessionId: 'sess-phone-parent-1',
          seq: 1,
          status: 'idle',
        );
        await pumpEventQueue();
        harness.sent.clear();

        final forwardedToEngine = Completer<HubEnvelope>();
        harness.customHandler = (env) {
          if (env.type == HubMessageType.orchestrationChildCompleted &&
              !forwardedToEngine.isCompleted) {
            forwardedToEngine.complete(env);
          }
        };

        hub.pushToClient(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': 'cb-1',
          'type': HubMessageType.orchestrationChildCompleted,
          'nodeId': 'desktop-hub-001',
          'payload': const <String, Object?>{
            'parentNodeId': 'phone-hub-001',
            'parentSessionId': 'sess-phone-parent-1',
            'childSessionId': 'sess-desktop-child-1',
            'sourceNodeId': 'desktop-hub-001',
            'sourceSessionId': 'sess-desktop-child-1',
            'status': 'completed',
            'summary': 'Desktop task completed!',
            'completedAt': '2026-12-27T17:15:00Z',
            'notifyParentOnComplete': true,
          },
        });

        final forwarded = await forwardedToEngine.future.timeout(
          const Duration(seconds: 5),
        );
        await pumpEventQueue();
        expect(forwarded.payload['parentNodeId'], kLocalPhoneNodeId);
        expect(forwarded.payload['parentSessionId'], 'sess-phone-parent-1');
        expect(forwarded.payload['sourceNodeId'], 'desktop-hub-001');
        expect(forwarded.payload['notifyParentOnComplete'], isTrue);

        // UI mirror store also received the completion notice without echo loops.
        final notices = controller
            .runtimeStateFor(kLocalPhoneNodeId, 'sess-phone-parent-1')
            .childCompletions;
        expect(notices, hasLength(1));
        expect(notices.single.childSessionId, 'sess-desktop-child-1');
      },
    );

    test(
      'inbound Desktop -> Phone node.mcp.call and session.create preserve parentNodeId, parentSessionId, and notifyParentOnComplete into local acpd-ffi',
      () async {
        final tmp = Directory.systemTemp.createTempSync('mobile_cb_in_');
        final harness = FakeLocalEngineHarness(
          supportDir: tmp,
          defaultSessionId: 'sess-phone-child-1',
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              deviceId: 'phone-hub-001',
              deviceName: 'Pixel Phone',
              shareAsRelayNode: true,
            ),
          ),
          localAcpdService: harness.service,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() async {
          controller.dispose();
          harness.dispose();
          await pumpEventQueue();
          if (tmp.existsSync()) {
            try {
              tmp.deleteSync(recursive: true);
            } catch (_) {}
          }
        });
        await controller.init(autoConnect: false);

        final outbound = <HubEnvelope>[];
        final bridge = createTestRelayBridge(
          localAcpd: harness.service,
          mcpServer: controller.mcpServer,
          isConnected: true,
          isRegisteredAsNode: true,
          isShareEnabled: true,
          localNodeId: 'phone-hub-001',
          localDeviceName: 'Pixel Phone',
          sendEnvelope: outbound.add,
        );
        addTearDown(bridge.dispose);

        // 1. Remote Desktop invokes polyglot_create_session(initialPrompt) on Phone.
        harness.sent.clear();
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            type: HubMessageType.nodeMcpCall,
            id: 'rpc-mcp-create',
            nodeId: 'phone-hub-001',
            payload: const <String, Object?>{
              'nodeId': 'phone-hub-001',
              'toolName': 'polyglot_create_session',
              'callerNodeId': 'desktop-hub-001',
              'callerSessionId': 'sess-desktop-parent-1',
              'args': <String, Object?>{
                'title': 'Phone Worker',
                'initialPrompt': 'Run phone check',
              },
            },
          ),
        );
        await pumpEventQueue(times: 30);
        final mcpCreate = harness.sent.lastWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(mcpCreate.payload['parentNodeId'], 'desktop-hub-001');
        expect(mcpCreate.payload['parentSessionId'], 'sess-desktop-parent-1');
        expect(mcpCreate.payload['notifyParentOnComplete'], isTrue);

        final mcpPrompt = harness.sent.lastWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(mcpPrompt.payload['sourceNodeId'], 'desktop-hub-001');
        expect(mcpPrompt.payload['sourceSessionId'], 'sess-desktop-parent-1');
        expect(mcpPrompt.payload['notifyParentOnComplete'], isTrue);

        // 2. Remote Desktop invokes polyglot_send_to_session(waitForTurn: false) on Phone.
        harness.sent.clear();
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            type: HubMessageType.nodeMcpCall,
            id: 'rpc-mcp-send',
            nodeId: 'phone-hub-001',
            payload: const <String, Object?>{
              'nodeId': 'phone-hub-001',
              'toolName': 'polyglot_send_to_session',
              'callerNodeId': 'desktop-hub-001',
              'callerSessionId': 'sess-desktop-parent-2',
              'args': <String, Object?>{
                'sessionId': 'sess-phone-child-1',
                'prompt': 'Follow up on phone',
                'waitForTurn': false,
              },
            },
          ),
        );
        await pumpEventQueue(times: 30);
        final sendPrompt = harness.sent.lastWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(sendPrompt.payload['sourceNodeId'], 'desktop-hub-001');
        expect(sendPrompt.payload['sourceSessionId'], 'sess-desktop-parent-2');
        expect(sendPrompt.payload['notifyParentOnComplete'], isTrue);

        // 3. Remote Desktop invokes session.create(initialPrompt) directly on Phone.
        harness.sent.clear();
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionCreate,
            id: 'rpc-create',
            nodeId: 'phone-hub-001',
            payload: const <String, Object?>{
              'nodeId': 'phone-hub-001',
              'title': 'Direct RPC Phone Child',
              'initialPrompt': 'Start directly',
              'parentNodeId': 'desktop-hub-001',
              'parentSessionId': 'sess-desktop-parent-3',
              'notifyParentOnComplete': true,
            },
          ),
        );
        await pumpEventQueue(times: 30);
        final rpcCreate = harness.sent.lastWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(rpcCreate.payload['parentNodeId'], 'desktop-hub-001');
        expect(rpcCreate.payload['parentSessionId'], 'sess-desktop-parent-3');
        expect(rpcCreate.payload['notifyParentOnComplete'], isTrue);

        final rpcPrompt = harness.sent.lastWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(rpcPrompt.payload['sourceNodeId'], 'desktop-hub-001');
        expect(rpcPrompt.payload['sourceSessionId'], 'sess-desktop-parent-3');
        expect(rpcPrompt.payload['notifyParentOnComplete'], isTrue);
      },
    );

    test(
      'Mobile MCP tool definitions advertise automatic orchestration.child_completed wakeup',
      () {
        for (final toolName in const <String>[
          'polyglot_create_session',
          'polyglot_send_to_session',
        ]) {
          final tool = pdaAppMcpToolDefinitions.singleWhere(
            (t) => t['name'] == toolName,
          );
          final description = (tool['description'] as String?) ?? '';
          expect(description, contains('orchestration.child_completed'));
          expect(description.toLowerCase(), contains('do not poll'));
          final props = ((tool['inputSchema']! as Map)['properties']! as Map);
          expect(props.containsKey('notifyParentOnComplete'), isTrue);
        }
      },
    );
  });
}
