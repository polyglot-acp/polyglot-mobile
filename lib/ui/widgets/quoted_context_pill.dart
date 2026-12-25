import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/quoted_prompt_parser.dart';
import 'room_style.dart';

/// Collapsible darkroom quote capsule rendered inside a user message bubble
/// whenever the outgoing prompt carries leading `> [...]` quoted context.
///
/// - 1 segment: compact single-line quote strip (source + title) expanding
///   in-place on tap to reveal the full quoted passage.
/// - >= 2 segments: compact `引用 N 段上下文 ▾` badge expanding in-place into
///   a scannable stack of per-segment cards.
final class QuotedContextPill extends StatefulWidget {
  const QuotedContextPill({
    super.key,
    required this.segments,
    required this.isRoomMode,
    required this.roomStyle,
  });

  final List<QuotedPromptSegment> segments;
  final bool isRoomMode;
  final RoomStyle roomStyle;

  @override
  State<QuotedContextPill> createState() => _QuotedContextPillState();
}

final class _QuotedContextPillState extends State<QuotedContextPill> {
  bool _expanded = false;

  void _toggle() {
    HapticFeedback.selectionClick();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final segments = widget.segments;
    if (segments.isEmpty) return const SizedBox.shrink();

    final colors = context.colors;
    final style = widget.roomStyle;
    final isRoom = widget.isRoomMode;
    final accent = isRoom ? style.accentWarm : colors.accentPrimary;
    final pillBg = isRoom
        ? Color.alphaBlend(
            accent.withValues(alpha: 0.06),
            style.cardBg,
          )
        : colors.bgSubtle;
    final border = isRoom
        ? accent.withValues(alpha: 0.28)
        : colors.borderSubtle;
    final primaryInk = isRoom ? style.inkPrimary : colors.textPrimary;
    final secondaryInk = isRoom ? style.inkSecondary : colors.textSecondary;
    final mutedInk = isRoom ? style.inkMuted : colors.textMuted;

    if (segments.length == 1) {
      return _buildSingleSegment(
        segment: segments.first,
        accent: accent,
        pillBg: pillBg,
        border: border,
        primaryInk: primaryInk,
        secondaryInk: secondaryInk,
        mutedInk: mutedInk,
      );
    }

    return _buildMultiSegments(
      segments: segments,
      accent: accent,
      pillBg: pillBg,
      border: border,
      primaryInk: primaryInk,
      secondaryInk: secondaryInk,
      mutedInk: mutedInk,
    );
  }

  Widget _buildSingleSegment({
    required QuotedPromptSegment segment,
    required Color accent,
    required Color pillBg,
    required Color border,
    required Color primaryInk,
    required Color secondaryInk,
    required Color mutedInk,
  }) {
    final hasSource = segment.source.isNotEmpty;
    return GestureDetector(
      key: const ValueKey<String>('user-quote-pill-single'),
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
        decoration: BoxDecoration(
          color: pillBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border, width: 0.85),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 2.5,
                  height: 15,
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    hasSource
                        ? '${segment.source} · ${segment.title}'
                        : segment.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      secondaryInk,
                      size: 11.6,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 15,
                  color: mutedInk,
                ),
              ],
            ),
            if (_expanded) ...[
              const SizedBox(height: 6),
              Container(
                key: const ValueKey<String>('user-quote-pill-expanded-body'),
                width: double.infinity,
                padding: const EdgeInsets.only(left: 9.5, top: 2),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: accent.withValues(alpha: 0.45),
                      width: 1.5,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasSource)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          segment.source,
                          style: PolyglotTypography.mono(
                            accent,
                            size: 10.0,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    SelectableText(
                      segment.body,
                      style: PolyglotTypography.body(
                        primaryInk,
                        size: 12.2,
                      ).copyWith(height: 1.46),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMultiSegments({
    required List<QuotedPromptSegment> segments,
    required Color accent,
    required Color pillBg,
    required Color border,
    required Color primaryInk,
    required Color secondaryInk,
    required Color mutedInk,
  }) {
    final badgeLabel =
        '引用 ${segments.length} 段上下文 ${_expanded ? '▴' : '▾'}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          key: const ValueKey<String>('user-quote-pill-multi'),
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: border, width: 0.85),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.format_quote_rounded,
                  size: 13.5,
                  color: accent,
                ),
                const SizedBox(width: 5),
                Text(
                  badgeLabel,
                  style: PolyglotTypography.mono(
                    accent,
                    size: 11.2,
                    weight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_expanded)
          Container(
            key: const ValueKey<String>('user-quote-pill-expanded-list'),
            margin: const EdgeInsets.only(top: 7),
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < segments.length; i++)
                    Container(
                      margin: EdgeInsets.only(
                        bottom: i < segments.length - 1 ? 5 : 0,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6.5,
                      ),
                      decoration: BoxDecoration(
                        color: pillBg,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: border, width: 0.75),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Text(
                                '#${i + 1}',
                                style: PolyglotTypography.mono(
                                  mutedInk,
                                  size: 9.8,
                                  weight: FontWeight.w600,
                                ),
                              ),
                              if (segments[i].source.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    segments[i].source,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.mono(
                                      accent,
                                      size: 10.0,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            segments[i].body,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.body(
                              secondaryInk,
                              size: 11.8,
                            ).copyWith(height: 1.42),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
