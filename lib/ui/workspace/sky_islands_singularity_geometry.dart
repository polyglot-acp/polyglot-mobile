import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'sky_islands_models.dart';

/// Pure spatial geometry helpers for the Off-Screen Giant Singularity,
/// keyboard-adaptive event horizon elevation, and White-Hole Jet auto-matrix.
final class SkyIslandsSingularityGeometry {
  const SkyIslandsSingularityGeometry._();

  /// Effective vertical bottom anchor of the singularity field.
  ///
  /// At rest (`keyboardOpen == false`), the horizon hugs the full viewport
  /// bottom edge (`stageSize.height`). When the soft keyboard opens
  /// (`keyboardOpen == true`), the field lifts cleanly above the composer dock
  /// so the bottom-right 1/4 gravity arc stays unobstructed and easy to reach.
  static double effectiveBottom(
    Size stageSize, {
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) {
    if (!keyboardOpen || bottomDockHeight <= 0.0) {
      return stageSize.height;
    }
    return (stageSize.height - bottomDockHeight)
        .clamp(stageSize.height * 0.45, stageSize.height)
        .toDouble();
  }

  /// Off-screen giant singularity center `C` placed far outside the bottom-right
  /// corner (`(1.30*W, effectiveBottom + 0.32*W)`).
  static Offset singularityCenter(
    Size stageSize, {
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) {
    final anchorY = effectiveBottom(
      stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    return Offset(
      stageSize.width * 1.30,
      anchorY + stageSize.width * 0.32,
    );
  }

  /// Giant event horizon radius `R_horizon = 0.46 * W` so only an enormous
  /// low-curvature horizon micro-arc ever grazes the outermost bottom-right edge.
  static double horizonRadius(Size stageSize) => stageSize.width * 0.46;

  /// Inner capture band radius around off-screen center `C`.
  static double captureRadius(Size stageSize, SkyPhysicsTuning tuning) =>
      horizonRadius(stageSize) + tuning.captureBand;

  /// Outer gravitational field influence radius around off-screen center `C`.
  static double fieldRadius(Size stageSize, SkyPhysicsTuning tuning) =>
      horizonRadius(stageSize) +
      math.max(tuning.fieldReach, tuning.captureBand + 60.0);

  static double _smoothstep(double edge0, double edge1, double x) {
    final t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  /// Evaluates the indirect bottom-right 1/4 quadrant gravitational & tidal
  /// field at arbitrary stage coordinate [position].
  static TidalFieldSample evaluateFieldAt({
    required Offset position,
    required Size stageSize,
    required SkyPhysicsTuning tuning,
    required double effectiveMass,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
    double gravitySofteningEps = 120.0,
  }) {
    if (stageSize.isEmpty) return TidalFieldSample.zero;

    final anchorY = effectiveBottom(
      stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final c = singularityCenter(
      stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final toC = c - position;
    final r = toC.distance;
    if (r < 0.001) return TidalFieldSample.zero;

    final rHorizon = horizonRadius(stageSize);
    final rCapture = captureRadius(stageSize, tuning);
    final rField = fieldRadius(stageSize, tuning);

    final qx = _smoothstep(
      stageSize.width * 0.42,
      stageSize.width * 0.60,
      position.dx,
    );
    final qy = _smoothstep(
      anchorY * 0.48,
      anchorY * 0.64,
      position.dy,
    );
    final quadMask = qx * qy;
    if (quadMask <= 0.0005 || r >= rField) {
      return TidalFieldSample(
        acceleration: Offset.zero,
        quadrantMask: quadMask,
        tidalStrength: 0.0,
        radialAngle: math.atan2(toC.dy, toC.dx),
        distanceToSingularity: r,
        inCaptureBand: false,
      );
    }

    final rHat = toC / r;
    final gConst = tuning.gravityStrength * 100000.0;
    final denom = r * r + gravitySofteningEps * gravitySofteningEps;
    final radialProximity =
        ((rField - r) / math.max(1.0, rField - rHorizon)).clamp(0.0, 1.0);
    final accelMag =
        quadMask *
        (0.35 + 0.65 * radialProximity) *
        gConst *
        effectiveMass /
        denom;

    final tidalNorm =
        ((rField - r) / math.max(1.0, rField - rCapture)).clamp(0.0, 1.35);
    final tidalStrength = (quadMask * math.pow(tidalNorm, 1.25)).toDouble();

    return TidalFieldSample(
      acceleration: rHat * accelMag,
      quadrantMask: quadMask,
      tidalStrength: tidalStrength,
      radialAngle: math.atan2(toC.dy, toC.dx),
      distanceToSingularity: r,
      inCaptureBand: r <= rCapture && quadMask > 0.25,
    );
  }

  /// Determines whether releasing a dragged capsule should capture it into the
  /// off-screen Black Hole (or let it slingshot / glide freely).
  static bool shouldCaptureOnRelease({
    required Offset position,
    required Offset releaseVelocity,
    required Size stageSize,
    required SkyPhysicsTuning tuning,
    required double effectiveMass,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) {
    final sample = evaluateFieldAt(
      position: position,
      stageSize: stageSize,
      tuning: tuning,
      effectiveMass: effectiveMass,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final vRadial = radialSpeedTowardSingularity(
      position: position,
      velocity: releaseVelocity,
      stageSize: stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    if (sample.inCaptureBand && vRadial > -220.0) {
      return true;
    }
    if (sample.quadrantMask > 0.45 &&
        sample.tidalStrength > 0.58 &&
        vRadial >= 580.0) {
      return true;
    }
    return false;
  }

  /// Determines whether a free-gliding capsule crossing the bottom-right
  /// quadrant locks into capture vs completes a Gravitational Slingshot escape.
  static bool shouldCaptureInFlight({
    required SkyIslandBody island,
    required TidalFieldSample sample,
    required Size stageSize,
    required double captureRadialSpeed,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) {
    if (island.gravityImmunitySec > 0.0) return false;
    if (!sample.inCaptureBand) return false;
    final vRadial = radialSpeedTowardSingularity(
      position: island.position,
      velocity: island.velocity,
      stageSize: stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    if (vRadial >= captureRadialSpeed) {
      return true;
    }
    final brink = horizonRadius(stageSize) + 64.0;
    return sample.distanceToSingularity <= brink && vRadial > 45.0;
  }

  /// Evaluates whether releasing [island] should immediately return it via the
  /// top or left viewport edge.
  static Offset? resolveEdgeRecallOnRelease({
    required SkyIslandBody island,
    required Offset releaseVelocity,
    required Size stageSize,
    required Rect bounds,
  }) {
    if (stageSize.isEmpty) return null;
    final vx = releaseVelocity.dx;
    final vy = releaseVelocity.dy;

    final pushedPastTop = island.position.dy <= bounds.top - 18.0 && vy <= 120.0;
    final flickAtTop =
        island.position.dy <= bounds.top + 20.0 &&
        vy < -1050.0 &&
        vy.abs() > vx.abs() * 1.15;
    if (pushedPastTop || flickAtTop) {
      final exitX = (island.position.dx + vx * 0.06).clamp(
        40.0,
        stageSize.width - 40.0,
      );
      return Offset(exitX.toDouble(), -84.0);
    }

    final pushedPastLeft =
        island.position.dx <= bounds.left - 30.0 && vx <= 120.0;
    final flickAtLeft =
        island.position.dx <= bounds.left + 16.0 &&
        vx < -1150.0 &&
        vx.abs() > vy.abs() * 1.15;
    if (pushedPastLeft || flickAtLeft) {
      final exitY = (island.position.dy + vy * 0.06).clamp(
        40.0,
        stageSize.height - 40.0,
      );
      return Offset(-84.0, exitY.toDouble());
    }
    return null;
  }

  /// Radial speed component (dp/s) directed toward off-screen singularity `C`.
  static double radialSpeedTowardSingularity({
    required Offset position,
    required Offset velocity,
    required Size stageSize,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) {
    final toC =
        singularityCenter(
          stageSize,
          bottomDockHeight: bottomDockHeight,
          keyboardOpen: keyboardOpen,
        ) -
        position;
    final dist = toC.distance;
    if (dist < 0.001) return 0.0;
    return (velocity.dx * toC.dx + velocity.dy * toC.dy) / dist;
  }

  /// Computes the bottom-right horizon launch origin & diagonal up-left
  /// velocity vector for a White-Hole Jet ejection that auto-arranges ejected
  /// cards into a neat vertical list first (Column 0, exact `8dp` gaps),
  /// then wraps cleanly into a symmetric multi-column matrix using the
  /// responsive capsule width — strictly outside the gravity quadrant and
  /// above the active composer dock.
  static WhiteHoleJetLaunch computeWhiteHoleJetLaunch({
    required Size stageSize,
    required EdgeInsets safePadding,
    double? bottomDockHeight,
    bool keyboardOpen = false,
    int burstIndex = 0,
    List<Offset> occupiedPositions = const <Offset>[],
  }) {
    final anchorY = effectiveBottom(
      stageSize,
      bottomDockHeight: bottomDockHeight ?? 0.0,
      keyboardOpen: keyboardOpen,
    );
    final originY = keyboardOpen
        ? math.max(72.0, anchorY - 24.0)
        : math.max(72.0, stageSize.height - safePadding.bottom - 52.0);
    final origin = Offset(stageSize.width - 10.0, originY);

    final cardW = SkyIslandBody.compactWidthForViewport(stageSize.width);
    const cardH = SkyIslandBody.compactHeight;
    const gap = 8.0;
    final pitchX = cardW + gap;
    const pitchY = cardH + gap;
    final halfW = cardW * 0.5;
    const halfH = cardH * 0.5;

    final colCount = math.max(
      2,
      ((stageSize.width - 8.0 + gap) / pitchX).floor(),
    );
    final totalColsW = colCount * cardW + (colCount - 1) * gap;
    final sideMargin = math.max(4.0, (stageSize.width - totalColsW) * 0.5);
    final minX = halfW + 4.0;
    final maxX = math.max(minX, stageSize.width - halfW - 4.0);
    final col0X = (sideMargin + halfW)
        .clamp(minX, math.min(maxX, stageSize.width * 0.40))
        .toDouble();

    final topY = safePadding.top + 68.0 + halfH + 10.0;
    final dockFloorY = bottomDockHeight != null
        ? stageSize.height - bottomDockHeight - 10.0 - halfH
        : stageSize.height - safePadding.bottom - 94.0 - halfH;
    final safeUpperBottomY = math.min(
      dockFloorY,
      math.max(topY + pitchY * 2.0, stageSize.height * 0.42),
    );
    final rowsPerCol =
        (((safeUpperBottomY - topY) / pitchY).floor() + 1).clamp(2, 6);

    final slots = <Offset>[];
    for (var col = 0; col < colCount; col++) {
      final colX = (col0X + col * pitchX).clamp(minX, maxX).toDouble();
      for (var row = 0; row < rowsPerCol; row++) {
        slots.add(Offset(colX, topY + row * pitchY));
      }
    }
    final lowerLimitY = math.max(topY + rowsPerCol * pitchY, dockFloorY);
    for (var y = topY + rowsPerCol * pitchY; y <= lowerLimitY; y += pitchY) {
      slots.add(Offset(col0X, y));
    }

    Offset? chosen;
    if (occupiedPositions.isNotEmpty) {
      for (final slot in slots) {
        final taken = occupiedPositions.any(
          (occ) =>
              (occ.dx - slot.dx).abs() < cardW * 0.46 &&
              (occ.dy - slot.dy).abs() < cardH * 0.72,
        );
        if (!taken) {
          chosen = slot;
          break;
        }
      }
    }
    final target = chosen ?? slots[burstIndex % slots.length];
    final displacement = target - origin;
    const launchDragGain = 3.31;
    final velocity = Offset(
      displacement.dx * launchDragGain,
      displacement.dy * launchDragGain,
    );
    return WhiteHoleJetLaunch(
      origin: origin,
      target: target,
      velocity: velocity,
      angleRad: math.atan2(velocity.dy, velocity.dx),
    );
  }
}
