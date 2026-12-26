import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart'
    show GestureDisposition, OneSequenceGestureRecognizer;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_tokens.dart';

/// Immutable 120Hz gesture pose for [SkyIslandTearOffChip].
@immutable
final class _TearOffChipPose {
  const _TearOffChipPose({
    this.offset = Offset.zero,
    this.rotation = 0.0,
    this.scale = 1.0,
    this.opacity = 1.0,
    this.tension = 0.0,
    this.isActive = false,
    this.isArmed = false,
    this.isShattering = false,
    this.shatterProgress = 0.0,
  });

  static const _TearOffChipPose idle = _TearOffChipPose();

  final Offset offset;
  final double rotation;
  final double scale;
  final double opacity;
  final double tension;
  final bool isActive;
  final bool isArmed;
  final bool isShattering;
  final double shatterProgress;
}

/// Clips horizontally to the viewport width while leaving vertical sky space
/// unclipped so [SkyIslandTearOffChip] widgets inside a horizontal strip can
/// be pulled upward cleanly without hard-edge clipping.
final class SkyIslandHorizontalTearOffClip extends StatelessWidget {
  const SkyIslandHorizontalTearOffClip({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      clipper: const _HorizontalOnlyTearOffClipper(),
      child: child,
    );
  }
}

final class _HorizontalOnlyTearOffClipper extends CustomClipper<Rect> {
  const _HorizontalOnlyTearOffClipper();

  static const double _kVerticalHeadroom = 240.0;
  static const double _kVerticalBottomRoom = 80.0;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    0.0,
    -_kVerticalHeadroom,
    size.width,
    size.height + _kVerticalBottomRoom,
  );

  @override
  bool shouldReclip(covariant _HorizontalOnlyTearOffClipper oldClipper) =>
      false;
}

/// Unified elastic tear-off dismiss primitive for staged chips (quotes,
/// attachments, staged voice clips, and Home session references) — ZERO visual
/// `×` close buttons.
///
/// Built on a zero-rebuild [ValueNotifier] + [Transform] + [RepaintBoundary]
/// pipeline so 120Hz drags never trigger widget rebuilds:
/// - Single-finger drag **UP or OUT** (`>= 10dp`, respecting horizontal strip
///   scrolling when [allowHorizontalScrollCoexistence] is `true`) pulls the
///   chip away with rubber-band resistance, subtle tilt, and tension contraction.
/// - Crossing [tearThreshold] (`40dp`) fires `HapticFeedback.mediumImpact()`,
///   shifts the chip rim to `palette.dangerAccent`, and displays a backed
///   `RELEASE TO REMOVE` micro-cue.
/// - Releasing past threshold runs a crisp shatter/fade-out and invokes
///   [onDismiss]; releasing early springs gently back via [LiquidSpringPhysics]
///   with zero idle tickers.
/// - Native child taps (play/pause, expand/collapse, retry) remain 100% intact.
/// - Exposes an invisible [CustomSemanticsAction] for TalkBack / accessibility.
final class SkyIslandTearOffChip extends StatefulWidget {
  const SkyIslandTearOffChip({
    super.key,
    required this.child,
    required this.onDismiss,
    required this.dismissSemanticLabel,
    this.allowHorizontalScrollCoexistence = false,
    this.borderRadius = SkyIslandTokens.composerChipRadius,
    this.engageDistance = SkyIslandTokens.tearOffChipEngagePx,
    this.tearThreshold = SkyIslandTokens.tearOffChipThresholdPx,
  });

  final Widget child;
  final VoidCallback? onDismiss;
  final String dismissSemanticLabel;
  final bool allowHorizontalScrollCoexistence;
  final double borderRadius;
  final double engageDistance;
  final double tearThreshold;

  @override
  State<SkyIslandTearOffChip> createState() => SkyIslandTearOffChipState();
}

@visibleForTesting
final class SkyIslandTearOffChipState extends State<SkyIslandTearOffChip>
    with SingleTickerProviderStateMixin {
  final ValueNotifier<_TearOffChipPose> _poseNotifier =
      ValueNotifier<_TearOffChipPose>(_TearOffChipPose.idle);
  late final AnimationController _animController;

  Offset _downGlobal = Offset.zero;
  Offset _lastRawDelta = Offset.zero;
  bool _isArmed = false;
  bool _rebounding = false;
  bool _shattering = false;
  bool _dismissFired = false;
  int _animSeq = 0;

  _TearOffChipPose _animStartPose = _TearOffChipPose.idle;
  Offset _shatterDrift = Offset.zero;

  @visibleForTesting
  bool get isArmedForTesting => _poseNotifier.value.isArmed;

  @visibleForTesting
  bool get isDraggingForTesting => _poseNotifier.value.isActive;

  @visibleForTesting
  bool get isTickerActiveForTesting => _animController.isAnimating;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onAnimTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _animController.isAnimating) {
      _animController.stop();
      _animController.value = 0.0;
      if (_shattering) {
        _shattering = false;
        _poseNotifier.value = _TearOffChipPose.idle;
        _fireDismissOnce();
      } else if (_rebounding) {
        _rebounding = false;
        _poseNotifier.value = _TearOffChipPose.idle;
      }
    }
  }

  @override
  void didUpdateWidget(covariant SkyIslandTearOffChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onDismiss == null && oldWidget.onDismiss != null) {
      _cancelAnimationsAndReset();
    }
  }

  @override
  void dispose() {
    _animController
      ..removeListener(_onAnimTick)
      ..dispose();
    _poseNotifier.dispose();
    super.dispose();
  }

  void _cancelAnimationsAndReset() {
    _animSeq++;
    _rebounding = false;
    _shattering = false;
    _isArmed = false;
    _animController.stop();
    _animController.value = 0.0;
    _poseNotifier.value = _TearOffChipPose.idle;
  }

  void _fireDismissOnce() {
    if (_dismissFired) return;
    _dismissFired = true;
    widget.onDismiss?.call();
  }

  void _dismissAccessible() {
    if (widget.onDismiss == null) return;
    unawaited(HapticFeedback.mediumImpact());
    _cancelAnimationsAndReset();
    widget.onDismiss!.call();
  }

  void _onAnimTick() {
    if (!mounted) return;
    if (_rebounding) {
      final t = _animController.value.clamp(0.0, 1.2);
      _poseNotifier.value = _TearOffChipPose(
        offset: _animStartPose.offset * t,
        rotation: _animStartPose.rotation * t,
        scale: lerpDouble(1.0, _animStartPose.scale, t.clamp(0.0, 1.0))!,
        opacity: 1.0,
        tension: (_animStartPose.tension * t).clamp(0.0, 1.0),
        isActive: t > 0.01,
        isArmed: false,
      );
    } else if (_shattering) {
      final raw = _animController.value.clamp(0.0, 1.0);
      final eased = Curves.easeInCubic.transform(raw);
      _poseNotifier.value = _TearOffChipPose(
        offset: _animStartPose.offset + _shatterDrift * eased,
        rotation: _animStartPose.rotation * (1.0 + 0.35 * eased),
        scale: lerpDouble(_animStartPose.scale, 0.64, eased)!,
        opacity: (1.0 - eased).clamp(0.0, 1.0),
        tension: 1.0,
        isActive: true,
        isArmed: false,
        isShattering: true,
        shatterProgress: raw,
      );
    }
  }

  void _handleDragStart(Offset downGlobal) {
    if (widget.onDismiss == null || _shattering) return;
    if (_rebounding) {
      _animSeq++;
      _rebounding = false;
      _animController.stop();
      _animController.value = 0.0;
    }
    _downGlobal = downGlobal;
    _lastRawDelta = Offset.zero;
    _isArmed = false;
    _dismissFired = false;
  }

  void _handleDragUpdate(Offset globalPos) {
    if (widget.onDismiss == null || _shattering) return;
    final rawDelta = globalPos - _downGlobal;
    _lastRawDelta = rawDelta;
    final rawDist = rawDelta.distance;
    if (rawDist <= 0.001) return;

    final threshold = widget.tearThreshold;
    final reattach = (threshold - 8.0).clamp(
      widget.engageDistance,
      SkyIslandTokens.tearOffChipReattachPx,
    );
    if (!_isArmed && rawDist >= threshold) {
      _isArmed = true;
      unawaited(HapticFeedback.mediumImpact());
    } else if (_isArmed && rawDist < reattach) {
      _isArmed = false;
      unawaited(HapticFeedback.selectionClick());
    }

    final tension = (rawDist / threshold).clamp(0.0, 1.0);
    final visualDist = LiquidSpringPhysics.rubberBand(
      rawDist,
      maxPull: SkyIslandTokens.tearOffChipMaxPullPx,
      resistance: SkyIslandTokens.tearOffChipResistancePx,
    );
    final unit = rawDelta / rawDist;
    final visualOffset = unit * visualDist;
    final horizontalTilt = (rawDelta.dx / 180.0).clamp(
      -SkyIslandTokens.tearOffChipMaxTiltRad,
      SkyIslandTokens.tearOffChipMaxTiltRad,
    );
    final peelNudge = rawDelta.dx.abs() < 6.0 ? -0.03 * tension : 0.0;
    final scale = lerpDouble(1.0, SkyIslandTokens.tearOffChipMinScale, tension)!;

    _poseNotifier.value = _TearOffChipPose(
      offset: visualOffset,
      rotation: horizontalTilt + peelNudge,
      scale: scale,
      opacity: 1.0,
      tension: tension,
      isActive: true,
      isArmed: _isArmed,
    );
  }

  void _handleDragEnd() {
    if (_shattering) return;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_isArmed) {
      _isArmed = false;
      if (disableAnimations) {
        _poseNotifier.value = _TearOffChipPose.idle;
        _fireDismissOnce();
        return;
      }
      _startShatterDismiss();
    } else {
      _startRebound(disableAnimations: disableAnimations);
    }
  }

  void _handleDragCancel() {
    if (_shattering) return;
    _isArmed = false;
    _startRebound(disableAnimations: MediaQuery.disableAnimationsOf(context));
  }

  void _startShatterDismiss() {
    final seq = ++_animSeq;
    _shattering = true;
    _rebounding = false;
    _animStartPose = _poseNotifier.value;
    final dist = _lastRawDelta.distance;
    _shatterDrift = dist > 1.0
        ? (_lastRawDelta / dist) * 14.0
        : const Offset(0.0, -14.0);
    _animController.stop();
    _animController.value = 0.0;
    unawaited(
      _animController
          .animateTo(
            1.0,
            duration: SkyIslandTokens.tearOffChipShatterDuration,
            curve: Curves.linear,
          )
          .whenComplete(() {
            if (!mounted || seq != _animSeq) return;
            _shattering = false;
            _animController.value = 0.0;
            _poseNotifier.value = _TearOffChipPose.idle;
            _fireDismissOnce();
          }),
    );
  }

  void _startRebound({required bool disableAnimations}) {
    final current = _poseNotifier.value;
    if (disableAnimations || current.offset.distance <= 0.5) {
      _cancelAnimationsAndReset();
      return;
    }
    final seq = ++_animSeq;
    _rebounding = true;
    _shattering = false;
    _animStartPose = current;
    _animController.stop();
    _animController.value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: -2.0,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _animController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _animSeq) return;
        _rebounding = false;
        _animController.value = 0.0;
        _poseNotifier.value = _TearOffChipPose.idle;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onDismiss == null) {
      return widget.child;
    }

    final palette = SkyIslandPalette.of(context);
    final borderRadius = BorderRadius.circular(widget.borderRadius);

    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        CustomSemanticsAction(label: widget.dismissSemanticLabel):
            _dismissAccessible,
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: <Type, GestureRecognizerFactory>{
          _TearOffDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                _TearOffDragGestureRecognizer
              >(
                () => _TearOffDragGestureRecognizer(
                  engageDistance: widget.engageDistance,
                  allowHorizontalScrollCoexistence:
                      widget.allowHorizontalScrollCoexistence,
                ),
                (_TearOffDragGestureRecognizer instance) {
                  instance
                    ..engageDistance = widget.engageDistance
                    ..allowHorizontalScrollCoexistence =
                        widget.allowHorizontalScrollCoexistence
                    ..onStart = _handleDragStart
                    ..onUpdate = _handleDragUpdate
                    ..onEnd = _handleDragEnd
                    ..onCancel = _handleDragCancel;
                },
              ),
        },
        child: RepaintBoundary(
          child: ValueListenableBuilder<_TearOffChipPose>(
            valueListenable: _poseNotifier,
            child: widget.child,
            builder: (context, pose, child) {
              if (!pose.isActive && !pose.isShattering) {
                return child!;
              }
              final rimWrapped = CustomPaint(
                foregroundPainter: _TearOffChipRimPainter(
                  borderRadius: borderRadius,
                  dangerColor: palette.dangerAccent,
                  tension: pose.tension,
                  isArmed: pose.isArmed,
                  isShattering: pose.isShattering,
                  shatterProgress: pose.shatterProgress,
                ),
                child: child,
              );

              final transformedChip = Opacity(
                opacity: pose.opacity.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: pose.offset,
                  child: Transform.rotate(
                    angle: pose.rotation,
                    child: Transform.scale(
                      scale: pose.scale,
                      child: rimWrapped,
                    ),
                  ),
                ),
              );

              if (!pose.isArmed || pose.isShattering) {
                return transformedChip;
              }

              return Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.topCenter,
                children: [
                  transformedChip,
                  Positioned(
                    top: pose.offset.dy - 26.0,
                    left: -64.0,
                    right: -64.0,
                    child: IgnorePointer(
                      child: Center(
                        child: DecoratedBox(
                          key: const ValueKey<String>('tear-off-release-cue'),
                          decoration: BoxDecoration(
                            color: palette.surfaceBase.withValues(
                              alpha: SkyIslandTokens.surfaceOpacityElevated,
                            ),
                            borderRadius: BorderRadius.circular(
                              SkyIslandTokens.composerPillRadius,
                            ),
                            border: Border.all(
                              color: palette.dangerAccent.withValues(
                                alpha: SkyIslandTokens.alphaHairlineStrong,
                              ),
                              width: SkyIslandTokens.lightGlassHairlineWidth,
                            ),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: palette.shadowColor.withValues(
                                  alpha: palette.isDark ? 0.36 : 0.12,
                                ),
                                blurRadius: SkyIslandTokens.spaceSm,
                                offset: const Offset(0.0, 2.0),
                              ),
                            ],
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8.0,
                              vertical: 3.0,
                            ),
                            child: Text(
                              'RELEASE TO REMOVE',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SkyIslandTokens.monoStyle(
                                palette.dangerAccent,
                                size: SkyIslandTokens.textMicro,
                                weight: FontWeight.w700,
                                letterSpacing: SkyIslandTokens.letterSpacingArmed,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Gesture-arena-polite directional drag recognizer for [SkyIslandTearOffChip].
///
/// Leaves taps untouched for child `GestureDetector(onTap: ...)` widgets and,
/// when [allowHorizontalScrollCoexistence] is `true`, rejects purely sideways
/// drags so parent horizontal strips scroll seamlessly while claiming upward /
/// diagonal-upward tear-off pulls cleanly.
final class _TearOffDragGestureRecognizer extends OneSequenceGestureRecognizer {
  _TearOffDragGestureRecognizer({
    required this.engageDistance,
    required this.allowHorizontalScrollCoexistence,
  });

  double engageDistance;
  bool allowHorizontalScrollCoexistence;
  void Function(Offset downGlobal)? onStart;
  void Function(Offset globalPos)? onUpdate;
  VoidCallback? onEnd;
  VoidCallback? onCancel;

  int? _pointer;
  Offset _downGlobal = Offset.zero;
  bool _engaged = false;

  @override
  String get debugDescription => 'sky_island_tear_off_chip_drag';

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _downGlobal = event.position;
    _engaged = false;
    startTrackingPointer(event.pointer, event.transform);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      if (!_engaged) {
        final delta = event.position - _downGlobal;
        if (delta.distance < engageDistance) return;
        final accepted = allowHorizontalScrollCoexistence
            ? ((delta.dy < 0.0 && -delta.dy >= delta.dx.abs() * 0.55) ||
                  delta.dy.abs() >= delta.dx.abs() * 0.85)
            : (delta.dy <= 0.0 || delta.dx.abs() >= delta.dy.abs() * 0.75);
        if (accepted) {
          _engaged = true;
          resolve(GestureDisposition.accepted);
          onStart?.call(_downGlobal);
          onUpdate?.call(event.position);
        } else {
          final p = _pointer!;
          _pointer = null;
          resolve(GestureDisposition.rejected);
          stopTrackingPointer(p);
        }
        return;
      }
      onUpdate?.call(event.position);
    } else if (event is PointerUpEvent) {
      final p = _pointer!;
      final wasEngaged = _engaged;
      _pointer = null;
      _engaged = false;
      if (!wasEngaged) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(p);
      if (wasEngaged) {
        onEnd?.call();
      }
    } else if (event is PointerCancelEvent) {
      final p = _pointer!;
      final wasEngaged = _engaged;
      _pointer = null;
      _engaged = false;
      if (!wasEngaged) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(p);
      if (wasEngaged) {
        onCancel?.call();
      }
    }
  }

  @override
  void acceptGesture(int pointer) {
    // Only engage after crossing [engageDistance] along a valid tear-off vector
    // so simple taps on chips without child tap handlers never start a drag.
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer != _pointer) return;
    final wasEngaged = _engaged;
    _pointer = null;
    _engaged = false;
    stopTrackingPointer(pointer);
    if (wasEngaged) {
      onCancel?.call();
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
}

final class _TearOffChipRimPainter extends CustomPainter {
  const _TearOffChipRimPainter({
    required this.borderRadius,
    required this.dangerColor,
    required this.tension,
    required this.isArmed,
    required this.isShattering,
    required this.shatterProgress,
  });

  final BorderRadius borderRadius;
  final Color dangerColor;
  final double tension;
  final bool isArmed;
  final bool isShattering;
  final double shatterProgress;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 2.0 || size.height <= 2.0) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);

    if (isShattering) {
      final p = Curves.easeOutCubic.transform(shatterProgress.clamp(0.0, 1.0));
      final burstAlpha = ((1.0 - p) * SkyIslandTokens.alphaActiveLabel).clamp(
        0.0,
        1.0,
      );
      canvas.drawRRect(
        rrect.inflate(lerpDouble(1.0, 10.0, p)!),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = lerpDouble(1.8, 0.7, p)!
          ..color = dangerColor.withValues(alpha: burstAlpha),
      );
      return;
    }

    final clampedTension = tension.clamp(0.0, 1.0);
    if (!isArmed && clampedTension <= 0.12) return;
    final alpha = isArmed
        ? SkyIslandTokens.alphaActiveLabel
        : lerpDouble(0.0, SkyIslandTokens.alphaHairlineStrong, clampedTension)!;
    final strokeW = isArmed
        ? SkyIslandTokens.rimWidthArmed
        : SkyIslandTokens.rimWidthDefault;

    canvas.drawRRect(
      rrect.deflate(strokeW * 0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW
        ..color = dangerColor.withValues(alpha: alpha),
    );
  }

  @override
  bool shouldRepaint(covariant _TearOffChipRimPainter old) =>
      old.borderRadius != borderRadius ||
      old.dangerColor != dangerColor ||
      (old.tension - tension).abs() > 0.008 ||
      old.isArmed != isArmed ||
      old.isShattering != isShattering ||
      (old.shatterProgress - shatterProgress).abs() > 0.008;
}
