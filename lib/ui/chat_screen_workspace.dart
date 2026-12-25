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

  void _appendQuotedSnippetToComposer(String snippet) {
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

  void _handleWorkspaceQuoteCards(
    List<WorkspaceCardItem> cards, {
    bool consumeFromSingularity = false,
  }) {
    final snippet = SingularityWorkspaceController.formatCardsForQuote(
      cards,
      currentSessionId: widget.sessionId,
    );
    if (snippet.isEmpty) return;
    if (consumeFromSingularity) {
      widget.controller.singularityWorkspace.removeCardsByIds(
        cards.map((c) => c.id),
      );
    }
    _workspaceStage?.collapseOverlays();
    _appendQuotedSnippetToComposer(snippet);
  }

  void _handleWorkspaceQuoteAll() {
    final entries = widget.controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final snippet = SingularityWorkspaceController.formatEntriesForQuote(
      entries,
      currentSessionId: widget.sessionId,
    );
    if (snippet.isEmpty) return;
    widget.controller.singularityWorkspace.clear();
    _workspaceStage?.closeDeck();
    _appendQuotedSnippetToComposer(snippet);
  }

  void _handleWorkspaceCopyMarkdown() {
    final entries = widget.controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final markdown = SingularityWorkspaceController.formatEntriesAsMarkdown(
      entries,
      currentSessionId: widget.sessionId,
    );
    if (markdown.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: markdown)));
  }

  Future<void> _handleWorkspaceNewSession() async {
    if (_creatingWorkspaceSession) return;
    final entries = widget.controller.singularityWorkspace.collected;
    if (entries.isEmpty) return;
    final snippet = SingularityWorkspaceController.formatEntriesForQuote(
      entries,
      currentSessionId: null,
    );
    if (snippet.isEmpty) return;

    final header = widget.controller
        .mirrorFor(widget.nodeId, widget.sessionId)
        ?.header;
    final agentId = (header?.agentId.trim().isNotEmpty ?? false)
        ? header!.agentId.trim()
        : null;
    final projectId = (header?.projectId?.trim().isNotEmpty ?? false)
        ? header!.projectId!.trim()
        : null;
    final workspacePath = (header?.workspacePath.trim().isNotEmpty ?? false)
        ? header!.workspacePath.trim()
        : null;
    final bypassPermissions =
        header?.currentModeId == _ChatScreenState._kBypassPermissionsValue;

    _updateState(() => _creatingWorkspaceSession = true);
    try {
      final created = await widget.controller.createRemoteSession(
        nodeId: widget.nodeId,
        agentId: agentId,
        projectId: projectId,
        workspacePath: workspacePath,
        bypassPermissions: bypassPermissions,
      );
      if (!mounted) return;
      widget.controller.singularityWorkspace.clear();
      _workspaceStage?.closeDeck();
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(
              controller: widget.controller,
              nodeId: widget.nodeId,
              sessionId: created.id,
              initialQuotedSnippet: snippet,
            ),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('创建新会话失败：$error')),
      );
    } finally {
      if (mounted) {
        _updateState(() => _creatingWorkspaceSession = false);
      }
    }
  }

  Widget _wrapSingleCardPeel({
    required SkyIslandsStageController stage,
    required WorkspaceCardItem cardItem,
    required PolyglotSurfaceTheme surface,
    required Widget child,
  }) {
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

  Widget _buildPeelableTranscriptCard({
    required HubRemoteTranscriptEntry entry,
    required bool showSpeakerHeader,
    required String? fallbackSpeakerLabel,
    required String sessionTitle,
    required List<PdaEntryAttachmentSummary> attachments,
    required bool isRoomMode,
    required RoomStyle roomStyle,
    required PolyglotSurfaceTheme surface,
  }) {
    final stage = _workspaceStage;
    final isAssistant = isAssistantTranscriptEntryType(entry.type);
    final isMultiBlockAssistant =
        stage != null &&
        isAssistant &&
        !entry.isStreaming &&
        parseAssistantMarkdownBlocks(entry.text).length > 1;

    final audioAtt = attachments.where((a) => a.isAudio).firstOrNull;
    final voiceRecord = audioAtt == null
        ? null
        : widget.controller.voiceStore.findByAttachment(
            voiceId: audioAtt.voiceId,
            path: audioAtt.path,
            displayName: audioAtt.displayName,
          );
    final wholeCard = stage == null
        ? null
        : WorkspaceCardItem.fromTranscriptEntry(
            nodeId: widget.nodeId,
            sessionId: widget.sessionId,
            sessionTitle: sessionTitle,
            entry: entry,
            attachments: attachments,
            voiceRecord: voiceRecord,
          );

    final AssistantBlockFloatCallback? onFloatBlock =
        (stage != null && isAssistant && !entry.isStreaming)
        ? ({
            required int blockIndex,
            required String blockMarkdown,
            required String blockPlainText,
            required bool isCodeBlock,
            required bool isSingleBlockMessage,
            Offset? originGlobalPos,
          }) {
            final item = isSingleBlockMessage
                ? wholeCard
                : WorkspaceCardItem.fromAssistantBlock(
                    nodeId: widget.nodeId,
                    sessionId: widget.sessionId,
                    sessionTitle: sessionTitle,
                    entry: entry,
                    blockIndex: blockIndex,
                    blockMarkdown: blockMarkdown,
                    blockPlainText: blockPlainText,
                    isCodeBlock: isCodeBlock,
                  );
            if (item == null) return;
            if (_markedParagraphKey != null) {
              _updateState(() => _markedParagraphKey = null);
            }
            stage.floatCard(item, originGlobalPos: originGlobalPos);
          }
        : null;

    final AssistantBlockPeelWrapper? blockPeelWrapper = isMultiBlockAssistant
        ? (
            BuildContext blockContext, {
            required int blockIndex,
            required String blockMarkdown,
            required String blockPlainText,
            required bool isCodeBlock,
            required Widget child,
          }) {
            final blockCard = WorkspaceCardItem.fromAssistantBlock(
              nodeId: widget.nodeId,
              sessionId: widget.sessionId,
              sessionTitle: sessionTitle,
              entry: entry,
              blockIndex: blockIndex,
              blockMarkdown: blockMarkdown,
              blockPlainText: blockPlainText,
              isCodeBlock: isCodeBlock,
            );
            if (blockCard == null) return child;
            return _wrapSingleCardPeel(
              stage: stage,
              cardItem: blockCard,
              surface: surface,
              child: child,
            );
          }
        : null;

    final Widget Function(Widget header)? speakerHeaderWrapper =
        (isMultiBlockAssistant && wholeCard != null)
        ? (Widget header) => _wrapSingleCardPeel(
            stage: stage,
            cardItem: wholeCard,
            surface: surface,
            child: header,
          )
        : null;

    final card = TranscriptEntryCard(
      key: ValueKey(entry.id),
      entry: entry,
      showSpeakerHeader: showSpeakerHeader,
      fallbackSpeakerLabel: fallbackSpeakerLabel,
      attachments: attachments,
      voiceRecordResolver: (att) => widget.controller.voiceStore
          .findByAttachment(
            voiceId: att.voiceId,
            path: att.path,
            displayName: att.displayName,
          ),
      voicePlaybackListenable: widget.controller.voicePlaybackListenable,
      onToggleVoicePlay: (voiceId, path) => unawaited(
        widget.controller.toggleVoicePlayback(
          voiceId: voiceId,
          localPath: path,
        ),
      ),
      onSeekVoice: (voiceId, posMs) =>
          unawaited(widget.controller.seekVoicePlayback(voiceId, posMs)),
      onToggleVoicePin: (voiceId) =>
          unawaited(widget.controller.toggleVoicePin(voiceId)),
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
      markedParagraphKey: _markedParagraphKey,
      onToggleMarkParagraph: (key) => _updateState(() {
        _markedParagraphKey = key;
      }),
      onQuoteParagraph: (snippet) {
        _updateState(() {
          _quotedSnippet = snippet;
          _markedParagraphKey = null;
        });
        _composerFocusNode.requestFocus();
      },
      onFloatBlock: onFloatBlock,
      blockPeelWrapper: blockPeelWrapper,
      speakerHeaderWrapper: speakerHeaderWrapper,
      onTapLink: (url, _) => unawaited(_openExternalUrl(url)),
    );

    if (stage == null || wholeCard == null || isMultiBlockAssistant) {
      return card;
    }
    return _wrapSingleCardPeel(
      stage: stage,
      cardItem: wholeCard,
      surface: surface,
      child: card,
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
          floatingCount: stage.activeFloatingCount,
          massPulse: stage.singularity.massPulse,
          deckOpen: stage.deckOpen,
          onTap: stage.toggleDeck,
          onWhiteHoleJetPop: stage.whiteHoleJetPopLatest,
          onVacuumAllFloating: stage.vacuumAllToSingularity,
        );
      },
    );
  }
}
