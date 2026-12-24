part of 'morphing_bubble_dock.dart';

final class _MorphRecordingHeader extends StatelessWidget {
  const _MorphRecordingHeader({
    super.key,
    required this.snapshot,
    required this.surface,
    required this.accent,
    required this.isRoomMode,
    required this.roomStyle,
    required this.rmsLevel,
  });

  final PdaVoiceRecordingSnapshot snapshot;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final bool isRoomMode;
  final RoomStyle roomStyle;
  final double rmsLevel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final badgeLabel = snapshot.directAudioOnly
        ? 'Direct Audio'
        : snapshot.sttConnected
        ? 'Live STT'
        : 'Native Audio';
    final badgeColor = snapshot.directAudioOnly
        ? (isRoomMode ? roomStyle.accentWarm : colors.accentSecondary)
        : snapshot.sttConnected
        ? (isRoomMode ? roomStyle.accentWarm : colors.statusOk)
        : surface.inkMuted;
    final badgeIcon = snapshot.directAudioOnly
        ? Icons.graphic_eq_rounded
        : snapshot.sttConnected
        ? Icons.subtitles_outlined
        : Icons.mic_rounded;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StatusDot(
                color: snapshot.inCancelZone ? colors.statusDanger : accent,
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
                  surface.inkPrimary,
                  size: 13,
                  weight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _MorphHarmonicWaveform(
                  peaks: snapshot.livePeaks,
                  color: accent,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.42)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(badgeIcon, size: 11, color: badgeColor),
                    const SizedBox(width: 4),
                    Text(
                      badgeLabel,
                      style: PolyglotTypography.monoBadge(
                        badgeColor,
                        size: 9.5,
                      ),
                    ),
                  ],
                ),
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
                            surface.inkPrimary,
                            size: 13.5,
                          ).copyWith(height: 1.4),
                        ),
                      if (snapshot.interimStash.isNotEmpty)
                        TextSpan(
                          text: snapshot.interimStash,
                          style: PolyglotTypography.body(
                            surface.inkPrimary.withValues(alpha: 0.48),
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
              style: PolyglotTypography.uiLabel(surface.inkMuted, size: 12),
            ),
        ],
      ),
    );
  }
}

final class _MorphHoldGestureCues extends StatelessWidget {
  const _MorphHoldGestureCues({
    required this.snapshot,
    required this.surface,
    required this.accent,
    required this.onTapLock,
  });

  final PdaVoiceRecordingSnapshot snapshot;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onTapLock;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final inCancel = snapshot.inCancelZone;
    final inLock = snapshot.inLockZone;

    return Padding(
      padding: const EdgeInsets.only(right: 6, bottom: 8, top: 4),
      child: Row(
        children: [
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.chevron_left_rounded,
                  size: 15,
                  color: inCancel ? colors.statusDanger : surface.inkMuted,
                ),
                Flexible(
                  child: Text(
                    inCancel ? 'Release to cancel' : 'Slide left to cancel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      inCancel ? colors.statusDanger : surface.inkMuted,
                      size: 10.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Semantics(
              button: true,
              label: 'Lock hands-free recording',
              child: InkWell(
                key: const ValueKey<String>('voice-tap-lock-button'),
                borderRadius: BorderRadius.circular(999),
                onTap: () {
                  unawaited(HapticFeedback.mediumImpact());
                  onTapLock();
                },
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 36),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          inLock
                              ? Icons.lock_rounded
                              : Icons.lock_open_rounded,
                          size: 13.5,
                          color: inLock ? accent : surface.inkMuted,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            inLock ? 'Release to lock' : 'Slide up to lock',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              inLock ? accent : surface.inkMuted,
                              size: 10.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _MorphLockedActionRow extends StatelessWidget {
  const _MorphLockedActionRow({
    required this.snapshot,
    required this.surface,
    required this.accent,
    required this.onCancel,
    required this.onSend,
  });

  final PdaVoiceRecordingSnapshot snapshot;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onCancel;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        OutlinedButton.icon(
          key: const ValueKey<String>('voice-locked-cancel'),
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.statusDanger,
            side: BorderSide(
              color: colors.statusDanger.withValues(alpha: 0.55),
            ),
            minimumSize: const Size(0, 40),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          onPressed: snapshot.isFinalizing ? null : onCancel,
          icon: const Icon(Icons.delete_outline_rounded, size: 16),
          label: const Text('Cancel'),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              'Hands-free locked',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(accent, size: 10.5),
            ),
          ),
        ),
        FilledButton.icon(
          key: const ValueKey<String>('voice-locked-send'),
          style: FilledButton.styleFrom(
            backgroundColor: surface.accent,
            foregroundColor: surface.onAccent,
            minimumSize: const Size(0, 40),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          onPressed: snapshot.isFinalizing ? null : onSend,
          icon: snapshot.isFinalizing
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: surface.onAccent,
                  ),
                )
              : const Icon(Icons.arrow_upward_rounded, size: 16),
          label: const Text('Send'),
        ),
      ],
    );
  }
}

final class _MorphHarmonicWaveform extends StatelessWidget {
  const _MorphHarmonicWaveform({
    required this.peaks,
    required this.color,
  });

  final List<int> peaks;
  final Color color;

  static const int _barCount = 24;

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final samples = peaks.length >= _barCount
        ? peaks.sublist(peaks.length - _barCount)
        : <int>[
            ...List<int>.filled(_barCount - peaks.length, 10),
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
                  duration: disableAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 85),
                  height:
                      (4 +
                              (samples[i].clamp(0, 100) / 100.0) *
                                  (16.0 +
                                      3.0 *
                                          math.sin(
                                            (i / _barCount) * math.pi,
                                          )))
                          .clamp(4.0, 23.0),
                  decoration: BoxDecoration(
                    color: color.withValues(
                      alpha: 0.42 + (i / samples.length) * 0.58,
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

/// Lightweight layout observer reporting the floating dock's rendered height
/// back to `ChatScreen` so timeline bottom scroll padding stays exact.
final class _DockHeightReporter extends SingleChildRenderObjectWidget {
  const _DockHeightReporter({
    required this.onHeightChanged,
    required super.child,
  });

  final ValueChanged<double>? onHeightChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDockHeightReporter(onHeightChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderDockHeightReporter renderObject,
  ) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

final class _RenderDockHeightReporter extends RenderProxyBox {
  _RenderDockHeightReporter(this.onHeightChanged);

  ValueChanged<double>? onHeightChanged;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    final cb = onHeightChanged;
    if (cb == null || !hasSize) return;
    final h = size.height;
    if (_lastHeight == null || (h - _lastHeight!).abs() > 1.0) {
      _lastHeight = h;
      WidgetsBinding.instance.addPostFrameCallback((_) => cb(h));
    }
  }
}
