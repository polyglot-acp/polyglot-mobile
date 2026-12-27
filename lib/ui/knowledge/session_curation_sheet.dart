import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../../state/local_acpd_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import 'knowledge_folder_sheet.dart';
import 'knowledge_sheet_widgets.dart';

/// Opens the modal Aerospace bottom sheet to curate a session's Topic Folder,
/// `userPinned` lock, canonical tags (`<= 5`, alias-folded), and 1-line
/// `digestSummary` (`<= 140` chars).
Future<bool?> showSessionCurationSheet(
  BuildContext context, {
  required MobileKnowledgeService knowledgeService,
  required String nodeId,
  required String sessionId,
  required String sessionTitle,
}) {
  return showAerospaceSheet<bool>(
    context: context,
    maxHeightFactor: 0.90,
    builder: (sheetCtx) => _SessionCurationSheetBody(
      knowledgeService: knowledgeService,
      nodeId: nodeId,
      sessionId: sessionId,
      sessionTitle: sessionTitle,
    ),
  );
}

final class _SessionCurationSheetBody extends StatefulWidget {
  const _SessionCurationSheetBody({
    required this.knowledgeService,
    required this.nodeId,
    required this.sessionId,
    required this.sessionTitle,
  });

  final MobileKnowledgeService knowledgeService;
  final String nodeId;
  final String sessionId;
  final String sessionTitle;

  @override
  State<_SessionCurationSheetBody> createState() =>
      _SessionCurationSheetBodyState();
}

final class _SessionCurationSheetBodyState
    extends State<_SessionCurationSheetBody> {
  late final String _sourceNodeId;
  late String? _selectedFolderId;
  late bool _userPinned;
  late List<String> _selectedTagIds;
  late final TextEditingController _tagInputController;
  late final TextEditingController _digestController;
  String? _aliasFeedback;
  String? _errorText;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final overlay = widget.knowledgeService.findOverlayForSessionId(
      widget.sessionId,
      preferredNodeId: widget.nodeId,
    );
    // Preserve the canonical overlay anchor nodeId (e.g. Hub deviceId synced
    // from Primary Authority) instead of forking a duplicate local-phone twin.
    _sourceNodeId =
        overlay?.anchor.nodeId ??
        (widget.nodeId == kLocalPhoneNodeId
            ? widget.knowledgeService.localDeviceId
            : widget.nodeId);
    _selectedFolderId = (overlay?.folderId?.trim().isNotEmpty == true)
        ? overlay!.folderId!.trim()
        : null;
    _userPinned = overlay?.userPinned ?? false;
    _selectedTagIds = List<String>.from(
      overlay?.topicTags ?? const <String>[],
    );
    _tagInputController = TextEditingController();
    _digestController = TextEditingController(
      text: overlay?.digestSummary ?? '',
    );
  }

  @override
  void dispose() {
    _tagInputController.dispose();
    _digestController.dispose();
    super.dispose();
  }

  void _addTagFromInput() {
    final raw = _tagInputController.text.trim();
    if (raw.isEmpty) return;
    setState(() {
      _errorText = null;
      final outcome = appendResolvedTagsFromInput(
        service: widget.knowledgeService,
        rawInput: raw,
        targetTagIds: _selectedTagIds,
      );
      if (outcome.hitCap) {
        _errorText =
            'Up to ${KnowledgeGuardrails.maxTagsPerItem} canonical tags per session.';
      }
      _aliasFeedback = outcome.aliasFeedback;
      _tagInputController.clear();
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_tagInputController.text.trim().isNotEmpty) {
      _addTagFromInput();
    }
    setState(() {
      _saving = true;
      _errorText = null;
    });
    final cleanDigest = _digestController.text.trim();
    final res = await widget.knowledgeService.fileSession(
      sessionId: widget.sessionId,
      sourceNodeId: _sourceNodeId,
      folderId: _selectedFolderId,
      clearFolder: _selectedFolderId == null,
      tags: _selectedTagIds,
      replaceTags: true,
      digestSummary: cleanDigest.isEmpty
          ? null
          : sanitizeDigestSummary(cleanDigest),
      clearDigest: cleanDigest.isEmpty,
      userPinned: _userPinned,
      actor: CurationActor.user,
      reason: 'ui_curation_sheet',
    );
    if (!mounted) return;
    if (!res.ok) {
      setState(() {
        _saving = false;
        _errorText = res.error ?? 'Could not save curation changes.';
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final viewInsets = MediaQuery.viewInsetsOf(context);

    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final service = widget.knowledgeService;
        final folders = service.listFolders(includeArchived: false);
        final catalogTags = service
            .listTags(includePruned: false)
            .where((t) => !_selectedTagIds.contains(t.id))
            .take(10)
            .toList(growable: false);
        final pendingOutbox = service.pendingOutboxCount;
        final digestLen = _digestController.text.trim().length;

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            key: const ValueKey<String>('session-curation-sheet-scroll'),
            padding: EdgeInsets.fromLTRB(18, 10, 18, 22 + viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AerospaceSheetHandle(),
                Text(
                  'Organize Session',
                  style: PolyglotTypography.displayTitle(c.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.sessionTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.body(c.textSecondary, size: 12.8),
                ),
                if (pendingOutbox > 0) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const ValueKey<String>('curation-sheet-outbox-banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: c.bgAccentSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: c.accentSecondary.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.cloud_upload_outlined,
                          size: 15,
                          color: c.accentSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$pendingOutbox local change${pendingOutbox == 1 ? '' : 's'} queued — will sync automatically when Primary Authority reconnects.',
                            style: PolyglotTypography.uiLabel(
                              c.textPrimary,
                              size: 11.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Text(
                  'Topic Folder',
                  style: PolyglotTypography.uiLabel(
                    c.textSecondary,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    AerospacePillOption(
                      key: const ValueKey<String>(
                        'curation-sheet-folder-inbox',
                      ),
                      label: 'Inbox',
                      selected: _selectedFolderId == null,
                      onTap: () => setState(() => _selectedFolderId = null),
                    ),
                    for (final folder in folders)
                      AerospacePillOption(
                        key: ValueKey<String>(
                          'curation-sheet-folder-${folder.id}',
                        ),
                        label: folder.policy.scope == FolderScope.isolated
                            ? '${folder.name} · Isolated'
                            : folder.name,
                        selected: _selectedFolderId == folder.id,
                        onTap: () =>
                            setState(() => _selectedFolderId = folder.id),
                      ),
                    AerospacePillOption(
                      key: const ValueKey<String>('curation-sheet-new-folder'),
                      label: '+ New Folder',
                      selected: false,
                      onTap: () => unawaited(
                        showKnowledgeFolderSheet(
                          context,
                          knowledgeService: service,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                KnowledgePolicyToggleRow(
                  rowKey: const ValueKey<String>('curation-sheet-pin-toggle'),
                  icon: _userPinned
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  title: 'Pin filing',
                  subtitle: 'Lock folder & digest against agent auto-refiling',
                  value: _userPinned,
                  highlightBorderWhenActive: true,
                  onChanged: (v) => setState(() => _userPinned = v),
                ),
                const SizedBox(height: 14),
                KnowledgeTagEditorSection(
                  knowledgeService: service,
                  title: 'Canonical Tags',
                  selectedTagIds: _selectedTagIds,
                  inputController: _tagInputController,
                  hintText: 'Add tag (aliases fold automatically)…',
                  inputKey: const ValueKey<String>('curation-sheet-tag-input'),
                  addButtonKey: const ValueKey<String>(
                    'curation-sheet-tag-add-btn',
                  ),
                  catalogSuggestions: catalogTags,
                  activeTagKeyBuilder: (tagId) =>
                      ValueKey<String>('curation-sheet-active-tag-$tagId'),
                  removeTagKeyBuilder: (tagId) =>
                      ValueKey<String>('curation-sheet-remove-tag-$tagId'),
                  suggestTagKeyBuilder: (tagId) =>
                      ValueKey<String>('curation-sheet-suggest-tag-$tagId'),
                  aliasFeedback: _aliasFeedback,
                  aliasFeedbackKey: const ValueKey<String>(
                    'curation-sheet-alias-note',
                  ),
                  onAddFromInput: _addTagFromInput,
                  onRemoveTag: (tagId) =>
                      setState(() => _selectedTagIds.remove(tagId)),
                  onSelectCatalogTag: (tagId) => setState(() {
                    if (_selectedTagIds.length <
                            KnowledgeGuardrails.maxTagsPerItem &&
                        !_selectedTagIds.contains(tagId)) {
                      _selectedTagIds.add(tagId);
                    }
                  }),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '1-Line Digest Summary',
                        style: PolyglotTypography.uiLabel(
                          c.textSecondary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '$digestLen/${KnowledgeGuardrails.maxDigestSummaryChars}',
                      style: SkyIslandTokens.monoStyle(c.textMuted, size: 10.5),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey<String>('curation-sheet-digest-input'),
                  controller: _digestController,
                  maxLength: KnowledgeGuardrails.maxDigestSummaryChars,
                  maxLines: 2,
                  minLines: 1,
                  textInputAction: TextInputAction.done,
                  style: PolyglotTypography.body(c.textPrimary, size: 13),
                  decoration: InputDecoration(
                    hintText: 'Concise takeaway shown in Home & Context Radar…',
                    hintStyle: PolyglotTypography.body(
                      c.textMuted,
                      size: 12.2,
                    ),
                    counterText: '',
                    filled: true,
                    fillColor: c.bgSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: c.borderSubtle),
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (_errorText != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _errorText!,
                    style: PolyglotTypography.uiLabel(
                      c.statusDanger,
                      size: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Spacer(),
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey<String>('curation-sheet-save-btn'),
                      onPressed: _saving ? null : () => unawaited(_save()),
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
