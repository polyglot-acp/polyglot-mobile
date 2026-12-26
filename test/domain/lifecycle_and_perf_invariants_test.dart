import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/async_file_write_queue.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/diagnostics_log_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_keep_alive_bridge.dart';
import '../support/wire_fixtures.dart';

Widget _wrapApp(Widget child) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
    home: child,
  ),
);

HubEnvelope _textAppendDelta({
  required String nodeId,
  required String sessionId,
  required int seq,
  required String entryId,
  required String delta,
}) => wireDeltaEnvelope(
  nodeId: nodeId,
  sessionId: sessionId,
  seq: seq,
  ops: <Map<String, Object?>>[
    <String, Object?>{'op': 'text_append', 'entryId': entryId, 'delta': delta},
  ],
);

void main() {
  group('Streaming coalescing, slice isolation & keep-alive serialization', () {
    testWidgets(
      '50 rapid text_append deltas coalesce into <=3 session notifies with 0 Home rebuilds; structural ops flush synchronously',
      (tester) async {
        const nodeId = 'node-cloud-1';
        const sessionId = 'sess-stream-1';

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(serverUrl: 'https://hub.example.com', token: 'tok_example0001'),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
          streamingCoalesceWindow: const Duration(milliseconds: 20),
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: nodeId,
            name: 'Cloud Sandbox',
            kind: 'cloud',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(id: sessionId, nodeId: nodeId, title: 'Stream', agentId: 'agy', status: 'running'),
            ],
          ),
        ]);
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 1,
            status: 'running',
            entries: <Map<String, Object?>>[
              <String, Object?>{'id': 'a1', 'type': kWireAssistantMessage, 'text': '', 'isStreaming': true},
            ],
          ),
        );

        var homeNotifies = 0;
        var sessionNotifies = 0;
        var otherNotifies = 0;
        var homeBuilds = 0;

        void onNodes() => homeNotifies++;
        void onSession() => sessionNotifies++;
        void onOther() => otherNotifies++;
        final activeSlice = controller.sessionListenableFor(nodeId, sessionId);
        final otherSlice = controller.sessionListenableFor(nodeId, 'sess-other');
        controller.nodesListenable.addListener(onNodes);
        activeSlice.addListener(onSession);
        otherSlice.addListener(onOther);
        addTearDown(() {
          controller.nodesListenable.removeListener(onNodes);
          activeSlice.removeListener(onSession);
          otherSlice.removeListener(onOther);
        });

        await tester.pumpWidget(
          _wrapApp(
            Stack(
              children: <Widget>[
                Offstage(
                  offstage: true,
                  child: ListenableBuilder(
                    listenable: controller.nodesListenable,
                    builder: (_, _) {
                      homeBuilds++;
                      return NodesSessionsScreen(controller: controller);
                    },
                  ),
                ),
                ChatScreen(controller: controller, nodeId: nodeId, sessionId: sessionId),
              ],
            ),
          ),
        );
        await tester.pump();
        final baselineBuilds = homeBuilds;
        homeNotifies = 0;
        sessionNotifies = 0;

        final expected = StringBuffer();
        for (var i = 0; i < 50; i++) {
          final chunk = 't$i ';
          expected.write(chunk);
          controller.mirrorStore.handleSessionDelta(
            _textAppendDelta(nodeId: nodeId, sessionId: sessionId, seq: 2 + i, entryId: 'a1', delta: chunk),
          );
          if (i % 10 == 9) await tester.pump(const Duration(milliseconds: 1));
        }

        expect(homeNotifies, 0);
        expect(sessionNotifies, 0);
        await tester.pump(const Duration(milliseconds: 25));

        expect(homeNotifies, 0);
        expect(homeBuilds, baselineBuilds);
        expect(otherNotifies, 0);
        expect(sessionNotifies, inInclusiveRange(1, 3));
        expect(controller.mirrorFor(nodeId, sessionId)!.entries.last.text, expected.toString());

        // Structural status_update flushes at 0ms synchronously.
        final beforeStructural = sessionNotifies;
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 52,
            ops: const <Map<String, Object?>>[
              <String, Object?>{'op': 'status_update', 'status': 'idle', 'activityState': 'idle'},
            ],
          ),
        );
        expect(homeNotifies, 1);
        expect(sessionNotifies, beforeStructural + 1);

        await tester.pumpWidget(const SizedBox.shrink());
        activeSlice.removeListener(onSession);
        otherSlice.removeListener(onOther);
        expect(controller.activeSessionSliceCount, 0);
      },
    );

    test('PdaKeepAliveCoordinator serializes transitions, recovers after native stop/failure, and skips streaming rescans', () async {
      final bridge = FakeKeepAliveBridge(holdPendingCalls: true);
      final coord = PdaKeepAliveCoordinator(bridge: bridge, idleGraceDuration: Duration.zero);
      addTearDown(coord.dispose);

      coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Turn 1');
      await pumpEventQueue();
      expect(bridge.inFlight, 1);

      coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Turn 2');
      coord.setTier(PdaSleepTier.l3Workstation);
      coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Turn 3 (final)');
      await pumpEventQueue();
      expect(bridge.maxConcurrentInFlight, 1);
      expect(bridge.calls, hasLength(1));

      bridge.completeNext();
      await pumpEventQueue();
      expect(bridge.calls, hasLength(2));
      expect(bridge.calls.last, contains('Turn 3 (final) · L3 Workstation'));
      bridge.completeNext();
      await coord.reconcileIdle;
      expect(coord.status.serviceRunning && coord.status.wakeLockHeld && coord.status.wifiLockHeld, isTrue);

      // Native FGS stop clears cache -> reconcile re-starts cleanly.
      bridge.nativeStatus = const PdaKeepAliveStatus(serviceRunning: false, timedOut: true);
      await coord.refreshPlatformStatus();
      final reApply = coord.reconcile();
      await pumpEventQueue();
      bridge.completeNext();
      await reApply;
      expect(coord.status.serviceRunning, isTrue);

      // Failed MethodChannel call never poisons cache -> retry succeeds.
      final retryBridge = FakeKeepAliveBridge(holdPendingCalls: true)..remainingFailures = 1;
      final retryCoord = PdaKeepAliveCoordinator(bridge: retryBridge, idleGraceDuration: Duration.zero);
      addTearDown(retryCoord.dispose);
      retryCoord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Critical run');
      await pumpEventQueue();
      retryBridge.completeNext();
      await retryCoord.reconcileIdle;
      expect(retryCoord.status.serviceRunning, isFalse);

      final retryFuture = retryCoord.reconcile();
      await pumpEventQueue();
      retryBridge.completeNext();
      await retryFuture;
      expect(retryCoord.status.serviceRunning, isTrue);

      // Pure streaming deltas do not rescan keep-alive workload.
      final autoBridge = FakeKeepAliveBridge();
      final autoKeepAlive = PdaKeepAliveCoordinator(bridge: autoBridge, idleGraceDuration: Duration.zero);
      addTearDown(autoKeepAlive.dispose);
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        keepAliveCoordinator: autoKeepAlive,
        autoReconnect: false,
        enableLocalAcpd: false,
        streamingCoalesceWindow: Duration.zero,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);
      controller.mirrorStore.handleSessionSnapshot(
        wireSnapshotEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'local-s1',
          seq: 1,
          status: 'running',
          entries: <Map<String, Object?>>[
            <String, Object?>{'id': 'a1', 'type': kWireAssistantMessage, 'text': '', 'isStreaming': true},
          ],
        ),
      );
      await pumpEventQueue();
      final syncAfterSnap = controller.keepAliveSyncCountForTesting;
      for (var i = 0; i < 20; i++) {
        controller.mirrorStore.handleSessionDelta(
          _textAppendDelta(nodeId: kLocalPhoneNodeId, sessionId: 'local-s1', seq: 2 + i, entryId: 'a1', delta: 'x'),
        );
      }
      await pumpEventQueue();
      expect(controller.keepAliveSyncCountForTesting, syncAfterSnap);

      controller.mirrorStore.handleSessionDelta(
        wireDeltaEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'local-s1',
          seq: 22,
          ops: const <Map<String, Object?>>[
            <String, Object?>{'op': 'status_update', 'status': 'idle', 'activityState': 'idle'},
          ],
        ),
      );
      await pumpEventQueue();
      expect(autoKeepAlive.hasActiveWork, isFalse);
    });
  });

  group('Non-blocking persistence, plan parity & local inventory projection', () {
    test('LocalSessionStore forbids writeAsStringSync, persists async mutations, and matches plan_replace/plan_update parity', () async {
      expect(File('lib/state/local_session_store.dart').readAsStringSync().contains('writeAsStringSync'), isFalse);

      final tmp = Directory.systemTemp.createTempSync('domain_store_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final sessionsDir = p.join(tmp.path, 'local_sessions');
      final store = LocalSessionStore(sessionsDir: sessionsDir, flushDebounce: Duration.zero);
      final mirror = PdaSessionMirrorStore(streamingCoalesceWindow: Duration.zero);
      addTearDown(() {
        store.dispose();
        mirror.dispose();
      });

      final snap = wireSnapshotEnvelope(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-store',
        seq: 1,
        status: 'running',
        entries: <Map<String, Object?>>[
          <String, Object?>{'id': 'a1', 'type': 'assistant_message', 'text': '', 'isStreaming': true},
        ],
      );
      store.ingestEnvelope(snap);
      mirror.handleSessionSnapshot(snap);

      for (var i = 0; i < 15; i++) {
        final d = _textAppendDelta(nodeId: kLocalPhoneNodeId, sessionId: 'sess-store', seq: 2 + i, entryId: 'a1', delta: 'k$i ');
        store.ingestEnvelope(d);
        mirror.handleSessionDelta(d);
      }
      final planDelta = wireDeltaEnvelope(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-store',
        seq: 17,
        ops: const <Map<String, Object?>>[
          <String, Object?>{
            'op': 'plan_replace',
            'entries': <Object?>[
              <String, Object?>{'content': 'Step A', 'status': 'completed'},
            ],
          },
          <String, Object?>{
            'op': 'plan_update',
            'steps': <Object?>[
              <String, Object?>{'content': 'Step B', 'status': 'in_progress'},
            ],
          },
          <String, Object?>{'op': 'entry_finalize', 'entryId': 'a1'},
        ],
      );
      store.ingestEnvelope(planDelta);
      mirror.handleSessionDelta(planDelta);
      await store.flush();

      final reloaded = LocalSessionStore(sessionsDir: sessionsDir);
      addTearDown(reloaded.dispose);
      final rec = reloaded.loadAll().single;
      expect(rec.entries.single['isStreaming'], isFalse);
      expect(rec.plan, equals(mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-store').plan));

      // AsyncFileWriteQueue write-then-delete must never resurrect deleted file.
      final queue = AsyncFileWriteQueue();
      final target = p.join(tmp.path, 'ephemeral.json');
      queue.enqueueWrite(target, '{"v":1}');
      queue.enqueueDelete(target);
      await queue.flush();
      expect(File(target).existsSync(), isFalse);
    });

    test('LocalAcpdService projects snapshot/delta/approval without text_append notification spam', () {
      var notifies = 0;
      final service = LocalAcpdService(
        testEnvelopeSender: (_) => true,
        initialLocalNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          sessions: <HubRemoteSession>[
            HubRemoteSession(id: 's1', nodeId: kLocalPhoneNodeId, title: 'New', agentId: 'agy', status: 'idle'),
          ],
        ),
        onChanged: () => notifies++,
      );
      addTearDown(service.dispose);

      service.handleRawEngineEventForTesting(<String, Object?>{
        'v': 1,
        'id': 'ev-1',
        'type': HubMessageType.sessionSnapshot,
        'ts': '2026-12-22T02:00:00Z',
        'nodeId': kLocalPhoneNodeId,
        'payload': <String, Object?>{
          'sessionId': 's1',
          'seq': 1,
          'header': <String, Object?>{'id': 's1', 'nodeId': kLocalPhoneNodeId, 'title': 'Updated', 'agentId': 'agy', 'status': 'running'},
          'entries': <Object?>[
            <String, Object?>{'id': 'e1', 'type': 'assistant', 'text': 'Hi', 'isStreaming': true},
          ],
        },
      });
      expect(notifies, 1);

      // Pure text_append must NOT trigger inventory _notify().
      service.handleRawEngineEventForTesting(<String, Object?>{
        'v': 1,
        'id': 'ev-2',
        'type': HubMessageType.sessionDelta,
        'ts': '2026-12-22T02:00:01Z',
        'nodeId': kLocalPhoneNodeId,
        'payload': <String, Object?>{
          'sessionId': 's1',
          'seq': 2,
          'ops': <Object?>[
            <String, Object?>{'op': 'text_append', 'entryId': 'e1', 'delta': ' there'},
          ],
        },
      });
      expect(notifies, 1);

      service.handleRawEngineEventForTesting(<String, Object?>{
        'v': 1,
        'id': 'ev-3',
        'type': HubMessageType.approvalRequested,
        'ts': '2026-12-22T02:00:02Z',
        'nodeId': kLocalPhoneNodeId,
        'payload': const <String, Object?>{'sessionId': 's1', 'requestId': 'req-1', 'kind': 'permission'},
      });
      expect(service.localNode!.pendingApprovalCount, 1);
      service.handleRawEngineEventForTesting(<String, Object?>{
        'v': 1,
        'id': 'ev-4',
        'type': HubMessageType.approvalResolved,
        'ts': '2026-12-22T02:00:03Z',
        'nodeId': kLocalPhoneNodeId,
        'payload': const <String, Object?>{'sessionId': 's1', 'requestId': 'req-1'},
      });
      expect(service.localNode!.pendingApprovalCount, 0);
    });

    testWidgets('DiagnosticsLogScreen preserves expanded entry identity when new entries arrive', (tester) async {
      var tick = 0;
      final log = PdaDiagnosticsLog(clock: () => DateTime.utc(2026, 12, 22, 1, 0, tick++));
      log.error('local', 'Older failure', detail: 'OLDER_STACK_42');
      log.warn('sync', 'Recent warning', detail: 'RECENT_DETAIL_99');

      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        diagnosticsLog: log,
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);

      await tester.pumpWidget(_wrapApp(DiagnosticsLogScreen(controller: controller)));
      await tester.pump();
      await tester.tap(find.text('Older failure'));
      await tester.pump();
      expect(find.text('OLDER_STACK_42'), findsOneWidget);

      log.info('sync', 'Brand new event', detail: 'NEW_DETAIL_77');
      await tester.pump();
      expect(find.text('OLDER_STACK_42'), findsOneWidget);
      expect(find.text('RECENT_DETAIL_99'), findsNothing);
    });
  });
}
