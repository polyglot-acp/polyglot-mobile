import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/local_acpd_service.dart';
import '../state/pda_controller.dart';
import '../state/pda_settings_store.dart';
import 'chat_screen.dart';
import 'project_folder_groups.dart';
import 'sheets/local_providers_sheet.dart';
import 'sheets/settings_sheet.dart';
import 'terminal_screen.dart';
import 'widgets/create_session_sheet.dart';
import 'widgets/home_session_widgets.dart';
import 'widgets/living_room_home.dart';
import 'widgets/room_style.dart';

part 'nodes_sessions_screen_folders.dart';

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
  late Listenable _homeListenable;

  PdaController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _homeListenable = Listenable.merge(<Listenable>[
      widget.controller.nodesListenable,
      widget.controller.settingsListenable,
    ]);
  }

  @override
  void didUpdateWidget(covariant NodesSessionsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _homeListenable = Listenable.merge(<Listenable>[
        widget.controller.nodesListenable,
        widget.controller.settingsListenable,
      ]);
    }
  }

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

  Future<void> _handleRefresh() async {
    if (!_controller.isPaired) {
      await _controller.refreshNodes();
    } else if (!_controller.isConnected) {
      await _controller.connect();
    } else {
      await _controller.refreshNodes();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _homeListenable,
      builder: (context, _) {
        final roomStyle = RoomStyle.fromPack(
          _controller.roomPack,
          brightness: Theme.of(context).brightness,
        );
        final isLivingRoom = _controller.homeMode == PdaSettings.uiModeRoom;
        final nodes = _controller.nodes;
        final fabTarget = _defaultNewChatNode(nodes);
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        return AnimatedSwitcher(
          duration: disableAnimations
              ? Duration.zero
              : roomStyle.transitionDuration,
          switchInCurve: Curves.easeOutQuart,
          switchOutCurve: Curves.easeOutQuart,
          child: isLivingRoom
              ? LivingRoomHome(
                  key: const ValueKey<String>('home-face-room'),
                  controller: _controller,
                  roomStyle: roomStyle,
                  onToggleStudio: () => unawaited(
                    _controller.setHomeMode(PdaSettings.uiModeStudio),
                  ),
                  onOpenSettings: () => _showSettingsSheet(context),
                  onOpenSession: (nodeId, sessionId) =>
                      _openSession(context, nodeId, sessionId),
                  onNewChat: fabTarget == null
                      ? null
                      : () => _handleNewChatFab(context, nodes),
                  onRefresh: _handleRefresh,
                  onOpenProviders: () =>
                      showLocalProvidersSheet(context, _controller),
                )
              : KeyedSubtree(
                  key: const ValueKey<String>('home-face-studio'),
                  child: _buildStudioScaffold(context, roomStyle),
                ),
        );
      },
    );
  }

  Widget _buildStudioScaffold(BuildContext context, RoomStyle roomStyle) {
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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
                  Flexible(
                    child: Text(
                      '$statusLabel · ${nodes.length} device${nodes.length == 1 ? '' : 's'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10.5,
                      ),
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
          RoomStudioModeToggle(
            key: const ValueKey<String>('home-ui-mode-toggle'),
            isRoomMode: false,
            roomStyle: roomStyle,
            onToggle: () => unawaited(
              _controller.setHomeMode(PdaSettings.uiModeRoom),
            ),
          ),
          const SizedBox(width: 8),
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
              onRefresh: _handleRefresh,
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

}
