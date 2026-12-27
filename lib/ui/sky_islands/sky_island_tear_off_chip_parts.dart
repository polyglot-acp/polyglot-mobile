part of 'sky_island_tear_off_chip.dart';

final class _ClampedOverlayCueDelegate extends SingleChildLayoutDelegate {
  const _ClampedOverlayCueDelegate({
    required this.anchor,
    required this.safeMargin,
  });

  final Offset anchor;
  final double safeMargin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(constraints.biggest);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft = math.max(
      safeMargin,
      size.width - safeMargin - childSize.width,
    );
    final maxTop = math.max(
      safeMargin,
      size.height - safeMargin - childSize.height,
    );
    final left = (anchor.dx - childSize.width * 0.5).clamp(safeMargin, maxLeft);
    final top = (anchor.dy - childSize.height).clamp(safeMargin, maxTop);
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _ClampedOverlayCueDelegate oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.safeMargin != safeMargin;
}

/// Gesture-arena-polite directional drag recognizer for [SkyIslandTearOffChip].
///
/// Leaves taps untouched for child `GestureDetector(onTap: ...)` widgets and,
/// when [allowHorizontalScrollCoexistence] is `true`, rejects purely sideways
/// or downward drags so parent horizontal strips scroll seamlessly while
/// claiming upward / diagonal-upward tear-off pulls cleanly.
final class _TearOffDragGestureRecognizer extends OneSequenceGestureRecognizer {
  _TearOffDragGestureRecognizer({
    required this.engageDistance,
    required this.allowHorizontalScrollCoexistence,
    required this.allowVerticalScrollCoexistence,
  });

  double engageDistance;
  bool allowHorizontalScrollCoexistence;
  bool allowVerticalScrollCoexistence;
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
        final bool accepted;
        if (allowVerticalScrollCoexistence) {
          accepted =
              delta.dx.abs() >
              delta.dy.abs() *
                  SkyIslandTokens.tearOffChipHorizontalDominanceRatio;
        } else if (allowHorizontalScrollCoexistence) {
          accepted = delta.dy < 0.0 && -delta.dy >= delta.dx.abs() * 0.55;
        } else {
          accepted = delta.dy <= 0.0 || delta.dx.abs() >= delta.dy.abs() * 0.75;
        }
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
