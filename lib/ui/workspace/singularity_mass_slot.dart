import 'dart:async';

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/singularity_workspace_controller.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Minimalist `◉ N` / `★ M` Singularity Mass Slot embedded natively inside
/// [SkyIslandSoloComposer] (zero second fake composer bar, zero corner FAB).
///
/// - Collapses cleanly to `0px` (`SizedBox.shrink()`) when `collectedCount == 0`,
///   `floatingCount == 0`, and either `onToggleDeckTab == null` or
///   `knowledgeCount == 0`.
/// - **Tap**: opens the unified isomorphic deck on the currently active tab.
/// - **Horizontal flick (`←/→`) on the orb**: smoothly toggles
///   `Black Hole ⇄ KB` with a lightweight [LiquidSpringPhysics] micro-morph
///   rebound and haptic tick, scoped strictly to the orb's hit target so it
///   never conflicts with Android's right-edge system back gesture.
/// - **Upward ratchet pull** (Black Hole mode): ejects 1st card at `6dp`, then
///   `+1` card every `28dp` pulled upward (plus fast upward flick fallback).
/// - **Long-press rapid-fire** (Black Hole mode): pops FILO White-Hole Jets
///   every `260ms` (or triggers Vacuum All when `collectedCount == 0`).
/// - Strictly **zero idle tickers at rest** (`pumpAndSettle` settles cleanly).
final class SingularityMassSlot extends StatefulWidget {
  const SingularityMassSlot({
    super.key,
    required this.surface,
    required this.isDark,
    required this.collectedCount,
    required this.massPulse,
    required this.deckOpen,
    required this.onTap,
    required this.onWhiteHoleJetPop,
    this.floatingCount = 0,
    this.onVacuumAllFloating,
    this.activeDeckTab = SingularityDeckTab.blackHole,
    this.knowledgeCount = 0,
    this.onToggleDeckTab,
  });

  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final int collectedCount;
  final int floatingCount;
  final double massPulse;
  final bool deckOpen;
  final VoidCallback onTap;
  final VoidCallback onWhiteHoleJetPop;
  final VoidCallback? onVacuumAllFloating;
  final SingularityDeckTab activeDeckTab;
  final int knowledgeCount;
  final VoidCallback? onToggleDeckTab;

  @override
  State<SingularityMassSlot> createState() => _SingularityMassSlotState();
}

final class _SingularityMassSlotState extends State<SingularityMassSlot>
    with SingleTickerProviderStateMixin {
  static const double _kFirstPullThresholdPx = 6.0;
  static const double _kNextPullStepPx = 28.0;
  static const double _kHorizontalFlickDistancePx = 18.0;
  static const double _kHorizontalFlickVelocityPxPerSec = 180.0;

  late final AnimationController _morphController;
  Timer? _rapidFireTimer;
  double _upwardDragAccum = 0.0;
  int _upwardDragFiredCount = 0;
  double _horizontalDragAccum = 0.0;
  bool _isPressingMass = false;
  bool _flickTriggeredDuringDrag = false;

  @visibleForTesting
  bool get isMorphTickerActiveForTesting => _morphController.isAnimating;

  @override
  void initState() {
    super.initState();
    _morphController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didUpdateWidget(covariant SingularityMassSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.collectedCount <= 0 ||
        widget.activeDeckTab != SingularityDeckTab.blackHole) {
      _stopRapidFire(notify: false);
    }
    if (oldWidget.activeDeckTab != widget.activeDeckTab &&
        !_flickTriggeredDuringDrag) {
      _kickTabMorphRebound(initialOffset: 5.0, velocity: -40.0);
    }
    _flickTriggeredDuringDrag = false;
  }

  @override
  void dispose() {
    _stopRapidFire(notify: false);
    _morphController.dispose();
    super.dispose();
  }

  void _stopRapidFire({bool notify = true}) {
    _rapidFireTimer?.cancel();
    _rapidFireTimer = null;
    if (notify && _isPressingMass && mounted) {
      setState(() => _isPressingMass = false);
    } else {
      _isPressingMass = false;
    }
  }

  void _kickTabMorphRebound({
    required double initialOffset,
    double velocity = 0.0,
  }) {
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _morphController.stop();
      _morphController.value = 0.0;
      return;
    }
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: initialOffset,
      end: 0.0,
      velocity: velocity.clamp(-600.0, 600.0),
      spring: SkyIslandTokens.springBuoyantSettle,
    );
    unawaited(_morphController.animateWith(sim));
  }

  void _onLongPressStart(LongPressStartDetails details) {
    if (widget.activeDeckTab != SingularityDeckTab.blackHole) return;
    if (widget.collectedCount <= 0) {
      if (widget.floatingCount > 0 && widget.onVacuumAllFloating != null) {
        widget.onVacuumAllFloating!();
      }
      return;
    }
    final hadMultiple = widget.collectedCount > 1;
    setState(() => _isPressingMass = hadMultiple);
    widget.onWhiteHoleJetPop();
    _rapidFireTimer?.cancel();
    _rapidFireTimer = null;
    if (!hadMultiple) return;
    _rapidFireTimer = Timer.periodic(const Duration(milliseconds: 260), (_) {
      if (!mounted || widget.collectedCount <= 0) {
        _stopRapidFire();
        return;
      }
      widget.onWhiteHoleJetPop();
    });
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    _stopRapidFire();
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _upwardDragAccum = 0.0;
    _upwardDragFiredCount = 0;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (widget.activeDeckTab != SingularityDeckTab.blackHole ||
        widget.collectedCount <= 0) {
      return;
    }
    _upwardDragAccum += details.delta.dy;
    final pullPx = -_upwardDragAccum;
    while (widget.collectedCount > 0 &&
        pullPx >=
            _kFirstPullThresholdPx + _upwardDragFiredCount * _kNextPullStepPx) {
      _upwardDragFiredCount++;
      widget.onWhiteHoleJetPop();
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (widget.activeDeckTab == SingularityDeckTab.blackHole &&
        _upwardDragFiredCount == 0 &&
        widget.collectedCount > 0 &&
        details.velocity.pixelsPerSecond.dy < -260.0) {
      widget.onWhiteHoleJetPop();
    }
    _upwardDragAccum = 0.0;
    _upwardDragFiredCount = 0;
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (widget.onToggleDeckTab == null) return;
    _morphController.stop();
    _horizontalDragAccum = 0.0;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (widget.onToggleDeckTab == null) return;
    _horizontalDragAccum += details.delta.dx;
    final rubber =
        LiquidSpringPhysics.rubberBand(
          _horizontalDragAccum.abs(),
          maxPull: 12.0,
          resistance: 18.0,
        ) *
        _horizontalDragAccum.sign;
    _morphController.value = rubber;
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (widget.onToggleDeckTab == null) return;
    final dx = _horizontalDragAccum;
    final velocity = details.primaryVelocity ?? 0.0;
    _horizontalDragAccum = 0.0;

    final shouldToggle =
        dx.abs() >= _kHorizontalFlickDistancePx ||
        velocity.abs() >= _kHorizontalFlickVelocityPxPerSec;
    final currentOffset = _morphController.value;
    if (shouldToggle) {
      _flickTriggeredDuringDrag = true;
      unawaited(HapticFeedback.selectionClick());
      widget.onToggleDeckTab!();
      _kickTabMorphRebound(
        initialOffset: currentOffset.abs() < 1.0
            ? (velocity >= 0 ? 7.0 : -7.0)
            : currentOffset,
        velocity: velocity * 0.25,
      );
      return;
    }

    if (currentOffset.abs() > 0.05) {
      _kickTabMorphRebound(
        initialOffset: currentOffset,
        velocity: velocity * 0.2,
      );
    } else {
      _morphController.value = 0.0;
    }
  }

  void _onHorizontalDragCancel() {
    _horizontalDragAccum = 0.0;
    if (_morphController.value.abs() > 0.05) {
      _kickTabMorphRebound(initialOffset: _morphController.value);
    } else {
      _morphController.value = 0.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.collectedCount;
    final floatingCount = widget.floatingCount;
    final kbCount = widget.knowledgeCount;
    final canToggleKb = widget.onToggleDeckTab != null;
    final isKbMode =
        canToggleKb && widget.activeDeckTab == SingularityDeckTab.knowledge;
    final hasStash = count > 0;
    final visible = hasStash || floatingCount > 0 || (canToggleKb && kbCount > 0);
    final surface = widget.surface;
    final pulseScale = (1.0 + widget.massPulse * 0.24).clamp(0.88, 1.24);
    final active = widget.deckOpen || _isPressingMass;

    final kbGold = widget.isDark
        ? const Color(0xFFE5BE6B)
        : const Color(0xFFB8862B);
    final ringAccent = isKbMode
        ? kbGold
        : (hasStash
              ? surface.accent
              : (floatingCount > 0 ? surface.accentSecondary : surface.accent));
    final holeCore = widget.isDark
        ? const Color(0xFF030305)
        : surface.inkPrimary;
    final semanticsLabel = isKbMode
        ? 'Knowledge Base ($kbCount notes)'
        : (hasStash
              ? 'Singularity workspace stash ($count items)'
              : (floatingCount > 0
                    ? 'Singularity horizon ($floatingCount floating cards)'
                    : 'Black Hole stash (0 items)'));

    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: visible
          ? Padding(
              padding: const EdgeInsets.only(left: 4, right: 2, bottom: 3),
              child: Semantics(
                button: true,
                label: semanticsLabel,
                customSemanticsActions: canToggleKb
                    ? <CustomSemanticsAction, VoidCallback>{
                        CustomSemanticsAction(
                          label: isKbMode
                              ? 'Switch to Black Hole'
                              : 'Switch to Knowledge Base',
                        ): () {
                          unawaited(HapticFeedback.selectionClick());
                          widget.onToggleDeckTab!();
                        },
                      }
                    : null,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-mass-slot'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  onLongPressStart: _onLongPressStart,
                  onLongPressEnd: _onLongPressEnd,
                  onLongPressCancel: _stopRapidFire,
                  onVerticalDragStart: _onVerticalDragStart,
                  onVerticalDragUpdate: _onVerticalDragUpdate,
                  onVerticalDragEnd: _onVerticalDragEnd,
                  onHorizontalDragStart:
                      canToggleKb ? _onHorizontalDragStart : null,
                  onHorizontalDragUpdate:
                      canToggleKb ? _onHorizontalDragUpdate : null,
                  onHorizontalDragEnd:
                      canToggleKb ? _onHorizontalDragEnd : null,
                  onHorizontalDragCancel:
                      canToggleKb ? _onHorizontalDragCancel : null,
                  child: AnimatedBuilder(
                    animation: _morphController,
                    builder: (context, child) {
                      final dx = _morphController.value.clamp(-14.0, 14.0);
                      final stretchT = (dx.abs() / 12.0).clamp(0.0, 1.0);
                      final scaleX = 1.0 + 0.05 * stretchT;
                      final scaleY = 1.0 - 0.03 * stretchT;
                      final baseScale = _isPressingMass
                          ? pulseScale * 1.06
                          : pulseScale;
                      return Transform.translate(
                        offset: Offset(dx, 0.0),
                        child: Transform(
                          alignment: Alignment.center,
                          transform: Matrix4.diagonal3Values(
                            baseScale * scaleX,
                            baseScale * scaleY,
                            1.0,
                          ),
                          child: child,
                        ),
                      );
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOutCubic,
                      height: 38,
                      padding: EdgeInsets.symmetric(
                        horizontal: (isKbMode || hasStash) ? 10 : 9,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? ringAccent.withValues(alpha: 0.20)
                            : (isKbMode
                                  ? kbGold.withValues(
                                      alpha: widget.isDark ? 0.13 : 0.11,
                                    )
                                  : surface.slipSurface),
                        borderRadius: BorderRadius.circular(19),
                        border: Border.all(
                          color: ringAccent.withValues(
                            alpha: active ? 0.85 : (isKbMode ? 0.62 : 0.48),
                          ),
                          width: 1.0,
                        ),
                      ),
                      child: isKbMode
                          ? Row(
                              key: const ValueKey<String>('mass-slot-kb-glyph'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.star_rounded,
                                  size: 14,
                                  color: kbGold,
                                ),
                                const SizedBox(width: 4.5),
                                Text(
                                  '$kbCount',
                                  style: PolyglotTypography.mono(
                                    surface.inkPrimary,
                                    size: 12.0,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            )
                          : Row(
                              key: const ValueKey<String>('mass-slot-bh-glyph'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 12,
                                  height: 12,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: holeCore,
                                    border: Border.all(
                                      color: ringAccent,
                                      width: 1.25,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Container(
                                    width: 3.5,
                                    height: 3.5,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: ringAccent.withValues(alpha: 0.88),
                                    ),
                                  ),
                                ),
                                if (hasStash) ...[
                                  const SizedBox(width: 5.5),
                                  Text(
                                    '$count',
                                    style: PolyglotTypography.mono(
                                      surface.inkPrimary,
                                      size: 12.0,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ] else if (floatingCount > 0) ...[
                                  const SizedBox(width: 4.5),
                                  Icon(
                                    Icons.cyclone_rounded,
                                    size: 12.5,
                                    color: surface.accentSecondary,
                                  ),
                                ] else ...[
                                  const SizedBox(width: 5.5),
                                  Text(
                                    '0',
                                    style: PolyglotTypography.mono(
                                      surface.inkMuted,
                                      size: 12.0,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}
