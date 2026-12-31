part of 'pda_controller.dart';

final class _PdaControllerMcpDelegate implements PdaMcpDelegate {
  const _PdaControllerMcpDelegate(this._controller);

  final PdaController _controller;

  @override
  String get appVersion {
    final v = _controller.selfUpdater.localVersion.versionName.trim();
    return v.isNotEmpty ? v : '0.1.0';
  }

  @override
  bool get isHubConnected => _controller.isConnected;

  @override
  LocalNodeIdentity get localNodeIdentity => _controller.localNodeIdentity;

  @override
  String get localDeviceName => _controller.settings.deviceName;

  @override
  String get localWorkspacesDir => _controller._localAcpd?.workspacesDir ?? '';

  @override
  String get uiMode => _controller.uiMode;

  @override
  List<HubNodeInfo> get allNodes => _controller.nodes;

  @override
  HubNodeInfo? get localNode => _controller.localNode;

  @override
  Map<String, LocalSessionRecord> get localSessionRecords =>
      _controller._localAcpd?.sessionStore.records ??
      const <String, LocalSessionRecord>{};

  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _controller.mirrorFor(nodeId, sessionId);

  @override
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  ) => _controller.sessionConfigOptionsFor(nodeId, sessionId);

  @override
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      _controller.runtimeStateFor(nodeId, sessionId).plan;

  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {
    _controller._mirrors.updatePlan(kLocalPhoneNodeId, sessionId, steps);
    _controller._localAcpd?.sessionStore.recordPlanUpdate(sessionId, steps);
  }

  @override
  Future<void> setSessionConfigOption({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) => _controller.setSessionConfig(
    nodeId: nodeId,
    sessionId: sessionId,
    configId: configId,
    value: value,
  );

  @override
  Future<void> addLocalProject({required String rootPath, String? name}) =>
      _controller.addLocalProject(rootPath: rootPath, name: name);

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
  }) => _controller.createRemoteSession(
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
  Future<void> deleteLocalSession(String sessionId) async {
    await _controller._requireLocalAcpd().deleteSession(sessionId);
    _controller._mirrors.removeMirror(kLocalPhoneNodeId, sessionId);
    _controller._clearAckedConfigOverridesForSession(
      kLocalPhoneNodeId,
      sessionId,
    );
    _controller._syncKeepAliveWorkload();
  }

  @override
  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) => _controller._requireLocalAcpd().updateSessionMetadata(
    sessionId: sessionId,
    title: title,
    pinned: pinned,
  );

  @override
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  }) => _controller.setUiModeFromMcp(
    mode: mode,
    force: force,
  );

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
  }) => _controller.sendMessage(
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
  }) => _controller.sendMessage(
    nodeId: nodeId,
    sessionId: sessionId,
    rawInput: prompt,
  );

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) async {
    if (_controller._disposed) return null;
    _controller.subscribeSession(
      kLocalPhoneNodeId,
      sessionId,
      trigger: HubSubscribeTrigger.auto,
    );
    final completer = Completer<String?>();
    var sawActive = false;

    String? extractLastReply() {
      final mirror = _controller._mirrors.mirrorFor(
        kLocalPhoneNodeId,
        sessionId,
      );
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
      final rec = _controller._localAcpd?.sessionStore.records[sessionId];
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
      if (completer.isCompleted || _controller._disposed) return;
      final resolved = _controller.resolveRunStatus(
        kLocalPhoneNodeId,
        sessionId,
      );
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

    final slice = _controller.sessionListenableFor(
      kLocalPhoneNodeId,
      sessionId,
    );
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
    if (!_controller._transport.isConnected) {
      return PdaMcpToolResult.error(
        HttpStatus.serviceUnavailable,
        'Not connected to Relay Hub.',
      );
    }
    final effectiveCallerNodeId = _controller.localNodeIdentity.effectiveNodeId;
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
      final ack = await _controller._transport.sendCorrelatedRpc(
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
    if (!_controller._transport.isConnected) return null;
    try {
      return await _controller._transport.fetchRemoteSessionEntriesPage(
        nodeId: nodeId,
        sessionId: sessionId,
        maxEntries: limit,
      );
    } catch (_) {
      return null;
    }
  }
}
