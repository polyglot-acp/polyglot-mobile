import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_islands_docking.dart';
import 'sky_islands_interactions.dart';
import 'sky_islands_models.dart';
import 'sky_islands_singularity_geometry.dart';

export 'sky_islands_models.dart' show WhiteHoleJetLaunch;
export 'sky_islands_singularity_geometry.dart'
    show SkyIslandsSingularityGeometry, SkyIslandsUpperHalfGrid;

/// Callback emitting a gravitational wave or local peel ripple.
typedef HorizonWaveEmitter = void Function(
  Offset center,
  Color color, {
  double startRadius,
  double maxRadius,
  double durationSec,
  bool isHorizonWave,
});

/// Callback fired when a floating capsule crosses the in-flight capture
/// threshold and locks onto an inward spiral into the off-screen singularity.
typedef InFlightCaptureHandler = void Function(SkyIslandBody island);

/// Callback fired when a free-gliding capsule physically reaches the top or
/// left viewport boundary with high breakthrough velocity to return to slot.
typedef EdgeFlingRecallHandler = void Function(
  SkyIslandBody island,
  Offset exitTarget,
);

/// 4-substep semi-implicit Euler 2D orbital and spring physics solver for the
/// Sky Islands spatial workspace (Off-Screen Giant Singularity, White-Hole Jet,
/// Magnetic List Docking, Zip-Compress & Accordion Expand).
final class SkyIslandsPhysicsEngine {
  SkyIslandsPhysicsEngine({
    required this.singularity,
    required this.islands,
    required this.waves,
    required this.warmAccent,
    required this.onEmitWave,
    List<AlignmentGuideLine>? guides,
    List<FloatingPhysicsHint>? hints,
    this.onInFlightCapture,
    this.onEdgeFlingRecall,
    FusionCompleteHandler? onFused,
    FusionBlockedHandler? onFusionBlocked,
    this.hapticsEnabled = true,
  }) : guides = guides ?? <AlignmentGuideLine>[],
       hints = hints ?? <FloatingPhysicsHint>[] {
    interactions = SkyIslandsInteractionSolver(
      islands: islands,
      guides: this.guides,
      hints: this.hints,
      warmAccent: warmAccent,
      onEmitWave: onEmitWave,
      onFused: onFused,
      onFusionBlocked: onFusionBlocked,
      hapticsEnabled: hapticsEnabled,
    );
    docking = SkyIslandsDockingSolver(
      islands: islands,
      guides: this.guides,
      hints: this.hints,
      warmAccent: warmAccent,
      onEmitWave: onEmitWave,
      hapticsEnabled: hapticsEnabled,
    );
  }

  static const int _kSubsteps = 4;
  static const double _kGravitySofteningEps = 120.0;
  static const double _kInFlightCaptureRadialSpeed = 340.0;
  static const double _kTopBreakthroughSpeed = 900.0;
  static const double _kLeftBreakthroughSpeed = 950.0;
  static const double _kDryFrictionDecel = 220.0;
  static const double _kRestSleepSpeed = 6.0;

  final SingularityStageState singularity;
  final List<SkyIslandBody> islands;
  final List<HorizonWaveRipple> waves;
  final List<AlignmentGuideLine> guides;
  final List<FloatingPhysicsHint> hints;
  Color warmAccent;
  final HorizonWaveEmitter onEmitWave;
  final InFlightCaptureHandler? onInFlightCapture;
  final EdgeFlingRecallHandler? onEdgeFlingRecall;
  final bool hapticsEnabled;
  late final SkyIslandsInteractionSolver interactions;
  late final SkyIslandsDockingSolver docking;

  List<AlignmentGuideLine> get liveDragGuides => docking.liveDragGuides;
  ZipPreviewOverlay? get activeZipPreview => docking.activeZipPreview;

  double _simClockSec = 0.0;
  double _lastIslandBounceHapticTime = -10.0;
  double _lastProximityHapticTime = -10.0;
  bool _wasInCaptureBand = false;

  void setWarmAccent(Color color) {
    warmAccent = color;
    interactions.warmAccent = color;
    docking.warmAccent = color;
  }

  bool isExpandManaged(String id) => interactions.isExpandManaged(id);

  /// Returns `true` when all islands, waves, guides, hints, and singularity
  /// springs are fully at rest so the host can suspend its frame Ticker.
  bool get isPhysicallyIdle {
    if (!singularity.isPhysicallyIdle) return false;
    if (waves.isNotEmpty || guides.isNotEmpty || hints.isNotEmpty) return false;
    if (docking.isZipActive || docking.activeZipPreview != null) return false;
    if (docking.liveDragGuides.isNotEmpty) return false;
    if (docking.hasActiveAlignmentMotion) return false;
    for (final island in islands) {
      if (!island.isPhysicallyAtRest) return false;
    }
    return true;
  }

  static double effectiveSingularityBottom(
    Size stageSize, {
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) => SkyIslandsSingularityGeometry.effectiveBottom(
    stageSize,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
  );

  /// Off-screen giant singularity center `C` placed far outside the bottom-right
  /// viewport corner (`(1.30*W, effectiveBottom + 0.32*W)`).
  static Offset singularityCenter(
    Size stageSize, {
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) => SkyIslandsSingularityGeometry.singularityCenter(
    stageSize,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
  );

  /// Giant event horizon radius `R_horizon = 0.46 * W`.
  static double horizonRadius(Size stageSize) =>
      SkyIslandsSingularityGeometry.horizonRadius(stageSize);

  /// Inner capture band radius around off-screen center `C`.
  static double captureRadius(Size stageSize, SkyPhysicsTuning tuning) =>
      SkyIslandsSingularityGeometry.captureRadius(stageSize, tuning);

  /// Outer gravitational field influence radius around off-screen center `C`.
  static double fieldRadius(Size stageSize, SkyPhysicsTuning tuning) =>
      SkyIslandsSingularityGeometry.fieldRadius(stageSize, tuning);

  /// Evaluates the indirect bottom-right 1/4 quadrant gravitational & tidal
  /// field at arbitrary stage coordinate [position].
  TidalFieldSample evaluateFieldAt({
    required Offset position,
    required Size stageSize,
    required SkyPhysicsTuning tuning,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) => SkyIslandsSingularityGeometry.evaluateFieldAt(
    position: position,
    stageSize: stageSize,
    tuning: tuning,
    effectiveMass: singularity.effectiveMass,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
    gravitySofteningEps: _kGravitySofteningEps,
  );

  /// Radial speed component (dp/s) directed toward off-screen singularity `C`.
  static double radialSpeedTowardSingularity({
    required Offset position,
    required Offset velocity,
    required Size stageSize,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) => SkyIslandsSingularityGeometry.radialSpeedTowardSingularity(
    position: position,
    velocity: velocity,
    stageSize: stageSize,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
  );

  /// Determines whether releasing a dragged capsule should capture it into the
  /// off-screen Black Hole (or let it slingshot / glide freely).
  bool shouldCaptureOnRelease({
    required Offset position,
    required Offset releaseVelocity,
    required Size stageSize,
    required SkyPhysicsTuning tuning,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) => SkyIslandsSingularityGeometry.shouldCaptureOnRelease(
    position: position,
    releaseVelocity: releaseVelocity,
    stageSize: stageSize,
    tuning: tuning,
    effectiveMass: singularity.effectiveMass,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
  );

  /// Evaluates whether releasing [island] should immediately return it via the
  /// top or left viewport edge.
  Offset? resolveEdgeRecallOnRelease({
    required SkyIslandBody island,
    required Offset releaseVelocity,
    required Size stageSize,
    required EdgeInsets safePadding,
    double? bottomDockHeight,
  }) => SkyIslandsSingularityGeometry.resolveEdgeRecallOnRelease(
    island: island,
    releaseVelocity: releaseVelocity,
    stageSize: stageSize,
    bounds: islandBoundsFor(
      island,
      stageSize,
      safePadding,
      bottomDockHeight: bottomDockHeight,
    ),
  );

  /// Determines whether a free-gliding capsule crossing the bottom-right
  /// quadrant locks into capture vs completes a Gravitational Slingshot escape.
  bool shouldCaptureInFlight({
    required SkyIslandBody island,
    required TidalFieldSample sample,
    required Size stageSize,
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) => SkyIslandsSingularityGeometry.shouldCaptureInFlight(
    island: island,
    sample: sample,
    stageSize: stageSize,
    captureRadialSpeed: _kInFlightCaptureRadialSpeed,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
  );

  /// Computes the bottom-right horizon launch origin & diagonal up-left
  /// velocity vector for a White-Hole Jet ejection.
  static WhiteHoleJetLaunch computeWhiteHoleJetLaunch({
    required Size stageSize,
    required EdgeInsets safePadding,
    double? bottomDockHeight,
    bool keyboardOpen = false,
    int burstIndex = 0,
    List<Offset> occupiedPositions = const <Offset>[],
  }) => SkyIslandsSingularityGeometry.computeWhiteHoleJetLaunch(
    stageSize: stageSize,
    safePadding: safePadding,
    bottomDockHeight: bottomDockHeight,
    keyboardOpen: keyboardOpen,
    burstIndex: burstIndex,
    occupiedPositions: occupiedPositions,
  );

  Rect islandBoundsFor(
    SkyIslandBody island,
    Size stageSize,
    EdgeInsets safePadding, {
    double topInset = 68.0,
    double bottomInset = 76.0,
    double? bottomDockHeight,
  }) {
    final sz = island.currentSize;
    final halfW = sz.width * 0.5 + 4.0;
    const pillHalfH = SkyIslandBody.compactHeight * 0.5;
    final topExtent = pillHalfH + 8.0;
    final cardBottomHalf =
        island.isExpanded ? sz.height - pillHalfH : pillHalfH;
    final left = math.min(halfW, stageSize.width * 0.45);
    final right = math.max(left + 12.0, stageSize.width - halfW);
    final top = safePadding.top + topInset + topExtent;
    final rawBottom = bottomDockHeight != null
        ? stageSize.height - bottomDockHeight - 10.0 - cardBottomHalf
        : stageSize.height -
              safePadding.bottom -
              bottomInset -
              (cardBottomHalf + 8.0);
    final bottom = math.max(top + 12.0, rawBottom);
    return Rect.fromLTRB(left, top, right, bottom);
  }

  void beginIslandDrag(SkyIslandBody leader) {
    interactions.onIslandGrabbed(leader);
    docking.beginDrag(leader);
  }

  void toggleExpandedIsland(
    SkyIslandBody target, {
    required Size stageSize,
    required EdgeInsets safePadding,
    double? bottomDockHeight,
  }) {
    cancelActiveZip();
    interactions.toggleExpandedIsland(
      target,
      stageSize: stageSize,
      safePadding: safePadding,
      boundsFor: (b) => islandBoundsFor(
        b,
        stageSize,
        safePadding,
        bottomDockHeight: bottomDockHeight,
      ),
    );
  }

  void refreshExpandedLayout({
    required Size stageSize,
    required EdgeInsets safePadding,
    double? bottomDockHeight,
  }) => interactions.refreshExpandedLayout(
    stageSize: stageSize,
    safePadding: safePadding,
    boundsFor: (b) => islandBoundsFor(
      b,
      stageSize,
      safePadding,
      bottomDockHeight: bottomDockHeight,
    ),
  );

  bool collapseAllExpanded({bool animateRestore = true}) =>
      interactions.collapseAllExpanded(animateRestore: animateRestore);

  SkyIslandBody? resolveDragReleaseZip(SkyIslandBody leader) =>
      docking.resolveDragReleaseZip(
        leader: leader,
        interactions: interactions,
      );

  void cancelActiveZip({bool restoreAnchors = true}) =>
      docking.cancelZip(restoreAnchors: restoreAnchors);

  void resetProximityState() {
    _wasInCaptureBand = false;
    interactions.resetDragOverlap();
  }

  FusionAttemptResult resolveDragReleaseFusion({
    required SkyIslandBody dragged,
    required Offset releaseVelocity,
  }) => interactions.resolveDragReleaseFusion(
    dragged: dragged,
    releaseVelocity: releaseVelocity,
  );

  SkyIslandBody? extractMemberFromGroup({
    required SkyIslandBody group,
    required String memberId,
    required int nextZOrder,
    double horizontalDirection = 0.0,
    Size? stageSize,
  }) => interactions.extractMemberFromGroup(
    group: group,
    memberId: memberId,
    nextZOrder: nextZOrder,
    horizontalDirection: horizontalDirection,
    stageSize: stageSize,
  );

  List<SkyIslandBody> scatterGroup({
    required SkyIslandBody group,
    required int Function() allocateZOrder,
    Size? stageSize,
    EdgeInsets safePadding = EdgeInsets.zero,
    double? bottomDockHeight,
  }) => interactions.scatterGroup(
    group: group,
    allocateZOrder: allocateZOrder,
    stageSize: stageSize,
    safePadding: safePadding,
    bottomDockHeight: bottomDockHeight,
  );

  void step({
    required double dt,
    required SkyPhysicsTuning tuning,
    required Size stageSize,
    required EdgeInsets safePadding,
    double? bottomDockHeight,
    bool keyboardOpen = false,
  }) {
    _simClockSec += dt;
    singularity.phaseSec += dt;

    if (!stageSize.isEmpty) {
      final responsiveW = SkyIslandBody.compactWidthForViewport(
        stageSize.width,
      );
      for (final island in islands) {
        island.compactWidth = responsiveW;
      }
    }

    if (singularity.holdFieldSec > 0.0) {
      singularity.holdFieldSec = math.max(0.0, singularity.holdFieldSec - dt);
    }

    interactions.stepTimers(dt);

    final subDt = dt / _kSubsteps;
    var maxActiveField = 0.0;
    for (var s = 0; s < _kSubsteps; s++) {
      final subPeak = _stepIslands(
        subDt,
        tuning,
        stageSize,
        safePadding,
        bottomDockHeight: bottomDockHeight,
        keyboardOpen: keyboardOpen,
      );
      if (subPeak > maxActiveField) maxActiveField = subPeak;
      docking.stepZipSweep(dt: subDt);
      if (!interactions.hasExpandedIsland) {
        interactions.stepPairwiseCollisions(
          dt: subDt,
          tuning: tuning,
          isZipManaged: (id) =>
              docking.isZipManagedNeighbor(id) || isExpandManaged(id),
        );
        docking.stepAlignmentAffinity(
          dt: subDt,
          tuning: tuning,
          simClockSec: _simClockSec,
          boundsFor: (b) => islandBoundsFor(
            b,
            stageSize,
            safePadding,
            bottomDockHeight: bottomDockHeight,
          ),
          isExternallyManaged: isExpandManaged,
        );
      } else {
        docking.clearActiveAlignmentMotion();
      }
      _stepSingularitySprings(subDt, tuning, maxActiveField);
    }

    interactions.stepDragOverlapPreheat(
      dt: dt,
      tuning: tuning,
      simClockSec: _simClockSec,
      zipActive: docking.isZipActive,
    );

    for (var i = waves.length - 1; i >= 0; i--) {
      waves[i].elapsedSec += dt;
      if (waves[i].isDone) {
        waves.removeAt(i);
      }
    }

    _updateDraggingHaptics(
      tuning,
      stageSize,
      bottomDockHeight: bottomDockHeight ?? 0.0,
      keyboardOpen: keyboardOpen,
    );
  }

  void _stepSingularitySprings(
    double dt,
    SkyPhysicsTuning tuning,
    double peakCapsuleField,
  ) {
    final hasInfall = islands.any(
      (i) => i.isAbsorbing && i.absorbingIntoHorizon,
    );
    final targetActivation = (hasInfall || singularity.holdFieldSec > 0.0)
        ? 1.0
        : peakCapsuleField.clamp(0.0, 1.0);

    final rate = targetActivation > singularity.fieldActivation ? 14.0 : 6.5;
    singularity.fieldActivation +=
        (targetActivation - singularity.fieldActivation) *
        math.min(1.0, dt * rate);
    if (targetActivation == 0.0 && singularity.fieldActivation < 0.004) {
      singularity.fieldActivation = 0.0;
    }

    final k = tuning.stiffness * 0.95;
    final c = tuning.damping * 0.90;
    final pulseAcc =
        -singularity.massPulse * k - singularity.massPulseVelocity * c;
    singularity.massPulseVelocity += pulseAcc * dt;
    singularity.massPulse =
        (singularity.massPulse + singularity.massPulseVelocity * dt).clamp(
          -0.18,
          0.32,
        );
    if (singularity.massPulse.abs() < 0.001 &&
        singularity.massPulseVelocity.abs() < 0.008) {
      singularity.massPulse = 0.0;
      singularity.massPulseVelocity = 0.0;
    }
  }

  double _stepIslands(
    double dt,
    SkyPhysicsTuning tuning,
    Size stageSize,
    EdgeInsets safePadding, {
    double? bottomDockHeight,
    bool keyboardOpen = false,
  }) {
    final k = tuning.stiffness;
    final c = tuning.damping;
    final completedAbsorptions = <SkyIslandBody>[];
    final edgeRecalls = <(SkyIslandBody, Offset)>[];
    final dockH = bottomDockHeight ?? 0.0;
    final anchorY = effectiveSingularityBottom(
      stageSize,
      bottomDockHeight: dockH,
      keyboardOpen: keyboardOpen,
    );
    final singCenter = singularityCenter(
      stageSize,
      bottomDockHeight: dockH,
      keyboardOpen: keyboardOpen,
    );
    final rHorizon = horizonRadius(stageSize);
    var peakField = 0.0;

    for (final island in islands) {
      if (island.gravityImmunitySec > 0.0) {
        island.gravityImmunitySec = math.max(
          0.0,
          island.gravityImmunitySec - dt,
        );
      }

      if (island.isAbsorbing && island.absorbDelaySec > 0.0) {
        island.absorbDelaySec = math.max(0.0, island.absorbDelaySec - dt);
        continue;
      }

      // Scale spring (`0 -> 1` on spawn, shrinks cleanly on recall/swallow).
      final targetScale = island.isAbsorbing
          ? (island.absorbingIntoHorizon ? 0.42 : 0.08)
          : 1.0;
      final scaleK = island.isAbsorbing ? k * 1.45 : k * 0.95;
      final scaleAcc =
          (targetScale - island.scale) * scaleK - island.scaleVelocity * c;
      island.scaleVelocity += scaleAcc * dt;
      island.scale = (island.scale + island.scaleVelocity * dt).clamp(
        0.04,
        1.16,
      );
      if (!island.isAbsorbing &&
          (island.scale - 1.0).abs() < 0.002 &&
          island.scaleVelocity.abs() < 0.015) {
        island.scale = 1.0;
        island.scaleVelocity = 0.0;
      }

      // 1. Inward accelerating spiral into the off-screen giant singularity.
      if (island.isAbsorbing && island.absorbingIntoHorizon) {
        peakField = 1.0;
        final toC = singCenter - island.position;
        final dist = math.max(1.0, toC.distance);
        final rHat = toC / dist;
        final tangent = Offset(-rHat.dy, rHat.dx);
        final spiralAcc = rHat * 4800.0 + tangent * 780.0;
        island.velocity += spiralAcc * dt;
        island.position += island.velocity * dt;
        island.tidalAngle = math.atan2(toC.dy, toC.dx);
        island.tidalStrength = math.min(1.4, island.tidalStrength + dt * 3.8);

        final exitedBezel =
            island.position.dx > stageSize.width + 44.0 ||
            island.position.dy > anchorY + 44.0 ||
            dist <= rHorizon * 0.92;
        if (exitedBezel) {
          completedAbsorptions.add(island);
        }
        continue;
      }

      // 2. Direct return animation back to original 1D timeline slot.
      if (island.isAbsorbing && island.absorbTarget != null) {
        final target = island.absorbTarget!;
        final toTarget = target - island.position;
        final acc = toTarget * (k * 1.85) - island.velocity * (c * 1.15);
        island.velocity += acc * dt;
        island.position += island.velocity * dt;
        island.tidalStrength *= math.exp(-12.0 * dt);
        if (toTarget.distance < 15.0 || island.scale < 0.16) {
          completedAbsorptions.add(island);
        }
        continue;
      }

      // 3. Evaluate indirect bottom-right quadrant gravitational field.
      // Only actively dragged or gliding capsules wake up visual lensing/tidal
      // deformation so settled capsules always rest at 0% GPU/CPU overhead.
      final field = island.gravityImmunitySec > 0.0
          ? TidalFieldSample.zero
          : evaluateFieldAt(
              position: island.position,
              stageSize: stageSize,
              tuning: tuning,
              bottomDockHeight: dockH,
              keyboardOpen: keyboardOpen,
            );
      final isMovingInField =
          island.isDragging || island.velocity.distance > 12.0;
      final targetTidal = isMovingInField ? field.tidalStrength : 0.0;
      island.tidalStrength +=
          (targetTidal - island.tidalStrength) * math.min(1.0, dt * 16.0);
      if (targetTidal == 0.0 && island.tidalStrength < 0.002) {
        island.tidalStrength = 0.0;
      }
      if (isMovingInField && field.tidalStrength > 0.005) {
        island.tidalAngle = field.radialAngle;
      }
      final capsuleFieldActivity = isMovingInField
          ? (field.quadrantMask * (0.28 + 0.72 * field.tidalStrength)).clamp(
              0.0,
              1.0,
            )
          : 0.0;
      if (capsuleFieldActivity > peakField) {
        peakField = capsuleFieldActivity;
      }

      // 4. Actively dragged by finger (zero-lift peel or capsule drag).
      if (island.isDragging) {
        final targetTilt = (island.velocity.dx / 2800.0).clamp(-0.08, 0.08);
        island.tilt += (targetTilt - island.tilt) * math.min(1.0, dt * 16.0);
        final holdDecay = math.exp(-16.0 * dt);
        island.velocity = Offset(
          island.velocity.dx * holdDecay,
          island.velocity.dy * holdDecay,
        );
        continue;
      }

      // 4a. Expanded inspection cards stay rock-steady with monotone bounds
      //     clamping (zero spring bounce, zero neighbor collisions, zero jitter).
      if (island.isExpanded) {
        island.velocity = Offset.zero;
        island.tilt *= math.exp(-18.0 * dt);
        if (island.tilt.abs() < 0.001) island.tilt = 0.0;
        island.tidalStrength *= math.exp(-14.0 * dt);
        if (island.tidalStrength < 0.002) island.tidalStrength = 0.0;
        final expBounds = islandBoundsFor(
          island,
          stageSize,
          safePadding,
          bottomDockHeight: bottomDockHeight,
        );
        final rawTarget = island.smoothTarget ?? island.position;
        final clamped = Offset(
          rawTarget.dx.clamp(expBounds.left, expBounds.right).toDouble(),
          rawTarget.dy.clamp(expBounds.top, expBounds.bottom).toDouble(),
        );
        final delta = clamped - island.position;
        if (island.smoothTarget != null || delta.distance >= 0.35) {
          island.smoothTarget = clamped;
        }
        if (delta.distance < 0.35) {
          island.position = clamped;
        } else {
          final lerpRate = 1.0 - math.exp(-18.0 * dt);
          island.position = Offset(
            island.position.dx + delta.dx * lerpRate,
            island.position.dy + delta.dy * lerpRate,
          );
        }
        continue;
      }

      // 4b. Neighbors currently accordion-tucked by an active Zip sweep.
      if (docking.isZipManagedNeighbor(island.id)) {
        continue;
      }

      // 4c. Monotone smooth glide used for Unzip-into-neat-list, Accordion
      //     Expand push-apart, and calm collapse restoration.
      if (island.smoothTarget != null) {
        final target = island.smoothTarget!;
        final delta = target - island.position;
        if (delta.distance < 0.45) {
          island.position = target;
          if (!isExpandManaged(island.id)) {
            island.smoothTarget = null;
          }
          island.velocity = Offset.zero;
        } else {
          final lerpRate = 1.0 - math.exp(-18.0 * dt);
          island.position = Offset(
            island.position.dx + delta.dx * lerpRate,
            island.position.dy + delta.dy * lerpRate,
          );
          island.velocity = Offset.zero;
        }
        island.tilt *= math.exp(-18.0 * dt);
        if (island.tilt.abs() < 0.001) island.tilt = 0.0;
        continue;
      }

      // 5. Free-gliding rigid body under softened inverse-square gravity +
      //    weighted matte-desk friction (viscous + Coulomb dry friction).
      final bounds = islandBoundsFor(
        island,
        stageSize,
        safePadding,
        bottomDockHeight: bottomDockHeight,
      );
      final outsideWall = island.position.dx < bounds.left ||
          island.position.dx > bounds.right ||
          island.position.dy < bounds.top ||
          island.position.dy > bounds.bottom;
      final applyGravity =
          field.inCaptureBand || island.velocity.distance > _kRestSleepSpeed;
      if (applyGravity) island.velocity += field.acceleration * dt;
      final dragCoeff = island.gravityImmunitySec > 0.0
          ? 3.10
          : (field.inCaptureBand ||
                  (field.tidalStrength > 0.12 &&
                      island.velocity.distance > 40.0))
              ? 1.85
              : tuning.surfaceFriction;
      final drag = math.exp(-dragCoeff * dt);
      var vx = island.velocity.dx * drag;
      var vy = island.velocity.dy * drag;

      // Skip Coulomb dry-friction sleep while penetrating a viewport boundary
      // so the wall spring always returns the capsule cleanly inside bounds.
      if (island.gravityImmunitySec <= 0.0 &&
          !field.inCaptureBand &&
          !outsideWall) {
        final sp = math.sqrt(vx * vx + vy * vy);
        if (sp > 0.0) {
          final nextSp = math.max(0.0, sp - _kDryFrictionDecel * dt);
          if (nextSp < _kRestSleepSpeed) {
            vx = 0.0;
            vy = 0.0;
          } else {
            final ratio = nextSp / sp;
            vx *= ratio;
            vy *= ratio;
          }
        }
      }
      island.velocity = Offset(vx, vy);
      island.position += island.velocity * dt;

      if (shouldCaptureInFlight(
        island: island,
        sample: field,
        stageSize: stageSize,
        bottomDockHeight: dockH,
        keyboardOpen: keyboardOpen,
      )) {
        if (onInFlightCapture != null) {
          onInFlightCapture!(island);
        } else {
          island
            ..isAbsorbing = true
            ..absorbingIntoHorizon = true;
        }
        continue;
      }

      final vRadial = radialSpeedTowardSingularity(
        position: island.position,
        velocity: island.velocity,
        stageSize: stageSize,
        bottomDockHeight: dockH,
        keyboardOpen: keyboardOpen,
      );
      final divingIntoThroat =
          island.gravityImmunitySec <= 0.0 &&
          field.quadrantMask > 0.35 &&
          vRadial >= _kInFlightCaptureRadialSpeed;
      final throatOpen = divingIntoThroat || island.gravityImmunitySec > 0.0;
      final wallC = island.velocity.distance < 180.0 ? c * 1.28 : c;
      var hitEdge = false;

      if (onEdgeFlingRecall != null && island.gravityImmunitySec <= 0.0) {
        final topBreakthrough =
            island.position.dy < bounds.top &&
            island.velocity.dy < -_kTopBreakthroughSpeed &&
            island.velocity.dy.abs() > island.velocity.dx.abs() * 1.10;
        if (topBreakthrough) {
          final exitX = island.position.dx.clamp(40.0, stageSize.width - 40.0);
          edgeRecalls.add((island, Offset(exitX.toDouble(), -84.0)));
          continue;
        }
        final leftBreakthrough =
            island.position.dx < bounds.left &&
            island.velocity.dx < -_kLeftBreakthroughSpeed &&
            island.velocity.dx.abs() > island.velocity.dy.abs() * 1.10;
        if (leftBreakthrough) {
          final exitY = island.position.dy.clamp(40.0, stageSize.height - 40.0);
          edgeRecalls.add((island, Offset(-84.0, exitY.toDouble())));
          continue;
        }
      }

      final (posX, wallVx, hitX) = _solveWallAxis(
        island.position.dx, island.velocity.dx, bounds.left, bounds.right,
        allowMaxOverflow: throatOpen, k: k, wallC: wallC, dt: dt,
      );
      final (posY, wallVy, hitY) = _solveWallAxis(
        island.position.dy, island.velocity.dy, bounds.top, bounds.bottom,
        allowMaxOverflow: throatOpen, k: k, wallC: wallC, dt: dt,
      );
      if (hitX || hitY) hitEdge = true;
      if (posX != island.position.dx || posY != island.position.dy) {
        island.position = Offset(posX, posY);
      }
      if (wallVx != island.velocity.dx || wallVy != island.velocity.dy) {
        island.velocity = Offset(wallVx, wallVy);
      }

      if (hitEdge &&
          hapticsEnabled &&
          (_simClockSec - _lastIslandBounceHapticTime) > 0.16) {
        _lastIslandBounceHapticTime = _simClockSec;
        unawaited(HapticFeedback.lightImpact());
      }

      final targetTilt = (island.velocity.dx / 3000.0).clamp(-0.07, 0.07);
      island.tilt += (targetTilt - island.tilt) * math.min(1.0, dt * 14.0);
      if (targetTilt == 0.0 && island.tilt.abs() < 0.001) {
        island.tilt = 0.0;
      }
    }

    for (final done in completedAbsorptions) {
      islands.remove(done);
      done.onAbsorbComplete?.call();
    }
    for (final recall in edgeRecalls) {
      if (!recall.$1.isAbsorbing && islands.contains(recall.$1)) {
        onEdgeFlingRecall?.call(recall.$1, recall.$2);
      }
    }

    return peakField;
  }

  static (double, double, bool) _solveWallAxis(
    double pos, double vel, double minBound, double maxBound, {
    required bool allowMaxOverflow, required double k,
    required double wallC, required double dt,
  }) {
    if (pos < minBound) {
      final pen = minBound - pos;
      if (pen < 0.25 && vel.abs() < 6.0) return (minBound, 0.0, false);
      return (pos, vel + (pen * k - vel * wallC) * dt, vel < -160.0);
    }
    if (!allowMaxOverflow && pos > maxBound) {
      final pen = pos - maxBound;
      if (pen < 0.25 && vel.abs() < 6.0) return (maxBound, 0.0, false);
      return (pos, vel + (-pen * k - vel * wallC) * dt, vel > 160.0);
    }
    return (pos, vel, false);
  }

  void _updateDraggingHaptics(
    SkyPhysicsTuning tuning,
    Size stageSize, {
    double bottomDockHeight = 0.0,
    bool keyboardOpen = false,
  }) {
    if (!hapticsEnabled) return;
    SkyIslandBody? dragged;
    for (final island in islands) {
      if (island.isDragging && !island.isAbsorbing) {
        dragged = island;
        break;
      }
    }
    if (dragged == null) {
      _wasInCaptureBand = false;
      return;
    }

    final sample = evaluateFieldAt(
      position: dragged.position,
      stageSize: stageSize,
      tuning: tuning,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    if (sample.inCaptureBand && !_wasInCaptureBand) {
      _wasInCaptureBand = true;
      _lastProximityHapticTime = _simClockSec;
      unawaited(HapticFeedback.mediumImpact());
      return;
    }
    if (!sample.inCaptureBand) {
      _wasInCaptureBand = false;
    }

    final vRadial = radialSpeedTowardSingularity(
      position: dragged.position,
      velocity: dragged.velocity,
      stageSize: stageSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    if (sample.tidalStrength > 0.22 && vRadial > 35.0) {
      final t = sample.tidalStrength.clamp(0.0, 1.0);
      final cadenceSec = 0.26 - 0.17 * t;
      if ((_simClockSec - _lastProximityHapticTime) >= cadenceSec) {
        _lastProximityHapticTime = _simClockSec;
        unawaited(HapticFeedback.selectionClick());
      }
    }
  }
}
