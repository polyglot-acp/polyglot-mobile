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
final RegExp _strictHex6ColorRe = RegExp(r'^#([0-9a-fA-F]{6})$');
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

/// Validated optional gradient and velocity settings parsed from a shimmer
/// `<span>`'s HTML attributes (`data-colors`, `data-speed`).
@immutable
final class SanitizedShimmerConfig {
  const SanitizedShimmerConfig({
    this.customColors,
    this.speed = RichInlineCapabilities.defaultShimmerSpeed,
  });

  final List<Color>? customColors;
  final double speed;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SanitizedShimmerConfig &&
          speed == other.speed &&
          listEquals(customColors, other.customColors);

  @override
  int get hashCode => Object.hash(
    speed,
    customColors == null ? null : Object.hashAll(customColors!),
  );
}

/// Parses an optional `data-colors="#HEX1,#HEX2[,#HEX3,#HEX4]"` attribute into
/// 2 to 4 opaque 6-digit hex colors (case-insensitive, whitespace trimmed).
///
/// Returns `null` (falling back to the default gilded shimmer palette) when
/// missing, malformed, or outside the 2..4 stop count bounds.
List<Color>? parseShimmerColors(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 128) return null;
  final tokens = trimmed.split(',');
  if (tokens.length < RichInlineCapabilities.minShimmerColors ||
      tokens.length > RichInlineCapabilities.maxShimmerColors) {
    return null;
  }
  final colors = <Color>[];
  for (final token in tokens) {
    final match = _strictHex6ColorRe.firstMatch(token.trim());
    if (match == null) return null;
    final value = int.tryParse('FF${match.group(1)!}', radix: 16);
    if (value == null) return null;
    colors.add(Color(value));
  }
  return List<Color>.unmodifiable(colors);
}

/// Parses an optional `data-speed="<number>"` multiplier on a shimmer `<span>`.
///
/// Positive finite numbers are clamped into
/// `[RichInlineCapabilities.minShimmerSpeed, RichInlineCapabilities.maxShimmerSpeed]`
/// (`[0.3, 2.0]`). Missing, non-positive, non-numeric, or non-finite values
/// fall back to [RichInlineCapabilities.defaultShimmerSpeed] (`1.0`).
double parseShimmerSpeed(String? raw) {
  if (raw == null) return RichInlineCapabilities.defaultShimmerSpeed;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 32) {
    return RichInlineCapabilities.defaultShimmerSpeed;
  }
  final parsed = double.tryParse(trimmed);
  if (parsed == null || !parsed.isFinite || parsed <= 0) {
    return RichInlineCapabilities.defaultShimmerSpeed;
  }
  return parsed.clamp(
    RichInlineCapabilities.minShimmerSpeed,
    RichInlineCapabilities.maxShimmerSpeed,
  );
}

/// Parses optional `data-colors` and `data-speed` attributes from an
/// allowlisted shimmer `<span>`.
SanitizedShimmerConfig parseShimmerConfig(Map<String, String> attributes) =>
    SanitizedShimmerConfig(
      customColors: parseShimmerColors(
        attributes[RichInlineCapabilities.shimmerColorsAttribute],
      ),
      speed: parseShimmerSpeed(
        attributes[RichInlineCapabilities.shimmerSpeedAttribute],
      ),
    );

/// Lightweight display-rate horizontal shimmer span for
/// `<span data-effect="shimmer">` and `<span data-shimmer="iridescent">`.
///
/// Uses a seamless periodic linear sweep (default 5.5s, scaled by optional
/// `data-speed` in `[0.3, 2.0]`) over opaque, legible stops (custom 2–4 hex
/// stops via `data-colors` or gilded defaults from
/// [RoomStyle.curtainWarmColors]). Isolates repaints in a [RepaintBoundary],
/// pauses its [AnimationController] when scrolled outside ancestor viewports
/// or when [MediaQuery.disableAnimationsOf] is `true`, and disposes cleanly.
final class RichInlineShimmerText extends StatefulWidget {
  const RichInlineShimmerText({
    super.key,
    required this.spans,
    required this.baseStyle,
    required this.roomStyle,
    required this.isDark,
    this.customColors,
    this.speed = RichInlineCapabilities.defaultShimmerSpeed,
  });

  final List<InlineSpan> spans;
  final TextStyle baseStyle;
  final RoomStyle roomStyle;
  final bool isDark;
  final List<Color>? customColors;
  final double speed;

  /// Computes the sweep period [Duration] for [speed], clamping positive
  /// values into `[0.3, 2.0]` and falling back to `5500ms` (`1.0`) otherwise.
  static Duration resolveShimmerDuration(double speed) {
    final effectiveSpeed = (!speed.isFinite || speed <= 0)
        ? RichInlineCapabilities.defaultShimmerSpeed
        : speed.clamp(
            RichInlineCapabilities.minShimmerSpeed,
            RichInlineCapabilities.maxShimmerSpeed,
          );
    return Duration(
      milliseconds:
          (RichInlineCapabilities.defaultShimmerPeriodMs / effectiveSpeed)
              .round(),
    );
  }

  /// Resolves opaque, seamlessly looping shimmer gradient stops.
  ///
  /// When [customColors] supplies 2 to 4 stops, closes the loop by wrapping
  /// back to the first stop (unless already equal) so [TileMode.repeated] has
  /// zero seam jump. Otherwise returns the default gilded palette derived from
  /// [roomStyle.curtainWarmColors].
  static List<Color> resolveShimmerColors(
    RoomStyle roomStyle, {
    required bool isDark,
    List<Color>? customColors,
  }) {
    if (customColors != null &&
        customColors.length >= RichInlineCapabilities.minShimmerColors &&
        customColors.length <= RichInlineCapabilities.maxShimmerColors) {
      final opaque = customColors
          .map((c) => c.withValues(alpha: 1.0))
          .toList(growable: false);
      return opaque.first == opaque.last
          ? List<Color>.unmodifiable(opaque)
          : List<Color>.unmodifiable(<Color>[...opaque, opaque.first]);
    }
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
  RichInlineShimmerTextState createState() => RichInlineShimmerTextState();
}

final class RichInlineShimmerTextState extends State<RichInlineShimmerText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  final List<ScrollPosition> _scrollPositions = <ScrollPosition>[];
  bool _animationsDisabled = false;
  bool _isInViewport = true;
  bool _viewportCheckScheduled = false;
  double _phaseOffset = 0.0;

  @visibleForTesting
  bool get isAnimatingForTesting => _controller.isAnimating;

  @visibleForTesting
  Duration? get durationForTesting => _controller.duration;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: RichInlineShimmerText.resolveShimmerDuration(widget.speed),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animationsDisabled = MediaQuery.disableAnimationsOf(context);
    _syncScrollListeners();
    _syncAnimation();
    _scheduleViewportCheck();
  }

  @override
  void didUpdateWidget(covariant RichInlineShimmerText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextDuration = RichInlineShimmerText.resolveShimmerDuration(
      widget.speed,
    );
    if (_controller.duration != nextDuration) {
      if (_controller.isAnimating) {
        _phaseOffset = (_phaseOffset + _controller.value) % 1.0;
        _controller.duration = nextDuration;
        _controller.repeat();
      } else {
        _controller.duration = nextDuration;
      }
    }
    _scheduleViewportCheck();
  }

  @override
  void dispose() {
    _detachScrollListeners();
    _controller.dispose();
    super.dispose();
  }

  void _detachScrollListeners() {
    for (final pos in _scrollPositions) {
      pos.removeListener(_scheduleViewportCheck);
    }
    _scrollPositions.clear();
  }

  void _syncScrollListeners() {
    _detachScrollListeners();
    context.visitAncestorElements((element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        final scrollable = element.state as ScrollableState;
        final pos = scrollable.position;
        if (!_scrollPositions.contains(pos)) {
          _scrollPositions.add(pos);
          pos.addListener(_scheduleViewportCheck);
        }
      }
      return true;
    });
  }

  void _scheduleViewportCheck() {
    if (_viewportCheckScheduled || _animationsDisabled || !mounted) return;
    _viewportCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportCheckScheduled = false;
      _updateViewportVisibility();
    });
  }

  void _updateViewportVisibility() {
    if (!mounted || _animationsDisabled) return;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return;
    }
    if (renderObject.size.isEmpty) {
      _setInViewport(false);
      return;
    }
    var visible = true;
    RenderObject? probe = renderObject;
    while (probe != null) {
      final RenderObject? viewport = RenderAbstractViewport.maybeOf(probe);
      if (viewport == null) break;
      if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
        final topLeft = renderObject.localToGlobal(
          Offset.zero,
          ancestor: viewport,
        );
        final widgetRect = topLeft & renderObject.size;
        final viewportRect = Offset.zero & viewport.size;
        if (!widgetRect.overlaps(viewportRect)) {
          visible = false;
          break;
        }
      }
      probe = viewport.parent;
    }
    _setInViewport(visible);
  }

  void _setInViewport(bool visible) {
    if (_isInViewport == visible) return;
    _isInViewport = visible;
    _syncAnimation();
  }

  void _syncAnimation() {
    final shouldAnimate = !_animationsDisabled && _isInViewport;
    if (shouldAnimate) {
      if (!_controller.isAnimating) {
        _phaseOffset = (_phaseOffset + _controller.value) % 1.0;
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final gradientColors = RichInlineShimmerText.resolveShimmerColors(
      widget.roomStyle,
      isDark: widget.isDark,
      customColors: widget.customColors,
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

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: richText,
        builder: (context, child) {
          // Exact period 2.0 matching Alignment(-1..1) with TileMode.repeated so
          // phase 0.0 and 1.0 are mathematically identical (zero wrap seam).
          final phase = (_phaseOffset + _controller.value) % 1.0;
          final slide = phase * 2.0;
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
      ),
    );
  }
}
