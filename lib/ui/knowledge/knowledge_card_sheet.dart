import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import '../widgets/assistant_markdown_blocks.dart';
import '../widgets/room_style.dart';
import 'knowledge_folder_sheet.dart';
import 'knowledge_sheet_widgets.dart';

/// Human-friendly label for a [KnowledgeCardKind].
String labelForKnowledgeCardKind(KnowledgeCardKind kind) => switch (kind) {
  KnowledgeCardKind.atomic => 'Note',
  KnowledgeCardKind.moc => 'Overview',
};

/// Human-friendly label for a directional [KnowledgeEdgeKind].
String labelForKnowledgeEdgeKind(KnowledgeEdgeKind kind) => switch (kind) {
  KnowledgeEdgeKind.belongsToMoc => 'Part of overview',
  KnowledgeEdgeKind.relatedTo => 'Related to',
  KnowledgeEdgeKind.supersedes => 'Updates',
  KnowledgeEdgeKind.contradicts => 'Contrasts with',
};

/// Formats a clean human-readable label for a [SourceAnchor].
///
/// By default returns the resolved session title (falling back to
/// [SourceAnchor.sessionId]) without raw `#entry_id` noise. Set
/// [includeEntryRef] to `true` when displaying disambiguated entry references.
String formatSourceAnchorLabel(
  SourceAnchor anchor, {
  String? Function(String nodeId, String sessionId)? sessionTitleResolver,
  bool includeEntryRef = false,
}) {
  final resolvedTitle = sessionTitleResolver
      ?.call(anchor.nodeId, anchor.sessionId)
      ?.trim();
  final base = (resolvedTitle != null && resolvedTitle.isNotEmpty)
      ? resolvedTitle
      : anchor.sessionId;
  if (!includeEntryRef) return base;
  final entryId = anchor.entryId?.trim();
  if (entryId != null && entryId.isNotEmpty) {
    final shortEntry = entryId.length > 14
        ? '${entryId.substring(0, 14)}…'
        : entryId;
    return '$base · $shortEntry';
  }
  return base;
}

/// Opens the Editorial Knowledge Card reader sheet on the root navigator with
/// SafeArea clearance so it never collides with floating chat headers.
Future<void> showKnowledgeCardSheet(
  BuildContext context, {
  required MobileKnowledgeService knowledgeService,
  required String cardId,
  String? callerFolderId,
  String? Function(String nodeId, String sessionId)? sessionTitleResolver,
  ValueChanged<SourceAnchor>? onJumpToAnchor,
  ValueChanged<KnowledgeCard>? onTearOffToFloatingIsland,
}) {
  return showAerospaceSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    maxHeightFactor: 0.86,
    builder: (sheetCtx) => _KnowledgeCardSheetBody(
      knowledgeService: knowledgeService,
      initialCardId: cardId,
      callerFolderId: callerFolderId,
      sessionTitleResolver: sessionTitleResolver,
      onJumpToAnchor: onJumpToAnchor,
      onTearOffToFloatingIsland: onTearOffToFloatingIsland,
    ),
  );
}

final class _KnowledgeCardSheetBody extends StatefulWidget {
  const _KnowledgeCardSheetBody({
    required this.knowledgeService,
    required this.initialCardId,
    this.callerFolderId,
    this.sessionTitleResolver,
    this.onJumpToAnchor,
    this.onTearOffToFloatingIsland,
  });

  final MobileKnowledgeService knowledgeService;
  final String initialCardId;
  final String? callerFolderId;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final ValueChanged<SourceAnchor>? onJumpToAnchor;
  final ValueChanged<KnowledgeCard>? onTearOffToFloatingIsland;

  @override
  State<_KnowledgeCardSheetBody> createState() =>
      _KnowledgeCardSheetBodyState();
}

final class _KnowledgeCardSheetBodyState
    extends State<_KnowledgeCardSheetBody> {
  final List<String> _historyStack = <String>[];
  final TextEditingController _tagInputController = TextEditingController();
  late String _activeCardId;
  bool _detailsExpanded = false;
  bool _updatingMetadata = false;

  @override
  void initState() {
    super.initState();
    _activeCardId = widget.initialCardId;
  }

  @override
  void dispose() {
    _tagInputController.dispose();
    super.dispose();
  }

  void _openNeighborCard(String nextCardId) {
    if (nextCardId == _activeCardId) return;
    _tagInputController.clear();
    setState(() {
      _historyStack.add(_activeCardId);
      _activeCardId = nextCardId;
    });
  }

  void _navigateBack() {
    if (_historyStack.isEmpty) return;
    _tagInputController.clear();
    setState(() => _activeCardId = _historyStack.removeLast());
  }

  Future<void> _updateCardMetadata(
    KnowledgeCard card, {
    List<String>? topicTags,
    bool replaceTags = false,
    bool? userPinned,
    required String reason,
  }) async {
    if (_updatingMetadata) return;
    setState(() => _updatingMetadata = true);
    try {
      await widget.knowledgeService.crystallizeCard(
        cardId: card.id,
        title: card.title,
        summary: card.summary,
        kind: card.kind,
        folderId: card.folderId,
        entities: card.entities,
        topicTags: topicTags ?? card.topicTags,
        replaceTags: replaceTags,
        userPinned: userPinned ?? card.userPinned,
        callerFolderId: widget.callerFolderId,
        actor: CurationActor.user,
        reason: reason,
      );
    } finally {
      if (mounted) setState(() => _updatingMetadata = false);
    }
  }

  Future<void> _addTagFromInput(KnowledgeCard card) async {
    final raw = _tagInputController.text.trim();
    if (raw.isEmpty || _updatingMetadata) return;
    final nextTags = List<String>.from(card.topicTags);
    appendResolvedTagsFromInput(
      service: widget.knowledgeService,
      rawInput: raw,
      targetTagIds: nextTags,
    );
    _tagInputController.clear();
    if (nextTags.length == card.topicTags.length) return;
    await _updateCardMetadata(
      card,
      topicTags: nextTags,
      replaceTags: true,
      reason: 'ui_edit_card_tags',
    );
  }

  void _jumpToSource(SourceAnchor anchor) {
    final onJump = widget.onJumpToAnchor;
    if (onJump == null) return;
    Navigator.of(context).pop();
    onJump(anchor);
  }

  Widget _buildIconBtn({
    Key? key,
    required PolyglotColors c,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? c.bgAccentSubtle : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: SizedBox(
            width: 32,
            height: 32,
            child: Icon(
              icon,
              size: 17,
              color: active ? c.accentPrimary : c.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeading(PolyglotColors c, String title, int count) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: PolyglotTypography.uiLabel(
            c.textSecondary,
            size: 11.4,
            weight: FontWeight.w600,
          ),
        ),
      ),
      Text('$count', style: PolyglotTypography.uiLabel(c.textMuted, size: 11.0)),
    ],
  );

  Widget _buildDetailsPanel({
    required PolyglotColors c,
    required KnowledgeCard card,
    required bool isIsolated,
    required List<KnowledgeEdge> edges,
    required Map<String, KnowledgeCard> linkedById,
    required List<SourceAnchor> additionalAnchors,
  }) {
    final canAddMoreTags =
        card.topicTags.length < KnowledgeGuardrails.maxTagsPerItem;
    return Container(
      key: const ValueKey<String>('kb-sheet-details-panel'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.borderSubtle, width: 0.75),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      labelForKnowledgeCardKind(card.kind),
                      key: const ValueKey<String>('kb-sheet-kind-label'),
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 12.2,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (isIsolated)
                      Text(
                        '· Private folder',
                        style: PolyglotTypography.uiLabel(
                          c.textMuted,
                          size: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              InkWell(
                key: const ValueKey<String>('kb-sheet-pin-toggle'),
                borderRadius: BorderRadius.circular(999),
                onTap: _updatingMetadata
                    ? null
                    : () => unawaited(
                        _updateCardMetadata(
                          card,
                          userPinned: !card.userPinned,
                          reason: card.userPinned
                              ? 'ui_unpin_card'
                              : 'ui_pin_card',
                        ),
                      ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: card.userPinned ? c.bgAccentSubtle : c.bgElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: card.userPinned
                          ? c.accentPrimary.withValues(alpha: 0.45)
                          : c.borderSubtle,
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        card.userPinned
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        size: 12.5,
                        color: card.userPinned
                            ? c.accentPrimary
                            : c.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        card.userPinned ? 'Pinned' : 'Pin',
                        style: PolyglotTypography.uiLabel(
                          card.userPinned ? c.accentPrimary : c.textSecondary,
                          size: 11.2,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildSectionHeading(c, 'Tags', card.topicTags.length),
          const SizedBox(height: 6),
          if (card.topicTags.isNotEmpty) ...[
            Wrap(
              key: const ValueKey<String>('kb-sheet-tags-section'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tagId in card.topicTags)
                  KnowledgeRemovableTagChip(
                    label:
                        '#${displayKnowledgeTagName(widget.knowledgeService, tagId)}',
                    onRemove: () => unawaited(
                      _updateCardMetadata(
                        card,
                        topicTags: card.topicTags
                            .where((id) => id != tagId)
                            .toList(growable: false),
                        replaceTags: true,
                        reason: 'ui_edit_card_tags',
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          if (canAddMoreTags)
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('kb-sheet-tag-input'),
                    controller: _tagInputController,
                    textInputAction: TextInputAction.done,
                    enabled: !_updatingMetadata,
                    style: PolyglotTypography.body(c.textPrimary, size: 12.5),
                    decoration: InputDecoration(
                      hintText: 'Add a tag',
                      hintStyle: PolyglotTypography.body(c.textMuted, size: 12),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      filled: true,
                      fillColor: c.bgElevated,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: c.borderSubtle),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: c.borderSubtle),
                      ),
                    ),
                    onSubmitted: (_) => unawaited(_addTagFromInput(card)),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  key: const ValueKey<String>('kb-sheet-tag-add-btn'),
                  onPressed: _updatingMetadata
                      ? null
                      : () => unawaited(_addTagFromInput(card)),
                  child: const Text('Add'),
                ),
              ],
            ),
          if (card.entities.isNotEmpty) ...[
            const SizedBox(height: 14),
            _buildSectionHeading(c, 'Key terms', card.entities.length),
            const SizedBox(height: 6),
            Wrap(
              key: const ValueKey<String>('kb-sheet-entities-section'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final entity in card.entities)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: c.bgElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.borderSubtle, width: 0.75),
                    ),
                    child: Text(
                      entity,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textSecondary,
                        size: 11.2,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (edges.isNotEmpty) ...[
            const SizedBox(height: 14),
            _buildSectionHeading(c, 'Linked notes', edges.length),
            const SizedBox(height: 6),
            Column(
              key: const ValueKey<String>('kb-sheet-graph-section'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < edges.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _buildLinkedNoteRow(
                    c: c,
                    edge: edges[i],
                    currentCardId: card.id,
                    neighbor: linkedById[
                        edges[i].fromId == card.id
                            ? edges[i].toId
                            : edges[i].fromId],
                  ),
                ],
              ],
            ),
          ],
          if (additionalAnchors.isNotEmpty) ...[
            const SizedBox(height: 14),
            _buildSectionHeading(c, 'More sources', additionalAnchors.length),
            const SizedBox(height: 6),
            Column(
              key: const ValueKey<String>('kb-sheet-anchors-section'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < additionalAnchors.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  Material(
                    color: c.bgElevated,
                    borderRadius: BorderRadius.circular(10),
                    child: InkWell(
                      key: ValueKey<String>(
                        'kb-sheet-anchor-${additionalAnchors[i].fullKey}',
                      ),
                      borderRadius: BorderRadius.circular(10),
                      onTap: widget.onJumpToAnchor == null
                          ? null
                          : () => _jumpToSource(additionalAnchors[i]),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: c.borderSubtle,
                            width: 0.75,
                          ),
                        ),
                        child: Text(
                          'From · ${formatSourceAnchorLabel(additionalAnchors[i], sessionTitleResolver: widget.sessionTitleResolver)} ↗',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            c.textPrimary,
                            size: 12.0,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLinkedNoteRow({
    required PolyglotColors c,
    required KnowledgeEdge edge,
    required String currentCardId,
    required KnowledgeCard? neighbor,
  }) {
    final targetId = edge.fromId == currentCardId ? edge.toId : edge.fromId;
    return Material(
      color: c.bgElevated,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: ValueKey<String>('kb-sheet-edge-${edge.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: neighbor != null ? () => _openNeighborCard(neighbor.id) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.borderSubtle, width: 0.75),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      labelForKnowledgeEdgeKind(edge.kind),
                      style: PolyglotTypography.uiLabel(
                        c.textMuted,
                        size: 10.6,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      neighbor?.title ?? targetId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 12.4,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (neighbor != null)
                Icon(Icons.chevron_right_rounded, size: 16, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
    final roomStyle = context.isDark
        ? RoomStyle.editorialNight
        : RoomStyle.editorialLight;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final graph = widget.knowledgeService.readCardWithGraph(
          _activeCardId,
          callerFolderId: widget.callerFolderId,
        );

        if (graph == null) {
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(20, 10, 20, 24 + bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AerospaceSheetHandle(),
                  Text(
                    'Note Unavailable',
                    style: PolyglotTypography.displayTitle(c.textPrimary),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'This note was removed or belongs to a private folder outside the current view.',
                    style: PolyglotTypography.body(c.textSecondary, size: 13.0),
                  ),
                ],
              ),
            ),
          );
        }

        final card = graph.card;
        final folder =
            (card.folderId != null && card.folderId!.trim().isNotEmpty)
            ? widget.knowledgeService.getFolder(card.folderId!)
            : null;
        final isIsolated = folder?.policy.scope == FolderScope.isolated;
        final linkedById = <String, KnowledgeCard>{
          for (final neighbor in graph.linkedCards) neighbor.id: neighbor,
        };
        final primaryAnchor =
            graph.anchors.isNotEmpty ? graph.anchors.first : null;
        final additionalAnchors = graph.anchors.length > 1
            ? graph.anchors.sublist(1)
            : const <SourceAnchor>[];

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            key: const ValueKey<String>('knowledge-card-sheet-scroll'),
            padding: EdgeInsets.fromLTRB(20, 10, 20, 24 + bottomInset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AerospaceSheetHandle(),
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          if (_historyStack.isNotEmpty) ...[
                            _buildIconBtn(
                              key: const ValueKey<String>('kb-sheet-back-btn'),
                              c: c,
                              icon: Icons.arrow_back_rounded,
                              tooltip: 'Back',
                              onTap: _navigateBack,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Container(
                              key: isIsolated
                                  ? const ValueKey<String>(
                                      'kb-sheet-isolated-badge',
                                    )
                                  : null,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: c.bgSubtle,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: c.borderSubtle,
                                  width: 0.75,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    folder == null
                                        ? Icons.inbox_outlined
                                        : (isIsolated
                                              ? Icons.lock_outline_rounded
                                              : Icons.folder_outlined),
                                    size: 12.5,
                                    color: isIsolated
                                        ? palette.dangerAccent
                                        : c.textSecondary,
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      folder?.name ?? 'Inbox',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: PolyglotTypography.uiLabel(
                                        c.textSecondary,
                                        size: 11.5,
                                        weight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (card.userPinned) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message: 'Pinned',
                              child: Icon(
                                Icons.push_pin_rounded,
                                key: const ValueKey<String>(
                                  'kb-sheet-pinned-badge',
                                ),
                                size: 13.5,
                                color: palette.roomAccent,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.onTearOffToFloatingIsland != null) ...[
                          _buildIconBtn(
                            key: const ValueKey<String>(
                              'kb-sheet-tear-off-btn',
                            ),
                            c: c,
                            icon: Icons.layers_outlined,
                            tooltip: 'Float on canvas',
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onTearOffToFloatingIsland!(card);
                            },
                          ),
                          const SizedBox(width: 4),
                        ],
                        _buildIconBtn(
                          key: const ValueKey<String>(
                            'kb-sheet-details-toggle',
                          ),
                          c: c,
                          icon: _detailsExpanded
                              ? Icons.info_rounded
                              : Icons.info_outline_rounded,
                          tooltip: _detailsExpanded
                              ? 'Hide details'
                              : 'Note details',
                          active: _detailsExpanded,
                          onTap: () => setState(
                            () => _detailsExpanded = !_detailsExpanded,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  card.title,
                  key: const ValueKey<String>('kb-sheet-title'),
                  style: PolyglotTypography.displayTitle(
                    c.textPrimary,
                  ).copyWith(fontSize: 20.0, height: 1.28),
                ),
                if (card.topicTags.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    key: const ValueKey<String>('kb-sheet-tags-inline'),
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      for (final tagId in card.topicTags)
                        Text(
                          '#${displayKnowledgeTagName(widget.knowledgeService, tagId)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            c.textMuted,
                            size: 12.2,
                            weight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                Divider(
                  height: 1,
                  thickness: 0.75,
                  color: c.borderSubtle.withValues(alpha: 0.65),
                ),
                const SizedBox(height: 14),
                KeyedSubtree(
                  key: const ValueKey<String>('kb-sheet-summary-card'),
                  child: AssistantMarkdownBody(
                    entryId: card.id,
                    data: card.summary,
                    isStreaming: false,
                    isRoomMode: true,
                    roomStyle: roomStyle,
                    baseTextStyle: PolyglotTypography.body(
                      c.textPrimary,
                      size: 14.5,
                    ).copyWith(height: 1.62),
                  ),
                ),
                if (primaryAnchor != null) ...[
                  const SizedBox(height: 20),
                  Divider(
                    height: 1,
                    thickness: 0.75,
                    color: c.borderSubtle.withValues(alpha: 0.65),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          key: ValueKey<String>(
                            'kb-sheet-anchor-${primaryAnchor.fullKey}',
                          ),
                          borderRadius: BorderRadius.circular(8),
                          onTap: widget.onJumpToAnchor == null
                              ? null
                              : () => _jumpToSource(primaryAnchor),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 6,
                              horizontal: 2,
                            ),
                            child: Text(
                              'From · ${formatSourceAnchorLabel(primaryAnchor, sessionTitleResolver: widget.sessionTitleResolver)} ↗',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                widget.onJumpToAnchor != null
                                    ? c.textSecondary
                                    : c.textMuted,
                                size: 12.2,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (additionalAnchors.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        InkWell(
                          key: const ValueKey<String>(
                            'kb-sheet-more-sources-btn',
                          ),
                          borderRadius: BorderRadius.circular(999),
                          onTap: () {
                            if (!_detailsExpanded) {
                              setState(() => _detailsExpanded = true);
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Text(
                              '+${additionalAnchors.length} more',
                              style: PolyglotTypography.uiLabel(
                                c.textMuted,
                                size: 11.2,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                if (_detailsExpanded) ...[
                  const SizedBox(height: 16),
                  _buildDetailsPanel(
                    c: c,
                    card: card,
                    isIsolated: isIsolated,
                    edges: graph.edges,
                    linkedById: linkedById,
                    additionalAnchors: additionalAnchors,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
