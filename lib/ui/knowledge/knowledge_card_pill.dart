import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Semantic classification for a compact non-chat Knowledge Card status pill.
enum KnowledgeCardFeedbackKind {
  crystallized,
  consolidated,
  autoMoc,
  error,
}

/// Immutable descriptor displayed by [KnowledgeCardPill] after a Stage 2
/// Knowledge Base capture (`Black Hole -> Crystallize`) or Auto-MOC
/// consolidation pass (`ADR 0016 Stage 2`).
@immutable
final class KnowledgeCardFeedback {
  const KnowledgeCardFeedback({
    required this.kind,
    required this.title,
    this.subtitle,
    this.cardId,
    this.patchId,
    this.canUndo = false,
  });

  final KnowledgeCardFeedbackKind kind;
  final String title;
  final String? subtitle;
  final String? cardId;
  final String? patchId;
  final bool canUndo;

  String get badgeLabel => switch (kind) {
    KnowledgeCardFeedbackKind.crystallized => 'Crystallized',
    KnowledgeCardFeedbackKind.consolidated => 'Consolidated',
    KnowledgeCardFeedbackKind.autoMoc => 'Auto-MOC',
    KnowledgeCardFeedbackKind.error => 'KB Guard',
  };
}

/// Compact non-chat Knowledge Card status pill (`ADR 0016 Stage 2`).
///
/// Surfaces newly crystallized, consolidated, or Auto-MOC feedback with
/// **1-tap Undo**, **Inspect**, and **Dismiss** without ever injecting a fake
/// conversation bubble into the chat transcript. Strictly zero idle tickers
/// and safe on `360x792dp` narrow phones.
final class KnowledgeCardPill extends StatelessWidget {
  const KnowledgeCardPill({
    super.key,
    required this.feedback,
    required this.surface,
    required this.onDismiss,
    this.onUndo,
    this.onInspect,
  });

  final KnowledgeCardFeedback feedback;
  final PolyglotSurfaceTheme surface;
  final VoidCallback onDismiss;
  final VoidCallback? onUndo;
  final VoidCallback? onInspect;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final isError = feedback.kind == KnowledgeCardFeedbackKind.error;
    final accent = isError
        ? palette.dangerAccent
        : (feedback.kind == KnowledgeCardFeedbackKind.autoMoc ||
                  feedback.kind == KnowledgeCardFeedbackKind.consolidated)
              ? palette.studioAccent
              : palette.roomAccent;
    final icon = switch (feedback.kind) {
      KnowledgeCardFeedbackKind.crystallized => Icons.auto_awesome_rounded,
      KnowledgeCardFeedbackKind.consolidated => Icons.hub_rounded,
      KnowledgeCardFeedbackKind.autoMoc => Icons.account_tree_rounded,
      KnowledgeCardFeedbackKind.error => Icons.shield_outlined,
    };
    final canUndo =
        feedback.canUndo &&
        feedback.patchId != null &&
        feedback.patchId!.isNotEmpty &&
        onUndo != null;
    final canInspect =
        feedback.cardId != null &&
        feedback.cardId!.isNotEmpty &&
        onInspect != null;
    final subtitle = feedback.subtitle?.trim();
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;

    return Semantics(
      container: true,
      liveRegion: true,
      label: '${feedback.badgeLabel}: ${feedback.title}',
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 332),
        child: Material(
          key: const ValueKey<String>('knowledge-card-pill'),
          color: surface.cardSurface.withValues(alpha: 0.94),
          borderRadius: BorderRadius.circular(14),
          elevation: 4,
          shadowColor: palette.shadowColor.withValues(
            alpha: palette.isDark ? 0.42 : 0.14,
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: accent.withValues(alpha: 0.55),
                width: 0.9,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.45),
                          width: 0.65,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 11, color: accent),
                          const SizedBox(width: 4),
                          Text(
                            feedback.badgeLabel,
                            style: SkyIslandTokens.monoStyle(
                              accent,
                              size: 9.6,
                              weight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        feedback.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          surface.inkPrimary,
                          size: 11.8,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    InkWell(
                      key: const ValueKey<String>(
                        'knowledge-card-pill-dismiss',
                      ),
                      borderRadius: BorderRadius.circular(999),
                      onTap: onDismiss,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.close_rounded,
                          size: 15,
                          color: surface.inkMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                if (hasSubtitle || canInspect || canUndo) ...[
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Expanded(
                        child: hasSubtitle
                            ? Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.body(
                                  surface.inkSecondary,
                                  size: 11.0,
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      if (canInspect) ...[
                        const SizedBox(width: 6),
                        _PillActionChip(
                          chipKey: const ValueKey<String>(
                            'knowledge-card-pill-inspect',
                          ),
                          label: 'Inspect',
                          foreground: surface.inkPrimary,
                          background: surface.slipSurface,
                          border: surface.hairlineBorder,
                          onTap: onInspect!,
                        ),
                      ],
                      if (canUndo) ...[
                        const SizedBox(width: 6),
                        _PillActionChip(
                          chipKey: const ValueKey<String>(
                            'knowledge-card-pill-undo',
                          ),
                          icon: Icons.undo_rounded,
                          label: 'Undo',
                          foreground: accent,
                          background: accent.withValues(alpha: 0.14),
                          border: accent.withValues(alpha: 0.48),
                          bold: true,
                          onTap: onUndo!,
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _PillActionChip extends StatelessWidget {
  const _PillActionChip({
    required this.chipKey,
    required this.label,
    required this.foreground,
    required this.background,
    required this.border,
    required this.onTap,
    this.icon,
    this.bold = false,
  });

  final Key chipKey;
  final String label;
  final Color foreground;
  final Color background;
  final Color border;
  final VoidCallback onTap;
  final IconData? icon;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: chipKey,
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 28),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border, width: 0.75),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 11.5, color: foreground),
                const SizedBox(width: 3),
              ],
              Text(
                label,
                style: SkyIslandTokens.monoStyle(
                  foreground,
                  size: 10.2,
                  weight: bold ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
