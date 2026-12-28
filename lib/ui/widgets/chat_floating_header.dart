import 'package:material_ui/material_ui.dart';

import '../sky_islands/sky_island_arc_dial.dart';
import '../sky_islands/sky_island_top_crown.dart';
import 'polyglot_surface_theme.dart';

/// Base height reserved below the status bar for the Sky Islands Adaptive Top
/// Arc header (`TD-005`).
const double kChatFloatingHeaderBaseHeight = kSkyIslandTopCrownBaseHeight;

/// Computes the top scroll clearance needed so the chat timeline flows cleanly
/// below [ChatFloatingHeader] without hiding the topmost message.
double chatFloatingHeaderClearance(
  BuildContext context, {
  required bool isRoomMode,
}) => skyIslandTopCrownClearance(context);

/// Spatial top header for `ChatScreen` delegating to the shared
/// [SkyIslandTopCrown] (`TD-009` / ADR 0014 §2.1).
final class ChatFloatingHeader extends StatelessWidget {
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
    this.externalTugPulseEpoch = 0,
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
  final int externalTugPulseEpoch;

  @override
  Widget build(BuildContext context) {
    return SkyIslandTopCrown(
      dialKey: const ValueKey<String>('chat-top-arc-dial'),
      surface: surface,
      isRoomMode: isRoomMode,
      title: title,
      statusDotColor: statusDotColor,
      statusPulsing: statusPulsing,
      statusAttention: statusAttention,
      onModeChanged: onModeChanged,
      onOpenSettings: onOpenSettings,
      isSettingsOpen: isSettingsOpen,
      badgeText: badgeText,
      settingsPreviewSummary: settingsPreviewSummary,
      onPreviewChanged: onPreviewChanged,
      externalTugPulseEpoch: externalTugPulseEpoch,
    );
  }
}
