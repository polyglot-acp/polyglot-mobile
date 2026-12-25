part of 'chat_screen.dart';

/// Wave 4A Spatial Workspace (Sky Islands) integration helpers for
/// [_ChatScreenState].
///
/// When `widget.controller.spatialWorkspaceEnabled` is `false`, every helper
/// short-circuits cleanly so zero Ticker, zero shader, zero overlay layers,
/// zero peel wrappers, and zero dock mass slots are mounted.
extension _ChatScreenWorkspace on _ChatScreenState {
  void _onWorkspaceSettingChanged() {
    if (!mounted) return;
    final shouldExist = widget.controller.spatialWorkspaceEnabled;
    if (shouldExist != (_workspaceStage != null)) {
      _updateState(_syncWorkspaceController);
    }
  }

  void _syncWorkspaceController() {
    final enabled = widget.controller.spatialWorkspaceEnabled;
    if (enabled && _workspaceStage == null) {
      _workspaceStage = SkyIslandsStageController(
        vsync: this,
        singularityStore: widget.controller.singularityWorkspace,
        stageKey: _stackKey,
      );
    } else if (!enabled && _workspaceStage != null) {
      _workspaceStage!.dispose();
      _workspaceStage = null;
    }
  }

  void _disposeWorkspaceController() {
    _workspaceStage?.dispose();
    _workspaceStage = null;
  }

  void _handleWorkspaceQuoteCards(List<WorkspaceCardItem> cards) {
    final snippet = SingularityWorkspaceController.formatCardsForQuote(
      cards,
      currentSessionId: widget.sessionId,
    );
    if (snippet.isEmpty) return;
    _workspaceStage?.collapseOverlays();
    _updateState(() {
      final existing = _quotedSnippet?.trim() ?? '';
      if (existing.isEmpty) {
        _quotedSnippet = snippet;
      } else if (!existing.contains(snippet)) {
        _quotedSnippet = '$existing\n\n$snippet';
      }
      _markedParagraphKey = null;
    });
    _composerFocusNode.requestFocus();
  }

  void _handleWorkspaceQuoteAll() {
    final entries = widget.controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final snippet = SingularityWorkspaceController.formatEntriesForQuote(
      entries,
      currentSessionId: widget.sessionId,
    );
    if (snippet.isEmpty) return;
    _workspaceStage?.closeDeck();
    _updateState(() {
      final existing = _quotedSnippet?.trim() ?? '';
      if (existing.isEmpty) {
        _quotedSnippet = snippet;
      } else if (!existing.contains(snippet)) {
        _quotedSnippet = '$existing\n\n$snippet';
      }
      _markedParagraphKey = null;
    });
    _composerFocusNode.requestFocus();
  }

  Widget _wrapPeelableTimelineEntry({
    required HubRemoteTranscriptEntry entry,
    required String sessionTitle,
    required List<PdaEntryAttachmentSummary> attachments,
    required PolyglotSurfaceTheme surface,
    required Widget child,
  }) {
    final stage = _workspaceStage;
    if (stage == null) return child;

    final audioAtt = attachments.where((a) => a.isAudio).firstOrNull;
    final voiceRecord = audioAtt == null
        ? null
        : widget.controller.voiceStore.findByAttachment(
            voiceId: audioAtt.voiceId,
            path: audioAtt.path,
            displayName: audioAtt.displayName,
          );
    final cardItem = WorkspaceCardItem.fromTranscriptEntry(
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
      sessionTitle: sessionTitle,
      entry: entry,
      attachments: attachments,
      voiceRecord: voiceRecord,
    );
    if (cardItem == null) return child;

    return ValueListenableBuilder<int>(
      valueListenable: stage.membershipListenable,
      builder: (context, _, _) {
        return KeyedSubtree(
          key: stage.slotKeyForCard(cardItem.id),
          child: PeelableMessageWrapper(
            item: cardItem,
            surface: surface,
            isFloating: stage.isCardFloating(cardItem.id),
            isInBlackHole: stage.isCardInSingularity(cardItem.id),
            onPeelStart: stage.onPeelStart,
            onTapDetached: () => stage.onTapDetachedPlaceholder(cardItem),
            child: child,
          ),
        );
      },
    );
  }

  Widget _wrapScrollLockableList(
    Widget Function(ScrollPhysics? physics) builder,
  ) {
    final stage = _workspaceStage;
    if (stage == null) return builder(null);
    return ValueListenableBuilder<bool>(
      valueListenable: stage.scrollLockedListenable,
      builder: (_, locked, _) => builder(
        locked ? const NeverScrollableScrollPhysics() : null,
      ),
    );
  }

  Widget? _buildSingularitySlot({
    required PolyglotSurfaceTheme surface,
    required bool isDark,
  }) {
    final stage = _workspaceStage;
    if (stage == null) return null;
    return ListenableBuilder(
      listenable: stage,
      builder: (context, _) {
        return SingularityMassSlot(
          surface: surface,
          isDark: isDark,
          collectedCount: stage.collectedCardCount,
          massPulse: stage.singularity.massPulse,
          deckOpen: stage.deckOpen,
          onTap: stage.toggleDeck,
          onWhiteHoleJetPop: stage.whiteHoleJetPopLatest,
        );
      },
    );
  }
}
