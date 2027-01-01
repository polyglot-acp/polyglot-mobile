import 'dart:async';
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
import 'tool_call_normalizer.dart';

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
    final mode = rawMode is String ? rawMode.trim().toLowerCase() : '';
    if (mode != 'room' && mode != 'studio') {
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
    return McpToolResult.ok(
      await setUiModeFromMcp(mode: mode, force: (rawForce as bool?) ?? false),
    );
  }
}

/// Thin Mobile [McpHostDelegate] bridging `polyglot_core`'s [PolyglotMcpRouter]
/// to narrow callbacks owned by `PdaController` (`PLG-74`).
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
    return <String, Object?>{
      'ok': true,
      'connected': _isHubConnected,
      'localNodeId': kLocalPhoneNodeId,
      'localDeviceName': _getLocalDeviceName(),
      'nodes': <Map<String, Object?>>[
        for (final node in _getAllNodes())
          <String, Object?>{
            'nodeId': node.nodeId,
            'name': node.name,
            'platform': node.platform,
            'isLocal': identity.matchesExplicit(node.nodeId),
            'online': node.online,
            'activeSessionCount': node.activeSessionCount,
            'runningSessionCount': node.runningSessionCount,
            'pendingApprovalCount': node.pendingApprovalCount,
            'projects': <Map<String, Object?>>[
              for (final proj in node.projects) _serializeProject(proj),
            ],
            'sessions': <Map<String, Object?>>[
              for (final s in node.sessions) _serializeHubSession(s),
            ],
          },
      ],
    };
  }

  @override
  McpCallerSessionState? resolveCallerSessionState({
    required String sessionId,
    String? branchId,
  }) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return null;
    final isSideBranch = branchId != null && branchId.trim().isNotEmpty;
    final store = _localAcpd?.sessionStore;
    final rec =
        store?.records[sid] ??
        (store?.indexEntries.containsKey(sid) == true
            ? store?.loadRecord(sid)
            : null);
    if (rec != null) {
      final agent = rec.agentId.trim();
      return McpCallerSessionState(
        providerId: agent.isNotEmpty ? agent : null,
        bypassPermissions: isSideBranch ? false : rec.bypassPermissions,
        readOnly: isSideBranch,
      );
    }
    final agent = _getMirrors()
        .mirrorFor(kLocalPhoneNodeId, sid)
        ?.header
        ?.agentId
        .trim();
    return McpCallerSessionState(
      providerId: (agent != null && agent.isNotEmpty) ? agent : null,
      bypassPermissions: false,
      readOnly: isSideBranch,
    );
  }

  @override
  bool hasLocalSession(String sessionId) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return false;
    final store = _localAcpd?.sessionStore;
    if (store != null &&
        (store.indexEntries.containsKey(sid) ||
            store.records.containsKey(sid))) {
      return true;
    }
    final local = _localAcpd?.localNode;
    if (local != null && local.sessions.any((s) => s.id == sid)) return true;
    return _getMirrors().mirrorFor(kLocalPhoneNodeId, sid) != null;
  }

  @override
  String? inferRemoteNodeForSession({
    required String sessionId,
    required String toolName,
  }) {
    final isLocalTaxonomyFile = toolName == 'polyglot_taxonomy_file_session';
    if (isLocalTaxonomyFile && !_isHubConnected) return null;
    final identity = localNodeIdentity;
    final onlineRemotes = <HubNodeInfo>[];
    for (final node in _getAllNodes()) {
      if (identity.matchesExplicit(node.nodeId)) continue;
      if (node.online) onlineRemotes.add(node);
      if (isLocalTaxonomyFile && !node.online) continue;
      if (node.sessions.any((s) => s.id == sessionId)) return node.nodeId;
    }
    if (!isLocalTaxonomyFile && onlineRemotes.length == 1 && _isHubConnected) {
      return onlineRemotes.first.nodeId;
    }
    return null;
  }

  /// Sends a `node.mcp.call` envelope to [nodeId] over direct route or Relay.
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
    final callerNodeId = localNodeIdentity.effectiveNodeId;
    final nextChain = <String>[
      ...delegationChain,
      if (!delegationChain.contains(callerNodeId)) callerNodeId,
    ];
    final cleanCallerSid = _nonEmpty(callerSessionId);
    final waitForTurn =
        toolName == 'polyglot_send_to_session' && args['waitForTurn'] == true;
    final effectiveArgs = Map<String, Object?>.of(args);
    String? dispatchId;
    if (toolName == 'polyglot_send_to_session' && cleanCallerSid != null) {
      dispatchId =
          _nonEmpty(effectiveArgs['dispatchId']) ??
          CrossSessionWakeupGate.generateDispatchId();
      effectiveArgs['dispatchId'] = dispatchId;
      final targetSid = _nonEmpty(effectiveArgs['sessionId']);
      wakeupGate.registerDispatch(
        dispatchId: dispatchId,
        parentSessionId: cleanCallerSid,
        childNodeId: nodeId,
        childSessionId: targetSid,
        waitForTurn: waitForTurn,
      );
      await _sendLocalWakeupControl(
        action: 'register',
        parentSessionId: cleanCallerSid,
        dispatchId: dispatchId,
        waitForTurn: waitForTurn,
        childNodeId: nodeId,
        childSessionId: targetSid,
      );
    }

    final timeoutSec = effectiveArgs['timeoutSec'] is num
        ? (effectiveArgs['timeoutSec']! as num).toInt()
        : 120;
    final timeout = waitForTurn
        ? Duration(seconds: (timeoutSec + 15).clamp(20, 620))
        : const Duration(seconds: 30);
    final env = HubEnvelope(
      type: HubMessageType.nodeMcpCall,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'toolName': toolName,
        'args': effectiveArgs,
        'callerNodeId': callerNodeId,
        'callerSessionId': ?cleanCallerSid,
        if (nextChain.isNotEmpty) 'delegationChain': nextChain,
      },
    );
    var settled = false;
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
      if (cleanCallerSid != null) {
        await _recordRemoteWakeupOutcome(
          toolName: toolName,
          nodeId: nodeId,
          callerSessionId: cleanCallerSid,
          args: effectiveArgs,
          dispatchId: dispatchId,
          waitForTurn: waitForTurn,
          statusCode: statusCode,
          body: body,
        );
        settled = true;
      }
      return McpToolResult(statusCode: statusCode, body: body);
    } on HubRelayException catch (err) {
      if (waitForTurn && dispatchId != null && cleanCallerSid != null) {
        await _completeRemoteSyncDispatch(
          callerSessionId: cleanCallerSid,
          dispatchId: dispatchId,
          nodeId: nodeId,
          completed: false,
        );
        settled = true;
      }
      return McpToolResult.error(
        err.code == 'node_offline'
            ? HttpStatus.serviceUnavailable
            : HttpStatus.badGateway,
        err.message,
        code: err.code,
      );
    } finally {
      if (!settled &&
          waitForTurn &&
          dispatchId != null &&
          cleanCallerSid != null) {
        await _completeRemoteSyncDispatch(
          callerSessionId: cleanCallerSid,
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
  }) => callRemoteMcpTool(
    nodeId: nodeId,
    toolName: toolName,
    args: args,
    callerSessionId: context.callerSessionId,
    delegationChain: context.delegationChain,
  );

  // ---------------------------------------------------------------------------
  // Projects
  // ---------------------------------------------------------------------------

  @override
  Future<McpToolResult> listProjects({bool refreshWorktrees = false}) async {
    final local = _localAcpd?.localNode;
    final projects = <Map<String, Object?>>[
      if (local != null)
        for (final proj in local.projects) _serializeProject(proj),
    ];
    final wsDir = _localAcpd?.workspacesDir.trim() ?? '';
    if (wsDir.isNotEmpty && !projects.any((p) => p['rootPath'] == wsDir)) {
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
      if (!createIfMissing) {
        return McpToolResult.error(
          HttpStatus.notFound,
          'Directory does not exist: $cleanPath',
        );
      }
      try {
        dir.createSync(recursive: true);
      } catch (err) {
        return McpToolResult.error(
          HttpStatus.internalServerError,
          'Failed creating directory "$cleanPath": $err',
        );
      }
    }
    final cleanName = _nonEmpty(name);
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
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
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
    final cleanProject = _nonEmpty(projectId);
    final cleanWs = _nonEmpty(workspacePath);
    final effectiveLimit = (limit ?? 50).clamp(1, 200);
    final localSessions = _collectLocalSessionMaps(
      projectId: cleanProject,
      workspacePath: cleanWs,
      pinned: pinned,
    );
    final identity = localNodeIdentity;

    if (allNodes) {
      final combined = <Map<String, Object?>>[
        for (final s in localSessions)
          <String, Object?>{
            ...s,
            'nodeName': kLocalPhoneNodeName,
            'isLocal': true,
          },
        for (final node in _getAllNodes())
          if (!identity.matchesExplicit(node.nodeId))
            for (final s in node.sessions)
              if ((cleanProject == null || s.projectId == cleanProject) &&
                  (cleanWs == null || s.workspacePath == cleanWs) &&
                  (pinned == null || s.pinned == pinned))
                <String, Object?>{
                  ..._serializeHubSession(s),
                  'nodeId': node.nodeId,
                  'nodeName': node.name,
                  'isLocal': false,
                },
      ];
      _sortByUpdatedAtDesc(combined);
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'nodeId': 'all',
        'total': combined.length,
        'sessions': combined.take(effectiveLimit).toList(growable: false),
      });
    }

    final remoteNodesSummary = <Map<String, Object?>>[
      for (final node in _getAllNodes())
        if (!identity.matchesExplicit(node.nodeId) && node.online)
          <String, Object?>{
            'nodeId': node.nodeId,
            'name': node.name,
            'platform': node.platform,
            'sessionCount': node.sessions.length,
            'recentSessions': node.sessions
                .take(5)
                .map(_serializeHubSession)
                .toList(growable: false),
          },
    ];
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'total': localSessions.length,
      'sessions': localSessions.take(effectiveLimit).toList(growable: false),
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
    final cleanPrompt = _nonEmpty(initialPrompt);
    final cleanEffort = _nonEmpty(reasoningEffort) ?? _nonEmpty(thoughtLevel);
    if (cleanEffort != null &&
        McpReasoningEffortResolver.isDisablingReasoningEffort(cleanEffort)) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Disabling reasoning effort ("$cleanEffort") is not allowed. '
        'Choose "low" or above.',
      );
    }
    final wsPath = _nonEmpty(workspacePath);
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
        agentId: _nonEmpty(agentId),
        projectId: _nonEmpty(projectId),
        workspacePath: wsPath,
        title: _nonEmpty(title),
        reasoningEffort: cleanEffort,
        bypassPermissions: bypassPermissions,
        parentSessionId: callerSessionId,
        parentNodeId: effectiveCallerNode,
        notifyParentOnComplete: notifyParent,
      );
      if (cleanPrompt != null) {
        await _sendMessage(
          nodeId: kLocalPhoneNodeId,
          sessionId: created.id,
          rawInput: cleanPrompt,
          sourceNodeId: effectiveCallerNode,
          sourceSessionId: callerSessionId,
          notifyParentOnComplete: notifyParent,
        );
      }
      return McpToolResult.created(<String, Object?>{
        'ok': true,
        'sessionId': created.id,
        'dispatched': cleanPrompt != null,
        'nodeId': kLocalPhoneNodeId,
        'session': _serializeHubSession(created),
      });
    } catch (err) {
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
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
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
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
      return McpToolResult.error(HttpStatus.internalServerError, '$err');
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
    final record = _loadLocalRecord(sessionId);
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
    final header = _resolveLocalHeader(sessionId, mirror: mirror, record: record);
    if (record == null && mirror == null && header == null) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    final rawEntries = _rawEntriesFor(record: record, mirror: mirror);
    final livePlan = _runtimeStateFor(kLocalPhoneNodeId, sessionId).plan;
    final effectivePlan = livePlan.isNotEmpty
        ? livePlan
        : (record?.plan ?? const <Map<String, Object?>>[]);
    final normalizedScope = scope.trim().toLowerCase();
    final cleanBranchId = _nonEmpty(branchId);
    final visible = rawEntries.where((e) {
      if (normalizedScope == 'all_including_detached') return true;
      if (e['detached'] == true) return false;
      if (normalizedScope == 'branch' && cleanBranchId != null) {
        return e['branchId'] == cleanBranchId;
      }
      return e['branchId'] == null;
    }).toList(growable: false);

    final turnIndices = List<int>.filled(visible.length, 0);
    final turnStarts = <int>[];
    var totalTurns = 0;
    for (var i = 0; i < visible.length; i++) {
      if (_isMainlineUserPrompt(visible[i])) {
        totalTurns++;
        turnStarts.add(i);
      }
      turnIndices[i] = totalTurns;
    }

    final effectiveTail = (tailTurns ?? 12).clamp(1, 100);
    final effectiveMax = (maxEntries ?? 80).clamp(1, 200);
    final effectiveChars = (maxCharsPerEntry ?? 8000).clamp(256, 32000);
    final startIndex = fromEntry != null
        ? fromEntry.clamp(0, visible.length)
        : (turnStarts.length > effectiveTail
              ? turnStarts[turnStarts.length - effectiveTail]
              : 0);

    final serialized = <Map<String, Object?>>[];
    var nextIndex = startIndex;
    for (var i = startIndex; i < visible.length; i++) {
      nextIndex = i + 1;
      final raw = visible[i];
      final type = (raw['type'] as String?) ?? '';
      if (!includeThoughts && isThoughtTranscriptEntryType(type)) continue;
      if (isShellTranscriptEntryType(type) && raw['sharedWithAgent'] == false) {
        continue;
      }
      serialized.add(
        _serializeEntry(
          raw,
          index: i,
          turnIndex: turnIndices[i],
          includeToolOutput: includeToolOutput,
          maxChars: effectiveChars,
        ),
      );
      if (serialized.length >= effectiveMax) break;
    }

    final hasMore = nextIndex < visible.length;
    final cleanCaller = _nonEmpty(callerSessionId);
    final isLocalCaller =
        !isRemoteCaller &&
        (callerNodeId == null ||
            callerNodeId.trim().isEmpty ||
            localNodeIdentity.matchesExplicit(callerNodeId));
    if (isLocalCaller &&
        cleanCaller != null &&
        cleanCaller != sessionId &&
        (normalizedScope.isEmpty || normalizedScope == 'mainline') &&
        !hasMore) {
      final mainlineEpoch = _localMainlineEpoch(sessionId);
      final effectiveStatus =
          _resolveRunStatus(kLocalPhoneNodeId, sessionId).isActive
          ? 'running'
          : header?.status;
      final observed = CrossSessionWakeupGate.computeObservedCompletedTurn(
        totalTurns: totalTurns,
        status: effectiveStatus,
      );
      if (observed > 0) {
        wakeupGate.recordObservation(
          parentSessionId: cleanCaller,
          childNodeId: '',
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observed,
        );
        await _sendLocalWakeupControl(
          action: 'observe',
          parentSessionId: cleanCaller,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observed,
        );
      }
    }

    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'scope': normalizedScope.isEmpty ? 'mainline' : normalizedScope,
      'branchId': ?cleanBranchId,
      'session': header != null
          ? _serializeHubSession(header)
          : <String, Object?>{'id': sessionId, 'nodeId': kLocalPhoneNodeId},
      'totalEntries': visible.length,
      'totalTurns': totalTurns,
      'mainlineEpoch': header?.mainlineEpoch ?? 0,
      'returnedFromIndex': startIndex,
      'nextEntryIndex': nextIndex,
      'hasMore': hasMore,
      'entries': serialized,
      if (includePlan) 'plan': effectivePlan,
      if (includeDiffs)
        'diffs': _extractDiffSummaries(
          visible,
          includeContent: false,
          maxChars: 6000,
        ),
    });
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
    final cleanProject = _nonEmpty(projectId);
    final effectiveLimit = (limit ?? 20).clamp(1, 100);
    final localHits = _searchLocalSessions(
      query: cleanQuery,
      projectId: cleanProject,
      limit: effectiveLimit,
    );
    if (!allNodes) {
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'nodeId': kLocalPhoneNodeId,
        'query': cleanQuery,
        'projectId': ?cleanProject,
        'totalHits': localHits.length,
        'hits': localHits,
      });
    }

    final combined = List<Map<String, Object?>>.of(localHits);
    final remoteNodes = _getAllNodes()
        .where((n) => localNodeIdentity.isRemote(n.nodeId) && n.online)
        .toList(growable: false);
    if (remoteNodes.isNotEmpty && _isHubConnected) {
      final remoteArgs = <String, Object?>{
        'query': cleanQuery,
        'projectId': ?cleanProject,
        'limit': effectiveLimit,
        'scope': scope,
        if (_nonEmpty(branchId) != null) 'branchId': _nonEmpty(branchId),
      };
      final results = await Future.wait(
        remoteNodes.map(
          (node) => callRemoteMcpTool(
            nodeId: node.nodeId,
            toolName: 'polyglot_search_sessions',
            args: remoteArgs,
            callerSessionId: callerSessionId,
          ).then((res) => (node: node, res: res)),
        ),
      );
      for (final item in results) {
        if (!item.res.isSuccess) continue;
        final rawHits = item.res.body['hits'];
        if (rawHits is! List) continue;
        for (final h in rawHits.whereType<Map<Object?, Object?>>()) {
          combined.add(<String, Object?>{
            ...h.map((k, v) => MapEntry(k.toString(), v)),
            'nodeId': item.node.nodeId,
            'nodeName': item.node.name,
          });
        }
      }
    }
    _sortByUpdatedAtDesc(combined);
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': 'all',
      'query': cleanQuery,
      'totalHits': combined.length,
      'hits': combined.take(effectiveLimit).toList(growable: false),
    });
  }

  @override
  Future<McpToolResult> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  }) async {
    final record = _loadLocalRecord(sessionId);
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
    if (record == null && mirror == null) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    final diffs = _extractDiffSummaries(
      _rawEntriesFor(record: record, mirror: mirror),
      includeContent: includeContent,
      maxChars: (maxCharsPerDiff ?? 6000).clamp(256, 24000),
    );
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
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
    var targetSid = _nonEmpty(sessionId);
    final cleanCallerNode = _nonEmpty(callerNodeId);
    final hasRemoteCallerNode =
        cleanCallerNode != null && localNodeIdentity.isRemote(cleanCallerNode);
    final effectiveIsRemote = isRemoteCaller || hasRemoteCallerNode;
    final cleanCallerSid = _nonEmpty(callerSessionId);
    final effectiveDispatchId =
        _nonEmpty(dispatchId) ??
        ((cleanCallerSid != null && !effectiveIsRemote)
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
    if (targetSid == null) {
      try {
        final created = await _createRemoteSession(
          nodeId: kLocalPhoneNodeId,
          agentId: _nonEmpty(agentId),
          projectId: _nonEmpty(projectId),
          workspacePath: _nonEmpty(workspacePath),
          title: _nonEmpty(title),
          bypassPermissions: effectiveBypassPermissions ?? false,
          parentSessionId: cleanCallerSid,
          parentNodeId: hasRemoteCallerNode ? cleanCallerNode : null,
          notifyParentOnComplete: notifyParent,
        );
        targetSid = created.id;
        createdNew = true;
      } catch (err) {
        return McpToolResult.error(
          HttpStatus.internalServerError,
          'Failed creating target local session: $err',
        );
      }
    } else if (!hasLocalSession(targetSid)) {
      return McpToolResult.error(
        HttpStatus.notFound,
        'Target session not found: $targetSid',
      );
    }

    final baseTurns = _countLocalMainlineTurns(targetSid);
    final isLocalParentDispatch =
        cleanCallerSid != null &&
        !effectiveIsRemote &&
        effectiveDispatchId != null;
    if (isLocalParentDispatch) {
      wakeupGate.registerDispatch(
        dispatchId: effectiveDispatchId,
        parentSessionId: cleanCallerSid,
        childNodeId: '',
        childSessionId: targetSid,
        waitForTurn: waitForTurn,
      );
      await _sendLocalWakeupControl(
        action: 'register',
        parentSessionId: cleanCallerSid,
        dispatchId: effectiveDispatchId,
        waitForTurn: waitForTurn,
        childSessionId: targetSid,
      );
    }

    try {
      await _sendMessage(
        nodeId: kLocalPhoneNodeId,
        sessionId: targetSid,
        rawInput: prompt.trim(),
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
          childSessionId: targetSid,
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
      try {
        reply = await _waitForLocalTurnCompletion(
          sessionId: targetSid,
          timeout: Duration(seconds: (timeoutSec ?? 120).clamp(5, 600)),
          baseTurnCount: baseTurns,
        );
        final currentTurns = _countLocalMainlineTurns(targetSid);
        completed = reply != null && currentTurns > baseTurns;
        childTurnIndex = completed ? currentTurns : null;
        childMainlineEpoch = childTurnIndex != null
            ? _localMainlineEpoch(targetSid)
            : null;
      } finally {
        if (isLocalParentDispatch) {
          wakeupGate.completeSyncDispatch(
            dispatchId: effectiveDispatchId,
            completed: completed,
            childNodeId: '',
            childSessionId: targetSid,
            observedMainlineEpoch: childMainlineEpoch,
            observedTurnIndex: childTurnIndex,
          );
          await _sendLocalWakeupControl(
            action: 'complete_sync',
            parentSessionId: cleanCallerSid,
            dispatchId: effectiveDispatchId,
            completed: completed,
            childSessionId: targetSid,
            observedMainlineEpoch: childMainlineEpoch,
            observedTurnIndex: childTurnIndex,
          );
        }
      }
    }

    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'sessionId': targetSid,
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
  // ADR 0007 Mobile Side-Branch Tools (PLG-74)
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
    final configuredIds =
        (_localAcpd?.localNode?.agents ?? const <HubRemoteAgent>[])
            .map((a) => a.id.trim())
            .where((id) => id.isNotEmpty)
            .toSet();
    final specs = <PdaBranchTargetSpec>[];
    for (final raw in targets) {
      final aid = _nonEmpty(raw['agentProfileId']);
      if (aid == null) continue;
      if (configuredIds.isNotEmpty && !configuredIds.contains(aid)) {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Unknown or unconfigured agentProfileId "$aid". '
          'Available agents: ${configuredIds.join(', ')}.',
        );
      }
      final overrides = <String, String>{};
      if (raw['configOverrides'] is Map) {
        for (final e in (raw['configOverrides']! as Map).entries) {
          final k = e.key?.toString().trim() ?? '';
          final v = e.value?.toString().trim() ?? '';
          if (k.isNotEmpty && v.isNotEmpty) overrides[k] = v;
        }
      }
      specs.add(
        PdaBranchTargetSpec(
          agentProfileId: aid,
          title: _nonEmpty(raw['title']),
          bypassPermissions: raw['bypassPermissions'] == true,
          configOverrides: overrides,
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

    final cleanPolicy = _nonEmpty(returnPolicy)?.toLowerCase();
    final effectivePolicy =
        (cleanPolicy == 'direct' ||
            cleanPolicy == 'manual' ||
            cleanPolicy == 'agent_decided')
        ? cleanPolicy!
        : (autoLand == true ? 'direct' : 'manual');
    final effectiveAutoLand = autoLand ?? (effectivePolicy == 'direct');

    try {
      final branches = await _requireLocalAcpd().broadcastBranches(
        sessionId: sessionId,
        prompt: prompt,
        targets: specs,
        anchorEntryId: _nonEmpty(anchorEntryId),
        autoLand: effectiveAutoLand,
        returnPolicy: effectivePolicy,
        fanoutDepth: fanoutDepth,
      );
      _getMirrors().mergeSideBranches(kLocalPhoneNodeId, sessionId, branches);
      _syncKeepAliveWorkload?.call();

      var timedOut = false;
      if (waitForCompletion && branches.isNotEmpty) {
        timedOut = await _waitForLocalBranchesSettled(
          sessionId: sessionId,
          branchIds: branches.map((b) => b.branchId).toSet(),
          timeout: Duration(seconds: (timeoutSec ?? 120).clamp(5, 300)),
        );
      }

      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'mainlineEpoch': _localMainlineEpoch(sessionId),
        'returnPolicy': effectivePolicy,
        if (waitForCompletion) 'waitedForCompletion': true,
        if (timedOut) 'timedOut': true,
        'branches': _projectFanoutBranches(
          sessionId: sessionId,
          createdBranches: branches,
          waitForCompletion: waitForCompletion,
        ),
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
        landedBy: _nonEmpty(landedBy) ?? 'agent',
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

  LocalSessionRecord? _loadLocalRecord(String sessionId) =>
      _localAcpd?.sessionStore.loadRecord(sessionId) ??
      _localAcpd?.sessionStore.records[sessionId];

  HubRemoteSession? _resolveLocalHeader(
    String sessionId, {
    required RemoteSessionMirror? mirror,
    required LocalSessionRecord? record,
  }) {
    if (mirror?.header != null) return mirror!.header;
    final local = _localAcpd?.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == sessionId) return s;
      }
    }
    if (record == null) return null;
    return HubRemoteSession(
      id: record.sessionId,
      nodeId: kLocalPhoneNodeId,
      title: record.effectiveTitle.trim().isNotEmpty
          ? record.effectiveTitle.trim()
          : 'Local Session',
      agentId: record.agentId,
      status: 'idle',
      workspacePath: record.workspacePath,
      projectId: record.projectId,
      entryCount: record.entries.length,
      updatedAt: record.sortTimestamp(),
    );
  }

  List<Map<String, Object?>> _rawEntriesFor({
    required LocalSessionRecord? record,
    required RemoteSessionMirror? mirror,
  }) {
    if (record != null && record.entries.isNotEmpty) return record.entries;
    if (mirror != null && mirror.entries.isNotEmpty) {
      return mirror.entries.map(_mirrorEntryToRawMap).toList(growable: false);
    }
    return const <Map<String, Object?>>[];
  }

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
      return branchIds.every((id) {
        final b = byId[id];
        return b != null && (!b.isActive || !b.isRunning);
      });
    }

    if (allSettled()) return false;
    final completer = Completer<bool>();
    void listener() {
      if (!completer.isCompleted && !_isDisposed() && allSettled()) {
        completer.complete(false);
      }
    }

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
    final latestById = <String, PdaSideBranch>{
      for (final b in _getMirrors().sideBranchesFor(
        kLocalPhoneNodeId,
        sessionId,
      ))
        b.branchId: b,
    };
    return createdBranches
        .map((created) {
          final b = latestById[created.branchId] ?? created;
          final reply = waitForCompletion
              ? _extractLastReply(sessionId, branchId: b.branchId)
              : null;
          return <String, Object?>{
            'branchId': b.branchId,
            'anchorEntryId': b.anchorEntryId,
            'agentProfileId': b.agentProfileId,
            'status': b.status,
            'mainlineEpoch': b.mainlineEpoch,
            if (b.title != null) 'title': b.title,
            if (b.summaryEntryId != null) 'summaryEntryId': b.summaryEntryId,
            if (b.mergeGroupId != null) 'mergeGroupId': b.mergeGroupId,
            if (b.returnPolicy != null) 'returnPolicy': b.returnPolicy,
            if (b.landedBy != null) 'landedBy': b.landedBy,
            if (b.turnStatus != null) 'turnStatus': b.turnStatus,
            'hasUnlandedUpdates': b.hasUnlandedUpdates,
            if (b.createdAt != null) 'createdAt': b.createdAt,
            if (b.updatedAt != null) 'updatedAt': b.updatedAt,
            if (reply != null && reply.isNotEmpty) 'reply': reply,
          };
        })
        .toList(growable: false);
  }

  String? _extractLastReply(String sessionId, {String? branchId}) {
    final entries = _rawEntriesFor(
      record: _localAcpd?.sessionStore.getLoadedRecord(sessionId),
      mirror: _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId),
    );
    for (var i = entries.length - 1; i >= 0; i--) {
      final e = entries[i];
      if (e['detached'] == true || e['branchId'] != branchId) continue;
      if (branchId == null &&
          e['turnMeta'] is Map &&
          (e['turnMeta']! as Map)['origin'] == 'host') {
        continue;
      }
      final type = (e['type'] as String?) ?? '';
      if (isAssistantTranscriptEntryType(type)) {
        final txt = _nonEmpty(e['text']);
        if (txt != null) return txt;
      }
      if (branchId == null && isUserTranscriptEntryType(type)) break;
    }
    return null;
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
    var sawStart = false;
    void listener() {
      if (completer.isCompleted || _isDisposed()) return;
      if (_countLocalMainlineTurns(sessionId) > baseTurnCount) sawStart = true;
      final resolved = _resolveRunStatus(kLocalPhoneNodeId, sessionId);
      final rt = _runtimeStateFor(kLocalPhoneNodeId, sessionId);
      if (rt.isQueuePaused && !sawStart && !resolved.isActive) {
        completer.complete(null);
        return;
      }
      if (sawStart &&
          !resolved.isActive &&
          (resolved.phase == PdaRunPhase.idle ||
              resolved.phase == PdaRunPhase.error)) {
        completer.complete(_extractLastReply(sessionId) ?? '');
      }
    }

    final slice = _sessionListenableFor(kLocalPhoneNodeId, sessionId);
    slice.addListener(listener);
    listener();
    try {
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } finally {
      slice.removeListener(listener);
    }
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

  Future<void> _recordRemoteWakeupOutcome({
    required String toolName,
    required String nodeId,
    required String callerSessionId,
    required Map<String, Object?> args,
    required String? dispatchId,
    required bool waitForTurn,
    required int statusCode,
    required Map<String, Object?> body,
  }) async {
    final isOk = statusCode >= 200 && statusCode < 300;
    final sessionMap = body['session'] is Map ? body['session']! as Map : null;
    if (toolName == 'polyglot_send_to_session' && dispatchId != null) {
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
      final childSid =
          _nonEmpty(body['sessionId']) ??
          _nonEmpty(sessionMap?['id']) ??
          _nonEmpty(args['sessionId']);
      final turnIdx = body['childTurnIndex'] is num
          ? (body['childTurnIndex']! as num).toInt()
          : null;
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

    if (toolName == 'polyglot_read_session' && isOk) {
      final scope = _nonEmpty(args['scope'])?.toLowerCase();
      if ((scope != null && scope != 'mainline') || body['hasMore'] == true) {
        return;
      }
      final childSid =
          _nonEmpty(sessionMap?['id']) ?? _nonEmpty(args['id']) ?? '';
      final totalTurns = body['totalTurns'] is num
          ? (body['totalTurns']! as num).toInt()
          : 0;
      final rawEpoch = body['mainlineEpoch'] ?? sessionMap?['mainlineEpoch'];
      final epoch = rawEpoch is num && rawEpoch.toInt() >= 0
          ? rawEpoch.toInt()
          : 0;
      final observed = CrossSessionWakeupGate.computeObservedCompletedTurn(
        totalTurns: totalTurns,
        status: _nonEmpty(sessionMap?['status']),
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
    if (parked != null) _deliverParkedChildCompleted(parked);
  }

  List<Map<String, Object?>> _collectLocalSessionMaps({
    String? projectId,
    String? workspacePath,
    bool? pinned,
  }) {
    final byId = <String, Map<String, Object?>>{};
    final store = _localAcpd?.sessionStore;
    if (store != null) {
      for (final e in store.indexEntries.values) {
        byId[e.sessionId] = <String, Object?>{
          'id': e.sessionId,
          'nodeId': kLocalPhoneNodeId,
          'title': e.effectiveTitle.trim().isNotEmpty
              ? e.effectiveTitle.trim()
              : 'Local Session',
          'agentId': e.agentId,
          'status': 'idle',
          'pinned': e.pinned,
          if (e.projectId != null) 'projectId': e.projectId,
          'workspacePath': e.workspacePath,
          'entryCount': e.entryCount,
          'updatedAt': e.sortTimestamp().toIso8601String(),
        };
      }
      for (final r in store.records.values) {
        byId.putIfAbsent(
          r.sessionId,
          () => <String, Object?>{
            'id': r.sessionId,
            'nodeId': kLocalPhoneNodeId,
            'title': r.effectiveTitle.trim().isNotEmpty
                ? r.effectiveTitle.trim()
                : 'Local Session',
            'agentId': r.agentId,
            'status': 'idle',
            'pinned': r.pinned,
            if (r.projectId != null) 'projectId': r.projectId,
            'workspacePath': r.workspacePath,
            'entryCount': r.entries.length,
            'updatedAt': r.sortTimestamp().toIso8601String(),
          },
        );
      }
    }
    for (final s in _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[]) {
      final prev = byId[s.id];
      byId[s.id] = <String, Object?>{
        ...?prev,
        ..._serializeHubSession(s),
        'nodeId': kLocalPhoneNodeId,
        'pinned': prev?['pinned'] ?? s.pinned,
      };
    }
    final list = byId.values
        .where(
          (s) =>
              (projectId == null || s['projectId'] == projectId) &&
              (workspacePath == null || s['workspacePath'] == workspacePath) &&
              (pinned == null || (s['pinned'] == true) == pinned),
        )
        .toList();
    _sortByUpdatedAtDesc(list);
    return list;
  }

  List<Map<String, Object?>> _searchLocalSessions({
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
    if (store == null) return const <Map<String, Object?>>[];
    final candidates =
        <
          ({
            String id,
            String title,
            String? projectId,
            String workspacePath,
            String agentId,
            DateTime sortTs,
            LocalSessionRecord? loaded,
          })
        >[
          for (final e in store.indexEntries.values)
            (
              id: e.sessionId,
              title: e.effectiveTitle.trim(),
              projectId: e.projectId,
              workspacePath: e.workspacePath,
              agentId: e.agentId,
              sortTs: e.sortTimestamp(),
              loaded: store.records[e.sessionId],
            ),
          for (final r in store.records.values)
            if (!store.indexEntries.containsKey(r.sessionId))
              (
                id: r.sessionId,
                title: r.effectiveTitle.trim(),
                projectId: r.projectId,
                workspacePath: r.workspacePath,
                agentId: r.agentId,
                sortTs: r.sortTimestamp(),
                loaded: r,
              ),
        ]..sort((a, b) => b.sortTs.compareTo(a.sortTs));

    final hits = <Map<String, Object?>>[];
    for (final c in candidates) {
      if (projectId != null && c.projectId != projectId) continue;
      var matches = 0;
      String? snippet;
      String? entryId;
      if (_matchesAll(c.title.toLowerCase(), tokens)) {
        matches++;
        snippet = c.title;
      }
      final rec = c.loaded ?? store.readRecordTransient(c.id);
      if (rec != null) {
        for (final entry in rec.entries) {
          if (entry['detached'] == true) continue;
          final text = _searchableText(entry);
          if (text.isNotEmpty && _matchesAll(text.toLowerCase(), tokens)) {
            matches++;
            snippet ??= _buildSnippet(text, tokens.first);
            entryId ??= entry['id'] as String?;
          }
        }
      }
      if (matches > 0) {
        hits.add(<String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': c.id,
          'sessionTitle': c.title.isNotEmpty ? c.title : 'Local Session',
          if (c.projectId != null) 'projectId': c.projectId,
          'workspacePath': c.workspacePath,
          'activeAgentId': c.agentId,
          'entryId': ?entryId,
          'snippet': snippet ?? '',
          'matchCount': matches,
          'updatedAt': c.sortTs.toIso8601String(),
        });
        if (hits.length >= limit) break;
      }
    }
    return hits;
  }

  int _countLocalMainlineTurns(String sessionId) {
    final entries = _rawEntriesFor(
      record: _loadLocalRecord(sessionId),
      mirror: _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId),
    );
    var count = 0;
    for (final e in entries) {
      if (isMainlineRawTranscriptEntry(e) && _isMainlineUserPrompt(e)) count++;
    }
    return count;
  }

  int _localMainlineEpoch(String sessionId) {
    var epoch =
        _getMirrors()
            .mirrorFor(kLocalPhoneNodeId, sessionId)
            ?.header
            ?.mainlineEpoch ??
        0;
    for (final s in _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[]) {
      if (s.id == sessionId && s.mainlineEpoch > epoch) {
        epoch = s.mainlineEpoch;
      }
    }
    return epoch;
  }

  static bool _isMainlineUserPrompt(Map<String, Object?> entry) =>
      isUserTranscriptEntryType((entry['type'] as String?) ?? '') &&
      !(entry['turnMeta'] is Map &&
          (entry['turnMeta']! as Map)['origin'] == 'host');

  static Map<String, Object?> _serializeProject(HubRemoteProject proj) =>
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
      };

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
    'sharedWithAgent': e.sharedWithAgent,
    if (e.detached) 'detached': true,
    if (e.branchId != null) 'branchId': e.branchId,
    if (e.turnMeta != null) 'turnMeta': e.turnMeta!.toJson(),
    'timestamp': e.timestamp.toUtc().toIso8601String(),
  };

  static Map<String, Object?> _serializeEntry(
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
        final rawOut = extractToolCallOutput(
          existingOutput: raw['output'] as String?,
          rawOutput: raw['rawOutput'],
          content: raw['content'],
        );
        if (rawOut != null && rawOut.isNotEmpty) {
          final (text, truncated) = _truncate(rawOut, maxChars);
          out['output'] = text;
          if (truncated) out['truncated'] = true;
        }
      }
      return out;
    }
    if (isShellTranscriptEntryType(type)) {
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
    final (text, truncated) = _truncate((raw['text'] as String?) ?? '', maxChars);
    out['text'] = text;
    if (truncated) out['truncated'] = true;
    return out;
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
        if (item is! Map || item['type'] != 'diff') continue;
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

  static String _searchableText(Map<String, Object?> raw) {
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

  static bool _matchesAll(String haystackLower, List<String> tokens) =>
      tokens.every(haystackLower.contains);

  static String _buildSnippet(String text, String firstTokenLower) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final idx = clean.toLowerCase().indexOf(firstTokenLower);
    if (idx < 0 || clean.length <= 160) {
      return clean.length <= 160 ? clean : '${clean.substring(0, 159)}…';
    }
    final start = (idx - 50).clamp(0, clean.length);
    final end = (start + 160).clamp(start, clean.length);
    return '${start > 0 ? '…' : ''}${clean.substring(start, end)}${end < clean.length ? '…' : ''}';
  }

  static (String, bool) _truncate(String input, int maxChars) =>
      input.length <= maxChars
      ? (input, false)
      : ('${input.substring(0, maxChars)}\n…[truncated]', true);

  static String? _nonEmpty(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
