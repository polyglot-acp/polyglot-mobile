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
  });

  final List<HubRemoteTranscriptEntry> entries;
  final bool showSpeakerHeader;
  final String? fallbackSpeakerLabel;
  final void Function(String url, String title)? onTapLink;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;

  @override
  State<ActivityStepGroupCard> createState() => _ActivityStepGroupCardState();
}

final class _ActivityStepGroupCardState extends State<ActivityStepGroupCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entries = widget.entries;
    final anyRunning = entries.any((e) {
      final norm = normalizeHubToolStatus(e.status);
      return e.isStreaming || norm == 'inprogress' || norm == 'pending';
    });
    final presentations = <PolyglotToolPresentation?>[
      for (final e in entries) presentHubTranscriptToolCall(e),
    ];
    final anyFailed = <int>[for (var i = 0; i < entries.length; i++) i].any(
      (i) =>
          isHubToolErrorStatus(entries[i].status) ||
          (presentations[i]?.isError ?? false),
    );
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
    PolyglotToolPresentation? primaryPortal;
    ValueChanged<PolyglotSessionPortalTarget>? primaryPortalCallback;
    for (var i = presentations.length - 1; i >= 0; i--) {
      final p = presentations[i];
      if (p == null || !p.hasNavigablePortal) continue;
      final cb = resolveMobileSessionPortalCallback(
        context,
        presentation: p,
        override: widget.onOpenSessionPortal,
      );
      if (cb != null) {
        primaryPortal = p;
        primaryPortalCallback = cb;
        break;
      }
    }
    final summary = _buildSummary(
      entries: entries,
      singlePresentation: singlePresentation,
      thoughtCount: thoughtCount,
      toolCount: toolCount,
      anyRunning: anyRunning,
    );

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
                  expanded: _expanded,
                  label: '$summary, ${_expanded ? "expanded" : "collapsed"}',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => _expanded = !_expanded),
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
                                primaryPortalCallback != null &&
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
                                    presentation: primaryPortal,
                                    onOpenPortal: primaryPortalCallback,
                                    compact: true,
                                    maxWidth: portalMaxWidth,
                                  ),
                                ],
                                const SizedBox(width: 6),
                                Icon(
                                  _expanded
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
                if (_expanded)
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
        return singlePresentation.headerLine;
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
