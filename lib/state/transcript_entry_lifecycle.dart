import 'package:polyglot_core/polyglot_core.dart';

/// Single Source of Truth for transcript entry active-state detection and
/// terminal settlement across live mirrors, inventory sync, local persistence,
/// and cold-restart hydration.
///
/// Classification is structural (`isStreaming`, `isRunning`, or active `status`
/// values) rather than an ad-hoc allowlist of entry types so newly introduced
/// long-running entry types (like `compaction` or future async operations)
/// automatically participate in Stop-button visibility and terminal settlement.

/// Known Hub Protocol transcript entry types (used by exhaustive invariant tests).
const Set<String> kKnownTranscriptEntryTypes = <String>{
  'user_prompt',
  'user',
  'assistant_message',
  'agent_message',
  'assistant',
  'thought',
  'agent_thought',
  'tool_call',
  'local_shell',
  'shell_command',
  'compaction',
  'child_completion',
  'provider_handoff',
  'system',
  'error',
};

/// Entry `status` values representing an unfinished / actively executing item.
const Set<String> kActiveEntryStatuses = <String>{
  'in_progress',
  'inprogress',
  'pending',
  'running',
  'streaming',
};

/// Session header `status` values representing an active (in-flight) turn.
const Set<String> kActiveSessionStatuses = <String>{
  'running',
  'connecting',
  'needs_permission',
};

/// Session header `status` values representing a settled terminal state.
const Set<String> kTerminalSessionStatuses = <String>{
  'idle',
  'error',
  'cancelled',
  'canceled',
};

/// How an active transcript entry should be settled when a turn/session ends
/// or restores from cold storage.
enum EntrySettleMode {
  /// Session returned cleanly to `idle`.
  completed,

  /// Session ended in `error` or peer disconnected unexpectedly.
  failed,

  /// Persisted local transcript restored after app kill/restart with no live peer.
  coldRestore,
}

/// Returns `true` when [status] denotes a non-terminal active lifecycle state.
bool isActiveEntryStatus(String? status) {
  if (status == null) return false;
  final normalized = status.trim().toLowerCase();
  return kActiveEntryStatuses.contains(normalized);
}

/// Returns `true` when [status] denotes an active session header state.
bool isActiveSessionStatus(String? status) {
  if (status == null) return false;
  return kActiveSessionStatuses.contains(status.trim().toLowerCase());
}

/// Returns `true` when [status] denotes a settled terminal session header state.
bool isTerminalSessionStatus(String? status) {
  if (status == null) return false;
  return kTerminalSessionStatuses.contains(status.trim().toLowerCase());
}

/// Returns `true` when [entry] belongs to the canonical active mainline
/// (not detached history and not isolated to a side branch).
bool isMainlineTranscriptEntry(HubRemoteTranscriptEntry entry) =>
    !entry.detached &&
    (entry.branchId == null || entry.branchId!.trim().isEmpty);

/// Returns `true` when a raw persisted/wire transcript entry belongs to the
/// canonical active mainline.
bool isMainlineRawTranscriptEntry(Map<String, Object?> raw) =>
    raw['detached'] != true &&
    ((raw['branchId'] as String?)?.trim().isEmpty ?? true);

/// Returns `true` for local shell execution entries.
bool isShellTranscriptEntryType(String type) =>
    type == 'local_shell' || type == 'shell_command';

/// Returns `true` for persisted structured child-session completion entries.
bool isChildCompletionTranscriptEntryType(String type) =>
    type == 'child_completion';

/// Returns `true` for standalone entry types that can legitimately remain
/// active while the session header itself is `idle` (manual `/compact` and
/// local `!shell` runs).
bool isIdleRunnableEntryType(String type) =>
    type == 'compaction' || isShellTranscriptEntryType(type);

/// Returns `true` for user-authored prompt / message entries across wire aliases.
bool isUserTranscriptEntryType(String type) {
  final normalized = type.trim().toLowerCase();
  return normalized == 'user_prompt' || normalized == 'user';
}

/// Returns `true` for assistant-authored reply entries across all wire aliases.
bool isAssistantTranscriptEntryType(String type) {
  final normalized = type.trim().toLowerCase();
  return normalized == 'assistant_message' ||
      normalized == 'agent_message' ||
      normalized == 'assistant';
}

/// Returns `true` for thought / reasoning entries.
bool isThoughtTranscriptEntryType(String type) {
  final normalized = type.trim().toLowerCase();
  return normalized == 'thought' || normalized == 'agent_thought';
}

/// Returns `true` when [entry] is a `tool_call` whose `id` or `toolCallId`
/// belongs to [ids].
bool isToolCallMatchingIds(
  HubRemoteTranscriptEntry entry,
  Set<String> ids,
) =>
    ids.isNotEmpty &&
    entry.type == 'tool_call' &&
    (ids.contains(entry.id) ||
        (entry.toolCallId != null && ids.contains(entry.toolCallId!)));

/// Returns `true` if a parsed [HubRemoteTranscriptEntry] is still active
/// (streaming, running, or carrying a non-terminal active `status`).
bool isTranscriptEntryActive(HubRemoteTranscriptEntry entry) =>
    entry.isStreaming || entry.isRunning || isActiveEntryStatus(entry.status);

/// Returns `true` if [entry] is an active canonical mainline entry.
bool isActiveMainlineTranscriptEntry(HubRemoteTranscriptEntry entry) =>
    isMainlineTranscriptEntry(entry) && isTranscriptEntryActive(entry);

/// Returns `true` if [entry] is an actively executing compaction entry.
bool isCompactionEntryActive(HubRemoteTranscriptEntry entry) =>
    entry.type == 'compaction' && isTranscriptEntryActive(entry);

/// Returns `true` if [entry] is an actively executing canonical mainline
/// compaction entry.
bool isMainlineCompactionEntryActive(HubRemoteTranscriptEntry entry) =>
    isMainlineTranscriptEntry(entry) && isCompactionEntryActive(entry);

/// Returns `true` if a raw persisted/wire transcript entry map is still active.
bool isRawTranscriptEntryActive(Map<String, Object?> raw) {
  if (raw['isStreaming'] == true || raw['isRunning'] == true) {
    return true;
  }
  final rawStatus = raw['status'];
  if (rawStatus is String && isActiveEntryStatus(rawStatus)) {
    return true;
  }
  final type = (raw['type'] as String?) ?? '';
  if (isThoughtTranscriptEntryType(type) &&
      raw.containsKey('startedAt') &&
      raw['completedAt'] == null) {
    return true;
  }
  return false;
}

/// Returns `true` if a raw `usage` payload explicitly specifies either the
/// camelCase `compactionInProgress` or snake_case `compaction_in_progress` key.
bool hasUsageCompactionFlag(Object? rawUsage) =>
    rawUsage is Map &&
    (rawUsage.containsKey('compactionInProgress') ||
        rawUsage.containsKey('compaction_in_progress'));

/// Returns `true` if a raw `usage` payload marks compaction in progress via
/// either `compactionInProgress` or `compaction_in_progress`.
bool isUsageCompactionInProgress(Object? rawUsage) =>
    rawUsage is Map &&
    (rawUsage['compactionInProgress'] == true ||
        rawUsage['compaction_in_progress'] == true);

/// Returns a settled copy of [entry] if it is active; returns [entry] unchanged
/// if it is already in a terminal state.
HubRemoteTranscriptEntry settleTranscriptEntry(
  HubRemoteTranscriptEntry entry, {
  required EntrySettleMode mode,
}) {
  if (!isTranscriptEntryActive(entry)) return entry;
  final nextStatus = isActiveEntryStatus(entry.status)
      ? (mode == EntrySettleMode.completed ? 'completed' : 'failed')
      : entry.status;
  final existingError = entry.error?.trim() ?? '';
  final nextError =
      (entry.type == 'compaction' &&
          mode != EntrySettleMode.completed &&
          existingError.isEmpty)
      ? (mode == EntrySettleMode.coldRestore
            ? 'Compaction interrupted by app restart.'
            : 'Compaction interrupted before completion.')
      : entry.error;
  if (!entry.isRunning) {
    return entry.copyWith(
      isStreaming: false,
      status: nextStatus,
      error: nextError,
      updateError: true,
    );
  }
  return HubRemoteTranscriptEntry(
    id: entry.id,
    type: entry.type,
    timestamp: entry.timestamp,
    text: entry.text,
    isStreaming: false,
    agentId: entry.agentId,
    modelLabel: entry.modelLabel,
    title: entry.title,
    status: nextStatus,
    kind: entry.kind,
    command: entry.command,
    output: entry.output,
    error: nextError,
    toolCallId: entry.toolCallId,
    rawInput: entry.rawInput,
    diffFiles: entry.diffFiles,
    diffs: entry.diffs,
    senderDeviceName: entry.senderDeviceName,
    workingDirectory: entry.workingDirectory,
    stdout: entry.stdout,
    stderr: entry.stderr,
    exitCode: entry.exitCode,
    isRunning: false,
    sharedWithAgent: entry.sharedWithAgent,
    contextDelivered: entry.contextDelivered,
    durationMs: entry.durationMs,
    branchId: entry.branchId,
    detached: entry.detached,
    summaryOfBranchId: entry.summaryOfBranchId,
    mergeGroupId: entry.mergeGroupId,
    landedBy: entry.landedBy,
    landedTrace: entry.landedTrace,
    turnMeta: entry.turnMeta,
  );
}

/// Settles active entries in [entries] in-place.
///
/// By default only canonical mainline entries are settled so mainline turn
/// completion never clobbers concurrently running side-branch entries or
/// mutates detached history. Pass [includeSideBranches] / [includeDetached]
/// on full disconnect or cold-restart hydration, and [preserveIdleRunnable]
/// when settling stale turn entries on a routine `idle -> idle` inventory sync
/// so standalone idle-initiated compaction or `!shell` runs stay intact.
bool settleOpenTranscriptEntries(
  List<HubRemoteTranscriptEntry> entries, {
  required EntrySettleMode mode,
  bool includeSideBranches = false,
  bool includeDetached = false,
  bool preserveIdleRunnable = false,
  Set<String> excludedToolCallIds = const <String>{},
}) {
  var changed = false;
  for (var i = 0; i < entries.length; i++) {
    final cur = entries[i];
    if (!includeDetached && cur.detached) continue;
    if (!includeSideBranches &&
        cur.branchId != null &&
        cur.branchId!.trim().isNotEmpty) {
      continue;
    }
    if (preserveIdleRunnable && isIdleRunnableEntryType(cur.type)) continue;
    if (isToolCallMatchingIds(cur, excludedToolCallIds)) {
      continue;
    }
    if (!isTranscriptEntryActive(cur)) continue;
    entries[i] = settleTranscriptEntry(cur, mode: mode);
    changed = true;
  }
  return changed;
}

/// Settles a raw mutable transcript entry map in-place. Returns `true` if any
/// field was modified.
bool settleRawTranscriptEntryInPlace(
  Map<String, Object?> raw, {
  required EntrySettleMode mode,
  String? nowIso,
}) {
  if (!isRawTranscriptEntryActive(raw)) return false;
  var changed = false;
  if (raw['isStreaming'] == true) {
    raw['isStreaming'] = false;
    changed = true;
  }
  if (raw['isRunning'] == true) {
    raw['isRunning'] = false;
    changed = true;
  }
  final rawStatus = raw['status'];
  if (rawStatus is String && isActiveEntryStatus(rawStatus)) {
    raw['status'] = mode == EntrySettleMode.completed ? 'completed' : 'failed';
    changed = true;
    final type = (raw['type'] as String?) ?? '';
    if (type == 'compaction' && mode != EntrySettleMode.completed) {
      final existingErr = (raw['error'] as String?)?.trim() ?? '';
      if (existingErr.isEmpty) {
        raw['error'] = mode == EntrySettleMode.coldRestore
            ? 'Compaction interrupted by app restart.'
            : 'Compaction interrupted before completion.';
      }
    }
  }
  final type = (raw['type'] as String?) ?? '';
  if (isThoughtTranscriptEntryType(type) &&
      raw.containsKey('startedAt') &&
      raw['completedAt'] == null) {
    raw['completedAt'] = nowIso ?? DateTime.now().toUtc().toIso8601String();
    changed = true;
  }
  return changed;
}

/// Settles active raw transcript entries in [entries] in-place.
///
/// Defaults to canonical mainline entries so mainline turn settlement never
/// clobbers concurrently running side branches. Pass [includeSideBranches] /
/// [includeDetached] for full disconnect or cold-restart hydration.
bool settleOpenRawTranscriptEntries(
  List<Map<String, Object?>> entries, {
  required EntrySettleMode mode,
  String? nowIso,
  bool includeSideBranches = false,
  bool includeDetached = false,
}) {
  var changed = false;
  for (final entry in entries) {
    if (!includeDetached && entry['detached'] == true) continue;
    final bid = (entry['branchId'] as String?)?.trim() ?? '';
    if (!includeSideBranches && bid.isNotEmpty) continue;
    if (settleRawTranscriptEntryInPlace(entry, mode: mode, nowIso: nowIso)) {
      changed = true;
    }
  }
  return changed;
}

/// Clears transient live-only fields (`compactionInProgress`, `liveTps`) from a
/// copied usage map prior to cold-restore hydration or terminal settlement.
Map<String, Object?>? settleUsageForTerminalState(Map<String, Object?>? usage) {
  if (usage == null) return null;
  final copy = Map<String, Object?>.of(usage);
  copy['compactionInProgress'] = false;
  if (copy.containsKey('compaction_in_progress')) {
    copy['compaction_in_progress'] = false;
  }
  copy.remove('liveTps');
  return copy;
}
