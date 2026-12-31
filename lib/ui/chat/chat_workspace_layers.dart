import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../../state/pda_attachments.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../widgets/assistant_markdown_blocks.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/remote_media_image.dart';
import '../widgets/transcript_entry_card.dart';
import '../workspace/peelable_message_wrapper.dart';
import '../workspace/singularity_mass_slot.dart';
import '../workspace/sky_islands_models.dart';
import '../workspace/sky_islands_overlay_layers.dart';
import '../workspace/sky_islands_stage_controller.dart';
import 'chat_composer_controller.dart';
import 'chat_composer_dock.dart';
import 'chat_header_and_overlays.dart';
import 'chat_knowledge_layers.dart';
import 'chat_session_config_controller.dart';
import 'chat_status_banners.dart';
import 'chat_timeline_controller.dart';
import 'chat_timeline_viewport.dart';

/// Coordinates Wave 4A Spatial Workspace (Sky Islands) 2D physics stage,
/// peelable transcript cards, Singularity mass slot, and Black Hole ⇄ KB deck
/// for a mounted chat session.
///
/// When `controller.spatialWorkspaceEnabled` is `false`, every helper
/// short-circuits cleanly so zero Ticker, zero shader, zero overlay layers,
/// zero peel wrappers, and zero dock mass slots are mounted.
final class ChatWorkspaceCoordinator {
  ChatWorkspaceCoordinator({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
    required this._vsync,
    required this._stageKey,
    required this._composerController,
    required this._overlayController,
    required this._onStagePresenceChanged,
  }) {
    syncController();
    _controller.settingsListenable.addListener(_onWorkspaceSettingChanged);
  }

  PdaController _controller;
  String _nodeId;
  String _sessionId;
  final TickerProvider _vsync;
  final GlobalKey _stageKey;
  final ChatComposerController _composerController;
  final ChatOverlayStateController _overlayController;
  final VoidCallback _onStagePresenceChanged;

  SkyIslandsStageController? _workspaceStage;
  int _draftLiftSeq = 0;
  bool _disposed = false;

  SkyIslandsStageController? get stage => _workspaceStage;

  void _onWorkspaceSettingChanged() {
    if (_disposed) return;
    final shouldExist = _controller.spatialWorkspaceEnabled;
    if (shouldExist != (_workspaceStage != null)) {
      _onStagePresenceChanged();
    }
  }

  void syncController() {
    final enabled = _controller.spatialWorkspaceEnabled;
    if (enabled && _workspaceStage == null) {
      _workspaceStage = SkyIslandsStageController(
        vsync: _vsync,
        singularityStore: _controller.singularityWorkspace,
        stageKey: _stageKey,
        onDropCardToComposer: handleWorkspaceQuoteCards,
      );
    } else if (!enabled && _workspaceStage != null) {
      _workspaceStage!.dispose();
      _workspaceStage = null;
    }
  }

  void collapseOverlays() => _workspaceStage?.collapseOverlays();

  void launchKnowledgeCard(
    KnowledgeCard card, {
    String? folderName,
    String? sessionTitle,
  }) {
    _workspaceStage?.launchKnowledgeCard(
      card,
      folderName: folderName,
      sessionTitle: sessionTitle,
      closeDeck: true,
    );
  }

  void handleLiftComposerDraftToStage({
    required Offset globalPos,
    required int pointerId,
    required String sessionTitle,
  }) {
    final stage = _workspaceStage;
    if (stage == null) return;
    final draftText = _composerController.textController.text.trim();
    if (draftText.isEmpty) return;

    final draftCard = WorkspaceCardItem.fromComposerDraft(
      nodeId: _nodeId,
      sessionId: _sessionId,
      sessionTitle: sessionTitle,
      draftId:
          'draft_${DateTime.now().microsecondsSinceEpoch}_${++_draftLiftSeq}',
      text: draftText,
    );
    if (draftCard == null) return;

    final lifted = stage.onLiftComposerDraft(draftCard, globalPos, pointerId);
    if (!lifted) return;

    _overlayController.collapseAll();
    _composerController.textController.clear();
    unawaited(HapticFeedback.mediumImpact());
  }

  void handleWorkspaceQuoteCards(
    List<WorkspaceCardItem> cards, {
    bool consumeFromSingularity = false,
  }) {
    if (cards.length == 1 &&
        cards.first.isComposerDraft &&
        _composerController.textController.text.trim().isEmpty) {
      final restored = cards.first.fullText.trim();
      if (restored.isNotEmpty) {
        if (consumeFromSingularity) {
          _controller.singularityWorkspace.removeCardsByIds(<String>[
            cards.first.id,
          ]);
        }
        _workspaceStage?.collapseOverlays();
        _composerController.restoreDraftText(restored);
        return;
      }
    }
    final snippet = SingularityWorkspaceController.formatCardsForQuote(
      cards,
      currentSessionId: _sessionId,
    );
    if (snippet.isEmpty) return;
    if (consumeFromSingularity) {
      _controller.singularityWorkspace.removeCardsByIds(cards.map((c) => c.id));
    }
    _workspaceStage?.collapseOverlays();
    _composerController.appendQuotedSnippet(snippet);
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

  ChatTranscriptEntryCardBuilder entryCardBuilder(
    BuildContext context, {
    required ChatSessionFrame frame,
    required ChatKnowledgeCoordinator knowledgeCoordinator,
  }) =>
      ({required entry, required showSpeakerHeader, required attachments}) =>
          buildPeelableTranscriptCard(
            context,
            frame: frame,
            knowledgeCoordinator: knowledgeCoordinator,
            entry: entry,
            showSpeakerHeader: showSpeakerHeader,
            attachments: attachments,
          );

  void Function(Offset globalPos, int pointerId)? liftDraftCallback(
    String sessionTitle,
  ) => _workspaceStage == null
      ? null
      : (pos, ptr) => handleLiftComposerDraftToStage(
          globalPos: pos,
          pointerId: ptr,
          sessionTitle: sessionTitle,
        );

  Widget buildPeelableTranscriptCard(
    BuildContext context, {
    required ChatSessionFrame frame,
    required ChatKnowledgeCoordinator knowledgeCoordinator,
    required HubRemoteTranscriptEntry entry,
    required bool showSpeakerHeader,
    required List<PdaEntryAttachmentSummary> attachments,
  }) {
    final fallbackSpeakerLabel = frame.fallbackSpeakerLabel;
    final sessionTitle = frame.title;
    final isRoomMode = frame.isRoomMode;
    final roomStyle = frame.roomStyle;
    final surface = frame.surface;
    final catalogOverlay = frame.catalogOverlay;
    final stage = _workspaceStage;
    final isRemoteNode = !_controller.isLocalNode(_nodeId);
    final mirrorWorkspace = isRemoteNode
        ? _controller.mirrorFor(_nodeId, _sessionId)?.header?.workspacePath
        : null;
    final remoteMediaContext = isRemoteNode
        ? PdaRemoteMediaContext(
            nodeId: _nodeId,
            workspacePath: mirrorWorkspace,
            cache: _controller.remoteMediaCache,
          )
        : null;
    final isAssistant = isAssistantTranscriptEntryType(entry.type);
    final isMultiBlockAssistant =
        stage != null &&
        isAssistant &&
        !entry.isStreaming &&
        parseAssistantMarkdownBlocks(
              entry.text,
              allowRelativeImages: isRemoteNode,
            ).length >
            1;

    final audioAtt = attachments.where((a) => a.isAudio).firstOrNull;
    final voiceRecord = audioAtt == null
        ? null
        : _controller.voiceStore.findByAttachment(
            voiceId: audioAtt.voiceId,
            path: audioAtt.path,
            displayName: audioAtt.displayName,
          );
    final wholeCard = stage == null
        ? null
        : WorkspaceCardItem.fromTranscriptEntry(
            nodeId: _nodeId,
            sessionId: _sessionId,
            sessionTitle: sessionTitle,
            entry: entry,
            attachments: attachments,
            voiceRecord: voiceRecord,
          );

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
              nodeId: _nodeId,
              sessionId: _sessionId,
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
      voiceRecordResolver: (att) => _controller.voiceStore.findByAttachment(
        voiceId: att.voiceId,
        path: att.path,
        displayName: att.displayName,
      ),
      voicePlaybackListenable: _controller.voicePlaybackListenable,
      onToggleVoicePlay: (voiceId, path) => unawaited(
        _controller.toggleVoicePlayback(voiceId: voiceId, localPath: path),
      ),
      onSeekVoice: (voiceId, posMs) =>
          unawaited(_controller.seekVoicePlayback(voiceId, posMs)),
      onToggleVoicePin: (voiceId) =>
          unawaited(_controller.toggleVoicePin(voiceId)),
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
      blockPeelWrapper: blockPeelWrapper,
      speakerHeaderWrapper: speakerHeaderWrapper,
      onTapLink: (url, _) => unawaited(openChatExternalUrl(context, url)),
      remoteMediaContext: remoteMediaContext,
      isRemoteSession: isRemoteNode,
      catalogMeta: catalogOverlay?.entryMeta(entry.id),
      onRequestEntryDetail: isRemoteNode
          ? () => unawaited(
              _controller.requestEntryDetail(
                nodeId: _nodeId,
                sessionId: _sessionId,
                entryId: entry.id,
              ),
            )
          : null,
      onCollapseEntryDetail: isRemoteNode
          ? () => _controller.collapseEntryDetail(
              nodeId: _nodeId,
              sessionId: _sessionId,
              entryId: entry.id,
            )
          : null,
      onRetryEntryDetail: isRemoteNode
          ? () => unawaited(
              _controller.requestEntryDetail(
                nodeId: _nodeId,
                sessionId: _sessionId,
                entryId: entry.id,
                forceRetry: true,
              ),
            )
          : null,
    );

    final annotatedCard = ChatKnowledgeAnchorDotWrapper(
      controller: _controller,
      coordinator: knowledgeCoordinator,
      entry: entry,
      sessionTitle: sessionTitle,
      child: card,
    );

    if (stage == null || wholeCard == null || isMultiBlockAssistant) {
      return annotatedCard;
    }
    return _wrapSingleCardPeel(
      stage: stage,
      cardItem: wholeCard,
      surface: surface,
      child: annotatedCard,
    );
  }

  Widget wrapScrollLockableList(
    Widget Function(ScrollPhysics? physics) builder, {
    bool alwaysScrollable = false,
  }) {
    final unlockedPhysics = alwaysScrollable
        ? const AlwaysScrollableScrollPhysics()
        : null;
    final stage = _workspaceStage;
    if (stage == null) return builder(unlockedPhysics);
    return ValueListenableBuilder<bool>(
      valueListenable: stage.scrollLockedListenable,
      builder: (_, locked, _) => builder(
        locked ? const NeverScrollableScrollPhysics() : unlockedPhysics,
      ),
    );
  }

  Widget? buildSingularitySlot({
    required ChatKnowledgeCoordinator knowledgeCoordinator,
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
              callerFolderId: knowledgeCoordinator
                  .callerFolderIdForCurrentSession(),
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
          onTap: stage.toggleDeck,
          onWhiteHoleJetPop: stage.whiteHoleJetPopLatest,
          onVacuumAllFloating: stage.vacuumAllToSingularity,
        );
      },
    );
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
  }) {
    final controllerChanged =
        controller != null && !identical(_controller, controller);
    if (controllerChanged) {
      _controller.settingsListenable.removeListener(_onWorkspaceSettingChanged);
      controller.settingsListenable.addListener(_onWorkspaceSettingChanged);
      _workspaceStage?.dispose();
      _workspaceStage = null;
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
    if (controllerChanged) {
      syncController();
    } else {
      _workspaceStage?.resetSessionStage(notify: false);
    }
  }

  void dispose() {
    _controller.settingsListenable.removeListener(_onWorkspaceSettingChanged);
    _workspaceStage?.dispose();
    _workspaceStage = null;
    _disposed = true;
  }
}

/// Hosts the chat screen's `PopScope`, `Scaffold`, and root 5-layer `Stack`
/// inside a `LayoutBuilder`, optionally binding Wave 4A 2D Spatial Workspace
/// viewport metrics, pointer tracking, physics stage overlay (Layer 4.2), and
/// Black Hole ⇄ KB Deck overlay (Layer 4.5) in exact z-order below Altitude-2
/// overlays.
final class ChatWorkspaceStageHost extends StatelessWidget {
  const ChatWorkspaceStageHost({
    super.key,
    required this.stackKey,
    required this.controller,
    required this.frame,
    required this.viewportSnapshot,
    required this.peekEnabled,
    required this.popScopeListenable,
    required this.configController,
    required this.composerController,
    required this.timelineController,
    required this.overlayController,
    required this.workspaceCoordinator,
    required this.knowledgeCoordinator,
    required this.onApplyConfigOption,
    required this.onShowMessage,
    required this.onSessionDeleted,
  });

  final GlobalKey stackKey;
  final PdaController controller;
  final ChatSessionFrame frame;
  final ChatTimelineViewportSnapshot viewportSnapshot;
  final bool peekEnabled;
  final Listenable popScopeListenable;
  final ChatSessionConfigController configController;
  final ChatComposerController composerController;
  final ChatTimelineController timelineController;
  final ChatOverlayStateController overlayController;
  final ChatWorkspaceCoordinator workspaceCoordinator;
  final ChatKnowledgeCoordinator knowledgeCoordinator;
  final Future<void> Function(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch,
  })
  onApplyConfigOption;
  final void Function(String message) onShowMessage;
  final VoidCallback onSessionDeleted;

  @override
  Widget build(BuildContext context) {
    final workspaceStage = workspaceCoordinator.stage;
    return ChatSessionPopScope(
      popScopeListenable: popScopeListenable,
      overlayController: overlayController,
      workspaceStage: workspaceStage,
      overlaysAllowed: frame.overlaysAllowed,
      child: Scaffold(
        backgroundColor: frame.surface.paperBackground,
        body: ColoredBox(
          color: frame.surface.paperBackground,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stageSize = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              workspaceStage?.updateViewport(
                size: stageSize,
                padding: MediaQuery.paddingOf(context),
                bottomDockHeight: frame.dockHeight,
                keyboardOpen: frame.keyboardOpen,
                nextWarmAccent: frame.surface.accent,
                nextFocusAccent: frame.surface.accentSecondary,
              );
              final stack = Stack(
                key: stackKey,
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: ChatTimelineCanvasStack(
                      frame: frame,
                      timelineController: timelineController,
                      overlayController: overlayController,
                      viewportSnapshot: viewportSnapshot,
                      peekEnabled: peekEnabled,
                      onCanvasTap: () {
                        FocusScope.of(context).unfocus();
                        workspaceCoordinator.collapseOverlays();
                        overlayController.collapseAll();
                      },
                    ),
                  ),
                  Positioned.fill(
                    child: ChatKnowledgeOverlayStack(
                      controller: controller,
                      frame: frame,
                      coordinator: knowledgeCoordinator,
                      timelineController: timelineController,
                      timelineItems: viewportSnapshot.timelineItems,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: ChatFloatingHeaderLayer(
                      controller: controller,
                      frame: frame,
                      configController: configController,
                      overlayController: overlayController,
                      onCollapseWorkspaceOverlays:
                          workspaceCoordinator.collapseOverlays,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ChatComposerDock.fromFrame(
                      controller: controller,
                      frame: frame,
                      composerController: composerController,
                      configController: configController,
                      overlayController: overlayController,
                      onShowMessage: onShowMessage,
                      workspaceStage: workspaceStage,
                      onApplyConfigOption: onApplyConfigOption,
                      onLiftDraftToStage: workspaceCoordinator
                          .liftDraftCallback(frame.title),
                      singularitySlot: workspaceCoordinator
                          .buildSingularitySlot(
                            knowledgeCoordinator: knowledgeCoordinator,
                            surface: frame.surface,
                            isDark: frame.isDark,
                          ),
                    ),
                  ),
                  if (workspaceStage != null)
                    Positioned.fill(
                      child: ChatWorkspacePhysicsLayer(
                        controller: controller,
                        workspaceCoordinator: workspaceCoordinator,
                        knowledgeCoordinator: knowledgeCoordinator,
                        stageController: workspaceStage,
                        surface: frame.surface,
                        isDark: frame.isDark,
                        stageSize: stageSize,
                      ),
                    ),
                  if (workspaceStage != null)
                    Positioned.fill(
                      child: ChatWorkspaceDeckLayer(
                        controller: controller,
                        sessionId: frame.sessionId,
                        workspaceCoordinator: workspaceCoordinator,
                        knowledgeCoordinator: knowledgeCoordinator,
                        stageController: workspaceStage,
                        surface: frame.surface,
                        isDark: frame.isDark,
                        stageSize: stageSize,
                        dockHeight: frame.dockHeight,
                        title: frame.title,
                      ),
                    ),
                  if (frame.overlaysAllowed)
                    Positioned.fill(
                      child: ChatAltitude2OverlaysLayer(
                        controller: controller,
                        frame: frame,
                        configController: configController,
                        composerController: composerController,
                        overlayController: overlayController,
                        mainlineEntries: viewportSnapshot.mainlineEntries,
                        onApplyConfigOption: onApplyConfigOption,
                        onSessionDeleted: onSessionDeleted,
                      ),
                    ),
                ],
              );
              if (workspaceStage == null) return stack;
              return Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: workspaceStage.onStagePointerDown,
                onPointerMove: workspaceStage.onStagePointerMove,
                onPointerUp: workspaceStage.onStagePointerUp,
                onPointerCancel: workspaceStage.onStagePointerCancel,
                child: stack,
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Layer 4.2 Spatial Workspace 2D physics field and floating capsules overlay.
final class ChatWorkspacePhysicsLayer extends StatelessWidget {
  const ChatWorkspacePhysicsLayer({
    super.key,
    required this.controller,
    required this.workspaceCoordinator,
    required this.knowledgeCoordinator,
    required this.stageController,
    required this.surface,
    required this.isDark,
    required this.stageSize,
  });

  final PdaController controller;
  final ChatWorkspaceCoordinator workspaceCoordinator;
  final ChatKnowledgeCoordinator knowledgeCoordinator;
  final SkyIslandsStageController stageController;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final Size stageSize;

  @override
  Widget build(BuildContext context) {
    return SkyIslandsPhysicsStageOverlay(
      stageController: stageController,
      surface: surface,
      isDark: isDark,
      stageSize: stageSize,
      voicePlaybackListenable: controller.voicePlaybackListenable,
      onToggleVoicePlay: (voiceId, path) => unawaited(
        controller.toggleVoicePlayback(voiceId: voiceId, localPath: path),
      ),
      onQuoteCards: workspaceCoordinator.handleWorkspaceQuoteCards,
      knowledgeService: controller.knowledgeService,
      callerFolderId: knowledgeCoordinator.callerFolderIdForCurrentSession(),
    );
  }
}

/// Layer 4.5 (Altitude 2) Scrollable Isomorphic Black Hole ⇄ KB Deck overlay.
final class ChatWorkspaceDeckLayer extends StatelessWidget {
  const ChatWorkspaceDeckLayer({
    super.key,
    required this.controller,
    required this.sessionId,
    required this.workspaceCoordinator,
    required this.knowledgeCoordinator,
    required this.stageController,
    required this.surface,
    required this.isDark,
    required this.stageSize,
    required this.dockHeight,
    required this.title,
  });

  final PdaController controller;
  final String sessionId;
  final ChatWorkspaceCoordinator workspaceCoordinator;
  final ChatKnowledgeCoordinator knowledgeCoordinator;
  final SkyIslandsStageController stageController;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final Size stageSize;
  final double dockHeight;
  final String title;

  @override
  Widget build(BuildContext context) {
    return SkyIslandsDeckOverlay(
      stageController: stageController,
      surface: surface,
      isDark: isDark,
      currentSessionId: sessionId,
      stageSize: stageSize,
      bottomClearance: dockHeight,
      onQuoteCards: (cards) => workspaceCoordinator.handleWorkspaceQuoteCards(
        cards,
        consumeFromSingularity: true,
      ),
      knowledgeService: controller.knowledgeService,
      callerFolderId: knowledgeCoordinator.callerFolderIdForCurrentSession(),
      sessionTitleResolver: knowledgeCoordinator.resolveSessionTitleForAnchor,
      onInspectKnowledgeCard: (card) => knowledgeCoordinator
          .handleInspectKnowledgeCard(context, card.id, currentTitle: title),
      onSaveEntryToKb: knowledgeCoordinator.saveSingleBlackHoleEntryToKb,
    );
  }
}
