import 'package:flutter/foundation.dart' show immutable, visibleForTesting;
import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_branches.dart';
import '../../state/pda_session_mirror.dart';
import 'chat_timeline_models.dart';

/// Public read-only inspection summary for a single item produced by
/// [IncrementalTimelineBuilder], enabling deterministic unit tests to verify
/// streaming grouping stability and prefix-cache equivalence without exposing
/// widget-layer rendering details.
@immutable
final class ChatTimelineItemSummary {
  const ChatTimelineItemSummary({
    required this.kind,
    required this.stableId,
    required this.entryIds,
    required this.showSpeakerHeader,
  });

  final String kind;
  final String stableId;
  final List<String> entryIds;
  final bool showSpeakerHeader;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ChatTimelineItemSummary ||
        kind != other.kind ||
        stableId != other.stableId ||
        showSpeakerHeader != other.showSpeakerHeader ||
        entryIds.length != other.entryIds.length) {
      return false;
    }
    for (var i = 0; i < entryIds.length; i++) {
      if (entryIds[i] != other.entryIds[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(kind, stableId, showSpeakerHeader, Object.hashAll(entryIds));

  @override
  String toString() =>
      'ChatTimelineItemSummary($kind, $stableId, entries=$entryIds, header=$showSpeakerHeader)';
}

/// Output snapshot returned by [IncrementalTimelineBuilder.build].
final class IncrementalTimelineBuildResult {
  const IncrementalTimelineBuildResult._(
    this.timelineItems, {
    required this.rawMainlineEntries,
    required this.mainlineEntries,
    required this.prefixStableIdToChronoIndex,
    required this.tailStableIdToChronoIndex,
    required this.hitPrefixCache,
    required this.tailEntriesProcessed,
  });

  final List<HubRemoteTranscriptEntry> rawMainlineEntries;
  final List<HubRemoteTranscriptEntry> mainlineEntries;
  final List<ChatTimelineItem> timelineItems;
  final Map<String, int> prefixStableIdToChronoIndex;
  final Map<String, int> tailStableIdToChronoIndex;

  /// Number of rendered timeline items produced by this build.
  int get itemCount => timelineItems.length;

  /// Whether this build reused the cached immutable settled prefix.
  final bool hitPrefixCache;

  /// Number of entries processed in this build (`allEntries.length` on a full
  /// rebuild; `O(tail)` on a settled prefix cache hit).
  final int tailEntriesProcessed;

  /// O(1) lookup from a timeline item's `stableId` to its reverse index inside
  /// `ListView(reverse: true)`.
  int? reverseIndexForStableId(String stableId) {
    final chronoIndex =
        tailStableIdToChronoIndex[stableId] ??
        prefixStableIdToChronoIndex[stableId];
    if (chronoIndex == null) return null;
    return timelineItems.length - 1 - chronoIndex;
  }

  /// Test-friendly deterministic summary of all emitted timeline items.
  @visibleForTesting
  List<ChatTimelineItemSummary> toItemSummaries() =>
      timelineItems
          .map(
            (item) => switch (item) {
              ChatEntryTimelineItem(:final row) => ChatTimelineItemSummary(
                kind: 'entry',
                stableId: item.stableId,
                entryIds: <String>[row.entry.id],
                showSpeakerHeader: row.showSpeakerHeader,
              ),
              ChatActivityGroupTimelineItem(
                :final entries,
                :final showSpeakerHeader,
              ) =>
                ChatTimelineItemSummary(
                  kind: 'activity_group',
                  stableId: item.stableId,
                  entryIds: entries.map((e) => e.id).toList(growable: false),
                  showSpeakerHeader: showSpeakerHeader,
                ),
              ChatRoomActionGroupTimelineItem(:final entries) =>
                ChatTimelineItemSummary(
                  kind: 'room_action_group',
                  stableId: item.stableId,
                  entryIds: entries.map((e) => e.id).toList(growable: false),
                  showSpeakerHeader: false,
                ),
              ChatBranchStripTimelineItem(
                :final anchorEntryId,
                :final isOrphan,
              ) =>
                ChatTimelineItemSummary(
                  kind: isOrphan ? 'branch_orphan' : 'branch_strip',
                  stableId: item.stableId,
                  entryIds: <String>[anchorEntryId],
                  showSpeakerHeader: false,
                ),
              ChatChildCompletionTimelineItem(:final notice) =>
                ChatTimelineItemSummary(
                  kind: 'child_completion',
                  stableId: item.stableId,
                  entryIds: <String>[notice.childSessionId],
                  showSpeakerHeader: false,
                ),
              ChatHostTurnPillTimelineItem(:final entries) =>
                ChatTimelineItemSummary(
                  kind: 'host_turn_pill',
                  stableId: item.stableId,
                  entryIds: entries.map((e) => e.id).toList(growable: false),
                  showSpeakerHeader: false,
                ),
            },
          )
          .toList(growable: false);
}

final class _SettledPrefixCache {
  const _SettledPrefixCache({
    required this.cutIndex,
    required this.firstEntry,
    required this.midEntry,
    required this.lastEntry,
    required this.activePrefixWatchIndices,
    required this.activePrefixWatchEntries,
    required this.catalogOverlayRef,
    required this.isRoomMode,
    required this.showChainOfThought,
    required this.pendingApprovalToolCallIds,
    required this.pendingApprovalNames,
    required this.visibleAnchorIds,
    required this.childCompletionsRef,
    required this.persistedChildCompletionsRef,
    required this.sortedCompletions,
    required this.rawMainlinePrefix,
    required this.mainlinePrefix,
    required this.timelineItemsPrefix,
    required this.prefixStableIdToChronoIndex,
    required this.inAssistantTurn,
    required this.completionCursor,
    required this.anchoredBranchKeys,
  });

  final int cutIndex;
  final HubRemoteTranscriptEntry firstEntry;
  final HubRemoteTranscriptEntry midEntry;
  final HubRemoteTranscriptEntry lastEntry;
  final List<int> activePrefixWatchIndices;
  final List<HubRemoteTranscriptEntry> activePrefixWatchEntries;
  final PdaRemoteSessionCatalogOverlay? catalogOverlayRef;
  final bool isRoomMode;
  final bool showChainOfThought;
  final Set<String> pendingApprovalToolCallIds;
  final Set<String> pendingApprovalNames;
  final Set<String> visibleAnchorIds;
  final List<PdaChildCompletionNotice> childCompletionsRef;
  final Map<String, PdaChildCompletionEntry> persistedChildCompletionsRef;
  final List<PdaChildCompletionNotice> sortedCompletions;
  final List<HubRemoteTranscriptEntry> rawMainlinePrefix;
  final List<HubRemoteTranscriptEntry> mainlinePrefix;
  final List<ChatTimelineItem> timelineItemsPrefix;
  final Map<String, int> prefixStableIdToChronoIndex;
  final bool inAssistantTurn;
  final int completionCursor;
  final Set<String> anchoredBranchKeys;
}

/// Incremental O(tail) timeline builder for the chat transcript.
///
/// Caches the immutable settled prefix of transcript entries & grouped
/// timeline items up to the latest clean flush boundary so streaming token
/// deltas over a 1,500+ entry transcript process only the active tail segment
/// while producing byte-for-byte identical output to a full rebuild.
final class IncrementalTimelineBuilder {
  static const int _kMaxTailBeforeAdvance = 64;

  _SettledPrefixCache? _cache;

  /// Number of entries processed during the most recent [build] call.
  int lastTailEntriesProcessed = 0;

  /// Total number of builds satisfied by reusing the cached settled prefix.
  int prefixCacheHits = 0;

  /// Total number of full builds performed.
  int fullRebuildCount = 0;

  /// Number of source entries currently held inside the settled prefix cache.
  int get settledPrefixEntryCount => _cache?.cutIndex ?? 0;

  /// Number of emitted timeline items currently held inside the immutable
  /// settled prefix cache (`0` when no prefix cache is active).
  int get settledPrefixItemCount => _cache?.timelineItemsPrefix.length ?? 0;

  /// Drops all cached prefix state (called when switching sessions).
  void reset() {
    _cache = null;
    lastTailEntriesProcessed = 0;
  }

  static bool _setEquals(Set<String> a, Set<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final v in a) {
      if (!b.contains(v)) return false;
    }
    return true;
  }

  static bool _mapKeysMatchSet(
    Map<String, List<PdaSideBranch>> map,
    Set<String> expectedKeys,
  ) {
    if (map.length != expectedKeys.length) return false;
    for (final key in map.keys) {
      if (!expectedKeys.contains(key)) return false;
    }
    return true;
  }

  static bool _isMainlineEntry(HubRemoteTranscriptEntry entry) =>
      isMainlineTranscriptEntry(entry);

  static bool _isEntryActiveOrStreaming(HubRemoteTranscriptEntry entry) {
    if (entry.isStreaming || entry.isRunning) return true;
    if (isShellTranscriptEntryType(entry.type) &&
        entry.sharedWithAgent &&
        !entry.contextDelivered) {
      return true;
    }
    final norm = normalizeChatToolStatus(entry.status);
    return norm == 'inprogress' || norm == 'pending' || norm == 'running';
  }

  static bool _isSafeFlushBoundaryEntry(
    HubRemoteTranscriptEntry entry, {
    required bool isRoomMode,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
  }) {
    if (_isEntryActiveOrStreaming(entry)) return false;
    if (entry.turnMeta?.effectivePresentation == TurnPresentation.pill) {
      return false;
    }
    if (isRoomMode && entry.type == 'tool_call') return false;
    if (!isRoomMode &&
        isGroupableChatIntermediateEntry(
          entry,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
        )) {
      return false;
    }
    return true;
  }

  static bool _exceedsMainlineTailLimit(
    List<HubRemoteTranscriptEntry> allEntries,
    int cutIndex,
  ) {
    var mainlineTailCount = 0;
    for (var i = cutIndex; i < allEntries.length; i++) {
      if (_isMainlineEntry(allEntries[i])) {
        mainlineTailCount++;
        if (mainlineTailCount > _kMaxTailBeforeAdvance) return true;
      }
    }
    return false;
  }

  static bool _boundaryEntriesUnchanged(
    _SettledPrefixCache cache,
    List<HubRemoteTranscriptEntry> allEntries,
  ) {
    if (!identical(allEntries[0], cache.firstEntry) ||
        !identical(allEntries[cache.cutIndex ~/ 2], cache.midEntry) ||
        !identical(allEntries[cache.cutIndex - 1], cache.lastEntry)) {
      return false;
    }
    for (var i = 0; i < cache.activePrefixWatchIndices.length; i++) {
      final idx = cache.activePrefixWatchIndices[i];
      if (!identical(allEntries[idx], cache.activePrefixWatchEntries[i])) {
        return false;
      }
    }
    return true;
  }

  bool _canReusePrefix(
    _SettledPrefixCache cache, {
    required List<HubRemoteTranscriptEntry> allEntries,
    required PdaRemoteSessionCatalogOverlay? catalogOverlay,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required List<PdaChildCompletionNotice> childCompletions,
    required Map<String, PdaChildCompletionEntry> persistedChildCompletions,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    if (allEntries.length < cache.cutIndex) return false;
    if (!identical(cache.catalogOverlayRef, catalogOverlay)) return false;
    if (_exceedsMainlineTailLimit(allEntries, cache.cutIndex)) return false;
    if (cache.isRoomMode != isRoomMode ||
        cache.showChainOfThought != showChainOfThought) {
      return false;
    }
    if (!_mapKeysMatchSet(groupedBranches, cache.visibleAnchorIds)) {
      return false;
    }
    final liveUnchanged =
        identical(cache.childCompletionsRef, childCompletions) ||
        (cache.childCompletionsRef.isEmpty && childCompletions.isEmpty);
    final persistedUnchanged =
        identical(
          cache.persistedChildCompletionsRef,
          persistedChildCompletions,
        ) ||
        (cache.persistedChildCompletionsRef.isEmpty &&
            persistedChildCompletions.isEmpty);
    if (!liveUnchanged || !persistedUnchanged) return false;
    if (!_setEquals(
          cache.pendingApprovalToolCallIds,
          pendingApprovalToolCallIds,
        ) ||
        !_setEquals(cache.pendingApprovalNames, pendingApprovalNames)) {
      return false;
    }
    return _boundaryEntriesUnchanged(cache, allEntries);
  }

  static List<PdaChildCompletionEntry> _collectPersistedMainlineCompletions(
    List<HubRemoteTranscriptEntry> allEntries,
    Map<String, PdaChildCompletionEntry> persistedChildCompletions,
  ) {
    final persistedMainline = <PdaChildCompletionEntry>[];
    for (final entry in allEntries) {
      if (entry.type != 'child_completion') continue;
      if (!_isMainlineEntry(entry) || entry.detached) continue;
      final record = persistedChildCompletions[entry.id];
      if (record != null) {
        persistedMainline.add(record);
      }
    }
    return persistedMainline;
  }

  static void _matchExactTimestampCompletions({
    required List<PdaChildCompletionNotice> childCompletions,
    required List<PdaChildCompletionEntry> persistedMainline,
    required List<bool> matchedNotices,
    required List<bool> consumedPersisted,
  }) {
    for (var ni = 0; ni < childCompletions.length; ni++) {
      final notice = childCompletions[ni];
      final pi = _findFirstMatchingPersistedIndex(
        persistedMainline: persistedMainline,
        consumedPersisted: consumedPersisted,
        predicate: (persisted) =>
            persisted.matchesChildAndStatus(notice) &&
            persisted.timestampDeltaFrom(notice) == Duration.zero,
      );
      if (pi >= 0) {
        consumedPersisted[pi] = true;
        matchedNotices[ni] = true;
      }
    }
  }

  static int _findFirstMatchingPersistedIndex({
    required List<PdaChildCompletionEntry> persistedMainline,
    required List<bool> consumedPersisted,
    required bool Function(PdaChildCompletionEntry) predicate,
  }) {
    for (var pi = 0; pi < persistedMainline.length; pi++) {
      if (!consumedPersisted[pi] && predicate(persistedMainline[pi])) {
        return pi;
      }
    }
    return -1;
  }

  static void _matchClosestCompletions({
    required List<PdaChildCompletionNotice> childCompletions,
    required List<PdaChildCompletionEntry> persistedMainline,
    required List<bool> matchedNotices,
    required List<bool> consumedPersisted,
    required bool Function(
      PdaChildCompletionEntry persisted,
      PdaChildCompletionNotice notice,
    )
    matches,
  }) {
    for (var ni = 0; ni < childCompletions.length; ni++) {
      if (matchedNotices[ni]) continue;
      final notice = childCompletions[ni];
      final bestPi = _findClosestPersistedIndex(
        notice: notice,
        persistedMainline: persistedMainline,
        consumedPersisted: consumedPersisted,
        matches: matches,
      );
      if (bestPi >= 0) {
        consumedPersisted[bestPi] = true;
        matchedNotices[ni] = true;
      }
    }
  }

  static int _findClosestPersistedIndex({
    required PdaChildCompletionNotice notice,
    required List<PdaChildCompletionEntry> persistedMainline,
    required List<bool> consumedPersisted,
    required bool Function(
      PdaChildCompletionEntry persisted,
      PdaChildCompletionNotice notice,
    )
    matches,
  }) {
    var bestPi = -1;
    Duration? bestDelta;
    for (var pi = 0; pi < persistedMainline.length; pi++) {
      if (consumedPersisted[pi]) continue;
      final persisted = persistedMainline[pi];
      if (!matches(persisted, notice)) continue;
      final delta = persisted.timestampDeltaFrom(notice);
      if (bestDelta == null || delta < bestDelta) {
        bestDelta = delta;
        bestPi = pi;
      }
    }
    return bestPi;
  }

  /// Filters live in-memory [childCompletions] against persisted mainline
  /// `type: "child_completion"` entries in [allEntries] using 1-to-1 matching
  /// (exact timestamp first, then closest match within tolerance, then detail
  /// text correlation) so upgraded daemons never double-render a completion
  /// chip while legacy daemons keep their in-memory fallback chip.
  @visibleForTesting
  static List<PdaChildCompletionNotice> filterUnpersistedChildCompletions({
    required List<HubRemoteTranscriptEntry> allEntries,
    required List<PdaChildCompletionNotice> childCompletions,
    required Map<String, PdaChildCompletionEntry> persistedChildCompletions,
  }) {
    if (childCompletions.isEmpty) {
      return const <PdaChildCompletionNotice>[];
    }
    if (persistedChildCompletions.isEmpty) {
      return childCompletions;
    }
    final persistedMainline = _collectPersistedMainlineCompletions(
      allEntries,
      persistedChildCompletions,
    );
    if (persistedMainline.isEmpty) {
      return childCompletions;
    }

    final consumedPersisted = List<bool>.filled(
      persistedMainline.length,
      false,
    );
    final matchedNotices = List<bool>.filled(childCompletions.length, false);

    // Pass 1: exact timestamp + childSessionId + status match (1-to-1).
    _matchExactTimestampCompletions(
      childCompletions: childCompletions,
      persistedMainline: persistedMainline,
      matchedNotices: matchedNotices,
      consumedPersisted: consumedPersisted,
    );

    // Pass 2: closest timestamp within tolerance + childSessionId + status.
    _matchClosestCompletions(
      childCompletions: childCompletions,
      persistedMainline: persistedMainline,
      matchedNotices: matchedNotices,
      consumedPersisted: consumedPersisted,
      matches: (persisted, notice) => persisted.matchesNotice(notice),
    );

    // Pass 3: exact normalized detail-text correlation for remaining unmatched
    // pairs of the same child + status, handling clock skew / busy queues.
    _matchClosestCompletions(
      childCompletions: childCompletions,
      persistedMainline: persistedMainline,
      matchedNotices: matchedNotices,
      consumedPersisted: consumedPersisted,
      matches: (persisted, notice) =>
          persisted.matchesChildAndStatus(notice) &&
          persisted.matchesDetailText(notice),
    );

    return <PdaChildCompletionNotice>[
      for (var ni = 0; ni < childCompletions.length; ni++)
        if (!matchedNotices[ni]) childCompletions[ni],
    ];
  }

  /// Builds the timeline items for [allEntries], reusing the cached settled
  /// prefix whenever valid so streaming tail deltas run in O(tail).
  IncrementalTimelineBuildResult build({
    required List<HubRemoteTranscriptEntry> allEntries,
    PdaRemoteSessionCatalogOverlay? catalogOverlay,
    List<PdaSideBranch> sideBranches = const <PdaSideBranch>[],
    required Map<String, List<PdaSideBranch>> groupedBranches,
    List<PdaChildCompletionNotice> childCompletions =
        const <PdaChildCompletionNotice>[],
    Map<String, PdaChildCompletionEntry> persistedChildCompletions =
        const <String, PdaChildCompletionEntry>{},
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    final cache = _cache;
    if (cache != null &&
        _canReusePrefix(
          cache,
          allEntries: allEntries,
          catalogOverlay: catalogOverlay,
          groupedBranches: groupedBranches,
          childCompletions: childCompletions,
          persistedChildCompletions: persistedChildCompletions,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
          isRoomMode: isRoomMode,
          showChainOfThought: showChainOfThought,
        )) {
      return _buildFromPrefix(
        cache,
        allEntries: allEntries,
        catalogOverlay: catalogOverlay,
        groupedBranches: groupedBranches,
        pendingApprovalToolCallIds: pendingApprovalToolCallIds,
        pendingApprovalNames: pendingApprovalNames,
        isRoomMode: isRoomMode,
        showChainOfThought: showChainOfThought,
      );
    }

    return _buildFull(
      allEntries: allEntries,
      catalogOverlay: catalogOverlay,
      groupedBranches: groupedBranches,
      childCompletions: childCompletions,
      persistedChildCompletions: persistedChildCompletions,
      pendingApprovalToolCallIds: pendingApprovalToolCallIds,
      pendingApprovalNames: pendingApprovalNames,
      isRoomMode: isRoomMode,
      showChainOfThought: showChainOfThought,
    );
  }

  /// Single canonical grouping pass shared by both [_buildFromPrefix] (tail)
  /// and [_buildFull] (full range with optional settled-prefix cutpoint
  /// tracking).
  ({
    List<HubRemoteTranscriptEntry> rawMainline,
    List<HubRemoteTranscriptEntry> mainline,
    List<ChatTimelineItem> items,
    int bestCutIndex,
    int bestRawMainlineLen,
    int bestMainlineLen,
    int bestItemsLen,
    bool bestInAssistantTurn,
    int bestCompletionCursor,
    Set<String> bestAnchoredKeys,
    List<int> activeIndices,
  })
  _processTimelineRange({
    required List<HubRemoteTranscriptEntry> allEntries,
    required PdaRemoteSessionCatalogOverlay? catalogOverlay,
    required int startIndex,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required List<PdaChildCompletionNotice> sortedCompletions,
    required bool initialInAssistantTurn,
    required int initialCompletionCursor,
    required Set<String> initialAnchoredKeys,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
    required bool trackCutpoint,
  }) {
    final rawMainline = <HubRemoteTranscriptEntry>[];
    final mainline = <HubRemoteTranscriptEntry>[];
    final items = <ChatTimelineItem>[];
    final anchoredKeys = Set<String>.of(initialAnchoredKeys);
    final pendingGroup = <ChatTranscriptRow>[];
    final pendingRoomActions = <HubRemoteTranscriptEntry>[];
    String? pendingHostTurnId;
    HostTurnMeta? pendingHostTurnMeta;
    final pendingHostPillEntries = <HubRemoteTranscriptEntry>[];
    var completionCursor = initialCompletionCursor;
    var inAssistantTurn = initialInAssistantTurn;

    void flushHostPill() {
      if (pendingHostPillEntries.isEmpty ||
          pendingHostTurnId == null ||
          pendingHostTurnMeta == null) {
        pendingHostPillEntries.clear();
        pendingHostTurnId = null;
        pendingHostTurnMeta = null;
        return;
      }
      items.add(
        ChatHostTurnPillTimelineItem(
          hostTurnId: pendingHostTurnId!,
          turnMeta: pendingHostTurnMeta!,
          entries: List<HubRemoteTranscriptEntry>.unmodifiable(
            pendingHostPillEntries,
          ),
        ),
      );
      pendingHostPillEntries.clear();
      pendingHostTurnId = null;
      pendingHostTurnMeta = null;
    }

    void flushRoomActions() {
      if (pendingRoomActions.isEmpty) return;
      items.add(
        ChatRoomActionGroupTimelineItem(
          entries: List<HubRemoteTranscriptEntry>.unmodifiable(
            pendingRoomActions,
          ),
        ),
      );
      pendingRoomActions.clear();
    }

    void flushGroup() {
      if (pendingGroup.isEmpty) return;
      if (!isRoomMode && pendingGroup.length >= 2) {
        items.add(
          ChatActivityGroupTimelineItem(
            entries: List<HubRemoteTranscriptEntry>.unmodifiable(
              pendingGroup.map((r) => r.entry),
            ),
            showSpeakerHeader: pendingGroup.first.showSpeakerHeader,
          ),
        );
      } else {
        for (final r in pendingGroup) {
          items.add(ChatEntryTimelineItem(r));
        }
      }
      pendingGroup.clear();
    }

    void flushCompletionsUpTo(DateTime? entryTime) {
      if (entryTime == null || completionCursor >= sortedCompletions.length) {
        return;
      }
      final utcEntryTime = entryTime.toUtc();
      while (completionCursor < sortedCompletions.length &&
          !sortedCompletions[completionCursor].completedAt.isAfter(
            utcEntryTime,
          )) {
        flushHostPill();
        flushRoomActions();
        flushGroup();
        items.add(
          ChatChildCompletionTimelineItem(sortedCompletions[completionCursor]),
        );
        completionCursor++;
      }
    }

    var bestCutIndex = 0;
    var bestRawMainlineLen = 0;
    var bestMainlineLen = 0;
    var bestItemsLen = 0;
    var bestInAssistantTurn = false;
    var bestCompletionCursor = 0;
    Set<String> bestAnchoredKeys = const <String>{};
    final activeIndices = <int>[];

    for (var idx = startIndex; idx < allEntries.length; idx++) {
      final entry = allEntries[idx];
      if (!_isMainlineEntry(entry)) continue;
      if (trackCutpoint && _isEntryActiveOrStreaming(entry)) {
        activeIndices.add(idx);
      }
      rawMainline.add(entry);
      final turnMeta = entry.turnMeta;
      final presentation =
          turnMeta?.effectivePresentation ?? TurnPresentation.bubble;
      if (presentation == TurnPresentation.hidden) {
        continue;
      }
      if (turnMeta != null && presentation == TurnPresentation.pill) {
        mainline.add(entry);
        flushRoomActions();
        flushGroup();
        inAssistantTurn = false;
        final rawHostTurnId = turnMeta.hostTurnId?.trim();
        final groupId = (rawHostTurnId != null && rawHostTurnId.isNotEmpty)
            ? rawHostTurnId
            : entry.id;
        if (pendingHostTurnId != null && pendingHostTurnId != groupId) {
          flushHostPill();
        }
        pendingHostTurnId = groupId;
        if (pendingHostTurnMeta == null ||
            (pendingHostTurnMeta!.pillMeta == null &&
                turnMeta.pillMeta != null)) {
          pendingHostTurnMeta = turnMeta;
        }
        pendingHostPillEntries.add(entry);
        continue;
      }
      flushHostPill();
      if (!showChainOfThought && isChatThoughtEntry(entry)) {
        continue;
      }
      if (isRoomMode &&
          !shouldDisplayChatEntryInRoomMode(
            entry,
            catalogToolName: catalogOverlay?.entryMeta(entry.id)?.toolName,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        continue;
      }
      mainline.add(entry);

      final ChatTranscriptRow row;
      if (isChatAssistantSideEntry(entry)) {
        row = ChatTranscriptRow(
          entry: entry,
          showSpeakerHeader: !isRoomMode && !inAssistantTurn,
        );
        inAssistantTurn = true;
      } else {
        inAssistantTurn = false;
        row = ChatTranscriptRow(entry: entry, showSpeakerHeader: false);
      }

      flushCompletionsUpTo(row.entry.timestamp);
      final anchored = groupedBranches[row.entry.id];
      final hasAnchoredBranches = anchored != null && anchored.isNotEmpty;
      if (isRoomMode && !hasAnchoredBranches && row.entry.type == 'tool_call') {
        pendingRoomActions.add(row.entry);
        continue;
      }
      flushRoomActions();
      if (!isRoomMode &&
          !hasAnchoredBranches &&
          isGroupableChatIntermediateEntry(
            row.entry,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        pendingGroup.add(row);
        continue;
      }
      flushGroup();
      items.add(ChatEntryTimelineItem(row));
      if (hasAnchoredBranches) {
        items.add(
          ChatBranchStripTimelineItem(
            anchorEntryId: row.entry.id,
            branches: anchored,
            isOrphan: false,
          ),
        );
        anchoredKeys.add(row.entry.id);
      }

      if (trackCutpoint &&
          pendingHostPillEntries.isEmpty &&
          pendingGroup.isEmpty &&
          pendingRoomActions.isEmpty &&
          _isSafeFlushBoundaryEntry(
            entry,
            isRoomMode: isRoomMode,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        bestCutIndex = idx + 1;
        bestRawMainlineLen = rawMainline.length;
        bestMainlineLen = mainline.length;
        bestItemsLen = items.length;
        bestInAssistantTurn = inAssistantTurn;
        bestCompletionCursor = completionCursor;
        bestAnchoredKeys = anchoredKeys.isEmpty
            ? const <String>{}
            : Set<String>.of(anchoredKeys);
      }
    }

    flushHostPill();
    flushRoomActions();
    flushGroup();
    for (final entry in groupedBranches.entries) {
      if (anchoredKeys.contains(entry.key)) continue;
      items.add(
        ChatBranchStripTimelineItem(
          anchorEntryId: entry.key,
          branches: entry.value,
          isOrphan: true,
        ),
      );
    }
    while (completionCursor < sortedCompletions.length) {
      items.add(
        ChatChildCompletionTimelineItem(sortedCompletions[completionCursor]),
      );
      completionCursor++;
    }

    return (
      rawMainline: rawMainline,
      mainline: mainline,
      items: items,
      bestCutIndex: bestCutIndex,
      bestRawMainlineLen: bestRawMainlineLen,
      bestMainlineLen: bestMainlineLen,
      bestItemsLen: bestItemsLen,
      bestInAssistantTurn: bestInAssistantTurn,
      bestCompletionCursor: bestCompletionCursor,
      bestAnchoredKeys: bestAnchoredKeys,
      activeIndices: activeIndices,
    );
  }

  IncrementalTimelineBuildResult _buildFromPrefix(
    _SettledPrefixCache cache, {
    required List<HubRemoteTranscriptEntry> allEntries,
    required PdaRemoteSessionCatalogOverlay? catalogOverlay,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    final tailStart = cache.cutIndex;
    final tailCount = allEntries.length - tailStart;
    final tail = _processTimelineRange(
      allEntries: allEntries,
      catalogOverlay: catalogOverlay,
      startIndex: tailStart,
      groupedBranches: groupedBranches,
      sortedCompletions: cache.sortedCompletions,
      initialInAssistantTurn: cache.inAssistantTurn,
      initialCompletionCursor: cache.completionCursor,
      initialAnchoredKeys: cache.anchoredBranchKeys,
      pendingApprovalToolCallIds: pendingApprovalToolCallIds,
      pendingApprovalNames: pendingApprovalNames,
      isRoomMode: isRoomMode,
      showChainOfThought: showChainOfThought,
      trackCutpoint: false,
    );

    final prefixItemLen = cache.timelineItemsPrefix.length;
    final tailStableIdMap = <String, int>{};
    for (var i = 0; i < tail.items.length; i++) {
      tailStableIdMap[tail.items[i].stableId] = prefixItemLen + i;
    }

    final rawMainline = tail.rawMainline.isEmpty
        ? cache.rawMainlinePrefix
        : <HubRemoteTranscriptEntry>[
            ...cache.rawMainlinePrefix,
            ...tail.rawMainline,
          ];
    final mainline = tail.mainline.isEmpty
        ? cache.mainlinePrefix
        : <HubRemoteTranscriptEntry>[...cache.mainlinePrefix, ...tail.mainline];
    final timelineItems = tail.items.isEmpty
        ? cache.timelineItemsPrefix
        : <ChatTimelineItem>[...cache.timelineItemsPrefix, ...tail.items];

    prefixCacheHits++;
    lastTailEntriesProcessed = tailCount;

    return IncrementalTimelineBuildResult._(
      timelineItems,
      rawMainlineEntries: rawMainline,
      mainlineEntries: mainline,
      prefixStableIdToChronoIndex: cache.prefixStableIdToChronoIndex,
      tailStableIdToChronoIndex: tailStableIdMap,
      hitPrefixCache: true,
      tailEntriesProcessed: tailCount,
    );
  }

  IncrementalTimelineBuildResult _buildFull({
    required List<HubRemoteTranscriptEntry> allEntries,
    required PdaRemoteSessionCatalogOverlay? catalogOverlay,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required List<PdaChildCompletionNotice> childCompletions,
    required Map<String, PdaChildCompletionEntry> persistedChildCompletions,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    final fallbackCompletions = filterUnpersistedChildCompletions(
      allEntries: allEntries,
      childCompletions: childCompletions,
      persistedChildCompletions: persistedChildCompletions,
    );
    final sortedCompletions = fallbackCompletions.length <= 1
        ? fallbackCompletions
        : (List<PdaChildCompletionNotice>.of(fallbackCompletions)
            ..sort((a, b) => a.completedAt.compareTo(b.completedAt)));

    final full = _processTimelineRange(
      allEntries: allEntries,
      catalogOverlay: catalogOverlay,
      startIndex: 0,
      groupedBranches: groupedBranches,
      sortedCompletions: sortedCompletions,
      initialInAssistantTurn: false,
      initialCompletionCursor: 0,
      initialAnchoredKeys: const <String>{},
      pendingApprovalToolCallIds: pendingApprovalToolCallIds,
      pendingApprovalNames: pendingApprovalNames,
      isRoomMode: isRoomMode,
      showChainOfThought: showChainOfThought,
      trackCutpoint: true,
    );

    final prefixStableIdMap = <String, int>{};
    final tailStableIdMap = <String, int>{};
    if (full.bestCutIndex > 0) {
      for (var i = 0; i < full.bestItemsLen; i++) {
        prefixStableIdMap[full.items[i].stableId] = i;
      }
      for (var i = full.bestItemsLen; i < full.items.length; i++) {
        tailStableIdMap[full.items[i].stableId] = i;
      }
      final watchIndices = <int>[];
      final watchEntries = <HubRemoteTranscriptEntry>[];
      for (final activeIdx in full.activeIndices) {
        if (activeIdx < full.bestCutIndex) {
          watchIndices.add(activeIdx);
          watchEntries.add(allEntries[activeIdx]);
        }
      }
      _cache = _SettledPrefixCache(
        cutIndex: full.bestCutIndex,
        firstEntry: allEntries[0],
        midEntry: allEntries[full.bestCutIndex ~/ 2],
        lastEntry: allEntries[full.bestCutIndex - 1],
        activePrefixWatchIndices: watchIndices,
        activePrefixWatchEntries: watchEntries,
        catalogOverlayRef: catalogOverlay,
        isRoomMode: isRoomMode,
        showChainOfThought: showChainOfThought,
        pendingApprovalToolCallIds: Set<String>.unmodifiable(
          pendingApprovalToolCallIds,
        ),
        pendingApprovalNames: Set<String>.unmodifiable(pendingApprovalNames),
        visibleAnchorIds: Set<String>.unmodifiable(groupedBranches.keys),
        childCompletionsRef: childCompletions,
        persistedChildCompletionsRef: persistedChildCompletions,
        sortedCompletions: sortedCompletions,
        rawMainlinePrefix: List<HubRemoteTranscriptEntry>.unmodifiable(
          full.rawMainline.sublist(0, full.bestRawMainlineLen),
        ),
        mainlinePrefix: List<HubRemoteTranscriptEntry>.unmodifiable(
          full.mainline.sublist(0, full.bestMainlineLen),
        ),
        timelineItemsPrefix: List<ChatTimelineItem>.unmodifiable(
          full.items.sublist(0, full.bestItemsLen),
        ),
        prefixStableIdToChronoIndex: prefixStableIdMap,
        inAssistantTurn: full.bestInAssistantTurn,
        completionCursor: full.bestCompletionCursor,
        anchoredBranchKeys: full.bestAnchoredKeys,
      );
    } else {
      _cache = null;
      for (var i = 0; i < full.items.length; i++) {
        tailStableIdMap[full.items[i].stableId] = i;
      }
    }

    fullRebuildCount++;
    lastTailEntriesProcessed = allEntries.length;

    return IncrementalTimelineBuildResult._(
      full.items,
      rawMainlineEntries: full.rawMainline,
      mainlineEntries: full.mainline,
      prefixStableIdToChronoIndex: prefixStableIdMap,
      tailStableIdToChronoIndex: tailStableIdMap,
      hitPrefixCache: false,
      tailEntriesProcessed: allEntries.length,
    );
  }
}
