import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_arc_dial.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'polyglot_surface_theme.dart';

/// Base height reserved below the status bar for the Sky Islands Adaptive Top
/// Arc header (`TD-005`).
const double kChatFloatingHeaderBaseHeight = 56.0;

/// Computes the top scroll clearance needed so the chat timeline flows cleanly
/// below [ChatFloatingHeader] without hiding the topmost message.
double chatFloatingHeaderClearance(
  BuildContext context, {
  required bool isRoomMode,
}) {
  final topInset = MediaQuery.paddingOf(context).top;
  final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
  final extraTextHeight = ((textScale - 1.0).clamp(0.0, 1.5)) * 18.0;
  return topInset + kChatFloatingHeaderBaseHeight + extraTextHeight + 8.0;
}

/// Spatial top header for `ChatScreen` built on the `TD-009`
/// [SkyIslandTopArcDial] (ADR 0014 §2.1 / `TD-005` & `TD-006`).
///
/// - Center crown: lone floating [SkyIslandTopArcDial] centered horizontally
///   with zero left visual mass (system / predictive back is handled by
///   `ChatScreen`'s `PopScope`). Tap opens borderless `SETTINGS`, Stage-1 drag
///   toggles `ROOM <-> STUDIO` (the sole cognitive mode switch), and Stage-2
///   drag past `1.85x` resistance opens `SETTINGS`.
/// - Right accessory: subtle live status indicator slot (`44×44`) rendered only
///   when pulsing or needing attention.
final class ChatFloatingHeader extends StatefulWidget {
  const ChatFloatingHeader({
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

  @override
  State<ChatFloatingHeader> createState() => _ChatFloatingHeaderState();
}

final class _ChatFloatingHeaderState extends State<ChatFloatingHeader> {
  bool _arcActive = false;

  Widget _buildTrailingStatusSlot() {
    if (!widget.statusPulsing && !widget.statusAttention) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      width: 44.0,
      height: 44.0,
      child: Center(
        child: StatusDot(
          color: widget.statusDotColor,
          size: 7.0,
          pulsing: widget.statusPulsing,
          glow: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final scrimHeight = topInset + kChatFloatingHeaderBaseHeight + 18.0;
    final sideOpacity = _arcActive ? 0.0 : 1.0;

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
                  stops: const <double>[0.0, 0.56, 1.0],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(12, topInset + 6, 12, 0),
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: double.infinity,
                height: 44.0,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: IgnorePointer(
                    ignoring: _arcActive,
                    child: AnimatedOpacity(
                      opacity: sideOpacity,
                      duration: disableAnimations
                          ? Duration.zero
                          : SkyIslandTokens.chromeMorphDuration,
                      child: _buildTrailingStatusSlot(),
                    ),
                  ),
                ),
              ),
              SkyIslandTopArcDial(
                key: const ValueKey<String>('chat-top-arc-dial'),
                isStudioMode: !widget.isRoomMode,
                isSettingsOpen: widget.isSettingsOpen,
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
