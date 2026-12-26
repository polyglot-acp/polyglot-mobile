import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../widgets/polyglot_surface_theme.dart';

/// Minimalist `◉ N` Singularity Mass Slot embedded natively inside
/// [SkyIslandSoloComposer] (zero second fake composer bar, zero corner FAB).
///
/// - Collapses cleanly to `0px` (`SizedBox.shrink()`) when both
///   `collectedCount == 0` and `floatingCount == 0`.
/// - When `collectedCount == 0 && floatingCount > 0`, stays visible as a
///   compact cool-accent `◉` orb so the user can still open the deck (or
///   long-press to vacuum all floating cards back into the Black Hole) without
///   bloating narrow `360dp` composer width.
/// - Respects continuous Room / Studio [PolyglotSurfaceTheme] interpolation.
/// - **Upward ratchet pull**: ejects 1st card at `6dp`, then `+1` card every
///   `28dp` pulled upward (plus fast upward flick fallback).
/// - **Long-press rapid-fire**: pops FILO White-Hole Jets every `260ms`
///   (or triggers one-gesture Vacuum All when `collectedCount == 0`).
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
    this.floatingCount = 0,
    this.onVacuumAllFloating,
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
    final floatingCount = widget.floatingCount;
    final hasStash = count > 0;
    final visible = hasStash || floatingCount > 0;
    final surface = widget.surface;
    final pulseScale = (1.0 + widget.massPulse * 0.24).clamp(0.88, 1.24);
    final active = widget.deckOpen || _isPressingMass;
    final ringAccent = hasStash ? surface.accent : surface.accentSecondary;
    final holeCore = widget.isDark
        ? const Color(0xFF030305)
        : surface.inkPrimary;
    final semanticsLabel = hasStash
        ? 'Singularity workspace stash ($count items)'
        : 'Singularity horizon ($floatingCount floating cards)';

    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: visible
          ? Padding(
              padding: const EdgeInsets.only(left: 4, right: 2, bottom: 3),
              child: Semantics(
                button: true,
                label: semanticsLabel,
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
                      padding: EdgeInsets.symmetric(
                        horizontal: hasStash ? 10 : 9,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? ringAccent.withValues(alpha: 0.20)
                            : surface.slipSurface,
                        borderRadius: BorderRadius.circular(19),
                        border: Border.all(
                          color: ringAccent.withValues(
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
                          ] else ...[
                            const SizedBox(width: 4.5),
                            Icon(
                              Icons.cyclone_rounded,
                              size: 12.5,
                              color: surface.accentSecondary,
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
