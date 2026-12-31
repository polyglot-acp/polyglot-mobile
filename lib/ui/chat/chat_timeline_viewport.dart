import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_branches.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../chat_timeline_stability.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/child_completion_portal_chip.dart';
import '../widgets/host_turn_pill_card.dart';
import '../widgets/inline_anchor_branch_strip.dart';
import '../widgets/remote_media_image.dart';
import '../widgets/room_action_whitelist.dart';
import '../widgets/transcript_entry_card.dart';
import 'chat_composer_controller.dart';
import 'chat_header_and_overlays.dart';
import 'chat_room_whisper_peek.dart';
import 'chat_status_banners.dart';
import 'chat_timeline_controller.dart';
import 'chat_timeline_incremental_builder.dart';
import 'chat_timeline_models.dart';

/// Builder callback producing a transcript card wrapped with workspace peel
/// and knowledge anchor decorators.
typedef ChatTranscriptEntryCardBuilder = Widget Function({
  required HubRemoteTranscriptEntry entry,
  required bool showSpeakerHeader,
  required List<PdaEntryAttachmentSummary> attachments,
});

/// Builder callback wrapping the reverse `ListView` with scroll-lock physics
/// while a 2D workspace card peel is active.
typedef ChatScrollLockWrapper = Widget Function(
  Widget Function(ScrollPhysics? physics) builder, {
  bool alwaysScrollable,
});

/// Layer 1 (Altitude 0) self-contained timeline stack hosting the recede-aware
/// transcript canvas, Room Mode overscroll whisper peek, and scroll-to-bottom
/// orb in exact z-order.
final class ChatTimelineCanvasStack extends StatelessWidget {
  const ChatTimelineCanvasStack({
    super.key,
    required this.frame,
    required this.timelineController,
    required this.overlayController,
    required this.viewportSnapshot,
    required this.peekEnabled,
    required this.onCanvasTap,
  });

  final ChatSessionFrame frame;
  final ChatTimelineController timelineController;
  final ChatOverlayStateController overlayController;
  final ChatTimelineViewportSnapshot viewportSnapshot;
  final bool peekEnabled;
  final VoidCallback onCanvasTap;

  @override
  Widget build(BuildContext context) {
    final mainlineEntries = viewportSnapshot.mainlineEntries;
    final latestEntryId = mainlineEntries.isEmpty
        ? null
        : mainlineEntries.last.id;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: ChatTimelineCanvasLayer(
            overlayRecedeListenable: overlayController.overlayRecedeListenable,
            arcRecedeListenable: overlayController.arcRecedeCanvasNotifier,
            settingsOpenListenable: overlayController.settingsOpenNotifier,
            fleetDrawerOpenListenable:
                overlayController.fleetDrawerOpenNotifier,
            overlaysAllowed: frame.overlaysAllowed,
            disableAnimations: MediaQuery.disableAnimationsOf(context),
            onCanvasTap: onCanvasTap,
            child: viewportSnapshot.viewport,
          ),
        ),
        if (peekEnabled)
          Positioned(
            left: 16.0,
            right: 16.0,
            bottom: frame.dockHeight + 6.0,
            child: ChatRoomWhisperPeekHost(
              controller: timelineController.roomWhisperPeek,
              roomStyle: frame.roomStyle,
              mainlineCount: mainlineEntries.length,
              latestEntryId: latestEntryId,
            ),
          ),
        if (viewportSnapshot.timelineItems.isNotEmpty)
          Positioned(
            right: 14,
            bottom: frame.bottomClearance + 4,
            child: ChatScrollToBottomOrb(
              atBottomListenable: timelineController.atBottomListenable,
              surface: frame.surface,
              onScrollToBottom:
                  timelineController.markAtBottomAndScrollToBottom,
            ),
          ),
      ],
    );
  }
}

/// Layer 1 (Altitude 0) recede + repaint boundary host isolating the cached
/// timeline viewport from 120Hz arc drags and overlay toggles.
final class ChatTimelineCanvasLayer extends StatelessWidget {
  const ChatTimelineCanvasLayer({
    super.key,
    required this.overlayRecedeListenable,
    required this.arcRecedeListenable,
    required this.settingsOpenListenable,
    required this.fleetDrawerOpenListenable,
    required this.overlaysAllowed,
    required this.disableAnimations,
    required this.onCanvasTap,
    required this.child,
  });

  final Listenable overlayRecedeListenable;
  final ValueListenable<bool> arcRecedeListenable;
  final ValueListenable<bool> settingsOpenListenable;
  final ValueListenable<bool> fleetDrawerOpenListenable;
  final bool overlaysAllowed;
  final bool disableAnimations;
  final VoidCallback onCanvasTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: overlayRecedeListenable,
      builder: (context, innerChild) {
        final recedeCanvas =
            arcRecedeListenable.value ||
            (overlaysAllowed &&
                (settingsOpenListenable.value ||
                    fleetDrawerOpenListenable.value));
        return AnimatedScale(
          key: const ValueKey<String>('chat-canvas-recede-scale'),
          scale: recedeCanvas ? SkyIslandTokens.canvasRecedeScale : 1.0,
          duration: disableAnimations
              ? Duration.zero
              : SkyIslandTokens.coFieldDuration,
          curve: Curves.easeOutCubic,
          child: innerChild,
        );
      },
      child: RepaintBoundary(
        key: const ValueKey<String>('chat-timeline-repaint-boundary'),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: onCanvasTap,
          child: child,
        ),
      ),
    );
  }
}

/// Memoized bottom-anchored reverse transcript `ListView` (or empty/loading
/// state) rendered inside [ChatTimelineCanvasLayer].
final class ChatTimelineViewport extends StatelessWidget {
  const ChatTimelineViewport({
    super.key,
    required this.controller,
    required this.frame,
    required this.timelineController,
    required this.branchEntriesById,
    required this.timelineResult,
    required this.liveBranchListenable,
    required this.latestEntryId,
    required this.buildEntryCard,
    required this.wrapScrollLockableList,
    required this.onToggleReplyTarget,
    required this.onLandBranch,
    required this.onPruneBranch,
    required this.onCancelBranch,
  });

  static ChatTimelineViewportSnapshot resolveSnapshot({
    required PdaController controller,
    required ChatSessionFrame frame,
    required ChatTimelineController timelineController,
    required ChatComposerController composerController,
    required Listenable liveBranchListenable,
    required ChatTranscriptEntryCardBuilder buildEntryCard,
    required ChatScrollLockWrapper wrapScrollLockableList,
  }) => timelineController.resolveViewportForFrame(
    frame,
    viewportBuilder: (buildResult) => ChatTimelineViewport(
      controller: controller,
      frame: frame,
      timelineController: timelineController,
      branchEntriesById: controller.branchEntriesMapFor(
        frame.nodeId,
        frame.sessionId,
      ),
      timelineResult: buildResult,
      liveBranchListenable: liveBranchListenable,
      latestEntryId: buildResult.mainlineEntries.isEmpty
          ? null
          : buildResult.mainlineEntries.last.id,
      buildEntryCard: buildEntryCard,
      wrapScrollLockableList: wrapScrollLockableList,
      onToggleReplyTarget: composerController.toggleReplyBranch,
      onLandBranch: composerController.handleLandBranch,
      onPruneBranch: composerController.handlePruneBranch,
      onCancelBranch: composerController.handleCancelBranch,
    ),
  );

  final PdaController controller;
  final ChatSessionFrame frame;
  final ChatTimelineController timelineController;
  final Map<String, List<HubRemoteTranscriptEntry>> branchEntriesById;
  final IncrementalTimelineBuildResult timelineResult;
  final Listenable liveBranchListenable;
  final String? latestEntryId;
  final ChatTranscriptEntryCardBuilder buildEntryCard;
  final ChatScrollLockWrapper wrapScrollLockableList;
  final void Function(PdaSideBranch? branch) onToggleReplyTarget;
  final Future<void> Function(PdaSideBranch branch) onLandBranch;
  final Future<void> Function(PdaSideBranch branch) onPruneBranch;
  final Future<void> Function(PdaSideBranch branch) onCancelBranch;

  @override
  Widget build(BuildContext context) {
    final timelineItems = timelineResult.timelineItems;
    if (timelineItems.isEmpty) {
      return ChatTimelineEmptyState(
        mirror: frame.mirror,
        subscribeError: frame.catalogOverlay?.subscribeError,
        isRoomMode: frame.isRoomMode,
        roomStyle: frame.roomStyle,
        topClearance: frame.topClearance,
        bottomClearance: frame.bottomClearance,
        hasRawEntries: timelineResult.rawMainlineEntries.isNotEmpty,
        showRoomFooter: frame.showRoomFooter,
        mainlineCount: timelineResult.mainlineEntries.length,
        latestEntryId: latestEntryId,
        onRetrySubscribe: () => unawaited(
          controller.forceResyncSession(frame.nodeId, frame.sessionId),
        ),
      );
    }

    final isRemoteNode = !controller.isLocalNode(frame.nodeId);
    final remoteMediaContext = isRemoteNode
        ? PdaRemoteMediaContext(
            nodeId: frame.nodeId,
            workspacePath: frame.mirror?.header?.workspacePath,
            cache: controller.remoteMediaCache,
          )
        : null;

    return ChatTimelineExpansionScope(
      controller: timelineController.expansionController,
      child: NotificationListener<ScrollNotification>(
        onNotification:
            timelineController.roomWhisperPeek.handleScrollNotification,
        child: wrapScrollLockableList(
          alwaysScrollable: frame.showRoomFooter,
          (scrollPhysics) => ListView.custom(
            controller: timelineController.scrollController,
            physics: scrollPhysics,
            reverse: true,
            padding: EdgeInsets.fromLTRB(
              14,
              frame.topClearance,
              14,
              frame.bottomClearance,
            ),
            childrenDelegate: SliverChildBuilderDelegate(
              (context, reverseIndex) {
                if (frame.hasLoadMore && reverseIndex == timelineItems.length) {
                  return KeyedSubtree(
                    key: const ValueKey<String>(
                      ChatTimelineController.loadEarlierStableId,
                    ),
                    child: ChatLoadEarlierButton(
                      mirror: frame.mirror!,
                      onLoadEarlier: () => unawaited(
                        controller.loadOlderEntries(
                          frame.nodeId,
                          frame.sessionId,
                        ),
                      ),
                    ),
                  );
                }
                final item =
                    timelineItems[timelineItems.length - 1 - reverseIndex];
                return KeyedSubtree(
                  key: ValueKey<String>(item.stableId),
                  child: _buildItem(
                    context,
                    item: item,
                    isRemoteNode: isRemoteNode,
                    remoteMediaContext: remoteMediaContext,
                  ),
                );
              },
              childCount: timelineItems.length + (frame.hasLoadMore ? 1 : 0),
              findChildIndexCallback: (Key key) {
                if (key is! ValueKey<String>) return null;
                final id = key.value;
                if (frame.hasLoadMore &&
                    id == ChatTimelineController.loadEarlierStableId) {
                  return timelineItems.length;
                }
                return timelineResult.reverseIndexForStableId(id);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildItem(
    BuildContext context, {
    required ChatTimelineItem item,
    required bool isRemoteNode,
    required PdaRemoteMediaContext? remoteMediaContext,
  }) => switch (item) {
    ChatEntryTimelineItem(:final row) => _buildEntryItem(row),
    ChatActivityGroupTimelineItem(:final entries, :final showSpeakerHeader) =>
      _buildActivityGroupItem(
        entries: entries,
        showSpeakerHeader: showSpeakerHeader,
        isRemoteNode: isRemoteNode,
        remoteMediaContext: remoteMediaContext,
      ),
    ChatRoomActionGroupTimelineItem(:final entries) => RoomActionStatusPill(
      key: ValueKey<String>('room-action-group-${entries.first.id}'),
      entries: entries,
      roomStyle: frame.roomStyle,
      catalogOverlay: frame.catalogOverlay,
      pendingApprovalToolCallIds: frame.pendingApprovalToolCallIds,
      pendingApprovalNames: frame.pendingApprovalNames,
    ),
    ChatBranchStripTimelineItem(
      :final anchorEntryId,
      :final branches,
      :final isOrphan,
    ) =>
      _buildBranchStripItem(
        context,
        anchorEntryId: anchorEntryId,
        branches: branches,
        isOrphan: isOrphan,
      ),
    ChatChildCompletionTimelineItem(:final notice) => ChildCompletionPortalChip(
      key: ValueKey<String>('child-completion-live-${notice.dedupKey}'),
      notice: notice,
      controller: controller,
      currentNodeId: frame.nodeId,
      currentSessionId: frame.sessionId,
    ),
    ChatHostTurnPillTimelineItem(
      :final hostTurnId,
      :final turnMeta,
      :final entries,
    ) =>
      _buildHostTurnPillItem(
        hostTurnId: hostTurnId,
        turnMeta: turnMeta,
        entries: entries,
      ),
  };

  Widget _buildHostTurnPillItem({
    required String hostTurnId,
    required HostTurnMeta turnMeta,
    required List<HubRemoteTranscriptEntry> entries,
  }) {
    final expansion = timelineController.expansionController;
    final groupKey = 'host:$hostTurnId';
    return ListenableBuilder(
      listenable: expansion.listenableForGroup(groupKey),
      builder: (context, _) {
        return HostTurnPillCard(
          hostTurnId: hostTurnId,
          turnMeta: turnMeta,
          entries: entries,
          isExpanded: expansion.isGroupExpanded(
            groupKey,
            const <HubRemoteTranscriptEntry>[],
          ),
          onExpandedChanged: (expanded) =>
              expansion.setGroupExpanded(groupKey, expanded),
          buildEntryCard: (entry) => buildEntryCard(
            entry: entry,
            showSpeakerHeader: false,
            attachments: controller.entryAttachments(
              frame.nodeId,
              frame.sessionId,
              entry.id,
            ),
          ),
        );
      },
    );
  }

  Widget _buildEntryItem(ChatTranscriptRow row) {
    if (isChildCompletionTranscriptEntryType(row.entry.type)) {
      final persisted = controller.entryChildCompletion(
        frame.nodeId,
        frame.sessionId,
        row.entry.id,
      );
      final notice =
          persisted?.toNotice(
            parentSessionId: frame.sessionId,
            parentNodeId: frame.nodeId,
          ) ??
          PdaChildCompletionNotice(
            parentNodeId: frame.nodeId,
            parentSessionId: frame.sessionId,
            childSessionId: '',
            childTitle: (row.entry.title?.trim().isNotEmpty ?? false)
                ? row.entry.title!.trim()
                : row.entry.id,
            sourceNodeId: '',
            sourceSessionId: '',
            status:
                PdaChildCompletionNotice.validStatuses.contains(
                  (row.entry.status ?? '').trim().toLowerCase(),
                )
                ? row.entry.status!.trim().toLowerCase()
                : 'completed',
            summary: row.entry.text.trim(),
            error: row.entry.error?.trim(),
            completedAt: row.entry.timestamp.toUtc(),
            notifyParentOnComplete: true,
            entryId: row.entry.id,
          );
      return ChildCompletionPortalChip(
        key: ValueKey<String>('child-completion-entry-${row.entry.id}'),
        notice: notice,
        controller: controller,
        currentNodeId: frame.nodeId,
        currentSessionId: frame.sessionId,
      );
    }
    final entryAttachments = controller.entryAttachments(
      frame.nodeId,
      frame.sessionId,
      row.entry.id,
    );
    return buildEntryCard(
      entry: row.entry,
      showSpeakerHeader: row.showSpeakerHeader,
      attachments: entryAttachments,
    );
  }

  Widget _buildActivityGroupItem({
    required List<HubRemoteTranscriptEntry> entries,
    required bool showSpeakerHeader,
    required bool isRemoteNode,
    required PdaRemoteMediaContext? remoteMediaContext,
  }) {
    final expansion = timelineController.expansionController;
    final anchorId = entries.first.id;
    return ListenableBuilder(
      listenable: expansion.listenableForGroup(anchorId),
      builder: (context, _) {
        return ActivityStepGroupCard(
          key: ValueKey<String>('activity-group-$anchorId'),
          entries: entries,
          showSpeakerHeader: showSpeakerHeader,
          fallbackSpeakerLabel: frame.fallbackSpeakerLabel,
          onTapLink: (url, _) => unawaited(openChatExternalUrl(context, url)),
          isExpanded: expansion.isGroupExpanded(anchorId, entries),
          onExpandedChanged: (expanded) =>
              expansion.setGroupExpanded(anchorId, expanded),
          isStepExpanded: expansion.isStepExpanded,
          onStepExpandedChanged: (entry, expanded) => expansion.setStepExpanded(
            entry,
            expanded,
            owningGroupAnchorId: anchorId,
          ),
          onThoughtEngaged: (entry) => expansion.pinThoughtOnEngagement(
            entry.id,
            owningGroupAnchorId: anchorId,
          ),
          isRemoteSession: isRemoteNode,
          catalogOverlay: frame.catalogOverlay,
          remoteMediaContext: remoteMediaContext,
          onRequestEntryDetail: isRemoteNode
              ? (entry) => unawaited(
                  controller.requestEntryDetail(
                    nodeId: frame.nodeId,
                    sessionId: frame.sessionId,
                    entryId: entry.id,
                  ),
                )
              : null,
          onCollapseEntryDetail: isRemoteNode
              ? (entry) => controller.collapseEntryDetail(
                  nodeId: frame.nodeId,
                  sessionId: frame.sessionId,
                  entryId: entry.id,
                )
              : null,
          onRetryEntryDetail: isRemoteNode
              ? (entry) => unawaited(
                  controller.requestEntryDetail(
                    nodeId: frame.nodeId,
                    sessionId: frame.sessionId,
                    entryId: entry.id,
                    forceRetry: true,
                  ),
                )
              : null,
        );
      },
    );
  }

  Widget _buildBranchStripItem(
    BuildContext context, {
    required String anchorEntryId,
    required List<PdaSideBranch> branches,
    required bool isOrphan,
  }) => InlineAnchorBranchStrip(
    key: ValueKey<String>(
      'branch-strip-host-${anchorEntryId.isEmpty ? 'orphan' : anchorEntryId}',
    ),
    anchorEntryId: anchorEntryId,
    branches: frame.groupedBranches[anchorEntryId] ?? branches,
    branchEntriesById: branchEntriesById,
    replyTargetBranchId: frame.replyBranch?.branchId,
    busy: frame.branchActionInFlight,
    isOrphan: isOrphan,
    showChainOfThought: frame.showChainOfThought,
    liveListenable: liveBranchListenable,
    liveBranchResolver: (branchId) {
      for (final b in controller.sideBranchesFor(
        frame.nodeId,
        frame.sessionId,
      )) {
        if (b.branchId == branchId) return b;
      }
      return null;
    },
    liveEntriesResolver: (branchId) =>
        controller.branchEntriesFor(frame.nodeId, frame.sessionId, branchId),
    attachmentsForEntry: (entryId) =>
        controller.entryAttachments(frame.nodeId, frame.sessionId, entryId),
    remoteMediaContext: controller.isLocalNode(frame.nodeId)
        ? null
        : PdaRemoteMediaContext(
            nodeId: frame.nodeId,
            workspacePath: controller
                .mirrorFor(frame.nodeId, frame.sessionId)
                ?.header
                ?.workspacePath,
            cache: controller.remoteMediaCache,
          ),
    onToggleReplyTarget: onToggleReplyTarget,
    onLandBranch: (b) => unawaited(onLandBranch(b)),
    onPruneBranch: (b) => unawaited(onPruneBranch(b)),
    onCancelBranch: (b) => unawaited(onCancelBranch(b)),
    onTapLink: (url, _) => unawaited(openChatExternalUrl(context, url)),
  );
}
