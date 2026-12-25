import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/quoted_prompt_parser.dart';
import 'room_style.dart';

/// Normalizes a quoted paragraph snippet for display and Markdown blockquote
/// prefixing.
String normalizeQuoteSnippet(String raw) {
  final normalized = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (normalized.isEmpty) return '';
  final lines = normalized
      .split('\n')
      .map((line) => line.trimRight())
      .where((line) => line.trim().isNotEmpty)
      .toList(growable: false);
  return lines.join('\n').trim();
}

/// Prefixes [prompt] with a clean Markdown blockquote of [quotedSnippet].
///
/// Returns `prompt.trim()` unchanged when [quotedSnippet] is null or blank, or
/// when [prompt] is an explicit shell (`!`/`!!`) or `/compact` command.
String formatPromptWithQuote(String prompt, String? quotedSnippet) {
  final cleanPrompt = prompt.trim();
  if (quotedSnippet == null) return cleanPrompt;
  final cleanQuote = normalizeQuoteSnippet(quotedSnippet);
  if (cleanQuote.isEmpty) return cleanPrompt;
  if (cleanPrompt.startsWith('!') ||
      cleanPrompt == '/compact' ||
      cleanPrompt.startsWith('/compact ')) {
    return cleanPrompt;
  }
  final blockquote = cleanQuote
      .split('\n')
      .map((line) => '> $line')
      .join('\n');
  if (cleanPrompt.isEmpty) return blockquote;
  return '$blockquote\n\n$cleanPrompt';
}

/// Sleek, dismissible quote strip pinned above the composer when the user
/// selects "Quote & ask" on an assistant paragraph.
final class RoomQuoteStrip extends StatelessWidget {
  const RoomQuoteStrip({
    super.key,
    required this.snippet,
    required this.onDismiss,
    this.roomStyle,
    this.isRoomMode = false,
  });

  final String snippet;
  final VoidCallback onDismiss;
  final RoomStyle? roomStyle;
  final bool isRoomMode;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = roomStyle ?? RoomStyle.editorialNight;
    final bg = isRoomMode ? style.cardBg : colors.bgSubtle;
    final border = isRoomMode ? style.hairlineColor : colors.borderSubtle;
    final accent = isRoomMode ? style.accentWarm : colors.accentPrimary;
    final textColor = isRoomMode ? style.inkSecondary : colors.textSecondary;
    final mutedColor = isRoomMode ? style.inkMuted : colors.textMuted;
    final segments = parseQuotedSnippetSegments(snippet);
    final isMultiSegment = segments.length >= 2;
    final singleSource = segments.length == 1 ? segments.first.source : '';
    final preview = segments.isNotEmpty
        ? segments.first.title
        : snippet.replaceAll(RegExp(r'\s+'), ' ').trim();

    return Container(
      key: const ValueKey<String>('room-quote-strip'),
      padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(
          isRoomMode ? (style.cardRadius - 2).clamp(0.0, 28.0) : 11,
        ),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 2.5,
            height: 26,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: isMultiSegment
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '引用 ${segments.length} 段上下文',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.mono(
                          accent,
                          size: 11.2,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        preview,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          mutedColor,
                          size: 11.5,
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (singleSource.isNotEmpty)
                        Text(
                          singleSource,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            accent,
                            size: 10.2,
                            weight: FontWeight.w600,
                          ),
                        ),
                      Text(
                        preview,
                        maxLines: singleSource.isNotEmpty ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          textColor,
                          size: 12.5,
                        ).copyWith(height: 1.38),
                      ),
                    ],
                  ),
          ),
          const SizedBox(width: 4),
          Semantics(
            button: true,
            label: 'Clear quoted snippet',
            child: InkWell(
              key: const ValueKey<String>('room-quote-strip-dismiss'),
              borderRadius: BorderRadius.circular(999),
              onTap: () {
                HapticFeedback.selectionClick();
                onDismiss();
              },
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  Icons.close_rounded,
                  size: 15,
                  color: mutedColor,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Serene inline action bar revealed beneath a softly marked assistant
/// paragraph (`Quote & ask` / `Copy` / optional `浮起`).
final class RoomParagraphQuoteBar extends StatelessWidget {
  const RoomParagraphQuoteBar({
    super.key,
    required this.roomStyle,
    required this.isRoomMode,
    required this.onQuoteAndAsk,
    required this.onCopy,
    this.onFloatBlock,
  });

  final RoomStyle roomStyle;
  final bool isRoomMode;
  final VoidCallback onQuoteAndAsk;
  final VoidCallback onCopy;
  final VoidCallback? onFloatBlock;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bg = isRoomMode ? roomStyle.cardBg : colors.bgElevated;
    final border = isRoomMode ? roomStyle.hairlineColor : colors.borderSubtle;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;
    final secondary = isRoomMode ? roomStyle.inkSecondary : colors.textSecondary;

    final quoteLabel = roomStyle.text(
      'quote.action_ask',
      fallback: 'Quote & ask',
    );
    final copyLabel = roomStyle.text(
      'quote.action_copy',
      fallback: 'Copy',
    );

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Container(
        key: const ValueKey<String>('room-paragraph-action-bar'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ParagraphActionChip(
              key: const ValueKey<String>('room-paragraph-quote-btn'),
              icon: Icons.format_quote_rounded,
              label: quoteLabel,
              color: accent,
              onTap: onQuoteAndAsk,
            ),
            Container(
              width: 1,
              height: 14,
              color: border,
            ),
            _ParagraphActionChip(
              key: const ValueKey<String>('room-paragraph-copy-btn'),
              icon: Icons.copy_rounded,
              label: copyLabel,
              color: secondary,
              onTap: onCopy,
            ),
            if (onFloatBlock != null) ...[
              Container(
                width: 1,
                height: 14,
                color: border,
              ),
              _ParagraphActionChip(
                key: const ValueKey<String>('room-paragraph-float-btn'),
                icon: Icons.open_in_new_rounded,
                label: '浮起',
                color: accent,
                onTap: onFloatBlock!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

final class _ParagraphActionChip extends StatelessWidget {
  const _ParagraphActionChip({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: color),
            const SizedBox(width: 5),
            Text(
              label,
              style: PolyglotTypography.uiLabel(
                color,
                size: 11.5,
                weight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
