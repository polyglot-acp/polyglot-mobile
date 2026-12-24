import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'floating_island.dart';
import 'liquid_spring_physics.dart';
import 'polyglot_surface_theme.dart';
import 'room_style.dart';

/// Base height reserved below the status bar for the decoupled floating chat
/// header orbs.
const double kChatFloatingHeaderBaseHeight = 66.0;

/// Additional vertical height reserved for the interactive Room Mode curtain
/// thread beneath the floating orbs.
const double kChatFloatingRoomCurtainHeight = 18.0;

/// Computes the top scroll clearance needed so the chat timeline flows cleanly
/// below [ChatFloatingHeader] without hiding the topmost message.
double chatFloatingHeaderClearance(
  BuildContext context, {
  required bool isRoomMode,
}) {
  final topInset = MediaQuery.paddingOf(context).top;
  final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
  final extraTextHeight = ((textScale - 1.0).clamp(0.0, 1.5)) * 22.0;
  return topInset +
      kChatFloatingHeaderBaseHeight +
      (isRoomMode ? kChatFloatingRoomCurtainHeight : 0.0) +
      extraTextHeight +
      8.0;
}

/// Decoupled floating top archipelago header for `ChatScreen` (Wave 3C).
///
/// Dissolves the wall-to-wall `AppBar` slab into independent floating orbs
/// resting over a soft top gradient scrim:
/// - Left cluster: circular `[←]` Back orb + floating `[• Session Title]`
///   Title Island wrapped in [LiquidFloatingPullTrigger] for unclipped
///   semi-fluid `Room <-> Studio` switching.
/// - Right cluster (Studio Mode only via [IslandReveal]): circular orbs for
///   Chain-of-Thought toggle, session resync, and session actions menu.
/// - Room Mode bottom edge: whisper-thin interactive [RoomCurtainThread]
///   preserving one-tap per-session Chain-of-Thought toggling.
final class ChatFloatingHeader extends StatelessWidget {
  const ChatFloatingHeader({
    super.key,
    required this.surface,
    required this.roomStyle,
    required this.isRoomMode,
    required this.title,
    required this.subtitle,
    required this.statusDotColor,
    required this.statusPulsing,
    required this.statusAttention,
    required this.showChainOfThought,
    required this.pullOverlayController,
    required this.stackKey,
    required this.onBack,
    required this.onToggleMode,
    required this.onToggleChainOfThought,
    required this.onResync,
    required this.onOpenSessionActions,
  });

  final PolyglotSurfaceTheme surface;
  final RoomStyle roomStyle;
  final bool isRoomMode;
  final String title;
  final String subtitle;
  final Color statusDotColor;
  final bool statusPulsing;
  final bool statusAttention;
  final bool showChainOfThought;
  final LiquidPullOverlayController pullOverlayController;
  final GlobalKey stackKey;
  final VoidCallback onBack;
  final VoidCallback onToggleMode;
  final VoidCallback onToggleChainOfThought;
  final VoidCallback onResync;
  final VoidCallback onOpenSessionActions;

  Widget _buildOrbButton({
    required Key buttonKey,
    required String label,
    required IconData icon,
    required Color iconColor,
    required VoidCallback onTap,
    bool? toggled,
    Color? backgroundColor,
    Color? borderColor,
  }) {
    return Semantics(
      button: true,
      toggled: toggled,
      label: label,
      child: Tooltip(
        message: label,
        child: FloatingIsland(
          borderRadius: BorderRadius.circular(999),
          padding: EdgeInsets.zero,
          elevation: 8.0,
          backgroundColor: backgroundColor ?? surface.cardSurface,
          borderColor: borderColor ?? surface.hairlineBorder,
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              key: buttonKey,
              customBorder: const CircleBorder(),
              onTap: () {
                unawaited(HapticFeedback.selectionClick());
                onTap();
              },
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(icon, size: 19.5, color: iconColor),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final topInset = MediaQuery.paddingOf(context).top;
    final scrimHeight =
        topInset +
        kChatFloatingHeaderBaseHeight +
        (isRoomMode ? kChatFloatingRoomCurtainHeight : 0.0) +
        20.0;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Soft top gradient scrim letting messages flow smoothly underneath.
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
                    surface.paperBackground.withValues(alpha: 0.96),
                    surface.paperBackground.withValues(alpha: 0.82),
                    surface.paperBackground.withValues(alpha: 0.0),
                  ],
                  stops: const <double>[0.0, 0.64, 1.0],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(12, topInset + 8, 12, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _buildOrbButton(
                    buttonKey: const ValueKey<String>('chat-back-button'),
                    label: 'Back',
                    icon: Icons.arrow_back_rounded,
                    iconColor: surface.inkPrimary,
                    onTap: onBack,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: LiquidFloatingPullTrigger(
                        key: const ValueKey<String>(
                          'chat-ui-mode-pull-switch',
                        ),
                        overlayController: pullOverlayController,
                        stackKey: stackKey,
                        isRoomMode: isRoomMode,
                        onToggleMode: onToggleMode,
                        child: Semantics(
                          header: true,
                          label: isRoomMode ? title : '$title, $subtitle',
                          hint: isRoomMode
                              ? 'Pull down to switch to Studio mode'
                              : 'Pull down to switch to Room mode',
                          child: FloatingIsland(
                            key: const ValueKey<String>('chat-title-island'),
                            borderRadius: BorderRadius.circular(999),
                            padding: EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: isRoomMode ? 11 : 7,
                            ),
                            elevation: 8.0,
                            backgroundColor: surface.cardSurface,
                            borderColor: surface.hairlineBorder,
                            child: isRoomMode
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      StatusDot(
                                        color: statusDotColor,
                                        size: 6,
                                        pulsing: statusPulsing,
                                        glow: statusPulsing,
                                      ),
                                      const SizedBox(width: 9),
                                      Flexible(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: PolyglotTypography.uiLabel(
                                            surface.inkPrimary,
                                            size: 15,
                                            weight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: PolyglotTypography.uiLabel(
                                          surface.inkPrimary,
                                          size: 14.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Semantics(
                                        liveRegion: true,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            StatusDot(
                                              color: statusDotColor,
                                              size: 5.5,
                                              pulsing: statusPulsing,
                                              glow: statusPulsing,
                                            ),
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: Text(
                                                subtitle,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style:
                                                    PolyglotTypography.monoBadge(
                                                      statusAttention
                                                          ? statusDotColor
                                                          : surface.inkMuted,
                                                      size: 10.2,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    key: const ValueKey<String>('chat-header-studio-orbs'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(width: 8),
                      _buildOrbButton(
                        buttonKey: const ValueKey<String>('chat-toggle-cot'),
                        label: showChainOfThought
                            ? 'Hide chain of thought'
                            : 'Show chain of thought',
                        toggled: showChainOfThought,
                        icon: Icons.psychology_outlined,
                        iconColor: showChainOfThought
                            ? colors.accentPrimary
                            : surface.inkMuted,
                        backgroundColor: showChainOfThought
                            ? Color.alphaBlend(
                                colors.accentPrimary.withValues(alpha: 0.14),
                                surface.cardSurface,
                              )
                            : surface.cardSurface,
                        borderColor: showChainOfThought
                            ? colors.accentPrimary.withValues(alpha: 0.45)
                            : surface.hairlineBorder,
                        onTap: onToggleChainOfThought,
                      ),
                      const SizedBox(width: 6),
                      _buildOrbButton(
                        buttonKey: const ValueKey<String>('chat-resync-button'),
                        label: 'Resync session',
                        icon: Icons.sync_rounded,
                        iconColor: surface.inkSecondary,
                        onTap: onResync,
                      ),
                      const SizedBox(width: 6),
                      _buildOrbButton(
                        buttonKey: const ValueKey<String>(
                          'chat-session-actions-btn',
                        ),
                        label: 'Session actions',
                        icon: Icons.more_vert_rounded,
                        iconColor: surface.inkSecondary,
                        onTap: onOpenSessionActions,
                      ),
                    ],
                  ).withIslandReveal(
                    visible: !isRoomMode,
                    slideOffset: const Offset(0.14, 0),
                    alignment: AlignmentDirectional.centerEnd,
                  ),
                ],
              ),
              if (isRoomMode)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: RoomCurtainThread(
                    key: const ValueKey<String>('room-curtain-thread'),
                    roomStyle: roomStyle,
                    showChainOfThought: showChainOfThought,
                    onToggle: onToggleChainOfThought,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
