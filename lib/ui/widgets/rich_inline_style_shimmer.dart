part of 'rich_inline_markdown.dart';

/// Strictly validated subset of inline CSS properties accepted on allowlisted
/// inline HTML spans (`<span>`, `<mark>`, `<small>`).
///
/// Rejects arbitrary CSS properties, remote URLs, scripts, and out-of-range
/// metrics that could break mobile layout or introduce unsafe content.
@immutable
final class SanitizedInlineStyle {
  const SanitizedInlineStyle({
    this.color,
    this.backgroundColor,
    this.opacity,
    this.fontSizeScale,
    this.letterSpacingPx,
  });

  static const SanitizedInlineStyle empty = SanitizedInlineStyle();

  final Color? color;
  final Color? backgroundColor;
  final double? opacity;
  final double? fontSizeScale;
  final double? letterSpacingPx;

  bool get isEmpty =>
      color == null &&
      backgroundColor == null &&
      opacity == null &&
      fontSizeScale == null &&
      letterSpacingPx == null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SanitizedInlineStyle &&
          color == other.color &&
          backgroundColor == other.backgroundColor &&
          opacity == other.opacity &&
          fontSizeScale == other.fontSizeScale &&
          letterSpacingPx == other.letterSpacingPx;

  @override
  int get hashCode => Object.hash(
    color,
    backgroundColor,
    opacity,
    fontSizeScale,
    letterSpacingPx,
  );
}

final RegExp _strictHexColorRe = RegExp(
  r'^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$',
);
final RegExp _emSizeRe = RegExp(
  r'^(\d+(?:\.\d+)?|\.\d+)\s*em$',
  caseSensitive: false,
);
final RegExp _pxSpacingRe = RegExp(
  r'^([-+]?(?:\d+(?:\.\d+)?|\.\d+))\s*px$',
  caseSensitive: false,
);
final RegExp _unsafeCssValueRe = RegExp(
  r'(url\s*\(|expression\s*\(|javascript:|data:|@import|\\)',
  caseSensitive: false,
);

/// Parses a strict `#RGB` or `#RRGGBB` hex color string, returning `null` for
/// any other format (named colors, `rgb()`, 8-digit hex, etc.).
Color? parseSanitizedHexColor(String? raw) {
  if (raw == null) return null;
  final match = _strictHexColorRe.firstMatch(raw.trim());
  if (match == null) return null;
  final hex = match.group(1)!;
  final expanded = hex.length == 3
      ? '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}'
      : hex;
  final value = int.tryParse('FF$expanded', radix: 16);
  return value != null ? Color(value) : null;
}

/// Parses an inline `style="..."` attribute into a [SanitizedInlineStyle].
///
/// Only allowlisted declarations are kept:
/// - `color`: strict `#RGB` / `#RRGGBB`
/// - `opacity`: finite float clamped to `0.25..1.0`
/// - `font-size`: `em` multiplier clamped to `0.75..1.35`
/// - `letter-spacing`: `px` value clamped to `-0.5..3.0` (or bare `0`)
/// - `background-color` (only when [allowBackgroundColor] is `true`): strict
///   `#RGB` / `#RRGGBB`
SanitizedInlineStyle parseSanitizedInlineStyle(
  String? rawStyle, {
  bool allowBackgroundColor = false,
}) {
  if (rawStyle == null) return SanitizedInlineStyle.empty;
  final trimmed = rawStyle.trim();
  if (trimmed.isEmpty || trimmed.length > 512) {
    return SanitizedInlineStyle.empty;
  }

  Color? color;
  Color? backgroundColor;
  double? opacity;
  double? fontSizeScale;
  double? letterSpacingPx;

  for (final decl in trimmed.split(';')) {
    final cleanDecl = decl.trim();
    if (cleanDecl.isEmpty) continue;
    final colonIdx = cleanDecl.indexOf(':');
    if (colonIdx <= 0 || colonIdx >= cleanDecl.length - 1) continue;
    final prop = cleanDecl.substring(0, colonIdx).trim().toLowerCase();
    final val = cleanDecl.substring(colonIdx + 1).trim();
    if (val.isEmpty || _unsafeCssValueRe.hasMatch(val)) continue;

    switch (prop) {
      case 'color':
        color = parseSanitizedHexColor(val) ?? color;
      case 'background-color':
        if (allowBackgroundColor) {
          backgroundColor = parseSanitizedHexColor(val) ?? backgroundColor;
        }
      case 'opacity':
        final parsed = double.tryParse(val);
        if (parsed != null && parsed.isFinite) {
          opacity = parsed.clamp(
            RichInlineCapabilities.minOpacity,
            RichInlineCapabilities.maxOpacity,
          );
        }
      case 'font-size':
        final match = _emSizeRe.firstMatch(val);
        final parsed = match != null ? double.tryParse(match.group(1)!) : null;
        if (parsed != null && parsed.isFinite) {
          fontSizeScale = parsed.clamp(
            RichInlineCapabilities.minFontSizeScale,
            RichInlineCapabilities.maxFontSizeScale,
          );
        }
      case 'letter-spacing':
        if (val == '0' || val == '+0' || val == '-0') {
          letterSpacingPx = 0.0;
        } else {
          final match = _pxSpacingRe.firstMatch(val);
          final parsed = match != null
              ? double.tryParse(match.group(1)!)
              : null;
          if (parsed != null && parsed.isFinite) {
            letterSpacingPx = parsed.clamp(
              RichInlineCapabilities.minLetterSpacingPx,
              RichInlineCapabilities.maxLetterSpacingPx,
            );
          }
        }
      default:
        break;
    }
  }

  return SanitizedInlineStyle(
    color: color,
    backgroundColor: backgroundColor,
    opacity: opacity,
    fontSizeScale: fontSizeScale,
    letterSpacingPx: letterSpacingPx,
  );
}

/// Returns `true` when an allowlisted `<span>` requests the gentle shimmer
/// effect via `data-effect="shimmer"` or `data-shimmer="iridescent"`.
bool isShimmerSpanAttributes(Map<String, String> attributes) {
  final effect =
      attributes[RichInlineCapabilities.shimmerEffectAttribute]
          ?.trim()
          .toLowerCase() ??
      '';
  if (effect == RichInlineCapabilities.shimmerEffectValue) return true;
  final shimmer =
      attributes[RichInlineCapabilities.shimmerLegacyAttribute]
          ?.trim()
          .toLowerCase() ??
      '';
  return shimmer.isNotEmpty &&
      shimmer != 'false' &&
      shimmer != 'none' &&
      shimmer != 'off' &&
      shimmer != '0';
}

/// Lightweight 60fps horizontal shimmer span for `<span data-effect="shimmer">`
/// and `<span data-shimmer="iridescent">`.
///
/// Uses a seamless periodic 5.5s linear sweep over opaque, legible stops
/// derived from [RoomStyle.curtainWarmColors], cleanly disposes its
/// [AnimationController], avoids double text scaling inside `WidgetSpan`, and
/// stops animating when [MediaQuery.disableAnimationsOf] is `true`.
final class RichInlineShimmerText extends StatefulWidget {
  const RichInlineShimmerText({
    super.key,
    required this.spans,
    required this.baseStyle,
    required this.roomStyle,
    required this.isDark,
  });

  final List<InlineSpan> spans;
  final TextStyle baseStyle;
  final RoomStyle roomStyle;
  final bool isDark;

  /// Resolves opaque, high-legibility shimmer gradient colors from
  /// [roomStyle.curtainWarmColors] with a warm-bronze fallback.
  static List<Color> resolveShimmerColors(
    RoomStyle roomStyle, {
    required bool isDark,
  }) {
    final extracted = <Color>[];
    for (final c in roomStyle.curtainWarmColors) {
      if (c.a > 0.05) {
        extracted.add(c.withValues(alpha: 1.0));
      }
    }
    final fallbackBase = isDark
        ? const Color(0xFFCFA97C)
        : const Color(0xFF9C6F3F);
    final highlight = isDark
        ? const Color(0xFFF3E4CE)
        : const Color(0xFF5C3F21);

    if (extracted.isEmpty) {
      return <Color>[fallbackBase, highlight, fallbackBase];
    }
    if (extracted.length == 1) {
      final primary = extracted.first;
      final luminous = Color.lerp(
        primary,
        isDark ? const Color(0xFFFFF5E6) : const Color(0xFF3E2914),
        isDark ? 0.42 : 0.34,
      )!;
      return <Color>[primary, luminous, primary];
    }
    return <Color>[...extracted, extracted.first];
  }

  @override
  State<RichInlineShimmerText> createState() => _RichInlineShimmerTextState();
}

final class _RichInlineShimmerTextState extends State<RichInlineShimmerText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _animationsDisabled = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 5500),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disabled = MediaQuery.disableAnimationsOf(context);
    _animationsDisabled = disabled;
    if (disabled) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    } else {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gradientColors = RichInlineShimmerText.resolveShimmerColors(
      widget.roomStyle,
      isDark: widget.isDark,
    );
    final richText = Text.rich(
      TextSpan(
        style: widget.baseStyle.copyWith(color: Colors.white),
        children: widget.spans,
      ),
      textScaler: TextScaler.noScaling,
    );

    if (_animationsDisabled) {
      return ShaderMask(
        key: const ValueKey<String>('rich-inline-shimmer-static'),
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: gradientColors,
        ).createShader(bounds),
        child: richText,
      );
    }

    return AnimatedBuilder(
      animation: _controller,
      child: richText,
      builder: (context, child) {
        // Exact period 2.0 matching Alignment(-1..1) with TileMode.repeated so
        // value 0.0 and 1.0 are mathematically identical (zero wrap seam).
        final slide = _controller.value * 2.0;
        return ShaderMask(
          key: const ValueKey<String>('rich-inline-shimmer-active'),
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(-1.0 + slide, 0),
            end: Alignment(1.0 + slide, 0),
            colors: gradientColors,
            tileMode: TileMode.repeated,
          ).createShader(bounds),
          child: child,
        );
      },
    );
  }
}

/// Immutable geometric parameters for a single visual-line stroke of the
/// hand-drawn chisel-tip highlighter brush.
///
/// Computed strictly from a deterministic text-hash PRNG (`seed = stableHash`)
/// so identical highlighted phrases always paint identical organic strokes
/// across frames with zero jitter.
@immutable
final class ChiselTipStrokeGeometry {
  const ChiselTipStrokeGeometry({
    required this.lineRect,
    required this.slantDegrees,
    required this.overshootLeft,
    required this.overshootRight,
    required this.topControlOffsets,
    required this.bottomControlOffsets,
  });

  final Rect lineRect;
  final double slantDegrees;
  final double overshootLeft;
  final double overshootRight;
  final List<double> topControlOffsets;
  final List<double> bottomControlOffsets;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ChiselTipStrokeGeometry ||
        other.lineRect != lineRect ||
        other.slantDegrees != slantDegrees ||
        other.overshootLeft != overshootLeft ||
        other.overshootRight != overshootRight ||
        other.topControlOffsets.length != topControlOffsets.length ||
        other.bottomControlOffsets.length != bottomControlOffsets.length) {
      return false;
    }
    for (var i = 0; i < topControlOffsets.length; i++) {
      if (other.topControlOffsets[i] != topControlOffsets[i] ||
          other.bottomControlOffsets[i] != bottomControlOffsets[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    lineRect,
    slantDegrees,
    overshootLeft,
    overshootRight,
    Object.hashAll(topControlOffsets),
    Object.hashAll(bottomControlOffsets),
  );
}

/// Deterministic hand-drawn chisel-tip highlighter brush painter (`<mark>`).
///
/// Paints organic translucent marker ink across the lower `40%–94%` of each
/// visual text line box with:
/// - Deterministic text-hash PRNG noise (zero per-frame flicker)
/// - `8°–14°` chisel-nib start/end slant
/// - `2–4px` left/right brush overshoot
/// - `±1.2px` quadratic-Bezier organic top/bottom edge wobble
/// - Horizontal ink-pooling `LinearGradient` (denser at entry & lift)
/// - Delicate dry-bristle edge accent
/// - Same-line `TextBox` merging so multi-style and multi-line wrapped spans
///   paint cleanly without mid-line seams or horizontal overflow.
final class ChiselTipHighlightPainter extends CustomPainter {
  const ChiselTipHighlightPainter({
    required this.textSpan,
    required this.markerColor,
    required this.seedText,
    required this.isDark,
    required this.textDirection,
  });

  final TextSpan textSpan;
  final Color markerColor;
  final String seedText;
  final bool isDark;
  final TextDirection textDirection;

  /// Stable 31-bit FNV-1a hash of [text] (independent of Dart runtime object
  /// identity or hash-salt randomization).
  static int deterministicSeed(String text) {
    var hash = 0x811C9DC5;
    for (var i = 0; i < text.length; i++) {
      hash ^= text.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash == 0 ? 1 : hash;
  }

  /// Merges adjacent [TextBox] rectangles belonging to the same visual line
  /// (within `4.0px` vertical tolerance) into one continuous bounding [Rect]
  /// per visual line.
  static List<Rect> mergeLineBoxes(List<TextBox> boxes) {
    if (boxes.isEmpty) return const <Rect>[];
    final sorted = boxes
        .map((b) => b.toRect())
        .where((r) => r.width > 0.5 && r.height > 0.5)
        .toList(growable: false)
      ..sort((a, b) {
        final dy = a.top.compareTo(b.top);
        return dy != 0 ? dy : a.left.compareTo(b.left);
      });
    if (sorted.isEmpty) return const <Rect>[];

    final merged = <Rect>[sorted.first];
    for (var i = 1; i < sorted.length; i++) {
      final current = sorted[i];
      final prev = merged.last;
      final sameLine =
          (current.top - prev.top).abs() <= 4.0 &&
          (current.bottom - prev.bottom).abs() <= 6.0;
      if (sameLine) {
        merged[merged.length - 1] = Rect.fromLTRB(
          math.min(prev.left, current.left),
          math.min(prev.top, current.top),
          math.max(prev.right, current.right),
          math.max(prev.bottom, current.bottom),
        );
      } else {
        merged.add(current);
      }
    }
    return merged;
  }

  /// Computes deterministic organic brush geometry for a single visual line.
  static ChiselTipStrokeGeometry buildLineStrokeGeometry({
    required Rect lineRect,
    required String seedText,
    required int lineIndex,
  }) {
    var state =
        (deterministicSeed(seedText) ^ ((lineIndex + 1) * 0x27D4EB2D)) &
        0x7FFFFFFF;
    double nextUnit() {
      state = ((state * 1103515245) + 12345) & 0x7FFFFFFF;
      return ((state >> 16) & 0x7FFF) / 32767.0;
    }

    // Chisel nib slant between 8° and 14°.
    final slantDegrees = 8.0 + nextUnit() * 6.0;
    // Brush overshoot between 2.0px and 4.0px on each end.
    final overshootLeft = 2.0 + nextUnit() * 2.0;
    final overshootRight = 2.0 + nextUnit() * 2.0;
    // Organic ±1.2px quadratic-Bezier control offsets across 3 segments.
    final topOffsets = List<double>.generate(
      3,
      (_) => (nextUnit() * 2.0 - 1.0) * 1.2,
      growable: false,
    );
    final bottomOffsets = List<double>.generate(
      3,
      (_) => (nextUnit() * 2.0 - 1.0) * 1.2,
      growable: false,
    );

    return ChiselTipStrokeGeometry(
      lineRect: lineRect,
      slantDegrees: slantDegrees,
      overshootLeft: overshootLeft,
      overshootRight: overshootRight,
      topControlOffsets: topOffsets,
      bottomControlOffsets: bottomOffsets,
    );
  }

  /// Builds the closed chisel-tip marker polygon/Bezier [Path] for [geometry].
  static Path buildStrokePath(ChiselTipStrokeGeometry geometry) {
    final rect = geometry.lineRect;
    final topY = rect.top + rect.height * 0.40;
    final bottomY = rect.top + rect.height * 0.94;
    final strokeHeight = (bottomY - topY).clamp(4.0, 28.0);
    final slantDx =
        strokeHeight * math.tan(geometry.slantDegrees * math.pi / 180.0);

    final leftTopX = rect.left - geometry.overshootLeft + slantDx * 0.55;
    final leftBottomX = rect.left - geometry.overshootLeft - slantDx * 0.45;
    final rightTopX = rect.right + geometry.overshootRight + slantDx * 0.45;
    final rightBottomX = rect.right + geometry.overshootRight - slantDx * 0.55;

    final path = Path()..moveTo(leftTopX, topY);
    final topSegCount = geometry.topControlOffsets.length;
    final topSpanX = rightTopX - leftTopX;
    for (var i = 0; i < topSegCount; i++) {
      final ctrlX = leftTopX + topSpanX * ((i + 0.5) / topSegCount);
      final endX = leftTopX + topSpanX * ((i + 1) / topSegCount);
      final wobbleY = topY + geometry.topControlOffsets[i];
      path.quadraticBezierTo(ctrlX, wobbleY, endX, topY);
    }

    // Chisel-tip right end slant.
    path.lineTo(rightBottomX, bottomY);

    // Organic bottom edge returning right -> left.
    final botSegCount = geometry.bottomControlOffsets.length;
    final botSpanX = rightBottomX - leftBottomX;
    for (var i = botSegCount - 1; i >= 0; i--) {
      final ctrlX = leftBottomX + botSpanX * ((i + 0.5) / botSegCount);
      final endX = leftBottomX + botSpanX * (i / botSegCount);
      final wobbleY = bottomY + geometry.bottomControlOffsets[i];
      path.quadraticBezierTo(ctrlX, wobbleY, endX, bottomY);
    }

    path.close();
    return path;
  }

  List<Rect> _measureLineRects(Size size) {
    if (size.width <= 0 || size.height <= 0) return const <Rect>[];
    var hasPlaceholder = false;
    textSpan.visitChildren((span) {
      if (span is PlaceholderSpan) {
        hasPlaceholder = true;
        return false;
      }
      return true;
    });
    if (hasPlaceholder) {
      return <Rect>[Rect.fromLTWH(0, 0, size.width, size.height)];
    }

    final plain = textSpan.toPlainText(
      includePlaceholders: false,
      includeSemanticsLabels: false,
    );
    if (plain.isEmpty) return const <Rect>[];
    final painter = TextPainter(
      text: textSpan,
      textDirection: textDirection,
      textScaler: TextScaler.noScaling,
    );
    try {
      painter.layout(maxWidth: size.width);
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: plain.length),
      );
      return mergeLineBoxes(boxes);
    } finally {
      painter.dispose();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final lineRects = _measureLineRects(size);
    if (lineRects.isEmpty) return;

    // High-contrast translucent marker ink (34%–40% alpha) preserving crisp
    // darkroom ivory readability.
    final baseAlpha = isDark ? 0.38 : 0.34;
    final startPoolAlpha = (baseAlpha + 0.06).clamp(0.32, 0.44);
    final midAlpha = (baseAlpha - 0.04).clamp(0.30, 0.40);
    final liftPoolAlpha = (baseAlpha + 0.04).clamp(0.32, 0.44);

    for (var i = 0; i < lineRects.length; i++) {
      final geometry = buildLineStrokeGeometry(
        lineRect: lineRects[i],
        seedText: seedText,
        lineIndex: i,
      );
      final path = buildStrokePath(geometry);
      final bounds = path.getBounds();
      if (bounds.isEmpty) continue;

      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: <Color>[
            markerColor.withValues(alpha: startPoolAlpha),
            markerColor.withValues(alpha: midAlpha),
            markerColor.withValues(alpha: midAlpha),
            markerColor.withValues(alpha: liftPoolAlpha),
          ],
          stops: const <double>[0.0, 0.16, 0.82, 1.0],
        ).createShader(bounds)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.drawPath(path, fillPaint);

      // Delicate dry-bristle lower-edge accent stroke.
      final bristleY =
          geometry.lineRect.top + geometry.lineRect.height * 0.90;
      final bristleLeft = geometry.lineRect.left - geometry.overshootLeft * 0.5;
      final bristleRight =
          geometry.lineRect.right + geometry.overshootRight * 0.7;
      if (bristleRight > bristleLeft + 4.0) {
        final bristlePaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: <Color>[
              markerColor.withValues(alpha: 0.0),
              markerColor.withValues(alpha: baseAlpha * 0.52),
              markerColor.withValues(alpha: baseAlpha * 0.24),
              markerColor.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.22, 0.78, 1.0],
          ).createShader(
            Rect.fromLTWH(bristleLeft, bristleY - 1, bristleRight - bristleLeft, 2),
          )
          ..strokeWidth = 0.9
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke
          ..isAntiAlias = true;
        final bristlePath = Path()
          ..moveTo(bristleLeft, bristleY)
          ..quadraticBezierTo(
            (bristleLeft + bristleRight) * 0.5,
            bristleY + geometry.bottomControlOffsets[1] * 0.75,
            bristleRight,
            bristleY - 0.35,
          );
        canvas.drawPath(bristlePath, bristlePaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant ChiselTipHighlightPainter oldDelegate) =>
      oldDelegate.markerColor != markerColor ||
      oldDelegate.seedText != seedText ||
      oldDelegate.isDark != isDark ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.textSpan != textSpan;
}

/// Multi-line-safe inline `<mark>` renderer combining
/// [ChiselTipHighlightPainter] with live interactive [Text.rich] children.
///
/// Attaches owned [TapGestureRecognizer]s for any nested `gpt_markdown`
/// [LinkTextSpan] / [TappableTextSpan] subtrees (since `WidgetSpan` isolates
/// children from the outer paragraph's `InlineTapTargets` mixin) and disposes
/// them cleanly across rebuilds and unmount.
final class RichInlineChiselMark extends StatefulWidget {
  const RichInlineChiselMark({
    super.key,
    required this.spans,
    required this.baseStyle,
    required this.markerColor,
    required this.seedText,
    required this.isDark,
  });

  final List<InlineSpan> spans;
  final TextStyle baseStyle;
  final Color markerColor;
  final String seedText;
  final bool isDark;

  @override
  State<RichInlineChiselMark> createState() => _RichInlineChiselMarkState();
}

final class _RichInlineChiselMarkState extends State<RichInlineChiselMark> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];
  late List<InlineSpan> _interactiveSpans;

  @override
  void initState() {
    super.initState();
    _interactiveSpans = _rebuildInteractiveSpans();
  }

  @override
  void didUpdateWidget(covariant RichInlineChiselMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.spans, widget.spans) ||
        oldWidget.baseStyle != widget.baseStyle ||
        oldWidget.seedText != widget.seedText) {
      _disposeRecognizers();
      _interactiveSpans = _rebuildInteractiveSpans();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  TapGestureRecognizer _createRecognizer(VoidCallback callback) {
    final recognizer = TapGestureRecognizer()..onTap = callback;
    _recognizers.add(recognizer);
    return recognizer;
  }

  InlineSpan _wireTapSpan(InlineSpan span, {VoidCallback? inheritedOnTap}) {
    if (span is PlaceholderSpan) return span;
    if (span is TextSpan) {
      VoidCallback? effectiveOnTap = inheritedOnTap;
      if (span is TappableTextSpan && span.onTap != null) {
        effectiveOnTap = span.onTap;
      }

      final wiredChildren = span.children
          ?.map((child) => _wireTapSpan(child, inheritedOnTap: effectiveOnTap))
          .toList(growable: false);

      final hasOwnText = span.text != null && span.text!.isNotEmpty;
      final effectiveRecognizer =
          span.recognizer ??
          (hasOwnText && effectiveOnTap != null
              ? _createRecognizer(effectiveOnTap)
              : null);

      if (span is LinkTextSpan) {
        if (span.text != null) {
          return LinkTextSpan(
            text: span.text!,
            url: span.url,
            linkStyle: span.linkStyle,
            onTap: span.onTap,
            hoverStyle: span.hoverStyle,
            style: span.style,
            recognizer: effectiveRecognizer,
            mouseCursor: span.mouseCursor,
            semanticsLabel: span.semanticsLabel,
          );
        }
        return LinkTextSpan.wrapping(
          children: wiredChildren ?? const <InlineSpan>[],
          url: span.url,
          linkStyle: span.linkStyle,
          onTap: span.onTap,
          hoverStyle: span.hoverStyle,
          style: span.style,
          mouseCursor: span.mouseCursor,
        );
      }

      if (span is TappableTextSpan) {
        if (span.text != null) {
          return TappableTextSpan(
            text: span.text!,
            onTap: span.onTap,
            hoverStyle: span.hoverStyle,
            style: span.style,
            recognizer: effectiveRecognizer,
            mouseCursor: span.mouseCursor,
            semanticsLabel: span.semanticsLabel,
          );
        }
        return TappableTextSpan.wrapping(
          children: wiredChildren ?? const <InlineSpan>[],
          onTap: span.onTap,
          hoverStyle: span.hoverStyle,
          style: span.style,
          mouseCursor: span.mouseCursor,
        );
      }

      return TextSpan(
        text: span.text,
        style: span.style,
        recognizer: effectiveRecognizer,
        mouseCursor: span.mouseCursor,
        semanticsLabel: span.semanticsLabel,
        children: wiredChildren,
      );
    }
    return span;
  }

  List<InlineSpan> _rebuildInteractiveSpans() => widget.spans
      .map((s) => _wireTapSpan(s))
      .toList(growable: false);

  @override
  Widget build(BuildContext context) {
    final textDirection = Directionality.of(context);
    final combinedSpan = TextSpan(
      style: widget.baseStyle,
      children: _interactiveSpans,
    );
    return CustomPaint(
      key: ValueKey<String>(
        'rich-inline-chisel-mark-${ChiselTipHighlightPainter.deterministicSeed(widget.seedText)}',
      ),
      painter: ChiselTipHighlightPainter(
        textSpan: combinedSpan,
        markerColor: widget.markerColor,
        seedText: widget.seedText,
        isDark: widget.isDark,
        textDirection: textDirection,
      ),
      child: Text.rich(
        combinedSpan,
        textDirection: textDirection,
        textScaler: TextScaler.noScaling,
      ),
    );
  }
}
