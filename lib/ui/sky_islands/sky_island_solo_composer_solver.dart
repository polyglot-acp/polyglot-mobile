import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'sky_island_tokens.dart';

/// Top-level visual & interaction mode for [SkyIslandSoloComposer].
enum SoloComposerMode {
  /// Resting lone translucent island (empty, unfocused, idle).
  idle,

  /// Focused or carrying draft text, staged attachments, staged voice, or context.
  typing,

  /// Active press-and-hold living acoustic ribbon voice recorder.
  recording,

  /// Hands-free locked acoustic ribbon (swipe right send, left cancel, tap/up stage).
  handsFree,
}

/// Active physical compass gesture axis locked on the lone island.
enum SoloComposerAxis {
  none,
  rightSend,
  rightCloseAttach,
  leftAttach,
  upDraftLift,
  downCloseAttach,
  voiceHold,
  handsFreeDrag,
}

/// 2-stage mechanical detent state for rightward Envelope Launch swipe.
enum SoloComposerSendStage {
  none,

  /// Stage 1: Send (when idle) or Queue into 1D Queue Rail (when running).
  sendOrQueue,

  /// Stage 2 (deep swipe past resistance wall while running): Steer active turn.
  steer,
}

/// Gesture action previewed while dragging the hands-free acoustic ribbon.
enum SoloComposerHandsFreeAction {
  none,
  send,
  cancel,
  stage,
}

/// Immutable 120Hz pose snapshot emitted through a [ValueNotifier] so pointer
/// movement never rebuilds `ChatScreen` or outer layout trees.
@immutable
final class SoloComposerGesturePose {
  const SoloComposerGesturePose({
    this.axis = SoloComposerAxis.none,
    this.translateX = 0.0,
    this.translateY = 0.0,
    this.sendStage = SoloComposerSendStage.none,
    this.sendProgress = 0.0,
    this.steerProgress = 0.0,
    this.attachProgress = 0.0,
    this.draftLiftProgress = 0.0,
    this.hoveredAttachIndex,
    this.voiceCancelProgress = 0.0,
    this.voiceLockProgress = 0.0,
    this.handsFreeAction = SoloComposerHandsFreeAction.none,
  });

  static const SoloComposerGesturePose idle = SoloComposerGesturePose();

  final SoloComposerAxis axis;
  final double translateX;
  final double translateY;
  final SoloComposerSendStage sendStage;
  final double sendProgress;
  final double steerProgress;
  final double attachProgress;
  final double draftLiftProgress;
  final int? hoveredAttachIndex;
  final double voiceCancelProgress;
  final double voiceLockProgress;
  final SoloComposerHandsFreeAction handsFreeAction;

  bool get isDragging => axis != SoloComposerAxis.none;
}

/// Pure deterministic solver for the Solo Translucent Composer's 4-way
/// physical compass, border long-press zone, and 2-stage Queue/Steer detent.
abstract final class SoloComposerCompassSolver {
  /// Resolves the canonical [SoloComposerMode].
  static SoloComposerMode resolveMode({
    required bool isRecording,
    required bool isHandsFree,
    required bool hasDraftOrContext,
    required bool isFocused,
  }) {
    if (isRecording) {
      return isHandsFree
          ? SoloComposerMode.handsFree
          : SoloComposerMode.recording;
    }
    if (isFocused || hasDraftOrContext) {
      return SoloComposerMode.typing;
    }
    return SoloComposerMode.idle;
  }

  /// Returns `true` when [localPos] inside [boxSize] qualifies to arm the
  /// `160ms` border long-press voice recorder.
  ///
  /// - When empty & unfocused: anywhere on the lone island (blind single-thumb).
  /// - When focused or typing: strictly within the outer `12dp` perimeter rim so
  ///   inner long-press remains 100% native Paste / TextSelection.
  static bool isInVoiceTriggerZone({
    required Offset localPos,
    required Size boxSize,
    required bool isEmptyAndUnfocused,
  }) {
    if (boxSize.width <= 0.0 || boxSize.height <= 0.0) return false;
    if (localPos.dx < 0.0 ||
        localPos.dx > boxSize.width ||
        localPos.dy < 0.0 ||
        localPos.dy > boxSize.height) {
      return false;
    }
    if (isEmptyAndUnfocused) return true;
    const rim = SkyIslandTokens.composerRimTriggerBand;
    return localPos.dx <= rim ||
        localPos.dx >= boxSize.width - rim ||
        localPos.dy <= rim ||
        localPos.dy >= boxSize.height - rim;
  }

  /// Horizontal compass swipes (`→` / `←`) are suppressed only when a
  /// non-collapsed text selection range is active.
  static bool canStartHorizontalSwipe(TextSelection selection) =>
      !(selection.isValid && !selection.isCollapsed);

  /// Upward continuous draft lift requires non-empty draft text at the top of
  /// scroll (`textScrollOffset <= 0.5`). When a multiline draft overflows
  /// (`maxScrollExtent > 0.5`), inner upward drags scroll the field downward
  /// cleanly while outer-rim drags (`startedOnRim == true`) still lift the
  /// draft off the island.
  static bool canStartUpwardDraftLift({
    required bool hasDraft,
    required double textScrollOffset,
    double maxScrollExtent = 0.0,
    bool startedOnRim = false,
  }) {
    if (!hasDraft || textScrollOffset > 0.5) return false;
    if (maxScrollExtent > 0.5 && !startedOnRim) return false;
    return true;
  }

  /// Locks a 4-way compass direction once displacement passes engage threshold.
  static SoloComposerAxis resolveDirection(
    Offset delta, {
    required bool allowRight,
    required bool allowLeft,
    required bool allowUp,
    bool allowRightCloseAttach = false,
    bool allowDownCloseAttach = false,
  }) {
    final absX = delta.dx.abs();
    final absY = delta.dy.abs();
    if (absX >= SkyIslandTokens.composerSwipeEngagePx &&
        absX > SkyIslandTokens.composerSwipeHorizontalRatio * absY) {
      if (delta.dx > 0.0) {
        if (allowRightCloseAttach) return SoloComposerAxis.rightCloseAttach;
        if (allowRight) return SoloComposerAxis.rightSend;
      }
      if (delta.dx < 0.0 && allowLeft) return SoloComposerAxis.leftAttach;
      return SoloComposerAxis.none;
    }
    if (allowUp &&
        delta.dy <= -SkyIslandTokens.composerSwipeEngagePx &&
        absY > SkyIslandTokens.composerSwipeUpRatio * absX) {
      return SoloComposerAxis.upDraftLift;
    }
    if (allowDownCloseAttach &&
        delta.dy >= SkyIslandTokens.composerSwipeEngagePx &&
        absY > SkyIslandTokens.composerSwipeUpRatio * absX) {
      return SoloComposerAxis.downCloseAttach;
    }
    return SoloComposerAxis.none;
  }

  /// Evaluates rightward Envelope Launch swipe with 2-stage mechanical detent
  /// when [isRunning] is `true` (Stage 1: Queue, Stage 2 past `1.85x`
  /// resistance wall & below ballistic flick cap: Steer).
  static SoloComposerGesturePose evaluateRightSwipe({
    required double rawDx,
    required bool isRunning,
    required double flickSpeedPxPerSec,
    required SoloComposerSendStage previousStage,
  }) {
    final dx = math.max(0.0, rawDx);
    const stage1 = SkyIslandTokens.composerSendThresholdPx;
    const stage2 = SkyIslandTokens.composerSteerThresholdPx;

    final sendProgress = (dx / stage1).clamp(0.0, 1.0);
    if (!isRunning) {
      final tx = dx <= stage1
          ? dx * 0.62
          : math.min(stage1 * 0.62 + (dx - stage1) * 0.22, 58.0);
      final stage = dx >= stage1
          ? SoloComposerSendStage.sendOrQueue
          : SoloComposerSendStage.none;
      return SoloComposerGesturePose(
        axis: SoloComposerAxis.rightSend,
        translateX: tx,
        sendStage: stage,
        sendProgress: sendProgress,
      );
    }

    // Running turn: Stage-1 Queue -> taut 1.85x resistance wall -> Stage-2 Steer.
    // Stage-2 requires `1.85x` the Stage-1->Stage-2 virtual span in finger travel
    // (`56 * 1.85 = 103.6dp` past Stage-1, mirroring `SkyArcDialSolver`).
    final pastStage1 = math.max(0.0, dx - stage1);
    final resistantExtra = pastStage1 / SkyIslandTokens.composerSteerResistance;
    final virtualSteerSpan = math.max(1.0, stage2 - stage1);
    final requiredFingerExtra =
        virtualSteerSpan * SkyIslandTokens.composerSteerResistance;
    final steerProgress = (pastStage1 / requiredFingerExtra).clamp(0.0, 1.0);
    final steerUnlockDx = stage1 + requiredFingerExtra;

    final bool withinFlickCap =
        previousStage == SoloComposerSendStage.steer ||
        flickSpeedPxPerSec <= SkyIslandTokens.arcStage2FlickSpeedCapPxPerSec;
    final double steerThreshold =
        previousStage == SoloComposerSendStage.steer
        ? steerUnlockDx - 12.0
        : steerUnlockDx;

    final SoloComposerSendStage stage;
    if (dx >= steerThreshold && withinFlickCap) {
      stage = SoloComposerSendStage.steer;
    } else if (dx >= stage1) {
      stage = SoloComposerSendStage.sendOrQueue;
    } else {
      stage = SoloComposerSendStage.none;
    }

    final tx = dx <= stage1
        ? dx * 0.58
        : math.min(stage1 * 0.58 + resistantExtra * 0.62, 68.0);

    return SoloComposerGesturePose(
      axis: SoloComposerAxis.rightSend,
      translateX: tx,
      sendStage: stage,
      sendProgress: sendProgress,
      steerProgress: steerProgress,
    );
  }

  /// Evaluates leftward swipe to bloom the 3-shard attachment micro-constellation.
  static SoloComposerGesturePose evaluateLeftAttach({
    required double rawDx,
    required bool alreadyOpen,
    int? hoveredAttachIndex,
  }) {
    final leftPull = math.max(0.0, -rawDx);
    final progress = alreadyOpen
        ? 1.0
        : (leftPull / SkyIslandTokens.composerAttachThresholdPx).clamp(
            0.0,
            1.0,
          );
    final tx = -math.min(leftPull * 0.36, 26.0);
    return SoloComposerGesturePose(
      axis: SoloComposerAxis.leftAttach,
      translateX: tx,
      attachProgress: progress,
      hoveredAttachIndex: hoveredAttachIndex,
    );
  }

  /// Evaluates rightward inverse swipe to dismiss the open attachment
  /// constellation when the composer text is empty.
  static SoloComposerGesturePose evaluateRightCloseAttach({
    required double rawDx,
  }) {
    final pull = math.max(0.0, rawDx);
    final progress = (pull / SkyIslandTokens.composerAttachThresholdPx).clamp(
      0.0,
      1.0,
    );
    return SoloComposerGesturePose(
      axis: SoloComposerAxis.rightCloseAttach,
      translateX: math.min(pull * 0.36, 20.0),
      attachProgress: progress,
    );
  }

  /// Evaluates downward inverse swipe to dismiss the open attachment
  /// constellation.
  static SoloComposerGesturePose evaluateDownCloseAttach({
    required double rawDy,
  }) {
    final pull = math.max(0.0, rawDy);
    final progress = (pull / SkyIslandTokens.composerAttachThresholdPx).clamp(
      0.0,
      1.0,
    );
    return SoloComposerGesturePose(
      axis: SoloComposerAxis.downCloseAttach,
      translateY: math.min(pull * 0.36, 18.0),
      attachProgress: progress,
    );
  }

  /// Evaluates upward pull before continuous handoff into `SkyIslandsStageController`.
  static SoloComposerGesturePose evaluateUpDraftLift({required double rawDy}) {
    final lift = math.max(0.0, -rawDy);
    final progress = (lift / SkyIslandTokens.composerDraftLiftThresholdPx)
        .clamp(0.0, 1.0);
    return SoloComposerGesturePose(
      axis: SoloComposerAxis.upDraftLift,
      translateY: -math.min(lift * 0.55, 28.0),
      draftLiftProgress: progress,
    );
  }

  /// Evaluates continuous hold-recording finger displacement (`←` cancel, `↑` lock).
  static SoloComposerGesturePose evaluateVoiceHold(Offset delta) {
    final cancelPull = math.max(0.0, -delta.dx);
    final lockPull = math.max(0.0, -delta.dy);
    final cancelProg =
        (cancelPull / SkyIslandTokens.composerVoiceCancelThresholdPx).clamp(
          0.0,
          1.0,
        );
    final lockProg = cancelProg >= 0.65
        ? 0.0
        : (lockPull / SkyIslandTokens.composerVoiceLockThresholdPx).clamp(
            0.0,
            1.0,
          );
    return SoloComposerGesturePose(
      axis: SoloComposerAxis.voiceHold,
      translateX: -math.min(cancelPull * 0.28, 22.0),
      translateY: cancelProg >= 0.65 ? 0.0 : -math.min(lockPull * 0.24, 16.0),
      voiceCancelProgress: cancelProg,
      voiceLockProgress: lockProg,
    );
  }

  /// Evaluates swipe gestures on the hands-free acoustic ribbon:
  /// - Swipe Right (`→`): send immediately
  /// - Swipe Left (`←`): cancel/discard
  /// - Swipe Up (`↑`): stop & stage as floating Voice Capsule Chip
  static SoloComposerGesturePose evaluateHandsFreeDrag(Offset delta) {
    final absX = delta.dx.abs();
    final absY = delta.dy.abs();
    if (absX >= absY) {
      if (delta.dx > 0.0) {
        final prog =
            (delta.dx / SkyIslandTokens.composerVoiceSendThresholdPx).clamp(
              0.0,
              1.0,
            );
        return SoloComposerGesturePose(
          axis: SoloComposerAxis.handsFreeDrag,
          translateX: math.min(delta.dx * 0.52, 46.0),
          sendProgress: prog,
          handsFreeAction: prog >= 1.0
              ? SoloComposerHandsFreeAction.send
              : SoloComposerHandsFreeAction.none,
        );
      }
      final leftPull = -delta.dx;
      final prog =
          (leftPull / SkyIslandTokens.composerVoiceCancelThresholdPx).clamp(
            0.0,
            1.0,
          );
      return SoloComposerGesturePose(
        axis: SoloComposerAxis.handsFreeDrag,
        translateX: -math.min(leftPull * 0.44, 38.0),
        voiceCancelProgress: prog,
        handsFreeAction: prog >= 1.0
            ? SoloComposerHandsFreeAction.cancel
            : SoloComposerHandsFreeAction.none,
      );
    }
    if (delta.dy < 0.0) {
      final upPull = -delta.dy;
      final prog = (upPull / SkyIslandTokens.composerDraftLiftThresholdPx)
          .clamp(0.0, 1.0);
      return SoloComposerGesturePose(
        axis: SoloComposerAxis.handsFreeDrag,
        translateY: -math.min(upPull * 0.45, 24.0),
        draftLiftProgress: prog,
        handsFreeAction: prog >= 1.0
            ? SoloComposerHandsFreeAction.stage
            : SoloComposerHandsFreeAction.none,
      );
    }
    return const SoloComposerGesturePose(axis: SoloComposerAxis.handsFreeDrag);
  }

  /// Resolves zero-lift glide-release hit index against rendered shard rects.
  static int? resolveHoveredAttachIndex({
    required Offset globalPosition,
    required List<Rect?> shardRects,
  }) {
    const slop = 10.0;
    for (var i = 0; i < shardRects.length; i++) {
      final rect = shardRects[i];
      if (rect == null) continue;
      if (rect.inflate(slop).contains(globalPosition)) {
        return i;
      }
    }
    return null;
  }

  /// Smooth normalized `[0.0, 1.0]` live RMS level from recent `livePeaks`.
  static double computeVoiceRmsLevel(List<int> livePeaks) {
    if (livePeaks.isEmpty) return 0.0;
    final start = math.max(0, livePeaks.length - 4);
    var sum = 0.0;
    for (var i = start; i < livePeaks.length; i++) {
      sum += livePeaks[i].clamp(0, 100) / 100.0;
    }
    return (sum / (livePeaks.length - start)).clamp(0.0, 1.0);
  }

  /// Formats [elapsedMs] into quiet two-digit `mm:ss` corner timer (`00:07`).
  static String formatVoiceRibbonTimer(int elapsedMs) {
    final totalSeconds = (elapsedMs / 1000).round().clamp(0, 86400);
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }
}
