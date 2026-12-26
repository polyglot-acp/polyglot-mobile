import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/composer_attachments.dart';
import '../widgets/liquid_spring_physics.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

/// Descriptor for one shard in the 3-shard open-sky attachment constellation.
@immutable
final class AttachShardSpec {
  const AttachShardSpec({
    required this.source,
    required this.label,
    required this.icon,
    required this.keyName,
  });

  final PdaAttachmentSource source;
  final String label;
  final IconData icon;
  final String keyName;
}

const List<AttachShardSpec> kSoloComposerAttachShards = <AttachShardSpec>[
  AttachShardSpec(
    source: PdaAttachmentSource.photos,
    label: 'PHOTOS',
    icon: Icons.photo_library_outlined,
    keyName: 'attach-shard-photos',
  ),
  AttachShardSpec(
    source: PdaAttachmentSource.camera,
    label: 'CAMERA',
    icon: Icons.photo_camera_outlined,
    keyName: 'attach-shard-camera',
  ),
  AttachShardSpec(
    source: PdaAttachmentSource.files,
    label: 'FILES',
    icon: Icons.insert_drive_file_outlined,
    keyName: 'attach-shard-files',
  ),
];

/// Compact 3-shard open-sky attachment micro-constellation (`PHOTOS` · `CAMERA`
/// · `FILES`) blooming directly above the Solo Composer on left-swipe.
///
/// Supports both single-tap selection and zero-lift glide-release targeting
/// via [shardKeys] + [hoveredIndexListenable].
final class SkyIslandAttachConstellation extends StatelessWidget {
  const SkyIslandAttachConstellation({
    super.key,
    required this.shardKeys,
    required this.hoveredIndexListenable,
    required this.accentColor,
    required this.onSelect,
  });

  final List<GlobalKey> shardKeys;
  final ValueListenable<int?> hoveredIndexListenable;
  final Color accentColor;
  final ValueChanged<PdaAttachmentSource> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    return Padding(
      key: const ValueKey<String>('attach-micro-constellation'),
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.composerHorizontalMargin,
        0.0,
        SkyIslandTokens.composerHorizontalMargin,
        SkyIslandTokens.spaceSm,
      ),
      child: ValueListenableBuilder<int?>(
        valueListenable: hoveredIndexListenable,
        builder: (context, hoveredIndex, _) {
          return Row(
            children: [
              for (var i = 0; i < kSoloComposerAttachShards.length; i++) ...[
                if (i > 0) const SizedBox(width: SkyIslandTokens.spaceSm),
                Expanded(
                  child: _AttachConstellationShard(
                    key: ValueKey<String>(kSoloComposerAttachShards[i].keyName),
                    measureKey: shardKeys[i],
                    spec: kSoloComposerAttachShards[i],
                    palette: palette,
                    accentColor: accentColor,
                    hovered: hoveredIndex == i,
                    disableAnimations: disableAnimations,
                    onTap: () {
                      unawaited(HapticFeedback.selectionClick());
                      onSelect(kSoloComposerAttachShards[i].source);
                    },
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

final class _AttachConstellationShard extends StatelessWidget {
  const _AttachConstellationShard({
    super.key,
    required this.measureKey,
    required this.spec,
    required this.palette,
    required this.accentColor,
    required this.hovered,
    required this.disableAnimations,
    required this.onTap,
  });

  final GlobalKey measureKey;
  final AttachShardSpec spec;
  final SkyIslandPalette palette;
  final Color accentColor;
  final bool hovered;
  final bool disableAnimations;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = hovered ? accentColor : palette.inkPrimary;
    return Semantics(
      button: true,
      selected: hovered,
      label: 'Attach ${spec.label.toLowerCase()}',
      child: GestureDetector(
        key: measureKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedScale(
          scale: hovered ? 1.04 : 1.0,
          duration: disableAnimations
              ? Duration.zero
              : SkyIslandTokens.composerOverlayFadeDuration,
          curve: Curves.easeOutCubic,
          child: SkyIslandSurface(
            height: SkyIslandTokens.composerAttachShardHeight,
            altitude: hovered
                ? SkyIslandAltitude.orbital
                : SkyIslandAltitude.ephemeralFocus,
            radius: SkyIslandTokens.composerAttachShardRadius,
            accentColor: accentColor,
            rimStrength: hovered
                ? SkyIslandTokens.rimStrengthArmed
                : SkyIslandTokens.rimStrengthHero,
            rimWidth: hovered
                ? SkyIslandTokens.rimWidthActive
                : SkyIslandTokens.rimWidthDefault,
            skylightTint: hovered
                ? SkyIslandTokens.skylightTintActive
                : SkyIslandTokens.skylightTintDefault,
            glowStrength: hovered
                ? SkyIslandTokens.glowStrengthActive
                : SkyIslandTokens.glowStrengthOff,
            opacity: SkyIslandTokens.translucentChromeOpacity(
              palette.brightness,
              active: true,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: SkyIslandTokens.spaceSm,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  spec.icon,
                  size: SkyIslandTokens.iconSizeMd,
                  color: hovered ? accentColor : palette.inkSecondary,
                ),
                const SizedBox(width: SkyIslandTokens.spaceXs),
                Flexible(
                  child: Text(
                    spec.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(
                      fg,
                      size: SkyIslandTokens.textCaption,
                      weight: FontWeight.w600,
                      letterSpacing: SkyIslandTokens.letterSpacingKicker,
                    ),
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

/// Ephemeral translucent Stop Pebble (`■` with crimson/amber rim) that springs
/// out inline beside the lone composer island ONLY while `isRunning`.
///
/// Animates smoothly from `0dp` to `8dp gap + 44dp hit target` with zero layout
/// jump, retracting cleanly back to zero hit-area & zero tickers when idle.
final class SkyIslandStopPebble extends StatefulWidget {
  const SkyIslandStopPebble({
    super.key,
    required this.visible,
    required this.onStop,
  });

  final bool visible;
  final VoidCallback onStop;

  @override
  State<SkyIslandStopPebble> createState() => _SkyIslandStopPebbleState();
}

final class _SkyIslandStopPebbleState extends State<SkyIslandStopPebble>
    with SingleTickerProviderStateMixin {
  late final AnimationController _springController;

  @override
  void initState() {
    super.initState();
    _springController = AnimationController.unbounded(
      vsync: this,
      value: widget.visible ? 1.0 : 0.0,
    );
  }

  void _animateTo(double target) {
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _springController.stop();
      _springController.value = target;
      return;
    }
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: _springController.value.clamp(0.0, 1.0),
      end: target,
      velocity: target > 0.5 ? 2.4 : -1.8,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _springController.animateWith(sim).whenComplete(() {
        if (!mounted) return;
        if (!widget.visible && _springController.value < 0.02) {
          _springController.value = 0.0;
          setState(() {});
        }
      }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _springController.stop();
      _springController.value = widget.visible ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant SkyIslandStopPebble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _animateTo(widget.visible ? 1.0 : 0.0);
    }
  }

  @override
  void dispose() {
    _springController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final crimsonAmber = Color.lerp(
      palette.dangerAccent,
      palette.roomAccent,
      0.24,
    )!;

    return AnimatedBuilder(
      animation: _springController,
      builder: (context, child) {
        final t = _springController.value.clamp(0.0, 1.15);
        if (!widget.visible && t <= 0.01) {
          return const SizedBox.shrink();
        }
        final widthFactor = t.clamp(0.0, 1.0);
        return Align(
          alignment: AlignmentDirectional.centerEnd,
          widthFactor: widthFactor,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
              start: SkyIslandTokens.spaceSm,
            ),
            child: SizedBox(
              height: SkyIslandTokens.composerMinHeight,
              child: Center(
                child: Opacity(
                  opacity: widthFactor,
                  child: Transform.scale(
                    scale: t.clamp(0.01, 1.12),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: Semantics(
        button: true,
        label: 'Stop turn',
        child: Tooltip(
          message: 'Stop turn',
          child: GestureDetector(
            key: const ValueKey<String>('solo-composer-stop-pebble'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              unawaited(HapticFeedback.mediumImpact());
              widget.onStop();
            },
            child: SizedBox(
              width: SkyIslandTokens.composerStopPebbleHitTarget,
              height: SkyIslandTokens.composerStopPebbleHitTarget,
              child: Center(
                child: SkyIslandSurface(
                  width: SkyIslandTokens.composerStopPebbleSize,
                  height: SkyIslandTokens.composerStopPebbleSize,
                  altitude: SkyIslandAltitude.ephemeralFocus,
                  radius: SkyIslandTokens.composerStopPebbleRadius,
                  accentColor: crimsonAmber,
                  rimStrength: SkyIslandTokens.rimStrengthActive,
                  rimWidth: SkyIslandTokens.rimWidthActive,
                  skylightTint: SkyIslandTokens.skylightTintActive,
                  glowStrength: SkyIslandTokens.glowStrengthSubtle,
                  opacity: SkyIslandTokens.translucentChromeOpacity(
                    palette.brightness,
                    active: true,
                  ),
                  showUndersideLip: false,
                  child: Center(
                    child: Icon(
                      Icons.stop_rounded,
                      size: SkyIslandTokens.iconSizeLg,
                      color: crimsonAmber,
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

/// Lightweight layout observer reporting the floating composer's rendered height
/// back to `ChatScreen` so timeline bottom scroll padding stays exact.
final class SkyIslandSoloComposerDockHeightReporter
    extends SingleChildRenderObjectWidget {
  const SkyIslandSoloComposerDockHeightReporter({
    super.key,
    required this.onHeightChanged,
    required super.child,
  });

  final ValueChanged<double>? onHeightChanged;

  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _RenderSoloComposerDockHeightReporter(onHeightChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderProxyBox renderObject,
  ) {
    (renderObject as _RenderSoloComposerDockHeightReporter).onHeightChanged =
        onHeightChanged;
  }
}

final class _RenderSoloComposerDockHeightReporter extends RenderProxyBox {
  _RenderSoloComposerDockHeightReporter(this.onHeightChanged);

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
