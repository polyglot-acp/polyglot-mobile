import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Semantic classification for a landmark tick on [KnowledgeSemanticScrubber].
///
/// - [knowledgeCard]: Gold milestone tick anchored to a saved note's
///   `SourceAnchor` (`listCardsForSession`).
/// - [toolOrBranch]: Preserved for API compatibility; suppressed on the rail
///   to avoid noisy per-tool visual clutter on long timelines.
/// - [userTurn]: Subtle sparse divider marking a user turn milestone.
enum SemanticScrubberLandmarkKind {
  knowledgeCard,
  toolOrBranch,
  userTurn,
}

/// Immutable timeline landmark rendered on the right-edge Semantic Scrubber.
@immutable
final class SemanticScrubberLandmark {
  const SemanticScrubberLandmark({
    required this.fraction,
    required this.kind,
    required this.label,
    this.entryId,
    this.cardId,
    this.timestampLabel,
  });

  /// Normalized vertical reading position in `[0.0, 1.0]` (`0.0` = oldest/top,
  /// `1.0` = newest/bottom).
  final double fraction;
  final SemanticScrubberLandmarkKind kind;
  final String label;
  final String? entryId;
  final String? cardId;
  final String? timestampLabel;
}

/// Shared vertical track coordinate converter for [KnowledgeSemanticScrubber].
///
/// Guarantees that landmark aggregation, painted rail/tick/thumb geometry,
/// preview callout placement, and tap/drag hit-testing all share the exact
/// same top/bottom [verticalPaddingDp] inset.
@immutable
final class SemanticScrubberTrackGeometry {
  const SemanticScrubberTrackGeometry({
    required this.railHeight,
    this.verticalPaddingDp = defaultVerticalPaddingDp,
  });

  static const double defaultVerticalPaddingDp = 8.0;

  final double railHeight;
  final double verticalPaddingDp;

  double get usableHeight =>
      math.max(1.0, railHeight - verticalPaddingDp * 2.0);

  double get trackTop => verticalPaddingDp;

  double get trackBottom => railHeight - verticalPaddingDp;

  /// Converts a normalized fraction in `[0.0, 1.0]` to local vertical `dy`.
  double fractionToDy(double fraction) =>
      verticalPaddingDp + fraction.clamp(0.0, 1.0).toDouble() * usableHeight;

  /// Converts a local vertical `dy` to a normalized fraction in `[0.0, 1.0]`.
  double dyToFraction(double localY) =>
      ((localY - verticalPaddingDp) / usableHeight).clamp(0.0, 1.0).toDouble();
}

/// Deterministically denoises and aggregates raw timeline [landmarks] into
/// pixel-spaced rail ticks for a rail of height [railHeight].
///
/// Guarantees:
/// - Suppresses all [SemanticScrubberLandmarkKind.toolOrBranch] landmarks.
/// - Enforces at least [minBucketSpacingDp] vertical separation so even 1,200+
///   landmarks never stack into a solid barcode.
/// - Prioritizes [SemanticScrubberLandmarkKind.knowledgeCard] gold ticks over
///   [SemanticScrubberLandmarkKind.userTurn] dividers whenever they collide in
///   the same bucket or within [minBucketSpacingDp].
/// - Caps subtle [SemanticScrubberLandmarkKind.userTurn] dividers to at most
///   [maxUserTurnDividers] sparse milestones.
@visibleForTesting
List<SemanticScrubberLandmark> aggregateSemanticScrubberLandmarks(
  List<SemanticScrubberLandmark> landmarks, {
  required double railHeight,
  double minBucketSpacingDp = 12.0,
  int maxUserTurnDividers = 16,
  double verticalPaddingDp =
      SemanticScrubberTrackGeometry.defaultVerticalPaddingDp,
}) {
  if (landmarks.isEmpty || railHeight <= 0.0 || minBucketSpacingDp <= 0.0) {
    return const <SemanticScrubberLandmark>[];
  }

  final geometry = SemanticScrubberTrackGeometry(
    railHeight: railHeight,
    verticalPaddingDp: verticalPaddingDp,
  );
  final usableHeight = geometry.usableHeight;
  final bucketCount = math.max(1, (usableHeight / minBucketSpacingDp).floor());

  final goldCandidates = <SemanticScrubberLandmark>[];
  final userCandidates = <SemanticScrubberLandmark>[];
  for (final item in landmarks) {
    switch (item.kind) {
      case SemanticScrubberLandmarkKind.knowledgeCard:
        goldCandidates.add(item);
      case SemanticScrubberLandmarkKind.userTurn:
        userCandidates.add(item);
      case SemanticScrubberLandmarkKind.toolOrBranch:
        // Intentionally suppressed to keep the rail visually calm.
        break;
    }
  }

  goldCandidates.sort((a, b) => a.fraction.compareTo(b.fraction));
  userCandidates.sort((a, b) => a.fraction.compareTo(b.fraction));

  final goldByBucket = <int, SemanticScrubberLandmark>{};
  final placedGoldYs = <double>[];
  for (final item in goldCandidates) {
    final f = item.fraction.clamp(0.0, 1.0).toDouble();
    final bucket = bucketCount <= 1 ? 0 : (f * (bucketCount - 1)).round();
    if (goldByBucket.containsKey(bucket)) continue;
    final y = geometry.fractionToDy(f);
    final collidesWithGold = placedGoldYs.any(
      (existingY) => (existingY - y).abs() < minBucketSpacingDp * 0.85,
    );
    if (collidesWithGold) continue;
    goldByBucket[bucket] = item;
    placedGoldYs.add(y);
  }

  final userBySlot = <int, SemanticScrubberLandmark>{};
  if (maxUserTurnDividers > 0 && userCandidates.isNotEmpty) {
    final sparseSpacing = math.max(
      minBucketSpacingDp * 2.5,
      usableHeight / maxUserTurnDividers,
    );
    final userSlotCount = math.max(
      1,
      math.min(maxUserTurnDividers, (usableHeight / sparseSpacing).floor()),
    );
    final placedUserYs = <double>[];
    for (final item in userCandidates) {
      final f = item.fraction.clamp(0.0, 1.0).toDouble();
      final fineBucket = bucketCount <= 1 ? 0 : (f * (bucketCount - 1)).round();
      if (goldByBucket.containsKey(fineBucket)) continue;
      final y = geometry.fractionToDy(f);
      final nearGold = placedGoldYs.any(
        (goldY) => (goldY - y).abs() < minBucketSpacingDp,
      );
      if (nearGold) continue;

      final slot = userSlotCount <= 1 ? 0 : (f * (userSlotCount - 1)).round();
      if (userBySlot.containsKey(slot)) continue;
      final nearUser = placedUserYs.any(
        (prevY) => (prevY - y).abs() < minBucketSpacingDp,
      );
      if (nearUser) continue;

      userBySlot[slot] = item;
      placedUserYs.add(y);
      if (userBySlot.length >= maxUserTurnDividers) break;
    }
  }

  final merged = <SemanticScrubberLandmark>[
    ...goldByBucket.values,
    ...userBySlot.values,
  ]..sort((a, b) => a.fraction.compareTo(b.fraction));
  return List<SemanticScrubberLandmark>.unmodifiable(merged);
}

/// Invisible right-edge touch/scroll-activated Semantic Scrubber for
/// `ChatScreen`.
///
/// - Completely invisible at rest (`opacity == 0.0`, **strictly 0 active
///   tickers** and **0 pending timers**).
/// - Reveals smoothly on timeline scroll or right-edge touch/drag, rendering
///   pixel-bucketed gold note anchors and sparse neutral turn dividers while
///   suppressing noisy per-tool ticks.
/// - Dragging updates a lightweight 120Hz Preview Pill while throttling live
///   scroll jumps (or deferring them until release when [scrubOnlyOnRelease]
///   is enabled) and runs a bounded secondary layout convergence pass after
///   commit on variable-height lists.
final class KnowledgeSemanticScrubber extends StatefulWidget {
  const KnowledgeSemanticScrubber({
    super.key,
    required this.scrollController,
    required this.landmarks,
    required this.surface,
    required this.isDark,
    required this.onScrubToFraction,
    this.onJumpToLandmark,
    this.onSelectLandmark,
    this.onCommitScrub,
    this.idleFadeDelay = const Duration(milliseconds: 1100),
    this.scrubOnlyOnRelease = false,
    this.scrubThrottleDuration = const Duration(milliseconds: 80),
    this.scrubMinFractionDelta = 0.03,
    this.minBucketSpacingDp = 12.0,
    this.maxUserTurnDividers = 16,
  });

  final ScrollController scrollController;
  final List<SemanticScrubberLandmark> landmarks;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final ValueChanged<double> onScrubToFraction;

  /// Optional exact landmark jump handler (e.g. viewport-verified `entryId`
  /// scroll convergence). When it returns `true`, the scrubber delegates final
  /// jump convergence to it instead of issuing a blind fractional jump.
  final bool Function(SemanticScrubberLandmark landmark)? onJumpToLandmark;
  final ValueChanged<SemanticScrubberLandmark>? onSelectLandmark;
  final ValueChanged<double>? onCommitScrub;
  final Duration idleFadeDelay;
  final bool scrubOnlyOnRelease;
  final Duration scrubThrottleDuration;
  final double scrubMinFractionDelta;
  final double minBucketSpacingDp;
  final int maxUserTurnDividers;

  @override
  State<KnowledgeSemanticScrubber> createState() =>
      KnowledgeSemanticScrubberState();
}

@visibleForTesting
final class KnowledgeSemanticScrubberState
    extends State<KnowledgeSemanticScrubber>
    with SingleTickerProviderStateMixin {
  static const double _kInteractiveOpacityThreshold = 0.004;
  static const double _kTickTapToleranceDp = 14.0;
  static const double _kGoldSnapToleranceDp = 24.0;
  static const double _kTickSnapToleranceDp = 36.0;
  static const double _kTrackDragSlopDp = 12.0;
  static const int _kMaxConvergencePasses = 2;

  late final AnimationController _fadeController;
  final ValueNotifier<double> _activeFractionNotifier = ValueNotifier<double>(
    1.0,
  );
  Timer? _idleTimer;
  Timer? _scrubThrottleTimer;
  double? _lastObservedScrollOffset;
  double? _lastDispatchedFraction;
  double? _pendingThrottledFraction;
  bool _isDragging = false;
  bool _isInteractive = false;
  bool _collapsedCleanupScheduled = false;
  double? _lastLayoutRailHeight;
  SemanticScrubberLandmark? _highlightedLandmark;
  int _convergenceEpoch = 0;

  List<SemanticScrubberLandmark>? _cachedSourceLandmarks;
  double? _cachedRailHeight;
  List<SemanticScrubberLandmark> _cachedAggregatedTicks =
      const <SemanticScrubberLandmark>[];

  @visibleForTesting
  bool get isTickerActiveForTesting => _fadeController.isAnimating;

  @visibleForTesting
  double get visibilityForTesting => _fadeController.value;

  @visibleForTesting
  bool get isInteractiveForTesting => _isInteractive;

  @visibleForTesting
  bool get isDraggingForTesting => _isDragging;

  @visibleForTesting
  double get activeFractionForTesting => _activeFractionNotifier.value;

  @visibleForTesting
  bool get hasPendingIdleTimerForTesting => _idleTimer?.isActive ?? false;

  @visibleForTesting
  bool get hasPendingThrottleTimerForTesting =>
      _scrubThrottleTimer?.isActive ?? false;

  @visibleForTesting
  List<SemanticScrubberLandmark> get renderedTicksForTesting =>
      _cachedAggregatedTicks;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      value: 0.0,
      duration: const Duration(milliseconds: 160),
      reverseDuration: const Duration(milliseconds: 220),
    );
    _fadeController.addListener(_onFadeVisibilityChanged);
    widget.scrollController.addListener(_onScrollChanged);
  }

  void _abortActiveInteraction({required bool resetFade}) {
    _convergenceEpoch++;
    _idleTimer?.cancel();
    _idleTimer = null;
    _scrubThrottleTimer?.cancel();
    _scrubThrottleTimer = null;
    _pendingThrottledFraction = null;
    _isDragging = false;
    _highlightedLandmark = null;
    if (resetFade) {
      _isInteractive = false;
      if (_fadeController.value != 0.0 || _fadeController.isAnimating) {
        _fadeController.value = 0.0;
      }
    } else {
      _isInteractive = _fadeController.value > _kInteractiveOpacityThreshold;
    }
  }

  void _scheduleCollapsedRailCleanup() {
    if (_collapsedCleanupScheduled) return;
    final hasActiveState =
        _isDragging ||
        _isInteractive ||
        _highlightedLandmark != null ||
        _fadeController.value > 0.0 ||
        _idleTimer != null ||
        _scrubThrottleTimer != null;
    if (!hasActiveState) return;
    _collapsedCleanupScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _collapsedCleanupScheduled = false;
      if (!mounted) return;
      final stillCollapsed =
          widget.landmarks.isEmpty ||
          (_lastLayoutRailHeight != null && _lastLayoutRailHeight! < 48.0);
      if (!stillCollapsed) return;
      _abortActiveInteraction(resetFade: true);
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant KnowledgeSemanticScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollController, widget.scrollController)) {
      oldWidget.scrollController.removeListener(_onScrollChanged);
      _lastObservedScrollOffset = null;
      _abortActiveInteraction(resetFade: true);
      widget.scrollController.addListener(_onScrollChanged);
    }
    if (!identical(oldWidget.landmarks, widget.landmarks) ||
        oldWidget.minBucketSpacingDp != widget.minBucketSpacingDp ||
        oldWidget.maxUserTurnDividers != widget.maxUserTurnDividers) {
      _cachedSourceLandmarks = null;
      _cachedRailHeight = null;
      if (widget.landmarks.isEmpty) {
        _cachedAggregatedTicks = const <SemanticScrubberLandmark>[];
        _abortActiveInteraction(resetFade: true);
      }
    }
  }

  @override
  void dispose() {
    _convergenceEpoch++;
    _idleTimer?.cancel();
    _idleTimer = null;
    _scrubThrottleTimer?.cancel();
    _scrubThrottleTimer = null;
    _fadeController.removeListener(_onFadeVisibilityChanged);
    widget.scrollController.removeListener(_onScrollChanged);
    _activeFractionNotifier.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  void _onFadeVisibilityChanged() {
    final nextInteractive =
        _isDragging || _fadeController.value > _kInteractiveOpacityThreshold;
    if (nextInteractive != _isInteractive && mounted) {
      setState(() => _isInteractive = nextInteractive);
    }
  }

  void _ensureAggregatedCache(double railHeight) {
    final landmarksUnchanged = identical(
      _cachedSourceLandmarks,
      widget.landmarks,
    );
    final heightUnchanged =
        _cachedRailHeight != null &&
        (_cachedRailHeight! - railHeight).abs() <= 0.5;
    if (landmarksUnchanged && heightUnchanged) return;

    _cachedSourceLandmarks = widget.landmarks;
    _cachedRailHeight = railHeight;
    _cachedAggregatedTicks = aggregateSemanticScrubberLandmarks(
      widget.landmarks,
      railHeight: railHeight,
      minBucketSpacingDp: widget.minBucketSpacingDp,
      maxUserTurnDividers: widget.maxUserTurnDividers,
    );
  }

  double _currentScrollReadingFraction() {
    if (!widget.scrollController.hasClients) {
      return _activeFractionNotifier.value;
    }
    final pos = widget.scrollController.position;
    final maxExtent = pos.maxScrollExtent;
    if (maxExtent <= 0.0) return 1.0;
    return (1.0 - (pos.pixels / maxExtent)).clamp(0.0, 1.0).toDouble();
  }

  void _onScrollChanged() {
    if (!mounted || !widget.scrollController.hasClients) return;
    final pos = widget.scrollController.position;
    final offset = pos.pixels;
    final baseline = _lastObservedScrollOffset ?? 0.0;
    _lastObservedScrollOffset = offset;
    if ((offset - baseline).abs() < 1.5) return;
    final readingFraction = _currentScrollReadingFraction();
    if (!_isDragging) {
      _activeFractionNotifier.value = readingFraction;
      _reveal(scheduleAutoHide: true);
    }
  }

  void _reveal({required bool scheduleAutoHide}) {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (MediaQuery.disableAnimationsOf(context)) {
      _fadeController.value = 1.0;
    } else if (_fadeController.value < 1.0 &&
        _fadeController.status != AnimationStatus.forward) {
      unawaited(_fadeController.forward());
    }
    if (scheduleAutoHide) {
      _scheduleIdleHide();
    }
  }

  void _scheduleIdleHide() {
    _idleTimer?.cancel();
    _idleTimer = Timer(widget.idleFadeDelay, () {
      _idleTimer = null;
      if (!mounted || _isDragging) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _fadeController.value = 0.0;
      } else {
        unawaited(_fadeController.reverse());
      }
      if (_highlightedLandmark != null) {
        setState(() => _highlightedLandmark = null);
      }
    });
  }

  /// Finds the nearest **visible aggregated tick** to [localY] within pixel
  /// tolerances, giving priority to gold knowledge-card ticks.
  ///
  /// Never returns an un-aggregated/suppressed landmark or an out-of-range
  /// fallback.
  SemanticScrubberLandmark? _findNearestVisibleTick(
    double localY,
    SemanticScrubberTrackGeometry geometry, {
    required double goldToleranceDp,
    required double generalToleranceDp,
  }) {
    final ticks = _cachedAggregatedTicks;
    if (ticks.isEmpty) return null;

    SemanticScrubberLandmark? bestGold;
    var bestGoldDistDp = double.infinity;
    SemanticScrubberLandmark? bestAny;
    var bestAnyDistDp = double.infinity;

    for (final tick in ticks) {
      final tickY = geometry.fractionToDy(tick.fraction);
      final distDp = (tickY - localY).abs();
      if (tick.kind == SemanticScrubberLandmarkKind.knowledgeCard &&
          distDp < bestGoldDistDp) {
        bestGoldDistDp = distDp;
        bestGold = tick;
      }
      if (distDp < bestAnyDistDp) {
        bestAnyDistDp = distDp;
        bestAny = tick;
      }
    }

    if (bestGold != null && bestGoldDistDp <= goldToleranceDp) {
      return bestGold;
    }
    if (bestAny != null && bestAnyDistDp <= generalToleranceDp) {
      return bestAny;
    }
    return null;
  }

  void _scheduleOrDispatchThrottledScrub(double fraction) {
    final last = _lastDispatchedFraction;
    final delta = last == null ? 1.0 : (fraction - last).abs();
    if (_scrubThrottleTimer == null) {
      if (delta >= widget.scrubMinFractionDelta) {
        _lastDispatchedFraction = fraction;
        _pendingThrottledFraction = null;
        widget.onScrubToFraction(fraction);
        _scrubThrottleTimer = Timer(
          widget.scrubThrottleDuration,
          _onScrubThrottleExpired,
        );
      }
    } else {
      _pendingThrottledFraction = fraction;
    }
  }

  void _onScrubThrottleExpired() {
    _scrubThrottleTimer = null;
    if (!mounted || !_isDragging) {
      _pendingThrottledFraction = null;
      return;
    }
    final pending = _pendingThrottledFraction;
    _pendingThrottledFraction = null;
    if (pending == null) return;
    final last = _lastDispatchedFraction;
    if (last == null || (pending - last).abs() >= widget.scrubMinFractionDelta) {
      _lastDispatchedFraction = pending;
      widget.onScrubToFraction(pending);
      _scrubThrottleTimer = Timer(
        widget.scrubThrottleDuration,
        _onScrubThrottleExpired,
      );
    }
  }

  void _commitScrubJump(
    double targetFraction, {
    required SemanticScrubberLandmark selected,
  }) {
    final initialMaxExtent = widget.scrollController.hasClients
        ? widget.scrollController.position.maxScrollExtent
        : null;
    final handledByLandmarkJump = widget.onJumpToLandmark?.call(selected) ?? false;
    if (!handledByLandmarkJump) {
      widget.onScrubToFraction(targetFraction);
    }
    widget.onCommitScrub?.call(targetFraction);
    widget.onSelectLandmark?.call(selected);
    if (!handledByLandmarkJump) {
      final epoch = ++_convergenceEpoch;
      _scheduleConvergencePass(
        epoch: epoch,
        pass: 1,
        targetFraction: targetFraction,
        previousMaxExtent: initialMaxExtent,
      );
    }
  }

  void _scheduleConvergencePass({
    required int epoch,
    required int pass,
    required double targetFraction,
    required double? previousMaxExtent,
  }) {
    if (pass > _kMaxConvergencePasses) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _isDragging ||
          epoch != _convergenceEpoch ||
          !widget.scrollController.hasClients) {
        return;
      }
      final currentMaxExtent = widget.scrollController.position.maxScrollExtent;
      final extentShifted =
          previousMaxExtent != null &&
          (currentMaxExtent - previousMaxExtent).abs() > 2.0;
      if (!extentShifted) return;

      widget.onScrubToFraction(targetFraction);
      if (pass < _kMaxConvergencePasses) {
        _scheduleConvergencePass(
          epoch: epoch,
          pass: pass + 1,
          targetFraction: targetFraction,
          previousMaxExtent: currentMaxExtent,
        );
      }
    });
  }

  void _handleTapAtLocalY(double localY, double railHeight) {
    if (!_isInteractive || railHeight <= 1.0) return;
    _ensureAggregatedCache(railHeight);
    final geometry = SemanticScrubberTrackGeometry(railHeight: railHeight);
    final tappedTick = _findNearestVisibleTick(
      localY,
      geometry,
      goldToleranceDp: _kTickTapToleranceDp,
      generalToleranceDp: _kTickTapToleranceDp,
    );
    _reveal(scheduleAutoHide: true);
    if (tappedTick == null) return;
    final targetFraction = tappedTick.fraction;
    _activeFractionNotifier.value = targetFraction;
    unawaited(HapticFeedback.selectionClick());
    _commitScrubJump(targetFraction, selected: tappedTick);
  }

  void _handleDragStart(double localY, double railHeight) {
    if (!_isInteractive || railHeight <= 1.0) return;
    final geometry = SemanticScrubberTrackGeometry(railHeight: railHeight);
    if (localY < geometry.trackTop - _kTrackDragSlopDp ||
        localY > geometry.trackBottom + _kTrackDragSlopDp) {
      return;
    }
    _ensureAggregatedCache(railHeight);
    _convergenceEpoch++;
    _scrubThrottleTimer?.cancel();
    _scrubThrottleTimer = null;
    _pendingThrottledFraction = null;

    final fraction = geometry.dyToFraction(localY);
    final nearest = _findNearestVisibleTick(
      localY,
      geometry,
      goldToleranceDp: _kGoldSnapToleranceDp,
      generalToleranceDp: _kTickSnapToleranceDp,
    );
    _lastDispatchedFraction =
        nearest?.fraction ?? _currentScrollReadingFraction();
    _activeFractionNotifier.value = fraction;
    setState(() {
      _isDragging = true;
      _isInteractive = true;
      _highlightedLandmark = nearest;
    });
    _reveal(scheduleAutoHide: false);
  }

  void _handleDragUpdate(double localY, double railHeight) {
    if (!_isDragging || railHeight <= 1.0) return;
    _ensureAggregatedCache(railHeight);
    final geometry = SemanticScrubberTrackGeometry(railHeight: railHeight);
    final fraction = geometry.dyToFraction(localY);
    final nearest = _findNearestVisibleTick(
      localY,
      geometry,
      goldToleranceDp: _kGoldSnapToleranceDp,
      generalToleranceDp: _kTickSnapToleranceDp,
    );
    final changedLandmark =
        nearest != null &&
        (nearest.entryId != _highlightedLandmark?.entryId ||
            nearest.cardId != _highlightedLandmark?.cardId ||
            nearest.kind != _highlightedLandmark?.kind ||
            nearest.label != _highlightedLandmark?.label);
    if (changedLandmark) {
      unawaited(HapticFeedback.selectionClick());
    }
    _activeFractionNotifier.value = fraction;
    if (changedLandmark || nearest != _highlightedLandmark) {
      setState(() {
        _highlightedLandmark = nearest;
      });
    }
    _reveal(scheduleAutoHide: false);
    if (!widget.scrubOnlyOnRelease && nearest != null) {
      _scheduleOrDispatchThrottledScrub(nearest.fraction);
    }
  }

  void _handleDragEnd({required bool commitSelection}) {
    _scrubThrottleTimer?.cancel();
    _scrubThrottleTimer = null;
    _pendingThrottledFraction = null;
    if (!_isDragging) return;

    final selected = commitSelection ? _highlightedLandmark : null;
    setState(() {
      _isDragging = false;
      _highlightedLandmark = null;
      _isInteractive = _fadeController.value > _kInteractiveOpacityThreshold;
    });
    if (selected != null) {
      final targetFraction = selected.fraction;
      _activeFractionNotifier.value = targetFraction;
      _lastDispatchedFraction = targetFraction;
      _commitScrubJump(targetFraction, selected: selected);
    } else {
      // Nothing was selected/snapped (or drag was cancelled): do not jump to
      // an arbitrary un-snapped fraction; restore thumb to live scroll offset.
      _activeFractionNotifier.value = _currentScrollReadingFraction();
    }
    _scheduleIdleHide();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.landmarks.isEmpty) {
      _lastLayoutRailHeight = 0.0;
      _cachedAggregatedTicks = const <SemanticScrubberLandmark>[];
      _scheduleCollapsedRailCleanup();
      return const SizedBox.shrink();
    }
    final palette = SkyIslandPalette.of(context);
    final goldColor = widget.isDark
        ? const Color(0xFFF0C674)
        : const Color(0xFFB87D38);
    final neutralColor = widget.isDark
        ? const Color(0xFFE4DFD7)
        : const Color(0xFF3E3934);

    return LayoutBuilder(
      builder: (context, constraints) {
        final railHeight = constraints.maxHeight;
        _lastLayoutRailHeight = railHeight;
        if (railHeight < 48.0) {
          _scheduleCollapsedRailCleanup();
          return const SizedBox.shrink();
        }
        _ensureAggregatedCache(railHeight);
        final geometry = SemanticScrubberTrackGeometry(railHeight: railHeight);

        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isDragging && _highlightedLandmark != null)
              SizedBox(
                width: 196.0,
                child: ValueListenableBuilder<double>(
                  valueListenable: _activeFractionNotifier,
                  builder: (context, fraction, child) {
                    final anchorY = geometry.fractionToDy(fraction);
                    final calloutTop = (anchorY - 18.0)
                        .clamp(0.0, math.max(0.0, railHeight - 36.0))
                        .toDouble();
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          right: 6.0,
                          top: calloutTop,
                          child: child!,
                        ),
                      ],
                    );
                  },
                  child: _ScrubberPreviewPill(
                    landmark: _highlightedLandmark!,
                    surface: widget.surface,
                    goldColor: goldColor,
                  ),
                ),
              ),
            IgnorePointer(
              ignoring: !_isInteractive,
              child: GestureDetector(
                key: const ValueKey<String>(
                  'knowledge-semantic-scrubber-hit-zone',
                ),
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) =>
                    _handleTapAtLocalY(details.localPosition.dy, railHeight),
                onVerticalDragStart: (details) =>
                    _handleDragStart(details.localPosition.dy, railHeight),
                onVerticalDragUpdate: (details) =>
                    _handleDragUpdate(details.localPosition.dy, railHeight),
                onVerticalDragEnd: (_) =>
                    _handleDragEnd(commitSelection: true),
                onVerticalDragCancel: () =>
                    _handleDragEnd(commitSelection: false),
                child: SizedBox(
                  width: 26.0,
                  height: railHeight,
                  child: RepaintBoundary(
                    key: const ValueKey<String>(
                      'knowledge-semantic-scrubber-repaint-boundary',
                    ),
                    child: AnimatedBuilder(
                      animation: Listenable.merge(<Listenable>[
                        _fadeController,
                        _activeFractionNotifier,
                      ]),
                      builder: (context, _) {
                        final opacity = _fadeController.value.clamp(0.0, 1.0);
                        if (opacity <= _kInteractiveOpacityThreshold &&
                            !_isDragging) {
                          return const SizedBox.shrink();
                        }
                        return Opacity(
                          key: const ValueKey<String>(
                            'knowledge-semantic-scrubber-rail',
                          ),
                          opacity: _isDragging ? 1.0 : opacity,
                          child: CustomPaint(
                            painter: _SemanticScrubberPainter(
                              ticks: _cachedAggregatedTicks,
                              activeFraction: _activeFractionNotifier.value,
                              isDragging: _isDragging,
                              highlightGoldThumb:
                                  _isDragging &&
                                  _highlightedLandmark?.kind ==
                                      SemanticScrubberLandmarkKind
                                          .knowledgeCard,
                              trackColor: palette.hairline,
                              goldColor: goldColor,
                              neutralColor: neutralColor,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

final class _ScrubberPreviewPill extends StatelessWidget {
  const _ScrubberPreviewPill({
    required this.landmark,
    required this.surface,
    required this.goldColor,
  });

  final SemanticScrubberLandmark landmark;
  final PolyglotSurfaceTheme surface;
  final Color goldColor;

  @override
  Widget build(BuildContext context) {
    final isNoteAnchor =
        landmark.kind == SemanticScrubberLandmarkKind.knowledgeCard;
    final timestamp = landmark.timestampLabel?.trim();
    final hasTimestamp = timestamp != null && timestamp.isNotEmpty;

    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 188.0),
        child: Container(
          key: const ValueKey<String>('knowledge-semantic-scrubber-callout'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: surface.cardSurface.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isNoteAnchor
                  ? goldColor.withValues(alpha: 0.55)
                  : surface.hairlineBorder,
              width: 0.85,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isNoteAnchor) ...[
                Container(
                  key: const ValueKey<String>(
                    'knowledge-semantic-scrubber-gold-dot',
                  ),
                  width: 6.5,
                  height: 6.5,
                  decoration: BoxDecoration(
                    color: goldColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (hasTimestamp)
                      Text(
                        timestamp,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          surface.inkMuted,
                          size: 9.8,
                          weight: FontWeight.w500,
                        ),
                      ),
                    Text(
                      landmark.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        surface.inkPrimary,
                        size: 11.2,
                        weight: isNoteAnchor
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _SemanticScrubberPainter extends CustomPainter {
  const _SemanticScrubberPainter({
    required this.ticks,
    required this.activeFraction,
    required this.isDragging,
    required this.highlightGoldThumb,
    required this.trackColor,
    required this.goldColor,
    required this.neutralColor,
  });

  final List<SemanticScrubberLandmark> ticks;
  final double activeFraction;
  final bool isDragging;
  final bool highlightGoldThumb;
  final Color trackColor;
  final Color goldColor;
  final Color neutralColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final railX = size.width - 7.0;
    final geometry = SemanticScrubberTrackGeometry(railHeight: size.height);

    final trackPaint = Paint()
      ..color = trackColor.withValues(alpha: isDragging ? 0.50 : 0.24)
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(railX, geometry.trackTop),
      Offset(railX, geometry.trackBottom),
      trackPaint,
    );

    for (final tick in ticks) {
      if (tick.kind == SemanticScrubberLandmarkKind.toolOrBranch) {
        continue;
      }
      final y = geometry.fractionToDy(tick.fraction);
      final isGold = tick.kind == SemanticScrubberLandmarkKind.knowledgeCard;
      final color = isGold
          ? goldColor
          : neutralColor.withValues(alpha: isDragging ? 0.44 : 0.30);
      final tickWidth = isGold ? 9.5 : 4.5;
      final tickHeight = isGold ? 2.8 : 1.5;
      final paint = Paint()..color = color;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(railX - tickWidth * 0.28, y),
          width: tickWidth,
          height: tickHeight,
        ),
        const Radius.circular(2.0),
      );
      canvas.drawRRect(rect, paint);
    }

    final thumbY = geometry.fractionToDy(activeFraction);
    final thumbColor = highlightGoldThumb
        ? goldColor
        : (isDragging ? goldColor : neutralColor.withValues(alpha: 0.80));
    final thumbPaint = Paint()..color = thumbColor;
    canvas.drawCircle(
      Offset(railX, thumbY),
      isDragging ? 3.8 : 2.4,
      thumbPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _SemanticScrubberPainter oldDelegate) =>
      oldDelegate.activeFraction != activeFraction ||
      oldDelegate.isDragging != isDragging ||
      oldDelegate.highlightGoldThumb != highlightGoldThumb ||
      !identical(oldDelegate.ticks, ticks) ||
      oldDelegate.goldColor != goldColor ||
      oldDelegate.neutralColor != neutralColor ||
      oldDelegate.trackColor != trackColor;
}
