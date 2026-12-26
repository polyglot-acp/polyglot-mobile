import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_self_updater.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/diagnostics_log_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

final class _MemorySettingsStore implements PdaSettingsStore {
  PdaSettings _settings = const PdaSettings();

  @override
  Future<PdaSettings> load() async => _settings;

  @override
  Future<void> save(PdaSettings settings) async {
    _settings = settings;
  }
}

void main() {
  test('ring buffer evicts oldest entries past maxEntries', () {
    var tick = 0;
    final log = PdaDiagnosticsLog(
      maxEntries: 3,
      clock: () => DateTime.utc(2026, 12, 21, 1, 0, tick++),
    );
    log.info('sync', 'first');
    log.info('sync', 'second');
    log.warn('local', 'third');
    log.error('updater', 'fourth');

    expect(log.length, 3);
    expect(log.entries.map((e) => e.message).toList(), [
      'second',
      'third',
      'fourth',
    ]);
    expect(log.errorCount, 1);
    expect(log.warnCount, 1);
  });

  test('redacts bearer tokens and key-value secrets in messages and exports', () {
    final log = PdaDiagnosticsLog(
      clock: () => DateTime.utc(2026, 12, 21, 1, 2, 3),
    );
    log.error(
      'sync',
      'HTTP 401 Authorization: Bearer secret_abc123.xyz?token=my_tok_99',
      detail: 'password=hunter2 api_key=sk-test-0001',
    );

    final entry = log.entries.single;
    expect(entry.message, isNot(contains('secret_abc123')));
    expect(entry.message, isNot(contains('my_tok_99')));
    expect(entry.message, contains('Bearer [REDACTED]'));
    expect(entry.message, contains('token=[REDACTED]'));
    expect(entry.detail, isNot(contains('hunter2')));
    expect(entry.detail, isNot(contains('sk-test-0001')));

    final report = log.formatPlainText(
      version: const PdaAppVersionInfo(versionName: '0.1.0', versionCode: 1003),
      connectionSummary: 'token=leak_attempt',
    );
    expect(report, contains('App: 0.1.0+1003'));
    expect(report, isNot(contains('leak_attempt')));
    expect(report, contains('token=[REDACTED]'));
  });

  test('captureDebugPrint classifies known prefixes and severity', () {
    final log = PdaDiagnosticsLog();
    log.captureDebugPrint('[LocalAcpdService] Installed runtime archive');
    log.captureDebugPrint('[PdaController] Failed setting bypass-permissions: boom');
    log.captureDebugPrint('[PdaSelfUpdater] Warn: retrying manifest fetch');
    log.captureDebugPrint('[PhoneUse] Empty tree on com.tencent.mm');
    log.captureDebugPrint('[PdaRelayHostBridge] Inbound node.mcp.call');

    expect(log.entries[0].category, 'local');
    expect(log.entries[0].level, PdaLogLevel.info);
    expect(log.entries[1].category, 'sync');
    expect(log.entries[1].level, PdaLogLevel.error);
    expect(log.entries[2].category, 'updater');
    expect(log.entries[2].level, PdaLogLevel.warn);
    expect(log.entries[3].category, 'pu');
    expect(log.entries[4].category, 'relay');
  });

  testWidgets('DiagnosticsLogScreen filters errors, expands details, and clears', (
    tester,
  ) async {
    final log = PdaDiagnosticsLog(
      clock: () => DateTime.utc(2026, 12, 21, 9, 30, 0),
    );
    log.info('sync', 'Subscribed to session alpha');
    log.warn(
      'pu',
      '[pu_ui_tree] (com.tencent.mm) inspected 0 nodes',
      detail: 'w#12(TYPE_APPLICATION, pkg=com.tencent.mm, root=FrameLayout, childCount=0)',
    );
    log.debug('relay', 'Remote MCP pu_status -> status=200 (14ms)');
    log.error(
      'local',
      'PRoot exited with status 127',
      detail: 'stack frame #0 example.dart:42',
    );

    final controller = PdaController(
      settingsStore: _MemorySettingsStore(),
      diagnosticsLog: log,
      enableLocalAcpd: false,
      autoReconnect: false,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: AccentPreset.all.first.id,
        ),
        home: DiagnosticsLogScreen(controller: controller),
      ),
    );

    expect(find.text('Diagnostics Log'), findsOneWidget);
    expect(find.text('Subscribed to session alpha'), findsOneWidget);
    expect(find.text('PRoot exited with status 127'), findsOneWidget);

    // Filter to PU only and expand window diagnostics detail.
    await tester.tap(find.byKey(const ValueKey<String>('diag-filter-pu')));
    await tester.pump();
    expect(find.text('[pu_ui_tree] (com.tencent.mm) inspected 0 nodes'), findsOneWidget);
    expect(find.text('Subscribed to session alpha'), findsNothing);
    await tester.tap(find.text('[pu_ui_tree] (com.tencent.mm) inspected 0 nodes'));
    await tester.pump();
    expect(
      find.text('w#12(TYPE_APPLICATION, pkg=com.tencent.mm, root=FrameLayout, childCount=0)'),
      findsOneWidget,
    );

    // Filter to Relay only.
    await tester.tap(find.byKey(const ValueKey<String>('diag-filter-relay')));
    await tester.pump();
    expect(find.text('Remote MCP pu_status -> status=200 (14ms)'), findsOneWidget);
    expect(find.text('PRoot exited with status 127'), findsNothing);

    // Filter to Err/Warn only (1 error + 1 warn = 2).
    await tester.tap(find.text('Err/Warn (2)'));
    await tester.pump();
    expect(find.text('Subscribed to session alpha'), findsNothing);
    expect(find.text('PRoot exited with status 127'), findsOneWidget);

    // Tap error row to expand stack detail.
    await tester.tap(find.text('PRoot exited with status 127'));
    await tester.pump();
    expect(find.text('stack frame #0 example.dart:42'), findsOneWidget);

    // Clear all logs.
    await tester.tap(find.byTooltip('Clear logs'));
    await tester.pump();
    expect(find.text('No matching diagnostic entries yet.'), findsOneWidget);
  });

  testWidgets(
    'session error delta logs to diagnostics and tapping error banner reveals full detail',
    (tester) async {
      final log = PdaDiagnosticsLog(
        clock: () => DateTime.utc(2026, 12, 21, 16, 4, 26),
      );
      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      final localService = LocalAcpdService(
        testEnvelopeSender: (_) => true,
        testEngineEvents: events.stream,
        initialLocalNode: HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'mobile',
          platform: 'android',
          arch: 'aarch64',
          online: true,
          agents: const <HubRemoteAgent>[
            HubRemoteAgent(
              id: 'agy',
              name: 'Antigravity (AGY)',
              installed: true,
            ),
          ],
          sessions: const <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-err-1',
              nodeId: kLocalPhoneNodeId,
              title: 'Image Test',
              agentId: 'agy',
              status: 'idle',
            ),
          ],
        ),
      );

      final controller = PdaController(
        settingsStore: _MemorySettingsStore(),
        diagnosticsLog: log,
        localAcpdService: localService,
        autoReconnect: false,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: AccentPreset.all.first.id,
          ),
          home: ChatScreen(
            controller: controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-err-1',
          ),
        ),
      );
      await tester.pump();

      const fullError =
          'ACP RPC "session/prompt" failed (-32602): Invalid prompt: prompt[1]: '
          'image: invalid image/jpeg payload: image header format "image/png" '
          'does not match image/jpeg';

      localService.handleRawEngineEventForTesting(<String, Object?>{
        'v': 1,
        'id': 'ev-err-1',
        'type': HubMessageType.sessionDelta,
        'ts': '2026-12-21T08:04:26Z',
        'nodeId': kLocalPhoneNodeId,
        'payload': <String, Object?>{
          'sessionId': 'sess-err-1',
          'baseSeq': 0,
          'seq': 1,
          'ops': <Object?>[
            <String, Object?>{
              'op': 'status_update',
              'status': 'error',
              'activityState': 'error',
              'detail': fullError,
            },
          ],
        },
      });
      await tester.pump();

      expect(log.errorCount, 1);
      expect(log.entries.last.message, contains(fullError));

      // Tapping the truncated error attention card opens the selectable detail sheet.
      await tester.tap(
        find.byKey(const ValueKey<String>('chat-attention-status-card')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('status-detail-full-text')),
        findsOneWidget,
      );
      expect(find.text(fullError), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('status-detail-copy-btn')),
        findsOneWidget,
      );
    },
  );
}
