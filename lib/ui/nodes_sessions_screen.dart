import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/local_acpd_service.dart';
import '../state/pda_controller.dart';
import '../state/pda_session_mirror.dart';
import '../state/pda_settings_store.dart';
import 'chat_screen.dart';
import 'project_folder_groups.dart';
import 'sheets/local_providers_sheet.dart';
import 'sheets/settings_sheet.dart';
import 'widgets/aerospace_controls.dart';
import 'widgets/archipelago_home_widgets.dart';
import 'widgets/create_session_sheet.dart';
import 'widgets/floating_island.dart';
import 'widgets/liquid_spring_physics.dart';
import 'widgets/polyglot_surface_theme.dart';
import 'widgets/room_style.dart';
import 'widgets/session_action_dialogs.dart';

/// Unified Archipelago Home screen merging Room and Studio into ONE `Scaffold`,
/// ONE `ScrollController`, and ONE canonical session stream (`Room ⊆ Studio`).
///
/// - **Tier 1 (Micro Chrome Orbs):** Soft top darkroom gradient scrim, floating
///   title pill with unclipped top-level pull-down lamp cord switch, independent
///   `[⚙]` Settings and `[+]` Compose orbs (zero overlapping bottom-right FAB),
///   plus staggered Studio Search & Node Filter Chip islands via [IslandReveal].
/// - **Tier 2 (Focal Anchor):** Single elevated [ArchipelagoHeroIsland] at the
///   top of the stream with a `3px` left prism/accent spine and cached excerpt.
/// - **Tier 3 (Open Darkroom Sky):** Frameless editorial rows grouped under
///   `Today` / `Yesterday` / `Earlier` temporal chapters with ultra-faint
///   hairline dividers.
final class NodesSessionsScreen extends StatefulWidget {
  const NodesSessionsScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<NodesSessionsScreen> createState() => _NodesSessionsScreenState();
}

final class _NodesSessionsScreenState extends State<NodesSessionsScreen> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final LiquidPullOverlayController _pullOverlayController =
      LiquidPullOverlayController();
  final GlobalKey _stackKey = GlobalKey();

  String _searchQuery = '';
  String _selectedNodeFilter = ArchipelagoFilterChipStrip.filterAll;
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
    _scrollController.dispose();
    _searchController.dispose();
    _pullOverlayController.dispose();
    super.dispose();
  }

  static bool _isLocalNode(HubNodeInfo node) =>
      node.kind.trim().toLowerCase() == 'local' ||
      node.nodeId.trim() == kLocalPhoneNodeId;

  ArchipelagoSessionItem _projectSession(
    HubNodeInfo node,
    HubRemoteSession session,
  ) {
    final mirror = _controller.mirrorFor(node.nodeId, session.id);
    final resolved = _controller.resolveRunStatus(node.nodeId, session.id);
    final liveHeader = mirror?.header;

    final liveTitle = liveHeader?.title.trim();
    final title = (liveTitle != null && liveTitle.isNotEmpty)
        ? liveTitle
        : (session.title.trim().isEmpty
              ? 'Untitled conversation'
              : session.title.trim());

    final liveUpdatedAt = liveHeader?.updatedAt;
    final updatedAt =
        (liveUpdatedAt != null &&
            (session.updatedAt == null ||
                liveUpdatedAt.isAfter(session.updatedAt!)))
        ? liveUpdatedAt
        : session.updatedAt;

    final needsApproval =
        isSessionNeedsAction(session) ||
        (mirror != null && mirror.pendingApprovals.isNotEmpty) ||
        resolved.phase == PdaRunPhase.needsApproval;
    final isActive =
        !needsApproval && (isSessionRunning(session) || resolved.isActive);
    final isError =
        resolved.phase == PdaRunPhase.error || session.status == 'error';

    final liveModel = liveHeader?.currentModelLabel?.trim();
    final modelLabel = (liveModel != null && liveModel.isNotEmpty)
        ? liveModel
        : (session.currentModelLabel?.trim().isNotEmpty ?? false)
        ? session.currentModelLabel!.trim()
        : (session.agentId.trim().isNotEmpty ? session.agentId.trim() : null);

    final rawWorkspace = formatCrossPlatformWorkspaceName(
      session.workspacePath,
    );
    final workspaceLabel =
        rawWorkspace.isNotEmpty && rawWorkspace != 'Scratch'
        ? rawWorkspace
        : null;
    final branch = session.worktreeBranch?.trim();
    final branchLabel = (branch != null && branch.isNotEmpty) ? branch : null;

    return ArchipelagoSessionItem(
      node: node,
      session: session,
      title: title,
      updatedAt: updatedAt,
      isLocal: _isLocalNode(node),
      isPinned: session.pinned,
      isActive: isActive,
      needsApproval: needsApproval,
      isError: isError,
      excerpt: _controller.latestSessionPreview(node.nodeId, session.id),
      modelLabel: modelLabel,
      workspaceLabel: workspaceLabel,
      branchLabel: branchLabel,
    );
  }

  static int _compareItems(ArchipelagoSessionItem a, ArchipelagoSessionItem b) {
    if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
    final aTime = a.updatedAt?.millisecondsSinceEpoch ?? -1;
    final bTime = b.updatedAt?.millisecondsSinceEpoch ?? -1;
    if (aTime != bTime) return bTime.compareTo(aTime);
    if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }

  bool _matchesQuery(ArchipelagoSessionItem item, String queryLower) {
    if (queryLower.isEmpty) return true;
    if (item.title.toLowerCase().contains(queryLower)) return true;
    if (item.node.name.toLowerCase().contains(queryLower)) return true;
    if ((item.excerpt ?? '').toLowerCase().contains(queryLower)) return true;
    if ((item.modelLabel ?? '').toLowerCase().contains(queryLower)) return true;
    if ((item.workspaceLabel ?? '').toLowerCase().contains(queryLower)) {
      return true;
    }
    if ((item.branchLabel ?? '').toLowerCase().contains(queryLower)) {
      return true;
    }
    if (item.session.workspacePath.toLowerCase().contains(queryLower)) {
      return true;
    }
    if (item.session.agentId.toLowerCase().contains(queryLower)) return true;
    return false;
  }

  HubNodeInfo? _defaultNewChatNode(
    List<HubNodeInfo> nodes, {
    required bool isRoomMode,
  }) {
    if (!isRoomMode &&
        _selectedNodeFilter != ArchipelagoFilterChipStrip.filterAll) {
      for (final node in nodes) {
        if (node.nodeId == _selectedNodeFilter && node.online) {
          return node;
        }
      }
    }
    HubNodeInfo? firstOnline;
    for (final node in nodes) {
      if (!node.online) continue;
      firstOnline ??= node;
      if (_isLocalNode(node) && node.agents.isNotEmpty) return node;
    }
    for (final node in nodes) {
      if (node.online && node.agents.isNotEmpty) return node;
    }
    return firstOnline;
  }

  void _handleNewChat(
    BuildContext context,
    List<HubNodeInfo> nodes, {
    required bool isRoomMode,
  }) {
    final target = _defaultNewChatNode(nodes, isRoomMode: isRoomMode);
    if (target == null) return;
    if (_isLocalNode(target) && target.agents.isEmpty) {
      showLocalProvidersSheet(context, _controller);
      return;
    }
    unawaited(_showCreateSessionSheet(context, target));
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
    HubNodeInfo node,
  ) async {
    final created = await showCreateSessionSheet(
      context,
      controller: _controller,
      node: node,
    );
    if (created != null && context.mounted) {
      _openSession(context, node.nodeId, created.id);
    }
  }

  void _showSessionActions(BuildContext context, ArchipelagoSessionItem item) {
    unawaited(
      showHomeSessionActionsSheet(
        context,
        controller: _controller,
        node: item.node,
        session: item.session,
        currentTitle: item.title,
      ),
    );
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
        final colors = context.colors;
        final roomStyle = RoomStyle.fromPack(
          _controller.roomPack,
          brightness: Theme.of(context).brightness,
        );
        final isRoomMode = _controller.isRoomMode;
        final surface = context.surfaceThemeFor(
          isRoomMode: isRoomMode,
          roomStyle: roomStyle,
        );
        final nodes = _controller.nodes;
        final connState = _controller.connectionState;
        final isLocalOnly = !_controller.isPaired && _controller.localOnlyMode;

        // Canonical session projection (ONE stream; Room ⊆ Studio).
        HubNodeInfo? localNode;
        final canonicalItems = <ArchipelagoSessionItem>[];
        for (final node in nodes) {
          if (_isLocalNode(node)) localNode = node;
          for (final session in node.sessions) {
            canonicalItems.add(_projectSession(node, session));
          }
        }
        canonicalItems.sort(_compareItems);

        // Validate active Studio filter against current node inventory.
        final effectiveNodeFilter =
            (_selectedNodeFilter == ArchipelagoFilterChipStrip.filterAll ||
                nodes.any((n) => n.nodeId == _selectedNodeFilter))
            ? _selectedNodeFilter
            : ArchipelagoFilterChipStrip.filterAll;
        final queryLower = isRoomMode ? '' : _searchQuery.trim().toLowerCase();

        // Project Room ⊆ Studio cleanly from the exact same canonical list.
        final visibleItems = isRoomMode
            ? canonicalItems
                  .where((item) => item.isLocal || item.isPinned)
                  .toList(growable: false)
            : canonicalItems
                  .where((item) {
                    if (effectiveNodeFilter !=
                            ArchipelagoFilterChipStrip.filterAll &&
                        item.node.nodeId != effectiveNodeFilter) {
                      return false;
                    }
                    return _matchesQuery(item, queryLower);
                  })
                  .toList(growable: false);

        final hiddenRemoteCount = isRoomMode
            ? canonicalItems.length - visibleItems.length
            : 0;

        final anyActive = canonicalItems.any(
          (i) => i.isActive || i.needsApproval,
        );
        final isConnecting =
            !isLocalOnly && connState == HubRelayConnectionState.connecting;
        final isConnectionError =
            !isLocalOnly && connState == HubRelayConnectionState.error;
        final isOffline =
            !isLocalOnly &&
            nodes.isEmpty &&
            (connState == HubRelayConnectionState.disconnected ||
                connState == HubRelayConnectionState.error);

        final statusDotColor = isRoomMode
            ? (isConnectionError
                  ? colors.statusDanger
                  : isConnecting
                  ? roomStyle.accentWarm
                  : (isOffline ||
                        (!isLocalOnly &&
                            localNode == null &&
                            connState == HubRelayConnectionState.disconnected))
                  ? roomStyle.inkMuted
                  : roomStyle.accentWarm)
            : (isLocalOnly
                  ? colors.statusOk
                  : switch (connState) {
                      HubRelayConnectionState.connected => colors.statusOk,
                      HubRelayConnectionState.connecting =>
                        colors.accentSecondary,
                      HubRelayConnectionState.error => colors.statusDanger,
                      HubRelayConnectionState.disconnected => colors.textMuted,
                    });

        final headerTitle = roomStyle.text('home.title', fallback: 'Polyglot');
        final roomDefaultSubtitle = isLocalOnly
            ? 'Ready'
            : switch (connState) {
                HubRelayConnectionState.connected =>
                  nodes.length > 1 ? '${nodes.length} devices' : 'Ready',
                HubRelayConnectionState.connecting => 'Connecting…',
                HubRelayConnectionState.error => 'Reconnecting…',
                HubRelayConnectionState.disconnected =>
                  localNode != null ? 'Ready on phone' : 'Offline',
              };
        final roomHealthy =
            isLocalOnly ||
            connState == HubRelayConnectionState.connected ||
            (localNode != null &&
                connState == HubRelayConnectionState.disconnected);
        final studioStatusLabel = isLocalOnly
            ? 'Local'
            : switch (connState) {
                HubRelayConnectionState.connected => 'Connected',
                HubRelayConnectionState.connecting => 'Connecting…',
                HubRelayConnectionState.error => 'Reconnecting',
                HubRelayConnectionState.disconnected => 'Offline',
              };
        final subtitle = isRoomMode
            ? (roomHealthy
                  ? roomStyle.text(
                      'home.subtitle',
                      fallback: roomDefaultSubtitle,
                    )
                  : roomDefaultSubtitle)
            : 'Studio · $studioStatusLabel · ${nodes.length} device${nodes.length == 1 ? '' : 's'}';

        final newTarget = _defaultNewChatNode(nodes, isRoomMode: isRoomMode);
        final newChatLabel = isRoomMode
            ? roomStyle.text('home.new_room', fallback: 'New chat')
            : 'New chat';

        final topInset = MediaQuery.paddingOf(context).top;
        final bottomInset = MediaQuery.paddingOf(context).bottom;
        final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
        final extraTextHeight = ((textScale - 1.0).clamp(0.0, 1.5)) * 26.0;
        final topClearance =
            topInset + kArchipelagoTopBarHeight + 8 + extraTextHeight;

        return Scaffold(
          key: const ValueKey<String>('home-archipelago-scaffold'),
          backgroundColor: surface.paperBackground,
          body: Stack(
            key: _stackKey,
            children: [
              RefreshIndicator(
                color: isRoomMode ? roomStyle.accentWarm : colors.accentPrimary,
                backgroundColor: surface.cardSurface,
                edgeOffset: topClearance,
                onRefresh: _handleRefresh,
                child: ListView(
                  key: const ValueKey<String>('home-archipelago-list'),
                  controller: _scrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    16,
                    topClearance,
                    16,
                    bottomInset + 36,
                  ),
                  children: [
                    // Studio staggered floating chrome (Search + Node Filters).
                    ArchipelagoSearchIsland(
                      controller: _searchController,
                      query: _searchQuery,
                      surface: surface,
                      onChanged: (value) =>
                          setState(() => _searchQuery = value),
                      onClear: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    ).withIslandReveal(
                      visible: !isRoomMode,
                      staggerOrder: 0,
                    ),
                    ArchipelagoFilterChipStrip(
                      nodes: nodes,
                      selectedFilter: effectiveNodeFilter,
                      surface: surface,
                      onSelect: (id) =>
                          setState(() => _selectedNodeFilter = id),
                    ).withIslandReveal(
                      visible: !isRoomMode && nodes.isNotEmpty,
                      staggerOrder: 1,
                    ),
                    if (!isRoomMode &&
                        !isLocalOnly &&
                        connState != HubRelayConnectionState.connected)
                      _buildConnectionBanner(context, surface),
                    if (visibleItems.isEmpty)
                      _buildEmptyBody(
                        context,
                        surface: surface,
                        roomStyle: roomStyle,
                        isRoomMode: isRoomMode,
                        localNode: localNode,
                        nodes: nodes,
                        isConnecting: isConnecting && nodes.isEmpty,
                        isOffline: isOffline,
                        isConnectionError: isConnectionError,
                        isSearching: queryLower.isNotEmpty,
                        hasActiveNodeFilter:
                            !isRoomMode &&
                            effectiveNodeFilter !=
                                ArchipelagoFilterChipStrip.filterAll,
                        hiddenRemoteCount: hiddenRemoteCount,
                        hasNewTarget: newTarget != null,
                      )
                    else ...[
                      // Tier 2: Single focal Hero Island at top of stream.
                      ArchipelagoHeroIsland(
                        item: visibleItems.first,
                        surface: surface,
                        roomStyle: roomStyle,
                        isRoomMode: isRoomMode,
                        canManage: _controller.canManageSession(
                          visibleItems.first.node.nodeId,
                        ),
                        onTap: () => _openSession(
                          context,
                          visibleItems.first.node.nodeId,
                          visibleItems.first.session.id,
                        ),
                        onLongPress: () =>
                            _showSessionActions(context, visibleItems.first),
                      ),
                      // Tier 3: Open darkroom sky temporal directory below Hero.
                      ..._buildTemporalDirectory(
                        context,
                        items: visibleItems.sublist(1),
                        surface: surface,
                        roomStyle: roomStyle,
                        isRoomMode: isRoomMode,
                      ),
                      if (isRoomMode && hiddenRemoteCount > 0)
                        _buildQuietRemoteCue(
                          context,
                          surface: surface,
                          roomStyle: roomStyle,
                          count: hiddenRemoteCount,
                        ),
                    ],
                    if (isRoomMode && roomStyle.hasFooterDecoration)
                      RoomFooterMark(roomStyle: roomStyle),
                  ],
                ),
              ),
              // Tier 1 decoupled floating top archipelago.
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: ArchipelagoTopBar(
                  surface: surface,
                  roomStyle: roomStyle,
                  isRoomMode: isRoomMode,
                  title: headerTitle,
                  subtitle: subtitle,
                  statusDotColor: statusDotColor,
                  statusPulsing: isConnecting || anyActive,
                  pullOverlayController: _pullOverlayController,
                  stackKey: _stackKey,
                  onToggleMode: () => unawaited(_controller.toggleUiMode()),
                  onOpenSettings: () =>
                      showPdaSettingsSheet(context, _controller),
                  onNewChat: newTarget == null
                      ? null
                      : () => _handleNewChat(
                          context,
                          nodes,
                          isRoomMode: isRoomMode,
                        ),
                  newChatLabel: newChatLabel,
                ),
              ),
              // Unclipped top-level teardrop lamp cord overlay.
              LiquidPullTeardropOverlay(
                controller: _pullOverlayController,
                idleColor: isRoomMode ? roomStyle.inkMuted : colors.textMuted,
                armedColor: isRoomMode
                    ? colors.accentPrimary
                    : roomStyle.accentWarm,
                beadHighlightColor: surface.paperBackground,
              ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _buildTemporalDirectory(
    BuildContext context, {
    required List<ArchipelagoSessionItem> items,
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
  }) {
    if (items.isEmpty) return const <Widget>[];
    final now = DateTime.now();
    final grouped = <ArchipelagoTemporalBucket, List<ArchipelagoSessionItem>>{};
    for (final item in items) {
      final bucket = classifyArchipelagoTemporalBucket(
        item.updatedAt,
        now: now,
      );
      grouped.putIfAbsent(bucket, () => <ArchipelagoSessionItem>[]).add(item);
    }

    final widgets = <Widget>[];
    for (final bucket in ArchipelagoTemporalBucket.values) {
      final bucketItems = grouped[bucket];
      if (bucketItems == null || bucketItems.isEmpty) continue;
      if (widgets.isNotEmpty) {
        widgets.add(const SizedBox(height: 14));
      }
      widgets.add(
        ArchipelagoTemporalHeader(bucket: bucket, surface: surface),
      );
      for (var i = 0; i < bucketItems.length; i++) {
        final item = bucketItems[i];
        widgets.add(
          ArchipelagoDirectoryRow(
            item: item,
            surface: surface,
            roomStyle: roomStyle,
            isRoomMode: isRoomMode,
            canManage: _controller.canManageSession(item.node.nodeId),
            showDivider: i < bucketItems.length - 1,
            onTap: () => _openSession(context, item.node.nodeId, item.session.id),
            onLongPress: () => _showSessionActions(context, item),
          ),
        );
      }
    }
    return widgets;
  }

  Widget _buildQuietRemoteCue(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required int count,
  }) {
    final label =
        '$count remote conversation${count == 1 ? '' : 's'} in Studio';
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Center(
        child: Semantics(
          button: true,
          label: '$label, tap to switch to Studio mode',
          child: InkWell(
            key: const ValueKey<String>('home-room-remote-cue'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => unawaited(
              _controller.setUiMode(PdaSettings.uiModeStudio),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.devices_other_rounded,
                      size: 13.5,
                      color: surface.inkMuted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: PolyglotTypography.uiLabel(
                        surface.inkMuted,
                        size: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildConnectionBanner(
    BuildContext context,
    PolyglotSurfaceTheme surface,
  ) {
    final colors = context.colors;
    final error = _controller.connectionError;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              error != null && error.isNotEmpty
                  ? error
                  : 'Waiting for Relay Hub connection…',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                surface.inkSecondary,
                size: 12,
              ),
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
      ).asFloatingIsland(
        borderRadius: BorderRadius.circular(14),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        elevation: 4.0,
        backgroundColor: surface.cardSurface,
        borderColor: _controller.connectionState == HubRelayConnectionState.error
            ? colors.statusDanger.withValues(alpha: 0.5)
            : surface.hairlineBorder,
      ),
    );
  }

  Widget _buildEmptyBody(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
    required HubNodeInfo? localNode,
    required List<HubNodeInfo> nodes,
    required bool isConnecting,
    required bool isOffline,
    required bool isConnectionError,
    required bool isSearching,
    required bool hasActiveNodeFilter,
    required int hiddenRemoteCount,
    required bool hasNewTarget,
  }) {
    final colors = context.colors;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;

    if (isSearching) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 48),
        child: Column(
          children: [
            Icon(Icons.search_off_rounded, size: 36, color: surface.inkMuted),
            const SizedBox(height: 12),
            Text(
              'No chats match "${_searchQuery.trim()}"',
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                surface.inkPrimary,
                size: 15,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () {
                _searchController.clear();
                setState(() => _searchQuery = '');
              },
              child: const Text('Clear search'),
            ),
          ],
        ),
      );
    }

    if (hasActiveNodeFilter) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 48),
        child: Column(
          children: [
            Text(
              'No conversations on this device yet',
              textAlign: TextAlign.center,
              style: PolyglotTypography.heading(surface.inkPrimary, size: 17),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => setState(
                () => _selectedNodeFilter = ArchipelagoFilterChipStrip.filterAll,
              ),
              child: const Text('Show all devices'),
            ),
          ],
        ),
      );
    }

    if (isConnecting) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 64),
        child: Column(
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.0,
                color: accent,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Connecting…',
              textAlign: TextAlign.center,
              style: PolyglotTypography.heading(surface.inkPrimary, size: 18),
            ),
            const SizedBox(height: 8),
            Text(
              'Reaching your devices quietly in the background.',
              textAlign: TextAlign.center,
              style: PolyglotTypography.body(
                surface.inkSecondary,
                size: 14,
              ).copyWith(height: 1.55),
            ),
          ],
        ),
      );
    }

    if (isOffline) {
      final connErrorText = _controller.connectionError?.trim();
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 60),
        child: Column(
          children: [
            Text(
              isConnectionError ? 'Reconnecting…' : 'Offline',
              textAlign: TextAlign.center,
              style: PolyglotTypography.heading(surface.inkPrimary, size: 19),
            ),
            const SizedBox(height: 10),
            Text(
              (connErrorText != null && connErrorText.isNotEmpty)
                  ? connErrorText
                  : 'Unable to reach your Relay Hub.',
              textAlign: TextAlign.center,
              style: PolyglotTypography.body(
                surface.inkSecondary,
                size: 14,
              ).copyWith(height: 1.55),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              key: const ValueKey<String>('home-reconnect-button'),
              style: OutlinedButton.styleFrom(
                foregroundColor: accent,
                side: BorderSide(color: accent.withValues(alpha: 0.45)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 11,
                ),
              ),
              onPressed: () => unawaited(_controller.connect()),
              child: const Text('Reconnect'),
            ),
          ],
        ),
      );
    }

    if (isRoomMode && hiddenRemoteCount > 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 60),
        child: Column(
          children: [
            Text(
              roomStyle.text('home.empty_title', fallback: 'A quiet room'),
              textAlign: TextAlign.center,
              style: PolyglotTypography.heading(surface.inkPrimary, size: 19),
            ),
            const SizedBox(height: 10),
            Text(
              'Start a local conversation with +, or switch to Studio for $hiddenRemoteCount remote conversation${hiddenRemoteCount == 1 ? '' : 's'}.',
              textAlign: TextAlign.center,
              style: PolyglotTypography.body(
                surface.inkSecondary,
                size: 14,
              ).copyWith(height: 1.55),
            ),
            const SizedBox(height: 18),
            OutlinedButton(
              key: const ValueKey<String>('home-room-open-studio-button'),
              style: OutlinedButton.styleFrom(
                foregroundColor: accent,
                side: BorderSide(color: accent.withValues(alpha: 0.45)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              onPressed: () => unawaited(
                _controller.setUiMode(PdaSettings.uiModeStudio),
              ),
              child: Text(
                'Open Studio ($hiddenRemoteCount remote)',
              ),
            ),
          ],
        ),
      );
    }

    final needsProvider = localNode != null && localNode.agents.isEmpty;
    final noOnlineDevices = !needsProvider && !hasNewTarget;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 60),
      child: Column(
        children: [
          if (!isRoomMode && nodes.isEmpty) ...[
            Icon(Icons.hub_outlined, size: 40, color: surface.inkMuted),
            const SizedBox(height: 14),
          ],
          Text(
            noOnlineDevices
                ? (isRoomMode ? 'No online devices yet' : 'No online nodes yet')
                : roomStyle.text('home.empty_title', fallback: 'A quiet room'),
            textAlign: TextAlign.center,
            style: PolyglotTypography.heading(surface.inkPrimary, size: 19),
          ),
          const SizedBox(height: 10),
          Text(
            needsProvider
                ? roomStyle.text(
                    'home.empty_setup',
                    fallback:
                        'Connect a local assistant or switch to Studio to manage devices.',
                  )
                : noOnlineDevices
                ? 'Pull down to refresh or bring a Polyglot node online on your Relay Hub.'
                : roomStyle.text(
                    'home.empty_subtitle',
                    fallback:
                        'Start a fresh conversation whenever you are ready.',
                  ),
            textAlign: TextAlign.center,
            style: PolyglotTypography.body(
              surface.inkSecondary,
              size: 14,
            ).copyWith(height: 1.55),
          ),
          if (needsProvider) ...[
            const SizedBox(height: 20),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: accent,
                side: BorderSide(color: accent.withValues(alpha: 0.45)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
              ),
              onPressed: () => showLocalProvidersSheet(context, _controller),
              child: const Text('Set up assistant'),
            ),
          ],
        ],
      ),
    );
  }
}
