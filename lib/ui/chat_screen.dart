import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../state/pda_controller.dart';
import 'chat/chat_composer_controller.dart';
import 'chat/chat_header_and_overlays.dart';
import 'chat/chat_knowledge_layers.dart';
import 'chat/chat_session_config_controller.dart';
import 'chat/chat_session_host_scope.dart';
import 'chat/chat_timeline_controller.dart';
import 'chat/chat_timeline_viewport.dart';
import 'chat/chat_workspace_layers.dart';
import 'knowledge/knowledge_jump_breadcrumb.dart';

/// Full-screen Aerospace streaming session screen for Polyglot PDA.
///
/// Thin 5-layer assembly shell coordinating standalone controllers and layer
/// widgets under `lib/ui/chat/` while preserving 120Hz zero-timeline-rebuild
/// isolation and symmetric session-switch / dispose lifecycle cleanup.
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

  static Route<void> buildSessionRoute({
    required PdaController controller,
    required String nodeId,
    required String sessionId,
    String? initialAnchorEntryId,
    KnowledgeJumpReturnStack? jumpReturnStack,
  }) => MaterialPageRoute<void>(
    builder: (_) => ChatScreen(
      controller: controller,
      nodeId: nodeId,
      sessionId: sessionId,
      initialAnchorEntryId: initialAnchorEntryId,
      jumpReturnStack: jumpReturnStack,
    ),
  );

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

final class _ChatScreenState extends State<ChatScreen>
    with TickerProviderStateMixin {
  final GlobalKey _stackKey = GlobalKey();
  late final ChatSessionConfigController _config;
  late final ChatComposerController _composer;
  late final ChatTimelineController _timeline;
  late final ChatOverlayStateController _overlays;
  late final ChatWorkspaceCoordinator _workspace;
  late final ChatKnowledgeCoordinator _knowledge;
  late Listenable _chatListenable;
  late Listenable _popScopeListenable;

  Listenable _buildChatListenable() => Listenable.merge(<Listenable>[
    widget.controller.sessionListenableFor(widget.nodeId, widget.sessionId),
    widget.controller.settingsListenable,
    widget.controller.voiceStore,
    _composer.dockHeightListenable,
    _composer.replyBranchIdListenable,
    _composer.branchActionInFlightListenable,
  ]);

  void _showSnack(String message, {Duration? duration}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      duration == null
          ? SnackBar(content: Text(message))
          : SnackBar(content: Text(message), duration: duration),
    );
  }

  void _popIfMounted() {
    if (mounted) Navigator.of(context).pop();
  }

  void _onWorkspaceStageChanged() {
    if (!mounted) return;
    setState(() {
      _workspace.syncController();
      _popScopeListenable = _overlays.buildPopScopeListenable(
        _workspace.stage?.deckOpenListenable,
      );
    });
  }

  Future<void> _applyConfig(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch = Duration.zero,
  }) => _config.applyConfigOption(
    opt,
    value,
    deferDispatch: deferDispatch,
    disableAnimations: !mounted || MediaQuery.disableAnimationsOf(context),
    onError: _showSnack,
  );

  @override
  void initState() {
    super.initState();
    final (c, n, s) = (widget.controller, widget.nodeId, widget.sessionId);
    c.enterSession(n, s);
    _config = ChatSessionConfigController(
      controller: c,
      nodeId: n,
      sessionId: s,
    );
    _composer = ChatComposerController(
      controller: c,
      nodeId: n,
      sessionId: s,
      configController: _config,
      initialQuotedSnippet: widget.initialQuotedSnippet,
      onScrollToBottom: () => _timeline.scrollToBottom(),
      onDismissSettingsOverlay: () => _overlays.dismissSettings(),
      onSessionDeleted: _popIfMounted,
      onShowMessage: _showSnack,
    );
    _timeline = ChatTimelineController(
      controller: c,
      nodeId: n,
      sessionId: s,
      onCloseAttachConstellation: _composer.closeAttachConstellationImmediate,
      onTimelineBuilt: () => ChatScreen.debugTimelineBuildCount++,
    );
    _overlays = ChatOverlayStateController(
      configController: _config,
      composerListenable: _composer,
    );
    _workspace = ChatWorkspaceCoordinator(
      controller: c,
      nodeId: n,
      sessionId: s,
      vsync: this,
      stageKey: _stackKey,
      composerController: _composer,
      overlayController: _overlays,
      onStagePresenceChanged: _onWorkspaceStageChanged,
    );
    _knowledge = ChatKnowledgeCoordinator(
      controller: c,
      nodeId: n,
      sessionId: s,
      timelineController: _timeline,
      buildSessionRoute: ChatScreen.buildSessionRoute,
      onCollapseWorkspaceOverlays: _workspace.collapseOverlays,
      onLaunchKnowledgeCard: _workspace.launchKnowledgeCard,
      initialAnchorEntryId: widget.initialAnchorEntryId,
      sharedJumpReturnStack: widget.jumpReturnStack,
    );
    _chatListenable = _buildChatListenable();
    _popScopeListenable = _overlays.buildPopScopeListenable(
      _workspace.stage?.deckOpenListenable,
    );
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final (c, n, s) = (widget.controller, widget.nodeId, widget.sessionId);
    if (identical(oldWidget.controller, c) &&
        oldWidget.nodeId == n &&
        oldWidget.sessionId == s) {
      if (oldWidget.initialAnchorEntryId != widget.initialAnchorEntryId) {
        _knowledge.armInitialAnchorJump(widget.initialAnchorEntryId);
      }
      return;
    }
    _config.resetForSessionSwitch(controller: c, nodeId: n, sessionId: s);
    c.enterSession(n, s);
    oldWidget.controller.leaveSession(oldWidget.nodeId, oldWidget.sessionId);
    _timeline.resetForSessionSwitch(controller: c, nodeId: n, sessionId: s);
    _composer.resetForSessionSwitch(
      controller: c,
      nodeId: n,
      sessionId: s,
      initialQuotedSnippet: widget.initialQuotedSnippet,
    );
    _overlays.resetForSessionSwitch(nodeId: n, sessionId: s);
    _workspace.resetForSessionSwitch(controller: c, nodeId: n, sessionId: s);
    _knowledge.resetForSessionSwitch(
      controller: c,
      nodeId: n,
      sessionId: s,
      initialAnchorEntryId: widget.initialAnchorEntryId,
      sharedJumpReturnStack: widget.jumpReturnStack,
    );
    _chatListenable = _buildChatListenable();
    _popScopeListenable = _overlays.buildPopScopeListenable(
      _workspace.stage?.deckOpenListenable,
    );
  }

  @override
  void dispose() {
    _config.dispose();
    widget.controller.leaveSession(widget.nodeId, widget.sessionId);
    _composer.dispose();
    _workspace.dispose();
    _knowledge.dispose();
    _timeline.dispose();
    _overlays.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChatSessionHostScope(
    controller: widget.controller,
    nodeId: widget.nodeId,
    sessionId: widget.sessionId,
    jumpReturnStack: widget.jumpReturnStack,
    readJumpContext: _knowledge.readJumpContext,
    restoreJumpOrigin: _knowledge.restoreJumpOrigin,
    buildSessionRoute: ChatScreen.buildSessionRoute,
    child: ListenableBuilder(
      listenable: _chatListenable,
      builder: (context, _) => _buildSessionShell(context),
    ),
  );

  Widget _buildSessionShell(BuildContext context) {
    final c = widget.controller;
    final frame = ChatSessionFrame.resolve(
      context,
      controller: c,
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
      dockHeight: _composer.dockHeight,
      replyBranchId: _composer.replyBranchId,
      branchActionInFlight: _composer.branchActionInFlight,
      workspaceStage: _workspace.stage,
      voiceStoreEpoch: _timeline.voiceStoreEpoch,
    );
    final viewportSnap = ChatTimelineViewport.resolveSnapshot(
      controller: c,
      frame: frame,
      timelineController: _timeline,
      composerController: _composer,
      liveBranchListenable: _chatListenable,
      buildEntryCard: _workspace.entryCardBuilder(
        context,
        frame: frame,
        knowledgeCoordinator: _knowledge,
      ),
      wrapScrollLockableList: _workspace.wrapScrollLockableList,
    );
    _knowledge.consumePendingInitialAnchorJump(
      viewportSnap.timelineItems,
      hasMoreBefore: frame.hasLoadMore,
    );
    final peekEnabled =
        frame.showRoomFooter && viewportSnap.timelineItems.isNotEmpty;
    _timeline.roomWhisperPeek.syncEnabled(peekEnabled);
    _overlays.handleAutoCollapse(
      keyboardOpen: frame.keyboardOpen,
      hasPendingApprovals: frame.pendingApprovals.isNotEmpty,
    );

    return ChatWorkspaceStageHost(
      stackKey: _stackKey,
      controller: c,
      frame: frame,
      viewportSnapshot: viewportSnap,
      peekEnabled: peekEnabled,
      popScopeListenable: _popScopeListenable,
      configController: _config,
      composerController: _composer,
      timelineController: _timeline,
      overlayController: _overlays,
      workspaceCoordinator: _workspace,
      knowledgeCoordinator: _knowledge,
      onApplyConfigOption: _applyConfig,
      onShowMessage: _showSnack,
      onSessionDeleted: _popIfMounted,
    );
  }
}
