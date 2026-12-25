import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_islands_engine.dart';
import 'sky_islands_interactions.dart';
import 'sky_islands_models.dart';

final class _ZipColumnEntry {
  const _ZipColumnEntry({
    required this.id,
    required this.anchorPos,
  });

  final String id;
  final Offset anchorPos;
}

/// Entropy-reducing 2D **Magnetic List Alignment & Zip-Compress** solver.
///
/// 1. **Whole-column uniform table solver**: casually dropped capsules snap
///    smoothly onto a dead-flush column X with exact `8.0dp` uniform vertical
///    gaps, immune to dry-friction split-locking.
/// 2. **Aligned-List Zip-Compress**: dragging a card vertically along an
///    aligned column accordion-tucks the swept range (up to 6 cards) and folds
///    them into a single compact `×N` group in reading order on release.
/// 3. **Zero expand/collapse interference**: expanded inspection cards are
///    strictly excluded so opening/closing never triggers neighbor jitter.
final class SkyIslandsDockingSolver {
  SkyIslandsDockingSolver({
    required this.islands,
    required this.guides,
    required this.hints,
    required this.warmAccent,
    required this.onEmitWave,
    this.hapticsEnabled = true,
  });

  static const double kMaxAffinitySpeed = 340.0;
  static const double kBreathingGap = 8.0;
  static const double kMaxAffinityReach = 240.0;
  static const double kZipLateralCancelPx = 48.0;
  static const double kZipActivationDyPx = 16.0;

  final List<SkyIslandBody> islands;
  final List<AlignmentGuideLine> guides;
  final List<FloatingPhysicsHint> hints;
  Color warmAccent;
  final HorizonWaveEmitter onEmitWave;
  final bool hapticsEnabled;

  // Edge-triggered alignment latch (Schmitt hysteresis) + cooldown so resting
  // aligned pairs click strictly once upon snapping and never buzz repeatedly.
  final Set<String> _latchedAlignKeys = <String>{};
  final Map<String, double> _lastSnapFlashSec = <String, double>{};

  /// Active alignment starline(s) held visible while slowly dragging along a rail.
  final List<AlignmentGuideLine> liveDragGuides = <AlignmentGuideLine>[];

  // Active aligned-list Zip-Compress state.
  String? _zipLeaderId;
  List<_ZipColumnEntry> _zipColumn = <_ZipColumnEntry>[];
  int _zipLeaderIndex = -1;
  double _zipColumnX = 0.0;
  double _zipStartY = 0.0;
  final Set<String> _zipTargetIds = <String>{};
  final Set<String> _zipOverCapFlashedIds = <String>{};
  ZipPreviewOverlay? _activeZipPreview;
  bool _hasActiveAlignmentMotion = false;

  bool get isZipActive => _zipTargetIds.isNotEmpty;
  int get zipSweptCount => _zipTargetIds.length;
  ZipPreviewOverlay? get activeZipPreview => _activeZipPreview;
  bool get hasActiveAlignmentMotion => _hasActiveAlignmentMotion;

  void clearActiveAlignmentMotion() {
    _hasActiveAlignmentMotion = false;
  }

  /// Returns true if [id] is a non-leader card currently being accordion-tucked
  /// by an active Zip sweep.
  bool isZipManagedNeighbor(String id) =>
      _zipLeaderId != null && _zipTargetIds.contains(id);

  static bool _areVerticallyAlignedNeighbors(SkyIslandBody a, SkyIslandBody b) {
    if (identical(a, b) ||
        a.isAbsorbing ||
        b.isAbsorbing ||
        a.isExpanded ||
        b.isExpanded ||
        a.gravityImmunitySec > 0.0 ||
        b.gravityImmunitySec > 0.0) {
      return false;
    }
    final sizeA = a.currentSize;
    final sizeB = b.currentSize;
    final dx = (a.position.dx - b.position.dx).abs();
    final leftA = a.position.dx - sizeA.width * 0.5;
    final leftB = b.position.dx - sizeB.width * 0.5;
    if (dx > 28.0 && (leftA - leftB).abs() > 28.0) return false;

    final halfSumH = (sizeA.height + sizeB.height) * 0.5;
    final gapY = (a.position.dy - b.position.dy).abs() - halfSumH;
    return gapY >= -4.0 && gapY <= kBreathingGap + 18.0;
  }

  /// Arms a dormant Zip-Compress column whenever the user grabs a card inside
  /// a vertically aligned list (`>= 2` cards).
  void beginDrag(SkyIslandBody leader) {
    cancelZip();
    if (leader.isAbsorbing || leader.isExpanded) return;

    final visited = <String>{leader.id};
    final queue = <SkyIslandBody>[leader];
    final cluster = <SkyIslandBody>[leader];

    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      for (final candidate in islands) {
        if (visited.contains(candidate.id)) continue;
        if (_areVerticallyAlignedNeighbors(current, candidate)) {
          visited.add(candidate.id);
          queue.add(candidate);
          cluster.add(candidate);
        }
      }
    }

    if (cluster.length < 2) return;

    cluster.sort((a, b) => a.position.dy.compareTo(b.position.dy));
    _zipLeaderId = leader.id;
    _zipColumn = cluster
        .map((b) => _ZipColumnEntry(id: b.id, anchorPos: b.position))
        .toList(growable: false);
    _zipLeaderIndex = _zipColumn.indexWhere((e) => e.id == leader.id);
    _zipColumnX = leader.position.dx;
    _zipStartY = leader.position.dy;
    _zipTargetIds.clear();
    _zipOverCapFlashedIds.clear();
    _activeZipPreview = null;
  }

  /// Steps live aligned-list Zip-Compress sweep while dragging along the column.
  void stepZipSweep({required double dt}) {
    final leaderId = _zipLeaderId;
    if (leaderId == null || _zipColumn.length < 2 || _zipLeaderIndex < 0) {
      _activeZipPreview = null;
      return;
    }

    final leader = _findById(leaderId);
    if (leader == null || !leader.isDragging || leader.isAbsorbing) {
      cancelZip();
      return;
    }

    if ((leader.position.dx - _zipColumnX).abs() > kZipLateralCancelPx) {
      cancelZip(restoreAnchors: true);
      return;
    }

    final dy = leader.position.dy - _zipStartY;
    final nextTargets = <String>{};
    var totalCards = leader.groupSize;

    if (dy.abs() >= kZipActivationDyPx) {
      final step = dy > 0 ? 1 : -1;
      for (
        var idx = _zipLeaderIndex + step;
        idx >= 0 && idx < _zipColumn.length;
        idx += step
      ) {
        final entry = _zipColumn[idx];
        final body = _findById(entry.id);
        if (body == null || body.isAbsorbing || body.isExpanded) continue;

        final crossed = step > 0
            ? leader.position.dy >= entry.anchorPos.dy - 16.0
            : leader.position.dy <= entry.anchorPos.dy + 16.0;
        if (!crossed) break;

        if (totalCards + body.groupSize <= SkyIslandBody.maxGroupSize) {
          nextTargets.add(body.id);
          totalCards += body.groupSize;
        } else {
          // Pauli-exclusion hard cap: single subtle border flash + crisp
          // haptic pulse (zero text popup).
          if (_zipOverCapFlashedIds.add(body.id)) {
            body.fusionBlockFlashSec = 0.36;
            if (hapticsEnabled) {
              unawaited(HapticFeedback.mediumImpact());
            }
          }
          break;
        }
      }
    }

    for (final id in nextTargets) {
      if (!_zipTargetIds.contains(id) && hapticsEnabled) {
        unawaited(HapticFeedback.selectionClick());
      }
    }
    _zipTargetIds
      ..clear()
      ..addAll(nextTargets);

    final tuckRate = 1.0 - math.exp(-20.0 * dt);
    final restoreRate = 1.0 - math.exp(-18.0 * dt);
    double? minY;
    double? maxY;

    if (_zipTargetIds.isNotEmpty) {
      minY = leader.position.dy;
      maxY = leader.position.dy;
      leader.fusionPreheat = 1.0;
    } else {
      leader.fusionPreheat = 0.0;
    }

    for (final entry in _zipColumn) {
      if (entry.id == leaderId) continue;
      final body = _findById(entry.id);
      if (body == null || body.isAbsorbing) continue;

      if (_zipTargetIds.contains(entry.id)) {
        body.fusionPreheat = 1.0;
        body.velocity = Offset.zero;
        final desired = Offset.lerp(entry.anchorPos, leader.position, 0.42)!;
        body.position = Offset(
          body.position.dx + (desired.dx - body.position.dx) * tuckRate,
          body.position.dy + (desired.dy - body.position.dy) * tuckRate,
        );
        minY = math.min(minY!, body.position.dy);
        maxY = math.max(maxY!, body.position.dy);
      } else {
        body.fusionPreheat = 0.0;
        final toAnchor = entry.anchorPos - body.position;
        if (toAnchor.distance > 0.3) {
          body.position = Offset(
            body.position.dx + toAnchor.dx * restoreRate,
            body.position.dy + toAnchor.dy * restoreRate,
          );
          body.velocity = Offset.zero;
        }
      }
    }

    if (_zipTargetIds.isNotEmpty && minY != null && maxY != null) {
      final railX = _zipColumnX - leader.compactWidth * 0.5 - 10.0;
      _activeZipPreview = ZipPreviewOverlay(
        railStart: Offset(railX, minY - 12.0),
        railEnd: Offset(railX, maxY + 12.0),
        badgePos: Offset(_zipColumnX, minY - 30.0),
        totalCards: totalCards,
        color: warmAccent,
      );
    } else {
      _activeZipPreview = null;
    }
  }

  /// Resolves an active Zip sweep on finger release: compresses the swept
  /// column entries into a single `×N` fused card in top-to-bottom order.
  SkyIslandBody? resolveDragReleaseZip({
    required SkyIslandBody leader,
    required SkyIslandsInteractionSolver interactions,
  }) {
    if (_zipLeaderId != leader.id ||
        _zipTargetIds.isEmpty ||
        (leader.position.dx - _zipColumnX).abs() > kZipLateralCancelPx + 6.0) {
      cancelZip(restoreAnchors: true);
      return null;
    }

    final ordered = <SkyIslandBody>[];
    for (final entry in _zipColumn) {
      if (entry.id != leader.id && !_zipTargetIds.contains(entry.id)) {
        final untouched = _findById(entry.id);
        if (untouched != null && !untouched.isAbsorbing) {
          untouched
            ..position = entry.anchorPos
            ..velocity = Offset.zero
            ..fusionPreheat = 0.0;
        }
        continue;
      }
      final body = _findById(entry.id);
      if (body != null && !body.isAbsorbing) {
        ordered.add(body);
      }
    }

    final dropCenter = Offset(_zipColumnX, leader.position.dy);
    cancelZip(restoreAnchors: false);

    if (ordered.length < 2) return null;
    return interactions.fuseMultipleIslands(
      ordered,
      targetCenter: dropCenter,
    );
  }

  /// Cancels any active Zip session and optionally restores untouched column
  /// items to their original positions.
  void cancelZip({bool restoreAnchors = true}) {
    if (_zipColumn.isNotEmpty) {
      for (final entry in _zipColumn) {
        final body = _findById(entry.id);
        if (body == null || body.isAbsorbing) continue;
        body.fusionPreheat = 0.0;
        if (restoreAnchors && entry.id != _zipLeaderId) {
          body
            ..position = entry.anchorPos
            ..velocity = Offset.zero;
        }
      }
    }
    _zipLeaderId = null;
    _zipColumn = <_ZipColumnEntry>[];
    _zipLeaderIndex = -1;
    _zipTargetIds.clear();
    _zipOverCapFlashedIds.clear();
    _activeZipPreview = null;
  }

  SkyIslandBody? _findById(String id) {
    for (final b in islands) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// Substepped **Entropy-Reducing Magnetic List Alignment** (`speed < 340 px/s`).
  void stepAlignmentAffinity({
    required double dt,
    required SkyPhysicsTuning tuning,
    required double simClockSec,
    Rect Function(SkyIslandBody body)? boundsFor,
    bool Function(String id)? isExternallyManaged,
  }) {
    _hasActiveAlignmentMotion = false;
    final active = islands
        .where(
          (i) =>
              !i.isAbsorbing &&
              !i.isExpanded &&
              i.smoothTarget == null &&
              i.collisionCooldownSec <= 0.0 &&
              i.gravityImmunitySec <= 0.0 &&
              !(isExternallyManaged?.call(i.id) ?? false),
        )
        .toList(growable: false);
    if (active.length < 2) {
      _latchedAlignKeys.clear();
      liveDragGuides.clear();
      return;
    }

    const snapEnterPx = 3.6;
    const snapReleasePx = 8.5;
    final retainedLatches = <String>{};
    liveDragGuides.clear();

    final band = tuning.affinityBand.clamp(12.0, 56.0);
    final seamBand = (band * 0.85).clamp(12.0, 44.0);

    // Phase 1: Whole-column uniform table spacing solver (exact 8.0dp gaps).
    final columnSolvedIds = _stepUniformColumnTables(
      active: active,
      dt: dt,
      band: band,
      seamBand: seamBand,
      snapEnterPx: snapEnterPx,
      snapReleasePx: snapReleasePx,
      simClockSec: simClockSec,
      retainedLatches: retainedLatches,
      boundsFor: boundsFor,
    );

    // Phase 2: Live drag guides, faster approach glides, and horizontal rows.
    for (final body in active) {
      if (body.fusionPreheat > 0.05) continue;
      if (isZipActive &&
          (body.id == _zipLeaderId || isZipManagedNeighbor(body.id))) {
        continue;
      }
      final speed = body.velocity.distance;
      if (speed >= kMaxAffinitySpeed) continue;
      final solvedInColumn =
          !body.isDragging && columnSolvedIds.contains(body.id);

      final sizeA = body.currentSize;
      final leftA = body.position.dx - sizeA.width * 0.5;

      double? bestDx;
      SkyIslandBody? bestXPartner;
      double? guideX;
      var bestXIsStackSeam = false;

      double? bestDy;
      SkyIslandBody? bestYPartner;
      double? guideY;
      var bestYIsStackSeam = false;

      for (final other in active) {
        if (identical(other, body)) continue;
        if (isZipActive &&
            (other.id == _zipLeaderId || isZipManagedNeighbor(other.id))) {
          continue;
        }

        final sizeB = other.currentSize;
        final dxCenter = other.position.dx - body.position.dx;
        final dyCenter = other.position.dy - body.position.dy;
        final halfSumW = (sizeA.width + sizeB.width) * 0.5;
        final halfSumH = (sizeA.height + sizeB.height) * 0.5;
        final gapX = dxCenter.abs() - halfSumW;
        final gapY = dyCenter.abs() - halfSumH;

        // 1. Column X alignment (left-edge or center-X) when vertically near.
        if (!solvedInColumn && gapY >= -3.0 && gapY <= kMaxAffinityReach) {
          final leftB = other.position.dx - sizeB.width * 0.5;
          final dLeft = leftB - leftA;
          final dCenter = dxCenter;
          final pickLeft = dLeft.abs() <= dCenter.abs();
          final dErr = pickLeft ? dLeft : dCenter;
          if (dErr.abs() <= snapReleasePx) {
            retainedLatches.add(_alignKey(body, other, axisTag: 'VX'));
          }
          if (dErr.abs() <= band &&
              (bestDx == null || dErr.abs() < bestDx.abs())) {
            bestDx = dErr;
            bestXPartner = other;
            guideX = pickLeft ? leftB : other.position.dx;
            bestXIsStackSeam = false;
          }
        }

        // 2. Vertical stack-seam Y alignment (8dp breathing gap).
        if (!solvedInColumn &&
            dxCenter.abs() <= halfSumW * 0.92 &&
            gapY >= -4.0 &&
            gapY <= kBreathingGap + seamBand) {
          final signY = dyCenter >= 0.0 ? -1.0 : 1.0;
          final targetY =
              other.position.dy + signY * (halfSumH + kBreathingGap);
          final dStackY = targetY - body.position.dy;
          if (dStackY.abs() <= snapReleasePx) {
            retainedLatches.add(_alignKey(body, other, axisTag: 'SY'));
          }
          if (dStackY.abs() <= seamBand &&
              (bestDy == null || dStackY.abs() < bestDy.abs())) {
            bestDy = dStackY;
            bestYPartner = other;
            guideY =
                other.position.dy +
                signY * (sizeB.height * 0.5 + kBreathingGap * 0.5);
            bestYIsStackSeam = true;
          }
        }

        // 3. Row center-Y alignment when horizontally separated.
        if (!solvedInColumn && gapX >= -2.0 && gapX <= kMaxAffinityReach) {
          if (dyCenter.abs() <= snapReleasePx) {
            retainedLatches.add(_alignKey(body, other, axisTag: 'HY'));
          }
          if (dyCenter.abs() <= band * 0.75 &&
              (bestDy == null || dyCenter.abs() < bestDy.abs())) {
            bestDy = dyCenter;
            bestYPartner = other;
            guideY = other.position.dy;
            bestYIsStackSeam = false;
          }
        }

        // 4. Horizontal edge-to-edge seam snap (8dp breathing gap).
        if (!solvedInColumn &&
            dyCenter.abs() <= halfSumH * 0.85 &&
            gapX >= -4.0 &&
            gapX <= kBreathingGap + seamBand) {
          final signX = dxCenter >= 0.0 ? -1.0 : 1.0;
          final targetX =
              other.position.dx + signX * (halfSumW + kBreathingGap);
          final dStackX = targetX - body.position.dx;
          if (dStackX.abs() <= snapReleasePx) {
            retainedLatches.add(_alignKey(body, other, axisTag: 'SX'));
          }
          if (dStackX.abs() <= seamBand &&
              (bestDx == null || dStackX.abs() < bestDx.abs())) {
            bestDx = dStackX;
            bestXPartner = other;
            guideX =
                other.position.dx +
                signX * (sizeB.width * 0.5 + kBreathingGap * 0.5);
            bestXIsStackSeam = true;
          }
        }
      }

      if (bestDx != null && bestXPartner != null && guideX != null) {
        _applyCriticallyDampedSnap(
          body: body,
          partner: bestXPartner,
          error: bestDx,
          isHorizontalAxis: true,
          dt: dt,
          boundsFor: boundsFor,
        );
        if (bestDx.abs() < snapEnterPx) {
          final axisTag = bestXIsStackSeam ? 'SX' : 'VX';
          if (body.isDragging) {
            liveDragGuides.add(
              _buildGuideLine(
                a: body,
                b: bestXPartner,
                isVerticalLine: true,
                coord: guideX,
                isSeam: bestXIsStackSeam,
              ),
            );
          }
          _maybeEmitAlignmentGuide(
            a: body,
            b: bestXPartner,
            isVerticalLine: true,
            axisTag: axisTag,
            coord: guideX,
            isSeam: bestXIsStackSeam,
            simClockSec: simClockSec,
          );
        }
      }

      if (bestDy != null && bestYPartner != null && guideY != null) {
        _applyCriticallyDampedSnap(
          body: body,
          partner: bestYPartner,
          error: bestDy,
          isHorizontalAxis: false,
          dt: dt,
          boundsFor: boundsFor,
        );
        if (bestDy.abs() < snapEnterPx) {
          final axisTag = bestYIsStackSeam ? 'SY' : 'HY';
          if (body.isDragging) {
            liveDragGuides.add(
              _buildGuideLine(
                a: body,
                b: bestYPartner,
                isVerticalLine: false,
                coord: guideY,
                isSeam: bestYIsStackSeam,
              ),
            );
          }
          _maybeEmitAlignmentGuide(
            a: body,
            b: bestYPartner,
            isVerticalLine: false,
            axisTag: axisTag,
            coord: guideY,
            isSeam: bestYIsStackSeam,
            simClockSec: simClockSec,
          );
        }
      }
    }

    _latchedAlignKeys.retainAll(retainedLatches);
  }

  /// Groups slow/settled cards belonging to the same vertical column and drives
  /// every card onto a shared `colX` and strictly uniform `8.0dp` vertical
  /// spacing using monotone exponential settle.
  Set<String> _stepUniformColumnTables({
    required List<SkyIslandBody> active,
    required double dt,
    required double band,
    required double seamBand,
    required double snapEnterPx,
    required double snapReleasePx,
    required double simClockSec,
    required Set<String> retainedLatches,
    Rect Function(SkyIslandBody body)? boundsFor,
  }) {
    const kColumnSettleMaxSpeed = 140.0;
    const pitch = SkyIslandBody.compactHeight + kBreathingGap;
    final eligible = active
        .where(
          (b) =>
              !b.isDragging &&
              b.fusionPreheat <= 0.05 &&
              b.velocity.distance < kColumnSettleMaxSpeed &&
              !(isZipActive &&
                  (b.id == _zipLeaderId || isZipManagedNeighbor(b.id))),
        )
        .toList(growable: false);
    if (eligible.length < 2) return const <String>{};

    bool areColumnNeighbors(SkyIslandBody a, SkyIslandBody b) {
      final dx = (a.position.dx - b.position.dx).abs();
      if (dx > band) return false;
      final halfSumH = (a.currentSize.height + b.currentSize.height) * 0.5;
      final gapY = (a.position.dy - b.position.dy).abs() - halfSumH;
      return gapY >= -6.0 && gapY <= kBreathingGap + seamBand;
    }

    final visited = <String>{};
    final solvedIds = <String>{};
    final posLerp = 1.0 - math.exp(-15.0 * dt);
    final velDamp = math.exp(-12.0 * dt);

    for (final seed in eligible) {
      if (!visited.add(seed.id)) continue;
      final queue = <SkyIslandBody>[seed];
      final cluster = <SkyIslandBody>[seed];
      while (queue.isNotEmpty) {
        final cur = queue.removeAt(0);
        for (final other in eligible) {
          if (visited.contains(other.id)) continue;
          if (areColumnNeighbors(cur, other)) {
            visited.add(other.id);
            queue.add(other);
            cluster.add(other);
          }
        }
      }
      if (cluster.length < 2) continue;

      cluster.sort((a, b) => a.position.dy.compareTo(b.position.dy));

      var effectivePitch = pitch;
      if (boundsFor != null) {
        final bounds = boundsFor(cluster.first);
        final availSpan = math.max(0.0, bounds.bottom - bounds.top);
        final rawSpan = (cluster.length - 1) * pitch;
        if (cluster.length > 1 && rawSpan > availSpan) {
          final squeezed = availSpan / (cluster.length - 1);
          if (squeezed < SkyIslandBody.compactHeight + 1.0) {
            for (final b in cluster) {
              solvedIds.add(b.id);
            }
            continue;
          }
          effectivePitch = squeezed;
        }
      }

      var sumX = 0.0;
      var sumBaseY = 0.0;
      for (var i = 0; i < cluster.length; i++) {
        sumX += cluster[i].position.dx;
        sumBaseY += cluster[i].position.dy - i * effectivePitch;
      }
      var colX = sumX / cluster.length;
      var startY = sumBaseY / cluster.length;

      if (boundsFor != null) {
        final bounds = boundsFor(cluster.first);
        colX = colX.clamp(bounds.left, bounds.right).toDouble();
        final span = (cluster.length - 1) * effectivePitch;
        final maxStartY = math.max(bounds.top, bounds.bottom - span);
        startY = startY.clamp(bounds.top, maxStartY).toDouble();
      }

      for (var i = 0; i < cluster.length; i++) {
        final body = cluster[i];
        solvedIds.add(body.id);
        final target = Offset(colX, startY + i * effectivePitch);
        final err = target - body.position;
        if (err.distance < 0.18) {
          body.position = target;
          final nextVx = body.velocity.dx * velDamp;
          final nextVy = body.velocity.dy * velDamp;
          body.velocity = Offset(
            nextVx.abs() < 4.0 ? 0.0 : nextVx,
            nextVy.abs() < 4.0 ? 0.0 : nextVy,
          );
        } else {
          _hasActiveAlignmentMotion = true;
          body.position = Offset(
            body.position.dx + err.dx * posLerp,
            body.position.dy + err.dy * posLerp,
          );
          body.velocity = Offset(
            body.velocity.dx * velDamp,
            body.velocity.dy * velDamp,
          );
        }

        if (i > 0) {
          final prev = cluster[i - 1];
          final dxPair = (body.position.dx - prev.position.dx).abs();
          final gapErr = ((body.position.dy - prev.position.dy) - pitch).abs();
          if (dxPair <= snapReleasePx) {
            retainedLatches.add(_alignKey(body, prev, axisTag: 'VX'));
          }
          if (gapErr <= snapReleasePx) {
            retainedLatches.add(_alignKey(body, prev, axisTag: 'SY'));
          }
          if (dxPair < snapEnterPx) {
            _maybeEmitAlignmentGuide(
              a: body,
              b: prev,
              isVerticalLine: true,
              axisTag: 'VX',
              coord: colX,
              simClockSec: simClockSec,
            );
          }
          if (gapErr < snapEnterPx) {
            _maybeEmitAlignmentGuide(
              a: body,
              b: prev,
              isVerticalLine: false,
              axisTag: 'SY',
              coord: (prev.position.dy + body.position.dy) * 0.5,
              isSeam: true,
              simClockSec: simClockSec,
            );
          }
        }
      }
    }

    return solvedIds;
  }

  void _applyCriticallyDampedSnap({
    required SkyIslandBody body,
    required SkyIslandBody partner,
    required double error,
    required bool isHorizontalAxis,
    required double dt,
    Rect Function(SkyIslandBody body)? boundsFor,
  }) {
    if (body.isDragging) {
      if (!isHorizontalAxis && _zipLeaderId == body.id) return;
      if (error.abs() < 0.25) return;
      final pullRate = error.abs() < 8.0 ? 32.0 : 20.0;
      final nudge = error * math.min(1.0, dt * pullRate);
      body.position = isHorizontalAxis
          ? Offset(body.position.dx + nudge, body.position.dy)
          : Offset(body.position.dx, body.position.dy + nudge);
      return;
    }

    if (partner.isDragging) return;
    final bodySpeed = body.velocity.distance;
    final partnerSpeed = partner.velocity.distance;
    if (bodySpeed < 6.0 && partnerSpeed > 16.0) return;

    final weight = (bodySpeed < 8.0 && partnerSpeed < 8.0) ? 0.5 : 1.0;
    final currentCoord = isHorizontalAxis ? body.position.dx : body.position.dy;
    final rawTarget = currentCoord + error * weight;
    final bounds = boundsFor?.call(body);
    final clampedTarget = bounds == null
        ? rawTarget
        : (isHorizontalAxis
              ? rawTarget.clamp(bounds.left, bounds.right).toDouble()
              : rawTarget.clamp(bounds.top, bounds.bottom).toDouble());
    final effectiveErr = clampedTarget - currentCoord;
    final velDamp = math.exp(-16.0 * dt);

    if (effectiveErr.abs() < 0.25) {
      body.position = isHorizontalAxis
          ? Offset(clampedTarget, body.position.dy)
          : Offset(body.position.dx, clampedTarget);
    } else {
      _hasActiveAlignmentMotion = true;
      final posLerp = 1.0 - math.exp(-15.0 * dt);
      final nextCoord = currentCoord + effectiveErr * posLerp;
      body.position = isHorizontalAxis
          ? Offset(nextCoord, body.position.dy)
          : Offset(body.position.dx, nextCoord);
    }

    if (isHorizontalAxis) {
      final nextVx = body.velocity.dx * velDamp;
      body.velocity = Offset(
        nextVx.abs() < 4.0 ? 0.0 : nextVx,
        body.velocity.dy,
      );
    } else {
      final nextVy = body.velocity.dy * velDamp;
      body.velocity = Offset(
        body.velocity.dx,
        nextVy.abs() < 4.0 ? 0.0 : nextVy,
      );
    }
  }

  AlignmentGuideLine _buildGuideLine({
    required SkyIslandBody a,
    required SkyIslandBody b,
    required bool isVerticalLine,
    required double coord,
    bool isSeam = false,
  }) {
    if (isVerticalLine) {
      if (isSeam) {
        final midY = (a.position.dy + b.position.dy) * 0.5;
        final halfH = SkyIslandBody.compactHeight * 0.55;
        return AlignmentGuideLine(
          start: Offset(coord, midY - halfH),
          end: Offset(coord, midY + halfH),
          color: warmAccent,
          durationSec: 0.34,
        );
      }
      final minY =
          math.min(a.position.dy, b.position.dy) -
          SkyIslandBody.compactHeight * 0.5 -
          10.0;
      final maxY =
          math.max(a.position.dy, b.position.dy) +
          SkyIslandBody.compactHeight * 0.5 +
          10.0;
      return AlignmentGuideLine(
        start: Offset(coord, minY),
        end: Offset(coord, maxY),
        color: warmAccent,
        durationSec: 0.34,
      );
    }
    if (isSeam) {
      final left = math.max(
        a.position.dx - a.currentSize.width * 0.45,
        b.position.dx - b.currentSize.width * 0.45,
      );
      final right = math.min(
        a.position.dx + a.currentSize.width * 0.45,
        b.position.dx + b.currentSize.width * 0.45,
      );
      return AlignmentGuideLine(
        start: Offset(math.min(left, right) - 6.0, coord),
        end: Offset(math.max(left, right) + 6.0, coord),
        color: warmAccent,
        durationSec: 0.34,
      );
    }
    final maxHalfW = math.max(a.compactWidth, b.compactWidth) * 0.5;
    final minX = math.min(a.position.dx, b.position.dx) - maxHalfW - 10.0;
    final maxX = math.max(a.position.dx, b.position.dx) + maxHalfW + 10.0;
    return AlignmentGuideLine(
      start: Offset(minX, coord),
      end: Offset(maxX, coord),
      color: warmAccent,
      durationSec: 0.34,
    );
  }

  String _alignKey(
    SkyIslandBody a,
    SkyIslandBody b, {
    required String axisTag,
  }) {
    final pair = a.id.compareTo(b.id) < 0 ? '${a.id}|${b.id}' : '${b.id}|${a.id}';
    return '$axisTag:$pair';
  }

  void _maybeEmitAlignmentGuide({
    required SkyIslandBody a,
    required SkyIslandBody b,
    required bool isVerticalLine,
    required String axisTag,
    required double coord,
    required double simClockSec,
    bool isSeam = false,
  }) {
    final key = _alignKey(a, b, axisTag: axisTag);
    if (!_latchedAlignKeys.add(key)) return;
    final last = _lastSnapFlashSec[key] ?? -10.0;
    if ((simClockSec - last) < 0.45) return;
    _lastSnapFlashSec[key] = simClockSec;

    guides.add(
      _buildGuideLine(
        a: a,
        b: b,
        isVerticalLine: isVerticalLine,
        coord: coord,
        isSeam: isSeam,
      ),
    );
    if (hapticsEnabled) {
      unawaited(HapticFeedback.selectionClick());
    }
  }
}
