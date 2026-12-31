import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
import 'package:polyglot_mobile/ui/widgets/child_completion_portal_chip.dart';
import 'package:polyglot_mobile/ui/widgets/sky_queue_rail_island.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';

import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';
import 'domain_test_helpers.dart';

HubEnvelope _childCompletedEvent({
  required String nodeId,
  required String parentNodeId,
  required String parentSessionId,
  required String childSessionId,
  required String sourceNodeId,
  String? childTitle,
  String status = 'completed',
  String summary = 'Done',
  String completedAt = '2026-12-28T09:30:00Z',
}) => HubEnvelope(
  type: HubMessageType.orchestrationChildCompleted,
  nodeId: nodeId,
  payload: <String, Object?>{
    'parentNodeId': parentNodeId,
    'parentSessionId': parentSessionId,
    'childSessionId': childSessionId,
    'childTitle': ?childTitle,
    'sourceNodeId': sourceNodeId,
    'sourceSessionId': childSessionId,
    'status': status,
    'summary': summary,
    'completedAt': completedAt,
    'notifyParentOnComplete': true,
  },
);

void main() {
  group('Persisted TranscriptEntry::ChildCompletion storage, mirror & dedupe', () {
    test(
      'LocalSessionStore persists all child_completion fields across immediate flush & cold restart',
      () async {
        final tmp = Directory.systemTemp.createTempSync('cc_store_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // Use a non-zero debounce to prove `child_completion` entry_append
        // triggers an immediate flush instead of waiting for debounce.
        final store = LocalSessionStore(
          sessionsDir: tmp.path,
          flushDebounce: const Duration(seconds: 30),
        );
        addTearDown(() async {
          await store.flush();
          store.dispose();
        });

        store.ingestEnvelope(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-parent-1',
            seq: 1,
            title: 'Parent',
            entries: <Map<String, Object?>>[
              wireChildCompletionEntry(
                id: 'cc-snap-1',
                childSessionId: 'child-ok',
                childTitle: 'Audit Worker',
                sourceNodeId: 'node-worker-2',
                status: 'completed',
                summary: 'All 14 checks passed.',
                timestamp: '2026-12-28T09:30:00Z',
              ),
            ],
          ),
        );

        // Ensure the baseline snapshot is written to disk first.
        await store.flush();
        expect(store.hasPendingDebouncedFlush('sess-parent-1'), isFalse);

        // First ingest a debounced `text_append` and confirm the 30s debounce
        // genuinely defers disk persistence.
        store.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-parent-1',
            seq: 2,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireAssistantEntry(
                  id: 'a-stream',
                  text: 'Working',
                  isStreaming: true,
                  timestamp: '2026-12-28T09:30:30Z',
                ),
              },
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-stream',
                'delta': '...',
              },
            ],
          ),
        );
        expect(
          store.hasPendingDebouncedFlush('sess-parent-1'),
          isTrue,
          reason: '30s debounce must hold non-immediate streaming writes in memory',
        );
        final beforeChildReload = LocalSessionStore(
          sessionsDir: tmp.path,
          flushDebounce: Duration.zero,
        );
        addTearDown(beforeChildReload.dispose);
        final beforeEntries =
            (beforeChildReload
                    .loadAll()
                    .single
                    .toHydratePayload()['entries']!
                as List)
                .cast<Map<String, Object?>>();
        expect(
          beforeEntries.any((e) => e['id'] == 'a-stream'),
          isFalse,
          reason: '30s debounce must still be active before child_completion',
        );

        // Now append `child_completion` entries and verify the debounce timer
        // is immediately cancelled and handed off to the disk write queue
        // BEFORE any explicit `store.flush()` call.
        store.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-parent-1',
            seq: 3,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireChildCompletionEntry(
                  id: 'cc-delta-fail',
                  childSessionId: 'child-fail',
                  childTitle: 'CI Runner',
                  sourceNodeId: 'node-worker-2',
                  status: 'failed',
                  error: 'Build failed: missing lockfile.',
                  timestamp: '2026-12-28T09:31:00Z',
                ),
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireChildCompletionEntry(
                  id: 'cc-delta-cancel',
                  childSessionId: 'child-cancel',
                  sourceNodeId: kLocalPhoneNodeId,
                  status: 'cancelled',
                  summary: 'Cancelled by user.',
                  timestamp: '2026-12-28T09:32:00Z',
                  branchId: 'br-1',
                  detached: true,
                  detachedAtEpoch: 3,
                ),
              },
            ],
          ),
        );
        expect(
          store.hasPendingDebouncedFlush('sess-parent-1'),
          isFalse,
          reason: 'child_completion entry_append must trigger immediate flush',
        );

        // Await completion of the already-enqueued async disk write, then
        // reload in a brand-new LocalSessionStore (cold restart).
        await store.flush();
        final reloaded = LocalSessionStore(
          sessionsDir: tmp.path,
          flushDebounce: Duration.zero,
        );
        addTearDown(reloaded.dispose);
        final records = reloaded.loadAll();
        expect(records, hasLength(1));
        final entries =
            (records.single.toHydratePayload()['entries']! as List)
                .cast<Map<String, Object?>>();

        expect(entries, hasLength(4));

        expect(entries[0]['type'], 'child_completion');
        expect(entries[0]['childSessionId'], 'child-ok');
        expect(entries[0]['childTitle'], 'Audit Worker');
        expect(entries[0]['sourceNodeId'], 'node-worker-2');
        expect(entries[0]['status'], 'completed');
        expect(entries[0]['summary'], 'All 14 checks passed.');

        expect(entries[1]['id'], 'a-stream');

        expect(entries[2]['childSessionId'], 'child-fail');
        expect(entries[2]['status'], 'failed');
        expect(entries[2]['error'], 'Build failed: missing lockfile.');

        expect(entries[3]['childSessionId'], 'child-cancel');
        expect(entries[3]['status'], 'cancelled');
        expect(entries[3]['branchId'], 'br-1');
        expect(entries[3]['detached'], isTrue);
        expect(entries[3]['detachedAtEpoch'], 3);
      },
    );

    test(
      'PdaSessionMirrorStore tracks child_completion across snapshot, delta, pagination, wire childTitle & cleanup',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        const nodeId = 'node-desktop-1';
        const sid = 'sess-parent';

        store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 10,
            entries: <Map<String, Object?>>[
              wireChildCompletionEntry(
                id: 'cc-1',
                childSessionId: 'child-1',
                childTitle: 'Snapshot Child',
                sourceNodeId: 'node-worker-1',
                status: 'completed',
                summary: 'Snap summary',
                timestamp: '2026-12-28T09:10:00Z',
              ),
            ],
          ),
        );
        expect(
          store.childCompletionForEntry(nodeId, sid, 'cc-1')?.childTitle,
          'Snapshot Child',
        );

        // Delta entry_append + entry_update.
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 11,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireChildCompletionEntry(
                  id: 'cc-2',
                  childSessionId: 'child-2',
                  sourceNodeId: 'node-worker-2',
                  status: 'failed',
                  error: 'Initial error',
                  timestamp: '2026-12-28T09:11:00Z',
                ),
              },
              <String, Object?>{
                'op': 'entry_update',
                'entryId': 'cc-2',
                'entry': wireChildCompletionEntry(
                  id: 'cc-2',
                  childSessionId: 'child-2',
                  childTitle: 'Updated Child',
                  sourceNodeId: 'node-worker-2',
                  status: 'failed',
                  error: 'Detailed error',
                  timestamp: '2026-12-28T09:11:00Z',
                ),
              },
            ],
          ),
        );
        final updated = store.childCompletionForEntry(nodeId, sid, 'cc-2');
        expect(updated?.childTitle, 'Updated Child');
        expect(updated?.error, 'Detailed error');

        // Older history page prepend preserves new older entries WITHOUT
        // overwriting newer sidecar metadata for already-present duplicate IDs.
        store.prependOlderPage(
          nodeId,
          sid,
          SessionEntriesPageResult(
            sessionId: sid,
            entries: const <CatalogEntry>[
              ChildCompletionCatalogEntry(
                id: 'cc-0',
                seq: 1,
                timestamp: '2026-12-28T09:00:00Z',
                childSessionId: 'child-0',
                childTitle: 'Earlier Child',
                sourceNodeId: 'node-worker-0',
                status: 'cancelled',
              ),
              ChildCompletionCatalogEntry(
                id: 'cc-2',
                seq: 2,
                timestamp: '2026-12-28T09:11:00Z',
                childSessionId: 'child-2',
                childTitle: 'Stale Duplicate Title',
                sourceNodeId: 'node-worker-2',
                status: 'failed',
                error: 'Stale error',
              ),
            ],
            totalEntryCount: 3,
            hasMoreBefore: false,
            nextBeforeCursor: null,
          ),
        );
        expect(
          store.childCompletionForEntry(nodeId, sid, 'cc-0')?.status,
          'cancelled',
        );
        expect(
          store.childCompletionForEntry(nodeId, sid, 'cc-2')?.childTitle,
          'Updated Child',
        );
        expect(
          store.childCompletionForEntry(nodeId, sid, 'cc-2')?.error,
          'Detailed error',
        );
        expect(store.childCompletionEntriesFor(nodeId, sid), hasLength(3));

        // Wire `childTitle` on orchestration.child_completed is preferred over fallback lookup.
        expect(
          store.handleChildCompleted(
            _childCompletedEvent(
              nodeId: nodeId,
              parentNodeId: nodeId,
              parentSessionId: sid,
              childSessionId: 'child-wire',
              childTitle: 'Wire Title From Daemon',
              sourceNodeId: 'node-worker-9',
              completedAt: '2026-12-28T09:20:00Z',
            ),
            resolveChildTitle: (_, _) => 'Stale Local Guess',
          ),
          isTrue,
        );
        expect(
          store
              .runtimeStateFor(nodeId, sid)
              .childCompletions
              .single
              .childTitle,
          'Wire Title From Daemon',
        );

        // Cleanup on removeMirror drops sidecar metadata.
        store.removeMirror(nodeId, sid);
        expect(store.childCompletionEntriesFor(nodeId, sid), isEmpty);
      },
    );

    test(
      'IncrementalTimelineBuilder strictly dedupes persisted vs live notices across prefix cache, legacy fallback & multi-turn same-child',
      () {
        final builder = IncrementalTimelineBuilder();
        final t0 = DateTime.utc(2026, 12, 28, 9, 0, 0);
        final t1 = DateTime.utc(2026, 12, 28, 9, 1, 0);
        final t2 = DateTime.utc(2026, 12, 28, 9, 5, 0);

        final eUser = HubRemoteTranscriptEntry(
          id: 'u-1',
          type: kWireUserPrompt,
          timestamp: t0,
          text: 'Delegate task',
        );
        final eAfter = HubRemoteTranscriptEntry(
          id: 'a-1',
          type: kWireAssistantMessage,
          timestamp: t1.add(const Duration(seconds: 5)),
          text: 'Got child result.',
        );
        final liveNotice1 = PdaChildCompletionNotice(
          parentSessionId: 'sess-parent',
          childSessionId: 'child-1',
          childTitle: 'Worker A',
          sourceNodeId: kLocalPhoneNodeId,
          sourceSessionId: 'child-1',
          status: 'completed',
          summary: 'Turn 1 done',
          completedAt: t1,
          notifyParentOnComplete: true,
        );

        // 1. Legacy daemon (no persisted child_completion entry): live notice renders as fallback.
        final legacyRes = builder.build(
          allEntries: <HubRemoteTranscriptEntry>[eUser, eAfter],
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          childCompletions: <PdaChildCompletionNotice>[liveNotice1],
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(
          legacyRes
              .toItemSummaries()
              .where((s) => s.kind == 'child_completion')
              .length,
          1,
        );
        expect(builder.settledPrefixEntryCount, greaterThan(0));

        // 2. Persisted child_completion arrives (even with different sourceNodeId alias
        // `dev_phone_paired` vs `android-local` and after prefix cache already held liveNotice1):
        // prefix cache MUST invalidate and emit strictly 1 persisted entry (0 duplicate live chips).
        final persistedEntry1 = HubRemoteTranscriptEntry(
          id: 'cc-1',
          type: kWireChildCompletion,
          timestamp: t1,
          title: 'Worker A',
          status: 'completed',
          text: 'Turn 1 done',
        );
        final persistedMap1 = <String, PdaChildCompletionEntry>{
          'cc-1': PdaChildCompletionEntry(
            id: 'cc-1',
            timestamp: t1,
            childSessionId: 'child-1',
            childTitle: 'Worker A',
            sourceNodeId: 'dev_phone_paired',
            status: 'completed',
            summary: 'Turn 1 done',
          ),
        };
        final dedupedRes = builder.build(
          allEntries: <HubRemoteTranscriptEntry>[eUser, persistedEntry1, eAfter],
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          childCompletions: <PdaChildCompletionNotice>[liveNotice1],
          persistedChildCompletions: persistedMap1,
          isRoomMode: false,
          showChainOfThought: true,
        );
        final dedupedSummaries = dedupedRes.toItemSummaries();
        expect(
          dedupedSummaries.where((s) => s.kind == 'child_completion'),
          isEmpty,
        );
        expect(
          dedupedSummaries.where((s) => s.stableId == 'entry:cc-1'),
          hasLength(1),
        );

        // 3. Multi-turn same-child: Turn 2 live notice arrives before Turn 2 persisted entry;
        // 1-to-1 matching consumes Turn 1 and STILL shows Turn 2 live notice.
        final liveNotice2 = PdaChildCompletionNotice(
          parentSessionId: 'sess-parent',
          childSessionId: 'child-1',
          childTitle: 'Worker A',
          sourceNodeId: kLocalPhoneNodeId,
          sourceSessionId: 'child-1',
          status: 'completed',
          summary: 'Turn 2 done',
          completedAt: t2,
          notifyParentOnComplete: true,
        );
        final multiTurnRes = builder.build(
          allEntries: <HubRemoteTranscriptEntry>[eUser, persistedEntry1, eAfter],
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          childCompletions: <PdaChildCompletionNotice>[liveNotice1, liveNotice2],
          persistedChildCompletions: persistedMap1,
          isRoomMode: false,
          showChainOfThought: true,
        );
        final multiSummaries = multiTurnRes.toItemSummaries();
        expect(
          multiSummaries.where((s) => s.stableId == 'entry:cc-1'),
          hasLength(1),
        );
        expect(
          multiSummaries.where((s) => s.kind == 'child_completion'),
          hasLength(1),
        );

        // 4. Detached persisted child_completion does NOT render and does NOT falsely suppress a live notice.
        final detachedEntry = HubRemoteTranscriptEntry(
          id: 'cc-detached',
          type: kWireChildCompletion,
          timestamp: t1,
          status: 'completed',
          detached: true,
        );
        final detachedRes = builder.build(
          allEntries: <HubRemoteTranscriptEntry>[eUser, detachedEntry, eAfter],
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          childCompletions: <PdaChildCompletionNotice>[liveNotice1],
          persistedChildCompletions: <String, PdaChildCompletionEntry>{
            'cc-detached': PdaChildCompletionEntry(
              id: 'cc-detached',
              timestamp: t1,
              childSessionId: 'child-1',
              sourceNodeId: kLocalPhoneNodeId,
              status: 'completed',
              detached: true,
            ),
          },
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(
          detachedRes
              .toItemSummaries()
              .where((s) => s.stableId == 'entry:cc-detached'),
          isEmpty,
        );
        expect(
          detachedRes
              .toItemSummaries()
              .where((s) => s.kind == 'child_completion'),
          hasLength(1),
        );

        // 5. Cross-node clock skew / busy-parent queue delay (>60s, e.g. 5 min)
        // still dedupes via Pass 3 detail-text correlation without falsely
        // suppressing distinct turns whose summaries differ.
        final skewedPersistedTime = t1.add(const Duration(minutes: 5));
        final skewedEntry = HubRemoteTranscriptEntry(
          id: 'cc-skew',
          type: kWireChildCompletion,
          timestamp: skewedPersistedTime,
          title: 'Worker A',
          status: 'completed',
          text: 'Turn 1 done',
        );
        final skewedMap = <String, PdaChildCompletionEntry>{
          'cc-skew': PdaChildCompletionEntry(
            id: 'cc-skew',
            timestamp: skewedPersistedTime,
            childSessionId: 'child-1',
            childTitle: 'Worker A',
            sourceNodeId: 'node-desktop-1',
            status: 'completed',
            summary: 'Turn 1 done',
          ),
        };
        final skewedRes = builder.build(
          allEntries: <HubRemoteTranscriptEntry>[eUser, skewedEntry, eAfter],
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          childCompletions: <PdaChildCompletionNotice>[
            liveNotice1,
            liveNotice2,
          ],
          persistedChildCompletions: skewedMap,
          isRoomMode: false,
          showChainOfThought: true,
        );
        final skewedSummaries = skewedRes.toItemSummaries();
        expect(
          skewedSummaries.where((s) => s.stableId == 'entry:cc-skew'),
          hasLength(1),
        );
        // `liveNotice1` (same summary, 5m skew) is consumed; `liveNotice2`
        // (different summary, distinct turn) remains visible.
        expect(
          skewedSummaries.where((s) => s.kind == 'child_completion'),
          hasLength(1),
        );

        // 6. Room Mode renders persisted `child_completion` entries and still
        // strictly suppresses duplicate live notices.
        final roomRes = builder.build(
          allEntries: <HubRemoteTranscriptEntry>[eUser, persistedEntry1, eAfter],
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          childCompletions: <PdaChildCompletionNotice>[liveNotice1],
          persistedChildCompletions: persistedMap1,
          isRoomMode: true,
          showChainOfThought: false,
        );
        final roomSummaries = roomRes.toItemSummaries();
        expect(
          roomSummaries.where((s) => s.stableId == 'entry:cc-1'),
          hasLength(1),
        );
        expect(
          roomSummaries.where((s) => s.kind == 'child_completion'),
          isEmpty,
        );
      },
    );
  });

  group('ChildCompletionPortalChip UI, cold restart & 360x792 layout gates', () {
    for (final brightness in const <Brightness>[
      Brightness.dark,
      Brightness.light,
    ]) {
      testWidgets(
        'renders completed/failed/cancelled persisted entries with zero double-render, cold-restart parity, expandable details, navigation & zero 360x792 overflow (${brightness.name})',
        (tester) async {
          useNarrowPhoneViewport(tester);

          final tmp = Directory.systemTemp.createTempSync(
            'cc_ui_${brightness.name}_',
          );
          const initialLocalNode = HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-parent',
                nodeId: kLocalPhoneNodeId,
                title: 'Parent Chat',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-child-ok',
                nodeId: kLocalPhoneNodeId,
                title:
                    'Integration Audit Worker With Extra Long Title For Narrow Width',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-child-fail',
                nodeId: kLocalPhoneNodeId,
                title: 'CI Runner',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-child-cancel',
                nodeId: kLocalPhoneNodeId,
                title: '',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          );
          late final LocalSessionStore liveStore;
          late final FakeLocalEngineHarness harness;
          late final PdaController controller;
          final sessionsDir = p.join(tmp.path, 'local_sessions');
          await tester.runAsync(() async {
            liveStore = LocalSessionStore(
              sessionsDir: sessionsDir,
              flushDebounce: Duration.zero,
            );
            harness = FakeLocalEngineHarness(
              supportDir: tmp,
              initialNode: initialLocalNode,
              sessionStore: liveStore,
            );
            controller = PdaController(
              settingsStore: MemoryPdaSettingsStore(
                const PdaSettings(
                  deviceId: 'phone-paired-1',
                  deviceName: 'Pixel PDA',
                  uiMode: PdaSettings.uiModeStudio,
                  spatialWorkspaceEnabled: false,
                ),
              ),
              localAcpdService: harness.service,
              autoReconnect: false,
              enableLocalAcpd: true,
            );
            await controller.init(autoConnect: false);
          });
          addTearDown(() {
            controller.dispose();
            harness.dispose();
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final snapEnv = wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-parent',
            seq: 1,
            title: 'Parent Chat',
            entries: <Map<String, Object?>>[
              wireUserEntry(
                id: 'u-1',
                text: 'Run audits',
                timestamp: '2026-12-28T09:29:00Z',
              ),
              wireChildCompletionEntry(
                id: 'cc-ok',
                childSessionId: 'sess-child-ok',
                childTitle:
                    'Integration Audit Worker With Extra Long Title For Narrow Width',
                sourceNodeId: kLocalPhoneNodeId,
                status: 'completed',
                summary:
                    'All 14 integration checks passed cleanly with zero regressions on narrow mobile viewports.',
                timestamp: '2026-12-28T09:30:00Z',
              ),
              wireChildCompletionEntry(
                id: 'cc-fail',
                childSessionId: 'sess-child-fail',
                childTitle: 'CI Runner',
                sourceNodeId: 'phone-paired-1',
                status: 'failed',
                error:
                    'Build failed: missing lockfile entry for acme-utils in packages/core/pubspec.lock.',
                timestamp: '2026-12-28T09:31:00Z',
              ),
              wireChildCompletionEntry(
                id: 'cc-cancel',
                childSessionId: 'sess-child-cancel',
                // Deliberately omit childTitle to verify fallback to childSessionId.
                sourceNodeId: kLocalPhoneNodeId,
                status: 'cancelled',
                summary: 'Cancelled before completion.',
                timestamp: '2026-12-28T09:32:00Z',
              ),
              wireAssistantEntry(
                id: 'a-1',
                text: 'Reviewed all three child runs.',
                timestamp: '2026-12-28T09:33:00Z',
              ),
            ],
          );

          // Persist in LocalSessionStore AND deliver to live mirrorStore.
          await tester.runAsync(() async {
            harness.service.sessionStore.ingestEnvelope(snapEnv);
            await harness.service.sessionStore.flush();
          });
          controller.mirrorStore.handleSessionSnapshot(snapEnv);

          // ALSO fire matching live `orchestration.child_completed` notices for
          // all three entries to prove STRICT zero double-render.
          controller.mirrorStore.handleChildCompleted(
            _childCompletedEvent(
              nodeId: kLocalPhoneNodeId,
              parentNodeId: kLocalPhoneNodeId,
              parentSessionId: 'sess-parent',
              childSessionId: 'sess-child-ok',
              childTitle:
                  'Integration Audit Worker With Extra Long Title For Narrow Width',
              sourceNodeId: kLocalPhoneNodeId,
              status: 'completed',
              summary: 'All 14 integration checks passed.',
              completedAt: '2026-12-28T09:30:00Z',
            ),
          );
          controller.mirrorStore.handleChildCompleted(
            _childCompletedEvent(
              nodeId: kLocalPhoneNodeId,
              parentNodeId: kLocalPhoneNodeId,
              parentSessionId: 'sess-parent',
              childSessionId: 'sess-child-fail',
              childTitle: 'CI Runner',
              sourceNodeId: 'phone-paired-1',
              status: 'failed',
              summary: 'Build failed.',
              completedAt: '2026-12-28T09:31:00Z',
            ),
          );
          controller.mirrorStore.handleChildCompleted(
            _childCompletedEvent(
              nodeId: kLocalPhoneNodeId,
              parentNodeId: kLocalPhoneNodeId,
              parentSessionId: 'sess-parent',
              childSessionId: 'sess-child-cancel',
              sourceNodeId: kLocalPhoneNodeId,
              status: 'cancelled',
              summary: 'Cancelled before completion.',
              completedAt: '2026-12-28T09:32:00Z',
            ),
          );

          await tester.pumpWidget(
            wrapDomainTestApp(
              ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-parent',
              ),
              brightness: brightness,
            ),
          );
          await tester.pumpAndSettle();

          // Exactly 3 chips (zero double render from live notices) and zero overflow.
          expect(find.byType(ChildCompletionPortalChip), findsNWidgets(3));
          expect(find.text('sess-child-cancel'), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Expand summary on completed chip and error on failed chip cleanly on 360x792.
          expect(
            find.byKey(const ValueKey<String>('child-completion-detail-cc-ok')),
            findsNothing,
          );
          final okTapSize = tester.getSize(
            find.byKey(const ValueKey<String>('child-completion-tap-cc-ok')),
          );
          final okToggleSize = tester.getSize(
            find.byKey(
              const ValueKey<String>('child-completion-detail-toggle-cc-ok'),
            ),
          );
          expect(okTapSize.height, greaterThanOrEqualTo(44.0));
          expect(okToggleSize.width, greaterThanOrEqualTo(44.0));
          expect(okToggleSize.height, greaterThanOrEqualTo(44.0));

          await tester.tap(
            find.byKey(
              const ValueKey<String>('child-completion-detail-toggle-cc-ok'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('child-completion-detail-cc-ok')),
            findsOneWidget,
          );
          expect(
            find.textContaining('All 14 integration checks passed cleanly'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          await tester.tap(
            find.byKey(
              const ValueKey<String>('child-completion-detail-toggle-cc-fail'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.textContaining('missing lockfile entry for acme-utils'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          // Tapping the chip navigates directly to the child session.
          await tester.tap(
            find.byKey(const ValueKey<String>('child-completion-tap-cc-ok')),
          );
          await tester.pumpAndSettle();
          expect(
            tester.widget<ChatScreen>(find.byType(ChatScreen).last).sessionId,
            'sess-child-ok',
          );
          expect(tester.takeException(), isNull);

          // Cold restart parity: reload from disk into a fresh controller with
          // empty in-memory `runtimeState.childCompletions`.
          late final LocalSessionStore coldStore;
          late final FakeLocalEngineHarness coldHarness;
          late final PdaController coldController;
          await tester.runAsync(() async {
            coldStore = LocalSessionStore(
              sessionsDir: sessionsDir,
              flushDebounce: Duration.zero,
            );
            coldStore.loadAll();
            coldHarness = FakeLocalEngineHarness(
              supportDir: tmp,
              initialNode: initialLocalNode,
              sessionStore: coldStore,
            );
            coldController = PdaController(
              settingsStore: MemoryPdaSettingsStore(
                const PdaSettings(
                  deviceId: 'phone-paired-1',
                  deviceName: 'Pixel PDA',
                  uiMode: PdaSettings.uiModeStudio,
                  spatialWorkspaceEnabled: false,
                ),
              ),
              localAcpdService: coldHarness.service,
              autoReconnect: false,
              enableLocalAcpd: true,
            );
            await coldController.init(autoConnect: false);
          });
          addTearDown(() {
            coldController.dispose();
            coldHarness.dispose();
          });
          final coldRec = coldStore.records['sess-parent']!;
          final hydratedEntries =
              (coldRec.toHydratePayload()['entries']! as List)
                  .cast<Map<String, Object?>>();
          coldController.mirrorStore.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-parent',
              seq: 1,
              title: 'Parent Chat',
              entries: hydratedEntries,
            ),
          );
          expect(
            coldController
                .runtimeStateFor(kLocalPhoneNodeId, 'sess-parent')
                .childCompletions,
            isEmpty,
          );

          await tester.pumpWidget(
            KeyedSubtree(
              key: const ValueKey<String>('cold-restart-root'),
              child: wrapDomainTestApp(
                ChatScreen(
                  controller: coldController,
                  nodeId: kLocalPhoneNodeId,
                  sessionId: 'sess-parent',
                ),
                brightness: brightness,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Cold-restarted timeline renders identical 3 chips with zero overflow.
          expect(find.byType(ChildCompletionPortalChip), findsNWidgets(3));
          expect(find.text('sess-child-cancel'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'Room Mode 360x792 renders multi-turn same-child persisted entries with independent expand state, short-title alignment & zero double-render',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final tmp = Directory.systemTemp.createTempSync('cc_room_ui_');
        const localNode = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          sessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-parent',
              nodeId: kLocalPhoneNodeId,
              title: 'Parent Chat',
              agentId: 'demo-acp',
              status: 'idle',
            ),
            HubRemoteSession(
              id: 'sess-child-ci',
              nodeId: kLocalPhoneNodeId,
              title: 'CI',
              agentId: 'demo-acp',
              status: 'idle',
            ),
          ],
        );

        late final FakeLocalEngineHarness harness;
        late final PdaController controller;
        await tester.runAsync(() async {
          harness = FakeLocalEngineHarness(
            supportDir: tmp,
            initialNode: localNode,
          );
          controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              const PdaSettings(
                deviceId: 'phone-paired-1',
                deviceName: 'Pixel PDA',
                uiMode: PdaSettings.uiModeRoom,
                spatialWorkspaceEnabled: false,
              ),
            ),
            localAcpdService: harness.service,
            autoReconnect: false,
            enableLocalAcpd: true,
          );
          await controller.init(autoConnect: false);
        });
        addTearDown(() {
          controller.dispose();
          harness.dispose();
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-parent',
            seq: 1,
            title: 'Parent Chat',
            entries: <Map<String, Object?>>[
              wireUserEntry(
                id: 'u-1',
                text: 'Run CI twice',
                timestamp: '2026-12-28T09:29:00Z',
              ),
              wireChildCompletionEntry(
                id: 'cc-turn-1',
                childSessionId: 'sess-child-ci',
                childTitle: 'CI',
                sourceNodeId: kLocalPhoneNodeId,
                status: 'completed',
                summary:
                    'First run passed across every single narrow-viewport widget invariant.',
                timestamp: '2026-12-28T09:30:00Z',
              ),
              wireChildCompletionEntry(
                id: 'cc-turn-2',
                childSessionId: 'sess-child-ci',
                // Omit childTitle to also verify live title resolution ("CI").
                sourceNodeId: kLocalPhoneNodeId,
                status: 'failed',
                error: 'Second run failed due to flaky network timeout.',
                timestamp: '2026-12-28T09:32:00Z',
              ),
            ],
          ),
        );
        // Fire matching live notice to verify zero double-render in Room Mode.
        controller.mirrorStore.handleChildCompleted(
          _childCompletedEvent(
            nodeId: kLocalPhoneNodeId,
            parentNodeId: kLocalPhoneNodeId,
            parentSessionId: 'sess-parent',
            childSessionId: 'sess-child-ci',
            childTitle: 'CI',
            sourceNodeId: kLocalPhoneNodeId,
            status: 'completed',
            summary:
                'First run passed across every single narrow-viewport widget invariant.',
            completedAt: '2026-12-28T09:30:00Z',
          ),
        );

        await tester.pumpWidget(
          wrapDomainTestApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-parent',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ChildCompletionPortalChip), findsNWidgets(2));
        expect(find.text('CI'), findsNWidgets(2));
        expect(tester.takeException(), isNull);

        // Expand ONLY turn 1; turn 2 stays collapsed (distinct keys & state).
        await tester.tap(
          find.byKey(
            const ValueKey<String>('child-completion-detail-toggle-cc-turn-1'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('child-completion-detail-cc-turn-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('child-completion-detail-cc-turn-2')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'standalone TranscriptEntryCard without sidecar renders strictly display-only chip (never navigates with fabricated ID)',
      (tester) async {
        useNarrowPhoneViewport(tester);
        var portalCalls = 0;

        await tester.pumpWidget(
          wrapDomainTestApp(
            Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(14),
                child: TranscriptEntryCard(
                  onOpenSessionPortal: (_) => portalCalls++,
                  entry: HubRemoteTranscriptEntry(
                    id: 'cc-standalone',
                    type: kWireChildCompletion,
                    timestamp: DateTime.utc(2026, 12, 28, 9, 30),
                    title: 'Standalone Worker',
                    status: 'failed',
                    error: 'Process exited with code 1.',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ChildCompletionPortalChip), findsOneWidget);
        expect(find.text('Standalone Worker'), findsOneWidget);

        // Tapping primary area expands detail instead of navigating to a
        // fabricated session ID.
        await tester.tap(
          find.byKey(const ValueKey<String>('child-completion-tap-cc-standalone')),
        );
        await tester.pumpAndSettle();
        expect(portalCalls, 0);
        expect(
          find.byKey(const ValueKey<String>('child-completion-detail-cc-standalone')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SkyQueueRailIsland renders isChildCompletionNotification as non-editable semantic pill without exposing raw [Child session] wire text',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final swapped = <String>[];
        final actions = <(String, String?)>[];

        final runtimeState = PdaSessionRuntimeState(
          queuedPrompts: <PdaQueuedPrompt>[
            const PdaQueuedPrompt(
              id: 'q-user',
              text: 'Follow up after audit',
            ),
            const PdaQueuedPrompt(
              id: 'q-child',
              text:
                  '[Child session child-golden-1 (node-worker-1) completed]\nFinished benchmark run.',
              sourceSessionId: 'child-golden-1',
              sourceSessionTitle: 'Benchmark Worker',
              isChildCompletionNotification: true,
            ),
          ],
        );

        await tester.pumpWidget(
          wrapDomainTestApp(
            Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(14),
                child: SkyQueueRailIsland(
                  runtimeState: runtimeState,
                  swapInFlight: false,
                  onQueueAction: (action, {itemId}) async {
                    actions.add((action, itemId));
                  },
                  onAtomicSwap: (item) async {
                    swapped.add(item.id);
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Expand the queue rail.
        await tester.tap(
          find.byKey(const ValueKey<String>('sky-queue-anchor-badge')),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('[Child session'), findsNothing);
        expect(find.text('Child completed · Benchmark Worker'), findsOneWidget);
        expect(find.text('Follow up after audit'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Dragging the child notification pill down must NOT trigger atomic swap.
        final childPill = find.byKey(
          const ValueKey<String>('sky-queue-item-q-child'),
        );
        await tester.drag(childPill, const Offset(0, 60));
        await tester.pumpAndSettle();
        expect(swapped, isEmpty);

        // Removing the queued child notification via the remove button still works.
        await tester.tap(
          find.byKey(const ValueKey<String>('sky-queue-item-remove-q-child')),
        );
        await tester.pumpAndSettle();
        expect(actions, const <(String, String?)>[('remove', 'q-child')]);
      },
    );
  });
}
