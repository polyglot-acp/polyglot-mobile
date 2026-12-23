import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_voice_models.dart';
import 'room_style.dart';

/// Sleek Aerospace live voice recording overlay with animated waveform bars,
/// elapsed timer, anti-flicker confirmed + interim captions, and locked
/// hands-free controls (ADR 0013).
final class VoiceRecorderOverlay extends StatelessWidget {
  const VoiceRecorderOverlay({
    super.key,
    required this.snapshot,
    required this.onCancel,
    required this.onSend,
    this.isRoomMode = false,
    this.roomStyle,
  });

  final PdaVoiceRecordingSnapshot snapshot;
  final VoidCallback onCancel;
  final VoidCallback onSend;
  final bool isRoomMode;
  final RoomStyle? roomStyle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style =
        roomStyle ??
        (context.isDark ? RoomStyle.editorialNight : RoomStyle.editorialLight);
    final inCancel = snapshot.inCancelZone;
    final inLock = snapshot.inLockZone;
    final primaryAccent = isRoomMode ? style.accentWarm : c.accentPrimary;
    final secondaryAccent = isRoomMode ? style.accentWarm : c.accentSecondary;
    final onPrimary = isRoomMode ? style.paperBg : c.accentOnPrimary;
    final surfaceBase = isRoomMode ? style.cardBg : c.bgElevated;
    final primaryInk = isRoomMode ? style.inkPrimary : c.textPrimary;
    final mutedInk = isRoomMode ? style.inkMuted : c.textMuted;
    final accent = inCancel
        ? c.statusDanger
        : inLock || snapshot.isLocked
        ? secondaryAccent
        : primaryAccent;

    return Container(
      key: const ValueKey<String>('voice-recorder-overlay'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          accent.withValues(alpha: context.isDark ? 0.10 : 0.07),
          surfaceBase,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: accent.withValues(alpha: isRoomMode ? 0.55 : 0.72),
          width: 1.2,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StatusDot(
                color: inCancel ? c.statusDanger : primaryAccent,
                size: 8,
                pulsing: snapshot.isRecording && !snapshot.isFinalizing,
                glow: true,
              ),
              const SizedBox(width: 8),
              Text(
                snapshot.isFinalizing
                    ? 'Finalizing…'
                    : formatVoiceDuration(snapshot.elapsedMs),
                key: const ValueKey<String>('voice-recorder-timer'),
                style: PolyglotTypography.mono(
                  primaryInk,
                  size: 13,
                  weight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _LiveWaveformStrip(
                  peaks: snapshot.livePeaks,
                  color: accent,
                ),
              ),
              const SizedBox(width: 8),
              if (snapshot.directAudioOnly)
                _ModeBadge(
                  label: 'Direct Audio',
                  color: secondaryAccent,
                  icon: Icons.graphic_eq_rounded,
                )
              else if (snapshot.sttConnected)
                _ModeBadge(
                  label: 'Live STT',
                  color: isRoomMode ? style.accentWarm : c.statusOk,
                  icon: Icons.subtitles_outlined,
                )
              else
                _ModeBadge(
                  label: 'Native Audio',
                  color: mutedInk,
                  icon: Icons.mic_rounded,
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (snapshot.hasAnyCaption)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 84),
              child: SingleChildScrollView(
                reverse: true,
                child: Text.rich(
                  key: const ValueKey<String>('voice-recorder-live-caption'),
                  TextSpan(
                    children: [
                      if (snapshot.confirmedText.isNotEmpty)
                        TextSpan(
                          text: snapshot.confirmedText,
                          style: PolyglotTypography.body(
                            primaryInk,
                            size: 13.5,
                          ).copyWith(height: 1.4),
                        ),
                      if (snapshot.interimStash.isNotEmpty)
                        TextSpan(
                          text: snapshot.interimStash,
                          style: PolyglotTypography.body(
                            primaryInk.withValues(alpha: 0.48),
                            size: 13.5,
                          ).copyWith(
                            height: 1.4,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            )
          else
            Text(
              snapshot.statusHint ??
                  (snapshot.directAudioOnly
                      ? 'Direct native audio — your agent will listen directly.'
                      : 'Listening…'),
              style: PolyglotTypography.uiLabel(mutedInk, size: 12),
            ),
          const SizedBox(height: 8),
          if (snapshot.isLocked)
            Row(
              children: [
                OutlinedButton.icon(
                  key: const ValueKey<String>('voice-locked-cancel'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.statusDanger,
                    side: BorderSide(
                      color: c.statusDanger.withValues(alpha: 0.65),
                    ),
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: snapshot.isFinalizing ? null : onCancel,
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('Cancel'),
                ),
                const Spacer(),
                Text(
                  'Hands-free locked',
                  style: PolyglotTypography.monoBadge(
                    secondaryAccent,
                    size: 10.5,
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  key: const ValueKey<String>('voice-locked-send'),
                  style: FilledButton.styleFrom(
                    backgroundColor: primaryAccent,
                    foregroundColor: onPrimary,
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: snapshot.isFinalizing ? null : onSend,
                  icon: snapshot.isFinalizing
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: onPrimary,
                          ),
                        )
                      : const Icon(Icons.arrow_upward_rounded, size: 16),
                  label: const Text('Send'),
                ),
              ],
            )
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.chevron_left_rounded,
                      size: 15,
                      color: inCancel ? c.statusDanger : mutedInk,
                    ),
                    Text(
                      inCancel ? 'Release to cancel' : 'Slide left to cancel',
                      style: PolyglotTypography.monoBadge(
                        inCancel ? c.statusDanger : mutedInk,
                        size: 10.5,
                      ),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      inLock ? Icons.lock_rounded : Icons.lock_open_rounded,
                      size: 13.5,
                      color: inLock ? secondaryAccent : mutedInk,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      inLock ? 'Release to lock' : 'Slide up to lock',
                      style: PolyglotTypography.monoBadge(
                        inLock ? secondaryAccent : mutedInk,
                        size: 10.5,
                      ),
                    ),
                  ],
                ),
              ],
            ),
        ],
      ),
    );
  }
}

final class _ModeBadge extends StatelessWidget {
  const _ModeBadge({
    required this.label,
    required this.color,
    required this.icon,
  });

  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: PolyglotTypography.monoBadge(color, size: 9.5),
          ),
        ],
      ),
    );
  }
}

final class _LiveWaveformStrip extends StatelessWidget {
  const _LiveWaveformStrip({
    required this.peaks,
    required this.color,
  });

  final List<int> peaks;
  final Color color;

  static const int _barCount = 24;

  @override
  Widget build(BuildContext context) {
    final samples = peaks.length >= _barCount
        ? peaks.sublist(peaks.length - _barCount)
        : <int>[
            ...List<int>.filled(_barCount - peaks.length, 8),
            ...peaks,
          ];
    return SizedBox(
      height: 24,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (var i = 0; i < samples.length; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 90),
                  height: (4 + (samples[i].clamp(0, 100) / 100.0) * 18)
                      .clamp(4.0, 22.0),
                  decoration: BoxDecoration(
                    color: color.withValues(
                      alpha: 0.45 + (i / samples.length) * 0.55,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
