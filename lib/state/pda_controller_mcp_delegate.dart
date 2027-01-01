import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_session_index.dart';
import 'local_session_record.dart';
import 'pda_direct_transport_router.dart';
import 'pda_mcp_server.dart';
import 'pda_mcp_tool_result.dart';
import 'pda_session_mirror.dart';

/// Standalone [PdaMcpDelegate] adapter bridging [PdaMcpServer] tool calls to
/// narrow callbacks owned by the `PdaController` composition root.
final class PdaControllerMcpDelegate implements PdaMcpDelegate {
  const PdaControllerMcpDelegate({
    required this._localAcpd,
    required this._requireLocalAcpd,
    required this._getMirrors,
    required this._getTransport,
    this._getDirectRouter,
    required this._isDisposed,
    required this._getAppVersion,
    required this._getLocalNodeIdentity,
    required this._getLocalDeviceName,
    required this._getUiMode,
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
    required this._setUiModeFromMcp,
    required this._sendMessage,
    required this.wakeupGate,
    required this._deliverParkedChildCompleted,
  });

  @override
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
  final String Function() _getUiMode;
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
  final Future<Map<String, Object?>> Function({
    required String mode,
    bool force,
  })
  _setUiModeFromMcp;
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

  @override
  String get appVersion => _getAppVersion();

  @override
  bool get isHubConnected =>
      _getTransport().isConnected ||
      (_getDirectRouter?.call().hasAnyDirectLink ?? false);

  @override
  LocalNodeIdentity get localNodeIdentity => _getLocalNodeIdentity();

  @override
  String get localDeviceName => _getLocalDeviceName();

  @override
  String get localWorkspacesDir => _localAcpd?.workspacesDir ?? '';

  @override
  String get uiMode => _getUiMode();

  @override
  List<HubNodeInfo> get allNodes => _getAllNodes();

  @override
  HubNodeInfo? get localNode => _localAcpd?.localNode;

  @override
  Map<String, LocalSessionRecord> get localSessionRecords =>
      _localAcpd?.sessionStore.records ?? const <String, LocalSessionRecord>{};

  @override
  Map<String, LocalSessionIndexEntry> get localSessionIndexEntries =>
      _localAcpd?.sessionStore.indexEntries ??
      const <String, LocalSessionIndexEntry>{};

  @override
  LocalSessionRecord? loadLocalSessionRecord(String sessionId) =>
      _localAcpd?.sessionStore.loadRecord(sessionId);

  @override
  LocalSessionRecord? readLocalSessionRecordTransient(String sessionId) =>
      _localAcpd?.sessionStore.readRecordTransient(sessionId);

  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _getMirrors().mirrorFor(nodeId, sessionId);

  @override
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  ) => _sessionConfigOptionsFor(nodeId, sessionId);

  @override
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      _runtimeStateFor(nodeId, sessionId).plan;

  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {
    _getMirrors().updatePlan(kLocalPhoneNodeId, sessionId, steps);
    _localAcpd?.sessionStore.recordPlanUpdate(sessionId, steps);
  }

  @override
  Future<void> setSessionConfigOption({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) => _setSessionConfig(
    nodeId: nodeId,
    sessionId: sessionId,
    configId: configId,
    value: value,
  );

  @override
  Future<void> addLocalProject({required String rootPath, String? name}) =>
      _addLocalProject(rootPath: rootPath, name: name);

  @override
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
  }) => _createRemoteSession(
    nodeId: nodeId,
    agentId: agentId,
    projectId: projectId,
    workspacePath: workspacePath,
    title: title,
    initialPrompt: initialPrompt,
    reasoningEffort: reasoningEffort,
    bypassPermissions: bypassPermissions,
    parentSessionId: parentSessionId,
    parentNodeId: parentNodeId,
    notifyParentOnComplete: notifyParentOnComplete,
  );

  @override
  Future<void> deleteLocalSession(String sessionId) =>
      _deleteLocalSession(sessionId);

  @override
  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) => _requireLocalAcpd().updateSessionMetadata(
    sessionId: sessionId,
    title: title,
    pinned: pinned,
  );

  @override
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  }) => _setUiModeFromMcp(mode: mode, force: force);

  @override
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

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
  }) => _sendMessage(
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    rawInput: prompt,
    sourceNodeId: sourceNodeId,
    sourceSessionId: sourceSessionId,
    notifyParentOnComplete: notifyParentOnComplete,
    dispatchId: dispatchId,
  );

  @override
  Future<void> sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
  }) => _sendMessage(nodeId: nodeId, sessionId: sessionId, rawInput: prompt);

  @override
  bool isLocalSessionActive(String sessionId) =>
      _resolveRunStatus(kLocalPhoneNodeId, sessionId).isActive;

  @override
  Future<String?> waitForLocalTurnCompletion({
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
          final t = _nonEmptyString(e['type']);
          if (t != 'user_prompt' && t != 'user_message' && t != 'user') {
            continue;
          }
          final tm = e['turnMeta'];
          if (tm is Map && tm['origin'] == 'host') continue;
          count++;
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
    // Evaluate once immediately so a turn that already started or finished
    // during `await sendLocalPrompt` never misses its state edge (`PLG-44`).
    listener();
    try {
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } finally {
      slice.removeListener(listener);
    }
  }

  @override
  Future<PdaMcpToolResult> callRemoteMcpTool({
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
      return PdaMcpToolResult.error(
        HttpStatus.serviceUnavailable,
        'Not connected to Relay Hub.',
      );
    }
    final effectiveCallerNodeId = _getLocalNodeIdentity().effectiveNodeId;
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
      await sendLocalWakeupControl(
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
      return PdaMcpToolResult(statusCode: statusCode, body: body);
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
      return PdaMcpToolResult(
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
        await sendLocalWakeupControl(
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
        await sendLocalWakeupControl(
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

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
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
    await sendLocalWakeupControl(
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

  @override
  Future<SessionEntriesPageResult?> fetchRemoteEntriesFallback({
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

  @override
  ({String? providerId, bool bypassPermissions}) resolveLocalSessionCallerMeta(
    String sessionId,
  ) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) {
      return (providerId: null, bypassPermissions: false);
    }
    final rec =
        _localAcpd?.sessionStore.records[trimmed] ??
        (_localAcpd?.sessionStore.indexEntries.containsKey(trimmed) == true
            ? _localAcpd?.sessionStore.loadRecord(trimmed)
            : null);
    if (rec != null) {
      final agent = rec.agentId.trim();
      return (
        providerId: agent.isNotEmpty ? agent : null,
        bypassPermissions: rec.bypassPermissions,
      );
    }
    final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, trimmed);
    final headerAgent = mirror?.header?.agentId.trim();
    // Fail closed on bypassPermissions when no authoritative local record exists.
    return (
      providerId: (headerAgent != null && headerAgent.isNotEmpty)
          ? headerAgent
          : null,
      bypassPermissions: false,
    );
  }
}
