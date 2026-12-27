import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/session_curation_pill.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/wire_fixtures.dart';

const List<String> _kBannedUiTerms = <String>[
  'Knowledge Index Lens',
  'Atomic',
  'Auto-MOC',
  'Crystallize KB',
  'Verbatim Entities',
  'Canonical Tags',
  'Source Anchors',
  'Tear Off to Floating Island',
];

Widget _wrapNarrowApp(
  Widget home, {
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: child!,
      ),
      home: home,
    ),
  );
}

Future<({PdaController controller, MobileKnowledgeService knowledge})>
_makeRig({required FakeVoiceAudioBridge bridge}) async {
  var nowMs = DateTime.utc(2026, 12, 27, 21, 0).millisecondsSinceEpoch;
  final store = MobileKnowledgeStore(clock: () => nowMs++);
  final knowledge = MobileKnowledgeService(store: store, clock: () => nowMs++);
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        uiMode: PdaSettings.uiModeRoom,
        spatialWorkspaceEnabled: true,
      ),
    ),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    knowledgeService: knowledge,
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return (controller: controller, knowledge: knowledge);
}

void _expectZeroBannedJargon(WidgetTester tester) {
  final rendered = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data ?? '')
      .join('\n');
  for (final term in _kBannedUiTerms) {
    expect(
      rendered.contains(term),
      isFalse,
      reason: 'Banned engineering jargon "$term" leaked into Chat UI.',
    );
  }
}

void main() {
  group('Wave 2 · Purified Chat Header, Anchor Star Dot & Native Sky Islands KB (360x792dp)', () {
    testWidgets(
      'Purifies top header (zero SessionCurationPill / KB box), moves Organize into top-pill menu, shows subtle gold star dot on anchored entry opening Editorial Card Sheet, and floats KB card natively',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeVoiceAudioBridge();
        addTearDown(bridge.dispose);
        final rig = await _makeRig(bridge: bridge);
        addTearDown(() {
          rig.controller.dispose();
          rig.knowledge.dispose();
        });

        await rig.knowledge.upsertFolder(
          folderId: 'fld-tt',
          name: 'Table Tennis',
          scope: FolderScope.personalMesh,
        );
        await rig.knowledge.upsertFolder(
          folderId: 'fld-vault',
          name: 'Strict Vault',
          scope: FolderScope.isolated,
          radarEligible: false,
        );

        const sid = 'sess-tt-drill';
        await rig.knowledge.fileSession(
          sessionId: sid,
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-tt',
          tags: const <String>['table-tennis'],
        );

        final visibleCard = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-backhand-98',
          folderId: 'fld-tt',
          title: 'Backhand Loop Wrist Angle',
          summary:
              '## Key Cue\n\n- Keep elbow slightly forward\n- Brush **through** the top-back quadrant',
          entities: const <String>['Dignics09C', 'FanZhendongALC'],
          topicTags: const <String>['table-tennis'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'a1',
            ),
          ],
        );
        expect(visibleCard.ok, isTrue);

        // Vault-isolated card pointing at entry a2 must NOT leak a star dot
        // into this personalMesh session!
        final isolatedCard = await rig.knowledge.crystallizeCard(
          cardId: 'kcard-vault-hidden',
          folderId: 'fld-vault',
          title: 'Isolated Secret Note',
          summary: 'Must not show an anchor dot in a non-vault session.',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              entryId: 'a2',
            ),
          ],
        );
        expect(isolatedCard.ok, isTrue);

        rig.controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 3,
            title: 'Backhand Private Lesson 1',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Summarize my backhand wrist cues.'),
              wireAssistantEntry(
                id: 'a1',
                text: 'Keep elbow forward and brush smoothly through contact.',
              ),
              wireAssistantEntry(
                id: 'a2',
                text: 'Second note without any visible personalMesh KB card.',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.binding.transientCallbackCount, 0);
        _expectZeroBannedJargon(tester);

        // #0: Zero persistent SessionCurationPill or standalone KB box under header.
        expect(find.byType(SessionCurationPill), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('chat-index-lens-btn')),
          findsNothing,
        );

        // #3: Subtle gold star micro-dot appears ONLY on anchored visible entry a1,
        // NOT on unanchored u1 and NOT on vault-isolated a2!
        final dotA1 = find.byKey(
          const ValueKey<String>('entry-kb-anchor-dot-a1'),
        );
        expect(dotA1, findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('entry-kb-anchor-dot-u1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('entry-kb-anchor-dot-a2')),
          findsNothing,
        );

        // Tapping the subtle gold star dot opens the Editorial Knowledge Card Sheet!
        await tester.tap(dotA1);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('knowledge-card-sheet-scroll')),
          findsOneWidget,
        );
        expect(find.text('Backhand Loop Wrist Angle'), findsOneWidget);
        _expectZeroBannedJargon(tester);
        expect(find.textContaining('##'), findsNothing);

        // Tapping top-right Float icon spawns native WorkspaceCardKind.knowledge
        // directly onto SkyIslandsPhysicsStageOverlay!
        await tester.tap(
          find.byKey(const ValueKey<String>('kb-sheet-tear-off-btn')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final floatingCard = find.byType(FreeFloatingIslandCard);
        expect(floatingCard, findsOneWidget);
        final cardWidget = tester.widget<FreeFloatingIslandCard>(floatingCard);
        expect(cardWidget.body.card.kind, WorkspaceCardKind.knowledge);
        expect(cardWidget.body.card.knowledgeCardId, 'kcard-backhand-98');

        // #0: Tapping top pill reveals Organize buoy opening Session Curation Sheet.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('settings-buoy-organize')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('session-curation-sheet-scroll')),
          findsOneWidget,
        );
        _expectZeroBannedJargon(tester);

        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('session-curation-sheet-scroll')),
          ),
        ).pop();
        await tester.pumpAndSettle();

        // Outer SingularityMassSlot orb is visible because KB count > 0 and
        // horizontal flick toggles cleanly between Black Hole and KB tabs!
        final orb = find.byType(SingularityMassSlot);
        expect(orb, findsOneWidget);
        await tester.fling(orb, const Offset(48, 0), 420);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('mass-slot-kb-glyph')),
          findsOneWidget,
        );
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  });
}
