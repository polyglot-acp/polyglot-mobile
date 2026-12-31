import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../../state/pda_controller.dart';
import '../knowledge/chat_knowledge_ui_controller.dart';
import '../knowledge/knowledge_card_pill.dart';
import '../knowledge/knowledge_card_sheet.dart';
import '../knowledge/knowledge_jump_breadcrumb.dart';
import '../knowledge/knowledge_semantic_scrubber.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../workspace/sky_islands_models.dart';
import 'chat_session_host_scope.dart';
import 'chat_timeline_controller.dart';
import 'chat_timeline_models.dart';

final RegExp _kScrubberWhitespacePattern = RegExp(r'\s+');

/// Route factory callback injected by `ChatScreen` so `lib/ui/chat/` never
/// imports `chat_screen.dart`.
typedef ChatKnowledgeSessionRouteBuilder = Route<void> Function({
  required PdaController controller,
  required String nodeId,
  required String sessionId,
  String? initialAnchorEntryId,
  KnowledgeJumpReturnStack? jumpReturnStack,
});

/// Coordinates ADR 0016 Stage 2 Spatial Navigation Closed Loop, Black Hole
/// `Crystallize -> KB`, Floating Knowledge Islands tear-off, Invisible Semantic
/// Scrubber landmarks, and Jump Return Breadcrumb state for a chat session.
final class ChatKnowledgeCoordinator {
  ChatKnowledgeCoordinator({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
    required this._timelineController,
    required this._buildSessionRoute,
    required this._onCollapseWorkspaceOverlays,
    required this._onLaunchKnowledgeCard,
    String? initialAnchorEntryId,
    KnowledgeJumpReturnStack? sharedJumpReturnStack,
  }) {
    _knowledgeUi = ChatKnowledgeUiController(
      knowledgeService: _controller.knowledgeService,
      sharedJumpReturnStack: sharedJumpReturnStack,
    );
    _controller.knowledgeService.addListener(_onKnowledgeServiceChanged);
    armInitialAnchorJump(initialAnchorEntryId);
  }

  PdaController _controller;
  String _nodeId;
  String _sessionId;
  final ChatTimelineController _timelineController;
  final ChatKnowledgeSessionRouteBuilder _buildSessionRoute;
  final VoidCallback _onCollapseWorkspaceOverlays;
  final void Function(
    KnowledgeCard card, {
    String? folderName,
    String? sessionTitle,
  })
  _onLaunchKnowledgeCard;

  late ChatKnowledgeUiController _knowledgeUi;
  String? _pendingInitialAnchorEntryId;
  bool _initialAnchorJumpScheduled = false;
  bool _disposed = false;

  int _knowledgeRevision = 0;
  int _landmarkBuildCount = 0;
  List<SemanticScrubberLandmark>? _cachedLandmarks;
  List<ChatTimelineItem>? _cachedLandmarksItemsRef;
  int _cachedLandmarksItemsLength = -1;
  bool _cachedLandmarksControllerOwned = false;
  int _cachedTimelineFullRebuildCount = -1;
  int _cachedSettledPrefixItemCount = -1;
  List<_TimelineItemLandmarkSignature> _cachedTailSignatures =
      const <_TimelineItemLandmarkSignature>[];
  int _cachedLandmarksKnowledgeRevision = -1;
  int _cachedLandmarksKbRev = -1;
  String _cachedLandmarksCallerFolderId = '';

  ChatKnowledgeUiController get knowledgeUi => _knowledgeUi;

  @visibleForTesting
  int get debugLandmarkBuildCount => _landmarkBuildCount;

  void _onKnowledgeServiceChanged() {
    _knowledgeRevision++;
  }

  void _invalidateLandmarkCache() {
    _cachedLandmarks = null;
    _cachedLandmarksItemsRef = null;
    _cachedLandmarksItemsLength = -1;
    _cachedLandmarksControllerOwned = false;
    _cachedTimelineFullRebuildCount = -1;
    _cachedSettledPrefixItemCount = -1;
    _cachedTailSignatures = const <_TimelineItemLandmarkSignature>[];
    _cachedLandmarksKnowledgeRevision = -1;
    _cachedLandmarksKbRev = -1;
    _cachedLandmarksCallerFolderId = '';
  }

  ChatSessionJumpContext readJumpContext() => (
    returnStack: _knowledgeUi.jumpReturnStack,
    scrollOffset: _timelineController.currentScrollOffset,
  );

  void restoreJumpOrigin({double? scrollOffset, String? entryId}) {
    if (_disposed) return;
    final cleanEntryId = entryId?.trim();
    if (cleanEntryId != null && cleanEntryId.isNotEmpty) {
      if (_timelineController.scrollToEntryId(cleanEntryId)) return;
    }
    if (scrollOffset != null) {
      _timelineController.restoreScrollOffset(scrollOffset);
    }
  }

  void armInitialAnchorJump(String? initialAnchorEntryId) {
    final targetEntryId = initialAnchorEntryId?.trim();
    _pendingInitialAnchorEntryId =
        (targetEntryId != null && targetEntryId.isNotEmpty)
        ? targetEntryId
        : null;
    if (_pendingInitialAnchorEntryId != null &&
        _timelineController.cachedTimelineItems.isNotEmpty) {
      final hasMore =
          _controller.mirrorFor(_nodeId, _sessionId)?.hasMoreBefore ?? false;
      consumePendingInitialAnchorJump(
        _timelineController.cachedTimelineItems,
        hasMoreBefore: hasMore,
      );
    }
  }

  void consumePendingInitialAnchorJump(
    List<ChatTimelineItem> items, {
    required bool hasMoreBefore,
  }) {
    final pending = _pendingInitialAnchorEntryId;
    if (pending == null || items.isEmpty || _initialAnchorJumpScheduled) {
      return;
    }
    _initialAnchorJumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialAnchorJumpScheduled = false;
      if (_disposed) return;
      final currentPending = _pendingInitialAnchorEntryId;
      if (currentPending == null) return;
      final jumped = _timelineController.scrollToEntryId(currentPending);
      if (jumped || !hasMoreBefore) {
        _pendingInitialAnchorEntryId = null;
      }
    });
  }

  String callerFolderIdForCurrentSession() {
    final overlay = _controller.knowledgeService.findOverlayForSessionId(
      _sessionId,
      preferredNodeId: _nodeId,
    );
    final folderId = overlay?.folderId?.trim();
    return (folderId != null && folderId.isNotEmpty) ? folderId : '';
  }

  String? resolveSessionTitleForAnchor(String nodeId, String sessionId) =>
      resolveKnowledgeAnchorSessionTitle(_controller, nodeId, sessionId);

  String resolveNodeIdForAnchor(SourceAnchor anchor) =>
      resolveKnowledgeAnchorNodeId(
        _controller,
        anchor,
        fallbackNodeId: _nodeId,
      );

  Future<MobileKnowledgeMutationResult?> saveSingleBlackHoleEntryToKb(
    SingularityCollectedEntry entry,
  ) => _knowledgeUi.crystallizeBlackHoleEntries(
    <SingularityCollectedEntry>[entry],
    fallbackNodeId: _nodeId,
    callerFolderId: callerFolderIdForCurrentSession(),
  );

  void handleInspectKnowledgeCard(
    BuildContext context,
    String cardId, {
    required String currentTitle,
  }) {
    final navigator = Navigator.of(context);
    FocusScope.of(context).unfocus();
    _onCollapseWorkspaceOverlays();
    unawaited(
      showKnowledgeCardSheet(
        context,
        knowledgeService: _controller.knowledgeService,
        cardId: cardId,
        callerFolderId: callerFolderIdForCurrentSession(),
        sessionTitleResolver: resolveSessionTitleForAnchor,
        onJumpToAnchor: (anchor) => handleJumpToSourceAnchor(
          navigator,
          anchor,
          currentTitle: currentTitle,
        ),
        onTearOffToFloatingIsland: handleTearOffKnowledgeCard,
      ),
    );
  }

  void handleTearOffKnowledgeCard(KnowledgeCard card) {
    final kbService = _controller.knowledgeService;
    final folder = (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? kbService.getFolder(card.folderId!.trim())
        : null;
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final sessionTitle = firstAnchor == null
        ? null
        : resolveSessionTitleForAnchor(
            firstAnchor.nodeId,
            firstAnchor.sessionId,
          );
    _onLaunchKnowledgeCard(
      card,
      folderName: folder?.name,
      sessionTitle: sessionTitle,
    );
  }

  String? anchoredKnowledgeCardIdForEntry(String entryId) {
    final cleanId = entryId.trim();
    if (cleanId.isEmpty) return null;
    final kbService = _controller.knowledgeService;
    final callerFolderId = callerFolderIdForCurrentSession();
    final cards = kbService.listCardsForSession(_sessionId);
    for (final card in cards) {
      final matchesEntry = card.anchors.any(
        (anchor) =>
            anchor.sessionId == _sessionId && anchor.entryId?.trim() == cleanId,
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

  void handleJumpToSourceAnchor(
    NavigatorState navigator,
    SourceAnchor anchor, {
    required String currentTitle,
  }) {
    final currentOffset = _timelineController.currentScrollOffset;

    if (anchor.sessionId == _sessionId) {
      _knowledgeUi.jumpReturnStack.push(
        KnowledgeJumpOrigin(
          nodeId: _nodeId,
          sessionId: _sessionId,
          sessionTitle: currentTitle,
          scrollOffset: currentOffset,
        ),
      );
      _timelineController.scrollToEntryId(anchor.entryId);
      return;
    }

    if (!navigator.mounted) return;

    final token = _knowledgeUi.jumpReturnStack.allocateJumpToken();
    _knowledgeUi.jumpReturnStack.push(
      KnowledgeJumpOrigin(
        nodeId: _nodeId,
        sessionId: _sessionId,
        sessionTitle: currentTitle,
        scrollOffset: currentOffset,
        jumpToken: token,
      ),
    );

    final targetNodeId = resolveNodeIdForAnchor(anchor);
    final mirror = _controller.mirrorFor(targetNodeId, anchor.sessionId);
    if (mirror == null || mirror.entries.isEmpty) {
      _controller.subscribeSession(
        targetNodeId,
        anchor.sessionId,
        trigger: HubSubscribeTrigger.manual,
      );
    }
    unawaited(
      navigator
          .push(
            _buildSessionRoute(
              controller: _controller,
              nodeId: targetNodeId,
              sessionId: anchor.sessionId,
              initialAnchorEntryId: anchor.entryId,
              jumpReturnStack: _knowledgeUi.jumpReturnStack,
            ),
          )
          .whenComplete(() {
            _knowledgeUi.jumpReturnStack.unwindToToken(token);
          }),
    );
  }

  void handleReturnToJumpOrigin(
    BuildContext context,
    KnowledgeJumpOrigin origin,
  ) {
    if (origin.sessionId == _sessionId) {
      if (_timelineController.scrollController.hasClients) {
        _timelineController.restoreScrollOffset(origin.scrollOffset);
      } else {
        _timelineController.scrollToEntryId(origin.entryId);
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
        _buildSessionRoute(
          controller: _controller,
          nodeId: origin.nodeId,
          sessionId: origin.sessionId,
          initialAnchorEntryId: origin.entryId,
          jumpReturnStack: _knowledgeUi.jumpReturnStack,
        ),
      ),
    );
  }

  static String? _formatScrubberTimestamp(DateTime? timestamp) {
    if (timestamp == null) return null;
    final local = timestamp.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  bool _canReuseCachedLandmarks(
    List<ChatTimelineItem> items, {
    required int kbRev,
    required String callerFolderId,
    required bool isControllerOwned,
    required int fullRebuildCount,
    required int settledPrefixItemCount,
  }) {
    if (_cachedLandmarks == null) return false;
    if (_cachedLandmarksKnowledgeRevision != _knowledgeRevision ||
        _cachedLandmarksKbRev != kbRev ||
        _cachedLandmarksCallerFolderId != callerFolderId) {
      return false;
    }
    if (identical(items, _cachedLandmarksItemsRef)) {
      return true;
    }
    // Only reuse across distinct List allocations when backed by
    // ChatTimelineController's verified immutable settled prefix cache:
    // fullRebuildCount and settledPrefixItemCount must be unchanged and EVERY
    // item in the active tail [settledPrefixItemCount .. items.length - 1]
    // must match its landmark signature. Arbitrary external lists never assume
    // interior items are unchanged.
    if (!isControllerOwned || !_cachedLandmarksControllerOwned) {
      return false;
    }
    if (items.length != _cachedLandmarksItemsLength ||
        fullRebuildCount != _cachedTimelineFullRebuildCount ||
        settledPrefixItemCount != _cachedSettledPrefixItemCount ||
        settledPrefixItemCount <= 0 ||
        settledPrefixItemCount > items.length) {
      return false;
    }
    final expectedTailLen = items.length - settledPrefixItemCount;
    if (_cachedTailSignatures.length != expectedTailLen) {
      return false;
    }
    for (var offset = 0; offset < expectedTailLen; offset++) {
      if (!_cachedTailSignatures[offset].matchesItem(
        items[settledPrefixItemCount + offset],
      )) {
        return false;
      }
    }
    return true;
  }

  static List<_TimelineItemLandmarkSignature> _captureTailSignatures(
    List<ChatTimelineItem> items,
    int settledPrefixItemCount,
  ) {
    if (settledPrefixItemCount <= 0 || settledPrefixItemCount >= items.length) {
      return const <_TimelineItemLandmarkSignature>[];
    }
    return <_TimelineItemLandmarkSignature>[
      for (var i = settledPrefixItemCount; i < items.length; i++)
        _TimelineItemLandmarkSignature.fromItem(items[i]),
    ];
  }

  List<SemanticScrubberLandmark> buildSemanticScrubberLandmarks(
    List<ChatTimelineItem> items,
  ) {
    if (items.isEmpty) {
      _invalidateLandmarkCache();
      return const <SemanticScrubberLandmark>[];
    }
    final kbService = _controller.knowledgeService;
    final kbRev = kbService.currentRev;
    final callerFolderId = callerFolderIdForCurrentSession();
    final isControllerOwned = identical(
      items,
      _timelineController.cachedTimelineItems,
    );
    final builder = _timelineController.timelineBuilder;
    final fullRebuildCount = builder.fullRebuildCount;
    final settledPrefixItemCount = builder.settledPrefixItemCount;
    if (_canReuseCachedLandmarks(
      items,
      kbRev: kbRev,
      callerFolderId: callerFolderId,
      isControllerOwned: isControllerOwned,
      fullRebuildCount: fullRebuildCount,
      settledPrefixItemCount: settledPrefixItemCount,
    )) {
      _cachedLandmarksItemsRef = items;
      return _cachedLandmarks!;
    }

    final landmarks = <SemanticScrubberLandmark>[];
    final entryFractions = <String, double>{};
    final denom = items.length <= 1 ? 1.0 : (items.length - 1).toDouble();

    for (var i = 0; i < items.length; i++) {
      final fraction = (i / denom).clamp(0.0, 1.0).toDouble();
      final item = items[i];
      switch (item) {
        case ChatEntryTimelineItem(:final row):
          entryFractions[row.entry.id] = fraction;
          if ((row.entry.type == 'user_prompt' || row.entry.type == 'user') &&
              row.entry.turnMeta?.isHost != true) {
            final clean = row.entry.text
                .replaceAll(_kScrubberWhitespacePattern, ' ')
                .trim();
            final label = clean.isEmpty
                ? 'Message'
                : (clean.length > 26 ? '${clean.substring(0, 25)}…' : clean);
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
        case ChatActivityGroupTimelineItem(:final entries):
          for (final e in entries) {
            entryFractions[e.id] = fraction;
          }
        case ChatRoomActionGroupTimelineItem(:final entries):
          for (final e in entries) {
            entryFractions[e.id] = fraction;
          }
        case ChatBranchStripTimelineItem(:final anchorEntryId):
          if (anchorEntryId.isNotEmpty) {
            entryFractions.putIfAbsent(anchorEntryId, () => fraction);
          }
        case ChatChildCompletionTimelineItem():
          break;
        case ChatHostTurnPillTimelineItem(:final entries):
          for (final e in entries) {
            entryFractions[e.id] = fraction;
          }
      }
    }

    final anchoredCards = kbService.listCardsForSession(_sessionId);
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
        if (anchor.sessionId != _sessionId) continue;
        final eid = anchor.entryId?.trim();
        if (eid != null && entryFractions.containsKey(eid)) {
          matchedFraction = entryFractions[eid];
          matchedEntryId = eid;
          break;
        }
      }
      // Never plot unanchored / unloaded knowledge cards at a fake 0.5 position.
      if (matchedFraction == null || matchedEntryId == null) {
        continue;
      }
      final updatedAt = card.updatedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(card.updatedAtMs)
          : null;
      landmarks.add(
        SemanticScrubberLandmark(
          fraction: matchedFraction,
          kind: SemanticScrubberLandmarkKind.knowledgeCard,
          label: card.title,
          entryId: matchedEntryId,
          cardId: card.id,
          timestampLabel: _formatScrubberTimestamp(updatedAt),
        ),
      );
    }

    landmarks.sort((a, b) => a.fraction.compareTo(b.fraction));
    final built = List<SemanticScrubberLandmark>.unmodifiable(landmarks);
    _landmarkBuildCount++;
    _cachedLandmarks = built;
    _cachedLandmarksItemsRef = items;
    _cachedLandmarksItemsLength = items.length;
    _cachedLandmarksControllerOwned = isControllerOwned;
    _cachedTimelineFullRebuildCount = isControllerOwned ? fullRebuildCount : -1;
    _cachedSettledPrefixItemCount = isControllerOwned
        ? settledPrefixItemCount
        : -1;
    _cachedTailSignatures = isControllerOwned
        ? _captureTailSignatures(items, settledPrefixItemCount)
        : const <_TimelineItemLandmarkSignature>[];
    _cachedLandmarksKnowledgeRevision = _knowledgeRevision;
    _cachedLandmarksKbRev = kbRev;
    _cachedLandmarksCallerFolderId = callerFolderId;
    return built;
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
    String? initialAnchorEntryId,
    KnowledgeJumpReturnStack? sharedJumpReturnStack,
  }) {
    final controllerChanged =
        controller != null && !identical(_controller, controller);
    if (controllerChanged) {
      _controller.knowledgeService.removeListener(_onKnowledgeServiceChanged);
      _knowledgeUi.dispose();
      _controller = controller;
      _controller.knowledgeService.addListener(_onKnowledgeServiceChanged);
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
    _invalidateLandmarkCache();
    if (controllerChanged) {
      _knowledgeUi = ChatKnowledgeUiController(
        knowledgeService: _controller.knowledgeService,
        sharedJumpReturnStack: sharedJumpReturnStack,
      );
      armInitialAnchorJump(initialAnchorEntryId);
    } else {
      _knowledgeUi.dismissFeedback();
      armInitialAnchorJump(initialAnchorEntryId);
    }
  }

  void dispose() {
    _disposed = true;
    _controller.knowledgeService.removeListener(_onKnowledgeServiceChanged);
    _invalidateLandmarkCache();
    _knowledgeUi.dispose();
  }
}

final class _TimelineItemLandmarkSignature {
  const _TimelineItemLandmarkSignature({
    required this.stableId,
    required this.isUserTurn,
    this.userEntryRef,
    this.groupLength = 0,
    this.groupFirstId,
    this.groupLastId,
  });

  factory _TimelineItemLandmarkSignature.fromItem(ChatTimelineItem item) =>
      switch (item) {
        ChatEntryTimelineItem(:final row) =>
          ((row.entry.type == 'user_prompt' || row.entry.type == 'user') &&
                  row.entry.turnMeta?.isHost != true)
              ? _TimelineItemLandmarkSignature(
                  stableId: item.stableId,
                  isUserTurn: true,
                  userEntryRef: row.entry,
                )
              : _TimelineItemLandmarkSignature(
                  stableId: item.stableId,
                  isUserTurn: false,
                ),
        ChatActivityGroupTimelineItem(:final entries) =>
          _TimelineItemLandmarkSignature(
            stableId: item.stableId,
            isUserTurn: false,
            groupLength: entries.length,
            groupFirstId: entries.isEmpty ? null : entries.first.id,
            groupLastId: entries.isEmpty ? null : entries.last.id,
          ),
        ChatRoomActionGroupTimelineItem(:final entries) =>
          _TimelineItemLandmarkSignature(
            stableId: item.stableId,
            isUserTurn: false,
            groupLength: entries.length,
            groupFirstId: entries.isEmpty ? null : entries.first.id,
            groupLastId: entries.isEmpty ? null : entries.last.id,
          ),
        ChatBranchStripTimelineItem() || ChatChildCompletionTimelineItem() =>
          _TimelineItemLandmarkSignature(
            stableId: item.stableId,
            isUserTurn: false,
          ),
        ChatHostTurnPillTimelineItem(:final entries) =>
          _TimelineItemLandmarkSignature(
            stableId: item.stableId,
            isUserTurn: false,
            groupLength: entries.length,
            groupFirstId: entries.isEmpty ? null : entries.first.id,
            groupLastId: entries.isEmpty ? null : entries.last.id,
          ),
      };

  final String stableId;
  final bool isUserTurn;
  final HubRemoteTranscriptEntry? userEntryRef;
  final int groupLength;
  final String? groupFirstId;
  final String? groupLastId;

  bool matchesItem(ChatTimelineItem item) => switch (item) {
    ChatEntryTimelineItem(:final row) =>
      ((row.entry.type == 'user_prompt' || row.entry.type == 'user') &&
              row.entry.turnMeta?.isHost != true)
          ? (isUserTurn &&
                stableId == item.stableId &&
                identical(userEntryRef, row.entry))
          : (!isUserTurn && stableId == item.stableId && groupLength == 0),
    ChatActivityGroupTimelineItem(:final entries) =>
      !isUserTurn &&
          stableId == item.stableId &&
          groupLength == entries.length &&
          groupFirstId == (entries.isEmpty ? null : entries.first.id) &&
          groupLastId == (entries.isEmpty ? null : entries.last.id),
    ChatRoomActionGroupTimelineItem(:final entries) =>
      !isUserTurn &&
          stableId == item.stableId &&
          groupLength == entries.length &&
          groupFirstId == (entries.isEmpty ? null : entries.first.id) &&
          groupLastId == (entries.isEmpty ? null : entries.last.id),
    ChatBranchStripTimelineItem() || ChatChildCompletionTimelineItem() =>
      !isUserTurn && stableId == item.stableId && groupLength == 0,
    ChatHostTurnPillTimelineItem(:final entries) =>
      !isUserTurn &&
          stableId == item.stableId &&
          groupLength == entries.length &&
          groupFirstId == (entries.isEmpty ? null : entries.first.id) &&
          groupLastId == (entries.isEmpty ? null : entries.last.id),
  };
}

/// Decorates a transcript entry card with a subtle gold knowledge star dot when
/// a visible KB card is anchored to [entry].
final class ChatKnowledgeAnchorDotWrapper extends StatelessWidget {
  const ChatKnowledgeAnchorDotWrapper({
    super.key,
    required this.controller,
    required this.coordinator,
    required this.entry,
    required this.sessionTitle,
    required this.child,
  });

  final PdaController controller;
  final ChatKnowledgeCoordinator coordinator;
  final HubRemoteTranscriptEntry entry;
  final String sessionTitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final starGold = isDark ? const Color(0xFFE5BE6B) : const Color(0xFFB8862B);
    return ListenableBuilder(
      listenable: controller.knowledgeService,
      builder: (context, innerChild) {
        final anchoredCardId = coordinator.anchoredKnowledgeCardIdForEntry(
          entry.id,
        );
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
                    onTap: () => coordinator.handleInspectKnowledgeCard(
                      context,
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
}

/// Transient jump return breadcrumb and undoable KB feedback pill beneath
/// `ChatFloatingHeader` (0 dp at rest).
final class ChatKnowledgeHeaderFeedbackStack extends StatelessWidget {
  const ChatKnowledgeHeaderFeedbackStack({
    super.key,
    required this.coordinator,
    required this.sessionId,
    required this.surface,
    required this.isRoomMode,
    required this.title,
  });

  final ChatKnowledgeCoordinator coordinator;
  final String sessionId;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final String title;

  @override
  Widget build(BuildContext context) {
    final knowledgeUi = coordinator.knowledgeUi;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListenableBuilder(
          listenable: knowledgeUi.jumpReturnStack,
          builder: (context, _) {
            if (knowledgeUi.jumpReturnStack.isEmpty) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 6),
              child: KnowledgeJumpBreadcrumb(
                returnStack: knowledgeUi.jumpReturnStack,
                currentSessionId: sessionId,
                surface: surface,
                isRoomMode: isRoomMode,
                onReturnToOrigin: (origin) =>
                    coordinator.handleReturnToJumpOrigin(context, origin),
              ),
            );
          },
        ),
        ValueListenableBuilder<KnowledgeCardFeedback?>(
          valueListenable: knowledgeUi.feedbackNotifier,
          builder: (context, feedback, _) {
            final callerFolderId = coordinator
                .callerFolderIdForCurrentSession();
            if (feedback == null ||
                !knowledgeUi.isFeedbackVisibleForScope(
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
                onDismiss: knowledgeUi.dismissFeedback,
                onUndo: feedback.canUndo
                    ? () => knowledgeUi.undoActiveFeedback(
                        callerFolderId: callerFolderId,
                      )
                    : null,
                onInspect:
                    (feedback.cardId != null && feedback.cardId!.isNotEmpty)
                    ? () => coordinator.handleInspectKnowledgeCard(
                        context,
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
}

/// Layer 2 self-contained knowledge overlay stack pairing the Invisible
/// Semantic Scrubber rail and the top jump-return / crystallization feedback
/// stack in exact z-order without intercepting empty canvas taps.
final class ChatKnowledgeOverlayStack extends StatelessWidget {
  const ChatKnowledgeOverlayStack({
    super.key,
    required this.controller,
    required this.frame,
    required this.coordinator,
    required this.timelineController,
    required this.timelineItems,
  });

  final PdaController controller;
  final ChatSessionFrame frame;
  final ChatKnowledgeCoordinator coordinator;
  final ChatTimelineController timelineController;
  final List<ChatTimelineItem> timelineItems;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (timelineItems.isNotEmpty)
          Positioned(
            right: 2.0,
            top: frame.topClearance + 28.0,
            bottom: frame.bottomClearance + 54.0,
            child: ChatKnowledgeScrubberLayer(
              controller: controller,
              coordinator: coordinator,
              timelineController: timelineController,
              surface: frame.surface,
              isDark: frame.isDark,
              timelineItems: timelineItems,
            ),
          ),
        if (frame.overlaysAllowed)
          Positioned(
            left: 14,
            right: 14,
            top: frame.topClearance - 2.0,
            child: ChatKnowledgeHeaderFeedbackStack(
              coordinator: coordinator,
              sessionId: frame.sessionId,
              surface: frame.surface,
              isRoomMode: frame.isRoomMode,
              title: frame.title,
            ),
          ),
      ],
    );
  }
}

/// Layer 2.5 Invisible Semantic Scrubber rail bound to knowledge landmarks.
final class ChatKnowledgeScrubberLayer extends StatelessWidget {
  const ChatKnowledgeScrubberLayer({
    super.key,
    required this.controller,
    required this.coordinator,
    required this.timelineController,
    required this.surface,
    required this.isDark,
    required this.timelineItems,
  });

  final PdaController controller;
  final ChatKnowledgeCoordinator coordinator;
  final ChatTimelineController timelineController;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final List<ChatTimelineItem> timelineItems;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.knowledgeService,
      builder: (context, _) {
        final landmarks = coordinator.buildSemanticScrubberLandmarks(
          timelineItems,
        );
        return KnowledgeSemanticScrubber(
          scrollController: timelineController.scrollController,
          landmarks: landmarks,
          surface: surface,
          isDark: isDark,
          scrubOnlyOnRelease: true,
          onScrubToFraction: timelineController.scrubToFraction,
          onJumpToLandmark: (landmark) {
            final entryId = landmark.entryId;
            if (entryId == null || entryId.isEmpty) return false;
            return timelineController.scrollToEntryId(entryId);
          },
        );
      },
    );
  }
}
