import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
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
  group('Domain Adapter & Responsive Sizing', () {
    test(
      'WorkspaceCardItem.fromTranscriptEntry adapts text, voice, thought and skips tool calls',
      () {
        final assistantEntry = HubRemoteTranscriptEntry(
          id: 'e-1',
          type: 'agent_message',
          text: '# Spatial Engine Plan\nWe ship clean 2D physics.',
          timestamp: DateTime.utc(2026, 12, 25, 8, 15),
        );
        final adapted = WorkspaceCardItem.fromTranscriptEntry(
          nodeId: 'local-phone',
          sessionId: 'sess-1',
          sessionTitle: 'Design Notes',
          entry: assistantEntry,
        );
        expect(adapted, isNotNull);
        expect(adapted!.id, 'local-phone::sess-1::e-1');
        expect(adapted.kind, WorkspaceCardKind.assistant);
        expect(adapted.title, 'Spatial Engine Plan');
        expect(adapted.preview, contains('We ship clean 2D physics.'));
        expect(adapted.timestamp, matches(RegExp(r'^\d{2}:\d{2}$')));

        final voiceEntry = HubRemoteTranscriptEntry(
          id: 'e-voice',
          type: 'user_prompt',
          text:
              'Keep the orbital slingshot smooth.\n\n[Voice message attached: note.m4a (0:14)]',
          timestamp: DateTime.utc(2026, 12, 25, 8, 20),
        );
        const voiceAtt = PdaEntryAttachmentSummary(
          kind: 'audio',
          displayName: 'note.m4a',
          mimeType: 'audio/mp4',
          path: '/tmp/note.m4a',
          voiceId: 'voice-42',
          durationMs: 14000,
        );
        final voiceRec = PdaVoiceRecord(
          voiceId: 'voice-42',
          sessionId: 'sess-1',
          nodeId: 'local-phone',
          localPath: '/tmp/note.m4a',
          durationMs: 14000,
          byteSize: 24576,
          transcript: 'Keep the orbital slingshot smooth.',
          waveformPeaks: const <int>[20, 60, 85],
          createdAt: DateTime.utc(2026, 12, 25, 8, 20),
          lastPlayedAt: DateTime.utc(2026, 12, 25, 8, 20),
        );
        final voiceCard = WorkspaceCardItem.fromTranscriptEntry(
          nodeId: 'local-phone',
          sessionId: 'sess-1',
          sessionTitle: 'Design Notes',
          entry: voiceEntry,
          attachments: const <PdaEntryAttachmentSummary>[voiceAtt],
          voiceRecord: voiceRec,
        );
        expect(voiceCard, isNotNull);
        expect(voiceCard!.isVoice, isTrue);
        expect(voiceCard.voiceId, 'voice-42');
        expect(voiceCard.voiceDurationLabel, '0:14');
        expect(voiceCard.fullText, 'Keep the orbital slingshot smooth.');
        expect(voiceCard.fullText, isNot(contains('[Voice message attached:')));

        final toolEntry = HubRemoteTranscriptEntry(
          id: 'e-tool',
          type: 'tool_call',
          title: 'read_file',
          timestamp: DateTime.utc(2026, 12, 25, 8, 25),
        );
        expect(
          WorkspaceCardItem.fromTranscriptEntry(
            nodeId: 'local-phone',
            sessionId: 'sess-1',
            sessionTitle: 'Design Notes',
            entry: toolEntry,
          ),
          isNull,
        );
      },
    );

    test(
      'Responsive capsule width matches 164dp on 360dp phones and scales cleanly to 412dp+',
      () {
        expect(SkyIslandBody.compactWidthForViewport(360.0), 164.0);
        expect(SkyIslandBody.compactWidthForViewport(412.0), 190.0);
        expect(SkyIslandBody.compactWidthForViewport(300.0), 152.0);
        expect(SkyIslandBody.compactWidthForViewport(820.0), 210.0);

        final island = SkyIslandBody(
          id: 'c1',
          card: _card('c1'),
          position: const Offset(150, 220),
        );
        final engine = _createEngine(islands: <SkyIslandBody>[island]);
        _advanceFrames(
          engine,
          frames: 2,
          stageSize: const Size(412, 892),
        );
        expect(island.compactWidth, 190.0);
      },
    );

    test(
      'SingularityWorkspaceController formats cross-session quotes with clear source labels',
      () {
        final store = SingularityWorkspaceController();
        addTearDown(store.dispose);
        store.collectMembers(<WorkspaceCardItem>[
          _card(
            'c-a1',
            sessionId: 'sess-a',
            sessionTitle: 'Architecture RFC',
            preview: 'Pin Git refs to explicit commit SHAs.',
          ),
        ]);
        store.collectMembers(<WorkspaceCardItem>[
          _card(
            'c-b1',
            sessionId: 'sess-b',
            sessionTitle: 'Release Checklist',
            kind: WorkspaceCardKind.user,
            preview: 'Verify release manifest disables cleartext.',
          ),
        ]);

        final formatted = SingularityWorkspaceController.formatEntriesForQuote(
          store.collected,
          currentSessionId: 'sess-b',
        );
        expect(formatted, contains('[Architecture RFC · Assistant · 10:30]'));
        expect(formatted, contains('Pin Git refs to explicit commit SHAs.'));
        expect(formatted, contains('Verify release manifest disables cleartext.'));
        expect(formatted, isNot(contains('Release Checklist')));
      },
    );
  });

  group('Off-Screen Giant Singularity, Slingshot & Tidal Field', () {
    test(
      'Singularity sits far off-screen bottom-right and leaves reading zone strictly 0',
      () {
        const stage = Size(390, 844);
        final center = SkyIslandsPhysicsEngine.singularityCenter(stage);
        expect(center.dx, greaterThan(stage.width));
        expect(center.dy, greaterThan(stage.height));

        final engine = _createEngine();
        final topLeft = engine.evaluateFieldAt(
          position: const Offset(95, 180),
          stageSize: stage,
          tuning: SkyPhysicsTuning.defaults,
        );
        expect(topLeft.acceleration, Offset.zero);
        expect(topLeft.tidalStrength, 0.0);
        expect(topLeft.inCaptureBand, isFalse);

        final bottomRight = engine.evaluateFieldAt(
          position: const Offset(345, 760),
          stageSize: stage,
          tuning: SkyPhysicsTuning.defaults,
        );
        expect(bottomRight.acceleration.dx, greaterThan(0.0));
        expect(bottomRight.acceleration.dy, greaterThan(0.0));
        expect(bottomRight.tidalStrength, greaterThan(0.3));
        expect(bottomRight.inCaptureBand, isTrue);
      },
    );

    test(
      'Pure-strain tidal matrix stretches radially by sx and compresses orthogonally by sy',
      () {
        const theta = math.pi / 4.0;
        const sx = 1.28;
        const sy = 0.85;
        final m = FreeFloatingIslandCard.buildTidalMatrix(theta, sx, sy);
        final radial = Offset(math.cos(theta), math.sin(theta));
        final ortho = Offset(-math.sin(theta), math.cos(theta));

        Offset apply(Offset v) => Offset(
          m.entry(0, 0) * v.dx + m.entry(0, 1) * v.dy,
          m.entry(1, 0) * v.dx + m.entry(1, 1) * v.dy,
        );

        final stretched = apply(radial);
        final squashed = apply(ortho);
        expect(stretched.dx, closeTo(radial.dx * sx, 1e-6));
        expect(stretched.dy, closeTo(radial.dy * sx, 1e-6));
        expect(squashed.dx, closeTo(ortho.dx * sy, 1e-6));
        expect(squashed.dy, closeTo(ortho.dy * sy, 1e-6));
      },
    );

    test(
      'Tangential grazing toss slingshots out while inward dive captures and decays field to 0',
      () {
        const stage = Size(390, 844);
        final singularity = SingularityStageState();
        final slingshot = SkyIslandBody(
          id: 'sling',
          card: _card('sling'),
          position: const Offset(230, 620),
          velocity: const Offset(480, -320),
        )..scale = 1.0;

        var capturedCount = 0;
        final engine = _createEngine(
          singularity: singularity,
          islands: <SkyIslandBody>[slingshot],
          onInFlightCapture: (body) {
            capturedCount++;
            body
              ..isAbsorbing = true
              ..absorbingIntoHorizon = true
              ..onAbsorbComplete = () {
                singularity.store.collectMembers(body.members);
                singularity.holdFieldSec = 0.42;
              };
          },
        );
        _advanceFrames(engine, frames: 90, stageSize: stage);
        expect(capturedCount, 0);
        expect(singularity.totalCardCount, 0);

        // Now dive straight into the bottom-right capture throat.
        final diver = SkyIslandBody(
          id: 'diver',
          card: _card('diver'),
          position: const Offset(305, 705),
          velocity: const Offset(620, 580),
        )..scale = 1.0;
        engine.islands.add(diver);

        _advanceFrames(engine, frames: 60, stageSize: stage);
        expect(capturedCount, 1);
        expect(singularity.totalCardCount, 1);
        expect(singularity.fieldActivation, greaterThan(0.05));

        // After ~420ms hold + smooth decay, resting field returns to exact 0.0.
        _advanceFrames(engine, frames: 140, stageSize: stage);
        expect(singularity.holdFieldSec, 0.0);
        expect(singularity.fieldActivation, 0.0);
      },
    );
  });

  group('White-Hole Jet Auto-Matrix & Narrow-Phone Salvo Stress', () {
    test(
      'White-Hole Jet launches at diagonal up-left angle and escapes bottom-right field',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final launch = SkyIslandsPhysicsEngine.computeWhiteHoleJetLaunch(
          stageSize: stage,
          safePadding: pad,
          burstIndex: 0,
        );
        expect(launch.velocity.dx, lessThan(-200.0));
        expect(launch.velocity.dy, lessThan(-200.0));

        final island = SkyIslandBody(
          id: 'jet-0',
          card: _card('jet-0'),
          position: launch.origin,
          velocity: launch.velocity,
        )
          ..gravityImmunitySec = 0.82
          ..collisionCooldownSec = 0.90;

        var captured = false;
        final engine = _createEngine(
          islands: <SkyIslandBody>[island],
          onInFlightCapture: (_) => captured = true,
        );
        _advanceFrames(engine, frames: 120, stageSize: stage, safePadding: pad);

        expect(captured, isFalse);
        expect(engine.islands, hasLength(1));
        expect(island.position.dy, lessThan(stage.height * 0.55));
      },
    );

    test(
      '360dp narrow phone 15-card salvo settles into symmetric 2-column matrix with zero overlap',
      () {
        const stage = Size(360, 780);
        const pad = EdgeInsets.only(top: 32, bottom: 24);
        final islands = <SkyIslandBody>[];
        final engine = _createEngine(islands: islands);
        final reservedTargets = <Offset>[];

        for (var i = 0; i < 15; i++) {
          final launch = SkyIslandsPhysicsEngine.computeWhiteHoleJetLaunch(
            stageSize: stage,
            safePadding: pad,
            burstIndex: i,
            occupiedPositions: reservedTargets,
          );
          reservedTargets.add(launch.target);
          islands.add(
            SkyIslandBody(
              id: 's-$i',
              card: _card('s-$i'),
              position: launch.origin,
              velocity: launch.velocity,
              zOrder: i + 1,
              compactWidth: SkyIslandBody.compactWidthForViewport(stage.width),
            )
              ..gravityImmunitySec = 0.82
              ..collisionCooldownSec = 0.90,
          );
          // 75ms staggered salvo cadence (~5 frames at 60fps).
          _advanceFrames(engine, frames: 5, stageSize: stage, safePadding: pad);
        }

        // Let the entire 15-card matrix settle.
        _advanceFrames(engine, frames: 240, stageSize: stage, safePadding: pad);
        expect(islands, hasLength(15));

        for (var i = 0; i < islands.length; i++) {
          final a = islands[i];
          expect(a.compactWidth, 164.0);
          expect(a.position.dx - a.compactWidth * 0.5, greaterThanOrEqualTo(0.0));
          expect(
            a.position.dx + a.compactWidth * 0.5,
            lessThanOrEqualTo(stage.width + 0.5),
          );
          for (var j = i + 1; j < islands.length; j++) {
            final b = islands[j];
            final overlapX =
                (a.compactWidth + b.compactWidth) * 0.5 -
                (a.position.dx - b.position.dx).abs();
            final overlapY =
                SkyIslandBody.compactHeight -
                (a.position.dy - b.position.dy).abs();
            expect(
              overlapX > 1.0 && overlapY > 1.0,
              isFalse,
              reason:
                  'Cards ${a.id} (${a.position}) and ${b.id} (${b.position}) overlapped',
            );
          }
        }
      },
    );
  });

  group('Magnetic Table Alignment, Fusion, Pauli Cap 6 & Fission', () {
    test(
      'Low-speed column settles cleanly into uniform 8.0dp vertical table gaps',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final a = SkyIslandBody(
          id: 't1',
          card: _card('t1'),
          position: const Offset(120, 180),
        )..scale = 1.0;
        final b = SkyIslandBody(
          id: 't2',
          card: _card('t2'),
          position: const Offset(126, 232),
        )..scale = 1.0;
        final c = SkyIslandBody(
          id: 't3',
          card: _card('t3'),
          position: const Offset(115, 286),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[a, b, c]);
        _advanceFrames(engine, frames: 180, stageSize: stage, safePadding: pad);

        expect((a.position.dx - b.position.dx).abs(), lessThan(1.5));
        expect((b.position.dx - c.position.dx).abs(), lessThan(1.5));
        final gap1 =
            (b.position.dy - a.position.dy) - SkyIslandBody.compactHeight;
        final gap2 =
            (c.position.dy - b.position.dy) - SkyIslandBody.compactHeight;
        expect(gap1, closeTo(8.0, 1.8));
        expect(gap2, closeTo(8.0, 1.8));
      },
    );

    test(
      'Fast 950 px/s collision separates cleanly like matte tiles (zero accidental smash-fusion)',
      () {
        final a = SkyIslandBody(
          id: 'fast-a',
          card: _card('fast-a'),
          position: const Offset(140, 260),
          velocity: const Offset(950, 0),
        )..scale = 1.0;
        final b = SkyIslandBody(
          id: 'fast-b',
          card: _card('fast-b'),
          position: const Offset(230, 260),
          velocity: Offset.zero,
        )..scale = 1.0;

        var fusedCalls = 0;
        final engine = _createEngine(
          islands: <SkyIslandBody>[a, b],
          onFused: (_) => fusedCalls++,
        );
        _advanceFrames(engine, frames: 45);

        expect(fusedCalls, 0);
        expect(engine.islands, hasLength(2));
        expect(b.position.dx, greaterThan(230.0));
      },
    );

    test(
      'Slow-drag 180ms overlap preheat fuses on release while fast pass-over never misfires',
      () {
        final host = SkyIslandBody(
          id: 'host',
          card: _card('host'),
          position: const Offset(160, 240),
        )..scale = 1.0;
        final dragged = SkyIslandBody(
          id: 'drag',
          card: _card('drag'),
          position: const Offset(168, 244),
        )
          ..scale = 1.0
          ..isDragging = true;

        var fusedCalls = 0;
        final engine = _createEngine(
          islands: <SkyIslandBody>[host, dragged],
          onFused: (_) => fusedCalls++,
        );

        // Fast pass-over (> 360 px/s sustained across frames) must never accumulate preheat.
        for (var f = 0; f < 15; f++) {
          dragged.velocity = const Offset(780, 0);
          engine.step(
            dt: 1.0 / 60.0,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: const Size(390, 844),
            safePadding: const EdgeInsets.only(top: 44, bottom: 24),
          );
        }
        expect(dragged.fusionPreheat, 0.0);

        // Hold calmly overlapping for >= 180ms (~12 frames at 60fps).
        dragged.velocity = Offset.zero;
        _advanceFrames(engine, frames: 14);
        expect(dragged.fusionPreheat, greaterThanOrEqualTo(0.95));

        dragged.isDragging = false;
        final outcome = engine.resolveDragReleaseFusion(
          dragged: dragged,
          releaseVelocity: Offset.zero,
        );
        expect(outcome, FusionAttemptResult.fused);
        expect(fusedCalls, 1);
        expect(engine.islands, hasLength(1));
        expect(engine.islands.first.groupSize, 2);
      },
    );

    test(
      'Pauli exclusion hard cap 6 fires single silent latch with zero text popup and never loops',
      () {
        final fullGroup = SkyIslandBody(
          id: 'g0',
          card: _card('g0'),
          members: List<WorkspaceCardItem>.generate(6, (i) => _card('g$i')),
          position: const Offset(180, 260),
        )..scale = 1.0;
        final seventh = SkyIslandBody(
          id: 'extra-7',
          card: _card('extra-7'),
          position: const Offset(184, 262),
        )
          ..scale = 1.0
          ..isDragging = true;

        var blockedCount = 0;
        final hints = <FloatingPhysicsHint>[];
        final engine = _createEngine(
          islands: <SkyIslandBody>[fullGroup, seventh],
          hints: hints,
          onFusionBlocked: (_) => blockedCount++,
        );

        // Hold overlapping for a full second (60 frames): must trigger ONLY once!
        _advanceFrames(engine, frames: 60);
        expect(blockedCount, 1);
        expect(hints, isEmpty);
        expect(fullGroup.groupSize, 6);
        expect(engine.islands, hasLength(2));

        // Release while latched: must not double-trigger or merge.
        seventh.isDragging = false;
        final outcome = engine.resolveDragReleaseFusion(
          dragged: seventh,
          releaseVelocity: Offset.zero,
        );
        expect(outcome, FusionAttemptResult.none);
        expect(blockedCount, 1);
        expect(fullGroup.groupSize, 6);
      },
    );

    test(
      'Extracting head member re-keys group ID uniquely and scatterGroup unzips into neat column',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final group = SkyIslandBody(
          id: 'm0',
          card: _card('m0'),
          members: <WorkspaceCardItem>[
            _card('m0'),
            _card('m1'),
            _card('m2'),
            _card('m3'),
          ],
          position: const Offset(190, 260),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[group]);
        final extracted = engine.extractMemberFromGroup(
          group: group,
          memberId: 'm0',
          nextZOrder: 10,
          horizontalDirection: 1.0,
          stageSize: stage,
        );
        expect(extracted, isNotNull);
        expect(extracted!.id, 'm0');
        expect(group.id, 'm1');
        expect(group.groupSize, 3);
        expect(
          engine.islands.map((b) => b.id).toSet(),
          equals(<String>{'m0', 'm1'}),
        );

        // Move extracted card aside so unzipped column settles unobstructed.
        extracted.position = const Offset(300, 150);
        extracted.velocity = Offset.zero;

        // Unzip remaining 3-card group into a neat column.
        var z = 20;
        final unzipped = engine.scatterGroup(
          group: group,
          allocateZOrder: () => ++z,
          stageSize: stage,
          safePadding: pad,
        );
        expect(unzipped, hasLength(3));
        _advanceFrames(engine, frames: 90, stageSize: stage, safePadding: pad);

        final ys = unzipped.map((b) => b.position.dy).toList()..sort();
        expect(
          (ys[1] - ys[0]) - SkyIslandBody.compactHeight,
          closeTo(8.0, 2.0),
        );
        expect(
          (ys[2] - ys[1]) - SkyIslandBody.compactHeight,
          closeTo(8.0, 2.0),
        );
      },
    );

    test(
      'Aligned-list Zip-Compress sweeps upward into fused group and cancels cleanly on lateral pull',
      () {
        const stage = Size(390, 844);
        const pad = EdgeInsets.only(top: 44, bottom: 24);
        final top = SkyIslandBody(
          id: 'z0',
          card: _card('z0'),
          position: const Offset(110, 180),
        )..scale = 1.0;
        final mid = SkyIslandBody(
          id: 'z1',
          card: _card('z1'),
          position: const Offset(110, 224),
        )..scale = 1.0;
        final bot = SkyIslandBody(
          id: 'z2',
          card: _card('z2'),
          position: const Offset(110, 268),
        )..scale = 1.0;

        final engine = _createEngine(islands: <SkyIslandBody>[top, mid, bot]);

        // 1. Lateral pull cancels Zip and restores anchors.
        engine.beginIslandDrag(bot);
        bot.isDragging = true;
        bot.position = const Offset(110, 210);
        _advanceFrames(engine, frames: 12, stageSize: stage, safePadding: pad);
        expect(engine.activeZipPreview, isNotNull);

        bot.position = const Offset(230, 210);
        _advanceFrames(engine, frames: 12, stageSize: stage, safePadding: pad);
        expect(engine.activeZipPreview, isNull);
        bot.isDragging = false;
        expect(engine.resolveDragReleaseZip(bot), isNull);
        expect(engine.islands, hasLength(3));

        // Reset positions and perform clean vertical Zip-Compress.
        top.position = const Offset(110, 180);
        mid.position = const Offset(110, 224);
        bot.position = const Offset(110, 268);
        engine.beginIslandDrag(bot);
        bot.isDragging = true;
        bot.position = const Offset(110, 176);
        _advanceFrames(engine, frames: 14, stageSize: stage, safePadding: pad);
        expect(engine.activeZipPreview, isNotNull);
        expect(engine.activeZipPreview!.totalCards, 3);

        bot.isDragging = false;
        final merged = engine.resolveDragReleaseZip(bot);
        expect(merged, isNotNull);
        expect(merged!.groupSize, 3);
        expect(engine.islands, hasLength(1));
      },
    );
  });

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
