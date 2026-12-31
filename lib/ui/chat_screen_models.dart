part of 'chat_screen.dart';

/// Display row inside the bottom-anchored mobile transcript list.
final class _TranscriptRow {
  const _TranscriptRow({
    required this.entry,
    required this.showSpeakerHeader,
  });

  final HubRemoteTranscriptEntry entry;
  final bool showSpeakerHeader;
}

/// Chronological item rendered inside the mobile transcript `ListView`,
/// interleaving mainline entries with ADR 0007 inline side-branch strips.
sealed class _ChatTimelineItem {
  const _ChatTimelineItem();
}

final class _EntryTimelineItem extends _ChatTimelineItem {
  const _EntryTimelineItem(this.row);
  final _TranscriptRow row;
}

final class _ActivityGroupTimelineItem extends _ChatTimelineItem {
  const _ActivityGroupTimelineItem({
    required this.entries,
    required this.showSpeakerHeader,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final bool showSpeakerHeader;
}

final class _RoomActionGroupTimelineItem extends _ChatTimelineItem {
  const _RoomActionGroupTimelineItem({required this.entries});

  final List<HubRemoteTranscriptEntry> entries;
}

final class _BranchStripTimelineItem extends _ChatTimelineItem {
  const _BranchStripTimelineItem({
    required this.anchorEntryId,
    required this.branches,
    required this.isOrphan,
  });

  final String anchorEntryId;
  final List<PdaSideBranch> branches;
  final bool isOrphan;
}

final class _ChildCompletionTimelineItem extends _ChatTimelineItem {
  const _ChildCompletionTimelineItem(this.notice);

  final PdaChildCompletionNotice notice;
}

/// Memoization key for `ChatScreen`'s timeline list so pure config-option
/// updates (`PERMISSIONS`, `EFFORT`, `MODEL`) never re-run `_buildTimelineItems`
/// or rebuild the Markdown `ListView` mid-animation.
final class _TimelineSnapshotKey {
  const _TimelineSnapshotKey({
    required this.mirrorExists,
    required this.allEntries,
    required this.catalogOverlay,
    required this.pendingApprovals,
    required this.sideBranches,
    required this.childCompletions,
    required this.persistedChildCompletions,
    required this.isRoomMode,
    required this.showChainOfThought,
    required this.roomStyle,
    required this.surface,
    required this.hasLoadMore,
    required this.loadingMoreBefore,
    required this.loadMoreError,
    required this.subscribeError,
    required this.isSubscribed,
    required this.isLoadingEmpty,
    required this.title,
    required this.fallbackSpeakerLabel,
    required this.replyBranchId,
    required this.branchActionInFlight,
    required this.topClearance,
    required this.bottomClearance,
    required this.workspaceStage,
    required this.voiceStoreEpoch,
  });

  final bool mirrorExists;
  final List<HubRemoteTranscriptEntry> allEntries;
  final PdaRemoteSessionCatalogOverlay? catalogOverlay;
  final List<HubRemoteApprovalRequest> pendingApprovals;
  final List<PdaSideBranch> sideBranches;
  final List<PdaChildCompletionNotice> childCompletions;
  final Map<String, PdaChildCompletionEntry> persistedChildCompletions;
  final bool isRoomMode;
  final bool showChainOfThought;
  final RoomStyle roomStyle;
  final PolyglotSurfaceTheme surface;
  final bool hasLoadMore;
  final bool loadingMoreBefore;
  final String? loadMoreError;
  final String? subscribeError;
  final bool isSubscribed;
  final bool isLoadingEmpty;
  final String title;
  final String? fallbackSpeakerLabel;
  final String? replyBranchId;
  final bool branchActionInFlight;
  final double topClearance;
  final double bottomClearance;
  final SkyIslandsStageController? workspaceStage;
  final int voiceStoreEpoch;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _TimelineSnapshotKey &&
        mirrorExists == other.mirrorExists &&
        identical(allEntries, other.allEntries) &&
        identical(catalogOverlay, other.catalogOverlay) &&
        identical(pendingApprovals, other.pendingApprovals) &&
        identical(sideBranches, other.sideBranches) &&
        identical(childCompletions, other.childCompletions) &&
        identical(persistedChildCompletions, other.persistedChildCompletions) &&
        isRoomMode == other.isRoomMode &&
        showChainOfThought == other.showChainOfThought &&
        roomStyle == other.roomStyle &&
        surface == other.surface &&
        hasLoadMore == other.hasLoadMore &&
        loadingMoreBefore == other.loadingMoreBefore &&
        loadMoreError == other.loadMoreError &&
        subscribeError == other.subscribeError &&
        isSubscribed == other.isSubscribed &&
        isLoadingEmpty == other.isLoadingEmpty &&
        title == other.title &&
        fallbackSpeakerLabel == other.fallbackSpeakerLabel &&
        replyBranchId == other.replyBranchId &&
        branchActionInFlight == other.branchActionInFlight &&
        topClearance == other.topClearance &&
        bottomClearance == other.bottomClearance &&
        identical(workspaceStage, other.workspaceStage) &&
        voiceStoreEpoch == other.voiceStoreEpoch;
  }

  @override
  int get hashCode => Object.hash(
    mirrorExists,
    identityHashCode(allEntries),
    identityHashCode(pendingApprovals),
    identityHashCode(sideBranches),
    identityHashCode(childCompletions),
    isRoomMode,
    showChainOfThought,
    roomStyle,
    surface,
    hasLoadMore,
    loadingMoreBefore,
    loadMoreError,
    isSubscribed,
    isLoadingEmpty,
    title,
    fallbackSpeakerLabel,
    replyBranchId,
    branchActionInFlight,
    topClearance,
    Object.hash(
      identityHashCode(persistedChildCompletions),
      identityHashCode(catalogOverlay),
      subscribeError,
      bottomClearance,
      identityHashCode(workspaceStage),
      voiceStoreEpoch,
    ),
  );
}
