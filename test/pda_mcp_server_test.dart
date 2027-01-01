import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_result.dart';
import 'support/fake_mcp_delegate.dart';

Future<({int statusCode, String body})> _postJson(
  Uri uri, {
  String? authHeader,
  Object? payload,
  String method = 'POST',
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, uri);
    if (authHeader != null) {
      req.headers.set(HttpHeaders.authorizationHeader, authHeader);
    }
    if (payload != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(payload));
    }
    final resp = await req.close();
    final body = await utf8.decoder.bind(resp).join();
    return (statusCode: resp.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

Map<String, Object?> _decodeToolResultJson(String rawBody) {
  final outer = (jsonDecode(rawBody) as Map<Object?, Object?>)
      .cast<String, Object?>();
  final result = (outer['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = result['content']! as List<Object?>;
  final text = ((content.first! as Map<Object?, Object?>)['text']! as String);
  return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
}

void main() {
  group('PdaMcpServer', () {
    late FakeMcpDelegate delegate;
    late PdaMcpServer server;

    setUp(() async {
      final localSession = HubRemoteSession(
        id: 'local-s1',
        nodeId: kLocalPhoneNodeId,
        title: 'Phone Chat',
        agentId: 'agy',
        status: 'idle',
        workspacePath: '/data/local/workspaces',
        entryCount: 3,
        updatedAt: DateTime.utc(2026, 12, 21, 10, 0),
      );
      final remoteSession = HubRemoteSession(
        id: 'desk-s99',
        nodeId: 'node-desktop-1',
        title: 'Desktop Refactor',
        agentId: 'agy',
        status: 'running',
        workspacePath: '/work/demo-app',
        entryCount: 42,
        updatedAt: DateTime.utc(2026, 12, 21, 11, 0),
      );
      final localNode = HubNodeInfo(
        nodeId: kLocalPhoneNodeId,
        name: kLocalPhoneNodeName,
        kind: 'local',
        platform: 'android',
        online: true,
        activeSessionCount: 1,
        sessions: <HubRemoteSession>[localSession],
      );
      final remoteNode = HubNodeInfo(
        nodeId: 'node-desktop-1',
        name: 'Workstation',
        kind: 'desktop',
        platform: 'windows',
        online: true,
        activeSessionCount: 1,
        runningSessionCount: 1,
        sessions: <HubRemoteSession>[remoteSession],
      );

      final localRecord = LocalSessionRecord(
        sessionId: 'local-s1',
        agentId: 'agy',
        workspacePath: '/data/local/workspaces',
        title: 'Phone Chat',
        updatedAt: '2026-12-21T10:00:00Z',
        entries: <Map<String, Object?>>[
          <String, Object?>{
            'id': 'e1',
            'type': 'user_prompt',
            'text': 'Check orbital telemetry logs',
          },
          <String, Object?>{
            'id': 'e2',
            'type': 'thought',
            'text': 'Secret reasoning chain',
          },
          <String, Object?>{
            'id': 'e3',
            'type': 'assistant_message',
            'text': 'Telemetry nominal across all channels.',
          },
        ],
      );

      delegate = FakeMcpDelegate(
        localNode: localNode,
        allNodes: <HubNodeInfo>[remoteNode, localNode],
        localSessionRecords: <String, LocalSessionRecord>{
          'local-s1': localRecord,
          'local-s2': LocalSessionRecord(
            sessionId: 'local-s2',
            agentId: 'agy',
            title: 'Target Peer',
          ),
        },
      );
      server = PdaMcpServer(delegate: delegate);
      await server.ensureStarted();
    });

    tearDown(() async {
      await server.close();
    });

    test('enforces Bearer authentication and HTTP method semantics', () async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/mcp');
      final noAuth = await _postJson(
        url,
        payload: <String, Object?>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
      );
      expect(noAuth.statusCode, HttpStatus.unauthorized);

      final badAuth = await _postJson(
        url,
        authHeader: 'Bearer wrong-token',
        payload: <String, Object?>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
      );
      expect(badAuth.statusCode, HttpStatus.unauthorized);

      final goodAuth = 'Bearer ${server.authTokenForTesting}';
      final getResp = await _postJson(url, authHeader: goodAuth, method: 'GET');
      expect(getResp.statusCode, HttpStatus.methodNotAllowed);

      final delResp = await _postJson(
        url,
        authHeader: goodAuth,
        method: 'DELETE',
      );
      expect(delResp.statusCode, HttpStatus.noContent);

      final notifResp = await _postJson(
        url,
        authHeader: goodAuth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'method': 'notifications/initialized',
        },
      );
      expect(notifResp.statusCode, HttpStatus.accepted);
    });

    test('lists nodes and local+remote sessions over polyglot_app', () async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/mcp');
      final auth = 'Bearer ${server.authTokenForTesting}';

      final listTools = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        },
      );
      expect(listTools.statusCode, HttpStatus.ok);
      final toolsResp = (jsonDecode(listTools.body) as Map<Object?, Object?>)
          .cast<String, Object?>();
      final tools = ((toolsResp['result']! as Map)['tools']! as List)
          .cast<Map<Object?, Object?>>();
      final toolNames = tools.map((t) => t['name']).toSet();
      expect(
        toolNames,
        containsAll(<String>[
          'polyglot_list_nodes',
          'polyglot_list_sessions',
          'polyglot_read_session',
          'polyglot_search_sessions',
          'polyglot_send_to_session',
          'polyglot_create_session',
          'polyglot_set_reasoning_effort',
          'polyglot_set_ui_mode',
        ]),
      );
      expect(toolNames, isNot(contains('polyglot_set_cot_visibility')));

      final retiredCotCall = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 11,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_set_cot_visibility',
            'arguments': <String, Object?>{'visible': false},
          },
        },
      );
      final retiredCotRpc =
          (jsonDecode(retiredCotCall.body) as Map<Object?, Object?>)
              .cast<String, Object?>();
      expect((retiredCotRpc['error']! as Map)['code'], -32602);

      final listNodes = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_list_nodes',
            'arguments': <String, Object?>{},
          },
        },
      );
      final nodesBody = _decodeToolResultJson(listNodes.body);
      expect(nodesBody['ok'], isTrue);
      expect(nodesBody['connected'], isTrue);
      final nodes = (nodesBody['nodes']! as List).cast<Map<Object?, Object?>>();
      expect(nodes.length, 2);
      expect(nodes.map((n) => n['nodeId']), containsAll(<String>[
        'node-desktop-1',
        kLocalPhoneNodeId,
      ]));

      final listSessions = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_list_sessions',
            'arguments': <String, Object?>{'limit': 5},
          },
        },
      );
      final sessionsBody = _decodeToolResultJson(listSessions.body);
      expect(sessionsBody['ok'], isTrue);
      expect((sessionsBody['sessions']! as List).length, 2);
      expect(sessionsBody['remoteNodesSummary'], isA<List<Object?>>());
    });

    test('reads local session with filters and auto-routes remote session', () async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/mcp/local-s2');
      final auth = 'Bearer ${server.authTokenForTesting}';

      // Local read hides thoughts by default.
      final localRead = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 10,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_read_session',
            'arguments': <String, Object?>{'id': 'local-s1'},
          },
        },
      );
      final localBody = _decodeToolResultJson(localRead.body);
      expect(localBody['ok'], isTrue);
      final entries = (localBody['entries']! as List)
          .cast<Map<Object?, Object?>>();
      expect(entries.length, 2);
      expect(entries.any((e) => e['type'] == 'thought'), isFalse);

      // Remote read without explicit nodeId auto-routes to node-desktop-1.
      final remoteRead = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 11,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_read_session',
            'arguments': <String, Object?>{'id': 'desk-s99', 'tailTurns': 5},
          },
        },
      );
      final remoteBody = _decodeToolResultJson(remoteRead.body);
      expect(remoteBody['ok'], isTrue);
      expect(remoteBody['forwardedTo'], 'node-desktop-1');
      expect(delegate.forwardedRemoteCalls.length, 1);
      expect(delegate.forwardedRemoteCalls.single.nodeId, 'node-desktop-1');
      expect(
        delegate.forwardedRemoteCalls.single.toolName,
        'polyglot_read_session',
      );
    });

    test('falls back to fetchRemoteEntriesFallback on headless remote node', () async {
      delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
          PdaMcpToolResult.error(
            HttpStatus.badGateway,
            'Local Polyglot API service is unavailable on this node.',
            code: 'local_api_unavailable',
          );
      delegate.remoteEntriesFallbackHandler =
          (nodeId, sessionId, limit) async => SessionEntriesPageResult(
            sessionId: sessionId,
            entries: const <CatalogEntry>[
              UserPromptCatalogEntry(
                id: 'r1',
                seq: 1,
                timestamp: '2026-12-20T12:00:00Z',
                text: 'Hello headless node',
                textSlice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 19,
                  totalBytes: 19,
                  isComplete: true,
                ),
              ),
              AssistantMessageCatalogEntry(
                id: 'r2',
                seq: 2,
                timestamp: '2026-12-20T12:00:01Z',
                text: 'Headless reply OK',
                textSlice: TextByteSlice(
                  offsetBytes: 0,
                  lengthBytes: 17,
                  totalBytes: 17,
                  isComplete: true,
                ),
                isStreaming: false,
              ),
            ],
            totalEntryCount: 2,
            hasMoreBefore: false,
            nextBeforeCursor: null,
          );

      final url = Uri.parse('http://127.0.0.1:${server.port}/mcp');
      final auth = 'Bearer ${server.authTokenForTesting}';
      final resp = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 12,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_read_session',
            'arguments': <String, Object?>{
              'nodeId': 'node-desktop-1',
              'id': 'desk-s99',
            },
          },
        },
      );
      final body = _decodeToolResultJson(resp.body);
      expect(body['ok'], isTrue);
      final entries = (body['entries']! as List).cast<Map<Object?, Object?>>();
      expect(entries.length, 2);
      expect(entries.last['text'], 'Headless reply OK');
    });

    test('searches local sessions and guards self-dispatch on send_to_session', () async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/mcp/local-s1');
      final auth = 'Bearer ${server.authTokenForTesting}';

      final searchResp = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 20,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_search_sessions',
            'arguments': <String, Object?>{'query': 'orbital telemetry'},
          },
        },
      );
      final searchBody = _decodeToolResultJson(searchResp.body);
      expect(searchBody['ok'], isTrue);
      expect(searchBody['totalHits'], 1);

      // Sending to self (local-s1 from /mcp/local-s1) must be blocked.
      final selfSend = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 21,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_send_to_session',
            'arguments': <String, Object?>{
              'sessionId': 'local-s1',
              'prompt': 'Loop forever',
            },
          },
        },
      );
      final selfBody = _decodeToolResultJson(selfSend.body);
      expect(selfBody['ok'], isFalse);

      // Sending to peer local-s2 succeeds.
      final peerSend = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 22,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_send_to_session',
            'arguments': <String, Object?>{
              'sessionId': 'local-s2',
              'prompt': 'Run unit suite',
            },
          },
        },
      );
      final peerBody = _decodeToolResultJson(peerSend.body);
      expect(peerBody['ok'], isTrue);
      expect(delegate.sentLocalPrompts.single.sessionId, 'local-s2');
      expect(delegate.sentLocalPrompts.single.prompt, 'Run unit suite');
    });

    test('polyglot_plan update_plan validates schema and updates local plan', () async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/plan/local-s1');
      final auth = 'Bearer ${server.authTokenForTesting}';

      final okResp = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 30,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'update_plan',
            'arguments': <String, Object?>{
              'steps': <Map<String, Object?>>[
                <String, Object?>{'title': 'Read telemetry', 'status': 'done'},
                <String, Object?>{
                  'title': 'Report summary',
                  'status': 'in_progress',
                },
              ],
            },
          },
        },
      );
      expect(okResp.statusCode, HttpStatus.ok);
      final plan = delegate.planFor(kLocalPhoneNodeId, 'local-s1');
      expect(plan.length, 2);
      expect(plan.first['status'], 'completed');
      expect(plan.last['status'], 'in_progress');
    });
  });

  group('LocalAcpdService MCP injection', () {
    test('injects fresh mcpServers on create, hydrate, and prompt without persisting tokens', () async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_mcp_inject_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final sent = <HubEnvelope>[];
      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      final fakeDelegate = FakeMcpDelegate();
      final mcpServer = PdaMcpServer(delegate: fakeDelegate);
      addTearDown(mcpServer.close);

      final service = LocalAcpdService(
        supportDirProvider: () async => tmpDir,
        nativeLibDirProvider: () async => '',
        mcpServersProvider: (sessionId) async {
          await mcpServer.ensureStarted();
          return mcpServer.mcpServersForSession(sessionId);
        },
        testEnvelopeSender: (env) {
          sent.add(env);
          if (env.type == HubMessageType.sessionCreate) {
            final sid = (env.payload['sessionId'] as String?) ?? 'sess_fallback';
            events.add(
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: kLocalPhoneNodeId,
                correlationId: env.id,
                payload: <String, Object?>{
                  'session': <String, Object?>{
                    'id': sid,
                    'nodeId': kLocalPhoneNodeId,
                    'title': 'MCP Test',
                    'agentId': 'agy',
                    'status': 'idle',
                  },
                },
              ).toJson(),
            );
          } else if (env.type == HubMessageType.promptSend ||
              env.type == LocalHubMessageType.sessionHydrate) {
            events.add(
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: kLocalPhoneNodeId,
                correlationId: env.id,
                payload: const <String, Object?>{'ok': true},
              ).toJson(),
            );
          }
        },
        testEngineEvents: events.stream,
        initialLocalNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
        ),
      );
      addTearDown(service.dispose);

      await service.init();
      expect(mcpServer.isRunning, isTrue);

      final created = await service.createSession(
        agentId: 'agy',
        title: 'MCP Test',
      );
      final createEnv = sent.firstWhere(
        (e) => e.type == HubMessageType.sessionCreate,
      );
      final createServers = (createEnv.payload['mcpServers']! as List)
          .cast<Map<String, Object?>>();
      expect(createServers.map((s) => s['name']), <String>[
        'polyglot_app',
        'polyglot_plan',
      ]);
      expect(
        createServers.first['url'],
        'http://127.0.0.1:${mcpServer.port}/mcp/${Uri.encodeComponent(created.id)}',
      );

      await service.sendPrompt(sessionId: created.id, prompt: 'ping');
      final promptEnv = sent.firstWhere(
        (e) => e.type == HubMessageType.promptSend,
      );
      expect(promptEnv.payload['mcpServers'], isA<List<Object?>>());

      // Ensure persisted JSON never contains the ephemeral MCP token or port.
      await service.flushPersistedSessions();
      final savedFile = File(
        '${tmpDir.path}${Platform.pathSeparator}local_sessions${Platform.pathSeparator}${LocalSessionStore.safeFileNameForSession(created.id)}',
      );
      expect(savedFile.existsSync(), isTrue);
      final savedRaw = savedFile.readAsStringSync();
      expect(savedRaw.contains(mcpServer.authTokenForTesting!), isFalse);
      expect(savedRaw.contains('mcpServers'), isFalse);

      // Simulate cold boot into a second LocalAcpdService with a fresh server/token.
      final sentBoot2 = <HubEnvelope>[];
      final events2 = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events2.close);
      final mcpServer2 = PdaMcpServer(delegate: fakeDelegate);
      addTearDown(mcpServer2.close);

      final service2 = LocalAcpdService(
        supportDirProvider: () async => tmpDir,
        nativeLibDirProvider: () async => '',
        mcpServersProvider: (sessionId) async {
          await mcpServer2.ensureStarted();
          return mcpServer2.mcpServersForSession(sessionId);
        },
        testEnvelopeSender: (env) {
          sentBoot2.add(env);
          if (env.type == LocalHubMessageType.sessionHydrate) {
            events2.add(
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: kLocalPhoneNodeId,
                correlationId: env.id,
                payload: const <String, Object?>{'ok': true},
              ).toJson(),
            );
          }
        },
        testEngineEvents: events2.stream,
        initialLocalNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
        ),
      );
      addTearDown(service2.dispose);

      await service2.init();
      // Cold boot indexes lazily without eager hydration.
      expect(
        sentBoot2.where((e) => e.type == LocalHubMessageType.sessionHydrate),
        isEmpty,
      );
      await service2.ensureSessionHydrated(created.id);
      final hydrateEnv = sentBoot2.firstWhere(
        (e) => e.type == LocalHubMessageType.sessionHydrate,
      );
      final hydrateServers = (hydrateEnv.payload['mcpServers']! as List)
          .cast<Map<String, Object?>>();
      expect(hydrateServers.map((s) => s['name']), <String>[
        'polyglot_app',
        'polyglot_plan',
      ]);
      expect(
        hydrateServers.first['url'],
        'http://127.0.0.1:${mcpServer2.port}/mcp/${Uri.encodeComponent(created.id)}',
      );
    });

    test(
      'forwarded remote polyglot_delete_session succeeds cleanly',
      () async {
        final delegate = FakeMcpDelegate(
          allNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: 'node-desktop-1',
              name: 'Desktop',
              kind: 'desktop',
              online: true,
              sessions: <HubRemoteSession>[
                HubRemoteSession(
                  id: 'sess-remote-del',
                  nodeId: 'node-desktop-1',
                  title: 'Remote Session',
                  agentId: 'agy',
                  status: 'idle',
                ),
              ],
            ),
          ],
        );

        delegate.remoteMcpHandler = (nodeId, toolName, args, callerSid) async {
          return PdaMcpToolResult.ok(<String, Object?>{
            'ok': true,
            'deleted': args['id'],
          });
        };

        final server = PdaMcpServer(delegate: delegate);
        await server.ensureStarted();
        addTearDown(server.close);

        final res = await _postJson(
          Uri.parse('http://127.0.0.1:${server.port}/mcp'),
          authHeader: 'Bearer ${server.authTokenForTesting}',
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 91,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_delete_session',
              'arguments': <String, Object?>{
                'nodeId': 'node-desktop-1',
                'id': 'sess-remote-del',
              },
            },
          },
        );
        expect(res.statusCode, HttpStatus.ok);
        final body = _decodeToolResultJson(res.body);
        expect(body['ok'], isTrue);
        expect(body['deleted'], 'sess-remote-del');
      },
    );

    test(
      'echoes canonical nodeId and nodeName across session portal MCP tools for remote and local hosts',
      () async {
        const remoteNodeId = 'dev_b037f6bd8293772c';
        final delegate = FakeMcpDelegate(
          allNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: remoteNodeId,
              name: 'Mac Studio',
              kind: 'desktop',
              online: true,
              sessions: <HubRemoteSession>[], // Brand-new session NOT yet cached!
            ),
          ],
        );

        // Simulate a remote Desktop returning bare JSON with NO nodeId / nodeName.
        delegate.remoteMcpHandler = (nodeId, toolName, args, callerSid) async {
          return PdaMcpToolResult.ok(<String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'session-brand-new-01',
              'title': 'Remote Worker',
            },
          });
        };

        final server = PdaMcpServer(delegate: delegate);
        await server.ensureStarted();
        addTearDown(server.close);

        for (final tool in const <String>[
          'polyglot_create_session',
          'polyglot_send_to_session',
          'polyglot_read_session',
          'polyglot_read_session_diffs',
        ]) {
          final res = await _postJson(
            Uri.parse('http://127.0.0.1:${server.port}/mcp'),
            authHeader: 'Bearer ${server.authTokenForTesting}',
            payload: <String, Object?>{
              'jsonrpc': '2.0',
              'id': 95,
              'method': 'tools/call',
              'params': <String, Object?>{
                'name': tool,
                'arguments': <String, Object?>{
                  'nodeId': remoteNodeId,
                  'id': 'session-brand-new-01',
                  'prompt': 'run check',
                },
              },
            },
          );
          expect(res.statusCode, HttpStatus.ok, reason: tool);
          final body = _decodeToolResultJson(res.body);
          expect(body['ok'], isTrue, reason: tool);
          expect(body['nodeId'], remoteNodeId, reason: tool);
          expect(body['nodeName'], 'Mac Studio', reason: tool);
          expect(
            (body['session']! as Map<Object?, Object?>)['nodeId'],
            remoteNodeId,
            reason: tool,
          );
        }

        // Local phone create_session also echoes local nodeId & nodeName.
        final localCreate = await _postJson(
          Uri.parse('http://127.0.0.1:${server.port}/mcp'),
          authHeader: 'Bearer ${server.authTokenForTesting}',
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 96,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{'title': 'Phone Local'},
            },
          },
        );
        final localBody = _decodeToolResultJson(localCreate.body);
        expect(localBody['nodeId'], kLocalPhoneNodeId);
        expect(localBody['nodeName'], delegate.localDeviceName);
      },
    );

    test(
      'polyglot_create_session supports empty-shell and atomic initialPrompt+reasoningEffort for local and remote nodes',
      () async {
        const remoteNodeId = 'node-desktop-1';
        final delegate = FakeMcpDelegate(
          allNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: kLocalPhoneNodeId,
              name: kLocalPhoneNodeName,
              kind: 'local',
              online: true,
            ),
            HubNodeInfo(
              nodeId: remoteNodeId,
              name: 'Workstation',
              kind: 'desktop',
              online: true,
            ),
          ],
          localNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
        );
        delegate.sessionConfigOptions['$kLocalPhoneNodeId::sess_created_1'] =
            const <HubRemoteConfigOption>[
              HubRemoteConfigOption(
                id: 'thought_level',
                name: 'Reasoning',
                category: 'thought_level',
                currentValue: 'medium',
                options: <HubRemoteConfigChoice>[
                  HubRemoteConfigChoice(value: 'low', name: 'Low'),
                  HubRemoteConfigChoice(value: 'medium', name: 'Medium'),
                  HubRemoteConfigChoice(value: 'high', name: 'High'),
                ],
              ),
            ];

        final server = PdaMcpServer(delegate: delegate);
        await server.ensureStarted();
        addTearDown(server.close);
        final url = Uri.parse('http://127.0.0.1:${server.port}/mcp');
        final auth = 'Bearer ${server.authTokenForTesting}';

        // 0. Tool schema advertises initialPrompt and reasoningEffort.
        final listResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 100,
            'method': 'tools/list',
          },
        );
        final tools =
            ((((jsonDecode(listResp.body) as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!)
                    as List<Object?>)
                .cast<Map<Object?, Object?>>();
        final createTool = tools.firstWhere(
          (t) => t['name'] == 'polyglot_create_session',
        );
        final createProps =
            ((createTool['inputSchema']! as Map<Object?, Object?>)['properties']!
                as Map<Object?, Object?>);
        expect(createProps.containsKey('initialPrompt'), isTrue);
        expect(createProps.containsKey('reasoningEffort'), isTrue);

        // 1. Local empty-shell session (backwards-compatible when omitted).
        final localEmptyResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 101,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{'title': 'Empty Local'},
            },
          },
        );
        final localEmpty = _decodeToolResultJson(localEmptyResp.body);
        expect(localEmpty['ok'], isTrue);
        expect(localEmpty['sessionId'], 'sess_created_1');
        expect(localEmpty['dispatched'], isFalse);
        expect(delegate.sentLocalPrompts, isEmpty);

        // 2. Local atomic create + reasoningEffort + initialPrompt.
        final localAtomicResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 102,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'title': 'Atomic Local',
                'initialPrompt': 'Analyze test failures',
                'reasoningEffort': 'high',
              },
            },
          },
        );
        final localAtomic = _decodeToolResultJson(localAtomicResp.body);
        expect(localAtomic['ok'], isTrue);
        expect(localAtomic['sessionId'], 'sess_created_1');
        expect(localAtomic['dispatched'], isTrue);
        expect(localAtomic['nodeId'], kLocalPhoneNodeId);
        expect(delegate.createdSessions.last.reasoningEffort, 'high');
        expect(delegate.configOptionCalls.single.configId, 'thought_level');
        expect(delegate.configOptionCalls.single.value, 'high');
        expect(delegate.sentLocalPrompts.single.sessionId, 'sess_created_1');
        expect(
          delegate.sentLocalPrompts.single.prompt,
          'Analyze test failures',
        );

        // 3. Disabling reasoningEffort is rejected cleanly before creating.
        final badEffortResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 103,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'initialPrompt': 'Hi',
                'reasoningEffort': 'off',
              },
            },
          },
        );
        expect(_decodeToolResultJson(badEffortResp.body)['ok'], isFalse);

        // 4. Remote Desktop returning dispatched=true: zero second RTT.
        delegate.forwardedRemoteCalls.clear();
        delegate.sentRemotePrompts.clear();
        delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
            const PdaMcpToolResult.created(<String, Object?>{
              'ok': true,
              'sessionId': 'desk-atomic-1',
              'dispatched': true,
              'session': <String, Object?>{
                'id': 'desk-atomic-1',
                'title': 'Atomic Desktop',
              },
            });
        final remoteModernResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 104,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'nodeId': remoteNodeId,
                'title': 'Atomic Desktop',
                'initialPrompt': 'Run full check',
                'reasoningEffort': 'high',
              },
            },
          },
        );
        final remoteModern = _decodeToolResultJson(remoteModernResp.body);
        expect(remoteModern['ok'], isTrue);
        expect(remoteModern['sessionId'], 'desk-atomic-1');
        expect(remoteModern['dispatched'], isTrue);
        expect(remoteModern['nodeId'], remoteNodeId);
        expect(delegate.forwardedRemoteCalls, hasLength(1));
        expect(delegate.sentRemotePrompts, isEmpty);

        // 5. Older remote Desktop returning dispatched=false: falls back to dispatch.
        delegate.forwardedRemoteCalls.clear();
        delegate.sentRemotePrompts.clear();
        delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async {
          if (toolName == 'polyglot_create_session') {
            return const PdaMcpToolResult.created(<String, Object?>{
              'ok': true,
              'session': <String, Object?>{
                'id': 'desk-legacy-1',
                'title': 'Legacy Desktop',
              },
            });
          }
          return const PdaMcpToolResult.ok(<String, Object?>{'ok': true});
        };
        final remoteLegacyResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 105,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'nodeId': remoteNodeId,
                'initialPrompt': 'Legacy fallback prompt',
                'reasoningEffort': 'medium',
              },
            },
          },
        );
        final remoteLegacy = _decodeToolResultJson(remoteLegacyResp.body);
        expect(remoteLegacy['ok'], isTrue);
        expect(remoteLegacy['sessionId'], 'desk-legacy-1');
        expect(remoteLegacy['dispatched'], isTrue);
        expect(delegate.sentRemotePrompts.single.nodeId, remoteNodeId);
        expect(delegate.sentRemotePrompts.single.sessionId, 'desk-legacy-1');
        expect(
          delegate.sentRemotePrompts.single.prompt,
          'Legacy fallback prompt',
        );

        // 6. Headless remote fallback (local_api_unavailable): delegates directly to createSession (1 RTT, dispatched=true when initialPrompt provided, false when omitted).
        delegate.sentRemotePrompts.clear();
        delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
            PdaMcpToolResult.error(
              HttpStatus.badGateway,
              'Local Polyglot API service is unavailable on this node.',
              code: 'local_api_unavailable',
            );
        final headlessModernResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 106,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'nodeId': remoteNodeId,
                'initialPrompt': 'Headless 1-RTT prompt',
                'reasoningEffort': 'high',
              },
            },
          },
        );
        final headlessModern = _decodeToolResultJson(headlessModernResp.body);
        expect(headlessModern['ok'], isTrue);
        expect(headlessModern['dispatched'], isTrue);
        expect(headlessModern['sessionId'], 'sess_created_1');
        expect(delegate.createdSessions.last.initialPrompt, 'Headless 1-RTT prompt');
        expect(delegate.createdSessions.last.reasoningEffort, 'high');
        expect(delegate.sentRemotePrompts, isEmpty);

        final headlessEmptyResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 107,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'nodeId': remoteNodeId,
              },
            },
          },
        );
        final headlessEmpty = _decodeToolResultJson(headlessEmptyResp.body);
        expect(headlessEmpty['ok'], isTrue);
        expect(headlessEmpty['dispatched'], isFalse);
        expect(delegate.sentRemotePrompts, isEmpty);
      },
    );

    test(
      'PLG-44 MCP guardrails: remote callers omitting callerNodeId never pollute local gate, waitForTurn requires turn progression, and active mid-turn reads do not swallow current turn',
      () async {
        final rec = LocalSessionRecord(
          sessionId: 'local-child-1',
          agentId: 'agy',
          title: 'Local Child',
          workspacePath: '/data/local/workspaces',
          createdAt: '2027-01-01T00:00:00Z',
          updatedAt: '2027-01-01T00:00:00Z',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'u1',
              'type': 'user_prompt',
              'text': 'Turn 1',
              'timestamp': '2027-01-01T00:00:01Z',
            },
            <String, Object?>{
              'id': 'a1',
              'type': 'assistant_message',
              'text': 'Reply 1',
              'timestamp': '2027-01-01T00:00:02Z',
            },
            <String, Object?>{
              'id': 'u2',
              'type': 'user_prompt',
              'text': 'Turn 2',
              'timestamp': '2027-01-01T00:00:03Z',
            },
          ],
        );
        final delegate = FakeMcpDelegate(
          localSessionRecords: <String, LocalSessionRecord>{
            'local-child-1': rec,
          },
          localNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'local-child-1',
                nodeId: kLocalPhoneNodeId,
                title: 'Local Child',
                agentId: 'agy',
                status: 'idle',
                mainlineEpoch: 0,
              ),
            ],
          ),
        );
        final server = PdaMcpServer(delegate: delegate);
        addTearDown(server.close);

        // 1. Remote executeRemoteMcpTool omitting callerNodeId must NOT pollute
        // local wakeupGate or mint a local dispatchId / flip notifyParentOnComplete.
        final remoteRead = await server.executeRemoteMcpTool(
          toolName: 'polyglot_read_session',
          args: const <String, Object?>{'id': 'local-child-1'},
          callerNodeId: null,
          callerSessionId: 'remote-parent-1',
        );
        expect(remoteRead?.isSuccess, isTrue);
        expect(delegate.wakeupGate.trackedWatermarkCount, 0);

        final remoteSend = await server.executeRemoteMcpTool(
          toolName: 'polyglot_send_to_session',
          args: const <String, Object?>{
            'sessionId': 'local-child-1',
            'prompt': 'Follow up',
            'waitForTurn': true,
            'notifyParentOnComplete': true,
          },
          callerNodeId: null,
          callerSessionId: 'remote-parent-1',
        );
        expect(remoteSend?.isSuccess, isTrue);
        expect(delegate.wakeupGate.trackedDispatchCount, 0);
        expect(delegate.sentLocalPrompts.last.dispatchId, isNull);
        expect(delegate.sentLocalPrompts.last.notifyParentOnComplete, isFalse);
        // Because FakeMcpDelegate did not append a new UserPrompt (currentTurns == baseTurnCount),
        // completed MUST be false and stale reply MUST be omitted.
        expect(remoteSend!.body['completed'], isFalse);
        expect(remoteSend.body['timedOut'], isTrue);
        expect(remoteSend.body.containsKey('reply'), isFalse);

        // 2. Local mid-turn read while isLocalSessionActive == true observes only
        // totalTurns - 1 (Turn 1), NOT active Turn 2!
        delegate.activeLocalSessionIds.add('local-child-1');
        await server.ensureStarted();
        final url = Uri.parse(
          'http://127.0.0.1:${server.port}/mcp/local-parent-1',
        );
        final auth = 'Bearer ${server.authTokenForTesting!}';
        final localReadResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 201,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_read_session',
              'arguments': <String, Object?>{'id': 'local-child-1'},
            },
          },
        );
        final localRead = _decodeToolResultJson(localReadResp.body);
        expect(localRead['totalTurns'], 2);
        // Turn 1 is suppressed, Turn 2 (in-flight) is still deliverable!
        expect(
          delegate.wakeupGate
              .evaluateIncomingChildCompleted(<String, Object?>{
                'parentSessionId': 'local-parent-1',
                'childSessionId': 'local-child-1',
                'sourceNodeId': '',
                'notifyParentOnComplete': true,
                'childTurnIndex': 1,
              })
              .decision,
          WakeupGateDecision.suppress,
        );
        expect(
          delegate.wakeupGate
              .evaluateIncomingChildCompleted(<String, Object?>{
                'parentSessionId': 'local-parent-1',
                'childSessionId': 'local-child-1',
                'sourceNodeId': '',
                'notifyParentOnComplete': true,
                'childTurnIndex': 2,
              })
              .decision,
          WakeupGateDecision.deliver,
        );
      },
    );

    test(
      'preserves explicit notifyParentOnComplete: false (never swallows to null) in create_session and send_to_session',
      () async {
        final rec = LocalSessionRecord(
          sessionId: 'local-child-optout',
          agentId: 'agy',
          workspacePath: '/tmp/ws',
          title: 'Child Session',
          entries: const <Map<String, Object?>>[],
        );
        final delegate = FakeMcpDelegate(
          localSessionRecords: <String, LocalSessionRecord>{
            'local-child-optout': rec,
          },
          localNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'local-child-optout',
                nodeId: kLocalPhoneNodeId,
                title: 'Child Session',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
        );
        final server = PdaMcpServer(delegate: delegate);
        await server.ensureStarted();
        addTearDown(server.close);

        final url = Uri.parse(
          'http://127.0.0.1:${server.port}/mcp/local-parent-1',
        );
        final auth = 'Bearer ${server.authTokenForTesting!}';

        // 1. polyglot_create_session with initialPrompt + explicit false -> strictly false (not null)
        final createFalseResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 301,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'title': 'Silent Child',
                'initialPrompt': 'Run silently',
                'notifyParentOnComplete': false,
              },
            },
          },
        );
        expect(_decodeToolResultJson(createFalseResp.body)['ok'], isTrue);
        expect(delegate.createdSessions.last.notifyParentOnComplete, isFalse);
        expect(
          delegate.sentLocalPrompts.last.notifyParentOnComplete,
          isFalse,
        );

        // 2. polyglot_create_session with initialPrompt + explicit true -> strictly true
        final createTrueResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 302,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'title': 'Loud Child',
                'initialPrompt': 'Report back',
                'notifyParentOnComplete': true,
              },
            },
          },
        );
        expect(_decodeToolResultJson(createTrueResp.body)['ok'], isTrue);
        expect(delegate.createdSessions.last.notifyParentOnComplete, isTrue);
        expect(delegate.sentLocalPrompts.last.notifyParentOnComplete, isTrue);

        // 3. polyglot_create_session with initialPrompt + omitted notifyParentOnComplete -> parented default true
        final createDefaultResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 303,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_create_session',
              'arguments': <String, Object?>{
                'title': 'Default Child',
                'initialPrompt': 'Use default',
              },
            },
          },
        );
        expect(_decodeToolResultJson(createDefaultResp.body)['ok'], isTrue);
        expect(delegate.createdSessions.last.notifyParentOnComplete, isTrue);
        expect(delegate.sentLocalPrompts.last.notifyParentOnComplete, isTrue);

        // 4. polyglot_send_to_session with explicit false (async) -> strictly false (not null)
        final sendFalseResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 304,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_send_to_session',
              'arguments': <String, Object?>{
                'sessionId': 'local-child-optout',
                'prompt': 'Quiet follow-up',
                'notifyParentOnComplete': false,
              },
            },
          },
        );
        expect(_decodeToolResultJson(sendFalseResp.body)['ok'], isTrue);
        expect(
          delegate.sentLocalPrompts.last.notifyParentOnComplete,
          isFalse,
        );

        // 5. polyglot_send_to_session with explicit false (waitForTurn: true) -> strictly false
        final sendWaitFalseResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 305,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_send_to_session',
              'arguments': <String, Object?>{
                'sessionId': 'local-child-optout',
                'prompt': 'Sync quiet follow-up',
                'waitForTurn': true,
                'notifyParentOnComplete': false,
              },
            },
          },
        );
        expect(_decodeToolResultJson(sendWaitFalseResp.body)['ok'], isTrue);
        expect(
          delegate.sentLocalPrompts.last.notifyParentOnComplete,
          isFalse,
        );

        // 6. polyglot_send_to_session with explicit true -> strictly true
        final sendTrueResp = await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 306,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_send_to_session',
              'arguments': <String, Object?>{
                'sessionId': 'local-child-optout',
                'prompt': 'Notify follow-up',
                'notifyParentOnComplete': true,
              },
            },
          },
        );
        expect(_decodeToolResultJson(sendTrueResp.body)['ok'], isTrue);
        expect(delegate.sentLocalPrompts.last.notifyParentOnComplete, isTrue);

        // 7. Remote caller polyglot_send_to_session with explicit false -> strictly false
        final remoteFalse = await server.executeRemoteMcpTool(
          toolName: 'polyglot_send_to_session',
          args: const <String, Object?>{
            'sessionId': 'local-child-optout',
            'prompt': 'Remote quiet follow-up',
            'notifyParentOnComplete': false,
          },
          callerNodeId: 'node-desktop-1',
          callerSessionId: 'remote-parent-1',
        );
        expect(remoteFalse?.isSuccess, isTrue);
        expect(
          delegate.sentLocalPrompts.last.notifyParentOnComplete,
          isFalse,
        );
      },
    );
  });
}
