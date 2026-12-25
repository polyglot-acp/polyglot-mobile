part of 'pda_controller.dart';

/// Session-level rename and delete mutations exposed on [PdaController].
extension PdaControllerSessionActions on PdaController {
  /// Returns whether rename/delete mutations are currently available for
  /// sessions hosted on [nodeId].
  bool canManageSession(String nodeId) {
    final node = nodeById(nodeId);
    if (node != null && !node.online) return false;
    if (isLocalNode(nodeId)) {
      return _localAcpd != null || _nodesOverride != null;
    }
    return _transport.isConnected || _nodesOverride != null;
  }

  /// Renames a local or remote session and updates cached node/mirror state.
  Future<void> renameSession({
    required String nodeId,
    required String sessionId,
    required String title,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return;
    if (isLocalNode(nodeId)) {
      if (_localAcpd != null) {
        await _localAcpd!.updateSessionMetadata(
          sessionId: sessionId,
          title: cleanTitle,
        );
      }
    } else if (_transport.isConnected) {
      final res = await _mcpServer.delegate.callRemoteMcpTool(
        nodeId: nodeId,
        toolName: 'polyglot_update_session',
        args: <String, Object?>{'id': sessionId, 'title': cleanTitle},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to rename remote session.',
        );
      }
      unawaited(refreshNodes());
    } else if (_nodesOverride == null) {
      throw StateError('Node is offline.');
    }
    if (_nodesOverride != null) {
      _nodesOverride = List<HubNodeInfo>.unmodifiable(
        _nodesOverride!.map((n) {
          if (n.nodeId != nodeId) return n;
          return n.copyWith(
            sessions: List<HubRemoteSession>.unmodifiable(
              n.sessions.map(
                (s) => s.id == sessionId ? s.copyWith(title: cleanTitle) : s,
              ),
            ),
          );
        }),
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
    if (isLocalNode(nodeId)) {
      return _localAcpd?.sessionStore.latestPreviewFor(sessionId);
    }
    return null;
  }

  /// Pins or unpins a local or remote session and updates cached node state.
  Future<void> togglePinSession({
    required String nodeId,
    required String sessionId,
    required bool pinned,
  }) async {
    if (isLocalNode(nodeId)) {
      if (_localAcpd != null) {
        await _localAcpd!.updateSessionMetadata(
          sessionId: sessionId,
          pinned: pinned,
        );
      }
    } else if (_transport.isConnected) {
      final res = await _mcpServer.delegate.callRemoteMcpTool(
        nodeId: nodeId,
        toolName: 'polyglot_update_session',
        args: <String, Object?>{'id': sessionId, 'pinned': pinned},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to update session pin.',
        );
      }
      unawaited(refreshNodes());
    } else if (_nodesOverride == null) {
      throw StateError('Node is offline.');
    }
    if (_nodesOverride != null) {
      _nodesOverride = List<HubNodeInfo>.unmodifiable(
        _nodesOverride!.map((n) {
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
      );
    }
    _notifyNodesChanged();
    _notifySessionChanged(nodeId, sessionId);
  }

  /// Deletes a local or remote session and clears its cached mirror state.
  Future<void> deleteSession({
    required String nodeId,
    required String sessionId,
  }) async {
    if (isLocalNode(nodeId)) {
      if (_localAcpd != null) {
        await _localAcpd!.deleteSession(sessionId);
      }
    } else if (_transport.isConnected) {
      final res = await _mcpServer.delegate.callRemoteMcpTool(
        nodeId: nodeId,
        toolName: 'polyglot_delete_session',
        args: <String, Object?>{'id': sessionId},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to delete remote session.',
        );
      }
      unawaited(refreshNodes());
    } else if (_nodesOverride == null) {
      throw StateError('Node is offline.');
    }
    if (_nodesOverride != null) {
      _nodesOverride = List<HubNodeInfo>.unmodifiable(
        _nodesOverride!.map((n) {
          if (n.nodeId != nodeId) return n;
          final next = n.sessions.where((s) => s.id != sessionId).toList();
          return n.copyWith(
            sessions: List<HubRemoteSession>.unmodifiable(next),
            activeSessionCount: next.length,
          );
        }),
      );
    }
    _mirrors.removeMirror(nodeId, sessionId);
    unawaited(_voiceStore.deleteForSession(sessionId));
    await clearDeletedSessionOverrides(nodeId: nodeId, sessionId: sessionId);
    _syncKeepAliveWorkload();
    _notifyNodesChanged();
  }

  /// Returns the live or cached ACP `configOptions` for `(nodeId, sessionId)`
  /// without mutating state.
  ///
  /// Resolution order mirrors the session UI: live subscribed mirror ->
  /// persisted local session record -> provider-level cached config options.
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  ) {
    final cleanNodeId = nodeId.trim();
    final cleanSessionId = sessionId.trim();
    if (cleanNodeId.isEmpty || cleanSessionId.isEmpty) {
      return const <HubRemoteConfigOption>[];
    }

    final mirror = _mirrors.mirrorFor(cleanNodeId, cleanSessionId);
    if (mirror != null && mirror.configOptions.isNotEmpty) {
      return mirror.configOptions;
    }

    if (isLocalNode(cleanNodeId)) {
      final rec = _localAcpd?.sessionStore.records[cleanSessionId];
      if (rec != null && rec.configOptions.isNotEmpty) {
        return List<HubRemoteConfigOption>.unmodifiable(
          rec.configOptions.map(HubRemoteConfigOption.fromJson),
        );
      }
    }

    var agentId = mirror?.header?.agentId.trim() ?? '';
    if (agentId.isEmpty && isLocalNode(cleanNodeId)) {
      agentId =
          _localAcpd?.sessionStore.records[cleanSessionId]?.agentId.trim() ??
          '';
    }
    if (agentId.isEmpty) {
      final node = nodeById(cleanNodeId);
      if (node != null) {
        for (final s in node.sessions) {
          if (s.id == cleanSessionId) {
            agentId = s.agentId.trim();
            break;
          }
        }
      }
    }
    if (agentId.isNotEmpty) {
      return cachedConfigOptionsForAgent(cleanNodeId, agentId);
    }
    return const <HubRemoteConfigOption>[];
  }

  /// Applies an ACP session config option (`thought_level`, `model`, `mode`,
  /// etc.) on `(nodeId, sessionId)` using Last-Write-Wins semantics across
  /// both local `acpd-ffi` and remote Relay nodes.
  Future<void> setSessionConfigOption({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) => setSessionConfig(
    nodeId: nodeId,
    sessionId: sessionId,
    configId: configId,
    value: value,
  );
}
