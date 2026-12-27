part of 'nodes_sessions_screen.dart';

/// Feed projection, temporal directory builders, and empty/connection states
/// for [_NodesSessionsScreenState] (Baton 2).
extension _NodesSessionsScreenFeed on _NodesSessionsScreenState {
  HomeSessionItem _projectSession(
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

    final knowledgeService = _controller.knowledgeService;
    final overlay = knowledgeService.findOverlayForSessionId(
      session.id,
      preferredNodeId: node.nodeId,
    );
    final folder =
        (overlay?.folderId != null && overlay!.folderId!.trim().isNotEmpty)
        ? knowledgeService.getFolder(overlay.folderId!)
        : null;
    final digestSummary = overlay?.digestSummary?.trim();
    final knowledgeTagLabels = (overlay?.topicTags ?? const <String>[])
        .map((id) => displayKnowledgeTagName(knowledgeService, id))
        .where((name) => name.isNotEmpty)
        .toList(growable: false);

    return HomeSessionItem(
      node: node,
      session: session,
      title: title,
      updatedAt: updatedAt,
      isLocal: isHomeLocalNode(node),
      isPinned: session.pinned,
      isActive: isActive,
      needsApproval: needsApproval,
      isError: isError,
      excerpt: _controller.latestSessionPreview(node.nodeId, session.id),
      modelLabel: modelLabel,
      workspaceLabel: workspaceLabel,
      branchLabel: branchLabel,
      knowledgeOverlay: overlay,
      digestSummary: (digestSummary != null && digestSummary.isNotEmpty)
          ? digestSummary
          : null,
      knowledgeFolderName: folder?.name,
      knowledgeTagLabels: knowledgeTagLabels,
      isKnowledgePinned: overlay?.userPinned ?? false,
    );
  }

  bool _matchesQuery(
    HomeSessionItem item,
    String queryLower, {
    required AliasResolver aliasResolver,
  }) {
    if (queryLower.isEmpty) return true;
    if (item.title.toLowerCase().contains(queryLower)) return true;
    if (item.node.name.toLowerCase().contains(queryLower)) return true;
    if ((item.excerpt ?? '').toLowerCase().contains(queryLower)) return true;
    if ((item.digestSummary ?? '').toLowerCase().contains(queryLower)) {
      return true;
    }
    if ((item.knowledgeFolderName ?? '').toLowerCase().contains(queryLower)) {
      return true;
    }
    if (item.knowledgeTagLabels.any(
      (t) => t.toLowerCase().contains(queryLower),
    )) {
      return true;
    }
    final canonicalQueryTag = aliasResolver.resolveToCanonicalTagId(queryLower);
    if (canonicalQueryTag.isNotEmpty &&
        (item.knowledgeOverlay?.topicTags.contains(canonicalQueryTag) ??
            false)) {
      return true;
    }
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

  Widget _buildPeerWorldPager(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
    required HubNodeInfo? localNode,
    required List<HomeSessionItem> aliveItems,
    required List<HomeSessionItem> editorialItems,
    required List<KnowledgeCard> knowledgeCards,
    required bool isLocalOnly,
    required HubRelayConnectionState connState,
    required bool isConnecting,
    required bool isOffline,
    required bool isConnectionError,
    required String queryLower,
    required bool hasActiveDeviceFilter,
    required bool hasActiveKnowledgeFilter,
    required int hiddenRemoteCount,
    required double topClearance,
  }) {
    final stageLock = _workspaceStage?.scrollLockedListenable;
    final pagerListenables = <Listenable>[
      _omnibarDockHeightNotifier,
      _peelLiftLockedNotifier,
      ?stageLock,
    ];

    return ListenableBuilder(
      listenable: Listenable.merge(pagerListenables),
      builder: (context, _) {
        final locked =
            (stageLock?.value ?? false) || _peelLiftLockedNotifier.value;
        final dockHeight = _omnibarDockHeightNotifier.value;
        final scrollPhysics = locked
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics();
        final pagePhysics = locked
            ? const NeverScrollableScrollPhysics()
            : const PageScrollPhysics();

        return PageView(
          key: const ValueKey<String>('home-world-pager'),
          controller: _worldPageController,
          physics: pagePhysics,
          onPageChanged: (index) {
            final nextWorld = index == 0
                ? HomeWorld.sessions
                : HomeWorld.knowledge;
            if (nextWorld != _activeWorld) {
              unawaited(HapticFeedback.selectionClick());
              _updateState(() => _activeWorld = nextWorld);
              _pulseCrownMorph();
            }
          },
          children: [
            _buildSessionsWorldPage(
              context,
              surface: surface,
              roomStyle: roomStyle,
              isRoomMode: isRoomMode,
              localNode: localNode,
              aliveItems: aliveItems,
              editorialItems: editorialItems,
              isLocalOnly: isLocalOnly,
              connState: connState,
              isConnecting: isConnecting,
              isOffline: isOffline,
              isConnectionError: isConnectionError,
              queryLower: queryLower,
              hasActiveDeviceFilter: hasActiveDeviceFilter,
              hasActiveKnowledgeFilter: hasActiveKnowledgeFilter,
              hiddenRemoteCount: hiddenRemoteCount,
              topClearance: topClearance,
              dockHeight: dockHeight,
              physics: scrollPhysics,
            ),
            _buildKnowledgeWorldPage(
              context,
              surface: surface,
              roomStyle: roomStyle,
              isRoomMode: isRoomMode,
              cards: knowledgeCards,
              hasActiveKnowledgeFilter: hasActiveKnowledgeFilter,
              topClearance: topClearance,
              dockHeight: dockHeight,
              physics: scrollPhysics,
            ),
          ],
        );
      },
    );
  }

  Widget _buildSessionsWorldPage(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
    required HubNodeInfo? localNode,
    required List<HomeSessionItem> aliveItems,
    required List<HomeSessionItem> editorialItems,
    required bool isLocalOnly,
    required HubRelayConnectionState connState,
    required bool isConnecting,
    required bool isOffline,
    required bool isConnectionError,
    required String queryLower,
    required bool hasActiveDeviceFilter,
    required bool hasActiveKnowledgeFilter,
    required int hiddenRemoteCount,
    required double topClearance,
    required double dockHeight,
    required ScrollPhysics physics,
  }) {
    final colors = context.colors;
    return RefreshIndicator(
      color: isRoomMode ? roomStyle.accentWarm : colors.accentPrimary,
      backgroundColor: surface.cardSurface,
      edgeOffset: topClearance,
      onRefresh: _handleRefresh,
      child: ListView(
        key: const ValueKey<String>('home-archipelago-list'),
        controller: _scrollController,
        physics: physics,
        padding: EdgeInsets.fromLTRB(
          16,
          topClearance,
          16,
          dockHeight + 24.0,
        ),
        children: [
          if (!isRoomMode &&
              !isLocalOnly &&
              connState != HubRelayConnectionState.connected)
            _buildConnectionBanner(context, surface),
          if (aliveItems.isEmpty && editorialItems.isEmpty)
            _buildEmptyBody(
              context,
              surface: surface,
              roomStyle: roomStyle,
              isRoomMode: isRoomMode,
              localNode: localNode,
              isConnecting: isConnecting,
              isOffline: isOffline,
              isConnectionError: isConnectionError,
              isSearching: queryLower.isNotEmpty,
              hasActiveDeviceFilter: hasActiveDeviceFilter,
              hasActiveKnowledgeFilter: hasActiveKnowledgeFilter,
              hiddenRemoteCount: hiddenRemoteCount,
            )
          else ...[
            // Alive Islands (Running / Needs-Approval / Pinned ONLY).
            for (var i = 0; i < aliveItems.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              _buildAliveRow(
                context,
                item: aliveItems[i],
                surface: surface,
                isRoomMode: isRoomMode,
              ),
            ],
            if (aliveItems.isNotEmpty && editorialItems.isNotEmpty)
              const SizedBox(height: 8),
            // Airy Editorial Temporal Directory (Today / Yesterday / Earlier).
            ..._buildTemporalDirectory(
              context,
              items: editorialItems,
              surface: surface,
              isRoomMode: isRoomMode,
            ),
            if (isRoomMode && hiddenRemoteCount > 0)
              _buildQuietRemoteCue(
                context,
                surface: surface,
                count: hiddenRemoteCount,
              ),
          ],
          if (isRoomMode && roomStyle.hasFooterDecoration)
            RoomFooterMark(roomStyle: roomStyle),
        ],
      ),
    );
  }

  Widget _buildKnowledgeWorldPage(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
    required List<KnowledgeCard> cards,
    required bool hasActiveKnowledgeFilter,
    required double topClearance,
    required double dockHeight,
    required ScrollPhysics physics,
  }) {
    final colors = context.colors;
    return RefreshIndicator(
      color: isRoomMode ? roomStyle.accentWarm : colors.accentPrimary,
      backgroundColor: surface.cardSurface,
      edgeOffset: topClearance,
      onRefresh: () async {
        await _controller.knowledgeService.syncWithAuthority();
      },
      child: ListView(
        key: const ValueKey<String>('home-knowledge-list'),
        controller: _knowledgeScrollController,
        physics: physics,
        padding: EdgeInsets.fromLTRB(
          16,
          topClearance,
          16,
          dockHeight + 24.0,
        ),
        children: [
          if (cards.isEmpty)
            HomeKnowledgeEmptyBody(
              surface: surface,
              hasActiveFilters: hasActiveKnowledgeFilter,
              searchQuery: _searchQuery,
              onClearFilters:
                  (hasActiveKnowledgeFilter || _searchQuery.trim().isNotEmpty)
                  ? _handleClearAllHomeFilters
                  : null,
            )
          else
            for (var i = 0; i < cards.length; i++)
              _wrapPeelableHomeKnowledgeCard(
                card: cards[i],
                surface: surface,
                childBuilder: (context, canTriggerTap) =>
                    HomeEditorialKnowledgeCardRow(
                      card: cards[i],
                      knowledgeService: _controller.knowledgeService,
                      surface: surface,
                      isRoomMode: isRoomMode,
                      showDivider: i < cards.length - 1,
                      canTriggerTap: canTriggerTap,
                      onTap: () => _handleHomeInspectKnowledgeCard(cards[i].id),
                    ),
              ),
          if (isRoomMode && roomStyle.hasFooterDecoration)
            RoomFooterMark(roomStyle: roomStyle),
        ],
      ),
    );
  }

  Widget _buildAliveRow(
    BuildContext context, {
    required HomeSessionItem item,
    required PolyglotSurfaceTheme surface,
    required bool isRoomMode,
  }) {
    final canManage = _controller.canManageSession(item.node.nodeId);
    return _wrapPeelableHomeRow(
      item: item,
      surface: surface,
      canManage: canManage,
      childBuilder: (context, canTriggerTap) => HomeAliveSessionIsland(
        item: item,
        surface: surface,
        isRoomMode: isRoomMode,
        canManage: canManage && _workspaceStage == null,
        canTriggerTap: canTriggerTap,
        onTap: () => _openSession(context, item.node.nodeId, item.session.id),
        onLongPress: _workspaceStage == null
            ? () => _showSessionActions(context, item)
            : null,
        onSemanticLongPress: canManage
            ? () => _showSessionActions(context, item)
            : null,
      ),
    );
  }

  List<Widget> _buildTemporalDirectory(
    BuildContext context, {
    required List<HomeSessionItem> items,
    required PolyglotSurfaceTheme surface,
    required bool isRoomMode,
  }) {
    if (items.isEmpty) return const <Widget>[];
    final now = DateTime.now();
    final grouped = <HomeTemporalBucket, List<HomeSessionItem>>{};
    for (final item in items) {
      final bucket = classifyHomeTemporalBucket(item.updatedAt, now: now);
      grouped.putIfAbsent(bucket, () => <HomeSessionItem>[]).add(item);
    }

    final widgets = <Widget>[];
    for (final bucket in HomeTemporalBucket.values) {
      final bucketItems = grouped[bucket];
      if (bucketItems == null || bucketItems.isEmpty) continue;
      if (widgets.isNotEmpty) {
        widgets.add(const SizedBox(height: 12));
      }
      widgets.add(
        HomeTemporalChapterHeader(bucket: bucket, surface: surface),
      );
      for (var i = 0; i < bucketItems.length; i++) {
        final item = bucketItems[i];
        final canManage = _controller.canManageSession(item.node.nodeId);
        widgets.add(
          _wrapPeelableHomeRow(
            item: item,
            surface: surface,
            canManage: canManage,
            childBuilder: (context, canTriggerTap) => HomeEditorialSessionRow(
              item: item,
              surface: surface,
              isRoomMode: isRoomMode,
              canManage: canManage && _workspaceStage == null,
              canTriggerTap: canTriggerTap,
              showDivider: i < bucketItems.length - 1,
              onTap: () =>
                  _openSession(context, item.node.nodeId, item.session.id),
              onLongPress: _workspaceStage == null
                  ? () => _showSessionActions(context, item)
                  : null,
              onSemanticLongPress: canManage
                  ? () => _showSessionActions(context, item)
                  : null,
            ),
          ),
        );
      }
    }
    return widgets;
  }

  Widget _buildQuietRemoteCue(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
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
            onTap: () =>
                unawaited(_controller.setUiMode(PdaSettings.uiModeStudio)),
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
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          surface.inkMuted,
                          size: 12,
                        ),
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
    final palette = SkyIslandPalette.of(context);
    final error = _controller.connectionError;
    final isError = _controller.connectionState == HubRelayConnectionState.error;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SkyIslandSurface(
        altitude: SkyIslandAltitude.anchoredChrome,
        radius: SkyIslandTokens.radiusPocket,
        baseColor: palette.surfaceBase,
        accentColor: isError ? colors.statusDanger : palette.hairline,
        rimStrength: isError
            ? SkyIslandTokens.rimStrengthActive
            : SkyIslandTokens.rimStrengthResting,
        opacity: SkyIslandTokens.surfaceOpacityResting,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
        ),
      ),
    );
  }

  Widget _buildEmptyBody(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
    required HubNodeInfo? localNode,
    required bool isConnecting,
    required bool isOffline,
    required bool isConnectionError,
    required bool isSearching,
    required bool hasActiveDeviceFilter,
    required bool hasActiveKnowledgeFilter,
    required int hiddenRemoteCount,
  }) {
    final colors = context.colors;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;

    if (hasActiveKnowledgeFilter) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
        child: Column(
          children: [
            Icon(Icons.folder_open_rounded, size: 34, color: surface.inkMuted),
            const SizedBox(height: 10),
            Text(
              'No conversations match this filter',
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                surface.inkPrimary,
                size: 15,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              key: const ValueKey<String>('home-empty-clear-knowledge-filter'),
              onPressed: () => _updateState(
                () => _knowledgeFilter = KnowledgeHomeFilterState(
                  viewMode: _knowledgeFilter.viewMode,
                ),
              ),
              child: const Text('Show all sessions'),
            ),
          ],
        ),
      );
    }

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
              onPressed: _exitSearchMode,
              child: const Text('Clear search'),
            ),
          ],
        ),
      );
    }

    if (hasActiveDeviceFilter) {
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
              onPressed: () =>
                  _updateState(
                    () => _selectedDeviceFilter = kHomeDeviceFilterAll,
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
          ],
        ),
      );
    }

    if (isOffline) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 56),
        child: Column(
          children: [
            Text(
              isConnectionError ? 'Connection lost' : 'Offline',
              textAlign: TextAlign.center,
              style: PolyglotTypography.heading(surface.inkPrimary, size: 18),
            ),
            const SizedBox(height: 8),
            Text(
              'Pull down to reconnect or open Pairing from the top crown.',
              textAlign: TextAlign.center,
              style: PolyglotTypography.body(surface.inkSecondary, size: 13.5),
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              key: const ValueKey<String>('home-reconnect-button'),
              onPressed: () => unawaited(_controller.connect()),
              child: const Text('Reconnect'),
            ),
          ],
        ),
      );
    }

    final needsProviderSetup =
        localNode != null && localNode.agents.isEmpty && hiddenRemoteCount == 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 56),
      child: Column(
        children: [
          Text(
            needsProviderSetup
                ? 'Connect a provider to start'
                : roomStyle.text('home.empty_title', fallback: 'No chats yet'),
            textAlign: TextAlign.center,
            style: PolyglotTypography.heading(surface.inkPrimary, size: 18),
          ),
          const SizedBox(height: 8),
          Text(
            needsProviderSetup
                ? 'Add a local provider key to chat directly on your phone.'
                : 'Type below to begin a new conversation.',
            textAlign: TextAlign.center,
            style: PolyglotTypography.body(surface.inkSecondary, size: 13.5),
          ),
          if (needsProviderSetup) ...[
            const SizedBox(height: 14),
            OutlinedButton(
              key: const ValueKey<String>('home-empty-setup-providers'),
              onPressed: () => showLocalProvidersSheet(context, _controller),
              child: const Text('Set up providers'),
            ),
          ],
          if (isRoomMode && hiddenRemoteCount > 0)
            _buildQuietRemoteCue(
              context,
              surface: surface,
              count: hiddenRemoteCount,
            ),
        ],
      ),
    );
  }
}
