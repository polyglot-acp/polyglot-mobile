part of 'chat_screen.dart';

final RegExp _kScrubberWhitespacePattern = RegExp(r'\s+');

/// ADR 0016 Stage 2 Spatial Navigation Closed Loop, Black Hole
/// `Crystallize -> KB`, Bottom Index Lens, Floating Knowledge Islands,
/// Invisible Semantic Scrubber, and Jump Breadcrumb helpers for
/// [_ChatScreenState].
extension _ChatScreenKnowledge on _ChatScreenState {
  void _initKnowledgeUi() {
    _knowledgeUi = ChatKnowledgeUiController(
      knowledgeService: widget.controller.knowledgeService,
      sharedJumpReturnStack: widget.jumpReturnStack,
    );
    _armInitialAnchorJump();
  }

  void _disposeKnowledgeUi() {
    _knowledgeUi.dispose();
  }

  void _armInitialAnchorJump() {
    final targetEntryId = widget.initialAnchorEntryId?.trim();
    _pendingInitialAnchorEntryId =
        (targetEntryId != null && targetEntryId.isNotEmpty)
        ? targetEntryId
        : null;
    if (_pendingInitialAnchorEntryId != null &&
        _cachedTimelineItems.isNotEmpty) {
      final hasMore =
          widget.controller
              .mirrorFor(widget.nodeId, widget.sessionId)
              ?.hasMoreBefore ??
          false;
      _consumePendingInitialAnchorJump(
        _cachedTimelineItems,
        hasMoreBefore: hasMore,
      );
    }
  }

  void _consumePendingInitialAnchorJump(
    List<_ChatTimelineItem> items, {
    required bool hasMoreBefore,
  }) {
    final pending = _pendingInitialAnchorEntryId;
    if (pending == null || items.isEmpty || _initialAnchorJumpScheduled) {
      return;
    }
    _initialAnchorJumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialAnchorJumpScheduled = false;
      if (!mounted) return;
      final currentPending = _pendingInitialAnchorEntryId;
      if (currentPending == null) return;
      final jumped = _scrollToEntryId(currentPending);
      if (jumped || !hasMoreBefore) {
        _pendingInitialAnchorEntryId = null;
      }
    });
  }

  String _callerFolderIdForCurrentSession() {
    final overlay = widget.controller.knowledgeService.findOverlayForSessionId(
      widget.sessionId,
      preferredNodeId: widget.nodeId,
    );
    final folderId = overlay?.folderId?.trim();
    return (folderId != null && folderId.isNotEmpty) ? folderId : '';
  }

  String? _resolveSessionTitleForAnchor(String nodeId, String sessionId) =>
      resolveKnowledgeAnchorSessionTitle(widget.controller, nodeId, sessionId);

  String _resolveNodeIdForAnchor(SourceAnchor anchor) =>
      resolveKnowledgeAnchorNodeId(
        widget.controller,
        anchor,
        fallbackNodeId: widget.nodeId,
      );

  Future<void> _handleWorkspaceCrystallizeToKb() async {
    final entries = List<SingularityCollectedEntry>.of(
      widget.controller.singularityWorkspace.collected,
    );
    if (entries.isEmpty) return;
    final result = await _knowledgeUi.crystallizeBlackHoleEntries(
      entries,
      fallbackNodeId: widget.nodeId,
      callerFolderId: _callerFolderIdForCurrentSession(),
    );
    if (!mounted) return;
    if (result.ok) {
      _workspaceStage?.completeSingularityCrystallize();
    } else {
      _workspaceStage?.closeDeck();
    }
  }

  Future<MobileKnowledgeMutationResult?> _saveSingleBlackHoleEntryToKb(
    SingularityCollectedEntry entry,
  ) async {
    return _knowledgeUi.crystallizeBlackHoleEntries(
      <SingularityCollectedEntry>[entry],
      fallbackNodeId: widget.nodeId,
      callerFolderId: _callerFolderIdForCurrentSession(),
    );
  }

  void _handleInspectKnowledgeCard(
    String cardId, {
    required String currentTitle,
  }) {
    FocusScope.of(context).unfocus();
    _workspaceStage?.collapseOverlays();
    unawaited(
      showKnowledgeCardSheet(
        context,
        knowledgeService: widget.controller.knowledgeService,
        cardId: cardId,
        callerFolderId: _callerFolderIdForCurrentSession(),
        sessionTitleResolver: _resolveSessionTitleForAnchor,
        onJumpToAnchor: (anchor) =>
            _handleJumpToSourceAnchor(anchor, currentTitle: currentTitle),
        onTearOffToFloatingIsland: _handleTearOffKnowledgeCard,
      ),
    );
  }

  void _handleTearOffKnowledgeCard(KnowledgeCard card) {
    final stage = _workspaceStage;
    if (stage == null) return;
    final kbService = widget.controller.knowledgeService;
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? kbService.getFolder(card.folderId!.trim())
        : null;
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final sessionTitle = firstAnchor == null
        ? null
        : _resolveSessionTitleForAnchor(
            firstAnchor.nodeId,
            firstAnchor.sessionId,
          );
    stage.launchKnowledgeCard(
      card,
      folderName: folder?.name,
      sessionTitle: sessionTitle,
      closeDeck: true,
    );
  }

  String? _anchoredKnowledgeCardIdForEntry(String entryId) {
    final cleanId = entryId.trim();
    if (cleanId.isEmpty) return null;
    final kbService = widget.controller.knowledgeService;
    final callerFolderId = _callerFolderIdForCurrentSession();
    final cards = kbService.listCardsForSession(widget.sessionId);
    for (final card in cards) {
      final matchesEntry = card.anchors.any(
        (anchor) =>
            anchor.sessionId == widget.sessionId &&
            anchor.entryId?.trim() == cleanId,
      );
      if (!matchesEntry) continue;
      if (kbService.readCardWithGraph(
            card.id,
            includeEdges: false,
            includeAnchors: false,
            callerFolderId: callerFolderId,
          ) !=
          null) {
        return card.id;
      }
    }
    return null;
  }

  Widget _wrapEntryWithKnowledgeAnchorDot({
    required HubRemoteTranscriptEntry entry,
    required String sessionTitle,
    required Widget child,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final starGold = isDark
        ? const Color(0xFFE5BE6B)
        : const Color(0xFFB8862B);
    return ListenableBuilder(
      listenable: widget.controller.knowledgeService,
      builder: (context, innerChild) {
        final anchoredCardId = _anchoredKnowledgeCardIdForEntry(entry.id);
        if (anchoredCardId == null) {
          return innerChild!;
        }
        return Stack(
          clipBehavior: Clip.none,
          children: [
            innerChild!,
            Positioned(
              top: 6,
              right: 4,
              child: Tooltip(
                message: 'Open saved note',
                child: Semantics(
                  button: true,
                  label: 'Open linked knowledge note',
                  child: GestureDetector(
                    key: ValueKey<String>('entry-kb-anchor-dot-${entry.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _handleInspectKnowledgeCard(
                      anchoredCardId,
                      currentTitle: sessionTitle,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Container(
                        width: 14,
                        height: 14,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: starGold.withValues(alpha: 0.16),
                          border: Border.all(
                            color: starGold.withValues(alpha: 0.55),
                            width: 0.7,
                          ),
                        ),
                        child: Icon(
                          Icons.star_rounded,
                          size: 9.5,
                          color: starGold,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
      child: child,
    );
  }

  static String? _formatScrubberTimestamp(DateTime? timestamp) {
    if (timestamp == null) return null;
    final local = timestamp.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  void _handleJumpToSourceAnchor(
    SourceAnchor anchor, {
    required String currentTitle,
  }) {
    final currentOffset = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;

    if (anchor.sessionId == widget.sessionId) {
      _knowledgeUi.jumpReturnStack.push(
        KnowledgeJumpOrigin(
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          sessionTitle: currentTitle,
          scrollOffset: currentOffset,
        ),
      );
      _scrollToEntryId(anchor.entryId);
      return;
    }

    final token = _knowledgeUi.jumpReturnStack.allocateJumpToken();
    _knowledgeUi.jumpReturnStack.push(
      KnowledgeJumpOrigin(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        sessionTitle: currentTitle,
        scrollOffset: currentOffset,
        jumpToken: token,
      ),
    );

    final targetNodeId = _resolveNodeIdForAnchor(anchor);
    final mirror = widget.controller.mirrorFor(targetNodeId, anchor.sessionId);
    if (mirror == null || mirror.entries.isEmpty) {
      widget.controller.subscribeSession(targetNodeId, anchor.sessionId);
    }
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => ChatScreen(
                controller: widget.controller,
                nodeId: targetNodeId,
                sessionId: anchor.sessionId,
                initialAnchorEntryId: anchor.entryId,
                jumpReturnStack: _knowledgeUi.jumpReturnStack,
              ),
            ),
          )
          .whenComplete(() {
            _knowledgeUi.jumpReturnStack.unwindToToken(token);
          }),
    );
  }

  void _handleReturnToJumpOrigin(KnowledgeJumpOrigin origin) {
    if (origin.sessionId == widget.sessionId) {
      if (_scrollController.hasClients) {
        final maxExtent = _scrollController.position.maxScrollExtent;
        final target = origin.scrollOffset.clamp(0.0, maxExtent).toDouble();
        _scrollController.jumpTo(target);
      } else {
        _scrollToEntryId(origin.entryId);
      }
      return;
    }

    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return;
    }
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            controller: widget.controller,
            nodeId: origin.nodeId,
            sessionId: origin.sessionId,
            initialAnchorEntryId: origin.entryId,
            jumpReturnStack: _knowledgeUi.jumpReturnStack,
          ),
        ),
      ),
    );
  }

  bool _scrollToEntryId(String? entryId) {
    final clean = entryId?.trim();
    if (clean == null || clean.isEmpty) {
      if (!_scrollController.hasClients) return false;
      _scrubTimelineToFraction(0.5);
      return true;
    }
    final items = _cachedTimelineItems;
    if (items.isEmpty || !_scrollController.hasClients) return false;
    final idx = items.indexWhere(
      (item) => _timelineItemMatchesEntry(item, clean),
    );
    if (idx < 0) return false;
    final fraction = items.length <= 1 ? 1.0 : idx / (items.length - 1);
    _scrubTimelineToFraction(fraction);
    return true;
  }

  bool _timelineItemMatchesEntry(_ChatTimelineItem item, String entryId) =>
      switch (item) {
        _EntryTimelineItem(:final row) => row.entry.id == entryId,
        _ActivityGroupTimelineItem(:final entries) =>
          entries.any((e) => e.id == entryId),
        _RoomActionGroupTimelineItem(:final entries) =>
          entries.any((e) => e.id == entryId),
        _BranchStripTimelineItem(:final anchorEntryId) =>
          anchorEntryId == entryId,
        _ChildCompletionTimelineItem() => false,
      };

  void _scrubTimelineToFraction(double fraction) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final maxExtent = pos.maxScrollExtent;
    if (maxExtent <= 0.0) return;
    // ChatScreen ListView is reverse: true -> fraction 0.0 (oldest/top) maps
    // to maxScrollExtent, fraction 1.0 (newest/bottom) maps to 0.0.
    final targetOffset = ((1.0 - fraction.clamp(0.0, 1.0)) * maxExtent)
        .clamp(0.0, maxExtent)
        .toDouble();
    _scrollController.jumpTo(targetOffset);
  }

  List<SemanticScrubberLandmark> _buildSemanticScrubberLandmarks(
    List<_ChatTimelineItem> items,
  ) {
    if (items.isEmpty) return const <SemanticScrubberLandmark>[];
    final landmarks = <SemanticScrubberLandmark>[];
    final entryFractions = <String, double>{};
    final denom = items.length <= 1 ? 1.0 : (items.length - 1).toDouble();

    for (var i = 0; i < items.length; i++) {
      final fraction = (i / denom).clamp(0.0, 1.0).toDouble();
      final item = items[i];
      switch (item) {
        case _EntryTimelineItem(:final row):
          entryFractions[row.entry.id] = fraction;
          if (row.entry.type == 'user_prompt' || row.entry.type == 'user') {
            final clean = row.entry.text
                .replaceAll(_kScrubberWhitespacePattern, ' ')
                .trim();
            final label = clean.isEmpty
                ? 'Message'
                : (clean.length > 26
                      ? '${clean.substring(0, 25)}…'
                      : clean);
            landmarks.add(
              SemanticScrubberLandmark(
                fraction: fraction,
                kind: SemanticScrubberLandmarkKind.userTurn,
                label: label,
                entryId: row.entry.id,
                timestampLabel: _formatScrubberTimestamp(row.entry.timestamp),
              ),
            );
          }
        case _ActivityGroupTimelineItem(:final entries):
          for (final e in entries) {
            entryFractions[e.id] = fraction;
          }
        case _RoomActionGroupTimelineItem(:final entries):
          for (final e in entries) {
            entryFractions[e.id] = fraction;
          }
        case _BranchStripTimelineItem(:final anchorEntryId):
          if (anchorEntryId.isNotEmpty) {
            entryFractions.putIfAbsent(anchorEntryId, () => fraction);
          }
        case _ChildCompletionTimelineItem():
          break;
      }
    }

    final kbService = widget.controller.knowledgeService;
    final callerFolderId = _callerFolderIdForCurrentSession();
    final anchoredCards = kbService.listCardsForSession(widget.sessionId);
    for (final card in anchoredCards) {
      if (kbService.readCardWithGraph(
            card.id,
            includeEdges: false,
            includeAnchors: false,
            callerFolderId: callerFolderId,
          ) ==
          null) {
        continue;
      }
      double? matchedFraction;
      String? matchedEntryId;
      for (final anchor in card.anchors) {
        if (anchor.sessionId != widget.sessionId) continue;
        final eid = anchor.entryId?.trim();
        if (eid != null && entryFractions.containsKey(eid)) {
          matchedFraction = entryFractions[eid];
          matchedEntryId = eid;
          break;
        }
      }
      final updatedAt = card.updatedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(card.updatedAtMs)
          : null;
      landmarks.add(
        SemanticScrubberLandmark(
          fraction: matchedFraction ?? 0.5,
          kind: SemanticScrubberLandmarkKind.knowledgeCard,
          label: card.title,
          entryId: matchedEntryId,
          cardId: card.id,
          timestampLabel: _formatScrubberTimestamp(updatedAt),
        ),
      );
    }

    landmarks.sort((a, b) => a.fraction.compareTo(b.fraction));
    return List<SemanticScrubberLandmark>.unmodifiable(landmarks);
  }

  Widget _buildKnowledgeHeaderFeedbackStack({
    required PolyglotSurfaceTheme surface,
    required bool isRoomMode,
    required String title,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListenableBuilder(
          listenable: _knowledgeUi.jumpReturnStack,
          builder: (context, _) {
            if (_knowledgeUi.jumpReturnStack.isEmpty) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 6),
              child: KnowledgeJumpBreadcrumb(
                returnStack: _knowledgeUi.jumpReturnStack,
                currentSessionId: widget.sessionId,
                surface: surface,
                isRoomMode: isRoomMode,
                onReturnToOrigin: _handleReturnToJumpOrigin,
              ),
            );
          },
        ),
        ValueListenableBuilder<KnowledgeCardFeedback?>(
          valueListenable: _knowledgeUi.feedbackNotifier,
          builder: (context, feedback, _) {
            final callerFolderId = _callerFolderIdForCurrentSession();
            if (feedback == null ||
                !_knowledgeUi.isFeedbackVisibleForScope(
                  feedback,
                  callerFolderId: callerFolderId,
                )) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 6),
              child: KnowledgeCardPill(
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
                    ? () => _handleInspectKnowledgeCard(
                        feedback.cardId!,
                        currentTitle: title,
                      )
                    : null,
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildKnowledgeScrubberLayer({
    required PolyglotSurfaceTheme surface,
    required bool isDark,
    required double topClearance,
    required double bottomClearance,
    required List<_ChatTimelineItem> timelineItems,
  }) {
    if (timelineItems.isEmpty) {
      return const SizedBox.shrink();
    }
    return Positioned(
      right: 2.0,
      top: topClearance + 28.0,
      bottom: bottomClearance + 54.0,
      child: ListenableBuilder(
        listenable: widget.controller.knowledgeService,
        builder: (context, _) {
          final landmarks = _buildSemanticScrubberLandmarks(timelineItems);
          return KnowledgeSemanticScrubber(
            scrollController: _scrollController,
            landmarks: landmarks,
            surface: surface,
            isDark: isDark,
            onScrubToFraction: _scrubTimelineToFraction,
            onSelectLandmark: (landmark) {
              if (landmark.entryId != null && landmark.entryId!.isNotEmpty) {
                _scrollToEntryId(landmark.entryId);
              }
            },
          );
        },
      ),
    );
  }

  Widget _buildWorkspaceDeckLayer({
    required SkyIslandsStageController workspaceStage,
    required PolyglotSurfaceTheme surface,
    required bool isDark,
    required Size stageSize,
    required String title,
  }) {
    return Positioned.fill(
      child: ValueListenableBuilder<bool>(
        valueListenable: _knowledgeUi.crystallizingNotifier,
        builder: (context, crystallizing, _) => SkyIslandsDeckOverlay(
          stageController: workspaceStage,
          surface: surface,
          isDark: isDark,
          currentSessionId: widget.sessionId,
          stageSize: stageSize,
          bottomClearance: _dockHeight,
          onQuoteAll: _handleWorkspaceQuoteAll,
          onQuoteCards: (cards) =>
              _handleWorkspaceQuoteCards(cards, consumeFromSingularity: true),
          onOpenNewSession: () => unawaited(_handleWorkspaceNewSession()),
          creatingNewSession: _creatingWorkspaceSession,
          onCrystallizeToKb: () => unawaited(_handleWorkspaceCrystallizeToKb()),
          crystallizingToKb: crystallizing,
          onCopyMarkdown: _handleWorkspaceCopyMarkdown,
          knowledgeService: widget.controller.knowledgeService,
          callerFolderId: _callerFolderIdForCurrentSession(),
          sessionTitleResolver: _resolveSessionTitleForAnchor,
          onInspectKnowledgeCard: (card) =>
              _handleInspectKnowledgeCard(card.id, currentTitle: title),
          onJumpToAnchor: (anchor) =>
              _handleJumpToSourceAnchor(anchor, currentTitle: title),
          onSaveEntryToKb: _saveSingleBlackHoleEntryToKb,
        ),
      ),
    );
  }
}
