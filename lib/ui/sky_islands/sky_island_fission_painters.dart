import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'sky_island_fission_solver.dart';
import 'sky_island_tokens.dart';

const double _kCleavedEdgeInset = 0.85;
const double _kShockwaveMaxRadius = 48.0;

/// Paints crystal cleavage fracture seams across the mother island prior to
/// shard separation.
final class SkyCrystalCleavagePainter extends CustomPainter {
  const SkyCrystalCleavagePainter({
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
      final full = Path();
      for (var i = 0; i < seam.points.length; i++) {
        final local = seam.points[i] - motherRect.topLeft;
        if (i == 0) {
          full.moveTo(local.dx, local.dy);
        } else {
          full.lineTo(local.dx, local.dy);
        }
      }
      for (final metric in full.computeMetrics()) {
        if (metric.length <= 1e-3) continue;
        final half = metric.length * 0.5 * p;
        final mid = metric.length * 0.5;
        final partial = metric.extractPath(
          (mid - half).clamp(0.0, metric.length),
          (mid + half).clamp(0.0, metric.length),
        );
        canvas.drawPath(partial, haloPaint);
        canvas.drawPath(partial, corePaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant SkyCrystalCleavagePainter old) =>
      (old.progress - progress).abs() > 0.005 || old.accent != accent;
}

/// Paints luminous freshly-cleaved edge highlights on separated crystal shards.
final class SkyCleavedEdgeGlowPainter extends CustomPainter {
  const SkyCleavedEdgeGlowPainter({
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
      ..color = Color.lerp(accent, highlight, 0.42)!.withValues(
        alpha: SkyIslandTokens.alphaSecondaryLabel * glow.clamp(0.0, 1.0),
      )
      ..strokeWidth = SkyIslandTokens.rimWidthArmed
      ..strokeCap = StrokeCap.round;

    const inset = SkyIslandTokens.spaceXs;
    const e = _kCleavedEdgeInset;
    final segments = <(bool, Offset, Offset)>[
      (spec.cleavedLeft, const Offset(e, inset), Offset(e, size.height - inset)),
      (
        spec.cleavedRight,
        Offset(size.width - e, inset),
        Offset(size.width - e, size.height - inset),
      ),
      (spec.cleavedTop, const Offset(inset, e), Offset(size.width - inset, e)),
      (
        spec.cleavedBottom,
        Offset(inset, size.height - e),
        Offset(size.width - inset, size.height - e),
      ),
    ];
    for (final (active, a, b) in segments) {
      if (active) canvas.drawLine(a, b, paint);
    }
  }

  @override
  bool shouldRepaint(covariant SkyCleavedEdgeGlowPainter old) =>
      (old.glow - glow).abs() > 0.01 || old.accent != accent;
}

/// Paints transient crystal tether lines during expansion and gravitational
/// nucleus collapse shockwaves during re-fusion.
final class SkyFissionFieldPainter extends CustomPainter {
  const SkyFissionFieldPainter({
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
      final burstT = ((t - SkyFissionGeometrySolver.cleavageSplitT) / 0.48)
          .clamp(0.0, 1.0);
      final alpha =
          math.sin(burstT * math.pi) * SkyIslandTokens.alphaDimmedLabel;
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
        _kShockwaveMaxRadius,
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
  bool shouldRepaint(covariant SkyFissionFieldPainter old) =>
      (old.t - t).abs() > 0.005 ||
      old.reFusing != reFusing ||
      old.nucleusIndex != nucleusIndex ||
      old.accent != accent;
}
