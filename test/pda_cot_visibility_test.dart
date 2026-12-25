import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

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
      'PdaSettings couples default showChainOfThought to uiMode and round-trips explicit & per-session overrides',
      () {
        const roomDefaults = PdaSettings();
        expect(roomDefaults.uiMode, PdaSettings.uiModeRoom);
        expect(roomDefaults.showChainOfThought, isFalse);
        expect(roomDefaults.showChainOfThoughtForSession('sess-a'), isFalse);

        const studioDefaults = PdaSettings(uiMode: PdaSettings.uiModeStudio);
        expect(studioDefaults.showChainOfThought, isTrue);
        expect(studioDefaults.showChainOfThoughtForSession('sess-a'), isTrue);

        final hiddenGlobal = studioDefaults.copyWith(showChainOfThought: false);
        final restoredGlobal = PdaSettings.fromJson(hiddenGlobal.toJson());
        expect(restoredGlobal.showChainOfThought, isFalse);
        expect(restoredGlobal.showChainOfThoughtForSession('sess-a'), isFalse);

        final perSession = studioDefaults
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
        expect(legacy.uiMode, PdaSettings.uiModeRoom);
        expect(legacy.showChainOfThought, isFalse);
        expect(legacy.sessionChainOfThoughtOverrides, isEmpty);
      },
    );

    testWidgets(
      'ChatScreen quick toggle isolates current session CoT visibility without mutating global default or sibling sessions',
      (tester) async {
        final store = MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeStudio),
        );
        final controller = PdaController(settingsStore: store);
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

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
                  'type': kWireAssistantMessage,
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
                  'type': kWireAssistantMessage,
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
      expect(controller.showChainOfThought, isTrue);
      expect(store.current.showChainOfThought, isTrue);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(controller.showChainOfThought, isFalse);
      expect(store.current.showChainOfThought, isFalse);
    });

    test(
      'deleteSession awaits persisted CoT override removal before resolving',
      () async {
        final saveGate = Completer<void>();
        final store = _BlockingSaveSettingsStore(
          const PdaSettings(
            uiMode: PdaSettings.uiModeStudio,
            sessionChainOfThoughtOverrides: <String, bool>{
              'sess-del-cot': false,
              'sess-keep-cot': true,
            },
          ),
          saveGate: saveGate,
        );
        final controller = PdaController(
          settingsStore: store,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: 'node-1',
            name: 'Remote Node',
            kind: 'desktop',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-del-cot',
                nodeId: 'node-1',
                title: 'Delete Target',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
        ]);

        expect(controller.showChainOfThoughtForSession('sess-del-cot'), isFalse);

        var deleteCompleted = false;
        final deleteFuture = controller
            .deleteSession(nodeId: 'node-1', sessionId: 'sess-del-cot')
            .then((_) => deleteCompleted = true);

        await Future<void>.delayed(Duration.zero);
        expect(store.saveCalls, 1);
        expect(deleteCompleted, isFalse);

        saveGate.complete();
        await deleteFuture;

        expect(deleteCompleted, isTrue);
        expect(
          store.current.sessionChainOfThoughtOverrides.containsKey(
            'sess-del-cot',
          ),
          isFalse,
        );
        expect(
          store.current.sessionChainOfThoughtOverrides['sess-keep-cot'],
          isTrue,
        );
        expect(controller.showChainOfThoughtForSession('sess-del-cot'), isTrue);
      },
    );
  });
}

final class _BlockingSaveSettingsStore implements PdaSettingsStore {
  _BlockingSaveSettingsStore(this._current, {required this.saveGate});

  PdaSettings _current;
  final Completer<void> saveGate;
  int saveCalls = 0;

  PdaSettings get current => _current;

  @override
  Future<PdaSettings> load() async => _current;

  @override
  Future<void> save(PdaSettings settings) async {
    saveCalls++;
    await saveGate.future;
    _current = settings;
  }
}
