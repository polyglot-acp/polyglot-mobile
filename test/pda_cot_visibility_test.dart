import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(Widget home) {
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
      home: home,
    ),
  );
}

void main() {
  group('Chain-of-thought visibility toggle (Mobile PDA)', () {
    test(
      'PdaSettings defaults showChainOfThought=true and round-trips per-session overrides',
      () {
        const defaults = PdaSettings();
        expect(defaults.showChainOfThought, isTrue);
        expect(defaults.showChainOfThoughtForSession('sess-a'), isTrue);

        final hiddenGlobal = defaults.copyWith(showChainOfThought: false);
        final restoredGlobal = PdaSettings.fromJson(hiddenGlobal.toJson());
        expect(restoredGlobal.showChainOfThought, isFalse);
        expect(restoredGlobal.showChainOfThoughtForSession('sess-a'), isFalse);

        final perSession = defaults
            .withSessionChainOfThought('sess-a', false)
            .withSessionChainOfThought('sess-b', true);
        final restoredPerSession = PdaSettings.fromJson(perSession.toJson());
        expect(restoredPerSession.showChainOfThought, isTrue);
        expect(
          restoredPerSession.showChainOfThoughtForSession('sess-a'),
          isFalse,
        );
        expect(
          restoredPerSession.showChainOfThoughtForSession('sess-b'),
          isTrue,
        );
        expect(
          restoredPerSession.showChainOfThoughtForSession('sess-unset'),
          isTrue,
        );

        final cleaned = restoredPerSession.withoutSessionChainOfThought(
          'sess-a',
        );
        expect(
          cleaned.sessionChainOfThoughtOverrides.containsKey('sess-a'),
          isFalse,
        );
        expect(cleaned.showChainOfThoughtForSession('sess-a'), isTrue);

        final legacy = PdaSettings.fromJson(const <String, Object?>{});
        expect(legacy.showChainOfThought, isTrue);
        expect(legacy.sessionChainOfThoughtOverrides, isEmpty);
      },
    );

    testWidgets(
      'ChatScreen quick toggle isolates current session CoT visibility without mutating global default or sibling sessions',
      (tester) async {
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(settingsStore: store);
        addTearDown(controller.dispose);

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: <String, Object?>{
              'sessionId': 'sess-cot',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-cot',
                'nodeId': 'node-1',
                'title': 'CoT Toggle Mobile',
                'agentId': 'agy',
                'status': 'idle',
              },
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br-1',
                  'anchorEntryId': 'u-1',
                  'agentProfileId': 'codex',
                  'title': 'Side Reviewer',
                  'status': 'active',
                  'createdAt': '2026-12-22T01:00:00Z',
                },
              ],
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u-1',
                  'type': 'user_prompt',
                  'text': 'Say hi',
                  'timestamp': '2026-12-22T01:00:00Z',
                },
                <String, Object?>{
                  'id': 'th-1',
                  'type': 'thought',
                  'text': 'Mainline hidden thought',
                  'timestamp': '2026-12-22T01:00:01Z',
                },
                <String, Object?>{
                  'id': 'tc-1',
                  'type': 'tool_call',
                  'toolCallId': 'call_1',
                  'title': 'Read notes.md',
                  'status': 'completed',
                  'timestamp': '2026-12-22T01:00:02Z',
                },
                <String, Object?>{
                  'id': 'a-1',
                  'type': 'agent_message',
                  'text': 'Front-stage hello!',
                  'timestamp': '2026-12-22T01:00:03Z',
                },
                <String, Object?>{
                  'id': 'br-th-1',
                  'type': 'agent_thought',
                  'branchId': 'br-1',
                  'text': 'Branch hidden thought',
                  'timestamp': '2026-12-22T01:00:04Z',
                },
                <String, Object?>{
                  'id': 'br-a-1',
                  'type': 'agent_message',
                  'branchId': 'br-1',
                  'text': 'Branch visible reply',
                  'timestamp': '2026-12-22T01:00:05Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: 'node-1',
              sessionId: 'sess-cot',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Both mainline and side-branch thought cards are initially visible.
        expect(find.text('Thought'), findsNWidgets(2));
        expect(find.text('Front-stage hello!'), findsOneWidget);
        expect(find.text('Branch visible reply'), findsOneWidget);

        // Tap quick AppBar toggle to hide CoT for this session only.
        await tester.tap(find.byKey(const ValueKey<String>('chat-toggle-cot')));
        await tester.pumpAndSettle();

        expect(controller.showChainOfThoughtForSession('sess-cot'), isFalse);
        expect(controller.showChainOfThought, isTrue);
        expect(controller.showChainOfThoughtForSession('sess-other'), isTrue);
        expect(store.current.showChainOfThought, isTrue);
        expect(
          store.current.sessionChainOfThoughtOverrides['sess-cot'],
          isFalse,
        );
        expect(find.text('Thought'), findsNothing);
        expect(find.text('Front-stage hello!'), findsOneWidget);
        expect(find.text('Branch visible reply'), findsOneWidget);
        // Stored mirror entries stay intact.
        expect(
          controller.mirrorStore
              .mirrorFor('node-1', 'sess-cot')!
              .entries
              .where((e) => e.type == 'thought' || e.type == 'agent_thought')
              .length,
          2,
        );

        // Tap again to restore historical thoughts immediately for this session.
        await tester.tap(find.byKey(const ValueKey<String>('chat-toggle-cot')));
        await tester.pumpAndSettle();
        expect(controller.showChainOfThoughtForSession('sess-cot'), isTrue);
        expect(find.text('Thought'), findsNWidgets(2));

        // Clearing the override removes the persisted session key cleanly.
        await controller.clearSessionShowChainOfThought('sess-cot');
        expect(
          store.current.sessionChainOfThoughtOverrides.containsKey('sess-cot'),
          isFalse,
        );
      },
    );

    testWidgets('PDA Settings sheet renders and toggles Show Chain of Thought', (
      tester,
    ) async {
      final store = MemoryPdaSettingsStore();
      final controller = PdaController(settingsStore: store);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showPdaSettingsSheet(context, controller),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final toggle = find.byKey(
        const ValueKey<String>('settings-show-cot-switch'),
      );
      await tester.scrollUntilVisible(toggle, 200);
      expect(toggle, findsOneWidget);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.showChainOfThought, isFalse);
      expect(store.current.showChainOfThought, isFalse);
    });
  });
}
