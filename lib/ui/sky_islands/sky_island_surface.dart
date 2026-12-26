import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_tokens.dart';

/// Unified material surface for all Sky Islands widgets (ADR 0014).
///
/// Renders smoked-obsidian darkroom glass or crisp neutral frosted light-mode
/// glass with altitude-tuned elevation shadows across the 4 [SkyIslandAltitude]
/// tiers. Optional [frostedBlurSigma] mounts a clipped [BackdropFilter]
/// strictly on the two static chrome islands (Top Crown & Bottom Composer /
/// Omnibar) while keeping Settings Constellation tiles and feed cards at
/// zero-blur (`0.0`) for 120Hz headroom.
final class SkyIslandSurface extends StatelessWidget {
  const SkyIslandSurface({
    super.key,
    required this.child,
    this.altitude = SkyIslandAltitude.anchoredChrome,
    this.sizeClass,
    this.baseColor,
    this.accentColor,
    this.borderRadius,
    this.radius,
    this.height,
    this.width,
    this.padding,
    this.rimStrength = SkyIslandTokens.rimStrengthResting,
    this.skylightTint = SkyIslandTokens.skylightTintDefault,
    this.glowStrength = SkyIslandTokens.glowStrengthOff,
    this.opacity = SkyIslandTokens.surfaceOpacityResting,
    this.rimWidth = SkyIslandTokens.rimWidthDefault,
    this.frostedBlurSigma = 0.0,
    this.backgroundPainter,
    this.foregroundPainter,
    this.showUndersideLip = true,
  });

  final Widget child;
  final SkyIslandAltitude altitude;
  final SkyIslandSizeClass? sizeClass;
  final Color? baseColor;
  final Color? accentColor;
  final BorderRadius? borderRadius;
  final double? radius;
  final double? height;
  final double? width;
  final EdgeInsetsGeometry? padding;
  final double rimStrength;
  final double skylightTint;
  final double glowStrength;
  final double opacity;
  final double rimWidth;
  final double frostedBlurSigma;
  final CustomPainter? backgroundPainter;
  final CustomPainter? foregroundPainter;
  final bool showUndersideLip;

  @visibleForTesting
  static int debugBuildCount = 0;

  double get _resolvedRadius =>
      radius ??
      switch (sizeClass) {
        SkyIslandSizeClass.hero => SkyIslandTokens.radiusHero,
        SkyIslandSizeClass.standard => SkyIslandTokens.radiusStandard,
        SkyIslandSizeClass.openSkyBuoy => SkyIslandTokens.radiusPocket,
        null => SkyIslandTokens.radiusStandard,
      };

  double? get _resolvedHeight =>
      height ??
      switch (sizeClass) {
        SkyIslandSizeClass.standard => SkyIslandTokens.standardHeight,
        SkyIslandSizeClass.hero => null,
        SkyIslandSizeClass.openSkyBuoy => null,
        null => null,
      };

  List<BoxShadow> _buildShadows(
    SkyIslandPalette palette,
    Color resolvedAccent,
  ) {
    final spec = SkyIslandTokens.elevationFor(
      altitude,
      brightness: palette.brightness,
    );
    final clampedGlow = glowStrength.clamp(0.0, 1.0);
    return <BoxShadow>[
      if (spec.farAlpha > 0.0)
        BoxShadow(
          color: palette.shadowColor.withValues(alpha: spec.farAlpha),
          blurRadius: spec.farBlur,
          spreadRadius: spec.farSpread,
          offset: Offset(0.0, spec.farOffsetY),
        ),
      if (spec.nearAlpha > 0.0)
        BoxShadow(
          color: palette.shadowColor.withValues(alpha: spec.nearAlpha),
          blurRadius: spec.nearBlur,
          offset: Offset(0.0, spec.nearOffsetY),
        ),
      if (palette.isDark && clampedGlow > 0.01)
        BoxShadow(
          color: resolvedAccent.withValues(
            alpha: clampedGlow * SkyIslandTokens.alphaHairlineDefault,
          ),
          blurRadius: SkyIslandTokens.glowBlurRadius(clampedGlow),
          spreadRadius: -SkyIslandTokens.spaceXxs * 0.5,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    debugBuildCount++;
    final palette = SkyIslandPalette.of(context);
    final resolvedBase = baseColor ?? palette.surfaceBase;
    final resolvedAccent = accentColor ?? palette.settingsAccent;
    final resolvedRadius =
        borderRadius ?? BorderRadius.circular(_resolvedRadius);
    final clampedTint = skylightTint.clamp(0.0, 1.0);
    final clampedOpacity = opacity.clamp(0.0, 1.0);
    final resolvedBlur = frostedBlurSigma > 0.0 ? frostedBlurSigma : 0.0;

    final Color topColor;
    final Color bottomShade;
    if (palette.isDark) {
      final topBlendTarget = Color.lerp(
        palette.crestHighlight,
        resolvedAccent,
        0.28,
      )!;
      topColor = Color.lerp(
        resolvedBase,
        topBlendTarget,
        0.045 + clampedTint * 0.035,
      )!;
      bottomShade = Color.lerp(resolvedBase, palette.shadowColor, 0.22)!;
    } else {
      topColor = Color.lerp(resolvedBase, palette.crestHighlight, 0.36)!;
      bottomShade = resolvedBase;
    }

    LinearGradient buildBodyGradient(double surfaceOpacity) {
      final bottomOpacity = palette.isDark
          ? (surfaceOpacity + SkyIslandTokens.surfaceOpacityBottomBoost)
                .clamp(0.0, 1.0)
          : surfaceOpacity;
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const <double>[0.0, 0.42, 1.0],
        colors: <Color>[
          topColor.withValues(alpha: surfaceOpacity),
          resolvedBase.withValues(alpha: surfaceOpacity),
          bottomShade.withValues(alpha: bottomOpacity),
        ],
      );
    }

    final bodyGradient = buildBodyGradient(clampedOpacity);

    Widget inner = child;
    if (padding != null) {
      inner = Padding(padding: padding!, child: inner);
    }

    inner = CustomPaint(
      painter: backgroundPainter,
      foregroundPainter: SkyIslandRimBevelPainter(
        borderRadius: resolvedRadius,
        accent: resolvedAccent,
        palette: palette,
        rimStrength: rimStrength.clamp(0.0, 1.0),
        skylightTint: clampedTint,
        rimWidth: rimWidth,
        showUndersideLip: showUndersideLip,
      ),
      child: inner,
    );

    if (foregroundPainter != null) {
      inner = CustomPaint(foregroundPainter: foregroundPainter, child: inner);
    }

    final shadows = _buildShadows(palette, resolvedAccent);

    if (resolvedBlur > 0.0) {
      final suspendedOpacity = math.max(clampedOpacity, 0.86);
      return SizedBox(
        width: width,
        height: _resolvedHeight,
        child: CustomPaint(
          painter: SkyIslandFrostedExteriorShadowPainter(
            borderRadius: resolvedRadius,
            shadows: shadows,
          ),
          child: ClipRRect(
            borderRadius: resolvedRadius,
            child: _RouteTransitionBlurGate(
              blurSigma: resolvedBlur,
              frostedGradient: bodyGradient,
              suspendedGradient: buildBodyGradient(suspendedOpacity),
              child: inner,
            ),
          ),
        ),
      );
    }

    return Container(
      width: width,
      height: _resolvedHeight,
      decoration: BoxDecoration(
        borderRadius: resolvedRadius,
        gradient: bodyGradient,
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: resolvedRadius,
        child: inner,
      ),
    );
  }
}

/// Suspends [BackdropFilter] strictly while the enclosing [ModalRoute] is
/// actively animating (`forward` or `reverse`, on either primary or secondary
/// transitions), listening only to status changes with zero idle tickers.
final class _RouteTransitionBlurGate extends StatefulWidget {
  const _RouteTransitionBlurGate({
    required this.blurSigma,
    required this.frostedGradient,
    required this.suspendedGradient,
    required this.child,
  });

  final double blurSigma;
  final Gradient frostedGradient;
  final Gradient suspendedGradient;
  final Widget child;

  @override
  State<_RouteTransitionBlurGate> createState() =>
      _RouteTransitionBlurGateState();
}

final class _RouteTransitionBlurGateState
    extends State<_RouteTransitionBlurGate> {
  final GlobalKey _contentKey = GlobalKey();
  Animation<double>? _primaryAnim;
  Animation<double>? _secondaryAnim;
  bool _suspendBlur = false;

  static bool _isInFlight(Animation<double>? animation) =>
      animation != null &&
      (animation.status == AnimationStatus.forward ||
          animation.status == AnimationStatus.reverse);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _rebindAnimations(route?.animation, route?.secondaryAnimation);
  }

  void _rebindAnimations(
    Animation<double>? nextPrimary,
    Animation<double>? nextSecondary,
  ) {
    if (!identical(_primaryAnim, nextPrimary)) {
      _primaryAnim?.removeStatusListener(_handleStatusChanged);
      _primaryAnim = nextPrimary;
      _primaryAnim?.addStatusListener(_handleStatusChanged);
    }
    if (!identical(_secondaryAnim, nextSecondary)) {
      _secondaryAnim?.removeStatusListener(_handleStatusChanged);
      _secondaryAnim = nextSecondary;
      _secondaryAnim?.addStatusListener(_handleStatusChanged);
    }
    _suspendBlur = _isInFlight(_primaryAnim) || _isInFlight(_secondaryAnim);
  }

  void _handleStatusChanged(AnimationStatus _) {
    final next = _isInFlight(_primaryAnim) || _isInFlight(_secondaryAnim);
    if (next != _suspendBlur && mounted) {
      setState(() => _suspendBlur = next);
    }
  }

  @override
  void dispose() {
    _primaryAnim?.removeStatusListener(_handleStatusChanged);
    _secondaryAnim?.removeStatusListener(_handleStatusChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    if (_suspendBlur) {
      return DecoratedBox(
        decoration: BoxDecoration(gradient: widget.suspendedGradient),
        child: content,
      );
    }
    return BackdropFilter(
      filter: ImageFilter.blur(
        sigmaX: widget.blurSigma,
        sigmaY: widget.blurSigma,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: widget.frostedGradient),
        child: content,
      ),
    );
  }
}

/// Shared two-row typographic skeleton for `62dp` [SkyIslandSizeClass.standard]
/// control tiles (`BYPASS`, `EFFORT`, `COMPACT`, `DELETE`).
final class SkyIslandStandardTileContent extends StatelessWidget {
  const SkyIslandStandardTileContent({
    super.key,
    required this.label,
    required this.labelColor,
    required this.trailing,
    required this.bottom,
    this.suppressDecoration = false,
  });

  final String label;
  final Color labelColor;
  final Widget trailing;
  final Widget bottom;
  final bool suppressDecoration;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(
                  labelColor,
                  size: SkyIslandTokens.textMicro,
                  weight: FontWeight.w600,
                  letterSpacing: SkyIslandTokens.letterSpacingKicker,
                  suppressDecoration: suppressDecoration,
                ),
              ),
            ),
            const SizedBox(width: SkyIslandTokens.spaceXxs),
            trailing,
          ],
        ),
        bottom,
      ],
    );
  }
}

/// Paints elevation [shadows] strictly *outside* [borderRadius] via an
/// even-odd cutout so frosted [BackdropFilter] chrome blurs real underlying
/// scene pixels rather than its own dark self-shadow.
@visibleForTesting
final class SkyIslandFrostedExteriorShadowPainter extends CustomPainter {
  const SkyIslandFrostedExteriorShadowPainter({
    required this.borderRadius,
    required this.shadows,
  });

  final BorderRadius borderRadius;
  final List<BoxShadow> shadows;

  @override
  void paint(Canvas canvas, Size size) {
    if (shadows.isEmpty || size.width <= 1.0 || size.height <= 1.0) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);

    var maxPad = 16.0;
    for (final s in shadows) {
      final extent =
          s.blurRadius * 2.5 + s.spreadRadius.abs() + s.offset.distance + 16.0;
      if (extent > maxPad) maxPad = extent;
    }

    final exteriorClip = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(maxPad))
      ..addRRect(rrect);

    canvas.save();
    canvas.clipPath(exteriorClip);
    for (final s in shadows) {
      final shifted = rrect.shift(s.offset);
      final spreadRRect = s.spreadRadius == 0.0
          ? shifted
          : shifted.inflate(s.spreadRadius);
      canvas.drawRRect(
        RRect.fromLTRBAndCorners(
          spreadRRect.left,
          spreadRRect.top,
          spreadRRect.right,
          spreadRRect.bottom,
          topLeft: Radius.elliptical(
            math.max(0.0, spreadRRect.tlRadiusX),
            math.max(0.0, spreadRRect.tlRadiusY),
          ),
          topRight: Radius.elliptical(
            math.max(0.0, spreadRRect.trRadiusX),
            math.max(0.0, spreadRRect.trRadiusY),
          ),
          bottomLeft: Radius.elliptical(
            math.max(0.0, spreadRRect.blRadiusX),
            math.max(0.0, spreadRRect.blRadiusY),
          ),
          bottomRight: Radius.elliptical(
            math.max(0.0, spreadRRect.brRadiusX),
            math.max(0.0, spreadRRect.brRadiusY),
          ),
        ),
        s.toPaint(),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant SkyIslandFrostedExteriorShadowPainter old) =>
      old.borderRadius != borderRadius || !listEquals(old.shadows, shadows);
}

/// Paints the directional top specular highlight, refined perimeter hairline,
/// and dark-mode carved underside lip for [SkyIslandSurface].
///
/// In Light Mode (`!palette.isDark`), suppresses any colored/blue perimeter
/// stroke and dark underside lip in favor of crisp neutral frosted-glass optics
/// (`0.75px` neutral micro-hairline + pure-white inner top specular).
@visibleForTesting
final class SkyIslandRimBevelPainter extends CustomPainter {
  const SkyIslandRimBevelPainter({
    required this.borderRadius,
    required this.accent,
    required this.palette,
    required this.rimStrength,
    required this.skylightTint,
    required this.rimWidth,
    required this.showUndersideLip,
  });

  final BorderRadius borderRadius;
  final Color accent;
  final SkyIslandPalette palette;
  final double rimStrength;
  final double skylightTint;
  final double rimWidth;
  final bool showUndersideLip;

  /// Whether this painter renders the carved underside shadow lip.
  /// Always `false` in Light Mode to avoid legacy Aero/Holo bottom beveling.
  bool get rendersUndersideLip => palette.isDark && showUndersideLip;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 2.0 || size.height <= 2.0) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);

    canvas.save();
    canvas.clipRRect(rrect);

    if (rendersUndersideLip &&
        size.height >= SkyIslandTokens.undersideLipMinCardHeight) {
      final lipH = SkyIslandTokens.undersideLipHeight;
      final lipRect = Rect.fromLTWH(0.0, size.height - lipH, size.width, lipH);
      canvas.drawRect(
        lipRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              palette.shadowColor.withValues(alpha: 0.0),
              palette.shadowColor.withValues(
                alpha: SkyIslandTokens.alphaDimmedLabel,
              ),
            ],
          ).createShader(lipRect),
      );
    }

    final topInset = (borderRadius.topLeft.x * 0.55).clamp(
      SkyIslandTokens.spaceXs,
      SkyIslandTokens.spaceLg,
    );
    if (size.width > topInset * 2.0 + SkyIslandTokens.spaceXxs) {
      final crestRect = Rect.fromLTWH(
        topInset,
        0.65,
        size.width - topInset * 2.0,
        1.0,
      );
      final Color crestColor;
      final double peakAlpha;
      final double crestWidth;
      if (palette.isDark) {
        crestColor = Color.lerp(palette.crestHighlight, accent, 0.24)!;
        peakAlpha = lerpDouble(
          SkyIslandTokens.alphaLightTint,
          SkyIslandTokens.alphaHairlineStrong,
          (rimStrength + skylightTint) * 0.5,
        )!;
        crestWidth = SkyIslandTokens.bevelCrestWidth;
      } else {
        crestColor = palette.crestHighlight;
        peakAlpha = SkyIslandTokens.lightGlassTopSpecularAlpha;
        crestWidth = SkyIslandTokens.lightGlassHairlineWidth;
      }
      canvas.drawLine(
        Offset(topInset, 0.75),
        Offset(size.width - topInset, 0.75),
        Paint()
          ..shader = LinearGradient(
            colors: <Color>[
              crestColor.withValues(alpha: 0.0),
              crestColor.withValues(alpha: peakAlpha),
              crestColor.withValues(alpha: peakAlpha),
              crestColor.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.20, 0.80, 1.0],
          ).createShader(crestRect)
          ..strokeWidth = crestWidth,
      );
    }

    canvas.restore();

    if (!palette.isDark) {
      const strokeW = SkyIslandTokens.lightGlassHairlineWidth;
      canvas.drawRRect(
        rrect.deflate(strokeW * 0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeW
          ..color = SkyIslandTokens.lightGlassHairlineColor,
      );
      return;
    }

    final strokeRRect = rrect.deflate(rimWidth * 0.5);
    final topRimColor = Color.lerp(palette.crestHighlight, accent, 0.35)!
        .withValues(
          alpha: lerpDouble(
            SkyIslandTokens.alphaLightTint,
            SkyIslandTokens.alphaHairlineStrong,
            rimStrength,
          )!,
        );
    final midRimColor = Color.lerp(palette.crestHighlight, accent, 0.45)!
        .withValues(
          alpha: lerpDouble(
            SkyIslandTokens.alphaWhisper,
            SkyIslandTokens.alphaHairlineDefault,
            rimStrength,
          )!,
        );
    final bottomRimColor = palette.shadowColor.withValues(
      alpha: SkyIslandTokens.alphaHairlineDefault,
    );

    canvas.drawRRect(
      strokeRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = rimWidth
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const <double>[0.0, 0.48, 1.0],
          colors: <Color>[topRimColor, midRimColor, bottomRimColor],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant SkyIslandRimBevelPainter old) =>
      old.borderRadius != borderRadius ||
      old.accent != accent ||
      old.palette.brightness != palette.brightness ||
      (old.rimStrength - rimStrength).abs() > 0.008 ||
      (old.skylightTint - skylightTint).abs() > 0.008 ||
      (old.rimWidth - rimWidth).abs() > 0.02 ||
      old.showUndersideLip != showUndersideLip;
}

/// Canonical [SkyIslandSizeClass.openSkyBuoy] borderless ambient text trigger.
///
/// Floats below a settings constellation without heavy card chrome while
/// preserving single-thumb tap ergonomics and accessibility semantics.
final class SkyIslandOpenSkyBuoy extends StatelessWidget {
  const SkyIslandOpenSkyBuoy({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.accentColor,
    this.active = false,
    this.enabled = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? accentColor;
  final bool active;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final resolvedAccent = accentColor ?? palette.settingsAccent;
    final foreground = !enabled
        ? palette.inkMuted.withValues(alpha: SkyIslandTokens.alphaDimmedLabel)
        : active
            ? resolvedAccent
            : palette.inkSecondary.withValues(
                alpha: SkyIslandTokens.alphaActiveLabel,
              );

    return Semantics(
      button: true,
      enabled: enabled,
      selected: active,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                onTap();
              }
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: SkyIslandTokens.buoyMinTouchHeight,
          ),
          child: Padding(
            padding: SkyIslandTokens.buoyPadding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: SkyIslandTokens.iconSizeSm, color: foreground),
                    const SizedBox(width: SkyIslandTokens.spaceXs),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(
                          foreground,
                          size: SkyIslandTokens.textLabel,
                          weight: active ? FontWeight.w600 : FontWeight.w500,
                          letterSpacing: SkyIslandTokens.letterSpacingTight,
                        ),
                      ),
                    ),
                  ],
                ),
                if (active) ...[
                  const SizedBox(height: SkyIslandTokens.spaceXxs),
                  Container(
                    width: SkyIslandTokens.spaceLg,
                    height: SkyIslandTokens.strokeStandard,
                    color: resolvedAccent.withValues(
                      alpha: SkyIslandTokens.alphaSecondaryLabel,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
