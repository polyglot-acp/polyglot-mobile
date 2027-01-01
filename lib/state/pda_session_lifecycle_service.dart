import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_session_record.dart';
import 'pda_diagnostics_log.dart';
import 'pda_direct_transport_router.dart';
import 'pda_mcp_tool_result.dart';
import 'pda_remote_detail_manager.dart';
import 'pda_session_mirror.dart';
import 'pda_voice_store.dart';

/// Stateless service coordinating session subscription, resync, creation,
/// provider switching, metadata mutations (rename/pin), and session deletion.
final class PdaSessionLifecycleService {
  const PdaSessionLifecycleService({
    required this._mirrors,
    required this._remoteDetailManager,
    required this._voiceStore,
    required this._diagnosticsLog,
    required this._isLocalNode,
    required this._getLocalAcpd,
    required this._requireLocalAcpd,
    required this._getDirectRouter,
    required this._getDeviceName,
    required this._nodeById,
    required this._getNodesOverride,
    required this._setNodesOverride,
    required this._sendRemoteSubscribe,
    required this._connect,
    required this._refreshNodes,
    required this._setSessionConfig,
    required this._callRemoteMcpTool,
    required this._clearConfigOverlayForSession,
    required this._syncKeepAliveWorkload,
    required this._notifyNodesChanged,
    required this._notifySessionChanged,
  });

  final PdaSessionMirrorStore _mirrors;
  final PdaRemoteDetailManager _remoteDetailManager;
  final PdaVoiceStore _voiceStore;
  final PdaDiagnosticsLog _diagnosticsLog;
  final bool Function(String nodeId) _isLocalNode;
  final LocalAcpdService? Function() _getLocalAcpd;
  final LocalAcpdService Function() _requireLocalAcpd;
  final PdaDirectTransportRouter Function() _getDirectRouter;
  final String Function() _getDeviceName;
  final HubNodeInfo? Function(String nodeId) _nodeById;
  final List<HubNodeInfo>? Function() _getNodesOverride;
  final void Function(List<HubNodeInfo>? next) _setNodesOverride;
  final bool Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    String? autoReason,
  })
  _sendRemoteSubscribe;
  final Future<void> Function({bool preserveMirrors}) _connect;
  final Future<void> Function() _refreshNodes;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  })
  _setSessionConfig;
  final Future<PdaMcpToolResult> Function({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
  })
  _callRemoteMcpTool;
  final void Function(String nodeId, String sessionId)
  _clearConfigOverlayForSession;
  final VoidCallback _syncKeepAliveWorkload;
  final void Function({bool includeSettings}) _notifyNodesChanged;
  final void Function(String nodeId, String sessionId) _notifySessionChanged;

  /// Subscribes to live snapshots/deltas for `(nodeId, sessionId)`.
  ///
  /// Active-screen protection is owned strictly by [enterSession] /
  /// [leaveSession] so non-screen callers (e.g. fleet peek, session creation,
  /// MCP dispatch) never leak permanent active pins. The target session is
  /// still excluded from eviction during this subscribe pass.
  void subscribeSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    bool forceFullSnapshot = false,
  }) {
    final fromSeq = _mirrors.markSubscribed(nodeId, sessionId);
    _evictInactiveMirrors(
      excludeKey: PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
    );
    if (_isLocalNode(nodeId)) {
      final localAcpd = _getLocalAcpd();
      if (localAcpd != null &&
          !localAcpd.isSessionHydrated(sessionId) &&
          localAcpd.sessionStore.hasSession(sessionId)) {
        final rec = localAcpd.sessionStore.loadRecord(sessionId);
        if (rec != null) {
          HubRemoteSession? header;
          final localSessions = localAcpd.localNode?.sessions;
          if (localSessions != null) {
            for (final s in localSessions) {
              if (s.id == sessionId) {
                header = s;
                break;
              }
            }
          }
          header ??= localAcpd.sessionStore
              .indexEntryFor(sessionId)
              ?.toHubRemoteSession(nodeId: nodeId);
          _mirrors.applyColdLocalRecord(
            nodeId: nodeId,
            record: rec,
            header: header,
          );
          return;
        }
      }
      localAcpd?.subscribeSession(
        sessionId,
        fromSeq: forceFullSnapshot ? null : fromSeq,
      );
      return;
    }
    _sendRemoteSubscribe(
      nodeId,
      sessionId,
      trigger: trigger,
      fromSeq: forceFullSnapshot ? null : fromSeq,
    );
  }

  /// Marks `(nodeId, sessionId)` actively displayed (ref-counted; paired
  /// symmetrically with [leaveSession]).
  void enterSession(String nodeId, String sessionId) {
    _mirrors.markSessionActive(nodeId, sessionId);
  }

  /// Decrements the active-screen refcount for `(nodeId, sessionId)`, stops
  /// running remote detail pulls once no active screen remains, and runs
  /// bounded LRU eviction for inactive idle mirrors.
  void leaveSession(String nodeId, String sessionId) {
    _mirrors.markSessionInactive(nodeId, sessionId);
    if (!_isLocalNode(nodeId) && !_mirrors.isSessionActive(nodeId, sessionId)) {
      _remoteDetailManager.leaveSession(
        PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
      );
    }
    _evictInactiveMirrors();
  }

  /// Evicts all eligible inactive, idle session mirrors under OS memory
  /// pressure while preserving active, running, queued, and pending-approval
  /// sessions. Returns the number of evicted mirrors.
  int handleMemoryPressure() {
    final evictedCount = _evictInactiveMirrors(maxMirrors: 0, maxEntries: 0);
    if (evictedCount > 0) {
      _diagnosticsLog.info(
        'memory',
        'Memory pressure: evicted $evictedCount inactive session mirror(s)',
      );
    }
    return evictedCount;
  }

  int _evictInactiveMirrors({
    int? maxMirrors,
    int? maxEntries,
    String? excludeKey,
  }) {
    final evicted = _mirrors.evictInactiveMirrors(
      maxMirrors: maxMirrors,
      maxEntries: maxEntries,
      excludeKey: excludeKey,
    );
    final router = _getDirectRouter();
    final localAcpd = _getLocalAcpd();
    for (final item in evicted) {
      _remoteDetailManager.clearSession(item.key);
      if (_isLocalNode(item.nodeId)) {
        localAcpd?.evictColdIdleSession(item.sessionId);
      } else if (router.isNodeReachable(item.nodeId)) {
        router.unsubscribeRemoteSession(item.nodeId, item.sessionId);
      }
    }
    return evicted.length;
  }

  /// Forces a fresh `session.snapshot` (reconnecting first if offline on a
  /// remote node).
  Future<void> forceResyncSession(String nodeId, String sessionId) async {
    _diagnosticsLog.info(
      'sync',
      'Manual resync requested for $nodeId/$sessionId',
    );
    if (_isLocalNode(nodeId)) {
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: true,
      );
      return;
    }
    if (!_getDirectRouter().isNodeReachable(nodeId)) {
      await _connect(preserveMirrors: true);
    }
    subscribeSession(
      nodeId,
      sessionId,
      trigger: HubSubscribeTrigger.manual,
      forceFullSnapshot: true,
    );
  }

  /// Creates a new session on [nodeId] (local FFI or remote Relay Hub),
  /// immediately subscribes, and optionally dispatches [initialPrompt]
  /// atomically (with safe fallback when targeting an older remote host).
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? initialPrompt,
    String? reasoningEffort,
    bool bypassPermissions = false,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
  }) async {
    final cleanInitialPrompt = initialPrompt?.trim();
    final hasInitialPrompt =
        cleanInitialPrompt != null && cleanInitialPrompt.isNotEmpty;
    final cleanReasoningEffort = reasoningEffort?.trim();
    final effectiveThoughtLevel =
        (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
        ? cleanReasoningEffort
        : ((thoughtLevel != null && thoughtLevel.trim().isNotEmpty)
              ? thoughtLevel.trim()
              : null);

    if (_isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().createSession(
        agentId: agentId,
        projectId: projectId,
        workspacePath: workspacePath,
        title: title,
        modelId: modelId,
        thoughtLevel: effectiveThoughtLevel,
        bypassPermissions: bypassPermissions,
        parentSessionId: parentSessionId,
        parentNodeId: parentNodeId,
        notifyParentOnComplete: notifyParentOnComplete,
      );
      subscribeSession(
        nodeId,
        created.id,
        trigger: HubSubscribeTrigger.manual,
      );
      if (hasInitialPrompt) {
        await _requireLocalAcpd().sendPrompt(
          sessionId: created.id,
          prompt: cleanInitialPrompt,
          senderDeviceName: _getDeviceName(),
          sourceNodeId: parentNodeId,
          sourceSessionId: parentSessionId,
          notifyParentOnComplete: notifyParentOnComplete ? true : null,
        );
        _syncKeepAliveWorkload();
      }
      return created;
    }

    final router = _getDirectRouter();
    final result = await router.createRemoteSessionWithResult(
      nodeId: nodeId,
      agentId: agentId,
      projectId: projectId,
      workspacePath: workspacePath,
      title: title,
      modelId: modelId,
      thoughtLevel: effectiveThoughtLevel,
      modeId: bypassPermissions ? 'bypass-permissions' : null,
      initialPrompt: hasInitialPrompt ? cleanInitialPrompt : null,
      reasoningEffort:
          (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
          ? cleanReasoningEffort
          : null,
      parentSessionId: parentSessionId,
      parentNodeId: parentNodeId,
      notifyParentOnComplete: notifyParentOnComplete,
    );
    final created = result.session;
    subscribeSession(
      nodeId,
      created.id,
      trigger: HubSubscribeTrigger.manual,
    );

    if (hasInitialPrompt) {
      if (result.dispatched) {
        return created;
      }
      if (effectiveThoughtLevel != null && effectiveThoughtLevel.isNotEmpty) {
        try {
          await _setSessionConfig(
            nodeId: nodeId,
            sessionId: created.id,
            configId: 'thought_level',
            value: effectiveThoughtLevel,
          );
        } catch (err) {
          debugPrint(
            '[PdaController] Failed setting initial reasoning effort before fallback dispatch: $err',
          );
        }
      }
      router.sendRemotePrompt(
        nodeId: nodeId,
        sessionId: created.id,
        prompt: cleanInitialPrompt,
        senderDeviceName: _getDeviceName(),
      );
      return created;
    }

    if (modelId != null && modelId.trim().isNotEmpty) {
      unawaited(
        _setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'model',
          value: modelId.trim(),
        ).catchError((Object err) {
          debugPrint('[PdaController] Failed setting initial model: $err');
        }),
      );
    }
    if (effectiveThoughtLevel != null && effectiveThoughtLevel.isNotEmpty) {
      unawaited(
        _setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'thought_level',
          value: effectiveThoughtLevel,
        ).catchError((Object err) {
          debugPrint(
            '[PdaController] Failed setting initial thought level: $err',
          );
        }),
      );
    }
    if (bypassPermissions) {
      unawaited(
        _setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'mode',
          value: 'bypass-permissions',
        ).catchError((Object err) {
          debugPrint('[PdaController] Failed setting bypass-permissions: $err');
        }),
      );
    }
    return created;
  }

  /// Returns the advertised providers on [nodeId], ordered with installed
  /// providers first.
  List<HubRemoteAgent> agentsForNode(String nodeId) {
    final node = _nodeById(nodeId);
    if (node == null || node.agents.isEmpty) return const <HubRemoteAgent>[];
    final installed = node.agents.where((a) => a.installed).toList();
    final others = node.agents.where((a) => !a.installed).toList();
    return List<HubRemoteAgent>.unmodifiable(<HubRemoteAgent>[
      ...installed,
      ...others,
    ]);
  }

  /// Returns cached ACP `configOptions` (models, reasoning levels, modes) for
  /// [agentId] on [nodeId].
  List<HubRemoteConfigOption> cachedConfigOptionsForAgent(
    String nodeId,
    String agentId,
  ) {
    final cleanAgentId = agentId.trim();
    if (cleanAgentId.isEmpty) return const <HubRemoteConfigOption>[];
    final node = _nodeById(nodeId);
    if (node != null) {
      for (final agent in node.agents) {
        if (agent.id == cleanAgentId && agent.configOptions.isNotEmpty) {
          return agent.configOptions;
        }
      }
    }
    if (_isLocalNode(nodeId)) {
      return _getLocalAcpd()?.cachedConfigOptionsForAgent(cleanAgentId) ??
          const <HubRemoteConfigOption>[];
    }
    for (final mirror in _mirrors.mirrors.values) {
      if (mirror.nodeId == nodeId &&
          mirror.header?.agentId == cleanAgentId &&
          mirror.configOptions.isNotEmpty) {
        return mirror.configOptions;
      }
    }
    return const <HubRemoteConfigOption>[];
  }

  /// Switches the active ACP provider of `(nodeId, sessionId)` in-thread.
  Future<void> switchSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelId,
    String? targetModelLabel,
    String? summaryNote,
  }) async {
    if (_isLocalNode(nodeId)) {
      await _requireLocalAcpd().switchSessionProvider(
        sessionId: sessionId,
        targetAgentId: targetAgentId,
        targetAgentName: targetAgentName,
        targetModelId: targetModelId,
        targetModelLabel: targetModelLabel,
        summaryNote: summaryNote,
      );
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: true,
      );
      return;
    }
    await _getDirectRouter().switchRemoteSessionProvider(
      nodeId: nodeId,
      sessionId: sessionId,
      targetAgentId: targetAgentId,
      targetModelId: targetModelId,
      summaryNote: summaryNote,
    );
    subscribeSession(
      nodeId,
      sessionId,
      trigger: HubSubscribeTrigger.manual,
      forceFullSnapshot: true,
    );
  }

  /// Returns whether rename/delete mutations are currently available for
  /// sessions hosted on [nodeId].
  bool canManageSession(String nodeId) {
    final node = _nodeById(nodeId);
    if (node != null && !node.online) return false;
    final hasOverride = _getNodesOverride() != null;
    if (_isLocalNode(nodeId)) {
      return _getLocalAcpd() != null || hasOverride;
    }
    return _getDirectRouter().isNodeReachable(nodeId) || hasOverride;
  }

  /// Renames a local or remote session and updates cached node/mirror state.
  Future<void> renameSession({
    required String nodeId,
    required String sessionId,
    required String title,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return;
    final localAcpd = _getLocalAcpd();
    final override = _getNodesOverride();
    if (_isLocalNode(nodeId)) {
      if (localAcpd != null) {
        await localAcpd.updateSessionMetadata(
          sessionId: sessionId,
          title: cleanTitle,
        );
      }
    } else if (_getDirectRouter().isNodeReachable(nodeId)) {
      final res = await _callRemoteMcpTool(
        nodeId: nodeId,
        toolName: 'polyglot_update_session',
        args: <String, Object?>{'id': sessionId, 'title': cleanTitle},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to rename remote session.',
        );
      }
      unawaited(_refreshNodes());
    } else if (override == null) {
      throw StateError('Node is offline.');
    }
    final latestOverride = _getNodesOverride();
    if (latestOverride != null) {
      _setNodesOverride(
        List<HubNodeInfo>.unmodifiable(
          latestOverride.map((n) {
            if (n.nodeId != nodeId) return n;
            return n.copyWith(
              sessions: List<HubRemoteSession>.unmodifiable(
                n.sessions.map(
                  (s) => s.id == sessionId ? s.copyWith(title: cleanTitle) : s,
                ),
              ),
            );
          }),
        ),
      );
    }
    _mirrors.updateSessionTitle(nodeId, sessionId, cleanTitle);
    _notifyNodesChanged();
    _notifySessionChanged(nodeId, sessionId);
  }

  /// Returns the latest sanitized 1–2 line message excerpt for
  /// `(nodeId, sessionId)` from already-loaded in-memory session mirrors or
  /// the local session store cache (strictly zero disk scans).
  String? latestSessionPreview(String nodeId, String sessionId) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    if (mirror != null && mirror.entries.isNotEmpty) {
      for (var i = mirror.entries.length - 1; i >= 0; i--) {
        final entry = mirror.entries[i];
        final type = entry.type;
        if (type != 'agent_message' &&
            type != 'assistant_message' &&
            type != 'assistant' &&
            type != 'user_prompt' &&
            type != 'user') {
          continue;
        }
        final excerpt = sanitizeSessionExcerpt(entry.text);
        if (excerpt != null) return excerpt;
      }
    }
    if (_isLocalNode(nodeId)) {
      return _getLocalAcpd()?.sessionStore.latestPreviewFor(sessionId);
    }
    return null;
  }

  /// Pins or unpins a local or remote session and updates cached node state.
  Future<void> togglePinSession({
    required String nodeId,
    required String sessionId,
    required bool pinned,
  }) async {
    final localAcpd = _getLocalAcpd();
    final override = _getNodesOverride();
    if (_isLocalNode(nodeId)) {
      if (localAcpd != null) {
        await localAcpd.updateSessionMetadata(
          sessionId: sessionId,
          pinned: pinned,
        );
      }
    } else if (_getDirectRouter().isNodeReachable(nodeId)) {
      final res = await _callRemoteMcpTool(
        nodeId: nodeId,
        toolName: 'polyglot_update_session',
        args: <String, Object?>{'id': sessionId, 'pinned': pinned},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to update session pin.',
        );
      }
      unawaited(_refreshNodes());
    } else if (override == null) {
      throw StateError('Node is offline.');
    }
    final latestOverride = _getNodesOverride();
    if (latestOverride != null) {
      _setNodesOverride(
        List<HubNodeInfo>.unmodifiable(
          latestOverride.map((n) {
            if (n.nodeId != nodeId) return n;
            return n.copyWith(
              sessions: List<HubRemoteSession>.unmodifiable(
                n.sessions.map(
                  (s) => s.id == sessionId
                      ? HubRemoteSession(
                          id: s.id,
                          nodeId: s.nodeId,
                          title: s.title,
                          agentId: s.agentId,
                          status: s.status,
                          workspacePath: s.workspacePath,
                          projectId: s.projectId,
                          worktreeBranch: s.worktreeBranch,
                          hasWorkspace: s.hasWorkspace,
                          pinned: pinned,
                          isActive: s.isActive,
                          entryCount: s.entryCount,
                          queuedPromptCount: s.queuedPromptCount,
                          hasPendingPermission: s.hasPendingPermission,
                          hasPendingQuestion: s.hasPendingQuestion,
                          currentModelId: s.currentModelId,
                          currentModelLabel: s.currentModelLabel,
                          currentModeId: s.currentModeId,
                          currentThoughtLevelLabel: s.currentThoughtLevelLabel,
                          mainlineEpoch: s.mainlineEpoch,
                          activeBranchCount: s.activeBranchCount,
                          updatedAt: s.updatedAt,
                        )
                      : s,
                ),
              ),
            );
          }),
        ),
      );
    }
    _notifyNodesChanged();
    _notifySessionChanged(nodeId, sessionId);
  }

  /// Deletes a local or remote session and clears its cached mirror, detail,
  /// config-overlay, and voice state.
  Future<void> deleteSession({
    required String nodeId,
    required String sessionId,
  }) async {
    final localAcpd = _getLocalAcpd();
    final override = _getNodesOverride();
    if (_isLocalNode(nodeId)) {
      if (localAcpd != null) {
        await localAcpd.deleteSession(sessionId);
      }
    } else if (_getDirectRouter().isNodeReachable(nodeId)) {
      final res = await _callRemoteMcpTool(
        nodeId: nodeId,
        toolName: 'polyglot_delete_session',
        args: <String, Object?>{'id': sessionId},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to delete remote session.',
        );
      }
      unawaited(_refreshNodes());
    } else if (override == null) {
      throw StateError('Node is offline.');
    }
    final latestOverride = _getNodesOverride();
    if (latestOverride != null) {
      _setNodesOverride(
        List<HubNodeInfo>.unmodifiable(
          latestOverride.map((n) {
            if (n.nodeId != nodeId) return n;
            final next = n.sessions.where((s) => s.id != sessionId).toList();
            return n.copyWith(
              sessions: List<HubRemoteSession>.unmodifiable(next),
              activeSessionCount: next.length,
            );
          }),
        ),
      );
    }
    _remoteDetailManager.clearSession(
      PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
    );
    _mirrors.removeMirror(nodeId, sessionId);
    _clearConfigOverlayForSession(nodeId, sessionId);
    unawaited(_voiceStore.deleteForSession(sessionId));
    _syncKeepAliveWorkload();
    _notifyNodesChanged();
  }

  /// Deletes a local session via MCP delegation and clears mirror + config
  /// overlay + keep-alive workload.
  Future<void> deleteLocalSessionForMcp(String sessionId) async {
    await _requireLocalAcpd().deleteSession(sessionId);
    _mirrors.removeMirror(kLocalPhoneNodeId, sessionId);
    _clearConfigOverlayForSession(kLocalPhoneNodeId, sessionId);
    _syncKeepAliveWorkload();
  }
}
