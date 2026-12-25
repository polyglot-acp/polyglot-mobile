import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'polyglot_surface_theme.dart';
import 'rich_inline_markdown.dart';
import 'room_style.dart';

part 'responsive_table_lightbox.dart';

/// Available width threshold below which wide (`>= 4`-column) Markdown tables
/// auto-pivot into stacked key-value row cards.
const double kWideMarkdownTablePivotBreakpoint = 420.0;

/// Minimum column count required to classify a Markdown table as "wide".
/// Compact 2–3 column tables remain native inline tables on all viewports.
const int kWideMarkdownTableMinColumns = 4;

/// CommonMark fenced code opener (` ``` ` or `~~~`, up to 3 leading spaces).
final RegExp markdownFenceOpenRe = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');

/// Standalone `$$` display-math block delimiter.
final RegExp markdownDisplayMathFenceRe = RegExp(r'^ {0,3}\$\$[ \t]*$');

/// Top-level Markdown link reference definition (`[label]: url`).
final RegExp markdownLinkRefDefRe = RegExp(r'^ {0,3}\[([^\]^\r\n][^\]]*)\]:\s+\S');

final RegExp _delimiterCellRe = RegExp(r'^:?-{1,}:?$');
final RegExp _nonTableBlockStartRe = RegExp(
  r'^ {0,3}(?:#{1,6}(?:[ \t]|$)|>|(?:[-*_][ \t]*){3,}$)',
);
final RegExp _inlineMarkdownSyntaxRe = RegExp(
  r'[*_`\[\]<$~\\]|https?://|www\.|mailto:',
);

/// Returns true when [line] closes an open fenced code block of [fenceChar]
/// with at least [fenceLen] fence characters (CommonMark §4.5).
bool isMarkdownClosingFence(String line, String fenceChar, int fenceLen) {
  var i = 0;
  var spaces = 0;
  while (i < line.length && line[i] == ' ' && spaces < 3) {
    spaces++;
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

/// Collects top-level link reference definitions (`[label]: url`) across
/// [lines] while skipping fenced code blocks and `$$` display-math blocks.
Map<String, String> collectMarkdownLinkRefDefs(List<String> lines) {
  final defs = <String, String>{};
  String? fenceChar;
  var fenceLen = 0;
  var inMath = false;

  for (final line in lines) {
    if (fenceChar != null) {
      if (isMarkdownClosingFence(line, fenceChar, fenceLen)) {
        fenceChar = null;
        fenceLen = 0;
      }
      continue;
    }
    if (markdownDisplayMathFenceRe.hasMatch(line)) {
      inMath = !inMath;
      continue;
    }
    if (inMath) continue;

    final fence = markdownFenceOpenRe.firstMatch(line);
    if (fence != null) {
      final marker = fence.group(1)!;
      final info = fence.group(2) ?? '';
      if (marker[0] != '`' || !info.contains('`')) {
        fenceChar = marker[0];
        fenceLen = marker.length;
        continue;
      }
    }

    final ref = markdownLinkRefDefRe.firstMatch(line);
    if (ref != null) {
      final label = ref.group(1)!.trim().toLowerCase();
      if (label.isNotEmpty) {
        defs.putIfAbsent(label, () => line);
      }
    }
  }
  return defs;
}

/// Returns true when every non-empty line in [block] is a Markdown link
/// reference definition.
bool isPureMarkdownLinkRefBlock(String block) {
  final nonEmpty = block
      .split('\n')
      .where((l) => l.trim().isNotEmpty)
      .toList(growable: false);
  return nonEmpty.isNotEmpty && nonEmpty.every(markdownLinkRefDefRe.hasMatch);
}

/// Appends any link reference definitions from [defs] that are referenced by
/// [markdown] so extracted blocks/cells keep resolving `[Label][ref]` links.
String appendNeededMarkdownLinkRefDefs(
  String markdown,
  Map<String, String> defs,
) {
  if (defs.isEmpty || !markdown.contains('[')) return markdown;
  final lower = markdown.toLowerCase();
  final needed = <String>[];
  for (final entry in defs.entries) {
    if (lower.contains('[${entry.key}]')) {
      needed.add(entry.value);
    }
  }
  if (needed.isEmpty) return markdown;
  return '$markdown\n\n${needed.join('\n')}';
}

/// Parsed representation of a GFM pipe table with preserved raw cell Markdown.
@immutable
final class ParsedMarkdownTable {
  const ParsedMarkdownTable({
    required this.headers,
    required this.alignments,
    required this.rows,
    required this.rawMarkdown,
    this.linkRefDefs = const <String, String>{},
  });

  final List<String> headers;
  final List<TextAlign> alignments;
  final List<List<String>> rows;
  final String rawMarkdown;
  final Map<String, String> linkRefDefs;

  int get columnCount => headers.length;
}

/// Top-level segment produced by [splitMarkdownWithWideTables].
sealed class MarkdownTableSegment {
  const MarkdownTableSegment();
}

final class MarkdownProseSegment extends MarkdownTableSegment {
  const MarkdownProseSegment(this.markdown);

  final String markdown;
}

final class MarkdownWideTableSegment extends MarkdownTableSegment {
  const MarkdownWideTableSegment(this.table);

  final ParsedMarkdownTable table;
}

/// Unescapes GFM table pipe escapes (`\|` -> `|`) inside an inline code span
/// per GFM §4.10 Example 200, while preserving even backslash runs (`\\|`).
String _unescapeTablePipesInCodeSpan(String span) {
  if (!span.contains(r'\|')) return span;
  final buf = StringBuffer();
  var i = 0;
  while (i < span.length) {
    if (span[i] == '|') {
      var backslashes = 0;
      var pos = i - 1;
      while (pos >= 0 && span[pos] == '\\') {
        backslashes++;
        pos--;
      }
      if (backslashes.isOdd) {
        final current = buf.toString();
        buf
          ..clear()
          ..write(current.substring(0, current.length - 1))
          ..write('|');
        i++;
        continue;
      }
    }
    buf.write(span[i]);
    i++;
  }
  return buf.toString();
}

/// Splits a single GFM table row into cell strings while preserving pipes
/// inside inline code spans (`` `a | b` ``) and unescaping `\|` to `|`.
///
/// Returns `null` if the line does not contain any unescaped table pipe.
List<String>? _splitTableRowCells(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return null;

  final cells = <String>[];
  final buf = StringBuffer();
  var foundPipe = false;
  var i = 0;

  while (i < trimmed.length) {
    final ch = trimmed[i];
    if (ch == '\\' && i + 1 < trimmed.length) {
      final next = trimmed[i + 1];
      if (next == '|') {
        buf.write('|');
      } else {
        buf.write(ch);
        buf.write(next);
      }
      i += 2;
      continue;
    }
    if (ch == '`') {
      var ticks = 1;
      while (i + ticks < trimmed.length && trimmed[i + ticks] == '`') {
        ticks++;
      }
      var search = i + ticks;
      var closedAt = -1;
      while (search < trimmed.length) {
        if (trimmed[search] == '`') {
          var run = 1;
          while (search + run < trimmed.length && trimmed[search + run] == '`') {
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
      if (closedAt >= 0) {
        buf.write(_unescapeTablePipesInCodeSpan(trimmed.substring(i, closedAt)));
        i = closedAt;
      } else {
        buf.write(trimmed.substring(i, i + ticks));
        i += ticks;
      }
      continue;
    }
    if (ch == '|') {
      foundPipe = true;
      cells.add(buf.toString().trim());
      buf.clear();
      i++;
      continue;
    }
    buf.write(ch);
    i++;
  }

  if (!foundPipe) return null;
  cells.add(buf.toString().trim());

  if (trimmed.startsWith('|') && cells.isNotEmpty && cells.first.isEmpty) {
    cells.removeAt(0);
  }
  if (_endsWithUnescapedPipe(trimmed) &&
      cells.isNotEmpty &&
      cells.last.isEmpty) {
    cells.removeLast();
  }
  return cells.isEmpty ? null : cells;
}

bool _endsWithUnescapedPipe(String text) {
  if (!text.endsWith('|')) return false;
  var backslashes = 0;
  var pos = text.length - 2;
  while (pos >= 0 && text[pos] == '\\') {
    backslashes++;
    pos--;
  }
  return backslashes.isEven;
}

List<TextAlign>? _parseDelimiterRow(String line, int expectedColumns) {
  final cells = _splitTableRowCells(line);
  if (cells == null || cells.length != expectedColumns) return null;
  final alignments = <TextAlign>[];
  for (final cell in cells) {
    final token = cell.trim();
    if (!_delimiterCellRe.hasMatch(token)) return null;
    final left = token.startsWith(':');
    final right = token.endsWith(':');
    if (left && right) {
      alignments.add(TextAlign.center);
    } else if (right) {
      alignments.add(TextAlign.right);
    } else {
      alignments.add(TextAlign.left);
    }
  }
  return alignments;
}

bool _isEmptyTableCell(String raw) {
  final trimmed = raw.trim();
  return trimmed.isEmpty || trimmed == '—' || trimmed == '–';
}

/// Splits [markdown] into prose segments and wide (`>= 4`-column) GFM tables
/// outside fenced code blocks and display math blocks.
///
/// Compact `2–3` column tables remain inside [MarkdownProseSegment] untouched.
List<MarkdownTableSegment> splitMarkdownWithWideTables(String markdown) {
  if (!markdown.contains('|') || !markdown.contains('-')) {
    return <MarkdownTableSegment>[MarkdownProseSegment(markdown)];
  }

  final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final linkRefDefs = collectMarkdownLinkRefDefs(lines);

  final segments = <MarkdownTableSegment>[];
  final proseLines = <String>[];
  String? activeFenceChar;
  var activeFenceLen = 0;
  var inDisplayMath = false;
  var foundWideTable = false;

  void flushProse() {
    if (proseLines.isEmpty) return;
    final joined = proseLines.join('\n').trim();
    proseLines.clear();
    if (joined.isEmpty) return;
    if (linkRefDefs.isNotEmpty && isPureMarkdownLinkRefBlock(joined)) {
      return;
    }
    segments.add(
      MarkdownProseSegment(
        appendNeededMarkdownLinkRefDefs(joined, linkRefDefs),
      ),
    );
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];

    if (activeFenceChar != null) {
      proseLines.add(line);
      if (isMarkdownClosingFence(line, activeFenceChar, activeFenceLen)) {
        activeFenceChar = null;
        activeFenceLen = 0;
      }
      i++;
      continue;
    }

    if (inDisplayMath) {
      proseLines.add(line);
      if (markdownDisplayMathFenceRe.hasMatch(line)) {
        inDisplayMath = false;
      }
      i++;
      continue;
    }

    if (markdownDisplayMathFenceRe.hasMatch(line)) {
      inDisplayMath = true;
      proseLines.add(line);
      i++;
      continue;
    }

    final fenceMatch = markdownFenceOpenRe.firstMatch(line);
    if (fenceMatch != null) {
      final marker = fenceMatch.group(1)!;
      final info = fenceMatch.group(2) ?? '';
      if (marker[0] != '`' || !info.contains('`')) {
        activeFenceChar = marker[0];
        activeFenceLen = marker.length;
        proseLines.add(line);
        i++;
        continue;
      }
    }

    if (i + 1 < lines.length &&
        line.contains('|') &&
        !_nonTableBlockStartRe.hasMatch(line)) {
      final headerCells = _splitTableRowCells(line);
      if (headerCells != null &&
          headerCells.length >= kWideMarkdownTableMinColumns) {
        final alignments = _parseDelimiterRow(lines[i + 1], headerCells.length);
        if (alignments != null) {
          final colCount = headerCells.length;
          final rawTableLines = <String>[line, lines[i + 1]];
          final bodyRows = <List<String>>[];
          var j = i + 2;
          while (j < lines.length) {
            final rowLine = lines[j];
            if (rowLine.trim().isEmpty ||
                _nonTableBlockStartRe.hasMatch(rowLine) ||
                markdownFenceOpenRe.hasMatch(rowLine) ||
                markdownDisplayMathFenceRe.hasMatch(rowLine) ||
                markdownLinkRefDefRe.hasMatch(rowLine)) {
              break;
            }
            final parsedRow = _splitTableRowCells(rowLine);
            if (parsedRow == null) break;
            bodyRows.add(
              List<String>.generate(
                colCount,
                (c) => c < parsedRow.length ? parsedRow[c] : '',
                growable: false,
              ),
            );
            rawTableLines.add(rowLine);
            j++;
          }

          if (bodyRows.isNotEmpty) {
            flushProse();
            foundWideTable = true;
            final rawTableMarkdown = appendNeededMarkdownLinkRefDefs(
              rawTableLines.join('\n'),
              linkRefDefs,
            );
            segments.add(
              MarkdownWideTableSegment(
                ParsedMarkdownTable(
                  headers: List<String>.unmodifiable(headerCells),
                  alignments: List<TextAlign>.unmodifiable(alignments),
                  rows: List<List<String>>.unmodifiable(bodyRows),
                  rawMarkdown: rawTableMarkdown,
                  linkRefDefs: Map<String, String>.unmodifiable(linkRefDefs),
                ),
              ),
            );
            i = j;
            continue;
          }
        }
      }
    }

    proseLines.add(line);
    i++;
  }

  if (!foundWideTable) {
    return <MarkdownTableSegment>[MarkdownProseSegment(markdown)];
  }
  flushProse();
  return List<MarkdownTableSegment>.unmodifiable(segments);
}

Widget _buildMarkdownTableCell({
  required String rawMarkdown,
  required TextStyle style,
  required bool isRoomMode,
  required RoomStyle roomStyle,
  required bool isStreaming,
  required Map<String, String> linkRefDefs,
  TextAlign textAlign = TextAlign.left,
  void Function(String url, String title)? onTapLink,
}) {
  final trimmed = rawMarkdown.trim();
  if (trimmed.isEmpty) return const SizedBox.shrink();

  if (!_inlineMarkdownSyntaxRe.hasMatch(trimmed)) {
    return Text(trimmed, style: style, textAlign: textAlign);
  }

  return RichInlineMarkdown(
    data: appendNeededMarkdownLinkRefDefs(trimmed, linkRefDefs),
    isStreaming: isStreaming,
    selectable: false,
    isRoomMode: isRoomMode,
    roomStyle: roomStyle,
    baseTextStyle: style,
    textAlign: textAlign,
    onTapLink: onTapLink,
    enableResponsiveTables: false,
  );
}

/// Renders a wide (`>= 4`-column) Markdown table responsively:
/// - On wide layouts (`width >= 420dp`), delegates to [nativeTableBuilder] to
///   render the standard inline table untouched.
/// - On narrow layouts (`width < 420dp`), auto-pivots each row into a scannable
///   key-value card (Column 1 as anchor title, remaining non-empty columns as
///   `Header: Value` rows) paired with an `Expand Table` trigger opening
///   [ResponsiveTableLightbox].
final class ResponsiveMarkdownTable extends StatelessWidget {
  const ResponsiveMarkdownTable({
    super.key,
    required this.table,
    required this.nativeTableBuilder,
    this.isRoomMode = false,
    this.roomStyle,
    this.isStreaming = false,
    this.onTapLink,
  });

  final ParsedMarkdownTable table;
  final Widget Function(BuildContext context, String rawMarkdown)
  nativeTableBuilder;
  final bool isRoomMode;
  final RoomStyle? roomStyle;
  final bool isStreaming;
  final void Function(String url, String title)? onTapLink;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style =
        roomStyle ??
        (context.isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final surface = PolyglotSurfaceTheme.resolve(
      isRoomMode: isRoomMode,
      roomStyle: style,
      colors: colors,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        if (effectiveWidth >= kWideMarkdownTablePivotBreakpoint) {
          return nativeTableBuilder(context, table.rawMarkdown);
        }
        return _buildPivotedCards(context, surface: surface, style: style);
      },
    );
  }

  Widget _buildPivotedCards(
    BuildContext context, {
    required PolyglotSurfaceTheme surface,
    required RoomStyle style,
  }) {
    final cardRadius = isRoomMode ? style.cardRadius : 12.0;
    final titleStyle = PolyglotTypography.body(
      surface.inkPrimary,
      size: 13.5,
      weight: FontWeight.w600,
    ).copyWith(height: 1.38);
    final keyStyle = PolyglotTypography.uiLabel(
      surface.inkMuted,
      size: 11.5,
      weight: FontWeight.w600,
    ).copyWith(height: 1.42);
    final valueStyle = PolyglotTypography.body(
      surface.inkPrimary,
      size: 13.0,
    ).copyWith(height: 1.46);
    final col0Header = table.headers.isNotEmpty ? table.headers.first.trim() : '';

    return Padding(
      key: const ValueKey<String>('responsive-table-pivot-cards'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${table.rows.length} rows · ${table.columnCount} cols',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    surface.inkMuted,
                    size: 11.0,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SelectionContainer.disabled(
                child: _ExpandTableBuoy(
                  surface: surface,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    showResponsiveTableLightbox(
                      context,
                      table: table,
                      isRoomMode: isRoomMode,
                      roomStyle: style,
                      onTapLink: onTapLink,
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (var rowIdx = 0; rowIdx < table.rows.length; rowIdx++) ...[
            if (rowIdx > 0) const SizedBox(height: 8),
            _buildRowCard(
              rowIdx: rowIdx,
              row: table.rows[rowIdx],
              col0Header: col0Header,
              surface: surface,
              style: style,
              cardRadius: cardRadius,
              titleStyle: titleStyle,
              keyStyle: keyStyle,
              valueStyle: valueStyle,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRowCard({
    required int rowIdx,
    required List<String> row,
    required String col0Header,
    required PolyglotSurfaceTheme surface,
    required RoomStyle style,
    required double cardRadius,
    required TextStyle titleStyle,
    required TextStyle keyStyle,
    required TextStyle valueStyle,
  }) {
    final anchorRaw = row.isNotEmpty ? row.first.trim() : '';
    final effectiveAnchor = _isEmptyTableCell(anchorRaw)
        ? 'Row ${rowIdx + 1}'
        : anchorRaw;

    final kvIndices = <int>[];
    for (var col = 1; col < table.columnCount; col++) {
      final cell = col < row.length ? row[col] : '';
      if (!_isEmptyTableCell(cell)) kvIndices.add(col);
    }

    return Container(
      key: ValueKey<String>('responsive-table-row-card-$rowIdx'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: surface.cardSurface,
        borderRadius: BorderRadius.circular(cardRadius),
        border: Border.all(color: surface.hairlineBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 2.5,
                height: 18,
                margin: const EdgeInsets.only(top: 2, right: 8),
                decoration: BoxDecoration(
                  color: surface.accent.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (col0Header.isNotEmpty) ...[
                      _buildMarkdownTableCell(
                        rawMarkdown: col0Header,
                        style: PolyglotTypography.uiLabel(
                          surface.inkMuted,
                          size: 10.5,
                          weight: FontWeight.w500,
                        ),
                        isRoomMode: isRoomMode,
                        roomStyle: style,
                        isStreaming: isStreaming,
                        linkRefDefs: table.linkRefDefs,
                        onTapLink: onTapLink,
                      ),
                      const SizedBox(height: 1),
                    ],
                    _buildMarkdownTableCell(
                      rawMarkdown: effectiveAnchor,
                      style: titleStyle,
                      isRoomMode: isRoomMode,
                      roomStyle: style,
                      isStreaming: isStreaming,
                      linkRefDefs: table.linkRefDefs,
                      onTapLink: onTapLink,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (kvIndices.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Divider(
                height: 1,
                thickness: 1,
                color: surface.hairlineBorder,
              ),
            ),
            for (var k = 0; k < kvIndices.length; k++) ...[
              if (k > 0) const SizedBox(height: 6),
              _buildKeyValueRow(
                col: kvIndices[k],
                row: row,
                style: style,
                keyStyle: keyStyle,
                valueStyle: valueStyle,
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildKeyValueRow({
    required int col,
    required List<String> row,
    required RoomStyle style,
    required TextStyle keyStyle,
    required TextStyle valueStyle,
  }) {
    final headerLabel = table.headers[col].trim().isNotEmpty
        ? table.headers[col].trim()
        : 'Col ${col + 1}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 36,
          child: _buildMarkdownTableCell(
            rawMarkdown: headerLabel,
            style: keyStyle,
            isRoomMode: isRoomMode,
            roomStyle: style,
            isStreaming: isStreaming,
            linkRefDefs: table.linkRefDefs,
            onTapLink: onTapLink,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 64,
          child: _buildMarkdownTableCell(
            rawMarkdown: row[col],
            style: valueStyle,
            isRoomMode: isRoomMode,
            roomStyle: style,
            isStreaming: isStreaming,
            linkRefDefs: table.linkRefDefs,
            onTapLink: onTapLink,
          ),
        ),
      ],
    );
  }
}

final class _ExpandTableBuoy extends StatelessWidget {
  const _ExpandTableBuoy({
    required this.surface,
    required this.onTap,
  });

  final PolyglotSurfaceTheme surface;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Expand Table',
      child: Tooltip(
        message: 'Expand Table',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey<String>('responsive-table-expand-trigger'),
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Ink(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: surface.slipSurface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: surface.hairlineBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.open_in_full_rounded,
                    size: 13,
                    color: surface.accent,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Expand Table',
                    style: PolyglotTypography.uiLabel(
                      surface.inkPrimary,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
