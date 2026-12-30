import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_branches.dart';
import '../sheets/branch_fullscreen_reader_screen.dart';
import 'branch_tail_preview_body.dart';
import 'remote_media_image.dart';

/// ADR 0007 v2 inline side-branch strip anchored directly beneath its
/// triggering `user_prompt` inside the mobile transcript list.
///
/// Consumes the pre-indexed per-`branchId` entry map instead of scanning the
/// full transcript on every build, enforces a uniform fixed preview height
/// (~40% viewport height) with tail-only card rendering and zero nested
/// vertical scrolling, isolates background-branch updates from rebuilding the
/// visible branch body, and opens [BranchFullscreenReaderScreen] on tap.
final class InlineAnchorBranchStrip extends StatefulWidget {
  const InlineAnchorBranchStrip({
    super.key,
    required this.anchorEntryId,
    required this.branches,
    required this.branchEntriesById,
    required this.replyTargetBranchId,
    required this.busy,
    required this.attachmentsForEntry,
    required this.onToggleReplyTarget,
    required this.onLandBranch,
    required this.onPruneBranch,
    required this.onCancelBranch,
    this.isOrphan = false,
    this.showChainOfThought = true,
    this.onTapLink,
    this.remoteMediaContext,
    this.liveListenable,
    this.liveBranchResolver,
    this.liveEntriesResolver,
  });

  final String anchorEntryId;
  final List<PdaSideBranch> branches;

  /// Pre-indexed non-detached side-branch entries keyed by `branchId`.
  /// Unchanged branches retain `identical()` list references across deltas.
  final Map<String, List<HubRemoteTranscriptEntry>> branchEntriesById;
  final String? replyTargetBranchId;
  final bool busy;
  final List<PdaEntryAttachmentSummary> Function(String entryId)
  attachmentsForEntry;
  final ValueChanged<PdaSideBranch?> onToggleReplyTarget;
  final ValueChanged<PdaSideBranch> onLandBranch;
  final ValueChanged<PdaSideBranch> onPruneBranch;
  final ValueChanged<PdaSideBranch> onCancelBranch;
  final void Function(String url, String title)? onTapLink;

  /// Optional remote node media context for streaming Desktop images & GIFs.
  final PdaRemoteMediaContext? remoteMediaContext;

  /// True when the anchor `user_prompt` is not present in the currently loaded
  /// mainline transcript window (e.g. older pagination page or pre-echo state).
  final bool isOrphan;

  /// Pure display preference controlling whether `thought` / `agent_thought`
  /// entries render inside the expanded side-branch transcript.
  final bool showChainOfThought;

  /// Optional live reactive hooks forwarded to [BranchFullscreenReaderScreen]
  /// so streaming updates remain visible while reading a branch fullscreen.
  final Listenable? liveListenable;
  final PdaSideBranch? Function(String branchId)? liveBranchResolver;
  final List<HubRemoteTranscriptEntry> Function(String branchId)?
  liveEntriesResolver;

  @override
  State<InlineAnchorBranchStrip> createState() =>
      _InlineAnchorBranchStripState();
}

final class _InlineAnchorBranchStripState
    extends State<InlineAnchorBranchStrip> {
  String? _selectedBranchId;
  bool _expanded = true;

  // Memoized visible branch body so background-branch streaming/status updates
  // short-circuit Flutter's Element diff (identical widget -> 0 body rebuilds).
  ({
    PdaSideBranch branch,
    List<HubRemoteTranscriptEntry> entries,
    bool showCot,
    double height,
    Brightness brightness,
    Color elevatedColor,
    Color accentColor,
    PdaRemoteMediaContext? mediaContext,
    Widget widget,
  })?
  _cachedBody;

  // Per-branch memoized tab pills so status changes on a background branch
  // rebuild only that branch's tab pill.
  final Map<
    String,
    ({
      PdaSideBranch branch,
      bool selected,
      bool isReplyTarget,
      Brightness brightness,
      Color accentColor,
      Widget widget,
    })
  >
  _cachedTabPills =
      <
        String,
        ({
          PdaSideBranch branch,
          bool selected,
          bool isReplyTarget,
          Brightness brightness,
          Color accentColor,
          Widget widget,
        })
      >{};

  PdaSideBranch _resolveSelectedBranch(List<PdaSideBranch> visible) {
    if (_selectedBranchId != null) {
      for (final b in visible) {
        if (b.branchId == _selectedBranchId) return b;
      }
    }
    if (widget.replyTargetBranchId != null) {
      for (final b in visible) {
        if (b.branchId == widget.replyTargetBranchId) return b;
      }
    }
    for (final b in visible) {
      if (!b.isLanded || b.hasUnlandedUpdates) return b;
    }
    return visible.first;
  }

  static bool _sameRemoteMediaContext(
    PdaRemoteMediaContext? a,
    PdaRemoteMediaContext? b,
  ) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.nodeId == b.nodeId &&
        a.workspacePath == b.workspacePath &&
        identical(a.cache, b.cache);
  }

  @override
  void didUpdateWidget(covariant InlineAnchorBranchStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final replyId = widget.replyTargetBranchId;
    if (replyId != null &&
        replyId != oldWidget.replyTargetBranchId &&
        widget.branches.any((b) => !b.isDetached && b.branchId == replyId)) {
      _selectedBranchId = replyId;
      _expanded = true;
    }
  }

  void _openReaderFor(
    PdaSideBranch selected,
    List<HubRemoteTranscriptEntry> initialEntries,
  ) {
    unawaited(
      openBranchFullscreenReader(
        context,
        initialBranch: selected,
        initialEntries: initialEntries,
        showChainOfThought: widget.showChainOfThought,
        attachmentsForEntry: widget.attachmentsForEntry,
        liveListenable: widget.liveListenable,
        liveBranchResolver: widget.liveBranchResolver,
        liveEntriesResolver: widget.liveEntriesResolver,
        onTapLink: widget.onTapLink,
        remoteMediaContext: widget.remoteMediaContext,
      ),
    );
  }

  Widget _resolveCachedBody({
    required BuildContext context,
    required PolyglotColors colors,
    required Brightness brightness,
    required PdaSideBranch selected,
    required List<HubRemoteTranscriptEntry> selectedEntries,
    required double previewHeight,
    required String stripKeySuffix,
  }) {
    final cached = _cachedBody;
    if (cached != null &&
        cached.branch == selected &&
        identical(cached.entries, selectedEntries) &&
        cached.showCot == widget.showChainOfThought &&
        cached.height == previewHeight &&
        cached.brightness == brightness &&
        cached.elevatedColor == colors.bgElevated &&
        cached.accentColor == colors.accentPrimary &&
        _sameRemoteMediaContext(
          cached.mediaContext,
          widget.remoteMediaContext,
        )) {
      return cached.widget;
    }

    final nextBody = BranchTailPreviewBody(
      key: ValueKey<String>(
        'branch-preview-body-$stripKeySuffix-${selected.branchId}',
      ),
      branch: selected,
      entries: selectedEntries,
      height: previewHeight,
      showChainOfThought: widget.showChainOfThought,
      attachmentsForEntry: widget.attachmentsForEntry,
      onOpenFullscreenReader: () => _openReaderFor(selected, selectedEntries),
      onTapLink: widget.onTapLink,
      remoteMediaContext: widget.remoteMediaContext,
    );

    _cachedBody = (
      branch: selected,
      entries: selectedEntries,
      showCot: widget.showChainOfThought,
      height: previewHeight,
      brightness: brightness,
      elevatedColor: colors.bgElevated,
      accentColor: colors.accentPrimary,
      mediaContext: widget.remoteMediaContext,
      widget: nextBody,
    );
    return nextBody;
  }

  Widget _resolveCachedTabPill({
    required PdaSideBranch branch,
    required bool selected,
    required bool isReplyTarget,
    required Brightness brightness,
    required Color accentColor,
  }) {
    final cached = _cachedTabPills[branch.branchId];
    if (cached != null &&
        cached.branch == branch &&
        cached.selected == selected &&
        cached.isReplyTarget == isReplyTarget &&
        cached.brightness == brightness &&
        cached.accentColor == accentColor) {
      return cached.widget;
    }
    final pill = _InlineBranchTab(
      key: ValueKey<String>('branch-tab-${branch.branchId}'),
      branch: branch,
      selected: selected,
      isReplyTarget: isReplyTarget,
      onTap: () => setState(() {
        _selectedBranchId = branch.branchId;
        _expanded = true;
      }),
    );
    _cachedTabPills[branch.branchId] = (
      branch: branch,
      selected: selected,
      isReplyTarget: isReplyTarget,
      brightness: brightness,
      accentColor: accentColor,
      widget: pill,
    );
    return pill;
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.branches
        .where((b) => !b.isDetached)
        .toList(growable: false);
    if (!shouldShowAnchorBranchStrip(visible)) {
      return const SizedBox.shrink();
    }

    final colors = context.colors;
    final brightness = Theme.of(context).brightness;
    final selected = _resolveSelectedBranch(visible);
    final isReplyTarget = widget.replyTargetBranchId == selected.branchId;
    final anyRunning = visible.any((b) => b.isRunning);
    final selectedEntries =
        widget.branchEntriesById[selected.branchId] ??
        const <HubRemoteTranscriptEntry>[];
    final stripKeySuffix = widget.anchorEntryId.isEmpty
        ? 'orphan'
        : widget.anchorEntryId;

    // Prune stale tab cache entries for disposed/removed branches.
    if (_cachedTabPills.length > visible.length) {
      final liveIds = <String>{for (final b in visible) b.branchId};
      _cachedTabPills.removeWhere((id, _) => !liveIds.contains(id));
    }

    final previewHeight = BranchTailPreviewBody.resolvePreviewHeight(context);

    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 10),
      child: Container(
        key: ValueKey<String>('inline-branch-strip-$stripKeySuffix'),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isReplyTarget
                ? colors.accentPrimary.withValues(alpha: 0.8)
                : anyRunning
                ? colors.accentPrimary.withValues(alpha: 0.45)
                : colors.borderSubtle,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header: split indicator + horizontally scrollable branch tabs +
            // fullscreen reader trigger + collapse toggle.
            Container(
              padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
              decoration: BoxDecoration(
                color: colors.bgSubtle.withValues(alpha: 0.65),
                borderRadius: BorderRadius.vertical(
                  top: const Radius.circular(13),
                  bottom: _expanded ? Radius.zero : const Radius.circular(13),
                ),
                border: _expanded
                    ? Border(bottom: BorderSide(color: colors.borderSubtle))
                    : null,
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.call_split_rounded,
                    size: 14,
                    color: colors.accentPrimary,
                  ),
                  if (widget.isOrphan) ...[
                    const SizedBox(width: 5),
                    Text(
                      'BRANCHES',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 9.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final branch in visible) ...[
                            _resolveCachedTabPill(
                              branch: branch,
                              selected: branch.branchId == selected.branchId,
                              isReplyTarget:
                                  branch.branchId == widget.replyTargetBranchId,
                              brightness: brightness,
                              accentColor: colors.accentPrimary,
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    ),
                  ),
                  InkWell(
                    key: ValueKey<String>(
                      'branch-strip-expand-$stripKeySuffix',
                    ),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _openReaderFor(selected, selectedEntries),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.open_in_full_rounded,
                        size: 15,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                  InkWell(
                    key: ValueKey<String>(
                      'branch-strip-toggle-$stripKeySuffix',
                    ),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 18,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_expanded) ...[
              _resolveCachedBody(
                context: context,
                colors: colors,
                brightness: brightness,
                selected: selected,
                selectedEntries: selectedEntries,
                previewHeight: previewHeight,
                stripKeySuffix: stripKeySuffix,
              ),
              _buildFooterActions(
                colors,
                selected: selected,
                isReplyTarget: isReplyTarget,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFooterActions(
    PolyglotColors colors, {
    required PdaSideBranch selected,
    required bool isReplyTarget,
  }) {
    final statusLabel = selected.isRunning
        ? 'Running'
        : selected.isError
        ? 'Error'
        : selected.isLanded && !selected.hasUnlandedUpdates
        ? 'Landed'
        : selected.isLanded
        ? 'Updated'
        : selected.agentProfileId;
    final canLand = !selected.isLanded || selected.hasUnlandedUpdates;

    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.bgSubtle.withValues(alpha: 0.55),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(13)),
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 72),
            child: Text(
              statusLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                selected.isError
                    ? colors.statusDanger
                    : selected.isRunning
                    ? colors.accentPrimary
                    : selected.isLanded && !selected.hasUnlandedUpdates
                    ? colors.statusOk
                    : colors.textMuted,
                size: 10,
                weight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected.isRunning) ...[
                      _InlineBranchActionButton(
                        key: ValueKey<String>(
                          'branch-cancel-${selected.branchId}',
                        ),
                        icon: Icons.stop_rounded,
                        label: 'Stop',
                        color: colors.statusDanger,
                        onTap: () => widget.onCancelBranch(selected),
                      ),
                      const SizedBox(width: 5),
                    ],
                    _InlineBranchActionButton(
                      key: ValueKey<String>(
                        'branch-reply-${selected.branchId}',
                      ),
                      icon: isReplyTarget
                          ? Icons.check_rounded
                          : Icons.reply_rounded,
                      label: isReplyTarget ? 'Replying' : 'Follow up',
                      color: isReplyTarget
                          ? colors.accentPrimary
                          : colors.textSecondary,
                      filled: isReplyTarget,
                      onTap: () => widget.onToggleReplyTarget(
                        isReplyTarget ? null : selected,
                      ),
                    ),
                    if (canLand) ...[
                      const SizedBox(width: 5),
                      _InlineBranchActionButton(
                        key: ValueKey<String>(
                          'branch-land-${selected.branchId}',
                        ),
                        icon: Icons.merge_rounded,
                        label: selected.isLanded ? 'Re-land' : 'Land',
                        color: colors.accentPrimary,
                        disabled: widget.busy,
                        onTap: () => widget.onLandBranch(selected),
                      ),
                    ],
                    const SizedBox(width: 5),
                    _InlineBranchActionButton(
                      key: ValueKey<String>(
                        'branch-prune-${selected.branchId}',
                      ),
                      icon: Icons.close_rounded,
                      label: 'Prune',
                      color: colors.statusDanger,
                      disabled: widget.busy,
                      onTap: () => widget.onPruneBranch(selected),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _InlineBranchTab extends StatelessWidget {
  const _InlineBranchTab({
    super.key,
    required this.branch,
    required this.selected,
    required this.isReplyTarget,
    required this.onTap,
  });

  final PdaSideBranch branch;
  final bool selected;
  final bool isReplyTarget;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final dotColor = branch.isError
        ? colors.statusDanger
        : branch.isRunning
        ? colors.accentPrimary
        : branch.isLanded && !branch.hasUnlandedUpdates
        ? colors.statusOk
        : colors.textMuted;

    return Material(
      color: selected ? colors.bgAccentSubtle : colors.bgElevated,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary
                  : isReplyTarget
                  ? colors.accentPrimary.withValues(alpha: 0.6)
                  : colors.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusDot(
                color: dotColor,
                size: 5.5,
                pulsing: branch.isRunning,
                glow: branch.isRunning,
              ),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 135),
                child: Text(
                  branch.displayLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    selected ? colors.accentPrimary : colors.textSecondary,
                    size: 10.5,
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              if (branch.isLanded && !branch.hasUnlandedUpdates) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.check_rounded,
                  size: 11,
                  color: colors.statusOk,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _InlineBranchActionButton extends StatelessWidget {
  const _InlineBranchActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.filled = false,
    this.disabled = false,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final bool filled;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final effectiveColor = disabled ? colors.textMuted : color;
    return Material(
      color: filled ? colors.bgAccentSubtle : colors.bgElevated,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: disabled ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: disabled
                  ? colors.borderSubtle
                  : filled
                  ? color
                  : color.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12.5, color: effectiveColor),
              const SizedBox(width: 4),
              Text(
                label,
                style: PolyglotTypography.monoBadge(
                  effectiveColor,
                  size: 10.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
