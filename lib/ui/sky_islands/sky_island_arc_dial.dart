import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import '../widgets/liquid_spring_physics.dart';
import 'sky_island_arc_dial_overlay.dart';
import 'sky_island_arc_dial_solver.dart';
import 'sky_island_surface.dart';
import 'sky_island_tokens.dart';

export 'sky_island_arc_dial_solver.dart';

const double _kArcEngageDragThreshold = 6.0;
const double _kArcVectorLockThreshold = 16.0;
const double _kArcPerspective = 0.0018;

/// Top Adaptive Vector Arc Mode Island (ADR 0014 Section 2.1).
///
/// - Tap opens/toggles `SETTINGS` via [onOpenSettings].
/// - Dragging in any natural thumb vector glides along a 2-stage arc:
///   Stage 1 (`ROOM <-> STUDIO`) commits cleanly; Stage 2 (`-> SETTINGS`)
///   requires pushing past `1.85x` resistance below the ballistic flick cap.
/// - Zero idle tickers; respects `MediaQuery.disableAnimations`, Android `24dp`
///   edge exclusion, and full `Semantics` custom actions.
final class SkyIslandTopArcDial extends StatefulWidget {
  const SkyIslandTopArcDial({
    super.key,
    required this.isStudioMode,
    required this.title,
    required this.onModeChanged,
    required this.onOpenSettings,
    this.isSettingsOpen = false,
    this.hasTrailingStatus = false,
    this.badgeText,
    this.settingsPreviewSummary,
    this.onPreviewChanged,
    this.leadingAccessory,
    this.trailingAccessory,
  });

  final bool isStudioMode;
  final bool isSettingsOpen;
  final bool hasTrailingStatus;
  final String title;
  final ValueChanged<SkyIslandMode> onModeChanged;
  final ValueChanged<Offset> onOpenSettings;
  final String? badgeText;
  final String? settingsPreviewSummary;
  final ValueChanged<SkyArcLivePreview>? onPreviewChanged;
  final Widget? leadingAccessory;
  final Widget? trailingAccessory;

  @override
  State<SkyIslandTopArcDial> createState() => SkyIslandTopArcDialState();
}

@visibleForTesting
final class SkyIslandTopArcDialState extends State<SkyIslandTopArcDial>
    with SingleTickerProviderStateMixin {
  final GlobalKey _crownSurfaceKey = GlobalKey();
  late final AnimationController _unfoldController;

  int? _activePointerId;
  Offset _downGlobalPos = Offset.zero;
  Offset _prevMoveGlobalPos = Offset.zero;
  Duration _prevMoveTimeStamp = Duration.zero;
  double _smoothedSpeedPxPerSec = 0.0;
  Offset? _settledDir;
  bool _dialActive = false;
  SkyArcTrack? _lockedTrack;
  SkyArcSample? _sample;
  double? _morphSeedRestWidth;
  bool _showTransientModeBadge = false;
  Timer? _transientModeBadgeTimer;

  @visibleForTesting
  bool get isTickerActiveForTesting => _unfoldController.isAnimating;

  @visibleForTesting
  bool get isTransientModeBadgeVisibleForTesting => _showTransientModeBadge;

  SkyIslandMode get _currentMode =>
      widget.isStudioMode ? SkyIslandMode.studio : SkyIslandMode.room;

  double _resolvedMaxRestWidth(double stageWidth, double maxWidth) {
    final hasTrailing =
        widget.hasTrailingStatus || widget.trailingAccessory != null;
    final paneStage =
        maxWidth + SkyIslandTokens.crownHeaderHorizontalPadding * 2.0;
    final effectiveStage = maxWidth.isFinite && paneStage < stageWidth
        ? paneStage
        : stageWidth;
    final target = SkyIslandTokens.adaptiveCrownRestWidth(
      effectiveStage,
      hasTrailingSlot: hasTrailing,
    );
    if (!maxWidth.isFinite) return target;
    return target.clamp(
      SkyIslandTokens.crownRestMinWidth.clamp(0.0, maxWidth),
      maxWidth,
    );
  }

  double _resolvedMorphRestWidth(double maxRestWidth) {
    final minRestWidth = SkyIslandTokens.crownRestMinWidth.clamp(
      0.0,
      maxRestWidth,
    );
    return (_morphSeedRestWidth ?? maxRestWidth).clamp(
      minRestWidth,
      maxRestWidth,
    );
  }

  void _captureRestWidthForMorph() {
    if (_unfoldController.value > 0.01 && _morphSeedRestWidth != null) {
      return;
    }
    final box =
        _crownSurfaceKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && box.size.width > 0.0) {
      _morphSeedRestWidth = box.size.width;
    }
  }

  void _triggerTransientModeBadge() {
    _transientModeBadgeTimer?.cancel();
    _showTransientModeBadge = true;
    _transientModeBadgeTimer = Timer(
      SkyIslandTokens.crownModeBadgeDuration,
      () {
        _transientModeBadgeTimer = null;
        if (!mounted) return;
        setState(() => _showTransientModeBadge = false);
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _unfoldController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onUnfoldTick);
  }

  @override
  void didUpdateWidget(covariant SkyIslandTopArcDial oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isStudioMode != widget.isStudioMode) {
      _triggerTransientModeBadge();
    }
  }

  @override
  void dispose() {
    _transientModeBadgeTimer?.cancel();
    _transientModeBadgeTimer = null;
    _unfoldController
      ..removeListener(_onUnfoldTick)
      ..dispose();
    super.dispose();
  }

  void _onUnfoldTick() {
    if (!mounted) return;
    _publishPreview();
    setState(() {});
  }

  void _publishPreview() {
    final cb = widget.onPreviewChanged;
    if (cb == null) return;
    final u = _unfoldController.value.clamp(0.0, 1.0);
    final sample = _sample;
    if (!_dialActive && u <= 0.01) {
      cb(SkyArcLivePreview.idle);
      return;
    }
    if (sample == null) return;
    final stageWidth = mounted ? MediaQuery.sizeOf(context).width : 360.0;
    final maxRestWidth = _resolvedMaxRestWidth(stageWidth, stageWidth);
    final pose = SkyArcDialSolver.solve(
      sample: sample,
      unfold: u,
      stageWidth: stageWidth,
      isCurrentlyStudio: widget.isStudioMode,
      restWidth: _resolvedMorphRestWidth(maxRestWidth),
    );
    cb(
      SkyArcLivePreview(
        active: _dialActive,
        armedMode: _dialActive ? sample.activeMode : null,
        studioPreviewT: _dialActive ? pose.liveStudioPreviewT : null,
        canvasDepthT: _dialActive ? pose.canvasDepthT : 0.0,
      ),
    );
  }

  void _animateUnfoldTo(double target) {
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _unfoldController.stop();
      _unfoldController.value = target;
      if (!_dialActive && target <= 0.01) {
        _settledDir = null;
        _lockedTrack = null;
        _sample = null;
        _morphSeedRestWidth = null;
        _publishPreview();
      }
      setState(() {});
      return;
    }
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: _unfoldController.value.clamp(0.0, 1.0),
      end: target,
      velocity: 0.0,
      spring: SkyIslandTokens.springTautDetent,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _unfoldController.animateWith(sim).whenComplete(() {
        if (!mounted) return;
        if (!_dialActive && _unfoldController.value <= 0.01) {
          _unfoldController.value = 0.0;
          _settledDir = null;
          _lockedTrack = null;
          _sample = null;
          _morphSeedRestWidth = null;
          _publishPreview();
          setState(() {});
        }
      }),
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    _activePointerId = event.pointer;
    _downGlobalPos = event.position;
    _prevMoveGlobalPos = event.position;
    _prevMoveTimeStamp = event.timeStamp;
    _smoothedSpeedPxPerSec = 0.0;
    _settledDir = null;
    _lockedTrack = null;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    final dtSec =
        (event.timeStamp - _prevMoveTimeStamp).inMicroseconds / 1000000.0;
    if (dtSec > 0.001 && dtSec < 0.25) {
      final instSpeed = (event.position - _prevMoveGlobalPos).distance / dtSec;
      _smoothedSpeedPxPerSec = _smoothedSpeedPxPerSec * 0.55 + instSpeed * 0.45;
    }
    _prevMoveGlobalPos = event.position;
    _prevMoveTimeStamp = event.timeStamp;

    final delta = event.position - _downGlobalPos;
    final dist = delta.distance;
    final stageWidth = MediaQuery.sizeOf(context).width;

    if (!_dialActive) {
      if (dist < _kArcEngageDragThreshold) return;
      _captureRestWidthForMorph();
      _dialActive = true;
      _settledDir = SkyArcDialSolver.settleDirection(
        previousDir: _settledDir,
        rawDelta: delta,
      );
      final track = SkyArcDialSolver.lockTrack(
        initialDelta: _settledDir! * dist,
        currentMode: _currentMode,
        stageWidth: stageWidth,
      );
      if (dist >= _kArcVectorLockThreshold) {
        _lockedTrack = track;
      }
      _sample = SkyArcDialSolver.evaluate(
        deltaFromOrigin: delta,
        track: track,
        previousDetentIndex: 0,
        flickSpeedPxPerSec: _smoothedSpeedPxPerSec,
      );
      _animateUnfoldTo(1.0);
      unawaited(HapticFeedback.selectionClick());
      _publishPreview();
      if (mounted) setState(() {});
      return;
    }

    var track = _lockedTrack;
    if (track == null) {
      _settledDir = SkyArcDialSolver.settleDirection(
        previousDir: _settledDir,
        rawDelta: delta,
      );
      track = SkyArcDialSolver.lockTrack(
        initialDelta: _settledDir! * dist,
        currentMode: _currentMode,
        stageWidth: stageWidth,
      );
      if (dist >= _kArcVectorLockThreshold) {
        _lockedTrack = track;
      }
    }

    final prevDetent = _sample?.activeDetentIndex ?? 0;
    final next = SkyArcDialSolver.evaluate(
      deltaFromOrigin: delta,
      track: track,
      previousDetentIndex: prevDetent,
      flickSpeedPxPerSec: _smoothedSpeedPxPerSec,
    );

    if (next.activeDetentIndex != prevDetent) {
      if (next.activeDetentIndex == 2) {
        unawaited(HapticFeedback.heavyImpact());
      } else {
        unawaited(HapticFeedback.selectionClick());
      }
    }
    _sample = next;
    _publishPreview();
    if (mounted) setState(() {});
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;

    if (!_dialActive) {
      unawaited(HapticFeedback.selectionClick());
      widget.onOpenSettings(Offset.zero);
      return;
    }

    final sample = _sample;
    final committedDetent = sample?.activeDetentIndex ?? 0;
    final committedMode = sample?.activeMode;
    _dialActive = false;
    _lockedTrack = null;

    if (committedDetent == 0 || committedMode == null) {
      _animateUnfoldTo(0.0);
      _publishPreview();
      if (mounted) setState(() {});
      return;
    }

    if (committedMode == SkyIslandMode.settings) {
      unawaited(HapticFeedback.mediumImpact());
      final stageWidth = MediaQuery.sizeOf(context).width;
      final maxRestWidth = _resolvedMaxRestWidth(stageWidth, stageWidth);
      final originOffset = sample != null
          ? SkyArcDialSolver.solve(
              sample: sample,
              unfold: _unfoldController.value.clamp(0.0, 1.0),
              stageWidth: stageWidth,
              isCurrentlyStudio: widget.isStudioMode,
              restWidth: _resolvedMorphRestWidth(maxRestWidth),
            ).translate
          : Offset.zero;
      _unfoldController.value = 0.0;
      _settledDir = null;
      _sample = null;
      _morphSeedRestWidth = null;
      _publishPreview();
      widget.onOpenSettings(originOffset);
      if (mounted) setState(() {});
      return;
    }

    unawaited(HapticFeedback.mediumImpact());
    widget.onModeChanged(committedMode);
    if (!mounted) return;
    _animateUnfoldTo(0.0);
    setState(() {});
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    _lockedTrack = null;
    if (!_dialActive) return;
    _dialActive = false;
    _animateUnfoldTo(0.0);
    _publishPreview();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final unfold = _unfoldController.value.clamp(0.0, 1.0);
    final sample = _sample;
    final isMorphing = (_dialActive || unfold > 0.01) && sample != null;
    final stageWidth = MediaQuery.sizeOf(context).width;
    final alternateMode = widget.isStudioMode
        ? SkyIslandMode.room
        : SkyIslandMode.studio;
    final explicitBadge = widget.badgeText?.trim();
    final effectiveBadge = (explicitBadge != null && explicitBadge.isNotEmpty)
        ? explicitBadge
        : (_showTransientModeBadge ? _currentMode.label : null);

    return Semantics(
      button: true,
      label: widget.title,
      hint: 'Tap to open settings or drag to switch mode',
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        CustomSemanticsAction(label: 'Switch to ${alternateMode.label}'): () =>
            widget.onModeChanged(alternateMode),
        const CustomSemanticsAction(label: 'Open Settings'): () =>
            widget.onOpenSettings(Offset.zero),
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final anchorWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : stageWidth;
          final maxRestWidth = _resolvedMaxRestWidth(stageWidth, anchorWidth);
          final minRestWidth = SkyIslandTokens.crownRestMinWidth.clamp(
            0.0,
            maxRestWidth,
          );
          final morphSeedWidth = _resolvedMorphRestWidth(maxRestWidth);
          final pose = isMorphing
              ? SkyArcDialSolver.solve(
                  sample: sample,
                  unfold: unfold,
                  stageWidth: stageWidth,
                  isCurrentlyStudio: widget.isStudioMode,
                  restWidth: morphSeedWidth,
                )
              : null;

          final activeMode = pose?.activeMode ?? _currentMode;
          final activeAccent = activeMode.accentIn(palette);
          final sideOpacity = (1.0 - unfold * 1.6).clamp(0.0, 1.0);
          final restRadius = widget.isStudioMode
              ? SkyIslandTokens.radiusStudioRest
              : SkyIslandTokens.radiusRoomRest;

          final liveW = pose?.width ?? maxRestWidth;
          final liveH = pose?.height ?? SkyIslandTokens.crownRestHeight;
          final liveR = pose?.borderRadius ?? restRadius;
          final liveTranslate = pose?.translate ?? Offset.zero;
          final liveScaleX = pose?.scaleX ?? 1.0;
          final liveScaleY = pose?.scaleY ?? 1.0;
          final liveTiltX = pose?.tiltX ?? 0.0;
          final liveTiltY = pose?.tiltY ?? 0.0;
          final liveBankZ = pose?.bankZ ?? 0.0;
          final settingsReveal = pose?.settingsPreviewReveal ?? 0.0;
          final morphIntensity = pose?.morphIntensity ?? 0.0;

          final restingBase = palette.frostedIslandBase(
            isRoomMode: !widget.isStudioMode,
          );
          final Color bodySurface;
          if (pose != null) {
            final modeSurface = Color.lerp(
              Color.lerp(
                palette.surfaceRoom,
                palette.surfaceStudio,
                pose.studioWeight /
                    (pose.studioWeight + pose.roomWeight + 0.0001),
              )!,
              palette.surfaceSettings,
              pose.settingsWeight,
            )!;
            bodySurface =
                Color.lerp(restingBase, modeSurface, unfold) ?? restingBase;
          } else {
            bodySurface = restingBase;
          }

          final isStudioShape =
              (_dialActive && activeMode == SkyIslandMode.studio) ||
              (!_dialActive && widget.isStudioMode);
          final hubLabel = _dialActive && sample != null
              ? sample.activeMode.label
              : widget.title;

          final matrix = Matrix4.identity()
            ..setEntry(3, 2, _kArcPerspective)
            ..translateByDouble(liveTranslate.dx, liveTranslate.dy, 0.0, 1.0)
            ..rotateZ(liveBankZ)
            ..rotateX(liveTiltX)
            ..rotateY(liveTiltY)
            ..scaleByDouble(liveScaleX, liveScaleY, 1.0, 1.0);

          final showBadge = !_dialActive && effectiveBadge != null;
          final badgeWidget = showBadge
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(width: SkyIslandTokens.spaceXs),
                    Container(
                      width: SkyIslandTokens.strokeStandard,
                      height: SkyIslandTokens.dividerHeightSm,
                      color: palette.hairline,
                    ),
                    const SizedBox(width: SkyIslandTokens.spaceXs),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: liveW * 0.34),
                      child: Text(
                        effectiveBadge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(
                          _showTransientModeBadge && explicitBadge == null
                              ? activeAccent
                              : palette.inkMuted,
                          size: SkyIslandTokens.textCaption,
                          weight:
                              _showTransientModeBadge && explicitBadge == null
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                )
              : null;

          return Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              // Always maintain full header width so SkyArcDialOverlay never
              // collapses onto the active hub pill when accessories are null.
              SizedBox(
                width: anchorWidth,
                height: SkyIslandTokens.crownRestHeight,
                child:
                    (widget.leadingAccessory != null ||
                        widget.trailingAccessory != null)
                    ? Row(
                        children: [
                          if (widget.leadingAccessory != null)
                            IgnorePointer(
                              ignoring: sideOpacity < 0.2,
                              child: Opacity(
                                opacity: sideOpacity,
                                child: widget.leadingAccessory,
                              ),
                            ),
                          const Spacer(),
                          if (widget.trailingAccessory != null)
                            IgnorePointer(
                              ignoring: sideOpacity < 0.2,
                              child: Opacity(
                                opacity: sideOpacity,
                                child: widget.trailingAccessory,
                              ),
                            ),
                        ],
                      )
                    : null,
              ),
              if (isMorphing)
                Positioned(
                  left: 0.0,
                  right: 0.0,
                  top: 0.0,
                  height: SkyArcDialOverlay.overlayHeight,
                  child: IgnorePointer(
                    child: SkyArcDialOverlay(
                      track: sample.track,
                      sample: sample,
                      unfold: unfold,
                      restRadius: restRadius,
                      palette: palette,
                    ),
                  ),
                ),
              Listener(
                key: const ValueKey<String>('sky-top-arc-dial-hub'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: _onPointerDown,
                onPointerMove: _onPointerMove,
                onPointerUp: _onPointerUp,
                onPointerCancel: _onPointerCancel,
                child: Transform(
                  alignment: Alignment.center,
                  transform: matrix,
                  child: SkyIslandSurface(
                    key: _crownSurfaceKey,
                    width: isMorphing ? liveW : null,
                    height: liveH,
                    radius: liveR,
                    baseColor: bodySurface,
                    accentColor: activeAccent,
                    altitude: _dialActive
                        ? SkyIslandAltitude.ephemeralFocus
                        : SkyIslandAltitude.anchoredChrome,
                    rimStrength: _dialActive
                        ? lerpDouble(
                            SkyIslandTokens.rimStrengthHero,
                            SkyIslandTokens.rimStrengthArmed,
                            morphIntensity,
                          )!
                        : SkyIslandTokens.rimStrengthResting,
                    rimWidth: _dialActive
                        ? SkyIslandTokens.rimWidthActive
                        : SkyIslandTokens.rimWidthDefault,
                    skylightTint: _dialActive
                        ? SkyIslandTokens.skylightTintActive
                        : SkyIslandTokens.skylightTintHero,
                    glowStrength: _dialActive
                        ? morphIntensity * SkyIslandTokens.glowStrengthActive
                        : SkyIslandTokens.glowStrengthOff,
                    opacity: SkyIslandTokens.translucentChromeOpacity(
                      palette.brightness,
                      active: _dialActive || widget.isSettingsOpen,
                    ),
                    frostedBlurSigma: SkyIslandTokens.frostedBlurSigmaChrome,
                    child: ConstrainedBox(
                      constraints: isMorphing
                          ? const BoxConstraints()
                          : BoxConstraints(
                              minWidth: minRestWidth,
                              maxWidth: maxRestWidth,
                            ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: SkyIslandTokens.spaceMd,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AnimatedContainer(
                                  duration: disableAnimations
                                      ? Duration.zero
                                      : SkyIslandTokens.chromeMorphDuration,
                                  width: SkyIslandTokens.statusDotMd,
                                  height: SkyIslandTokens.statusDotMd,
                                  decoration: BoxDecoration(
                                    color: activeAccent,
                                    borderRadius: BorderRadius.circular(
                                      isStudioShape
                                          ? SkyIslandTokens.radiusMicroDot
                                          : SkyIslandTokens.statusDotMd * 0.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: SkyIslandTokens.spaceXs),
                                Flexible(
                                  child: Text(
                                    hubLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: SkyIslandTokens.monoStyle(
                                      _dialActive
                                          ? activeAccent
                                          : palette.inkPrimary,
                                      size: SkyIslandTokens.textLabel,
                                      weight: FontWeight.w600,
                                      letterSpacing:
                                          SkyIslandTokens.letterSpacingKicker,
                                    ),
                                  ),
                                ),
                                if (badgeWidget != null)
                                  Flexible(
                                    flex: 0,
                                    child: disableAnimations
                                        ? badgeWidget
                                        : TweenAnimationBuilder<double>(
                                            tween: Tween<double>(
                                              begin: 0.0,
                                              end: 1.0,
                                            ),
                                            duration: SkyIslandTokens
                                                .chromeMorphDuration,
                                            curve: Curves.easeOutCubic,
                                            child: badgeWidget,
                                            builder: (context, factor, child) =>
                                                ClipRect(
                                                  child: Align(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    widthFactor: factor.clamp(
                                                      0.0,
                                                      1.0,
                                                    ),
                                                    heightFactor: 1.0,
                                                    child: child,
                                                  ),
                                                ),
                                          ),
                                  ),
                              ],
                            ),
                          ),
                          if (settingsReveal > 0.28 &&
                              liveH >= SkyIslandTokens.heroCollapsedHeight &&
                              widget.settingsPreviewSummary != null)
                            Opacity(
                              opacity: ((settingsReveal - 0.28) / 0.72).clamp(
                                0.0,
                                1.0,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  SkyIslandTokens.spaceMd,
                                  SkyIslandTokens.spaceXs,
                                  SkyIslandTokens.spaceMd,
                                  0.0,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      height: SkyIslandTokens.dividerThickness,
                                      color: palette.settingsAccent.withValues(
                                        alpha: SkyIslandTokens
                                            .alphaHairlineDefault,
                                      ),
                                    ),
                                    const SizedBox(
                                      height: SkyIslandTokens.spaceXxs,
                                    ),
                                    Text(
                                      widget.settingsPreviewSummary!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: SkyIslandTokens.monoStyle(
                                        palette.inkSecondary,
                                        size: SkyIslandTokens.textMicro,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
