import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/rich_inline_capabilities.dart';
import 'responsive_markdown_table.dart';
import 'room_style.dart';

part 'rich_inline_chisel_mark.dart';
part 'rich_inline_style_shimmer.dart';

final Map<Object, GptMarkdownThemeData> _roomMarkdownThemeCache =
    <Object, GptMarkdownThemeData>{};
const int _kMaxRoomMarkdownThemeCacheEntries = 16;

/// Builds a [GptMarkdownThemeData] harmonized with [roomStyle] when
/// [isRoomMode] is enabled (warm inline code chips, warm accents, quiet
/// dividers), or returns the standard Aerospace theme in Studio Mode.
///
/// Caches Room Mode instances by value so [GptMarkdownTheme.updateShouldNotify]
/// stays `false` across streaming token deltas and preserves incremental
/// segment caches and active shimmer animations.
GptMarkdownThemeData buildAssistantMarkdownTheme(
  BuildContext context, {
  required PolyglotColors colors,
  required bool isDark,
  required bool isRoomMode,
  required RoomStyle roomStyle,
}) {
  final base = PolyglotMarkdownTheme.themeData(
    context,
    colors: colors,
    isDark: isDark,
  );
  if (!isRoomMode) return base;

  final cacheKey = (
    isDark,
    base,
    roomStyle.inkPrimary.toARGB32(),
    roomStyle.inkSecondary.toARGB32(),
    roomStyle.inkMuted.toARGB32(),
    roomStyle.cardBg.toARGB32(),
    roomStyle.hairlineColor.toARGB32(),
    roomStyle.accentWarm.toARGB32(),
  );
  final cached = _roomMarkdownThemeCache[cacheKey];
  if (cached != null) return cached;

  final chipBg = Color.alphaBlend(
    roomStyle.accentWarm.withValues(alpha: 0.06),
    roomStyle.cardBg,
  );
  final chipBorder = Color.lerp(
    roomStyle.inkPrimary,
    roomStyle.accentWarm,
    0.35,
  )!.withValues(alpha: 0.08);

  final built = base.copyWith(
    highlightColor: roomStyle.accentWarm.withValues(alpha: 0.18),
    h1: PolyglotTypography.heading(roomStyle.inkPrimary, size: 21.0),
    h2: PolyglotTypography.heading(roomStyle.inkPrimary, size: 18.0),
    h3: PolyglotTypography.heading(roomStyle.inkPrimary, size: 15.5),
    h4: PolyglotTypography.heading(roomStyle.inkPrimary, size: 14.5),
    h5: PolyglotTypography.heading(roomStyle.inkSecondary, size: 13.5),
    h6: PolyglotTypography.heading(roomStyle.inkMuted, size: 13.0),
    hrLineColor: roomStyle.hairlineColor,
    linkColor: roomStyle.accentWarm,
    linkHoverColor: roomStyle.inkPrimary,
    inlineCode: base.inlineCode.copyWith(
      color: roomStyle.inkPrimary,
      backgroundColor: chipBg,
      borderColor: chipBorder,
    ),
    styleSheet: GptMarkdownStyleSheet(
      blockSpacing: 12,
      blockQuote: BlockQuoteStyle(
        barColor: roomStyle.accentWarm.withValues(alpha: 0.55),
        barWidth: 2.5,
      ),
      list: ListStyle(
        bulletSize: 5,
        bulletColor: roomStyle.accentWarm.withValues(alpha: 0.72),
        markerTextStyle: PolyglotTypography.mono(
          roomStyle.inkMuted,
          size: 12.5,
          weight: FontWeight.w500,
          height: 1.72,
        ),
        indent: 6,
        gapAfterMarker: 8,
      ),
      link: LinkStyle(
        color: roomStyle.accentWarm,
        hoverColor: roomStyle.inkPrimary,
        decoration: TextDecoration.underline,
      ),
      table: TableStyle(
        overflow: TableOverflow.scroll,
        borderColor: roomStyle.hairlineColor,
        headerBackground: roomStyle.cardBg,
        headerTextStyle: PolyglotTypography.body(
          roomStyle.inkPrimary,
          size: 12.5,
          weight: FontWeight.w600,
        ),
      ),
      latex: const LatexStyle(
        padding: EdgeInsets.symmetric(vertical: 8),
        scrollBlockHorizontally: true,
      ),
    ),
  );
  if (_roomMarkdownThemeCache.length >= _kMaxRoomMarkdownThemeCacheEntries) {
    _roomMarkdownThemeCache.remove(_roomMarkdownThemeCache.keys.first);
  }
  _roomMarkdownThemeCache[cacheKey] = built;
  return built;
}

/// Assistant prose Markdown renderer supporting:
/// - Warm-harmonized inline code chips and typography in Room Mode;
/// - Strictly allowlisted safe inline HTML (`<span style="...">`, `<mark>`,
///   `<small>`, `<span data-effect="shimmer">` / `data-shimmer="iridescent"`);
/// - Upright CJK emphasis (`<cjk-em>`), LaTeX, links, lists, headings, and
///   blockquotes;
/// - True allowlist over `MarkdownHtml.defaults` (blocking `<table>`, `<pre>`,
///   `<script>`, `<svg>`, `<img>`, raw `<a>`, etc.) and graceful fallback on
///   malformed or disallowed tags.
final class RichInlineMarkdown extends StatefulWidget {
  const RichInlineMarkdown({
    super.key,
    required this.data,
    this.isStreaming = false,
    this.selectable = false,
    this.isRoomMode = false,
    this.roomStyle,
    this.baseTextStyle,
    this.textAlign,
    this.onTapLink,
    this.enableResponsiveTables = true,
  });

  final String data;
  final bool isStreaming;
  final bool selectable;
  final bool isRoomMode;
  final RoomStyle? roomStyle;
  final TextStyle? baseTextStyle;
  final TextAlign? textAlign;
  final void Function(String url, String title)? onTapLink;
  final bool enableResponsiveTables;

  @override
  State<RichInlineMarkdown> createState() => _RichInlineMarkdownState();
}

final class _RichInlineMarkdownState extends State<RichInlineMarkdown> {
  static final RegExp _cjkRunSplitRe = RegExp(
    r'([\u3000-\u303F\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]+)',
  );

  static const Set<String> _safeBuiltinInlineHtmlTags = <String>{
    'b',
    'strong',
    'i',
    'em',
    's',
    'del',
    'u',
    'ins',
    'code',
    'kbd',
    'sup',
    'sub',
    'br',
  };

  static const Set<String> _hiddenHtmlTags = <String>{
    'script',
    'style',
    'iframe',
    'object',
    'embed',
    'svg',
    'img',
    'link',
    'meta',
    'base',
    'head',
    'title',
    'noscript',
    'template',
    'input',
    'form',
  };

  Object? _htmlTagsCacheKey;
  Map<String, HtmlTag?>? _cachedHtmlTags;
  String? _cachedSplitData;
  List<MarkdownTableSegment>? _cachedSplitSegments;

  static TextStyle _applySanitizedStyle(
    TextStyle current,
    SanitizedInlineStyle sanitized, {
    required TextStyle parentBase,
    required double fallbackFontSize,
    required Color fallbackColor,
    Paint? backgroundPaint,
  }) {
    // Inner explicit inline RGB wins over outer wrapper color while preserving
    // any inner opacity-only alpha adjustment when applying an outer RGB color.
    final currentColor = current.color;
    final parentColor = parentBase.color;
    final hasExplicitInnerRgb =
        currentColor != null &&
        (parentColor == null ||
            (currentColor.toARGB32() & 0x00FFFFFF) !=
                (parentColor.toARGB32() & 0x00FFFFFF));
    final effectiveColor = hasExplicitInnerRgb
        ? currentColor
        : (sanitized.color != null
              ? sanitized.color!.withValues(alpha: currentColor?.a ?? 1.0)
              : (currentColor ?? fallbackColor));
    final finalColor = sanitized.opacity != null
        ? effectiveColor.withValues(
            alpha: (effectiveColor.a * sanitized.opacity!).clamp(
              RichInlineCapabilities.minOpacity,
              RichInlineCapabilities.maxOpacity,
            ),
          )
        : effectiveColor;

    // Bound nested font-size strictly within the allowlisted scale range.
    final minFontSize =
        fallbackFontSize * RichInlineCapabilities.minFontSizeScale;
    final maxFontSize =
        fallbackFontSize * RichInlineCapabilities.maxFontSizeScale;
    final baseSize = current.fontSize ?? fallbackFontSize;
    final nextFontSize = sanitized.fontSizeScale != null
        ? (baseSize * sanitized.fontSizeScale!).clamp(minFontSize, maxFontSize)
        : current.fontSize;

    // Inner explicit letter-spacing & highlight wash win over outer wrapper.
    final hasExplicitInnerSpacing =
        current.letterSpacing != null &&
        current.letterSpacing != parentBase.letterSpacing;
    final nextLetterSpacing = hasExplicitInnerSpacing
        ? current.letterSpacing
        : (sanitized.letterSpacingPx ?? current.letterSpacing);

    return current.copyWith(
      color: finalColor,
      fontSize: nextFontSize,
      letterSpacing: nextLetterSpacing,
      background: current.background ?? backgroundPaint,
    );
  }

  static InlineSpan _clonePreservingTap(
    TextSpan span, {
    String? text,
    TextStyle? style,
    List<InlineSpan>? children,
  }) {
    if (span is LinkTextSpan) {
      if (text != null) {
        return LinkTextSpan(
          text: text,
          url: span.url,
          linkStyle: span.linkStyle,
          onTap: span.onTap,
          hoverStyle: span.hoverStyle,
          style: style,
          recognizer: span.recognizer,
          mouseCursor: span.mouseCursor,
          semanticsLabel: span.semanticsLabel,
        );
      }
      return LinkTextSpan.wrapping(
        children: children ?? const <InlineSpan>[],
        url: span.url,
        linkStyle: span.linkStyle,
        onTap: span.onTap,
        hoverStyle: span.hoverStyle,
        style: style,
        mouseCursor: span.mouseCursor,
      );
    }
    if (span is TappableTextSpan) {
      if (text != null) {
        return TappableTextSpan(
          text: text,
          onTap: span.onTap,
          hoverStyle: span.hoverStyle,
          style: style,
          recognizer: span.recognizer,
          mouseCursor: span.mouseCursor,
          semanticsLabel: span.semanticsLabel,
        );
      }
      return TappableTextSpan.wrapping(
        children: children ?? const <InlineSpan>[],
        onTap: span.onTap,
        hoverStyle: span.hoverStyle,
        style: style,
        mouseCursor: span.mouseCursor,
      );
    }
    return TextSpan(
      text: text,
      style: style,
      recognizer: span.recognizer,
      mouseCursor: span.mouseCursor,
      semanticsLabel: span.semanticsLabel,
      children: children,
    );
  }

  static InlineSpan _restyleSpanTree(
    InlineSpan span, {
    required TextStyle parentBase,
    required SanitizedInlineStyle sanitized,
    required double fallbackFontSize,
    required Color fallbackColor,
    Paint? backgroundPaint,
  }) {
    if (span is CodeTextSpan || span is PlaceholderSpan) return span;
    if (span is TextSpan) {
      final hasOwnText = span.text != null && span.text!.isNotEmpty;
      final childParentBase = span.style ?? parentBase;
      final restyledChildren = span.children
          ?.map(
            (child) => _restyleSpanTree(
              child,
              parentBase: childParentBase,
              sanitized: sanitized,
              fallbackFontSize: fallbackFontSize,
              fallbackColor: fallbackColor,
              backgroundPaint: backgroundPaint,
            ),
          )
          .toList(growable: false);

      // Apply sanitized style only at leaf text runs so intermediate grouping
      // wrappers never compound opacity or fontSizeScale multiple times.
      if (!hasOwnText && restyledChildren != null) {
        return _clonePreservingTap(
          span,
          style: span.style,
          children: restyledChildren,
        );
      }

      final mergedStyle = _applySanitizedStyle(
        span.style ?? parentBase,
        sanitized,
        parentBase: parentBase,
        fallbackFontSize: fallbackFontSize,
        fallbackColor: fallbackColor,
        backgroundPaint: backgroundPaint,
      );
      return _clonePreservingTap(
        span,
        text: span.text,
        style: mergedStyle,
        children: restyledChildren,
      );
    }
    return span;
  }

  static HtmlTag _buildCjkEmphasisTag(
    PolyglotColors colors, {
    required bool isDark,
    required bool isRoomMode,
    required RoomStyle roomStyle,
  }) {
    final emphasisColor = isRoomMode
        ? Color.lerp(roomStyle.inkPrimary, roomStyle.accentWarm, 0.25)!
        : PolyglotTypography.cjkEmphasisColor(colors, isDark: isDark);
    return HtmlTag.inline((context, element) {
      final baseStyle = element.style;
      final cjkStyle = baseStyle.copyWith(
        fontFamily: PolyglotTypography.cjkEmphasisFamily,
        fontFamilyFallback: PolyglotTypography.cjkEmphasisFallback,
        fontStyle: FontStyle.normal,
        color: emphasisColor,
        letterSpacing: 0.35,
        height: 1.78,
      );
      final latinStyle = baseStyle.copyWith(
        fontFamily: PolyglotTypography.packagedUiFamily,
        fontFamilyFallback: PolyglotTypography.cjkEmphasisFallback,
        fontStyle: FontStyle.italic,
        color: emphasisColor,
      );

      InlineSpan restyle(InlineSpan span) {
        if (span is CodeTextSpan || span is PlaceholderSpan) return span;
        if (span is TextSpan) {
          final text = span.text;
          final restyledChildren = span.children
              ?.map(restyle)
              .toList(growable: false);
          if (text == null || text.isEmpty) {
            return _clonePreservingTap(
              span,
              style: span.style?.copyWith(color: emphasisColor) ?? cjkStyle,
              children: restyledChildren,
            );
          }
          if (!MarkdownPreprocessing.cjkCharPattern.hasMatch(text)) {
            final mergedLatin = (span.style ?? latinStyle).copyWith(
              fontFamily: PolyglotTypography.packagedUiFamily,
              fontStyle: FontStyle.italic,
              color: emphasisColor,
            );
            return _clonePreservingTap(
              span,
              text: text,
              style: mergedLatin,
              children: restyledChildren,
            );
          }
          final parts = <InlineSpan>[];
          var cursor = 0;
          for (final match in _cjkRunSplitRe.allMatches(text)) {
            if (match.start > cursor) {
              parts.add(
                TextSpan(
                  text: text.substring(cursor, match.start),
                  style: (span.style ?? latinStyle).copyWith(
                    fontFamily: PolyglotTypography.packagedUiFamily,
                    fontStyle: FontStyle.italic,
                    color: emphasisColor,
                  ),
                  recognizer: span.recognizer,
                  mouseCursor: span.mouseCursor,
                ),
              );
            }
            parts.add(
              TextSpan(
                text: match.group(0),
                style: (span.style ?? cjkStyle).copyWith(
                  fontFamily: PolyglotTypography.cjkEmphasisFamily,
                  fontFamilyFallback: PolyglotTypography.cjkEmphasisFallback,
                  fontStyle: FontStyle.normal,
                  color: emphasisColor,
                  letterSpacing: 0.35,
                ),
                recognizer: span.recognizer,
                mouseCursor: span.mouseCursor,
              ),
            );
            cursor = match.end;
          }
          if (cursor < text.length) {
            parts.add(
              TextSpan(
                text: text.substring(cursor),
                style: (span.style ?? latinStyle).copyWith(
                  fontFamily: PolyglotTypography.packagedUiFamily,
                  fontStyle: FontStyle.italic,
                  color: emphasisColor,
                ),
                recognizer: span.recognizer,
                mouseCursor: span.mouseCursor,
              ),
            );
          }
          if (restyledChildren != null) {
            parts.addAll(restyledChildren);
          }
          return _clonePreservingTap(span, children: parts);
        }
        return span;
      }

      return TextSpan(
        children: element.children.map(restyle).toList(growable: false),
      );
    });
  }

  static Map<String, HtmlTag?> _buildSafeHtmlTags({
    required PolyglotColors colors,
    required bool isDark,
    required bool isRoomMode,
    required RoomStyle roomStyle,
    required TextStyle bodyStyle,
  }) {
    final fallbackFontSize = bodyStyle.fontSize ?? 14.5;
    final fallbackColor =
        bodyStyle.color ??
        (isRoomMode ? roomStyle.inkPrimary : colors.textPrimary);
    final secondaryInk = isRoomMode
        ? roomStyle.inkSecondary
        : colors.textSecondary;
    final defaultMarkAccent = isRoomMode
        ? roomStyle.accentWarm
        : colors.accentPrimary;

    // Strict allowlist: disable every built-in MarkdownHtml.defaults tag
    // unless explicitly permitted below (blocks <table>, <pre>, <h1>-<h6>,
    // <blockquote>, <ul>, <ol>, <hr>, <div>, <details>, etc.).
    final tags = <String, HtmlTag?>{};
    for (final name in MarkdownHtml.defaults.names) {
      if (_safeBuiltinInlineHtmlTags.contains(name)) continue;
      if (_hiddenHtmlTags.contains(name)) {
        tags[name] = HtmlTag.hidden;
      } else {
        tags[name] = null;
      }
    }
    for (final hidden in _hiddenHtmlTags) {
      tags[hidden] = HtmlTag.hidden;
    }

    // Strip raw HTML <a> tags while preserving readable label text (never
    // exposing raw href URLs to autolinking or javascript: execution).
    tags['a'] = HtmlTag.inline(
      (context, element) => TextSpan(children: element.children),
    );

    // Preserve Polyglot upright CJK emphasis.
    tags['cjk-em'] = _buildCjkEmphasisTag(
      colors,
      isDark: isDark,
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
    );

    // Allowlisted emotional ink & shimmer <span>.
    tags['span'] = HtmlTag.inline((context, element) {
      final sanitized = parseSanitizedInlineStyle(element['style']);
      final children = element.children;
      if (isShimmerSpanAttributes(element.attributes)) {
        final plainText = children
            .map((s) => s.toPlainText(includePlaceholders: false))
            .join()
            .trim();
        if (children.isEmpty || plainText.isEmpty) {
          return TextSpan(children: children);
        }
        final shimmerMetrics = SanitizedInlineStyle(
          opacity: sanitized.opacity,
          fontSizeScale: sanitized.fontSizeScale,
          letterSpacingPx: sanitized.letterSpacingPx,
        );
        final shimmerStyle = _applySanitizedStyle(
          element.style,
          shimmerMetrics,
          parentBase: element.style,
          fallbackFontSize: fallbackFontSize,
          fallbackColor: fallbackColor,
        );
        final styledChildren = shimmerMetrics.isEmpty
            ? children
            : children
                  .map(
                    (child) => _restyleSpanTree(
                      child,
                      parentBase: element.style,
                      sanitized: shimmerMetrics,
                      fallbackFontSize: fallbackFontSize,
                      fallbackColor: fallbackColor,
                    ),
                  )
                  .toList(growable: false);
        final shimmerConfig = parseShimmerConfig(element.attributes);
        return WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: MediaQuery.withNoTextScaling(
            child: RichInlineShimmerText(
              spans: styledChildren,
              baseStyle: shimmerStyle,
              roomStyle: roomStyle,
              isDark: isDark,
              customColors: shimmerConfig.customColors,
              speed: shimmerConfig.speed,
            ),
          ),
        );
      }
      if (sanitized.isEmpty) {
        return TextSpan(children: children);
      }
      return TextSpan(
        children: children
            .map(
              (child) => _restyleSpanTree(
                child,
                parentBase: element.style,
                sanitized: sanitized,
                fallbackFontSize: fallbackFontSize,
                fallbackColor: fallbackColor,
              ),
            )
            .toList(growable: false),
      );
    });

    // Allowlisted hand-drawn deterministic-noise chisel-tip highlighter <mark>.
    tags['mark'] = HtmlTag.inline((context, element) {
      final sanitized = parseSanitizedInlineStyle(
        element['style'],
        allowBackgroundColor: true,
      );
      final children = element.children;
      final plainText = children
          .map((s) => s.toPlainText(includePlaceholders: false))
          .join();
      if (children.isEmpty || plainText.trim().isEmpty) {
        return TextSpan(children: children);
      }

      final washBase = sanitized.backgroundColor ?? defaultMarkAccent;
      final textStyleSanitized = SanitizedInlineStyle(
        color: sanitized.color,
        opacity: sanitized.opacity,
        fontSizeScale: sanitized.fontSizeScale,
        letterSpacingPx: sanitized.letterSpacingPx,
      );
      final markBaseStyle = _applySanitizedStyle(
        element.style,
        textStyleSanitized,
        parentBase: element.style,
        fallbackFontSize: fallbackFontSize,
        fallbackColor: fallbackColor,
      );
      final styledChildren = textStyleSanitized.isEmpty
          ? children
          : children
                .map(
                  (child) => _restyleSpanTree(
                    child,
                    parentBase: element.style,
                    sanitized: textStyleSanitized,
                    fallbackFontSize: fallbackFontSize,
                    fallbackColor: fallbackColor,
                  ),
                )
                .toList(growable: false);

      return WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: MediaQuery.withNoTextScaling(
          child: RichInlineChiselMark(
            spans: styledChildren,
            baseStyle: markBaseStyle,
            markerColor: washBase,
            seedText: plainText,
            isDark: isDark,
          ),
        ),
      );
    });

    // Allowlisted quiet whisper <small>.
    tags['small'] = HtmlTag.inline((context, element) {
      final parsed = parseSanitizedInlineStyle(element['style']);
      final smallSanitized = SanitizedInlineStyle(
        color: parsed.color ?? secondaryInk,
        opacity: parsed.opacity,
        fontSizeScale:
            parsed.fontSizeScale ??
            RichInlineCapabilities.defaultSmallFontSizeScale,
        letterSpacingPx: parsed.letterSpacingPx,
      );
      return TextSpan(
        children: element.children
            .map(
              (child) => _restyleSpanTree(
                child,
                parentBase: element.style,
                sanitized: smallSanitized,
                fallbackFontSize: fallbackFontSize,
                fallbackColor: secondaryInk,
              ),
            )
            .toList(growable: false),
      );
    });

    return Map<String, HtmlTag?>.unmodifiable(tags);
  }

  Map<String, HtmlTag?> _resolveMemoizedHtmlTags({
    required PolyglotColors colors,
    required bool isDark,
    required bool isRoomMode,
    required RoomStyle roomStyle,
    required TextStyle bodyStyle,
  }) {
    final key = (
      isDark,
      isRoomMode,
      roomStyle,
      bodyStyle,
      colors.textPrimary.toARGB32(),
      colors.textSecondary.toARGB32(),
      colors.accentPrimary.toARGB32(),
      colors.accentSecondary.toARGB32(),
    );
    if (_cachedHtmlTags != null && _htmlTagsCacheKey == key) {
      return _cachedHtmlTags!;
    }
    final built = _buildSafeHtmlTags(
      colors: colors,
      isDark: isDark,
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
      bodyStyle: bodyStyle,
    );
    _htmlTagsCacheKey = key;
    _cachedHtmlTags = built;
    return built;
  }

  Widget _buildGptMarkdownWidget({
    required String rawData,
    required GptMarkdownThemeData mdTheme,
    required TextStyle bodyStyle,
    required Map<String, HtmlTag?> htmlTags,
  }) {
    final wrapped = MarkdownPreprocessing.wrapBareLatexEnvironments(rawData);
    final processed = MarkdownPreprocessing.stylizeCjkEmphasis(wrapped);
    return GptMarkdownTheme(
      gptThemeData: mdTheme,
      child: GptMarkdown(
        processed,
        style: bodyStyle,
        textAlign: widget.textAlign,
        isStreaming: widget.isStreaming,
        useDollarSignsForLatex: true,
        html: true,
        htmlTags: htmlTags,
        autolink: true,
        onLinkTap: widget.onTapLink,
        codeBuilder: (context, name, code, closed) {
          final normalized = name.trim().toLowerCase();
          if (MarkdownMermaidCard.handlesFenceLanguage(normalized)) {
            return MarkdownMermaidCard(
              source: code,
              isStreaming: widget.isStreaming && !closed,
            );
          }
          if ((normalized == 'html' || normalized == 'htm') && closed) {
            return MarkdownHtmlBlock(
              html: code,
              showCardChrome: true,
              initiallyRendered: false,
              onTapUrl: widget.onTapLink == null
                  ? null
                  : (url) async {
                      widget.onTapLink!(url, url);
                      return true;
                    },
            );
          }
          return MarkdownCodeCard(
            language: name,
            code: code,
            isStreaming: widget.isStreaming && !closed,
          );
        },
      ),
    );
  }

  List<MarkdownTableSegment> _resolveMemoizedTableSegments(String data) {
    if (_cachedSplitSegments != null && _cachedSplitData == data) {
      return _cachedSplitSegments!;
    }
    final built = splitMarkdownWithWideTables(data);
    _cachedSplitData = data;
    _cachedSplitSegments = built;
    return built;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final style =
        widget.roomStyle ??
        (isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final mdTheme = buildAssistantMarkdownTheme(
      context,
      colors: colors,
      isDark: isDark,
      isRoomMode: widget.isRoomMode,
      roomStyle: style,
    );
    final bodyStyle =
        widget.baseTextStyle ??
        PolyglotTypography.body(
          widget.isRoomMode ? style.inkPrimary : colors.textPrimary,
        );
    final htmlTags = _resolveMemoizedHtmlTags(
      colors: colors,
      isDark: isDark,
      isRoomMode: widget.isRoomMode,
      roomStyle: style,
      bodyStyle: bodyStyle,
    );

    Widget buildWideTable(ParsedMarkdownTable table) {
      return ResponsiveMarkdownTable(
        table: table,
        isRoomMode: widget.isRoomMode,
        roomStyle: style,
        isStreaming: widget.isStreaming,
        onTapLink: widget.onTapLink,
        nativeTableBuilder: (context, rawMarkdown) => _buildGptMarkdownWidget(
          rawData: rawMarkdown,
          mdTheme: mdTheme,
          bodyStyle: bodyStyle,
          htmlTags: htmlTags,
        ),
      );
    }

    final segments = widget.enableResponsiveTables
        ? _resolveMemoizedTableSegments(widget.data)
        : null;
    final hasWideTable =
        segments != null &&
        segments.any((segment) => segment is MarkdownWideTableSegment);

    final Widget content;
    if (!hasWideTable) {
      content = _buildGptMarkdownWidget(
        rawData: widget.data,
        mdTheme: mdTheme,
        bodyStyle: bodyStyle,
        htmlTags: htmlTags,
      );
    } else if (segments.length == 1 &&
        segments.first is MarkdownWideTableSegment) {
      content = buildWideTable(
        (segments.first as MarkdownWideTableSegment).table,
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < segments.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            switch (segments[i]) {
              MarkdownProseSegment(:final markdown) => _buildGptMarkdownWidget(
                rawData: markdown,
                mdTheme: mdTheme,
                bodyStyle: bodyStyle,
                htmlTags: htmlTags,
              ),
              MarkdownWideTableSegment(:final table) => buildWideTable(table),
            },
          ],
        ],
      );
    }

    return widget.selectable ? SelectionArea(child: content) : content;
  }
}
