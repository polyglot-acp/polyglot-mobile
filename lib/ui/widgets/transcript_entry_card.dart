import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Aerospace mobile transcript entry renderer for [HubRemoteTranscriptEntry].
final class TranscriptEntryCard extends StatefulWidget {
  const TranscriptEntryCard({super.key, required this.entry});

  final HubRemoteTranscriptEntry entry;

  @override
  State<TranscriptEntryCard> createState() => _TranscriptEntryCardState();
}

final class _TranscriptEntryCardState extends State<TranscriptEntryCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    return switch (entry.type) {
      'user_prompt' || 'user' => _buildUserCard(context, entry),
      'thought' || 'agent_thought' => _buildThoughtCard(context, entry),
      'tool_call' => _buildToolCard(context, entry),
      'local_shell' || 'shell_command' => _buildShellCard(context, entry),
      'system' ||
      'compaction' ||
      'provider_handoff' ||
      'error' => _buildSystemBanner(context, entry),
      _ => _buildAssistantMessage(context, entry),
    };
  }

  Widget _buildUserCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6, left: 28),
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 640),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colors.bgUserCard,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (entry.senderDeviceName != null &&
                  entry.senderDeviceName!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    entry.senderDeviceName!,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10,
                    ),
                  ),
                ),
              SelectableText(
                entry.text,
                style: PolyglotTypography.body(colors.textPrimary, size: 14.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAssistantMessage(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final colors = context.colors;
    final hasHeader =
        (entry.modelLabel != null && entry.modelLabel!.isNotEmpty) ||
        entry.isStreaming;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasHeader)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  StatusDot(
                    color: entry.isStreaming
                        ? colors.accentPrimary
                        : colors.textMuted,
                    size: 6,
                    pulsing: entry.isStreaming,
                    glow: entry.isStreaming,
                  ),
                  const SizedBox(width: 7),
                  if (entry.modelLabel != null && entry.modelLabel!.isNotEmpty)
                    Flexible(
                      child: Text(
                        entry.modelLabel!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10.5,
                        ),
                      ),
                    )
                  else
                    Text(
                      'Streaming…',
                      style: PolyglotTypography.monoBadge(
                        colors.accentPrimary,
                        size: 10.5,
                      ),
                    ),
                ],
              ),
            ),
          if (entry.text.trim().isNotEmpty)
            PolyglotSimpleMarkdown(
              data: entry.text,
              isStreaming: entry.isStreaming,
            )
          else if (entry.isStreaming)
            Text(
              '…',
              style: PolyglotTypography.body(colors.textMuted),
            ),
        ],
      ),
    );
  }

  Widget _buildThoughtCard(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Icon(
                      _expanded
                          ? Icons.expand_more_rounded
                          : Icons.chevron_right_rounded,
                      size: 16,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      entry.isStreaming ? 'Thinking…' : 'Thought',
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                      ),
                    ),
                    if (entry.isStreaming) ...[
                      const SizedBox(width: 8),
                      StatusDot(
                        color: colors.accentSecondary,
                        size: 5.5,
                        pulsing: true,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_expanded && entry.text.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: PolyglotSimpleMarkdown(
                  data: entry.text,
                  isStreaming: entry.isStreaming,
                  baseTextStyle: PolyglotTypography.body(
                    colors.textSecondary,
                    size: 13.5,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
    final status = (entry.status ?? '').toLowerCase();
    final isFailed = status == 'failed' || status == 'error';
    final isRunning =
        status == 'in_progress' || status == 'pending' || entry.isStreaming;
    final dotColor = isFailed
        ? colors.statusDanger
        : isRunning
        ? colors.accentPrimary
        : colors.statusOk;
    final label = (entry.title?.trim().isNotEmpty ?? false)
        ? entry.title!.trim()
        : (entry.kind?.trim().isNotEmpty ?? false)
        ? entry.kind!.trim()
        : 'Tool call';
    final hasDetails =
        (entry.command != null && entry.command!.trim().isNotEmpty) ||
        (entry.output != null && entry.output!.trim().isNotEmpty) ||
        entry.diffFiles.isNotEmpty ||
        entry.diffs.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isFailed ? colors.statusDanger : colors.borderSubtle,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: hasDetails
                  ? () => setState(() => _expanded = !_expanded)
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    StatusDot(
                      color: dotColor,
                      size: 6,
                      pulsing: isRunning,
                      glow: isRunning,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.mono(
                          colors.textPrimary,
                          size: 12,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (entry.diffFiles.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      KbdBadge(
                        label:
                            '${entry.diffFiles.length} file${entry.diffFiles.length == 1 ? '' : 's'}',
                      ),
                    ],
                    if (hasDetails) ...[
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? Icons.expand_more_rounded
                            : Icons.chevron_right_rounded,
                        size: 16,
                        color: colors.textMuted,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_expanded && hasDetails)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (entry.command != null &&
                        entry.command!.trim().isNotEmpty)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: PolyglotTypography.codeBlockCanvas(
                            isDark: context.isDark,
                          ),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: SelectableText(
                          entry.command!.trim(),
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                        ),
                      ),
                    if (entry.diffFiles.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final file in entry.diffFiles)
                              KbdBadge(label: file),
                          ],
                        ),
                      ),
                    if (entry.diffs.isNotEmpty)
                      for (final diff in entry.diffs)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: PolyglotTypography.codeBlockCanvas(
                              isDark: context.isDark,
                            ),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(color: colors.borderSubtle),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                diff.path,
                                style: PolyglotTypography.monoBadge(
                                  colors.accentPrimary,
                                  size: 11,
                                ),
                              ),
                              if (diff.newText.trim().isNotEmpty) ...[
                                const SizedBox(height: 4),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: 160,
                                  ),
                                  child: SingleChildScrollView(
                                    child: SelectableText(
                                      diff.newText.trim(),
                                      style: PolyglotTypography.mono(
                                        colors.textSecondary,
                                        size: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                    if (entry.output != null && entry.output!.trim().isNotEmpty)
                      Container(
                        width: double.infinity,
                        constraints: const BoxConstraints(maxHeight: 240),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: PolyglotTypography.codeBlockCanvas(
                            isDark: context.isDark,
                          ),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            entry.output!.trim(),
                            style: PolyglotTypography.mono(
                              colors.textSecondary,
                              size: 11.5,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildShellCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
    final exitCode = entry.exitCode;
    final failed = exitCode != null && exitCode != 0;
    final combinedOutput = <String>[
      if (entry.stdout.isNotEmpty) entry.stdout,
      if (entry.stderr.isNotEmpty) entry.stderr,
    ].join('\n');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        decoration: BoxDecoration(
          color: PolyglotTypography.codeBlockCanvas(isDark: context.isDark),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: failed ? colors.statusDanger : colors.borderSubtle,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: PolyglotTypography.codeBlockHeader(
                  isDark: context.isDark,
                ),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(9),
                ),
              ),
              child: Row(
                children: [
                  StatusDot(
                    color: entry.isRunning
                        ? colors.accentPrimary
                        : failed
                        ? colors.statusDanger
                        : colors.statusOk,
                    size: 6,
                    pulsing: entry.isRunning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '\$ ${entry.command ?? entry.text}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (exitCode != null) ...[
                    const SizedBox(width: 8),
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
                    child: AnsiText(
                      data: combinedOutput,
                      fontSize: 11.5,
                    ),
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
            'compaction' =>
              'Context compaction (${entry.status ?? 'completed'})',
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
