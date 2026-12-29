import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sheets/local_providers_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

Widget _wrapHomeApp({required PdaController controller}) {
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: child!,
      ),
      home: NodesSessionsScreen(controller: controller),
    ),
  );
}

Future<
  ({Directory dir, FakeLocalEngineHarness harness, PdaController controller})
>
_createLocalHomeRig({
  HubNodeInfo? initialNode,
  void Function(HubEnvelope env)? customHandler,
}) async {
  final dir = Directory.systemTemp.createTempSync('polyglot_inv_preserve_');
  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode:
        initialNode ??
        const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          arch: 'aarch64',
          online: true,
        ),
    defaultSessionId: 'created-local-sess-1',
    customHandler: customHandler,
  );
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Pixel Test',
        uiMode: PdaSettings.uiModeRoom,
      ),
    ),
    localAcpdService: harness.service,
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  return (dir: dir, harness: harness, controller: controller);
}

void _disposeRig(
  ({Directory dir, FakeLocalEngineHarness harness, PdaController controller})
  rig,
) {
  rig.controller.dispose();
  rig.harness.dispose();
  if (rig.dir.existsSync()) {
    rig.dir.deleteSync(recursive: true);
  }
}

Map<String, Object?> _inventoryEnvelope({
  required String id,
  List<Map<String, Object?>>? agents,
  List<Map<String, Object?>> projects = const <Map<String, Object?>>[],
  List<Map<String, Object?>> sessions = const <Map<String, Object?>>[],
}) {
  return <String, Object?>{
    'version': 1,
    'id': id,
    'type': HubMessageType.nodeInventory,
    'timestamp': '2026-12-29T10:00:00.000Z',
    'nodeId': kLocalPhoneNodeId,
    'payload': <String, Object?>{
      'nodeId': kLocalPhoneNodeId,
      'agents': ?agents,
      'projects': projects,
      'sessions': sessions,
    },
  };
}

void main() {
  group('Local node.inventory preservation invariants', () {
    testWidgets(
      'incremental node.inventory omitting agents preserves local agents and lets Home Omnibar create a session',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createLocalHomeRig();
        addTearDown(() => _disposeRig(rig));

        // 1. Engine advertises 2 installed local agents (agy, claude).
        rig.harness.service.handleRawEngineEventForTesting(
          _inventoryEnvelope(
            id: 'inv-full-1',
            agents: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'agy',
                'name': 'Antigravity',
                'installed': true,
                'authStatus': 'signed_in',
              },
              <String, Object?>{
                'id': 'claude',
                'name': 'Claude Code',
                'installed': true,
                'authStatus': 'signed_in',
              },
            ],
          ),
        );

        expect(
          rig.controller.localNode!.agents.map((a) => a.id).toList(),
          <String>['agy', 'claude'],
        );

        // 2. Engine emits incremental node.inventory omitting "agents"
        // (acpd-core agents_dirty == false, e.g. during session hydration or turn).
        rig.harness.service.handleRawEngineEventForTesting(
          _inventoryEnvelope(
            id: 'inv-inc-2',
            sessions: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'sess-hydrated-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Hydrated Chat',
                'agentId': 'agy',
                'status': 'idle',
              },
            ],
          ),
        );

        expect(
          rig.controller.localNode!.agents.map((a) => a.id).toList(),
          <String>['agy', 'claude'],
        );
        expect(
          rig.controller.agentsForNode(kLocalPhoneNodeId).map((a) => a.id),
          <String>['agy', 'claude'],
        );

        // 3. Home Omnibar NEW CHAT -> creates a session instead of opening LocalProvidersSheet.
        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          'Start a local chat after incremental inventory',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-omnibar-send-glyph')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(LocalProvidersSheet), findsNothing);
        final createEnvs = rig.harness.sent
            .where((e) => e.type == HubMessageType.sessionCreate)
            .toList();
        expect(createEnvs, hasLength(1));
        expect(createEnvs.single.payload['agentId'], 'agy');
      },
    );

    testWidgets(
      'explicit empty agents: [] clears local agents and opens LocalProvidersSheet on Home Omnibar submit',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createLocalHomeRig();
        addTearDown(() => _disposeRig(rig));

        rig.harness.service.handleRawEngineEventForTesting(
          _inventoryEnvelope(
            id: 'inv-full-1',
            agents: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'agy',
                'name': 'Antigravity',
                'installed': true,
                'authStatus': 'signed_in',
              },
              <String, Object?>{
                'id': 'claude',
                'name': 'Claude Code',
                'installed': true,
                'authStatus': 'signed_in',
              },
            ],
          ),
        );
        expect(rig.controller.localNode!.agents, hasLength(2));

        // Explicit empty agents list from engine must clear agents.
        rig.harness.service.handleRawEngineEventForTesting(
          _inventoryEnvelope(
            id: 'inv-empty-2',
            agents: const <Map<String, Object?>>[],
          ),
        );

        expect(rig.controller.localNode!.agents, isEmpty);
        expect(rig.controller.agentsForNode(kLocalPhoneNodeId), isEmpty);

        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          'Should bounce to providers sheet',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-omnibar-send-glyph')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(LocalProvidersSheet), findsOneWidget);
        expect(
          rig.harness.sent.where((e) => e.type == HubMessageType.sessionCreate),
          isEmpty,
        );
      },
    );

    testWidgets(
      'removeProvider prunes the removed agent locally and opens LocalProvidersSheet once the last provider is removed',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createLocalHomeRig(
          initialNode: const HubNodeInfo(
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
              HubRemoteAgent(
                id: 'claude',
                name: 'Claude Code',
                installed: true,
                authStatus: 'signed_in',
              ),
            ],
          ),
        );
        addTearDown(() => _disposeRig(rig));

        // Removing one of two providers keeps the remaining provider.
        await rig.controller.removeLocalProvider('agy');
        expect(
          rig.controller.localNode!.agents.map((a) => a.id).toList(),
          <String>['claude'],
        );

        // Removing the last provider clears localNode.agents even before an
        // explicit engine `agents: []` broadcast arrives.
        await rig.controller.removeLocalProvider('claude');
        expect(rig.controller.localNode!.agents, isEmpty);
        expect(rig.controller.agentsForNode(kLocalPhoneNodeId), isEmpty);

        // A subsequent incremental inventory omitting agents must not resurrect them.
        rig.harness.service.handleRawEngineEventForTesting(
          _inventoryEnvelope(id: 'inv-after-remove'),
        );
        expect(rig.controller.localNode!.agents, isEmpty);

        await tester.pumpWidget(_wrapHomeApp(controller: rig.controller));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey<String>('home-omnibar-text-field')),
          'No providers remaining',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-omnibar-send-glyph')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(LocalProvidersSheet), findsOneWidget);
        expect(
          rig.harness.sent.where((e) => e.type == HubMessageType.sessionCreate),
          isEmpty,
        );
      },
    );

    test(
      'incremental node.inventory preserves appVersion, deviceId, connectedAt and recomputes runningSessionCount and pendingApprovalCount',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'polyglot_inv_meta_preserve_',
        );
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });

        final connectedAt = DateTime.utc(2026, 12, 29, 8, 30, 0);
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final service = LocalAcpdService(
          supportDirProvider: () async => dir,
          nativeLibDirProvider: () async => '',
          testEnvelopeSender: (_) {},
          testEngineEvents: events.stream,
          initialLocalNode: HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            deviceId: 'dev-example-0001',
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            appVersion: '0.9.4+42',
            online: true,
            status: 'online',
            connectedAt: connectedAt,
            agents: const <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'agy',
                name: 'Antigravity',
                installed: true,
                authStatus: 'signed_in',
              ),
            ],
          ),
          initialDiagnostics: const LocalRuntimeDiagnostics(
            ffiLoaded: true,
            protocolVersion: 1,
            platform: 'android',
            arch: 'aarch64',
            appVersion: '0.9.4+42',
          ),
        );
        addTearDown(service.dispose);
        await service.init();

        // Seed an active approval for sess-running so _pendingApprovalsBySession tracks it.
        service.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-approval-1',
          'type': HubMessageType.approvalRequested,
          'timestamp': '2026-12-29T10:00:01.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': const <String, Object?>{
            'sessionId': 'sess-running',
            'requestId': 'req-perm-1',
            'kind': 'permission',
          },
        });
        expect(service.localNode!.pendingApprovalCount, 1);

        // Incremental node.inventory omits agents, appVersion, deviceId,
        // connectedAt, runningSessionCount, and pendingApprovalCount.
        service.handleRawEngineEventForTesting(
          _inventoryEnvelope(
            id: 'inv-inc-meta-1',
            sessions: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'sess-running',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Active Build',
                'agentId': 'agy',
                'status': 'running',
              },
              <String, Object?>{
                'id': 'sess-perm',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Needs Permission',
                'agentId': 'agy',
                'status': 'needs_permission',
                'hasPendingQuestion': true,
              },
              <String, Object?>{
                'id': 'sess-idle',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Idle Notes',
                'agentId': 'agy',
                'status': 'idle',
              },
            ],
          ),
        );

        final node = service.localNode!;
        expect(node.appVersion, '0.9.4+42');
        expect(node.deviceId, 'dev-example-0001');
        expect(node.connectedAt, connectedAt);
        expect(node.agents.map((a) => a.id).toList(), <String>['agy']);
        expect(node.activeSessionCount, 3);
        // running + needs_permission = 2 (matches hub_client_transport.dart).
        expect(node.runningSessionCount, 2);
        // 1 tracked in _pendingApprovalsBySession (sess-running) + 1 flag on sess-perm.
        expect(node.pendingApprovalCount, 2);

        // Resolve the tracked approval and deliver another incremental inventory
        // where all sessions are idle with no pending flags.
        service.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-approval-resolved-1',
          'type': HubMessageType.approvalResolved,
          'timestamp': '2026-12-29T10:00:05.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': const <String, Object?>{
            'sessionId': 'sess-running',
            'requestId': 'req-perm-1',
          },
        });
        service.handleRawEngineEventForTesting(
          _inventoryEnvelope(
            id: 'inv-inc-meta-2',
            sessions: const <Map<String, Object?>>[
              <String, Object?>{
                'id': 'sess-running',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Active Build',
                'agentId': 'agy',
                'status': 'idle',
              },
            ],
          ),
        );

        final settled = service.localNode!;
        expect(settled.appVersion, '0.9.4+42');
        expect(settled.deviceId, 'dev-example-0001');
        expect(settled.connectedAt, connectedAt);
        expect(settled.runningSessionCount, 0);
        expect(settled.pendingApprovalCount, 0);
      },
    );
  });
}
