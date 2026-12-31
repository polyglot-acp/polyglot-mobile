import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_session_record.dart';
import 'package:polyglot_mobile/state/pda_branches.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/ui/sheets/subagents_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  group('Mobile Subagent mirror & mainline isolation (PLG-26)', () {
    test('filterEntriesForBranch isolates subagent entries from mainline and side branches', () {
      final now = DateTime.utc(2026, 12, 31, 16, 0, 0);
      final entries = <HubRemoteTranscriptEntry>[
        HubRemoteTranscriptEntry(
          id: 'u1',
          type: 'user_prompt',
          timestamp: now,
          text: 'Check status',
        ),
        HubRemoteTranscriptEntry(
          id: 'a1',
          type: 'assistant_message',
          timestamp: now,
          text: 'Mainline reply intact',
        ),
        HubRemoteTranscriptEntry(
          id: 'tc_sub',
          type: 'tool_call',
          timestamp: now,
          toolCallId: 'sub-1:call_1',
          title: 'Read README',
          status: 'completed',
          subagentId: 'sub-1',
        ),
      ];

      expect(
        filterEntriesForBranch(entries).map((e) => e.id).toList(),
        equals(<String>['u1', 'a1']),
      );
      expect(
        filterEntriesForSubagent(entries, 'sub-1').map((e) => e.id).toList(),
        equals(<String>['tc_sub']),
      );
    });

    test('PdaSessionMirrorStore ingests catalog snapshot subagents, subagents_replace delta, and clears stale on empty snapshot', () {
      final store = PdaSessionMirrorStore();
      addTearDown(store.dispose);

      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-1',
              'nodeId': 'node-1',
              'agentId': 'agy',
              'title': 'Demo',
              'status': 'running',
            },
            'seq': 1,
            'totalEntryCount': 1,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'entries': <Object?>[
              <String, Object?>{
                'id': 'tc_1',
                'seq': 1,
                'type': 'tool_call',
                'timestamp': '2026-12-31T16:00:00Z',
                'toolCallId': 'sub-1:call_1',
                'title': 'Read file',
                'kind': 'read',
                'status': 'in_progress',
                'durationMs': null,
                'changedFiles': const <Object?>[],
                'details': const <Object?>[],
                'detailTag': 'live:1',
                'subagentId': 'sub-1',
              },
            ],
            'subagents': <Object?>[
              <String, Object?>{
                'id': 'sub-1',
                'title': 'Researcher',
                'status': 'running',
                'entryCount': 1,
              },
            ],
          },
        ),
      );

      final rt1 = store.runtimeStateFor('node-1', 'sess-1');
      expect(rt1.subagents, hasLength(1));
      expect(rt1.hasRunningSubagents, isTrue);
      expect(store.mirrorFor('node-1', 'sess-1')?.subagents, hasLength(1));
      expect(store.mirrorFor('node-1', 'sess-1')?.entries.single.subagentId, 'sub-1');

      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 'sess-1',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'subagents_replace',
                'subagents': <Object?>[
                  <String, Object?>{
                    'id': 'sub-1',
                    'title': 'Researcher',
                    'status': 'completed',
                    'entryCount': 1,
                  },
                ],
              },
            ],
          },
        ),
      );

      final rt2 = store.runtimeStateFor('node-1', 'sess-1');
      expect(rt2.subagents.single.status, SubagentStatus.completed);
      expect(rt2.hasRunningSubagents, isFalse);

      // Authoritative snapshot omitting subagents resets to empty.
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-1',
              'nodeId': 'node-1',
              'agentId': 'agy',
              'title': 'Demo',
              'status': 'idle',
            },
            'seq': 3,
            'totalEntryCount': 0,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'entries': const <Object?>[],
          },
        ),
      );
      expect(store.runtimeStateFor('node-1', 'sess-1').subagents, isEmpty);
    });

    test('LocalSessionRecord persists subagents and settles running to cancelled on cold hydrate', () {
      final rec = LocalSessionRecord(
        sessionId: 'local-1',
        agentId: 'agy',
        subagents: <Map<String, Object?>>[
          <String, Object?>{
            'id': 'sub-local-1',
            'title': 'Auditor',
            'status': 'running',
            'entryCount': 2,
          },
        ],
      );
      final roundTrip = LocalSessionRecord.fromJson(rec.toJson());
      expect(roundTrip, isNotNull);
      expect(roundTrip!.subagents, hasLength(1));

      final hydrate = roundTrip.toHydratePayload();
      final hydratedSubagents = hydrate['subagents'] as List<Object?>?;
      expect(hydratedSubagents, isNotNull);
      expect(
        (hydratedSubagents!.single as Map<String, Object?>)['status'],
        'cancelled',
      );
    });
  });

  group('SubagentsSheet widget (360x792 viewport)', () {
    testWidgets('renders selector chips and isolated entries cleanly without overflow', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 792);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime.utc(2026, 12, 31, 16, 10, 0);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SubagentsSheet(
              subagents: const <SubagentRecord>[
                SubagentRecord(
                  id: 'sub-1',
                  title: 'Codebase Researcher',
                  status: SubagentStatus.completed,
                  entryCount: 1,
                ),
                SubagentRecord(
                  id: 'sub-2',
                  title: 'Spear Shield Auditor',
                  status: SubagentStatus.running,
                  entryCount: 1,
                ),
              ],
              allEntries: <HubRemoteTranscriptEntry>[
                HubRemoteTranscriptEntry(
                  id: 'main-1',
                  type: 'assistant_message',
                  timestamp: now,
                  text: 'Mainline text hidden from sheet',
                ),
                HubRemoteTranscriptEntry(
                  id: 's1-tc',
                  type: 'tool_call',
                  timestamp: now,
                  toolCallId: 'sub-1:call_1',
                  title: 'Read AGENTS.md',
                  status: 'completed',
                  subagentId: 'sub-1',
                ),
                HubRemoteTranscriptEntry(
                  id: 's2-msg',
                  type: 'assistant_message',
                  timestamp: now,
                  text: 'Auditing subagent findings',
                  subagentId: 'sub-2',
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Subagents (2)'), findsOneWidget);
      expect(find.text('Auditing subagent findings'), findsOneWidget);
      expect(find.text('Mainline text hidden from sheet'), findsNothing);

      await tester.tap(find.text('Codebase Researcher'));
      await tester.pump();
      expect(find.text('Read AGENTS.md (completed)'), findsOneWidget);
      expect(find.text('Auditing subagent findings'), findsNothing);
    });
  });
}
