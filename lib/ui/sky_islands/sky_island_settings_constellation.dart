import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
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
/// Event-driven **Co-Field Recoil & Focus Hide**: engaging a tile gently
/// recoils siblings (`3.5dp`, `scale 0.965`, `opacity 0.62`), while an
/// expanded Hero fission hub ([engagedItemId] non-null) fades sibling islands
/// and open-sky buoys cleanly to `opacity: 0.0` (pointer-ignored) with zero
/// idle tickers.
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
    this.bloomAnimation,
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

  /// Optional live bloom animation driven via [AnimatedBuilder] so 120Hz bloom
  /// transforms composite cached slot layers without rebuilding children.
  final Animation<double>? bloomAnimation;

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

  double _staggerFor(double rawBloom, double start, double end) {
    final t = rawBloom.clamp(0.0, 1.0);
    if (t >= 1.0) return 1.0;
    final span = (end - start).clamp(0.01, 1.0);
    return Curves.easeOutCubic.transform(((t - start) / span).clamp(0.0, 1.0));
  }

  Widget _wrapBloomSlot({
    required double start,
    required double end,
    required Offset Function(double crownDx) fromOffsetBuilder,
    required double targetOpacity,
    required bool disableAnimations,
    required Widget child,
    bool wrapInRepaintBoundary = true,
  }) {
    final slotChild = wrapInRepaintBoundary
        ? RepaintBoundary(child: child)
        : child;
    final anim = widget.bloomAnimation;
    final animDuration = disableAnimations
        ? Duration.zero
        : SkyIslandTokens.coFieldDuration;

    Widget buildAnimated(double rawBloom, Widget inner) {
      final slotT = disableAnimations
          ? 1.0
          : _staggerFor(rawBloom, start, end);
      final bloomT = disableAnimations ? 1.0 : rawBloom.clamp(0.0, 1.0);
      final crownDx = lerpDouble(widget.originOffset.dx, 0.0, bloomT)!;
      final isBlooming = slotT < 0.999;
      final bloomOpacity = isBlooming ? (slotT * 1.35).clamp(0.0, 1.0) : 1.0;
      final combinedOpacity = (bloomOpacity * targetOpacity).clamp(0.0, 1.0);

      final Matrix4 matrix;
      if (isBlooming) {
        final fromOffset = fromOffsetBuilder(crownDx);
        final dx = lerpDouble(fromOffset.dx, 0.0, slotT)!;
        final dy = lerpDouble(fromOffset.dy, 0.0, slotT)!;
        final scale = lerpDouble(0.72, 1.0, slotT)!;
        final tiltX = lerpDouble(-_kBloomTiltRad, 0.0, slotT)!;
        matrix = Matrix4.identity()
          ..setEntry(3, 2, _kBloomPerspective)
          ..translateByDouble(dx, dy, 0.0, 1.0)
          ..rotateX(tiltX)
          ..scaleByDouble(scale, scale, 1.0, 1.0);
      } else {
        matrix = Matrix4.identity();
      }

      // Keep one invariant widget topology across bloom and settled states so
      // stateful slots (e.g. SkyIslandFissionChoice) and RepaintBoundary caches
      // never unmount when slotT crosses 0.999, while keeping a single opacity
      // layer during bloom (zero nested saveLayer storm).
      return AnimatedOpacity(
        duration: isBlooming ? Duration.zero : animDuration,
        curve: Curves.easeOutCubic,
        opacity: combinedOpacity,
        child: Transform(
          alignment: Alignment.topCenter,
          transform: matrix,
          child: inner,
        ),
      );
    }

    if (anim == null || disableAnimations) {
      return buildAnimated(widget.bloomProgress, slotChild);
    }
    return AnimatedBuilder(
      animation: anim,
      child: slotChild,
      builder: (context, c) => buildAnimated(anim.value, c!),
    );
  }

  Widget _wrapCoFieldSlot({
    required String id,
    required double start,
    required double end,
    required Offset Function(double crownDx) fromOffsetBuilder,
    required Offset recoilShift,
    required bool disableAnimations,
    required Widget child,
  }) {
    final focusHidden =
        widget.engagedItemId != null && widget.engagedItemId != id;
    final activeId = _activeId;
    final isReceding = !focusHidden && activeId != null && activeId != id;
    final recoilTarget = (focusHidden || isReceding) ? 1.0 : 0.0;
    final opacity = focusHidden
        ? 0.0
        : (isReceding ? SkyIslandTokens.alphaRecededIsland : 1.0);
    final animDuration = disableAnimations
        ? Duration.zero
        : SkyIslandTokens.coFieldDuration;

    return IgnorePointer(
      ignoring: focusHidden,
      child: _wrapBloomSlot(
        start: start,
        end: end,
        fromOffsetBuilder: fromOffsetBuilder,
        targetOpacity: opacity,
        disableAnimations: disableAnimations,
        wrapInRepaintBoundary: false,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => _setPointerItem(id),
          onPointerUp: (_) => _clearPointerItem(id),
          onPointerCancel: (_) => _clearPointerItem(id),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: recoilTarget, end: recoilTarget),
            duration: animDuration,
            curve: Curves.easeOutCubic,
            // Place RepaintBoundary strictly inside the recoil Transform so
            // sibling islands remain GPU-cached textures across both bloom and
            // co-field recoil frames.
            child: RepaintBoundary(child: child),
            builder: (context, t, cachedChild) {
              final dx = recoilShift.dx * t;
              final dy = recoilShift.dy * t;
              final scale = lerpDouble(
                1.0,
                SkyIslandTokens.coFieldRecedeScale,
                t,
              )!;
              return Transform(
                alignment: Alignment.center,
                transform: Matrix4.identity()
                  ..translateByDouble(dx, dy, 0.0, 1.0)
                  ..scaleByDouble(scale, scale, 1.0, 1.0),
                child: cachedChild,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildCrown(
    SkyIslandPalette palette,
    Color crownAccent,
    bool disableAnimations,
  ) {
    final crownInner = Semantics(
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
          width: SkyIslandTokens.crownExpandedWidth,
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
    );

    final cachedCrown = RepaintBoundary(child: crownInner);
    Widget transformCrown(double rawBloom, Widget child) {
      final t = disableAnimations ? 1.0 : rawBloom.clamp(0.0, 1.0);
      final Matrix4 matrix;
      if (t >= 0.999) {
        matrix = Matrix4.identity();
      } else {
        final crownDx = lerpDouble(widget.originOffset.dx, 0.0, t)!;
        final crownDy = lerpDouble(widget.originOffset.dy, 0.0, t)!;
        final scaleX = lerpDouble(
          SkyIslandTokens.crownRestWidth / SkyIslandTokens.crownExpandedWidth,
          1.0,
          t,
        )!;
        matrix = Matrix4.identity()
          ..translateByDouble(crownDx, crownDy, 0.0, 1.0)
          ..scaleByDouble(scaleX, 1.0, 1.0, 1.0);
      }
      return Transform(
        alignment: Alignment.center,
        transform: matrix,
        child: child,
      );
    }

    final anim = widget.bloomAnimation;
    if (anim == null || disableAnimations) {
      return Center(child: transformCrown(widget.bloomProgress, cachedCrown));
    }
    return Center(
      child: AnimatedBuilder(
        animation: anim,
        child: cachedCrown,
        builder: (context, c) => transformCrown(anim.value, c!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final crownAccent = widget.crownAccent ?? palette.settingsAccent;
    const shift = SkyIslandTokens.coFieldRecoilShiftPx;
    final focusHidden = widget.engagedItemId != null;
    final buoysReceding = !focusHidden && _activeId != null;
    final buoysTargetOpacity = focusHidden
        ? 0.0
        : (buoysReceding ? SkyIslandTokens.alphaTetherRest : 1.0);
    final buoyBackingAlpha = palette.isDark
        ? SkyIslandTokens.buoyBackingAlphaDark
        : SkyIslandTokens.buoyBackingAlphaLight;

    return Column(
      key: const ValueKey<String>('sky-settings-constellation'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildCrown(palette, crownAccent, disableAnimations),
        for (var i = 0; i < widget.heroItems.length; i++) ...[
          const SizedBox(height: SkyIslandTokens.clusterVerticalGap),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: SkyIslandTokens.heroHorizontalInset,
            ),
            child: _wrapCoFieldSlot(
              id: widget.heroItems[i].id,
              start: 0.04 + i * 0.04,
              end: 0.78,
              fromOffsetBuilder: (crownDx) =>
                  Offset(crownDx * 0.5, -SkyIslandTokens.crownRestHeight),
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
                shift: shift,
                disableAnimations: disableAnimations,
              ),
            ),
          ],
        ],
        if (widget.buoys.isNotEmpty) ...[
          const SizedBox(height: SkyIslandTokens.spaceLg),
          IgnorePointer(
            ignoring: focusHidden,
            child: _wrapBloomSlot(
              start: 0.28,
              end: 1.0,
              fromOffsetBuilder: (crownDx) =>
                  Offset(crownDx * 0.25, -SkyIslandTokens.standardHeight),
              targetOpacity: buoysTargetOpacity,
              disableAnimations: disableAnimations,
              child: Center(
                child: DecoratedBox(
                  key: const ValueKey<String>('sky-constellation-buoy-backing'),
                  decoration: BoxDecoration(
                    color: palette.surfaceBase.withValues(
                      alpha: buoyBackingAlpha,
                    ),
                    borderRadius: BorderRadius.circular(
                      SkyIslandTokens.radiusHero,
                    ),
                    border: Border.all(
                      color: palette.hairline,
                      width: SkyIslandTokens.strokeHairline,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SkyIslandTokens.spaceSm,
                      vertical: SkyIslandTokens.spaceXxs,
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: SkyIslandTokens.spaceSm,
                      runSpacing: SkyIslandTokens.spaceXxs,
                      children: _interleaveBuoys(palette),
                    ),
                  ),
                ),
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
            start: start,
            end: end,
            fromOffsetBuilder: (crownDx) => Offset(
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

/// Shared Altitude-2 full-screen scrim and buoyant spring bloom shell for
/// [SkyIslandSettingsConstellation] overlays (shared across Home and Chat).
final class SkyIslandSettingsConstellationShell extends StatefulWidget {
  const SkyIslandSettingsConstellationShell({
    super.key,
    required this.crownTitle,
    required this.onCollapse,
    this.overlayKey,
    this.scrimKey,
    this.crownBadge,
    this.crownAccent,
    this.heroItems = const <SkyConstellationItem>[],
    this.standardRows = const <List<SkyConstellationItem>>[],
    this.buoys = const <Widget>[],
    this.engagedItemId,
    this.originOffset = Offset.zero,
  });

  final Key? overlayKey;
  final Key? scrimKey;
  final String crownTitle;
  final String? crownBadge;
  final Color? crownAccent;
  final VoidCallback onCollapse;
  final List<SkyConstellationItem> heroItems;
  final List<List<SkyConstellationItem>> standardRows;
  final List<Widget> buoys;
  final String? engagedItemId;
  final Offset originOffset;

  @override
  State<SkyIslandSettingsConstellationShell> createState() =>
      _SkyIslandSettingsConstellationShellState();
}

final class _SkyIslandSettingsConstellationShellState
    extends State<SkyIslandSettingsConstellationShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bloomController;
  bool _bloomStarted = false;

  @override
  void initState() {
    super.initState();
    _bloomController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bloomStarted) return;
    _bloomStarted = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _bloomController.value = 1.0;
    } else {
      final sim = LiquidSpringPhysics.createReboundSimulation(
        start: 0.0,
        end: 1.0,
        velocity: 0.4,
        spring: SkyIslandTokens.springBuoyantSettle,
        tolerance: SkyIslandTokens.unitTolerance,
      );
      unawaited(_bloomController.animateWith(sim));
    }
  }

  @override
  void dispose() {
    _bloomController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final scrimBaseColor = palette.isDark
        ? palette.shadowColor
        : palette.surfaceRecessed;
    final scrimMaxAlpha = palette.isDark
        ? SkyIslandTokens.settingsScrimAlphaDark
        : SkyIslandTokens.settingsScrimAlphaLight;

    return Positioned.fill(
      child: Stack(
        key: widget.overlayKey,
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: widget.scrimKey,
              behavior: HitTestBehavior.opaque,
              onTap: widget.onCollapse,
              child: AnimatedBuilder(
                animation: _bloomController,
                builder: (context, _) {
                  final bloom = disableAnimations
                      ? 1.0
                      : _bloomController.value.clamp(0.0, 1.0);
                  final scrimAlpha =
                      scrimMaxAlpha * Curves.easeOutCubic.transform(bloom);
                  return ColoredBox(
                    color: scrimBaseColor.withValues(alpha: scrimAlpha),
                  );
                },
              ),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                SkyIslandTokens.androidEdgeExclusionMargin + 4.0,
                topInset + 10.0,
                SkyIslandTokens.androidEdgeExclusionMargin + 4.0,
                bottomInset + 28.0,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420.0),
                child: SingleChildScrollView(
                  child: SkyIslandSettingsConstellation(
                    crownTitle: widget.crownTitle,
                    crownBadge: widget.crownBadge,
                    crownAccent: widget.crownAccent ?? palette.settingsAccent,
                    onCollapse: widget.onCollapse,
                    heroItems: widget.heroItems,
                    standardRows: widget.standardRows,
                    buoys: widget.buoys,
                    engagedItemId: widget.engagedItemId,
                    bloomAnimation: _bloomController,
                    originOffset: widget.originOffset,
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
