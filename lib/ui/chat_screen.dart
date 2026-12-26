import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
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
import '../state/quoted_prompt_parser.dart';
import 'sheets/branch_fanout_sheet.dart';
import 'sheets/switch_provider_sheet.dart';
import 'sky_islands/sky_island_arc_dial.dart';
import 'sky_islands/sky_island_solo_composer.dart';
import 'sky_islands/sky_island_tokens.dart';
import 'widgets/approval_sheet_card.dart';
import 'widgets/assistant_markdown_blocks.dart';
import 'widgets/chat_floating_header.dart';
import 'widgets/chat_picker_sheets.dart';
import 'widgets/chat_session_actions_sheet.dart';
import 'widgets/chat_settings_constellation_overlay.dart';
import 'widgets/child_completion_portal_chip.dart';
import 'widgets/composer_attachments.dart';
import 'widgets/composer_intellisense.dart';
import 'widgets/floating_island.dart';
import 'widgets/inline_anchor_branch_strip.dart';
import 'widgets/polyglot_surface_theme.dart';
import 'widgets/quoted_context_pill.dart';
import 'widgets/room_action_whitelist.dart';
import 'widgets/room_style.dart';
import 'widgets/sky_fleet_drawer.dart';
import 'widgets/sky_queue_rail_island.dart';
import 'widgets/transcript_entry_card.dart';
import 'workspace/peelable_message_wrapper.dart';
import 'workspace/singularity_mass_slot.dart';
import 'workspace/sky_islands_models.dart';
import 'workspace/sky_islands_overlay_layers.dart';
import 'workspace/sky_islands_stage_controller.dart';

part 'chat_screen_models.dart';
part 'chat_screen_actions.dart';
part 'chat_screen_composer.dart';
part 'chat_screen_timeline.dart';
part 'chat_screen_voice.dart';
part 'chat_screen_workspace.dart';

/// Full-screen Aerospace streaming session screen for Polyglot PDA.
final class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
    this.initialQuotedSnippet,
  });

  final PdaController controller;
  final String nodeId;
  final String sessionId;
  final String? initialQuotedSnippet;

  @visibleForTesting
  static int debugTimelineBuildCount = 0;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

final class _ChatScreenState extends State<ChatScreen>
    with TickerProviderStateMixin {
  final TextEditingController _composerController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _composerFocusNode = FocusNode();
  final GlobalKey _stackKey = GlobalKey();
  final GlobalKey<SkyIslandSoloComposerState> _composerKey = GlobalKey();
  final ValueNotifier<bool> _queueDropArmed = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _settingsOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _fleetDrawerOpenNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _arcRecedeCanvas = ValueNotifier<bool>(false);
  late final Listenable _overlayRecedeListenable;
  late final Listenable _altitude2OverlayListenable;
  late final Listenable _headerCrownListenable;
  late Listenable _popScopeListenable;

  static const String _kBypassPermissionsValue = 'bypass-permissions';

  final ValueNotifier<bool> _atBottomNotifier = ValueNotifier<bool>(true);
  double _dockHeight = 96.0;
  bool _sending = false;
  bool _pickingAttachment = false;
  bool _composerFocused = false;
  bool _switchingProvider = false;
  bool _branchActionInFlight = false;
  bool _creatingWorkspaceSession = false;
  bool _queueSwapInFlight = false;
  bool _wasKeyboardOpen = false;
  Offset _settingsOriginOffset = Offset.zero;
  String _dispatchMode = 'normal';
  String? _replyBranchId;
  String? _quotedSnippet;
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
  final ValueNotifier<Map<String, String>> _optimisticConfigNotifier =
      ValueNotifier<Map<String, String>>(const <String, String>{});
  final ValueNotifier<PdaVoiceRecordingSnapshot> _voiceSnapshotNotifier =
      ValueNotifier<PdaVoiceRecordingSnapshot>(
        PdaVoiceRecordingSnapshot.inactive,
      );
  PdaVoiceRecordingSnapshot get _voiceSnapshot => _voiceSnapshotNotifier.value;
  set _voiceSnapshot(PdaVoiceRecordingSnapshot value) {
    if (_voiceSnapshotNotifier.value != value) {
      _voiceSnapshotNotifier.value = value;
    }
  }
  PdaStagedVoiceClip? _stagedVoiceClip;
  PdaVoiceSttSession? _voiceSttSession;
  StreamSubscription<VoicePcmFrame>? _voicePcmSub;
  StreamSubscription<PdaVoiceSttUpdate>? _voiceSttSub;
  Offset? _voiceHoldOrigin;
  int _voiceGestureSeq = 0;
  int? _voiceActiveStartSeq;
  bool _voicePointerDown = false;
  bool _voiceStarting = false;
  int _draftLiftSeq = 0;
  int _composerSwallowEpoch = 0;
  SkyIslandsStageController? _workspaceStage;
  late Listenable _chatListenable;

  Listenable _createChatListenable() => Listenable.merge(<Listenable>[
    widget.controller.sessionListenableFor(widget.nodeId, widget.sessionId),
    widget.controller.settingsListenable,
    widget.controller.voiceStore,
  ]);

  @override
  void initState() {
    super.initState();
    final initialQuote = widget.initialQuotedSnippet?.trim() ?? '';
    if (initialQuote.isNotEmpty) {
      _quotedSnippet = initialQuote;
    }
    _chatListenable = _createChatListenable();
    _overlayRecedeListenable = Listenable.merge(<Listenable>[
      _settingsOpenNotifier,
      _fleetDrawerOpenNotifier,
      _arcRecedeCanvas,
    ]);
    _altitude2OverlayListenable = Listenable.merge(<Listenable>[
      _fleetDrawerOpenNotifier,
      _settingsOpenNotifier,
    ]);
    _headerCrownListenable = Listenable.merge(<Listenable>[
      _optimisticConfigNotifier,
      _settingsOpenNotifier,
    ]);
    _syncWorkspaceController();
    widget.controller.settingsListenable.addListener(
      _onWorkspaceSettingChanged,
    );
    widget.controller.voiceCancelEpoch.addListener(_onVoiceBackgroundCancel);
    _scrollController.addListener(_onScroll);
    _composerFocusNode.addListener(_onFocusChanged);
    _composerController.addListener(_onComposerChanged);
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.settingsListenable.removeListener(
        _onWorkspaceSettingChanged,
      );
      widget.controller.settingsListenable.addListener(
        _onWorkspaceSettingChanged,
      );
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
      final prevStagedVoice = _stagedVoiceClip;
      _stagedVoiceClip = null;
      if (prevStagedVoice != null && !_sending) {
        _deleteOrphanVoiceFileQuietly(prevStagedVoice.artifact.localPath);
      }
      _chatListenable = _createChatListenable();
      final nextInitialQuote = widget.initialQuotedSnippet?.trim() ?? '';
      _quotedSnippet = nextInitialQuote.isNotEmpty ? nextInitialQuote : null;
      _setNotifier(_settingsOpenNotifier, false);
      _setNotifier(_fleetDrawerOpenNotifier, false);
      _setNotifier(_arcRecedeCanvas, false);
      _setNotifier(_atBottomNotifier, true);
      _dismissComposerAttach();
      _setQueueDropArmed(false);
      _setNotifier(_optimisticConfigNotifier, const <String, String>{});
      if (!identical(oldWidget.controller, widget.controller)) {
        _disposeWorkspaceController();
        _syncWorkspaceController();
      } else {
        _workspaceStage?.resetSessionStage(notify: false);
      }
    }
  }

  @override
  void dispose() {
    widget.controller.settingsListenable.removeListener(
      _onWorkspaceSettingChanged,
    );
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
    final orphanStaged = _stagedVoiceClip;
    _stagedVoiceClip = null;
    if (orphanStaged != null) {
      _deleteOrphanVoiceFileQuietly(orphanStaged.artifact.localPath);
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
    _disposeWorkspaceController();
    _settingsOpenNotifier.dispose();
    _fleetDrawerOpenNotifier.dispose();
    _arcRecedeCanvas.dispose();
    _atBottomNotifier.dispose();
    _queueDropArmed.dispose();
    _optimisticConfigNotifier.dispose();
    _voiceSnapshotNotifier.dispose();
    _scrollController.dispose();
    _composerController.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  static final ValueNotifier<bool> _kAlwaysFalseDeckOpen = ValueNotifier<bool>(
    false,
  );

  void _setNotifier<T>(ValueNotifier<T> notifier, T value) {
    if (!mounted || notifier.value == value) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (notifier.value != value) {
          notifier.value = value;
        }
      });
      return;
    }
    notifier.value = value;
  }

  void _setQueueDropArmed(bool armed) =>
      _setNotifier(_queueDropArmed, armed);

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
        // TD-006: ROOM <-> STUDIO is the sole cognitive mode switch.
        // ROOM hides CoT completely; STUDIO shows CoT (auto-collapsed once
        // settled into a compact 1-line pill).
        final isRoomMode = widget.controller.isRoomMode;
        final showChainOfThought = !isRoomMode;
        final roomStyle = RoomStyle.fromPack(
          widget.controller.roomPack,
          brightness: Theme.of(context).brightness,
        );
        final surface = context.surfaceThemeFor(
          isRoomMode: isRoomMode,
          roomStyle: roomStyle,
        );
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final workspaceStage = _workspaceStage;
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
          childCompletions: runtimeState.childCompletions,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
          isRoomMode: isRoomMode,
        );
        ChatScreen.debugTimelineBuildCount++;
        final showRoomFooter = isRoomMode && roomStyle.hasFooterDecoration;
        final hasLoadMore = mirror?.hasMoreBefore ?? false;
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
        final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 80;
        final overlaysAllowed = !keyboardOpen && pendingApprovals.isEmpty;
        // ADR 0014 §6.2 & Altitude-2 Priority: soft keyboard rising or a
        // high-priority Approval card immediately auto-collapses Altitude-2 overlays.
        if ((_settingsOpenNotifier.value || _fleetDrawerOpenNotifier.value) &&
            ((keyboardOpen && !_wasKeyboardOpen) ||
                pendingApprovals.isNotEmpty)) {
          _setNotifier(_settingsOpenNotifier, false);
          _setNotifier(_fleetDrawerOpenNotifier, false);
        }
        _wasKeyboardOpen = keyboardOpen;
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        final scaffoldBg = surface.paperBackground;
        final roomDotColor = resolvedStatus.isAttention
            ? statusColor
            : (resolvedStatus.isActive
                  ? roomStyle.accentWarm
                  : roomStyle.inkMuted.withValues(alpha: 0.72));
        final topClearance = chatFloatingHeaderClearance(
          context,
          isRoomMode: isRoomMode,
        );
        // Leave a 28dp open-sky skylight cushion above the slim solo island so
        // floating compass cues (top: -20dp) never crowd the latest message and
        // horizontal peels of the bottom-most message stay clear of the Black Hole.
        final bottomClearance = _dockHeight + 28.0;
        final latestEntryId = mainlineEntries.isEmpty
            ? null
            : mainlineEntries.last.id;

        final approvalMedia = MediaQuery.of(context);
        final approvalDockReserve = isRoomMode ? 120.0 : 148.0;
        final approvalMaxHeight =
            (approvalMedia.size.height -
                    approvalMedia.viewInsets.bottom -
                    topClearance -
                    approvalDockReserve)
                .clamp(140.0, 380.0);
        bool submitApproval(HubApprovalOutcome outcome) {
          final err = widget.controller.decideApproval(
            request: pendingApprovals.first,
            outcome: outcome,
          );
          if (err != null && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Approval failed: $err')),
            );
          }
          return err == null;
        }

        final topAccessorySlots = _buildTopAccessorySlots(
          context,
          mirror: mirror,
          pendingApprovals: pendingApprovals,
          approvalMaxHeight: approvalMaxHeight,
          submitApproval: submitApproval,
          resolvedStatus: resolvedStatus,
          runtimeState: runtimeState,
          overlaysAllowed: overlaysAllowed,
          showCompletionPopover: showCompletionPopover,
          slashSuggestions: slashSuggestions,
          atSuggestions: atSuggestions,
          workspaceStage: workspaceStage,
        );

        return ListenableBuilder(
          listenable: _popScopeListenable,
          builder: (context, child) {
            final settingsActive =
                overlaysAllowed && _settingsOpenNotifier.value;
            final fleetActive =
                overlaysAllowed &&
                !settingsActive &&
                _fleetDrawerOpenNotifier.value;
            final deckOpen = workspaceStage?.deckOpenListenable.value ?? false;
            return PopScope(
              canPop: !settingsActive && !fleetActive && !deckOpen,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) return;
                if (settingsActive) {
                  _settingsOpenNotifier.value = false;
                } else if (fleetActive) {
                  _fleetDrawerOpenNotifier.value = false;
                } else if (workspaceStage?.deckOpen ?? false) {
                  workspaceStage!.closeDeck();
                }
              },
              child: child!,
            );
          },
          child: Scaffold(
            backgroundColor: scaffoldBg,
            body: ColoredBox(
              color: scaffoldBg,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final stageSize = Size(
                    constraints.maxWidth,
                    constraints.maxHeight,
                  );
                  workspaceStage?.updateViewport(
                    size: stageSize,
                    padding: MediaQuery.paddingOf(context),
                    bottomDockHeight: _dockHeight,
                    keyboardOpen: keyboardOpen,
                    nextWarmAccent: surface.accent,
                    nextFocusAccent: surface.accentSecondary,
                  );
                  final stack = Stack(
                    key: _stackKey,
                    clipBehavior: Clip.none,
                    children: [
                  // Layer 1 (Altitude 0): Full-bleed scrollable timeline
                  // isolated behind a RepaintBoundary + ValueNotifier-driven
                  // recede scale so arc drags and SETTINGS toggles composite
                  // a cached texture at 120Hz without rebuilding timeline rows.
                  Positioned.fill(
                    child: ListenableBuilder(
                      listenable: _overlayRecedeListenable,
                      builder: (context, child) {
                        final recedeCanvas =
                            _arcRecedeCanvas.value ||
                            (overlaysAllowed &&
                                (_settingsOpenNotifier.value ||
                                    _fleetDrawerOpenNotifier.value));
                        return AnimatedScale(
                          key: const ValueKey<String>(
                            'chat-canvas-recede-scale',
                          ),
                          scale: recedeCanvas
                              ? SkyIslandTokens.canvasRecedeScale
                              : 1.0,
                          duration: disableAnimations
                              ? Duration.zero
                              : SkyIslandTokens.coFieldDuration,
                          curve: Curves.easeOutCubic,
                          child: child,
                        );
                      },
                      child: RepaintBoundary(
                        key: const ValueKey<String>(
                          'chat-timeline-repaint-boundary',
                        ),
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () {
                            FocusScope.of(context).unfocus();
                            workspaceStage?.collapseOverlays();
                            _settingsOpenNotifier.value = false;
                            _fleetDrawerOpenNotifier.value = false;
                          },
                          child: timelineItems.isEmpty
                        ? _buildTimelineEmptyState(
                            context,
                            mirror: mirror,
                            isRoomMode: isRoomMode,
                            roomStyle: roomStyle,
                            topClearance: topClearance,
                            bottomClearance: bottomClearance,
                            hasRawEntries: rawMainlineEntries.isNotEmpty,
                            showRoomFooter: showRoomFooter,
                            mainlineCount: mainlineEntries.length,
                            latestEntryId: latestEntryId,
                          )
                        : _wrapScrollLockableList(
                            (scrollPhysics) => ListView.builder(
                              controller: _scrollController,
                              physics: scrollPhysics,
                              reverse: true,
                            padding: EdgeInsets.fromLTRB(
                              14,
                              topClearance,
                              14,
                              bottomClearance,
                            ),
                            itemCount:
                                timelineItems.length +
                                (hasLoadMore ? 1 : 0) +
                                (showRoomFooter ? 1 : 0),
                            itemBuilder: (context, reverseIndex) {
                              if (showRoomFooter && reverseIndex == 0) {
                                return RoomFooterMark(
                                  roomStyle: roomStyle,
                                  activityPulseCount: mainlineEntries.length,
                                  lastEntryId: latestEntryId,
                                );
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
                                _EntryTimelineItem(:final row) => () {
                                  final entryAttachments = widget.controller
                                      .entryAttachments(
                                        widget.nodeId,
                                        widget.sessionId,
                                        row.entry.id,
                                      );
                                  return _buildPeelableTranscriptCard(
                                    entry: row.entry,
                                    showSpeakerHeader: row.showSpeakerHeader,
                                    fallbackSpeakerLabel: fallbackSpeakerLabel,
                                    sessionTitle: title,
                                    attachments: entryAttachments,
                                    isRoomMode: isRoomMode,
                                    roomStyle: roomStyle,
                                    surface: surface,
                                  );
                                }(),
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
                                    fallbackSpeakerLabel: fallbackSpeakerLabel,
                                    onTapLink: (url, _) =>
                                        unawaited(_openExternalUrl(url)),
                                  ),
                                _RoomActionGroupTimelineItem(:final entries) =>
                                  RoomActionStatusPill(
                                    key: ValueKey<String>(
                                      'room-action-group-${entries.first.id}',
                                    ),
                                    entries: entries,
                                    roomStyle: roomStyle,
                                    pendingApprovalToolCallIds:
                                        pendingApprovalToolCallIds,
                                    pendingApprovalNames: pendingApprovalNames,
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
                                    replyTargetBranchId: replyBranch?.branchId,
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
                                _ChildCompletionTimelineItem(:final notice) =>
                                  ChildCompletionPortalChip(
                                    notice: notice,
                                    controller: widget.controller,
                                    currentNodeId: widget.nodeId,
                                    currentSessionId: widget.sessionId,
                                  ),
                              };
                            },
                          ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // Layer 2: Scroll-to-bottom floating orb hovering above dock.
                // Driven by _atBottomNotifier so crossing offset < 72 never
                // calls setState or rebuilds ChatFloatingHeader / BackdropFilter.
                if (timelineItems.isNotEmpty)
                  _buildScrollToBottomOrb(
                    surface: surface,
                    bottomClearance: bottomClearance,
                  ),
                // Layer 3 (Altitude 1): Spatial Adaptive Top Arc Header.
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: ListenableBuilder(
                    listenable: _headerCrownListenable,
                    builder: (context, _) {
                      final settingsPreviewSummary =
                          _buildSettingsPreviewSummary(
                            mirror,
                            fallbackSpeakerLabel: fallbackSpeakerLabel,
                          );
                      return ChatFloatingHeader(
                        surface: surface,
                        isRoomMode: isRoomMode,
                        isSettingsOpen:
                            overlaysAllowed && _settingsOpenNotifier.value,
                        title: title,
                        badgeText: _crownAlertBadgeText(resolvedStatus),
                        settingsPreviewSummary: settingsPreviewSummary,
                        statusDotColor: isRoomMode ? roomDotColor : statusColor,
                        statusPulsing:
                            resolvedStatus.isActive ||
                            resolvedStatus.isSyncing ||
                            resolvedStatus.phase == PdaRunPhase.needsApproval,
                        statusAttention: resolvedStatus.isAttention,
                        onModeChanged: (mode) => unawaited(
                          widget.controller.setUiMode(
                            mode == SkyIslandMode.room ? 'room' : 'studio',
                          ),
                        ),
                        onOpenSettings: (originOffset) {
                          FocusScope.of(context).unfocus();
                          workspaceStage?.collapseOverlays();
                          if (pendingApprovals.isNotEmpty) {
                            _settingsOpenNotifier.value = false;
                            _fleetDrawerOpenNotifier.value = false;
                            return;
                          }
                          _settingsOriginOffset = originOffset;
                          _fleetDrawerOpenNotifier.value = false;
                          _settingsOpenNotifier.value =
                              !_settingsOpenNotifier.value;
                        },
                        onPreviewChanged: (preview) {
                          if (!mounted) return;
                          final shouldRecede = preview.canvasDepthT > 0.15;
                          if (_arcRecedeCanvas.value != shouldRecede) {
                            _arcRecedeCanvas.value = shouldRecede;
                          }
                        },
                      );
                    },
                  ),
                ),
                // Layer 4 (Altitude 1): Solo Translucent Sky Island Composer.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildComposer(
                    context,
                    sessionTitle: title,
                    isRunning: replyBranch != null
                        ? replyBranch.isRunning
                        : isRunning,
                    resolvedStatus: resolvedStatus,
                    isLocal: isLocal,
                    remoteNodeName: isLocal ? null : node?.name,
                    currentAgentId: currentAgentId,
                    replyBranch: replyBranch,
                    isRoomMode: isRoomMode,
                    roomStyle: roomStyle,
                    topAccessorySlots: topAccessorySlots,
                    singularitySlot: _buildSingularitySlot(
                      surface: surface,
                      isDark: isDark,
                    ),
                  ),
                ),
                // Layer 4.2: Spatial Workspace (Sky Islands) physics field &
                // floating 2D capsules elevated above the composer dock.
                if (workspaceStage != null)
                  Positioned.fill(
                    child: SkyIslandsPhysicsStageOverlay(
                      stageController: workspaceStage,
                      surface: surface,
                      isDark: isDark,
                      stageSize: stageSize,
                      voicePlaybackListenable:
                          widget.controller.voicePlaybackListenable,
                      onToggleVoicePlay: (voiceId, path) => unawaited(
                        widget.controller.toggleVoicePlayback(
                          voiceId: voiceId,
                          localPath: path,
                        ),
                      ),
                      onQuoteCards: _handleWorkspaceQuoteCards,
                    ),
                  ),
                // Layer 4.5 (Altitude 2): Scrollable Singularity Deck.
                if (workspaceStage != null)
                  Positioned.fill(
                    child: SkyIslandsDeckOverlay(
                      stageController: workspaceStage,
                      surface: surface,
                      isDark: isDark,
                      currentSessionId: widget.sessionId,
                      stageSize: stageSize,
                      bottomClearance: _dockHeight,
                      onQuoteAll: _handleWorkspaceQuoteAll,
                      onQuoteCards: (cards) => _handleWorkspaceQuoteCards(
                        cards,
                        consumeFromSingularity: true,
                      ),
                      onOpenNewSession: () =>
                          unawaited(_handleWorkspaceNewSession()),
                      creatingNewSession: _creatingWorkspaceSession,
                      onCopyMarkdown: _handleWorkspaceCopyMarkdown,
                    ),
                  ),
                // Layers 4.8 & 5 (Altitude 2): Fleet Drawer & Borderless
                // SETTINGS Constellation isolated behind a single
                // Positioned.fill ListenableBuilder so toggling either overlay
                // never rebuilds ChatScreen's timeline rows or disrupts outer
                // Stack sizing.
                if (overlaysAllowed)
                  Positioned.fill(
                    child: ListenableBuilder(
                      listenable: _altitude2OverlayListenable,
                      builder: (context, _) {
                        final settingsOpen = _settingsOpenNotifier.value;
                        final fleetOpen =
                            !settingsOpen && _fleetDrawerOpenNotifier.value;
                        if (!settingsOpen && !fleetOpen) {
                          return const IgnorePointer(
                            ignoring: true,
                            child: SizedBox.shrink(),
                          );
                        }
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            if (fleetOpen)
                              _buildFleetDrawerOverlay(
                                runningTasks:
                                    runtimeState.runningBackgroundTasks,
                                parentEntries: allEntries,
                                bottomClearance: _dockHeight + 8.0,
                              ),
                            if (settingsOpen)
                              ValueListenableBuilder<Map<String, String>>(
                                valueListenable: _optimisticConfigNotifier,
                                builder: (context, _, _) {
                                  final resolvedConfig = _resolveSettingsConfig(
                                    mirror,
                                  );
                                  return _buildSettingsOverlay(
                                    context,
                                    isRoomMode: isRoomMode,
                                    isBypassPermissions:
                                        resolvedConfig.isBypassPermissions,
                                    isRunning: isRunning,
                                    isLocal: isLocal,
                                    modelOption: resolvedConfig.modelOption,
                                    effortOption: resolvedConfig.effortOption,
                                    modeOption: resolvedConfig.modeOption,
                                    extraConfigOptions:
                                        resolvedConfig.extraConfigOptions,
                                    hasNodeAgents: nodeAgents.isNotEmpty,
                                    currentAgentId: currentAgentId,
                                    currentAgentLabel: currentAgentLabel,
                                    title: title,
                                    nodeName: node?.name ?? widget.nodeId,
                                    workspacePath: header?.workspacePath ?? '',
                                    entryCount:
                                        header?.entryCount ??
                                        mainlineEntries.length,
                                    fallbackSpeakerLabel: fallbackSpeakerLabel,
                                    mainlineEntries: mainlineEntries,
                                    statusLabel: resolvedStatus.label,
                                  );
                                },
                              ),
                          ],
                        );
                      },
                    ),
                  ),
              ],
            );
                if (workspaceStage == null) {
                  return stack;
                }
                return Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: workspaceStage.onStagePointerDown,
                  onPointerMove: workspaceStage.onStagePointerMove,
                  onPointerUp: workspaceStage.onStagePointerUp,
                  onPointerCancel: workspaceStage.onStagePointerCancel,
                  child: stack,
                );
              },
            ),
          ),
        ),
        );
      },
    );
  }
}
