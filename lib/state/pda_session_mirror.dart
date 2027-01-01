import 'dart:collection';
import 'dart:math' as math;

import 'package:polyglot_core/polyglot_core.dart';

import 'branch_entry_index.dart';
import 'local_session_record.dart';
import 'pda_attachments.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';
import 'pda_remote_catalog_state.dart';
import 'pda_session_mirror_models.dart';
import 'streaming_delta_coalescer.dart';
import 'tool_call_normalizer.dart';
import 'transcript_entry_lifecycle.dart';

export 'pda_remote_catalog_state.dart';
export 'pda_session_mirror_models.dart';
export 'streaming_delta_coalescer.dart'
    show PdaMirrorChangeEvent, kDefaultStreamingCoalesceWindow;
export 'transcript_entry_lifecycle.dart';

part 'pda_session_mirror_background.dart';
part 'pda_session_mirror_reducer.dart';

/// Maximum number of inactive, idle session mirrors kept warm in RAM for fast
/// back-and-forth navigation before LRU eviction reclaims the oldest mirrors.
const int kDefaultMaxInactiveMirrors = 3;

/// Maximum combined transcript entries retained across all inactive, idle
/// session mirrors before LRU eviction reclaims the oldest mirrors.
///
/// Caps permanent heap growth from multi-thousand-entry sessions (e.g. 3,300+
/// entries per chat) while keeping several normal-sized chats warm.
const int kDefaultMaxInactiveMirrorEntries = 2000;

/// Maximum number of transcript entries materialized in the initial tail
/// window when opening a local on-device session (Track B2 local pagination).
const int kLocalInitialSnapshotPageSize = 80;

/// Default page size when prepending older local session transcript entries
/// via `loadOlderEntries`.
const int kLocalOlderEntriesPageSize = 60;

/// Pure-Dart remote session mirror store for Polyglot PDA (ADR 0011).
///
/// Tracks per-session snapshots, ordered `session.delta` updates guarded by
/// [SessionSyncTracker], pending remote approvals (`approval.requested` /
/// `approval.resolved`), and paginated reverse-chronological history without
/// coupling to any Flutter UI or desktop `SessionController`.
final class PdaSessionMirrorStore {
  PdaSessionMirrorStore({
    this.findKnownSessionHeader,
    this.isLocalNode,
    this.onRequestResync,
    this.onChanged,
    this.onMirrorChanged,
    this.onRemoteSnapshotSynced,
    this.onRunningDetailSignal,
    this.onApprovalReassemblerSeeded,
    this.onApprovalResolved,
    Duration streamingCoalesceWindow = kDefaultStreamingCoalesceWindow,
    DateTime Function()? clock,
    this.resyncStallTimeout = const Duration(seconds: 3),
    this.maxInactiveMirrors = kDefaultMaxInactiveMirrors,
    this.maxInactiveMirrorEntries = kDefaultMaxInactiveMirrorEntries,
    this.localInitialSnapshotPageSize = kLocalInitialSnapshotPageSize,
  }) : _clock = clock ?? DateTime.now {
    _coalescer = StreamingDeltaCoalescer(
      window: streamingCoalesceWindow,
      onFlush: _emitChange,
    );
  }

  final HubRemoteSession? Function(String nodeId, String sessionId)?
  findKnownSessionHeader;
  final bool Function(String nodeId)? isLocalNode;
  final void Function(String nodeId, String sessionId, int fromSeq)?
  onRequestResync;
  final void Function()? onChanged;
  final void Function(PdaMirrorChangeEvent event)? onMirrorChanged;
  final void Function(
    String sessionKey,
    String nodeId,
    String sessionId,
    PdaRemoteSessionCatalogOverlay overlay,
  )?
  onRemoteSnapshotSynced;
  final void Function(String sessionKey, PdaRunningDetailSignal signal)?
  onRunningDetailSignal;
  final void Function(
    String sessionKey,
    String approvalId,
    EntryDetailReassembler reassembler,
  )?
  onApprovalReassemblerSeeded;
  final void Function(String sessionKey, String approvalId)? onApprovalResolved;
  final DateTime Function() _clock;
  late final StreamingDeltaCoalescer _coalescer;

  bool _isLocalEngineNode(String nodeId) {
    final check = isLocalNode;
    if (check != null) return check(nodeId);
    return nodeId == 'android-local';
  }

  void _emitChange(PdaMirrorChangeEvent event) {
    onMirrorChanged?.call(event);
    onChanged?.call();
  }

  /// Cancels any pending streaming delta coalesce timers cleanly.
  void dispose() => _coalescer.dispose();

  /// Maximum duration a session may remain stuck in `awaitingResync` while
  /// newer out-of-order `session.delta` frames arrive before escalating to a
  /// full `session.snapshot` (`fromSeq == 0`) recovery request.
  final Duration resyncStallTimeout;

  /// Maximum number of inactive, idle mirrors kept warm in RAM.
  final int maxInactiveMirrors;

  /// Maximum total transcript entries retained across all inactive, idle
  /// mirrors before LRU eviction reclaims the oldest mirrors.
  final int maxInactiveMirrorEntries;

  /// Initial tail window size materialized when opening a local session.
  final int localInitialSnapshotPageSize;

  final Map<String, RemoteSessionMirror> _mirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, PdaSessionRuntimeState> _runtimeStates =
      <String, PdaSessionRuntimeState>{};
  final Map<String, SessionSyncTracker> _trackers =
      <String, SessionSyncTracker>{};
  final Map<String, DateTime> _resyncRequestedAt = <String, DateTime>{};
  final Map<String, Map<String, List<PdaEntryAttachmentSummary>>>
  _entryAttachments = <String, Map<String, List<PdaEntryAttachmentSummary>>>{};
  final Map<String, Map<String, PdaChildCompletionEntry>>
  _entryChildCompletions = <String, Map<String, PdaChildCompletionEntry>>{};
  final Map<String, BranchEntryIndex> _branchEntryIndices =
      <String, BranchEntryIndex>{};
  final Map<String, PdaRemoteSessionCatalogOverlay> _catalogOverlays =
      <String, PdaRemoteSessionCatalogOverlay>{};
  final Map<String, Map<String, TextSliceReassembler>> _proseReassemblers =
      <String, Map<String, TextSliceReassembler>>{};
  final Map<String, int> _activeSessionRefCounts = <String, int>{};
  final LinkedHashSet<String> _lruOrder = LinkedHashSet<String>();

  void _touchLru(String key) {
    _lruOrder.remove(key);
    _lruOrder.add(key);
  }

  /// Increments the active-screen refcount for `(nodeId, sessionId)` so LRU
  /// and memory pressure eviction never reclaim a session while at least one
  /// mounted screen displays it.
  void markSessionActive(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    _activeSessionRefCounts[key] = (_activeSessionRefCounts[key] ?? 0) + 1;
    _touchLru(key);
  }

  /// Decrements the active-screen refcount for `(nodeId, sessionId)` (removing
  /// protection once it reaches `0`) while refreshing its recency in the LRU
  /// order if its mirror is still cached.
  void markSessionInactive(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final current = _activeSessionRefCounts[key];
    if (current != null) {
      if (current <= 1) {
        _activeSessionRefCounts.remove(key);
      } else {
        _activeSessionRefCounts[key] = current - 1;
      }
    }
    if (_mirrors.containsKey(key)) {
      _touchLru(key);
    } else {
      _lruOrder.remove(key);
    }
  }

  /// Returns `true` when `(nodeId, sessionId)` has at least one active screen
  /// reference.
  bool isSessionActive(String nodeId, String sessionId) =>
      (_activeSessionRefCounts[mirrorKey(nodeId, sessionId)] ?? 0) > 0;

  /// Returns the current active-screen refcount for `(nodeId, sessionId)`.
  int activeSessionRefCount(String nodeId, String sessionId) =>
      _activeSessionRefCounts[mirrorKey(nodeId, sessionId)] ?? 0;

  bool _isProtectedFromEviction(
    String key,
    RemoteSessionMirror mirror,
    PdaSessionRuntimeState rt,
  ) {
    if ((_activeSessionRefCounts[key] ?? 0) > 0) return true;

    // Never evict sessions with pending approvals or user questions.
    if (mirror.pendingApprovals.isNotEmpty) return true;
    final header = mirror.header;
    if (header != null &&
        (header.hasPendingPermission || header.hasPendingQuestion)) {
      return true;
    }

    // Never evict running, connecting, syncing, steering, or compacting sessions.
    final normalizedStatus = mirror.status.trim().toLowerCase();
    if (isActiveSessionStatus(normalizedStatus) ||
        normalizedStatus == 'needspermission') {
      return true;
    }
    if (_trackers[key]?.awaitingResync ?? false) return true;
    final activity = rt.activityState.trim().toLowerCase();
    if (activity == 'thinking' ||
        activity == 'working' ||
        activity == 'talking') {
      return true;
    }
    if (rt.isSteering || rt.compactionInProgress) return true;

    // Never evict sessions with queued prompts or paused queues in flight.
    if (rt.hasQueuedWork) return true;
    if (header != null && header.queuedPromptCount > 0) return true;

    // Never evict sessions with running side branches or background tasks.
    if (rt.sideBranches.any((b) => b.isRunning)) return true;
    if (rt.hasRunningBackgroundTasks) return true;

    // Never evict sessions with in-flight pagination or open active entries.
    if (mirror.loadingMoreBefore) return true;
    for (var i = mirror.entries.length - 1; i >= 0; i--) {
      if (isTranscriptEntryActive(mirror.entries[i])) return true;
    }

    return false;
  }

  void _evictMirrorByKeySilent(String key) {
    _mirrors.remove(key);
    _runtimeStates.remove(key);
    _trackers.remove(key);
    _resyncRequestedAt.remove(key);
    _entryAttachments.remove(key);
    _entryChildCompletions.remove(key);
    _branchEntryIndices.remove(key);
    _catalogOverlays.remove(key);
    _proseReassemblers.remove(key);
    _lruOrder.remove(key);
  }

  /// Evicts the least-recently-used eligible inactive mirrors until both the
  /// inactive mirror count and combined inactive transcript entry count fit
  /// within [maxMirrors] and [maxEntries].
  ///
  /// Eviction is silent (does not emit synchronous UI notifications) so it is
  /// safe to invoke inside widget disposal (`leaveSession`) and OS memory
  /// pressure callbacks. Returns the evicted session descriptors so callers can
  /// clear auxiliary managers (`PdaRemoteDetailManager`).
  List<({String nodeId, String sessionId, String key})> evictInactiveMirrors({
    int? maxMirrors,
    int? maxEntries,
    String? excludeKey,
  }) {
    final mirrorBudget = maxMirrors ?? maxInactiveMirrors;
    final entryBudget = maxEntries ?? maxInactiveMirrorEntries;

    final candidates = <({String key, RemoteSessionMirror mirror})>[];
    var totalInactiveEntries = 0;

    for (final key in _lruOrder.toList(growable: false)) {
      if (excludeKey != null && key == excludeKey) continue;
      final mirror = _mirrors[key];
      if (mirror == null) {
        _lruOrder.remove(key);
        continue;
      }
      final rt = _runtimeStates[key] ?? const PdaSessionRuntimeState();
      if (_isProtectedFromEviction(key, mirror, rt)) continue;
      candidates.add((key: key, mirror: mirror));
      totalInactiveEntries += mirror.entries.length;
    }

    for (final entry in _mirrors.entries) {
      if (excludeKey != null && entry.key == excludeKey) continue;
      if (_lruOrder.contains(entry.key)) continue;
      final rt = _runtimeStates[entry.key] ?? const PdaSessionRuntimeState();
      if (_isProtectedFromEviction(entry.key, entry.value, rt)) continue;
      candidates.insert(0, (key: entry.key, mirror: entry.value));
      totalInactiveEntries += entry.value.entries.length;
    }

    var remainingCount = candidates.length;
    final evicted = <({String nodeId, String sessionId, String key})>[];
    for (final candidate in candidates) {
      if (remainingCount <= mirrorBudget &&
          totalInactiveEntries <= entryBudget) {
        break;
      }
      final key = candidate.key;
      final mirror = candidate.mirror;
      _evictMirrorByKeySilent(key);
      evicted.add((
        nodeId: mirror.nodeId,
        sessionId: mirror.sessionId,
        key: key,
      ));
      remainingCount--;
      totalInactiveEntries -= mirror.entries.length;
    }
    return evicted;
  }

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

  /// Returns the persisted structured `child_completion` record associated with
  /// transcript entry [entryId] inside `(nodeId, sessionId)`, if any.
  PdaChildCompletionEntry? childCompletionForEntry(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _entryChildCompletions[mirrorKey(nodeId, sessionId)]?[entryId];

  /// Returns an immutable map of persisted `child_completion` records keyed by
  /// transcript entry ID for `(nodeId, sessionId)`.
  ///
  /// The returned map reference only changes when a `child_completion` entry is
  /// added, updated, or replaced so timeline memoization can compare via
  /// `identical()`.
  Map<String, PdaChildCompletionEntry> childCompletionEntriesFor(
    String nodeId,
    String sessionId,
  ) =>
      _entryChildCompletions[mirrorKey(nodeId, sessionId)] ??
      const <String, PdaChildCompletionEntry>{};

  void _replaceEntryChildCompletions(
    String key,
    Map<String, PdaChildCompletionEntry> next,
  ) {
    if (next.isEmpty) {
      _entryChildCompletions.remove(key);
    } else {
      _entryChildCompletions[key] =
          Map<String, PdaChildCompletionEntry>.unmodifiable(next);
    }
  }

  void _recordEntryChildCompletion(
    String key,
    String entryId,
    Map<String, Object?> rawEntry,
  ) {
    if (entryId.isEmpty) return;
    final parsed = rawEntry['type'] == 'child_completion'
        ? PdaChildCompletionEntry.tryFromJson(rawEntry)
        : null;
    final existing = _entryChildCompletions[key];
    if (parsed == null) {
      if (existing != null && existing.containsKey(entryId)) {
        final copy = Map<String, PdaChildCompletionEntry>.of(existing)
          ..remove(entryId);
        _replaceEntryChildCompletions(key, copy);
      }
      return;
    }
    final copy = existing == null
        ? <String, PdaChildCompletionEntry>{}
        : Map<String, PdaChildCompletionEntry>.of(existing);
    copy[entryId] = parsed;
    _entryChildCompletions[key] =
        Map<String, PdaChildCompletionEntry>.unmodifiable(copy);
  }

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

  /// Returns the ADR 0007 remote catalog overlay for `(nodeId, sessionId)`, or
  /// `null` for local sessions and unpopulated mirrors.
  PdaRemoteSessionCatalogOverlay? catalogOverlayFor(
    String nodeId,
    String sessionId,
  ) => _catalogOverlays[mirrorKey(nodeId, sessionId)];

  /// Returns the ADR 0007 catalog overlay keyed by `mirrorKey(nodeId, sessionId)`.
  PdaRemoteSessionCatalogOverlay? catalogOverlayByKey(String sessionKey) =>
      _catalogOverlays[sessionKey];

  /// Returns current transcript entries keyed by `mirrorKey(nodeId, sessionId)`.
  List<HubRemoteTranscriptEntry>? entriesByKey(String sessionKey) =>
      _mirrors[sessionKey]?.entries;

  /// Applies an updated transcript entry list + remote catalog overlay produced
  /// by [PdaRemoteDetailManager] (on-demand detail load, stale/error mark, or
  /// approval detail pagination).
  void applyRemoteDetailUpdate(
    String sessionKey,
    List<HubRemoteTranscriptEntry> entries,
    PdaRemoteSessionCatalogOverlay overlay,
  ) {
    final cur = _mirrors[sessionKey];
    if (cur == null) return;
    _catalogOverlays[sessionKey] = overlay;
    final entriesChanged = !identical(entries, cur.entries);
    if (entriesChanged) {
      _mirrors[sessionKey] = cur.copyWith(entries: entries);
      _rebuildBranchIndex(sessionKey, entries);
    }
    _coalescer.flushStructural(
      nodeId: cur.nodeId,
      sessionId: cur.sessionId,
    );
  }

  /// Records a single-flight `session.subscribe` deadline/protocol error
  /// without automatic retries (`ADR 0007 §4.3`).
  void handleSubscribeFailure(String nodeId, String sessionId, String error) {
    final key = mirrorKey(nodeId, sessionId);
    final prevOverlay =
        _catalogOverlays[key] ?? const PdaRemoteSessionCatalogOverlay();
    _catalogOverlays[key] = prevOverlay.copyWith(subscribeError: error);
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Returns tracked ADR 0007 side branches for `(nodeId, sessionId)`.
  List<PdaSideBranch> sideBranchesFor(String nodeId, String sessionId) =>
      runtimeStateFor(nodeId, sessionId).sideBranches;

  /// Returns an immutable per-`branchId` map of non-detached side-branch
  /// transcript entries for `(nodeId, sessionId)`. Unchanged branches keep
  /// `identical()` list references across deltas.
  Map<String, List<HubRemoteTranscriptEntry>> branchEntriesMapFor(
    String nodeId,
    String sessionId,
  ) =>
      _branchEntryIndices[mirrorKey(nodeId, sessionId)]?.entriesByBranch ??
      const <String, List<HubRemoteTranscriptEntry>>{};

  /// Returns cached non-detached transcript entries for [branchId] in $O(1)$.
  List<HubRemoteTranscriptEntry> branchEntriesFor(
    String nodeId,
    String sessionId,
    String branchId,
  ) =>
      _branchEntryIndices[mirrorKey(nodeId, sessionId)]?.entriesFor(branchId) ??
      const <HubRemoteTranscriptEntry>[];

  BranchEntryIndex _branchIndexFor(String key) =>
      _branchEntryIndices.putIfAbsent(key, BranchEntryIndex.new);

  void _rebuildBranchIndex(
    String key,
    List<HubRemoteTranscriptEntry> entries,
  ) {
    _branchIndexFor(key).replaceAll(entries);
  }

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
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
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
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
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
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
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
    final detachedBgIds = rt.runningBackgroundToolCallIds;
    HubRemoteTranscriptEntry? activeCompaction;
    HubRemoteTranscriptEntry? activeTool;
    HubRemoteTranscriptEntry? activeShell;
    HubRemoteTranscriptEntry? streamingEntry;
    HubRemoteTranscriptEntry? otherActiveEntry;
    for (var i = entries.length - 1; i >= 0; i--) {
      final e = entries[i];
      if (!isActiveMainlineTranscriptEntry(e)) continue;
      if (isToolCallMatchingIds(e, detachedBgIds)) {
        continue;
      }
      if (activeCompaction == null && isMainlineCompactionEntryActive(e)) {
        activeCompaction = e;
      } else if (activeTool == null && e.type == 'tool_call') {
        activeTool = e;
      } else if (activeShell == null && isShellTranscriptEntryType(e.type)) {
        activeShell = e;
      } else if (streamingEntry == null && e.isStreaming) {
        streamingEntry = e;
      } else {
        otherActiveEntry ??= e;
      }
      if (activeCompaction != null &&
          activeTool != null &&
          activeShell != null &&
          streamingEntry != null) {
        break;
      }
    }

    final activity = rt.activityState.toLowerCase();
    final isCompacting = rt.compactionInProgress || activeCompaction != null;
    final isRunning =
        status == 'running' ||
        activity == 'thinking' ||
        activity == 'working' ||
        activity == 'talking' ||
        isCompacting ||
        activeTool != null ||
        activeShell != null ||
        streamingEntry != null ||
        otherActiveEntry != null;

    if (isRunning) {
      if (isCompacting) {
        return PdaResolvedRunStatus(
          phase: PdaRunPhase.working,
          label: 'Compacting context…',
          detail: rt.detail,
          queuedCount: queuedCount,
        );
      }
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
    _touchLru(key);
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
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

  static String _nodeIdFromMirrorKey(String key) {
    final sep = key.indexOf('::');
    return sep > 0 ? key.substring(0, sep) : '';
  }

  /// Marks tracked remote mirrors for `fromSeq` catch-up after a Hub reconnect.
  ///
  /// Mirrors belonging to [excludeIdentity] / [excludeNodeId] (e.g.
  /// `android-local` and its paired device ID) are skipped because in-process
  /// local sessions do not traverse the remote Relay Hub.
  void beginReconnectResyncAll({
    String? excludeNodeId,
    LocalNodeIdentity? excludeIdentity,
    bool Function(String nodeId)? excludeNodePredicate,
  }) {
    final now = _clock();
    final identity =
        excludeIdentity ??
        ((excludeNodeId != null && excludeNodeId.isNotEmpty)
            ? LocalNodeIdentity(localEngineNodeId: excludeNodeId)
            : null);
    for (final entry in _trackers.entries) {
      final nodeId = _nodeIdFromMirrorKey(entry.key);
      if (identity != null && identity.matchesExplicit(nodeId)) {
        continue;
      }
      if (excludeNodePredicate != null && excludeNodePredicate(nodeId)) {
        continue;
      }
      entry.value.beginReconnectResync();
      _resyncRequestedAt[entry.key] = now;
    }
  }

  /// Marks only mirrors belonging to [nodeId] as awaiting catch-up resync
  /// (used when a peer-pinned direct link drops while Relay WS is offline).
  void beginReconnectResyncForNode(String nodeId) {
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty) return;
    final now = _clock();
    for (final entry in _trackers.entries) {
      if (_nodeIdFromMirrorKey(entry.key) != cleanNodeId) continue;
      entry.value.beginReconnectResync();
      _resyncRequestedAt[entry.key] = now;
    }
  }

  /// Clears only remote mirrors, preserving [localIdentity] / [localNodeId]
  /// mirrors across Relay Hub disconnects/unpair cycles.
  void clearRemoteMirrors({
    String localNodeId = 'android-local',
    LocalNodeIdentity? localIdentity,
  }) {
    final identity =
        localIdentity ?? LocalNodeIdentity(localEngineNodeId: localNodeId);
    bool isRemoteKey(String k) =>
        !identity.matchesExplicit(_nodeIdFromMirrorKey(k));
    _mirrors.removeWhere((k, _) => isRemoteKey(k));
    _runtimeStates.removeWhere((k, _) => isRemoteKey(k));
    _trackers.removeWhere((k, _) => isRemoteKey(k));
    _resyncRequestedAt.removeWhere((k, _) => isRemoteKey(k));
    _entryAttachments.removeWhere((k, _) => isRemoteKey(k));
    _entryChildCompletions.removeWhere((k, _) => isRemoteKey(k));
    _branchEntryIndices.removeWhere((k, _) => isRemoteKey(k));
    _catalogOverlays.removeWhere((k, _) => isRemoteKey(k));
    _proseReassemblers.removeWhere((k, _) => isRemoteKey(k));
    _activeSessionRefCounts.removeWhere((k, _) => isRemoteKey(k));
    _lruOrder.removeWhere(isRemoteKey);
    _coalescer.flushStructural(preserveNodeId: identity.localEngineNodeId);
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
    _entryChildCompletions.clear();
    _branchEntryIndices.clear();
    _catalogOverlays.clear();
    _proseReassemblers.clear();
    _activeSessionRefCounts.clear();
    _lruOrder.clear();
    _coalescer.flushStructural();
  }

  /// Updates the cached header title for a mirrored session immediately.
  void updateSessionTitle(String nodeId, String sessionId, String title) {
    final key = mirrorKey(nodeId, sessionId);
    final mirror = _mirrors[key];
    final header = mirror?.header;
    if (mirror == null || header == null || header.title == title) return;
    _mirrors[key] = mirror.copyWith(header: header.copyWith(title: title));
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Removes all cached state for a deleted session.
  void removeMirror(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final removed = _mirrors.remove(key) != null;
    _runtimeStates.remove(key);
    _trackers.remove(key);
    _resyncRequestedAt.remove(key);
    _entryAttachments.remove(key);
    _entryChildCompletions.remove(key);
    _branchEntryIndices.remove(key);
    _catalogOverlays.remove(key);
    _proseReassemblers.remove(key);
    _activeSessionRefCounts.remove(key);
    _lruOrder.remove(key);
    if (removed) {
      _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
    }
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
      final prevRt = _runtimeStates[entry.key];
      final normalizedIncoming = incoming.status.trim().toLowerCase();
      final isTerminalIncoming = isTerminalSessionStatus(incoming.status);
      final wasActiveHeader = isActiveSessionStatus(prev?.status);
      final isErrorIncoming = normalizedIncoming == 'error';
      final settleAsFailed =
          isErrorIncoming ||
          normalizedIncoming == 'cancelled' ||
          normalizedIncoming == 'canceled';
      // Full settlement applies on an authoritative active -> terminal
      // transition or explicit error/cancelled header. On routine `idle -> idle`
      // broadcasts, still settle stale turn-bound entries (e.g. lingering
      // streaming messages / tool calls from an already-idle snapshot) while
      // preserving standalone idle-initiated compaction and `!shell` runs.
      final canSettleAll =
          settleAsFailed || (isTerminalIncoming && wasActiveHeader);
      final canSettleIdleStale = !canSettleAll && isTerminalIncoming;
      final hasStaleSteer =
          prevRt != null &&
          (prevRt.isSteering || prevRt.steerBufferedPrompts.isNotEmpty);
      final nextActivity = isErrorIncoming ? 'error' : 'idle';
      final hasStaleActivity =
          prevRt != null && prevRt.activityState != nextActivity;
      final excludedBgIds =
          prevRt?.runningBackgroundToolCallIds ?? const <String>{};
      bool isBlockingActiveEntry(HubRemoteTranscriptEntry e) {
        if (!isActiveMainlineTranscriptEntry(e)) return false;
        if (isToolCallMatchingIds(e, excludedBgIds)) {
          return false;
        }
        return true;
      }
      final shouldSettleAll =
          canSettleAll &&
          (mirror.entries.any(isBlockingActiveEntry) ||
              (prevRt?.compactionInProgress ?? false) ||
              hasStaleSteer ||
              hasStaleActivity);
      final shouldSettleIdleStale =
          canSettleIdleStale &&
          mirror.entries.any(
            (e) =>
                isBlockingActiveEntry(e) &&
                !isIdleRunnableEntryType(e.type),
          );
      final headerUnchanged =
          prev != null &&
          prev.title == incoming.title &&
          prev.status == incoming.status &&
          prev.workspacePath == incoming.workspacePath &&
          prev.agentId == incoming.agentId &&
          prev.currentModelLabel == incoming.currentModelLabel;
      if (headerUnchanged && !shouldSettleAll && !shouldSettleIdleStale) {
        continue;
      }
      if (shouldSettleAll || shouldSettleIdleStale) {
        final entries = List<HubRemoteTranscriptEntry>.of(mirror.entries);
        settleOpenTranscriptEntries(
          entries,
          mode: settleAsFailed
              ? EntrySettleMode.failed
              : EntrySettleMode.completed,
          preserveIdleRunnable: !shouldSettleAll,
          excludedToolCallIds: excludedBgIds,
        );
        final unmodifiableEntries =
            List<HubRemoteTranscriptEntry>.unmodifiable(entries);
        _mirrors[entry.key] = mirror.copyWith(
          header: incoming,
          entries: unmodifiableEntries,
        );
        _rebuildBranchIndex(entry.key, unmodifiableEntries);
      } else {
        _mirrors[entry.key] = mirror.copyWith(header: incoming);
      }
      if (canSettleAll && prevRt != null) {
        if (prevRt.activityState != nextActivity ||
            prevRt.compactionInProgress ||
            hasStaleSteer) {
          _runtimeStates[entry.key] = prevRt.copyWith(
            activityState: nextActivity,
            compactionInProgress: false,
            steerPhase: 'idle',
            steerBufferedPrompts: const <PdaQueuedPrompt>[],
          );
        }
      }
      changed = true;
    }
    if (changed) {
      _coalescer.flushStructural(nodeId: nodeId);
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

  /// Client-side Cancel recovery fallback: settles any lingering active mirror
  /// state (`running` / `connecting` / `needs_permission` / `compaction` /
  /// `steering`) back to `idle` (`cancelled`) when the backend/network fails
  /// to deliver a terminal `status_update` within the cancel recovery timeout.
  void forceSettleCancelled(
    String nodeId,
    String sessionId, {
    String detail = 'Cancelled.',
    bool clearDetachedTasks = false,
  }) {
    final key = mirrorKey(nodeId, sessionId);
    final mirror = _mirrors[key];
    final prevRt = _runtimeStates[key];
    if (mirror == null && prevRt == null) return;

    final entries = mirror != null
        ? List<HubRemoteTranscriptEntry>.of(mirror.entries)
        : <HubRemoteTranscriptEntry>[];
    settleOpenTranscriptEntries(
      entries,
      mode: EntrySettleMode.failed,
      includeSideBranches: clearDetachedTasks,
      includeDetached: clearDetachedTasks,
    );

    final prevHeader = mirror?.header;
    final nextHeader =
        prevHeader != null && isActiveSessionStatus(prevHeader.status)
        ? prevHeader.copyWith(status: 'idle', updatedAt: _clock().toUtc())
        : prevHeader;

    final baseRt = prevRt ?? const PdaSessionRuntimeState();
    final nextBranches = clearDetachedTasks
        ? List<PdaSideBranch>.unmodifiable(
            baseRt.sideBranches
                .map((b) => b.isRunning ? b.copyWith(turnStatus: 'idle') : b)
                .toList(growable: false),
          )
        : null;

    _runtimeStates[key] = baseRt.copyWith(
      activityState: 'idle',
      detail: detail,
      lastStopReason: 'cancelled',
      compactionInProgress: false,
      steerPhase: 'idle',
      steerBufferedPrompts: const <PdaQueuedPrompt>[],
      backgroundTasks: clearDetachedTasks
          ? const <PdaBackgroundTask>[]
          : null,
      sideBranches: nextBranches,
    );
    if (mirror != null) {
      final unmodifiableEntries =
          List<HubRemoteTranscriptEntry>.unmodifiable(entries);
      _mirrors[key] = mirror.copyWith(
        header: nextHeader,
        entries: unmodifiableEntries,
        pendingApprovals: const <HubRemoteApprovalRequest>[],
      );
      _rebuildBranchIndex(key, unmodifiableEntries);
    }
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Handles `orchestration.child_completed` idempotently: settles any matching
  /// running background task, increments `childCompletionPulseEpoch`, and
  /// appends a bounded completion notice for the parent session stream.
  bool handleChildCompleted(
    HubEnvelope env, {
    LocalNodeIdentity? localIdentity,
    String? localDeviceNodeId,
    String localNodeId = 'android-local',
    String? Function(String nodeId, String sessionId)? resolveChildTitle,
  }) => _applyChildCompleted(
    env,
    localIdentity: localIdentity,
    localDeviceNodeId: localDeviceNodeId,
    localNodeId: localNodeId,
    resolveChildTitle: resolveChildTitle,
  );

  /// Marks a single detached background task as `stopped` after an explicit
  /// `session.background_task.cancel` RPC succeeds without disturbing active
  /// foreground turn entries or sibling background tasks.
  void markBackgroundTaskStopped(
    String nodeId,
    String sessionId,
    String taskId,
  ) => _applyMarkBackgroundTaskStopped(nodeId, sessionId, taskId);

  /// Applies an authoritative `session.snapshot` envelope.
  ///
  /// Returns `true` only when the snapshot passed validation and was applied.
  bool handleSessionSnapshot(HubEnvelope env) => _applySessionSnapshot(env);

  /// Applies an incremental `session.delta` envelope with `seq` gap detection.
  ///
  /// Returns `true` only when the delta passed validation and was applied.
  bool handleSessionDelta(HubEnvelope env) => _applySessionDelta(env);

  /// Handles `approval.requested` / `approval.request`.
  void handleApprovalRequested(HubEnvelope env) => _applyApprovalRequested(env);

  /// Handles `approval.resolved` across all mirrors.
  void handleApprovalResolved(HubEnvelope env) => _applyApprovalResolved(env);

  /// Marks `(nodeId, sessionId)` as loading older entries.
  void setLoadingMoreBefore(
    String nodeId,
    String sessionId, {
    required bool loading,
    String? error,
  }) => _applySetLoadingMoreBefore(
    nodeId,
    sessionId,
    loading: loading,
    error: error,
  );

  /// Prepends a deduplicated reverse-chronological page returned by
  /// `session.entries.page`.
  void prependOlderPage(
    String nodeId,
    String sessionId,
    SessionEntriesPageResult page,
  ) => _applyPrependOlderPage(nodeId, sessionId, page);

  /// Materializes a paginated initial tail window for a cold (un-hydrated)
  /// local session directly from [LocalSessionRecord] without hydrating
  /// `libacpd_ffi.so`.
  void applyColdLocalRecord({
    required String nodeId,
    required LocalSessionRecord record,
    HubRemoteSession? header,
  }) => _applyColdLocalRecord(
    nodeId: nodeId,
    record: record,
    header: header,
  );

  /// Prepends an older page of raw local session transcript entries loaded
  /// from [LocalSessionStore] in chronological order with ID deduplication.
  void prependLocalOlderEntries({
    required String nodeId,
    required String sessionId,
    required List<Map<String, Object?>> rawEntries,
    required CatalogPageCursor? nextBeforeCursor,
    required bool hasMoreBefore,
    required int totalEntryCount,
    bool settleColdEntries = false,
  }) => _applyPrependLocalOlderEntries(
    nodeId: nodeId,
    sessionId: sessionId,
    rawEntries: rawEntries,
    nextBeforeCursor: nextBeforeCursor,
    hasMoreBefore: hasMoreBefore,
    totalEntryCount: totalEntryCount,
    settleColdEntries: settleColdEntries,
  );
}
