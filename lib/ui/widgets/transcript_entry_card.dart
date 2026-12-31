import 'dart:io' show File;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_session_mirror.dart';
import '../../state/pda_voice_coordinator.dart';
import '../../state/pda_voice_models.dart';
import '../../state/quoted_prompt_parser.dart';
import '../chat_timeline_stability.dart';
import 'aerospace_controls.dart';
import 'assistant_markdown_blocks.dart';
import 'child_completion_portal_chip.dart';
import 'polyglot_session_portal.dart';
import 'quoted_context_pill.dart';
import 'remote_entry_detail_widgets.dart';
import 'remote_media_image.dart';
import 'room_style.dart';
import 'voice_message_bubble.dart';

part 'activity_step_group_card.dart';
part 'transcript_entry_card_blocks.dart';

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
    this.isExpanded,
    this.onExpandedChanged,
    this.onThoughtEngaged,
    this.remoteMediaContext,
    this.isRemoteSession = false,
    this.catalogMeta,
    this.onRequestEntryDetail,
    this.onCollapseEntryDetail,
    this.onRetryEntryDetail,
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

  /// Optional controlled expanded state lifted by a parent timeline container.
  /// When omitted, falls back to an enclosing [ChatTimelineExpansionScope] if
  /// present, or local widget state for isolated tests.
  final bool? isExpanded;

  /// Callback invoked when the user toggles expansion on a thought or tool row.
  final ValueChanged<bool>? onExpandedChanged;

  /// Callback invoked when the user engages with an expanded streaming thought
  /// body so settlement does not auto-collapse it.
  final VoidCallback? onThoughtEngaged;

  /// Optional remote node media context for streaming Desktop images & GIFs.
  final PdaRemoteMediaContext? remoteMediaContext;

  /// Whether this entry belongs to a remote catalog session (`ADR 0007`).
  ///
  /// Remote streaming thoughts start collapsed with zero automatic detail
  /// requests, and shell/thought/tool rows load detail strictly on expand.
  final bool isRemoteSession;

  /// Optional ADR 0007 catalog metadata and on-demand detail load state for
  /// this entry.
  final PdaRemoteCatalogEntryMeta? catalogMeta;

  /// Invoked when the user expands a remote entry card to load its detail.
  final VoidCallback? onRequestEntryDetail;

  /// Invoked when the user collapses a remote entry card to stop running pulls.
  final VoidCallback? onCollapseEntryDetail;

  /// Invoked when the user taps manual Retry inside a remote entry detail
  /// banner (`ADR 0007 §4.5`).
  final VoidCallback? onRetryEntryDetail;

  @override
  State<TranscriptEntryCard> createState() => _TranscriptEntryCardState();
}

final class _TranscriptEntryCardState extends State<TranscriptEntryCard> {
  bool _expanded = false;
  bool _userToggledThought = false;
  ChatTimelineExpansionController? _scopeController;
  String? _subscribedEntryId;
  bool? _lastObservedScopeExpanded;

  bool get _isThoughtEntry =>
      widget.entry.type == 'thought' || widget.entry.type == 'agent_thought';

  bool get _isExpandableEntryType {
    final type = widget.entry.type;
    return type == 'thought' ||
        type == 'agent_thought' ||
        type == 'tool_call' ||
        type == 'local_shell' ||
        type == 'shell_command';
  }

  bool get _usesScopeController =>
      widget.isExpanded == null && _scopeController != null;

  bool get _effectiveExpanded {
    final controlled = widget.isExpanded;
    if (controlled != null) return controlled;
    final scope = _scopeController;
    if (scope != null) return scope.isStepExpanded(widget.entry);
    return _expanded;
  }

  void _syncScopeSubscription(ChatTimelineExpansionController? nextScope) {
    final nextEntryId = (nextScope != null && _isExpandableEntryType)
        ? widget.entry.id
        : null;
    final resolvedScope = nextEntryId != null ? nextScope : null;
    if (!identical(resolvedScope, _scopeController) ||
        nextEntryId != _subscribedEntryId) {
      if (_scopeController != null && _subscribedEntryId != null) {
        _scopeController!.removeEntryListener(
          _subscribedEntryId!,
          _onScopeExpansionChanged,
        );
      }
      _scopeController = resolvedScope;
      _subscribedEntryId = nextEntryId;
      if (_scopeController != null && _subscribedEntryId != null) {
        _scopeController!.addEntryListener(
          _subscribedEntryId!,
          _onScopeExpansionChanged,
        );
      }
    }
    _lastObservedScopeExpanded = _usesScopeController
        ? _scopeController!.isStepExpanded(widget.entry)
        : null;
  }

  void _onScopeExpansionChanged() {
    if (!mounted || !_usesScopeController) return;
    final next = _scopeController!.isStepExpanded(widget.entry);
    if (next != _lastObservedScopeExpanded) {
      _lastObservedScopeExpanded = next;
      setState(() {});
    }
  }

  void _toggleExpanded() {
    final next = !_effectiveExpanded;
    if (widget.onExpandedChanged != null) {
      widget.onExpandedChanged!(next);
    } else if (_usesScopeController) {
      _scopeController!.setStepExpanded(widget.entry, next);
    }
    if (widget.isExpanded == null && _scopeController == null) {
      setState(() {
        if (_isThoughtEntry) _userToggledThought = true;
        _expanded = next;
      });
    }
    if (widget.isRemoteSession) {
      if (next) {
        widget.onRequestEntryDetail?.call();
      } else {
        widget.onCollapseEntryDetail?.call();
      }
    }
  }

  void _handleThoughtEngaged() {
    if (!_isThoughtEntry) return;
    if (widget.onThoughtEngaged != null) {
      widget.onThoughtEngaged!();
    } else if (_usesScopeController) {
      _scopeController!.pinThoughtOnEngagement(widget.entry.id);
    } else {
      _userToggledThought = true;
    }
  }

  @override
  void initState() {
    super.initState();
    if (_isThoughtEntry) {
      // Local streaming thoughts stay visible live in Studio; remote streaming
      // thoughts start collapsed with zero automatic detail fetches (ADR 0007).
      _expanded = !widget.isRemoteSession && widget.entry.isStreaming;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextScope = (widget.isExpanded == null && _isExpandableEntryType)
        ? ChatTimelineExpansionScope.maybeOf(context)
        : null;
    _syncScopeSubscription(nextScope);
  }

  @override
  void didUpdateWidget(covariant TranscriptEntryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isExpanded != null || !_isExpandableEntryType) {
      _syncScopeSubscription(null);
    } else {
      final nextScope =
          _scopeController ?? ChatTimelineExpansionScope.maybeOf(context);
      _syncScopeSubscription(nextScope);
    }
    if (widget.isExpanded == null &&
        _scopeController == null &&
        _isThoughtEntry) {
      if (oldWidget.entry.isStreaming && !widget.entry.isStreaming) {
        // Auto-collapse once settled ONLY if the user has not tapped/engaged
        // with this thought; never slam shut user-pinned thoughts.
        if (!_userToggledThought) {
          _expanded = false;
        }
      } else if (!oldWidget.entry.isStreaming &&
          widget.entry.isStreaming &&
          !widget.isRemoteSession &&
          !_userToggledThought) {
        _expanded = true;
      }
    }
  }

  @override
  void dispose() {
    if (_scopeController != null && _subscribedEntryId != null) {
      _scopeController!.removeEntryListener(
        _subscribedEntryId!,
        _onScopeExpansionChanged,
      );
    }
    _scopeController = null;
    _subscribedEntryId = null;
    super.dispose();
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
      'child_completion' => _buildChildCompletionCard(context, entry),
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
              if (widget.catalogMeta?.isTextIncomplete ?? false)
                RemoteProseIncompleteBanner(entryId: entry.id),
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
    final trimmedPath = att.path?.trim() ?? '';
    final remoteCtx = widget.remoteMediaContext;
    if (att.isImage && remoteCtx != null) {
      final remotePath = trimmedPath.isNotEmpty
          ? trimmedPath
          : (att.relativePath?.trim() ?? '');
      if (remotePath.isNotEmpty) {
        return RemoteAttachmentImageBadge(
          attachment: att,
          remotePath: remotePath,
          remoteContext: remoteCtx,
          isRoomMode: isRoomMode,
          roomStyle: style,
        );
      }
    }
    File? localImageFile;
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
              remoteMediaContext: widget.remoteMediaContext,
            )
          else if (entry.isStreaming)
            Text(
              '…',
              style: PolyglotTypography.body(
                widget.isRoomMode ? style.inkMuted : colors.textMuted,
              ),
            ),
          if (widget.catalogMeta?.isTextIncomplete ?? false)
            RemoteProseIncompleteBanner(entryId: entry.id),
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
    final meta = widget.catalogMeta;
    final trimmed = entry.text.trim();
    final hasBody = trimmed.isNotEmpty;
    final hasRemoteDetail =
        widget.isRemoteSession &&
        meta != null &&
        (meta.hasDetailContent ||
            meta.isDetailLoading ||
            meta.isDetailStale ||
            meta.isDetailIncomplete ||
            (meta.detailError?.trim().isNotEmpty ?? false));
    final canExpand = hasBody || hasRemoteDetail;
    final singleLinePreview = hasBody
        ? trimmed.replaceAll(RegExp(r'\s+'), ' ')
        : '';
    final dotColor = entry.isStreaming
        ? colors.accentPrimary
        : colors.accentSecondary;
    final labelColor = colors.textMuted;

    final isExpanded = _effectiveExpanded;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 2 : 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showSpeakerHeader) _buildTurnHeader(context, entry),
          Semantics(
            button: canExpand,
            expanded: isExpanded,
            label: entry.isStreaming ? 'Thinking' : 'Thought',
            child: InkWell(
              key: ValueKey<String>('thought-pill-${entry.id}'),
              borderRadius: BorderRadius.circular(999),
              onTap: canExpand ? _toggleExpanded : null,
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
                    if (!isExpanded && singleLinePreview.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          singleLinePreview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(colors.textSecondary, size: 11.5),
                        ),
                      ),
                    ] else if (!isExpanded &&
                        meta != null &&
                        meta.totalDetailBytes > 0) ...[
                      const SizedBox(width: 6),
                      RemoteCatalogCompactBadges(
                        meta: meta,
                        showDiffCounts: false,
                        showByteSize: true,
                      ),
                    ],
                    if (canExpand) ...[
                      const SizedBox(width: 4),
                      Icon(
                        isExpanded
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
          if (isExpanded && canExpand)
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => _handleThoughtEngaged(),
              child: Container(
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (meta != null)
                      RemoteEntryDetailStatusBanner(
                        entryId: entry.id,
                        meta: meta,
                        hasRenderedBody: hasBody,
                        onRetry: widget.onRetryEntryDetail,
                      ),
                    if (hasBody)
                      PolyglotSimpleMarkdown(
                        data: entry.text,
                        isStreaming: entry.isStreaming,
                        onTapLink: widget.onTapLink,
                        baseTextStyle: PolyglotTypography.body(
                          colors.textSecondary,
                          size: 12.5,
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolCard(BuildContext context, HubRemoteTranscriptEntry entry) {
    final colors = context.colors;
    final meta = widget.catalogMeta;
    final isFailed = isHubToolErrorStatus(entry.status);
    final isRunning = isHubToolRunning(entry);
    final presentation = presentHubTranscriptToolCallInContext(
      context,
      entry,
      catalogMeta: meta,
    );
    final isSemanticError = isFailed || (presentation?.isError ?? false);
    final dotColor = isSemanticError
        ? colors.statusDanger
        : isRunning
        ? colors.accentPrimary
        : colors.statusOk;
    final isSessionPortal =
        presentation != null &&
        presentation.category == PolyglotToolCategory.sessionPortal;
    final label = presentation != null
        ? (isSessionPortal
              ? presentation.compactHeaderLine
              : presentation.headerLine)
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
    final trimmedCommand = entry.command?.trim() ?? '';
    final trimmedTitle = entry.title?.trim() ?? '';
    final isExecuteTitleFallback =
        presentation == null &&
        trimmedCommand.isEmpty &&
        (entry.kind?.trim().toLowerCase() == 'execute') &&
        trimmedTitle.isNotEmpty;
    final effectiveCommand = trimmedCommand.isNotEmpty
        ? trimmedCommand
        : (isExecuteTitleFallback ? trimmedTitle : '');
    final hasCommand = effectiveCommand.isNotEmpty;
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
    final hasImageAssets = meta != null && meta.imageAssets.isNotEmpty;
    final hasRemoteDetail =
        widget.isRemoteSession &&
        meta != null &&
        (meta.hasDetailContent ||
            meta.isDetailLoading ||
            meta.isDetailStale ||
            meta.isDetailIncomplete ||
            (meta.detailError?.trim().isNotEmpty ?? false) ||
            hasImageAssets);
    final hasDetails =
        showSummaryCard ||
        hasCommand ||
        hasVisibleOutput ||
        hasDiffContent ||
        hasRemoteDetail;
    final hasRenderedDetailBody =
        hasVisibleOutput ||
        entry.diffs.isNotEmpty ||
        hasCommand ||
        hasImageAssets;
    final isExpanded = _effectiveExpanded;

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
            onTap: hasDetails ? _toggleExpanded : null,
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
                        PolyglotToolBadge(
                          presentation: presentation,
                          iconOnly: isSessionPortal,
                        ),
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
                          labelOverride: isSessionPortal ? 'Open' : null,
                        ),
                      ],
                      if (entry.diffFiles.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        KbdBadge(
                          label:
                              '${entry.diffFiles.length} file${entry.diffFiles.length == 1 ? '' : 's'}',
                        ),
                      ],
                      if (meta != null &&
                          (meta.totalAddedLines > 0 ||
                              meta.totalRemovedLines > 0)) ...[
                        const SizedBox(width: 6),
                        RemoteCatalogCompactBadges(
                          meta: meta,
                          showDiffCounts: true,
                          showByteSize: false,
                        ),
                      ],
                      if (hasDetails) ...[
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
                  );
                },
              ),
            ),
          ),
          if (isExpanded && hasDetails)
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
                  if (meta != null)
                    RemoteEntryDetailStatusBanner(
                      entryId: entry.id,
                      meta: meta,
                      hasRenderedBody: hasRenderedDetailBody,
                      onRetry: widget.onRetryEntryDetail,
                    ),
                  if (showSummaryCard)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: PolyglotToolSummaryCard(
                        presentation: presentation,
                        onOpenPortal: portalCallback,
                      ),
                    ),
                  if (hasCommand)
                    Container(
                      key: ValueKey<String>('tool-command-preview-${entry.id}'),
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
                        effectiveCommand,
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
                  if (hasImageAssets)
                    RemoteEntryImageAssetsStrip(
                      entryId: entry.id,
                      assets: meta.imageAssets,
                      remoteMediaContext: widget.remoteMediaContext,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
