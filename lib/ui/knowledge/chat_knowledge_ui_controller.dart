import 'package:flutter/foundation.dart' show ValueNotifier, immutable;
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../../state/pda_controller.dart';
import '../../state/singularity_workspace_controller.dart';
import 'knowledge_card_pill.dart';
import 'knowledge_floating_island.dart';
import 'knowledge_jump_breadcrumb.dart';

/// Draft payload derived locally from Black Hole collected entries for
/// zero-modal `Black Hole -> Crystallize -> KB` capture (`ADR 0016 Stage 2`).
@immutable
final class CrystallizedCardDraft {
  const CrystallizedCardDraft({
    required this.title,
    required this.summary,
    required this.anchors,
    required this.entities,
    required this.topicTags,
    this.folderId,
  });

  final String title;
  final String summary;
  final List<SourceAnchor> anchors;
  final List<String> entities;
  final List<String> topicTags;
  final String? folderId;
}

final RegExp _kBacktickEntityPattern = RegExp(r'`([A-Za-z0-9_./:-]{3,42})`');
final RegExp _kWhitespacePattern = RegExp(r'\s+');
final RegExp _kOuterPunctuationPattern = RegExp(
  r'^[\[\(\{<"]+|[\]\)\}>",.:;]+$',
);

/// Extracts concise, verbatim technical/domain entities from explicit
/// backtick-delimited spans (`ADR 0016 Stage 2`) without scraping ordinary
/// uppercase English prose.
List<String> extractVerbatimKnowledgeEntities(
  String text, {
  int maxEntities = 8,
}) {
  if (text.trim().isEmpty || maxEntities <= 0) return const <String>[];
  final found = <String>[];
  final seenLower = <String>{};

  for (final match in _kBacktickEntityPattern.allMatches(text)) {
    if (found.length >= maxEntities) break;
    final clean = (match.group(1) ?? '')
        .trim()
        .replaceAll(_kOuterPunctuationPattern, '');
    if (clean.length < 3 || clean.length > 42) continue;
    if (clean.startsWith('http://') || clean.startsWith('https://')) continue;
    if (seenLower.add(clean.toLowerCase())) {
      found.add(clean);
    }
  }
  return List<String>.unmodifiable(found);
}

/// Resolves a human-readable session title for a [SourceAnchor] across both
/// cached mirrors and connected node directories.
String? resolveKnowledgeAnchorSessionTitle(
  PdaController controller,
  String nodeId,
  String sessionId,
) {
  final mirrorTitle = controller
      .mirrorFor(nodeId, sessionId)
      ?.header
      ?.title
      .trim();
  if (mirrorTitle != null && mirrorTitle.isNotEmpty) return mirrorTitle;
  for (final node in controller.nodes) {
    for (final session in node.sessions) {
      if (session.id == sessionId) {
        final t = session.title.trim();
        if (t.isNotEmpty) return t;
      }
    }
  }
  return null;
}

/// Resolves the best target node ID for jumping to a [SourceAnchor].
String resolveKnowledgeAnchorNodeId(
  PdaController controller,
  SourceAnchor anchor, {
  String? fallbackNodeId,
}) {
  final cleanNode = anchor.nodeId.trim();
  if (cleanNode.isNotEmpty &&
      (cleanNode == fallbackNodeId || controller.nodeById(cleanNode) != null)) {
    return cleanNode;
  }
  for (final node in controller.nodes) {
    if (node.sessions.any((s) => s.id == anchor.sessionId)) {
      return node.nodeId;
    }
  }
  if (cleanNode.isNotEmpty) return cleanNode;
  if (fallbackNodeId != null && fallbackNodeId.isNotEmpty) {
    return fallbackNodeId;
  }
  return controller.nodes.isNotEmpty ? controller.nodes.first.nodeId : '';
}

/// Derives a clean, zero-modal Knowledge Card draft from Black Hole entries.
CrystallizedCardDraft? deriveCrystallizedCardDraft(
  List<SingularityCollectedEntry> entries, {
  MobileKnowledgeService? knowledgeService,
  String? fallbackNodeId,
}) {
  if (entries.isEmpty) return null;
  final members = <WorkspaceCardItem>[
    for (final entry in entries) ...entry.members,
  ];
  if (members.isEmpty) return null;

  final anchors = <SourceAnchor>[];
  final seenAnchorKeys = <String>{};
  final summaryParts = <String>[];
  final folderIds = <String?>{};
  final inheritedTags = <String>[];
  final seenTags = <String>{};

  for (final item in members) {
    final sid = item.sessionId.trim();
    if (sid.isNotEmpty) {
      final resolvedNode = item.nodeId.trim().isNotEmpty
          ? item.nodeId.trim()
          : (fallbackNodeId?.trim().isNotEmpty == true
                ? fallbackNodeId!.trim()
                : (knowledgeService?.localAnchorNodeId ?? 'local'));
      final cleanEntryId = item.entryId.trim();
      final isSessionRef =
          item.kind == WorkspaceCardKind.session ||
          cleanEntryId.isEmpty ||
          cleanEntryId == '__session__' ||
          item.isComposerDraft;
      final anchor = SourceAnchor(
        nodeId: resolvedNode,
        sessionId: sid,
        entryId: isSessionRef ? null : cleanEntryId,
      );
      if (seenAnchorKeys.add(anchor.fullKey)) {
        anchors.add(anchor);
      }

      if (knowledgeService != null) {
        final overlay = knowledgeService.findOverlayForSessionId(
          sid,
          preferredNodeId: resolvedNode,
        );
        final fId = overlay?.folderId?.trim();
        folderIds.add((fId == null || fId.isEmpty) ? null : fId);
        if (overlay != null) {
          for (final tag in overlay.topicTags) {
            if (inheritedTags.length >= 5) break;
            if (seenTags.add(tag)) {
              inheritedTags.add(tag);
            }
          }
        }
      }
    }

    final body = item.fullText.trim().isNotEmpty
        ? item.fullText.trim()
        : item.preview.trim();
    if (body.isNotEmpty) {
      final compact = body.replaceAll(_kWhitespacePattern, ' ').trim();
      final clipped = compact.length > 220
          ? '${compact.substring(0, 219).trimRight()}…'
          : compact;
      summaryParts.add(clipped);
    }
  }

  if (anchors.isEmpty) return null;

  final rawTitle = members.first.title.trim().isNotEmpty
      ? members.first.title.trim()
      : (members.first.sessionTitle.trim().isNotEmpty
            ? members.first.sessionTitle.trim()
            : 'Captured Knowledge');
  final title = rawTitle.length > 72
      ? '${rawTitle.substring(0, 71).trimRight()}…'
      : rawTitle;

  final rawSummary = summaryParts.isNotEmpty ? summaryParts.join('\n') : title;
  final summary = rawSummary.length > 900
      ? '${rawSummary.substring(0, 899).trimRight()}…'
      : rawSummary;

  final combinedText = members
      .map((m) => '${m.title}\n${m.fullText}')
      .join('\n');
  final entities = extractVerbatimKnowledgeEntities(combinedText);

  final String? resolvedFolderId = folderIds.length == 1
      ? folderIds.single
      : null;

  return CrystallizedCardDraft(
    title: title,
    summary: summary,
    anchors: List<SourceAnchor>.unmodifiable(anchors),
    entities: entities,
    topicTags: List<String>.unmodifiable(inheritedTags),
    folderId: resolvedFolderId,
  );
}

/// Screen-scoped coordinator for ADR 0016 Stage 2 mobile Knowledge UI:
/// - Compact non-chat [KnowledgeCardFeedback] pill state + 1-tap Undo
/// - Draggable 2D [KnowledgeFloatingIslandController]
/// - Bounded [KnowledgeJumpReturnStack] (shared across cross-session hops)
///
/// Strictly zero background timers or idle tickers (`ADR 0014`).
final class ChatKnowledgeUiController {
  ChatKnowledgeUiController({
    required this.knowledgeService,
    KnowledgeJumpReturnStack? sharedJumpReturnStack,
  }) : _ownsReturnStack = sharedJumpReturnStack == null,
       jumpReturnStack = sharedJumpReturnStack ?? KnowledgeJumpReturnStack() {
    knowledgeService.addListener(_onKnowledgeServiceChanged);
  }

  final MobileKnowledgeService knowledgeService;
  final bool _ownsReturnStack;
  final KnowledgeJumpReturnStack jumpReturnStack;
  final KnowledgeFloatingIslandController floatingCards =
      KnowledgeFloatingIslandController();
  final ValueNotifier<KnowledgeCardFeedback?> feedbackNotifier =
      ValueNotifier<KnowledgeCardFeedback?>(null);
  final ValueNotifier<bool> crystallizingNotifier = ValueNotifier<bool>(false);

  bool _disposed = false;

  /// Auto-clears stale undoable feedback if its patch or card was reverted
  /// elsewhere (e.g. Compaction Sheet inline Undo or Recent Reversible Changes).
  void _onKnowledgeServiceChanged() {
    if (_disposed) return;
    final feedback = feedbackNotifier.value;
    if (feedback == null || !feedback.canUndo) return;
    final patchId = feedback.patchId;
    final cardId = feedback.cardId;
    final patchMissing =
        patchId != null &&
        patchId.isNotEmpty &&
        !knowledgeService.store.peekOutbox().any((p) => p.patchId == patchId);
    final cardMissing =
        cardId != null &&
        cardId.isNotEmpty &&
        (knowledgeService.getCard(cardId)?.isDeleted ?? true);
    if (patchMissing || cardMissing) {
      feedbackNotifier.value = null;
      if (cardId != null && cardId.isNotEmpty && cardMissing) {
        floatingCards.dismissCard(cardId);
      }
    }
  }

  /// Returns `false` if [feedback] references a card outside [callerFolderId]'s
  /// `FolderScope.isolated` boundary, preventing cross-vault title leaks.
  bool isFeedbackVisibleForScope(
    KnowledgeCardFeedback feedback, {
    required String callerFolderId,
  }) {
    final cardId = feedback.cardId;
    if (cardId == null || cardId.isEmpty) return true;
    return knowledgeService.readCardWithGraph(
          cardId,
          includeEdges: false,
          includeAnchors: false,
          callerFolderId: callerFolderId,
        ) !=
        null;
  }

  void dismissFeedback() {
    if (_disposed) return;
    if (feedbackNotifier.value != null) {
      feedbackNotifier.value = null;
    }
  }

  /// Zero-modal Black Hole `◉ N` -> `Crystallize -> KB` execution.
  Future<MobileKnowledgeMutationResult> crystallizeBlackHoleEntries(
    List<SingularityCollectedEntry> entries, {
    String? fallbackNodeId,
    String? callerFolderId,
  }) async {
    if (_disposed || crystallizingNotifier.value) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: knowledgeService.currentRev,
        conflictCode: 'busy',
        error: 'Crystallization already in progress.',
      );
    }

    final draft = deriveCrystallizedCardDraft(
      entries,
      knowledgeService: knowledgeService,
      fallbackNodeId: fallbackNodeId,
    );
    if (draft == null) {
      final result = MobileKnowledgeMutationResult(
        ok: false,
        rev: knowledgeService.currentRev,
        conflictCode: 'missing_anchors',
        error: 'No crystallizable message anchors in Black Hole.',
      );
      if (!_disposed) {
        feedbackNotifier.value = KnowledgeCardFeedback(
          kind: KnowledgeCardFeedbackKind.error,
          title: 'Nothing to crystallize',
          subtitle: result.error,
        );
      }
      return result;
    }

    // Fail-closed isolation boundary enforcement: prevent crystallizing
    // isolated vault excerpts from a non-isolated screen (or vice versa).
    if (callerFolderId != null) {
      final foldersById = <String, TopicFolder>{
        for (final f in knowledgeService.listFolders(includeArchived: true))
          f.id: f,
      };
      var crossesBoundary = !areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: draft.folderId,
        foldersById: foldersById,
      );
      if (!crossesBoundary) {
        for (final anchor in draft.anchors) {
          final overlay = knowledgeService.findOverlayForSessionId(
            anchor.sessionId,
            preferredNodeId: anchor.nodeId,
          );
          final anchorFolder = overlay?.folderId?.trim();
          final normalized =
              (anchorFolder == null || anchorFolder.isEmpty)
              ? null
              : anchorFolder;
          if (!areFolderIsolationScopesCompatible(
            sourceFolderId: callerFolderId,
            targetFolderId: normalized,
            foldersById: foldersById,
          )) {
            crossesBoundary = true;
            break;
          }
        }
      }
      if (crossesBoundary) {
        final blocked = MobileKnowledgeMutationResult(
          ok: false,
          rev: knowledgeService.currentRev,
          conflictCode: 'isolation_boundary_crossed',
          error:
              'Black Hole contains entries outside the current vault scope.',
        );
        if (!_disposed) {
          feedbackNotifier.value = KnowledgeCardFeedback(
            kind: KnowledgeCardFeedbackKind.error,
            title: 'Isolated vault boundary',
            subtitle: blocked.error,
          );
        }
        return blocked;
      }
    }

    crystallizingNotifier.value = true;
    try {
      final result = await knowledgeService.crystallizeFromAnchors(
        anchors: draft.anchors,
        title: draft.title,
        summary: draft.summary,
        entities: draft.entities,
        topicTags: draft.topicTags,
        folderId: draft.folderId,
        reason: 'black_hole_crystallize',
      );
      if (_disposed) return result;
      if (result.ok) {
        final anchorCount = draft.anchors.length;
        final entityCount = draft.entities.length;
        final subtitleParts = <String>[
          '$anchorCount anchor${anchorCount == 1 ? '' : 's'}',
          if (entityCount > 0)
            '$entityCount entit${entityCount == 1 ? 'y' : 'ies'}',
          if (draft.folderId != null)
            knowledgeService.getFolder(draft.folderId!)?.name ?? 'Filed',
        ];
        feedbackNotifier.value = KnowledgeCardFeedback(
          kind: KnowledgeCardFeedbackKind.crystallized,
          title: draft.title,
          subtitle: subtitleParts.join(' · '),
          cardId: result.entityId,
          patchId: result.patchId,
          canUndo: result.patchId != null && result.patchId!.isNotEmpty,
        );
      } else {
        feedbackNotifier.value = KnowledgeCardFeedback(
          kind: KnowledgeCardFeedbackKind.error,
          title: result.conflictCode == 'isolation_boundary_crossed'
              ? 'Isolated vault boundary'
              : 'Crystallize blocked',
          subtitle: result.error ?? result.conflictCode,
        );
      }
      return result;
    } finally {
      if (!_disposed) {
        crystallizingNotifier.value = false;
      }
    }
  }

  /// Displays a compact non-chat pill for a Stage 2 Auto-MOC / consolidation
  /// pass with 1-tap Undo.
  void showConsolidationFeedback(MobileKbConsolidationOutcome outcome) {
    if (_disposed) return;
    if (!outcome.result.ok) {
      feedbackNotifier.value = KnowledgeCardFeedback(
        kind: KnowledgeCardFeedbackKind.error,
        title: 'Consolidation blocked',
        subtitle: outcome.result.error ?? outcome.result.conflictCode,
      );
      return;
    }
    final mocCount = outcome.report.createdMocIds.length;
    final attachedCount = outcome.report.attachedCardIds.length;
    final firstCardId = outcome.report.createdMocIds.isNotEmpty
        ? outcome.report.createdMocIds.first
        : outcome.result.entityId;
    final firstTitle = (firstCardId != null && firstCardId.isNotEmpty)
        ? (knowledgeService.getCard(firstCardId)?.title ??
              'Auto-MOC consolidated')
        : 'Knowledge graph consolidated';
    feedbackNotifier.value = KnowledgeCardFeedback(
      kind: mocCount > 0
          ? KnowledgeCardFeedbackKind.autoMoc
          : KnowledgeCardFeedbackKind.consolidated,
      title: firstTitle,
      subtitle:
          '$mocCount Auto-MOC${mocCount == 1 ? '' : 's'} · '
          '$attachedCount link${attachedCount == 1 ? '' : 's'}',
      cardId: firstCardId,
      patchId: outcome.result.patchId,
      canUndo:
          outcome.result.patchId != null && outcome.result.patchId!.isNotEmpty,
    );
  }

  /// Reverts the active feedback's reversible patch in 1 tap.
  MobileKnowledgeMutationResult? undoActiveFeedback({String? callerFolderId}) {
    if (_disposed) return null;
    final feedback = feedbackNotifier.value;
    final patchId = feedback?.patchId;
    if (feedback == null || patchId == null || patchId.isEmpty) {
      return null;
    }
    final result = knowledgeService.undoPatch(
      targetPatchId: patchId,
      callerFolderId: callerFolderId,
    );
    if (_disposed) return result;
    if (result.ok) {
      final cardId = feedback.cardId;
      if (cardId != null && cardId.isNotEmpty) {
        floatingCards.dismissCard(cardId);
      }
      feedbackNotifier.value = null;
    } else {
      feedbackNotifier.value = KnowledgeCardFeedback(
        kind: KnowledgeCardFeedbackKind.error,
        title: 'Undo unavailable',
        subtitle: result.error ?? result.conflictCode,
      );
    }
    return result;
  }

  void dispose() {
    _disposed = true;
    knowledgeService.removeListener(_onKnowledgeServiceChanged);
    feedbackNotifier.dispose();
    crystallizingNotifier.dispose();
    floatingCards.dispose();
    if (_ownsReturnStack) {
      jumpReturnStack.dispose();
    }
  }
}
