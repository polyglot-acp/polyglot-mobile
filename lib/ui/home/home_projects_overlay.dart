import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'home_session_models.dart';

/// Altitude-2 Sky Islands Project Management overlay (Baton 2).
///
/// Lists Phone local projects alongside Remote desktop projects:
/// - **Add Project** is supported on any online node where
///   `controller.canAddProject(nodeId)` is true (Phone uses embedded `acpd`
///   `projects.add` with optional folder creation inside the sandbox root;
///   Remote desktop uses `polyglot_add_project`).
/// - **Rename / Remove** are wired exclusively on online Remote desktop nodes
///   (`controller.supportsProjectRenameOrRemove(nodeId)`). Phone local nodes
///   fail closed transparently with a quiet capability caption.
final class HomeProjectsOverlay extends StatefulWidget {
  const HomeProjectsOverlay({
    super.key,
    required this.controller,
    required this.onClose,
    this.currentTarget,
    this.onSelectTarget,
  });

  final PdaController controller;
  final VoidCallback onClose;
  final HomeOmnibarTarget? currentTarget;
  final ValueChanged<HomeOmnibarTarget>? onSelectTarget;

  @override
  State<HomeProjectsOverlay> createState() => _HomeProjectsOverlayState();
}

final class _HomeProjectsOverlayState extends State<HomeProjectsOverlay> {
  String? _addingForNodeId;
  final TextEditingController _pathController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  bool _createIfMissing = true;
  bool _busy = false;
  String? _errorMessage;
  double _crownDragDy = 0.0;

  @override
  void dispose() {
    _pathController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  void _openAddForm(HubNodeInfo node) {
    final isLocal = isHomeLocalNode(node);
    final sandboxRoot = widget.controller.localWorkspacesRootPath;
    final defaultPath = isLocal && sandboxRoot.isNotEmpty
        ? '$sandboxRoot/new-project'
        : '';
    _pathController.text = defaultPath;
    _nameController.clear();
    setState(() {
      _addingForNodeId = node.nodeId;
      _createIfMissing = true;
      _errorMessage = null;
    });
  }

  void _closeAddForm() {
    setState(() {
      _addingForNodeId = null;
      _errorMessage = null;
    });
  }

  Future<void> _submitAddProject(HubNodeInfo node) async {
    if (_busy) return;
    final rawPath = _pathController.text.trim();
    final rawName = _nameController.text.trim();
    if (rawPath.isEmpty) {
      setState(() => _errorMessage = 'Enter a directory path.');
      return;
    }
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.controller.addProjectForNode(
        nodeId: node.nodeId,
        rootPath: rawPath,
        name: rawName.isEmpty ? null : rawName,
        createIfMissing: _createIfMissing,
      );
      if (!mounted) return;
      unawaited(HapticFeedback.mediumImpact());
      setState(() {
        _addingForNodeId = null;
        _errorMessage = null;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() => _errorMessage = '$err');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _promptRenameProject(
    HubNodeInfo node,
    HubRemoteProject project,
  ) async {
    if (_busy || !widget.controller.supportsProjectRenameOrRemove(node.nodeId)) {
      return;
    }
    final submitted = await showDialog<String>(
      context: context,
      builder: (_) => _RenameProjectDialog(initialName: project.displayName),
    );
    if (submitted == null || submitted.isEmpty || submitted == project.displayName) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.controller.renameProject(
        nodeId: node.nodeId,
        projectId: project.id,
        name: submitted,
      );
      if (mounted) unawaited(HapticFeedback.selectionClick());
    } catch (err) {
      if (mounted) setState(() => _errorMessage = '$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmRemoveProject(
    HubNodeInfo node,
    HubRemoteProject project,
  ) async {
    if (_busy || !widget.controller.supportsProjectRenameOrRemove(node.nodeId)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove project?'),
        content: Text(
          'Unregister "${project.displayName}" from ${shortHomeNodeLabel(node)}? '
          'Files on disk will not be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey<String>('home-project-remove-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.controller.removeProject(
        nodeId: node.nodeId,
        projectId: project.id,
      );
      if (mounted) unawaited(HapticFeedback.mediumImpact());
    } catch (err) {
      if (mounted) setState(() => _errorMessage = '$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final scrimColor = palette.isDark
        ? palette.shadowColor.withValues(
            alpha: SkyIslandTokens.settingsScrimAlphaDark,
          )
        : palette.surfaceRecessed.withValues(
            alpha: SkyIslandTokens.settingsScrimAlphaLight,
          );

    return Positioned.fill(
      child: Stack(
        key: const ValueKey<String>('home-projects-overlay'),
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey<String>('home-projects-scrim'),
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: ColoredBox(color: scrimColor),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                SkyIslandTokens.spaceLg,
                topInset + 10.0,
                SkyIslandTokens.spaceLg,
                bottomInset + 20.0,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440.0),
                child: ListenableBuilder(
                  listenable: widget.controller.nodesListenable,
                  builder: (context, _) {
                    final nodes = widget.controller.nodes;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: _buildCrown(palette)),
                        const SizedBox(height: SkyIslandTokens.spaceMd),
                        if (_errorMessage != null) ...[
                          SkyIslandSurface(
                            altitude: SkyIslandAltitude.ephemeralFocus,
                            radius: SkyIslandTokens.radiusPocket,
                            accentColor: palette.dangerAccent,
                            opacity: SkyIslandTokens.surfaceOpacityElevated,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Text(
                              _errorMessage!,
                              key: const ValueKey<String>(
                                'home-projects-error-banner',
                              ),
                              style: SkyIslandTokens.monoStyle(
                                palette.dangerAccent,
                                size: SkyIslandTokens.textCaption,
                              ),
                            ),
                          ),
                          const SizedBox(height: SkyIslandTokens.spaceSm),
                        ],
                        Flexible(
                          child: nodes.isEmpty
                              ? _buildEmptyNodesCard(palette)
                              : SingleChildScrollView(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (var i = 0; i < nodes.length; i++) ...[
                                        if (i > 0)
                                          const SizedBox(
                                            height: SkyIslandTokens.spaceMd,
                                          ),
                                        _buildNodeProjectsIsland(
                                          palette,
                                          nodes[i],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCrown(SkyIslandPalette palette) {
    return Semantics(
      button: true,
      label: 'Close Projects',
      child: GestureDetector(
        key: const ValueKey<String>('home-projects-close-crown'),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          unawaited(HapticFeedback.selectionClick());
          widget.onClose();
        },
        onVerticalDragStart: (_) => _crownDragDy = 0.0,
        onVerticalDragUpdate: (details) => _crownDragDy += details.delta.dy,
        onVerticalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0.0;
          if (_crownDragDy >= 32.0 || velocity > 180.0) {
            unawaited(HapticFeedback.selectionClick());
            widget.onClose();
          }
          _crownDragDy = 0.0;
        },
        onVerticalDragCancel: () => _crownDragDy = 0.0,
        child: SkyIslandSurface(
          width: SkyIslandTokens.crownExpandedWidth,
          height: SkyIslandTokens.crownRestHeight,
          padding: const EdgeInsets.symmetric(
            horizontal: SkyIslandTokens.spaceMd,
          ),
          accentColor: palette.settingsAccent,
          altitude: SkyIslandAltitude.ephemeralFocus,
          radius: SkyIslandTokens.radiusPocket,
          rimStrength: SkyIslandTokens.rimStrengthHero,
          opacity: SkyIslandTokens.surfaceOpacityHero,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.folder_outlined,
                size: SkyIslandTokens.iconSizeMd,
                color: palette.settingsAccent,
              ),
              const SizedBox(width: SkyIslandTokens.spaceXs),
              Text(
                'PROJECTS',
                style: SkyIslandTokens.monoStyle(
                  palette.inkPrimary,
                  size: SkyIslandTokens.textLabel,
                  weight: FontWeight.w600,
                  letterSpacing: SkyIslandTokens.letterSpacingKicker,
                ),
              ),
              const SizedBox(width: SkyIslandTokens.spaceXs),
              Icon(
                Icons.close_rounded,
                size: SkyIslandTokens.iconSizeMd,
                color: palette.inkSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyNodesCard(SkyIslandPalette palette) {
    return SkyIslandSurface(
      altitude: SkyIslandAltitude.ephemeralFocus,
      radius: SkyIslandTokens.radiusHero,
      accentColor: palette.settingsAccent,
      opacity: SkyIslandTokens.surfaceOpacityHero,
      padding: const EdgeInsets.all(16),
      child: Text(
        'No devices connected yet. Pair a Desktop node or enable the on-device runtime to manage projects.',
        style: PolyglotTypography.body(palette.inkSecondary, size: 13),
      ),
    );
  }

  Widget _buildNodeProjectsIsland(
    SkyIslandPalette palette,
    HubNodeInfo node,
  ) {
    final isLocal = isHomeLocalNode(node);
    final canAdd = widget.controller.canAddProject(node.nodeId);
    final canMutate = widget.controller.supportsProjectRenameOrRemove(
      node.nodeId,
    );
    final isAdding = _addingForNodeId == node.nodeId;
    final nodeLabel = shortHomeNodeLabel(node);

    return SkyIslandSurface(
      key: ValueKey<String>('home-projects-node-${node.nodeId}'),
      altitude: SkyIslandAltitude.ephemeralFocus,
      radius: SkyIslandTokens.radiusHero,
      accentColor: isLocal ? palette.roomAccent : palette.studioAccent,
      opacity: SkyIslandTokens.surfaceOpacityElevated,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              StatusDot(
                color: node.online
                    ? (isLocal ? palette.roomAccent : palette.studioAccent)
                    : palette.inkMuted,
                size: 6.0,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      nodeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SkyIslandTokens.monoStyle(
                        palette.inkPrimary,
                        size: SkyIslandTokens.textBody,
                        weight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      isLocal
                          ? 'On-device · add-only on phone'
                          : (node.online ? 'Desktop · full sync' : 'Offline'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SkyIslandTokens.monoStyle(
                        palette.inkMuted,
                        size: SkyIslandTokens.textMicro,
                      ),
                    ),
                  ],
                ),
              ),
              if (canAdd)
                TextButton.icon(
                  key: ValueKey<String>('home-projects-add-btn-${node.nodeId}'),
                  onPressed: _busy
                      ? null
                      : () => isAdding ? _closeAddForm() : _openAddForm(node),
                  icon: Icon(
                    isAdding ? Icons.close_rounded : Icons.add_rounded,
                    size: 16,
                  ),
                  label: Text(isAdding ? 'Cancel' : 'Add'),
                ),
            ],
          ),
          if (isAdding) ...[
            const SizedBox(height: 10),
            _buildAddForm(palette, node),
          ],
          const SizedBox(height: 8),
          if (node.projects.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'No registered projects yet.',
                style: PolyglotTypography.body(palette.inkMuted, size: 12.5),
              ),
            )
          else
            for (var i = 0; i < node.projects.length; i++)
              _buildProjectRow(
                palette,
                node: node,
                project: node.projects[i],
                canMutate: canMutate,
                showDivider: i < node.projects.length - 1,
              ),
        ],
      ),
    );
  }

  Widget _buildAddForm(SkyIslandPalette palette, HubNodeInfo node) {
    return Container(
      key: ValueKey<String>('home-projects-add-form-${node.nodeId}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.surfaceRecessed.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey<String>('home-projects-path-field'),
            controller: _pathController,
            style: PolyglotTypography.mono(palette.inkPrimary, size: 12.5),
            decoration: const InputDecoration(
              labelText: 'Directory path',
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey<String>('home-projects-name-field'),
            controller: _nameController,
            style: PolyglotTypography.body(palette.inkPrimary, size: 13),
            decoration: const InputDecoration(
              labelText: 'Display name (optional)',
              isDense: true,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: _busy
                      ? null
                      : () =>
                            setState(() => _createIfMissing = !_createIfMissing),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _createIfMissing,
                        onChanged: _busy
                            ? null
                            : (v) => setState(
                                () => _createIfMissing = v ?? true,
                              ),
                        visualDensity: VisualDensity.compact,
                      ),
                      Flexible(
                        child: Text(
                          'Create if missing',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            palette.inkSecondary,
                            size: 11.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              FilledButton(
                key: const ValueKey<String>('home-projects-submit-btn'),
                onPressed: _busy ? null : () => unawaited(_submitAddProject(node)),
                child: Text(_busy ? 'Adding…' : 'Register'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProjectRow(
    SkyIslandPalette palette, {
    required HubNodeInfo node,
    required HubRemoteProject project,
    required bool canMutate,
    required bool showDivider,
  }) {
    final title = project.displayName.trim().isNotEmpty
        ? project.displayName.trim()
        : project.rootPath;

    return Container(
      key: ValueKey<String>('home-project-row-${node.nodeId}-${project.id}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: showDivider
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: palette.hairline.withValues(alpha: 0.45),
                  width: 0.5,
                ),
              ),
            )
          : null,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onSelectTarget == null || !node.online
                  ? null
                  : () {
                      final activeAgent = resolveHomeNodeAgent(
                        node,
                        selectedAgentId:
                            widget.currentTarget?.nodeId == node.nodeId
                            ? widget.currentTarget?.agentId
                            : null,
                        preferredAgentId: widget.controller
                            .preferredAgentForNode(node.nodeId),
                      );
                      widget.onSelectTarget!(
                        HomeOmnibarTarget(
                          nodeId: node.nodeId,
                          nodeName: shortHomeNodeLabel(node),
                          isLocal: isHomeLocalNode(node),
                          projectId: project.id,
                          projectName: title,
                          workspacePath: project.rootPath,
                          agentId: activeAgent?.id,
                          agentName: activeAgent == null
                              ? null
                              : shortHomeAgentLabel(activeAgent),
                          showAgentInPlaceholder: node.agents.length > 1,
                        ),
                      );
                      widget.onClose();
                    },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      palette.inkPrimary,
                      size: 13.5,
                    ).copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    project.rootPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(
                      palette.inkMuted,
                      size: SkyIslandTokens.textMicro,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (canMutate) ...[
            IconButton(
              key: ValueKey<String>(
                'home-project-rename-${node.nodeId}-${project.id}',
              ),
              tooltip: 'Rename project',
              visualDensity: VisualDensity.compact,
              onPressed: _busy
                  ? null
                  : () => unawaited(_promptRenameProject(node, project)),
              icon: Icon(
                Icons.edit_outlined,
                size: 16,
                color: palette.inkSecondary,
              ),
            ),
            IconButton(
              key: ValueKey<String>(
                'home-project-remove-${node.nodeId}-${project.id}',
              ),
              tooltip: 'Remove project',
              visualDensity: VisualDensity.compact,
              onPressed: _busy
                  ? null
                  : () => unawaited(_confirmRemoveProject(node, project)),
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 16,
                color: palette.dangerAccent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Stateful rename dialog owning its [TextEditingController] lifecycle across
/// the dialog route's reverse exit fade transition.
final class _RenameProjectDialog extends StatefulWidget {
  const _RenameProjectDialog({required this.initialName});

  final String initialName;

  @override
  State<_RenameProjectDialog> createState() => _RenameProjectDialogState();
}

final class _RenameProjectDialogState extends State<_RenameProjectDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename project'),
      content: TextField(
        key: const ValueKey<String>('home-project-rename-field'),
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'Project display name'),
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
      actions: [
        TextButton(
          key: const ValueKey<String>('home-project-rename-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('home-project-rename-confirm'),
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
