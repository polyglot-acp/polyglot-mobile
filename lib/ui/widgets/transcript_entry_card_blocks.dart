part of 'transcript_entry_card.dart';

/// Auxiliary card renderers (`local_shell` / `shell_command` and system
/// banners) factored out of `transcript_entry_card.dart` to keep each source
/// file comfortably below the 1,000 LOC architecture ratchet.
extension _TranscriptEntryCardBlocks on _TranscriptEntryCardState {
  Widget _buildShellCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
    final meta = widget.catalogMeta;
    final exitCode = entry.exitCode;
    final failed = exitCode != null && exitCode != 0;
    final isLocalOnly = !entry.sharedWithAgent;
    final modeAccent = isLocalOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final modePrefix = isLocalOnly ? '!!' : '!';
    final visibilityLabel = isLocalOnly
        ? 'Local only'
        : (entry.contextDelivered ? 'Shared' : 'Queued');
    final combinedOutput = <String>[
      if (entry.stdout.isNotEmpty) entry.stdout,
      if (entry.stderr.isNotEmpty) entry.stderr,
    ].join('\n');
    final isRemote = widget.isRemoteSession;
    final hasRemoteDetail =
        isRemote &&
        meta != null &&
        (meta.hasDetailContent ||
            meta.isDetailLoading ||
            meta.isDetailStale ||
            meta.isDetailIncomplete ||
            (meta.detailError?.trim().isNotEmpty ?? false));
    final canExpandRemote =
        isRemote && (combinedOutput.isNotEmpty || hasRemoteDetail);
    final isExpanded = isRemote ? _effectiveExpanded : combinedOutput.isNotEmpty;
    final showRemoteBody = isRemote && isExpanded && canExpandRemote;

    final headerContent = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          modeAccent.withValues(alpha: context.isDark ? 0.08 : 0.06),
          PolyglotTypography.codeBlockHeader(isDark: context.isDark),
        ),
        borderRadius: BorderRadius.vertical(
          top: const Radius.circular(9),
          bottom: (showRemoteBody || (!isRemote && combinedOutput.isNotEmpty))
              ? Radius.zero
              : const Radius.circular(9),
        ),
      ),
      child: Row(
        children: [
          Icon(
            isLocalOnly
                ? Icons.visibility_off_outlined
                : Icons.terminal_rounded,
            size: 13.5,
            color: failed ? colors.statusDanger : modeAccent,
          ),
          const SizedBox(width: 6),
          StatusDot(
            color: entry.isRunning
                ? modeAccent
                : failed
                ? colors.statusDanger
                : colors.statusOk,
            size: 5.5,
            pulsing: entry.isRunning,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              '$modePrefix \$ ${entry.command ?? entry.text}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(
                colors.textPrimary,
                size: 12,
                weight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            key: ValueKey<String>('shell-visibility-${entry.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: modeAccent.withValues(
                alpha: context.isDark ? 0.16 : 0.11,
              ),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: modeAccent.withValues(alpha: 0.35)),
            ),
            child: Text(
              visibilityLabel,
              style: PolyglotTypography.monoBadge(
                modeAccent,
                size: 9.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          if (exitCode != null) ...[
            const SizedBox(width: 6),
            KbdBadge(label: 'exit $exitCode', highlight: failed),
          ],
          if (isRemote && !isExpanded && meta != null && meta.totalDetailBytes > 0) ...[
            const SizedBox(width: 6),
            RemoteCatalogCompactBadges(
              meta: meta,
              showDiffCounts: false,
              showByteSize: true,
            ),
          ],
          if (canExpandRemote) ...[
            const SizedBox(width: 4),
            Icon(
              isExpanded
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.keyboard_arrow_right_rounded,
              size: 16,
              color: colors.textMuted,
            ),
          ],
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        key: ValueKey<String>('shell-card-${entry.id}'),
        decoration: BoxDecoration(
          color: PolyglotTypography.codeBlockCanvas(isDark: context.isDark),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: failed
                ? colors.statusDanger
                : modeAccent.withValues(alpha: 0.38),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (canExpandRemote)
              Semantics(
                button: true,
                expanded: isExpanded,
                label: 'Shell command output',
                child: InkWell(
                  key: ValueKey<String>('shell-header-${entry.id}'),
                  borderRadius: BorderRadius.circular(9),
                  onTap: _toggleExpanded,
                  child: headerContent,
                ),
              )
            else
              headerContent,
            if (showRemoteBody)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (meta != null)
                      RemoteEntryDetailStatusBanner(
                        entryId: entry.id,
                        meta: meta,
                        hasRenderedBody: combinedOutput.isNotEmpty,
                        onRetry: widget.onRetryEntryDetail,
                      ),
                    if (combinedOutput.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 240),
                        child: SingleChildScrollView(
                          child: AnsiText(data: combinedOutput, fontSize: 11.5),
                        ),
                      ),
                  ],
                ),
              )
            else if (!isRemote && combinedOutput.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: SingleChildScrollView(
                    child: AnsiText(data: combinedOutput, fontSize: 11.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildChildCompletionCard(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final host = resolveHostChatChildCompletion(context, entry.id);
    final persisted = host?.entry;
    if (persisted != null && host != null) {
      return ChildCompletionPortalChip(
        key: ValueKey<String>('child-completion-entry-${entry.id}'),
        notice: persisted.toNotice(
          parentSessionId: host.sessionId,
          parentNodeId: host.nodeId,
        ),
        controller: host.controller,
        currentNodeId: host.nodeId,
        currentSessionId: host.sessionId,
        onOpenPortal: widget.onOpenSessionPortal,
      );
    }

    final normalizedStatus = (entry.status ?? 'completed').trim().toLowerCase();
    final status =
        PdaChildCompletionNotice.validStatuses.contains(normalizedStatus)
        ? normalizedStatus
        : 'completed';
    final childTitle = entry.title?.trim();
    final notice = PdaChildCompletionNotice(
      parentSessionId: host?.sessionId ?? '',
      parentNodeId: host?.nodeId,
      childSessionId: '',
      childTitle: (childTitle != null && childTitle.isNotEmpty)
          ? childTitle
          : entry.id,
      sourceNodeId: '',
      sourceSessionId: '',
      status: status,
      summary: entry.text.trim(),
      error: entry.error?.trim(),
      completedAt: entry.timestamp.toUtc(),
      notifyParentOnComplete: true,
      entryId: entry.id,
    );
    return ChildCompletionPortalChip(
      key: ValueKey<String>('child-completion-entry-${entry.id}'),
      notice: notice,
      controller: host?.controller,
      currentNodeId: host?.nodeId ?? '',
      currentSessionId: host?.sessionId ?? '',
    );
  }

  Widget _buildSystemBanner(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final colors = context.colors;
    final isError = entry.type == 'error';
    final normalizedStatus = (entry.status ?? 'completed').trim().toLowerCase();
    final isFailedCompaction =
        entry.type == 'compaction' &&
        (normalizedStatus == 'failed' || normalizedStatus == 'error');
    final message = entry.text.trim().isNotEmpty
        ? entry.text.trim()
        : switch (entry.type) {
            'compaction' => 'Context compaction (${entry.status ?? 'completed'})',
            'provider_handoff' =>
              'Switched provider${entry.modelLabel != null ? ' · ${entry.modelLabel}' : ''}',
            _ => entry.type,
          };
    final rawError = entry.error?.trim() ?? '';
    final compactionError =
        isFailedCompaction && rawError.isNotEmpty && rawError != message
        ? rawError
        : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        key: entry.type == 'compaction'
            ? ValueKey<String>('compaction-banner-${entry.id}')
            : null,
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isError
              ? colors.statusDanger.withValues(alpha: 0.12)
              : isFailedCompaction
              ? colors.statusDanger.withValues(alpha: 0.08)
              : colors.bgSubtle,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: isError
                ? colors.statusDanger
                : isFailedCompaction
                ? colors.statusDanger.withValues(alpha: 0.45)
                : colors.borderSubtle,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              style: PolyglotTypography.uiLabel(
                (isError || isFailedCompaction)
                    ? colors.statusDanger
                    : colors.textSecondary,
                size: 12,
              ),
            ),
            if (compactionError.isNotEmpty) ...[
              const SizedBox(height: 4),
              _CompactionErrorSnippet(
                entryId: entry.id,
                error: compactionError,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

const int _kCompactionErrorCollapseChars = 120;

final class _CompactionErrorSnippet extends StatefulWidget {
  const _CompactionErrorSnippet({
    required this.entryId,
    required this.error,
  });

  final String entryId;
  final String error;

  @override
  State<_CompactionErrorSnippet> createState() =>
      _CompactionErrorSnippetState();
}

final class _CompactionErrorSnippetState
    extends State<_CompactionErrorSnippet> {
  bool _expanded = false;

  bool get _isExpandable =>
      widget.error.length > _kCompactionErrorCollapseChars ||
      widget.error.contains('\n');

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final expandable = _isExpandable;
    final textWidget = Text(
      widget.error,
      key: ValueKey<String>('compaction-error-${widget.entryId}'),
      maxLines: (expandable && !_expanded) ? 2 : null,
      overflow: (expandable && !_expanded)
          ? TextOverflow.ellipsis
          : TextOverflow.visible,
      softWrap: true,
      style: PolyglotTypography.body(colors.textSecondary, size: 11.5),
    );
    if (!expandable) return textWidget;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _expanded = !_expanded),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          textWidget,
          const SizedBox(height: 2),
          Text(
            _expanded ? 'Show less' : 'Show more',
            key: ValueKey<String>('compaction-error-toggle-${widget.entryId}'),
            style: PolyglotTypography.uiLabel(colors.textMuted, size: 10.5),
          ),
        ],
      ),
    );
  }
}
