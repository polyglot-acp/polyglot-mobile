import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/async_test_helpers.dart';
import 'support/fake_keep_alive_bridge.dart';
import 'support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

enum _SubscribeReplyMode {
  snapshot,
  upToDateAck,
  silentDrop,
  pausedError,
  invalidSnapshot,
}

final class _BudgetTestHubServer {
  late final HttpServer server;
  final List<HubEnvelope> received = <HubEnvelope>[];
  final TestSignal receivedSignal = TestSignal();
  WebSocket? activeSocket;
  _SubscribeReplyMode replyMode = _SubscribeReplyMode.snapshot;
  int snapshotSeq = 1;
  bool _closed = false;

  static const String remoteNodeId = 'node-budget-1';
  static const String remoteSessionId = 'sess-budget-1';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handleRequest);
  }

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  List<HubEnvelope> get subscribes => received
      .where((e) => e.type == HubMessageType.sessionSubscribe)
      .toList(growable: false);

  Future<void> waitForSubscribes(int count) => waitForListenable(
    receivedSignal,
    () => subscribes.length >= count,
    reason: 'Timed out waiting for $count session.subscribe frames',
  );

  void sendEnvelope(WebSocket ws, HubEnvelope env) {
    if (_closed) return;
    ws.add(jsonEncode(env.toJson()));
  }

  void sendPresence({required bool online}) {
    final ws = activeSocket;
    if (ws == null) return;
    sendEnvelope(
      ws,
      HubEnvelope(
        type: HubMessageType.nodePresence,
        payload: <String, Object?>{
          'nodes': <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': remoteNodeId,
              'name': 'Remote Workstation',
              'kind': 'desktop',
              'platform': 'linux',
              'arch': 'x86_64',
              'online': online,
            },
          ],
        },
      ),
    );
  }

  void sendDelta({required int seq, String status = 'idle'}) {
    final ws = activeSocket;
    if (ws == null) return;
    sendEnvelope(
      ws,
      HubEnvelope(
        type: HubMessageType.sessionDelta,
        nodeId: remoteNodeId,
        payload: <String, Object?>{
          'sessionId': remoteSessionId,
          'seq': seq,
          'ops': <Map<String, Object?>>[
            <String, Object?>{
              'op': 'status_update',
              'status': status,
              'activityState': status == 'idle' ? 'idle' : 'working',
            },
          ],
        },
      ),
    );
  }

  Future<void> _handleRequest(HttpRequest req) async {
    if (req.uri.path == '/v1/nodes') {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': remoteNodeId,
                'name': 'Remote Workstation',
                'kind': 'desktop',
                'platform': 'linux',
                'arch': 'x86_64',
                'online': true,
                'agents': const <Map<String, Object?>>[],
                'sessions': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': remoteSessionId,
                    'nodeId': remoteNodeId,
                    'title': 'Budget Test Session',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': '/workspace/demo',
                  },
                ],
              },
            ],
          }),
        );
      await req.response.close();
      return;
    }

    if (req.uri.path == '/v1/ws') {
      final ws = await WebSocketTransformer.upgrade(req);
      activeSocket = ws;
      ws.listen((raw) {
        if (_closed || raw is! String) return;
        final decoded = (jsonDecode(raw) as Map<Object?, Object?>)
            .cast<String, Object?>();
        final env = HubEnvelope.fromJson(decoded);
        received.add(env);
        _onEnvelope(ws, env);
        receivedSignal.emit();
      });
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _onEnvelope(WebSocket ws, HubEnvelope env) {
    if (env.type != HubMessageType.sessionSubscribe) return;
    final sid = (env.payload['sessionId'] as String?) ?? remoteSessionId;
    switch (replyMode) {
      case _SubscribeReplyMode.snapshot:
        sendEnvelope(
          ws,
          wireSnapshotEnvelope(
            nodeId: remoteNodeId,
            sessionId: sid,
            seq: snapshotSeq,
            title: 'Budget Test Session',
            status: 'idle',
          ),
        );
      case _SubscribeReplyMode.upToDateAck:
        // Mirror polyglot-server protocol.NewAckEnvelope: correlationId + nodeId
        // + detail="up_to_date" (intentionally omitting sessionId in payload).
        sendEnvelope(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: env.id,
            nodeId: remoteNodeId,
            payload: const <String, Object?>{
              'ok': true,
              'detail': 'up_to_date',
            },
          ),
        );
      case _SubscribeReplyMode.pausedError:
        sendEnvelope(
          ws,
          HubEnvelope(
            type: HubMessageType.error,
            correlationId: env.id,
            nodeId: remoteNodeId,
            payload: const <String, Object?>{
              'code': 'auto_resubscribe_paused',
              'message': 'auto-resubscribe paused',
            },
          ),
        );
      case _SubscribeReplyMode.invalidSnapshot:
        // Malformed legacy snapshot missing ADR 0007 required fields
        // (`totalEntryCount`, `pendingApprovalIds`).
        sendEnvelope(
          ws,
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: remoteNodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': snapshotSeq + 1,
              'header': <String, Object?>{
                'id': sid,
                'nodeId': remoteNodeId,
                'title': 'Malformed Legacy Snapshot',
                'agentId': 'demo-acp',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );
      case _SubscribeReplyMode.silentDrop:
        break;
    }
  }

  Future<void> close() async {
    _closed = true;
    try {
      await activeSocket?.close();
    } catch (_) {}
    await server.close(force: true);
    receivedSignal.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'sustained fault without snapshot/delta/up_to_date stops auto-resubscribe growth across shared auto paths',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final hub = _BudgetTestHubServer();
        await hub.start();
        addTearDown(hub.close);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok-budget',
              deviceId: 'dev-mobile-budget',
              deviceName: 'Test PDA',
            ),
          ),
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
          cancelRecoveryTimeout: const Duration(milliseconds: 40),
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);
        await controller.connect();

        // 1. Initial manual subscribe gets a healthy snapshot.
        controller.subscribeSession(
          _BudgetTestHubServer.remoteNodeId,
          _BudgetTestHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await hub.waitForSubscribes(1);
        expect(hub.subscribes.first.payload['trigger'], 'manual');
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _BudgetTestHubServer.remoteNodeId,
                    _BudgetTestHubServer.remoteSessionId,
                  )
                  ?.lastSeq ==
              1,
        );

        bool isRemoteNodeOnline() => controller.nodes.any(
          (n) => n.nodeId == _BudgetTestHubServer.remoteNodeId && n.online,
        );

        // 2. Sustained fault: Hub stops returning snapshot/delta/up_to_date.
        hub.replyMode = _SubscribeReplyMode.pausedError;

        // Repeatedly flap node offline -> online and resume foreground 4 times,
        // waiting deterministically for each presence frame to be observed so
        // no stale presence packet leaks across phases under CPU contention.
        for (var i = 0; i < 4; i++) {
          hub.sendPresence(online: false);
          await waitForListenable(controller, () => !isRemoteNodeOnline());
          hub.sendPresence(online: true);
          await waitForListenable(controller, isRemoteNodeOnline);
          if (i == 0) {
            await hub.waitForSubscribes(2);
            await waitForListenable(
              controller,
              () => controller.isSyncPaused(
                _BudgetTestHubServer.remoteNodeId,
                _BudgetTestHubServer.remoteSessionId,
              ),
            );
          }
          controller.handleAppResumed();
          await flushEventQueue();
        }

        // Initial manual subscribe (1) + exactly 1 auto resubscribe across ALL auto paths.
        expect(hub.subscribes.length, 2);
        expect(hub.subscribes[1].payload['trigger'], 'auto');

        // 3. Explicit manual subscribe sends trigger="manual" and refills budget.
        await controller.forceResyncSession(
          _BudgetTestHubServer.remoteNodeId,
          _BudgetTestHubServer.remoteSessionId,
        );
        await hub.waitForSubscribes(3);
        expect(hub.subscribes[2].payload['trigger'], 'manual');

        // With budget refilled to 1, cancel recovery watchdog spends the single
        // shared auto unit with trigger="auto", and subsequent app resumes stop.
        hub.sendDelta(seq: 2, status: 'running');
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _BudgetTestHubServer.remoteNodeId,
                    _BudgetTestHubServer.remoteSessionId,
                  )
                  ?.lastSeq ==
              2,
        );
        controller.cancelTurn(
          _BudgetTestHubServer.remoteNodeId,
          _BudgetTestHubServer.remoteSessionId,
        );
        await hub.waitForSubscribes(4);
        expect(hub.subscribes[3].payload['trigger'], 'auto');
        await waitForListenable(
          controller,
          () => controller.isSyncPaused(
            _BudgetTestHubServer.remoteNodeId,
            _BudgetTestHubServer.remoteSessionId,
          ),
        );

        // Budget is now 0 again; further resumes and node flaps must NOT send.
        controller.handleAppResumed();
        hub.sendPresence(online: false);
        await waitForListenable(controller, () => !isRemoteNodeOnline());
        hub.sendPresence(online: true);
        await waitForListenable(controller, isRemoteNodeOnline);
        await flushEventQueue();
        expect(hub.subscribes.length, 4);
      }, _DirectHttpOverrides());
    },
  );

  test(
    'healthy session survives 5 consecutive foreground resumes via correlated ack up_to_date',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final hub = _BudgetTestHubServer();
        await hub.start();
        addTearDown(hub.close);

        final diag = PdaDiagnosticsLog();
        final controller = PdaController(
          diagnosticsLog: diag,
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok-healthy',
              deviceId: 'dev-mobile-healthy',
              deviceName: 'Test PDA',
            ),
          ),
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);
        await controller.connect();

        controller.subscribeSession(
          _BudgetTestHubServer.remoteNodeId,
          _BudgetTestHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await hub.waitForSubscribes(1);
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _BudgetTestHubServer.remoteNodeId,
                    _BudgetTestHubServer.remoteSessionId,
                  )
                  ?.lastSeq ==
              1,
        );

        // Hub answers subsequent resumes with ack detail="up_to_date" (no sessionId in payload).
        hub.replyMode = _SubscribeReplyMode.upToDateAck;

        for (var i = 0; i < 5; i++) {
          controller.handleAppResumed();
          await hub.waitForSubscribes(i + 2);
          await waitForListenable(
            diag,
            () =>
                diag.entries
                    .where((e) => e.message.startsWith('Session up to date'))
                    .length >=
                i + 1,
            reason: 'correlated ack up_to_date did not arrive for resume #$i',
          );
        }

        expect(hub.subscribes.length, 6);
        expect(hub.subscribes.first.payload['trigger'], 'manual');
        for (var i = 1; i < 6; i++) {
          expect(hub.subscribes[i].payload['trigger'], 'auto');
        }
      }, _DirectHttpOverrides());
    },
  );

  test(
    'refunds unanswered in-flight auto-subscribe when phone connection drops and reconnects (but not on node offline)',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final hub = _BudgetTestHubServer();
        await hub.start();
        addTearDown(hub.close);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok-refund',
              deviceId: 'dev-mobile-refund',
              deviceName: 'Test PDA',
            ),
          ),
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);

        await controller.init(autoConnect: false);
        await controller.connect();

        controller.subscribeSession(
          _BudgetTestHubServer.remoteNodeId,
          _BudgetTestHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await hub.waitForSubscribes(1);
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _BudgetTestHubServer.remoteNodeId,
                    _BudgetTestHubServer.remoteSessionId,
                  )
                  ?.lastSeq ==
              1,
        );

        // 1. Switch to silentDrop: foreground resume sends auto-subscribe with NO reply.
        hub.replyMode = _SubscribeReplyMode.silentDrop;
        controller.handleAppResumed();
        await hub.waitForSubscribes(2);
        expect(hub.subscribes[1].payload['trigger'], 'auto');

        // 2. Node flapping offline -> online MUST NOT refund the unanswered auto-subscribe.
        for (var i = 0; i < 3; i++) {
          hub.sendPresence(online: false);
          await Future<void>.delayed(const Duration(milliseconds: 25));
          hub.sendPresence(online: true);
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(hub.subscribes.length, 2);

        // 3. Phone's own WebSocket disconnects and reconnects -> unanswered in-flight
        //    auto-subscribe MUST be refunded so reconnect sends session.subscribe again.
        await hub.activeSocket?.close();
        await waitForListenable(
          controller,
          () => !controller.isConnected,
          reason: 'controller did not observe phone WS disconnect',
        );

        hub.replyMode = _SubscribeReplyMode.upToDateAck;
        await controller.connect(preserveMirrors: true);
        await hub.waitForSubscribes(3);
        expect(hub.subscribes[2].payload['trigger'], 'auto');
      }, _DirectHttpOverrides());
    },
  );

  testWidgets(
    'ChatScreen shows sync-paused banner on auto_resubscribe_paused or budget exhaustion and tap retries with manual trigger',
    (WidgetTester tester) async {
      await HttpOverrides.runWithHttpOverrides(() async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(360, 792);
        addTearDown(tester.view.reset);

        final hub = _BudgetTestHubServer();
        await tester.runAsync(hub.start);
        addTearDown(() => tester.runAsync(hub.close));

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok-ui-paused',
              deviceId: 'dev-mobile-ui',
              deviceName: 'Test PDA',
            ),
          ),
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);

        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.connect();
          controller.subscribeSession(
            _BudgetTestHubServer.remoteNodeId,
            _BudgetTestHubServer.remoteSessionId,
            trigger: HubSubscribeTrigger.manual,
          );
          await hub.waitForSubscribes(1);
          await waitForListenable(
            controller,
            () =>
                controller
                    .mirrorFor(
                      _BudgetTestHubServer.remoteNodeId,
                      _BudgetTestHubServer.remoteSessionId,
                    )
                    ?.lastSeq ==
                1,
          );
        });

        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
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
                nodeId: _BudgetTestHubServer.remoteNodeId,
                sessionId: _BudgetTestHubServer.remoteSessionId,
              ),
            ),
          ),
        );
        await tester.runAsync(flushEventQueue);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('已暂停同步，点按重试'), findsNothing);

        // Case 1: Hub returns auto_resubscribe_paused -> banner appears.
        await tester.runAsync(() async {
          hub.replyMode = _SubscribeReplyMode.pausedError;
          controller.handleAppResumed();
          await hub.waitForSubscribes(2);
          await waitForListenable(
            controller,
            () => controller.isSyncPaused(
              _BudgetTestHubServer.remoteNodeId,
              _BudgetTestHubServer.remoteSessionId,
            ),
          );
        });
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('已暂停同步，点按重试'), findsOneWidget);

        // Tapping banner sends manual subscribe and clears banner.
        hub.replyMode = _SubscribeReplyMode.snapshot;
        hub.snapshotSeq = 2;
        await tester.tap(find.byKey(const ValueKey<String>('chat-sync-paused-banner')));
        await tester.runAsync(() async {
          await hub.waitForSubscribes(3);
          await waitForListenable(
            controller,
            () =>
                !controller.isSyncPaused(
                  _BudgetTestHubServer.remoteNodeId,
                  _BudgetTestHubServer.remoteSessionId,
                ) &&
                controller
                        .mirrorFor(
                          _BudgetTestHubServer.remoteNodeId,
                          _BudgetTestHubServer.remoteSessionId,
                        )
                        ?.lastSeq ==
                    2,
            reason: 'manual retry snapshot did not arrive before Case 2',
          );
        });
        await tester.pump(const Duration(milliseconds: 250));
        expect(hub.subscribes[2].payload['trigger'], 'manual');
        expect(find.text('已暂停同步，点按重试'), findsNothing);

        // Case 2: Budget exhaustion (silentDrop + 2 auto resumes) -> banner appears.
        await tester.runAsync(() async {
          hub.replyMode = _SubscribeReplyMode.silentDrop;
          controller.handleAppResumed();
          await hub.waitForSubscribes(4);
          controller.handleAppResumed();
          await waitForListenable(
            controller,
            () => controller.isSyncPaused(
              _BudgetTestHubServer.remoteNodeId,
              _BudgetTestHubServer.remoteSessionId,
            ),
          );
        });
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('已暂停同步，点按重试'), findsOneWidget);

        // Tap again -> manual retry clears banner.
        hub.replyMode = _SubscribeReplyMode.snapshot;
        await tester.tap(find.byKey(const ValueKey<String>('chat-sync-paused-banner')));
        await tester.runAsync(() => hub.waitForSubscribes(5));
        await tester.pump(const Duration(milliseconds: 250));
        expect(hub.subscribes[4].payload['trigger'], 'manual');
        expect(find.text('已暂停同步，点按重试'), findsNothing);
        expect(tester.takeException(), isNull);
      }, _DirectHttpOverrides());
    },
  );

  test(
    'R1: rejected catalog snapshots and seq-gapped deltas never refill auto-resubscribe budget',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final hub = _BudgetTestHubServer();
        await hub.start();
        addTearDown(hub.close);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: hub.baseUrl,
              token: 'tok-r1',
              deviceId: 'dev-mobile-r1',
              deviceName: 'Test PDA',
            ),
          ),
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
        );
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        await controller.init(autoConnect: false);
        await controller.connect();

        // 1. Healthy manual subscribe seeds seq=1 and refills budget to 1.
        controller.subscribeSession(
          _BudgetTestHubServer.remoteNodeId,
          _BudgetTestHubServer.remoteSessionId,
          trigger: HubSubscribeTrigger.manual,
        );
        await hub.waitForSubscribes(1);
        await waitForListenable(
          controller,
          () =>
              controller
                  .mirrorFor(
                    _BudgetTestHubServer.remoteNodeId,
                    _BudgetTestHubServer.remoteSessionId,
                  )
                  ?.lastSeq ==
              1,
        );

        // 2. Hub starts replying with malformed snapshots; inject a seq-gapped
        // delta (seq=99 while local=1). The gapped delta MUST NOT refill the
        // budget before triggering catch-up auto-resubscribe (#2), and the
        // rejected invalid snapshot reply MUST NOT refill the budget either.
        hub.replyMode = _SubscribeReplyMode.invalidSnapshot;
        hub.sendDelta(seq: 99, status: 'running');
        await hub.waitForSubscribes(2);
        expect(hub.subscribes[1].payload['trigger'], 'auto');

        await waitForListenable(
          controller,
          () =>
              controller
                  .catalogOverlayFor(
                    _BudgetTestHubServer.remoteNodeId,
                    _BudgetTestHubServer.remoteSessionId,
                  )
                  ?.subscribeError !=
              null,
          reason: 'Rejected invalid snapshot should surface subscribeError',
        );

        // 3. Budget must now be exhausted (0); another auto trigger must pause
        // sync cleanly instead of looping infinitely.
        controller.handleAppResumed();
        await waitForListenable(
          controller,
          () => controller.isSyncPaused(
            _BudgetTestHubServer.remoteNodeId,
            _BudgetTestHubServer.remoteSessionId,
          ),
          reason: 'Auto-resubscribe should pause after budget exhaustion',
        );
        expect(hub.subscribes.length, 2);
      }, _DirectHttpOverrides());
    },
  );
}
