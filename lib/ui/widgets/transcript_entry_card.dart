import 'dart:io' show File;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_voice_models.dart';
import 'aerospace_controls.dart';
import 'assistant_markdown_blocks.dart';
import 'room_style.dart';
import 'voice_message_bubble.dart';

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
  });

  final List<HubRemoteTranscriptEntry> entries;
  final bool showSpeakerHeader;
  final String? fallbackSpeakerLabel;
  final void Function(String url, String title)? onTapLink;

  @override
  State<ActivityStepGroupCard> createState() => _ActivityStepGroupCardState();
}

final class _ActivityStepGroupCardState extends State<ActivityStepGroupCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entries = widget.entries;
    final anyRunning = entries.any(
      (e) =>
          e.isStreaming ||
          e.status == 'in_progress' ||
          e.status == 'pending',
    );
    final anyFailed = entries.any(
      (e) => e.status == 'failed' || e.status == 'error',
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
    final summary = _buildSummary(
      entries: entries,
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
                        child: Row(
                          children: [
                            StatusDot(
                              color: dotColor,
                              size: 5.5,
                              pulsing: anyRunning,
                              glow: anyRunning,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                summary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  colors.textSecondary,
                                  size: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              _expanded
                                  ? Icons.keyboard_arrow_down_rounded
                                  : Icons.keyboard_arrow_right_rounded,
                              size: 18,
                              color: colors.textMuted,
                            ),
                          ],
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
    required int thoughtCount,
    required int toolCount,
    required bool anyRunning,
  }) {
    if (entries.length == 1) {
      final only = entries.first;
      if (only.type == 'thought' || only.type == 'agent_thought') {
        return only.isStreaming ? 'Thinking…' : 'Thought';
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

/// Aerospace mobile transcript entry renderer for [HubRemoteTranscriptEntry].
final class TranscriptEntryCard extends StatefulWidget {
  const TranscriptEntryCard({
    super.key,
    required this.entry,
    this.compact = false,
    this.showSpeakerHeader = true,
    this.fallbackSpeakerLabel,
    this.attachments = const <PdaEntryAttachmentSummary>[],
    this.isRoomMode = false,
    this.roomStyle,
    this.markedParagraphKey,
    this.onToggleMarkParagraph,
    this.onQuoteParagraph,
    this.voiceRecordResolver,
    this.voicePlaybackListenable,
    this.onToggleVoicePlay,
    this.onSeekVoice,
    this.onToggleVoicePin,
    this.onTapLink,
  });

  final HubRemoteTranscriptEntry entry;
  final bool compact;

  /// Whether to render the assistant turn header (`● Model`) above this entry.
  final bool showSpeakerHeader;

  /// Fallback speaker label when an assistant turn begins with a `thought` or
  /// `tool_call` entry that does not carry its own `modelLabel`.
  final String? fallbackSpeakerLabel;

  /// Optional attachment summaries attached to a `user_prompt` entry.
  final List<PdaEntryAttachmentSummary> attachments;
  final PdaVoiceRecord? Function(PdaEntryAttachmentSummary att)?
  voiceRecordResolver;
  final ValueListenable<PdaVoicePlaybackState>? voicePlaybackListenable;
  final void Function(String voiceId, String localPath)? onToggleVoicePlay;
  final void Function(String voiceId, int positionMs)? onSeekVoice;
  final ValueChanged<String>? onToggleVoicePin;

  /// Whether Room Mode editorial styling and header declutter are active.
  final bool isRoomMode;

  /// Resolved editorial style tokens used when [isRoomMode] is true.
  final RoomStyle? roomStyle;

  /// Currently marked paragraph key across the timeline (`entryId::index`).
  final String? markedParagraphKey;

  /// Toggles paragraph mark selection for tap-to-quote.
  final ValueChanged<String?>? onToggleMarkParagraph;

  /// Invoked when the user taps "Quote & ask" on a marked paragraph.
  final ValueChanged<String>? onQuoteParagraph;

  /// Callback invoked when the user taps a Markdown link inside the entry.
  final void Function(String url, String title)? onTapLink;

  @override
  State<TranscriptEntryCard> createState() => _TranscriptEntryCardState();
}

final class _TranscriptEntryCardState extends State<TranscriptEntryCard> {
  bool _expanded = false;

  Widget _buildTurnHeader(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final colors = context.colors;
    final label = (entry.modelLabel != null && entry.modelLabel!.isNotEmpty)
        ? entry.modelLabel!
        : (widget.fallbackSpeakerLabel?.trim() ?? '');
    if (label.isEmpty && !entry.isStreaming) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 5),
      child: Row(
        children: [
          StatusDot(
            color: entry.isStreaming ? colors.accentPrimary : colors.textMuted,
            size: 5.5,
            pulsing: entry.isStreaming,
            glow: entry.isStreaming,
          ),
          const SizedBox(width: 7),
          if (label.isNotEmpty)
            Flexible(
              child: Text(
                label,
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
    );
  }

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
    final style = widget.roomStyle ?? RoomStyle.editorialNight;
    final isRoom = widget.isRoomMode;
    final attachments = widget.attachments;
    final cardRadius = isRoom ? style.bubbleRadius : 14.0;
    final audioAttachments = attachments
        .where((a) => a.isAudio)
        .toList(growable: false);
    final nonAudioAttachments = attachments
        .where((a) => !a.isAudio)
        .toList(growable: false);
    final displayText = audioAttachments.isNotEmpty
        ? stripVoicePromptFooter(entry.text)
        : entry.text;
    final hasText = audioAttachments.isEmpty && displayText.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6, left: 32),
      child: Align(
        alignment: Alignment.centerRight,
        child: AnimatedContainer(
          duration: style.transitionDuration,
          curve: style.transitionCurve,
          constraints: const BoxConstraints(maxWidth: 640),
          padding: EdgeInsets.symmetric(
            horizontal: isRoom ? 14 : 13,
            vertical: isRoom ? 10 : 9,
          ),
          decoration: BoxDecoration(
            color: isRoom ? style.userSlipBg : colors.bgUserCard,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(cardRadius),
              topRight: const Radius.circular(5),
              bottomLeft: Radius.circular(cardRadius),
              bottomRight: Radius.circular(cardRadius),
            ),
            border: Border.all(
              color: isRoom ? style.hairlineColor : colors.borderSubtle,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isRoom &&
                  entry.senderDeviceName != null &&
                  entry.senderDeviceName!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(
                    entry.senderDeviceName!,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10,
                    ),
                  ),
                ),
              for (var i = 0; i < audioAttachments.length; i++)
                Padding(
                  padding: EdgeInsets.only(
                    bottom:
                        (i < audioAttachments.length - 1 ||
                            nonAudioAttachments.isNotEmpty)
                        ? 6
                        : 0,
                  ),
                  child: VoiceMessageBubble(
                    attachment: audioAttachments[i],
                    record: widget.voiceRecordResolver?.call(
                      audioAttachments[i],
                    ),
                    playbackListenable: widget.voicePlaybackListenable,
                    onTogglePlay: widget.onToggleVoicePlay,
                    onSeek: widget.onSeekVoice,
                    onTogglePin: widget.onToggleVoicePin,
                    transcriptOverride:
                        i == 0 && displayText.trim().isNotEmpty
                        ? displayText
                        : null,
                  ),
                ),
              if (nonAudioAttachments.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(bottom: hasText ? 7 : 0),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final att in nonAudioAttachments)
                        _buildUserAttachmentBadge(colors, att),
                    ],
                  ),
                ),
              if (hasText)
                SelectableText(
                  displayText,
                  style: PolyglotTypography.body(
                    isRoom ? style.inkPrimary : colors.textPrimary,
                    size: isRoom ? 14.2 : 14,
                  ).copyWith(height: 1.55),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUserAttachmentBadge(
    PolyglotColors colors,
    PdaEntryAttachmentSummary att,
  ) {
    File? localImageFile;
    final trimmedPath = att.path?.trim() ?? '';
    if (!kIsWeb && att.isImage && trimmedPath.isNotEmpty) {
      localImageFile = File(trimmedPath);
    }

    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (localImageFile != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: Image.file(
                localImageFile,
                width: 28,
                height: 28,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Icon(
                  Icons.image_outlined,
                  size: 15,
                  color: colors.accentPrimary,
                ),
              ),
            )
          else
            Icon(
              att.isImage
                  ? Icons.image_outlined
                  : Icons.description_outlined,
              size: 15,
              color: colors.accentPrimary,
            ),
          const SizedBox(width: 6),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  att.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
                if (att.sizeLabel != null && att.sizeLabel!.isNotEmpty)
                  Text(
                    att.sizeLabel!,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAssistantMessage(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
  ) {
    final colors = context.colors;
    final style = widget.roomStyle ?? RoomStyle.editorialNight;
    final showHeader = widget.showSpeakerHeader && !widget.isRoomMode;
    return Padding(
      padding: EdgeInsets.only(top: showHeader ? 2 : 6, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showHeader) _buildTurnHeader(context, entry),
          if (entry.text.trim().isNotEmpty)
            AssistantMarkdownBody(
              entryId: entry.id,
              data: entry.text,
              isStreaming: entry.isStreaming,
              isRoomMode: widget.isRoomMode,
              roomStyle: style,
              markedParagraphKey: widget.markedParagraphKey,
              onToggleMarkParagraph: widget.onToggleMarkParagraph,
              onQuoteParagraph: widget.onQuoteParagraph,
              onTapLink: widget.onTapLink,
            )
          else if (entry.isStreaming)
            Text(
              '…',
              style: PolyglotTypography.body(
                widget.isRoomMode ? style.inkMuted : colors.textMuted,
              ),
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
    final style = widget.roomStyle ?? RoomStyle.editorialNight;
    final isRoom = widget.isRoomMode;
    final hasBody = entry.text.trim().isNotEmpty;
    final dotColor = isRoom
        ? (entry.isStreaming ? style.accentFocus : style.inkMuted)
        : (entry.isStreaming ? colors.accentPrimary : colors.accentSecondary);
    final labelColor = isRoom ? style.inkMuted : colors.textMuted;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 2 : 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showSpeakerHeader && !isRoom)
            _buildTurnHeader(context, entry),
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: hasBody ? () => setState(() => _expanded = !_expanded) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StatusDot(
                    color: dotColor,
                    size: 5,
                    pulsing: entry.isStreaming,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    entry.isStreaming ? 'Thinking…' : 'Thought',
                    style: PolyglotTypography.uiLabel(
                      labelColor,
                      size: 12,
                    ),
                  ),
                  if (hasBody) ...[
                    const SizedBox(width: 3),
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_right_rounded,
                      size: 16,
                      color: labelColor,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_expanded && hasBody)
            Container(
              margin: const EdgeInsets.only(left: 5, top: 3, bottom: 5),
              padding: const EdgeInsets.only(left: 11, top: 2, bottom: 2),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: isRoom
                        ? style.accentFocus.withValues(alpha: 0.5)
                        : colors.accentSecondary.withValues(alpha: 0.65),
                    width: 2,
                  ),
                ),
              ),
              child: PolyglotSimpleMarkdown(
                data: entry.text,
                isStreaming: entry.isStreaming,
                onTapLink: widget.onTapLink,
                baseTextStyle: PolyglotTypography.body(
                  isRoom ? style.inkSecondary : colors.textSecondary,
                  size: 12.5,
                ),
              ),
            ),
        ],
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
    final label = formatToolStepLabel(entry.title ?? '', kind: entry.kind);
    final hasDetails =
        (entry.command != null && entry.command!.trim().isNotEmpty) ||
        (entry.output != null && entry.output!.trim().isNotEmpty) ||
        entry.diffFiles.isNotEmpty ||
        entry.diffs.isNotEmpty;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 2 : 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showSpeakerHeader && !widget.isRoomMode)
            _buildTurnHeader(context, entry),
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: hasDetails
                ? () => setState(() => _expanded = !_expanded)
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              child: Row(
                children: [
                  StatusDot(
                    color: dotColor,
                    size: 5.5,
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
                        isFailed ? colors.statusDanger : colors.textSecondary,
                        size: 11.5,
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
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_right_rounded,
                      size: 16,
                      color: colors.textMuted,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_expanded && hasDetails)
            Container(
              margin: const EdgeInsets.only(left: 5, top: 3, bottom: 6),
              padding: const EdgeInsets.only(left: 11, top: 2, bottom: 2),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: isFailed
                        ? colors.statusDanger.withValues(alpha: 0.65)
                        : colors.borderStrong,
                    width: 2,
                  ),
                ),
              ),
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
                              KbdBadge(
                                label: formatCrossPlatformWorkspaceName(file),
                              ),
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
                                formatCrossPlatformWorkspaceName(diff.path),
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
    );
  }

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
