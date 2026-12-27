import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'knowledge_folder_sheet.dart';

/// Compact non-chat Curation Pill rendered in the Chat header (never inside
/// the conversation transcript as a synthetic chat bubble, `ADR 0016`, N6).
///
/// Displays the session's logical Topic Folder (or `Inbox`), subtle `userPinned`
/// indicator, up to 2 canonical tags, and an offline outbox sync badge when
/// local curation writes are queued awaiting Primary Authority reconnect.
final class SessionCurationPill extends StatelessWidget {
  const SessionCurationPill({
    super.key,
    required this.knowledgeService,
    required this.nodeId,
    required this.sessionId,
    required this.sessionTitle,
    required this.surface,
    required this.isRoomMode,
    this.onTap,
  });

  final MobileKnowledgeService knowledgeService;
  final String nodeId;
  final String sessionId;
  final String sessionTitle;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = isRoomMode ? palette.roomAccent : palette.studioAccent;

    return ListenableBuilder(
      listenable: knowledgeService,
      builder: (context, _) {
        final overlay = knowledgeService.findOverlayForSessionId(
          sessionId,
          preferredNodeId: nodeId,
        );
        final folder = (overlay?.folderId != null &&
                overlay!.folderId!.trim().isNotEmpty)
            ? knowledgeService.getFolder(overlay.folderId!)
            : null;
        final folderLabel = folder?.name ?? 'Inbox';
        final isIsolated = folder?.policy.scope == FolderScope.isolated;
        final isPinned = overlay?.userPinned ?? false;
        final tagNames = (overlay?.topicTags ?? const <String>[])
            .map((id) => displayKnowledgeTagName(knowledgeService, id))
            .where((n) => n.isNotEmpty)
            .toList(growable: false);
        final pendingOutbox = knowledgeService.pendingOutboxCount;
        final hasDigest =
            overlay?.digestSummary != null &&
            overlay!.digestSummary!.trim().isNotEmpty;

        final visibleTags = tagNames.take(2).toList(growable: false);
        final extraTagCount = tagNames.length - visibleTags.length;

        final semanticParts = <String>[
          'Organize session',
          folderLabel,
          if (isPinned) 'Pinned',
          if (tagNames.isNotEmpty) tagNames.map((t) => '#$t').join(' '),
          if (pendingOutbox > 0) '$pendingOutbox queued for sync',
        ];

        return Semantics(
          button: true,
          label: semanticParts.join(', '),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 332, minHeight: 28),
            child: Material(
              color: surface.cardSurface.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                key: ValueKey<String>('session-curation-pill-$sessionId'),
                borderRadius: BorderRadius.circular(999),
                onTap:
                    onTap ??
                    () => unawaited(
                      showSessionCurationSheet(
                        context,
                        knowledgeService: knowledgeService,
                        nodeId: nodeId,
                        sessionId: sessionId,
                        sessionTitle: sessionTitle,
                      ),
                    ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: (folder != null || isPinned || tagNames.isNotEmpty)
                          ? accent.withValues(alpha: 0.42)
                          : surface.hairlineBorder.withValues(alpha: 0.55),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        folder == null
                            ? Icons.inbox_outlined
                            : (isIsolated
                                  ? Icons.lock_outline_rounded
                                  : Icons.hub_outlined),
                        size: 12,
                        color: folder != null ? accent : surface.inkMuted,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          folderLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            surface.inkPrimary,
                            size: 11.2,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (isPinned) ...[
                        const SizedBox(width: 5),
                        Icon(
                          Icons.push_pin_rounded,
                          key: const ValueKey<String>('curation-pill-pin-icon'),
                          size: 11,
                          color: accent,
                        ),
                      ],
                      if (visibleTags.isNotEmpty) ...[
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '${visibleTags.map((t) => '#$t').join(' ')}'
                            '${extraTagCount > 0 ? ' +$extraTagCount' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkyIslandTokens.monoStyle(
                              surface.inkSecondary,
                              size: 10.2,
                            ),
                          ),
                        ),
                      ] else if (hasDigest) ...[
                        const SizedBox(width: 5),
                        Icon(
                          Icons.notes_rounded,
                          size: 11,
                          color: surface.inkMuted,
                        ),
                      ],
                      if (pendingOutbox > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          key: const ValueKey<String>(
                            'curation-pill-outbox-badge',
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: palette.roomAccent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: palette.roomAccent.withValues(alpha: 0.55),
                              width: 0.65,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.cloud_upload_outlined,
                                size: 10,
                                color: palette.roomAccent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '$pendingOutbox',
                                style: SkyIslandTokens.monoStyle(
                                  palette.roomAccent,
                                  size: 9.4,
                                  weight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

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
    final resolver = widget.knowledgeService.engine.aliasResolver;
    final parts = raw
        .split(RegExp(r'[,;\s]+'))
        .where((part) => part.trim().isNotEmpty)
        .toList(growable: false);
    String? feedback;
    setState(() {
      _errorText = null;
      for (final part in parts) {
        if (_selectedTagIds.length >= KnowledgeGuardrails.maxTagsPerItem) {
          _errorText =
              'Up to ${KnowledgeGuardrails.maxTagsPerItem} canonical tags per session.';
          break;
        }
        final normInput = normalizeTagName(part);
        final canonicalId = resolver.resolveToCanonicalTagId(part);
        if (canonicalId.isEmpty) continue;
        final canonicalLabel = displayKnowledgeTagName(
          widget.knowledgeService,
          canonicalId,
        );
        if (normInput.isNotEmpty && normInput != canonicalLabel) {
          feedback = 'Folded "$normInput" → #$canonicalLabel';
        }
        if (!_selectedTagIds.contains(canonicalId)) {
          _selectedTagIds.add(canonicalId);
        }
      }
      _aliasFeedback = feedback;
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
      sourceNodeId: widget.nodeId,
      folderId: _selectedFolderId,
      tags: _selectedTagIds,
      replaceTags: true,
      digestSummary: cleanDigest.isEmpty
          ? null
          : sanitizeDigestSummary(cleanDigest),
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
                Material(
                  color: c.bgSubtle,
                  borderRadius: BorderRadius.circular(11),
                  child: InkWell(
                    key: const ValueKey<String>('curation-sheet-pin-toggle'),
                    borderRadius: BorderRadius.circular(11),
                    onTap: () => setState(() => _userPinned = !_userPinned),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: _userPinned
                              ? c.accentPrimary.withValues(alpha: 0.6)
                              : c.borderSubtle,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _userPinned
                                ? Icons.push_pin_rounded
                                : Icons.push_pin_outlined,
                            size: 17,
                            color: _userPinned
                                ? c.accentPrimary
                                : c.textSecondary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Pin filing',
                                  style: PolyglotTypography.uiLabel(
                                    c.textPrimary,
                                    size: 13,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  'Lock folder & digest against agent auto-refiling',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.body(
                                    c.textMuted,
                                    size: 11.2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: _userPinned,
                            onChanged: (v) => setState(() => _userPinned = v),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Canonical Tags (${_selectedTagIds.length}/${KnowledgeGuardrails.maxTagsPerItem})',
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
                if (_selectedTagIds.isNotEmpty) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tagId in _selectedTagIds)
                        Container(
                          key: ValueKey<String>(
                            'curation-sheet-active-tag-$tagId',
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: c.bgAccentSubtle,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: c.accentPrimary.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  '#${displayKnowledgeTagName(service, tagId)}',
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
                                key: ValueKey<String>(
                                  'curation-sheet-remove-tag-$tagId',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: () => setState(
                                  () => _selectedTagIds.remove(tagId),
                                ),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 14,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
                if (_selectedTagIds.length < KnowledgeGuardrails.maxTagsPerItem)
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey<String>(
                            'curation-sheet-tag-input',
                          ),
                          controller: _tagInputController,
                          textInputAction: TextInputAction.done,
                          style: PolyglotTypography.body(
                            c.textPrimary,
                            size: 13,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Add tag (aliases fold automatically)…',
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
                          onSubmitted: (_) => _addTagFromInput(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const ValueKey<String>(
                          'curation-sheet-tag-add-btn',
                        ),
                        onPressed: _addTagFromInput,
                        child: const Text('Add'),
                      ),
                    ],
                  ),
                if (_aliasFeedback != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    _aliasFeedback!,
                    key: const ValueKey<String>('curation-sheet-alias-note'),
                    style: PolyglotTypography.uiLabel(
                      c.accentPrimary,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ],
                if (catalogTags.isNotEmpty &&
                    _selectedTagIds.length <
                        KnowledgeGuardrails.maxTagsPerItem) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tag in catalogTags)
                        AerospacePillOption(
                          key: ValueKey<String>(
                            'curation-sheet-suggest-tag-${tag.id}',
                          ),
                          label: '#${tag.canonicalName}',
                          selected: false,
                          onTap: () => setState(() {
                            if (_selectedTagIds.length <
                                    KnowledgeGuardrails.maxTagsPerItem &&
                                !_selectedTagIds.contains(tag.id)) {
                              _selectedTagIds.add(tag.id);
                            }
                          }),
                        ),
                    ],
                  ),
                ],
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
