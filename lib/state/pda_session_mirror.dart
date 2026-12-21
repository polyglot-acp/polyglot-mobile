import 'package:polyglot_core/polyglot_core.dart';

import 'pda_attachments.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';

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

/// Pure-Dart remote session mirror store for Polyglot PDA (ADR 0011).
///
/// Tracks per-session snapshots, ordered `session.delta` updates guarded by
/// [SessionSyncTracker], pending remote approvals (`approval.requested` /
/// `approval.resolved`), and paginated reverse-chronological history without
/// coupling to any Flutter UI or desktop `SessionController`.
final class PdaSessionMirrorStore {
  PdaSessionMirrorStore({
    this.findKnownSessionHeader,
    this.onRequestResync,
    this.onChanged,
    DateTime Function()? clock,
    this.resyncStallTimeout = const Duration(seconds: 3),
  }) : _clock = clock ?? DateTime.now;

  final HubRemoteSession? Function(String nodeId, String sessionId)?
  findKnownSessionHeader;
  final void Function(String nodeId, String sessionId, int fromSeq)?
  onRequestResync;
  final void Function()? onChanged;
  final DateTime Function() _clock;

  /// Maximum duration a session may remain stuck in `awaitingResync` while
  /// newer out-of-order `session.delta` frames arrive before escalating to a
  /// full `session.snapshot` (`fromSeq == 0`) recovery request.
  final Duration resyncStallTimeout;

  final Map<String, RemoteSessionMirror> _mirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, PdaSessionRuntimeState> _runtimeStates =
      <String, PdaSessionRuntimeState>{};
  final Map<String, SessionSyncTracker> _trackers =
      <String, SessionSyncTracker>{};
  final Map<String, DateTime> _resyncRequestedAt = <String, DateTime>{};
  final Map<String, Map<String, List<PdaEntryAttachmentSummary>>>
  _entryAttachments = <String, Map<String, List<PdaEntryAttachmentSummary>>>{};

  static String mirrorKey(String nodeId, String sessionId) =>
      '$nodeId::$sessionId';

  /// Returns normalized attachment summaries attached to transcript entry
  /// [entryId] inside `(nodeId, sessionId)`.
  List<PdaEntryAttachmentSummary> attachmentsForEntry(
    String nodeId,
    String sessionId,
    String entryId,
  ) =>
      _entryAttachments[mirrorKey(nodeId, sessionId)]?[entryId] ??
      const <PdaEntryAttachmentSummary>[];

  void _recordEntryAttachments(
    String key,
    String entryId,
    Object? rawAttachments,
  ) {
    if (entryId.isEmpty) return;
    final parsed = PdaEntryAttachmentSummary.listFromJson(rawAttachments);
    if (parsed.isEmpty) return;
    final map = _entryAttachments.putIfAbsent(
      key,
      () => <String, List<PdaEntryAttachmentSummary>>{},
    );
    map[entryId] = parsed;
  }

  Map<String, RemoteSessionMirror> get mirrors =>
      Map<String, RemoteSessionMirror>.unmodifiable(_mirrors);

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrors[mirrorKey(nodeId, sessionId)];

  PdaSessionRuntimeState runtimeStateFor(String nodeId, String sessionId) =>
      _runtimeStates[mirrorKey(nodeId, sessionId)] ??
      const PdaSessionRuntimeState();

  /// Returns tracked ADR 0007 side branches for `(nodeId, sessionId)`.
  List<PdaSideBranch> sideBranchesFor(String nodeId, String sessionId) =>
      runtimeStateFor(nodeId, sessionId).sideBranches;

  /// Returns tracked ACP slash commands (`availableCommands`) for
  /// `(nodeId, sessionId)`.
  List<HubRemoteCommandSummary> availableCommandsFor(
    String nodeId,
    String sessionId,
  ) => runtimeStateFor(nodeId, sessionId).availableCommands;

  static List<HubRemoteCommandSummary> _parseCommands(Object? raw) {
    if (raw is! List) return const <HubRemoteCommandSummary>[];
    final cmds = <HubRemoteCommandSummary>[];
    final seen = <String>{};
    for (final entry in raw) {
      if (entry is! Map) continue;
      final parsed = HubRemoteCommandSummary.fromJson(
        entry.map((k, v) => MapEntry(k.toString(), v)),
      );
      final name = parsed.name.trim();
      if (name.isEmpty || !seen.add(name.toLowerCase())) continue;
      cmds.add(parsed);
    }
    return List<HubRemoteCommandSummary>.unmodifiable(cmds);
  }

  /// Merges freshly spawned side branches returned by
  /// `session.branch.broadcast.result` so the UI shows branch tabs immediately
  /// before the follow-up delta arrives.
  void mergeSideBranches(
    String nodeId,
    String sessionId,
    List<PdaSideBranch> incoming,
  ) {
    if (nodeId.isEmpty || sessionId.isEmpty || incoming.isEmpty) return;
    final key = mirrorKey(nodeId, sessionId);
    final prev = _runtimeStates[key] ?? const PdaSessionRuntimeState();
    final merged = List<PdaSideBranch>.of(prev.sideBranches);
    for (final branch in incoming) {
      final idx = merged.indexWhere((b) => b.branchId == branch.branchId);
      if (idx >= 0) {
        merged[idx] = branch;
      } else {
        merged.add(branch);
      }
    }
    _runtimeStates[key] = prev.copyWith(
      sideBranches: List<PdaSideBranch>.unmodifiable(merged),
    );
    onChanged?.call();
  }

  /// Handles `session.branch.disposed` secondary lifecycle events by updating
  /// branch status (`landed` / `detached`) if still tracked.
  void handleBranchDisposed(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final branchId = (env.payload['branchId'] as String?)?.trim() ?? '';
    if (nodeId.isEmpty || sessionId.isEmpty || branchId.isEmpty) return;
    final key = mirrorKey(nodeId, sessionId);
    final prev = _runtimeStates[key];
    if (prev == null || prev.sideBranches.isEmpty) return;
    final reason = (env.payload['reason'] as String?)?.trim() ?? '';
    final nextStatus = reason == 'landed' ? 'landed' : 'detached';
    var changed = false;
    final next = prev.sideBranches
        .map((b) {
          if (b.branchId != branchId) return b;
          changed = true;
          return b.copyWith(status: nextStatus, turnStatus: 'idle');
        })
        .toList(growable: false);
    if (!changed) return;
    _runtimeStates[key] = prev.copyWith(
      sideBranches: List<PdaSideBranch>.unmodifiable(next),
    );
    onChanged?.call();
  }

  /// Updates the live execution plan steps for `(nodeId, sessionId)` (e.g.
  /// from the built-in `polyglot_plan:update_plan` MCP tool).
  void updatePlan(
    String nodeId,
    String sessionId,
    List<Map<String, Object?>> steps,
  ) {
    final key = mirrorKey(nodeId, sessionId);
    final prev = _runtimeStates[key] ?? const PdaSessionRuntimeState();
    _runtimeStates[key] = prev.copyWith(
      plan: List<Map<String, Object?>>.unmodifiable(steps),
    );
    onChanged?.call();
  }

  /// Derives a clear, prioritized status summary combining Hub connectivity,
  /// pending approvals, mid-turn steering, `acpd-core` activity state, open
  /// tool/shell/streaming entries, and queue pause state.
  PdaResolvedRunStatus resolveRunStatus(
    String nodeId,
    String sessionId, {
    required bool isLocal,
    required bool isConnected,
  }) {
    final key = mirrorKey(nodeId, sessionId);
    final mirror = _mirrors[key];
    final rt = _runtimeStates[key] ?? const PdaSessionRuntimeState();
    final status = mirror?.status ?? 'idle';
    final pendingApprovals =
        mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
    final queuedCount =
        rt.queuedPrompts.length + rt.steerBufferedPrompts.length;
    final awaitingResync = _trackers[key]?.awaitingResync ?? false;

    if (!isLocal && !isConnected) {
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.disconnected,
        label: 'Disconnected',
        detail: 'Hub offline — tap Resync after reconnecting',
        queuedCount: queuedCount,
        pendingApprovalCount: pendingApprovals.length,
      );
    }

    if (pendingApprovals.isNotEmpty) {
      final first = pendingApprovals.first;
      final perm = first.permission;
      final approvalDetail = perm != null
          ? ((perm.title?.isNotEmpty ?? false) ? perm.title : perm.toolName)
          : first.question?['title'] as String?;
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.needsApproval,
        label: pendingApprovals.length == 1
            ? 'Waiting approval'
            : 'Waiting approval (${pendingApprovals.length})',
        detail: approvalDetail,
        queuedCount: queuedCount,
        pendingApprovalCount: pendingApprovals.length,
      );
    }

    if (rt.isSteering) {
      final label = rt.steerPhase == 'cancelling'
          ? 'Cancelling to steer…'
          : 'Steering turn…';
      final steerDetail = rt.steerBufferedPrompts.isNotEmpty
          ? _compactLabel(rt.steerBufferedPrompts.first.text, maxLen: 48)
          : rt.detail;
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.steering,
        label: label,
        detail: steerDetail,
        queuedCount: queuedCount,
      );
    }

    if (status == 'connecting') {
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.connecting,
        label: 'Connecting…',
        detail: rt.detail,
        queuedCount: queuedCount,
      );
    }

    final entries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
    HubRemoteTranscriptEntry? activeTool;
    HubRemoteTranscriptEntry? activeShell;
    HubRemoteTranscriptEntry? streamingEntry;
    for (var i = entries.length - 1; i >= 0; i--) {
      final e = entries[i];
      if (activeTool == null &&
          e.type == 'tool_call' &&
          (e.isStreaming ||
              e.status == 'in_progress' ||
              e.status == 'pending')) {
        activeTool = e;
      } else if (activeShell == null &&
          (e.type == 'local_shell' || e.type == 'shell_command') &&
          e.isRunning) {
        activeShell = e;
      } else if (streamingEntry == null && e.isStreaming) {
        streamingEntry = e;
      }
      if (activeTool != null && activeShell != null && streamingEntry != null) {
        break;
      }
    }

    final activity = rt.activityState.toLowerCase();
    final isRunning =
        status == 'running' ||
        activity == 'thinking' ||
        activity == 'working' ||
        activity == 'talking' ||
        activeTool != null ||
        activeShell != null ||
        streamingEntry != null;

    if (isRunning) {
      if (activeTool != null) {
        final toolName = _compactLabel(
          (activeTool.title?.trim().isNotEmpty ?? false)
              ? activeTool.title!.trim()
              : (activeTool.kind?.trim().isNotEmpty ?? false)
              ? activeTool.kind!.trim()
              : 'tool',
          maxLen: 26,
        );
        return PdaResolvedRunStatus(
          phase: PdaRunPhase.working,
          label: 'Working · $toolName',
          detail: rt.detail,
          queuedCount: queuedCount,
        );
      }
      if (activeShell != null) {
        final cmd = _compactLabel(
          (activeShell.command?.trim().isNotEmpty ?? false)
              ? activeShell.command!.trim()
              : 'shell',
          maxLen: 26,
        );
        return PdaResolvedRunStatus(
          phase: PdaRunPhase.working,
          label: 'Running · $cmd',
          detail: rt.detail,
          queuedCount: queuedCount,
        );
      }
      if (activity == 'working') {
        return PdaResolvedRunStatus(
          phase: PdaRunPhase.working,
          label: 'Working…',
          detail: rt.detail,
          queuedCount: queuedCount,
        );
      }
      if (activity == 'talking' ||
          (streamingEntry != null &&
              (streamingEntry.type == 'agent_message' ||
                  streamingEntry.type == 'assistant_message' ||
                  streamingEntry.type == 'assistant'))) {
        return PdaResolvedRunStatus(
          phase: PdaRunPhase.talking,
          label: 'Replying…',
          detail: rt.detail,
          queuedCount: queuedCount,
        );
      }
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.thinking,
        label: 'Thinking…',
        detail: rt.detail,
        queuedCount: queuedCount,
      );
    }

    if (rt.isQueuePaused) {
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.queuePaused,
        label: rt.queuedPrompts.isNotEmpty
            ? 'Queue paused (${rt.queuedPrompts.length})'
            : 'Queue paused',
        detail: rt.queuePauseReason ?? rt.detail,
        queuedCount: queuedCount,
      );
    }

    if (status == 'error' || activity == 'error') {
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.error,
        label: 'Error',
        detail: rt.detail ?? rt.lastStopReason,
        queuedCount: queuedCount,
      );
    }

    if (awaitingResync) {
      return PdaResolvedRunStatus(
        phase: PdaRunPhase.syncing,
        label: 'Syncing…',
        detail: 'Catching up missed events',
        queuedCount: queuedCount,
      );
    }

    return PdaResolvedRunStatus(
      phase: PdaRunPhase.idle,
      label: 'Idle',
      detail: rt.lastStopReason,
      queuedCount: queuedCount,
    );
  }

  static String _compactLabel(String raw, {int maxLen = 28}) {
    final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= maxLen) return singleLine;
    return '${singleLine.substring(0, maxLen - 1)}…';
  }

  static List<PdaQueuedPrompt> _parseQueuedPrompts(Object? raw) {
    if (raw is! List) return const <PdaQueuedPrompt>[];
    final items = <PdaQueuedPrompt>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final parsed = PdaQueuedPrompt.fromJson(
        entry.map((k, v) => MapEntry(k.toString(), v)),
      );
      if (parsed.id.isNotEmpty || parsed.text.isNotEmpty) {
        items.add(parsed);
      }
    }
    return List<PdaQueuedPrompt>.unmodifiable(items);
  }

  List<RemoteSessionMirror> get subscribedMirrors => _mirrors.values
      .where((m) => m.isSubscribed)
      .toList(growable: false);

  SessionSyncTracker _trackerFor(String key, {int initialSeq = 0}) =>
      _trackers.putIfAbsent(
        key,
        () => SessionSyncTracker(initialSeq: initialSeq),
      );

  /// Marks `(nodeId, sessionId)` subscribed locally and returns the `fromSeq`
  /// cursor when resuming an existing mirror, or `null` for a fresh snapshot.
  int? markSubscribed(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final knownHeader = findKnownSessionHeader?.call(nodeId, sessionId);
    final tracker = _trackerFor(key, initialSeq: existing?.lastSeq ?? 0);
    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: existing?.header ?? knownHeader,
              isSubscribed: true,
            );
    onChanged?.call();
    return (existing != null && tracker.lastSeq > 0) ? tracker.lastSeq : null;
  }

  /// Returns true when `(nodeId, sessionId)` is currently waiting for a
  /// catch-up replay or authoritative snapshot after a gap or reconnect.
  bool isAwaitingResync(String nodeId, String sessionId) =>
      _trackers[mirrorKey(nodeId, sessionId)]?.awaitingResync ?? false;

  /// Clears in-flight resync status when the Hub/Node confirms `up_to_date`.
  ///
  /// When [sessionId] is omitted by the Hub's generic `ack(detail: up_to_date)`
  /// frame, clears all awaiting-resync trackers belonging to [nodeId] so a
  /// reconnect `up_to_date` ack can never deadlock subsequent delta ingestion.
  void handleSubscribeUpToDate(String nodeId, String sessionId) {
    if (nodeId.isEmpty) return;
    if (sessionId.isNotEmpty) {
      final key = mirrorKey(nodeId, sessionId);
      _trackers[key]?.markUpToDate();
      _resyncRequestedAt.remove(key);
      return;
    }
    final prefix = '$nodeId::';
    for (final entry in _trackers.entries) {
      if (entry.key.startsWith(prefix)) {
        entry.value.markUpToDate();
        _resyncRequestedAt.remove(entry.key);
      }
    }
  }

  /// Marks tracked remote mirrors for `fromSeq` catch-up after a Hub reconnect.
  ///
  /// Mirrors belonging to [excludeNodeId] (e.g. `android-local`) are skipped
  /// because in-process local sessions do not traverse the remote Relay Hub.
  void beginReconnectResyncAll({String? excludeNodeId}) {
    final now = _clock();
    final excludePrefix =
        (excludeNodeId != null && excludeNodeId.isNotEmpty)
        ? '$excludeNodeId::'
        : null;
    for (final entry in _trackers.entries) {
      if (excludePrefix != null && entry.key.startsWith(excludePrefix)) {
        continue;
      }
      entry.value.beginReconnectResync();
      _resyncRequestedAt[entry.key] = now;
    }
  }

  /// Clears only remote mirrors, preserving [localNodeId] mirrors across
  /// Relay Hub disconnects/unpair cycles.
  void clearRemoteMirrors({required String localNodeId}) {
    final localPrefix = '$localNodeId::';
    _mirrors.removeWhere((k, _) => !k.startsWith(localPrefix));
    _runtimeStates.removeWhere((k, _) => !k.startsWith(localPrefix));
    _trackers.removeWhere((k, _) => !k.startsWith(localPrefix));
    _resyncRequestedAt.removeWhere((k, _) => !k.startsWith(localPrefix));
    _entryAttachments.removeWhere((k, _) => !k.startsWith(localPrefix));
    onChanged?.call();
  }

  /// Returns subscribed `(nodeId, sessionId, fromSeq)` targets for a single
  /// [nodeId] (e.g. when a remote Node reconnects and the Hub resets its
  /// per-node subscription table).
  List<({String nodeId, String sessionId, int? fromSeq})>
  resubscribeTargetsForNode(String nodeId) {
    if (nodeId.isEmpty) return const [];
    final targets = <({String nodeId, String sessionId, int? fromSeq})>[];
    for (final entry in _mirrors.entries) {
      final mirror = entry.value;
      if (!mirror.isSubscribed || mirror.nodeId != nodeId) continue;
      final tracker = _trackers[entry.key];
      final seq = tracker?.lastSeq ?? mirror.lastSeq;
      targets.add((
        nodeId: mirror.nodeId,
        sessionId: mirror.sessionId,
        fromSeq: seq > 0 ? seq : null,
      ));
    }
    return targets;
  }

  /// Returns `(nodeId, sessionId, fromSeq)` entries to resubscribe after a
  /// transport reconnect.
  List<({String nodeId, String sessionId, int? fromSeq})>
  resubscribeTargets() {
    final targets = <({String nodeId, String sessionId, int? fromSeq})>[];
    for (final entry in _mirrors.entries) {
      final mirror = entry.value;
      if (!mirror.isSubscribed) continue;
      final tracker = _trackers[entry.key];
      final seq = tracker?.lastSeq ?? mirror.lastSeq;
      targets.add((
        nodeId: mirror.nodeId,
        sessionId: mirror.sessionId,
        fromSeq: seq > 0 ? seq : null,
      ));
    }
    return targets;
  }

  void clear() {
    _mirrors.clear();
    _runtimeStates.clear();
    _trackers.clear();
    _resyncRequestedAt.clear();
    _entryAttachments.clear();
    onChanged?.call();
  }

  static const Set<String> _streamableTextEntryTypes = <String>{
    'assistant',
    'assistant_message',
    'agent_message',
    'thought',
    'agent_thought',
  };

  /// Keeps mirror headers synchronized with `node.inventory` broadcasts.
  void syncHeadersFromInventory(
    String nodeId,
    List<HubRemoteSession> sessions,
  ) {
    final byId = <String, HubRemoteSession>{
      for (final s in sessions) s.id: s,
    };
    var changed = false;
    for (final entry in _mirrors.entries.toList()) {
      final mirror = entry.value;
      if (mirror.nodeId != nodeId) continue;
      final incoming = byId[mirror.sessionId];
      if (incoming == null) continue;
      final prev = mirror.header;
      final shouldSettle =
          (incoming.status == 'idle' || incoming.status == 'error') &&
          mirror.entries.any(
            (e) =>
                e.isStreaming ||
                (e.type == 'local_shell' && e.isRunning) ||
                (e.type == 'tool_call' &&
                    (e.status == 'in_progress' || e.status == 'pending')),
          );
      final headerUnchanged =
          prev != null &&
          prev.title == incoming.title &&
          prev.status == incoming.status &&
          prev.workspacePath == incoming.workspacePath &&
          prev.agentId == incoming.agentId &&
          prev.currentModelLabel == incoming.currentModelLabel;
      if (headerUnchanged && !shouldSettle) {
        continue;
      }
      if (shouldSettle) {
        final entries = List<HubRemoteTranscriptEntry>.of(mirror.entries);
        _settleOpenEntries(entries, failed: incoming.status == 'error');
        _mirrors[entry.key] = mirror.copyWith(
          header: incoming,
          entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
        );
      } else {
        _mirrors[entry.key] = mirror.copyWith(header: incoming);
      }
      if (incoming.status == 'idle' || incoming.status == 'error') {
        final prevRt = _runtimeStates[entry.key];
        if (prevRt != null &&
            prevRt.activityState != incoming.status &&
            prevRt.activityState != 'idle') {
          _runtimeStates[entry.key] = prevRt.copyWith(
            activityState: incoming.status == 'error' ? 'error' : 'idle',
          );
        }
      }
      changed = true;
    }
    if (changed) {
      onChanged?.call();
    }

    // Self-heal silently dropped Hub subscriptions: if `node.inventory`
    // advertises a higher entry count than our subscribed mirror has observed,
    // trigger a throttled `fromSeq` catch-up (with cooldown to avoid races
    // with normal 16 ms delta coalescing).
    final now = _clock();
    for (final entry in _mirrors.entries.toList()) {
      final mirror = entry.value;
      if (!mirror.isSubscribed || mirror.nodeId != nodeId) continue;
      final incoming = byId[mirror.sessionId];
      if (incoming == null) continue;
      final knownTotal =
          (mirror.totalEntryCount ?? 0) > mirror.entries.length
          ? mirror.totalEntryCount!
          : mirror.entries.length;
      if (incoming.entryCount > knownTotal && mirror.lastSeq > 0) {
        final lastReq = _resyncRequestedAt[entry.key];
        if (lastReq == null || now.difference(lastReq) >= resyncStallTimeout) {
          _resyncRequestedAt[entry.key] = now;
          final tracker = _trackers[entry.key];
          onRequestResync?.call(
            nodeId,
            mirror.sessionId,
            tracker?.lastSeq ?? mirror.lastSeq,
          );
        }
      }
    }
  }

  /// Applies an authoritative `session.snapshot` envelope.
  void handleSessionSnapshot(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final nodeId = env.nodeId ?? (headerMap['nodeId'] as String?) ?? '';
    final sessionId =
        (headerMap['id'] as String?) ??
        (env.payload['sessionId'] as String?) ??
        '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : (existing?.header ?? findKnownSessionHeader?.call(nodeId, sessionId));

    final rawEntries = env.payload['entries'];
    final entries = <HubRemoteTranscriptEntry>[];
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is! Map) continue;
        final map = raw.map((k, v) => MapEntry(k.toString(), v));
        final parsed = HubRemoteTranscriptEntry.fromJson(map);
        entries.add(parsed);
        _recordEntryAttachments(key, parsed.id, map['attachments']);
      }
    }

    final providerChanged =
        header != null &&
        existing?.header != null &&
        header.agentId.isNotEmpty &&
        header.agentId != existing!.header!.agentId;

    final rawConfigOptions = env.payload['configOptions'];
    final configOptions = rawConfigOptions is List
        ? rawConfigOptions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteConfigOption.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : (providerChanged
              ? const <HubRemoteConfigOption>[]
              : (existing?.configOptions ?? const <HubRemoteConfigOption>[]));

    final seq = env.payload['seq'] is num
        ? (env.payload['seq']! as num).toInt()
        : (existing?.lastSeq ?? 0);
    _trackerFor(key).applySnapshot(seq);
    _resyncRequestedAt.remove(key);

    List<HubRemoteApprovalRequest>? parsedApprovals;
    if (env.payload.containsKey('pendingApprovals') ||
        env.payload.containsKey('pendingApproval')) {
      final collected = <HubRemoteApprovalRequest>[];
      final seenIds = <String>{};
      void ingest(Object? raw) {
        if (raw is! Map) return;
        final map = raw.map((k, v) => MapEntry(k.toString(), v));
        final parsed = HubRemoteApprovalRequest.fromJson(
          map,
          fallbackNodeId: nodeId,
        );
        if (parsed.approvalId.isEmpty || !seenIds.add(parsed.approvalId)) {
          return;
        }
        collected.add(
          parsed.sessionId.isNotEmpty
              ? parsed
              : HubRemoteApprovalRequest(
                  approvalId: parsed.approvalId,
                  nodeId: parsed.nodeId.isNotEmpty ? parsed.nodeId : nodeId,
                  sessionId: sessionId,
                  kind: parsed.kind,
                  receivedAt: parsed.receivedAt,
                  branchId: parsed.branchId,
                  permission: parsed.permission,
                  question: parsed.question,
                ),
        );
      }

      ingest(env.payload['pendingApproval']);
      final rawList = env.payload['pendingApprovals'];
      if (rawList is List) {
        for (final item in rawList) {
          ingest(item);
        }
      }
      parsedApprovals = List<HubRemoteApprovalRequest>.unmodifiable(collected);
    }

    final hasMoreBefore = env.payload['hasMoreBefore'] == true;
    final oldestSeq = env.payload['oldestSeq'] is num
        ? (env.payload['oldestSeq']! as num).toInt()
        : null;
    final totalEntryCount = env.payload['totalEntryCount'] is num
        ? (env.payload['totalEntryCount']! as num).toInt()
        : entries.length;

    final rawActivity =
        (headerMap['activityState'] as String?) ??
        (env.payload['activityState'] as String?) ??
        (header?.status == 'error' ? 'error' : 'idle');
    final queuedPrompts = _parseQueuedPrompts(env.payload['queuedPrompts']);
    final steerBuffered = _parseQueuedPrompts(env.payload['bufferedPrompts']);
    final isQueuePaused = env.payload['isQueuePaused'] == true;
    final queuePauseReason = env.payload['queuePauseReason'] as String?;
    final steerPhase = (env.payload['steerPhase'] as String?) ?? 'idle';
    final snapshotDetail = env.payload['detail'] as String?;
    final snapshotStopReason =
        (headerMap['lastStopReason'] as String?) ??
        (env.payload['lastStopReason'] as String?);

    final rawPlan = env.payload['plan'];
    final parsedPlan = rawPlan is List
        ? rawPlan
              .whereType<Map<Object?, Object?>>()
              .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
              .toList(growable: false)
        : (_runtimeStates[key]?.plan ?? const <Map<String, Object?>>[]);
    final parsedSideBranches = env.payload.containsKey('sideBranches')
        ? PdaSideBranch.listFromJson(env.payload['sideBranches'])
        : (_runtimeStates[key]?.sideBranches ?? const <PdaSideBranch>[]);
    final parsedCommands = env.payload.containsKey('availableCommands')
        ? _parseCommands(env.payload['availableCommands'])
        : (providerChanged
              ? const <HubRemoteCommandSummary>[]
              : (_runtimeStates[key]?.availableCommands ??
                    const <HubRemoteCommandSummary>[]));

    _runtimeStates[key] = PdaSessionRuntimeState(
      activityState: rawActivity.isNotEmpty ? rawActivity : 'idle',
      detail: snapshotDetail,
      lastStopReason: snapshotStopReason,
      queuedPrompts: queuedPrompts,
      isQueuePaused: isQueuePaused,
      queuePauseReason: isQueuePaused ? queuePauseReason : null,
      steerPhase: steerPhase.isNotEmpty ? steerPhase : 'idle',
      steerBufferedPrompts: steerBuffered,
      plan: List<Map<String, Object?>>.unmodifiable(parsedPlan),
      sideBranches: parsedSideBranches,
      availableCommands: parsedCommands,
    );

    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: header,
              entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
              configOptions: configOptions,
              pendingApprovals: parsedApprovals,
              lastSeq: seq,
              isSubscribed: true,
              hasMoreBefore: hasMoreBefore,
              oldestSeq: oldestSeq,
              clearOldestSeq: oldestSeq == null,
              totalEntryCount: totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
            );
    PdaDiagnosticsLog.instance.debug(
      'sync',
      'Snapshot applied ($nodeId/$sessionId, seq=$seq, entries=${entries.length}, branches=${parsedSideBranches.length})',
    );
    onChanged?.call();
  }

  /// Applies an incremental `session.delta` envelope with `seq` gap detection.
  void handleSessionDelta(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
    final existing =
        _mirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader?.call(nodeId, sessionId),
          isSubscribed: true,
        );

    final rawSeq = env.payload['seq'];
    final int seq;
    if (rawSeq is num && rawSeq.toInt() > 0) {
      final incomingSeq = rawSeq.toInt();
      final tracker = _trackerFor(key, initialSeq: existing.lastSeq);
      // Host restart detection: if the owning Node restarted and reset its
      // per-session sequence counter back to 1 while we hold a higher cursor,
      // escalate to a full `session.snapshot` (`fromSeq == 0`) instead of
      // silently dropping every new turn as a duplicate.
      if (incomingSeq == 1 && tracker.lastSeq > 1) {
        final now = _clock();
        final lastReq = _resyncRequestedAt[key];
        if (lastReq == null || now.difference(lastReq) >= resyncStallTimeout) {
          _resyncRequestedAt[key] = now;
          PdaDiagnosticsLog.instance.warn(
            'sync',
            'Session $nodeId/$sessionId seq reset (incoming=1, local=${tracker.lastSeq}); requesting full snapshot',
          );
          onRequestResync?.call(nodeId, sessionId, 0);
        }
        return;
      }
      final decision = tracker.ingestDelta(incomingSeq);
      switch (decision.kind) {
        case DeltaIngestKind.ignoreDuplicate:
          return;
        case DeltaIngestKind.awaitingResync:
          final now = _clock();
          final requestedAt = _resyncRequestedAt[key];
          if (requestedAt == null ||
              now.difference(requestedAt) >= resyncStallTimeout) {
            _resyncRequestedAt[key] = now;
            PdaDiagnosticsLog.instance.warn(
              'sync',
              'Session $nodeId/$sessionId resync stalled (>=${resyncStallTimeout.inSeconds}s); requesting full snapshot',
            );
            onRequestResync?.call(nodeId, sessionId, 0);
          }
          return;
        case DeltaIngestKind.requestResync:
          _resyncRequestedAt[key] = _clock();
          final fromSeq = decision.fromSeq ?? tracker.lastSeq;
          PdaDiagnosticsLog.instance.warn(
            'sync',
            'Session $nodeId/$sessionId delta seq gap (incoming=$incomingSeq, local=${tracker.lastSeq}); requesting catch-up fromSeq=$fromSeq',
          );
          onRequestResync?.call(
            nodeId,
            sessionId,
            fromSeq,
          );
          return;
        case DeltaIngestKind.apply:
          _resyncRequestedAt.remove(key);
          seq = incomingSeq;
      }
    } else {
      seq = existing.lastSeq;
    }

    final rawOps = env.payload['ops'];
    if (rawOps is! List) return;

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
    var appendedNewEntries = 0;
    var header = existing.header;
    var configOptions = existing.configOptions;
    var runtimeState =
        _runtimeStates[key] ?? const PdaSessionRuntimeState();

    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      switch (op['op']) {
        case 'entry_append':
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final entryMap = entryRaw.map((k, v) => MapEntry(k.toString(), v));
            final parsed = HubRemoteTranscriptEntry.fromJson(entryMap);
            _recordEntryAttachments(key, parsed.id, entryMap['attachments']);
            final existingIdx = entries.indexWhere((e) => e.id == parsed.id);
            if (existingIdx >= 0) {
              entries[existingIdx] = parsed;
            } else {
              for (var i = 0; i < entries.length; i++) {
                final prev = entries[i];
                if (prev.isStreaming &&
                    _streamableTextEntryTypes.contains(prev.type)) {
                  entries[i] = prev.copyWith(isStreaming: false);
                }
              }
              entries.add(parsed);
              appendedNewEntries++;
            }
          }
        case 'text_append':
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final isStreaming = op['isStreaming'] as bool?;
          if (entryId != null) {
            final idx = entries.indexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              entries[idx] = entries[idx].copyWith(
                text: '${entries[idx].text}$delta',
                isStreaming: isStreaming ?? entries[idx].isStreaming,
              );
            }
          }
        case 'entry_finalize':
          final entryId = op['entryId'] as String?;
          if (entryId != null) {
            final idx = entries.indexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              final cur = entries[idx];
              if (cur.type == 'local_shell' || cur.type == 'shell_command') {
                final exitCode = op['exitCode'] is num
                    ? (op['exitCode']! as num).toInt()
                    : cur.exitCode;
                final durationMs = op['durationMs'] is num
                    ? (op['durationMs']! as num).toInt()
                    : cur.durationMs;
                entries[idx] = _finalizeLocalShell(
                  cur,
                  exitCode: exitCode,
                  durationMs: durationMs,
                );
              } else {
                entries[idx] = cur.copyWith(isStreaming: false);
              }
            }
          }
        case 'tool_call_patch':
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final idx = entries.lastIndexWhere(
            (e) =>
                (entryId != null && e.id == entryId) ||
                (toolCallId != null && e.toolCallId == toolCallId),
          );
          if (idx >= 0) {
            final cur = entries[idx];
            final termDelta = op['terminalOutputDelta'] as String?;
            var nextOutput = cur.output;
            if (termDelta != null && termDelta.isNotEmpty) {
              nextOutput = '${cur.output ?? ''}$termDelta';
            } else if (op['rawOutput'] is String &&
                (op['rawOutput']! as String).isNotEmpty) {
              nextOutput = op['rawOutput']! as String;
            }
            entries[idx] = cur.copyWith(
              title: op['title'] is String ? op['title']! as String : null,
              status: op['status'] is String ? op['status']! as String : null,
              output: nextOutput,
              isStreaming: op['status'] == 'completed' ||
                      op['status'] == 'failed'
                  ? false
                  : cur.isStreaming,
            );
          }
        case 'config_options_replace':
          final rawOpts = op['configOptions'];
          if (rawOpts is List) {
            configOptions = List<HubRemoteConfigOption>.unmodifiable(
              rawOpts
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (m) => HubRemoteConfigOption.fromJson(
                      m.map((k, v) => MapEntry(k.toString(), v)),
                    ),
                  ),
            );
          }
        case 'commands_replace':
          if (op['commands'] is List) {
            runtimeState = runtimeState.copyWith(
              availableCommands: _parseCommands(op['commands']),
            );
          }
        case 'entry_update':
          final entryId = op['entryId'] as String?;
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final entryMap = entryRaw.map((k, v) => MapEntry(k.toString(), v));
            final parsed = HubRemoteTranscriptEntry.fromJson(entryMap);
            final targetId = entryId ?? parsed.id;
            _recordEntryAttachments(key, targetId, entryMap['attachments']);
            final idx = entries.indexWhere((e) => e.id == targetId);
            if (idx >= 0) {
              entries[idx] = parsed;
            } else {
              entries.add(parsed);
            }
          }
        case 'title_update':
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null && nextTitle.isNotEmpty) {
            header =
                (header ??
                        HubRemoteSession(
                          id: sessionId,
                          nodeId: nodeId,
                          title: nextTitle,
                          agentId: '',
                          status: 'idle',
                        ))
                    .copyWith(
                      title: nextTitle,
                      entryCount: entries.length,
                      updatedAt: DateTime.now().toUtc(),
                    );
          }
        case 'status_update':
          final nextStatus = op['status'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
          final nextActivity = (op['activityState'] as String?)?.trim();
          final nextDetail = op['detail'] as String?;
          final nextStopReason = op['lastStopReason'] as String?;
          if ((nextStatus != null && nextStatus.isNotEmpty) ||
              (nextTitle != null && nextTitle.isNotEmpty)) {
            header =
                (header ??
                        HubRemoteSession(
                          id: sessionId,
                          nodeId: nodeId,
                          title: (nextTitle != null && nextTitle.isNotEmpty)
                              ? nextTitle
                              : 'Remote Session',
                          agentId: '',
                          status: nextStatus ?? 'idle',
                        ))
                    .copyWith(
                      status: (nextStatus != null && nextStatus.isNotEmpty)
                          ? nextStatus
                          : null,
                      title: (nextTitle != null && nextTitle.isNotEmpty)
                          ? nextTitle
                          : null,
                      entryCount: entries.length,
                      updatedAt: DateTime.now().toUtc(),
                    );
          }
          final resolvedActivity = (nextActivity != null && nextActivity.isNotEmpty)
              ? (nextActivity == 'done' ? 'idle' : nextActivity)
              : nextStatus == 'idle'
              ? 'idle'
              : nextStatus == 'error'
              ? 'error'
              : runtimeState.activityState;
          runtimeState = runtimeState.copyWith(
            activityState: resolvedActivity,
            detail: nextDetail,
            clearDetail:
                nextDetail == null &&
                (nextStatus == 'idle' || resolvedActivity == 'idle'),
            lastStopReason: nextStopReason,
          );
          if (nextStatus == 'idle' || nextStatus == 'error') {
            _settleOpenEntries(entries, failed: nextStatus == 'error');
          }
        case 'queue_replace':
          final nextQueue = _parseQueuedPrompts(op['queuedPrompts']);
          final nextPaused = op['isPaused'] == true;
          final nextReason = (op['pauseReason'] as String?)?.trim();
          runtimeState = runtimeState.copyWith(
            queuedPrompts: nextQueue,
            isQueuePaused: nextPaused,
            queuePauseReason: nextPaused ? nextReason : null,
            clearQueuePauseReason: !nextPaused || nextReason == null,
          );
        case 'steer_state_update':
          final nextPhase = (op['phase'] as String?)?.trim();
          final nextBuffered = _parseQueuedPrompts(op['bufferedPrompts']);
          runtimeState = runtimeState.copyWith(
            steerPhase: (nextPhase != null && nextPhase.isNotEmpty)
                ? nextPhase
                : 'idle',
            steerBufferedPrompts: nextBuffered,
          );
        case 'plan_update':
          final rawPlan = op['entries'] ?? op['plan'];
          if (rawPlan is List) {
            final nextPlan = rawPlan
                .whereType<Map<Object?, Object?>>()
                .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                .toList(growable: false);
            runtimeState = runtimeState.copyWith(
              plan: List<Map<String, Object?>>.unmodifiable(nextPlan),
            );
          }
        case 'side_branches_replace':
          if (op['sideBranches'] is List) {
            runtimeState = runtimeState.copyWith(
              sideBranches: PdaSideBranch.listFromJson(op['sideBranches']),
            );
          }
      }
    }

    final nextTotal =
        (existing.totalEntryCount ?? existing.entries.length) +
        appendedNewEntries;
    final effectiveTotal = nextTotal > entries.length
        ? nextTotal
        : entries.length;
    if (header != null && header.entryCount != effectiveTotal) {
      header = header.copyWith(entryCount: effectiveTotal);
    }

    _runtimeStates[key] = runtimeState;
    _mirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      configOptions: configOptions,
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
      totalEntryCount: effectiveTotal,
    );
    onChanged?.call();
  }

  static HubRemoteTranscriptEntry _finalizeLocalShell(
    HubRemoteTranscriptEntry cur, {
    int? exitCode,
    int? durationMs,
  }) => HubRemoteTranscriptEntry(
    id: cur.id,
    type: cur.type,
    timestamp: cur.timestamp,
    text: cur.text,
    isStreaming: false,
    agentId: cur.agentId,
    modelLabel: cur.modelLabel,
    title: cur.title,
    status: cur.status,
    kind: cur.kind,
    command: cur.command,
    output: cur.output,
    toolCallId: cur.toolCallId,
    diffFiles: cur.diffFiles,
    diffs: cur.diffs,
    senderDeviceName: cur.senderDeviceName,
    workingDirectory: cur.workingDirectory,
    stdout: cur.stdout,
    stderr: cur.stderr,
    exitCode: exitCode ?? cur.exitCode,
    isRunning: false,
    sharedWithAgent: cur.sharedWithAgent,
    contextDelivered: cur.contextDelivered,
    durationMs: durationMs ?? cur.durationMs,
    branchId: cur.branchId,
    detached: cur.detached,
    summaryOfBranchId: cur.summaryOfBranchId,
    mergeGroupId: cur.mergeGroupId,
    landedBy: cur.landedBy,
    landedTrace: cur.landedTrace,
  );

  static void _settleOpenEntries(
    List<HubRemoteTranscriptEntry> entries, {
    required bool failed,
  }) {
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.type == 'local_shell' && entry.isRunning) {
        entries[i] = _finalizeLocalShell(entry);
      } else if (entry.type == 'tool_call' &&
          (entry.isStreaming ||
              entry.status == 'in_progress' ||
              entry.status == 'pending')) {
        entries[i] = entry.copyWith(
          isStreaming: false,
          status: failed ? 'failed' : 'completed',
        );
      } else if (entry.isStreaming) {
        entries[i] = entry.copyWith(isStreaming: false);
      }
    }
  }

  /// Handles `approval.requested` / `approval.request`.
  void handleApprovalRequested(HubEnvelope env) {
    final req = HubRemoteApprovalRequest.fromJson(
      env.payload,
      fallbackNodeId: env.nodeId ?? '',
    );
    if (req.approvalId.isEmpty || req.nodeId.isEmpty || req.sessionId.isEmpty) {
      return;
    }
    final key = mirrorKey(req.nodeId, req.sessionId);
    final existing =
        _mirrors[key] ??
        RemoteSessionMirror(
          nodeId: req.nodeId,
          sessionId: req.sessionId,
          header: findKnownSessionHeader?.call(req.nodeId, req.sessionId),
          isSubscribed: true,
        );
    final filtered = existing.pendingApprovals
        .where((a) => a.approvalId != req.approvalId)
        .toList();
    filtered.add(req);
    _mirrors[key] = existing.copyWith(
      pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(filtered),
    );
    onChanged?.call();
  }

  /// Handles `approval.resolved` across all mirrors.
  void handleApprovalResolved(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?) ?? '';
    if (approvalId.isEmpty) return;
    var changed = false;
    for (final entry in _mirrors.entries.toList()) {
      final before = entry.value.pendingApprovals;
      final after = before
          .where((a) => a.approvalId != approvalId)
          .toList(growable: false);
      if (after.length != before.length) {
        _mirrors[entry.key] = entry.value.copyWith(pendingApprovals: after);
        changed = true;
      }
    }
    if (changed) {
      onChanged?.call();
    }
  }

  /// Marks `(nodeId, sessionId)` as loading older entries.
  void setLoadingMoreBefore(
    String nodeId,
    String sessionId, {
    required bool loading,
    String? error,
  }) {
    final key = mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;
    _mirrors[key] = cur.copyWith(
      loadingMoreBefore: loading,
      loadMoreError: error,
      clearLoadMoreError: error == null,
    );
    onChanged?.call();
  }

  /// Prepends a deduplicated reverse-chronological page returned by
  /// `session.entries.page`.
  void prependOlderPage(
    String nodeId,
    String sessionId,
    RemoteSessionEntriesPage page,
  ) {
    final key = mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;
    final existingIds = <String>{
      for (final e in cur.entries)
        if (e.id.isNotEmpty) e.id,
    };
    for (final raw in page.rawEntries) {
      final id = (raw['id'] as String?) ?? '';
      _recordEntryAttachments(key, id, raw['attachments']);
    }
    final prepended = <HubRemoteTranscriptEntry>[
      for (final e in page.entries)
        if (e.id.isEmpty || !existingIds.contains(e.id)) e,
    ];
    _mirrors[key] = cur.copyWith(
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(<HubRemoteTranscriptEntry>[
        ...prepended,
        ...cur.entries,
      ]),
      hasMoreBefore: page.hasMoreBefore,
      oldestSeq: page.oldestSeq,
      clearOldestSeq: page.oldestSeq == null,
      totalEntryCount: page.totalEntryCount ?? cur.totalEntryCount,
      loadingMoreBefore: false,
      clearLoadMoreError: true,
    );
    onChanged?.call();
  }
}
