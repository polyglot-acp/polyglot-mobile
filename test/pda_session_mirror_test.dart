import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'support/wire_fixtures.dart';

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
