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

/// Sidecar live runtime state tracked alongside [RemoteSessionMirror] for
/// `acpd-core` activity reporting, FIFO prompt queues, and mid-turn steering.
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
    this.availableCommands = const <HubRemoteCommandSummary>[],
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
  final List<HubRemoteCommandSummary> availableCommands;

  bool get isSteering => steerPhase.isNotEmpty && steerPhase != 'idle';
  bool get hasQueuedWork =>
      queuedPrompts.isNotEmpty ||
      steerBufferedPrompts.isNotEmpty ||
      isQueuePaused;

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
    List<HubRemoteCommandSummary>? availableCommands,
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
    availableCommands: availableCommands ?? this.availableCommands,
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
