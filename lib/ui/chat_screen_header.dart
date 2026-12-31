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

  Widget _buildSettingsOverlay(
    BuildContext context, {
    required bool isRoomMode,
    required bool isBypassPermissions,
    required bool isRunning,
    required bool isLocal,
    required HubRemoteConfigOption? modelOption,
    required HubRemoteConfigOption? effortOption,
    required HubRemoteConfigOption? modeOption,
    required List<HubRemoteConfigOption> extraConfigOptions,
    required bool hasNodeAgents,
    required String currentAgentId,
    required String currentAgentLabel,
    required String title,
    required String nodeName,
    required String workspacePath,
    required int entryCount,
    required String? fallbackSpeakerLabel,
    required List<HubRemoteTranscriptEntry> mainlineEntries,
    required String statusLabel,
  }) {
    final sessionOverlay = widget.controller.knowledgeService
        .findOverlayForSessionId(
          widget.sessionId,
          preferredNodeId: widget.nodeId,
        );
    final sessionFolder =
        (sessionOverlay?.folderId != null &&
            sessionOverlay!.folderId!.trim().isNotEmpty)
        ? widget.controller.knowledgeService.getFolder(
            sessionOverlay.folderId!.trim(),
          )
        : null;
    final organizeLabel = sessionFolder?.name ?? 'Organize';
    return ChatSettingsConstellationOverlay(
      isRoomMode: isRoomMode,
      isBypassPermissions: isBypassPermissions,
      canToggleBypassPermissions: modeOption != null,
      modelOption: modelOption,
      effortOption: effortOption,
      onApplyConfigOption: _applyConfigOption,
      onSelectUiMode: (studio) =>
          unawaited(widget.controller.setUiMode(studio ? 'studio' : 'room')),
      onToggleBypassPermissions: (bypass) {
        if (modeOption == null) return;
        final fallbackNonBypass = modeOption.options
            .where(
              (c) =>
                  c.value != ChatSessionConfigController.bypassPermissionsValue,
            )
            .firstOrNull;
        final targetValue = bypass
            ? ChatSessionConfigController.bypassPermissionsValue
            : (fallbackNonBypass?.value ?? 'default');
        unawaited(
          _applyConfigOption(
            modeOption,
            targetValue,
            deferDispatch: const Duration(milliseconds: 260),
          ),
        );
      },
      onCompact: () {
        _settingsOpenNotifier.value = false;
        unawaited(_composer.handleCompact());
      },
      onDeleteSession: () => unawaited(_composer.handleDeleteCurrentSession()),
      canDeleteSession: widget.controller.canManageSession(widget.nodeId),
      hasNodeAgents: hasNodeAgents,
      currentAgentLabel: currentAgentLabel,
      onSwitchProvider: () =>
          unawaited(_composer.handleSwitchProvider(context, currentAgentId)),
      onConfigureFanout: () =>
          unawaited(_composer.handleConfigureFanout(context, currentAgentId)),
      armedFanoutCount: _composer.armedFanout?.targets.length ?? 0,
      showDispatchToggle: isRunning && isLocal && !isRoomMode,
      isSteerMode: _composer.dispatchMode == 'steer',
      onToggleDispatchMode: _composer.toggleDispatchMode,
      organizeLabel: organizeLabel,
      onOrganizeSession: () => unawaited(
        showSessionCurationSheet(
          context,
          knowledgeService: widget.controller.knowledgeService,
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          sessionTitle: title,
        ),
      ),
      onResync: () => unawaited(
        widget.controller.forceResyncSession(widget.nodeId, widget.sessionId),
      ),
      onOpenMoreActions: () => unawaited(
        showChatSessionActionsSheet(
          context,
          controller: widget.controller,
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          title: title,
          nodeName: nodeName,
          workspacePath: workspacePath,
          modelLabel: fallbackSpeakerLabel,
          entryCount: entryCount,
          statusLabel: statusLabel,
          entries: mainlineEntries,
          onCompact: _composer.handleCompact,
          onDeleted: () {
            if (mounted) Navigator.of(context).pop();
          },
          advancedOptions: extraConfigOptions,
          onApplyConfigOption: _applyConfigOption,
        ),
      ),
      originOffset: _settingsOriginOffset,
      onClose: () => _settingsOpenNotifier.value = false,
    );
  }

  Widget _buildFleetDrawerOverlay({
    required List<PdaBackgroundTask> runningTasks,
    required List<HubRemoteTranscriptEntry> parentEntries,
    required double bottomClearance,
  }) => SkyFleetDrawerOverlay(
    controller: widget.controller,
    nodeId: widget.nodeId,
    sessionId: widget.sessionId,
    tasks: runningTasks,
    parentEntries: parentEntries,
    bottomClearance: bottomClearance,
    onCancelTask: (task) => widget.controller.cancelBackgroundTask(
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
      taskId: task.id,
    ),
    onClose: () => _fleetDrawerOpenNotifier.value = false,
  );
}
