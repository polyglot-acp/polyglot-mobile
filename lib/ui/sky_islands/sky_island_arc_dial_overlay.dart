import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'sky_island_arc_dial_solver.dart';
import 'sky_island_tokens.dart';

/// Restrained darkroom arc rail overlay rendered only while dragging
/// [SkyIslandTopArcDial].
final class SkyArcDialOverlay extends StatelessWidget {
  const SkyArcDialOverlay({
    super.key,
    required this.track,
    required this.sample,
    required this.unfold,
    required this.restRadius,
    required this.palette,
  });

  static const double overlayHeight = 196.0;

  final SkyArcTrack track;
  final SkyArcSample sample;
  final double unfold;
  final double restRadius;
  final SkyIslandPalette palette;

  @override
  Widget build(BuildContext context) {
    final u = unfold.clamp(0.0, 1.0);
    if (u <= 0.02) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final origin = Offset(
          constraints.maxWidth * 0.5,
          SkyIslandTokens.crownRestHeight * 0.5,
        );
        final detents = track.detentPoints;

        return Stack(
          key: const ValueKey<String>('sky-top-arc-dial-overlay'),
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _SkyArcRailPainter(
                  origin: origin,
                  track: track,
                  sample: sample,
                  unfold: u,
                  restRadius: restRadius,
                  palette: palette,
                ),
              ),
            ),
            for (var i = 0; i < detents.length; i++)
              _buildDetentLabel(
                index: i,
                mode: track.slots[i],
                detentCenter: origin + detents[i],
                maxWidth: constraints.maxWidth,
                unfold: u,
              ),
          ],
        );
      },
    );
  }

  Widget _buildDetentLabel({
    required int index,
    required SkyIslandMode mode,
    required Offset detentCenter,
    required double maxWidth,
    required double unfold,
  }) {
    final isArmed = sample.activeDetentIndex == index;
    final accent = mode.accentIn(palette);
    final isVertical = track.unitDir.dx.abs() < 0.25;

    final Offset labelPos;
    if (index == 0) {
      labelPos = Offset(
        detentCenter.dx,
        detentCenter.dy + SkyIslandTokens.spaceXl + SkyIslandTokens.spaceXs,
      );
    } else if (isVertical) {
      labelPos = Offset(detentCenter.dx + 104.0, detentCenter.dy);
    } else {
      final n = track.normalAt(index * track.stepLength);
      labelPos = Offset(
        detentCenter.dx + n.dx * SkyIslandTokens.spaceSm,
        detentCenter.dy + SkyIslandTokens.spaceXl + SkyIslandTokens.spaceMd,
      );
    }

    const boxW = 120.0;
    final left = (labelPos.dx - boxW * 0.5)
        .clamp(
          SkyIslandTokens.spaceXxs,
          math.max(
            SkyIslandTokens.spaceXxs,
            maxWidth - boxW - SkyIslandTokens.spaceXxs,
          ),
        )
        .toDouble();
    final top = (labelPos.dy - SkyIslandTokens.spaceSm).clamp(
      SkyIslandTokens.spaceXxs,
      overlayHeight - SkyIslandTokens.spaceXl - SkyIslandTokens.spaceXs,
    );

    final originClear = index == 0
        ? ((sample.visualSlot - 0.15) / 0.45).clamp(0.0, 1.0)
        : 1.0;
    final opacity = (unfold * originClear).clamp(0.0, 1.0);
    if (opacity <= 0.02) return const SizedBox.shrink();

    final color = isArmed
        ? accent.withValues(alpha: SkyIslandTokens.alphaActiveLabel)
        : palette.inkPrimary.withValues(
            alpha: SkyIslandTokens.alphaSecondaryLabel,
          );

    return Positioned(
      left: left,
      top: top,
      width: boxW,
      child: Opacity(
        opacity: opacity,
        child: Center(
          child: DecoratedBox(
            key: ValueKey<String>('sky-arc-detent-pill-${mode.name}'),
            decoration: BoxDecoration(
              color: palette.surfaceBase.withValues(
                alpha: SkyIslandTokens.surfaceOpacityHero,
              ),
              borderRadius: BorderRadius.circular(
                SkyIslandTokens.composerPillRadius,
              ),
              border: Border.all(
                color: palette.hairline,
                width: SkyIslandTokens.lightGlassHairlineWidth,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: palette.shadowColor.withValues(alpha: 0.08),
                  blurRadius: SkyIslandTokens.spaceSm,
                  offset: const Offset(0.0, 2.0),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 8.0,
                vertical: 3.0,
              ),
              child: Text(
                mode.label,
                key: ValueKey<String>('sky-arc-detent-${mode.name}'),
                textAlign: TextAlign.center,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: SkyIslandTokens.monoStyle(
                  color,
                  size: isArmed
                      ? SkyIslandTokens.textLabel
                      : SkyIslandTokens.textMicro,
                  weight: isArmed ? FontWeight.w700 : FontWeight.w500,
                  letterSpacing: isArmed
                      ? SkyIslandTokens.letterSpacingArmed
                      : SkyIslandTokens.letterSpacingKicker,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _SkyArcRailPainter extends CustomPainter {
  const _SkyArcRailPainter({
    required this.origin,
    required this.track,
    required this.sample,
    required this.unfold,
    required this.restRadius,
    required this.palette,
  });

  final Offset origin;
  final SkyArcTrack track;
  final SkyArcSample sample;
  final double unfold;
  final double restRadius;
  final SkyIslandPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final u = unfold.clamp(0.0, 1.0);
    if (u <= 0.01) return;

    final activeAccent = sample.activeMode.accentIn(palette);
    final awayT = (sample.visualSlot.abs() / 0.42).clamp(0.0, 1.0);
    if (awayT > 0.04) {
      final slotRect = Rect.fromCenter(
        center: origin,
        width: SkyIslandTokens.crownRestWidth,
        height: SkyIslandTokens.crownRestHeight,
      );
      final slotRRect = RRect.fromRectAndRadius(
        slotRect,
        Radius.circular(restRadius),
      );
      final k = u * awayT;
      canvas.drawRRect(
        slotRRect,
        Paint()
          ..color = palette.surfaceRecessed.withValues(
            alpha: SkyIslandTokens.alphaSecondaryLabel * k,
          ),
      );
      canvas.drawRRect(
        slotRRect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = SkyIslandTokens.strokeHairline
          ..color = palette.hairline.withValues(
            alpha: SkyIslandTokens.alphaHairlineStrong * k,
          ),
      );
    }

    final total = track.totalArcLength;
    final step = track.stepLength;
    final currentS = sample.visualArcS.clamp(0.0, total);
    const segments = 28;

    Path buildArc(double endS, int segCount) {
      final p = Path();
      for (var i = 0; i <= segCount; i++) {
        final pt = origin + track.pointAt(endS * i / segCount);
        if (i == 0) {
          p.moveTo(pt.dx, pt.dy);
        } else {
          p.lineTo(pt.dx, pt.dy);
        }
      }
      return p;
    }

    canvas.drawPath(
      buildArc(total, segments),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.strokeHairline
        ..color = palette.inkPrimary.withValues(
          alpha: SkyIslandTokens.alphaHairlineSubtle * u,
        ),
    );
    if (currentS > 1.0) {
      final activeSegs = math.max(4, (segments * (currentS / total)).round());
      canvas.drawPath(
        buildArc(currentS, activeSegs),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = SkyIslandTokens.rimWidthArmed
          ..strokeCap = StrokeCap.round
          ..color = activeAccent.withValues(
            alpha: SkyIslandTokens.alphaHairlineStrong * u,
          ),
      );
    }

    for (final thresholdS in <double>[step * 0.5, step * 1.5]) {
      final pt = origin + track.pointAt(thresholdS);
      final n = track.normalAt(thresholdS);
      final crossed = currentS >= thresholdS;
      canvas.drawLine(
        pt - n * SkyIslandTokens.spaceXxs,
        pt + n * SkyIslandTokens.spaceXxs,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = SkyIslandTokens.strokeStandard
          ..strokeCap = StrokeCap.round
          ..color = crossed
              ? activeAccent.withValues(
                  alpha: SkyIslandTokens.alphaHairlineStrong * u,
                )
              : palette.inkPrimary.withValues(
                  alpha: SkyIslandTokens.alphaHairlineSubtle * u,
                ),
      );
    }

    final detents = track.detentPoints;
    for (var i = 0; i < detents.length; i++) {
      final center = origin + detents[i];
      final armed = sample.activeDetentIndex == i;
      final accent = track.slots[i].accentIn(palette);

      if (i == 2) {
        final endN = track.normalAt(total);
        canvas.drawLine(
          center - endN * SkyIslandTokens.spaceXs,
          center + endN * SkyIslandTokens.spaceXs,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = armed
                ? SkyIslandTokens.strokeActive
                : SkyIslandTokens.strokeStandard
            ..strokeCap = StrokeCap.round
            ..color = accent.withValues(
              alpha:
                  (armed
                      ? SkyIslandTokens.alphaActiveLabel
                      : SkyIslandTokens.alphaTetherRest) *
                  u,
            ),
        );
      }

      if (armed) {
        canvas.drawCircle(
          center,
          SkyIslandTokens.spaceXxs,
          Paint()
            ..color = accent.withValues(
              alpha: SkyIslandTokens.alphaActiveLabel * u,
            ),
        );
        canvas.drawCircle(
          center,
          SkyIslandTokens.spaceXs,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = SkyIslandTokens.strokeHairline
            ..color = accent.withValues(
              alpha: SkyIslandTokens.alphaTetherRest * u,
            ),
        );
      } else {
        const r = SkyIslandTokens.detentDotRadius;
        canvas.drawCircle(
          center,
          r,
          Paint()
            ..color = palette.surfaceBase.withValues(
              alpha: SkyIslandTokens.alphaActiveLabel * u,
            ),
        );
        canvas.drawCircle(
          center,
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = SkyIslandTokens.strokeStandard
            ..color =
                (i == 0 ? palette.inkPrimary : accent).withValues(
                  alpha: SkyIslandTokens.alphaDimmedLabel * u,
                ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SkyArcRailPainter old) =>
      (old.unfold - unfold).abs() > 0.004 ||
      (old.sample.visualSlot - sample.visualSlot).abs() > 0.004 ||
      old.sample.activeDetentIndex != sample.activeDetentIndex ||
      old.track.unitDir != track.unitDir ||
      old.palette.brightness != palette.brightness;
}
