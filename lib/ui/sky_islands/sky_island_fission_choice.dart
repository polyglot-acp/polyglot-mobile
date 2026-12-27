import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_island_fission_painters.dart';
import 'sky_island_fission_solver.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

export 'sky_island_fission_solver.dart';

const double _kHoverInflatePx = 8.0;
const double _kFissionPerspective = 0.0020;

/// Parametric `N`-Shard Obsidian Crystal Fission selector (ADR 0014 §2.2).
///
/// Supports both **Tap -> Tap** and **Zero-Lift Press -> Fracture -> Glide ->
/// Release** for `N = 2..9+` discrete choices (e.g. `MODEL`). Zero idle
/// tickers; respects `MediaQuery.disableAnimations`.
final class SkyIslandFissionChoice extends StatefulWidget {
  const SkyIslandFissionChoice({
    super.key,
    required this.label,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.accentColor,
    this.onEngagedChanged,
    this.progressiveThreshold = SkyIslandTokens.fissionProgressiveThreshold,
    this.motherHubKey = const ValueKey<String>('sky-fission-mother-hub'),
  });

  final String label;
  final List<String> options;
  final String selected;
  final ValueChanged<String> onSelected;
  final Color? accentColor;
  final ValueChanged<bool>? onEngagedChanged;

  /// When non-null and `options.length > progressiveThreshold`, initially
  /// cleaves into a `2×2` grid (`current + top primary + MORE (+N)`) and
  /// expands the full set on demand.
  final int? progressiveThreshold;

  /// Optional key override for the mother hub gesture target when multiple
  /// [SkyIslandFissionChoice] tiles appear inside the same constellation.
  final Key motherHubKey;

  @override
  State<SkyIslandFissionChoice> createState() => SkyIslandFissionChoiceState();
}

@visibleForTesting
final class SkyIslandFissionChoiceState extends State<SkyIslandFissionChoice>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _fissioned = false;
  bool _reFusing = false;
  bool _showAllOptions = false;
  bool _zeroLiftActive = false;
  bool _cleaveHapticFired = false;
  int _nucleusIndex = 0;
  int? _hoveredIndex;
  SkyFissionLayout? _lastLayout;
  List<SkyFissionSlot> _lastSlots = const <SkyFissionSlot>[];

  @visibleForTesting
  bool get isTickerActiveForTesting => _controller.isAnimating;

  @visibleForTesting
  bool get isExpandedForTesting => _fissioned && !_reFusing;

  bool get _canFission =>
      widget.options.length >= SkyIslandTokens.fissionMinOptions;

  List<SkyFissionSlot> _currentSlots() => SkyFissionGeometrySolver.resolveSlots(
    options: widget.options,
    selected: widget.selected,
    showAll: _showAllOptions,
    progressiveThreshold: widget.progressiveThreshold,
  );

  int _selectedSlotIdx(List<SkyFissionSlot> slots) {
    final idx = slots.indexWhere((s) => s.isSelected);
    return idx >= 0 ? idx : 0;
  }

  @override
  void initState() {
    super.initState();
    _nucleusIndex = 0;
    _controller = AnimationController(
      vsync: this,
      duration: SkyIslandTokens.fissionExpandDuration,
      reverseDuration: SkyIslandTokens.fissionFuseDuration,
      value: 0.0,
    )
      ..addListener(_onTick)
      ..addStatusListener(_onStatus);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onTick)
      ..removeStatusListener(_onStatus)
      ..dispose();
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    if (!_reFusing &&
        !_cleaveHapticFired &&
        _controller.value >= SkyFissionGeometrySolver.cleavageSplitT) {
      _cleaveHapticFired = true;
      unawaited(HapticFeedback.lightImpact());
    }
    setState(() {});
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {
        _reFusing = false;
        _fissioned = false;
        _showAllOptions = false;
        _hoveredIndex = null;
      });
      widget.onEngagedChanged?.call(false);
    }
  }

  void _triggerFission() {
    if (!_canFission || (_fissioned && !_reFusing)) return;
    final slots = _currentSlots();
    _fissioned = true;
    _reFusing = false;
    _showAllOptions = false;
    _cleaveHapticFired = false;
    _nucleusIndex = _selectedSlotIdx(slots);
    widget.onEngagedChanged?.call(true);
    if (!mounted) return;
    unawaited(HapticFeedback.selectionClick());
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
    } else {
      unawaited(_controller.forward());
    }
    setState(() {});
  }

  void _commitShard(int index) {
    final slots = _lastSlots.isNotEmpty ? _lastSlots : _currentSlots();
    if (slots.isEmpty || !_fissioned) return;
    final clamped = index.clamp(0, slots.length - 1);
    final slot = slots[clamped];
    if (slot.isMoreToggle || slot.isLessToggle) {
      unawaited(HapticFeedback.selectionClick());
      setState(() {
        _showAllOptions = slot.isMoreToggle;
        _hoveredIndex = null;
      });
      return;
    }
    _nucleusIndex = clamped;
    _reFusing = true;
    _hoveredIndex = null;
    unawaited(HapticFeedback.mediumImpact());
    widget.onSelected(slot.option);
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 0.0;
      _reFusing = false;
      _fissioned = false;
      _showAllOptions = false;
      widget.onEngagedChanged?.call(false);
      if (!mounted) return;
    } else {
      unawaited(_controller.reverse());
    }
    setState(() {});
  }

  void _onZeroLiftStart(DragStartDetails details) {
    if (!_canFission) return;
    _zeroLiftActive = true;
    _triggerFission();
    if (!mounted) return;
    _updateZeroLiftHover(details.localPosition);
  }

  void _onZeroLiftUpdate(DragUpdateDetails details) {
    if (!_zeroLiftActive) return;
    _updateZeroLiftHover(details.localPosition);
  }

  void _updateZeroLiftHover(Offset localPos) {
    if (!_fissioned) return;
    final layout = _lastLayout;
    if (layout == null) return;
    int? hit;
    for (final shard in layout.shards) {
      if (shard.targetRect.inflate(_kHoverInflatePx).contains(localPos)) {
        hit = shard.index;
        break;
      }
    }
    if (hit != _hoveredIndex && mounted) {
      if (hit != null) unawaited(HapticFeedback.selectionClick());
      setState(() {
        _hoveredIndex = hit;
      });
    }
  }

  void _onZeroLiftEnd() {
    if (!_zeroLiftActive) return;
    _zeroLiftActive = false;
    final picked = _hoveredIndex;
    if (picked != null && _fissioned) {
      _commitShard(picked);
    } else if (mounted) {
      setState(() {});
    }
  }

  void _onZeroLiftCancel() {
    if (!_zeroLiftActive) return;
    _zeroLiftActive = false;
    _hoveredIndex = null;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = widget.accentColor ?? palette.studioAccent;
    final options = widget.options;
    if (options.isEmpty) return const SizedBox.shrink();

    final slots = _currentSlots();
    _lastSlots = slots;
    final t = _controller.value.clamp(0.0, 1.0);
    final selectedIdx = _selectedSlotIdx(slots);
    const splitT = SkyFissionGeometrySolver.cleavageSplitT;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : SkyFissionGeometrySolver.motherMaxWidth;
        final layout = SkyFissionGeometrySolver.solveLayout(
          count: slots.length,
          availableWidth: availableW,
        );
        _lastLayout = layout;

        final expandT = _reFusing
            ? Curves.easeInOutCubic.transform(t)
            : Curves.easeOutCubic.transform(
                ((t - splitT * 0.5) / (1.0 - splitT * 0.5)).clamp(0.0, 1.0),
              );
        final height = lerpDouble(
          SkyIslandTokens.heroCollapsedHeight,
          layout.expandedHeight,
          expandT,
        )!;

        final poses = List<SkyFissionShardPose>.generate(
          math.min(slots.length, layout.shards.length),
          (i) => SkyFissionGeometrySolver.evaluateShard(
            spec: layout.shards[i],
            layout: layout,
            t: t,
            reFusing: _reFusing,
            nucleusIndex: _nucleusIndex.clamp(0, layout.shards.length - 1),
            hoveredIndex: _hoveredIndex,
            selectedIndex: selectedIdx,
          ),
          growable: false,
        );

        final drawOrder = List<int>.generate(poses.length, (i) => i);
        drawOrder.sort((a, b) {
          final wa =
              (poses[a].isNucleus ? 3 : 0) +
              (_hoveredIndex == a ? 2 : 0) +
              (selectedIdx == a ? 1 : 0);
          final wb =
              (poses[b].isNucleus ? 3 : 0) +
              (_hoveredIndex == b ? 2 : 0) +
              (selectedIdx == b ? 1 : 0);
          return wa.compareTo(wb);
        });

        final showMother = (!_reFusing && t < 0.34) || (_reFusing && t < 0.08);
        final showShards =
            (!_reFusing && t >= splitT * 0.85) || (_reFusing && t > 0.02);

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerCancel: (_) => _onZeroLiftCancel(),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_canFission && (!_fissioned || _zeroLiftActive))
                ? _onZeroLiftStart
                : null,
            onPanUpdate: _zeroLiftActive ? _onZeroLiftUpdate : null,
            onPanEnd: _zeroLiftActive ? (_) => _onZeroLiftEnd() : null,
            onPanCancel: _zeroLiftActive ? _onZeroLiftCancel : null,
            child: SizedBox(
              height: height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (t > 0.02)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: SkyFissionFieldPainter(
                            layout: layout,
                            poses: poses,
                            t: t,
                            reFusing: _reFusing,
                            nucleusIndex: _nucleusIndex,
                            accent: accent,
                          ),
                        ),
                      ),
                    ),
                  if (showShards)
                    for (final idx in drawOrder)
                      _buildShard(
                        spec: layout.shards[idx],
                        pose: poses[idx],
                        slot: slots[idx],
                        isHovered: idx == _hoveredIndex,
                        palette: palette,
                        accent: accent,
                      ),
                  if (showMother)
                    _buildMotherIsland(
                      layout: layout,
                      t: t,
                      palette: palette,
                      accent: accent,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildMotherIsland({
    required SkyFissionLayout layout,
    required double t,
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    const splitT = SkyFissionGeometrySolver.cleavageSplitT;
    final seamProgress = _reFusing ? 0.0 : (t / splitT).clamp(0.0, 1.0);
    final motherAlpha = _reFusing
        ? (1.0 - t / 0.08).clamp(0.0, 1.0)
        : (t <= splitT
              ? 1.0
              : (1.0 - (t - splitT) / 0.12).clamp(0.0, 1.0));
    final tensionScale = 1.0 + math.sin(seamProgress * math.pi * 0.5) * 0.028;

    return Positioned.fromRect(
      rect: layout.motherRect,
      child: Opacity(
        opacity: motherAlpha,
        child: IgnorePointer(
          ignoring: _fissioned && !_reFusing,
          child: Transform.scale(
            scale: tensionScale,
            child: Semantics(
              button: true,
              label: '${widget.label}: ${widget.selected}',
              hint:
                  'Tap or drag to choose from ${widget.options.length} options',
              child: GestureDetector(
                key: widget.motherHubKey,
                behavior: HitTestBehavior.opaque,
                onTap: _canFission ? _triggerFission : null,
                child: SkyIslandSurface(
                  sizeClass: SkyIslandSizeClass.hero,
                  accentColor: accent,
                  altitude: seamProgress > 0.01
                      ? SkyIslandAltitude.ephemeralFocus
                      : SkyIslandAltitude.anchoredChrome,
                  rimStrength: lerpDouble(
                    SkyIslandTokens.rimStrengthResting,
                    SkyIslandTokens.rimStrengthArmed,
                    seamProgress,
                  )!,
                  rimWidth: lerpDouble(
                    SkyIslandTokens.rimWidthDefault,
                    SkyIslandTokens.rimWidthArmed,
                    seamProgress,
                  )!,
                  skylightTint: SkyIslandTokens.skylightTintHero,
                  glowStrength:
                      seamProgress * SkyIslandTokens.glowStrengthActive,
                  opacity: SkyIslandTokens.surfaceOpacityHero,
                  padding: SkyIslandTokens.heroPadding,
                  foregroundPainter: seamProgress > 0.01
                      ? SkyCrystalCleavagePainter(
                          motherRect: layout.motherRect,
                          seams: layout.seams,
                          progress: seamProgress,
                          accent: accent,
                          highlight: palette.crestHighlight,
                        )
                      : null,
                  child: Row(
                    children: [
                      Container(
                        width: SkyIslandTokens.statusDotMd,
                        height: SkyIslandTokens.statusDotMd,
                        decoration: BoxDecoration(
                          color: accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: SkyIslandTokens.spaceSm),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${widget.label} · ${widget.options.length}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SkyIslandTokens.monoStyle(
                                palette.inkMuted,
                                size: SkyIslandTokens.textMicro,
                                weight: FontWeight.w600,
                                letterSpacing:
                                    SkyIslandTokens.letterSpacingKicker,
                              ),
                            ),
                            Text(
                              widget.selected,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SkyIslandTokens.monoStyle(
                                palette.inkPrimary,
                                size: SkyIslandTokens.textBody,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.grain_rounded,
                        size: SkyIslandTokens.iconSizeMd,
                        color: accent.withValues(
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
      ),
    );
  }

  Widget _buildShard({
    required SkyFissionShardSpec spec,
    required SkyFissionShardPose pose,
    required SkyFissionSlot slot,
    required bool isHovered,
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    final isToggle = slot.isMoreToggle || slot.isLessToggle;
    final highlighted =
        isHovered || pose.isNucleus || slot.isSelected;
    final shardAccent = isToggle ? palette.settingsAccent : accent;
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, _kFissionPerspective)
      ..rotateX(pose.tiltX)
      ..rotateY(pose.tiltY)
      ..rotateZ(pose.bankZ)
      ..scaleByDouble(pose.scaleX, pose.scaleY, 1.0, 1.0);

    const innerR = SkyIslandTokens.radiusShardCleaved;
    const outerR = SkyIslandTokens.radiusShardOuter;
    final radius = BorderRadius.only(
      topLeft: Radius.circular(
        spec.cleavedLeft || spec.cleavedTop ? innerR : outerR,
      ),
      topRight: Radius.circular(
        spec.cleavedRight || spec.cleavedTop ? innerR : outerR,
      ),
      bottomLeft: Radius.circular(
        spec.cleavedLeft || spec.cleavedBottom ? innerR : outerR,
      ),
      bottomRight: Radius.circular(
        spec.cleavedRight || spec.cleavedBottom ? innerR : outerR,
      ),
    );
    final kicker = slot.displayKicker;
    final titleColor = highlighted
        ? shardAccent
        : (isToggle ? shardAccent : palette.inkPrimary);

    final innerW = math.max(
      SkyIslandTokens.iconSizeSm * 2.0,
      pose.rect.width - SkyIslandTokens.spaceSm * 2.0,
    );

    return Positioned.fromRect(
      rect: pose.rect,
      child: Opacity(
        opacity: pose.opacity,
        child: Transform(
          alignment: Alignment.center,
          transform: matrix,
          child: Semantics(
            button: true,
            selected: slot.isSelected,
            label: slot.semanticLabel,
            child: GestureDetector(
              key: ValueKey<String>(slot.shardKey),
              behavior: HitTestBehavior.opaque,
              onTap: _reFusing ? null : () => _commitShard(spec.index),
              child: SkyIslandSurface(
                baseColor: highlighted
                    ? (Color.lerp(
                          palette.surfaceBase,
                          shardAccent,
                          isHovered || pose.isNucleus ? 0.22 : 0.14,
                        ) ??
                        palette.surfaceBase)
                    : palette.surfaceBase,
                accentColor: highlighted || isToggle
                    ? shardAccent
                    : palette.hairline,
                altitude: isHovered || pose.isNucleus
                    ? SkyIslandAltitude.ephemeralFocus
                    : SkyIslandAltitude.anchoredChrome,
                borderRadius: radius,
                rimStrength: highlighted
                    ? (isHovered || pose.isNucleus
                          ? SkyIslandTokens.rimStrengthArmed
                          : SkyIslandTokens.rimStrengthActive)
                    : (isToggle
                          ? SkyIslandTokens.rimStrengthResting
                          : SkyIslandTokens.rimStrengthSubtle),
                rimWidth: highlighted
                    ? SkyIslandTokens.rimWidthActive
                    : SkyIslandTokens.rimWidthSubtle,
                skylightTint: highlighted
                    ? SkyIslandTokens.skylightTintHero
                    : SkyIslandTokens.skylightTintSubtle,
                glowStrength: isHovered || pose.isNucleus
                    ? SkyIslandTokens.glowStrengthActive
                    : SkyIslandTokens.glowStrengthOff,
                opacity: SkyIslandTokens.surfaceOpacityHero,
                padding: const EdgeInsets.symmetric(
                  horizontal: SkyIslandTokens.spaceSm,
                  vertical: SkyIslandTokens.spaceXxs,
                ),
                foregroundPainter: pose.cleaveGlow > 0.02
                    ? SkyCleavedEdgeGlowPainter(
                        spec: spec,
                        glow: pose.cleaveGlow,
                        accent: shardAccent,
                        highlight: palette.crestHighlight,
                      )
                    : null,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: kicker != null
                      ? Alignment.centerLeft
                      : Alignment.center,
                  child: SizedBox(
                    width: innerW,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: kicker != null
                          ? CrossAxisAlignment.start
                          : CrossAxisAlignment.center,
                      children: [
                        if (kicker != null)
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  kicker,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SkyIslandTokens.monoStyle(
                                    highlighted
                                        ? shardAccent
                                        : palette.inkMuted,
                                    size: SkyIslandTokens.textMicro,
                                    weight: FontWeight.w600,
                                    letterSpacing:
                                        SkyIslandTokens.letterSpacingKicker,
                                  ),
                                ),
                              ),
                              if (highlighted)
                                Container(
                                  width: SkyIslandTokens.statusDotSm,
                                  height: SkyIslandTokens.statusDotSm,
                                  decoration: BoxDecoration(
                                    color: shardAccent,
                                    shape: BoxShape.circle,
                                  ),
                                )
                              else if (isToggle)
                                Icon(
                                  slot.isMoreToggle
                                      ? Icons.unfold_more_rounded
                                      : Icons.unfold_less_rounded,
                                  size: SkyIslandTokens.iconSizeSm,
                                  color: shardAccent,
                                ),
                            ],
                          ),
                        Row(
                          mainAxisSize: kicker != null
                              ? MainAxisSize.max
                              : MainAxisSize.min,
                          mainAxisAlignment: kicker != null
                              ? MainAxisAlignment.start
                              : MainAxisAlignment.center,
                          children: [
                            if (kicker == null && highlighted) ...[
                              Container(
                                width: SkyIslandTokens.statusDotSm,
                                height: SkyIslandTokens.statusDotSm,
                                decoration: BoxDecoration(
                                  color: shardAccent,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: SkyIslandTokens.spaceXxs),
                            ],
                            Flexible(
                              child: Text(
                                slot.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SkyIslandTokens.monoStyle(
                                  titleColor,
                                  size: SkyIslandTokens.textLabel,
                                  weight: highlighted || isToggle
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
