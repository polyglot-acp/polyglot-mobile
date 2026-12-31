import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_branches.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../../state/quoted_prompt_parser.dart';
import '../sheets/branch_fanout_sheet.dart';
import '../sheets/subagents_sheet.dart';
import '../sky_islands/sky_island_solo_composer.dart';
import '../widgets/approval_sheet_card.dart';
import '../widgets/composer_attachments.dart';
import '../widgets/composer_intellisense.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/quoted_context_pill.dart';
import '../widgets/room_style.dart';
import '../widgets/sky_fleet_drawer.dart';
import '../widgets/sky_queue_rail_island.dart';
import '../workspace/sky_islands_stage_controller.dart';
import 'chat_composer_controller.dart';
import 'chat_header_and_overlays.dart';
import 'chat_session_config_controller.dart';
import 'chat_status_banners.dart';
import 'chat_timeline_controller.dart';

/// Layer 4 (Altitude 1) Solo Translucent Sky Island Composer dock.
///
/// Subscribes locally to [composerController] (and its intellisense,
/// attachment, and voice sub-controllers) so draft typing, attachment staging,
/// and 120Hz voice waveforms never rebuild the outer chat screen or timeline.
final class ChatComposerDock extends StatelessWidget {
  const ChatComposerDock({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
    required this.composerController,
    required this.configController,
    required this.mirror,
    required this.catalogOverlay,
    required this.sessionTitle,
    required this.isRunning,
    required this.resolvedStatus,
    required this.runtimeState,
    required this.isLocal,
    required this.remoteNodeName,
    required this.currentAgentId,
    required this.replyBranch,
    required this.isRoomMode,
    required this.roomStyle,
    required this.surface,
    required this.overlaysAllowed,
    required this.pendingApprovals,
    required this.approvalMaxHeight,
    required this.submitApproval,
    required this.settingsOpenNotifier,
    required this.fleetDrawerOpenNotifier,
    required this.workspaceStage,
    required this.onApplyConfigOption,
    required this.onLiftDraftToStage,
    this.singularitySlot,
  });

  factory ChatComposerDock.fromFrame({
    Key? key,
    required PdaController controller,
    required ChatSessionFrame frame,
    required ChatComposerController composerController,
    required ChatSessionConfigController configController,
    required ChatOverlayStateController overlayController,
    required void Function(String message) onShowMessage,
    required SkyIslandsStageController? workspaceStage,
    required Future<void> Function(
      HubRemoteConfigOption opt,
      String value, {
      Duration deferDispatch,
    })
    onApplyConfigOption,
    required void Function(Offset globalPosition, int pointerId)?
    onLiftDraftToStage,
    Widget? singularitySlot,
  }) => ChatComposerDock(
    key: key,
    controller: controller,
    nodeId: frame.nodeId,
    sessionId: frame.sessionId,
    composerController: composerController,
    configController: configController,
    mirror: frame.mirror,
    catalogOverlay: frame.catalogOverlay,
    sessionTitle: frame.title,
    isRunning: frame.isRunningForComposer,
    resolvedStatus: frame.resolvedStatus,
    runtimeState: frame.runtimeState,
    isLocal: frame.isLocal,
    remoteNodeName: frame.remoteNodeName,
    currentAgentId: frame.currentAgentId,
    replyBranch: frame.replyBranch,
    isRoomMode: frame.isRoomMode,
    roomStyle: frame.roomStyle,
    surface: frame.surface,
    overlaysAllowed: frame.overlaysAllowed,
    pendingApprovals: frame.pendingApprovals,
    approvalMaxHeight: frame.approvalMaxHeight,
    submitApproval: (outcome) {
      final err = controller.decideApproval(
        request: frame.pendingApprovals.first,
        outcome: outcome,
      );
      if (err != null) onShowMessage('Approval failed: $err');
      return err == null;
    },
    settingsOpenNotifier: overlayController.settingsOpenNotifier,
    fleetDrawerOpenNotifier: overlayController.fleetDrawerOpenNotifier,
    workspaceStage: workspaceStage,
    onApplyConfigOption: onApplyConfigOption,
    onLiftDraftToStage: onLiftDraftToStage,
    singularitySlot: singularitySlot,
  );

  final PdaController controller;
  final String nodeId;
  final String sessionId;
  final ChatComposerController composerController;
  final ChatSessionConfigController configController;
  final RemoteSessionMirror? mirror;
  final PdaRemoteSessionCatalogOverlay? catalogOverlay;
  final String sessionTitle;
  final bool isRunning;
  final PdaResolvedRunStatus resolvedStatus;
  final PdaSessionRuntimeState runtimeState;
  final bool isLocal;
  final String? remoteNodeName;
  final String currentAgentId;
  final PdaSideBranch? replyBranch;
  final bool isRoomMode;
  final RoomStyle roomStyle;
  final PolyglotSurfaceTheme surface;
  final bool overlaysAllowed;
  final List<HubRemoteApprovalRequest> pendingApprovals;
  final double approvalMaxHeight;
  final bool Function(HubApprovalOutcome outcome) submitApproval;
  final ValueNotifier<bool> settingsOpenNotifier;
  final ValueNotifier<bool> fleetDrawerOpenNotifier;
  final SkyIslandsStageController? workspaceStage;
  final Future<void> Function(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch,
  })
  onApplyConfigOption;
  final void Function(Offset globalPos, int pointerId)? onLiftDraftToStage;
  final Widget? singularitySlot;

  @override
  Widget build(BuildContext context) {
    final stage = workspaceStage;
    final dockListenable = Listenable.merge(<Listenable>[
      composerController,
      composerController.intellisense,
      composerController.attachments,
      composerController.voice,
      composerController.voice.snapshotListenable,
      composerController.queueDropArmedListenable,
      if (stage != null) stage.composerDropArmedListenable,
    ]);

    return ListenableBuilder(
      listenable: dockListenable,
      builder: (context, _) => _buildDockContent(context),
    );
  }

  Widget _buildDockContent(BuildContext context) {
    final colors = context.colors;
    final inSideBranch = replyBranch != null;
    final intellisense = composerController.intellisense;
    final attachments = composerController.attachments;
    final voice = composerController.voice;
    final shellMode = inSideBranch
        ? PdaComposerShellMode.none
        : intellisense.shellMode;
    final inShellMode = shellMode != PdaComposerShellMode.none;
    final steerSelected =
        !inSideBranch &&
        !inShellMode &&
        !isRoomMode &&
        isRunning &&
        isLocal &&
        composerController.dispatchMode == 'steer';
    final armedFanout = inSideBranch ? null : composerController.armedFanout;

    final hintText = _resolveHintText(
      inShellMode: inShellMode,
      shellMode: shellMode,
      inSideBranch: inSideBranch,
      armedFanout: armedFanout,
      steerSelected: steerSelected,
    );

    final hasStagedMedia =
        (!inSideBranch && attachments.hasPendingAttachments) ||
        (!inSideBranch && voice.stagedVoiceClip != null);
    final liveStatusLabel =
        isRunning &&
            !inShellMode &&
            !hasStagedMedia &&
            armedFanout == null &&
            !steerSelected
        ? (inSideBranch ? 'Thinking…' : resolvedStatus.label)
        : null;
    final liveStatusColor = isRunning
        ? (isRoomMode
              ? roomStyle.accentWarm
              : chatStatusColor(
                  colors,
                  inSideBranch ? PdaRunPhase.thinking : resolvedStatus.phase,
                ))
        : null;

    final quotedSnippet = composerController.quotedSnippet;
    final pendingQuoteSegments = quotedSnippet != null
        ? parseQuotedSnippetSegments(quotedSnippet)
        : const <QuotedPromptSegment>[];
    final hasQuotedContext = pendingQuoteSegments.isNotEmpty;

    final quotedContextSlot = hasQuotedContext
        ? KeyedSubtree(
            key: const ValueKey<String>('composer-quoted-context-pill'),
            child: QuotedContextPill(
              segments: pendingQuoteSegments,
              isRoomMode: isRoomMode,
              roomStyle: roomStyle,
              allowVerticalScrollCoexistence: true,
              onDismiss: composerController.clearQuotedSnippet,
              onDismissSegment: composerController.removeQuotedSegment,
            ),
          )
        : null;

    final attachmentStripSlot =
        (!inSideBranch && attachments.hasPendingAttachments)
        ? ComposerAttachmentStrip(
            attachments: attachments.pendingAttachments,
            onRemove: composerController.removePendingAttachment,
            onRetry: isLocal ? null : composerController.retryPendingAttachment,
            scrollable: false,
          )
        : null;

    final accessories = <Widget>[
      ..._buildTopAccessorySlots(context, inSideBranch: inSideBranch),
      if (inSideBranch)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: _ChatBranchReplyStrip(
            colors: colors,
            branch: replyBranch!,
            onClear: composerController.clearReplyBranch,
          ),
        ),
      if (inShellMode)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: PdaComposerShellPill(
            mode: shellMode,
            remoteNodeName: remoteNodeName,
            onToggleMode: () => intellisense.toggleShellMode(
              composerController.textController,
              composerController.focusNode,
            ),
            onExit: () => intellisense.exitShellMode(
              composerController.textController,
              composerController.focusNode,
            ),
          ),
        ),
      if (armedFanout != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: _ChatArmedFanoutStrip(
            colors: colors,
            config: armedFanout,
            onEdit: () => unawaited(
              composerController.handleConfigureFanout(context, currentAgentId),
            ),
            onDismiss: composerController.clearArmedFanout,
          ),
        ),
    ];

    final cardDropArmed =
        workspaceStage?.composerDropArmedListenable.value ?? false;
    final queueDropArmed = composerController.queueDropArmed;
    final isDropArmed = cardDropArmed || queueDropArmed;
    final dropHint = queueDropArmed
        ? 'RELEASE TO EDIT · DRAFT → QUEUE'
        : 'DROP TO ATTACH CONTEXT';

    return SkyIslandSoloComposer(
      key: composerController.composerKey,
      surface: surface,
      roomStyle: roomStyle,
      isRoomMode: isRoomMode,
      textController: composerController.textController,
      focusNode: composerController.focusNode,
      isFocused: composerController.isFocused,
      isRunning: isRunning,
      isSending: composerController.isSending,
      isPickingAttachment: attachments.pickingAttachment,
      hasPendingAttachments: !inSideBranch && attachments.hasPendingAttachments,
      inSideBranch: inSideBranch,
      inShellMode: inShellMode,
      shellMode: shellMode,
      hintText: hintText,
      liveStatusLabel: liveStatusLabel,
      liveStatusColor: liveStatusColor,
      voiceSnapshot: voice.snapshot,
      isVoiceStarting: voice.isVoiceStarting,
      voicePlaybackListenable: controller.voicePlaybackListenable,
      stagedVoiceClip: inSideBranch ? null : voice.stagedVoiceClip,
      onToggleStagedVoicePlay: () => unawaited(
        voice.toggleStagedVoicePlayback(
          isSending: composerController.isSending,
        ),
      ),
      onRemoveStagedVoiceClip: () =>
          voice.removeStagedVoiceClip(isSending: composerController.isSending),
      hasContextStrips: hasQuotedContext || armedFanout != null,
      isDropTargetArmed: isDropArmed,
      dropTargetHint: dropHint,
      swallowPulseEpoch: composerController.swallowEpoch,
      quotedContextSlot: quotedContextSlot,
      attachmentStripSlot: attachmentStripSlot,
      topAccessorySlots: accessories,
      singularitySlot: singularitySlot,
      onHeightChanged: composerController.updateDockHeight,
      onPickAttachmentSource: (source) => unawaited(
        composerController.handlePickAttachmentFromSource(
          source,
          isLocal: isLocal,
        ),
      ),
      onSend: ({dispatchModeOverride}) => unawaited(
        composerController.handleSend(
          dispatchModeOverride: dispatchModeOverride,
        ),
      ),
      onStop: () {
        if (inSideBranch) {
          unawaited(composerController.handleCancelBranch(replyBranch!));
        } else {
          controller.cancelTurn(nodeId, sessionId);
        }
      },
      onLiftDraftToStage: onLiftDraftToStage,
      onVoiceCancel: () => unawaited(voice.cancelRecording()),
      onVoiceSend: () =>
          unawaited(composerController.handleFinishAndSendVoiceRecording()),
      onVoiceStageClip: () => unawaited(voice.finishAndStageRecording()),
      onVoiceLockHandsFree: voice.lockHandsFree,
      onVoiceHoldStart: (origin) => voice.onVoiceHoldStart(
        origin,
        isSending: composerController.isSending,
      ),
      onVoicePointerMove: voice.onVoicePointerMove,
      onVoicePointerUp: (_) => unawaited(
        voice.onVoicePointerUp(
          onFinishAndSend: composerController.handleFinishAndSendVoiceRecording,
        ),
      ),
      onVoicePointerCancel: (_) => unawaited(voice.onVoicePointerCancel()),
    );
  }

  String _resolveHintText({
    required bool inShellMode,
    required PdaComposerShellMode shellMode,
    required bool inSideBranch,
    required PdaFanoutConfig? armedFanout,
    required bool steerSelected,
  }) {
    if (inShellMode) {
      return shellMode == PdaComposerShellMode.localOnly
          ? 'Run private shell command…'
          : 'Run shell command (shared with agent)…';
    }
    if (inSideBranch) {
      return 'Follow up in ${replyBranch!.displayLabel}…';
    }
    if (armedFanout != null) {
      return 'Broadcast prompt to ${armedFanout.targets.length} branches…';
    }
    if (composerController.attachments.hasPendingAttachments ||
        composerController.voice.stagedVoiceClip != null) {
      return 'Add a caption or swipe → to send…';
    }
    if (steerSelected) {
      return 'Steer active turn immediately…';
    }
    if (isRoomMode) {
      return roomStyle.text(
        'room.input_placeholder',
        fallback: 'Write a message…',
      );
    }
    return isRunning
        ? 'Queue follow-up prompt or !cmd…'
        : 'Ask or type /cmd, @file, !cmd…';
  }

  List<Widget> _buildTopAccessorySlots(
    BuildContext context, {
    required bool inSideBranch,
  }) {
    final intellisense = composerController.intellisense;
    final showCompletionPopover = intellisense.shouldShowPopover(
      inSideBranch: inSideBranch,
    );
    return <Widget>[
      if (pendingApprovals.isNotEmpty)
        Padding(
          key: const ValueKey<String>('chat-approval-sheet-slot'),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: ValueListenableBuilder<Map<String, String>>(
            valueListenable: configController.optimisticConfigListenable,
            builder: (context, _, _) {
              final config = configController.resolveSettingsConfig(mirror);
              final modeOption = config.modeOption;
              final activeApproval = pendingApprovals.first;
              final approvalDetail = catalogOverlay?.approvalDetail(
                activeApproval.approvalId,
              );
              return ApprovalSheetCard(
                request: activeApproval,
                detailState: approvalDetail,
                onLoadMoreDetail: isLocal
                    ? null
                    : () => unawaited(
                        controller.loadMoreApprovalDetail(
                          nodeId: nodeId,
                          sessionId: sessionId,
                          approvalId: activeApproval.approvalId,
                        ),
                      ),
                pendingCount: pendingApprovals.length,
                maxHeight: approvalMaxHeight,
                onDecide: submitApproval,
                onEnableBypassAndDecide: config.isBypassPermissions
                    ? null
                    : (outcome) {
                        if (!submitApproval(outcome)) return;
                        if (modeOption != null) {
                          unawaited(
                            onApplyConfigOption(
                              modeOption,
                              ChatSessionConfigController
                                  .bypassPermissionsValue,
                            ),
                          );
                        }
                      },
              );
            },
          ),
        ),
      if (pendingApprovals.isEmpty && runtimeState.subagents.isNotEmpty)
        Padding(
          key: const ValueKey<String>('chat-subagents-pill-slot'),
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              onTap: () => unawaited(
                SubagentsSheet.show(
                  context,
                  subagents: runtimeState.subagents,
                  allEntries:
                      mirror?.entries ?? const <HubRemoteTranscriptEntry>[],
                ),
              ),
              borderRadius: BorderRadius.circular(999),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: context.colors.bgElevated.withValues(alpha: 0.86),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: context.colors.borderSubtle.withValues(alpha: 0.48),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: runtimeState.hasRunningSubagents
                            ? context.colors.accentPrimary
                            : context.colors.statusOk,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Subagents (${runtimeState.subagents.length})',
                      style: PolyglotTypography.uiLabel(
                        context.colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 14,
                      color: context.colors.textMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      if (pendingApprovals.isEmpty &&
          controller.isSyncPaused(nodeId, sessionId))
        Padding(
          key: const ValueKey<String>('chat-sync-paused-slot'),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: ChatSyncPausedBanner(
            onResync: () =>
                unawaited(controller.forceResyncSession(nodeId, sessionId)),
          ),
        ),
      if (pendingApprovals.isEmpty &&
          shouldShowChatAttentionBanner(
            resolvedStatus,
            hasQueuedWork: runtimeState.hasQueuedWork,
          ))
        Padding(
          key: const ValueKey<String>('chat-attention-status-slot'),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: ChatAttentionStatusCard(
            resolvedStatus: resolvedStatus,
            onResync: () =>
                unawaited(controller.forceResyncSession(nodeId, sessionId)),
            onResumeQueue: () =>
                unawaited(composerController.handleQueueAction('resume')),
          ),
        ),
      if (pendingApprovals.isEmpty)
        ValueListenableBuilder<bool>(
          valueListenable: fleetDrawerOpenNotifier,
          builder: (context, fleetOpen, _) => SkyFleetBuoy(
            key: const ValueKey<String>('chat-sky-fleet-buoy-slot'),
            runningCount: runtimeState.runningBackgroundTaskCount,
            pulseEpoch: runtimeState.childCompletionPulseEpoch,
            isDrawerOpen: overlaysAllowed && fleetOpen,
            onTap: () {
              FocusScope.of(context).unfocus();
              workspaceStage?.collapseOverlays();
              settingsOpenNotifier.value = false;
              fleetDrawerOpenNotifier.value = !fleetDrawerOpenNotifier.value;
            },
          ),
        ),
      if (pendingApprovals.isEmpty && runtimeState.hasQueuedWork)
        Padding(
          key: const ValueKey<String>('chat-sky-queue-rail-slot'),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: SkyQueueRailIsland(
            runtimeState: runtimeState,
            swapInFlight: composerController.isQueueSwapInFlight,
            onQueueAction: composerController.handleQueueAction,
            onAtomicSwap: composerController.handleQueueAtomicSwap,
            onDropArmedChanged: composerController.setQueueDropArmed,
          ),
        ),
      if (showCompletionPopover)
        Padding(
          key: const ValueKey<String>('chat-completion-popover-slot'),
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: PdaComposerCompletionPopover(
            kind: intellisense.activeTrigger!.kind,
            query: intellisense.activeTrigger!.query,
            slashItems: intellisense.slashSuggestions(
              inSideBranch: inSideBranch,
            ),
            atItems: intellisense.atSuggestions(inSideBranch: inSideBranch),
            loading: intellisense.loadingSuggestions,
            onSelectSlash: (item) => intellisense.applyTriggerReplacement(
              item.insertText,
              composerController.textController,
              composerController.focusNode,
            ),
            onSelectAt: (item) => intellisense.applyTriggerReplacement(
              item.insertText,
              composerController.textController,
              composerController.focusNode,
            ),
            onDismiss: intellisense.dismissPopover,
          ),
        ),
    ];
  }
}

final class _ChatBranchReplyStrip extends StatelessWidget {
  const _ChatBranchReplyStrip({
    required this.colors,
    required this.branch,
    required this.onClear,
  });

  final PolyglotColors colors;
  final PdaSideBranch branch;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('chat-branch-reply-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: [
          Icon(Icons.reply_rounded, size: 14, color: colors.accentPrimary),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Following up in ${branch.displayLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          InkWell(
            key: const ValueKey<String>('chat-branch-reply-clear'),
            borderRadius: BorderRadius.circular(8),
            onTap: onClear,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 15,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _ChatArmedFanoutStrip extends StatelessWidget {
  const _ChatArmedFanoutStrip({
    required this.colors,
    required this.config,
    required this.onEdit,
    required this.onDismiss,
  });

  final PolyglotColors colors;
  final PdaFanoutConfig config;
  final VoidCallback onEdit;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final labels = config.targets.map((t) => t.displayLabel).join(' · ');
    return Container(
      key: const ValueKey<String>('chat-armed-fanout-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: [
          Icon(Icons.call_split_rounded, size: 14, color: colors.accentPrimary),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Fanout (${config.targets.length}): $labels',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: onEdit,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                'Edit',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 10.5,
                ),
              ),
            ),
          ),
          InkWell(
            key: const ValueKey<String>('armed-fanout-dismiss'),
            borderRadius: BorderRadius.circular(999),
            onTap: onDismiss,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 15,
                color: colors.accentPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
