import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_effort_lever_solver.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

export 'sky_island_effort_lever_solver.dart';

part 'sky_island_effort_lever_overlay.dart';

const double _kLeverLockDistPx = 10.0;
const double _kLeverCamWeight = 0.14;
const double _kLeverPerspective = 0.0020;

@immutable
final class _LeverMotionState {
  const _LeverMotionState({
    required this.liveU,
    required this.tiltX,
    required this.tiltY,
    required this.crestFactor,
    required this.dirLocked,
    required this.selectedIndex,
    required this.activeDir,
    required this.activeSign,
  });

  final double liveU;
  final double tiltX;
  final double tiltY;
  final double crestFactor;
  final bool dirLocked;
  final int selectedIndex;
  final Offset activeDir;
  final double activeSign;
}

/// Omnidirectional Thumb-Arc Mechanical Effort Lever (ADR 0014 §2.3).
///
/// - Resting `62dp` Standard Island shows clean nameplate + ordinal (`3/4`) +
///   active tier with **zero static horizontal slider track**.
/// - Dragging in any natural single-thumb direction spawns an unclipped
///   Altitude-3 (`orbital`) curved arc with automatic redirection near edges
///   and commits the selected tier once on pointer release.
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
  late final ValueNotifier<_LeverMotionState> _motionNotifier;
  final _SkyThumbArcController _arcController = _SkyThumbArcController();
  OverlayEntry? _overlayEntry;

  bool _dragging = false;
  int? _activePointerId;
  int _dragStartIdx = 0;
  int _activeSelectedIdx = 0;
  int _settleEpoch = 0;
  Offset _dragOriginGlobal = Offset.zero;
  Offset _downGlobal = Offset.zero;
  double _maxDrift = 0.0;
  bool _dirLocked = false;
  SkyThumbArcTrack? _activeTrack;
  Offset _fallbackDir = const Offset(1.0, 0.0);
  double _fallbackSign = 1.0;
  SkyIslandPalette? _dragPalette;
  Color? _dragAccent;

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
    _activeSelectedIdx = _clampedSelectedIndex;
    final initialU = _activeSelectedIdx.toDouble();
    _motionNotifier = ValueNotifier<_LeverMotionState>(
      _LeverMotionState(
        liveU: initialU,
        tiltX: 0.0,
        tiltY: 0.0,
        crestFactor: 0.0,
        dirLocked: false,
        selectedIndex: _activeSelectedIdx,
        activeDir: _fallbackDir,
        activeSign: _fallbackSign,
      ),
    );
    _settleController = AnimationController.unbounded(
      vsync: this,
      value: initialU,
    )..addListener(_onSettleTick);
  }

  @override
  void didUpdateWidget(covariant SkyIslandEffortLever oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging) {
      final clamped = _clampedSelectedIndex;
      if (clamped != _activeSelectedIdx) {
        _activeSelectedIdx = clamped;
        _snapMotionTo(clamped);
      }
    }
  }

  @override
  void deactivate() {
    _activePointerId = null;
    _dragging = false;
    _dirLocked = false;
    _activeTrack = null;
    _dragPalette = null;
    _dragAccent = null;
    _removeOverlay();
    super.deactivate();
  }

  @override
  void dispose() {
    _removeOverlay();
    _settleController
      ..removeListener(_onSettleTick)
      ..dispose();
    _motionNotifier.dispose();
    super.dispose();
  }

  void _onSettleTick() {
    if (!_dragging && mounted) {
      final cur = _motionNotifier.value;
      _motionNotifier.value = _LeverMotionState(
        liveU: _settleController.value,
        tiltX: 0.0,
        tiltY: 0.0,
        crestFactor: 0.0,
        dirLocked: cur.dirLocked,
        selectedIndex: _activeSelectedIdx,
        activeDir: cur.activeDir,
        activeSign: cur.activeSign,
      );
    }
  }

  void _snapMotionTo(int targetIdx) {
    _settleEpoch++;
    _settleController.stop();
    final target = targetIdx.toDouble();
    _settleController.value = target;
    final cur = _motionNotifier.value;
    _motionNotifier.value = _LeverMotionState(
      liveU: target,
      tiltX: 0.0,
      tiltY: 0.0,
      crestFactor: 0.0,
      dirLocked: false,
      selectedIndex: targetIdx,
      activeDir: cur.activeDir,
      activeSign: cur.activeSign,
    );
  }

  void _animateTo(int targetIdx) {
    if (!mounted) return;
    final target = targetIdx.toDouble();
    if (MediaQuery.disableAnimationsOf(context)) {
      _snapMotionTo(targetIdx);
      return;
    }
    final epoch = ++_settleEpoch;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: _motionNotifier.value.liveU,
      end: target,
      velocity: 0.0,
      spring: SkyIslandTokens.springTautDetent,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _settleController.animateWith(sim).whenComplete(() {
        if (!mounted || epoch != _settleEpoch || _dragging) return;
        _snapMotionTo(_activeSelectedIdx);
      }),
    );
  }

  void _insertOverlay() {
    if (_overlayEntry != null) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _overlayEntry = OverlayEntry(
      builder: (_) => _SkyThumbArcOverlay(controller: _arcController),
    );
    overlay.insert(_overlayEntry!);
  }

  void _removeOverlay() {
    _arcController.clear();
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _publishArcLabels() {
    final track = _activeTrack;
    final palette = _dragPalette;
    final accent = _dragAccent;
    if (track == null || palette == null || accent == null) return;
    _arcController.updateLabels(
      _SkyThumbArcState(
        track: track,
        tiers: widget.tiers,
        selectedIndex: _activeSelectedIdx,
        accent: accent,
        palette: palette,
      ),
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null || widget.tiers.length < 2) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    _settleEpoch++;
    _settleController.stop();
    _activePointerId = event.pointer;
    _dragging = true;
    _activeSelectedIdx = _clampedSelectedIndex;
    _dragStartIdx = _activeSelectedIdx;
    _downGlobal = event.position;
    _maxDrift = 0.0;
    _dirLocked = false;
    _activeTrack = null;
    final palette = SkyIslandPalette.of(context);
    _dragPalette = palette;
    _dragAccent = widget.accentColor ?? palette.studioAccent;
    final box = context.findRenderObject() as RenderBox?;
    _dragOriginGlobal = box != null && box.hasSize
        ? box.localToGlobal(box.size.center(Offset.zero))
        : event.position;
    _motionNotifier.value = _LeverMotionState(
      liveU: _activeSelectedIdx.toDouble(),
      tiltX: 0.0,
      tiltY: 0.0,
      crestFactor: 0.0,
      dirLocked: false,
      selectedIndex: _activeSelectedIdx,
      activeDir: _fallbackDir,
      activeSign: _fallbackSign,
    );
    setState(() {});
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId || widget.tiers.length < 2) return;
    final lastIdx = widget.tiers.length - 1;
    final totalDelta = event.position - _downGlobal;
    final dist = totalDelta.distance;
    if (dist > _maxDrift) _maxDrift = dist;

    var justLocked = false;
    if (!_dirLocked) {
      if (dist < _kLeverLockDistPx) return;
      _dirLocked = true;
      justLocked = true;
      final rawDir = totalDelta / dist;
      _fallbackDir = rawDir;
      _fallbackSign = _dragStartIdx >= lastIdx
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
    final double activeSign;
    if (track != null) {
      rawU = track.projectDeltaToU(totalDelta);
      activeDir = track.dir;
      activeSign = track.stepSign;
    } else {
      final proj =
          totalDelta.dx * _fallbackDir.dx + totalDelta.dy * _fallbackDir.dy;
      rawU = (_dragStartIdx +
              (proj / SkyThumbArcSolver.minStepPx) * _fallbackSign)
          .clamp(0.0, lastIdx.toDouble());
      activeDir = _fallbackDir;
      activeSign = _fallbackSign;
    }

    final nearest = rawU.round().clamp(0, lastIdx);
    final delta = (rawU - nearest).clamp(-0.5, 0.5);
    final cam = math.sin(2.0 * math.pi * delta);
    final warpedU = nearest + delta - _kLeverCamWeight * cam;
    final detentChanged = nearest != _activeSelectedIdx;

    if (detentChanged) {
      _activeSelectedIdx = nearest;
      if (nearest == lastIdx) {
        unawaited(HapticFeedback.mediumImpact());
      } else {
        unawaited(HapticFeedback.selectionClick());
      }
    }

    final tiltY = (activeDir.dx * delta * 0.22).clamp(-0.13, 0.13);
    final tiltX = (-activeDir.dy * delta * 0.18).clamp(-0.11, 0.11);
    final crestFactor = (1.0 - (delta.abs() - 0.5).abs() * 2.0).clamp(0.0, 1.0);

    _motionNotifier.value = _LeverMotionState(
      liveU: warpedU,
      tiltX: tiltX,
      tiltY: tiltY,
      crestFactor: crestFactor,
      dirLocked: _dirLocked,
      selectedIndex: _activeSelectedIdx,
      activeDir: activeDir,
      activeSign: activeSign,
    );
    if (justLocked || detentChanged) {
      _publishArcLabels();
    }
    if (_activeTrack != null) {
      _arcController.updateContinuousU(warpedU);
    }
    if (detentChanged) {
      setState(() {});
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    final wasTap = !_dirLocked && _maxDrift < _kLeverLockDistPx;
    if (wasTap) {
      _resetDragFields();
      _stepCyclic();
      return;
    }
    final committedIdx = _activeSelectedIdx;
    final didChange = committedIdx != _dragStartIdx;
    _finishDrag(targetIdx: committedIdx);
    if (didChange) {
      widget.onChanged(committedIdx);
      if (!mounted) return;
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _activeSelectedIdx = _clampedSelectedIndex;
    _finishDrag(targetIdx: _activeSelectedIdx);
  }

  void _resetDragFields() {
    _activePointerId = null;
    _dragging = false;
    _dirLocked = false;
    _activeTrack = null;
    _dragPalette = null;
    _dragAccent = null;
    _removeOverlay();
  }

  void _finishDrag({required int targetIdx}) {
    final cur = _motionNotifier.value;
    final shouldSettle = cur.dirLocked;
    _resetDragFields();
    if (shouldSettle) {
      _motionNotifier.value = _LeverMotionState(
        liveU: cur.liveU,
        tiltX: 0.0,
        tiltY: 0.0,
        crestFactor: 0.0,
        dirLocked: true,
        selectedIndex: targetIdx,
        activeDir: cur.activeDir,
        activeSign: cur.activeSign,
      );
      setState(() {});
      _animateTo(targetIdx);
    } else {
      _snapMotionTo(targetIdx);
      setState(() {});
    }
  }

  void _stepCyclic() {
    if (widget.tiers.length < 2) return;
    final next = (_activeSelectedIdx + 1) % widget.tiers.length;
    _activeSelectedIdx = next;
    _snapMotionTo(next);
    if (next == widget.tiers.length - 1) {
      unawaited(HapticFeedback.mediumImpact());
    } else {
      unawaited(HapticFeedback.selectionClick());
    }
    widget.onChanged(next);
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tiers.isEmpty) return const SizedBox.shrink();
    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.studioAccent;
    final lastIdx = widget.tiers.length - 1;
    final selectedIdx =
        (_dragging ? _activeSelectedIdx : _clampedSelectedIndex)
            .clamp(0, lastIdx);
    final discreteProgress = lastIdx == 0
        ? 1.0
        : (selectedIdx / lastIdx).clamp(0.0, 1.0);
    final activeTier = widget.tiers[selectedIdx];
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final nextTier = selectedIdx < lastIdx
        ? '${widget.tiers[selectedIdx + 1]} (${selectedIdx + 2}/${widget.tiers.length})'
        : null;
    final prevTier = selectedIdx > 0
        ? '${widget.tiers[selectedIdx - 1]} ($selectedIdx/${widget.tiers.length})'
        : null;

    final cachedSurface = RepaintBoundary(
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
          discreteProgress,
        )!,
        rimWidth: _dragging
            ? SkyIslandTokens.rimWidthActive
            : SkyIslandTokens.rimWidthDefault,
        skylightTint: lerpDouble(
          SkyIslandTokens.skylightTintDefault,
          SkyIslandTokens.skylightTintActive,
          discreteProgress,
        )!,
        glowStrength: _dragging
            ? SkyIslandTokens.glowStrengthActive
            : SkyIslandTokens.glowStrengthOff,
        opacity: SkyIslandTokens.surfaceOpacityResting,
        child: SkyIslandStandardTileContent(
          label: widget.label,
          labelColor: palette.inkMuted,
          trailing: Text(
            '${selectedIdx + 1}/${widget.tiers.length}',
            style: SkyIslandTokens.monoStyle(
              palette.inkMuted.withValues(
                alpha: SkyIslandTokens.alphaSecondaryLabel,
              ),
              size: SkyIslandTokens.textMicro,
            ),
          ),
          bottom: Row(
            children: [
              Container(
                width: SkyIslandTokens.statusDotMd,
                height: SkyIslandTokens.statusDotMd,
                decoration: BoxDecoration(
                  color: accent.withValues(
                    alpha: lerpDouble(
                      SkyIslandTokens.alphaDimmedLabel,
                      1.0,
                      discreteProgress,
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
                      0.35 + discreteProgress * 0.65,
                    )!,
                    size: SkyIslandTokens.textEmphasis,
                    weight: FontWeight.w700,
                    letterSpacing: SkyIslandTokens.letterSpacingKicker,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Semantics(
      slider: true,
      label: widget.label,
      value: '$activeTier (${selectedIdx + 1}/${widget.tiers.length})',
      increasedValue: nextTier,
      decreasedValue: prevTier,
      onIncrease: selectedIdx < lastIdx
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
        child: ValueListenableBuilder<_LeverMotionState>(
          valueListenable: _motionNotifier,
          child: cachedSurface,
          builder: (context, motion, child) {
            final scaleX = disableAnimations
                ? 1.0
                : (1.0 + motion.crestFactor * 0.04);
            final scaleY = disableAnimations ? 1.0 : (1.0 / math.sqrt(scaleX));
            final nudgeScalar = !disableAnimations && motion.dirLocked
                ? ((motion.liveU - motion.selectedIndex) *
                        motion.activeSign *
                        6.5)
                    .clamp(-5.5, 5.5)
                : 0.0;
            final nudge = motion.dirLocked
                ? motion.activeDir * nudgeScalar
                : Offset.zero;

            final matrix = Matrix4.identity()
              ..setEntry(3, 2, _kLeverPerspective)
              ..translateByDouble(nudge.dx, nudge.dy, 0.0, 1.0)
              ..rotateX(disableAnimations ? 0.0 : motion.tiltX)
              ..rotateY(disableAnimations ? 0.0 : motion.tiltY)
              ..scaleByDouble(scaleX, scaleY, 1.0, 1.0);

            return Transform(
              alignment: Alignment.center,
              transform: matrix,
              child: child,
            );
          },
        ),
      ),
    );
  }
}
