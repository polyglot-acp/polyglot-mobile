import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_fission_solver.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

export 'sky_island_fission_solver.dart';

/// Parametric `N`-Shard Obsidian Crystal Fission selector (ADR 0014 §2.2).
///
/// Supports both **Tap -> Tap** and **Zero-Lift Press -> Fracture -> Glide ->
/// Release** for `N = 2..9+` discrete choices (e.g. `MODEL`). Zero idle
/// tickers; respects `MediaQuery.disableAnimations`.
final class SkyIslandFissionChoice extends StatefulWidget {
  const SkyIslandFissionChoice({
    super.key,
    required this.label,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.accentColor,
    this.onEngagedChanged,
  });

  final String label;
  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelected;
  final Color? accentColor;
  final ValueChanged<bool>? onEngagedChanged;

  @override
  State<SkyIslandFissionChoice> createState() => SkyIslandFissionChoiceState();
}

@visibleForTesting
final class SkyIslandFissionChoiceState extends State<SkyIslandFissionChoice>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _fissioned = false;
  bool _reFusing = false;
  bool _zeroLiftActive = false;
  bool _cleaveHapticFired = false;
  int _nucleusIndex = 0;
  int? _hoveredIndex;
  SkyFissionLayout? _lastLayout;

  @visibleForTesting
  bool get isTickerActiveForTesting => _controller.isAnimating;

  @visibleForTesting
  bool get isExpandedForTesting => _fissioned && !_reFusing;

  int get _selectedIdx {
    if (widget.options.isEmpty) return 0;
    final idx = widget.options.indexOf(widget.selected);
    return idx >= 0 ? idx : 0;
  }

  @override
  void initState() {
    super.initState();
    _nucleusIndex = _selectedIdx;
    _controller = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.fissionExpandDuration,
      reverseDuration: SkyIslandTokens.fissionFuseDuration,
      value: 0.0,
    )
      ..addListener(_onTick)
      ..addStatusListener(_onStatus);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onTick)
      ..removeStatusListener(_onStatus)
      ..dispose();
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    if (!_reFusing &&
        !_cleaveHapticFired &&
        _controller.value >= SkyIslandTokens.fissionCleavageSplitT) {
      _cleaveHapticFired = true;
      unawaited(HapticFeedback.lightImpact());
    }
    setState(() {});
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {
        _reFusing = false;
        _fissioned = false;
        _hoveredIndex = null;
      });
      widget.onEngagedChanged?.call(false);
    }
  }

  void _triggerFission() {
    if (widget.options.length < SkyIslandTokens.fissionMinOptions) return;
    if (_fissioned && !_reFusing) return;
    _fissioned = true;
    _reFusing = false;
    _cleaveHapticFired = false;
    _nucleusIndex = _selectedIdx;
    widget.onEngagedChanged?.call(true);
    unawaited(HapticFeedback.selectionClick());
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
    } else {
      unawaited(_controller.forward());
    }
    setState(() {});
  }

  void _commitShard(int index) {
    if (widget.options.isEmpty) return;
    final clamped = index.clamp(0, widget.options.length - 1);
    final option = widget.options[clamped];
    _nucleusIndex = clamped;
    _reFusing = true;
    _hoveredIndex = null;
    unawaited(HapticFeedback.mediumImpact());
    widget.onSelected(option);
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 0.0;
      _reFusing = false;
      _fissioned = false;
      widget.onEngagedChanged?.call(false);
    } else {
      unawaited(_controller.reverse());
    }
    setState(() {});
  }

  void _onZeroLiftStart(DragStartDetails details) {
    _zeroLiftActive = true;
    _triggerFission();
    _updateZeroLiftHover(details.localPosition);
  }

  void _onZeroLiftUpdate(DragUpdateDetails details) {
    if (!_zeroLiftActive) return;
    _updateZeroLiftHover(details.localPosition);
  }

  void _updateZeroLiftHover(Offset localPos) {
    final layout = _lastLayout;
    if (layout == null) return;
    int? hit;
    for (final shard in layout.shards) {
      if (shard.targetRect
          .inflate(SkyIslandTokens.fissionHoverInflate)
          .contains(localPos)) {
        hit = shard.index;
        break;
      }
    }
    if (hit != _hoveredIndex) {
      if (hit != null) unawaited(HapticFeedback.selectionClick());
      setState(() {
        _hoveredIndex = hit;
      });
    }
  }

  void _onZeroLiftEnd() {
    if (!_zeroLiftActive) return;
    _zeroLiftActive = false;
    final picked = _hoveredIndex;
    if (picked != null) {
      _commitShard(picked);
    } else if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.studioAccent;
    final options = widget.options;
    if (options.isEmpty) return const SizedBox.shrink();

    final t = _controller.value.clamp(0.0, 1.0);
    final selectedIdx = _selectedIdx;
    const splitT = SkyIslandTokens.fissionCleavageSplitT;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : SkyIslandTokens.fissionMotherMaxWidth;
        final layout = SkyFissionGeometrySolver.solveLayout(
          count: options.length,
          availableWidth: availableW,
        );
        _lastLayout = layout;

        final expandT = _reFusing
            ? Curves.easeInOutCubic.transform(t)
            : Curves.easeOutCubic.transform(
                ((t - splitT * 0.5) / (1.0 - splitT * 0.5)).clamp(0.0, 1.0),
              );
        final height = lerpDouble(
          SkyIslandTokens.heroCollapsedHeight,
          layout.expandedHeight,
          expandT,
        )!;

        final poses = List<SkyFissionShardPose>.generate(
          math.min(options.length, layout.shards.length),
          (i) => SkyFissionGeometrySolver.evaluateShard(
            spec: layout.shards[i],
            layout: layout,
            t: t,
            reFusing: _reFusing,
            nucleusIndex: _nucleusIndex,
            hoveredIndex: _hoveredIndex,
            selectedIndex: selectedIdx,
          ),
          growable: false,
        );

        final drawOrder = List<int>.generate(poses.length, (i) => i);
        drawOrder.sort((a, b) {
          final wa =
              (poses[a].isNucleus ? 3 : 0) +
              (_hoveredIndex == a ? 2 : 0) +
              (selectedIdx == a ? 1 : 0);
          final wb =
              (poses[b].isNucleus ? 3 : 0) +
              (_hoveredIndex == b ? 2 : 0) +
              (selectedIdx == b ? 1 : 0);
          return wa.compareTo(wb);
        });

        final showMother = (!_reFusing && t < 0.34) || (_reFusing && t < 0.08);
        final showShards =
            (!_reFusing && t >= splitT * 0.85) || (_reFusing && t > 0.02);

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onPanStart: (!_fissioned || _zeroLiftActive) ? _onZeroLiftStart : null,
          onPanUpdate: _zeroLiftActive ? _onZeroLiftUpdate : null,
          onPanEnd: _zeroLiftActive ? (_) => _onZeroLiftEnd() : null,
          onPanCancel: _zeroLiftActive ? _onZeroLiftEnd : null,
          child: SizedBox(
            height: height,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (t > 0.02)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _SkyFissionFieldPainter(
                          layout: layout,
                          poses: poses,
                          t: t,
                          reFusing: _reFusing,
                          nucleusIndex: _nucleusIndex,
                          accent: accent,
                        ),
                      ),
                    ),
                  ),
                if (showShards)
                  for (final idx in drawOrder)
                    _buildShard(
                      spec: layout.shards[idx],
                      pose: poses[idx],
                      option: options[idx],
                      isSelected: idx == selectedIdx,
                      isHovered: idx == _hoveredIndex,
                      palette: palette,
                      accent: accent,
                    ),
                if (showMother)
                  _buildMotherIsland(
                    layout: layout,
                    t: t,
                    palette: palette,
                    accent: accent,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMotherIsland({
    required SkyFissionLayout layout,
    required double t,
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    const splitT = SkyIslandTokens.fissionCleavageSplitT;
    final seamProgress = _reFusing ? 0.0 : (t / splitT).clamp(0.0, 1.0);
    final motherAlpha = _reFusing
        ? (1.0 - t / 0.08).clamp(0.0, 1.0)
        : (t <= splitT
              ? 1.0
              : (1.0 - (t - splitT) / 0.12).clamp(0.0, 1.0));
    final tensionScale = 1.0 + math.sin(seamProgress * math.pi * 0.5) * 0.028;

    return Positioned.fromRect(
      rect: layout.motherRect,
      child: Opacity(
        opacity: motherAlpha,
        child: IgnorePointer(
          ignoring: _fissioned && !_reFusing,
          child: Transform.scale(
            scale: tensionScale,
            child: Semantics(
              button: true,
              label: '${widget.label}: ${widget.selected}',
              hint: 'Tap or drag to choose from ${widget.options.length} options',
              child: GestureDetector(
                key: const ValueKey<String>('sky-fission-mother-hub'),
                behavior: HitTestBehavior.opaque,
                onTap: _triggerFission,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    SkyIslandSurface(
                      sizeClass: SkyIslandSizeClass.hero,
                      accentColor: accent,
                      altitude: seamProgress > 0.01
                          ? SkyIslandAltitude.ephemeralFocus
                          : SkyIslandAltitude.anchoredChrome,
                      rimStrength: lerpDouble(
                        SkyIslandTokens.rimStrengthResting,
                        SkyIslandTokens.rimStrengthArmed,
                        seamProgress,
                      )!,
                      rimWidth: lerpDouble(
                        SkyIslandTokens.rimWidthDefault,
                        SkyIslandTokens.rimWidthArmed,
                        seamProgress,
                      )!,
                      skylightTint: SkyIslandTokens.skylightTintHero,
                      glowStrength:
                          seamProgress * SkyIslandTokens.glowStrengthActive,
                      opacity: SkyIslandTokens.surfaceOpacityHero,
                      padding: SkyIslandTokens.heroPadding,
                      child: Row(
                        children: [
                          Container(
                            width: SkyIslandTokens.statusDotMd,
                            height: SkyIslandTokens.statusDotMd,
                            decoration: BoxDecoration(
                              color: accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: SkyIslandTokens.spaceSm),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${widget.label} · ${widget.options.length}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SkyIslandTokens.monoStyle(
                                    palette.inkMuted,
                                    size: SkyIslandTokens.textMicro,
                                    weight: FontWeight.w600,
                                    letterSpacing:
                                        SkyIslandTokens.letterSpacingKicker,
                                  ),
                                ),
                                Text(
                                  widget.selected,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SkyIslandTokens.monoStyle(
                                    palette.inkPrimary,
                                    size: SkyIslandTokens.textBody,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.grain_rounded,
                            size: SkyIslandTokens.iconSizeMd,
                            color: accent.withValues(
                              alpha: SkyIslandTokens.alphaActiveLabel,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (seamProgress > 0.01)
                      IgnorePointer(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(
                            SkyIslandTokens.radiusHero,
                          ),
                          child: CustomPaint(
                            painter: _SkyCrystalCleavagePainter(
                              motherRect: layout.motherRect,
                              seams: layout.seams,
                              progress: seamProgress,
                              accent: accent,
                              highlight: palette.crestHighlight,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildShard({
    required SkyFissionShardSpec spec,
    required SkyFissionShardPose pose,
    required String option,
    required bool isSelected,
    required bool isHovered,
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    final highlighted = isHovered || pose.isNucleus || isSelected;
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, SkyIslandTokens.fissionPerspective)
      ..rotateX(pose.tiltX)
      ..rotateY(pose.tiltY)
      ..rotateZ(pose.bankZ)
      ..scaleByDouble(pose.scaleX, pose.scaleY, 1.0, 1.0);

    const innerR = SkyIslandTokens.radiusShardCleaved;
    const outerR = SkyIslandTokens.radiusShardOuter;
    final radius = BorderRadius.only(
      topLeft: Radius.circular(
        spec.cleavedLeft || spec.cleavedTop ? innerR : outerR,
      ),
      topRight: Radius.circular(
        spec.cleavedRight || spec.cleavedTop ? innerR : outerR,
      ),
      bottomLeft: Radius.circular(
        spec.cleavedLeft || spec.cleavedBottom ? innerR : outerR,
      ),
      bottomRight: Radius.circular(
        spec.cleavedRight || spec.cleavedBottom ? innerR : outerR,
      ),
    );

    return Positioned.fromRect(
      rect: pose.rect,
      child: Opacity(
        opacity: pose.opacity,
        child: Transform(
          alignment: Alignment.center,
          transform: matrix,
          child: Semantics(
            button: true,
            selected: isSelected,
            label: option,
            child: GestureDetector(
              key: ValueKey<String>('sky-fission-shard-$option'),
              behavior: HitTestBehavior.opaque,
              onTap: _reFusing ? null : () => _commitShard(spec.index),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  SkyIslandSurface(
                    baseColor: highlighted
                        ? (Color.lerp(
                              palette.surfaceBase,
                              accent,
                              isHovered || pose.isNucleus ? 0.22 : 0.14,
                            ) ??
                            palette.surfaceBase)
                        : palette.surfaceBase,
                    accentColor: highlighted ? accent : palette.hairline,
                    altitude: isHovered || pose.isNucleus
                        ? SkyIslandAltitude.ephemeralFocus
                        : SkyIslandAltitude.anchoredChrome,
                    borderRadius: radius,
                    rimStrength: highlighted
                        ? (isHovered || pose.isNucleus
                              ? SkyIslandTokens.rimStrengthArmed
                              : SkyIslandTokens.rimStrengthActive)
                        : SkyIslandTokens.rimStrengthSubtle,
                    rimWidth: highlighted
                        ? SkyIslandTokens.rimWidthActive
                        : SkyIslandTokens.rimWidthSubtle,
                    skylightTint: highlighted
                        ? SkyIslandTokens.skylightTintHero
                        : SkyIslandTokens.skylightTintSubtle,
                    glowStrength: isHovered || pose.isNucleus
                        ? SkyIslandTokens.glowStrengthActive
                        : SkyIslandTokens.glowStrengthOff,
                    opacity: SkyIslandTokens.surfaceOpacityHero,
                    padding: const EdgeInsets.symmetric(
                      horizontal: SkyIslandTokens.spaceXs,
                    ),
                    child: Center(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (highlighted) ...[
                            Container(
                              width: SkyIslandTokens.statusDotSm,
                              height: SkyIslandTokens.statusDotSm,
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: SkyIslandTokens.spaceXxs),
                          ],
                          Flexible(
                            child: Text(
                              option,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SkyIslandTokens.monoStyle(
                                highlighted ? accent : palette.inkSecondary,
                                size: SkyIslandTokens.textLabel,
                                weight: highlighted
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (pose.cleaveGlow > 0.02)
                    IgnorePointer(
                      child: CustomPaint(
                        painter: _SkyCleavedEdgeGlowPainter(
                          spec: spec,
                          glow: pose.cleaveGlow,
                          accent: accent,
                          highlight: palette.crestHighlight,
                        ),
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

final class _SkyCrystalCleavagePainter extends CustomPainter {
  const _SkyCrystalCleavagePainter({
    required this.motherRect,
    required this.seams,
    required this.progress,
    required this.accent,
    required this.highlight,
  });

  final Rect motherRect;
  final List<SkyCrystalSeam> seams;
  final double progress;
  final Color accent;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Curves.easeOutQuad.transform(progress.clamp(0.0, 1.0));
    final corePaint = Paint()
      ..color = Color.lerp(accent, highlight, 0.55)!
          .withValues(alpha: SkyIslandTokens.alphaActiveLabel * p)
      ..style = PaintingStyle.stroke
      ..strokeWidth = SkyIslandTokens.strokeStandard
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.miter;
    final haloPaint = Paint()
      ..color = accent.withValues(alpha: SkyIslandTokens.alphaTetherRest * p)
      ..style = PaintingStyle.stroke
      ..strokeWidth = SkyIslandTokens.strokeHalo
      ..strokeCap = StrokeCap.round;

    for (final seam in seams) {
      if (seam.points.length < 2) continue;
      final localPts = seam.points
          .map((pt) => pt - motherRect.topLeft)
          .toList(growable: false);
      final path = _partialPolylineFromCenter(localPts, p);
      canvas.drawPath(path, haloPaint);
      canvas.drawPath(path, corePaint);
    }
  }

  Path _partialPolylineFromCenter(List<Offset> pts, double frac) {
    final segLens = <double>[];
    var total = 0.0;
    for (var i = 0; i < pts.length - 1; i++) {
      final d = (pts[i + 1] - pts[i]).distance;
      segLens.add(d);
      total += d;
    }
    if (total <= 1e-3) return Path();
    final halfSpan = total * 0.5 * frac;
    final startD = (total * 0.5 - halfSpan).clamp(0.0, total);
    final endD = (total * 0.5 + halfSpan).clamp(0.0, total);

    Offset sampleAt(double dist) {
      var acc = 0.0;
      for (var i = 0; i < segLens.length; i++) {
        final len = segLens[i];
        if (acc + len >= dist || i == segLens.length - 1) {
          final localT =
              len > 1e-4 ? ((dist - acc) / len).clamp(0.0, 1.0) : 0.0;
          return Offset.lerp(pts[i], pts[i + 1], localT)!;
        }
        acc += len;
      }
      return pts.last;
    }

    final path = Path();
    final pStart = sampleAt(startD);
    path.moveTo(pStart.dx, pStart.dy);
    var acc = 0.0;
    for (var i = 0; i < segLens.length; i++) {
      acc += segLens[i];
      if (acc > startD && acc < endD) {
        path.lineTo(pts[i + 1].dx, pts[i + 1].dy);
      }
    }
    final pEnd = sampleAt(endD);
    path.lineTo(pEnd.dx, pEnd.dy);
    return path;
  }

  @override
  bool shouldRepaint(covariant _SkyCrystalCleavagePainter old) =>
      (old.progress - progress).abs() > 0.005 || old.accent != accent;
}

final class _SkyCleavedEdgeGlowPainter extends CustomPainter {
  const _SkyCleavedEdgeGlowPainter({
    required this.spec,
    required this.glow,
    required this.accent,
    required this.highlight,
  });

  final SkyFissionShardSpec spec;
  final double glow;
  final Color accent;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Color.lerp(accent, highlight, 0.42)!
          .withValues(alpha: SkyIslandTokens.alphaSecondaryLabel * glow.clamp(0.0, 1.0))
      ..strokeWidth = SkyIslandTokens.rimWidthArmed
      ..strokeCap = StrokeCap.round;

    const inset = SkyIslandTokens.spaceXs;
    if (spec.cleavedLeft) {
      canvas.drawLine(
        const Offset(SkyIslandTokens.bevelCrestWidth, inset),
        Offset(SkyIslandTokens.bevelCrestWidth, size.height - inset),
        paint,
      );
    }
    if (spec.cleavedRight) {
      canvas.drawLine(
        Offset(size.width - SkyIslandTokens.bevelCrestWidth, inset),
        Offset(size.width - SkyIslandTokens.bevelCrestWidth, size.height - inset),
        paint,
      );
    }
    if (spec.cleavedTop) {
      canvas.drawLine(
        const Offset(inset, SkyIslandTokens.bevelCrestWidth),
        Offset(size.width - inset, SkyIslandTokens.bevelCrestWidth),
        paint,
      );
    }
    if (spec.cleavedBottom) {
      canvas.drawLine(
        Offset(inset, size.height - SkyIslandTokens.bevelCrestWidth),
        Offset(size.width - inset, size.height - SkyIslandTokens.bevelCrestWidth),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SkyCleavedEdgeGlowPainter old) =>
      (old.glow - glow).abs() > 0.01 || old.accent != accent;
}

final class _SkyFissionFieldPainter extends CustomPainter {
  const _SkyFissionFieldPainter({
    required this.layout,
    required this.poses,
    required this.t,
    required this.reFusing,
    required this.nucleusIndex,
    required this.accent,
  });

  final SkyFissionLayout layout;
  final List<SkyFissionShardPose> poses;
  final double t;
  final bool reFusing;
  final int nucleusIndex;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (!reFusing) {
      final burstT = ((t - SkyIslandTokens.fissionCleavageSplitT) / 0.48)
          .clamp(0.0, 1.0);
      final alpha = math.sin(burstT * math.pi) * SkyIslandTokens.alphaDimmedLabel;
      if (alpha <= 0.01) return;
      final paint = Paint()
        ..color = accent.withValues(alpha: alpha)
        ..strokeWidth = SkyIslandTokens.strokeHairline;
      for (final tether in layout.tethers) {
        if (tether.a >= poses.length || tether.b >= poses.length) continue;
        canvas.drawLine(
          poses[tether.a].rect.center,
          poses[tether.b].rect.center,
          paint,
        );
      }
      return;
    }

    final collapseP = (1.0 - t).clamp(0.0, 1.0);
    if (poses.isEmpty) return;
    final nucleusPose = poses[nucleusIndex.clamp(0, poses.length - 1)];
    final nCenter = nucleusPose.rect.center;

    final infallAlpha =
        math.sin(collapseP * math.pi) * SkyIslandTokens.alphaTetherRest;
    if (infallAlpha > 0.01) {
      final threadPaint = Paint()
        ..color = accent.withValues(alpha: infallAlpha)
        ..strokeWidth = SkyIslandTokens.strokeHairline;
      for (var i = 0; i < poses.length; i++) {
        if (i == nucleusIndex || poses[i].opacity < 0.05) continue;
        canvas.drawLine(poses[i].rect.center, nCenter, threadPaint);
      }
    }

    final ringP = ((collapseP - 0.18) / 0.72).clamp(0.0, 1.0);
    if (ringP > 0.01 && ringP < 0.99) {
      final radius = lerpDouble(
        SkyIslandTokens.spaceLg,
        SkyIslandTokens.heroCollapsedHeight,
        Curves.easeOutCubic.transform(ringP),
      )!;
      final ringAlpha = (1.0 - ringP) * SkyIslandTokens.alphaHairlineStrong;
      canvas.drawCircle(
        nCenter,
        radius,
        Paint()
          ..color = accent.withValues(alpha: ringAlpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = SkyIslandTokens.strokeStandard,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SkyFissionFieldPainter old) =>
      (old.t - t).abs() > 0.005 ||
      old.reFusing != reFusing ||
      old.nucleusIndex != nucleusIndex;
}
