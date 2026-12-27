import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

const double _kFlipAxisLockPx = 6.0;
const double _kFlipHorizSpanPx = 86.0;
const double _kFlipVertSpanPx = 70.0;
const double _kFlipCommitVelocityPxPerSec = 220.0;
const double _kFlipPerspective = 0.0022;

/// Reusable **4-Way 180-Degree 3D Flip Tile** (ADR 0014 Section 2.4).
///
/// Used for high-salience boolean controls (`BYPASS PERMISSIONS`,
/// `ROOM <-> STUDIO`, etc.):
/// - Tap to flip `180°` around Y-axis with 3D perspective.
/// - Or scrub 1:1 in any of the 4 cardinal directions (`left/right` -> `rotateY`,
///   `up/down` -> `rotateX`) from either face.
/// - Counter-rotates past `±90°` so labels never mirror, enforces Android `24dp`
///   edge exclusion, respects `MediaQuery.disableAnimations`, and runs zero
///   idle tickers.
final class SkyIslandFlipTile extends StatefulWidget {
  const SkyIslandFlipTile({
    super.key,
    required this.label,
    required this.value,
    required this.onTitle,
    required this.offTitle,
    required this.onChanged,
    this.accentColor,
    this.onIcon = Icons.shield_outlined,
    this.offIcon = Icons.lock_outline_rounded,
  });

  final String label;
  final bool value;
  final String onTitle;
  final String offTitle;
  final ValueChanged<bool> onChanged;
  final Color? accentColor;
  final IconData onIcon;
  final IconData offIcon;

  @override
  State<SkyIslandFlipTile> createState() => SkyIslandFlipTileState();
}

@visibleForTesting
final class SkyIslandFlipTileState extends State<SkyIslandFlipTile>
    with SingleTickerProviderStateMixin {
  late final AnimationController _angleController;

  bool _verticalAxis = false;
  bool _axisLocked = false;
  bool _dragging = false;
  int? _activePointerId;
  Offset _downGlobalPos = Offset.zero;
  double _maxDrift = 0.0;
  VelocityTracker? _velocityTracker;
  bool _crossedMid = false;
  int _animEpoch = 0;

  late bool _baseFaceValue;
  bool? _pendingTargetValue;

  @visibleForTesting
  bool get isTickerActiveForTesting => _angleController.isAnimating;

  @visibleForTesting
  double get currentAngleRadForTesting => _angleController.value;

  @override
  void initState() {
    super.initState();
    _baseFaceValue = widget.value;
    _angleController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didUpdateWidget(covariant SkyIslandFlipTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && oldWidget.value != widget.value) {
      if (_pendingTargetValue == null) {
        _baseFaceValue = oldWidget.value;
        _verticalAxis = false;
        _animateAngleTo(
          widget.value ? -math.pi : math.pi,
          velocity: widget.value ? -3.0 : 3.0,
          commitTarget: widget.value,
        );
      } else if (widget.value != _pendingTargetValue) {
        if (widget.value == _baseFaceValue) {
          _animateAngleTo(
            0.0,
            velocity: 0.0,
            commitTarget: _baseFaceValue,
          );
        } else {
          _pendingTargetValue = widget.value;
        }
      }
    }
  }

  @override
  void dispose() {
    _angleController.dispose();
    super.dispose();
  }

  void _animateAngleTo(
    double target, {
    required double velocity,
    required bool? commitTarget,
  }) {
    if (!mounted) return;
    final epoch = ++_animEpoch;
    if (MediaQuery.disableAnimationsOf(context)) {
      _angleController.stop();
      _baseFaceValue = widget.value;
      _pendingTargetValue = null;
      _angleController.value = 0.0;
      setState(() {});
      return;
    }
    _pendingTargetValue = commitTarget;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: _angleController.value,
      end: target,
      velocity: velocity,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.angleTolerance,
    );
    unawaited(
      _angleController.animateWith(sim).whenComplete(() {
        if (!mounted || epoch != _animEpoch) return;
        if (!_dragging) {
          _baseFaceValue = widget.value;
          _pendingTargetValue = null;
          _angleController.value = 0.0;
        }
      }),
    );
  }

  void _flipByTap() {
    final next = !widget.value;
    _baseFaceValue = widget.value;
    _pendingTargetValue = next;
    _verticalAxis = false;
    _axisLocked = false;
    unawaited(HapticFeedback.mediumImpact());
    widget.onChanged(next);
    if (!mounted) return;
    _animateAngleTo(
      next ? -math.pi : math.pi,
      velocity: next ? -3.4 : 3.4,
      commitTarget: next,
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    _animEpoch++;
    _angleController.stop();
    if (_pendingTargetValue != null) {
      _pendingTargetValue = null;
      _angleController.value = 0.0;
    }
    _baseFaceValue = widget.value;
    _activePointerId = event.pointer;
    _downGlobalPos = event.position;
    _maxDrift = 0.0;
    _dragging = true;
    _axisLocked = false;
    _crossedMid = false;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    _velocityTracker?.addPosition(event.timeStamp, event.position);
    final delta = event.position - _downGlobalPos;
    final dist = delta.distance;
    if (dist > _maxDrift) _maxDrift = dist;

    if (!_axisLocked) {
      if (dist < _kFlipAxisLockPx) return;
      _axisLocked = true;
      _verticalAxis = delta.dy.abs() > delta.dx.abs();
    }

    final double nextAngle;
    if (_verticalAxis) {
      nextAngle = (-delta.dy / _kFlipVertSpanPx * math.pi)
          .clamp(-math.pi, math.pi);
    } else {
      nextAngle = (delta.dx / _kFlipHorizSpanPx * math.pi)
          .clamp(-math.pi, math.pi);
    }

    final nowMid = nextAngle.abs() >= math.pi * 0.5;
    if (nowMid != _crossedMid) {
      _crossedMid = nowMid;
      unawaited(HapticFeedback.mediumImpact());
    }
    _angleController.value = nextAngle;
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _dragging = false;

    if (!_axisLocked && _maxDrift < _kFlipAxisLockPx) {
      _velocityTracker = null;
      setState(() {});
      _flipByTap();
      return;
    }

    final angle = _angleController.value.clamp(-math.pi, math.pi);
    final v = _velocityTracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _velocityTracker = null;
    final axisSpeed = _verticalAxis ? -v.dy : v.dx;
    final span = _verticalAxis ? _kFlipVertSpanPx : _kFlipHorizSpanPx;

    final bool shouldCommitFlip;
    final double targetAngle;
    if (angle.abs() >= math.pi * 0.5) {
      shouldCommitFlip = true;
      targetAngle = angle >= 0.0 ? math.pi : -math.pi;
    } else if (axisSpeed.abs() > _kFlipCommitVelocityPxPerSec &&
        angle.abs() > 0.14 &&
        angle * axisSpeed > 0.0) {
      shouldCommitFlip = true;
      targetAngle = axisSpeed >= 0.0 ? math.pi : -math.pi;
    } else {
      shouldCommitFlip = false;
      targetAngle = 0.0;
    }

    final nextValue = shouldCommitFlip ? !_baseFaceValue : _baseFaceValue;
    _pendingTargetValue = nextValue;
    if (nextValue != widget.value) {
      if (!_crossedMid && shouldCommitFlip) {
        unawaited(HapticFeedback.mediumImpact());
      }
      widget.onChanged(nextValue);
      if (!mounted) return;
    }
    setState(() {});
    final angularVel = (axisSpeed / span * math.pi).clamp(-9.0, 9.0);
    _animateAngleTo(
      targetAngle,
      velocity: angularVel,
      commitTarget: nextValue,
    );
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _velocityTracker = null;
    _dragging = false;
    setState(() {});
    _animateAngleTo(0.0, velocity: 0.0, commitTarget: _baseFaceValue);
  }

  Widget _buildCachedFace({
    required SkyIslandPalette palette,
    required Color accent,
    required bool showingOn,
  }) {
    final frontSurface =
        Color.lerp(palette.surfaceBase, accent, 0.14) ?? palette.surfaceBase;
    final backSurface = palette.surfaceBackFace;

    return RepaintBoundary(
      key: ValueKey<String>(showingOn ? 'sky-flip-face-on' : 'sky-flip-face-off'),
      child: SkyIslandSurface(
        sizeClass: SkyIslandSizeClass.standard,
        padding: SkyIslandTokens.standardPadding,
        baseColor: showingOn ? frontSurface : backSurface,
        accentColor: showingOn ? accent : palette.hairline,
        altitude: _dragging
            ? SkyIslandAltitude.ephemeralFocus
            : SkyIslandAltitude.anchoredChrome,
        rimStrength: showingOn
            ? SkyIslandTokens.rimStrengthHero
            : SkyIslandTokens.rimStrengthSubtle,
        rimWidth: _dragging
            ? SkyIslandTokens.rimWidthActive
            : SkyIslandTokens.rimWidthDefault,
        skylightTint: showingOn
            ? SkyIslandTokens.skylightTintHero
            : SkyIslandTokens.skylightTintSubtle,
        glowStrength: showingOn
            ? (_dragging
                  ? SkyIslandTokens.glowStrengthActive
                  : SkyIslandTokens.glowStrengthSubtle)
            : SkyIslandTokens.glowStrengthOff,
        opacity: showingOn
            ? SkyIslandTokens.surfaceOpacityResting
            : SkyIslandTokens.surfaceOpacityElevated,
        child: SkyIslandStandardTileContent(
          label: widget.label,
          labelColor: showingOn ? accent : palette.inkMuted,
          trailing: Icon(
            showingOn ? widget.onIcon : widget.offIcon,
            size: SkyIslandTokens.iconSizeMd,
            color: showingOn
                ? accent
                : palette.inkMuted.withValues(
                    alpha: SkyIslandTokens.alphaSecondaryLabel,
                  ),
          ),
          bottom: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  showingOn ? widget.onTitle : widget.offTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    showingOn ? palette.inkPrimary : palette.inkMuted,
                    size: SkyIslandTokens.textLabel,
                    weight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '✥',
                style: SkyIslandTokens.monoStyle(
                  (showingOn ? accent : palette.inkMuted).withValues(
                    alpha: SkyIslandTokens.alphaSecondaryLabel,
                  ),
                  size: SkyIslandTokens.textLabel,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.confirmAccent;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final onFace = _buildCachedFace(
      palette: palette,
      accent: accent,
      showingOn: true,
    );
    final offFace = _buildCachedFace(
      palette: palette,
      accent: accent,
      showingOn: false,
    );

    return Semantics(
      button: true,
      toggled: widget.value,
      label:
          '${widget.label}: ${widget.value ? widget.onTitle : widget.offTitle}',
      onTap: _flipByTap,
      child: Listener(
        key: const ValueKey<String>('sky-flip-tile'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: AnimatedBuilder(
          animation: _angleController,
          builder: (context, _) {
            final angle = disableAnimations
                ? 0.0
                : _angleController.value.clamp(-math.pi, math.pi);
            final flippedPastMid = angle.abs() >= math.pi * 0.5;
            final idleFace =
                (!_dragging &&
                        !_angleController.isAnimating &&
                        _pendingTargetValue == null)
                    ? widget.value
                    : _baseFaceValue;
            final showingOn = flippedPastMid ? !idleFace : idleFace;

            final matrix = Matrix4.identity()
              ..setEntry(3, 2, _kFlipPerspective);
            if (_verticalAxis) {
              matrix.rotateX(angle);
            } else {
              matrix.rotateY(angle);
            }

            // Counter-rotate around the active flip axis past 90° so text
            // never mirrors.
            final innerMatrix = Matrix4.identity();
            if (flippedPastMid) {
              if (_verticalAxis) {
                innerMatrix.rotateX(math.pi);
              } else {
                innerMatrix.rotateY(math.pi);
              }
            }

            return Transform(
              alignment: Alignment.center,
              transform: matrix,
              child: Transform(
                alignment: Alignment.center,
                transform: innerMatrix,
                child: IndexedStack(
                  index: showingOn ? 0 : 1,
                  children: <Widget>[onFace, offFace],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
