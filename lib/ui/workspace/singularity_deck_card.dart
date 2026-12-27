import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show DelayedMultiDragGestureRecognizer, MultiDragGestureRecognizer;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Long-press reorder handle with an explicit [delay] (200ms) for tactile
/// pure-reorder drag inside the Black Hole deck list.
final class FastReorderDragStartListener extends ReorderableDragStartListener {
  const FastReorderDragStartListener({
    super.key,
    required super.child,
    required super.index,
    required this.delay,
  });

  final Duration delay;

  @override
  MultiDragGestureRecognizer createRecognizer() =>
      DelayedMultiDragGestureRecognizer(delay: delay, debugOwner: this);
}

/// Visual + accessibility specification for one directional gesture cue on
/// [IsomorphicDeckCard].
typedef DeckCueSpec = (String label, Color color, String semanticsLabel);

enum _DeckSwipeAxis { none, horizontal, vertical }

/// Zero-button 4-way gesture card shared identically across both `Black Hole`
/// and `KB` tabs of `SingularityDeckSheet`.
///
/// - Horizontal drags (`→` / `←`) always operate across the full card width.
/// - When [verticalDragOnBody] is `true` (list fits without overflowing),
///   vertical drags (`↑ Float` / `↓ Quote`) work across the full card.
/// - When [verticalDragOnBody] is `false` (scrollable list with many items),
///   vertical drags on the card body pass straight to the parent `ListView`
///   for uninterrupted scrolling, while a subtle right-edge vertical drag grip
///   ([verticalGripKey]) handles `↑ Float` / `↓ Quote`.
final class IsomorphicDeckCard extends StatefulWidget {
  const IsomorphicDeckCard({
    super.key,
    required this.surface,
    required this.isDark,
    required this.upCue,
    required this.downCue,
    required this.rightCue,
    required this.leftCue,
    required this.child,
    this.borderOverride,
    this.verticalDragOnBody = true,
    this.verticalGripKey,
    this.onTap,
    this.onSwipeUp,
    this.onSwipeDown,
    this.onSwipeRight,
    this.onSwipeLeft,
  });

  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final Color? borderOverride;
  final bool verticalDragOnBody;
  final Key? verticalGripKey;
  final DeckCueSpec upCue;
  final DeckCueSpec downCue;
  final DeckCueSpec rightCue;
  final DeckCueSpec leftCue;
  final VoidCallback? onTap;
  final VoidCallback? onSwipeUp;
  final VoidCallback? onSwipeDown;
  final VoidCallback? onSwipeRight;
  final VoidCallback? onSwipeLeft;
  final Widget child;

  @override
  State<IsomorphicDeckCard> createState() => _IsomorphicDeckCardState();
}

final class _IsomorphicDeckCardState extends State<IsomorphicDeckCard>
    with SingleTickerProviderStateMixin {
  static const double _kHThreshold = 52.0;
  static const double _kHVelocity = 400.0;
  static const double _kVThreshold = 40.0;
  static const double _kVVelocity = 340.0;

  late final AnimationController _rebound;
  _DeckSwipeAxis _axis = _DeckSwipeAxis.none;
  Offset _drag = Offset.zero;
  Offset _reboundStart = Offset.zero;
  int _reboundSeq = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _rebound = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onTick);
  }

  @override
  void dispose() {
    _rebound
      ..removeListener(_onTick)
      ..dispose();
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    setState(() => _drag = _reboundStart * _rebound.value.clamp(0.0, 1.2));
  }

  void _begin(_DeckSwipeAxis axis) {
    _reboundSeq++;
    if (_rebound.isAnimating) _rebound.stop();
    _axis = axis;
    _drag = Offset.zero;
    _armed = false;
  }

  void _updateDrag(double delta, {required bool horizontal}) {
    final targetAxis = horizontal
        ? _DeckSwipeAxis.horizontal
        : _DeckSwipeAxis.vertical;
    if (_axis != targetAxis) return;
    final next = ((horizontal ? _drag.dx : _drag.dy) + delta).clamp(
      horizontal ? -140.0 : -110.0,
      horizontal ? 140.0 : 110.0,
    );
    final enabled = horizontal
        ? (next >= 0 ? widget.onSwipeRight != null : widget.onSwipeLeft != null)
        : (next < 0 ? widget.onSwipeUp != null : widget.onSwipeDown != null);
    final nextArmed =
        enabled && next.abs() >= (horizontal ? _kHThreshold : _kVThreshold);
    if (nextArmed != _armed) {
      _armed = nextArmed;
      unawaited(HapticFeedback.selectionClick());
    }
    setState(
      () => _drag = horizontal
          ? Offset(next.toDouble(), 0.0)
          : Offset(0.0, next.toDouble()),
    );
  }

  void _endDrag(double velocity, {required bool horizontal}) {
    final targetAxis = horizontal
        ? _DeckSwipeAxis.horizontal
        : _DeckSwipeAxis.vertical;
    if (_axis != targetAxis) return;
    final d = horizontal ? _drag.dx : _drag.dy;
    final thr = horizontal ? _kHThreshold : _kVThreshold;
    final vel = horizontal ? _kHVelocity : _kVVelocity;
    _axis = _DeckSwipeAxis.none;
    _armed = false;
    final posCb = horizontal ? widget.onSwipeRight : widget.onSwipeDown;
    final negCb = horizontal ? widget.onSwipeLeft : widget.onSwipeUp;
    if (posCb != null && (d >= thr || (velocity >= vel && d >= 10.0))) {
      setState(() => _drag = Offset.zero);
      posCb();
      return;
    }
    if (negCb != null && (d <= -thr || (velocity <= -vel && d <= -10.0))) {
      setState(() => _drag = Offset.zero);
      negCb();
      return;
    }
    _startRebound();
  }

  void _cancelDrag() {
    _axis = _DeckSwipeAxis.none;
    _armed = false;
    _startRebound();
  }

  void _startRebound() {
    if (_drag.distance < 0.5 || MediaQuery.disableAnimationsOf(context)) {
      if (_drag != Offset.zero) setState(() => _drag = Offset.zero);
      return;
    }
    _reboundStart = _drag;
    final seq = ++_reboundSeq;
    _rebound
      ..stop()
      ..value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: -2.0,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _rebound.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _reboundSeq) return;
        _rebound.value = 0.0;
        if (_drag != Offset.zero) setState(() => _drag = Offset.zero);
      }),
    );
  }

  DeckCueSpec? _activeCue() {
    if (_drag.dx.abs() >= 14.0 && _drag.dx.abs() >= _drag.dy.abs()) {
      return _drag.dx > 0
          ? (widget.onSwipeRight != null ? widget.rightCue : null)
          : (widget.onSwipeLeft != null ? widget.leftCue : null);
    }
    if (_drag.dy.abs() >= 12.0 && _drag.dy.abs() > _drag.dx.abs()) {
      return _drag.dy < 0
          ? (widget.onSwipeUp != null ? widget.upCue : null)
          : (widget.onSwipeDown != null ? widget.downCue : null);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.surface;
    final cue = _activeCue();
    final dx =
        _drag.dx.sign *
        LiquidSpringPhysics.rubberBand(
          _drag.dx.abs(),
          maxPull: 62.0,
          resistance: 54.0,
        );
    final dy =
        _drag.dy.sign *
        LiquidSpringPhysics.rubberBand(
          _drag.dy.abs(),
          maxPull: 40.0,
          resistance: 38.0,
        );
    final borderColor = cue != null
        ? cue.$2.withValues(alpha: _armed ? 0.88 : 0.45)
        : (widget.borderOverride ??
              s.hairlineBorder.withValues(alpha: widget.isDark ? 0.65 : 0.85));
    final actions = <CustomSemanticsAction, VoidCallback>{
      if (widget.onSwipeUp != null)
        CustomSemanticsAction(label: widget.upCue.$3): widget.onSwipeUp!,
      if (widget.onSwipeDown != null)
        CustomSemanticsAction(label: widget.downCue.$3): widget.onSwipeDown!,
      if (widget.onSwipeRight != null)
        CustomSemanticsAction(label: widget.rightCue.$3): widget.onSwipeRight!,
      if (widget.onSwipeLeft != null)
        CustomSemanticsAction(label: widget.leftCue.$3): widget.onSwipeLeft!,
    };

    final hasH = widget.onSwipeLeft != null || widget.onSwipeRight != null;
    final hasV = widget.onSwipeUp != null || widget.onSwipeDown != null;
    final bodyVerticalDrag = hasV && widget.verticalDragOnBody;
    final showRightGrip = hasV && !widget.verticalDragOnBody;

    final innerContent = showRightGrip
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: widget.child),
              const SizedBox(width: 4),
              GestureDetector(
                key: widget.verticalGripKey,
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (_) => _begin(_DeckSwipeAxis.vertical),
                onVerticalDragUpdate: (d) =>
                    _updateDrag(d.delta.dy, horizontal: false),
                onVerticalDragEnd: (d) =>
                    _endDrag(d.primaryVelocity ?? 0.0, horizontal: false),
                onVerticalDragCancel: _cancelDrag,
                child: SizedBox(
                  width: 24,
                  height: 36,
                  child: Center(
                    child: Icon(
                      Icons.unfold_more_rounded,
                      size: 15,
                      color: s.inkMuted.withValues(alpha: 0.65),
                    ),
                  ),
                ),
              ),
            ],
          )
        : widget.child;

    final box = Container(
      padding: EdgeInsets.fromLTRB(12, 10, showRightGrip ? 4 : 12, 10),
      decoration: BoxDecoration(
        color: cue != null
            ? Color.alphaBlend(
                cue.$2.withValues(alpha: _armed ? 0.14 : 0.06),
                s.slipSurface,
              )
            : s.slipSurface,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: borderColor, width: _armed ? 1.25 : 0.85),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          innerContent,
          if (cue != null)
            Positioned(
              right: showRightGrip ? 26 : 0,
              top: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6.5,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: cue.$2.withValues(alpha: _armed ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: cue.$2.withValues(alpha: _armed ? 0.72 : 0.36),
                    width: 0.75,
                  ),
                ),
                child: Text(
                  cue.$1,
                  style: SkyIslandTokens.monoStyle(
                    cue.$2,
                    size: 9.2,
                    weight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    final body = (dx == 0.0 && dy == 0.0)
        ? box
        : Transform.translate(
            offset: Offset(dx, dy),
            child: Transform.rotate(
              angle: (dx / 380.0).clamp(-0.06, 0.06),
              child: Transform.scale(
                scale: 1.0 - math.min(0.03, _drag.distance / 1400.0),
                child: box,
              ),
            ),
          );

    return Semantics(
      customSemanticsActions: actions.isEmpty ? null : actions,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onHorizontalDragStart: hasH
            ? (_) => _begin(_DeckSwipeAxis.horizontal)
            : null,
        onHorizontalDragUpdate: hasH
            ? (d) => _updateDrag(d.delta.dx, horizontal: true)
            : null,
        onHorizontalDragEnd: hasH
            ? (d) => _endDrag(d.primaryVelocity ?? 0.0, horizontal: true)
            : null,
        onHorizontalDragCancel: hasH ? _cancelDrag : null,
        onVerticalDragStart: bodyVerticalDrag
            ? (_) => _begin(_DeckSwipeAxis.vertical)
            : null,
        onVerticalDragUpdate: bodyVerticalDrag
            ? (d) => _updateDrag(d.delta.dy, horizontal: false)
            : null,
        onVerticalDragEnd: bodyVerticalDrag
            ? (d) => _endDrag(d.primaryVelocity ?? 0.0, horizontal: false)
            : null,
        onVerticalDragCancel: bodyVerticalDrag ? _cancelDrag : null,
        child: body,
      ),
    );
  }
}
