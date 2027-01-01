import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_diagnostics_log.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/child_completion_portal_chip.dart';
import 'package:polyglot_mobile/ui/widgets/sky_fleet_drawer.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';
import 'domain_test_helpers.dart';

HubEnvelope _childCompletedEnvelope({
  required String nodeId,
  required String parentNodeId,
  required String parentSessionId,
  required String childSessionId,
  required String sourceNodeId,
  String? childTitle,
  String summary = 'done',
  String completedAt = '2026-12-26T08:05:00Z',
}) => HubEnvelope(
  type: LocalHubMessageType.orchestrationChildCompleted,
  nodeId: nodeId,
  payload: <String, Object?>{
    'parentNodeId': parentNodeId,
    'parentSessionId': parentSessionId,
    'childSessionId': childSessionId,
    'childTitle': ?childTitle,
    'sourceNodeId': sourceNodeId,
    'sourceSessionId': childSessionId,
    'status': 'completed',
    'summary': summary,
    'completedAt': completedAt,
    'notifyParentOnComplete': true,
  },
);

void main() {
  group('Fleet background tasks, child completion protocol & anti-echo invariants', () {
    test('enforces soft-yield foreground send, cancel schema, cancel error preservation & mid-flight cancel + send race', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_fleet_');
      final harness = FakeLocalEngineHarness(supportDir: tmp);
      final audioBridge = FakeVoiceAudioBridge();
      addTearDown(() async {
        audioBridge.dispose();
        harness.dispose();
        await harness.service.flushPersistedSessions();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(
          const PdaSettings(deviceId: 'phone-dual-001', deviceName: 'Phone Dual'),
        ),
        localAcpdService: harness.service,
        voiceSecretStore: MemoryPdaVoiceSecretStore(),
        voiceAudioBridge: audioBridge,
        autoReconnect: false,
        enableLocalAcpd: true,
      );
      addTearDown(() async {
        controller.dispose();
        await controller.knowledgeService.flush();
      });
      await controller.init(autoConnect: false);

      harness.emitSnapshot(
        sessionId: 'sess-fleet-1',
        seq: 1,
        status: 'idle',
        entries: <Map<String, Object?>>[
          wireToolCallEntry(id: 'tc-bg-1', title: 'Timer', status: 'in_progress'),
          wireToolCallEntry(id: 'tc-bg-2', title: 'Research Worker', status: 'in_progress'),
        ],
        extraPayload: const <String, Object?>{
          'activityState': 'idle',
          'backgroundTasks': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'bg-task-1',
              'toolCallId': 'tc-bg-1',
              'title': 'Timer',
              'kind': 'timer',
              'status': 'running',
              'startedAt': '2026-12-26T08:00:00Z',
            },
            <String, Object?>{
              'id': 'sess-child-worker',
              'toolCallId': 'tc-bg-2',
              'title': 'Research Worker',
              'kind': 'subagent',
              'status': 'running',
              'startedAt': '2026-12-26T08:00:05Z',
            },
          ],
        },
      );
      await pumpEventQueue();

      expect(controller.resolveRunStatus(kLocalPhoneNodeId, 'sess-fleet-1').isActive, isFalse);
      expect(controller.runtimeStateFor(kLocalPhoneNodeId, 'sess-fleet-1').runningBackgroundTaskCount, 2);

      // Fault 1: Failed cancel RPC throws HubRelayException and preserves runningBackgroundTaskCount.
      var failNextCancel = true;
      Completer<void>? cancelGate;
      final cancelArrived = Completer<void>();
      var nextSeq = 2;
      harness.customHandler = (env) {
        if (env.type == LocalHubMessageType.sessionBackgroundTaskCancel) {
          if (failNextCancel) {
            failNextCancel = false;
            harness.emit(<String, Object?>{
              'version': 1,
              'id': 'err_${env.id}',
              'type': HubMessageType.error,
              'timestamp': '2026-12-26T08:01:00Z',
              'nodeId': kLocalPhoneNodeId,
              'correlationId': env.correlationId ?? env.id,
              'payload': const <String, Object?>{'code': 'cancel_failed', 'message': 'Cancel rejected'},
            });
            return;
          }
          if (!cancelArrived.isCompleted) cancelArrived.complete();
          final gate = cancelGate;
          Future<void> finishCancel() async {
            if (gate != null) await gate.future;
            harness.emit(<String, Object?>{
              'version': 1,
              'id': 'delta_${env.id}',
              'type': HubMessageType.sessionDelta,
              'timestamp': '2026-12-26T08:01:02Z',
              'nodeId': kLocalPhoneNodeId,
              'payload': <String, Object?>{
                'sessionId': 'sess-fleet-1',
                'seq': nextSeq++,
                'ops': const <Map<String, Object?>>[
                  <String, Object?>{
                    'op': 'background_tasks_replace',
                    'tasks': <Map<String, Object?>>[
                      <String, Object?>{
                        'id': 'sess-child-worker',
                        'toolCallId': 'tc-bg-2',
                        'title': 'Research Worker',
                        'kind': 'subagent',
                        'status': 'running',
                        'startedAt': '2026-12-26T08:00:05Z',
                      },
                    ],
                  },
                ],
              },
            });
            harness.emit(<String, Object?>{
              'version': 1,
              'id': 'ack_${env.id}',
              'type': HubMessageType.ack,
              'timestamp': '2026-12-26T08:01:02Z',
              'nodeId': kLocalPhoneNodeId,
              'correlationId': env.correlationId ?? env.id,
              'payload': const <String, Object?>{'ok': true},
            });
          }
          unawaited(finishCancel());
          return;
        }
        harness.emit(<String, Object?>{
          'version': 1,
          'id': 'ack_${env.id}',
          'type': HubMessageType.ack,
          'timestamp': '2026-12-26T08:01:01Z',
          'nodeId': kLocalPhoneNodeId,
          'correlationId': env.correlationId ?? env.id,
          'payload': const <String, Object?>{'ok': true},
        });
      };

      harness.sent.clear();
      await expectLater(
        controller.cancelBackgroundTask(nodeId: kLocalPhoneNodeId, sessionId: 'sess-fleet-1', taskId: 'bg-task-1'),
        throwsA(isA<HubRelayException>()),
      );
      expect(harness.sent.single.type, LocalHubMessageType.sessionBackgroundTaskCancel);
      expect(
        harness.sent.single.payload,
        const <String, Object?>{'nodeId': kLocalPhoneNodeId, 'sessionId': 'sess-fleet-1', 'taskId': 'bg-task-1'},
      );
      expect(controller.runtimeStateFor(kLocalPhoneNodeId, 'sess-fleet-1').runningBackgroundTaskCount, 2);

      // Fault 2: Mid-flight cancel + concurrent foreground send omits forceInterrupt and preserves sibling task.
      cancelGate = Completer<void>();
      final cancelFuture = controller.cancelBackgroundTask(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-fleet-1',
        taskId: 'bg-task-1',
      );
      await cancelArrived.future;

      await controller.sendMessage(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'sess-fleet-1',
        rawInput: 'Concurrent foreground chat during cancel',
      );
      final sentPrompt = harness.sent.lastWhere((e) => e.type == HubMessageType.promptSend);
      expect(sentPrompt.payload['forceInterrupt'], isNot(true));

      cancelGate.complete();
      await cancelFuture;
      await pumpEventQueue();
      final rt = controller.runtimeStateFor(kLocalPhoneNodeId, 'sess-fleet-1');
      expect(rt.runningBackgroundTaskCount, 1);
      expect(rt.runningBackgroundTasks.single.id, 'sess-child-worker');
    });

    test('validates child_completed schema & enforces dual-node anti-echo bridge (rewrite, drop, reject echo, forward remote)', () async {
      expect(
        PdaChildCompletionNotice.tryFromJson(const <String, Object?>{'parentSessionId': 123, 'childSessionId': 'bad'}),
        isNull,
      );

      final tmp = Directory.systemTemp.createTempSync('domain_fleet_bridge_');
      final harness = FakeLocalEngineHarness(supportDir: tmp);
      addTearDown(() async {
        harness.dispose();
        await harness.service.flushPersistedSessions();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(
          const PdaSettings(deviceId: 'phone-dual-001', deviceName: 'Phone Dual'),
        ),
        localAcpdService: harness.service,
        autoReconnect: false,
        enableLocalAcpd: true,
      );
      addTearDown(() async {
        controller.dispose();
        await controller.knowledgeService.flush();
      });
      await controller.init(autoConnect: false);

      final outbound = <HubEnvelope>[];
      final bridge = createTestRelayBridge(
        localAcpd: harness.service,
        mcpRouter: controller.mcpServer.router,
        isConnected: true,
        isRegisteredAsNode: true,
        isShareEnabled: true,
        localNodeId: 'phone-dual-001',
        localDeviceName: 'Phone Dual',
        sendEnvelope: outbound.add,
      );
      addTearDown(bridge.dispose);

      // Local-origin forwards once with rewritten device nodeId; empty sourceNodeId
      // falls back to paired deviceId; remote-origin & unmatched aliases never bounce
      // back and emit an explicit warn diagnostic log.
      PdaDiagnosticsLog.instance.clear();
      bridge.handleLocalEngineEnvelope(
        _childCompletedEnvelope(
          nodeId: kLocalPhoneNodeId,
          parentNodeId: kLocalPhoneNodeId,
          parentSessionId: 'sess-fleet-1',
          childSessionId: 'c1',
          sourceNodeId: kLocalPhoneNodeId,
        ),
      );
      expect(outbound, hasLength(1));
      expect(outbound.single.payload['sourceNodeId'], 'phone-dual-001');
      expect(outbound.single.payload['parentNodeId'], 'phone-dual-001');

      outbound.clear();
      bridge.handleLocalEngineEnvelope(
        _childCompletedEnvelope(
          nodeId: kLocalPhoneNodeId,
          parentNodeId: 'node-desktop-1',
          parentSessionId: 'sess-fleet-1',
          childSessionId: 'c-empty-src',
          sourceNodeId: '',
        ),
      );
      expect(outbound, hasLength(1));
      expect(outbound.single.payload['sourceNodeId'], 'phone-dual-001');
      expect(outbound.single.payload['parentNodeId'], 'node-desktop-1');

      outbound.clear();
      bridge.handleLocalEngineEnvelope(
        _childCompletedEnvelope(
          nodeId: kLocalPhoneNodeId,
          parentNodeId: 'phone-dual-001',
          parentSessionId: 'sess-fleet-1',
          childSessionId: 'c-remote',
          sourceNodeId: 'node-desktop-1',
          summary: 'remote',
          completedAt: '2026-12-26T08:06:00Z',
        ),
      );
      expect(outbound, isEmpty);
      final echoWarn = PdaDiagnosticsLog.instance.entries.lastWhere(
        (e) =>
            e.level == PdaLogLevel.warn &&
            e.category == 'relay' &&
            e.message.contains('childSessionId=c-remote'),
      );
      expect(echoWarn.message, contains('sourceNodeId=node-desktop-1'));
      expect(echoWarn.message, contains('localNodeId=phone-dual-001'));
      expect(echoWarn.message, contains('localEngineNodeId=$kLocalPhoneNodeId'));
      expect(echoWarn.message, contains('parentNodeId=phone-dual-001'));

      // Unmatched legacy alias is rejected and logged rather than silently guessed.
      bridge.handleLocalEngineEnvelope(
        _childCompletedEnvelope(
          nodeId: kLocalPhoneNodeId,
          parentNodeId: 'node-desktop-1',
          parentSessionId: 'sess-fleet-1',
          childSessionId: 'c-legacy-alias',
          sourceNodeId: 'acpd-local',
          summary: 'legacy alias',
          completedAt: '2026-12-26T08:06:30Z',
        ),
      );
      expect(outbound, isEmpty);
      expect(
        PdaDiagnosticsLog.instance.entries.any(
          (e) =>
              e.level == PdaLogLevel.warn &&
              e.category == 'relay' &&
              e.message.contains('sourceNodeId=acpd-local') &&
              e.message.contains('childSessionId=c-legacy-alias'),
        ),
        isTrue,
      );

      // Inbound Hub self-echo is rejected; genuinely remote notice is forwarded to local engine.
      harness.sent.clear();
      expect(
        bridge.handleIncomingEnvelope(
          _childCompletedEnvelope(
            nodeId: 'phone-dual-001',
            parentNodeId: 'phone-dual-001',
            parentSessionId: 'sess-fleet-1',
            childSessionId: 'c1',
            sourceNodeId: 'phone-dual-001',
            summary: 'echo',
          ),
        ),
        isFalse,
      );
      expect(harness.sent, isEmpty);

      expect(
        bridge.handleIncomingEnvelope(
          _childCompletedEnvelope(
            nodeId: 'phone-dual-001',
            parentNodeId: 'phone-dual-001',
            parentSessionId: 'sess-fleet-1',
            childSessionId: 'c-remote-2',
            sourceNodeId: 'node-desktop-1',
            summary: 'remote result',
            completedAt: '2026-12-26T08:07:00Z',
          ),
        ),
        isTrue,
      );
      expect(harness.sent, hasLength(1));
      expect(harness.sent.single.type, HubMessageType.orchestrationChildCompleted);
      expect(harness.sent.single.payload['parentNodeId'], kLocalPhoneNodeId);
      expect(harness.sent.single.payload['childSessionId'], 'c-remote-2');
    });

    test('mirror store handles out-of-order child_completed, cross-node clock skew, restarted tasks & foreground error isolation', () {
      final store = PdaSessionMirrorStore(streamingCoalesceWindow: Duration.zero);
      addTearDown(store.dispose);
      const nodeId = 'node-desktop-1';
      const parentSid = 'sess-parent';
      const childSid = 'sess-child';

      store.handleSessionSnapshot(wireSnapshotEnvelope(nodeId: nodeId, sessionId: parentSid, seq: 1));
      final notice = _childCompletedEnvelope(
        nodeId: nodeId,
        parentNodeId: nodeId,
        parentSessionId: parentSid,
        childSessionId: childSid,
        sourceNodeId: nodeId,
        summary: 'Early completion',
        completedAt: '2026-12-26T08:10:00Z',
      );
      expect(store.handleChildCompleted(notice), isTrue);
      expect(store.handleChildCompleted(notice), isFalse);

      // Older startedAt stays settled; restarted task without startedAt runs; foreground error preserves detached tool_call.
      store.handleSessionDelta(
        wireDeltaEnvelope(
          nodeId: nodeId,
          sessionId: parentSid,
          seq: 2,
          ops: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'background_tasks_replace',
              'tasks': <Map<String, Object?>>[
                <String, Object?>{'id': childSid, 'title': 'Stale', 'kind': 'subagent', 'status': 'running', 'startedAt': '2026-12-26T08:05:00Z'},
              ],
            },
          ],
        ),
      );
      expect(store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount, 0);

      // Cross-node clock skew: live child_completed with completedAt < running task's startedAt must still settle it.
      store.handleSessionDelta(
        wireDeltaEnvelope(
          nodeId: nodeId,
          sessionId: parentSid,
          seq: 3,
          ops: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'background_tasks_replace',
              'tasks': <Map<String, Object?>>[
                <String, Object?>{'id': 'sess-skew', 'title': 'Skewed Worker', 'kind': 'subagent', 'status': 'running', 'startedAt': '2026-12-26T08:30:00Z'},
              ],
            },
          ],
        ),
      );
      expect(store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount, 1);
      expect(
        store.handleChildCompleted(
          _childCompletedEnvelope(
            nodeId: nodeId,
            parentNodeId: nodeId,
            parentSessionId: parentSid,
            childSessionId: 'sess-skew',
            sourceNodeId: 'node-skewed-peer',
            summary: 'Skewed peer finished',
            completedAt: '2026-12-26T08:25:00Z',
          ),
        ),
        isTrue,
      );
      expect(store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount, 0);

      // Restarted task without startedAt runs; foreground status error marks only foreground tool failed.
      store.handleSessionDelta(
        wireDeltaEnvelope(
          nodeId: nodeId,
          sessionId: parentSid,
          seq: 4,
          ops: <Map<String, Object?>>[
            const <String, Object?>{
              'op': 'background_tasks_replace',
              'tasks': <Map<String, Object?>>[
                <String, Object?>{'id': childSid, 'title': 'Restarted', 'kind': 'subagent', 'status': 'running'},
              ],
            },
            <String, Object?>{'op': 'entry_append', 'entry': wireToolCallEntry(id: 'tc-fg', title: 'FG', status: 'in_progress')},
            <String, Object?>{'op': 'entry_append', 'entry': wireToolCallEntry(id: childSid, title: 'BG', status: 'in_progress')},
            const <String, Object?>{
              'op': 'status_update',
              'status': 'error',
              'activityState': 'error',
              'detail': 'API 500',
            },
          ],
        ),
      );
      expect(store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount, 1);
      expect(store.mirrorFor(nodeId, parentSid)!.entries.firstWhere((e) => e.id == 'tc-fg').status, 'failed');
      expect(store.mirrorFor(nodeId, parentSid)!.entries.firstWhere((e) => e.id == childSid).status, 'in_progress');
    });

    for (final brightness in const <Brightness>[Brightness.dark, Brightness.light]) {
      testWidgets(
        '360x792 (${brightness.name}) Fleet drawer cancel, non-self chip navigation with focus preservation, and self-session buoy settlement',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final tmp = Directory.systemTemp.createTempSync('domain_fleet_ui_');
          late final FakeLocalEngineHarness harness;
          late final FakeVoiceAudioBridge audioBridge;
          late final PdaController controller;
          await tester.runAsync(() async {
            harness = FakeLocalEngineHarness(
              supportDir: tmp,
              initialNode: const HubNodeInfo(
                nodeId: kLocalPhoneNodeId,
                name: kLocalPhoneNodeName,
                kind: 'local',
                online: true,
                sessions: <HubRemoteSession>[
                  HubRemoteSession(id: 'sess-parent', nodeId: kLocalPhoneNodeId, title: 'Parent Session', agentId: 'agy', status: 'idle'),
                  HubRemoteSession(id: 'sess-child-1', nodeId: kLocalPhoneNodeId, title: 'Research Worker', agentId: 'agy', status: 'idle'),
                ],
              ),
            );
            audioBridge = FakeVoiceAudioBridge();
            controller = PdaController(
              settingsStore: MemoryPdaSettingsStore(
                const PdaSettings(uiMode: PdaSettings.uiModeStudio, spatialWorkspaceEnabled: false),
              ),
              localAcpdService: harness.service,
              voiceSecretStore: MemoryPdaVoiceSecretStore(),
              voiceAudioBridge: audioBridge,
              autoReconnect: false,
              enableLocalAcpd: true,
            );
            await controller.init(autoConnect: false);
          });
          addTearDown(() {
            controller.dispose();
            audioBridge.dispose();
            harness.dispose();
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          var seq = 2;
          harness.customHandler = (env) {
            if (env.type == LocalHubMessageType.sessionBackgroundTaskCancel &&
                env.payload['taskId'] == 'bg-timer-1') {
              harness.emit(<String, Object?>{
                'version': 1,
                'id': 'delta_${env.id}',
                'type': HubMessageType.sessionDelta,
                'timestamp': '2026-12-26T08:01:00Z',
                'nodeId': kLocalPhoneNodeId,
                'payload': <String, Object?>{
                  'sessionId': 'sess-parent',
                  'seq': seq++,
                  'ops': const <Map<String, Object?>>[
                    <String, Object?>{'op': 'tool_call_patch', 'toolCallId': 'tc-timer', 'status': 'completed'},
                    <String, Object?>{
                      'op': 'background_tasks_replace',
                      'tasks': <Map<String, Object?>>[
                        <String, Object?>{'id': 'sess-child-1', 'toolCallId': 'tc-child', 'title': 'Research Worker', 'kind': 'subagent', 'status': 'running'},
                      ],
                    },
                  ],
                },
              });
            }
            harness.emit(<String, Object?>{
              'version': 1,
              'id': 'ack_${env.id}',
              'type': HubMessageType.ack,
              'timestamp': '2026-12-26T08:01:00Z',
              'nodeId': kLocalPhoneNodeId,
              'correlationId': env.correlationId ?? env.id,
              'payload': const <String, Object?>{'ok': true},
            });
          };

          controller.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-parent',
              seq: 1,
              title: 'Parent Session',
              entries: <Map<String, Object?>>[
                wireToolCallEntry(id: 'tc-timer', title: 'Countdown Timer', status: 'in_progress', output: '4m 12s remaining'),
              ],
              extraPayload: const <String, Object?>{
                'backgroundTasks': <Map<String, Object?>>[
                  <String, Object?>{'id': 'bg-timer-1', 'toolCallId': 'tc-timer', 'title': 'Countdown Timer', 'kind': 'timer', 'status': 'running'},
                  <String, Object?>{'id': 'sess-child-1', 'toolCallId': 'tc-child', 'title': 'Research Worker', 'kind': 'subagent', 'status': 'running'},
                  <String, Object?>{'id': 'sess-parent', 'toolCallId': 'tc-self', 'title': 'Self Worker', 'kind': 'subagent', 'status': 'running'},
                ],
              },
            ),
          );

          await tester.pumpWidget(
            wrapDomainTestApp(
              ChatScreen(controller: controller, nodeId: kLocalPhoneNodeId, sessionId: 'sess-parent'),
              brightness: brightness,
            ),
          );
          await tester.pump(const Duration(milliseconds: 350));

          // Open Fleet Drawer: self-session omits jump button; canceling timer keeps sibling task.
          await tester.tap(find.byKey(const ValueKey<String>('sky-fleet-buoy')));
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.byType(SkyFleetDrawerOverlay), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('sky-fleet-jump-sess-parent')), findsNothing);

          await tester.tap(find.byKey(const ValueKey<String>('sky-fleet-cancel-bg-timer-1')));
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.byKey(const ValueKey<String>('sky-fleet-task-bg-timer-1')), findsNothing);
          expect(find.byKey(const ValueKey<String>('sky-fleet-task-sess-child-1')), findsOneWidget);

          // Back pops Fleet Drawer first without leaving ChatScreen.
          final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
          await nav.maybePop();
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.byType(SkyFleetDrawerOverlay), findsNothing);
          expect(find.byType(ChatScreen), findsOneWidget);

          // Focus composer & type draft; child_completed MUST NOT steal focus or clear draft.
          final textField = find.byType(TextField).first;
          await tester.tap(textField);
          await tester.pump();
          await tester.enterText(textField, 'still drafting reply');
          await tester.pump();
          expect(tester.widget<TextField>(textField).focusNode?.hasFocus, isTrue);

          controller.mirrorStore.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-parent',
              seq: seq++,
              ops: const <Map<String, Object?>>[
                <String, Object?>{'op': 'background_tasks_replace', 'tasks': <Map<String, Object?>>[]},
              ],
            ),
          );
          controller.mirrorStore.handleChildCompleted(
            _childCompletedEnvelope(
              nodeId: kLocalPhoneNodeId,
              parentNodeId: kLocalPhoneNodeId,
              parentSessionId: 'sess-parent',
              childSessionId: 'sess-child-1',
              childTitle: 'Research Worker',
              sourceNodeId: kLocalPhoneNodeId,
              summary: 'Research done',
              completedAt: '2026-12-26T08:02:00Z',
            ),
          );
          await tester.pumpAndSettle();

          final afterField = tester.widget<TextField>(textField);
          expect(afterField.focusNode?.hasFocus, isTrue);
          expect(afterField.controller?.text, 'still drafting reply');
          expect(tester.getSize(find.byKey(const ValueKey<String>('chat-sky-fleet-buoy-slot'))).height, 0.0);
          expect(find.byType(ChildCompletionPortalChip), findsOneWidget);

          // Tapping non-self completion chip navigates to child session cleanly with zero overflow.
          await tester.tap(find.byKey(const ValueKey<String>('child-completion-tap-sess-child-1')));
          await tester.pumpAndSettle();
          expect(tester.widget<ChatScreen>(find.byType(ChatScreen).last).sessionId, 'sess-child-1');
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
