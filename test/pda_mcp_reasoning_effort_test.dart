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

Map<String, Object?> _decodePayload(Map<String, Object?> rpcResponse) {
  final result = (rpcResponse['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = result['content']! as List<Object?>;
  final text = (content.first! as Map<Object?, Object?>)['text']! as String;
  return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
}

bool _isToolError(Map<String, Object?> rpcResponse) =>
    ((rpcResponse['result']! as Map<Object?, Object?>)['isError']) == true;

HubRemoteConfigOption _standardThoughtOption({String currentValue = 'high'}) =>
    HubRemoteConfigOption(
      id: 'thought_level',
      name: 'Reasoning Effort',
      category: 'thought_level',
      currentValue: currentValue,
      options: const <HubRemoteConfigChoice>[
        HubRemoteConfigChoice(value: 'none', name: 'None'),
        HubRemoteConfigChoice(value: 'low', name: 'Low'),
        HubRemoteConfigChoice(value: 'medium', name: 'Medium'),
        HubRemoteConfigChoice(value: 'high', name: 'High'),
        HubRemoteConfigChoice(value: 'xhigh', name: 'Extra High'),
      ],
    );

List<Map<String, Object?>> _standardThoughtJson(String value) =>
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

HubRemoteSession _session(String id, String nodeId, String agentId) =>
    HubRemoteSession(
      id: id,
      nodeId: nodeId,
      title: id,
      agentId: agentId,
      status: 'idle',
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
        sessions: <HubRemoteSession>[
          _session('local-s1', kLocalPhoneNodeId, 'codex'),
          _session('local-s2', kLocalPhoneNodeId, 'claude'),
          _session('local-no-effort', kLocalPhoneNodeId, 'plain'),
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
          _session('desk-s99', 'node-desktop-1', 'codex'),
        ],
      );

      delegate = FakeMcpDelegate(
        localNode: localNode,
        allNodes: <HubNodeInfo>[localNode, remoteNode],
        localSessionRecords: <String, LocalSessionRecord>{
          'local-s1': LocalSessionRecord(
            sessionId: 'local-s1',
            agentId: 'codex',
            title: 'Standard',
          ),
          'local-s2': LocalSessionRecord(
            sessionId: 'local-s2',
            agentId: 'claude',
            title: 'Aliases',
          ),
          'local-no-effort': LocalSessionRecord(
            sessionId: 'local-no-effort',
            agentId: 'plain',
            title: 'Plain',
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

    tearDown(() async => server.close());

    Future<Map<String, Object?>> callEffort(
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

    test('schema & read-only query mode return filtered tiers without mutating', () async {
      final listResp = await postMcpRpc(
        port: server.port!,
        token: server.authTokenForTesting!,
        path: '/mcp',
        body: const <String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        },
      );
      final tools = ((listResp['result']! as Map)['tools']! as List)
          .cast<Map<Object?, Object?>>();
      final schema = (tools.firstWhere(
        (t) => t['name'] == 'polyglot_set_reasoning_effort',
      )['inputSchema']! as Map).cast<String, Object?>();
      expect(
        (schema['properties']! as Map).keys,
        containsAll(<String>['effort', 'sessionId', 'nodeId']),
      );
      expect(schema['required'], isNull);

      final query = await callEffort(const <String, Object?>{});
      expect(_isToolError(query), isFalse);
      final body = _decodePayload(query);
      expect(body['ok'], isTrue);
      expect(body['sessionId'], 'local-s1');
      expect(body['optionId'], 'thought_level');
      expect(body['current'], 'high');
      expect(body['available'], <String>['low', 'medium', 'high', 'xhigh']);
      expect(body.containsKey('previous'), isFalse);
      expect(delegate.configOptionCalls, isEmpty);
    });

    test('maps canonical tiers, aliases, uncategorized thinking_budget & mixed auto/numeric values', () async {
      // Transition high -> low and idempotent repeat write (still dispatches
      // to live engine so cached/stale options cannot silently no-op).
      final toLow = _decodePayload(
        await callEffort(const <String, Object?>{'effort': 'low'}),
      );
      expect(toLow['previous'], 'high');
      expect(toLow['current'], 'low');
      expect(toLow['changed'], isTrue);

      final repeatLow = _decodePayload(
        await callEffort(const <String, Object?>{'effort': 'low'}),
      );
      expect(repeatLow['previous'], 'low');
      expect(repeatLow['current'], 'low');
      expect(repeatLow['changed'], isFalse);
      expect(delegate.configOptionCalls.length, 2);

      // Provider aliases + case preservation (`HIGH`).
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'low',
          }),
        )['current'],
        'minimal',
      );
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'medium',
          }),
        )['current'],
        'balanced',
      );
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'xhigh',
          }),
        )['current'],
        'max',
      );
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'high',
          }),
        )['current'],
        'HIGH',
      );

      // Uncategorized `thinking_budget` with mixed `-1` (Auto) + 4 positive numeric budgets
      // ensures all 4 canonical tiers map cleanly without medium/high collision.
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'thinking_budget',
              name: 'Thinking Budget',
              currentValue: '16384',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: '0', name: 'Off'),
                HubRemoteConfigChoice(value: '-1', name: 'Auto'),
                HubRemoteConfigChoice(value: '1024', name: '1k'),
                HubRemoteConfigChoice(value: '4096', name: '4k'),
                HubRemoteConfigChoice(value: '16384', name: '16k'),
                HubRemoteConfigChoice(value: '32768', name: '32k'),
              ],
            ),
          ];
      final numLow = _decodePayload(
        await callEffort(const <String, Object?>{
          'sessionId': 'local-s2',
          'effort': 'low',
        }),
      );
      expect(numLow['optionId'], 'thinking_budget');
      expect(numLow['current'], '1024');
      expect(numLow['available'], <String>['-1', '1024', '4096', '16384', '32768']);
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'medium',
          }),
        )['current'],
        '4096',
      );
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'high',
          }),
        )['current'],
        '16384',
      );
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'xhigh',
          }),
        )['current'],
        '32768',
      );

      final numAuto = _decodePayload(
        await callEffort(const <String, Object?>{
          'sessionId': 'local-s2',
          'effort': '-1',
        }),
      );
      expect(numAuto['current'], '-1');

      // Stacked provider prefixes (e.g. `reasoning_effort_high`) match canonical tiers.
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'thought_level',
              name: 'Effort',
              category: 'thought_level',
              currentValue: 'reasoning_effort_low',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: 'reasoning_effort_low', name: 'Low'),
                HubRemoteConfigChoice(value: 'reasoning_effort_high', name: 'High'),
              ],
            ),
          ];
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-s2',
            'effort': 'high',
          }),
        )['current'],
        'reasoning_effort_high',
      );
    });

    test('enforces safe lower bound without falsely rejecting hyphenated English labels', () async {
      for (final forbidden in <Object?>[
        'none',
        'NONE',
        'off',
        'disabled',
        '0',
        '0k',
        'budget_0',
        '0_budget',
        'zero_budget',
        'zero_thinking',
        'disable_thinking',
        'no_think',
        'nothink',
        'thinking_budget_0',
        0,
        false,
      ]) {
        final resp = await callEffort(<String, Object?>{'effort': forbidden});
        expect(_isToolError(resp), isTrue, reason: 'Expected rejection for $forbidden');
        expect(_decodePayload(resp)['reason'], 'lower_bound_rejected');
      }

      // Provider-advertised disabling value matched by exact value is rejected.
      final providerDisabling = await callEffort(const <String, Object?>{
        'sessionId': 'local-s2',
        'effort': 'custom_budget_0',
      });
      expect(_isToolError(providerDisabling), isTrue);
      expect(
        _decodePayload(providerDisabling)['reason'],
        'lower_bound_rejected',
      );
      expect(delegate.configOptionCalls, isEmpty);

      // Hyphenated English labels like "Low · Trade-off" or "One-off" remain allowed.
      delegate.sessionConfigOptions['$kLocalPhoneNodeId::local-s2'] =
          const <HubRemoteConfigOption>[
            HubRemoteConfigOption(
              id: 'thought_level',
              name: 'Reasoning',
              category: 'thought_level',
              currentValue: 'balanced',
              options: <HubRemoteConfigChoice>[
                HubRemoteConfigChoice(value: 'low_tradeoff', name: 'Low · Trade-off'),
                HubRemoteConfigChoice(value: 'one_off_burst', name: 'One-off'),
                HubRemoteConfigChoice(value: 'balanced', name: 'Balanced'),
              ],
            ),
          ];
      final query = _decodePayload(
        await callEffort(const <String, Object?>{'sessionId': 'local-s2'}),
      );
      expect(
        query['available'],
        <String>['low_tradeoff', 'one_off_burst', 'balanced'],
      );
      final selectTradeoff = await callEffort(const <String, Object?>{
        'sessionId': 'local-s2',
        'effort': 'low_tradeoff',
      });
      expect(_isToolError(selectTradeoff), isFalse);
      expect(_decodePayload(selectTradeoff)['current'], 'low_tradeoff');
    });

    test('fails closed on unsupported, invalid_effort, conflicting ids, nodeId=all & write exceptions', () async {
      // Unsupported provider (query & set).
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{'sessionId': 'local-no-effort'}),
        )['reason'],
        'unsupported',
      );
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'local-no-effort',
            'effort': 'low',
          }),
        )['reason'],
        'unsupported',
      );

      // Invalid effort value.
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{'effort': 'warp_drive'}),
        )['reason'],
        'invalid_effort',
      );

      // Missing sessionId without caller context & unknown local / caller IDs.
      expect(
        _isToolError(
          await callEffort(const <String, Object?>{'effort': 'low'}, path: '/mcp'),
        ),
        isTrue,
      );
      expect(
        _isToolError(
          await callEffort(const <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': 'ghost-404',
            'effort': 'low',
          }),
        ),
        isTrue,
      );
      expect(
        _isToolError(
          await callEffort(
            const <String, Object?>{'effort': 'low'},
            path: '/mcp/desk-unknown-999',
          ),
        ),
        isTrue,
      );

      // Conflicting `id` vs `sessionId` fails closed without auto-routing remote.
      final conflict = await callEffort(const <String, Object?>{
        'id': 'desk-s99',
        'sessionId': 'local-s1',
        'effort': 'low',
      });
      expect(_isToolError(conflict), isTrue);
      expect(delegate.forwardedRemoteCalls, isEmpty);

      // `nodeId="all"` is rejected on session-scoped tools.
      final fanout = await callEffort(const <String, Object?>{
        'nodeId': 'all',
        'sessionId': 'local-s1',
        'effort': 'low',
      });
      expect(_isToolError(fanout), isTrue);
      expect(delegate.forwardedRemoteCalls, isEmpty);

      // Downstream `setSessionConfigOption` exception surfaces cleanly as tool error.
      delegate.setSessionConfigHandler =
          ({
            required String nodeId,
            required String sessionId,
            required String configId,
            required String value,
          }) => Future<void>.error(StateError('engine write failed'));
      final writeErr = await callEffort(
        const <String, Object?>{'effort': 'low'},
      );
      expect(_isToolError(writeErr), isTrue);
      expect(_decodePayload(writeErr)['error'], contains('engine write failed'));
    });

    test('routes remote nodes, prevents inbound node.mcp.call bounce, and supports legacy Relay fallback', () async {
      // 1. Explicit remote nodeId forwards with `nodeId` stripped.
      final explicitRemote = _decodePayload(
        await callEffort(const <String, Object?>{
          'nodeId': 'node-desktop-1',
          'sessionId': 'desk-s99',
          'effort': 'low',
        }),
      );
      expect(explicitRemote['forwardedTo'], 'node-desktop-1');
      expect(
        delegate.forwardedRemoteCalls.single.args.containsKey('nodeId'),
        isFalse,
      );

      // 2. Omitted nodeId with remote sessionId auto-routes to Desktop.
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'sessionId': 'desk-s99',
            'effort': 'medium',
          }),
        )['forwardedTo'],
        'node-desktop-1',
      );
      expect(delegate.forwardedRemoteCalls.length, 2);

      // 3. Inbound `node.mcp.call` (`executeRemoteMcpTool`) executes locally and
      // NEVER bounces back over Relay even for a remote sessionId.
      final inboundOk = await server.executeRemoteMcpTool(
        toolName: 'polyglot_set_reasoning_effort',
        args: const <String, Object?>{'sessionId': 'local-s1', 'effort': 'low'},
      );
      expect(inboundOk, isNotNull);
      expect(inboundOk!.statusCode, HttpStatus.ok);
      expect(inboundOk.body['current'], 'low');

      final inboundNoBounce = await server.executeRemoteMcpTool(
        toolName: 'polyglot_set_reasoning_effort',
        args: const <String, Object?>{'sessionId': 'desk-s99', 'effort': 'low'},
      );
      expect(inboundNoBounce, isNotNull);
      expect(inboundNoBounce!.statusCode, HttpStatus.notFound);
      expect(delegate.forwardedRemoteCalls.length, 2);

      // 4. Legacy remote returning structured code `unknown_tool` (even with
      // custom error message text) falls back to Relay session.config.set.
      delegate.sessionConfigOptions['node-desktop-1::desk-s99'] =
          <HubRemoteConfigOption>[_standardThoughtOption(currentValue: 'high')];
      delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
          const PdaMcpToolResult(
            statusCode: HttpStatus.badGateway,
            body: <String, Object?>{
              'ok': false,
              'code': 'unknown_tool',
              'error': 'Peer node rejected tool.',
            },
          );

      final fbSet = _decodePayload(
        await callEffort(const <String, Object?>{
          'nodeId': 'node-desktop-1',
          'sessionId': 'desk-s99',
          'effort': 'low',
        }),
      );
      expect(fbSet['ok'], isTrue);
      expect(fbSet['previous'], 'high');
      expect(fbSet['current'], 'low');
      expect(delegate.configOptionCalls.last.nodeId, 'node-desktop-1');

      // Remote fallback enforces lower bound and returns 404 for unknown remote session.
      expect(
        _decodePayload(
          await callEffort(const <String, Object?>{
            'nodeId': 'node-desktop-1',
            'sessionId': 'desk-s99',
            'effort': 'off',
          }),
        )['reason'],
        'lower_bound_rejected',
      );
      final fbNotFound = await callEffort(const <String, Object?>{
        'nodeId': 'node-desktop-1',
        'sessionId': 'desk-ghost-404',
        'effort': 'low',
      });
      expect(_isToolError(fbNotFound), isTrue);
      expect(_decodePayload(fbNotFound)['error'], contains('not found'));
    });
  });

  group('PdaController LWW, ack-before-delta & cold-cache dispatch', () {
    test('handles ack-before-delta consecutive writes, cold agent cache, and UI/MCP LWW', () async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_td003_lww_');
      addTearDown(() async {
        try {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        } on FileSystemException catch (_) {
          // Best-effort cleanup when async session-store flush holds a brief Windows handle.
        }
      });

      final sent = <HubEnvelope>[];
      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      var emitDeltaOnConfigSet = false;
      var seq = 1;

      void emitDelta(String sessionId, String value) {
        seq += 1;
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'nodeId': kLocalPhoneNodeId,
              'sessionId': sessionId,
              'seq': seq,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'config_options_replace',
                  'configOptions': _standardThoughtJson(value),
                },
              ],
            },
          ).toJson(),
        );
      }

      final localAcpd = LocalAcpdService(
        supportDirProvider: () async => tmpDir,
        nativeLibDirProvider: () async => '',
        testEnvelopeSender: (env) {
          sent.add(env);
          if (env.type == HubMessageType.sessionConfigSet) {
            final sid = env.payload['sessionId']! as String;
            final val = env.payload['value']! as String;
            if (emitDeltaOnConfigSet) emitDelta(sid, val);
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
        initialLocalNode: HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
          activeSessionCount: 2,
          agents: <HubRemoteAgent>[
            HubRemoteAgent(
              id: 'codex',
              name: 'Codex',
              configOptions: <HubRemoteConfigOption>[
                _standardThoughtOption(currentValue: 'high'),
              ],
            ),
          ],
          sessions: <HubRemoteSession>[
            _session('local-lww-1', kLocalPhoneNodeId, 'codex'),
            _session('local-cold-2', kLocalPhoneNodeId, 'codex'),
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

      // Seed live mirror snapshot on `local-lww-1` at `high` (also populates
      // agent-level `codex` config cache used by unsubscribed `local-cold-2`).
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
            'configOptions': _standardThoughtJson('high'),
            'entries': const <Object?>[],
          },
        ),
      );

      final mcp = controller.mcpServerForTesting;
      Future<Map<String, Object?>> callMcp(
        String sessionId,
        Map<String, Object?> args,
      ) => postMcpRpc(
        port: mcp.port!,
        token: mcp.authTokenForTesting!,
        path: '/mcp/$sessionId',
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

      // 1. Ack-before-delta consecutive writes on `local-lww-1` (no delta yet):
      // unrelated streaming deltas (entry_append / text_append) advance lastSeq
      // WITHOUT evicting the ack overlay; authoritative config_options_replace
      // expires it immediately.
      final toLow = _decodePayload(
        await callMcp('local-lww-1', const <String, Object?>{'effort': 'low'}),
      );
      expect(toLow['previous'], 'high');
      expect(toLow['current'], 'low');

      // Inject unrelated mid-turn streaming delta advancing mirror.lastSeq.
      seq += 1;
      events.add(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessionId': 'local-lww-1',
            'seq': seq,
            'ops': const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'e-midturn-1',
                  'type': 'assistant_message',
                  'text': 'streaming...',
                  'isStreaming': true,
                },
              },
            ],
          },
        ).toJson(),
      );
      await Future<void>.microtask(() {});

      final preDeltaQuery = _decodePayload(
        await callMcp('local-lww-1', const <String, Object?>{}),
      );
      expect(preDeltaQuery['current'], 'low');

      // Pre-delta LWW interleaving: UI `setSessionConfig` immediately updates
      // the shared overlay before any `config_options_replace` arrives.
      await controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'xhigh',
      );
      expect(
        _decodePayload(
          await callMcp('local-lww-1', const <String, Object?>{}),
        )['current'],
        'xhigh',
      );

      final toHigh = _decodePayload(
        await callMcp('local-lww-1', const <String, Object?>{'effort': 'high'}),
      );
      expect(toHigh['previous'], 'xhigh');
      expect(toHigh['current'], 'high');
      expect(toHigh['changed'], isTrue);

      // Incoming authoritative delta supersedes any ack overlay immediately.
      emitDelta('local-lww-1', 'medium');
      await Future<void>.microtask(() {});
      expect(
        _decodePayload(
          await callMcp('local-lww-1', const <String, Object?>{}),
        )['current'],
        'medium',
      );

      // 2. Cold/unsubscribed `local-cold-2` (resolved via agent cache at `high`):
      // explicit `effort: 'high'` STILL dispatches `session.config.set`, and
      // consecutive cold writes `low -> medium` keep accurate read-your-writes.
      final coldHigh = _decodePayload(
        await callMcp('local-cold-2', const <String, Object?>{'effort': 'high'}),
      );
      expect(coldHigh['current'], 'high');
      expect(
        sent.where(
          (e) =>
              e.type == HubMessageType.sessionConfigSet &&
              e.payload['sessionId'] == 'local-cold-2',
        ).length,
        1,
      );
      expect(
        _decodePayload(
          await callMcp('local-cold-2', const <String, Object?>{'effort': 'low'}),
        )['current'],
        'low',
      );
      final coldMed = _decodePayload(
        await callMcp('local-cold-2', const <String, Object?>{'effort': 'medium'}),
      );
      expect(coldMed['previous'], 'low');
      expect(coldMed['current'], 'medium');

      // 3. Shared LWW between UI `setSessionConfig` and agent MCP calls.
      emitDeltaOnConfigSet = true;
      await controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-lww-1',
        configId: 'thought_level',
        value: 'low',
      );
      await Future<void>.microtask(() {});
      final agentBack = _decodePayload(
        await callMcp('local-lww-1', const <String, Object?>{'effort': 'xhigh'}),
      );
      expect(agentBack['previous'], 'low');
      expect(agentBack['current'], 'xhigh');
    });
  });
}
