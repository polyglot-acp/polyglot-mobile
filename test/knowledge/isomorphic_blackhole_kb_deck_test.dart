import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_deck_sheet.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_overlay_layers.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_stage_controller.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/wire_fixtures.dart';

const List<String> _kBannedUiStrings = <String>[
  'Knowledge Index Lens',
  'Atomic',
  'Auto-MOC',
  'Crystallize → KB',
  'Crystallize KB',
  'Verbatim Entities',
  'Canonical Tags',
  'Source Anchors',
  'New Session',
  '新会话',
  '带去引用',
  '单吐',
  'Jump ↗',
];

Widget _wrapNarrowApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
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
      builder: (context, body) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: body!,
      ),
      home: Scaffold(body: child),
    ),
  );
}

PolyglotSurfaceTheme _surfaceFor(BuildContext context) {
  final colors = Theme.of(context).extension<PolyglotColors>()!;
  return PolyglotSurfaceTheme.studio(colors);
}

WorkspaceCardItem _makeItem({
  required String id,
  required String title,
  required String text,
  String sessionId = 'sess-alpha',
  String sessionTitle = 'Alpha Session',
}) {
  return WorkspaceCardItem(
    id: id,
    nodeId: 'local-node',
    nodeName: 'Local',
    sessionId: sessionId,
    sessionTitle: sessionTitle,
    entryId: 'entry-$id',
    role: 'assistant',
    kind: WorkspaceCardKind.assistant,
    title: title,
    preview: text,
    fullText: text,
    timestamp: '10:00',
  );
}

Future<({MobileKnowledgeService service, KnowledgeCard note, KnowledgeCard moc})>
_makeSeededKnowledgeService() async {
  var nowMs = DateTime.utc(2026, 12, 27, 10, 0).millisecondsSinceEpoch;
  final store = MobileKnowledgeStore(clock: () => nowMs++);
  final service = MobileKnowledgeService(store: store, clock: () => nowMs++);

  final folderRes = await service.upsertFolder(
    folderId: 'folder-systems',
    name: 'Systems',
  );
  expect(folderRes.ok, isTrue);

  final noteRes = await service.crystallizeFromAnchors(
    anchors: const <SourceAnchor>[
      SourceAnchor(
        nodeId: 'local-node',
        sessionId: 'sess-alpha',
        entryId: 'e-wal',
      ),
    ],
    title: '## **WAL Durability** `fsync`',
    summary:
        '- Ensure **fsync** before snapshot commit\n'
        '- Deduplicate `SourceAnchor` keys cleanly',
    folderId: 'folder-systems',
    topicTags: const <String>['storage'],
  );
  expect(noteRes.ok, isTrue);
  final note = service.getCard(noteRes.entityId!)!;

  final mocRes = await service.crystallizeCard(
    title: '## Storage Overview',
    summary:
        '**Index** of `WAL` durability and snapshot invariants [#${note.id}].',
    kind: KnowledgeCardKind.moc,
    folderId: 'folder-systems',
    topicTags: const <String>['storage', 'architecture'],
    anchors: const <SourceAnchor>[
      SourceAnchor(
        nodeId: 'local-node',
        sessionId: 'sess-alpha',
        entryId: 'e-moc',
      ),
    ],
  );
  expect(mocRes.ok, isTrue, reason: mocRes.error);
  final moc = service.getCard(mocRes.entityId!)!;
  return (service: service, note: note, moc: moc);
}

void _expectNoBannedStrings(WidgetTester tester) {
  final allTexts = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data ?? '')
      .join('\n');
  for (final banned in _kBannedUiStrings) {
    expect(
      allTexts.contains(banned),
      isFalse,
      reason: 'Found banned UI string "$banned" in rendered deck:\n$allTexts',
    );
  }
}

void main() {
  group('Isomorphic Black Hole ⇄ KB Deck (360x792dp Gate)', () {
    testWidgets(
      'renders both tabs at 360x792dp with zero overflow, zero banned jargon, zero card action buttons, compact search toggle, and stripped Markdown previews',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final kb = await _makeSeededKnowledgeService();
        addTearDown(kb.service.dispose);

        final bhItems = <SingularityCollectedEntry>[
          SingularityCollectedEntry(
            members: <WorkspaceCardItem>[
              _makeItem(
                id: 'c1',
                title: '## **Raft** `Leader` Notes',
                text: '- **Term** monotonicity\n- Check `commitIndex` before apply',
              ),
            ],
          ),
          SingularityCollectedEntry(
            members: <WorkspaceCardItem>[
              _makeItem(
                id: 'c2',
                title: '### Quorum Recovery',
                text: 'Verify **quorum** intersection after partition heal.',
                sessionId: 'sess-beta',
                sessionTitle: 'Beta Session',
              ),
            ],
          ),
        ];

        await tester.pumpWidget(
          _wrapNarrowApp(
            Builder(
              builder: (context) => Align(
                alignment: Alignment.bottomCenter,
                child: SingularityDeckSheet(
                  items: bhItems,
                  surface: _surfaceFor(context),
                  isDark: true,
                  currentSessionId: 'sess-alpha',
                  maxHeight: 420,
                  knowledgeService: kb.service,
                  callerFolderId: 'folder-systems',
                  onEjectViaWhiteHole: (_) {},
                  onQuoteCards: (_) {},
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectNoBannedStrings(tester);
        expect(find.byKey(const ValueKey<String>('deck-compact-header')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('deck-tab-black-hole')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('deck-tab-kb')), findsOneWidget);
        // Search box starts collapsed until user toggles the search icon.
        expect(find.byKey(const ValueKey<String>('deck-search-input')), findsNothing);
        // Markdown markers stripped from card title and preview.
        expect(find.textContaining('##'), findsNothing);
        expect(find.textContaining('**'), findsNothing);
        expect(find.textContaining('`'), findsNothing);
        expect(find.text('Raft Leader Notes'), findsOneWidget);
        // Zero card/footer action buttons.
        expect(find.byType(ElevatedButton), findsNothing);
        expect(find.byType(FilledButton), findsNothing);
        expect(find.byType(OutlinedButton), findsNothing);
        expect(find.byType(TextButton), findsNothing);

        // Toggle inline search and filter Black Hole entries.
        await tester.tap(find.byKey(const ValueKey<String>('deck-search-toggle')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('deck-search-input')), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey<String>('deck-search-input')),
          'Quorum',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('deck-card-c2')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('deck-card-c1')), findsNothing);

        // Clear search and switch to KB tab.
        await tester.tap(find.byKey(const ValueKey<String>('deck-search-clear')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('deck-tab-kb')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectNoBannedStrings(tester);
        expect(find.byKey(const ValueKey<String>('singularity-kb-list')), findsOneWidget);
        expect(find.byKey(ValueKey<String>('deck-kb-card-${kb.note.id}')), findsOneWidget);
        expect(find.byKey(ValueKey<String>('deck-kb-card-${kb.moc.id}')), findsOneWidget);
        // Subtle gold star glyph ONLY on synthesis/MOC cards, never regular notes.
        expect(find.byKey(ValueKey<String>('deck-kb-star-${kb.moc.id}')), findsOneWidget);
        expect(find.byKey(ValueKey<String>('deck-kb-star-${kb.note.id}')), findsNothing);
        // Markdown stripped on KB tab too.
        expect(find.textContaining('##'), findsNothing);
        expect(find.textContaining('**'), findsNothing);
        expect(find.text('WAL Durability fsync'), findsOneWidget);

        // Inline search filters KB tab as well.
        await tester.enterText(
          find.byKey(const ValueKey<String>('deck-search-input')),
          'Overview',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey<String>('deck-kb-card-${kb.moc.id}')), findsOneWidget);
        expect(find.byKey(ValueKey<String>('deck-kb-card-${kb.note.id}')), findsNothing);
      },
    );

    testWidgets(
      'Black Hole tab 4-way gestures (↑ eject, ↓ quote, → save-to-KB with Undo, ← remove with Undo), Tap inline expand, and Long-Press pure reorder',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final kb = await _makeSeededKnowledgeService();
        addTearDown(kb.service.dispose);

        final workspace = SingularityWorkspaceController();
        addTearDown(workspace.dispose);
        final itemA = _makeItem(
          id: 'item-a',
          title: 'First Note',
          text: 'Body of first note for testing.',
        );
        final itemB = _makeItem(
          id: 'item-b',
          title: 'Second Note',
          text: 'Body of second note for testing.',
        );
        final itemC = _makeItem(
          id: 'item-c',
          title: 'Third Note',
          text: 'Body of third note for testing.',
        );
        workspace.collectMembers(<WorkspaceCardItem>[itemA]);
        workspace.collectMembers(<WorkspaceCardItem>[itemB]);
        workspace.collectMembers(<WorkspaceCardItem>[itemC]);

        final ejected = <String>[];
        final quoted = <List<WorkspaceCardItem>>[];
        var closeCount = 0;

        await tester.pumpWidget(
          _wrapNarrowApp(
            ListenableBuilder(
              listenable: workspace,
              builder: (context, _) => Align(
                alignment: Alignment.bottomCenter,
                child: SingularityDeckSheet(
                  items: workspace.collected,
                  surface: _surfaceFor(context),
                  isDark: true,
                  currentSessionId: 'sess-alpha',
                  maxHeight: 440,
                  knowledgeService: kb.service,
                  callerFolderId: 'folder-systems',
                  onReorderEntry: workspace.reorder,
                  onRemoveEntry: (entry) => workspace.removeEntryById(entry.id),
                  onRestoreEntry: (entry) => workspace.collectMembers(entry.members),
                  onEjectViaWhiteHole: (entry) => ejected.add(entry.id),
                  onQuoteCards: quoted.add,
                  onClose: () => closeCount++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Storage order is [A, B, C]; display order (reversed) is [C, B, A].
        expect(
          workspace.collected.map((e) => e.id).toList(),
          equals(<String>['item-a', 'item-b', 'item-c']),
        );

        // Long-press (~200ms) pure drag-to-reorder: drag top card C smoothly
        // down past B into the middle slot (display [B, C, A], storage [A, C, B]).
        final cardCFinder = find.byKey(const ValueKey<String>('deck-card-item-c'));
        final cardBFinder = find.byKey(const ValueKey<String>('deck-card-item-b'));
        final cCenter = tester.getCenter(cardCFinder);
        final targetY = tester.getCenter(cardBFinder).dy + 10;
        final gesture = await tester.startGesture(cCenter);
        await tester.pump(const Duration(milliseconds: 260));
        const steps = 6;
        for (var i = 1; i <= steps; i++) {
          final y = cCenter.dy + (targetY - cCenter.dy) * (i / steps);
          await gesture.moveTo(Offset(cCenter.dx, y));
          await tester.pump(const Duration(milliseconds: 30));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          workspace.collected.map((e) => e.id).toList(),
          equals(<String>['item-a', 'item-c', 'item-b']),
        );

        // Tap toggles inline expansion (zero action buttons added).
        await tester.tap(find.byKey(const ValueKey<String>('deck-card-item-b')));
        await tester.pumpAndSettle();
        expect(find.byType(TextButton), findsNothing);

        // ↑ Swipe Up: white-hole ejects entry.
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-item-b')),
          const Offset(0, -110),
        );
        await tester.pumpAndSettle();
        expect(ejected, equals(<String>['item-b']));

        // ↓ Swipe Down: quotes entry members to composer and closes deck.
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-item-c')),
          const Offset(0, 110),
        );
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(quoted.single.single.id, equals('item-c'));
        expect(closeCount, equals(1));

        // → Swipe Right: saves single entry to KB, removes from Black Hole, shows Undo pill.
        final kbCountBefore = kb.service.listCards().length;
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-item-b')),
          const Offset(130, 0),
        );
        await tester.pumpAndSettle();
        expect(
          workspace.collected.any((e) => e.id == 'item-b'),
          isFalse,
          reason: 'Saved entry should leave temporary Black Hole stash',
        );
        expect(
          kb.service.listCards().length,
          equals(kbCountBefore + 1),
        );
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsOneWidget);

        // Tapping Undo reverts the KB creation AND restores the entry to Black Hole.
        await tester.tap(find.byKey(const ValueKey<String>('deck-undo-action')));
        await tester.pumpAndSettle();
        expect(workspace.collected.any((e) => e.id == 'item-b'), isTrue);
        expect(
          kb.service.listCards().length,
          equals(kbCountBefore),
        );
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsNothing);

        // ← Swipe Left: removes entry from Black Hole with 3s Undo pill.
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-item-a')),
          const Offset(-130, 0),
        );
        await tester.pumpAndSettle();
        expect(workspace.collected.any((e) => e.id == 'item-a'), isFalse);
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsOneWidget);

        // Tap Undo restores the removed entry.
        await tester.tap(find.byKey(const ValueKey<String>('deck-undo-action')));
        await tester.pumpAndSettle();
        expect(workspace.collected.any((e) => e.id == 'item-a'), isTrue);
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsNothing);

        // Trigger ← Swipe Left again and verify 3s Undo timer auto-dismisses cleanly.
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-item-a')),
          const Offset(-130, 0),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsNothing);
      },
    );

    testWidgets(
      'KB tab 4-way gestures (↑ launch to Sky Islands, ↓ quote to composer, → pin toggle, ← archive with Undo) and Tap inspect',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final kb = await _makeSeededKnowledgeService();
        addTearDown(kb.service.dispose);

        final launched = <String>[];
        final inspected = <String>[];
        final quoted = <List<WorkspaceCardItem>>[];
        var closeCount = 0;

        await tester.pumpWidget(
          _wrapNarrowApp(
            Builder(
              builder: (context) => Align(
                alignment: Alignment.bottomCenter,
                child: SingularityDeckSheet(
                  items: const <SingularityCollectedEntry>[],
                  surface: _surfaceFor(context),
                  isDark: true,
                  currentSessionId: 'sess-alpha',
                  maxHeight: 440,
                  activeTab: SingularityDeckTab.knowledge,
                  knowledgeService: kb.service,
                  callerFolderId: 'folder-systems',
                  onEjectViaWhiteHole: (_) {},
                  onQuoteCards: quoted.add,
                  onClose: () => closeCount++,
                  onLaunchKnowledgeCard: (c) => launched.add(c.id),
                  onInspectKnowledgeCard: (c) => inspected.add(c.id),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final noteCard = find.byKey(ValueKey<String>('deck-kb-card-${kb.note.id}'));
        expect(noteCard, findsOneWidget);

        // Tap opens editorial KB reader sheet callback.
        await tester.tap(noteCard);
        await tester.pumpAndSettle();
        expect(inspected, equals(<String>[kb.note.id]));

        // ↑ Swipe Up launches KB card onto Sky Islands canvas and closes deck.
        await tester.drag(noteCard, const Offset(0, -110));
        await tester.pumpAndSettle();
        expect(launched, equals(<String>[kb.note.id]));
        expect(closeCount, equals(1));

        // ↓ Swipe Down quotes KB card to bottom composer and closes deck.
        await tester.drag(noteCard, const Offset(0, 110));
        await tester.pumpAndSettle();
        expect(quoted, hasLength(1));
        expect(quoted.single.single.isKnowledgeCard, isTrue);
        expect(quoted.single.single.knowledgeCardId, equals(kb.note.id));
        expect(closeCount, equals(2));

        // → Swipe Right toggles Pin -> true, then again -> false.
        expect(kb.service.getCard(kb.note.id)!.userPinned, isFalse);
        await tester.drag(noteCard, const Offset(130, 0));
        await tester.pumpAndSettle();
        expect(kb.service.getCard(kb.note.id)!.userPinned, isTrue);
        expect(find.byKey(ValueKey<String>('deck-kb-pin-${kb.note.id}')), findsOneWidget);

        await tester.drag(noteCard, const Offset(130, 0));
        await tester.pumpAndSettle();
        expect(kb.service.getCard(kb.note.id)!.userPinned, isFalse);
        expect(find.byKey(ValueKey<String>('deck-kb-pin-${kb.note.id}')), findsNothing);

        // ← Swipe Left soft-archives KB card and shows 3s Undo pill.
        await tester.drag(noteCard, const Offset(-130, 0));
        await tester.pumpAndSettle();
        expect(kb.service.listCards().any((c) => c.id == kb.note.id), isFalse);
        expect(noteCard, findsNothing);
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsOneWidget);

        // Tap Undo restores the archived KB card cleanly.
        await tester.tap(find.byKey(const ValueKey<String>('deck-undo-action')));
        await tester.pumpAndSettle();
        expect(kb.service.listCards().any((c) => c.id == kb.note.id), isTrue);
        expect(noteCard, findsOneWidget);
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsNothing);
      },
    );

    testWidgets(
      'SingularityMassSlot visibility, horizontal flick toggles Black Hole ⇄ KB, and settles with zero idle tickers',
      (tester) async {
        useNarrowPhoneViewport(tester);

        // Empty state collapses cleanly to SizedBox.shrink().
        await tester.pumpWidget(
          _wrapNarrowApp(
            Builder(
              builder: (context) => Center(
                child: SingularityMassSlot(
                  surface: _surfaceFor(context),
                  isDark: true,
                  collectedCount: 0,
                  floatingCount: 0,
                  knowledgeCount: 0,
                  massPulse: 0,
                  deckOpen: false,
                  onTap: () {},
                  onWhiteHoleJetPop: () {},
                  onToggleDeckTab: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('composer-mass-slot')), findsNothing);

        // Visible when knowledgeCount > 0 even if Black Hole stash is empty.
        var activeTab = SingularityDeckTab.blackHole;
        var tapCount = 0;

        await tester.pumpWidget(
          _wrapNarrowApp(
            StatefulBuilder(
              builder: (context, setState) => Center(
                child: SingularityMassSlot(
                  surface: _surfaceFor(context),
                  isDark: true,
                  collectedCount: 2,
                  floatingCount: 0,
                  knowledgeCount: 5,
                  activeDeckTab: activeTab,
                  massPulse: 0,
                  deckOpen: false,
                  onTap: () => tapCount++,
                  onWhiteHoleJetPop: () {},
                  onToggleDeckTab: () => setState(() {
                    activeTab = activeTab == SingularityDeckTab.blackHole
                        ? SingularityDeckTab.knowledge
                        : SingularityDeckTab.blackHole;
                  }),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final orbFinder = find.byKey(const ValueKey<String>('composer-mass-slot'));
        expect(orbFinder, findsOneWidget);
        expect(find.byKey(const ValueKey<String>('mass-slot-bh-glyph')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('mass-slot-kb-glyph')), findsNothing);

        // Tap opens current tab without toggling.
        await tester.tap(orbFinder);
        await tester.pumpAndSettle();
        expect(tapCount, equals(1));
        expect(activeTab, equals(SingularityDeckTab.blackHole));

        // Horizontal flick right morphs Black Hole -> KB.
        await tester.fling(orbFinder, const Offset(48, 0), 420);
        await tester.pumpAndSettle();
        expect(activeTab, equals(SingularityDeckTab.knowledge));
        expect(find.byKey(const ValueKey<String>('mass-slot-kb-glyph')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('mass-slot-bh-glyph')), findsNothing);

        // Horizontal flick left morphs KB -> Black Hole and settles cleanly (0 idle tickers).
        await tester.fling(orbFinder, const Offset(-48, 0), 420);
        await tester.pumpAndSettle();
        expect(activeTab, equals(SingularityDeckTab.blackHole));
        expect(find.byKey(const ValueKey<String>('mass-slot-bh-glyph')), findsOneWidget);
      },
    );

    testWidgets(
      'launchKnowledgeCard spawns native WorkspaceCardKind.knowledge SkyIslandBody on SkyIslandsStageController via SkyIslandsDeckOverlay',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final kb = await _makeSeededKnowledgeService();
        addTearDown(kb.service.dispose);

        final workspace = SingularityWorkspaceController();
        addTearDown(workspace.dispose);
        final stage = SkyIslandsStageController(
          vsync: const TestVSync(),
          singularityStore: workspace,
          stageKey: GlobalKey(),
        );
        addTearDown(stage.dispose);
        stage.updateViewport(
          size: kNarrowPhoneViewport,
          padding: EdgeInsets.zero,
        );

        // Open deck directly on KB tab even when Black Hole stash is empty.
        stage.setDeckTab(SingularityDeckTab.knowledge);
        stage.toggleDeck();
        expect(stage.deckOpen, isTrue);

        await tester.pumpWidget(
          _wrapNarrowApp(
            Builder(
              builder: (context) => SizedBox.fromSize(
                size: kNarrowPhoneViewport,
                child: Stack(
                  children: [
                    SkyIslandsDeckOverlay(
                      stageController: stage,
                      surface: _surfaceFor(context),
                      isDark: true,
                      currentSessionId: 'sess-alpha',
                      stageSize: kNarrowPhoneViewport,
                      bottomClearance: 76,
                      knowledgeService: kb.service,
                      callerFolderId: 'folder-systems',
                      sessionTitleResolver: (_, _) => 'Alpha Session',
                      onQuoteCards: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final kbCardFinder = find.byKey(ValueKey<String>('deck-kb-card-${kb.note.id}'));
        expect(kbCardFinder, findsOneWidget);

        // ↑ Swipe Up inside SkyIslandsDeckOverlay launches the KB card into 2D physics!
        await tester.drag(kbCardFinder, const Offset(0, -110));
        await tester.pumpAndSettle();

        expect(stage.deckOpen, isFalse);
        expect(stage.islands, hasLength(1));
        final spawned = stage.islands.single;
        expect(spawned.card.kind, equals(WorkspaceCardKind.knowledge));
        expect(spawned.card.isKnowledgeCard, isTrue);
        expect(spawned.card.knowledgeCardId, equals(kb.note.id));
        expect(spawned.card.sessionTitle, equals('Alpha Session'));

        // Direct programmatic call launches a second KB card natively as well.
        stage.launchKnowledgeCard(
          kb.moc,
          folderName: 'Systems',
          closeDeck: true,
        );
        await tester.pumpAndSettle();
        expect(stage.islands, hasLength(2));
        expect(
          stage.islands.any(
            (b) =>
                b.card.kind == WorkspaceCardKind.knowledge &&
                b.card.knowledgeCardId == kb.moc.id,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'R1: SkyIslandsPhysicsStageOverlay and SingularityDeckSheet enforce FolderScope.isolated and remove archived KB cards immediately',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var nowMs = DateTime.utc(2026, 12, 27, 22, 0).millisecondsSinceEpoch;
        final store = MobileKnowledgeStore(clock: () => nowMs++);
        final service = MobileKnowledgeService(
          store: store,
          clock: () => nowMs++,
        );
        addTearDown(service.dispose);

        await service.upsertFolder(
          folderId: 'fld-vault',
          name: 'Strict Vault',
          scope: FolderScope.isolated,
          radarEligible: false,
        );
        final created = await service.crystallizeCard(
          cardId: 'kcard-vault-only',
          folderId: 'fld-vault',
          title: 'Secret Vault Architecture',
          summary: 'Confidential credentials rotation playbook.',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'n1', sessionId: 's-vault'),
          ],
        );
        expect(created.ok, isTrue);
        final vaultCard = service.getCard('kcard-vault-only')!;

        final workspace = SingularityWorkspaceController();
        addTearDown(workspace.dispose);
        final stageKey = GlobalKey();
        final stage = SkyIslandsStageController(
          vsync: tester,
          singularityStore: workspace,
          stageKey: stageKey,
          onDropCardToComposer: (_) {},
        );
        addTearDown(stage.dispose);
        stage.updateViewport(
          size: kNarrowPhoneViewport,
          padding: EdgeInsets.zero,
        );

        // Float vault card on stage AND stash another copy in Black Hole.
        stage.launchKnowledgeCard(vaultCard, folderName: 'Strict Vault');
        workspace.collectMembers(<WorkspaceCardItem>[
          WorkspaceCardItem.fromKnowledgeCard(
            vaultCard,
            folderName: 'Strict Vault',
          ),
        ]);
        stage.setDeckTab(SingularityDeckTab.blackHole);
        stage.toggleDeck();

        final callerFolderNotifier = ValueNotifier<String>('fld-vault');
        addTearDown(callerFolderNotifier.dispose);
        final voicePlayback = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(voicePlayback.dispose);

        await tester.pumpWidget(
          _wrapNarrowApp(
            ValueListenableBuilder<String>(
              valueListenable: callerFolderNotifier,
              builder: (context, callerFolderId, _) => SizedBox.fromSize(
                size: kNarrowPhoneViewport,
                child: Stack(
                  key: stageKey,
                  children: [
                    SkyIslandsPhysicsStageOverlay(
                      stageController: stage,
                      surface: _surfaceFor(context),
                      isDark: true,
                      stageSize: kNarrowPhoneViewport,
                      voicePlaybackListenable: voicePlayback,
                      onToggleVoicePlay: (_, _) {},
                      onQuoteCards: (_) {},
                      knowledgeService: service,
                      callerFolderId: callerFolderId,
                    ),
                    SkyIslandsDeckOverlay(
                      stageController: stage,
                      surface: _surfaceFor(context),
                      isDark: true,
                      currentSessionId: 's-vault',
                      stageSize: kNarrowPhoneViewport,
                      bottomClearance: 76,
                      knowledgeService: service,
                      callerFolderId: callerFolderId,
                      onQuoteCards: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Inside isolated vault scope: both floating capsule and Black Hole entry render.
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(find.text('Secret Vault Architecture'), findsWidgets);

        // Switch to non-isolated scope ('') -> BOTH vanish immediately (fail-closed).
        callerFolderNotifier.value = '';
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsNothing);
        expect(find.text('Secret Vault Architecture'), findsNothing);

        // Switch back to isolated vault scope -> visible again, then archive card ->
        // BOTH vanish immediately via knowledgeService ListenableBuilder!
        callerFolderNotifier.value = 'fld-vault';
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);

        await service.deleteCard(cardId: 'kcard-vault-only');
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsNothing);
        expect(find.text('Secret Vault Architecture'), findsNothing);
      },
    );

    testWidgets(
      'R2: Scrollable Black Hole & KB deck with 12 cards scrolls cleanly to the bottom without misfiring vertical gestures, while right-edge grip still floats/quotes',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final workspace = SingularityWorkspaceController();
        addTearDown(workspace.dispose);
        for (var i = 1; i <= 12; i++) {
          workspace.collectMembers(<WorkspaceCardItem>[
            _makeItem(
              id: 'bh-$i',
              title: 'Deck Card #$i',
              text: 'Body snippet for scrollable deck item #$i.',
            ),
          ]);
        }

        final ejected = <String>[];
        final quoted = <List<WorkspaceCardItem>>[];
        await tester.pumpWidget(
          _wrapNarrowApp(
            Builder(
              builder: (context) => Align(
                alignment: Alignment.bottomCenter,
                child: SingularityDeckSheet(
                  items: workspace.collected,
                  surface: _surfaceFor(context),
                  isDark: true,
                  currentSessionId: 'sess-alpha',
                  maxHeight: 320,
                  onEjectViaWhiteHole: (entry) => ejected.add(entry.id),
                  onQuoteCards: quoted.add,
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Storage reversed -> display order starts at bh-12 down to bh-1.
        expect(find.byKey(const ValueKey<String>('deck-card-bh-12')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('deck-card-bh-1')), findsNothing);

        // Vertical drag on card body scrolls the list cleanly to bh-1 with ZERO misfired eject/quote!
        await tester.dragUntilVisible(
          find.byKey(const ValueKey<String>('deck-card-bh-1')),
          find.byKey(const ValueKey<String>('singularity-deck-list')),
          const Offset(0, -140),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('deck-card-bh-1')), findsOneWidget);
        expect(ejected, isEmpty);
        expect(quoted, isEmpty);

        // Right-edge vertical drag grip on bh-1 triggers ↑ Float cleanly!
        final gripFinder = find.byKey(
          const ValueKey<String>('deck-card-vertical-grip-bh-1'),
        );
        expect(gripFinder, findsOneWidget);
        await tester.drag(gripFinder, const Offset(0, -90));
        await tester.pumpAndSettle();
        expect(ejected, equals(<String>['bh-1']));
      },
    );

    testWidgets(
      'R4: SingularityDeckSheet retains entry on null save result and surfaces error without creating duplicate on failed Undo',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final kb = await _makeSeededKnowledgeService();
        addTearDown(kb.service.dispose);
        final workspace = SingularityWorkspaceController();
        addTearDown(workspace.dispose);
        workspace.collectMembers(<WorkspaceCardItem>[
          _makeItem(
            id: 'null-save-item',
            title: 'Null Save Guard',
            text: 'Must stay in Black Hole when callback returns null.',
          ),
        ]);

        var returnNull = true;
        await tester.pumpWidget(
          _wrapNarrowApp(
            ListenableBuilder(
              listenable: workspace,
              builder: (context, _) => Align(
                alignment: Alignment.bottomCenter,
                child: SingularityDeckSheet(
                  items: workspace.collected,
                  surface: _surfaceFor(context),
                  isDark: true,
                  currentSessionId: 'sess-alpha',
                  maxHeight: 400,
                  knowledgeService: kb.service,
                  callerFolderId: 'folder-systems',
                  onRemoveEntry: (e) => workspace.removeEntryById(e.id),
                  onRestoreEntry: (e) => workspace.collectMembers(e.members),
                  onSaveEntryToKb: (entry) async {
                    if (returnNull) return null;
                    return kb.service.crystallizeFromAnchors(
                      anchors: const <SourceAnchor>[
                        SourceAnchor(nodeId: 'node-mac-1', sessionId: 'sess-alpha'),
                      ],
                      title: entry.title,
                      summary: entry.preview,
                      folderId: 'folder-systems',
                    );
                  },
                  onEjectViaWhiteHole: (_) {},
                  onQuoteCards: (_) {},
                  onClose: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Null result -> shows error banner and keeps entry in Black Hole.
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-null-save-item')),
          const Offset(130, 0),
        );
        await tester.pumpAndSettle();
        expect(workspace.collected.any((e) => e.id == 'null-save-item'), isTrue);
        expect(find.text('Could not save to KB'), findsOneWidget);

        // 2. Real save succeeds -> drain outbox so Undo fails with
        // undo_requires_primary_authority -> shows error and does NOT restore duplicate!
        returnNull = false;
        await tester.drag(
          find.byKey(const ValueKey<String>('deck-card-null-save-item')),
          const Offset(130, 0),
        );
        await tester.pumpAndSettle();
        expect(workspace.collected.any((e) => e.id == 'null-save-item'), isFalse);
        expect(find.byKey(const ValueKey<String>('deck-undo-action')), findsOneWidget);

        // Simulate online sync draining outbox before Undo tap.
        for (final pending in kb.service.store.peekOutbox()) {
          kb.service.store.ackOutbox(pending.clientOpId);
        }

        await tester.tap(find.byKey(const ValueKey<String>('deck-undo-action')));
        await tester.pumpAndSettle();
        expect(workspace.collected.any((e) => e.id == 'null-save-item'), isFalse);
        expect(find.byKey(const ValueKey<String>('deck-undo-pill')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('deck-undo-action')), findsNothing);
      },
    );
  });
}
