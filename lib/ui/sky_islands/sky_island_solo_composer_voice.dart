import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_voice_models.dart';
import 'sky_island_solo_composer_solver.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

/// Full-bleed center-mirrored fluid acoustic waveform ribbon rendered in-place
/// inside the lone Solo Composer island during voice capture (Baton 1).
///
/// Contains ZERO M3 buttons, ZERO cramped `Live STT` badge, and ZERO text walls
/// — only the living RMS-reactive waveform ribbon and a quiet corner timer
/// (`00:07`), paired with full TalkBack `CustomSemanticsAction`s.
final class SkyIslandAcousticRibbon extends StatelessWidget {
  const SkyIslandAcousticRibbon({
    super.key,
    required this.snapshot,
    required this.accentColor,
    required this.rmsLevel,
    required this.isCancelArmed,
    required this.isHandsFree,
    this.onSendVoice,
    this.onCancelVoice,
    this.onStageVoice,
    this.onLockHandsFree,
  });

  final PdaVoiceRecordingSnapshot snapshot;
  final Color accentColor;
  final double rmsLevel;
  final bool isCancelArmed;
  final bool isHandsFree;
  final VoidCallback? onSendVoice;
  final VoidCallback? onCancelVoice;
  final VoidCallback? onStageVoice;
  final VoidCallback? onLockHandsFree;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final timerLabel = snapshot.isFinalizing
        ? '···'
        : SoloComposerCompassSolver.formatVoiceRibbonTimer(snapshot.elapsedMs);
    final timerColor = isCancelArmed
        ? palette.dangerAccent
        : palette.inkSecondary.withValues(
            alpha: SkyIslandTokens.alphaSecondaryLabel,
          );

    final actions = <CustomSemanticsAction, VoidCallback>{
      const CustomSemanticsAction(label: 'Send voice message'): ?onSendVoice,
      const CustomSemanticsAction(label: 'Cancel voice recording'):
          ?onCancelVoice,
      if (isHandsFree)
        const CustomSemanticsAction(label: 'Stage voice clip'): ?onStageVoice,
      if (!isHandsFree)
        const CustomSemanticsAction(label: 'Lock hands-free recording'):
            ?onLockHandsFree,
    };

    return Semantics(
      liveRegion: true,
      label: isHandsFree
          ? 'Hands-free voice recording $timerLabel'
          : 'Voice recording $timerLabel',
      hint: isHandsFree
          ? 'Swipe right to send, swipe left to cancel, or tap to stage clip'
          : 'Release to send, slide left to cancel, or slide up for hands-free',
      customSemanticsActions: actions,
      child: SizedBox(
        key: const ValueKey<String>('solo-composer-acoustic-ribbon'),
        height: SkyIslandTokens.composerMinHeight,
        width: double.infinity,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _MirroredFluidWaveformPainter(
                    peaks: snapshot.livePeaks,
                    color: accentColor,
                    crestColor: palette.crestHighlight,
                    rmsLevel: rmsLevel,
                    isHandsFree: isHandsFree,
                    isFinalizing: snapshot.isFinalizing,
                  ),
                ),
              ),
            ),
            Positioned(
              right: SkyIslandTokens.spaceMd,
              bottom: SkyIslandTokens.spaceXs,
              child: Text(
                timerLabel,
                key: const ValueKey<String>('voice-recorder-timer'),
                style: SkyIslandTokens.monoStyle(
                  timerColor,
                  size: SkyIslandTokens.textMicro,
                  weight: FontWeight.w600,
                  letterSpacing: SkyIslandTokens.letterSpacingTight,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _MirroredFluidWaveformPainter extends CustomPainter {
  const _MirroredFluidWaveformPainter({
    required this.peaks,
    required this.color,
    required this.crestColor,
    required this.rmsLevel,
    required this.isHandsFree,
    required this.isFinalizing,
  });

  final List<int> peaks;
  final Color color;
  final Color crestColor;
  final double rmsLevel;
  final bool isHandsFree;
  final bool isFinalizing;

  static const int _sampleCount = 32;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4.0 || size.height <= 4.0) return;
    final centerY = size.height * 0.5;
    final maxAmp = math.min(
      SkyIslandTokens.composerVoiceWaveHeight * 0.5,
      size.height * 0.40,
    );

    final normalized = List<double>.filled(_sampleCount, 0.14);
    if (peaks.isNotEmpty) {
      final tail = peaks.length >= _sampleCount
          ? peaks.sublist(peaks.length - _sampleCount)
          : peaks;
      final offset = _sampleCount - tail.length;
      for (var i = 0; i < tail.length; i++) {
        normalized[offset + i] = (tail[i].clamp(0, 100) / 100.0).clamp(
          0.10,
          1.0,
        );
      }
    }

    // Center-mirrored smooth envelope: index 0 is left edge, center is peak energy.
    final half = _sampleCount ~/ 2;
    final mirrored = List<double>.filled(_sampleCount, 0.12);
    for (var i = 0; i < half; i++) {
      final srcIdx = _sampleCount - 1 - i;
      final t = i / math.max(1, half - 1);
      final window = math.sin((1.0 - t) * math.pi * 0.5).clamp(0.18, 1.0);
      final energy = (normalized[srcIdx] * 0.84 + rmsLevel * 0.16) * window;
      final amp = (isFinalizing ? energy * 0.35 : energy).clamp(0.08, 1.0);
      mirrored[half - 1 - i] = amp;
      mirrored[half + i] = amp;
    }

    final padX = SkyIslandTokens.spaceMd;
    final usableW = math.max(4.0, size.width - padX * 2.0);
    final stepX = usableW / (_sampleCount - 1);

    final topPoints = <Offset>[];
    final bottomPoints = <Offset>[];
    for (var i = 0; i < _sampleCount; i++) {
      final x = padX + i * stepX;
      final dy = mirrored[i] * maxAmp;
      topPoints.add(Offset(x, centerY - dy));
      bottomPoints.add(Offset(x, centerY + dy));
    }

    // Soft filled acoustic ribbon body.
    final fillPath = Path()..moveTo(topPoints.first.dx, centerY);
    for (var i = 0; i < topPoints.length - 1; i++) {
      final curr = topPoints[i];
      final next = topPoints[i + 1];
      final mid = Offset((curr.dx + next.dx) * 0.5, (curr.dy + next.dy) * 0.5);
      fillPath.quadraticBezierTo(curr.dx, curr.dy, mid.dx, mid.dy);
    }
    fillPath.lineTo(topPoints.last.dx, centerY);
    for (var i = bottomPoints.length - 1; i > 0; i--) {
      final curr = bottomPoints[i];
      final prev = bottomPoints[i - 1];
      final mid = Offset((curr.dx + prev.dx) * 0.5, (curr.dy + prev.dy) * 0.5);
      fillPath.quadraticBezierTo(curr.dx, curr.dy, mid.dx, mid.dy);
    }
    fillPath.close();

    final rect = Offset.zero & size;
    final fillAlpha = lerpDouble(
      SkyIslandTokens.alphaLightTint,
      SkyIslandTokens.alphaHairlineStrong,
      rmsLevel.clamp(0.0, 1.0),
    )!;
    canvas.drawPath(
      fillPath,
      Paint()
        ..shader = LinearGradient(
          colors: <Color>[
            color.withValues(alpha: 0.0),
            color.withValues(alpha: fillAlpha),
            Color.lerp(color, crestColor, 0.25)!.withValues(alpha: fillAlpha),
            color.withValues(alpha: fillAlpha),
            color.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.20, 0.50, 0.80, 1.0],
        ).createShader(rect),
    );

    // Crisp mirrored crest strokes along top & bottom envelopes.
    final crestPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isHandsFree
          ? SkyIslandTokens.strokeActive
          : SkyIslandTokens.strokeStandard
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        colors: <Color>[
          color.withValues(alpha: 0.0),
          color.withValues(alpha: SkyIslandTokens.alphaActiveLabel),
          Color.lerp(color, crestColor, 0.40)!.withValues(alpha: 1.0),
          color.withValues(alpha: SkyIslandTokens.alphaActiveLabel),
          color.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.18, 0.50, 0.82, 1.0],
      ).createShader(rect);

    Path buildSpline(List<Offset> pts) {
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 0; i < pts.length - 1; i++) {
        final curr = pts[i];
        final next = pts[i + 1];
        final mid = Offset(
          (curr.dx + next.dx) * 0.5,
          (curr.dy + next.dy) * 0.5,
        );
        path.quadraticBezierTo(curr.dx, curr.dy, mid.dx, mid.dy);
      }
      path.lineTo(pts.last.dx, pts.last.dy);
      return path;
    }

    canvas.drawPath(buildSpline(topPoints), crestPaint);
    canvas.drawPath(buildSpline(bottomPoints), crestPaint);

    // Subtle center acoustic axis thread.
    canvas.drawLine(
      Offset(padX, centerY),
      Offset(size.width - padX, centerY),
      Paint()
        ..strokeWidth = SkyIslandTokens.strokeHairline
        ..color = color.withValues(alpha: SkyIslandTokens.alphaTetherRest),
    );
  }

  @override
  bool shouldRepaint(covariant _MirroredFluidWaveformPainter old) =>
      old.color != color ||
      old.crestColor != crestColor ||
      old.isHandsFree != isHandsFree ||
      old.isFinalizing != isFinalizing ||
      (old.rmsLevel - rmsLevel).abs() > 0.008 ||
      !identical(old.peaks, peaks);
}

/// Borderless open-sky live STT caption floating cleanly *above* the Solo
/// Composer island so the recording thumb never blocks live speech feedback.
final class SkyIslandOpenSkyCaption extends StatelessWidget {
  const SkyIslandOpenSkyCaption({
    super.key,
    required this.snapshot,
  });

  final PdaVoiceRecordingSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    if (!snapshot.hasAnyCaption) return const SizedBox.shrink();
    final palette = SkyIslandPalette.of(context);
    final haloColor = palette.isDark
        ? palette.shadowColor.withValues(alpha: SkyIslandTokens.alphaActiveLabel)
        : palette.surfaceBase.withValues(alpha: SkyIslandTokens.alphaActiveLabel);
    final shadows = <Shadow>[
      Shadow(color: haloColor, blurRadius: SkyIslandTokens.spaceSm),
      Shadow(color: haloColor, blurRadius: SkyIslandTokens.spaceXxs),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.composerHorizontalMargin + SkyIslandTokens.spaceXs,
        0.0,
        SkyIslandTokens.composerHorizontalMargin + SkyIslandTokens.spaceXs,
        SkyIslandTokens.spaceSm,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 72.0),
        child: SingleChildScrollView(
          reverse: true,
          child: Text.rich(
            key: const ValueKey<String>('voice-recorder-live-caption'),
            textAlign: TextAlign.center,
            TextSpan(
              children: [
                if (snapshot.confirmedText.isNotEmpty)
                  TextSpan(
                    text: snapshot.confirmedText,
                    style: PolyglotTypography.body(
                      palette.inkPrimary,
                      size: 13.5,
                    ).copyWith(height: 1.38, shadows: shadows),
                  ),
                if (snapshot.interimStash.isNotEmpty)
                  TextSpan(
                    text: snapshot.interimStash,
                    style: PolyglotTypography.body(
                      palette.inkPrimary.withValues(
                        alpha: SkyIslandTokens.alphaSecondaryLabel,
                      ),
                      size: 13.5,
                    ).copyWith(
                      height: 1.38,
                      fontStyle: FontStyle.italic,
                      shadows: shadows,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Lightweight floating [SkyIslandSurface] Voice Capsule Chip hovering `6dp`
/// above the Solo Composer once a hands-free recording is staged for pairing
/// with attachments and/or companion text.
final class SkyIslandStagedVoiceChip extends StatelessWidget {
  const SkyIslandStagedVoiceChip({
    super.key,
    required this.clip,
    required this.accentColor,
    required this.playbackListenable,
    required this.onTogglePlay,
    required this.onRemove,
  });

  final PdaStagedVoiceClip clip;
  final Color accentColor;
  final ValueListenable<PdaVoicePlaybackState> playbackListenable;
  final VoidCallback onTogglePlay;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final timerLabel = SoloComposerCompassSolver.formatVoiceRibbonTimer(
      clip.artifact.durationMs,
    );
    final snippet = clip.transcript.trim();

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ValueListenableBuilder<PdaVoicePlaybackState>(
        valueListenable: playbackListenable,
        builder: (context, playback, _) {
          final isPlaying = playback.isPlayingVoice(clip.previewVoiceId);
          final progress = playback.progressFor(
            clip.previewVoiceId,
            fallbackDurationMs: clip.artifact.durationMs,
          );
          return SkyIslandSurface(
            key: const ValueKey<String>('staged-voice-capsule-chip'),
            altitude: SkyIslandAltitude.anchoredChrome,
            radius: SkyIslandTokens.composerChipRadius,
            accentColor: accentColor,
            rimStrength: isPlaying
                ? SkyIslandTokens.rimStrengthActive
                : SkyIslandTokens.rimStrengthResting,
            opacity: SkyIslandTokens.translucentChromeOpacity(
              palette.brightness,
              active: isPlaying,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: SkyIslandTokens.spaceSm,
              vertical: SkyIslandTokens.spaceXs,
            ),
            showUndersideLip: false,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280.0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    button: true,
                    label: isPlaying
                        ? 'Pause staged voice clip'
                        : 'Play staged voice clip',
                    child: GestureDetector(
                      key: const ValueKey<String>('staged-voice-play-button'),
                      behavior: HitTestBehavior.opaque,
                      onTap: onTogglePlay,
                      child: SizedBox(
                        width: 28.0,
                        height: 28.0,
                        child: Center(
                          child: Icon(
                            isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: SkyIslandTokens.iconSizeLg,
                            color: accentColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: SkyIslandTokens.spaceXs),
                  SizedBox(
                    width: 68.0,
                    height: 20.0,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _StagedVoiceMiniWavePainter(
                          peaks: clip.artifact.waveformPeaks,
                          accent: accentColor,
                          muted: palette.inkMuted,
                          progress: progress,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: SkyIslandTokens.spaceSm),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          timerLabel,
                          style: SkyIslandTokens.monoStyle(
                            palette.inkPrimary,
                            size: SkyIslandTokens.textCaption,
                            weight: FontWeight.w600,
                          ),
                        ),
                        if (snippet.isNotEmpty)
                          Text(
                            snippet,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              palette.inkMuted,
                              size: 10.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: SkyIslandTokens.spaceXs),
                  Semantics(
                    button: true,
                    label: 'Remove staged voice clip',
                    child: GestureDetector(
                      key: const ValueKey<String>('staged-voice-remove-button'),
                      behavior: HitTestBehavior.opaque,
                      onTap: onRemove,
                      child: SizedBox(
                        width: 26.0,
                        height: 26.0,
                        child: Center(
                          child: Icon(
                            Icons.close_rounded,
                            size: SkyIslandTokens.iconSizeMd,
                            color: palette.inkMuted,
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
    );
  }
}

final class _StagedVoiceMiniWavePainter extends CustomPainter {
  const _StagedVoiceMiniWavePainter({
    required this.peaks,
    required this.accent,
    required this.muted,
    required this.progress,
  });

  final List<int> peaks;
  final Color accent;
  final Color muted;
  final double progress;

  static const int _bars = 16;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 2.0 || size.height <= 2.0) return;
    final step = size.width / _bars;
    final centerY = size.height * 0.5;
    final barW = math.max(1.5, step * 0.48);

    for (var i = 0; i < _bars; i++) {
      final normIdx = peaks.isEmpty
          ? 0.25
          : (peaks[(i * peaks.length ~/ _bars).clamp(0, peaks.length - 1)]
                    .clamp(12, 100) /
                100.0);
      final h = (normIdx * size.height * 0.86).clamp(3.0, size.height);
      final frac = i / _bars;
      final played = progress > 0.0 && frac <= progress;
      final paint = Paint()
        ..color = played
            ? accent
            : muted.withValues(alpha: SkyIslandTokens.alphaSecondaryLabel)
        ..strokeWidth = barW
        ..strokeCap = StrokeCap.round;
      final x = i * step + step * 0.5;
      canvas.drawLine(
        Offset(x, centerY - h * 0.5),
        Offset(x, centerY + h * 0.5),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _StagedVoiceMiniWavePainter old) =>
      old.accent != accent ||
      old.muted != muted ||
      (old.progress - progress).abs() > 0.01 ||
      !identical(old.peaks, peaks);
}
