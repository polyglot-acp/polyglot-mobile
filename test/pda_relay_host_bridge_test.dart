import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';
import 'package:polyglot_mobile/ui/sheets/settings_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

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

final class _FakePhoneUseBackend implements PhoneUseBackend {
  @override
  String get backendId => 'fake_pu_backend';

  @override
  Future<PhoneUseStatus> getStatus() async => const PhoneUseStatus(
    accessibilityEnabled: true,
    serviceConnected: true,
    screenOn: true,
    deviceLocked: false,
  );

  @override
  void setEmergencyStopHandler(void Function(String reason)? handler) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Future<Map<String, Object?>>.value(const <String, Object?>{'ok': true});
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
        addTearDown(localAcpd.dispose);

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
        addTearDown(controller.dispose);

        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => localAcpd,
          getMcpServer: () => controller.mcpServer,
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

        final phoneUse = PhoneUseService(backend: _FakePhoneUseBackend());
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          phoneUseService: phoneUse,
          autoReconnect: false,
          enableLocalAcpd: true,
        );
        await controller.init(autoConnect: false);
        addTearDown(() {
          controller.dispose();
          phoneUse.dispose();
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
          getMcpServer: () => controller.mcpServer,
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
        expect(relayedDelta.payload['nodeId'], 'dev_phone_01');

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
      addTearDown(controller.dispose);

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
  });
}
