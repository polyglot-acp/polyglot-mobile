import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/async_file_write_queue.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapWithAerospace(Widget child) => PolyglotWindowScope(
  isWindowFocused: true,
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

HubEnvelope _streamingSnapshot({
  required String nodeId,
  required String sessionId,
  int seq = 1,
}) => HubEnvelope(
  type: HubMessageType.sessionSnapshot,
  nodeId: nodeId,
  payload: <String, Object?>{
    'sessionId': sessionId,
    'seq': seq,
    'header': <String, Object?>{
      'id': sessionId,
      'nodeId': nodeId,
      'title': 'Wave 2A Stream Session',
      'agentId': 'agy',
      'status': 'running',
      'activityState': 'talking',
    },
    'entries': <Object?>[
      <String, Object?>{
        'id': 'u1',
        'type': 'user_prompt',
        'text': 'Stream 50 chunks',
        'timestamp': '2026-12-22T12:00:00Z',
      },
      <String, Object?>{
        'id': 'a1',
        'type': 'agent_message',
        'text': '',
        'isStreaming': true,
        'timestamp': '2026-12-22T12:00:01Z',
      },
    ],
  },
);

HubEnvelope _textAppendDelta({
  required String nodeId,
  required String sessionId,
  required int seq,
  required String entryId,
  required String delta,
  String op = 'text_append',
}) => HubEnvelope(
  type: HubMessageType.sessionDelta,
  nodeId: nodeId,
  payload: <String, Object?>{
    'nodeId': nodeId,
    'sessionId': sessionId,
    'seq': seq,
    'ops': <Object?>[
      <String, Object?>{
        'op': op,
        'entryId': entryId,
        'delta': delta,
      },
    ],
  },
);

final class _CountingKeepAliveBridge implements KeepAlivePlatformBridge {
  int startCalls = 0;
  int stopCalls = 0;
  final List<String> startReasons = <String>[];

  @override
  Future<PdaKeepAliveStatus> getStatus() async => const PdaKeepAliveStatus(
    isIgnoringBatteryOptimizations: true,
  );

  @override
  Future<void> requestIgnoreBatteryOptimizations() async {}

  @override
  Future<void> openAppDetailsSettings() async {}

  @override
  Future<void> openDeveloperOptionsSettings() async {}

  @override
  void setNativeEventHandlers({
    void Function(int? fgsType)? onTimeout,
    void Function(String fgsType)? onFgsTypeChanged,
  }) {}

  @override
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  }) async {
    startCalls++;
    startReasons.add(reason);
  }

  @override
  Future<void> stopKeepAlive() async {
    stopCalls++;
  }
}

void main() {
  group('ADR 0012 Wave 2A: Coalescing & Granular Listenable Slices', () {
    testWidgets(
      '50 rapid text_append deltas coalesce into <=3 session notifies with 0 Home rebuilds, while structural ops flush immediately',
      (tester) async {
        const nodeId = 'node-cloud-1';
        const sessionId = 'sess-stream-1';
        const otherSessionId = 'sess-other-2';

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'tok_example0001',
              deviceId: 'dev_01',
              deviceName: 'Mobile Lab',
            ),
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
              HubRemoteSession(
                id: sessionId,
                nodeId: nodeId,
                title: 'Wave 2A Stream Session',
                agentId: 'agy',
                status: 'running',
              ),
            ],
          ),
        ]);
        controller.mirrorStore.handleSessionSnapshot(
          _streamingSnapshot(nodeId: nodeId, sessionId: sessionId, seq: 1),
        );

        var homeSliceNotifications = 0;
        var activeSessionNotifications = 0;
        var otherSessionNotifications = 0;
        var homeSubtreeBuilds = 0;

        void onNodes() => homeSliceNotifications++;
        void onActiveSession() => activeSessionNotifications++;
        void onOtherSession() => otherSessionNotifications++;

        final activeSlice = controller.sessionListenableFor(nodeId, sessionId);
        final otherSlice = controller.sessionListenableFor(
          nodeId,
          otherSessionId,
        );
        controller.nodesListenable.addListener(onNodes);
        activeSlice.addListener(onActiveSession);
        otherSlice.addListener(onOtherSession);
        addTearDown(() {
          controller.nodesListenable.removeListener(onNodes);
          activeSlice.removeListener(onActiveSession);
          otherSlice.removeListener(onOtherSession);
        });

        // Pump a widget tree hosting both backgrounded NodesSessionsScreen and
        // foreground ChatScreen simultaneously (mirroring Navigator route stack).
        await tester.pumpWidget(
          _wrapWithAerospace(
            Stack(
              children: <Widget>[
                Offstage(
                  offstage: true,
                  child: ListenableBuilder(
                    listenable: controller.nodesListenable,
                    builder: (context, _) {
                      homeSubtreeBuilds++;
                      return NodesSessionsScreen(controller: controller);
                    },
                  ),
                ),
                ChatScreen(
                  controller: controller,
                  nodeId: nodeId,
                  sessionId: sessionId,
                ),
              ],
            ),
          ),
        );
        await tester.pump();

        final baselineHomeBuilds = homeSubtreeBuilds;
        homeSliceNotifications = 0;
        activeSessionNotifications = 0;
        otherSessionNotifications = 0;

        // Fire 50 rapid text_append chunks spanning 5ms total (0.1ms apart).
        final expectedBuffer = StringBuffer();
        for (var i = 0; i < 50; i++) {
          final chunk = 't$i ';
          expectedBuffer.write(chunk);
          controller.mirrorStore.handleSessionDelta(
            _textAppendDelta(
              nodeId: nodeId,
              sessionId: sessionId,
              seq: 2 + i,
              entryId: 'a1',
              delta: chunk,
            ),
          );
          if (i % 10 == 9) {
            await tester.pump(const Duration(milliseconds: 1));
          }
        }

        // Still inside the 20ms coalesce window: zero Home rebuilds, zero
        // unrelated session notifications, and streaming notifications coalesced.
        expect(homeSliceNotifications, 0);
        expect(homeSubtreeBuilds, baselineHomeBuilds);
        expect(otherSessionNotifications, 0);
        expect(activeSessionNotifications, 0);

        // Advance past the 20ms coalescing window.
        await tester.pump(const Duration(milliseconds: 25));

        expect(homeSliceNotifications, 0);
        expect(homeSubtreeBuilds, baselineHomeBuilds);
        expect(otherSessionNotifications, 0);
        expect(activeSessionNotifications, inInclusiveRange(1, 3));
        expect(
          controller.mirrorFor(nodeId, sessionId)!.entries.last.text,
          expectedBuffer.toString(),
        );

        // Now queue another streaming chunk (starts a fresh 20ms timer), then
        // immediately emit a structural status_update op -> must flush at 0ms
        // delay and notify BOTH nodesListenable and sessionListenableFor.
        final sessionCountBeforeStructural = activeSessionNotifications;
        controller.mirrorStore.handleSessionDelta(
          _textAppendDelta(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 52,
            entryId: 'a1',
            delta: 'tail',
          ),
        );
        expect(activeSessionNotifications, sessionCountBeforeStructural);

        controller.mirrorStore.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'nodeId': nodeId,
              'sessionId': sessionId,
              'seq': 53,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                  'activityState': 'idle',
                },
              ],
            },
          ),
        );

        // Flushed synchronously at 0ms (before any pump)!
        expect(homeSliceNotifications, 1);
        expect(activeSessionNotifications, sessionCountBeforeStructural + 1);
        expect(otherSessionNotifications, 0);

        await tester.pump();
        expect(homeSubtreeBuilds, baselineHomeBuilds + 1);

        // Structural approval_requested also flushes immediately at 0ms.
        final nodesBeforeApproval = homeSliceNotifications;
        final sessBeforeApproval = activeSessionNotifications;
        controller.mirrorStore.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: nodeId,
            payload: <String, Object?>{
              'approvalId': 'appr-wave2a',
              'nodeId': nodeId,
              'sessionId': sessionId,
              'kind': 'permission',
              'permission': <String, Object?>{
                'toolName': 'bash',
                'title': 'Run test',
                'options': const <Object?>[],
              },
            },
          ),
        );
        expect(homeSliceNotifications, nodesBeforeApproval + 1);
        expect(activeSessionNotifications, sessBeforeApproval + 1);

        // Unmounting ChatScreen and removing all slice listeners prunes per-session notifiers.
        await tester.pumpWidget(const SizedBox.shrink());
        activeSlice.removeListener(onActiveSession);
        otherSlice.removeListener(onOtherSession);
        expect(controller.activeSessionSliceCount, 0);
      },
    );

    test(
      'PdaSessionMirrorStore coalesces real 20ms wall-clock streaming bursts and cancels timers on dispose',
      () async {
        final events = <PdaMirrorChangeEvent>[];
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: const Duration(milliseconds: 20),
          onMirrorChanged: events.add,
        );
        store.handleSessionSnapshot(
          _streamingSnapshot(nodeId: 'n1', sessionId: 's1', seq: 1),
        );
        expect(events, hasLength(1));
        expect(events.single.isStructural, isTrue);

        events.clear();
        for (var i = 0; i < 40; i++) {
          store.handleSessionDelta(
            _textAppendDelta(
              nodeId: 'n1',
              sessionId: 's1',
              seq: 2 + i,
              entryId: 'a1',
              delta: 'x',
            ),
          );
        }
        // Coalesced while within the 20ms window.
        expect(events, isEmpty);

        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(events, hasLength(1));
        expect(events.single.isStructural, isFalse);
        expect(events.single.nodeId, 'n1');
        expect(events.single.sessionId, 's1');
        expect(store.mirrorFor('n1', 's1')!.entries.last.text.length, 40);

        // Queue another streaming chunk and dispose immediately; timer must be cancelled.
        events.clear();
        store.handleSessionDelta(
          _textAppendDelta(
            nodeId: 'n1',
            sessionId: 's1',
            seq: 42,
            entryId: 'a1',
            delta: 'after-dispose',
          ),
        );
        store.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 35));
        expect(events, isEmpty);
      },
    );
  });

  group('ADR 0012 Wave 2A: Keep-Alive Workload Isolation', () {
    test(
      'pure streaming deltas do not rescan keep-alive workload, while status_update reconciles promptly',
      () async {
        final bridge = _CountingKeepAliveBridge();
        final keepAlive = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(keepAlive.dispose);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          keepAliveCoordinator: keepAlive,
          autoReconnect: false,
          enableLocalAcpd: false,
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        // Start a local running session -> structural snapshot activates keep-alive.
        controller.mirrorStore.handleSessionSnapshot(
          _streamingSnapshot(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'local-s1',
            seq: 1,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(keepAlive.hasActiveWork, isTrue);
        expect(bridge.startCalls, 1);

        final syncCountAfterSnapshot = controller.keepAliveSyncCountForTesting;
        final startCallsAfterSnapshot = bridge.startCalls;
        final stopCallsAfterSnapshot = bridge.stopCalls;

        // Stream 50 pure text_append + thought_append chunks.
        for (var i = 0; i < 50; i++) {
          controller.mirrorStore.handleSessionDelta(
            _textAppendDelta(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'local-s1',
              seq: 2 + i,
              entryId: 'a1',
              delta: 'chunk-$i ',
            ),
          );
        }
        await Future<void>.delayed(Duration.zero);

        // Zero keep-alive rescans and zero extra bridge invocations during streaming.
        expect(controller.keepAliveSyncCountForTesting, syncCountAfterSnapshot);
        expect(bridge.startCalls, startCallsAfterSnapshot);
        expect(bridge.stopCalls, stopCallsAfterSnapshot);

        // Structural status_update -> idle reconciles keep-alive immediately.
        controller.mirrorStore.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'nodeId': kLocalPhoneNodeId,
              'sessionId': 'local-s1',
              'seq': 52,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                  'activityState': 'idle',
                },
              ],
            },
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(
          controller.keepAliveSyncCountForTesting,
          syncCountAfterSnapshot + 1,
        );
        expect(keepAlive.hasActiveWork, isFalse);
        expect(bridge.stopCalls, stopCallsAfterSnapshot + 1);
      },
    );
  });

  group('ADR 0012 Wave 2A: Non-Blocking LocalSessionStore & Write Queue', () {
    test(
      'rapidly persists 30 async mutations with full fidelity across cold reload and has zero writeAsStringSync',
      () async {
        final storeSource = File(
          'lib/state/local_session_store.dart',
        ).readAsStringSync();
        expect(
          storeSource.contains('writeAsStringSync'),
          isFalse,
          reason:
              'LocalSessionStore must never perform synchronous writeAsStringSync on hot paths',
        );

        final tmp = Directory.systemTemp.createTempSync('polyglot_wave2a_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');

        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: const Duration(milliseconds: 50),
        );

        store.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-async-30',
            nodeId: kLocalPhoneNodeId,
            title: 'Async Store Durability',
            agentId: 'agy',
            status: 'running',
            workspacePath: '/workspace/wave2a',
          ),
        );

        // Mutation 1-3: append user, thought, assistant, and tool entries.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-async-30',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'u1',
                    'type': 'user_prompt',
                    'text': 'Build Wave 2A',
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'th1',
                    'type': 'thought',
                    'text': 'Plan: ',
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'a1',
                    'type': 'assistant_message',
                    'text': '',
                    'isStreaming': true,
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc1',
                    'type': 'tool_call',
                    'toolCallId': 'call_w2a',
                    'title': 'flutter test',
                    'status': 'in_progress',
                  },
                },
              ],
            },
          ),
        );

        // Mutations 2..26: 25 rapid text_append chunks hitting O(1)/reverse lookup.
        final expectedText = StringBuffer();
        for (var i = 0; i < 25; i++) {
          final token = 'tok$i ';
          expectedText.write(token);
          store.ingestEnvelope(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: kLocalPhoneNodeId,
              payload: <String, Object?>{
                'sessionId': 'sess-async-30',
                'seq': 2 + i,
                'ops': <Object?>[
                  <String, Object?>{
                    'op': 'text_append',
                    'entryId': 'a1',
                    'delta': token,
                  },
                ],
              },
            ),
          );
        }

        // Mutations 27..30: thought_append, tool_output_append, plan_replace, entry_finalize.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-async-30',
              'seq': 27,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'thought_append',
                  'entryId': 'th1',
                  'delta': 'coalesce & async queue',
                },
              ],
            },
          ),
        );
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-async-30',
              'seq': 28,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'tool_output_append',
                  'toolCallId': 'call_w2a',
                  'delta': 'All tests passed!\n',
                },
              ],
            },
          ),
        );
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-async-30',
              'seq': 29,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'plan_replace',
                  'entries': <Object?>[
                    <String, Object?>{
                      'id': 'p1',
                      'content': 'Coalesce streaming chunks',
                      'status': 'completed',
                    },
                    <String, Object?>{
                      'id': 'p2',
                      'content': 'Async persistence queue',
                      'status': 'in_progress',
                    },
                  ],
                },
              ],
            },
          ),
        );
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-async-30',
              'seq': 30,
              'ops': <Object?>[
                <String, Object?>{'op': 'entry_finalize', 'entryId': 'a1'},
              ],
            },
          ),
        );

        await store.flush();
        store.dispose();

        // Reload a brand-new LocalSessionStore from disk and verify full fidelity.
        final reloaded = LocalSessionStore(sessionsDir: sessionsDir);
        final records = reloaded.loadAll();
        expect(records, hasLength(1));
        final rec = records.single;
        expect(rec.sessionId, 'sess-async-30');
        expect(rec.seq, 30);
        expect(rec.entries, hasLength(4));
        expect(rec.entries[1]['text'], 'Plan: coalesce & async queue');
        expect(rec.entries[2]['text'], expectedText.toString());
        expect(rec.entries[2]['isStreaming'], isFalse);
        expect(rec.entries[3]['rawOutput'], 'All tests passed!\n');
        expect(rec.plan, hasLength(2));
        expect(rec.plan.first['content'], 'Coalesce streaming chunks');
        expect(rec.plan.last['status'], 'in_progress');
        reloaded.dispose();
      },
    );

    test(
      'AsyncFileWriteQueue serializes write-then-delete without resurrection and survives errors',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_queue_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final errors = <String>[];
        final queue = AsyncFileWriteQueue(
          onError: (path, err, _) => errors.add('$path: $err'),
        );

        final target = p.join(tmp.path, 'session.json');
        for (var i = 0; i < 20; i++) {
          queue.enqueueWrite(target, '{"seq": $i}');
        }
        await queue.flush();
        expect(File(target).readAsStringSync(), '{"seq": 19}');

        // Enqueue a write immediately followed by a delete -> file must not exist.
        queue.enqueueWrite(target, '{"seq": 20}');
        queue.enqueueDelete(target);
        await queue.flush();
        expect(File(target).existsSync(), isFalse);
        expect(errors, isEmpty);
      },
    );
  });

  group('ADR 0012 Wave 2A: plan_replace & plan_update Protocol Parity', () {
    test(
      'both plan_replace and plan_update update PdaSessionMirrorStore and LocalSessionStore identically',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_plan_parity_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final mirror = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirror.dispose);
        final localStore = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        addTearDown(localStore.dispose);

        final snap = HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'sessionId': 'sess-plan',
            'seq': 1,
            'header': <String, Object?>{
              'id': 'sess-plan',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Plan Parity',
              'agentId': 'agy',
              'status': 'running',
            },
            'entries': const <Object?>[],
          },
        );
        mirror.handleSessionSnapshot(snap);
        localStore.ingestEnvelope(snap);

        // 1. plan_replace with `entries` key.
        final planReplaceEnv = HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': 'sess-plan',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'plan_replace',
                'entries': <Object?>[
                  <String, Object?>{
                    'content': 'Step A via plan_replace',
                    'status': 'completed',
                  },
                ],
              },
            ],
          },
        );
        mirror.handleSessionDelta(planReplaceEnv);
        localStore.ingestEnvelope(planReplaceEnv);

        expect(
          mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-plan').plan,
          equals(<Map<String, Object?>>[
            <String, Object?>{
              'content': 'Step A via plan_replace',
              'status': 'completed',
            },
          ]),
        );
        expect(
          localStore.records['sess-plan']!.plan,
          equals(mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-plan').plan),
        );

        // 2. plan_update with `steps` key.
        final planUpdateStepsEnv = HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': 'sess-plan',
            'seq': 3,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'plan_update',
                'steps': <Object?>[
                  <String, Object?>{
                    'content': 'Step B via plan_update(steps)',
                    'status': 'in_progress',
                  },
                  <String, Object?>{
                    'content': 'Step C pending',
                    'status': 'pending',
                  },
                ],
              },
            ],
          },
        );
        mirror.handleSessionDelta(planUpdateStepsEnv);
        localStore.ingestEnvelope(planUpdateStepsEnv);

        expect(
          mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-plan').plan,
          hasLength(2),
        );
        expect(
          mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-plan').plan.first['content'],
          'Step B via plan_update(steps)',
        );
        expect(
          localStore.records['sess-plan']!.plan,
          equals(mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-plan').plan),
        );

        // 3. plan_update with `plan` key survives flush + reload.
        final planUpdatePlanKeyEnv = HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': 'sess-plan',
            'seq': 4,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'plan_update',
                'plan': <Object?>[
                  <String, Object?>{
                    'content': 'Step D via plan_update(plan)',
                    'status': 'completed',
                  },
                ],
              },
            ],
          },
        );
        mirror.handleSessionDelta(planUpdatePlanKeyEnv);
        localStore.ingestEnvelope(planUpdatePlanKeyEnv);
        await localStore.flush();

        final reloaded = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
        );
        addTearDown(reloaded.dispose);
        final restored = reloaded.loadAll().single;
        expect(
          restored.plan,
          equals(mirror.runtimeStateFor(kLocalPhoneNodeId, 'sess-plan').plan),
        );
      },
    );
  });
}
