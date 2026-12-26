import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_mcp_server.dart';
import '../sky_islands/sky_island_effort_lever.dart';
import '../sky_islands/sky_island_fission_choice.dart';
import '../sky_islands/sky_island_flip_tile.dart';
import '../sky_islands/sky_island_hydraulic_press.dart';
import '../sky_islands/sky_island_settings_constellation.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tear_off_action.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'liquid_spring_physics.dart';

/// Borderless Altitude-2 (`ephemeralFocus`) **Settings Constellation** overlay
/// for `ChatScreen` (ADR 0014 / `TD-005` + `TD-006` + `TD-008a`).
///
/// Wires the two-layer `EngineProfile` controls directly in open sky with zero
/// modal drawer slab and zero idle tickers:
/// - **Hero:** [SkyIslandFissionChoice] (`MODEL`)
/// - **Row 1:** [SkyIslandFlipTile] (`ROOM <-> STUDIO`) + [SkyIslandFlipTile]
///   (`BYPASS PERMISSIONS`)
/// - **Row 2:** [SkyIslandEffortLever] (`EFFORT`, disabling/zero values
///   filtered out) + [SkyIslandHydraulicPress] (`COMPACT`, `560ms` hold)
/// - **Row 3 (when deletable):** [SkyIslandTearOffAction] (`DELETE`, strictly
///   `62dp <= 88dp` small-control-only)
/// - **Open-Sky Buoys:** Provider, Fanout, Steer/Queue (active local turn),
///   Resync, More.
final class ChatSettingsConstellationOverlay extends StatefulWidget {
  const ChatSettingsConstellationOverlay({
    super.key,
    required this.isRoomMode,
    required this.isBypassPermissions,
    required this.onSelectUiMode,
    required this.onToggleBypassPermissions,
    required this.onCompact,
    required this.onClose,
    required this.onResync,
    required this.onOpenMoreActions,
    this.modelOption,
    this.effortOption,
    this.canToggleBypassPermissions = true,
    this.onApplyConfigOption,
    this.onDeleteSession,
    this.canDeleteSession = false,
    this.hasNodeAgents = false,
    this.currentAgentLabel = '',
    this.onSwitchProvider,
    this.onConfigureFanout,
    this.armedFanoutCount = 0,
    this.showDispatchToggle = false,
    this.isSteerMode = false,
    this.onToggleDispatchMode,
    this.originOffset = Offset.zero,
  });

  final bool isRoomMode;
  final bool isBypassPermissions;
  final ValueChanged<bool> onSelectUiMode;
  final ValueChanged<bool> onToggleBypassPermissions;
  final VoidCallback onCompact;
  final VoidCallback onClose;
  final VoidCallback onResync;
  final VoidCallback onOpenMoreActions;
  final HubRemoteConfigOption? modelOption;
  final HubRemoteConfigOption? effortOption;
  final bool canToggleBypassPermissions;
  final Future<void> Function(HubRemoteConfigOption opt, String value)?
  onApplyConfigOption;
  final VoidCallback? onDeleteSession;
  final bool canDeleteSession;
  final bool hasNodeAgents;
  final String currentAgentLabel;
  final VoidCallback? onSwitchProvider;
  final VoidCallback? onConfigureFanout;
  final int armedFanoutCount;
  final bool showDispatchToggle;
  final bool isSteerMode;
  final VoidCallback? onToggleDispatchMode;
  final Offset originOffset;

  /// Filters out disabling / zero-reasoning choices using the canonical
  /// [PdaMcpReasoningEffort.isDisablingReasoningEffort] safe lower bound.
  static List<HubRemoteConfigChoice> allowedEffortChoices(
    HubRemoteConfigOption? option,
  ) {
    if (option == null) return const <HubRemoteConfigChoice>[];
    return option.options
        .where(
          (c) => !PdaMcpReasoningEffort.isDisablingReasoningEffort(
            c.value,
            label: c.name,
          ),
        )
        .toList(growable: false);
  }

  @override
  State<ChatSettingsConstellationOverlay> createState() =>
      _ChatSettingsConstellationOverlayState();
}

final class _ChatSettingsConstellationOverlayState
    extends State<ChatSettingsConstellationOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bloomController;
  String? _engagedItemId;
  bool _bloomStarted = false;

  @override
  void initState() {
    super.initState();
    _bloomController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bloomStarted) return;
    _bloomStarted = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _bloomController.value = 1.0;
    } else {
      final sim = LiquidSpringPhysics.createReboundSimulation(
        start: 0.0,
        end: 1.0,
        velocity: 0.4,
        spring: SkyIslandTokens.springBuoyantSettle,
        tolerance: SkyIslandTokens.unitTolerance,
      );
      unawaited(_bloomController.animateWith(sim));
    }
  }

  @override
  void dispose() {
    _bloomController.dispose();
    super.dispose();
  }

  List<SkyConstellationItem> _buildHeroItems(SkyIslandPalette palette) {
    final modelOpt = widget.modelOption;
    if (modelOpt == null || modelOpt.options.isEmpty) {
      return const <SkyConstellationItem>[];
    }

    // Build unique display labels mapped back to option values so duplicate
    // friendly names remain unambiguous during N-shard fission selection.
    final labels = <String>[];
    final labelToValue = <String, String>{};
    String selectedLabel = '';
    for (final choice in modelOpt.options) {
      final base = choice.name.trim().isNotEmpty
          ? choice.name.trim()
          : choice.value.trim();
      var candidate = base;
      var suffix = 2;
      while (labelToValue.containsKey(candidate)) {
        candidate = '$base ($suffix)';
        suffix++;
      }
      labels.add(candidate);
      labelToValue[candidate] = choice.value;
      if (choice.value == modelOpt.currentValue) {
        selectedLabel = candidate;
      }
    }
    if (selectedLabel.isEmpty) {
      selectedLabel = labels.first;
    }

    return <SkyConstellationItem>[
      SkyConstellationItem(
        id: 'model',
        child: SkyIslandFissionChoice(
          key: const ValueKey<String>('settings-model-fission'),
          label: 'MODEL',
          options: labels,
          selected: selectedLabel,
          accentColor: palette.studioAccent,
          onEngagedChanged: (engaged) {
            final next = engaged ? 'model' : null;
            if (_engagedItemId != next && mounted) {
              setState(() => _engagedItemId = next);
            }
          },
          onSelected: (pickedLabel) {
            final value = labelToValue[pickedLabel];
            if (value != null && widget.onApplyConfigOption != null) {
              unawaited(widget.onApplyConfigOption!(modelOpt, value));
            }
          },
        ),
      ),
    ];
  }

  List<List<SkyConstellationItem>> _buildStandardRows(
    SkyIslandPalette palette,
  ) {
    final rows = <List<SkyConstellationItem>>[];

    // Row 1: ROOM <-> STUDIO + BYPASS PERMISSIONS (180-deg 4-way 3D flip).
    rows.add(<SkyConstellationItem>[
      SkyConstellationItem(
        id: 'mode',
        child: SkyIslandFlipTile(
          key: const ValueKey<String>('settings-mode-flip-tile'),
          label: 'MODE',
          value: !widget.isRoomMode,
          onTitle: 'STUDIO',
          offTitle: 'ROOM',
          onIcon: Icons.tune_rounded,
          offIcon: Icons.book_outlined,
          accentColor: palette.studioAccent,
          onChanged: (studio) => widget.onSelectUiMode(studio),
        ),
      ),
      if (widget.canToggleBypassPermissions)
        SkyConstellationItem(
          id: 'bypass',
          child: SkyIslandFlipTile(
            key: const ValueKey<String>('settings-bypass-flip-tile'),
            label: 'PERMISSIONS',
            value: widget.isBypassPermissions,
            onTitle: 'BYPASS',
            offTitle: 'ASK',
            onIcon: Icons.bolt_rounded,
            offIcon: Icons.shield_outlined,
            accentColor: palette.confirmAccent,
            onChanged: widget.onToggleBypassPermissions,
          ),
        ),
    ]);

    // Row 2: Mechanical Effort Lever (safe lower bound) + Hydraulic Compact.
    final effortOpt = widget.effortOption;
    final allowedEffort = ChatSettingsConstellationOverlay.allowedEffortChoices(
      effortOpt,
    );
    final row2 = <SkyConstellationItem>[];
    if (effortOpt != null && allowedEffort.isNotEmpty) {
      final tierLabels = allowedEffort
          .map(
            (c) => (c.name.trim().isNotEmpty ? c.name.trim() : c.value.trim())
                .toUpperCase(),
          )
          .toList(growable: false);
      var selectedIdx = allowedEffort.indexWhere(
        (c) => c.value == effortOpt.currentValue,
      );
      if (selectedIdx < 0) selectedIdx = 0;

      row2.add(
        SkyConstellationItem(
          id: 'effort',
          child: SkyIslandEffortLever(
            key: const ValueKey<String>('settings-effort-lever'),
            label: 'EFFORT',
            tiers: tierLabels,
            selectedIndex: selectedIdx,
            accentColor: palette.studioAccent,
            onChanged: (nextIdx) {
              if (nextIdx < 0 || nextIdx >= allowedEffort.length) return;
              final chosen = allowedEffort[nextIdx];
              if (widget.onApplyConfigOption != null) {
                unawaited(widget.onApplyConfigOption!(effortOpt, chosen.value));
              }
            },
          ),
        ),
      );
    }
    row2.add(
      SkyConstellationItem(
        id: 'compact',
        child: SkyIslandHydraulicPress(
          key: const ValueKey<String>('settings-compact-press'),
          label: 'COMPACT',
          idleCaption: 'HOLD 0.6S',
          accentColor: palette.settingsAccent,
          onCommit: widget.onCompact,
        ),
      ),
    );
    rows.add(row2);

    // Row 3: Small-control-only destructive tear-off (`62dp <= 88dp`).
    if (widget.canDeleteSession && widget.onDeleteSession != null) {
      rows.add(<SkyConstellationItem>[
        SkyConstellationItem(
          id: 'delete',
          child: Center(
            child: SkyIslandTearOffAction(
              key: const ValueKey<String>('settings-delete-tear-off'),
              label: 'DELETE',
              idleCaption: 'DRAG OUT',
              height: SkyIslandTokens.standardHeight,
              accentColor: palette.dangerAccent,
              onCommit: widget.onDeleteSession!,
            ),
          ),
        ),
      ]);
    }

    return rows;
  }

  List<Widget> _buildBuoys(SkyIslandPalette palette) {
    final buoys = <Widget>[];
    if (widget.hasNodeAgents && widget.onSwitchProvider != null) {
      buoys.add(
        SkyIslandOpenSkyBuoy(
          key: const ValueKey<String>('settings-buoy-provider'),
          icon: Icons.swap_horiz_rounded,
          label: widget.currentAgentLabel.isNotEmpty
              ? widget.currentAgentLabel
              : 'Provider',
          accentColor: palette.settingsAccent,
          onTap: () {
            widget.onClose();
            widget.onSwitchProvider!();
          },
        ),
      );
    }
    if (widget.onConfigureFanout != null) {
      buoys.add(
        SkyIslandOpenSkyBuoy(
          key: const ValueKey<String>('settings-buoy-fanout'),
          icon: Icons.call_split_rounded,
          label: widget.armedFanoutCount > 0
              ? 'Fanout (${widget.armedFanoutCount})'
              : 'Fanout',
          active: widget.armedFanoutCount > 0,
          accentColor: palette.studioAccent,
          onTap: () {
            widget.onClose();
            widget.onConfigureFanout!();
          },
        ),
      );
    }
    if (widget.showDispatchToggle && widget.onToggleDispatchMode != null) {
      buoys.add(
        SkyIslandOpenSkyBuoy(
          key: const ValueKey<String>('settings-buoy-dispatch'),
          icon: widget.isSteerMode
              ? Icons.bolt_rounded
              : Icons.queue_play_next_rounded,
          label: widget.isSteerMode ? 'Steer' : 'Queue',
          active: widget.isSteerMode,
          accentColor: palette.roomAccent,
          onTap: widget.onToggleDispatchMode!,
        ),
      );
    }
    buoys.add(
      SkyIslandOpenSkyBuoy(
        key: const ValueKey<String>('settings-buoy-resync'),
        icon: Icons.sync_rounded,
        label: 'Resync',
        accentColor: palette.settingsAccent,
        onTap: () {
          widget.onResync();
          widget.onClose();
        },
      ),
    );
    buoys.add(
      SkyIslandOpenSkyBuoy(
        key: const ValueKey<String>('settings-buoy-more'),
        icon: Icons.more_horiz_rounded,
        label: 'More',
        accentColor: palette.settingsAccent,
        onTap: () {
          widget.onClose();
          widget.onOpenMoreActions();
        },
      ),
    );
    return buoys;
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final scrimBaseColor = palette.isDark
        ? palette.shadowColor
        : palette.surfaceRecessed;
    final scrimMaxAlpha = palette.isDark
        ? SkyIslandTokens.settingsScrimAlphaDark
        : SkyIslandTokens.settingsScrimAlphaLight;

    return Positioned.fill(
      child: Stack(
        key: const ValueKey<String>('chat-settings-constellation-overlay'),
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey<String>('chat-settings-scrim'),
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: AnimatedBuilder(
                animation: _bloomController,
                builder: (context, _) {
                  final bloom = disableAnimations
                      ? 1.0
                      : _bloomController.value.clamp(0.0, 1.0);
                  final scrimAlpha =
                      scrimMaxAlpha * Curves.easeOutCubic.transform(bloom);
                  return ColoredBox(
                    color: scrimBaseColor.withValues(alpha: scrimAlpha),
                  );
                },
              ),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                SkyIslandTokens.androidEdgeExclusionMargin + 4.0,
                topInset + 10.0,
                SkyIslandTokens.androidEdgeExclusionMargin + 4.0,
                bottomInset + 28.0,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420.0),
                child: SingleChildScrollView(
                  child: SkyIslandSettingsConstellation(
                    crownTitle: 'SETTINGS',
                    crownBadge: widget.isRoomMode ? 'ROOM' : 'STUDIO',
                    crownAccent: palette.settingsAccent,
                    onCollapse: widget.onClose,
                    heroItems: _buildHeroItems(palette),
                    standardRows: _buildStandardRows(palette),
                    buoys: _buildBuoys(palette),
                    engagedItemId: _engagedItemId,
                    bloomAnimation: _bloomController,
                    originOffset: widget.originOffset,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
