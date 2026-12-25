import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'sky_islands_engine.dart';
import 'sky_islands_models.dart';

/// Optional Impeller-accelerated gravitational lensing backdrop filter strictly
/// mounted when `fieldActivation > 0.01`. Unmounts [BackdropFilter] completely
/// at rest (`0` sampling overhead) and safely no-ops when shader filters are
/// unsupported (Skia / widget-test backends).
final class GravitationalLensBackdrop extends StatelessWidget {
  const GravitationalLensBackdrop({
    super.key,
    required this.program,
    required this.stageSize,
    required this.fieldActivation,
    required this.phaseSec,
    required this.accentColor,
    this.bottomDockHeight = 0.0,
    this.keyboardOpen = false,
  });

  final ui.FragmentProgram? program;
  final Size stageSize;
  final double fieldActivation;
  final double phaseSec;
  final Color accentColor;
  final double bottomDockHeight;
  final bool keyboardOpen;

  @override
  Widget build(BuildContext context) {
    final prog = program;
    if (prog == null ||
        !ui.ImageFilter.isShaderFilterSupported ||
        fieldActivation <= 0.01 ||
        stageSize.isEmpty) {
      return const SizedBox.shrink();
    }

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final singC = SkyIslandsPhysicsEngine.singularityCenter(
      stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final rHorizonNorm =
        SkyIslandsPhysicsEngine.horizonRadius(stageSize) / stageSize.width;
    final shader = prog.fragmentShader()
      ..setFloat(0, stageSize.width * dpr)
      ..setFloat(1, stageSize.height * dpr)
      ..setFloat(2, fieldActivation.clamp(0.0, 1.0))
      ..setFloat(3, singC.dx / stageSize.width)
      ..setFloat(4, singC.dy / stageSize.height)
      ..setFloat(5, rHorizonNorm)
      ..setFloat(6, phaseSec)
      ..setFloat(7, accentColor.r)
      ..setFloat(8, accentColor.g)
      ..setFloat(9, accentColor.b);

    return IgnorePointer(
      child: BackdropFilter(
        filter: ui.ImageFilter.shader(shader),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// Renders the **Indirect Bottom-Right 1/4 Gravitational Field** (`IgnorePointer`):
/// - At rest (`fieldActivation <= 0.005` & no waves): paints 0 px so reading
///   remains completely crisp and unobstructed.
/// - While a floating capsule approaches or gets swallowed / ejected:
///   warped spacetime curvature micro-grid, fine accretion dust filaments,
///   enormous-curvature-radius horizon photon rim, and sweeping wave ripples.
final class GravitationalFieldPainter extends CustomPainter {
  const GravitationalFieldPainter({
    required this.fieldActivation,
    required this.phaseSec,
    required this.waves,
    required this.captureBand,
    required this.warmAccent,
    required this.coolAccent,
    required this.isDark,
    this.bottomDockHeight = 0.0,
    this.keyboardOpen = false,
  });

  final double fieldActivation;
  final double phaseSec;
  final List<HorizonWaveRipple> waves;
  final double captureBand;
  final Color warmAccent;
  final Color coolAccent;
  final bool isDark;
  final double bottomDockHeight;
  final bool keyboardOpen;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final act = fieldActivation.clamp(0.0, 1.0);
    final anchorY = SkyIslandsPhysicsEngine.effectiveSingularityBottom(
      size,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final singC = SkyIslandsPhysicsEngine.singularityCenter(
      size,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final rHorizon = SkyIslandsPhysicsEngine.horizonRadius(size);

    if (act > 0.005) {
      final clipToAnchor = keyboardOpen && anchorY < size.height;
      if (clipToAnchor) {
        canvas.save();
        canvas.clipRect(Rect.fromLTRB(0, 0, size.width, anchorY));
      }
      _paintSpacetimeCurvatureGrid(canvas, size, anchorY, singC, rHorizon, act);
      _paintAccretionDustFilaments(canvas, size, singC, rHorizon, act);
      _paintGiantHorizonArc(canvas, size, singC, rHorizon, act);
      if (clipToAnchor) {
        canvas.restore();
      }
    }

    for (final wave in waves) {
      final t = wave.progress;
      final eased = 1.0 - math.pow(1.0 - t, 3.0);
      final radius =
          wave.startRadius + (wave.maxRadius - wave.startRadius) * eased;
      final alpha = (1.0 - t).clamp(0.0, 1.0);

      final ringPaint = Paint()
        ..color = wave.color.withValues(
          alpha: alpha * (wave.isHorizonWave ? 0.56 : 0.44),
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth =
            ((wave.isHorizonWave ? 1.8 : 1.3) * (1.0 - t * 0.55)).clamp(
              0.5,
              2.0,
            )
        ..isAntiAlias = true;
      canvas.drawCircle(wave.center, radius, ringPaint);
    }
  }

  void _paintSpacetimeCurvatureGrid(
    Canvas canvas,
    Size size,
    double anchorY,
    Offset singC,
    double rHorizon,
    double act,
  ) {
    final xStart = size.width * 0.46;
    final yStart = anchorY * 0.52;
    const steps = 10;
    final edgeHighlight = isDark
        ? const Color(0xFFE4DFD7)
        : const Color(0xFF3E352B);

    Offset warpPoint(Offset p) {
      final toC = singC - p;
      final dist = math.max(1.0, toC.distance);
      final proximity = ((rHorizon + 260.0 - dist) / 260.0).clamp(0.0, 1.0);
      final bend = proximity * proximity * 26.0 * act;
      return p + (toC / dist) * bend;
    }

    final gridPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..isAntiAlias = true;

    for (var row = 1; row <= 6; row++) {
      final yFrac = row / 6.0;
      final baseY = yStart + (anchorY - yStart) * yFrac;
      final rowFade = math.sin(yFrac * math.pi * 0.5);
      final path = Path();
      for (var i = 0; i <= steps; i++) {
        final xFrac = i / steps;
        final p = warpPoint(
          Offset(xStart + (size.width - xStart) * xFrac, baseY),
        );
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      gridPaint.shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: <Color>[
          Colors.transparent,
          warmAccent.withValues(alpha: 0.15 * act * rowFade),
          edgeHighlight.withValues(alpha: 0.22 * act * rowFade),
        ],
        stops: const <double>[0.0, 0.55, 1.0],
      ).createShader(Rect.fromLTRB(xStart, yStart, size.width, anchorY));
      canvas.drawPath(path, gridPaint);
    }

    for (var col = 1; col <= 5; col++) {
      final xFrac = col / 5.0;
      final baseX = xStart + (size.width - xStart) * xFrac;
      final colFade = math.sin(xFrac * math.pi * 0.5);
      final path = Path();
      for (var i = 0; i <= steps; i++) {
        final yFrac = i / steps;
        final p = warpPoint(
          Offset(baseX, yStart + (anchorY - yStart) * yFrac),
        );
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      gridPaint.shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          Colors.transparent,
          warmAccent.withValues(alpha: 0.15 * act * colFade),
          edgeHighlight.withValues(alpha: 0.22 * act * colFade),
        ],
        stops: const <double>[0.0, 0.55, 1.0],
      ).createShader(Rect.fromLTRB(xStart, yStart, size.width, anchorY));
      canvas.drawPath(path, gridPaint);
    }
  }

  void _paintAccretionDustFilaments(
    Canvas canvas,
    Size size,
    Offset singC,
    double rHorizon,
    double act,
  ) {
    for (var i = 0; i < 7; i++) {
      final frac = i / 6.0;
      final radius = rHorizon + 14.0 + frac * (captureBand + 72.0);
      final speed = 0.22 + (1.0 - frac) * 0.34;
      final baseAngle = math.pi + 0.10 + ((phaseSec * speed + i * 0.41) % 0.62);
      final sweep = 0.14 + (1.0 - frac) * 0.14;
      final alpha = (0.28 * (1.0 - frac * 0.68) * act).clamp(0.0, 0.35);

      final rect = Rect.fromCircle(center: singC, radius: radius);
      final dustPaint = Paint()
        ..color = Color.lerp(warmAccent, coolAccent, frac * 0.45)!
            .withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9 + (1.0 - frac) * 0.6
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;
      canvas.drawArc(rect, baseAngle, sweep, false, dustPaint);
    }
  }

  void _paintGiantHorizonArc(
    Canvas canvas,
    Size size,
    Offset singC,
    double rHorizon,
    double act,
  ) {
    final glowRadius = rHorizon + 48.0;
    final abyssCore = isDark
        ? const Color(0xFF030305)
        : const Color(0xFF1A1614);
    final veilPaint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          abyssCore.withValues(alpha: (isDark ? 0.72 : 0.42) * act),
          abyssCore.withValues(alpha: (isDark ? 0.28 : 0.16) * act),
          Colors.transparent,
        ],
        stops: const <double>[0.74, 0.88, 1.0],
      ).createShader(Rect.fromCircle(center: singC, radius: glowRadius));
    canvas.drawCircle(singC, glowRadius, veilPaint);

    final rCapture = rHorizon + captureBand;
    final captureArcPaint = Paint()
      ..color = warmAccent.withValues(alpha: 0.18 * act)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..isAntiAlias = true;
    canvas.drawArc(
      Rect.fromCircle(center: singC, radius: rCapture),
      math.pi * 0.96,
      math.pi * 0.58,
      false,
      captureArcPaint,
    );

    final horizonRect = Rect.fromCircle(center: singC, radius: rHorizon);
    final outerBloom = Paint()
      ..color = warmAccent.withValues(alpha: 0.22 * act)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.0
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5.0);
    canvas.drawArc(
      horizonRect,
      math.pi * 0.95,
      math.pi * 0.60,
      false,
      outerBloom,
    );

    final rimPaint = Paint()
      ..shader = SweepGradient(
        startAngle: math.pi * 0.95,
        endAngle: math.pi * 1.55,
        colors: <Color>[
          (isDark ? const Color(0xFFE4DFD7) : warmAccent).withValues(
            alpha: 0.35 * act,
          ),
          warmAccent.withValues(alpha: 0.90 * act),
          (isDark ? const Color(0xFFFFF2DC) : warmAccent).withValues(
            alpha: 0.96 * act,
          ),
          warmAccent.withValues(alpha: 0.82 * act),
          coolAccent.withValues(alpha: 0.40 * act),
        ],
      ).createShader(horizonRect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..isAntiAlias = true;
    canvas.drawArc(
      horizonRect,
      math.pi * 0.95,
      math.pi * 0.60,
      false,
      rimPaint,
    );
  }

  @override
  bool shouldRepaint(covariant GravitationalFieldPainter oldDelegate) =>
      (oldDelegate.fieldActivation - fieldActivation).abs() > 0.002 ||
      (fieldActivation > 0.005 &&
          (oldDelegate.phaseSec - phaseSec).abs() > 0.008) ||
      oldDelegate.waves.isNotEmpty ||
      waves.isNotEmpty ||
      oldDelegate.captureBand != captureBand ||
      oldDelegate.warmAccent != warmAccent ||
      oldDelegate.coolAccent != coolAccent ||
      oldDelegate.isDark != isDark ||
      oldDelegate.bottomDockHeight != bottomDockHeight ||
      oldDelegate.keyboardOpen != keyboardOpen;
}

/// Paints ephemeral `1px` magnetic alignment starlines, active Zip-Compress
/// rail previews, and lightweight physics micro-hints (`IgnorePointer`).
final class WorkspaceAffinityPainter extends CustomPainter {
  const WorkspaceAffinityPainter({
    required this.guides,
    required this.hints,
    required this.isDark,
    required this.cardSurface,
    this.liveGuides = const <AlignmentGuideLine>[],
    this.zipPreview,
  });

  final List<AlignmentGuideLine> guides;
  final List<AlignmentGuideLine> liveGuides;
  final List<FloatingPhysicsHint> hints;
  final bool isDark;
  final Color cardSurface;
  final ZipPreviewOverlay? zipPreview;

  void _paintGuide(Canvas canvas, AlignmentGuideLine guide, double alpha) {
    if (alpha <= 0.01) return;
    final linePaint = Paint()
      ..color = guide.color.withValues(alpha: 0.78 * alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..isAntiAlias = true;
    canvas.drawLine(guide.start, guide.end, linePaint);

    final dotPaint = Paint()
      ..color = (isDark ? const Color(0xFFFFF2DC) : guide.color).withValues(
        alpha: 0.88 * alpha,
      )
      ..style = PaintingStyle.fill;
    canvas.drawCircle(guide.start, 2.2, dotPaint);
    canvas.drawCircle(guide.end, 2.2, dotPaint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final badgeBg = cardSurface;

    for (final guide in liveGuides) {
      _paintGuide(canvas, guide, 0.92);
    }
    for (final guide in guides) {
      final alpha = (1.0 - guide.progress).clamp(0.0, 1.0);
      _paintGuide(canvas, guide, alpha);
    }

    final zip = zipPreview;
    if (zip != null) {
      final railPaint = Paint()
        ..color = zip.color.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..isAntiAlias = true;
      canvas.drawLine(zip.railStart, zip.railEnd, railPaint);
      final capPaint = Paint()
        ..color = (isDark ? const Color(0xFFFFF2DC) : zip.color).withValues(
          alpha: 0.92,
        );
      canvas.drawCircle(zip.railStart, 2.6, capPaint);
      canvas.drawCircle(zip.railEnd, 2.6, capPaint);

      final tp = TextPainter(
        text: TextSpan(
          text: '合拢 ×${zip.totalCards}',
          style: TextStyle(
            color: zip.color.withValues(alpha: 0.96),
            fontSize: 10.6,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: zip.badgePos,
          width: tp.width + 16.0,
          height: tp.height + 7.0,
        ),
        const Radius.circular(999.0),
      );
      canvas.drawRRect(rect, Paint()..color = badgeBg.withValues(alpha: 0.94));
      canvas.drawRRect(
        rect,
        Paint()
          ..color = zip.color.withValues(alpha: 0.62)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.95,
      );
      tp.paint(canvas, zip.badgePos - Offset(tp.width * 0.5, tp.height * 0.5));
    }

    for (final hint in hints) {
      final t = hint.progress;
      final fadeIn = (t / 0.14).clamp(0.0, 1.0);
      final fadeOut = ((1.0 - t) / 0.38).clamp(0.0, 1.0);
      final alpha = (fadeIn * fadeOut).clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;

      final pos = hint.position - Offset(0.0, 18.0 * t);
      final tp = TextPainter(
        text: TextSpan(
          text: hint.label,
          style: TextStyle(
            color: hint.color.withValues(alpha: 0.96 * alpha),
            fontSize: 10.6,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pillRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: pos,
          width: tp.width + 14.0,
          height: tp.height + 7.0,
        ),
        const Radius.circular(999.0),
      );
      canvas.drawRRect(
        pillRect,
        Paint()..color = badgeBg.withValues(alpha: 0.92 * alpha),
      );
      canvas.drawRRect(
        pillRect,
        Paint()
          ..color = hint.color.withValues(alpha: 0.56 * alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9,
      );
      tp.paint(canvas, pos - Offset(tp.width * 0.5, tp.height * 0.5));
    }
  }

  @override
  bool shouldRepaint(covariant WorkspaceAffinityPainter oldDelegate) =>
      oldDelegate.guides.isNotEmpty ||
      guides.isNotEmpty ||
      oldDelegate.liveGuides.isNotEmpty ||
      liveGuides.isNotEmpty ||
      oldDelegate.hints.isNotEmpty ||
      hints.isNotEmpty ||
      oldDelegate.zipPreview != null ||
      zipPreview != null ||
      oldDelegate.isDark != isDark ||
      oldDelegate.cardSurface != cardSurface;
}
