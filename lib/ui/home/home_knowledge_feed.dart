import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../../state/singularity_workspace_controller.dart';
import '../knowledge/knowledge_folder_sheet.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'home_session_models.dart';

/// Airy open-canvas editorial row for a persisted [KnowledgeCard] rendered in
/// Home's peer `Knowledge` world.
///
/// - Strips raw Markdown syntax (`##`, `-`, `**`, links) via
///   [WorkspaceCardItem.stripMarkdownForPreview] for calm reading clarity.
/// - Displays zero internal jargon (`Atomic`, `Auto-MOC`, etc.); overview
///   (MOC) notes receive only a subtle warm gold star indicator.
final class HomeEditorialKnowledgeCardRow extends StatelessWidget {
  const HomeEditorialKnowledgeCardRow({
    super.key,
    required this.card,
    required this.knowledgeService,
    required this.surface,
    required this.isRoomMode,
    required this.showDivider,
    required this.onTap,
    this.canTriggerTap,
  });

  final KnowledgeCard card;
  final MobileKnowledgeService knowledgeService;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final bool showDivider;
  final VoidCallback onTap;
  final bool Function()? canTriggerTap;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = isRoomMode ? palette.roomAccent : palette.studioAccent;
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? knowledgeService.getFolder(card.folderId!.trim())
        : null;
    final isIsolated = folder?.policy.scope == FolderScope.isolated;
    final cleanTitle = WorkspaceCardItem.stripMarkdownForPreview(
      card.title,
      maxRunes: 96,
    );
    final displayTitle = cleanTitle.isNotEmpty ? cleanTitle : 'Untitled note';
    final cleanSummary = WorkspaceCardItem.stripMarkdownForPreview(
      card.summary,
      maxRunes: 180,
    );
    final updatedAt = card.updatedAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(card.updatedAtMs)
        : null;
    final timeText = formatHomeRelativeTime(updatedAt);

    final tagLabels = card.topicTags
        .map((id) => displayKnowledgeTagName(knowledgeService, id))
        .where((name) => name.isNotEmpty)
        .take(3)
        .map((name) => '#$name')
        .toList(growable: false);

    final metaParts = <String>[
      folder?.name ?? 'Inbox',
      ...tagLabels,
    ];
    final semanticLabel = <String>[
      if (card.isMoc) 'Overview',
      displayTitle,
      if (cleanSummary.isNotEmpty) cleanSummary,
      ...metaParts,
    ].join(', ');

    return Semantics(
      key: ValueKey<String>('home-kb-card-row-${card.id}'),
      excludeSemantics: true,
      button: true,
      label: semanticLabel,
      onTap: onTap,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            if (canTriggerTap != null && !canTriggerTap!()) return;
            onTap();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 12),
            decoration: showDivider
                ? BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: surface.hairlineBorder.withValues(alpha: 0.36),
                        width: 0.5,
                      ),
                    ),
                  )
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (card.isMoc) ...[
                      Icon(
                        Icons.star_rounded,
                        key: ValueKey<String>('home-kb-moc-star-${card.id}'),
                        size: 13.5,
                        color: palette.roomAccent,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: Text(
                        displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          surface.inkPrimary,
                          size: 14.5,
                        ).copyWith(fontWeight: FontWeight.w500, height: 1.28),
                      ),
                    ),
                    if (card.userPinned) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.push_pin_rounded,
                        key: ValueKey<String>('home-kb-pin-${card.id}'),
                        size: 11.5,
                        color: accent,
                      ),
                    ],
                    if (timeText.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Text(
                        timeText,
                        style: SkyIslandTokens.monoStyle(
                          surface.inkMuted,
                          size: SkyIslandTokens.textCaption,
                        ),
                      ),
                    ],
                  ],
                ),
                if (cleanSummary.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    cleanSummary,
                    key: ValueKey<String>('home-kb-summary-${card.id}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      surface.inkSecondary.withValues(alpha: 0.88),
                      size: 12.6,
                    ).copyWith(height: 1.38),
                  ),
                ],
                const SizedBox(height: 5),
                Row(
                  children: [
                    if (isIsolated) ...[
                      Icon(
                        Icons.lock_outline_rounded,
                        key: ValueKey<String>(
                          'home-kb-isolated-lock-${card.id}',
                        ),
                        size: 11.0,
                        color: palette.dangerAccent.withValues(alpha: 0.85),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(
                          isIsolated
                              ? palette.dangerAccent.withValues(alpha: 0.85)
                              : surface.inkMuted.withValues(alpha: 0.82),
                          size: SkyIslandTokens.textMicro,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Calm open-canvas empty state for Home's peer `Knowledge` world.
final class HomeKnowledgeEmptyBody extends StatelessWidget {
  const HomeKnowledgeEmptyBody({
    super.key,
    required this.surface,
    required this.hasActiveFilters,
    required this.searchQuery,
    this.onClearFilters,
  });

  final PolyglotSurfaceTheme surface;
  final bool hasActiveFilters;
  final String searchQuery;
  final VoidCallback? onClearFilters;

  @override
  Widget build(BuildContext context) {
    final trimmedQuery = searchQuery.trim();
    if (hasActiveFilters || trimmedQuery.isNotEmpty) {
      return Padding(
        key: const ValueKey<String>('home-kb-empty-filtered'),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 48),
        child: Column(
          children: [
            Icon(Icons.auto_stories_outlined, size: 34, color: surface.inkMuted),
            const SizedBox(height: 10),
            Text(
              trimmedQuery.isNotEmpty
                  ? 'No notes match "$trimmedQuery"'
                  : 'No notes match this filter',
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                surface.inkPrimary,
                size: 15,
                weight: FontWeight.w600,
              ),
            ),
            if (onClearFilters != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                key: const ValueKey<String>('home-kb-empty-clear-filters'),
                onPressed: onClearFilters,
                child: const Text('Clear filters'),
              ),
            ],
          ],
        ),
      );
    }

    return Padding(
      key: const ValueKey<String>('home-kb-empty-default'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 56),
      child: Column(
        children: [
          Icon(Icons.auto_stories_outlined, size: 34, color: surface.inkMuted),
          const SizedBox(height: 12),
          Text(
            'No notes yet',
            textAlign: TextAlign.center,
            style: PolyglotTypography.heading(surface.inkPrimary, size: 18),
          ),
          const SizedBox(height: 8),
          Text(
            'Save highlights from any conversation to build your library.',
            textAlign: TextAlign.center,
            style: PolyglotTypography.body(surface.inkSecondary, size: 13.5),
          ),
        ],
      ),
    );
  }
}
