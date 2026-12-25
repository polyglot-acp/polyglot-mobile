import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../widgets/polyglot_surface_theme.dart';
import 'sky_islands_models.dart';

/// Full-width scrollable **Singularity Deck (视界抽屉)** opened by tapping the
/// native `◉ N` slot in `MorphingBubbleDock`.
///
/// Supports:
/// - Gold `全部喷出` (75ms choreographed White-Hole Jet salvo into list/matrix)
/// - Real `带去引用` (injects collected cards with source labels into composer)
/// - `清空` (clears the cross-session Singularity stash)
/// - Per-entry / per-group `放出` / `整组放出` (45° White-Hole Jet) & `引用`
/// - Inline expandable groups for single-member `单吐` & `引用`
final class SingularityDeckSheet extends StatefulWidget {
  const SingularityDeckSheet({
    super.key,
    required this.items,
    required this.surface,
    required this.isDark,
    required this.currentSessionId,
    required this.maxHeight,
    required this.onEjectViaWhiteHole,
    required this.onEjectAllViaWhiteHole,
    required this.onQuoteAll,
    required this.onQuoteCards,
    required this.onClearAll,
    required this.onClose,
    this.onEjectSingleMemberFromGroup,
  });

  final List<SingularityCollectedEntry> items;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final String currentSessionId;
  final double maxHeight;
  final ValueChanged<SingularityCollectedEntry> onEjectViaWhiteHole;
  final VoidCallback onEjectAllViaWhiteHole;
  final VoidCallback onQuoteAll;
  final ValueChanged<List<WorkspaceCardItem>> onQuoteCards;
  final VoidCallback onClearAll;
  final VoidCallback onClose;
  final void Function(
    SingularityCollectedEntry group,
    WorkspaceCardItem member,
  )?
  onEjectSingleMemberFromGroup;

  @override
  State<SingularityDeckSheet> createState() => _SingularityDeckSheetState();
}

final class _SingularityDeckSheetState extends State<SingularityDeckSheet> {
  final Set<String> _expandedGroupIds = <String>{};

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final surface = widget.surface;
    final isDark = widget.isDark;
    final totalCards = items.fold<int>(0, (sum, item) => sum + item.groupSize);
    final ordered = items.reversed.toList(growable: false);
    final sheetBg = Color.alphaBlend(
      surface.cardSurface.withValues(alpha: 0.98),
      surface.paperBackground,
    );

    return Container(
      key: const ValueKey<String>('singularity-deck-sheet'),
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(
            color: surface.accent.withValues(alpha: 0.36),
            width: 1.0,
          ),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.68 : 0.22),
            blurRadius: 26,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          Container(
            width: 34,
            height: 3.5,
            decoration: BoxDecoration(
              color: surface.inkMuted.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isDark
                            ? const Color(0xFF030305)
                            : surface.inkPrimary,
                        border: Border.all(color: surface.accent, width: 1.2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '视界抽屉 · $totalCards 条上下文',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.heading(
                          surface.inkPrimary,
                          size: 13.5,
                        ),
                      ),
                    ),
                    GestureDetector(
                      key: const ValueKey<String>('deck-close'),
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onClose,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: surface.inkMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                if (items.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _DeckActionChip(
                        key: const ValueKey<String>('deck-eject-all'),
                        label: '全部喷出',
                        foreground: surface.accent,
                        background: surface.accent.withValues(alpha: 0.16),
                        border: surface.accent.withValues(alpha: 0.48),
                        bold: true,
                        onTap: () {
                          unawaited(HapticFeedback.mediumImpact());
                          widget.onEjectAllViaWhiteHole();
                        },
                      ),
                      _DeckActionChip(
                        key: const ValueKey<String>('deck-quote-all'),
                        label: '带去引用',
                        foreground: surface.inkPrimary,
                        background: surface.accentSecondary.withValues(
                          alpha: 0.14,
                        ),
                        border: surface.accentSecondary.withValues(alpha: 0.42),
                        bold: true,
                        onTap: () {
                          unawaited(HapticFeedback.selectionClick());
                          widget.onQuoteAll();
                        },
                      ),
                      _DeckActionChip(
                        key: const ValueKey<String>('deck-clear-all'),
                        label: '清空',
                        foreground: surface.inkSecondary,
                        background: surface.slipSurface,
                        border: surface.hairlineBorder,
                        onTap: () {
                          unawaited(HapticFeedback.mediumImpact());
                          widget.onClearAll();
                        },
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 0.8,
            color: surface.hairlineBorder.withValues(alpha: 0.75),
          ),
          if (ordered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Text(
                '暂无已收纳的视界上下文',
                style: PolyglotTypography.body(surface.inkMuted, size: 12.2),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                key: const ValueKey<String>('singularity-deck-list'),
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: ordered.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  indent: 16,
                  endIndent: 16,
                  thickness: 0.6,
                  color: surface.hairlineBorder.withValues(alpha: 0.55),
                ),
                itemBuilder: (context, index) => _buildEntryRow(
                  ordered[index],
                  surface: surface,
                  isDark: isDark,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEntryRow(
    SingularityCollectedEntry item, {
    required PolyglotSurfaceTheme surface,
    required bool isDark,
  }) {
    final isExpandedGroup =
        item.isGroup && _expandedGroupIds.contains(item.id);
    final itemAccent = accentForWorkspaceKind(
      item.kind,
      warmAccent: surface.accent,
      focusAccent: surface.accentSecondary,
      isDark: isDark,
    );
    final isCrossSession =
        widget.currentSessionId.isNotEmpty &&
        item.head.sessionId.isNotEmpty &&
        item.head.sessionId != widget.currentSessionId;

    final subtitleText = item.isGroup
        ? '临时组合(${item.groupSize}条) · 点此展开单条放出'
        : <String>[
            if (isCrossSession && item.head.sessionTitle.isNotEmpty)
              '来自 ${item.head.sessionTitle}',
            if (item.voiceDurationLabel != null)
              '语音 ${item.voiceDurationLabel}',
            item.preview,
          ].where((part) => part.trim().isNotEmpty).join(' · ');

    return Dismissible(
      key: ValueKey<String>('deck-item-${item.id}'),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => widget.onEjectViaWhiteHole(item),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        color: surface.accent.withValues(alpha: 0.16),
        child: Text(
          item.isGroup ? '45° 整组放出' : '45° 白洞放出',
          style: PolyglotTypography.mono(surface.accent, size: 11.0),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: item.isGroup
                ? () => setState(() {
                    if (!_expandedGroupIds.remove(item.id)) {
                      _expandedGroupIds.add(item.id);
                    }
                  })
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: (item.isGroup ? surface.accent : itemAccent)
                          .withValues(alpha: 0.14),
                    ),
                    child: Icon(
                      item.isGroup
                          ? Icons.layers_rounded
                          : iconForWorkspaceKind(item.kind),
                      size: 13,
                      color: item.isGroup ? surface.accent : itemAccent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.body(
                                  surface.inkPrimary,
                                  size: 12.6,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            ),
                            if (item.isGroup) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5,
                                  vertical: 1.5,
                                ),
                                decoration: BoxDecoration(
                                  color: surface.accent.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: surface.accent.withValues(
                                      alpha: 0.42,
                                    ),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  '×${item.groupSize}',
                                  style: PolyglotTypography.mono(
                                    surface.accent,
                                    size: 9.8,
                                    weight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.body(
                            surface.inkMuted,
                            size: 11.0,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _DeckActionChip(
                    key: ValueKey<String>('deck-quote-${item.id}'),
                    label: '引用',
                    foreground: surface.inkSecondary,
                    background: surface.slipSurface,
                    border: surface.hairlineBorder,
                    onTap: () => widget.onQuoteCards(
                      List<WorkspaceCardItem>.of(item.members),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _DeckActionChip(
                    key: ValueKey<String>('deck-eject-${item.id}'),
                    label: item.isGroup ? '整组放出' : '放出',
                    foreground: surface.accent,
                    background: surface.accent.withValues(alpha: 0.14),
                    border: surface.accent.withValues(alpha: 0.42),
                    bold: true,
                    onTap: () => widget.onEjectViaWhiteHole(item),
                  ),
                ],
              ),
            ),
          ),
          if (isExpandedGroup)
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 0, 16, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final member in item.members)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3.5),
                      child: Row(
                        children: [
                          Icon(
                            iconForWorkspaceKind(member.kind),
                            size: 11.0,
                            color: accentForWorkspaceKind(
                              member.kind,
                              warmAccent: surface.accent,
                              focusAccent: surface.accentSecondary,
                              isDark: isDark,
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              member.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.body(
                                surface.inkSecondary,
                                size: 11.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          _DeckActionChip(
                            key: ValueKey<String>(
                              'deck-quote-member-${member.id}',
                            ),
                            label: '引用',
                            foreground: surface.inkSecondary,
                            background: surface.slipSurface,
                            border: surface.hairlineBorder,
                            compact: true,
                            onTap: () => widget.onQuoteCards(
                              <WorkspaceCardItem>[member],
                            ),
                          ),
                          const SizedBox(width: 5),
                          _DeckActionChip(
                            key: ValueKey<String>(
                              'deck-eject-member-${member.id}',
                            ),
                            label: '单吐',
                            foreground: surface.accent,
                            background: surface.accent.withValues(alpha: 0.12),
                            border: surface.accent.withValues(alpha: 0.36),
                            compact: true,
                            onTap: () => widget.onEjectSingleMemberFromGroup
                                ?.call(item, member),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

final class _DeckActionChip extends StatelessWidget {
  const _DeckActionChip({
    super.key,
    required this.label,
    required this.foreground,
    required this.background,
    required this.border,
    required this.onTap,
    this.bold = false,
    this.compact = false,
  });

  final String label;
  final Color foreground;
  final Color background;
  final Color border;
  final VoidCallback onTap;
  final bool bold;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7.5 : 9.5,
          vertical: compact ? 3.0 : 4.5,
        ),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border, width: 0.85),
        ),
        child: Text(
          label,
          style: PolyglotTypography.mono(
            foreground,
            size: compact ? 9.8 : 10.6,
            weight: bold ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
