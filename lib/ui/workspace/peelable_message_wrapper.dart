import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'sky_islands_models.dart';

/// Callback fired when a timeline message crosses the horizontal peel threshold
/// for Zero-Lift continuous handoff into the 2D spatial workspace.
typedef PeelMessageStartCallback = void Function(
  WorkspaceCardItem item,
  Offset globalPos,
  int pointerId,
);

enum _PeelAxis { undecided, horizontal, rejected }

/// Zero-conflict horizontal peel wrapper around a real timeline message card.
///
/// Gesture orthogonality invariants:
/// - Uses a passive axis-locked pointer [Listener] rather than competing with
///   Android `SelectionArea` / `SelectableText`'s eager internal
///   `TapAndHorizontalDragGestureRecognizer`, so single-finger horizontal peels
///   work reliably across real Markdown & user messages while leaving vertical
///   timeline scroll, horizontal code/table scroll, long-press text selection,
///   double-tap-drag selection, tap-to-quote, inline image lightbox, and voice
///   bubble tap/seek/pin 100% intact.
/// - **Lossless Peel**: While detached (`isFloating` or `isInBlackHole`,
///   including the entire Black Hole infall spiral), the original message or
///   block remains 100% readable at its exact natural height (zero placeholder
///   collapse, zero list height jump), accented only by a restrained `2px`
///   warm-gold left bar and a quiet corner `悬浮` / `黑洞` badge.
final class PeelableMessageWrapper extends StatefulWidget {
  const PeelableMessageWrapper({
    super.key,
    required this.item,
    required this.surface,
    required this.isFloating,
    required this.isInBlackHole,
    required this.onPeelStart,
    required this.onTapDetached,
    required this.child,
    this.accentBarLeftOffset = -6.0,
  });

  final WorkspaceCardItem item;
  final PolyglotSurfaceTheme surface;
  final bool isFloating;
  final bool isInBlackHole;
  final PeelMessageStartCallback onPeelStart;
  final VoidCallback onTapDetached;
  final Widget child;
  final double accentBarLeftOffset;

  @override
  State<PeelableMessageWrapper> createState() => _PeelableMessageWrapperState();
}

final class _PeelableMessageWrapperState extends State<PeelableMessageWrapper> {
  static const double _kPeelThreshold = 52.0;
  static const double _kHorizontalSlop = 18.0;
  static const double _kVerticalRejectSlop = 14.0;
  static const double _kEdgeBackExclusionPx = 24.0;
  static const double _kDiagonalVerticalAbortPx = 32.0;
  static const Duration _kLongPressGuard = Duration(milliseconds: 380);
  static const Duration _kDoubleTapGuard = Duration(milliseconds: 360);

  double _rawDragX = 0.0;
  bool _peeledInGesture = false;
  int? _activePointerId;
  Offset? _downPos;
  Duration? _downTime;
  Duration? _lastUpTime;
  Offset? _lastUpPos;
  _PeelAxis _axis = _PeelAxis.undecided;

  bool get _isDetached => widget.isFloating || widget.isInBlackHole;

  @override
  void didUpdateWidget(covariant PeelableMessageWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasDetached = oldWidget.isFloating || oldWidget.isInBlackHole;
    if (wasDetached != _isDetached) {
      _resetGesture(notify: false);
    }
  }

  void _resetGesture({bool notify = true}) {
    final hadVisualPull = _rawDragX != 0.0;
    _rawDragX = 0.0;
    _peeledInGesture = false;
    _activePointerId = null;
    _downPos = null;
    _downTime = null;
    _axis = _PeelAxis.undecided;
    if (notify && hadVisualPull && mounted) {
      setState(() {});
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_isDetached) return;
    if (_activePointerId != null) {
      // Multi-touch gesture -> abort any peel candidate immediately.
      _axis = _PeelAxis.rejected;
      if (_rawDragX != 0.0) {
        setState(() => _rawDragX = 0.0);
      }
      return;
    }
    _activePointerId = event.pointer;
    _downPos = event.position;
    _downTime = event.timeStamp;
    _rawDragX = 0.0;
    _peeledInGesture = false;

    // Guard Android system edge-back swipes along left/right screen edges.
    final screenWidth = MediaQuery.sizeOf(context).width;
    if (event.position.dx < _kEdgeBackExclusionPx ||
        (screenWidth > _kEdgeBackExclusionPx * 2 &&
            event.position.dx > screenWidth - _kEdgeBackExclusionPx)) {
      _axis = _PeelAxis.rejected;
      return;
    }

    // Guard double-tap-and-drag text selection inside SelectionArea.
    final lastUp = _lastUpTime;
    final lastPos = _lastUpPos;
    if (lastUp != null &&
        lastPos != null &&
        (event.timeStamp - lastUp) < _kDoubleTapGuard &&
        (event.position - lastPos).distance < 48.0) {
      _axis = _PeelAxis.rejected;
    } else {
      _axis = _PeelAxis.undecided;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_isDetached ||
        _peeledInGesture ||
        event.pointer != _activePointerId ||
        _axis == _PeelAxis.rejected) {
      return;
    }
    final start = _downPos;
    final startTime = _downTime;
    if (start == null || startTime == null) return;

    final total = event.position - start;
    final absDx = total.dx.abs();
    final absDy = total.dy.abs();

    if (_axis == _PeelAxis.undecided) {
      // Long-press text selection / voice pin guard: any pointer that remained
      // undecided until the guard elapsed (including a stationary hold followed
      // by a >= 18px horizontal drag) yields cleanly to text selection.
      if ((event.timeStamp - startTime) >= _kLongPressGuard) {
        _axis = _PeelAxis.rejected;
        return;
      }
      // Vertical ListView scroll wins cleanly.
      if (absDy >= _kVerticalRejectSlop && absDy > absDx * 0.85) {
        _axis = _PeelAxis.rejected;
        return;
      }
      if (absDx >= _kHorizontalSlop && absDx > absDy * 1.45) {
        _axis = _PeelAxis.horizontal;
        _rawDragX = total.dx;
      } else {
        return;
      }
    } else {
      // Abort peel cleanly if a slightly curved thumb drag turns into a
      // vertical ListView scroll instead of a deliberate horizontal peel.
      if (absDy > _kDiagonalVerticalAbortPx && absDy > absDx * 0.9) {
        _axis = _PeelAxis.rejected;
        if (_rawDragX != 0.0 && mounted) {
          setState(() => _rawDragX = 0.0);
        }
        return;
      }
      _rawDragX += event.delta.dx;
    }

    final displaced = LiquidSpringPhysics.rubberBand(
      _rawDragX.abs(),
      maxPull: 86.0,
      resistance: 54.0,
    );
    if (displaced >= _kPeelThreshold) {
      _peeledInGesture = true;
      final pointerId = event.pointer;
      setState(() => _rawDragX = 0.0);
      widget.onPeelStart(widget.item, event.position, pointerId);
      return;
    }
    setState(() {});
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _lastUpTime = event.timeStamp;
    _lastUpPos = event.position;
    _resetGesture();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _resetGesture();
  }

  bool _onChildScrollNotification(ScrollNotification notification) {
    // Yield cleanly to horizontal scrollable code blocks & Markdown tables
    // (including edge overscroll so dragging at a table boundary never peels).
    if (notification.metrics.axis == Axis.horizontal &&
        ((notification is ScrollUpdateNotification &&
                (notification.scrollDelta?.abs() ?? 0.0) > 0.5) ||
            (notification is OverscrollNotification &&
                notification.overscroll.abs() > 0.5))) {
      _axis = _PeelAxis.rejected;
      if (_rawDragX != 0.0 && mounted) {
        setState(() => _rawDragX = 0.0);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final surface = widget.surface;
    final item = widget.item;
    final detached = _isDetached;

    final sign = _rawDragX >= 0 ? 1.0 : -1.0;
    final rubber = detached
        ? 0.0
        : LiquidSpringPhysics.rubberBand(
            _rawDragX.abs(),
            maxPull: 86.0,
            resistance: 54.0,
          );
    final peelT = (rubber / _kPeelThreshold).clamp(0.0, 1.0);

    final peelTransform = peelT <= 0.001
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(sign * rubber * 0.52, -peelT * 3.0, 0.0, 1.0)
            ..rotateZ(sign * peelT * 0.026)
            ..scaleByDouble(
              1.0 + peelT * 0.014,
              1.0 + peelT * 0.014,
              1.0,
              1.0,
            ));

    return NotificationListener<ScrollNotification>(
      onNotification: _onChildScrollNotification,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        // Keep Stack + Transform + widget.child mounted unconditionally across
        // attached, dragging, floating, and Black Hole infall states so the
        // original text stays 100% readable at its exact natural height (zero
        // collapse, zero list jump, zero child remount).
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Transform(
              alignment: Alignment.center,
              transform: peelTransform,
              child: widget.child,
            ),
            if (detached)
              Positioned(
                left: widget.accentBarLeftOffset,
                top: 2,
                bottom: 2,
                width: 2.0,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: ValueKey<String>('peeled-accent-bar-${item.id}'),
                    decoration: BoxDecoration(
                      color: surface.accent.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                ),
              ),
            if (detached)
              Positioned(
                top: -2,
                right: 0,
                child: GestureDetector(
                  key: ValueKey<String>('peeled-badge-${item.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTapDetached,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: surface.cardSurface.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: surface.accent.withValues(alpha: 0.48),
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 4.5,
                          height: 4.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: surface.accent.withValues(alpha: 0.90),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          widget.isInBlackHole ? '黑洞' : '悬浮',
                          style: PolyglotTypography.mono(
                            surface.accent,
                            size: 9.2,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (!detached && peelT > 0.14)
              Positioned(
                top: 6,
                right: sign > 0 ? null : 10,
                left: sign > 0 ? 10 : null,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: surface.cardSurface.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: surface.accent.withValues(
                          alpha: 0.45 + 0.45 * peelT,
                        ),
                        width: 0.85,
                      ),
                    ),
                    child: Text(
                      peelT > 0.78 ? '松手成胶囊' : '扯离空间',
                      style: PolyglotTypography.mono(
                        surface.accent,
                        size: 9.8,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
