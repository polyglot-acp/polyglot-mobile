import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_result.dart';

/// Shared boundary fake for [PdaMcpDelegate].
final class FakeMcpDelegate implements PdaMcpDelegate {
  FakeMcpDelegate({
    List<HubNodeInfo>? allNodes,
    this.localNode,
    Map<String, LocalSessionRecord>? localSessionRecords,
    Map<String, LocalSessionIndexEntry>? localSessionIndexEntries,
    Map<String, RemoteSessionMirror>? mirrors,
    this.isHubConnected = true,
    LocalNodeIdentity? localNodeIdentity,
  }) : allNodes = allNodes ?? const <HubNodeInfo>[],
       localSessionRecords =
           localSessionRecords ?? <String, LocalSessionRecord>{},
       localSessionIndexEntries =
           localSessionIndexEntries ?? <String, LocalSessionIndexEntry>{},
       _mirrors = mirrors ?? <String, RemoteSessionMirror>{},
       localNodeIdentity =
           localNodeIdentity ??
           LocalNodeIdentity(localEngineNodeId: kLocalPhoneNodeId);

  @override
  String get appVersion => '0.1.0-test';

  @override
  bool isHubConnected;

  @override
  LocalNodeIdentity localNodeIdentity;

  @override
  String localDeviceName = 'Test Phone';

  @override
  String localWorkspacesDir = '/data/local/workspaces';

  @override
  String uiMode = 'room';

  final List<({String mode, bool force})> uiModeCalls =
      <({String mode, bool force})>[];

  Future<Map<String, Object?>> Function({
    required String mode,
    bool force,
  })?
  setUiModeHandler;

  @override
  List<HubNodeInfo> allNodes;

  @override
  HubNodeInfo? localNode;

  @override
  Map<String, LocalSessionRecord> localSessionRecords;

  @override
  Map<String, LocalSessionIndexEntry> localSessionIndexEntries;

  @override
  LocalSessionRecord? loadLocalSessionRecord(String sessionId) =>
      localSessionRecords[sessionId];

  @override
  LocalSessionRecord? readLocalSessionRecordTransient(String sessionId) =>
      localSessionRecords[sessionId];

  final Map<String, RemoteSessionMirror> _mirrors;
  final Map<String, List<HubRemoteConfigOption>> sessionConfigOptions =
      <String, List<HubRemoteConfigOption>>{};
  final List<({String nodeId, String sessionId, String configId, String value})>
  configOptionCalls =
      <({String nodeId, String sessionId, String configId, String value})>[];
  Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  })?
  setSessionConfigHandler;
  final Map<String, List<Map<String, Object?>>> _plans =
      <String, List<Map<String, Object?>>>{};
  @override
  final CrossSessionWakeupGate wakeupGate = CrossSessionWakeupGate();

  final List<
    ({
      String action,
      String parentSessionId,
      String? dispatchId,
      bool waitForTurn,
      bool completed,
      String? childNodeId,
      String? childSessionId,
      int? observedMainlineEpoch,
      int? observedTurnIndex,
    })
  >
  wakeupControlCalls =
      <
        ({
          String action,
          String parentSessionId,
          String? dispatchId,
          bool waitForTurn,
          bool completed,
          String? childNodeId,
          String? childSessionId,
          int? observedMainlineEpoch,
          int? observedTurnIndex,
        })
      >[];

  final List<
    ({
      String sessionId,
      String prompt,
      String? sourceNodeId,
      String? sourceSessionId,
      bool? notifyParentOnComplete,
      String? dispatchId,
    })
  >
  sentLocalPrompts =
      <
        ({
          String sessionId,
          String prompt,
          String? sourceNodeId,
          String? sourceSessionId,
          bool? notifyParentOnComplete,
          String? dispatchId,
        })
      >[];
  final List<({String nodeId, String sessionId, String prompt})>
  sentRemotePrompts =
      <({String nodeId, String sessionId, String prompt})>[];
  final List<
    ({
      String nodeId,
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
  >
  createdSessions =
      <
        ({
          String nodeId,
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
      >[];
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

  Future<SessionEntriesPageResult?> Function(
    String nodeId,
    String sessionId,
    int limit,
  )?
  remoteEntriesFallbackHandler;

  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrors['$nodeId::$sessionId'];

  @override
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  ) =>
      sessionConfigOptions['$nodeId::$sessionId'] ??
      const <HubRemoteConfigOption>[];

  @override
  Future<void> setSessionConfigOption({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    configOptionCalls.add((
      nodeId: nodeId,
      sessionId: sessionId,
      configId: configId,
      value: value,
    ));
    if (setSessionConfigHandler != null) {
      await setSessionConfigHandler!(
        nodeId: nodeId,
        sessionId: sessionId,
        configId: configId,
        value: value,
      );
      return;
    }
    final key = '$nodeId::$sessionId';
    final existing = sessionConfigOptions[key];
    if (existing != null) {
      sessionConfigOptions[key] = existing
          .map(
            (opt) => opt.id == configId
                ? HubRemoteConfigOption(
                    id: opt.id,
                    name: opt.name,
                    category: opt.category,
                    description: opt.description,
                    currentValue: value,
                    options: opt.options,
                  )
                : opt,
          )
          .toList(growable: false);
    }
  }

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
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  }) async {
    uiModeCalls.add((mode: mode, force: force));
    if (setUiModeHandler != null) {
      return setUiModeHandler!(mode: mode, force: force);
    }
    uiMode = mode;
    return <String, Object?>{
      'ok': true,
      'applied': true,
      'currentMode': uiMode,
    };
  }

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
  }) async {
    createdSessions.add((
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
    ));
    return HubRemoteSession(
      id: 'sess_created_1',
      nodeId: nodeId,
      title: title ?? 'New Session',
      agentId: agentId ?? 'agy',
      status: 'idle',
      workspacePath: workspacePath ?? localWorkspacesDir,
      projectId: projectId,
    );
  }

  @override
  Future<void> deleteLocalSession(String sessionId) async {
    localSessionRecords.remove(sessionId);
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
  }) async {
    wakeupControlCalls.add((
      action: action,
      parentSessionId: parentSessionId,
      dispatchId: dispatchId,
      waitForTurn: waitForTurn,
      completed: completed,
      childNodeId: childNodeId,
      childSessionId: childSessionId,
      observedMainlineEpoch: observedMainlineEpoch,
      observedTurnIndex: observedTurnIndex,
    ));
  }

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
  }) async {
    sentLocalPrompts.add((
      sessionId: sessionId,
      prompt: prompt,
      sourceNodeId: sourceNodeId,
      sourceSessionId: sourceSessionId,
      notifyParentOnComplete: notifyParentOnComplete,
      dispatchId: dispatchId,
    ));
  }

  @override
  Future<void> sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
  }) async {
    sentRemotePrompts.add((
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: prompt,
    ));
  }

  final Set<String> activeLocalSessionIds = <String>{};

  @override
  bool isLocalSessionActive(String sessionId) =>
      activeLocalSessionIds.contains(sessionId);

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
    int baseTurnCount = 0,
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
  Future<SessionEntriesPageResult?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async => remoteEntriesFallbackHandler?.call(nodeId, sessionId, limit);

  @override
  ({String? providerId, bool bypassPermissions}) resolveLocalSessionCallerMeta(
    String sessionId,
  ) {
    final rec = localSessionRecords[sessionId.trim()];
    if (rec == null) {
      return (providerId: null, bypassPermissions: false);
    }
    final agent = rec.agentId.trim();
    return (
      providerId: agent.isNotEmpty ? agent : null,
      bypassPermissions: rec.bypassPermissions,
    );
  }
}

/// Shared loopback JSON-RPC POST helper for local [PdaMcpServer] tests.
Future<Map<String, Object?>> postMcpRpc({
  required int port,
  required String token,
  required String path,
  required Map<String, Object?> body,
}) async {
  final prevOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final resp = await req.close();
    final text = await utf8.decoder.bind(resp).join();
    return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
  } finally {
    client.close(force: true);
    HttpOverrides.global = prevOverrides;
  }
}
