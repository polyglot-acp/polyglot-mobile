import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../state/singularity_workspace_controller.dart';

export '../../state/singularity_workspace_controller.dart';

/// Tunable 2D orbital and damped-spring physics constants for the spatial
/// workspace. Defaults match the real-device calibrated matte-desk profile.
@immutable
final class SkyPhysicsTuning {
  const SkyPhysicsTuning({
    this.stiffness = 380.0,
    this.dampingRatio = 0.84,
    this.surfaceFriction = 6.2,
    this.gravityStrength = 6.2,
    this.captureBand = 132.0,
    this.fieldReach = 340.0,
    this.affinityBand = 34.0,
  });

  static const SkyPhysicsTuning defaults = SkyPhysicsTuning();

  /// Spring stiffness `k` driving wall rebounds and scale/pulse springs.
  final double stiffness;

  /// Normalized damping ratio `zeta` (`< 1` crisp spring, `1` critical).
  final double dampingRatio;

  /// Matte-workspace viscous surface friction (`1/s`). Higher values make
  /// tossed capsules settle rapidly like weighted magnetic tiles on felt.
  final double surfaceFriction;

  /// Dimensionless gravity constant multiplier (`G = gravityStrength * 1e5`).
  final double gravityStrength;

  /// Thickness (dp) of the inner capture band outside the giant horizon rim.
  final double captureBand;

  /// Outer gravitational influence reach (dp) outside the giant horizon rim.
  final double fieldReach;

  /// Edge/center and vertical stack-seam snap window (dp) for list alignment.
  final double affinityBand;

  /// Derived viscous damping coefficient `c = 2 * zeta * sqrt(k * m)` (`m = 1`).
  double get damping => 2.0 * dampingRatio * math.sqrt(stiffness);

  SkyPhysicsTuning copyWith({
    double? stiffness,
    double? dampingRatio,
    double? surfaceFriction,
    double? gravityStrength,
    double? captureBand,
    double? fieldReach,
    double? affinityBand,
  }) => SkyPhysicsTuning(
    stiffness: stiffness ?? this.stiffness,
    dampingRatio: dampingRatio ?? this.dampingRatio,
    surfaceFriction: surfaceFriction ?? this.surfaceFriction,
    gravityStrength: gravityStrength ?? this.gravityStrength,
    captureBand: captureBand ?? this.captureBand,
    fieldReach: fieldReach ?? this.fieldReach,
    affinityBand: affinityBand ?? this.affinityBand,
  );
}

/// Instantaneous gravitational and tidal field sample at a point in stage space.
@immutable
final class TidalFieldSample {
  const TidalFieldSample({
    required this.acceleration,
    required this.quadrantMask,
    required this.tidalStrength,
    required this.radialAngle,
    required this.distanceToSingularity,
    required this.inCaptureBand,
  });

  static const TidalFieldSample zero = TidalFieldSample(
    acceleration: Offset.zero,
    quadrantMask: 0.0,
    tidalStrength: 0.0,
    radialAngle: 0.0,
    distanceToSingularity: double.infinity,
    inCaptureBand: false,
  );

  /// Gravitational acceleration vector pointing toward off-screen singularity `C`.
  final Offset acceleration;

  /// Smooth bottom-right quadrant activation mask in `[0.0, 1.0]`.
  final double quadrantMask;

  /// Normalized tidal proximity in `[0.0, 1.0]` (`1.0` at capture horizon).
  final double tidalStrength;

  /// Angle (radians) of the vector pointing from the sample toward singularity `C`.
  final double radialAngle;

  /// Euclidean distance (dp) from sample point to off-screen singularity `C`.
  final double distanceToSingularity;

  /// Whether the sample lies inside the inner capture band.
  final bool inCaptureBand;

  /// Radial spaghettification stretch factor (`1.0 -> 1.30`).
  double get radialStretch => 1.0 + 0.30 * tidalStrength.clamp(0.0, 1.4);

  /// Transverse tidal compression factor (`1.0 -> 0.84`).
  double get transverseSquash =>
      (1.0 - 0.16 * tidalStrength.clamp(0.0, 1.4)).clamp(0.70, 1.0);
}

/// Mutable 2D rigid-body state for a slim floating capsule (or fused group of
/// up to [maxGroupSize] = 6 cards) suspended in free space.
final class SkyIslandBody {
  SkyIslandBody({
    required this.id,
    required WorkspaceCardItem card,
    required this.position,
    List<WorkspaceCardItem>? members,
    this.velocity = Offset.zero,
    this.zOrder = 0,
    this.compactWidth = defaultCompactWidth,
  }) : members = List<WorkspaceCardItem>.of(
         (members != null && members.isNotEmpty)
             ? members.take(maxGroupSize)
             : <WorkspaceCardItem>[card],
       );

  static const int maxGroupSize = kMaxFusionGroupSize;
  static const double defaultCompactWidth = 164.0;
  static const double compactHeight = 36.0;
  static const double expandedWidth = 236.0;
  static const double expandedHeight = 136.0;
  static const double expandedGroupWidth = 256.0;

  /// Responsive capsule width matching the calibrated 164dp profile on 360dp
  /// phones while scaling cleanly to symmetric 2-column layouts on 412dp+ devices.
  static double compactWidthForViewport(double viewportWidth) {
    if (!viewportWidth.isFinite || viewportWidth <= 0.0) {
      return defaultCompactWidth;
    }
    return ((viewportWidth - 32.0) / 2.0).clamp(152.0, 210.0).toDouble();
  }

  /// Active identifier tracking `members.first.id` (updated automatically when
  /// the head member of a fused group is extracted so IDs stay strictly unique).
  String id;

  /// Ordered member cards inside this rigid body (`1 <= members.length <= 6`).
  final List<WorkspaceCardItem> members;

  /// Active responsive compact width for the current viewport.
  double compactWidth;

  /// Primary representative card (first card in the stack).
  WorkspaceCardItem get card => members.first;

  bool get isGroup => members.length > 1;
  int get groupSize => members.length;

  bool containsCardId(String cardId) => members.any((m) => m.id == cardId);

  bool containsEntry(String sessionId, String entryId) =>
      members.any((m) => m.sessionId == sessionId && m.entryId == entryId);

  /// Center coordinate in stage space.
  Offset position;
  Offset velocity;
  int zOrder;

  bool isDragging = false;

  /// Compact pill (`false`) by default; expands on tap (details for single
  /// capsule, or zero-scroll member list for fused group) and collapses on drag.
  bool isExpanded = false;

  Size get currentSize {
    if (!isExpanded) {
      return Size(compactWidth, compactHeight);
    }
    if (isGroup) {
      final h = (52.0 + members.length * 38.0).clamp(118.0, 290.0);
      return Size(expandedGroupWidth, h);
    }
    return const Size(expandedWidth, expandedHeight);
  }

  /// Spring-driven uniform scale (`0 -> 1` on peel/jet spawn).
  double scale = 0.78;
  double scaleVelocity = 4.2;

  /// Subtle aerodynamic tilt in radians while gliding horizontally.
  double tilt = 0.0;

  /// Live tidal deformation driven by the bottom-right gravitational field.
  double tidalStrength = 0.0;
  double tidalAngle = 0.0;

  /// Slow-drag overlap preheat `[0.0, 1.0]` before releasing to fuse.
  double fusionPreheat = 0.0;

  /// Brief visual flash timer (s) triggered on Pauli-exclusion `> 6` bounce.
  double fusionBlockFlashSec = 0.0;

  /// Post-split / post-repulsion collision grace timer (s).
  double collisionCooldownSec = 0.0;

  /// Monotone critically-damped glide target used for Unzip-into-neat-list,
  /// Accordion Expand push-apart, and calm collapse restoration (zero jitter).
  Offset? smoothTarget;

  /// Temporary post-ejection immunity so White-Hole Jet capsules cleanly exit
  /// the bottom-right quadrant without being immediately recaptured.
  double gravityImmunitySec = 0.0;

  /// Set while spiraling into the off-screen singularity or recalling to slot.
  bool isAbsorbing = false;
  bool absorbingIntoHorizon = false;
  double absorbDelaySec = 0.0;
  Offset? absorbTarget;
  VoidCallback? onAbsorbComplete;

  /// Returns `true` when this body has fully settled and needs zero simulation
  /// frames, allowing the demand-driven Ticker to sleep cleanly.
  bool get isPhysicallyAtRest {
    if (isDragging || isAbsorbing) return false;
    if (velocity.distance > 0.4) return false;
    if ((scale - 1.0).abs() > 0.004 || scaleVelocity.abs() > 0.02) return false;
    if (tilt.abs() > 0.002) return false;
    if (tidalStrength > 0.004) return false;
    if (fusionPreheat > 0.004 || fusionBlockFlashSec > 0.0) return false;
    if (collisionCooldownSec > 0.0 || gravityImmunitySec > 0.0) return false;
    if (smoothTarget != null && (smoothTarget! - position).distance > 0.5) {
      return false;
    }
    return true;
  }
}

/// Live visual overlay for an active aligned-list **Zip-Compress** sweep.
@immutable
final class ZipPreviewOverlay {
  const ZipPreviewOverlay({
    required this.railStart,
    required this.railEnd,
    required this.badgePos,
    required this.totalCards,
    required this.color,
  });

  final Offset railStart;
  final Offset railEnd;
  final Offset badgePos;
  final int totalCards;
  final Color color;
}

/// Stage-scoped visual/spring state for the **Off-Screen Giant Singularity**,
/// backed by the App-scoped cross-session [SingularityWorkspaceController].
final class SingularityStageState {
  SingularityStageState({SingularityWorkspaceController? store})
    : store = store ?? SingularityWorkspaceController();

  /// App-scoped cross-session stash (`◉ N`) surviving session switches.
  final SingularityWorkspaceController store;

  /// Smooth activation `[0.0, 1.0]` of the indirect bottom-right gravity field.
  /// Strictly `0.0` at rest so reading remains 100% sharp and unobstructed.
  double fieldActivation = 0.0;

  /// Post-swallow / post-jet hold timer (~0.42s) before smoothly decaying to 0.
  double holdFieldSec = 0.0;

  /// Continuous phase clock for subtle horizon shimmer and dust drift.
  double phaseSec = 0.0;

  /// Spring-driven pulse driving the Composer Dock `◉ N` indicator on swallow/jet.
  double massPulse = 0.0;
  double massPulseVelocity = 0.0;

  /// Whether the full-width Singularity Deck bottom sheet is open.
  bool deckOpen = false;

  List<SingularityCollectedEntry> get collected => store.collected;
  int get totalCardCount => store.totalCardCount;
  double get effectiveMass => store.effectiveMass;

  /// True when all field visuals and dock mass spring pulses have settled.
  bool get isPhysicallyIdle =>
      fieldActivation <= 0.002 &&
      holdFieldSec <= 0.0 &&
      massPulse.abs() <= 0.002 &&
      massPulseVelocity.abs() <= 0.01;
}

/// Ephemeral `1px` magnetic alignment guide line flashed when two floating
/// capsules snap into edge/center or vertical seam alignment.
final class AlignmentGuideLine {
  AlignmentGuideLine({
    required this.start,
    required this.end,
    required this.color,
    this.durationSec = 0.21,
  });

  final Offset start;
  final Offset end;
  final Color color;
  final double durationSec;
  double elapsedSec = 0.0;

  double get progress => (elapsedSec / durationSec).clamp(0.0, 1.0);
  bool get isDone => elapsedSec >= durationSec;
}

/// Lightweight floating physics micro-badge that drifts upward and fades out.
final class FloatingPhysicsHint {
  FloatingPhysicsHint({
    required this.position,
    required this.label,
    required this.color,
    this.durationSec = 0.85,
  });

  final Offset position;
  final String label;
  final Color color;
  final double durationSec;
  double elapsedSec = 0.0;

  double get progress => (elapsedSec / durationSec).clamp(0.0, 1.0);
  bool get isDone => elapsedSec >= durationSec;
}

/// Gravitational wave or White-Hole Jet ripple sweeping along the giant
/// bottom-right horizon arc (or subtle local peel ripple).
final class HorizonWaveRipple {
  HorizonWaveRipple({
    required this.center,
    required this.color,
    this.startRadius = 170.0,
    this.maxRadius = 380.0,
    this.durationSec = 0.56,
    this.isHorizonWave = false,
  });

  final Offset center;
  final Color color;
  final double startRadius;
  final double maxRadius;
  final double durationSec;
  final bool isHorizonWave;
  double elapsedSec = 0.0;

  double get progress => (elapsedSec / durationSec).clamp(0.0, 1.0);
  bool get isDone => elapsedSec >= durationSec;
}

/// Spawn origin, target slot, and diagonal launch velocity for a capsule
/// ejected from the off-screen singularity via White-Hole Jet.
@immutable
final class WhiteHoleJetLaunch {
  const WhiteHoleJetLaunch({
    required this.origin,
    required this.target,
    required this.velocity,
    required this.angleRad,
  });

  final Offset origin;
  final Offset target;
  final Offset velocity;
  final double angleRad;
}

/// Subtle semantic icon for a [WorkspaceCardKind].
IconData iconForWorkspaceKind(WorkspaceCardKind kind) => switch (kind) {
  WorkspaceCardKind.voice => Icons.graphic_eq_rounded,
  WorkspaceCardKind.user => Icons.person_outline_rounded,
  WorkspaceCardKind.thought => Icons.psychology_alt_rounded,
  WorkspaceCardKind.quote => Icons.format_quote_rounded,
  WorkspaceCardKind.note => Icons.notes_rounded,
  WorkspaceCardKind.session => Icons.forum_outlined,
  WorkspaceCardKind.knowledge => Icons.star_rounded,
  WorkspaceCardKind.assistant => Icons.auto_awesome_rounded,
};

/// Theme-aware semantic accent color for a [WorkspaceCardKind].
Color accentForWorkspaceKind(
  WorkspaceCardKind kind, {
  required Color warmAccent,
  required Color focusAccent,
  required bool isDark,
}) => switch (kind) {
  WorkspaceCardKind.voice => focusAccent,
  WorkspaceCardKind.user =>
    isDark ? const Color(0xFF8EA6D8) : const Color(0xFF4969A8),
  WorkspaceCardKind.thought =>
    isDark ? const Color(0xFFB898E8) : const Color(0xFF7B57B8),
  WorkspaceCardKind.quote => warmAccent,
  WorkspaceCardKind.note =>
    isDark ? const Color(0xFF7DBFA3) : const Color(0xFF2F8564),
  WorkspaceCardKind.session =>
    isDark ? const Color(0xFF9AD6E8) : const Color(0xFF3E6F88),
  WorkspaceCardKind.knowledge =>
    isDark ? const Color(0xFFE5BE6B) : const Color(0xFFB8862B),
  WorkspaceCardKind.assistant => warmAccent,
};
