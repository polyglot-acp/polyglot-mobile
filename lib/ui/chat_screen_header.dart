part of 'chat_screen.dart';

/// Layer 3 top floating header and compact non-chat Session Curation Pill
/// builders for [_ChatScreenState].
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
    // Place the compact curation pill, Index Lens trigger, Jump Breadcrumb,
    // and non-chat Knowledge Card Pill beneath ChatFloatingHeader so pulling
    // down the header's arc-dial preview renders cleanly above them.
    if (overlaysAllowed)
      Positioned(
        left: 14,
        right: 14,
        top: topClearance - 4.0,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: SessionCurationPill(
                    knowledgeService: widget.controller.knowledgeService,
                    nodeId: widget.nodeId,
                    sessionId: widget.sessionId,
                    sessionTitle: title,
                    surface: surface,
                    isRoomMode: isRoomMode,
                  ),
                ),
                const SizedBox(width: 6),
                _buildKnowledgeIndexLensTrigger(
                  surface: surface,
                  isRoomMode: isRoomMode,
                  title: title,
                ),
              ],
            ),
            _buildKnowledgeHeaderFeedbackStack(
              surface: surface,
              isRoomMode: isRoomMode,
              title: title,
            ),
          ],
        ),
      ),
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
