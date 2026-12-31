part of 'pda_controller.dart';

/// Prompt dispatch, attachments, approvals, compaction, and settings
/// mutations for [PdaController].
extension PdaControllerPrompts on PdaController {
  /// Returns the live queue, steer, and activity state for `(nodeId, sessionId)`.
  PdaSessionRuntimeState runtimeStateFor(String nodeId, String sessionId) =>
      _mirrors.runtimeStateFor(nodeId, sessionId);

  /// Derives a clear human-readable run status for `(nodeId, sessionId)`.
  PdaResolvedRunStatus resolveRunStatus(String nodeId, String sessionId) =>
      _mirrors.resolveRunStatus(
        nodeId,
        sessionId,
        isLocal: isLocalNode(nodeId),
        isConnected: isConnected,
      );

  /// Updates the user's preferred Android sleep / OOM protection tier (`L0`–`L3`).
  Future<void> setSleepTier(PdaSleepTier tier) async {
    if (_settings.sleepTier == tier.id) return;
    _settings = _settings.copyWith(sleepTier: tier.id);
    _keepAlive.setTier(tier);
    _syncKeepAliveWorkload();
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Reports active Linux Terminal command execution to the keep-alive
  /// coordinator so long-running container commands stay guarded under L1/L2.
  void setTerminalBusy(bool busy, {String label = 'Linux Terminal running'}) {
    _terminalBusy = busy;
    _terminalBusyLabel = busy ? label : '';
    _syncKeepAliveWorkload();
  }

  static String _backgroundTaskLabel(PdaBackgroundTask task) {
    final title = task.title.trim();
    final prefix = switch (task.kind) {
      'timer' || 'cron' => 'Scheduled timer',
      'subagent' => 'Subagent running',
      'monitor' => 'Monitor active',
      'daemon' => 'Background daemon',
      'terminal' => 'Background command',
      _ => 'Background task',
    };
    if (title.isEmpty || title.toLowerCase() == prefix.toLowerCase()) {
      return prefix;
    }
    return '$prefix · $title';
  }

  void _syncKeepAliveWorkload() {
    if (_disposed) return;
    _keepAliveSyncCount++;
    var activeLocalTurns = 0;
    var activeBackgroundTasks = 0;
    var queuedLocalCount = 0;
    var activeLabel = '';
    var backgroundLabel = '';

    void inspectLocalSession(
      String nodeId,
      String sessionId, {
      String? headerStatus,
    }) {
      final resolved = resolveRunStatus(nodeId, sessionId);
      final rt = _mirrors.runtimeStateFor(nodeId, sessionId);
      if (!rt.isQueuePaused) {
        queuedLocalCount += rt.queuedPrompts.length;
      }
      queuedLocalCount += rt.steerBufferedPrompts.length;

      final branchRunning = rt.sideBranches.any((b) => b.isRunning);
      final runningTasks = rt.backgroundTasks
          .where((task) => task.isRunning)
          .toList(growable: false);
      if (runningTasks.isNotEmpty) {
        activeBackgroundTasks += runningTasks.length;
        if (backgroundLabel.isEmpty) {
          backgroundLabel = _backgroundTaskLabel(runningTasks.first);
        }
      }

      final mirror = _mirrors.mirrorFor(nodeId, sessionId);
      final detachedBgIds = rt.runningBackgroundToolCallIds;
      var runningEntryLabel = '';
      if (mirror != null) {
        for (var i = mirror.entries.length - 1; i >= 0; i--) {
          final entry = mirror.entries[i];
          if (!isActiveMainlineTranscriptEntry(entry)) continue;
          if (isToolCallMatchingIds(entry, detachedBgIds)) {
            continue;
          }
          if (isMainlineCompactionEntryActive(entry)) {
            runningEntryLabel = 'Compacting context…';
            break;
          }
          if (isShellTranscriptEntryType(entry.type)) {
            runningEntryLabel = 'Running shell command';
            break;
          }
          if (entry.type == 'tool_call') {
            final toolTitle = entry.title?.trim() ?? '';
            runningEntryLabel = toolTitle.isNotEmpty
                ? 'Running · $toolTitle'
                : 'Running tool';
            break;
          }
          runningEntryLabel = 'Working…';
          break;
        }
      }

      final status = headerStatus ?? mirror?.header?.status ?? '';
      if (resolved.isActive ||
          branchRunning ||
          runningEntryLabel.isNotEmpty ||
          resolved.phase == PdaRunPhase.needsApproval ||
          status == 'running' ||
          status == 'connecting' ||
          status == 'needs_permission') {
        activeLocalTurns++;
        if (activeLabel.isEmpty) {
          if (resolved.isActive) {
            activeLabel = resolved.label;
          } else if (runningEntryLabel.isNotEmpty) {
            activeLabel = runningEntryLabel;
          } else if (branchRunning) {
            activeLabel = 'Running side branch';
          } else if (resolved.phase == PdaRunPhase.needsApproval ||
              status == 'needs_permission') {
            activeLabel = 'Waiting for approval';
          }
        }
      }
    }

    final localSessions =
        _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[];
    final seenLocalIds = <String>{};
    for (final s in localSessions) {
      seenLocalIds.add(s.id);
      inspectLocalSession(kLocalPhoneNodeId, s.id, headerStatus: s.status);
    }
    for (final mirror in _mirrors.mirrors.values) {
      if (!isLocalNode(mirror.nodeId) ||
          seenLocalIds.contains(mirror.sessionId)) {
        continue;
      }
      seenLocalIds.add(mirror.sessionId);
      inspectLocalSession(mirror.nodeId, mirror.sessionId);
    }

    final containerInstalling = _containerInstallCount > 0;
    final providerAuthing = _providerAuthCount > 0;
    final busy =
        activeLocalTurns > 0 ||
        activeBackgroundTasks > 0 ||
        queuedLocalCount > 0 ||
        _terminalBusy ||
        containerInstalling ||
        providerAuthing;
    String summary = '';
    if (activeLocalTurns > 0) {
      summary = activeLabel.isNotEmpty
          ? activeLabel
          : '$activeLocalTurns local turn(s) active';
      if (activeBackgroundTasks > 0) {
        summary = '$summary · $activeBackgroundTasks bg task(s)';
      }
      if (queuedLocalCount > 0) {
        summary = '$summary · $queuedLocalCount queued';
      }
    } else if (activeBackgroundTasks > 0) {
      summary = backgroundLabel.isNotEmpty
          ? backgroundLabel
          : '$activeBackgroundTasks background task(s) active';
      if (queuedLocalCount > 0) {
        summary = '$summary · $queuedLocalCount queued';
      }
    } else if (queuedLocalCount > 0) {
      summary = '$queuedLocalCount queued prompt(s)';
    } else if (containerInstalling) {
      summary = 'Installing embedded Ubuntu 24.04 Linux container';
    } else if (providerAuthing) {
      summary = _providerAuthLabel.isNotEmpty
          ? _providerAuthLabel
          : 'Signing in to local provider';
    } else if (_terminalBusy) {
      summary = _terminalBusyLabel.isNotEmpty
          ? _terminalBusyLabel
          : 'Linux Terminal running';
    }
    _keepAlive.updateWorkload(hasActiveWork: busy, activeWorkLabel: summary);
  }

  /// Returns the staging directory for attachments picked inside
  /// `(nodeId, sessionId)`: local sessions stage into `<workspace>/.attachments`
  /// so on-device agents (`acpd-ffi` / Ubuntu PRoot) can directly read the
  /// files, while remote sessions stage into the OS app cache (`null`).
  String? attachmentStagingDirFor(String nodeId, String sessionId) {
    if (!isLocalNode(nodeId)) return null;
    final workspace = _mirrors
        .mirrorFor(nodeId, sessionId)
        ?.header
        ?.workspacePath
        .trim();
    if (workspace != null && workspace.isNotEmpty) {
      return p.join(workspace, '.attachments');
    }
    final defaultWorkspaces = _localAcpd?.diagnostics.workspacesDir.trim();
    if (defaultWorkspaces != null && defaultWorkspaces.isNotEmpty) {
      return p.join(defaultWorkspaces, '.attachments');
    }
    return null;
  }

  /// Uploads a locally staged file to a remote peer node via the canonical
  /// `node.file.transfer.*` zero-disk chunked HTTP binary transfer protocol.
  Future<HubFileTransferResultFile> uploadAttachmentToRemoteNode({
    required String nodeId,
    required String sessionId,
    required String localPath,
    required String filename,
    String? mimeType,
    String? transferId,
    void Function(int percent)? onProgress,
    HubRelayCancellationToken? cancelToken,
  }) async {
    final bytes = fileBytesReaderOverride != null
        ? await fileBytesReaderOverride!(localPath)
        : await File(localPath).readAsBytes();
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    final uploader = remoteFileUploaderOverride;
    if (uploader != null) {
      return uploader(
        filename: filename,
        bytes: bytes,
        mimeType: mimeType,
        transferId: transferId,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    final workspacePath = _mirrors
        .mirrorFor(nodeId, sessionId)
        ?.header
        ?.workspacePath
        .trim();
    return _transport.uploadFileToRemoteNode(
      nodeId: nodeId,
      filename: filename,
      bytes: bytes,
      mimeType: mimeType,
      sessionId: sessionId,
      workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
          ? workspacePath
          : null,
      transferId: transferId,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  /// Best-effort cancellation of an in-flight remote file transfer when the
  /// user removes an uploading attachment or leaves the screen.
  Future<void> abortRemoteAttachmentUpload({
    required String nodeId,
    required String transferId,
    String? reason,
  }) {
    final aborter = remoteFileAborterOverride;
    if (aborter != null) {
      return aborter(transferId, reason: reason);
    }
    return _transport.abortRemoteFileTransfer(
      nodeId: nodeId,
      transferId: transferId,
      reason: reason,
    );
  }

  /// Returns attachment summaries attached to transcript entry [entryId] inside
  /// `(nodeId, sessionId)`.
  List<PdaEntryAttachmentSummary> entryAttachments(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _mirrors.attachmentsForEntry(nodeId, sessionId, entryId);

  /// Returns the persisted structured `child_completion` record associated with
  /// transcript entry [entryId] inside `(nodeId, sessionId)`, if any.
  PdaChildCompletionEntry? entryChildCompletion(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _mirrors.childCompletionForEntry(nodeId, sessionId, entryId);

  /// Returns an immutable map of persisted `child_completion` records keyed by
  /// transcript entry ID for `(nodeId, sessionId)`.
  Map<String, PdaChildCompletionEntry> entryChildCompletions(
    String nodeId,
    String sessionId,
  ) => _mirrors.childCompletionEntriesFor(nodeId, sessionId);

  /// Dispatches a user prompt, `/compact`, or inline `!` / `!!` shell
  /// command to `(nodeId, sessionId)`.
  Future<void> sendMessage({
    required String nodeId,
    required String sessionId,
    required String rawInput,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String dispatchMode = 'normal',
    bool forceInterrupt = false,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
  }) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;
    _cancelWatchdogs
        .remove(PdaSessionMirrorStore.mirrorKey(nodeId, sessionId))
        ?.cancel();

    if (attachments.isEmpty &&
        (trimmed == '/compact' || trimmed.startsWith('/compact '))) {
      final instructions = trimmed.length > '/compact'.length
          ? trimmed.substring('/compact'.length).trim()
          : null;
      if (isLocalNode(nodeId)) {
        await _requireLocalAcpd().compactSession(
          sessionId: sessionId,
          instructions: instructions,
        );
        return;
      }
      await _transport.compactRemoteSession(
        nodeId: nodeId,
        sessionId: sessionId,
        instructions: instructions,
      );
      return;
    }

    if (attachments.isEmpty && trimmed.startsWith('!')) {
      final isPrivate = trimmed.startsWith('!!');
      final cmd = trimmed.substring(isPrivate ? 2 : 1).trim();
      if (cmd.isEmpty) return;
      final workspacePath = _mirrors
          .mirrorFor(nodeId, sessionId)
          ?.header
          ?.workspacePath;
      if (isLocalNode(nodeId)) {
        await _requireLocalAcpd().runLocalShellCommand(
          sessionId: sessionId,
          command: cmd,
          sharedWithAgent: !isPrivate,
          workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
              ? workspacePath
              : null,
        );
        return;
      }
      await _transport.runRemoteShellCommand(
        nodeId: nodeId,
        sessionId: sessionId,
        command: cmd,
        sharedWithAgent: !isPrivate,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
      );
      return;
    }

    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().sendPrompt(
        sessionId: sessionId,
        prompt: trimmed,
        attachments: attachments,
        senderDeviceName: _settings.deviceName,
        dispatchMode: dispatchMode,
        forceInterrupt: forceInterrupt,
        sourceNodeId: sourceNodeId,
        sourceSessionId: sourceSessionId,
        notifyParentOnComplete: notifyParentOnComplete,
      );
      _syncKeepAliveWorkload();
      return;
    }

    // Re-assert subscription right before sending a remote prompt so even if
    // the Hub cleared `h.subs` during a brief peer-node restart or a stalled
    // resync, live `session.delta` frames stream back immediately.
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }

    _transport.sendRemotePrompt(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: trimmed,
      dispatchMode: dispatchMode,
      attachments: attachments,
      senderDeviceName: _settings.deviceName,
      forceInterrupt: forceInterrupt,
    );
  }

  /// Cancels a single detached background task (`session.background_task.cancel`)
  /// symmetrically across both local `acpd-ffi` and remote Relay nodes without
  /// cancelling the foreground session or sibling background tasks.
  Future<void> cancelBackgroundTask({
    required String nodeId,
    required String sessionId,
    required String taskId,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanSessionId = sessionId.trim();
    final cleanTaskId = taskId.trim();
    if (cleanNodeId.isEmpty || cleanSessionId.isEmpty || cleanTaskId.isEmpty) {
      return;
    }
    if (isLocalNode(cleanNodeId)) {
      await _requireLocalAcpd().cancelBackgroundTask(
        sessionId: cleanSessionId,
        taskId: cleanTaskId,
      );
    } else {
      await _transport.sendCorrelatedRpc(
        HubEnvelope(
          type: LocalHubMessageType.sessionBackgroundTaskCancel,
          nodeId: cleanNodeId,
          payload: <String, Object?>{
            'nodeId': cleanNodeId,
            'sessionId': cleanSessionId,
            'taskId': cleanTaskId,
          },
        ),
        timeout: const Duration(seconds: 12),
        timeoutMessage: 'Timed out waiting for background task cancel.',
      );
    }
    if (_disposed) return;
    _mirrors.markBackgroundTaskStopped(
      cleanNodeId,
      cleanSessionId,
      cleanTaskId,
    );
    _syncKeepAliveWorkload();
  }

  /// Controls the FIFO prompt queue on `(nodeId, sessionId)` (`remove`,
  /// `clear`, `pause`, `resume`, `update`) symmetrically across both local
  /// `acpd-ffi` and remote Relay nodes.
  Future<void> controlPromptQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().controlPromptQueue(
        sessionId: sessionId,
        action: action,
        itemId: itemId,
        text: text,
        workflowModeName: workflowModeName,
        pauseReason: pauseReason,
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
    await _transport.controlRemoteQueue(
      nodeId: nodeId,
      sessionId: sessionId,
      action: action,
      itemId: itemId,
      text: text,
      workflowModeName: workflowModeName,
      pauseReason: pauseReason,
    );
  }

  void cancelTurn(String nodeId, String sessionId) {
    if (isLocalNode(nodeId)) {
      _localAcpd?.cancelTurn(sessionId);
    } else {
      _transport.cancelRemoteTurn(nodeId: nodeId, sessionId: sessionId);
    }
    _armCancelRecoveryWatchdog(nodeId, sessionId);
  }

  void _armCancelRecoveryWatchdog(String nodeId, String sessionId) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    _cancelWatchdogs.remove(key)?.cancel();
    if (_disposed) return;
    _cancelWatchdogs[key] = Timer(cancelRecoveryTimeout, () {
      _cancelWatchdogs.remove(key);
      if (_disposed) return;
      if (!resolveRunStatus(nodeId, sessionId).isActive) return;
      _diagnosticsLog.warn(
        'sync',
        'Cancel recovery watchdog triggered for $nodeId/$sessionId after '
            '${cancelRecoveryTimeout.inMilliseconds}ms; force-settling active state',
      );
      if (isLocalNode(nodeId)) {
        final local = _localAcpd;
        if (local != null && local.isAvailable) {
          local.disconnectSession(sessionId, evict: false);
        } else {
          local?.settlePersistedSessionAsInterrupted(sessionId);
        }
        _mirrors.forceSettleCancelled(
          nodeId,
          sessionId,
          clearDetachedTasks: true,
        );
      } else {
        _mirrors.forceSettleCancelled(nodeId, sessionId);
        if (_transport.isConnected) {
          subscribeSession(
            nodeId,
            sessionId,
            trigger: HubSubscribeTrigger.auto,
            forceFullSnapshot: true,
          );
        }
      }
    });
  }

  /// Submits an approval decision, returning an error message if disconnected
  /// or unavailable instead of throwing an uncaught exception.
  String? decideApproval({
    required HubRemoteApprovalRequest request,
    required HubApprovalOutcome outcome,
  }) {
    if (isLocalNode(request.nodeId)) {
      final local = _localAcpd;
      if (local == null || !local.isAvailable) {
        return 'On-device acpd-ffi engine is not available.';
      }
      unawaited(
        local
            .decideApproval(
              approvalId: request.approvalId,
              sessionId: request.sessionId,
              outcome: outcome,
            )
            .catchError((Object err) {
              debugPrint('[PdaController] Local approval decide failed: $err');
            }),
      );
      return null;
    }
    try {
      _transport.decideRemoteApproval(
        approvalId: request.approvalId,
        nodeId: request.nodeId,
        sessionId: request.sessionId,
        outcome: outcome,
      );
      return null;
    } on HubRelayException catch (err) {
      return err.message;
    } catch (err) {
      return err.toString();
    }
  }

  Future<void> setSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanSessionId = sessionId.trim();
    final cleanConfigId = configId.trim();
    final writeEpoch = _beginConfigWrite(
      nodeId: cleanNodeId,
      sessionId: cleanSessionId,
      configId: cleanConfigId,
    );
    if (isLocalNode(cleanNodeId)) {
      await _requireLocalAcpd().setSessionConfig(
        sessionId: cleanSessionId,
        configId: cleanConfigId,
        value: value,
      );
    } else {
      await _transport.setRemoteSessionConfig(
        nodeId: cleanNodeId,
        sessionId: cleanSessionId,
        configId: cleanConfigId,
        value: value,
      );
    }
    _finishConfigWrite(
      nodeId: cleanNodeId,
      sessionId: cleanSessionId,
      configId: cleanConfigId,
      value: value,
      preMirrorOpts: writeEpoch.mirrorOpts,
      generation: writeEpoch.generation,
    );
  }

  Future<void> loadOlderEntries(
    String nodeId,
    String sessionId, {
    int limit = 60,
  }) async {
    if (isLocalNode(nodeId)) return;
    final cur = _mirrors.mirrorFor(nodeId, sessionId);
    if (cur == null || !cur.hasMoreBefore || cur.loadingMoreBefore) return;
    if (!_transport.isConnected) return;
    final beforeCursor = cur.nextBeforeCursor;
    if (beforeCursor == null) {
      _mirrors.setLoadingMoreBefore(
        nodeId,
        sessionId,
        loading: false,
        error: 'Missing pagination cursor; tap Resync to reload session.',
      );
      return;
    }

    _mirrors.setLoadingMoreBefore(nodeId, sessionId, loading: true);
    try {
      final page = await _transport.fetchRemoteSessionEntriesPage(
        nodeId: nodeId,
        sessionId: sessionId,
        beforeCursor: beforeCursor,
        maxEntries: limit,
      );
      _mirrors.prependOlderPage(nodeId, sessionId, page);
    } catch (err) {
      _mirrors.setLoadingMoreBefore(
        nodeId,
        sessionId,
        loading: false,
        error: err.toString(),
      );
    }
  }

  Future<void> setThemeMode(String themeMode) async {
    if (_settings.themeMode == themeMode) return;
    _settings = _settings.copyWith(themeMode: themeMode);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  Future<void> setAccentId(String accentId) async {
    if (_settings.accentId == accentId) return;
    _settings = _settings.copyWith(accentId: accentId);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Toggles the Spatial Workspace (Sky Islands) floating physics layer and
  /// cross-session Singularity stash on `ChatScreen`.
  Future<void> setSpatialWorkspaceEnabled(bool enabled) async {
    if (_settings.spatialWorkspaceEnabled == enabled) return;
    _settings = _settings.copyWith(spatialWorkspaceEnabled: enabled);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Persists the unified global interface mode (`'room'` or `'studio'`).
  ///
  /// Serves as the sole cognitive mode switch (`room` hides CoT; `studio`
  /// surfaces CoT and engineering traces). When [isManual] is `true`
  /// (default), records a manual override timestamp so assistant MCP calls
  /// defer unless `force` is passed.
  Future<void> setUiMode(
    String mode, {
    bool isManual = true,
  }) async {
    final clean = mode.trim().toLowerCase();
    if (clean != PdaSettings.uiModeRoom && clean != PdaSettings.uiModeStudio) {
      return;
    }
    if (isManual) {
      _manualUiModeAt = _clock();
      _lastManualUiMode = clean;
    }
    final next = _settings.withUiMode(clean);
    if (identical(next, _settings)) return;
    _settings = next;
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Convenience toggle flipping global [uiMode] between `'room'` and
  /// `'studio'`.
  Future<void> toggleUiMode({bool isManual = true}) => setUiMode(
    isRoomMode ? PdaSettings.uiModeStudio : PdaSettings.uiModeRoom,
    isManual: isManual,
  );

  /// Executes a `polyglot_set_ui_mode` MCP request with manual-override
  /// respect semantics.
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  }) async {
    final clean = mode.trim().toLowerCase();
    final previousMode = _settings.uiMode;
    if (clean != PdaSettings.uiModeRoom && clean != PdaSettings.uiModeStudio) {
      return <String, Object?>{
        'ok': false,
        'applied': false,
        'changed': false,
        'reason': 'invalid_mode',
        'currentMode': previousMode,
      };
    }
    final manualAt = _manualUiModeAt;

    if (!force && manualAt != null) {
      final elapsed = _clock().difference(manualAt);
      if (!elapsed.isNegative &&
          elapsed < PdaController.manualUiModeRespectWindow) {
        return <String, Object?>{
          'ok': true,
          'applied': false,
          'changed': false,
          'reason': 'recent_manual_override',
          'currentMode': previousMode,
          'manualOverrideAgeSeconds': elapsed.inSeconds,
          if (_lastManualUiMode != null) 'lastManualUiMode': _lastManualUiMode,
        };
      }
    }

    await setUiMode(clean, isManual: false);
    final currentMode = _settings.uiMode;
    return <String, Object?>{
      'ok': true,
      'applied': true,
      'changed': previousMode != currentMode,
      'currentMode': currentMode,
      'previousMode': previousMode,
      if (force) 'forced': true,
    };
  }

  /// Silently checks the optional local `room_pack.json` overlay (following
  /// symlinks) and reloads only when the resolved target path, mtime, or byte
  /// size changed, notifying UI listeners once per actual pack transition.
  Future<bool> refreshRoomPack() async {
    if (_disposed) return false;
    final changed = await _roomPackLoader.reloadIfChanged();
    if (_disposed) return false;
    final current = _roomPackLoader.currentPack;
    final notified = current != _lastNotifiedRoomPack;
    if (notified) {
      _lastNotifiedRoomPack = current;
      _notifySettingsChanged();
    }
    return changed || notified;
  }

  /// Alias for [refreshRoomPack].
  Future<bool> reloadRoomPack() => refreshRoomPack();

  Future<void> setPhoneUseEnabled(bool enabled) async {
    if (_settings.phoneUseEnabled == enabled) return;
    _settings = _settings.copyWith(phoneUseEnabled: enabled);
    _phoneUse.setEnabled(enabled);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
    if (enabled) {
      unawaited(_phoneUse.refreshStatus());
    }
    if (_settings.shareAsRelayNode &&
        _transport.isConnected &&
        _transport.isRegisteredAsNode) {
      unawaited(_relayHostBridge.registerWithHub());
    }
  }

  /// Saves a per-model Auto-Compact policy (`ADR 0004`, `ADR 0009 v2`) under
  /// `agentId::modelId` and immediately pushes it to matching local sessions.
  Future<void> setModelCompactionPolicy({
    required String agentId,
    required String modelId,
    required ModelCompactionPolicy policy,
  }) async {
    final cleanAgent = agentId.trim();
    final cleanModel = modelId.trim();
    if (cleanAgent.isEmpty || cleanModel.isEmpty) return;
    _settings = _settings.withModelCompactionPolicy(
      agentId: cleanAgent,
      modelId: cleanModel,
      policy: policy,
    );
    _localAcpd?.syncCompactionPolicies(
      agentId: cleanAgent,
      modelId: cleanModel,
    );
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Removes a saved per-model Auto-Compact policy by its canonical key
  /// (`agentId::modelId`) and reverts matching local sessions to provider
  /// native compaction.
  Future<void> removeModelCompactionPolicy(String key) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return;
    final parts = PdaSettings.parseCompactionModelKey(cleanKey);
    _settings = _settings.withoutModelCompactionPolicy(cleanKey);
    _localAcpd?.syncCompactionPolicies(
      agentId: parts.agentId,
      modelId: parts.modelId,
    );
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Discovers known `(agentId, modelId)` pairs available on this phone from
  /// local provider metadata, cached ACP `configOptions`, and observed local
  /// session mirrors so Settings can offer a per-model `+ Add model` picker.
  List<LocalCompactionModelOption> discoverLocalCompactionModels() {
    final out = <LocalCompactionModelOption>[];
    final seen = <String>{};
    final agentNames = <String, String>{};

    void addModel({
      required String agentId,
      required String agentName,
      required String modelId,
      String? modelLabel,
    }) {
      final cleanAgent = agentId.trim();
      final cleanModel = modelId.trim();
      if (cleanAgent.isEmpty || cleanModel.isEmpty) return;
      final key = PdaSettings.compactionModelKey(cleanAgent, cleanModel);
      if (!seen.add(key)) return;
      final label = (modelLabel != null && modelLabel.trim().isNotEmpty)
          ? modelLabel.trim()
          : cleanModel;
      out.add((
        agentId: cleanAgent,
        agentName: agentName.trim().isNotEmpty ? agentName.trim() : cleanAgent,
        modelId: cleanModel,
        modelLabel: label,
      ));
    }

    void collectFromOptions({
      required String agentId,
      required String agentName,
      required List<HubRemoteConfigOption> options,
    }) {
      for (final opt in options) {
        final isModel =
            opt.category?.trim().toLowerCase() == 'model' ||
            opt.id.trim().toLowerCase() == 'model';
        if (!isModel) continue;
        for (final choice in opt.options) {
          addModel(
            agentId: agentId,
            agentName: agentName,
            modelId: choice.value,
            modelLabel: choice.name,
          );
        }
        if (opt.currentValue.trim().isNotEmpty) {
          addModel(
            agentId: agentId,
            agentName: agentName,
            modelId: opt.currentValue,
          );
        }
      }
    }

    final localAgents = agentsForNode(kLocalPhoneNodeId);
    for (final agent in localAgents) {
      final agentName = agent.name.trim().isNotEmpty
          ? agent.name.trim()
          : agent.id;
      agentNames[agent.id] = agentName;
      collectFromOptions(
        agentId: agent.id,
        agentName: agentName,
        options: cachedConfigOptionsForAgent(kLocalPhoneNodeId, agent.id),
      );
      for (final modelKey in agent.modelConfigOptions.keys) {
        addModel(
          agentId: agent.id,
          agentName: agentName,
          modelId: modelKey,
        );
      }
    }

    for (final mirror in _mirrors.mirrors.values) {
      if (!isLocalNode(mirror.nodeId)) continue;
      final agentId = mirror.header?.agentId.trim() ?? '';
      if (agentId.isEmpty) continue;
      final agentName = agentNames[agentId] ?? agentId;
      collectFromOptions(
        agentId: agentId,
        agentName: agentName,
        options: mirror.configOptions,
      );
    }

    return List<LocalCompactionModelOption>.unmodifiable(out);
  }

  /// Toggles exposing this phone's embedded `acpd-ffi` engine as a controllable
  /// Relay Node on the paired Hub (`node.register`).
  Future<void> setShareAsRelayNode(bool enabled) async {
    if (_settings.shareAsRelayNode == enabled) return;
    _settings = _settings.copyWith(shareAsRelayNode: enabled);
    if (!enabled) {
      _relayHostBridge.resetConnectionState(clearRoleError: true);
    }
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
    if (!_settings.isPaired) return;
    if (enabled) {
      if (_transport.isConnected) {
        await _relayHostBridge.registerWithHub();
      } else {
        await connect(preserveMirrors: true);
      }
    } else if (_transport.isConnected && _transport.isRegisteredAsNode) {
      // Reconnect as client-only so the Hub immediately drops this node from
      // peer presence lists.
      await _transport.disconnect(clearError: true);
      await connect(preserveMirrors: true);
    }
  }

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifySettingsChanged();
  }

  List<HubRemoteCommandSummary> _localCommandsForAgent(String? agentId) {
    final merged = <HubRemoteCommandSummary>[];
    final seen = <String>{};
    final agents = _localAcpd?.localNode?.agents ?? const <HubRemoteAgent>[];
    for (final agent in agents) {
      if (agentId != null && agentId.isNotEmpty && agent.id != agentId) {
        continue;
      }
      for (final cmd in agent.availableCommands) {
        final key = cmd.name.trim().toLowerCase();
        if (key.isNotEmpty && seen.add(key)) {
          merged.add(cmd);
        }
      }
    }
    return List<HubRemoteCommandSummary>.unmodifiable(merged);
  }

}
