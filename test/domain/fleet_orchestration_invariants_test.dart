import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/child_completion_portal_chip.dart';
import 'package:polyglot_mobile/ui/widgets/sky_fleet_drawer.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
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

void main() {
  group('Fleet background tasks, child completion protocol & anti-echo invariants', () {
    test('enforces soft-yield non-blocking foreground, cancel payload schema, strict child_completed validation & anti-echo bridge', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_fleet_');
      final harness = FakeLocalEngineHarness(supportDir: tmp);
      final audioBridge = FakeVoiceAudioBridge();
      addTearDown(() {
        audioBridge.dispose();
        harness.dispose();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(const PdaSettings(deviceId: 'phone-dual-001', deviceName: 'Phone Dual')),
        localAcpdService: harness.service,
        voiceSecretStore: MemoryPdaVoiceSecretStore(),
        voiceAudioBridge: audioBridge,
        autoReconnect: false,
        enableLocalAcpd: true,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);

      harness.emitSnapshot(
        sessionId: 'sess-fleet-1',
        seq: 1,
        status: 'idle',
        entries: <Map<String, Object?>>[wireToolCallEntry(id: 'tc-bg-1', title: 'Timer', status: 'in_progress')],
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
          ],
        },
      );
      await pumpEventQueue();

      expect(controller.resolveRunStatus(kLocalPhoneNodeId, 'sess-fleet-1').isActive, isFalse);

      harness.sent.clear();
      harness.customHandler = (env) {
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
      await controller.sendMessage(nodeId: kLocalPhoneNodeId, sessionId: 'sess-fleet-1', rawInput: 'Chat while timer runs');
      expect(harness.sent.firstWhere((e) => e.type == HubMessageType.promptSend).payload['forceInterrupt'], isNot(true));

      harness.sent.clear();
      await controller.cancelBackgroundTask(nodeId: kLocalPhoneNodeId, sessionId: 'sess-fleet-1', taskId: 'bg-task-1');
      expect(harness.sent.single.type, LocalHubMessageType.sessionBackgroundTaskCancel);
      expect(harness.sent.single.payload, const <String, Object?>{'nodeId': kLocalPhoneNodeId, 'sessionId': 'sess-fleet-1', 'taskId': 'bg-task-1'});

      expect(
        PdaChildCompletionNotice.tryFromJson(const <String, Object?>{'parentSessionId': 123, 'childSessionId': 'bad'}),
        isNull,
      );

      // Dual-node PdaRelayHostBridge blocks self-echo and remote bounce-back loops.
      final outbound = <HubEnvelope>[];
      final bridge = PdaRelayHostBridge(
        getLocalAcpd: () => harness.service,
        getMcpServer: () => controller.mcpServer,
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        isShareEnabled: () => true,
        getLocalNodeId: () => 'phone-dual-001',
        getLocalDeviceName: () => 'Phone Dual',
        getAppVersion: () => '0.1.0-test',
        isPhoneUseExposed: () => false,
        sendEnvelope: outbound.add,
        sendCorrelatedRpc: (_, {timeout = Duration.zero, required timeoutMessage}) async => const <String, Object?>{'ok': true},
        markRegisteredAsNode: () {},
        listLocalSkills: ({workspacePath}) async => const [],
        availableCommandsForLocal: ({agentId}) => const [],
        onStateChanged: () {},
      );
      addTearDown(bridge.dispose);

      // Local-origin forwards once with rewritten device nodeId; remote-origin never bounces back.
      bridge.handleLocalEngineEnvelope(
        HubEnvelope(
          type: LocalHubMessageType.orchestrationChildCompleted,
          nodeId: kLocalPhoneNodeId,
          payload: const <String, Object?>{
            'parentNodeId': kLocalPhoneNodeId,
            'parentSessionId': 'sess-fleet-1',
            'childSessionId': 'c1',
            'sourceNodeId': kLocalPhoneNodeId,
            'sourceSessionId': 'c1',
            'status': 'completed',
            'summary': 'done',
            'completedAt': '2026-12-26T08:05:00Z',
            'notifyParentOnComplete': true,
          },
        ),
      );
      expect(outbound, hasLength(1));
      expect(outbound.single.payload['sourceNodeId'], 'phone-dual-001');

      outbound.clear();
      bridge.handleLocalEngineEnvelope(
        HubEnvelope(
          type: LocalHubMessageType.orchestrationChildCompleted,
          nodeId: kLocalPhoneNodeId,
          payload: const <String, Object?>{
            'parentNodeId': 'phone-dual-001',
            'parentSessionId': 'sess-fleet-1',
            'childSessionId': 'c-remote',
            'sourceNodeId': 'node-desktop-1',
            'sourceSessionId': 'c-remote',
            'status': 'completed',
            'summary': 'remote',
            'completedAt': '2026-12-26T08:06:00Z',
            'notifyParentOnComplete': true,
          },
        ),
      );
      expect(outbound, isEmpty);

      // Inbound Hub self-echo rejected; genuinely remote notice forwarded.
      harness.sent.clear();
      expect(
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            type: LocalHubMessageType.orchestrationChildCompleted,
            nodeId: 'phone-dual-001',
            payload: const <String, Object?>{
              'parentNodeId': 'phone-dual-001',
              'parentSessionId': 'sess-fleet-1',
              'childSessionId': 'c1',
              'sourceNodeId': 'phone-dual-001',
              'sourceSessionId': 'c1',
              'status': 'completed',
              'summary': 'echo',
              'completedAt': '2026-12-26T08:05:00Z',
              'notifyParentOnComplete': true,
            },
          ),
        ),
        isFalse,
      );
      expect(harness.sent, isEmpty);
    });

    test('mirror store handles out-of-order child_completed, restarted tasks, clock skew & foreground error isolation', () {
      final store = PdaSessionMirrorStore(streamingCoalesceWindow: Duration.zero);
      addTearDown(store.dispose);
      const nodeId = 'node-desktop-1';
      const parentSid = 'sess-parent';
      const childSid = 'sess-child';

      store.handleSessionSnapshot(wireSnapshotEnvelope(nodeId: nodeId, sessionId: parentSid, seq: 1));
      final notice = HubEnvelope(
        type: LocalHubMessageType.orchestrationChildCompleted,
        nodeId: nodeId,
        payload: const <String, Object?>{
          'parentNodeId': nodeId,
          'parentSessionId': parentSid,
          'childSessionId': childSid,
          'sourceNodeId': nodeId,
          'sourceSessionId': childSid,
          'status': 'completed',
          'summary': 'Early completion',
          'completedAt': '2026-12-26T08:10:00Z',
          'notifyParentOnComplete': true,
        },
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

      store.handleSessionDelta(
        wireDeltaEnvelope(
          nodeId: nodeId,
          sessionId: parentSid,
          seq: 3,
          ops: <Map<String, Object?>>[
            const <String, Object?>{
              'op': 'background_tasks_replace',
              'tasks': <Map<String, Object?>>[
                <String, Object?>{'id': childSid, 'title': 'Restarted', 'kind': 'subagent', 'status': 'running'},
              ],
            },
            <String, Object?>{'op': 'entry_append', 'entry': wireToolCallEntry(id: 'tc-fg', title: 'FG', status: 'in_progress')},
            <String, Object?>{'op': 'entry_append', 'entry': wireToolCallEntry(id: childSid, title: 'BG', status: 'in_progress')},
            const <String, Object?>{'op': 'status_update', 'status': 'error', 'detail': 'API 500'},
          ],
        ),
      );
      expect(store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount, 1);
      expect(store.mirrorFor(nodeId, parentSid)!.entries.firstWhere((e) => e.id == 'tc-fg').status, 'failed');
      expect(store.mirrorFor(nodeId, parentSid)!.entries.firstWhere((e) => e.id == childSid).status, 'in_progress');
    });

    testWidgets('Fleet buoy pulses on zero-to-done race, settles to zero height, and omits dead self-session jump button', (tester) async {
      useNarrowPhoneViewport(tester);
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(const PdaSettings(uiMode: PdaSettings.uiModeStudio, spatialWorkspaceEnabled: false)),
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.init(autoConnect: false));

      controller.mirrorStore.handleSessionSnapshot(
        wireSnapshotEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-pulse',
          seq: 1,
          title: 'Pulse Session',
          extraPayload: const <String, Object?>{
            'backgroundTasks': <Map<String, Object?>>[
              <String, Object?>{'id': 'sess-pulse', 'toolCallId': 'tc-self', 'title': 'Self worker', 'kind': 'subagent', 'status': 'running'},
            ],
          },
        ),
      );

      await tester.pumpWidget(_wrapApp(ChatScreen(controller: controller, nodeId: kLocalPhoneNodeId, sessionId: 'sess-pulse')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey<String>('sky-fleet-buoy')));
      await tester.pumpAndSettle();
      expect(find.byType(SkyFleetDrawerOverlay), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sky-fleet-jump-sess-pulse')), findsNothing);

      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      await nav.maybePop();
      await tester.pumpAndSettle();

      controller.mirrorStore.handleSessionDelta(
        wireDeltaEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-pulse',
          seq: 2,
          ops: const <Map<String, Object?>>[
            <String, Object?>{'op': 'background_tasks_replace', 'tasks': <Map<String, Object?>>[]},
          ],
        ),
      );
      await tester.pump();
      expect(tester.getSize(find.byKey(const ValueKey<String>('chat-sky-fleet-buoy-slot'))).height, 0.0);

      controller.mirrorStore.handleChildCompleted(
        HubEnvelope(
          type: LocalHubMessageType.orchestrationChildCompleted,
          nodeId: kLocalPhoneNodeId,
          payload: const <String, Object?>{
            'parentNodeId': kLocalPhoneNodeId,
            'parentSessionId': 'sess-pulse',
            'childSessionId': 'sess-pulse',
            'sourceNodeId': kLocalPhoneNodeId,
            'sourceSessionId': 'sess-pulse',
            'status': 'completed',
            'summary': 'Finished cleanly',
            'completedAt': '2026-12-26T08:01:00Z',
            'notifyParentOnComplete': true,
          },
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('⚡ done'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(const ValueKey<String>('chat-sky-fleet-buoy-slot'))).height, 0.0);
      expect(find.byType(ChildCompletionPortalChip), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('child-completion-tap-sess-pulse')), findsNothing);
    });
  });
}
