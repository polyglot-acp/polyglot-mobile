part of 'chat_screen.dart';

/// Active [ChatScreen] return-stack and scroll-position snapshot used when
/// hopping to another session via a Session MCP portal, Fleet Drawer, or
/// `@session` reference.
typedef ChatScreenJumpContext = ({
  KnowledgeJumpReturnStack returnStack,
  double scrollOffset,
});

/// Reads the enclosing [ChatScreen]'s shared [KnowledgeJumpReturnStack] and
/// current scroll offset so every cross-session jump shares a single bounded
/// LIFO return stack with KB `SourceAnchor` teleports.
ChatScreenJumpContext? readChatScreenJumpContext(BuildContext context) {
  final state = context.findAncestorStateOfType<_ChatScreenState>();
  if (state == null) return null;
  final scrollOffset = state._scrollController.hasClients
      ? state._scrollController.offset
      : 0.0;
  return (
    returnStack: state._knowledgeUi.jumpReturnStack,
    scrollOffset: scrollOffset,
  );
}

/// Restores an explicit scroll offset or entry anchor on the enclosing
/// [ChatScreen] after a cross-session route returns.
void restoreChatScreenJumpOrigin(
  BuildContext context, {
  double? scrollOffset,
  String? entryId,
}) {
  if (!context.mounted) return;
  final state = context.findAncestorStateOfType<_ChatScreenState>();
  if (state == null || !state.mounted) return;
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
    required bool showCompletionPopover,
    required SkyIslandsStageController? workspaceStage,
  }) {
    _syncMascotHostFromBuild(
      context,
      isRoomMode: isRoomMode,
      resolvedStatus: resolvedStatus,
      overlaysAllowed: overlaysAllowed,
      pendingApprovals: pendingApprovals,
      showCompletionPopover: showCompletionPopover,
      workspaceStage: workspaceStage,
    );
    return <Widget>[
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
    ..._buildMascotTopCurtainLayers(context),
    Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: ListenableBuilder(
        listenable: _headerCrownListenable,
        builder: (context, _) {
          final settingsPreviewSummary = _buildSettingsPreviewSummary(
            mirror,
            fallbackSpeakerLabel: fallbackSpeakerLabel,
          );
          return ChatFloatingHeader(
            surface: surface,
            isRoomMode: isRoomMode,
            isSettingsOpen: overlaysAllowed && _settingsOpenNotifier.value,
            title: title,
            badgeText: _crownAlertBadgeText(resolvedStatus),
            settingsPreviewSummary: settingsPreviewSummary,
            statusDotColor: isRoomMode ? roomDotColor : statusColor,
            statusPulsing:
                resolvedStatus.isActive ||
                resolvedStatus.isSyncing ||
                resolvedStatus.phase == PdaRunPhase.needsApproval,
            statusAttention: resolvedStatus.isAttention,
            externalTugPulseEpoch: _mascotHost.crownTugPulseEpoch.value,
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
}
