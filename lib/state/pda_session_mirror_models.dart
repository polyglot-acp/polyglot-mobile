import 'package:polyglot_core/polyglot_core.dart';

import 'pda_branches.dart';

/// A user prompt waiting in `acpd-core`'s FIFO session queue or mid-turn steer
/// buffer (mirrors `acpd-core` `QueuedPromptItem` wire payload).
final class PdaQueuedPrompt {
  const PdaQueuedPrompt({
    required this.id,
    required this.text,
    this.senderDeviceName,
    this.createdAt,
    this.sourceSessionId,
    this.sourceSessionTitle,
    this.isChildCompletionNotification = false,
  });

  final String id;
  final String text;
  final String? senderDeviceName;
  final DateTime? createdAt;
  final String? sourceSessionId;
  final String? sourceSessionTitle;
  final bool isChildCompletionNotification;

  /// Human-readable label for a queued internal child-completion notification
  /// without exposing raw synthetic `[Child session ...]` prompt text.
  String get childNotificationLabel {
    final cleanTitle = sourceSessionTitle?.trim() ?? '';
    if (cleanTitle.isNotEmpty) return cleanTitle;
    final cleanId = sourceSessionId?.trim() ?? '';
    if (cleanId.isNotEmpty) return cleanId;
    return 'Child session';
  }

  factory PdaQueuedPrompt.fromJson(Map<String, Object?> json) {
    final createdRaw = json['createdAt'];
    final rawSourceSessionId = json['sourceSessionId'];
    final rawSourceSessionTitle = json['sourceSessionTitle'];
    final sourceSessionId = rawSourceSessionId is String
        ? rawSourceSessionId.trim()
        : '';
    final sourceSessionTitle = rawSourceSessionTitle is String
        ? rawSourceSessionTitle.trim()
        : '';
    return PdaQueuedPrompt(
      id: (json['id'] as String?) ?? '',
      text: (json['text'] as String?) ?? '',
      senderDeviceName: json['senderDeviceName'] as String?,
      createdAt: createdRaw is String ? DateTime.tryParse(createdRaw) : null,
      sourceSessionId: sourceSessionId.isNotEmpty ? sourceSessionId : null,
      sourceSessionTitle:
          sourceSessionTitle.isNotEmpty ? sourceSessionTitle : null,
      isChildCompletionNotification:
          json['isChildCompletionNotification'] == true,
    );
  }
}

/// A detached background or scheduled task tracked by `acpd-core`
/// (`schedule`, `CronCreate`, `Monitor`, `IsDaemon`, subagents, or async tools).
final class PdaBackgroundTask {
  const PdaBackgroundTask({
    required this.id,
    required this.title,
    this.toolCallId,
    this.kind = 'other',
    this.status = 'running',
    this.startedAt,
    this.detail,
  });

  final String id;
  final String? toolCallId;
  final String title;
  final String kind;
  final String status;
  final DateTime? startedAt;
  final String? detail;

  bool get isRunning => status == 'running';

  PdaBackgroundTask copyWith({
    String? id,
    String? toolCallId,
    String? title,
    String? kind,
    String? status,
    DateTime? startedAt,
    String? detail,
  }) => PdaBackgroundTask(
    id: id ?? this.id,
    toolCallId: toolCallId ?? this.toolCallId,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    status: status ?? this.status,
    startedAt: startedAt ?? this.startedAt,
    detail: detail ?? this.detail,
  );

  factory PdaBackgroundTask.fromJson(Map<String, Object?> json) {
    final startedRaw = json['startedAt'];
    final rawStatus = (json['status'] as String?)?.trim().toLowerCase() ?? '';
    final rawKind = (json['kind'] as String?)?.trim().toLowerCase() ?? '';
    final rawTitle = (json['title'] as String?)?.trim() ?? '';
    final rawId = (json['id'] as String?)?.trim() ?? '';
    return PdaBackgroundTask(
      id: rawId.isNotEmpty ? rawId : rawTitle,
      toolCallId: (json['toolCallId'] as String?)?.trim(),
      title: rawTitle.isNotEmpty ? rawTitle : 'Background task',
      kind: rawKind.isNotEmpty ? rawKind : 'other',
      status: rawStatus.isNotEmpty ? rawStatus : 'running',
      startedAt: startedRaw is String ? DateTime.tryParse(startedRaw) : null,
      detail: (json['detail'] as String?)?.trim(),
    );
  }

  static List<PdaBackgroundTask> listFromJson(Object? raw) {
    if (raw is! List) return const <PdaBackgroundTask>[];
    final out = <PdaBackgroundTask>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = item.map((k, v) => MapEntry(k.toString(), v));
      final rawId = (map['id'] as String?)?.trim() ?? '';
      final rawTitle = (map['title'] as String?)?.trim() ?? '';
      if (rawId.isEmpty && rawTitle.isEmpty) continue;
      out.add(PdaBackgroundTask.fromJson(map));
    }
    return List<PdaBackgroundTask>.unmodifiable(out);
  }
}

/// Canonical `orchestration.child_completed` notification record matching
/// `ChildCompletedEvent` in `hub-protocol-v1.schema.json`.
final class PdaChildCompletionNotice {
  const PdaChildCompletionNotice({
    required this.parentSessionId,
    required this.childSessionId,
    required this.sourceNodeId,
    required this.sourceSessionId,
    required this.status,
    required this.summary,
    required this.completedAt,
    required this.notifyParentOnComplete,
    this.parentNodeId,
    this.childTitle,
    this.error,
    this.entryId,
  });

  static const Set<String> validStatuses = <String>{
    'completed',
    'failed',
    'cancelled',
  };

  final String? parentNodeId;
  final String parentSessionId;
  final String childSessionId;
  final String sourceNodeId;
  final String sourceSessionId;
  final String status;
  final String summary;
  final DateTime completedAt;
  final bool notifyParentOnComplete;
  final String? childTitle;
  final String? error;
  final String? entryId;

  String get dedupKey =>
      '$parentSessionId::$sourceNodeId::$childSessionId::'
      '${completedAt.toUtc().toIso8601String()}::$status';

  String get backgroundTaskTerminalStatus => switch (status) {
    'failed' => 'failed',
    'cancelled' => 'stopped',
    _ => 'completed',
  };

  bool get isInternalSelfLoop {
    final parent = parentSessionId.trim();
    if (parent.isEmpty) return false;
    return childSessionId == parent || sourceSessionId == parent;
  }

  String get displayTitle {
    final cleanTitle = childTitle?.trim() ?? '';
    if (cleanTitle.isNotEmpty) return cleanTitle;
    final cleanChildId = childSessionId.trim();
    if (cleanChildId.isNotEmpty) return cleanChildId;
    final cleanEntryId = entryId?.trim() ?? '';
    if (cleanEntryId.isNotEmpty) return cleanEntryId;
    return 'Child session';
  }

  String get detailText {
    final cleanError = error?.trim() ?? '';
    if (cleanError.isNotEmpty) return cleanError;
    return summary.trim();
  }

  bool get isErrorDetail =>
      (error?.trim().isNotEmpty ?? false) || status == 'failed';

  PdaChildCompletionNotice copyWith({
    String? sourceNodeId,
    String? childTitle,
    String? error,
    String? entryId,
  }) => PdaChildCompletionNotice(
    parentNodeId: parentNodeId,
    parentSessionId: parentSessionId,
    childSessionId: childSessionId,
    sourceNodeId: sourceNodeId ?? this.sourceNodeId,
    sourceSessionId: sourceSessionId,
    status: status,
    summary: summary,
    completedAt: completedAt,
    notifyParentOnComplete: notifyParentOnComplete,
    childTitle: childTitle ?? this.childTitle,
    error: error ?? this.error,
    entryId: entryId ?? this.entryId,
  );

  static PdaChildCompletionNotice? tryFromJson(
    Map<String, Object?> json, {
    String? childTitle,
  }) {
    final rawParentSessionId = json['parentSessionId'];
    final rawChildSessionId = json['childSessionId'];
    final rawSourceNodeId = json['sourceNodeId'];
    final rawSourceSessionId = json['sourceSessionId'];
    final rawStatus = json['status'];
    final rawSummary = json['summary'];
    final rawCompletedAt = json['completedAt'];
    final rawNotify = json['notifyParentOnComplete'];
    if (rawParentSessionId is! String ||
        rawChildSessionId is! String ||
        rawSourceNodeId is! String ||
        rawSourceSessionId is! String ||
        rawStatus is! String ||
        rawSummary is! String ||
        rawCompletedAt is! String ||
        rawNotify is! bool) {
      return null;
    }
    final parentSessionId = rawParentSessionId.trim();
    final childSessionId = rawChildSessionId.trim();
    final sourceNodeId = rawSourceNodeId.trim();
    final sourceSessionId = rawSourceSessionId.trim();
    final status = rawStatus.trim().toLowerCase();
    if (parentSessionId.isEmpty ||
        childSessionId.isEmpty ||
        sourceNodeId.isEmpty ||
        sourceSessionId.isEmpty ||
        !validStatuses.contains(status)) {
      return null;
    }
    final completedAt = DateTime.tryParse(rawCompletedAt)?.toUtc();
    if (completedAt == null) return null;
    final rawParentNodeIdField = json['parentNodeId'];
    final rawParentNodeId = rawParentNodeIdField is String
        ? rawParentNodeIdField.trim()
        : null;
    final rawWireTitle = json['childTitle'];
    final wireTitle = rawWireTitle is String ? rawWireTitle.trim() : '';
    final fallbackTitle = childTitle?.trim() ?? '';
    final resolvedTitle = wireTitle.isNotEmpty
        ? wireTitle
        : (fallbackTitle.isNotEmpty ? fallbackTitle : null);
    return PdaChildCompletionNotice(
      parentNodeId:
          (rawParentNodeId != null && rawParentNodeId.isNotEmpty)
          ? rawParentNodeId
          : null,
      parentSessionId: parentSessionId,
      childSessionId: childSessionId,
      sourceNodeId: sourceNodeId,
      sourceSessionId: sourceSessionId,
      status: status,
      summary: rawSummary.trim(),
      completedAt: completedAt,
      notifyParentOnComplete: rawNotify,
      childTitle: resolvedTitle,
    );
  }
}

/// First-class structured child-session completion record persisted in a
/// parent transcript (`TranscriptEntry::ChildCompletion` in
/// `hub-protocol-v1.schema.json`).
final class PdaChildCompletionEntry {
  const PdaChildCompletionEntry({
    required this.id,
    required this.timestamp,
    required this.childSessionId,
    required this.sourceNodeId,
    required this.status,
    this.childTitle,
    this.summary,
    this.error,
    this.branchId,
    this.detached = false,
    this.detachedAtEpoch,
  });

  static const Duration dedupTimestampTolerance = Duration(seconds: 60);

  final String id;
  final DateTime timestamp;
  final String childSessionId;
  final String? childTitle;
  final String sourceNodeId;
  final String status;
  final String? summary;
  final String? error;
  final String? branchId;
  final bool detached;
  final int? detachedAtEpoch;

  bool matchesChildAndStatus(PdaChildCompletionNotice notice) {
    final sameChild =
        childSessionId == notice.childSessionId ||
        childSessionId == notice.sourceSessionId;
    return sameChild && status == notice.status;
  }

  Duration timestampDeltaFrom(PdaChildCompletionNotice notice) =>
      timestamp.toUtc().difference(notice.completedAt.toUtc()).abs();

  bool matchesNotice(PdaChildCompletionNotice notice) =>
      matchesChildAndStatus(notice) &&
      timestampDeltaFrom(notice) <= dedupTimestampTolerance;

  String get normalizedDetailText {
    final cleanError = error?.trim() ?? '';
    if (cleanError.isNotEmpty) return cleanError;
    return summary?.trim() ?? '';
  }

  bool matchesDetailText(PdaChildCompletionNotice notice) {
    final persistedDetail = normalizedDetailText;
    final noticeDetail = notice.detailText;
    return persistedDetail.isNotEmpty &&
        noticeDetail.isNotEmpty &&
        persistedDetail == noticeDetail;
  }

  PdaChildCompletionNotice toNotice({
    required String parentSessionId,
    String? parentNodeId,
  }) => PdaChildCompletionNotice(
    parentNodeId: parentNodeId,
    parentSessionId: parentSessionId,
    childSessionId: childSessionId,
    childTitle: childTitle,
    sourceNodeId: sourceNodeId,
    sourceSessionId: childSessionId,
    status: status,
    summary: summary ?? '',
    error: error,
    completedAt: timestamp.toUtc(),
    notifyParentOnComplete: true,
    entryId: id,
  );

  static PdaChildCompletionEntry? tryFromJson(Map<String, Object?> json) {
    if (json['type'] != 'child_completion') return null;
    final rawId = json['id'];
    final rawTimestamp = json['timestamp'];
    final rawChildSessionId = json['childSessionId'];
    final rawSourceNodeId = json['sourceNodeId'];
    final rawStatus = json['status'];
    if (rawId is! String ||
        rawTimestamp is! String ||
        rawChildSessionId is! String ||
        rawSourceNodeId is! String ||
        rawStatus is! String) {
      return null;
    }
    final id = rawId.trim();
    final childSessionId = rawChildSessionId.trim();
    final sourceNodeId = rawSourceNodeId.trim();
    final status = rawStatus.trim().toLowerCase();
    if (id.isEmpty ||
        childSessionId.isEmpty ||
        sourceNodeId.isEmpty ||
        !PdaChildCompletionNotice.validStatuses.contains(status)) {
      return null;
    }
    final timestamp = DateTime.tryParse(rawTimestamp)?.toUtc();
    if (timestamp == null) return null;

    String? cleanOptional(Object? raw) {
      if (raw is! String) return null;
      final trimmed = raw.trim();
      return trimmed.isNotEmpty ? trimmed : null;
    }

    final rawDetachedAt = json['detachedAtEpoch'];
    return PdaChildCompletionEntry(
      id: id,
      timestamp: timestamp,
      childSessionId: childSessionId,
      childTitle: cleanOptional(json['childTitle']),
      sourceNodeId: sourceNodeId,
      status: status,
      summary: cleanOptional(json['summary']),
      error: cleanOptional(json['error']),
      branchId: cleanOptional(json['branchId']),
      detached: json['detached'] == true,
      detachedAtEpoch: rawDetachedAt is num ? rawDetachedAt.toInt() : null,
    );
  }
}

/// Sidecar live runtime state tracked alongside [RemoteSessionMirror] for
/// `acpd-core` activity reporting, FIFO prompt queues, mid-turn steering, and
/// detached background tasks.
final class PdaSessionRuntimeState {
  const PdaSessionRuntimeState({
    this.activityState = 'idle',
    this.detail,
    this.lastStopReason,
    this.queuedPrompts = const <PdaQueuedPrompt>[],
    this.isQueuePaused = false,
    this.queuePauseReason,
    this.steerPhase = 'idle',
    this.steerBufferedPrompts = const <PdaQueuedPrompt>[],
    this.plan = const <Map<String, Object?>>[],
    this.sideBranches = const <PdaSideBranch>[],
    this.subagents = const <SubagentRecord>[],
    this.backgroundTasks = const <PdaBackgroundTask>[],
    this.childCompletions = const <PdaChildCompletionNotice>[],
    this.childCompletionPulseEpoch = 0,
    this.availableCommands = const <HubRemoteCommandSummary>[],
    this.compactionInProgress = false,
  });

  final String activityState;
  final String? detail;
  final String? lastStopReason;
  final List<PdaQueuedPrompt> queuedPrompts;
  final bool isQueuePaused;
  final String? queuePauseReason;
  final String steerPhase;
  final List<PdaQueuedPrompt> steerBufferedPrompts;
  final List<Map<String, Object?>> plan;
  final List<PdaSideBranch> sideBranches;
  final List<SubagentRecord> subagents;
  final List<PdaBackgroundTask> backgroundTasks;
  final List<PdaChildCompletionNotice> childCompletions;
  final int childCompletionPulseEpoch;
  final List<HubRemoteCommandSummary> availableCommands;
  final bool compactionInProgress;

  bool get isSteering => steerPhase.isNotEmpty && steerPhase != 'idle';
  bool get hasQueuedWork =>
      queuedPrompts.isNotEmpty ||
      steerBufferedPrompts.isNotEmpty ||
      isQueuePaused;
  bool get hasRunningBackgroundTasks =>
      backgroundTasks.any((task) => task.isRunning);
  bool get hasRunningSubagents => subagents.any((s) => s.status.isRunning);
  List<PdaBackgroundTask> get runningBackgroundTasks =>
      backgroundTasks.where((task) => task.isRunning).toList(growable: false);
  int get runningBackgroundTaskCount =>
      backgroundTasks.where((task) => task.isRunning).length;

  /// Collects `id` and `toolCallId` values from currently running detached
  /// background tasks.
  static Set<String> collectRunningBackgroundToolCallIds(
    Iterable<PdaBackgroundTask> tasks,
  ) {
    final ids = <String>{};
    for (final task in tasks) {
      if (!task.isRunning) continue;
      if (task.id.isNotEmpty) ids.add(task.id);
      final tcId = task.toolCallId;
      if (tcId != null && tcId.isNotEmpty) ids.add(tcId);
    }
    return ids;
  }

  /// Returns IDs (`id` and `toolCallId`) of currently running detached
  /// background tasks so foreground busy checks and soft-yield settlement do
  /// not treat detached background tools as blocking foreground turns.
  Set<String> get runningBackgroundToolCallIds =>
      collectRunningBackgroundToolCallIds(backgroundTasks);

  PdaSessionRuntimeState copyWith({
    String? activityState,
    String? detail,
    bool clearDetail = false,
    String? lastStopReason,
    bool clearLastStopReason = false,
    List<PdaQueuedPrompt>? queuedPrompts,
    bool? isQueuePaused,
    String? queuePauseReason,
    bool clearQueuePauseReason = false,
    String? steerPhase,
    List<PdaQueuedPrompt>? steerBufferedPrompts,
    List<Map<String, Object?>>? plan,
    List<PdaSideBranch>? sideBranches,
    List<SubagentRecord>? subagents,
    List<PdaBackgroundTask>? backgroundTasks,
    List<PdaChildCompletionNotice>? childCompletions,
    int? childCompletionPulseEpoch,
    List<HubRemoteCommandSummary>? availableCommands,
    bool? compactionInProgress,
  }) => PdaSessionRuntimeState(
    activityState: activityState ?? this.activityState,
    detail: clearDetail ? null : (detail ?? this.detail),
    lastStopReason: clearLastStopReason
        ? null
        : (lastStopReason ?? this.lastStopReason),
    queuedPrompts: queuedPrompts ?? this.queuedPrompts,
    isQueuePaused: isQueuePaused ?? this.isQueuePaused,
    queuePauseReason: clearQueuePauseReason
        ? null
        : (queuePauseReason ?? this.queuePauseReason),
    steerPhase: steerPhase ?? this.steerPhase,
    steerBufferedPrompts: steerBufferedPrompts ?? this.steerBufferedPrompts,
    plan: plan ?? this.plan,
    sideBranches: sideBranches ?? this.sideBranches,
    subagents: subagents ?? this.subagents,
    backgroundTasks: backgroundTasks ?? this.backgroundTasks,
    childCompletions: childCompletions ?? this.childCompletions,
    childCompletionPulseEpoch:
        childCompletionPulseEpoch ?? this.childCompletionPulseEpoch,
    availableCommands: availableCommands ?? this.availableCommands,
    compactionInProgress: compactionInProgress ?? this.compactionInProgress,
  );
}

/// Normalized user-facing execution phase for a PDA session.
enum PdaRunPhase {
  idle,
  connecting,
  syncing,
  thinking,
  working,
  talking,
  steering,
  needsApproval,
  queuePaused,
  disconnected,
  error,
}

/// Resolved, unambiguous status summary rendered across the Chat AppBar,
/// live status banner, and Android foreground keep-alive notification.
final class PdaResolvedRunStatus {
  const PdaResolvedRunStatus({
    required this.phase,
    required this.label,
    this.detail,
    this.queuedCount = 0,
    this.pendingApprovalCount = 0,
  });

  final PdaRunPhase phase;
  final String label;
  final String? detail;
  final int queuedCount;
  final int pendingApprovalCount;

  bool get isActive =>
      phase == PdaRunPhase.connecting ||
      phase == PdaRunPhase.thinking ||
      phase == PdaRunPhase.working ||
      phase == PdaRunPhase.talking ||
      phase == PdaRunPhase.steering;

  bool get isSyncing => phase == PdaRunPhase.syncing;

  bool get isAttention =>
      phase == PdaRunPhase.needsApproval ||
      phase == PdaRunPhase.queuePaused ||
      phase == PdaRunPhase.disconnected ||
      phase == PdaRunPhase.error;
}
