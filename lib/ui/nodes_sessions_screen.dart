import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_controller.dart';
import 'chat_screen.dart';

/// Main Mission Control screen listing online Cloud Sandbox and Desktop Nodes
/// and their active remote sessions.
final class NodesSessionsScreen extends StatelessWidget {
  const NodesSessionsScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final colors = context.colors;
    final state = controller.connectionState;
    final nodes = controller.nodes;
    final statusColor = switch (state) {
      HubRelayConnectionState.connected => colors.statusOk,
      HubRelayConnectionState.connecting => colors.accentSecondary,
      HubRelayConnectionState.error => colors.statusDanger,
      HubRelayConnectionState.disconnected => colors.textMuted,
    };
    final statusLabel = switch (state) {
      HubRelayConnectionState.connected => 'Connected',
      HubRelayConnectionState.connecting => 'Connecting…',
      HubRelayConnectionState.error => 'Reconnecting',
      HubRelayConnectionState.disconnected => 'Offline',
    };

    return Scaffold(
      backgroundColor: colors.bgCanvas,
      appBar: AppBar(
        backgroundColor: colors.bgCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Polyglot PDA',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
            Row(
              children: [
                StatusDot(
                  color: statusColor,
                  size: 6,
                  pulsing: state == HubRelayConnectionState.connecting,
                ),
                const SizedBox(width: 6),
                Text(
                  '$statusLabel · ${nodes.length} node${nodes.length == 1 ? '' : 's'}',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 10.5,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh nodes',
            icon: Icon(Icons.refresh_rounded, color: colors.textSecondary),
            onPressed: () => unawaited(controller.refreshNodes()),
          ),
          IconButton(
            tooltip: 'Settings',
            icon: Icon(Icons.tune_rounded, color: colors.textSecondary),
            onPressed: () => _showSettingsSheet(context),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          if (state != HubRelayConnectionState.connected)
            _buildConnectionBanner(context),
          Expanded(
            child: RefreshIndicator(
              color: colors.accentPrimary,
              backgroundColor: colors.bgElevated,
              onRefresh: () async {
                if (!controller.isConnected) {
                  await controller.connect();
                } else {
                  await controller.refreshNodes();
                }
              },
              child: nodes.isEmpty
                  ? _buildEmptyState(context)
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                      itemCount: nodes.length,
                      itemBuilder: (context, index) =>
                          _buildNodeSection(context, nodes[index]),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectionBanner(BuildContext context) {
    final colors = context.colors;
    final error = controller.connectionError;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: controller.connectionState == HubRelayConnectionState.error
              ? colors.statusDanger
              : colors.borderSubtle,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              error != null && error.isNotEmpty
                  ? error
                  : 'Waiting for Relay Hub connection…',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(colors.textSecondary, size: 12),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => unawaited(controller.connect()),
            child: Text(
              'Reconnect',
              style: PolyglotTypography.uiLabel(
                colors.accentPrimary,
                size: 12,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final colors = context.colors;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 64),
      children: [
        Icon(Icons.hub_outlined, size: 42, color: colors.textMuted),
        const SizedBox(height: 14),
        Text(
          'No online nodes yet',
          textAlign: TextAlign.center,
          style: PolyglotTypography.displayTitle(colors.textPrimary),
        ),
        const SizedBox(height: 8),
        Text(
          'Bring a Cloud Sandbox or Desktop Polyglot Node online on this Relay Hub, then pull down to refresh.',
          textAlign: TextAlign.center,
          style: PolyglotTypography.body(colors.textSecondary, size: 14),
        ),
      ],
    );
  }

  Widget _buildNodeSection(BuildContext context, HubNodeInfo node) {
    final colors = context.colors;
    final isCloud = node.kind.toLowerCase() == 'cloud';

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
            child: Row(
              children: [
                StatusDot(
                  color: node.online ? colors.statusOk : colors.textMuted,
                  size: 7,
                  glow: node.online,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 14,
                          weight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '${isCloud ? 'Cloud Node' : 'Desktop Node'}${node.platform.isNotEmpty ? ' · ${node.platform}' : ''}',
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (node.pendingApprovalCount > 0) ...[
                  KbdBadge(
                    label: '${node.pendingApprovalCount} approval',
                    highlight: true,
                  ),
                  const SizedBox(width: 8),
                ],
                PolyglotChip(
                  onTap: node.online
                      ? () => _showCreateSessionSheet(context, node)
                      : null,
                  backgroundColor: colors.bgAccentSubtle,
                  borderColor: colors.accentPrimary.withValues(alpha: 0.45),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text(
                    '+ New',
                    style: PolyglotTypography.monoBadge(
                      colors.accentPrimary,
                      size: 11,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (node.sessions.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.borderSubtle),
              ),
              child: Text(
                'No active sessions on this node. Tap + New to start one.',
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 12.5),
              ),
            )
          else
            for (final session in node.sessions)
              _buildSessionCard(context, node, session),
        ],
      ),
    );
  }

  Widget _buildSessionCard(
    BuildContext context,
    HubNodeInfo node,
    HubRemoteSession session,
  ) {
    final colors = context.colors;
    final isRunning =
        session.status == 'running' || session.status == 'connecting';
    final needsAction =
        session.hasPendingPermission ||
        session.hasPendingQuestion ||
        session.status == 'needsPermission' ||
        session.status == 'needs_permission';
    final dotColor = needsAction
        ? colors.accentPrimary
        : isRunning
        ? colors.accentSecondary
        : session.status == 'error'
        ? colors.statusDanger
        : colors.statusOk;
    final workspaceLabel = session.workspacePath.trim().isNotEmpty
        ? p.basename(session.workspacePath.trim())
        : null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(13),
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: () => _openSession(context, node.nodeId, session.id),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: needsAction ? colors.accentPrimary : colors.borderSubtle,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    StatusDot(
                      color: dotColor,
                      size: 7,
                      pulsing: isRunning || needsAction,
                      glow: isRunning || needsAction,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        session.title.trim().isEmpty
                            ? 'Untitled session'
                            : session.title.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          colors.textPrimary,
                          size: 14.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colors.textMuted,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (session.agentId.isNotEmpty)
                      KbdBadge(label: session.agentId),
                    if (session.currentModelLabel != null &&
                        session.currentModelLabel!.isNotEmpty)
                      KbdBadge(label: session.currentModelLabel!),
                    if (workspaceLabel != null && workspaceLabel.isNotEmpty)
                      KbdBadge(label: workspaceLabel),
                    if (needsAction)
                      const KbdBadge(label: 'Needs approval', highlight: true),
                    KbdBadge(label: '${session.entryCount} msgs'),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openSession(BuildContext context, String nodeId, String sessionId) {
    controller.subscribeSession(nodeId, sessionId);
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            controller: controller,
            nodeId: nodeId,
            sessionId: sessionId,
          ),
        ),
      ),
    );
  }

  Future<void> _showCreateSessionSheet(
    BuildContext context,
    HubNodeInfo node,
  ) async {
    final colors = context.colors;
    final created = await showModalBottomSheet<HubRemoteSession>(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _CreateSessionSheet(
        controller: controller,
        node: node,
      ),
    );
    if (created != null && context.mounted) {
      _openSession(context, node.nodeId, created.id);
    }
  }

  void _showSettingsSheet(BuildContext context) {
    final colors = context.colors;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: colors.bgElevated,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        builder: (sheetCtx) => ListenableBuilder(
          listenable: controller,
          builder: (sheetCtx, _) {
            final c = sheetCtx.colors;
            final s = controller.settings;
            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'PDA Settings',
                      style: PolyglotTypography.displayTitle(c.textPrimary),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${s.deviceName} · ${s.serverUrl}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        c.textMuted,
                        size: 11,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Theme',
                      style: PolyglotTypography.uiLabel(c.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'dark', label: Text('Deep Field')),
                        ButtonSegment(
                          value: 'light',
                          label: Text('Flight Manual'),
                        ),
                        ButtonSegment(value: 'system', label: Text('System')),
                      ],
                      selected: <String>{s.themeMode},
                      onSelectionChanged: (values) {
                        unawaited(controller.setThemeMode(values.first));
                      },
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Accent',
                      style: PolyglotTypography.uiLabel(c.textSecondary),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        for (final preset in AccentPreset.all)
                          ChoiceChip(
                            label: Text(preset.name),
                            selected: s.accentId == preset.id,
                            selectedColor: c.bgAccentSubtle,
                            onSelected: (_) =>
                                unawaited(controller.setAccentId(preset.id)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              unawaited(controller.connect());
                            },
                            child: const Text('Reconnect'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.statusDanger,
                              side: BorderSide(color: c.statusDanger),
                            ),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              unawaited(controller.unpair());
                            },
                            child: const Text('Unpair'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        showLicensePage(
                          context: context,
                          applicationName: 'Polyglot PDA',
                          applicationVersion: '0.1.0',
                        );
                      },
                      child: Text(
                        'Open-source licenses',
                        style: PolyglotTypography.uiLabel(c.textMuted),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

final class _CreateSessionSheet extends StatefulWidget {
  const _CreateSessionSheet({
    required this.controller,
    required this.node,
  });

  final PdaController controller;
  final HubNodeInfo node;

  @override
  State<_CreateSessionSheet> createState() => _CreateSessionSheetState();
}

final class _CreateSessionSheetState extends State<_CreateSessionSheet> {
  final TextEditingController _titleController = TextEditingController();
  late final List<HubRemoteAgent> _agents;
  String? _selectedAgentId;
  HubRemoteProject? _selectedProject;
  bool _submitting = false;
  String? _submitError;

  @override
  void initState() {
    super.initState();
    final installed = widget.node.agents.where((a) => a.installed).toList();
    _agents = installed.isNotEmpty ? installed : widget.node.agents;
    _selectedAgentId = _agents.isNotEmpty ? _agents.first.id : null;
    _selectedProject =
        widget.node.projects.isNotEmpty ? widget.node.projects.first : null;
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    try {
      final created = await widget.controller.createRemoteSession(
        nodeId: widget.node.nodeId,
        agentId: _selectedAgentId,
        projectId: _selectedProject?.id,
        workspacePath: _selectedProject?.rootPath,
        title: _titleController.text.trim().isEmpty
            ? null
            : _titleController.text.trim(),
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

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, 16, 18, 20 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'New Session on ${widget.node.name}',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
            const SizedBox(height: 14),
            if (_agents.isNotEmpty) ...[
              Text(
                'Agent',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final agent in _agents)
                    ChoiceChip(
                      label: Text(agent.name),
                      selected: _selectedAgentId == agent.id,
                      selectedColor: colors.bgAccentSubtle,
                      labelStyle: PolyglotTypography.uiLabel(
                        _selectedAgentId == agent.id
                            ? colors.accentPrimary
                            : colors.textSecondary,
                      ),
                      onSelected: (_) =>
                          setState(() => _selectedAgentId = agent.id),
                    ),
                ],
              ),
              const SizedBox(height: 14),
            ],
            if (widget.node.projects.isNotEmpty) ...[
              Text(
                'Workspace',
                style: PolyglotTypography.uiLabel(colors.textSecondary),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<HubRemoteProject>(
                initialValue: _selectedProject,
                dropdownColor: colors.bgElevated,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: colors.bgSubtle,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colors.borderSubtle),
                  ),
                ),
                items: [
                  for (final project in widget.node.projects)
                    DropdownMenuItem(
                      value: project,
                      child: Text(
                        project.displayName.isNotEmpty
                            ? project.displayName
                            : project.rootPath,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          colors.textPrimary,
                          size: 13.5,
                        ),
                      ),
                    ),
                ],
                onChanged: (val) => setState(() => _selectedProject = val),
              ),
              const SizedBox(height: 14),
            ],
            TextField(
              controller: _titleController,
              style: PolyglotTypography.body(colors.textPrimary, size: 14),
              decoration: InputDecoration(
                labelText: 'Session title (optional)',
                labelStyle: PolyglotTypography.uiLabel(colors.textMuted),
                filled: true,
                fillColor: colors.bgSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: colors.borderSubtle),
                ),
              ),
            ),
            if (_submitError != null) ...[
              const SizedBox(height: 10),
              Text(
                _submitError!,
                style: PolyglotTypography.uiLabel(
                  colors.statusDanger,
                  size: 12,
                ),
              ),
            ],
            const SizedBox(height: 16),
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
                  : const Text('Start Remote Session'),
            ),
          ],
        ),
      ),
    );
  }
}
