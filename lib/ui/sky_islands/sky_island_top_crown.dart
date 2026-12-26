import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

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
  final Key dialKey;

  @override
  State<SkyIslandTopCrown> createState() => _SkyIslandTopCrownState();
}

final class _SkyIslandTopCrownState extends State<SkyIslandTopCrown> {
  bool _arcActive = false;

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
              SkyIslandTopArcDial(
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
            ],
          ),
        ),
      ],
    );
  }
}
