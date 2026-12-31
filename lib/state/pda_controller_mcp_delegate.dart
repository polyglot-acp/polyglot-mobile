import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_session_record.dart';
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
  });

  final LocalAcpdService? _localAcpd;
  final LocalAcpdService Function() _requireLocalAcpd;
  final PdaSessionMirrorStore Function() _getMirrors;
  final HubClientTransport Function() _getTransport;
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
  })
  _sendMessage;

  @override
  String get appVersion => _getAppVersion();

  @override
  bool get isHubConnected => _getTransport().isConnected;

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
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
  }) => _sendMessage(
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    rawInput: prompt,
    sourceNodeId: sourceNodeId,
    sourceSessionId: sourceSessionId,
    notifyParentOnComplete: notifyParentOnComplete,
  );

  @override
  Future<void> sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
  }) => _sendMessage(nodeId: nodeId, sessionId: sessionId, rawInput: prompt);

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) async {
    if (_isDisposed()) return null;
    _subscribeSession(
      kLocalPhoneNodeId,
      sessionId,
      trigger: HubSubscribeTrigger.auto,
    );
    final completer = Completer<String?>();
    var sawActive = false;

    String? extractLastReply() {
      final mirror = _getMirrors().mirrorFor(kLocalPhoneNodeId, sessionId);
      if (mirror != null) {
        for (var i = mirror.entries.length - 1; i >= 0; i--) {
          final e = mirror.entries[i];
          if ((e.type == 'assistant_message' ||
                  e.type == 'agent_message' ||
                  e.type == 'assistant') &&
              e.text.trim().isNotEmpty) {
            return e.text.trim();
          }
        }
      }
      final rec = _localAcpd?.sessionStore.records[sessionId];
      if (rec != null) {
        for (var i = rec.entries.length - 1; i >= 0; i--) {
          final e = rec.entries[i];
          final t = e['type'] as String?;
          final txt = e['text'] as String?;
          if ((t == 'assistant_message' ||
                  t == 'agent_message' ||
                  t == 'assistant') &&
              txt != null &&
              txt.trim().isNotEmpty) {
            return txt.trim();
          }
        }
      }
      return null;
    }

    late final VoidCallback listener;
    listener = () {
      if (completer.isCompleted || _isDisposed()) return;
      final resolved = _resolveRunStatus(kLocalPhoneNodeId, sessionId);
      if (resolved.isActive) {
        sawActive = true;
        return;
      }
      if (sawActive &&
          (resolved.phase == PdaRunPhase.idle ||
              resolved.phase == PdaRunPhase.error)) {
        completer.complete(extractLastReply() ?? '');
      }
    };

    final slice = _sessionListenableFor(kLocalPhoneNodeId, sessionId);
    slice.addListener(listener);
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
    final transport = _getTransport();
    if (!transport.isConnected) {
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
    final waitForTurn =
        toolName == 'polyglot_send_to_session' && args['waitForTurn'] == true;
    final requestedTimeoutSec = args['timeoutSec'] is num
        ? (args['timeoutSec']! as num).toInt()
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
        'args': args,
        'callerNodeId': effectiveCallerNodeId,
        if (callerSessionId != null && callerSessionId.isNotEmpty)
          'callerSessionId': callerSessionId,
        if (nextChain.isNotEmpty) 'delegationChain': nextChain,
      },
    );
    try {
      final ack = await transport.sendCorrelatedRpc(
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
      return PdaMcpToolResult(statusCode: statusCode, body: body);
    } on HubRelayException catch (err) {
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
    }
  }

  @override
  Future<SessionEntriesPageResult?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async {
    final transport = _getTransport();
    if (!transport.isConnected) return null;
    try {
      return await transport.fetchRemoteSessionEntriesPage(
        nodeId: nodeId,
        sessionId: sessionId,
        maxEntries: limit,
      );
    } catch (_) {
      return null;
    }
  }
}
