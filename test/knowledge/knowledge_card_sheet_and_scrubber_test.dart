import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_card_sheet.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_semantic_scrubber.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/wire_fixtures.dart';

Widget _wrapNarrowApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: brightness,
        accentId: 'supernova',
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: padding,
          viewPadding: padding,
          viewInsets: viewInsets,
        ),
        child: child!,
      ),
      home: home,
    ),
  );
}

List<String> _collectRenderedTexts(WidgetTester tester) {
  final out = <String>[];
  for (final widget in tester.allWidgets) {
    if (widget is Text) {
      final data = widget.data;
      if (data != null && data.isNotEmpty) {
        out.add(data);
      }
      final span = widget.textSpan;
      if (span != null) {
        final plain = span.toPlainText(includePlaceholders: false);
        if (plain.isNotEmpty) out.add(plain);
      }
    } else if (widget is RichText) {
      final plain = widget.text.toPlainText(includePlaceholders: false);
      if (plain.isNotEmpty) out.add(plain);
    }
  }
  return out;
}

void main() {
  group('Editorial Knowledge Card Reader Sheet', () {
    test('helper labels use clean human copy without internal jargon', () {
      expect(labelForKnowledgeCardKind(KnowledgeCardKind.atomic), 'Note');
      expect(labelForKnowledgeCardKind(KnowledgeCardKind.moc), 'Overview');
      expect(
        labelForKnowledgeEdgeKind(KnowledgeEdgeKind.belongsToMoc),
        isNot(contains('MOC')),
      );

      const anchor = SourceAnchor(
        nodeId: 'node-local',
        sessionId: 'sess-arch',
        entryId: 'entry_9876543210_abcdef',
      );
      expect(
        formatSourceAnchorLabel(
          anchor,
          sessionTitleResolver: (_, _) => 'Architecture Design Review',
        ),
        'Architecture Design Review',
      );
      expect(
        formatSourceAnchorLabel(
          anchor,
          sessionTitleResolver: (_, _) => 'Architecture Design Review',
          includeEntryRef: true,
        ),
        contains('Architecture Design Review'),
      );
    });

    testWidgets(
      'renders Editorial Markdown, SafeArea top clearance, zero jargon, compact float action, and expandable details on 360x792dp',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 20, 0).millisecondsSinceEpoch;
        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs++),
          clock: () => nowMs++,
        );
        addTearDown(service.dispose);

        await service.upsertFolder(
          folderId: 'fld-private',
          name: 'Architecture Notes',
          scope: FolderScope.isolated,
        );

        final mainRes = await service.crystallizeCard(
          cardId: 'kcard-editorial-main',
          title: 'Raft Consensus Durability',
          summary:
              '## Key Takeaways\n\n'
              'Use **randomized timeouts** with `raft_wal` fsync barriers.\n\n'
              '- Heartbeat stability prevents split votes\n'
              '- Snapshot compaction bounds recovery time',
          entities: const <String>['RequestVoteRPC', 'electionTimeoutMs'],
          topicTags: const <String>['distributed-systems', 'consensus'],
          folderId: 'fld-private',
          callerFolderId: 'fld-private',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: 'node-local',
              sessionId: 'sess-design',
              entryId: 'entry_alpha_001',
            ),
            SourceAnchor(
              nodeId: 'node-local',
              sessionId: 'sess-followup',
              entryId: 'entry_beta_002',
            ),
          ],
        );
        expect(mainRes.ok, isTrue, reason: mainRes.error);

        final neighborRes = await service.crystallizeCard(
          cardId: 'kcard-editorial-neighbor',
          title: 'Write-Ahead Log Framing',
          summary: 'Checksummed frames guard against torn writes.',
          folderId: 'fld-private',
          callerFolderId: 'fld-private',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: 'node-local',
              sessionId: 'sess-design',
              entryId: 'entry_alpha_002',
            ),
          ],
        );
        expect(neighborRes.ok, isTrue, reason: neighborRes.error);

        final linkRes = await service.linkEdge(
          fromCardId: 'kcard-editorial-main',
          toCardId: 'kcard-editorial-neighbor',
          kind: KnowledgeEdgeKind.relatedTo,
          callerFolderId: 'fld-private',
        );
        expect(linkRes.ok, isTrue, reason: linkRes.error);

        SourceAnchor? jumpedAnchor;
        KnowledgeCard? floatedCard;

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Center(
                child: Builder(
                  builder: (ctx) => ElevatedButton(
                    key: const ValueKey<String>('open-card-sheet-btn'),
                    onPressed: () => showKnowledgeCardSheet(
                      ctx,
                      knowledgeService: service,
                      cardId: 'kcard-editorial-main',
                      callerFolderId: 'fld-private',
                      sessionTitleResolver: (_, sid) => switch (sid) {
                        'sess-design' => 'Consensus Deep Dive',
                        'sess-followup' => 'Storage Follow-up',
                        _ => null,
                      },
                      onJumpToAnchor: (a) => jumpedAnchor = a,
                      onTearOffToFloatingIsland: (c) => floatedCard = c,
                    ),
                    child: const Text('Open Note'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('open-card-sheet-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // SafeArea top clearance: sheet clears the 44dp top status/header zone.
        final scrollFinder = find.byKey(
          const ValueKey<String>('knowledge-card-sheet-scroll'),
        );
        expect(scrollFinder, findsOneWidget);
        final sheetRect = tester.getRect(scrollFinder);
        expect(sheetRect.top, greaterThanOrEqualTo(44.0));

        // Compact float action replaces giant purple FilledButton.
        expect(find.byType(FilledButton), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-tear-off-btn')),
          findsOneWidget,
        );

        // Editorial Markdown renders cleanly without leaking raw syntax or
        // banned engineering jargon.
        final renderedTexts = _collectRenderedTexts(tester).join('\n');
        expect(renderedTexts, contains('Raft Consensus Durability'));
        expect(renderedTexts, contains('Key Takeaways'));
        expect(renderedTexts, contains('randomized timeouts'));
        expect(renderedTexts, contains('raft_wal'));
        expect(renderedTexts, contains('Heartbeat stability prevents split votes'));
        expect(renderedTexts, isNot(contains('## Key Takeaways')));
        expect(renderedTexts, isNot(contains('**randomized timeouts**')));

        for (final banned in const <String>[
          'Atomic',
          'Auto-MOC',
          'Verbatim Entities',
          'Canonical Tags',
          'Source Anchors',
          'Tear Off to Floating Island',
          'Knowledge Index Lens',
          'Crystallize KB',
        ]) {
          expect(
            renderedTexts,
            isNot(contains(banned)),
            reason: 'Banned jargon "$banned" must not appear in reader sheet',
          );
        }

        // Database debug sections stay tucked away until details toggle.
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-details-panel')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-entities-section')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-graph-section')),
          findsNothing,
        );

        // Inline subtle #tags and clean understated footer without #entry_id.
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-tags-inline')),
          findsOneWidget,
        );
        expect(find.text('From · Consensus Deep Dive ↗'), findsOneWidget);
        expect(renderedTexts, isNot(contains('#entry_alpha_001')));

        // Tap details toggle -> reveals metadata, key terms, linked notes, and
        // extra sources (still with zero banned jargon).
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-sheet-details-toggle')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-details-panel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-entities-section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-graph-section')),
          findsOneWidget,
        );
        expect(find.text('RequestVoteRPC'), findsOneWidget);
        expect(find.text('Write-Ahead Log Framing'), findsOneWidget);
        expect(find.text('From · Storage Follow-up ↗'), findsOneWidget);

        final detailsTexts = _collectRenderedTexts(tester).join('\n');
        for (final banned in const <String>[
          'Atomic',
          'Auto-MOC',
          'Verbatim Entities',
          'Canonical Tags',
          'Source Anchors',
          'Tear Off to Floating Island',
        ]) {
          expect(detailsTexts, isNot(contains(banned)));
        }

        // Navigate into linked neighbor card and back via top-bar back button.
        final edgeFinder = find.text('Write-Ahead Log Framing');
        await tester.ensureVisible(edgeFinder);
        await tester.tap(edgeFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('kb-sheet-back-btn')),
          findsOneWidget,
        );
        expect(
          tester.widget<Text>(find.byKey(const ValueKey<String>('kb-sheet-title'))).data,
          'Write-Ahead Log Framing',
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('kb-sheet-back-btn')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<Text>(find.byKey(const ValueKey<String>('kb-sheet-title'))).data,
          'Raft Consensus Durability',
        );

        // Tap primary footer source -> pops sheet & triggers onJumpToAnchor.
        final footerFinder = find.byKey(
          const ValueKey<String>(
            'kb-sheet-anchor-node-local::sess-design::entry_alpha_001',
          ),
        );
        await tester.ensureVisible(footerFinder);
        await tester.tap(footerFinder);
        await tester.pumpAndSettle();
        expect(jumpedAnchor, isNotNull);
        expect(jumpedAnchor!.sessionId, 'sess-design');
        expect(jumpedAnchor!.entryId, 'entry_alpha_001');

        // Re-open and test compact float-to-canvas button.
        await tester.tap(
          find.byKey(const ValueKey<String>('open-card-sheet-btn')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-sheet-tear-off-btn')),
        );
        await tester.pumpAndSettle();
        expect(floatedCard?.id, 'kcard-editorial-main');
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('KnowledgeSemanticScrubber denoising, throttling & convergence', () {
    test(
      'aggregates 1,257 landmarks into bounded sparse ticks with gold priority and zero toolOrBranch ticks',
      () {
        final raw = <SemanticScrubberLandmark>[];
        // 700 noisy tool calls + 549 user turns + 8 gold knowledge cards = 1,257.
        for (var i = 0; i < 700; i++) {
          raw.add(
            SemanticScrubberLandmark(
              fraction: i / 699.0,
              kind: SemanticScrubberLandmarkKind.toolOrBranch,
              label: 'Tool step $i',
              entryId: 'tool_$i',
            ),
          );
        }
        for (var i = 0; i < 549; i++) {
          raw.add(
            SemanticScrubberLandmark(
              fraction: i / 548.0,
              kind: SemanticScrubberLandmarkKind.userTurn,
              label: 'User turn $i',
              entryId: 'user_$i',
            ),
          );
        }
        // 8 gold cards, including 2 colliding inside the same 12dp bucket at ~0.50
        // and others directly colliding with userTurn fractions.
        const goldFractions = <double>[
          0.05,
          0.20,
          0.35,
          0.50,
          0.505,
          0.65,
          0.80,
          0.95,
        ];
        for (var i = 0; i < goldFractions.length; i++) {
          raw.add(
            SemanticScrubberLandmark(
              fraction: goldFractions[i],
              kind: SemanticScrubberLandmarkKind.knowledgeCard,
              label: 'Gold Note $i',
              cardId: 'card_$i',
              entryId: 'gold_$i',
            ),
          );
        }
        expect(raw.length, 1257);

        const railHeight = 540.0;
        const minSpacing = 12.0;
        final aggregated = aggregateSemanticScrubberLandmarks(
          raw,
          railHeight: railHeight,
          minBucketSpacingDp: minSpacing,
          maxUserTurnDividers: 16,
        );

        // Zero blue tool ticks ever survive aggregation.
        expect(
          aggregated.where(
            (l) => l.kind == SemanticScrubberLandmarkKind.toolOrBranch,
          ),
          isEmpty,
        );

        final goldTicks = aggregated
            .where((l) => l.kind == SemanticScrubberLandmarkKind.knowledgeCard)
            .toList(growable: false);
        final userTicks = aggregated
            .where((l) => l.kind == SemanticScrubberLandmarkKind.userTurn)
            .toList(growable: false);

        // 7 distinct gold buckets survive (0.50 & 0.505 collapse into 1 bucket).
        expect(goldTicks.length, 7);
        expect(userTicks.length, lessThanOrEqualTo(16));
        expect(aggregated.length, lessThanOrEqualTo(24));

        // Verify minimum vertical pixel separation so ticks never stack into a barcode.
        const usableH = railHeight - 16.0;
        for (var i = 1; i < aggregated.length; i++) {
          final prevY = 8.0 + aggregated[i - 1].fraction * usableH;
          final currY = 8.0 + aggregated[i].fraction * usableH;
          expect(
            currY - prevY,
            greaterThanOrEqualTo(minSpacing * 0.80),
            reason: 'Adjacent ticks must remain visually separated',
          );
        }

        // Gold priority: no userTurn tick appears within minSpacing of any gold tick.
        for (final g in goldTicks) {
          final gy = 8.0 + g.fraction * usableH;
          for (final u in userTicks) {
            final uy = 8.0 + u.fraction * usableH;
            expect((gy - uy).abs(), greaterThanOrEqualTo(minSpacing));
          }
        }

        // Stress test: even 1,257 gold cards collapse to bounded bucket count.
        final allGold = List<SemanticScrubberLandmark>.generate(
          1257,
          (i) => SemanticScrubberLandmark(
            fraction: i / 1256.0,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Card $i',
            cardId: 'c_$i',
          ),
        );
        final denseGoldAgg = aggregateSemanticScrubberLandmarks(
          allGold,
          railHeight: railHeight,
          minBucketSpacingDp: minSpacing,
        );
        expect(
          denseGoldAgg.length,
          lessThanOrEqualTo((usableH / minSpacing).floor() + 1),
        );
      },
    );

    testWidgets(
      'is invisible at rest with 0 active tickers, moves Preview Pill smoothly while throttling drag jumps, and settles cleanly',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final landmarks = <SemanticScrubberLandmark>[
          const SemanticScrubberLandmark(
            fraction: 0.12,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'WAL Recovery Design',
            cardId: 'card-wal',
            entryId: 'e1',
            timestampLabel: '21:04',
          ),
          for (var i = 0; i < 40; i++)
            SemanticScrubberLandmark(
              fraction: i / 39.0,
              kind: SemanticScrubberLandmarkKind.toolOrBranch,
              label: 'Noisy Tool $i',
              entryId: 't_$i',
            ),
          for (var i = 0; i < 30; i++)
            SemanticScrubberLandmark(
              fraction: i / 29.0,
              kind: SemanticScrubberLandmarkKind.userTurn,
              label: 'Question turn $i',
              entryId: 'u_$i',
              timestampLabel: '21:${(10 + i).toString().padLeft(2, '0')}',
            ),
        ];

        final scrubFractions = <double>[];
        final commitFractions = <double>[];
        SemanticScrubberLandmark? selectedLandmark;

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Stack(
                children: [
                  ListView.builder(
                    controller: scrollController,
                    reverse: true,
                    itemCount: 80,
                    itemBuilder: (_, idx) => SizedBox(
                      height: 64,
                      child: Text('Item $idx'),
                    ),
                  ),
                  Positioned(
                    right: 2,
                    top: 60,
                    bottom: 60,
                    child: KnowledgeSemanticScrubber(
                      scrollController: scrollController,
                      landmarks: landmarks,
                      surface: PolyglotSurfaceTheme.room(
                        RoomStyle.editorialNight,
                      ),
                      isDark: true,
                      onScrubToFraction: (fraction) {
                        scrubFractions.add(fraction);
                        if (scrollController.hasClients) {
                          final maxExtent =
                              scrollController.position.maxScrollExtent;
                          scrollController.jumpTo(
                            ((1.0 - fraction) * maxExtent)
                                .clamp(0.0, maxExtent)
                                .toDouble(),
                          );
                        }
                      },
                      onCommitScrub: commitFractions.add,
                      onSelectLandmark: (l) => selectedLandmark = l,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrubberFinder = find.byType(KnowledgeSemanticScrubber);
        final scrubberState = tester.state<KnowledgeSemanticScrubberState>(
          scrubberFinder,
        );

        // Invisible at rest, strictly 0 active tickers and 0 timers.
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.isInteractiveForTesting, isFalse);
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.hasPendingIdleTimerForTesting, isFalse);
        expect(scrubberState.hasPendingThrottleTimerForTesting, isFalse);
        expect(
          find.byKey(const ValueKey<String>('knowledge-semantic-scrubber-rail')),
          findsNothing,
        );

        // Reveal the scrubber naturally by scrolling the timeline slightly.
        scrollController.jumpTo(40.0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        expect(scrubberState.visibilityForTesting, greaterThan(0.5));
        expect(scrubberState.isInteractiveForTesting, isTrue);

        // Perform 16 rapid micro-drags along the visible rail to the gold KB card (~0.12).
        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        final rect = tester.getRect(hitZone);
        final geometry = SemanticScrubberTrackGeometry(railHeight: rect.height);
        final startY = rect.top + geometry.fractionToDy(0.95);
        final endY = rect.top + geometry.fractionToDy(0.12);
        final gesture = await tester.startGesture(
          Offset(rect.center.dx, startY),
        );
        await tester.pump(const Duration(milliseconds: 16));

        const dragSteps = 16;
        for (var step = 1; step <= dragSteps; step++) {
          final t = step / dragSteps;
          final y = startY + (endY - startY) * t;
          await gesture.moveTo(Offset(rect.center.dx, y));
          await tester.pump(const Duration(milliseconds: 10));
        }

        // Preview Pill visible with timestamp + card title + gold dot and ZERO
        // debug badges (KB / STEP / YOU).
        expect(
          find.byKey(
            const ValueKey<String>('knowledge-semantic-scrubber-callout'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('knowledge-semantic-scrubber-gold-dot'),
          ),
          findsOneWidget,
        );
        expect(find.text('WAL Recovery Design'), findsOneWidget);
        expect(find.text('21:04'), findsOneWidget);
        expect(find.text('KB'), findsNothing);
        expect(find.text('STEP'), findsNothing);
        expect(find.text('YOU'), findsNothing);

        // Throttled: 16 micro-drag events over 160ms must NOT invoke
        // onScrubToFraction on every frame!
        final callsDuringDrag = scrubFractions.length;
        expect(callsDuringDrag, greaterThanOrEqualTo(1));
        expect(callsDuringDrag, lessThan(dragSteps ~/ 2));
        expect(commitFractions, isEmpty);

        // Release commits final jump & selects gold card.
        await gesture.up();
        await tester.pump();
        expect(commitFractions.length, 1);
        expect(selectedLandmark?.cardId, 'card-wal');
        expect(scrubberState.hasPendingThrottleTimerForTesting, isFalse);

        // Settles back to invisible with 0 active tickers after idle delay.
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pumpAndSettle();
        expect(scrubberState.visibilityForTesting, 0.0);
        expect(scrubberState.isTickerActiveForTesting, isFalse);
        expect(scrubberState.hasPendingIdleTimerForTesting, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'supports release-only mode and bounded secondary convergence when variable-height ListView maxScrollExtent shifts',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        var expandDynamicHeights = false;
        late StateSetter rebuildHost;
        final scrubCalls = <double>[];

        final landmarks = const <SemanticScrubberLandmark>[
          SemanticScrubberLandmark(
            fraction: 0.25,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Variable Height Anchor',
            cardId: 'card-var',
          ),
        ];

        await tester.pumpWidget(
          _wrapNarrowApp(
            StatefulBuilder(
              builder: (context, setState) {
                rebuildHost = setState;
                return Scaffold(
                  body: Stack(
                    children: [
                      ListView.builder(
                        controller: scrollController,
                        reverse: true,
                        itemCount: 40,
                        itemBuilder: (_, idx) => SizedBox(
                          height: expandDynamicHeights ? 120 : 60,
                          child: Text('Row $idx'),
                        ),
                      ),
                      Positioned(
                        right: 2,
                        top: 60,
                        bottom: 60,
                        child: KnowledgeSemanticScrubber(
                          scrollController: scrollController,
                          landmarks: landmarks,
                          surface: PolyglotSurfaceTheme.room(
                        RoomStyle.editorialNight,
                      ),
                          isDark: true,
                          scrubOnlyOnRelease: true,
                          onScrubToFraction: (fraction) {
                            scrubCalls.add(fraction);
                            if (scrollController.hasClients) {
                              final maxExtent =
                                  scrollController.position.maxScrollExtent;
                              scrollController.jumpTo(
                                ((1.0 - fraction) * maxExtent)
                                    .clamp(0.0, maxExtent)
                                    .toDouble(),
                              );
                            }
                            if (!expandDynamicHeights) {
                              // Simulate variable-height Markdown/media items
                              // expanding maxScrollExtent after the first jump.
                              rebuildHost(() => expandDynamicHeights = true);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Reveal scrubber by scrolling slightly before scrubbing the visible rail.
        scrollController.jumpTo(40.0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        final rect = tester.getRect(hitZone);
        final geometry = SemanticScrubberTrackGeometry(railHeight: rect.height);
        final gesture = await tester.startGesture(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.95)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        await gesture.moveTo(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.25)),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Release-only mode: zero scrub calls while dragging.
        expect(scrubCalls, isEmpty);
        expect(find.text('Variable Height Anchor'), findsOneWidget);

        // Release triggers commit + 1 secondary convergence pass after
        // maxScrollExtent expands from ~2400 to ~4800.
        await gesture.up();
        await tester.pump();
        await tester.pump();
        await tester.pump();

        expect(scrubCalls.length, 2);
        final expectedOffset =
            (1.0 - 0.25) * scrollController.position.maxScrollExtent;
        expect(scrollController.offset, closeTo(expectedOffset, 2.0));

        // Settles cleanly with 0 active tickers.
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pumpAndSettle();
        final state = tester.state<KnowledgeSemanticScrubberState>(
          find.byType(KnowledgeSemanticScrubber),
        );
        expect(state.isTickerActiveForTesting, isFalse);
        expect(state.visibilityForTesting, 0.0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'R3: releasing drag far from sparse landmarks does NOT jump to an arbitrary un-snapped fraction, while releasing near a landmark commits that exact previewed landmark',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final landmarks = const <SemanticScrubberLandmark>[
          SemanticScrubberLandmark(
            fraction: 0.08,
            kind: SemanticScrubberLandmarkKind.knowledgeCard,
            label: 'Top Early Note',
            cardId: 'card-top',
            entryId: 'e-top',
          ),
        ];

        final committedFractions = <double>[];
        final selectedLandmarks = <SemanticScrubberLandmark>[];

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Stack(
                children: [
                  ListView.builder(
                    controller: scrollController,
                    reverse: true,
                    itemCount: 80,
                    itemBuilder: (_, idx) => SizedBox(
                      height: 60,
                      child: Text('Turn $idx'),
                    ),
                  ),
                  Positioned(
                    right: 2,
                    top: 60,
                    bottom: 60,
                    child: KnowledgeSemanticScrubber(
                      scrollController: scrollController,
                      landmarks: landmarks,
                      surface: PolyglotSurfaceTheme.room(
                        RoomStyle.editorialNight,
                      ),
                      isDark: true,
                      scrubOnlyOnRelease: true,
                      onScrubToFraction: committedFractions.add,
                      onSelectLandmark: selectedLandmarks.add,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Reveal scrubber by scrolling slightly first.
        scrollController.jumpTo(40.0);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        final hitZone = find.byKey(
          const ValueKey<String>('knowledge-semantic-scrubber-hit-zone'),
        );
        final rect = tester.getRect(hitZone);
        final geometry = SemanticScrubberTrackGeometry(railHeight: rect.height);

        // Drag and release at ~0.72 (far outside snap radius of 0.08) ->
        // no preview pill shown and releasing does NOT jump!
        final gesture = await tester.startGesture(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.50)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.moveTo(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.72)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          find.byKey(
            const ValueKey<String>('knowledge-semantic-scrubber-callout'),
          ),
          findsNothing,
        );
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 32));

        expect(committedFractions, isEmpty);
        expect(selectedLandmarks, isEmpty);

        // Now drag and release within gold snap tolerance of 0.08 (~0.10) ->
        // previews 'Top Early Note' and commits that exact landmark!
        final snapGesture = await tester.startGesture(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.30)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await snapGesture.moveTo(
          Offset(rect.center.dx, rect.top + geometry.fractionToDy(0.10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('Top Early Note'), findsOneWidget);
        await snapGesture.up();
        await tester.pump(const Duration(milliseconds: 1200));
        await tester.pumpAndSettle();

        expect(committedFractions, hasLength(1));
        expect(committedFractions.single, closeTo(0.08, 0.001));
        expect(selectedLandmarks, hasLength(1));
        expect(selectedLandmarks.single.cardId, equals('card-top'));
      },
    );
  });
}
