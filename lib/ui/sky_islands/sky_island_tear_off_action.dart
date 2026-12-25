import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

/// **Small-Control-Only Outward Tether Tear-Off** primitive (ADR 0014 §2.6 &
/// Hard Safety Rule).
///
/// Explicitly restricted to compact, intentionally targeted small destructive
/// controls (`height <= SkyIslandTokens.tearOffMaxControlHeight`, default
/// `62dp` Standard Island). NEVER bind outward tear-off to large scrollable
/// cards or branch bodies where vertical reading scrolls could accidentally
/// destroy work.
final class SkyIslandTearOffAction extends StatefulWidget {
  const SkyIslandTearOffAction({
    super.key,
    required this.label,
    required this.idleCaption,
    required this.onCommit,
    this.pullingCaption = 'PULL TO SNAP',
    this.armedCaption = 'RELEASE TO DELETE',
    this.pullHintCaption = 'DRAG OUT TO DELETE',
    this.committedCaption = 'DELETED',
    this.cancelPocketCaption = 'PULL BACK TO CANCEL',
    this.armedPocketCaption = 'SNAPPED · RELEASE',
    this.height = SkyIslandTokens.standardHeight,
    this.maxWidth = SkyIslandTokens.tearOffMaxControlWidth,
    this.accentColor,
    this.icon = Icons.delete_outline_rounded,
    this.armedIcon = Icons.delete_forever_rounded,
  }) : assert(
         height <= SkyIslandTokens.tearOffMaxControlHeight,
         'ADR 0014 Safety Rule: outward tear-off is strictly restricted to '
         'compact small controls (<= 88dp height), never large scrollable cards.',
       ),
       assert(
         maxWidth <= SkyIslandTokens.tearOffMaxControlWidth,
         'ADR 0014 Safety Rule: outward tear-off width must stay within '
         'small-control bounds (<= 220dp).',
       );

  final String label;
  final String idleCaption;
  final VoidCallback onCommit;
  final String pullingCaption;
  final String armedCaption;
  final String pullHintCaption;
  final String committedCaption;
  final String cancelPocketCaption;
  final String armedPocketCaption;
  final double height;
  final double maxWidth;
  final Color? accentColor;
  final IconData icon;
  final IconData armedIcon;

  @override
  State<SkyIslandTearOffAction> createState() => SkyIslandTearOffActionState();
}

@visibleForTesting
final class SkyIslandTearOffActionState extends State<SkyIslandTearOffAction>
    with TickerProviderStateMixin {
  late final AnimationController _reboundController;
  late final AnimationController _implodeController;

  final GlobalKey _slotKey = GlobalKey();
  OverlayEntry? _overlayEntry;

  int? _activePointerId;
  Offset _downGlobal = Offset.zero;
  Rect _originRect = Rect.zero;

  bool _detached = false;
  bool _snapped = false;
  bool _rebounding = false;
  bool _imploding = false;

  Offset _visualOffset = Offset.zero;
  Offset _reboundStartOffset = Offset.zero;
  Offset _implodeOffset = Offset.zero;
  double _tension = 0.0;
  int _hapticStage = 0;

  bool _showPullHint = false;
  bool _justCommitted = false;
  Timer? _feedbackTimer;
  Timer? _secondBoltTimer;

  @visibleForTesting
  bool get isTickerActiveForTesting =>
      _reboundController.isAnimating || _implodeController.isAnimating;

  @visibleForTesting
  bool get isDetachedForTesting => _detached;

  @visibleForTesting
  bool get isSnappedForTesting => _snapped;

  @override
  void initState() {
    super.initState();
    _reboundController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.tearOffReboundDuration,
    )
      ..addListener(_onReboundTick)
      ..addStatusListener(_onReboundStatus);

    _implodeController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.tearOffImplodeDuration,
    )
      ..addListener(_onImplodeTick)
      ..addStatusListener(_onImplodeStatus);
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _secondBoltTimer?.cancel();
    _removeOverlay();
    _reboundController
      ..removeListener(_onReboundTick)
      ..removeStatusListener(_onReboundStatus)
      ..dispose();
    _implodeController
      ..removeListener(_onImplodeTick)
      ..removeStatusListener(_onImplodeStatus)
      ..dispose();
    super.dispose();
  }

  void _onReboundTick() {
    if (!mounted || !_rebounding) return;
    final t = Curves.easeOutBack.transform(_reboundController.value);
    _visualOffset = Offset.lerp(_reboundStartOffset, Offset.zero, t)!;
    _tension = (1.0 - _reboundController.value).clamp(0.0, 1.0) * 0.6;
    _markOverlayDirty();
  }

  void _onReboundStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _rebounding) {
      _resetDetachedState();
    }
  }

  void _onImplodeTick() {
    if (!mounted || !_imploding) return;
    _markOverlayDirty();
  }

  void _onImplodeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _imploding) {
      _resetDetachedState();
    }
  }

  void _resetDetachedState() {
    _rebounding = false;
    _imploding = false;
    _detached = false;
    _snapped = false;
    _visualOffset = Offset.zero;
    _tension = 0.0;
    _removeOverlay();
    if (mounted) setState(() {});
  }

  void _showFeedback({required bool committed}) {
    _feedbackTimer?.cancel();
    setState(() {
      _justCommitted = committed;
      _showPullHint = !committed;
    });
    _feedbackTimer = Timer(
      committed
          ? SkyIslandTokens.feedbackDisplayDuration
          : SkyIslandTokens.hintDisplayDuration,
      () {
        if (!mounted) return;
        setState(() {
          _justCommitted = false;
          _showPullHint = false;
        });
      },
    );
  }

  Rect _measureOriginRect() {
    final renderObject = _slotKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      final topLeft = renderObject.localToGlobal(Offset.zero);
      final clampedSize = Size(
        math.min(renderObject.size.width, SkyIslandTokens.tearOffMaxControlWidth),
        math.min(renderObject.size.height, SkyIslandTokens.tearOffMaxControlHeight),
      );
      return topLeft & clampedSize;
    }
    return Rect.fromCenter(
      center: _downGlobal,
      width: SkyIslandTokens.crownRestWidth,
      height: widget.height,
    );
  }

  void _insertOverlay() {
    if (_overlayEntry != null) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _overlayEntry = OverlayEntry(builder: _buildDetachedOverlay);
    overlay.insert(_overlayEntry!);
  }

  void _markOverlayDirty() {
    _overlayEntry?.markNeedsBuild();
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _commitAccessible() {
    unawaited(HapticFeedback.heavyImpact());
    widget.onCommit();
    _showFeedback(committed: true);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null || _imploding) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    if (_rebounding) {
      _reboundController.stop();
      _resetDetachedState();
    }
    _activePointerId = event.pointer;
    _downGlobal = event.position;
    _originRect = _measureOriginRect();
    _detached = false;
    _snapped = false;
    _visualOffset = Offset.zero;
    _tension = 0.0;
    _hapticStage = 0;
    _showPullHint = false;
    _justCommitted = false;
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    final rawDelta = event.position - _downGlobal;
    final rawDist = rawDelta.distance;

    if (!_detached) {
      if (rawDist < SkyIslandTokens.tearOffDetachSlopPx) return;
      _detached = true;
      _originRect = _measureOriginRect();
      _insertOverlay();
      unawaited(HapticFeedback.selectionClick());
    }

    final ratio =
        (rawDist / SkyIslandTokens.tearOffSnapDistancePx).clamp(0.0, 1.0);
    _tension = ratio;

    if (!_snapped) {
      if (ratio >= 0.35 && _hapticStage < 1) {
        _hapticStage = 1;
        unawaited(HapticFeedback.selectionClick());
      } else if (ratio >= 0.70 && _hapticStage < 2) {
        _hapticStage = 2;
        unawaited(HapticFeedback.lightImpact());
      } else if (ratio < 0.25) {
        _hapticStage = 0;
      }

      if (rawDist >= SkyIslandTokens.tearOffSnapDistancePx) {
        _snapped = true;
        unawaited(HapticFeedback.mediumImpact());
      }
    } else if (rawDist < SkyIslandTokens.tearOffReattachDistancePx) {
      _snapped = false;
      _hapticStage = 1;
      unawaited(HapticFeedback.selectionClick());
    }

    _visualOffset =
        rawDelta *
        (_snapped
            ? SkyIslandTokens.tearOffSnappedFollow
            : SkyIslandTokens.tearOffAnchoredLag);
    _markOverlayDirty();
    setState(() {});
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _hapticStage = 0;

    if (!_detached) {
      unawaited(HapticFeedback.lightImpact());
      _showFeedback(committed: false);
      return;
    }

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_snapped) {
      unawaited(HapticFeedback.heavyImpact());
      _secondBoltTimer?.cancel();
      _secondBoltTimer = Timer(SkyIslandTokens.doubleBeatHapticDelay, () {
        if (mounted) unawaited(HapticFeedback.mediumImpact());
      });
      widget.onCommit();
      _showFeedback(committed: true);
      if (disableAnimations) {
        _resetDetachedState();
      } else {
        _imploding = true;
        _implodeOffset = _visualOffset;
        _markOverlayDirty();
        unawaited(_implodeController.forward(from: 0.0));
      }
    } else if (disableAnimations) {
      _resetDetachedState();
    } else {
      _rebounding = true;
      _reboundStartOffset = _visualOffset;
      _markOverlayDirty();
      unawaited(_reboundController.forward(from: 0.0));
    }
    setState(() {});
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _hapticStage = 0;
    if (_detached) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _resetDetachedState();
      } else {
        _snapped = false;
        _rebounding = true;
        _reboundStartOffset = _visualOffset;
        _markOverlayDirty();
        unawaited(_reboundController.forward(from: 0.0));
      }
    }
    setState(() {});
  }

  Widget _buildDetachedOverlay(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final danger = widget.accentColor ?? palette.dangerAccent;
    final originCenter = _originRect.center;
    final offset = _imploding ? _implodeOffset : _visualOffset;
    final currentCenter = originCenter + offset;

    final implodeT = _imploding ? _implodeController.value.clamp(0.0, 1.0) : 0.0;
    final implodeCurve = Curves.easeInCubic.transform(implodeT);
    final double cardScale;
    final double cardOpacity;
    if (_imploding) {
      cardScale = lerpDouble(1.04, 0.20, implodeCurve)!;
      cardOpacity = (1.0 - implodeCurve).clamp(0.0, 1.0);
    } else if (_snapped) {
      cardScale = 1.04;
      cardOpacity = 1.0;
    } else {
      cardScale = lerpDouble(1.0, 1.02, _tension)!;
      cardOpacity = 1.0;
    }

    final left = currentCenter.dx - _originRect.width * 0.5;
    final top = currentCenter.dy - _originRect.height * 0.5;
    final cardBg = Color.lerp(
      palette.surfaceBase,
      danger,
      _snapped || _imploding ? 0.22 : _tension * 0.12,
    )!;

    return Positioned.fill(
      child: IgnorePointer(
        child: Material(
          key: const ValueKey<String>('sky-tear-off-detached-overlay'),
          type: MaterialType.transparency,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _SkyTearOffTetherPainter(
                    originCenter: originCenter,
                    islandCenter: currentCenter,
                    tension: _tension,
                    showTether: !_snapped && !_imploding,
                    imploding: _imploding,
                    implodeProgress: implodeT,
                    danger: danger,
                  ),
                ),
              ),
              Positioned(
                left: left,
                top: top,
                width: _originRect.width,
                height: _originRect.height,
                child: Opacity(
                  opacity: cardOpacity,
                  child: Transform.scale(
                    scale: cardScale,
                    child: SkyIslandSurface(
                      baseColor: cardBg,
                      accentColor: danger,
                      altitude: SkyIslandAltitude.orbital,
                      radius: SkyIslandTokens.radiusStandard,
                      rimStrength: _snapped || _imploding
                          ? SkyIslandTokens.rimStrengthArmed
                          : lerpDouble(
                              SkyIslandTokens.rimStrengthHero,
                              SkyIslandTokens.rimStrengthActive,
                              _tension,
                            )!,
                      rimWidth: _snapped
                          ? SkyIslandTokens.rimWidthArmed
                          : SkyIslandTokens.rimWidthDefault,
                      skylightTint: _snapped
                          ? SkyIslandTokens.skylightTintActive
                          : SkyIslandTokens.skylightTintDefault,
                      glowStrength: _snapped
                          ? SkyIslandTokens.glowStrengthArmed
                          : _tension * SkyIslandTokens.glowStrengthActive,
                      opacity: SkyIslandTokens.surfaceOpacityElevated,
                      padding: SkyIslandTokens.standardPadding,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(
                                child: Text(
                                  widget.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SkyIslandTokens.monoStyle(
                                    _snapped ? danger : palette.inkMuted,
                                    size: SkyIslandTokens.textMicro,
                                    weight: FontWeight.w600,
                                    letterSpacing:
                                        SkyIslandTokens.letterSpacingKicker,
                                    suppressDecoration: true,
                                  ),
                                ),
                              ),
                              Icon(
                                _snapped ? widget.armedIcon : widget.icon,
                                size: SkyIslandTokens.iconSizeMd,
                                color: danger.withValues(
                                  alpha: _snapped
                                      ? SkyIslandTokens.alphaFull
                                      : lerpDouble(
                                          SkyIslandTokens.alphaSecondaryLabel,
                                          SkyIslandTokens.alphaActiveLabel,
                                          _tension,
                                        )!,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            _snapped
                                ? widget.armedCaption
                                : widget.pullingCaption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkyIslandTokens.monoStyle(
                              _snapped
                                  ? danger
                                  : palette.inkPrimary.withValues(
                                      alpha: SkyIslandTokens.alphaActiveLabel,
                                    ),
                              size: SkyIslandTokens.textLabel,
                              weight: _snapped
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              suppressDecoration: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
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
    final danger = widget.accentColor ?? palette.dangerAccent;

    final String statusText;
    if (_justCommitted) {
      statusText = widget.committedCaption;
    } else if (_showPullHint) {
      statusText = widget.pullHintCaption;
    } else {
      statusText = widget.idleCaption;
    }

    return Semantics(
      button: true,
      label: widget.label,
      hint: 'Drag outward past threshold to confirm destructive action',
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        CustomSemanticsAction(label: 'Confirm ${widget.label}'):
            _commitAccessible,
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: SkyIslandTokens.tearOffMaxControlHeight,
          maxWidth: widget.maxWidth,
        ),
        child: Listener(
          key: const ValueKey<String>('sky-tear-off-action'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          child: _detached
              ? Container(
                  key: _slotKey,
                  height: widget.height,
                  padding: SkyIslandTokens.standardPadding,
                  decoration: BoxDecoration(
                    color: palette.surfaceRecessed.withValues(
                      alpha: SkyIslandTokens.alphaPocketFill,
                    ),
                    borderRadius: BorderRadius.circular(
                      SkyIslandTokens.radiusPocket,
                    ),
                    border: Border.all(
                      color: _snapped
                          ? danger.withValues(
                              alpha: SkyIslandTokens.alphaHairlineStrong,
                            )
                          : palette.hairline,
                      width: SkyIslandTokens.strokeHairline,
                    ),
                  ),
                  child: Center(
                    child: Text(
                      _snapped
                          ? widget.armedPocketCaption
                          : widget.cancelPocketCaption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SkyIslandTokens.monoStyle(
                        _snapped
                            ? danger.withValues(
                                alpha: SkyIslandTokens.alphaActiveLabel,
                              )
                            : palette.inkMuted.withValues(
                                alpha: SkyIslandTokens.alphaSecondaryLabel,
                              ),
                        size: SkyIslandTokens.textCaption,
                      ),
                    ),
                  ),
                )
              : SkyIslandSurface(
                  key: _slotKey,
                  height: widget.height,
                  padding: SkyIslandTokens.standardPadding,
                  accentColor: danger,
                  altitude: SkyIslandAltitude.anchoredChrome,
                  rimStrength: _justCommitted
                      ? SkyIslandTokens.rimStrengthArmed
                      : SkyIslandTokens.rimStrengthSubtle,
                  rimWidth: _justCommitted
                      ? SkyIslandTokens.rimWidthActive
                      : SkyIslandTokens.rimWidthDefault,
                  skylightTint: SkyIslandTokens.skylightTintDefault,
                  glowStrength: _justCommitted
                      ? SkyIslandTokens.glowStrengthActive
                      : SkyIslandTokens.glowStrengthOff,
                  opacity: SkyIslandTokens.surfaceOpacityResting,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SkyIslandTokens.monoStyle(
                                palette.inkMuted,
                                size: SkyIslandTokens.textMicro,
                                weight: FontWeight.w600,
                                letterSpacing:
                                    SkyIslandTokens.letterSpacingKicker,
                              ),
                            ),
                          ),
                          const SizedBox(width: SkyIslandTokens.spaceXxs),
                          Icon(
                            _justCommitted ? Icons.check_rounded : widget.icon,
                            size: SkyIslandTokens.iconSizeMd,
                            color: danger.withValues(
                              alpha: _justCommitted
                                  ? SkyIslandTokens.alphaFull
                                  : SkyIslandTokens.alphaSecondaryLabel,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        statusText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(
                          _justCommitted || _showPullHint
                              ? danger
                              : palette.inkPrimary,
                          size: SkyIslandTokens.textLabel,
                          weight: _justCommitted
                              ? FontWeight.w700
                              : FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

final class _SkyTearOffTetherPainter extends CustomPainter {
  const _SkyTearOffTetherPainter({
    required this.originCenter,
    required this.islandCenter,
    required this.tension,
    required this.showTether,
    required this.imploding,
    required this.implodeProgress,
    required this.danger,
  });

  final Offset originCenter;
  final Offset islandCenter;
  final double tension;
  final bool showTether;
  final bool imploding;
  final double implodeProgress;
  final Color danger;

  @override
  void paint(Canvas canvas, Size size) {
    if (showTether) {
      final t = tension.clamp(0.0, 1.0);
      canvas.drawLine(
        originCenter,
        islandCenter,
        Paint()
          ..color = danger.withValues(
            alpha: lerpDouble(
              SkyIslandTokens.alphaTetherRest,
              SkyIslandTokens.alphaTetherPeak,
              t,
            )!,
          )
          ..strokeWidth = SkyIslandTokens.strokeStandard
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawCircle(
        originCenter,
        SkyIslandTokens.buoySeparatorSize,
        Paint()
          ..color = danger.withValues(
            alpha: lerpDouble(
              SkyIslandTokens.alphaHaloShadow,
              SkyIslandTokens.alphaActiveLabel,
              t,
            )!,
          ),
      );
    }

    if (imploding) {
      final p = Curves.easeOutCubic.transform(implodeProgress.clamp(0.0, 1.0));
      final radius = lerpDouble(
        SkyIslandTokens.crownRestHeight,
        SkyIslandTokens.spaceXxs,
        p,
      )!;
      final alpha =
          ((1.0 - p) * SkyIslandTokens.alphaTetherPeak).clamp(0.0, 1.0);
      canvas.drawCircle(
        islandCenter,
        radius,
        Paint()
          ..color = danger.withValues(alpha: alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = SkyIslandTokens.strokeStandard,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SkyTearOffTetherPainter old) =>
      old.originCenter != originCenter ||
      old.islandCenter != islandCenter ||
      (old.tension - tension).abs() > 0.004 ||
      old.showTether != showTether ||
      old.imploding != imploding ||
      (old.implodeProgress - implodeProgress).abs() > 0.004;
}
