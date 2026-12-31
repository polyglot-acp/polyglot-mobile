import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_self_updater.dart';

void main() {
  group('LocalSessionStore', () {
    test(
      'persists created sessions, streaming deltas, affinities, and settles on cold hydrate',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_sess_store_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final store = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );

        store.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-alpha',
            nodeId: kLocalPhoneNodeId,
            title: 'Local AGY Chat',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace/demo',
            projectId: 'proj-1',
          ),
          bypassPermissions: true,
        );

        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-alpha',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'u1',
                    'type': 'user_prompt',
                    'timestamp': '2026-12-21T10:00:00Z',
                    'text': 'Check status',
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'a1',
                    'type': 'assistant_message',
                    'timestamp': '2026-12-21T10:00:01Z',
                    'text': 'Hello ',
                    'isStreaming': true,
                  },
                },
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a1',
                  'field': 'text',
                  'delta': 'from phone!',
                  'isStreaming': true,
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc1',
                    'type': 'tool_call',
                    'timestamp': '2026-12-21T10:00:02Z',
                    'toolCallId': 'call_1',
                    'title': 'bash',
                    'status': 'in_progress',
                  },
                },
                <String, Object?>{
                  'op': 'affinities_replace',
                  'providerAffinities': <String, Object?>{
                    'agy': <String, Object?>{
                      'providerId': 'agy',
                      'acpSessionId': 'acp-1234',
                    },
                  },
                },
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': <Object?>[
                    <String, Object?>{'id': 'q1', 'text': 'Next step'},
                  ],
                  'isPaused': false,
                },
              ],
            },
          ),
        );
        await store.flush();
        store.dispose();

        // Reload in a brand-new store simulating an app restart / APK upgrade.
        final reloaded = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        final all = reloaded.loadAll();
        expect(all, hasLength(1));

        final hydrate = all.single.toHydratePayload();
        expect(hydrate['sessionId'], 'sess-alpha');
        expect(hydrate['agentId'], 'agy');
        expect(hydrate['workspacePath'], '/workspace/demo');
        expect(hydrate['bypassPermissions'], isTrue);
        expect(hydrate['initialSeq'], 2);

        final affinities = hydrate['providerAffinities']! as Map;
        expect((affinities['agy'] as Map)['acpSessionId'], 'acp-1234');

        // Queued prompts are restored paused with reason 'restored'.
        expect(hydrate['isQueuePaused'], isTrue);
        expect(hydrate['queuePauseReason'], 'restored');

        // Streaming assistant message & in-progress tool are settled cleanly.
        final entries = (hydrate['entries']! as List).cast<Map<String, Object?>>();
        expect(entries, hasLength(3));
        expect(entries[1]['text'], 'Hello from phone!');
        expect(entries[1]['isStreaming'], isFalse);
        expect(entries[2]['status'], 'failed');

        reloaded.deleteSession('sess-alpha');
        await reloaded.flush();
        expect(reloaded.loadAll(), isEmpty);
        reloaded.dispose();
      },
    );

    test('sanitizes unsafe session IDs against path traversal', () {
      expect(
        LocalSessionStore.safeFileNameForSession('sess_abc-123'),
        'sess_abc-123.json',
      );
      final traversal = LocalSessionStore.safeFileNameForSession(
        '../../etc/passwd',
      );
      expect(traversal.contains('/'), isFalse);
      expect(traversal.contains('..'), isFalse);
      expect(traversal.endsWith('.json'), isTrue);
    });

    test(
      'normalizes execute tool_call command and output on delta ingestion, disk reload, and cold hydration',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_tool_norm_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
        );

        store.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-norm-1',
            nodeId: kLocalPhoneNodeId,
            title: 'Tool Normalization',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace',
          ),
        );

        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-norm-1',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-1',
                    'type': 'tool_call',
                    'toolCallId': 'call_1',
                    'kind': 'execute',
                    'title': 'bash',
                    'status': 'in_progress',
                    'rawInput': <String, Object?>{
                      'CommandLine': 'git log -n 3 --oneline',
                    },
                  },
                },
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'toolCallId': 'call_1',
                  'status': 'completed',
                  'rawOutput': <String, Object?>{
                    'stdout': 'abc1234 fix(mobile): normalize tool calls\n',
                    'exitCode': 0,
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-2',
                    'type': 'tool_call',
                    'toolCallId': 'call_2',
                    'kind': 'execute',
                    'title': 'uname -a',
                    'status': 'completed',
                    'content': <Object?>[
                      <String, Object?>{
                        'type': 'content',
                        'content': <String, Object?>{
                          'type': 'text',
                          'text': 'Linux localhost aarch64',
                        },
                      },
                    ],
                  },
                },
              ],
            },
          ),
        );
        await store.flush();
        store.dispose();

        // Write a legacy persisted session JSON lacking top-level command/output.
        final legacyFile = File(p.join(sessionsDir, 'sess-legacy-raw.json'));
        legacyFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'sessionId': 'sess-legacy-raw',
            'agentId': 'agy',
            'title': 'Legacy Raw',
            'entries': <Object?>[
              <String, Object?>{
                'id': 'tc-old',
                'type': 'tool_call',
                'toolCallId': 'call_old',
                'kind': 'execute',
                'title': 'bash',
                'status': 'completed',
                'rawInput': <String, Object?>{'cmd': 'pwd'},
                'rawOutput': <String, Object?>{'output': '/workspace\n'},
              },
            ],
          }),
        );

        // Reload in a brand-new LocalSessionStore simulating restart.
        final reloaded = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
        );
        reloaded.loadAll();

        final normHydrate = reloaded.records['sess-norm-1']!.toHydratePayload();
        final normEntries =
            (normHydrate['entries']! as List).cast<Map<String, Object?>>();
        expect(normEntries[0]['command'], 'git log -n 3 --oneline');
        expect(
          normEntries[0]['output'],
          'abc1234 fix(mobile): normalize tool calls\n',
        );
        // Title-only execute rows without rawInput keep command null (UI handles title fallback).
        expect(normEntries[1]['command'], isNull);
        expect(normEntries[1]['output'], 'Linux localhost aarch64');

        // HubRemoteTranscriptEntry deserialization from hydrated entries has parity.
        final hydratedEntry0 = HubRemoteTranscriptEntry.fromJson(normEntries[0]);
        expect(hydratedEntry0.command, 'git log -n 3 --oneline');
        expect(
          hydratedEntry0.output,
          'abc1234 fix(mobile): normalize tool calls\n',
        );

        final legacyHydrate =
            reloaded.records['sess-legacy-raw']!.toHydratePayload();
        final legacyEntry =
            ((legacyHydrate['entries']! as List).single! as Map<String, Object?>);
        expect(legacyEntry['command'], 'pwd');
        expect(legacyEntry['output'], '/workspace\n');

        // tool_output_append targeting field='output' must not double-append.
        reloaded.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-norm-1',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'tool_output_append',
                  'entryId': 'tc-2',
                  'field': 'output',
                  'delta': '\nextra line',
                },
              ],
            },
          ),
        );
        final afterAppend = reloaded.records['sess-norm-1']!.entries[1];
        expect(afterAppend['output'], 'Linux localhost aarch64\nextra line');

        reloaded.dispose();
      },
    );

    test(
      'skips disk rewrites when re-ingesting an unchanged cold-restored session.snapshot',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_snap_noop_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        const createdAt = '2026-12-20T09:00:00.000Z';
        const updatedAt = '2026-12-21T10:30:00.000Z';

        final configOptions = <Map<String, Object?>>[
          <String, Object?>{
            'id': 'model',
            'category': 'model',
            'currentValue': 'model-pro',
            'options': <Object?>[
              <String, Object?>{'value': 'model-pro', 'name': 'Model Pro'},
            ],
          },
        ];

        // Seed a clean v2 persisted session + provider_config_cache on disk.
        Directory(sessionsDir).createSync(recursive: true);
        File(p.join(sessionsDir, 'sess-heavy.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': LocalSessionRecord.currentSchemaVersion,
            'sessionId': 'sess-heavy',
            'agentId': 'agy',
            'projectId': 'proj-demo',
            'workspacePath': '/workspace/demo',
            'title': 'Heavy Local Chat',
            'pinned': false,
            'createdAt': createdAt,
            'updatedAt': updatedAt,
            'seq': 42,
            'bypassPermissions': true,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'type': 'user_prompt',
                'timestamp': createdAt,
                'text': 'Inspect workspace',
              },
              <String, Object?>{
                'id': 'tc1',
                'type': 'tool_call',
                'toolCallId': 'call-1',
                'kind': 'execute',
                'title': 'bash',
                'status': 'completed',
                'command': 'git status -s',
                'output': 'M lib/app.dart\n',
                'rawInput': <String, Object?>{'CommandLine': 'git status -s'},
                'rawOutput': <String, Object?>{'stdout': 'M lib/app.dart\n'},
                'timestamp': '2026-12-21T10:29:00.000Z',
              },
              <String, Object?>{
                'id': 'a1',
                'type': 'assistant_message',
                'timestamp': updatedAt,
                'text': 'All clean.',
                'isStreaming': false,
                'error': null,
              },
            ],
            'plan': <Object?>[
              <String, Object?>{'step': 'Verify status', 'status': 'completed'},
            ],
            'configOptions': configOptions,
            'availableCommands': <Object?>[
              <String, Object?>{'name': 'compact', 'description': 'Compact'},
            ],
            'providerAffinities': <String, Object?>{
              'agy': <String, Object?>{
                'providerId': 'agy',
                'acpSessionId': 'acp-heavy-1',
              },
            },
            'queuedPrompts': const <Object?>[],
            'isQueuePaused': false,
            'usage': <String, Object?>{
              'inputTokens': 1200,
              'outputTokens': 350,
              'compactionInProgress': false,
            },
          }),
        );
        File(
          p.join(sessionsDir, 'provider_config_cache.json'),
        ).writeAsStringSync(jsonEncode(<String, Object?>{'agy': configOptions}));

        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
        );
        store.loadAll();
        expect(store.diskWriteEnqueueCountForTesting, 0);

        // Simulate realistic cold-restored local `session.snapshot` emitted by
        // `acpd-core`: omits null `error`, omits default-false `isStreaming`,
        // omits derived `command`/`output` on `tool_call`, omits empty
        // `sideBranches`/`queuedPrompts`, and carries a fresh `now` updatedAt.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-heavy',
              'seq': 42,
              'bypassPermissions': true,
              'header': <String, Object?>{
                'id': 'sess-heavy',
                'agentId': 'agy',
                'projectId': 'proj-demo',
                'workspacePath': '/workspace/demo',
                'title': 'Heavy Local Chat',
                'status': 'idle',
                'updatedAt': DateTime.now().toUtc().toIso8601String(),
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'type': 'user_prompt',
                  'timestamp': createdAt,
                  'text': 'Inspect workspace',
                },
                <String, Object?>{
                  'id': 'tc1',
                  'type': 'tool_call',
                  'toolCallId': 'call-1',
                  'kind': 'execute',
                  'title': 'bash',
                  'status': 'completed',
                  'rawInput': <String, Object?>{'CommandLine': 'git status -s'},
                  'rawOutput': <String, Object?>{'stdout': 'M lib/app.dart\n'},
                  'timestamp': '2026-12-21T10:29:00.000Z',
                },
                <String, Object?>{
                  'id': 'a1',
                  'type': 'assistant_message',
                  'timestamp': updatedAt,
                  'text': 'All clean.',
                },
              ],
              'plan': <Object?>[
                <String, Object?>{
                  'step': 'Verify status',
                  'status': 'completed',
                },
              ],
              'configOptions': configOptions,
              'availableCommands': <Object?>[
                <String, Object?>{'name': 'compact', 'description': 'Compact'},
              ],
              'providerAffinities': <String, Object?>{
                'agy': <String, Object?>{
                  'providerId': 'agy',
                  'acpSessionId': 'acp-heavy-1',
                },
              },
              'isQueuePaused': false,
              'usage': <String, Object?>{
                'inputTokens': 1200,
                'outputTokens': 350,
                'compactionInProgress': false,
              },
            },
          ),
        );

        await store.flush();
        expect(store.skippedNoOpSnapshotCountForTesting, 1);
        expect(store.diskWriteEnqueueCountForTesting, 0);
        expect(store.records['sess-heavy']!.updatedAt, updatedAt);

        // Re-opening an already-settled errored session also performs 0 writes.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-heavy',
              'seq': 42,
              'header': <String, Object?>{
                'id': 'sess-heavy',
                'agentId': 'agy',
                'projectId': 'proj-demo',
                'workspacePath': '/workspace/demo',
                'title': 'Heavy Local Chat',
                'status': 'error',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'type': 'user_prompt',
                  'timestamp': createdAt,
                  'text': 'Inspect workspace',
                },
                <String, Object?>{
                  'id': 'tc1',
                  'type': 'tool_call',
                  'toolCallId': 'call-1',
                  'kind': 'execute',
                  'title': 'bash',
                  'status': 'completed',
                  'rawInput': <String, Object?>{'CommandLine': 'git status -s'},
                  'rawOutput': <String, Object?>{'stdout': 'M lib/app.dart\n'},
                  'timestamp': '2026-12-21T10:29:00.000Z',
                },
                <String, Object?>{
                  'id': 'a1',
                  'type': 'assistant_message',
                  'timestamp': updatedAt,
                  'text': 'All clean.',
                  'isStreaming': false,
                },
              ],
            },
          ),
        );
        await store.flush();
        expect(store.skippedNoOpSnapshotCountForTesting, 2);
        expect(store.diskWriteEnqueueCountForTesting, 0);

        store.dispose();
      },
    );

    test(
      'writes cleanly whenever session.snapshot changes persisted state or targets a new or dirty session',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_snap_write_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
        );

        Map<String, Object?> baseSnapshot({
          int seq = 5,
          String title = 'Session One',
          bool isStreaming = false,
          List<Map<String, Object?>>? entries,
          List<Map<String, Object?>>? configOptions,
          List<Map<String, Object?>>? sideBranches,
          List<Map<String, Object?>>? queuedPrompts,
          Map<String, Object?>? usage,
        }) => <String, Object?>{
          'sessionId': 'sess-change',
          'seq': seq,
          'header': <String, Object?>{
            'id': 'sess-change',
            'agentId': 'agy',
            'workspacePath': '/workspace/demo',
            'title': title,
            'status': 'idle',
          },
          'entries': entries ??
              <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'a1',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-21T10:00:00.000Z',
                  'text': 'Initial',
                  'isStreaming': isStreaming,
                },
              ],
          'configOptions': ?configOptions,
          'sideBranches': ?sideBranches,
          'queuedPrompts': ?queuedPrompts,
          'usage': ?usage,
        };

        void sendSnap(Map<String, Object?> payload) {
          store.ingestEnvelope(
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              nodeId: kLocalPhoneNodeId,
              payload: payload,
            ),
          );
        }

        // 1. First-time unsaved session MUST write.
        sendSnap(baseSnapshot(isStreaming: true));
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 1);

        // 2. Streaming settlement (`isStreaming: true -> false`) MUST write.
        sendSnap(baseSnapshot(isStreaming: false));
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 2);

        // 3. Repeating identical settled snapshot skips write.
        sendSnap(baseSnapshot(isStreaming: false));
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 2);
        expect(store.skippedNoOpSnapshotCountForTesting, 1);

        // 4. Seq bump MUST write.
        sendSnap(baseSnapshot(seq: 6));
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 3);

        // 5. Title change MUST write.
        sendSnap(baseSnapshot(seq: 6, title: 'Renamed Title'));
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 4);

        // 6. New entry MUST write.
        final twoEntries = <Map<String, Object?>>[
          <String, Object?>{
            'id': 'a1',
            'type': 'assistant_message',
            'timestamp': '2026-12-21T10:00:00.000Z',
            'text': 'Initial',
            'isStreaming': false,
          },
          <String, Object?>{
            'id': 'u2',
            'type': 'user_prompt',
            'timestamp': '2026-12-21T10:01:00.000Z',
            'text': 'Follow up',
          },
        ];
        sendSnap(baseSnapshot(seq: 6, title: 'Renamed Title', entries: twoEntries));
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 5);

        // 7. Side branch addition AND removal (via omitted field) MUST write.
        sendSnap(
          baseSnapshot(
            seq: 6,
            title: 'Renamed Title',
            entries: twoEntries,
            sideBranches: <Map<String, Object?>>[
              <String, Object?>{'branchId': 'br-1', 'status': 'active'},
            ],
          ),
        );
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 6);
        sendSnap(
          baseSnapshot(seq: 6, title: 'Renamed Title', entries: twoEntries),
        );
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 7);

        // 8. Queue change, usage change, and configOptions change MUST write.
        sendSnap(
          baseSnapshot(
            seq: 6,
            title: 'Renamed Title',
            entries: twoEntries,
            queuedPrompts: <Map<String, Object?>>[
              <String, Object?>{'id': 'q1', 'text': 'Next'},
            ],
          ),
        );
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 8);

        sendSnap(
          baseSnapshot(
            seq: 6,
            title: 'Renamed Title',
            entries: twoEntries,
            queuedPrompts: <Map<String, Object?>>[
              <String, Object?>{'id': 'q1', 'text': 'Next'},
            ],
            usage: <String, Object?>{'inputTokens': 900, 'outputTokens': 100},
          ),
        );
        await store.flush();
        expect(store.diskWriteEnqueueCountForTesting, 9);

        sendSnap(
          baseSnapshot(
            seq: 6,
            title: 'Renamed Title',
            entries: twoEntries,
            queuedPrompts: <Map<String, Object?>>[
              <String, Object?>{'id': 'q1', 'text': 'Next'},
            ],
            usage: <String, Object?>{'inputTokens': 900, 'outputTokens': 100},
            configOptions: <Map<String, Object?>>[
              <String, Object?>{
                'id': 'model',
                'currentValue': 'model-fast',
              },
            ],
          ),
        );
        await store.flush();
        // +1 for session JSON, +1 for provider_config_cache.json.
        expect(store.diskWriteEnqueueCountForTesting, 11);

        store.dispose();

        // 9. Pending dirty debounced delta MUST NOT be skipped by a matching snapshot.
        final debouncedStore = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: const Duration(hours: 1),
        );
        debouncedStore.loadAll();
        final writesAfterLoad = debouncedStore.diskWriteEnqueueCountForTesting;
        debouncedStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-change',
              'seq': 7,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a1',
                  'delta': ' updated',
                },
              ],
            },
          ),
        );
        expect(debouncedStore.hasPendingDebouncedFlush('sess-change'), isTrue);
        expect(debouncedStore.diskWriteEnqueueCountForTesting, writesAfterLoad);

        // Snapshot matches in-memory dirty record, but disk is still stale -> MUST flush.
        debouncedStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-change',
              'seq': 7,
              'header': <String, Object?>{
                'id': 'sess-change',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Renamed Title',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'a1',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-21T10:00:00.000Z',
                  'text': 'Initial updated',
                  'isStreaming': false,
                },
                twoEntries[1],
              ],
              'queuedPrompts': <Object?>[
                <String, Object?>{'id': 'q1', 'text': 'Next'},
              ],
              'usage': <String, Object?>{
                'inputTokens': 900,
                'outputTokens': 100,
              },
              'configOptions': <Object?>[
                <String, Object?>{
                  'id': 'model',
                  'currentValue': 'model-fast',
                },
              ],
            },
          ),
        );
        await debouncedStore.flush();
        expect(
          debouncedStore.diskWriteEnqueueCountForTesting,
          greaterThan(writesAfterLoad),
        );
        expect(debouncedStore.hasPendingDebouncedFlush('sess-change'), isFalse);

        final diskRaw = jsonDecode(
          File(p.join(sessionsDir, 'sess-change.json')).readAsStringSync(),
        ) as Map<String, Object?>;
        final diskEntries = (diskRaw['entries']! as List)
            .cast<Map<String, Object?>>();
        expect(diskEntries.first['text'], 'Initial updated');

        debouncedStore.dispose();
      },
    );

    test(
      'handles async write failures, queuePauseReason clearing, non-persisted seq advances, default-false usage keys, and error-header settlement without aliasing',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_snap_edge_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');

        // --- 1. Failed async disk write must NOT poison `_persistedOnDisk` ---
        var failNextWrite = true;
        var successfulWrites = 0;
        final failingStore = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
          writeFileOverride: (target, payload) async {
            if (failNextWrite) {
              throw const FileSystemException('Simulated disk full');
            }
            await target.parent.create(recursive: true);
            await target.writeAsString(payload, flush: true);
            successfulWrites++;
          },
        );

        final baseSnap = HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: kLocalPhoneNodeId,
          payload: <String, Object?>{
            'sessionId': 'sess-fail-write',
            'seq': 3,
            'header': <String, Object?>{
              'id': 'sess-fail-write',
              'agentId': 'agy',
              'workspacePath': '/workspace/demo',
              'title': 'Retry Persistence',
              'status': 'idle',
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'type': 'user_prompt',
                'timestamp': '2026-12-21T10:00:00.000Z',
                'text': 'Persist me',
              },
            ],
            'usage': <String, Object?>{
              'inputTokens': 500,
              'outputTokens': 100,
              'compactionInProgress': false,
              'contextUsagePendingRefresh': false,
            },
          },
        );

        failingStore.ingestEnvelope(baseSnap);
        await failingStore.flush();
        expect(successfulWrites, 0);
        expect(failingStore.diskWriteEnqueueCountForTesting, 1);

        // Retry with the exact same snapshot after disk recovers: MUST write (not skip)!
        failNextWrite = false;
        failingStore.ingestEnvelope(baseSnap);
        await failingStore.flush();
        expect(successfulWrites, 1);
        expect(failingStore.diskWriteEnqueueCountForTesting, 2);
        expect(failingStore.skippedNoOpSnapshotCountForTesting, 0);

        // --- 2. Cold-hydrated `usage` omitting default-false keys skips write ---
        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 3,
              'header': <String, Object?>{
                'id': 'sess-fail-write',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Retry Persistence',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'type': 'user_prompt',
                  'timestamp': '2026-12-21T10:00:00.000Z',
                  'text': 'Persist me',
                },
              ],
              'usage': <String, Object?>{
                'inputTokens': 500,
                'outputTokens': 100,
              },
            },
          ),
        );
        await failingStore.flush();
        expect(successfulWrites, 1);
        expect(failingStore.skippedNoOpSnapshotCountForTesting, 1);

        // --- 3. Non-persisted delta advances in-memory seq, but follow-up snapshot at new seq STILL writes ---
        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 4,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'running'},
              ],
            },
          ),
        );
        expect(failingStore.records['sess-fail-write']!.seq, 4);
        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 4,
              'header': <String, Object?>{
                'id': 'sess-fail-write',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Retry Persistence',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'type': 'user_prompt',
                  'timestamp': '2026-12-21T10:00:00.000Z',
                  'text': 'Persist me',
                },
              ],
              'usage': <String, Object?>{
                'inputTokens': 500,
                'outputTokens': 100,
              },
            },
          ),
        );
        await failingStore.flush();
        expect(successfulWrites, 2);

        // --- 4. Unpausing queue (`isQueuePaused: false`, omitted reason) clears stale `queuePauseReason` ---
        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 5,
              'isQueuePaused': true,
              'queuePauseReason': 'restored',
              'header': <String, Object?>{
                'id': 'sess-fail-write',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Retry Persistence',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'type': 'user_prompt',
                  'timestamp': '2026-12-21T10:00:00.000Z',
                  'text': 'Persist me',
                },
              ],
            },
          ),
        );
        await failingStore.flush();
        expect(failingStore.records['sess-fail-write']!.isQueuePaused, isTrue);
        expect(
          failingStore.records['sess-fail-write']!.queuePauseReason,
          'restored',
        );
        final writesBeforeUnpause = successfulWrites;

        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 5,
              'isQueuePaused': false,
              'header': <String, Object?>{
                'id': 'sess-fail-write',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Retry Persistence',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u1',
                  'type': 'user_prompt',
                  'timestamp': '2026-12-21T10:00:00.000Z',
                  'text': 'Persist me',
                },
              ],
            },
          ),
        );
        await failingStore.flush();
        expect(successfulWrites, writesBeforeUnpause + 1);
        expect(failingStore.records['sess-fail-write']!.isQueuePaused, isFalse);
        expect(
          failingStore.records['sess-fail-write']!.queuePauseReason,
          isNull,
        );

        // --- 5. Error-header snapshot omitting `entries` settles open entry without aliasing `existing.entries` ---
        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 6,
              'header': <String, Object?>{
                'id': 'sess-fail-write',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Retry Persistence',
                'status': 'running',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'tc-open',
                  'type': 'tool_call',
                  'toolCallId': 'call-open',
                  'title': 'bash',
                  'status': 'in_progress',
                  'timestamp': '2026-12-21T10:05:00.000Z',
                },
              ],
            },
          ),
        );
        await failingStore.flush();
        final writesBeforeErrorSnap = successfulWrites;

        // Error snapshot omits `entries`; must clone & settle without mutating
        // `existing.entries` in place, detect the change, and write to disk.
        failingStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-fail-write',
              'seq': 6,
              'header': <String, Object?>{
                'id': 'sess-fail-write',
                'agentId': 'agy',
                'workspacePath': '/workspace/demo',
                'title': 'Retry Persistence',
                'status': 'error',
              },
            },
          ),
        );
        await failingStore.flush();
        expect(successfulWrites, writesBeforeErrorSnap + 1);
        expect(
          failingStore.records['sess-fail-write']!.entries.single['status'],
          'failed',
        );

        failingStore.dispose();
      },
    );
  });

  group('LocalAcpdService cold-resume hydration', () {
    test(
      'init indexes persisted local sessions lazily without eager session.hydrate and hydrates on demand',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_hydrate_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // Pre-populate a persisted local session on disk.
        final preStore = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        preStore.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-restored-1',
            nodeId: kLocalPhoneNodeId,
            title: 'Previous Mobile Chat',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace',
          ),
          bypassPermissions: true,
        );
        await preStore.flush();
        preStore.dispose();

        final events = StreamController<Map<String, Object?>>.broadcast();
        final sent = <HubEnvelope>[];
        late final LocalAcpdService svc;
        svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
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
                  'id': 'ack-hydrate-1',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'detail': 'session_hydrated',
                    'session': <String, Object?>{
                      'id': env.payload['sessionId'],
                      'nodeId': kLocalPhoneNodeId,
                      'title': env.payload['title'],
                      'agentId': env.payload['agentId'],
                      'status': 'idle',
                      'workspacePath': env.payload['workspacePath'],
                    },
                  },
                });
              });
            }
          },
        );

        await svc.init();

        // Cold boot populates localNode.sessions from the lightweight index
        // with ZERO eager `session.hydrate` RPCs.
        expect(
          sent.any((e) => e.type == LocalHubMessageType.sessionHydrate),
          isFalse,
        );
        expect(svc.isSessionHydrated('sess-restored-1'), isFalse);
        expect(svc.localNode?.sessions, hasLength(1));
        expect(svc.localNode?.sessions.single.id, 'sess-restored-1');
        expect(svc.localNode?.sessions.single.title, 'Previous Mobile Chat');

        // Lazy hydration replays `session.hydrate` on demand once.
        await svc.ensureSessionHydrated('sess-restored-1');
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionHydrate),
          hasLength(1),
        );
        expect(svc.isSessionHydrated('sess-restored-1'), isTrue);

        svc.dispose();
        await events.close();
      },
    );

    test(
      'cold hydration, no-op snapshots, and scrambled node.inventory never clobber updatedAt or ordering',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_updated_at_preserve_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final sessionsDir = Directory(p.join(tmp.path, 'local_sessions'))
          ..createSync(recursive: true);

        const tsOldest = '2026-12-23T08:00:00.000Z';
        const tsMiddle = '2026-12-25T12:30:00.000Z';
        const tsNewest = '2026-12-27T15:00:00.000Z';

        void writeV2(String id, String title, String updatedAt, int seq) {
          File(p.join(sessionsDir.path, '$id.json')).writeAsStringSync(
            jsonEncode(<String, Object?>{
              'schemaVersion': LocalSessionRecord.currentSchemaVersion,
              'sessionId': id,
              'agentId': 'agy',
              'title': title,
              'createdAt': updatedAt,
              'updatedAt': updatedAt,
              'seq': seq,
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u-$id',
                  'type': 'user_prompt',
                  'timestamp': updatedAt,
                  'text': 'Hello $id',
                },
              ],
            }),
          );
        }

        writeV2('sess-oldest', '4 Days Ago', tsOldest, 3);
        writeV2('sess-middle', '2 Days Ago', tsMiddle, 5);
        writeV2('sess-newest', 'Active Recent', tsNewest, 9);

        final events = StreamController<Map<String, Object?>>.broadcast();
        final nowIso = DateTime.now().toUtc().toIso8601String();
        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            if (env.type == LocalHubMessageType.sessionHydrate) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-${env.id}',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'detail': 'session_hydrated',
                    'session': <String, Object?>{
                      'id': env.payload['sessionId'],
                      'nodeId': kLocalPhoneNodeId,
                      'title': env.payload['title'],
                      'agentId': env.payload['agentId'],
                      'status': 'idle',
                      'workspacePath': env.payload['workspacePath'] ?? '',
                      'entryCount': 1,
                      // Simulate engine returning hydrate-time `now` instead of historical updatedAt.
                      'updatedAt': nowIso,
                    },
                  },
                });
              });
            }
          },
        );

        await svc.init();

        // 1. After cold hydration, order is newest-first with authoritative timestamps.
        expect(
          svc.localNode!.sessions.map((s) => s.id).toList(),
          <String>['sess-newest', 'sess-middle', 'sess-oldest'],
        );
        expect(
          svc.localNode!.sessions[0].updatedAt?.toUtc().toIso8601String(),
          tsNewest,
        );
        expect(
          svc.localNode!.sessions[1].updatedAt?.toUtc().toIso8601String(),
          tsMiddle,
        );
        expect(
          svc.localNode!.sessions[2].updatedAt?.toUtc().toIso8601String(),
          tsOldest,
        );

        // 2. Follow-up no-op session.snapshot (one carrying `now`, one omitting updatedAt).
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'snap-oldest',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': nowIso,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-oldest',
            'seq': 3,
            'header': <String, Object?>{
              'id': 'sess-oldest',
              'agentId': 'agy',
              'title': '4 Days Ago',
              'status': 'idle',
              'entryCount': 1,
              'updatedAt': nowIso,
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-sess-oldest',
                'type': 'user_prompt',
                'timestamp': tsOldest,
                'text': 'Hello sess-oldest',
              },
            ],
          },
        });
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'snap-middle',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': nowIso,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-middle',
            'seq': 5,
            'header': <String, Object?>{
              'id': 'sess-middle',
              'agentId': 'agy',
              'title': '2 Days Ago',
              'status': 'idle',
              'entryCount': 1,
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-sess-middle',
                'type': 'user_prompt',
                'timestamp': tsMiddle,
                'text': 'Hello sess-middle',
              },
            ],
          },
        });

        // 3. Scrambled `node.inventory` carrying `now` for every session.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'inv-1',
          'type': HubMessageType.nodeInventory,
          'timestamp': nowIso,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessions': <Object?>[
              <String, Object?>{
                'id': 'sess-oldest',
                'nodeId': kLocalPhoneNodeId,
                'title': '4 Days Ago',
                'agentId': 'agy',
                'status': 'idle',
                'updatedAt': nowIso,
              },
              <String, Object?>{
                'id': 'sess-newest',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Active Recent',
                'agentId': 'agy',
                'status': 'idle',
                'updatedAt': nowIso,
              },
              <String, Object?>{
                'id': 'sess-middle',
                'nodeId': kLocalPhoneNodeId,
                'title': '2 Days Ago',
                'agentId': 'agy',
                'status': 'idle',
                'updatedAt': nowIso,
              },
            ],
          },
        });

        expect(
          svc.localNode!.sessions.map((s) => s.id).toList(),
          <String>['sess-newest', 'sess-middle', 'sess-oldest'],
        );
        expect(
          svc.localNode!.sessions[0].updatedAt?.toUtc().toIso8601String(),
          tsNewest,
        );
        expect(
          svc.localNode!.sessions[1].updatedAt?.toUtc().toIso8601String(),
          tsMiddle,
        );
        expect(
          svc.localNode!.sessions[2].updatedAt?.toUtc().toIso8601String(),
          tsOldest,
        );

        await svc.flushPersistedSessions();

        // Persisted JSON files on disk must retain their exact original timestamps.
        for (final pair in <({String id, String expected})>[
          (id: 'sess-oldest', expected: tsOldest),
          (id: 'sess-middle', expected: tsMiddle),
          (id: 'sess-newest', expected: tsNewest),
        ]) {
          final raw = jsonDecode(
            File(p.join(sessionsDir.path, '${pair.id}.json')).readAsStringSync(),
          ) as Map<String, Object?>;
          expect(raw['updatedAt'], pair.expected);
        }

        svc.dispose();
        await events.close();
      },
    );

    test(
      'schemaVersion 1 -> 2 self-heal migration restores updatedAt from transcript entries once',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_v1_v2_migrate_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final sessionsDir = Directory(p.join(tmp.path, 'local_sessions'))
          ..createSync(recursive: true);

        const corruptedNow = '2026-12-27T16:27:08.528Z';

        // v1 session with mainline + side-branch entries (branch entry is newest).
        File(p.join(sessionsDir.path, 'sess-v1-entries.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'sessionId': 'sess-v1-entries',
            'agentId': 'agy',
            'title': 'Corrupted Transcript',
            'createdAt': '2026-12-20T01:00:00Z',
            'updatedAt': corruptedNow,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'e1',
                'type': 'user_prompt',
                'timestamp': '2026-12-22T08:00:00Z',
                'text': 'first',
              },
              <String, Object?>{
                'id': 'e2',
                'type': 'assistant_message',
                'timestamp': '2026-12-23T09:45:12Z',
                'text': 'second',
              },
            ],
            'sideBranches': <Object?>[
              <String, Object?>{
                'id': 'br-1',
                'entries': <Object?>[
                  <String, Object?>{
                    'id': 'be1',
                    'type': 'assistant_message',
                    'timestamp': '2026-12-23T11:20:00Z',
                    'text': 'branch reply',
                  },
                ],
              },
            ],
          }),
        );

        // v1 empty session (missing schemaVersion defaults to 1): falls back to createdAt.
        File(p.join(sessionsDir.path, 'sess-v1-empty.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'sessionId': 'sess-v1-empty',
            'agentId': 'agy',
            'title': 'Corrupted Empty',
            'createdAt': '2026-12-24T05:00:00.000Z',
            'updatedAt': '2026-12-27T16:27:08.572Z',
            'entries': const <Object?>[],
          }),
        );

        // Already-v2 session whose updatedAt intentionally leads its last entry.
        File(p.join(sessionsDir.path, 'sess-v2-clean.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 2,
            'sessionId': 'sess-v2-clean',
            'agentId': 'agy',
            'title': 'Already V2',
            'createdAt': '2026-12-21T00:00:00.000Z',
            'updatedAt': '2026-12-26T18:00:00.000Z',
            'entries': <Object?>[
              <String, Object?>{
                'id': 'v2e1',
                'type': 'user_prompt',
                'timestamp': '2026-12-25T10:00:00.000Z',
                'text': 'keep my v2 timestamp',
              },
            ],
          }),
        );

        final store = LocalSessionStore(
          sessionsDir: sessionsDir.path,
          flushDebounce: Duration.zero,
        );
        final loaded = store.loadAll();
        await store.flush();

        expect(
          loaded.map((r) => r.sessionId).toList(),
          <String>['sess-v2-clean', 'sess-v1-empty', 'sess-v1-entries'],
        );
        expect(
          store.records['sess-v1-entries']!.updatedAt,
          '2026-12-23T11:20:00.000Z',
        );
        expect(
          store.records['sess-v1-empty']!.updatedAt,
          '2026-12-24T05:00:00.000Z',
        );
        expect(
          store.records['sess-v2-clean']!.updatedAt,
          '2026-12-26T18:00:00.000Z',
        );

        // Verify migrated files were persisted as schemaVersion: 2 on disk.
        final diskEntries = jsonDecode(
          File(
            p.join(sessionsDir.path, 'sess-v1-entries.json'),
          ).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(diskEntries['schemaVersion'], 2);
        expect(diskEntries['updatedAt'], '2026-12-23T11:20:00.000Z');

        final diskEmpty = jsonDecode(
          File(
            p.join(sessionsDir.path, 'sess-v1-empty.json'),
          ).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(diskEmpty['schemaVersion'], 2);
        expect(diskEmpty['updatedAt'], '2026-12-24T05:00:00.000Z');
        store.dispose();

        // Reload a second time: v2 records are not re-migrated.
        final reloaded = LocalSessionStore(
          sessionsDir: sessionsDir.path,
          flushDebounce: Duration.zero,
        );
        reloaded.loadAll();
        expect(
          reloaded.records['sess-v2-clean']!.updatedAt,
          '2026-12-26T18:00:00.000Z',
        );
        reloaded.dispose();
      },
    );

    test(
      'live session.delta (entry_append and text_append) still advances updatedAt while metadata/rename preserves it',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_delta_advances_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final store = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        final historical = DateTime.utc(2026, 12, 20, 10, 0);
        store.recordCreatedSession(
          HubRemoteSession(
            id: 'sess-live',
            nodeId: kLocalPhoneNodeId,
            title: 'Old Session',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace',
            updatedAt: historical,
          ),
        );

        // Rename/pin and duplicate recordCreatedSession must preserve updatedAt.
        store.recordMetadataUpdate(
          'sess-live',
          title: 'Renamed Session',
          pinned: true,
        );
        store.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-live',
            nodeId: kLocalPhoneNodeId,
            title: 'Renamed Session',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace',
          ),
        );
        expect(store.records['sess-live']!.sortTimestamp(), historical);

        // Live entry_append advances updatedAt.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-live',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'a-live-1',
                    'type': 'assistant_message',
                    'timestamp': DateTime.now().toUtc().toIso8601String(),
                    'text': 'Hello',
                    'isStreaming': true,
                  },
                },
              ],
            },
          ),
        );
        final afterAppend = store.records['sess-live']!.sortTimestamp();
        expect(afterAppend.isAfter(historical), isTrue);

        // Live text_append also advances updatedAt.
        final baseline = DateTime.utc(2026, 12, 21, 10, 0);
        store.records['sess-live']!.updatedAt = baseline.toIso8601String();
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-live',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a-live-1',
                  'delta': ' world!',
                },
              ],
            },
          ),
        );
        expect(
          store.records['sess-live']!.sortTimestamp().isAfter(baseline),
          isTrue,
        );

        await store.flush();
        store.dispose();
      },
    );

    test(
      'disconnectSession settles open entries and marks session idle while preserving updatedAt',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_disconnect_ts_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final historical = DateTime.utc(2026, 12, 22, 10, 0);
        final historicalIso = historical.toIso8601String();
        final sessionsDir = Directory(p.join(tmp.path, 'local_sessions'))
          ..createSync(recursive: true);
        File(p.join(sessionsDir.path, 'sess-idle-dc.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': LocalSessionRecord.currentSchemaVersion,
            'sessionId': 'sess-idle-dc',
            'agentId': 'agy',
            'title': 'Stale Running Session',
            'createdAt': historicalIso,
            'updatedAt': historicalIso,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'tc-open',
                'type': 'tool_call',
                'toolCallId': 'call_open',
                'timestamp': historicalIso,
                'title': 'bash',
                'status': 'in_progress',
              },
            ],
          }),
        );

        final events = StreamController<Map<String, Object?>>.broadcast();
        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          initialLocalNode: HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-idle-dc',
                nodeId: kLocalPhoneNodeId,
                title: 'Stale Running Session',
                agentId: 'agy',
                status: 'running',
                workspacePath: '/workspace',
                updatedAt: historical,
              ),
            ],
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            if (env.type == LocalHubMessageType.sessionHydrate) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-dc-hydrate',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'detail': 'session_hydrated',
                    'session': <String, Object?>{
                      'id': 'sess-idle-dc',
                      'nodeId': kLocalPhoneNodeId,
                      'title': 'Stale Running Session',
                      'agentId': 'agy',
                      'status': 'running',
                      'workspacePath': '/workspace',
                      'updatedAt': historicalIso,
                    },
                  },
                });
              });
            }
          },
        );

        await svc.init();
        svc.disconnectSession('sess-idle-dc');
        await svc.flushPersistedSessions();

        final header = svc.localNode!.sessions.single;
        expect(header.status, 'idle');
        expect(header.updatedAt?.toUtc(), historical);

        final stored = svc.sessionStore.records['sess-idle-dc']!;
        expect(stored.entries.single['status'], 'failed');
        expect(stored.updatedAt, historicalIso);

        svc.dispose();
        await events.close();
      },
    );
  });

  group('PdaSelfUpdater cached APK reuse', () {
    test(
      'reuses SHA-256 verified cached APK after process restart without re-downloading',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_upd_cache_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final apkBytes = utf8.encode('FAKE-SIGNED-APK-PAYLOAD-1006');
        final apkSha = sha256.convert(apkBytes).toString();
        var apkDownloads = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path == '/version.json') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'versionCode': 1006,
                  'versionName': '0.1.0',
                  'apkName': 'polyglot-pda-arm64.apk',
                  'apkUrl':
                      'http://127.0.0.1:${server.port}/polyglot-pda-arm64.apk',
                  'sha256': apkSha,
                  'sizeBytes': apkBytes.length,
                }),
              );
            await req.response.close();
          } else if (req.uri.path == '/polyglot-pda-arm64.apk') {
            apkDownloads++;
            req.response
              ..statusCode = HttpStatus.ok
              ..add(apkBytes);
            await req.response.close();
          }
        });

        final manifestUrl = 'http://127.0.0.1:${server.port}/version.json';

        // 1st run: downloads APK, installer asks for permission (Android restarts app).
        final firstUpdater = PdaSelfUpdater(
          manifestUrl: manifestUrl,
          cacheDirProvider: () async => tmp,
          versionLoader: () async => const PdaAppVersionInfo(versionCode: 1005),
          apkInstaller: (_) async => 'needs_permission',
        );
        await firstUpdater.checkForUpdate();
        await firstUpdater.downloadAndInstall();
        expect(apkDownloads, 1);
        expect(firstUpdater.status, PdaSelfUpdateStatus.needsPermission);
        firstUpdater.dispose();

        // 2nd run (fresh PdaSelfUpdater after Android process restart): detects
        // verified cached APK on disk and installs with ZERO extra download.
        var installedPath = '';
        final secondUpdater = PdaSelfUpdater(
          manifestUrl: manifestUrl,
          cacheDirProvider: () async => tmp,
          versionLoader: () async => const PdaAppVersionInfo(
            versionCode: 1005,
            canRequestPackageInstalls: true,
          ),
          apkInstaller: (path) async {
            installedPath = path;
            return 'launched';
          },
        );
        await secondUpdater.checkForUpdate();
        expect(secondUpdater.hasCachedVerifiedApk, isTrue);
        await secondUpdater.downloadAndInstall();
        expect(apkDownloads, 1); // Still 1: zero re-downloads!
        expect(secondUpdater.status, PdaSelfUpdateStatus.launched);
        expect(installedPath, endsWith('polyglot-pda-arm64.apk'));
        secondUpdater.dispose();
      },
    );
  });
}
