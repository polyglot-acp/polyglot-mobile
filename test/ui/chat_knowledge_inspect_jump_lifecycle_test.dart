import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_card_pill.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_mass_slot.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/wire_fixtures.dart';

Widget _wrapNarrowApp(
  Widget home, {
  required ValueNotifier<EdgeInsets> viewInsetsNotifier,
  EdgeInsets padding = const EdgeInsets.only(top: 44, bottom: 24),
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ),
      builder: (context, child) => ValueListenableBuilder<EdgeInsets>(
        valueListenable: viewInsetsNotifier,
        builder: (context, viewInsets, _) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: kNarrowPhoneViewport,
            padding: padding,
            viewPadding: padding,
            viewInsets: viewInsets,
          ),
          child: child!,
        ),
      ),
      home: home,
    ),
  );
}

void main() {
  testWidgets(
    'cross-session jump from KnowledgeCardSheet succeeds after feedback pill unmounts when overlaysAllowed becomes false',
    (tester) async {
      useNarrowPhoneViewport(tester);
      var nowMs = DateTime.utc(2026, 12, 31, 10, 0).millisecondsSinceEpoch;
      final bridge = FakeVoiceAudioBridge();
      addTearDown(bridge.dispose);
      final store = MobileKnowledgeStore(clock: () => nowMs++);
      final knowledge = MobileKnowledgeService(
        store: store,
        clock: () => nowMs++,
      );
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(
          const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            uiMode: PdaSettings.uiModeStudio,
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
      addTearDown(() {
        controller.dispose();
        knowledge.dispose();
      });

      const originSessionId = 'sess-kb-origin';
      const targetSessionId = 'sess-kb-target';

      controller.mirrorStore.handleSessionSnapshot(
        wireSnapshotEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: originSessionId,
          seq: 2,
          title: 'Origin Architecture Session',
          entries: <Map<String, Object?>>[
            wireUserEntry(id: 'u1', text: 'Reviewing origin context.'),
            wireAssistantEntry(id: 'a1', text: 'Origin summary ready.'),
          ],
        ),
      );
      controller.mirrorStore.handleSessionSnapshot(
        wireSnapshotEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: targetSessionId,
          seq: 2,
          title: 'Target Source Session',
          entries: <Map<String, Object?>>[
            wireUserEntry(id: 'tu1', text: 'Explain checkpoint durability.'),
            wireAssistantEntry(
              id: 'ta1',
              text: 'Target checkpoint verification complete.',
            ),
          ],
        ),
      );

      // Collect a card whose source anchor lives in the target session so
      // crystallizing inside originSession produces a cross-session anchor
      // card inspected via the transient KnowledgeCardPill.
      controller.singularityWorkspace.collectMembers(const <WorkspaceCardItem>[
        WorkspaceCardItem(
          id: '$kLocalPhoneNodeId::$targetSessionId::ta1',
          nodeId: kLocalPhoneNodeId,
          sessionId: targetSessionId,
          sessionTitle: 'Target Source Session',
          entryId: 'ta1',
          role: 'assistant',
          kind: WorkspaceCardKind.assistant,
          title: 'Checkpoint durability',
          preview: 'Target checkpoint verification complete.',
          fullText: 'Target checkpoint verification complete.',
        ),
      ]);

      final viewInsetsNotifier = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
      addTearDown(viewInsetsNotifier.dispose);

      await tester.pumpWidget(
        _wrapNarrowApp(
          ChatScreen(
            controller: controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: originSessionId,
          ),
          viewInsetsNotifier: viewInsetsNotifier,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 1. Crystallize via Black Hole swipe-right so KnowledgeCardPill mounts.
      await tester.tap(find.byType(SingularityMassSlot));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(
          const ValueKey<String>(
            'deck-card-$kLocalPhoneNodeId::$targetSessionId::ta1',
          ),
        ),
        const Offset(140, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('deck-close')));
      await tester.pumpAndSettle();

      expect(find.byType(KnowledgeCardPill), findsOneWidget);
      final card = knowledge.listCards().single;
      final primaryAnchor = card.anchors.single;
      expect(primaryAnchor.sessionId, targetSessionId);

      // 2. Tap Inspect on the feedback pill to open KnowledgeCardSheet.
      await tester.tap(
        find.byKey(const ValueKey<String>('knowledge-card-pill-inspect')),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final anchorFinder = find.byKey(
        ValueKey<String>('kb-sheet-anchor-${primaryAnchor.fullKey}'),
      );
      expect(anchorFinder, findsOneWidget);

      // 3. Raise soft keyboard (viewInsets.bottom > 80) while the sheet is
      // open -> overlaysAllowed flips false and unmounts the feedback pill.
      viewInsetsNotifier.value = const EdgeInsets.only(bottom: 300);
      await tester.pumpAndSettle();
      expect(find.byType(KnowledgeCardPill), findsNothing);

      // 4. Tap the cross-session source anchor -> sheet pops and pushes the
      // target ChatScreen without hitting a deactivated BuildContext.
      await tester.ensureVisible(anchorFinder);
      await tester.pumpAndSettle();
      await tester.tap(anchorFinder);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) => w is ChatScreen && w.sessionId == targetSessionId,
        ),
        findsOneWidget,
      );
      expect(
        find.text('Target checkpoint verification complete.'),
        findsOneWidget,
      );
    },
  );
}
