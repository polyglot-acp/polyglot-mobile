import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_tokens.dart';

/// Unified material surface for all Sky Islands widgets (ADR 0014).
///
/// Renders smoked-obsidian darkroom (or warm mineral lightroom) translucency
/// (`89%–92%`), a directional top skylight bevel (`0.85px`), a carved underside
/// lip (`2.6dp`), and altitude-tuned dual-layer elevation shadows across the
/// 4 [SkyIslandAltitude] tiers.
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
      if (clampedGlow > 0.01)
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

    final topBlendTarget = Color.lerp(
      palette.crestHighlight,
      resolvedAccent,
      0.58,
    )!;
    final topColor = Color.lerp(
      resolvedBase,
      topBlendTarget,
      0.065 + clampedTint * 0.055,
    )!;
    final bottomShade = palette.isDark
        ? Color.lerp(resolvedBase, palette.shadowColor, 0.28)!
        : Color.lerp(resolvedBase, palette.surfaceRecessed, 0.24)!;

    Widget inner = child;
    if (padding != null) {
      inner = Padding(padding: padding!, child: inner);
    }

    inner = CustomPaint(
      painter: backgroundPainter,
      foregroundPainter: _SkyIslandRimBevelPainter(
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

    final bottomOpacity =
        (clampedOpacity + SkyIslandTokens.surfaceOpacityBottomBoost)
            .clamp(0.0, 1.0);

    return Container(
      width: width,
      height: _resolvedHeight,
      decoration: BoxDecoration(
        borderRadius: resolvedRadius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const <double>[0.0, 0.42, 1.0],
          colors: <Color>[
            topColor.withValues(alpha: clampedOpacity),
            resolvedBase.withValues(alpha: clampedOpacity),
            bottomShade.withValues(alpha: bottomOpacity),
          ],
        ),
        boxShadow: _buildShadows(palette, resolvedAccent),
      ),
      child: ClipRRect(
        borderRadius: resolvedRadius,
        child: inner,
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

/// Paints the directional skylight top bevel, subtle vertical-gradient rim,
/// and carved underside thickness lip for [SkyIslandSurface].
final class _SkyIslandRimBevelPainter extends CustomPainter {
  const _SkyIslandRimBevelPainter({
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

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 2.0 || size.height <= 2.0) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);

    canvas.save();
    canvas.clipRRect(rrect);

    if (showUndersideLip &&
        size.height >= SkyIslandTokens.undersideLipMinCardHeight) {
      final lipH = SkyIslandTokens.undersideLipHeight;
      final lipRect = Rect.fromLTWH(0.0, size.height - lipH, size.width, lipH);
      final lipAlpha = palette.isDark
          ? SkyIslandTokens.alphaDimmedLabel
          : SkyIslandTokens.alphaHairlineSubtle;
      canvas.drawRect(
        lipRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              palette.shadowColor.withValues(alpha: 0.0),
              palette.shadowColor.withValues(alpha: lipAlpha),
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
      final crestColor = Color.lerp(palette.crestHighlight, accent, 0.42)!;
      final peakAlpha = lerpDouble(
        SkyIslandTokens.alphaLightTint,
        SkyIslandTokens.alphaHairlineStrong,
        (rimStrength + skylightTint) * 0.5,
      )!;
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
            stops: const <double>[0.0, 0.24, 0.76, 1.0],
          ).createShader(crestRect)
          ..strokeWidth = SkyIslandTokens.bevelCrestWidth,
      );
    }

    canvas.restore();

    final strokeRRect = rrect.deflate(rimWidth * 0.5);
    final topRimColor = Color.lerp(palette.crestHighlight, accent, 0.65)!
        .withValues(
          alpha: lerpDouble(
            SkyIslandTokens.alphaLightTint,
            SkyIslandTokens.alphaActiveLabel,
            rimStrength,
          )!,
        );
    final midRimColor = accent.withValues(
      alpha: lerpDouble(
        SkyIslandTokens.alphaWhisper,
        SkyIslandTokens.alphaHairlineStrong,
        rimStrength,
      )!,
    );
    final bottomRimColor = palette.shadowColor.withValues(
      alpha: palette.isDark
          ? SkyIslandTokens.alphaHairlineStrong
          : SkyIslandTokens.alphaLightTint,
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
  bool shouldRepaint(covariant _SkyIslandRimBevelPainter old) =>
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
