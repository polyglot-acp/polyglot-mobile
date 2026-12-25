import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_effort_lever_solver.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

export 'sky_island_effort_lever_solver.dart';

@immutable
final class _SkyThumbArcOverlayState {
  const _SkyThumbArcOverlayState({
    required this.track,
    required this.tiers,
    required this.selectedIndex,
    required this.continuousU,
    required this.accent,
    required this.palette,
  });

  final SkyThumbArcTrack track;
  final List<String> tiers;
  final int selectedIndex;
  final double continuousU;
  final Color accent;
  final SkyIslandPalette palette;
}

/// Omnidirectional Thumb-Arc Mechanical Effort Lever (ADR 0014 §2.3).
///
/// - Resting `62dp` Standard Island shows clean nameplate + ordinal (`3/4`) +
///   active tier with **zero static horizontal slider track**.
/// - Dragging in any natural single-thumb direction spawns an unclipped
///   Altitude-3 (`orbital`) curved arc with automatic redirection near edges.
/// - Tap cycles forward for single-thumb & reduced-motion accessibility;
///   Semantics exposes increase/decrease actions. Zero idle tickers.
final class SkyIslandEffortLever extends StatefulWidget {
  const SkyIslandEffortLever({
    super.key,
    required this.label,
    required this.tiers,
    required this.selectedIndex,
    required this.onChanged,
    this.accentColor,
  });

  final String label;
  final List<String> tiers;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final Color? accentColor;

  @override
  State<SkyIslandEffortLever> createState() => SkyIslandEffortLeverState();
}

@visibleForTesting
final class SkyIslandEffortLeverState extends State<SkyIslandEffortLever>
    with SingleTickerProviderStateMixin {
  late final AnimationController _settleController;
  final ValueNotifier<_SkyThumbArcOverlayState?> _overlayNotifier =
      ValueNotifier<_SkyThumbArcOverlayState?>(null);
  OverlayEntry? _overlayEntry;

  bool _dragging = false;
  int? _activePointerId;
  int _dragStartIdx = 0;
  Offset _dragOriginGlobal = Offset.zero;
  Offset _downGlobal = Offset.zero;
  double _maxDrift = 0.0;
  bool _dirLocked = false;
  SkyThumbArcTrack? _activeTrack;
  Offset _fallbackDir = const Offset(1.0, 0.0);
  double _fallbackSign = 1.0;

  double _liveU = 0.0;
  double _tiltX = 0.0;
  double _tiltY = 0.0;
  double _crestFactor = 0.0;

  @visibleForTesting
  bool get isTickerActiveForTesting => _settleController.isAnimating;

  @visibleForTesting
  bool get hasOverlayForTesting => _overlayEntry != null;

  int get _clampedSelectedIndex =>
      widget.tiers.isEmpty
          ? 0
          : widget.selectedIndex.clamp(0, widget.tiers.length - 1);

  @override
  void initState() {
    super.initState();
    _liveU = _clampedSelectedIndex.toDouble();
    _settleController = AnimationController.unbounded(vsync: this, value: _liveU)
      ..addListener(_onSettleTick);
  }

  @override
  void didUpdateWidget(covariant SkyIslandEffortLever oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && oldWidget.selectedIndex != widget.selectedIndex) {
      _animateTo(_clampedSelectedIndex.toDouble());
    }
  }

  @override
  void dispose() {
    _removeOverlay();
    _overlayNotifier.dispose();
    _settleController
      ..removeListener(_onSettleTick)
      ..dispose();
    super.dispose();
  }

  void _onSettleTick() {
    if (!_dragging && mounted) {
      setState(() {
        _liveU = _settleController.value;
        _tiltX *= 0.84;
        _tiltY *= 0.84;
        _crestFactor *= 0.82;
      });
    }
  }

  void _animateTo(double target) {
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _settleController.stop();
      _settleController.value = target;
      _liveU = target;
      _tiltX = 0.0;
      _tiltY = 0.0;
      _crestFactor = 0.0;
      if (mounted) setState(() {});
      return;
    }
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: _liveU,
      end: target,
      velocity: 0.0,
      spring: SkyIslandTokens.springTautDetent,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(_settleController.animateWith(sim));
  }

  void _insertOverlay() {
    if (_overlayEntry != null) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _overlayEntry = OverlayEntry(
      builder: (_) => _SkyThumbArcOverlay(notifier: _overlayNotifier),
    );
    overlay.insert(_overlayEntry!);
  }

  void _removeOverlay() {
    _overlayNotifier.value = null;
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _publishOverlay(SkyIslandPalette palette, Color accent) {
    final track = _activeTrack;
    if (!_dragging || !_dirLocked || track == null) {
      _overlayNotifier.value = null;
      return;
    }
    _overlayNotifier.value = _SkyThumbArcOverlayState(
      track: track,
      tiers: widget.tiers,
      selectedIndex: _clampedSelectedIndex,
      continuousU: _liveU,
      accent: accent,
      palette: palette,
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null || widget.tiers.length < 2) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    _settleController.stop();
    _activePointerId = event.pointer;
    _dragging = true;
    _dragStartIdx = _clampedSelectedIndex;
    _downGlobal = event.position;
    _maxDrift = 0.0;
    _dirLocked = false;
    _activeTrack = null;
    final box = context.findRenderObject() as RenderBox?;
    _dragOriginGlobal = box != null && box.hasSize
        ? box.localToGlobal(box.size.center(Offset.zero))
        : event.position;
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId || widget.tiers.length < 2) return;
    final maxIdx = math.max(1, widget.tiers.length - 1);
    final totalDelta = event.position - _downGlobal;
    final dist = totalDelta.distance;
    if (dist > _maxDrift) _maxDrift = dist;

    if (!_dirLocked) {
      if (dist < SkyIslandTokens.leverLockDistPx) return;
      _dirLocked = true;
      final rawDir = totalDelta / dist;
      _fallbackDir = rawDir;
      _fallbackSign = _dragStartIdx >= maxIdx
          ? -1.0
          : (_dragStartIdx <= 0 ? 1.0 : (rawDir.dx < -0.35 ? -1.0 : 1.0));

      final screenSize = MediaQuery.sizeOf(context);
      _activeTrack = SkyThumbArcSolver.solveTrack(
        originGlobal: _dragOriginGlobal,
        rawDir: rawDir,
        dragStartIdx: _dragStartIdx,
        tierCount: widget.tiers.length,
        screenSize: screenSize,
      );
      if (_activeTrack != null) {
        _insertOverlay();
      }
      unawaited(HapticFeedback.selectionClick());
    }

    final track = _activeTrack;
    final double rawU;
    final Offset activeDir;
    if (track != null) {
      rawU = track.projectDeltaToU(totalDelta);
      activeDir = track.dir;
    } else {
      final proj =
          totalDelta.dx * _fallbackDir.dx + totalDelta.dy * _fallbackDir.dy;
      rawU = (_dragStartIdx +
              (proj / SkyIslandTokens.leverMinStepPx) * _fallbackSign)
          .clamp(0.0, maxIdx.toDouble());
      activeDir = _fallbackDir;
    }

    final nearest = rawU.round().clamp(0, maxIdx);
    final delta = (rawU - nearest).clamp(-0.5, 0.5);
    final cam = math.sin(2.0 * math.pi * delta);
    final warpedU = nearest + delta - SkyIslandTokens.leverCamWeight * cam;

    if (nearest != _clampedSelectedIndex) {
      if (nearest == maxIdx) {
        unawaited(HapticFeedback.mediumImpact());
      } else {
        unawaited(HapticFeedback.selectionClick());
      }
      widget.onChanged(nearest);
    }

    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.studioAccent;
    setState(() {
      _liveU = warpedU;
      _tiltY = (activeDir.dx * delta * 0.22).clamp(-0.13, 0.13);
      _tiltX = (-activeDir.dy * delta * 0.18).clamp(-0.11, 0.11);
      _crestFactor = (1.0 - (delta.abs() - 0.5).abs() * 2.0).clamp(0.0, 1.0);
    });
    _publishOverlay(palette, accent);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    final wasTap = !_dirLocked && _maxDrift < SkyIslandTokens.leverLockDistPx;
    _finishDrag();
    if (wasTap) {
      _stepCyclic();
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _finishDrag();
  }

  void _finishDrag() {
    _activePointerId = null;
    _dragging = false;
    _dirLocked = false;
    _activeTrack = null;
    _tiltX = 0.0;
    _tiltY = 0.0;
    _crestFactor = 0.0;
    _removeOverlay();
    _animateTo(_clampedSelectedIndex.toDouble());
  }

  void _stepCyclic() {
    if (widget.tiers.isEmpty) return;
    final next = (_clampedSelectedIndex + 1) % widget.tiers.length;
    if (next == widget.tiers.length - 1) {
      unawaited(HapticFeedback.mediumImpact());
    } else {
      unawaited(HapticFeedback.selectionClick());
    }
    widget.onChanged(next);
    _animateTo(next.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tiers.isEmpty) return const SizedBox.shrink();
    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.studioAccent;
    final selectedIdx = _clampedSelectedIndex;
    final maxIdx = math.max(1, widget.tiers.length - 1);
    final progress = (_liveU / maxIdx).clamp(0.0, 1.0);
    final activeTier = widget.tiers[selectedIdx];
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final scaleX = disableAnimations ? 1.0 : (1.0 + _crestFactor * 0.04);
    final scaleY = disableAnimations ? 1.0 : (1.0 / math.sqrt(scaleX));
    final activeDir = _activeTrack?.dir ?? _fallbackDir;
    final activeSign = _activeTrack?.stepSign ?? _fallbackSign;
    final nudgeScalar = !disableAnimations && _dragging && _dirLocked
        ? ((_liveU - selectedIdx) * activeSign * 6.5).clamp(-5.5, 5.5)
        : 0.0;
    final nudge = _dirLocked ? activeDir * nudgeScalar : Offset.zero;

    final matrix = Matrix4.identity()
      ..setEntry(3, 2, SkyIslandTokens.leverPerspective)
      ..translateByDouble(nudge.dx, nudge.dy, 0.0, 1.0)
      ..rotateX(disableAnimations ? 0.0 : _tiltX)
      ..rotateY(disableAnimations ? 0.0 : _tiltY)
      ..scaleByDouble(scaleX, scaleY, 1.0, 1.0);

    final nextTier = selectedIdx < maxIdx
        ? '${widget.tiers[selectedIdx + 1]} (${selectedIdx + 2}/${widget.tiers.length})'
        : null;
    final prevTier = selectedIdx > 0
        ? '${widget.tiers[selectedIdx - 1]} ($selectedIdx/${widget.tiers.length})'
        : null;

    return Semantics(
      slider: true,
      label: widget.label,
      value: '$activeTier (${selectedIdx + 1}/${widget.tiers.length})',
      increasedValue: nextTier,
      decreasedValue: prevTier,
      onIncrease: selectedIdx < maxIdx
          ? () => widget.onChanged(selectedIdx + 1)
          : null,
      onDecrease: selectedIdx > 0
          ? () => widget.onChanged(selectedIdx - 1)
          : null,
      child: Listener(
        key: const ValueKey<String>('sky-effort-lever'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: Transform(
          alignment: Alignment.center,
          transform: matrix,
          child: SkyIslandSurface(
            sizeClass: SkyIslandSizeClass.standard,
            padding: SkyIslandTokens.standardPadding,
            accentColor: accent,
            altitude: _dragging
                ? SkyIslandAltitude.ephemeralFocus
                : SkyIslandAltitude.anchoredChrome,
            rimStrength: lerpDouble(
              SkyIslandTokens.rimStrengthSubtle,
              SkyIslandTokens.rimStrengthActive,
              progress,
            )!,
            rimWidth: _dragging
                ? SkyIslandTokens.rimWidthActive
                : SkyIslandTokens.rimWidthDefault,
            skylightTint: lerpDouble(
              SkyIslandTokens.skylightTintDefault,
              SkyIslandTokens.skylightTintActive,
              progress,
            )!,
            glowStrength: _dragging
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
                          letterSpacing: SkyIslandTokens.letterSpacingKicker,
                        ),
                      ),
                    ),
                    const SizedBox(width: SkyIslandTokens.spaceXxs),
                    Text(
                      '${selectedIdx + 1}/${widget.tiers.length}',
                      style: SkyIslandTokens.monoStyle(
                        palette.inkMuted.withValues(
                          alpha: SkyIslandTokens.alphaSecondaryLabel,
                        ),
                        size: SkyIslandTokens.textMicro,
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Container(
                      width: SkyIslandTokens.statusDotMd,
                      height: SkyIslandTokens.statusDotMd,
                      decoration: BoxDecoration(
                        color: accent.withValues(
                          alpha: lerpDouble(
                            SkyIslandTokens.alphaDimmedLabel,
                            SkyIslandTokens.alphaFull,
                            progress,
                          )!,
                        ),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: SkyIslandTokens.spaceSm),
                    Expanded(
                      child: Text(
                        activeTier,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(
                          Color.lerp(
                            palette.inkPrimary,
                            accent,
                            0.35 + progress * 0.65,
                          )!,
                          size: SkyIslandTokens.textEmphasis,
                          weight: FontWeight.w700,
                          letterSpacing: SkyIslandTokens.letterSpacingKicker,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _SkyThumbArcOverlay extends StatelessWidget {
  const _SkyThumbArcOverlay({required this.notifier});

  final ValueNotifier<_SkyThumbArcOverlayState?> notifier;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return IgnorePointer(
      child: Material(
        type: MaterialType.transparency,
        child: ValueListenableBuilder<_SkyThumbArcOverlayState?>(
          valueListenable: notifier,
          builder: (context, state, _) {
            if (state == null) return const SizedBox.shrink();
            return Stack(
              key: const ValueKey<String>('sky-effort-thumb-arc-overlay'),
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _SkyThumbArcLinePainter(state: state),
                  ),
                ),
                for (var i = 0; i < state.tiers.length; i++)
                  _buildBareLabel(state: state, index: i, screen: screen),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildBareLabel({
    required _SkyThumbArcOverlayState state,
    required int index,
    required Size screen,
  }) {
    const labelW = 54.0;
    const labelH = 18.0;
    final pt =
        state.track.pointForIndex(index.toDouble()) +
        state.track.normal * SkyIslandTokens.spaceLg;
    final left = (pt.dx - labelW * 0.5).clamp(
      SkyIslandTokens.spaceSm,
      math.max(SkyIslandTokens.spaceSm, screen.width - labelW - SkyIslandTokens.spaceSm),
    ).toDouble();
    final top = (pt.dy - labelH * 0.5).clamp(
      SkyIslandTokens.spaceMd,
      math.max(SkyIslandTokens.spaceMd, screen.height - labelH - SkyIslandTokens.spaceMd),
    ).toDouble();
    final active = index == state.selectedIndex;

    return Positioned(
      left: left,
      top: top,
      width: labelW,
      height: labelH,
      child: Center(
        child: Transform.scale(
          scale: active ? 1.08 : 0.94,
          child: Text(
            state.tiers[index],
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.fade,
            style: SkyIslandTokens.monoStyle(
              active
                  ? state.accent
                  : state.palette.inkSecondary.withValues(
                      alpha: SkyIslandTokens.alphaDimmedLabel,
                    ),
              size: active
                  ? SkyIslandTokens.textCaption
                  : SkyIslandTokens.textMicro,
              weight: active ? FontWeight.w700 : FontWeight.w500,
              letterSpacing: SkyIslandTokens.letterSpacingKicker,
              suppressDecoration: true,
              shadows: state.palette.isDark
                  ? <Shadow>[
                      Shadow(
                        color: state.palette.shadowColor.withValues(
                          alpha: active
                              ? SkyIslandTokens.alphaTetherPeak
                              : SkyIslandTokens.alphaSecondaryLabel,
                        ),
                        blurRadius: SkyIslandTokens.spaceXs,
                      ),
                    ]
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

final class _SkyThumbArcLinePainter extends CustomPainter {
  const _SkyThumbArcLinePainter({required this.state});

  final _SkyThumbArcOverlayState state;

  @override
  void paint(Canvas canvas, Size size) {
    final track = state.track;
    final maxIdx = track.maxIdx;
    final clampedU = state.continuousU.clamp(0.0, maxIdx.toDouble());
    final palette = state.palette;

    const samples = 28;
    final fullPath = Path();
    final activePath = Path();
    var activeStarted = false;
    for (var s = 0; s <= samples; s++) {
      final u = (s / samples) * maxIdx;
      final p = track.pointForIndex(u);
      if (s == 0) {
        fullPath.moveTo(p.dx, p.dy);
      } else {
        fullPath.lineTo(p.dx, p.dy);
      }
      if (u <= clampedU) {
        if (!activeStarted) {
          activePath.moveTo(p.dx, p.dy);
          activeStarted = true;
        } else {
          activePath.lineTo(p.dx, p.dy);
        }
      }
    }
    final pActive = track.pointForIndex(clampedU);
    if (activeStarted) {
      activePath.lineTo(pActive.dx, pActive.dy);
    }

    canvas.drawPath(
      fullPath,
      Paint()
        ..color = palette.shadowColor.withValues(
          alpha: palette.isDark
              ? SkyIslandTokens.alphaHaloShadow
              : SkyIslandTokens.alphaHairlineSubtle,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeHalo
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      fullPath,
      Paint()
        ..color = palette.inkMuted.withValues(
          alpha: SkyIslandTokens.alphaTetherRest,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeStandard
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      activePath,
      Paint()
        ..color = state.accent.withValues(
          alpha: SkyIslandTokens.alphaTetherPeak,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeActive
        ..strokeCap = StrokeCap.round,
    );

    for (var i = 0; i < state.tiers.length; i++) {
      final p = track.pointForIndex(i.toDouble());
      final passed = i <= clampedU + 0.12;
      final isSelected = i == state.selectedIndex;
      canvas.drawCircle(
        p,
        isSelected
            ? SkyIslandTokens.buoySeparatorSize
            : SkyIslandTokens.radiusMicroDot,
        Paint()
          ..color = (passed ? state.accent : palette.inkMuted).withValues(
            alpha: isSelected
                ? SkyIslandTokens.alphaActiveLabel
                : (passed
                      ? SkyIslandTokens.alphaSecondaryLabel
                      : SkyIslandTokens.alphaDimmedLabel),
          ),
      );
    }

    canvas.drawCircle(
      pActive,
      SkyIslandTokens.statusDotMd,
      Paint()
        ..color = state.accent.withValues(
          alpha: SkyIslandTokens.alphaHairlineDefault,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeHairline,
    );
    canvas.drawCircle(
      pActive,
      SkyIslandTokens.statusDotSm * 0.65,
      Paint()..color = state.accent,
    );
  }

  @override
  bool shouldRepaint(covariant _SkyThumbArcLinePainter old) =>
      (old.state.continuousU - state.continuousU).abs() > 0.002 ||
      old.state.selectedIndex != state.selectedIndex ||
      old.state.track.dir != state.track.dir ||
      old.state.palette.brightness != state.palette.brightness;
}
