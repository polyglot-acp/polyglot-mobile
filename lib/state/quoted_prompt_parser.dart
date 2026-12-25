import 'package:flutter/foundation.dart';

/// Normalizes a quoted snippet for display and Markdown blockquote prefixing.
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

/// A single extracted quote block from a user prompt or composer quote capsule.
@immutable
final class QuotedPromptSegment {
  const QuotedPromptSegment({
    required this.source,
    required this.title,
    required this.body,
  });

  /// Provenance label parsed from `[Source · Role · Time]` (empty for legacy
  /// headerless paragraph quotes).
  final String source;

  /// Concise single-line display summary derived from [body].
  final String title;

  /// Full unquoted text of this quoted segment.
  final String body;
}

/// Result of splitting a user prompt into leading quoted context segments and
/// the user's own message body.
@immutable
final class ParsedQuotedPrompt {
  const ParsedQuotedPrompt({
    required this.segments,
    required this.userBody,
  });

  final List<QuotedPromptSegment> segments;
  final String userBody;

  bool get hasQuotes => segments.isNotEmpty;
}

final RegExp _kBracketHeaderRe = RegExp(r'^\[([^\]\n]{2,120})\]$');
final RegExp _kFenceOpenRe = RegExp(r'^ {0,3}(`{3,}|~{3,})');
final RegExp _kMarkdownStripPrefixRe = RegExp(
  r'^\s*(?:[#>*+-]+\s+|\d+[.)]\s+)',
);
final RegExp _kHtmlTagRe = RegExp(r'<\/?[a-zA-Z][^>]*>');
final RegExp _kInlineDecorRe = RegExp(r'[*_`~]+');
final RegExp _kWhitespaceRunRe = RegExp(r'\s+');
final RegExp _kPreviewQuotePrefixRe = RegExp(r'^\s*(?:>\s*)+');
final RegExp _kPreviewCalloutRe = RegExp(
  r'^\s*\[!(?:NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*',
  caseSensitive: false,
);
final RegExp _kPreviewHeadingRe = RegExp(r'^\s*#{1,6}\s+');
final RegExp _kPreviewBulletRe = RegExp(r'^\s*[-*+]\s+');
final RegExp _kPreviewImageRe = RegExp(r'!\[([^\]]*)\]\([^)]+\)');
final RegExp _kPreviewLinkRe = RegExp(r'\[([^\]]+)\]\([^)]+\)');
final RegExp _kPreviewInlineCodeRe = RegExp(r'`+([^`\n]+?)`+');
final RegExp _kPreviewBoldStarRe = RegExp(r'\*\*([^\n]+?)\*\*');
final RegExp _kPreviewBoldUnderRe = RegExp(r'(?<!\w)__([^\n]+?)__(?!\w)');
final RegExp _kPreviewStrikeRe = RegExp(r'~~([^\n]+?)~~');
final RegExp _kPreviewItalicStarRe = RegExp(
  r'\*([^\s*](?:[^*\n]*[^\s*])?)\*',
);
final RegExp _kPreviewItalicUnderRe = RegExp(
  r'(?<!\w)_([^\s_](?:[^_\n]*[^\s_])?)_(?!\w)',
);

/// Strips lightweight Markdown formatting from a quoted snippet for clean,
/// scannable display inside quote preview pills without mutating the
/// underlying lossless quote payload.
String formatQuotePreviewText(String raw) {
  final normalized = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (normalized.isEmpty) return '';

  final outLines = <String>[];
  var inFence = false;
  String? fenceChar;
  var fenceLen = 0;

  for (final rawLine in normalized.split('\n')) {
    final fenceMatch = _kFenceOpenRe.firstMatch(rawLine);
    if (fenceMatch != null) {
      final run = fenceMatch.group(1)!;
      final ch = run[0];
      if (!inFence) {
        inFence = true;
        fenceChar = ch;
        fenceLen = run.length;
        continue;
      } else if (ch == fenceChar &&
          run.length >= fenceLen &&
          rawLine.substring(fenceMatch.end).trim().isEmpty) {
        inFence = false;
        fenceChar = null;
        fenceLen = 0;
        continue;
      }
    }

    if (inFence) {
      final codeLine = rawLine.trimRight();
      if (codeLine.isNotEmpty) {
        outLines.add(codeLine);
      }
      continue;
    }

    var line = rawLine.replaceFirst(_kPreviewQuotePrefixRe, '');
    line = line.replaceFirst(_kPreviewCalloutRe, '');
    line = line.replaceFirst(_kPreviewHeadingRe, '');
    final hadBullet = _kPreviewBulletRe.hasMatch(line);
    if (hadBullet) {
      line = line.replaceFirst(_kPreviewBulletRe, '');
    }
    line = line
        .replaceAll(_kHtmlTagRe, '')
        .replaceAllMapped(_kPreviewImageRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewLinkRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewInlineCodeRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewBoldStarRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewBoldUnderRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewStrikeRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewItalicStarRe, (m) => m.group(1) ?? '')
        .replaceAllMapped(_kPreviewItalicUnderRe, (m) => m.group(1) ?? '')
        .replaceAll(_kWhitespaceRunRe, ' ')
        .trim();

    if (line.isEmpty) {
      if (outLines.isNotEmpty && outLines.last.isNotEmpty) {
        outLines.add('');
      }
      continue;
    }
    outLines.add(hadBullet ? '• $line' : line);
  }

  while (outLines.isNotEmpty && outLines.last.isEmpty) {
    outLines.removeLast();
  }
  return outLines.join('\n');
}

String _deriveQuoteTitle(String body, {String fallbackSource = ''}) {
  for (final rawLine in body.split('\n')) {
    final cleaned = rawLine
        .replaceFirst(_kMarkdownStripPrefixRe, '')
        .replaceAll(_kHtmlTagRe, '')
        .replaceAll(_kInlineDecorRe, '')
        .replaceAll(_kWhitespaceRunRe, ' ')
        .trim();
    if (cleaned.isEmpty || cleaned.startsWith('```')) continue;
    final runes = cleaned.runes;
    if (runes.length <= 44) return cleaned;
    return '${String.fromCharCodes(runes.take(43))}…';
  }
  return fallbackSource.isNotEmpty ? fallbackSource : '引用上下文';
}

bool _isProvenanceHeader(String line) {
  final match = _kBracketHeaderRe.firstMatch(line.trim());
  if (match == null) return false;
  final inner = match.group(1)!.trim();
  if (inner.isEmpty) return false;
  // Exclude Markdown callouts (`[!NOTE]`), footnotes (`[^1]`), checkboxes (`[x]`).
  if (inner.startsWith('!') || inner.startsWith('^')) return false;
  if (inner == 'x' || inner == 'X') return false;
  return true;
}

String _extractProvenanceHeader(String line) =>
    _kBracketHeaderRe.firstMatch(line.trim())!.group(1)!.trim();

/// Parses raw composer quote snippet text (before `> ` prefixing, as formatted
/// by `SingularityWorkspaceController.formatCardsForQuote`) into structured
/// [QuotedPromptSegment]s.
List<QuotedPromptSegment> parseQuotedSnippetSegments(String rawSnippet) {
  final normalized = rawSnippet
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (normalized.isEmpty) return const <QuotedPromptSegment>[];

  final lines = normalized.split('\n');
  final segments = <QuotedPromptSegment>[];
  String? currentSource;
  final currentBody = <String>[];

  void flush() {
    final body = currentBody.join('\n').trim();
    if (body.isEmpty && (currentSource == null || currentSource!.isEmpty)) {
      currentSource = null;
      currentBody.clear();
      return;
    }
    final source = currentSource ?? '';
    final effectiveBody = body.isNotEmpty ? body : source;
    segments.add(
      QuotedPromptSegment(
        source: source,
        title: _deriveQuoteTitle(effectiveBody, fallbackSource: source),
        body: effectiveBody,
      ),
    );
    currentSource = null;
    currentBody.clear();
  }

  var sawHeader = false;
  String? activeFenceChar;
  var activeFenceLen = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trimRight();
    final trimmed = line.trim();

    // Track Markdown code fences (``` / ~~~) so `[dependencies]` or JSON/Python
    // arrays inside quoted code blocks are never misread as provenance headers.
    final fenceMatch = _kFenceOpenRe.firstMatch(line);
    if (fenceMatch != null) {
      final run = fenceMatch.group(1)!;
      final ch = run[0];
      if (activeFenceChar == null) {
        activeFenceChar = ch;
        activeFenceLen = run.length;
      } else if (ch == activeFenceChar &&
          run.length >= activeFenceLen &&
          line.substring(fenceMatch.end).trim().isEmpty) {
        activeFenceChar = null;
        activeFenceLen = 0;
      }
      currentBody.add(line);
      continue;
    }

    if (activeFenceChar != null) {
      currentBody.add(line);
      continue;
    }

    if (trimmed.isEmpty) {
      if (currentBody.isNotEmpty) {
        // Peek ahead: if next non-empty line is a provenance header, flush now.
        var next = i + 1;
        while (next < lines.length && lines[next].trim().isEmpty) {
          next++;
        }
        if (next < lines.length && _isProvenanceHeader(lines[next])) {
          flush();
        } else if (!sawHeader) {
          // Preserve paragraph break within a single headerless quote snippet.
          currentBody.add('');
        } else {
          currentBody.add('');
        }
      }
      continue;
    }

    if (_isProvenanceHeader(trimmed)) {
      // Ensure this header is followed by at least one body line or another
      // header (or is the first line of the snippet).
      var hasFollowingBody = false;
      for (var k = i + 1; k < lines.length; k++) {
        final peek = lines[k].trim();
        if (peek.isEmpty) continue;
        hasFollowingBody = !_isProvenanceHeader(peek);
        break;
      }
      if (hasFollowingBody || (currentSource == null && currentBody.isEmpty)) {
        if (currentSource != null || currentBody.isNotEmpty) {
          flush();
        }
        sawHeader = true;
        currentSource = _extractProvenanceHeader(trimmed);
        continue;
      }
    }

    currentBody.add(line);
  }
  flush();

  return List<QuotedPromptSegment>.unmodifiable(segments);
}

/// Parses a user prompt entry's raw text into leading quoted context segments
/// (lines prefixed with `>`) and the remaining user-authored [userBody].
///
/// Supports:
/// - Multi-segment quotes formatted via `formatPromptWithQuote` (`> [Source · Role · Time]\n> ...`
///   without blank lines between segments)
/// - Multi-segment quotes separated by blank lines or bare `>` lines
/// - Legacy headerless single/multi-paragraph `> ...` quotes
/// - Non-quoted user messages (returns empty `segments` and full `userBody`).
ParsedQuotedPrompt parseQuotedUserPrompt(String rawText) {
  final normalized = rawText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');

  var firstNonEmpty = 0;
  while (firstNonEmpty < lines.length && lines[firstNonEmpty].trim().isEmpty) {
    firstNonEmpty++;
  }
  if (firstNonEmpty >= lines.length ||
      !lines[firstNonEmpty].trimLeft().startsWith('>')) {
    return ParsedQuotedPrompt(
      segments: const <QuotedPromptSegment>[],
      userBody: rawText,
    );
  }

  final quotedGroups = <List<String>>[];
  var activeGroup = <String>[];
  var cursor = firstNonEmpty;

  String stripQuoteMarker(String line) {
    final trimmedLeft = line.trimLeft();
    if (!trimmedLeft.startsWith('>')) return line;
    final afterGt = trimmedLeft.substring(1);
    return afterGt.startsWith(' ') ? afterGt.substring(1) : afterGt;
  }

  while (cursor < lines.length) {
    final line = lines[cursor];
    final trimmed = line.trim();
    if (trimmed.startsWith('>')) {
      final unquoted = stripQuoteMarker(line);
      if (unquoted.trim().isEmpty) {
        if (activeGroup.isNotEmpty) {
          activeGroup.add('');
        }
      } else {
        activeGroup.add(unquoted);
      }
      cursor++;
      continue;
    }
    if (trimmed.isEmpty) {
      // Look ahead past blank lines to see if another `>` quote block follows.
      var lookahead = cursor + 1;
      while (lookahead < lines.length && lines[lookahead].trim().isEmpty) {
        lookahead++;
      }
      if (lookahead < lines.length &&
          lines[lookahead].trimLeft().startsWith('>')) {
        if (activeGroup.isNotEmpty) {
          quotedGroups.add(activeGroup);
          activeGroup = <String>[];
        }
        cursor = lookahead;
        continue;
      }
      cursor = lookahead;
      break;
    }
    break;
  }

  if (activeGroup.isNotEmpty) {
    quotedGroups.add(activeGroup);
  }

  final segments = <QuotedPromptSegment>[];
  for (final group in quotedGroups) {
    final groupSegments = parseQuotedSnippetSegments(group.join('\n'));
    segments.addAll(groupSegments);
  }

  if (segments.isEmpty) {
    return ParsedQuotedPrompt(
      segments: const <QuotedPromptSegment>[],
      userBody: rawText,
    );
  }

  final userBody = cursor < lines.length
      ? lines.sublist(cursor).join('\n').trim()
      : '';
  return ParsedQuotedPrompt(
    segments: List<QuotedPromptSegment>.unmodifiable(segments),
    userBody: userBody,
  );
}
