import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart'
    show GestureDisposition, OneSequenceGestureRecognizer;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_tokens.dart';

part 'sky_island_tear_off_chip_parts.dart';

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

/// Clips vertically to the scroll viewport height while leaving horizontal sky
/// space and generous vertical tilt headroom unclipped so wide
/// [SkyIslandTearOffChip] widgets inside a vertically scrollable pre-composer
/// tray can slide and tilt left/right cleanly without hard-edge clipping.
///
/// Automatically tightens the top or bottom edge to the viewport boundary when
/// a direct child vertical scrollable (`depth == 0`) actually overflows past
/// that edge so scrolled-out chips never bleed outside the tray at rest.
final class SkyIslandVerticalTearOffClip extends StatefulWidget {
  const SkyIslandVerticalTearOffClip({
    super.key,
    required this.child,
    this.topHeadroom = defaultTopHeadroom,
    this.bottomHeadroom = defaultBottomHeadroom,
  });

  /// Vertical headroom above the viewport so wide (~330dp) tilted/lifted
  /// [SkyIslandTearOffChip] widgets never get top-clipped during sideways
  /// tear-off drags or shatter bursts.
  static const double defaultTopHeadroom = 120.0;

  /// Vertical headroom below the viewport so rotated lower corners of wide
  /// [SkyIslandTearOffChip] widgets clear the clip rect during sideways drag.
  static const double defaultBottomHeadroom = 48.0;

  final Widget child;
  final double topHeadroom;
  final double bottomHeadroom;

  @override
  State<SkyIslandVerticalTearOffClip> createState() =>
      _SkyIslandVerticalTearOffClipState();
}

final class _SkyIslandVerticalTearOffClipState
    extends State<SkyIslandVerticalTearOffClip> {
  final ValueNotifier<({bool canScrollUp, bool canScrollDown})> _edgesNotifier =
      ValueNotifier<({bool canScrollUp, bool canScrollDown})>((
        canScrollUp: false,
        canScrollDown: false,
      ));
  ({bool canScrollUp, bool canScrollDown}) _pendingEdges = (
    canScrollUp: false,
    canScrollDown: false,
  );
  bool _postFrameScheduled = false;

  @override
  void dispose() {
    _edgesNotifier.dispose();
    super.dispose();
  }

  void _recordMetrics(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical) return;
    final hasOverflow = metrics.maxScrollExtent > 2.0;
    final next = (
      canScrollUp: hasOverflow && metrics.pixels > 2.0,
      canScrollDown: hasOverflow && metrics.pixels < metrics.maxScrollExtent - 2.0,
    );
    _pendingEdges = next;
    if (_edgesNotifier.value == next) return;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _edgesNotifier.value = next;
      return;
    }
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted) return;
      if (_edgesNotifier.value != _pendingEdges) {
        _edgesNotifier.value = _pendingEdges;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final trackedChild = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) {
          _recordMetrics(notification.metrics);
        }
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) {
            _recordMetrics(notification.metrics);
          }
          return false;
        },
        child: widget.child,
      ),
    );
    return ValueListenableBuilder<({bool canScrollUp, bool canScrollDown})>(
      valueListenable: _edgesNotifier,
      child: trackedChild,
      builder: (context, edges, child) => ClipRect(
        clipper: _VerticalOnlyTearOffClipper(
          topHeadroom: edges.canScrollUp ? 0.0 : widget.topHeadroom,
          bottomHeadroom: edges.canScrollDown ? 0.0 : widget.bottomHeadroom,
        ),
        child: child,
      ),
    );
  }
}

final class _VerticalOnlyTearOffClipper extends CustomClipper<Rect> {
  const _VerticalOnlyTearOffClipper({
    this.topHeadroom = SkyIslandVerticalTearOffClip.defaultTopHeadroom,
    this.bottomHeadroom = SkyIslandVerticalTearOffClip.defaultBottomHeadroom,
  });

  static const double _kHorizontalHeadroom = 240.0;

  final double topHeadroom;
  final double bottomHeadroom;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -_kHorizontalHeadroom,
    -topHeadroom,
    size.width + _kHorizontalHeadroom,
    size.height + bottomHeadroom,
  );

  @override
  bool shouldReclip(covariant _VerticalOnlyTearOffClipper oldClipper) =>
      oldClipper.topHeadroom != topHeadroom ||
      oldClipper.bottomHeadroom != bottomHeadroom;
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
    this.allowVerticalScrollCoexistence = false,
    this.borderRadius = SkyIslandTokens.composerChipRadius,
    this.engageDistance = SkyIslandTokens.tearOffChipEngagePx,
    this.tearThreshold,
  });

  final Widget child;
  final VoidCallback? onDismiss;
  final String dismissSemanticLabel;
  final bool allowHorizontalScrollCoexistence;
  final bool allowVerticalScrollCoexistence;
  final double borderRadius;
  final double engageDistance;
  final double? tearThreshold;

  double get resolvedTearThreshold =>
      tearThreshold ??
      (allowVerticalScrollCoexistence
          ? SkyIslandTokens.tearOffChipHorizontalThresholdPx
          : SkyIslandTokens.tearOffChipThresholdPx);

  @override
  State<SkyIslandTearOffChip> createState() => SkyIslandTearOffChipState();
}

@visibleForTesting
final class SkyIslandTearOffChipState extends State<SkyIslandTearOffChip>
    with SingleTickerProviderStateMixin {
  final GlobalKey _chipAnchorKey = GlobalKey();
  final OverlayPortalController _cueOverlayController =
      OverlayPortalController();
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

  @visibleForTesting
  double get opacityForTesting => _poseNotifier.value.opacity;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onAnimTick);
  }

  void _syncCueOverlay(bool visible) {
    if (!mounted) return;
    if (visible) {
      if (Overlay.maybeOf(context) != null &&
          !_cueOverlayController.isShowing) {
        _cueOverlayController.show();
      }
    } else if (_cueOverlayController.isShowing) {
      _cueOverlayController.hide();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _animController.isAnimating) {
      _animController.stop();
      _animController.value = 0.0;
      _syncCueOverlay(false);
      if (_shattering) {
        _shattering = false;
        _poseNotifier.value = _TearOffChipPose(
          offset: _animStartPose.offset + _shatterDrift,
          rotation: _animStartPose.rotation,
          scale: SkyIslandTokens.tearOffChipShatterScale,
          opacity: 0.0,
          tension: 1.0,
          isActive: false,
          isArmed: false,
          isShattering: false,
          shatterProgress: 1.0,
        );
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
    _syncCueOverlay(false);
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
        scale: lerpDouble(
          _animStartPose.scale,
          SkyIslandTokens.tearOffChipShatterScale,
          eased,
        )!,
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
    _syncCueOverlay(false);
  }

  void _handleDragUpdate(Offset globalPos) {
    if (widget.onDismiss == null || _shattering) return;
    final rawDelta = globalPos - _downGlobal;
    _lastRawDelta = rawDelta;
    final horizontalMode = widget.allowVerticalScrollCoexistence;
    final effectiveDelta = horizontalMode
        ? Offset(rawDelta.dx, rawDelta.dy * 0.25)
        : rawDelta;
    final rawDist = horizontalMode ? rawDelta.dx.abs() : rawDelta.distance;
    final effectiveDist = effectiveDelta.distance;
    if (rawDist <= 0.001 || effectiveDist <= 0.001) return;

    final threshold = widget.resolvedTearThreshold;
    final reattach = (threshold - SkyIslandTokens.spaceSm).clamp(
      widget.engageDistance,
      math.max(widget.engageDistance, threshold - SkyIslandTokens.spaceSm),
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
    final unit = effectiveDelta / effectiveDist;
    final visualOffset = unit * visualDist;
    final horizontalTilt =
        (rawDelta.dx / SkyIslandTokens.tearOffChipTiltDivisor).clamp(
          -SkyIslandTokens.tearOffChipMaxTiltRad,
          SkyIslandTokens.tearOffChipMaxTiltRad,
        );
    final peelNudge =
        (!horizontalMode && rawDelta.dx.abs() < 6.0) ? -0.03 * tension : 0.0;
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
    _syncCueOverlay(_isArmed);
  }

  void _handleDragEnd() {
    if (_shattering) return;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    _syncCueOverlay(false);
    if (_isArmed) {
      _isArmed = false;
      if (disableAnimations) {
        _poseNotifier.value = _TearOffChipPose(
          offset: _poseNotifier.value.offset,
          rotation: _poseNotifier.value.rotation,
          scale: SkyIslandTokens.tearOffChipShatterScale,
          opacity: 0.0,
          tension: 1.0,
          isActive: false,
          isArmed: false,
          isShattering: false,
          shatterProgress: 1.0,
        );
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
    _syncCueOverlay(false);
    _startRebound(disableAnimations: MediaQuery.disableAnimationsOf(context));
  }

  void _startShatterDismiss() {
    final seq = ++_animSeq;
    _shattering = true;
    _rebounding = false;
    _animStartPose = _poseNotifier.value;
    const driftPx = SkyIslandTokens.tearOffChipShatterDriftPx;
    if (widget.allowVerticalScrollCoexistence) {
      final dirX = _lastRawDelta.dx >= 0.0 ? 1.0 : -1.0;
      _shatterDrift = Offset(dirX * driftPx, 0.0);
    } else {
      final dist = _lastRawDelta.distance;
      _shatterDrift = dist > 1.0
          ? (_lastRawDelta / dist) * driftPx
          : const Offset(0.0, -driftPx);
    }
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
            _syncCueOverlay(false);
            // Keep the final zero-opacity pose so outgoing AnimatedSwitcher
            // transitions never flash the dismissed chip back to 100% opacity.
            _poseNotifier.value = _TearOffChipPose(
              offset: _animStartPose.offset + _shatterDrift,
              rotation: _animStartPose.rotation,
              scale: SkyIslandTokens.tearOffChipShatterScale,
              opacity: 0.0,
              tension: 1.0,
              isActive: false,
              isArmed: false,
              isShattering: false,
              shatterProgress: 1.0,
            );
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

  Widget _buildCueOverlay(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final overlayBox =
        Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    return ValueListenableBuilder<_TearOffChipPose>(
      valueListenable: _poseNotifier,
      builder: (context, pose, _) {
        if (!pose.isArmed || pose.isShattering) {
          return const SizedBox.shrink();
        }
        final chipBox =
            _chipAnchorKey.currentContext?.findRenderObject() as RenderBox?;
        if (chipBox == null || !chipBox.hasSize) {
          return const SizedBox.shrink();
        }
        final chipOrigin = chipBox.localToGlobal(
          Offset.zero,
          ancestor: overlayBox,
        );
        final anchor = Offset(
          chipOrigin.dx + chipBox.size.width * 0.5 + pose.offset.dx,
          chipOrigin.dy + pose.offset.dy - SkyIslandTokens.tearOffCueOffsetY,
        );
        return IgnorePointer(
          child: CustomSingleChildLayout(
            delegate: _ClampedOverlayCueDelegate(
              anchor: anchor,
              safeMargin: SkyIslandTokens.spaceMd,
            ),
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
                      alpha: palette.isDark
                          ? SkyIslandTokens.tearOffCueShadowAlphaDark
                          : SkyIslandTokens.tearOffCueShadowAlphaLight,
                    ),
                    blurRadius: SkyIslandTokens.spaceSm,
                    offset: const Offset(0.0, 2.0),
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SkyIslandTokens.tearOffCuePaddingH,
                  vertical: SkyIslandTokens.tearOffCuePaddingV,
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
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onDismiss == null) {
      return widget.child;
    }

    final palette = SkyIslandPalette.of(context);
    final borderRadius = BorderRadius.circular(widget.borderRadius);
    final hasOverlay = Overlay.maybeOf(context) != null;

    // Keep an invariant wrapper tree around widget.child across idle, drag,
    // armed, and shatter phases so Image.file / uploading spinners never
    // unmount or flash mid-gesture.
    final chipBody = KeyedSubtree(
      key: _chipAnchorKey,
      child: RepaintBoundary(
        child: ValueListenableBuilder<_TearOffChipPose>(
          valueListenable: _poseNotifier,
          child: widget.child,
          builder: (context, pose, child) {
            return Opacity(
              opacity: pose.opacity.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: pose.offset,
                child: Transform.rotate(
                  angle: pose.rotation,
                  child: Transform.scale(
                    scale: pose.scale,
                    child: CustomPaint(
                      foregroundPainter: _TearOffChipRimPainter(
                        borderRadius: borderRadius,
                        dangerColor: palette.dangerAccent,
                        tension: pose.tension,
                        isArmed: pose.isArmed,
                        isShattering: pose.isShattering,
                        shatterProgress: pose.shatterProgress,
                      ),
                      child: child,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    final gestureTree = RawGestureDetector(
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
                allowVerticalScrollCoexistence:
                    widget.allowVerticalScrollCoexistence,
              ),
              (_TearOffDragGestureRecognizer instance) {
                instance
                  ..engageDistance = widget.engageDistance
                  ..allowHorizontalScrollCoexistence =
                      widget.allowHorizontalScrollCoexistence
                  ..allowVerticalScrollCoexistence =
                      widget.allowVerticalScrollCoexistence
                  ..onStart = _handleDragStart
                  ..onUpdate = _handleDragUpdate
                  ..onEnd = _handleDragEnd
                  ..onCancel = _handleDragCancel;
              },
            ),
      },
      child: chipBody,
    );

    final withOverlay = hasOverlay
        ? OverlayPortal(
            controller: _cueOverlayController,
            overlayChildBuilder: _buildCueOverlay,
            child: gestureTree,
          )
        : gestureTree;

    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        CustomSemanticsAction(label: widget.dismissSemanticLabel):
            _dismissAccessible,
      },
      child: withOverlay,
    );
  }
}
