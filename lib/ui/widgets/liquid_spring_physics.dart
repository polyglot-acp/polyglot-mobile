import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

/// Volume-preserving squash-and-stretch scale factors produced by
/// [LiquidSpringPhysics.squashAndStretch].
typedef SquashStretchScale = ({double scaleX, double scaleY});

/// Pure-Flutter spring physics and elastic-geometry primitives shared across
/// pull-down lamp-cord switches, composer downward tugs, and future morphing
/// dock transitions.
final class LiquidSpringPhysics {
  const LiquidSpringPhysics._();

  /// Underdamped tactile spring used for velocity-seeded elastic rebounds.
  static const SpringDescription defaultSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 18.0,
  );

  /// Default snap displacement (in logical pixels) for top AppBar pull-down
  /// lamp-cord toggles.
  static const double defaultPullThreshold = 52.0;

  /// Default snap displacement (in logical pixels) for bottom composer
  /// downward tugs (`~28–36dp`).
  static const double defaultTugThreshold = 32.0;

  /// Asymptotic rubber-band drag curve:
  /// `d(dy) = maxPull * (1 - exp(-dy / resistance))`.
  ///
  /// Strictly monotonic for `dy > 0`, bounded strictly below [maxPull], and
  /// `0.0` for `dy <= 0`.
  static double rubberBand(
    double dy, {
    double maxPull = 96.0,
    double resistance = 72.0,
  }) {
    if (dy <= 0 || maxPull <= 0 || resistance <= 0) return 0.0;
    return maxPull * (1.0 - math.exp(-dy / resistance));
  }

  /// Normalized pull progress relative to [threshold] (clamped to `[0, 1.5]`).
  static double progress(
    double displacement, {
    double threshold = defaultPullThreshold,
  }) {
    if (threshold <= 0 || displacement <= 0) return 0.0;
    return (displacement / threshold).clamp(0.0, 1.5);
  }

  /// Volume-preserving squash-and-stretch factors for downward tactile tugs:
  /// `scaleY = 1 - compressFactor * t`, `scaleX = 1 + expandFactor * t`.
  static SquashStretchScale squashAndStretch(
    double t, {
    double compressFactor = 0.08,
    double expandFactor = 0.06,
  }) {
    final clamped = t.clamp(0.0, 1.25);
    final scaleY = (1.0 - compressFactor * clamped).clamp(0.75, 1.15);
    final scaleX = (1.0 + expandFactor * clamped).clamp(0.85, 1.25);
    return (scaleX: scaleX, scaleY: scaleY);
  }

  /// Builds a velocity-seeded underdamped [SpringSimulation] returning from
  /// [start] to [end].
  ///
  /// Pass a tighter [tolerance] (e.g. `Tolerance(distance: 0.001, velocity: 0.01)`)
  /// when animating unitless normalized scales or angles instead of pixel
  /// displacements.
  static SpringSimulation createReboundSimulation({
    required double start,
    double end = 0.0,
    double velocity = 0.0,
    SpringDescription spring = defaultSpring,
    Tolerance tolerance = const Tolerance(distance: 0.25, velocity: 0.5),
  }) => SpringSimulation(
    spring,
    start,
    end,
    velocity,
    tolerance: tolerance,
  );
}

/// Semi-fluid cubic-Bezier teardrop painter anchored to the AppBar bottom edge.
///
/// Renders nothing when [pullDistance] is at rest (`<= 0.5dp`). As the user
/// pulls down, a smooth pinched neck extends from the header edge into a
/// glowing teardrop bead that shifts toward [armedColor] once [threshold] is
/// crossed.
final class LiquidLampCordPainter extends CustomPainter {
  const LiquidLampCordPainter({
    required this.pullDistance,
    required this.threshold,
    required this.idleColor,
    required this.armedColor,
    required this.beadHighlightColor,
    this.anchorX,
    this.anchorY = 0.0,
  });

  final double pullDistance;
  final double threshold;
  final Color idleColor;
  final Color armedColor;
  final Color beadHighlightColor;

  /// Optional horizontal center coordinate for the teardrop neck; defaults to
  /// `size.width * 0.5` when omitted.
  final double? anchorX;

  /// Vertical origin coordinate in the overlay canvas where the teardrop neck
  /// attaches to the header pill or AppBar bottom edge.
  final double anchorY;

  /// Constructs the pinched elastic teardrop [Path] for testing and painting.
  static Path buildTeardropPath({
    required double centerX,
    required double pullDistance,
    required double progress,
  }) {
    final path = Path();
    if (pullDistance <= 0.5) return path;

    final clampedT = progress.clamp(0.0, 1.35);
    final baseHalfWidth = 22.0 + 10.0 * math.min(clampedT, 1.0);
    final beadRadius = (4.5 + 4.8 * math.min(clampedT, 1.15)).clamp(4.0, 10.5);
    final beadCenterY = math.max(beadRadius + 2.0, pullDistance);
    final neckPinchX = (1.8 + 2.4 * (1.0 - math.min(clampedT, 1.0) * 0.65))
        .clamp(1.4, 5.0);
    final neckY = beadCenterY * 0.46;

    path.moveTo(centerX - baseHalfWidth, 0.0);
    // Left cubic-Bezier curve pinching from header base down to bead equator.
    path.cubicTo(
      centerX - baseHalfWidth * 0.42,
      0.0,
      centerX - neckPinchX,
      neckY,
      centerX - beadRadius,
      beadCenterY,
    );
    // Bottom teardrop arc around the glowing bead.
    path.arcToPoint(
      Offset(centerX + beadRadius, beadCenterY),
      radius: Radius.circular(beadRadius),
      clockwise: false,
    );
    // Right symmetric cubic-Bezier curve back up to header edge.
    path.cubicTo(
      centerX + neckPinchX,
      neckY,
      centerX + baseHalfWidth * 0.42,
      0.0,
      centerX + baseHalfWidth,
      0.0,
    );
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (pullDistance <= 0.5) return;

    final t = LiquidSpringPhysics.progress(pullDistance, threshold: threshold);
    final armed = pullDistance >= threshold;
    final colorT = armed ? 1.0 : (t * 0.72).clamp(0.0, 1.0);
    final fillColor = Color.lerp(idleColor, armedColor, colorT) ?? armedColor;
    final pad = math.min(24.0, size.width * 0.5);
    final centerX = (anchorX ?? size.width * 0.5).clamp(pad, size.width - pad);
    final maxAvailableHeight = math.max(16.0, size.height - anchorY - 12.0);
    final effectivePull = pullDistance.clamp(0.0, maxAvailableHeight);
    final path = buildTeardropPath(
      centerX: centerX,
      pullDistance: effectivePull,
      progress: t,
    );

    canvas.save();
    if (anchorY != 0.0) {
      canvas.translate(0.0, anchorY);
    }

    // Subtle soft glow behind the teardrop bead when armed.
    final beadRadius = (4.5 + 4.8 * math.min(t, 1.15)).clamp(4.0, 10.5);
    final beadCenter = Offset(
      centerX,
      math.max(beadRadius + 2.0, effectivePull),
    );
    if (t > 0.25) {
      final glowAlpha = armed ? 0.36 : 0.16 * t.clamp(0.0, 1.0);
      final glowPaint = Paint()
        ..color = fillColor.withValues(alpha: glowAlpha)
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          armed ? 10.0 : 6.0,
        );
      canvas.drawCircle(beadCenter, beadRadius * 1.45, glowPaint);
    }

    final bodyPaint = Paint()
      ..color = fillColor.withValues(alpha: armed ? 0.94 : 0.78)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawPath(path, bodyPaint);

    // Crisp luminous inner specular dot inside the teardrop light bead.
    final corePaint = Paint()
      ..color = beadHighlightColor.withValues(alpha: armed ? 0.92 : 0.65)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawCircle(beadCenter, beadRadius * 0.36, corePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant LiquidLampCordPainter oldDelegate) =>
      oldDelegate.pullDistance != pullDistance ||
      oldDelegate.threshold != threshold ||
      oldDelegate.idleColor != idleColor ||
      oldDelegate.armedColor != armedColor ||
      oldDelegate.beadHighlightColor != beadHighlightColor ||
      oldDelegate.anchorX != anchorX ||
      oldDelegate.anchorY != anchorY;
}

/// Top AppBar wrapper adding a semi-fluid "pull-down lamp cord" gesture to
/// toggle global `uiMode` (`Room <-> Studio`).
///
/// - Bound strictly to vertical downward drags starting directly on the AppBar
///   header (zero conflict with Android top-edge notification shade or list
///   pull-to-refresh below).
/// - Uses an unbounded [AnimationController] whose [Ticker] stays completely
///   idle at rest (`0` background frames) and paints inside a [RepaintBoundary].
/// - Preserves TalkBack / VoiceOver discoverability via [CustomSemanticsAction].
final class LiquidAppBarPullSwitch extends StatefulWidget
    implements PreferredSizeWidget {
  const LiquidAppBarPullSwitch({
    super.key,
    required this.child,
    required this.isRoomMode,
    required this.idleColor,
    required this.armedColor,
    required this.beadHighlightColor,
    required this.onToggleMode,
    this.threshold = LiquidSpringPhysics.defaultPullThreshold,
    this.maxPull = 92.0,
    this.resistance = 68.0,
  });

  final PreferredSizeWidget child;
  final bool isRoomMode;
  final Color idleColor;
  final Color armedColor;
  final Color beadHighlightColor;
  final VoidCallback onToggleMode;
  final double threshold;
  final double maxPull;
  final double resistance;

  @override
  Size get preferredSize => child.preferredSize;

  @override
  State<LiquidAppBarPullSwitch> createState() => _LiquidAppBarPullSwitchState();
}

final class _LiquidAppBarPullSwitchState extends State<LiquidAppBarPullSwitch>
    with SingleTickerProviderStateMixin {
  late final AnimationController _springController;
  double _rawDragY = 0.0;
  bool _crossedThreshold = false;

  @visibleForTesting
  bool get isTickerActiveForTesting => _springController.isAnimating;

  @override
  void initState() {
    super.initState();
    _springController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void dispose() {
    _springController.dispose();
    super.dispose();
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _springController.stop();
    _springController.value = 0.0;
    _rawDragY = 0.0;
    _crossedThreshold = false;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final nextRaw = (_rawDragY + details.delta.dy).clamp(0.0, 260.0);
    if (nextRaw == _rawDragY) return;
    _rawDragY = nextRaw;
    final displacement = LiquidSpringPhysics.rubberBand(
      _rawDragY,
      maxPull: widget.maxPull,
      resistance: widget.resistance,
    );
    _springController.value = displacement;

    final nowCrossed = displacement >= widget.threshold;
    if (nowCrossed && !_crossedThreshold) {
      _crossedThreshold = true;
      unawaited(HapticFeedback.selectionClick());
    } else if (!nowCrossed && _crossedThreshold) {
      _crossedThreshold = false;
    }
  }

  void _finishDrag({required double velocity, required bool allowTrigger}) {
    final current = _springController.value;
    final shouldTrigger =
        allowTrigger && _rawDragY > 0.0 && current >= widget.threshold;
    _rawDragY = 0.0;
    _crossedThreshold = false;

    if (shouldTrigger) {
      unawaited(HapticFeedback.mediumImpact());
      widget.onToggleMode();
    }

    if (current <= 0.01) {
      _springController.value = 0.0;
      return;
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      _springController.value = 0.0;
      return;
    }

    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: current,
      end: 0.0,
      velocity: velocity.clamp(-1800.0, 1800.0),
    );
    unawaited(_springController.animateWith(sim));
  }

  @override
  Widget build(BuildContext context) {
    final actionLabel = widget.isRoomMode
        ? 'Switch to Studio mode'
        : 'Switch to Room mode';
    final overlayHeight = widget.maxPull + 24.0;

    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        CustomSemanticsAction(label: actionLabel): widget.onToggleMode,
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          GestureDetector(
            key: const ValueKey<String>('liquid-appbar-pull-detector'),
            behavior: HitTestBehavior.translucent,
            onVerticalDragStart: _onVerticalDragStart,
            onVerticalDragUpdate: _onVerticalDragUpdate,
            onVerticalDragEnd: (details) => _finishDrag(
              velocity: details.primaryVelocity ?? 0.0,
              allowTrigger: true,
            ),
            onVerticalDragCancel: () =>
                _finishDrag(velocity: 0.0, allowTrigger: false),
            child: widget.child,
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: -overlayHeight,
            height: overlayHeight,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _springController,
                  builder: (context, _) {
                    final pull = _springController.value.clamp(
                      0.0,
                      widget.maxPull + 12.0,
                    );
                    if (pull <= 0.5) return const SizedBox.shrink();
                    return CustomPaint(
                      key: const ValueKey<String>('liquid-lamp-cord-paint'),
                      size: Size.infinite,
                      painter: LiquidLampCordPainter(
                        pullDistance: pull,
                        threshold: widget.threshold,
                        idleColor: widget.idleColor,
                        armedColor: widget.armedColor,
                        beadHighlightColor: widget.beadHighlightColor,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom composer wrapper providing a gentle downward tactile tug (`~28–36dp`)
/// with volume-preserving squash-and-stretch and velocity-seeded spring rebound
/// to toggle global `uiMode` right under the resting thumb.
///
/// Strictly orthogonal to tap-to-type and upward hold/slide-to-cancel voice
/// gestures; set [enabled] to `false` whenever voice recording is active.
final class LiquidBubbleTugWrapper extends StatefulWidget {
  const LiquidBubbleTugWrapper({
    super.key,
    required this.child,
    required this.onToggleMode,
    this.enabled = true,
    this.canStartDrag,
    this.threshold = LiquidSpringPhysics.defaultTugThreshold,
    this.maxPull = 48.0,
    this.resistance = 42.0,
  });

  final Widget child;
  final VoidCallback onToggleMode;
  final bool enabled;

  /// Optional synchronous guard checked on drag start and update so pointer
  /// events that begin in the same frame (such as holding a voice mic button)
  /// cancel the downward tug immediately without waiting for a widget rebuild.
  final bool Function()? canStartDrag;
  final double threshold;
  final double maxPull;
  final double resistance;

  @override
  State<LiquidBubbleTugWrapper> createState() => _LiquidBubbleTugWrapperState();
}

final class _LiquidBubbleTugWrapperState extends State<LiquidBubbleTugWrapper>
    with SingleTickerProviderStateMixin {
  late final AnimationController _springController;
  double _rawDragY = 0.0;
  bool _crossedThreshold = false;
  bool _dragActive = false;

  bool get _canDragNow =>
      widget.enabled && (widget.canStartDrag?.call() ?? true);

  @visibleForTesting
  bool get isTickerActiveForTesting => _springController.isAnimating;

  @override
  void initState() {
    super.initState();
    _springController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  void _cancelDragState() {
    _dragActive = false;
    _rawDragY = 0.0;
    _crossedThreshold = false;
    _springController.stop();
    _springController.value = 0.0;
  }

  @override
  void didUpdateWidget(covariant LiquidBubbleTugWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled &&
        oldWidget.enabled &&
        (_dragActive || _springController.value.abs() > 0)) {
      _cancelDragState();
    }
  }

  @override
  void dispose() {
    _springController.dispose();
    super.dispose();
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (!_canDragNow) {
      _cancelDragState();
      return;
    }
    _springController.stop();
    _springController.value = 0.0;
    _dragActive = true;
    _rawDragY = 0.0;
    _crossedThreshold = false;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_dragActive || !_canDragNow) {
      if (_springController.value > 0 || _dragActive) {
        _cancelDragState();
      }
      return;
    }
    final nextRaw = (_rawDragY + details.delta.dy).clamp(0.0, 140.0);
    if (nextRaw == _rawDragY) return;
    _rawDragY = nextRaw;
    final displacement = LiquidSpringPhysics.rubberBand(
      _rawDragY,
      maxPull: widget.maxPull,
      resistance: widget.resistance,
    );
    _springController.value = displacement;

    final nowCrossed = displacement >= widget.threshold;
    if (nowCrossed && !_crossedThreshold) {
      _crossedThreshold = true;
      unawaited(HapticFeedback.selectionClick());
    } else if (!nowCrossed && _crossedThreshold) {
      _crossedThreshold = false;
    }
  }

  void _finishDrag({required double velocity, required bool allowTrigger}) {
    final wasActive = _dragActive;
    final current = _springController.value;
    final shouldTrigger =
        wasActive &&
        _canDragNow &&
        allowTrigger &&
        _rawDragY > 0.0 &&
        current >= widget.threshold;
    _dragActive = false;
    _rawDragY = 0.0;
    _crossedThreshold = false;

    if (shouldTrigger) {
      unawaited(HapticFeedback.mediumImpact());
      widget.onToggleMode();
    }

    if (current <= 0.01) {
      _springController.value = 0.0;
      return;
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      _springController.value = 0.0;
      return;
    }

    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: current,
      end: 0.0,
      velocity: velocity.clamp(-1400.0, 1400.0),
    );
    unawaited(_springController.animateWith(sim));
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey<String>('liquid-composer-tug-detector'),
      behavior: HitTestBehavior.translucent,
      onVerticalDragStart: widget.enabled ? _onVerticalDragStart : null,
      onVerticalDragUpdate: widget.enabled ? _onVerticalDragUpdate : null,
      onVerticalDragEnd: widget.enabled
          ? (details) => _finishDrag(
              velocity: details.primaryVelocity ?? 0.0,
              allowTrigger: true,
            )
          : null,
      onVerticalDragCancel: widget.enabled
          ? () => _finishDrag(velocity: 0.0, allowTrigger: false)
          : null,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _springController,
          child: widget.child,
          builder: (context, child) {
            final displacement = _springController.value;
            if (displacement.abs() <= 0.05) {
              return child!;
            }
            final t = LiquidSpringPhysics.progress(
              displacement.abs(),
              threshold: widget.threshold,
            );
            final scale = displacement >= 0
                ? LiquidSpringPhysics.squashAndStretch(t)
                : (
                    scaleX: (1.0 - 0.04 * t).clamp(0.92, 1.0),
                    scaleY: (1.0 + 0.05 * t).clamp(1.0, 1.08),
                  );
            final dy = (displacement * 0.28).clamp(-6.0, 14.0);
            return Transform.translate(
              offset: Offset(0.0, dy),
              child: Transform(
                alignment: Alignment.bottomCenter,
                transform: Matrix4.diagonal3Values(
                  scale.scaleX,
                  scale.scaleY,
                  1.0,
                ),
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Immutable pull-state snapshot published from a decoupled floating header
/// trigger ([LiquidFloatingPullTrigger]) to a top-level unclipped
/// [LiquidPullTeardropOverlay] sibling inside a `Stack`.
@immutable
final class LiquidPullOverlayState {
  const LiquidPullOverlayState({
    this.pullDistance = 0.0,
    this.threshold = LiquidSpringPhysics.defaultPullThreshold,
    this.anchorX,
    this.anchorY = 0.0,
  });

  static const LiquidPullOverlayState idle = LiquidPullOverlayState();

  final double pullDistance;
  final double threshold;
  final double? anchorX;
  final double anchorY;
}

/// Lightweight [ValueNotifier] bridging a floating header pull gesture with an
/// unclipped top-level teardrop `CustomPaint` overlay.
final class LiquidPullOverlayController
    extends ValueNotifier<LiquidPullOverlayState> {
  LiquidPullOverlayController() : super(LiquidPullOverlayState.idle);

  bool _disposed = false;

  void update({
    required double pullDistance,
    required double threshold,
    double? anchorX,
    double anchorY = 0.0,
  }) {
    if (_disposed) return;
    value = LiquidPullOverlayState(
      pullDistance: pullDistance,
      threshold: threshold,
      anchorX: anchorX,
      anchorY: anchorY,
    );
  }

  void reset() {
    if (_disposed) return;
    if (value.pullDistance != 0.0) {
      value = LiquidPullOverlayState.idle;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Decoupled vertical pull-down trigger for floating top-bar header pills
/// (such as the Unified Archipelago Home title island).
///
/// Unlike [LiquidAppBarPullSwitch], this widget does NOT clip or host the
/// teardrop painter inside its own subtree; instead it publishes elastic spring
/// state to [overlayController] so a top-level [LiquidPullTeardropOverlay]
/// paints the lamp cord completely unclipped over the entire viewport.
final class LiquidFloatingPullTrigger extends StatefulWidget {
  const LiquidFloatingPullTrigger({
    super.key,
    required this.child,
    required this.overlayController,
    required this.stackKey,
    required this.isRoomMode,
    required this.onToggleMode,
    this.threshold = LiquidSpringPhysics.defaultPullThreshold,
    this.maxPull = 92.0,
    this.resistance = 68.0,
  });

  final Widget child;
  final LiquidPullOverlayController overlayController;
  final GlobalKey stackKey;
  final bool isRoomMode;
  final VoidCallback onToggleMode;
  final double threshold;
  final double maxPull;
  final double resistance;

  @override
  State<LiquidFloatingPullTrigger> createState() =>
      _LiquidFloatingPullTriggerState();
}

final class _LiquidFloatingPullTriggerState
    extends State<LiquidFloatingPullTrigger>
    with SingleTickerProviderStateMixin {
  late final AnimationController _springController;
  final GlobalKey _triggerKey = GlobalKey();
  double _rawDragY = 0.0;
  bool _crossedThreshold = false;
  double? _anchorX;
  double _anchorY = 0.0;

  @override
  void initState() {
    super.initState();
    _springController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_syncOverlay);
  }

  @override
  void didUpdateWidget(covariant LiquidFloatingPullTrigger oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.overlayController, widget.overlayController)) {
      final previous = oldWidget.overlayController;
      scheduleMicrotask(previous.reset);
    }
  }

  @override
  void dispose() {
    _springController.removeListener(_syncOverlay);
    _springController.dispose();
    final controller = widget.overlayController;
    scheduleMicrotask(controller.reset);
    super.dispose();
  }

  void _measureAnchor() {
    final stackBox =
        widget.stackKey.currentContext?.findRenderObject() as RenderBox?;
    final triggerBox =
        _triggerKey.currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null ||
        triggerBox == null ||
        !stackBox.hasSize ||
        !triggerBox.hasSize) {
      return;
    }
    final bottomCenter = triggerBox.localToGlobal(
      Offset(triggerBox.size.width * 0.5, triggerBox.size.height - 1.0),
      ancestor: stackBox,
    );
    _anchorX = bottomCenter.dx;
    _anchorY = bottomCenter.dy.clamp(0.0, stackBox.size.height);
  }

  void _syncOverlay() {
    final pull = _springController.value.clamp(0.0, widget.maxPull + 12.0);
    if (pull <= 0.5) {
      widget.overlayController.reset();
      return;
    }
    widget.overlayController.update(
      pullDistance: pull,
      threshold: widget.threshold,
      anchorX: _anchorX,
      anchorY: _anchorY,
    );
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _springController.stop();
    _springController.value = 0.0;
    _rawDragY = 0.0;
    _crossedThreshold = false;
    _measureAnchor();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final nextRaw = (_rawDragY + details.delta.dy).clamp(0.0, 260.0);
    if (nextRaw == _rawDragY) return;
    _rawDragY = nextRaw;
    final displacement = LiquidSpringPhysics.rubberBand(
      _rawDragY,
      maxPull: widget.maxPull,
      resistance: widget.resistance,
    );
    _springController.value = displacement;

    final nowCrossed = displacement >= widget.threshold;
    if (nowCrossed && !_crossedThreshold) {
      _crossedThreshold = true;
      unawaited(HapticFeedback.selectionClick());
    } else if (!nowCrossed && _crossedThreshold) {
      _crossedThreshold = false;
    }
  }

  void _finishDrag({required double velocity, required bool allowTrigger}) {
    final current = _springController.value;
    final shouldTrigger =
        allowTrigger && _rawDragY > 0.0 && current >= widget.threshold;
    _rawDragY = 0.0;
    _crossedThreshold = false;

    if (shouldTrigger) {
      unawaited(HapticFeedback.mediumImpact());
      widget.onToggleMode();
    }

    if (current <= 0.01 || MediaQuery.disableAnimationsOf(context)) {
      _springController.value = 0.0;
      widget.overlayController.reset();
      return;
    }

    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: current,
      end: 0.0,
      velocity: velocity.clamp(-1800.0, 1800.0),
    );
    unawaited(_springController.animateWith(sim));
  }

  @override
  Widget build(BuildContext context) {
    final actionLabel = widget.isRoomMode
        ? 'Switch to Studio mode'
        : 'Switch to Room mode';

    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        CustomSemanticsAction(label: actionLabel): widget.onToggleMode,
      },
      child: GestureDetector(
        key: _triggerKey,
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: (details) => _finishDrag(
          velocity: details.primaryVelocity ?? 0.0,
          allowTrigger: true,
        ),
        onVerticalDragCancel: () =>
            _finishDrag(velocity: 0.0, allowTrigger: false),
        child: widget.child,
      ),
    );
  }
}

/// Top-level unclipped `Stack` overlay that paints [LiquidLampCordPainter]
/// whenever [controller] reports an active pull displacement (`> 0.5dp`).
final class LiquidPullTeardropOverlay extends StatelessWidget {
  const LiquidPullTeardropOverlay({
    super.key,
    required this.controller,
    required this.idleColor,
    required this.armedColor,
    required this.beadHighlightColor,
  });

  final LiquidPullOverlayController controller;
  final Color idleColor;
  final Color armedColor;
  final Color beadHighlightColor;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: ValueListenableBuilder<LiquidPullOverlayState>(
            valueListenable: controller,
            builder: (context, state, _) {
              if (state.pullDistance <= 0.5) {
                return const SizedBox.shrink();
              }
              return CustomPaint(
                key: const ValueKey<String>('liquid-lamp-cord-paint'),
                size: Size.infinite,
                painter: LiquidLampCordPainter(
                  pullDistance: state.pullDistance,
                  threshold: state.threshold,
                  idleColor: idleColor,
                  armedColor: armedColor,
                  beadHighlightColor: beadHighlightColor,
                  anchorX: state.anchorX,
                  anchorY: state.anchorY,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
