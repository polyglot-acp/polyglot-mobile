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
    _clearAckedConfigOverridesForSession(nodeId, sessionId);
    unawaited(_voiceStore.deleteForSession(sessionId));
    _syncKeepAliveWorkload();
    _notifyNodesChanged();
  }

  /// Ack-to-delta read-your-own-writes overlay keyed per [PdaController] and
  /// `(nodeId, sessionId, configId)`. Never blocks writes (pure LWW); tracks
  /// `mirror.configOptions` list identity so unrelated streaming deltas do not
  /// evict it while any authoritative snapshot / `config_options_replace`
  /// expires it immediately.
  static final Expando<Map<String, _AckedConfigOverride>> _ackedConfigOverrides =
      Expando<Map<String, _AckedConfigOverride>>('pdaAckedConfigOverrides');
  static final Expando<Map<String, int>> _configWriteGenerations =
      Expando<Map<String, int>>('pdaConfigWriteGenerations');

  Map<String, _AckedConfigOverride> get _ackedConfigMap =>
      _ackedConfigOverrides[this] ??= <String, _AckedConfigOverride>{};

  Map<String, int> get _configWriteGenMap =>
      _configWriteGenerations[this] ??= <String, int>{};

  static String _ackedConfigKey(
    String nodeId,
    String sessionId,
    String configId,
  ) => '$nodeId::$sessionId::$configId';

  void _clearAckedConfigOverridesForSession(String nodeId, String sessionId) {
    final prefix = '${nodeId.trim()}::${sessionId.trim()}::';
    _ackedConfigOverrides[this]?.removeWhere((k, _) => k.startsWith(prefix));
    _configWriteGenerations[this]?.removeWhere((k, _) => k.startsWith(prefix));
  }

  List<HubRemoteConfigOption> _rawSessionConfigOptions(
    String cleanNodeId,
    String cleanSessionId, {
    required RemoteSessionMirror? mirror,
  }) {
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
    return agentId.isNotEmpty
        ? cachedConfigOptionsForAgent(cleanNodeId, agentId)
        : const <HubRemoteConfigOption>[];
  }

  /// Returns the live or cached ACP `configOptions` for `(nodeId, sessionId)`
  /// without mutating state (live mirror -> local session record -> agent cache),
  /// overlaying any still-valid ack-before-delta LWW write.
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
    final base = _rawSessionConfigOptions(
      cleanNodeId,
      cleanSessionId,
      mirror: mirror,
    );

    final map = _ackedConfigOverrides[this];
    if (base.isEmpty || map == null || map.isEmpty) return base;

    final liveMirrorOpts = (mirror != null && mirror.configOptions.isNotEmpty)
        ? mirror.configOptions
        : null;
    var patched = false;
    final out = List<HubRemoteConfigOption>.of(base);
    for (var i = 0; i < out.length; i++) {
      final opt = out[i];
      final key = _ackedConfigKey(cleanNodeId, cleanSessionId, opt.id);
      final acked = map[key];
      if (acked == null) continue;
      if (!identical(liveMirrorOpts, acked.mirrorOpts) ||
          acked.baseValue != opt.currentValue) {
        map.remove(key);
        continue;
      }
      if (opt.currentValue != acked.value) {
        out[i] = HubRemoteConfigOption(
          id: opt.id,
          name: opt.name,
          category: opt.category,
          description: opt.description,
          currentValue: acked.value,
          options: opt.options,
        );
        patched = true;
      }
    }
    return patched ? List<HubRemoteConfigOption>.unmodifiable(out) : base;
  }

  /// Captures the pre-await mirror list identity and monotonic per-key write
  /// generation before dispatching a `session.config.set` RPC so late acks
  /// cannot overwrite newer concurrent writes or in-flight authoritative deltas.
  ({List<HubRemoteConfigOption>? mirrorOpts, int generation})
  _beginConfigWrite({
    required String nodeId,
    required String sessionId,
    required String configId,
  }) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final preMirrorOpts = (mirror != null && mirror.configOptions.isNotEmpty)
        ? mirror.configOptions
        : null;
    final key = _ackedConfigKey(nodeId, sessionId, configId);
    final nextGen = (_configWriteGenMap[key] ?? 0) + 1;
    _configWriteGenMap[key] = nextGen;
    return (mirrorOpts: preMirrorOpts, generation: nextGen);
  }

  void _finishConfigWrite({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
    required List<HubRemoteConfigOption>? preMirrorOpts,
    required int generation,
  }) {
    if (nodeId.isEmpty || sessionId.isEmpty || configId.isEmpty) return;
    final key = _ackedConfigKey(nodeId, sessionId, configId);
    if (_configWriteGenMap[key] != generation) return;

    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final postMirrorOpts = (mirror != null && mirror.configOptions.isNotEmpty)
        ? mirror.configOptions
        : null;
    if (!identical(postMirrorOpts, preMirrorOpts)) {
      _ackedConfigOverrides[this]?.remove(key);
      return;
    }

    final rawOpts = _rawSessionConfigOptions(nodeId, sessionId, mirror: mirror);
    String? baseVal;
    for (final opt in rawOpts) {
      if (opt.id == configId) {
        baseVal = opt.currentValue;
        break;
      }
    }
    if (baseVal == value) {
      _ackedConfigOverrides[this]?.remove(key);
      return;
    }
    _ackedConfigMap[key] = (
      value: value,
      mirrorOpts: postMirrorOpts,
      baseValue: baseVal,
    );
  }
}

typedef _AckedConfigOverride = ({
  String value,
  List<HubRemoteConfigOption>? mirrorOpts,
  String? baseValue,
});
