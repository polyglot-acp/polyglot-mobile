import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_voice_models.dart';
import 'aerospace_sheet.dart';
import 'floating_island.dart';
import 'polyglot_surface_theme.dart';
import 'room_style.dart';

/// Sculptural Tier 2 Voice Note Island (Wave 3B).
///
/// Replaces verbose card chrome with a compact matte [FloatingIsland] slip:
/// - Compact single-row audio bar: tactile `36px` play/pause orb, dynamic
///   28-bar rounded acoustic waveform with progressive fill & tap-to-seek,
///   and right-aligned tabular monospace duration.
/// - Zero stray star icon on the card face; audio pin/unpin lives cleanly in
///   long-press actions and accessibility custom actions.
/// - Refined editorial transcript footnote separated by a delicate `5%`
///   hairline, clamped to 3 lines by default with a smooth bottom fade and
///   quiet `Expand` cue that animates smoothly on tap.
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

  /// Number of vertical rounded bars rendered in the sculptural waveform.
  static const int waveformBarCount = 28;

  final PdaEntryAttachmentSummary attachment;
  final PdaVoiceRecord? record;
  final ValueListenable<PdaVoicePlaybackState>? playbackListenable;
  final void Function(String voiceId, String localPath)? onTogglePlay;
  final void Function(String voiceId, int positionMs)? onSeek;
  final ValueChanged<String>? onTogglePin;
  final String? transcriptOverride;
  final bool isRoomMode;
  final RoomStyle? roomStyle;

  /// When `true`, omits the outer [FloatingIsland] shell so a parent slip
  /// container can host multiple items without double-nesting.
  final bool embedded;

  /// Deterministically builds a natural 28-bar acoustic envelope from stored
  /// peaks (resampled smoothly) or a speech-cadence profile seeded by
  /// [voiceId] and [durationMs].
  static List<int> buildDisplayBars({
    required List<int> sourcePeaks,
    required String voiceId,
    required int durationMs,
    int barCount = waveformBarCount,
  }) {
    if (sourcePeaks.isNotEmpty) {
      if (sourcePeaks.length == barCount) {
        return List<int>.generate(
          barCount,
          (i) => sourcePeaks[i].clamp(8, 100),
          growable: false,
        );
      }
      return List<int>.generate(barCount, (i) {
        final t = barCount <= 1
            ? 0.0
            : (i / (barCount - 1)) * (sourcePeaks.length - 1);
        final lo = t.floor().clamp(0, sourcePeaks.length - 1);
        final hi = t.ceil().clamp(0, sourcePeaks.length - 1);
        final frac = t - lo;
        final interpolated = sourcePeaks[lo] * (1.0 - frac) +
            sourcePeaks[hi] * frac;
        return interpolated.round().clamp(8, 100);
      }, growable: false);
    }

    // Deterministic FNV-1a hash seeded by voiceId + durationMs.
    var hash = 0x811C9DC5;
    final seedInput = '$voiceId::$durationMs';
    for (var i = 0; i < seedInput.length; i++) {
      hash ^= seedInput.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }

    final phaseA = (hash & 0xFF) / 255.0 * math.pi * 2.0;
    final phaseB = ((hash >> 8) & 0xFF) / 255.0 * math.pi * 2.0;
    final phraseCount = 2.0 + (((hash >> 16) & 0x3) * 0.65);

    return List<int>.generate(barCount, (i) {
      final u = barCount <= 1 ? 0.5 : i / (barCount - 1);
      // Natural speech onset & tail taper.
      final edgeEnvelope = math.sin(u * math.pi).clamp(0.28, 1.0);
      // Multi-harmonic syllabic cadence + deterministic micro-variation.
      final cadence =
          0.54 +
          0.26 * math.sin(u * math.pi * phraseCount + phaseA) +
          0.20 * math.cos(u * math.pi * (phraseCount * 2.35) + phaseB);
      hash = ((hash * 1103515245) + 12345) & 0x7FFFFFFF;
      final jitter = ((hash >> 16) & 0x7F) / 127.0; // 0..1
      final amplitude = (edgeEnvelope * (0.68 * cadence + 0.32 * jitter))
          .clamp(0.14, 0.96);
      return (amplitude * 100).round().clamp(12, 96);
    }, growable: false);
  }

  @override
  State<VoiceMessageBubble> createState() => _VoiceMessageBubbleState();
}

final class _VoiceMessageBubbleState extends State<VoiceMessageBubble> {
  bool _transcriptExpanded = false;
  bool _playOrbPressed = false;

  Future<void> _showVoiceActionsSheet(
    BuildContext context, {
    required PdaVoiceRecord rec,
  }) async {
    final onTogglePin = widget.onTogglePin;
    if (onTogglePin == null) return;
    final colors = context.colors;
    final isPinned = rec.isPinned;
    unawaited(HapticFeedback.selectionClick());

    await showAerospaceSheet<void>(
      context: context,
      maxHeightFactor: null,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                key: ValueKey<String>('voice-action-pin-${rec.voiceId}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                leading: Icon(
                  isPinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                  size: 20,
                  color: colors.accentPrimary,
                ),
                title: Text(
                  isPinned
                      ? 'Unpin audio from cache'
                      : 'Pin audio to keep locally',
                  style: PolyglotTypography.body(colors.textPrimary, size: 14),
                ),
                subtitle: Text(
                  isPinned
                      ? 'Allow automatic storage cleanup when space is low.'
                      : 'Exempt this voice note from automatic cache eviction.',
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  onTogglePin(rec.voiceId);
                },
              ),
            ],
          ),
        ),
      ),
    );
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
    final bars = VoiceMessageBubble.buildDisplayBars(
      sourcePeaks: rec?.waveformPeaks ?? const <int>[],
      voiceId: voiceId,
      durationMs: durationMs,
    );
    final isCold = rec?.isCold == true || localPath == null;
    final canPin = rec != null && !rec.isCold && widget.onTogglePin != null;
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
      final surface = context.surfaceThemeFor(
        isRoomMode: isRoom,
        roomStyle: style,
      );
      final disableAnimations = MediaQuery.disableAnimationsOf(context);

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
          ? formatVoiceDuration(playback.positionMs)
          : (effectiveDur > 0
                ? formatVoiceDuration(effectiveDur)
                : (isCold ? 'Evicted' : (att.sizeLabel ?? '0:00')));

      final accent = isRoom ? style.accentWarm : c.accentPrimary;
      final onAccent = isRoom ? style.paperBg : c.accentOnPrimary;
      final primaryInk = isRoom ? style.inkPrimary : c.textPrimary;
      final secondaryInk = isRoom ? style.inkSecondary : c.textSecondary;
      final mutedInk = isRoom ? style.inkMuted : c.textMuted;
      final inactiveBarColor = isRoom
          ? style.inkSecondary.withValues(alpha: isCold ? 0.20 : 0.34)
          : c.textMuted.withValues(alpha: isCold ? 0.22 : 0.40);
      final hairlineColor = primaryInk.withValues(alpha: 0.05);
      final cardBg = isRoom ? style.userSlipBg : surface.cardSurface;

      final content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Compact single-row audio bar: 36px orb + 28-bar waveform + tabular duration.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Semantics(
                button: true,
                label: isPlaying ? 'Pause voice message' : 'Play voice message',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: canPlay
                      ? (_) => setState(() => _playOrbPressed = true)
                      : null,
                  onTapUp: canPlay
                      ? (_) => setState(() => _playOrbPressed = false)
                      : null,
                  onTapCancel: canPlay
                      ? () => setState(() => _playOrbPressed = false)
                      : null,
                  onTap: canPlay
                      ? () {
                          unawaited(HapticFeedback.selectionClick());
                          widget.onTogglePlay!(voiceId, localPath);
                        }
                      : null,
                  child: AnimatedScale(
                    scale: (canPlay && _playOrbPressed) ? 0.91 : 1.0,
                    duration: disableAnimations
                        ? Duration.zero
                        : const Duration(milliseconds: 110),
                    curve: Curves.easeOutCubic,
                    child: Container(
                      key: ValueKey<String>('voice-play-$voiceId'),
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: canPlay
                            ? accent
                            : mutedInk.withValues(alpha: 0.22),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        isPlaying
                            ? Icons.pause_rounded
                            : isCold
                            ? Icons.cloud_off_rounded
                            : Icons.play_arrow_rounded,
                        size: 19,
                        color: canPlay ? onAccent : mutedInk,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return GestureDetector(
                      key: ValueKey<String>('voice-waveform-$voiceId'),
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (details) {
                        if (isCold ||
                            effectiveDur <= 0 ||
                            widget.onSeek == null ||
                            constraints.maxWidth <= 0) {
                          return;
                        }
                        final ratio =
                            (details.localPosition.dx / constraints.maxWidth)
                                .clamp(0.0, 1.0);
                        widget.onSeek!(
                          voiceId,
                          (effectiveDur * ratio).round(),
                        );
                      },
                      child: SizedBox(
                        height: 28,
                        child: CustomPaint(
                          size: Size(constraints.maxWidth, 28),
                          painter: _SculpturalWaveformPainter(
                            bars: bars,
                            progress: progress,
                            activeColor: accent,
                            inactiveColor: inactiveBarColor,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              Text(
                timeLabel,
                key: ValueKey<String>('voice-duration-$voiceId'),
                textAlign: TextAlign.right,
                style: PolyglotTypography.monoBadge(
                  isPlaying ? accent : mutedInk,
                  size: 11,
                  weight: isPlaying ? FontWeight.w600 : FontWeight.w500,
                ).copyWith(
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
          if (transcript.isNotEmpty) ...[
            const SizedBox(height: 9),
            Container(height: 1, color: hairlineColor),
            const SizedBox(height: 8),
            _VoiceTranscriptFootnote(
              voiceId: voiceId,
              transcript: transcript,
              expanded: _transcriptExpanded,
              textColor: secondaryInk,
              cueColor: isRoom ? accent.withValues(alpha: 0.85) : accent,
              disableAnimations: disableAnimations,
              onToggle: () =>
                  setState(() => _transcriptExpanded = !_transcriptExpanded),
            ),
          ],
        ],
      );

      final Widget interactive = canPin
          ? Semantics(
              customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
                CustomSemanticsAction(
                  label: isPinned
                      ? 'Unpin audio from cache'
                      : 'Pin audio to keep locally',
                ): () => widget.onTogglePin!(rec.voiceId),
              },
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onLongPress: () => unawaited(
                  _showVoiceActionsSheet(context, rec: rec),
                ),
                child: content,
              ),
            )
          : content;

      if (widget.embedded) {
        return ConstrainedBox(
          key: ValueKey<String>('voice-bubble-$voiceId'),
          constraints: const BoxConstraints(minWidth: 224, maxWidth: 320),
          child: interactive,
        );
      }

      final borderRadius = isRoom
          ? BorderRadius.only(
              topLeft: Radius.circular(style.bubbleRadius),
              topRight: const Radius.circular(6),
              bottomLeft: Radius.circular(style.bubbleRadius),
              bottomRight: Radius.circular(style.bubbleRadius),
            )
          : BorderRadius.circular(16);

      return FloatingIsland(
        key: ValueKey<String>('voice-bubble-$voiceId'),
        constraints: const BoxConstraints(minWidth: 224, maxWidth: 320),
        padding: const EdgeInsets.fromLTRB(12, 10, 13, 10),
        borderRadius: borderRadius,
        backgroundColor: cardBg,
        borderColor: isPlaying
            ? accent.withValues(alpha: 0.55)
            : (isRoom
                  ? style.inkPrimary.withValues(alpha: 0.08)
                  : surface.hairlineBorder),
        elevation: 6.0,
        child: interactive,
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

final class _SculpturalWaveformPainter extends CustomPainter {
  const _SculpturalWaveformPainter({
    required this.bars,
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
  });

  final List<int> bars;
  final double progress;
  final Color activeColor;
  final Color inactiveColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (bars.isEmpty || size.isEmpty) return;
    final count = bars.length;
    final slotWidth = size.width / count;
    final barWidth = (slotWidth * 0.56).clamp(2.0, 3.6);
    final radius = Radius.circular(barWidth * 0.5);
    final centerY = size.height * 0.5;
    final maxBarHeight = (size.height - 4.0).clamp(6.0, 24.0);

    final activePaint = Paint()
      ..color = activeColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final inactivePaint = Paint()
      ..color = inactiveColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (var i = 0; i < count; i++) {
      final norm = bars[i].clamp(8, 100) / 100.0;
      final h = (4.0 + norm * (maxBarHeight - 4.0)).clamp(4.0, maxBarHeight);
      final cx = (i + 0.5) * slotWidth;
      final rect = Rect.fromCenter(
        center: Offset(cx, centerY),
        width: barWidth,
        height: h,
      );
      final isLit = progress > 0 && ((i + 0.5) / count) <= progress;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, radius),
        isLit ? activePaint : inactivePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SculpturalWaveformPainter oldDelegate) {
    if (oldDelegate.progress != progress ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor ||
        oldDelegate.bars.length != bars.length) {
      return true;
    }
    for (var i = 0; i < bars.length; i++) {
      if (oldDelegate.bars[i] != bars[i]) return true;
    }
    return false;
  }
}

final class _VoiceTranscriptFootnote extends StatelessWidget {
  const _VoiceTranscriptFootnote({
    required this.voiceId,
    required this.transcript,
    required this.expanded,
    required this.textColor,
    required this.cueColor,
    required this.disableAnimations,
    required this.onToggle,
  });

  static const int _collapsedMaxLines = 3;

  final String voiceId;
  final String transcript;
  final bool expanded;
  final Color textColor;
  final Color cueColor;
  final bool disableAnimations;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final textStyle = PolyglotTypography.body(
      textColor,
      size: 13,
    ).copyWith(height: 1.55);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 280.0;
        final painter = TextPainter(
          text: TextSpan(text: transcript, style: textStyle),
          textDirection: textDirection,
          textScaler: textScaler,
          maxLines: _collapsedMaxLines,
        );
        final bool overflows;
        try {
          painter.layout(maxWidth: maxWidth);
          overflows = painter.didExceedMaxLines;
        } finally {
          painter.dispose();
        }

        if (!overflows) {
          return Text(transcript, style: textStyle);
        }

        final collapsedText = ShaderMask(
          key: ValueKey<String>('voice-transcript-fade-$voiceId'),
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Colors.white, Colors.white, Colors.transparent],
            stops: <double>[0.0, 0.56, 1.0],
          ).createShader(bounds),
          child: Text(
            transcript,
            maxLines: _collapsedMaxLines,
            overflow: TextOverflow.clip,
            style: textStyle,
          ),
        );

        return Semantics(
          button: true,
          expanded: expanded,
          label: expanded
              ? 'Collapse voice transcript'
              : 'Expand voice transcript',
          child: GestureDetector(
            key: ValueKey<String>('voice-transcript-toggle-$voiceId'),
            behavior: HitTestBehavior.opaque,
            onTap: onToggle,
            child: AnimatedSize(
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (expanded) Text(transcript, style: textStyle) else collapsedText,
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      expanded ? 'Collapse' : 'Expand',
                      key: ValueKey<String>('voice-expand-$voiceId'),
                      style: PolyglotTypography.uiLabel(
                        cueColor,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
