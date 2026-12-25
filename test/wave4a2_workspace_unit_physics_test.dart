import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/widgets/room_quote_strip.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_engine.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';

WorkspaceCardItem _syntheticCard(
  int index, {
  String sessionId = 'sess-demo',
  String sessionTitle = 'Demo Session',
  String role = 'assistant',
}) {
  return WorkspaceCardItem(
    id: WorkspaceCardItem.buildCardId(
      nodeId: kLocalPhoneNodeId,
      sessionId: sessionId,
      entryId: 'entry-$index',
    ),
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    sessionTitle: sessionTitle,
    entryId: 'entry-$index',
    role: role,
    kind: role == 'user'
        ? WorkspaceCardKind.user
        : WorkspaceCardKind.assistant,
    title: 'Context snippet $index',
    preview: 'Body content for snippet $index.',
    fullText: 'Full context paragraph number $index from $sessionTitle.',
    timestamp: '10:0${index % 10}',
  );
}

void main() {
  group('Wave 4A.2 Unit: Quoted Prompt Parser & Markdown Export', () {
    test(
      'parseQuotedUserPrompt splits 1-segment and 10-segment formatted quotes cleanly',
      () {
        final singleCards = <WorkspaceCardItem>[_syntheticCard(1)];
        final singleSnippet = SingularityWorkspaceController.formatCardsForQuote(
          singleCards,
          currentSessionId: 'other-session',
        );
        final singlePayload = formatPromptWithQuote(
          'Please double-check this.',
          singleSnippet,
        );
        final parsedSingle = parseQuotedUserPrompt(singlePayload);
        expect(parsedSingle.hasQuotes, isTrue);
        expect(parsedSingle.segments.length, 1);
        expect(parsedSingle.segments.single.source, contains('Demo Session'));
        expect(
          parsedSingle.segments.single.body,
          contains('Full context paragraph number 1'),
        );
        expect(parsedSingle.userBody, 'Please double-check this.');

        final tenCards = <WorkspaceCardItem>[
          for (var i = 1; i <= 10; i++) _syntheticCard(i),
        ];
        final tenSnippet = SingularityWorkspaceController.formatCardsForQuote(
          tenCards,
          currentSessionId: 'other-session',
        );
        final tenPayload = formatPromptWithQuote('Boom', tenSnippet);
        final parsedTen = parseQuotedUserPrompt(tenPayload);
        expect(parsedTen.hasQuotes, isTrue);
        expect(parsedTen.segments.length, 10);
        expect(parsedTen.userBody, 'Boom');
        expect(
          parsedTen.segments.last.body,
          contains('Full context paragraph number 10'),
        );

        // Plain user prompt without leading `> ` stays untouched.
        final plain = parseQuotedUserPrompt('Just a normal message');
        expect(plain.hasQuotes, isFalse);
        expect(plain.userBody, 'Just a normal message');

        // GitHub callout inside quote is NOT mistaken for a source header.
        final calloutQuote = parseQuotedUserPrompt(
          '> [Source · Assistant · 10:01]\n> [!NOTE]\n> Keep TLS enabled.\n\nConfirm?',
        );
        expect(calloutQuote.segments.length, 1);
        expect(calloutQuote.segments.single.source, 'Source · Assistant · 10:01');
        expect(calloutQuote.userBody, 'Confirm?');

        // Fenced TOML/JSON code blocks containing `[dependencies]` or `[1, 2, 3]`
        // must NOT split into bogus segments.
        const tomlCodeBlock =
            '[Config · Assistant · 10:02]\n'
            '```toml\n'
            '[dependencies]\n'
            'tokio = "1.0"\n'
            'features = ["full"]\n'
            '```\n'
            '```json\n'
            '[1, 2, 3]\n'
            '```';
        final tomlPayload = formatPromptWithQuote('Update version?', tomlCodeBlock);
        final parsedToml = parseQuotedUserPrompt(tomlPayload);
        expect(parsedToml.segments.length, 1);
        expect(parsedToml.segments.single.source, 'Config · Assistant · 10:02');
        expect(parsedToml.segments.single.body, contains('[dependencies]'));
        expect(parsedToml.segments.single.body, contains('[1, 2, 3]'));
        expect(parsedToml.userBody, 'Update version?');
      },
    );
  });

  group('Wave 4A.2 Physics: Dynamic Dock Bottom Wall & Soft Keyboard Lift', () {
    test(
      'island released inside 200dp dock zone rebounds strictly above bottom wall',
      () {
        final store = SingularityWorkspaceController();
        addTearDown(store.dispose);
        final singularity = SingularityStageState(store: store);
        final islands = <SkyIslandBody>[];
        final waves = <HorizonWaveRipple>[];
        final engine = SkyIslandsPhysicsEngine(
          singularity: singularity,
          islands: islands,
          waves: waves,
          warmAccent: const Color(0xFFD9A566),
          onEmitWave:
              (
                _,
                _, {
                startRadius = 22.0,
                maxRadius = 64.0,
                durationSec = 0.44,
                isHorizonWave = false,
              }) {},
          hapticsEnabled: false,
        );
        const stageSize = Size(390, 844);
        const safePadding = EdgeInsets.only(top: 44, bottom: 24);
        const dockHeight = 200.0;

        final card = _syntheticCard(1);
        // Drop near bottom-left (outside bottom-right Black Hole capture zone)
        // right inside the 200dp composer dock zone (y = 760).
        final body = SkyIslandBody(
          id: card.id,
          card: card,
          position: const Offset(110, 760),
          zOrder: 1,
          compactWidth: SkyIslandBody.compactWidthForViewport(stageSize.width),
        );
        islands.add(body);

        for (var i = 0; i < 120; i++) {
          engine.step(
            dt: 1 / 60,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stageSize,
            safePadding: safePadding,
            bottomDockHeight: dockHeight,
            keyboardOpen: false,
          );
        }

        final bottomEdge = body.position.dy + SkyIslandBody.compactHeight * 0.5;
        expect(
          bottomEdge,
          lessThanOrEqualTo(stageSize.height - dockHeight - 9.0),
          reason:
              'Uncaptured capsule must rebound strictly above 200dp dock wall',
        );
        expect(store.isEmpty, isTrue);
      },
    );

    test(
      'soft keyboard open lifts singularity center and capture throat cleanly above shrunk viewport dock',
      () {
        const shrunkStage = Size(390, 544); // 844 - 300 keyboard viewInsets
        const dockHeight = 112.0;

        final normalCenter = SkyIslandsSingularityGeometry.singularityCenter(
          const Size(390, 844),
          bottomDockHeight: dockHeight,
          keyboardOpen: false,
        );
        final kbCenter = SkyIslandsSingularityGeometry.singularityCenter(
          shrunkStage,
          bottomDockHeight: dockHeight,
          keyboardOpen: true,
        );

        expect(kbCenter.dy, lessThan(normalCenter.dy - 300.0));
        final visibleHorizonTopY =
            kbCenter.dy - SkyIslandsSingularityGeometry.horizonRadius(shrunkStage);
        expect(
          visibleHorizonTopY,
          lessThan(shrunkStage.height - dockHeight),
          reason:
              'Visible event horizon rim must lift cleanly above shrunk dock',
        );

        // Capsule released near the lifted bottom-right corner captures cleanly.
        final releasePoint = Offset(
          shrunkStage.width - 36.0,
          kbCenter.dy - 36.0,
        );
        expect(
          SkyIslandsSingularityGeometry.shouldCaptureOnRelease(
            position: releasePoint,
            releaseVelocity: const Offset(120, 120),
            stageSize: shrunkStage,
            tuning: SkyPhysicsTuning.defaults,
            effectiveMass: 1.0,
            bottomDockHeight: dockHeight,
            keyboardOpen: true,
          ),
          isTrue,
        );
      },
    );

    test(
      'accordion expand and scatterGroup respect 200dp bottomDockHeight without pinning cards over dock',
      () {
        final store = SingularityWorkspaceController();
        addTearDown(store.dispose);
        final singularity = SingularityStageState(store: store);
        final islands = <SkyIslandBody>[];
        final waves = <HorizonWaveRipple>[];
        final engine = SkyIslandsPhysicsEngine(
          singularity: singularity,
          islands: islands,
          waves: waves,
          warmAccent: const Color(0xFFD9A566),
          onEmitWave:
              (
                _,
                _, {
                startRadius = 22.0,
                maxRadius = 64.0,
                durationSec = 0.44,
                isHorizonWave = false,
              }) {},
          hapticsEnabled: false,
        );
        const stageSize = Size(390, 844);
        const safePadding = EdgeInsets.only(top: 44, bottom: 24);
        const dockHeight = 200.0;
        final dockTopWall = stageSize.height - dockHeight - 10.0;

        // 1) Accordion expand on stacked column right above 200dp dock.
        final topCard = SkyIslandBody(
          id: _syntheticCard(1).id,
          card: _syntheticCard(1),
          position: const Offset(180, 520),
          zOrder: 1,
          compactWidth: 180,
        );
        final bottomCard = SkyIslandBody(
          id: _syntheticCard(2).id,
          card: _syntheticCard(2),
          position: const Offset(180, 570),
          zOrder: 2,
          compactWidth: 180,
        );
        islands.addAll(<SkyIslandBody>[topCard, bottomCard]);
        engine.toggleExpandedIsland(
          topCard,
          stageSize: stageSize,
          safePadding: safePadding,
          bottomDockHeight: dockHeight,
        );
        for (var i = 0; i < 90; i++) {
          engine.step(
            dt: 1 / 60,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stageSize,
            safePadding: safePadding,
            bottomDockHeight: dockHeight,
            keyboardOpen: false,
          );
        }
        expect(
          bottomCard.position.dy + SkyIslandBody.compactHeight * 0.5,
          lessThanOrEqualTo(dockTopWall + 1.0),
          reason: 'Accordion neighbor must stay above 200dp dock',
        );

        // 2) scatterGroup on a 3-card fused group right above 200dp dock.
        islands.clear();
        final group = SkyIslandBody(
          id: _syntheticCard(3).id,
          card: _syntheticCard(3),
          position: const Offset(180, 610),
          zOrder: 3,
          compactWidth: 180,
        );
        group.members.addAll(<WorkspaceCardItem>[
          _syntheticCard(4),
          _syntheticCard(5),
        ]);
        islands.add(group);
        var z = 10;
        final scattered = engine.scatterGroup(
          group: group,
          allocateZOrder: () => ++z,
          stageSize: stageSize,
          safePadding: safePadding,
          bottomDockHeight: dockHeight,
        );
        for (var i = 0; i < 90; i++) {
          engine.step(
            dt: 1 / 60,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stageSize,
            safePadding: safePadding,
            bottomDockHeight: dockHeight,
            keyboardOpen: false,
          );
        }
        for (final card in scattered) {
          expect(
            card.position.dy + SkyIslandBody.compactHeight * 0.5,
            lessThanOrEqualTo(dockTopWall + 1.0),
            reason: 'Scattered group card must stay above 200dp dock',
          );
        }
      },
    );
  });
}
