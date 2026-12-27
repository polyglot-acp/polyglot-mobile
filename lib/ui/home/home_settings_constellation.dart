import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../knowledge/knowledge_home_filter_bar.dart';
import '../sky_islands/sky_island_fission_choice.dart';
import '../sky_islands/sky_island_flip_tile.dart';
import '../sky_islands/sky_island_settings_constellation.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'home_session_models.dart';

/// Borderless Altitude-2 (`ephemeralFocus`) **Home Settings Constellation**
/// bloomed by tapping or Stage-2 dragging the unified `SkyIslandTopCrown`.
///
/// Follows the canonical Sky Islands 3-tier hierarchy:
/// - **Hero 1:** `DEVICE` filter island (`ALL / Phone / Desktop…`) using
///   [SkyIslandFissionChoice] with progressive `2×2` fission when `> 4` items.
/// - **Hero 2:** `FOLDER` spatial filter island (`ALL / INBOX / <Folders>…`)
///   using [SkyIslandFissionChoice] so Home stays completely free of Material
///   chip rows.
/// - **Standard Row 1:** `MODE` (`ROOM <-> STUDIO`) [SkyIslandFlipTile] +
///   `PROJECTS` Management Island opening [HomeProjectsOverlay].
/// - **Standard Row 2:** `NEW FOLDER` + `ORGANIZE` spatial folder actions.
/// - **Open-Sky Buoys:** `Edit Folder` (when a folder is active), `Providers`,
///   `Pairing`, `Settings`, `App Update`.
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
    this.folders = const <TopicFolder>[],
    this.selectedFolderId,
    this.pendingOutboxCount = 0,
    this.onSelectFolderFilter,
    this.onCreateFolder,
    this.onEditSelectedFolder,
    this.onOpenOrganize,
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
  final List<TopicFolder> folders;
  final String? selectedFolderId;
  final int pendingOutboxCount;
  final ValueChanged<String?>? onSelectFolderFilter;
  final VoidCallback? onCreateFolder;
  final ValueChanged<TopicFolder>? onEditSelectedFolder;
  final VoidCallback? onOpenOrganize;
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

  TopicFolder? get _activeFolder {
    final id = widget.selectedFolderId?.trim();
    if (id == null || id.isEmpty || id == kKnowledgeInboxFolderId) {
      return null;
    }
    for (final folder in widget.folders) {
      if (folder.id == id) return folder;
    }
    return null;
  }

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
    final deviceLabels = <String>['ALL'];
    final labelToNodeId = <String, String>{'ALL': kHomeDeviceFilterAll};
    var selectedDeviceLabel = 'ALL';

    for (final node in widget.nodes) {
      final base = shortHomeNodeLabel(node).toUpperCase();
      var candidate = base;
      var suffix = 2;
      while (labelToNodeId.containsKey(candidate)) {
        candidate = '$base ($suffix)';
        suffix++;
      }
      deviceLabels.add(candidate);
      labelToNodeId[candidate] = node.nodeId;
      if (node.nodeId == widget.selectedDeviceFilter) {
        selectedDeviceLabel = candidate;
      }
    }

    final items = <SkyConstellationItem>[
      SkyConstellationItem(
        id: 'device',
        child: SkyIslandFissionChoice(
          key: const ValueKey<String>('home-settings-device-fission'),
          label: 'DEVICE',
          options: deviceLabels,
          selected: selectedDeviceLabel,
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

    if (widget.onSelectFolderFilter != null) {
      final folderLabels = <String>['ALL', 'INBOX'];
      final labelToFolderId = <String, String?>{
        'ALL': null,
        'INBOX': kKnowledgeInboxFolderId,
      };
      var selectedFolderLabel =
          widget.selectedFolderId == kKnowledgeInboxFolderId ? 'INBOX' : 'ALL';

      for (final folder in widget.folders) {
        final base = folder.name.trim().isNotEmpty
            ? folder.name.trim().toUpperCase()
            : 'FOLDER';
        var candidate = base;
        var suffix = 2;
        while (labelToFolderId.containsKey(candidate)) {
          candidate = '$base ($suffix)';
          suffix++;
        }
        folderLabels.add(candidate);
        labelToFolderId[candidate] = folder.id;
        if (folder.id == widget.selectedFolderId) {
          selectedFolderLabel = candidate;
        }
      }

      items.add(
        SkyConstellationItem(
          id: 'folder',
          child: SkyIslandFissionChoice(
            key: const ValueKey<String>('home-settings-folder-fission'),
            motherHubKey: const ValueKey<String>('sky-fission-folder-hub'),
            label: 'FOLDER',
            options: folderLabels,
            selected: selectedFolderLabel,
            accentColor: palette.roomAccent,
            onEngagedChanged: (engaged) {
              final next = engaged ? 'folder' : null;
              if (_engagedItemId != next && mounted) {
                setState(() => _engagedItemId = next);
              }
            },
            onSelected: (pickedLabel) {
              widget.onSelectFolderFilter!(labelToFolderId[pickedLabel]);
            },
          ),
        ),
      );
    }

    return items;
  }

  Widget _buildStandardActionTile({
    required Key tileKey,
    required String semanticLabel,
    required String kicker,
    required String valueLabel,
    required IconData icon,
    required Color accentColor,
    required SkyIslandPalette palette,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        key: tileKey,
        behavior: HitTestBehavior.opaque,
        onTap: () {
          unawaited(HapticFeedback.selectionClick());
          onTap();
        },
        child: SkyIslandSurface(
          sizeClass: SkyIslandSizeClass.standard,
          padding: SkyIslandTokens.standardPadding,
          baseColor:
              Color.lerp(palette.surfaceBase, accentColor, 0.10) ??
              palette.surfaceBase,
          accentColor: accentColor,
          altitude: SkyIslandAltitude.anchoredChrome,
          rimStrength: SkyIslandTokens.rimStrengthHero,
          skylightTint: SkyIslandTokens.skylightTintHero,
          opacity: SkyIslandTokens.surfaceOpacityResting,
          child: SkyIslandStandardTileContent(
            label: kicker,
            labelColor: accentColor,
            trailing: Icon(
              icon,
              size: SkyIslandTokens.iconSizeMd,
              color: accentColor,
            ),
            bottom: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    valueLabel,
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
                  color: accentColor.withValues(
                    alpha: SkyIslandTokens.alphaSecondaryLabel,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<List<SkyConstellationItem>> _buildStandardRows(
    SkyIslandPalette palette,
  ) {
    final projectCount = widget.totalProjectCount;
    final projectLabel = projectCount == 0
        ? 'MANAGE'
        : '$projectCount ${projectCount == 1 ? 'PROJECT' : 'PROJECTS'}';

    final rows = <List<SkyConstellationItem>>[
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
          child: _buildStandardActionTile(
            tileKey: const ValueKey<String>('home-settings-projects-island'),
            semanticLabel: 'Projects: $projectLabel',
            kicker: 'PROJECTS',
            valueLabel: projectLabel,
            icon: Icons.folder_outlined,
            accentColor: palette.settingsAccent,
            palette: palette,
            onTap: widget.onOpenProjects,
          ),
        ),
      ],
    ];

    if (widget.onCreateFolder != null || widget.onOpenOrganize != null) {
      final organizeLabel = widget.pendingOutboxCount > 0
          ? 'SYNC · ${widget.pendingOutboxCount}'
          : 'TIDY UP';
      final folderRow = <SkyConstellationItem>[
        if (widget.onCreateFolder != null)
          SkyConstellationItem(
            id: 'new_folder',
            child: _buildStandardActionTile(
              tileKey: const ValueKey<String>(
                'home-settings-new-folder-island',
              ),
              semanticLabel: 'Create new folder',
              kicker: 'NEW FOLDER',
              valueLabel: 'CREATE',
              icon: Icons.create_new_folder_outlined,
              accentColor: palette.roomAccent,
              palette: palette,
              onTap: () {
                widget.onClose();
                widget.onCreateFolder!();
              },
            ),
          ),
        if (widget.onOpenOrganize != null)
          SkyConstellationItem(
            id: 'organize',
            child: _buildStandardActionTile(
              tileKey: const ValueKey<String>('home-settings-organize-island'),
              semanticLabel: 'Organize folders and notes',
              kicker: 'ORGANIZE',
              valueLabel: organizeLabel,
              icon: Icons.auto_fix_high_rounded,
              accentColor: widget.pendingOutboxCount > 0
                  ? palette.roomAccent
                  : palette.settingsAccent,
              palette: palette,
              onTap: () {
                widget.onClose();
                widget.onOpenOrganize!();
              },
            ),
          ),
      ];
      if (folderRow.isNotEmpty) {
        rows.add(folderRow);
      }
    }

    return rows;
  }

  List<Widget> _buildBuoys(SkyIslandPalette palette) {
    final activeFolder = _activeFolder;
    return <Widget>[
      if (activeFolder != null && widget.onEditSelectedFolder != null)
        SkyIslandOpenSkyBuoy(
          key: const ValueKey<String>('home-buoy-edit-folder'),
          icon: Icons.edit_outlined,
          label: 'Edit Folder',
          active: true,
          accentColor: palette.roomAccent,
          onTap: () {
            widget.onClose();
            widget.onEditSelectedFolder!(activeFolder);
          },
        ),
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
