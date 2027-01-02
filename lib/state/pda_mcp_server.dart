import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart'
    hide
        constantTimeEquals,
        kDefaultMaxMcpBodyBytes,
        readBoundedMcpBodyOrReject,
        validateMcpHttpHeaders,
        writeMcpJsonResponse;

import '../knowledge/mobile_knowledge_service.dart';
import '../knowledge/pda_mcp_kb_handler.dart';
import '../knowledge/pda_mcp_taxonomy_handler.dart';
import 'local_acpd_service.dart';
import 'local_session_store.dart';
import 'mcp_http_security.dart';
import 'pda_diagnostics_log.dart';
import 'pda_external_mcp_controller.dart';
import 'pda_mcp_tool_definitions.dart';
import 'pda_mcp_tool_result.dart';
import 'phone_use_service.dart';
import 'rich_inline_capabilities.dart';

part 'pda_mcp_app_dispatch.dart';
part 'pda_mcp_phone_use.dart';
part 'pda_mcp_reasoning_effort.dart';
part 'pda_mcp_session_handlers.dart';

/// Callback interface bridging [PdaMcpServer] to `PdaController`,
/// `LocalAcpdService`, and `HubClientTransport` without circular dependencies.
abstract interface class PdaMcpDelegate {
  String get appVersion;
  bool get isHubConnected;
  LocalNodeIdentity get localNodeIdentity;
  String get localDeviceName;
  String get localWorkspacesDir;
  String get uiMode;
  List<HubNodeInfo> get allNodes;
  HubNodeInfo? get localNode;
  Map<String, LocalSessionRecord> get localSessionRecords;
  Map<String, LocalSessionIndexEntry> get localSessionIndexEntries;

  /// Loads a single persisted local session record on demand into the bounded
  /// LRU cache (used by `polyglot_read_session` / `polyglot_read_session_diffs`).
  LocalSessionRecord? loadLocalSessionRecord(String sessionId);

  /// Reads a single local session record transiently without pinning cold
  /// sessions in RAM (used by `polyglot_search_sessions`).
  LocalSessionRecord? readLocalSessionRecordTransient(String sessionId);

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId);
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  );
  List<Map<String, Object?>> planFor(String nodeId, String sessionId);
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps);

  /// Updates an ACP session config option (`thought_level`, `reasoning_effort`,
  /// etc.) on [nodeId] / [sessionId] using Last-Write-Wins semantics.
  Future<void> setSessionConfigOption({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  });

  Future<void> addLocalProject({required String rootPath, String? name});

  Future<HubRemoteSession> createSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? initialPrompt,
    String? reasoningEffort,
    bool bypassPermissions = false,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
  });

  Future<void> deleteLocalSession(String sessionId);

  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  });

  /// Switches the global Room/Studio UI mode from MCP, respecting recent
  /// manual user toggles unless [force] is true.
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  });

  CrossSessionWakeupGate get wakeupGate;

  Future<void> sendLocalWakeupControl({
    required String action,
    required String parentSessionId,
    String? dispatchId,
    bool waitForTurn = false,
    bool completed = false,
    String? childNodeId,
    String? childSessionId,
    int? observedMainlineEpoch,
    int? observedTurnIndex,
  });

  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
  });

  Future<void> sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
  });

  /// Returns whether local [sessionId] currently has an active turn (including
  /// streaming `activityState` like `working`/`thinking`/`talking`) so
  /// `polyglot_read_session` watermarks never swallow in-flight turns (`PLG-44`).
  bool isLocalSessionActive(String sessionId);

  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
    int baseTurnCount = 0,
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
  Future<SessionEntriesPageResult?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  });

  /// Resolves host-verified session metadata for constructing a trusted
  /// `KeyringCallerContext` on external MCP tool calls (never sourced from
  /// untrusted agent arguments).
  ({String? providerId, bool bypassPermissions})
  resolveLocalSessionCallerMeta(String sessionId);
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
  PdaMcpServer({
    required this.delegate,
    this.phoneUseService,
    MobileKnowledgeService? knowledgeService,
    this.externalMcpController,
    this.maxBodyBytes = kDefaultMaxMcpBodyBytes,
  }) : _taxonomyHandler = knowledgeService == null
           ? null
           : PdaMcpTaxonomyHandler(knowledgeService: knowledgeService),
       _kbHandler = knowledgeService == null
           ? null
           : PdaMcpKbHandler(knowledgeService: knowledgeService);

  static const String appServerName = 'polyglot_app';
  static const String planServerName = 'polyglot_plan';
  static const String phoneUseServerName = PhoneUseService.mcpServerName;
  static const String planToolName = 'update_plan';

  final PdaMcpDelegate delegate;
  final PhoneUseService? phoneUseService;
  final PdaMcpTaxonomyHandler? _taxonomyHandler;
  final PdaMcpKbHandler? _kbHandler;
  final PdaExternalMcpController? externalMcpController;
  final int maxBodyBytes;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;

  bool get isRunning => _server != null && !_closed;
  int? get port => _server?.port;
  bool get isTaxonomyExposed => _taxonomyHandler != null;
  bool get isKbExposed => _kbHandler != null;
  bool get isExternalMcpExposed => externalMcpController != null;
  int get appToolCount => _effectiveAppToolDefinitions.length;
  int get phoneUseToolCount => _PdaMcpPhoneUse._phoneUseToolDefinitions.length;

  List<Map<String, Object?>> get _effectiveAppToolDefinitions {
    if (_taxonomyHandler == null &&
        _kbHandler == null &&
        externalMcpController == null) {
      return _appToolDefinitions;
    }
    return List<Map<String, Object?>>.unmodifiable(<Map<String, Object?>>[
      ..._appToolDefinitions,
      if (_taxonomyHandler != null) ...pdaTaxonomyMcpToolDefinitions,
      if (_kbHandler != null) ...pdaKbMcpToolDefinitions,
      if (externalMcpController != null) ...pdaExternalMcpToolDefinitions,
    ]);
  }

  /// Executes a local `polyglot_*` or `pu_*` MCP tool on behalf of an inbound
  /// Relay Hub `node.mcp.call` request when this phone is registered as a
  /// controllable Node.
  Future<PdaMcpToolResult?> executeRemoteMcpTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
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
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      allowRemoteRouting: false,
    );
  }
  bool get isPhoneUseExposed => phoneUseService?.isEnabled == true;

  /// Active built-in Polyglot MCP server names mounted for local sessions.
  List<String> get mountedServerNames => List<String>.unmodifiable(<String>[
    appServerName,
    planServerName,
    if (isPhoneUseExposed) phoneUseServerName,
  ]);

  /// Concise MCP `initialize.instructions` summary for clients that read
  /// server instructions during MCP handshake.
  String buildAppServerInstructions() {
    final servers = mountedServerNames.join(', ');
    final base =
        'Polyglot Mobile client. Mounted Polyglot MCP servers: $servers. '
        '${RichInlineCapabilities.compactSummary}';
    if (!isExternalMcpExposed) return base;
    return '$base\n\n$kExternalMcpAdditionalInstructions';
  }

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
      final headerErr = validateMcpHttpHeaders(request);
      if (headerErr != null) {
        await writeMcpJsonResponse(request.response, headerErr.body, statusCode: headerErr.statusCode);
        return;
      }

      final token = _authToken;
      final expectedAuth = token != null ? 'Bearer $token' : null;
      final providedAuth = request.headers.value(
        HttpHeaders.authorizationHeader,
      );
      if (expectedAuth == null ||
          providedAuth == null ||
          !constantTimeEquals(providedAuth, expectedAuth)) {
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
        await writeMcpJsonResponse(
          request.response,
          <String, Object?>{
            'ok': false,
            'error': 'Unknown route: ${request.uri.path}',
          },
          statusCode: HttpStatus.notFound,
        );
        return;
      }

      final bodyRead = await readBoundedMcpBodyOrReject(request, maxBytes: maxBodyBytes);
      if (bodyRead.rejection != null) {
        final r = bodyRead.rejection!;
        await writeMcpJsonResponse(request.response, r.body, statusCode: r.statusCode);
        return;
      }
      final body = bodyRead.body!;
      if (body.trim().isEmpty) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        await writeMcpJsonResponse(request.response, <String, Object?>{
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
        await writeMcpJsonResponse(request.response, <String, Object?>{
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
      await writeMcpJsonResponse(request.response, response);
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
      pdaAppMcpToolDefinitions;

  // ---------------------------------------------------------------------------
  // polyglot_phone_use JSON-RPC Dispatch (`/pu`)
  // ---------------------------------------------------------------------------

}
