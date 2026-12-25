import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_voice_models.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'composer_intellisense.dart';
import 'floating_island.dart';
import 'liquid_spring_physics.dart';
import 'polyglot_surface_theme.dart';
import 'room_style.dart';

part 'morphing_bubble_dock_recording.dart';

/// Unified state machine driving the Single-Surface Morphing Bubble Dock
/// (Wave 3C).
enum MorphDockState {
  /// Calm floating capsule hovering above the bottom safe inset.
  idle,

  /// Expanded rounded writing island while focused or carrying draft context.
  typing,

  /// In-place deformed recording island with live waveform and streaming ASR.
  recording,

  /// Active turn running: harmonious follow-up input with balanced stop orb.
  working,
}

/// Deterministic state resolver for [MorphingBubbleDock].
MorphDockState resolveMorphDockState({
  required bool isRecording,
  required bool hasDraftOrContext,
  required bool isFocused,
  required bool isRunning,
}) {
  if (isRecording) return MorphDockState.recording;
  if (isFocused || hasDraftOrContext) return MorphDockState.typing;
  if (isRunning) return MorphDockState.working;
  return MorphDockState.idle;
}

/// Computes a smooth normalized `[0.0, 1.0]` live microphone RMS level from
/// the recent tail of [livePeaks] (`0..100` scale).
double computeVoiceRmsLevel(List<int> livePeaks) {
  if (livePeaks.isEmpty) return 0.0;
  final start = math.max(0, livePeaks.length - 4);
  var sum = 0.0;
  for (var i = start; i < livePeaks.length; i++) {
    sum += livePeaks[i].clamp(0, 100) / 100.0;
  }
  return (sum / (livePeaks.length - start)).clamp(0.0, 1.0);
}

/// Single-Surface Morphing Bubble Dock replacing the static bottom composer
/// slab and stacked `VoiceRecorderOverlay` on `ChatScreen` (Wave 3C).
///
/// Unites **Transformation** (in-place width/radius/slot morphing via
/// [FloatingIsland] + [AnimatedSize] + [AnimatedPadding]) and **Deformation**
/// (velocity-seeded [LiquidSpringPhysics] rebounds on recording enter/exit +
/// live mic RMS border breathing + downward liquid tug for `Room <-> Studio`).
///
/// Crucially keeps the press-and-hold voice [Listener] mounted continuously
/// across `idle -> recording` so slide-to-cancel, slide-to-lock, and
/// release-to-send never lose their active pointer stream.
final class MorphingBubbleDock extends StatefulWidget {
  const MorphingBubbleDock({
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
    required this.steerSelected,
    required this.hintText,
    required this.voiceSnapshot,
    required this.isVoiceStarting,
    required this.isVoicePointerDown,
    required this.isVoiceLiveSttReady,
    required this.onPickAttachment,
    required this.onSend,
    required this.onStop,
    required this.onVoiceCancel,
    required this.onVoiceSend,
    required this.onVoiceLockHandsFree,
    required this.onVoicePointerDown,
    required this.onVoicePointerMove,
    required this.onVoicePointerUp,
    required this.onVoicePointerCancel,
    this.hasContextStrips = false,
    this.isDropTargetArmed = false,
    this.dropTargetHint,
    this.singularitySlot,
    this.topAccessorySlots = const <Widget>[],
    this.onHeightChanged,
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
  final bool steerSelected;
  final String hintText;
  final PdaVoiceRecordingSnapshot voiceSnapshot;
  final bool isVoiceStarting;
  final bool isVoicePointerDown;
  final bool isVoiceLiveSttReady;
  final VoidCallback onPickAttachment;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onVoiceCancel;
  final VoidCallback onVoiceSend;
  final VoidCallback onVoiceLockHandsFree;
  final void Function(PointerDownEvent event) onVoicePointerDown;
  final void Function(PointerMoveEvent event) onVoicePointerMove;
  final void Function(PointerUpEvent event) onVoicePointerUp;
  final void Function(PointerCancelEvent event) onVoicePointerCancel;
  final bool hasContextStrips;
  final bool isDropTargetArmed;
  final String? dropTargetHint;
  final Widget? singularitySlot;
  final List<Widget> topAccessorySlots;
  final ValueChanged<double>? onHeightChanged;

  @override
  State<MorphingBubbleDock> createState() => _MorphingBubbleDockState();
}

final class _MorphingBubbleDockState extends State<MorphingBubbleDock>
    with SingleTickerProviderStateMixin {
  static const Tolerance _unitlessSpringTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.01,
  );

  late final AnimationController _deformController;
  MorphDockState _lastState = MorphDockState.idle;
  bool _hasTextDraft = false;
  int _deformEpoch = 0;

  @visibleForTesting
  MorphDockState get currentDockStateForTesting => _resolveCurrentState();

  @visibleForTesting
  bool get isDeformAnimatingForTesting => _deformController.isAnimating;

  @visibleForTesting
  double get deformValueForTesting => _deformController.value;

  MorphDockState _resolveCurrentState() {
    final hasDraft =
        widget.textController.text.trim().isNotEmpty ||
        widget.hasPendingAttachments ||
        widget.inShellMode ||
        widget.inSideBranch ||
        widget.hasContextStrips;
    return resolveMorphDockState(
      isRecording:
          widget.voiceSnapshot.isRecording || widget.voiceSnapshot.isFinalizing,
      hasDraftOrContext: hasDraft,
      isFocused: widget.isFocused,
      isRunning: widget.isRunning,
    );
  }

  void _onTextChanged() {
    final nextHasText = widget.textController.text.trim().isNotEmpty;
    if (nextHasText != _hasTextDraft) {
      setState(() {
        _hasTextDraft = nextHasText;
        _lastState = _resolveCurrentState();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _deformController = AnimationController.unbounded(vsync: this, value: 0.0);
    _hasTextDraft = widget.textController.text.trim().isNotEmpty;
    _lastState = _resolveCurrentState();
    widget.textController.addListener(_onTextChanged);
  }

  void _runDeformSpring({
    required double start,
    required double velocity,
  }) {
    final epoch = ++_deformEpoch;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: start,
      end: 0.0,
      velocity: velocity,
      tolerance: _unitlessSpringTolerance,
    );
    unawaited(
      _deformController.animateWith(sim).whenComplete(() {
        if (!mounted || epoch != _deformEpoch) return;
        if (_deformController.value != 0.0) {
          _deformController.value = 0.0;
        }
      }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) &&
        (_deformController.isAnimating || _deformController.value != 0.0)) {
      _deformEpoch++;
      _deformController.stop();
      _deformController.value = 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant MorphingBubbleDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.textController, widget.textController)) {
      oldWidget.textController.removeListener(_onTextChanged);
      _hasTextDraft = widget.textController.text.trim().isNotEmpty;
      widget.textController.addListener(_onTextChanged);
    }
    final nextState = _resolveCurrentState();
    if (nextState != _lastState) {
      final wasRecording = _lastState == MorphDockState.recording;
      final isNowRecording = nextState == MorphDockState.recording;
      _lastState = nextState;

      if (!MediaQuery.disableAnimationsOf(context)) {
        if (isNowRecording && !wasRecording) {
          _runDeformSpring(start: -0.05, velocity: 1.85);
        } else if (wasRecording && !isNowRecording) {
          _runDeformSpring(start: 0.065, velocity: -1.7);
        }
      } else if (_deformController.isAnimating ||
          _deformController.value != 0.0) {
        _deformEpoch++;
        _deformController.stop();
        _deformController.value = 0.0;
      }
    }
  }

  @override
  void dispose() {
    widget.textController.removeListener(_onTextChanged);
    _deformController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final surface = widget.surface;
    final roomStyle = widget.roomStyle;
    final isRoomMode = widget.isRoomMode;
    final dockState = _resolveCurrentState();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final morphDuration = disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 260);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    final shellAccent = widget.shellMode == PdaComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final rms = dockState == MorphDockState.recording
        ? computeVoiceRmsLevel(widget.voiceSnapshot.livePeaks)
        : 0.0;
    final inCancel = widget.voiceSnapshot.inCancelZone;
    final inLock = widget.voiceSnapshot.inLockZone;

    final recordingAccent = inCancel
        ? colors.statusDanger
        : (inLock || widget.voiceSnapshot.isLocked)
        ? (isRoomMode ? roomStyle.accentWarm : colors.accentSecondary)
        : surface.accent;

    final bubbleRadius = switch (dockState) {
      MorphDockState.idle => BorderRadius.circular(999),
      MorphDockState.typing => BorderRadius.circular(24),
      MorphDockState.working => BorderRadius.circular(26),
      MorphDockState.recording => BorderRadius.circular(26),
    };

    final horizontalMargin = switch (dockState) {
      MorphDockState.idle => 22.0,
      MorphDockState.working => 14.0,
      MorphDockState.typing || MorphDockState.recording => 12.0,
    };

    final bubbleBg = switch (dockState) {
      MorphDockState.recording => Color.alphaBlend(
        recordingAccent.withValues(
          alpha: (context.isDark ? 0.09 : 0.06) + rms * 0.06,
        ),
        surface.cardSurface,
      ),
      _ when widget.inShellMode => Color.alphaBlend(
        shellAccent.withValues(alpha: context.isDark ? 0.09 : 0.05),
        surface.cardSurface,
      ),
      _ => surface.cardSurface,
    };

    final bubbleBorder = switch (dockState) {
      MorphDockState.recording => recordingAccent.withValues(
        alpha: (0.48 + rms * 0.40).clamp(0.48, 0.88),
      ),
      _ when widget.isDropTargetArmed => surface.accent,
      MorphDockState.working => surface.accent.withValues(alpha: 0.42),
      MorphDockState.typing when widget.inShellMode => shellAccent.withValues(
        alpha: 0.82,
      ),
      MorphDockState.typing when widget.steerSelected => colors.accentPrimary,
      MorphDockState.typing when widget.isFocused => surface.accent.withValues(
        alpha: isRoomMode ? 0.58 : 0.70,
      ),
      _ => surface.hairlineBorder,
    };

    final bubbleElevation = switch (dockState) {
      MorphDockState.recording => 12.0 + rms * 3.0,
      _ when widget.isDropTargetArmed => 14.0,
      MorphDockState.typing => 11.0,
      MorphDockState.working => 10.0,
      MorphDockState.idle => 10.0,
    };

    final showSendOrb =
        dockState == MorphDockState.typing ||
        !isRoomMode ||
        widget.inShellMode ||
        widget.inSideBranch;
    final showStopOrb =
        widget.isRunning && dockState != MorphDockState.recording;

    final bubbleContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.isDropTargetArmed && dockState != MorphDockState.recording)
          Container(
            key: const ValueKey<String>('composer-magnetic-lip-hint'),
            margin: const EdgeInsets.fromLTRB(10, 2, 10, 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: surface.accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: surface.accent.withValues(alpha: 0.55)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.south_rounded,
                  size: 12,
                  color: surface.accent,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    widget.dropTargetHint ?? 'DROP TO ATTACH',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(
                      surface.accent,
                      size: SkyIslandTokens.textMicro,
                      weight: FontWeight.w700,
                      letterSpacing: SkyIslandTokens.letterSpacingKicker,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (dockState == MorphDockState.recording)
          _MorphRecordingHeader(
            key: const ValueKey<String>('morph-dock-recording-panel'),
            snapshot: widget.voiceSnapshot,
            surface: surface,
            accent: recordingAccent,
            isRoomMode: isRoomMode,
            roomStyle: roomStyle,
            rmsLevel: rms,
          ),
        if (dockState == MorphDockState.recording &&
            widget.voiceSnapshot.isLocked)
          _MorphLockedActionRow(
            snapshot: widget.voiceSnapshot,
            surface: surface,
            accent: recordingAccent,
            onCancel: widget.onVoiceCancel,
            onSend: widget.onVoiceSend,
          )
        else
          _buildBottomRow(
            context,
            dockState: dockState,
            colors: colors,
            surface: surface,
            roomStyle: roomStyle,
            isRoomMode: isRoomMode,
            shellAccent: shellAccent,
            recordingAccent: recordingAccent,
            rms: rms,
            showSendOrb: showSendOrb,
            showStopOrb: showStopOrb,
            morphDuration: morphDuration,
          ),
      ],
    );

    final island = FloatingIsland(
      key: const ValueKey<String>('morphing-bubble-dock'),
      borderRadius: bubbleRadius,
      padding: EdgeInsets.fromLTRB(
        dockState == MorphDockState.recording ? 12 : 6,
        dockState == MorphDockState.recording ? 10 : 5,
        dockState == MorphDockState.recording ? 12 : 6,
        dockState == MorphDockState.recording ? 10 : 5,
      ),
      elevation: bubbleElevation,
      duration: morphDuration,
      curve: Curves.easeOutCubic,
      backgroundColor: bubbleBg,
      borderColor: bubbleBorder,
      child: disableAnimations
          ? bubbleContent
          : AnimatedSize(
              duration: morphDuration,
              curve: Curves.easeOutCubic,
              alignment: Alignment.bottomCenter,
              child: bubbleContent,
            ),
    );

    final deformedIsland = RepaintBoundary(
      child: AnimatedBuilder(
        animation: _deformController,
        child: island,
        builder: (context, child) {
          final v = disableAnimations ? 0.0 : _deformController.value;
          final rmsBreath =
              (!disableAnimations && dockState == MorphDockState.recording)
              ? rms * 0.014
              : 0.0;
          final Matrix4 matrix;
          if (v.abs() <= 0.002 && rmsBreath <= 0.001) {
            matrix = Matrix4.identity();
          } else {
            final scale = v >= 0
                ? LiquidSpringPhysics.squashAndStretch(v * 6.0)
                : (
                    scaleX: (1.0 - v * 0.35).clamp(0.95, 1.04),
                    scaleY: (1.0 + v * 0.45).clamp(0.95, 1.05),
                  );
            matrix = Matrix4.diagonal3Values(
              (scale.scaleX + rmsBreath).clamp(0.94, 1.06),
              (scale.scaleY + rmsBreath).clamp(0.94, 1.06),
              1.0,
            );
          }
          // Keep Transform unconditionally in the tree so entering/exiting
          // recording deformation never remounts FloatingIsland or drops the
          // active press-and-hold voice Listener RenderObject.
          return Transform(
            alignment: Alignment.bottomCenter,
            transform: matrix,
            child: child,
          );
        },
      ),
    );

    return _DockHeightReporter(
      onHeightChanged: widget.onHeightChanged,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          // Soft bottom fade scrim dissolving the timeline behind the bubble.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      surface.paperBackground.withValues(alpha: 0.0),
                      surface.paperBackground.withValues(alpha: 0.84),
                      surface.paperBackground.withValues(alpha: 0.98),
                    ],
                    stops: const <double>[0.0, 0.42, 1.0],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: 16, bottom: bottomInset + 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final slot in widget.topAccessorySlots) slot,
                if (disableAnimations)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
                    child: deformedIsland,
                  )
                else
                  AnimatedPadding(
                    duration: morphDuration,
                    curve: Curves.easeOutCubic,
                    padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
                    child: deformedIsland,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomRow(
    BuildContext context, {
    required MorphDockState dockState,
    required PolyglotColors colors,
    required PolyglotSurfaceTheme surface,
    required RoomStyle roomStyle,
    required bool isRoomMode,
    required Color shellAccent,
    required Color recordingAccent,
    required double rms,
    required bool showSendOrb,
    required bool showStopOrb,
    required Duration morphDuration,
  }) {
    final isHoldRecording = dockState == MorphDockState.recording;
    final sendBg = widget.inShellMode ? shellAccent : surface.accent;
    final sendFg = widget.inShellMode
        ? colors.accentOnPrimary
        : surface.onAccent;

    return Row(
      key: const ValueKey<String>('morph-dock-bottom-row'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (isHoldRecording)
          Expanded(
            key: const ValueKey<String>('morph-dock-hold-cues-slot'),
            child: _MorphHoldGestureCues(
              snapshot: widget.voiceSnapshot,
              surface: surface,
              accent: recordingAccent,
              onTapLock: widget.onVoiceLockHandsFree,
            ),
          )
        else ...[
          if (widget.inShellMode)
            Padding(
              key: const ValueKey<String>('morph-dock-shell-prefix-slot'),
              padding: const EdgeInsets.fromLTRB(8, 0, 6, 10),
              child: Text(
                widget.shellMode == PdaComposerShellMode.localOnly
                    ? '!! \$'
                    : '! \$',
                key: const ValueKey<String>('composer-shell-prefix-badge'),
                style: PolyglotTypography.mono(
                  shellAccent,
                  size: 13,
                  weight: FontWeight.w700,
                ),
              ),
            )
          else if (!widget.inSideBranch)
            Padding(
              key: const ValueKey<String>('morph-dock-attach-slot'),
              padding: const EdgeInsets.only(right: 2),
              child: Semantics(
                button: true,
                label: 'Attach photos or files',
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    key: const ValueKey<String>('chat-attach-button'),
                    tooltip: 'Attach photos or files',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: widget.hasPendingAttachments
                          ? surface.accent.withValues(alpha: 0.14)
                          : Colors.transparent,
                      foregroundColor: widget.hasPendingAttachments
                          ? surface.accent
                          : surface.inkSecondary,
                    ),
                    onPressed: (widget.isPickingAttachment || widget.isSending)
                        ? null
                        : widget.onPickAttachment,
                    icon: widget.isPickingAttachment
                        ? SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: surface.accent,
                            ),
                          )
                        : const Icon(Icons.add_rounded, size: 20),
                  ),
                ),
              ),
            )
          else
            const SizedBox(width: 10),
          if (dockState == MorphDockState.working)
            Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 18),
              child: StatusDot(
                color: surface.accent,
                size: 6,
                pulsing: morphDuration != Duration.zero,
                glow: true,
              ),
            ),
          Expanded(
            child: Semantics(
              textField: true,
              label: 'Message input',
              child: TextField(
                key: const ValueKey<String>('morph-dock-text-field'),
                controller: widget.textController,
                focusNode: widget.focusNode,
                cursorColor: isRoomMode ? roomStyle.accentWarm : null,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                style:
                    (widget.inShellMode
                            ? PolyglotTypography.mono(
                                surface.inkPrimary,
                                size: 13.5,
                              )
                            : PolyglotTypography.body(
                                surface.inkPrimary,
                                size: 14,
                              ))
                        .copyWith(height: 1.45),
                decoration: InputDecoration(
                  hintText: widget.hintText,
                  hintMaxLines: 1,
                  hintStyle: PolyglotTypography.body(
                    surface.inkMuted,
                    size: 13.5,
                  ).copyWith(height: 1.45),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
          ),
        ],
        if (!isHoldRecording &&
            !widget.inShellMode &&
            !widget.inSideBranch &&
            widget.singularitySlot != null)
          widget.singularitySlot!,
        if (showStopOrb) ...[
          const SizedBox(
            key: ValueKey<String>('morph-dock-stop-spacer'),
            width: 2,
          ),
          Semantics(
            key: const ValueKey<String>('morph-dock-stop-orb-slot'),
            button: true,
            label: 'Stop turn',
            child: Tooltip(
              message: 'Stop turn',
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    child: InkWell(
                      key: const ValueKey<String>('morph-dock-stop-button'),
                      customBorder: const CircleBorder(),
                      onTap: widget.onStop,
                      child: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: colors.statusDanger.withValues(alpha: 0.14),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: colors.statusDanger.withValues(alpha: 0.42),
                          ),
                        ),
                        child: Icon(
                          Icons.stop_rounded,
                          size: 18,
                          color: colors.statusDanger,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
        if (!widget.inShellMode && !widget.inSideBranch) ...[
          const SizedBox(
            key: ValueKey<String>('morph-dock-voice-spacer'),
            width: 2,
          ),
          _buildVoiceOrb(
            colors: colors,
            surface: surface,
            isRoomMode: isRoomMode,
            dockState: dockState,
            recordingAccent: recordingAccent,
            rms: rms,
            morphDuration: morphDuration,
          ),
        ],
        if (!isHoldRecording && showSendOrb) ...[
          const SizedBox(
            key: ValueKey<String>('morph-dock-send-spacer'),
            width: 2,
          ),
          Semantics(
            key: const ValueKey<String>('morph-dock-send-orb-slot'),
            button: true,
            label: widget.inShellMode
                ? 'Run shell command'
                : widget.steerSelected
                ? 'Steer turn'
                : widget.isRunning
                ? 'Queue prompt'
                : 'Send message',
            child: Tooltip(
              message: widget.inShellMode
                  ? 'Run shell command'
                  : widget.steerSelected
                  ? 'Steer turn'
                  : widget.isRunning
                  ? 'Queue prompt'
                  : 'Send',
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    child: InkWell(
                      key: const ValueKey<String>('morph-dock-send-button'),
                      customBorder: const CircleBorder(),
                      onTap: widget.isSending ? null : widget.onSend,
                      child: AnimatedContainer(
                        duration: morphDuration,
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: sendBg,
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: widget.isSending
                              ? SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: sendFg,
                                  ),
                                )
                              : Icon(
                                  widget.inShellMode
                                      ? Icons.play_arrow_rounded
                                      : widget.steerSelected
                                      ? Icons.bolt_rounded
                                      : widget.isRunning
                                      ? Icons.playlist_add_rounded
                                      : Icons.arrow_upward_rounded,
                                  size: 18,
                                  color: sendFg,
                                ),
                        ),
                      ),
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

  Widget _buildVoiceOrb({
    required PolyglotColors colors,
    required PolyglotSurfaceTheme surface,
    required bool isRoomMode,
    required MorphDockState dockState,
    required Color recordingAccent,
    required double rms,
    required Duration morphDuration,
  }) {
    final active = widget.voiceSnapshot.isRecording;
    final isAccentCapsuleOrb =
        dockState == MorphDockState.idle && isRoomMode && !active;

    final bg = active
        ? recordingAccent
        : isAccentCapsuleOrb
        ? surface.accent
        : (widget.isVoiceLiveSttReady
              ? surface.accent.withValues(alpha: 0.14)
              : Colors.transparent);
    final fg = active || isAccentCapsuleOrb
        ? surface.onAccent
        : (widget.isVoiceLiveSttReady ? surface.accent : surface.inkSecondary);
    final orbSize = active ? (39.0 + rms * 3.0).clamp(39.0, 42.0) : 38.0;

    return Semantics(
      key: const ValueKey<String>('morph-dock-voice-orb-slot'),
      button: true,
      label: 'Hold to record voice message',
      child: Listener(
        key: const ValueKey<String>('chat-voice-mic-button'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: widget.onVoicePointerDown,
        onPointerMove: widget.onVoicePointerMove,
        onPointerUp: widget.onVoicePointerUp,
        onPointerCancel: widget.onVoicePointerCancel,
        child: Tooltip(
          message: 'Hold to talk · Slide up to lock · Slide left to cancel',
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: morphDuration == Duration.zero
                    ? Duration.zero
                    : const Duration(milliseconds: 110),
                width: orbSize,
                height: orbSize,
                decoration: BoxDecoration(
                  color: bg,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  active || isAccentCapsuleOrb
                      ? Icons.mic_rounded
                      : Icons.mic_none_rounded,
                  size: 19.5,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
