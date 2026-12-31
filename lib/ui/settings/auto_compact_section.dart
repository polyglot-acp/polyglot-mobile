import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_settings_controller.dart';
import '../../state/pda_settings_store.dart';

/// Per-model automatic context compaction controls for on-device sessions.
final class AutoCompactSection extends StatefulWidget {
  const AutoCompactSection({super.key, required this.controller});

  final PdaController controller;

  @override
  State<AutoCompactSection> createState() => _AutoCompactSectionState();
}

final class _AutoCompactSectionState extends State<AutoCompactSection> {
  static const List<({String id, String label, int? percent, int? tokens})>
  _presets = <({String id, String label, int? percent, int? tokens})>[
    (id: 'pct-25', label: '25%', percent: 25, tokens: null),
    (id: 'pct-50', label: '50%', percent: 50, tokens: null),
    (id: 'pct-75', label: '75%', percent: 75, tokens: null),
    (id: 'tok-200k', label: '200k', percent: null, tokens: 200000),
  ];

  String? _editingKey;
  final TextEditingController _customController = TextEditingController();
  String? _customError;

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  Future<void> _savePolicy({
    required String agentId,
    required String modelId,
    required ModelCompactionPolicy policy,
  }) => widget.controller.setModelCompactionPolicy(
    agentId: agentId,
    modelId: modelId,
    policy: policy,
  );

  Future<void> _removePolicyKey(String key) async {
    if (_editingKey == key) {
      setState(() {
        _editingKey = null;
        _customError = null;
        _customController.clear();
      });
    }
    await widget.controller.removeModelCompactionPolicy(key);
  }

  void _submitCustom({required String agentId, required String modelId}) {
    final parsed = ModelCompactionPolicy.parseCustomBudget(
      _customController.text,
    );
    if (parsed == null) {
      setState(() {
        _customError =
            'Enter 5%–99% or 4k–10m tokens (e.g. 35%, 180k, 0.5m).';
      });
      return;
    }
    setState(() {
      _customError = null;
      _editingKey = null;
      _customController.clear();
    });
    unawaited(
      _savePolicy(
        agentId: agentId,
        modelId: modelId,
        policy: ModelCompactionPolicy(
          enabled: true,
          budgetTokens: parsed.tokens,
          budgetPercent: parsed.percent,
          forwardNativeEnv: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = widget.controller.settings;
    final policies = s.modelCompactionPolicies;
    final knownModels = widget.controller.discoverLocalCompactionModels();
    final unconfiguredModels = knownModels
        .where(
          (m) => !policies.containsKey(
            PdaSettings.compactionModelKey(m.agentId, m.modelId),
          ),
        )
        .toList(growable: false);
    final modelLabelByKey = <String, String>{
      for (final m in knownModels)
        PdaSettings.compactionModelKey(m.agentId, m.modelId):
            '${m.agentName} · ${m.modelLabel}',
    };
    final agentNameById = <String, String>{
      for (final agent in widget.controller.agentsForNode(kLocalPhoneNodeId))
        agent.id: agent.name.trim().isNotEmpty ? agent.name.trim() : agent.id,
    };
    final sortedKeys = policies.keys.toList()..sort();
    final hasActiveCustom = policies.values.any(
      (p) => p.enabled && p.hasConfiguredBudget,
    );

    return Container(
      key: const ValueKey<String>('settings-auto-compact-card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.compress_rounded,
                size: 16,
                color: hasActiveCustom ? c.accentPrimary : c.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Auto-Compact',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                s.autoCompactSummaryLabel,
                style: PolyglotTypography.monoBadge(
                  hasActiveCustom ? c.accentPrimary : c.textMuted,
                  size: 10.5,
                ),
              ),
              if (unconfiguredModels.isNotEmpty) ...[
                const SizedBox(width: 8),
                PopupMenuButton<LocalCompactionModelOption>(
                  key: const ValueKey<String>(
                    'settings-add-compaction-model-btn',
                  ),
                  tooltip: 'Add model',
                  color: c.bgElevated,
                  onSelected: (picked) {
                    unawaited(
                      _savePolicy(
                        agentId: picked.agentId,
                        modelId: picked.modelId,
                        policy: const ModelCompactionPolicy(
                          enabled: true,
                          budgetPercent: 50,
                          forwardNativeEnv: true,
                        ),
                      ),
                    );
                  },
                  itemBuilder: (ctx) => [
                    for (final m in unconfiguredModels)
                      PopupMenuItem<LocalCompactionModelOption>(
                        value: m,
                        child: Text(
                          '${m.agentName} · ${m.modelLabel}',
                          style: PolyglotTypography.uiLabel(
                            c.textPrimary,
                            size: 12.5,
                          ),
                        ),
                      ),
                  ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 36),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: c.bgElevated,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.borderSubtle),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.add_rounded,
                            size: 14,
                            color: c.accentPrimary,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            'Add model',
                            style: PolyglotTypography.uiLabel(
                              c.textPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Models use their default context window. Add a model to set a custom compaction threshold.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
          const SizedBox(height: 10),
          if (sortedKeys.isEmpty)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.bgElevated,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Text(
                knownModels.isEmpty
                    ? 'No local models discovered yet. Start a local chat to discover models.'
                    : 'All models use automatic compaction. Tap + Add model to customize one.',
                style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
              ),
            )
          else
            for (var i = 0; i < sortedKeys.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _buildPolicyRow(
                context,
                keyStr: sortedKeys[i],
                policy: policies[sortedKeys[i]]!,
                displayLabel: modelLabelByKey[sortedKeys[i]],
                agentNameById: agentNameById,
              ),
            ],
        ],
      ),
    );
  }

  Widget _buildPolicyRow(
    BuildContext context, {
    required String keyStr,
    required ModelCompactionPolicy policy,
    required Map<String, String> agentNameById,
    String? displayLabel,
  }) {
    final c = context.colors;
    final parts = PdaSettings.parseCompactionModelKey(keyStr);
    final agentId = parts.agentId;
    final modelId = parts.modelId;
    final providerName = agentNameById[agentId] ?? agentId;
    final title =
        displayLabel ??
        (modelId != null ? '$providerName · $modelId' : providerName);
    final isEditingCustom = _editingKey == keyStr;
    final matchesPreset = _presets.any(
      (p) =>
          policy.budgetTokens == p.tokens && policy.budgetPercent == p.percent,
    );
    final customLabel = (policy.hasConfiguredBudget && !matchesPreset)
        ? 'Custom · ${policy.formatBudgetLabel()}'
        : 'Custom';
    final isCustomActive = policy.enabled && policy.hasConfiguredBudget;

    return Container(
      key: ValueKey<String>('compaction-policy-row-$keyStr'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.bgElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: isCustomActive ? c.bgAccentSubtle : c.bgSubtle,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isCustomActive ? 'Custom' : 'Native',
                  style: PolyglotTypography.monoBadge(
                    isCustomActive ? c.accentPrimary : c.textMuted,
                    size: 9.5,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                height: 28,
                child: Switch(
                  key: ValueKey<String>('compaction-policy-switch-$keyStr'),
                  value: policy.enabled,
                  onChanged: modelId == null
                      ? null
                      : (val) {
                          if (!val) {
                            unawaited(
                              _savePolicy(
                                agentId: agentId,
                                modelId: modelId,
                                policy: policy.copyWith(enabled: false),
                              ),
                            );
                            return;
                          }
                          unawaited(
                            _savePolicy(
                              agentId: agentId,
                              modelId: modelId,
                              policy: policy.hasConfiguredBudget
                                  ? policy.copyWith(
                                      enabled: true,
                                      forwardNativeEnv: true,
                                    )
                                  : policy.copyWith(
                                      enabled: true,
                                      budgetPercent: 50,
                                      clearBudgetTokens: true,
                                      forwardNativeEnv: true,
                                    ),
                            ),
                          );
                        },
                ),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: 'Remove',
                child: InkWell(
                  key: ValueKey<String>('compaction-policy-remove-$keyStr'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => unawaited(_removePolicyKey(keyStr)),
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: Center(
                      child: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: c.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (modelId != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final preset in _presets)
                  _AutoCompactPresetChip(
                    presetKey: 'auto-compact-$keyStr-${preset.id}',
                    label: preset.label,
                    selected:
                        policy.enabled &&
                        policy.budgetTokens == preset.tokens &&
                        policy.budgetPercent == preset.percent,
                    onTap: () {
                      setState(() {
                        if (_editingKey == keyStr) _editingKey = null;
                        _customError = null;
                      });
                      unawaited(
                        _savePolicy(
                          agentId: agentId,
                          modelId: modelId,
                          policy: ModelCompactionPolicy(
                            enabled: true,
                            budgetTokens: preset.tokens,
                            budgetPercent: preset.percent,
                            forwardNativeEnv: true,
                          ),
                        ),
                      );
                    },
                  ),
                _AutoCompactPresetChip(
                  presetKey: 'auto-compact-$keyStr-custom',
                  label: customLabel,
                  selected:
                      (policy.enabled &&
                          policy.hasConfiguredBudget &&
                          !matchesPreset) ||
                      isEditingCustom,
                  onTap: () {
                    setState(() {
                      if (isEditingCustom) {
                        _editingKey = null;
                        _customError = null;
                      } else {
                        _editingKey = keyStr;
                        _customError = null;
                        _customController.text = policy.formatBudgetLabel();
                      }
                    });
                  },
                ),
              ],
            ),
            if (isEditingCustom) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: ValueKey<String>(
                        'auto-compact-$keyStr-custom-input',
                      ),
                      controller: _customController,
                      style: PolyglotTypography.monoBadge(
                        c.textPrimary,
                        size: 11.5,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'e.g. 35%, 180k, 0.5m',
                        hintStyle: PolyglotTypography.monoBadge(
                          c.textMuted,
                          size: 11,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                        filled: true,
                        fillColor: c.bgSubtle,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: c.borderSubtle),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: c.borderSubtle),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: c.accentPrimary),
                        ),
                      ),
                      onChanged: (_) {
                        if (_customError != null) {
                          setState(() => _customError = null);
                        }
                      },
                      onSubmitted: (_) => _submitCustom(
                        agentId: agentId,
                        modelId: modelId,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Material(
                    color: c.bgAccentSubtle,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      key: ValueKey<String>(
                        'auto-compact-$keyStr-custom-apply',
                      ),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _submitCustom(
                        agentId: agentId,
                        modelId: modelId,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 38),
                        child: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.accentPrimary),
                          ),
                          child: Text(
                            'Apply',
                            style: PolyglotTypography.uiLabel(
                              c.accentPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_customError != null) ...[
                const SizedBox(height: 5),
                Text(
                  _customError!,
                  key: ValueKey<String>('auto-compact-$keyStr-custom-error'),
                  style: PolyglotTypography.uiLabel(
                    c.statusDanger,
                    size: 10.5,
                  ),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }
}

final class _AutoCompactPresetChip extends StatelessWidget {
  const _AutoCompactPresetChip({
    required this.presetKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String presetKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.bgAccentSubtle : c.bgSubtle,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: ValueKey<String>(presetKey),
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? c.accentPrimary : c.borderSubtle,
              ),
            ),
            child: Text(
              label,
              style: PolyglotTypography.monoBadge(
                selected ? c.accentPrimary : c.textSecondary,
                size: 11,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
