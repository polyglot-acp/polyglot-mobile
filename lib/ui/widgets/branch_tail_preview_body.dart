import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_branches.dart';
import '../../state/transcript_entry_lifecycle.dart';
import 'remote_media_image.dart';
import 'transcript_entry_card.dart';

/// Default cap on `TranscriptEntryCard` widgets instantiated inside the inline
/// fixed-height branch preview body.
const int kDefaultBranchPreviewMaxEntries = 5;

/// Default total character budget scanned backwards from the tail when
/// selecting entries for the inline fixed-height branch preview body.
const int kDefaultBranchPreviewMaxChars = 2400;

/// Single-entry character tail cap inside the inline preview so a very long
/// streaming response does not re-parse tens of thousands of offscreen
/// characters on every token delta (the fullscreen reader renders full text).
const int kDefaultBranchPreviewEntryMaxChars = 2200;

/// Tail window selection result for [BranchTailPreviewBody].
@immutable
final class BranchPreviewTailSelection {
  const BranchPreviewTailSelection({
    required this.entries,
    required this.totalEntryCount,
    required this.truncatedEntries,
    required this.truncatedText,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final int totalEntryCount;
  final bool truncatedEntries;
  final bool truncatedText;

  bool get isTruncated => truncatedEntries || truncatedText;
}

/// Selects only the visible tail subset of [entries] for inline fixed-height
/// branch preview rendering.
///
/// Always retains at least the latest entry and bounds both entry count and
/// text length so large branches remain $O(1)$ to lay out inline.
BranchPreviewTailSelection selectBranchPreviewTailEntries(
  List<HubRemoteTranscriptEntry> entries, {
  bool showChainOfThought = true,
  int maxEntries = kDefaultBranchPreviewMaxEntries,
  int maxTotalChars = kDefaultBranchPreviewMaxChars,
  int maxSingleEntryChars = kDefaultBranchPreviewEntryMaxChars,
}) {
  if (entries.isEmpty) {
    return const BranchPreviewTailSelection(
      entries: <HubRemoteTranscriptEntry>[],
      totalEntryCount: 0,
      truncatedEntries: false,
      truncatedText: false,
    );
  }

  final selectedReversed = <HubRemoteTranscriptEntry>[];
  var remainingChars = maxTotalChars;
  var truncatedText = false;
  var visibleCount = 0;
  var budgetExhausted = false;

  for (var i = entries.length - 1; i >= 0; i--) {
    final raw = entries[i];
    if (!showChainOfThought && isThoughtTranscriptEntryType(raw.type)) {
      continue;
    }
    visibleCount++;
    if (budgetExhausted || selectedReversed.length >= maxEntries) {
      continue;
    }
    final cost = raw.text.length + (raw.output?.length ?? 0) + 120;
    if (selectedReversed.isNotEmpty && remainingChars - cost < 0) {
      budgetExhausted = true;
      continue;
    }

    var effective = raw;
    if (raw.text.length > maxSingleEntryChars) {
      final tailSlice = _tailExcerpt(raw.text, maxSingleEntryChars);
      effective = raw.copyWith(text: tailSlice);
      truncatedText = true;
    }
    selectedReversed.add(effective);
    remainingChars -= cost;
  }

  final ordered = selectedReversed.reversed.toList(growable: false);
  return BranchPreviewTailSelection(
    entries: ordered,
    totalEntryCount: visibleCount,
    truncatedEntries: ordered.length < visibleCount,
    truncatedText: truncatedText,
  );
}

String _tailExcerpt(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  final rawStart = text.length - maxChars;
  final newlineIdx = text.indexOf('\n', rawStart);
  var start = (newlineIdx != -1 && newlineIdx < text.length - 64)
      ? newlineIdx + 1
      : rawStart;
  // Avoid splitting a UTF-16 surrogate pair when slicing from the tail.
  if (start > 0 &&
      start < text.length &&
      text.codeUnitAt(start) >= 0xDC00 &&
      text.codeUnitAt(start) <= 0xDFFF) {
    start++;
  }
  return '…\n${text.substring(start)}';
}

/// Fixed-height, non-scrolling tail preview body for a single ADR 0007 side
/// branch.
///
/// Decoupled from `InlineAnchorBranchStrip` so future multi-way swipeable
/// branch cards (Waves 2 & 3) can reuse the exact same preview viewport without
/// rework.
///
/// Guarantees:
/// - Uniform fixed height (~40% of available viewport height) shared across all
///   branches so streaming output and tab switching never jump mainline scroll
///   position.
/// - Zero nested vertical `Scrollable` widgets (never competes with mainline
///   scroll gestures).
/// - Tail-only `TranscriptEntryCard` instantiation via
///   [selectBranchPreviewTailEntries].
/// - Short content aligns naturally to the top; overflowing/streaming content
///   anchors to the bottom to keep live tail tokens visible.
final class BranchTailPreviewBody extends StatelessWidget {
  const BranchTailPreviewBody({
    super.key,
    required this.branch,
    required this.entries,
    required this.height,
    required this.showChainOfThought,
    required this.attachmentsForEntry,
    required this.onOpenFullscreenReader,
    this.onTapLink,
    this.remoteMediaContext,
  });

  final PdaSideBranch branch;
  final List<HubRemoteTranscriptEntry> entries;
  final double height;
  final bool showChainOfThought;
  final List<PdaEntryAttachmentSummary> Function(String entryId)
  attachmentsForEntry;
  final VoidCallback onOpenFullscreenReader;
  final void Function(String url, String title)? onTapLink;
  final PdaRemoteMediaContext? remoteMediaContext;

  /// Resolves the uniform fixed preview body height (~40% of available viewport
  /// height excluding safe-area insets) shared across all side branches.
  static double resolvePreviewHeight(BuildContext context) {
    final availableHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    return (availableHeight * 0.40).clamp(160.0, 420.0);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tail = selectBranchPreviewTailEntries(
      entries,
      showChainOfThought: showChainOfThought,
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onOpenFullscreenReader,
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
              child: tail.entries.isEmpty
                  ? _buildEmptyState(colors)
                  : ClipRect(
                      child: CustomSingleChildLayout(
                        delegate: const _TailAnchorLayoutDelegate(),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final entry in tail.entries)
                              TranscriptEntryCard(
                                key: ValueKey<String>(
                                  'branch_${branch.branchId}_${entry.id}',
                                ),
                                entry: entry,
                                compact: true,
                                showSpeakerHeader: false,
                                fallbackSpeakerLabel: branch.displayLabel,
                                attachments: attachmentsForEntry(entry.id),
                                onTapLink: onTapLink,
                                remoteMediaContext: remoteMediaContext,
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
            if (tail.isTruncated)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 26,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          colors.bgElevated,
                          colors.bgElevated.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (tail.totalEntryCount > 0)
              Positioned(
                right: 8,
                bottom: 6,
                child: Material(
                  color: colors.bgSubtle.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    key: ValueKey<String>(
                      'branch-read-full-pill-${branch.branchId}',
                    ),
                    borderRadius: BorderRadius.circular(999),
                    onTap: onOpenFullscreenReader,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: colors.borderSubtle),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.open_in_full_rounded,
                            size: 11,
                            color: colors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            tail.isTruncated
                                ? 'Read all (${tail.totalEntryCount})'
                                : 'Expand',
                            style: PolyglotTypography.monoBadge(
                              colors.textSecondary,
                              size: 9.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(PolyglotColors colors) {
    if (branch.isRunning) {
      return Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              StatusDot(
                color: colors.accentPrimary,
                size: 6,
                pulsing: true,
                glow: true,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Running ${branch.displayLabel}…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          'No messages in ${branch.displayLabel} yet.',
          style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
        ),
      ),
    );
  }
}

/// Top-aligns short branch content and bottom-anchors overflowing/streaming
/// content inside a clipped fixed-height box with zero nested scrollables.
final class _TailAnchorLayoutDelegate extends SingleChildLayoutDelegate {
  const _TailAnchorLayoutDelegate();

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: constraints.maxWidth,
        maxWidth: constraints.maxWidth,
        minHeight: 0,
        maxHeight: double.infinity,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    if (childSize.height <= size.height) {
      return Offset.zero;
    }
    return Offset(0, size.height - childSize.height);
  }

  @override
  bool shouldRelayout(covariant _TailAnchorLayoutDelegate oldDelegate) => false;
}
