import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import 'knowledge_folder_sheet.dart';

/// Human-friendly label for a [KnowledgeCardKind].
String labelForKnowledgeCardKind(KnowledgeCardKind kind) => switch (kind) {
  KnowledgeCardKind.atomic => 'Atomic',
  KnowledgeCardKind.moc => 'Auto-MOC',
};

/// Human-friendly label for a directional [KnowledgeEdgeKind].
String labelForKnowledgeEdgeKind(KnowledgeEdgeKind kind) => switch (kind) {
  KnowledgeEdgeKind.belongsToMoc => 'Belongs to MOC',
  KnowledgeEdgeKind.relatedTo => 'Related to',
  KnowledgeEdgeKind.supersedes => 'Supersedes',
  KnowledgeEdgeKind.contradicts => 'Contradicts',
};

/// Formats a compact human-readable label for a [SourceAnchor] without dumping
/// raw verbose payloads.
String formatSourceAnchorLabel(
  SourceAnchor anchor, {
  String? Function(String nodeId, String sessionId)? sessionTitleResolver,
}) {
  final resolvedTitle = sessionTitleResolver
      ?.call(anchor.nodeId, anchor.sessionId)
      ?.trim();
  final base = (resolvedTitle != null && resolvedTitle.isNotEmpty)
      ? resolvedTitle
      : anchor.sessionId;
  final entryId = anchor.entryId?.trim();
  if (entryId != null && entryId.isNotEmpty) {
    final shortEntry = entryId.length > 14
        ? '${entryId.substring(0, 14)}…'
        : entryId;
    return '$base · #$shortEntry';
  }
  return base;
}

/// Opens the Stage 2 Knowledge Card & Graph Inspector sheet (`ADR 0016 Stage 2`).
///
/// Displays card kind (`Atomic` / `Auto-MOC`), summary, verbatim `entities[]`,
/// canonical `topicTags`, typed graph `edges` + linked cards via
/// [MobileKnowledgeServiceKb.readCardWithGraph], clickable [SourceAnchor] jump
/// rows, and a **Tear Off to Floating Island** action.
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
    maxHeightFactor: 0.90,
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
  late String _activeCardId;

  @override
  void initState() {
    super.initState();
    _activeCardId = widget.initialCardId;
  }

  void _openNeighborCard(String nextCardId) {
    if (nextCardId == _activeCardId) return;
    setState(() {
      _historyStack.add(_activeCardId);
      _activeCardId = nextCardId;
    });
  }

  void _navigateBack() {
    if (_historyStack.isEmpty) return;
    setState(() {
      _activeCardId = _historyStack.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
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
              padding: EdgeInsets.fromLTRB(18, 10, 18, 24 + bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AerospaceSheetHandle(),
                  Text(
                    'Knowledge Card Unavailable',
                    style: PolyglotTypography.displayTitle(c.textPrimary),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'This card was reverted, deleted, or belongs to an isolated vault outside the current scope.',
                    style: PolyglotTypography.body(c.textSecondary, size: 12.5),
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
        final kindAccent = card.isMoc
            ? palette.studioAccent
            : palette.roomAccent;
        final linkedById = <String, KnowledgeCard>{
          for (final neighbor in graph.linkedCards) neighbor.id: neighbor,
        };

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            key: const ValueKey<String>('knowledge-card-sheet-scroll'),
            padding: EdgeInsets.fromLTRB(18, 10, 18, 24 + bottomInset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AerospaceSheetHandle(),
                // Header metadata badges + optional back button.
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_historyStack.isNotEmpty)
                      InkWell(
                        key: const ValueKey<String>('kb-sheet-back-btn'),
                        borderRadius: BorderRadius.circular(999),
                        onTap: _navigateBack,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.arrow_back_rounded,
                            size: 16,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    _SheetBadge(
                      badgeKey: const ValueKey<String>('kb-sheet-kind-badge'),
                      icon: card.isMoc
                          ? Icons.account_tree_rounded
                          : Icons.auto_awesome_rounded,
                      label: labelForKnowledgeCardKind(card.kind),
                      color: kindAccent,
                    ),
                    _SheetBadge(
                      badgeKey: isIsolated
                          ? const ValueKey<String>('kb-sheet-isolated-badge')
                          : null,
                      icon: folder == null
                          ? Icons.inbox_outlined
                          : (isIsolated
                                ? Icons.lock_outline_rounded
                                : Icons.hub_outlined),
                      label: folder == null
                          ? 'Inbox'
                          : (isIsolated
                                ? '${folder.name} · Isolated'
                                : folder.name),
                      color: isIsolated ? palette.dangerAccent : c.textSecondary,
                    ),
                    if (card.userPinned)
                      _SheetBadge(
                        badgeKey: const ValueKey<String>(
                          'kb-sheet-pinned-badge',
                        ),
                        icon: Icons.push_pin_rounded,
                        label: 'Pinned',
                        color: c.accentPrimary,
                      ),
                    if (card.scope != defaultKnowledgeScope)
                      _SheetBadge(
                        icon: Icons.layers_outlined,
                        label: card.scope,
                        color: c.textSecondary,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  card.title,
                  key: const ValueKey<String>('kb-sheet-title'),
                  style: PolyglotTypography.displayTitle(c.textPrimary),
                ),
                const SizedBox(height: 10),
                Container(
                  key: const ValueKey<String>('kb-sheet-summary-card'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.bgSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Text(
                    card.summary,
                    style: PolyglotTypography.body(c.textPrimary, size: 13.0),
                  ),
                ),
                if (widget.onTearOffToFloatingIsland != null) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const ValueKey<String>('kb-sheet-tear-off-btn'),
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onTearOffToFloatingIsland!(card);
                    },
                    icon: const Icon(Icons.picture_in_picture_alt_rounded, size: 16),
                    label: const Text(
                      'Tear Off to Floating Island',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                if (card.entities.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _SectionHeader(
                    title: 'Verbatim Entities',
                    count: card.entities.length,
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    key: const ValueKey<String>('kb-sheet-entities-section'),
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final entity in card.entities)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: c.bgSubtle,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.borderSubtle),
                          ),
                          child: Text(
                            entity,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkyIslandTokens.monoStyle(
                              c.textPrimary,
                              size: 11.0,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (card.topicTags.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _SectionHeader(
                    title: 'Canonical Tags',
                    count: card.topicTags.length,
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    key: const ValueKey<String>('kb-sheet-tags-section'),
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tagId in card.topicTags)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4.5,
                          ),
                          decoration: BoxDecoration(
                            color: c.bgAccentSubtle,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: c.accentPrimary.withValues(alpha: 0.48),
                            ),
                          ),
                          child: Text(
                            '#${displayKnowledgeTagName(widget.knowledgeService, tagId)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              c.textPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (graph.edges.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _SectionHeader(
                    title: 'Graph Connections',
                    count: graph.edges.length,
                  ),
                  const SizedBox(height: 7),
                  Column(
                    key: const ValueKey<String>('kb-sheet-graph-section'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < graph.edges.length; i++) ...[
                        if (i > 0) const SizedBox(height: 7),
                        _GraphEdgeRow(
                          edge: graph.edges[i],
                          currentCardId: card.id,
                          neighbor: linkedById[
                              graph.edges[i].fromId == card.id
                                  ? graph.edges[i].toId
                                  : graph.edges[i].fromId],
                          onTapNeighbor: _openNeighborCard,
                        ),
                      ],
                    ],
                  ),
                ],
                if (graph.anchors.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _SectionHeader(
                    title: 'Source Anchors',
                    count: graph.anchors.length,
                  ),
                  const SizedBox(height: 7),
                  Column(
                    key: const ValueKey<String>('kb-sheet-anchors-section'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < graph.anchors.length; i++) ...[
                        if (i > 0) const SizedBox(height: 7),
                        _SourceAnchorJumpRow(
                          anchor: graph.anchors[i],
                          label: formatSourceAnchorLabel(
                            graph.anchors[i],
                            sessionTitleResolver: widget.sessionTitleResolver,
                          ),
                          onJump: widget.onJumpToAnchor == null
                              ? null
                              : () {
                                  final target = graph.anchors[i];
                                  Navigator.of(context).pop();
                                  widget.onJumpToAnchor!(target);
                                },
                        ),
                      ],
                    ],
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

final class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.count});

  final String title;
  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: PolyglotTypography.uiLabel(
              c.textSecondary,
              size: 11.8,
              weight: FontWeight.w600,
            ),
          ),
        ),
        Text(
          '$count',
          style: SkyIslandTokens.monoStyle(c.textMuted, size: 10.8),
        ),
      ],
    );
  }
}

final class _SheetBadge extends StatelessWidget {
  const _SheetBadge({
    this.badgeKey,
    required this.icon,
    required this.label,
    required this.color,
  });

  final Key? badgeKey;
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: badgeKey,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: color),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SkyIslandTokens.monoStyle(
                color,
                size: 10.2,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _GraphEdgeRow extends StatelessWidget {
  const _GraphEdgeRow({
    required this.edge,
    required this.currentCardId,
    required this.neighbor,
    required this.onTapNeighbor,
  });

  final KnowledgeEdge edge;
  final String currentCardId;
  final KnowledgeCard? neighbor;
  final ValueChanged<String> onTapNeighbor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
    final isOutgoing = edge.fromId == currentCardId;
    final edgeColor = switch (edge.kind) {
      KnowledgeEdgeKind.belongsToMoc => palette.studioAccent,
      KnowledgeEdgeKind.relatedTo => c.accentPrimary,
      KnowledgeEdgeKind.supersedes => palette.roomAccent,
      KnowledgeEdgeKind.contradicts => palette.dangerAccent,
    };
    final targetId = isOutgoing ? edge.toId : edge.fromId;
    final targetTitle = neighbor?.title ?? targetId;

    return Material(
      color: c.bgSubtle,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        key: ValueKey<String>('kb-sheet-edge-${edge.id}'),
        borderRadius: BorderRadius.circular(11),
        onTap: neighbor != null ? () => onTapNeighbor(neighbor!.id) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Row(
            children: [
              Icon(
                isOutgoing
                    ? Icons.arrow_forward_rounded
                    : Icons.arrow_back_rounded,
                size: 14,
                color: edgeColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Text(
                          labelForKnowledgeEdgeKind(edge.kind),
                          style: SkyIslandTokens.monoStyle(
                            edgeColor,
                            size: 10.0,
                            weight: FontWeight.w700,
                          ),
                        ),
                        if (edge.scope != defaultKnowledgeScope) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '· ${edge.scope}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SkyIslandTokens.monoStyle(
                                c.textMuted,
                                size: 9.8,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      targetTitle,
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
                Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: c.textMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _SourceAnchorJumpRow extends StatelessWidget {
  const _SourceAnchorJumpRow({
    required this.anchor,
    required this.label,
    required this.onJump,
  });

  final SourceAnchor anchor;
  final String label;
  final VoidCallback? onJump;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.bgSubtle,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        key: ValueKey<String>('kb-sheet-anchor-${anchor.fullKey}'),
        borderRadius: BorderRadius.circular(11),
        onTap: onJump,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: onJump != null
                  ? c.accentPrimary.withValues(alpha: 0.42)
                  : c.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.bookmark_outline_rounded,
                size: 15,
                color: c.accentPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.2,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              if (onJump != null) ...[
                const SizedBox(width: 6),
                Text(
                  'Jump',
                  style: SkyIslandTokens.monoStyle(
                    c.accentPrimary,
                    size: 10.2,
                    weight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.north_east_rounded,
                  size: 13,
                  color: c.accentPrimary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
