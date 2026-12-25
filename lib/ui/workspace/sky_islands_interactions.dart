import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_islands_engine.dart';
import 'sky_islands_models.dart';

/// Result of attempting to merge two floating bodies via slow-drag overlap
/// release.
enum FusionAttemptResult {
  none,
  fused,
  blockedOverCap,
}

/// Callback fired whenever two capsules/groups fuse into a single rigid body.
typedef FusionCompleteHandler = void Function(SkyIslandBody merged);

/// Callback fired when a fusion attempt exceeds [kMaxFusionGroupSize] = 6 and
/// triggers Pauli-exclusion repulsion.
typedef FusionBlockedHandler = void Function(Offset midpoint);

/// Pure 2D workspace interaction solver handling:
/// 1. Slow-drag overlap preheat (`~180ms`) and release fusion for free cards.
/// 2. Calm matte-tile pairwise separation (zero surprise smash-fusion).
/// 3. Zip-compress multi-card fusion and Pauli-exclusion hard cap at `6`
///    (single silent latched `mediumImpact`, zero text popup).
/// 4. Accordion expand + overcrowded silent elevation (zero spasms).
/// 5. Fission helpers: single-member extraction with head re-keying and neat
///    vertical column Unzip (`scatterGroup`).
final class SkyIslandsInteractionSolver {
  SkyIslandsInteractionSolver({
    required this.islands,
    required this.guides,
    required this.hints,
    required this.warmAccent,
    required this.onEmitWave,
    this.onFused,
    this.onFusionBlocked,
    this.hapticsEnabled = true,
  });

  static const double kBreathingGap = 8.0;
  static const double kOverlapPreheatSec = 0.18;
  static const double kOverlapMaxDragSpeed = 360.0;
  static const double kElasticRestitution = 0.32;
  static const double kPauliRepulsionSpeed = 460.0;

  final List<SkyIslandBody> islands;
  final List<AlignmentGuideLine> guides;
  final List<FloatingPhysicsHint> hints;
  Color warmAccent;
  final HorizonWaveEmitter onEmitWave;
  final FusionCompleteHandler? onFused;
  final FusionBlockedHandler? onFusionBlocked;
  final bool hapticsEnabled;

  // Slow-drag overlap preheat tracker.
  String? _preheatDraggedId;
  String? _preheatTargetId;
  double _preheatElapsedSec = 0.0;
  bool _preheatArmedTicked = false;
  final Set<String> _overCapLatchedTargets = <String>{};

  // Accordion expand/collapse state: saves clean pre-expand anchor positions
  // of both the expanded card and any column neighbors gently pushed apart.
  String? _expandedId;
  final Map<String, Offset> _expandSavedAnchors = <String, Offset>{};

  String? get armedOverlapTargetId =>
      _preheatElapsedSec >= kOverlapPreheatSec ? _preheatTargetId : null;

  bool isExpandManaged(String id) =>
      _expandedId != null && _expandSavedAnchors.containsKey(id);

  bool get hasExpandedIsland => _expandedId != null;

  void resetDragOverlap() {
    _preheatDraggedId = null;
    _preheatTargetId = null;
    _preheatElapsedSec = 0.0;
    _preheatArmedTicked = false;
    _overCapLatchedTargets.clear();
    for (final body in islands) {
      body.fusionPreheat = 0.0;
    }
  }

  /// Advances ephemeral visual timers (`guides`, `hints`, cooldowns) once per
  /// display frame (`dt`).
  void stepTimers(double dt) {
    for (var i = guides.length - 1; i >= 0; i--) {
      guides[i].elapsedSec += dt;
      if (guides[i].isDone) guides.removeAt(i);
    }
    for (var i = hints.length - 1; i >= 0; i--) {
      hints[i].elapsedSec += dt;
      if (hints[i].isDone) hints.removeAt(i);
    }
    for (final island in islands) {
      if (island.collisionCooldownSec > 0.0) {
        island.collisionCooldownSec = math.max(
          0.0,
          island.collisionCooldownSec - dt,
        );
      }
      if (island.fusionBlockFlashSec > 0.0) {
        island.fusionBlockFlashSec = math.max(
          0.0,
          island.fusionBlockFlashSec - dt,
        );
      }
    }
  }

  /// Evaluates slow-drag overlap preheat (`~180ms`) while a capsule is actively
  /// dragged by finger. Fast pass-over resets immediately and never misfires.
  void stepDragOverlapPreheat({
    required double dt,
    required SkyPhysicsTuning tuning,
    required double simClockSec,
    bool zipActive = false,
  }) {
    if (zipActive) {
      if (_preheatDraggedId != null || _overCapLatchedTargets.isNotEmpty) {
        _preheatDraggedId = null;
        _preheatTargetId = null;
        _preheatElapsedSec = 0.0;
        _preheatArmedTicked = false;
        _overCapLatchedTargets.clear();
      }
      return;
    }

    SkyIslandBody? dragged;
    for (final body in islands) {
      if (body.isDragging && !body.isAbsorbing) {
        dragged = body;
        break;
      }
    }
    if (dragged == null) {
      if (_preheatDraggedId != null || _overCapLatchedTargets.isNotEmpty) {
        resetDragOverlap();
      }
      return;
    }

    // Release an over-cap latch strictly after the dragged card separates
    // cleanly (`overlap < 0.10`), so holding a card over a full (6-card) group
    // vibrates once and never loops.
    if (_overCapLatchedTargets.isNotEmpty) {
      _overCapLatchedTargets.removeWhere((targetId) {
        SkyIslandBody? target;
        for (final body in islands) {
          if (body.id == targetId && !body.isAbsorbing) {
            target = body;
            break;
          }
        }
        return target == null || _overlapScore(dragged!, target) < 0.10;
      });
    }

    // Fast sweeping pass-over must never trigger preheat.
    if (dragged.velocity.distance > kOverlapMaxDragSpeed) {
      _clearPreheatKeepDragged(dragged.id);
      return;
    }

    SkyIslandBody? bestTarget;
    var bestOverlapScore = 0.0;
    for (final other in islands) {
      if (identical(other, dragged) ||
          other.isAbsorbing ||
          other.isDragging ||
          other.isExpanded ||
          other.collisionCooldownSec > 0.0 ||
          _overCapLatchedTargets.contains(other.id)) {
        continue;
      }
      final score = _overlapScore(dragged, other);
      if (score > bestOverlapScore) {
        bestOverlapScore = score;
        bestTarget = other;
      }
    }

    if (bestTarget == null || bestOverlapScore < 0.28) {
      _clearPreheatKeepDragged(dragged.id);
      return;
    }

    if (_preheatDraggedId != dragged.id || _preheatTargetId != bestTarget.id) {
      _clearPreheatKeepDragged(dragged.id);
      _preheatDraggedId = dragged.id;
      _preheatTargetId = bestTarget.id;
      _preheatElapsedSec = 0.0;
      _preheatArmedTicked = false;
    }

    _preheatElapsedSec += dt;
    final norm = (_preheatElapsedSec / kOverlapPreheatSec).clamp(0.0, 1.0);
    for (final body in islands) {
      if (identical(body, dragged) || identical(body, bestTarget)) {
        body.fusionPreheat = norm;
      } else {
        body.fusionPreheat = 0.0;
      }
    }

    if (_preheatElapsedSec >= kOverlapPreheatSec) {
      final combined = dragged.groupSize + bestTarget.groupSize;
      if (combined > SkyIslandBody.maxGroupSize) {
        if (_overCapLatchedTargets.add(bestTarget.id)) {
          _clearPreheatKeepDragged(dragged.id);
          _applyPauliExclusion(
            dragged,
            bestTarget,
            pushA: false,
            pushB: true,
          );
        }
      } else if (!_preheatArmedTicked) {
        _preheatArmedTicked = true;
        if (hapticsEnabled) {
          unawaited(HapticFeedback.selectionClick());
        }
      }
    }
  }

  /// Called when the user releases a dragged capsule. If slow-drag overlap
  /// preheat completed (`>= 180ms`), fuses the pair (or repels if `> 6`).
  FusionAttemptResult resolveDragReleaseFusion({
    required SkyIslandBody dragged,
    required Offset releaseVelocity,
  }) {
    final targetId = _preheatDraggedId == dragged.id ? _preheatTargetId : null;
    final elapsed = _preheatElapsedSec;
    final alreadyLatched =
        targetId != null && _overCapLatchedTargets.contains(targetId);
    resetDragOverlap();

    if (alreadyLatched || targetId == null || elapsed < kOverlapPreheatSec) {
      return FusionAttemptResult.none;
    }
    if (releaseVelocity.distance > 420.0) {
      return FusionAttemptResult.none;
    }

    SkyIslandBody? target;
    for (final body in islands) {
      if (body.id == targetId && !body.isAbsorbing) {
        target = body;
        break;
      }
    }
    if (target == null || _overlapScore(dragged, target) < 0.16) {
      return FusionAttemptResult.none;
    }

    if (dragged.groupSize + target.groupSize > SkyIslandBody.maxGroupSize) {
      _applyPauliExclusion(dragged, target);
      return FusionAttemptResult.blockedOverCap;
    }

    final merged = fuseIslands(target, dragged);
    onFused?.call(merged);
    return FusionAttemptResult.fused;
  }

  /// Substepped calm matte-tile pairwise collision separation for gliding
  /// non-dragged collapsed bodies. Expanded inspection sheets and active Zip
  /// targets are strictly excluded.
  void stepPairwiseCollisions({
    required double dt,
    required SkyPhysicsTuning tuning,
    bool Function(String id)? isZipManaged,
  }) {
    final active = islands
        .where(
          (i) =>
              !i.isAbsorbing &&
              !i.isDragging &&
              !i.isExpanded &&
              i.collisionCooldownSec <= 0 &&
              !(isZipManaged?.call(i.id) ?? false),
        )
        .toList(growable: false);
    if (active.length < 2) return;

    for (var i = 0; i < active.length; i++) {
      final a = active[i];
      for (var j = i + 1; j < active.length; j++) {
        final b = active[j];

        final sizeA = a.currentSize;
        final sizeB = b.currentSize;
        final halfSumW = (sizeA.width + sizeB.width) * 0.5;
        final halfSumH = (sizeA.height + sizeB.height) * 0.5;
        final delta = b.position - a.position;
        final overlapX = halfSumW - delta.dx.abs();
        final overlapY = halfSumH - delta.dy.abs();
        if (overlapX <= 0.0 || overlapY <= 0.0) continue;

        late final Offset normal;
        late final double penetration;
        if (overlapX < overlapY) {
          normal = Offset(delta.dx >= 0.0 ? 1.0 : -1.0, 0.0);
          penetration = overlapX;
        } else {
          normal = Offset(0.0, delta.dy >= 0.0 ? 1.0 : -1.0);
          penetration = overlapY;
        }

        final relVel = a.velocity - b.velocity;
        final relSpeed = relVel.distance;
        final closingSpeed = relVel.dx * normal.dx + relVel.dy * normal.dy;

        final mA = a.groupSize.toDouble();
        final mB = b.groupSize.toDouble();
        final invMA = 1.0 / mA;
        final invMB = 1.0 / mB;
        final invSum = invMA + invMB;

        final sep =
            penetration + (relSpeed < 120.0 ? kBreathingGap * 0.35 : 0.6);
        a.position -= normal * (sep * (invMA / invSum));
        b.position += normal * (sep * (invMB / invSum));

        if (closingSpeed > 0.0) {
          final jImpulse =
              (1.0 + kElasticRestitution) * closingSpeed / invSum;
          a.velocity -= normal * (jImpulse * invMA);
          b.velocity += normal * (jImpulse * invMB);
        }
      }
    }
  }

  /// Compresses an ordered list of aligned column bodies into a single `×N`
  /// compact fused group at [targetCenter], preserving exact top-to-bottom
  /// reading order and enforcing [SkyIslandBody.maxGroupSize] = 6.
  SkyIslandBody fuseMultipleIslands(
    List<SkyIslandBody> ordered, {
    required Offset targetCenter,
  }) {
    final host = ordered.first;
    for (var i = 1; i < ordered.length; i++) {
      final absorbed = ordered[i];
      for (final member in absorbed.members) {
        if (host.members.length >= SkyIslandBody.maxGroupSize) break;
        if (!host.containsCardId(member.id)) {
          host.members.add(member);
        }
      }
      islands.remove(absorbed);
    }
    host
      ..id = host.members.first.id
      ..position = targetCenter
      ..velocity = Offset.zero
      ..isDragging = false
      ..isExpanded = false
      ..fusionPreheat = 0.0
      ..scale = 1.10
      ..scaleVelocity = -2.4
      ..collisionCooldownSec = 0.24;

    onEmitWave(
      host.position,
      warmAccent,
      startRadius: 20.0,
      maxRadius: 62.0,
      durationSec: 0.44,
    );
    if (hapticsEnabled) {
      unawaited(HapticFeedback.mediumImpact());
    }
    onFused?.call(host);
    return host;
  }

  /// Merges [absorbed] into [host] in-place, removing [absorbed] from [islands],
  /// conserving momentum with gentle absorption damping, and emitting a fusion
  /// pulse ring + haptic.
  SkyIslandBody fuseIslands(SkyIslandBody host, SkyIslandBody absorbed) {
    final mHost = host.groupSize.toDouble();
    final mAbs = absorbed.groupSize.toDouble();
    final totalMass = mHost + mAbs;

    for (final member in absorbed.members) {
      if (host.members.length >= SkyIslandBody.maxGroupSize) break;
      if (!host.containsCardId(member.id)) {
        host.members.add(member);
      }
    }

    host.position = Offset(
      (host.position.dx * mHost + absorbed.position.dx * mAbs) / totalMass,
      (host.position.dy * mHost + absorbed.position.dy * mAbs) / totalMass,
    );
    host.velocity = Offset(
      ((host.velocity.dx * mHost + absorbed.velocity.dx * mAbs) / totalMass) *
          0.55,
      ((host.velocity.dy * mHost + absorbed.velocity.dy * mAbs) / totalMass) *
          0.55,
    );
    host
      ..isDragging = false
      ..isExpanded = false
      ..fusionPreheat = 0.0
      ..scale = 1.09
      ..scaleVelocity = -2.2
      ..collisionCooldownSec = 0.20;

    islands.remove(absorbed);

    onEmitWave(
      host.position,
      warmAccent,
      startRadius: 18.0,
      maxRadius: 56.0,
      durationSec: 0.42,
    );
    if (hapticsEnabled) {
      unawaited(HapticFeedback.mediumImpact());
    }
    return host;
  }

  /// Extracts a single [memberId] from a fused [group] into an independent
  /// floating capsule beside/below it. Updates `group.id` if the head member
  /// was extracted so every active `SkyIslandBody` keeps a strictly unique ID.
  SkyIslandBody? extractMemberFromGroup({
    required SkyIslandBody group,
    required String memberId,
    required int nextZOrder,
    double horizontalDirection = 0.0,
    Size? stageSize,
  }) {
    if (!group.isGroup) return null;
    final idx = group.members.indexWhere((m) => m.id == memberId);
    if (idx < 0) return null;

    final oldGroupId = group.id;
    final removed = group.members.removeAt(idx);
    if (group.members.isNotEmpty) {
      group.id = group.members.first.id;
      if (oldGroupId != group.id) {
        final saved = _expandSavedAnchors.remove(oldGroupId);
        if (saved != null) {
          _expandSavedAnchors[group.id] = saved;
        }
        if (_expandedId == oldGroupId) {
          _expandedId = group.id;
        }
      }
    }

    final double dir;
    if (horizontalDirection.abs() > 0.1) {
      dir = horizontalDirection >= 0.0 ? 1.0 : -1.0;
    } else if (stageSize != null && !stageSize.isEmpty) {
      dir = group.position.dx > stageSize.width * 0.5 ? -1.0 : 1.0;
    } else {
      dir = 1.0;
    }

    final groupSizeBeforeCollapse = group.currentSize;
    final expandedBottom =
        group.position.dy -
        SkyIslandBody.compactHeight * 0.5 +
        groupSizeBeforeCollapse.height;
    final spawnY = (expandedBottom + 26.0)
        .clamp(
          110.0,
          stageSize != null && !stageSize.isEmpty
              ? math.max(140.0, stageSize.height - 150.0)
              : 620.0,
        )
        .toDouble();
    final spawnX = (group.position.dx + dir * 42.0)
        .clamp(
          110.0,
          stageSize != null && !stageSize.isEmpty
              ? math.max(120.0, stageSize.width - 110.0)
              : 280.0,
        )
        .toDouble();
    final spawnPos = Offset(spawnX, spawnY);

    final width = stageSize != null && !stageSize.isEmpty
        ? SkyIslandBody.compactWidthForViewport(stageSize.width)
        : group.compactWidth;

    final extracted = SkyIslandBody(
      id: removed.id,
      card: removed,
      position: spawnPos,
      velocity: Offset(dir * 210.0, 130.0),
      zOrder: nextZOrder,
      compactWidth: width,
    )
      ..scale = 0.72
      ..scaleVelocity = 4.6
      ..collisionCooldownSec = 0.42;

    group
      ..collisionCooldownSec = 0.42
      ..velocity = Offset.zero;
    if (!group.isGroup) {
      group.isExpanded = false;
    }

    islands.add(extracted);
    onEmitWave(
      spawnPos,
      warmAccent,
      startRadius: 14.0,
      maxRadius: 42.0,
      durationSec: 0.38,
    );
    if (hapticsEnabled) {
      unawaited(HapticFeedback.lightImpact());
    }
    return extracted;
  }

  void onIslandGrabbed(SkyIslandBody leader) {
    leader.smoothTarget = null;
    if (_expandedId == leader.id) {
      _expandSavedAnchors.remove(leader.id);
      collapseAllExpanded(animateRestore: true);
    } else if (_expandSavedAnchors.containsKey(leader.id)) {
      _expandSavedAnchors.remove(leader.id);
    }
  }

  /// Toggles [target] expanded/collapsed using a **zero-jitter Accordion
  /// Push-Apart**: cards below [target] in the same column glide smoothly down
  /// (`8dp` gap, zero occlusion) and glide right back when collapsed.
  void toggleExpandedIsland(
    SkyIslandBody target, {
    required Size stageSize,
    required EdgeInsets safePadding,
    required Rect Function(SkyIslandBody) boundsFor,
  }) {
    if (target.isAbsorbing) return;
    final opening = !target.isExpanded;
    if (!opening) {
      collapseAllExpanded(animateRestore: true);
      return;
    }

    if (_expandedId != null && _expandedId != target.id) {
      for (final other in islands) {
        if (other.isExpanded) {
          other
            ..isExpanded = false
            ..velocity = Offset.zero;
        }
      }
      final prevAnchors = Map<String, Offset>.of(_expandSavedAnchors);
      _expandedId = null;
      _expandSavedAnchors.clear();
      for (final entry in prevAnchors.entries) {
        for (final b in islands) {
          if (b.id == entry.key && !b.isAbsorbing && !b.isDragging) {
            b.smoothTarget = entry.value;
            _expandSavedAnchors[entry.key] = entry.value;
          }
        }
      }
    }

    _expandedId = target.id;
    target
      ..isExpanded = true
      ..velocity = Offset.zero;
    _layoutExpandedAccordion(
      target,
      stageSize: stageSize,
      safePadding: safePadding,
      boundsFor: boundsFor,
    );
  }

  /// Recomputes Accordion Push-Apart when an expanded group's height changes.
  void refreshExpandedLayout({
    required Size stageSize,
    required EdgeInsets safePadding,
    required Rect Function(SkyIslandBody) boundsFor,
  }) {
    final expId = _expandedId;
    if (expId == null) return;
    SkyIslandBody? expanded;
    for (final b in islands) {
      if (b.isExpanded) {
        expanded = b;
        break;
      }
    }
    if (expanded == null) {
      collapseAllExpanded(animateRestore: true);
      return;
    }
    if (expanded.id != expId) {
      final saved = _expandSavedAnchors.remove(expId);
      if (saved != null) _expandSavedAnchors[expanded.id] = saved;
      _expandedId = expanded.id;
    }
    _layoutExpandedAccordion(
      expanded,
      stageSize: stageSize,
      safePadding: safePadding,
      boundsFor: boundsFor,
    );
  }

  /// Smoothly collapses any expanded card and glides all pushed-apart column
  /// neighbors right back to their exact pre-expand slots (zero jitter).
  bool collapseAllExpanded({bool animateRestore = true}) {
    var changed = _expandedId != null;
    for (final b in islands) {
      if (b.isExpanded) {
        b
          ..isExpanded = false
          ..velocity = Offset.zero
          ..collisionCooldownSec = math.max(b.collisionCooldownSec, 0.28);
        changed = true;
      }
    }
    if (animateRestore && _expandSavedAnchors.isNotEmpty) {
      for (final entry in _expandSavedAnchors.entries) {
        for (final b in islands) {
          if (b.id == entry.key && !b.isAbsorbing && !b.isDragging) {
            b
              ..smoothTarget = entry.value
              ..velocity = Offset.zero
              ..collisionCooldownSec = math.max(b.collisionCooldownSec, 0.26);
          }
        }
      }
    } else if (!animateRestore) {
      for (final b in islands) {
        if (_expandSavedAnchors.containsKey(b.id)) {
          b.smoothTarget = null;
        }
      }
    }
    _expandedId = null;
    _expandSavedAnchors.clear();
    return changed;
  }

  void _layoutExpandedAccordion(
    SkyIslandBody expanded, {
    required Size stageSize,
    required EdgeInsets safePadding,
    required Rect Function(SkyIslandBody) boundsFor,
  }) {
    final anchor = _expandSavedAnchors.putIfAbsent(
      expanded.id,
      () => expanded.smoothTarget ?? expanded.position,
    );
    const pillHalfH = SkyIslandBody.compactHeight * 0.5;
    final compactW = expanded.compactWidth;

    final Offset targetExpPos;
    final double topLimit;
    final double bottomLimit;
    if (!stageSize.isEmpty) {
      final expBounds = boundsFor(expanded);
      targetExpPos = Offset(
        anchor.dx.clamp(expBounds.left, expBounds.right).toDouble(),
        anchor.dy.clamp(expBounds.top, expBounds.bottom).toDouble(),
      );
      topLimit = expBounds.top;
      bottomLimit = math.max(
        topLimit + 12.0,
        expBounds.bottom + (expanded.currentSize.height - SkyIslandBody.compactHeight),
      );
    } else {
      targetExpPos = anchor;
      topLimit = 80.0;
      bottomLimit = 720.0;
    }

    expanded
      ..smoothTarget = targetExpPos
      ..velocity = Offset.zero;

    final above = <SkyIslandBody>[];
    final below = <SkyIslandBody>[];
    for (final b in islands) {
      if (identical(b, expanded) ||
          b.isAbsorbing ||
          b.isDragging ||
          b.isExpanded) {
        continue;
      }
      final cleanPos = _expandSavedAnchors[b.id] ?? b.smoothTarget ?? b.position;
      if ((cleanPos.dx - anchor.dx).abs() > compactW * 0.82) {
        continue;
      }
      _expandSavedAnchors.putIfAbsent(b.id, () => cleanPos);
      if (cleanPos.dy >= anchor.dy) {
        below.add(b);
      } else {
        above.add(b);
      }
    }

    below.sort(
      (a, b) => _expandSavedAnchors[a.id]!.dy.compareTo(
        _expandSavedAnchors[b.id]!.dy,
      ),
    );
    above.sort(
      (a, b) => _expandSavedAnchors[b.id]!.dy.compareTo(
        _expandSavedAnchors[a.id]!.dy,
      ),
    );

    final expandedH = expanded.currentSize.height;
    final belowH =
        below.length * (SkyIslandBody.compactHeight + kBreathingGap);
    final aboveH =
        above.length * (SkyIslandBody.compactHeight + kBreathingGap);
    final neededH = expandedH + belowH + aboveH;
    final availH = math.max(
      expandedH,
      (bottomLimit - topLimit) + SkyIslandBody.compactHeight,
    );

    // If the column is overcrowded (`neededH > availH`, e.g. 12-15 cards),
    // elevate the expanded inspection sheet cleanly on top and keep every
    // neighbor rock-steady in place instead of crushing cards into bottomLimit.
    if (neededH > availH + 2.0) {
      expanded
        ..smoothTarget = targetExpPos
        ..velocity = Offset.zero;
      for (final n in <SkyIslandBody>[...above, ...below]) {
        final cleanPos = _expandSavedAnchors[n.id]!;
        n
          ..smoothTarget = cleanPos
          ..velocity = Offset.zero;
      }
      return;
    }

    final minExpCenterY = topLimit + aboveH;
    final maxExpCenterY = math.max(
      minExpCenterY,
      bottomLimit + pillHalfH - expandedH - belowH + pillHalfH,
    );
    final fittedExpPos = Offset(
      targetExpPos.dx,
      targetExpPos.dy.clamp(minExpCenterY, maxExpCenterY).toDouble(),
    );
    expanded
      ..smoothTarget = fittedExpPos
      ..velocity = Offset.zero;

    final expandedBottom = fittedExpPos.dy - pillHalfH + expandedH;
    var cursorTop = expandedBottom + kBreathingGap;
    for (final n in below) {
      final halfH = n.currentSize.height * 0.5;
      final cleanPos = _expandSavedAnchors[n.id]!;
      final pushedY = math
          .max(cleanPos.dy, cursorTop + halfH)
          .clamp(topLimit, bottomLimit)
          .toDouble();
      n
        ..smoothTarget = Offset(cleanPos.dx, pushedY)
        ..velocity = Offset.zero;
      cursorTop = pushedY + halfH + kBreathingGap;
    }

    var cursorBottom = fittedExpPos.dy - pillHalfH - kBreathingGap;
    for (final n in above) {
      final halfH = n.currentSize.height * 0.5;
      final cleanPos = _expandSavedAnchors[n.id]!;
      final pushedY = math
          .min(cleanPos.dy, cursorBottom - halfH)
          .clamp(topLimit, bottomLimit)
          .toDouble();
      n
        ..smoothTarget = Offset(cleanPos.dx, pushedY)
        ..velocity = Offset.zero;
      cursorBottom = pushedY - halfH - kBreathingGap;
    }
  }

  /// Unzips a fused [group] cleanly back into a neat, `8dp`-spaced vertical
  /// column list in exact reading order (symmetrical inverse of Zip-Compress).
  List<SkyIslandBody> scatterGroup({
    required SkyIslandBody group,
    required int Function() allocateZOrder,
    Size? stageSize,
    EdgeInsets safePadding = EdgeInsets.zero,
    double? bottomDockHeight,
  }) {
    if (!group.isGroup) return <SkyIslandBody>[group];
    if (_expandedId == group.id) {
      _expandSavedAnchors.remove(group.id);
      collapseAllExpanded(animateRestore: false);
    }
    final origin = group.position;
    final items = List<WorkspaceCardItem>.of(group.members);
    final cardW = stageSize != null && !stageSize.isEmpty
        ? SkyIslandBody.compactWidthForViewport(stageSize.width)
        : group.compactWidth;
    islands.remove(group);

    final count = items.length;
    const pitch = SkyIslandBody.compactHeight + kBreathingGap;
    const pillHalfH = SkyIslandBody.compactHeight * 0.5;

    final double colX;
    final double firstY;
    if (stageSize != null && !stageSize.isEmpty) {
      final halfW = cardW * 0.5 + 8.0;
      final minX = math.min(halfW, stageSize.width * 0.45);
      final maxX = math.max(minX + 12.0, stageSize.width - halfW);
      colX = origin.dx.clamp(minX, maxX).toDouble();

      final topLimit = safePadding.top + 68.0 + pillHalfH + 8.0;
      final bottomMargin =
          bottomDockHeight != null && bottomDockHeight > 0.0
          ? bottomDockHeight + 10.0
          : safePadding.bottom + 84.0;
      final bottomLimit = math.max(
        topLimit + 12.0,
        stageSize.height - bottomMargin - pillHalfH,
      );
      final span = (count - 1) * pitch;
      final maxFirstY = math.max(topLimit, bottomLimit - span);
      firstY = origin.dy.clamp(topLimit, maxFirstY).toDouble();
    } else {
      colX = origin.dx;
      firstY = origin.dy;
    }

    final spawned = <SkyIslandBody>[];
    for (var i = 0; i < count; i++) {
      final target = Offset(colX, firstY + i * pitch);
      final body = SkyIslandBody(
        id: items[i].id,
        card: items[i],
        position: origin,
        velocity: Offset.zero,
        zOrder: allocateZOrder(),
        compactWidth: cardW,
      )
        ..scale = 0.88
        ..scaleVelocity = 3.2
        ..smoothTarget = target
        ..collisionCooldownSec = 0.34;
      islands.add(body);
      spawned.add(body);
    }

    onEmitWave(
      origin,
      warmAccent,
      startRadius: 16.0,
      maxRadius: 58.0,
      durationSec: 0.40,
    );
    if (hapticsEnabled) {
      unawaited(HapticFeedback.mediumImpact());
    }
    return spawned;
  }

  void _applyPauliExclusion(
    SkyIslandBody a,
    SkyIslandBody b, {
    Offset? normalOverride,
    bool pushA = true,
    bool pushB = true,
  }) {
    final diff = b.position - a.position;
    final dir = normalOverride ??
        (diff.distance > 1.0 ? diff / diff.distance : const Offset(1.0, 0.0));
    final midpoint = Offset(
      (a.position.dx + b.position.dx) * 0.5,
      (a.position.dy + b.position.dy) * 0.5,
    );

    if (pushA) {
      a.position -= dir * 14.0;
      a.velocity = -dir * kPauliRepulsionSpeed;
    }
    if (pushB) {
      b.position += dir * 14.0;
      b.velocity = dir * kPauliRepulsionSpeed;
    }
    a
      ..collisionCooldownSec = 0.24
      ..fusionBlockFlashSec = 0.38
      ..fusionPreheat = 0.0;
    b
      ..collisionCooldownSec = 0.24
      ..fusionBlockFlashSec = 0.38
      ..fusionPreheat = 0.0;

    onEmitWave(
      midpoint,
      const Color(0xFFE09F7D),
      startRadius: 12.0,
      maxRadius: 48.0,
      durationSec: 0.34,
    );
    onFusionBlocked?.call(midpoint);

    if (hapticsEnabled) {
      unawaited(HapticFeedback.mediumImpact());
    }
  }

  void _clearPreheatKeepDragged(String draggedId) {
    _preheatDraggedId = null;
    _preheatTargetId = null;
    _preheatElapsedSec = 0.0;
    _preheatArmedTicked = false;
    for (final body in islands) {
      if (body.fusionPreheat > 0.0) {
        body.fusionPreheat = 0.0;
      }
    }
  }

  double _overlapScore(SkyIslandBody a, SkyIslandBody b) {
    final sA = a.currentSize;
    final sB = b.currentSize;
    final rA = Rect.fromCenter(
      center: a.position,
      width: sA.width,
      height: sA.height,
    );
    final rB = Rect.fromCenter(
      center: b.position,
      width: sB.width,
      height: sB.height,
    );
    final inter = rA.intersect(rB);
    if (inter.isEmpty) return 0.0;
    final minArea = math.min(sA.width * sA.height, sB.width * sB.height);
    if (minArea <= 0.0) return 0.0;
    return (inter.width * inter.height) / minArea;
  }
}
