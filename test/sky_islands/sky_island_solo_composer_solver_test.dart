import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';

void main() {
  group('Pillar 1 · Contract / SoT Invariants (Tokens & Pure Compass Solver)', () {
    test('Liquid frosted chrome opacities, capsule radii, halo margins, and status-bar scrim meet locked spec', () {
      expect(SkyIslandTokens.frostedBlurSigmaChrome, inInclusiveRange(14.0, 16.0));
      expect(SkyIslandTokens.surfaceOpacityCrownDark, inInclusiveRange(0.56, 0.64));
      expect(SkyIslandTokens.surfaceOpacityCrownLight, inInclusiveRange(0.68, 0.74));
      expect(
        SkyIslandTokens.surfaceOpacityCrownDark,
        lessThan(SkyIslandTokens.surfaceOpacityActiveDark),
      );
      expect(
        SkyIslandTokens.surfaceOpacityCrownLight,
        lessThan(SkyIslandTokens.surfaceOpacityActiveLight),
      );
      expect(SkyIslandTokens.surfaceOpacityActiveDark, closeTo(0.80, 0.02));
      expect(SkyIslandTokens.surfaceOpacityActiveLight, closeTo(0.84, 0.02));
      expect(
        SkyIslandTokens.translucentChromeOpacity(Brightness.dark, active: false),
        SkyIslandTokens.surfaceOpacityCrownDark,
      );
      expect(
        SkyIslandTokens.translucentChromeOpacity(Brightness.light, active: false),
        SkyIslandTokens.surfaceOpacityCrownLight,
      );
      expect(
        SkyIslandTokens.translucentChromeOpacity(Brightness.dark, active: true),
        SkyIslandTokens.surfaceOpacityActiveDark,
      );
      expect(
        SkyIslandTokens.translucentChromeOpacity(Brightness.light, active: true),
        SkyIslandTokens.surfaceOpacityActiveLight,
      );
      expect(SkyIslandTokens.composerRoomRadius, inInclusiveRange(22.0, 24.0));
      expect(SkyIslandTokens.composerStudioRadius, inInclusiveRange(22.0, 24.0));
      expect(SkyIslandTokens.radiusStudioRest, inInclusiveRange(20.0, 22.0));
      expect(SkyIslandTokens.radiusRoomRest, inInclusiveRange(20.0, 22.0));
      expect(
        SkyIslandTokens.composerAcousticHaloMaxExpand,
        lessThanOrEqualTo(SkyIslandTokens.composerHorizontalMargin),
      );
      expect(SkyIslandTokens.headerScrimAlphaTop, greaterThanOrEqualTo(0.95));
      expect(
        SkyIslandTokens.headerScrimAlphaMid,
        inInclusiveRange(0.75, SkyIslandTokens.headerScrimAlphaTop),
      );
      expect(SkyIslandTokens.headerStatusBarScrimBleed, greaterThanOrEqualTo(12.0));
      expect(SkyIslandTokens.composerScrimAlphaBottom, lessThanOrEqualTo(0.65));
    });

    test('4-way compass solver enforces 1.7x horizontal ratio, selection guard, scroll-top guard, and 2-stage Steer flick guard', () {
      // Horizontal dominance requires |dx| > 1.7 * |dy|.
      expect(
        SoloComposerCompassSolver.resolveDirection(
          const Offset(24, 8),
          allowRight: true,
          allowLeft: true,
          allowUp: true,
        ),
        SoloComposerAxis.rightSend,
      );
      expect(
        SoloComposerCompassSolver.resolveDirection(
          const Offset(-24, 6),
          allowRight: true,
          allowLeft: true,
          allowUp: true,
        ),
        SoloComposerAxis.leftAttach,
      );
      // Ambiguous diagonal does not lock horizontally.
      expect(
        SoloComposerCompassSolver.resolveDirection(
          const Offset(20, 16),
          allowRight: true,
          allowLeft: true,
          allowUp: false,
        ),
        SoloComposerAxis.none,
      );
      // Vertical upward locks draft lift only when allowed.
      expect(
        SoloComposerCompassSolver.resolveDirection(
          const Offset(4, -22),
          allowRight: true,
          allowLeft: true,
          allowUp: true,
        ),
        SoloComposerAxis.upDraftLift,
      );

      // Non-collapsed selection suppresses horizontal compass.
      expect(
        SoloComposerCompassSolver.canStartHorizontalSwipe(
          const TextSelection(baseOffset: 0, extentOffset: 5),
        ),
        isFalse,
      );
      expect(
        SoloComposerCompassSolver.canStartHorizontalSwipe(
          const TextSelection.collapsed(offset: 5),
        ),
        isTrue,
      );

      // Upward draft lift requires non-empty draft AND scrollOffset <= 0.
      expect(
        SoloComposerCompassSolver.canStartUpwardDraftLift(
          hasDraft: true,
          textScrollOffset: 0.0,
        ),
        isTrue,
      );
      expect(
        SoloComposerCompassSolver.canStartUpwardDraftLift(
          hasDraft: true,
          textScrollOffset: 12.0,
        ),
        isFalse,
      );
      expect(
        SoloComposerCompassSolver.canStartUpwardDraftLift(
          hasDraft: false,
          textScrollOffset: 0.0,
        ),
        isFalse,
      );
      // Scrollable multiline draft (>5 lines) protects inner downward scroll,
      // while outer 12dp rim upward drag still lifts the draft cleanly.
      expect(
        SoloComposerCompassSolver.canStartUpwardDraftLift(
          hasDraft: true,
          textScrollOffset: 0.0,
          maxScrollExtent: 48.0,
          startedOnRim: false,
        ),
        isFalse,
      );
      expect(
        SoloComposerCompassSolver.canStartUpwardDraftLift(
          hasDraft: true,
          textScrollOffset: 0.0,
          maxScrollExtent: 48.0,
          startedOnRim: true,
        ),
        isTrue,
      );

      // 2-stage Queue -> Steer detent while running enforces true 1.85x resistance wall.
      final queuePose = SoloComposerCompassSolver.evaluateRightSwipe(
        rawDx: 68.0,
        isRunning: true,
        flickSpeedPxPerSec: 180.0,
        previousStage: SoloComposerSendStage.none,
      );
      expect(queuePose.sendStage, SoloComposerSendStage.sendOrQueue);

      // Intermediate pull (120dp < 56 + 56*1.85 = 159.6dp) builds steerProgress
      // while staying safely locked on Queue.
      final wallPose = SoloComposerCompassSolver.evaluateRightSwipe(
        rawDx: 120.0,
        isRunning: true,
        flickSpeedPxPerSec: 180.0,
        previousStage: SoloComposerSendStage.sendOrQueue,
      );
      expect(wallPose.sendStage, SoloComposerSendStage.sendOrQueue);
      expect(wallPose.steerProgress, greaterThan(0.5));
      expect(wallPose.steerProgress, lessThan(1.0));

      // Ballistic fast flick past Steer distance is clamped to Queue (safe default).
      final fastFlickPose = SoloComposerCompassSolver.evaluateRightSwipe(
        rawDx: 170.0,
        isRunning: true,
        flickSpeedPxPerSec: 1200.0,
        previousStage: SoloComposerSendStage.sendOrQueue,
      );
      expect(fastFlickPose.sendStage, SoloComposerSendStage.sendOrQueue);

      // Deliberate deep drag past taut resistance wall unlocks Steer.
      final deepSteerPose = SoloComposerCompassSolver.evaluateRightSwipe(
        rawDx: 175.0,
        isRunning: true,
        flickSpeedPxPerSec: 210.0,
        previousStage: SoloComposerSendStage.sendOrQueue,
      );
      expect(deepSteerPose.sendStage, SoloComposerSendStage.steer);

      // Border long-press zone: 12dp rim when focused, full island when empty & unfocused.
      const islandSize = Size(320, 48);
      expect(
        SoloComposerCompassSolver.isInVoiceTriggerZone(
          localPos: const Offset(160, 24),
          boxSize: islandSize,
          isEmptyAndUnfocused: false,
        ),
        isFalse,
      );
      expect(
        SoloComposerCompassSolver.isInVoiceTriggerZone(
          localPos: const Offset(6, 24),
          boxSize: islandSize,
          isEmptyAndUnfocused: false,
        ),
        isTrue,
      );
      expect(
        SoloComposerCompassSolver.isInVoiceTriggerZone(
          localPos: const Offset(160, 24),
          boxSize: islandSize,
          isEmptyAndUnfocused: true,
        ),
        isTrue,
      );

      // Quiet corner timer format `00:07`.
      expect(SoloComposerCompassSolver.formatVoiceRibbonTimer(7000), '00:07');
      expect(SoloComposerCompassSolver.formatVoiceRibbonTimer(65000), '01:05');

      // Hands-free drag solver.
      expect(
        SoloComposerCompassSolver.evaluateHandsFreeDrag(
          const Offset(80, 0),
        ).handsFreeAction,
        SoloComposerHandsFreeAction.send,
      );
      expect(
        SoloComposerCompassSolver.evaluateHandsFreeDrag(
          const Offset(-80, 0),
        ).handsFreeAction,
        SoloComposerHandsFreeAction.cancel,
      );
      expect(
        SoloComposerCompassSolver.evaluateHandsFreeDrag(
          const Offset(0, -60),
        ).handsFreeAction,
        SoloComposerHandsFreeAction.stage,
      );
    });
  });
}
