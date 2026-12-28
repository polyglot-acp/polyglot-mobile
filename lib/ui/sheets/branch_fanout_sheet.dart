import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_branches.dart';
import '../../state/pda_controller.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';

/// Maximum parallel targets configurable per mobile ADR 0007 broadcast.
const int kMaxFanoutTargets = 6;

/// Armed one-shot ADR 0007 Broadcast Fanout configuration returned by
/// [showBranchFanoutSheet].
@immutable
final class PdaFanoutConfig {
  const PdaFanoutConfig({
    required this.targets,
    this.returnPolicy = 'manual',
  });

  final List<PdaBranchTargetSpec> targets;
  final String returnPolicy;
}

/// Sentinel result returned when the user explicitly clears an armed fanout.
@immutable
final class PdaFanoutSheetResult {
  const PdaFanoutSheetResult.armed(this.config) : cleared = false;
  const PdaFanoutSheetResult.cleared() : config = null, cleared = true;

  final PdaFanoutConfig? config;
  final bool cleared;
}

/// Opens an Aerospace modal bottom sheet to configure 1–6 parallel side-branch
/// targets for the next prompt (`session.branch.broadcast`).
Future<PdaFanoutSheetResult?> showBranchFanoutSheet(
  BuildContext context, {
  required PdaController controller,
  required String nodeId,
  required String currentAgentId,
  PdaFanoutConfig? initialConfig,
  bool defaultBypassPermissions = false,
}) {
  return showAerospaceSheet<PdaFanoutSheetResult>(
    context: context,
    builder: (_) => _BranchFanoutSheet(
      controller: controller,
      nodeId: nodeId,
      currentAgentId: currentAgentId,
      initialConfig: initialConfig,
      defaultBypassPermissions: defaultBypassPermissions,
    ),
  );
}

final class _EditableTarget {
  _EditableTarget({
    required this.agentId,
    this.modelId,
    this.thoughtOptionId,
    this.thoughtLevel,
    this.bypassPermissions = false,
  });

  String agentId;
  String? modelId;
  String? thoughtOptionId;
  String? thoughtLevel;
  bool bypassPermissions;
}

final class _BranchFanoutSheet extends StatefulWidget {
  const _BranchFanoutSheet({
    required this.controller,
    required this.nodeId,
    required this.currentAgentId,
    this.initialConfig,
    this.defaultBypassPermissions = false,
  });

  final PdaController controller;
  final String nodeId;
  final String currentAgentId;
  final PdaFanoutConfig? initialConfig;
  final bool defaultBypassPermissions;

  @override
  State<_BranchFanoutSheet> createState() => _BranchFanoutSheetState();
}

final class _BranchFanoutSheetState extends State<_BranchFanoutSheet> {
  late final List<HubRemoteAgent> _installedAgents;
  final List<_EditableTarget> _targets = <_EditableTarget>[];
  String _returnPolicy = 'manual';

  @override
  void initState() {
    super.initState();
    final all = widget.controller.agentsForNode(widget.nodeId);
    final installed = all.where((a) => a.installed).toList();
    _installedAgents = installed.isNotEmpty ? installed : all;

    final initial = widget.initialConfig;
    if (initial != null && initial.targets.isNotEmpty) {
      _returnPolicy = initial.returnPolicy;
      for (final spec in initial.targets) {
        final initialThought = _extractInitialThought(spec);
        _targets.add(
          _EditableTarget(
            agentId: spec.agentProfileId,
            modelId: spec.configOverrides['model'],
            thoughtOptionId: initialThought.key,
            thoughtLevel: initialThought.value,
            bypassPermissions: spec.bypassPermissions,
          ),
        );
      }
      return;
    }

    // Seed two smart parallel defaults:
    // - If 2+ providers exist, pair the top 2 providers.
    // - If 1 provider has 2+ cached models, pair its top 2 models.
    // - Otherwise seed 2 independent branches of the current provider.
    if (_installedAgents.length >= 2) {
      for (var i = 0; i < 2; i++) {
        final agentId = _installedAgents[i].id;
        _targets.add(_createDefaultTarget(agentId));
      }
    } else {
      final fallbackId = _installedAgents.isNotEmpty
          ? _installedAgents.first.id
          : widget.currentAgentId;
      if (fallbackId.isNotEmpty) {
        final models = _modelOptionFor(fallbackId)?.options ?? const [];
        if (models.length >= 2) {
          final thoughtOptId = _thoughtOptionFor(fallbackId)?.id;
          _targets.add(
            _EditableTarget(
              agentId: fallbackId,
              modelId: models[0].value,
              thoughtOptionId: thoughtOptId,
              thoughtLevel: _defaultThoughtFor(fallbackId),
              bypassPermissions: widget.defaultBypassPermissions,
            ),
          );
          _targets.add(
            _EditableTarget(
              agentId: fallbackId,
              modelId: models[1].value,
              thoughtOptionId: thoughtOptId,
              thoughtLevel: _defaultThoughtFor(fallbackId),
              bypassPermissions: widget.defaultBypassPermissions,
            ),
          );
        } else {
          _targets.add(_createDefaultTarget(fallbackId));
          _targets.add(_createDefaultTarget(fallbackId));
        }
      }
    }
  }

  HubRemoteConfigOption? _modelOptionFor(String agentId) {
    final opts = widget.controller.cachedConfigOptionsForAgent(
      widget.nodeId,
      agentId,
    );
    for (final opt in opts) {
      if (opt.category == 'model' || opt.id == 'model') return opt;
    }
    return null;
  }

  ({String? key, String? value}) _extractInitialThought(
    PdaBranchTargetSpec spec,
  ) {
    final thoughtOpt = _thoughtOptionFor(spec.agentProfileId);
    if (thoughtOpt != null) {
      final exact = spec.configOverrides[thoughtOpt.id];
      if (exact != null && exact.trim().isNotEmpty) {
        return (key: thoughtOpt.id, value: exact);
      }
    }
    for (final candidateKey in const <String>[
      'thought_level',
      'reasoning_effort',
    ]) {
      final direct = spec.configOverrides[candidateKey];
      if (direct != null && direct.trim().isNotEmpty) {
        return (key: candidateKey, value: direct);
      }
    }
    for (final entry in spec.configOverrides.entries) {
      final key = entry.key.toLowerCase();
      if ((key.contains('thought') ||
              key.contains('reason') ||
              key.contains('effort') ||
              key.contains('think')) &&
          entry.value.trim().isNotEmpty) {
        return (key: entry.key, value: entry.value);
      }
    }
    return (key: thoughtOpt?.id, value: null);
  }

  HubRemoteConfigOption? _thoughtOptionFor(String agentId) {
    final opts = widget.controller.cachedConfigOptionsForAgent(
      widget.nodeId,
      agentId,
    );
    for (final opt in opts) {
      final id = opt.id.toLowerCase();
      final cat = (opt.category ?? '').toLowerCase();
      if (cat == 'thought_level' ||
          cat == 'reasoning_effort' ||
          id.contains('thought') ||
          id.contains('reason') ||
          id.contains('effort') ||
          id.contains('think')) {
        return opt;
      }
    }
    return null;
  }

  String? _defaultThoughtFor(String agentId) {
    final opt = _thoughtOptionFor(agentId);
    if (opt == null || opt.options.isEmpty) return null;
    return opt.currentValue.isNotEmpty
        ? opt.currentValue
        : opt.options.first.value;
  }

  _EditableTarget _createDefaultTarget(String agentId) {
    final modelOpt = _modelOptionFor(agentId);
    final modelId = (modelOpt != null && modelOpt.options.isNotEmpty)
        ? (modelOpt.currentValue.isNotEmpty
              ? modelOpt.currentValue
              : modelOpt.options.first.value)
        : null;
    return _EditableTarget(
      agentId: agentId,
      modelId: modelId,
      thoughtOptionId: _thoughtOptionFor(agentId)?.id,
      thoughtLevel: _defaultThoughtFor(agentId),
      bypassPermissions: widget.defaultBypassPermissions,
    );
  }

  String _agentName(String agentId) {
    for (final a in _installedAgents) {
      if (a.id == agentId) return a.name;
    }
    return agentId;
  }

  String? _choiceName(HubRemoteConfigOption? opt, String? value) {
    if (opt == null || value == null) return null;
    for (final c in opt.options) {
      if (c.value == value) return c.name;
    }
    return value;
  }

  void _addTarget() {
    if (_targets.length >= kMaxFanoutTargets) return;
    final nextAgent = _installedAgents.isNotEmpty
        ? _installedAgents[_targets.length % _installedAgents.length].id
        : widget.currentAgentId;
    if (nextAgent.isEmpty) return;
    setState(() => _targets.add(_createDefaultTarget(nextAgent)));
  }

  void _arm() {
    if (_targets.isEmpty) return;
    final specs = <PdaBranchTargetSpec>[];
    for (var i = 0; i < _targets.length; i++) {
      final t = _targets[i];
      final overrides = <String, String>{};
      if (t.modelId != null && t.modelId!.trim().isNotEmpty) {
        overrides['model'] = t.modelId!.trim();
      }
      if (t.thoughtLevel != null && t.thoughtLevel!.trim().isNotEmpty) {
        final thoughtOpt = _thoughtOptionFor(t.agentId);
        final thoughtKey = thoughtOpt?.id ?? t.thoughtOptionId ?? 'thought_level';
        overrides[thoughtKey] = t.thoughtLevel!.trim();
      }
      final agentLabel = _agentName(t.agentId);
      final modelName = _choiceName(_modelOptionFor(t.agentId), t.modelId);
      final title = (modelName != null && modelName.isNotEmpty)
          ? '$agentLabel · $modelName'
          : '$agentLabel #${i + 1}';
      specs.add(
        PdaBranchTargetSpec(
          agentProfileId: t.agentId,
          title: title,
          bypassPermissions: t.bypassPermissions,
          configOverrides: Map<String, String>.unmodifiable(overrides),
        ),
      );
    }
    Navigator.of(context).pop(
      PdaFanoutSheetResult.armed(
        PdaFanoutConfig(
          targets: List<PdaBranchTargetSpec>.unmodifiable(specs),
          returnPolicy: _returnPolicy,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AerospaceSheetHandle(),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Parallel Fanout',
                    style: PolyglotTypography.displayTitle(colors.textPrimary),
                  ),
                ),
                if (widget.initialConfig != null)
                  TextButton(
                    key: const ValueKey<String>('fanout-clear-button'),
                    onPressed: () => Navigator.of(
                      context,
                    ).pop(const PdaFanoutSheetResult.cleared()),
                    child: Text(
                      'Clear',
                      style: PolyglotTypography.uiLabel(
                        colors.statusDanger,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Your next prompt will run concurrently on these side branches (one-shot).',
              style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < _targets.length; i++) ...[
              _buildTargetCard(colors, i, _targets[i]),
              const SizedBox(height: 10),
            ],
            if (_targets.length < kMaxFanoutTargets)
              OutlinedButton.icon(
                key: const ValueKey<String>('fanout-add-target'),
                onPressed: _addTarget,
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.textSecondary,
                  side: BorderSide(color: colors.borderSubtle),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                icon: const Icon(Icons.add_rounded, size: 17),
                label: Text(
                  'Add Branch Target (${_targets.length}/$kMaxFanoutTargets)',
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12.5,
                  ),
                ),
              ),
            const SizedBox(height: 14),
            Text(
              'Landing Policy',
              style: PolyglotTypography.uiLabel(colors.textSecondary),
            ),
            const SizedBox(height: 8),
            AerospaceSegmentedControl<String>(
              selected: _returnPolicy,
              onChanged: (val) => setState(() => _returnPolicy = val),
              options: const <({String value, String label, IconData icon})>[
                (
                  value: 'manual',
                  label: 'Manual Review',
                  icon: Icons.compare_arrows_rounded,
                ),
                (
                  value: 'direct',
                  label: 'Auto-Land',
                  icon: Icons.merge_type_rounded,
                ),
              ],
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey<String>('fanout-arm-button'),
              onPressed: _targets.isEmpty ? null : _arm,
              style: FilledButton.styleFrom(
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
                minimumSize: const Size.fromHeight(44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.call_split_rounded, size: 18),
              label: Text('Arm Fanout (${_targets.length})'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTargetCard(
    PolyglotColors colors,
    int index,
    _EditableTarget target,
  ) {
    final modelOpt = _modelOptionFor(target.agentId);
    final thoughtOpt = _thoughtOptionFor(target.agentId);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'B${index + 1}',
                  style: PolyglotTypography.monoBadge(
                    colors.accentPrimary,
                    size: 10,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: ValueKey<String>('fanout-agent-$index'),
                    value: _installedAgents.any((a) => a.id == target.agentId)
                        ? target.agentId
                        : null,
                    isDense: true,
                    dropdownColor: colors.bgElevated,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 13,
                      weight: FontWeight.w600,
                    ),
                    items: [
                      for (final agent in _installedAgents)
                        DropdownMenuItem<String>(
                          value: agent.id,
                          child: Text(
                            agent.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (nextId) {
                      if (nextId == null) return;
                      setState(() {
                        final fresh = _createDefaultTarget(nextId);
                        target.agentId = fresh.agentId;
                        target.modelId = fresh.modelId;
                        target.thoughtOptionId = fresh.thoughtOptionId;
                        target.thoughtLevel = fresh.thoughtLevel;
                      });
                    },
                  ),
                ),
              ),
              InkWell(
                key: ValueKey<String>('fanout-bypass-$index'),
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(
                  () => target.bypassPermissions = !target.bypassPermissions,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: target.bypassPermissions
                        ? colors.bgAccentSubtle
                        : colors.bgCanvas,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: target.bypassPermissions
                          ? colors.accentPrimary
                          : colors.borderSubtle,
                    ),
                  ),
                  child: Text(
                    target.bypassPermissions ? '⚡ Bypass' : 'Read-only',
                    style: PolyglotTypography.monoBadge(
                      target.bypassPermissions
                          ? colors.accentPrimary
                          : colors.textMuted,
                      size: 10,
                    ),
                  ),
                ),
              ),
              if (_targets.length > 1) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Remove target',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: colors.textMuted,
                  ),
                  onPressed: () => setState(() => _targets.removeAt(index)),
                ),
              ],
            ],
          ),
          if ((modelOpt != null && modelOpt.options.isNotEmpty) ||
              (thoughtOpt != null && thoughtOpt.options.isNotEmpty)) ...[
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final avail = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : 280.0;
                final modelMaxWidth = math.min(avail, 220.0);
                final thoughtMaxWidth = math.min(avail, 160.0);
                return Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (modelOpt != null && modelOpt.options.isNotEmpty)
                      _buildCompactDropdown(
                        colors,
                        key: ValueKey<String>('fanout-model-$index'),
                        icon: Icons.auto_awesome_outlined,
                        maxWidth: modelMaxWidth,
                        value:
                            modelOpt.options.any(
                              (c) => c.value == target.modelId,
                            )
                            ? target.modelId
                            : modelOpt.options.first.value,
                        choices: modelOpt.options,
                        onChanged: (v) => setState(() => target.modelId = v),
                      ),
                    if (thoughtOpt != null && thoughtOpt.options.isNotEmpty)
                      _buildCompactDropdown(
                        colors,
                        key: ValueKey<String>('fanout-thought-$index'),
                        icon: Icons.psychology_alt_outlined,
                        maxWidth: thoughtMaxWidth,
                        value:
                            thoughtOpt.options.any(
                              (c) => c.value == target.thoughtLevel,
                            )
                            ? target.thoughtLevel
                            : thoughtOpt.options.first.value,
                        choices: thoughtOpt.options,
                        onChanged: (v) =>
                            setState(() => target.thoughtLevel = v),
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCompactDropdown(
    PolyglotColors colors, {
    required Key key,
    required IconData icon,
    required double maxWidth,
    required String? value,
    required List<HubRemoteConfigChoice> choices,
    required ValueChanged<String?> onChanged,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: colors.bgCanvas,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: colors.textMuted),
            const SizedBox(width: 5),
            Expanded(
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: key,
                  value: value,
                  isDense: true,
                  isExpanded: true,
                  dropdownColor: colors.bgElevated,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                  ),
                  items: [
                    for (final c in choices)
                      DropdownMenuItem<String>(
                        value: c.value,
                        child: Text(
                          c.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: onChanged,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
