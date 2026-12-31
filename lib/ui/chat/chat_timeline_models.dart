import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_branches.dart';
import '../../state/pda_session_mirror.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/room_action_whitelist.dart';
import '../widgets/room_style.dart';
import '../workspace/sky_islands_stage_controller.dart';

/// Display row inside the bottom-anchored mobile transcript list.
final class ChatTranscriptRow {
  const ChatTranscriptRow({
    required this.entry,
    required this.showSpeakerHeader,
  });

  final HubRemoteTranscriptEntry entry;
  final bool showSpeakerHeader;
}

/// Chronological item rendered inside the mobile transcript `ListView`,
/// interleaving mainline entries with ADR 0007 inline side-branch strips.
sealed class ChatTimelineItem {
  const ChatTimelineItem();
}

final class ChatEntryTimelineItem extends ChatTimelineItem {
  const ChatEntryTimelineItem(this.row);
  final ChatTranscriptRow row;
}

final class ChatActivityGroupTimelineItem extends ChatTimelineItem {
  const ChatActivityGroupTimelineItem({
    required this.entries,
    required this.showSpeakerHeader,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final bool showSpeakerHeader;
}

final class ChatRoomActionGroupTimelineItem extends ChatTimelineItem {
  const ChatRoomActionGroupTimelineItem({required this.entries});

  final List<HubRemoteTranscriptEntry> entries;
}

final class ChatBranchStripTimelineItem extends ChatTimelineItem {
  const ChatBranchStripTimelineItem({
    required this.anchorEntryId,
    required this.branches,
    required this.isOrphan,
  });

  final String anchorEntryId;
  final List<PdaSideBranch> branches;
  final bool isOrphan;
}

final class ChatChildCompletionTimelineItem extends ChatTimelineItem {
  const ChatChildCompletionTimelineItem(this.notice);

  final PdaChildCompletionNotice notice;
}

/// Collapsed ADR 0019 host maintenance turn capsule grouping all consecutive
/// `turnMeta.presentation == 'pill'` entries sharing a `hostTurnId`.
final class ChatHostTurnPillTimelineItem extends ChatTimelineItem {
  const ChatHostTurnPillTimelineItem({
    required this.hostTurnId,
    required this.turnMeta,
    required this.entries,
  });

  final String hostTurnId;
  final HostTurnMeta turnMeta;
  final List<HubRemoteTranscriptEntry> entries;
}

/// Stable item key helpers for `findChildIndexCallback` and anti-drift viewport
/// anchoring.
extension ChatTimelineItemIdentity on ChatTimelineItem {
  String get stableId => switch (this) {
    ChatEntryTimelineItem(:final row) => 'entry:${row.entry.id}',
    ChatActivityGroupTimelineItem(:final entries) => 'group:${entries.first.id}',
    ChatRoomActionGroupTimelineItem(:final entries) =>
      'room-group:${entries.first.id}',
    ChatBranchStripTimelineItem(:final anchorEntryId, :final isOrphan) =>
      'branch:${isOrphan ? 'orphan:' : ''}$anchorEntryId',
    ChatChildCompletionTimelineItem(:final notice) =>
      'completion:${notice.childSessionId}:${notice.completedAt.microsecondsSinceEpoch}',
    ChatHostTurnPillTimelineItem(:final hostTurnId) => 'host:$hostTurnId',
  };
}

/// Memoization key for the chat timeline list so pure config-option
/// updates (`PERMISSIONS`, `EFFORT`, `MODEL`) never re-run timeline projection
/// or rebuild the Markdown `ListView` mid-animation.
final class ChatTimelineSnapshotKey {
  const ChatTimelineSnapshotKey({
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
    return other is ChatTimelineSnapshotKey &&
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

bool isChatThoughtEntry(HubRemoteTranscriptEntry entry) =>
    isThoughtTranscriptEntryType(entry.type);

String normalizeChatToolStatus(String? raw) =>
    (raw ?? '').trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

bool isTerminalCompletedChatToolStatus(String normalizedStatus) =>
    normalizedStatus == 'completed' ||
    normalizedStatus == 'done' ||
    normalizedStatus == 'succeeded' ||
    normalizedStatus == 'success';

/// Room Mode timeline visibility filter delegated to [RoomActionWhitelist].
///
/// Silently hides routine read-only housekeeping while always surfacing
/// perceptible high-impact actions (`pu_*`, delegation, file mutations,
/// shell execution, web lookups, failures, and pending approvals).
bool shouldDisplayChatEntryInRoomMode(
  HubRemoteTranscriptEntry entry, {
  String? catalogToolName,
  Set<String> pendingApprovalToolCallIds = const <String>{},
  Set<String> pendingApprovalNames = const <String>{},
}) => RoomActionWhitelist.shouldDisplayInRoomMode(
  entry,
  catalogToolName: catalogToolName,
  pendingApprovalToolCallIds: pendingApprovalToolCallIds,
  pendingApprovalNames: pendingApprovalNames,
);

bool isChatAssistantSideEntry(HubRemoteTranscriptEntry entry) =>
    isAssistantTranscriptEntryType(entry.type) ||
    isThoughtTranscriptEntryType(entry.type) ||
    entry.type == 'tool_call';

bool isGroupableChatIntermediateEntry(
  HubRemoteTranscriptEntry entry, {
  Set<String> pendingApprovalToolCallIds = const <String>{},
  Set<String> pendingApprovalNames = const <String>{},
}) {
  final isIntermediate = entry.type == 'tool_call' || isChatThoughtEntry(entry);
  if (!isIntermediate) return false;
  final normStatus = normalizeChatToolStatus(entry.status);
  // Keep streaming / in-progress / pending intermediate entries inside ONE
  // stable turn group slot from first step through completion; only pull out
  // tool calls that are actively awaiting user approval.
  if (normStatus == 'needspermission' || normStatus == 'awaitingapproval') {
    return false;
  }
  if (entry.type == 'tool_call') {
    final tcId = (entry.toolCallId ?? '').trim();
    if (tcId.isNotEmpty && pendingApprovalToolCallIds.contains(tcId)) {
      return false;
    }
    if (pendingApprovalNames.isNotEmpty &&
        !isTerminalCompletedChatToolStatus(normStatus)) {
      final kind = (entry.kind ?? '').trim().toLowerCase();
      final title = (entry.title ?? '').trim().toLowerCase();
      if ((kind.isNotEmpty && pendingApprovalNames.contains(kind)) ||
          (title.isNotEmpty && pendingApprovalNames.contains(title))) {
        return false;
      }
    }
  }
  return true;
}
