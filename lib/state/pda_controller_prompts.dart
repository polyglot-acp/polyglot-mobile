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
    final writeEpoch = _configOverlay.beginWrite(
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
    _configOverlay.finishWrite(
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

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifySettingsChanged();
  }
}
