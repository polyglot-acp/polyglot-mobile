import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/widgets/liquid_spring_physics.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_engine.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';

import '../support/wire_fixtures.dart';
import 'domain_test_helpers.dart';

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

SkyIslandsPhysicsEngine _createEngine({
  required SingularityWorkspaceController store,
  required List<SkyIslandBody> islands,
  required List<HorizonWaveRipple> waves,
}) {
  return SkyIslandsPhysicsEngine(
    singularity: SingularityStageState(store: store),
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
}

void main() {
  group('Quoted prompt formatting, parsing & Markdown preview stripping', () {
    test('formatPromptWithQuote skips shell/compact and parseQuotedUserPrompt handles multi-segment, callouts & code blocks', () {
      expect(
        formatPromptWithQuote('Expand?', 'Line 1\nLine 2'),
        '> Line 1\n> Line 2\n\nExpand?',
      );
      expect(formatPromptWithQuote('Plain', null), 'Plain');
      expect(formatPromptWithQuote('Plain', '   '), 'Plain');
      expect(formatPromptWithQuote('! git status', 'Quoted'), '! git status');
      expect(formatPromptWithQuote('/compact', 'Quoted'), '/compact');

      final tenCards = <WorkspaceCardItem>[for (var i = 1; i <= 10; i++) _syntheticCard(i)];
      final tenSnippet = SingularityWorkspaceController.formatCardsForQuote(
        tenCards,
        currentSessionId: 'other-session',
      );
      final parsedTen = parseQuotedUserPrompt(formatPromptWithQuote('Boom', tenSnippet));
      expect(parsedTen.hasQuotes, isTrue);
      expect(parsedTen.segments, hasLength(10));
      expect(parsedTen.userBody, 'Boom');
      expect(parsedTen.segments.last.body, contains('Full context paragraph number 10'));

      expect(parseQuotedUserPrompt('Just normal text').hasQuotes, isFalse);

      // GitHub callouts and fenced TOML/JSON brackets must not split into bogus segments.
      final callout = parseQuotedUserPrompt(
        '> [Source · Assistant · 10:01]\n> [!NOTE]\n> Keep TLS enabled.\n\nConfirm?',
      );
      expect(callout.segments, hasLength(1));
      expect(callout.segments.single.source, 'Source · Assistant · 10:01');
      expect(callout.userBody, 'Confirm?');

      const fencedToml =
          '[Config · Assistant · 10:02]\n'
          '```toml\n[dependencies]\ntokio = "1.0"\n```\n'
          '```json\n[1, 2, 3]\n```';
      final parsedToml = parseQuotedUserPrompt(formatPromptWithQuote('Update?', fencedToml));
      expect(parsedToml.segments, hasLength(1));
      expect(parsedToml.segments.single.body, contains('[dependencies]'));
      expect(parsedToml.segments.single.body, contains('[1, 2, 3]'));
    });

    test('formatQuotePreviewText strips lightweight Markdown and WorkspaceCardItem prioritizes user body over quote headers', () {
      const raw =
          '### Physics\n'
          '- **Zero-shift**: uses `atan2` and `compute_upper_half`\n'
          '- See [ADR](https://example.com/adr) and <mark>bounds</mark>\n'
          '> [!NOTE]\n'
          '> Keep _italic_ and ~~strike~~ clean';
      final preview = formatQuotePreviewText(raw);
      expect(preview, contains('Physics'));
      expect(preview, contains('• Zero-shift: uses atan2 and compute_upper_half'));
      expect(preview, contains('• See ADR and bounds'));
      expect(preview, isNot(contains('**')));
      expect(preview, isNot(contains('`')));
      expect(preview, isNot(contains('<mark>')));
      expect(preview, isNot(contains('[!NOTE]')));

      final withBody = WorkspaceCardItem.fromTranscriptEntry(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-q',
        sessionTitle: 'QA',
        entry: HubRemoteTranscriptEntry(
          id: 'u-1',
          type: 'user_prompt',
          text: '> [Assistant · 21:50]\n> - **Heading**\n>\nLooks right?',
          timestamp: DateTime.utc(2026, 12, 25, 13, 50),
        ),
      );
      expect(withBody!.title, 'Looks right?');
      expect(withBody.fullText, contains('[Assistant · 21:50]'));

      final quoteOnly = WorkspaceCardItem.fromTranscriptEntry(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-q',
        sessionTitle: 'QA',
        entry: HubRemoteTranscriptEntry(
          id: 'u-2',
          type: kWireUserPrompt,
          text: '> [Assistant · 21:50]\n> - **Core Fix Plan**\n',
          timestamp: DateTime.utc(2026, 12, 25, 13, 51),
        ),
      );
      expect(quoteOnly!.title, 'Core Fix Plan');
      expect(quoteOnly.title, isNot(contains('[Assistant · 21:50]')));
    });

    testWidgets('QuotedContextPill collapses multi-segment quotes and expands cleanly on tap', (tester) async {
      final segments = <QuotedPromptSegment>[
        for (var i = 1; i <= 5; i++)
          QuotedPromptSegment(
            source: 'Spec · Assistant · 21:5$i',
            title: 'Invariant #$i',
            body: '- **Invariant #$i** with `atan2`\n- Extra detail line #$i for overflow.',
          ),
      ];
      await tester.pumpWidget(
        wrapDomainTestApp(
          Scaffold(
            body: SizedBox(
              width: 320,
              child: QuotedContextPill(
                segments: segments,
                isRoomMode: true,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('user-quote-pill-multi')), findsOneWidget);
      expect(find.textContaining('Invariant #1'), findsNothing);

      await tester.tap(find.byKey(const ValueKey<String>('user-quote-pill-multi')));
      await tester.pumpAndSettle();
      expect(find.textContaining('• Invariant #1 with atan2'), findsOneWidget);
      expect(find.textContaining('**Invariant #1**'), findsNothing);
    });
  });

  group('Workspace physics: dock bottom wall, keyboard lift & upper-half capacity geometry', () {
    test('uncaptured island, accordion expand, and scatterGroup all obey 200dp dock bottom wall', () {
      final store = SingularityWorkspaceController();
      addTearDown(store.dispose);
      final islands = <SkyIslandBody>[];
      final waves = <HorizonWaveRipple>[];
      final engine = _createEngine(store: store, islands: islands, waves: waves);
      const stageSize = Size(390, 844);
      const safePadding = EdgeInsets.only(top: 44, bottom: 24);
      const dockHeight = 200.0;
      final dockTopWall = stageSize.height - dockHeight - 10.0;

      // 1. Rebound from inside dock zone.
      final body = SkyIslandBody(
        id: _syntheticCard(1).id,
        card: _syntheticCard(1),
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
      expect(body.position.dy + SkyIslandBody.compactHeight * 0.5, lessThanOrEqualTo(dockTopWall + 1.0));
      expect(store.isEmpty, isTrue);

      // 2. Accordion expand above dock wall.
      islands.clear();
      final topCard = SkyIslandBody(id: _syntheticCard(1).id, card: _syntheticCard(1), position: const Offset(180, 520), zOrder: 1, compactWidth: 180);
      final bottomCard = SkyIslandBody(id: _syntheticCard(2).id, card: _syntheticCard(2), position: const Offset(180, 570), zOrder: 2, compactWidth: 180);
      islands.addAll(<SkyIslandBody>[topCard, bottomCard]);
      engine.toggleExpandedIsland(topCard, stageSize: stageSize, safePadding: safePadding, bottomDockHeight: dockHeight);
      for (var i = 0; i < 90; i++) {
        engine.step(dt: 1 / 60, tuning: SkyPhysicsTuning.defaults, stageSize: stageSize, safePadding: safePadding, bottomDockHeight: dockHeight, keyboardOpen: false);
      }
      expect(bottomCard.position.dy + SkyIslandBody.compactHeight * 0.5, lessThanOrEqualTo(dockTopWall + 1.0));

      // 3. scatterGroup above dock wall.
      islands.clear();
      final group = SkyIslandBody(id: _syntheticCard(3).id, card: _syntheticCard(3), position: const Offset(180, 610), zOrder: 3, compactWidth: 180);
      group.members.addAll(<WorkspaceCardItem>[_syntheticCard(4), _syntheticCard(5)]);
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
        engine.step(dt: 1 / 60, tuning: SkyPhysicsTuning.defaults, stageSize: stageSize, safePadding: safePadding, bottomDockHeight: dockHeight, keyboardOpen: false);
      }
      for (final card in scattered) {
        expect(card.position.dy + SkyIslandBody.compactHeight * 0.5, lessThanOrEqualTo(dockTopWall + 1.0));
      }
    });

    test('soft keyboard lifts singularity capture throat and upper-half grid capacity scales monotonically by viewport', () {
      const shrunkStage = Size(390, 544);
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
      expect(
        kbCenter.dy - SkyIslandsSingularityGeometry.horizonRadius(shrunkStage),
        lessThan(shrunkStage.height - dockHeight),
      );
      expect(
        SkyIslandsSingularityGeometry.shouldCaptureOnRelease(
          position: Offset(shrunkStage.width - 36.0, kbCenter.dy - 36.0),
          releaseVelocity: const Offset(120, 120),
          stageSize: shrunkStage,
          tuning: SkyPhysicsTuning.defaults,
          effectiveMass: 1.0,
          bottomDockHeight: dockHeight,
          keyboardOpen: true,
        ),
        isTrue,
      );

      const dockH = 96.0;
      final kbGrid = SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
        stageSize: const Size(360, 420),
        safePadding: const EdgeInsets.only(top: 24),
        bottomDockHeight: dockH,
      );
      final compact360 = SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
        stageSize: const Size(360, 640),
        safePadding: const EdgeInsets.only(top: 24, bottom: 20),
        bottomDockHeight: dockH,
      );
      final phone360 = SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
        stageSize: const Size(360, 800),
        safePadding: const EdgeInsets.only(top: 36, bottom: 24),
        bottomDockHeight: dockH,
      );
      final tall412 = SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
        stageSize: const Size(412, 915),
        safePadding: const EdgeInsets.only(top: 36, bottom: 24),
        bottomDockHeight: dockH,
      );
      final tablet = SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
        stageSize: const Size(768, 1024),
        safePadding: const EdgeInsets.only(top: 24, bottom: 20),
        bottomDockHeight: dockH,
      );

      expect(phone360.columns, 2);
      expect(tablet.columns, greaterThanOrEqualTo(3));
      expect(kbGrid.capacity, lessThan(compact360.capacity));
      expect(compact360.capacity, lessThan(phone360.capacity));
      expect(phone360.capacity, lessThan(tall412.capacity));
      expect(tall412.capacity, lessThan(tablet.capacity));

      for (final grid in <SkyIslandsUpperHalfGrid>[kbGrid, compact360, phone360, tall412, tablet]) {
        expect(grid.slots, hasLength(grid.capacity));
        final maxBottomY = grid.usableTop + grid.usableHeight * 0.56;
        for (final slot in grid.slots) {
          expect(slot.dy + grid.cardHeight * 0.5, lessThanOrEqualTo(maxBottomY + 1.0));
        }
      }
    });

    test('LiquidSpringPhysics enforces monotonic rubber-banding, area-preserving squash/stretch & bounded rebound', () {
      expect(LiquidSpringPhysics.rubberBand(0), 0.0);
      expect(LiquidSpringPhysics.rubberBand(-10), 0.0);
      final r20 = LiquidSpringPhysics.rubberBand(20);
      final r40 = LiquidSpringPhysics.rubberBand(40);
      expect(r40, greaterThan(r20));
      expect(r40 - r20, lessThan(r20));
      final sq = LiquidSpringPhysics.squashAndStretch(0.5);
      expect(sq.scaleX * sq.scaleY, closeTo(1.0, 0.03));
      final sim = LiquidSpringPhysics.createReboundSimulation(start: 48.0, velocity: 180.0);
      expect(sim.isDone(1.5), isTrue);
    });
  });

  group('KnowledgeCard workspace contract, reorder & SingularityDeckTab', () {
    test('WorkspaceCardItem.fromKnowledgeCard strips Markdown for preview and preserves provenance', () {
      final card = KnowledgeCard(
        id: 'card-tt-01',
        folderId: 'folder-tt',
        title: '## **Backhand Loop** Mechanics',
        summary:
            '### Key Drill\n'
            '- **Wrist snap** at [apex](https://example.com) with `D09C`\n'
            '> [!TIP]\n'
            '> Keep elbow forward and <mark>relaxed</mark>.',
        anchors: const <SourceAnchor>[
          SourceAnchor(
            nodeId: 'node-home',
            sessionId: 'sess-tt',
            entryId: 'entry-98',
          ),
        ],
        createdAtMs: 1766700000000,
        updatedAtMs: 1766703600000,
      );

      final item = WorkspaceCardItem.fromKnowledgeCard(
        card,
        folderName: 'Table Tennis',
      );
      expect(item.id, 'kb::card-tt-01');
      expect(item.kind, WorkspaceCardKind.knowledge);
      expect(item.isKnowledgeCard, isTrue);
      expect(item.knowledgeCardId, 'card-tt-01');
      expect(item.roleLabel, 'Knowledge');
      expect(item.nodeId, 'node-home');
      expect(item.sessionId, 'sess-tt');
      expect(item.entryId, 'entry-98');
      expect(item.sessionTitle, 'Table Tennis');
      expect(item.title, 'Backhand Loop Mechanics');
      expect(item.preview, isNot(contains('###')));
      expect(item.preview, isNot(contains('**')));
      expect(item.preview, isNot(contains('`')));
      expect(item.preview, isNot(contains('<mark>')));
      expect(item.preview, isNot(contains('[!TIP]')));
      expect(item.preview, contains('Key Drill'));
      expect(item.preview, contains('Wrist snap at apex with D09C'));

      final quoted = SingularityWorkspaceController.formatCardsForQuote(
        <WorkspaceCardItem>[item],
      );
      expect(quoted, startsWith('[Knowledge · Backhand Loop Mechanics]\n'));
      expect(quoted, contains('Key Drill'));
    });

    test('SingularityWorkspaceController.reorder & activeDeckTab notify deterministically', () {
      final controller = SingularityWorkspaceController();
      addTearDown(controller.dispose);
      var notifications = 0;
      controller.addListener(() => notifications++);

      expect(controller.activeDeckTab, SingularityDeckTab.blackHole);
      expect(controller.toggleDeckTab(), SingularityDeckTab.knowledge);
      expect(controller.activeDeckTab, SingularityDeckTab.knowledge);
      expect(notifications, 1);

      controller.setActiveDeckTab(SingularityDeckTab.knowledge);
      expect(notifications, 1);
      controller.setActiveDeckTab(SingularityDeckTab.blackHole);
      expect(controller.activeDeckTab, SingularityDeckTab.blackHole);
      expect(notifications, 2);

      controller.collectMembers(<WorkspaceCardItem>[_syntheticCard(1)]);
      controller.collectMembers(<WorkspaceCardItem>[_syntheticCard(2)]);
      controller.collectMembers(<WorkspaceCardItem>[_syntheticCard(3)]);
      final beforeReorder = notifications;

      expect(controller.reorder(0, 2), isTrue);
      expect(
        controller.collected.map((e) => e.head.entryId).toList(),
        <String>['entry-2', 'entry-3', 'entry-1'],
      );
      expect(notifications, beforeReorder + 1);

      expect(controller.reorder(1, 1), isFalse);
      expect(controller.reorder(-1, 0), isFalse);
      expect(controller.reorder(99, 0), isFalse);
      expect(notifications, beforeReorder + 1);
    });
  });
}
