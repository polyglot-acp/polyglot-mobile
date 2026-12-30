import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_branches.dart';
import '../../state/transcript_entry_lifecycle.dart';
import '../widgets/remote_media_image.dart';
import '../widgets/transcript_entry_card.dart';

/// Opens a fullscreen reader route displaying the complete transcript of an
/// ADR 0007 side branch without competing with mainline scroll gestures.
///
/// Decoupled from `InlineAnchorBranchStrip` so future swipeable branch cards
/// (Waves 2 & 3) can open the exact same reader screen.
Future<void> openBranchFullscreenReader(
  BuildContext context, {
  required PdaSideBranch initialBranch,
  required List<HubRemoteTranscriptEntry> initialEntries,
  required bool showChainOfThought,
  required List<PdaEntryAttachmentSummary> Function(String entryId)
  attachmentsForEntry,
  Listenable? liveListenable,
  PdaSideBranch? Function(String branchId)? liveBranchResolver,
  List<HubRemoteTranscriptEntry> Function(String branchId)? liveEntriesResolver,
  void Function(String url, String title)? onTapLink,
  PdaRemoteMediaContext? remoteMediaContext,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => BranchFullscreenReaderScreen(
        initialBranch: initialBranch,
        initialEntries: initialEntries,
        showChainOfThought: showChainOfThought,
        attachmentsForEntry: attachmentsForEntry,
        liveListenable: liveListenable,
        liveBranchResolver: liveBranchResolver,
        liveEntriesResolver: liveEntriesResolver,
        onTapLink: onTapLink,
        remoteMediaContext: remoteMediaContext,
      ),
    ),
  );
}

/// Fullscreen lazily-built transcript reader for a single side branch.
final class BranchFullscreenReaderScreen extends StatelessWidget {
  const BranchFullscreenReaderScreen({
    super.key,
    required this.initialBranch,
    required this.initialEntries,
    required this.showChainOfThought,
    required this.attachmentsForEntry,
    this.liveListenable,
    this.liveBranchResolver,
    this.liveEntriesResolver,
    this.onTapLink,
    this.remoteMediaContext,
  });

  final PdaSideBranch initialBranch;
  final List<HubRemoteTranscriptEntry> initialEntries;
  final bool showChainOfThought;
  final List<PdaEntryAttachmentSummary> Function(String entryId)
  attachmentsForEntry;
  final Listenable? liveListenable;
  final PdaSideBranch? Function(String branchId)? liveBranchResolver;
  final List<HubRemoteTranscriptEntry> Function(String branchId)?
  liveEntriesResolver;
  final void Function(String url, String title)? onTapLink;
  final PdaRemoteMediaContext? remoteMediaContext;

  @override
  Widget build(BuildContext context) {
    final listenable = liveListenable;
    if (listenable == null) {
      return _buildScaffold(
        context,
        branch: initialBranch,
        entries: initialEntries,
      );
    }
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final branch =
            liveBranchResolver?.call(initialBranch.branchId) ?? initialBranch;
        final entries =
            liveEntriesResolver?.call(initialBranch.branchId) ?? initialEntries;
        return _buildScaffold(context, branch: branch, entries: entries);
      },
    );
  }

  Widget _buildScaffold(
    BuildContext context, {
    required PdaSideBranch branch,
    required List<HubRemoteTranscriptEntry> entries,
  }) {
    final colors = context.colors;
    final visibleEntries = showChainOfThought
        ? entries
        : entries
              .where((e) => !isThoughtTranscriptEntryType(e.type))
              .toList(growable: false);
    final statusColor = branch.isError
        ? colors.statusDanger
        : branch.isRunning
        ? colors.accentPrimary
        : branch.isLanded && !branch.hasUnlandedUpdates
        ? colors.statusOk
        : colors.textMuted;
    final statusLabel = branch.isRunning
        ? 'Running'
        : branch.isError
        ? 'Error'
        : branch.isLanded && !branch.hasUnlandedUpdates
        ? 'Landed'
        : branch.isLanded
        ? 'Updated'
        : 'Branch';

    return Scaffold(
      key: ValueKey<String>('branch-fullscreen-reader-${branch.branchId}'),
      backgroundColor: colors.bgCanvas,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              decoration: BoxDecoration(
                color: colors.bgElevated,
                border: Border(bottom: BorderSide(color: colors.borderSubtle)),
              ),
              child: Row(
                children: [
                  StatusDot(
                    color: statusColor,
                    size: 6.5,
                    pulsing: branch.isRunning,
                    glow: branch.isRunning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          branch.displayLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 14,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$statusLabel · ${visibleEntries.length} '
                          '${visibleEntries.length == 1 ? 'message' : 'messages'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            statusColor,
                            size: 10,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey<String>('branch-reader-close'),
                    tooltip: 'Close branch reader',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: visibleEntries.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          branch.isRunning
                              ? 'Running ${branch.displayLabel}…'
                              : 'No messages in ${branch.displayLabel} yet.',
                          textAlign: TextAlign.center,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 13,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      key: ValueKey<String>(
                        'branch-reader-list-${branch.branchId}',
                      ),
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                      itemCount: visibleEntries.length,
                      itemBuilder: (context, index) {
                        final entry = visibleEntries[index];
                        return TranscriptEntryCard(
                          key: ValueKey<String>(
                            'reader_${branch.branchId}_${entry.id}',
                          ),
                          entry: entry,
                          compact: false,
                          showSpeakerHeader: false,
                          fallbackSpeakerLabel: branch.displayLabel,
                          attachments: attachmentsForEntry(entry.id),
                          onTapLink: onTapLink,
                          remoteMediaContext: remoteMediaContext,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
