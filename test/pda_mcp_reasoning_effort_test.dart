import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'support/fake_mcp_delegate.dart';

Map<String, Object?> _decodeToolPayload(Map<String, Object?> rpcResponse) {
  final result = (rpcResponse['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = result['content']! as List<Object?>;
  final text = (content.first! as Map<Object?, Object?>)['text']! as String;
  return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
}

bool _isToolError(Map<String, Object?> rpcResponse) {
  final result = (rpcResponse['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  return result['isError'] == true;
}

HubRemoteConfigOption _standardThoughtOption({
  String id = 'thought_level',
  String? category = 'thought_level',
  String currentValue = 'high',
}) => HubRemoteConfigOption(
  id: id,
  name: 'Reasoning Effort',
  category: category,
  currentValue: currentValue,
  options: const <HubRemoteConfigChoice>[
    HubRemoteConfigChoice(value: 'none', name: 'None'),
    HubRemoteConfigChoice(value: 'low', name: 'Low'),
    HubRemoteConfigChoice(value: 'medium', name: 'Medium'),
    HubRemoteConfigChoice(value: 'high', name: 'High'),
    HubRemoteConfigChoice(value: 'xhigh', name: 'Extra High'),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('polyglot_set_reasoning_effort MCP contract', () {
    late FakeMcpDelegate delegate;
    late PdaMcpServer server;

    setUp(() async {
      final localNode = HubNodeInfo(
        nodeId: kLocalPhoneNodeId,
        name: kLocalPhoneNodeName,
        kind: 'local',
        platform: 'android',
        online: true,
        activeSessionCount: 3,
        sessions: const <HubRemoteSession>[
          HubRemoteSession(
            id: 'local-s1',
            nodeId: kLocalPhoneNodeId,
            title: 'Standard Reasoning',
            agentId: 'codex',
            status: 'idle',
          ),
          HubRemoteSession(
            id: 'local-s2',
            nodeId: kLocalPhoneNodeId,
            title: 'Alias Provider',
            agentId: 'claude',
            status: 'idle',
          ),
          HubRemoteSession(
            id: 'local-no-effort',
            nodeId: kLocalPhoneNodeId,
            title: 'No Effort Provider',
            agentId: 'plain',
            status: 'idle',
          ),
        ],
      );
      final remoteNode = HubNodeInfo(
        nodeId: 'node-desktop-1',
        name: 'Workstation',
        kind: 'desktop',
        platform: 'windows',
        online: true,
        activeSessionCount: 1,
        sessions: const <HubRemoteSession>[
          HubRemoteSession(
            id: 'desk-s99',
            nodeId: 'node-desktop-1',
            title: 'Desktop Session',
            agentId: 'codex',
            status: 'idle',
          ),
        ],
      );

      delegate = FakeMcpDelegate(
        localNode: localNode,
        allNodes: <HubNodeInfo>[localNode, remoteNode],
        localSessionRecords: <String, LocalSessionRecord>{
          'local-s1': LocalSessionRecord(
            sessionId: 'local-s1',
            agentId: 'codex',
            title: 'Standard Reasoning',
          ),
          'local-s2': LocalSessionRecord(
            sessionId: 'local-s2',
            agentId: 'claude',
            title: 'Alias Provider',
          ),
          'local-no-effort': LocalSessionRecord(
            sessionId: 'local-no-effort',
            agentId: 'plain',
            title: 'No Effort Provider',
          ),
        },
      );
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s1'] =
          <HubRemoteConfigOption>[
            const HubRemoteConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              currentValue: 'model-a',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: 'model-a', name: 'Model A'),
              ],
            ),
            _standardThoughtOption(),
          ];
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          <HubRemoteConfigOption>[
            const HubRemoteConfigOption(
              id: 'reasoning_effort',
              name: 'Effort',
              currentValue: 'HIGH',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: 'off', name: 'Off'),
                HubRemoteConfigChoice(value: 'minimal', name: 'Minimal'),
                HubRemoteConfigChoice(value: 'balanced', name: 'Balanced'),
                HubRemoteConfigChoice(value: 'HIGH', name: 'High'),
                HubRemoteConfigChoice(value: 'max', name: 'Max'),
                HubRemoteConfigChoice(
                  value: 'custom_budget_0',
                  name: 'Disabled (0)',
                ),
              ],
            ),
          ];
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-no-effort'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              currentValue: 'basic-1',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: 'basic-1', name: 'Basic 1'),
              ],
            ),
          ];

      server = PdaMcpServer(delegate: delegate);
      await server.ensureStarted();
    });

    tearDown(() async {
      await server.close();
    });

    Future<Map<String, Object?>> callEffort(
      Map<String, Object?> args, {
      String path = '/mcp/local-s1',
      int id = 1,
    }) => postMcpRpc(
      port: server.port!,
      token: server.authTokenForTesting!,
      path: path,
      body: <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': 'polyglot_set_reasoning_effort',
          'arguments': args,
        },
      },
    );

    test('exposes schema with optional effort, sessionId, and nodeId', () async {
      final resp = await postMcpRpc(
        port: server.port!,
        token: server.authTokenForTesting!,
        path: '/mcp',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        },
      );
      final tools = ((resp['result']! as Map)['tools']! as List)
          .cast<Map<Object?, Object?>>();
      final def = tools.firstWhere(
        (t) => t['name'] == 'polyglot_set_reasoning_effort',
      );
      final schema = (def['inputSchema']! as Map).cast<String, Object?>();
      final props = (schema['properties']! as Map).cast<String, Object?>();
      expect(props.keys, containsAll(<String>['effort', 'sessionId', 'nodeId']));
      expect(schema['required'], isNull);
    });

    test('read-only query mode returns current and filtered available tiers without mutating', () async {
      final resp = await callEffort(const <String, Object?>{});
      expect(_isToolError(resp), isFalse);

      final body = _decodeToolPayload(resp);
      expect(body['ok'], isTrue);
      expect(body['sessionId'], 'local-s1');
      expect(body['optionId'], 'thought_level');
      expect(body['current'], 'high');
      expect(body['available'], <String>['low', 'medium', 'high', 'xhigh']);
      expect(body.containsKey('previous'), isFalse);
      expect(delegate.configOptionCalls, isEmpty);
    });

    test('maps canonical tiers and exact advertised values with transition metadata', () async {
      // Transition high -> low on caller session.
      final toLow = await callEffort(const <String, Object?>{'effort': 'low'});
      expect(_isToolError(toLow), isFalse);
      final lowBody = _decodeToolPayload(toLow);
      expect(lowBody['ok'], isTrue);
      expect(lowBody['sessionId'], 'local-s1');
      expect(lowBody['optionId'], 'thought_level');
      expect(lowBody['previous'], 'high');
      expect(lowBody['current'], 'low');
      expect(lowBody['changed'], isTrue);
      expect(lowBody['available'], <String>['low', 'medium', 'high', 'xhigh']);
      expect(delegate.configOptionCalls.length, 1);
      expect(delegate.configOptionCalls.single.configId, 'thought_level');
      expect(delegate.configOptionCalls.single.value, 'low');

      // Idempotent repeat write makes zero redundant RPC calls.
      final repeatLow = await callEffort(
        const <String, Object?>{'effort': 'low'},
      );
      final repeatBody = _decodeToolPayload(repeatLow);
      expect(repeatBody['ok'], isTrue);
      expect(repeatBody['previous'], 'low');
      expect(repeatBody['current'], 'low');
      expect(repeatBody['changed'], isFalse);
      expect(delegate.configOptionCalls.length, 1);

      // Canonical alias mapping on provider with non-standard values (`minimal`, `balanced`, `HIGH`, `max`).
      final aliasLow = await callEffort(
        const <String, Object?>{'sessionId': 'local-s2', 'effort': 'low'},
      );
      final aliasLowBody = _decodeToolPayload(aliasLow);
      expect(aliasLowBody['ok'], isTrue);
      expect(aliasLowBody['optionId'], 'reasoning_effort');
      expect(aliasLowBody['previous'], 'HIGH');
      expect(aliasLowBody['current'], 'minimal');
      expect(aliasLowBody['changed'], isTrue);
      expect(
        aliasLowBody['available'],
        <String>['minimal', 'balanced', 'HIGH', 'max'],
      );

      final aliasMedium = await callEffort(
        const <String, Object?>{'sessionId': 'local-s2', 'effort': 'medium'},
      );
      expect(_decodeToolPayload(aliasMedium)['current'], 'balanced');

      final aliasXhigh = await callEffort(
        const <String, Object?>{'sessionId': 'local-s2', 'effort': 'xhigh'},
      );
      expect(_decodeToolPayload(aliasXhigh)['current'], 'max');

      // Case-insensitive exact match preserves provider casing (`HIGH`).
      final exactHigh = await callEffort(
        const <String, Object?>{'sessionId': 'local-s2', 'effort': 'high'},
      );
      expect(_decodeToolPayload(exactHigh)['current'], 'HIGH');

      // Numeric token budget provider supports canonical and exact values.
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'thinking_budget',
              name: 'Thinking Budget',
              category: 'thought_level',
              currentValue: '8192',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: '0', name: 'Off'),
                HubRemoteConfigChoice(value: '2048', name: '2k'),
                HubRemoteConfigChoice(value: '8192', name: '8k'),
                HubRemoteConfigChoice(value: '24576', name: '24k'),
              ],
            ),
          ];
      final numericLow = await callEffort(
        const <String, Object?>{'sessionId': 'local-s2', 'effort': 'low'},
      );
      final numericLowBody = _decodeToolPayload(numericLow);
      expect(numericLowBody['ok'], isTrue);
      expect(numericLowBody['current'], '2048');
      expect(numericLowBody['available'], <String>['2048', '8192', '24576']);

      final numericExact = await callEffort(
        const <String, Object?>{'sessionId': 'local-s2', 'effort': '24576'},
      );
      expect(_decodeToolPayload(numericExact)['current'], '24576');
    });

    test('rejects disabling / zero-reasoning values with lower_bound_rejected', () async {
      for (final forbidden in <Object?>[
        'none',
        'NONE',
        'off',
        'disabled',
        '0',
        '0k',
        'budget_0',
        'thinking_budget_0',
        'budget_0_tokens',
        'no_thinking',
        0,
        false,
      ]) {
        final resp = await callEffort(<String, Object?>{'effort': forbidden});
        expect(_isToolError(resp), isTrue, reason: 'Expected rejection for $forbidden');
        final body = _decodeToolPayload(resp);
        expect(body['ok'], isFalse, reason: 'Expected ok=false for $forbidden');
        expect(
          body['reason'],
          'lower_bound_rejected',
          reason: 'Expected lower_bound_rejected for $forbidden',
        );
        expect(body['available'], <String>['low', 'medium', 'high', 'xhigh']);
      }

      // Provider-advertised disabling option matched by exact value is also rejected.
      final providerDisabling = await callEffort(const <String, Object?>{
        'sessionId': 'local-s2',
        'effort': 'custom_budget_0',
      });
      expect(_isToolError(providerDisabling), isTrue);
      expect(_decodeToolPayload(providerDisabling)['reason'], 'lower_bound_rejected');

      expect(delegate.configOptionCalls, isEmpty);
    });

    test('returns structured unsupported / invalid_effort / fail-closed validation errors', () async {
      // Unsupported provider (query & set).
      final unsupportedQuery = await callEffort(
        const <String, Object?>{'sessionId': 'local-no-effort'},
      );
      expect(_isToolError(unsupportedQuery), isTrue);
      expect(_decodeToolPayload(unsupportedQuery)['ok'], isFalse);
      expect(_decodeToolPayload(unsupportedQuery)['reason'], 'unsupported');

      final unsupportedSet = await callEffort(
        const <String, Object?>{'sessionId': 'local-no-effort', 'effort': 'low'},
      );
      expect(_isToolError(unsupportedSet), isTrue);
      expect(_decodeToolPayload(unsupportedSet)['reason'], 'unsupported');

      // Invalid effort value.
      final invalidEffort = await callEffort(
        const <String, Object?>{'effort': 'warp_drive'},
      );
      expect(_isToolError(invalidEffort), isTrue);
      expect(_decodeToolPayload(invalidEffort)['reason'], 'invalid_effort');
      expect(
        _decodeToolPayload(invalidEffort)['available'],
        <String>['low', 'medium', 'high', 'xhigh'],
      );

      // Missing sessionId without caller context fails closed.
      final missingSid = await callEffort(
        const <String, Object?>{'effort': 'low'},
        path: '/mcp',
      );
      expect(_isToolError(missingSid), isTrue);
      expect(_decodeToolPayload(missingSid)['ok'], isFalse);

      // Explicit local node with unknown sessionId fails with 404.
      final missingLocal = await callEffort(
        const <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': 'ghost-404',
          'effort': 'low',
        },
      );
      expect(_isToolError(missingLocal), isTrue);
      expect(_decodeToolPayload(missingLocal)['ok'], isFalse);

      // Unknown remote caller session on /mcp/<sid> fails closed locally.
      final unknownCaller = await callEffort(
        const <String, Object?>{'effort': 'low'},
        path: '/mcp/desk-unknown-999',
      );
      expect(_isToolError(unknownCaller), isTrue);
      expect(_decodeToolPayload(unknownCaller)['ok'], isFalse);

      expect(delegate.configOptionCalls, isEmpty);
    });

    test('routes explicit remote nodeId, auto-routes remote sessionId, and falls back to Relay session.config.set', () async {
      // 1. Explicit remote nodeId forwards via callRemoteMcpTool (nodeId stripped).
      final explicitRemote = await callEffort(
        const <String, Object?>{
          'nodeId': 'node-desktop-1',
          'sessionId': 'desk-s99',
          'effort': 'low',
        },
      );
      expect(_isToolError(explicitRemote), isFalse);
      final explicitBody = _decodeToolPayload(explicitRemote);
      expect(explicitBody['forwardedTo'], 'node-desktop-1');
      expect(delegate.forwardedRemoteCalls.length, 1);
      expect(delegate.forwardedRemoteCalls.single.nodeId, 'node-desktop-1');
      expect(
        delegate.forwardedRemoteCalls.single.toolName,
        'polyglot_set_reasoning_effort',
      );
      expect(
        delegate.forwardedRemoteCalls.single.args.containsKey('nodeId'),
        isFalse,
      );

      // 2. Omitted nodeId with remote sessionId auto-routes to node-desktop-1.
      final autoRemote = await callEffort(
        const <String, Object?>{'sessionId': 'desk-s99', 'effort': 'medium'},
      );
      expect(_isToolError(autoRemote), isFalse);
      expect(_decodeToolPayload(autoRemote)['forwardedTo'], 'node-desktop-1');
      expect(delegate.forwardedRemoteCalls.length, 2);

      // 3. Headless / legacy remote desktop returning unknown_tool falls back
      // to live remote configOptions + setSessionConfigOption over Relay.
      delegate.sessionConfigOptions['node-desktop-1::desk-s99'] =
          <HubRemoteConfigOption>[_standardThoughtOption(currentValue: 'high')];
      delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
          PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Unknown Polyglot MCP tool: $toolName',
          );

      final fallbackQuery = await callEffort(
        const <String, Object?>{
          'nodeId': 'node-desktop-1',
          'sessionId': 'desk-s99',
        },
      );
      expect(_isToolError(fallbackQuery), isFalse);
      final fqBody = _decodeToolPayload(fallbackQuery);
      expect(fqBody['ok'], isTrue);
      expect(fqBody['nodeId'], 'node-desktop-1');
      expect(fqBody['sessionId'], 'desk-s99');
      expect(fqBody['current'], 'high');

      final fallbackSet = await callEffort(
        const <String, Object?>{
          'nodeId': 'node-desktop-1',
          'sessionId': 'desk-s99',
          'effort': 'low',
        },
      );
      expect(_isToolError(fallbackSet), isFalse);
      final fsBody = _decodeToolPayload(fallbackSet);
      expect(fsBody['ok'], isTrue);
      expect(fsBody['nodeId'], 'node-desktop-1');
      expect(fsBody['previous'], 'high');
      expect(fsBody['current'], 'low');
      expect(fsBody['changed'], isTrue);
      expect(delegate.configOptionCalls.single.nodeId, 'node-desktop-1');
      expect(delegate.configOptionCalls.single.sessionId, 'desk-s99');
      expect(delegate.configOptionCalls.single.configId, 'thought_level');
      expect(delegate.configOptionCalls.single.value, 'low');

      // Remote fallback still enforces the safe lower bound.
      final fallbackRejected = await callEffort(
        const <String, Object?>{
          'nodeId': 'node-desktop-1',
          'sessionId': 'desk-s99',
          'effort': 'off',
        },
      );
      expect(_isToolError(fallbackRejected), isTrue);
      expect(_decodeToolPayload(fallbackRejected)['reason'], 'lower_bound_rejected');
      expect(delegate.configOptionCalls.length, 1);
    });
  });

  group('PdaController Last-Write-Wins reasoning effort end-to-end', () {
    test('user UI setSessionConfig and agent MCP polyglot_set_reasoning_effort share live config option with Last-Write-Wins', () async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_td003_lww_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final sent = <HubEnvelope>[];
      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      var currentEffort = 'high';
      var seq = 1;

      List<Map<String, Object?>> buildConfigOptionsJson(String value) =>
          <Map<String, Object?>>[
            <String, Object?>{
              'id': 'thought_level',
              'name': 'Reasoning Effort',
              'category': 'thought_level',
              'currentValue': value,
              'options': const <Map<String, Object?>>[
                <String, Object?>{'value': 'none', 'name': 'None'},
                <String, Object?>{'value': 'low', 'name': 'Low'},
                <String, Object?>{'value': 'medium', 'name': 'Medium'},
                <String, Object?>{'value': 'high', 'name': 'High'},
                <String, Object?>{'value': 'xhigh', 'name': 'Extra High'},
              ],
            },
          ];

      final localAcpd = LocalAcpdService(
        supportDirProvider: () async => tmpDir,
        nativeLibDirProvider: () async => '',
        testEnvelopeSender: (env) {
          sent.add(env);
          if (env.type == HubMessageType.sessionConfigSet) {
            final sid = env.payload['sessionId']! as String;
            final val = env.payload['value']! as String;
            currentEffort = val;
            seq += 1;
            events.add(
              HubEnvelope(
                type: HubMessageType.sessionDelta,
                nodeId: kLocalPhoneNodeId,
                payload: <String, Object?>{
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': sid,
                  'seq': seq,
                  'ops': <Map<String, Object?>>[
                    <String, Object?>{
                      'op': 'config_options_replace',
                      'configOptions': buildConfigOptionsJson(currentEffort),
                    },
                  ],
                },
              ).toJson(),
            );
            events.add(
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: kLocalPhoneNodeId,
                correlationId: env.id,
                payload: const <String, Object?>{'ok': true},
              ).toJson(),
            );
          }
        },
        testEngineEvents: events.stream,
        initialLocalNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
          activeSessionCount: 1,
          sessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'local-lww-1',
              nodeId: kLocalPhoneNodeId,
              title: 'LWW Session',
              agentId: 'codex',
              status: 'idle',
            ),
          ],
        ),
      );

      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        localAcpdService: localAcpd,
        autoReconnect: false,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);
      await controller.mcpServerForTesting.ensureStarted();

      // Seed live mirror snapshot at effort='high'.
      controller.mirrorsForTesting.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': 'local-lww-1',
            'seq': seq,
            'header': const <String, Object?>{
              'id': 'local-lww-1',
              'nodeId': kLocalPhoneNodeId,
              'title': 'LWW Session',
              'agentId': 'codex',
              'status': 'idle',
            },
            'configOptions': buildConfigOptionsJson('high'),
            'entries': const <Object?>[],
          },
        ),
      );

      final mcp = controller.mcpServerForTesting;
      Future<Map<String, Object?>> callMcp(Map<String, Object?> args) =>
          postMcpRpc(
            port: mcp.port!,
            token: mcp.authTokenForTesting!,
            path: '/mcp/local-lww-1',
            body: <String, Object?>{
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'tools/call',
              'params': <String, Object?>{
                'name': 'polyglot_set_reasoning_effort',
                'arguments': args,
              },
            },
          );

      // 1. User manually switches to medium via UI API.
      await controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'medium',
      );
      await Future<void>.microtask(() {});

      // 2. Agent immediately switches to low (Last-Write-Wins, no lock block).
      final agentSet = await callMcp(const <String, Object?>{'effort': 'low'});
      expect(_isToolError(agentSet), isFalse);
      final agentBody = _decodeToolPayload(agentSet);
      expect(agentBody['previous'], 'medium');
      expect(agentBody['current'], 'low');
      expect(agentBody['changed'], isTrue);
      await Future<void>.microtask(() {});

      // 3. User switches back to xhigh; subsequent agent query observes xhigh.
      await controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'xhigh',
      );
      await Future<void>.microtask(() {});

      final agentQuery = await callMcp(const <String, Object?>{});
      expect(_isToolError(agentQuery), isFalse);
      final queryBody = _decodeToolPayload(agentQuery);
      expect(queryBody['current'], 'xhigh');
      expect(queryBody['available'], <String>['low', 'medium', 'high', 'xhigh']);

      final configSetValues = sent
          .where((e) => e.type == HubMessageType.sessionConfigSet)
          .map((e) => e.payload['value'])
          .toList(growable: false);
      expect(configSetValues, <String>['medium', 'low', 'xhigh']);
    });
  });
}
