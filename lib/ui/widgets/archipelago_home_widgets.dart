import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../project_folder_groups.dart';
import 'floating_island.dart';
import 'liquid_spring_physics.dart';
import 'polyglot_surface_theme.dart';
import 'room_style.dart';

part 'archipelago_home_rows.dart';

/// Editorial temporal chapters for Tier 3 open-canvas Home session rows.
enum ArchipelagoTemporalBucket {
  today('Today'),
  yesterday('Yesterday'),
  earlier('Earlier');

  const ArchipelagoTemporalBucket(this.label);

  final String label;
}

/// Classifies [updatedAt] into [ArchipelagoTemporalBucket] using local
/// calendar days relative to [now].
ArchipelagoTemporalBucket classifyArchipelagoTemporalBucket(
  DateTime? updatedAt, {
  DateTime? now,
}) {
  if (updatedAt == null) return ArchipelagoTemporalBucket.earlier;
  final reference = (now ?? DateTime.now()).toLocal();
  final localUpdated = updatedAt.toLocal();
  final todayStart = DateTime(reference.year, reference.month, reference.day);
  final yesterdayStart = todayStart.subtract(const Duration(days: 1));
  if (!localUpdated.isBefore(todayStart)) {
    return ArchipelagoTemporalBucket.today;
  }
  if (!localUpdated.isBefore(yesterdayStart)) {
    return ArchipelagoTemporalBucket.yesterday;
  }
  return ArchipelagoTemporalBucket.earlier;
}

/// Canonical projected session item shared across both Room and Studio faces
/// of the Unified Archipelago Home (`Room ⊆ Studio`).
@immutable
final class ArchipelagoSessionItem {
  const ArchipelagoSessionItem({
    required this.node,
    required this.session,
    required this.title,
    required this.updatedAt,
    required this.isLocal,
    required this.isPinned,
    required this.isActive,
    required this.needsApproval,
    required this.isError,
    this.excerpt,
    this.modelLabel,
    this.workspaceLabel,
    this.branchLabel,
  });

  final HubNodeInfo node;
  final HubRemoteSession session;
  final String title;
  final DateTime? updatedAt;
  final bool isLocal;
  final bool isPinned;
  final bool isActive;
  final bool needsApproval;
  final bool isError;
  final String? excerpt;
  final String? modelLabel;
  final String? workspaceLabel;
  final String? branchLabel;
}

/// Formats a concise Studio-mode subtitle for the floating Home title island
/// so 1080px phone screens never truncate with `"Studio · Connected · 2 de…"`.
String formatStudioHomeSubtitle({
  required bool isLocalOnly,
  required HubRelayConnectionState connectionState,
  required int deviceCount,
}) {
  if (isLocalOnly) {
    return deviceCount > 1 ? 'Studio · Local · $deviceCount' : 'Studio · Local';
  }
  return switch (connectionState) {
    HubRelayConnectionState.connected =>
      deviceCount > 0
          ? 'Studio · $deviceCount device${deviceCount == 1 ? '' : 's'}'
          : 'Studio · Ready',
    HubRelayConnectionState.connecting => 'Studio · Connecting…',
    HubRelayConnectionState.error => 'Studio · Reconnecting',
    HubRelayConnectionState.disconnected =>
      deviceCount > 0
          ? 'Studio · Offline · $deviceCount'
          : 'Studio · Offline',
  };
}

/// Height budget reserved above the first scrollable child for the decoupled
/// floating top archipelago bar (excluding the device status-bar inset).
const double kArchipelagoTopBarHeight = 76.0;

/// Tier 1 decoupled floating top archipelago:
/// - Soft top darkroom gradient scrim (no wall-to-wall AppBar slab)
/// - Left floating `titleIsland` pill wrapped in [LiquidFloatingPullTrigger]
/// - Right independent `[⚙]` Settings orb and `[+]` accent Compose orb
final class ArchipelagoTopBar extends StatelessWidget {
  const ArchipelagoTopBar({
    super.key,
    required this.surface,
    required this.roomStyle,
    required this.isRoomMode,
    required this.title,
    required this.subtitle,
    required this.statusDotColor,
    required this.statusPulsing,
    required this.pullOverlayController,
    required this.stackKey,
    required this.onToggleMode,
    required this.onOpenSettings,
    required this.onNewChat,
    required this.newChatLabel,
  });

  final PolyglotSurfaceTheme surface;
  final RoomStyle roomStyle;
  final bool isRoomMode;
  final String title;
  final String subtitle;
  final Color statusDotColor;
  final bool statusPulsing;
  final LiquidPullOverlayController pullOverlayController;
  final GlobalKey stackKey;
  final VoidCallback onToggleMode;
  final VoidCallback onOpenSettings;
  final VoidCallback? onNewChat;
  final String newChatLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final topInset = MediaQuery.paddingOf(context).top;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;
    final onAccent = isRoomMode ? roomStyle.paperBg : colors.accentOnPrimary;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Soft top gradient scrim fading smoothly into the open darkroom canvas.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: topInset + kArchipelagoTopBarHeight + 18,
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
                  stops: const <double>[0.0, 0.62, 1.0],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(16, topInset + 10, 16, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: LiquidFloatingPullTrigger(
                    key: const ValueKey<String>('home-pull-switch'),
                    overlayController: pullOverlayController,
                    stackKey: stackKey,
                    isRoomMode: isRoomMode,
                    onToggleMode: onToggleMode,
                    child: Semantics(
                      header: true,
                      label: '$title, $subtitle',
                      hint: isRoomMode
                          ? 'Pull down to switch to Studio mode'
                          : 'Pull down to switch to Room mode',
                      child: FloatingIsland(
                        key: const ValueKey<String>('home-title-island'),
                        borderRadius: BorderRadius.circular(999),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 9,
                        ),
                        elevation: 8.0,
                        backgroundColor: surface.cardSurface,
                        borderColor: surface.hairlineBorder,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            StatusDot(
                              color: statusDotColor,
                              size: 6.0,
                              pulsing: statusPulsing,
                              glow: statusPulsing,
                            ),
                            const SizedBox(width: 9),
                            Flexible(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.displayTitle(
                                      surface.inkPrimary,
                                    ).copyWith(fontSize: 15.5),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: isRoomMode
                                        ? PolyglotTypography.uiLabel(
                                            surface.inkSecondary,
                                            size: 11,
                                          )
                                        : PolyglotTypography.monoBadge(
                                            surface.inkMuted,
                                            size: 10,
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
              const SizedBox(width: 10),
              // Independent floating [⚙] Settings orb (>=48x48 accessible).
              Semantics(
                button: true,
                label: 'Settings',
                child: Tooltip(
                  message: 'Settings',
                  child: FloatingIsland(
                    borderRadius: BorderRadius.circular(999),
                    padding: EdgeInsets.zero,
                    elevation: 8.0,
                    backgroundColor: surface.cardSurface,
                    borderColor: surface.hairlineBorder,
                    child: Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      child: InkWell(
                        key: const ValueKey<String>('home-settings-button'),
                        customBorder: const CircleBorder(),
                        onTap: onOpenSettings,
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: Icon(
                              Icons.settings_outlined,
                              size: 20,
                              color: surface.inkSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (onNewChat != null) ...[
                const SizedBox(width: 8),
                // Independent floating [+] Accent Compose orb (replaces FAB).
                Semantics(
                  button: true,
                  label: newChatLabel,
                  child: FloatingIsland(
                    borderRadius: BorderRadius.circular(999),
                    padding: EdgeInsets.zero,
                    elevation: 10.0,
                    backgroundColor: accent,
                    borderColor: accent.withValues(alpha: 0.35),
                    topEdgeHighlightColor: Colors.white.withValues(alpha: 0.24),
                    child: Material(
                      color: Colors.transparent,
                      shape: const CircleBorder(),
                      child: InkWell(
                        key: const ValueKey<String>('home-new-chat-button'),
                        customBorder: const CircleBorder(),
                        onTap: () {
                          unawaited(HapticFeedback.lightImpact());
                          onNewChat!();
                        },
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: Icon(
                              Icons.add_rounded,
                              size: 22,
                              color: onAccent,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Tier 1 floating Search Island revealed smoothly in Studio Mode.
final class ArchipelagoSearchIsland extends StatelessWidget {
  const ArchipelagoSearchIsland({
    super.key,
    required this.controller,
    required this.query,
    required this.surface,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final String query;
  final PolyglotSurfaceTheme surface;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        textField: true,
        label: 'Search sessions',
        child: Row(
          children: [
            Icon(Icons.search_rounded, size: 18, color: surface.inkMuted),
            const SizedBox(width: 9),
            Expanded(
              child: TextField(
                key: const ValueKey<String>('home-search-field'),
                controller: controller,
                onChanged: onChanged,
                style: PolyglotTypography.body(surface.inkPrimary, size: 13.5),
                decoration: InputDecoration(
                  hintText: 'Search chats, devices, or models…',
                  hintStyle: PolyglotTypography.body(
                    surface.inkMuted,
                    size: 13.5,
                  ),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
            if (query.isNotEmpty)
              Semantics(
                button: true,
                label: 'Clear search',
                child: IconButton(
                  key: const ValueKey<String>('home-search-clear'),
                  tooltip: 'Clear search',
                  constraints: const BoxConstraints(
                    minWidth: 40,
                    minHeight: 40,
                  ),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: surface.inkMuted,
                  ),
                  onPressed: onClear,
                ),
              ),
          ],
        ).asFloatingIsland(
          key: const ValueKey<String>('home-search-island'),
          borderRadius: BorderRadius.circular(999),
          padding: EdgeInsets.fromLTRB(14, 2, query.isNotEmpty ? 4 : 14, 2),
          elevation: 6.0,
          backgroundColor: surface.cardSurface,
          borderColor: surface.hairlineBorder,
        ),
      ),
    );
  }
}

/// Tier 1 horizontal floating Node Filter Chip Islands revealed in Studio Mode.
final class ArchipelagoFilterChipStrip extends StatelessWidget {
  const ArchipelagoFilterChipStrip({
    super.key,
    required this.nodes,
    required this.selectedFilter,
    required this.surface,
    required this.onSelect,
  });

  static const String filterAll = '__all__';

  final List<HubNodeInfo> nodes;
  final String selectedFilter;
  final PolyglotSurfaceTheme surface;
  final ValueChanged<String> onSelect;

  static bool _isLocal(HubNodeInfo node) =>
      node.kind.trim().toLowerCase() == 'local' ||
      node.nodeId.trim() == kLocalPhoneNodeId;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    HubNodeInfo? localNode;
    final remoteNodes = <HubNodeInfo>[];
    for (final node in nodes) {
      if (_isLocal(node)) {
        localNode = node;
      } else {
        remoteNodes.add(node);
      }
    }

    Widget buildChip({
      required Key chipKey,
      required String id,
      required String label,
      Color? dotColor,
      int? count,
    }) {
      final selected = selectedFilter == id;
      final bg = selected
          ? Color.alphaBlend(
              colors.accentPrimary.withValues(alpha: 0.16),
              surface.cardSurface,
            )
          : surface.cardSurface;
      final border = selected
          ? colors.accentPrimary.withValues(alpha: 0.55)
          : surface.hairlineBorder;
      final fg = selected ? colors.accentPrimary : surface.inkSecondary;

      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Semantics(
          button: true,
          selected: selected,
          label: count == null ? label : '$label, $count',
          child: FloatingIsland(
            borderRadius: BorderRadius.circular(999),
            padding: EdgeInsets.zero,
            elevation: selected ? 6.0 : 3.5,
            backgroundColor: bg,
            borderColor: border,
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                key: chipKey,
                borderRadius: BorderRadius.circular(999),
                onTap: () => onSelect(id),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (dotColor != null) ...[
                        StatusDot(color: dotColor, size: 5.5),
                        const SizedBox(width: 7),
                      ],
                      Text(
                        label,
                        style: PolyglotTypography.uiLabel(
                          fg,
                          size: 12,
                          weight: selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                      if (count != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          '$count',
                          style: PolyglotTypography.monoBadge(
                            selected ? colors.accentPrimary : surface.inkMuted,
                            size: 10,
                          ),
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
    }

    final totalSessions = nodes.fold<int>(
      0,
      (sum, n) => sum + n.sessions.length,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SingleChildScrollView(
        key: const ValueKey<String>('home-filter-chip-strip'),
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: Row(
          children: [
            buildChip(
              chipKey: const ValueKey<String>('home-filter-all'),
              id: filterAll,
              label: 'All',
              count: totalSessions,
            ),
            if (localNode != null)
              buildChip(
                chipKey: const ValueKey<String>('home-filter-local'),
                id: localNode.nodeId,
                label: 'This Phone',
                dotColor: localNode.online ? colors.statusOk : surface.inkMuted,
                count: localNode.sessions.length,
              ),
            for (final node in remoteNodes)
              buildChip(
                chipKey: ValueKey<String>('home-filter-node-${node.nodeId}'),
                id: node.nodeId,
                label: node.name,
                dotColor: node.online ? colors.statusOk : surface.inkMuted,
                count: node.sessions.length,
              ),
          ],
        ),
      ),
    );
  }
}
