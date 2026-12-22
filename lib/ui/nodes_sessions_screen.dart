import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/local_acpd_service.dart';
import '../state/pda_controller.dart';
import 'chat_screen.dart';
import 'project_folder_groups.dart';
import 'sheets/local_providers_sheet.dart';
import 'sheets/settings_sheet.dart';
import 'terminal_screen.dart';
import 'widgets/create_session_sheet.dart';
import 'widgets/home_session_widgets.dart';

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

  /// Node IDs whose "Empty workspaces" footer is currently expanded.
  final Set<String> _expandedEmptyFolderNodes = <String>{};

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  PdaController get _controller => widget.controller;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _folderStateKey(String nodeId, String folderId) =>
      '$nodeId::$folderId';

  bool _isFolderExpanded(String nodeId, NodeProjectFolderGroup folder) {
    if (_searchQuery.trim().isNotEmpty) return true;
    final key = _folderStateKey(nodeId, folder.id);
    return _folderExpandedOverrides[key] ?? folder.sessions.isNotEmpty;
  }

  bool _sessionMatchesQuery(
    HubNodeInfo node,
    NodeProjectFolderGroup folder,
    HubRemoteSession session,
    String queryLower,
  ) {
    final mirror = _controller.mirrorFor(node.nodeId, session.id);
    final title = (mirror?.header?.title ?? session.title).toLowerCase();
    if (title.contains(queryLower)) return true;
    if (folder.displayName.toLowerCase().contains(queryLower)) return true;
    if (session.workspacePath.toLowerCase().contains(queryLower)) return true;
    if (session.agentId.toLowerCase().contains(queryLower)) return true;
    final model =
        (mirror?.header?.currentModelLabel ?? session.currentModelLabel ?? '')
            .toLowerCase();
    if (model.contains(queryLower)) return true;
    final branch = (session.worktreeBranch ?? '').toLowerCase();
    if (branch.contains(queryLower)) return true;
    return false;
  }

  List<NodeProjectFolderGroup> _filterFoldersForQuery(
    HubNodeInfo node,
    List<NodeProjectFolderGroup> folders,
    String queryLower,
  ) {
    if (queryLower.isEmpty) return folders;
    final out = <NodeProjectFolderGroup>[];
    for (final folder in folders) {
      final matched = folder.sessions
          .where((s) => _sessionMatchesQuery(node, folder, s, queryLower))
          .toList(growable: false);
      if (matched.isNotEmpty) {
        out.add(
          NodeProjectFolderGroup(
            id: folder.id,
            displayName: folder.displayName,
            sessions: matched,
            project: folder.project,
            workspacePath: folder.workspacePath,
            isGeneral: folder.isGeneral,
            pinned: folder.pinned,
          ),
        );
      }
    }
    return out;
  }

  HubNodeInfo? _defaultNewChatNode(List<HubNodeInfo> nodes) {
    HubNodeInfo? firstOnline;
    for (final node in nodes) {
      if (!node.online) continue;
      firstOnline ??= node;
      final isLocal =
          node.kind.toLowerCase() == 'local' ||
          node.nodeId == kLocalPhoneNodeId;
      if (isLocal && node.agents.isNotEmpty) return node;
    }
    for (final node in nodes) {
      if (node.online && node.agents.isNotEmpty) return node;
    }
    return firstOnline;
  }

  void _handleNewChatFab(BuildContext context, List<HubNodeInfo> nodes) {
    final target = _defaultNewChatNode(nodes);
    if (target == null) return;
    final isLocal =
        target.kind.toLowerCase() == 'local' ||
        target.nodeId == kLocalPhoneNodeId;
    if (isLocal && target.agents.isEmpty) {
      showLocalProvidersSheet(context, _controller);
      return;
    }
    unawaited(_showCreateSessionSheet(context, target));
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

    final queryLower = _searchQuery.trim().toLowerCase();
    final isSearching = queryLower.isNotEmpty;
    final filteredNodeEntries =
        <({HubNodeInfo node, List<NodeProjectFolderGroup> folders})>[
          for (final node in nodes)
            () {
              final all = groupNodeSessionsIntoFolders(node);
              final filtered = _filterFoldersForQuery(node, all, queryLower);
              return (node: node, folders: filtered);
            }(),
        ];
    final visibleEntries = isSearching
        ? filteredNodeEntries
              .where((e) => e.folders.isNotEmpty)
              .toList(growable: false)
        : filteredNodeEntries;
    final fabTarget = _defaultNewChatNode(nodes);

    return Scaffold(
      backgroundColor: colors.bgCanvas,
      appBar: AppBar(
        backgroundColor: colors.bgCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 16,
        title: Semantics(
          header: true,
          child: Column(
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
                    '$statusLabel · ${nodes.length} device${nodes.length == 1 ? '' : 's'}',
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10.5,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          Semantics(
            button: true,
            label: 'Refresh nodes',
            child: IconButton(
              tooltip: 'Refresh nodes',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(
                Icons.refresh_rounded,
                size: 20,
                color: colors.textSecondary,
              ),
              onPressed: () => unawaited(_controller.refreshNodes()),
            ),
          ),
          Semantics(
            button: true,
            label: 'Settings',
            child: IconButton(
              key: const ValueKey<String>('home-settings-button'),
              tooltip: 'Settings',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(
                Icons.settings_outlined,
                size: 20,
                color: colors.textSecondary,
              ),
              onPressed: () => _showSettingsSheet(context),
            ),
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, thickness: 1, color: colors.borderSubtle),
        ),
      ),
      floatingActionButton: fabTarget == null
          ? null
          : Semantics(
              button: true,
              label: 'New Chat',
              child: FloatingActionButton.extended(
                key: const ValueKey<String>('home-new-chat-fab'),
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
                elevation: 2,
                onPressed: () => _handleNewChatFab(context, nodes),
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('New Chat'),
              ),
            ),
      body: Column(
        children: [
          if (!isLocalOnly && state != HubRelayConnectionState.connected)
            _buildConnectionBanner(context),
          if (nodes.isNotEmpty || isSearching)
            HomeSearchBar(
              controller: _searchController,
              query: _searchQuery,
              onChanged: (value) => setState(() => _searchQuery = value),
              onClear: () {
                _searchController.clear();
                setState(() => _searchQuery = '');
              },
            ),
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
                  : visibleEntries.isEmpty
                  ? _buildNoSearchMatches(context)
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 88),
                      itemCount: visibleEntries.length,
                      itemBuilder: (context, index) => _buildNodeSection(
                        context,
                        visibleEntries[index].node,
                        folders: visibleEntries[index].folders,
                        isSearching: isSearching,
                      ),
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

  Widget _buildNoSearchMatches(BuildContext context) {
    final colors = context.colors;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 56),
      children: [
        Icon(Icons.search_off_rounded, size: 40, color: colors.textMuted),
        const SizedBox(height: 12),
        Text(
          'No chats match "${_searchQuery.trim()}"',
          textAlign: TextAlign.center,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 15,
            weight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: OutlinedButton(
            onPressed: () {
              _searchController.clear();
              setState(() => _searchQuery = '');
            },
            child: const Text('Clear search'),
          ),
        ),
      ],
    );
  }

  Widget _buildNodeSection(
    BuildContext context,
    HubNodeInfo node, {
    required List<NodeProjectFolderGroup> folders,
    required bool isSearching,
  }) {
    final colors = context.colors;
    final kindLower = node.kind.toLowerCase();
    final isCloud = kindLower == 'cloud';
    final isLocal = kindLower == 'local' || node.nodeId == kLocalPhoneNodeId;
    final nodeSubtitle = isLocal
        ? (node.online ? 'On this phone · Online' : 'On this phone · Offline')
        : '${isCloud ? 'Cloud' : 'Desktop'} · ${node.online ? 'Online' : 'Offline'}';

    final nonEmptyFolders = folders
        .where((f) => f.sessions.isNotEmpty)
        .toList(growable: false);
    final emptyFolders = isSearching
        ? const <NodeProjectFolderGroup>[]
        : folders.where((f) => f.sessions.isEmpty).toList(growable: false);
    final folderLimit = _visibleFolderLimit(node.nodeId);
    final visibleFolders = (!isSearching && nonEmptyFolders.length > folderLimit)
        ? nonEmptyFolders.sublist(0, folderLimit)
        : nonEmptyFolders;
    final hiddenFoldersCount = nonEmptyFolders.length - visibleFolders.length;
    final emptyExpanded = _expandedEmptyFolderNodes.contains(node.nodeId);

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            label: '${node.name}, $nodeSubtitle',
            child: Padding(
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
                          nodeSubtitle,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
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
                    Semantics(
                      button: true,
                      label: 'Linux Terminal',
                      child: Material(
                        color: _controller.localLinuxContainerStatus.isReady
                            ? colors.bgAccentSubtle
                            : colors.bgSubtle,
                        borderRadius: BorderRadius.circular(8),
                        child: Tooltip(
                          message: 'Linux Terminal',
                          child: InkWell(
                            key: const ValueKey<String>(
                              'local-terminal-button',
                            ),
                            borderRadius: BorderRadius.circular(8),
                            splashColor: colors.accentPrimary.withValues(
                              alpha: 0.12,
                            ),
                            onTap: () => unawaited(
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      TerminalScreen(controller: _controller),
                                ),
                              ),
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 36,
                              ),
                              child: Container(
                                alignment: Alignment.center,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: _controller
                                            .localLinuxContainerStatus
                                            .isReady
                                        ? colors.accentPrimary.withValues(
                                            alpha: 0.5,
                                          )
                                        : colors.borderStrong,
                                  ),
                                ),
                                child: Icon(
                                  Icons.terminal_rounded,
                                  size: 15,
                                  color: _controller
                                          .localLinuxContainerStatus
                                          .isReady
                                      ? colors.accentPrimary
                                      : colors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Semantics(
                      button: true,
                      label: 'Manage Local Providers',
                      child: Material(
                        color: colors.bgSubtle,
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          key: const ValueKey<String>('local-providers-button'),
                          borderRadius: BorderRadius.circular(8),
                          splashColor: colors.accentPrimary.withValues(
                            alpha: 0.12,
                          ),
                          onTap: () =>
                              showLocalProvidersSheet(context, _controller),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 36),
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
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
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (!isLocal || node.agents.isNotEmpty)
                    Semantics(
                      button: true,
                      label: 'New session on ${node.name}',
                      child: Material(
                        color: colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          splashColor: colors.accentPrimary.withValues(
                            alpha: 0.14,
                          ),
                          highlightColor: colors.accentPrimary.withValues(
                            alpha: 0.08,
                          ),
                          onTap: node.online
                              ? () => _showCreateSessionSheet(context, node)
                              : null,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 36),
                            child: Container(
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: colors.accentPrimary.withValues(
                                    alpha: 0.45,
                                  ),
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
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (nonEmptyFolders.isEmpty && emptyFolders.isEmpty)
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
                      'No active sessions on this device. Tap + New to start one.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12.5,
                      ),
                    ),
            )
          else ...[
            for (final folder in visibleFolders)
              _buildProjectFolderCard(context, node, folder),
            if (!isSearching &&
                (hiddenFoldersCount > 0 ||
                    (nonEmptyFolders.length > kDefaultVisibleFoldersPerNode &&
                        folderLimit > kDefaultVisibleFoldersPerNode)))
              _buildNodeFoldersPaginationBar(
                context,
                nodeId: node.nodeId,
                hiddenCount: hiddenFoldersCount,
                canCollapse: folderLimit > kDefaultVisibleFoldersPerNode,
              ),
            if (emptyFolders.isNotEmpty) ...[
              EmptyWorkspacesFooter(
                nodeId: node.nodeId,
                count: emptyFolders.length,
                expanded: emptyExpanded,
                onToggle: () {
                  setState(() {
                    if (emptyExpanded) {
                      _expandedEmptyFolderNodes.remove(node.nodeId);
                    } else {
                      _expandedEmptyFolderNodes.add(node.nodeId);
                    }
                  });
                },
              ),
              if (emptyExpanded)
                for (final folder in emptyFolders)
                  _buildProjectFolderCard(context, node, folder),
            ],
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
            'Ready on this phone. Tap Providers to set up a local assistant or start a new chat.',
            style: PolyglotTypography.uiLabel(colors.textSecondary, size: 12.5),
          ),
        ),
      ],
    );
  }

  void _showSettingsSheet(BuildContext context) =>
      showPdaSettingsSheet(context, _controller);
}
