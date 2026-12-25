import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'sky_island_tokens.dart';

const double _kLeverPreferredStepPx = 46.0;
const double _kLeverMaxSagittaPx = 15.0;
const double _kLeverSafeMarginX = 34.0;
const double _kLeverSafeMarginTop = 54.0;
const double _kLeverSafeMarginBottom = 50.0;

/// Solved gentle thumb-sweep curved arc for an ordered `N`-tier lever
/// (ADR 0014 Section 2.3).
@immutable
final class SkyThumbArcTrack {
  const SkyThumbArcTrack({
    required this.originGlobal,
    required this.dir,
    required this.normal,
    required this.stepPx,
    required this.stepSign,
    required this.dragStartIdx,
    required this.tierCount,
    required this.sagitta,
    required this.wasRedirected,
  });

  final Offset originGlobal;
  final Offset dir;
  final Offset normal;
  final double stepPx;
  final double stepSign;
  final int dragStartIdx;
  final int tierCount;
  final double sagitta;
  final bool wasRedirected;

  int get maxIdx => math.max(1, tierCount - 1);

  Offset pointForIndex(double u) {
    final t = (u / maxIdx).clamp(0.0, 1.0);
    final tStart = (dragStartIdx / maxIdx).clamp(0.0, 1.0);
    final linear = originGlobal + dir * ((u - dragStartIdx) * stepSign * stepPx);
    final bow = 4.0 * t * (1.0 - t) - 4.0 * tStart * (1.0 - tStart);
    return linear + normal * (sagitta * bow);
  }

  double projectDeltaToU(Offset delta) {
    final proj = delta.dx * dir.dx + delta.dy * dir.dy;
    return (dragStartIdx + (proj / stepPx) * stepSign)
        .clamp(0.0, maxIdx.toDouble());
  }
}

/// Pure geometric feasibility & omnidirectional thumb-arc solver.
///
/// Enforces minimum inter-tier spacing (`minStepPx`). When the user's initial
/// drag points into a viewport wall, scans outward in `15°` increments to
/// redirect cleanly into open space; returns `null` if no direction fits so
/// the lever falls back gracefully to inline stepping.
abstract final class SkyThumbArcSolver {
  static const double minStepPx = 38.0;

  static Offset _chooseOutwardNormal(Offset dir, Offset origin, Size screen) {
    final n1 = Offset(-dir.dy, dir.dx);
    final n2 = -n1;
    final toCenter = Offset(screen.width * 0.5, screen.height * 0.42) - origin;
    final score1 = n1.dx * toCenter.dx + n1.dy * toCenter.dy - n1.dy * 42.0;
    final score2 = n2.dx * toCenter.dx + n2.dy * toCenter.dy - n2.dy * 42.0;
    return score1 >= score2 ? n1 : n2;
  }

  static double _ergonomicStepSign({
    required Offset dir,
    required int dragStartIdx,
    required int maxIdx,
  }) {
    if (dragStartIdx >= maxIdx) return -1.0;
    if (dragStartIdx <= 0) return 1.0;
    return dir.dx < -0.35 ? -1.0 : 1.0;
  }

  static double _maxStepForCandidate({
    required Offset origin,
    required Offset dir,
    required Offset normal,
    required double stepSign,
    required int dragStartIdx,
    required int tierCount,
    required Size screen,
  }) {
    final maxIdx = math.max(1, tierCount - 1);
    final tStart = dragStartIdx / maxIdx;
    final sagitta = math.min(_kLeverMaxSagittaPx, maxIdx * 4.5);
    var best = _kLeverPreferredStepPx;

    for (var i = 0; i < tierCount; i++) {
      final k = (i - dragStartIdx) * stepSign;
      final t = i / maxIdx;
      final bow = 4.0 * t * (1.0 - t) - 4.0 * tStart * (1.0 - tStart);
      final bowShift = normal * (sagitta * bow + SkyIslandTokens.spaceLg);
      final base = origin + bowShift;

      final outX =
          base.dx < _kLeverSafeMarginX ||
          base.dx > screen.width - _kLeverSafeMarginX;
      final outY =
          base.dy < _kLeverSafeMarginTop ||
          base.dy > screen.height - _kLeverSafeMarginBottom;

      if (k.abs() < 1e-3) {
        if (outX || outY) return 0.0;
        continue;
      }

      final vx = dir.dx * k;
      final vy = dir.dy * k;
      if (vx > 0.04) {
        best = math.min(
          best,
          (screen.width - _kLeverSafeMarginX - base.dx) / vx,
        );
      } else if (vx < -0.04) {
        best = math.min(best, (base.dx - _kLeverSafeMarginX) / (-vx));
      } else if (outX) {
        return 0.0;
      }

      if (vy > 0.04) {
        best = math.min(
          best,
          (screen.height - _kLeverSafeMarginBottom - base.dy) / vy,
        );
      } else if (vy < -0.04) {
        best = math.min(best, (base.dy - _kLeverSafeMarginTop) / (-vy));
      } else if (outY) {
        return 0.0;
      }
    }
    return best;
  }

  static SkyThumbArcTrack? solveTrack({
    required Offset originGlobal,
    required Offset rawDir,
    required int dragStartIdx,
    required int tierCount,
    required Size screenSize,
  }) {
    if (tierCount < 2) return null;
    final normLen = rawDir.distance;
    final baseDir = normLen > 1e-4 ? rawDir / normLen : const Offset(1.0, 0.0);
    final baseAngle = math.atan2(baseDir.dy, baseDir.dx);
    final maxIdx = tierCount - 1;
    final sagitta = math.min(_kLeverMaxSagittaPx, maxIdx * 4.5);

    const maxSteps = 12;
    for (var s = 0; s <= maxSteps; s++) {
      final offsetsDeg = s == 0
          ? const <double>[0.0]
          : (s == maxSteps
                ? const <double>[180.0]
                : <double>[s * 15.0, -s * 15.0]);
      for (final deg in offsetsDeg) {
        final rad = baseAngle + deg * math.pi / 180.0;
        final candDir = Offset(math.cos(rad), math.sin(rad));
        final normal = _chooseOutwardNormal(candDir, originGlobal, screenSize);
        final prefSign = _ergonomicStepSign(
          dir: candDir,
          dragStartIdx: dragStartIdx,
          maxIdx: maxIdx,
        );

        for (final sign in <double>[prefSign, -prefSign]) {
          final step = _maxStepForCandidate(
            origin: originGlobal,
            dir: candDir,
            normal: normal,
            stepSign: sign,
            dragStartIdx: dragStartIdx,
            tierCount: tierCount,
            screen: screenSize,
          );
          if (step >= minStepPx) {
            return SkyThumbArcTrack(
              originGlobal: originGlobal,
              dir: candDir,
              normal: normal,
              stepPx: step.clamp(minStepPx, _kLeverPreferredStepPx),
              stepSign: sign,
              dragStartIdx: dragStartIdx,
              tierCount: tierCount,
              sagitta: sagitta,
              wasRedirected: s > 0,
            );
          }
        }
      }
    }
    return null;
  }
}
