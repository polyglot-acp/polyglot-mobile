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
          opacity = parsed.clamp(0.25, 1.0);
        }
      case 'font-size':
        final match = _emSizeRe.firstMatch(val);
        final parsed = match != null ? double.tryParse(match.group(1)!) : null;
        if (parsed != null && parsed.isFinite) {
          fontSizeScale = parsed.clamp(0.75, 1.35);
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
            letterSpacingPx = parsed.clamp(-0.5, 3.0);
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
  final effect = attributes['data-effect']?.trim().toLowerCase() ?? '';
  if (effect == 'shimmer') return true;
  final shimmer = attributes['data-shimmer']?.trim().toLowerCase() ?? '';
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
