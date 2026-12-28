import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/quoted_prompt_parser.dart';
import 'inline_image_lightbox.dart';
import 'remote_media_image.dart';
import 'responsive_markdown_table.dart';
import 'rich_inline_markdown.dart';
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

final RegExp _bareListOrQuotePrefixRe = RegExp(
  r'^ {0,3}(?:(?:>\s*)+|(?:[-*+]|\d+[.)])\s+)$',
);
final RegExp _tableSeparatorLineRe = RegExp(
  r'^\s*\|?\s*:?-{1,}:?\s*(?:\|\s*:?-{1,}:?\s*)+\|?\s*$',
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
/// code blocks, and inline image embeds (`![alt](/abs/path)`,
/// `![alt](file:///abs/path)`, and when [allowRelativeImages] is true,
/// workspace-relative paths such as `![alt](assets/chart.png)`).
List<AssistantMarkdownBlock> parseAssistantMarkdownBlocks(
  String markdown, {
  bool allowRelativeImages = false,
}) {
  final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) return const <AssistantMarkdownBlock>[];

  final lines = normalized.split('\n');

  // First pass: collect top-level link reference definitions outside code
  // fences and display math so reference-style links (`[Docs][docs]`) remain
  // resolvable when paragraphs are rendered independently.
  final linkRefDefs = collectMarkdownLinkRefDefs(lines);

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
    if (linkRefDefs.isNotEmpty && isPureMarkdownLinkRefBlock(trimmed)) {
      return;
    }

    final quote = normalizeQuoteSnippet(trimmed);
    final renderMarkdown = appendNeededMarkdownLinkRefDefs(trimmed, linkRefDefs);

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
          final localPath = resolveMarkdownImagePath(
            parsed.rawDest,
            allowRelative: allowRelativeImages,
          );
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
      if (isMarkdownClosingFence(line, activeFenceChar, activeFenceLen)) {
        blocks.add(AssistantCodeBlock(rawMarkdown: codeBuf.join('\n')));
        codeBuf.clear();
        activeFenceChar = null;
        activeFenceLen = 0;
      }
      continue;
    }

    if (inDisplayMath) {
      proseBuf.add(line);
      if (markdownDisplayMathFenceRe.hasMatch(line)) {
        inDisplayMath = false;
      }
      continue;
    }

    if (markdownDisplayMathFenceRe.hasMatch(line)) {
      inDisplayMath = true;
      proseBuf.add(line);
      continue;
    }

    final fenceMatch = markdownFenceOpenRe.firstMatch(line);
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

/// Renders an assistant Markdown message with:
/// - Fine-grained per-block Zero-Lift peel wrapping for multi-block replies
///   (routing all block quoting through the Singularity spatial workspace);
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
    this.blockPeelWrapper,
    this.onTapLink,
    this.remoteMediaContext,
  });

  final String entryId;
  final String data;
  final bool isStreaming;
  final bool isRoomMode;
  final RoomStyle? roomStyle;
  final TextStyle? baseTextStyle;
  final AssistantBlockPeelWrapper? blockPeelWrapper;
  final void Function(String url, String title)? onTapLink;

  /// Optional remote Relay Hub media context; when non-null, inline image
  /// blocks stream over HTTP binary streams instead of local filesystem reads.
  final PdaRemoteMediaContext? remoteMediaContext;

  @override
  Widget build(BuildContext context) {
    final style =
        roomStyle ??
        (context.isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final colors = context.colors;
    final blocks = parseAssistantMarkdownBlocks(
      data,
      allowRelativeImages: remoteMediaContext != null,
    );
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

    final isSingleBlock = blocks.length == 1;
    final enableBlockPeel =
        !isStreaming && !isSingleBlock && blockPeelWrapper != null;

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

    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            switch (blocks[i]) {
              AssistantImageBlock(:final alt, :final localPath) => wrapBlock(
                blockIndex: i,
                blockMarkdown: alt.isNotEmpty
                    ? '![$alt]($localPath)'
                    : localPath,
                blockPlainText: alt.isNotEmpty ? alt : 'Image',
                isCodeBlock: false,
                child: SelectionContainer.disabled(
                  child: remoteMediaContext != null
                      ? InlineRemoteImageCard(
                          remotePath: localPath,
                          remoteContext: remoteMediaContext!,
                          alt: alt,
                          roomStyle: style,
                          isRoomMode: isRoomMode,
                        )
                      : InlineLocalImageCard(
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
                child: KeyedSubtree(
                  key: ValueKey<String>('assistant-code-block-$entryId::code-$i'),
                  child: PolyglotSimpleMarkdown(
                    data: rawMarkdown,
                    isStreaming: isStreaming,
                    selectable: false,
                    baseTextStyle: effectiveBaseStyle,
                    onTapLink: onTapLink,
                  ),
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
                  child: KeyedSubtree(
                    key: ValueKey<String>(
                      'assistant-paragraph-$entryId::$index',
                    ),
                    child: RichInlineMarkdown(
                      data: rawMarkdown,
                      isStreaming: isStreaming,
                      selectable: false,
                      isRoomMode: isRoomMode,
                      roomStyle: style,
                      baseTextStyle: effectiveBaseStyle,
                      onTapLink: onTapLink,
                    ),
                  ),
                ),
            },
          ],
        ],
      ),
    );
  }
}
