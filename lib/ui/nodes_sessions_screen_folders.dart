part of 'nodes_sessions_screen.dart';

extension _NodesSessionsScreenFolders on _NodesSessionsScreenState {
  Widget _buildProjectFolderCard(
    BuildContext context,
    HubNodeInfo node,
    NodeProjectFolderGroup folder,
  ) {
    final colors = context.colors;
    final isExpanded = _isFolderExpanded(node.nodeId, folder);
    final limit = _visibleSessionLimit(node.nodeId, folder.id);
    final totalSessions = folder.sessions.length;
    final visibleSessions = totalSessions > limit
        ? folder.sessions.sublist(0, limit)
        : folder.sessions;
    final remainingCount = totalSessions - visibleSessions.length;
    final showPaginationFooter =
        totalSessions > kDefaultVisibleSessionsPerFolder &&
        (remainingCount > 0 || limit > kDefaultVisibleSessionsPerFolder);

    final folderIconColor = folder.isGeneral
        ? colors.textMuted
        : folder.pinned
        ? colors.accentPrimary
        : colors.accentSecondary;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: folder.hasPendingAction
                ? colors.accentPrimary.withValues(alpha: 0.72)
                : colors.borderSubtle,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Material(
                color: colors.bgSubtle,
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        key: ValueKey<String>(
                          'folder-header-${node.nodeId}-${folder.id}',
                        ),
                        splashColor: colors.bgHover,
                        highlightColor: colors.bgHover.withValues(alpha: 0.45),
                        onTap: () => _toggleFolderExpanded(node.nodeId, folder),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 10, 8, 10),
                          child: Row(
                            children: [
                              Icon(
                                isExpanded
                                    ? PolyglotIcons.chevronDown
                                    : PolyglotIcons.chevronRight,
                                size: 16,
                                color: colors.textMuted,
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                folder.isGeneral
                                    ? Icons.inbox_outlined
                                    : (isExpanded
                                          ? PolyglotIcons.folderOpen
                                          : PolyglotIcons.folder),
                                size: 15,
                                color: folderIconColor,
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  folder.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textPrimary,
                                    size: 13,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (folder.hasPendingAction) ...[
                                const SizedBox(width: 6),
                                StatusDot(
                                  color: colors.accentPrimary,
                                  size: 6,
                                  pulsing: true,
                                  glow: true,
                                ),
                              ] else if (folder.hasRunning) ...[
                                const SizedBox(width: 6),
                                StatusDot(
                                  color: colors.accentSecondary,
                                  size: 6,
                                  pulsing: true,
                                  glow: true,
                                ),
                              ],
                              const SizedBox(width: 7),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6.5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.bgElevated,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: folder.hasPendingAction
                                        ? colors.accentPrimary.withValues(
                                            alpha: 0.45,
                                          )
                                        : colors.borderSubtle,
                                  ),
                                ),
                                child: Text(
                                  '$totalSessions',
                                  style: PolyglotTypography.monoBadge(
                                    folder.hasPendingAction
                                        ? colors.accentPrimary
                                        : colors.textMuted,
                                    size: 10.5,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 2),
                      child: Semantics(
                        button: true,
                        label: 'New session in ${folder.displayName}',
                        child: Tooltip(
                          message: 'New session in ${folder.displayName}',
                          child: InkWell(
                            key: ValueKey<String>(
                              'folder-add-${node.nodeId}-${folder.id}',
                            ),
                            borderRadius: BorderRadius.circular(8),
                            splashColor: colors.accentPrimary.withValues(
                              alpha: 0.14,
                            ),
                            highlightColor: colors.bgHover.withValues(
                              alpha: 0.45,
                            ),
                            onTap: node.online
                                ? () => _showCreateSessionSheet(
                                    context,
                                    node,
                                    initialProject: folder.project,
                                    initialWorkspacePath: folder.isGeneral
                                        ? null
                                        : folder.workspacePath,
                                    startInGeneral: folder.isGeneral,
                                  )
                                : null,
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: Icon(
                                  PolyglotIcons.newSession,
                                  size: 16,
                                  color: node.online
                                      ? colors.accentPrimary
                                      : colors.textMuted.withValues(alpha: 0.5),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (isExpanded) ...[
                Divider(height: 1, thickness: 1, color: colors.borderSubtle),
                if (visibleSessions.isEmpty)
                  Container(
                    color: colors.bgElevated,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    child: Text(
                      'No sessions yet. Tap + to start one.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                      ),
                    ),
                  )
                else
                  for (var i = 0; i < visibleSessions.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        indent: 14,
                        endIndent: 14,
                        color: colors.borderSubtle.withValues(alpha: 0.65),
                      ),
                    _buildSessionRow(
                      context,
                      node: node,
                      folder: folder,
                      session: visibleSessions[i],
                    ),
                  ],
                if (showPaginationFooter) ...[
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: colors.borderSubtle.withValues(alpha: 0.8),
                  ),
                  _buildFolderPaginationFooter(
                    context,
                    nodeId: node.nodeId,
                    folderId: folder.id,
                    remainingCount: remainingCount,
                    canCollapse: limit > kDefaultVisibleSessionsPerFolder,
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSessionRow(
    BuildContext context, {
    required HubNodeInfo node,
    required NodeProjectFolderGroup folder,
    required HubRemoteSession session,
  }) {
    final mirror = widget.controller.mirrorFor(node.nodeId, session.id);
    final liveTitle = mirror?.header?.title.trim();
    final effectiveTitle = (liveTitle != null && liveTitle.isNotEmpty)
        ? liveTitle
        : (session.title.trim().isEmpty
              ? 'Untitled session'
              : session.title.trim());
    final canManage = widget.controller.canManageSession(node.nodeId);

    return HomeSessionRow(
      controller: widget.controller,
      node: node,
      folder: folder,
      session: session,
      onTap: () => _openSession(context, node.nodeId, session.id),
      onMoreActions: canManage
          ? () => unawaited(
              showHomeSessionActionsSheet(
                context,
                controller: widget.controller,
                node: node,
                session: session,
                currentTitle: effectiveTitle,
              ),
            )
          : null,
    );
  }

  Widget _buildFolderPaginationFooter(
    BuildContext context, {
    required String nodeId,
    required String folderId,
    required int remainingCount,
    required bool canCollapse,
  }) {
    final colors = context.colors;
    final showMoreLabel = remainingCount > kFolderSessionsPageSize
        ? 'Show $kFolderSessionsPageSize more ($remainingCount left)'
        : 'Show $remainingCount more';

    return Material(
      color: colors.bgSubtle,
      child: Row(
        children: [
          if (remainingCount > 0)
            Expanded(
              child: InkWell(
                key: ValueKey<String>('folder-more-$nodeId-$folderId'),
                splashColor: colors.bgHover,
                highlightColor: colors.bgHover.withValues(alpha: 0.45),
                onTap: () => _showMoreSessions(nodeId, folderId),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 9,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        PolyglotIcons.chevronDown,
                        size: 14,
                        color: colors.accentPrimary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        showMoreLabel,
                        style: PolyglotTypography.uiLabel(
                          colors.accentPrimary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (remainingCount > 0 && canCollapse)
            Container(width: 1, height: 20, color: colors.borderSubtle),
          if (canCollapse)
            Expanded(
              flex: remainingCount > 0 ? 0 : 1,
              child: InkWell(
                key: ValueKey<String>('folder-less-$nodeId-$folderId'),
                splashColor: colors.bgHover,
                highlightColor: colors.bgHover.withValues(alpha: 0.45),
                onTap: () => _collapseExtraSessions(nodeId, folderId),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 9,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        PolyglotIcons.chevronUp,
                        size: 14,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Show less',
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 12,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildNodeFoldersPaginationBar(
    BuildContext context, {
    required String nodeId,
    required int hiddenCount,
    required bool canCollapse,
  }) {
    final colors = context.colors;
    final showMoreLabel = hiddenCount > kNodeFoldersPageSize
        ? 'Show $kNodeFoldersPageSize more projects ($hiddenCount left)'
        : 'Show $hiddenCount more project${hiddenCount == 1 ? '' : 's'}';

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Material(
          color: colors.bgSubtle,
          child: Row(
            children: [
              if (hiddenCount > 0)
                Expanded(
                  child: InkWell(
                    key: ValueKey<String>('node-more-folders-$nodeId'),
                    splashColor: colors.bgHover,
                    highlightColor: colors.bgHover.withValues(alpha: 0.45),
                    onTap: () => _showMoreFolders(nodeId),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            PolyglotIcons.chevronDown,
                            size: 14,
                            color: colors.accentPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            showMoreLabel,
                            style: PolyglotTypography.uiLabel(
                              colors.accentPrimary,
                              size: 12,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (hiddenCount > 0 && canCollapse)
                Container(width: 1, height: 20, color: colors.borderSubtle),
              if (canCollapse)
                Expanded(
                  flex: hiddenCount > 0 ? 0 : 1,
                  child: InkWell(
                    key: ValueKey<String>('node-less-folders-$nodeId'),
                    splashColor: colors.bgHover,
                    highlightColor: colors.bgHover.withValues(alpha: 0.45),
                    onTap: () => _collapseExtraFolders(nodeId),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            PolyglotIcons.chevronUp,
                            size: 14,
                            color: colors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Show fewer',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 12,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSession(BuildContext context, String nodeId, String sessionId) {
    _controller.subscribeSession(nodeId, sessionId);
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            controller: _controller,
            nodeId: nodeId,
            sessionId: sessionId,
          ),
        ),
      ),
    );
  }

  Future<void> _showCreateSessionSheet(
    BuildContext context,
    HubNodeInfo node, {
    HubRemoteProject? initialProject,
    String? initialWorkspacePath,
    bool startInGeneral = false,
  }) async {
    final created = await showCreateSessionSheet(
      context,
      controller: _controller,
      node: node,
      initialProject: initialProject,
      initialWorkspacePath: initialWorkspacePath,
      startInGeneral: startInGeneral,
    );
    if (created != null && context.mounted) {
      _openSession(context, node.nodeId, created.id);
    }
  }

  Widget _buildLocalRuntimeStatusRow(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        StatusDot(color: colors.statusOk, size: 6),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Ready on this phone. Configure local assistants in Settings → Runtime & Advanced or start a new chat.',
            style: PolyglotTypography.uiLabel(colors.textSecondary, size: 12.5),
          ),
        ),
      ],
    );
  }

  void _showSettingsSheet(BuildContext context) =>
      showPdaSettingsSheet(context, _controller);
}
