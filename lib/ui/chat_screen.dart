import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../knowledge/mobile_knowledge_service.dart';
import '../state/pda_attachments.dart';
import '../state/pda_branches.dart';
import '../state/pda_controller.dart';
import '../state/pda_session_mirror.dart';
import 'chat/chat_composer_controller.dart';
import 'chat/chat_composer_dock.dart';
import 'chat/chat_room_whisper_peek.dart';
import 'chat/chat_session_config_controller.dart';
import 'chat/chat_session_host_scope.dart';
import 'chat/chat_status_banners.dart';
import 'chat/chat_timeline_incremental_builder.dart';
import 'chat/chat_timeline_models.dart';
import 'chat_timeline_stability.dart';
import 'knowledge/chat_knowledge_ui_controller.dart';
import 'knowledge/knowledge_card_pill.dart';
import 'knowledge/knowledge_card_sheet.dart';
import 'knowledge/knowledge_jump_breadcrumb.dart';
import 'knowledge/knowledge_semantic_scrubber.dart';
import 'knowledge/session_curation_sheet.dart';
import 'sky_islands/sky_island_arc_dial.dart';
import 'sky_islands/sky_island_tokens.dart';
import 'widgets/assistant_markdown_blocks.dart';
import 'widgets/chat_floating_header.dart';
import 'widgets/chat_session_actions_sheet.dart';
import 'widgets/chat_settings_constellation_overlay.dart';
import 'widgets/child_completion_portal_chip.dart';
import 'widgets/inline_anchor_branch_strip.dart';
import 'widgets/polyglot_surface_theme.dart';
import 'widgets/remote_media_image.dart';
import 'widgets/room_action_whitelist.dart';
import 'widgets/room_style.dart';
import 'widgets/sky_fleet_drawer.dart';
import 'widgets/transcript_entry_card.dart';
import 'workspace/peelable_message_wrapper.dart';
import 'workspace/singularity_mass_slot.dart';
import 'workspace/sky_islands_models.dart';
import 'workspace/sky_islands_overlay_layers.dart';
import 'workspace/sky_islands_stage_controller.dart';

part 'chat_screen_header.dart';
part 'chat_screen_knowledge.dart';
part 'chat_screen_room_peek.dart';
part 'chat_screen_workspace.dart';

/// Full-screen Aerospace streaming session screen for Polyglot PDA.
final class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
    this.initialQuotedSnippet,
    this.initialAnchorEntryId,
    this.jumpReturnStack,
  });

  final PdaController controller;
  final String nodeId;
  final String sessionId;
  final String? initialQuotedSnippet;
  final String? initialAnchorEntryId;
  final KnowledgeJumpReturnStack? jumpReturnStack;

  @visibleForTesting
  static int debugTimelineBuildCount = 0;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

final class _ChatScreenState extends State<ChatScreen>
    with TickerProviderStateMixin {
  late final AnchoredReverseScrollController _scrollController;
  final ChatTimelineExpansionController _expansionController =
      ChatTimelineExpansionController();
  final IncrementalTimelineBuilder _timelineBuilder =
      IncrementalTimelineBuilder();
  final GlobalKey _stackKey = GlobalKey();
  final ValueNotifier<bool> _settingsOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _fleetDrawerOpenNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _arcRecedeCanvas = ValueNotifier<bool>(false);
  late final Listenable _overlayRecedeListenable;
  late final Listenable _altitude2OverlayListenable;
  late final Listenable _headerCrownListenable;
  late final Listenable _settingsOverlayListenable;
  late Listenable _popScopeListenable;

  final ValueNotifier<bool> _atBottomNotifier = ValueNotifier<bool>(true);
  final ChatRoomWhisperPeekController _roomWhisperPeek =
      ChatRoomWhisperPeekController();
  late final ChatSessionConfigController _configController;
  late final ChatComposerController _composer;
  int _voiceStoreEpoch = 0;
  ChatTimelineSnapshotKey? _cachedTimelineKey;
  List<HubRemoteTranscriptEntry> _cachedMainlineEntries =
      const <HubRemoteTranscriptEntry>[];
  List<ChatTimelineItem> _cachedTimelineItems = const <ChatTimelineItem>[];
  Widget? _cachedTimelineViewport;
  bool _wasKeyboardOpen = false;
  Offset _settingsOriginOffset = Offset.zero;
  int _draftLiftSeq = 0;
  SkyIslandsStageController? _workspaceStage;
  late ChatKnowledgeUiController _knowledgeUi;
  String? _pendingInitialAnchorEntryId;
  bool _initialAnchorJumpScheduled = false;
  late Listenable _chatListenable;

  Listenable _createChatListenable() => Listenable.merge(<Listenable>[
    widget.controller.sessionListenableFor(widget.nodeId, widget.sessionId),
    widget.controller.settingsListenable,
    widget.controller.voiceStore,
    _composer.dockHeightListenable,
    _composer.replyBranchIdListenable,
    _composer.branchActionInFlightListenable,
  ]);

  void _showSnackMessage(String message, {Duration? duration}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      duration == null
          ? SnackBar(content: Text(message))
          : SnackBar(content: Text(message), duration: duration),
    );
  }

  @override
  void initState() {
    super.initState();
    _configController = ChatSessionConfigController(
      controller: widget.controller,
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
    );
    _composer = ChatComposerController(
      controller: widget.controller,
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
      configController: _configController,
      initialQuotedSnippet: widget.initialQuotedSnippet,
      onScrollToBottom: _scrollToBottom,
      onDismissSettingsOverlay: () {
        if (_settingsOpenNotifier.value) {
          _settingsOpenNotifier.value = false;
        }
      },
      onSessionDeleted: () {
        if (mounted) Navigator.of(context).pop();
      },
      onShowMessage: _showSnackMessage,
    );
    _scrollController = _createAnchoredScrollController();
    _expansionController.autoExpandStreamingThoughts = widget.controller
        .isLocalNode(widget.nodeId);
    _expansionController.addListener(_onExpansionStateChanged);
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
      _configController.optimisticConfigListenable,
      _settingsOpenNotifier,
    ]);
    _settingsOverlayListenable = Listenable.merge(<Listenable>[
      _configController.optimisticConfigListenable,
      _composer,
    ]);
    _syncWorkspaceController();
    _initKnowledgeUi();
    widget.controller.settingsListenable.addListener(
      _onWorkspaceSettingChanged,
    );
    widget.controller.voiceStore.addListener(_onVoiceStoreChanged);
    _scrollController.addListener(_onScroll);
  }

  void _onVoiceStoreChanged() => _voiceStoreEpoch++;

  void _onExpansionStateChanged() => _scrollController.onUserExpansionChanged(
    rearmExpandedAnchor: _expansionController.lastChangeExpanded,
  );

  Future<void> _applyConfigOption(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch = Duration.zero,
  }) => _configController.applyConfigOption(
    opt,
    value,
    deferDispatch: deferDispatch,
    disableAnimations: !mounted || MediaQuery.disableAnimationsOf(context),
    onError: (message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    },
  );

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
      oldWidget.controller.voiceStore.removeListener(_onVoiceStoreChanged);
      widget.controller.voiceStore.addListener(_onVoiceStoreChanged);
    }
    if (!identical(oldWidget.controller, widget.controller) ||
        oldWidget.nodeId != widget.nodeId ||
        oldWidget.sessionId != widget.sessionId) {
      _configController.resetForSessionSwitch(
        controller: widget.controller,
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
      );
      oldWidget.controller.leaveSession(oldWidget.nodeId, oldWidget.sessionId);
      _cachedTimelineKey = null;
      _cachedTimelineViewport = null;
      _timelineBuilder.reset();
      _expansionController.reset(notify: false);
      _expansionController.autoExpandStreamingThoughts = widget.controller
          .isLocalNode(widget.nodeId);
      _scrollController.resetAnchor();
      _roomWhisperPeek.resetForSessionSwitch(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
      );
      _composer.resetForSessionSwitch(
        controller: widget.controller,
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        initialQuotedSnippet: widget.initialQuotedSnippet,
      );
      _chatListenable = _createChatListenable();
      _setNotifier(_settingsOpenNotifier, false);
      _setNotifier(_fleetDrawerOpenNotifier, false);
      _setNotifier(_arcRecedeCanvas, false);
      _setNotifier(_atBottomNotifier, true);
      if (!identical(oldWidget.controller, widget.controller)) {
        _disposeWorkspaceController();
        _syncWorkspaceController();
        _disposeKnowledgeUi();
        _initKnowledgeUi();
      } else {
        _workspaceStage?.resetSessionStage(notify: false);
        _knowledgeUi.dismissFeedback();
        _armInitialAnchorJump();
      }
    } else if (oldWidget.initialAnchorEntryId != widget.initialAnchorEntryId) {
      _armInitialAnchorJump();
    }
  }

  @override
  void dispose() {
    _configController.dispose();
    widget.controller.leaveSession(widget.nodeId, widget.sessionId);
    widget.controller.settingsListenable.removeListener(
      _onWorkspaceSettingChanged,
    );
    widget.controller.voiceStore.removeListener(_onVoiceStoreChanged);
    _composer.dispose();
    _scrollController.removeListener(_onScroll);
    _expansionController.removeListener(_onExpansionStateChanged);
    _disposeWorkspaceController();
    _disposeKnowledgeUi();
    _expansionController.dispose();
    _settingsOpenNotifier.dispose();
    _fleetDrawerOpenNotifier.dispose();
    _arcRecedeCanvas.dispose();
    _atBottomNotifier.dispose();
    _roomWhisperPeek.dispose();
    _scrollController.dispose();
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

  void _updateState(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    return ChatSessionHostScope(
      controller: widget.controller,
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
      jumpReturnStack: widget.jumpReturnStack,
      readJumpContext: () => _readChatScreenJumpContext(this),
      restoreJumpOrigin: ({scrollOffset, entryId}) =>
          _restoreChatScreenJumpOrigin(
            this,
            scrollOffset: scrollOffset,
            entryId: entryId,
          ),
      buildSessionRoute: _buildChatSessionRoute,
      child: ListenableBuilder(
        listenable: _chatListenable,
        builder: (context, _) {
        final colors = context.colors;
        final mirror = widget.controller.mirrorFor(
          widget.nodeId,
          widget.sessionId,
        );
        final catalogOverlay = widget.controller.catalogOverlayFor(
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
        final statusColor = chatStatusColor(colors, resolvedStatus.phase);
        final pendingApprovals =
            mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
        final sideBranches = widget.controller.sideBranchesFor(
          widget.nodeId,
          widget.sessionId,
        );
        final groupedBranches = groupSideBranchesByAnchor(sideBranches);
        final replyBranchId = _composer.replyBranchId;
        PdaSideBranch? replyBranch;
        if (replyBranchId != null) {
          for (final group in groupedBranches.values) {
            for (final b in group) {
              if (b.branchId == replyBranchId) {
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
        final topClearance = chatFloatingHeaderClearance(
          context,
          isRoomMode: isRoomMode,
        );
        // Leave a 28dp open-sky skylight cushion above the slim solo island so
        // floating compass cues (top: -20dp) never crowd the latest message and
        // horizontal peels of the bottom-most message stay clear of the Black Hole.
        final dockHeight = _composer.dockHeight;
        final bottomClearance = dockHeight + 28.0;
        final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 80;
        final overlaysAllowed = !keyboardOpen && pendingApprovals.isEmpty;
        final timelineTopClearance = topClearance;
        final persistedChildCompletions = widget.controller
            .entryChildCompletions(widget.nodeId, widget.sessionId);
        final timelineSnapshotKey = ChatTimelineSnapshotKey(
          mirrorExists: mirror != null,
          allEntries: allEntries,
          catalogOverlay: catalogOverlay,
          pendingApprovals: pendingApprovals,
          sideBranches: sideBranches,
          childCompletions: runtimeState.childCompletions,
          persistedChildCompletions: persistedChildCompletions,
          isRoomMode: isRoomMode,
          showChainOfThought: showChainOfThought,
          roomStyle: roomStyle,
          surface: surface,
          hasLoadMore: hasLoadMore,
          loadingMoreBefore: mirror?.loadingMoreBefore ?? false,
          loadMoreError: mirror?.loadMoreError,
          subscribeError: catalogOverlay?.subscribeError,
          isSubscribed: mirror?.isSubscribed ?? false,
          isLoadingEmpty:
              allEntries.isEmpty &&
              (mirror == null ||
                  (mirror.lastSeq == 0 && (header?.entryCount ?? 0) > 0)),
          title: title,
          fallbackSpeakerLabel: fallbackSpeakerLabel,
          replyBranchId: replyBranch?.branchId,
          branchActionInFlight: _composer.branchActionInFlight,
          topClearance: timelineTopClearance,
          bottomClearance: bottomClearance,
          workspaceStage: workspaceStage,
          voiceStoreEpoch: _voiceStoreEpoch,
        );
        if (_cachedTimelineKey != timelineSnapshotKey ||
            _cachedTimelineViewport == null) {
          final buildResult = _timelineBuilder.build(
            allEntries: allEntries,
            catalogOverlay: catalogOverlay,
            sideBranches: sideBranches,
            groupedBranches: groupedBranches,
            childCompletions: runtimeState.childCompletions,
            persistedChildCompletions: persistedChildCompletions,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
            isRoomMode: isRoomMode,
            showChainOfThought: showChainOfThought,
          );
          final rawMainlineEntries = buildResult.rawMainlineEntries;
          final computedMainline = buildResult.mainlineEntries;
          final computedItems = buildResult.timelineItems;
          ChatScreen.debugTimelineBuildCount++;
          _cachedTimelineKey = timelineSnapshotKey;
          _cachedMainlineEntries = computedMainline;
          _cachedTimelineItems = computedItems;
          _cachedTimelineViewport = _buildTimelineViewport(
            context,
            mirror: mirror,
            catalogOverlay: catalogOverlay,
            groupedBranches: groupedBranches,
            branchEntriesById: widget.controller.branchEntriesMapFor(
              widget.nodeId,
              widget.sessionId,
            ),
            rawMainlineEntries: rawMainlineEntries,
            mainlineEntries: computedMainline,
            timelineItems: computedItems,
            timelineResult: buildResult,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
            replyBranch: replyBranch,
            isRoomMode: isRoomMode,
            showChainOfThought: showChainOfThought,
            showRoomFooter: showRoomFooter,
            hasLoadMore: hasLoadMore,
            roomStyle: roomStyle,
            surface: surface,
            title: title,
            fallbackSpeakerLabel: fallbackSpeakerLabel,
            topClearance: timelineTopClearance,
            bottomClearance: bottomClearance,
            latestEntryId: computedMainline.isEmpty
                ? null
                : computedMainline.last.id,
          );
        }
        final mainlineEntries = _cachedMainlineEntries;
        final timelineItems = _cachedTimelineItems;
        final timelineViewport = _cachedTimelineViewport!;
        _consumePendingInitialAnchorJump(
          timelineItems,
          hasMoreBefore: hasLoadMore,
        );
        final nextPeekEnabled = showRoomFooter && timelineItems.isNotEmpty;
        _roomWhisperPeek.syncEnabled(nextPeekEnabled);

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
                    bottomDockHeight: dockHeight,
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
                          child: timelineViewport,
                        ),
                      ),
                    ),
                  ),
                // Layer 1.5: Tactile bottom overscroll whisper peek for active
                // Room Mode chats (0 dp at rest, zero idle tickers).
                if (nextPeekEnabled)
                  Positioned(
                    left: 16.0,
                    right: 16.0,
                    bottom: dockHeight + 6.0,
                    child: ChatRoomWhisperPeekHost(
                      controller: _roomWhisperPeek,
                      roomStyle: roomStyle,
                      mainlineCount: mainlineEntries.length,
                      latestEntryId: latestEntryId,
                    ),
                  ),
                // Layer 2: Scroll-to-bottom floating orb hovering above dock.
                // Driven by _atBottomNotifier so crossing offset < 72 never
                // calls setState or rebuilds ChatFloatingHeader / BackdropFilter.
                if (timelineItems.isNotEmpty)
                  Positioned(
                    right: 14,
                    bottom: bottomClearance + 4,
                    child: ChatScrollToBottomOrb(
                      atBottomListenable: _atBottomNotifier,
                      surface: surface,
                      onScrollToBottom: () {
                        _atBottomNotifier.value = true;
                        _scrollToBottom();
                      },
                    ),
                  ),
                // Layer 2.5: Stage 2 Invisible Semantic Scrubber rail.
                if (timelineItems.isNotEmpty)
                  _buildKnowledgeScrubberLayer(
                    surface: surface,
                    isDark: isDark,
                    topClearance: topClearance,
                    bottomClearance: bottomClearance,
                    timelineItems: timelineItems,
                  ),
                // Layer 3 (Altitude 1): Spatial Adaptive Top Arc Header +
                // compact non-chat Session Curation Pill below the crown.
                ..._buildHeaderAndCurationLayers(
                  context,
                  mirror: mirror,
                  surface: surface,
                  isRoomMode: isRoomMode,
                  overlaysAllowed: overlaysAllowed,
                  topClearance: topClearance,
                  title: title,
                  resolvedStatus: resolvedStatus,
                  roomDotColor: roomDotColor,
                  statusColor: statusColor,
                  fallbackSpeakerLabel: fallbackSpeakerLabel,
                  pendingApprovals: pendingApprovals,
                  workspaceStage: workspaceStage,
                ),
                // Layer 4 (Altitude 1): Solo Translucent Sky Island Composer.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ChatComposerDock(
                    controller: widget.controller,
                    nodeId: widget.nodeId,
                    sessionId: widget.sessionId,
                    composerController: _composer,
                    configController: _configController,
                    mirror: mirror,
                    catalogOverlay: catalogOverlay,
                    sessionTitle: title,
                    isRunning: replyBranch != null
                        ? replyBranch.isRunning
                        : isRunning,
                    resolvedStatus: resolvedStatus,
                    runtimeState: runtimeState,
                    isLocal: isLocal,
                    remoteNodeName: isLocal ? null : node?.name,
                    currentAgentId: currentAgentId,
                    replyBranch: replyBranch,
                    isRoomMode: isRoomMode,
                    roomStyle: roomStyle,
                    surface: surface,
                    overlaysAllowed: overlaysAllowed,
                    pendingApprovals: pendingApprovals,
                    approvalMaxHeight: approvalMaxHeight,
                    submitApproval: submitApproval,
                    settingsOpenNotifier: _settingsOpenNotifier,
                    fleetDrawerOpenNotifier: _fleetDrawerOpenNotifier,
                    workspaceStage: workspaceStage,
                    onApplyConfigOption: _applyConfigOption,
                    onLiftDraftToStage: workspaceStage == null
                        ? null
                        : (globalPos, pointerId) =>
                            _handleLiftComposerDraftToStage(
                              globalPos: globalPos,
                              pointerId: pointerId,
                              sessionTitle: title,
                            ),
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
                      knowledgeService: widget.controller.knowledgeService,
                      callerFolderId: _callerFolderIdForCurrentSession(),
                    ),
                  ),
                // Layer 4.5 (Altitude 2): Scrollable Isomorphic Black Hole ⇄ KB Deck.
                if (workspaceStage != null)
                  _buildWorkspaceDeckLayer(
                    workspaceStage: workspaceStage,
                    surface: surface,
                    isDark: isDark,
                    stageSize: stageSize,
                    title: title,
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
                                bottomClearance: dockHeight + 8.0,
                              ),
                            if (settingsOpen)
                              ListenableBuilder(
                                listenable: _settingsOverlayListenable,
                                builder: (context, _) {
                                  final resolvedConfig = _configController
                                      .resolveSettingsConfig(mirror);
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
      ),
    );
  }
}
