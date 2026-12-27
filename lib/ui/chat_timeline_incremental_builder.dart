part of 'chat_screen.dart';

/// Stable item key helpers for `findChildIndexCallback` and anti-drift viewport
/// anchoring.
extension _ChatTimelineItemIdentity on _ChatTimelineItem {
  String get stableId => switch (this) {
    _EntryTimelineItem(:final row) => 'entry:${row.entry.id}',
    _ActivityGroupTimelineItem(:final entries) => 'group:${entries.first.id}',
    _RoomActionGroupTimelineItem(:final entries) =>
      'room-group:${entries.first.id}',
    _BranchStripTimelineItem(:final anchorEntryId, :final isOrphan) =>
      'branch:${isOrphan ? 'orphan:' : ''}$anchorEntryId',
    _ChildCompletionTimelineItem(:final notice) =>
      'completion:${notice.childSessionId}:${notice.completedAt.microsecondsSinceEpoch}',
  };
}

/// Public read-only inspection summary for a single item produced by
/// [IncrementalTimelineBuilder], enabling deterministic unit tests to verify
/// streaming grouping stability and prefix-cache equivalence without exposing
/// private widget models.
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
    this._timelineItems, {
    required this.rawMainlineEntries,
    required this.mainlineEntries,
    required this.prefixStableIdToChronoIndex,
    required this.tailStableIdToChronoIndex,
    required this.hitPrefixCache,
    required this.tailEntriesProcessed,
  });

  final List<HubRemoteTranscriptEntry> rawMainlineEntries;
  final List<HubRemoteTranscriptEntry> mainlineEntries;
  final List<_ChatTimelineItem> _timelineItems;
  final Map<String, int> prefixStableIdToChronoIndex;
  final Map<String, int> tailStableIdToChronoIndex;

  /// Number of rendered timeline items produced by this build.
  int get itemCount => _timelineItems.length;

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
    return _timelineItems.length - 1 - chronoIndex;
  }

  /// Test-friendly deterministic summary of all emitted timeline items.
  @visibleForTesting
  List<ChatTimelineItemSummary> toItemSummaries() =>
      _timelineItems
          .map(
            (item) => switch (item) {
              _EntryTimelineItem(:final row) => ChatTimelineItemSummary(
                kind: 'entry',
                stableId: item.stableId,
                entryIds: <String>[row.entry.id],
                showSpeakerHeader: row.showSpeakerHeader,
              ),
              _ActivityGroupTimelineItem(
                :final entries,
                :final showSpeakerHeader,
              ) =>
                ChatTimelineItemSummary(
                  kind: 'activity_group',
                  stableId: item.stableId,
                  entryIds: entries.map((e) => e.id).toList(growable: false),
                  showSpeakerHeader: showSpeakerHeader,
                ),
              _RoomActionGroupTimelineItem(:final entries) =>
                ChatTimelineItemSummary(
                  kind: 'room_action_group',
                  stableId: item.stableId,
                  entryIds: entries.map((e) => e.id).toList(growable: false),
                  showSpeakerHeader: false,
                ),
              _BranchStripTimelineItem(:final anchorEntryId, :final isOrphan) =>
                ChatTimelineItemSummary(
                  kind: isOrphan ? 'branch_orphan' : 'branch_strip',
                  stableId: item.stableId,
                  entryIds: <String>[anchorEntryId],
                  showSpeakerHeader: false,
                ),
              _ChildCompletionTimelineItem(:final notice) =>
                ChatTimelineItemSummary(
                  kind: 'child_completion',
                  stableId: item.stableId,
                  entryIds: <String>[notice.childSessionId],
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
    required this.isRoomMode,
    required this.showChainOfThought,
    required this.pendingApprovalToolCallIds,
    required this.pendingApprovalNames,
    required this.sideBranchesRef,
    required this.childCompletionsRef,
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
  final bool isRoomMode;
  final bool showChainOfThought;
  final Set<String> pendingApprovalToolCallIds;
  final Set<String> pendingApprovalNames;
  final List<PdaSideBranch> sideBranchesRef;
  final List<PdaChildCompletionNotice> childCompletionsRef;
  final List<PdaChildCompletionNotice> sortedCompletions;
  final List<HubRemoteTranscriptEntry> rawMainlinePrefix;
  final List<HubRemoteTranscriptEntry> mainlinePrefix;
  final List<_ChatTimelineItem> timelineItemsPrefix;
  final Map<String, int> prefixStableIdToChronoIndex;
  final bool inAssistantTurn;
  final int completionCursor;
  final Set<String> anchoredBranchKeys;
}

/// Incremental O(tail) timeline builder for `ChatScreen`.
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

  static bool _isMainlineEntry(HubRemoteTranscriptEntry entry) =>
      entry.branchId == null || entry.branchId!.trim().isEmpty;

  static bool _isEntryActiveOrStreaming(HubRemoteTranscriptEntry entry) {
    if (entry.isStreaming) return true;
    final norm = _ChatScreenTimeline._normalizeToolStatus(entry.status);
    return norm == 'inprogress' || norm == 'pending' || norm == 'running';
  }

  static bool _isSafeFlushBoundaryEntry(
    HubRemoteTranscriptEntry entry, {
    required bool isRoomMode,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
  }) {
    if (_isEntryActiveOrStreaming(entry)) return false;
    if (isRoomMode && entry.type == 'tool_call') return false;
    if (!isRoomMode &&
        _ChatScreenTimeline._isGroupableIntermediateEntry(
          entry,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
        )) {
      return false;
    }
    return true;
  }

  bool _canReusePrefix(
    _SettledPrefixCache cache, {
    required List<HubRemoteTranscriptEntry> allEntries,
    required List<PdaSideBranch> sideBranches,
    required List<PdaChildCompletionNotice> childCompletions,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    if (allEntries.length < cache.cutIndex) return false;
    if (allEntries.length - cache.cutIndex > _kMaxTailBeforeAdvance) {
      return false;
    }
    if (cache.isRoomMode != isRoomMode ||
        cache.showChainOfThought != showChainOfThought) {
      return false;
    }
    if (!identical(cache.sideBranchesRef, sideBranches) &&
        !(cache.sideBranchesRef.isEmpty && sideBranches.isEmpty)) {
      return false;
    }
    if (!identical(cache.childCompletionsRef, childCompletions) &&
        !(cache.childCompletionsRef.isEmpty && childCompletions.isEmpty)) {
      return false;
    }
    if (!_setEquals(
          cache.pendingApprovalToolCallIds,
          pendingApprovalToolCallIds,
        ) ||
        !_setEquals(cache.pendingApprovalNames, pendingApprovalNames)) {
      return false;
    }
    // O(1) object-identity boundary checks detect snapshot replacements,
    // loadOlderEntries prepends, and in-place mutations of watched open tools.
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

  /// Builds the timeline items for [allEntries], reusing the cached settled
  /// prefix whenever valid so streaming tail deltas run in O(tail).
  IncrementalTimelineBuildResult build({
    required List<HubRemoteTranscriptEntry> allEntries,
    required List<PdaSideBranch> sideBranches,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    List<PdaChildCompletionNotice> childCompletions =
        const <PdaChildCompletionNotice>[],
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
          sideBranches: sideBranches,
          childCompletions: childCompletions,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
          isRoomMode: isRoomMode,
          showChainOfThought: showChainOfThought,
        )) {
      return _buildFromPrefix(
        cache,
        allEntries: allEntries,
        groupedBranches: groupedBranches,
        pendingApprovalToolCallIds: pendingApprovalToolCallIds,
        pendingApprovalNames: pendingApprovalNames,
        isRoomMode: isRoomMode,
        showChainOfThought: showChainOfThought,
      );
    }

    return _buildFull(
      allEntries: allEntries,
      sideBranches: sideBranches,
      groupedBranches: groupedBranches,
      childCompletions: childCompletions,
      pendingApprovalToolCallIds: pendingApprovalToolCallIds,
      pendingApprovalNames: pendingApprovalNames,
      isRoomMode: isRoomMode,
      showChainOfThought: showChainOfThought,
    );
  }

  IncrementalTimelineBuildResult _buildFromPrefix(
    _SettledPrefixCache cache, {
    required List<HubRemoteTranscriptEntry> allEntries,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    final tailStart = cache.cutIndex;
    final tailCount = allEntries.length - tailStart;
    final tailRawMainline = <HubRemoteTranscriptEntry>[];
    final tailMainline = <HubRemoteTranscriptEntry>[];
    final tailRows = <_TranscriptRow>[];
    var inAssistantTurn = cache.inAssistantTurn;

    for (var i = tailStart; i < allEntries.length; i++) {
      final entry = allEntries[i];
      if (!_isMainlineEntry(entry)) continue;
      tailRawMainline.add(entry);
      if (!showChainOfThought && _ChatScreenTimeline._isThoughtEntry(entry)) {
        continue;
      }
      if (isRoomMode &&
          !_ChatScreenTimeline._shouldDisplayEntryInRoomMode(
            entry,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        continue;
      }
      tailMainline.add(entry);
      if (_ChatScreenTimeline._isAssistantSideEntry(entry)) {
        tailRows.add(
          _TranscriptRow(
            entry: entry,
            showSpeakerHeader: !isRoomMode && !inAssistantTurn,
          ),
        );
        inAssistantTurn = true;
      } else {
        inAssistantTurn = false;
        tailRows.add(_TranscriptRow(entry: entry, showSpeakerHeader: false));
      }
    }

    final tailItems = _ChatScreenTimeline._buildTimelineItemsRange(
      rows: tailRows,
      groupedBranches: groupedBranches,
      sortedCompletions: cache.sortedCompletions,
      initialCompletionCursor: cache.completionCursor,
      initialAnchoredKeys: cache.anchoredBranchKeys,
      pendingApprovalToolCallIds: pendingApprovalToolCallIds,
      pendingApprovalNames: pendingApprovalNames,
      isRoomMode: isRoomMode,
    );

    final prefixItemLen = cache.timelineItemsPrefix.length;
    final tailStableIdMap = <String, int>{};
    for (var i = 0; i < tailItems.length; i++) {
      tailStableIdMap[tailItems[i].stableId] = prefixItemLen + i;
    }

    final rawMainline = tailRawMainline.isEmpty
        ? cache.rawMainlinePrefix
        : <HubRemoteTranscriptEntry>[
            ...cache.rawMainlinePrefix,
            ...tailRawMainline,
          ];
    final mainline = tailMainline.isEmpty
        ? cache.mainlinePrefix
        : <HubRemoteTranscriptEntry>[...cache.mainlinePrefix, ...tailMainline];
    final timelineItems = tailItems.isEmpty
        ? cache.timelineItemsPrefix
        : <_ChatTimelineItem>[...cache.timelineItemsPrefix, ...tailItems];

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
    required List<PdaSideBranch> sideBranches,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required List<PdaChildCompletionNotice> childCompletions,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required bool isRoomMode,
    required bool showChainOfThought,
  }) {
    final sortedCompletions = childCompletions.length <= 1
        ? childCompletions
        : (List<PdaChildCompletionNotice>.of(childCompletions)
            ..sort((a, b) => a.completedAt.compareTo(b.completedAt)));

    final rawMainline = <HubRemoteTranscriptEntry>[];
    final mainline = <HubRemoteTranscriptEntry>[];
    final items = <_ChatTimelineItem>[];
    final anchoredKeys = <String>{};
    final pendingGroup = <_TranscriptRow>[];
    final pendingRoomActions = <HubRemoteTranscriptEntry>[];
    var completionCursor = 0;
    var inAssistantTurn = false;

    void flushRoomActions() {
      if (pendingRoomActions.isEmpty) return;
      items.add(
        _RoomActionGroupTimelineItem(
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
          _ActivityGroupTimelineItem(
            entries: List<HubRemoteTranscriptEntry>.unmodifiable(
              pendingGroup.map((r) => r.entry),
            ),
            showSpeakerHeader: pendingGroup.first.showSpeakerHeader,
          ),
        );
      } else {
        for (final r in pendingGroup) {
          items.add(_EntryTimelineItem(r));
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
        flushRoomActions();
        flushGroup();
        items.add(
          _ChildCompletionTimelineItem(sortedCompletions[completionCursor]),
        );
        completionCursor++;
      }
    }

    // Track the latest mathematically clean cutpoint (where pendingGroup and
    // pendingRoomActions are both empty after a settled non-intermediate entry).
    var bestCutIndex = 0;
    var bestRawMainlineLen = 0;
    var bestMainlineLen = 0;
    var bestItemsLen = 0;
    var bestInAssistantTurn = false;
    var bestCompletionCursor = 0;
    Set<String> bestAnchoredKeys = const <String>{};
    final activeIndices = <int>[];

    for (var idx = 0; idx < allEntries.length; idx++) {
      final entry = allEntries[idx];
      if (_isEntryActiveOrStreaming(entry)) {
        activeIndices.add(idx);
      }
      if (!_isMainlineEntry(entry)) continue;
      rawMainline.add(entry);
      if (!showChainOfThought && _ChatScreenTimeline._isThoughtEntry(entry)) {
        continue;
      }
      if (isRoomMode &&
          !_ChatScreenTimeline._shouldDisplayEntryInRoomMode(
            entry,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        continue;
      }
      mainline.add(entry);

      final _TranscriptRow row;
      if (_ChatScreenTimeline._isAssistantSideEntry(entry)) {
        row = _TranscriptRow(
          entry: entry,
          showSpeakerHeader: !isRoomMode && !inAssistantTurn,
        );
        inAssistantTurn = true;
      } else {
        inAssistantTurn = false;
        row = _TranscriptRow(entry: entry, showSpeakerHeader: false);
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
          _ChatScreenTimeline._isGroupableIntermediateEntry(
            row.entry,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        pendingGroup.add(row);
        continue;
      }
      flushGroup();
      items.add(_EntryTimelineItem(row));
      if (hasAnchoredBranches) {
        items.add(
          _BranchStripTimelineItem(
            anchorEntryId: row.entry.id,
            branches: anchored,
            isOrphan: false,
          ),
        );
        anchoredKeys.add(row.entry.id);
      }

      if (pendingGroup.isEmpty &&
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

    flushRoomActions();
    flushGroup();
    for (final entry in groupedBranches.entries) {
      if (anchoredKeys.contains(entry.key)) continue;
      items.add(
        _BranchStripTimelineItem(
          anchorEntryId: entry.key,
          branches: entry.value,
          isOrphan: true,
        ),
      );
    }
    while (completionCursor < sortedCompletions.length) {
      items.add(
        _ChildCompletionTimelineItem(sortedCompletions[completionCursor]),
      );
      completionCursor++;
    }

    final prefixStableIdMap = <String, int>{};
    final tailStableIdMap = <String, int>{};
    if (bestCutIndex > 0) {
      for (var i = 0; i < bestItemsLen; i++) {
        prefixStableIdMap[items[i].stableId] = i;
      }
      for (var i = bestItemsLen; i < items.length; i++) {
        tailStableIdMap[items[i].stableId] = i;
      }
      final watchIndices = <int>[];
      final watchEntries = <HubRemoteTranscriptEntry>[];
      for (final activeIdx in activeIndices) {
        if (activeIdx < bestCutIndex) {
          watchIndices.add(activeIdx);
          watchEntries.add(allEntries[activeIdx]);
        }
      }
      _cache = _SettledPrefixCache(
        cutIndex: bestCutIndex,
        firstEntry: allEntries[0],
        midEntry: allEntries[bestCutIndex ~/ 2],
        lastEntry: allEntries[bestCutIndex - 1],
        activePrefixWatchIndices: watchIndices,
        activePrefixWatchEntries: watchEntries,
        isRoomMode: isRoomMode,
        showChainOfThought: showChainOfThought,
        pendingApprovalToolCallIds: Set<String>.unmodifiable(
          pendingApprovalToolCallIds,
        ),
        pendingApprovalNames: Set<String>.unmodifiable(pendingApprovalNames),
        sideBranchesRef: sideBranches,
        childCompletionsRef: childCompletions,
        sortedCompletions: sortedCompletions,
        rawMainlinePrefix: List<HubRemoteTranscriptEntry>.unmodifiable(
          rawMainline.sublist(0, bestRawMainlineLen),
        ),
        mainlinePrefix: List<HubRemoteTranscriptEntry>.unmodifiable(
          mainline.sublist(0, bestMainlineLen),
        ),
        timelineItemsPrefix: List<_ChatTimelineItem>.unmodifiable(
          items.sublist(0, bestItemsLen),
        ),
        prefixStableIdToChronoIndex: prefixStableIdMap,
        inAssistantTurn: bestInAssistantTurn,
        completionCursor: bestCompletionCursor,
        anchoredBranchKeys: bestAnchoredKeys,
      );
    } else {
      _cache = null;
      for (var i = 0; i < items.length; i++) {
        tailStableIdMap[items[i].stableId] = i;
      }
    }

    fullRebuildCount++;
    lastTailEntriesProcessed = allEntries.length;

    return IncrementalTimelineBuildResult._(
      items,
      rawMainlineEntries: rawMainline,
      mainlineEntries: mainline,
      prefixStableIdToChronoIndex: prefixStableIdMap,
      tailStableIdToChronoIndex: tailStableIdMap,
      hitPrefixCache: false,
      tailEntriesProcessed: allEntries.length,
    );
  }
}
