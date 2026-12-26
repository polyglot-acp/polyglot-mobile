import 'dart:io' show File;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_voice_models.dart';
import '../../state/quoted_prompt_parser.dart';
import 'aerospace_controls.dart';
import 'assistant_markdown_blocks.dart';
import 'polyglot_session_portal.dart';
import 'quoted_context_pill.dart';
import 'room_style.dart';
import 'voice_message_bubble.dart';

part 'activity_step_group_card.dart';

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
    this.blockPeelWrapper,
    this.speakerHeaderWrapper,
    this.voiceRecordResolver,
    this.voicePlaybackListenable,
    this.onToggleVoicePlay,
    this.onSeekVoice,
    this.onToggleVoicePin,
    this.onTapLink,
    this.onOpenSessionPortal,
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

  /// Optional per-block horizontal peel wrapper for multi-block assistant replies.
  final AssistantBlockPeelWrapper? blockPeelWrapper;

  /// Optional peel wrapper around the assistant turn header for full-message
  /// fallback extraction on multi-block replies.
  final Widget Function(Widget header)? speakerHeaderWrapper;

  /// Callback invoked when the user taps a Markdown link inside the entry.
  final void Function(String url, String title)? onTapLink;

  /// Optional override invoked when the user taps a Polyglot session portal
  /// chip. When omitted, defaults to navigating via the enclosing [ChatScreen].
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;

  @override
  State<TranscriptEntryCard> createState() => _TranscriptEntryCardState();
}

final class _TranscriptEntryCardState extends State<TranscriptEntryCard> {
  bool _expanded = false;
  bool _userToggledThought = false;

  bool get _isThoughtEntry =>
      widget.entry.type == 'thought' || widget.entry.type == 'agent_thought';

  @override
  void initState() {
    super.initState();
    if (_isThoughtEntry) {
      // Streaming thoughts stay visible live in Studio; settled thoughts
      // auto-collapse to a compact 1-line pill so long turns never flood 360dp.
      _expanded = widget.entry.isStreaming;
    }
  }

  @override
  void didUpdateWidget(covariant TranscriptEntryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isThoughtEntry) {
      if (oldWidget.entry.isStreaming && !widget.entry.isStreaming) {
        // Auto-collapse once settled so completed Studio reasoning collapses
        // cleanly into its compact 1-line pill.
        _expanded = false;
        _userToggledThought = false;
      } else if (!oldWidget.entry.isStreaming &&
          widget.entry.isStreaming &&
          !_userToggledThought) {
        _expanded = true;
      }
    }
  }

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
    final style =
        widget.roomStyle ??
        (context.isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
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

    // Pure single voice message: render one cohesive Sculptural Voice Note
    // Island directly without double-nested outer card borders.
    final hasSenderDeviceHeader =
        !isRoom &&
        entry.senderDeviceName != null &&
        entry.senderDeviceName!.isNotEmpty;
    if (audioAttachments.length == 1 &&
        nonAudioAttachments.isEmpty &&
        !hasText &&
        !hasSenderDeviceHeader) {
      return Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6, left: 32),
        child: Align(
          alignment: Alignment.centerRight,
          child: VoiceMessageBubble(
            attachment: audioAttachments.first,
            record: widget.voiceRecordResolver?.call(audioAttachments.first),
            playbackListenable: widget.voicePlaybackListenable,
            onTogglePlay: widget.onToggleVoicePlay,
            onSeek: widget.onSeekVoice,
            onTogglePin: widget.onToggleVoicePin,
            transcriptOverride: displayText.trim().isNotEmpty
                ? displayText
                : null,
            isRoomMode: isRoom,
            roomStyle: style,
          ),
        ),
      );
    }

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
                    isRoomMode: isRoom,
                    roomStyle: style,
                    embedded: true,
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
                        _buildUserAttachmentBadge(
                          colors,
                          att,
                          isRoomMode: isRoom,
                          roomStyle: style,
                        ),
                    ],
                  ),
                ),
              if (hasText) ...() {
                final parsed = parseQuotedUserPrompt(displayText);
                if (!parsed.hasQuotes) {
                  return <Widget>[
                    SelectableText(
                      displayText,
                      style: PolyglotTypography.body(
                        isRoom ? style.inkPrimary : colors.textPrimary,
                        size: isRoom ? 14.2 : 14,
                      ).copyWith(height: 1.55),
                    ),
                  ];
                }
                return <Widget>[
                  QuotedContextPill(
                    segments: parsed.segments,
                    isRoomMode: isRoom,
                    roomStyle: style,
                  ),
                  if (parsed.userBody.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    SelectableText(
                      parsed.userBody,
                      style: PolyglotTypography.body(
                        isRoom ? style.inkPrimary : colors.textPrimary,
                        size: isRoom ? 14.2 : 14,
                      ).copyWith(height: 1.55),
                    ),
                  ],
                ];
              }(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUserAttachmentBadge(
    PolyglotColors colors,
    PdaEntryAttachmentSummary att, {
    bool isRoomMode = false,
    RoomStyle? roomStyle,
  }) {
    final style = roomStyle ?? RoomStyle.editorialNight;
    File? localImageFile;
    final trimmedPath = att.path?.trim() ?? '';
    if (!kIsWeb && att.isImage && trimmedPath.isNotEmpty) {
      localImageFile = File(trimmedPath);
    }

    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: isRoomMode ? style.cardBg : colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: isRoomMode ? style.hairlineColor : colors.borderSubtle,
        ),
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
                  color: isRoomMode ? style.accentWarm : colors.accentPrimary,
                ),
              ),
            )
          else
            Icon(
              att.isImage
                  ? Icons.image_outlined
                  : Icons.description_outlined,
              size: 15,
              color: isRoomMode ? style.accentWarm : colors.accentPrimary,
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
                    isRoomMode ? style.inkPrimary : colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
                if (att.sizeLabel != null && att.sizeLabel!.isNotEmpty)
                  Text(
                    att.sizeLabel!,
                    style: PolyglotTypography.monoBadge(
                      isRoomMode ? style.inkMuted : colors.textMuted,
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
    final style =
        widget.roomStyle ??
        (context.isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final showHeader = widget.showSpeakerHeader && !widget.isRoomMode;
    final headerWidget = showHeader ? _buildTurnHeader(context, entry) : null;
    return Padding(
      padding: EdgeInsets.only(top: showHeader ? 2 : 6, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (headerWidget != null)
            widget.speakerHeaderWrapper != null
                ? widget.speakerHeaderWrapper!(headerWidget)
                : headerWidget,
          if (entry.text.trim().isNotEmpty)
            AssistantMarkdownBody(
              entryId: entry.id,
              data: entry.text,
              isStreaming: entry.isStreaming,
              isRoomMode: widget.isRoomMode,
              roomStyle: style,
              blockPeelWrapper: widget.blockPeelWrapper,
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
    // ROOM mode never renders chain-of-thought (TD-006).
    if (widget.isRoomMode) return const SizedBox.shrink();
    final colors = context.colors;
    final trimmed = entry.text.trim();
    final hasBody = trimmed.isNotEmpty;
    final singleLinePreview = hasBody
        ? trimmed.replaceAll(RegExp(r'\s+'), ' ')
        : '';
    final dotColor = entry.isStreaming
        ? colors.accentPrimary
        : colors.accentSecondary;
    final labelColor = colors.textMuted;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 2 : 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showSpeakerHeader) _buildTurnHeader(context, entry),
          Semantics(
            button: hasBody,
            expanded: _expanded,
            label: entry.isStreaming ? 'Thinking' : 'Thought',
            child: InkWell(
              key: ValueKey<String>('thought-pill-${entry.id}'),
              borderRadius: BorderRadius.circular(999),
              onTap: hasBody
                  ? () => setState(() {
                      _userToggledThought = true;
                      _expanded = !_expanded;
                    })
                  : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                decoration: BoxDecoration(
                  color: colors.bgSubtle.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: entry.isStreaming
                        ? colors.accentPrimary.withValues(alpha: 0.35)
                        : colors.borderSubtle,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatusDot(color: dotColor, size: 5, pulsing: entry.isStreaming),
                    const SizedBox(width: 6),
                    Text(
                      entry.isStreaming ? 'Thinking…' : 'Thought',
                      style: PolyglotTypography.monoBadge(
                        entry.isStreaming ? colors.accentPrimary : labelColor,
                        size: 10.5,
                      ),
                    ),
                    if (!_expanded && singleLinePreview.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          singleLinePreview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(colors.textSecondary, size: 11.5),
                        ),
                      ),
                    ],
                    if (hasBody) ...[
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 15,
                        color: labelColor,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (_expanded && hasBody)
            Container(
              key: ValueKey<String>('thought-body-${entry.id}'),
              margin: const EdgeInsets.only(left: 5, top: 4, bottom: 5),
              padding: const EdgeInsets.only(left: 11, top: 2, bottom: 2),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: colors.accentSecondary.withValues(alpha: 0.65),
                    width: 2,
                  ),
                ),
              ),
              child: PolyglotSimpleMarkdown(
                data: entry.text,
                isStreaming: entry.isStreaming,
                onTapLink: widget.onTapLink,
                baseTextStyle: PolyglotTypography.body(colors.textSecondary, size: 12.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
    final isFailed = isHubToolErrorStatus(entry.status);
    final isRunning = isHubToolRunning(entry);
    final presentation = presentHubTranscriptToolCall(entry);
    final isSemanticError = isFailed || (presentation?.isError ?? false);
    final dotColor = isSemanticError
        ? colors.statusDanger
        : isRunning
        ? colors.accentPrimary
        : colors.statusOk;
    final label = presentation != null
        ? presentation.headerLine
        : formatToolStepLabel(entry.title ?? '', kind: entry.kind);
    final portalCallback = presentation != null
        ? resolveMobileSessionPortalCallback(
            context,
            presentation: presentation,
            override: widget.onOpenSessionPortal,
          )
        : null;
    final suppressRedundantOutput =
        presentation != null &&
        presentation.category == PolyglotToolCategory.uiControl &&
        !isSemanticError;
    final hasCommand =
        entry.command != null && entry.command!.trim().isNotEmpty;
    final hasVisibleOutput =
        !suppressRedundantOutput &&
        entry.output != null &&
        entry.output!.trim().isNotEmpty;
    final hasDiffContent =
        entry.diffFiles.isNotEmpty || entry.diffs.isNotEmpty;
    final showSummaryCard =
        presentation != null &&
        ((presentation.summary?.trim().isNotEmpty ?? false) ||
            presentation.metadataChips.isNotEmpty ||
            (presentation.hasNavigablePortal && portalCallback != null));
    final hasDetails =
        showSummaryCard || hasCommand || hasVisibleOutput || hasDiffContent;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 2 : 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showSpeakerHeader && !widget.isRoomMode)
            _buildTurnHeader(context, entry),
          InkWell(
            key: ValueKey<String>('tool-entry-row-${entry.id}'),
            borderRadius: BorderRadius.circular(7),
            onTap: hasDetails
                ? () => setState(() => _expanded = !_expanded)
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final maxRowWidth = constraints.maxWidth;
                  final portalMaxWidth = maxRowWidth.isFinite
                      ? (maxRowWidth - 190.0).clamp(0.0, 148.0)
                      : 148.0;
                  final showInlinePortal =
                      presentation != null &&
                      presentation.hasNavigablePortal &&
                      portalCallback != null &&
                      portalMaxWidth >= 70.0;
                  return Row(
                    children: [
                      StatusDot(
                        color: dotColor,
                        size: 5.5,
                        pulsing: isRunning,
                        glow: isRunning,
                      ),
                      const SizedBox(width: 8),
                      if (presentation != null) ...[
                        PolyglotToolBadge(presentation: presentation),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            isSemanticError
                                ? colors.statusDanger
                                : colors.textSecondary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (showInlinePortal) ...[
                        const SizedBox(width: 6),
                        PolyglotToolPortalChip(
                          key: ValueKey<String>('tool-row-portal-${entry.id}'),
                          presentation: presentation,
                          onOpenPortal: portalCallback,
                          compact: true,
                          maxWidth: portalMaxWidth,
                        ),
                      ],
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
                  );
                },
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
                    color: isSemanticError
                        ? colors.statusDanger.withValues(alpha: 0.65)
                        : colors.borderStrong,
                    width: 2,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showSummaryCard)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: PolyglotToolSummaryCard(
                        presentation: presentation,
                        onOpenPortal: portalCallback,
                      ),
                    ),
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
                  if (!suppressRedundantOutput &&
                      entry.output != null &&
                      entry.output!.trim().isNotEmpty)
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
                borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
              ),
              child: Row(
                children: [
                  Icon(
                    isLocalOnly ? Icons.visibility_off_outlined : Icons.terminal_rounded,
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
                      color: modeAccent.withValues(alpha: context.isDark ? 0.16 : 0.11),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: modeAccent.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      visibilityLabel,
                      style: PolyglotTypography.monoBadge(modeAccent, size: 9.5, weight: FontWeight.w600),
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
          color: isError ? colors.statusDanger.withValues(alpha: 0.12) : colors.bgSubtle,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: isError ? colors.statusDanger : colors.borderSubtle),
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
