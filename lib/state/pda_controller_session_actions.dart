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
    _remoteDetailManager.clearSession(
      PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
    );
    _mirrors.removeMirror(nodeId, sessionId);
    _configOverlay.clearForSession(nodeId, sessionId);
    unawaited(_voiceStore.deleteForSession(sessionId));
    _syncKeepAliveWorkload();
    _notifyNodesChanged();
  }
}
