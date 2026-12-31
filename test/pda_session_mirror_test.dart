import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'support/async_test_helpers.dart';
import 'support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

void main() {
  group('PdaSessionMirrorStore', () {
    test('applies snapshot, ordered deltas, and ignores duplicates', () {
      var resyncCalls = 0;
      final store = PdaSessionMirrorStore(
        onRequestResync: (_, _, _) => resyncCalls++,
      );

      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-cloud-1',
          payload: <String, Object?>{
            'sessionId': 'sess-1',
            'seq': 10,
            'totalEntryCount': 1,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{
              'id': 'sess-1',
              'nodeId': 'node-cloud-1',
              'title': 'Initial Task',
              'agentId': 'agy',
              'status': 'idle',
              'entryCount': 1,
            },
            'entries': <Object?>[
              wireUserEntry(
                id: 'e1',
                seq: 1,
                text: 'Hello cloud node',
                timestamp: '2026-12-20T12:00:00Z',
              ),
            ],
            'configOptions': <Object?>[
              <String, Object?>{
                'id': 'model',
                'name': 'Model',
                'currentValue': 'gemini-neon',
                'options': <Object?>[
                  <String, Object?>{
                    'value': 'gemini-neon',
                    'name': 'Gemini Neon',
                  },
                ],
              },
            ],
          },
        ),
      );

      var mirror = store.mirrorFor('node-cloud-1', 'sess-1')!;
      expect(mirror.lastSeq, 10);
      expect(mirror.entries, hasLength(1));
      expect(mirror.configOptions, hasLength(1));
      expect(mirror.header?.title, 'Initial Task');

      // Duplicate seq <= 10 is ignored.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-cloud-1',
          payload: <String, Object?>{
            'sessionId': 'sess-1',
            'seq': 10,
            'ops': <Object?>[
              <String, Object?>{'op': 'session_meta_update', 'title': 'Stale'},
            ],
          },
        ),
      );
      expect(
        store.mirrorFor('node-cloud-1', 'sess-1')!.header?.title,
        'Initial Task',
      );

      // Contiguous seq 11 appends an assistant message and streams text.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-cloud-1',
          payload: <String, Object?>{
            'sessionId': 'sess-1',
            'seq': 11,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireAssistantEntry(
                  id: 'e2',
                  seq: 2,
                  text: 'Hi ',
                  isStreaming: true,
                  timestamp: '2026-12-20T12:00:01Z',
                ),
              },
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e2',
                'field': 'text',
                'delta': 'from sandbox!',
                'isStreaming': false,
              },
              <String, Object?>{
                'op': 'status_update',
                'status': 'running',
                'activityState': 'talking',
              },
            ],
          },
        ),
      );

      mirror = store.mirrorFor('node-cloud-1', 'sess-1')!;
      expect(mirror.lastSeq, 11);
      expect(mirror.entries, hasLength(2));
      expect(mirror.entries.last.text, 'Hi from sandbox!');
      expect(mirror.entries.last.isStreaming, isFalse);
      expect(mirror.status, 'running');
      expect(resyncCalls, 0);
    });

    test('detects sequence gap and triggers fromSeq resync', () {
      int? requestedFromSeq;
      final store = PdaSessionMirrorStore(
        onRequestResync: (_, _, fromSeq) => requestedFromSeq = fromSeq,
      );

      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 4,
            'totalEntryCount': 0,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{'id': 's-1', 'status': 'idle'},
            'entries': const <Object?>[],
          },
        ),
      );

      // Sequence jump 4 -> 7 triggers a single resync at fromSeq=4.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 7,
            'ops': const <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        ),
      );

      expect(requestedFromSeq, 4);
      expect(store.mirrorFor('node-1', 's-1')!.lastSeq, 4);
    });

    test('tracks pending approvals and clears them on approval.resolved', () {
      final store = PdaSessionMirrorStore();
      store.handleApprovalRequested(
        HubEnvelope(
          type: HubMessageType.approvalRequested,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'approvalId': 'appr-1',
            'nodeId': 'node-1',
            'sessionId': 's-1',
            'kind': 'permission',
            'receivedAt': '2026-12-20T12:00:04Z',
            'permission': <String, Object?>{
              'toolName': 'run_command',
              'title': 'Run flutter test',
              'commandPreview': 'flutter test',
              'changedFiles': const <Object?>[],
              'details': const <Object?>[],
              'inlineDetail': const <Object?>[],
              'hasMoreDetail': false,
              'nextDetailCursor': null,
              'totalDetailBytes': 0,
              'options': <Object?>[
                <String, Object?>{
                  'optionId': 'allow_once',
                  'name': 'Allow once',
                  'kind': 'allow_once',
                },
              ],
            },
          },
        ),
      );

      expect(
        store.mirrorFor('node-1', 's-1')!.pendingApprovals.map(
          (a) => a.approvalId,
        ),
        <String>['appr-1'],
      );

      store.handleApprovalResolved(
        HubEnvelope(
          type: HubMessageType.approvalResolved,
          payload: <String, Object?>{'approvalId': 'appr-1'},
        ),
      );

      expect(store.mirrorFor('node-1', 's-1')!.pendingApprovals, isEmpty);
    });

    test('prepends older paginated entries while deduplicating by id', () {
      final store = PdaSessionMirrorStore();
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 20,
            'totalEntryCount': 2,
            'hasMoreBefore': true,
            'nextBeforeCursor': <String, Object?>{
              'entrySeq': 15,
              'textEndByte': null,
            },
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{'id': 's-1', 'status': 'idle'},
            'entries': <Object?>[
              wireUserEntry(
                id: 'e2',
                seq: 2,
                text: 'Second',
                timestamp: '2026-12-20T12:00:02Z',
              ),
            ],
          },
        ),
      );

      store.prependOlderPage(
        'node-1',
        's-1',
        const SessionEntriesPageResult(
          sessionId: 's-1',
          entries: <CatalogEntry>[
            UserPromptCatalogEntry(
              id: 'e1',
              seq: 1,
              timestamp: '2026-12-20T12:00:01Z',
              text: 'First',
              textSlice: TextByteSlice(
                offsetBytes: 0,
                lengthBytes: 5,
                totalBytes: 5,
                isComplete: true,
              ),
            ),
            UserPromptCatalogEntry(
              id: 'e2',
              seq: 2,
              timestamp: '2026-12-20T12:00:02Z',
              text: 'Duplicate Second',
              textSlice: TextByteSlice(
                offsetBytes: 0,
                lengthBytes: 16,
                totalBytes: 16,
                isComplete: true,
              ),
            ),
          ],
          totalEntryCount: 2,
          hasMoreBefore: false,
          nextBeforeCursor: null,
        ),
      );

      final mirror = store.mirrorFor('node-1', 's-1')!;
      expect(mirror.entries.map((e) => e.id).toList(), <String>['e1', 'e2']);
      expect(mirror.hasMoreBefore, isFalse);
      expect(mirror.nextBeforeCursor, isNull);
    });

    test(
      'handles entry_finalize, tool_call_patch, config_options_replace, and status settle',
      () {
        final store = PdaSessionMirrorStore();
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-1',
            payload: <String, Object?>{
              'sessionId': 's-2',
              'seq': 1,
              'totalEntryCount': 3,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': <String, Object?>{'id': 's-2', 'status': 'running'},
              'entries': <Object?>[
                wireAssistantEntry(
                  id: 'm1',
                  seq: 1,
                  text: 'Hello',
                  isStreaming: true,
                  timestamp: '2026-12-20T12:00:00Z',
                ),
                wireCatalogLocalShellEntry(
                  id: 'sh1',
                  seq: 2,
                  command: 'uname -a',
                  exitCode: null,
                  isRunning: true,
                  details: const <Map<String, Object?>>[
                    <String, Object?>{
                      'kind': 'shell_stdout',
                      'byteSize': 5,
                      'count': 1,
                    },
                  ],
                  detailTag: 'sh1-v1',
                  timestamp: '2026-12-20T12:00:01Z',
                ),
                wireToolCallEntry(
                  id: 'tc1',
                  seq: 3,
                  title: 'Running tests',
                  status: 'in_progress',
                  detailTag: 'tc1-v1',
                  timestamp: '2026-12-20T12:00:02Z',
                ),
              ],
            },
          ),
        );

        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'node-1',
            payload: <String, Object?>{
              'nodeId': 'node-1',
              'sessionId': 's-2',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'entry_finalize', 'entryId': 'm1'},
                <String, Object?>{
                  'op': 'entry_finalize',
                  'entryId': 'sh1',
                  'exitCode': 0,
                  'durationMs': 42,
                },
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc1',
                  'toolCallId': 'tc1',
                  'status': 'completed',
                  'details': <Object?>[
                    <String, Object?>{
                      'kind': 'terminal',
                      'byteSize': 10,
                      'count': 1,
                    },
                  ],
                  'detailTag': 'tc1-v2',
                },
                <String, Object?>{
                  'op': 'config_options_replace',
                  'configOptions': <Object?>[
                    <String, Object?>{
                      'id': 'model',
                      'name': 'Model',
                      'currentValue': 'gemini-pro',
                      'options': <Object?>[
                        <String, Object?>{
                          'value': 'gemini-pro',
                          'name': 'Gemini Pro',
                        },
                      ],
                    },
                  ],
                },
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                  'activityState': 'idle',
                },
              ],
            },
          ),
        );

        final mirror = store.mirrorFor('node-1', 's-2')!;
        expect(mirror.entries[0].isStreaming, isFalse);
        expect(mirror.entries[1].isRunning, isFalse);
        expect(mirror.entries[1].exitCode, 0);
        expect(mirror.entries[1].durationMs, 42);
        expect(mirror.entries[2].status, 'completed');
        expect(
          store.catalogOverlayFor('node-1', 's-2')?.entryMeta('tc1')?.detailTag,
          'tc1-v2',
        );
        expect(
          store
              .catalogOverlayFor('node-1', 's-2')
              ?.entryMeta('tc1')
              ?.totalDetailBytes,
          10,
        );
        expect(mirror.configOptions.single.currentValue, 'gemini-pro');
        expect(mirror.header?.status, 'idle');
      },
    );

    test('up_to_date ack without sessionId clears awaitingResync for node', () {
      var resyncCalls = 0;
      final store = PdaSessionMirrorStore(
        onRequestResync: (_, _, _) => resyncCalls++,
      );
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 10,
            'totalEntryCount': 0,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{'id': 's-1', 'status': 'idle'},
            'entries': const <Object?>[],
          },
        ),
      );
      store.beginReconnectResyncAll();
      expect(store.isAwaitingResync('node-1', 's-1'), isTrue);

      // Hub ack(detail: up_to_date) without sessionId still clears the node.
      store.handleSubscribeUpToDate('node-1', '');
      expect(store.isAwaitingResync('node-1', 's-1'), isFalse);

      // A subsequent gap now triggers resync instead of silently dropping.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 13,
            'ops': const <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        ),
      );
      expect(resyncCalls, 1);
    });

    test('stalled awaitingResync escalates to full snapshot after timeout', () {
      var now = DateTime.utc(2026, 12, 21, 9, 0, 0);
      final requestedFromSeqs = <int>[];
      final store = PdaSessionMirrorStore(
        clock: () => now,
        resyncStallTimeout: const Duration(seconds: 3),
        onRequestResync: (_, _, fromSeq) => requestedFromSeqs.add(fromSeq),
      );
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 5,
            'totalEntryCount': 0,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{'id': 's-1', 'status': 'idle'},
            'entries': const <Object?>[],
          },
        ),
      );

      // Gap 5 -> 8 triggers fromSeq=5 resync.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 8,
            'ops': const <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        ),
      );
      expect(requestedFromSeqs, <int>[5]);

      // Within 3s, subsequent out-of-order delta is suppressed.
      now = now.add(const Duration(seconds: 1));
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 9,
            'ops': const <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        ),
      );
      expect(requestedFromSeqs, <int>[5]);

      // After 3s stall, escalates to full snapshot (fromSeq=0).
      now = now.add(const Duration(seconds: 3));
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 10,
            'ops': const <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        ),
      );
      expect(requestedFromSeqs, <int>[5, 0]);
    });

    test('host sequence reset (seq=1 when lastSeq>1) triggers full snapshot', () {
      final requestedFromSeqs = <int>[];
      final store = PdaSessionMirrorStore(
        onRequestResync: (_, _, fromSeq) => requestedFromSeqs.add(fromSeq),
      );
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 42,
            'totalEntryCount': 0,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{'id': 's-1', 'status': 'idle'},
            'entries': const <Object?>[],
          },
        ),
      );

      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 1,
            'ops': const <Object?>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          },
        ),
      );
      expect(requestedFromSeqs, <int>[0]);
    });

    test('inventory entryCount growth triggers throttled catch-up resync', () {
      final requestedFromSeqs = <int>[];
      final store = PdaSessionMirrorStore(
        onRequestResync: (_, _, fromSeq) => requestedFromSeqs.add(fromSeq),
      );
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's-1',
            'seq': 7,
            'totalEntryCount': 2,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{
              'id': 's-1',
              'nodeId': 'node-1',
              'title': 'Live Session',
              'agentId': 'agy',
              'status': 'idle',
              'entryCount': 2,
            },
            'entries': const <Object?>[],
          },
        ),
      );

      store.syncHeadersFromInventory('node-1', const <HubRemoteSession>[
        HubRemoteSession(
          id: 's-1',
          nodeId: 'node-1',
          title: 'Live Session',
          agentId: 'agy',
          status: 'running',
          entryCount: 4,
        ),
      ]);
      expect(requestedFromSeqs, <int>[7]);
    });

    test(
      'parses queue_replace, steer_state_update, and resolves prioritized run status',
      () {
        final store = PdaSessionMirrorStore();
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'local-phone',
            payload: <String, Object?>{
              'sessionId': 's-q',
              'seq': 1,
              'totalEntryCount': 0,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': <String, Object?>{
                'id': 's-q',
                'nodeId': 'local-phone',
                'title': 'Queue & Status Session',
                'agentId': 'agy',
                'status': 'running',
                'activityState': 'thinking',
              },
              'queuedPrompts': <Object?>[
                <String, Object?>{'id': 'q1', 'text': 'Follow up 1'},
              ],
              'entries': const <Object?>[],
            },
          ),
        );

        var resolved = store.resolveRunStatus(
          'local-phone',
          's-q',
          isLocal: true,
          isConnected: false,
        );
        expect(resolved.phase, PdaRunPhase.thinking);
        expect(resolved.label, 'Thinking…');
        expect(resolved.queuedCount, 1);

        // Active tool_call overrides thinking -> Working · bash
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'local-phone',
            payload: <String, Object?>{
              'nodeId': 'local-phone',
              'sessionId': 's-q',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': wireToolCallEntry(
                    id: 'tc-1',
                    seq: 1,
                    title: 'bash',
                    status: 'in_progress',
                    timestamp: '2026-12-21T10:00:00Z',
                  ),
                },
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': <Object?>[
                    <String, Object?>{'id': 'q1', 'text': 'Follow up 1'},
                    <String, Object?>{'id': 'q2', 'text': 'Follow up 2'},
                  ],
                  'isPaused': false,
                },
              ],
            },
          ),
        );
        resolved = store.resolveRunStatus(
          'local-phone',
          's-q',
          isLocal: true,
          isConnected: false,
        );
        expect(resolved.phase, PdaRunPhase.working);
        expect(resolved.label, 'Working · bash');
        expect(resolved.queuedCount, 2);

        // Mid-turn steer overrides working -> Steering turn…
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'local-phone',
            payload: <String, Object?>{
              'nodeId': 'local-phone',
              'sessionId': 's-q',
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'steer_state_update',
                  'phase': 'cancelling',
                  'bufferedPrompts': <Object?>[
                    <String, Object?>{'id': 'st1', 'text': 'Switch to plan B'},
                  ],
                },
              ],
            },
          ),
        );
        resolved = store.resolveRunStatus(
          'local-phone',
          's-q',
          isLocal: true,
          isConnected: false,
        );
        expect(resolved.phase, PdaRunPhase.steering);
        expect(resolved.label, 'Cancelling to steer…');
        expect(resolved.detail, 'Switch to plan B');

        // Turn settles to idle while queue is paused on error -> Queue paused (2)
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'local-phone',
            payload: <String, Object?>{
              'nodeId': 'local-phone',
              'sessionId': 's-q',
              'seq': 4,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'steer_state_update',
                  'phase': 'idle',
                  'bufferedPrompts': const <Object?>[],
                },
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                  'activityState': 'idle',
                },
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': <Object?>[
                    <String, Object?>{'id': 'q1', 'text': 'Follow up 1'},
                    <String, Object?>{'id': 'q2', 'text': 'Follow up 2'},
                  ],
                  'isPaused': true,
                  'pauseReason': 'Previous turn cancelled',
                },
              ],
            },
          ),
        );
        resolved = store.resolveRunStatus(
          'local-phone',
          's-q',
          isLocal: true,
          isConnected: false,
        );
        expect(resolved.phase, PdaRunPhase.queuePaused);
        expect(resolved.label, 'Queue paused (2)');
        expect(resolved.detail, 'Previous turn cancelled');

        // Remote session while Hub is disconnected resolves to Disconnected.
        final remoteDisconnected = store.resolveRunStatus(
          'node-cloud-1',
          's-remote',
          isLocal: false,
          isConnected: false,
        );
        expect(remoteDisconnected.phase, PdaRunPhase.disconnected);
      },
    );

    test(
      'reconnect resync and remote mirror clear never taint local phone sessions',
      () {
        final store = PdaSessionMirrorStore();
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 's-local',
              'seq': 3,
              'header': <String, Object?>{
                'id': 's-local',
                'nodeId': 'android-local',
                'title': 'On-device session',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-cloud-1',
            payload: <String, Object?>{
              'sessionId': 's-remote',
              'seq': 7,
              'totalEntryCount': 0,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': <String, Object?>{
                'id': 's-remote',
                'nodeId': 'node-cloud-1',
                'title': 'Cloud session',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );

        // Relay Hub disconnect marks remote mirrors for resync, never local ones.
        store.beginReconnectResyncAll(excludeNodeId: 'android-local');

        expect(store.isAwaitingResync('android-local', 's-local'), isFalse);
        expect(store.isAwaitingResync('node-cloud-1', 's-remote'), isTrue);

        final localStatus = store.resolveRunStatus(
          'android-local',
          's-local',
          isLocal: true,
          isConnected: false,
        );
        expect(localStatus.phase, PdaRunPhase.idle);
        expect(localStatus.isActive, isFalse);
        expect(localStatus.isSyncing, isFalse);

        // Remote syncing state is distinct from active execution (no Stop/Queue buttons).
        final remoteStatus = store.resolveRunStatus(
          'node-cloud-1',
          's-remote',
          isLocal: false,
          isConnected: true,
        );
        expect(remoteStatus.phase, PdaRunPhase.syncing);
        expect(remoteStatus.isActive, isFalse);
        expect(remoteStatus.isSyncing, isTrue);

        // Clearing remote mirrors preserves local phone mirrors.
        store.clearRemoteMirrors(localNodeId: 'android-local');
        expect(store.mirrorFor('android-local', 's-local'), isNotNull);
        expect(store.mirrorFor('node-cloud-1', 's-remote'), isNull);
      },
    );

    test(
      'normalizes execute tool_call command and output across snapshot, entry_append, and tool_call_patch',
      () {
        final store = PdaSessionMirrorStore();

        // 1. Snapshot with raw execute tool_call (Map rawInput['CommandLine'] + Map rawOutput).
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 's-norm',
              'seq': 1,
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'tc-snap-1',
                  'type': 'tool_call',
                  'toolCallId': 'call-snap-1',
                  'kind': 'execute',
                  'title': 'run_command',
                  'status': 'completed',
                  'rawInput': <String, Object?>{
                    'CommandLine': 'git status --short',
                  },
                  'rawOutput': <String, Object?>{
                    'stdout': 'M lib/state/tool_call_normalizer.dart\n',
                    'stderr': '',
                    'exitCode': 0,
                  },
                  'timestamp': '2026-12-27T10:00:00Z',
                },
              ],
            },
          ),
        );

        var mirror = store.mirrorFor('android-local', 's-norm')!;
        expect(mirror.entries.single.command, 'git status --short');
        expect(
          mirror.entries.single.output,
          'M lib/state/tool_call_normalizer.dart\n',
        );

        // 2. Live entry_append with kind='execute' & title fallback (no rawInput yet),
        //    then tool_call_patch supplying Map rawInput['cmd'] + content blocks + Map rawOutput.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'nodeId': 'android-local',
              'sessionId': 's-norm',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-live-2',
                    'type': 'tool_call',
                    'toolCallId': 'call-live-2',
                    'kind': 'execute',
                    'title': 'flutter test',
                    'status': 'in_progress',
                    'timestamp': '2026-12-27T10:00:05Z',
                  },
                },
              ],
            },
          ),
        );

        mirror = store.mirrorFor('android-local', 's-norm')!;
        // Title-only execute entries keep command null until real rawInput/terminal arrives.
        expect(mirror.entries[1].command, isNull);

        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'nodeId': 'android-local',
              'sessionId': 's-norm',
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'toolCallId': 'call-live-2',
                  'status': 'completed',
                  'rawInput': <String, Object?>{
                    'cmd': <String>['flutter', 'test', 'test/state'],
                  },
                  'content': <Object?>[
                    <String, Object?>{
                      'type': 'content',
                      'content': <String, Object?>{
                        'type': 'text',
                        'text': '00:01 +12: All tests passed!',
                      },
                    },
                  ],
                },
              ],
            },
          ),
        );

        mirror = store.mirrorFor('android-local', 's-norm')!;
        expect(mirror.entries[1].command, 'flutter test test/state');
        expect(mirror.entries[1].output, '00:01 +12: All tests passed!');
        expect(mirror.entries[1].status, 'completed');

        // 3. tool_call_patch with Map rawOutput (stdout + stderr) & rawInput['command'].
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'nodeId': 'android-local',
              'sessionId': 's-norm',
              'seq': 4,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-live-3',
                    'type': 'tool_call',
                    'toolCallId': 'call-live-3',
                    'kind': 'execute',
                    'title': 'shell',
                    'status': 'in_progress',
                    'rawInput': <String, Object?>{'command': 'dart analyze'},
                    'timestamp': '2026-12-27T10:00:08Z',
                  },
                },
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'toolCallId': 'call-live-3',
                  'status': 'completed',
                  'rawOutput': <String, Object?>{
                    'stdout': 'Analyzing...',
                    'stderr': 'No issues found!',
                  },
                },
              ],
            },
          ),
        );

        mirror = store.mirrorFor('android-local', 's-norm')!;
        expect(mirror.entries[2].command, 'dart analyze');
        expect(mirror.entries[2].output, 'Analyzing...\nNo issues found!');

        // 4. Two-phase AGY MCP invocation (placeholder kind='execute' + title='Running tool'
        //    patched to call_mcp_tool / server-qualified polyglot_app__polyglot_read_session)
        //    must NEVER synthesize or retain a bogus command string.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'nodeId': 'android-local',
              'sessionId': 's-norm',
              'seq': 5,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-mcp-two-phase',
                    'type': 'tool_call',
                    'toolCallId': 'call-mcp-1',
                    'kind': 'execute',
                    'title': 'Running tool',
                    'status': 'in_progress',
                    'timestamp': '2026-12-27T10:00:10Z',
                  },
                },
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'toolCallId': 'call-mcp-1',
                  'title': 'call_mcp_tool',
                  'status': 'completed',
                  'rawInput': <String, Object?>{
                    'ServerName': 'polyglot_app',
                    'ToolName': 'polyglot_read_session',
                    'Arguments': <String, Object?>{'id': 'sess-99', 'command': 'ignored'},
                  },
                  'output': '{"ok":true,"session":{"id":"sess-99","title":"Target"}}',
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-mcp-qualified',
                    'type': 'tool_call',
                    'toolCallId': 'call-mcp-2',
                    'kind': 'execute',
                    'title': 'polyglot_app__polyglot_read_session',
                    'status': 'completed',
                    'rawInput': <String, Object?>{
                      'toolName': 'polyglot_read_session',
                      'command': 'should_not_extract',
                    },
                    'timestamp': '2026-12-27T10:00:11Z',
                  },
                },
              ],
            },
          ),
        );

        mirror = store.mirrorFor('android-local', 's-norm')!;
        expect(mirror.entries[3].command, isNull);
        expect(mirror.entries[4].command, isNull);
      },
    );

    test(
      'evicts oldest inactive idle mirrors by count and entry budgets while protecting active, running, queued, branch, and pending-approval sessions',
      () {
        final store = PdaSessionMirrorStore(
          maxInactiveMirrors: 2,
          maxInactiveMirrorEntries: 10,
        );

        void seedLocalSession(
          String sessionId, {
          int entryCount = 2,
          String status = 'idle',
          bool streamingTail = false,
          List<Map<String, Object?>> queuedPrompts = const [],
          List<Map<String, Object?>> sideBranches = const [],
          List<Map<String, Object?>> backgroundTasks = const [],
          List<Map<String, Object?>> pendingApprovals = const [],
          bool attachOnFirst = false,
        }) {
          final entries = <Map<String, Object?>>[
            for (var i = 0; i < entryCount; i++)
              <String, Object?>{
                'id': '$sessionId-e$i',
                'type': 'assistant_message',
                'timestamp': '2026-12-28T10:00:00Z',
                'text': 'Entry $i',
                'isStreaming': streamingTail && i == entryCount - 1,
                if (attachOnFirst && i == 0)
                  'attachments': <Object?>[
                    <String, Object?>{
                      'filename': 'diagram.png',
                      'mimeType': 'image/png',
                      'sizeBytes': 1024,
                    },
                  ],
              },
          ];
          store.handleSessionSnapshot(
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              nodeId: kLocalPhoneNodeId,
              payload: <String, Object?>{
                'sessionId': sessionId,
                'seq': 5,
                'header': <String, Object?>{
                  'id': sessionId,
                  'nodeId': kLocalPhoneNodeId,
                  'title': 'Session $sessionId',
                  'agentId': 'agy',
                  'status': status,
                  'entryCount': entryCount,
                },
                'entries': entries,
                if (queuedPrompts.isNotEmpty) 'queuedPrompts': queuedPrompts,
                if (sideBranches.isNotEmpty) 'sideBranches': sideBranches,
                if (backgroundTasks.isNotEmpty)
                  'backgroundTasks': backgroundTasks,
                if (pendingApprovals.isNotEmpty)
                  'pendingApprovals': pendingApprovals,
              },
            ),
          );
        }

        // Open and leave 3 small idle sessions (budget = 2 mirrors).
        store.markSessionActive(kLocalPhoneNodeId, 's1');
        seedLocalSession('s1', entryCount: 2, attachOnFirst: true);
        expect(
          store.attachmentsForEntry(kLocalPhoneNodeId, 's1', 's1-e0'),
          hasLength(1),
        );
        store.markSessionInactive(kLocalPhoneNodeId, 's1');

        store.markSessionActive(kLocalPhoneNodeId, 's2');
        seedLocalSession('s2', entryCount: 2);
        store.markSessionInactive(kLocalPhoneNodeId, 's2');

        store.markSessionActive(kLocalPhoneNodeId, 's3');
        seedLocalSession('s3', entryCount: 2);
        store.markSessionInactive(kLocalPhoneNodeId, 's3');

        final evictedCount = store.evictInactiveMirrors();
        expect(evictedCount.map((e) => e.sessionId).toList(), <String>['s1']);
        expect(store.mirrorFor(kLocalPhoneNodeId, 's1'), isNull);
        // Eviction clears per-entry attachment cache as well.
        expect(
          store.attachmentsForEntry(kLocalPhoneNodeId, 's1', 's1-e0'),
          isEmpty,
        );
        expect(store.mirrorFor(kLocalPhoneNodeId, 's2'), isNotNull);
        expect(store.mirrorFor(kLocalPhoneNodeId, 's3'), isNotNull);

        // Re-subscribing an evicted session yields fromSeq == null (full snapshot).
        expect(store.markSubscribed(kLocalPhoneNodeId, 's1'), isNull);
        // Remove the fresh empty placeholder before next checks.
        store.removeMirror(kLocalPhoneNodeId, 's1');

        // Touch s2 so s3 becomes the LRU candidate, then add a heavy 9-entry
        // session s4 (total 2 + 2 + 9 = 13 > 10 entry budget) -> evicts s3 first,
        // then s2 (remaining 9 <= 10).
        store.markSessionActive(kLocalPhoneNodeId, 's2');
        store.markSessionInactive(kLocalPhoneNodeId, 's2');
        seedLocalSession('s4', entryCount: 9);
        final evictedHeavy = store.evictInactiveMirrors();
        expect(
          evictedHeavy.map((e) => e.sessionId).toList(),
          <String>['s3', 's2'],
        );
        expect(store.mirrorFor(kLocalPhoneNodeId, 's4'), isNotNull);

        // Protected sessions MUST NEVER be evicted even under maxMirrors=0, maxEntries=0.
        store.markSessionActive(kLocalPhoneNodeId, 'active-open');
        seedLocalSession('active-open', entryCount: 8);

        seedLocalSession('running-sess', entryCount: 8, status: 'running');
        seedLocalSession('streaming-sess', entryCount: 8, streamingTail: true);
        seedLocalSession(
          'queued-sess',
          entryCount: 8,
          queuedPrompts: <Map<String, Object?>>[
            <String, Object?>{'id': 'q1', 'text': 'Waiting prompt'},
          ],
        );
        seedLocalSession(
          'branch-sess',
          entryCount: 8,
          sideBranches: <Map<String, Object?>>[
            <String, Object?>{
              'branchId': 'br-1',
              'status': 'active',
              'turnStatus': 'running',
            },
          ],
        );
        seedLocalSession(
          'bg-task-sess',
          entryCount: 8,
          backgroundTasks: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'bg-1',
              'title': 'Cron job',
              'status': 'running',
            },
          ],
        );
        seedLocalSession(
          'approval-sess',
          entryCount: 8,
          pendingApprovals: <Map<String, Object?>>[
            <String, Object?>{
              'approvalId': 'appr-1',
              'nodeId': kLocalPhoneNodeId,
              'sessionId': 'approval-sess',
              'kind': 'permission',
              'receivedAt': '2026-12-28T10:00:00Z',
            },
          ],
        );

        final pressureEvicted = store.evictInactiveMirrors(
          maxMirrors: 0,
          maxEntries: 0,
        );
        expect(pressureEvicted.map((e) => e.sessionId).toList(), <String>['s4']);
        for (final protectedId in <String>[
          'active-open',
          'running-sess',
          'streaming-sess',
          'queued-sess',
          'branch-sess',
          'bg-task-sess',
          'approval-sess',
        ]) {
          expect(
            store.mirrorFor(kLocalPhoneNodeId, protectedId),
            isNotNull,
            reason: '$protectedId must be protected from eviction',
          );
        }

        // Verify removeMirror also clears entry attachments cleanly.
        seedLocalSession('attach-del', entryCount: 1, attachOnFirst: true);
        expect(
          store.attachmentsForEntry(
            kLocalPhoneNodeId,
            'attach-del',
            'attach-del-e0',
          ),
          hasLength(1),
        );
        store.removeMirror(kLocalPhoneNodeId, 'attach-del');
        expect(
          store.attachmentsForEntry(
            kLocalPhoneNodeId,
            'attach-del',
            'attach-del-e0',
          ),
          isEmpty,
        );
      },
    );

    test(
      'PdaController evicts heavy inactive mirrors on leaveSession, re-subscribes without stale fromSeq, and preserves Home previews',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tmp = Directory.systemTemp.createTempSync('polyglot_ctrl_lru_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final events = StreamController<Map<String, Object?>>.broadcast();
        final sentEnvelopes = <HubEnvelope>[];
        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: sentEnvelopes.add,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
          maxInactiveMirrors: 2,
          maxInactiveMirrorEntries: 20,
        );
        await controller.init(autoConnect: false);
        await localAcpd.init();

        void emitLocalSnapshot(
          String sessionId, {
          required int entryCount,
          String status = 'idle',
        }) {
          localAcpd.handleRawEngineEventForTesting(<String, Object?>{
            'version': 1,
            'id': 'snap-$sessionId',
            'type': HubMessageType.sessionSnapshot,
            'nodeId': kLocalPhoneNodeId,
            'payload': <String, Object?>{
              'sessionId': sessionId,
              'seq': 10,
              'header': <String, Object?>{
                'id': sessionId,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Chat $sessionId',
                'agentId': 'agy',
                'status': status,
                'entryCount': entryCount,
              },
              'entries': <Object?>[
                for (var i = 0; i < entryCount; i++)
                  <String, Object?>{
                    'id': '$sessionId-e$i',
                    'type': 'assistant_message',
                    'timestamp': '2026-12-28T10:00:00Z',
                    'text': 'Latest reply in $sessionId item $i',
                    'isStreaming': false,
                  },
              ],
            },
          });
        }

        // Open and leave 3 heavy idle sessions (15 entries each; entry budget = 20).
        for (final sid in <String>['heavy-1', 'heavy-2', 'heavy-3']) {
          controller.enterSession(kLocalPhoneNodeId, sid);
          controller.subscribeSession(
            kLocalPhoneNodeId,
            sid,
            trigger: HubSubscribeTrigger.manual,
          );
          emitLocalSnapshot(sid, entryCount: 15);
          await pumpEventQueue();
          expect(controller.mirrorFor(kLocalPhoneNodeId, sid), isNotNull);
          controller.leaveSession(kLocalPhoneNodeId, sid);
        }

        // Only the most recent heavy session (15 <= 20) survives; older two evicted.
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'heavy-1'), isNull);
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'heavy-2'), isNull);
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'heavy-3'), isNotNull);

        // Home preview for evicted local sessions still resolves from LocalSessionStore.
        expect(
          controller.latestSessionPreview(kLocalPhoneNodeId, 'heavy-1'),
          'Latest reply in heavy-1 item 14',
        );

        // Re-opening evicted `heavy-1` MUST subscribe with `fromSeq == null` (no stale seq).
        sentEnvelopes.clear();
        controller.enterSession(kLocalPhoneNodeId, 'heavy-1');
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'heavy-1',
          trigger: HubSubscribeTrigger.manual,
        );
        final resub = sentEnvelopes.lastWhere(
          (e) =>
              e.type == HubMessageType.sessionSubscribe &&
              e.payload['sessionId'] == 'heavy-1',
        );
        expect(resub.payload.containsKey('fromSeq'), isFalse);

        // SkyFleetDrawer-style subscribeSession WITHOUT enterSession MUST NOT
        // pin the peeked session as permanently active.
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'peeked-1',
          trigger: HubSubscribeTrigger.manual,
        );
        emitLocalSnapshot('peeked-1', entryCount: 2);
        await pumpEventQueue();
        expect(
          controller.mirrorsForTesting.isSessionActive(
            kLocalPhoneNodeId,
            'peeked-1',
          ),
          isFalse,
        );

        // Open `running-1` (running) and leave it; keep `heavy-1` active open.
        controller.enterSession(kLocalPhoneNodeId, 'running-1');
        controller.subscribeSession(
          kLocalPhoneNodeId,
          'running-1',
          trigger: HubSubscribeTrigger.manual,
        );
        emitLocalSnapshot('running-1', entryCount: 15, status: 'running');
        await pumpEventQueue();
        controller.leaveSession(kLocalPhoneNodeId, 'running-1');

        // Memory pressure evicts `heavy-3` and `peeked-1` (inactive idle) while
        // keeping active `heavy-1` and running `running-1`.
        final evictedOnPressure = controller.handleMemoryPressure();
        expect(evictedOnPressure, 2);
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'heavy-3'), isNull);
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'peeked-1'), isNull);
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'heavy-1'), isNotNull);
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'running-1'), isNotNull);

        controller.dispose();
        localAcpd.dispose();
        await events.close();
      },
    );

    test(
      'evicting a remote mirror sends session.unsubscribe over connected Relay transport',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final received = <HubEnvelope>[];
        final receivedSignal = TestSignal();
        const remoteNodeId = 'node-cloud-evict';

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
                      'name': 'Cloud Lab',
                      'kind': 'desktop',
                      'online': true,
                      'sessions': const <Object?>[],
                    },
                  ],
                }),
              );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/ws') {
            final ws = await WebSocketTransformer.upgrade(req);
            addTearDown(() => ws.close());
            ws.listen((raw) {
              if (raw is! String) return;
              final env = HubEnvelope.fromJson(
                (jsonDecode(raw) as Map<Object?, Object?>)
                    .cast<String, Object?>(),
              );
              received.add(env);
              if (env.type == HubMessageType.sessionSubscribe) {
                final sid = (env.payload['sessionId'] as String?) ?? '';
                ws.add(
                  jsonEncode(
                    HubEnvelope(
                      type: HubMessageType.sessionSnapshot,
                      nodeId: remoteNodeId,
                      payload: <String, Object?>{
                        'sessionId': sid,
                        'seq': 4,
                        'totalEntryCount': 1,
                        'hasMoreBefore': false,
                        'nextBeforeCursor': null,
                        'pendingApprovalIds': const <String>[],
                        'header': <String, Object?>{
                          'id': sid,
                          'nodeId': remoteNodeId,
                          'title': 'Remote $sid',
                          'agentId': 'agy',
                          'status': 'idle',
                          'entryCount': 1,
                        },
                        'entries': <Object?>[
                          wireUserEntry(
                            id: '$sid-u1',
                            seq: 1,
                            text: 'Hello $sid',
                          ),
                        ],
                      },
                    ).toJson(),
                  ),
                );
              }
              receivedSignal.emit();
            });
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            PdaSettings(
              serverUrl: 'http://127.0.0.1:${server.port}',
              token: 'tok_example0001',
              deviceId: 'dev_01',
              deviceName: 'Mobile Lab',
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
          maxInactiveMirrors: 1,
          maxInactiveMirrorEntries: 100,
        );
        addTearDown(controller.dispose);

        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = _DirectHttpOverrides();
        addTearDown(() => HttpOverrides.global = prevOverrides);

        await controller.init(autoConnect: false);
        await controller.connect();
        expect(controller.isConnected, isTrue);

        // Open & leave remote r1, then r2 -> budget=1 evicts r1 and sends
        // `session.unsubscribe` for r1.
        controller.enterSession(remoteNodeId, 'r1');
        controller.subscribeSession(
          remoteNodeId,
          'r1',
          trigger: HubSubscribeTrigger.manual,
        );
        await waitForListenable(
          controller,
          () => controller.mirrorFor(remoteNodeId, 'r1')?.lastSeq == 4,
          reason: 'Timed out waiting for r1 snapshot',
        );
        controller.leaveSession(remoteNodeId, 'r1');

        controller.enterSession(remoteNodeId, 'r2');
        controller.subscribeSession(
          remoteNodeId,
          'r2',
          trigger: HubSubscribeTrigger.manual,
        );
        await waitForListenable(
          controller,
          () => controller.mirrorFor(remoteNodeId, 'r2')?.lastSeq == 4,
          reason: 'Timed out waiting for r2 snapshot',
        );
        controller.leaveSession(remoteNodeId, 'r2');

        await waitForListenable(
          receivedSignal,
          () => received.any(
            (e) =>
                e.type == HubMessageType.sessionUnsubscribe &&
                e.payload['sessionId'] == 'r1',
          ),
          reason: 'Timed out waiting for session.unsubscribe for r1',
        );
        expect(controller.mirrorFor(remoteNodeId, 'r1'), isNull);
        expect(controller.mirrorFor(remoteNodeId, 'r2'), isNotNull);

        // Memory pressure evicts r2 and sends `session.unsubscribe` for r2.
        expect(controller.handleMemoryPressure(), 1);
        await waitForListenable(
          receivedSignal,
          () => received.any(
            (e) =>
                e.type == HubMessageType.sessionUnsubscribe &&
                e.payload['sessionId'] == 'r2',
          ),
          reason: 'Timed out waiting for session.unsubscribe for r2',
        );
        expect(controller.mirrorFor(remoteNodeId, 'r2'), isNull);
      },
    );
  });

  group('PdaSettings', () {
    test('round-trips JSON and clears pairing safely', () {
      const original = PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'tok_example0001',
        deviceId: 'dev_01',
        deviceName: 'Mobile Lab',
        themeMode: 'light',
        accentId: 'orbit',
      );
      final parsed = PdaSettings.fromJson(original.toJson());
      expect(parsed.isPaired, isTrue);
      expect(parsed.serverUrl, 'https://hub.example.com');
      expect(parsed.themeMode, 'light');
      expect(parsed.accentId, 'orbit');

      final unpaired = parsed.clearPairing();
      expect(unpaired.isPaired, isFalse);
      expect(unpaired.serverUrl, 'https://hub.example.com');
      expect(unpaired.token, isEmpty);
    });
  });
}
