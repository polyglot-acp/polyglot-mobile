import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/models.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_session_record.dart';
import 'pda_branches.dart';
import 'pda_direct_transport_router.dart';
import 'pda_session_mirror.dart';

/// Host extension mounting Mobile's `polyglot_set_ui_mode` tool onto
/// [PolyglotMcpRouter] (`PLG-74`).
final class PdaUiModeMcpExtension implements McpHostExtension {
  const PdaUiModeMcpExtension({required this.setUiModeFromMcp});

  final Future<Map<String, Object?>> Function({
    required String mode,
    bool force,
  })
  setUiModeFromMcp;

  static const String toolName = 'polyglot_set_ui_mode';

  static const List<Map<String, Object?>> _toolDefinitions =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': toolName,
          'description':
              'Switch the unified global Polyglot PDA interface mode between '
              '"room" (calm editorial conversation with CoT hidden) and '
              '"studio" (full engineering cockpit with CoT visible, '
              'auto-collapsed once settled). Respects recent manual user '
              'toggles unless force=true.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['mode'],
            'properties': <String, Object?>{
              'mode': <String, Object?>{
                'type': 'string',
                'enum': <String>['room', 'studio'],
                'description':
                    'Target global interface mode ("room" or "studio").',
              },
              'force': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When false (default), defers to a recent manual user mode '
                    'toggle and returns applied=false with '
                    'reason="recent_manual_override". Pass true only when '
                    'explicitly instructed by the user.',
              },
            },
          },
        },
      ];

  @override
  String get id => 'polyglot_ui_mode';

  @override
  List<Map<String, Object?>> get toolDefinitions => _toolDefinitions;

  @override
  String? get additionalInstructions => null;

  @override
  bool get injectNodeIdProperty => true;

  @override
  bool handlesTool(String name) => name == toolName;

  @override
  Future<McpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async {
    if (toolName != PdaUiModeMcpExtension.toolName) return null;
    final rawMode = args['mode'];
    if (rawMode is! String || rawMode.trim().isEmpty) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" is required and must be "room" or "studio".',
      );
    }
    final normalizedMode = rawMode.trim().toLowerCase();
    if (normalizedMode != 'room' && normalizedMode != 'studio') {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "room" or "studio".',
      );
    }
    final rawForce = args['force'];
    if (rawForce != null && rawForce is! bool) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "force" must be a boolean when provided.',
      );
    }
    final payload = await setUiModeFromMcp(
      mode: normalizedMode,
      force: (rawForce as bool?) ?? false,
    );
    return McpToolResult.ok(payload);
  }
}

/// Thin Mobile [McpHostDelegate] bridging `polyglot_core`'s [PolyglotMcpRouter]
/// to narrow callbacks owned by `PdaController` without importing
/// `pda_controller.dart` (`PLG-74`).
final class PdaControllerMcpDelegate extends McpHostDelegate {
  PdaControllerMcpDelegate({
    required this._localAcpd,
    required this._requireLocalAcpd,
    required this._getMirrors,
    required this._getTransport,
    this._getDirectRouter,
    required this._isDisposed,
    required this._getAppVersion,
    required this._getLocalNodeIdentity,
    required this._getLocalDeviceName,
    required this._getAllNodes,
    required this._sessionConfigOptionsFor,
    required this._runtimeStateFor,
    required this._resolveRunStatus,
    required this._sessionListenableFor,
    required this._subscribeSession,
    required this._setSessionConfig,
    required this._addLocalProject,
    required this._createRemoteSession,
    required this._deleteLocalSession,
    required this._sendMessage,
    required this.wakeupGate,
    required this._deliverParkedChildCompleted,
    this._syncKeepAliveWorkload,
  });

  final CrossSessionWakeupGate wakeupGate;
  final void Function(Map<String, Object?> payload)
  _deliverParkedChildCompleted;
  final LocalAcpdService? _localAcpd;
  final LocalAcpdService Function() _requireLocalAcpd;
  final PdaSessionMirrorStore Function() _getMirrors;
  final HubClientTransport Function() _getTransport;
  final PdaDirectTransportRouter Function()? _getDirectRouter;
  final bool Function() _isDisposed;
  final String Function() _getAppVersion;
  final LocalNodeIdentity Function() _getLocalNodeIdentity;
  final String Function() _getLocalDeviceName;
  final List<HubNodeInfo> Function() _getAllNodes;
  final List<HubRemoteConfigOption> Function(String nodeId, String sessionId)
  _sessionConfigOptionsFor;
  final PdaSessionRuntimeState Function(String nodeId, String sessionId)
  _runtimeStateFor;
  final PdaResolvedRunStatus Function(String nodeId, String sessionId)
  _resolveRunStatus;
  final Listenable Function(String nodeId, String sessionId)
  _sessionListenableFor;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
  })
  _subscribeSession;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  })
  _setSessionConfig;
  final Future<void> Function({required String rootPath, String? name})
  _addLocalProject;
  final Future<HubRemoteSession> Function({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? initialPrompt,
    String? reasoningEffort,
    bool bypassPermissions,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete,
  })
  _createRemoteSession;
  final Future<void> Function(String sessionId) _deleteLocalSession;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String rawInput,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
  })
  _sendMessage;
  final VoidCallback? _syncKeepAliveWorkload;

  bool get _isHubConnected =>
      _getTransport().isConnected ||
      (_getDirectRouter?.call().hasAnyDirectLink ?? false);

  @override
  String get appVersion => _getAppVersion();

  @override
  LocalNodeIdentity get localNodeIdentity => _getLocalNodeIdentity();

  @override
  Map<String, Object?> describeNodes() {
    final identity = localNodeIdentity;
    final nodesList = <Map<String, Object?>>[];
    for (final node in _getAllNodes()) {
      final isLocal = identity.matchesExplicit(node.nodeId);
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
      'connected': _isHubConnected,
      'localNodeId': kLocalPhoneNodeId,
      'localDeviceName': _getLocalDeviceName(),
      'nodes': nodesList,
    };
  }

  @override
  McpCallerSessionState? resolveCallerSessionState({
    required String sessionId,
    String? branchId,
  }) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return null;
    final isSideBranch = branchId != null && branchId.trim().isNotEmpty;
    final rec =
        _localAcpd?.sessionStore.records[trimmed] ??
        (_localAcpd?.sessionStore.indexEntries.containsKey(trimmed) == true
            ? _localAcpd?.sessionStore.loadRecord(trimmed)
            : null);
    if (rec != null) {
      final agent = rec.agentId.trim();
      // Fail closed: side branches never inherit bypassPermissions and default
      // to read-only enforcement (with `polyglot_branch_return` permitted).
      return McpCallerSessionState(
        providerId: agent.isNotEmpty ? agent : null,
        bypassPermissions: isSideBranch ? false : rec.bypassPermissions,
        readOnly: isSideBranch,
      );
    }
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, trimmed);
    final headerAgent = mirror?.header?.agentId.trim();
    return McpCallerSessionState(
      providerId: (headerAgent != null && headerAgent.isNotEmpty)
          ? headerAgent
          : null,
      bypassPermissions: false,
      readOnly: isSideBranch,
    );
  }

  @override
  bool hasLocalSession(String sessionId) {
    final clean = sessionId.trim();
    if (clean.isEmpty) return false;
    final store = _localAcpd?.sessionStore;
    if (store != null &&
        (store.indexEntries.containsKey(clean) ||
            store.records.containsKey(clean))) {
      return true;
    }
    final local = _localAcpd?.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == clean) return true;
      }
    }
    return _getMirrors().mirrorFor(kLocalPhoneNodeId, clean) != null;
  }

  @override
  String? inferRemoteNodeForSession({
    required String sessionId,
    required String toolName,
  }) {
    final isLocalTaxonomyFile = toolName == 'polyglot_taxonomy_file_session';
    if (isLocalTaxonomyFile && !_isHubConnected) return null;

    final identity = localNodeIdentity;
    final onlineRemoteNodes = <HubNodeInfo>[];
    for (final node in _getAllNodes()) {
      if (identity.matchesExplicit(node.nodeId)) continue;
      if (node.online) onlineRemoteNodes.add(node);
      if (isLocalTaxonomyFile && !node.online) continue;
      for (final s in node.sessions) {
        if (s.id == sessionId) return node.nodeId;
      }
    }
    if (!isLocalTaxonomyFile &&
        onlineRemoteNodes.length == 1 &&
        _isHubConnected) {
      return onlineRemoteNodes.first.nodeId;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Remote Relay Hub Forwarding (`node.mcp.call`) + Headless Fallbacks
  // ---------------------------------------------------------------------------

  /// Sends a `node.mcp.call` envelope to [nodeId] without running router-level
  /// enrichment (used both by [forwardRemoteTool] and by UI services such as
  /// `PdaProjectService` / `PdaSessionLifecycleService`).
  Future<McpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) async {
    final router = _getDirectRouter?.call();
    final reachable = router != null
        ? router.isNodeReachable(nodeId)
        : _getTransport().isConnected;
    if (!reachable) {
      return McpToolResult.error(
        HttpStatus.serviceUnavailable,
        'Not connected to Relay Hub.',
      );
    }
    final effectiveCallerNodeId = localNodeIdentity.effectiveNodeId;
    final nextChain = <String>[
      ...delegationChain,
      if (!delegationChain.contains(effectiveCallerNodeId))
        effectiveCallerNodeId,
    ];
    final cleanCallerSessionId = callerSessionId?.trim();
    final hasCallerSession =
        cleanCallerSessionId != null && cleanCallerSessionId.isNotEmpty;
    final waitForTurn =
        toolName == 'polyglot_send_to_session' && args['waitForTurn'] == true;
    final effectiveArgs = Map<String, Object?>.of(args);
    String? dispatchId;
    if (toolName == 'polyglot_send_to_session' && hasCallerSession) {
      final rawDid = _nonEmptyString(effectiveArgs['dispatchId']);
      dispatchId = rawDid ?? CrossSessionWakeupGate.generateDispatchId();
      effectiveArgs['dispatchId'] = dispatchId;
      final targetSid =
          _nonEmptyString(effectiveArgs['sessionId']) ??
          _nonEmptyString(effectiveArgs['id']);
      wakeupGate.registerDispatch(
        dispatchId: dispatchId,
        parentSessionId: cleanCallerSessionId,
        childNodeId: nodeId,
        childSessionId: targetSid,
        waitForTurn: waitForTurn,
      );
      await _sendLocalWakeupControl(
        action: 'register',
        parentSessionId: cleanCallerSessionId,
        dispatchId: dispatchId,
        waitForTurn: waitForTurn,
        childNodeId: nodeId,
        childSessionId: targetSid,
      );
    }

    final requestedTimeoutSec = effectiveArgs['timeoutSec'] is num
        ? (effectiveArgs['timeoutSec']! as num).toInt()
        : 120;
    final timeout = waitForTurn
        ? Duration(seconds: (requestedTimeoutSec + 15).clamp(20, 620))
        : const Duration(seconds: 30);

    final env = HubEnvelope(
      type: HubMessageType.nodeMcpCall,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'toolName': toolName,
        'args': effectiveArgs,
        'callerNodeId': effectiveCallerNodeId,
        if (hasCallerSession) 'callerSessionId': cleanCallerSessionId,
        if (nextChain.isNotEmpty) 'delegationChain': nextChain,
      },
    );
    var settledRemoteDispatch = false;
    try {
      final ack = router != null
          ? await router.sendCorrelatedRpc(
              env,
              timeout: timeout,
              timeoutMessage:
                  'Timed out invoking remote MCP tool "$toolName" on $nodeId.',
            )
          : await _getTransport().sendCorrelatedRpc(
              env,
              timeout: timeout,
              timeoutMessage:
                  'Timed out invoking remote MCP tool "$toolName" on $nodeId.',
            );
      final statusCode = ack['statusCode'] is num
          ? (ack['statusCode']! as num).toInt()
          : (ack['ok'] == false
                ? HttpStatus.internalServerError
                : HttpStatus.ok);
      final rawBody = ack['body'];
      final body = rawBody is Map
          ? rawBody.map((k, v) => MapEntry(k.toString(), v))
          : Map<String, Object?>.of(ack);
      if (hasCallerSession) {
        await _recordRemoteMcpWakeupOutcome(
          toolName: toolName,
          nodeId: nodeId,
          callerSessionId: cleanCallerSessionId,
          args: effectiveArgs,
          dispatchId: dispatchId,
          waitForTurn: waitForTurn,
          statusCode: statusCode,
          body: body,
        );
        settledRemoteDispatch = true;
      }
      return McpToolResult(statusCode: statusCode, body: body);
    } on HubRelayException catch (err) {
      if (waitForTurn && dispatchId != null && hasCallerSession) {
        await _completeRemoteSyncDispatch(
          callerSessionId: cleanCallerSessionId,
          dispatchId: dispatchId,
          nodeId: nodeId,
          completed: false,
        );
        settledRemoteDispatch = true;
      }
      final status = err.code == 'node_offline'
          ? HttpStatus.serviceUnavailable
          : HttpStatus.badGateway;
      return McpToolResult(
        statusCode: status,
        body: <String, Object?>{
          'ok': false,
          'error': err.message,
          if (err.code != null && err.code!.isNotEmpty) 'code': err.code,
        },
      );
    } finally {
      if (!settledRemoteDispatch &&
          waitForTurn &&
          dispatchId != null &&
          hasCallerSession) {
        await _completeRemoteSyncDispatch(
          callerSessionId: cleanCallerSessionId,
          dispatchId: dispatchId,
          nodeId: nodeId,
          completed: false,
        );
      }
    }
  }

  @override
  Future<McpToolResult> forwardRemoteTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async {
    final parsedCreate = toolName == 'polyglot_create_session'
        ? _parseCreateSessionOptionalArgs(args)
        : null;
    if (parsedCreate?.error != null) return parsedCreate!.error!;

    final result = await callRemoteMcpTool(
      nodeId: nodeId,
      toolName: toolName,
      args: args,
      callerSessionId: context.callerSessionId,
      delegationChain: context.delegationChain,
    );

    if (result.isSuccess) {
      if (toolName == 'polyglot_create_session') {
        final body = Map<String, Object?>.of(result.body);
        final rawSession = body['session'];
        final sessionIdFromSession = rawSession is Map<Object?, Object?>
            ? _nonEmptyString(rawSession['id'])
            : null;
        final createdId =
            _nonEmptyString(body['sessionId']) ?? sessionIdFromSession;
        if (createdId != null) {
          body['sessionId'] = createdId;
        }
        final initialPrompt = parsedCreate?.initialPrompt;
        if (initialPrompt != null &&
            body['dispatched'] != true &&
            createdId != null) {
          final effort = parsedCreate?.reasoningEffort;
          if (effort != null) {
            try {
              await callRemoteMcpTool(
                nodeId: nodeId,
                toolName: 'polyglot_set_reasoning_effort',
                args: <String, Object?>{
                  'sessionId': createdId,
                  'effort': effort,
                },
                callerSessionId: context.callerSessionId,
                delegationChain: context.delegationChain,
              );
            } catch (_) {
              // Older remote node may not expose reasoning effort control.
            }
          }
          try {
            await _sendMessage(
              nodeId: nodeId,
              sessionId: createdId,
              rawInput: initialPrompt,
            );
            body['dispatched'] = true;
          } catch (err) {
            return McpToolResult.error(
              HttpStatus.badGateway,
              'Created remote session "$createdId" but failed dispatching '
              'initialPrompt: $err',
            );
          }
        }
        return McpToolResult(statusCode: result.statusCode, body: body);
      }
      return result;
    }

    // Structured fallback for headless remote `polyglot-acpd` nodes that do
    // not host Desktop's MCP router.
    final errorCode = (result.body['code'] as String?)?.trim() ?? '';
    const headlessFallbackErrorCodes = <String>{
      'unknown_tool',
      'local_api_unavailable',
      'unsupported_in_headless_acpd',
      'unsupported_type',
    };
    if (!headlessFallbackErrorCodes.contains(errorCode)) {
      return result;
    }

    if (toolName == 'polyglot_set_reasoning_effort') {
      final sid =
          _nonEmptyString(args['sessionId']) ?? _nonEmptyString(args['id']);
      if (sid != null) {
        return _executeRemoteReasoningEffortFallback(
          nodeId: nodeId,
          sessionId: sid,
          rawEffort: args['effort'],
        );
      }
    }
    if (toolName == 'polyglot_read_session') {
      final sid =
          _nonEmptyString(args['id']) ?? _nonEmptyString(args['sessionId']);
      if (sid != null) {
        return _readRemoteSessionFallback(
          nodeId: nodeId,
          sessionId: sid,
          args: args,
          callerSessionId: context.callerSessionId,
        );
      }
    }
    if (toolName == 'polyglot_create_session') {
      try {
        final created = await _createRemoteSession(
          nodeId: nodeId,
          agentId: args['agentId'] is String ? args['agentId']! as String : null,
          projectId: args['projectId'] is String
              ? args['projectId']! as String
              : null,
          workspacePath: args['workspacePath'] is String
              ? args['workspacePath']! as String
              : null,
          title: args['title'] is String ? args['title']! as String : null,
          initialPrompt: parsedCreate?.initialPrompt,
          reasoningEffort: parsedCreate?.reasoningEffort,
          bypassPermissions: args['bypassPermissions'] == true,
        );
        return McpToolResult.created(<String, Object?>{
          'ok': true,
          'sessionId': created.id,
          'dispatched': parsedCreate?.initialPrompt != null,
          'nodeId': nodeId,
          'session': _serializeHubSession(created),
        });
      } catch (err) {
        return McpToolResult.error(HttpStatus.badGateway, err.toString());
      }
    }

    return result;
  }

  // ---------------------------------------------------------------------------
  // Projects
  // ---------------------------------------------------------------------------

  @override
  Future<McpToolResult> listProjects({bool refreshWorktrees = false}) async {
    final local = _localAcpd?.localNode;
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
    final wsDir = _localAcpd?.workspacesDir.trim() ?? '';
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
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'projects': projects,
    });
  }

  @override
  Future<McpToolResult> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  }) async {
    final cleanPath = path.trim();
    final dir = Directory(cleanPath);
    if (!dir.existsSync()) {
      if (createIfMissing) {
        try {
          dir.createSync(recursive: true);
        } catch (err) {
          return McpToolResult.error(
            HttpStatus.internalServerError,
            'Failed creating directory "$cleanPath": $err',
          );
        }
      } else {
        return McpToolResult.error(
          HttpStatus.notFound,
          'Directory does not exist: $cleanPath',
        );
      }
    }
    final cleanName = _nonEmptyString(name);
    try {
      await _addLocalProject(rootPath: cleanPath, name: cleanName);
      return McpToolResult.created(<String, Object?>{
        'ok': true,
        'nodeId': kLocalPhoneNodeId,
        'project': <String, Object?>{
          'name': cleanName ?? p.basename(cleanPath),
          'rootPath': cleanPath,
        },
      });
    } catch (err) {
      return McpToolResult.error(
        HttpStatus.internalServerError,
        err.toString(),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Sessions CRUD, Read, Search, Diffs, Dispatch
  // ---------------------------------------------------------------------------

  @override
  Future<McpToolResult> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
    bool allNodes = false,
  }) async {
    final cleanProject = _nonEmptyString(projectId);
    final cleanWs = _nonEmptyString(workspacePath);
    final effectiveLimit = (limit ?? 50).clamp(1, 200);

    if (allNodes) {
      final combined = <Map<String, Object?>>[
        for (final s in _collectLocalSessionMaps(
          projectId: cleanProject,
          workspacePath: cleanWs,
          pinned: pinned,
        ))
          <String, Object?>{
            ...s,
            'nodeName': kLocalPhoneNodeName,
            'isLocal': true,
          },
      ];
      final identity = localNodeIdentity;
      for (final node in _getAllNodes()) {
        if (identity.matchesExplicit(node.nodeId)) continue;
        for (final s in node.sessions) {
          if (cleanProject != null && s.projectId != cleanProject) continue;
          if (cleanWs != null && s.workspacePath != cleanWs) continue;
          if (pinned != null && s.pinned != pinned) continue;
          combined.add(<String, Object?>{
            ..._serializeHubSession(s),
            'nodeId': node.nodeId,
            'nodeName': node.name,
            'isLocal': false,
          });
        }
      }
      _sortByUpdatedAtDesc(combined);
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'nodeId': 'all',
        'total': combined.length,
        'sessions': combined.take(effectiveLimit).toList(growable: false),
      });
    }

    final all = _collectLocalSessionMaps(
      projectId: cleanProject,
      workspacePath: cleanWs,
      pinned: pinned,
    );
    final identity = localNodeIdentity;
    final remoteNodesSummary = <Map<String, Object?>>[];
    for (final node in _getAllNodes()) {
      if (identity.matchesExplicit(node.nodeId) || !node.online) continue;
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

    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'total': all.length,
      'sessions': all.take(effectiveLimit).toList(growable: false),
      if (remoteNodesSummary.isNotEmpty)
        'remoteNodesSummary': remoteNodesSummary,
    });
  }

  @override
  Future<McpToolResult> createSession({
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    required bool bypassPermissions,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    bool select = true,
    bool createFolderIfMissing = false,
  }) async {
    final cleanPrompt = _nonEmptyString(initialPrompt);
    final cleanEffort =
        _nonEmptyString(reasoningEffort) ?? _nonEmptyString(thoughtLevel);
    if (cleanEffort != null &&
        McpReasoningEffortResolver.isDisablingReasoningEffort(cleanEffort)) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Disabling reasoning effort ("$cleanEffort") is not allowed. '
        'Choose "low" or above.',
      );
    }

    final wsPath = _nonEmptyString(workspacePath);
    if (wsPath != null && createFolderIfMissing) {
      final dir = Directory(wsPath);
      if (!dir.existsSync()) {
        try {
          dir.createSync(recursive: true);
        } catch (err) {
          return McpToolResult.error(
            HttpStatus.internalServerError,
            'Failed creating workspace "$wsPath": $err',
          );
        }
      }
    }

    final effectiveCallerNode =
        (callerNodeId != null && localNodeIdentity.isRemote(callerNodeId))
        ? callerNodeId.trim()
        : null;
    final notifyParent =
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: notifyParentOnComplete,
          callerSessionId: callerSessionId,
          waitForTurn: cleanPrompt == null,
        );
    try {
      final created = await _createRemoteSession(
        nodeId: kLocalPhoneNodeId,
        agentId: _nonEmptyString(agentId),
        projectId: _nonEmptyString(projectId),
        workspacePath: wsPath,
        title: _nonEmptyString(title),
        reasoningEffort: cleanEffort,
        bypassPermissions:
            bypassPermissions ||
            modeId == 'bypass-permissions' ||
            modeId == 'bypassPermissions',
        parentSessionId: callerSessionId,
        parentNodeId: effectiveCallerNode,
        notifyParentOnComplete: notifyParent,
      );
      if (cleanEffort != null) {
        await _applyInitialReasoningEffortBestEffort(
          sessionId: created.id,
          reasoningEffort: cleanEffort,
        );
      }
      var dispatched = false;
      if (cleanPrompt != null) {
        await _sendMessage(
          nodeId: kLocalPhoneNodeId,
          sessionId: created.id,
          rawInput: cleanPrompt,
          sourceNodeId: effectiveCallerNode,
          sourceSessionId: callerSessionId,
          notifyParentOnComplete: notifyParent,
        );
        dispatched = true;
      }
      return McpToolResult.created(<String, Object?>{
        'ok': true,
        'sessionId': created.id,
        'dispatched': dispatched,
        'nodeId': kLocalPhoneNodeId,
        'nodeName': _resolveNodeName(kLocalPhoneNodeId),
        'session': _serializeHubSession(created),
      });
    } catch (err) {
      return McpToolResult.error(
        HttpStatus.internalServerError,
        err.toString(),
      );
    }
  }

  @override
  Future<McpToolResult> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  }) async {
    if (!hasLocalSession(sessionId)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    try {
      await _requireLocalAcpd().updateSessionMetadata(
        sessionId: sessionId,
        title: title,
        pinned: pinned,
      );
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'updated': true,
      });
    } catch (err) {
      return McpToolResult.error(
        HttpStatus.internalServerError,
        err.toString(),
      );
    }
  }

  @override
  Future<McpToolResult> deleteSession({required String sessionId}) async {
    if (!hasLocalSession(sessionId)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    try {
      await _deleteLocalSession(sessionId);
      return const McpToolResult.ok(<String, Object?>{
        'ok': true,
        'deleted': true,
      });
    } catch (err) {
      return McpToolResult.error(
        HttpStatus.internalServerError,
        err.toString(),
      );
    }
  }

  @override
  Future<McpToolResult> readSession({
    required String sessionId,
    int? tailTurns,
    int? fromEntry,
    int? maxEntries,
    bool includeThoughts = false,
    bool includeToolOutput = false,
    bool includePlan = true,
    bool includeDiffs = false,
    int? maxCharsPerEntry,
    String scope = 'mainline',
    String? branchId,
    String? callerNodeId,
    String? callerSessionId,
    bool isRemoteCaller = false,
  }) async {
    final record =
        _localAcpd?.sessionStore.loadRecord(sessionId) ??
        _localAcpd?.sessionStore.records[sessionId];
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
    HubRemoteSession? header = mirror?.header;
    if (header == null && _localAcpd?.localNode != null) {
      for (final s in _localAcpd!.localNode!.sessions) {
        if (s.id == sessionId) {
          header = s;
          break;
        }
      }
    }
    if (record == null && mirror == null && header == null) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    final List<Map<String, Object?>> rawEntries;
    if (record != null && record.entries.isNotEmpty) {
      rawEntries = record.entries;
    } else if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
    } else {
      rawEntries = const <Map<String, Object?>>[];
    }

    final livePlan = _runtimeStateFor(kLocalPhoneNodeId, sessionId).plan;
    final effectivePlan = livePlan.isNotEmpty
        ? livePlan
        : (record?.plan ?? const <Map<String, Object?>>[]);
    final effectiveHeader =
        header ??
        (record != null
            ? HubRemoteSession(
                id: record.sessionId,
                nodeId: kLocalPhoneNodeId,
                title: record.effectiveTitle.trim().isNotEmpty
                    ? record.effectiveTitle.trim()
                    : 'Local Session',
                agentId: record.agentId,
                status: 'idle',
                workspacePath: record.workspacePath,
                projectId: record.projectId,
                entryCount: rawEntries.length,
                updatedAt: record.sortTimestamp(),
              )
            : null);

    final normalizedScope = scope.trim().toLowerCase();
    final cleanBranchId = _nonEmptyString(branchId);
    final result = _buildReadSessionPayload(
      nodeId: kLocalPhoneNodeId,
      sessionId: sessionId,
      header: effectiveHeader,
      rawEntries: rawEntries,
      plan: effectivePlan,
      tailTurns: (tailTurns ?? 12).clamp(1, 100),
      fromEntry: fromEntry,
      maxEntries: (maxEntries ?? 80).clamp(1, 200),
      includeThoughts: includeThoughts,
      includeToolOutput: includeToolOutput,
      includePlan: includePlan,
      includeDiffs: includeDiffs,
      maxCharsPerEntry: (maxCharsPerEntry ?? 8000).clamp(256, 32000),
      scope: normalizedScope.isEmpty ? 'mainline' : normalizedScope,
      branchId: cleanBranchId,
    );

    final cleanCaller = _nonEmptyString(callerSessionId);
    final isLocalCaller =
        !isRemoteCaller &&
        (callerNodeId == null ||
            callerNodeId.trim().isEmpty ||
            localNodeIdentity.matchesExplicit(callerNodeId));
    if (isLocalCaller &&
        cleanCaller != null &&
        cleanCaller != sessionId &&
        (normalizedScope.isEmpty || normalizedScope == 'mainline') &&
        result.body['hasMore'] != true) {
      final totalTurns = result.body['totalTurns'] is num
          ? (result.body['totalTurns']! as num).toInt()
          : 0;
      final mainlineEpoch = _localMainlineEpoch(sessionId);
      final effectiveStatus = _resolveRunStatus(kLocalPhoneNodeId, sessionId)
              .isActive
          ? 'running'
          : effectiveHeader?.status;
      final observedCompleted =
          CrossSessionWakeupGate.computeObservedCompletedTurn(
            totalTurns: totalTurns,
            status: effectiveStatus,
          );
      if (observedCompleted > 0) {
        wakeupGate.recordObservation(
          parentSessionId: cleanCaller,
          childNodeId: '',
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observedCompleted,
        );
        await _sendLocalWakeupControl(
          action: 'observe',
          parentSessionId: cleanCaller,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observedCompleted,
        );
      }
    }
    return result;
  }

  @override
  Future<McpToolResult> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
    bool allNodes = false,
    String? callerSessionId,
  }) async {
    final cleanQuery = query.trim();
    final cleanProject = _nonEmptyString(projectId);
    final effectiveLimit = (limit ?? 20).clamp(1, 100);
    final localResult = _searchLocalSessions(
      query: cleanQuery,
      projectId: cleanProject,
      limit: effectiveLimit,
    );
    if (!allNodes || !localResult.isSuccess) return localResult;

    final combinedHits = <Map<String, Object?>>[
      if (localResult.body['hits'] is List)
        ...(localResult.body['hits']! as List)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v))),
    ];

    final remoteNodes = _getAllNodes()
        .where((n) => localNodeIdentity.isRemote(n.nodeId) && n.online)
        .toList(growable: false);
    if (remoteNodes.isNotEmpty && _isHubConnected) {
      final remoteArgs = <String, Object?>{
        'query': cleanQuery,
        'projectId': ?cleanProject,
        'limit': effectiveLimit,
        'scope': scope,
        if (branchId != null && branchId.trim().isNotEmpty)
          'branchId': branchId.trim(),
      };
      final remoteResults = await Future.wait(
        remoteNodes.map(
          (node) => callRemoteMcpTool(
            nodeId: node.nodeId,
            toolName: 'polyglot_search_sessions',
            args: remoteArgs,
            callerSessionId: callerSessionId,
          )
              .then((res) => (node: node, res: res))
              .catchError(
                (_) => (
                  node: node,
                  res: McpToolResult.error(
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

    _sortByUpdatedAtDesc(combinedHits);
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': 'all',
      'query': cleanQuery,
      'totalHits': combinedHits.length,
      'hits': combinedHits.take(effectiveLimit).toList(growable: false),
    });
  }

  @override
  Future<McpToolResult> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  }) async {
    final record =
        _localAcpd?.sessionStore.loadRecord(sessionId) ??
        _localAcpd?.sessionStore.records[sessionId];
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
    if (record == null && mirror == null) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    final rawEntries = (record != null && record.entries.isNotEmpty)
        ? record.entries
        : (mirror != null && mirror.entries.isNotEmpty)
        ? mirror.entries.map(_mirrorEntryToRawMap).toList(growable: false)
        : const <Map<String, Object?>>[];
    final maxChars = (maxCharsPerDiff ?? 6000).clamp(256, 24000);
    final diffs = _extractDiffSummaries(
      rawEntries,
      includeContent: includeContent,
      maxChars: maxChars,
    );
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'nodeName': _resolveNodeName(kLocalPhoneNodeId),
      'sessionId': sessionId,
      'sessionTitle': mirror?.header?.title ?? record?.title ?? 'Local Session',
      'workspacePath':
          mirror?.header?.workspacePath ?? record?.workspacePath ?? '',
      'diffCount': diffs.length,
      'diffs': diffs,
    });
  }

  @override
  Future<McpToolResult> sendToSession({
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    required String prompt,
    bool? effectiveBypassPermissions,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
    bool waitForTurn = false,
    int? timeoutSec,
    bool queueIfBusy = true,
    bool select = false,
    bool isRemoteCaller = false,
  }) async {
    final trimmedPrompt = prompt.trim();
    var targetSessionId = _nonEmptyString(sessionId);
    final cleanCallerNode = _nonEmptyString(callerNodeId);
    final hasRemoteCallerNode =
        cleanCallerNode != null && localNodeIdentity.isRemote(cleanCallerNode);
    final effectiveIsRemoteCaller = isRemoteCaller || hasRemoteCallerNode;
    final cleanCallerSid = _nonEmptyString(callerSessionId);
    final hasCallerSid = cleanCallerSid != null;
    final cleanDispatchId = _nonEmptyString(dispatchId);
    final effectiveDispatchId =
        cleanDispatchId ??
        ((hasCallerSid && !effectiveIsRemoteCaller)
            ? CrossSessionWakeupGate.generateDispatchId()
            : null);
    final notifyParent =
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: notifyParentOnComplete,
          callerSessionId: cleanCallerSid,
          waitForTurn: waitForTurn,
          dispatchId: effectiveDispatchId,
        );

    var createdNew = false;
    if (targetSessionId == null) {
      try {
        final created = await _createRemoteSession(
          nodeId: kLocalPhoneNodeId,
          agentId: _nonEmptyString(agentId),
          projectId: _nonEmptyString(projectId),
          workspacePath: _nonEmptyString(workspacePath),
          title: _nonEmptyString(title),
          bypassPermissions: effectiveBypassPermissions ?? false,
          parentSessionId: cleanCallerSid,
          parentNodeId: hasRemoteCallerNode ? cleanCallerNode : null,
          notifyParentOnComplete: notifyParent,
        );
        targetSessionId = created.id;
        createdNew = true;
      } catch (err) {
        return McpToolResult.error(
          HttpStatus.internalServerError,
          'Failed creating target local session: $err',
        );
      }
    } else if (!hasLocalSession(targetSessionId)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Target session not found: $targetSessionId',
      );
    }

    final baseTurnCount = _countLocalMainlineTurns(targetSessionId);
    final isLocalParentDispatch =
        hasCallerSid && !effectiveIsRemoteCaller && effectiveDispatchId != null;
    if (isLocalParentDispatch) {
      wakeupGate.registerDispatch(
        dispatchId: effectiveDispatchId,
        parentSessionId: cleanCallerSid,
        childNodeId: '',
        childSessionId: targetSessionId,
        waitForTurn: waitForTurn,
      );
      await _sendLocalWakeupControl(
        action: 'register',
        parentSessionId: cleanCallerSid,
        dispatchId: effectiveDispatchId,
        waitForTurn: waitForTurn,
        childSessionId: targetSessionId,
      );
    }

    try {
      await _sendMessage(
        nodeId: kLocalPhoneNodeId,
        sessionId: targetSessionId,
        rawInput: trimmedPrompt,
        sourceNodeId: hasRemoteCallerNode ? cleanCallerNode : null,
        sourceSessionId: cleanCallerSid,
        notifyParentOnComplete: notifyParent,
        dispatchId: effectiveDispatchId,
      );
    } catch (err) {
      if (isLocalParentDispatch) {
        wakeupGate.cancelPendingDispatch(effectiveDispatchId);
        await _sendLocalWakeupControl(
          action: 'complete_sync',
          parentSessionId: cleanCallerSid,
          dispatchId: effectiveDispatchId,
          completed: false,
          childSessionId: targetSessionId,
        );
      }
      return McpToolResult.error(
        HttpStatus.internalServerError,
        'Failed dispatching prompt: $err',
      );
    }

    String? reply;
    var completed = false;
    int? childTurnIndex;
    int? childMainlineEpoch;
    if (waitForTurn) {
      final effectiveTimeoutSec = (timeoutSec ?? 120).clamp(5, 600);
      try {
        reply = await _waitForLocalTurnCompletion(
          sessionId: targetSessionId,
          timeout: Duration(seconds: effectiveTimeoutSec),
          baseTurnCount: baseTurnCount,
        );
        final currentTurns = _countLocalMainlineTurns(targetSessionId);
        completed = reply != null && currentTurns > baseTurnCount;
        childTurnIndex = completed ? currentTurns : null;
        childMainlineEpoch = childTurnIndex != null
            ? _localMainlineEpoch(targetSessionId)
            : null;
      } finally {
        if (isLocalParentDispatch) {
          wakeupGate.completeSyncDispatch(
            dispatchId: effectiveDispatchId,
            completed: completed,
            childNodeId: '',
            childSessionId: targetSessionId,
            observedMainlineEpoch: childMainlineEpoch,
            observedTurnIndex: childTurnIndex,
          );
          await _sendLocalWakeupControl(
            action: 'complete_sync',
            parentSessionId: cleanCallerSid,
            dispatchId: effectiveDispatchId,
            completed: completed,
            childSessionId: targetSessionId,
            observedMainlineEpoch: childMainlineEpoch,
            observedTurnIndex: childTurnIndex,
          );
        }
      }
    }

    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'nodeName': _resolveNodeName(kLocalPhoneNodeId),
      'sessionId': targetSessionId,
      'created': createdNew,
      'dispatched': true,
      'dispatchId': ?effectiveDispatchId,
      if (waitForTurn) 'completed': completed,
      if (waitForTurn && !completed) 'timedOut': true,
      if (childTurnIndex != null && childTurnIndex > 0)
        'childTurnIndex': childTurnIndex,
      if (childMainlineEpoch != null && childMainlineEpoch >= 0)
        'childMainlineEpoch': childMainlineEpoch,
      if (reply != null && (!waitForTurn || completed)) 'reply': reply,
    });
  }

  // ---------------------------------------------------------------------------
  // ADR 0007 Mobile Side-Branch Tools (PLG-74: full on-device execution)
  // ---------------------------------------------------------------------------

  @override
  Future<McpToolResult> branchFanout({
    required String sessionId,
    required String prompt,
    required List<Map<String, Object?>> targets,
    String? anchorEntryId,
    bool? autoLand,
    String? returnPolicy,
    int fanoutDepth = 0,
    bool waitForCompletion = false,
    int? timeoutSec,
  }) async {
    if (!hasLocalSession(sessionId)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session "$sessionId" not found.',
      );
    }

    final configuredIds = (_localAcpd?.localNode?.agents ??
            const <HubRemoteAgent>[])
        .map((a) => a.id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    final specs = <PdaBranchTargetSpec>[];
    for (final raw in targets) {
      final aid = _nonEmptyString(raw['agentProfileId']) ??
          _nonEmptyString(raw['agentId']);
      if (aid == null) continue;
      if (configuredIds.isNotEmpty && !configuredIds.contains(aid)) {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Unknown or unconfigured agentProfileId "$aid". '
          'Available agents: ${configuredIds.join(', ')}.',
        );
      }
      final configOverrides = <String, String>{};
      final rawCfg = raw['configOverrides'];
      if (rawCfg is Map) {
        for (final entry in rawCfg.entries) {
          final k = entry.key?.toString().trim() ?? '';
          final v = entry.value?.toString().trim() ?? '';
          if (k.isNotEmpty && v.isNotEmpty) {
            configOverrides[k] = v;
          }
        }
      }
      specs.add(
        PdaBranchTargetSpec(
          agentProfileId: aid,
          title: _nonEmptyString(raw['title']),
          bypassPermissions: raw['bypassPermissions'] == true,
          configOverrides: configOverrides,
        ),
      );
    }
    if (specs.isEmpty) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'targets must contain at least one valid agentProfileId.',
      );
    }
    if (specs.length > kDefaultMaxFanoutTargets) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'max_fanout_targets_exceeded',
        'At most $kDefaultMaxFanoutTargets targets are permitted per '
        'polyglot_branch_fanout call.',
      );
    }

    final cleanPolicy = _nonEmptyString(returnPolicy)?.toLowerCase();
    final effectivePolicy =
        (cleanPolicy == 'direct' ||
            cleanPolicy == 'manual' ||
            cleanPolicy == 'agent_decided')
        ? cleanPolicy!
        : (autoLand == true ? 'direct' : 'manual');
    final effectiveAutoLand = autoLand ?? (effectivePolicy == 'direct');

    try {
      final localAcpd = _requireLocalAcpd();
      final branches = await localAcpd.broadcastBranches(
        sessionId: sessionId,
        prompt: prompt,
        targets: specs,
        anchorEntryId: _nonEmptyString(anchorEntryId),
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        fanoutDepth: fanoutDepth,
      );
      _getMirrors().mergeSideBranches(kLocalPhoneNodeId, sessionId, branches);
      _syncKeepAliveWorkload?.call();

      var timedOut = false;
      if (waitForCompletion && branches.isNotEmpty) {
        final targetIds = branches.map((b) => b.branchId).toSet();
        final effectiveTimeoutSec = (timeoutSec ?? 120).clamp(5, 300);
        timedOut = await _waitForLocalBranchesSettled(
          sessionId: sessionId,
          branchIds: targetIds,
          timeout: Duration(seconds: effectiveTimeoutSec),
        );
      }

      final projected = _projectFanoutBranches(
        sessionId: sessionId,
        createdBranches: branches,
        waitForCompletion: waitForCompletion,
      );
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'mainlineEpoch': _localMainlineEpoch(sessionId),
        'returnPolicy': effectivePolicy,
        if (waitForCompletion) 'waitedForCompletion': true,
        if (timedOut) 'timedOut': true,
        'branches': projected,
      });
    } on HubRelayException catch (err) {
      return _branchExceptionToResult(err);
    } catch (err) {
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
    }
  }

  @override
  Future<McpToolResult> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  }) async {
    if (!hasLocalSession(sessionId)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session "$sessionId" not found.',
      );
    }
    try {
      final result = await _requireLocalAcpd().landBranch(
        sessionId: sessionId,
        branchId: branchId,
        summaryText: summary,
        disposeUpstream: disposeUpstream,
        switchAdopted: switchAdopted,
        landedBy: _nonEmptyString(landedBy) ?? 'agent',
      );
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'branchId': branchId,
        ...result,
      });
    } on HubRelayException catch (err) {
      return _branchExceptionToResult(err);
    } catch (err) {
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
    }
  }

  @override
  Future<McpToolResult> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async {
    if (!hasLocalSession(sessionId)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session "$sessionId" not found.',
      );
    }
    try {
      final result = await _requireLocalAcpd().peekBranch(
        sessionId: sessionId,
        branchId: branchId,
        sinceEntryId: sinceEntryId,
        includeSiblingSummaries: includeSiblingSummaries,
        readBranchId: readBranchId,
      );
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        ...result,
      });
    } on HubRelayException catch (err) {
      return _branchExceptionToResult(err);
    } catch (err) {
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
    }
  }

  // ---------------------------------------------------------------------------
  // Session Config & Plan
  // ---------------------------------------------------------------------------

  @override
  List<HubRemoteConfigOption> sessionConfigOptionsFor(String sessionId) =>
      _sessionConfigOptionsFor(kLocalPhoneNodeId, sessionId);

  @override
  Future<void> setSessionConfigOption({
    required String sessionId,
    required String configId,
    required String value,
  }) => _setSessionConfig(
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    configId: configId,
    value: value,
  );

  @override
  void updatePlan({
    required String sessionId,
    required List<PlanEntry> entries,
  }) {
    final steps = entries
        .map(
          (e) => <String, Object?>{'content': e.content, 'status': e.status},
        )
        .toList(growable: false);
    _getMirrors().updatePlan(kLocalPhoneNodeId, sessionId, steps);
    _localAcpd?.sessionStore.recordPlanUpdate(sessionId, steps);
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  McpToolResult _branchExceptionToResult(HubRelayException err) {
    final code = err.code?.trim() ?? '';
    final status = switch (code) {
      'session_not_found' || 'branch_not_found' || 'not_found' =>
        HttpStatus.notFound,
      'max_fanout_depth_exceeded' || 'branch_not_active' => HttpStatus.conflict,
      'invalid_payload' || 'invalid_request' || 'max_fanout_targets_exceeded' =>
        HttpStatus.badRequest,
      'permission_escalation_denied' || 'read_only_branch_write_denied' =>
        HttpStatus.forbidden,
      _ => HttpStatus.internalServerError,
    };
    return McpToolResult.error(
      status,
      err.message,
      code: code.isNotEmpty ? code : null,
    );
  }

  Future<bool> _waitForLocalBranchesSettled({
    required String sessionId,
    required Set<String> branchIds,
    required Duration timeout,
  }) async {
    if (_isDisposed() || branchIds.isEmpty) return false;
    _subscribeSession(
      kLocalPhoneNodeId,
      sessionId,
      trigger: HubSubscribeTrigger.auto,
    );

    bool allSettled() {
      final branches = _getMirrors().sideBranchesFor(
        kLocalPhoneNodeId,
        sessionId,
      );
      if (branches.isEmpty) return false;
      final byId = <String, PdaSideBranch>{
        for (final b in branches) b.branchId: b,
      };
      for (final id in branchIds) {
        final b = byId[id];
        if (b == null) return false;
        if (b.isActive && b.isRunning) return false;
      }
      return true;
    }

    if (allSettled()) return false;
    final completer = Completer<bool>();
    late final VoidCallback listener;
    listener = () {
      if (completer.isCompleted || _isDisposed()) return;
      if (allSettled()) {
        completer.complete(false);
      }
    };
    final slice = _sessionListenableFor(kLocalPhoneNodeId, sessionId);
    slice.addListener(listener);
    listener();
    try {
      return await completer.future.timeout(timeout, onTimeout: () => true);
    } finally {
      slice.removeListener(listener);
    }
  }

  List<Map<String, Object?>> _projectFanoutBranches({
    required String sessionId,
    required List<PdaSideBranch> createdBranches,
    required bool waitForCompletion,
  }) {
    final branches = _getMirrors().sideBranchesFor(
      kLocalPhoneNodeId,
      sessionId,
    );
    final latestById = <String, PdaSideBranch>{
      for (final b in branches) b.branchId: b,
    };
    return createdBranches
        .map((created) {
          final latest = latestById[created.branchId] ?? created;
          final map = <String, Object?>{
            'branchId': latest.branchId,
            'anchorEntryId': latest.anchorEntryId,
            'agentProfileId': latest.agentProfileId,
            'status': latest.status,
            'mainlineEpoch': latest.mainlineEpoch,
            if (latest.title != null) 'title': latest.title,
            if (latest.summaryEntryId != null)
              'summaryEntryId': latest.summaryEntryId,
            if (latest.mergeGroupId != null)
              'mergeGroupId': latest.mergeGroupId,
            if (latest.returnPolicy != null)
              'returnPolicy': latest.returnPolicy,
            if (latest.landedBy != null) 'landedBy': latest.landedBy,
            if (latest.turnStatus != null) 'turnStatus': latest.turnStatus,
            'hasUnlandedUpdates': latest.hasUnlandedUpdates,
            if (latest.createdAt != null) 'createdAt': latest.createdAt,
            if (latest.updatedAt != null) 'updatedAt': latest.updatedAt,
          };
          if (waitForCompletion) {
            final reply = _extractLastBranchReply(sessionId, latest.branchId);
            if (reply != null && reply.isNotEmpty) {
              map['reply'] = reply;
            }
          }
          return map;
        })
        .toList(growable: false);
  }

  String? _extractLastBranchReply(String sessionId, String branchId) {
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
    if (mirror != null) {
      for (var i = mirror.entries.length - 1; i >= 0; i--) {
        final e = mirror.entries[i];
        if (e.detached || e.branchId != branchId) continue;
        if ((e.type == 'assistant_message' ||
                e.type == 'agent_message' ||
                e.type == 'assistant') &&
            e.text.trim().isNotEmpty) {
          return e.text.trim();
        }
      }
    }
    final rec = _localAcpd?.sessionStore.getLoadedRecord(sessionId);
    if (rec != null) {
      for (var i = rec.entries.length - 1; i >= 0; i--) {
        final e = rec.entries[i];
        if (e['detached'] == true || e['branchId'] != branchId) continue;
        final t = _nonEmptyString(e['type']);
        final txt = _nonEmptyString(e['text']);
        if ((t == 'assistant_message' ||
                t == 'agent_message' ||
                t == 'assistant') &&
            txt != null) {
          return txt;
        }
      }
    }
    return null;
  }

  Future<void> _sendLocalWakeupControl({
    required String action,
    required String parentSessionId,
    String? dispatchId,
    bool waitForTurn = false,
    bool completed = false,
    String? childNodeId,
    String? childSessionId,
    int? observedMainlineEpoch,
    int? observedTurnIndex,
  }) =>
      _localAcpd?.sendWakeupControl(
        action: action,
        parentSessionId: parentSessionId,
        dispatchId: dispatchId,
        waitForTurn: waitForTurn,
        completed: completed,
        childNodeId: childNodeId,
        childSessionId: childSessionId,
        observedMainlineEpoch: observedMainlineEpoch,
        observedTurnIndex: observedTurnIndex,
      ) ??
      Future<void>.value();

  Future<void> _applyInitialReasoningEffortBestEffort({
    required String sessionId,
    required String reasoningEffort,
  }) async {
    final option = McpReasoningEffortResolver.findReasoningEffortOption(
      sessionConfigOptionsFor(sessionId),
    );
    if (option == null) return;
    final allowed = option.options
        .where(
          (c) => !McpReasoningEffortResolver.isDisablingReasoningEffort(
            c.value,
            label: c.name,
          ),
        )
        .toList(growable: false);
    final matched = McpReasoningEffortResolver.matchChoice(
      allowed,
      reasoningEffort,
    );
    if (matched == null) return;
    try {
      await setSessionConfigOption(
        sessionId: sessionId,
        configId: option.id,
        value: matched.value,
      );
    } catch (_) {
      // Best-effort override; reasoningEffort was already seeded on create.
    }
  }

  Future<McpToolResult> _executeRemoteReasoningEffortFallback({
    required String nodeId,
    required String sessionId,
    required Object? rawEffort,
  }) async {
    String? requestedEffort;
    if (rawEffort != null) {
      if ((rawEffort is num && rawEffort == 0) || rawEffort == false) {
        requestedEffort = rawEffort.toString();
      } else if (rawEffort is! String || rawEffort.trim().isEmpty) {
        return McpToolResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "effort" must be a non-empty string when provided.',
        );
      } else {
        requestedEffort = rawEffort.trim();
      }
    }
    final option = McpReasoningEffortResolver.findReasoningEffortOption(
      _sessionConfigOptionsFor(nodeId, sessionId),
    );
    if (option == null) {
      return McpToolResult(
        statusCode: HttpStatus.unprocessableEntity,
        body: <String, Object?>{
          'ok': false,
          'code': 'unsupported',
          'reason': 'unsupported',
          'nodeId': nodeId,
          'sessionId': sessionId,
          'error':
              'Session "$sessionId" does not expose a reasoning effort config option.',
        },
      );
    }
    final allowed = option.options
        .where(
          (c) => !McpReasoningEffortResolver.isDisablingReasoningEffort(
            c.value,
            label: c.name,
          ),
        )
        .toList(growable: false);
    final available = allowed.map((c) => c.value).toList(growable: false);
    if (requestedEffort == null) {
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'nodeId': nodeId,
        'sessionId': sessionId,
        'optionId': option.id,
        'current': option.currentValue,
        'available': available,
      });
    }
    if (McpReasoningEffortResolver.isDisablingReasoningEffort(
      requestedEffort,
    )) {
      return McpToolResult(
        statusCode: HttpStatus.badRequest,
        body: <String, Object?>{
          'ok': false,
          'code': 'lower_bound_rejected',
          'reason': 'lower_bound_rejected',
          'nodeId': nodeId,
          'sessionId': sessionId,
          'optionId': option.id,
          'current': option.currentValue,
          'available': available,
          'error':
              'Disabling reasoning effort ("$requestedEffort") is not allowed.',
        },
      );
    }
    final matched = McpReasoningEffortResolver.matchChoice(
      allowed,
      requestedEffort,
    );
    if (matched == null) {
      return McpToolResult(
        statusCode: HttpStatus.badRequest,
        body: <String, Object?>{
          'ok': false,
          'code': 'invalid_effort',
          'reason': 'invalid_effort',
          'nodeId': nodeId,
          'sessionId': sessionId,
          'optionId': option.id,
          'current': option.currentValue,
          'available': available,
          'error':
              'Unsupported reasoning effort "$requestedEffort" for option '
              '"${option.id}". Available values: ${available.join(', ')}.',
        },
      );
    }
    final previous = option.currentValue;
    try {
      await _setSessionConfig(
        nodeId: nodeId,
        sessionId: sessionId,
        configId: option.id,
        value: matched.value,
      );
    } catch (err) {
      return McpToolResult.codedError(
        HttpStatus.badGateway,
        'config_update_failed',
        'Failed updating reasoning effort on "$sessionId": $err',
      );
    }
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      'sessionId': sessionId,
      'optionId': option.id,
      'previous': previous,
      'current': matched.value,
      'changed': matched.value != previous,
      'available': available,
    });
  }

  Future<McpToolResult> _readRemoteSessionFallback({
    required String nodeId,
    required String sessionId,
    required Map<String, Object?> args,
    String? callerSessionId,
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
    final maxChars = (args['maxCharsPerEntry'] is num
            ? (args['maxCharsPerEntry']! as num).toInt()
            : 8000)
        .clamp(256, 32000);

    final mirror = _getMirrors().mirrorFor(nodeId, sessionId);
    var hasCompleteHistory = false;
    List<Map<String, Object?>> rawEntries = const <Map<String, Object?>>[];
    if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
      hasCompleteHistory = !mirror.hasMoreBefore;
    } else {
      final page = await _fetchRemoteEntriesFallback(
        nodeId: nodeId,
        sessionId: sessionId,
        limit: maxEntries,
      );
      if (page != null && page.entries.isNotEmpty) {
        rawEntries = page.entries
            .map((e) => e.toJson())
            .toList(growable: false);
        hasCompleteHistory = !page.hasMoreBefore;
      }
    }

    HubRemoteSession? header = mirror?.header;
    if (header == null) {
      for (final node in _getAllNodes()) {
        if (node.nodeId != nodeId) continue;
        for (final s in node.sessions) {
          if (s.id == sessionId) {
            header = s;
            break;
          }
        }
      }
    }

    final result = _buildReadSessionPayload(
      nodeId: nodeId,
      sessionId: sessionId,
      header: header,
      rawEntries: rawEntries,
      plan: _runtimeStateFor(nodeId, sessionId).plan,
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
      scope: _nonEmptyString(args['scope'])?.toLowerCase() ?? 'mainline',
      branchId: _nonEmptyString(args['branchId']),
    );

    final cleanCaller = _nonEmptyString(callerSessionId);
    final scope = _nonEmptyString(args['scope'])?.toLowerCase() ?? '';
    if (cleanCaller != null &&
        (scope.isEmpty || scope == 'mainline') &&
        hasCompleteHistory &&
        result.body['hasMore'] != true) {
      final totalTurns = result.body['totalTurns'] is num
          ? (result.body['totalTurns']! as num).toInt()
          : 0;
      final mainlineEpoch = header?.mainlineEpoch ?? 0;
      final observed = CrossSessionWakeupGate.computeObservedCompletedTurn(
        totalTurns: totalTurns,
        status: header?.status,
      );
      if (observed > 0) {
        wakeupGate.recordObservation(
          parentSessionId: cleanCaller,
          childNodeId: nodeId,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observed,
        );
        await _sendLocalWakeupControl(
          action: 'observe',
          parentSessionId: cleanCaller,
          childNodeId: nodeId,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observed,
        );
      }
    }
    return result;
  }

  Future<SessionEntriesPageResult?> _fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async {
    final router = _getDirectRouter?.call();
    final reachable = router != null
        ? router.isNodeReachable(nodeId)
        : _getTransport().isConnected;
    if (!reachable) return null;
    try {
      return router != null
          ? await router.fetchRemoteSessionEntriesPage(
              nodeId: nodeId,
              sessionId: sessionId,
              maxEntries: limit,
            )
          : await _getTransport().fetchRemoteSessionEntriesPage(
              nodeId: nodeId,
              sessionId: sessionId,
              maxEntries: limit,
            );
    } catch (_) {
      return null;
    }
  }

  Future<String?> _waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
    int baseTurnCount = 0,
  }) async {
    if (_isDisposed()) return null;
    _subscribeSession(
      kLocalPhoneNodeId,
      sessionId,
      trigger: HubSubscribeTrigger.auto,
    );
    final completer = Completer<String?>();
    var sawOurTurnStart = false;

    int countMainlineUserTurns() {
      final rec = _localAcpd?.sessionStore.records[sessionId];
      if (rec != null && rec.entries.isNotEmpty) {
        var count = 0;
        for (final e in rec.entries) {
          if (e['detached'] == true || e['branchId'] != null) continue;
          if (_isMainlineNonHostUserPrompt(e)) count++;
        }
        return count;
      }
      final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
      if (mirror != null && mirror.entries.isNotEmpty) {
        var count = 0;
        for (final e in mirror.entries) {
          if (e.detached || e.branchId != null) continue;
          if (e.type != 'user_prompt' &&
              e.type != 'user_message' &&
              e.type != 'user') {
            continue;
          }
          if (e.turnMeta?.isHost == true) continue;
          count++;
        }
        return count;
      }
      return 0;
    }

    String? extractLastReply() {
      final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
      if (mirror != null) {
        for (var i = mirror.entries.length - 1; i >= 0; i--) {
          final e = mirror.entries[i];
          if (e.detached || e.branchId != null) continue;
          if (e.turnMeta?.isHost == true) continue;
          if ((e.type == 'assistant_message' ||
                  e.type == 'agent_message' ||
                  e.type == 'assistant') &&
              e.text.trim().isNotEmpty) {
            return e.text.trim();
          }
          if (e.type == 'user_prompt' ||
              e.type == 'user_message' ||
              e.type == 'user') {
            break;
          }
        }
      }
      final rec = _localAcpd?.sessionStore.getLoadedRecord(sessionId);
      if (rec != null) {
        for (var i = rec.entries.length - 1; i >= 0; i--) {
          final e = rec.entries[i];
          if (e['detached'] == true || e['branchId'] != null) continue;
          final tm = e['turnMeta'];
          if (tm is Map && tm['origin'] == 'host') continue;
          final t = _nonEmptyString(e['type']);
          final txt = _nonEmptyString(e['text']);
          if ((t == 'assistant_message' ||
                  t == 'agent_message' ||
                  t == 'assistant') &&
              txt != null) {
            return txt;
          }
          if (t == 'user_prompt' || t == 'user_message' || t == 'user') {
            break;
          }
        }
      }
      return null;
    }

    late final VoidCallback listener;
    listener = () {
      if (completer.isCompleted || _isDisposed()) return;
      final currentTurns = countMainlineUserTurns();
      if (currentTurns > baseTurnCount) {
        sawOurTurnStart = true;
      }
      final resolved = _resolveRunStatus(kLocalPhoneNodeId, sessionId);
      final rt = _runtimeStateFor(kLocalPhoneNodeId, sessionId);
      if (rt.isQueuePaused && !sawOurTurnStart && !resolved.isActive) {
        completer.complete(null);
        return;
      }
      if (sawOurTurnStart &&
          !resolved.isActive &&
          (resolved.phase == PdaRunPhase.idle ||
              resolved.phase == PdaRunPhase.error)) {
        completer.complete(extractLastReply() ?? '');
      }
    };

    final slice = _sessionListenableFor(kLocalPhoneNodeId, sessionId);
    slice.addListener(listener);
    listener();
    try {
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } finally {
      slice.removeListener(listener);
    }
  }

  Future<void> _recordRemoteMcpWakeupOutcome({
    required String toolName,
    required String nodeId,
    required String callerSessionId,
    required Map<String, Object?> args,
    required String? dispatchId,
    required bool waitForTurn,
    required int statusCode,
    required Map<String, Object?> body,
  }) async {
    if (toolName == 'polyglot_send_to_session' && dispatchId != null) {
      final isOk = statusCode >= 200 && statusCode < 300;
      if (!isOk && body['dispatched'] != true) {
        wakeupGate.cancelPendingDispatch(dispatchId);
        await _sendLocalWakeupControl(
          action: 'complete_sync',
          parentSessionId: callerSessionId,
          dispatchId: dispatchId,
          completed: false,
          childNodeId: nodeId,
        );
        return;
      }
      if (!waitForTurn) return;
      final completed = isOk && body['completed'] == true;
      final sessionMap = body['session'] is Map
          ? body['session']! as Map
          : null;
      final childSid =
          _nonEmptyString(body['sessionId']) ??
          _nonEmptyString(sessionMap?['id']) ??
          _nonEmptyString(args['sessionId']) ??
          _nonEmptyString(args['id']);
      final rawTurnIdx = body['childTurnIndex'];
      final turnIdx = rawTurnIdx is num ? rawTurnIdx.toInt() : null;
      final rawEpoch =
          body['childMainlineEpoch'] ??
          body['mainlineEpoch'] ??
          sessionMap?['mainlineEpoch'];
      final epoch = rawEpoch is num ? rawEpoch.toInt() : null;
      await _completeRemoteSyncDispatch(
        callerSessionId: callerSessionId,
        dispatchId: dispatchId,
        nodeId: nodeId,
        childSessionId: childSid,
        completed: completed,
        observedMainlineEpoch: completed ? epoch : null,
        observedTurnIndex: completed ? turnIdx : null,
      );
      return;
    }

    if (toolName == 'polyglot_read_session' &&
        statusCode >= 200 &&
        statusCode < 300) {
      final scope = _nonEmptyString(args['scope'])?.toLowerCase();
      if (scope != null && scope != 'mainline') return;
      if (body['hasMore'] == true) return;
      final sessionMap = body['session'] is Map
          ? body['session']! as Map
          : null;
      final childSid =
          _nonEmptyString(sessionMap?['id']) ??
          _nonEmptyString(args['id']) ??
          _nonEmptyString(args['sessionId']) ??
          '';
      final rawTotalTurns = body['totalTurns'];
      final totalTurns = rawTotalTurns is num ? rawTotalTurns.toInt() : 0;
      final rawEpoch = body['mainlineEpoch'] ?? sessionMap?['mainlineEpoch'];
      final epoch = rawEpoch is num && rawEpoch.toInt() >= 0
          ? rawEpoch.toInt()
          : 0;
      final status = _nonEmptyString(sessionMap?['status']);
      final observed = CrossSessionWakeupGate.computeObservedCompletedTurn(
        totalTurns: totalTurns,
        status: status,
      );
      if (childSid.isNotEmpty && observed > 0) {
        wakeupGate.recordObservation(
          parentSessionId: callerSessionId,
          childNodeId: nodeId,
          childSessionId: childSid,
          observedMainlineEpoch: epoch,
          observedTurnIndex: observed,
        );
        await _sendLocalWakeupControl(
          action: 'observe',
          parentSessionId: callerSessionId,
          childNodeId: nodeId,
          childSessionId: childSid,
          observedMainlineEpoch: epoch,
          observedTurnIndex: observed,
        );
      }
    }
  }

  Future<void> _completeRemoteSyncDispatch({
    required String callerSessionId,
    required String dispatchId,
    required String nodeId,
    String? childSessionId,
    required bool completed,
    int? observedMainlineEpoch,
    int? observedTurnIndex,
  }) async {
    final parked = wakeupGate.completeSyncDispatch(
      dispatchId: dispatchId,
      completed: completed,
      childNodeId: nodeId,
      childSessionId: childSessionId,
      observedMainlineEpoch: observedMainlineEpoch,
      observedTurnIndex: observedTurnIndex,
    );
    await _sendLocalWakeupControl(
      action: 'complete_sync',
      parentSessionId: callerSessionId,
      dispatchId: dispatchId,
      completed: completed,
      childNodeId: nodeId,
      childSessionId: childSessionId,
      observedMainlineEpoch: observedMainlineEpoch,
      observedTurnIndex: observedTurnIndex,
    );
    if (parked != null) {
      _deliverParkedChildCompleted(parked);
    }
  }

  List<Map<String, Object?>> _collectLocalSessionMaps({
    String? projectId,
    String? workspacePath,
    bool? pinned,
  }) {
    final byId = <String, Map<String, Object?>>{};
    final store = _localAcpd?.sessionStore;
    if (store != null) {
      for (final entry in store.indexEntries.values) {
        byId[entry.sessionId] = <String, Object?>{
          'id': entry.sessionId,
          'nodeId': kLocalPhoneNodeId,
          'title': entry.effectiveTitle.trim().isNotEmpty
              ? entry.effectiveTitle.trim()
              : 'Local Session',
          'agentId': entry.agentId,
          'status': 'idle',
          'pinned': entry.pinned,
          if (entry.projectId != null) 'projectId': entry.projectId,
          'workspacePath': entry.workspacePath,
          'entryCount': entry.entryCount,
          'updatedAt': entry.sortTimestamp().toIso8601String(),
        };
      }
      for (final rec in store.records.values) {
        if (byId.containsKey(rec.sessionId)) continue;
        byId[rec.sessionId] = <String, Object?>{
          'id': rec.sessionId,
          'nodeId': kLocalPhoneNodeId,
          'title': rec.effectiveTitle.trim().isNotEmpty
              ? rec.effectiveTitle.trim()
              : 'Local Session',
          'agentId': rec.agentId,
          'status': 'idle',
          'pinned': rec.pinned,
          if (rec.projectId != null) 'projectId': rec.projectId,
          'workspacePath': rec.workspacePath,
          'entryCount': rec.entries.length,
          'updatedAt': rec.sortTimestamp().toIso8601String(),
        };
      }
    }

    final local = _localAcpd?.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        final prev = byId[s.id];
        byId[s.id] = <String, Object?>{
          ...?prev,
          ..._serializeHubSession(s),
          'nodeId': kLocalPhoneNodeId,
          'pinned': prev?['pinned'] ?? s.pinned,
        };
      }
    }

    final list = byId.values.where((s) {
      if (projectId != null && s['projectId'] != projectId) return false;
      if (workspacePath != null && s['workspacePath'] != workspacePath) {
        return false;
      }
      if (pinned != null && (s['pinned'] == true) != pinned) return false;
      return true;
    }).toList();
    _sortByUpdatedAtDesc(list);
    return list;
  }

  McpToolResult _searchLocalSessions({
    required String query,
    String? projectId,
    required int limit,
  }) {
    final tokens = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final store = _localAcpd?.sessionStore;
    final candidates =
        <
          ({
            String sessionId,
            String title,
            String? projectId,
            String workspacePath,
            String agentId,
            DateTime sortTs,
            LocalSessionRecord? loadedRecord,
          })
        >[];
    final seenIds = <String>{};
    if (store != null) {
      for (final entry in store.indexEntries.values) {
        seenIds.add(entry.sessionId);
        candidates.add((
          sessionId: entry.sessionId,
          title: entry.effectiveTitle.trim(),
          projectId: entry.projectId,
          workspacePath: entry.workspacePath,
          agentId: entry.agentId,
          sortTs: entry.sortTimestamp(),
          loadedRecord: store.records[entry.sessionId],
        ));
      }
      for (final rec in store.records.values) {
        if (!seenIds.add(rec.sessionId)) continue;
        candidates.add((
          sessionId: rec.sessionId,
          title: rec.effectiveTitle.trim(),
          projectId: rec.projectId,
          workspacePath: rec.workspacePath,
          agentId: rec.agentId,
          sortTs: rec.sortTimestamp(),
          loadedRecord: rec,
        ));
      }
    }
    candidates.sort((a, b) => b.sortTs.compareTo(a.sortTs));

    final hits = <Map<String, Object?>>[];
    for (final cand in candidates) {
      if (projectId != null && cand.projectId != projectId) continue;
      var matchCount = 0;
      String? bestSnippet;
      String? matchedEntryId;

      if (_matchesAllTokens(cand.title.toLowerCase(), tokens)) {
        matchCount++;
        bestSnippet = cand.title;
      }

      final rec =
          cand.loadedRecord ?? store?.readRecordTransient(cand.sessionId);
      if (rec != null) {
        for (final entry in rec.entries) {
          if (entry['detached'] == true) continue;
          final text = _extractEntrySearchableText(entry);
          if (text.isEmpty) continue;
          if (_matchesAllTokens(text.toLowerCase(), tokens)) {
            matchCount++;
            bestSnippet ??= _buildSnippet(text, tokens.first);
            matchedEntryId ??= entry['id'] as String?;
          }
        }
      }

      if (matchCount > 0) {
        hits.add(<String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': cand.sessionId,
          'sessionTitle': cand.title.isNotEmpty
              ? cand.title
              : 'Local Session',
          if (cand.projectId != null) 'projectId': cand.projectId,
          'workspacePath': cand.workspacePath,
          'activeAgentId': cand.agentId,
          'entryId': ?matchedEntryId,
          'snippet': bestSnippet ?? '',
          'matchCount': matchCount,
          'updatedAt': cand.sortTs.toIso8601String(),
        });
        if (hits.length >= limit) break;
      }
    }

    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'query': query,
      'projectId': ?projectId,
      'totalHits': hits.length,
      'hits': hits,
    });
  }

  McpToolResult _buildReadSessionPayload({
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
    required String scope,
    required String? branchId,
  }) {
    final visibleEntries = rawEntries.where((e) {
      if (scope == 'all_including_detached') return true;
      if (e['detached'] == true) return false;
      if (scope == 'branch' && branchId != null) {
        return e['branchId'] == branchId;
      }
      return e['branchId'] == null;
    }).toList(growable: false);

    final turnIndices = List<int>.filled(visibleEntries.length, 0);
    final turnStartOffsets = <int>[];
    var currentTurn = 0;
    for (var i = 0; i < visibleEntries.length; i++) {
      if (_isMainlineNonHostUserPrompt(visibleEntries[i])) {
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

    final resolvedNodeName = _resolveNodeName(nodeId);
    final payload = <String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      if (resolvedNodeName.isNotEmpty) 'nodeName': resolvedNodeName,
      'scope': scope,
      'branchId': ?branchId,
      'session': header != null
          ? _serializeHubSession(header)
          : <String, Object?>{'id': sessionId, 'nodeId': nodeId},
      'totalEntries': visibleEntries.length,
      'totalTurns': currentTurn,
      'mainlineEpoch': header?.mainlineEpoch ?? 0,
      'returnedFromIndex': startIndex,
      'nextEntryIndex': nextIndex,
      'hasMore': nextIndex < visibleEntries.length,
      'entries': serialized,
    };
    if (includePlan) payload['plan'] = plan;
    if (includeDiffs) {
      payload['diffs'] = _extractDiffSummaries(
        visibleEntries,
        includeContent: false,
        maxChars: 6000,
      );
    }
    return McpToolResult.ok(payload);
  }

  int _countLocalMainlineTurns(String sessionId) {
    final record =
        _localAcpd?.sessionStore.loadRecord(sessionId) ??
        _localAcpd?.sessionStore.records[sessionId];
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
    final List<Map<String, Object?>> rawEntries;
    if (record != null && record.entries.isNotEmpty) {
      rawEntries = record.entries;
    } else if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
    } else {
      return 0;
    }
    var count = 0;
    for (final entry in rawEntries) {
      if (entry['detached'] == true || entry['branchId'] != null) continue;
      if (_isMainlineNonHostUserPrompt(entry)) count++;
    }
    return count;
  }

  int _localMainlineEpoch(String sessionId) {
    final mirrorEpoch =
        _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId)?.header?.mainlineEpoch ??
        0;
    var inventoryEpoch = 0;
    final local = _localAcpd?.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == sessionId) {
          inventoryEpoch = s.mainlineEpoch;
          break;
        }
      }
    }
    return mirrorEpoch >= inventoryEpoch ? mirrorEpoch : inventoryEpoch;
  }

  String _resolveNodeName(String nodeId) {
    if (localNodeIdentity.matchesExplicit(nodeId)) {
      final clean = _getLocalDeviceName().trim();
      return clean.isNotEmpty ? clean : kLocalPhoneNodeName;
    }
    for (final node in _getAllNodes()) {
      if (node.nodeId == nodeId && node.name.trim().isNotEmpty) {
        return node.name.trim();
      }
    }
    return '';
  }

  static ({String? initialPrompt, String? reasoningEffort, McpToolResult? error})
  _parseCreateSessionOptionalArgs(Map<String, Object?> args) {
    String? initialPrompt;
    final rawPrompt = args['initialPrompt'];
    if (rawPrompt != null) {
      if (rawPrompt is! String) {
        return (
          initialPrompt: null,
          reasoningEffort: null,
          error: McpToolResult.error(
            HttpStatus.badRequest,
            'Argument "initialPrompt" must be a string when provided.',
          ),
        );
      }
      final clean = rawPrompt.trim();
      if (clean.isNotEmpty) initialPrompt = clean;
    }

    String? reasoningEffort;
    final rawEffort = args['reasoningEffort'];
    if (rawEffort != null) {
      if (rawEffort is! String) {
        return (
          initialPrompt: null,
          reasoningEffort: null,
          error: McpToolResult.error(
            HttpStatus.badRequest,
            'Argument "reasoningEffort" must be a string when provided.',
          ),
        );
      }
      final clean = rawEffort.trim();
      if (clean.isNotEmpty) {
        if (McpReasoningEffortResolver.isDisablingReasoningEffort(clean)) {
          return (
            initialPrompt: null,
            reasoningEffort: null,
            error: McpToolResult.error(
              HttpStatus.badRequest,
              'Disabling reasoning effort ("$clean") is not allowed. '
              'Choose "low" or above.',
            ),
          );
        }
        reasoningEffort = clean;
      }
    }

    return (
      initialPrompt: initialPrompt,
      reasoningEffort: reasoningEffort,
      error: null,
    );
  }

  static bool _isMainlineNonHostUserPrompt(Map<String, Object?> entry) {
    final t = (entry['type'] as String?) ?? '';
    if (t != 'user_prompt' && t != 'user_message' && t != 'user') {
      return false;
    }
    final turnMeta = entry['turnMeta'];
    if (turnMeta is Map && turnMeta['origin'] == 'host') {
      return false;
    }
    return true;
  }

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
    if (e.detached) 'detached': true,
    if (e.branchId != null) 'branchId': e.branchId,
    if (e.turnMeta != null) 'turnMeta': e.turnMeta!.toJson(),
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
        final combined =
            (raw['output'] as String?) ??
            '${(raw['stdout'] as String?) ?? ''}${(raw['stderr'] as String?) ?? ''}';
        if (combined.isNotEmpty) {
          final (text, truncated) = _truncate(combined, maxChars);
          out['output'] = text;
          if (truncated) out['truncated'] = true;
        }
      }
      return out;
    }

    final rawText =
        (raw['text'] as String?) ?? (raw['content'] as String?) ?? '';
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
    if (rawOutput is Map) return jsonEncode(rawOutput);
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

  static void _sortByUpdatedAtDesc(List<Map<String, Object?>> list) {
    list.sort((a, b) {
      final ta =
          DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb =
          DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });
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

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
