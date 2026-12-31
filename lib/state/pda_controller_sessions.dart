part of 'pda_controller.dart';

/// Session subscription, creation, provider switching, skills/files, and
/// branch orchestration methods for [PdaController].
extension PdaControllerSessions on PdaController {
  /// Subscribes to live snapshots/deltas for `(nodeId, sessionId)`.
  ///
  /// [trigger] is required with no default so every call site explicitly marks
  /// user-initiated subscribes ([HubSubscribeTrigger.manual]) vs automatic
  /// recovery/resubscribe paths ([HubSubscribeTrigger.auto]).
  void subscribeSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    bool forceFullSnapshot = false,
  }) {
    final fromSeq = _mirrors.markSubscribed(nodeId, sessionId);
    if (isLocalNode(nodeId)) {
      _localAcpd?.subscribeSession(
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

  /// Single remote `session.subscribe` exit shared by manual and automatic paths.
  ///
  /// Manual subscribes refill the session's auto-resubscribe budget; automatic
  /// subscribes spend 1 unit from the shared per-session budget and are skipped
  /// once exhausted until the user manually subscribes or the session makes
  /// confirmed progress (`session.snapshot`, `session.delta`, `ack up_to_date`).
  bool _sendRemoteSubscribe(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    String? autoReason,
  }) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref == null || !_transport.isConnected) return false;
    if (trigger == HubSubscribeTrigger.manual) {
      _autoResubscribe.refill(ref, clearNodePause: true);
    } else if (!_autoResubscribe.trySpend(ref)) {
      _diagnosticsLog.warn(
        'sync',
        'Auto-resubscribe budget exhausted for ${ref.nodeId}/${ref.sessionId}'
            '${autoReason != null ? ' ($autoReason)' : ''}; '
            'waiting for manual resync or live session progress',
      );
      return false;
    }
    _transport.subscribeRemoteSession(
      ref.nodeId,
      ref.sessionId,
      trigger: trigger,
      fromSeq: fromSeq,
    );
    return true;
  }

  /// Forces a fresh `session.snapshot` (reconnecting first if offline on a
  /// remote node).
  Future<void> forceResyncSession(String nodeId, String sessionId) async {
    _diagnosticsLog.info(
      'sync',
      'Manual resync requested for $nodeId/$sessionId',
    );
    if (isLocalNode(nodeId)) {
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: true,
      );
      return;
    }
    if (!_transport.isConnected) {
      await connect(preserveMirrors: true);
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

    if (isLocalNode(nodeId)) {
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
          senderDeviceName: _settings.deviceName,
          sourceNodeId: parentNodeId,
          sourceSessionId: parentSessionId,
          notifyParentOnComplete: notifyParentOnComplete ? true : null,
        );
        _syncKeepAliveWorkload();
      }
      return created;
    }

    final result = await _transport.createRemoteSessionWithResult(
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
          await setSessionConfig(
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
      _transport.sendRemotePrompt(
        nodeId: nodeId,
        sessionId: created.id,
        prompt: cleanInitialPrompt,
        senderDeviceName: _settings.deviceName,
      );
      return created;
    }

    if (modelId != null && modelId.trim().isNotEmpty) {
      unawaited(
        setSessionConfig(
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
        setSessionConfig(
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
        setSessionConfig(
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
    final node = nodeById(nodeId);
    if (node == null || node.agents.isEmpty) return const <HubRemoteAgent>[];
    final installed = node.agents.where((a) => a.installed).toList();
    final others = node.agents.where((a) => !a.installed).toList();
    return List<HubRemoteAgent>.unmodifiable(<HubRemoteAgent>[
      ...installed,
      ...others,
    ]);
  }

  /// Returns cached ACP `configOptions` (models, reasoning levels, modes) for
  /// [agentId] on [nodeId] so newly created cold sessions render controls
  /// immediately before the first prompt spawns an ACP child process.
  List<HubRemoteConfigOption> cachedConfigOptionsForAgent(
    String nodeId,
    String agentId,
  ) {
    final cleanAgentId = agentId.trim();
    if (cleanAgentId.isEmpty) return const <HubRemoteConfigOption>[];
    final node = nodeById(nodeId);
    if (node != null) {
      for (final agent in node.agents) {
        if (agent.id == cleanAgentId && agent.configOptions.isNotEmpty) {
          return agent.configOptions;
        }
      }
    }
    if (isLocalNode(nodeId)) {
      return _localAcpd?.cachedConfigOptionsForAgent(cleanAgentId) ??
          const <HubRemoteConfigOption>[];
    }
    // Fallback to any already-hydrated mirror on the same remote node with
    // the same provider.
    for (final mirror in _mirrors.mirrors.values) {
      if (mirror.nodeId == nodeId &&
          mirror.header?.agentId == cleanAgentId &&
          mirror.configOptions.isNotEmpty) {
        return mirror.configOptions;
      }
    }
    return const <HubRemoteConfigOption>[];
  }

  /// Returns tracked ADR 0007 side branches for `(nodeId, sessionId)`.
  List<PdaSideBranch> sideBranchesFor(String nodeId, String sessionId) =>
      _mirrors.sideBranchesFor(nodeId, sessionId);

  /// Returns an immutable per-`branchId` entry index for `(nodeId, sessionId)`.
  Map<String, List<HubRemoteTranscriptEntry>> branchEntriesMapFor(
    String nodeId,
    String sessionId,
  ) => _mirrors.branchEntriesMapFor(nodeId, sessionId);

  /// Returns cached non-detached transcript entries for [branchId] in $O(1)$.
  List<HubRemoteTranscriptEntry> branchEntriesFor(
    String nodeId,
    String sessionId,
    String branchId,
  ) => _mirrors.branchEntriesFor(nodeId, sessionId, branchId);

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
    if (isLocalNode(nodeId)) {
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
    await _transport.switchRemoteSessionProvider(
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

  /// Spawns parallel ADR 0007 side branches (`session.branch.broadcast`) for
  /// `(nodeId, sessionId)` on either the local FFI engine or a remote Node.
  Future<List<PdaSideBranch>> broadcastBranches({
    required String nodeId,
    required String sessionId,
    required String prompt,
    required List<PdaBranchTargetSpec> targets,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String returnPolicy = 'manual',
  }) async {
    if (targets.isEmpty) return const <PdaSideBranch>[];
    if (isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().broadcastBranches(
        sessionId: sessionId,
        prompt: prompt,
        targets: targets,
        attachments: attachments,
        returnPolicy: returnPolicy,
      );
      _mirrors.mergeSideBranches(nodeId, sessionId, created);
      _syncKeepAliveWorkload();
      return created;
    }
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'prompt': prompt.trim(),
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        'returnPolicy': returnPolicy,
        if (attachments.isNotEmpty) 'attachments': attachments,
      },
    );
    final result = await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out broadcasting side branches.',
    );
    final created = PdaSideBranch.listFromJson(result['branches']);
    _mirrors.mergeSideBranches(nodeId, sessionId, created);
    return created;
  }

  /// Sends a follow-up prompt directly inside an ADR 0007 side branch
  /// (`session.branch.send`).
  Future<void> sendBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().sendBranchPrompt(
        sessionId: sessionId,
        branchId: branchId,
        prompt: trimmed,
        bypassPermissions: bypassPermissions,
      );
      _syncKeepAliveWorkload();
      return;
    }
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'prompt': trimmed,
        if (bypassPermissions) 'bypassPermissions': true,
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out sending branch prompt.',
    );
  }

  /// Lands an ADR 0007 side branch onto the mainline (`session.branch.land`).
  Future<void> landBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    bool switchAdopted = false,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().landBranch(
        sessionId: sessionId,
        branchId: branchId,
        switchAdopted: switchAdopted,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'disposeUpstream': true,
        if (switchAdopted) 'switchAdopted': true,
        'landedBy': 'user',
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out landing side branch.',
    );
  }

  /// Prunes and disposes an ADR 0007 side branch (`session.branch.prune`).
  Future<void> pruneBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().pruneBranch(
        sessionId: sessionId,
        branchId: branchId,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'reason': 'pruned',
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out pruning side branch.',
    );
  }

  /// Cancels an active turn inside an ADR 0007 side branch
  /// (`session.branch.cancel`).
  Future<void> cancelBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().cancelBranch(
        sessionId: sessionId,
        branchId: branchId,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out cancelling side branch.',
    );
  }

}
