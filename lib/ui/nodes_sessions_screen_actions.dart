part of 'nodes_sessions_screen.dart';

/// Omnibar create-and-send dispatch, session navigation/actions, search mode,
/// and overlay/back-navigation orchestration for [_NodesSessionsScreenState]
/// (Baton 2).
extension _NodesSessionsScreenActions on _NodesSessionsScreenState {
  int _compareHomeItems(HomeSessionItem a, HomeSessionItem b) {
    if (a.needsApproval != b.needsApproval) return a.needsApproval ? -1 : 1;
    if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
    if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
    final aTime = a.updatedAt?.millisecondsSinceEpoch ?? -1;
    final bTime = b.updatedAt?.millisecondsSinceEpoch ?? -1;
    if (aTime != bTime) return bTime.compareTo(aTime);
    if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }

  HomeOmnibarTarget? _resolveActiveTarget(List<HubNodeInfo> nodes) =>
      HomeOmnibarTarget.resolve(
        nodes: nodes,
        selected: _selectedTarget,
        preferredNodeFilter: _selectedDeviceFilter,
        preferredAgentByNode: _controller.settings.preferredAgentByNode,
      );

  void _handleSelectTarget(HomeOmnibarTarget target) {
    final previous = _selectedTarget;
    var next = target;
    if ((next.agentId == null || next.agentId!.trim().isEmpty) &&
        previous != null &&
        previous.nodeId == next.nodeId &&
        previous.agentId != null &&
        previous.agentId!.trim().isNotEmpty) {
      next = next.copyWith(
        agentId: previous.agentId,
        agentName: previous.agentName,
        showAgentInPlaceholder: previous.showAgentInPlaceholder,
      );
    }
    _updateState(() => _selectedTarget = next);
    final cleanAgentId = next.agentId?.trim();
    if (cleanAgentId != null && cleanAgentId.isNotEmpty) {
      unawaited(
        _controller.setPreferredAgentForNode(next.nodeId, cleanAgentId),
      );
    }
  }

  void _openSession(
    BuildContext context,
    String nodeId,
    String sessionId, {
    String? initialQuotedSnippet,
    String? initialAnchorEntryId,
  }) {
    final mirror = _controller.mirrorFor(nodeId, sessionId);
    final hasCachedEntries = mirror != null && mirror.entries.isNotEmpty;
    if (!hasCachedEntries) {
      _controller.subscribeSession(nodeId, sessionId);
    }
    Widget buildChat(BuildContext _) => ChatScreen(
      controller: _controller,
      nodeId: nodeId,
      sessionId: sessionId,
      initialQuotedSnippet: initialQuotedSnippet,
      initialAnchorEntryId: initialAnchorEntryId,
    );
    final PageRoute<void> route = hasCachedEntries
        ? _DeferredSubscribeMaterialPageRoute(
            builder: buildChat,
            onPushCompleted: () {
              if (mounted) {
                _controller.subscribeSession(nodeId, sessionId);
              }
            },
          )
        : MaterialPageRoute<void>(builder: buildChat);
    unawaited(Navigator.of(context).push(route));
  }

  void _showSessionActions(BuildContext context, HomeSessionItem item) {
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

  void _enterSearchMode() {
    _workspaceStage?.closeDeck();
    _targetConstellationOpenNotifier.value = false;
    _settingsOpenNotifier.value = false;
    _projectsOpenNotifier.value = false;
    _searchModeNotifier.value = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchModeNotifier.value) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _exitSearchMode() {
    _searchController.clear();
    if (_searchQuery.isNotEmpty) {
      _updateState(() => _searchQuery = '');
    }
    _searchFocusNode.unfocus();
    _searchModeNotifier.value = false;
  }

  void _handleSelectFolderFilter(String? folderId) {
    final clean = folderId?.trim();
    final nextId = (clean == null || clean.isEmpty) ? null : clean;
    if (_knowledgeFilter.selectedFolderId == nextId) return;
    _updateState(
      () => _knowledgeFilter = _knowledgeFilter.copyWith(
        selectedFolderId: nextId,
      ),
    );
    _pulseCrownMorph();
  }

  void _handleAddTagFilter(String rawTagOrId) {
    final resolved = _controller.knowledgeService.engine.aliasResolver
        .resolveToCanonicalTagId(rawTagOrId);
    final canonicalId = resolved.isNotEmpty ? resolved : rawTagOrId.trim();
    if (canonicalId.isEmpty) return;
    _updateState(
      () => _knowledgeFilter = _knowledgeFilter.withAddedTag(canonicalId),
    );
  }

  void _handleRemoveTagFilter(String tagId) {
    _updateState(
      () => _knowledgeFilter = _knowledgeFilter.withRemovedTag(tagId),
    );
  }

  void _handleClearTagFilters() {
    if (!_knowledgeFilter.hasTagFilter) return;
    _updateState(() => _knowledgeFilter = _knowledgeFilter.clearedTags());
  }

  void _handleClearAllHomeFilters() {
    _searchController.clear();
    _updateState(() {
      _searchQuery = '';
      _knowledgeFilter = const KnowledgeHomeFilterState();
    });
    _pulseCrownMorph();
  }

  void _handleOpenCreateFolderSheet() {
    unawaited(
      showKnowledgeFolderSheet(
        context,
        knowledgeService: _controller.knowledgeService,
      ),
    );
  }

  void _handleOpenEditFolderSheet(TopicFolder folder) {
    unawaited(
      showKnowledgeFolderSheet(
        context,
        knowledgeService: _controller.knowledgeService,
        existingFolder: folder,
      ),
    );
  }

  void _handleOpenOrganizeSheet() {
    unawaited(
      showKnowledgeCompactionSheet(
        context,
        knowledgeService: _controller.knowledgeService,
        callerFolderId: _homeKnowledgeCallerFolderId(),
        onConsolidationApplied: _knowledgeUi.showConsolidationFeedback,
      ),
    );
  }

  /// Preserves an unsent inline voice clip into [_stagedVoiceClip] so retries
  /// stay lossless, or deletes the temp `.m4a` cleanly if the screen already
  /// unmounted.
  void _stageOrDiscardInlineVoiceClip(PdaStagedVoiceClip? inlineVoiceClip) {
    if (inlineVoiceClip == null) return;
    if (!mounted) {
      _deleteOrphanVoiceFileQuietly(inlineVoiceClip.artifact.localPath);
      return;
    }
    final prev = _stagedVoiceClip;
    _updateState(() {
      _stagedVoiceClip = inlineVoiceClip;
      _omnibarSwallowEpoch++;
    });
    if (prev != null &&
        prev.artifact.localPath != inlineVoiceClip.artifact.localPath) {
      _deleteOrphanVoiceFileQuietly(prev.artifact.localPath);
    }
  }

  Future<void> _dispatchOmnibarCreateAndSend({
    PdaStagedVoiceClip? inlineVoiceClip,
  }) async {
    if (_sending) {
      _stageOrDiscardInlineVoiceClip(inlineVoiceClip);
      return;
    }
    final rawText = _omnibarController.text.trim();
    final voiceClip = inlineVoiceClip ?? _stagedVoiceClip;
    if (rawText.isEmpty && voiceClip == null) return;

    final target = _resolveActiveTarget(_controller.nodes);
    if (target == null) {
      _stageOrDiscardInlineVoiceClip(inlineVoiceClip);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No online device available yet.')),
        );
      }
      return;
    }

    final targetNode = _controller.nodeById(target.nodeId);
    if (targetNode != null &&
        isHomeLocalNode(targetNode) &&
        targetNode.agents.isEmpty) {
      _stageOrDiscardInlineVoiceClip(inlineVoiceClip);
      if (mounted) {
        showLocalProvidersSheet(context, _controller);
      }
      return;
    }

    final refSnippet = _attachedSessionRefs.isEmpty
        ? null
        : SingularityWorkspaceController.formatCardsForQuote(
            _attachedSessionRefs,
          );
    final outboundPrompt = formatPromptWithQuote(rawText, refSnippet);

    _updateState(() => _sending = true);
    try {
      final agents = _controller.agentsForNode(target.nodeId);
      final preferredAgent = _controller.preferredAgentForNode(target.nodeId);
      final effectivePreferred =
          preferredAgent != null && agents.any((a) => a.id == preferredAgent)
          ? preferredAgent
          : null;
      final resolvedAgentId =
          target.agentId ??
          effectivePreferred ??
          (agents.isNotEmpty ? agents.first.id : null);
      final created = await _controller.createRemoteSession(
        nodeId: target.nodeId,
        agentId: resolvedAgentId,
        projectId: target.projectId,
        workspacePath: target.workspacePath,
      );

      if (voiceClip != null) {
        await _controller.stopVoicePlayback();
        await _controller.sendVoiceMessage(
          nodeId: target.nodeId,
          sessionId: created.id,
          artifact: voiceClip.artifact,
          transcript: voiceClip.transcript,
          transcriptSource: voiceClip.transcriptSource,
          companionText: outboundPrompt,
          deleteArtifactOnFailure: false,
        );
      } else if (outboundPrompt.isNotEmpty) {
        await _controller.sendMessage(
          nodeId: target.nodeId,
          sessionId: created.id,
          rawInput: outboundPrompt,
        );
      }

      if (!mounted) return;
      _omnibarController.clear();
      _omnibarFocusNode.unfocus();
      _targetConstellationOpenNotifier.value = false;
      _updateState(() {
        _attachedSessionRefs.clear();
        if (inlineVoiceClip == null) {
          _stagedVoiceClip = null;
        }
      });
      _openSession(context, target.nodeId, created.id);
    } catch (err) {
      _stageOrDiscardInlineVoiceClip(inlineVoiceClip);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start session: $err')),
      );
    } finally {
      if (mounted) {
        _updateState(() => _sending = false);
      }
    }
  }

  void _openPairingScreen() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => PairingScreen(controller: _controller),
        ),
      ),
    );
  }

  void _showAppUpdateDialog() {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) {
          final bottomInset = MediaQuery.paddingOf(sheetContext).bottom;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, bottomInset + 16),
              child: ListenableBuilder(
                listenable: _controller.selfUpdater,
                builder: (context, _) => SettingsAboutUpdateCard(
                  key: const ValueKey<String>('home-app-update-sheet'),
                  updater: _controller.selfUpdater,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _handlePopIntercept() {
    if (_projectsOpenNotifier.value) {
      _projectsOpenNotifier.value = false;
      return;
    }
    if (_settingsOpenNotifier.value) {
      _settingsOpenNotifier.value = false;
      return;
    }
    if (_workspaceStage?.deckOpen ?? false) {
      _workspaceStage!.closeDeck();
      return;
    }
    if (_targetConstellationOpenNotifier.value) {
      _targetConstellationOpenNotifier.value = false;
      return;
    }
    if (_searchModeNotifier.value) {
      _exitSearchMode();
    }
  }
}

/// [MaterialPageRoute] that fires [onPushCompleted] once its underlying
/// transition [controller] reaches [AnimationStatus.completed], immune to
/// `HeroController`'s 1-frame `offstage = true` proxy override on [animation].
final class _DeferredSubscribeMaterialPageRoute
    extends MaterialPageRoute<void> {
  _DeferredSubscribeMaterialPageRoute({
    required super.builder,
    required this.onPushCompleted,
  });

  final VoidCallback onPushCompleted;
  bool _dispatched = false;
  AnimationController? _observedController;
  AnimationStatusListener? _statusListener;

  @override
  TickerFuture didPush() {
    final future = super.didPush();
    final animController = controller;
    if (animController == null ||
        animController.status == AnimationStatus.completed) {
      _dispatchOnce();
    } else if (animController.status != AnimationStatus.dismissed) {
      void onStatus(AnimationStatus status) {
        if (status == AnimationStatus.completed) {
          _detachListener();
          if (isActive) _dispatchOnce();
        } else if (status == AnimationStatus.dismissed) {
          _detachListener();
        }
      }

      _observedController = animController;
      _statusListener = onStatus;
      animController.addStatusListener(onStatus);
    }
    return future;
  }

  void _detachListener() {
    final listener = _statusListener;
    if (listener != null) {
      _observedController?.removeStatusListener(listener);
      _statusListener = null;
      _observedController = null;
    }
  }

  @override
  void dispose() {
    _detachListener();
    super.dispose();
  }

  void _dispatchOnce() {
    if (_dispatched) return;
    _dispatched = true;
    onPushCompleted();
  }
}
