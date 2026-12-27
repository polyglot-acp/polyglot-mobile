import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'sky_islands_models.dart';

/// Compact single-line header for [SingularityDeckSheet] featuring the
/// `Black Hole N | KB M` tab switcher, on-demand search toggle, and close icon.
final class SingularityDeckHeader extends StatelessWidget {
  const SingularityDeckHeader({
    super.key,
    required this.surface,
    required this.isDark,
    required this.activeTab,
    required this.blackHoleCount,
    required this.knowledgeCount,
    required this.kbGold,
    required this.searchActive,
    required this.onSelectTab,
    required this.onToggleSearch,
    required this.onClose,
  });

  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final SingularityDeckTab activeTab;
  final int blackHoleCount;
  final int knowledgeCount;
  final Color kbGold;
  final bool searchActive;
  final ValueChanged<SingularityDeckTab> onSelectTab;
  final VoidCallback onToggleSearch;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final s = surface;
    return Padding(
      key: const ValueKey<String>('deck-compact-header'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  color: s.slipSurface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: s.hairlineBorder.withValues(alpha: 0.78),
                    width: 0.85,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _DeckTabPill(
                      key: const ValueKey<String>('deck-tab-black-hole'),
                      selected: activeTab == SingularityDeckTab.blackHole,
                      accent: s.accent,
                      surface: s,
                      leading: Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isDark
                              ? const Color(0xFF030305)
                              : s.inkPrimary,
                          border: Border.all(color: s.accent, width: 1.15),
                        ),
                      ),
                      label: 'Black Hole',
                      count: blackHoleCount,
                      onTap: () => onSelectTab(SingularityDeckTab.blackHole),
                    ),
                    const SizedBox(width: 2),
                    _DeckTabPill(
                      key: const ValueKey<String>('deck-tab-kb'),
                      selected: activeTab == SingularityDeckTab.knowledge,
                      accent: kbGold,
                      surface: s,
                      leading: Icon(
                        Icons.star_rounded,
                        size: 12,
                        color: activeTab == SingularityDeckTab.knowledge
                            ? kbGold
                            : s.inkMuted,
                      ),
                      label: 'KB',
                      count: knowledgeCount,
                      onTap: () => onSelectTab(SingularityDeckTab.knowledge),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          _DeckIconAction(
            key: const ValueKey<String>('deck-search-toggle'),
            icon: Icons.search_rounded,
            color: searchActive ? s.accent : s.inkMuted,
            fill: searchActive ? s.accent.withValues(alpha: 0.16) : null,
            onTap: onToggleSearch,
          ),
          const SizedBox(width: 2),
          _DeckIconAction(
            key: const ValueKey<String>('deck-close'),
            icon: Icons.close_rounded,
            color: s.inkMuted,
            onTap: onClose,
          ),
        ],
      ),
    );
  }
}

final class _DeckTabPill extends StatelessWidget {
  const _DeckTabPill({
    super.key,
    required this.selected,
    required this.accent,
    required this.surface,
    required this.leading,
    required this.label,
    required this.count,
    required this.onTap,
  });

  final bool selected;
  final Color accent;
  final PolyglotSurfaceTheme surface;
  final Widget leading;
  final String label;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final s = surface;
    return Flexible(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: 0.44)
                  : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              leading,
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    selected ? s.inkPrimary : s.inkSecondary,
                    size: 11.4,
                    weight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '$count',
                style: SkyIslandTokens.monoStyle(
                  selected ? accent : s.inkMuted,
                  size: 10.6,
                  weight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _DeckIconAction extends StatelessWidget {
  const _DeckIconAction({
    super.key,
    required this.icon,
    required this.color,
    required this.onTap,
    this.fill,
  });

  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final Color? fill;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: fill == null
            ? null
            : BoxDecoration(shape: BoxShape.circle, color: fill),
        child: Icon(icon, size: 17, color: color),
      ),
    );
  }
}

/// On-demand inline search bar for [SingularityDeckSheet].
final class SingularityDeckSearchBar extends StatelessWidget {
  const SingularityDeckSearchBar({
    super.key,
    required this.surface,
    required this.controller,
    required this.activeTab,
    required this.query,
    required this.onChanged,
    required this.onClear,
  });

  final PolyglotSurfaceTheme surface;
  final TextEditingController controller;
  final SingularityDeckTab activeTab;
  final String query;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final s = surface;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: s.hairlineBorder.withValues(alpha: 0.8)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: SizedBox(
        height: 34,
        child: TextField(
          key: const ValueKey<String>('deck-search-input'),
          controller: controller,
          textInputAction: TextInputAction.search,
          style: PolyglotTypography.body(s.inkPrimary, size: 12.4),
          decoration: InputDecoration(
            hintText: activeTab == SingularityDeckTab.knowledge
                ? 'Search notes or #tags…'
                : 'Filter Black Hole…',
            hintStyle: PolyglotTypography.body(s.inkMuted, size: 11.8),
            prefixIcon: Icon(Icons.search_rounded, size: 15, color: s.inkMuted),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 32,
            ),
            suffixIcon: query.isEmpty
                ? null
                : GestureDetector(
                    key: const ValueKey<String>('deck-search-clear'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onClear,
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: s.inkMuted,
                    ),
                  ),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 30,
              minHeight: 30,
            ),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 7,
            ),
            filled: true,
            fillColor: s.slipSurface,
            border: border,
            enabledBorder: border,
            focusedBorder: border.copyWith(
              borderSide: BorderSide(color: s.accent.withValues(alpha: 0.65)),
            ),
          ),
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Compact inline status / isolation / Undo banner row inside the deck.
final class SingularityDeckBannerRow extends StatelessWidget {
  const SingularityDeckBannerRow({
    super.key,
    required this.surface,
    required this.accent,
    required this.message,
    this.icon,
    this.onUndo,
  });

  final PolyglotSurfaceTheme surface;
  final Color accent;
  final String message;
  final IconData? icon;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: accent.withValues(alpha: 0.40),
            width: 0.85,
          ),
        ),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 13, color: accent),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  surface.inkPrimary,
                  size: 11.2,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            if (onUndo != null) ...[
              const SizedBox(width: 8),
              GestureDetector(
                key: const ValueKey<String>('deck-undo-action'),
                behavior: HitTestBehavior.opaque,
                onTap: onUndo,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    'Undo',
                    style: SkyIslandTokens.monoStyle(
                      accent,
                      size: 11.0,
                      weight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Shared clean editorial card content layout inside [IsomorphicDeckCard].
final class SingularityDeckCardBody extends StatelessWidget {
  const SingularityDeckCardBody({
    super.key,
    required this.surface,
    required this.title,
    required this.preview,
    this.previewMaxLines = 2,
    this.leading,
    this.trailing,
    this.footer,
    this.extra = const <Widget>[],
  });

  final PolyglotSurfaceTheme surface;
  final String title;
  final String preview;
  final int previewMaxLines;
  final Widget? leading;
  final Widget? trailing;
  final Widget? footer;
  final List<Widget> extra;

  @override
  Widget build(BuildContext context) {
    final s = surface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 6)],
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  s.inkPrimary,
                  size: 12.6,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing!],
          ],
        ),
        if (preview.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            preview,
            maxLines: previewMaxLines,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.body(s.inkSecondary, size: 11.4),
          ),
        ],
        if (footer != null) ...[const SizedBox(height: 4), footer!],
        ...extra,
      ],
    );
  }
}
