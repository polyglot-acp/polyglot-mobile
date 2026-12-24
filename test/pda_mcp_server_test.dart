import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';

final class _FakeMcpDelegate implements PdaMcpDelegate {
  _FakeMcpDelegate({
    List<HubNodeInfo>? allNodes,
    this.localNode,
    Map<String, LocalSessionRecord>? localSessionRecords,
    Map<String, RemoteSessionMirror>? mirrors,
  }) : allNodes = allNodes ?? const <HubNodeInfo>[],
       localSessionRecords =
           localSessionRecords ?? <String, LocalSessionRecord>{},
       _mirrors = mirrors ?? <String, RemoteSessionMirror>{};

  @override
  String get appVersion => '0.1.0-test';

  @override
  bool isHubConnected = true;

  @override
  String localDeviceName = 'Test Phone';

  @override
  String localWorkspacesDir = '/data/local/workspaces';

  @override
  bool showChainOfThought = true;

  @override
  String uiMode = 'room';

  final Map<String, bool> sessionCotOverrides = <String, bool>{};
  final List<({String mode, bool? showCot, bool force})> uiModeCalls =
      <({String mode, bool? showCot, bool force})>[];
  Future<Map<String, Object?>> Function({
    required String mode,
    bool? showCot,
    bool force,
  })?
  setUiModeHandler;

  @override
  bool showChainOfThoughtForSession(String? sessionId) {
    final clean = sessionId?.trim() ?? '';
    if (clean.isNotEmpty && sessionCotOverrides.containsKey(clean)) {
      return sessionCotOverrides[clean]!;
    }
    return showChainOfThought;
  }

  @override
  List<HubNodeInfo> allNodes;

  @override
  HubNodeInfo? localNode;

  @override
  Map<String, LocalSessionRecord> localSessionRecords;

  final Map<String, RemoteSessionMirror> _mirrors;
  final Map<String, List<Map<String, Object?>>> _plans =
      <String, List<Map<String, Object?>>>{};
  final List<({String sessionId, String prompt})> sentLocalPrompts =
      <({String sessionId, String prompt})>[];
  final List<({String nodeId, String toolName, Map<String, Object?> args})>
  forwardedRemoteCalls =
      <({String nodeId, String toolName, Map<String, Object?> args})>[];

  Future<PdaMcpToolResult> Function(
    String nodeId,
    String toolName,
    Map<String, Object?> args,
    String? callerSessionId,
  )?
  remoteMcpHandler;

  Future<RemoteSessionEntriesPage?> Function(
    String nodeId,
    String sessionId,
    int limit,
  )?
  remoteEntriesFallbackHandler;

  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrors['$nodeId::$sessionId'];

  @override
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      _plans['$nodeId::$sessionId'] ?? const <Map<String, Object?>>[];

  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {
    _plans['$kLocalPhoneNodeId::$sessionId'] = steps;
  }

  @override
  Future<void> addLocalProject({required String rootPath, String? name}) async {}

  @override
  Future<void> setShowChainOfThought(bool visible) async {
    showChainOfThought = visible;
  }

  @override
  Future<void> setSessionShowChainOfThought(
    String sessionId,
    bool visible,
  ) async {
    sessionCotOverrides[sessionId] = visible;
  }

  @override
  Future<void> clearSessionShowChainOfThought(String sessionId) async {
    sessionCotOverrides.remove(sessionId);
  }

  @override
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool? showCot,
    bool force = false,
  }) async {
    uiModeCalls.add((mode: mode, showCot: showCot, force: force));
    if (setUiModeHandler != null) {
      return setUiModeHandler!(mode: mode, showCot: showCot, force: force);
    }
    uiMode = mode;
    showChainOfThought = showCot ?? (mode == 'studio');
    return <String, Object?>{
      'ok': true,
      'applied': true,
      'currentMode': uiMode,
      'showCot': showChainOfThought,
    };
  }

  @override
  Future<HubRemoteSession> createSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    bool bypassPermissions = false,
  }) async => HubRemoteSession(
    id: 'sess_created_1',
    nodeId: nodeId,
    title: title ?? 'New Session',
    agentId: agentId ?? 'agy',
    status: 'idle',
    workspacePath: workspacePath ?? localWorkspacesDir,
    projectId: projectId,
  );

  @override
  Future<void> deleteLocalSession(String sessionId) async {
    localSessionRecords.remove(sessionId);
    sessionCotOverrides.remove(sessionId);
  }

  @override
  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) async {
    final rec = localSessionRecords[sessionId];
    if (rec != null) {
      if (title != null) rec.title = title;
      if (pinned != null) rec.pinned = pinned;
    }
  }

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
  }) async {
    sentLocalPrompts.add((sessionId: sessionId, prompt: prompt));
  }

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) async => 'Completed local turn';

  @override
  Future<PdaMcpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) async {
    forwardedRemoteCalls.add((nodeId: nodeId, toolName: toolName, args: args));
    if (remoteMcpHandler != null) {
      return remoteMcpHandler!(nodeId, toolName, args, callerSessionId);
    }
    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'forwardedTo': nodeId,
      'toolName': toolName,
      'args': args,
    });
  }

  @override
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async => remoteEntriesFallbackHandler?.call(nodeId, sessionId, limit);
}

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
    late _FakeMcpDelegate delegate;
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

      delegate = _FakeMcpDelegate(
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
          'polyglot_set_cot_visibility',
        ]),
      );

      final cotQuery = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 11,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_set_cot_visibility',
            'arguments': <String, Object?>{},
          },
        },
      );
      final cotQueryBody = _decodeToolResultJson(cotQuery.body);
      expect(cotQueryBody['ok'], isTrue);
      expect(cotQueryBody['scope'], 'global');
      expect(cotQueryBody['showChainOfThought'], isTrue);
      expect(cotQueryBody['changed'], isFalse);

      final cotHide = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 12,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_set_cot_visibility',
            'arguments': <String, Object?>{'visible': false},
          },
        },
      );
      final cotHideBody = _decodeToolResultJson(cotHide.body);
      expect(cotHideBody['ok'], isTrue);
      expect(cotHideBody['scope'], 'global');
      expect(cotHideBody['showChainOfThought'], isFalse);
      expect(cotHideBody['previous'], isTrue);
      expect(cotHideBody['changed'], isTrue);
      expect(delegate.showChainOfThought, isFalse);

      final cotShow = await _postJson(
        url,
        authHeader: auth,
        payload: <String, Object?>{
          'jsonrpc': '2.0',
          'id': 13,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'polyglot_set_cot_visibility',
            'arguments': <String, Object?>{'visible': true},
          },
        },
      );
      final cotShowBody = _decodeToolResultJson(cotShow.body);
      expect(cotShowBody['ok'], isTrue);
      expect(cotShowBody['scope'], 'global');
      expect(cotShowBody['showChainOfThought'], isTrue);
      expect(delegate.showChainOfThought, isTrue);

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

    test(
      'polyglot_set_cot_visibility isolates caller session, supports explicit sessionId and global scope',
      () async {
        final s1Url = Uri.parse('http://127.0.0.1:${server.port}/mcp/local-s1');
        final rootUrl = Uri.parse('http://127.0.0.1:${server.port}/mcp');
        final auth = 'Bearer ${server.authTokenForTesting}';

        // Hiding from /mcp/local-s1 affects ONLY local-s1.
        final hideS1 = await _postJson(
          s1Url,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 41,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{'visible': false},
            },
          },
        );
        final hideS1Body = _decodeToolResultJson(hideS1.body);
        expect(hideS1Body['ok'], isTrue);
        expect(hideS1Body['scope'], 'session');
        expect(hideS1Body['sessionId'], 'local-s1');
        expect(hideS1Body['showChainOfThought'], isFalse);
        expect(hideS1Body['changed'], isTrue);
        expect(delegate.showChainOfThought, isTrue);
        expect(delegate.showChainOfThoughtForSession('local-s1'), isFalse);
        expect(delegate.showChainOfThoughtForSession('local-s2'), isTrue);

        // Explicit sessionId targets local-s2 without touching local-s1 or global.
        final hideS2 = await _postJson(
          s1Url,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 42,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{
                'sessionId': 'local-s2',
                'visible': false,
              },
            },
          },
        );
        final hideS2Body = _decodeToolResultJson(hideS2.body);
        expect(hideS2Body['ok'], isTrue);
        expect(hideS2Body['scope'], 'session');
        expect(hideS2Body['sessionId'], 'local-s2');
        expect(delegate.showChainOfThoughtForSession('local-s2'), isFalse);
        expect(delegate.showChainOfThought, isTrue);

        // Explicit scope='global' updates app default even when called from /mcp/local-s1.
        final globalHide = await _postJson(
          s1Url,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 43,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{
                'scope': 'global',
                'visible': false,
              },
            },
          },
        );
        final globalBody = _decodeToolResultJson(globalHide.body);
        expect(globalBody['ok'], isTrue);
        expect(globalBody['scope'], 'global');
        expect(globalBody.containsKey('sessionId'), isFalse);
        expect(delegate.showChainOfThought, isFalse);

        // scope='session' without any sessionId fails cleanly.
        final missingSid = await _postJson(
          rootUrl,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 44,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{
                'scope': 'session',
                'visible': true,
              },
            },
          },
        );
        final missingSidBody = _decodeToolResultJson(missingSid.body);
        expect(missingSidBody['ok'], isFalse);

        // Invalid scope value fails cleanly.
        final badScope = await _postJson(
          s1Url,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 45,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{'scope': 'workspace'},
            },
          },
        );
        final badScopeBody = _decodeToolResultJson(badScope.body);
        expect(badScopeBody['ok'], isFalse);

        // Reset global default back to true before fail-closed checks.
        delegate.showChainOfThought = true;
        delegate.sessionCotOverrides.clear();

        // Explicit empty/non-string sessionId or id must fail-closed (400).
        for (final badArgs in <Map<String, Object?>>[
          <String, Object?>{'sessionId': '', 'visible': false},
          <String, Object?>{'sessionId': 123, 'visible': false},
          <String, Object?>{'id': '   ', 'visible': false},
          <String, Object?>{
            'sessionId': 'local-s1',
            'id': 'local-s2',
            'visible': false,
          },
          <String, Object?>{
            'scope': 'global',
            'sessionId': 'local-s1',
            'visible': false,
          },
        ]) {
          final resp = await _postJson(
            s1Url,
            authHeader: auth,
            payload: <String, Object?>{
              'jsonrpc': '2.0',
              'id': 46,
              'method': 'tools/call',
              'params': <String, Object?>{
                'name': 'polyglot_set_cot_visibility',
                'arguments': badArgs,
              },
            },
          );
          final body = _decodeToolResultJson(resp.body);
          expect(body['ok'], isFalse, reason: 'Expected rejection for $badArgs');
        }
        expect(delegate.showChainOfThought, isTrue);
        expect(delegate.sessionCotOverrides, isEmpty);

        // Explicit unknown local sessionId returns 404 without writing ghost key.
        final missingLocal = await _postJson(
          s1Url,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 47,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{
                'sessionId': 'ghost-session-404',
                'visible': false,
              },
            },
          },
        );
        final missingLocalBody = _decodeToolResultJson(missingLocal.body);
        expect(missingLocalBody['ok'], isFalse);
        expect(delegate.sessionCotOverrides, isEmpty);

        // Cross-node Relay callerSessionId not owned by this phone must fail-closed
        // without polluting sessionCotOverrides or silently toggling global.
        final remoteCallerUrl = Uri.parse(
          'http://127.0.0.1:${server.port}/mcp/desk-remote-999',
        );
        final remoteCallerResp = await _postJson(
          remoteCallerUrl,
          authHeader: auth,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 48,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_cot_visibility',
              'arguments': <String, Object?>{'visible': false},
            },
          },
        );
        final remoteCallerBody = _decodeToolResultJson(remoteCallerResp.body);
        expect(remoteCallerBody['ok'], isFalse);
        expect(delegate.sessionCotOverrides, isEmpty);
        expect(delegate.showChainOfThought, isTrue);
      },
    );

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
          );
      delegate.remoteEntriesFallbackHandler = (nodeId, sessionId, limit) async =>
          RemoteSessionEntriesPage(
            entries: const <HubRemoteTranscriptEntry>[],
            rawEntries: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'r1',
                'type': 'user_prompt',
                'text': 'Hello headless node',
              },
              <String, Object?>{
                'id': 'r2',
                'type': 'assistant_message',
                'text': 'Headless reply OK',
              },
            ],
            hasMoreBefore: false,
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

      final fakeDelegate = _FakeMcpDelegate();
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
      'forwarded remote polyglot_delete_session clears local CoT override on success',
      () async {
        final delegate = _FakeMcpDelegate(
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
        )..sessionCotOverrides['sess-remote-del'] = false;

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
        expect(
          delegate.sessionCotOverrides.containsKey('sess-remote-del'),
          isFalse,
        );
      },
    );
  });
}
