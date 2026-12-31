part of 'chat_screen.dart';

ChatSessionJumpContext _readChatScreenJumpContext(_ChatScreenState state) {
  final scrollOffset = state._scrollController.hasClients
      ? state._scrollController.offset
      : 0.0;
  return (
    returnStack: state._knowledgeUi.jumpReturnStack,
    scrollOffset: scrollOffset,
  );
}

void _restoreChatScreenJumpOrigin(
  _ChatScreenState state, {
  double? scrollOffset,
  String? entryId,
}) {
  if (!state.mounted) return;
  final cleanEntryId = entryId?.trim();
  if (cleanEntryId != null && cleanEntryId.isNotEmpty) {
    if (state._scrollToEntryId(cleanEntryId)) return;
  }
  if (scrollOffset != null && state._scrollController.hasClients) {
    final maxExtent = state._scrollController.position.maxScrollExtent;
    final target = scrollOffset.clamp(0.0, maxExtent).toDouble();
    if ((state._scrollController.offset - target).abs() > 0.5) {
      state._scrollController.jumpTo(target);
    }
  }
}

Route<void> _buildChatSessionRoute({
  required PdaController controller,
  required String nodeId,
  required String sessionId,
  KnowledgeJumpReturnStack? jumpReturnStack,
}) => MaterialPageRoute<void>(
  builder: (_) => ChatScreen(
    controller: controller,
    nodeId: nodeId,
    sessionId: sessionId,
    jumpReturnStack: jumpReturnStack,
  ),
);

/// Layer 3 top floating header and transient knowledge feedback builders for
/// [_ChatScreenState].
///
/// The persistent translucent `SessionCurationPill` and standalone `KB` box
/// have been removed from the reading area; session folder/tag organization
/// lives cleanly inside the top-pill session menu and actions sheet, while
/// transient feedback (jump return breadcrumb / undo pill) occupies 0 dp at
/// rest.
extension _ChatScreenHeader on _ChatScreenState {
  List<Widget> _buildHeaderAndCurationLayers(
    BuildContext context, {
    required RemoteSessionMirror? mirror,
    required PolyglotSurfaceTheme surface,
    required bool isRoomMode,
    required bool overlaysAllowed,
    required double topClearance,
    required String title,
    required PdaResolvedRunStatus resolvedStatus,
    required Color roomDotColor,
    required Color statusColor,
    required String? fallbackSpeakerLabel,
    required List<HubRemoteApprovalRequest> pendingApprovals,
    required SkyIslandsStageController? workspaceStage,
  }) => <Widget>[
    // Transient jump return breadcrumb & undoable KB feedback pill beneath
    // ChatFloatingHeader (strictly 0 dp when idle so scrolled chat text is
    // never obscured).
    if (overlaysAllowed)
      Positioned(
        left: 14,
        right: 14,
        top: topClearance - 2.0,
        child: _buildKnowledgeHeaderFeedbackStack(
          surface: surface,
          isRoomMode: isRoomMode,
          title: title,
        ),
      ),
    Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: ListenableBuilder(
        listenable: _headerCrownListenable,
        builder: (context, _) {
          final settingsPreviewSummary = _configController
              .buildSettingsPreviewSummary(
                mirror,
                fallbackSpeakerLabel: fallbackSpeakerLabel,
              );
          return ChatFloatingHeader(
            surface: surface,
            isRoomMode: isRoomMode,
            isSettingsOpen: overlaysAllowed && _settingsOpenNotifier.value,
            title: title,
            badgeText: chatCrownAlertBadgeText(resolvedStatus),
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
              _settingsOpenNotifier.value = !_settingsOpenNotifier.value;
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
  ];
}
