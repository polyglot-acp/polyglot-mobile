import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/pda_app.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/aerospace_controls.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/fake_keep_alive_bridge.dart';
import 'support/wire_fixtures.dart';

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
        uiMode: PdaSettings.uiModeStudio,
      ),
    );
    final controller = PdaController(
      settingsStore: store,
      autoReconnect: false,
    );
    await controller.init(autoConnect: false);

    await tester.pumpWidget(PdaApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('Polyglot'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('home-top-arc-dial')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('home-omnibar-island')),
      findsOneWidget,
    );
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Reconnect'), findsWidgets);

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
          uiMode: PdaSettings.uiModeStudio,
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
            'totalEntryCount': 5,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>['appr-9'],
            'header': <String, Object?>{
              'id': 'sess-42',
              'nodeId': 'node-cloud-1',
              'title': 'Mobile Stage 1 Verification',
              'agentId': 'agy',
              'workspacePath': '/workspace/polyglot-mobile',
              'status': 'needsPermission',
              'currentModelLabel': 'Gemini Neon',
            },
            'entries': <Object?>[
              wireUserEntry(
                id: 'u1',
                seq: 1,
                text: 'Run unit tests',
                timestamp: '2026-12-20T12:00:00Z',
              ),
              wireCatalogThoughtEntry(
                id: 'th1',
                seq: 2,
                timestamp: '2026-12-20T12:00:00Z',
              ),
              wireToolCallEntry(
                id: 't1',
                seq: 3,
                title: 'flutter test',
                status: 'completed',
                timestamp: '2026-12-20T12:00:01Z',
              ),
              wireAssistantEntry(
                id: 'a1',
                seq: 4,
                text: 'Running **verification** on *中文斜体* now.',
                modelLabel: 'Gemini Neon',
                timestamp: '2026-12-20T12:00:02Z',
              ),
              wireCatalogLocalShellEntry(
                id: 'sh1',
                seq: 5,
                command: 'git status -s',
                exitCode: 0,
                isRunning: false,
                timestamp: '2026-12-20T12:00:03Z',
              ),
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
          },
        ),
      );
      controller.mirrorStore.handleApprovalRequested(
        HubEnvelope(
          type: HubMessageType.approvalRequested,
          nodeId: 'node-cloud-1',
          payload: <String, Object?>{
            'approvalId': 'appr-9',
            'nodeId': 'node-cloud-1',
            'sessionId': 'sess-42',
            'kind': 'permission',
            'receivedAt': '2026-12-20T12:00:04Z',
            'permission': <String, Object?>{
              'toolName': 'run_command',
              'title': 'Build release bundle',
              'commandPreview': 'flutter build apk --debug',
              'changedFiles': const <Object?>[],
              'details': const <Object?>[],
              'inlineDetail': const <Object?>[],
              'hasMoreDetail': false,
              'nextDetailCursor': null,
              'totalDetailBytes': 0,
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
      // Consecutive thought + tool_call collapse into a single stable
      // ActivityStepGroupCard (#8a); tapping expands both steps inline.
      expect(find.byType(ActivityStepGroupCard), findsOneWidget);
      await tester.tap(find.byType(ActivityStepGroupCard));
      await tester.pumpAndSettle();
      expect(find.text('Thought'), findsOneWidget);
      expect(find.text('flutter test'), findsOneWidget);
      expect(find.text('! \$ git status -s'), findsOneWidget);
      expect(find.text('Permission Required'), findsOneWidget);
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);

      // Permanent composer pill stack & CodeQuickBar are retired (TD-005).
      expect(
        find.byKey(const ValueKey<String>('composer-cfg-model')),
        findsNothing,
      );
      expect(find.text('/compact'), findsNothing);

      // Tapping an approval button while disconnected surfaces SnackBar instead of throwing.
      await tester.tap(find.text('Allow once'));
      await tester.pump();
      expect(find.textContaining('Approval failed:'), findsOneWidget);

      controller.dispose();
    },
  );

  testWidgets(
    'ChatScreen surfaces live run status banner, FIFO prompt queue, and Queue/Steer toggle',
    (tester) async {
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeStudio),
        ),
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      await controller.init(autoConnect: false);

      controller.mirrorStore.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'sessionId': 'sess-local-1',
            'seq': 2,
            'header': <String, Object?>{
              'id': 'sess-local-1',
              'nodeId': kLocalPhoneNodeId,
              'title': 'On-Device AGY',
              'agentId': 'agy',
              'status': 'running',
              'activityState': 'working',
              'currentModelLabel': 'Gemini Pro',
            },
            'queuedPrompts': <Object?>[
              <String, Object?>{'id': 'q1', 'text': 'Then run flutter test'},
              <String, Object?>{'id': 'q2', 'text': 'Summarize the diff'},
            ],
            'entries': <Object?>[
              <String, Object?>{
                'id': 'tc1',
                'type': 'tool_call',
                'title': 'bash',
                'status': 'in_progress',
                'timestamp': '2026-12-21T10:15:00Z',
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
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-local-1',
            ),
          ),
        ),
      );
      await tester.pump();

      // Live running status lives inline inside Solo Composer (zero floating banner).
      expect(
        find.byKey(const ValueKey<String>('chat-live-status-banner')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('solo-composer-live-status-dot')),
        findsOneWidget,
      );
      final composerField = tester.widget<TextField>(
        find.byKey(const ValueKey<String>('solo-composer-text-field')),
      );
      expect(composerField.decoration?.hintText, 'Working · bash');

      // Dynamic 1D Queue Rail starts as compact anchor and expands on tap.
      final queueAnchor = find.byKey(
        const ValueKey<String>('sky-queue-anchor-badge'),
      );
      expect(queueAnchor, findsOneWidget);
      await tester.tap(queueAnchor);
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('chat-prompt-queue-strip')),
        findsOneWidget,
      );
      expect(find.text('Queued (2)'), findsOneWidget);
      expect(find.text('Then run flutter test'), findsOneWidget);
      expect(find.text('Summarize the diff'), findsOneWidget);

      // Running local session exposes Queue / Steer toggle inside borderless SETTINGS.
      await tester.tap(find.byKey(const ValueKey<String>('chat-top-arc-dial')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      final toggle = find.byKey(
        const ValueKey<String>('settings-buoy-dispatch'),
      );
      expect(toggle, findsOneWidget);
      expect(find.text('Queue'), findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('Steer'), findsOneWidget);

      controller.dispose();
    },
  );

  testWidgets('Settings sheet renders Background Keep-Alive L0–L3 tier card', (
    tester,
  ) async {
    final keepAlive = PdaKeepAliveCoordinator(
      bridge: FakeKeepAliveBridge(),
      idleGraceDuration: Duration.zero,
    );
    final controller = PdaController(
      settingsStore: MemoryPdaSettingsStore(),
      keepAliveCoordinator: keepAlive,
      autoReconnect: false,
      enableLocalAcpd: false,
    );
    await controller.init(autoConnect: false);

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
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showPdaSettingsSheet(ctx, controller),
                child: const Text('Open Settings'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Settings'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('settings-keep-alive-card')),
      250,
      scrollable: find.byType(Scrollable).last,
    );
    expect(
      find.byKey(const ValueKey<String>('settings-keep-alive-card')),
      findsOneWidget,
    );
    expect(find.text('Background Keep-Alive'), findsOneWidget);
    expect(find.text('Active'), findsWidgets);
    expect(
      find.byKey(const ValueKey<String>('settings-allow-background-btn')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey<String>('sleep-tier-l2')));
    await tester.pumpAndSettle();
    expect(controller.sleepTier, PdaSleepTier.l2StandbyNode);
    expect(find.text('Standby'), findsWidgets);

    controller.dispose();
    keepAlive.dispose();
  });

  testWidgets(
    'PdaApp forwards WidgetsBindingObserver.didHaveMemoryPressure to controller.handleMemoryPressure',
    (tester) async {
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeStudio),
        ),
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      await controller.init(autoConnect: false);

      void seedMirror(
        String sessionId, {
        String status = 'idle',
        bool pendingApproval = false,
      }) {
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 2,
              'header': <String, Object?>{
                'id': sessionId,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Session $sessionId',
                'agentId': 'agy',
                'status': status,
                'entryCount': 1,
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': '$sessionId-e1',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-28T12:00:00Z',
                  'text': 'Hello $sessionId',
                  'isStreaming': false,
                },
              ],
              if (pendingApproval)
                'pendingApprovals': <Object?>[
                  <String, Object?>{
                    'approvalId': 'appr-$sessionId',
                    'nodeId': kLocalPhoneNodeId,
                    'sessionId': sessionId,
                    'kind': 'permission',
                    'receivedAt': '2026-12-28T12:00:01Z',
                  },
                ],
            },
          ),
        );
      }

      // 2 inactive idle mirrors, 1 active open mirror, 1 running mirror, 1 approval mirror.
      seedMirror('idle-1');
      seedMirror('idle-2');
      controller.enterSession(kLocalPhoneNodeId, 'active-1');
      seedMirror('active-1');
      seedMirror('running-1', status: 'running');
      seedMirror('approval-1', pendingApproval: true);

      await tester.pumpWidget(PdaApp(controller: controller));
      await tester.pumpAndSettle();

      expect(controller.mirrorFor(kLocalPhoneNodeId, 'idle-1'), isNotNull);
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'idle-2'), isNotNull);

      tester.binding.handleMemoryPressure();
      await tester.pump();

      expect(controller.mirrorFor(kLocalPhoneNodeId, 'idle-1'), isNull);
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'idle-2'), isNull);
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'active-1'), isNotNull);
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'running-1'), isNotNull);
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'approval-1'), isNotNull);

      controller.dispose();
    },
  );

  testWidgets(
    'ChatScreen ref-counts duplicate push-pop and enters new session before leaving old on switch',
    (tester) async {
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(
          const PdaSettings(uiMode: PdaSettings.uiModeStudio),
        ),
        autoReconnect: false,
        enableLocalAcpd: false,
        maxInactiveMirrors: 0,
        maxInactiveMirrorEntries: 0,
      );
      await controller.init(autoConnect: false);

      void seedMirror(String sessionId) {
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 1,
              'header': <String, Object?>{
                'id': sessionId,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Chat $sessionId',
                'agentId': 'agy',
                'status': 'idle',
                'entryCount': 1,
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': '$sessionId-e1',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-28T12:00:00Z',
                  'text': 'Body $sessionId',
                  'isStreaming': false,
                },
              ],
            },
          ),
        );
      }

      seedMirror('dup-1');

      Widget wrap(Widget child) => PolyglotWindowScope(
        isWindowFocused: false,
        glowEnabled: false,
        fileIconThemeId: 'catppuccin',
        accentId: 'supernova',
        child: MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: child,
        ),
      );

      // 1. Mount two ChatScreens for the same session -> refcount == 2.
      await tester.pumpWidget(
        wrap(
          Stack(
            children: [
              ChatScreen(
                key: const ValueKey<String>('chat-a'),
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'dup-1',
              ),
              ChatScreen(
                key: const ValueKey<String>('chat-b'),
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'dup-1',
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(
        controller.mirrorsForTesting.activeSessionRefCount(
          kLocalPhoneNodeId,
          'dup-1',
        ),
        2,
      );

      // 2. Unmount one duplicate ChatScreen -> refcount drops to 1; MUST stay
      //    protected even with maxInactiveMirrors=0 and handleMemoryPressure().
      await tester.pumpWidget(
        wrap(
          ChatScreen(
            key: const ValueKey<String>('chat-a'),
            controller: controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: 'dup-1',
          ),
        ),
      );
      await tester.pump();
      expect(
        controller.mirrorsForTesting.activeSessionRefCount(
          kLocalPhoneNodeId,
          'dup-1',
        ),
        1,
      );
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'dup-1'), isNotNull);
      controller.handleMemoryPressure();
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'dup-1'), isNotNull);

      // 3. Switch the mounted ChatScreen in place from dup-1 -> switch-2 via
      //    didUpdateWidget: switch-2 is entered BEFORE dup-1 is left, so dup-1
      //    is evicted (budget=0) while switch-2 stays protected!
      seedMirror('switch-2');
      await tester.pumpWidget(
        wrap(
          ChatScreen(
            key: const ValueKey<String>('chat-a'),
            controller: controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: 'switch-2',
          ),
        ),
      );
      await tester.pump();
      expect(
        controller.mirrorsForTesting.activeSessionRefCount(
          kLocalPhoneNodeId,
          'dup-1',
        ),
        0,
      );
      expect(
        controller.mirrorsForTesting.activeSessionRefCount(
          kLocalPhoneNodeId,
          'switch-2',
        ),
        1,
      );
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'dup-1'), isNull);
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'switch-2'), isNotNull);

      // 4. Unmount the final ChatScreen -> refcount drops to 0 and switch-2 evicts.
      await tester.pumpWidget(wrap(const SizedBox.shrink()));
      await tester.pump();
      expect(
        controller.mirrorsForTesting.activeSessionRefCount(
          kLocalPhoneNodeId,
          'switch-2',
        ),
        0,
      );
      expect(controller.mirrorFor(kLocalPhoneNodeId, 'switch-2'), isNull);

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

