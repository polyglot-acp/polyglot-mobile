import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_fission_solver.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import 'home_omnibar_solver.dart';
import 'home_session_models.dart';

/// Open-sky **Target Constellation** bloomed above the Home Omnibar via upward
/// swipe (`↑`) so selecting `(Node · Project)` or `General` takes a single
/// thumb flick (Baton 2).
///
/// Layout:
/// - Compact online **Node selector** row (Phone / Desktop nodes).
/// - Compact horizontal **Provider capsule** row when the selected node has
///   `>= 2` installed execution engines (omitted when 0 or 1 provider is
///   installed).
/// - Progressive **`2×2` Project fission grid** (`General` + projects for the
///   selected node + `MORE (+N)` / `LESS` progressive expansion when `> 4`
///   targets exist).
final class HomeTargetConstellation extends StatefulWidget {
  const HomeTargetConstellation({
    super.key,
    required this.nodes,
    required this.currentTarget,
    required this.accentColor,
    required this.onSelectTarget,
    required this.onClose,
    this.preferredAgentByNode = const <String, String>{},
    this.onSelectProvider,
    this.onManageProjects,
  });

  final List<HubNodeInfo> nodes;
  final HomeOmnibarTarget? currentTarget;
  final Color accentColor;
  final ValueChanged<HomeOmnibarTarget> onSelectTarget;
  final VoidCallback onClose;
  final Map<String, String> preferredAgentByNode;
  final void Function(String nodeId, String agentId)? onSelectProvider;
  final VoidCallback? onManageProjects;

  @override
  State<HomeTargetConstellation> createState() =>
      _HomeTargetConstellationState();
}

final class _HomeTargetConstellationState
    extends State<HomeTargetConstellation> {
  static const String _kGeneralOption = 'General';

  final GlobalKey _gridKey = GlobalKey();
  final ScrollController _gridScrollController = ScrollController();
  final ValueNotifier<double> _dragDownOffset = ValueNotifier<double>(0.0);

  late String _selectedNodeId;
  final Map<String, String> _localAgentByNode = <String, String>{};
  bool _showAllProjects = false;
  int? _activePointerId;
  Offset _downGlobal = Offset.zero;
  double _downGridScrollOffset = 0.0;
  bool _downInsideGrid = false;
  bool _draggingDown = false;
  bool _thresholdHapticFired = false;

  @override
  void initState() {
    super.initState();
    _selectedNodeId = _resolveInitialNodeId();
  }

  @override
  void dispose() {
    _gridScrollController.dispose();
    _dragDownOffset.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _downGlobal = event.position;
    final gridBox = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    _downInsideGrid =
        gridBox != null &&
        gridBox.hasSize &&
        (gridBox.localToGlobal(Offset.zero) & gridBox.size).contains(
          event.position,
        );
    _downGridScrollOffset = _gridScrollController.hasClients
        ? _gridScrollController.offset
        : 0.0;
    _draggingDown = false;
    _thresholdHapticFired = false;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_downInsideGrid &&
        (_downGridScrollOffset > 0.5 ||
            (_gridScrollController.hasClients &&
                _gridScrollController.offset > 0.5))) {
      return;
    }
    final delta = event.position - _downGlobal;
    if (!_draggingDown) {
      if (delta.dy >= SkyIslandTokens.composerSwipeEngagePx &&
          delta.dy >= delta.dx.abs() * SkyIslandTokens.composerSwipeUpRatio) {
        _draggingDown = true;
      } else {
        return;
      }
    }
    final downDist = delta.dy.clamp(0.0, 180.0);
    if (downDist >= HomeOmnibarCompassSolver.targetBloomThresholdPx &&
        !_thresholdHapticFired) {
      _thresholdHapticFired = true;
      unawaited(HapticFeedback.selectionClick());
    }
    _dragDownOffset.value = LiquidSpringPhysics.rubberBand(
      downDist,
      maxPull: 18.0,
      resistance: 48.0,
    );
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    final wasDraggingDown = _draggingDown;
    final alreadyTicked = _thresholdHapticFired;
    final delta = event.position - _downGlobal;
    _activePointerId = null;
    _draggingDown = false;
    _thresholdHapticFired = false;
    _dragDownOffset.value = 0.0;
    if (wasDraggingDown &&
        delta.dy >= HomeOmnibarCompassSolver.targetBloomThresholdPx) {
      if (!alreadyTicked) {
        unawaited(HapticFeedback.selectionClick());
      }
      widget.onClose();
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _draggingDown = false;
    _thresholdHapticFired = false;
    _dragDownOffset.value = 0.0;
  }

  @override
  void didUpdateWidget(covariant HomeTargetConstellation oldWidget) {
    super.didUpdateWidget(oldWidget);
    final stillExists = widget.nodes.any((n) => n.nodeId == _selectedNodeId);
    if (!stillExists) {
      _selectedNodeId = _resolveInitialNodeId();
      _showAllProjects = false;
    }
    final nextTarget = widget.currentTarget;
    if (nextTarget != null &&
        (nextTarget.nodeId != oldWidget.currentTarget?.nodeId ||
            nextTarget.agentId != oldWidget.currentTarget?.agentId)) {
      _localAgentByNode.remove(nextTarget.nodeId);
    }
  }

  HubRemoteAgent? _resolveAgentForNode(HubNodeInfo node) {
    final selectedAgentId =
        _localAgentByNode[node.nodeId] ??
        (widget.currentTarget?.nodeId == node.nodeId
            ? widget.currentTarget?.agentId
            : null);
    return resolveHomeNodeAgent(
      node,
      selectedAgentId: selectedAgentId,
      preferredAgentId: widget.preferredAgentByNode[node.nodeId],
    );
  }

  String _resolveInitialNodeId() {
    final currentId = widget.currentTarget?.nodeId;
    if (currentId != null &&
        widget.nodes.any((n) => n.nodeId == currentId && n.online)) {
      return currentId;
    }
    for (final node in widget.nodes) {
      if (node.online) return node.nodeId;
    }
    return widget.nodes.isNotEmpty ? widget.nodes.first.nodeId : '';
  }

  HubNodeInfo? get _selectedNode {
    for (final node in widget.nodes) {
      if (node.nodeId == _selectedNodeId) return node;
    }
    return widget.nodes.isNotEmpty ? widget.nodes.first : null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final node = _selectedNode;
    if (node == null) return const SizedBox.shrink();

    final installedAgents = installedHomeNodeAgents(node);
    final activeAgent = _resolveAgentForNode(node);

    final optionLabels = <String>[_kGeneralOption];
    final labelToProject = <String, HubRemoteProject?>{_kGeneralOption: null};
    var selectedLabel = _kGeneralOption;

    for (final project in node.projects) {
      final base = project.displayName.trim().isNotEmpty
          ? project.displayName.trim()
          : project.rootPath;
      var candidate = base;
      var suffix = 2;
      while (labelToProject.containsKey(candidate)) {
        candidate = '$base ($suffix)';
        suffix++;
      }
      optionLabels.add(candidate);
      labelToProject[candidate] = project;
      if (widget.currentTarget?.nodeId == node.nodeId &&
          widget.currentTarget?.projectId == project.id) {
        selectedLabel = candidate;
      }
    }

    final slots = SkyFissionGeometrySolver.resolveSlots(
      options: optionLabels,
      selected: selectedLabel,
      showAll: _showAllProjects,
      progressiveThreshold: SkyIslandTokens.fissionProgressiveThreshold,
    );

    return Listener(
      key: const ValueKey<String>('home-target-constellation-gesture-listener'),
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: ValueListenableBuilder<double>(
        valueListenable: _dragDownOffset,
        builder: (context, ty, child) =>
            Transform.translate(offset: Offset(0.0, ty), child: child),
        child: Padding(
          key: const ValueKey<String>('home-target-constellation'),
          padding: const EdgeInsets.fromLTRB(
            SkyIslandTokens.composerHorizontalMargin,
            0.0,
            SkyIslandTokens.composerHorizontalMargin,
            SkyIslandTokens.spaceSm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header strip: Node selector pills + close / manage projects buoy.
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < widget.nodes.length; i++) ...[
                            if (i > 0)
                              const SizedBox(width: SkyIslandTokens.spaceXs),
                            _buildNodePill(palette, widget.nodes[i]),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (widget.onManageProjects != null) ...[
                    const SizedBox(width: SkyIslandTokens.spaceXs),
                    Semantics(
                      button: true,
                      label: 'Manage projects',
                      child: GestureDetector(
                        key: const ValueKey<String>(
                          'home-target-manage-projects-btn',
                        ),
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          unawaited(HapticFeedback.selectionClick());
                          widget.onClose();
                          widget.onManageProjects!();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          child: Icon(
                            Icons.create_new_folder_outlined,
                            size: 16,
                            color: palette.settingsAccent,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (installedAgents.length >= 2) ...[
                const SizedBox(height: SkyIslandTokens.spaceXs),
                _buildProviderCapsuleRow(
                  palette: palette,
                  node: node,
                  agents: installedAgents,
                  activeAgentId: activeAgent?.id,
                ),
              ],
              const SizedBox(height: SkyIslandTokens.spaceSm),
              // 2x2 progressive project fission shards.
              _buildProjectShardGrid(
                palette: palette,
                node: node,
                slots: slots,
                labelToProject: labelToProject,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNodePill(SkyIslandPalette palette, HubNodeInfo node) {
    final selected = node.nodeId == _selectedNodeId;
    final accent = isHomeLocalNode(node)
        ? palette.roomAccent
        : palette.studioAccent;
    final label = shortHomeNodeLabel(node);

    return Semantics(
      button: true,
      selected: selected,
      label: 'Target device $label',
      child: GestureDetector(
        key: ValueKey<String>('home-target-node-${node.nodeId}'),
        behavior: HitTestBehavior.opaque,
        onTap: !node.online
            ? null
            : () {
                if (_selectedNodeId == node.nodeId) return;
                unawaited(HapticFeedback.selectionClick());
                setState(() {
                  _selectedNodeId = node.nodeId;
                  _showAllProjects = false;
                });
              },
        child: SkyIslandSurface(
          altitude: selected
              ? SkyIslandAltitude.ephemeralFocus
              : SkyIslandAltitude.anchoredChrome,
          radius: SkyIslandTokens.radiusPocket,
          baseColor: selected
              ? (Color.lerp(palette.surfaceBase, accent, 0.16) ??
                    palette.surfaceBase)
              : palette.surfaceBase,
          accentColor: selected ? accent : palette.hairline,
          rimStrength: selected
              ? SkyIslandTokens.rimStrengthActive
              : SkyIslandTokens.rimStrengthSubtle,
          opacity: SkyIslandTokens.surfaceOpacityElevated,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusDot(
                color: node.online ? accent : palette.inkMuted,
                size: 5.5,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(
                  selected
                      ? accent
                      : (node.online ? palette.inkPrimary : palette.inkMuted),
                  size: SkyIslandTokens.textCaption,
                  weight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProviderCapsuleRow({
    required SkyIslandPalette palette,
    required HubNodeInfo node,
    required List<HubRemoteAgent> agents,
    required String? activeAgentId,
  }) {
    return SingleChildScrollView(
      key: ValueKey<String>('home-target-provider-row-${node.nodeId}'),
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < agents.length; i++) ...[
            if (i > 0) const SizedBox(width: SkyIslandTokens.spaceXs),
            _buildProviderPill(
              palette: palette,
              node: node,
              agent: agents[i],
              selected: agents[i].id == activeAgentId,
              selectable: node.online,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProviderPill({
    required SkyIslandPalette palette,
    required HubNodeInfo node,
    required HubRemoteAgent agent,
    required bool selected,
    required bool selectable,
  }) {
    final accent = widget.accentColor;
    final label = shortHomeAgentLabel(agent);

    return Semantics(
      button: true,
      selected: selected,
      enabled: selectable,
      label: 'Provider $label',
      child: GestureDetector(
        key: ValueKey<String>('home-target-provider-${node.nodeId}-${agent.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: !selectable
            ? null
            : () {
                unawaited(HapticFeedback.selectionClick());
                setState(() {
                  _localAgentByNode[node.nodeId] = agent.id;
                });
                widget.onSelectProvider?.call(node.nodeId, agent.id);
                final preserveProject =
                    widget.currentTarget != null &&
                    widget.currentTarget!.nodeId == node.nodeId;
                widget.onSelectTarget(
                  HomeOmnibarTarget(
                    nodeId: node.nodeId,
                    nodeName: shortHomeNodeLabel(node),
                    isLocal: isHomeLocalNode(node),
                    projectId: preserveProject
                        ? widget.currentTarget!.projectId
                        : null,
                    projectName: preserveProject
                        ? widget.currentTarget!.projectName
                        : null,
                    workspacePath: preserveProject
                        ? widget.currentTarget!.workspacePath
                        : null,
                    agentId: agent.id,
                    agentName: label,
                    showAgentInPlaceholder:
                        installedHomeNodeAgents(node).length >= 2,
                  ),
                );
              },
        child: SkyIslandSurface(
          altitude: selected
              ? SkyIslandAltitude.ephemeralFocus
              : SkyIslandAltitude.anchoredChrome,
          radius: SkyIslandTokens.composerPillRadius,
          baseColor: selected
              ? (Color.lerp(palette.surfaceBase, accent, 0.16) ??
                    palette.surfaceBase)
              : palette.surfaceBase,
          accentColor: selected ? accent : palette.hairline,
          rimStrength: selected
              ? SkyIslandTokens.rimStrengthActive
              : SkyIslandTokens.rimStrengthSubtle,
          opacity: SkyIslandTokens.surfaceOpacityElevated,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.bolt_rounded,
                size: 12.5,
                color: selected
                    ? accent
                    : (selectable ? palette.inkSecondary : palette.inkMuted),
              ),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160.0),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    selected
                        ? accent
                        : (selectable ? palette.inkPrimary : palette.inkMuted),
                    size: SkyIslandTokens.textMicro,
                    weight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProjectShardGrid({
    required SkyIslandPalette palette,
    required HubNodeInfo node,
    required List<SkyFissionSlot> slots,
    required Map<String, HubRemoteProject?> labelToProject,
  }) {
    final rows = <List<SkyFissionSlot>>[];
    for (var i = 0; i < slots.length; i += 2) {
      rows.add(
        slots.sublist(i, i + 2 > slots.length ? slots.length : i + 2),
      );
    }

    final maxGridHeight = (MediaQuery.sizeOf(context).height * 0.42).clamp(
      160.0,
      320.0,
    );

    return ConstrainedBox(
      key: _gridKey,
      constraints: BoxConstraints(maxHeight: maxGridHeight),
      child: SingleChildScrollView(
        key: const ValueKey<String>('home-target-project-grid-scroll'),
        controller: _gridScrollController,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var r = 0; r < rows.length; r++) ...[
              if (r > 0) const SizedBox(height: SkyIslandTokens.spaceXs),
              Row(
                children: [
                  for (var c = 0; c < rows[r].length; c++) ...[
                    if (c > 0) const SizedBox(width: SkyIslandTokens.spaceXs),
                    Expanded(
                      child: _buildProjectShard(
                        palette: palette,
                        node: node,
                        slot: rows[r][c],
                        project: labelToProject[rows[r][c].option],
                      ),
                    ),
                  ],
                  if (rows[r].length == 1)
                    const Expanded(child: SizedBox.shrink()),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildProjectShard({
    required SkyIslandPalette palette,
    required HubNodeInfo node,
    required SkyFissionSlot slot,
    required HubRemoteProject? project,
  }) {
    final isToggle = slot.isMoreToggle || slot.isLessToggle;
    final isSelected = slot.isSelected && !isToggle;
    final accent = isToggle ? palette.settingsAccent : widget.accentColor;

    final shardKey = isToggle
        ? ValueKey<String>(
            slot.isMoreToggle
                ? 'home-target-fission-more'
                : 'home-target-fission-less',
          )
        : ValueKey<String>(
            project == null
                ? 'home-target-project-${node.nodeId}-general'
                : 'home-target-project-${node.nodeId}-${project.id}',
          );

    return Semantics(
      button: true,
      selected: isSelected,
      label: slot.semanticLabel,
      child: GestureDetector(
        key: shardKey,
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (slot.isMoreToggle || slot.isLessToggle) {
            unawaited(HapticFeedback.selectionClick());
            setState(() => _showAllProjects = slot.isMoreToggle);
            return;
          }
          unawaited(HapticFeedback.mediumImpact());
          final installedAgents = installedHomeNodeAgents(node);
          final explicitAgentId = _localAgentByNode[node.nodeId];
          HubRemoteAgent? explicitAgent;
          if (explicitAgentId != null) {
            for (final candidate in installedAgents) {
              if (candidate.id == explicitAgentId) {
                explicitAgent = candidate;
                break;
              }
            }
          }
          widget.onSelectTarget(
            HomeOmnibarTarget(
              nodeId: node.nodeId,
              nodeName: shortHomeNodeLabel(node),
              isLocal: isHomeLocalNode(node),
              projectId: project?.id,
              projectName: project == null
                  ? null
                  : (project.displayName.trim().isNotEmpty
                        ? project.displayName.trim()
                        : project.rootPath),
              workspacePath: project?.rootPath,
              agentId: explicitAgent?.id,
              agentName: explicitAgent == null
                  ? null
                  : shortHomeAgentLabel(explicitAgent),
              showAgentInPlaceholder: installedAgents.length >= 2,
            ),
          );
          widget.onClose();
        },
        child: SkyIslandSurface(
          height: SkyIslandTokens.composerAttachShardHeight,
          altitude: isSelected
              ? SkyIslandAltitude.ephemeralFocus
              : SkyIslandAltitude.anchoredChrome,
          radius: SkyIslandTokens.composerAttachShardRadius,
          baseColor: isSelected
              ? (Color.lerp(palette.surfaceBase, accent, 0.18) ??
                    palette.surfaceBase)
              : palette.surfaceBase,
          accentColor: isSelected || isToggle ? accent : palette.hairline,
          rimStrength: isSelected
              ? SkyIslandTokens.rimStrengthActive
              : SkyIslandTokens.rimStrengthResting,
          opacity: SkyIslandTokens.surfaceOpacityElevated,
          padding: const EdgeInsets.symmetric(
            horizontal: SkyIslandTokens.spaceSm,
          ),
          child: Row(
            children: [
              Icon(
                isToggle
                    ? (slot.isMoreToggle
                          ? Icons.unfold_more_rounded
                          : Icons.unfold_less_rounded)
                    : project == null
                    ? Icons.auto_awesome_outlined
                    : Icons.folder_outlined,
                size: SkyIslandTokens.iconSizeMd,
                color: isSelected || isToggle ? accent : palette.inkMuted,
              ),
              const SizedBox(width: SkyIslandTokens.spaceXs),
              Expanded(
                child: Text(
                  slot.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    isSelected || isToggle ? accent : palette.inkPrimary,
                    size: SkyIslandTokens.textLabel,
                    weight: isSelected || isToggle
                        ? FontWeight.w700
                        : FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
