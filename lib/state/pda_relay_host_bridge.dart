import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_diagnostics_log.dart';
import 'pda_mcp_server.dart';
import 'pda_remote_media_cache.dart';

part 'pda_relay_host_bridge_rpc.dart';

/// Host-side (`dual` Node role) Relay Hub bridge for Polyglot PDA.
///
/// Mirrors Desktop's `RelayHostHandler` for the embedded on-device `acpd-ffi`
/// engine: registers this phone as a controllable `mobile` Node on the paired
/// Relay Hub (`node.register` / `node.inventory`), forwards peer C2C session,
/// approval, branch, file, skill, and MCP RPCs to [LocalAcpdService] and
/// [PdaMcpServer], and relays `acpd-core` stream frames back to the Hub with
/// the registered `nodeId`.
final class PdaRelayHostBridge {
  PdaRelayHostBridge({
    required this.getLocalAcpd,
    required this.getMcpServer,
    required this.isConnected,
    required this.isRegisteredAsNode,
    required this.isShareEnabled,
    required this.getLocalNodeId,
    required this.getLocalDeviceName,
    required this.getAppVersion,
    required this.isPhoneUseExposed,
    required this.sendEnvelope,
    required this.sendCorrelatedRpc,
    required this.markRegisteredAsNode,
    required this.listLocalSkills,
    required this.availableCommandsForLocal,
    required this.onStateChanged,
    this.uploadNodeFileStream,
    this.inventoryDebounceDuration = const Duration(milliseconds: 150),
  });

  static const int defaultInventorySessionLimit = 50;
  static const int defaultSnapshotTailLimit = 80;
  static const int maxSnapshotTailLimit = 200;
  static const int maxSnapshotEntryFieldChars = 64 * 1024;
  static const int hardMaxRemoteFileReadBytes = 8 * 1024 * 1024;

  static const Set<String> _kInventoryMutatingMcpTools = <String>{
    'polyglot_add_project',
    'polyglot_add_folder',
    'polyglot_update_project',
    'polyglot_update_folder',
    'polyglot_remove_project',
    'polyglot_remove_folder',
    'polyglot_create_worktree',
    'polyglot_create_session',
    'polyglot_update_session',
    'polyglot_delete_session',
    'polyglot_send_to_session',
    'polyglot_branch_fanout',
    'polyglot_branch_return',
  };

  final LocalAcpdService? Function() getLocalAcpd;
  final PdaMcpServer Function() getMcpServer;
  final bool Function() isConnected;
  final bool Function() isRegisteredAsNode;
  final bool Function() isShareEnabled;
  final String Function() getLocalNodeId;
  final String Function() getLocalDeviceName;
  final String Function() getAppVersion;
  final bool Function() isPhoneUseExposed;
  final void Function(HubEnvelope envelope) sendEnvelope;
  final Future<Map<String, Object?>> Function(
    HubEnvelope envelope, {
    Duration timeout,
    required String timeoutMessage,
  })
  sendCorrelatedRpc;
  final void Function() markRegisteredAsNode;
  final Future<List<HubRemoteSkillSummary>> Function({String? workspacePath})
  listLocalSkills;
  final List<HubRemoteCommandSummary> Function({String? agentId})
  availableCommandsForLocal;
  final VoidCallback onStateChanged;

  /// Uploads raw file bytes to the Hub HTTP stream producer endpoint.
  final Future<void> Function({
    required String nodeId,
    required String streamId,
    required Stream<List<int>> body,
    required String contentType,
    int? contentLength,
    String? etag,
  })?
  uploadNodeFileStream;
  final Duration inventoryDebounceDuration;

  final Set<String> _relayedSessions = <String>{};
  final Map<String, int> _requestedTailLimits = <String, int>{};
  final Map<String, String> _pendingApprovals = <String, String>{};
  final Set<String> _forwardedCorrelationIds = <String>{};

  Timer? _inventoryDebounce;
  bool _registering = false;
  bool _roleUpgradeRequired = false;
  String? _registrationError;
  bool _disposed = false;

  bool get isRegistering => _registering;
  bool get roleUpgradeRequired => _roleUpgradeRequired;
  String? get registrationError => _registrationError;

  /// Clears transient registration / relay tracking on disconnect or teardown.
  void resetConnectionState({bool clearRoleError = false}) {
    _inventoryDebounce?.cancel();
    _inventoryDebounce = null;
    _relayedSessions.clear();
    _requestedTailLimits.clear();
    _pendingApprovals.clear();
    _forwardedCorrelationIds.clear();
    _registering = false;
    if (clearRoleError) {
      _roleUpgradeRequired = false;
      _registrationError = null;
    }
  }

  void dispose() {
    _disposed = true;
    resetConnectionState();
  }

  // ---------------------------------------------------------------------------
  // Node Registration, Inventory & Heartbeat
  // ---------------------------------------------------------------------------

  /// Sends `node.register` over the active Relay Hub WebSocket and handles
  /// `forbidden_role` gracefully when the persisted pairing token is
  /// client-only.
  Future<bool> registerWithHub() async {
    if (_disposed || !isConnected() || !isShareEnabled()) return false;
    final localAcpd = getLocalAcpd();
    if (localAcpd == null) return false;
    final localNodeId = getLocalNodeId().trim();
    if (localNodeId.isEmpty) return false;
    if (_registering) return false;

    _registering = true;
    _registrationError = null;
    _roleUpgradeRequired = false;
    onStateChanged();

    try {
      final regEnv = _buildNodeRegisterEnvelope(
        localNodeId: localNodeId,
        localAcpd: localAcpd,
      );
      await sendCorrelatedRpc(
        regEnv,
        timeout: const Duration(seconds: 12),
        timeoutMessage: 'Timed out waiting for Hub node.register ack.',
      );
      if (_disposed) return false;
      markRegisteredAsNode();
      PdaDiagnosticsLog.instance.info(
        'relay',
        'Registered phone as dual Relay Node ($localNodeId)',
      );
      _registering = false;
      onStateChanged();
      return true;
    } on HubRelayException catch (err) {
      if (_disposed) return false;
      _registering = false;
      if (err.code == 'forbidden_role') {
        _roleUpgradeRequired = true;
        _registrationError =
            'Current token is client-only. Unpair and re-pair with a fresh code to enable dual Relay Node mode.';
      } else {
        _registrationError = err.message;
      }
      PdaDiagnosticsLog.instance.warn(
        'relay',
        'Phone node.register rejected (${err.code ?? 'error'}): $_registrationError',
      );
      onStateChanged();
      return false;
    } catch (err) {
      if (_disposed) return false;
      _registering = false;
      _registrationError = err.toString();
      PdaDiagnosticsLog.instance.warn(
        'relay',
        'Phone node.register failed: $err',
      );
      onStateChanged();
      return false;
    }
  }

  /// Schedules a debounced `node.inventory` push (150 ms) after local state
  /// changes. No polling timers are used.
  void scheduleInventoryPush() {
    if (_disposed ||
        !isConnected() ||
        !isShareEnabled() ||
        !isRegisteredAsNode()) {
      return;
    }
    _inventoryDebounce?.cancel();
    _inventoryDebounce = Timer(inventoryDebounceDuration, () {
      _inventoryDebounce = null;
      sendNodeInventory();
    });
  }

  void sendNodeInventory({bool includeAgents = true}) {
    if (_disposed ||
        !isConnected() ||
        !isShareEnabled() ||
        !isRegisteredAsNode()) {
      return;
    }
    final localAcpd = getLocalAcpd();
    final localNodeId = getLocalNodeId().trim();
    if (localAcpd == null || localNodeId.isEmpty) return;

    final localNode = localAcpd.localNode;
    final allSessions = localNode?.sessions ?? const <HubRemoteSession>[];
    final capped = _serializeSessions(
      allSessions,
      nodeId: localNodeId,
      maxCount: defaultInventorySessionLimit,
    );
    final projects = _serializeProjects(localAcpd, localNode);
    final agents = _serializeAgents(localNode);

    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.nodeInventory,
        nodeId: localNodeId,
        payload: <String, Object?>{
          'nodeId': localNodeId,
          if (localAcpd.diagnostics.workspacesDir.trim().isNotEmpty)
            'activeWorkspacePath': localAcpd.diagnostics.workspacesDir.trim(),
          'projects': projects,
          'sessions': capped,
          'totalSessionCount': allSessions.length,
          'hasMoreSessions': capped.length < allSessions.length,
          if (includeAgents) 'agents': agents,
        },
      ),
    );
  }

  Map<String, Object?> buildHeartbeatPayload(String nodeId) {
    final sessions =
        getLocalAcpd()?.localNode?.sessions ?? const <HubRemoteSession>[];
    final runningCount = sessions
        .where(
          (s) =>
              s.status == 'running' ||
              s.status == 'connecting' ||
              s.status == 'needsPermission' ||
              s.status == 'needs_permission',
        )
        .length;
    return <String, Object?>{
      'nodeId': nodeId,
      'status': 'online',
      'activeSessionCount': sessions.length,
      'runningSessionCount': runningCount,
      'pendingApprovalCount': _pendingApprovals.length,
    };
  }

  HubEnvelope _buildNodeRegisterEnvelope({
    required String localNodeId,
    required LocalAcpdService localAcpd,
  }) {
    final localNode = localAcpd.localNode;
    final diag = localAcpd.diagnostics;
    final allSessions = localNode?.sessions ?? const <HubRemoteSession>[];
    final capped = _serializeSessions(
      allSessions,
      nodeId: localNodeId,
      maxCount: defaultInventorySessionLimit,
    );
    final platform = diag.platform.trim().isNotEmpty
        ? diag.platform.trim()
        : (localNode?.platform.trim().isNotEmpty == true
              ? localNode!.platform.trim()
              : 'android');
    final arch = diag.arch.trim().isNotEmpty
        ? diag.arch.trim()
        : (localNode?.arch.trim().isNotEmpty == true
              ? localNode!.arch.trim()
              : 'aarch64');

    return HubEnvelope(
      type: HubMessageType.nodeRegister,
      nodeId: localNodeId,
      payload: <String, Object?>{
        'nodeId': localNodeId,
        'name': getLocalDeviceName().trim().isNotEmpty
            ? getLocalDeviceName().trim()
            : 'Polyglot PDA',
        'kind': 'mobile',
        'platform': platform,
        'arch': arch,
        'appVersion': getAppVersion(),
        'capabilities': <String, Object?>{
          'supportsWorktrees': false,
          'supportsLocalShell': true,
          'supportsCrossSession': true,
          'supportsFtsSearch': false,
          'supportsPhoneUse': isPhoneUseExposed(),
        },
        'agents': _serializeAgents(localNode),
        if (diag.workspacesDir.trim().isNotEmpty)
          'activeWorkspacePath': diag.workspacesDir.trim(),
        'projects': _serializeProjects(localAcpd, localNode),
        'sessions': capped,
        'totalSessionCount': allSessions.length,
        'hasMoreSessions': capped.length < allSessions.length,
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Outbound: Local acpd-ffi -> Relay Hub
  // ---------------------------------------------------------------------------

  /// Relays envelopes emitted by [LocalAcpdService] back to the Hub when this
  /// phone is registered as a Node.
  void handleLocalEngineEnvelope(HubEnvelope env) {
    if (_disposed || !isConnected() || !isShareEnabled()) return;
    final typeStr = env.type;
    final corrId = env.correlationId;
    final payload = env.payload;
    final sessionId =
        (payload['sessionId'] as String?) ??
        (payload['header'] is Map
            ? (payload['header']! as Map)['id'] as String?
            : null) ??
        '';
    final approvalId = (payload['approvalId'] as String?) ?? '';

    if (typeStr == HubMessageType.sessionDelta &&
        _deltaAffectsInventory(payload)) {
      scheduleInventoryPush();
    }

    final localNodeId = getLocalNodeId().trim();
    var shouldForward = false;
    if (typeStr == HubMessageType.sessionSnapshot ||
        typeStr == HubMessageType.sessionDelta) {
      shouldForward =
          sessionId.isNotEmpty && _relayedSessions.contains(sessionId);
    } else if (typeStr == HubMessageType.approvalRequested) {
      if (sessionId.isNotEmpty && isRegisteredAsNode()) {
        if (approvalId.isNotEmpty) {
          _pendingApprovals[approvalId] = sessionId;
        }
        shouldForward = true;
        scheduleInventoryPush();
      }
    } else if (typeStr == HubMessageType.approvalResolved) {
      final trackedSid = _pendingApprovals.remove(approvalId);
      if (isRegisteredAsNode() &&
          (trackedSid != null ||
              approvalId.isNotEmpty ||
              (sessionId.isNotEmpty &&
                  _relayedSessions.contains(sessionId)))) {
        shouldForward = true;
        scheduleInventoryPush();
      }
    } else if (typeStr == HubMessageType.ack ||
        typeStr == HubMessageType.error ||
        typeStr == HubMessageType.sessionMainlineResetResult ||
        typeStr == HubMessageType.sessionBranchBroadcastResult ||
        typeStr == HubMessageType.sessionBranchLandResult ||
        typeStr == HubMessageType.sessionBranchLandBatchResult ||
        typeStr == HubMessageType.sessionBranchPeekResult) {
      if (corrId != null && _forwardedCorrelationIds.remove(corrId)) {
        shouldForward = true;
      }
    } else if (typeStr == HubMessageType.sessionBranchDisposed) {
      final matchedCorr =
          corrId != null && _forwardedCorrelationIds.remove(corrId);
      final isRelayed =
          sessionId.isNotEmpty && _relayedSessions.contains(sessionId);
      if (matchedCorr || isRelayed) {
        shouldForward = true;
      }
    } else if (typeStr == HubMessageType.orchestrationChildCompleted) {
      final registered = isRegisteredAsNode();
      final prepared = HubChildCompletionRouting.prepareOutboundPayload(
        payload: payload,
        localNodeId: localNodeId,
        localEngineNodeId: kLocalPhoneNodeId,
        isRegisteredAsNode: registered,
      );
      if (prepared == null) {
        PdaDiagnosticsLog.instance.warn(
          'relay',
          'Dropped outbound orchestration.child_completed '
          '(isRegisteredAsNode=$registered, '
          'sourceNodeId=${payload['sourceNodeId']}, '
          'localNodeId=$localNodeId, '
          'localEngineNodeId=$kLocalPhoneNodeId, '
          'parentNodeId=${payload['parentNodeId']}, '
          'childSessionId=${payload['childSessionId']})',
        );
        return;
      }
      sendEnvelope(
        HubEnvelope(
          type: typeStr,
          id: env.id,
          nodeId: localNodeId,
          correlationId: corrId,
          payload: prepared,
        ),
      );
      return;
    }

    if (!shouldForward) return;
    if (localNodeId.isEmpty) return;

    final rewrittenPayload = Map<String, Object?>.of(payload);
    if (typeStr == HubMessageType.sessionSnapshot) {
      _applySnapshotWireBudget(
        rewrittenPayload,
        tailLimit: _requestedTailLimits[sessionId] ?? defaultSnapshotTailLimit,
      );
    }
    if (rewrittenPayload.containsKey('nodeId') ||
        typeStr == HubMessageType.sessionDelta ||
        typeStr == HubMessageType.approvalRequested ||
        typeStr == HubMessageType.approvalResolved ||
        typeStr == HubMessageType.sessionBranchDisposed ||
        typeStr == HubMessageType.sessionMainlineResetResult ||
        typeStr == HubMessageType.sessionBranchBroadcastResult ||
        typeStr == HubMessageType.sessionBranchLandResult ||
        typeStr == HubMessageType.sessionBranchLandBatchResult ||
        typeStr == HubMessageType.sessionBranchPeekResult) {
      rewrittenPayload['nodeId'] = localNodeId;
    }
    final rawHeader = rewrittenPayload['header'];
    if (rawHeader is Map) {
      final headerMap = rawHeader.map((k, v) => MapEntry(k.toString(), v));
      headerMap['nodeId'] = localNodeId;
      rewrittenPayload['header'] = headerMap;
    }

    sendEnvelope(
      HubEnvelope(
        type: typeStr,
        id: env.id,
        nodeId: localNodeId,
        correlationId: corrId,
        payload: rewrittenPayload,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Inbound: Relay Hub -> Local acpd-ffi / Phone Host RPCs
  // ---------------------------------------------------------------------------

  /// Handles an incoming Hub envelope targeting this phone as a Node.
  /// Returns `true` if the envelope type is a Host RPC handled by this bridge.
  bool handleIncomingEnvelope(HubEnvelope env) {
    if (_disposed) return false;
    final sid = (env.payload['sessionId'] as String?)?.trim() ?? '';
    switch (env.type) {
      case HubMessageType.sessionCreate:
        PdaDiagnosticsLog.instance.debug(
          'relay',
          'Inbound ${env.type} (agent=${env.payload['agentId'] ?? '-'})',
        );
        unawaited(_handleSessionCreate(env));
        return true;
      case HubMessageType.sessionSubscribe:
        PdaDiagnosticsLog.instance.debug(
          'relay',
          'Inbound ${env.type} ($sid, fromSeq=${env.payload['fromSeq'] ?? 0})',
        );
        _handleSessionSubscribe(env);
        return true;
      case HubMessageType.sessionUnsubscribe:
        _handleSessionUnsubscribe(env);
        return true;
      case HubMessageType.sessionEntriesPage:
        _handleSessionEntriesPage(env);
        return true;
      case HubMessageType.promptSend || HubMessageType.sessionPromptAlias:
        PdaDiagnosticsLog.instance.debug(
          'relay',
          'Inbound ${env.type} ($sid)',
        );
        unawaited(_handlePromptSend(env));
        return true;
      case HubMessageType.promptCancel:
        _forwardDirectToLocal(env, trackCorrelation: false);
        return true;
      case HubMessageType.promptQueueControl:
        _handlePromptQueueControl(env);
        return true;
      case LocalHubMessageType.sessionBackgroundTaskCancel:
        _forwardDirectToLocal(env, trackCorrelation: true);
        return true;
      case HubMessageType.orchestrationChildCompleted:
        final localAcpd = getLocalAcpd();
        if (localAcpd == null || !localAcpd.isAvailable) return false;
        final prepared = HubChildCompletionRouting.prepareInboundForLocalEngine(
          payload: env.payload,
          localNodeId: getLocalNodeId(),
          localEngineNodeId: kLocalPhoneNodeId,
          ownsLocalParentSession: (sid) =>
              localAcpd.sessionStore.records.containsKey(sid),
        );
        if (prepared == null) return false;
        _forwardPayloadToLocal(
          localAcpd: localAcpd,
          type: HubMessageType.orchestrationChildCompleted,
          corr: env.correlationId ?? env.id,
          payload: prepared,
          trackCorrelation: false,
        );
        return true;
      case HubMessageType.sessionUpdate:
      case HubMessageType.sessionConfigSet:
      case HubMessageType.sessionSwitchProvider:
      case HubMessageType.sessionCompact:
      case HubMessageType.sessionMainlineReset:
      case HubMessageType.sessionMainlineUndoReset:
      case HubMessageType.sessionBranchDispose:
      case HubMessageType.sessionBranchFork:
      case HubMessageType.sessionBranchLand:
      case HubMessageType.sessionBranchLandBatch:
      case HubMessageType.sessionBranchPrune:
      case HubMessageType.sessionBranchPeek:
      case HubMessageType.sessionBranchCancel:
      case HubMessageType.sessionBranchUpdate:
      case HubMessageType.sessionBranchRestore:
      case HubMessageType.approvalDecide ||
          HubMessageType.approvalDecisionAlias:
      case HubMessageType.sendToSession || HubMessageType.sessionDispatchAlias:
      case HubMessageType.nodeFileTransferInit:
      case HubMessageType.nodeFileTransferChunk:
      case HubMessageType.nodeFileTransferCommit:
      case HubMessageType.nodeFileTransferAbort:
        _forwardDirectToLocal(env, trackCorrelation: true);
        return true;
      case HubMessageType.sessionBranchBroadcast:
      case HubMessageType.sessionBranchSend:
        unawaited(_handleBranchPromptForward(env));
        return true;
      case HubMessageType.sessionShell:
        unawaited(_handleSessionShell(env));
        return true;
      case HubMessageType.nodeSessionsList:
        _handleNodeSessionsList(env);
        return true;
      case HubMessageType.nodeSkillsList:
        unawaited(_handleNodeSkillsList(env));
        return true;
      case HubMessageType.nodeFileRead:
        unawaited(_handleNodeFileRead(env));
        return true;
      case HubMessageType.nodeFileStreamPull:
        unawaited(_handleNodeFileStreamPull(env));
        return true;
      case HubMessageType.nodeFileWrite:
        unawaited(_handleNodeFileWrite(env));
        return true;
      case HubMessageType.nodeMcpCall:
        unawaited(_handleNodeMcpCall(env));
        return true;
      default:
        return false;
    }
  }

  @visibleForTesting
  String? resolveSafeWorkspacePathForTesting({
    required LocalAcpdService localAcpd,
    required String rawPath,
    String? workspacePath,
  }) => _resolveSafeWorkspacePath(
    localAcpd: localAcpd,
    rawPath: rawPath,
    workspacePath: workspacePath,
  );

  static bool _deltaAffectsInventory(Map<String, Object?> payload) {
    final ops = payload['ops'];
    if (ops is! List) return false;
    for (final raw in ops) {
      if (raw is! Map) continue;
      final opName = raw['op'] as String?;
      if (opName == 'title_update' ||
          opName == 'status_update' ||
          opName == 'config_options_replace' ||
          opName == 'affinities_replace' ||
          opName == 'queue_replace' ||
          opName == 'entry_finalize' ||
          opName == 'mainline_reset' ||
          opName == 'mainline_undo_reset' ||
          opName == 'side_branches_replace') {
        return true;
      }
      if (opName == 'entry_append') {
        final entry = raw['entry'];
        if (entry is Map) {
          final entryType = entry['type'] as String?;
          if (entryType == 'user_prompt' ||
              entryType == 'provider_handoff' ||
              entryType == 'local_shell') {
            return true;
          }
        }
      }
    }
    return false;
  }

  static List<Map<String, Object?>> _serializeAgents(HubNodeInfo? node) {
    final agents = node?.agents ?? const <HubRemoteAgent>[];
    return agents
        .map(
          (a) => <String, Object?>{
            'id': a.id,
            'name': a.name,
            'installed': a.installed,
            'authStatus': a.authStatus,
            if (a.version != null) 'version': a.version,
            if (a.configOptions.isNotEmpty)
              'configOptions': a.configOptions
                  .map(
                    (c) => <String, Object?>{
                      'id': c.id,
                      'name': c.name,
                      if (c.category != null) 'category': c.category,
                      'currentValue': c.currentValue,
                      'options': c.options
                          .map(
                            (o) => <String, Object?>{
                              'value': o.value,
                              'name': o.name,
                              if (o.description != null)
                                'description': o.description,
                            },
                          )
                          .toList(growable: false),
                    },
                  )
                  .toList(growable: false),
            if (a.availableCommands.isNotEmpty)
              'availableCommands': a.availableCommands
                  .map((c) => c.toJson())
                  .toList(growable: false),
          },
        )
        .toList(growable: false);
  }

  static List<Map<String, Object?>> _serializeProjects(
    LocalAcpdService localAcpd,
    HubNodeInfo? node,
  ) {
    final projects = node?.projects ?? const <HubRemoteProject>[];
    if (projects.isNotEmpty) {
      return projects
          .map(
            (proj) => <String, Object?>{
              'id': proj.id,
              'displayName': proj.displayName,
              'rootPath': proj.rootPath,
              'isGitRepo': proj.isGitRepo,
              'pinned': proj.pinned,
              'exists': proj.exists,
              'sessionCount': proj.sessionCount,
            },
          )
          .toList(growable: false);
    }
    final wsDir = localAcpd.diagnostics.workspacesDir.trim();
    if (wsDir.isEmpty) return const <Map<String, Object?>>[];
    return <Map<String, Object?>>[
      <String, Object?>{
        'id': 'mobile-workspace',
        'displayName': 'Phone Workspace',
        'rootPath': wsDir,
        'isGitRepo': false,
        'exists': true,
      },
    ];
  }

  static List<Map<String, Object?>> _serializeSessions(
    List<HubRemoteSession> sessions, {
    required String nodeId,
    required int maxCount,
  }) {
    final capped = sessions.length > maxCount
        ? sessions.sublist(0, maxCount)
        : sessions;
    return capped
        .map((s) => _stampSessionJson(s, nodeId))
        .toList(growable: false);
  }

  static Map<String, Object?> _stampSessionJson(
    HubRemoteSession s,
    String nodeId,
  ) => <String, Object?>{
    'id': s.id,
    'nodeId': nodeId,
    'title': s.title,
    'agentId': s.agentId,
    'status': s.status,
    'workspacePath': s.workspacePath,
    if (s.projectId != null) 'projectId': s.projectId,
    if (s.worktreeBranch != null) 'worktreeBranch': s.worktreeBranch,
    'hasWorkspace': s.hasWorkspace,
    'pinned': s.pinned,
    'isActive': s.isActive,
    'entryCount': s.entryCount,
    'queuedPromptCount': s.queuedPromptCount,
    'hasPendingPermission': s.hasPendingPermission,
    'hasPendingQuestion': s.hasPendingQuestion,
    if (s.currentModelId != null) 'currentModelId': s.currentModelId,
    if (s.currentModelLabel != null) 'currentModelLabel': s.currentModelLabel,
    if (s.currentModeId != null) 'currentModeId': s.currentModeId,
    if (s.currentThoughtLevelLabel != null)
      'currentThoughtLevelLabel': s.currentThoughtLevelLabel,
    'mainlineEpoch': s.mainlineEpoch,
    'activeBranchCount': s.activeBranchCount,
    if (s.updatedAt != null) 'updatedAt': s.updatedAt!.toUtc().toIso8601String(),
  };

  static void _applySnapshotWireBudget(
    Map<String, Object?> payload, {
    required int tailLimit,
  }) {
    final rawEntries = payload['entries'];
    if (rawEntries is! List) return;
    final total = rawEntries.length;
    final start = total > tailLimit ? total - tailLimit : 0;
    final sliced = <Map<String, Object?>>[];
    for (var i = start; i < total; i++) {
      final item = rawEntries[i];
      if (item is Map) {
        sliced.add(
          _capWireEntry(item.map((k, v) => MapEntry(k.toString(), v))),
        );
      }
    }
    payload['entries'] = sliced;
    payload['totalEntryCount'] = total;
    payload['hasMoreBefore'] = start > 0;
    payload['oldestSeq'] = start < total ? start : null;
  }

  static Map<String, Object?> _capWireEntry(Map<String, Object?> entry) {
    final out = Map<String, Object?>.of(entry);
    for (final field in const <String>[
      'text',
      'stdout',
      'stderr',
      'output',
      'content',
    ]) {
      final v = out[field];
      if (v is String && v.length > maxSnapshotEntryFieldChars) {
        out[field] =
            '${v.substring(0, maxSnapshotEntryFieldChars)}\n…[truncated]';
      }
    }
    return out;
  }
}
