import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/diagnostics_log_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

final class _ReadyPhoneUseBackend implements PhoneUseBackend {
  @override
  String get backendId => 'fake-ready-a11y';

  @override
  Future<PhoneUseStatus> getStatus() async => const PhoneUseStatus(
    accessibilityEnabled: true,
    serviceConnected: true,
    sdkInt: 35,
    supportsScreenshot: true,
    screenWidthPx: 1080,
    screenHeightPx: 2400,
    density: 3.0,
  );

  @override
  Future<Map<String, Object?>> inspectUiTree({
    int maxNodes = 160,
    int maxDepth = 18,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> takeScreenshot({
    int maxWidth = 720,
    int quality = 75,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> click({
    String? elementId,
    String? viewId,
    String? text,
    String? desc,
    String? contains,
    int index = 0,
    int? x,
    int? y,
    double? normX,
    double? normY,
    bool longPress = false,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> swipe({
    int? fromX,
    int? fromY,
    int? toX,
    int? toY,
    String? direction,
    int durationMs = 320,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> typeText({
    required String text,
    String? elementId,
    String? viewId,
    String? targetText,
    String? desc,
    String? contains,
    int index = 0,
    bool clearFirst = false,
    bool submit = false,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> waitForWindow({
    String? targetPackage,
    String? waitForChangeFrom,
    int timeoutMs = 3000,
    int settleMs = 250,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> globalAction(String action) async =>
      const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> listApps({String? query, int limit = 60}) async =>
      const <String, Object?>{'ok': true};

  @override
  Future<Map<String, Object?>> openApp({
    String? packageName,
    String? appName,
  }) async => const <String, Object?>{'ok': true};

  @override
  Future<void> showOverlay({
    String label = 'PU Active',
    int autoHideMs = 14000,
  }) async {}

  @override
  Future<void> hideOverlay() async {}

  @override
  Future<void> triggerEmergencyStop(String reason) async {}

  @override
  Future<void> resetEmergencyStop() async {}

  @override
  Future<bool> openAccessibilitySettings() async => true;

  @override
  Future<bool> openAppDetailsSettings() async => true;

  @override
  void setEmergencyStopHandler(void Function(String reason)? handler) {}
}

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
  group('Wave 1 live local session inventory projection', () {
    test(
      'LocalAcpdService projects snapshot, delta, and approval events without text_append spam',
      () {
        var notifyCount = 0;
        final initialNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          status: 'online',
          sessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-live-1',
              nodeId: kLocalPhoneNodeId,
              title: 'New Session',
              agentId: 'agy',
              status: 'idle',
              entryCount: 0,
            ),
          ],
        );

        final service = LocalAcpdService(
          testEnvelopeSender: (_) => true,
          initialLocalNode: initialNode,
          onChanged: () => notifyCount += 1,
        );
        addTearDown(service.dispose);

        // 1. session.snapshot updates title, status, entryCount, and model.
        service.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'ev-snap-1',
          'type': HubMessageType.sessionSnapshot,
          'ts': '2026-12-22T02:00:00Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-1',
            'seq': 1,
            'header': <String, Object?>{
              'id': 'sess-live-1',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Fix Edge-to-Edge',
              'agentId': 'agy',
              'status': 'running',
              'currentModelId': 'gemini-4',
              'currentModelLabel': 'Gemini 4',
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'e1',
                'type': 'user_prompt',
                'text': 'Fix status bar',
              },
              <String, Object?>{
                'id': 'e2',
                'type': 'assistant',
                'text': 'Checking styles…',
                'isStreaming': true,
              },
            ],
          },
        });

        final afterSnap = service.localNode!.sessions.single;
        expect(afterSnap.title, 'Fix Edge-to-Edge');
        expect(afterSnap.status, 'running');
        expect(afterSnap.entryCount, 2);
        expect(afterSnap.currentModelLabel, 'Gemini 4');
        expect(notifyCount, 1);

        // 2. Pure text_append token delta MUST NOT trigger _notify().
        service.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'ev-tok-1',
          'type': HubMessageType.sessionDelta,
          'ts': '2026-12-22T02:00:01Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-1',
            'baseSeq': 1,
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e2',
                'delta': ' done',
              },
            ],
          },
        });
        expect(notifyCount, 1);

        // 3. session.delta with title_update, status_update, and entry_append updates inventory.
        service.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'ev-delta-1',
          'type': HubMessageType.sessionDelta,
          'ts': '2026-12-22T02:00:02Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-1',
            'baseSeq': 2,
            'seq': 3,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'title_update',
                'title': 'Edge-to-Edge Verified',
              },
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'e3',
                  'type': 'assistant',
                  'text': 'All green.',
                },
              },
            ],
          },
        });

        final afterDelta = service.localNode!.sessions.single;
        expect(afterDelta.title, 'Edge-to-Edge Verified');
        expect(afterDelta.status, 'idle');
        expect(afterDelta.entryCount, 3);
        expect(notifyCount, 2);

        // 4. approval.requested / approval.resolved update pending flags & node count.
        service.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'ev-app-req',
          'type': HubMessageType.approvalRequested,
          'ts': '2026-12-22T02:00:03Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-1',
            'requestId': 'req-1',
            'kind': 'permission',
          },
        });
        expect(service.localNode!.sessions.single.hasPendingPermission, isTrue);
        expect(service.localNode!.pendingApprovalCount, 1);

        service.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'ev-app-res',
          'type': HubMessageType.approvalResolved,
          'ts': '2026-12-22T02:00:04Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-live-1',
            'requestId': 'req-1',
          },
        });
        expect(
          service.localNode!.sessions.single.hasPendingPermission,
          isFalse,
        );
        expect(service.localNode!.pendingApprovalCount, 0);
      },
    );

    testWidgets(
      'NodesSessionsScreen overlays live mirror title, entry count, and running state',
      (tester) async {
        final localNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          status: 'online',
          sessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-overlay-1',
              nodeId: kLocalPhoneNodeId,
              title: 'New Session',
              agentId: 'agy',
              status: 'idle',
              entryCount: 0,
            ),
          ],
        );
        final localService = LocalAcpdService(
          testEnvelopeSender: (_) => true,
          initialLocalNode: localNode,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(homeMode: PdaSettings.uiModeStudio),
          ),
          localAcpdService: localService,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(() {
          controller.dispose();
          localService.dispose();
        });
        await controller.init(autoConnect: false);

        // Seed live mirror directly (simulating active session mirror ahead of stale inventory).
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-overlay-1',
              'seq': 4,
              'header': <String, Object?>{
                'id': 'sess-overlay-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Live Mirror Title',
                'agentId': 'agy',
                'status': 'running',
                'activityState': 'working',
                'currentModelLabel': 'Gemini 4 Pro',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'm1',
                  'type': 'user_prompt',
                  'text': 'Run checks',
                },
                <String, Object?>{
                  'id': 'm2',
                  'type': 'assistant',
                  'text': 'Working…',
                  'isStreaming': true,
                },
                <String, Object?>{
                  'id': 'm3',
                  'type': 'tool_call',
                  'title': 'bash',
                  'status': 'in_progress',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pump();

        expect(find.text('Live Mirror Title'), findsOneWidget);
        expect(find.text('New Session'), findsNothing);
        expect(find.text('3'), findsOneWidget);
        expect(find.text('Running'), findsOneWidget);
      },
    );
  });

  group('Wave 1 ChatScreen, SettingsSheet & DiagnosticsLogScreen UX fixes', () {
    testWidgets(
      'CodeQuickBar stays hidden until keyboard opens, and normal working banner is deduplicated',
      (tester) async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              sessionUiModes: <String, String>{
                PdaSettings.sessionUiModeKey(kLocalPhoneNodeId, 'sess-chat-1'):
                    PdaSettings.uiModeStudio,
              },
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        // Normal working phase without extra detail or queue -> banner suppressed;
        // empty title on local node -> falls back to "Local Session".
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-chat-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-chat-1',
                'nodeId': kLocalPhoneNodeId,
                'title': '',
                'agentId': 'agy',
                'status': 'running',
                'activityState': 'working',
              },
              'entries': const <Object?>[],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-chat-1',
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Local Session'), findsOneWidget);
        expect(find.text('Remote Session'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('chat-live-status-banner')),
          findsNothing,
        );

        // Focused with keyboard hidden (viewInsets.bottom == 0): quick bar hidden.
        await tester.tap(find.byType(TextField));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('/compact'), findsNothing);

        // Focused with keyboard visible (viewInsets.bottom > 80): quick bar visible.
        tester.view.viewInsets = FakeViewPadding(
          bottom: 200 * tester.view.devicePixelRatio,
        );
        addTearDown(tester.view.resetViewInsets);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('/compact'), findsOneWidget);

        // Dismiss keyboard while still focused: quick bar hides again.
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('/compact'), findsNothing);
      },
    );

    testWidgets(
      'SettingsSheet displays dynamic mcpPhoneUseToolCount instead of hardcoded 9',
      (tester) async {
        final pu = PhoneUseService(
          backend: _ReadyPhoneUseBackend(),
          initialEnabled: true,
        );
        await pu.refreshStatus();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(phoneUseEnabled: true),
          ),
          phoneUseService: pu,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(() {
          controller.dispose();
          pu.dispose();
        });
        await controller.init(autoConnect: false);

        expect(controller.mcpPhoneUseToolCount, isNot(9));

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => showPdaSettingsSheet(ctx, controller),
                  child: const Text('Open Settings'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Settings'));
        await tester.pumpAndSettle();

        final devRow = find.byKey(
          const ValueKey<String>('settings-developer-diagnostics-row'),
        );
        await tester.scrollUntilVisible(
          devRow,
          250,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(devRow);
        await tester.pumpAndSettle();

        final expectedText =
            '${controller.mcpPhoneUseToolCount} pu_* MCP tools';
        final scrollable = find.byType(Scrollable).last;
        await tester.scrollUntilVisible(
          find.textContaining(expectedText),
          250,
          scrollable: scrollable,
        );
        expect(find.textContaining(expectedText), findsOneWidget);
        expect(find.textContaining('9 pu_* MCP tools'), findsNothing);
      },
    );

    testWidgets(
      'DiagnosticsLogScreen preserves expanded entry identity when new logs arrive',
      (tester) async {
        var tick = 0;
        final log = PdaDiagnosticsLog(
          clock: () => DateTime.utc(2026, 12, 22, 1, 0, tick++),
        );
        log.error('local', 'Older failure', detail: 'OLDER_STACK_TRACE_42');
        log.warn('sync', 'Recent warning', detail: 'RECENT_DETAIL_99');

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          diagnosticsLog: log,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        await tester.pumpWidget(
          _wrapApp(DiagnosticsLogScreen(controller: controller)),
        );
        await tester.pump();

        // Expand "Older failure" (currently index 1 in newest-first list).
        await tester.tap(find.text('Older failure'));
        await tester.pump();
        expect(find.text('OLDER_STACK_TRACE_42'), findsOneWidget);
        expect(find.text('RECENT_DETAIL_99'), findsNothing);

        // Append a new log entry (shifts reversed list indices by +1).
        log.info('sync', 'Brand new event', detail: 'NEW_DETAIL_77');
        await tester.pump();

        // "Older failure" MUST remain expanded; "Recent warning" MUST stay collapsed.
        expect(find.text('OLDER_STACK_TRACE_42'), findsOneWidget);
        expect(find.text('RECENT_DETAIL_99'), findsNothing);
        expect(find.text('NEW_DETAIL_77'), findsNothing);
      },
    );
  });
}
