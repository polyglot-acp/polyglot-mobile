import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../sky_islands/sky_island_fission_choice.dart';
import '../sky_islands/sky_island_flip_tile.dart';
import '../sky_islands/sky_island_settings_constellation.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'home_session_models.dart';

/// Borderless Altitude-2 (`ephemeralFocus`) **Home Settings Constellation**
/// bloomed by tapping or Stage-2 dragging the unified `SkyIslandTopCrown`
/// (Baton 2).
///
/// Follows the canonical Sky Islands 3-tier hierarchy:
/// - **Hero:** `DEVICE` filter island (`ALL / Phone / Desktop…`) using
///   [SkyIslandFissionChoice] with progressive `2×2` fission when `> 4` items.
/// - **Standard Row 1:** `MODE` (`ROOM <-> STUDIO`) [SkyIslandFlipTile] +
///   `PROJECTS` Management Island opening [HomeProjectsOverlay].
/// - **Open-Sky Buoys:** `Providers`, `Pairing`, `Settings`, `App Update`.
final class HomeSettingsConstellationOverlay extends StatefulWidget {
  const HomeSettingsConstellationOverlay({
    super.key,
    required this.isRoomMode,
    required this.nodes,
    required this.selectedDeviceFilter,
    required this.totalProjectCount,
    required this.onSelectUiMode,
    required this.onSelectDeviceFilter,
    required this.onOpenProjects,
    required this.onOpenProviders,
    required this.onOpenPairing,
    required this.onOpenSettings,
    required this.onOpenAppUpdate,
    required this.onClose,
    this.isPaired = false,
    this.hasUpdateAvailable = false,
    this.originOffset = Offset.zero,
  });

  final bool isRoomMode;
  final List<HubNodeInfo> nodes;
  final String selectedDeviceFilter;
  final int totalProjectCount;
  final ValueChanged<bool> onSelectUiMode;
  final ValueChanged<String> onSelectDeviceFilter;
  final VoidCallback onOpenProjects;
  final VoidCallback onOpenProviders;
  final VoidCallback onOpenPairing;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenAppUpdate;
  final VoidCallback onClose;
  final bool isPaired;
  final bool hasUpdateAvailable;
  final Offset originOffset;

  @override
  State<HomeSettingsConstellationOverlay> createState() =>
      _HomeSettingsConstellationOverlayState();
}

final class _HomeSettingsConstellationOverlayState
    extends State<HomeSettingsConstellationOverlay> {
  String? _engagedItemId;
  int? _headerPointerId;
  Offset _headerDownGlobal = Offset.zero;
  bool _headerDismissed = false;

  void _onHeaderPointerDown(PointerDownEvent event) {
    if (_headerPointerId != null) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(event.position);
    final topInset = MediaQuery.paddingOf(context).top;
    final headerBottom =
        topInset + 10.0 + SkyIslandTokens.crownRestHeight + 12.0;
    if (local.dy < topInset || local.dy > headerBottom) return;
    _headerPointerId = event.pointer;
    _headerDownGlobal = event.position;
    _headerDismissed = false;
  }

  void _onHeaderPointerMove(PointerMoveEvent event) {
    if (event.pointer != _headerPointerId || _headerDismissed) return;
    final delta = event.position - _headerDownGlobal;
    if (delta.dy >= 32.0 &&
        delta.dy >= delta.dx.abs() * SkyIslandTokens.composerSwipeUpRatio) {
      _headerDismissed = true;
      _headerPointerId = null;
      unawaited(HapticFeedback.selectionClick());
      widget.onClose();
    }
  }

  void _onHeaderPointerEnd(int pointer) {
    if (pointer != _headerPointerId) return;
    _headerPointerId = null;
    _headerDismissed = false;
  }

  List<SkyConstellationItem> _buildHeroItems(SkyIslandPalette palette) {
    final labels = <String>['ALL'];
    final labelToNodeId = <String, String>{'ALL': kHomeDeviceFilterAll};
    var selectedLabel = 'ALL';

    for (final node in widget.nodes) {
      final base = shortHomeNodeLabel(node).toUpperCase();
      var candidate = base;
      var suffix = 2;
      while (labelToNodeId.containsKey(candidate)) {
        candidate = '$base ($suffix)';
        suffix++;
      }
      labels.add(candidate);
      labelToNodeId[candidate] = node.nodeId;
      if (node.nodeId == widget.selectedDeviceFilter) {
        selectedLabel = candidate;
      }
    }

    return <SkyConstellationItem>[
      SkyConstellationItem(
        id: 'device',
        child: SkyIslandFissionChoice(
          key: const ValueKey<String>('home-settings-device-fission'),
          label: 'DEVICE',
          options: labels,
          selected: selectedLabel,
          accentColor: palette.studioAccent,
          onEngagedChanged: (engaged) {
            final next = engaged ? 'device' : null;
            if (_engagedItemId != next && mounted) {
              setState(() => _engagedItemId = next);
            }
          },
          onSelected: (pickedLabel) {
            final nodeId = labelToNodeId[pickedLabel] ?? kHomeDeviceFilterAll;
            widget.onSelectDeviceFilter(nodeId);
          },
        ),
      ),
    ];
  }

  List<List<SkyConstellationItem>> _buildStandardRows(
    SkyIslandPalette palette,
  ) {
    final projectCount = widget.totalProjectCount;
    final projectLabel = projectCount == 0
        ? 'MANAGE'
        : '$projectCount ${projectCount == 1 ? 'PROJECT' : 'PROJECTS'}';

    return <List<SkyConstellationItem>>[
      <SkyConstellationItem>[
        SkyConstellationItem(
          id: 'mode',
          child: SkyIslandFlipTile(
            key: const ValueKey<String>('home-settings-mode-flip-tile'),
            label: 'MODE',
            value: !widget.isRoomMode,
            onTitle: 'STUDIO',
            offTitle: 'ROOM',
            onIcon: Icons.tune_rounded,
            offIcon: Icons.book_outlined,
            accentColor: palette.studioAccent,
            onChanged: widget.onSelectUiMode,
          ),
        ),
        SkyConstellationItem(
          id: 'projects',
          child: Semantics(
            button: true,
            label: 'Projects: $projectLabel',
            child: GestureDetector(
              key: const ValueKey<String>('home-settings-projects-island'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                unawaited(HapticFeedback.selectionClick());
                widget.onOpenProjects();
              },
              child: SkyIslandSurface(
                sizeClass: SkyIslandSizeClass.standard,
                padding: SkyIslandTokens.standardPadding,
                baseColor:
                    Color.lerp(
                      palette.surfaceBase,
                      palette.settingsAccent,
                      0.10,
                    ) ??
                    palette.surfaceBase,
                accentColor: palette.settingsAccent,
                altitude: SkyIslandAltitude.anchoredChrome,
                rimStrength: SkyIslandTokens.rimStrengthHero,
                skylightTint: SkyIslandTokens.skylightTintHero,
                opacity: SkyIslandTokens.surfaceOpacityResting,
                child: SkyIslandStandardTileContent(
                  label: 'PROJECTS',
                  labelColor: palette.settingsAccent,
                  trailing: Icon(
                    Icons.folder_outlined,
                    size: SkyIslandTokens.iconSizeMd,
                    color: palette.settingsAccent,
                  ),
                  bottom: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          projectLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SkyIslandTokens.monoStyle(
                            palette.inkPrimary,
                            size: SkyIslandTokens.textLabel,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: SkyIslandTokens.iconSizeMd,
                        color: palette.settingsAccent.withValues(
                          alpha: SkyIslandTokens.alphaSecondaryLabel,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildBuoys(SkyIslandPalette palette) {
    return <Widget>[
      SkyIslandOpenSkyBuoy(
        key: const ValueKey<String>('home-buoy-providers'),
        icon: Icons.key_outlined,
        label: 'Providers',
        accentColor: palette.settingsAccent,
        onTap: () {
          widget.onClose();
          widget.onOpenProviders();
        },
      ),
      SkyIslandOpenSkyBuoy(
        key: const ValueKey<String>('home-buoy-pairing'),
        icon: Icons.hub_outlined,
        label: 'Pairing',
        active: widget.isPaired,
        accentColor: palette.studioAccent,
        onTap: () {
          widget.onClose();
          widget.onOpenPairing();
        },
      ),
      SkyIslandOpenSkyBuoy(
        key: const ValueKey<String>('home-buoy-settings'),
        icon: Icons.tune_rounded,
        label: 'Settings',
        accentColor: palette.settingsAccent,
        onTap: () {
          widget.onClose();
          widget.onOpenSettings();
        },
      ),
      SkyIslandOpenSkyBuoy(
        key: const ValueKey<String>('home-buoy-app-update'),
        icon: Icons.system_update_rounded,
        label: 'App Update',
        active: widget.hasUpdateAvailable,
        accentColor: palette.roomAccent,
        onTap: () {
          widget.onClose();
          widget.onOpenAppUpdate();
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    return Positioned.fill(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onHeaderPointerDown,
        onPointerMove: _onHeaderPointerMove,
        onPointerUp: (e) => _onHeaderPointerEnd(e.pointer),
        onPointerCancel: (e) => _onHeaderPointerEnd(e.pointer),
        child: Stack(
          children: [
            SkyIslandSettingsConstellationShell(
              overlayKey: const ValueKey<String>(
                'home-settings-constellation-overlay',
              ),
              scrimKey: const ValueKey<String>('home-settings-scrim'),
              crownTitle: 'POLYGLOT',
              crownBadge: widget.isRoomMode ? 'ROOM' : 'STUDIO',
              crownAccent: palette.settingsAccent,
              onCollapse: widget.onClose,
              heroItems: _buildHeroItems(palette),
              standardRows: _buildStandardRows(palette),
              buoys: _buildBuoys(palette),
              engagedItemId: _engagedItemId,
              originOffset: widget.originOffset,
            ),
          ],
        ),
      ),
    );
  }
}
