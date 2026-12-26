import 'dart:async';
import 'dart:convert';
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

import 'support/fake_audio_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

/// Canonical loopback Hub speaking `/v1/nodes` + `/v1/ws` for TD-002b contract,
/// fault-injection, and full One-Pass lifecycle backbone verification.
final class _FleetLoopbackHub {
  static const String nodeId = 'node-desktop-1';
  static const String parentSessionId = 'sess-parent-1';
  static const String childSessionId = 'sess-child-1';

  late final HttpServer server;
  WebSocket? _activeWs;
  final List<HubEnvelope> received = <HubEnvelope>[];
  bool failNextCancel = false;
  Completer<void>? holdNextCancel;

  int _seq = 1;
  final List<Map<String, Object?>> _tasks = <Map<String, Object?>>[
    <String, Object?>{
      'id': 'bg-task-timer-1',
      'toolCallId': 'tc-bg-timer-1',
      'title': 'Nightly benchmark timer with long diagnostic label',
      'kind': 'timer',
      'status': 'running',
      'startedAt': '2026-12-26T08:00:00Z',
      'detail': 'Waiting for 5m check-in',
    },
    <String, Object?>{
      'id': childSessionId,
      'toolCallId': 'tc-subagent-1',
      'title': 'Research Worker',
      'kind': 'subagent',
      'status': 'running',
      'startedAt': '2026-12-26T08:01:00Z',
      'detail': 'Analyzing schema golden fixtures',
    },
  ];

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() => server.close(force: true);

  void pushChildCompleted({
    String? parentNodeId = nodeId,
    String parentSid = parentSessionId,
    String childSid = childSessionId,
    String sourceNodeId = nodeId,
    String sourceSid = childSessionId,
    String status = 'completed',
    String summary = 'Schema audit passed with zero drift',
    String completedAt = '2026-12-26T08:05:00Z',
    bool notifyParentOnComplete = true,
  }) {
    final ws = _activeWs;
    if (ws == null) return;
    _send(
      ws,
      HubEnvelope(
        type: LocalHubMessageType.orchestrationChildCompleted,
        nodeId: sourceNodeId,
        payload: <String, Object?>{
          'parentNodeId': ?parentNodeId,
          'parentSessionId': parentSid,
          'childSessionId': childSid,
          'sourceNodeId': sourceNodeId,
          'sourceSessionId': sourceSid,
          'status': status,
          'summary': summary,
          'completedAt': completedAt,
          'notifyParentOnComplete': notifyParentOnComplete,
        },
      ),
    );
  }

  Future<void> _handle(HttpRequest req) async {
    if (req.uri.path == '/v1/nodes') {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': nodeId,
                'name': 'Desktop Rig',
                'kind': 'desktop',
                'platform': 'linux',
                'arch': 'x86_64',
                'online': true,
                'agents': const <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'demo-acp',
                    'name': 'Demo ACP',
                    'installed': true,
                    'authStatus': 'signed_in',
                  },
                ],
                'sessions': const <Map<String, Object?>>[
                  <String, Object?>{
                    'id': parentSessionId,
                    'nodeId': nodeId,
                    'title': 'Coordinator Thread',
                    'agentId': 'demo-acp',
                    'status': 'idle',
                    'workspacePath': '/workspace/example',
                  },
                  <String, Object?>{
                    'id': childSessionId,
                    'nodeId': nodeId,
                    'title': 'Research Worker',
                    'agentId': 'demo-acp',
                    'status': 'running',
                    'workspacePath': '/workspace/example',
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
      _activeWs = ws;
      ws.listen((raw) {
        if (raw is! String) return;
        final env = HubEnvelope.fromJson(
          (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>(),
        );
        received.add(env);
        unawaited(_onEnvelope(ws, env));
      });
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _send(WebSocket ws, HubEnvelope env) => ws.add(jsonEncode(env.toJson()));

  Future<void> _onEnvelope(WebSocket ws, HubEnvelope env) async {
    final sid = (env.payload['sessionId'] as String?) ?? parentSessionId;
    switch (env.type) {
      case HubMessageType.sessionSubscribe:
        if (sid == childSessionId) {
          _send(
            ws,
            wireSnapshotEnvelope(
              nodeId: nodeId,
              sessionId: childSessionId,
              seq: 1,
              title: 'Research Worker',
              entries: <Map<String, Object?>>[
                wireAssistantEntry(
                  id: 'child-msg-1',
                  text: 'Verified canonical protocol fields in child session.',
                  timestamp: '2026-12-26T08:02:00Z',
                ),
              ],
            ),
          );
          return;
        }
        _send(
          ws,
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: parentSessionId,
            seq: _seq,
            status: 'idle',
            title: 'Coordinator Thread',
            entries: <Map<String, Object?>>[
              wireUserEntry(
                id: 'u-1',
                text: 'Start background benchmark and research worker.',
                timestamp: '2026-12-26T08:00:00Z',
              ),
              wireToolCallEntry(
                id: 'tc-bg-timer-1',
                title: 'Nightly benchmark timer',
                status: 'in_progress',
                kind: 'execute',
                output: 'Timer armed: 4m 12s remaining',
                timestamp: '2026-12-26T08:00:10Z',
              ),
              wireAssistantEntry(
                id: 'a-1',
                text: 'Both detached tasks are running; keep chatting anytime.',
                timestamp: '2026-12-26T08:00:20Z',
              ),
            ],
            extraPayload: <String, Object?>{
              'activityState': 'idle',
              'backgroundTasks': List<Map<String, Object?>>.from(_tasks),
            },
          ),
        );
      case LocalHubMessageType.sessionBackgroundTaskCancel:
        final gate = holdNextCancel;
        if (gate != null) {
          holdNextCancel = null;
          await gate.future;
        }
        final corr = env.correlationId ?? env.id;
        if (failNextCancel) {
          failNextCancel = false;
          _send(
            ws,
            HubEnvelope(
              type: HubMessageType.error,
              nodeId: nodeId,
              correlationId: corr,
              payload: const <String, Object?>{
                'code': 'node_disconnected',
                'message': 'Peer node offline during cancel.',
              },
            ),
          );
          return;
        }
        final taskId = (env.payload['taskId'] as String?) ?? '';
        for (var i = 0; i < _tasks.length; i++) {
          if (_tasks[i]['id'] == taskId) {
            _tasks[i] = <String, Object?>{..._tasks[i], 'status': 'stopped'};
          }
        }
        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: nodeId,
            correlationId: corr,
            payload: <String, Object?>{
              'ok': true,
              'detail': 'background_task_cancelled',
              'sessionId': sid,
              'taskId': taskId,
            },
          ),
        );
        _seq++;
        _send(
          ws,
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: _seq,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'background_tasks_replace',
                'tasks': List<Map<String, Object?>>.from(_tasks),
              },
            ],
          ),
        );
      case HubMessageType.promptSend:
        _seq++;
        final promptText = (env.payload['prompt'] as String?) ?? '';
        _send(
          ws,
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: _seq,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireUserEntry(
                  id: 'u-live-$_seq',
                  text: promptText,
                  timestamp: '2026-12-26T08:03:00Z',
                ),
              },
              const <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          ),
        );
      default:
        break;
    }
  }
}

Future<PdaController> _buildRemoteController(_FleetLoopbackHub hub) async {
  final settingsStore = MemoryPdaSettingsStore(
    PdaSettings(
      serverUrl: hub.baseUrl,
      token: 'pgt_example0001',
      deviceId: 'phone-example0001',
      deviceName: 'Test Phone',
      uiMode: PdaSettings.uiModeStudio,
      spatialWorkspaceEnabled: false,
    ),
  );
  final controller = PdaController(
    settingsStore: settingsStore,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    voiceAudioBridge: FakeVoiceAudioBridge(),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: true);
  final connectedDeadline = DateTime.now().add(const Duration(seconds: 5));
  while (!controller.isConnected && DateTime.now().isBefore(connectedDeadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return controller;
}

Widget _wrapChat(
  PdaController controller, {
  required String nodeId,
  required String sessionId,
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MediaQuery(
      data: MediaQueryData(
        size: kNarrowPhoneViewport,
        disableAnimations: disableAnimations,
      ),
      child: MaterialApp(
        theme: buildPolyglotTheme(
          brightness: brightness,
          accentId: 'supernova',
        ),
        home: ChatScreen(
          controller: controller,
          nodeId: nodeId,
          sessionId: sessionId,
        ),
      ),
    ),
  );
}

void main() {
  group('Pillar 1 — Contract SoT (hub-protocol-v1.schema.json)', () {
    test(
      'canonical ChildCompletedEvent, SessionBackgroundTaskCancelRequest, and soft-yield non-blocking foreground symmetry',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('td002b_local_');
        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        final audioBridge = FakeVoiceAudioBridge();
        addTearDown(() {
          audioBridge.dispose();
          harness.dispose();
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              deviceId: 'phone-dual-001',
              deviceName: 'Phone Dual',
            ),
          ),
          localAcpdService: harness.service,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          voiceAudioBridge: audioBridge,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        // Snapshot with open detached tool_call + running backgroundTask + idle header.
        harness.emitSnapshot(
          sessionId: 'sess-golden-1',
          seq: 1,
          status: 'idle',
          entries: <Map<String, Object?>>[
            wireToolCallEntry(
              id: 'tc-bg-1',
              title: 'Long timer',
              status: 'in_progress',
            ),
          ],
          extraPayload: const <String, Object?>{
            'activityState': 'idle',
            'backgroundTasks': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'bg-task-timer-1',
                'toolCallId': 'tc-bg-1',
                'title': 'Long timer',
                'kind': 'timer',
                'status': 'running',
                'startedAt': '2026-12-26T08:00:00Z',
              },
            ],
          },
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Foreground stays 100% chat-ready despite open detached tool_call.
        final status = controller.resolveRunStatus(
          kLocalPhoneNodeId,
          'sess-golden-1',
        );
        expect(status.phase, PdaRunPhase.idle);
        expect(status.isActive, isFalse);

        // Sending next foreground prompt MUST NOT set forceInterrupt or cancel tasks.
        harness.sent.clear();
        harness.customHandler = (env) {
          harness.emit(<String, Object?>{
            'version': 1,
            'id': 'ack_${env.id}',
            'type': HubMessageType.ack,
            'timestamp': DateTime.now().toUtc().toIso8601String(),
            'nodeId': kLocalPhoneNodeId,
            'correlationId': env.correlationId ?? env.id,
            'payload': const <String, Object?>{'ok': true},
          });
        };
        await controller.sendMessage(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-golden-1',
          rawInput: 'Next turn while timer runs',
        );
        final promptEnv = harness.sent.firstWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(promptEnv.payload['forceInterrupt'], isNot(true));
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'sess-golden-1')
              .runningBackgroundTaskCount,
          1,
        );

        // Canonical `session.background_task.cancel` payload matches golden schema.
        harness.sent.clear();
        await controller.cancelBackgroundTask(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-golden-1',
          taskId: 'bg-task-timer-1',
        );
        final cancelEnv = harness.sent.single;
        expect(cancelEnv.type, LocalHubMessageType.sessionBackgroundTaskCancel);
        expect(cancelEnv.payload.keys.toSet(), <String>{
          'nodeId',
          'sessionId',
          'taskId',
        });
        expect(cancelEnv.payload, <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': 'sess-golden-1',
          'taskId': 'bg-task-timer-1',
        });
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'sess-golden-1')
              .runningBackgroundTaskCount,
          0,
        );

        // Strict schema validation rejects partial/invalid & non-string payloads (R6).
        expect(
          PdaChildCompletionNotice.tryFromJson(const <String, Object?>{
            'parentSessionId': 'sess-golden-1',
            'childSessionId': 'sess-child-bad',
            'status': 'completed',
          }),
          isNull,
        );
        expect(
          PdaChildCompletionNotice.tryFromJson(const <String, Object?>{
            'parentNodeId': 42,
            'parentSessionId': 123,
            'childSessionId': 'sess-child-bad',
            'sourceNodeId': kLocalPhoneNodeId,
            'sourceSessionId': 'sess-child-bad',
            'status': 'completed',
            'summary': 'bad types',
            'completedAt': '2026-12-26T08:05:00Z',
            'notifyParentOnComplete': true,
          }),
          isNull,
        );

        // Valid canonical golden `orchestration.child_completed` updates parent mirror.
        harness.emit(<String, Object?>{
          'version': 1,
          'id': 'cc_1',
          'type': LocalHubMessageType.orchestrationChildCompleted,
          'timestamp': '2026-12-26T08:05:00Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': const <String, Object?>{
            'parentNodeId': 'phone-dual-001',
            'parentSessionId': 'sess-golden-1',
            'childSessionId': 'sess-child-1',
            'sourceNodeId': kLocalPhoneNodeId,
            'sourceSessionId': 'sess-child-1',
            'status': 'completed',
            'summary': 'Finished indexing workspace',
            'completedAt': '2026-12-26T08:05:00Z',
            'notifyParentOnComplete': true,
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        // Hub echo carrying registered deviceId alias (`phone-dual-001`) MUST dedup (R1).
        expect(
          controller.mirrorStore.handleChildCompleted(
            HubEnvelope(
              type: LocalHubMessageType.orchestrationChildCompleted,
              nodeId: 'phone-dual-001',
              payload: <String, Object?>{
                'parentNodeId': 'phone-dual-001',
                'parentSessionId': 'sess-golden-1',
                'childSessionId': 'sess-child-1',
                'sourceNodeId': 'phone-dual-001',
                'sourceSessionId': 'sess-child-1',
                'status': 'completed',
                'summary': 'Finished indexing workspace',
                'completedAt': '2026-12-26T08:05:00Z',
                'notifyParentOnComplete': true,
              },
            ),
            localDeviceNodeId: 'phone-dual-001',
            localNodeId: kLocalPhoneNodeId,
          ),
          isFalse,
        );
        final rt = controller.runtimeStateFor(
          kLocalPhoneNodeId,
          'sess-golden-1',
        );
        expect(rt.childCompletions, hasLength(1));
        expect(rt.childCompletionPulseEpoch, 1);
        expect(rt.childCompletions.single.childSessionId, 'sess-child-1');

        // Dual-node PdaRelayHostBridge prevents self-echo & remote bounce-back loops (R1).
        final outboundToHub = <HubEnvelope>[];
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
          sendEnvelope: outboundToHub.add,
          sendCorrelatedRpc: (env, {timeout = Duration.zero, required timeoutMessage}) async =>
              const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({workspacePath}) async => const [],
          availableCommandsForLocal: ({agentId}) => const [],
          onStateChanged: () {},
        );
        addTearDown(bridge.dispose);

        // Local-origin completion forwards once with rewritten registered nodeId.
        bridge.handleLocalEngineEnvelope(
          HubEnvelope(
            type: LocalHubMessageType.orchestrationChildCompleted,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'parentNodeId': kLocalPhoneNodeId,
              'parentSessionId': 'sess-golden-1',
              'childSessionId': 'sess-child-1',
              'sourceNodeId': kLocalPhoneNodeId,
              'sourceSessionId': 'sess-child-1',
              'status': 'completed',
              'summary': 'Local child done',
              'completedAt': '2026-12-26T08:05:00Z',
              'notifyParentOnComplete': true,
            },
          ),
        );
        expect(outboundToHub, hasLength(1));
        expect(outboundToHub.single.payload['sourceNodeId'], 'phone-dual-001');
        expect(outboundToHub.single.payload['parentNodeId'], 'phone-dual-001');

        // Remote-origin completion re-emitted by local engine MUST NOT bounce back to Hub.
        outboundToHub.clear();
        bridge.handleLocalEngineEnvelope(
          HubEnvelope(
            type: LocalHubMessageType.orchestrationChildCompleted,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'parentNodeId': 'phone-dual-001',
              'parentSessionId': 'sess-golden-1',
              'childSessionId': 'sess-remote-child',
              'sourceNodeId': 'node-desktop-1',
              'sourceSessionId': 'sess-remote-child',
              'status': 'completed',
              'summary': 'Remote child done',
              'completedAt': '2026-12-26T08:06:00Z',
              'notifyParentOnComplete': true,
            },
          ),
        );
        expect(outboundToHub, isEmpty);

        // Inbound Hub self-echo MUST return false & NOT forward into local acpd-ffi.
        harness.sent.clear();
        expect(
          bridge.handleIncomingEnvelope(
            HubEnvelope(
              type: LocalHubMessageType.orchestrationChildCompleted,
              nodeId: 'phone-dual-001',
              payload: <String, Object?>{
                'parentNodeId': 'phone-dual-001',
                'parentSessionId': 'sess-golden-1',
                'childSessionId': 'sess-child-1',
                'sourceNodeId': 'phone-dual-001',
                'sourceSessionId': 'sess-child-1',
                'status': 'completed',
                'summary': 'Self echo',
                'completedAt': '2026-12-26T08:05:00Z',
                'notifyParentOnComplete': true,
              },
            ),
          ),
          isFalse,
        );
        expect(harness.sent, isEmpty);

        // Inbound genuinely remote child completion targeting this phone DOES forward.
        expect(
          bridge.handleIncomingEnvelope(
            HubEnvelope(
              type: LocalHubMessageType.orchestrationChildCompleted,
              nodeId: 'node-desktop-1',
              payload: <String, Object?>{
                'parentNodeId': 'phone-dual-001',
                'parentSessionId': 'sess-golden-1',
                'childSessionId': 'sess-remote-child',
                'sourceNodeId': 'node-desktop-1',
                'sourceSessionId': 'sess-remote-child',
                'status': 'completed',
                'summary': 'Remote child done',
                'completedAt': '2026-12-26T08:06:00Z',
                'notifyParentOnComplete': true,
              },
            ),
          ),
          isTrue,
        );
        expect(
          harness.sent.any(
            (e) => e.type == LocalHubMessageType.orchestrationChildCompleted,
          ),
          isTrue,
        );
      },
    );
  });

  group('Pillar 2 — Finite Async Fault Matrix', () {
    test(
      'out-of-order child_completed before background_tasks_replace, restarted task preservation, and idempotent duplicate dedup',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        const nodeId = 'node-desktop-1';
        const parentSid = 'sess-parent-fault';
        const childSid = 'sess-child-ooo';

        store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: parentSid,
            seq: 1,
          ),
        );

        final completionEnv = HubEnvelope(
          type: LocalHubMessageType.orchestrationChildCompleted,
          nodeId: nodeId,
          payload: const <String, Object?>{
            'parentNodeId': nodeId,
            'parentSessionId': parentSid,
            'childSessionId': childSid,
            'sourceNodeId': nodeId,
            'sourceSessionId': childSid,
            'status': 'completed',
            'summary': 'Early completion notice',
            'completedAt': '2026-12-26T08:10:00Z',
            'notifyParentOnComplete': true,
          },
        );

        // 1. Out-of-order completion arrives BEFORE background_tasks_replace.
        expect(store.handleChildCompleted(completionEnv), isTrue);
        // 2. Duplicate delivery is strictly idempotent.
        expect(store.handleChildCompleted(completionEnv), isFalse);
        expect(
          store.runtimeStateFor(nodeId, parentSid).childCompletionPulseEpoch,
          1,
        );
        expect(
          store.runtimeStateFor(nodeId, parentSid).childCompletions,
          hasLength(1),
        );

        // 3. Stale background_tasks_replace (older startedAt & null startedAt) stays settled.
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: parentSid,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'background_tasks_replace',
                'tasks': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': childSid,
                    'title': 'Stale worker',
                    'kind': 'subagent',
                    'status': 'running',
                    'startedAt': '2026-12-26T08:05:00Z',
                  },
                ],
              },
            ],
          ),
        );
        expect(
          store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount,
          0,
        );

        // 4. Genuinely restarted task (`startedAt > completedAt` OR `startedAt == null`) stays running (R4).
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: parentSid,
            seq: 3,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'background_tasks_replace',
                'tasks': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': childSid,
                    'title': 'Restarted worker without timestamp',
                    'kind': 'subagent',
                    'status': 'running',
                  },
                ],
              },
            ],
          ),
        );
        expect(
          store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount,
          1,
        );

        // 5. Foreground `status_update(error)` preserves running detached background `tool_call` (R7).
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: parentSid,
            seq: 4,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireToolCallEntry(
                  id: 'tc-fg-1',
                  title: 'Foreground tool',
                  status: 'in_progress',
                ),
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireToolCallEntry(
                  id: childSid,
                  title: 'Detached worker',
                  status: 'in_progress',
                ),
              },
              const <String, Object?>{
                'op': 'status_update',
                'status': 'error',
                'detail': 'Foreground API 500',
              },
            ],
          ),
        );
        final mirrorAfterErr = store.mirrorFor(nodeId, parentSid)!;
        expect(
          mirrorAfterErr.entries.firstWhere((e) => e.id == 'tc-fg-1').status,
          'failed',
        );
        expect(
          mirrorAfterErr.entries.firstWhere((e) => e.id == childSid).status,
          'in_progress',
        );

        // 6. Live `child_completed` settles running task even under cross-node clock skew (R4).
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: parentSid,
            seq: 5,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'background_tasks_replace',
                'tasks': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': childSid,
                    'title': 'Skewed clock worker',
                    'kind': 'subagent',
                    'status': 'running',
                    'startedAt': '2026-12-26T08:30:00Z',
                  },
                ],
              },
            ],
          ),
        );
        expect(
          store.handleChildCompleted(
            HubEnvelope(
              type: LocalHubMessageType.orchestrationChildCompleted,
              nodeId: nodeId,
              payload: <String, Object?>{
                'parentNodeId': nodeId,
                'parentSessionId': parentSid,
                'childSessionId': childSid,
                'sourceNodeId': nodeId,
                'sourceSessionId': childSid,
                'status': 'completed',
                'summary': 'Skewed remote clock completion',
                'completedAt': '2026-12-26T08:25:00Z',
                'notifyParentOnComplete': true,
              },
            ),
          ),
          isTrue,
        );
        expect(
          store.runtimeStateFor(nodeId, parentSid).runningBackgroundTaskCount,
          0,
        );
      },
    );

    test(
      'remote cancel error keeps task running; mid-flight cancel + foreground send race preserves sibling task',
      () async {
        await HttpOverrides.runZoned(
          () async {
            final hub = _FleetLoopbackHub();
            await hub.start();
            addTearDown(hub.close);

            final controller = await _buildRemoteController(hub);
            addTearDown(controller.dispose);

            controller.subscribeSession(
              _FleetLoopbackHub.nodeId,
              _FleetLoopbackHub.parentSessionId,
            );
            final deadline = DateTime.now().add(const Duration(seconds: 3));
            while (controller
                    .runtimeStateFor(
                      _FleetLoopbackHub.nodeId,
                      _FleetLoopbackHub.parentSessionId,
                    )
                    .runningBackgroundTaskCount !=
                2 &&
                DateTime.now().isBefore(deadline)) {
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            expect(
              controller
                  .runtimeStateFor(
                    _FleetLoopbackHub.nodeId,
                    _FleetLoopbackHub.parentSessionId,
                  )
                  .runningBackgroundTaskCount,
              2,
            );

            // Fault 1: Remote cancel error leaves task running (never falsely cleared).
            hub.failNextCancel = true;
            await expectLater(
              controller.cancelBackgroundTask(
                nodeId: _FleetLoopbackHub.nodeId,
                sessionId: _FleetLoopbackHub.parentSessionId,
                taskId: 'bg-task-timer-1',
              ),
              throwsA(isA<HubRelayException>()),
            );
            expect(
              controller
                  .runtimeStateFor(
                    _FleetLoopbackHub.nodeId,
                    _FleetLoopbackHub.parentSessionId,
                  )
                  .runningBackgroundTaskCount,
              2,
            );

            // Fault 2: Mid-flight cancel + foreground send race.
            final cancelGate = Completer<void>();
            hub.holdNextCancel = cancelGate;
            final cancelFuture = controller.cancelBackgroundTask(
              nodeId: _FleetLoopbackHub.nodeId,
              sessionId: _FleetLoopbackHub.parentSessionId,
              taskId: 'bg-task-timer-1',
            );
            await Future<void>.delayed(const Duration(milliseconds: 30));

            await controller.sendMessage(
              nodeId: _FleetLoopbackHub.nodeId,
              sessionId: _FleetLoopbackHub.parentSessionId,
              rawInput: 'Concurrent foreground chat during cancel',
            );
            await Future<void>.delayed(const Duration(milliseconds: 30));
            final sentPrompt = hub.received.lastWhere(
              (e) => e.type == HubMessageType.promptSend,
            );
            expect(sentPrompt.payload['forceInterrupt'], isNot(true));

            cancelGate.complete();
            await cancelFuture;
            final rt = controller.runtimeStateFor(
              _FleetLoopbackHub.nodeId,
              _FleetLoopbackHub.parentSessionId,
            );
            expect(rt.runningBackgroundTaskCount, 1);
            expect(
              rt.runningBackgroundTasks.single.id,
              _FleetLoopbackHub.childSessionId,
            );
          },
          createHttpClient: (_) => _DirectHttpOverrides().createHttpClient(null),
        );
      },
    );
  });

  group('Pillar 3 — One-Pass Canonical Backbone & 360x792 Gate', () {
    testWidgets(
      'One-Pass lifecycle: non-blocking foreground -> buoy -> Altitude-2 drawer peek/cancel/Back -> child_completed focus-safe chip tap',
      (tester) async {
        useNarrowPhoneViewport(tester);
        await tester.runAsync(() async {
          await HttpOverrides.runZoned(
            () async {
              final hub = _FleetLoopbackHub();
              await hub.start();
              addTearDown(hub.close);

              final controller = await _buildRemoteController(hub);
              addTearDown(controller.dispose);
              controller.subscribeSession(
                _FleetLoopbackHub.nodeId,
                _FleetLoopbackHub.parentSessionId,
              );
              final waitDeadline = DateTime.now().add(
                const Duration(seconds: 3),
              );
              while (controller
                      .runtimeStateFor(
                        _FleetLoopbackHub.nodeId,
                        _FleetLoopbackHub.parentSessionId,
                      )
                      .runningBackgroundTaskCount !=
                  2 &&
                  DateTime.now().isBefore(waitDeadline)) {
                await Future<void>.delayed(const Duration(milliseconds: 20));
              }

              await tester.pumpWidget(
                _wrapChat(
                  controller,
                  nodeId: _FleetLoopbackHub.nodeId,
                  sessionId: _FleetLoopbackHub.parentSessionId,
                  brightness: Brightness.dark,
                ),
              );
              // Active detached `tool_call` row pulses its own StatusDot until
              // cancelled; advance frames deterministically here, then verify
              // full `pumpAndSettle()` (zero idle tickers) after cancel/settle.
              await tester.pump(const Duration(milliseconds: 200));

              // 1. Buoy shows `⚡ 2 running` and composer is chat-ready.
              expect(
                find.byKey(const ValueKey<String>('sky-fleet-buoy')),
                findsOneWidget,
              );
              expect(find.text('⚡ 2 running'), findsOneWidget);

              // 2. Foreground chat sends non-blocking without cancelling tasks.
              expect(
                find.byKey(const ValueKey<String>('solo-composer-stop-pebble')),
                findsNothing,
              );
              final textFieldFinder = find.byType(TextField).first;
              await tester.tap(textFieldFinder);
              await tester.pump();
              await tester.enterText(textFieldFinder, 'Foreground check');
              await tester.pump(const Duration(milliseconds: 250));
              await tester.tap(
                find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
              );
              await Future<void>.delayed(const Duration(milliseconds: 50));
              await tester.pump(const Duration(milliseconds: 200));
              expect(
                hub.received.any((e) => e.type == HubMessageType.promptSend),
                isTrue,
              );
              expect(find.text('⚡ 2 running'), findsOneWidget);

              // 3. Tap buoy -> Altitude-2 Fleet Drawer opens and canvas recedes.
              await tester.tap(
                find.byKey(const ValueKey<String>('sky-fleet-buoy')),
              );
              await tester.pump(const Duration(milliseconds: 450));
              expect(
                find.byKey(const ValueKey<String>('sky-fleet-drawer-surface')),
                findsOneWidget,
              );

              // 4. Peek inline tool output inside Fleet Drawer.
              await tester.tap(
                find.byKey(
                  const ValueKey<String>('sky-fleet-peek-bg-task-timer-1'),
                ),
              );
              await tester.pump(const Duration(milliseconds: 200));
              expect(
                find.byKey(
                  const ValueKey<String>(
                    'sky-fleet-peek-panel-bg-task-timer-1',
                  ),
                ),
                findsOneWidget,
              );
              expect(find.textContaining('4m 12s remaining'), findsOneWidget);

              // 5. Per-task small-control Cancel stops only timer task.
              await tester.tap(
                find.byKey(
                  const ValueKey<String>('sky-fleet-cancel-bg-task-timer-1'),
                ),
              );
              await Future<void>.delayed(const Duration(milliseconds: 60));
              await tester.pumpAndSettle();
              expect(
                find.byKey(
                  const ValueKey<String>('sky-fleet-task-bg-task-timer-1'),
                ),
                findsNothing,
              );
              expect(
                find.byKey(
                  const ValueKey<String>(
                    'sky-fleet-task-${_FleetLoopbackHub.childSessionId}',
                  ),
                ),
                findsOneWidget,
              );

              // 6. Android Back pops Altitude-2 Fleet Drawer FIRST (ChatScreen stays).
              final navState = tester.state<NavigatorState>(
                find.byType(Navigator).first,
              );
              await navState.maybePop();
              await tester.pumpAndSettle();
              expect(
                find.byKey(const ValueKey<String>('sky-fleet-drawer-surface')),
                findsNothing,
              );
              expect(find.byType(ChatScreen), findsOneWidget);
              expect(find.text('⚡ 1 running'), findsOneWidget);

              // 7. Type draft in composer, then receive `orchestration.child_completed`:
              //    NEVER steal focus, NEVER clear draft, NEVER auto-navigate.
              await tester.tap(textFieldFinder);
              await tester.pump();
              await tester.enterText(textFieldFinder, 'still drafting reply');
              await tester.pump();
              final draftFieldBefore = tester.widget<TextField>(
                textFieldFinder,
              );
              expect(draftFieldBefore.focusNode?.hasFocus, isTrue);

              hub.pushChildCompleted();
              await Future<void>.delayed(const Duration(milliseconds: 40));
              // Pump one-shot pulse to completion (verifies zero idle tickers!).
              await tester.pumpAndSettle();

              final draftFieldAfter = tester.widget<TextField>(textFieldFinder);
              expect(draftFieldAfter.focusNode?.hasFocus, isTrue);
              expect(draftFieldAfter.controller?.text, 'still drafting reply');
              expect(
                find.byKey(const ValueKey<String>('sky-fleet-buoy')),
                findsNothing,
              );
              // S2: Settled buoy leaves zero ghost height above idle composer.
              expect(
                tester
                    .getSize(
                      find.byKey(
                        const ValueKey<String>('chat-sky-fleet-buoy-slot'),
                      ),
                    )
                    .height,
                0.0,
              );

              // 8. 1-line completion portal chip renders with title + node cue & navigates on tap.
              final chipFinder = find.byKey(
                const ValueKey<String>(
                  'child-completion-chip-${_FleetLoopbackHub.childSessionId}',
                ),
              );
              expect(chipFinder, findsOneWidget);
              expect(find.text('Research Worker'), findsOneWidget);
              expect(find.text('Desktop Rig'), findsOneWidget);

              await tester.tap(
                find.byKey(
                  const ValueKey<String>(
                    'child-completion-tap-${_FleetLoopbackHub.childSessionId}',
                  ),
                ),
              );
              await Future<void>.delayed(const Duration(milliseconds: 50));
              await tester.pumpAndSettle();
              final topChat = tester.widget<ChatScreen>(
                find.byType(ChatScreen).last,
              );
              expect(topChat.sessionId, _FleetLoopbackHub.childSessionId);
              expect(tester.takeException(), isNull);
            },
            createHttpClient: (_) =>
                _DirectHttpOverrides().createHttpClient(null),
          );
        });
      },
    );

    for (final brightness in <Brightness>[Brightness.light, Brightness.dark]) {
      testWidgets(
        '360x792 ${brightness.name} gate: zero overflow & zero idle tickers across buoy, open drawer, and completion chip',
        (tester) async {
          useNarrowPhoneViewport(tester);
          final tmpDir = Directory.systemTemp.createTempSync(
            'td002b_viewport_${brightness.name}_',
          );
          final harness = FakeLocalEngineHarness(supportDir: tmpDir);
          final audioBridge = FakeVoiceAudioBridge();
          addTearDown(() {
            audioBridge.dispose();
            harness.dispose();
            if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
          });

          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              const PdaSettings(
                uiMode: PdaSettings.uiModeStudio,
                spatialWorkspaceEnabled: false,
              ),
            ),
            localAcpdService: harness.service,
            voiceSecretStore: MemoryPdaVoiceSecretStore(),
            voiceAudioBridge: audioBridge,
            autoReconnect: false,
            enableLocalAcpd: true,
          );
          addTearDown(controller.dispose);
          await tester.runAsync<void>(() => controller.init(autoConnect: false));

          controller.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-gate-1',
              seq: 1,
              title: 'Viewport Gate Session',
              entries: <Map<String, Object?>>[
                wireAssistantEntry(
                  id: 'm-1',
                  text: 'Running detached workers.',
                  timestamp: '2026-12-26T08:00:00Z',
                ),
              ],
              extraPayload: const <String, Object?>{
                'backgroundTasks': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'bg-long-1',
                    'title':
                        'Extremely long detached task title to verify zero horizontal overflow on 360px screens',
                    'kind': 'daemon',
                    'status': 'running',
                    'startedAt': '2026-12-26T08:00:00Z',
                    'detail': 'Streaming telemetry output smoothly',
                  },
                  <String, Object?>{
                    'id': 'sess-gate-1',
                    'toolCallId': 'tc-self-sub-1',
                    'title': 'Self-session subagent',
                    'kind': 'subagent',
                    'status': 'running',
                    'startedAt': '2026-12-26T08:00:05Z',
                    'detail': 'Inline loop without separate child session',
                  },
                ],
              },
            ),
          );
          controller.mirrorStore.handleChildCompleted(
            HubEnvelope(
              type: LocalHubMessageType.orchestrationChildCompleted,
              nodeId: kLocalPhoneNodeId,
              payload: const <String, Object?>{
                'parentNodeId': kLocalPhoneNodeId,
                'parentSessionId': 'sess-gate-1',
                'childSessionId': 'sess-gate-1',
                'sourceNodeId': kLocalPhoneNodeId,
                'sourceSessionId': 'sess-gate-1',
                'status': 'completed',
                'summary': 'Internal subagent loop finished quietly',
                'completedAt': '2026-12-26T08:01:00Z',
                'notifyParentOnComplete': false,
              },
            ),
          );

          await tester.pumpWidget(
            _wrapChat(
              controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-gate-1',
              brightness: brightness,
              disableAnimations: false,
            ),
          );
          await tester.pumpAndSettle();

          // Internal self-loop chip renders without dead portal tap arrow.
          expect(find.byType(ChildCompletionPortalChip), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('child-completion-tap-sess-gate-1')),
            findsNothing,
          );

          // Open Fleet Drawer + expand Peek on 360x792 viewport.
          await tester.tap(find.byKey(const ValueKey<String>('sky-fleet-buoy')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('sky-fleet-peek-bg-long-1')),
          );
          await tester.pumpAndSettle();

          expect(find.byType(SkyFleetDrawerOverlay), findsOneWidget);
          // R3/S1: Self-session subagent must NOT synthesize dead Open jump button from toolCallId.
          expect(
            find.byKey(const ValueKey<String>('sky-fleet-jump-sess-gate-1')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'R2/S2: background_tasks_replace -> 0 before child_completed still pulses buoy and settles to Size.zero',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final tmpDir = Directory.systemTemp.createTempSync('td002b_buoy_pulse_');
        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        final audioBridge = FakeVoiceAudioBridge();
        addTearDown(() {
          audioBridge.dispose();
          harness.dispose();
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              uiMode: PdaSettings.uiModeStudio,
              spatialWorkspaceEnabled: false,
            ),
          ),
          localAcpdService: harness.service,
          voiceSecretStore: MemoryPdaVoiceSecretStore(),
          voiceAudioBridge: audioBridge,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(controller.dispose);
        await tester.runAsync<void>(() => controller.init(autoConnect: false));

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-pulse-1',
            seq: 1,
            title: 'Pulse Race Session',
            extraPayload: const <String, Object?>{
              'backgroundTasks': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'child-race-1',
                  'title': 'Race Worker',
                  'kind': 'subagent',
                  'status': 'running',
                  'startedAt': '2026-12-26T08:00:00Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapChat(
            controller,
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-pulse-1',
            disableAnimations: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('⚡ 1 running'), findsOneWidget);

        // Delta clears running tasks to 0 one frame BEFORE child_completed arrives.
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-pulse-1',
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'background_tasks_replace',
                'tasks': <Map<String, Object?>>[],
              },
            ],
          ),
        );
        await tester.pump();
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey<String>('chat-sky-fleet-buoy-slot')),
              )
              .height,
          0.0,
        );

        // Now child_completed arrives (pulseEpoch 0 -> 1): buoy MUST still pulse (`⚡ done`).
        controller.mirrorStore.handleChildCompleted(
          HubEnvelope(
            type: LocalHubMessageType.orchestrationChildCompleted,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'parentNodeId': kLocalPhoneNodeId,
              'parentSessionId': 'sess-pulse-1',
              'childSessionId': 'child-race-1',
              'sourceNodeId': kLocalPhoneNodeId,
              'sourceSessionId': 'child-race-1',
              'status': 'completed',
              'summary': 'Finished just after replace',
              'completedAt': '2026-12-26T08:01:00Z',
              'notifyParentOnComplete': true,
            },
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('⚡ done'), findsOneWidget);

        // After one-shot pulse completes, buoy vanishes with zero ghost height.
        await tester.pumpAndSettle();
        expect(find.text('⚡ done'), findsNothing);
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey<String>('chat-sky-fleet-buoy-slot')),
              )
              .height,
          0.0,
        );
      },
    );
  });
}
