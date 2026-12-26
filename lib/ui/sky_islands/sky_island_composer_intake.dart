import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_tokens.dart';

/// Pure squash-and-stretch scale helper for the composer swallow rebound.
@immutable
final class ComposerSwallowScale {
  const ComposerSwallowScale({required this.scaleX, required this.scaleY});

  static const ComposerSwallowScale identity = ComposerSwallowScale(
    scaleX: 1.0,
    scaleY: 1.0,
  );

  final double scaleX;
  final double scaleY;

  /// Evaluates the 3-phase absorb rebound at normalized progress `t in [0, 1]`:
  /// - `0.00 -> 0.32`: crisp absorb squash (`scaleY 1.0 -> 0.94`, `scaleX 1.0 -> 1.02`)
  /// - `0.32 -> 0.72`: buoyant rebound (`scaleY 0.94 -> 1.025`, `scaleX 1.02 -> 0.995`)
  /// - `0.72 -> 1.00`: smooth settle back to `(1.0, 1.0)`.
  static ComposerSwallowScale evaluate(double t) {
    final clamped = t.clamp(0.0, 1.0);
    if (clamped <= 0.0 || clamped >= 1.0) return identity;
    if (clamped <= 0.32) {
      final p = Curves.easeOutQuad.transform(clamped / 0.32);
      return ComposerSwallowScale(
        scaleX: lerpDouble(1.0, SkyIslandTokens.composerSwallowSquashScaleX, p)!,
        scaleY: lerpDouble(1.0, SkyIslandTokens.composerSwallowSquashScaleY, p)!,
      );
    }
    if (clamped <= 0.72) {
      final p = Curves.easeInOutCubic.transform((clamped - 0.32) / 0.40);
      return ComposerSwallowScale(
        scaleX: lerpDouble(
          SkyIslandTokens.composerSwallowSquashScaleX,
          SkyIslandTokens.composerSwallowReboundScaleX,
          p,
        )!,
        scaleY: lerpDouble(
          SkyIslandTokens.composerSwallowSquashScaleY,
          SkyIslandTokens.composerSwallowReboundScaleY,
          p,
        )!,
      );
    }
    final p = Curves.easeOutCubic.transform((clamped - 0.72) / 0.28);
    return ComposerSwallowScale(
      scaleX: lerpDouble(
        SkyIslandTokens.composerSwallowReboundScaleX,
        1.0,
        p,
      )!,
      scaleY: lerpDouble(
        SkyIslandTokens.composerSwallowReboundScaleY,
        1.0,
        p,
      )!,
    );
  }
}

/// Reusable "Open Mouth & Swallow" intake physics wrapper shared by both
/// `SkyIslandSoloComposer` and `HomeOmnibar`.
///
/// - When [isDropTargetArmed] becomes `true`, smoothly dilates upward
///   (`+16dp` top-lip pocket expansion + `scaleX ~1.028, scaleY ~1.06` anchored
///   at `Alignment.bottomCenter`) and paints a warm luminous concave top-arc
///   intake lip glow along the top bevel.
/// - Whenever [swallowPulseEpoch] increments (quote/session-ref drop, newly
///   picked attachment, staged voice clip, or restored draft), plays a single-
///   shot `220ms` swallow squash-and-stretch rebound + top-bevel intake wave +
///   `HapticFeedback.mediumImpact()`.
/// - Strictly zero idle tickers at rest; respects `MediaQuery.disableAnimations`.
final class SkyIslandComposerIntake extends StatefulWidget {
  const SkyIslandComposerIntake({
    super.key,
    required this.isDropTargetArmed,
    required this.swallowPulseEpoch,
    required this.borderRadius,
    required this.accentColor,
    required this.palette,
    required this.builder,
  });

  final bool isDropTargetArmed;
  final int swallowPulseEpoch;
  final BorderRadius borderRadius;
  final Color accentColor;
  final SkyIslandPalette palette;

  /// Builds the enclosed island chrome, supplying:
  /// - [mouthAnimation]: normalized `[0..1]` armed mouth dilation animation
  ///   (for zero-rebuild upward top-lip padding inside the island);
  /// - [intakeForegroundPainter]: zero-rebuild `CustomPainter` painting the
  ///   concave top-arc magnetic lip glow and swallow intake wave inside the
  ///   island's clipped bounds.
  final Widget Function(
    BuildContext context,
    Animation<double> mouthAnimation,
    CustomPainter intakeForegroundPainter,
  )
  builder;

  @override
  State<SkyIslandComposerIntake> createState() => SkyIslandComposerIntakeState();
}

@visibleForTesting
final class SkyIslandComposerIntakeState extends State<SkyIslandComposerIntake>
    with TickerProviderStateMixin {
  late final AnimationController _mouthController;
  late final CurvedAnimation _mouthScaleAnimation;
  late final CurvedAnimation _mouthLipAnimation;
  late final AnimationController _swallowController;
  late final Listenable _combinedAnimation;
  int _swallowTriggerCount = 0;

  @visibleForTesting
  double get mouthOpenProgressForTesting => _mouthController.value;

  @visibleForTesting
  bool get isSwallowAnimatingForTesting => _swallowController.isAnimating;

  @visibleForTesting
  bool get isAnyTickerActiveForTesting =>
      _mouthController.isAnimating || _swallowController.isAnimating;

  @visibleForTesting
  int get swallowTriggerCountForTesting => _swallowTriggerCount;

  @override
  void initState() {
    super.initState();
    _mouthController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.composerMouthDilationDuration,
      reverseDuration: SkyIslandTokens.composerMouthDilationDuration,
      value: widget.isDropTargetArmed ? 1.0 : 0.0,
    );
    _mouthScaleAnimation = CurvedAnimation(
      parent: _mouthController,
      curve: Curves.easeOutBack,
      reverseCurve: Curves.easeOutCubic,
    );
    _mouthLipAnimation = CurvedAnimation(
      parent: _mouthController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeOutCubic,
    );
    _swallowController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.composerSwallowReboundDuration,
      value: 0.0,
    );
    _combinedAnimation = Listenable.merge(<Listenable>[
      _mouthController,
      _swallowController,
    ]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      if (_mouthController.isAnimating) {
        _mouthController.stop();
      }
      _mouthController.value = widget.isDropTargetArmed ? 1.0 : 0.0;
      if (_swallowController.isAnimating) {
        _swallowController.stop();
        _swallowController.value = 0.0;
      }
    }
  }

  @override
  void didUpdateWidget(covariant SkyIslandComposerIntake oldWidget) {
    super.didUpdateWidget(oldWidget);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    if (widget.isDropTargetArmed != oldWidget.isDropTargetArmed) {
      if (disableAnimations) {
        _mouthController.stop();
        _mouthController.value = widget.isDropTargetArmed ? 1.0 : 0.0;
      } else if (widget.isDropTargetArmed) {
        unawaited(_mouthController.forward());
      } else {
        unawaited(_mouthController.reverse());
      }
    }

    if (widget.swallowPulseEpoch != oldWidget.swallowPulseEpoch) {
      triggerSwallow();
    }
  }

  /// Triggers a single-shot swallow absorb rebound (`220ms`) and medium haptic.
  void triggerSwallow() {
    _swallowTriggerCount++;
    unawaited(HapticFeedback.mediumImpact());
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _swallowController.stop();
      _swallowController.value = 0.0;
      return;
    }
    unawaited(
      _swallowController.forward(from: 0.0).whenComplete(() {
        if (mounted && !_swallowController.isAnimating) {
          _swallowController.value = 0.0;
        }
      }),
    );
  }

  @override
  void dispose() {
    _mouthScaleAnimation.dispose();
    _mouthLipAnimation.dispose();
    _mouthController.dispose();
    _swallowController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final intakePainter = _ComposerIntakeLipPainter(
      repaint: _combinedAnimation,
      mouthListenable: _mouthLipAnimation,
      swallowListenable: _swallowController,
      borderRadius: widget.borderRadius,
      accentColor: widget.accentColor,
      palette: widget.palette,
    );
    final islandChild = widget.builder(
      context,
      _mouthLipAnimation,
      intakePainter,
    );

    return AnimatedBuilder(
      animation: _combinedAnimation,
      child: islandChild,
      builder: (context, child) {
        final mouthCurved = disableAnimations
            ? _mouthController.value
            : _mouthScaleAnimation.value;
        final mouthScaleX = lerpDouble(
          1.0,
          SkyIslandTokens.composerMouthDilationScaleX,
          mouthCurved,
        )!;
        final mouthScaleY = lerpDouble(
          1.0,
          SkyIslandTokens.composerMouthDilationScaleY,
          mouthCurved,
        )!;
        final swallowScale = (!disableAnimations && _swallowController.isAnimating)
            ? ComposerSwallowScale.evaluate(_swallowController.value)
            : ComposerSwallowScale.identity;
        final sx = mouthScaleX * swallowScale.scaleX;
        final sy = mouthScaleY * swallowScale.scaleY;

        return Transform(
          key: const ValueKey<String>('composer-intake-scale-transform'),
          alignment: Alignment.bottomCenter,
          transform: Matrix4.diagonal3Values(sx, sy, 1.0),
          child: child,
        );
      },
    );
  }
}

/// Zero-rebuild animated top-lip pocket padding that smoothly opens the
/// composer/omnibar pocket upward by `+16dp` while [mouthAnimation] is armed.
final class SkyIslandComposerMouthLipPadding extends StatelessWidget {
  const SkyIslandComposerMouthLipPadding({
    super.key,
    required this.mouthAnimation,
    required this.child,
  });

  final Animation<double> mouthAnimation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: mouthAnimation,
      child: child,
      builder: (context, inner) {
        final clamped = mouthAnimation.value.clamp(0.0, 1.0);
        final topPad = clamped <= 0.001
            ? 0.0
            : SkyIslandTokens.composerMouthDilationPadTop * clamped;
        return Padding(
          padding: EdgeInsets.only(top: topPad),
          child: inner,
        );
      },
    );
  }
}

/// Zero-rebuild painter for the warm luminous concave top-arc magnetic intake
/// lip glow (while armed) and the sweeping top-bevel swallow wave (on drop).
final class _ComposerIntakeLipPainter extends CustomPainter {
  _ComposerIntakeLipPainter({
    required Listenable repaint,
    required this.mouthListenable,
    required this.swallowListenable,
    required this.borderRadius,
    required this.accentColor,
    required this.palette,
  }) : super(repaint: repaint);

  final Animation<double> mouthListenable;
  final Animation<double> swallowListenable;
  final BorderRadius borderRadius;
  final Color accentColor;
  final SkyIslandPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 8.0 || size.height <= 8.0) return;
    final mouthT = mouthListenable.value.clamp(0.0, 1.0);
    final swallowT = swallowListenable.isAnimating
        ? swallowListenable.value.clamp(0.0, 1.0)
        : 0.0;
    if (mouthT <= 0.005 && swallowT <= 0.005) return;

    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect);
    final warmGlowColor = Color.lerp(
      accentColor,
      palette.roomAccent,
      SkyIslandTokens.composerIntakeWarmBlend,
    )!;
    final crestGlowColor = Color.lerp(
      warmGlowColor,
      palette.crestHighlight,
      palette.isDark
          ? SkyIslandTokens.composerIntakeCrestBlendDark
          : SkyIslandTokens.composerIntakeCrestBlendLight,
    )!;

    canvas.save();
    canvas.clipRRect(rrect);

    if (mouthT > 0.005) {
      final eased = mouthT;
      final pocketDepth =
          (SkyIslandTokens.composerMouthDilationPadTop + SkyIslandTokens.spaceSm) *
          eased;
      final glowRect = Rect.fromLTWH(
        0.0,
        0.0,
        size.width,
        pocketDepth + SkyIslandTokens.spaceMd,
      );
      final alphaScale = palette.isDark
          ? 1.0
          : SkyIslandTokens.composerIntakeLightAlphaScale;

      // Soft warm radial pocket bloom radiating inward from the top mouth lip.
      canvas.drawRect(
        glowRect,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0.0, -1.15),
            radius: 1.15,
            colors: <Color>[
              warmGlowColor.withValues(
                alpha:
                    SkyIslandTokens.composerIntakeBloomAlphaPeak *
                    eased *
                    alphaScale,
              ),
              warmGlowColor.withValues(
                alpha:
                    SkyIslandTokens.composerIntakeBloomAlphaMid *
                    eased *
                    alphaScale,
              ),
              warmGlowColor.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.52, 1.0],
          ).createShader(glowRect),
      );

      // Concave top-arc luminous lip signaling an open magnetic mouth pocket.
      final insetX = (borderRadius.topLeft.x * 0.65).clamp(10.0, 26.0);
      if (size.width > insetX * 2.0 + 12.0) {
        final dipY = 6.5 * eased;
        final arcPath = Path()
          ..moveTo(insetX, 1.2)
          ..quadraticBezierTo(
            size.width * 0.5,
            1.2 + dipY,
            size.width - insetX,
            1.2,
          );
        final arcAlpha =
            SkyIslandTokens.composerIntakeArcAlpha * eased * alphaScale;
        final arcGradient = LinearGradient(
          colors: <Color>[
            crestGlowColor.withValues(alpha: 0.0),
            crestGlowColor.withValues(alpha: arcAlpha),
            crestGlowColor.withValues(alpha: arcAlpha),
            crestGlowColor.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.22, 0.78, 1.0],
        ).createShader(Rect.fromLTWH(insetX, 0.0, size.width - insetX * 2, 12));

        canvas.drawPath(
          arcPath,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4.0
            ..strokeCap = StrokeCap.round
            ..shader = arcGradient
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0),
        );
        canvas.drawPath(
          arcPath,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.45
            ..strokeCap = StrokeCap.round
            ..shader = arcGradient,
        );
      }
    }

    if (swallowT > 0.005 && swallowT < 0.995) {
      final waveEnv = math.sin(math.pi * swallowT).clamp(0.0, 1.0);
      final expand = Curves.easeOutCubic.transform(swallowT);
      final centerX = size.width * 0.5;
      final halfSpan = lerpDouble(size.width * 0.12, size.width * 0.50, expand)!;
      final left = (centerX - halfSpan).clamp(0.0, size.width);
      final right = (centerX + halfSpan).clamp(0.0, size.width);
      final waveRect = Rect.fromLTWH(left, 0.0, math.max(2.0, right - left), 14);
      final alphaScale = palette.isDark
          ? 1.0
          : SkyIslandTokens.composerIntakeWaveLightAlphaScale;

      // Sweeping luminous absorb wave across the top bevel on swallow.
      canvas.drawLine(
        Offset(left, 1.4),
        Offset(right, 1.4),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = lerpDouble(3.4, 1.4, expand)!
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(
            colors: <Color>[
              crestGlowColor.withValues(alpha: 0.0),
              crestGlowColor.withValues(
                alpha:
                    SkyIslandTokens.composerIntakeWaveAlpha *
                    waveEnv *
                    alphaScale,
              ),
              crestGlowColor.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.5, 1.0],
          ).createShader(waveRect),
      );
      canvas.drawRect(
        Rect.fromLTWH(0.0, 0.0, size.width, 18.0),
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0.0, -1.0),
            radius: lerpDouble(0.45, 1.25, expand)!,
            colors: <Color>[
              warmGlowColor.withValues(
                alpha:
                    SkyIslandTokens.composerIntakeWaveBloomAlpha *
                    waveEnv *
                    alphaScale,
              ),
              warmGlowColor.withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromLTWH(0.0, 0.0, size.width, 20.0)),
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ComposerIntakeLipPainter old) =>
      old.borderRadius != borderRadius ||
      old.accentColor != accentColor ||
      old.palette.brightness != palette.brightness;
}
