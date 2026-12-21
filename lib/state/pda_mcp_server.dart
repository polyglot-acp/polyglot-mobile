import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_session_store.dart';
import 'pda_diagnostics_log.dart';
import 'phone_use_service.dart';

/// Structured response returned by [PdaMcpDelegate] handlers and serialized
/// into MCP JSON-RPC `tools/call` text payloads.
@immutable
final class PdaMcpToolResult {
  const PdaMcpToolResult({required this.statusCode, required this.body});

  const PdaMcpToolResult.ok(Map<String, Object?> payload)
    : statusCode = HttpStatus.ok,
      body = payload;

  const PdaMcpToolResult.created(Map<String, Object?> payload)
    : statusCode = HttpStatus.created,
      body = payload;

  factory PdaMcpToolResult.error(int statusCode, String message) =>
      PdaMcpToolResult(
        statusCode: statusCode,
        body: <String, Object?>{'ok': false, 'error': message},
      );

  final int statusCode;
  final Map<String, Object?> body;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Callback interface bridging [PdaMcpServer] to `PdaController`,
/// `LocalAcpdService`, and `HubClientTransport` without circular dependencies.
abstract interface class PdaMcpDelegate {
  String get appVersion;
  bool get isHubConnected;
  String get localDeviceName;
  String get localWorkspacesDir;
  List<HubNodeInfo> get allNodes;
  HubNodeInfo? get localNode;
  Map<String, LocalSessionRecord> get localSessionRecords;

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId);
  List<Map<String, Object?>> planFor(String nodeId, String sessionId);
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps);

  Future<void> addLocalProject({required String rootPath, String? name});

  Future<HubRemoteSession> createSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    bool bypassPermissions = false,
  });

  Future<void> deleteLocalSession(String sessionId);

  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  });

  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
  });

  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  });

  /// Forwards a `polyglot_*` MCP tool call to a paired remote node over the
  /// Relay Hub (`node.mcp.call`).
  Future<PdaMcpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  });

  /// Fallback transcript page fetch for headless remote nodes that do not
  /// expose Desktop's `PolyglotLocalApiService`.
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  });
}

/// Embedded loopback Streamable HTTP MCP server (`127.0.0.1:0`) injected into
/// on-device `acpd-ffi` sessions on Polyglot PDA.
///
/// Serves both built-in Polyglot MCP servers from a single ephemeral loopback
/// listener authenticated by a per-launch cryptographically random Bearer
/// token:
/// - `polyglot_app` (`/mcp` and `/mcp/<sessionId>`): cross-device node
///   discovery, local & remote session listing/reading/searching/dispatch, and
///   transparent Relay Hub `node.mcp.call` forwarding to paired Desktop nodes.
/// - `polyglot_plan` (`/plan` and `/plan/<sessionId>`): structured
///   `update_plan` checklist tool synchronized with live session state and
///   local persistence.
///
/// Security:
/// - Listens strictly on `127.0.0.1:0` (never exposed to LAN/Wi-Fi).
/// - Requires exact constant-time Bearer token match on every HTTP request.
/// - Never writes tokens to disk or diagnostics logs.
final class PdaMcpServer {
  PdaMcpServer({required this.delegate, this.phoneUseService});

  static const String appServerName = 'polyglot_app';
  static const String planServerName = 'polyglot_plan';
  static const String phoneUseServerName = PhoneUseService.mcpServerName;
  static const String planToolName = 'update_plan';

  final PdaMcpDelegate delegate;
  final PhoneUseService? phoneUseService;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;

  bool get isRunning => _server != null && !_closed;
  int? get port => _server?.port;
  int get appToolCount => _appToolDefinitions.length;
  int get phoneUseToolCount => _phoneUseToolDefinitions.length;

  /// Executes a local `polyglot_*` or `pu_*` MCP tool on behalf of an inbound
  /// Relay Hub `node.mcp.call` request when this phone is registered as a
  /// controllable Node.
  Future<PdaMcpToolResult?> executeRemoteMcpTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    final clean = toolName.trim();
    if (clean.isEmpty) return null;
    if (clean.startsWith('pu_')) {
      final pu = phoneUseService;
      if (pu == null || !pu.isEnabled) {
        return PdaMcpToolResult.error(
          HttpStatus.forbidden,
          'Phone Use is disabled in Polyglot PDA Settings.',
        );
      }
      final result = await _executePhoneUseTool(
        pu,
        clean,
        args,
        forceInlineImage: true,
      );
      final ok = result['ok'] != false;
      return PdaMcpToolResult(
        statusCode: ok ? HttpStatus.ok : HttpStatus.badRequest,
        body: result,
      );
    }
    return _executeAppTool(
      toolName: clean,
      args: args,
      callerSessionId: callerSessionId,
    );
  }
  bool get isPhoneUseExposed => phoneUseService?.isEnabled == true;

  @visibleForTesting
  String? get authTokenForTesting => _authToken;

  /// Lazily binds `127.0.0.1:0` and starts serving Streamable HTTP MCP.
  Future<void> ensureStarted() {
    if (_closed) return Future<void>.value();
    if (_server != null) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      final rng = Random.secure();
      final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
      _authToken = base64UrlEncode(bytes);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed) {
        await server.close(force: true);
        return;
      }
      _server = server;
      server.listen(
        _handleHttpRequest,
        onError: (Object error) {
          debugPrint('[PdaMcpServer] HTTP server error: $error');
        },
      );
      PdaDiagnosticsLog.instance.info(
        'local',
        'Built-in MCP servers ready ($appServerName, $planServerName) on 127.0.0.1:${server.port}',
      );
    } finally {
      _starting = null;
    }
  }

  /// Builds ACP `mcpServers` entries for `session.create`, `session.hydrate`,
  /// and `prompt.send`. Returns an empty list if the server is not running.
  List<Map<String, Object?>> mcpServersForSession([String? sessionId]) {
    final server = _server;
    final token = _authToken;
    if (server == null || token == null || _closed) {
      return const <Map<String, Object?>>[];
    }
    final cleanSid = sessionId?.trim() ?? '';
    final encodedSid = cleanSid.isNotEmpty
        ? Uri.encodeComponent(cleanSid)
        : null;
    final appPath = encodedSid != null ? '/mcp/$encodedSid' : '/mcp';
    final planPath = encodedSid != null ? '/plan/$encodedSid' : '/plan';

    return <Map<String, Object?>>[
      <String, Object?>{
        'type': 'http',
        'name': appServerName,
        'url': 'http://127.0.0.1:${server.port}$appPath',
        'headers': <Map<String, Object?>>[
          <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
          if (cleanSid.isNotEmpty)
            <String, Object?>{'name': 'X-Polyglot-Session-Id', 'value': cleanSid},
        ],
      },
      <String, Object?>{
        'type': 'http',
        'name': planServerName,
        'url': 'http://127.0.0.1:${server.port}$planPath',
        'headers': <Map<String, Object?>>[
          <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
        ],
      },
      if (phoneUseService?.isEnabled == true)
        <String, Object?>{
          'type': 'http',
          'name': phoneUseServerName,
          'url': 'http://127.0.0.1:${server.port}/pu',
          'headers': <Map<String, Object?>>[
            <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
          ],
        },
    ];
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final token = _authToken;
      final expectedAuth = token != null ? 'Bearer $token' : null;
      final providedAuth = request.headers.value(
        HttpHeaders.authorizationHeader,
      );
      if (expectedAuth == null ||
          providedAuth == null ||
          !_constantTimeEquals(providedAuth, expectedAuth)) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write('Unauthorized');
        await request.response.close();
        return;
      }

      if (request.method == 'DELETE') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }

      if (request.method != 'POST') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.isEmpty ||
          (segments[0] != 'mcp' &&
              segments[0] != 'plan' &&
              segments[0] != 'pu')) {
        await _writeJson(
          request.response,
          <String, Object?>{
            'ok': false,
            'error': 'Unknown route: ${request.uri.path}',
          },
          statusCode: HttpStatus.notFound,
        );
        return;
      }

      final body = await utf8.decoder.bind(request).join();
      if (body.trim().isEmpty) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        await _writeJson(request.response, <String, Object?>{
          'jsonrpc': '2.0',
          'id': null,
          'error': const <String, Object?>{
            'code': -32700,
            'message': 'Parse error',
          },
        });
        return;
      }

      if (decoded is! Map<Object?, Object?>) {
        await _writeJson(request.response, <String, Object?>{
          'jsonrpc': '2.0',
          'id': null,
          'error': const <String, Object?>{
            'code': -32600,
            'message': 'Invalid Request',
          },
        });
        return;
      }

      final msg = decoded.cast<String, Object?>();
      final id = msg['id'];
      final method = msg['method'] as String?;

      // JSON-RPC notifications (e.g., `notifications/initialized`) have no `id`.
      if (id == null) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }

      final params = msg['params'] is Map<Object?, Object?>
          ? (msg['params']! as Map<Object?, Object?>).cast<String, Object?>()
          : const <String, Object?>{};

      final pathSessionId = segments.length >= 2 && segments[1].isNotEmpty
          ? Uri.decodeComponent(segments[1])
          : null;
      final headerSessionId = request.headers
          .value('X-Polyglot-Session-Id')
          ?.trim();
      final callerSessionId =
          (pathSessionId != null && pathSessionId.isNotEmpty)
          ? pathSessionId
          : ((headerSessionId != null && headerSessionId.isNotEmpty)
                ? headerSessionId
                : null);

      final Map<String, Object?> response;
      if (segments[0] == 'plan') {
        response = _dispatchPlanRpc(
          id: id,
          method: method,
          params: params,
          sessionId: callerSessionId,
        );
      } else if (segments[0] == 'pu') {
        response = await _dispatchPhoneUseRpc(
          id: id,
          method: method,
          params: params,
        );
      } else {
        response = await _dispatchAppRpc(
          id: id,
          method: method,
          params: params,
          callerSessionId: callerSessionId,
        );
      }
      await _writeJson(request.response, response);
    } catch (error) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {
        // Ignore broken client socket.
      }
      debugPrint('[PdaMcpServer] Request failed: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // polyglot_plan JSON-RPC Dispatch
  // ---------------------------------------------------------------------------

  Map<String, Object?> _dispatchPlanRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
    required String? sessionId,
  }) {
    switch (method) {
      case 'initialize':
        final requestedVersion = params['protocolVersion'];
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : '2025-06-18',
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': planServerName,
              'version': delegate.appVersion,
            },
          },
        };

      case 'ping':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        };

      case 'tools/list':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{
            'tools': <Map<String, Object?>>[_planToolDefinition],
          },
        };

      case 'tools/call':
        final name = params['name'] as String?;
        if (name != planToolName) {
          return <String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'result': <String, Object?>{
              'isError': true,
              'content': <Map<String, Object?>>[
                <String, Object?>{'type': 'text', 'text': 'Unknown tool: $name'},
              ],
            },
          };
        }
        final steps = parsePlanStepsPayload(params['arguments']);
        if (steps == null) {
          return <String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'result': const <String, Object?>{
              'isError': true,
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'text',
                  'text':
                      'Invalid arguments: expected {"steps": [{"title": string, "status": "pending"|"in_progress"|"completed"|"skipped"|"failed"}]}.',
                },
              ],
            },
          };
        }
        if (sessionId != null && sessionId.isNotEmpty) {
          delegate.updateLocalPlan(sessionId, steps);
        }
        final done = steps.where((s) => s['status'] == 'completed').length;
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'isError': false,
            'content': <Map<String, Object?>>[
              <String, Object?>{
                'type': 'text',
                'text': 'Plan updated ($done/${steps.length} completed).',
              },
            ],
          },
        };

      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  /// Strictly parses `{steps: [{title, status}, ...]}` matching Desktop's
  /// `PolyglotPlanMcpServer`.
  static List<Map<String, Object?>>? parsePlanStepsPayload(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final rawSteps = raw['steps'];
    if (rawSteps is! List<Object?> || rawSteps.isEmpty) return null;

    final parsed = <Map<String, Object?>>[];
    for (final item in rawSteps) {
      if (item is! Map<Object?, Object?>) return null;
      final title = item['title'];
      if (title is! String || title.trim().isEmpty) return null;
      final rawStatus = item['status'];
      final normalized = (rawStatus is String ? rawStatus : 'pending')
          .toLowerCase()
          .trim();
      final status = switch (normalized) {
        'done' || 'completed' || 'complete' => 'completed',
        'in_progress' || 'inprogress' || 'running' || 'active' => 'in_progress',
        'skipped' || 'cancelled' || 'canceled' => 'skipped',
        'failed' || 'error' => 'failed',
        'pending' => 'pending',
        _ => 'pending',
      };
      parsed.add(<String, Object?>{
        'content': title.trim(),
        'status': status,
      });
    }
    return parsed.isEmpty ? null : List<Map<String, Object?>>.unmodifiable(parsed);
  }

  // ---------------------------------------------------------------------------
  // polyglot_app JSON-RPC Dispatch
  // ---------------------------------------------------------------------------

  Future<Map<String, Object?>> _dispatchAppRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
    String? callerSessionId,
  }) async {
    switch (method) {
      case 'initialize':
        final requestedVersion = params['protocolVersion'];
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : '2025-06-18',
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': appServerName,
              'version': delegate.appVersion,
            },
          },
        };

      case 'ping':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        };

      case 'tools/list':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'tools': _appToolDefinitions},
        };

      case 'tools/call':
        final toolName = params['name'] as String?;
        final rawArgs = params['arguments'];
        final args = rawArgs is Map<Object?, Object?>
            ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
            : const <String, Object?>{};
        return _handleAppToolCall(
          id: id,
          toolName: toolName,
          args: args,
          callerSessionId: callerSessionId,
        );

      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  Future<Map<String, Object?>> _handleAppToolCall({
    required Object id,
    required String? toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    if (toolName == null || toolName.trim().isEmpty) {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };
    }

    final cleanName = toolName.trim();
    final sw = Stopwatch()..start();
    final PdaMcpToolResult? result = await _executeAppTool(
      toolName: cleanName,
      args: args,
      callerSessionId: callerSessionId,
    );
    sw.stop();

    if (result == null) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'MCP app call unknown tool: $cleanName',
      );
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };
    }

    PdaDiagnosticsLog.instance.record(
      result.isSuccess ? PdaLogLevel.debug : PdaLogLevel.warn,
      'local',
      'MCP $cleanName -> status=${result.statusCode} (${sw.elapsedMilliseconds}ms)',
      detail: result.isSuccess ? null : result.body['error']?.toString(),
    );

    return <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': <String, Object?>{
        'isError': !result.isSuccess,
        'content': <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': jsonEncode(result.body)},
        ],
      },
    };
  }

  Future<PdaMcpToolResult?> _executeAppTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    if (toolName == 'polyglot_list_nodes') {
      return PdaMcpToolResult.ok(_describeNodes());
    }

    final explicitNodeId = args['nodeId'] is String
        ? (args['nodeId']! as String).trim()
        : '';

    // Cross-node merged convenience modes for listing/searching sessions.
    if (explicitNodeId.toLowerCase() == 'all') {
      if (toolName == 'polyglot_list_sessions') {
        return _listAllNodesSessions(args);
      }
      if (toolName == 'polyglot_search_sessions') {
        return _searchAllNodesSessions(args, callerSessionId: callerSessionId);
      }
    }

    // Explicit remote target node -> forward via Relay Hub `node.mcp.call`.
    if (explicitNodeId.isNotEmpty && explicitNodeId != kLocalPhoneNodeId) {
      return _forwardToRemoteNode(
        nodeId: explicitNodeId,
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId,
      );
    }

    // Smart auto-routing: when `nodeId` is omitted and the caller supplies a
    // sessionId that belongs to an online remote node (not present locally),
    // automatically forward to that remote node.
    if (explicitNodeId.isEmpty && _isSessionScopedTool(toolName)) {
      final targetSid = _extractSessionIdArg(args);
      if (targetSid != null && !_hasLocalSession(targetSid)) {
        final inferredNodeId = _inferRemoteNodeForSession(targetSid);
        if (inferredNodeId != null) {
          return _forwardToRemoteNode(
            nodeId: inferredNodeId,
            toolName: toolName,
            args: args,
            callerSessionId: callerSessionId,
          );
        }
      }
    }

    // Local phone execution.
    switch (toolName) {
      case 'polyglot_list_projects':
      case 'polyglot_list_folders':
        return _listLocalProjects();
      case 'polyglot_add_project':
      case 'polyglot_add_folder':
        return _addLocalProject(args);
      case 'polyglot_list_sessions':
        return _listLocalSessions(args);
      case 'polyglot_create_session':
        return _createLocalSession(args);
      case 'polyglot_update_session':
        return _updateLocalSession(args);
      case 'polyglot_delete_session':
        return _deleteLocalSession(args);
      case 'polyglot_read_session':
        return _readLocalSession(args);
      case 'polyglot_search_sessions':
        return _searchLocalSessions(args);
      case 'polyglot_read_session_diffs':
        return _readLocalSessionDiffs(args);
      case 'polyglot_send_to_session':
        return _sendToLocalSession(args, callerSessionId: callerSessionId);
      case 'polyglot_update_project':
      case 'polyglot_update_folder':
      case 'polyglot_remove_project':
      case 'polyglot_remove_folder':
      case 'polyglot_list_worktrees':
      case 'polyglot_create_worktree':
      case 'polyglot_branch_fanout':
      case 'polyglot_branch_return':
      case 'polyglot_branch_peek':
        return PdaMcpToolResult.error(
          HttpStatus.notImplemented,
          '"$toolName" is only available on Desktop Polyglot nodes. '
          'Call polyglot_list_nodes and pass a remote desktop nodeId.',
        );
      default:
        return null;
    }
  }

  static bool _isSessionScopedTool(String toolName) => const <String>{
    'polyglot_read_session',
    'polyglot_read_session_diffs',
    'polyglot_send_to_session',
    'polyglot_update_session',
    'polyglot_delete_session',
    'polyglot_branch_fanout',
    'polyglot_branch_return',
    'polyglot_branch_peek',
  }.contains(toolName);

  static String? _extractSessionIdArg(Map<String, Object?> args) {
    final raw = args['id'] ?? args['sessionId'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    return null;
  }

  bool _hasLocalSession(String sessionId) {
    if (delegate.localSessionRecords.containsKey(sessionId)) return true;
    final local = delegate.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == sessionId) return true;
      }
    }
    return delegate.mirrorFor(kLocalPhoneNodeId, sessionId) != null;
  }

  String? _inferRemoteNodeForSession(String sessionId) {
    final onlineRemoteNodes = <HubNodeInfo>[];
    for (final node in delegate.allNodes) {
      if (node.nodeId == kLocalPhoneNodeId) continue;
      if (node.online) onlineRemoteNodes.add(node);
      for (final s in node.sessions) {
        if (s.id == sessionId) return node.nodeId;
      }
    }
    // If the session wasn't in the truncated node.inventory preview (e.g. an
    // older desktop session) and exactly one remote node is online, target it.
    if (onlineRemoteNodes.length == 1 && delegate.isHubConnected) {
      return onlineRemoteNodes.first.nodeId;
    }
    return null;
  }

  Future<PdaMcpToolResult> _forwardToRemoteNode({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
    final rawChain = args['delegationChain'];
    final chain = rawChain is List
        ? rawChain.whereType<String>().toList(growable: false)
        : const <String>[];

    final result = await delegate.callRemoteMcpTool(
      nodeId: nodeId,
      toolName: toolName,
      args: forwardedArgs,
      callerSessionId: callerSessionId,
      delegationChain: chain,
    );

    if (result.isSuccess) return result;

    // Graceful fallback for headless remote `polyglot-acpd` nodes that do not
    // host Desktop's `PolyglotLocalApiService`.
    final errorMsg = (result.body['error'] as String?) ?? '';
    final fallbackEligible =
        errorMsg.contains('local_api_unavailable') ||
        errorMsg.contains('unknown_tool') ||
        errorMsg.contains('Local Polyglot API service is unavailable');

    if (fallbackEligible && toolName == 'polyglot_read_session') {
      final sid = _extractSessionIdArg(forwardedArgs);
      if (sid != null) {
        return _readRemoteSessionFallback(
          nodeId: nodeId,
          sessionId: sid,
          args: forwardedArgs,
        );
      }
    }
    if (fallbackEligible && toolName == 'polyglot_create_session') {
      try {
        final created = await delegate.createSession(
          nodeId: nodeId,
          agentId: forwardedArgs['agentId'] is String
              ? forwardedArgs['agentId']! as String
              : null,
          projectId: forwardedArgs['projectId'] is String
              ? forwardedArgs['projectId']! as String
              : null,
          workspacePath:
              (forwardedArgs['workspacePath'] ?? forwardedArgs['folderPath'])
                  is String
              ? (forwardedArgs['workspacePath'] ??
                    forwardedArgs['folderPath'])! as String
              : null,
          title: forwardedArgs['title'] is String
              ? forwardedArgs['title']! as String
              : null,
        );
        return PdaMcpToolResult.created(<String, Object?>{
          'ok': true,
          'nodeId': nodeId,
          'session': _serializeHubSession(created),
        });
      } catch (err) {
        return PdaMcpToolResult.error(HttpStatus.badGateway, err.toString());
      }
    }

    return result;
  }

  Future<PdaMcpToolResult> _readRemoteSessionFallback({
    required String nodeId,
    required String sessionId,
    required Map<String, Object?> args,
  }) async {
    final maxEntries = (args['maxEntries'] is num
            ? (args['maxEntries']! as num).toInt()
            : 80)
        .clamp(1, 200);
    final tailTurns = (args['tailTurns'] is num
            ? (args['tailTurns']! as num).toInt()
            : 12)
        .clamp(1, 100);
    final fromEntry = args['fromEntry'] is num
        ? (args['fromEntry']! as num).toInt()
        : null;
    final includeThoughts = args['includeThoughts'] == true;
    final includeToolOutput = args['includeToolOutput'] == true;
    final maxChars = (args['maxCharsPerEntry'] is num
            ? (args['maxCharsPerEntry']! as num).toInt()
            : 8000)
        .clamp(256, 32000);

    final mirror = delegate.mirrorFor(nodeId, sessionId);
    List<Map<String, Object?>> rawEntries = const <Map<String, Object?>>[];
    if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
    } else {
      final page = await delegate.fetchRemoteEntriesFallback(
        nodeId: nodeId,
        sessionId: sessionId,
        limit: maxEntries,
      );
      if (page != null && page.rawEntries.isNotEmpty) {
        rawEntries = page.rawEntries;
      } else if (page != null && page.entries.isNotEmpty) {
        rawEntries = page.entries
            .map(_mirrorEntryToRawMap)
            .toList(growable: false);
      }
    }

    HubRemoteSession? header = mirror?.header;
    if (header == null) {
      for (final node in delegate.allNodes) {
        if (node.nodeId != nodeId) continue;
        for (final s in node.sessions) {
          if (s.id == sessionId) {
            header = s;
            break;
          }
        }
      }
    }

    return _buildReadSessionPayload(
      nodeId: nodeId,
      sessionId: sessionId,
      header: header,
      rawEntries: rawEntries,
      plan: delegate.planFor(nodeId, sessionId),
      tailTurns: tailTurns,
      fromEntry: fromEntry,
      maxEntries: maxEntries,
      includeThoughts: includeThoughts,
      includeToolOutput: includeToolOutput,
      includePlan: args['includePlan'] is bool
          ? args['includePlan']! as bool
          : true,
      includeDiffs: args['includeDiffs'] == true,
      maxCharsPerEntry: maxChars,
    );
  }

  // ---------------------------------------------------------------------------
  // Local Tool Implementations
  // ---------------------------------------------------------------------------

  Map<String, Object?> _describeNodes() {
    final nodesList = <Map<String, Object?>>[];
    for (final node in delegate.allNodes) {
      final isLocal = node.nodeId == kLocalPhoneNodeId;
      nodesList.add(<String, Object?>{
        'nodeId': node.nodeId,
        'name': node.name,
        'platform': node.platform,
        'isLocal': isLocal,
        'online': node.online,
        'activeSessionCount': node.activeSessionCount,
        'runningSessionCount': node.runningSessionCount,
        'pendingApprovalCount': node.pendingApprovalCount,
        'projects': <Map<String, Object?>>[
          for (final proj in node.projects)
            <String, Object?>{
              'id': proj.id,
              'name': proj.displayName,
              'rootPath': proj.rootPath,
              'isGitRepo': proj.isGitRepo,
              'workspaces': <Map<String, Object?>>[
                for (final ws in proj.workspaces)
                  <String, Object?>{
                    'path': ws.path,
                    'kind': ws.kind,
                    'displayLabel': ws.displayLabel,
                    if (ws.branch != null) 'branch': ws.branch,
                  },
              ],
            },
        ],
        'sessions': <Map<String, Object?>>[
          for (final s in node.sessions)
            <String, Object?>{
              'id': s.id,
              'title': s.title,
              'status': s.status,
              'agentId': s.agentId,
              if (s.projectId != null) 'projectId': s.projectId,
              if (s.workspacePath.isNotEmpty) 'workspacePath': s.workspacePath,
              'entryCount': s.entryCount,
              if (s.updatedAt != null)
                'updatedAt': s.updatedAt!.toUtc().toIso8601String(),
            },
        ],
      });
    }
    return <String, Object?>{
      'ok': true,
      'connected': delegate.isHubConnected,
      'localNodeId': kLocalPhoneNodeId,
      'localDeviceName': delegate.localDeviceName,
      'nodes': nodesList,
    };
  }

  PdaMcpToolResult _listLocalProjects() {
    final local = delegate.localNode;
    final projects = <Map<String, Object?>>[];
    final seenPaths = <String>{};
    if (local != null) {
      for (final proj in local.projects) {
        seenPaths.add(proj.rootPath);
        projects.add(<String, Object?>{
          'id': proj.id,
          'name': proj.displayName,
          'rootPath': proj.rootPath,
          'isGitRepo': proj.isGitRepo,
          'workspaces': <Map<String, Object?>>[
            for (final ws in proj.workspaces)
              <String, Object?>{
                'path': ws.path,
                'kind': ws.kind,
                'displayLabel': ws.displayLabel,
                if (ws.branch != null) 'branch': ws.branch,
              },
          ],
        });
      }
    }
    final wsDir = delegate.localWorkspacesDir.trim();
    if (wsDir.isNotEmpty && !seenPaths.contains(wsDir)) {
      projects.add(<String, Object?>{
        'id': 'local-workspace',
        'name': p.basename(wsDir),
        'rootPath': wsDir,
        'isGitRepo': false,
        'workspaces': <Map<String, Object?>>[
          <String, Object?>{
            'path': wsDir,
            'kind': 'main',
            'displayLabel': p.basename(wsDir),
          },
        ],
      });
    }
    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'projects': projects,
    });
  }

  Future<PdaMcpToolResult> _addLocalProject(Map<String, Object?> args) async {
    final rawPath = args['rootPath'] ?? args['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "path".',
      );
    }
    final cleanPath = rawPath.trim();
    final dir = Directory(cleanPath);
    if (!dir.existsSync()) {
      if (args['createIfMissing'] == true) {
        try {
          dir.createSync(recursive: true);
        } catch (err) {
          return PdaMcpToolResult.error(
            HttpStatus.internalServerError,
            'Failed creating directory "$cleanPath": $err',
          );
        }
      } else {
        return PdaMcpToolResult.error(
          HttpStatus.notFound,
          'Directory does not exist: $cleanPath',
        );
      }
    }
    final name = args['name'] is String && (args['name']! as String).trim().isNotEmpty
        ? (args['name']! as String).trim()
        : null;
    try {
      await delegate.addLocalProject(rootPath: cleanPath, name: name);
      return PdaMcpToolResult.created(<String, Object?>{
        'ok': true,
        'nodeId': kLocalPhoneNodeId,
        'project': <String, Object?>{
          'name': name ?? p.basename(cleanPath),
          'rootPath': cleanPath,
        },
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  List<Map<String, Object?>> _collectLocalSessionMaps({
    String? projectId,
    String? workspacePath,
    bool? pinned,
  }) {
    final byId = <String, Map<String, Object?>>{};
    final records = delegate.localSessionRecords;
    for (final rec in records.values) {
      byId[rec.sessionId] = <String, Object?>{
        'id': rec.sessionId,
        'nodeId': kLocalPhoneNodeId,
        'title': rec.customTitle?.trim().isNotEmpty == true
            ? rec.customTitle!.trim()
            : (rec.title.trim().isNotEmpty ? rec.title.trim() : 'Local Session'),
        'agentId': rec.agentId,
        'status': 'idle',
        'pinned': rec.pinned,
        if (rec.projectId != null) 'projectId': rec.projectId,
        'workspacePath': rec.workspacePath,
        'entryCount': rec.entries.length,
        'updatedAt': rec.sortTimestamp().toIso8601String(),
      };
    }

    final local = delegate.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        final prev = byId[s.id];
        byId[s.id] = <String, Object?>{
          ...?prev,
          ..._serializeHubSession(s),
          'nodeId': kLocalPhoneNodeId,
          'pinned': prev?['pinned'] ?? false,
        };
      }
    }

    final list = byId.values.where((s) {
      if (projectId != null &&
          projectId.isNotEmpty &&
          s['projectId'] != projectId) {
        return false;
      }
      if (workspacePath != null &&
          workspacePath.isNotEmpty &&
          s['workspacePath'] != workspacePath) {
        return false;
      }
      if (pinned != null && (s['pinned'] == true) != pinned) {
        return false;
      }
      return true;
    }).toList();

    list.sort((a, b) {
      final ta = DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb = DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });
    return list;
  }

  PdaMcpToolResult _listLocalSessions(Map<String, Object?> args) {
    final projectId = args['projectId'] is String
        ? (args['projectId']! as String).trim()
        : null;
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    final workspacePath = rawWs is String ? rawWs.trim() : null;
    final pinned = args['pinned'] is bool ? args['pinned']! as bool : null;
    final limit = args['limit'] is num
        ? (args['limit']! as num).toInt().clamp(1, 200)
        : 50;

    final all = _collectLocalSessionMaps(
      projectId: projectId,
      workspacePath: workspacePath,
      pinned: pinned,
    );
    final truncated = all.take(limit).toList(growable: false);

    // Include a concise summary of paired remote nodes' recent sessions so
    // agents invoking `polyglot_list_sessions(limit: 5)` without `nodeId`
    // immediately discover remote desktop sessions too.
    final remoteNodesSummary = <Map<String, Object?>>[];
    for (final node in delegate.allNodes) {
      if (node.nodeId == kLocalPhoneNodeId || !node.online) continue;
      remoteNodesSummary.add(<String, Object?>{
        'nodeId': node.nodeId,
        'name': node.name,
        'platform': node.platform,
        'sessionCount': node.sessions.length,
        'recentSessions': node.sessions
            .take(5)
            .map(_serializeHubSession)
            .toList(growable: false),
      });
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'total': all.length,
      'sessions': truncated,
      if (remoteNodesSummary.isNotEmpty)
        'remoteNodesSummary': remoteNodesSummary,
    });
  }

  PdaMcpToolResult _listAllNodesSessions(Map<String, Object?> args) {
    final projectId = args['projectId'] is String
        ? (args['projectId']! as String).trim()
        : null;
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    final workspacePath = rawWs is String ? rawWs.trim() : null;
    final limit = args['limit'] is num
        ? (args['limit']! as num).toInt().clamp(1, 200)
        : 50;

    final combined = <Map<String, Object?>>[
      for (final s in _collectLocalSessionMaps(
        projectId: projectId,
        workspacePath: workspacePath,
      ))
        <String, Object?>{...s, 'nodeName': kLocalPhoneNodeName, 'isLocal': true},
    ];

    for (final node in delegate.allNodes) {
      if (node.nodeId == kLocalPhoneNodeId) continue;
      for (final s in node.sessions) {
        if (projectId != null &&
            projectId.isNotEmpty &&
            s.projectId != projectId) {
          continue;
        }
        if (workspacePath != null &&
            workspacePath.isNotEmpty &&
            s.workspacePath != workspacePath) {
          continue;
        }
        combined.add(<String, Object?>{
          ..._serializeHubSession(s),
          'nodeId': node.nodeId,
          'nodeName': node.name,
          'isLocal': false,
        });
      }
    }

    combined.sort((a, b) {
      final ta = DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb = DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': 'all',
      'total': combined.length,
      'sessions': combined.take(limit).toList(growable: false),
    });
  }

  Future<PdaMcpToolResult> _createLocalSession(Map<String, Object?> args) async {
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    final wsPath = rawWs is String && rawWs.trim().isNotEmpty
        ? rawWs.trim()
        : null;
    if (wsPath != null && args['createFolderIfMissing'] == true) {
      final dir = Directory(wsPath);
      if (!dir.existsSync()) {
        try {
          dir.createSync(recursive: true);
        } catch (err) {
          return PdaMcpToolResult.error(
            HttpStatus.internalServerError,
            'Failed creating workspace "$wsPath": $err',
          );
        }
      }
    }
    try {
      final created = await delegate.createSession(
        nodeId: kLocalPhoneNodeId,
        agentId: args['agentId'] is String ? args['agentId']! as String : null,
        projectId: args['projectId'] is String
            ? args['projectId']! as String
            : null,
        workspacePath: wsPath,
        title: args['title'] is String ? args['title']! as String : null,
        bypassPermissions: args['bypassPermissions'] == true,
      );
      return PdaMcpToolResult.created(<String, Object?>{
        'ok': true,
        'nodeId': kLocalPhoneNodeId,
        'session': _serializeHubSession(created),
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  Future<PdaMcpToolResult> _updateLocalSession(Map<String, Object?> args) async {
    final sessionId = _extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id".',
      );
    }
    if (!_hasLocalSession(sessionId)) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    try {
      await delegate.updateLocalSessionMetadata(
        sessionId: sessionId,
        title: args['title'] is String ? args['title']! as String : null,
        pinned: args['pinned'] is bool ? args['pinned']! as bool : null,
      );
      return PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'updated': true,
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  Future<PdaMcpToolResult> _deleteLocalSession(Map<String, Object?> args) async {
    final sessionId = _extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id".',
      );
    }
    if (!_hasLocalSession(sessionId)) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    try {
      await delegate.deleteLocalSession(sessionId);
      return const PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'deleted': true,
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  PdaMcpToolResult _readLocalSession(Map<String, Object?> args) {
    final sessionId = _extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    final record = delegate.localSessionRecords[sessionId];
    final mirror = delegate.mirrorFor(kLocalPhoneNodeId, sessionId);
    HubRemoteSession? header = mirror?.header;
    if (header == null && delegate.localNode != null) {
      for (final s in delegate.localNode!.sessions) {
        if (s.id == sessionId) {
          header = s;
          break;
        }
      }
    }
    if (record == null && mirror == null && header == null) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    // Prefer live mirror entries when populated (captures in-flight streaming);
    // fall back to persisted LocalSessionRecord entries when unsubscribed.
    final List<Map<String, Object?>> rawEntries;
    if (mirror != null &&
        mirror.entries.isNotEmpty &&
        (record == null || mirror.entries.length >= record.entries.length)) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
    } else if (record != null) {
      rawEntries = record.entries;
    } else {
      rawEntries = const <Map<String, Object?>>[];
    }

    final livePlan = delegate.planFor(kLocalPhoneNodeId, sessionId);
    final effectivePlan = livePlan.isNotEmpty
        ? livePlan
        : (record?.plan ?? const <Map<String, Object?>>[]);

    final effectiveHeader =
        header ??
        (record != null
            ? HubRemoteSession(
                id: record.sessionId,
                nodeId: kLocalPhoneNodeId,
                title: record.customTitle?.trim().isNotEmpty == true
                    ? record.customTitle!.trim()
                    : (record.title.trim().isNotEmpty
                          ? record.title.trim()
                          : 'Local Session'),
                agentId: record.agentId,
                status: 'idle',
                workspacePath: record.workspacePath,
                projectId: record.projectId,
                entryCount: rawEntries.length,
                updatedAt: record.sortTimestamp(),
              )
            : null);

    final tailTurns = (args['tailTurns'] is num
            ? (args['tailTurns']! as num).toInt()
            : 12)
        .clamp(1, 100);
    final fromEntry = args['fromEntry'] is num
        ? (args['fromEntry']! as num).toInt()
        : null;
    final maxEntries = (args['maxEntries'] is num
            ? (args['maxEntries']! as num).toInt()
            : 80)
        .clamp(1, 200);
    final maxChars = (args['maxCharsPerEntry'] is num
            ? (args['maxCharsPerEntry']! as num).toInt()
            : 8000)
        .clamp(256, 32000);

    return _buildReadSessionPayload(
      nodeId: kLocalPhoneNodeId,
      sessionId: sessionId,
      header: effectiveHeader,
      rawEntries: rawEntries,
      plan: effectivePlan,
      tailTurns: tailTurns,
      fromEntry: fromEntry,
      maxEntries: maxEntries,
      includeThoughts: args['includeThoughts'] == true,
      includeToolOutput: args['includeToolOutput'] == true,
      includePlan: args['includePlan'] is bool
          ? args['includePlan']! as bool
          : true,
      includeDiffs: args['includeDiffs'] == true,
      maxCharsPerEntry: maxChars,
    );
  }

  PdaMcpToolResult _buildReadSessionPayload({
    required String nodeId,
    required String sessionId,
    required HubRemoteSession? header,
    required List<Map<String, Object?>> rawEntries,
    required List<Map<String, Object?>> plan,
    required int tailTurns,
    required int? fromEntry,
    required int maxEntries,
    required bool includeThoughts,
    required bool includeToolOutput,
    required bool includePlan,
    required bool includeDiffs,
    required int maxCharsPerEntry,
  }) {
    final visibleEntries = rawEntries
        .where((e) => e['detached'] != true)
        .toList(growable: false);

    final turnIndices = List<int>.filled(visibleEntries.length, 0);
    final turnStartOffsets = <int>[];
    var currentTurn = 0;
    for (var i = 0; i < visibleEntries.length; i++) {
      final t = (visibleEntries[i]['type'] as String?) ?? '';
      if (t == 'user_prompt' || t == 'user_message' || t == 'user') {
        currentTurn++;
        turnStartOffsets.add(i);
      }
      turnIndices[i] = currentTurn;
    }

    int startIndex;
    if (fromEntry != null) {
      startIndex = fromEntry.clamp(0, visibleEntries.length);
    } else if (turnStartOffsets.length > tailTurns) {
      startIndex = turnStartOffsets[turnStartOffsets.length - tailTurns];
    } else {
      startIndex = 0;
    }

    final serialized = <Map<String, Object?>>[];
    var nextIndex = startIndex;
    for (var i = startIndex; i < visibleEntries.length; i++) {
      nextIndex = i + 1;
      final raw = visibleEntries[i];
      final type = (raw['type'] as String?) ?? '';
      if (!includeThoughts &&
          (type == 'thought' || type == 'agent_thought')) {
        continue;
      }
      if ((type == 'local_shell' || type == 'shell_command') &&
          raw['sharedWithAgent'] == false) {
        continue;
      }
      serialized.add(
        _serializeTranscriptEntry(
          raw,
          index: i,
          turnIndex: turnIndices[i],
          includeToolOutput: includeToolOutput,
          maxChars: maxCharsPerEntry,
        ),
      );
      if (serialized.length >= maxEntries) break;
    }

    final payload = <String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      'scope': 'mainline',
      'session': header != null
          ? _serializeHubSession(header)
          : <String, Object?>{'id': sessionId, 'nodeId': nodeId},
      'totalEntries': visibleEntries.length,
      'totalTurns': currentTurn,
      'returnedFromIndex': startIndex,
      'nextEntryIndex': nextIndex,
      'hasMore': nextIndex < visibleEntries.length,
      'entries': serialized,
    };

    if (includePlan) {
      payload['plan'] = plan;
    }
    if (includeDiffs) {
      payload['diffs'] = _extractDiffSummaries(
        visibleEntries,
        includeContent: false,
        maxChars: 6000,
      );
    }
    return PdaMcpToolResult.ok(payload);
  }

  PdaMcpToolResult _searchLocalSessions(Map<String, Object?> args) {
    final rawQuery = args['query'] ?? args['q'];
    if (rawQuery is! String || rawQuery.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "query".',
      );
    }
    final query = rawQuery.trim();
    final tokens = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final projectFilter = args['projectId'] is String &&
            (args['projectId']! as String).trim().isNotEmpty
        ? (args['projectId']! as String).trim()
        : null;
    final limit = (args['limit'] is num ? (args['limit']! as num).toInt() : 20)
        .clamp(1, 100);

    final hits = <Map<String, Object?>>[];
    final records = delegate.localSessionRecords.values.toList()
      ..sort((a, b) => b.sortTimestamp().compareTo(a.sortTimestamp()));

    for (final rec in records) {
      if (projectFilter != null && rec.projectId != projectFilter) continue;
      final title = rec.customTitle?.trim().isNotEmpty == true
          ? rec.customTitle!.trim()
          : rec.title.trim();

      var matchCount = 0;
      String? bestSnippet;
      String? matchedEntryId;

      if (_matchesAllTokens(title.toLowerCase(), tokens)) {
        matchCount++;
        bestSnippet = title;
      }

      for (final entry in rec.entries) {
        if (entry['detached'] == true) continue;
        final text = _extractEntrySearchableText(entry);
        if (text.isEmpty) continue;
        final lower = text.toLowerCase();
        if (_matchesAllTokens(lower, tokens)) {
          matchCount++;
          bestSnippet ??= _buildSnippet(text, tokens.first);
          matchedEntryId ??= entry['id'] as String?;
        }
      }

      if (matchCount > 0) {
        hits.add(<String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': rec.sessionId,
          'sessionTitle': title.isNotEmpty ? title : 'Local Session',
          if (rec.projectId != null) 'projectId': rec.projectId,
          'workspacePath': rec.workspacePath,
          'activeAgentId': rec.agentId,
          'entryId': ?matchedEntryId,
          'snippet': bestSnippet ?? '',
          'matchCount': matchCount,
          'updatedAt': rec.sortTimestamp().toIso8601String(),
        });
        if (hits.length >= limit) break;
      }
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'query': query,
      'projectId': ?projectFilter,
      'totalHits': hits.length,
      'hits': hits,
    });
  }

  Future<PdaMcpToolResult> _searchAllNodesSessions(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) async {
    final localResult = _searchLocalSessions(args);
    if (!localResult.isSuccess) return localResult;

    final query = ((args['query'] ?? args['q']) as String).trim();
    final limit = (args['limit'] is num ? (args['limit']! as num).toInt() : 20)
        .clamp(1, 100);
    final combinedHits = <Map<String, Object?>>[
      if (localResult.body['hits'] is List)
        ...(localResult.body['hits']! as List)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v))),
    ];

    final remoteNodes = delegate.allNodes
        .where((n) => n.nodeId != kLocalPhoneNodeId && n.online)
        .toList(growable: false);

    if (remoteNodes.isNotEmpty && delegate.isHubConnected) {
      final remoteArgs = Map<String, Object?>.of(args)..remove('nodeId');
      final remoteResults = await Future.wait(
        remoteNodes.map(
          (node) => delegate
              .callRemoteMcpTool(
                nodeId: node.nodeId,
                toolName: 'polyglot_search_sessions',
                args: remoteArgs,
                callerSessionId: callerSessionId,
              )
              .then((res) => (node: node, res: res))
              .catchError(
                (_) => (
                  node: node,
                  res: PdaMcpToolResult.error(
                    HttpStatus.badGateway,
                    'Remote search failed',
                  ),
                ),
              ),
        ),
      );
      for (final item in remoteResults) {
        if (!item.res.isSuccess) continue;
        final rawHits = item.res.body['hits'];
        if (rawHits is! List) continue;
        for (final h in rawHits) {
          if (h is Map<Object?, Object?>) {
            combinedHits.add(<String, Object?>{
              ...h.map((k, v) => MapEntry(k.toString(), v)),
              'nodeId': item.node.nodeId,
              'nodeName': item.node.name,
            });
          }
        }
      }
    }

    combinedHits.sort((a, b) {
      final ta = DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb = DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': 'all',
      'query': query,
      'totalHits': combinedHits.length,
      'hits': combinedHits.take(limit).toList(growable: false),
    });
  }

  PdaMcpToolResult _readLocalSessionDiffs(Map<String, Object?> args) {
    final sessionId = _extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    final record = delegate.localSessionRecords[sessionId];
    final mirror = delegate.mirrorFor(kLocalPhoneNodeId, sessionId);
    if (record == null && mirror == null) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    final rawEntries = (mirror != null && mirror.entries.isNotEmpty)
        ? mirror.entries.map(_mirrorEntryToRawMap).toList(growable: false)
        : (record?.entries ?? const <Map<String, Object?>>[]);
    final includeContent = args['includeContent'] == true;
    final maxChars = (args['maxCharsPerDiff'] is num
            ? (args['maxCharsPerDiff']! as num).toInt()
            : 6000)
        .clamp(256, 24000);
    final diffs = _extractDiffSummaries(
      rawEntries,
      includeContent: includeContent,
      maxChars: maxChars,
    );

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'sessionId': sessionId,
      'sessionTitle':
          mirror?.header?.title ?? record?.title ?? 'Local Session',
      'workspacePath':
          mirror?.header?.workspacePath ?? record?.workspacePath ?? '',
      'diffCount': diffs.length,
      'diffs': diffs,
    });
  }

  Future<PdaMcpToolResult> _sendToLocalSession(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) async {
    final rawPrompt = args['prompt'] ?? args['message'] ?? args['text'];
    if (rawPrompt is! String || rawPrompt.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required non-empty string argument "prompt".',
      );
    }
    final prompt = rawPrompt.trim();
    var targetSessionId = _extractSessionIdArg(args);

    if (targetSessionId != null &&
        callerSessionId != null &&
        targetSessionId == callerSessionId) {
      return PdaMcpToolResult.error(
        HttpStatus.conflict,
        'Self-dispatch blocked: cannot send a prompt to the calling session itself.',
      );
    }

    var createdNew = false;
    if (targetSessionId == null) {
      final rawWs = args['workspacePath'] ?? args['folderPath'];
      try {
        final created = await delegate.createSession(
          nodeId: kLocalPhoneNodeId,
          agentId: args['agentId'] is String ? args['agentId']! as String : null,
          projectId: args['projectId'] is String
              ? args['projectId']! as String
              : null,
          workspacePath: rawWs is String ? rawWs : null,
          title: args['title'] is String ? args['title']! as String : null,
        );
        targetSessionId = created.id;
        createdNew = true;
      } catch (err) {
        return PdaMcpToolResult.error(
          HttpStatus.internalServerError,
          'Failed creating target local session: $err',
        );
      }
    } else if (!_hasLocalSession(targetSessionId)) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Target session not found: $targetSessionId',
      );
    }

    try {
      await delegate.sendLocalPrompt(
        sessionId: targetSessionId,
        prompt: prompt,
      );
    } catch (err) {
      return PdaMcpToolResult.error(
        HttpStatus.internalServerError,
        'Failed dispatching prompt: $err',
      );
    }

    final waitForTurn = args['waitForTurn'] == true;
    String? reply;
    if (waitForTurn) {
      final timeoutSec = (args['timeoutSec'] is num
              ? (args['timeoutSec']! as num).toInt()
              : 120)
          .clamp(5, 600);
      reply = await delegate.waitForLocalTurnCompletion(
        sessionId: targetSessionId,
        timeout: Duration(seconds: timeoutSec),
      );
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'sessionId': targetSessionId,
      'created': createdNew,
      'dispatched': true,
      if (waitForTurn) 'completed': reply != null,
      'reply': ?reply,
    });
  }

  // ---------------------------------------------------------------------------
  // Serialization & Helper Utilities
  // ---------------------------------------------------------------------------

  static Map<String, Object?> _serializeHubSession(HubRemoteSession s) =>
      <String, Object?>{
        'id': s.id,
        'nodeId': s.nodeId,
        'title': s.title,
        'status': s.status,
        'agentId': s.agentId,
        if (s.projectId != null) 'projectId': s.projectId,
        if (s.workspacePath.isNotEmpty) 'workspacePath': s.workspacePath,
        'entryCount': s.entryCount,
        if (s.currentModelLabel != null)
          'currentModelLabel': s.currentModelLabel,
        if (s.updatedAt != null)
          'updatedAt': s.updatedAt!.toUtc().toIso8601String(),
      };

  static Map<String, Object?> _mirrorEntryToRawMap(
    HubRemoteTranscriptEntry e,
  ) => <String, Object?>{
    'id': e.id,
    'type': e.type,
    'text': e.text,
    if (e.title != null) 'title': e.title,
    if (e.kind != null) 'kind': e.kind,
    if (e.status != null) 'status': e.status,
    if (e.output != null) 'output': e.output,
    if (e.command != null) 'command': e.command,
    if (e.exitCode != null) 'exitCode': e.exitCode,
    'isStreaming': e.isStreaming,
    'isRunning': e.isRunning,
    'sharedWithAgent': e.sharedWithAgent,
    'timestamp': e.timestamp.toUtc().toIso8601String(),
  };

  static Map<String, Object?> _serializeTranscriptEntry(
    Map<String, Object?> raw, {
    required int index,
    required int turnIndex,
    required bool includeToolOutput,
    required int maxChars,
  }) {
    final type = (raw['type'] as String?) ?? 'unknown';
    final out = <String, Object?>{
      'index': index,
      'turnIndex': turnIndex,
      if (raw['id'] != null) 'id': raw['id'],
      'type': type,
      if (raw['timestamp'] != null) 'timestamp': raw['timestamp'],
    };

    if (type == 'tool_call') {
      if (raw['title'] != null) out['title'] = raw['title'];
      if (raw['kind'] != null) out['kind'] = raw['kind'];
      if (raw['status'] != null) out['status'] = raw['status'];
      if (includeToolOutput) {
        final rawOut = _extractToolOutputText(raw);
        if (rawOut.isNotEmpty) {
          final (text, truncated) = _truncate(rawOut, maxChars);
          out['output'] = text;
          if (truncated) out['truncated'] = true;
        }
      }
      return out;
    }

    if (type == 'local_shell' || type == 'shell_command') {
      if (raw['command'] != null) out['command'] = raw['command'];
      if (raw['exitCode'] != null) out['exitCode'] = raw['exitCode'];
      if (includeToolOutput) {
        final combined = (raw['output'] as String?) ??
            '${(raw['stdout'] as String?) ?? ''}${(raw['stderr'] as String?) ?? ''}';
        if (combined.isNotEmpty) {
          final (text, truncated) = _truncate(combined, maxChars);
          out['output'] = text;
          if (truncated) out['truncated'] = true;
        }
      }
      return out;
    }

    final rawText = (raw['text'] as String?) ?? (raw['content'] as String?) ?? '';
    final (text, truncated) = _truncate(rawText, maxChars);
    out['text'] = text;
    if (truncated) out['truncated'] = true;
    return out;
  }

  static String _extractToolOutputText(Map<String, Object?> raw) {
    final direct = raw['output'];
    if (direct is String && direct.isNotEmpty) return direct;
    final rawOutput = raw['rawOutput'];
    if (rawOutput is String && rawOutput.isNotEmpty) return rawOutput;
    if (rawOutput is Map) {
      return jsonEncode(rawOutput);
    }
    final content = raw['content'];
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is Map) {
          final text = item['text'];
          if (text is String && text.isNotEmpty) parts.add(text);
        }
      }
      return parts.join('\n');
    }
    return '';
  }

  static String _extractEntrySearchableText(Map<String, Object?> raw) {
    final buf = StringBuffer();
    for (final key in const <String>[
      'text',
      'title',
      'command',
      'output',
      'stdout',
      'stderr',
    ]) {
      final v = raw[key];
      if (v is String && v.isNotEmpty) {
        if (buf.isNotEmpty) buf.write(' ');
        buf.write(v);
      }
    }
    return buf.toString();
  }

  static List<Map<String, Object?>> _extractDiffSummaries(
    List<Map<String, Object?>> entries, {
    required bool includeContent,
    required int maxChars,
  }) {
    final diffs = <Map<String, Object?>>[];
    var seq = 0;
    for (final entry in entries) {
      final content = entry['content'];
      if (content is! List) continue;
      for (final item in content) {
        if (item is! Map) continue;
        if (item['type'] != 'diff') continue;
        final path = (item['path'] as String?) ?? '';
        final oldText = item['oldText'] as String?;
        final newText = (item['newText'] as String?) ?? '';
        final map = <String, Object?>{
          'id': 'diff_${++seq}',
          if (entry['id'] != null) 'toolCallId': entry['id'],
          'path': path,
          'displayPath': path.isNotEmpty ? p.basename(path) : '',
          'status': oldText == null ? 'added' : 'modified',
        };
        if (includeContent) {
          final (oldT, oldTrunc) = _truncate(oldText ?? '', maxChars);
          final (newT, newTrunc) = _truncate(newText, maxChars);
          map['oldText'] = oldText == null ? null : oldT;
          map['newText'] = newT;
          if (oldTrunc || newTrunc) map['truncated'] = true;
        }
        diffs.add(map);
      }
    }
    return diffs;
  }

  static bool _matchesAllTokens(String haystackLower, List<String> tokens) {
    for (final token in tokens) {
      if (!haystackLower.contains(token)) return false;
    }
    return true;
  }

  static String _buildSnippet(String text, String firstTokenLower) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final idx = clean.toLowerCase().indexOf(firstTokenLower);
    if (idx < 0 || clean.length <= 160) {
      return clean.length <= 160 ? clean : '${clean.substring(0, 159)}…';
    }
    final start = (idx - 50).clamp(0, clean.length);
    final end = (start + 160).clamp(start, clean.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < clean.length ? '…' : '';
    return '$prefix${clean.substring(start, end)}$suffix';
  }

  static (String, bool) _truncate(String input, int maxChars) {
    if (input.length <= maxChars) return (input, false);
    return ('${input.substring(0, maxChars)}\n…[truncated]', true);
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  Future<void> _writeJson(
    HttpResponse response,
    Map<String, Object?> payload, {
    int statusCode = HttpStatus.ok,
  }) async {
    final encoded = utf8.encode(jsonEncode(payload));
    response
      ..statusCode = statusCode
      ..headers.contentType = ContentType.json
      ..headers.contentLength = encoded.length
      ..add(encoded);
    await response.close();
  }

  /// Shuts down the loopback HTTP server cleanly.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  // ---------------------------------------------------------------------------
  // MCP Tool Schemas (aligned 1:1 with Desktop PolyglotLocalApiServer & Plan)
  // ---------------------------------------------------------------------------

  static const Map<String, Object?> _planToolDefinition = <String, Object?>{
    'name': planToolName,
    'description':
        'Update the user-visible Polyglot execution plan checklist for the '
        'current task. Always pass the full ordered list of steps with their '
        'current status.',
    'annotations': <String, Object?>{
      'readOnlyHint': true,
      'destructiveHint': false,
      'idempotentHint': true,
      'openWorldHint': false,
    },
    'inputSchema': <String, Object?>{
      'type': 'object',
      'additionalProperties': false,
      'properties': <String, Object?>{
        'steps': <String, Object?>{
          'type': 'array',
          'description':
              'Full ordered list of steps (typically 3 to 10 concise imperative items).',
          'items': <String, Object?>{
            'type': 'object',
            'additionalProperties': false,
            'properties': <String, Object?>{
              'title': <String, Object?>{
                'type': 'string',
                'description': 'Concise imperative step title (2-8 words).',
              },
              'status': <String, Object?>{
                'type': 'string',
                'enum': <String>[
                  'pending',
                  'in_progress',
                  'completed',
                  'skipped',
                  'failed',
                ],
              },
            },
            'required': <String>['title', 'status'],
          },
        },
      },
      'required': <String>['steps'],
    },
  };

  static final List<Map<String, Object?>> _appToolDefinitions =
      _buildAppToolDefinitions();

  static List<Map<String, Object?>> _buildAppToolDefinitions() {
    const nodeIdSchema = <String, Object?>{
      'type': 'string',
      'description':
          'Optional Polyglot node ID (from polyglot_list_nodes). Omit or pass "android-local" for this phone; pass a remote desktop nodeId to execute on that desktop over the Relay Hub (or "all" on list/search sessions).',
    };
    final out = <Map<String, Object?>>[
      const <String, Object?>{
        'name': 'polyglot_list_nodes',
        'description':
            'List this phone ("android-local") and all online remote Polyglot desktop/cloud nodes connected to the Relay Hub along with their platform, projects, and sessions. Use any returned nodeId with other polyglot_* tools to inspect sessions, read diffs, or dispatch tasks across devices.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{},
        },
      },
    ];
    for (final raw in _baseAppToolDefinitions) {
      final copy = Map<String, Object?>.of(raw);
      final schema = Map<String, Object?>.of(
        raw['inputSchema']! as Map<String, Object?>,
      );
      final props = Map<String, Object?>.of(
        (schema['properties'] as Map<String, Object?>?) ??
            const <String, Object?>{},
      );
      props['nodeId'] = nodeIdSchema;
      schema['properties'] = props;
      copy['inputSchema'] = schema;
      out.add(copy);
    }
    return List<Map<String, Object?>>.unmodifiable(out);
  }

  static const List<Map<String, Object?>> _baseAppToolDefinitions =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': 'polyglot_list_projects',
          'description':
              'List registered projects and workspaces on this phone or on a remote desktop node (when nodeId is set).',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'refresh': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true on a remote desktop, re-run git worktree discovery before returning.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_add_project',
          'description':
              'Register a directory as a Project locally or on a remote desktop node.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['path'],
            'properties': <String, Object?>{
              'path': <String, Object?>{
                'type': 'string',
                'description': 'Absolute directory path.',
              },
              'name': <String, Object?>{
                'type': 'string',
                'description': 'Optional display name.',
              },
              'createIfMissing': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Create the directory on disk if it does not already exist.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_update_project',
          'description':
              'Rename or pin/unpin a registered project on a remote desktop node.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string'},
              'name': <String, Object?>{'type': 'string'},
              'pinned': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_remove_project',
          'description':
              'Remove a project from a remote desktop node\'s sidebar without deleting files.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_list_worktrees',
          'description':
              'List Git worktrees and linked workspaces for a project on a remote desktop node.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['projectId'],
            'properties': <String, Object?>{
              'projectId': <String, Object?>{'type': 'string'},
              'refresh': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_create_worktree',
          'description':
              'Create a Git worktree (or linked folder) on a remote desktop node.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['projectId'],
            'properties': <String, Object?>{
              'projectId': <String, Object?>{'type': 'string'},
              'branch': <String, Object?>{'type': 'string'},
              'path': <String, Object?>{'type': 'string'},
              'baseRef': <String, Object?>{'type': 'string'},
              'createBranch': <String, Object?>{'type': 'boolean'},
              'selectActive': <String, Object?>{'type': 'boolean'},
              'kind': <String, Object?>{'type': 'string'},
              'createIfMissing': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_list_sessions',
          'description':
              'List Polyglot sessions on this phone (plus a summary of paired remote desktop sessions), on a specific remote nodeId, or across all nodes with nodeId="all".',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'projectId': <String, Object?>{
                'type': 'string',
                'description': 'Optional project ID filter.',
              },
              'workspacePath': <String, Object?>{
                'type': 'string',
                'description': 'Optional workspace path filter.',
              },
              'pinned': <String, Object?>{
                'type': 'boolean',
                'description': 'Optional pinned status filter.',
              },
              'limit': <String, Object?>{
                'type': 'integer',
                'description': 'Maximum number of sessions to return.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_create_session',
          'description':
              'Create a new Polyglot session on this phone or on a remote desktop node (via nodeId).',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'projectId': <String, Object?>{'type': 'string'},
              'workspacePath': <String, Object?>{'type': 'string'},
              'agentId': <String, Object?>{'type': 'string'},
              'title': <String, Object?>{'type': 'string'},
              'bypassPermissions': <String, Object?>{'type': 'boolean'},
              'select': <String, Object?>{'type': 'boolean'},
              'createFolderIfMissing': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_update_session',
          'description':
              'Update a session\'s title or pinned status locally or on a remote desktop node.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string'},
              'title': <String, Object?>{'type': 'string'},
              'pinned': <String, Object?>{'type': 'boolean'},
              'workspacePath': <String, Object?>{'type': 'string'},
              'select': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_delete_session',
          'description':
              'Delete a Polyglot session by ID locally or on a remote desktop node.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': true,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_read_session',
          'description':
              'Read bounded transcript entries, active plan, and optional diff summaries from any local phone session OR remote desktop session by ID (auto-routes to the owning remote node if nodeId is omitted).',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Target Polyglot session ID.',
              },
              'tailTurns': <String, Object?>{
                'type': 'integer',
                'description':
                    'Return the last N turns (default 12, max 100; ignored when fromEntry is set).',
              },
              'fromEntry': <String, Object?>{
                'type': 'integer',
                'description': 'Optional 0-based transcript entry offset.',
              },
              'maxEntries': <String, Object?>{
                'type': 'integer',
                'description': 'Maximum entries to return (default 80, max 200).',
              },
              'includeThoughts': <String, Object?>{
                'type': 'boolean',
                'description': 'Include agent reasoning blocks (default false).',
              },
              'includeToolOutput': <String, Object?>{
                'type': 'boolean',
                'description': 'Include truncated tool outputs (default false).',
              },
              'includePlan': <String, Object?>{
                'type': 'boolean',
                'description': 'Include current task plan (default true).',
              },
              'includeDiffs': <String, Object?>{
                'type': 'boolean',
                'description': 'Include modified file diff summaries (default false).',
              },
              'maxCharsPerEntry': <String, Object?>{
                'type': 'integer',
                'description': 'Character cap per entry (default 8000, max 32000).',
              },
              'scope': <String, Object?>{
                'type': 'string',
                'enum': <String>['mainline', 'branch', 'all_active'],
              },
              'branchId': <String, Object?>{'type': 'string'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_search_sessions',
          'description':
              'Search sessions (titles and transcripts) locally on this phone, on a remote desktop node (via nodeId, using SQLite FTS5), or across all online nodes (nodeId="all").',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['query'],
            'properties': <String, Object?>{
              'query': <String, Object?>{
                'type': 'string',
                'description': 'Search keywords or phrase.',
              },
              'projectId': <String, Object?>{'type': 'string'},
              'limit': <String, Object?>{
                'type': 'integer',
                'description': 'Maximum matching sessions (default 20, max 100).',
              },
              'scope': <String, Object?>{
                'type': 'string',
                'enum': <String>['mainline', 'branch', 'all_active'],
              },
              'branchId': <String, Object?>{'type': 'string'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_read_session_diffs',
          'description':
              'Read structured file edits/diffs produced in a local or remote Polyglot session.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{'type': 'string'},
              'includeContent': <String, Object?>{'type': 'boolean'},
              'maxCharsPerDiff': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_send_to_session',
          'description':
              'Send a prompt to another local or remote Polyglot session (or create a new sibling session and dispatch to it).',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['prompt'],
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{
                'type': 'string',
                'description':
                    'Target session ID (omit to create a new sibling session).',
              },
              'projectId': <String, Object?>{'type': 'string'},
              'workspacePath': <String, Object?>{'type': 'string'},
              'agentId': <String, Object?>{'type': 'string'},
              'title': <String, Object?>{'type': 'string'},
              'prompt': <String, Object?>{
                'type': 'string',
                'description': 'Prompt text to dispatch.',
              },
              'waitForTurn': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Wait for target turn completion and return the reply (default false).',
              },
              'timeoutSec': <String, Object?>{
                'type': 'integer',
                'description': 'Max seconds to wait (default 120, range 5..600).',
              },
              'queueIfBusy': <String, Object?>{'type': 'boolean'},
              'select': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_branch_fanout',
          'description':
              'Fan out a prompt to parallel side branches on a remote desktop Polyglot session.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': true,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['prompt', 'targets'],
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{'type': 'string'},
              'prompt': <String, Object?>{'type': 'string'},
              'targets': <String, Object?>{'type': 'array', 'items': <String, Object?>{}},
              'anchorEntryId': <String, Object?>{'type': 'string'},
              'autoLand': <String, Object?>{'type': 'boolean'},
              'returnPolicy': <String, Object?>{
                'type': 'string',
                'enum': <String>['direct', 'manual', 'agent_decided'],
              },
              'waitForCompletion': <String, Object?>{'type': 'boolean'},
              'timeoutSec': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_branch_return',
          'description':
              'Land a side branch back onto canonical mainline on a remote desktop session.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{'type': 'string'},
              'branchId': <String, Object?>{'type': 'string'},
              'summary': <String, Object?>{'type': 'string'},
              'disposeUpstream': <String, Object?>{'type': 'boolean'},
              'switchAdopted': <String, Object?>{'type': 'boolean'},
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_branch_peek',
          'description':
              'Peek mainline delta or sibling branch summaries on a remote desktop session.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{'type': 'string'},
              'branchId': <String, Object?>{'type': 'string'},
              'sinceEntryId': <String, Object?>{'type': 'string'},
              'includeSiblingSummaries': <String, Object?>{'type': 'boolean'},
              'readBranchId': <String, Object?>{'type': 'string'},
            },
          },
        },
      ];

  // ---------------------------------------------------------------------------
  // polyglot_phone_use JSON-RPC Dispatch (`/pu`)
  // ---------------------------------------------------------------------------

  Future<Map<String, Object?>> _dispatchPhoneUseRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
  }) async {
    switch (method) {
      case 'initialize':
        final requestedVersion = params['protocolVersion'];
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : '2025-06-18',
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': phoneUseServerName,
              'version': delegate.appVersion,
            },
          },
        };

      case 'ping':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        };

      case 'tools/list':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{
            'tools': _phoneUseToolDefinitions,
          },
        };

      case 'tools/call':
        final pu = phoneUseService;
        if (pu == null) {
          return <String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'result': const <String, Object?>{
              'isError': true,
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'text',
                  'text': '{"ok":false,"error":"Phone Use service is unavailable."}',
                },
              ],
            },
          };
        }
        final name = (params['name'] as String?)?.trim() ?? '';
        final args = params['arguments'] is Map<Object?, Object?>
            ? (params['arguments']! as Map<Object?, Object?>)
                  .cast<String, Object?>()
            : const <String, Object?>{};
        final sw = Stopwatch()..start();
        final payload = await _executePhoneUseTool(pu, name, args);
        sw.stop();
        final isError = payload['ok'] == false;
        if (isError) {
          PdaDiagnosticsLog.instance.warn(
            'pu',
            'MCP $name returned error (${sw.elapsedMilliseconds}ms): ${payload['error'] ?? 'unknown'}',
          );
        }

        final imageBase64 = payload[PhoneUseService.imageBase64Key] as String?;
        final imageMimeType =
            payload[PhoneUseService.imageMimeTypeKey] as String? ??
            'image/jpeg';
        final textPayload = Map<String, Object?>.of(payload)
          ..remove(PhoneUseService.imageBase64Key)
          ..remove(PhoneUseService.imageMimeTypeKey);

        final content = <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': jsonEncode(textPayload)},
          if (imageBase64 != null && imageBase64.isNotEmpty)
            <String, Object?>{
              'type': 'image',
              'data': imageBase64,
              'mimeType': imageMimeType,
            },
        ];

        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'isError': isError, 'content': content},
        };

      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  Future<Map<String, Object?>> _executePhoneUseTool(
    PhoneUseService pu,
    String toolName,
    Map<String, Object?> args, {
    bool forceInlineImage = false,
  }) async {
    int? asInt(String key) {
      final v = args[key];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v.trim());
      return null;
    }

    String? asString(String key) {
      final v = args[key];
      if (v is String) {
        final t = v.trim();
        return t.isEmpty ? null : t;
      }
      return null;
    }

    bool? asBool(String key) {
      final v = args[key];
      if (v is bool) return v;
      return null;
    }

    double? asDouble(String key) {
      final v = args[key];
      if (v is double) return v;
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v.trim());
      return null;
    }

    final inlineImage = forceInlineImage ? true : asBool('inlineImage');
    final returnScreenshot = asBool('returnScreenshot') ?? false;
    final screenshotMaxWidth = asInt('screenshotMaxWidth') ?? 720;
    final screenshotQuality = asInt('screenshotQuality') ?? 75;

    switch (toolName) {
      case 'pu_batch':
        final rawSteps = args['steps'];
        final steps = <Map<String, Object?>>[];
        if (rawSteps is List) {
          for (final item in rawSteps) {
            if (item is Map<Object?, Object?>) {
              steps.add(
                item.map((k, v) => MapEntry(k.toString(), v)),
              );
            }
          }
        }
        return pu.mcpBatch(
          steps: steps,
          stepDelayMs:
              asInt('stepDelayMs') ?? PhoneUseService.defaultBatchStepDelayMs,
          stopOnError: asBool('stopOnError') ?? true,
          stopOnWindowChange: asBool('stopOnWindowChange') ?? true,
          returnUiTree: asBool('returnUiTree') ?? true,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_status':
        return pu.mcpStatus();
      case 'pu_ui_tree':
        return pu.mcpInspectUiTree(
          maxNodes: asInt('maxNodes') ?? 160,
          maxDepth: asInt('maxDepth') ?? 18,
        );
      case 'pu_screenshot':
        return pu.mcpScreenshot(
          maxWidth: asInt('maxWidth') ?? 720,
          quality: asInt('quality') ?? 75,
          inlineImage: inlineImage,
        );
      case 'pu_click':
        return pu.mcpClick(
          elementId: asString('elementId'),
          viewId: asString('viewId'),
          text: asString('text'),
          desc: asString('desc'),
          contains: asString('contains'),
          index: asInt('index') ?? 0,
          x: asInt('x'),
          y: asInt('y'),
          normX: asDouble('normX'),
          normY: asDouble('normY'),
          longPress: args['longPress'] == true,
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_swipe':
        return pu.mcpSwipe(
          fromX: asInt('fromX'),
          fromY: asInt('fromY'),
          toX: asInt('toX'),
          toY: asInt('toY'),
          direction: asString('direction'),
          durationMs: asInt('durationMs') ?? 320,
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_type':
        final text = args['text'] is String ? args['text']! as String : '';
        return pu.mcpTypeText(
          text: text,
          elementId: asString('elementId'),
          viewId: asString('viewId'),
          targetText: asString('targetText'),
          desc: asString('desc'),
          contains: asString('contains'),
          index: asInt('index') ?? 0,
          clearFirst: args['clearFirst'] == true,
          submit: args['submit'] == true,
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_key':
        return pu.mcpKey(
          asString('action') ?? '',
          returnUiTree: asBool('returnUiTree') ?? false,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitForPackage: asString('waitForPackage'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      case 'pu_list_apps':
        return pu.mcpListApps(
          query: asString('query'),
          limit: asInt('limit') ?? 60,
        );
      case 'pu_open_app':
        return pu.mcpOpenApp(
          packageName: asString('packageName'),
          appName: asString('appName'),
          returnUiTree: asBool('returnUiTree') ?? true,
          returnScreenshot: returnScreenshot,
          screenshotMaxWidth: screenshotMaxWidth,
          screenshotQuality: screenshotQuality,
          inlineImage: inlineImage,
          settleMs: asInt('settleMs'),
          waitTimeoutMs:
              asInt('waitTimeoutMs') ?? PhoneUseService.defaultWaitTimeoutMs,
          maxNodes: asInt('maxNodes') ?? 160,
        );
      default:
        return <String, Object?>{
          'ok': false,
          'error': 'Unknown Phone Use tool: $toolName',
        };
    }
  }

  static const List<Map<String, Object?>> _phoneUseToolDefinitions =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': 'pu_batch',
          'description':
              'Execute an ordered sequence of 1..20 Android UI actions in one round trip (click, type, swipe, key, open_app, wait) with default 100ms step delay, Kill-Switch & unexpected window-change protection, and automatic post-settle uiTree. Prefer live selectors (viewId/text/desc/contains) over numeric elementId inside multi-step batches.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['steps'],
            'properties': <String, Object?>{
              'steps': <String, Object?>{
                'type': 'array',
                'minItems': 1,
                'maxItems': 20,
                'description': 'Ordered list of actions to run sequentially.',
                'items': <String, Object?>{
                  'type': 'object',
                  'required': <String>['op'],
                  'properties': <String, Object?>{
                    'op': <String, Object?>{
                      'type': 'string',
                      'enum': <String>[
                        'click',
                        'type',
                        'swipe',
                        'key',
                        'open_app',
                        'wait',
                      ],
                    },
                    'elementId': <String, Object?>{'type': 'string'},
                    'viewId': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Android resource viewId (full or short suffix, e.g. "digit_4").',
                    },
                    'text': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Exact element text for click, or text to enter for type.',
                    },
                    'targetText': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Exact text/hint selector for finding the input box in type steps.',
                    },
                    'desc': <String, Object?>{
                      'type': 'string',
                      'description': 'Exact contentDescription selector.',
                    },
                    'contains': <String, Object?>{
                      'type': 'string',
                      'description':
                          'Case-insensitive substring match against text or contentDescription.',
                    },
                    'index': <String, Object?>{
                      'type': 'integer',
                      'description': '0-based match index when selector matches multiple nodes.',
                    },
                    'x': <String, Object?>{'type': 'integer'},
                    'y': <String, Object?>{'type': 'integer'},
                    'normX': <String, Object?>{
                      'type': 'number',
                      'description':
                          'Normalized horizontal screen position 0.0..1.0 (resolution-independent).',
                    },
                    'normY': <String, Object?>{
                      'type': 'number',
                      'description':
                          'Normalized vertical screen position 0.0..1.0 (resolution-independent).',
                    },
                    'longPress': <String, Object?>{'type': 'boolean'},
                    'clearFirst': <String, Object?>{'type': 'boolean'},
                    'submit': <String, Object?>{
                      'type': 'boolean',
                      'description':
                          'Press IME Enter/Search/Send after typing (Android 11+).',
                    },
                    'direction': <String, Object?>{
                      'type': 'string',
                      'enum': <String>['up', 'down', 'left', 'right'],
                    },
                    'fromX': <String, Object?>{'type': 'integer'},
                    'fromY': <String, Object?>{'type': 'integer'},
                    'toX': <String, Object?>{'type': 'integer'},
                    'toY': <String, Object?>{'type': 'integer'},
                    'durationMs': <String, Object?>{'type': 'integer'},
                    'action': <String, Object?>{
                      'type': 'string',
                      'enum': <String>[
                        'back',
                        'home',
                        'recents',
                        'notifications',
                        'quick_settings',
                      ],
                    },
                    'packageName': <String, Object?>{'type': 'string'},
                    'appName': <String, Object?>{'type': 'string'},
                    'ms': <String, Object?>{
                      'type': 'integer',
                      'description': 'Sleep duration in milliseconds for wait op (0..5000).',
                    },
                    'waitForPackage': <String, Object?>{
                      'type': 'string',
                      'description': 'Event-driven wait until this package becomes foreground.',
                    },
                    'settleMs': <String, Object?>{'type': 'integer'},
                    'waitTimeoutMs': <String, Object?>{'type': 'integer'},
                    'delayAfterMs': <String, Object?>{'type': 'integer'},
                  },
                },
              },
              'stepDelayMs': <String, Object?>{
                'type': 'integer',
                'description': 'Default delay between consecutive steps in ms (default 100, range 0..2000).',
              },
              'stopOnError': <String, Object?>{
                'type': 'boolean',
                'description': 'Halt remaining steps on first step error (default true).',
              },
              'stopOnWindowChange': <String, Object?>{
                'type': 'boolean',
                'description': 'Halt if foreground app changes unexpectedly mid-batch (default true).',
              },
              'returnUiTree': <String, Object?>{
                'type': 'boolean',
                'description': 'Attach post-settle uiTree to the batch response (default true).',
              },
              'returnScreenshot': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Capture a post-settle screenshot and save it to a rotating cache file (returns screenshotPath for fast read_file without an extra pu_screenshot turn).',
              },
              'screenshotMaxWidth': <String, Object?>{
                'type': 'integer',
                'description': 'Max width for returnScreenshot (default 720, range 240..1440).',
              },
              'screenshotQuality': <String, Object?>{
                'type': 'integer',
                'description': 'JPEG quality for returnScreenshot (default 75, range 35..95).',
              },
              'inlineImage': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Force including/omitting an inline MCP image block when returnScreenshot is true (defaults to omitting base64 when screenshotPath is written locally).',
              },
              'settleMs': <String, Object?>{
                'type': 'integer',
                'description': 'Post-batch settle wait before reading uiTree/screenshot (default 300ms).',
              },
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_status',
          'description':
              'Check Android Phone Use readiness, AccessibilityService status, screenOn/deviceLocked state, screen dimensions, foreground app package, and Kill-Switch state.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{},
          },
        },
        <String, Object?>{
          'name': 'pu_ui_tree',
          'description':
              'Inspect the active Android window accessibility tree with compact element IDs (e1, e2...), viewId, text, content descriptions, bounds, and center coordinates.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'maxNodes': <String, Object?>{
                'type': 'integer',
                'description': 'Max meaningful nodes to return (default 160, range 10..400).',
              },
              'maxDepth': <String, Object?>{
                'type': 'integer',
                'description': 'Max tree depth to traverse (default 18, range 2..32).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'pu_screenshot',
          'description':
              'Capture a compressed screenshot of the Android display via AccessibilityService (Android 11+, FLAG_SECURE protected). Also saves to a rotating cache file and returns screenshotPath for direct read_file inspection. Tip: for visual loops after actions, pass returnScreenshot:true on pu_batch/pu_click/pu_swipe/pu_type to save a round trip.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'maxWidth': <String, Object?>{
                'type': 'integer',
                'description': 'Max scaled width in pixels (default 720, range 240..1440).',
              },
              'quality': <String, Object?>{
                'type': 'integer',
                'description': 'JPEG compression quality (default 75, range 35..95).',
              },
              'inlineImage': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Include native MCP image block alongside screenshotPath (default true; pass false to return only screenshotPath metadata).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'pu_click',
          'description':
              'Tap or long-press a UI element by live selector (viewId/text/desc/contains), elementId from pu_ui_tree, normalized coordinates normX/normY (0.0..1.0), or explicit physical screen coordinates (x, y). Optionally wait/settle and return the updated uiTree.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'elementId': <String, Object?>{
                'type': 'string',
                'description': 'Element ID from the latest pu_ui_tree call (e.g. "e4").',
              },
              'viewId': <String, Object?>{
                'type': 'string',
                'description': 'Live Android resource ID selector (full or short suffix, e.g. "digit_4").',
              },
              'text': <String, Object?>{
                'type': 'string',
                'description': 'Live exact text match selector (drift-resistant).',
              },
              'desc': <String, Object?>{
                'type': 'string',
                'description': 'Live exact contentDescription selector.',
              },
              'contains': <String, Object?>{
                'type': 'string',
                'description': 'Live case-insensitive substring match against text or desc.',
              },
              'index': <String, Object?>{
                'type': 'integer',
                'description': '0-based match index when selector matches multiple nodes (default 0).',
              },
              'x': <String, Object?>{'type': 'integer'},
              'y': <String, Object?>{'type': 'integer'},
              'normX': <String, Object?>{
                'type': 'number',
                'description':
                    'Normalized horizontal coordinate 0.0..1.0 (recommended when clicking from pu_screenshot).',
              },
              'normY': <String, Object?>{
                'type': 'number',
                'description':
                    'Normalized vertical coordinate 0.0..1.0 (recommended when clicking from pu_screenshot).',
              },
              'longPress': <String, Object?>{
                'type': 'boolean',
                'description': 'Hold for 650ms instead of a short tap (default false).',
              },
              'returnUiTree': <String, Object?>{
                'type': 'boolean',
                'description': 'Settle briefly and attach refreshed uiTree (default false).',
              },
              'returnScreenshot': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Settle briefly and capture a post-action screenshot to screenshotPath (default false).',
              },
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{
                'type': 'integer',
                'description': 'Settle delay in ms before reading uiTree/screenshot (default 300ms).',
              },
              'waitForPackage': <String, Object?>{
                'type': 'string',
                'description': 'Event-driven wait for a target package before reading uiTree.',
              },
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_swipe',
          'description':
              'Swipe/scroll the Android screen either by named direction (up|down|left|right) or explicit pixel coordinates. Optionally settle and attach refreshed uiTree.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'direction': <String, Object?>{
                'type': 'string',
                'enum': <String>['up', 'down', 'left', 'right'],
                'description': 'Convenience swipe direction (up scrolls down a feed).',
              },
              'fromX': <String, Object?>{'type': 'integer'},
              'fromY': <String, Object?>{'type': 'integer'},
              'toX': <String, Object?>{'type': 'integer'},
              'toY': <String, Object?>{'type': 'integer'},
              'durationMs': <String, Object?>{
                'type': 'integer',
                'description': 'Gesture duration in milliseconds (default 320, range 60..2000).',
              },
              'returnUiTree': <String, Object?>{'type': 'boolean'},
              'returnScreenshot': <String, Object?>{'type': 'boolean'},
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{'type': 'integer'},
              'waitForPackage': <String, Object?>{'type': 'string'},
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_type',
          'description':
              'Enter Unicode/ASCII text using a 3-tier input chain: (1) Accessibility ACTION_SET_TEXT with refresh verification, (2) Android 13+ AccessibilityService direct IME commitText (works even in empty-UI-tree apps like WeChat once the input box is focused), (3) Android ClipboardManager paste/staging fallback. Supports live selectors, optional submit, returnUiTree, and returnScreenshot.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['text'],
            'properties': <String, Object?>{
              'text': <String, Object?>{'type': 'string'},
              'elementId': <String, Object?>{
                'type': 'string',
                'description': 'Optional editable elementId from pu_ui_tree; defaults to focused input.',
              },
              'viewId': <String, Object?>{
                'type': 'string',
                'description': 'Live Android resource ID selector for the input field.',
              },
              'targetText': <String, Object?>{
                'type': 'string',
                'description': 'Live exact current text/hint selector for the input field.',
              },
              'desc': <String, Object?>{
                'type': 'string',
                'description': 'Live exact contentDescription selector for the input field.',
              },
              'contains': <String, Object?>{
                'type': 'string',
                'description': 'Live case-insensitive substring selector for the input field.',
              },
              'index': <String, Object?>{'type': 'integer'},
              'clearFirst': <String, Object?>{
                'type': 'boolean',
                'description': 'Replace existing field text instead of appending (default false).',
              },
              'submit': <String, Object?>{
                'type': 'boolean',
                'description': 'Trigger IME Enter/Search/Send after typing (default false).',
              },
              'returnUiTree': <String, Object?>{'type': 'boolean'},
              'returnScreenshot': <String, Object?>{'type': 'boolean'},
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{'type': 'integer'},
              'waitForPackage': <String, Object?>{'type': 'string'},
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_key',
          'description':
              'Perform an Android system navigation action: back, home, recents, notifications, or quick_settings. Optionally settle and attach refreshed uiTree or screenshotPath.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['action'],
            'properties': <String, Object?>{
              'action': <String, Object?>{
                'type': 'string',
                'enum': <String>[
                  'back',
                  'home',
                  'recents',
                  'notifications',
                  'quick_settings',
                ],
              },
              'returnUiTree': <String, Object?>{'type': 'boolean'},
              'returnScreenshot': <String, Object?>{'type': 'boolean'},
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{'type': 'integer'},
              'waitForPackage': <String, Object?>{'type': 'string'},
              'waitTimeoutMs': <String, Object?>{'type': 'integer'},
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_list_apps',
          'description':
              'List installed launchable Android apps (optionally filtered by name or package substring).',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'query': <String, Object?>{'type': 'string'},
              'limit': <String, Object?>{'type': 'integer'},
            },
          },
        },
        <String, Object?>{
          'name': 'pu_open_app',
          'description':
              'Launch an installed Android app by exact packageName or human-readable appName (sensitive banking/payment apps are blocked). Waits for the launched package to settle and returns uiTree by default.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'packageName': <String, Object?>{'type': 'string'},
              'appName': <String, Object?>{'type': 'string'},
              'returnUiTree': <String, Object?>{
                'type': 'boolean',
                'description': 'Wait for app window to settle and attach uiTree (default true).',
              },
              'returnScreenshot': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Wait for app window to settle and save a screenshot to screenshotPath (default false).',
              },
              'screenshotMaxWidth': <String, Object?>{'type': 'integer'},
              'screenshotQuality': <String, Object?>{'type': 'integer'},
              'inlineImage': <String, Object?>{'type': 'boolean'},
              'settleMs': <String, Object?>{
                'type': 'integer',
                'description': 'Post-launch settle delay in ms (default 450ms).',
              },
              'waitTimeoutMs': <String, Object?>{
                'type': 'integer',
                'description': 'Max ms to wait for launched package to enter foreground (default 3000ms).',
              },
              'maxNodes': <String, Object?>{'type': 'integer'},
            },
          },
        },
      ];
}
