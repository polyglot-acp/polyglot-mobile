import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../widgets/aerospace_controls.dart';

/// Selection returned by [showSwitchProviderSheet].
@immutable
final class PdaProviderSwitchSelection {
  const PdaProviderSwitchSelection({
    required this.agentId,
    required this.agentName,
    this.modelId,
    this.modelLabel,
  });

  final String agentId;
  final String agentName;
  final String? modelId;
  final String? modelLabel;
}

/// Opens an Aerospace modal bottom sheet to switch the active ACP provider
/// (and optionally choose a starting model) in-thread.
Future<PdaProviderSwitchSelection?> showSwitchProviderSheet(
  BuildContext context, {
  required PdaController controller,
  required String nodeId,
  required String currentAgentId,
}) {
  final colors = context.colors;
  return showModalBottomSheet<PdaProviderSwitchSelection>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.84,
    ),
    backgroundColor: colors.bgElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _SwitchProviderSheet(
      controller: controller,
      nodeId: nodeId,
      currentAgentId: currentAgentId,
    ),
  );
}

final class _SwitchProviderSheet extends StatefulWidget {
  const _SwitchProviderSheet({
    required this.controller,
    required this.nodeId,
    required this.currentAgentId,
  });

  final PdaController controller;
  final String nodeId;
  final String currentAgentId;

  @override
  State<_SwitchProviderSheet> createState() => _SwitchProviderSheetState();
}

final class _SwitchProviderSheetState extends State<_SwitchProviderSheet> {
  late final List<HubRemoteAgent> _agents;
  String? _selectedAgentId;
  String? _selectedModelId;

  @override
  void initState() {
    super.initState();
    _agents = widget.controller.agentsForNode(widget.nodeId);
    // Prefer selecting an installed provider other than the current one, or
    // fall back to current if only one provider is installed.
    HubRemoteAgent? initial;
    for (final agent in _agents) {
      if (agent.installed && agent.id != widget.currentAgentId) {
        initial = agent;
        break;
      }
    }
    initial ??= _agents.where((a) => a.installed).firstOrNull;
    initial ??= _agents.firstOrNull;
    _selectedAgentId = initial?.id;
    _syncDefaultModelFor(_selectedAgentId);
  }

  HubRemoteConfigOption? _modelOptionFor(String? agentId) {
    if (agentId == null || agentId.isEmpty) return null;
    final options = widget.controller.cachedConfigOptionsForAgent(
      widget.nodeId,
      agentId,
    );
    for (final opt in options) {
      if (opt.category == 'model' || opt.id == 'model') {
        return opt;
      }
    }
    return null;
  }

  void _syncDefaultModelFor(String? agentId) {
    final modelOpt = _modelOptionFor(agentId);
    if (modelOpt == null || modelOpt.options.isEmpty) {
      _selectedModelId = null;
      return;
    }
    _selectedModelId = modelOpt.currentValue.isNotEmpty
        ? modelOpt.currentValue
        : modelOpt.options.first.value;
  }

  HubRemoteAgent? get _selectedAgent {
    final id = _selectedAgentId;
    if (id == null) return null;
    for (final agent in _agents) {
      if (agent.id == id) return agent;
    }
    return null;
  }

  void _confirm() {
    final agent = _selectedAgent;
    if (agent == null || !agent.installed) return;
    final modelOpt = _modelOptionFor(agent.id);
    String? modelLabel;
    if (modelOpt != null && _selectedModelId != null) {
      for (final c in modelOpt.options) {
        if (c.value == _selectedModelId) {
          modelLabel = c.name;
          break;
        }
      }
    }
    Navigator.of(context).pop(
      PdaProviderSwitchSelection(
        agentId: agent.id,
        agentName: agent.name,
        modelId: _selectedModelId,
        modelLabel: modelLabel,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final selected = _selectedAgent;
    final modelOpt = _modelOptionFor(_selectedAgentId);
    final isSameProvider =
        selected != null && selected.id == widget.currentAgentId;
    final canConfirm =
        selected != null &&
        selected.installed &&
        (!isSameProvider || _selectedModelId != null);

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AerospaceSheetHandle(),
            Text(
              'Switch Provider',
              style: PolyglotTypography.displayTitle(colors.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              'Hand off this conversation to another ACP provider while keeping transcript context.',
              style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
            ),
            const SizedBox(height: 14),
            if (_agents.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'No providers advertised on this node yet.',
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 12.5,
                  ),
                ),
              )
            else ...[
              for (final agent in _agents) ...[
                _buildProviderTile(colors, agent),
                const SizedBox(height: 8),
              ],
            ],
            if (modelOpt != null && modelOpt.options.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Model',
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
                        'switch-provider-model-${choice.value}',
                      ),
                      label: choice.name,
                      selected: _selectedModelId == choice.value,
                      onTap: () =>
                          setState(() => _selectedModelId = choice.value),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey<String>('switch-provider-confirm'),
              onPressed: canConfirm ? _confirm : null,
              style: FilledButton.styleFrom(
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
                minimumSize: const Size.fromHeight(44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                isSameProvider
                    ? 'Apply Model on ${selected.name}'
                    : selected != null
                    ? 'Switch to ${selected.name}'
                    : 'Switch Provider',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProviderTile(PolyglotColors colors, HubRemoteAgent agent) {
    final selected = _selectedAgentId == agent.id;
    final isCurrent = agent.id == widget.currentAgentId;
    final enabled = agent.installed;
    return Material(
      color: selected ? colors.bgAccentSubtle : colors.bgSubtle,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: ValueKey<String>('switch-provider-item-${agent.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: enabled
            ? () => setState(() {
                _selectedAgentId = agent.id;
                _syncDefaultModelFor(agent.id);
              })
            : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? colors.accentPrimary : colors.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              StatusDot(
                color: !enabled
                    ? colors.textMuted
                    : isCurrent
                    ? colors.statusOk
                    : colors.accentSecondary,
                size: 6.5,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      agent.name,
                      style: PolyglotTypography.uiLabel(
                        enabled ? colors.textPrimary : colors.textMuted,
                        size: 13.5,
                        weight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      !enabled
                          ? '${agent.id} · Not installed'
                          : isCurrent
                          ? '${agent.id} · Current provider'
                          : agent.version != null && agent.version!.isNotEmpty
                          ? '${agent.id} · v${agent.version}'
                          : agent.id,
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (isCurrent)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgCanvas,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: colors.borderSubtle),
                  ),
                  child: Text(
                    'ACTIVE',
                    style: PolyglotTypography.monoBadge(
                      colors.textSecondary,
                      size: 9.5,
                    ),
                  ),
                )
              else if (selected)
                Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: colors.accentPrimary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
