import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../widgets/polyglot_surface_theme.dart';

/// Minimalist `◉ N` Singularity Mass Slot embedded natively inside
/// `MorphingBubbleDock` (zero second fake composer bar, zero corner FAB).
///
/// - Collapses cleanly to `0px` (`SizedBox.shrink()`) when `collectedCount == 0`.
/// - Respects continuous Room / Studio [PolyglotSurfaceTheme] interpolation.
/// - **Upward ratchet pull**: ejects 1st card at `6dp`, then `+1` card every
///   `28dp` pulled upward (plus fast upward flick fallback).
/// - **Long-press rapid-fire**: pops FILO White-Hole Jets every `260ms`.
/// - **Tap**: toggles the full-width scrollable `SingularityDeckSheet`.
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
  });

  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final int collectedCount;
  final double massPulse;
  final bool deckOpen;
  final VoidCallback onTap;
  final VoidCallback onWhiteHoleJetPop;

  @override
  State<SingularityMassSlot> createState() => _SingularityMassSlotState();
}

final class _SingularityMassSlotState extends State<SingularityMassSlot> {
  static const double _kFirstPullThresholdPx = 6.0;
  static const double _kNextPullStepPx = 28.0;

  Timer? _rapidFireTimer;
  double _upwardDragAccum = 0.0;
  int _upwardDragFiredCount = 0;
  bool _isPressingMass = false;

  @override
  void didUpdateWidget(covariant SingularityMassSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.collectedCount <= 0) {
      _stopRapidFire(notify: false);
    }
  }

  @override
  void dispose() {
    _stopRapidFire(notify: false);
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

  void _onLongPressStart(LongPressStartDetails details) {
    if (widget.collectedCount <= 0) return;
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
    if (widget.collectedCount <= 0) return;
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
    if (_upwardDragFiredCount == 0 &&
        widget.collectedCount > 0 &&
        details.velocity.pixelsPerSecond.dy < -260.0) {
      widget.onWhiteHoleJetPop();
    }
    _upwardDragAccum = 0.0;
    _upwardDragFiredCount = 0;
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.collectedCount;
    final surface = widget.surface;
    final pulseScale = (1.0 + widget.massPulse * 0.24).clamp(0.88, 1.24);
    final active = widget.deckOpen || _isPressingMass;
    final holeCore = widget.isDark
        ? const Color(0xFF030305)
        : surface.inkPrimary;

    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: count > 0
          ? Padding(
              padding: const EdgeInsets.only(left: 4, right: 2, bottom: 3),
              child: Semantics(
                button: true,
                label: 'Singularity workspace stash ($count items)',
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
                  child: Transform.scale(
                    scale: _isPressingMass ? pulseScale * 1.06 : pulseScale,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      height: 38,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: active
                            ? surface.accent.withValues(alpha: 0.20)
                            : surface.slipSurface,
                        borderRadius: BorderRadius.circular(19),
                        border: Border.all(
                          color: surface.accent.withValues(
                            alpha: active ? 0.85 : 0.48,
                          ),
                          width: 1.0,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: holeCore,
                              border: Border.all(
                                color: surface.accent,
                                width: 1.25,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Container(
                              width: 3.5,
                              height: 3.5,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: surface.accent.withValues(alpha: 0.88),
                              ),
                            ),
                          ),
                          const SizedBox(width: 5.5),
                          Text(
                            '$count',
                            style: PolyglotTypography.mono(
                              surface.inkPrimary,
                              size: 12.0,
                              weight: FontWeight.w600,
                            ),
                          ),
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
