part of 'archipelago_home_widgets.dart';

/// Tier 2 single focal Hero Island at the top of the Home stream.
///
/// Features a delicate `3px` left-edge prism/accent spine bar, refined
/// `18.5px` title, quiet active breathing dot, tabular relative timestamp, and
/// real 1–2 line cached latest message excerpt (gracefully omitted when
/// unavailable).
final class ArchipelagoHeroIsland extends StatelessWidget {
  const ArchipelagoHeroIsland({
    super.key,
    required this.item,
    required this.surface,
    required this.roomStyle,
    required this.isRoomMode,
    required this.canManage,
    required this.onTap,
    this.onLongPress,
  });

  final ArchipelagoSessionItem item;
  final PolyglotSurfaceTheme surface;
  final RoomStyle roomStyle;
  final bool isRoomMode;
  final bool canManage;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;
    final spineColors = isRoomMode
        ? (roomStyle.curtainWarmColors.isNotEmpty
              ? roomStyle.curtainWarmColors
              : <Color>[roomStyle.accentWarm])
        : <Color>[colors.accentPrimary, colors.accentSecondary];

    final relTime = formatCompactRelativeTime(item.updatedAt);
    final statusBadge = item.isError
        ? 'Error'
        : item.needsApproval
        ? 'Approval'
        : item.isActive
        ? 'Active'
        : item.isPinned
        ? 'Pinned'
        : 'Latest';
    final dotColor = item.isError
        ? colors.statusDanger
        : (item.isActive || item.needsApproval || item.isPinned)
        ? accent
        : surface.inkMuted.withValues(alpha: 0.55);

    final metaParts = <String>[];
    if (!isRoomMode) {
      metaParts.add(item.isLocal ? 'This Phone' : item.node.name);
      if (item.branchLabel != null && item.branchLabel!.isNotEmpty) {
        metaParts.add(item.branchLabel!);
      } else if (item.workspaceLabel != null &&
          item.workspaceLabel!.isNotEmpty) {
        metaParts.add(item.workspaceLabel!);
      }
      if (item.modelLabel != null && item.modelLabel!.isNotEmpty) {
        metaParts.add(item.modelLabel!);
      }
    }

    final semanticParts = <String>[
      item.title,
      if (item.isPinned && statusBadge != 'Pinned') 'Pinned',
      statusBadge,
      if (!isRoomMode && item.node.name.isNotEmpty) item.node.name,
      if (relTime.isNotEmpty) relTime,
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Semantics(
        button: true,
        label: semanticParts.join(', '),
        onLongPressHint: canManage ? 'Session options' : null,
        child: FloatingIsland(
          key: ValueKey<String>(
            'home-hero-${item.node.nodeId}-${item.session.id}',
          ),
          borderRadius: BorderRadius.circular(20),
          padding: EdgeInsets.zero,
          elevation: 12.0,
          backgroundColor: surface.cardSurface,
          borderColor: item.isError
              ? colors.statusDanger.withValues(alpha: 0.42)
              : (item.isActive || item.needsApproval)
              ? accent.withValues(alpha: 0.34)
              : surface.hairlineBorder,
          accentSpineColors: spineColors,
          accentSpineWidth: 3.0,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              key: ValueKey<String>(
                'home-session-row-${item.node.nodeId}-${item.session.id}',
              ),
              borderRadius: BorderRadius.circular(20),
              splashColor: accent.withValues(alpha: 0.08),
              highlightColor: accent.withValues(alpha: 0.04),
              onTap: onTap,
              onLongPress: canManage ? onLongPress : null,
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(19, 16, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          StatusDot(
                            color: dotColor,
                            size: 6.0,
                            pulsing: item.isActive || item.needsApproval,
                            glow: item.isActive || item.needsApproval,
                          ),
                          const SizedBox(width: 7),
                          if (item.isPinned) ...[
                            Icon(
                              Icons.push_pin_rounded,
                              size: 12,
                              color: accent,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            statusBadge,
                            style: PolyglotTypography.uiLabel(
                              item.isError
                                  ? colors.statusDanger
                                  : (item.isActive ||
                                        item.needsApproval ||
                                        item.isPinned)
                                  ? accent
                                  : surface.inkMuted,
                              size: 11,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          if (relTime.isNotEmpty)
                            Text(
                              relTime,
                              style: PolyglotTypography.uiLabel(
                                surface.inkMuted,
                                size: 11.5,
                              ).copyWith(
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 9),
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.heading(
                          surface.inkPrimary,
                          size: 18.5,
                        ).copyWith(height: 1.28),
                      ),
                      if (item.excerpt != null && item.excerpt!.isNotEmpty) ...[
                        const SizedBox(height: 7),
                        Text(
                          item.excerpt!,
                          key: ValueKey<String>(
                            'home-hero-excerpt-${item.session.id}',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.body(
                            surface.inkSecondary,
                            size: 13.5,
                          ).copyWith(height: 1.48),
                        ),
                      ],
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            surface.inkMuted,
                            size: 10.5,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tier 3 editorial temporal chapter eyebrow (`Today`, `Yesterday`, `Earlier`)
/// with a faint extending hairline directly on the open darkroom canvas.
final class ArchipelagoTemporalHeader extends StatelessWidget {
  const ArchipelagoTemporalHeader({
    super.key,
    required this.bucket,
    required this.surface,
  });

  final ArchipelagoTemporalBucket bucket;
  final PolyglotSurfaceTheme surface;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Padding(
        key: ValueKey<String>('home-chapter-${bucket.name}'),
        padding: const EdgeInsets.fromLTRB(2, 6, 2, 8),
        child: Row(
          children: [
            Text(
              bucket.label.toUpperCase(),
              style: PolyglotTypography.uiLabel(
                surface.inkMuted,
                size: 10.5,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 1.0),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Container(
                height: 1,
                color: surface.inkPrimary.withValues(alpha: 0.06),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Tier 3 open-darkroom-sky frameless editorial session row.
///
/// Renders directly on the canvas with zero rounded card box: crisp `15px`
/// title, right-aligned tabular relative timestamp, optional 1-line warm-muted
/// excerpt, optional compact Studio mono metadata, and an ultra-faint `5%`
/// hairline divider.
final class ArchipelagoDirectoryRow extends StatelessWidget {
  const ArchipelagoDirectoryRow({
    super.key,
    required this.item,
    required this.surface,
    required this.roomStyle,
    required this.isRoomMode,
    required this.canManage,
    required this.showDivider,
    required this.onTap,
    this.onLongPress,
  });

  final ArchipelagoSessionItem item;
  final PolyglotSurfaceTheme surface;
  final RoomStyle roomStyle;
  final bool isRoomMode;
  final bool canManage;
  final bool showDivider;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;
    final relTime = formatCompactRelativeTime(item.updatedAt);
    final trailingLabel = item.isError
        ? 'Error'
        : item.needsApproval
        ? 'Approval'
        : item.isActive
        ? 'Active'
        : relTime;
    final trailingColor = item.isError
        ? colors.statusDanger
        : (item.isActive || item.needsApproval)
        ? accent
        : surface.inkMuted;
    final dotColor = item.isError
        ? colors.statusDanger
        : (item.isActive || item.needsApproval || item.isPinned)
        ? accent
        : surface.inkMuted.withValues(alpha: 0.42);

    final metaParts = <String>[];
    if (!isRoomMode) {
      metaParts.add(item.isLocal ? 'This Phone' : item.node.name);
      if (item.branchLabel != null && item.branchLabel!.isNotEmpty) {
        metaParts.add(item.branchLabel!);
      } else if (item.workspaceLabel != null &&
          item.workspaceLabel!.isNotEmpty) {
        metaParts.add(item.workspaceLabel!);
      }
      if (item.modelLabel != null && item.modelLabel!.isNotEmpty) {
        metaParts.add(item.modelLabel!);
      }
    }

    final semanticParts = <String>[
      item.title,
      if (item.isPinned) 'Pinned',
      if (!isRoomMode && item.node.name.isNotEmpty) item.node.name,
      if (trailingLabel.isNotEmpty) trailingLabel,
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          label: semanticParts.join(', '),
          onLongPressHint: canManage ? 'Session options' : null,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey<String>(
                'home-session-row-${item.node.nodeId}-${item.session.id}',
              ),
              borderRadius: BorderRadius.circular(10),
              splashColor: accent.withValues(alpha: 0.08),
              highlightColor: accent.withValues(alpha: 0.04),
              onTap: onTap,
              onLongPress: canManage ? onLongPress : null,
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 13,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: item.isPinned
                            ? Icon(
                                Icons.push_pin_rounded,
                                size: 11,
                                color: accent,
                              )
                            : StatusDot(
                                color: dotColor,
                                size: 5.5,
                                pulsing: item.isActive || item.needsApproval,
                                glow: item.isActive || item.needsApproval,
                              ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Expanded(
                                  child: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.body(
                                      surface.inkPrimary,
                                      size: 15,
                                      weight: FontWeight.w500,
                                    ).copyWith(height: 1.32),
                                  ),
                                ),
                                if (trailingLabel.isNotEmpty) ...[
                                  const SizedBox(width: 12),
                                  Text(
                                    trailingLabel,
                                    style: PolyglotTypography.uiLabel(
                                      trailingColor,
                                      size: 12,
                                      weight: (item.isError ||
                                              item.isActive ||
                                              item.needsApproval)
                                          ? FontWeight.w500
                                          : FontWeight.w400,
                                    ).copyWith(
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (item.excerpt != null &&
                                item.excerpt!.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                item.excerpt!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.body(
                                  surface.inkSecondary,
                                  size: 13,
                                ).copyWith(height: 1.4),
                              ),
                            ],
                            if (metaParts.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                metaParts.join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.monoBadge(
                                  surface.inkMuted,
                                  size: 10.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showDivider)
          Divider(
            height: 1,
            thickness: 1,
            indent: 18,
            color: surface.inkPrimary.withValues(alpha: 0.05),
          ),
      ],
    );
  }
}
