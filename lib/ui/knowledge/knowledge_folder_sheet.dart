import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';

/// Formats a canonical tag ID or raw input as a clean human label without
/// leaking internal `tag-` prefixes.
String displayKnowledgeTagName(
  MobileKnowledgeService service,
  String tagIdOrRaw,
) {
  final direct = service.store.getTag(tagIdOrRaw);
  if (direct != null && direct.canonicalName.trim().isNotEmpty) {
    return direct.canonicalName.trim();
  }
  final resolvedId = service.engine.aliasResolver.resolveToCanonicalTagId(
    tagIdOrRaw,
  );
  final resolved = service.store.getTag(resolvedId);
  if (resolved != null && resolved.canonicalName.trim().isNotEmpty) {
    return resolved.canonicalName.trim();
  }
  final norm = normalizeTagName(tagIdOrRaw);
  return norm.isNotEmpty ? norm : tagIdOrRaw.trim();
}

/// Opens the modal Aerospace sheet to create or edit a logical [TopicFolder].
///
/// Supports `isolated` vs `personalMesh` scope selection, `radarEligible`,
/// `autoFile`, `userPinned` protection, canonical anchor tags (alias-folded),
/// and lossless soft-archiving (never deletes sessions).
Future<bool?> showKnowledgeFolderSheet(
  BuildContext context, {
  required MobileKnowledgeService knowledgeService,
  TopicFolder? existingFolder,
}) {
  return showAerospaceSheet<bool>(
    context: context,
    maxHeightFactor: 0.90,
    builder: (sheetCtx) => _KnowledgeFolderSheetBody(
      knowledgeService: knowledgeService,
      existingFolder: existingFolder,
    ),
  );
}

final class _KnowledgeFolderSheetBody extends StatefulWidget {
  const _KnowledgeFolderSheetBody({
    required this.knowledgeService,
    this.existingFolder,
  });

  final MobileKnowledgeService knowledgeService;
  final TopicFolder? existingFolder;

  @override
  State<_KnowledgeFolderSheetBody> createState() =>
      _KnowledgeFolderSheetBodyState();
}

final class _KnowledgeFolderSheetBodyState
    extends State<_KnowledgeFolderSheetBody> {
  late final TextEditingController _nameController;
  late final TextEditingController _anchorInputController;
  late FolderScope _scope;
  late RetentionState _retention;
  late bool _autoFile;
  late bool _radarEligible;
  late bool _userPinned;
  late List<String> _anchorTags;
  String? _validationError;
  bool _saving = false;

  bool get _isEditing => widget.existingFolder != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingFolder;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _anchorInputController = TextEditingController();
    _scope = existing?.policy.scope ?? FolderScope.personalMesh;
    _retention = existing?.policy.retention ?? RetentionState.active;
    _autoFile = existing?.policy.autoFile ?? true;
    _radarEligible =
        existing?.policy.radarEligible ?? (_scope == FolderScope.personalMesh);
    _userPinned = existing?.userPinned ?? false;
    _anchorTags = List<String>.from(
      existing?.anchorTags ?? const <String>[],
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _anchorInputController.dispose();
    super.dispose();
  }

  void _addAnchorTagFromInput() {
    final raw = _anchorInputController.text.trim();
    if (raw.isEmpty) return;
    final parts = raw
        .split(RegExp(r'[,;\s]+'))
        .where((s) => s.trim().isNotEmpty);
    final resolver = widget.knowledgeService.engine.aliasResolver;
    setState(() {
      for (final part in parts) {
        final canonical = resolver.resolveToCanonicalTagId(part);
        if (canonical.isEmpty || _anchorTags.contains(canonical)) continue;
        if (_anchorTags.length >= KnowledgeGuardrails.maxTagsPerItem) break;
        _anchorTags.add(canonical);
      }
      _anchorInputController.clear();
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final cleanName = _nameController.text.trim();
    if (cleanName.isEmpty) {
      setState(() => _validationError = 'Enter a topic folder name.');
      return;
    }
    if (_anchorInputController.text.trim().isNotEmpty) {
      _addAnchorTagFromInput();
    }
    setState(() {
      _saving = true;
      _validationError = null;
    });
    final res = await widget.knowledgeService.upsertFolder(
      folderId: widget.existingFolder?.id,
      name: cleanName,
      scope: _scope,
      retention: _retention,
      autoFile: _autoFile,
      radarEligible: _scope == FolderScope.personalMesh && _radarEligible,
      anchorTags: _anchorTags,
      userPinned: _userPinned,
      actor: CurationActor.user,
      reason: _isEditing ? 'ui_edit_folder' : 'ui_create_folder',
    );
    if (!mounted) return;
    if (!res.ok) {
      setState(() {
        _saving = false;
        _validationError = res.error ?? 'Could not save folder.';
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  Future<void> _archive() async {
    final existing = widget.existingFolder;
    if (existing == null || _saving) return;
    setState(() => _saving = true);
    final res = await widget.knowledgeService.archiveFolder(
      folderId: existing.id,
      actor: CurationActor.user,
      reason: 'ui_archive_folder',
    );
    if (!mounted) return;
    if (!res.ok) {
      setState(() {
        _saving = false;
        _validationError = res.error ?? 'Could not archive folder.';
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final catalogTags = widget.knowledgeService
        .listTags(includePruned: false)
        .where((t) => !_anchorTags.contains(t.id))
        .take(8)
        .toList(growable: false);

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        key: const ValueKey<String>('knowledge-folder-sheet-scroll'),
        padding: EdgeInsets.fromLTRB(18, 10, 18, 22 + viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AerospaceSheetHandle(),
            Text(
              _isEditing ? 'Edit Topic Folder' : 'New Topic Folder',
              style: PolyglotTypography.displayTitle(c.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              'Logical topic space across Phone and Desktop sessions.',
              style: PolyglotTypography.body(c.textSecondary, size: 12.5),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey<String>('knowledge-folder-name-input'),
              controller: _nameController,
              maxLength: 48,
              textInputAction: TextInputAction.done,
              style: PolyglotTypography.body(c.textPrimary, size: 14),
              decoration: InputDecoration(
                labelText: 'Folder name',
                hintText: 'e.g. Personal Finance, Architecture, Tennis',
                hintStyle: PolyglotTypography.body(c.textMuted, size: 13),
                counterText: '',
                filled: true,
                fillColor: c.bgSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
              ),
              onChanged: (_) {
                if (_validationError != null) {
                  setState(() => _validationError = null);
                }
              },
            ),
            if (_validationError != null) ...[
              const SizedBox(height: 6),
              Text(
                _validationError!,
                style: PolyglotTypography.uiLabel(
                  c.statusDanger,
                  size: 12,
                  weight: FontWeight.w500,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Text(
              'Context Scope',
              style: PolyglotTypography.uiLabel(
                c.textSecondary,
                size: 12,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            AerospaceSegmentedControl<FolderScope>(
              options: const <({FolderScope value, String label, IconData icon})>[
                (
                  value: FolderScope.isolated,
                  label: 'Isolated',
                  icon: Icons.lock_outline_rounded,
                ),
                (
                  value: FolderScope.personalMesh,
                  label: 'Personal Mesh',
                  icon: Icons.hub_outlined,
                ),
              ],
              selected: _scope,
              onChanged: (next) => setState(() {
                _scope = next;
                if (next == FolderScope.isolated) {
                  _radarEligible = false;
                } else {
                  _radarEligible = true;
                }
              }),
            ),
            const SizedBox(height: 6),
            Text(
              _scope == FolderScope.isolated
                  ? 'Isolated folders never share summaries in Cross-Node Context Radar.'
                  : 'Personal Mesh folders share bounded 1-line summaries in Context Radar.',
              style: PolyglotTypography.body(c.textMuted, size: 11.5),
            ),
            const SizedBox(height: 12),
            _PolicyToggleRow(
              rowKey: const ValueKey<String>('knowledge-folder-radar-toggle'),
              icon: Icons.radar_rounded,
              title: 'Include in Context Radar',
              subtitle: _scope == FolderScope.isolated
                  ? 'Available only in Personal Mesh scope'
                  : 'Expose 1-line digests to active sibling threads',
              value: _scope == FolderScope.personalMesh && _radarEligible,
              enabled: _scope == FolderScope.personalMesh,
              onChanged: (v) => setState(() => _radarEligible = v),
            ),
            const SizedBox(height: 8),
            _PolicyToggleRow(
              rowKey: const ValueKey<String>(
                'knowledge-folder-autofile-toggle',
              ),
              icon: Icons.auto_awesome_outlined,
              title: 'Allow agent auto-filing',
              subtitle: 'Let agents file matching sessions into this topic',
              value: _autoFile,
              enabled: true,
              onChanged: (v) => setState(() => _autoFile = v),
            ),
            const SizedBox(height: 8),
            _PolicyToggleRow(
              rowKey: const ValueKey<String>('knowledge-folder-pin-toggle'),
              icon: Icons.push_pin_outlined,
              title: 'Pin folder structure',
              subtitle: 'Protects name & policy from autonomous compaction',
              value: _userPinned,
              enabled: true,
              onChanged: (v) => setState(() => _userPinned = v),
            ),
            if (_isEditing) ...[
              const SizedBox(height: 12),
              Text(
                'Retention',
                style: PolyglotTypography.uiLabel(
                  c.textSecondary,
                  size: 12,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              AerospaceSegmentedControl<RetentionState>(
                options: const <({
                  RetentionState value,
                  String label,
                  IconData icon,
                })>[
                  (
                    value: RetentionState.active,
                    label: 'Active',
                    icon: Icons.bolt_rounded,
                  ),
                  (
                    value: RetentionState.parked,
                    label: 'Parked',
                    icon: Icons.pause_circle_outline_rounded,
                  ),
                ],
                selected: _retention == RetentionState.parked
                    ? RetentionState.parked
                    : RetentionState.active,
                onChanged: (next) => setState(() => _retention = next),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Anchor Tags (${_anchorTags.length}/${KnowledgeGuardrails.maxTagsPerItem})',
                    style: PolyglotTypography.uiLabel(
                      c.textSecondary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_anchorTags.isNotEmpty) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tagId in _anchorTags)
                    _RemovableTagChip(
                      label:
                          '#${displayKnowledgeTagName(widget.knowledgeService, tagId)}',
                      onRemove: () =>
                          setState(() => _anchorTags.remove(tagId)),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (_anchorTags.length < KnowledgeGuardrails.maxTagsPerItem)
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey<String>(
                        'knowledge-folder-anchor-input',
                      ),
                      controller: _anchorInputController,
                      textInputAction: TextInputAction.done,
                      style: PolyglotTypography.body(c.textPrimary, size: 13),
                      decoration: InputDecoration(
                        hintText: 'Add anchor tag…',
                        hintStyle: PolyglotTypography.body(
                          c.textMuted,
                          size: 12.5,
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
                      onSubmitted: (_) => _addAnchorTagFromInput(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey<String>(
                      'knowledge-folder-anchor-add-btn',
                    ),
                    onPressed: _addAnchorTagFromInput,
                    child: const Text('Add'),
                  ),
                ],
              ),
            if (catalogTags.isNotEmpty &&
                _anchorTags.length < KnowledgeGuardrails.maxTagsPerItem) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in catalogTags)
                    AerospacePillOption(
                      label: '#${tag.canonicalName}',
                      selected: false,
                      onTap: () => setState(() {
                        if (_anchorTags.length <
                                KnowledgeGuardrails.maxTagsPerItem &&
                            !_anchorTags.contains(tag.id)) {
                          _anchorTags.add(tag.id);
                        }
                      }),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            Row(
              children: [
                if (_isEditing) ...[
                  TextButton.icon(
                    key: const ValueKey<String>('knowledge-folder-archive-btn'),
                    onPressed: _saving ? null : () => unawaited(_archive()),
                    icon: Icon(
                      Icons.archive_outlined,
                      size: 16,
                      color: c.statusDanger,
                    ),
                    label: Text(
                      'Archive',
                      style: PolyglotTypography.uiLabel(
                        c.statusDanger,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Spacer(),
                ] else
                  const Spacer(),
                TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey<String>('knowledge-folder-save-btn'),
                  onPressed: _saving ? null : () => unawaited(_save()),
                  child: Text(_isEditing ? 'Save' : 'Create'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

final class _PolicyToggleRow extends StatelessWidget {
  const _PolicyToggleRow({
    this.rowKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final Key? rowKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final bool enabled;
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
            border: Border.all(color: c.borderSubtle),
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

final class _RemovableTagChip extends StatelessWidget {
  const _RemovableTagChip({
    required this.label,
    required this.onRemove,
  });

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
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
            behavior: HitTestBehavior.opaque,
            onTap: onRemove,
            child: Icon(Icons.close_rounded, size: 14, color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}
