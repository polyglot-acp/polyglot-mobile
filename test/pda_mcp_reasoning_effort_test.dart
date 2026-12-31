import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_result.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'support/fake_mcp_delegate.dart';

Map<String, Object?> _decodePayload(Map<String, Object?> rpcResponse) {
  final result = (rpcResponse['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = result['content']! as List<Object?>;
  final text = (content.first! as Map<Object?, Object?>)['text']! as String;
  return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
}

bool _isToolError(Map<String, Object?> rpcResponse) =>
    ((rpcResponse['result']! as Map<Object?, Object?>)['isError']) == true;

Future<Map<String, Object?>> _callEffortRpc(
  PdaMcpServer server,
  Map<String, Object?> args, {
  String path = '/mcp/local-s1',
}) => postMcpRpc(
  port: server.port!,
  token: server.authTokenForTesting!,
  path: path,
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

const List<HubRemoteConfigChoice> _stdChoices = <HubRemoteConfigChoice>[
  HubRemoteConfigChoice(value: 'none', name: 'None'),
  HubRemoteConfigChoice(value: 'low', name: 'Low'),
  HubRemoteConfigChoice(value: 'medium', name: 'Medium'),
  HubRemoteConfigChoice(value: 'high', name: 'High'),
  HubRemoteConfigChoice(value: 'xhigh', name: 'Extra High'),
];

HubRemoteConfigOption _stdOption([String current = 'high']) =>
    HubRemoteConfigOption(
      id: 'thought_level',
      name: 'Reasoning Effort',
      category: 'thought_level',
      currentValue: current,
      options: _stdChoices,
    );

List<Map<String, Object?>> _stdOptionJson(String current) =>
    <Map<String, Object?>>[
      <String, Object?>{
        'id': 'thought_level',
        'name': 'Reasoning Effort',
        'category': 'thought_level',
        'currentValue': current,
        'options': _stdChoices
            .map((c) => <String, Object?>{'value': c.value, 'name': c.name})
            .toList(growable: false),
      },
    ];

HubRemoteSession _sess(String id, String nodeId, String agentId) =>
    HubRemoteSession(
      id: id,
      nodeId: nodeId,
      title: id,
      agentId: agentId,
      status: 'idle',
    );

Map<String, Object?> _deltaJson(
  String sessionId,
  int seq,
  List<Map<String, Object?>> ops,
) => HubEnvelope(
  type: HubMessageType.sessionDelta,
  nodeId: kLocalPhoneNodeId,
  payload: <String, Object?>{
    'nodeId': kLocalPhoneNodeId,
    'sessionId': sessionId,
    'seq': seq,
    'ops': ops,
  },
).toJson();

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
        sessions: <HubRemoteSession>[
          _sess('local-s1', kLocalPhoneNodeId, 'codex'),
          _sess('local-s2', kLocalPhoneNodeId, 'claude'),
          _sess('local-no-effort', kLocalPhoneNodeId, 'plain'),
        ],
      );
      final remoteNode = HubNodeInfo(
        nodeId: 'node-desktop-1',
        name: 'Workstation',
        kind: 'desktop',
        platform: 'windows',
        online: true,
        activeSessionCount: 1,
        sessions: <HubRemoteSession>[
          _sess('desk-s99', 'node-desktop-1', 'codex'),
        ],
      );
      delegate = FakeMcpDelegate(
        localNode: localNode,
        allNodes: <HubNodeInfo>[localNode, remoteNode],
        localSessionRecords: <String, LocalSessionRecord>{
          'local-s1': LocalSessionRecord(sessionId: 'local-s1', agentId: 'codex', title: 'S1'),
          'local-s2': LocalSessionRecord(sessionId: 'local-s2', agentId: 'claude', title: 'S2'),
          'local-no-effort': LocalSessionRecord(sessionId: 'local-no-effort', agentId: 'plain', title: 'NoEffort'),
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
            _stdOption(),
          ];
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'reasoning_effort',
              name: 'Effort',
              currentValue: 'HIGH',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: 'off', name: 'Off'),
                HubRemoteConfigChoice(value: 'minimal', name: 'Minimal'),
                HubRemoteConfigChoice(value: 'balanced', name: 'Balanced'),
                HubRemoteConfigChoice(value: 'HIGH', name: 'High'),
                HubRemoteConfigChoice(value: 'max', name: 'Max'),
                HubRemoteConfigChoice(value: 'custom_budget_0', name: 'Disabled (0)'),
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

    tearDown(() async => server.close());

    test('schema & read-only query mode return filtered tiers without mutating', () async {
      final listResp = await postMcpRpc(
        port: server.port!,
        token: server.authTokenForTesting!,
        path: '/mcp',
        body: const <String, Object?>{'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
      );
      final tools = ((listResp['result']! as Map)['tools']! as List).cast<Map<Object?, Object?>>();
      final schema = (tools.firstWhere((t) => t['name'] == 'polyglot_set_reasoning_effort')['inputSchema']! as Map)
          .cast<String, Object?>();
      expect((schema['properties']! as Map).keys, containsAll(<String>['effort', 'sessionId', 'nodeId']));
      expect(schema['required'], isNull);

      final query = await _callEffortRpc(server, const <String, Object?>{});
      expect(_isToolError(query), isFalse);
      final body = _decodePayload(query);
      expect(body, containsPair('ok', true));
      expect(body, containsPair('sessionId', 'local-s1'));
      expect(body, containsPair('optionId', 'thought_level'));
      expect(body, containsPair('current', 'high'));
      expect(body['available'], <String>['low', 'medium', 'high', 'xhigh']);
      expect(body.containsKey('previous'), isFalse);
      expect(delegate.configOptionCalls, isEmpty);
    });

    test('maps canonical tiers, aliases, 4-tier numeric budgets & comma-formatted labels', () async {
      // High -> low, plus idempotent repeat write still dispatches to engine.
      final toLow = _decodePayload(await _callEffortRpc(server, const <String, Object?>{'effort': 'low'}));
      expect(toLow['previous'], 'high');
      expect(toLow['current'], 'low');
      expect(toLow['changed'], isTrue);
      final repeat = _decodePayload(await _callEffortRpc(server, const <String, Object?>{'effort': 'low'}));
      expect(repeat['changed'], isFalse);
      expect(delegate.configOptionCalls.length, 2);

      // Provider aliases + case preservation (`HIGH`).
      for (final (req, expected) in <(String, String)>[
        ('low', 'minimal'),
        ('medium', 'balanced'),
        ('xhigh', 'max'),
        ('high', 'HIGH'),
      ]) {
        final body = _decodePayload(
          await _callEffortRpc(server, <String, Object?>{'sessionId': 'local-s2', 'effort': req}),
        );
        expect(body['current'], expected);
      }

      // Uncategorized `thinking_budget` with mixed `-1`, 4 positive numeric budgets,
      // and thousands-separated labels ("Low (4,000 tokens)") that must NOT false-positive.
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'thinking_budget',
              name: 'Thinking Budget',
              currentValue: '16000',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: '0', name: '0 tokens'),
                HubRemoteConfigChoice(value: '-1', name: 'Auto'),
                HubRemoteConfigChoice(value: '1000', name: 'Minimal (1,000 tokens)'),
                HubRemoteConfigChoice(value: '4000', name: 'Low (4,000 tokens)'),
                HubRemoteConfigChoice(value: '16000', name: 'High (16,000 tokens)'),
                HubRemoteConfigChoice(value: '32000', name: 'Max (32,000 tokens)'),
              ],
            ),
          ];
      final numQuery = _decodePayload(
        await _callEffortRpc(server, const <String, Object?>{'sessionId': 'local-s2'}),
      );
      expect(numQuery['optionId'], 'thinking_budget');
      expect(numQuery['available'], <String>['-1', '1000', '4000', '16000', '32000']);
      for (final (req, expected) in <(String, String)>[
        ('low', '1000'),
        ('medium', '4000'),
        ('high', '16000'),
        ('xhigh', '32000'),
        ('-1', '-1'),
      ]) {
        expect(
          _decodePayload(
            await _callEffortRpc(server, <String, Object?>{'sessionId': 'local-s2', 'effort': req}),
          )['current'],
          expected,
        );
      }
    });

    test('enforces safe lower bound and fail-closed validation / error paths', () async {
      for (final forbidden in <Object?>[
        'none', 'NONE', 'off', 'disabled', '0', 'budget_0', 'no_thinking', 0, false,
      ]) {
        final resp = await _callEffortRpc(server, <String, Object?>{'effort': forbidden});
        expect(_isToolError(resp), isTrue, reason: 'Expected rejection for $forbidden');
        expect(_decodePayload(resp)['reason'], 'lower_bound_rejected');
      }
      // Provider-advertised disabling option matched by exact value is rejected.
      final advDisabling = await _callEffortRpc(
        server,
        const <String, Object?>{'sessionId': 'local-s2', 'effort': 'custom_budget_0'},
      );
      expect(_decodePayload(advDisabling)['reason'], 'lower_bound_rejected');

      // Unsupported provider, invalid tier, missing/unknown/conflicting IDs, nodeId=all.
      expect(
        _decodePayload(await _callEffortRpc(server, const <String, Object?>{'sessionId': 'local-no-effort'}))['reason'],
        'unsupported',
      );
      expect(
        _decodePayload(await _callEffortRpc(server, const <String, Object?>{'effort': 'warp_drive'}))['reason'],
        'invalid_effort',
      );
      expect(_isToolError(await _callEffortRpc(server, const <String, Object?>{'effort': 'low'}, path: '/mcp')), isTrue);
      expect(
        _isToolError(await _callEffortRpc(server, const <String, Object?>{'nodeId': kLocalPhoneNodeId, 'sessionId': 'ghost', 'effort': 'low'})),
        isTrue,
      );
      expect(
        _isToolError(await _callEffortRpc(server, const <String, Object?>{'id': 'desk-s99', 'sessionId': 'local-s1', 'effort': 'low'})),
        isTrue,
      );
      expect(
        _isToolError(await _callEffortRpc(server, const <String, Object?>{'nodeId': 'all', 'sessionId': 'local-s1', 'effort': 'low'})),
        isTrue,
      );
      expect(delegate.configOptionCalls, isEmpty);
      expect(delegate.forwardedRemoteCalls, isEmpty);

      // Explicit null `id` alongside valid `sessionId` is treated as omitted.
      final nullIdOk = await _callEffortRpc(
        server,
        const <String, Object?>{'sessionId': 'local-s1', 'id': null, 'effort': 'low'},
      );
      expect(_isToolError(nullIdOk), isFalse);

      // Downstream write failure surfaces cleanly as tool error.
      delegate.setSessionConfigHandler =
          ({required String nodeId, required String sessionId, required String configId, required String value}) =>
              Future<void>.error(StateError('engine write failed'));
      final writeErr = await _callEffortRpc(server, const <String, Object?>{'effort': 'medium'});
      expect(_isToolError(writeErr), isTrue);
      expect(_decodePayload(writeErr)['error'], contains('engine write failed'));
    });

    test('routes remote nodes, blocks inbound node.mcp.call bounce, and falls back on legacy unknown_tool', () async {
      // Explicit remote nodeId forwards with `nodeId` stripped; omitted nodeId auto-routes.
      final explicit = _decodePayload(
        await _callEffortRpc(server, const <String, Object?>{'nodeId': 'node-desktop-1', 'sessionId': 'desk-s99', 'effort': 'low'}),
      );
      expect(explicit['forwardedTo'], 'node-desktop-1');
      expect(delegate.forwardedRemoteCalls.single.args.containsKey('nodeId'), isFalse);

      final auto = _decodePayload(
        await _callEffortRpc(server, const <String, Object?>{'sessionId': 'desk-s99', 'effort': 'medium'}),
      );
      expect(auto['forwardedTo'], 'node-desktop-1');
      expect(delegate.forwardedRemoteCalls.length, 2);

      // Inbound `node.mcp.call` executes locally and NEVER bounces back over Relay.
      final inboundOk = await server.executeRemoteMcpTool(
        toolName: 'polyglot_set_reasoning_effort',
        args: const <String, Object?>{'sessionId': 'local-s1', 'effort': 'low'},
      );
      expect(inboundOk?.statusCode, HttpStatus.ok);
      expect(inboundOk?.body['current'], 'low');

      final inboundNoBounce = await server.executeRemoteMcpTool(
        toolName: 'polyglot_set_reasoning_effort',
        args: const <String, Object?>{'sessionId': 'desk-s99', 'effort': 'low'},
      );
      expect(inboundNoBounce?.statusCode, HttpStatus.notFound);
      expect(delegate.forwardedRemoteCalls.length, 2);

      // Legacy remote returning structured `code: 'unknown_tool'` falls back over Relay.
      delegate.sessionConfigOptions['node-desktop-1::desk-s99'] = <HubRemoteConfigOption>[_stdOption('high')];
      delegate.remoteMcpHandler = (_, _, _, _) async => const PdaMcpToolResult(
        statusCode: HttpStatus.badGateway,
        body: <String, Object?>{'ok': false, 'code': 'unknown_tool', 'error': 'Peer rejected tool.'},
      );
      final fbSet = _decodePayload(
        await _callEffortRpc(server, const <String, Object?>{'nodeId': 'node-desktop-1', 'sessionId': 'desk-s99', 'effort': 'low'}),
      );
      expect(fbSet['previous'], 'high');
      expect(fbSet['current'], 'low');
      expect(delegate.configOptionCalls.last.nodeId, 'node-desktop-1');

      expect(
        _decodePayload(
          await _callEffortRpc(server, const <String, Object?>{'nodeId': 'node-desktop-1', 'sessionId': 'desk-s99', 'effort': 'off'}),
        )['reason'],
        'lower_bound_rejected',
      );
      expect(
        _isToolError(
          await _callEffortRpc(server, const <String, Object?>{'nodeId': 'node-desktop-1', 'sessionId': 'desk-ghost', 'effort': 'low'}),
        ),
        isTrue,
      );
    });
  });

  group('PdaController LWW, ack-before-delta, in-flight race & cold-cache dispatch', () {
    test('preserves LWW across streaming deltas, in-flight deltas, out-of-order acks, cold cache & UI writes', () async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_td003_lww_');
      addTearDown(() {
        try {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        } on FileSystemException catch (_) {}
      });

      final sent = <HubEnvelope>[];
      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      var autoAck = true;
      var seq = 1;
      final pendingAcks = <String>[];

      void emitAck(String correlationId) => events.add(
        HubEnvelope(
          type: HubMessageType.ack,
          nodeId: kLocalPhoneNodeId,
          correlationId: correlationId,
          payload: const <String, Object?>{'ok': true},
        ).toJson(),
      );

      void emitConfigDelta(String sid, String value) {
        seq += 1;
        events.add(
          _deltaJson(sid, seq, <Map<String, Object?>>[
            <String, Object?>{'op': 'config_options_replace', 'configOptions': _stdOptionJson(value)},
          ]),
        );
      }

      final localAcpd = LocalAcpdService(
        supportDirProvider: () async => tmpDir,
        nativeLibDirProvider: () async => '',
        testEnvelopeSender: (env) {
          sent.add(env);
          if (env.type == HubMessageType.sessionConfigSet) {
            if (autoAck) {
              emitAck(env.id);
            } else {
              pendingAcks.add(env.id);
            }
          }
        },
        testEngineEvents: events.stream,
        initialLocalNode: HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
          activeSessionCount: 2,
          agents: <HubRemoteAgent>[
            HubRemoteAgent(id: 'codex', name: 'Codex', configOptions: <HubRemoteConfigOption>[_stdOption('high')]),
          ],
          sessions: <HubRemoteSession>[
            _sess('local-lww-1', kLocalPhoneNodeId, 'codex'),
            _sess('local-cold-2', kLocalPhoneNodeId, 'codex'),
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
      final mcp = controller.mcpServerForTesting;
      await mcp.ensureStarted();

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
              'title': 'LWW',
              'agentId': 'codex',
              'status': 'idle',
            },
            'configOptions': _stdOptionJson('high'),
            'entries': const <Object?>[],
          },
        ),
      );

      Future<Map<String, Object?>> call(String sid, Map<String, Object?> args) async =>
          _decodePayload(await _callEffortRpc(mcp, args, path: '/mcp/$sid'));

      // 1. Ack-before-delta: unrelated mid-turn streaming delta must NOT evict overlay.
      expect((await call('local-lww-1', const <String, Object?>{'effort': 'low'}))['current'], 'low');
      seq += 1;
      events.add(
        _deltaJson('local-lww-1', seq, const <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{'id': 'e1', 'type': 'assistant_message', 'text': '...', 'isStreaming': true},
          },
        ]),
      );
      await Future<void>.microtask(() {});
      expect((await call('local-lww-1', const <String, Object?>{}))['current'], 'low');

      // 2. Pre-delta UI write shares exact LWW overlay with MCP; authoritative delta supersedes it.
      await controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'xhigh',
      );
      expect((await call('local-lww-1', const <String, Object?>{}))['current'], 'xhigh');
      emitConfigDelta('local-lww-1', 'medium');
      await Future<void>.microtask(() {});
      expect((await call('local-lww-1', const <String, Object?>{}))['current'], 'medium');

      // 3. In-flight authoritative delta arriving before stale ack must NOT be masked by late ack.
      autoAck = false;
      final staleWrite = controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'low',
      );
      await Future<void>.microtask(() {});
      emitConfigDelta('local-lww-1', 'xhigh');
      await Future<void>.microtask(() {});
      emitAck(pendingAcks.removeAt(0));
      await staleWrite;
      expect((await call('local-lww-1', const <String, Object?>{}))['current'], 'xhigh');

      // 4. Out-of-order concurrent acks: older write A acking after newer write B never overwrites B.
      final writeA = controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'low',
      );
      final writeB = controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'medium',
      );
      await Future<void>.microtask(() {});
      final corrA = pendingAcks.removeAt(0);
      final corrB = pendingAcks.removeAt(0);
      emitAck(corrB);
      await writeB;
      emitAck(corrA);
      await writeA;
      expect((await call('local-lww-1', const <String, Object?>{}))['current'], 'medium');

      // 5. Cold unsubscribed session (agent cache at `high`): explicit `high` still dispatches
      // `session.config.set`, and consecutive cold writes keep read-your-own-writes.
      autoAck = true;
      await call('local-cold-2', const <String, Object?>{'effort': 'high'});
      expect(
        sent.where((e) => e.type == HubMessageType.sessionConfigSet && e.payload['sessionId'] == 'local-cold-2').length,
        1,
      );
      expect((await call('local-cold-2', const <String, Object?>{'effort': 'low'}))['current'], 'low');
      final coldMed = await call('local-cold-2', const <String, Object?>{'effort': 'medium'});
      expect(coldMed['previous'], 'low');
      expect(coldMed['current'], 'medium');
    });
  });
}
