import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_voice_models.dart';
import 'room_style.dart';

/// Native Aerospace voice message bubble rendered inside user transcript cards
/// (ADR 0013).
///
/// Displays:
/// - Play / Pause button (single-active-player progress synced via
///   [playbackListenable])
/// - 36-bar waveform silhouette (tap to seek when playing/paused)
/// - Duration, codec/cache badge, and Pin star toggle to exempt from LRU GC
/// - Optional clean collapsible transcript underneath
final class VoiceMessageBubble extends StatefulWidget {
  const VoiceMessageBubble({
    super.key,
    required this.attachment,
    this.record,
    this.playbackListenable,
    this.onTogglePlay,
    this.onSeek,
    this.onTogglePin,
    this.transcriptOverride,
    this.isRoomMode = false,
    this.roomStyle,
    this.embedded = false,
  });

  final PdaEntryAttachmentSummary attachment;
  final PdaVoiceRecord? record;
  final ValueListenable<PdaVoicePlaybackState>? playbackListenable;
  final void Function(String voiceId, String localPath)? onTogglePlay;
  final void Function(String voiceId, int positionMs)? onSeek;
  final ValueChanged<String>? onTogglePin;
  final String? transcriptOverride;
  final bool isRoomMode;
  final RoomStyle? roomStyle;

  /// When `true`, renders without its own outer border/background box so a
  /// parent slip container can wrap multiple items without double-nesting.
  final bool embedded;

  @override
  State<VoiceMessageBubble> createState() => _VoiceMessageBubbleState();
}

final class _VoiceMessageBubbleState extends State<VoiceMessageBubble> {
  bool _transcriptExpanded = true;

  static List<int> _fallbackWaveform(String seed) {
    final hash = seed.hashCode.abs();
    return List<int>.generate(kVoiceWaveformBarCount, (i) {
      final v = ((hash >> (i % 16)) ^ (i * 29 + 17)) % 76;
      return (14 + v).clamp(12, 92);
    }, growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final rec = widget.record;
    final att = widget.attachment;
    final voiceId =
        (rec?.voiceId.isNotEmpty ?? false)
        ? rec!.voiceId
        : (att.voiceId?.trim().isNotEmpty ?? false)
        ? att.voiceId!.trim()
        : (att.path?.trim().isNotEmpty ?? false)
        ? att.path!.trim()
        : att.displayName;
    final localPath = (rec?.hasLocalAudio ?? false) ? rec!.localPath! : null;
    final canPlay = localPath != null && widget.onTogglePlay != null;
    final durationMs = rec?.durationMs ?? att.durationMs ?? 0;
    final peaks = (rec != null && rec.waveformPeaks.isNotEmpty)
        ? rec.waveformPeaks
        : _fallbackWaveform(voiceId);
    final isCold = rec?.isCold == true || localPath == null;
    final isPinned = rec?.isPinned == true;
    final transcript =
        (widget.transcriptOverride?.trim().isNotEmpty ?? false)
        ? widget.transcriptOverride!.trim()
        : (rec?.transcript.trim() ?? '');

    Widget buildBody(PdaVoicePlaybackState playback) {
      final c = context.colors;
      final isRoom = widget.isRoomMode;
      final style =
          widget.roomStyle ??
          (context.isDark
              ? RoomStyle.editorialNight
              : RoomStyle.editorialLight);
      final isPlaying = playback.isPlayingVoice(voiceId);
      final isPaused = playback.isPausedVoice(voiceId);
      final isThisActive = isPlaying || isPaused;
      final effectiveDur = (isThisActive && playback.durationMs > 0)
          ? playback.durationMs
          : durationMs;
      final progress = playback.progressFor(
        voiceId,
        fallbackDurationMs: effectiveDur,
      );
      final timeLabel = isThisActive
          ? '${formatVoiceDuration(playback.positionMs)} / ${formatVoiceDuration(effectiveDur)}'
          : (effectiveDur > 0
                ? formatVoiceDuration(effectiveDur)
                : (att.sizeLabel ?? 'Audio'));

      final accent = isRoom ? style.accentWarm : c.accentPrimary;
      final onAccent = isRoom ? style.paperBg : c.accentOnPrimary;
      final primaryInk = isRoom ? style.inkPrimary : c.textPrimary;
      final mutedInk = isRoom ? style.inkMuted : c.textMuted;
      final inactiveBarColor = isRoom
          ? style.inkSecondary.withValues(alpha: isCold ? 0.22 : 0.42)
          : c.textMuted.withValues(alpha: isCold ? 0.25 : 0.48);
      final dividerColor = isRoom ? style.hairlineColor : c.borderSubtle;
      final pinActiveColor = isRoom ? style.accentWarm : c.accentSecondary;

      final content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Semantics(
                button: true,
                label: isPlaying ? 'Pause voice message' : 'Play voice message',
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: IconButton(
                    key: ValueKey<String>('voice-play-$voiceId'),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: canPlay
                          ? accent
                          : (isRoom
                                ? style.inkMuted.withValues(alpha: 0.22)
                                : c.borderStrong.withValues(alpha: 0.35)),
                      foregroundColor: canPlay ? onAccent : mutedInk,
                    ),
                    onPressed: canPlay
                        ? () => widget.onTogglePlay!(voiceId, localPath)
                        : null,
                    icon: Icon(
                      isPlaying
                          ? Icons.pause_rounded
                          : isCold
                          ? Icons.cloud_off_rounded
                          : Icons.play_arrow_rounded,
                      size: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) {
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (details) {
                            if (!isThisActive ||
                                effectiveDur <= 0 ||
                                widget.onSeek == null ||
                                constraints.maxWidth <= 0) {
                              return;
                            }
                            final ratio =
                                (details.localPosition.dx /
                                        constraints.maxWidth)
                                    .clamp(0.0, 1.0);
                            widget.onSeek!(
                              voiceId,
                              (effectiveDur * ratio).round(),
                            );
                          },
                          child: SizedBox(
                            height: 24,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                for (var i = 0; i < peaks.length; i++)
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 0.7,
                                      ),
                                      child: Container(
                                        height:
                                            (3.5 +
                                                    (peaks[i].clamp(4, 100) /
                                                            100.0) *
                                                        18.5)
                                                .clamp(3.5, 22.0),
                                        decoration: BoxDecoration(
                                          color:
                                              (progress > 0 &&
                                                  (i / peaks.length) <=
                                                      progress)
                                              ? accent
                                              : inactiveBarColor,
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Text(
                          timeLabel,
                          style: PolyglotTypography.monoBadge(
                            isPlaying ? accent : mutedInk,
                            size: 10,
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (isCold)
                          Text(
                            'Audio evicted',
                            style: PolyglotTypography.monoBadge(
                              mutedInk,
                              size: 9.5,
                            ),
                          )
                        else if (rec != null && !isRoom)
                          Text(
                            rec.codec.toUpperCase(),
                            style: PolyglotTypography.monoBadge(
                              mutedInk,
                              size: 9.5,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (rec != null && !rec.isCold && widget.onTogglePin != null)
                SizedBox(
                  width: 34,
                  height: 34,
                  child: IconButton(
                    key: ValueKey<String>('voice-pin-$voiceId'),
                    tooltip: isPinned
                        ? 'Unpin audio from cache'
                        : 'Pin audio to keep locally',
                    padding: EdgeInsets.zero,
                    onPressed: () => widget.onTogglePin!(rec.voiceId),
                    icon: Icon(
                      isPinned
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      size: 17,
                      color: isPinned ? pinActiveColor : mutedInk,
                    ),
                  ),
                ),
            ],
          ),
          if (transcript.isNotEmpty) ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: dividerColor),
            const SizedBox(height: 6),
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () =>
                  setState(() => _transcriptExpanded = !_transcriptExpanded),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      transcript,
                      maxLines: _transcriptExpanded ? null : 2,
                      overflow: _transcriptExpanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: PolyglotTypography.body(
                        primaryInk,
                        size: isRoom ? 13.5 : 13,
                      ).copyWith(height: isRoom ? 1.48 : 1.4),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _transcriptExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 15,
                    color: mutedInk,
                  ),
                ],
              ),
            ),
          ],
        ],
      );

      if (widget.embedded) {
        return ConstrainedBox(
          key: ValueKey<String>('voice-bubble-$voiceId'),
          constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
          child: content,
        );
      }

      final boxDecoration = isRoom
          ? BoxDecoration(
              color: style.userSlipBg,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(style.bubbleRadius),
                topRight: const Radius.circular(5),
                bottomLeft: Radius.circular(style.bubbleRadius),
                bottomRight: Radius.circular(style.bubbleRadius),
              ),
              border: Border.all(
                color: isPlaying
                    ? style.accentWarm.withValues(alpha: 0.55)
                    : style.inkPrimary.withValues(alpha: 0.08),
              ),
            )
          : BoxDecoration(
              color: c.bgSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isPlaying
                    ? c.accentPrimary.withValues(alpha: 0.75)
                    : c.borderSubtle,
              ),
            );

      return Container(
        key: ValueKey<String>('voice-bubble-$voiceId'),
        constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
        padding: isRoom
            ? const EdgeInsets.fromLTRB(12, 10, 12, 10)
            : const EdgeInsets.fromLTRB(8, 8, 8, 8),
        decoration: boxDecoration,
        child: content,
      );
    }

    final listenable = widget.playbackListenable;
    if (listenable == null) {
      return buildBody(PdaVoicePlaybackState.idle);
    }
    return ValueListenableBuilder<PdaVoicePlaybackState>(
      valueListenable: listenable,
      builder: (context, state, _) => buildBody(state),
    );
  }
}
