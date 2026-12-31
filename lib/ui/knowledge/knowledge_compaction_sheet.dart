import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../home/home_session_models.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import 'knowledge_consolidation_section.dart';
import 'knowledge_folder_sheet.dart';

/// Descriptor for a recent curation patch eligible for 1-tap Undo inside
/// [showKnowledgeCompactionSheet].
@immutable
final class UndoableKnowledgePatch {
  const UndoableKnowledgePatch({
    required this.patch,
    required this.isPendingOutbox,
  });

  final CurationPatch patch;
  final bool isPendingOutbox;

  bool get isCompaction =>
      patch.reason == 'on_demand_compaction' ||
      patch.reason == 'counter_triggered_compaction' ||
      patch.reason == 'stage2_auto_moc_consolidation';

  String get displayTitle {
    if (patch.reason == 'stage2_auto_moc_consolidation') {
      return 'Topic Overview Organization';
    }
    if (patch.reason == 'black_hole_crystallize' ||
        patch.reason == 'kb_crystallize') {
      return 'Saved Knowledge Card';
    }
    if (patch.reason == 'on_demand_compaction' ||
        patch.reason == 'counter_triggered_compaction') {
      return 'Taxonomy Compaction';
    }
    if (patch.ops.length == 1) {
      return switch (patch.ops.first.op) {
        'file_session' => 'Filed Session',
        'upsert_folder' => 'Updated Topic Folder',
        'archive_folder' => 'Archived Topic Folder',
        'merge_tag_alias' => 'Merged Tag Alias',
        'prune_tag' => 'Pruned Cold Tag',
        'upsert_card' => 'Saved Knowledge Card',
        'delete_card' => 'Removed Knowledge Card',
        'upsert_edge' => 'Linked Knowledge Cards',
        'delete_edge' => 'Unlinked Knowledge Cards',
        _ => 'Taxonomy Update',
      };
    }
    return 'Taxonomy Update';
  }
}

/// Returns locally undoable pending outbox patches sorted newest-first,
/// prioritizing compaction passes. Already-synced Primary Authority patches
/// cannot be reverted locally on a follower without fabricating `rev`.
///
/// When [callerFolderId] is supplied, patches touching folders/cards/edges
/// across a `FolderScope.isolated` boundary are excluded (fail-closed).
List<UndoableKnowledgePatch> listUndoableKnowledgePatches(
  MobileKnowledgeService service, {
  int limit = 12,
  String? callerFolderId,
}) {
  final results = <UndoableKnowledgePatch>[];
  final seenPatchIds = <String>{};
  final foldersById = callerFolderId == null
      ? null
      : <String, TopicFolder>{
          for (final f in service.listFolders(includeArchived: true)) f.id: f,
        };

  final outbox = service.store.peekOutbox();
  for (var i = outbox.length - 1; i >= 0; i--) {
    final patch = outbox[i];
    if (patch.revertsPatchId != null) continue;
    if (callerFolderId != null &&
        foldersById != null &&
        !_isPatchVisibleForCallerScope(
          service,
          patch,
          callerFolderId: callerFolderId,
          foldersById: foldersById,
        )) {
      continue;
    }
    if (seenPatchIds.add(patch.patchId)) {
      results.add(UndoableKnowledgePatch(patch: patch, isPendingOutbox: true));
    }
  }

  results.sort((a, b) {
    if (a.isCompaction != b.isCompaction) {
      return a.isCompaction ? -1 : 1;
    }
    return b.patch.createdAtMs.compareTo(a.patch.createdAtMs);
  });

  if (results.length <= limit) return results;
  return results.sublist(0, limit);
}

bool _isPatchVisibleForCallerScope(
  MobileKnowledgeService service,
  CurationPatch patch, {
  required String callerFolderId,
  required Map<String, TopicFolder> foldersById,
}) {
  bool checkFolder(String? targetFolderId) =>
      areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: targetFolderId,
        foldersById: foldersById,
      );

  for (final op in patch.ops) {
    final f = op.fields;
    final explicitFolder = (f['folderId'] as String?)?.trim();
    if (explicitFolder != null &&
        explicitFolder.isNotEmpty &&
        !checkFolder(explicitFolder)) {
      return false;
    }
    final cardMap =
        (f['card'] as Map<Object?, Object?>?)?.cast<String, Object?>() ?? f;
    final cardFolder = (cardMap['folderId'] as String?)?.trim();
    if (cardFolder != null &&
        cardFolder.isNotEmpty &&
        !checkFolder(cardFolder)) {
      return false;
    }
    for (final idKey in const <String>[
      'cardId',
      'edgeId',
      'id',
      'fromId',
      'toId',
    ]) {
      final rawId = (cardMap[idKey] as String?)?.trim();
      if (rawId != null && rawId.isNotEmpty) {
        final card = service.getCard(rawId);
        if (card != null && !checkFolder(card.folderId)) {
          return false;
        }
        final edge = service.store.getEdge(rawId);
        if (edge != null) {
          final fromCard = service.getCard(edge.fromId);
          final toCard = service.getCard(edge.toId);
          if ((fromCard != null && !checkFolder(fromCard.folderId)) ||
              (toCard != null && !checkFolder(toCard.folderId))) {
            return false;
          }
        }
      }
    }
  }
  return true;
}

/// Opens the non-intrusive Taxonomy Compaction & Undo sheet triggered from the
/// Home Topics bar (`ADR 0016`, Node N6).
///
/// Allows:
/// - `dryRun` Compaction preview ([CompactionEvalReport]) with zero mutations
/// - `apply` (`autoWithUndo`, CAS-guarded via `expectedRev`)
/// - 1-tap **Undo** on pending local compaction and curation patches
Future<void> showKnowledgeCompactionSheet(
  BuildContext context, {
  required MobileKnowledgeService knowledgeService,
  String? callerFolderId,
  ValueChanged<MobileKbConsolidationOutcome>? onConsolidationApplied,
}) {
  return showAerospaceSheet<void>(
    context: context,
    maxHeightFactor: 0.90,
    builder: (sheetCtx) => _KnowledgeCompactionSheetBody(
      knowledgeService: knowledgeService,
      callerFolderId: callerFolderId,
      onConsolidationApplied: onConsolidationApplied,
    ),
  );
}

final class _KnowledgeCompactionSheetBody extends StatefulWidget {
  const _KnowledgeCompactionSheetBody({
    required this.knowledgeService,
    this.callerFolderId,
    this.onConsolidationApplied,
  });

  final MobileKnowledgeService knowledgeService;
  final String? callerFolderId;
  final ValueChanged<MobileKbConsolidationOutcome>? onConsolidationApplied;

  @override
  State<_KnowledgeCompactionSheetBody> createState() =>
      _KnowledgeCompactionSheetBodyState();
}

final class _KnowledgeCompactionSheetBodyState
    extends State<_KnowledgeCompactionSheetBody> {
  late CompactionEvalReport _report;
  String? _statusMessage;
  bool _statusIsError = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _report = _evaluate();
  }

  CompactionEvalReport _evaluate() =>
      widget.knowledgeService.evaluateCompaction();

  void _runDryRunPreview() {
    setState(() {
      _report = _evaluate();
      _statusIsError = false;
      _statusMessage = _report.hasChanges
          ? 'Dry-run preview ready: ${_report.proposedOps.length} proposed change${_report.proposedOps.length == 1 ? '' : 's'}.'
          : 'Dry-run complete: taxonomy is already tidy.';
    });
  }

  Future<void> _applyCompaction() async {
    if (_busy) return;
    setState(() => _busy = true);
    final outcome = await widget.knowledgeService.applyCompaction(
      expectedRev: _report.baseRev,
      actor: CurationActor.agent,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _report = _evaluate();
      if (!outcome.result.ok) {
        _statusIsError = true;
        _statusMessage =
            outcome.result.error ?? 'Compaction could not be applied.';
      } else if (outcome.result.appliedOpCount == 0) {
        _statusIsError = false;
        _statusMessage = 'Nothing to compact right now.';
      } else {
        _statusIsError = false;
        final modeLabel = outcome.result.queuedOffline
            ? 'queued locally for sync'
            : 'synced';
        _statusMessage =
            'Applied ${outcome.result.appliedOpCount} compaction change${outcome.result.appliedOpCount == 1 ? '' : 's'} ($modeLabel). 1-tap Undo available below.';
      }
    });
  }

  void _undoPatch(UndoableKnowledgePatch entry) {
    if (_busy) return;
    final res = widget.knowledgeService.undoPatch(
      targetPatchId: entry.patch.patchId,
      actor: CurationActor.user,
      callerFolderId: widget.callerFolderId,
    );
    if (!mounted) return;
    setState(() {
      _report = _evaluate();
      if (res.ok) {
        _statusIsError = false;
        _statusMessage = 'Reverted "${entry.displayTitle}".';
      } else {
        _statusIsError = true;
        _statusMessage = res.error ?? 'Could not revert this patch.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final report = _report;
        final undoable = listUndoableKnowledgePatches(
          widget.knowledgeService,
          callerFolderId: widget.callerFolderId,
        );
        final pendingCount = widget.knowledgeService.pendingOutboxCount;

        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            key: const ValueKey<String>('knowledge-compaction-sheet-scroll'),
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
                        'Tidy & Compaction',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.displayTitle(c.textPrimary),
                      ),
                    ),
                    if (pendingCount > 0)
                      Container(
                        key: const ValueKey<String>(
                          'compaction-sheet-outbox-badge',
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: c.bgAccentSubtle,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: c.accentSecondary.withValues(alpha: 0.55),
                          ),
                        ),
                        child: Text(
                          'Queued · $pendingCount',
                          style: SkyIslandTokens.monoStyle(
                            c.accentSecondary,
                            size: 10,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Lossless auto-gardening: folds synonym tags, prunes cold single-use orphans, and promotes busy Inbox topics. Pinned items are never overwritten.',
                  style: PolyglotTypography.body(c.textSecondary, size: 12.2),
                ),
                const SizedBox(height: 14),
                _CompactionPreviewCard(
                  service: widget.knowledgeService,
                  report: report,
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const ValueKey<String>('compaction-status-banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: _statusIsError
                          ? c.statusDanger.withValues(alpha: 0.14)
                          : c.bgAccentSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _statusIsError
                            ? c.statusDanger.withValues(alpha: 0.55)
                            : c.accentPrimary.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      _statusMessage!,
                      style: PolyglotTypography.uiLabel(
                        _statusIsError ? c.statusDanger : c.textPrimary,
                        size: 12,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey<String>('compaction-dry-run-btn'),
                        onPressed: _busy ? null : _runDryRunPreview,
                        icon: const Icon(Icons.preview_rounded, size: 16),
                        label: const Text(
                          'Dry Run',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        key: const ValueKey<String>('compaction-apply-btn'),
                        onPressed: (_busy || !report.hasChanges)
                            ? null
                            : () => unawaited(_applyCompaction()),
                        icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                        label: const Text(
                          'Apply',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                KnowledgeConsolidationSection(
                  knowledgeService: widget.knowledgeService,
                  callerFolderId: widget.callerFolderId,
                  onConsolidationApplied: widget.onConsolidationApplied,
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Recent Reversible Changes',
                        style: PolyglotTypography.uiLabel(
                          c.textSecondary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '${undoable.length}',
                      style: SkyIslandTokens.monoStyle(c.textMuted, size: 11),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (undoable.isEmpty)
                  Container(
                    key: const ValueKey<String>('compaction-undo-empty'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.bgSubtle,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: Text(
                      'No recent compaction or curation patches to undo.',
                      style: PolyglotTypography.body(c.textMuted, size: 12.2),
                    ),
                  )
                else
                  Column(
                    key: const ValueKey<String>('compaction-undo-section'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < undoable.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        _UndoPatchRow(
                          entry: undoable[i],
                          busy: _busy,
                          onUndo: () => _undoPatch(undoable[i]),
                        ),
                      ],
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

final class _CompactionPreviewCard extends StatelessWidget {
  const _CompactionPreviewCard({
    required this.service,
    required this.report,
  });

  final MobileKnowledgeService service;
  final CompactionEvalReport report;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: const ValueKey<String>('compaction-preview-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                report.hasChanges
                    ? Icons.cleaning_services_rounded
                    : Icons.verified_outlined,
                size: 16,
                color: report.hasChanges ? c.accentPrimary : c.statusOk,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  report.hasChanges
                      ? '${report.proposedOps.length} proposed change${report.proposedOps.length == 1 ? '' : 's'}'
                      : 'Taxonomy is tidy',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _MetricPill(
                  label: 'Active Tags',
                  value: '${report.activeTagsBefore} → ${report.activeTagsAfter}',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MetricPill(
                  label: 'Topic Folders',
                  value:
                      '${report.activeFoldersBefore} → ${report.activeFoldersAfter}',
                ),
              ),
            ],
          ),
          if (report.prunedTagIds.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Cold orphan tags to prune (${report.prunedTagIds.length})',
              style: PolyglotTypography.uiLabel(
                c.textSecondary,
                size: 11.5,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              report.prunedTagIds
                  .take(6)
                  .map((id) => '#${displayKnowledgeTagName(service, id)}')
                  .join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.body(c.textPrimary, size: 12),
            ),
          ],
          if (report.promotedFolderNames.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Inbox topics promoted to folders (${report.promotedFolderNames.length})',
              style: PolyglotTypography.uiLabel(
                c.textSecondary,
                size: 11.5,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              report.promotedFolderNames.join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.body(c.textPrimary, size: 12),
            ),
          ],
        ],
      ),
    );
  }
}

final class _MetricPill extends StatelessWidget {
  const _MetricPill({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: c.bgElevated,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(c.textMuted, size: 10.5),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SkyIslandTokens.monoStyle(
              c.textPrimary,
              size: 12,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

final class _UndoPatchRow extends StatelessWidget {
  const _UndoPatchRow({
    required this.entry,
    required this.busy,
    required this.onUndo,
  });

  final UndoableKnowledgePatch entry;
  final bool busy;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final opCount = entry.patch.ops.length;
    final createdAt = entry.patch.createdAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(entry.patch.createdAtMs)
        : null;
    final timeStr = formatHomeRelativeTime(createdAt);
    final metaParts = <String>[
      '$opCount ${opCount == 1 ? 'change' : 'changes'}',
      if (entry.isPendingOutbox) 'Pending sync' else if (entry.patch.rev != null) 'Rev ${entry.patch.rev}',
      if (timeStr.isNotEmpty) timeStr,
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: entry.isCompaction
              ? c.accentPrimary.withValues(alpha: 0.45)
              : c.borderSubtle,
        ),
      ),
      child: Row(
        children: [
          Icon(
            entry.isCompaction
                ? Icons.auto_fix_high_rounded
                : Icons.history_rounded,
            size: 16,
            color: entry.isCompaction ? c.accentPrimary : c.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  entry.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.8,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  metaParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(c.textMuted, size: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: ValueKey<String>('compaction-undo-btn-${entry.patch.patchId}'),
            onPressed: busy ? null : onUndo,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              minimumSize: const Size(0, 36),
            ),
            child: const Text('Undo'),
          ),
        ],
      ),
    );
  }
}
