part of 'transcript_entry_card.dart';

/// Compact collapsible Aerospace timeline grouping consecutive `thought` and
/// `tool_call` entries into a single quiet bar so tool-heavy turns stay easy to
/// scan on mobile screens.
final class ActivityStepGroupCard extends StatefulWidget {
  const ActivityStepGroupCard({
    super.key,
    required this.entries,
    this.showSpeakerHeader = false,
    this.fallbackSpeakerLabel,
    this.onTapLink,
    this.onOpenSessionPortal,
    this.isExpanded,
    this.onExpandedChanged,
    this.isStepExpanded,
    this.onStepExpandedChanged,
    this.onThoughtEngaged,
    this.isRemoteSession = false,
    this.catalogOverlay,
    this.remoteMediaContext,
    this.onRequestEntryDetail,
    this.onCollapseEntryDetail,
    this.onRetryEntryDetail,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final bool showSpeakerHeader;
  final String? fallbackSpeakerLabel;
  final void Function(String url, String title)? onTapLink;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;

  /// Optional controlled expanded state lifted by a parent timeline container.
  final bool? isExpanded;

  /// Callback invoked when the user toggles the group header.
  final ValueChanged<bool>? onExpandedChanged;

  /// Optional controlled expanded state resolver for member steps.
  final bool Function(HubRemoteTranscriptEntry entry)? isStepExpanded;

  /// Optional controlled toggle handler for member steps.
  final void Function(HubRemoteTranscriptEntry entry, bool expanded)?
  onStepExpandedChanged;

  /// Optional callback invoked when the user engages with a streaming thought
  /// body inside this group.
  final ValueChanged<HubRemoteTranscriptEntry>? onThoughtEngaged;

  /// Whether this activity group belongs to a remote catalog session.
  final bool isRemoteSession;

  /// Optional ADR 0007 catalog overlay for member entries.
  final PdaRemoteSessionCatalogOverlay? catalogOverlay;

  /// Optional remote node media context for lazy HTTP tool image assets.
  final PdaRemoteMediaContext? remoteMediaContext;

  /// Invoked when the user expands a remote member entry.
  final ValueChanged<HubRemoteTranscriptEntry>? onRequestEntryDetail;

  /// Invoked when a remote member entry (or the whole group) collapses.
  final ValueChanged<HubRemoteTranscriptEntry>? onCollapseEntryDetail;

  /// Invoked when the user taps manual Retry on a remote member entry.
  final ValueChanged<HubRemoteTranscriptEntry>? onRetryEntryDetail;

  @override
  State<ActivityStepGroupCard> createState() => _ActivityStepGroupCardState();
}

final class _ActivityStepGroupCardState extends State<ActivityStepGroupCard> {
  bool _expanded = false;

  bool get _effectiveExpanded => widget.isExpanded ?? _expanded;

  void _toggleExpanded() {
    final next = !_effectiveExpanded;
    widget.onExpandedChanged?.call(next);
    if (widget.isExpanded == null) {
      setState(() => _expanded = next);
    }
    if (widget.isRemoteSession) {
      if (!next) {
        for (final entry in widget.entries) {
          widget.onCollapseEntryDetail?.call(entry);
        }
      } else {
        for (final entry in widget.entries) {
          if (widget.isStepExpanded?.call(entry) ?? false) {
            widget.onRequestEntryDetail?.call(entry);
          }
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entries = widget.entries;
    final anyRunning = entries.any(isHubToolRunning);
    final presentations = <PolyglotToolPresentation?>[
      for (final e in entries)
        presentHubTranscriptToolCallInContext(
          context,
          e,
          catalogMeta: widget.catalogOverlay?.entryMeta(e.id),
        ),
    ];
    final anyFailed =
        entries.any((e) => isHubToolErrorStatus(e.status)) ||
        presentations.any((p) => p?.isError ?? false);
    final dotColor = anyFailed
        ? colors.statusDanger
        : anyRunning
        ? colors.accentPrimary
        : colors.statusOk;

    final thoughtCount = entries
        .where((e) => e.type == 'thought' || e.type == 'agent_thought')
        .length;
    final toolCount = entries.length - thoughtCount;
    final singlePresentation = entries.length == 1 ? presentations.first : null;
    final isSingleSessionPortal =
        singlePresentation != null &&
        singlePresentation.category == PolyglotToolCategory.sessionPortal;
    final primaryPortal = resolveLatestMobileSessionPortal(
      context,
      presentations: presentations,
      override: widget.onOpenSessionPortal,
    );
    final summary = _buildSummary(
      entries: entries,
      singlePresentation: singlePresentation,
      isSingleSessionPortal: isSingleSessionPortal,
      thoughtCount: thoughtCount,
      toolCount: toolCount,
      anyRunning: anyRunning,
    );
    final isExpanded = _effectiveExpanded;

    final firstEntry = entries.isNotEmpty ? entries.first : null;
    final speakerLabel =
        (firstEntry?.modelLabel != null && firstEntry!.modelLabel!.isNotEmpty)
        ? firstEntry.modelLabel!
        : (widget.fallbackSpeakerLabel?.trim() ?? '');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showSpeakerHeader &&
              (speakerLabel.isNotEmpty || anyRunning))
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 5),
              child: Row(
                children: [
                  StatusDot(
                    color: anyRunning ? colors.accentPrimary : colors.textMuted,
                    size: 5.5,
                    pulsing: anyRunning,
                    glow: anyRunning,
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      speakerLabel.isNotEmpty ? speakerLabel : 'Working…',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        anyRunning && speakerLabel.isEmpty
                            ? colors.accentPrimary
                            : colors.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: colors.bgSubtle.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: anyFailed
                    ? colors.statusDanger.withValues(alpha: 0.65)
                    : colors.borderSubtle,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  button: true,
                  expanded: isExpanded,
                  label: '$summary, ${isExpanded ? "expanded" : "collapsed"}',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _toggleExpanded,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final maxRowWidth = constraints.maxWidth;
                            final portalMaxWidth = maxRowWidth.isFinite
                                ? (maxRowWidth - 180.0).clamp(0.0, 140.0)
                                : 140.0;
                            final showInlinePortal =
                                primaryPortal != null &&
                                portalMaxWidth >= 70.0;
                            return Row(
                              children: [
                                StatusDot(
                                  color: dotColor,
                                  size: 5.5,
                                  pulsing: anyRunning,
                                  glow: anyRunning,
                                ),
                                const SizedBox(width: 8),
                                if (singlePresentation != null) ...[
                                  PolyglotToolBadge(
                                    presentation: singlePresentation,
                                    iconOnly: isSingleSessionPortal,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Expanded(
                                  child: Text(
                                    summary,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.uiLabel(
                                      anyFailed
                                          ? colors.statusDanger
                                          : colors.textSecondary,
                                      size: 12,
                                    ),
                                  ),
                                ),
                                if (showInlinePortal) ...[
                                  const SizedBox(width: 6),
                                  PolyglotToolPortalChip(
                                    key: ValueKey<String>(
                                      'activity-group-portal-${entries.first.id}',
                                    ),
                                    presentation: primaryPortal.presentation,
                                    onOpenPortal: primaryPortal.onOpenPortal,
                                    compact: true,
                                    maxWidth: portalMaxWidth,
                                    labelOverride: isSingleSessionPortal
                                        ? 'Open'
                                        : null,
                                  ),
                                ],
                                const SizedBox(width: 6),
                                Icon(
                                  isExpanded
                                      ? Icons.keyboard_arrow_down_rounded
                                      : Icons.keyboard_arrow_right_rounded,
                                  size: 18,
                                  color: colors.textMuted,
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                if (isExpanded)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final entry in entries)
                          TranscriptEntryCard(
                            key: ValueKey('step_${entry.id}'),
                            entry: entry,
                            compact: true,
                            showSpeakerHeader: false,
                            onTapLink: widget.onTapLink,
                            onOpenSessionPortal: widget.onOpenSessionPortal,
                            isExpanded: widget.isStepExpanded?.call(entry),
                            onExpandedChanged:
                                widget.onStepExpandedChanged == null
                                ? null
                                : (expanded) => widget.onStepExpandedChanged!(
                                    entry,
                                    expanded,
                                  ),
                            onThoughtEngaged: widget.onThoughtEngaged == null
                                ? null
                                : () => widget.onThoughtEngaged!(entry),
                            isRemoteSession: widget.isRemoteSession,
                            catalogMeta: widget.catalogOverlay?.entryMeta(
                              entry.id,
                            ),
                            remoteMediaContext: widget.remoteMediaContext,
                            onRequestEntryDetail:
                                widget.onRequestEntryDetail == null
                                ? null
                                : () => widget.onRequestEntryDetail!(entry),
                            onCollapseEntryDetail:
                                widget.onCollapseEntryDetail == null
                                ? null
                                : () => widget.onCollapseEntryDetail!(entry),
                            onRetryEntryDetail:
                                widget.onRetryEntryDetail == null
                                ? null
                                : () => widget.onRetryEntryDetail!(entry),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _buildSummary({
    required List<HubRemoteTranscriptEntry> entries,
    required PolyglotToolPresentation? singlePresentation,
    required bool isSingleSessionPortal,
    required int thoughtCount,
    required int toolCount,
    required bool anyRunning,
  }) {
    if (entries.length == 1) {
      final only = entries.first;
      if (only.type == 'thought' || only.type == 'agent_thought') {
        return only.isStreaming ? 'Thinking…' : 'Thought';
      }
      if (singlePresentation != null) {
        return isSingleSessionPortal
            ? singlePresentation.compactHeaderLine
            : singlePresentation.headerLine;
      }
      return formatToolStepLabel(only.title ?? '', kind: only.kind);
    }
    final parts = <String>[];
    if (toolCount > 0) {
      parts.add('$toolCount tool call${toolCount == 1 ? '' : 's'}');
    }
    if (thoughtCount > 0) {
      parts.add('$thoughtCount thought${thoughtCount == 1 ? '' : 's'}');
    }
    final prefix = anyRunning ? 'Working · ' : '';
    return '$prefix${parts.join(' · ')}';
  }
}
