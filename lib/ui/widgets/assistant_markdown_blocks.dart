import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'inline_image_lightbox.dart';
import 'rich_inline_markdown.dart';
import 'room_quote_strip.dart';
import 'room_style.dart';

/// Parsed top-level block of an assistant Markdown message.
sealed class AssistantMarkdownBlock {
  const AssistantMarkdownBlock();
}

final class AssistantProseBlock extends AssistantMarkdownBlock {
  const AssistantProseBlock({
    required this.index,
    required this.rawMarkdown,
    required this.quoteText,
  });

  final int index;
  final String rawMarkdown;
  final String quoteText;
}

final class AssistantCodeBlock extends AssistantMarkdownBlock {
  const AssistantCodeBlock({required this.rawMarkdown});

  final String rawMarkdown;
}

final class AssistantImageBlock extends AssistantMarkdownBlock {
  const AssistantImageBlock({
    required this.alt,
    required this.rawSource,
    required this.localPath,
  });

  final String alt;
  final String rawSource;
  final String localPath;
}

final RegExp _fenceOpenRe = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
final RegExp _displayMathFenceRe = RegExp(r'^ {0,3}\$\$[ \t]*$');
final RegExp _linkRefDefRe = RegExp(r'^ {0,3}\[([^\]^\r\n][^\]]*)\]:\s+\S');
final RegExp _bareListOrQuotePrefixRe = RegExp(
  r'^ {0,3}(?:(?:>\s*)+|(?:[-*+]|\d+[.)])\s+)$',
);
final RegExp _tableSeparatorLineRe = RegExp(
  r'^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$',
);

bool _isEscapedAt(String text, int index) {
  var backslashes = 0;
  var pos = index - 1;
  while (pos >= 0 && text[pos] == '\\') {
    backslashes++;
    pos--;
  }
  return backslashes.isOdd;
}

bool _isInsideMarkdownLink(String text, int imageStart, int imageEnd) {
  // Look backward on the current line for an unclosed `[` that wraps this
  // image (e.g. `[![Thumb](/tmp/a.png)](https://example.com)`).
  var left = imageStart - 1;
  var foundOpenBracket = false;
  while (left >= 0 && text[left] != '\n') {
    final ch = text[left];
    if (ch == ']' && !_isEscapedAt(text, left)) {
      break;
    }
    if (ch == '[' && !_isEscapedAt(text, left)) {
      // Ensure it is a link `[` and not another image `![`.
      if (left == 0 || text[left - 1] != '!' || _isEscapedAt(text, left - 1)) {
        foundOpenBracket = true;
      }
      break;
    }
    left--;
  }
  if (!foundOpenBracket) return false;

  // Confirm a matching `](...)` or `][...]` closes the outer link on the same
  // line.
  var right = imageEnd;
  while (right < text.length && text[right] != '\n') {
    final ch = text[right];
    if (ch == '\\' && right + 1 < text.length) {
      right += 2;
      continue;
    }
    if (ch == ']' && right + 1 < text.length) {
      final next = text[right + 1];
      if (next == '(' || next == '[') return true;
      return false;
    }
    right++;
  }
  return false;
}

bool _isInsideMarkdownTableRow(String text, int imageStart, int imageEnd) {
  final prevNewline = text.lastIndexOf('\n', imageStart > 0 ? imageStart - 1 : 0);
  final lineStart = prevNewline < 0 || imageStart == 0 ? 0 : prevNewline + 1;
  final nextNewline = text.indexOf('\n', imageEnd);
  final lineEnd = nextNewline < 0 ? text.length : nextNewline;
  final line = text.substring(lineStart, lineEnd).trim();
  if (line.startsWith('|')) return true;
  if (!line.contains('|')) return false;
  for (final chunkLine in text.split('\n')) {
    if (_tableSeparatorLineRe.hasMatch(chunkLine)) {
      return true;
    }
  }
  return false;
}

bool _isClosingFence(String line, String fenceChar, int fenceLen) {
  var i = 0;
  var leadingSpaces = 0;
  while (i < line.length && line[i] == ' ' && leadingSpaces < 3) {
    leadingSpaces++;
    i++;
  }
  var count = 0;
  while (i < line.length && line[i] == fenceChar) {
    count++;
    i++;
  }
  if (count < fenceLen) return false;
  while (i < line.length) {
    final ch = line[i];
    if (ch != ' ' && ch != '\t') return false;
    i++;
  }
  return true;
}

({int end, String alt, String rawDest})? _tryParseMarkdownImageAt(
  String text,
  int start,
) {
  if (start + 4 >= text.length || text[start] != '!' || text[start + 1] != '[') {
    return null;
  }

  // Parse [alt] respecting escapes and balanced nested brackets.
  var i = start + 2;
  var bracketDepth = 1;
  while (i < text.length && bracketDepth > 0) {
    final ch = text[i];
    if (ch == '\\' && i + 1 < text.length) {
      i += 2;
      continue;
    }
    if (ch == '[') {
      bracketDepth++;
    } else if (ch == ']') {
      bracketDepth--;
      if (bracketDepth == 0) break;
    }
    i++;
  }
  if (bracketDepth != 0 || i + 1 >= text.length || text[i + 1] != '(') {
    return null;
  }
  final alt = text.substring(start + 2, i);

  // Parse (destination [optional title]).
  var j = i + 2;
  while (j < text.length && (text[j] == ' ' || text[j] == '\t')) {
    j++;
  }
  if (j >= text.length) return null;

  late final String rawDest;
  if (text[j] == '<') {
    final destStart = j;
    j++;
    while (j < text.length && text[j] != '>' && text[j] != '\n') {
      if (text[j] == '\\' && j + 1 < text.length) {
        j += 2;
        continue;
      }
      j++;
    }
    if (j >= text.length || text[j] != '>') return null;
    rawDest = text.substring(destStart, j + 1);
    j++;
  } else {
    final destStart = j;
    var parenDepth = 0;
    while (j < text.length) {
      final ch = text[j];
      if (ch == '\\' && j + 1 < text.length) {
        j += 2;
        continue;
      }
      if (ch == ' ' || ch == '\t' || ch == '\n') {
        break;
      }
      if (ch == '(') {
        parenDepth++;
      } else if (ch == ')') {
        if (parenDepth == 0) break;
        parenDepth--;
      }
      j++;
    }
    if (j == destStart) return null;
    rawDest = text.substring(destStart, j);
  }

  // Skip whitespace and optional Markdown title ("...", '...', (...)) before ')'.
  while (j < text.length &&
      (text[j] == ' ' || text[j] == '\t' || text[j] == '\n')) {
    j++;
  }
  if (j < text.length &&
      (text[j] == '"' || text[j] == "'" || text[j] == '(')) {
    final closeChar = text[j] == '(' ? ')' : text[j];
    j++;
    while (j < text.length && text[j] != closeChar) {
      if (text[j] == '\\' && j + 1 < text.length) {
        j += 2;
        continue;
      }
      j++;
    }
    if (j >= text.length || text[j] != closeChar) return null;
    j++;
    while (j < text.length &&
        (text[j] == ' ' || text[j] == '\t' || text[j] == '\n')) {
      j++;
    }
  }

  if (j >= text.length || text[j] != ')') return null;
  return (end: j + 1, alt: alt, rawDest: rawDest);
}

/// Splits assistant [markdown] into top-level prose paragraphs, intact fenced
/// code blocks, and inline local image embeds (`![alt](/abs/path)` or
/// `![alt](file:///abs/path)`).
List<AssistantMarkdownBlock> parseAssistantMarkdownBlocks(String markdown) {
  final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) return const <AssistantMarkdownBlock>[];

  final lines = normalized.split('\n');

  // First pass: collect top-level link reference definitions outside code
  // fences and display math so reference-style links (`[Docs][docs]`) remain
  // resolvable when paragraphs are rendered independently.
  final linkRefDefs = <String, String>{};
  {
    String? scanFenceChar;
    var scanFenceLen = 0;
    var scanDisplayMath = false;
    for (final line in lines) {
      if (scanFenceChar != null) {
        if (_isClosingFence(line, scanFenceChar, scanFenceLen)) {
          scanFenceChar = null;
          scanFenceLen = 0;
        }
        continue;
      }
      if (_displayMathFenceRe.hasMatch(line)) {
        scanDisplayMath = !scanDisplayMath;
        continue;
      }
      if (scanDisplayMath) continue;

      final fenceMatch = _fenceOpenRe.firstMatch(line);
      if (fenceMatch != null) {
        final marker = fenceMatch.group(1)!;
        final info = fenceMatch.group(2) ?? '';
        if (marker[0] != '`' || !info.contains('`')) {
          scanFenceChar = marker[0];
          scanFenceLen = marker.length;
          continue;
        }
      }
      final refMatch = _linkRefDefRe.firstMatch(line);
      if (refMatch != null) {
        final label = refMatch.group(1)!.trim().toLowerCase();
        if (label.isNotEmpty) {
          linkRefDefs.putIfAbsent(label, () => line);
        }
      }
    }
  }

  final blocks = <AssistantMarkdownBlock>[];
  final proseBuf = <String>[];
  final codeBuf = <String>[];
  String? activeFenceChar;
  var activeFenceLen = 0;
  var inDisplayMath = false;
  var proseIndex = 0;

  void emitProseText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;

    // Pure link-reference-definition paragraphs are non-visual metadata;
    // their definitions are appended to referencing prose blocks instead.
    if (linkRefDefs.isNotEmpty) {
      final chunkLines = trimmed
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .toList(growable: false);
      if (chunkLines.isNotEmpty &&
          chunkLines.every((l) => _linkRefDefRe.hasMatch(l))) {
        return;
      }
    }

    final quote = normalizeQuoteSnippet(trimmed);
    var renderMarkdown = trimmed;
    if (linkRefDefs.isNotEmpty && trimmed.contains('[')) {
      final lower = trimmed.toLowerCase();
      final neededDefs = <String>[];
      for (final entry in linkRefDefs.entries) {
        if (lower.contains('[${entry.key}]')) {
          neededDefs.add(entry.value);
        }
      }
      if (neededDefs.isNotEmpty) {
        renderMarkdown = '$trimmed\n\n${neededDefs.join('\n')}';
      }
    }

    blocks.add(
      AssistantProseBlock(
        index: proseIndex++,
        rawMarkdown: renderMarkdown,
        quoteText: quote.isNotEmpty ? quote : trimmed,
      ),
    );
  }

  void flushProse() {
    if (proseBuf.isEmpty) return;
    final combined = proseBuf.join('\n').trim();
    proseBuf.clear();
    if (combined.isEmpty) return;

    // Extract local Markdown image embeds while skipping inline code spans,
    // escaped `\![`, and remote/relative images.
    var cursor = 0;
    var i = 0;
    var foundLocalImage = false;
    while (i < combined.length) {
      final ch = combined[i];
      if (ch == '\\' && i + 1 < combined.length) {
        i += 2;
        continue;
      }
      if (ch == '`') {
        var ticks = 1;
        while (i + ticks < combined.length && combined[i + ticks] == '`') {
          ticks++;
        }
        var search = i + ticks;
        var closedAt = -1;
        while (search < combined.length) {
          if (combined[search] == '`') {
            var run = 1;
            while (search + run < combined.length &&
                combined[search + run] == '`') {
              run++;
            }
            if (run == ticks) {
              closedAt = search + run;
              break;
            }
            search += run;
            continue;
          }
          search++;
        }
        i = closedAt >= 0 ? closedAt : i + ticks;
        continue;
      }

      if (ch == '!' && i + 1 < combined.length && combined[i + 1] == '[') {
        final parsed = _tryParseMarkdownImageAt(combined, i);
        if (parsed != null &&
            !_isInsideMarkdownLink(combined, i, parsed.end) &&
            !_isInsideMarkdownTableRow(combined, i, parsed.end)) {
          final localPath = resolveLocalMarkdownImagePath(parsed.rawDest);
          if (localPath != null) {
            foundLocalImage = true;
            // Absorb bare list/blockquote markers (`- `, `1. `, `> `) when the
            // local image is the sole payload on its line so no dangling `-`
            // or `>` prose block is emitted.
            var sliceEnd = i;
            var nextCursor = parsed.end;
            final prevNl = i == 0 ? -1 : combined.lastIndexOf('\n', i - 1);
            final lineStart = prevNl < 0 ? 0 : prevNl + 1;
            final nextNl = combined.indexOf('\n', parsed.end);
            final lineEnd = nextNl < 0 ? combined.length : nextNl;
            final linePrefix = combined.substring(lineStart, i);
            final lineSuffix = combined.substring(parsed.end, lineEnd);
            if (lineStart >= cursor &&
                linePrefix.isNotEmpty &&
                lineSuffix.trim().isEmpty &&
                _bareListOrQuotePrefixRe.hasMatch(linePrefix)) {
              sliceEnd = lineStart;
              nextCursor = nextNl >= 0 ? nextNl + 1 : lineEnd;
            }
            if (sliceEnd > cursor) {
              emitProseText(combined.substring(cursor, sliceEnd));
            }
            blocks.add(
              AssistantImageBlock(
                alt: parsed.alt.trim(),
                rawSource: parsed.rawDest.trim(),
                localPath: localPath,
              ),
            );
            cursor = nextCursor;
            i = nextCursor;
            continue;
          }
        }
      }
      i++;
    }

    if (!foundLocalImage) {
      emitProseText(combined);
    } else if (cursor < combined.length) {
      emitProseText(combined.substring(cursor));
    }
  }

  for (final line in lines) {
    if (activeFenceChar != null) {
      codeBuf.add(line);
      if (_isClosingFence(line, activeFenceChar, activeFenceLen)) {
        blocks.add(AssistantCodeBlock(rawMarkdown: codeBuf.join('\n')));
        codeBuf.clear();
        activeFenceChar = null;
        activeFenceLen = 0;
      }
      continue;
    }

    if (inDisplayMath) {
      proseBuf.add(line);
      if (_displayMathFenceRe.hasMatch(line)) {
        inDisplayMath = false;
      }
      continue;
    }

    if (_displayMathFenceRe.hasMatch(line)) {
      inDisplayMath = true;
      proseBuf.add(line);
      continue;
    }

    final fenceMatch = _fenceOpenRe.firstMatch(line);
    if (fenceMatch != null) {
      final marker = fenceMatch.group(1)!;
      final info = fenceMatch.group(2) ?? '';
      // CommonMark §4.5: backtick fence info strings cannot contain backticks.
      if (marker[0] != '`' || !info.contains('`')) {
        flushProse();
        activeFenceChar = marker[0];
        activeFenceLen = marker.length;
        codeBuf.add(line);
        continue;
      }
    }

    if (line.trim().isEmpty) {
      flushProse();
      continue;
    }

    proseBuf.add(line);
  }

  if (codeBuf.isNotEmpty) {
    blocks.add(AssistantCodeBlock(rawMarkdown: codeBuf.join('\n')));
  }
  flushProse();

  return List<AssistantMarkdownBlock>.unmodifiable(blocks);
}

/// Wraps an individual assistant Markdown block (prose, callout, highlight,
/// code block, or image caption) with fine-grained horizontal Zero-Lift peel.
typedef AssistantBlockPeelWrapper = Widget Function(
  BuildContext context, {
  required int blockIndex,
  required String blockMarkdown,
  required String blockPlainText,
  required bool isCodeBlock,
  required Widget child,
});

/// Invoked when the user taps the quick `浮起` button on a marked block.
typedef AssistantBlockFloatCallback = void Function({
  required int blockIndex,
  required String blockMarkdown,
  required String blockPlainText,
  required bool isCodeBlock,
  required bool isSingleBlockMessage,
  Offset? originGlobalPos,
});

/// Renders an assistant Markdown message with:
/// - Interactive paragraph & code-block tap-to-quote / `浮起` (preserving link
///   taps, code copy, and long-press text selection);
/// - Optional fine-grained per-block Zero-Lift peel wrapping for multi-block
///   replies;
/// - Inline local image cards (`Image.file`) with tap-to-open lightbox.
final class AssistantMarkdownBody extends StatelessWidget {
  const AssistantMarkdownBody({
    super.key,
    required this.entryId,
    required this.data,
    required this.isStreaming,
    this.isRoomMode = false,
    this.roomStyle,
    this.baseTextStyle,
    this.markedParagraphKey,
    this.onToggleMarkParagraph,
    this.onQuoteParagraph,
    this.onFloatBlock,
    this.blockPeelWrapper,
    this.onTapLink,
  });

  final String entryId;
  final String data;
  final bool isStreaming;
  final bool isRoomMode;
  final RoomStyle? roomStyle;
  final TextStyle? baseTextStyle;

  /// Currently marked paragraph/block identifier across the timeline so only
  /// one inline action bar stays open at a time.
  final String? markedParagraphKey;
  final ValueChanged<String?>? onToggleMarkParagraph;
  final ValueChanged<String>? onQuoteParagraph;
  final AssistantBlockFloatCallback? onFloatBlock;
  final AssistantBlockPeelWrapper? blockPeelWrapper;
  final void Function(String url, String title)? onTapLink;

  @override
  Widget build(BuildContext context) {
    final style =
        roomStyle ??
        (context.isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final colors = context.colors;
    final blocks = parseAssistantMarkdownBlocks(data);
    if (blocks.isEmpty) {
      return const SizedBox.shrink();
    }

    final effectiveBaseStyle =
        baseTextStyle ??
        (isRoomMode
            ? PolyglotTypography.body(style.inkPrimary, size: 14.5).copyWith(
                height: 1.62,
              )
            : PolyglotTypography.body(colors.textPrimary));

    final interactiveQuote =
        !isStreaming &&
        onToggleMarkParagraph != null &&
        onQuoteParagraph != null;
    final isSingleBlock = blocks.length == 1;
    final enableBlockPeel = !isStreaming && !isSingleBlock && blockPeelWrapper != null;

    Widget wrapBlock({
      required int blockIndex,
      required String blockMarkdown,
      required String blockPlainText,
      required bool isCodeBlock,
      required Widget child,
    }) {
      if (!enableBlockPeel) return child;
      return blockPeelWrapper!(
        context,
        blockIndex: blockIndex,
        blockMarkdown: blockMarkdown,
        blockPlainText: blockPlainText,
        isCodeBlock: isCodeBlock,
        child: child,
      );
    }

    // Place a single SelectionArea around the message so long-press text
    // selection works across prose while child GestureDetectors win quick taps
    // and innermost TextSpan link recognizers still win link taps.
    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            switch (blocks[i]) {
              AssistantImageBlock(:final alt, :final localPath) =>
                wrapBlock(
                  blockIndex: i,
                  blockMarkdown: alt.isNotEmpty ? '![$alt]($localPath)' : localPath,
                  blockPlainText: alt.isNotEmpty ? alt : 'Image',
                  isCodeBlock: false,
                  child: SelectionContainer.disabled(
                    child: InlineLocalImageCard(
                      localPath: localPath,
                      alt: alt,
                      roomStyle: style,
                      isRoomMode: isRoomMode,
                    ),
                  ),
                ),
              AssistantCodeBlock(:final rawMarkdown) => wrapBlock(
                blockIndex: i,
                blockMarkdown: rawMarkdown,
                blockPlainText: rawMarkdown,
                isCodeBlock: true,
                child: _buildCodeBlock(
                  context,
                  style: style,
                  baseTextStyle: effectiveBaseStyle,
                  blockIndex: i,
                  blockKey: '$entryId::code-$i',
                  rawMarkdown: rawMarkdown,
                  interactive: interactiveQuote,
                  isSingleBlock: isSingleBlock,
                ),
              ),
              AssistantProseBlock(
                :final index,
                :final rawMarkdown,
                :final quoteText,
              ) =>
                wrapBlock(
                  blockIndex: i,
                  blockMarkdown: rawMarkdown,
                  blockPlainText: quoteText,
                  isCodeBlock: false,
                  child: _buildProseBlock(
                    context,
                    style: style,
                    colors: colors,
                    baseTextStyle: effectiveBaseStyle,
                    blockIndex: i,
                    blockKey: '$entryId::$index',
                    rawMarkdown: rawMarkdown,
                    quoteText: quoteText,
                    interactive: interactiveQuote,
                    isSingleBlock: isSingleBlock,
                  ),
                ),
            },
          ],
        ],
      ),
    );
  }

  Widget _buildCodeBlock(
    BuildContext context, {
    required RoomStyle style,
    required TextStyle baseTextStyle,
    required int blockIndex,
    required String blockKey,
    required String rawMarkdown,
    required bool interactive,
    required bool isSingleBlock,
  }) {
    final codeWidget = PolyglotSimpleMarkdown(
      data: rawMarkdown,
      isStreaming: isStreaming,
      selectable: false,
      baseTextStyle: baseTextStyle,
      onTapLink: onTapLink,
    );
    if (!interactive) return codeWidget;

    final isMarked = markedParagraphKey == blockKey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          key: ValueKey<String>('assistant-code-block-$blockKey'),
          behavior: HitTestBehavior.translucent,
          onTap: () {
            HapticFeedback.selectionClick();
            onToggleMarkParagraph!(isMarked ? null : blockKey);
          },
          child: codeWidget,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutQuart,
          alignment: Alignment.topLeft,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: isMarked
                ? SelectionContainer.disabled(
                    child: Builder(
                      builder: (barContext) => RoomParagraphQuoteBar(
                        key: ValueKey<String>('quote-bar-$blockKey'),
                        roomStyle: style,
                        isRoomMode: isRoomMode,
                        onQuoteAndAsk: () {
                          onToggleMarkParagraph!(null);
                          onQuoteParagraph!(rawMarkdown);
                        },
                        onCopy: () {
                          Clipboard.setData(ClipboardData(text: rawMarkdown));
                          onToggleMarkParagraph!(null);
                        },
                        onFloatBlock: onFloatBlock == null
                            ? null
                            : () {
                                final origin = _centerOf(barContext);
                                onToggleMarkParagraph!(null);
                                onFloatBlock!(
                                  blockIndex: blockIndex,
                                  blockMarkdown: rawMarkdown,
                                  blockPlainText: rawMarkdown,
                                  isCodeBlock: true,
                                  isSingleBlockMessage: isSingleBlock,
                                  originGlobalPos: origin,
                                );
                              },
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  static Offset? _centerOf(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  Widget _buildProseBlock(
    BuildContext context, {
    required RoomStyle style,
    required PolyglotColors colors,
    required TextStyle baseTextStyle,
    required int blockIndex,
    required String blockKey,
    required String rawMarkdown,
    required String quoteText,
    required bool interactive,
    required bool isSingleBlock,
  }) {
    final isMarked = interactive && markedParagraphKey == blockKey;
    final accent = isRoomMode ? style.accentWarm : colors.accentPrimary;
    final markBg = isMarked
        ? accent.withValues(alpha: isRoomMode ? 0.10 : 0.09)
        : Colors.transparent;

    final markdownWidget = RichInlineMarkdown(
      data: rawMarkdown,
      isStreaming: isStreaming,
      selectable: false,
      isRoomMode: isRoomMode,
      roomStyle: style,
      baseTextStyle: baseTextStyle,
      onTapLink: onTapLink,
    );

    if (!interactive) {
      return markdownWidget;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          key: ValueKey<String>('assistant-paragraph-$blockKey'),
          behavior: HitTestBehavior.translucent,
          onTap: () {
            HapticFeedback.selectionClick();
            onToggleMarkParagraph!(isMarked ? null : blockKey);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutQuart,
            padding: EdgeInsets.symmetric(
              horizontal: isMarked ? 8 : 0,
              vertical: isMarked ? 5 : 1,
            ),
            decoration: BoxDecoration(
              color: markBg,
              borderRadius: BorderRadius.circular(8),
              border: Border(
                bottom: BorderSide(
                  color: isMarked
                      ? accent.withValues(alpha: 0.65)
                      : Colors.transparent,
                  width: 1.2,
                ),
              ),
            ),
            child: markdownWidget,
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutQuart,
          alignment: Alignment.topLeft,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutQuart,
            switchOutCurve: Curves.easeOutQuart,
            child: isMarked
                ? SelectionContainer.disabled(
                    child: Builder(
                      builder: (barContext) => RoomParagraphQuoteBar(
                        key: ValueKey<String>('quote-bar-$blockKey'),
                        roomStyle: style,
                        isRoomMode: isRoomMode,
                        onQuoteAndAsk: () {
                          onToggleMarkParagraph!(null);
                          onQuoteParagraph!(quoteText);
                        },
                        onCopy: () {
                          Clipboard.setData(ClipboardData(text: quoteText));
                          onToggleMarkParagraph!(null);
                        },
                        onFloatBlock: onFloatBlock == null
                            ? null
                            : () {
                                final origin = _centerOf(barContext);
                                onToggleMarkParagraph!(null);
                                onFloatBlock!(
                                  blockIndex: blockIndex,
                                  blockMarkdown: rawMarkdown,
                                  blockPlainText: quoteText,
                                  isCodeBlock: false,
                                  isSingleBlockMessage: isSingleBlock,
                                  originGlobalPos: origin,
                                );
                              },
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }
}
