import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_voice_models.dart';
import '../widgets/composer_attachments.dart';
import '../widgets/composer_intellisense.dart';
import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/room_style.dart';
import 'sky_island_composer_intake.dart';
import 'sky_island_solo_composer_chrome.dart';
import 'sky_island_solo_composer_solver.dart';
import 'sky_island_solo_composer_voice.dart';
import 'sky_island_surface.dart';
import 'sky_island_tear_off_chip.dart';
import 'sky_island_tokens.dart';

export 'sky_island_solo_composer_chrome.dart'
    show
        AttachShardSpec,
        SkyIslandAttachConstellation,
        SkyIslandSoloComposerDockHeightReporter,
        SkyIslandStopPebble,
        kSoloComposerAttachShards;
export 'sky_island_solo_composer_solver.dart';
export 'sky_island_solo_composer_voice.dart'
    show
        SkyIslandAcousticHalo,
        SkyIslandStagedVoiceChip,
        SkyIslandVoiceTranscript;

part 'sky_island_solo_composer_gestures.dart';

/// Callback invoked to send, queue, or steer from [SkyIslandSoloComposer].
typedef SoloComposerSendCallback = void Function({String? dispatchModeOverride});

/// Callback invoked when upward swipe lifts an active draft continuously into
/// `SkyIslandsStageController`.
typedef SoloComposerLiftDraftCallback =
    void Function(Offset globalPosition, int pointerId);

/// Solo Translucent Sky Island Composer (Baton 1).
///
/// Renders one lone airy frosted-glass island built on [SkyIslandSurface]
/// (`0.60 -> 0.80` dark / `0.72 -> 0.84` light with clipped `BackdropFilter`):
/// - Zero resting buttons (`+`, mic circle, blue send orb, stop orb).
/// - 4-way continuous physical compass:
///   - `→` Send (or 2-stage Queue -> Steer detent while `isRunning`)
///   - `←` 3-shard open-sky attachment micro-constellation (`PHOTOS` · `CAMERA` · `FILES`)
///   - `↑` Continuous zero-lift draft peel into `SkyIslandsStageController`
///   - Outer rim long-press (`160ms`; anywhere when empty & unfocused) ->
///     exterior acoustic vibration halo + in-island live ASR transcript &
///     hands-free gestures.
/// - Independent ephemeral Stop Pebble springing out inline beside the lone
///   island ONLY while `isRunning`.
/// - Live running/thinking status expressed directly inside the lone island
///   (leading pulsing `6dp` micro-dot + crisp inline hint when empty).
final class SkyIslandSoloComposer extends StatefulWidget {
  const SkyIslandSoloComposer({
    super.key,
    required this.surface,
    required this.roomStyle,
    required this.isRoomMode,
    required this.textController,
    required this.focusNode,
    required this.isFocused,
    required this.isRunning,
    required this.isSending,
    required this.isPickingAttachment,
    required this.hasPendingAttachments,
    required this.inSideBranch,
    required this.inShellMode,
    required this.shellMode,
    required this.hintText,
    this.liveStatusLabel,
    this.liveStatusColor,
    required this.voiceSnapshot,
    required this.isVoiceStarting,
    required this.voicePlaybackListenable,
    required this.onPickAttachmentSource,
    required this.onSend,
    required this.onStop,
    required this.onVoiceHoldStart,
    required this.onVoicePointerMove,
    required this.onVoicePointerUp,
    required this.onVoicePointerCancel,
    required this.onVoiceCancel,
    required this.onVoiceSend,
    required this.onVoiceStageClip,
    required this.onVoiceLockHandsFree,
    this.stagedVoiceClip,
    this.onToggleStagedVoicePlay,
    this.onRemoveStagedVoiceClip,
    this.onLiftDraftToStage,
    this.hasContextStrips = false,
    this.isDropTargetArmed = false,
    this.dropTargetHint,
    this.swallowPulseEpoch,
    this.quotedContextSlot,
    this.attachmentStripSlot,
    this.singularitySlot,
    this.topAccessorySlots = const <Widget>[],
    this.onHeightChanged,
    this.islandOffsetNotifier,
  });

  final PolyglotSurfaceTheme surface;
  final RoomStyle roomStyle;
  final bool isRoomMode;
  final TextEditingController textController;
  final FocusNode focusNode;
  final bool isFocused;
  final bool isRunning;
  final bool isSending;
  final bool isPickingAttachment;
  final bool hasPendingAttachments;
  final bool inSideBranch;
  final bool inShellMode;
  final PdaComposerShellMode shellMode;
  final String hintText;
  final String? liveStatusLabel;
  final Color? liveStatusColor;
  final PdaVoiceRecordingSnapshot voiceSnapshot;
  final bool isVoiceStarting;
  final ValueListenable<PdaVoicePlaybackState> voicePlaybackListenable;
  final ValueChanged<PdaAttachmentSource> onPickAttachmentSource;
  final SoloComposerSendCallback onSend;
  final VoidCallback onStop;
  final ValueChanged<Offset> onVoiceHoldStart;
  final ValueChanged<PointerMoveEvent> onVoicePointerMove;
  final ValueChanged<PointerUpEvent> onVoicePointerUp;
  final ValueChanged<PointerCancelEvent> onVoicePointerCancel;
  final VoidCallback onVoiceCancel;
  final VoidCallback onVoiceSend;
  final VoidCallback onVoiceStageClip;
  final VoidCallback onVoiceLockHandsFree;
  final PdaStagedVoiceClip? stagedVoiceClip;
  final VoidCallback? onToggleStagedVoicePlay;
  final VoidCallback? onRemoveStagedVoiceClip;
  final SoloComposerLiftDraftCallback? onLiftDraftToStage;
  final bool hasContextStrips;
  final bool isDropTargetArmed;
  final String? dropTargetHint;
  final int? swallowPulseEpoch;
  final Widget? quotedContextSlot;
  final Widget? attachmentStripSlot;
  final Widget? singularitySlot;
  final List<Widget> topAccessorySlots;
  final ValueChanged<double>? onHeightChanged;

  /// Optional external notifier kept in 1:1 sync with the lone island's live
  /// drag and spring-rebound translation so docked stage overlays ride smoothly
  /// with the glass island without inflating dock layout height.
  final ValueNotifier<Offset>? islandOffsetNotifier;

  @override
  State<SkyIslandSoloComposer> createState() => SkyIslandSoloComposerState();
}

final class SkyIslandSoloComposerState extends State<SkyIslandSoloComposer>
    with SingleTickerProviderStateMixin {
  final GlobalKey _islandKey = GlobalKey();
  final GlobalKey _sendGlyphKey = GlobalKey();
  final List<GlobalKey> _shardKeys = List<GlobalKey>.generate(
    kSoloComposerAttachShards.length,
    (_) => GlobalKey(),
  );
  final ScrollController _textScrollController = ScrollController();

  final ValueNotifier<SoloComposerGesturePose> _poseNotifier =
      ValueNotifier<SoloComposerGesturePose>(SoloComposerGesturePose.idle);
  final ValueNotifier<bool> _attachOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<int?> _hoveredAttachNotifier = ValueNotifier<int?>(null);
  late final AnimationController _reboundController;

  int? _activePointerId;
  Offset _downGlobal = Offset.zero;
  Offset _prevGlobal = Offset.zero;
  Duration _prevTimeStamp = Duration.zero;
  double _smoothedSpeedPxPerSec = 0.0;
  SoloComposerAxis _axis = SoloComposerAxis.none;
  SoloComposerSendStage _lastSendStage = SoloComposerSendStage.none;
  SoloComposerHandsFreeAction _lastHandsFreeAction =
      SoloComposerHandsFreeAction.none;
  bool _draftLiftedThisGesture = false;
  bool _attachCloseHapticFired = false;
  bool _downStartedOnRim = false;
  bool _hasTextDraft = false;
  Offset _reboundFrom = Offset.zero;
  int _reboundSeq = 0;
  int _effectiveSwallowEpoch = 0;
  Timer? _voiceHoldTimer;
  Timer? _steerSecondHapticTimer;

  @visibleForTesting
  SoloComposerMode get currentModeForTesting => _resolveMode();

  @visibleForTesting
  bool get isAttachConstellationOpenForTesting => _attachOpenNotifier.value;

  @visibleForTesting
  bool get isReboundAnimatingForTesting => _reboundController.isAnimating;

  bool get _isRecording =>
      widget.voiceSnapshot.isRecording || widget.voiceSnapshot.isFinalizing;

  bool get _isHandsFree =>
      widget.voiceSnapshot.isRecording && widget.voiceSnapshot.isLocked;

  bool get _hasSendableContent =>
      _hasTextDraft ||
      widget.hasPendingAttachments ||
      widget.stagedVoiceClip != null;

  bool get _canQueueOrSteer =>
      widget.isRunning && !widget.inShellMode && !widget.inSideBranch;

  double get _textScrollOffset =>
      _textScrollController.hasClients ? _textScrollController.offset : 0.0;

  double get _textMaxScrollExtent => _textScrollController.hasClients
      ? _textScrollController.position.maxScrollExtent
      : 0.0;

  SoloComposerMode _resolveMode() => SoloComposerCompassSolver.resolveMode(
    isRecording: _isRecording,
    isHandsFree: _isHandsFree,
    hasDraftOrContext:
        _hasSendableContent ||
        widget.inShellMode ||
        widget.inSideBranch ||
        widget.hasContextStrips,
    isFocused: widget.isFocused,
  );

  void _onTextChanged() {
    final next = widget.textController.text.trim().isNotEmpty;
    if (next != _hasTextDraft) {
      setState(() => _hasTextDraft = next);
    }
  }

  void _syncIslandOffset() {
    final notifier = widget.islandOffsetNotifier;
    if (notifier == null) return;
    final pose = _poseNotifier.value;
    final reboundT = _reboundController.value.clamp(0.0, 1.0);
    final next = pose.isDragging
        ? Offset(pose.translateX, pose.translateY)
        : _reboundFrom * reboundT;
    if (notifier.value != next) {
      notifier.value = next;
    }
  }

  @override
  void initState() {
    super.initState();
    _reboundController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_syncIslandOffset);
    _poseNotifier.addListener(_syncIslandOffset);
    _hasTextDraft = widget.textController.text.trim().isNotEmpty;
    widget.textController.addListener(_onTextChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) &&
        _reboundController.isAnimating) {
      _reboundController.stop();
      _reboundController.value = 0.0;
      _reboundFrom = Offset.zero;
    }
  }

  @override
  void didUpdateWidget(covariant SkyIslandSoloComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.textController, widget.textController)) {
      oldWidget.textController.removeListener(_onTextChanged);
      _hasTextDraft = widget.textController.text.trim().isNotEmpty;
      widget.textController.addListener(_onTextChanged);
    }
    if ((widget.isFocused && !oldWidget.isFocused) ||
        (_isRecording && !oldWidget.voiceSnapshot.isRecording) ||
        (widget.inSideBranch && !oldWidget.inSideBranch) ||
        (widget.isSending && !oldWidget.isSending)) {
      _closeAttachConstellation();
    }
    final voiceEndedExternally =
        ((oldWidget.voiceSnapshot.isRecording || oldWidget.isVoiceStarting) &&
            !_isRecording &&
            !widget.isVoiceStarting);
    if (voiceEndedExternally &&
        (_axis == SoloComposerAxis.voiceHold ||
            _axis == SoloComposerAxis.handsFreeDrag)) {
      _voiceHoldTimer?.cancel();
      _voiceHoldTimer = null;
      _axis = SoloComposerAxis.none;
      _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
      _springPoseBackToIdle();
    }

    if (widget.swallowPulseEpoch != null) {
      if (oldWidget.swallowPulseEpoch != null &&
          widget.swallowPulseEpoch! > oldWidget.swallowPulseEpoch!) {
        _effectiveSwallowEpoch++;
      }
    } else if (widget.inSideBranch == oldWidget.inSideBranch) {
      final stagedVoiceAdded =
          widget.stagedVoiceClip != null &&
          widget.stagedVoiceClip?.previewVoiceId !=
              oldWidget.stagedVoiceClip?.previewVoiceId;
      final attachmentsAdded =
          widget.hasPendingAttachments && !oldWidget.hasPendingAttachments;
      final contextStripsAdded =
          widget.hasContextStrips && !oldWidget.hasContextStrips;
      if (stagedVoiceAdded || attachmentsAdded || contextStripsAdded) {
        _effectiveSwallowEpoch++;
      }
    }
  }

  @override
  void dispose() {
    _voiceHoldTimer?.cancel();
    _steerSecondHapticTimer?.cancel();
    widget.textController.removeListener(_onTextChanged);
    _poseNotifier.removeListener(_syncIslandOffset);
    _reboundController.removeListener(_syncIslandOffset);
    _textScrollController.dispose();
    _poseNotifier.dispose();
    _attachOpenNotifier.dispose();
    _hoveredAttachNotifier.dispose();
    _reboundController.dispose();
    super.dispose();
  }

  /// Dismisses the open attachment micro-constellation without rebuilding
  /// parent layout trees.
  void closeAttachConstellation() => _closeAttachConstellation();

  void _closeAttachConstellation() {
    if (_attachOpenNotifier.value) {
      _attachOpenNotifier.value = false;
    }
    if (_hoveredAttachNotifier.value != null) {
      _hoveredAttachNotifier.value = null;
    }
    if (_axis == SoloComposerAxis.rightCloseAttach ||
        _axis == SoloComposerAxis.downCloseAttach) {
      _axis = SoloComposerAxis.none;
      _attachCloseHapticFired = false;
      _springPoseBackToIdle();
    }
  }

  bool _isGlobalPointInsideKey(GlobalKey key, Offset globalPos) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final topLeft = box.localToGlobal(Offset.zero);
    return (topLeft & box.size).contains(globalPos);
  }

  List<Rect?> _readShardRects() => <Rect?>[
    for (final key in _shardKeys) _readGlobalRect(key),
  ];

  Rect? _readGlobalRect(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _springPoseBackToIdle() {
    final current = _poseNotifier.value;
    final startOffset = Offset(current.translateX, current.translateY);
    _poseNotifier.value = SoloComposerGesturePose.idle;
    final seq = ++_reboundSeq;
    if (startOffset.distance <= 0.5 || MediaQuery.disableAnimationsOf(context)) {
      _reboundController.stop();
      _reboundController.value = 0.0;
      _reboundFrom = Offset.zero;
      return;
    }
    _reboundFrom = startOffset;
    _reboundController.value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: -2.0,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _reboundController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _reboundSeq) return;
        _reboundController.value = 0.0;
        _reboundFrom = Offset.zero;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final colors = context.colors;
    final surface = widget.surface;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final mode = _resolveMode();
    final isRecording = _isRecording;
    final isHandsFree = _isHandsFree;
    final rms = isRecording
        ? SoloComposerCompassSolver.computeVoiceRmsLevel(
            widget.voiceSnapshot.livePeaks,
          )
        : 0.0;

    final shellAccent = widget.shellMode == PdaComposerShellMode.localOnly
        ? palette.settingsAccent
        : palette.roomAccent;
    final modeAccent = widget.isRoomMode
        ? palette.roomAccent
        : palette.studioAccent;
    final recordingAccent = widget.voiceSnapshot.inCancelZone
        ? palette.dangerAccent
        : (widget.voiceSnapshot.inLockZone || isHandsFree)
        ? palette.settingsAccent
        : modeAccent;
    final activeAccent = isRecording
        ? recordingAccent
        : widget.inShellMode
        ? shellAccent
        : modeAccent;

    final islandRadius = widget.isRoomMode
        ? SkyIslandTokens.composerRoomRadius
        : SkyIslandTokens.composerStudioRadius;
    final showStopPebble = widget.isRunning && !isRecording;
    final showSendGlyph = !isRecording && _hasSendableContent;
    final baseEngaged =
        widget.isFocused ||
        isRecording ||
        widget.isDropTargetArmed ||
        _hasSendableContent;

    final innerContent = isRecording
        ? SkyIslandVoiceTranscript(
            snapshot: widget.voiceSnapshot,
            isCancelArmed: widget.voiceSnapshot.inCancelZone,
            isHandsFree: isHandsFree,
            onSendVoice: widget.onVoiceSend,
            onCancelVoice: widget.onVoiceCancel,
            onStageVoice: isHandsFree ? widget.onVoiceStageClip : null,
            onLockHandsFree: !isHandsFree ? widget.onVoiceLockHandsFree : null,
          )
        : _buildTypingRow(
            context,
            palette: palette,
            colors: colors,
            surface: surface,
            shellAccent: shellAccent,
            activeAccent: activeAccent,
            showSendGlyph: showSendGlyph,
            disableAnimations: disableAnimations,
          );

    return TapRegion(
      onTapOutside: (_) => _closeAttachConstellation(),
      child: SkyIslandSoloComposerDockHeightReporter(
        onHeightChanged: widget.onHeightChanged,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.bottomCenter,
          children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            surface.paperBackground.withValues(alpha: 0.0),
                            surface.paperBackground.withValues(
                              alpha: SkyIslandTokens.composerScrimAlphaMid,
                            ),
                            surface.paperBackground.withValues(
                              alpha: SkyIslandTokens.composerScrimAlphaBottom,
                            ),
                          ],
                          stops: const <double>[0.0, 0.45, 1.0],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    top: SkyIslandTokens.spaceMd,
                    bottom: bottomInset + SkyIslandTokens.spaceSm,
                  ),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final slot in widget.topAccessorySlots) slot,
                          ValueListenableBuilder<bool>(
                            valueListenable: _attachOpenNotifier,
                            builder: (context, attachOpen, _) {
                              if (!attachOpen || isRecording) {
                                return const SizedBox.shrink();
                              }
                              return SkyIslandAttachConstellation(
                                shardKeys: _shardKeys,
                                hoveredIndexListenable: _hoveredAttachNotifier,
                                accentColor: activeAccent,
                                onSelect: (source) {
                                  _closeAttachConstellation();
                                  widget.onPickAttachmentSource(source);
                                },
                              );
                            },
                          ),
                          if (!isRecording &&
                              (widget.quotedContextSlot != null ||
                                  widget.stagedVoiceClip != null ||
                                  widget.attachmentStripSlot != null))
                            _buildPreComposerTray(
                              context,
                              modeAccent: modeAccent,
                            ),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal:
                                  SkyIslandTokens.composerHorizontalMargin,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: _buildLoneIsland(
                                    palette: palette,
                                    activeAccent: activeAccent,
                                    recordingAccent: recordingAccent,
                                    islandRadius: islandRadius,
                                    baseEngaged: baseEngaged,
                                    isRecording: isRecording,
                                    isHandsFree: isHandsFree,
                                    rms: rms,
                                    mode: mode,
                                    disableAnimations: disableAnimations,
                                    innerContent: innerContent,
                                  ),
                                ),
                                SkyIslandStopPebble(
                                  visible: showStopPebble,
                                  onStop: widget.onStop,
                                ),
                                if (!isRecording &&
                                    !widget.inShellMode &&
                                    !widget.inSideBranch &&
                                    widget.singularitySlot != null)
                                  widget.singularitySlot!,
                              ],
                            ),
                          ),
                        ],
                      ),
                      Positioned(
                        left: SkyIslandTokens.composerHorizontalMargin,
                        right: SkyIslandTokens.composerHorizontalMargin,
                        top: -(SkyIslandTokens.spaceXl +
                            SkyIslandTokens.spaceSm),
                        child: IgnorePointer(
                          child:
                              ValueListenableBuilder<SoloComposerGesturePose>(
                                valueListenable: _poseNotifier,
                                builder: (context, pose, _) =>
                                    _buildCompassCue(
                                      pose: pose,
                                      palette: palette,
                                      activeAccent: activeAccent,
                                    ),
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
  }

  Widget _buildLoneIsland({
    required SkyIslandPalette palette,
    required Color activeAccent,
    required Color recordingAccent,
    required double islandRadius,
    required bool baseEngaged,
    required bool isRecording,
    required bool isHandsFree,
    required double rms,
    required SoloComposerMode mode,
    required bool disableAnimations,
    required Widget innerContent,
  }) {
    final borderRadius = BorderRadius.circular(islandRadius);
    final surfaceWidget = SkyIslandComposerIntake(
      isDropTargetArmed: widget.isDropTargetArmed && !isRecording,
      swallowPulseEpoch: _effectiveSwallowEpoch,
      borderRadius: borderRadius,
      accentColor: activeAccent,
      palette: palette,
      builder: (context, mouthAnimation, intakeForegroundPainter) {
        final morphedContent = SkyIslandComposerMouthLipPadding(
          mouthAnimation: mouthAnimation,
          child: disableAnimations
              ? innerContent
              : AnimatedSize(
                  duration: SkyIslandTokens.composerSurfaceMorphDuration,
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.bottomCenter,
                  child: innerContent,
                ),
        );
        return ValueListenableBuilder<bool>(
          valueListenable: _attachOpenNotifier,
          builder: (context, attachOpen, child) {
            final engaged = baseEngaged || attachOpen;
            final opacity = SkyIslandTokens.translucentChromeOpacity(
              palette.brightness,
              active: engaged,
            );
            final rimStrength = isRecording
                ? lerpDouble(
                    SkyIslandTokens.rimStrengthHero,
                    SkyIslandTokens.rimStrengthArmed,
                    rms,
                  )!
                : widget.isDropTargetArmed
                ? SkyIslandTokens.rimStrengthArmed
                : engaged
                ? SkyIslandTokens.rimStrengthHero
                : SkyIslandTokens.rimStrengthResting;
            final glowStrength = isRecording
                ? lerpDouble(
                    SkyIslandTokens.glowStrengthSubtle,
                    SkyIslandTokens.glowStrengthActive,
                    rms,
                  )!
                : widget.isDropTargetArmed
                ? SkyIslandTokens.glowStrengthActive
                : SkyIslandTokens.glowStrengthOff;

            return SkyIslandAcousticHalo(
              key: const ValueKey<String>('solo-composer-acoustic-halo'),
              active: isRecording,
              borderRadius: borderRadius,
              accentColor: recordingAccent,
              rmsLevel: rms,
              elapsedMs: widget.voiceSnapshot.elapsedMs,
              isCancelArmed: widget.voiceSnapshot.inCancelZone,
              isHandsFree: isHandsFree,
              child: SkyIslandSurface(
                key: const ValueKey<String>('solo-composer-island'),
                altitude: engaged
                    ? SkyIslandAltitude.ephemeralFocus
                    : SkyIslandAltitude.anchoredChrome,
                radius: islandRadius,
                baseColor: palette.frostedIslandBase(
                  isRoomMode: widget.isRoomMode,
                ),
                accentColor: activeAccent,
                rimStrength: rimStrength,
                rimWidth: engaged
                    ? SkyIslandTokens.rimWidthActive
                    : SkyIslandTokens.rimWidthDefault,
                skylightTint: engaged
                    ? SkyIslandTokens.skylightTintHero
                    : SkyIslandTokens.skylightTintDefault,
                glowStrength: glowStrength,
                opacity: opacity,
                frostedBlurSigma: SkyIslandTokens.frostedBlurSigmaChrome,
                foregroundPainter: _SoloComposerDynamicRimPainter(
                  poseNotifier: _poseNotifier,
                  borderRadius: borderRadius,
                  palette: palette,
                  accentColor: activeAccent,
                ),
                child: CustomPaint(
                  foregroundPainter: intakeForegroundPainter,
                  child: child!,
                ),
              ),
            );
          },
          child: morphedContent,
        );
      },
    );

    return Listener(
      key: const ValueKey<String>('solo-composer-gesture-listener'),
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[
            _poseNotifier,
            _reboundController,
          ]),
          child: KeyedSubtree(key: _islandKey, child: surfaceWidget),
          builder: (context, child) {
            final pose = _poseNotifier.value;
            final reboundT = disableAnimations
                ? 0.0
                : _reboundController.value.clamp(0.0, 1.0);
            final tx = pose.isDragging
                ? pose.translateX
                : _reboundFrom.dx * reboundT;
            final ty = pose.isDragging
                ? pose.translateY
                : _reboundFrom.dy * reboundT;
            return Transform.translate(
              offset: Offset(tx, ty),
              child: child,
            );
          },
        ),
      ),
    );
  }

  Widget _buildPreComposerTray(
    BuildContext context, {
    required Color modeAccent,
  }) {
    final maxTrayHeight = SkyIslandTokens.preComposerTrayMaxHeightFor(context);
    final items = <Widget>[
      if (widget.quotedContextSlot != null) widget.quotedContextSlot!,
      if (widget.stagedVoiceClip != null)
        SkyIslandStagedVoiceChip(
          clip: widget.stagedVoiceClip!,
          accentColor: modeAccent,
          playbackListenable: widget.voicePlaybackListenable,
          onTogglePlay: widget.onToggleStagedVoicePlay ?? () {},
          onRemove: widget.onRemoveStagedVoiceClip ?? () {},
          allowVerticalScrollCoexistence: true,
          expandWidth: true,
        ),
      if (widget.attachmentStripSlot != null) widget.attachmentStripSlot!,
    ];
    return Padding(
      key: const ValueKey<String>('solo-composer-staged-tray'),
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.composerHorizontalMargin,
        0.0,
        SkyIslandTokens.composerHorizontalMargin,
        SkyIslandTokens.spaceXs,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxTrayHeight),
        child: SkyIslandVerticalTearOffClip(
          child: SingleChildScrollView(
            key: const ValueKey<String>('solo-composer-staged-tray-scroll'),
            clipBehavior: Clip.none,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) const SizedBox(height: SkyIslandTokens.spaceXs),
                  items[i],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
