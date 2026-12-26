part of 'sky_island_effort_lever.dart';

@immutable
final class _SkyThumbArcState {
  const _SkyThumbArcState({
    required this.track,
    required this.tiers,
    required this.selectedIndex,
    required this.accent,
    required this.palette,
  });

  final SkyThumbArcTrack track;
  final List<String> tiers;
  final int selectedIndex;
  final Color accent;
  final SkyIslandPalette palette;
}

/// Plain non-[ChangeNotifier] bridge between [SkyIslandEffortLeverState] and
/// its root-overlay [_SkyThumbArcOverlayState].
///
/// The overlay owns and disposes its own [ValueNotifier]s inside the root
/// [Overlay] subtree so unmounting the lever mid-drag during a build frame can
/// never dispose a notifier still listened to by a deferred-removal overlay.
final class _SkyThumbArcController {
  _SkyThumbArcState? _state;
  double _continuousU = 0.0;
  _SkyThumbArcOverlayState? _attached;

  void updateLabels(_SkyThumbArcState? state) {
    _state = state;
    _attached?._setLabels(state);
  }

  void updateContinuousU(double u) {
    _continuousU = u;
    _attached?._setContinuousU(u);
  }

  void clear() {
    _state = null;
    _attached = null;
  }
}

final class _SkyThumbArcOverlay extends StatefulWidget {
  const _SkyThumbArcOverlay({required this.controller});

  final _SkyThumbArcController controller;

  @override
  State<_SkyThumbArcOverlay> createState() => _SkyThumbArcOverlayState();
}

final class _SkyThumbArcOverlayState extends State<_SkyThumbArcOverlay> {
  late final ValueNotifier<_SkyThumbArcState?> _labelsNotifier;
  late final ValueNotifier<double> _continuousUNotifier;
  late final Listenable _painterRepaint;

  @override
  void initState() {
    super.initState();
    _labelsNotifier = ValueNotifier<_SkyThumbArcState?>(
      widget.controller._state,
    );
    _continuousUNotifier = ValueNotifier<double>(
      widget.controller._continuousU,
    );
    _painterRepaint = Listenable.merge(<Listenable>[
      _labelsNotifier,
      _continuousUNotifier,
    ]);
    widget.controller._attached = this;
  }

  @override
  void didUpdateWidget(covariant _SkyThumbArcOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      if (identical(oldWidget.controller._attached, this)) {
        oldWidget.controller._attached = null;
      }
      widget.controller._attached = this;
      _labelsNotifier.value = widget.controller._state;
      _continuousUNotifier.value = widget.controller._continuousU;
    }
  }

  @override
  void dispose() {
    if (identical(widget.controller._attached, this)) {
      widget.controller._attached = null;
    }
    _labelsNotifier.dispose();
    _continuousUNotifier.dispose();
    super.dispose();
  }

  void _setLabels(_SkyThumbArcState? state) {
    if (mounted) _labelsNotifier.value = state;
  }

  void _setContinuousU(double u) {
    if (mounted) _continuousUNotifier.value = u;
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return IgnorePointer(
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          key: const ValueKey<String>('sky-effort-thumb-arc-overlay'),
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _SkyThumbArcLinePainter(
                  labelsNotifier: _labelsNotifier,
                  continuousUNotifier: _continuousUNotifier,
                  repaint: _painterRepaint,
                ),
              ),
            ),
            Positioned.fill(
              child: ValueListenableBuilder<_SkyThumbArcState?>(
                valueListenable: _labelsNotifier,
                builder: (context, state, _) {
                  if (state == null) return const SizedBox.shrink();
                  return Stack(
                    children: [
                      for (var i = 0; i < state.tiers.length; i++)
                        _buildBareLabel(
                          state: state,
                          index: i,
                          screen: screen,
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBareLabel({
    required _SkyThumbArcState state,
    required int index,
    required Size screen,
  }) {
    const labelW = 104.0;
    const estimatedLabelH = 26.0;
    final pt =
        state.track.pointForIndex(index.toDouble()) +
        state.track.normal * SkyIslandTokens.spaceLg;
    final left = (pt.dx - labelW * 0.5)
        .clamp(
          SkyIslandTokens.spaceSm,
          math.max(
            SkyIslandTokens.spaceSm,
            screen.width - labelW - SkyIslandTokens.spaceSm,
          ),
        )
        .toDouble();
    final top = (pt.dy - estimatedLabelH * 0.5)
        .clamp(
          SkyIslandTokens.spaceMd,
          math.max(
            SkyIslandTokens.spaceMd,
            screen.height - estimatedLabelH - SkyIslandTokens.spaceMd,
          ),
        )
        .toDouble();
    final active = index == state.selectedIndex;

    return Positioned(
      left: left,
      top: top,
      width: labelW,
      child: Center(
        child: Transform.scale(
          scale: active ? 1.06 : 0.94,
          child: DecoratedBox(
            key: ValueKey<String>('sky-effort-detent-pill-$index'),
            decoration: BoxDecoration(
              color: state.palette.surfaceBase.withValues(
                alpha: SkyIslandTokens.surfaceOpacityHero,
              ),
              borderRadius: BorderRadius.circular(
                SkyIslandTokens.composerPillRadius,
              ),
              border: Border.all(
                color: state.palette.hairline,
                width: SkyIslandTokens.lightGlassHairlineWidth,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: state.palette.shadowColor.withValues(alpha: 0.08),
                  blurRadius: SkyIslandTokens.spaceSm,
                  offset: const Offset(0.0, 2.0),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 7.0,
                vertical: 2.5,
              ),
              child: Text(
                state.tiers[index],
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: SkyIslandTokens.monoStyle(
                  active
                      ? state.accent
                      : state.palette.inkSecondary.withValues(
                          alpha: SkyIslandTokens.alphaSecondaryLabel,
                        ),
                  size: active
                      ? SkyIslandTokens.textCaption
                      : SkyIslandTokens.textMicro,
                  weight: active ? FontWeight.w700 : FontWeight.w500,
                  letterSpacing: SkyIslandTokens.letterSpacingKicker,
                  suppressDecoration: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _SkyThumbArcLinePainter extends CustomPainter {
  _SkyThumbArcLinePainter({
    required this.labelsNotifier,
    required this.continuousUNotifier,
    required super.repaint,
  });

  final ValueListenable<_SkyThumbArcState?> labelsNotifier;
  final ValueListenable<double> continuousUNotifier;

  @override
  void paint(Canvas canvas, Size size) {
    final state = labelsNotifier.value;
    if (state == null) return;
    final track = state.track;
    final maxIdx = track.maxIdx;
    final clampedU = continuousUNotifier.value.clamp(0.0, maxIdx.toDouble());
    final palette = state.palette;

    const samples = 28;
    final fullPath = Path();
    final activePath = Path();
    var activeStarted = false;
    for (var s = 0; s <= samples; s++) {
      final u = (s / samples) * maxIdx;
      final p = track.pointForIndex(u);
      if (s == 0) {
        fullPath.moveTo(p.dx, p.dy);
      } else {
        fullPath.lineTo(p.dx, p.dy);
      }
      if (u <= clampedU) {
        if (!activeStarted) {
          activePath.moveTo(p.dx, p.dy);
          activeStarted = true;
        } else {
          activePath.lineTo(p.dx, p.dy);
        }
      }
    }
    final pActive = track.pointForIndex(clampedU);
    if (activeStarted) {
      activePath.lineTo(pActive.dx, pActive.dy);
    }

    canvas.drawPath(
      fullPath,
      Paint()
        ..color = palette.shadowColor.withValues(
          alpha: palette.isDark
              ? SkyIslandTokens.alphaDimmedLabel
              : SkyIslandTokens.alphaHairlineSubtle,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeHalo
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      fullPath,
      Paint()
        ..color = palette.inkMuted.withValues(
          alpha: SkyIslandTokens.alphaTetherRest,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeStandard
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      activePath,
      Paint()
        ..color = state.accent.withValues(
          alpha: SkyIslandTokens.alphaActiveLabel,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeActive
        ..strokeCap = StrokeCap.round,
    );

    for (var i = 0; i < state.tiers.length; i++) {
      final p = track.pointForIndex(i.toDouble());
      final passed = i <= clampedU + 0.12;
      final isSelected = i == state.selectedIndex;
      canvas.drawCircle(
        p,
        isSelected
            ? SkyIslandTokens.detentDotRadius
            : SkyIslandTokens.detentMicroRadius,
        Paint()
          ..color = (passed ? state.accent : palette.inkMuted).withValues(
            alpha: isSelected
                ? SkyIslandTokens.alphaActiveLabel
                : (passed
                      ? SkyIslandTokens.alphaSecondaryLabel
                      : SkyIslandTokens.alphaDimmedLabel),
          ),
      );
    }

    canvas.drawCircle(
      pActive,
      SkyIslandTokens.statusDotMd,
      Paint()
        ..color = state.accent.withValues(
          alpha: SkyIslandTokens.alphaHairlineDefault,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeHairline,
    );
    canvas.drawCircle(
      pActive,
      SkyIslandTokens.statusDotSm * 0.65,
      Paint()..color = state.accent,
    );
  }

  @override
  bool shouldRepaint(covariant _SkyThumbArcLinePainter old) =>
      old.labelsNotifier != labelsNotifier ||
      old.continuousUNotifier != continuousUNotifier;
}
