part of 'local_acpd_service.dart';

/// Session creation, prompt/queue control, approvals, config, provider
/// switching, and side-branch lifecycle methods for [LocalAcpdService].
extension LocalAcpdSessions on LocalAcpdService {
  /// Creates a new session on the embedded on-device `AcpdEngine`.
  Future<HubRemoteSession> createSession({
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? modelId,
    String? thoughtLevel,
    bool bypassPermissions = false,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
  }) async {
    final effectiveWorkspace =
        (workspacePath != null && workspacePath.trim().isNotEmpty)
        ? workspacePath.trim()
        : (_diagnostics.workspacesDir.trim().isNotEmpty
              ? _diagnostics.workspacesDir.trim()
              : null);

    final sessionId = LocalAcpdService._generateLocalSessionId();
    final mcpServers = await _resolveMcpServers(sessionId);
    final lifecycleResult = await _hookPipeline.runSessionStart(
      SessionLifecycleContext(
        sessionId: sessionId,
        agentId: agentId?.trim() ?? '',
        workspacePath: effectiveWorkspace ?? '',
        projectId: projectId?.trim(),
        supportsSystemPrompt: false,
      ),
    );
    final hookSubscriptions = _hookPipeline.collectProtocolSubscriptionsJson();
    final hookSystemPromptText = MobileSessionHookPipeline.formatContextEnvelope(
      lifecycleResult.systemPromptBlocks,
    );
    final seededConfigOptions = _cachedRawConfigOptionsForAgent(agentId);
    for (final opt in seededConfigOptions) {
      final id = (opt['id'] as String?)?.toLowerCase() ?? '';
      final cat = (opt['category'] as String?)?.toLowerCase() ?? '';
      if (modelId != null &&
          modelId.trim().isNotEmpty &&
          (cat == 'model' || id == 'model')) {
        opt['currentValue'] = modelId.trim();
      } else if (thoughtLevel != null &&
          thoughtLevel.trim().isNotEmpty &&
          (cat == 'thought_level' ||
              id.contains('thought') ||
              id.contains('reason') ||
              id.contains('effort'))) {
        opt['currentValue'] = thoughtLevel.trim();
      } else if (bypassPermissions &&
          (cat == 'mode' || id == 'mode' || id.contains('permission'))) {
        opt['currentValue'] = 'bypass-permissions';
      }
    }

    final resolvedModelId = (modelId != null && modelId.trim().isNotEmpty)
        ? modelId.trim()
        : LocalAcpdService._extractModelIdFromRawConfigOptions(seededConfigOptions);

    final env = HubEnvelope(
      type: HubMessageType.sessionCreate,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        if (agentId != null && agentId.trim().isNotEmpty)
          'agentId': agentId.trim(),
        if (projectId != null && projectId.trim().isNotEmpty)
          'projectId': projectId.trim(),
        'workspacePath': ?effectiveWorkspace,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
        if (modelId != null && modelId.trim().isNotEmpty)
          'modelId': modelId.trim(),
        if (thoughtLevel != null && thoughtLevel.trim().isNotEmpty)
          'thoughtLevel': thoughtLevel.trim(),
        if (bypassPermissions) 'bypassPermissions': true,
        if (parentSessionId != null && parentSessionId.trim().isNotEmpty)
          'parentSessionId': parentSessionId.trim(),
        if (parentNodeId != null && parentNodeId.trim().isNotEmpty)
          'parentNodeId': parentNodeId.trim(),
        if (notifyParentOnComplete) 'notifyParentOnComplete': true,
        if (seededConfigOptions.isNotEmpty)
          'configOptions': seededConfigOptions,
        'compactionPolicy': _resolveCompactionPolicy(
          agentId: agentId,
          modelId: resolvedModelId,
        ),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
        if (hookSystemPromptText.isNotEmpty)
          'systemPrompt': <String, Object?>{
            'mode': 'append',
            'text': hookSystemPromptText,
          },
        if (lifecycleResult.envOverrides.isNotEmpty)
          'envOverrides': lifecycleResult.envOverrides,
        if (hookSubscriptions.isNotEmpty)
          'hookSubscriptions': hookSubscriptions,
      },
    );

    final HubRemoteSession created;
    try {
      final ack = await _sendCorrelated(env);
      final rawSession = ack['session'];
      HubRemoteSession? resolved;
      if (rawSession is Map) {
        resolved = HubRemoteSession.fromJson(
          rawSession.map((k, v) => MapEntry(k.toString(), v)),
          fallbackNodeId: kLocalPhoneNodeId,
        );
      } else {
        final ackSessionId = (ack['sessionId'] as String?)?.trim() ?? '';
        final knownSessions =
            _localNode?.sessions ?? const <HubRemoteSession>[];
        if (ackSessionId.isNotEmpty) {
          for (final s in knownSessions) {
            if (s.id == ackSessionId) {
              resolved = s;
              break;
            }
          }
          resolved ??= HubRemoteSession(
            id: ackSessionId,
            nodeId: kLocalPhoneNodeId,
            title: (title != null && title.trim().isNotEmpty)
                ? title.trim()
                : 'Local Session',
            agentId: agentId?.trim() ?? '',
            status: 'idle',
            workspacePath: effectiveWorkspace ?? '',
            projectId: projectId,
          );
        }
      }

      if (resolved == null || resolved.id.isEmpty) {
        throw const HubRelayException(
          'Local engine did not return created session metadata.',
          code: 'invalid_ack',
        );
      }
      created = resolved;
    } catch (_) {
      unawaited(
        _hookPipeline.runSessionEnd(
          SessionEndHookContext(
            sessionId: sessionId,
            agentId: agentId?.trim() ?? '',
            workspacePath: effectiveWorkspace ?? '',
            projectId: projectId?.trim(),
          ),
        ),
      );
      rethrow;
    }

    if (created.id != sessionId) {
      unawaited(
        _hookPipeline.runSessionEnd(
          SessionEndHookContext(
            sessionId: sessionId,
            agentId: agentId?.trim() ?? '',
            workspacePath: effectiveWorkspace ?? '',
            projectId: projectId?.trim(),
          ),
        ),
      );
      await _hookPipeline.runSessionStart(
        SessionLifecycleContext(
          sessionId: created.id,
          agentId: created.agentId,
          workspacePath: created.workspacePath,
          projectId: created.projectId,
          supportsSystemPrompt: false,
        ),
      );
    }

    if (resolvedModelId != null && resolvedModelId.isNotEmpty) {
      _sessionActiveModelIds[created.id] = resolvedModelId;
    }
    _deletedSessionIds.remove(created.id);
    _pendingEvictionSessionIds.remove(created.id);
    _pendingEvictionCorrIdBySession.remove(created.id);
    _bumpSessionLifecycleGeneration(created.id);
    _hydratedSessionIds.add(created.id);
    _sessionStore.recordCreatedSession(
      created,
      bypassPermissions: bypassPermissions,
      configOptions: seededConfigOptions,
    );
    _upsertLocalNodeSession(created);
    return created;
  }

  /// Updates a local session's title and/or pinned state via `session.update`
  /// (when hydrated in `acpd-core`) and persists the metadata change atomically.
  /// Cold un-hydrated sessions update directly in [LocalSessionStore] and
  /// `localNode.sessions` without hydrating into Rust.
  Future<void> updateSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    if (_hydratedSessionIds.contains(cleanId) ||
        !_sessionStore.hasSession(cleanId)) {
      final env = HubEnvelope(
        type: LocalHubMessageType.sessionUpdate,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'sessionId': cleanId,
          if (title != null) 'title': title.trim(),
          'pinned': ?pinned,
        },
      );
      await _sendCorrelated(env);
    }
    _sessionStore.recordMetadataUpdate(cleanId, title: title, pinned: pinned);
    final cur = _localNode;
    final cleanTitle = title?.trim();
    final hasTitleChange = cleanTitle != null && cleanTitle.isNotEmpty;
    if (cur != null && (hasTitleChange || pinned != null)) {
      final next = cur.sessions
          .map(
            (s) => s.id == cleanId
                ? HubRemoteSession(
                    id: s.id,
                    nodeId: s.nodeId,
                    title: hasTitleChange ? cleanTitle : s.title,
                    agentId: s.agentId,
                    status: s.status,
                    workspacePath: s.workspacePath,
                    projectId: s.projectId,
                    worktreeBranch: s.worktreeBranch,
                    hasWorkspace: s.hasWorkspace,
                    pinned: pinned ?? s.pinned,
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
          )
          .toList(growable: false);
      _localNode = cur.copyWith(
        sessions: List<HubRemoteSession>.unmodifiable(next),
      );
      _notify();
    }
  }

  /// Deletes a local session from `AcpdEngine` (when hydrated) and removes its
  /// persisted file and lightweight index entry.
  Future<void> deleteSession(String sessionId) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    final existingRecord = _sessionStore.getLoadedRecord(cleanId);
    final existingIndex = _sessionStore.indexEntryFor(cleanId);
    HubRemoteSession? existingHeader;
    final existingSessions = _localNode?.sessions;
    if (existingSessions != null) {
      for (final s in existingSessions) {
        if (s.id == cleanId) {
          existingHeader = s;
          break;
        }
      }
    }
    _clearIdleTracking(cleanId);
    final wasHydrated = _hydratedSessionIds.remove(cleanId);
    final wasHydrating = _hydrationInFlight.containsKey(cleanId);
    final shouldSendEngineDelete =
        wasHydrated || wasHydrating || !_sessionStore.hasSession(cleanId);
    _bumpSessionLifecycleGeneration(cleanId);
    _deletedSessionIds.add(cleanId);
    _pendingEvictionSessionIds.remove(cleanId);
    _pendingEvictionCorrIdBySession.remove(cleanId);
    _engineSubscribedSessionIds.remove(cleanId);
    unawaited(_hydrationInFlight.remove(cleanId));
    _sessionActiveModelIds.remove(cleanId);
    if (shouldSendEngineDelete) {
      final env = HubEnvelope(
        type: LocalHubMessageType.sessionDelete,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': cleanId,
        },
      );
      await _sendCorrelated(env);
    }
    _pendingApprovalsBySession.remove(cleanId);
    _sessionStore.deleteSession(cleanId);
    unawaited(
      _hookPipeline.runSessionEnd(
        SessionEndHookContext(
          sessionId: cleanId,
          agentId:
              existingRecord?.agentId ??
              existingIndex?.agentId ??
              existingHeader?.agentId ??
              '',
          workspacePath:
              existingRecord?.workspacePath ??
              existingIndex?.workspacePath ??
              existingHeader?.workspacePath ??
              '',
          projectId:
              existingRecord?.projectId ??
              existingIndex?.projectId ??
              existingHeader?.projectId,
        ),
      ),
    );
    final cur = _localNode;
    if (cur != null) {
      final next = cur.sessions
          .where((s) => s.id != cleanId)
          .toList(growable: false);
      _localNode = cur.copyWith(
        sessions: List<HubRemoteSession>.unmodifiable(next),
        activeSessionCount: next.length,
      );
      _notify();
    }
  }

  void _upsertLocalNodeSession(HubRemoteSession session) {
    final cur = _localNode;
    if (cur == null) return;
    final next = List<HubRemoteSession>.of(cur.sessions);
    final idx = next.indexWhere((s) => s.id == session.id);
    if (idx >= 0) {
      next[idx] = session;
    } else {
      next.insert(0, session);
    }
    _localNode = cur.copyWith(
      sessions: List<HubRemoteSession>.unmodifiable(next),
      activeSessionCount: next.length,
    );
    _notify();
  }

  /// Subscribes to live `session.snapshot` / `session.delta` frames for a local
  /// session on `AcpdEngine`.
  void subscribeSession(String sessionId, {int? fromSeq}) {
    final cleanId = sessionId.trim();
    if (!isAvailable || cleanId.isEmpty) return;
    final sent = sendEnvelope(
      HubEnvelope(
        type: HubMessageType.sessionSubscribe,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': cleanId,
          if (fromSeq != null && fromSeq > 0) 'fromSeq': fromSeq,
        },
      ),
    );
    if (sent) {
      _engineSubscribedSessionIds.add(cleanId);
    }
  }

  void _markLocalNodeSessionIdle(String sessionId) {
    final cur = _localNode;
    if (cur == null) return;
    var changed = false;
    final next = cur.sessions
        .map((s) {
          if (s.id != sessionId) return s;
          if (!isActiveSessionStatus(s.status) &&
              !s.hasPendingPermission &&
              !s.hasPendingQuestion) {
            return s;
          }
          changed = true;
          return HubRemoteSession(
            id: s.id,
            nodeId: s.nodeId,
            title: s.title,
            agentId: s.agentId,
            status: 'idle',
            workspacePath: s.workspacePath,
            projectId: s.projectId,
            worktreeBranch: s.worktreeBranch,
            hasWorkspace: s.hasWorkspace,
            pinned: s.pinned,
            isActive: false,
            entryCount: s.entryCount,
            queuedPromptCount: s.queuedPromptCount,
            hasPendingPermission: false,
            hasPendingQuestion: false,
            currentModelId: s.currentModelId,
            currentModelLabel: s.currentModelLabel,
            currentModeId: s.currentModeId,
            currentThoughtLevelLabel: s.currentThoughtLevelLabel,
            mainlineEpoch: s.mainlineEpoch,
            activeBranchCount: s.activeBranchCount,
            updatedAt: s.updatedAt,
          );
        })
        .toList(growable: false);
    var nextPendingCount = 0;
    final countedSessions = <String>{};
    for (final entry in _pendingApprovalsBySession.entries) {
      if (entry.value.isNotEmpty) {
        nextPendingCount += entry.value.length;
        countedSessions.add(entry.key);
      }
    }
    for (final s in next) {
      if (countedSessions.contains(s.id)) continue;
      if (s.hasPendingPermission) nextPendingCount += 1;
      if (s.hasPendingQuestion) nextPendingCount += 1;
    }
    if (!changed && nextPendingCount == cur.pendingApprovalCount) return;
    _localNode = cur.copyWith(
      sessions: List<HubRemoteSession>.unmodifiable(next),
      pendingApprovalCount: nextPendingCount,
    );
    _notify();
  }

  /// Gracefully disconnects an idle local ACP child process (`evict: false`
  /// preserves transcript/metadata for seamless cold respawn on next prompt).
  void disconnectSession(String sessionId, {bool evict = false}) {
    final cleanId = sessionId.trim();
    if (!isAvailable || cleanId.isEmpty) return;
    _clearIdleTracking(cleanId);
    _pendingApprovalsBySession.remove(cleanId);
    if (evict) {
      _hydratedSessionIds.remove(cleanId);
      _engineSubscribedSessionIds.remove(cleanId);
      _pendingEvictionSessionIds.add(cleanId);
      _sessionActiveModelIds.remove(cleanId);
    }
    _sessionStore.settleSessionAsTerminal(cleanId, failed: true);
    _markLocalNodeSessionIdle(cleanId);
    final disconnectEnv = HubEnvelope(
      type: LocalHubMessageType.sessionDisconnect,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{'sessionId': cleanId, 'evict': evict},
    );
    if (evict) {
      _pendingEvictionCorrIdBySession[cleanId] = disconnectEnv.id;
    }
    sendEnvelope(disconnectEnv);
  }

  /// Persists terminal settlement for [sessionId] on disk and updates the
  /// cached local node inventory header back to `idle` when a cancel or
  /// disconnect fallback recovers a wedged local session.
  void settlePersistedSessionAsInterrupted(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    _clearIdleTracking(cleanId);
    _pendingApprovalsBySession.remove(cleanId);
    _sessionStore.settleSessionAsTerminal(cleanId, failed: true);
    _markLocalNodeSessionIdle(cleanId);
  }

  /// Dispatches a user prompt to a local session (`dispatchMode`: `'normal'`
  /// auto-queues FIFO when busy; `'steer'` injects mid-turn steering).
  Future<void> sendPrompt({
    required String sessionId,
    required String prompt,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String? senderDeviceName,
    String dispatchMode = 'normal',
    bool forceInterrupt = false,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
    HostTurnMeta? turnMeta,
  }) => _runTrackedSessionRpc(sessionId, () async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    _markSessionActive(sessionId);
    final normalizedMode = dispatchMode == 'steer' ? 'steer' : 'normal';
    final mcpServers = await _resolveMcpServers(sessionId);
    final env = HubEnvelope(
      type: HubMessageType.promptSend,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'prompt': trimmed,
        'dispatchMode': normalizedMode,
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (forceInterrupt) 'forceInterrupt': true,
        if (senderDeviceName != null && senderDeviceName.trim().isNotEmpty)
          'senderDeviceName': senderDeviceName.trim(),
        if (sourceNodeId != null && sourceNodeId.trim().isNotEmpty)
          'sourceNodeId': sourceNodeId.trim(),
        if (sourceSessionId != null && sourceSessionId.trim().isNotEmpty)
          'sourceSessionId': sourceSessionId.trim(),
        'notifyParentOnComplete': ?notifyParentOnComplete,
        if (dispatchId != null && dispatchId.trim().isNotEmpty)
          'dispatchId': dispatchId.trim(),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
        if (turnMeta != null) 'turnMeta': turnMeta.toJson(),
      },
    );
    await _sendCorrelated(env);
  });

  /// Synchronizes caller-side First-Wins `dispatchId` and monotonic child-turn
  /// watermark state into embedded `acpd-core` (`orchestration.wakeup.control`,
  /// `PLG-44`). Awaits the local `ack` with a short bounded timeout for strict
  /// happens-before ordering, while gracefully ignoring unsupported/unavailable
  /// errors on pre-PLG-44 native binaries.
  Future<void> sendWakeupControl({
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
    if (!isAvailable) return;
    final cleanParent = parentSessionId.trim();
    if (cleanParent.isEmpty) return;
    try {
      await _sendCorrelated(
        HubEnvelope(
          type: HubMessageType.orchestrationWakeupControl,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'action': action,
            'parentSessionId': cleanParent,
            if (dispatchId != null && dispatchId.trim().isNotEmpty)
              'dispatchId': dispatchId.trim(),
            if (waitForTurn) 'waitForTurn': true,
            if (completed) 'completed': true,
            if (childNodeId != null && childNodeId.trim().isNotEmpty)
              'childNodeId': childNodeId.trim(),
            if (childSessionId != null && childSessionId.trim().isNotEmpty)
              'childSessionId': childSessionId.trim(),
            if (observedMainlineEpoch != null && observedMainlineEpoch >= 0)
              'observedMainlineEpoch': observedMainlineEpoch,
            if (observedTurnIndex != null && observedTurnIndex > 0)
              'observedTurnIndex': observedTurnIndex,
          },
        ),
        timeout: const Duration(seconds: 2),
      );
    } catch (_) {
      // Best-effort compatibility with pre-PLG-44 libacpd_ffi.so binaries.
    }
  }

  /// Controls a local session's FIFO prompt queue (`remove`, `clear`, `pause`,
  /// `resume`, or `update`).
  Future<void> controlPromptQueue({
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final env = HubEnvelope(
      type: LocalHubMessageType.promptQueueControl,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'action': action,
        if (itemId != null && itemId.isNotEmpty) 'itemId': itemId,
        'text': ?text,
        'workflowModeName': ?workflowModeName,
        if (pauseReason != null && pauseReason.isNotEmpty)
          'pauseReason': pauseReason,
      },
    );
    await _sendCorrelated(env);
  });

  /// Cancels an active turn on a local session.
  void cancelTurn(String sessionId) {
    final cleanId = sessionId.trim();
    if (!isAvailable || cleanId.isEmpty) return;
    if (_sessionStore.hasSession(cleanId) &&
        !_hydratedSessionIds.contains(cleanId)) {
      return;
    }
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.promptCancel,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': cleanId,
        },
      ),
    );
  }

  /// Resolves a pending local tool/permission approval on `AcpdEngine`.
  Future<void> decideApproval({
    required String approvalId,
    required String sessionId,
    required HubApprovalOutcome outcome,
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final env = HubEnvelope(
      type: HubMessageType.approvalDecide,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'approvalId': approvalId,
        'sessionId': sessionId,
        'outcome': outcome.toJson(),
      },
    );
    await _sendCorrelated(env);
  });

  /// Updates an ACP configuration option (`model`, `thought_level`, `mode`,
  /// etc.) on a local session.
  Future<void> setSessionConfig({
    required String sessionId,
    required String configId,
    required String value,
    bool syncCompactionPolicy = true,
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionConfigSet,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        'configId': configId,
        'value': value,
      },
    );
    await _sendCorrelated(env);
    _sessionStore.recordConfigOverride(
      sessionId,
      configId: configId,
      value: value,
    );
    if (configId.trim().toLowerCase() == 'model') {
      final cleanModel = value.trim();
      if (cleanModel.isNotEmpty) {
        _sessionActiveModelIds[sessionId] = cleanModel;
      } else {
        _sessionActiveModelIds.remove(sessionId);
      }
      if (syncCompactionPolicy && isAvailable && !_disposed) {
        final agentId = _agentIdForSession(sessionId);
        if (agentId.isNotEmpty) {
          await _syncSessionCompactionPolicy(
            sessionId,
            agentId: agentId,
            modelId: cleanModel.isNotEmpty ? cleanModel : null,
          );
        }
      }
    }
  });

  /// Triggers provider compaction (`session.compact`) on a local session.
  Future<void> compactSession({
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final trimmed = instructions?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCompact,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        if (trimmed != null && trimmed.isNotEmpty) 'instructions': trimmed,
        'trigger': trigger,
      },
    );
    await _sendCorrelated(env);
  });

  /// Switches the active ACP provider of a local session in-thread via
  /// `session.switch_provider`, optionally applying an initial [targetModelId].
  Future<HubRemoteSession?> switchSessionProvider({
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelId,
    String? targetModelLabel,
    String? summaryNote,
  }) => _runTrackedSessionRpc(sessionId, () async {
    final cleanSessionId = sessionId.trim();
    final cleanTargetId = targetAgentId.trim();
    if (cleanSessionId.isEmpty || cleanTargetId.isEmpty) return null;
    if (needsSessionHydration(cleanSessionId)) {
      await ensureSessionHydrated(cleanSessionId);
    }
    final mcpServers = await _resolveMcpServers(cleanSessionId);
    final resolvedTargetModelId =
        (targetModelId != null && targetModelId.trim().isNotEmpty)
        ? targetModelId.trim()
        : LocalAcpdService._extractModelIdFromRawConfigOptions(
            _cachedRawConfigOptionsForAgent(cleanTargetId),
          );
    final env = HubEnvelope(
      type: HubMessageType.sessionSwitchProvider,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanSessionId,
        'targetAgentId': cleanTargetId,
        if (targetAgentName != null && targetAgentName.trim().isNotEmpty)
          'targetAgentName': targetAgentName.trim(),
        if (targetModelLabel != null && targetModelLabel.trim().isNotEmpty)
          'targetModelLabel': targetModelLabel.trim(),
        if (summaryNote != null && summaryNote.trim().isNotEmpty)
          'summaryNote': summaryNote.trim(),
        'compactionPolicy': _resolveCompactionPolicy(
          agentId: cleanTargetId,
          modelId: resolvedTargetModelId,
        ),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    final ack = await _sendCorrelated(env);
    final ackDetail = (ack['detail'] as String?)?.trim().toLowerCase() ?? '';
    if (ackDetail != 'provider_unchanged') {
      _hookPipeline.notifyProviderSwitched(cleanSessionId);
    }
    if (resolvedTargetModelId != null && resolvedTargetModelId.isNotEmpty) {
      _sessionActiveModelIds[cleanSessionId] = resolvedTargetModelId;
    } else {
      _sessionActiveModelIds.remove(cleanSessionId);
    }
    HubRemoteSession? updated;
    final rawSession = ack['session'];
    if (rawSession is Map) {
      updated = HubRemoteSession.fromJson(
        rawSession.map((k, v) => MapEntry(k.toString(), v)),
        fallbackNodeId: kLocalPhoneNodeId,
      );
      _upsertLocalNodeSession(updated);
    }
    if (targetModelId != null && targetModelId.trim().isNotEmpty) {
      await setSessionConfig(
        sessionId: cleanSessionId,
        configId: 'model',
        value: targetModelId.trim(),
        syncCompactionPolicy: false,
      );
    }
    return updated;
  });

  /// Spawns parallel ADR 0007 side branches (`session.branch.broadcast`) on a
  /// local session and returns the created [PdaSideBranch] descriptors.
  Future<List<PdaSideBranch>> broadcastBranches({
    required String sessionId,
    required String prompt,
    required List<PdaBranchTargetSpec> targets,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String? anchorEntryId,
    bool? autoLand,
    String? returnPolicy,
    int fanoutDepth = 0,
  }) => _runTrackedSessionRpc(sessionId, () async {
    final cleanSessionId = sessionId.trim();
    final trimmedPrompt = prompt.trim();
    if (cleanSessionId.isEmpty || targets.isEmpty) {
      return const <PdaSideBranch>[];
    }
    if (needsSessionHydration(cleanSessionId)) {
      await ensureSessionHydrated(cleanSessionId);
    }
    _markSessionActive(cleanSessionId);
    final allReadOnly = targets.every((t) => !t.bypassPermissions);
    final mcpServers = await _resolveMcpServers(
      cleanSessionId,
      includePlan: false,
      readOnlyBranch: allReadOnly,
    );
    final cleanPolicy = returnPolicy?.trim();
    final effectiveReturnPolicy =
        (cleanPolicy != null && cleanPolicy.isNotEmpty)
        ? cleanPolicy
        : (autoLand == true ? 'direct' : 'manual');
    final effectiveAutoLand = autoLand ?? (effectiveReturnPolicy == 'direct');
    final cleanAnchor = anchorEntryId?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanSessionId,
        'prompt': trimmedPrompt,
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        if (cleanAnchor != null && cleanAnchor.isNotEmpty)
          'anchorEntryId': cleanAnchor,
        if (effectiveAutoLand) 'autoLand': true,
        'returnPolicy': effectiveReturnPolicy,
        if (fanoutDepth > 0) 'fanoutDepth': fanoutDepth,
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    final result = await _sendCorrelated(env);
    return PdaSideBranch.listFromJson(result['branches']);
  });

  /// Sends a multi-turn follow-up prompt directly to an active ADR 0007 side
  /// branch (`session.branch.send`) on a local session.
  Future<void> sendBranchPrompt({
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) => _runTrackedSessionRpc(sessionId, () async {
    final cleanSessionId = sessionId.trim();
    final cleanBranchId = branchId.trim();
    final trimmed = prompt.trim();
    if (cleanSessionId.isEmpty || cleanBranchId.isEmpty || trimmed.isEmpty) {
      return;
    }
    if (needsSessionHydration(cleanSessionId)) {
      await ensureSessionHydrated(cleanSessionId);
    }
    _markSessionActive(cleanSessionId);
    final mcpServers = await _resolveMcpServers(
      cleanSessionId,
      branchId: cleanBranchId,
      includePlan: false,
      readOnlyBranch: !bypassPermissions,
    );
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanSessionId,
        'branchId': cleanBranchId,
        'prompt': trimmed,
        if (bypassPermissions) 'bypassPermissions': true,
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    await _sendCorrelated(env);
  });

  /// Lands an ADR 0007 side branch back onto the session mainline
  /// (`session.branch.land`).
  Future<Map<String, Object?>> landBranch({
    required String sessionId,
    required String branchId,
    String? summaryText,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String landedBy = 'user',
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final cleanSummary = summaryText?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
        if (cleanSummary != null && cleanSummary.isNotEmpty)
          'summaryText': cleanSummary,
        'disposeUpstream': disposeUpstream,
        if (switchAdopted) 'switchAdopted': true,
        'landedBy': landedBy,
      },
    );
    return _sendCorrelated(env, timeout: const Duration(seconds: 45));
  });

  /// Pulls active mainline delta entries, sibling summary indices, and optional
  /// sibling peer entries on demand (`session.branch.peek`, ADR 0007).
  Future<Map<String, Object?>> peekBranch({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) => _runTrackedSessionRpc(sessionId, () async {
    final cleanSessionId = sessionId.trim();
    if (cleanSessionId.isEmpty) {
      return const <String, Object?>{};
    }
    if (needsSessionHydration(cleanSessionId)) {
      await ensureSessionHydrated(cleanSessionId);
    }
    final cleanBranchId = branchId?.trim();
    final cleanSince = sinceEntryId?.trim();
    final cleanReadBranch = readBranchId?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPeek,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanSessionId,
        if (cleanBranchId != null && cleanBranchId.isNotEmpty)
          'branchId': cleanBranchId,
        if (cleanSince != null && cleanSince.isNotEmpty)
          'sinceEntryId': cleanSince,
        'includeSiblingSummaries': includeSiblingSummaries,
        if (cleanReadBranch != null && cleanReadBranch.isNotEmpty)
          'readBranchId': cleanReadBranch,
      },
    );
    return _sendCorrelated(env);
  });

  /// Prunes and disposes an ADR 0007 side branch (`session.branch.prune`).
  Future<void> pruneBranch({
    required String sessionId,
    required String branchId,
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
        'reason': 'pruned',
      },
    );
    await _sendCorrelated(env);
  });

  /// Cancels an active turn inside an ADR 0007 side branch
  /// (`session.branch.cancel`).
  Future<void> cancelBranch({
    required String sessionId,
    required String branchId,
  }) => _runTrackedSessionRpc(sessionId, () async {
    if (needsSessionHydration(sessionId)) {
      await ensureSessionHydrated(sessionId);
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
      },
    );
    await _sendCorrelated(env);
  });

  /// Cancels a detached background task on a local session
  /// (`session.background_task.cancel`).
  Future<void> cancelBackgroundTask({
    required String sessionId,
    required String taskId,
  }) => _runTrackedSessionRpc(sessionId, () async {
    final cleanSessionId = sessionId.trim();
    final cleanTaskId = taskId.trim();
    if (cleanSessionId.isEmpty || cleanTaskId.isEmpty) return;
    if (needsSessionHydration(cleanSessionId)) {
      await ensureSessionHydrated(cleanSessionId);
    }
    final env = HubEnvelope(
      type: LocalHubMessageType.sessionBackgroundTaskCancel,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': cleanSessionId,
        'taskId': cleanTaskId,
      },
    );
    await _sendCorrelated(env);
  });

}
