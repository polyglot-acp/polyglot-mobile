import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../../state/pda_mascot_controller.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import 'mascot_sprite_player.dart';

/// Composer-docked mascot stage anchor physically coupled to:
/// - Soft keyboard height & multi-line composer growth via parent positioning
/// - 1:1 live drag and spring rebound of `SkyIslandSoloComposer` via
///   [islandOffsetListenable]
/// - 1:1 finger-driven bottom overscroll peek in Room Mode via
///   [PdaMascotResolvedState.overscrollPeekT]
/// - Direct tap squash-and-stretch + rapid-poke shiver via
///   [LiquidSpringPhysics] and [HapticFeedback]
///
/// Positioned strictly over its own sprite footprint so surrounding timeline
/// gestures and composer touches remain 100% unobstructed.
final class MascotComposerAnchor extends StatefulWidget {
  const MascotComposerAnchor({
    super.key,
    required this.state,
    required this.onTap,
    this.maxRimOverlapDp = 24.0,
    this.islandOffsetListenable,
  });

  final PdaMascotResolvedState state;
  final VoidCallback onTap;
  final double maxRimOverlapDp;
  final ValueListenable<Offset>? islandOffsetListenable;

  @override
  State<MascotComposerAnchor> createState() => _MascotComposerAnchorState();
}

final class _MascotComposerAnchorState extends State<MascotComposerAnchor>
    with TickerProviderStateMixin {
  static const SpringDescription _kPokeShakeSpring = SpringDescription(
    mass: 0.9,
    stiffness: 520.0,
    damping: 14.0,
  );

  late final AnimationController _visibilityController;
  late final AnimationController _tapBounceController;
  late final AnimationController _pokeShakeController;
  int _visibilitySeq = 0;

  @override
  void initState() {
    super.initState();
    final initialVis = widget.state.composerVisible ? 1.0 : 0.0;
    _visibilityController = AnimationController.unbounded(
      vsync: this,
      value: initialVis,
    );
    _tapBounceController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _pokeShakeController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant MascotComposerAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    if (widget.state.overscrollPeekT == null &&
        (oldWidget.state.composerVisible != widget.state.composerVisible ||
            oldWidget.state.overscrollPeekT != null)) {
      if (oldWidget.state.overscrollPeekT != null) {
        _visibilityController.value = Curves.easeOutCubic.transform(
          oldWidget.state.overscrollPeekT!.clamp(0.0, 1.0),
        );
      }
      _animateVisibilityTo(
        widget.state.composerVisible ? 1.0 : 0.0,
        immediate: disableAnimations,
      );
    }

    if (widget.state.tapBounceEpoch != oldWidget.state.tapBounceEpoch &&
        !disableAnimations) {
      unawaited(HapticFeedback.selectionClick());
      _triggerTapBounce();
    }

    if (widget.state.pokeShakeEpoch != oldWidget.state.pokeShakeEpoch &&
        !disableAnimations) {
      unawaited(HapticFeedback.mediumImpact());
      _triggerPokeShake();
    }
  }

  void _animateVisibilityTo(double target, {required bool immediate}) {
    final seq = ++_visibilitySeq;
    _visibilityController.stop();
    if (immediate) {
      _visibilityController.value = target;
      return;
    }
    final current = _visibilityController.value.clamp(0.0, 1.0);
    if ((current - target).abs() <= 0.005) {
      _visibilityController.value = target;
      return;
    }
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: current,
      end: target,
      velocity: target > current ? 2.4 : -2.6,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _visibilityController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _visibilitySeq) return;
        _visibilityController.value = target;
        if (target == 0.0) {
          setState(() {});
        }
      }),
    );
  }

  void _triggerTapBounce() {
    _tapBounceController.stop();
    _tapBounceController.value = 0.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 0.0,
      end: 0.0,
      velocity: 6.5,
      spring: SkyIslandTokens.springTautDetent,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(_tapBounceController.animateWith(sim));
  }

  void _triggerPokeShake() {
    _pokeShakeController.stop();
    _pokeShakeController.value = 0.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 0.0,
      end: 0.0,
      velocity: 11.0,
      spring: _kPokeShakeSpring,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(_pokeShakeController.animateWith(sim));
  }

  @override
  void dispose() {
    _visibilityController.dispose();
    _tapBounceController.dispose();
    _pokeShakeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clip = widget.state.composerClip;
    if (clip == null || MediaQuery.disableAnimationsOf(context)) {
      return const SizedBox.shrink();
    }
    final hiddenAtRest =
        !widget.state.composerVisible &&
        widget.state.overscrollPeekT == null &&
        !_visibilityController.isAnimating &&
        _visibilityController.value <= 0.01;
    if (hiddenAtRest) {
      return const SizedBox.shrink();
    }

    final spriteSize = widget.state.resolvedSpriteSize(clip);
    final rimOverlap = widget.state.clipAtRim ? 0.0 : clip.rimOverlapDp;
    final bottomClipPad = (widget.maxRimOverlapDp - rimOverlap).clamp(
      0.0,
      widget.maxRimOverlapDp,
    );

    final listenables = <Listenable>[
      _visibilityController,
      _tapBounceController,
      _pokeShakeController,
      if (widget.islandOffsetListenable != null) widget.islandOffsetListenable!,
    ];

    return AnimatedBuilder(
      key: const ValueKey<String>('mascot-composer-anchor'),
      animation: Listenable.merge(listenables),
      child: MascotSpritePlayer(
        clip: clip,
        size: spriteSize,
      ),
      builder: (context, spriteChild) {
        final overscrollT = widget.state.overscrollPeekT;
        final rawVis = overscrollT != null
            ? Curves.easeOutCubic.transform(overscrollT.clamp(0.0, 1.0))
            : _visibilityController.value;
        final vis = rawVis.clamp(0.0, 1.15);

        final islandOffset =
            widget.islandOffsetListenable?.value ?? Offset.zero;
        final slideY = (1.0 - vis) * (spriteSize * 0.92);

        final bounceT = _tapBounceController.value.clamp(-0.6, 1.0);
        final squash = LiquidSpringPhysics.squashAndStretch(
          bounceT.abs(),
          compressFactor: 0.11,
          expandFactor: 0.08,
        );
        final shakeX =
            math.sin(_pokeShakeController.value * 5.0) *
            _pokeShakeController.value.abs().clamp(0.0, 1.2) *
            6.5;

        final hitActive = widget.state.composerVisible && vis > 0.25;

        return Transform.translate(
          offset: islandOffset,
          child: Padding(
            padding: EdgeInsets.only(bottom: bottomClipPad),
            child: ClipRect(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Transform.translate(
                  offset: Offset(shakeX, slideY),
                  child: Transform(
                    alignment: Alignment.bottomCenter,
                    transform: Matrix4.diagonal3Values(
                      squash.scaleX,
                      squash.scaleY,
                      1.0,
                    ),
                    child: IgnorePointer(
                      ignoring: !hitActive,
                      child: GestureDetector(
                        key: const ValueKey<String>('mascot-composer-tap'),
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onTap,
                        child: SizedBox(
                          width: spriteSize,
                          height: spriteSize,
                          child: spriteChild,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
