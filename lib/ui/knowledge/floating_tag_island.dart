import 'dart:async';

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';

/// Reserved vertical clearance added to Home feeds whenever a
/// [FloatingTagIsland] is docked on the gravity rail so list text is never
/// occluded.
const double kFloatingTagIslandRailHeight = 46.0;

/// Descriptor for one active canonical tag rendered inside a
/// [FloatingTagIsland].
@immutable
final class FloatingTagChipItem {
  const FloatingTagChipItem({
    required this.id,
    required this.label,
  });

  final String id;
  final String label;
}

/// Spatial boolean AND filter capsule docked along an unobtrusive gravity rail
/// on Home (`Sessions ⇄ Knowledge`).
///
/// - **Magnetic Fusion (`LiquidSpringPhysics`)**: appending an additional tag
///   pulses a damped spring contraction + inbound glide, fusing multiple tags
///   into a single compound `AND` (`∩`) capsule.
/// - **Split**: tapping any individual tag pill (or its `×` glyph) splits and
///   removes that single tag cleanly.
/// - **Fling-to-Dismiss**: dragging or flinging the island off-edge
///   (left, right, or upward beyond velocity/displacement thresholds) dismisses
///   the entire tag filter with haptic feedback.
/// - **Zero idle tickers**: all spring animations stop completely at rest so
///   `pumpAndSettle` settles cleanly.
final class FloatingTagIsland extends StatefulWidget {
  const FloatingTagIsland({
    super.key,
    required this.tags,
    required this.isRoomMode,
    required this.onRemoveTag,
    required this.onDismissAll,
  });

  final List<FloatingTagChipItem> tags;
  final bool isRoomMode;
  final ValueChanged<String> onRemoveTag;
  final VoidCallback onDismissAll;

  @override
  State<FloatingTagIsland> createState() => FloatingTagIslandState();
}

@visibleForTesting
final class FloatingTagIslandState extends State<FloatingTagIsland>
    with TickerProviderStateMixin {
  static const double _kDismissHorizontalDistancePx = 76.0;
  static const double _kDismissUpwardDistancePx = 42.0;
  static const double _kDismissHorizontalVelocity = 360.0;
  static const double _kDismissUpwardVelocity = -300.0;

  late final AnimationController _fusionController;
  late final AnimationController _dragReboundController;

  Offset _dragOffset = Offset.zero;
  Offset _reboundFrom = Offset.zero;
  Offset _dismissFrom = Offset.zero;
  Offset _dismissTo = Offset.zero;
  bool _isDragging = false;
  bool _dismissing = false;
  int _dragSeq = 0;
  int _fusionSeq = 0;
  String? _newlyFusedTagId;

  @visibleForTesting
  bool get isTickerActiveForTesting =>
      _fusionController.isAnimating || _dragReboundController.isAnimating;

  @override
  void initState() {
    super.initState();
    _fusionController = AnimationController.unbounded(vsync: this, value: 0.0);
    _dragReboundController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    if (widget.tags.isNotEmpty) {
      _newlyFusedTagId = widget.tags.last.id;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _fusionController
        ..stop()
        ..value = 0.0;
      _dragReboundController
        ..stop()
        ..value = 0.0;
      _dragOffset = Offset.zero;
      _reboundFrom = Offset.zero;
    }
  }

  @override
  void didUpdateWidget(covariant FloatingTagIsland oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldIds = oldWidget.tags.map((t) => t.id).toSet();
    String? addedId;
    for (final tag in widget.tags) {
      if (!oldIds.contains(tag.id)) {
        addedId = tag.id;
      }
    }
    if (addedId != null) {
      _newlyFusedTagId = addedId;
      _triggerMagneticFusionPulse();
    } else if (widget.tags.length < oldWidget.tags.length) {
      _newlyFusedTagId = null;
      _triggerMagneticFusionPulse(velocity: -1.6);
    }
  }

  @override
  void dispose() {
    _fusionController.dispose();
    _dragReboundController.dispose();
    super.dispose();
  }

  void _triggerMagneticFusionPulse({double velocity = -2.6}) {
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _fusionController.value = 0.0;
      return;
    }
    final seq = ++_fusionSeq;
    _fusionController
      ..stop()
      ..value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: velocity,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _fusionController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _fusionSeq) return;
        _fusionController.value = 0.0;
        _newlyFusedTagId = null;
      }),
    );
  }

  void _onPanStart(DragStartDetails details) {
    if (_dismissing) return;
    _dragSeq++;
    if (_dragReboundController.isAnimating) {
      _dragReboundController.stop();
      _dragReboundController.value = 0.0;
    }
    setState(() {
      _isDragging = true;
    });
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_dismissing) return;
    setState(() {
      // Allow free horizontal + upward glide; gently resist downward pulls
      // so the island feels magnetized to the upper rail.
      final nextDx = (_dragOffset.dx + details.delta.dx).clamp(-220.0, 220.0);
      final rawDy = _dragOffset.dy + details.delta.dy;
      final nextDy = rawDy > 0.0
          ? LiquidSpringPhysics.rubberBand(
              rawDy,
              maxPull: 22.0,
              resistance: 36.0,
            )
          : rawDy.clamp(-140.0, 0.0);
      _dragOffset = Offset(nextDx, nextDy);
    });
  }

  void _onPanEnd(DragEndDetails details) {
    if (_dismissing) return;
    final velocity = details.velocity.pixelsPerSecond;
    final flingHorizontal =
        velocity.dx.abs() >= _kDismissHorizontalVelocity ||
        _dragOffset.dx.abs() >= _kDismissHorizontalDistancePx;
    final flingUpward =
        velocity.dy <= _kDismissUpwardVelocity ||
        _dragOffset.dy <= -_kDismissUpwardDistancePx;

    if (flingHorizontal || flingUpward) {
      _commitFlingDismiss(
        flingHorizontal: flingHorizontal,
        velocity: velocity,
      );
      return;
    }
    _reboundToDock();
  }

  void _onPanCancel() {
    if (_dismissing) return;
    _reboundToDock();
  }

  void _commitFlingDismiss({
    required bool flingHorizontal,
    required Offset velocity,
  }) {
    unawaited(HapticFeedback.mediumImpact());
    if (MediaQuery.disableAnimationsOf(context)) {
      _isDragging = false;
      _dragOffset = Offset.zero;
      widget.onDismissAll();
      return;
    }

    final exitX = flingHorizontal
        ? ((velocity.dx.abs() > 40 ? velocity.dx.sign : _dragOffset.dx.sign) *
              240.0)
        : _dragOffset.dx * 1.4;
    final exitY = flingHorizontal ? _dragOffset.dy - 12.0 : -110.0;

    final seq = ++_dragSeq;
    _dismissFrom = _dragOffset;
    _dismissTo = Offset(exitX, exitY);
    setState(() {
      _isDragging = false;
      _dismissing = true;
    });
    _dragReboundController
      ..stop()
      ..value = 0.0;
    unawaited(
      _dragReboundController
          .animateTo(
            1.0,
            duration: const Duration(milliseconds: 145),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
            if (!mounted || seq != _dragSeq) return;
            _dragReboundController.value = 0.0;
            _dragOffset = Offset.zero;
            _dismissing = false;
            widget.onDismissAll();
          }),
    );
  }

  void _reboundToDock() {
    final start = _dragOffset;
    setState(() => _isDragging = false);
    if (start.distance <= 0.5 || MediaQuery.disableAnimationsOf(context)) {
      if (_dragOffset != Offset.zero) {
        setState(() => _dragOffset = Offset.zero);
      }
      return;
    }
    final seq = ++_dragSeq;
    _reboundFrom = start;
    _dragOffset = Offset.zero;
    _dragReboundController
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
      _dragReboundController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _dragSeq) return;
        _dragReboundController.value = 0.0;
        _reboundFrom = Offset.zero;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tags.isEmpty) return const SizedBox.shrink();

    final palette = SkyIslandPalette.of(context);
    final accent = widget.isRoomMode
        ? palette.roomAccent
        : palette.studioAccent;
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final maxIslandWidth = (viewportWidth - 32.0).clamp(160.0, 380.0);
    final isCompound = widget.tags.length > 1;
    final semanticTags = widget.tags.map((t) => '#${t.label}').join(' and ');

    return Semantics(
      container: true,
      label: 'Active tag filter: $semanticTags',
      hint: 'Tap a tag to remove it, or fling to clear all tag filters',
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        const CustomSemanticsAction(label: 'Clear all tag filters'):
            widget.onDismissAll,
      },
      child: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[
          _fusionController,
          _dragReboundController,
        ]),
        builder: (context, _) {
          final fusionT = _fusionController.value.clamp(-0.2, 1.25);
          final fusionProgress = fusionT.clamp(0.0, 1.0);
          final squash = LiquidSpringPhysics.squashAndStretch(
            fusionProgress,
            compressFactor: 0.06,
            expandFactor: 0.05,
          );

          final Offset liveOffset;
          var dismissOpacity = 1.0;
          if (_dismissing) {
            final t = _dragReboundController.value.clamp(0.0, 1.0);
            liveOffset = Offset.lerp(_dismissFrom, _dismissTo, t)!;
            dismissOpacity = (1.0 - t).clamp(0.0, 1.0);
          } else if (_isDragging) {
            liveOffset = _dragOffset;
            final horizProgress =
                (_dragOffset.dx.abs() / _kDismissHorizontalDistancePx)
                    .clamp(0.0, 1.0);
            final upProgress =
                ((-_dragOffset.dy) / _kDismissUpwardDistancePx)
                    .clamp(0.0, 1.0);
            final dismissRatio = horizProgress > upProgress
                ? horizProgress
                : upProgress;
            dismissOpacity = (1.0 - 0.35 * dismissRatio).clamp(0.55, 1.0);
          } else {
            final reboundT = _dragReboundController.value;
            liveOffset = _reboundFrom * reboundT;
          }

          final bankAngle = (liveOffset.dx / 420.0).clamp(-0.14, 0.14);
          final armedDismiss =
              _isDragging &&
              (_dragOffset.dx.abs() >= _kDismissHorizontalDistancePx ||
                  _dragOffset.dy <= -_kDismissUpwardDistancePx);
          final effectiveAccent = armedDismiss ? palette.dangerAccent : accent;

          final transform = Matrix4.identity()
            ..translateByDouble(liveOffset.dx, liveOffset.dy, 0.0, 1.0)
            ..rotateZ(bankAngle)
            ..scaleByDouble(squash.scaleX, squash.scaleY, 1.0, 1.0);

          return Opacity(
            opacity: dismissOpacity,
            child: Transform(
              alignment: Alignment.center,
              transform: transform,
              child: GestureDetector(
                key: const ValueKey<String>('floating-tag-island'),
                behavior: HitTestBehavior.opaque,
                onPanStart: _onPanStart,
                onPanUpdate: _onPanUpdate,
                onPanEnd: _onPanEnd,
                onPanCancel: _onPanCancel,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: maxIslandWidth,
                    minHeight: 34.0,
                  ),
                  child: SkyIslandSurface(
                    key: ValueKey<String>(
                      isCompound
                          ? 'floating-tag-island-compound'
                          : 'floating-tag-island-single',
                    ),
                    altitude: SkyIslandAltitude.ephemeralFocus,
                    radius: 999.0,
                    baseColor: palette.frostedIslandBase(
                      isRoomMode: widget.isRoomMode,
                    ),
                    accentColor: effectiveAccent,
                    rimStrength: (fusionProgress > 0.1 || _isDragging)
                        ? SkyIslandTokens.rimStrengthArmed
                        : SkyIslandTokens.rimStrengthHero,
                    rimWidth: isCompound
                        ? SkyIslandTokens.rimWidthActive
                        : SkyIslandTokens.rimWidthDefault,
                    skylightTint: SkyIslandTokens.skylightTintHero,
                    glowStrength: fusionProgress > 0.1
                        ? fusionProgress * SkyIslandTokens.glowStrengthSubtle
                        : SkyIslandTokens.glowStrengthOff,
                    opacity: SkyIslandTokens.translucentChromeOpacity(
                      palette.brightness,
                      active: true,
                    ),
                    frostedBlurSigma: SkyIslandTokens.frostedBlurSigmaChrome,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10.0,
                      vertical: 5.0,
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < widget.tags.length; i++) ...[
                            if (i > 0)
                              Padding(
                                key: ValueKey<String>(
                                  'floating-tag-intersection-$i',
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.0,
                                ),
                                child: Text(
                                  '∩',
                                  style: SkyIslandTokens.monoStyle(
                                    effectiveAccent.withValues(alpha: 0.78),
                                    size: 11.0,
                                    weight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            _buildTagMember(
                              tag: widget.tags[i],
                              isNewlyFused:
                                  widget.tags[i].id == _newlyFusedTagId,
                              fusionProgress: fusionProgress,
                              palette: palette,
                              accent: effectiveAccent,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTagMember({
    required FloatingTagChipItem tag,
    required bool isNewlyFused,
    required double fusionProgress,
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    final slideX = isNewlyFused ? 14.0 * fusionProgress : 0.0;
    return Transform.translate(
      offset: Offset(slideX, 0.0),
      child: Semantics(
        button: true,
        label: 'Remove #${tag.label} filter',
        child: GestureDetector(
          key: ValueKey<String>('floating-tag-pill-${tag.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            unawaited(HapticFeedback.selectionClick());
            widget.onRemoveTag(tag.id);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2.0, vertical: 2.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '#${tag.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    palette.inkPrimary,
                    size: SkyIslandTokens.textCaption,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 4.0),
                Icon(
                  Icons.close_rounded,
                  key: ValueKey<String>('floating-tag-remove-${tag.id}'),
                  size: 12.0,
                  color: accent.withValues(alpha: 0.85),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
