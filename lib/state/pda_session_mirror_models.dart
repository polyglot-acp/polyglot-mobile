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
  });

  final String id;
  final String text;
  final String? senderDeviceName;
  final DateTime? createdAt;

  factory PdaQueuedPrompt.fromJson(Map<String, Object?> json) {
    final createdRaw = json['createdAt'];
    return PdaQueuedPrompt(
      id: (json['id'] as String?) ?? '',
      text: (json['text'] as String?) ?? '',
      senderDeviceName: json['senderDeviceName'] as String?,
      createdAt: createdRaw is String ? DateTime.tryParse(createdRaw) : null,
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
    this.backgroundTasks = const <PdaBackgroundTask>[],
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
  final List<PdaBackgroundTask> backgroundTasks;
  final List<HubRemoteCommandSummary> availableCommands;
  final bool compactionInProgress;

  bool get isSteering => steerPhase.isNotEmpty && steerPhase != 'idle';
  bool get hasQueuedWork =>
      queuedPrompts.isNotEmpty ||
      steerBufferedPrompts.isNotEmpty ||
      isQueuePaused;
  bool get hasRunningBackgroundTasks =>
      backgroundTasks.any((task) => task.isRunning);
  int get runningBackgroundTaskCount =>
      backgroundTasks.where((task) => task.isRunning).length;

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
    List<PdaBackgroundTask>? backgroundTasks,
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
    backgroundTasks: backgroundTasks ?? this.backgroundTasks,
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
