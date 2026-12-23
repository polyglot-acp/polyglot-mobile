import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_voice_models.dart';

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
  });

  final PdaEntryAttachmentSummary attachment;
  final PdaVoiceRecord? record;
  final ValueListenable<PdaVoicePlaybackState>? playbackListenable;
  final void Function(String voiceId, String localPath)? onTogglePlay;
  final void Function(String voiceId, int positionMs)? onSeek;
  final ValueChanged<String>? onTogglePin;
  final String? transcriptOverride;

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
    final localPath = (rec?.hasLocalAudio ?? false)
        ? rec!.localPath!
        : (!kIsWeb &&
              (att.path?.trim().isNotEmpty ?? false) &&
              File(att.path!.trim()).existsSync())
        ? att.path!.trim()
        : null;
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

      return Container(
        key: ValueKey<String>('voice-bubble-$voiceId'),
        constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
        decoration: BoxDecoration(
          color: c.bgSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isPlaying
                ? c.accentPrimary.withValues(alpha: 0.75)
                : c.borderSubtle,
          ),
        ),
        child: Column(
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
                            ? c.accentPrimary
                            : c.borderStrong.withValues(alpha: 0.35),
                        foregroundColor: canPlay
                            ? c.accentOnPrimary
                            : c.textMuted,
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
                const SizedBox(width: 8),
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
                                                ? c.accentPrimary
                                                : c.textMuted.withValues(
                                                    alpha: isCold ? 0.25 : 0.48,
                                                  ),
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
                              isPlaying ? c.accentPrimary : c.textMuted,
                              size: 10,
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (isCold)
                            Text(
                              'Audio evicted',
                              style: PolyglotTypography.monoBadge(
                                c.textMuted,
                                size: 9.5,
                              ),
                            )
                          else if (rec != null)
                            Text(
                              rec.codec.toUpperCase(),
                              style: PolyglotTypography.monoBadge(
                                c.textMuted,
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
                        color: isPinned ? c.accentSecondary : c.textMuted,
                      ),
                    ),
                  ),
              ],
            ),
            if (transcript.isNotEmpty) ...[
              const SizedBox(height: 6),
              Divider(height: 1, color: c.borderSubtle),
              const SizedBox(height: 5),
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
                          c.textPrimary,
                          size: 13,
                        ).copyWith(height: 1.4),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _transcriptExpanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 15,
                      color: c.textMuted,
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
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
