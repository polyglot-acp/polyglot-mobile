part of 'pda_session_mirror.dart';

/// Detached background-task lifecycle & `orchestration.child_completed`
/// reconciliation helpers for [PdaSessionMirrorStore].
extension _PdaSessionMirrorBackground on PdaSessionMirrorStore {
  static const int _maxRetainedChildCompletions = 32;

  static bool taskMatchesCompletion(
    PdaBackgroundTask task,
    PdaChildCompletionNotice notice,
  ) {
    final tcId = task.toolCallId;
    return task.id == notice.childSessionId ||
        task.id == notice.sourceSessionId ||
        (tcId != null &&
            (tcId == notice.childSessionId || tcId == notice.sourceSessionId));
  }

  static List<PdaBackgroundTask> reconcileBackgroundTasksWithCompletions(
    List<PdaBackgroundTask> tasks,
    List<PdaChildCompletionNotice> completions,
  ) {
    if (tasks.isEmpty || completions.isEmpty) return tasks;
    var changed = false;
    final out = <PdaBackgroundTask>[];
    for (final task in tasks) {
      if (!task.isRunning) {
        out.add(task);
        continue;
      }
      PdaChildCompletionNotice? latestMatch;
      for (final notice in completions) {
        if (!taskMatchesCompletion(task, notice)) continue;
        // Retroactive snapshot/replace reconciliation requires a known
        // `startedAt` timestamp <= `completedAt` so a restarted task lacking
        // `startedAt` is never poisoned by an earlier completion notice.
        if (task.startedAt == null ||
            task.startedAt!.toUtc().isAfter(notice.completedAt)) {
          continue;
        }
        if (latestMatch == null ||
            notice.completedAt.isAfter(latestMatch.completedAt)) {
          latestMatch = notice;
        }
      }
      if (latestMatch != null) {
        changed = true;
        out.add(
          task.copyWith(status: latestMatch.backgroundTaskTerminalStatus),
        );
      } else {
        out.add(task);
      }
    }
    return changed ? List<PdaBackgroundTask>.unmodifiable(out) : tasks;
  }

  String _resolveChildCompletedTargetNodeId(
    HubEnvelope env,
    PdaChildCompletionNotice notice, {
    required String? localDeviceNodeId,
    required String localNodeId,
  }) {
    final cleanLocalDevice = localDeviceNodeId?.trim() ?? '';
    String normalize(String raw) =>
        (cleanLocalDevice.isNotEmpty && raw == cleanLocalDevice)
        ? localNodeId
        : raw;

    final rawParent = notice.parentNodeId?.trim() ?? '';
    if (rawParent.isNotEmpty) return normalize(rawParent);
    final envNode = (env.nodeId ?? '').trim();
    if (envNode.isNotEmpty) return normalize(envNode);
    return normalize(notice.sourceNodeId);
  }

  void _settleMirrorToolCalls(
    String key,
    Set<String> matchedIds,
    EntrySettleMode mode,
  ) {
    final mirror = _mirrors[key];
    if (mirror == null || matchedIds.isEmpty) return;
    final entries = List<HubRemoteTranscriptEntry>.of(mirror.entries);
    var entriesChanged = false;
    for (var i = 0; i < entries.length; i++) {
      final cur = entries[i];
      if (!isTranscriptEntryActive(cur)) continue;
      if (isToolCallMatchingIds(cur, matchedIds)) {
        entries[i] = settleTranscriptEntry(cur, mode: mode);
        entriesChanged = true;
      }
    }
    if (entriesChanged) {
      _mirrors[key] = mirror.copyWith(
        entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      );
    }
  }

  bool _applyChildCompleted(
    HubEnvelope env, {
    String? localDeviceNodeId,
    String localNodeId = 'android-local',
    String? Function(String nodeId, String sessionId)? resolveChildTitle,
  }) {
    final parsed = PdaChildCompletionNotice.tryFromJson(env.payload);
    if (parsed == null) return false;
    final cleanLocalDevice = localDeviceNodeId?.trim() ?? '';
    final normalizedSourceNodeId =
        (cleanLocalDevice.isNotEmpty &&
            parsed.sourceNodeId == cleanLocalDevice)
        ? localNodeId
        : parsed.sourceNodeId;
    final normalizedNotice = normalizedSourceNodeId == parsed.sourceNodeId
        ? parsed
        : parsed.copyWith(sourceNodeId: normalizedSourceNodeId);

    final targetNodeId = _resolveChildCompletedTargetNodeId(
      env,
      normalizedNotice,
      localDeviceNodeId: localDeviceNodeId,
      localNodeId: localNodeId,
    );
    final key = PdaSessionMirrorStore.mirrorKey(
      targetNodeId,
      normalizedNotice.parentSessionId,
    );
    final prevRt = _runtimeStates[key] ?? const PdaSessionRuntimeState();
    if (prevRt.childCompletions.any(
      (c) => c.dedupKey == normalizedNotice.dedupKey,
    )) {
      return false;
    }

    var resolvedTitle = resolveChildTitle?.call(
      normalizedSourceNodeId,
      normalizedNotice.childSessionId,
    );
    if (resolvedTitle == null || resolvedTitle.trim().isEmpty) {
      for (final task in prevRt.backgroundTasks) {
        if (taskMatchesCompletion(task, normalizedNotice) &&
            task.title.trim().isNotEmpty) {
          resolvedTitle = task.title.trim();
          break;
        }
      }
    }
    final notice =
        (resolvedTitle != null && resolvedTitle.trim().isNotEmpty)
        ? normalizedNotice.copyWith(childTitle: resolvedTitle.trim())
        : normalizedNotice;

    final nextCompletions = <PdaChildCompletionNotice>[
      ...prevRt.childCompletions,
      notice,
    ];
    final boundedCompletions =
        nextCompletions.length > _maxRetainedChildCompletions
        ? nextCompletions.sublist(
            nextCompletions.length - _maxRetainedChildCompletions,
          )
        : nextCompletions;

    final matchedToolCallIds = <String>{};
    // Live completion events settle matching currently-running tasks
    // unconditionally so cross-node clock skew cannot leave them stuck active.
    final nextTasks = prevRt.backgroundTasks
        .map((task) {
          if (!task.isRunning || !taskMatchesCompletion(task, notice)) {
            return task;
          }
          if (task.id.isNotEmpty) matchedToolCallIds.add(task.id);
          final tcId = task.toolCallId;
          if (tcId != null && tcId.isNotEmpty) matchedToolCallIds.add(tcId);
          return task.copyWith(status: notice.backgroundTaskTerminalStatus);
        })
        .toList(growable: false);

    _runtimeStates[key] = prevRt.copyWith(
      backgroundTasks: List<PdaBackgroundTask>.unmodifiable(nextTasks),
      childCompletions: List<PdaChildCompletionNotice>.unmodifiable(
        boundedCompletions,
      ),
      childCompletionPulseEpoch: prevRt.childCompletionPulseEpoch + 1,
    );

    _settleMirrorToolCalls(
      key,
      matchedToolCallIds,
      notice.status == 'completed'
          ? EntrySettleMode.completed
          : EntrySettleMode.failed,
    );

    _coalescer.flushStructural(
      nodeId: targetNodeId,
      sessionId: notice.parentSessionId,
    );
    return true;
  }

  void _applyMarkBackgroundTaskStopped(
    String nodeId,
    String sessionId,
    String taskId,
  ) {
    final cleanNode = nodeId.trim();
    final cleanSession = sessionId.trim();
    final cleanTask = taskId.trim();
    if (cleanNode.isEmpty || cleanSession.isEmpty || cleanTask.isEmpty) return;

    final key = PdaSessionMirrorStore.mirrorKey(cleanNode, cleanSession);
    final prevRt = _runtimeStates[key];
    if (prevRt == null) return;

    final matchedToolCallIds = <String>{cleanTask};
    var changed = false;
    final nextTasks = prevRt.backgroundTasks
        .map((task) {
          final matches = task.id == cleanTask || task.toolCallId == cleanTask;
          if (!matches || !task.isRunning) return task;
          changed = true;
          if (task.id.isNotEmpty) matchedToolCallIds.add(task.id);
          final tcId = task.toolCallId;
          if (tcId != null && tcId.isNotEmpty) matchedToolCallIds.add(tcId);
          return task.copyWith(status: 'stopped');
        })
        .toList(growable: false);
    if (!changed) return;

    _runtimeStates[key] = prevRt.copyWith(
      backgroundTasks: List<PdaBackgroundTask>.unmodifiable(nextTasks),
    );

    _settleMirrorToolCalls(key, matchedToolCallIds, EntrySettleMode.failed);

    _coalescer.flushStructural(nodeId: cleanNode, sessionId: cleanSession);
  }
}
