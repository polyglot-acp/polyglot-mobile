import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../../state/pda_mascot_controller.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import 'mascot_sprite_player.dart';

/// Top-crown curtain-tug actor triggered by `polyglot_set_ui_mode` or mode
/// switches (`Room <-> Studio`).
///
/// - Occupies `0 dp` with zero active tickers at rest.
/// - Drops smoothly out from beneath `SkyIslandTopCrown` via
///   [SkyIslandTokens.springBuoyantSettle], fires a synchronized haptic +
///   [onCrownTugImpulse] at the downward pull peak (`550ms`), and retracts
///   cleanly behind the crown once the cycle completes.
final class MascotTopCurtainActor extends StatefulWidget {
  const MascotTopCurtainActor({
    super.key,
    required this.state,
    required this.onCrownTugImpulse,
    this.impulseDelay = const Duration(milliseconds: 550),
  });

  final PdaMascotResolvedState state;
  final VoidCallback onCrownTugImpulse;
  final Duration impulseDelay;

  @override
  State<MascotTopCurtainActor> createState() => _MascotTopCurtainActorState();
}

final class _MascotTopCurtainActorState extends State<MascotTopCurtainActor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _dropController;
  Timer? _impulseTimer;
  int _dropSeq = 0;

  @override
  void initState() {
    super.initState();
    _dropController = AnimationController.unbounded(
      vsync: this,
      value: widget.state.curtainTugActive ? 1.0 : 0.0,
    );
    if (widget.state.curtainTugActive) {
      _scheduleCrownImpulse();
    }
  }

  @override
  void didUpdateWidget(covariant MascotTopCurtainActor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final epochAdvanced =
        widget.state.curtainTugEpoch != oldWidget.state.curtainTugEpoch;

    if (widget.state.curtainTugActive &&
        (!oldWidget.state.curtainTugActive || epochAdvanced)) {
      _animateDropTo(1.0, immediate: disableAnimations);
      if (!disableAnimations) {
        _scheduleCrownImpulse();
      }
    } else if (!widget.state.curtainTugActive &&
        oldWidget.state.curtainTugActive) {
      _cancelImpulseTimer();
      _animateDropTo(0.0, immediate: disableAnimations);
    }
  }

  void _scheduleCrownImpulse() {
    _cancelImpulseTimer();
    _impulseTimer = Timer(widget.impulseDelay, () {
      _impulseTimer = null;
      if (!mounted || !widget.state.curtainTugActive) return;
      unawaited(HapticFeedback.mediumImpact());
      widget.onCrownTugImpulse();
    });
  }

  void _cancelImpulseTimer() {
    _impulseTimer?.cancel();
    _impulseTimer = null;
  }

  void _animateDropTo(double target, {required bool immediate}) {
    final seq = ++_dropSeq;
    _dropController.stop();
    if (immediate) {
      _dropController.value = target;
      return;
    }
    final start = _dropController.value.clamp(0.0, 1.0);
    if ((start - target).abs() <= 0.005) {
      _dropController.value = target;
      return;
    }
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: start,
      end: target,
      velocity: target > start ? 2.6 : -2.8,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _dropController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _dropSeq) return;
        _dropController.value = target;
        if (target == 0.0) {
          setState(() {});
        }
      }),
    );
  }

  @override
  void dispose() {
    _cancelImpulseTimer();
    _dropController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clip = widget.state.curtainClip;
    if (clip == null || MediaQuery.disableAnimationsOf(context)) {
      return const SizedBox.shrink();
    }
    final hiddenAtRest =
        !widget.state.curtainTugActive &&
        !_dropController.isAnimating &&
        _dropController.value <= 0.01;
    if (hiddenAtRest) {
      return const SizedBox.shrink();
    }

    final spriteSize = (widget.state.baseSizeDp * clip.scale).clamp(
      56.0,
      144.0,
    );

    return SizedBox(
      key: const ValueKey<String>('mascot-top-curtain-actor'),
      height: spriteSize + 12.0,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _dropController,
          child: MascotSpritePlayer(
            clip: clip,
            size: spriteSize,
          ),
          builder: (context, spriteChild) {
            final t = _dropController.value.clamp(0.0, 1.12);
            if (t <= 0.01 && !widget.state.curtainTugActive) {
              return const SizedBox.shrink();
            }
            final slideY = -(1.0 - t) * spriteSize - clip.topOverlapDp;
            return ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                child: Transform.translate(
                  offset: Offset(0.0, slideY),
                  child: SizedBox(
                    width: spriteSize,
                    height: spriteSize,
                    child: spriteChild,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
