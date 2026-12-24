import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'liquid_spring_physics.dart';
import 'polyglot_surface_theme.dart';

/// Core floating-surface container primitive for Polyglot Mobile's Archipelago
/// design language (Wave 3B).
///
/// Built strictly via flat functional composition (zero inheritance hierarchy,
/// zero internal gesture handlers):
/// - Matte darkroom/frosted surface driven by [PolyglotSurfaceTheme]
/// - Crisp `1px` perimeter hairline and subtle top-edge light catch rim
/// - Soft ambient elevation shadow
/// - Optional `3px` left-edge prism/accent spine bar for focal Hero islands
/// - Smooth in-place [AnimatedContainer] interpolation honoring
///   [MediaQuery.disableAnimationsOf]
final class FloatingIsland extends StatelessWidget {
  const FloatingIsland({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    this.margin,
    this.borderRadius,
    this.backgroundColor,
    this.borderColor,
    this.topEdgeHighlightColor,
    this.elevation = 8.0,
    this.duration = const Duration(milliseconds: 260),
    this.curve = Curves.easeOutCubic,
    this.width,
    this.height,
    this.constraints,
    this.alignment,
    this.clipBehavior = Clip.antiAlias,
    this.accentSpineColors,
    this.accentSpineWidth = 3.0,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final BorderRadius? borderRadius;
  final Color? backgroundColor;
  final Color? borderColor;
  final Color? topEdgeHighlightColor;
  final double elevation;
  final Duration duration;
  final Curve curve;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final Clip clipBehavior;

  /// Optional gradient or solid stops painted as a delicate left-edge vertical
  /// spine inside the island (used exclusively for Tier 2 focal Hero islands).
  final List<Color>? accentSpineColors;
  final double accentSpineWidth;

  @override
  Widget build(BuildContext context) {
    final surface = context.maybeSurfaceTheme;
    final colors = context.colors;
    final isDark = context.isDark;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final resolvedRadius = borderRadius ?? BorderRadius.circular(18);
    final resolvedBg =
        backgroundColor ?? surface?.cardSurface ?? colors.bgElevated;
    final resolvedBorder =
        borderColor ?? surface?.hairlineBorder ?? colors.borderSubtle;
    final resolvedTopHighlight =
        topEdgeHighlightColor ??
        (isDark
            ? Colors.white.withValues(alpha: 0.085)
            : Colors.white.withValues(alpha: 0.65));
    final shadows = elevation <= 0
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.34 : 0.09),
              blurRadius: elevation * 2.1,
              spreadRadius: isDark ? -2.0 : -1.0,
              offset: Offset(0, elevation * 0.45),
            ),
            if (isDark)
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.20),
                blurRadius: elevation * 0.75,
                offset: const Offset(0, 1.5),
              ),
          ];

    final effectiveDuration = disableAnimations ? Duration.zero : duration;
    final spineColors = accentSpineColors;
    final hasSpine = spineColors != null && spineColors.isNotEmpty;

    Widget inner = child;
    if (padding != null) {
      inner = Padding(padding: padding!, child: inner);
    }

    return AnimatedContainer(
      duration: effectiveDuration,
      curve: curve,
      width: width,
      height: height,
      margin: margin,
      constraints: constraints,
      alignment: alignment,
      clipBehavior: clipBehavior,
      decoration: BoxDecoration(
        color: resolvedBg,
        borderRadius: resolvedRadius,
        border: Border.all(color: resolvedBorder, width: 1.0),
        boxShadow: shadows,
      ),
      child: CustomPaint(
        foregroundPainter: _FloatingIslandEdgePainter(
          borderRadius: resolvedRadius,
          topHighlightColor: resolvedTopHighlight,
          spineColors: hasSpine ? spineColors : null,
          spineWidth: accentSpineWidth,
        ),
        child: inner,
      ),
    );
  }
}

final class _FloatingIslandEdgePainter extends CustomPainter {
  const _FloatingIslandEdgePainter({
    required this.borderRadius,
    required this.topHighlightColor,
    this.spineColors,
    this.spineWidth = 3.0,
  });

  final BorderRadius borderRadius;
  final Color topHighlightColor;
  final List<Color>? spineColors;
  final double spineWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Subtle inset top-edge light catch tracing the upper rim of the island.
    if (topHighlightColor.a > 0) {
      final inset = 0.75;
      final leftRadius = borderRadius.topLeft.x.clamp(0.0, size.width * 0.45);
      final rightRadius = borderRadius.topRight.x.clamp(0.0, size.width * 0.45);
      final startX = leftRadius > 4.0 ? leftRadius * 0.55 : 4.0;
      final endX = size.width - (rightRadius > 4.0 ? rightRadius * 0.55 : 4.0);
      if (endX > startX) {
        final highlightPaint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: <Color>[
              topHighlightColor.withValues(alpha: 0.0),
              topHighlightColor,
              topHighlightColor,
              topHighlightColor.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.16, 0.84, 1.0],
          ).createShader(Rect.fromLTWH(startX, 0, endX - startX, 2))
          ..strokeWidth = 0.9
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true;
        canvas.drawLine(
          Offset(startX, inset),
          Offset(endX, inset),
          highlightPaint,
        );
      }
    }

    // Optional 3px vertical left-edge prism/accent spine bar.
    final colors = spineColors;
    if (colors != null && colors.isNotEmpty && spineWidth > 0) {
      final verticalInset = (size.height * 0.14).clamp(8.0, 16.0);
      final top = verticalInset;
      final bottom = size.height - verticalInset;
      if (bottom > top + 4.0) {
        final rect = Rect.fromLTWH(0.0, top, spineWidth, bottom - top);
        final rrect = RRect.fromRectAndCorners(
          rect,
          topRight: Radius.circular(spineWidth),
          bottomRight: Radius.circular(spineWidth),
        );
        final paint = Paint()..isAntiAlias = true;
        if (colors.length == 1) {
          paint.color = colors.first;
        } else {
          paint.shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: colors,
          ).createShader(rect);
        }
        canvas.drawRRect(rrect, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FloatingIslandEdgePainter oldDelegate) {
    if (oldDelegate.borderRadius != borderRadius ||
        oldDelegate.topHighlightColor != topHighlightColor ||
        oldDelegate.spineWidth != spineWidth) {
      return true;
    }
    final a = oldDelegate.spineColors;
    final b = spineColors;
    if (identical(a, b)) return false;
    if (a == null || b == null || a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return true;
    }
    return false;
  }
}

/// Orthogonal system-driven entrance/exit modifier for conditional floating
/// chrome (such as Studio-only Search and Filter Chip islands).
///
/// Smoothly expands/collapses height, opacity, and subtle vertical slide
/// without scroll jumps, while respecting [MediaQuery.disableAnimationsOf] and
/// suppressing hit-testing and screen-reader focus when hidden.
final class IslandReveal extends StatefulWidget {
  const IslandReveal({
    super.key,
    required this.visible,
    required this.child,
    this.duration = const Duration(milliseconds: 260),
    this.staggerOrder = 0,
    this.slideOffset = const Offset(0, -0.14),
    this.alignment = Alignment.topCenter,
    this.curve = Curves.easeOutCubic,
  });

  final bool visible;
  final Widget child;
  final Duration duration;

  /// Non-negative stagger step (`0`, `1`, `2`, ...) slightly lengthening the
  /// reveal curve so stacked floating islands cascade cleanly into place
  /// without spawning extra timers.
  final int staggerOrder;
  final Offset slideOffset;
  final AlignmentGeometry alignment;
  final Curve curve;

  @override
  State<IslandReveal> createState() => _IslandRevealState();
}

final class _IslandRevealState extends State<IslandReveal> {
  bool _animating = false;

  @override
  void didUpdateWidget(covariant IslandReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _animating = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      return widget.visible ? widget.child : const SizedBox.shrink();
    }

    final extraMs = (widget.staggerOrder.clamp(0, 6)) * 45;
    final effectiveDuration = widget.duration + Duration(milliseconds: extraMs);
    final shouldClip = _animating || !widget.visible;

    return AnimatedSize(
      duration: effectiveDuration,
      reverseDuration: widget.duration,
      curve: widget.curve,
      alignment: widget.alignment,
      clipBehavior: shouldClip ? Clip.hardEdge : Clip.none,
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: ExcludeSemantics(
          excluding: !widget.visible,
          child: AnimatedOpacity(
            duration: effectiveDuration,
            curve: widget.curve,
            opacity: widget.visible ? 1.0 : 0.0,
            onEnd: () {
              if (mounted && _animating) {
                setState(() => _animating = false);
              }
            },
            child: AnimatedSlide(
              duration: effectiveDuration,
              curve: widget.curve,
              offset: widget.visible ? Offset.zero : widget.slideOffset,
              child: widget.visible ? widget.child : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dart 3 fluent functional composition modifiers for Archipelago UI surfaces.
extension FloatingIslandWidgetModifiers on Widget {
  /// Wraps this widget inside a matte [FloatingIsland] surface container.
  Widget asFloatingIsland({
    Key? key,
    EdgeInsetsGeometry? padding = const EdgeInsets.symmetric(
      horizontal: 14,
      vertical: 10,
    ),
    EdgeInsetsGeometry? margin,
    BorderRadius? borderRadius,
    Color? backgroundColor,
    Color? borderColor,
    Color? topEdgeHighlightColor,
    double elevation = 8.0,
    Duration duration = const Duration(milliseconds: 260),
    Curve curve = Curves.easeOutCubic,
    double? width,
    double? height,
    BoxConstraints? constraints,
    AlignmentGeometry? alignment,
    Clip clipBehavior = Clip.antiAlias,
    List<Color>? accentSpineColors,
    double accentSpineWidth = 3.0,
  }) => FloatingIsland(
    key: key,
    padding: padding,
    margin: margin,
    borderRadius: borderRadius,
    backgroundColor: backgroundColor,
    borderColor: borderColor,
    topEdgeHighlightColor: topEdgeHighlightColor,
    elevation: elevation,
    duration: duration,
    curve: curve,
    width: width,
    height: height,
    constraints: constraints,
    alignment: alignment,
    clipBehavior: clipBehavior,
    accentSpineColors: accentSpineColors,
    accentSpineWidth: accentSpineWidth,
    child: this,
  );

  /// Wraps this widget in an orthogonal [IslandReveal] entrance/exit modifier.
  Widget withIslandReveal({
    Key? key,
    required bool visible,
    Duration duration = const Duration(milliseconds: 260),
    int staggerOrder = 0,
    Offset slideOffset = const Offset(0, -0.14),
    AlignmentGeometry alignment = Alignment.topCenter,
    Curve curve = Curves.easeOutCubic,
  }) => IslandReveal(
    key: key,
    visible: visible,
    duration: duration,
    staggerOrder: staggerOrder,
    slideOffset: slideOffset,
    alignment: alignment,
    curve: curve,
    child: this,
  );

  /// Wraps this widget with Wave 3A's elastic downward tug gesture
  /// ([LiquidBubbleTugWrapper]) to toggle global `uiMode`.
  Widget withLiquidTug({
    Key? key,
    required VoidCallback onToggleMode,
    bool enabled = true,
    bool Function()? canStartDrag,
    double threshold = LiquidSpringPhysics.defaultTugThreshold,
    double maxPull = 48.0,
    double resistance = 42.0,
  }) => LiquidBubbleTugWrapper(
    key: key,
    onToggleMode: onToggleMode,
    enabled: enabled,
    canStartDrag: canStartDrag,
    threshold: threshold,
    maxPull: maxPull,
    resistance: resistance,
    child: this,
  );
}
