import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_attachments.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';
import 'pda_direct_transport_router.dart';
import 'pda_session_mirror.dart';

/// Dispatches prompts, `/compact`, inline `!` / `!!` shell commands, queue
/// controls, background-task cancellations, approvals, session config writes,
/// attachments, pagination, side-branch RPCs, and cancel recovery watchdogs.
final class PdaSessionDispatcher {
  PdaSessionDispatcher({
    required this._mirrors,
    required this._diagnosticsLog,
    required this.cancelRecoveryTimeout,
    required this.remoteFileUploaderOverride,
    required this.remoteFileAborterOverride,
    required this.fileBytesReaderOverride,
    required this._isDisposed,
    required this._getLocalNodeIdentity,
    required this._isLocalNode,
    required this._getLocalAcpd,
    required this._requireLocalAcpd,
    required this._getDirectRouter,
    required this._getDeviceName,
    required this._syncKeepAliveWorkload,
    required this._subscribeSession,
    required this._beginConfigWrite,
    required this._finishConfigWrite,
  });

  final PdaSessionMirrorStore _mirrors;
  final PdaDiagnosticsLog _diagnosticsLog;
  final Duration cancelRecoveryTimeout;
  final RemoteFileUploader? remoteFileUploaderOverride;
  final RemoteFileTransferAborter? remoteFileAborterOverride;
  final Future<List<int>> Function(String path)? fileBytesReaderOverride;
  final bool Function() _isDisposed;
  final LocalNodeIdentity Function() _getLocalNodeIdentity;
  final bool Function(String nodeId) _isLocalNode;
  final LocalAcpdService? Function() _getLocalAcpd;
  final LocalAcpdService Function() _requireLocalAcpd;
  final PdaDirectTransportRouter Function() _getDirectRouter;
  final String Function() _getDeviceName;
  final VoidCallback _syncKeepAliveWorkload;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    bool forceFullSnapshot,
  })
  _subscribeSession;
  final ({List<HubRemoteConfigOption>? mirrorOpts, int generation}) Function({
    required String nodeId,
    required String sessionId,
    required String configId,
  })
  _beginConfigWrite;
  final void Function({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
    required List<HubRemoteConfigOption>? preMirrorOpts,
    required int generation,
  })
  _finishConfigWrite;

  final Map<String, Timer> _cancelWatchdogs = <String, Timer>{};

  bool _needsLocalEngineSync(LocalAcpdService localAcpd, String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return false;
    if (localAcpd.needsSessionHydration(cleanId)) return true;
    if (!localAcpd.isSessionHydrated(cleanId)) return false;
    final mirror = _mirrors.mirrorFor(kLocalPhoneNodeId, cleanId);
    return mirror != null &&
        mirror.isSubscribed &&
        !localAcpd.isSessionSubscribedInEngine(cleanId);
  }

  Future<void> _ensureLocalHydratedAndSubscribed(
    LocalAcpdService localAcpd,
    String sessionId,
  ) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    if (localAcpd.needsSessionHydration(cleanId)) {
      await localAcpd.ensureSessionHydrated(cleanId);
    }
    final mirror = _mirrors.mirrorFor(kLocalPhoneNodeId, cleanId);
    if (mirror != null &&
        mirror.isSubscribed &&
        localAcpd.isSessionHydrated(cleanId) &&
        !localAcpd.isSessionSubscribedInEngine(cleanId)) {
      localAcpd.subscribeSession(
        cleanId,
        fromSeq: mirror.lastSeq > 0 ? mirror.lastSeq : null,
      );
    }
  }

  /// Returns the live queue, steer, and activity state for `(nodeId, sessionId)`.
  PdaSessionRuntimeState runtimeStateFor(String nodeId, String sessionId) =>
      _mirrors.runtimeStateFor(nodeId, sessionId);

  /// Derives a clear human-readable run status for `(nodeId, sessionId)`.
  PdaResolvedRunStatus resolveRunStatus(String nodeId, String sessionId) =>
      _mirrors.resolveRunStatus(
        nodeId,
        sessionId,
        isLocal: _isLocalNode(nodeId),
        isConnected: _getDirectRouter().isNodeReachable(nodeId),
      );

  /// Returns the staging directory for attachments picked inside
  /// `(nodeId, sessionId)`: local sessions stage into `<workspace>/.attachments`
  /// so on-device agents can directly read the files, while remote sessions
  /// stage into the OS app cache (`null`).
  String? attachmentStagingDirFor(String nodeId, String sessionId) {
    if (!_isLocalNode(nodeId)) return null;
    final workspace = _mirrors
        .mirrorFor(nodeId, sessionId)
        ?.header
        ?.workspacePath
        .trim();
    if (workspace != null && workspace.isNotEmpty) {
      return p.join(workspace, '.attachments');
    }
    final defaultWorkspaces = _getLocalAcpd()?.diagnostics.workspacesDir.trim();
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
    return _getDirectRouter().uploadFileToRemoteNode(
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
    return _getDirectRouter().abortRemoteFileTransfer(
      nodeId: nodeId,
      transferId: transferId,
      reason: reason,
    );
  }

  List<PdaEntryAttachmentSummary> entryAttachments(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _mirrors.attachmentsForEntry(nodeId, sessionId, entryId);

  PdaChildCompletionEntry? entryChildCompletion(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _mirrors.childCompletionForEntry(nodeId, sessionId, entryId);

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
    String? dispatchId,
    HostTurnMeta? turnMeta,
  }) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;
    _cancelWatchdogs
        .remove(PdaSessionMirrorStore.mirrorKey(nodeId, sessionId))
        ?.cancel();

    final router = _getDirectRouter();
    if (attachments.isEmpty &&
        (trimmed == '/compact' || trimmed.startsWith('/compact '))) {
      final instructions = trimmed.length > '/compact'.length
          ? trimmed.substring('/compact'.length).trim()
          : null;
      if (_isLocalNode(nodeId)) {
        final localAcpd = _requireLocalAcpd();
        if (_needsLocalEngineSync(localAcpd, sessionId)) {
          await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
        }
        await localAcpd.compactSession(
          sessionId: sessionId,
          instructions: instructions,
        );
        return;
      }
      await router.compactRemoteSession(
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
      if (_isLocalNode(nodeId)) {
        final localAcpd = _requireLocalAcpd();
        if (_needsLocalEngineSync(localAcpd, sessionId)) {
          await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
        }
        await localAcpd.runLocalShellCommand(
          sessionId: sessionId,
          command: cmd,
          sharedWithAgent: !isPrivate,
          workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
              ? workspacePath
              : null,
        );
        return;
      }
      await router.runRemoteShellCommand(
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

    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      await localAcpd.sendPrompt(
        sessionId: sessionId,
        prompt: trimmed,
        attachments: attachments,
        senderDeviceName: _getDeviceName(),
        dispatchMode: dispatchMode,
        forceInterrupt: forceInterrupt,
        sourceNodeId: sourceNodeId,
        sourceSessionId: sourceSessionId,
        notifyParentOnComplete: notifyParentOnComplete,
        dispatchId: dispatchId,
        turnMeta: turnMeta,
      );
      _syncKeepAliveWorkload();
      return;
    }

    if (router.isNodeReachable(nodeId)) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      _subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }

    router.sendRemotePrompt(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: trimmed,
      dispatchMode: dispatchMode,
      attachments: attachments,
      senderDeviceName: _getDeviceName(),
      forceInterrupt: forceInterrupt,
      turnMeta: turnMeta,
    );
  }

  /// Dispatches an in-place ADR 0019 host maintenance turn onto the active
  /// session to distill durable knowledge cards via `polyglot_kb_crystallize`
  /// without spawning an upstream ghost session or bumping `updatedAt`.
  Future<void> dispatchHostDistillationTurn({
    required String nodeId,
    required String sessionId,
    String? sessionTitle,
  }) {
    final hostTurnId = 'ht_distill_${DateTime.now().microsecondsSinceEpoch}';
    final titleHint = (sessionTitle != null && sessionTitle.trim().isNotEmpty)
        ? ' ("${sessionTitle.trim()}")'
        : '';
    final prompt =
        'Host maintenance — knowledge distillation for this session$titleHint.\n'
        'Review our conversation so far and extract any durable, reusable insights, '
        'decisions, root causes, or key facts into Polyglot Knowledge Base using '
        '`polyglot_kb_crystallize` (skip ephemeral chatter; if nothing durable '
        'is worth saving, reply briefly with "No durable cards to save."). '
        'Keep your reply to 1-2 short sentences summarizing what was saved.';
    final turnMeta = HostTurnMeta.hostPill(
      label: 'Distilled knowledge',
      icon: 'sparkle',
      hostTurnId: hostTurnId,
      touchActivityTimestamp: false,
    );
    return sendMessage(
      nodeId: nodeId,
      sessionId: sessionId,
      rawInput: prompt,
      dispatchMode: 'normal',
      turnMeta: turnMeta,
    );
  }

  /// Cancels a single detached background task (`session.background_task.cancel`)
  /// symmetrically across both local `acpd-ffi` and remote Relay nodes.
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
    if (_isLocalNode(cleanNodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, cleanSessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, cleanSessionId);
      }
      await localAcpd.cancelBackgroundTask(
        sessionId: cleanSessionId,
        taskId: cleanTaskId,
      );
    } else {
      await _getDirectRouter().sendCorrelatedRpc(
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
    if (_isDisposed()) return;
    _mirrors.markBackgroundTaskStopped(
      cleanNodeId,
      cleanSessionId,
      cleanTaskId,
    );
    _syncKeepAliveWorkload();
  }

  /// Controls the FIFO prompt queue on `(nodeId, sessionId)`.
  Future<void> controlPromptQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) async {
    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      await localAcpd.controlPromptQueue(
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

    final router = _getDirectRouter();
    if (router.isNodeReachable(nodeId)) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      _subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }
    await router.controlRemoteQueue(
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
    if (_isLocalNode(nodeId)) {
      _getLocalAcpd()?.cancelTurn(sessionId);
    } else {
      _getDirectRouter().cancelRemoteTurn(nodeId: nodeId, sessionId: sessionId);
    }
    _armCancelRecoveryWatchdog(nodeId, sessionId);
  }

  void _armCancelRecoveryWatchdog(String nodeId, String sessionId) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    _cancelWatchdogs.remove(key)?.cancel();
    if (_isDisposed()) return;
    _cancelWatchdogs[key] = Timer(cancelRecoveryTimeout, () {
      _cancelWatchdogs.remove(key);
      if (_isDisposed()) return;
      if (!resolveRunStatus(nodeId, sessionId).isActive) return;
      _diagnosticsLog.warn(
        'sync',
        'Cancel recovery watchdog triggered for $nodeId/$sessionId after '
            '${cancelRecoveryTimeout.inMilliseconds}ms; force-settling active state',
      );
      if (_isLocalNode(nodeId)) {
        final local = _getLocalAcpd();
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
        if (_getDirectRouter().isNodeReachable(nodeId)) {
          _subscribeSession(
            nodeId,
            sessionId,
            trigger: HubSubscribeTrigger.auto,
            forceFullSnapshot: true,
          );
        }
      }
    });
  }

  void cancelRemoteWatchdogs({
    bool Function(String nodeId)? excludeNodePredicate,
  }) {
    if (_cancelWatchdogs.isEmpty) return;
    final identity = _getLocalNodeIdentity();
    for (final key in _cancelWatchdogs.keys.toList(growable: false)) {
      final sep = key.indexOf('::');
      final nId = sep > 0 ? key.substring(0, sep) : '';
      if (identity.matchesExplicit(nId)) continue;
      if (excludeNodePredicate != null && excludeNodePredicate(nId)) continue;
      _cancelWatchdogs.remove(key)?.cancel();
    }
  }

  void cancelWatchdogsForNode(String nodeId) {
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty || _cancelWatchdogs.isEmpty) return;
    cancelRemoteWatchdogs(excludeNodePredicate: (n) => n != cleanNodeId);
  }

  void cancelSettledWatchdogs(PdaMirrorChangeEvent event) {
    if (_cancelWatchdogs.isEmpty) return;
    if (event.nodeId != null && event.sessionId != null) {
      if (!resolveRunStatus(event.nodeId!, event.sessionId!).isActive) {
        _cancelWatchdogs
            .remove(
              PdaSessionMirrorStore.mirrorKey(event.nodeId!, event.sessionId!),
            )
            ?.cancel();
      }
    } else {
      final prefix = event.nodeId != null ? '${event.nodeId!}::' : null;
      for (final key in _cancelWatchdogs.keys.toList(growable: false)) {
        if (prefix != null && !key.startsWith(prefix)) continue;
        final sep = key.indexOf('::');
        if (sep <= 0) continue;
        final nId = key.substring(0, sep);
        final sId = key.substring(sep + 2);
        if (!resolveRunStatus(nId, sId).isActive) {
          _cancelWatchdogs.remove(key)?.cancel();
        }
      }
    }
  }

  void cancelAllWatchdogs() {
    for (final timer in _cancelWatchdogs.values) {
      timer.cancel();
    }
    _cancelWatchdogs.clear();
  }

  /// Submits an approval decision, returning an error message if disconnected
  /// or unavailable instead of throwing an uncaught exception.
  String? decideApproval({
    required HubRemoteApprovalRequest request,
    required HubApprovalOutcome outcome,
  }) {
    if (_isLocalNode(request.nodeId)) {
      final local = _getLocalAcpd();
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
      _getDirectRouter().decideRemoteApproval(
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
    if (_isLocalNode(cleanNodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, cleanSessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, cleanSessionId);
      }
      await localAcpd.setSessionConfig(
        sessionId: cleanSessionId,
        configId: cleanConfigId,
        value: value,
      );
    } else {
      await _getDirectRouter().setRemoteSessionConfig(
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
    int limit = kLocalOlderEntriesPageSize,
  }) async {
    final cur = _mirrors.mirrorFor(nodeId, sessionId);
    if (cur == null || !cur.hasMoreBefore || cur.loadingMoreBefore) return;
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

    if (_isLocalNode(nodeId)) {
      _mirrors.setLoadingMoreBefore(nodeId, sessionId, loading: true);
      final localAcpd = _getLocalAcpd();
      final rec = localAcpd?.sessionStore.loadRecord(sessionId);
      if (rec == null) {
        _mirrors.setLoadingMoreBefore(
          nodeId,
          sessionId,
          loading: false,
          error: 'Local session transcript is unavailable.',
        );
        return;
      }
      final total = rec.entries.length;
      final endIdx = beforeCursor.entrySeq.clamp(0, total);
      final safeLimit = limit > 0 ? limit : kLocalOlderEntriesPageSize;
      final startIdx = (endIdx - safeLimit).clamp(0, endIdx);
      final rawSlice = startIdx < endIdx
          ? rec.entries.sublist(startIdx, endIdx)
          : const <Map<String, Object?>>[];
      _mirrors.prependLocalOlderEntries(
        nodeId: nodeId,
        sessionId: sessionId,
        rawEntries: rawSlice,
        nextBeforeCursor: startIdx > 0
            ? CatalogPageCursor(entrySeq: startIdx)
            : null,
        hasMoreBefore: startIdx > 0,
        totalEntryCount: total,
        settleColdEntries: !(localAcpd?.isSessionHydrated(sessionId) ?? false),
      );
      return;
    }

    final router = _getDirectRouter();
    if (!router.isNodeReachable(nodeId)) return;

    _mirrors.setLoadingMoreBefore(nodeId, sessionId, loading: true);
    try {
      final page = await router.fetchRemoteSessionEntriesPage(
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
    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      final created = await localAcpd.broadcastBranches(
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
    final router = _getDirectRouter();
    if (router.isNodeReachable(nodeId)) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      _subscribeSession(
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
    final result = await router.sendCorrelatedRpc(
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
    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      await localAcpd.sendBranchPrompt(
        sessionId: sessionId,
        branchId: branchId,
        prompt: trimmed,
        bypassPermissions: bypassPermissions,
      );
      _syncKeepAliveWorkload();
      return;
    }
    final router = _getDirectRouter();
    if (router.isNodeReachable(nodeId)) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      _subscribeSession(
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
    await router.sendCorrelatedRpc(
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
    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      await localAcpd.landBranch(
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
    await _getDirectRouter().sendCorrelatedRpc(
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
    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      await localAcpd.pruneBranch(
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
    await _getDirectRouter().sendCorrelatedRpc(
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
    if (_isLocalNode(nodeId)) {
      final localAcpd = _requireLocalAcpd();
      if (_needsLocalEngineSync(localAcpd, sessionId)) {
        await _ensureLocalHydratedAndSubscribed(localAcpd, sessionId);
      }
      await localAcpd.cancelBranch(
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
    await _getDirectRouter().sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out cancelling side branch.',
    );
  }
}
