import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';

/// Compact Sky Islands Altitude-1 buoy (`⚡ N running`) surfacing detached
/// background tasks without cluttering the single-capsule darkroom composer
/// (`TD-002b`).
///
/// - Hidden when [runningCount] is `0` and no one-shot completion pulse is
///   settling.
/// - Emits a single one-shot pulse (zero idle tickers!) when [pulseEpoch]
///   increments after `orchestration.child_completed`.
final class SkyFleetBuoy extends StatefulWidget {
  const SkyFleetBuoy({
    super.key,
    required this.runningCount,
    required this.pulseEpoch,
    required this.isDrawerOpen,
    required this.onTap,
  });

  final int runningCount;
  final int pulseEpoch;
  final bool isDrawerOpen;
  final VoidCallback onTap;

  @override
  State<SkyFleetBuoy> createState() => _SkyFleetBuoyState();
}

final class _SkyFleetBuoyState extends State<SkyFleetBuoy>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  bool _pulsingSettle = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.fissionExpandDuration,
    )..addStatusListener(_onPulseStatus);
  }

  @override
  void didUpdateWidget(covariant SkyFleetBuoy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pulseEpoch > oldWidget.pulseEpoch) {
      final disableAnimations = MediaQuery.disableAnimationsOf(context);
      if (disableAnimations) {
        _pulsingSettle = false;
        _pulseController.value = 0.0;
      } else {
        _pulsingSettle = widget.runningCount == 0;
        unawaited(_pulseController.forward(from: 0.0));
      }
    } else if (widget.runningCount > 0 && _pulsingSettle) {
      _pulsingSettle = false;
    }
  }

  void _onPulseStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (mounted && _pulsingSettle) {
        setState(() => _pulsingSettle = false);
      }
    }
  }

  @override
  void dispose() {
    _pulseController
      ..removeStatusListener(_onPulseStatus)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.runningCount > 0 || _pulsingSettle;
    if (!visible) return const SizedBox.shrink();

    final palette = SkyIslandPalette.of(context);
    final accent = widget.runningCount > 0
        ? palette.studioAccent
        : palette.confirmAccent;
    final label = widget.runningCount > 0
        ? '⚡ ${widget.runningCount} running'
        : '⚡ done';

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.spaceMd,
        0,
        SkyIslandTokens.spaceMd,
        SkyIslandTokens.spaceXs,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: AnimatedBuilder(
          animation: _pulseController,
          builder: (context, child) {
            final t = _pulseController.value;
            final bell = math.sin(t * math.pi).clamp(0.0, 1.0);
            final scale = 1.0 + bell * 0.055;
            final fadeOpacity = _pulsingSettle
                ? (1.0 - t * 0.85).clamp(0.15, 1.0)
                : 1.0;
            return Opacity(
              opacity: fadeOpacity,
              child: Transform.scale(
                scale: scale,
                alignment: AlignmentDirectional.centerStart,
                child: Semantics(
                  button: true,
                  label: widget.runningCount > 0
                      ? '${widget.runningCount} background tasks running, tap to open fleet drawer'
                      : 'Background task completed',
                  child: GestureDetector(
                    key: const ValueKey<String>('sky-fleet-buoy'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.runningCount > 0
                        ? () {
                            unawaited(HapticFeedback.selectionClick());
                            widget.onTap();
                          }
                        : null,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44.0,
                        minHeight: 44.0,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: 1.0,
                        child: SkyIslandSurface(
                          altitude: SkyIslandAltitude.anchoredChrome,
                          radius: 999.0,
                          accentColor: accent,
                          rimStrength: widget.isDrawerOpen || bell > 0.05
                              ? SkyIslandTokens.rimStrengthActive
                              : SkyIslandTokens.rimStrengthResting,
                          skylightTint: SkyIslandTokens.skylightTintDefault,
                          glowStrength:
                              bell * SkyIslandTokens.glowStrengthArmed,
                          padding: const EdgeInsets.symmetric(
                            horizontal: SkyIslandTokens.spaceMd,
                            vertical: SkyIslandTokens.spaceXs,
                          ),
                          showUndersideLip: false,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                label,
                                style: SkyIslandTokens.monoStyle(
                                  accent,
                                  size: SkyIslandTokens.textLabel,
                                  weight: FontWeight.w600,
                                  letterSpacing:
                                      SkyIslandTokens.letterSpacingTight,
                                ),
                              ),
                              if (widget.runningCount > 0) ...[
                                const SizedBox(
                                  width: SkyIslandTokens.spaceXxs,
                                ),
                                Icon(
                                  widget.isDrawerOpen
                                      ? Icons.keyboard_arrow_down_rounded
                                      : Icons.keyboard_arrow_up_rounded,
                                  size: SkyIslandTokens.iconSizeMd,
                                  color: palette.inkMuted,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
