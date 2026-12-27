part of 'transcript_entry_card.dart';

/// Auxiliary card renderers (`local_shell` / `shell_command` and system
/// banners) factored out of `transcript_entry_card.dart` to keep each source
/// file comfortably below the 1,000 LOC architecture ratchet.
extension _TranscriptEntryCardBlocks on _TranscriptEntryCardState {
  Widget _buildShellCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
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
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  modeAccent.withValues(alpha: context.isDark ? 0.08 : 0.06),
                  PolyglotTypography.codeBlockHeader(isDark: context.isDark),
                ),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(9),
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
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: modeAccent.withValues(
                        alpha: context.isDark ? 0.16 : 0.11,
                      ),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: modeAccent.withValues(alpha: 0.35),
                      ),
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
                ],
              ),
            ),
            if (combinedOutput.isNotEmpty)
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

  Widget _buildSystemBanner(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final colors = context.colors;
    final isError = entry.type == 'error';
    final message = entry.text.trim().isNotEmpty
        ? entry.text.trim()
        : switch (entry.type) {
            'compaction' => 'Context compaction (${entry.status ?? 'completed'})',
            'provider_handoff' =>
              'Switched provider${entry.modelLabel != null ? ' · ${entry.modelLabel}' : ''}',
            _ => entry.type,
          };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isError
              ? colors.statusDanger.withValues(alpha: 0.12)
              : colors.bgSubtle,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: isError ? colors.statusDanger : colors.borderSubtle,
          ),
        ),
        child: Text(
          message,
          style: PolyglotTypography.uiLabel(
            isError ? colors.statusDanger : colors.textSecondary,
            size: 12,
          ),
        ),
      ),
    );
  }
}
