import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'sky_island_arc_dial.dart';
import 'sky_island_tokens.dart';

/// Base vertical height reserved below the status bar for [SkyIslandTopCrown].
const double kSkyIslandTopCrownBaseHeight = 56.0;

/// Computes top scroll clearance keeping content unobstructed below the
/// floating translucent [SkyIslandTopCrown].
double skyIslandTopCrownClearance(BuildContext context) {
  final topInset = MediaQuery.paddingOf(context).top;
  final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
  final extraTextHeight = ((textScale - 1.0).clamp(0.0, 1.5)) * 18.0;
  return topInset + kSkyIslandTopCrownBaseHeight + extraTextHeight + 8.0;
}

/// Shared centered translucent top crown backed by [SkyIslandTopArcDial]
/// (ADR 0014 / Baton 1 & Baton 2).
///
/// Renders the floating top gradient fade scrim, centered translucent
/// [SkyIslandTopArcDial] (`ROOM <-> STUDIO` Stage-1 drag + Settings
/// Constellation Tap / Stage-2 drag), and an optional right live status dot
/// slot that fades cleanly while the arc is active.
final class SkyIslandTopCrown extends StatefulWidget {
  const SkyIslandTopCrown({
    super.key,
    required this.surface,
    required this.isRoomMode,
    required this.title,
    required this.statusDotColor,
    required this.statusPulsing,
    required this.statusAttention,
    required this.onModeChanged,
    required this.onOpenSettings,
    this.isSettingsOpen = false,
    this.badgeText,
    this.settingsPreviewSummary,
    this.onPreviewChanged,
    this.externalTugPulseEpoch = 0,
    this.dialKey = const ValueKey<String>('sky-top-arc-dial'),
  });

  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final String title;
  final Color statusDotColor;
  final bool statusPulsing;
  final bool statusAttention;
  final ValueChanged<SkyIslandMode> onModeChanged;
  final ValueChanged<Offset> onOpenSettings;
  final bool isSettingsOpen;
  final String? badgeText;
  final String? settingsPreviewSummary;
  final ValueChanged<SkyArcLivePreview>? onPreviewChanged;

  /// Optional monotonic pulse counter triggering a brief downward spring dip
  /// and volume-preserving squash-and-stretch on the top crown (e.g., when a
  /// top-anchored curtain actor pulls the mode cord). Idle at rest.
  final int externalTugPulseEpoch;
  final Key dialKey;

  @override
  State<SkyIslandTopCrown> createState() => _SkyIslandTopCrownState();
}

final class _SkyIslandTopCrownState extends State<SkyIslandTopCrown>
    with SingleTickerProviderStateMixin {
  late final AnimationController _tugPulseController;
  bool _arcActive = false;

  @override
  void initState() {
    super.initState();
    _tugPulseController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant SkyIslandTopCrown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.externalTugPulseEpoch != oldWidget.externalTugPulseEpoch &&
        !MediaQuery.disableAnimationsOf(context)) {
      _tugPulseController.stop();
      _tugPulseController.value = 0.0;
      final sim = LiquidSpringPhysics.createReboundSimulation(
        start: 0.0,
        end: 0.0,
        velocity: 5.8,
        spring: SkyIslandTokens.springTautDetent,
        tolerance: SkyIslandTokens.unitTolerance,
      );
      unawaited(_tugPulseController.animateWith(sim));
    }
  }

  @override
  void dispose() {
    _tugPulseController.dispose();
    super.dispose();
  }

  Widget _buildTrailingStatusSlot({required bool disableAnimations}) {
    if (!widget.statusPulsing && !widget.statusAttention) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      width: SkyIslandTokens.crownTrailingDotSlotWidth,
      height: SkyIslandTokens.crownSideSlotExtent,
      child: Center(
        child: StatusDot(
          color: widget.statusDotColor,
          size: 7.0,
          pulsing: widget.statusPulsing && !disableAnimations,
          glow: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final scrimHeight = topInset + SkyIslandTokens.headerStatusBarScrimBleed;
    final midStop = topInset > 0.0
        ? (topInset / scrimHeight).clamp(0.45, 0.80)
        : 0.50;
    final sideOpacity = _arcActive ? 0.0 : 1.0;
    final hasTrailingStatus = widget.statusPulsing || widget.statusAttention;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: scrimHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              key: const ValueKey<String>('sky-top-crown-status-scrim'),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    widget.surface.paperBackground.withValues(
                      alpha: SkyIslandTokens.headerScrimAlphaTop,
                    ),
                    widget.surface.paperBackground.withValues(
                      alpha: SkyIslandTokens.headerScrimAlphaMid,
                    ),
                    widget.surface.paperBackground.withValues(alpha: 0.0),
                  ],
                  stops: <double>[0.0, midStop, 1.0],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            SkyIslandTokens.crownHeaderHorizontalPadding,
            topInset + SkyIslandTokens.spaceXs,
            SkyIslandTokens.crownHeaderHorizontalPadding,
            0,
          ),
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: double.infinity,
                height: SkyIslandTokens.crownSideSlotExtent,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: IgnorePointer(
                    ignoring: _arcActive,
                    child: AnimatedOpacity(
                      opacity: sideOpacity,
                      duration: disableAnimations
                          ? Duration.zero
                          : SkyIslandTokens.chromeMorphDuration,
                      child: _buildTrailingStatusSlot(
                        disableAnimations: disableAnimations,
                      ),
                    ),
                  ),
                ),
              ),
              AnimatedBuilder(
                animation: _tugPulseController,
                child: SkyIslandTopArcDial(
                  key: widget.dialKey,
                  isStudioMode: !widget.isRoomMode,
                  isSettingsOpen: widget.isSettingsOpen,
                  hasTrailingStatus: hasTrailingStatus,
                  title: widget.title,
                  badgeText: widget.badgeText,
                  settingsPreviewSummary: widget.settingsPreviewSummary,
                  onModeChanged: widget.onModeChanged,
                  onOpenSettings: widget.onOpenSettings,
                  onPreviewChanged: (preview) {
                    if (mounted && _arcActive != preview.active) {
                      setState(() => _arcActive = preview.active);
                    }
                    widget.onPreviewChanged?.call(preview);
                  },
                ),
                builder: (context, child) {
                  final pulse = disableAnimations
                      ? 0.0
                      : _tugPulseController.value;
                  final Matrix4 matrix;
                  if (pulse.abs() <= 0.002) {
                    matrix = Matrix4.identity();
                  } else {
                    final dipDy = (pulse * 14.0).clamp(-3.0, 7.5);
                    final squash = LiquidSpringPhysics.squashAndStretch(
                      pulse.abs().clamp(0.0, 1.0),
                      compressFactor: 0.06,
                      expandFactor: 0.04,
                    );
                    matrix = Matrix4.diagonal3Values(
                      squash.scaleX,
                      squash.scaleY,
                      1.0,
                    )..setEntry(1, 3, dipDy);
                  }
                  return Transform(
                    alignment: Alignment.topCenter,
                    transform: matrix,
                    child: child,
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
