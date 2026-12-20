import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/pda_app.dart';
import 'package:polyglot_mobile/ui/widgets/aerospace_controls.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  testWidgets('renders Aerospace pairing screen when unpaired', (tester) async {
    final store = MemoryPdaSettingsStore();
    final controller = PdaController(
      settingsStore: store,
      autoReconnect: false,
    );
    await controller.init(autoConnect: false);

    await tester.pumpWidget(PdaApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('POLYGLOT PDA'), findsOneWidget);
    expect(find.text('Mission Control in your pocket.'), findsOneWidget);
    expect(find.text('Pair & Connect'), findsOneWidget);
    expect(find.text('Test'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('renders NodesSessionsScreen when paired', (tester) async {
    final store = MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'tok_example0001',
        deviceId: 'dev_01',
        deviceName: 'Mobile Lab',
      ),
    );
    final controller = PdaController(
      settingsStore: store,
      autoReconnect: false,
    );
    await controller.init(autoConnect: false);

    await tester.pumpWidget(PdaApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('Polyglot PDA'), findsOneWidget);
    expect(find.text('No online nodes yet'), findsOneWidget);

    controller.dispose();
  });

  testWidgets(
    'ChatScreen renders Markdown, tool card, and approval action buttons',
    (tester) async {
      final store = MemoryPdaSettingsStore(
        const PdaSettings(
          serverUrl: 'https://hub.example.com',
          token: 'tok_example0001',
          deviceId: 'dev_01',
          deviceName: 'Mobile Lab',
        ),
      );
      final controller = PdaController(
        settingsStore: store,
        autoReconnect: false,
      );
      await controller.init(autoConnect: false);

      controller.mirrorStore.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-cloud-1',
          payload: <String, Object?>{
            'sessionId': 'sess-42',
            'seq': 3,
            'header': <String, Object?>{
              'id': 'sess-42',
              'nodeId': 'node-cloud-1',
              'title': 'Mobile Stage 1 Verification',
              'agentId': 'agy',
              'status': 'needsPermission',
              'currentModelLabel': 'Gemini Neon',
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'type': 'user_prompt',
                'text': 'Run unit tests',
                'timestamp': '2026-12-20T12:00:00Z',
              },
              <String, Object?>{
                'id': 'th1',
                'type': 'thought',
                'text': 'Checking test runner before executing.',
                'timestamp': '2026-12-20T12:00:00Z',
              },
              <String, Object?>{
                'id': 't1',
                'type': 'tool_call',
                'title': 'flutter test',
                'status': 'completed',
                'timestamp': '2026-12-20T12:00:01Z',
              },
              <String, Object?>{
                'id': 'a1',
                'type': 'agent_message',
                'text': 'Running **verification** on *中文斜体* now.',
                'modelLabel': 'Gemini Neon',
                'timestamp': '2026-12-20T12:00:02Z',
              },
              <String, Object?>{
                'id': 'sh1',
                'type': 'local_shell',
                'command': 'git status -s',
                'stdout': 'M lib/main.dart',
                'exitCode': 0,
                'isRunning': false,
                'timestamp': '2026-12-20T12:00:03Z',
              },
            ],
            'configOptions': <Object?>[
              <String, Object?>{
                'id': 'model',
                'name': 'Model',
                'category': 'model',
                'currentValue': 'gemini-neon',
                'options': <Object?>[
                  <String, Object?>{
                    'value': 'gemini-neon',
                    'name': 'Gemini Neon',
                  },
                  <String, Object?>{
                    'value': 'gemini-flash',
                    'name': 'Gemini Flash',
                  },
                ],
              },
              <String, Object?>{
                'id': 'thought_level',
                'name': 'Thinking',
                'category': 'thought_level',
                'currentValue': 'high',
                'options': <Object?>[
                  <String, Object?>{'value': 'low', 'name': 'Low'},
                  <String, Object?>{'value': 'high', 'name': 'High'},
                ],
              },
            ],
            'pendingApprovals': <Object?>[
              <String, Object?>{
                'approvalId': 'appr-9',
                'nodeId': 'node-cloud-1',
                'sessionId': 'sess-42',
                'kind': 'permission',
                'permission': <String, Object?>{
                  'toolName': 'run_command',
                  'title': 'Build release bundle',
                  'commandPreview': 'flutter build apk --debug',
                  'options': <Object?>[
                    <String, Object?>{
                      'optionId': 'allow_once',
                      'name': 'Allow once',
                      'kind': 'allow_once',
                    },
                    <String, Object?>{
                      'optionId': 'reject_once',
                      'name': 'Reject',
                      'kind': 'reject_once',
                    },
                  ],
                },
              },
            ],
          },
        ),
      );

      await tester.pumpWidget(
        PolyglotWindowScope(
          isWindowFocused: false,
          glowEnabled: false,
          fileIconThemeId: 'catppuccin',
          accentId: 'supernova',
          child: MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: ChatScreen(
              controller: controller,
              nodeId: 'node-cloud-1',
              sessionId: 'sess-42',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mobile Stage 1 Verification'), findsOneWidget);
      expect(find.text('Run unit tests'), findsOneWidget);
      expect(find.text('Thought'), findsOneWidget);
      expect(find.text('flutter test'), findsOneWidget);
      expect(find.text('\$ git status -s'), findsOneWidget);
      expect(find.text('Permission Required'), findsOneWidget);
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);

      // Inline composer config pills (Model · Effort · Permission/Bypass).
      expect(
        find.byKey(const ValueKey<String>('composer-cfg-model')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('composer-cfg-thought_level')),
        findsOneWidget,
      );
      final permPill = find.byKey(const ValueKey<String>('composer-cfg-mode'));
      expect(permPill, findsOneWidget);
      await tester.tap(permPill);
      await tester.pumpAndSettle();
      expect(find.text('Bypass Permissions'), findsOneWidget);
      Navigator.of(tester.element(find.text('Bypass Permissions'))).pop();
      await tester.pumpAndSettle();

      // Focus composer to reveal the CodeQuickBar (/compact).
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(find.text('/compact'), findsOneWidget);

      // Tapping an approval button while disconnected surfaces SnackBar instead of throwing.
      await tester.tap(find.text('Allow once'));
      await tester.pump();
      expect(find.textContaining('Approval failed:'), findsOneWidget);

      controller.dispose();
    },
  );

  test('cross-platform path and tool label helpers work on Android POSIX', () {
    expect(
      formatCrossPlatformWorkspaceName(
        r'C:\Users\example\Documents\Code\polyglot',
      ),
      'polyglot',
    );
    expect(
      formatCrossPlatformWorkspaceName(
        r'C:\Users\example\AppData\Roaming\Polyglot\scratch_workspace',
      ),
      'Scratch',
    );
    expect(
      formatToolStepLabel('File /C:/Users/example/lib/ui/pda_app.dart'),
      'Read pda_app.dart',
    );
  });
}
