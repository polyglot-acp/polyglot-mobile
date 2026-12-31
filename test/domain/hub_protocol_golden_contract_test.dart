import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/knowledge/pda_mcp_taxonomy_handler.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_inventory_projector.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_branches.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_result.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/sheets/branch_fanout_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_mcp_delegate.dart';

Map<String, dynamic> _loadGoldenFixture() {
  final file = File(p.join('test', 'fixtures', 'hub_protocol_v1_golden.json'));
  if (!file.existsSync()) {
    throw StateError('Missing golden fixture at ${file.path}');
  }
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

HubEnvelope _goldenCase(Map<String, dynamic> fixture, String name) {
  final cases = fixture['cases'] as Map<String, dynamic>;
  final raw = cases[name] as Map<String, dynamic>?;
  expect(raw, isNotNull, reason: 'Golden case "$name" not found');
  return HubEnvelope.fromJson(raw!.cast<String, Object?>());
}

final class _FakePermanentRejectSyncPort implements KnowledgeSyncPort {
  _FakePermanentRejectSyncPort(this.conflictCode);

  final String conflictCode;
  int commitAttempts = 0;

  @override
  Future<KnowledgeCommitResult> commitPatch({
    required String authorityNodeId,
    required CurationPatch patch,
  }) async {
    commitAttempts++;
    return KnowledgeCommitResult(
      ok: false,
      rev: 0,
      conflictCode: conflictCode,
      error: 'Permanent rejection: $conflictCode',
    );
  }

  @override
  Future<({int currentRev, List<CurationPatch> patches, bool requiresSnapshot})>
  fetchPatches({
    required String authorityNodeId,
    required int afterRev,
    int limit = 200,
  }) async => (
    currentRev: 0,
    patches: const <CurationPatch>[],
    requiresSnapshot: false,
  );

  @override
  Future<KnowledgeSnapshot> fetchSnapshot({
    required String authorityNodeId,
    bool includeArchived = true,
    bool includePruned = true,
  }) async => KnowledgeSnapshot(
    authorityNodeId: authorityNodeId,
    rev: 0,
    generatedAtMs: 1700000000000,
  );
}

void main() {
  group('P0-4 & P0-5: Golden Hub Protocol v1 & HubDeltaOpKind contracts', () {
    final fixture = _loadGoldenFixture();
    final cases = fixture['cases'] as Map<String, dynamic>;

    test(
      'every golden envelope parses cleanly and every delta op is canonical HubDeltaOpKind',
      () {
        expect(cases, isNotEmpty);
        var deltaCaseCount = 0;
        var deltaOpCount = 0;
        for (final entry in cases.entries) {
          final raw = (entry.value as Map<String, dynamic>)
              .cast<String, Object?>();
          final env = HubEnvelope.fromJson(raw);
          expect(env.version, 1, reason: 'case ${entry.key}');
          expect(env.id, isNotEmpty, reason: 'case ${entry.key}');
          expect(env.type, isNotEmpty, reason: 'case ${entry.key}');
          if (env.type == HubMessageType.sessionDelta) {
            deltaCaseCount++;
            final ops = env.payload['ops'] as List<Object?>? ?? const [];
            for (final rawOp in ops) {
              final opName = (rawOp as Map<Object?, Object?>)['op'] as String?;
              expect(
                HubDeltaOpKind.tryParse(opName),
                isNotNull,
                reason:
                    'Golden delta op "$opName" in case "${entry.key}" must be in HubDeltaOpKind',
              );
              deltaOpCount++;
            }
          }
        }
        expect(deltaCaseCount, greaterThanOrEqualTo(5));
        expect(deltaOpCount, greaterThan(0));
      },
    );

    test(
      'LocalSessionStore and PdaSessionMirrorStore ingest golden snapshot and delta frames',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_golden_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final store = LocalSessionStore(
          sessionsDir: tmp.path,
          flushDebounce: Duration.zero,
        );
        addTearDown(store.dispose);

        final mirrorStore = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirrorStore.dispose);

        final snapEnv = _goldenCase(fixture, 'session_snapshot_active');
        store.ingestEnvelope(snapEnv);
        mirrorStore.handleSessionSnapshot(snapEnv);

        final rec = store.records['sess-golden-1'];
        expect(rec, isNotNull);
        expect(rec!.entries.length, 4);
        expect(rec.queuedPrompts.length, 1);

        final mirror = mirrorStore.mirrorFor('node-desktop-1', 'sess-golden-1');
        expect(mirror, isNotNull);
        expect(mirror!.entries.length, 4);

        var nextSeq = 13;
        for (final deltaName in const <String>[
          'session_delta_queue_replace',
          'session_delta_settlement',
          'session_delta_v2_convergence_and_reset',
          'session_delta_landed_trace_snapshot',
          'session_delta_compaction_and_usage',
          'session_delta_child_completion',
        ]) {
          final rawDelta = _goldenCase(fixture, deltaName);
          // Re-sequence independent golden delta vectors monotonically so
          // PdaSessionMirrorStore applies every frame instead of dropping on
          // artificial seq gaps (14 -> 22 -> 23 -> 210).
          final expectedSeq = nextSeq++;
          final payload = Map<String, Object?>.of(rawDelta.payload)
            ..['seq'] = expectedSeq;
          final deltaEnv = HubEnvelope(
            version: rawDelta.version,
            id: rawDelta.id,
            type: rawDelta.type,
            timestamp: rawDelta.timestamp,
            nodeId: rawDelta.nodeId,
            correlationId: rawDelta.correlationId,
            payload: payload,
          );
          store.ingestEnvelope(deltaEnv);
          mirrorStore.handleSessionDelta(deltaEnv);
          expect(
            mirrorStore.isAwaitingResync('node-desktop-1', 'sess-golden-1'),
            isFalse,
            reason: '$deltaName must apply cleanly without triggering resync',
          );
          expect(
            mirrorStore.mirrorFor('node-desktop-1', 'sess-golden-1')!.lastSeq,
            expectedSeq,
            reason: '$deltaName must advance mirror lastSeq to $expectedSeq',
          );
        }

        // Verify concrete reducer outcomes from all 6 golden deltas.
        final settledMirror = mirrorStore.mirrorFor(
          'node-desktop-1',
          'sess-golden-1',
        )!;
        expect(settledMirror.lastSeq, 18);
        expect(settledMirror.entries.any((e) => e.isStreaming), isFalse);
        final settledRt = mirrorStore.runtimeStateFor(
          'node-desktop-1',
          'sess-golden-1',
        );
        expect(settledRt.queuedPrompts.length, 2);
        expect(settledRt.queuedPrompts[1].id, 'q-3');
        expect(settledRt.queuedPrompts[1].sourceSessionId, 'child-golden-1');
        expect(settledRt.queuedPrompts[1].sourceSessionTitle, 'Benchmark Worker');
        expect(settledRt.queuedPrompts[1].isChildCompletionNotification, isTrue);
        expect(
          mirrorStore
              .sideBranchesFor('node-desktop-1', 'sess-golden-1')
              .any((b) => b.branchId == 'br-agy-1'),
          isTrue,
        );
        expect(
          settledMirror.entries.any((e) => e.id == 'land_trace_1'),
          isTrue,
        );
        expect(
          settledMirror.entries.any((e) => e.id == 'compact_1'),
          isTrue,
        );
        expect(settledRt.compactionInProgress, isFalse);

        // Verify persisted `child_completion` entries from `session_delta_child_completion`.
        final cc1 = mirrorStore.childCompletionForEntry(
          'node-desktop-1',
          'sess-golden-1',
          'child_completion_1',
        );
        expect(cc1, isNotNull);
        expect(cc1!.childSessionId, 'sess-child-99');
        expect(cc1.childTitle, 'Integration Audit Worker');
        expect(cc1.sourceNodeId, 'node-worker-2');
        expect(cc1.status, 'completed');
        expect(
          cc1.summary,
          'All 14 integration checks passed with zero regressions.',
        );
        expect(cc1.error, isNull);

        final cc2 = mirrorStore.childCompletionForEntry(
          'node-desktop-1',
          'sess-golden-1',
          'child_completion_2',
        );
        expect(cc2, isNotNull);
        expect(cc2!.childSessionId, 'sess-child-100');
        expect(cc2.childTitle, 'Acme Utils CI Audit');
        expect(cc2.sourceNodeId, 'node-worker-2');
        expect(cc2.status, 'failed');
        expect(cc2.summary, isNull);
        expect(
          cc2.error,
          'Build failed: missing lockfile entry for acme-utils.',
        );

        // Verify golden `orchestration_child_completed_notify` carries wire `childTitle`.
        final orchEnv = _goldenCase(
          fixture,
          'orchestration_child_completed_notify',
        );
        expect(mirrorStore.handleChildCompleted(orchEnv), isTrue);
        final orchNotice = mirrorStore
            .runtimeStateFor('node-desktop-1', 'sess-golden-1')
            .childCompletions
            .single;
        expect(orchNotice.childSessionId, 'sess-child-100');
        expect(orchNotice.childTitle, 'Acme Utils CI Audit');
        expect(orchNotice.status, 'failed');

        final finalStoreRec = store.records['sess-golden-1']!;
        expect(
          finalStoreRec.entries.any((e) => e['id'] == 'land_trace_1'),
          isTrue,
        );
        expect(
          finalStoreRec.entries.any((e) => e['id'] == 'compact_1'),
          isTrue,
        );
        expect(
          finalStoreRec.entries.any(
            (e) =>
                e['id'] == 'child_completion_1' &&
                e['type'] == 'child_completion' &&
                e['childTitle'] == 'Integration Audit Worker',
          ),
          isTrue,
        );
        expect(
          finalStoreRec.entries.any(
            (e) =>
                e['id'] == 'child_completion_2' &&
                e['type'] == 'child_completion' &&
                e['error'] ==
                    'Build failed: missing lockfile entry for acme-utils.',
          ),
          isTrue,
        );
        expect(
          finalStoreRec.entries.any((e) => e['isStreaming'] == true),
          isFalse,
        );
        await store.flush();

        // Cold restart verification: reload from disk and verify lossless hydrate payload.
        final reloadedStore = LocalSessionStore(
          sessionsDir: tmp.path,
          flushDebounce: Duration.zero,
        );
        addTearDown(reloadedStore.dispose);
        final reloaded = reloadedStore.loadAll();
        final reloadedRec = reloaded.singleWhere(
          (r) => r.sessionId == 'sess-golden-1',
        );
        final hydrateEntries =
            (reloadedRec.toHydratePayload()['entries']! as List)
                .cast<Map<String, Object?>>();
        final hydratedCc2 = hydrateEntries.singleWhere(
          (e) => e['id'] == 'child_completion_2',
        );
        expect(hydratedCc2['type'], 'child_completion');
        expect(hydratedCc2['childSessionId'], 'sess-child-100');
        expect(hydratedCc2['childTitle'], 'Acme Utils CI Audit');
        expect(hydratedCc2['sourceNodeId'], 'node-worker-2');
        expect(hydratedCc2['status'], 'failed');
        expect(
          hydratedCc2['error'],
          'Build failed: missing lockfile entry for acme-utils.',
        );
      },
    );

    test(
      'projectLocalSessionEnvelope refreshes model metadata on canonical config_options_replace',
      () {
        final snapEnv = _goldenCase(fixture, 'session_snapshot_active');
        const baseNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
          sessions: <HubRemoteSession>[],
        );
        final pending = <String, Map<String, String>>{};
        final afterSnap = projectLocalSessionEnvelope(
          currentNode: baseNode,
          envelope: snapEnv,
          pendingApprovalsBySession: pending,
          localNodeId: kLocalPhoneNodeId,
        );
        expect(afterSnap, isNotNull);
        expect(afterSnap!.sessions.single.id, 'sess-golden-1');

        final configDelta = HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'sessionId': 'sess-golden-1',
            'seq': 13,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': HubDeltaOpKind.configOptionsReplace.wireName,
                'configOptions': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'model',
                    'name': 'Model',
                    'category': 'model',
                    'currentValue': 'gemini-4-neon',
                    'options': <Map<String, Object?>>[
                      <String, Object?>{
                        'value': 'gemini-4-neon',
                        'name': 'Gemini 4 Neon',
                      },
                    ],
                  },
                ],
              },
            ],
          },
        );
        expect(
          HubDeltaOpKind.payloadAffectsInventory(configDelta.payload),
          isTrue,
        );

        final afterModelSwitch = projectLocalSessionEnvelope(
          currentNode: afterSnap,
          envelope: configDelta,
          pendingApprovalsBySession: pending,
          localNodeId: kLocalPhoneNodeId,
        );
        expect(afterModelSwitch, isNotNull);
        expect(
          afterModelSwitch!.sessions.single.currentModelId,
          'gemini-4-neon',
        );
        expect(
          afterModelSwitch.sessions.single.currentModelLabel,
          'Gemini 4 Neon',
        );
      },
    );
  });

  group('P0-7: LocalSessionStore thought streaming settlement & runtime ops', () {
    test(
      'appending next entry clears isStreaming on thought and agent_thought entries',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_thought_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final store = LocalSessionStore(
          sessionsDir: tmp.path,
          flushDebounce: Duration.zero,
        );
        addTearDown(store.dispose);

        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess_thought_1',
              'seq': 1,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': HubDeltaOpKind.entryAppend.wireName,
                  'entry': <String, Object?>{
                    'id': 'th_1',
                    'type': 'thought',
                    'text': 'Analyzing...',
                    'isStreaming': true,
                  },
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
              'sessionId': 'sess_thought_1',
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': HubDeltaOpKind.entryAppend.wireName,
                  'entry': <String, Object?>{
                    'id': 'th_2',
                    'type': 'agent_thought',
                    'text': 'Checking invariants...',
                    'isStreaming': true,
                  },
                },
              ],
            },
          ),
        );
        // Appending th_2 settled th_1; appending assistant_message settles th_2.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess_thought_1',
              'seq': 3,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': HubDeltaOpKind.entryAppend.wireName,
                  'entry': <String, Object?>{
                    'id': 'msg_1',
                    'type': 'assistant_message',
                    'text': 'Done.',
                    'isStreaming': true,
                  },
                },
                <String, Object?>{
                  'op': HubDeltaOpKind.steerStateUpdate.wireName,
                  'phase': 'cancelling',
                  'bufferedPrompts': const <Object?>[],
                },
                <String, Object?>{
                  'op': HubDeltaOpKind.backgroundTasksReplace.wireName,
                  'tasks': const <Object?>[],
                },
              ],
            },
          ),
        );

        final rec = store.records['sess_thought_1']!;
        expect(rec.entries[0]['isStreaming'], isFalse);
        expect(rec.entries[1]['isStreaming'], isFalse);
        expect(rec.entries[2]['isStreaming'], isTrue);
        await store.flush();
      },
    );
  });

  group('P0-1, P0-3 & P1-5: LocalNodeIdentity, error codes, and session routing', () {
    late FakeMcpDelegate delegate;
    late PdaMcpServer server;

    setUp(() async {
      delegate = FakeMcpDelegate(
        localNodeIdentity: LocalNodeIdentity(
          localEngineNodeId: kLocalPhoneNodeId,
          pairedDeviceId: 'dev_phone_paired_99',
        ),
        allNodes: const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'desk-sess-1',
                nodeId: 'node-desktop-1',
                title: 'Desktop Session',
                agentId: 'agy',
                status: 'idle',
              ),
            ],
          ),
        ],
        localSessionRecords: <String, LocalSessionRecord>{
          'local-sess-1': LocalSessionRecord(
            sessionId: 'local-sess-1',
            agentId: 'agy',
            title: 'Local Phone Chat',
            createdAt: '2026-12-28T00:00:00Z',
            updatedAt: '2026-12-28T00:00:00Z',
          ),
        },
      );
      server = PdaMcpServer(delegate: delegate);
      await server.ensureStarted();
    });

    tearDown(() async {
      await server.close();
    });

    test(
      'paired selfHubDeviceId routes locally instead of bouncing through Relay Hub',
      () async {
        final rpc = await postMcpRpc(
          port: server.port!,
          token: server.authTokenForTesting!,
          path: '/mcp',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_list_sessions',
              'arguments': <String, Object?>{'nodeId': 'dev_phone_paired_99'},
            },
          },
        );
        final result = rpc['result']! as Map<String, Object?>;
        expect(result['isError'], isFalse);
        expect(delegate.forwardedRemoteCalls, isEmpty);
        final payload =
            jsonDecode(
                  ((result['content']! as List).first
                          as Map<String, Object?>)['text']!
                      as String,
                )
                as Map<String, Object?>;
        expect(payload['nodeId'], kLocalPhoneNodeId);
        expect((payload['sessions']! as List).length, 1);
      },
    );

    test(
      'non-structured English error substring does NOT trigger headless fallback',
      () async {
        var fallbackCalls = 0;
        delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
            PdaMcpToolResult.error(
              HttpStatus.badGateway,
              'Local Polyglot API service is unavailable on this node.',
            );
        delegate.remoteEntriesFallbackHandler = (nodeId, sid, limit) async {
          fallbackCalls++;
          return null;
        };

        final rpc = await postMcpRpc(
          port: server.port!,
          token: server.authTokenForTesting!,
          path: '/mcp',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_read_session',
              'arguments': <String, Object?>{
                'nodeId': 'node-desktop-1',
                'sessionId': 'desk-sess-1',
              },
            },
          },
        );
        final result = rpc['result']! as Map<String, Object?>;
        expect(result['isError'], isTrue);
        expect(fallbackCalls, 0);
      },
    );

    test(
      'upstream headless acpd structured error codes trigger headless fallback',
      () async {
        for (final code in const <String>[
          'unsupported_in_headless_acpd',
          'unsupported_type',
          'unknown_tool',
          'local_api_unavailable',
        ]) {
          var fallbackCalls = 0;
          delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
              PdaMcpToolResult.error(
                HttpStatus.badGateway,
                'Headless node rejected node.mcp.call',
                code: code,
              );
          delegate.remoteEntriesFallbackHandler = (nodeId, sid, limit) async {
            fallbackCalls++;
            const msg = 'Recovered via headless fallback';
            return SessionEntriesPageResult(
              sessionId: sid,
              entries: <CatalogEntry>[
                AssistantMessageCatalogEntry(
                  id: 'e-1',
                  seq: 1,
                  timestamp: '2026-12-20T12:00:00Z',
                  text: msg,
                  textSlice: const TextByteSlice(
                    offsetBytes: 0,
                    lengthBytes: 31,
                    totalBytes: 31,
                    isComplete: true,
                  ),
                  isStreaming: false,
                ),
              ],
              totalEntryCount: 1,
              hasMoreBefore: false,
              nextBeforeCursor: null,
            );
          };

          final rpc = await postMcpRpc(
            port: server.port!,
            token: server.authTokenForTesting!,
            path: '/mcp',
            body: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 20,
              'method': 'tools/call',
              'params': <String, Object?>{
                'name': 'polyglot_read_session',
                'arguments': <String, Object?>{
                  'nodeId': 'node-desktop-1',
                  'sessionId': 'desk-sess-1',
                },
              },
            },
          );
          final result = rpc['result']! as Map<String, Object?>;
          expect(
            result['isError'],
            isFalse,
            reason: 'Structured code "$code" must trigger headless fallback',
          );
          expect(fallbackCalls, 1);
        }
      },
    );

    test(
      'polyglot_taxonomy_file_session falls back to local offline outbox when owning remote node is offline',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_tax_off_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final offlineDelegate = FakeMcpDelegate(
          localNodeIdentity: LocalNodeIdentity(
            localEngineNodeId: kLocalPhoneNodeId,
            pairedDeviceId: 'dev_phone_paired_99',
          ),
          isHubConnected: true,
          allNodes: const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: kLocalPhoneNodeId,
              name: kLocalPhoneNodeName,
              kind: 'local',
              platform: 'android',
              online: true,
            ),
            HubNodeInfo(
              nodeId: 'node-desktop-1',
              name: 'Desktop',
              kind: 'desktop',
              platform: 'windows',
              online: false,
              sessions: <HubRemoteSession>[
                HubRemoteSession(
                  id: 'desk-sess-1',
                  nodeId: 'node-desktop-1',
                  projectId: 'proj-1',
                  title: 'Offline Desktop Chat',
                  agentId: 'agy',
                  status: 'idle',
                ),
              ],
            ),
          ],
          localNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
        );
        final kbService = MobileKnowledgeService(
          isHubConnectedProvider: () => true,
          nodesProvider: () => offlineDelegate.allNodes,
          localNodeIdProvider: () => kLocalPhoneNodeId,
          localHubDeviceIdProvider: () => 'dev_phone_paired_99',
        );
        addTearDown(() async {
          await kbService.flush();
          kbService.dispose();
        });
        await kbService.configureTenant(
          storageRootDir: tmp.path,
          tenant: const KnowledgeTenantScope(),
        );
        await kbService.upsertFolder(
          folderId: 'fld-1',
          name: 'Work',
          actor: CurationActor.agent,
        );

        final taxServer = PdaMcpServer(
          delegate: offlineDelegate,
          knowledgeService: kbService,
        );
        await taxServer.ensureStarted();
        addTearDown(taxServer.close);

        final rpc = await postMcpRpc(
          port: taxServer.port!,
          token: taxServer.authTokenForTesting!,
          path: '/mcp',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 31,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_taxonomy_file_session',
              'arguments': <String, Object?>{
                'sessionId': 'desk-sess-1',
                'folderId': 'fld-1',
              },
            },
          },
        );
        final result = rpc['result']! as Map<String, Object?>;
        expect(result['isError'], isFalse);
        expect(offlineDelegate.forwardedRemoteCalls, isEmpty);
        expect(kbService.hasPendingOutbox, isTrue);
      },
    );

    test(
      'polyglot_taxonomy_file_session auto-routes to owning remote node when nodeId is omitted',
      () async {
        final rpc = await postMcpRpc(
          port: server.port!,
          token: server.authTokenForTesting!,
          path: '/mcp',
          body: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_taxonomy_file_session',
              'arguments': <String, Object?>{
                'sessionId': 'desk-sess-1',
                'folderId': 'folder-1',
              },
            },
          },
        );
        final result = rpc['result']! as Map<String, Object?>;
        expect(result['isError'], isFalse);
        expect(delegate.forwardedRemoteCalls.length, 1);
        expect(delegate.forwardedRemoteCalls.single.nodeId, 'node-desktop-1');
        expect(
          delegate.forwardedRemoteCalls.single.toolName,
          'polyglot_taxonomy_file_session',
        );
      },
    );

    test(
      'PdaSessionMirrorStore preserves paired local identity on clearRemoteMirrors and reconnect resync',
      () {
        final identity = LocalNodeIdentity(
          localEngineNodeId: kLocalPhoneNodeId,
          pairedDeviceId: 'dev_phone_paired_99',
        );
        final mirrors = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirrors.dispose);

        mirrors.markSubscribed(kLocalPhoneNodeId, 'local-1');
        mirrors.markSubscribed('dev_phone_paired_99', 'paired-local-1');
        mirrors.markSubscribed('node-desktop-1', 'remote-1');

        mirrors.beginReconnectResyncAll(excludeIdentity: identity);
        expect(mirrors.isAwaitingResync(kLocalPhoneNodeId, 'local-1'), isFalse);
        expect(
          mirrors.isAwaitingResync('dev_phone_paired_99', 'paired-local-1'),
          isFalse,
        );
        expect(mirrors.isAwaitingResync('node-desktop-1', 'remote-1'), isTrue);

        mirrors.clearRemoteMirrors(localIdentity: identity);
        expect(mirrors.mirrorFor(kLocalPhoneNodeId, 'local-1'), isNotNull);
        expect(
          mirrors.mirrorFor('dev_phone_paired_99', 'paired-local-1'),
          isNotNull,
        );
        expect(mirrors.mirrorFor('node-desktop-1', 'remote-1'), isNull);
      },
    );
  });

  group('P1-2: KnowledgeConflictCode outbox eviction & taxonomy HTTP status', () {
    const previouslyMissingCodes = <String>[
      'card_pinned',
      'edge_protected',
      'patch_protected',
      'cloud_embedding_isolated_forbidden',
      'card_not_found',
      'edge_not_found',
    ];

    test(
      'all 6 previously missing permanent conflict codes evict offline outbox instead of retrying infinitely',
      () async {
        for (final code in previouslyMissingCodes) {
          expect(
            KnowledgeConflictCode.isPermanentWireCode(code),
            isTrue,
            reason: '$code must be permanent',
          );
          final tmp = Directory.systemTemp.createTempSync('polyglot_kb_sync_');
          addTearDown(() => tmp.deleteSync(recursive: true));

          final syncPort = _FakePermanentRejectSyncPort(code);
          final service = MobileKnowledgeService(
            syncPort: syncPort,
            isHubConnectedProvider: () => true,
            nodesProvider: () => const <HubNodeInfo>[
              HubNodeInfo(
                nodeId: 'node-desktop-1',
                name: 'Desktop',
                kind: 'desktop',
                platform: 'windows',
                online: true,
              ),
            ],
            localNodeIdProvider: () => kLocalPhoneNodeId,
            localHubDeviceIdProvider: () => 'dev_phone_99',
          );
          addTearDown(service.dispose);
          await service.configureTenant(
            storageRootDir: tmp.path,
            tenant: const KnowledgeTenantScope(
              hubServerUrl: 'https://hub.example',
              userId: 'u_test',
            ),
          );

          await service.upsertFolder(
            name: 'Transient Folder $code',
            actor: CurationActor.agent,
          );
          expect(
            service.hasPendingOutbox,
            isFalse,
            reason: 'Outbox must evict on permanent conflict "$code"',
          );
          expect(syncPort.commitAttempts, 1);
        }
      },
    );

    test(
      'KnowledgeConflictCode.httpStatusForWireCode maps isolation_boundary_crossed to 403',
      () {
        expect(
          KnowledgeConflictCode.httpStatusForWireCode(
            'isolation_boundary_crossed',
          ),
          HttpStatus.forbidden,
        );
        expect(
          KnowledgeConflictCode.httpStatusForWireCode('folder_not_found'),
          HttpStatus.notFound,
        );
        expect(
          KnowledgeConflictCode.httpStatusForWireCode(
            'active_folder_cap_reached',
          ),
          HttpStatus.conflict,
        );
        expect(
          KnowledgeConflictCode.httpStatusForWireCode(
            'undo_requires_primary_authority',
          ),
          HttpStatus.conflict,
        );
      },
    );

    test(
      'PdaMcpTaxonomyHandler maps folder_not_found and undo_snapshot_missing to 404 via KnowledgeConflictCode',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_tax_http_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final service = MobileKnowledgeService(
          isHubConnectedProvider: () => false,
          nodesProvider: () => const <HubNodeInfo>[],
          localNodeIdProvider: () => kLocalPhoneNodeId,
          localHubDeviceIdProvider: () => 'dev_phone_99',
        );
        addTearDown(service.dispose);
        await service.configureTenant(
          storageRootDir: tmp.path,
          tenant: const KnowledgeTenantScope(
            hubServerUrl: 'https://hub.example',
            userId: 'u_tax',
          ),
        );

        final handler = PdaMcpTaxonomyHandler(knowledgeService: service);
        final missingRes = await handler.handleToolCall(
          toolName: PdaTaxonomyMcpToolNames.upsertFolder,
          args: const <String, Object?>{
            'folderId': 'missing-folder-id',
            'archive': true,
          },
        );
        expect(missingRes!.statusCode, HttpStatus.notFound);

        final undoRes = await handler.handleToolCall(
          toolName: PdaTaxonomyMcpToolNames.compact,
          args: const <String, Object?>{
            'mode': 'undo',
            'undoPatchId': 'patch_nonexistent',
          },
        );
        expect(undoRes!.statusCode, HttpStatus.notFound);
        expect(undoRes.body['conflictCode'], 'undo_snapshot_missing');
      },
    );
  });

  group('P1-5: RoomActionWhitelist & generic correlationId RPC routing', () {
    test(
      'RoomActionWhitelist hides all 10 KB/Taxonomy tools and shows polyglot_branch_return as delegation',
      () {
        final now = DateTime.utc(2026, 12, 28);
        for (final toolName in const <String>[
          'polyglot_taxonomy_catalog',
          'polyglot_taxonomy_list_sessions',
          'polyglot_taxonomy_file_session',
          'polyglot_taxonomy_upsert_folder',
          'polyglot_taxonomy_compact',
          'polyglot_kb_crystallize',
          'polyglot_kb_search',
          'polyglot_kb_read',
          'polyglot_kb_link_edge',
          'polyglot_kb_consolidate',
        ]) {
          final entry = HubRemoteTranscriptEntry(
            id: 'tc_$toolName',
            type: 'tool_call',
            timestamp: now,
            title: 'mcp__polyglot_app__$toolName',
            kind: 'execute',
            status: 'completed',
          );
          expect(
            RoomActionWhitelist.classify(entry),
            isNull,
            reason: '$toolName must be silent housekeeping in Room Mode',
          );
        }

        final branchReturnEntry = HubRemoteTranscriptEntry(
          id: 'tc_branch_return',
          type: 'tool_call',
          timestamp: now,
          title: 'polyglot_branch_return',
          kind: 'execute',
          status: 'in_progress',
        );
        expect(
          RoomActionWhitelist.classify(branchReturnEntry),
          RoomActionCategory.delegation,
        );
      },
    );

    test(
      'LocalAcpdService routes correlated replies generically by correlationId without result-type whitelist',
      () async {
        final sent = <HubEnvelope>[];
        late final LocalAcpdService service;
        service = LocalAcpdService(
          testEnvelopeSender: (env) {
            sent.add(env);
            scheduleMicrotask(() {
              service.handleRawEngineEventForTesting(<String, Object?>{
                'version': 1,
                'id': 'reply_future_1',
                'type': 'session.future_feature.result',
                'timestamp': '2026-12-28T05:00:00Z',
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': <String, Object?>{'ok': true, 'feature': 'generic'},
              });
            });
          },
        );
        addTearDown(service.dispose);

        final res = await service.sendCorrelated(
          HubEnvelope(
            id: 'req_future_1',
            type: 'session.future_feature',
            nodeId: kLocalPhoneNodeId,
            payload: const <String, Object?>{'ping': 1},
          ),
          timeout: const Duration(seconds: 2),
        );
        expect(sent.length, 1);
        expect(res['ok'], isTrue);
        expect(res['feature'], 'generic');
      },
    );
  });

  group('P0-6: BranchFanoutSheet preserves reasoning_effort on reopen', () {
    testWidgets(
      'reopening BranchFanoutSheet preserves reasoning_effort override',
      (tester) async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          enableLocalAcpd: false,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Desktop',
            kind: 'desktop',
            platform: 'windows',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'codex',
                name: 'Codex',
                installed: true,
                configOptions: <HubRemoteConfigOption>[
                  HubRemoteConfigOption(
                    id: 'model',
                    name: 'Model',
                    category: 'model',
                    currentValue: 'gpt-5',
                    options: <HubRemoteConfigChoice>[
                      HubRemoteConfigChoice(value: 'gpt-5', name: 'GPT-5'),
                    ],
                  ),
                  HubRemoteConfigOption(
                    id: 'reasoning_effort',
                    name: 'Reasoning Effort',
                    category: 'reasoning_effort',
                    currentValue: 'medium',
                    options: <HubRemoteConfigChoice>[
                      HubRemoteConfigChoice(value: 'low', name: 'Low'),
                      HubRemoteConfigChoice(value: 'medium', name: 'Medium'),
                      HubRemoteConfigChoice(value: 'high', name: 'High'),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ]);

        const initial = PdaFanoutConfig(
          targets: <PdaBranchTargetSpec>[
            PdaBranchTargetSpec(
              agentProfileId: 'codex',
              title: 'Codex · GPT-5',
              configOverrides: <String, String>{
                'model': 'gpt-5',
                'reasoning_effort': 'high',
              },
            ),
          ],
        );

        PdaFanoutSheetResult? sheetResult;
        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'anthropic',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'anthropic',
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () async {
                        sheetResult = await showBranchFanoutSheet(
                          context,
                          controller: controller,
                          nodeId: 'node-desktop-1',
                          currentAgentId: 'codex',
                          initialConfig: initial,
                        );
                      },
                      child: const Text('Open Fanout'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Fanout'));
        await tester.pumpAndSettle();

        final armBtn = find.byKey(const ValueKey<String>('fanout-arm-button'));
        await tester.ensureVisible(armBtn);
        await tester.tap(armBtn);
        await tester.pumpAndSettle();

        expect(sheetResult, isNotNull);
        expect(sheetResult!.cleared, isFalse);
        expect(
          sheetResult!
              .config!
              .targets
              .single
              .configOverrides['reasoning_effort'],
          'high',
        );
      },
    );

    testWidgets(
      'preserves reasoning_effort key on cold/uncached reopen without mutating to thought_level',
      (tester) async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          enableLocalAcpd: false,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);
        // Agent has empty configOptions (cold/unprobed cache).
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Desktop',
            kind: 'desktop',
            platform: 'windows',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(id: 'codex', name: 'Codex', installed: true),
            ],
          ),
        ]);

        const initial = PdaFanoutConfig(
          targets: <PdaBranchTargetSpec>[
            PdaBranchTargetSpec(
              agentProfileId: 'codex',
              title: 'Codex · GPT-5',
              configOverrides: <String, String>{
                'model': 'gpt-5',
                'reasoning_effort': 'high',
              },
            ),
          ],
        );

        PdaFanoutSheetResult? sheetResult;
        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'anthropic',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'anthropic',
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () async {
                        sheetResult = await showBranchFanoutSheet(
                          context,
                          controller: controller,
                          nodeId: 'node-desktop-1',
                          currentAgentId: 'codex',
                          initialConfig: initial,
                        );
                      },
                      child: const Text('Open Cold Fanout'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Cold Fanout'));
        await tester.pumpAndSettle();

        final armBtn = find.byKey(const ValueKey<String>('fanout-arm-button'));
        await tester.ensureVisible(armBtn);
        await tester.tap(armBtn);
        await tester.pumpAndSettle();

        expect(sheetResult, isNotNull);
        expect(sheetResult!.cleared, isFalse);
        final overrides = sheetResult!.config!.targets.single.configOverrides;
        expect(overrides['reasoning_effort'], 'high');
        expect(overrides.containsKey('thought_level'), isFalse);
      },
    );
  });
}
