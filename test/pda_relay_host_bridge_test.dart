import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/fake_phone_use_backend.dart';

final class _DirectRelayHttpOverrides extends HttpOverrides {}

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
  group('PdaRelayHostBridge', () {
    test(
      'registers phone as mobile dual Node and handles forbidden_role cleanly',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'pda_relay_node_reg_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: (_) {},
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'agy',
                name: 'Antigravity',
                installed: true,
                authStatus: 'signed_in',
              ),
            ],
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'local-1',
                nodeId: kLocalPhoneNodeId,
                title: 'On-Device Session',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tmpDir.path, 'runtime'),
            workspacesDir: p.join(tmpDir.path, 'workspaces'),
            execProbeState: LocalExecProbeState.passed,
            execProbeDetail: 'OK',
          ),
        );
        addTearDown(() async {
          localAcpd.dispose();
          await localAcpd.flushPersistedSessions();
        });

        final hubOutbound = <HubEnvelope>[];
        var registered = false;
        var rejectRole = false;

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        await controller.init(autoConnect: false);
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
        });

        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => localAcpd,
          getMcpRouter: () => controller.mcpServer.router,
          getPhoneUseMcpExtension: () =>
              controller.phoneUseMcpExtensionForTesting,
          isConnected: () => true,
          isRegisteredAsNode: () => registered,
          isShareEnabled: () => true,
          getLocalNodeId: () => 'dev_phone_01',
          getLocalDeviceName: () => 'Pixel Lab',
          getAppVersion: () => '0.1.0',
          isPhoneUseExposed: () => true,
          sendEnvelope: hubOutbound.add,
          sendCorrelatedRpc: (env, {timeout = const Duration(seconds: 12), required timeoutMessage}) async {
            hubOutbound.add(env);
            if (rejectRole) {
              throw const HubRelayException(
                'client-only devices cannot register as a node',
                code: 'forbidden_role',
              );
            }
            return const <String, Object?>{'ok': true, 'detail': 'registered'};
          },
          markRegisteredAsNode: () => registered = true,
          listLocalSkills: ({String? workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({String? agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
        );
        addTearDown(bridge.dispose);

        // 1. Successful dual registration.
        final ok = await bridge.registerWithHub();
        expect(ok, isTrue);
        expect(registered, isTrue);
        expect(bridge.roleUpgradeRequired, isFalse);

        final regEnv = hubOutbound.first;
        expect(regEnv.type, HubMessageType.nodeRegister);
        expect(regEnv.nodeId, 'dev_phone_01');
        expect(regEnv.payload['kind'], 'mobile');
        expect(regEnv.payload['name'], 'Pixel Lab');
        expect(
          (regEnv.payload['capabilities']! as Map<String, Object?>)['supportsPhoneUse'],
          isTrue,
        );
        final regSessions = regEnv.payload['sessions']! as List<Object?>;
        expect(regSessions.length, 1);
        expect((regSessions.first! as Map<String, Object?>)['nodeId'], 'dev_phone_01');

        // 2. Client-only token rejection surfaces roleUpgradeRequired cleanly.
        registered = false;
        rejectRole = true;
        final denied = await bridge.registerWithHub();
        expect(denied, isFalse);
        expect(bridge.roleUpgradeRequired, isTrue);
        expect(bridge.registrationError, contains('client-only'));
      },
    );

    test(
      'relays session.create, prompt.send, session.delta, workspace files, and node.mcp.call (including pu_* gate)',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'pda_relay_node_c2c_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final wsDir = Directory(p.join(tmpDir.path, 'workspaces'))
          ..createSync(recursive: true);

        final localSent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: (env) {
            localSent.add(env);
            if (env.type == HubMessageType.sessionCreate) {
              events.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': <String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{
                    'id': 'phone-sess-7',
                    'nodeId': kLocalPhoneNodeId,
                    'title': 'Remote Driven',
                    'agentId': 'agy',
                    'status': 'idle',
                    'workspacePath': wsDir.path,
                  },
                },
              });
            } else if (env.type == HubMessageType.promptSend) {
              events.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.correlationId ?? env.id,
                'payload': <String, Object?>{'ok': true},
              });
              events.add(<String, Object?>{
                'version': 1,
                'id': 'delta_1',
                'type': HubMessageType.sessionDelta,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'payload': <String, Object?>{
                  'sessionId': 'phone-sess-7',
                  'seq': 2,
                  'ops': <Object?>[
                    <String, Object?>{
                      'op': 'status_update',
                      'status': 'running',
                    },
                  ],
                },
              });
            }
          },
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(id: 'agy', name: 'Antigravity', installed: true),
            ],
          ),
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tmpDir.path, 'runtime'),
            workspacesDir: wsDir.path,
            execProbeState: LocalExecProbeState.passed,
            execProbeDetail: 'OK',
          ),
        );

        final phoneUse = PhoneUseService(backend: FakePhoneUseBackend());
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          phoneUseService: phoneUse,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        await controller.init(autoConnect: false);
        addTearDown(() async {
          controller.dispose();
          await controller.knowledgeService.flush();
          phoneUse.dispose();
          localAcpd.dispose();
          await localAcpd.flushPersistedSessions();
        });

        final hubOutbound = <HubEnvelope>[];
        final hubStream = StreamController<HubEnvelope>.broadcast();
        addTearDown(hubStream.close);

        Future<HubEnvelope> waitForHub(
          bool Function(HubEnvelope env) test,
        ) async {
          for (final existing in hubOutbound) {
            if (test(existing)) return existing;
          }
          return hubStream.stream.firstWhere(test);
        }

        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => localAcpd,
          getMcpRouter: () => controller.mcpServer.router,
          getPhoneUseMcpExtension: () =>
              controller.phoneUseMcpExtensionForTesting,
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          isShareEnabled: () => true,
          getLocalNodeId: () => 'dev_phone_01',
          getLocalDeviceName: () => 'Pixel Lab',
          getAppVersion: () => '0.1.0',
          isPhoneUseExposed: () => phoneUse.isEnabled,
          sendEnvelope: (env) {
            hubOutbound.add(env);
            if (!hubStream.isClosed) hubStream.add(env);
          },
          sendCorrelatedRpc: (env, {timeout = const Duration(seconds: 12), required timeoutMessage}) async =>
              const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({String? workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({String? agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
        );
        addTearDown(bridge.dispose);

        final sub = localAcpd.envelopeStream.listen(
          bridge.handleLocalEngineEnvelope,
        );
        addTearDown(sub.cancel);

        // 1. Remote session.create
        final createAckFuture = waitForHub(
          (e) =>
              e.type == HubMessageType.ack && e.correlationId == 'corr-create',
        );
        expect(
          bridge.handleIncomingEnvelope(
            HubEnvelope(
              id: 'req-create',
              type: HubMessageType.sessionCreate,
              nodeId: 'dev_phone_01',
              correlationId: 'corr-create',
              payload: <String, Object?>{
                'nodeId': 'dev_phone_01',
                'agentId': 'agy',
                'title': 'Remote Driven',
                'bypassPermissions': true,
              },
            ),
          ),
          isTrue,
        );
        final createAck = await createAckFuture;
        expect(createAck.payload['detail'], 'session_created');
        expect(
          (createAck.payload['session']! as Map<String, Object?>)['nodeId'],
          'dev_phone_01',
        );

        // 2. Remote prompt.send injects mcpServers and relays session.delta back with hub nodeId.
        final deltaFuture = waitForHub(
          (e) => e.type == HubMessageType.sessionDelta,
        );
        expect(
          bridge.handleIncomingEnvelope(
            HubEnvelope(
              id: 'req-prompt',
              type: HubMessageType.promptSend,
              nodeId: 'dev_phone_01',
              correlationId: 'corr-prompt',
              payload: <String, Object?>{
                'sessionId': 'phone-sess-7',
                'prompt': 'Check status',
              },
            ),
          ),
          isTrue,
        );
        final relayedDelta = await deltaFuture;

        final forwardedPrompt = localSent.firstWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(forwardedPrompt.payload['mcpServers'], isNotEmpty);
        expect(relayedDelta.nodeId, 'dev_phone_01');
        expect(relayedDelta.payload['sessionId'], 'phone-sess-7');
        expect(relayedDelta.payload['ops'], isA<List<Object?>>());

        // 3. node.file.write & node.file.read inside workspace + path traversal block.
        final writeAckFuture = waitForHub(
          (e) =>
              e.type == HubMessageType.ack && e.correlationId == 'corr-write',
        );
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-write',
            type: HubMessageType.nodeFileWrite,
            correlationId: 'corr-write',
            payload: <String, Object?>{
              'path': 'notes.txt',
              'text': 'hello phone',
            },
          ),
        );
        await writeAckFuture;

        final readAckFuture = waitForHub(
          (e) => e.type == HubMessageType.ack && e.correlationId == 'corr-read',
        );
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-read',
            type: HubMessageType.nodeFileRead,
            correlationId: 'corr-read',
            payload: <String, Object?>{'path': 'notes.txt'},
          ),
        );
        final readAck = await readAckFuture;
        expect(
          (readAck.payload['file']! as Map<String, Object?>)['text'],
          'hello phone',
        );

        final escapeErrFuture = waitForHub(
          (e) =>
              e.type == HubMessageType.error &&
              e.correlationId == 'corr-escape',
        );
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-escape',
            type: HubMessageType.nodeFileRead,
            correlationId: 'corr-escape',
            payload: <String, Object?>{'path': '../outside.txt'},
          ),
        );
        final escapeErr = await escapeErrFuture;
        expect(escapeErr.payload['code'], 'forbidden_path');

        // 4. node.mcp.call: pu_status blocked while Phone Use is disabled, allowed once enabled.
        final puOffFuture = waitForHub(
          (e) =>
              e.type == HubMessageType.ack && e.correlationId == 'corr-pu-off',
        );
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-pu-off',
            type: HubMessageType.nodeMcpCall,
            correlationId: 'corr-pu-off',
            payload: const <String, Object?>{
              'toolName': 'pu_status',
              'args': <String, Object?>{},
            },
          ),
        );
        final puOffAck = await puOffFuture;
        expect(puOffAck.payload['ok'], isFalse);
        expect(puOffAck.payload['statusCode'], HttpStatus.forbidden);

        await controller.setPhoneUseEnabled(true);
        final puOnFuture = waitForHub(
          (e) =>
              e.type == HubMessageType.ack && e.correlationId == 'corr-pu-on',
        );
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-pu-on',
            type: HubMessageType.nodeMcpCall,
            correlationId: 'corr-pu-on',
            payload: const <String, Object?>{
              'toolName': 'pu_status',
              'args': <String, Object?>{},
            },
          ),
        );
        final puOnAck = await puOnFuture;
        expect(puOnAck.payload['ok'], isTrue);
        expect(puOnAck.payload['statusCode'], HttpStatus.ok);

        // 5. Inbound session.create with initialPrompt + reasoningEffort dispatches atomically.
        localSent.clear();
        final atomicAckFuture = waitForHub(
          (e) =>
              e.type == HubMessageType.ack &&
              e.correlationId == 'corr-create-atomic',
        );
        expect(
          bridge.handleIncomingEnvelope(
            HubEnvelope(
              id: 'req-create-atomic',
              type: HubMessageType.sessionCreate,
              nodeId: 'dev_phone_01',
              correlationId: 'corr-create-atomic',
              payload: const <String, Object?>{
                'nodeId': 'dev_phone_01',
                'agentId': 'agy',
                'title': 'Atomic Mobile Host',
                'initialPrompt': 'Inspect phone logs',
                'reasoningEffort': 'high',
              },
            ),
          ),
          isTrue,
        );
        final atomicAck = await atomicAckFuture;
        expect(atomicAck.payload['ok'], isTrue);
        expect(atomicAck.payload['sessionId'], 'phone-sess-7');
        expect(atomicAck.payload['dispatched'], isTrue);
        final createLocalEnv = localSent.firstWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(createLocalEnv.payload['thoughtLevel'], 'high');
        final promptLocalEnv = localSent.firstWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(promptLocalEnv.payload['sessionId'], 'phone-sess-7');
        expect(promptLocalEnv.payload['prompt'], 'Inspect phone logs');
      },
    );

    test(
      'remote prompt send never leaks Context Radar into prompt text and createRemoteSessionWithResult handles modern 1-RTT and legacy fallback',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          const remoteNodeId = 'node-desktop-1';
          final received = <HubEnvelope>[];
          final receivedStream = StreamController<HubEnvelope>.broadcast();
          addTearDown(receivedStream.close);
          var serverReturnsDispatched = true;
          var createCounter = 0;

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final sockets = <WebSocket>[];
          addTearDown(() async {
            for (final s in sockets) {
              await s.close();
            }
            await server.close(force: true);
          });
          server.listen((req) async {
            if (req.uri.path == '/v1/nodes') {
              req.response
                ..statusCode = HttpStatus.ok
                ..headers.contentType = ContentType.json
                ..write(
                  jsonEncode(<String, Object?>{
                    'nodes': <Map<String, Object?>>[
                      <String, Object?>{
                        'nodeId': remoteNodeId,
                        'name': 'Desktop',
                        'kind': 'desktop',
                        'platform': 'windows',
                        'online': true,
                        'sessions': <Map<String, Object?>>[
                          <String, Object?>{
                            'id': 'desk-s1',
                            'nodeId': remoteNodeId,
                            'title': 'Remote Chat',
                            'agentId': 'agy',
                            'status': 'idle',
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
              sockets.add(ws);
              ws.listen((raw) {
                if (raw is! String) return;
                final env = HubEnvelope.fromJson(
                  (jsonDecode(raw) as Map<Object?, Object?>)
                      .cast<String, Object?>(),
                );
                received.add(env);
                if (!receivedStream.isClosed) receivedStream.add(env);
                if (env.type == HubMessageType.sessionCreate) {
                  createCounter++;
                  final createdId = 'desk-created-$createCounter';
                  ws.add(
                    jsonEncode(
                      HubEnvelope(
                        type: HubMessageType.ack,
                        nodeId: remoteNodeId,
                        correlationId: env.id,
                        payload: <String, Object?>{
                          'ok': true,
                          if (serverReturnsDispatched) 'dispatched': true,
                          'session': <String, Object?>{
                            'id': createdId,
                            'nodeId': remoteNodeId,
                            'title':
                                (env.payload['title'] as String?) ?? 'New',
                            'agentId':
                                (env.payload['agentId'] as String?) ?? 'agy',
                            'status': 'idle',
                          },
                        },
                      ).toJson(),
                    ),
                  );
                } else if (env.type == HubMessageType.sessionConfigSet) {
                  ws.add(
                    jsonEncode(
                      HubEnvelope(
                        type: HubMessageType.ack,
                        nodeId: remoteNodeId,
                        correlationId: env.id,
                        payload: const <String, Object?>{'ok': true},
                      ).toJson(),
                    ),
                  );
                }
              });
              return;
            }
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
          });

          Future<HubEnvelope> waitForEnvelope(
            bool Function(HubEnvelope e) predicate,
          ) {
            for (final existing in received) {
              if (predicate(existing)) return Future<HubEnvelope>.value(existing);
            }
            return receivedStream.stream.firstWhere(predicate);
          }

          final knowledgeService = MobileKnowledgeService(
            store: MobileKnowledgeStore(clock: () => 1700007000000),
            clock: () => 1700007000000,
          );
          addTearDown(knowledgeService.dispose);
          await knowledgeService.upsertFolder(
            folderId: 'fld-personal',
            name: 'Personal Mesh',
            scope: FolderScope.personalMesh,
            radarEligible: true,
            anchorTags: const <String>['astronomy'],
          );
          await knowledgeService.fileSession(
            sessionId: 'local-astro',
            sourceNodeId: kLocalPhoneNodeId,
            folderId: 'fld-personal',
            tags: const <String>['astronomy'],
            digestSummary: 'M31 guiding calibration notes',
          );

          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              PdaSettings(
                serverUrl: 'http://127.0.0.1:${server.port}',
                token: 'tok-test',
                deviceId: 'dev_phone_01',
                deviceName: 'Pixel Lab',
              ),
            ),
            knowledgeService: knowledgeService,
            autoReconnect: false,
            enableLocalAcpd: false,
          );
          addTearDown(controller.dispose);
          await controller.init(autoConnect: false);
          await controller.connect();
          expect(controller.isConnected, isTrue);

          // 1. Remote sendMessage never prepends <polyglot_context_radar> into prompt text.
          final remotePromptFuture = waitForEnvelope(
            (e) =>
                e.type == HubMessageType.promptSend &&
                e.payload['sessionId'] == 'desk-s1',
          );
          await controller.sendMessage(
            nodeId: remoteNodeId,
            sessionId: 'desk-s1',
            rawInput: 'Check build status',
          );
          final remotePromptEnv = await remotePromptFuture;
          expect(remotePromptEnv.payload['prompt'], 'Check build status');
          expect(
            (remotePromptEnv.payload['prompt']! as String)
                .contains('<polyglot_context_radar>'),
            isFalse,
          );

          // 2. Modern Desktop returns dispatched=true on session.create -> zero extra prompt.send!
          received.clear();
          serverReturnsDispatched = true;
          final modernSession = await controller.createRemoteSession(
            nodeId: remoteNodeId,
            title: 'Modern Atomic',
            initialPrompt: 'Run integration tests',
            reasoningEffort: 'high',
          );
          expect(modernSession.id, 'desk-created-1');
          final modernCreateEnv = received.firstWhere(
            (e) => e.type == HubMessageType.sessionCreate,
          );
          expect(modernCreateEnv.payload['initialPrompt'], 'Run integration tests');
          expect(modernCreateEnv.payload['reasoningEffort'], 'high');
          expect(
            received.where((e) => e.type == HubMessageType.promptSend),
            isEmpty,
          );

          // 3. Older Desktop omits dispatched -> controller safely falls back to prompt.send!
          received.clear();
          serverReturnsDispatched = false;
          final fallbackPromptFuture = waitForEnvelope(
            (e) =>
                e.type == HubMessageType.promptSend &&
                e.payload['sessionId'] == 'desk-created-2',
          );
          final legacySession = await controller.createRemoteSession(
            nodeId: remoteNodeId,
            title: 'Legacy Desktop',
            initialPrompt: 'Fallback prompt',
            reasoningEffort: 'medium',
          );
          expect(legacySession.id, 'desk-created-2');
          final fallbackPromptEnv = await fallbackPromptFuture;
          expect(fallbackPromptEnv.payload['prompt'], 'Fallback prompt');
          expect(
            (fallbackPromptEnv.payload['prompt']! as String)
                .contains('<polyglot_context_radar>'),
            isFalse,
          );
        }, _DirectRelayHttpOverrides());
      },
    );

    test(
      'PLG-44 wakeup gate: inbound child_completed parks racing sync dispatches, hands over on timeout, and filters stale turns by (mainlineEpoch, turnIndex)',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'pda_relay_plg44_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localSent = <HubEnvelope>[];
        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: (env) {
            localSent.add(env);
            if (env.type == LocalHubMessageType.sessionHydrate) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-${env.id}',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': const <String, Object?>{'ok': true},
                });
              });
            }
          },
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'phone-parent-1',
                nodeId: kLocalPhoneNodeId,
                title: 'Phone Parent',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tmpDir.path, 'runtime'),
            workspacesDir: p.join(tmpDir.path, 'workspaces'),
            execProbeState: LocalExecProbeState.passed,
            execProbeDetail: 'OK',
          ),
        );
        addTearDown(localAcpd.dispose);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              deviceId: 'dev_phone_paired',
              deviceName: 'Pixel Lab',
              shareAsRelayNode: true,
            ),
          ),
          localAcpdService: localAcpd,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);
        localAcpd.sessionStore.recordCreatedSession(
          const HubRemoteSession(
            id: 'phone-parent-1',
            nodeId: kLocalPhoneNodeId,
            title: 'Phone Parent',
            agentId: 'agy',
            status: 'idle',
          ),
        );
        await localAcpd.ensureSessionHydrated('phone-parent-1');

        final wakeupGate = CrossSessionWakeupGate();
        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => localAcpd,
          getMcpRouter: () => controller.mcpServerForTesting.router,
          getPhoneUseMcpExtension: () =>
              controller.phoneUseMcpExtensionForTesting,
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          isShareEnabled: () => true,
          getLocalNodeId: () => 'dev_phone_paired',
          getLocalDeviceName: () => 'Pixel Lab',
          getAppVersion: () => '1.0.0',
          isPhoneUseExposed: () => false,
          sendEnvelope: (_) {},
          sendCorrelatedRpc: (env, {timeout = const Duration(seconds: 5), required timeoutMessage}) async =>
              const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
          wakeupGate: wakeupGate,
        );
        addTearDown(bridge.dispose);

        HubEnvelope childCompletedEnv({
          required String dispatchId,
          required int turnIndex,
          int mainlineEpoch = 0,
        }) => HubEnvelope(
          type: HubMessageType.orchestrationChildCompleted,
          nodeId: 'dev_desktop_01',
          payload: <String, Object?>{
            'parentNodeId': 'dev_phone_paired',
            'parentSessionId': 'phone-parent-1',
            'childSessionId': 'desk-child-1',
            'sourceNodeId': 'dev_desktop_01',
            'sourceSessionId': 'desk-child-1',
            'status': 'completed',
            'summary': 'Turn $turnIndex done',
            'completedAt': '2027-01-01T00:00:00Z',
            'notifyParentOnComplete': true,
            'dispatchId': dispatchId,
            'childTurnIndex': turnIndex,
            'childMainlineEpoch': mainlineEpoch,
          },
        );

        // 1. Racing child_completed during waitForTurn=true is parked (forwarded
        //    with notifyParentOnComplete: false to settle backgroundTasks only).
        wakeupGate.registerDispatch(
          dispatchId: 'disp_sync_race',
          parentSessionId: 'phone-parent-1',
          childNodeId: 'dev_desktop_01',
          childSessionId: 'desk-child-1',
          waitForTurn: true,
        );
        localSent.clear();
        expect(
          bridge.handleIncomingEnvelope(
            childCompletedEnv(dispatchId: 'disp_sync_race', turnIndex: 1),
          ),
          isTrue,
        );
        expect(localSent, hasLength(1));
        expect(localSent.single.payload['notifyParentOnComplete'], isFalse);

        // Timeout handover releases parked event ONCE via deliverParkedChildCompleted.
        final parked = wakeupGate.completeSyncDispatch(
          dispatchId: 'disp_sync_race',
          completed: false,
          childNodeId: 'dev_desktop_01',
          childSessionId: 'desk-child-1',
        );
        expect(parked, isNotNull);
        localSent.clear();
        bridge.deliverParkedChildCompleted(parked!);
        expect(localSent, hasLength(1));
        expect(localSent.single.payload['notifyParentOnComplete'], isTrue);

        // 2. Observed watermark suppresses stale Turn 2 while allowing post-reset
        //    epoch-1 Turn 1.
        wakeupGate.recordObservation(
          parentSessionId: 'phone-parent-1',
          childNodeId: 'dev_desktop_01',
          childSessionId: 'desk-child-1',
          observedMainlineEpoch: 0,
          observedTurnIndex: 2,
        );
        localSent.clear();
        bridge.handleIncomingEnvelope(
          childCompletedEnv(dispatchId: 'disp_stale_2', turnIndex: 2),
        );
        expect(localSent.single.payload['notifyParentOnComplete'], isFalse);

        localSent.clear();
        bridge.handleIncomingEnvelope(
          childCompletedEnv(
            dispatchId: 'disp_reset_e1_t1',
            turnIndex: 1,
            mainlineEpoch: 1,
          ),
        );
        expect(localSent.single.payload['notifyParentOnComplete'], isTrue);
      },
    );
  });

  group('Settings sheet Relay Node card', () {
    testWidgets('renders Expose Phone as Relay Node toggle and persists preference', (
      tester,
    ) async {
      final tmpDir = Directory.systemTemp.createTempSync(
        'pda_relay_node_ui_',
      );
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      final localAcpd = LocalAcpdService(
        supportDirProvider: () async => tmpDir,
        testEnvelopeSender: (_) {},
        testEngineEvents: events.stream,
        initialLocalNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          arch: 'aarch64',
          online: true,
        ),
        initialDiagnostics: LocalRuntimeDiagnostics(
          ffiLoaded: true,
          protocolVersion: 1,
          platform: 'android',
          arch: 'aarch64',
          runtimeDir: p.join(tmpDir.path, 'runtime'),
          workspacesDir: p.join(tmpDir.path, 'workspaces'),
          execProbeState: LocalExecProbeState.passed,
          execProbeDetail: 'OK',
        ),
      );

      final store = MemoryPdaSettingsStore(
        const PdaSettings(
          deviceId: 'dev_phone_01',
          deviceName: 'Pixel Lab',
        ),
      );
      final controller = PdaController(
        settingsStore: store,
        localAcpdService: localAcpd,
        autoReconnect: false,
        enableLocalAcpd: true,
      );
      await tester.runAsync(() => controller.init(autoConnect: false));
      addTearDown(() async {
        controller.dispose();
        localAcpd.dispose();
        await tester.runAsync(() async {
          await controller.knowledgeService.flush();
          await localAcpd.flushPersistedSessions();
        });
      });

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

      final card = find.byKey(const ValueKey<String>('settings-relay-node-card'));
      await tester.scrollUntilVisible(
        card,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      expect(card, findsOneWidget);
      expect(find.text('Expose Phone as Relay Node'), findsOneWidget);

      final toggle = find.byKey(
        const ValueKey<String>('settings-relay-node-switch'),
      );
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(controller.shareAsRelayNode, isTrue);
      expect((await store.load()).shareAsRelayNode, isTrue);
    });

    test(
      'R3 & N3: unseeded reconnect session.subscribe strips fromSeq to force fresh snapshot and session.unsubscribe evicts pending throttled deltas',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'pda_relay_host_r3_n3_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final wsDir = Directory(p.join(tmpDir.path, 'workspaces'))
          ..createSync(recursive: true);

        final localSent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          testEnvelopeSender: localSent.add,
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
          ),
          initialDiagnostics: LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            runtimeDir: p.join(tmpDir.path, 'runtime'),
            workspacesDir: wsDir.path,
            execProbeState: LocalExecProbeState.passed,
            execProbeDetail: 'OK',
          ),
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        await controller.init(autoConnect: false);
        addTearDown(() async {
          controller.dispose();
          localAcpd.dispose();
          await controller.knowledgeService.flush();
          await localAcpd.flushPersistedSessions();
        });

        final hubOutbound = <HubEnvelope>[];
        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => localAcpd,
          getMcpRouter: () => controller.mcpServer.router,
          getPhoneUseMcpExtension: () =>
              controller.phoneUseMcpExtensionForTesting,
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          isShareEnabled: () => true,
          getLocalNodeId: () => 'dev_phone_r3',
          getLocalDeviceName: () => 'Pixel Lab',
          getAppVersion: () => '0.1.0',
          isPhoneUseExposed: () => false,
          sendEnvelope: hubOutbound.add,
          sendCorrelatedRpc: (env, {timeout = const Duration(seconds: 12), required timeoutMessage}) async =>
              const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({String? workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({String? agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
        );
        addTearDown(bridge.dispose);

        // R3: After disconnect/reconnect, bridge has no wire state for
        // `phone-sess-r3`. An incoming `session.subscribe(fromSeq: 42)` must
        // strip `fromSeq` before forwarding to `acpd-ffi` so the engine always
        // returns a fresh full `session.snapshot` that seeds the bridge.
        bridge.resetConnectionState();
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-sub-r3',
            type: HubMessageType.sessionSubscribe,
            nodeId: 'dev_phone_r3',
            correlationId: 'corr-sub-r3',
            payload: const <String, Object?>{
              'sessionId': 'phone-sess-r3',
              'fromSeq': 42,
            },
          ),
        );
        final forwardedSub = localSent.firstWhere(
          (e) => e.type == HubMessageType.sessionSubscribe,
        );
        expect(forwardedSub.payload['sessionId'], 'phone-sess-r3');
        expect(forwardedSub.payload.containsKey('fromSeq'), isFalse);

        // N3: Unsubscribe must evict session state from the catalog bridge so
        // no throttled running-entry deltas flush after unsubscribe.
        bridge.handleLocalEngineEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            correlationId: 'corr-sub-r3',
            payload: const <String, Object?>{
              'sessionId': 'phone-sess-r3',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'phone-sess-r3',
                'nodeId': kLocalPhoneNodeId,
                'title': 'R3 Session',
                'agentId': 'agy',
                'status': 'running',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'th-run',
                  'type': 'thought',
                  'text': 'thinking...',
                  'timestamp': '2026-12-30T00:00:00Z',
                },
              ],
            },
          ),
        );
        // While subscribed and seeded, `session.subscribe(fromSeq: 1)` is
        // satisfied directly via wire replay (`up_to_date` ack, no local forward).
        localSent.clear();
        hubOutbound.clear();
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-sub-replay',
            type: HubMessageType.sessionSubscribe,
            nodeId: 'dev_phone_r3',
            correlationId: 'corr-sub-replay',
            payload: const <String, Object?>{
              'sessionId': 'phone-sess-r3',
              'fromSeq': 1,
            },
          ),
        );
        expect(localSent, isEmpty);
        expect(
          hubOutbound.any(
            (e) =>
                e.type == HubMessageType.ack &&
                e.correlationId == 'corr-sub-replay' &&
                e.payload['detail'] == 'up_to_date',
          ),
          isTrue,
        );

        // N3: Unsubscribe evicts session state from the catalog bridge, so a
        // subsequent `session.subscribe(fromSeq: 1)` cannot replay stale state
        // and instead strips `fromSeq` to request a fresh snapshot.
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-unsub-n3',
            type: HubMessageType.sessionUnsubscribe,
            nodeId: 'dev_phone_r3',
            payload: const <String, Object?>{'sessionId': 'phone-sess-r3'},
          ),
        );
        localSent.clear();
        hubOutbound.clear();
        bridge.handleIncomingEnvelope(
          HubEnvelope(
            id: 'req-sub-after-unsub',
            type: HubMessageType.sessionSubscribe,
            nodeId: 'dev_phone_r3',
            correlationId: 'corr-sub-after-unsub',
            payload: const <String, Object?>{
              'sessionId': 'phone-sess-r3',
              'fromSeq': 1,
            },
          ),
        );
        final postUnsubSub = localSent.firstWhere(
          (e) => e.type == HubMessageType.sessionSubscribe,
        );
        expect(postUnsubSub.payload['sessionId'], 'phone-sess-r3');
        expect(postUnsubSub.payload.containsKey('fromSeq'), isFalse);
      },
    );
  });
}
