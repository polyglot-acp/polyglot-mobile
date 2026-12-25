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
    _clearAckedConfigOverridesForSession(nodeId, sessionId);
    unawaited(_voiceStore.deleteForSession(sessionId));
    await clearDeletedSessionOverrides(nodeId: nodeId, sessionId: sessionId);
    _syncKeepAliveWorkload();
    _notifyNodesChanged();
  }

  /// Ack-to-delta read-your-own-writes overlay keyed per [PdaController] and
  /// `(nodeId, sessionId, configId)`. Never blocks writes (pure LWW); auto-
  /// expires as soon as the live mirror's `lastSeq` or local record advances.
  static final Expando<Map<String, _AckedConfigOverride>> _ackedConfigOverrides =
      Expando<Map<String, _AckedConfigOverride>>('pdaAckedConfigOverrides');

  Map<String, _AckedConfigOverride> get _ackedConfigMap =>
      _ackedConfigOverrides[this] ??= <String, _AckedConfigOverride>{};

  static String _ackedConfigKey(
    String nodeId,
    String sessionId,
    String configId,
  ) => '$nodeId::$sessionId::$configId';

  void _clearAckedConfigOverridesForSession(String nodeId, String sessionId) {
    final map = _ackedConfigOverrides[this];
    if (map == null || map.isEmpty) return;
    final prefix = '${nodeId.trim()}::${sessionId.trim()}::';
    map.removeWhere((k, _) => k.startsWith(prefix));
  }

  String? _localRecordConfigValue(String sessionId, String configId) {
    final rec = _localAcpd?.sessionStore.records[sessionId];
    if (rec == null) return null;
    for (final opt in rec.configOptions) {
      if (opt['id'] == configId) return opt['currentValue'] as String?;
    }
    return null;
  }

  List<HubRemoteConfigOption> _rawSessionConfigOptions(
    String cleanNodeId,
    String cleanSessionId, {
    required RemoteSessionMirror? mirror,
  }) {
    final hasMirrorOpts = mirror != null && mirror.configOptions.isNotEmpty;
    if (hasMirrorOpts) return mirror.configOptions;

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

  /// Returns the live or cached ACP `configOptions` for `(nodeId, sessionId)`
  /// without mutating state.
  ///
  /// Resolution order mirrors the session UI: live subscribed mirror ->
  /// persisted local session record -> provider-level cached config options.
  /// Any freshly acked `setSessionConfigOption` value bridges the brief window
  /// before an async `session.delta(config_options_replace)` arrives and
  /// auto-expires the instant a newer snapshot/delta or external record write
  /// is observed.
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
    final hasMirrorOpts = mirror != null && mirror.configOptions.isNotEmpty;
    final base = _rawSessionConfigOptions(
      cleanNodeId,
      cleanSessionId,
      mirror: mirror,
    );

    final map = _ackedConfigOverrides[this];
    if (base.isEmpty || map == null || map.isEmpty) return base;

    final liveMirrorOpts = hasMirrorOpts ? mirror.configOptions : null;
    var patched = false;
    final out = List<HubRemoteConfigOption>.of(base);
    for (var i = 0; i < out.length; i++) {
      final opt = out[i];
      final key = _ackedConfigKey(cleanNodeId, cleanSessionId, opt.id);
      final acked = map[key];
      if (acked == null) continue;
      final liveRecVal = isLocalNode(cleanNodeId)
          ? _localRecordConfigValue(cleanSessionId, opt.id)
          : null;
      final externallyUpdatedRecord =
          liveRecVal != null &&
          liveRecVal != acked.value &&
          liveRecVal != acked.observedRecordValue;
      // Compare mirror.configOptions list identity rather than mirror.lastSeq
      // so unrelated streaming deltas (text_append, tool_call_patch, etc.) do
      // not evict the ack overlay before `config_options_replace` arrives,
      // while any authoritative snapshot/config_options_replace (which allocates
      // a fresh list) expires the overlay immediately.
      final stillMatchesObservedEpoch =
          acked.hadMirrorOpts == hasMirrorOpts &&
          identical(liveMirrorOpts, acked.observedMirrorOptions) &&
          acked.observedBaseValue == opt.currentValue &&
          !externallyUpdatedRecord;
      if (!stillMatchesObservedEpoch) {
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

  void _recordAckedConfigOverride({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) {
    final cleanNodeId = nodeId.trim();
    final cleanSessionId = sessionId.trim();
    final cleanConfigId = configId.trim();
    if (cleanNodeId.isEmpty || cleanSessionId.isEmpty || cleanConfigId.isEmpty) {
      return;
    }
    final mirror = _mirrors.mirrorFor(cleanNodeId, cleanSessionId);
    final hasMirrorOpts = mirror != null && mirror.configOptions.isNotEmpty;
    final rawOpts = _rawSessionConfigOptions(
      cleanNodeId,
      cleanSessionId,
      mirror: mirror,
    );
    String? baseVal;
    for (final opt in rawOpts) {
      if (opt.id == cleanConfigId) {
        baseVal = opt.currentValue;
        break;
      }
    }
    final key = _ackedConfigKey(cleanNodeId, cleanSessionId, cleanConfigId);
    if (baseVal == value) {
      _ackedConfigOverrides[this]?.remove(key);
      return;
    }
    _ackedConfigMap[key] = _AckedConfigOverride(
      value: value,
      hadMirrorOpts: hasMirrorOpts,
      observedMirrorOptions: hasMirrorOpts ? mirror.configOptions : null,
      observedBaseValue: baseVal,
      observedRecordValue: isLocalNode(cleanNodeId)
          ? _localRecordConfigValue(cleanSessionId, cleanConfigId)
          : null,
    );
  }

  /// Applies an ACP session config option (`thought_level`, `model`, `mode`,
  /// etc.) on `(nodeId, sessionId)` using Last-Write-Wins semantics shared
  /// directly with [setSessionConfig] across local and remote Relay nodes.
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

final class _AckedConfigOverride {
  const _AckedConfigOverride({
    required this.value,
    required this.hadMirrorOpts,
    required this.observedMirrorOptions,
    required this.observedBaseValue,
    required this.observedRecordValue,
  });

  final String value;
  final bool hadMirrorOpts;
  final List<HubRemoteConfigOption>? observedMirrorOptions;
  final String? observedBaseValue;
  final String? observedRecordValue;
}
