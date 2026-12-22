import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../project_folder_groups.dart';
import 'aerospace_controls.dart';
import 'aerospace_sheet.dart';

/// Opens an Aerospace bottom sheet to configure and start a new session on
/// [node].
Future<HubRemoteSession?> showCreateSessionSheet(
  BuildContext context, {
  required PdaController controller,
  required HubNodeInfo node,
  HubRemoteProject? initialProject,
  String? initialWorkspacePath,
  bool startInGeneral = false,
}) {
  return showAerospaceSheet<HubRemoteSession>(
    context: context,
    builder: (_) => _CreateSessionSheet(
      controller: controller,
      node: node,
      initialProject: initialProject,
      initialWorkspacePath: initialWorkspacePath,
      startInGeneral: startInGeneral,
    ),
  );
}

final class _WorkspaceOption {
  const _WorkspaceOption({
    required this.key,
    required this.label,
    this.projectId,
    this.workspacePath,
  });

  final String key;
  final String label;
  final String? projectId;
  final String? workspacePath;
}

final class _CreateSessionSheet extends StatefulWidget {
  const _CreateSessionSheet({
    required this.controller,
    required this.node,
    this.initialProject,
    this.initialWorkspacePath,
    this.startInGeneral = false,
  });

  final PdaController controller;
  final HubNodeInfo node;
  final HubRemoteProject? initialProject;
  final String? initialWorkspacePath;
  final bool startInGeneral;

  @override
  State<_CreateSessionSheet> createState() => _CreateSessionSheetState();
}

final class _CreateSessionSheetState extends State<_CreateSessionSheet> {
  static const String _generalOptionKey = '__general__';

  late final List<HubRemoteAgent> _agents;
  late final List<_WorkspaceOption> _workspaceOptions;
  String? _selectedAgentId;
  String? _selectedModelId;
  String? _selectedThoughtLevel;
  String? _selectedWorkspaceKey;
  bool _bypassPermissions = false;
  bool _submitting = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    final installed = widget.node.agents.where((a) => a.installed).toList();
    _agents = installed.isNotEmpty ? installed : widget.node.agents;
    _selectedAgentId = _agents.isNotEmpty ? _agents.first.id : null;
    _syncCachedConfigDefaults(_selectedAgentId);

    final options = <_WorkspaceOption>[];
    String? preselectedKey;

    for (final project in widget.node.projects) {
      final label = project.displayName.trim().isNotEmpty
          ? project.displayName.trim()
          : formatCrossPlatformWorkspaceName(project.rootPath);
      final key = 'proj:${project.id}';
      options.add(
        _WorkspaceOption(
          key: key,
          label: label.isNotEmpty ? label : 'Project',
          projectId: project.id,
          workspacePath: project.rootPath,
        ),
      );
      if (widget.initialProject != null &&
          widget.initialProject!.id == project.id) {
        preselectedKey = key;
      }
    }

    final customPath = widget.initialWorkspacePath?.trim() ?? '';
    if (!widget.startInGeneral &&
        preselectedKey == null &&
        customPath.isNotEmpty &&
        !isScratchOrEmptyWorkspacePath(customPath)) {
      final normCustom = normalizeCrossPlatformPath(customPath);
      for (final opt in options) {
        if (opt.workspacePath != null &&
            normalizeCrossPlatformPath(opt.workspacePath!) == normCustom) {
          preselectedKey = opt.key;
          break;
        }
      }
      if (preselectedKey == null) {
        final key = 'ws:$normCustom';
        final label = formatCrossPlatformWorkspaceName(customPath);
        options.insert(
          0,
          _WorkspaceOption(
            key: key,
            label: label.isNotEmpty ? label : customPath,
            workspacePath: customPath,
          ),
        );
        preselectedKey = key;
      }
    }

    if (options.isNotEmpty) {
      options.add(
        const _WorkspaceOption(
          key: _generalOptionKey,
          label: 'General (No workspace)',
        ),
      );
    }

    _workspaceOptions = List<_WorkspaceOption>.unmodifiable(options);
    if (widget.startInGeneral) {
      _selectedWorkspaceKey = options.isNotEmpty ? _generalOptionKey : null;
    } else if (preselectedKey != null) {
      _selectedWorkspaceKey = preselectedKey;
    } else if (options.isNotEmpty) {
      _selectedWorkspaceKey = options.first.key;
    }
  }

  HubRemoteConfigOption? _cachedOptionFor(
    String? agentId,
    bool Function(HubRemoteConfigOption) predicate,
  ) {
    if (agentId == null || agentId.isEmpty) return null;
    final opts = widget.controller.cachedConfigOptionsForAgent(
      widget.node.nodeId,
      agentId,
    );
    for (final opt in opts) {
      if (predicate(opt)) return opt;
    }
    return null;
  }

  HubRemoteConfigOption? _modelOptionFor(String? agentId) => _cachedOptionFor(
    agentId,
    (opt) => opt.category == 'model' || opt.id == 'model',
  );

  HubRemoteConfigOption? _thoughtOptionFor(String? agentId) => _cachedOptionFor(
    agentId,
    (opt) {
      final id = opt.id.toLowerCase();
      return opt.category == 'thought_level' ||
          id.contains('thought') ||
          id.contains('reason') ||
          id.contains('effort');
    },
  );

  void _syncCachedConfigDefaults(String? agentId) {
    final modelOpt = _modelOptionFor(agentId);
    _selectedModelId = (modelOpt != null && modelOpt.options.isNotEmpty)
        ? (modelOpt.currentValue.isNotEmpty
              ? modelOpt.currentValue
              : modelOpt.options.first.value)
        : null;
    final thoughtOpt = _thoughtOptionFor(agentId);
    _selectedThoughtLevel =
        (thoughtOpt != null && thoughtOpt.options.isNotEmpty)
        ? (thoughtOpt.currentValue.isNotEmpty
              ? thoughtOpt.currentValue
              : thoughtOpt.options.first.value)
        : null;
  }

  _WorkspaceOption? get _selectedWorkspace {
    final key = _selectedWorkspaceKey;
    if (key == null) return null;
    for (final opt in _workspaceOptions) {
      if (opt.key == key) return opt;
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    final workspace = _selectedWorkspace;
    try {
      final created = await widget.controller.createRemoteSession(
        nodeId: widget.node.nodeId,
        agentId: _selectedAgentId,
        projectId: workspace?.projectId,
        workspacePath: workspace?.workspacePath,
        modelId: _selectedModelId,
        thoughtLevel: _selectedThoughtLevel,
        bypassPermissions: _bypassPermissions,
      );
      if (mounted) {
        Navigator.of(context).pop(created);
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _submitError = err.toString();
        });
      }
    }
  }

  InputDecoration _fieldDecoration(PolyglotColors colors, {String? hint}) =>
      InputDecoration(
        hintText: hint,
        hintStyle: PolyglotTypography.body(colors.textMuted, size: 13.5),
        filled: true,
        fillColor: colors.bgSubtle,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide(color: colors.accentPrimary),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final modelOpt = _modelOptionFor(_selectedAgentId);
    final thoughtOpt = _thoughtOptionFor(_selectedAgentId);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, 10, 18, 22 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AerospaceSheetHandle(),
            Text(
              'New Session on ${widget.node.name}',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
            const SizedBox(height: 16),
            if (_agents.isNotEmpty) ...[
              Text(
                'Provider',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final agent in _agents)
                    AerospacePillOption(
                      label: agent.name,
                      selected: _selectedAgentId == agent.id,
                      onTap: () => setState(() {
                        _selectedAgentId = agent.id;
                        _syncCachedConfigDefaults(agent.id);
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (modelOpt != null && modelOpt.options.isNotEmpty) ...[
              Text(
                modelOpt.name.isNotEmpty ? modelOpt.name : 'Model',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final choice in modelOpt.options)
                    AerospacePillOption(
                      key: ValueKey<String>(
                        'create-session-model-${choice.value}',
                      ),
                      label: choice.name,
                      selected: _selectedModelId == choice.value,
                      onTap: () =>
                          setState(() => _selectedModelId = choice.value),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (thoughtOpt != null && thoughtOpt.options.isNotEmpty) ...[
              Text(
                thoughtOpt.name.isNotEmpty ? thoughtOpt.name : 'Reasoning',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final choice in thoughtOpt.options)
                    AerospacePillOption(
                      key: ValueKey<String>(
                        'create-session-thought-${choice.value}',
                      ),
                      label: choice.name,
                      selected: _selectedThoughtLevel == choice.value,
                      onTap: () =>
                          setState(() => _selectedThoughtLevel = choice.value),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            Text(
              'Permission Mode',
              style: PolyglotTypography.uiLabel(colors.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AerospacePillOption(
                  key: const ValueKey<String>('create-session-perm-ask'),
                  label: 'Ask Permissions',
                  selected: !_bypassPermissions,
                  onTap: () => setState(() => _bypassPermissions = false),
                ),
                AerospacePillOption(
                  key: const ValueKey<String>('create-session-perm-bypass'),
                  label: '⚡ Bypass Permissions',
                  selected: _bypassPermissions,
                  onTap: () => setState(() => _bypassPermissions = true),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Switch model, reasoning effort, or permission mode anytime above the chat input.',
              style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
            ),
            const SizedBox(height: 16),
            if (_workspaceOptions.isNotEmpty) ...[
              Text(
                'Workspace',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: const ValueKey<String>('create-session-workspace-field'),
                initialValue: _selectedWorkspaceKey,
                dropdownColor: colors.bgElevated,
                decoration: _fieldDecoration(colors),
                items: [
                  for (final opt in _workspaceOptions)
                    DropdownMenuItem<String>(
                      value: opt.key,
                      child: Text(
                        opt.label,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          colors.textPrimary,
                          size: 13.5,
                        ),
                      ),
                    ),
                ],
                onChanged: (val) =>
                    setState(() => _selectedWorkspaceKey = val),
              ),
              const SizedBox(height: 16),
            ],
            if (_submitError != null) ...[
              const SizedBox(height: 6),
              Text(
                _submitError!,
                style: PolyglotTypography.uiLabel(
                  colors.statusDanger,
                  size: 12,
                ),
              ),
            ],
            const SizedBox(height: 4),
            FilledButton(
              onPressed: _submitting ? null : _submit,
              style: FilledButton.styleFrom(
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _submitting
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.accentOnPrimary,
                      ),
                    )
                  : const Text('Start Chat'),
            ),
          ],
        ),
      ),
    );
  }
}
