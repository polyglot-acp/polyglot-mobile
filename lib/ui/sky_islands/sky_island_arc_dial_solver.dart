import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_tokens.dart';

// Internal solver tuning constants for the two-stage adaptive arc.
const double _kArcEngageThreshold = 6.0;
const double _kArcSettleMaxDist = 18.0;
const double _kArcStepMin = 48.0;
const double _kArcStepMax = 60.0;
const double _kArcRubberMaxPull = 14.0;
const double _kArcStage1Cam = 0.105;
const double _kArcStage2Cam = 0.165;
const double _kArcStage1CommitU = 0.50;
const double _kArcStage1ReleaseU = 0.42;
const double _kArcStage2CommitU = 1.68;
const double _kArcStage2CommitFromZeroU = 1.70;
const double _kArcStage2ReleaseU = 1.54;
const double _kArcMaxTiltRad = 0.16;
const double _kArcMaxBankRad = 0.068;
const double _kArcStudioMorphW = 162.0;
const double _kArcStudioMorphH = 36.0;
const double _kArcRoomMorphW = 158.0;
const double _kArcRoomMorphH = 38.0;
const double _kArcSettingsPreviewW = 216.0;
const double _kArcSettingsPreviewH = 68.0;

/// Top Sky Island mode slots along the two-stage adaptive arc (ADR 0014).
enum SkyIslandMode {
  room,
  studio,
  settings;

  String get label => switch (this) {
    SkyIslandMode.room => 'ROOM',
    SkyIslandMode.studio => 'STUDIO',
    SkyIslandMode.settings => 'SETTINGS',
  };

  /// Returns `[current, quickToggle, settings]` so `ROOM <-> STUDIO` is always
  /// the symmetric 1-detent switch and `SETTINGS` is always the guarded Stage-2
  /// terminal end-stop.
  static List<SkyIslandMode> slotsFrom(SkyIslandMode current) =>
      switch (current) {
        SkyIslandMode.room => const <SkyIslandMode>[
          SkyIslandMode.room,
          SkyIslandMode.studio,
          SkyIslandMode.settings,
        ],
        SkyIslandMode.studio => const <SkyIslandMode>[
          SkyIslandMode.studio,
          SkyIslandMode.room,
          SkyIslandMode.settings,
        ],
        SkyIslandMode.settings => const <SkyIslandMode>[
          SkyIslandMode.settings,
          SkyIslandMode.room,
          SkyIslandMode.studio,
        ],
      };

  Color accentIn(SkyIslandPalette palette) => switch (this) {
    SkyIslandMode.room => palette.roomAccent,
    SkyIslandMode.studio => palette.studioAccent,
    SkyIslandMode.settings => palette.settingsAccent,
  };
}

/// Locked natural-vector circular camera-dial arc geometry from initial drag.
@immutable
final class SkyArcTrack {
  const SkyArcTrack({
    required this.unitDir,
    required this.unitNormal,
    required this.radius,
    required this.stepLength,
    required this.slots,
  });

  final Offset unitDir;
  final Offset unitNormal;
  final double radius;
  final double stepLength;
  final List<SkyIslandMode> slots;

  double get totalArcLength => stepLength * 2.0;

  Offset pointAt(double s) {
    final alpha = s / radius;
    final sinA = math.sin(alpha);
    final oneMinusCosA = 1.0 - math.cos(alpha);
    return Offset(
      radius * (sinA * unitDir.dx + oneMinusCosA * unitNormal.dx),
      radius * (sinA * unitDir.dy + oneMinusCosA * unitNormal.dy),
    );
  }

  Offset tangentAt(double s) {
    final alpha = s / radius;
    final c = math.cos(alpha);
    final sn = math.sin(alpha);
    return Offset(
      c * unitDir.dx + sn * unitNormal.dx,
      c * unitDir.dy + sn * unitNormal.dy,
    );
  }

  Offset normalAt(double s) {
    final alpha = s / radius;
    final c = math.cos(alpha);
    final sn = math.sin(alpha);
    return Offset(
      -sn * unitDir.dx + c * unitNormal.dx,
      -sn * unitDir.dy + c * unitNormal.dy,
    );
  }

  List<Offset> get detentPoints => <Offset>[
    Offset.zero,
    pointAt(stepLength),
    pointAt(stepLength * 2.0),
  ];
}

/// Immutable projection & mechanical detent state along a [SkyArcTrack].
@immutable
final class SkyArcSample {
  const SkyArcSample({
    required this.visualSlot,
    required this.lateralOffset,
    required this.activeDetentIndex,
    required this.camStrain,
    required this.crestFactor,
    required this.track,
  });

  final double visualSlot;
  final double lateralOffset;
  final int activeDetentIndex;
  final double camStrain;
  final double crestFactor;
  final SkyArcTrack track;

  SkyIslandMode get activeMode => track.slots[activeDetentIndex];
  double get visualArcS => visualSlot * track.stepLength;
}

/// Immutable morph & deformation pose for [SkyIslandTopArcDial].
@immutable
final class SkyArcMorphPose {
  const SkyArcMorphPose({
    required this.width,
    required this.height,
    required this.borderRadius,
    required this.translate,
    required this.scaleX,
    required this.scaleY,
    required this.tiltX,
    required this.tiltY,
    required this.bankZ,
    required this.studioWeight,
    required this.roomWeight,
    required this.settingsWeight,
    required this.settingsPreviewReveal,
    required this.liveStudioPreviewT,
    required this.activeMode,
    required this.morphIntensity,
    required this.canvasDepthT,
  });

  final double width;
  final double height;
  final double borderRadius;
  final Offset translate;
  final double scaleX;
  final double scaleY;
  final double tiltX;
  final double tiltY;
  final double bankZ;
  final double studioWeight;
  final double roomWeight;
  final double settingsWeight;
  final double settingsPreviewReveal;
  final double? liveStudioPreviewT;
  final SkyIslandMode activeMode;
  final double morphIntensity;
  final double canvasDepthT;
}

/// Live preview snapshot published while [SkyIslandTopArcDial] is dragging.
@immutable
final class SkyArcLivePreview {
  const SkyArcLivePreview({
    required this.active,
    required this.armedMode,
    required this.studioPreviewT,
    required this.canvasDepthT,
  });

  static const SkyArcLivePreview idle = SkyArcLivePreview(
    active: false,
    armedMode: null,
    studioPreviewT: null,
    canvasDepthT: 0.0,
  );

  final bool active;
  final SkyIslandMode? armedMode;
  final double? studioPreviewT;
  final double canvasDepthT;
}

/// Pure geometric & detent solver for the Two-Stage Adaptive Vector Arc
/// (ADR 0014 Section 2.1).
abstract final class SkyArcDialSolver {
  static double _smoothStep(double t) {
    final c = t.clamp(0.0, 1.0);
    return c * c * (3.0 - 2.0 * c);
  }

  /// Low-pass filters early thumb tremor before locking the natural arc vector.
  static Offset settleDirection({
    required Offset? previousDir,
    required Offset rawDelta,
  }) {
    final dist = rawDelta.distance;
    if (dist <= 0.5) return previousDir ?? const Offset(0.0, 1.0);
    final rawDir = rawDelta / dist;
    if (previousDir == null) return rawDir;
    const span = _kArcSettleMaxDist - _kArcEngageThreshold;
    final t = ((dist - _kArcEngageThreshold) / span).clamp(0.0, 1.0);
    final alpha = lerpDouble(0.28, 0.44, t)!;
    final blended = Offset(
      previousDir.dx * (1.0 - alpha) + rawDir.dx * alpha,
      previousDir.dy * (1.0 - alpha) + rawDir.dy * alpha,
    );
    final bDist = blended.distance;
    return bDist > 1e-4 ? blended / bDist : rawDir;
  }

  /// Locks a C1-smooth anatomical arc from [initialDelta] clamped to
  /// [stageWidth].
  static SkyArcTrack lockTrack({
    required Offset initialDelta,
    required SkyIslandMode currentMode,
    required double stageWidth,
  }) {
    final dist = initialDelta.distance;
    double ux;
    double uy;
    if (dist <= 0.5) {
      ux = 0.0;
      uy = 1.0;
    } else {
      ux = initialDelta.dx / dist;
      uy = initialDelta.dy / dist;
      if (uy < 0.08) {
        if (ux.abs() < 0.14) {
          ux = 0.0;
          uy = 1.0;
        } else {
          uy = 0.08;
          ux = ux.sign * math.sqrt(1.0 - uy * uy);
        }
      }
    }

    final horizFactor = ux.abs().clamp(0.0, 1.0);
    final unitNormal = ux >= 0.0 ? Offset(-uy, ux) : Offset(uy, -ux);
    final curveMix = _smoothStep((horizFactor / 0.42).clamp(0.0, 1.0));
    final curvature = (1.0 / 142.0) * math.pow(curveMix, 0.85).toDouble();
    final radius = curvature <= 1e-4 ? 6000.0 : (1.0 / curvature);

    final safeHalfReach = math.max(92.0, stageWidth * 0.5 - 76.0);
    final rawStep = horizFactor > 0.2
        ? math.min(56.0, (safeHalfReach / math.max(0.55, horizFactor)) * 0.52)
        : 58.0;
    final stepLength = rawStep.clamp(_kArcStepMin, _kArcStepMax);

    return SkyArcTrack(
      unitDir: Offset(ux, uy),
      unitNormal: unitNormal,
      radius: radius,
      stepLength: stepLength,
      slots: SkyIslandMode.slotsFrom(currentMode),
    );
  }

  /// Projects [deltaFromOrigin] onto [track] with symmetric Stage-1 toggle and
  /// heavy Stage-2 (`1.85x` resistance + flick-velocity cap) guard.
  static SkyArcSample evaluate({
    required Offset deltaFromOrigin,
    required SkyArcTrack track,
    required int previousDetentIndex,
    double flickSpeedPxPerSec = 0.0,
  }) {
    final center = track.unitNormal * track.radius;
    final fromCenter = deltaFromOrigin - center;
    final distFromCenter = fromCenter.distance;

    double rawArcS;
    double lateralOffset;
    if (distFromCenter <= 1e-3 || track.radius >= 3000.0) {
      rawArcS =
          deltaFromOrigin.dx * track.unitDir.dx +
          deltaFromOrigin.dy * track.unitDir.dy;
      lateralOffset =
          -(deltaFromOrigin.dx * track.unitNormal.dx +
              deltaFromOrigin.dy * track.unitNormal.dy);
    } else {
      final projU =
          fromCenter.dx * track.unitDir.dx + fromCenter.dy * track.unitDir.dy;
      final projNegN =
          -(fromCenter.dx * track.unitNormal.dx +
              fromCenter.dy * track.unitNormal.dy);
      rawArcS = math.atan2(projU, projNegN) * track.radius;
      lateralOffset = distFromCenter - track.radius;
    }

    final step = track.stepLength;
    const stage2Mult = SkyIslandTokens.arcStage2ResistanceMultiplier;
    final maxFingerArc = step * (1.0 + stage2Mult);
    final double clampedArcS;
    if (rawArcS < 0.0) {
      clampedArcS = -LiquidSpringPhysics.rubberBand(
        -rawArcS,
        maxPull: _kArcRubberMaxPull,
        resistance: 30.0,
      );
    } else if (rawArcS > maxFingerArc) {
      clampedArcS =
          maxFingerArc +
          LiquidSpringPhysics.rubberBand(
            rawArcS - maxFingerArc,
            maxPull: SkyIslandTokens.spaceLg,
            resistance: 34.0,
          );
    } else {
      clampedArcS = rawArcS;
    }

    final uContinuous = clampedArcS <= step
        ? clampedArcS / step
        : 1.0 + (clampedArcS - step) / (step * stage2Mult);
    final uInRange = uContinuous.clamp(0.0, 2.0);

    final allowStage2Entry =
        previousDetentIndex == 2 ||
        flickSpeedPxPerSec <= SkyIslandTokens.arcStage2FlickSpeedCapPxPerSec;
    var detent = previousDetentIndex.clamp(0, 2);
    if (detent == 0) {
      if (allowStage2Entry && uInRange >= _kArcStage2CommitFromZeroU) {
        detent = 2;
      } else if (uInRange >= _kArcStage1CommitU) {
        detent = 1;
      }
    } else if (detent == 1) {
      if (allowStage2Entry && uInRange >= _kArcStage2CommitU) {
        detent = 2;
      } else if (uInRange < _kArcStage1ReleaseU) {
        detent = 0;
      }
    } else {
      if (uInRange < _kArcStage1ReleaseU) {
        detent = 0;
      } else if (uInRange < _kArcStage2ReleaseU) {
        detent = 1;
      }
    }

    final double visualSlot;
    final double camStrain;
    final double crestFactor;
    if (uContinuous < 0.0 || uContinuous > 2.0) {
      visualSlot = uContinuous;
      camStrain = uContinuous < 0.0 ? -0.35 : 0.35;
      crestFactor = 0.25;
    } else {
      final nearest = uContinuous.round().clamp(0, 2);
      final delta = (uContinuous - nearest).clamp(-0.5, 0.5);
      final sinWave = math.sin(2.0 * math.pi * delta);
      final camStrength = uContinuous > 1.0 ? _kArcStage2Cam : _kArcStage1Cam;
      visualSlot = nearest + delta - camStrength * sinWave;
      camStrain = sinWave;
      crestFactor = (1.0 - (delta.abs() - 0.5).abs() * 2.0).clamp(0.0, 1.0);
    }

    return SkyArcSample(
      visualSlot: visualSlot,
      lateralOffset: lateralOffset,
      activeDetentIndex: detent,
      camStrain: camStrain,
      crestFactor: crestFactor,
      track: track,
    );
  }

  /// Solves the 120Hz pose for [sample] at animation blend [unfold] (`0..1`).
  static SkyArcMorphPose solve({
    required SkyArcSample sample,
    required double unfold,
    required double stageWidth,
    required bool isCurrentlyStudio,
    double restWidth = SkyIslandTokens.crownRestWidth,
  }) {
    final u = unfold.clamp(0.0, 1.0);
    final track = sample.track;
    final slots = track.slots;

    final vSlot = sample.visualSlot.clamp(0.0, 2.0);
    var wStudio = 0.0;
    var wRoom = 0.0;
    var wSettings = 0.0;
    for (var i = 0; i < slots.length; i++) {
      final w = _smoothStep(1.0 - (vSlot - i).abs());
      switch (slots[i]) {
        case SkyIslandMode.studio:
          wStudio = math.max(wStudio, w);
        case SkyIslandMode.room:
          wRoom = math.max(wRoom, w);
        case SkyIslandMode.settings:
          wSettings = math.max(wSettings, w);
      }
    }

    final settingsGate = _smoothStep(((vSlot - 1.24) / 0.72).clamp(0.0, 1.0));
    final gatedSettingsW = wSettings * settingsGate;
    final compactSum = (wStudio + wRoom).clamp(0.0001, 2.0);
    final compactScale = 1.0 - gatedSettingsW;
    final wStudioEff = (wStudio / compactSum) * compactScale;
    final wRoomEff = (wRoom / compactSum) * compactScale;

    final restRadius = isCurrentlyStudio
        ? SkyIslandTokens.radiusStudioRest
        : SkyIslandTokens.radiusRoomRest;
    final morphW =
        wStudioEff * _kArcStudioMorphW +
        wRoomEff * _kArcRoomMorphW +
        gatedSettingsW * _kArcSettingsPreviewW;
    final morphH =
        wStudioEff * _kArcStudioMorphH +
        wRoomEff * _kArcRoomMorphH +
        gatedSettingsW * _kArcSettingsPreviewH;
    final morphR =
        wStudioEff * SkyIslandTokens.radiusStudioRest +
        wRoomEff * SkyIslandTokens.radiusRoomMorph +
        gatedSettingsW * SkyIslandTokens.radiusSettingsPreview;

    final width = lerpDouble(restWidth, morphW, u)!;
    final height = lerpDouble(SkyIslandTokens.crownRestHeight, morphH, u)!;
    final borderRadius = lerpDouble(restRadius, morphR, u)!;
    final settingsReveal =
        _smoothStep(((gatedSettingsW - 0.16) / 0.84).clamp(0.0, 1.0)) * u;

    final arcPos = track.pointAt(sample.visualArcS);
    final latSign = sample.lateralOffset >= 0.0 ? 1.0 : -1.0;
    final latBow =
        latSign *
        LiquidSpringPhysics.rubberBand(
          sample.lateralOffset.abs(),
          maxPull: _kArcRubberMaxPull,
          resistance: 38.0,
        );
    final normalAtPos = track.normalAt(sample.visualArcS);
    final rawTranslate = (arcPos - normalAtPos * latBow) * u;

    final maxDx = math.max(
      0.0,
      (stageWidth - width) * 0.5 - SkyIslandTokens.spaceMd,
    );
    final clampedDx = rawTranslate.dx.clamp(-maxDx, maxDx);
    final clampedDy = math.max(-SkyIslandTokens.spaceXs, rawTranslate.dy);
    final translate = Offset(clampedDx, clampedDy);

    final tangent = track.tangentAt(sample.visualArcS);
    final strainMag =
        (sample.crestFactor * 0.85 + sample.camStrain.abs() * 0.15) *
        u *
        (1.0 - settingsReveal * 0.65);
    final stretchDelta = 0.058 * strainMag;
    final txAbs = tangent.dx.abs();
    final tyAbs = tangent.dy.abs();
    final scaleX = 1.0 + stretchDelta * (txAbs - tyAbs * 0.55);
    final scaleY = 1.0 + stretchDelta * (tyAbs - txAbs * 0.55);

    final tiltSuppress = 1.0 - settingsReveal * 0.72;
    final horizRatio = (clampedDx / math.max(1.0, track.stepLength * 1.6))
        .clamp(-1.0, 1.0);
    final latTiltNorm = (latBow / _kArcRubberMaxPull).clamp(-1.0, 1.0);
    final tiltY =
        ((horizRatio * 0.78 + (-normalAtPos.dx * latTiltNorm) * 0.32) *
                _kArcMaxTiltRad *
                tiltSuppress *
                u)
            .clamp(-_kArcMaxTiltRad, _kArcMaxTiltRad);
    final tiltX =
        ((-(clampedDy / 110.0).clamp(0.0, 1.0) * 0.72 +
                    (normalAtPos.dy * latTiltNorm) * 0.30) *
                _kArcMaxTiltRad *
                tiltSuppress *
                u)
            .clamp(-_kArcMaxTiltRad, _kArcMaxTiltRad);

    final arcSweepAngle =
        (sample.visualArcS / track.radius) * track.unitDir.dx.sign;
    final bankZ = (arcSweepAngle * 0.14 * tiltSuppress * u).clamp(
      -_kArcMaxBankRad,
      _kArcMaxBankRad,
    );

    final baseStudioT = isCurrentlyStudio ? 1.0 : 0.0;
    final double? liveStudioPreviewT;
    final roomStudioSum = wStudio + wRoom;
    if (u > 0.05 && roomStudioSum > 0.12 && wSettings < 0.72) {
      final modeTargetT = (wStudio / roomStudioSum).clamp(0.0, 1.0);
      final blend = ((1.0 - wSettings) * u).clamp(0.0, 1.0);
      liveStudioPreviewT = lerpDouble(baseStudioT, modeTargetT, blend);
    } else {
      liveStudioPreviewT = null;
    }

    final morphIntensity =
        (math.max((sample.visualSlot.abs() / 1.4).clamp(0.0, 1.0), strainMag) *
                u)
            .clamp(0.0, 1.0);
    final canvasDepthT =
        (u * (0.48 + 0.52 * (vSlot / 2.0).clamp(0.0, 1.0))).clamp(0.0, 1.0);

    return SkyArcMorphPose(
      width: width,
      height: height,
      borderRadius: borderRadius,
      translate: translate,
      scaleX: scaleX,
      scaleY: scaleY,
      tiltX: tiltX,
      tiltY: tiltY,
      bankZ: bankZ,
      studioWeight: wStudioEff,
      roomWeight: wRoomEff,
      settingsWeight: gatedSettingsW,
      settingsPreviewReveal: settingsReveal,
      liveStudioPreviewT: liveStudioPreviewT,
      activeMode: sample.activeMode,
      morphIntensity: morphIntensity,
      canvasDepthT: canvasDepthT,
    );
  }
}
