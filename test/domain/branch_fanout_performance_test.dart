import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_branches.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat/chat_timeline_incremental_builder.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';

import '../support/wire_fixtures.dart';
import 'domain_test_helpers.dart';

const int _kMainlineTurns = 375; // 375 * 4 = 1,500 mainline entries.

List<Map<String, Object?>> _buildLargeMainlineWireEntries({
  int turns = _kMainlineTurns,
}) {
  final base = DateTime.utc(2026, 12, 28, 8, 0);
  final out = <Map<String, Object?>>[];
  for (var i = 0; i < turns; i++) {
    final t = base.add(Duration(seconds: i * 10));
    out.add(<String, Object?>{
      'id': 'u-$i',
      'type': 'user_prompt',
      'text': 'Mainline prompt #$i checking system invariants.',
      'timestamp': t.toIso8601String(),
    });
    out.add(<String, Object?>{
      'id': 'th-$i',
      'type': 'agent_thought',
      'text': 'Reasoning step #$i over local history.',
      'timestamp': t.add(const Duration(seconds: 1)).toIso8601String(),
    });
    out.add(<String, Object?>{
      'id': 'tc-$i',
      'type': 'tool_call',
      'toolCallId': 'call-$i',
      'title': 'Read file_$i.dart',
      'kind': 'read',
      'status': 'completed',
      'timestamp': t.add(const Duration(seconds: 2)).toIso8601String(),
    });
    out.add(<String, Object?>{
      'id': 'a-$i',
      'type': kWireAssistantMessage,
      'text': 'Mainline assistant reply #$i with concrete findings.',
      'timestamp': t.add(const Duration(seconds: 3)).toIso8601String(),
    });
  }
  return out;
}

List<HubRemoteTranscriptEntry> _buildLargeMainlineEntries({
  int turns = _kMainlineTurns,
}) => _buildLargeMainlineWireEntries(turns: turns)
    .map(HubRemoteTranscriptEntry.fromJson)
    .toList(growable: true);

List<Map<String, Object?>> _sideBranchesWire({
  required String anchorEntryId,
  required String br1TurnStatus,
  required String br2TurnStatus,
  String br1Status = 'active',
  String br2Status = 'active',
  bool br1HasUnlanded = false,
  bool br2HasUnlanded = false,
}) => <Map<String, Object?>>[
  <String, Object?>{
    'branchId': 'br-alpha',
    'anchorEntryId': anchorEntryId,
    'agentProfileId': 'agy',
    'status': br1Status,
    'title': 'Alpha Branch',
    'turnStatus': br1TurnStatus,
    'hasUnlandedUpdates': br1HasUnlanded,
    'createdAt': '2026-12-28T10:00:00Z',
  },
  <String, Object?>{
    'branchId': 'br-beta',
    'anchorEntryId': anchorEntryId,
    'agentProfileId': 'codex',
    'status': br2Status,
    'title': 'Beta Branch',
    'turnStatus': br2TurnStatus,
    'hasUnlandedUpdates': br2HasUnlanded,
    'createdAt': '2026-12-28T10:00:01Z',
  },
];

void main() {
  group('Branch fanout · Cross-branch entryAppend streaming & index isolation', () {
    test(
      'entryAppend settles only same-branch streaming entries and _settleMirrorToolCalls stays synced with per-branch index',
      () {
        final mirror = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        final tmp = Directory.systemTemp.createTempSync('fanout_clobber_');
        final localStore = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: const Duration(milliseconds: 500),
        );
        addTearDown(() async {
          mirror.dispose();
          await localStore.flush();
          localStore.dispose();
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final wireEntries = <Map<String, Object?>>[
          ..._buildLargeMainlineWireEntries(turns: _kMainlineTurns),
          <String, Object?>{
            'id': 'u-anchor',
            'type': 'user_prompt',
            'text': 'Compare two architectures in parallel',
            'timestamp': '2026-12-28T11:00:00Z',
          },
          <String, Object?>{
            'id': 'm-stream',
            'type': kWireAssistantMessage,
            'text': 'Mainline still streaming…',
            'isStreaming': true,
            'timestamp': '2026-12-28T11:00:01Z',
          },
          <String, Object?>{
            'id': 'b1-msg-1',
            'type': kWireAssistantMessage,
            'branchId': 'br-alpha',
            'text': 'Alpha streaming chunk 1',
            'isStreaming': true,
            'timestamp': '2026-12-28T11:00:02Z',
          },
        ];

        final snap = wireSnapshotEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-clobber',
          seq: 1,
          status: 'running',
          entries: wireEntries,
        );
        mirror.handleSessionSnapshot(snap);
        localStore.ingestEnvelope(snap);

        final alphaBucketBeforeBetaDelta =
            mirror.branchEntriesMapFor(kLocalPhoneNodeId, 'sess-clobber')['br-alpha'];
        expect(alphaBucketBeforeBetaDelta, isNotNull);

        // Append a new streaming entry on sibling branch br-beta.
        final deltaBetaAppend = wireDeltaEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-clobber',
          seq: 2,
          ops: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': <String, Object?>{
                'id': 'b2-msg-1',
                'type': kWireAssistantMessage,
                'branchId': 'br-beta',
                'text': 'Beta streaming chunk 1',
                'isStreaming': true,
                'timestamp': '2026-12-28T11:00:03Z',
              },
            },
          ],
        );
        mirror.handleSessionDelta(deltaBetaAppend);
        localStore.ingestEnvelope(deltaBetaAppend);

        HubRemoteTranscriptEntry mirrorEntry(String id) => mirror
            .mirrorFor(kLocalPhoneNodeId, 'sess-clobber')!
            .entries
            .firstWhere((e) => e.id == id);
        Map<String, Object?> storeEntry(String id) => localStore
            .records['sess-clobber']!
            .entries
            .firstWhere((e) => e['id'] == id);

        // Sibling br-alpha and mainline streaming entries must NOT be clobbered.
        expect(
          mirrorEntry('b1-msg-1').isStreaming,
          isTrue,
          reason: 'br-beta entryAppend must not clobber br-alpha isStreaming',
        );
        expect(
          mirrorEntry('m-stream').isStreaming,
          isTrue,
          reason: 'br-beta entryAppend must not clobber mainline isStreaming',
        );
        expect(mirrorEntry('b2-msg-1').isStreaming, isTrue);
        expect(storeEntry('b1-msg-1')['isStreaming'], isTrue);
        expect(storeEntry('m-stream')['isStreaming'], isTrue);

        // Per-branch index isolation: mutating br-beta preserves br-alpha's exact
        // list reference while creating a new bucket for br-beta.
        final mapAfterBeta =
            mirror.branchEntriesMapFor(kLocalPhoneNodeId, 'sess-clobber');
        expect(
          identical(alphaBucketBeforeBetaDelta, mapAfterBeta['br-alpha']),
          isTrue,
          reason:
              'Mutating br-beta must preserve br-alpha list identity in per-branch index',
        );
        expect(mapAfterBeta['br-beta']?.map((e) => e.id), <String>['b2-msg-1']);

        // Same-branch entryAppend on br-alpha DOES settle prior br-alpha entry only.
        final deltaAlphaNext = wireDeltaEnvelope(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-clobber',
          seq: 3,
          ops: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': <String, Object?>{
                'id': 'b1-msg-2',
                'type': kWireAssistantMessage,
                'branchId': 'br-alpha',
                'text': 'Alpha second message',
                'isStreaming': true,
                'timestamp': '2026-12-28T11:00:04Z',
              },
            },
          ],
        );
        mirror.handleSessionDelta(deltaAlphaNext);
        localStore.ingestEnvelope(deltaAlphaNext);

        expect(mirrorEntry('b1-msg-1').isStreaming, isFalse);
        expect(mirrorEntry('b1-msg-2').isStreaming, isTrue);
        expect(mirrorEntry('b2-msg-1').isStreaming, isTrue);
        expect(mirrorEntry('m-stream').isStreaming, isTrue);
        expect(storeEntry('b1-msg-1')['isStreaming'], isFalse);
        expect(storeEntry('b2-msg-1')['isStreaming'], isTrue);
        expect(storeEntry('m-stream')['isStreaming'], isTrue);

        // Background tool-call settlement (_settleMirrorToolCalls) must also
        // update the per-branch index while preserving sibling list identity.
        mirror.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-clobber',
            seq: 4,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'b1-tool-1',
                  'type': 'tool_call',
                  'toolCallId': 'bg-branch-call-1',
                  'branchId': 'br-alpha',
                  'title': 'Run background branch task',
                  'kind': 'execute',
                  'status': 'in_progress',
                  'timestamp': '2026-12-28T11:00:05Z',
                },
              },
              <String, Object?>{
                'op': 'background_tasks_replace',
                'tasks': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'bg-task-1',
                    'toolCallId': 'bg-branch-call-1',
                    'status': 'running',
                    'command': 'sleep 30',
                  },
                ],
              },
            ],
          ),
        );
        final betaBucketBeforeBgSettle =
            mirror.branchEntriesMapFor(kLocalPhoneNodeId, 'sess-clobber')['br-beta'];
        mirror.markBackgroundTaskStopped(
          kLocalPhoneNodeId,
          'sess-clobber',
          'bg-task-1',
        );
        final alphaAfterBgSettle = mirror.branchEntriesFor(
          kLocalPhoneNodeId,
          'sess-clobber',
          'br-alpha',
        );
        final settledTool = alphaAfterBgSettle.firstWhere(
          (e) => e.id == 'b1-tool-1',
        );
        expect(
          settledTool.status,
          'failed',
          reason:
              '_settleMirrorToolCalls must sync settled side-branch tool calls into per-branch index',
        );
        expect(
          identical(
            betaBucketBeforeBgSettle,
            mirror.branchEntriesMapFor(kLocalPhoneNodeId, 'sess-clobber')['br-beta'],
          ),
          isTrue,
          reason:
              'Settling a br-alpha tool call must preserve sibling br-beta list identity',
        );
      },
    );
  });

  group('Branch fanout · Mainline prefix cache over 1,500 entries', () {
    test(
      'sideBranches status updates and >64 concurrent branch entries preserve _SettledPrefixCache',
      () {
        final builder = IncrementalTimelineBuilder();
        final entries = _buildLargeMainlineEntries(turns: _kMainlineTurns);
        entries.add(
          HubRemoteTranscriptEntry(
            id: 'u-anchor',
            type: 'user_prompt',
            text: 'Fanout anchor prompt',
            timestamp: DateTime.utc(2026, 12, 28, 11, 0),
          ),
        );
        // Seed 80 side-branch entries (> _kMaxTailBeforeAdvance = 64) after
        // the last mainline anchor so cache thrashing past 64 branch entries
        // is caught deterministically.
        for (var i = 0; i < 40; i++) {
          entries.add(
            HubRemoteTranscriptEntry(
              id: 'b1-$i',
              type: kWireAssistantMessage,
              branchId: 'br-alpha',
              text: 'Alpha chunk $i',
              isStreaming: i == 39,
              timestamp: DateTime.utc(2026, 12, 28, 11, 0, 1 + i),
            ),
          );
          entries.add(
            HubRemoteTranscriptEntry(
              id: 'b2-$i',
              type: kWireAssistantMessage,
              branchId: 'br-beta',
              text: 'Beta chunk $i',
              isStreaming: i == 39,
              timestamp: DateTime.utc(2026, 12, 28, 11, 1, 1 + i),
            ),
          );
        }
        expect(entries.length, greaterThanOrEqualTo(1581));

        List<PdaSideBranch> makeBranches({
          required String b1Turn,
          required String b2Turn,
        }) => PdaSideBranch.listFromJson(
          _sideBranchesWire(
            anchorEntryId: 'u-anchor',
            br1TurnStatus: b1Turn,
            br2TurnStatus: b2Turn,
          ),
        );

        final initialBranches = makeBranches(
          b1Turn: 'running',
          b2Turn: 'running',
        );
        final cold = builder.build(
          allEntries: entries,
          sideBranches: initialBranches,
          groupedBranches: groupSideBranchesByAnchor(initialBranches),
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(cold.hitPrefixCache, isFalse);
        expect(builder.fullRebuildCount, 1);

        var currentEntries = List<HubRemoteTranscriptEntry>.of(entries);
        final sw = Stopwatch()..start();
        const iterations = 40;
        for (var i = 0; i < iterations; i++) {
          final nextEntries = List<HubRemoteTranscriptEntry>.of(currentEntries);
          final targetIdx = nextEntries.length - 1;
          nextEntries[targetIdx] = nextEntries[targetIdx].copyWith(
            text: '${nextEntries[targetIdx].text} tok$i',
          );
          currentEntries = nextEntries;

          final nextBranches = makeBranches(
            b1Turn: 'running',
            b2Turn: i.isEven ? 'running' : 'idle',
          );
          final grouped = groupSideBranchesByAnchor(nextBranches);
          final res = builder.build(
            allEntries: currentEntries,
            sideBranches: nextBranches,
            groupedBranches: grouped,
            isRoomMode: false,
            showChainOfThought: true,
          );
          if (i == iterations - 1) {
            final fresh = IncrementalTimelineBuilder().build(
              allEntries: currentEntries,
              sideBranches: nextBranches,
              groupedBranches: grouped,
              isRoomMode: false,
              showChainOfThought: true,
            );
            expect(res.toItemSummaries(), fresh.toItemSummaries());
          }
        }
        sw.stop();

        // Emit structured benchmark line for reproducible before/after capture.
        debugPrint(
          '[BENCH][timeline_prefix] iterations=$iterations '
          'totalUs=${sw.elapsedMicroseconds} '
          'avgUs=${(sw.elapsedMicroseconds / iterations).toStringAsFixed(1)} '
          'fullRebuilds=${builder.fullRebuildCount} '
          'cacheHits=${builder.prefixCacheHits} '
          'lastTailProcessed=${builder.lastTailEntriesProcessed}',
        );

        expect(
          builder.fullRebuildCount,
          1,
          reason:
              'Status-only sideBranches updates must not invalidate settled prefix cache',
        );
        expect(builder.prefixCacheHits, iterations);
      },
    );
  });

  group('Branch fanout · High-frequency session write debounce', () {
    test(
      'sideBranchesReplace and branch streaming coalesce behind debounce; terminal status, branch land, and dispose flush immediately',
      () async {
        final tmp = Directory.systemTemp.createTempSync('fanout_debounce_');
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: const Duration(seconds: 30),
        );
        addTearDown(() async {
          await store.flush();
          store.dispose();
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final wireEntries = <Map<String, Object?>>[
          ..._buildLargeMainlineWireEntries(turns: _kMainlineTurns),
          <String, Object?>{
            'id': 'u-anchor',
            'type': 'user_prompt',
            'text': 'Fanout anchor',
            'timestamp': '2026-12-28T11:00:00Z',
          },
          <String, Object?>{
            'id': 'b1-1',
            'type': kWireAssistantMessage,
            'branchId': 'br-alpha',
            'text': 'Alpha start',
            'isStreaming': true,
            'timestamp': '2026-12-28T11:00:01Z',
          },
          <String, Object?>{
            'id': 'b2-1',
            'type': kWireAssistantMessage,
            'branchId': 'br-beta',
            'text': 'Beta start',
            'isStreaming': true,
            'timestamp': '2026-12-28T11:00:02Z',
          },
        ];

        store.ingestEnvelope(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-debounce',
            seq: 1,
            status: 'running',
            entries: wireEntries,
          ),
        );
        await store.flush();

        final sessionFile = File(p.join(sessionsDir, 'sess-debounce.json'));
        expect(sessionFile.existsSync(), isTrue);
        final baselineBytes = sessionFile.readAsStringSync();

        var immediateFlushObserved = 0;
        final sw = Stopwatch()..start();
        var seq = 2;
        for (var i = 0; i < 30; i++) {
          store.ingestEnvelope(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-debounce',
              seq: seq++,
              ops: <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'b2-1',
                  'delta': ' chunk_$i',
                  'isStreaming': true,
                },
                <String, Object?>{
                  'op': 'side_branches_replace',
                  'sideBranches': _sideBranchesWire(
                    anchorEntryId: 'u-anchor',
                    br1TurnStatus: 'running',
                    br2TurnStatus: i.isEven ? 'running' : 'idle',
                    br2HasUnlanded: i.isOdd,
                  ),
                },
              ],
            ),
          );
          if (!store.hasPendingDebouncedFlush('sess-debounce')) {
            immediateFlushObserved++;
          }
        }
        sw.stop();
        await pumpEventQueue();
        final diskContentDuringBurst = sessionFile.readAsStringSync();

        debugPrint(
          '[BENCH][local_store_burst] ops=30 '
          'ingestTotalUs=${sw.elapsedMicroseconds} '
          'avgUs=${(sw.elapsedMicroseconds / 30).toStringAsFixed(1)} '
          'immediateFlushes=$immediateFlushObserved '
          'diskUnchangedDuringBurst=${diskContentDuringBurst == baselineBytes}',
        );

        expect(
          immediateFlushObserved,
          0,
          reason:
              'sideBranchesReplace + branch streaming must coalesce instead of triggering immediate flushes',
        );
        expect(store.hasPendingDebouncedFlush('sess-debounce'), isTrue);
        expect(
          diskContentDuringBurst,
          baselineBytes,
          reason: 'No immediate disk write should occur inside debounce window',
        );

        // Branch land transitions a branch to landed -> flushes immediately.
        store.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-debounce',
            seq: seq++,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'side_branches_replace',
                'sideBranches': _sideBranchesWire(
                  anchorEntryId: 'u-anchor',
                  br1TurnStatus: 'idle',
                  br2TurnStatus: 'idle',
                  br1Status: 'landed',
                ),
              },
            ],
          ),
        );
        expect(
          store.hasPendingDebouncedFlush('sess-debounce'),
          isFalse,
          reason: 'Branch land must flush immediately',
        );
        await store.flush();
        expect(sessionFile.readAsStringSync(), contains('chunk_29'));

        // Another debounced streaming update followed by turn terminal status -> flushes immediately.
        store.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-debounce',
            seq: seq++,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'b2-1',
                'delta': ' final_tail',
              },
            ],
          ),
        );
        expect(store.hasPendingDebouncedFlush('sess-debounce'), isTrue);

        store.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-debounce',
            seq: seq++,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'idle',
              },
            ],
          ),
        );
        expect(
          store.hasPendingDebouncedFlush('sess-debounce'),
          isFalse,
          reason: 'Turn terminal status must flush pending debounced state immediately',
        );
        await store.flush();
        expect(sessionFile.readAsStringSync(), contains('final_tail'));

        // Dispose must also flush pending debounced writes immediately.
        store.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-debounce',
            seq: seq++,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'b2-1',
                'delta': ' flushed_on_dispose',
              },
            ],
          ),
        );
        expect(store.hasPendingDebouncedFlush('sess-debounce'), isTrue);
        store.dispose();
        expect(store.hasPendingDebouncedFlush('sess-debounce'), isFalse);
        await store.flush();
        expect(sessionFile.readAsStringSync(), contains('flushed_on_dispose'));
      },
    );
  });

  group('Branch fanout · Fixed-height preview, tail-only cards & background isolation (360x792)', () {
    testWidgets(
      'fixed-height preview prevents scroll jump, builds only tail cards, isolates background streaming rebuilds, and opens fullscreen reader',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              deviceId: 'dev_mobile_example0001',
              deviceName: 'Test PDA',
              uiMode: PdaSettings.uiModeStudio,
              spatialWorkspaceEnabled: false,
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        const sid = 'sess-fanout-ui';
        final entries = <Map<String, Object?>>[
          ..._buildLargeMainlineWireEntries(turns: _kMainlineTurns),
          <String, Object?>{
            'id': 'u-anchor',
            'type': 'user_prompt',
            'text': 'Evaluate two candidate designs',
            'timestamp': '2026-12-28T11:00:00Z',
          },
          // 24 entries in visible branch br-alpha to verify tail-only rendering.
          for (var i = 0; i < 24; i++)
            <String, Object?>{
              'id': 'b1-e-$i',
              'type': kWireAssistantMessage,
              'branchId': 'br-alpha',
              'text': 'Alpha step #$i detailed analysis line.',
              'timestamp': DateTime.utc(2026, 12, 28, 11, 0, 1 + i)
                  .toIso8601String(),
            },
          // Active streaming entry in background branch br-beta.
          <String, Object?>{
            'id': 'b2-e-0',
            'type': kWireAssistantMessage,
            'branchId': 'br-beta',
            'text': 'Beta initial reply.',
            'isStreaming': true,
            'timestamp': '2026-12-28T11:01:00Z',
          },
        ];

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 1,
              'header': <String, Object?>{
                'id': sid,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Fanout Performance',
                'agentId': 'agy',
                'status': 'running',
              },
              'entries': entries,
              'sideBranches': _sideBranchesWire(
                anchorEntryId: 'u-anchor',
                br1TurnStatus: 'idle',
                br2TurnStatus: 'running',
              ),
            },
          ),
        );

        await tester.pumpWidget(
          wrapDomainTestApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final stripFinder = find.byKey(
          const ValueKey<String>('inline-branch-strip-u-anchor'),
        );
        expect(stripFinder, findsOneWidget);

        // 1. Tail-only rendering: br-alpha has 24 entries, yet inline preview
        //    must instantiate far fewer TranscriptEntryCards (only tail window).
        final visibleBranchCards = find.descendant(
          of: stripFinder,
          matching: find.byType(TranscriptEntryCard),
        );
        final cardCountBefore = visibleBranchCards.evaluate().length;

        // 2. No nested vertical scrolling inside inline strip body.
        final nestedVerticalScrollables = find
            .descendant(of: stripFinder, matching: find.byType(Scrollable))
            .evaluate()
            .where(
              (el) => (el.widget as Scrollable).axisDirection == AxisDirection.down ||
                  (el.widget as Scrollable).axisDirection == AxisDirection.up,
            )
            .length;

        // 3. Fixed height shared across branches (~40% viewport height).
        final stripHeightAlpha = tester.getSize(stripFinder).height;

        // Switch to br-beta (1 short entry) and back to br-alpha (24 entries):
        // total strip height must stay invariant.
        await tester.tap(find.byKey(const ValueKey<String>('branch-tab-br-beta')));
        await tester.pump();
        final stripHeightBeta = tester.getSize(stripFinder).height;

        await tester.tap(
          find.byKey(const ValueKey<String>('branch-tab-br-alpha')),
        );
        await tester.pump();

        // 4. Measure rebuilds of visible br-alpha TranscriptEntryCards while
        //    background br-beta streams 20 deltas + status updates.
        var visibleCardRebuilds = 0;
        final prevDebugRebuild = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          prevDebugRebuild?.call(e, builtOnce);
          final w = e.widget;
          if (w is TranscriptEntryCard) {
            final k = w.key;
            if (k is ValueKey<String> && k.value.startsWith('branch_br-alpha_')) {
              visibleCardRebuilds++;
            }
          }
        };
        addTearDown(() {
          debugOnRebuildDirtyWidget = prevDebugRebuild;
        });

        final sw = Stopwatch()..start();
        var seq = 2;
        const streamTicks = 20;
        for (var i = 0; i < streamTicks; i++) {
          controller.mirrorStore.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              seq: seq++,
              ops: <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'b2-e-0',
                  'delta': '\nBeta streamed line $i with extra prose.',
                  'isStreaming': true,
                },
                <String, Object?>{
                  'op': 'side_branches_replace',
                  'sideBranches': _sideBranchesWire(
                    anchorEntryId: 'u-anchor',
                    br1TurnStatus: 'idle',
                    br2TurnStatus: i.isEven ? 'running' : 'idle',
                  ),
                },
              ],
            ),
          );
          await tester.pump();
        }
        sw.stop();

        debugPrint(
          '[BENCH][chat_bg_stream] ticks=$streamTicks '
          'totalMs=${(sw.elapsedMicroseconds / 1000).toStringAsFixed(2)} '
          'avgMs=${(sw.elapsedMicroseconds / 1000 / streamTicks).toStringAsFixed(2)} '
          'alphaCardsRendered=$cardCountBefore '
          'visibleCardRebuilds=$visibleCardRebuilds '
          'heightAlpha=${stripHeightAlpha.toStringAsFixed(1)} '
          'heightBeta=${stripHeightBeta.toStringAsFixed(1)} '
          'nestedVerticalScrollables=$nestedVerticalScrollables',
        );

        expect(
          nestedVerticalScrollables,
          0,
          reason: 'Inline branch preview must have zero nested vertical scrollables',
        );
        expect(
          cardCountBefore,
          lessThanOrEqualTo(6),
          reason: 'Inline preview must render only tail entries (<= 6), not all 24',
        );
        expect(
          (stripHeightAlpha - stripHeightBeta).abs(),
          lessThanOrEqualTo(1.0),
          reason:
              'Switching between 24-entry br-alpha ($stripHeightAlpha) and 1-entry br-beta ($stripHeightBeta) must keep height fixed',
        );
        final stripHeightAfterStreaming = tester.getSize(stripFinder).height;
        expect(
          (stripHeightAlpha - stripHeightAfterStreaming).abs(),
          lessThanOrEqualTo(1.0),
          reason: 'Streaming updates must not shift fixed inline branch height',
        );
        expect(
          stripHeightAlpha,
          inInclusiveRange(260.0, 460.0),
          reason: 'Inline branch strip height should track ~40% of 792dp viewport',
        );
        expect(
          visibleCardRebuilds,
          0,
          reason:
              'Background branch streaming must not rebuild visible br-alpha body cards',
        );
        expect(tester.takeException(), isNull);

        // 5. Tapping the Read-all pill opens the fullscreen reader with all 24
        //    entries (including early entry b1-e-0 omitted from inline tail)
        //    and zero overflow on 360x792.
        final readAllPill = find.byKey(
          const ValueKey<String>('branch-read-full-pill-br-alpha'),
        );
        expect(readAllPill, findsOneWidget);
        await tester.tap(readAllPill);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(
          find.byKey(const ValueKey<String>('branch-fullscreen-reader-br-alpha')),
          findsOneWidget,
        );
        expect(find.textContaining('24 messages'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('reader_br-alpha_b1-e-0')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey<String>('branch-reader-close')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('branch-fullscreen-reader-br-alpha')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
