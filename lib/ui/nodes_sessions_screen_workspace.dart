part of 'nodes_sessions_screen.dart';

/// Cross-page Sky Islands & Black Hole (Singularity) wiring for
/// [_NodesSessionsScreenState] (Baton 2).
///
/// Shares the app-wide singleton `widget.controller.singularityWorkspace` so
/// session reference cards peeled on Home and dropped into the bottom-right
/// Black Hole persist seamlessly when entering ANY `ChatScreen`, OR can be
/// dropped directly onto the Home Omnibar island to pre-attach `@session:<id>`
/// references to a brand-new session.
extension _NodesSessionsScreenWorkspace on _NodesSessionsScreenState {
  void _onWorkspaceSettingChanged() {
    if (!mounted) return;
    final shouldExist = _controller.spatialWorkspaceEnabled;
    if (shouldExist != (_workspaceStage != null)) {
      _updateState(_syncWorkspaceController);
    }
  }

  void _refreshPopScopeListenable() {
    _popScopeListenable = Listenable.merge(<Listenable>[
      _workspaceStage?.deckOpenListenable ??
          _NodesSessionsScreenState._kAlwaysFalse,
      _settingsOpenNotifier,
      _projectsOpenNotifier,
      _targetConstellationOpenNotifier,
      _searchModeNotifier,
    ]);
  }

  void _syncWorkspaceController() {
    final enabled = _controller.spatialWorkspaceEnabled;
    if (enabled && _workspaceStage == null) {
      _workspaceStage = SkyIslandsStageController(
        vsync: this,
        singularityStore: _controller.singularityWorkspace,
        stageKey: _stackKey,
        onDropCardToComposer: _handleAttachWorkspaceCardsToOmnibar,
      );
    } else if (!enabled && _workspaceStage != null) {
      _workspaceStage!.dispose();
      _workspaceStage = null;
    }
    _refreshPopScopeListenable();
  }

  void _disposeWorkspaceController() {
    _workspaceStage?.dispose();
    _workspaceStage = null;
    _refreshPopScopeListenable();
  }

  void _handleAttachWorkspaceCardsToOmnibar(
    List<WorkspaceCardItem> cards, {
    bool consumeFromSingularity = false,
  }) {
    if (cards.isEmpty) return;
    if (consumeFromSingularity) {
      _controller.singularityWorkspace.removeCardsByIds(
        cards.map((c) => c.id),
      );
    }
    _workspaceStage?.collapseOverlays();
    _settingsOpenNotifier.value = false;
    _projectsOpenNotifier.value = false;
    _targetConstellationOpenNotifier.value = false;
    if (_searchModeNotifier.value) {
      _exitSearchMode();
    }
    _updateState(() {
      final existingIds = _attachedSessionRefs.map((c) => c.id).toSet();
      var added = false;
      for (final card in cards) {
        if (existingIds.add(card.id)) {
          _attachedSessionRefs.add(card);
          added = true;
        }
      }
      if (added) _omnibarSwallowEpoch++;
    });
    _omnibarFocusNode.requestFocus();
  }

  void _handleWorkspaceQuoteAll() {
    final entries = _controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final allCards = <WorkspaceCardItem>[
      for (final entry in entries) ...entry.members,
    ];
    _controller.singularityWorkspace.clear();
    _workspaceStage?.closeDeck();
    _handleAttachWorkspaceCardsToOmnibar(allCards);
  }

  void _handleWorkspaceCopyMarkdown() {
    final entries = _controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final markdown = SingularityWorkspaceController.formatEntriesAsMarkdown(
      entries,
    );
    if (markdown.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: markdown)));
  }

  Future<void> _handleWorkspaceNewSession() async {
    if (_creatingWorkspaceSession) return;
    final entries = _controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final snippet = SingularityWorkspaceController.formatEntriesForQuote(
      entries,
    );
    if (snippet.isEmpty) return;

    final target = _resolveActiveTarget(_controller.nodes);
    if (target == null) return;
    final node = _controller.nodeById(target.nodeId);
    if (node != null && isHomeLocalNode(node) && node.agents.isEmpty) {
      _workspaceStage?.closeDeck();
      showLocalProvidersSheet(context, _controller);
      return;
    }

    _updateState(() => _creatingWorkspaceSession = true);
    try {
      final agents = _controller.agentsForNode(target.nodeId);
      final created = await _controller.createRemoteSession(
        nodeId: target.nodeId,
        agentId: agents.isNotEmpty ? agents.first.id : null,
        projectId: target.projectId,
        workspacePath: target.workspacePath,
      );
      if (!mounted) return;
      _controller.singularityWorkspace.clear();
      _workspaceStage?.closeDeck();
      _openSession(
        context,
        target.nodeId,
        created.id,
        initialQuotedSnippet: snippet,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create session: $error')),
      );
    } finally {
      if (mounted) {
        _updateState(() => _creatingWorkspaceSession = false);
      }
    }
  }

  Widget _wrapPeelableHomeRow({
    required HomeSessionItem item,
    required PolyglotSurfaceTheme surface,
    required bool canManage,
    required Widget Function(
      BuildContext context,
      bool Function() canTriggerTap,
    )
    childBuilder,
  }) {
    final stage = _workspaceStage;
    if (stage == null) {
      return Builder(builder: (ctx) => childBuilder(ctx, () => true));
    }
    final card = item.toSessionReferenceCard();
    return ValueListenableBuilder<int>(
      valueListenable: stage.membershipListenable,
      builder: (context, _, _) {
        return KeyedSubtree(
          key: stage.slotKeyForCard(card.id),
          child: HomePeelableSessionWrapper(
            cardItem: card,
            surface: surface,
            isFloating: stage.isCardFloating(card.id),
            isInBlackHole: stage.isCardInSingularity(card.id),
            onPeelStart: stage.onPeelStart,
            onTapDetached: () => stage.onTapDetachedPlaceholder(card),
            onLiftStateChanged: (lifted) {
              if (_peelLiftLockedNotifier.value != lifted) {
                _peelLiftLockedNotifier.value = lifted;
              }
            },
            onStationaryLongPress: canManage
                ? () => _showSessionActions(context, item)
                : null,
            semanticsPeelLabel: 'Peel session reference',
            childBuilder: childBuilder,
          ),
        );
      },
    );
  }

  WorkspaceCardItem _workspaceCardForKnowledge(KnowledgeCard card) {
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? _controller.knowledgeService.getFolder(card.folderId!.trim())
        : null;
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final sessionTitle = firstAnchor != null
        ? _resolveHomeSessionTitle(firstAnchor.nodeId, firstAnchor.sessionId)
        : null;
    return WorkspaceCardItem.fromKnowledgeCard(
      card,
      folderName: folder?.name,
      sessionTitle: sessionTitle,
    );
  }

  Widget _wrapPeelableHomeKnowledgeCard({
    required KnowledgeCard card,
    required PolyglotSurfaceTheme surface,
    required Widget Function(
      BuildContext context,
      bool Function() canTriggerTap,
    )
    childBuilder,
  }) {
    final stage = _workspaceStage;
    if (stage == null) {
      return Builder(builder: (ctx) => childBuilder(ctx, () => true));
    }
    final workspaceCard = _workspaceCardForKnowledge(card);
    return ValueListenableBuilder<int>(
      valueListenable: stage.membershipListenable,
      builder: (context, _, _) {
        return KeyedSubtree(
          key: stage.slotKeyForCard(workspaceCard.id),
          child: HomePeelableSessionWrapper(
            cardItem: workspaceCard,
            surface: surface,
            isFloating: stage.isCardFloating(workspaceCard.id),
            isInBlackHole: stage.isCardInSingularity(workspaceCard.id),
            onPeelStart: stage.onPeelStart,
            onTapDetached: () => stage.onTapDetachedPlaceholder(workspaceCard),
            onLiftStateChanged: (lifted) {
              if (_peelLiftLockedNotifier.value != lifted) {
                _peelLiftLockedNotifier.value = lifted;
              }
            },
            semanticsPeelLabel: 'Peel knowledge note',
            childBuilder: childBuilder,
          ),
        );
      },
    );
  }

  void _handleHomeFloatKnowledgeCard(KnowledgeCard card) {
    final stage = _workspaceStage;
    if (stage == null) return;
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? _controller.knowledgeService.getFolder(card.folderId!.trim())
        : null;
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final sessionTitle = firstAnchor != null
        ? _resolveHomeSessionTitle(firstAnchor.nodeId, firstAnchor.sessionId)
        : null;
    stage.launchKnowledgeCard(
      card,
      folderName: folder?.name,
      sessionTitle: sessionTitle,
      closeDeck: true,
    );
  }

  Future<MobileKnowledgeMutationResult?> _saveSingleHomeEntryToKb(
    SingularityCollectedEntry entry,
  ) {
    return _knowledgeUi.crystallizeBlackHoleEntries(
      <SingularityCollectedEntry>[entry],
      callerFolderId: _homeKnowledgeCallerFolderId(),
    );
  }

  Widget? _buildHomeSingularitySlot({
    required PolyglotSurfaceTheme surface,
    required bool isDark,
  }) {
    final stage = _workspaceStage;
    if (stage == null) return null;
    final kbService = _controller.knowledgeService;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[stage, kbService]),
      builder: (context, _) {
        final kbCount = kbService
            .searchCards(
              '',
              callerFolderId: _homeKnowledgeCallerFolderId(),
              limit: 200,
            )
            .length;
        return SingularityMassSlot(
          surface: surface,
          isDark: isDark,
          collectedCount: stage.collectedCardCount,
          floatingCount: stage.activeFloatingCount,
          massPulse: stage.singularity.massPulse,
          deckOpen: stage.deckOpen,
          activeDeckTab: stage.singularity.store.activeDeckTab,
          knowledgeCount: kbCount,
          onToggleDeckTab: stage.toggleDeckTab,
          onTap: () {
            if (!stage.deckOpen) {
              _targetConstellationOpenNotifier.value = false;
              _settingsOpenNotifier.value = false;
              _projectsOpenNotifier.value = false;
            }
            stage.toggleDeck();
          },
          onWhiteHoleJetPop: stage.whiteHoleJetPopLatest,
          onVacuumAllFloating: stage.vacuumAllToSingularity,
        );
      },
    );
  }

  void _initHomeKnowledgeUi() {
    _knowledgeUi = ChatKnowledgeUiController(
      knowledgeService: _controller.knowledgeService,
    );
  }

  void _disposeHomeKnowledgeUi() {
    _knowledgeUi.dispose();
  }

  String _homeKnowledgeCallerFolderId() {
    if (_knowledgeFilter.hasFolderFilter &&
        _knowledgeFilter.selectedFolderId != kKnowledgeInboxFolderId) {
      return _knowledgeFilter.selectedFolderId!;
    }
    return '';
  }

  String? _resolveHomeSessionTitle(String nodeId, String sessionId) =>
      resolveKnowledgeAnchorSessionTitle(_controller, nodeId, sessionId);

  Future<void> _handleHomeCrystallizeToKb() async {
    final entries = List<SingularityCollectedEntry>.of(
      _controller.singularityWorkspace.collected,
    );
    if (entries.isEmpty) return;
    final res = await _knowledgeUi.crystallizeBlackHoleEntries(
      entries,
      callerFolderId: _homeKnowledgeCallerFolderId(),
    );
    if (!mounted) return;
    if (res.ok) {
      _workspaceStage?.completeSingularityCrystallize();
    } else {
      _workspaceStage?.closeDeck();
    }
  }

  void _handleHomeInspectKnowledgeCard(String cardId) {
    unawaited(
      showKnowledgeCardSheet(
        context,
        knowledgeService: _controller.knowledgeService,
        cardId: cardId,
        callerFolderId: _homeKnowledgeCallerFolderId(),
        sessionTitleResolver: _resolveHomeSessionTitle,
        onJumpToAnchor: _handleHomeJumpToAnchor,
        onTearOffToFloatingIsland: _handleHomeFloatKnowledgeCard,
      ),
    );
  }

  void _handleHomeJumpToAnchor(SourceAnchor anchor) {
    final targetNodeId = resolveKnowledgeAnchorNodeId(_controller, anchor);
    _openSession(
      context,
      targetNodeId,
      anchor.sessionId,
      initialAnchorEntryId: anchor.entryId,
    );
  }

  Widget _buildHomeKnowledgeFeedbackPill({
    required PolyglotSurfaceTheme surface,
    required double topClearance,
  }) {
    final callerFolderId = _homeKnowledgeCallerFolderId();
    return Positioned(
      left: 14,
      right: 14,
      top: topClearance - 2.0,
      child: Center(
        child: ValueListenableBuilder<KnowledgeCardFeedback?>(
          valueListenable: _knowledgeUi.feedbackNotifier,
          builder: (context, feedback, _) {
            if (feedback == null ||
                !_knowledgeUi.isFeedbackVisibleForScope(
                  feedback,
                  callerFolderId: callerFolderId,
                )) {
              return const SizedBox.shrink();
            }
            return KnowledgeCardPill(
              feedback: feedback,
              surface: surface,
              onDismiss: _knowledgeUi.dismissFeedback,
              onUndo: feedback.canUndo
                  ? () => _knowledgeUi.undoActiveFeedback(
                      callerFolderId: callerFolderId,
                    )
                  : null,
              onInspect:
                  (feedback.cardId != null && feedback.cardId!.isNotEmpty)
                  ? () => _handleHomeInspectKnowledgeCard(feedback.cardId!)
                  : null,
            );
          },
        ),
      ),
    );
  }
}
