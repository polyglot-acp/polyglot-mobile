import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HapticFeedback, MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_attachments.dart';
import '../state/pda_branches.dart';
import '../state/pda_controller.dart';
import '../state/pda_session_mirror.dart';
import '../state/pda_voice_audio_bridge.dart';
import '../state/pda_voice_models.dart';
import '../state/pda_voice_stt.dart';
import 'sheets/branch_fanout_sheet.dart';
import 'sheets/switch_provider_sheet.dart';
import 'widgets/aerospace_controls.dart';
import 'widgets/approval_sheet_card.dart';
import 'widgets/chat_picker_sheets.dart';
import 'widgets/chat_session_actions_sheet.dart';
import 'widgets/code_quick_bar.dart';
import 'widgets/composer_attachments.dart';
import 'widgets/composer_intellisense.dart';
import 'widgets/inline_anchor_branch_strip.dart';
import 'widgets/liquid_spring_physics.dart';
import 'widgets/polyglot_surface_theme.dart';
import 'widgets/room_action_whitelist.dart';
import 'widgets/room_quote_strip.dart';
import 'widgets/room_style.dart';
import 'widgets/transcript_entry_card.dart';
import 'widgets/voice_recorder_overlay.dart';

part 'chat_screen_models.dart';
part 'chat_screen_actions.dart';
part 'chat_screen_composer.dart';
part 'chat_screen_timeline.dart';
part 'chat_screen_voice.dart';

/// Full-screen Aerospace streaming session screen for Polyglot PDA.
final class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
  });

  final PdaController controller;
  final String nodeId;
  final String sessionId;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

final class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _composerController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _composerFocusNode = FocusNode();

  static const String _kBypassPermissionsValue = 'bypass-permissions';

  bool _atBottom = true;
  bool _sending = false;
  bool _pickingAttachment = false;
  bool _composerFocused = false;
  bool _switchingProvider = false;
  bool _branchActionInFlight = false;
  String _dispatchMode = 'normal';
  String? _replyBranchId;
  String? _quotedSnippet;
  String? _markedParagraphKey;
  PdaFanoutConfig? _armedFanout;
  PdaComposerShellMode _shellMode = PdaComposerShellMode.none;
  ComposerTrigger? _activeTrigger;
  bool _popoverDismissed = false;
  String _dismissedTriggerKey = '';
  List<String> _workspaceFiles = const <String>[];
  bool _loadingSuggestions = false;
  final List<PdaPendingAttachment> _pendingAttachments =
      <PdaPendingAttachment>[];
  final Map<String, HubRelayCancellationToken> _uploadCancelTokens =
      <String, HubRelayCancellationToken>{};
  final Map<String, String> _optimisticConfigValues = <String, String>{};
  PdaVoiceRecordingSnapshot _voiceSnapshot = PdaVoiceRecordingSnapshot.inactive;
  PdaVoiceSttSession? _voiceSttSession;
  StreamSubscription<VoicePcmFrame>? _voicePcmSub;
  StreamSubscription<PdaVoiceSttUpdate>? _voiceSttSub;
  Offset? _voiceHoldOrigin;
  int _voiceGestureSeq = 0;
  int? _voiceActiveStartSeq;
  bool _voicePointerDown = false;
  bool _voiceStarting = false;
  late Listenable _chatListenable;

  Listenable _createChatListenable() => Listenable.merge(<Listenable>[
    widget.controller.sessionListenableFor(widget.nodeId, widget.sessionId),
    widget.controller.settingsListenable,
    widget.controller.voiceStore,
  ]);

  @override
  void initState() {
    super.initState();
    _chatListenable = _createChatListenable();
    widget.controller.voiceCancelEpoch.addListener(_onVoiceBackgroundCancel);
    _scrollController.addListener(_onScroll);
    _composerFocusNode.addListener(_onFocusChanged);
    _composerController.addListener(_onComposerChanged);
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.voiceCancelEpoch.removeListener(
        _onVoiceBackgroundCancel,
      );
      widget.controller.voiceCancelEpoch.addListener(_onVoiceBackgroundCancel);
    }
    if (!identical(oldWidget.controller, widget.controller) ||
        oldWidget.nodeId != widget.nodeId ||
        oldWidget.sessionId != widget.sessionId) {
      _voiceGestureSeq++;
      _voicePointerDown = false;
      _voiceHoldOrigin = null;
      final hadActiveVoice = _voiceSnapshot.isRecording || _voiceStarting;
      _voiceStarting = false;
      _voiceActiveStartSeq = null;
      unawaited(oldWidget.controller.stopVoicePlayback());
      if (hadActiveVoice) {
        unawaited(_cleanupVoiceCapture(cancelNative: true));
      }
      _chatListenable = _createChatListenable();
      _quotedSnippet = null;
      _markedParagraphKey = null;
    }
  }

  @override
  void dispose() {
    widget.controller.voiceCancelEpoch.removeListener(_onVoiceBackgroundCancel);
    _voiceGestureSeq++;
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    final hadActiveVoice = _voiceSnapshot.isRecording || _voiceStarting;
    _voiceStarting = false;
    _voiceActiveStartSeq = null;
    unawaited(_voicePcmSub?.cancel());
    unawaited(_voiceSttSub?.cancel());
    unawaited(_voiceSttSession?.close());
    if (hadActiveVoice) {
      unawaited(widget.controller.voiceAudioBridge.cancelRecording());
    }
    unawaited(widget.controller.stopVoicePlayback());
    for (final token in _uploadCancelTokens.values) {
      token.cancel();
    }
    _uploadCancelTokens.clear();
    for (final item in _pendingAttachments) {
      final transferId = item.transferId;
      if (item.isUploading && transferId != null && transferId.isNotEmpty) {
        unawaited(
          widget.controller.abortRemoteAttachmentUpload(
            nodeId: widget.nodeId,
            transferId: transferId,
            reason: 'chat_screen_disposed',
          ),
        );
      }
    }
    _composerController.removeListener(_onComposerChanged);
    _composerFocusNode.removeListener(_onFocusChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _composerController.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  void _updateState(VoidCallback fn) => setState(fn);

  void _onVoiceBackgroundCancel() => _handleVoiceBackgroundCancel();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _chatListenable,
      builder: (context, _) {
        final colors = context.colors;
        final mirror = widget.controller.mirrorFor(
          widget.nodeId,
          widget.sessionId,
        );
        final header = mirror?.header;
        final node = widget.controller.nodeById(widget.nodeId);
        final isLocal = widget.controller.isLocalNode(widget.nodeId);
        final title = (header?.title.trim().isNotEmpty ?? false)
            ? header!.title.trim()
            : (isLocal ? 'Local Session' : 'Remote Session');
        final resolvedStatus = widget.controller.resolveRunStatus(
          widget.nodeId,
          widget.sessionId,
        );
        final runtimeState = widget.controller.runtimeStateFor(
          widget.nodeId,
          widget.sessionId,
        );
        final isRunning = resolvedStatus.isActive;
        final statusColor = _ChatScreenActions._statusColor(colors, resolvedStatus.phase);
        final pendingApprovals =
            mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
        final sideBranches = widget.controller.sideBranchesFor(
          widget.nodeId,
          widget.sessionId,
        );
        final groupedBranches = groupSideBranchesByAnchor(sideBranches);
        PdaSideBranch? replyBranch;
        if (_replyBranchId != null) {
          for (final group in groupedBranches.values) {
            for (final b in group) {
              if (b.branchId == _replyBranchId) {
                replyBranch = b;
                break;
              }
            }
            if (replyBranch != null) break;
          }
        }
        final showChainOfThought = widget.controller
            .showChainOfThoughtForSession(widget.sessionId);
        final isRoomMode = widget.controller.isRoomMode;
        final roomStyle = RoomStyle.fromPack(
          widget.controller.roomPack,
          brightness: Theme.of(context).brightness,
        );
        final surface = context.surfaceThemeFor(
          isRoomMode: isRoomMode,
          roomStyle: roomStyle,
        );
        final pendingApprovalToolCallIds = <String>{
          for (final req in pendingApprovals)
            if ((req.permission?.toolCallId ?? '').trim().isNotEmpty)
              req.permission!.toolCallId!.trim(),
        };
        final pendingApprovalNames = <String>{
          for (final req in pendingApprovals) ...[
            if ((req.permission?.toolName ?? '').trim().isNotEmpty)
              req.permission!.toolName!.trim().toLowerCase(),
            if ((req.permission?.title ?? '').trim().isNotEmpty)
              req.permission!.title!.trim().toLowerCase(),
          ],
        };
        final allEntries =
            mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
        final rawMainlineEntries = filterEntriesForBranch(
          allEntries,
          activeBranchId: null,
        );
        final mainlineEntries = rawMainlineEntries
            .where((e) {
              if (!showChainOfThought &&
                  _ChatScreenTimeline._isThoughtEntry(e)) {
                return false;
              }
              if (isRoomMode &&
                  !_ChatScreenTimeline._shouldDisplayEntryInRoomMode(
                    e,
                    pendingApprovalToolCallIds: pendingApprovalToolCallIds,
                    pendingApprovalNames: pendingApprovalNames,
                  )) {
                return false;
              }
              return true;
            })
            .toList(growable: false);
        final rows = _ChatScreenTimeline._buildRows(
          mainlineEntries,
          isRoomMode: isRoomMode,
        );
        final timelineItems = _ChatScreenTimeline._buildTimelineItems(
          mainlineRows: rows,
          groupedBranches: groupedBranches,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
          isRoomMode: isRoomMode,
        );
        final showRoomFooter = isRoomMode && roomStyle.hasFooterDecoration;
        final hasLoadMore = mirror?.hasMoreBefore ?? false;
        final effectiveOptions = _effectiveConfigOptions(mirror);
        final extraConfigOptions = effectiveOptions
            .where(
              (opt) =>
                  !_ChatScreenTimeline._isModelOption(opt) &&
                  !_ChatScreenTimeline._isThoughtOption(opt) &&
                  !_ChatScreenTimeline._isModeOption(opt),
            )
            .toList(growable: false);
        final currentAgentId = header?.agentId.trim() ?? '';
        final nodeAgents = widget.controller.agentsForNode(widget.nodeId);
        String currentAgentLabel = currentAgentId;
        for (final a in nodeAgents) {
          if (a.id == currentAgentId && a.name.trim().isNotEmpty) {
            currentAgentLabel = a.name.trim();
            break;
          }
        }
        final fallbackSpeakerLabel =
            (header?.currentModelLabel != null &&
                header!.currentModelLabel!.isNotEmpty)
            ? header.currentModelLabel!
            : (currentAgentLabel.isNotEmpty ? currentAgentLabel : null);

        // Surface live non-idle phase first so narrow mobile AppBars always show
        // what the agent is doing right now, followed by model and node name.
        final subtitleParts = <String>[
          if (resolvedStatus.phase != PdaRunPhase.idle) resolvedStatus.label,
          if (header?.currentModelLabel != null &&
              header!.currentModelLabel!.isNotEmpty)
            header.currentModelLabel!
          else if (header?.agentId.isNotEmpty ?? false)
            header!.agentId,
          if (node != null && node.name.isNotEmpty) node.name,
        ];

        final showCompletionPopover =
            replyBranch == null &&
            _activeTrigger != null &&
            !_popoverDismissed;
        final slashSuggestions =
            showCompletionPopover &&
                _activeTrigger!.kind == ComposerTriggerKind.slash
            ? buildSlashSuggestions(
                query: _activeTrigger!.query,
                availableCommands: widget.controller.availableCommandsFor(
                  widget.nodeId,
                  widget.sessionId,
                ),
                skills: widget.controller.availableSkillsFor(
                  widget.nodeId,
                  widget.sessionId,
                ),
              )
            : const <PdaSlashSuggestion>[];
        final atSuggestions =
            showCompletionPopover &&
                _activeTrigger!.kind == ComposerTriggerKind.at
            ? buildAtSuggestions(
                query: _activeTrigger!.query,
                workspaceFiles: _workspaceFiles,
                sessions: widget.controller.mentionableSessionsFor(
                  widget.nodeId,
                  widget.sessionId,
                ),
              )
            : const <PdaAtSuggestion>[];
        final showQuickBar =
            !isRoomMode &&
            !showCompletionPopover &&
            _composerFocused &&
            MediaQuery.viewInsetsOf(context).bottom > 80;
        final scaffoldBg = surface.paperBackground;
        final titleColor = surface.inkPrimary;
        final roomDotColor = resolvedStatus.isAttention
            ? statusColor
            : (resolvedStatus.isActive
                  ? roomStyle.accentWarm
                  : roomStyle.inkMuted.withValues(alpha: 0.72));

        return Scaffold(
          backgroundColor: scaffoldBg,
          appBar: LiquidAppBarPullSwitch(
            key: const ValueKey<String>('chat-ui-mode-pull-switch'),
            isRoomMode: isRoomMode,
            idleColor: isRoomMode ? roomStyle.inkMuted : colors.textMuted,
            armedColor: isRoomMode
                ? colors.accentPrimary
                : roomStyle.accentWarm,
            beadHighlightColor: scaffoldBg,
            onToggleMode: () => unawaited(widget.controller.toggleUiMode()),
            child: AppBar(
              backgroundColor: scaffoldBg,
              foregroundColor: titleColor,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              titleSpacing: 0,
              title: Semantics(
                header: true,
                child: isRoomMode
                    ? Row(
                        children: [
                          StatusDot(
                            color: roomDotColor,
                            size: 6,
                            pulsing:
                                resolvedStatus.isActive ||
                                resolvedStatus.isSyncing ||
                                resolvedStatus.phase ==
                                    PdaRunPhase.needsApproval,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                titleColor,
                                size: 15.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              surface.inkPrimary,
                              size: 15,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Semantics(
                            liveRegion: true,
                            child: Row(
                              children: [
                                StatusDot(
                                  color: statusColor,
                                  size: 5.5,
                                  pulsing:
                                      resolvedStatus.isActive ||
                                      resolvedStatus.isSyncing ||
                                      resolvedStatus.phase ==
                                          PdaRunPhase.needsApproval,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    subtitleParts.isEmpty
                                        ? resolvedStatus.label
                                        : subtitleParts.join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.monoBadge(
                                      resolvedStatus.isAttention
                                          ? statusColor
                                          : surface.inkMuted,
                                      size: 10.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
              ),
              actions: [
                if (!isRoomMode) ...[
                  Semantics(
                    button: true,
                    toggled: showChainOfThought,
                    label: showChainOfThought
                        ? 'Hide chain of thought'
                        : 'Show chain of thought',
                    child: IconButton(
                      key: const ValueKey<String>('chat-toggle-cot'),
                      tooltip: showChainOfThought
                          ? 'Hide chain of thought'
                          : 'Show chain of thought',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      icon: Icon(
                        Icons.psychology_outlined,
                        size: 20,
                        color: showChainOfThought
                            ? colors.accentPrimary
                            : colors.textMuted,
                      ),
                      onPressed: () => unawaited(
                        widget.controller.setSessionShowChainOfThought(
                          widget.sessionId,
                          !showChainOfThought,
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Resync session',
                    child: IconButton(
                      tooltip: 'Resync session',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      icon: Icon(
                        Icons.sync_rounded,
                        size: 20,
                        color: colors.textSecondary,
                      ),
                      onPressed: () => unawaited(
                        widget.controller.forceResyncSession(
                          widget.nodeId,
                          widget.sessionId,
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Session actions',
                    child: IconButton(
                      key: const ValueKey<String>('chat-session-actions-btn'),
                      tooltip: 'Session actions',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 20,
                        color: colors.textSecondary,
                      ),
                      onPressed: () => unawaited(
                        showChatSessionActionsSheet(
                          context,
                          controller: widget.controller,
                          nodeId: widget.nodeId,
                          sessionId: widget.sessionId,
                          title: title,
                          nodeName: node?.name ?? widget.nodeId,
                          workspacePath: header?.workspacePath ?? '',
                          modelLabel: fallbackSpeakerLabel,
                          entryCount:
                              header?.entryCount ?? mainlineEntries.length,
                          statusLabel: resolvedStatus.label,
                          entries: mainlineEntries,
                          onCompact: _handleCompact,
                          onDeleted: () {
                            if (mounted) {
                              Navigator.of(context).pop();
                            }
                          },
                          advancedOptions: extraConfigOptions,
                          onApplyConfigOption: _applyConfigOption,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ],
              bottom: isRoomMode
                  ? PreferredSize(
                      preferredSize: const Size.fromHeight(18),
                      child: RoomCurtainThread(
                        key: const ValueKey<String>('room-curtain-thread'),
                        roomStyle: roomStyle,
                        showChainOfThought: showChainOfThought,
                        onToggle: () => unawaited(
                          widget.controller.setSessionShowChainOfThought(
                            widget.sessionId,
                            !showChainOfThought,
                          ),
                        ),
                      ),
                    )
                  : PreferredSize(
                      preferredSize: const Size.fromHeight(1),
                      child: Divider(
                        height: 1,
                        thickness: 1,
                        color: surface.hairlineBorder,
                      ),
                    ),
            ),
          ),
          body: ColoredBox(
            color: scaffoldBg,
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        FocusScope.of(context).unfocus();
                        if (_markedParagraphKey != null) {
                          setState(() => _markedParagraphKey = null);
                        }
                      },
                      child: Stack(
                        children: [
                          if (timelineItems.isEmpty)
                            Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: (mirror == null ||
                                        (mirror.lastSeq == 0 &&
                                            (mirror.header?.entryCount ?? 0) >
                                                0))
                                    ? Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: isRoomMode
                                                  ? roomStyle.accentWarm
                                                  : colors.accentPrimary,
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            'Loading transcript…',
                                            style: PolyglotTypography.uiLabel(
                                              isRoomMode
                                                  ? roomStyle.inkMuted
                                                  : colors.textMuted,
                                              size: 12.5,
                                            ),
                                          ),
                                        ],
                                      )
                                    : Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            mirror.isSubscribed
                                                ? (rawMainlineEntries.isNotEmpty
                                                      ? roomStyle.text(
                                                          'room.filtered_empty',
                                                          fallback:
                                                              'Background activity hidden.',
                                                        )
                                                      : (isRoomMode
                                                            ? roomStyle.text(
                                                                'room.empty_prompt',
                                                                fallback:
                                                                    'Begin a quiet conversation.',
                                                              )
                                                            : 'Choose model, effort, or permissions below and start typing.'))
                                                : 'Subscribing to remote session…',
                                            textAlign: TextAlign.center,
                                            style: PolyglotTypography.body(
                                              isRoomMode
                                                  ? roomStyle.inkMuted
                                                  : colors.textMuted,
                                              size: 14,
                                            ),
                                          ),
                                          if (showRoomFooter)
                                            RoomFooterMark(
                                              roomStyle: roomStyle,
                                            ),
                                        ],
                                      ),
                              ),
                            )
                          else
                            ListView.builder(
                              controller: _scrollController,
                              reverse: true,
                              padding: const EdgeInsets.fromLTRB(
                                14,
                                10,
                                14,
                                14,
                              ),
                              itemCount:
                                  timelineItems.length +
                                  (hasLoadMore ? 1 : 0) +
                                  (showRoomFooter ? 1 : 0),
                              itemBuilder: (context, reverseIndex) {
                                if (showRoomFooter && reverseIndex == 0) {
                                  return RoomFooterMark(roomStyle: roomStyle);
                                }
                                final adjustedReverse = showRoomFooter
                                    ? reverseIndex - 1
                                    : reverseIndex;
                                if (hasLoadMore &&
                                    adjustedReverse == timelineItems.length) {
                                  return _buildLoadEarlierButton(
                                    context,
                                    mirror!,
                                  );
                                }
                                final item =
                                    timelineItems[timelineItems.length -
                                        1 -
                                        adjustedReverse];
                                return switch (item) {
                                  _EntryTimelineItem(:final row) =>
                                    TranscriptEntryCard(
                                      key: ValueKey(row.entry.id),
                                      entry: row.entry,
                                      showSpeakerHeader: row.showSpeakerHeader,
                                      fallbackSpeakerLabel:
                                          fallbackSpeakerLabel,
                                      attachments: widget.controller
                                          .entryAttachments(
                                            widget.nodeId,
                                            widget.sessionId,
                                            row.entry.id,
                                          ),
                                      voiceRecordResolver: (att) => widget
                                          .controller
                                          .voiceStore
                                          .findByAttachment(
                                            voiceId: att.voiceId,
                                            path: att.path,
                                            displayName: att.displayName,
                                          ),
                                      voicePlaybackListenable: widget
                                          .controller
                                          .voicePlaybackListenable,
                                      onToggleVoicePlay: (voiceId, path) =>
                                          unawaited(
                                            widget.controller
                                                .toggleVoicePlayback(
                                                  voiceId: voiceId,
                                                  localPath: path,
                                                ),
                                          ),
                                      onSeekVoice: (voiceId, posMs) =>
                                          unawaited(
                                            widget.controller.seekVoicePlayback(
                                              voiceId,
                                              posMs,
                                            ),
                                          ),
                                      onToggleVoicePin: (voiceId) => unawaited(
                                        widget.controller.toggleVoicePin(
                                          voiceId,
                                        ),
                                      ),
                                      isRoomMode: isRoomMode,
                                      roomStyle: roomStyle,
                                      markedParagraphKey: _markedParagraphKey,
                                      onToggleMarkParagraph: (key) {
                                        setState(
                                          () => _markedParagraphKey = key,
                                        );
                                      },
                                      onQuoteParagraph: (snippet) {
                                        setState(() {
                                          _quotedSnippet = snippet;
                                          _markedParagraphKey = null;
                                        });
                                        _composerFocusNode.requestFocus();
                                      },
                                      onTapLink: (url, _) =>
                                          unawaited(_openExternalUrl(url)),
                                    ),
                                  _ActivityGroupTimelineItem(
                                    :final entries,
                                    :final showSpeakerHeader,
                                  ) =>
                                    ActivityStepGroupCard(
                                      key: ValueKey<String>(
                                        'activity-group-${entries.first.id}',
                                      ),
                                      entries: entries,
                                      showSpeakerHeader: showSpeakerHeader,
                                      fallbackSpeakerLabel:
                                          fallbackSpeakerLabel,
                                      onTapLink: (url, _) =>
                                          unawaited(_openExternalUrl(url)),
                                    ),
                                  _RoomActionGroupTimelineItem(
                                    :final entries,
                                  ) =>
                                    RoomActionStatusPill(
                                      key: ValueKey<String>(
                                        'room-action-group-${entries.first.id}',
                                      ),
                                      entries: entries,
                                      roomStyle: roomStyle,
                                      pendingApprovalToolCallIds:
                                          pendingApprovalToolCallIds,
                                      pendingApprovalNames:
                                          pendingApprovalNames,
                                    ),
                                  _BranchStripTimelineItem(
                                    :final anchorEntryId,
                                    :final branches,
                                    :final isOrphan,
                                  ) =>
                                    InlineAnchorBranchStrip(
                                      key: ValueKey<String>(
                                        'branch-strip-host-${anchorEntryId.isEmpty ? 'orphan' : anchorEntryId}',
                                      ),
                                      anchorEntryId: anchorEntryId,
                                      branches: branches,
                                      allEntries: allEntries,
                                      replyTargetBranchId:
                                          replyBranch?.branchId,
                                      busy: _branchActionInFlight,
                                      isOrphan: isOrphan,
                                      showChainOfThought: showChainOfThought,
                                      attachmentsForEntry: (entryId) => widget
                                          .controller
                                          .entryAttachments(
                                            widget.nodeId,
                                            widget.sessionId,
                                            entryId,
                                          ),
                                      onToggleReplyTarget: (branch) {
                                        setState(() {
                                          _replyBranchId = branch?.branchId;
                                          if (branch != null) {
                                            _armedFanout = null;
                                          }
                                        });
                                        if (branch != null) {
                                          _composerFocusNode.requestFocus();
                                        }
                                      },
                                      onLandBranch: (b) =>
                                          unawaited(_handleLandBranch(b)),
                                      onPruneBranch: (b) =>
                                          unawaited(_handlePruneBranch(b)),
                                      onCancelBranch: (b) =>
                                          unawaited(_handleCancelBranch(b)),
                                      onTapLink: (url, _) =>
                                          unawaited(_openExternalUrl(url)),
                                    ),
                                };
                              },
                            ),
                          if (!_atBottom && timelineItems.isNotEmpty)
                            Positioned(
                              right: 14,
                              bottom: 12,
                              child: FloatingActionButton.small(
                                elevation: 2,
                                backgroundColor: surface.cardSurface,
                                foregroundColor: surface.inkPrimary,
                                shape: CircleBorder(
                                  side: BorderSide(
                                    color: surface.hairlineBorder,
                                  ),
                                ),
                                onPressed: () {
                                  setState(() => _atBottom = true);
                                  _scrollToBottom();
                                },
                                child: const Icon(
                                  Icons.arrow_downward_rounded,
                                  size: 18,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (pendingApprovals.isNotEmpty)
                    ApprovalSheetCard(
                      request: pendingApprovals.first,
                      pendingCount: pendingApprovals.length,
                      onDecide: (outcome) {
                        final err = widget.controller.decideApproval(
                          request: pendingApprovals.first,
                          outcome: outcome,
                        );
                        if (err != null && mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Approval failed: $err')),
                          );
                        }
                      },
                    ),
                  if (pendingApprovals.isEmpty &&
                      _shouldShowLiveStatusBanner(resolvedStatus))
                    _buildLiveStatusBanner(
                      context,
                      resolvedStatus: resolvedStatus,
                      isLocal: isLocal,
                    ),
                  if (runtimeState.hasQueuedWork)
                    _buildPromptQueueStrip(
                      context,
                      runtimeState: runtimeState,
                      isLocal: isLocal,
                    ),
                  if (showCompletionPopover)
                    PdaComposerCompletionPopover(
                      kind: _activeTrigger!.kind,
                      query: _activeTrigger!.query,
                      slashItems: slashSuggestions,
                      atItems: atSuggestions,
                      loading: _loadingSuggestions,
                      onSelectSlash: (item) =>
                          _applyTriggerReplacement(item.insertText),
                      onSelectAt: (item) =>
                          _applyTriggerReplacement(item.insertText),
                      onDismiss: _dismissPopover,
                    ),
                  AnimatedSize(
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    child: showQuickBar
                        ? CodeQuickBar(
                            onInsertToken: _insertToken,
                            onCompact: () => unawaited(_handleCompact()),
                          )
                        : const SizedBox.shrink(),
                  ),
                  _buildComposer(
                    context,
                    isRunning: replyBranch != null
                        ? replyBranch.isRunning
                        : isRunning,
                    isLocal: isLocal,
                    remoteNodeName: isLocal ? null : node?.name,
                    configOptions: effectiveOptions,
                    currentAgentId: currentAgentId,
                    currentAgentLabel: currentAgentLabel,
                    hasNodeAgents: nodeAgents.isNotEmpty,
                    replyBranch: replyBranch,
                    isRoomMode: isRoomMode,
                    roomStyle: roomStyle,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

}
