import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

const double _kBloomTiltRad = 0.16;
const double _kBloomPerspective = 0.0018;

/// Descriptor for one island slot inside [SkyIslandSettingsConstellation].
@immutable
final class SkyConstellationItem {
  const SkyConstellationItem({
    required this.id,
    required this.child,
  });

  final String id;
  final Widget child;
}

/// Borderless Altitude-2 (`ephemeralFocus`) **Settings Constellation**
/// container (ADR 0014 / TD-009).
///
/// Strictly enforces the 3 canonical size classes with zero ad-hoc flex ratio
/// hacks:
/// 1. **Crown & Hero Islands** (`SkyIslandSizeClass.hero`): full-width centered
///    entities (top collapse crown + primary `MODEL` fission hub).
/// 2. **Standard Island Rows** (`SkyIslandSizeClass.standard`): equal-weight
///    `1:1` paired `62dp` single-thumb control blocks separated by
///    [SkyIslandTokens.islandGutter].
/// 3. **Open-Sky Buoys** (`SkyIslandSizeClass.openSkyBuoy`): borderless ambient
///    text triggers floating below the archipelago.
///
/// Event-driven **Co-Field Recoil**: engaging any island (or setting
/// [engagedItemId] while a Hero fission hub is expanded) gently recoils sibling
/// islands outward (`3.5dp`, `scale 0.965`, `opacity 0.62`) with zero idle
/// tickers.
final class SkyIslandSettingsConstellation extends StatefulWidget {
  const SkyIslandSettingsConstellation({
    super.key,
    required this.crownTitle,
    required this.onCollapse,
    this.crownBadge,
    this.crownAccent,
    this.heroItems = const <SkyConstellationItem>[],
    this.standardRows = const <List<SkyConstellationItem>>[],
    this.buoys = const <Widget>[],
    this.engagedItemId,
    this.bloomProgress = 1.0,
    this.originOffset = Offset.zero,
  });

  final String crownTitle;
  final VoidCallback onCollapse;
  final String? crownBadge;
  final Color? crownAccent;

  /// Full-width centered Hero islands (e.g., `MODEL` fission hub).
  final List<SkyConstellationItem> heroItems;

  /// Symmetric rows of Standard (`62dp`) islands (typically 1 or 2 per row).
  final List<List<SkyConstellationItem>> standardRows;

  /// Borderless Open-Sky Buoy widgets placed below the cluster.
  final List<Widget> buoys;

  /// Optional external active island ID (e.g. while `MODEL` fission is open).
  final String? engagedItemId;

  /// Optional bloom animation progress (`0.0..1.0`, default `1.0`).
  final double bloomProgress;

  /// Optional translation origin captured when opening from the top arc dial.
  final Offset originOffset;

  @override
  State<SkyIslandSettingsConstellation> createState() =>
      _SkyIslandSettingsConstellationState();
}

final class _SkyIslandSettingsConstellationState
    extends State<SkyIslandSettingsConstellation> {
  String? _pointerItemId;

  String? get _activeId => _pointerItemId ?? widget.engagedItemId;

  void _setPointerItem(String? id) {
    if (_pointerItemId == id || !mounted) return;
    setState(() {
      _pointerItemId = id;
    });
  }

  void _clearPointerItem(String id) {
    if (_pointerItemId != id || !mounted) return;
    setState(() {
      _pointerItemId = null;
    });
  }

  double _stagger(double start, double end) {
    final t = widget.bloomProgress.clamp(0.0, 1.0);
    if (t >= 1.0) return 1.0;
    final span = (end - start).clamp(0.01, 1.0);
    return Curves.easeOutCubic.transform(((t - start) / span).clamp(0.0, 1.0));
  }

  Widget _wrapBloom({
    required double slotT,
    required Offset fromOffset,
    required bool disableAnimations,
    required Widget child,
  }) {
    if (disableAnimations || slotT >= 0.999) return child;
    final dx = lerpDouble(fromOffset.dx, 0.0, slotT)!;
    final dy = lerpDouble(fromOffset.dy, 0.0, slotT)!;
    final scale = lerpDouble(0.72, 1.0, slotT)!;
    final tiltX = lerpDouble(-_kBloomTiltRad, 0.0, slotT)!;
    final opacity = (slotT * 1.35).clamp(0.0, 1.0);
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, _kBloomPerspective)
      ..translateByDouble(dx, dy, 0.0, 1.0)
      ..rotateX(tiltX)
      ..scaleByDouble(scale, scale, 1.0, 1.0);

    return Opacity(
      opacity: opacity,
      child: Transform(
        alignment: Alignment.topCenter,
        transform: matrix,
        child: child,
      ),
    );
  }

  Widget _wrapCoFieldSlot({
    required String id,
    required double slotT,
    required Offset bloomFrom,
    required Offset recoilShift,
    required bool disableAnimations,
    required Widget child,
  }) {
    final activeId = _activeId;
    final isReceding = activeId != null && activeId != id;
    final offset = isReceding ? recoilShift : Offset.zero;
    final scale = isReceding ? SkyIslandTokens.coFieldRecedeScale : 1.0;
    final opacity = isReceding ? SkyIslandTokens.alphaRecededIsland : 1.0;
    final animDuration = disableAnimations
        ? Duration.zero
        : SkyIslandTokens.coFieldDuration;

    return _wrapBloom(
      slotT: slotT,
      fromOffset: bloomFrom,
      disableAnimations: disableAnimations,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _setPointerItem(id),
        onPointerUp: (_) => _clearPointerItem(id),
        onPointerCancel: (_) => _clearPointerItem(id),
        child: AnimatedOpacity(
          duration: animDuration,
          curve: Curves.easeOutCubic,
          opacity: opacity,
          child: AnimatedContainer(
            duration: animDuration,
            curve: Curves.easeOutCubic,
            transformAlignment: Alignment.center,
            transform: Matrix4.identity()
              ..translateByDouble(offset.dx, offset.dy, 0.0, 1.0)
              ..scaleByDouble(scale, scale, 1.0, 1.0),
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final t = disableAnimations ? 1.0 : widget.bloomProgress.clamp(0.0, 1.0);
    final crownAccent = widget.crownAccent ?? palette.settingsAccent;
    final crownDx = lerpDouble(widget.originOffset.dx, 0.0, t)!;
    final crownDy = lerpDouble(widget.originOffset.dy, 0.0, t)!;
    final crownW = lerpDouble(
      SkyIslandTokens.crownRestWidth,
      SkyIslandTokens.crownExpandedWidth,
      t,
    )!;
    const shift = SkyIslandTokens.coFieldRecoilShiftPx;
    final buoysReceding = _activeId != null;

    return Column(
      key: const ValueKey<String>('sky-settings-constellation'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Transform.translate(
            offset: Offset(crownDx, crownDy),
            child: Semantics(
              button: true,
              label: 'Collapse ${widget.crownTitle}',
              child: GestureDetector(
                key: const ValueKey<String>('sky-constellation-crown-collapse'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  unawaited(HapticFeedback.selectionClick());
                  widget.onCollapse();
                },
                onVerticalDragEnd: (details) {
                  if ((details.primaryVelocity ?? 0.0) < -180.0) {
                    unawaited(HapticFeedback.selectionClick());
                    widget.onCollapse();
                  }
                },
                child: SkyIslandSurface(
                  width: crownW,
                  height: SkyIslandTokens.crownRestHeight,
                  padding: const EdgeInsets.symmetric(
                    horizontal: SkyIslandTokens.spaceMd,
                  ),
                  accentColor: crownAccent,
                  altitude: SkyIslandAltitude.ephemeralFocus,
                  radius: SkyIslandTokens.radiusPocket,
                  rimStrength: SkyIslandTokens.rimStrengthHero,
                  skylightTint: SkyIslandTokens.skylightTintHero,
                  opacity: SkyIslandTokens.surfaceOpacityHero,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: SkyIslandTokens.statusDotMd,
                        height: SkyIslandTokens.statusDotMd,
                        decoration: BoxDecoration(
                          color: crownAccent,
                          borderRadius: BorderRadius.circular(
                            SkyIslandTokens.radiusMicroDot,
                          ),
                        ),
                      ),
                      const SizedBox(width: SkyIslandTokens.spaceXs),
                      Flexible(
                        child: Text(
                          widget.crownTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SkyIslandTokens.monoStyle(
                            palette.inkPrimary,
                            size: SkyIslandTokens.textLabel,
                            weight: FontWeight.w600,
                            letterSpacing: SkyIslandTokens.letterSpacingKicker,
                          ),
                        ),
                      ),
                      if (widget.crownBadge != null &&
                          widget.crownBadge!.isNotEmpty) ...[
                        const SizedBox(width: SkyIslandTokens.spaceXs),
                        Flexible(
                          child: Text(
                            widget.crownBadge!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkyIslandTokens.monoStyle(
                              palette.inkMuted,
                              size: SkyIslandTokens.textCaption,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: SkyIslandTokens.spaceXxs),
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: SkyIslandTokens.iconSizeLg,
                        color: crownAccent.withValues(
                          alpha: SkyIslandTokens.alphaActiveLabel,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        for (var i = 0; i < widget.heroItems.length; i++) ...[
          const SizedBox(height: SkyIslandTokens.clusterVerticalGap),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SkyIslandTokens.heroHorizontalInset,
            ),
            child: _wrapCoFieldSlot(
              id: widget.heroItems[i].id,
              slotT: _stagger(0.04 + i * 0.04, 0.78),
              bloomFrom: Offset(crownDx * 0.5, -SkyIslandTokens.crownRestHeight),
              recoilShift: const Offset(0.0, -shift),
              disableAnimations: disableAnimations,
              child: widget.heroItems[i].child,
            ),
          ),
        ],
        for (var r = 0; r < widget.standardRows.length; r++) ...[
          if (widget.standardRows[r].isNotEmpty) ...[
            const SizedBox(height: SkyIslandTokens.clusterVerticalGap),
            Row(
              children: _buildStandardRowChildren(
                row: widget.standardRows[r],
                rowIndex: r,
                crownDx: crownDx,
                shift: shift,
                disableAnimations: disableAnimations,
              ),
            ),
          ],
        ],
        if (widget.buoys.isNotEmpty) ...[
          const SizedBox(height: SkyIslandTokens.spaceLg),
          _wrapBloom(
            slotT: _stagger(0.28, 1.0),
            fromOffset: Offset(crownDx * 0.25, -SkyIslandTokens.standardHeight),
            disableAnimations: disableAnimations,
            child: AnimatedOpacity(
              duration: disableAnimations
                  ? Duration.zero
                  : SkyIslandTokens.coFieldDuration,
              opacity: buoysReceding ? SkyIslandTokens.alphaTetherRest : 1.0,
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: SkyIslandTokens.spaceMd,
                runSpacing: SkyIslandTokens.spaceXxs,
                children: _interleaveBuoys(palette),
              ),
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildStandardRowChildren({
    required List<SkyConstellationItem> row,
    required int rowIndex,
    required double crownDx,
    required double shift,
    required bool disableAnimations,
  }) {
    final children = <Widget>[];
    final count = row.length;
    for (var c = 0; c < count; c++) {
      if (c > 0) {
        children.add(const SizedBox(width: SkyIslandTokens.islandGutter));
      }
      final horizontalSign = count == 1
          ? 0.0
          : (c == 0 ? -1.0 : (c == count - 1 ? 1.0 : 0.0));
      final start = (0.10 + rowIndex * 0.08 + c * 0.04).clamp(0.0, 0.60);
      final end = (0.84 + rowIndex * 0.06 + c * 0.03).clamp(0.50, 1.0);
      children.add(
        Expanded(
          child: _wrapCoFieldSlot(
            id: row[c].id,
            slotT: _stagger(start, end),
            bloomFrom: Offset(
              -horizontalSign * SkyIslandTokens.spaceXl + crownDx * 0.35,
              -SkyIslandTokens.standardHeight * (rowIndex + 1),
            ),
            recoilShift: Offset(horizontalSign * shift, shift),
            disableAnimations: disableAnimations,
            child: row[c].child,
          ),
        ),
      );
    }
    return children;
  }

  List<Widget> _interleaveBuoys(SkyIslandPalette palette) {
    final result = <Widget>[];
    for (var i = 0; i < widget.buoys.length; i++) {
      if (i > 0) {
        result.add(
          Container(
            width: SkyIslandTokens.buoySeparatorSize,
            height: SkyIslandTokens.buoySeparatorSize,
            decoration: BoxDecoration(
              color: palette.inkMuted.withValues(
                alpha: SkyIslandTokens.alphaDimmedLabel,
              ),
              shape: BoxShape.circle,
            ),
          ),
        );
      }
      result.add(widget.buoys[i]);
    }
    return result;
  }
}
