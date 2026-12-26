import 'package:material_ui/material_ui.dart';

import '../sky_islands/sky_island_solo_composer_solver.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';

/// Locked pointer gesture axis on the Solo Translucent Home Omnibar.
enum HomeOmnibarAxis {
  none,
  rightSend,
  rightExitSearch,
  downExitSearch,
  leftSearch,
  upTarget,
  downCloseTarget,
  voiceHold,
  handsFreeDrag,
}

/// Pure, immutable live gesture pose for zero-rebuild 120Hz Home Omnibar
/// transforms and dynamic rim painting.
@immutable
final class HomeOmnibarGesturePose {
  const HomeOmnibarGesturePose({
    this.axis = HomeOmnibarAxis.none,
    this.translateX = 0.0,
    this.translateY = 0.0,
    this.sendProgress = 0.0,
    this.searchProgress = 0.0,
    this.targetProgress = 0.0,
    this.voiceCancelProgress = 0.0,
    this.handsFreeAction = SoloComposerHandsFreeAction.none,
  });

  static const HomeOmnibarGesturePose idle = HomeOmnibarGesturePose();

  final HomeOmnibarAxis axis;
  final double translateX;
  final double translateY;
  final double sendProgress;
  final double searchProgress;
  final double targetProgress;
  final double voiceCancelProgress;
  final SoloComposerHandsFreeAction handsFreeAction;

  bool get isDragging => axis != HomeOmnibarAxis.none;
}

/// Deterministic compass solver for the Solo Translucent Home Omnibar.
abstract final class HomeOmnibarCompassSolver {
  static const double searchMorphThresholdPx = 44.0;
  static const double targetBloomThresholdPx = 38.0;
  static const double sendThresholdPx = SkyIslandTokens.composerSendThresholdPx;

  /// Guards upward Target Constellation bloom on multiline drafts so inner
  /// upward drags scroll overflowing text cleanly, while single-line drafts
  /// and outer-rim drags (`startedOnRim == true`) still bloom the Target
  /// Constellation.
  static bool canStartUpwardTarget({
    required double textScrollOffset,
    double maxScrollExtent = 0.0,
    bool startedOnRim = false,
  }) {
    if (startedOnRim) return true;
    if (textScrollOffset > 0.5 || maxScrollExtent > 0.5) return false;
    return true;
  }

  /// Locks a 4-way compass axis (`→` send or exit search, `←` inline search
  /// morph, `↑` Target Constellation bloom, `↓` inverse close target or exit
  /// search) once the pointer passes [SkyIslandTokens.composerSwipeEngagePx].
  static HomeOmnibarAxis resolveDirection(
    Offset delta, {
    required bool isSearchMode,
    required bool allowRightSend,
    required bool allowLeftSearch,
    required bool allowUpTarget,
    bool allowDownCloseTarget = false,
    bool allowDownExitSearch = false,
  }) {
    final absDx = delta.dx.abs();
    final absDy = delta.dy.abs();
    if (delta.distance < SkyIslandTokens.composerSwipeEngagePx) {
      return HomeOmnibarAxis.none;
    }

    if (delta.dx > 0.0 &&
        absDx >= absDy * SkyIslandTokens.composerSwipeHorizontalRatio) {
      if (isSearchMode) return HomeOmnibarAxis.rightExitSearch;
      if (allowRightSend) return HomeOmnibarAxis.rightSend;
    }
    if (delta.dx < 0.0 &&
        allowLeftSearch &&
        !isSearchMode &&
        absDx >= absDy * SkyIslandTokens.composerSwipeHorizontalRatio) {
      return HomeOmnibarAxis.leftSearch;
    }
    if (delta.dy < 0.0 &&
        allowUpTarget &&
        !isSearchMode &&
        absDy >= absDx * SkyIslandTokens.composerSwipeUpRatio) {
      return HomeOmnibarAxis.upTarget;
    }
    if (delta.dy > 0.0 &&
        absDy >= absDx * SkyIslandTokens.composerSwipeUpRatio) {
      if (isSearchMode && allowDownExitSearch) {
        return HomeOmnibarAxis.downExitSearch;
      }
      if (!isSearchMode && allowDownCloseTarget) {
        return HomeOmnibarAxis.downCloseTarget;
      }
    }
    return HomeOmnibarAxis.none;
  }

  /// Evaluates rightward swipe-to-send in Omnibar mode.
  static HomeOmnibarGesturePose evaluateRightSend({required double rawDx}) {
    final positiveDx = rawDx.clamp(0.0, 220.0);
    final progress = (positiveDx / sendThresholdPx).clamp(0.0, 1.0);
    final tx = LiquidSpringPhysics.rubberBand(
      positiveDx,
      maxPull: 22.0,
      resistance: 56.0,
    );
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.rightSend,
      translateX: tx,
      sendProgress: progress,
    );
  }

  /// Evaluates rightward swipe to return from inline Search mode to Omnibar.
  static HomeOmnibarGesturePose evaluateRightExitSearch({
    required double rawDx,
  }) {
    final positiveDx = rawDx.clamp(0.0, 200.0);
    final progress = (positiveDx / searchMorphThresholdPx).clamp(0.0, 1.0);
    final tx = LiquidSpringPhysics.rubberBand(
      positiveDx,
      maxPull: 18.0,
      resistance: 52.0,
    );
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.rightExitSearch,
      translateX: tx,
      searchProgress: progress,
    );
  }

  /// Evaluates leftward swipe to morph inline into live session Search filter.
  static HomeOmnibarGesturePose evaluateLeftSearch({required double rawDx}) {
    final leftDist = (-rawDx).clamp(0.0, 200.0);
    final progress = (leftDist / searchMorphThresholdPx).clamp(0.0, 1.0);
    final tx = -LiquidSpringPhysics.rubberBand(
      leftDist,
      maxPull: 18.0,
      resistance: 52.0,
    );
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.leftSearch,
      translateX: tx,
      searchProgress: progress,
    );
  }

  /// Evaluates downward swipe to exit inline Search mode back to Omnibar.
  static HomeOmnibarGesturePose evaluateDownExitSearch({
    required double rawDy,
  }) {
    final downDist = rawDy.clamp(0.0, 200.0);
    final progress = (downDist / searchMorphThresholdPx).clamp(0.0, 1.0);
    final ty = LiquidSpringPhysics.rubberBand(
      downDist,
      maxPull: 16.0,
      resistance: 48.0,
    );
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.downExitSearch,
      translateY: ty,
      searchProgress: progress,
    );
  }

  /// Evaluates upward swipe to bloom Target Constellation in open sky.
  static HomeOmnibarGesturePose evaluateUpTarget({required double rawDy}) {
    final upDist = (-rawDy).clamp(0.0, 180.0);
    final progress = (upDist / targetBloomThresholdPx).clamp(0.0, 1.0);
    final ty = -LiquidSpringPhysics.rubberBand(
      upDist,
      maxPull: 16.0,
      resistance: 48.0,
    );
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.upTarget,
      translateY: ty,
      targetProgress: progress,
    );
  }

  /// Evaluates downward inverse swipe to close open Target Constellation.
  static HomeOmnibarGesturePose evaluateDownCloseTarget({
    required double rawDy,
  }) {
    final downDist = rawDy.clamp(0.0, 180.0);
    final progress = (downDist / targetBloomThresholdPx).clamp(0.0, 1.0);
    final ty = LiquidSpringPhysics.rubberBand(
      downDist,
      maxPull: 16.0,
      resistance: 48.0,
    );
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.downCloseTarget,
      translateY: ty,
      targetProgress: progress,
    );
  }

  /// Evaluates live hold-voice slide pose (reuses Solo Composer thresholds).
  static HomeOmnibarGesturePose evaluateVoiceHold(Offset delta) {
    final soloPose = SoloComposerCompassSolver.evaluateVoiceHold(delta);
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.voiceHold,
      translateX: soloPose.translateX,
      translateY: soloPose.translateY,
      voiceCancelProgress: soloPose.voiceCancelProgress,
    );
  }

  /// Evaluates hands-free voice ribbon drag pose.
  static HomeOmnibarGesturePose evaluateHandsFreeDrag(Offset delta) {
    final soloPose = SoloComposerCompassSolver.evaluateHandsFreeDrag(delta);
    return HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.handsFreeDrag,
      translateX: soloPose.translateX,
      translateY: soloPose.translateY,
      sendProgress: soloPose.sendProgress,
      voiceCancelProgress: soloPose.voiceCancelProgress,
      handsFreeAction: soloPose.handsFreeAction,
    );
  }
}
