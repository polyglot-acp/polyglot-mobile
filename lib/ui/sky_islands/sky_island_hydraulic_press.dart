import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

/// Inward `560ms` **Hydraulic Press** primitive (ADR 0014 Section 2.5).
///
/// Built for high-cost confirmations (`COMPACT`, `Branch Land`):
/// - Ignores casual taps and finger swipes (`> 24dp` drift aborts cleanly).
/// - Steady [SkyIslandTokens.hydraulicHoldDuration] (`560ms`) hold compresses
///   inward with opposing translucent shutters sealing along the center seam
///   and progressive haptics before invoking [onCommit].
/// - Respects `MediaQuery.disableAnimations`, exposes a `Semantics` long-press
///   fallback, and runs zero idle tickers.
final class SkyIslandHydraulicPress extends StatefulWidget {
  const SkyIslandHydraulicPress({
    super.key,
    required this.label,
    required this.idleCaption,
    required this.onCommit,
    this.holdingCaption = 'COMPRESSING',
    this.holdHintCaption = 'HOLD 0.6S',
    this.committedCaption = 'DONE',
    this.accentColor,
    this.icon = Icons.compress_rounded,
    this.holdDuration = SkyIslandTokens.hydraulicHoldDuration,
  });

  final String label;
  final String idleCaption;
  final VoidCallback onCommit;
  final String holdingCaption;
  final String holdHintCaption;
  final String committedCaption;
  final Color? accentColor;
  final IconData icon;
  final Duration holdDuration;

  @override
  State<SkyIslandHydraulicPress> createState() =>
      SkyIslandHydraulicPressState();
}

@visibleForTesting
final class SkyIslandHydraulicPressState extends State<SkyIslandHydraulicPress>
    with TickerProviderStateMixin {
  late final AnimationController _chargeController;
  late final AnimationController _commitBurstController;

  int? _activePointerId;
  Offset _downPos = Offset.zero;
  int _hapticStage = 0;
  bool _showHoldHint = false;
  bool _justCommitted = false;
  Timer? _feedbackTimer;
  Timer? _secondBoltTimer;

  @visibleForTesting
  bool get isTickerActiveForTesting =>
      _chargeController.isAnimating || _commitBurstController.isAnimating;

  @override
  void initState() {
    super.initState();
    _chargeController = AnimationController(
      vsync: this,
      duration: widget.holdDuration,
      reverseDuration: SkyIslandTokens.hydraulicReverseDuration,
    )
      ..addListener(_onChargeTick)
      ..addStatusListener(_onChargeStatus);

    _commitBurstController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.hydraulicBurstDuration,
    )..addListener(_onBurstTick);
  }

  @override
  void didUpdateWidget(covariant SkyIslandHydraulicPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.holdDuration != widget.holdDuration) {
      _chargeController.duration = widget.holdDuration;
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _secondBoltTimer?.cancel();
    _chargeController
      ..removeListener(_onChargeTick)
      ..removeStatusListener(_onChargeStatus)
      ..dispose();
    _commitBurstController
      ..removeListener(_onBurstTick)
      ..dispose();
    super.dispose();
  }

  void _onBurstTick() {
    if (mounted) setState(() {});
  }

  void _onChargeTick() {
    if (!mounted) return;
    final v = _chargeController.value;
    if (_activePointerId != null) {
      if (v >= 0.25 && _hapticStage < 1) {
        _hapticStage = 1;
        unawaited(HapticFeedback.selectionClick());
      } else if (v >= 0.50 && _hapticStage < 2) {
        _hapticStage = 2;
        unawaited(HapticFeedback.selectionClick());
      } else if (v >= 0.75 && _hapticStage < 3) {
        _hapticStage = 3;
        unawaited(HapticFeedback.lightImpact());
      } else if (v >= 0.92 && _hapticStage < 4) {
        _hapticStage = 4;
        unawaited(HapticFeedback.mediumImpact());
      }
    }
    setState(() {});
  }

  void _onChargeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _activePointerId != null) {
      _activePointerId = null;
      _hapticStage = 0;
      _commitNow();
    }
  }

  void _commitNow() {
    unawaited(HapticFeedback.heavyImpact());
    _secondBoltTimer?.cancel();
    _secondBoltTimer = Timer(SkyIslandTokens.doubleBeatHapticDelay, () {
      if (mounted) unawaited(HapticFeedback.mediumImpact());
    });
    widget.onCommit();
    _showTemporaryFeedback(committed: true);
    _chargeController.value = 0.0;
    if (!MediaQuery.disableAnimationsOf(context)) {
      unawaited(_commitBurstController.forward(from: 0.0));
    }
  }

  void _showTemporaryFeedback({required bool committed}) {
    _feedbackTimer?.cancel();
    setState(() {
      _justCommitted = committed;
      _showHoldHint = !committed;
    });
    _feedbackTimer = Timer(
      committed
          ? SkyIslandTokens.feedbackDisplayDuration
          : SkyIslandTokens.hintDisplayDuration,
      () {
        if (!mounted) return;
        setState(() {
          _justCommitted = false;
          _showHoldHint = false;
        });
      },
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    _commitBurstController.stop();
    _commitBurstController.value = 0.0;
    _activePointerId = event.pointer;
    _downPos = event.position;
    _hapticStage = 0;
    _showHoldHint = false;
    _justCommitted = false;
    unawaited(_chargeController.forward(from: 0.0));
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    if ((event.position - _downPos).distance >
        SkyIslandTokens.hydraulicMaxDriftPx) {
      _abortPress(showHint: false);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    final wasIncomplete = _chargeController.value < 0.98;
    _abortPress(showHint: wasIncomplete);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _abortPress(showHint: false);
  }

  void _abortPress({required bool showHint}) {
    _activePointerId = null;
    _hapticStage = 0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _chargeController.value = 0.0;
    } else {
      unawaited(_chargeController.reverse());
    }
    if (showHint) {
      unawaited(HapticFeedback.lightImpact());
      _showTemporaryFeedback(committed: false);
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.settingsAccent;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final p = _chargeController.value.clamp(0.0, 1.0);
    final burst = _commitBurstController.value.clamp(0.0, 1.0);
    final bursting = _commitBurstController.isAnimating;

    final double closure;
    final double sealFlash;
    final double scale;
    if (bursting && !disableAnimations) {
      if (burst < 0.28) {
        closure = 1.0;
        sealFlash = 1.0 - (burst / 0.28) * 0.25;
        scale = lerpDouble(
          SkyIslandTokens.hydraulicCompressScale,
          SkyIslandTokens.hydraulicSnapScale,
          Curves.easeOutQuad.transform(burst / 0.28),
        )!;
      } else {
        final openT = ((burst - 0.28) / 0.72).clamp(0.0, 1.0);
        closure = 1.0 - Curves.easeOutCubic.transform(openT);
        sealFlash = (1.0 - openT * 2.2).clamp(0.0, 1.0);
        scale = lerpDouble(
          SkyIslandTokens.hydraulicSnapScale,
          1.0,
          Curves.easeOutBack.transform(openT),
        )!;
      }
    } else {
      closure = Curves.easeInOutQuad.transform(p);
      sealFlash = 0.0;
      scale = disableAnimations
          ? 1.0
          : lerpDouble(1.0, SkyIslandTokens.hydraulicCompressScale, closure)!;
    }

    final activeHighlight = _justCommitted ? palette.confirmAccent : accent;
    final String statusText;
    if (_justCommitted) {
      statusText = widget.committedCaption;
    } else if (_activePointerId != null && p > 0.03) {
      statusText = '${widget.holdingCaption} ${(p * 100).round()}%';
    } else if (_showHoldHint) {
      statusText = widget.holdHintCaption;
    } else {
      statusText = widget.idleCaption;
    }

    return Semantics(
      button: true,
      label: widget.label,
      hint: 'Hold for ${widget.holdDuration.inMilliseconds} milliseconds to confirm',
      onLongPress: _commitNow,
      child: Listener(
        key: const ValueKey<String>('sky-hydraulic-press'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: Transform.scale(
          scale: scale,
          child: SkyIslandSurface(
            sizeClass: SkyIslandSizeClass.standard,
            accentColor: activeHighlight,
            altitude: _activePointerId != null || bursting
                ? SkyIslandAltitude.ephemeralFocus
                : SkyIslandAltitude.anchoredChrome,
            rimStrength: _justCommitted
                ? SkyIslandTokens.rimStrengthArmed
                : lerpDouble(
                    SkyIslandTokens.rimStrengthSubtle,
                    SkyIslandTokens.rimStrengthActive,
                    closure,
                  )!,
            rimWidth: _justCommitted
                ? SkyIslandTokens.rimWidthActive
                : SkyIslandTokens.rimWidthDefault,
            skylightTint: lerpDouble(
              SkyIslandTokens.skylightTintDefault,
              SkyIslandTokens.skylightTintActive,
              closure,
            )!,
            glowStrength: _justCommitted
                ? SkyIslandTokens.glowStrengthActive
                : closure * SkyIslandTokens.glowStrengthActive,
            opacity: SkyIslandTokens.surfaceOpacityResting,
            backgroundPainter: _SkyHydraulicShutterPainter(
              closure: closure,
              sealFlash: sealFlash,
              borderRadius: SkyIslandTokens.radiusStandard,
              shutterColor: activeHighlight,
              highlight: palette.crestHighlight,
            ),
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
                          palette.inkMuted,
                          size: SkyIslandTokens.textMicro,
                          weight: FontWeight.w600,
                          letterSpacing: SkyIslandTokens.letterSpacingKicker,
                        ),
                      ),
                    ),
                    const SizedBox(width: SkyIslandTokens.spaceXxs),
                    Icon(
                      _justCommitted ? Icons.check_rounded : widget.icon,
                      size: SkyIslandTokens.iconSizeMd,
                      color: _justCommitted
                          ? palette.confirmAccent
                          : accent.withValues(
                              alpha: lerpDouble(
                                SkyIslandTokens.alphaSecondaryLabel,
                                SkyIslandTokens.alphaFull,
                                closure,
                              )!,
                            ),
                    ),
                  ],
                ),
                Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    _justCommitted
                        ? palette.confirmAccent
                        : (p > 0.04 || _showHoldHint)
                            ? accent
                            : palette.inkPrimary,
                    size: SkyIslandTokens.textLabel,
                    weight: _justCommitted ? FontWeight.w700 : FontWeight.w600,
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

final class _SkyHydraulicShutterPainter extends CustomPainter {
  const _SkyHydraulicShutterPainter({
    required this.closure,
    required this.sealFlash,
    required this.borderRadius,
    required this.shutterColor,
    required this.highlight,
  });

  final double closure;
  final double sealFlash;
  final double borderRadius;
  final Color shutterColor;
  final Color highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final c = closure.clamp(0.0, 1.0);
    if (c <= 0.005 && sealFlash <= 0.005) return;

    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(borderRadius),
    ).deflate(0.6);

    canvas.save();
    canvas.clipRRect(rrect);

    final halfH = size.height * 0.5;
    final leafH = halfH * c;
    final leafAlpha = lerpDouble(
      SkyIslandTokens.alphaShutterMin,
      SkyIslandTokens.alphaShutterMax,
      c,
    )!;
    final leafPaint = Paint()..color = shutterColor.withValues(alpha: leafAlpha);
    final edgePaint = Paint()
      ..color = shutterColor.withValues(
        alpha: lerpDouble(
          SkyIslandTokens.alphaTetherRest,
          SkyIslandTokens.alphaSecondaryLabel,
          c,
        )!,
      )
      ..strokeWidth = SkyIslandTokens.strokeStandard;

    canvas.drawRect(Rect.fromLTWH(0.0, 0.0, size.width, leafH), leafPaint);
    canvas.drawRect(
      Rect.fromLTWH(0.0, size.height - leafH, size.width, leafH),
      leafPaint,
    );

    if (c < 0.995) {
      canvas.drawLine(Offset(0.0, leafH), Offset(size.width, leafH), edgePaint);
      canvas.drawLine(
        Offset(0.0, size.height - leafH),
        Offset(size.width, size.height - leafH),
        edgePaint,
      );
    }

    if (sealFlash > 0.01 || c >= 0.98) {
      final strength = math.max(sealFlash, c >= 0.98 ? 0.75 : 0.0);
      canvas.drawLine(
        Offset(0.0, halfH),
        Offset(size.width, halfH),
        Paint()
          ..color = Color.lerp(shutterColor, highlight, 0.45)!
              .withValues(
                alpha: (strength * SkyIslandTokens.alphaSeamPeak).clamp(0.0, 1.0),
              )
          ..strokeWidth = SkyIslandTokens.strokeActive,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SkyHydraulicShutterPainter old) =>
      (old.closure - closure).abs() > 0.004 ||
      (old.sealFlash - sealFlash).abs() > 0.004 ||
      old.shutterColor != shutterColor;
}
