import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../widgets/aerospace_controls.dart';
import 'knowledge_folder_sheet.dart';

/// Shared policy/pin switch row used across Topic Folder and Session Curation
/// sheets (`ADR 0016`).
final class KnowledgePolicyToggleRow extends StatelessWidget {
  const KnowledgePolicyToggleRow({
    super.key,
    this.rowKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    this.enabled = true,
    this.highlightBorderWhenActive = false,
    required this.onChanged,
  });

  final Key? rowKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final bool enabled;
  final bool highlightBorderWhenActive;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.bgSubtle,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        key: rowKey,
        borderRadius: BorderRadius.circular(11),
        onTap: enabled ? () => onChanged(!value) : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: (highlightBorderWhenActive && value)
                  ? c.accentPrimary.withValues(alpha: 0.6)
                  : c.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 17,
                color: enabled
                    ? (value ? c.accentPrimary : c.textSecondary)
                    : c.textMuted.withValues(alpha: 0.5),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        enabled ? c.textPrimary : c.textMuted,
                        size: 13,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.body(c.textMuted, size: 11.2),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: value,
                onChanged: enabled ? onChanged : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shared removable canonical tag chip for knowledge curation sheets.
final class KnowledgeRemovableTagChip extends StatelessWidget {
  const KnowledgeRemovableTagChip({
    super.key,
    this.chipKey,
    this.removeKey,
    required this.label,
    required this.onRemove,
  });

  final Key? chipKey;
  final Key? removeKey;
  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: chipKey,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.bgAccentSubtle,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.accentPrimary.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                c.textPrimary,
                size: 12,
                weight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            key: removeKey,
            behavior: HitTestBehavior.opaque,
            onTap: onRemove,
            child: Icon(Icons.close_rounded, size: 14, color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// Shared canonical tag editor (active chips, text input + Add button, optional
/// alias-folding feedback, and catalog quick-pick pills).
final class KnowledgeTagEditorSection extends StatelessWidget {
  const KnowledgeTagEditorSection({
    super.key,
    required this.knowledgeService,
    required this.title,
    required this.selectedTagIds,
    required this.inputController,
    required this.hintText,
    required this.inputKey,
    required this.addButtonKey,
    required this.onAddFromInput,
    required this.onRemoveTag,
    required this.onSelectCatalogTag,
    this.catalogSuggestions = const <TagEntry>[],
    this.activeTagKeyBuilder,
    this.removeTagKeyBuilder,
    this.suggestTagKeyBuilder,
    this.aliasFeedback,
    this.aliasFeedbackKey,
  });

  final MobileKnowledgeService knowledgeService;
  final String title;
  final List<String> selectedTagIds;
  final TextEditingController inputController;
  final String hintText;
  final Key inputKey;
  final Key addButtonKey;
  final VoidCallback onAddFromInput;
  final ValueChanged<String> onRemoveTag;
  final ValueChanged<String> onSelectCatalogTag;
  final List<TagEntry> catalogSuggestions;
  final Key Function(String tagId)? activeTagKeyBuilder;
  final Key Function(String tagId)? removeTagKeyBuilder;
  final Key Function(String tagId)? suggestTagKeyBuilder;
  final String? aliasFeedback;
  final Key? aliasFeedbackKey;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final canAddMore =
        selectedTagIds.length < KnowledgeGuardrails.maxTagsPerItem;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '$title (${selectedTagIds.length}/${KnowledgeGuardrails.maxTagsPerItem})',
          style: PolyglotTypography.uiLabel(
            c.textSecondary,
            size: 12,
            weight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        if (selectedTagIds.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tagId in selectedTagIds)
                KnowledgeRemovableTagChip(
                  chipKey: activeTagKeyBuilder?.call(tagId),
                  removeKey: removeTagKeyBuilder?.call(tagId),
                  label: '#${displayKnowledgeTagName(knowledgeService, tagId)}',
                  onRemove: () => onRemoveTag(tagId),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (canAddMore)
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: inputKey,
                  controller: inputController,
                  textInputAction: TextInputAction.done,
                  style: PolyglotTypography.body(c.textPrimary, size: 13),
                  decoration: InputDecoration(
                    hintText: hintText,
                    hintStyle: PolyglotTypography.body(
                      c.textMuted,
                      size: 12.2,
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    filled: true,
                    fillColor: c.bgSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: c.borderSubtle),
                    ),
                  ),
                  onSubmitted: (_) => onAddFromInput(),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: addButtonKey,
                onPressed: onAddFromInput,
                child: const Text('Add'),
              ),
            ],
          ),
        if (aliasFeedback != null) ...[
          const SizedBox(height: 5),
          Text(
            aliasFeedback!,
            key: aliasFeedbackKey,
            style: PolyglotTypography.uiLabel(
              c.accentPrimary,
              size: 11.5,
              weight: FontWeight.w500,
            ),
          ),
        ],
        if (catalogSuggestions.isNotEmpty && canAddMore) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in catalogSuggestions)
                AerospacePillOption(
                  key: suggestTagKeyBuilder?.call(tag.id),
                  label: '#${tag.canonicalName}',
                  selected: false,
                  onTap: () => onSelectCatalogTag(tag.id),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Splits a raw tag text input on commas/semicolons/whitespace and resolves each
/// token through [MobileKnowledgeService]'s alias resolver.
({String? aliasFeedback, bool hitCap}) appendResolvedTagsFromInput({
  required MobileKnowledgeService service,
  required String rawInput,
  required List<String> targetTagIds,
}) {
  final parts = rawInput
      .trim()
      .split(RegExp(r'[,;\s]+'))
      .where((part) => part.trim().isNotEmpty);
  final resolver = service.engine.aliasResolver;
  String? feedback;
  var hitCap = false;
  for (final part in parts) {
    if (targetTagIds.length >= KnowledgeGuardrails.maxTagsPerItem) {
      hitCap = true;
      break;
    }
    final normInput = normalizeTagName(part);
    final canonicalId = resolver.resolveToCanonicalTagId(part);
    if (canonicalId.isEmpty) continue;
    final canonicalLabel = displayKnowledgeTagName(service, canonicalId);
    if (normInput.isNotEmpty && normInput != canonicalLabel) {
      feedback = 'Folded "$normInput" → #$canonicalLabel';
    }
    if (!targetTagIds.contains(canonicalId)) {
      targetTagIds.add(canonicalId);
    }
  }
  return (aliasFeedback: feedback, hitCap: hitCap);
}
