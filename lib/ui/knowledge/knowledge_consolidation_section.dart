import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';

/// Stage 2 Knowledge Base Auto-MOC & Consolidation preview/apply/undo section
/// embedded inside [showKnowledgeCompactionSheet] (`ADR 0016 Stage 2`).
///
/// Runs strictly local $O(1)$ Stage A + Stage B consolidation:
/// - `consolidateCards(dryRun: true)` previews proposed Auto-MOC synthesis &
///   card attachments with zero mutations.
/// - `consolidateCards(dryRun: false)` applies reversibly and surfaces an
///   immediate 1-tap `Undo` action (`undoPatch(patchId)`).
final class KnowledgeConsolidationSection extends StatefulWidget {
  const KnowledgeConsolidationSection({
    super.key,
    required this.knowledgeService,
    this.callerFolderId,
    this.onConsolidationApplied,
  });

  final MobileKnowledgeService knowledgeService;
  final String? callerFolderId;
  final ValueChanged<MobileKbConsolidationOutcome>? onConsolidationApplied;

  @override
  State<KnowledgeConsolidationSection> createState() =>
      _KnowledgeConsolidationSectionState();
}

final class _KnowledgeConsolidationSectionState
    extends State<KnowledgeConsolidationSection> {
  MobileKbConsolidationOutcome? _preview;
  String? _lastAppliedPatchId;
  String? _statusMessage;
  bool _statusIsError = false;
  bool _busy = false;

  Future<void> _runDryRun() async {
    if (_busy) return;
    setState(() => _busy = true);
    final outcome = await widget.knowledgeService.consolidateCards(
      dryRun: true,
      callerFolderId: widget.callerFolderId,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _preview = outcome;
      if (!outcome.result.ok) {
        _statusIsError = true;
        _statusMessage =
            outcome.result.error ?? 'Could not preview KB consolidation.';
      } else if (outcome.report.hasChanges) {
        _statusIsError = false;
        _statusMessage =
            'Preview ready: ${outcome.report.proposedOps.length} proposed KB '
            '${outcome.report.proposedOps.length == 1 ? 'change' : 'changes'} '
            '(~${outcome.funnel.estimatedTokens} tok funnel).';
      } else {
        _statusIsError = false;
        _statusMessage =
            'Knowledge cards are already organized (0 Auto-MOC changes needed).';
      }
    });
  }

  Future<void> _applyConsolidation() async {
    if (_busy) return;
    final preview = _preview;
    setState(() => _busy = true);
    final outcome = await widget.knowledgeService.consolidateCards(
      dryRun: false,
      expectedRev: preview?.report.baseRev,
      callerFolderId: widget.callerFolderId,
      actor: CurationActor.librarian,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _preview = outcome;
      if (!outcome.result.ok) {
        _statusIsError = true;
        _statusMessage =
            outcome.result.error ?? 'KB consolidation could not be applied.';
      } else if (outcome.result.appliedOpCount == 0) {
        _statusIsError = false;
        _statusMessage = 'No Knowledge Card updates to apply right now.';
      } else {
        _statusIsError = false;
        _lastAppliedPatchId = outcome.result.patchId;
        final createdCount = outcome.report.createdMocIds.length;
        final attachedCount = outcome.report.attachedCardIds.length;
        _statusMessage =
            'Applied: $createdCount Auto-MOC${createdCount == 1 ? '' : 's'}, '
            '$attachedCount card link${attachedCount == 1 ? '' : 's'}. 1-tap Undo ready.';
      }
    });
    if (outcome.result.ok && outcome.result.appliedOpCount > 0) {
      widget.onConsolidationApplied?.call(outcome);
    }
  }

  void _undoLastApplied() {
    final patchId = _lastAppliedPatchId;
    if (_busy || patchId == null || patchId.isEmpty) return;
    final res = widget.knowledgeService.undoPatch(
      targetPatchId: patchId,
      actor: CurationActor.user,
      callerFolderId: widget.callerFolderId,
    );
    if (!mounted) return;
    setState(() {
      if (res.ok) {
        _lastAppliedPatchId = null;
        _preview = null;
        _statusIsError = false;
        _statusMessage = 'Reverted Auto-MOC consolidation.';
      } else {
        _statusIsError = true;
        _statusMessage = res.error ?? 'Could not revert consolidation patch.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
    final report = _preview?.report;
    final funnel = _preview?.funnel;
    final cardCount = widget.knowledgeService
        .searchCards('', callerFolderId: widget.callerFolderId, limit: 10000)
        .length;
    final hasLiveAppliedPatch =
        _lastAppliedPatchId != null &&
        widget.knowledgeService.store.peekOutbox().any(
          (p) => p.patchId == _lastAppliedPatchId,
        );
    final canApply =
        !_busy &&
        (_preview == null ||
            (_preview!.dryRun && (_preview!.report.hasChanges)));

    return Container(
      key: const ValueKey<String>('kb-consolidation-section'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: palette.studioAccent.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.account_tree_rounded,
                size: 16,
                color: palette.studioAccent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Knowledge Base & Auto-MOC',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.2,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '$cardCount ${cardCount == 1 ? 'card' : 'cards'}',
                style: SkyIslandTokens.monoStyle(c.textMuted, size: 10.8),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Synthesizes grounded Auto-MOC topic hubs (O(1) local funnel) and links unclustered Atomic Cards without touching pinned items.',
            style: PolyglotTypography.body(c.textSecondary, size: 11.8),
          ),
          if (report != null && funnel != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _CompactStat(
                  label: 'New MOCs',
                  value: '${report.createdMocIds.length}',
                ),
                _CompactStat(
                  label: 'Linked',
                  value: '${report.attachedCardIds.length}',
                ),
                _CompactStat(
                  label: 'Pinned Safe',
                  value: '${report.skippedPinnedCardIds.length}',
                ),
                _CompactStat(
                  label: 'Funnel',
                  value: '~${funnel.estimatedTokens} tok',
                ),
              ],
            ),
          ],
          if (_statusMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey<String>('kb-consolidation-status-banner'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: _statusIsError
                    ? c.statusDanger.withValues(alpha: 0.14)
                    : c.bgElevated,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: _statusIsError
                      ? c.statusDanger.withValues(alpha: 0.55)
                      : palette.studioAccent.withValues(alpha: 0.42),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _statusMessage!,
                      style: PolyglotTypography.uiLabel(
                        _statusIsError ? c.statusDanger : c.textPrimary,
                        size: 11.8,
                      ),
                    ),
                  ),
                  if (hasLiveAppliedPatch) ...[
                    const SizedBox(width: 8),
                    OutlinedButton(
                      key: const ValueKey<String>(
                        'kb-consolidation-inline-undo-btn',
                      ),
                      onPressed: _busy ? null : _undoLastApplied,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        minimumSize: const Size(0, 32),
                      ),
                      child: const Text('Undo'),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey<String>('kb-consolidation-dry-run-btn'),
                  onPressed: _busy ? null : () => unawaited(_runDryRun()),
                  icon: const Icon(Icons.preview_rounded, size: 15),
                  label: const Text(
                    'Preview',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey<String>('kb-consolidation-apply-btn'),
                  onPressed: canApply
                      ? () => unawaited(_applyConsolidation())
                      : null,
                  icon: const Icon(Icons.hub_rounded, size: 15),
                  label: const Text(
                    'Consolidate',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _CompactStat extends StatelessWidget {
  const _CompactStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: c.bgElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label ',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 10.5),
          ),
          Text(
            value,
            style: SkyIslandTokens.monoStyle(
              c.textPrimary,
              size: 11.0,
              weight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
