import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_controller_mcp_delegate.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_relay_host_catalog_bridge.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';

Map<String, Object?> _makeRawSessionJson({
  required String sessionId,
  required String title,
  required String createdAt,
  required String updatedAt,
  String? customTitle,
  bool pinned = false,
  String agentId = 'agy',
  String? projectId,
  String workspacePath = '/workspace/example',
  int seq = 10,
  int entryCount = 4,
  String? entryPrefix,
  List<Map<String, Object?>>? customEntries,
  List<Map<String, Object?>>? configOptions,
  List<Map<String, Object?>>? sideBranches,
}) {
  final entries =
      customEntries ??
      List<Map<String, Object?>>.generate(entryCount, (i) {
        final isUser = i.isEven;
        final ts = DateTime.parse(
          createdAt,
        ).toUtc().add(Duration(seconds: i)).toIso8601String();
        return <String, Object?>{
          'id': '${entryPrefix ?? sessionId}-e-${i.toString().padLeft(3, '0')}',
          'type': isUser ? 'user_prompt' : 'assistant_message',
          'timestamp': ts,
          'text': '${isUser ? 'Prompt' : 'Reply'} #$i for $title',
          if (!isUser) 'isStreaming': false,
        };
      });
  return <String, Object?>{
    'schemaVersion': LocalSessionRecord.currentSchemaVersion,
    'sessionId': sessionId,
    'agentId': agentId,
    'projectId': ?projectId,
    'workspacePath': workspacePath,
    'title': title,
    'customTitle': ?customTitle,
    'pinned': pinned,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'seq': seq,
    'bypassPermissions': false,
    'entries': entries,
    'plan': const <Object?>[],
    'configOptions':
        configOptions ??
        <Object?>[
          <String, Object?>{
            'id': 'model',
            'name': 'Model',
            'category': 'model',
            'type': 'select',
            'currentValue': 'model-alpha',
            'options': <Object?>[
              <String, Object?>{'value': 'model-alpha', 'name': 'Model Alpha'},
              <String, Object?>{'value': 'model-beta', 'name': 'Model Beta'},
            ],
          },
        ],
    'availableCommands': const <Object?>[],
    'providerAffinities': const <String, Object?>{},
    if (sideBranches != null && sideBranches.isNotEmpty)
      'sideBranches': sideBranches,
    'queuedPrompts': const <Object?>[],
    'isQueuePaused': false,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Track B2 Part 1: Lightweight index & bounded LRU LocalSessionStore', () {
    test(
      'loadIndex populates headers and previews with zero loaded records, hits index cache on warm boot, and self-heals on missing index or modified files',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_index_lru_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        for (var i = 0; i < 5; i++) {
          final id = 'sess-cold-$i';
          final ts = DateTime.utc(2026, 12, 20 + i, 10, 0).toIso8601String();
          File(p.join(sessionsDir, '$id.json')).writeAsStringSync(
            jsonEncode(
              _makeRawSessionJson(
                sessionId: id,
                title: 'Cold Chat $i',
                customTitle: i == 2 ? 'Custom Pinned Chat' : null,
                pinned: i == 2,
                createdAt: ts,
                updatedAt: ts,
                seq: 10 + i,
                entryCount: 6,
              ),
            ),
          );
        }

        // First boot (no sessions_index.json yet): builds index, drops full
        // records immediately so store.records stays empty.
        final boot1 = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
          maxLoadedRecords: 3,
        );
        final indexed1 = boot1.loadIndex();
        await boot1.flush();

        expect(indexed1, hasLength(5));
        expect(indexed1.first.sessionId, 'sess-cold-4');
        expect(indexed1.last.sessionId, 'sess-cold-0');
        expect(boot1.records, isEmpty);
        expect(boot1.fullDiskReadCountForTesting, 5);
        expect(boot1.hasSession('sess-cold-2'), isTrue);
        expect(
          boot1.latestPreviewFor('sess-cold-2'),
          'Reply 5 for Cold Chat 2',
        );
        expect(boot1.indexEntryFor('sess-cold-2')?.pinned, isTrue);
        expect(
          boot1.indexEntryFor('sess-cold-2')?.authoritativeCustomTitle,
          'Custom Pinned Chat',
        );
        expect(
          File(p.join(sessionsDir, 'sessions_index.json')).existsSync(),
          isTrue,
        );
        boot1.dispose();

        // Second boot (warm index): ZERO full JSON file reads!
        final boot2 = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
          maxLoadedRecords: 3,
        );
        final indexed2 = boot2.loadIndex();
        expect(indexed2, hasLength(5));
        expect(boot2.records, isEmpty);
        expect(boot2.fullDiskReadCountForTesting, 0);
        expect(
          boot2.latestPreviewFor('sess-cold-2'),
          'Reply 5 for Cold Chat 2',
        );

        // Bounded LRU: load 4 records -> retains only 3 most recent in RAM
        // while keeping all 5 in indexEntries & latestPreviewFor.
        expect(boot2.loadRecord('sess-cold-0'), isNotNull);
        expect(boot2.loadRecord('sess-cold-1'), isNotNull);
        expect(boot2.loadRecord('sess-cold-2'), isNotNull);
        expect(boot2.records.keys.toSet(), <String>{
          'sess-cold-0',
          'sess-cold-1',
          'sess-cold-2',
        });
        expect(boot2.loadRecord('sess-cold-3'), isNotNull);
        expect(boot2.records.length, 3);
        expect(boot2.records.containsKey('sess-cold-0'), isFalse);
        expect(boot2.hasSession('sess-cold-0'), isTrue);
        expect(
          boot2.latestPreviewFor('sess-cold-0'),
          'Reply 5 for Cold Chat 0',
        );
        boot2.dispose();

        // Modify a single JSON file on disk (changing size) and delete another:
        // boot3 must re-parse ONLY the single modified file and prune the deleted one.
        File(p.join(sessionsDir, 'sess-cold-0.json')).deleteSync();
        final modifiedTs = DateTime.utc(2026, 12, 29, 12, 0).toIso8601String();
        File(p.join(sessionsDir, 'sess-cold-1.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-cold-1',
              title: 'Modified Chat 1',
              createdAt: modifiedTs,
              updatedAt: modifiedTs,
              seq: 42,
              entryCount: 8,
            ),
          ),
        );

        final boot3 = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
        );
        final indexed3 = boot3.loadIndex();
        await boot3.flush();
        expect(indexed3, hasLength(4));
        expect(boot3.fullDiskReadCountForTesting, 1);
        expect(boot3.hasSession('sess-cold-0'), isFalse);
        expect(indexed3.first.sessionId, 'sess-cold-1');
        expect(indexed3.first.entryCount, 8);
        expect(boot3.records, isEmpty);
        boot3.dispose();
      },
    );

    test(
      'skips redundant disk rewrites on realistic cold-hydrated acpd-core snapshots with default empty collections, false flags, and +00:00 timestamps',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_noop_rust_snap_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const createdAt = '2026-12-23T07:00:00.000Z';
        const updatedAt = '2026-12-23T07:02:05.772Z';
        File(p.join(sessionsDir, 'sess-rust-roundtrip.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': LocalSessionRecord.currentSchemaVersion,
            'sessionId': 'sess-rust-roundtrip',
            'agentId': 'agy',
            'workspacePath': '/workspace/example',
            'title': 'Rust Serde Roundtrip',
            'createdAt': createdAt,
            'updatedAt': updatedAt,
            'seq': 15,
            'bypassPermissions': false,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-1',
                'type': 'user_prompt',
                'timestamp': '2026-12-23T07:00:00.000Z',
                'text': 'Inspect status',
              },
              <String, Object?>{
                'id': 'tc-1',
                'type': 'tool_call',
                'toolCallId': 'call_1',
                'timestamp': '2026-12-23T07:01:00.000Z',
                'title': 'bash',
                'kind': 'execute',
                'status': 'completed',
                'rawInput': <String, Object?>{'command': 'ls -la'},
                'rawOutput': <String, Object?>{'stdout': 'ok\n'},
                'command': 'ls -la',
                'output': 'ok\n',
              },
              <String, Object?>{
                'id': 'a-1',
                'type': 'assistant_message',
                'timestamp': '2026-12-23T07:02:05.772Z',
                'text': 'Done.',
              },
            ],
            'plan': const <Object?>[],
            'configOptions': <Object?>[
              <String, Object?>{
                'id': 'model',
                'name': 'Model',
                'category': 'model',
                'currentValue': 'model-alpha',
                'options': <Object?>[
                  <String, Object?>{
                    'value': 'model-alpha',
                    'name': 'Model Alpha',
                  },
                ],
              },
            ],
            'availableCommands': const <Object?>[],
            'providerAffinities': const <String, Object?>{},
            'queuedPrompts': const <Object?>[],
            'isQueuePaused': false,
          }),
        );

        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
        );
        store.loadIndex();
        await store.flush();
        final writesAfterIndexLoad = store.diskWriteEnqueueCountForTesting;

        // Simulate realistic Rust `acpd-core` `session.snapshot` carrying
        // default empty arrays (`attachments: []`, `diffs: []`, `locations: []`,
        // `landedTrace: []`), default-false flags, `type: "select"` on
        // configOptions, and `+00:00` UTC timestamps.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-rust-roundtrip',
              'seq': 15,
              'header': <String, Object?>{
                'id': 'sess-rust-roundtrip',
                'agentId': 'agy',
                'workspacePath': '/workspace/example',
                'title': 'Rust Serde Roundtrip',
                'status': 'idle',
                'createdAt': '2026-12-23T07:00:00+00:00',
                'updatedAt': '2026-12-23T07:02:05.772000+00:00',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u-1',
                  'type': 'user_prompt',
                  'timestamp': '2026-12-23T07:00:00+00:00',
                  'text': 'Inspect status',
                  'attachments': const <Object?>[],
                  'detached': false,
                },
                <String, Object?>{
                  'id': 'tc-1',
                  'type': 'tool_call',
                  'toolCallId': 'call_1',
                  'timestamp': '2026-12-23T07:01:00+00:00',
                  'title': 'bash',
                  'kind': 'execute',
                  'status': 'completed',
                  'rawInput': <String, Object?>{'command': 'ls -la'},
                  'rawOutput': <String, Object?>{'stdout': 'ok\n'},
                  'locations': const <Object?>[],
                  'content': const <Object?>[],
                  'diffs': const <Object?>[],
                  'isError': false,
                  'detached': false,
                },
                <String, Object?>{
                  'id': 'a-1',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-23T07:02:05.772+00:00',
                  'text': 'Done.',
                  'isStreaming': false,
                  'detached': false,
                  'landedTrace': const <Object?>[],
                },
              ],
              'configOptions': <Object?>[
                <String, Object?>{
                  'id': 'model',
                  'name': 'Model',
                  'category': 'model',
                  'type': 'select',
                  'currentValue': 'model-alpha',
                  'options': <Object?>[
                    <String, Object?>{
                      'value': 'model-alpha',
                      'name': 'Model Alpha',
                    },
                  ],
                },
              ],
            },
          ),
        );
        await store.flush();

        expect(store.diskWriteEnqueueCountForTesting, writesAfterIndexLoad);
        expect(store.skippedNoOpSnapshotCountForTesting, 1);
        store.dispose();
      },
    );
  });

  group('Track B2 Parts 2 & 3: Lazy hydration, local pagination & cold idle eviction', () {
    test(
      'cold boot skips eager hydrate, incremental node.inventory preserves cold sessions, cold open paginates without hydrating, and loadOlderEntries recovers all 300 entries in exact chronological order',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_lazy_paging_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const tsOld = '2026-12-20T08:00:00.000Z';
        const tsLarge = '2026-12-25T10:00:00.000Z';
        File(p.join(sessionsDir, 'sess-old.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-old',
              title: 'Old Idle Chat',
              createdAt: tsOld,
              updatedAt: tsOld,
              seq: 5,
              entryCount: 4,
            ),
          ),
        );
        File(p.join(sessionsDir, 'sess-300.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-300',
              title: 'Large Local Chat',
              createdAt: tsLarge,
              updatedAt: tsLarge,
              seq: 300,
              entryCount: 300,
              entryPrefix: 's300',
            ),
          ),
        );

        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localStore = LocalSessionStore(
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
          maxLoadedRecords: 2,
        );
        final localService = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: localStore,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == LocalHubMessageType.sessionHydrate ||
                env.type == LocalHubMessageType.sessionUpdate ||
                env.type == HubMessageType.promptSend ||
                env.type == HubMessageType.sessionConfigSet ||
                env.type == HubMessageType.sessionCompact) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-${env.id}',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{'ok': true},
                });
              });
            }
          },
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localService,
          streamingCoalesceWindow: Duration.zero,
          maxInactiveMirrors: 1,
        );
        addTearDown(controller.dispose);

        await localService.init();

        // 1. Cold boot sends ZERO `session.hydrate` calls; both sessions appear newest-first.
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          isEmpty,
        );
        expect(
          localService.localNode!.sessions.map((s) => s.id).toList(),
          <String>['sess-300', 'sess-old'],
        );
        expect(localStore.records, isEmpty);

        // 2. Incremental `node.inventory` from `acpd-core` listing 0 hydrated
        // sessions MUST preserve all cold indexed sessions.
        localService.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'inv-empty-1',
          'type': HubMessageType.nodeInventory,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessions': const <Object?>[],
          },
        });
        expect(
          localService.localNode!.sessions.map((s) => s.id).toList(),
          <String>['sess-300', 'sess-old'],
        );

        // 3. Opening cold 300-entry session serves paginated tail (80 entries)
        // WITHOUT hydrating `acpd-core` and WITHOUT rewriting disk.
        final writesBeforeOpen = localStore.diskWriteEnqueueCountForTesting;
        controller.enterSession(kLocalPhoneNodeId, 'sess-300');
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'sess-300',
          trigger: HubSubscribeTrigger.manual,
        );
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          isEmpty,
        );
        expect(localService.isSessionHydrated('sess-300'), isFalse);
        expect(localStore.diskWriteEnqueueCountForTesting, writesBeforeOpen);

        var mirror = controller.mirrorFor(kLocalPhoneNodeId, 'sess-300')!;
        expect(mirror.entries, hasLength(kLocalInitialSnapshotPageSize));
        expect(mirror.entries.first.id, 's300-e-220');
        expect(mirror.entries.last.id, 's300-e-299');
        expect(mirror.hasMoreBefore, isTrue);
        expect(mirror.nextBeforeCursor?.entrySeq, 220);
        expect(mirror.totalEntryCount, 300);

        // 4. Repeated `loadOlderEntries` prepends pages chronologically until
        // all 300 entries are recovered cleanly with zero duplicates.
        var pagesLoaded = 0;
        while (mirror.hasMoreBefore) {
          await controller.loadOlderEntries(kLocalPhoneNodeId, 'sess-300');
          mirror = controller.mirrorFor(kLocalPhoneNodeId, 'sess-300')!;
          pagesLoaded++;
          expect(pagesLoaded, lessThan(10));
        }
        expect(pagesLoaded, 4); // 220 -> 160 -> 100 -> 40 -> 0
        expect(mirror.entries, hasLength(300));
        expect(mirror.hasMoreBefore, isFalse);
        expect(mirror.nextBeforeCursor, isNull);
        expect(
          mirror.entries.map((e) => e.id).toList(),
          List<String>.generate(
            300,
            (i) => 's300-e-${i.toString().padLeft(3, '0')}',
          ),
        );
        // Still 0 Rust hydrations after reading all 300 entries!
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          isEmpty,
        );

        // 5. Cold metadata rename/pin updates store + localNode WITHOUT hydrating.
        await localService.updateSessionMetadata(
          sessionId: 'sess-old',
          title: 'Renamed Cold Chat',
          pinned: true,
        );
        await localService.flushPersistedSessions();
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          isEmpty,
        );
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionUpdate),
          isEmpty,
        );
        expect(
          localService.localNode!.sessions
              .firstWhere((s) => s.id == 'sess-old')
              .title,
          'Renamed Cold Chat',
        );

        // 6. Concurrent `ensureSessionHydrated` coalesces into a single RPC.
        final c1 = localService.ensureSessionHydrated('sess-300');
        final c2 = localService.ensureSessionHydrated('sess-300');
        await Future.wait<void>(<Future<void>>[c1, c2]);
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          hasLength(1),
        );
        expect(localService.isSessionHydrated('sess-300'), isTrue);

        // 7. Leaving idle session + memory pressure evicts mirror, full record,
        // AND sends `session.disconnect(evict: true)` to Rust, while preserving
        // visibility in `localNode.sessions` and allowing clean re-open!
        controller.leaveSession(kLocalPhoneNodeId, 'sess-300');
        await localService.flushPersistedSessions();
        final evicted = controller.handleMemoryPressure();
        expect(evicted, greaterThanOrEqualTo(1));
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'sess-300'), isNull);
        expect(localStore.getLoadedRecord('sess-300'), isNull);
        expect(localService.isSessionHydrated('sess-300'), isFalse);
        expect(
          sent.any(
            (e) =>
                e.type == LocalHubMessageType.sessionDisconnect &&
                e.payload['sessionId'] == 'sess-300' &&
                e.payload['evict'] == true,
          ),
          isTrue,
        );
        expect(
          localService.localNode!.sessions.any((s) => s.id == 'sess-300'),
          isTrue,
        );

        // Re-opening after eviction reloads cleanly from disk as paginated tail.
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'sess-300',
          trigger: HubSubscribeTrigger.manual,
        );
        final reopened = controller.mirrorFor(kLocalPhoneNodeId, 'sess-300')!;
        expect(reopened.entries, hasLength(kLocalInitialSnapshotPageSize));
        expect(reopened.hasMoreBefore, isTrue);
      },
    );

    test(
      'dispatching prompt/config/compact on a cold local session lazily hydrates once before sending RPC, and dirty records are never evicted before flush',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_lazy_dispatch_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T10:00:00.000Z';
        File(p.join(sessionsDir, 'sess-dispatch.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-dispatch',
              title: 'Dispatch Target',
              createdAt: ts,
              updatedAt: ts,
              seq: 7,
              entryCount: 4,
            ),
          ),
        );

        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        // Long debounce so we can deterministically verify dirty record
        // protection against premature eviction.
        final store = LocalSessionStore(
          flushDebounce: const Duration(minutes: 5),
          indexFlushDebounce: Duration.zero,
        );
        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: store,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == LocalHubMessageType.sessionHydrate ||
                env.type == LocalHubMessageType.sessionUpdate ||
                env.type == HubMessageType.promptSend ||
                env.type == HubMessageType.sessionConfigSet ||
                env.type == HubMessageType.sessionCompact) {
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
        );
        addTearDown(svc.dispose);

        await svc.init();
        expect(svc.isSessionHydrated('sess-dispatch'), isFalse);

        // Send prompt -> must hydrate BEFORE sending prompt.send.
        await svc.sendPrompt(sessionId: 'sess-dispatch', prompt: 'Run audit');
        final hydrateIdx = sent.indexWhere(
          (e) => e.type == LocalHubMessageType.sessionHydrate,
        );
        final promptIdx = sent.indexWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        expect(hydrateIdx, greaterThanOrEqualTo(0));
        expect(promptIdx, greaterThan(hydrateIdx));

        // Follow-up config set & compact reuse existing hydration (still 1 hydrate).
        await svc.setSessionConfig(
          sessionId: 'sess-dispatch',
          configId: 'model',
          value: 'model-beta',
        );
        await svc.compactSession(sessionId: 'sess-dispatch');
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          hasLength(1),
        );

        // Mark session dirty via streaming text_append (debounced 5m) and verify
        // dirty record CANNOT be evicted before flush.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-dirty-text',
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-dispatch',
            'seq': 8,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'sess-dispatch-e-003',
                'delta': ' + unsaved chunk',
              },
            ],
          },
        });
        expect(store.hasPendingDebouncedFlush('sess-dispatch'), isTrue);
        expect(store.evictRecordIfClean('sess-dispatch'), isFalse);
        expect(svc.evictColdIdleSession('sess-dispatch'), isFalse);
        expect(store.getLoadedRecord('sess-dispatch'), isNotNull);

        // Once flushed and idle, eviction succeeds cleanly without data loss.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-idle',
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-dispatch',
            'seq': 9,
            'ops': <Object?>[
              <String, Object?>{'op': 'status_update', 'status': 'idle'},
            ],
          },
        });
        await svc.flushPersistedSessions();
        expect(svc.evictColdIdleSession('sess-dispatch'), isTrue);
        expect(store.getLoadedRecord('sess-dispatch'), isNull);
        expect(svc.isSessionHydrated('sess-dispatch'), isFalse);

        final reloaded = store.loadRecord('sess-dispatch')!;
        expect(reloaded.entries.last['text'], contains('+ unsaved chunk'));
      },
    );

    test(
      'hydrated local session.snapshot with >80 entries paginates initial tail window and preserves active side-branch entries',
      () {
        final mirrorStore = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirrorStore.dispose);

        final rawEntries = <Map<String, Object?>>[
          for (var i = 0; i < 120; i++)
            <String, Object?>{
              'id': 'm-${i.toString().padLeft(3, '0')}',
              'type': i.isEven ? 'user_prompt' : 'assistant_message',
              'timestamp': DateTime.utc(
                2026,
                12,
                25,
                10,
                0,
                i,
              ).toIso8601String(),
              'text': 'Mainline $i',
              if (i == 10) 'branchId': 'br-active-1',
            },
        ];

        mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-hydrated-paged',
              'seq': 120,
              'header': <String, Object?>{
                'id': 'sess-hydrated-paged',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Hydrated Paged',
                'agentId': 'agy',
                'status': 'idle',
              },
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br-active-1',
                  'anchorEntryId': 'm-009',
                  'agentProfileId': 'agy',
                  'status': 'active',
                  'turnStatus': 'idle',
                },
              ],
              'entries': rawEntries,
            },
          ),
        );

        final mirror = mirrorStore.mirrorFor(
          kLocalPhoneNodeId,
          'sess-hydrated-paged',
        )!;
        // 80 tail entries (40..119) + 1 active branch entry (m-010) from < 40.
        expect(mirror.entries, hasLength(kLocalInitialSnapshotPageSize + 1));
        expect(mirror.hasMoreBefore, isTrue);
        expect(mirror.nextBeforeCursor?.entrySeq, 40);
        expect(mirror.totalEntryCount, 120);
        expect(
          mirrorStore
              .branchEntriesFor(
                kLocalPhoneNodeId,
                'sess-hydrated-paged',
                'br-active-1',
              )
              .map((e) => e.id),
          <String>['m-010'],
        );

        // Prepending older entries [0..40) deduplicates m-010 cleanly.
        mirrorStore.prependLocalOlderEntries(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-hydrated-paged',
          rawEntries: rawEntries.sublist(0, 40),
          nextBeforeCursor: null,
          hasMoreBefore: false,
          totalEntryCount: 120,
        );
        final after = mirrorStore.mirrorFor(
          kLocalPhoneNodeId,
          'sess-hydrated-paged',
        )!;
        expect(after.entries, hasLength(120));
        expect(
          after.entries.where((e) => e.id == 'm-010'),
          hasLength(1),
        );
        expect(after.hasMoreBefore, isFalse);
      },
    );
  });

  group('Track B2 Part 4: Relay Host Catalog Bridge & MCP compatibility on cold sessions', () {
    test(
      'PdaRelayHostCatalogBridge serves entries page, entry detail, and diffs for cold un-hydrated sessions',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_b2_relay_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T12:00:00.000Z';
        File(p.join(sessionsDir, 'sess-relay-cold.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-relay-cold',
              title: 'Cold Relay Session',
              createdAt: ts,
              updatedAt: ts,
              seq: 4,
              customEntries: <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'u-r1',
                  'type': 'user_prompt',
                  'timestamp': ts,
                  'text': 'Edit README',
                },
                <String, Object?>{
                  'id': 'tc-r1',
                  'type': 'tool_call',
                  'toolCallId': 'call_r1',
                  'timestamp': ts,
                  'title': 'write_file',
                  'kind': 'edit',
                  'status': 'completed',
                  'rawInput': <String, Object?>{'path': 'README.md'},
                  'rawOutput': <String, Object?>{
                    'stdout': 'Wrote README.md cleanly',
                  },
                  'output': 'Wrote README.md cleanly',
                  'diffs': <Object?>[
                    <String, Object?>{
                      'path': 'README.md',
                      'oldText': 'old\n',
                      'newText': 'new\n',
                    },
                  ],
                },
              ],
            ),
          ),
        );

        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: LocalSessionStore(
            flushDebounce: Duration.zero,
            indexFlushDebounce: Duration.zero,
          ),
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEnvelopeSender: (_) {},
        );
        addTearDown(svc.dispose);
        await svc.init();

        // Confirm session is cold (not in records, not hydrated).
        expect(svc.sessionStore.records, isEmpty);
        expect(svc.isSessionHydrated('sess-relay-cold'), isFalse);

        final outbound = <HubEnvelope>[];
        final bridge = PdaRelayHostCatalogBridge(
          getLocalAcpd: () => svc,
          getLocalIdentity: () => LocalNodeIdentity(
            localEngineNodeId: kLocalPhoneNodeId,
            pairedDeviceId: 'phone-node-1',
          ),
          isConnected: () => true,
          sendEnvelope: outbound.add,
        );
        addTearDown(bridge.dispose);

        // 1. handleEntriesPage loads on demand and returns page.
        bridge.handleEntriesPage(
          HubEnvelope(
            type: HubMessageType.sessionEntriesPage,
            id: 'req-page-1',
            nodeId: 'phone-node-1',
            payload: const SessionEntriesPageRequest(
              nodeId: 'phone-node-1',
              sessionId: 'sess-relay-cold',
              beforeCursor: null,
              maxEntries: 10,
            ).toJson(),
          ),
        );
        expect(
          outbound.any((e) => e.type == HubMessageType.sessionEntriesPageResult),
          isTrue,
        );

        // Evict back to cold state before detail get.
        expect(svc.sessionStore.evictRecordIfClean('sess-relay-cold'), isTrue);
        expect(svc.sessionStore.records, isEmpty);

        // 2. handleEntryDetailGet succeeds on cold session.
        bridge.handleEntryDetailGet(
          HubEnvelope(
            type: HubMessageType.sessionEntryDetailGet,
            id: 'req-detail-1',
            nodeId: 'phone-node-1',
            payload: const SessionEntryDetailGetRequest(
              nodeId: 'phone-node-1',
              sessionId: 'sess-relay-cold',
              target: EntryDetailTarget(entryId: 'tc-r1'),
              cursor: null,
            ).toJson(),
          ),
        );
        expect(
          outbound.any(
            (e) => e.type == HubMessageType.sessionEntryDetailResult,
          ),
          isTrue,
          reason:
              'Outbound frames: ${outbound.map((e) => '${e.type}: ${e.payload}').toList()}',
        );

        // Evict back to cold state before diffs read.
        expect(svc.sessionStore.evictRecordIfClean('sess-relay-cold'), isTrue);
        expect(svc.sessionStore.records, isEmpty);

        // 3. handleSessionDiffsRead succeeds on cold session.
        bridge.handleSessionDiffsRead(
          HubEnvelope(
            type: HubMessageType.sessionDiffsRead,
            id: 'req-diffs-1',
            nodeId: 'phone-node-1',
            payload: <String, Object?>{
              'sessionId': 'sess-relay-cold',
              'includeContent': true,
            },
          ),
        );
        final diffResp = outbound.firstWhere(
          (e) => e.type == HubMessageType.sessionDiffsResult,
        );
        expect(diffResp.payload['diffCount'], 1);
      },
    );

    test(
      'PdaMcpServer lists, reads, and searches cold un-hydrated local sessions without pinning all files into RAM',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_b2_mcp_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        for (var i = 0; i < 6; i++) {
          final id = 'sess-mcp-$i';
          final ts = DateTime.utc(2026, 12, 20 + i, 9, 0).toIso8601String();
          File(p.join(sessionsDir, '$id.json')).writeAsStringSync(
            jsonEncode(
              _makeRawSessionJson(
                sessionId: id,
                title: 'MCP Session $i',
                createdAt: ts,
                updatedAt: ts,
                seq: 2,
                customEntries: <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'u-$i',
                    'type': 'user_prompt',
                    'timestamp': ts,
                    'text': i == 4
                        ? 'Find the rare_b2_needle_token here'
                        : 'Routine note $i',
                  },
                ],
              ),
            ),
          );
        }

        // Prime sessions_index.json first so cold boot has 0 full disk reads.
        final primer = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
        );
        primer.loadIndex();
        await primer.flush();
        primer.dispose();

        final store = LocalSessionStore(
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
          maxLoadedRecords: 2,
        );
        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: store,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEnvelopeSender: (_) {},
        );
        addTearDown(svc.dispose);
        await svc.init();
        expect(store.fullDiskReadCountForTesting, 0);
        expect(store.records, isEmpty);

        final mirrors = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirrors.dispose);
        final transport = HubClientTransport(autoReconnect: false);
        addTearDown(transport.dispose);

        final delegate = PdaControllerMcpDelegate(
          localAcpd: svc,
          requireLocalAcpd: () => svc,
          getMirrors: () => mirrors,
          getTransport: () => transport,
          isDisposed: () => false,
          getAppVersion: () => '0.1.0-test',
          getLocalNodeIdentity: () =>
              LocalNodeIdentity(localEngineNodeId: kLocalPhoneNodeId),
          getLocalDeviceName: () => 'Test Phone',
          getUiMode: () => 'room',
          getAllNodes: () => <HubNodeInfo>[svc.localNode!],
          sessionConfigOptionsFor: (_, _) => const <HubRemoteConfigOption>[],
          runtimeStateFor: (_, _) => const PdaSessionRuntimeState(),
          resolveRunStatus: (_, _) => const PdaResolvedRunStatus(
            phase: PdaRunPhase.idle,
            label: 'Idle',
          ),
          sessionListenableFor: (_, _) => ValueNotifier<int>(0),
          subscribeSession: (_, _, {required trigger}) {},
          setSessionConfig: ({
            required nodeId,
            required sessionId,
            required configId,
            required value,
          }) async {},
          addLocalProject: ({required rootPath, name}) async {},
          createRemoteSession: ({
            required nodeId,
            agentId,
            projectId,
            workspacePath,
            title,
            initialPrompt,
            reasoningEffort,
            bypassPermissions = false,
            parentSessionId,
            parentNodeId,
            notifyParentOnComplete = false,
          }) async => throw UnimplementedError(),
          deleteLocalSession: (_) async {},
          setUiModeFromMcp: ({required mode, force = false}) async =>
              const <String, Object?>{'ok': true},
          wakeupGate: CrossSessionWakeupGate(),
          deliverParkedChildCompleted: (_) {},
          sendMessage: ({
            required nodeId,
            required sessionId,
            required rawInput,
            sourceNodeId,
            sourceSessionId,
            notifyParentOnComplete,
            dispatchId,
          }) async {},
        );
        final mcp = PdaMcpServer(delegate: delegate);
        addTearDown(mcp.close);

        // 1. polyglot_list_sessions: returns all 6 sessions with 0 full disk reads!
        final listRes = (await mcp.executeRemoteMcpTool(
          toolName: 'polyglot_list_sessions',
          args: const <String, Object?>{'limit': 20},
        ))!;
        expect(listRes.isSuccess, isTrue);
        expect(listRes.body['total'], 6);
        expect(store.fullDiskReadCountForTesting, 0);
        expect(store.records, isEmpty);

        // 2. polyglot_search_sessions: finds needle across cold sessions
        // WITHOUT pinning any of the 6 cold files into store.records!
        final searchRes = (await mcp.executeRemoteMcpTool(
          toolName: 'polyglot_search_sessions',
          args: const <String, Object?>{'query': 'rare_b2_needle_token'},
        ))!;
        expect(searchRes.isSuccess, isTrue);
        expect(searchRes.body['totalHits'], 1);
        final hits = (searchRes.body['hits']! as List)
            .cast<Map<String, Object?>>();
        expect(hits.single['sessionId'], 'sess-mcp-4');
        expect(store.records, isEmpty);

        // 3. polyglot_read_session: loads ONLY the requested session on demand.
        final readRes = (await mcp.executeRemoteMcpTool(
          toolName: 'polyglot_read_session',
          args: const <String, Object?>{'id': 'sess-mcp-4'},
        ))!;
        expect(readRes.isSuccess, isTrue);
        expect(readRes.body['totalEntries'], 1);
        expect(store.records.keys.toList(), <String>['sess-mcp-4']);
      },
    );
  });

  group('Track B2 Spear x Shield Concurrency & Regression Guards', () {
    test(
      'Blocker 1: deleteSession racing with pre-RPC and mid-RPC ensureSessionHydrated never resurrects zombie sessions',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_delete_race_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T10:00:00.000Z';
        for (final sid in const <String>['sess-race-pre', 'sess-race-mid']) {
          File(p.join(sessionsDir, '$sid.json')).writeAsStringSync(
            jsonEncode(
              _makeRawSessionJson(
                sessionId: sid,
                title: 'Race $sid',
                createdAt: ts,
                updatedAt: ts,
                seq: 3,
                entryCount: 2,
              ),
            ),
          );
        }

        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);
        final preRpcGate = Completer<void>();
        String? midRpcHydrateCorrId;

        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: LocalSessionStore(
            flushDebounce: Duration.zero,
            indexFlushDebounce: Duration.zero,
          ),
          mcpServersProvider: (sessionId) async {
            if (sessionId == 'sess-race-pre') {
              await preRpcGate.future;
            }
            return const <Map<String, Object?>>[];
          },
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == LocalHubMessageType.sessionDelete) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-del-${env.id}',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': const <String, Object?>{'ok': true},
                });
              });
            } else if (env.type == LocalHubMessageType.sessionHydrate &&
                env.payload['sessionId'] == 'sess-race-mid') {
              midRpcHydrateCorrId = env.id;
            }
          },
        );
        addTearDown(svc.dispose);
        await svc.init();

        // Case A: delete while hydration is suspended BEFORE sending session.hydrate.
        final preHydrate = svc.ensureSessionHydrated('sess-race-pre');
        await Future<void>.microtask(() {});
        await svc.deleteSession('sess-race-pre');
        preRpcGate.complete();
        await preHydrate;
        await svc.flushPersistedSessions();

        expect(
          sent.where(
            (e) =>
                e.type == LocalHubMessageType.sessionHydrate &&
                e.payload['sessionId'] == 'sess-race-pre',
          ),
          isEmpty,
        );
        expect(svc.isSessionHydrated('sess-race-pre'), isFalse);
        expect(
          svc.localNode!.sessions.any((s) => s.id == 'sess-race-pre'),
          isFalse,
        );
        expect(
          File(p.join(sessionsDir, 'sess-race-pre.json')).existsSync(),
          isFalse,
        );

        // Case B: delete while session.hydrate RPC is ALREADY in-flight to Rust.
        final midHydrate = svc.ensureSessionHydrated('sess-race-mid');
        while (midRpcHydrateCorrId == null) {
          await Future<void>.microtask(() {});
        }
        await svc.deleteSession('sess-race-mid');
        final deleteCountBeforeAck = sent
            .where(
              (e) =>
                  e.type == LocalHubMessageType.sessionDelete &&
                  e.payload['sessionId'] == 'sess-race-mid',
            )
            .length;
        expect(deleteCountBeforeAck, 1);

        // Now complete the in-flight hydrate ack and deliver a racing snapshot.
        events.add(<String, Object?>{
          'version': 1,
          'id': 'ack-mid-hydrate',
          'type': HubMessageType.ack,
          'nodeId': kLocalPhoneNodeId,
          'correlationId': midRpcHydrateCorrId,
          'payload': <String, Object?>{
            'ok': true,
            'session': <String, Object?>{
              'id': 'sess-race-mid',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Zombie',
              'agentId': 'agy',
              'status': 'idle',
            },
          },
        });
        await midHydrate;

        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'snap-zombie',
          'type': HubMessageType.sessionSnapshot,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-race-mid',
            'seq': 3,
            'header': <String, Object?>{
              'id': 'sess-race-mid',
              'title': 'Zombie',
              'agentId': 'agy',
              'status': 'idle',
            },
            'entries': const <Object?>[],
          },
        });
        await svc.flushPersistedSessions();

        // Must have sent cleanup session.delete after mid-RPC hydrate resolved.
        final deleteCountAfterAck = sent
            .where(
              (e) =>
                  e.type == LocalHubMessageType.sessionDelete &&
                  e.payload['sessionId'] == 'sess-race-mid',
            )
            .length;
        expect(deleteCountAfterAck, 2);
        expect(svc.isSessionHydrated('sess-race-mid'), isFalse);
        expect(
          svc.localNode!.sessions.any((s) => s.id == 'sess-race-mid'),
          isFalse,
        );
        expect(svc.sessionStore.hasSession('sess-race-mid'), isFalse);
        expect(
          File(p.join(sessionsDir, 'sess-race-mid.json')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'Blocker 2: refuses mid-RPC eviction and prevents stale pre-disconnect events from desyncing _hydratedSessionIds',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_evict_sync_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T10:00:00.000Z';
        File(p.join(sessionsDir, 'sess-evict-sync.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-evict-sync',
              title: 'Evict Sync Test',
              createdAt: ts,
              updatedAt: ts,
              seq: 4,
              entryCount: 2,
            ),
          ),
        );

        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);
        String? pendingConfigCorrId;

        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: LocalSessionStore(
            flushDebounce: Duration.zero,
            indexFlushDebounce: Duration.zero,
          ),
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.sessionConfigSet) {
              pendingConfigCorrId = env.id;
              return;
            }
            if (env.type == LocalHubMessageType.sessionHydrate ||
                env.type == LocalHubMessageType.sessionUpdate ||
                env.type == HubMessageType.promptSend) {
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
        );
        addTearDown(svc.dispose);
        await svc.init();
        await svc.ensureSessionHydrated('sess-evict-sync');
        expect(svc.isSessionHydrated('sess-evict-sync'), isTrue);

        // 1. Start an idle-session RPC (setSessionConfig) and verify eviction
        // is refused while the RPC is in-flight.
        final configFuture = svc.setSessionConfig(
          sessionId: 'sess-evict-sync',
          configId: 'model',
          value: 'model-beta',
        );
        expect(pendingConfigCorrId, isNotNull);
        expect(svc.evictColdIdleSession('sess-evict-sync'), isFalse);
        expect(svc.isSessionHydrated('sess-evict-sync'), isTrue);

        events.add(<String, Object?>{
          'version': 1,
          'id': 'ack-cfg',
          'type': HubMessageType.ack,
          'nodeId': kLocalPhoneNodeId,
          'correlationId': pendingConfigCorrId,
          'payload': const <String, Object?>{'ok': true},
        });
        await configFuture;
        await svc.flushPersistedSessions();

        // 2. Evict cleanly once idle & flushed.
        expect(svc.evictColdIdleSession('sess-evict-sync'), isTrue);
        expect(svc.isSessionHydrated('sess-evict-sync'), isFalse);

        // 3. Stale pre-disconnect snapshot and stale inventory still mentioning
        // `sess-evict-sync` MUST NOT re-add it to `_hydratedSessionIds`.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'stale-snap-after-evict',
          'type': HubMessageType.sessionSnapshot,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-evict-sync',
            'seq': 4,
            'header': <String, Object?>{
              'id': 'sess-evict-sync',
              'title': 'Evict Sync Test',
              'agentId': 'agy',
              'status': 'idle',
            },
            'entries': const <Object?>[],
          },
        });
        expect(svc.isSessionHydrated('sess-evict-sync'), isFalse);

        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'stale-inv-with-evicted',
          'type': HubMessageType.nodeInventory,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessions': <Object?>[
              <String, Object?>{
                'id': 'sess-evict-sync',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Evict Sync Test',
                'agentId': 'agy',
                'status': 'idle',
              },
            ],
          },
        });
        expect(svc.isSessionHydrated('sess-evict-sync'), isFalse);

        // Authoritative inventory without `sess-evict-sync` confirms eviction
        // while keeping the cold session visible in `localNode.sessions`.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'auth-inv-empty',
          'type': HubMessageType.nodeInventory,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessions': const <Object?>[],
          },
        });
        expect(svc.isSessionHydrated('sess-evict-sync'), isFalse);
        expect(
          svc.localNode!.sessions.any((s) => s.id == 'sess-evict-sync'),
          isTrue,
        );

        // 4. Subsequent prompt cleanly re-hydrates (2nd hydrate total) before prompt.send!
        await svc.sendPrompt(
          sessionId: 'sess-evict-sync',
          prompt: 'Back after eviction',
        );
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          hasLength(2),
        );
        expect(svc.isSessionHydrated('sess-evict-sync'), isTrue);
      },
    );

    test(
      'Blocker 3: inbound orchestration.child_completed lazily hydrates cold local parent session before forwarding',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_child_comp_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T11:00:00.000Z';
        File(p.join(sessionsDir, 'sess-parent-cold.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-parent-cold',
              title: 'Cold Parent',
              createdAt: ts,
              updatedAt: ts,
              seq: 6,
              entryCount: 2,
            ),
          ),
        );

        final sentToEngine = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: LocalSessionStore(
            flushDebounce: Duration.zero,
            indexFlushDebounce: Duration.zero,
          ),
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sentToEngine.add(env);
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
        );
        addTearDown(svc.dispose);
        await svc.init();
        expect(svc.isSessionHydrated('sess-parent-cold'), isFalse);

        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => svc,
          getMcpServer: () => throw UnimplementedError(),
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          isShareEnabled: () => true,
          getLocalNodeId: () => 'phone-node-1',
          getLocalDeviceName: () => 'Test Phone',
          getAppVersion: () => '0.1.0-test',
          isPhoneUseExposed: () => false,
          sendEnvelope: (_) {},
          sendCorrelatedRpc: (
            env, {
            Duration timeout = const Duration(seconds: 12),
            required String timeoutMessage,
          }) async => const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
        );
        addTearDown(bridge.dispose);

        final handled = bridge.handleIncomingEnvelope(
          HubEnvelope(
            type: HubMessageType.orchestrationChildCompleted,
            id: 'cc-inbound-1',
            nodeId: 'phone-node-1',
            payload: <String, Object?>{
              'parentNodeId': 'phone-node-1',
              'parentSessionId': 'sess-parent-cold',
              'sourceNodeId': 'node-desktop-1',
              'childSessionId': 'sess-child-99',
              'childTitle': 'Worker',
              'status': 'completed',
              'summary': 'All checks green.',
            },
          ),
        );
        expect(handled, isTrue);

        // Drain microtasks for async lazy hydrate -> forward.
        await pumpEventQueue();

        final hydrateIdx = sentToEngine.indexWhere(
          (e) =>
              e.type == LocalHubMessageType.sessionHydrate &&
              e.payload['sessionId'] == 'sess-parent-cold',
        );
        final ccIdx = sentToEngine.indexWhere(
          (e) => e.type == HubMessageType.orchestrationChildCompleted,
        );
        expect(hydrateIdx, greaterThanOrEqualTo(0));
        expect(ccIdx, greaterThan(hydrateIdx));
        expect(svc.isSessionHydrated('sess-parent-cold'), isTrue);
        await svc.flushPersistedSessions();
      },
    );

    test(
      'Minor 4: non-UI hydration auto-subscribes open cold local mirror so live deltas arrive',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_b2_nonui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T12:00:00.000Z';
        File(p.join(sessionsDir, 'sess-nonui.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-nonui',
              title: 'Non-UI Hydrate',
              createdAt: ts,
              updatedAt: ts,
              seq: 12,
              entryCount: 4,
            ),
          ),
        );

        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: LocalSessionStore(
            flushDebounce: Duration.zero,
            indexFlushDebounce: Duration.zero,
          ),
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sent.add(env);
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
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: svc,
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(controller.dispose);
        await svc.init();

        // Open cold chat in UI (0 Rust hydrate, 0 engine session.subscribe).
        controller.enterSession(kLocalPhoneNodeId, 'sess-nonui');
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'sess-nonui',
          trigger: HubSubscribeTrigger.manual,
        );
        expect(svc.isSessionHydrated('sess-nonui'), isFalse);
        expect(svc.isSessionSubscribedInEngine('sess-nonui'), isFalse);

        // Non-UI path hydrates the session -> PdaController auto-subscribes from seq 12.
        await svc.ensureSessionHydrated('sess-nonui');
        expect(svc.isSessionSubscribedInEngine('sess-nonui'), isTrue);
        final subEnv = sent.firstWhere(
          (e) =>
              e.type == HubMessageType.sessionSubscribe &&
              e.payload['sessionId'] == 'sess-nonui',
        );
        expect(subEnv.payload['fromSeq'], 12);

        // Subsequent live delta arrives cleanly into the open mirror.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'live-delta-13',
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-nonui',
            'seq': 13,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'live-e-13',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-26T12:05:00.000Z',
                  'text': 'Live delta after non-UI hydrate',
                  'isStreaming': false,
                },
              },
            ],
          },
        });
        await pumpEventQueue();
        expect(
          controller
              .mirrorFor(kLocalPhoneNodeId, 'sess-nonui')!
              .entries
              .any((e) => e.id == 'live-e-13'),
          isTrue,
        );
        await svc.flushPersistedSessions();
      },
    );

    test(
      'Minor 5: MCP polyglot_read_session_diffs reads older diffs from authoritative record.entries even when mirror is paginated to tail 80',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_mcp_diffs_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        const ts = '2026-12-26T12:00:00.000Z';
        final entries = List<Map<String, Object?>>.generate(120, (i) {
          if (i == 5) {
            return <String, Object?>{
              'id': 'tc-early-diff',
              'type': 'tool_call',
              'toolCallId': 'call_early_diff',
              'timestamp': ts,
              'title': 'edit_file',
              'kind': 'edit',
              'status': 'completed',
              'content': <Object?>[
                <String, Object?>{
                  'type': 'diff',
                  'path': 'lib/early_change.dart',
                  'oldText': 'final a = 1;\n',
                  'newText': 'final a = 2;\n',
                },
              ],
            };
          }
          return <String, Object?>{
            'id': 'e-$i',
            'type': i.isEven ? 'user_prompt' : 'assistant_message',
            'timestamp': ts,
            'text': 'Entry $i',
          };
        });

        File(p.join(sessionsDir, 'sess-paged-diffs.json')).writeAsStringSync(
          jsonEncode(
            _makeRawSessionJson(
              sessionId: 'sess-paged-diffs',
              title: 'Paged Diffs',
              createdAt: ts,
              updatedAt: ts,
              seq: 120,
              customEntries: entries,
            ),
          ),
        );

        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          sessionStore: LocalSessionStore(
            flushDebounce: Duration.zero,
            indexFlushDebounce: Duration.zero,
          ),
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEnvelopeSender: (_) {},
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: svc,
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(controller.dispose);
        await svc.init();

        // Open paginated mirror (tail 80 entries: indices 40..119, so index 5 is NOT in mirror!).
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'sess-paged-diffs',
          trigger: HubSubscribeTrigger.manual,
        );
        final mirror = controller.mirrorFor(
          kLocalPhoneNodeId,
          'sess-paged-diffs',
        )!;
        expect(mirror.entries, hasLength(kLocalInitialSnapshotPageSize));
        expect(
          mirror.entries.any((e) => e.id == 'tc-early-diff'),
          isFalse,
        );

        // Mirror lookup returns the paginated mirror, yet polyglot_read_session_diffs
        // MUST still recover the older diff from authoritative record.entries.
        final mirrorsForMcp = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirrorsForMcp.dispose);
        mirrorsForMcp.applyColdLocalRecord(
          nodeId: kLocalPhoneNodeId,
          record: svc.sessionStore.loadRecord('sess-paged-diffs')!,
        );
        final mcpWithMirror = PdaMcpServer(
          delegate: PdaControllerMcpDelegate(
            localAcpd: svc,
            requireLocalAcpd: () => svc,
            getMirrors: () => mirrorsForMcp,
            getTransport: () => throw UnimplementedError(),
            isDisposed: () => false,
            getAppVersion: () => '0.1.0-test',
            getLocalNodeIdentity: () =>
                LocalNodeIdentity(localEngineNodeId: kLocalPhoneNodeId),
            getLocalDeviceName: () => 'Test Phone',
            getUiMode: () => 'room',
            getAllNodes: () => <HubNodeInfo>[svc.localNode!],
            sessionConfigOptionsFor: (_, _) => const <HubRemoteConfigOption>[],
            runtimeStateFor: (_, _) => const PdaSessionRuntimeState(),
            resolveRunStatus: (_, _) => const PdaResolvedRunStatus(
              phase: PdaRunPhase.idle,
              label: 'Idle',
            ),
            sessionListenableFor: (_, _) => ValueNotifier<int>(0),
            subscribeSession: (_, _, {required trigger}) {},
            setSessionConfig: ({
              required nodeId,
              required sessionId,
              required configId,
              required value,
            }) async {},
            addLocalProject: ({required rootPath, name}) async {},
            createRemoteSession: ({
              required nodeId,
              agentId,
              projectId,
              workspacePath,
              title,
              initialPrompt,
              reasoningEffort,
              bypassPermissions = false,
              parentSessionId,
              parentNodeId,
              notifyParentOnComplete = false,
            }) async => throw UnimplementedError(),
            deleteLocalSession: (_) async {},
            setUiModeFromMcp: ({required mode, force = false}) async =>
                const <String, Object?>{'ok': true},
            wakeupGate: CrossSessionWakeupGate(),
            deliverParkedChildCompleted: (_) {},
            sendMessage: ({
              required nodeId,
              required sessionId,
              required rawInput,
              sourceNodeId,
              sourceSessionId,
              notifyParentOnComplete,
              dispatchId,
            }) async {},
          ),
        );
        addTearDown(mcpWithMirror.close);

        final diffRes = (await mcpWithMirror.executeRemoteMcpTool(
          toolName: 'polyglot_read_session_diffs',
          args: const <String, Object?>{
            'id': 'sess-paged-diffs',
            'includeContent': true,
          },
        ))!;
        expect(diffRes.isSuccess, isTrue);
        expect(diffRes.body['diffCount'], 1);
        final diffs = (diffRes.body['diffs']! as List)
            .cast<Map<String, Object?>>();
        expect(diffs.single['path'], 'lib/early_change.dart');
        await svc.flushPersistedSessions();
      },
    );

    test(
      'Minor 6: v1->v2 migration evicts overflow clean records once async disk writes complete',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_b2_v1_evict_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);

        for (var i = 0; i < 5; i++) {
          final sid = 'sess-v1-mig-$i';
          final ts = DateTime.utc(2026, 12, 10 + i, 8, 0).toIso8601String();
          File(p.join(sessionsDir, '$sid.json')).writeAsStringSync(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'sessionId': sid,
              'agentId': 'agy',
              'title': 'Legacy V1 $i',
              'createdAt': ts,
              'updatedAt': '2026-12-27T16:00:00.000Z',
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u-$i',
                  'type': 'user_prompt',
                  'timestamp': ts,
                  'text': 'Legacy prompt $i',
                },
              ],
            }),
          );
        }

        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
          maxLoadedRecords: 2,
        );
        addTearDown(store.dispose);

        final indexed = store.loadIndex();
        await store.flush();

        expect(indexed, hasLength(5));
        expect(store.indexEntries, hasLength(5));
        // Once v1->v2 migration writes complete, overflow clean records are evicted!
        expect(store.records.length, lessThanOrEqualTo(2));

        // Verify all 5 files were migrated to schemaVersion 2 on disk.
        for (var i = 0; i < 5; i++) {
          final raw =
              jsonDecode(
                    File(
                      p.join(sessionsDir, 'sess-v1-mig-$i.json'),
                    ).readAsStringSync(),
                  )
                  as Map<String, Object?>;
          expect(raw['schemaVersion'], LocalSessionRecord.currentSchemaVersion);
        }
      },
    );

    test(
      'cold local materialization and terminal settlement preserve and settle subagents (PLG-26 + Track B2)',
      () async {
        final tmp = Directory.systemTemp.createTempSync('b2_subagents_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        Directory(sessionsDir).createSync(recursive: true);
        final ts = DateTime.utc(2026, 12, 31, 10, 0).toIso8601String();
        File(p.join(sessionsDir, 'sess-sub.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': LocalSessionRecord.currentSchemaVersion,
            'sessionId': 'sess-sub',
            'agentId': 'agy',
            'title': 'Subagent Cold Test',
            'createdAt': ts,
            'updatedAt': ts,
            'seq': 4,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-1',
                'type': 'user_prompt',
                'timestamp': ts,
                'text': 'Run subagents',
              },
            ],
            'subagents': <Object?>[
              <String, Object?>{
                'id': 'sa-done',
                'title': 'Finished worker',
                'status': 'completed',
                'entryCount': 2,
              },
              <String, Object?>{
                'id': 'sa-running',
                'title': 'Interrupted worker',
                'status': 'running',
                'entryCount': 1,
              },
            ],
          }),
        );

        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          indexFlushDebounce: Duration.zero,
        );
        addTearDown(store.dispose);
        store.loadIndex();
        final loaded = store.loadRecord('sess-sub')!;

        final mirrors = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(mirrors.dispose);
        mirrors.applyColdLocalRecord(nodeId: kLocalPhoneNodeId, record: loaded);

        final mirror = mirrors.mirrorFor(kLocalPhoneNodeId, 'sess-sub')!;
        final rt = mirrors.runtimeStateFor(kLocalPhoneNodeId, 'sess-sub');
        expect(mirror.subagents, hasLength(2));
        expect(rt.subagents, hasLength(2));
        expect(mirror.subagents[0].status, SubagentStatus.completed);
        expect(mirror.subagents[1].status, SubagentStatus.cancelled);

        store.settleSessionAsTerminal('sess-sub', failed: true);
        await store.flush();
        final rawOnDisk =
            jsonDecode(
                  File(p.join(sessionsDir, 'sess-sub.json')).readAsStringSync(),
                )
                as Map<String, Object?>;
        final diskSubagents = (rawOnDisk['subagents']! as List)
            .cast<Map<String, Object?>>();
        expect(diskSubagents[0]['status'], 'completed');
        expect(diskSubagents[1]['status'], 'failed');
      },
    );
  });
}
