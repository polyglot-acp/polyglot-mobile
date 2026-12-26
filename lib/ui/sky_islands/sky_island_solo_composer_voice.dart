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

/// Organic exterior acoustic perimeter vibration halo painted *outside* the
/// frosted composer/omnibar contour while recording is active.
///
/// Renders 1–2 ultra-fine concentric rounded contour ripples expanding
/// `2–10dp` beyond the outer glass border, breathing smoothly with real-time
/// [rmsLevel] and [elapsedMs] phase. Uses finite damped smoothing (zero
/// infinite tickers, zero idle overhead when inactive, respects
/// `MediaQuery.disableAnimations`).
final class SkyIslandAcousticHalo extends StatefulWidget {
  const SkyIslandAcousticHalo({
    super.key,
    required this.active,
    required this.borderRadius,
    required this.accentColor,
    required this.rmsLevel,
    required this.elapsedMs,
    required this.isCancelArmed,
    required this.isHandsFree,
    required this.child,
  });

  final bool active;
  final BorderRadius borderRadius;
  final Color accentColor;
  final double rmsLevel;
  final int elapsedMs;
  final bool isCancelArmed;
  final bool isHandsFree;
  final Widget child;

  @override
  State<SkyIslandAcousticHalo> createState() => _SkyIslandAcousticHaloState();
}

final class _SkyIslandAcousticHaloState extends State<SkyIslandAcousticHalo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _smoothController;
  double _fromRms = 0.0;
  double _toRms = 0.0;
  double _fromPhase = 0.0;
  double _toPhase = 0.0;

  double _phaseFor(int elapsedMs) => (elapsedMs / 1000.0) * math.pi * 1.45;

  double _effectiveRms(double raw, {required bool isHandsFree}) {
    final clamped = raw.clamp(0.0, 1.0);
    if (isHandsFree) {
      return math.max(clamped, 0.24);
    }
    return math.max(clamped, 0.14);
  }

  @override
  void initState() {
    super.initState();
    _smoothController = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.composerAcousticHaloSmoothDuration,
      value: 1.0,
    );
    if (widget.active) {
      _toRms = _effectiveRms(widget.rmsLevel, isHandsFree: widget.isHandsFree);
      _fromRms = _toRms;
      _toPhase = _phaseFor(widget.elapsedMs);
      _fromPhase = _toPhase;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) &&
        _smoothController.isAnimating) {
      _smoothController.stop();
      _smoothController.value = 1.0;
      _fromRms = _toRms;
      _fromPhase = _toPhase;
    }
  }

  @override
  void didUpdateWidget(covariant SkyIslandAcousticHalo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      if (_smoothController.isAnimating) {
        _smoothController.stop();
        _smoothController.value = 1.0;
      }
      _fromRms = 0.0;
      _toRms = 0.0;
      _fromPhase = 0.0;
      _toPhase = 0.0;
      return;
    }

    final nextRms = _effectiveRms(
      widget.rmsLevel,
      isHandsFree: widget.isHandsFree,
    );
    final nextPhase = _phaseFor(widget.elapsedMs);
    final changed =
        !oldWidget.active ||
        (nextRms - _toRms).abs() > 0.005 ||
        (nextPhase - _toPhase).abs() > 0.01;
    if (!changed) return;

    final t = Curves.easeOutCubic.transform(_smoothController.value);
    _fromRms = !oldWidget.active ? 0.0 : lerpDouble(_fromRms, _toRms, t)!;
    _toRms = nextRms;
    _fromPhase = !oldWidget.active
        ? nextPhase
        : lerpDouble(_fromPhase, _toPhase, t)!;
    _toPhase = nextPhase;

    if (MediaQuery.disableAnimationsOf(context)) {
      _smoothController.value = 1.0;
      _fromRms = _toRms;
      _fromPhase = _toPhase;
    } else {
      _smoothController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _smoothController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    // Keep widget tree depth invariant across inactive <-> active toggles so
    // the nested SkyIslandSurface, BackdropFilter, and AnimatedSize preserve
    // state and morph smoothly without remounting.
    return AnimatedBuilder(
      animation: _smoothController,
      child: widget.child,
      builder: (context, child) {
        if (!widget.active) {
          return CustomPaint(child: child);
        }
        final t = disableAnimations
            ? 1.0
            : Curves.easeOutCubic.transform(_smoothController.value);
        final rms = lerpDouble(_fromRms, _toRms, t)!;
        final phase = lerpDouble(_fromPhase, _toPhase, t)!;
        return CustomPaint(
          painter: _ExteriorAcousticHaloPainter(
            borderRadius: widget.borderRadius,
            accentColor: widget.accentColor,
            isDark: palette.isDark,
            rmsLevel: rms,
            phase: phase,
            isCancelArmed: widget.isCancelArmed,
            isHandsFree: widget.isHandsFree,
          ),
          child: child,
        );
      },
    );
  }
}

final class _ExteriorAcousticHaloPainter extends CustomPainter {
  const _ExteriorAcousticHaloPainter({
    required this.borderRadius,
    required this.accentColor,
    required this.isDark,
    required this.rmsLevel,
    required this.phase,
    required this.isCancelArmed,
    required this.isHandsFree,
  });

  final BorderRadius borderRadius;
  final Color accentColor;
  final bool isDark;
  final double rmsLevel;
  final double phase;
  final bool isCancelArmed;
  final bool isHandsFree;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4.0 || size.height <= 4.0) return;
    final rrect = borderRadius.toRRect(Offset.zero & size);
    final energy = rmsLevel.clamp(0.0, 1.0);
    final wavePrimary = 0.5 + 0.5 * math.sin(phase);
    final waveSecondary = 0.5 + 0.5 * math.sin(phase + math.pi * 0.85);
    final modeAlphaScale = isDark ? 1.0 : 0.82;

    final innerExpand =
        (SkyIslandTokens.composerAcousticHaloMinExpand +
                energy * (isCancelArmed ? 3.2 : 4.2) +
                wavePrimary * (isHandsFree ? 1.2 : 1.6))
            .clamp(
              SkyIslandTokens.composerAcousticHaloMinExpand,
              SkyIslandTokens.composerAcousticHaloMaxExpand,
            );
    final outerExpand =
        (innerExpand +
                2.2 +
                energy * (isCancelArmed ? 1.6 : 2.6) +
                waveSecondary * 1.1)
            .clamp(
              SkyIslandTokens.composerAcousticHaloMinExpand + 1.5,
              SkyIslandTokens.composerAcousticHaloMaxExpand,
            );

    final innerAlpha =
        (lerpDouble(0.24, 0.50, energy)! *
                (0.85 + wavePrimary * 0.15) *
                modeAlphaScale)
            .clamp(0.0, 0.65);
    final outerAlpha =
        (lerpDouble(0.10, 0.26, energy)! *
                (0.75 + waveSecondary * 0.25) *
                modeAlphaScale)
            .clamp(0.0, 0.38);

    // Subtle diffused breath stroke directly outside the glass rim.
    canvas.drawRRect(
      rrect.inflate(innerExpand * 0.85),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..color = accentColor.withValues(alpha: innerAlpha * 0.24),
    );

    // Ring 1: crisp inner acoustic resonance contour.
    canvas.drawRRect(
      rrect.inflate(innerExpand),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = isCancelArmed ? 1.25 : 1.05
        ..color = accentColor.withValues(alpha: innerAlpha),
    );

    // Ring 2: delicate outer concentric ripple fading into open sky.
    canvas.drawRRect(
      rrect.inflate(outerExpand),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.80
        ..color = accentColor.withValues(alpha: outerAlpha),
    );
  }

  @override
  bool shouldRepaint(covariant _ExteriorAcousticHaloPainter old) =>
      old.borderRadius != borderRadius ||
      old.accentColor != accentColor ||
      old.isDark != isDark ||
      old.isCancelArmed != isCancelArmed ||
      old.isHandsFree != isHandsFree ||
      (old.rmsLevel - rmsLevel).abs() > 0.004 ||
      (old.phase - phase).abs() > 0.008;
}

/// Clean interior live ASR transcript & quiet status surface rendered directly
/// inside the frosted composer/omnibar island during voice capture.
///
/// Replaces the superseded internal waveform & bare floating caption: live
/// streaming speech (`confirmedText` + soft italic `interimStash`) flows
/// inside the frosted glass completely isolated from background messages, with
/// a crisp monospace timer tucked neatly in the bottom-right corner and full
/// TalkBack `CustomSemanticsAction` support.
final class SkyIslandVoiceTranscript extends StatelessWidget {
  const SkyIslandVoiceTranscript({
    super.key,
    required this.snapshot,
    required this.isCancelArmed,
    required this.isHandsFree,
    this.onSendVoice,
    this.onCancelVoice,
    this.onStageVoice,
    this.onLockHandsFree,
  });

  final PdaVoiceRecordingSnapshot snapshot;
  final bool isCancelArmed;
  final bool isHandsFree;
  final VoidCallback? onSendVoice;
  final VoidCallback? onCancelVoice;
  final VoidCallback? onStageVoice;
  final VoidCallback? onLockHandsFree;

  String _idleStatusCopy() {
    if (snapshot.isFinalizing) return 'Finalizing…';
    if (snapshot.directAudioOnly || !snapshot.sttConnected) {
      return 'Direct audio…';
    }
    return 'Listening…';
  }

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
    final statusColor = isCancelArmed
        ? palette.dangerAccent.withValues(
            alpha: SkyIslandTokens.alphaActiveLabel,
          )
        : palette.inkMuted;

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

    final Widget bodyContent;
    if (snapshot.hasAnyCaption) {
      bodyContent = SingleChildScrollView(
        reverse: true,
        child: Text.rich(
          key: const ValueKey<String>('voice-recorder-live-caption'),
          TextSpan(
            children: [
              if (snapshot.confirmedText.isNotEmpty)
                TextSpan(
                  text: snapshot.confirmedText,
                  style: PolyglotTypography.body(
                    palette.inkPrimary,
                    size: 14.0,
                  ).copyWith(height: 1.42),
                ),
              if (snapshot.interimStash.isNotEmpty)
                TextSpan(
                  text: snapshot.interimStash,
                  style: PolyglotTypography.body(
                    palette.inkPrimary.withValues(
                      alpha: SkyIslandTokens.alphaSecondaryLabel,
                    ),
                    size: 14.0,
                  ).copyWith(
                    height: 1.42,
                    fontStyle: FontStyle.italic,
                  ),
                ),
            ],
          ),
        ),
      );
    } else {
      bodyContent = Text(
        _idleStatusCopy(),
        key: const ValueKey<String>('voice-recorder-status-copy'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: PolyglotTypography.body(
          statusColor,
          size: 13.5,
        ).copyWith(height: 1.42),
      );
    }

    return Semantics(
      liveRegion: true,
      label: isHandsFree
          ? 'Hands-free voice recording $timerLabel'
          : 'Voice recording $timerLabel',
      hint: isHandsFree
          ? 'Swipe right to send, swipe left to cancel, or tap to stage clip'
          : 'Release to send, slide left to cancel, or slide up for hands-free',
      customSemanticsActions: actions,
      child: ConstrainedBox(
        key: const ValueKey<String>('solo-composer-acoustic-ribbon'),
        constraints: const BoxConstraints(
          minHeight: SkyIslandTokens.composerMinHeight,
          maxHeight: SkyIslandTokens.composerVoiceMaxHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            SkyIslandTokens.spaceMd,
            10.0,
            SkyIslandTokens.spaceMd,
            10.0,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  heightFactor: 1.0,
                  child: bodyContent,
                ),
              ),
              const SizedBox(width: SkyIslandTokens.spaceSm),
              Padding(
                padding: const EdgeInsets.only(bottom: 2.0),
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
