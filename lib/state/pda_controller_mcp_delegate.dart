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
  String get localDeviceName => _controller.settings.deviceName;

  @override
  String get localWorkspacesDir => _controller._localAcpd?.workspacesDir ?? '';

  @override
  bool get showChainOfThought => _controller.showChainOfThought;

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
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      _controller.runtimeStateFor(nodeId, sessionId).plan;

  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {
    _controller._mirrors.updatePlan(kLocalPhoneNodeId, sessionId, steps);
    _controller._localAcpd?.sessionStore.recordPlanUpdate(sessionId, steps);
  }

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
    bool bypassPermissions = false,
  }) => _controller.createRemoteSession(
    nodeId: nodeId,
    agentId: agentId,
    projectId: projectId,
    workspacePath: workspacePath,
    title: title,
    bypassPermissions: bypassPermissions,
  );

  @override
  Future<void> deleteLocalSession(String sessionId) =>
      _controller._requireLocalAcpd().deleteSession(sessionId);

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
  Future<void> setShowChainOfThought(bool visible) =>
      _controller.setShowChainOfThought(visible);

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
  }) => _controller.sendMessage(
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    rawInput: prompt,
  );

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) => _controller._waitForLocalTurnCompletion(
    sessionId: sessionId,
    timeout: timeout,
  );

  @override
  Future<PdaMcpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) => _controller._callRemoteMcpTool(
    nodeId: nodeId,
    toolName: toolName,
    args: args,
    callerSessionId: callerSessionId,
    delegationChain: delegationChain,
  );

  @override
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) => _controller._fetchRemoteEntriesFallback(
    nodeId: nodeId,
    sessionId: sessionId,
    limit: limit,
  );
}
