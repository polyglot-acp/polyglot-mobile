
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_engine.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_interactions.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';

WorkspaceCardItem _card(
  String id, {
  String sessionId = 'sess-alpha',
  String sessionTitle = 'Alpha Thread',
  String? title,
  String? preview,
  WorkspaceCardKind kind = WorkspaceCardKind.assistant,
}) {
  return WorkspaceCardItem(
    id: id,
    nodeId: 'node-local',
    sessionId: sessionId,
    sessionTitle: sessionTitle,
    entryId: id,
    role: kind == WorkspaceCardKind.user ? 'user' : 'assistant',
    kind: kind,
    title: title ?? 'Card $id',
    preview: preview ?? 'Preview content for $id',
    fullText: preview ?? 'Full content for $id',
    timestamp: '10:30',
  );
}

SkyIslandsPhysicsEngine _createEngine({
  SingularityStageState? singularity,
  List<SkyIslandBody>? islands,
  List<HorizonWaveRipple>? waves,
  List<AlignmentGuideLine>? guides,
  List<FloatingPhysicsHint>? hints,
  InFlightCaptureHandler? onInFlightCapture,
  EdgeFlingRecallHandler? onEdgeFlingRecall,
  FusionCompleteHandler? onFused,
  FusionBlockedHandler? onFusionBlocked,
}) {
  final stageWaves = waves ?? <HorizonWaveRipple>[];
  return SkyIslandsPhysicsEngine(
    singularity: singularity ?? SingularityStageState(),
    islands: islands ?? <SkyIslandBody>[],
    waves: stageWaves,
    guides: guides ?? <AlignmentGuideLine>[],
    hints: hints ?? <FloatingPhysicsHint>[],
    warmAccent: const Color(0xFFCFA97C),
    onEmitWave: (
      center,
      color, {
      double startRadius = 22.0,
      double maxRadius = 64.0,
      double durationSec = 0.44,
      bool isHorizonWave = false,
    }) {
      stageWaves.add(
        HorizonWaveRipple(
          center: center,
          color: color,
          startRadius: startRadius,
          maxRadius: maxRadius,
          durationSec: durationSec,
          isHorizonWave: isHorizonWave,
        ),
      );
    },
    onInFlightCapture: onInFlightCapture,
    onEdgeFlingRecall: onEdgeFlingRecall,
    onFused: onFused,
    onFusionBlocked: onFusionBlocked,
    hapticsEnabled: false,
  );
}

void _advanceFrames(
  SkyIslandsPhysicsEngine engine, {
  required int frames,
  double dt = 1.0 / 60.0,
  Size stageSize = const Size(390, 844),
  EdgeInsets safePadding = const EdgeInsets.only(top: 44, bottom: 24),
  SkyPhysicsTuning tuning = SkyPhysicsTuning.defaults,
}) {
  for (var i = 0; i < frames; i++) {
    engine.step(
      dt: dt,
      tuning: tuning,
      stageSize: stageSize,
      safePadding: safePadding,
    );
  }
}

void main() {
  group('Accordion Expand, Overcrowded Elevation, Wall Recall & Idle Sleep', () {
    test(
      'Accordion expand pushes neighbors calmly and overcrowded 360dp expand stays spasm-free',
      () {
        const stage = Size(360, 780);
        const pad = EdgeInsets.only(top: 32, bottom: 24);
        final islands = <SkyIslandBody>[];
        final engine = _createEngine(islands: islands);
        final colW = SkyIslandBody.compactWidthForViewport(stage.width);
        const pitchY = SkyIslandBody.compactHeight + 8.0;

        for (var i = 0; i < 15; i++) {
          final col = i < 8 ? 0 : 1;
          final row = i < 8 ? i : i - 8;
          islands.add(
            SkyIslandBody(
              id: 'ov-$i',
              card: _card('ov-$i'),
              position: Offset(
                col == 0 ? 12.0 + colW * 0.5 : stage.width - 12.0 - colW * 0.5,
                120.0 + row * pitchY,
              ),
              compactWidth: colW,
            )..scale = 1.0,
          );
        }

        final target = islands[3];
        engine.toggleExpandedIsland(target, stageSize: stage, safePadding: pad);
        expect(target.isExpanded, isTrue);

        // Settle initial monotone elevation.
        _advanceFrames(engine, frames: 45, stageSize: stage, safePadding: pad);
        final snapshotPositions = <String, Offset>{
          for (final b in islands) b.id: b.position,
        };

        // Run 40 more frames: zero oscillation / jitter / spasm across all 15 cards!
        var maxDrift = 0.0;
        for (var f = 0; f < 40; f++) {
          engine.step(
            dt: 1.0 / 60.0,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stage,
            safePadding: pad,
          );
          for (final b in islands) {
            final d = (b.position - snapshotPositions[b.id]!).distance;
            if (d > maxDrift) maxDrift = d;
          }
        }
        expect(maxDrift, lessThan(1.5));

        // Collapsing restores smoothly and engine reaches idle sleep.
        engine.toggleExpandedIsland(target, stageSize: stage, safePadding: pad);
        expect(target.isExpanded, isFalse);
        _advanceFrames(engine, frames: 180, stageSize: stage, safePadding: pad);
        expect(engine.isPhysicallyIdle, isTrue);
      },
    );

    test(
      'Mid-screen upward toss does not recall while true top/left wall breakthrough recalls cleanly',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final recalled = <String>[];
        final midCard = SkyIslandBody(
          id: 'mid',
          card: _card('mid'),
          position: const Offset(190, 420),
        )..scale = 1.0;

        final engine = _createEngine(
          islands: <SkyIslandBody>[midCard],
          onEdgeFlingRecall: (island, target) {
            recalled.add(island.id);
            island
              ..isAbsorbing = true
              ..absorbTarget = target;
          },
        );

        // Mid-screen upward fling must NOT hijack into recall.
        expect(
          engine.resolveEdgeRecallOnRelease(
            island: midCard,
            releaseVelocity: const Offset(0, -1400),
            stageSize: stage,
            safePadding: pad,
          ),
          isNull,
        );

        // Card already at top edge flung upward recalls cleanly.
        midCard.position = Offset(190, pad.top + 86.0);
        final topExit = engine.resolveEdgeRecallOnRelease(
          island: midCard,
          releaseVelocity: const Offset(0, -1350),
          stageSize: stage,
          safePadding: pad,
        );
        expect(topExit, isNotNull);
        expect(topExit!.dy, lessThan(0.0));

        // In-flight left-wall breakthrough triggers recall callback.
        final breaker = SkyIslandBody(
          id: 'breaker',
          card: _card('breaker'),
          position: const Offset(90, 300),
          velocity: const Offset(-1400, 0),
        )..scale = 1.0;
        engine.islands.add(breaker);
        _advanceFrames(engine, frames: 12, stageSize: stage, safePadding: pad);
        expect(recalled, contains('breaker'));
      },
    );

    test(
      'Extracting head member from an expanded 2-card group pops it out instead of yanking onto remaining card',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final group = SkyIslandBody(
          id: 'h0',
          card: _card('h0'),
          members: <WorkspaceCardItem>[_card('h0'), _card('h1')],
          position: const Offset(190, 240),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[group]);
        engine.toggleExpandedIsland(group, stageSize: stage, safePadding: pad);
        expect(group.isExpanded, isTrue);

        final extracted = engine.extractMemberFromGroup(
          group: group,
          memberId: 'h0',
          nextZOrder: 9,
          horizontalDirection: 1.0,
          stageSize: stage,
        );
        expect(extracted, isNotNull);
        expect(group.id, 'h1');
        expect(group.isExpanded, isFalse);

        // Mimic stage controller calling refreshExpandedLayout right after extract.
        engine.refreshExpandedLayout(stageSize: stage, safePadding: pad);
        expect(extracted!.smoothTarget, isNull);
        expect(extracted.velocity.distance, greaterThan(100.0));

        _advanceFrames(engine, frames: 90, stageSize: stage, safePadding: pad);
        expect((extracted.position - group.position).distance, greaterThan(45.0));
      },
    );

    test(
      'setWarmAccent dynamically propagates Studio / Light accents into engine, interactions, and docking',
      () {
        final engine = _createEngine();
        const studioCyan = Color(0xFF38BDF8);
        engine.setWarmAccent(studioCyan);
        expect(engine.warmAccent, studioCyan);
        expect(engine.interactions.warmAccent, studioCyan);
        expect(engine.docking.warmAccent, studioCyan);
      },
    );

    test(
      'Capsule parked in outer bottom-right gravity field outside capture band sleeps cleanly to 0 px/s',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final parked = SkyIslandBody(
          id: 'outer-park',
          card: _card('outer-park'),
          position: const Offset(280, 620),
          velocity: const Offset(45, 25),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[parked]);
        final sample = engine.evaluateFieldAt(
          position: parked.position,
          stageSize: stage,
          tuning: SkyPhysicsTuning.defaults,
        );
        expect(sample.tidalStrength, greaterThan(0.12));
        expect(sample.inCaptureBand, isFalse);

        _advanceFrames(engine, frames: 180, stageSize: stage, safePadding: pad);
        expect(parked.velocity, Offset.zero);
        expect(engine.isPhysicallyIdle, isTrue);
      },
    );

    test(
      'Capsule released slightly past any viewport boundary rebounds cleanly inside bounds without Zeno dry-friction deadlock',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final card = SkyIslandBody(
          id: 'wall-rebound',
          card: _card('wall-rebound'),
          position: const Offset(302, 520), // ~5.5dp past right bound
          velocity: Offset.zero,
          compactWidth: SkyIslandBody.compactWidthForViewport(stage.width),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[card]);
        final bounds = engine.islandBoundsFor(card, stage, pad);
        expect(card.position.dx, greaterThan(bounds.right));

        _advanceFrames(engine, frames: 120, stageSize: stage, safePadding: pad);
        expect(card.position.dx, lessThanOrEqualTo(bounds.right + 0.01));
        expect(card.velocity, Offset.zero);
        expect(engine.isPhysicallyIdle, isTrue);
      },
    );

    test(
      'Side-by-side horizontal row alignment converges to 8dp seam & idles cleanly at both 60Hz and 120Hz',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final w = SkyIslandBody.compactWidthForViewport(stage.width);

        for (final hz in <int>[60, 120]) {
          final a = SkyIslandBody(
            id: 'row-a-$hz',
            card: _card('row-a-$hz'),
            position: const Offset(100, 260),
            compactWidth: w,
          )..scale = 1.0;
          final b = SkyIslandBody(
            id: 'row-b-$hz',
            card: _card('row-b-$hz'),
            position: Offset(100 + w + 5.0, 263),
            compactWidth: w,
          )..scale = 1.0;

          final engine = _createEngine(islands: <SkyIslandBody>[a, b]);
          final dt = 1.0 / hz;
          for (var i = 0; i < hz * 2; i++) {
            engine.step(
              dt: dt,
              tuning: SkyPhysicsTuning.defaults,
              stageSize: stage,
              safePadding: pad,
            );
          }
          final gapX = (b.position.dx - a.position.dx) - w;
          expect(gapX, closeTo(8.0, 0.35), reason: '60/120Hz ($hz Hz) horizontal gap');
          expect(
            (a.position.dy - b.position.dy).abs(),
            lessThan(0.35),
            reason: '60/120Hz ($hz Hz) horizontal row Y alignment',
          );
          expect(engine.isPhysicallyIdle, isTrue, reason: 'Idle at $hz Hz');
        }
      },
    );

    test(
      'Edge-clamped side-by-side pair near viewport left/right bounds settles cleanly to idle',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final w = SkyIslandBody.compactWidthForViewport(stage.width);
        final a = SkyIslandBody(
          id: 'edge-a',
          card: _card('edge-a'),
          position: const Offset(93.5, 260),
          compactWidth: w,
        )..scale = 1.0;
        final b = SkyIslandBody(
          id: 'edge-b',
          card: _card('edge-b'),
          position: Offset(93.5 + w + 5.0, 263),
          compactWidth: w,
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[a, b]);
        _advanceFrames(engine, frames: 120, stageSize: stage, safePadding: pad);
        final boundsA = engine.islandBoundsFor(a, stage, pad);
        final boundsB = engine.islandBoundsFor(b, stage, pad);
        expect(a.position.dx, greaterThanOrEqualTo(boundsA.left - 0.01));
        expect(b.position.dx, lessThanOrEqualTo(boundsB.right + 0.01));
        expect(engine.isPhysicallyIdle, isTrue);
      },
    );

    test(
      'Demand-driven 2-frame idle cutoff lets zero-velocity column & row drops finish 8dp snap before Ticker stops (60Hz & 120Hz)',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final w = SkyIslandBody.compactWidthForViewport(stage.width);

        int runUntilTwoIdleFrames(SkyIslandsPhysicsEngine engine, double dt) {
          var idleFrames = 0;
          var frames = 0;
          while (frames < 600) {
            engine.step(
              dt: dt,
              tuning: SkyPhysicsTuning.defaults,
              stageSize: stage,
              safePadding: pad,
            );
            frames++;
            if (engine.isPhysicallyIdle) {
              idleFrames++;
              if (idleFrames >= 2) break;
            } else {
              idleFrames = 0;
            }
          }
          return frames;
        }

        // 1. Vertical column drop with zero initial velocity.
        final colA = SkyIslandBody(
          id: 'col-a',
          card: _card('col-a'),
          position: const Offset(120, 220),
          compactWidth: w,
        )..scale = 1.0;
        final colB = SkyIslandBody(
          id: 'col-b',
          card: _card('col-b'),
          position: const Offset(144, 220 + SkyIslandBody.compactHeight + 28.0),
          compactWidth: w,
        )..scale = 1.0;
        final colEngine = _createEngine(islands: <SkyIslandBody>[colA, colB]);
        final colFrames = runUntilTwoIdleFrames(colEngine, 1 / 60);
        expect(colFrames, greaterThan(5));
        expect(colFrames, lessThan(240));
        expect((colA.position.dx - colB.position.dx).abs(), lessThan(0.25));
        expect(
          (colB.position.dy - colA.position.dy) - SkyIslandBody.compactHeight,
          closeTo(8.0, 0.35),
        );
        expect(colEngine.isPhysicallyIdle, isTrue);

        // 2. Horizontal row drop with zero initial velocity at 60Hz & 120Hz.
        for (final hz in <int>[60, 120]) {
          final rowA = SkyIslandBody(
            id: 'hrow-a-$hz',
            card: _card('hrow-a-$hz'),
            position: const Offset(100, 260),
            compactWidth: w,
          )..scale = 1.0;
          final rowB = SkyIslandBody(
            id: 'hrow-b-$hz',
            card: _card('hrow-b-$hz'),
            position: Offset(100 + w + 5.0, 272),
            compactWidth: w,
          )..scale = 1.0;
          final rowEngine = _createEngine(islands: <SkyIslandBody>[rowA, rowB]);
          final frames = runUntilTwoIdleFrames(rowEngine, 1.0 / hz);
          expect(frames, greaterThan(5));
          expect(frames, lessThan(hz * 4));
          expect((rowB.position.dx - rowA.position.dx) - w, closeTo(8.0, 0.35));
          expect((rowA.position.dy - rowB.position.dy).abs(), lessThan(0.35));
          expect(rowEngine.isPhysicallyIdle, isTrue);
        }
      },
    );

    test(
      'Shrinking viewport while a capsule is expanded clamps smoothTarget & settles cleanly to idle',
      () {
        const tallStage = Size(390, 844);
        const keyboardStage = Size(390, 544);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final card = SkyIslandBody(
          id: 'exp-kbd',
          card: _card('exp-kbd'),
          position: const Offset(195, 560),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[card]);
        engine.toggleExpandedIsland(
          card,
          stageSize: tallStage,
          safePadding: pad,
        );
        _advanceFrames(engine, frames: 90, stageSize: tallStage, safePadding: pad);
        expect(engine.isPhysicallyIdle, isTrue);

        // Soft keyboard opens -> stage shrinks from 844dp down to 544dp.
        _advanceFrames(
          engine,
          frames: 90,
          stageSize: keyboardStage,
          safePadding: pad,
        );
        final shrunkBounds = engine.islandBoundsFor(card, keyboardStage, pad);
        expect(card.position.dy, lessThanOrEqualTo(shrunkBounds.bottom + 0.5));
        expect(card.isPhysicallyAtRest, isTrue);
        expect(engine.isPhysicallyIdle, isTrue);
      },
    );
  });
}
