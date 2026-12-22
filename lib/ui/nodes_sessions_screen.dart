import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/local_acpd_service.dart';
import '../state/pda_controller.dart';
import '../state/pda_session_mirror.dart';
import 'chat_screen.dart';
import 'project_folder_groups.dart';
import 'sheets/local_providers_sheet.dart';
import 'sheets/settings_sheet.dart';
import 'terminal_screen.dart';
import 'widgets/aerospace_controls.dart';

/// Main Mission Control screen listing online Cloud Sandbox and Desktop Nodes
/// with their remote sessions organized into collapsible Aerospace Project
/// Folders.
///
/// Pagination architecture:
/// - **Transcript pagination** (`session.entries.page`) is already shared via
///   `polyglot_core`'s `HubClientTransportRpc.fetchRemoteSessionEntriesPage`,
///   `PdaController.loadOlderEntries`, and `ChatScreen` (not duplicated here).
/// - **Session & folder list pagination** is implemented at the UI layer below
///   (per-folder visible cap + `Show N more` / `Show less`, and per-node folder
///   cap) over the node inventory delivered by `GET /v1/nodes` and
///   `node.inventory`.
final class NodesSessionsScreen extends StatefulWidget {
  const NodesSessionsScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<NodesSessionsScreen> createState() => _NodesSessionsScreenState();
}

final class _NodesSessionsScreenState extends State<NodesSessionsScreen> {
  /// Explicit user expand/collapse overrides keyed by `<nodeId>::<folderId>`.
  /// Absent keys default to expanded when the folder contains sessions and
  /// collapsed when the folder is empty.
  final Map<String, bool> _folderExpandedOverrides = <String, bool>{};

  /// Per-folder visible session caps keyed by `<nodeId>::<folderId>`.
  final Map<String, int> _folderVisibleLimits = <String, int>{};

  /// Per-node visible project folder caps keyed by `<nodeId>`.
  final Map<String, int> _nodeVisibleFolderLimits = <String, int>{};

  PdaController get _controller => widget.controller;

  String _folderStateKey(String nodeId, String folderId) =>
      '$nodeId::$folderId';

  bool _isFolderExpanded(String nodeId, NodeProjectFolderGroup folder) {
    final key = _folderStateKey(nodeId, folder.id);
    return _folderExpandedOverrides[key] ?? folder.sessions.isNotEmpty;
  }

  void _toggleFolderExpanded(String nodeId, NodeProjectFolderGroup folder) {
    final key = _folderStateKey(nodeId, folder.id);
    final currentlyExpanded = _isFolderExpanded(nodeId, folder);
    setState(() {
      _folderExpandedOverrides[key] = !currentlyExpanded;
    });
  }

  int _visibleSessionLimit(String nodeId, String folderId) =>
      _folderVisibleLimits[_folderStateKey(nodeId, folderId)] ??
      kDefaultVisibleSessionsPerFolder;

  void _showMoreSessions(String nodeId, String folderId) {
    final key = _folderStateKey(nodeId, folderId);
    final current =
        _folderVisibleLimits[key] ?? kDefaultVisibleSessionsPerFolder;
    setState(() {
      _folderVisibleLimits[key] = current + kFolderSessionsPageSize;
    });
  }

  void _collapseExtraSessions(String nodeId, String folderId) {
    final key = _folderStateKey(nodeId, folderId);
    setState(() {
      _folderVisibleLimits.remove(key);
    });
  }

  int _visibleFolderLimit(String nodeId) =>
      _nodeVisibleFolderLimits[nodeId] ?? kDefaultVisibleFoldersPerNode;

  void _showMoreFolders(String nodeId) {
    final current =
        _nodeVisibleFolderLimits[nodeId] ?? kDefaultVisibleFoldersPerNode;
    setState(() {
      _nodeVisibleFolderLimits[nodeId] = current + kNodeFoldersPageSize;
    });
  }

  void _collapseExtraFolders(String nodeId) {
    setState(() {
      _nodeVisibleFolderLimits.remove(nodeId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller.nodesListenable,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final colors = context.colors;
    final state = _controller.connectionState;
    final isLocalOnly = !_controller.isPaired && _controller.localOnlyMode;
    final nodes = _controller.nodes;
    final statusColor = isLocalOnly
        ? colors.statusOk
        : switch (state) {
            HubRelayConnectionState.connected => colors.statusOk,
            HubRelayConnectionState.connecting => colors.accentSecondary,
            HubRelayConnectionState.error => colors.statusDanger,
            HubRelayConnectionState.disconnected => colors.textMuted,
          };
    final statusLabel = isLocalOnly
        ? 'Local Mode'
        : switch (state) {
            HubRelayConnectionState.connected => 'Connected',
            HubRelayConnectionState.connecting => 'Connecting…',
            HubRelayConnectionState.error => 'Reconnecting',
            HubRelayConnectionState.disconnected => 'Offline',
          };

    return Scaffold(
      backgroundColor: colors.bgCanvas,
      appBar: AppBar(
        backgroundColor: colors.bgCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Polyglot PDA',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
            const SizedBox(height: 1),
            Row(
              children: [
                StatusDot(
                  color: statusColor,
                  size: 6,
                  pulsing: state == HubRelayConnectionState.connecting,
                ),
                const SizedBox(width: 6),
                Text(
                  '$statusLabel · ${nodes.length} node${nodes.length == 1 ? '' : 's'}',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 10.5,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh nodes',
            icon: Icon(
              Icons.refresh_rounded,
              size: 20,
              color: colors.textSecondary,
            ),
            onPressed: () => unawaited(_controller.refreshNodes()),
          ),
          IconButton(
            tooltip: 'Settings',
            icon: Icon(
              Icons.tune_rounded,
              size: 20,
              color: colors.textSecondary,
            ),
            onPressed: () => _showSettingsSheet(context),
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, thickness: 1, color: colors.borderSubtle),
        ),
      ),
      body: Column(
        children: [
          if (!isLocalOnly && state != HubRelayConnectionState.connected)
            _buildConnectionBanner(context),
          Expanded(
            child: RefreshIndicator(
              color: colors.accentPrimary,
              backgroundColor: colors.bgElevated,
              onRefresh: () async {
                if (!_controller.isPaired) {
                  await _controller.refreshNodes();
                } else if (!_controller.isConnected) {
                  await _controller.connect();
                } else {
                  await _controller.refreshNodes();
                }
              },
              child: nodes.isEmpty
                  ? _buildEmptyState(context)
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                      itemCount: nodes.length,
                      itemBuilder: (context, index) =>
                          _buildNodeSection(context, nodes[index]),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectionBanner(BuildContext context) {
    final colors = context.colors;
    final error = _controller.connectionError;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: _controller.connectionState == HubRelayConnectionState.error
              ? colors.statusDanger
              : colors.borderSubtle,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              error != null && error.isNotEmpty
                  ? error
                  : 'Waiting for Relay Hub connection…',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(colors.textSecondary, size: 12),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => unawaited(_controller.connect()),
            child: Text(
              'Reconnect',
              style: PolyglotTypography.uiLabel(
                colors.accentPrimary,
                size: 12,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final colors = context.colors;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 64),
      children: [
        Icon(Icons.hub_outlined, size: 42, color: colors.textMuted),
        const SizedBox(height: 14),
        Text(
          'No online nodes yet',
          textAlign: TextAlign.center,
          style: PolyglotTypography.displayTitle(colors.textPrimary),
        ),
        const SizedBox(height: 8),
        Text(
          'Bring a Cloud Sandbox or Desktop Polyglot Node online on this Relay Hub, then pull down to refresh.',
          textAlign: TextAlign.center,
          style: PolyglotTypography.body(colors.textSecondary, size: 14),
        ),
      ],
    );
  }

  Widget _buildNodeSection(BuildContext context, HubNodeInfo node) {
    final colors = context.colors;
    final kindLower = node.kind.toLowerCase();
    final isCloud = kindLower == 'cloud';
    final isLocal = kindLower == 'local';
    final nodeKindLabel = isLocal
        ? 'Local Node'
        : (isCloud ? 'Cloud Node' : 'Desktop Node');
    final folders = groupNodeSessionsIntoFolders(node);
    final folderLimit = _visibleFolderLimit(node.nodeId);
    final visibleFolders = folders.length > folderLimit
        ? folders.sublist(0, folderLimit)
        : folders;
    final hiddenFoldersCount = folders.length - visibleFolders.length;

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 2, 2, 10),
            child: Row(
              children: [
                StatusDot(
                  color: node.online ? colors.statusOk : colors.textMuted,
                  size: 6.5,
                  glow: node.online,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 13.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '$nodeKindLabel'
                        '${node.platform.isNotEmpty ? ' · ${node.platform}' : ''}'
                        '${isLocal && node.arch.isNotEmpty ? ' · ${node.arch}' : ''}',
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (node.pendingApprovalCount > 0) ...[
                  KbdBadge(
                    label: '${node.pendingApprovalCount} approval',
                    highlight: true,
                  ),
                  const SizedBox(width: 8),
                ],
                if (isLocal) ...[
                  Material(
                    color: _controller.localLinuxContainerStatus.isReady
                        ? colors.bgAccentSubtle
                        : colors.bgSubtle,
                    borderRadius: BorderRadius.circular(8),
                    child: Tooltip(
                      message: 'Linux Terminal',
                      child: InkWell(
                        key: const ValueKey<String>('local-terminal-button'),
                        borderRadius: BorderRadius.circular(8),
                        splashColor:
                            colors.accentPrimary.withValues(alpha: 0.12),
                        onTap: () => unawaited(
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  TerminalScreen(controller: _controller),
                            ),
                          ),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color:
                                  _controller.localLinuxContainerStatus.isReady
                                  ? colors.accentPrimary.withValues(alpha: 0.5)
                                  : colors.borderStrong,
                            ),
                          ),
                          child: Icon(
                            Icons.terminal_rounded,
                            size: 14,
                            color: _controller.localLinuxContainerStatus.isReady
                                ? colors.accentPrimary
                                : colors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: colors.bgSubtle,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      key: const ValueKey<String>('local-providers-button'),
                      borderRadius: BorderRadius.circular(8),
                      splashColor: colors.accentPrimary.withValues(alpha: 0.12),
                      onTap: () =>
                          showLocalProvidersSheet(context, _controller),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.borderStrong),
                        ),
                        child: Text(
                          'Providers',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                if (isLocal && node.agents.isEmpty)
                  KbdBadge(
                    label:
                        'FFI v${_controller.localDiagnostics.protocolVersion ?? 1}',
                  )
                else
                  Material(
                    color: colors.bgAccentSubtle,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      splashColor: colors.accentPrimary.withValues(alpha: 0.14),
                      highlightColor:
                          colors.accentPrimary.withValues(alpha: 0.08),
                      onTap: node.online
                          ? () => _showCreateSessionSheet(context, node)
                          : null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: colors.accentPrimary.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.add_rounded,
                              size: 14,
                              color: colors.accentPrimary,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              'New',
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
              ],
            ),
          ),
          if (folders.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.borderSubtle),
              ),
              child: isLocal
                  ? _buildLocalRuntimeStatusRow(context)
                  : Text(
                      'No active sessions on this node. Tap + New to start one.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12.5,
                      ),
                    ),
            )
          else ...[
            for (final folder in visibleFolders)
              _buildProjectFolderCard(context, node, folder),
            if (hiddenFoldersCount > 0 ||
                (folders.length > kDefaultVisibleFoldersPerNode &&
                    folderLimit > kDefaultVisibleFoldersPerNode))
              _buildNodeFoldersPaginationBar(
                context,
                nodeId: node.nodeId,
                hiddenCount: hiddenFoldersCount,
                canCollapse: folderLimit > kDefaultVisibleFoldersPerNode,
              ),
          ],
        ],
      ),
    );
  }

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
                      padding: const EdgeInsets.only(right: 6),
                      child: Tooltip(
                        message: 'New session in ${folder.displayName}',
                        child: InkWell(
                          key: ValueKey<String>(
                            'folder-add-${node.nodeId}-${folder.id}',
                          ),
                          borderRadius: BorderRadius.circular(7),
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
                            width: 32,
                            height: 32,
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
    final colors = context.colors;
    final mirror = widget.controller.mirrorFor(node.nodeId, session.id);
    final resolved = widget.controller.resolveRunStatus(
      node.nodeId,
      session.id,
    );
    final liveHeader = mirror?.header;

    final liveTitle = liveHeader?.title.trim();
    final effectiveTitle = (liveTitle != null && liveTitle.isNotEmpty)
        ? liveTitle
        : (session.title.trim().isEmpty
              ? 'Untitled session'
              : session.title.trim());

    final effectiveEntryCount = math.max(
      session.entryCount,
      math.max(liveHeader?.entryCount ?? 0, mirror?.entries.length ?? 0),
    );

    final liveModelLabel = liveHeader?.currentModelLabel?.trim();
    final effectiveModelLabel =
        (liveModelLabel != null && liveModelLabel.isNotEmpty)
        ? liveModelLabel
        : session.currentModelLabel;

    final liveUpdatedAt = liveHeader?.updatedAt;
    final effectiveUpdatedAt =
        (liveUpdatedAt != null &&
            (session.updatedAt == null ||
                liveUpdatedAt.isAfter(session.updatedAt!)))
        ? liveUpdatedAt
        : session.updatedAt;

    final needsAction =
        isSessionNeedsAction(session) ||
        (mirror != null && mirror.pendingApprovals.isNotEmpty) ||
        resolved.phase == PdaRunPhase.needsApproval;
    final isRunning =
        !needsAction && (isSessionRunning(session) || resolved.isActive);
    final isError =
        resolved.phase == PdaRunPhase.error || session.status == 'error';
    final dotColor = needsAction
        ? colors.accentPrimary
        : isRunning
        ? colors.accentSecondary
        : isError
        ? colors.statusDanger
        : colors.statusOk;

    final metaParts = <String>[];
    if (effectiveModelLabel != null && effectiveModelLabel.isNotEmpty) {
      metaParts.add(effectiveModelLabel);
    } else if (session.agentId.isNotEmpty) {
      metaParts.add(session.agentId);
    }

    if (session.worktreeBranch != null &&
        session.worktreeBranch!.trim().isNotEmpty) {
      metaParts.add(session.worktreeBranch!.trim());
    } else {
      final workspaceLabel = formatCrossPlatformWorkspaceName(
        session.workspacePath,
      );
      if (folder.isGeneral) {
        if (workspaceLabel == 'Scratch') {
          metaParts.add('Scratch');
        }
      } else if (workspaceLabel.isNotEmpty &&
          workspaceLabel.toLowerCase() != folder.displayName.toLowerCase()) {
        metaParts.add(workspaceLabel);
      }
    }

    final relTime = formatCompactRelativeTime(effectiveUpdatedAt);
    if (relTime.isNotEmpty && !isRunning && !needsAction) {
      metaParts.add(relTime);
    }

    return Material(
      color: needsAction
          ? colors.bgAccentSubtle.withValues(alpha: 0.24)
          : colors.bgElevated,
      child: InkWell(
        splashColor: colors.bgHover,
        highlightColor: colors.bgHover.withValues(alpha: 0.45),
        onTap: () => _openSession(context, node.nodeId, session.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusDot(
                    color: dotColor,
                    size: 6.5,
                    pulsing: isRunning || needsAction,
                    glow: isRunning || needsAction,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      effectiveTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.body(
                        colors.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ).copyWith(height: 1.3),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$effectiveEntryCount',
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10.5,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 15,
                    color: colors.textMuted,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const SizedBox(width: 15.5),
                  Expanded(
                    child: Text(
                      metaParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        colors.textSecondary,
                        size: 10.5,
                      ),
                    ),
                  ),
                  if (needsAction) ...[
                    const SizedBox(width: 8),
                    const KbdBadge(label: 'Needs approval', highlight: true),
                  ] else if (isRunning) ...[
                    const SizedBox(width: 8),
                    Text(
                      'Running',
                      style: PolyglotTypography.monoBadge(
                        colors.accentSecondary,
                        size: 10.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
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
    final colors = context.colors;
    final created = await showModalBottomSheet<HubRemoteSession>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      backgroundColor: colors.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _CreateSessionSheet(
        controller: _controller,
        node: node,
        initialProject: initialProject,
        initialWorkspacePath: initialWorkspacePath,
        startInGeneral: startInGeneral,
      ),
    );
    if (created != null && context.mounted) {
      _openSession(context, node.nodeId, created.id);
    }
  }

  Widget _buildLocalRuntimeStatusRow(BuildContext context) {
    final colors = context.colors;
    final diag = _controller.localDiagnostics;
    final execOk = diag.execProbeState == LocalExecProbeState.passed;
    final execStatus = switch (diag.execProbeState) {
      LocalExecProbeState.passed => 'filesDir execve OK',
      LocalExecProbeState.failed => 'filesDir execve blocked',
      LocalExecProbeState.untested => 'probing sandbox…',
      LocalExecProbeState.unsupported => 'non-Android host',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            StatusDot(
              color: diag.ffiLoaded && execOk
                  ? colors.statusOk
                  : colors.accentSecondary,
              size: 6,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                'acpd-ffi v${diag.protocolVersion ?? 1} · $execStatus',
                style: PolyglotTypography.monoBadge(
                  colors.textSecondary,
                  size: 11,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Text(
          'Embedded on-device Rust engine ready. Tap Settings to inspect or re-test sandbox diagnostics.',
          style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
        ),
      ],
    );
  }

  void _showSettingsSheet(BuildContext context) =>
      showPdaSettingsSheet(context, _controller);
}

final class _WorkspaceOption {
  const _WorkspaceOption({
    required this.key,
    required this.label,
    this.projectId,
    this.workspacePath,
  });

  final String key;
  final String label;
  final String? projectId;
  final String? workspacePath;
}

final class _CreateSessionSheet extends StatefulWidget {
  const _CreateSessionSheet({
    required this.controller,
    required this.node,
    this.initialProject,
    this.initialWorkspacePath,
    this.startInGeneral = false,
  });

  final PdaController controller;
  final HubNodeInfo node;
  final HubRemoteProject? initialProject;
  final String? initialWorkspacePath;
  final bool startInGeneral;

  @override
  State<_CreateSessionSheet> createState() => _CreateSessionSheetState();
}

final class _CreateSessionSheetState extends State<_CreateSessionSheet> {
  static const String _generalOptionKey = '__general__';

  late final List<HubRemoteAgent> _agents;
  late final List<_WorkspaceOption> _workspaceOptions;
  String? _selectedAgentId;
  String? _selectedModelId;
  String? _selectedThoughtLevel;
  String? _selectedWorkspaceKey;
  bool _bypassPermissions = false;
  bool _submitting = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    final installed = widget.node.agents.where((a) => a.installed).toList();
    _agents = installed.isNotEmpty ? installed : widget.node.agents;
    _selectedAgentId = _agents.isNotEmpty ? _agents.first.id : null;
    _syncCachedConfigDefaults(_selectedAgentId);

    final options = <_WorkspaceOption>[];
    String? preselectedKey;

    for (final project in widget.node.projects) {
      final label = project.displayName.trim().isNotEmpty
          ? project.displayName.trim()
          : formatCrossPlatformWorkspaceName(project.rootPath);
      final key = 'proj:${project.id}';
      options.add(
        _WorkspaceOption(
          key: key,
          label: label.isNotEmpty ? label : 'Project',
          projectId: project.id,
          workspacePath: project.rootPath,
        ),
      );
      if (widget.initialProject != null &&
          widget.initialProject!.id == project.id) {
        preselectedKey = key;
      }
    }

    final customPath = widget.initialWorkspacePath?.trim() ?? '';
    if (!widget.startInGeneral &&
        preselectedKey == null &&
        customPath.isNotEmpty &&
        !isScratchOrEmptyWorkspacePath(customPath)) {
      final normCustom = normalizeCrossPlatformPath(customPath);
      for (final opt in options) {
        if (opt.workspacePath != null &&
            normalizeCrossPlatformPath(opt.workspacePath!) == normCustom) {
          preselectedKey = opt.key;
          break;
        }
      }
      if (preselectedKey == null) {
        final key = 'ws:$normCustom';
        final label = formatCrossPlatformWorkspaceName(customPath);
        options.insert(
          0,
          _WorkspaceOption(
            key: key,
            label: label.isNotEmpty ? label : customPath,
            workspacePath: customPath,
          ),
        );
        preselectedKey = key;
      }
    }

    if (options.isNotEmpty) {
      options.add(
        const _WorkspaceOption(
          key: _generalOptionKey,
          label: 'General (No workspace)',
        ),
      );
    }

    _workspaceOptions = List<_WorkspaceOption>.unmodifiable(options);
    if (widget.startInGeneral) {
      _selectedWorkspaceKey = options.isNotEmpty ? _generalOptionKey : null;
    } else if (preselectedKey != null) {
      _selectedWorkspaceKey = preselectedKey;
    } else if (options.isNotEmpty) {
      _selectedWorkspaceKey = options.first.key;
    }
  }

  HubRemoteConfigOption? _cachedOptionFor(
    String? agentId,
    bool Function(HubRemoteConfigOption) predicate,
  ) {
    if (agentId == null || agentId.isEmpty) return null;
    final opts = widget.controller.cachedConfigOptionsForAgent(
      widget.node.nodeId,
      agentId,
    );
    for (final opt in opts) {
      if (predicate(opt)) return opt;
    }
    return null;
  }

  HubRemoteConfigOption? _modelOptionFor(String? agentId) => _cachedOptionFor(
    agentId,
    (opt) => opt.category == 'model' || opt.id == 'model',
  );

  HubRemoteConfigOption? _thoughtOptionFor(String? agentId) => _cachedOptionFor(
    agentId,
    (opt) {
      final id = opt.id.toLowerCase();
      return opt.category == 'thought_level' ||
          id.contains('thought') ||
          id.contains('reason') ||
          id.contains('effort');
    },
  );

  void _syncCachedConfigDefaults(String? agentId) {
    final modelOpt = _modelOptionFor(agentId);
    _selectedModelId = (modelOpt != null && modelOpt.options.isNotEmpty)
        ? (modelOpt.currentValue.isNotEmpty
              ? modelOpt.currentValue
              : modelOpt.options.first.value)
        : null;
    final thoughtOpt = _thoughtOptionFor(agentId);
    _selectedThoughtLevel =
        (thoughtOpt != null && thoughtOpt.options.isNotEmpty)
        ? (thoughtOpt.currentValue.isNotEmpty
              ? thoughtOpt.currentValue
              : thoughtOpt.options.first.value)
        : null;
  }

  _WorkspaceOption? get _selectedWorkspace {
    final key = _selectedWorkspaceKey;
    if (key == null) return null;
    for (final opt in _workspaceOptions) {
      if (opt.key == key) return opt;
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    final workspace = _selectedWorkspace;
    try {
      final created = await widget.controller.createRemoteSession(
        nodeId: widget.node.nodeId,
        agentId: _selectedAgentId,
        projectId: workspace?.projectId,
        workspacePath: workspace?.workspacePath,
        modelId: _selectedModelId,
        thoughtLevel: _selectedThoughtLevel,
        bypassPermissions: _bypassPermissions,
      );
      if (mounted) {
        Navigator.of(context).pop(created);
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _submitError = err.toString();
        });
      }
    }
  }

  InputDecoration _fieldDecoration(PolyglotColors colors, {String? hint}) =>
      InputDecoration(
        hintText: hint,
        hintStyle: PolyglotTypography.body(colors.textMuted, size: 13.5),
        filled: true,
        fillColor: colors.bgSubtle,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: colors.accentPrimary),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final modelOpt = _modelOptionFor(_selectedAgentId);
    final thoughtOpt = _thoughtOptionFor(_selectedAgentId);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, 10, 18, 22 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AerospaceSheetHandle(),
            Text(
              'New Session on ${widget.node.name}',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
            const SizedBox(height: 16),
            if (_agents.isNotEmpty) ...[
              Text(
                'Provider',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final agent in _agents)
                    AerospacePillOption(
                      label: agent.name,
                      selected: _selectedAgentId == agent.id,
                      onTap: () => setState(() {
                        _selectedAgentId = agent.id;
                        _syncCachedConfigDefaults(agent.id);
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (modelOpt != null && modelOpt.options.isNotEmpty) ...[
              Text(
                modelOpt.name.isNotEmpty ? modelOpt.name : 'Model',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final choice in modelOpt.options)
                    AerospacePillOption(
                      key: ValueKey<String>(
                        'create-session-model-${choice.value}',
                      ),
                      label: choice.name,
                      selected: _selectedModelId == choice.value,
                      onTap: () =>
                          setState(() => _selectedModelId = choice.value),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (thoughtOpt != null && thoughtOpt.options.isNotEmpty) ...[
              Text(
                thoughtOpt.name.isNotEmpty ? thoughtOpt.name : 'Reasoning',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final choice in thoughtOpt.options)
                    AerospacePillOption(
                      key: ValueKey<String>(
                        'create-session-thought-${choice.value}',
                      ),
                      label: choice.name,
                      selected: _selectedThoughtLevel == choice.value,
                      onTap: () =>
                          setState(() => _selectedThoughtLevel = choice.value),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            Text(
              'Permission Mode',
              style: PolyglotTypography.uiLabel(colors.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AerospacePillOption(
                  key: const ValueKey<String>('create-session-perm-ask'),
                  label: 'Ask Permissions',
                  selected: !_bypassPermissions,
                  onTap: () => setState(() => _bypassPermissions = false),
                ),
                AerospacePillOption(
                  key: const ValueKey<String>('create-session-perm-bypass'),
                  label: '⚡ Bypass Permissions',
                  selected: _bypassPermissions,
                  onTap: () => setState(() => _bypassPermissions = true),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Switch model, reasoning effort, or permission mode anytime above the chat input.',
              style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
            ),
            const SizedBox(height: 16),
            if (_workspaceOptions.isNotEmpty) ...[
              Text(
                'Workspace',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: const ValueKey<String>('create-session-workspace-field'),
                initialValue: _selectedWorkspaceKey,
                dropdownColor: colors.bgElevated,
                decoration: _fieldDecoration(colors),
                items: [
                  for (final opt in _workspaceOptions)
                    DropdownMenuItem<String>(
                      value: opt.key,
                      child: Text(
                        opt.label,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          colors.textPrimary,
                          size: 13.5,
                        ),
                      ),
                    ),
                ],
                onChanged: (val) =>
                    setState(() => _selectedWorkspaceKey = val),
              ),
              const SizedBox(height: 16),
            ],
            if (_submitError != null) ...[
              const SizedBox(height: 6),
              Text(
                _submitError!,
                style: PolyglotTypography.uiLabel(
                  colors.statusDanger,
                  size: 12,
                ),
              ),
            ],
            const SizedBox(height: 4),
            FilledButton(
              onPressed: _submitting ? null : _submit,
              style: FilledButton.styleFrom(
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _submitting
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.accentOnPrimary,
                      ),
                    )
                  : const Text('Start Chat'),
            ),
          ],
        ),
      ),
    );
  }
}
