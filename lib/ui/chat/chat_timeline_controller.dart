import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_branches.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../chat_timeline_stability.dart';
import '../widgets/chat_floating_header.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/room_style.dart';
import '../workspace/sky_islands_stage_controller.dart';
import 'chat_room_whisper_peek.dart';
import 'chat_status_banners.dart';
import 'chat_timeline_incremental_builder.dart';
import 'chat_timeline_models.dart';

/// Immutable per-build read-only projection of session state, surface theme,
/// clearance geometry, and approval/branch metadata shared across all 5 chat
/// screen layers without repeating derivations or duplicating mutable state.
final class ChatSessionFrame {
  const ChatSessionFrame({
    required this.nodeId,
    required this.sessionId,
    required this.mirror,
    required this.catalogOverlay,
    required this.nodeName,
    required this.remoteNodeName,
    required this.workspacePath,
    required this.isLocal,
    required this.title,
    required this.resolvedStatus,
    required this.runtimeState,
    required this.pendingApprovals,
    required this.pendingApprovalToolCallIds,
    required this.pendingApprovalNames,
    required this.sideBranches,
    required this.groupedBranches,
    required this.replyBranch,
    required this.isRoomMode,
    required this.roomStyle,
    required this.surface,
    required this.isDark,
    required this.statusColor,
    required this.roomDotColor,
    required this.currentAgentId,
    required this.nodeAgents,
    required this.currentAgentLabel,
    required this.fallbackSpeakerLabel,
    required this.dockHeight,
    required this.topClearance,
    required this.bottomClearance,
    required this.keyboardOpen,
    required this.overlaysAllowed,
    required this.allEntries,
    required this.hasLoadMore,
    required this.showRoomFooter,
    required this.approvalMaxHeight,
    required this.persistedCompletions,
    required this.branchActionInFlight,
    required this.snapshotKey,
  });

  factory ChatSessionFrame.resolve(
    BuildContext context, {
    required PdaController controller,
    required String nodeId,
    required String sessionId,
    required double dockHeight,
    required String? replyBranchId,
    required bool branchActionInFlight,
    required SkyIslandsStageController? workspaceStage,
    required int voiceStoreEpoch,
  }) {
    final mirror = controller.mirrorFor(nodeId, sessionId);
    final catalogOverlay = controller.catalogOverlayFor(nodeId, sessionId);
    final header = mirror?.header;
    final node = controller.nodeById(nodeId);
    final isLocal = controller.isLocalNode(nodeId);
    final title = (header?.title.trim().isNotEmpty ?? false)
        ? header!.title.trim()
        : (isLocal ? 'Local Session' : 'Remote Session');
    final resolvedStatus = controller.resolveRunStatus(nodeId, sessionId);
    final runtimeState = controller.runtimeStateFor(nodeId, sessionId);
    final pendingApprovals =
        mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
    final sideBranches = controller.sideBranchesFor(nodeId, sessionId);
    final groupedBranches = groupSideBranchesByAnchor(sideBranches);
    final replyBranch = _findReplyBranch(groupedBranches, replyBranchId);
    final isRoomMode = controller.isRoomMode;
    final roomStyle = RoomStyle.fromPack(
      controller.roomPack,
      brightness: Theme.of(context).brightness,
    );
    final surface = context.surfaceThemeFor(
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
    );
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final statusColor = chatStatusColor(context.colors, resolvedStatus.phase);
    final roomDotColor = resolvedStatus.isAttention
        ? statusColor
        : (resolvedStatus.isActive
              ? roomStyle.accentWarm
              : roomStyle.inkMuted.withValues(alpha: 0.72));
    final currentAgentId = header?.agentId.trim() ?? '';
    final nodeAgents = controller.agentsForNode(nodeId);
    final currentAgentLabel = _resolveAgentLabel(nodeAgents, currentAgentId);
    final fallbackSpeakerLabel =
        (header?.currentModelLabel?.isNotEmpty ?? false)
        ? header!.currentModelLabel!
        : (currentAgentLabel.isNotEmpty ? currentAgentLabel : null);
    final topClearance = chatFloatingHeaderClearance(
      context,
      isRoomMode: isRoomMode,
    );
    final bottomClearance = dockHeight + 28.0;
    final media = MediaQuery.of(context);
    final keyboardOpen = media.viewInsets.bottom > 80;
    final overlaysAllowed = !keyboardOpen && pendingApprovals.isEmpty;
    final allEntries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
    final hasLoadMore = mirror?.hasMoreBefore ?? false;
    final showRoomFooter = isRoomMode && roomStyle.hasFooterDecoration;
    final pendingIds = _collectPendingApprovalToolCallIds(pendingApprovals);
    final pendingNames = _collectPendingApprovalNames(pendingApprovals);
    final persistedCompletions = controller.entryChildCompletions(
      nodeId,
      sessionId,
    );
    final approvalMaxHeight =
        (media.size.height -
                media.viewInsets.bottom -
                topClearance -
                (isRoomMode ? 120.0 : 148.0))
            .clamp(140.0, 380.0);

    return ChatSessionFrame(
      nodeId: nodeId,
      sessionId: sessionId,
      mirror: mirror,
      catalogOverlay: catalogOverlay,
      nodeName: node?.name ?? nodeId,
      remoteNodeName: isLocal ? null : node?.name,
      workspacePath: header?.workspacePath ?? '',
      isLocal: isLocal,
      title: title,
      resolvedStatus: resolvedStatus,
      runtimeState: runtimeState,
      pendingApprovals: pendingApprovals,
      pendingApprovalToolCallIds: pendingIds,
      pendingApprovalNames: pendingNames,
      sideBranches: sideBranches,
      groupedBranches: groupedBranches,
      replyBranch: replyBranch,
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
      surface: surface,
      isDark: isDark,
      statusColor: statusColor,
      roomDotColor: roomDotColor,
      currentAgentId: currentAgentId,
      nodeAgents: nodeAgents,
      currentAgentLabel: currentAgentLabel,
      fallbackSpeakerLabel: fallbackSpeakerLabel,
      dockHeight: dockHeight,
      topClearance: topClearance,
      bottomClearance: bottomClearance,
      keyboardOpen: keyboardOpen,
      overlaysAllowed: overlaysAllowed,
      allEntries: allEntries,
      hasLoadMore: hasLoadMore,
      showRoomFooter: showRoomFooter,
      approvalMaxHeight: approvalMaxHeight,
      persistedCompletions: persistedCompletions,
      branchActionInFlight: branchActionInFlight,
      snapshotKey: ChatTimelineSnapshotKey(
        mirrorExists: mirror != null,
        allEntries: allEntries,
        catalogOverlay: catalogOverlay,
        pendingApprovals: pendingApprovals,
        sideBranches: sideBranches,
        childCompletions: runtimeState.childCompletions,
        persistedChildCompletions: persistedCompletions,
        isRoomMode: isRoomMode,
        showChainOfThought: !isRoomMode,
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
        branchActionInFlight: branchActionInFlight,
        topClearance: topClearance,
        bottomClearance: bottomClearance,
        workspaceStage: workspaceStage,
        voiceStoreEpoch: voiceStoreEpoch,
      ),
    );
  }

  final String nodeId;
  final String sessionId;
  final RemoteSessionMirror? mirror;
  final PdaRemoteSessionCatalogOverlay? catalogOverlay;
  final String nodeName;
  final String? remoteNodeName;
  final String workspacePath;
  final bool isLocal;
  final String title;
  final PdaResolvedRunStatus resolvedStatus;
  final PdaSessionRuntimeState runtimeState;
  final List<HubRemoteApprovalRequest> pendingApprovals;
  final Set<String> pendingApprovalToolCallIds;
  final Set<String> pendingApprovalNames;
  final List<PdaSideBranch> sideBranches;
  final Map<String, List<PdaSideBranch>> groupedBranches;
  final PdaSideBranch? replyBranch;
  final bool isRoomMode;
  final RoomStyle roomStyle;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final Color statusColor;
  final Color roomDotColor;
  final String currentAgentId;
  final List<HubRemoteAgent> nodeAgents;
  final String currentAgentLabel;
  final String? fallbackSpeakerLabel;
  final double dockHeight;
  final double topClearance;
  final double bottomClearance;
  final bool keyboardOpen;
  final bool overlaysAllowed;
  final List<HubRemoteTranscriptEntry> allEntries;
  final bool hasLoadMore;
  final bool showRoomFooter;
  final double approvalMaxHeight;
  final Map<String, PdaChildCompletionEntry> persistedCompletions;
  final bool branchActionInFlight;
  final ChatTimelineSnapshotKey snapshotKey;

  bool get showChainOfThought => !isRoomMode;
  bool get isRunningForComposer =>
      replyBranch != null ? replyBranch!.isRunning : resolvedStatus.isActive;
  int entryCountFor(int mainlineLength) =>
      mirror?.header?.entryCount ?? mainlineLength;

  static PdaSideBranch? _findReplyBranch(
    Map<String, List<PdaSideBranch>> groupedBranches,
    String? targetId,
  ) {
    if (targetId == null) return null;
    for (final group in groupedBranches.values) {
      for (final b in group) {
        if (b.branchId == targetId) return b;
      }
    }
    return null;
  }

  static String _resolveAgentLabel(
    List<HubRemoteAgent> nodeAgents,
    String currentAgentId,
  ) {
    for (final a in nodeAgents) {
      if (a.id == currentAgentId && a.name.trim().isNotEmpty) {
        return a.name.trim();
      }
    }
    return currentAgentId;
  }

  static Set<String> _collectPendingApprovalToolCallIds(
    List<HubRemoteApprovalRequest> pendingApprovals,
  ) => <String>{
    for (final req in pendingApprovals)
      if ((req.permission?.toolCallId ?? '').trim().isNotEmpty)
        req.permission!.toolCallId!.trim(),
  };

  static Set<String> _collectPendingApprovalNames(
    List<HubRemoteApprovalRequest> pendingApprovals,
  ) => <String>{
    for (final req in pendingApprovals) ...[
      if ((req.permission?.toolName ?? '').trim().isNotEmpty)
        req.permission!.toolName!.trim().toLowerCase(),
      if ((req.permission?.title ?? '').trim().isNotEmpty)
        req.permission!.title!.trim().toLowerCase(),
    ],
  };
}

/// Memoized timeline viewport output produced by [ChatTimelineController].
typedef ChatTimelineViewportSnapshot = ({
  List<HubRemoteTranscriptEntry> mainlineEntries,
  List<ChatTimelineItem> timelineItems,
  Widget viewport,
});

/// Owns transcript scroll anchoring, thought/tool expansion persistence,
/// incremental O(tail) timeline projection memoization, bottom-orb visibility,
/// and Room Mode overscroll peek coordination for a mounted chat session.
final class ChatTimelineController {
  ChatTimelineController({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
    required this._onCloseAttachConstellation,
    this._onTimelineBuilt,
  }) {
    scrollController = _createAnchoredScrollController();
    expansionController.autoExpandStreamingThoughts = _controller.isLocalNode(
      _nodeId,
    );
    expansionController.addListener(_onExpansionStateChanged);
    scrollController.addListener(_onScroll);
    _controller.voiceStore.addListener(_onVoiceStoreChanged);
  }

  static const String loadEarlierStableId = 'timeline-load-earlier-button';

  PdaController _controller;
  String _nodeId;
  String _sessionId;
  final VoidCallback _onCloseAttachConstellation;
  final VoidCallback? _onTimelineBuilt;

  late final AnchoredReverseScrollController scrollController;
  final ChatTimelineExpansionController expansionController =
      ChatTimelineExpansionController();
  final IncrementalTimelineBuilder timelineBuilder =
      IncrementalTimelineBuilder();
  final ValueNotifier<bool> _atBottomNotifier = ValueNotifier<bool>(true);
  final ChatRoomWhisperPeekController roomWhisperPeek =
      ChatRoomWhisperPeekController();

  int _voiceStoreEpoch = 0;
  int _entryJumpEpoch = 0;
  static const int _kMaxEntryJumpPasses = 8;
  ChatTimelineSnapshotKey? _cachedTimelineKey;
  List<HubRemoteTranscriptEntry> _cachedMainlineEntries =
      const <HubRemoteTranscriptEntry>[];
  List<ChatTimelineItem> _cachedTimelineItems = const <ChatTimelineItem>[];
  Widget? _cachedTimelineViewport;
  bool _disposed = false;

  ValueListenable<bool> get atBottomListenable => _atBottomNotifier;
  int get voiceStoreEpoch => _voiceStoreEpoch;
  List<HubRemoteTranscriptEntry> get cachedMainlineEntries =>
      _cachedMainlineEntries;
  List<ChatTimelineItem> get cachedTimelineItems => _cachedTimelineItems;

  double get currentScrollOffset =>
      scrollController.hasClients ? scrollController.offset : 0.0;

  void _setAtBottom(bool value) {
    if (_disposed || _atBottomNotifier.value == value) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && _atBottomNotifier.value != value) {
          _atBottomNotifier.value = value;
        }
      });
      return;
    }
    _atBottomNotifier.value = value;
  }

  void _onVoiceStoreChanged() => _voiceStoreEpoch++;

  void _onExpansionStateChanged() => scrollController.onUserExpansionChanged(
    rearmExpandedAnchor: expansionController.lastChangeExpanded,
  );

  void _onScroll() {
    if (!scrollController.hasClients) return;
    _onCloseAttachConstellation();
    // ListView is reverse: true, so offset 0 is the latest message at bottom.
    final nearBottom = scrollController.offset < 72;
    if (nearBottom != _atBottomNotifier.value) {
      _atBottomNotifier.value = nearBottom;
    }
  }

  String? _timelineStableIdAtReverseIndex(int reverseIndex) {
    final len = _cachedTimelineItems.length;
    if (reverseIndex == len) return loadEarlierStableId;
    if (reverseIndex < 0 || reverseIndex > len) return null;
    return _cachedTimelineItems[len - 1 - reverseIndex].stableId;
  }

  AnchoredReverseScrollController _createAnchoredScrollController() {
    return AnchoredReverseScrollController(
      reverseIndexToStableId: _timelineStableIdAtReverseIndex,
      isLastReverseIndex: (reverseIndex) {
        final hasLoadMore =
            _controller.mirrorFor(_nodeId, _sessionId)?.hasMoreBefore ?? false;
        final lastIdx = _cachedTimelineItems.length + (hasLoadMore ? 0 : -1);
        return reverseIndex == lastIdx;
      },
      oldestStableId: () => _cachedTimelineItems.isEmpty
          ? null
          : _cachedTimelineItems.first.stableId,
      shouldLockForExpandedCard: () =>
          expansionController.hasExplicitlyExpandedCard,
      preferredExpandedAnchorId: () =>
          expansionController.lastUserExpandedAnchorId,
      onAnchorPixelsCorrected: _onScroll,
    );
  }

  void scrollToBottom({bool animated = true}) {
    _entryJumpEpoch++;
    scrollController.resetAnchor(suppressExpandedAnchor: true);
    if (!scrollController.hasClients) return;
    if (animated) {
      unawaited(
        scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      scrollController.jumpTo(0);
    }
  }

  void markAtBottomAndScrollToBottom() {
    _atBottomNotifier.value = true;
    scrollToBottom();
  }

  void restoreScrollOffset(double scrollOffset) {
    _entryJumpEpoch++;
    if (!scrollController.hasClients) return;
    final maxExtent = scrollController.position.maxScrollExtent;
    final target = scrollOffset.clamp(0.0, maxExtent).toDouble();
    if ((scrollController.offset - target).abs() > 0.5) {
      scrollController.jumpTo(target);
    }
  }

  void scrubToFraction(double fraction) {
    _entryJumpEpoch++;
    if (!scrollController.hasClients) return;
    final pos = scrollController.position;
    final maxExtent = pos.maxScrollExtent;
    if (maxExtent <= 0.0) return;
    // ChatScreen ListView is reverse: true -> fraction 0.0 (oldest/top) maps
    // to maxScrollExtent, fraction 1.0 (newest/bottom) maps to 0.0.
    final targetOffset = ((1.0 - fraction.clamp(0.0, 1.0)) * maxExtent)
        .clamp(0.0, maxExtent)
        .toDouble();
    scrollController.jumpTo(targetOffset);
  }

  bool scrollToEntryId(String? entryId) {
    final clean = entryId?.trim();
    if (clean == null || clean.isEmpty) {
      if (!scrollController.hasClients) return false;
      scrubToFraction(0.5);
      return true;
    }
    final items = _cachedTimelineItems;
    if (items.isEmpty || !scrollController.hasClients) return false;
    final idx = items.indexWhere(
      (item) => timelineItemMatchesEntry(item, clean),
    );
    if (idx < 0) return false;
    final targetReverseIndex = items.length - 1 - idx;
    final epoch = ++_entryJumpEpoch;
    final startUserScrollEpoch = scrollController.userScrollEpoch;

    // Fast path: if the target item is already laid out in the sliver, center
    // or verify it directly without a blind fractional jump.
    final initialWindow = scrollController.measureReverseSliverWindow(
      targetReverseIndex: targetReverseIndex,
    );
    if (initialWindow != null && initialWindow.hasTargetBounds) {
      if (!_isTargetComfortablyVisible(initialWindow)) {
        final desired = _desiredOffsetForLaidOutTarget(initialWindow);
        if ((scrollController.offset - desired).abs() > 0.5) {
          scrollController.jumpTo(desired);
        }
      }
      _scheduleEntryJumpConvergence(
        epoch: epoch,
        targetEntryId: clean,
        startUserScrollEpoch: startUserScrollEpoch,
        pass: 1,
      );
      return true;
    }

    final maxExtent = scrollController.position.maxScrollExtent;
    if (maxExtent > 0.0) {
      final fraction = items.length <= 1 ? 1.0 : idx / (items.length - 1);
      final targetOffset = ((1.0 - fraction.clamp(0.0, 1.0)) * maxExtent)
          .clamp(0.0, maxExtent)
          .toDouble();
      scrollController.jumpTo(targetOffset);
    }
    _scheduleEntryJumpConvergence(
      epoch: epoch,
      targetEntryId: clean,
      startUserScrollEpoch: startUserScrollEpoch,
      pass: 1,
    );
    return true;
  }

  static ({double safeBottom, double safeTop}) _comfortableViewportMargins(
    ReverseSliverWindowSnapshot window,
  ) {
    final safeBottom = math.min(
      window.viewportExtent * 0.25,
      math.max(12.0, window.precedingScrollExtent),
    );
    final safeTop = math.min(
      window.viewportExtent * 0.20,
      window.precedingScrollExtent > 12.0 ? 84.0 : 12.0,
    );
    return (safeBottom: safeBottom, safeTop: safeTop);
  }

  static bool _isTargetComfortablyVisible(ReverseSliverWindowSnapshot window) {
    final targetBottom = window.targetBottomOffset!;
    final targetTop = window.targetTopOffset!;
    final visibleStart = window.scrollOffset;
    final visibleEnd = visibleStart + window.viewportExtent;
    final margins = _comfortableViewportMargins(window);
    final usableSpan = math.max(
      24.0,
      window.viewportExtent - margins.safeBottom - margins.safeTop,
    );
    final targetHeight = math.max(0.0, targetTop - targetBottom);
    if (targetHeight >= usableSpan) {
      // Tall entry: ensure its top edge (start of message) sits visibly below
      // top clearance rather than clipped far above or below.
      return targetTop >= visibleStart + margins.safeBottom + 16.0 &&
          targetTop <= visibleEnd - margins.safeTop + 16.0;
    }
    return targetBottom >= visibleStart + margins.safeBottom &&
        targetTop <= visibleEnd - margins.safeTop;
  }

  static double _desiredOffsetForLaidOutTarget(
    ReverseSliverWindowSnapshot window,
  ) {
    final targetBottom = window.targetBottomOffset!;
    final targetTop = window.targetTopOffset!;
    final margins = _comfortableViewportMargins(window);
    final usableSpan = math.max(
      24.0,
      window.viewportExtent - margins.safeBottom - margins.safeTop,
    );
    final targetHeight = math.max(0.0, targetTop - targetBottom);
    final double rawTarget;
    if (targetHeight >= usableSpan) {
      // Align top of tall entry cleanly just below top clearance.
      rawTarget = targetTop - (window.viewportExtent - margins.safeTop - 12.0);
    } else {
      final comfortableCenter =
          (margins.safeBottom + (window.viewportExtent - margins.safeTop)) *
          0.5;
      rawTarget = targetBottom + targetHeight * 0.5 - comfortableCenter;
    }
    return rawTarget.clamp(0.0, window.maxScrollExtent).toDouble();
  }

  void _scheduleEntryJumpConvergence({
    required int epoch,
    required String targetEntryId,
    required int startUserScrollEpoch,
    required int pass,
  }) {
    if (pass > _kMaxEntryJumpPasses) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed ||
          epoch != _entryJumpEpoch ||
          !scrollController.hasClients ||
          scrollController.isUserDragging ||
          scrollController.userScrollEpoch != startUserScrollEpoch) {
        return;
      }

      // Re-resolve the target entry's current reverse index on every pass so
      // newly appended messages during convergence never shift onto a neighbor.
      final items = _cachedTimelineItems;
      final idx = items.indexWhere(
        (item) => timelineItemMatchesEntry(item, targetEntryId),
      );
      if (idx < 0) return;
      final targetReverseIndex = items.length - 1 - idx;

      final pos = scrollController.position;
      if (pos.pixels > pos.maxScrollExtent + 0.5) {
        scrollController.jumpTo(pos.maxScrollExtent);
        if (pass < _kMaxEntryJumpPasses) {
          _scheduleEntryJumpConvergence(
            epoch: epoch,
            targetEntryId: targetEntryId,
            startUserScrollEpoch: startUserScrollEpoch,
            pass: pass + 1,
          );
        }
        return;
      }
      if (pos.pixels < pos.minScrollExtent - 0.5) {
        scrollController.jumpTo(pos.minScrollExtent);
        if (pass < _kMaxEntryJumpPasses) {
          _scheduleEntryJumpConvergence(
            epoch: epoch,
            targetEntryId: targetEntryId,
            startUserScrollEpoch: startUserScrollEpoch,
            pass: pass + 1,
          );
        }
        return;
      }

      final window = scrollController.measureReverseSliverWindow(
        targetReverseIndex: targetReverseIndex,
      );
      if (window == null) {
        if (pass < _kMaxEntryJumpPasses) {
          _scheduleEntryJumpConvergence(
            epoch: epoch,
            targetEntryId: targetEntryId,
            startUserScrollEpoch: startUserScrollEpoch,
            pass: pass + 1,
          );
        }
        return;
      }

      if (window.hasTargetBounds) {
        if (_isTargetComfortablyVisible(window)) {
          return;
        }
        final desired = _desiredOffsetForLaidOutTarget(window);
        if ((scrollController.offset - desired).abs() <= 1.0) {
          return;
        }
        scrollController.jumpTo(desired);
        if (pass < _kMaxEntryJumpPasses) {
          _scheduleEntryJumpConvergence(
            epoch: epoch,
            targetEntryId: targetEntryId,
            startUserScrollEpoch: startUserScrollEpoch,
            pass: pass + 1,
          );
        }
        return;
      }

      // Target reverseIndex is not yet laid out: estimate exact jump delta from
      // measured viewport-global bounds in the active sliver window without
      // overshooting when the target is only a few items away.
      final laidOutCount = math.max(1, window.maxIndex - window.minIndex + 1);
      final avgExtent = math.max(
        24.0,
        (window.maxIndexTopOffset - window.minIndexBottomOffset) / laidOutCount,
      );
      final double nextOffset;
      if (targetReverseIndex > window.maxIndex) {
        final remaining = targetReverseIndex - window.maxIndex;
        final estimated =
            window.maxIndexTopOffset +
            remaining * avgExtent -
            window.viewportExtent * 0.5;
        final fallbackStep = math.max(
          48.0,
          math.min(remaining * avgExtent, window.viewportExtent * 0.5),
        );
        final rawNext = estimated > window.scrollOffset + 24.0
            ? estimated
            : window.scrollOffset + fallbackStep;
        nextOffset = rawNext.clamp(0.0, window.maxScrollExtent).toDouble();
      } else {
        final remaining = window.minIndex - targetReverseIndex;
        final estimated =
            window.minIndexBottomOffset -
            remaining * avgExtent -
            window.viewportExtent * 0.5;
        final fallbackStep = math.max(
          48.0,
          math.min(remaining * avgExtent, window.viewportExtent * 0.5),
        );
        final rawNext = estimated < window.scrollOffset - 24.0
            ? estimated
            : window.scrollOffset - fallbackStep;
        nextOffset = rawNext.clamp(0.0, window.maxScrollExtent).toDouble();
      }

      if ((nextOffset - window.scrollOffset).abs() <= 1.0) {
        return;
      }
      scrollController.jumpTo(nextOffset);
      if (pass < _kMaxEntryJumpPasses) {
        _scheduleEntryJumpConvergence(
          epoch: epoch,
          targetEntryId: targetEntryId,
          startUserScrollEpoch: startUserScrollEpoch,
          pass: pass + 1,
        );
      }
    });
  }

  static bool timelineItemMatchesEntry(ChatTimelineItem item, String entryId) =>
      switch (item) {
        ChatEntryTimelineItem(:final row) => row.entry.id == entryId,
        ChatActivityGroupTimelineItem(:final entries) => entries.any(
          (e) => e.id == entryId,
        ),
        ChatRoomActionGroupTimelineItem(:final entries) => entries.any(
          (e) => e.id == entryId,
        ),
        ChatBranchStripTimelineItem(:final anchorEntryId) =>
          anchorEntryId == entryId,
        ChatChildCompletionTimelineItem() => false,
        ChatHostTurnPillTimelineItem(:final entries) => entries.any(
          (e) => e.id == entryId,
        ),
      };

  /// Returns the cached timeline viewport when [frame.snapshotKey] matches, or
  /// runs an incremental O(tail) rebuild and invokes [viewportBuilder].
  ChatTimelineViewportSnapshot resolveViewportForFrame(
    ChatSessionFrame frame, {
    required Widget Function(IncrementalTimelineBuildResult buildResult)
    viewportBuilder,
  }) {
    if (_cachedTimelineKey != frame.snapshotKey ||
        _cachedTimelineViewport == null) {
      final buildResult = timelineBuilder.build(
        allEntries: frame.allEntries,
        catalogOverlay: frame.catalogOverlay,
        sideBranches: frame.sideBranches,
        groupedBranches: frame.groupedBranches,
        childCompletions: frame.runtimeState.childCompletions,
        persistedChildCompletions: frame.persistedCompletions,
        pendingApprovalToolCallIds: frame.pendingApprovalToolCallIds,
        pendingApprovalNames: frame.pendingApprovalNames,
        isRoomMode: frame.isRoomMode,
        showChainOfThought: frame.showChainOfThought,
      );
      _onTimelineBuilt?.call();
      _cachedTimelineKey = frame.snapshotKey;
      _cachedMainlineEntries = buildResult.mainlineEntries;
      _cachedTimelineItems = buildResult.timelineItems;
      _cachedTimelineViewport = viewportBuilder(buildResult);
    }
    return (
      mainlineEntries: _cachedMainlineEntries,
      timelineItems: _cachedTimelineItems,
      viewport: _cachedTimelineViewport!,
    );
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
  }) {
    if (controller != null && !identical(_controller, controller)) {
      _controller.voiceStore.removeListener(_onVoiceStoreChanged);
      controller.voiceStore.addListener(_onVoiceStoreChanged);
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
    _entryJumpEpoch++;
    _cachedTimelineKey = null;
    _cachedTimelineViewport = null;
    timelineBuilder.reset();
    expansionController.reset(notify: false);
    expansionController.autoExpandStreamingThoughts = _controller.isLocalNode(
      _nodeId,
    );
    scrollController.resetAnchor();
    roomWhisperPeek.resetForSessionSwitch(nodeId: nodeId, sessionId: sessionId);
    _setAtBottom(true);
  }

  void dispose() {
    _entryJumpEpoch++;
    _controller.voiceStore.removeListener(_onVoiceStoreChanged);
    scrollController.removeListener(_onScroll);
    expansionController.removeListener(_onExpansionStateChanged);
    expansionController.dispose();
    _atBottomNotifier.dispose();
    roomWhisperPeek.dispose();
    scrollController.dispose();
    _disposed = true;
  }
}
