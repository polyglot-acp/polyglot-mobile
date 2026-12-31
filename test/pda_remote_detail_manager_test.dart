import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_relay_host_catalog_bridge.dart';
import 'package:polyglot_mobile/state/pda_remote_detail_manager.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';

import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

TextByteSlice _fullSlice(String text) {
  final len = utf8.encode(text).length;
  return TextByteSlice(
    offsetBytes: 0,
    lengthBytes: len,
    totalBytes: len,
    isComplete: true,
  );
}

TextByteSlice _slice(
  String chunk, {
  required int offsetBytes,
  required int totalBytes,
  required bool isComplete,
}) => TextByteSlice(
  offsetBytes: offsetBytes,
  lengthBytes: utf8.encode(chunk).length,
  totalBytes: totalBytes,
  isComplete: isComplete,
);

void main() {
  group('ADR 0007 strict remote catalog validation (zero legacy fallback)', () {
    test(
      'rejects remote session.snapshot missing required catalog fields or containing forbidden legacy keys',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        // 1. Missing totalEntryCount / pendingApprovalIds -> rejected with subscribeError.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-remote-1',
            payload: <String, Object?>{
              'sessionId': 's-bad-1',
              'seq': 1,
              'header': <String, Object?>{'id': 's-bad-1', 'status': 'idle'},
              'entries': const <Object?>[],
            },
          ),
        );
        expect(
          store.catalogOverlayFor('node-remote-1', 's-bad-1')?.subscribeError,
          isNotNull,
        );
        expect(store.mirrorFor('node-remote-1', 's-bad-1'), isNull);

        // 2. Forbidden legacy pendingApprovals / tool_call.rawInput -> rejected.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-remote-1',
            payload: <String, Object?>{
              'sessionId': 's-bad-2',
              'seq': 1,
              'totalEntryCount': 1,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'pendingApprovals': const <Object?>[],
              'header': <String, Object?>{'id': 's-bad-2', 'status': 'idle'},
              'entries': const <Object?>[],
            },
          ),
        );
        expect(
          store.catalogOverlayFor('node-remote-1', 's-bad-2')?.subscribeError,
          contains('pendingApprovals'),
        );

        // 3. In-process local engine node retains full-entry snapshot support.
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 's-local-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 's-local-1',
                'nodeId': 'android-local',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'th-local',
                  'type': 'thought',
                  'text': 'In-process local reasoning stays full-entry.',
                  'timestamp': '2026-12-30T00:00:00Z',
                },
              ],
            },
          ),
        );
        expect(
          store.mirrorFor('android-local', 's-local-1')?.entries.single.text,
          'In-process local reasoning stays full-entry.',
        );
      },
    );

    test(
      'rejects remote session.delta with forbidden legacy heavy fields and legacy approval.requested',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        const nodeId = 'node-remote-2';
        const sid = 's-strict-delta';
        store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-1',
                seq: 1,
                title: 'Run tests',
                status: 'in_progress',
                detailTag: 'tc-v1',
              ),
            ],
          ),
        );

        // Forbidden legacy rawOutput in tool_call_patch is rejected; lastSeq stays 1.
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'entryId': 'tc-1',
                'toolCallId': 'tc-1',
                'detailTag': 'tc-v2',
                'rawOutput': <String, Object?>{'stdout': 'forbidden'},
              },
            ],
          ),
        );
        expect(store.mirrorFor(nodeId, sid)!.lastSeq, 1);
        expect(store.mirrorFor(nodeId, sid)!.entries.single.output, isNull);

        // Forbidden legacy toolCall in remote approval.requested is rejected.
        store.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: nodeId,
            payload: const <String, Object?>{
              'approvalId': 'appr-legacy',
              'nodeId': nodeId,
              'sessionId': sid,
              'kind': 'permission',
              'receivedAt': '2026-12-30T00:00:00Z',
              'permission': <String, Object?>{
                'toolName': 'run_command',
                'toolCall': <String, Object?>{'rawInput': 'forbidden'},
                'options': <Object?>[],
                'changedFiles': <Object?>[],
                'details': <Object?>[],
                'inlineDetail': <Object?>[],
                'hasMoreDetail': false,
                'nextDetailCursor': null,
                'totalDetailBytes': 0,
              },
            },
          ),
        );
        expect(store.mirrorFor(nodeId, sid)!.pendingApprovals, isEmpty);
      },
    );
  });

  group('ADR 0007 catalog pagination & UTF-8 multi-page prose reassembly', () {
    test(
      'reassembles multi-page UTF-8 prose slice losslessly and flags missing cursor honestly',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        const nodeId = 'node-prose';
        const sid = 'sess-prose';
        const partA = '前半段中文与🚀UTF-8内容 · ';
        const partB = '后半段收尾✨';
        final full = '$partA$partB';
        final bytesA = utf8.encode(partA).length;
        final bytesB = utf8.encode(partB).length;
        final totalBytes = bytesA + bytesB;

        // Snapshot delivers trailing slice [bytesA .. totalBytes) (incomplete).
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 5,
              'totalEntryCount': 2,
              'hasMoreBefore': true,
              'nextBeforeCursor': <String, Object?>{
                'entrySeq': 1,
                'textEndByte': bytesA,
              },
              'pendingApprovalIds': const <String>[],
              'header': <String, Object?>{
                'id': sid,
                'nodeId': nodeId,
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'a-long',
                  'seq': 1,
                  'type': 'assistant_message',
                  'text': partB,
                  'textSlice': <String, Object?>{
                    'offsetBytes': bytesA,
                    'lengthBytes': bytesB,
                    'totalBytes': totalBytes,
                    'isComplete': false,
                  },
                  'isStreaming': false,
                  'timestamp': '2026-12-30T00:00:01Z',
                },
              ],
            },
          ),
        );
        expect(
          store.catalogOverlayFor(nodeId, sid)?.entryMeta('a-long')?.isTextIncomplete,
          isTrue,
        );

        // Older page supplies [0 .. bytesA) -> reassembled losslessly in place.
        store.prependOlderPage(
          nodeId,
          sid,
          SessionEntriesPageResult(
            sessionId: sid,
            entries: <CatalogEntry>[
              UserPromptCatalogEntry(
                id: 'u-0',
                seq: 0,
                timestamp: '2026-12-30T00:00:00Z',
                text: 'Question',
                textSlice: _fullSlice('Question'),
              ),
              AssistantMessageCatalogEntry(
                id: 'a-long',
                seq: 1,
                timestamp: '2026-12-30T00:00:01Z',
                text: partA,
                textSlice: _slice(
                  partA,
                  offsetBytes: 0,
                  totalBytes: totalBytes,
                  isComplete: false,
                ),
                isStreaming: false,
              ),
            ],
            totalEntryCount: 2,
            hasMoreBefore: false,
            nextBeforeCursor: null,
          ),
        );

        final mirror = store.mirrorFor(nodeId, sid)!;
        expect(mirror.entries.map((e) => e.id), <String>['u-0', 'a-long']);
        expect(mirror.entries[1].text, full);
        expect(
          store.catalogOverlayFor(nodeId, sid)?.entryMeta('a-long')?.isTextIncomplete,
          isFalse,
        );

        // Missing cursor fault (hasMoreBefore=true && nextBeforeCursor=null) surfaces error & stops.
        store.prependOlderPage(
          nodeId,
          sid,
          SessionEntriesPageResult(
            sessionId: sid,
            entries: <CatalogEntry>[
              AssistantMessageCatalogEntry(
                id: 'a-gap',
                seq: 0,
                timestamp: '2026-12-30T00:00:00Z',
                text: 'tail',
                textSlice: _slice(
                  'tail',
                  offsetBytes: 10,
                  totalBytes: 14,
                  isComplete: false,
                ),
                isStreaming: false,
              ),
            ],
            totalEntryCount: 3,
            hasMoreBefore: true,
            nextBeforeCursor: null,
          ),
        );
        expect(store.mirrorFor(nodeId, sid)!.hasMoreBefore, isFalse);
        expect(
          store.mirrorFor(nodeId, sid)!.loadMoreError,
          contains('missing nextBeforeCursor'),
        );
        expect(
          store.catalogOverlayFor(nodeId, sid)?.entryMeta('a-gap')?.isTextIncomplete,
          isTrue,
        );
      },
    );
  });

  group('PdaRemoteDetailManager (AC1, AC3, and all 4 PR C pitfalls)', () {
    const nodeId = 'node-remote-dm';
    const sid = 'sess-dm';
    final sessionKey = PdaSessionMirrorStore.mirrorKey(nodeId, sid);

    ({
      PdaSessionMirrorStore store,
      PdaRemoteDetailManager manager,
      void Function(bool) setConnected,
    })
    createHarness({
      required PdaEntryDetailFetcher fetcher,
      bool initiallyConnected = true,
    }) {
      var connected = initiallyConnected;
      late final PdaSessionMirrorStore store;
      late final PdaRemoteDetailManager manager;
      store = PdaSessionMirrorStore(
        streamingCoalesceWindow: Duration.zero,
        onRunningDetailSignal: (k, sig) =>
            manager.onRunningDetailSignal(sessionKey: k, signal: sig),
        onRemoteSnapshotSynced: (k, n, s, overlay) => manager.onSnapshotSynced(
          sessionKey: k,
          nodeId: n,
          sessionId: s,
          overlay: overlay,
        ),
        onApprovalReassemblerSeeded: (k, apprId, reasm) =>
            manager.seedApprovalReassembler(
              sessionKey: k,
              approvalId: apprId,
              reassembler: reasm,
            ),
        onApprovalResolved: (k, apprId) =>
            manager.clearApproval(sessionKey: k, approvalId: apprId),
      );
      manager = PdaRemoteDetailManager(
        isConnected: () => connected,
        getEntries: store.entriesByKey,
        getOverlay: store.catalogOverlayByKey,
        applyUpdate: store.applyRemoteDetailUpdate,
        onFetchEntryDetail: fetcher,
      );
      addTearDown(() {
        manager.clearAll();
        store.dispose();
      });
      return (
        store: store,
        manager: manager,
        setConnected: (v) => connected = v,
      );
    }

    test(
      'AC1: collapsed cards emit 0 detail requests across deltas/resync; re-expanding unchanged tag hits cache with 0 wire calls',
      () async {
        var fetchCount = 0;
        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            fetchCount++;
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'th-v2',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ThoughtDetailItem(
                  partIndex: 0,
                  partGeneration: 'g1',
                  replaced: false,
                  text: 'Full thought reasoning.',
                  slice: _fullSlice('Full thought reasoning.'),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireCatalogThoughtEntry(
                id: 'th-1',
                seq: 1,
                isStreaming: true,
                detailByteSize: 20,
                detailTag: 'th-v1',
              ),
            ],
          ),
        );
        // Running thought_patch updates detailTag while collapsed -> 0 fetches.
        h.store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'thought_patch',
                'entryId': 'th-1',
                'details': <Map<String, Object?>>[
                  <String, Object?>{'kind': 'thought', 'byteSize': 40, 'count': 1},
                ],
                'detailTag': 'th-v2',
              },
            ],
          ),
        );
        // Snapshot resync while collapsed -> still 0 fetches.
        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 3,
            entries: <Map<String, Object?>>[
              wireCatalogThoughtEntry(
                id: 'th-1',
                seq: 1,
                isStreaming: false,
                detailByteSize: 40,
                detailTag: 'th-v2',
              ),
            ],
          ),
        );
        expect(fetchCount, 0);

        // User expands -> exactly 1 fetch.
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'th-1',
        );
        await pumpEventQueue();
        expect(fetchCount, 1);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.text,
          'Full thought reasoning.',
        );

        // Collapse and re-expand with unchanged detailTag -> 0 additional wire calls.
        h.manager.collapseEntryDetail(sessionKey: sessionKey, entryId: 'th-1');
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'th-1',
        );
        expect(fetchCount, 1);
      },
    );

    test(
      'AC3: single-flight HubPageScheduler serializes concurrent expands; timeout surfaces no auto-retry until manual Retry',
      () async {
        final scheduler = HubPageScheduler(
          defaultDeadline: const Duration(seconds: 15),
        );
        addTearDown(scheduler.dispose);

        var inFlight = 0;
        var maxInFlight = 0;
        var reqCounter = 0;
        var failNextTimeout = true;
        final dispatched = <String>[];
        final firstGate = Completer<void>();

        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) {
            final entryId = (target as EntryDetailTarget).entryId;
            final reqId = 'req-${++reqCounter}';
            return scheduler.schedule<SessionEntryDetailResult>(
              requestId: reqId,
              sessionId: sessionId,
              priority: HubPagePriority.activeEntryDetail,
              onDispatch: (_) {
                dispatched.add(entryId);
                inFlight++;
                if (inFlight > maxInFlight) maxInFlight = inFlight;

                if (entryId == 'th-timeout' && failNextTimeout) {
                  failNextTimeout = false;
                  inFlight--;
                  scheduler.failByRequestId(
                    reqId,
                    HubPageTimeoutException(
                      requestId: reqId,
                      sessionId: sessionId,
                      deadline: const Duration(seconds: 15),
                      message: 'Timed out after 15s',
                    ),
                  );
                  return;
                }

                if (entryId == 'th-a') {
                  unawaited(
                    firstGate.future.then((_) {
                      inFlight--;
                      scheduler.completeByRequestId(
                        reqId,
                        SessionEntryDetailResult(
                          sessionId: sessionId,
                          target: target,
                          detailTag: 'tag-a',
                          notModified: false,
                          resetToStart: false,
                          items: <DetailPageItem>[
                            ThoughtDetailItem(
                              partIndex: 0,
                              partGeneration: 'g1',
                              replaced: false,
                              text: 'Detail A',
                              slice: _fullSlice('Detail A'),
                            ),
                          ],
                          hasMore: false,
                          nextCursor: null,
                        ),
                      );
                    }),
                  );
                  return;
                }

                inFlight--;
                scheduler.completeByRequestId(
                  reqId,
                  SessionEntryDetailResult(
                    sessionId: sessionId,
                    target: target,
                    detailTag: 'tag-$entryId',
                    notModified: false,
                    resetToStart: false,
                    items: <DetailPageItem>[
                      ThoughtDetailItem(
                        partIndex: 0,
                        partGeneration: 'g1',
                        replaced: false,
                        text: 'Detail $entryId',
                        slice: _fullSlice('Detail $entryId'),
                      ),
                    ],
                    hasMore: false,
                    nextCursor: null,
                  ),
                );
              },
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireCatalogThoughtEntry(id: 'th-a', seq: 1, detailTag: 'tag-a'),
              wireCatalogThoughtEntry(id: 'th-b', seq: 2, detailTag: 'tag-b'),
              wireCatalogThoughtEntry(
                id: 'th-timeout',
                seq: 3,
                detailTag: 'tag-th-timeout',
              ),
            ],
          ),
        );

        // Concurrent expands serialize strictly 1 in-flight at a time.
        unawaited(
          h.manager.requestEntryDetail(
            sessionKey: sessionKey,
            nodeId: nodeId,
            sessionId: sid,
            entryId: 'th-a',
          ),
        );
        unawaited(
          h.manager.requestEntryDetail(
            sessionKey: sessionKey,
            nodeId: nodeId,
            sessionId: sid,
            entryId: 'th-b',
          ),
        );
        await pumpEventQueue();
        expect(dispatched, <String>['th-a']);
        expect(maxInFlight, 1);

        firstGate.complete();
        await pumpEventQueue();
        expect(dispatched, <String>['th-a', 'th-b']);
        expect(maxInFlight, 1);
        expect(h.store.mirrorFor(nodeId, sid)!.entries[0].text, 'Detail A');
        expect(h.store.mirrorFor(nodeId, sid)!.entries[1].text, 'Detail th-b');

        // Timeout surfaces detailTimedOut=true with 0 automatic retries.
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'th-timeout',
        );
        await pumpEventQueue();
        final timedOutMeta = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('th-timeout')!;
        expect(timedOutMeta.detailTimedOut, isTrue);
        expect(timedOutMeta.detailError, contains('15s'));
        expect(dispatched.where((id) => id == 'th-timeout').length, 1);

        // Manual retry succeeds cleanly.
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'th-timeout',
          forceRetry: true,
        );
        await pumpEventQueue();
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries[2].text,
          'Detail th-timeout',
        );
        expect(
          h.store
              .catalogOverlayFor(nodeId, sid)!
              .entryMeta('th-timeout')!
              .detailTimedOut,
          isFalse,
        );
      },
    );

    test(
      'Pitfall 1: multi-part running local_shell earlier-part (stdout) growth does not drop bytes behind stderr',
      () async {
        final requestedCursors = <DetailPageCursor?>[];
        var version = 1;

        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            requestedCursors.add(cursor);
            final stdoutText = version == 1
                ? 'line1\n'
                : 'line1\nline2-earlier-part-grew\n';
            const stderrText = 'warn1\n';
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'sh-v$version',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ShellStdoutDetailItem(
                  partIndex: 0,
                  partGeneration: 'stdout-g1',
                  replaced: false,
                  data: stdoutText,
                  slice: _fullSlice(stdoutText),
                ),
                ShellStderrDetailItem(
                  partIndex: 1,
                  partGeneration: 'stderr-g1',
                  replaced: false,
                  data: stderrText,
                  slice: _fullSlice(stderrText),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireCatalogLocalShellEntry(
                id: 'sh-1',
                seq: 1,
                command: 'build.sh',
                exitCode: null,
                isRunning: true,
                details: const <Map<String, Object?>>[
                  <String, Object?>{'kind': 'shell_stdout', 'byteSize': 6, 'count': 1},
                  <String, Object?>{'kind': 'shell_stderr', 'byteSize': 6, 'count': 1},
                ],
                detailTag: 'sh-v1',
              ),
            ],
          ),
        );

        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'sh-1',
        );
        await pumpEventQueue();
        expect(h.store.mirrorFor(nodeId, sid)!.entries.single.stdout, 'line1\n');
        expect(h.store.mirrorFor(nodeId, sid)!.entries.single.stderr, 'warn1\n');

        // Running shell grows earlier part (stdout partIndex=0) while stderr is partIndex=1.
        version = 2;
        h.store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'local_shell_patch',
                'entryId': 'sh-1',
                'details': <Map<String, Object?>>[
                  <String, Object?>{'kind': 'shell_stdout', 'byteSize': 30, 'count': 1},
                  <String, Object?>{'kind': 'shell_stderr', 'byteSize': 6, 'count': 1},
                ],
                'detailTag': 'sh-v2',
              },
            ],
          ),
        );
        await pumpEventQueue();

        // Multi-part refresh must pull from start (cursor == null), never resuming from stderr tail.
        expect(requestedCursors, <DetailPageCursor?>[null, null]);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.stdout,
          'line1\nline2-earlier-part-grew\n',
        );
        expect(h.store.mirrorFor(nodeId, sid)!.entries.single.stderr, 'warn1\n');
      },
    );

    test(
      'Pitfall 2a: single mid-pagination cross-page detailTag drift on multi-part entry performs bounded 1-shot catch-up reload and recovers losslessly',
      () async {
        var call = 0;
        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            call++;
            if (call == 1) {
              // Page 1 (v1): stdout part 0, more parts follow.
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'sh-drift-v1',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ShellStdoutDetailItem(
                    partIndex: 0,
                    partGeneration: 'stdout-g1',
                    replaced: false,
                    data: 'old-stdout\n',
                    slice: _fullSlice('old-stdout\n'),
                  ),
                ],
                hasMore: true,
                nextCursor: const DetailPageCursor(
                  partIndex: 1,
                  partGeneration: 'stderr-g1',
                  byteOffset: 0,
                ),
              );
            }
            if (call == 2) {
              // Page 2 arrives with drifted tag v2 (stdout grew on host mid-pagination!).
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'sh-drift-v2',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ShellStderrDetailItem(
                    partIndex: 1,
                    partGeneration: 'stderr-g1',
                    replaced: false,
                    data: 'stderr-ok\n',
                    slice: _fullSlice('stderr-ok\n'),
                  ),
                ],
                hasMore: false,
                nextCursor: null,
              );
            }
            // Bounded 1-shot catch-up reload from start fetches consistent v2 snapshot!
            expect(cursor, isNull);
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'sh-drift-v2',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ShellStdoutDetailItem(
                  partIndex: 0,
                  partGeneration: 'stdout-g1',
                  replaced: false,
                  data: 'old-stdout\nnew-stdout-bytes\n',
                  slice: _fullSlice('old-stdout\nnew-stdout-bytes\n'),
                ),
                ShellStderrDetailItem(
                  partIndex: 1,
                  partGeneration: 'stderr-g1',
                  replaced: false,
                  data: 'stderr-ok\n',
                  slice: _fullSlice('stderr-ok\n'),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireCatalogLocalShellEntry(
                id: 'sh-drift-1',
                seq: 1,
                command: 'make',
                exitCode: null,
                isRunning: true,
                detailTag: 'sh-drift-v1',
              ),
            ],
          ),
        );

        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'sh-drift-1',
        );
        await pumpEventQueue();

        expect(call, 3);
        final entry = h.store.mirrorFor(nodeId, sid)!.entries.single;
        expect(entry.stdout, 'old-stdout\nnew-stdout-bytes\n');
        expect(entry.stderr, 'stderr-ok\n');
        expect(
          h.store
              .catalogOverlayFor(nodeId, sid)!
              .entryMeta('sh-drift-1')!
              .isDetailIncomplete,
          isFalse,
        );
      },
    );

    test(
      'Pitfall 2b: sustained mid-pagination cross-page detailTag drift terminates boundedly (no infinite loop), marks isDetailIncomplete=true, and supports manual Retry',
      () async {
        var call = 0;
        var stabilize = false;
        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            call++;
            if (stabilize) {
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'sh-stable',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ShellStdoutDetailItem(
                    partIndex: 0,
                    partGeneration: 'stdout-g1',
                    replaced: false,
                    data: 'final-stdout\n',
                    slice: _fullSlice('final-stdout\n'),
                  ),
                  ShellStderrDetailItem(
                    partIndex: 1,
                    partGeneration: 'stderr-g1',
                    replaced: false,
                    data: 'final-stderr\n',
                    slice: _fullSlice('final-stderr\n'),
                  ),
                ],
                hasMore: false,
                nextCursor: null,
              );
            }
            if (cursor == null) {
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'drift-a-$call',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ShellStdoutDetailItem(
                    partIndex: 0,
                    partGeneration: 'stdout-g1',
                    replaced: false,
                    data: 'stdout-v$call\n',
                    slice: _fullSlice('stdout-v$call\n'),
                  ),
                ],
                hasMore: true,
                nextCursor: const DetailPageCursor(
                  partIndex: 1,
                  partGeneration: 'stderr-g1',
                  byteOffset: 0,
                ),
              );
            }
            // Every page 2 drifts to a brand new tag.
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'drift-b-$call',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ShellStderrDetailItem(
                  partIndex: 1,
                  partGeneration: 'stderr-g1',
                  replaced: false,
                  data: 'stderr-v$call\n',
                  slice: _fullSlice('stderr-v$call\n'),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireCatalogLocalShellEntry(
                id: 'sh-drift-loop',
                seq: 1,
                command: 'noisy.sh',
                exitCode: null,
                isRunning: true,
                detailTag: 'drift-init',
              ),
            ],
          ),
        );

        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'sh-drift-loop',
        );
        await pumpEventQueue();

        // 2 pages initial + 2 pages bounded 1-shot catch-up = 4 calls total (NEVER infinite loop).
        expect(call, 4);
        final meta = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('sh-drift-loop')!;
        expect(meta.isDetailIncomplete, isTrue);
        expect(meta.isDetailLoading, isFalse);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.stdout,
          isNotEmpty,
        );

        // Manual Retry after output stabilizes recovers completely.
        stabilize = true;
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'sh-drift-loop',
          forceRetry: true,
        );
        await pumpEventQueue();
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.stdout,
          'final-stdout\n',
        );
        expect(
          h.store
              .catalogOverlayFor(nodeId, sid)!
              .entryMeta('sh-drift-loop')!
              .isDetailIncomplete,
          isFalse,
        );
      },
    );

    test(
      'Pitfall 3: mid-pagination monotonic totalBytes growth does NOT falsely mark isDetailIncomplete',
      () async {
        const chunk1 = 'part1-';
        const chunk2 = 'part2-grew-mid-flight!';
        final len1 = utf8.encode(chunk1).length;
        final len2 = utf8.encode(chunk2).length;
        final totalFinal = len1 + len2;
        var page = 0;

        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            page++;
            if (page == 1) {
              // Page 1 observed totalBytes = len1 + 5 while running.
              return SessionEntryDetailResult(
                sessionId: sessionId,
                target: target,
                detailTag: 'th-grow-v1',
                notModified: false,
                resetToStart: false,
                items: <DetailPageItem>[
                  ThoughtDetailItem(
                    partIndex: 0,
                    partGeneration: 'g1',
                    replaced: false,
                    text: chunk1,
                    slice: _slice(
                      chunk1,
                      offsetBytes: 0,
                      totalBytes: len1 + 5,
                      isComplete: false,
                    ),
                  ),
                ],
                hasMore: true,
                nextCursor: DetailPageCursor(
                  partIndex: 0,
                  partGeneration: 'g1',
                  byteOffset: len1,
                ),
              );
            }
            // Page 2 has monotonically larger totalBytes = totalFinal and completes cleanly.
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'th-grow-v2',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ThoughtDetailItem(
                  partIndex: 0,
                  partGeneration: 'g1',
                  replaced: false,
                  text: chunk2,
                  slice: _slice(
                    chunk2,
                    offsetBytes: len1,
                    totalBytes: totalFinal,
                    isComplete: true,
                  ),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireCatalogThoughtEntry(
                id: 'th-grow',
                seq: 1,
                isStreaming: true,
                detailTag: 'th-grow-v1',
              ),
            ],
          ),
        );

        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'th-grow',
        );
        await pumpEventQueue();

        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.text,
          '$chunk1$chunk2',
        );
        final metaBeforeCatalogCatchUp = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('th-grow')!;
        expect(metaBeforeCatalogCatchUp.isDetailIncomplete, isFalse);
        expect(metaBeforeCatalogCatchUp.detailTag, 'th-grow-v1');
        expect(metaBeforeCatalogCatchUp.isDetailLoaded, isFalse);

        // Once the matching catalog patch arrives with th-grow-v2, the entry
        // reconciles to loaded without being falsely flagged incomplete.
        h.store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'thought_patch',
                'entryId': 'th-grow',
                'details': <Map<String, Object?>>[
                  <String, Object?>{
                    'kind': 'thought',
                    'byteSize': 34,
                    'count': 1,
                  },
                ],
                'detailTag': 'th-grow-v2',
              },
            ],
          ),
        );
        await pumpEventQueue();
        final meta = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('th-grow')!;
        expect(meta.detailTag, 'th-grow-v2');
        expect(meta.isDetailLoaded, isTrue);
        expect(meta.isDetailIncomplete, isFalse);
      },
    );

    test(
      'Pitfall 4: snapshot resync and WS disconnect NEVER blank expanded cards, flag stale/retry, and emit 0 automatic requests on reconnect',
      () async {
        var fetchCount = 0;
        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            fetchCount++;
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: fetchCount == 1 ? 'tool-v1' : 'tool-v2',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ToolOutputDetailItem(
                  partIndex: 0,
                  partGeneration: 'g1',
                  replaced: false,
                  origin: ToolOutputOrigin.rawOutput,
                  encoding: DetailTextEncoding.text,
                  data: fetchCount == 1 ? 'rendered-v1-output' : 'rendered-v2-output',
                  slice: _fullSlice(
                    fetchCount == 1 ? 'rendered-v1-output' : 'rendered-v2-output',
                  ),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-sticky',
                seq: 1,
                title: 'Inspect logs',
                status: 'completed',
                detailTag: 'tool-v1',
              ),
            ],
          ),
        );

        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'tc-sticky',
        );
        await pumpEventQueue();
        expect(fetchCount, 1);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.output,
          'rendered-v1-output',
        );

        // 1. WebSocket disconnects -> expanded card retains rendered output, flags isDetailStale=true.
        h.setConnected(false);
        h.manager.stopAllOnDisconnect();
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.output,
          'rendered-v1-output',
        );
        expect(
          h.store
              .catalogOverlayFor(nodeId, sid)!
              .entryMeta('tc-sticky')!
              .isDetailStale,
          isTrue,
        );

        // 2. Reconnect + authoritative snapshot resync with changed detailTag ->
        //    ZERO automatic detail requests; retained output stays visible & stale!
        h.setConnected(true);
        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-sticky',
                seq: 1,
                title: 'Inspect logs',
                status: 'completed',
                detailTag: 'tool-v2',
              ),
            ],
          ),
        );
        await pumpEventQueue();
        expect(fetchCount, 1);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.output,
          'rendered-v1-output',
        );
        final staleMeta = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('tc-sticky')!;
        expect(staleMeta.isDetailStale, isTrue);
        expect(staleMeta.isDetailIncomplete, isTrue);

        // 3. Explicit user Retry reloads v2 cleanly.
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'tc-sticky',
          forceRetry: true,
        );
        await pumpEventQueue();
        expect(fetchCount, 2);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.output,
          'rendered-v2-output',
        );
        expect(
          h.store
              .catalogOverlayFor(nodeId, sid)!
              .entryMeta('tc-sticky')!
              .isDetailStale,
          isFalse,
        );
      },
    );

    test(
      'oversized approval.requested seeds page-1 inlineDetail and paginates page-2 via loadMoreApprovalDetail',
      () async {
        final h = createHarness(
          fetcher: ({
            required nodeId,
            required sessionId,
            required target,
            kinds,
            cursor,
            ifNoneMatchTag,
            cancelToken,
          }) async {
            expect(target, isA<ApprovalDetailTarget>());
            expect((target as ApprovalDetailTarget).approvalId, 'appr-big');
            return SessionEntryDetailResult(
              sessionId: sessionId,
              target: target,
              detailTag: 'appr-big-v1',
              notModified: false,
              resetToStart: false,
              items: <DetailPageItem>[
                ToolInputDetailItem(
                  partIndex: 0,
                  partGeneration: 'g1',
                  replaced: false,
                  encoding: DetailTextEncoding.text,
                  data: 'PAGE2_BODY',
                  slice: _slice(
                    'PAGE2_BODY',
                    offsetBytes: 10,
                    totalBytes: 20,
                    isComplete: true,
                  ),
                ),
              ],
              hasMore: false,
              nextCursor: null,
            );
          },
        );

        h.store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            extraPayload: const <String, Object?>{
              'pendingApprovalIds': <String>['appr-big'],
            },
          ),
        );
        h.store.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: nodeId,
            payload: <String, Object?>{
              'approvalId': 'appr-big',
              'nodeId': nodeId,
              'sessionId': sid,
              'kind': 'permission',
              'receivedAt': '2026-12-30T00:00:00Z',
              'permission': <String, Object?>{
                'toolName': 'apply_patch',
                'title': 'Edit large module',
                'commandPreview': 'patch lib/main.dart',
                'changedFiles': <Object?>[
                  <String, Object?>{
                    'path': 'lib/main.dart',
                    'addedLines': 120,
                    'removedLines': 4,
                    'isDeleted': false,
                  },
                ],
                'details': <Object?>[
                  <String, Object?>{
                    'kind': 'tool_input',
                    'byteSize': 20,
                    'count': 1,
                  },
                ],
                'inlineDetail': <Object?>[
                  ToolInputDetailItem(
                    partIndex: 0,
                    partGeneration: 'g1',
                    replaced: false,
                    encoding: DetailTextEncoding.text,
                    data: 'PAGE1_BODY',
                    slice: _slice(
                      'PAGE1_BODY',
                      offsetBytes: 0,
                      totalBytes: 20,
                      isComplete: false,
                    ),
                  ).toJson(),
                ],
                'hasMoreDetail': true,
                'nextDetailCursor': const DetailPageCursor(
                  partIndex: 0,
                  partGeneration: 'g1',
                  byteOffset: 10,
                ).toJson(),
                'totalDetailBytes': 20,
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

        final before = h.store
            .catalogOverlayFor(nodeId, sid)!
            .approvalDetail('appr-big')!;
        expect(before.loadedText, 'PAGE1_BODY');
        expect(before.hasMoreDetail, isTrue);

        await h.manager.loadMoreApprovalDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          approvalId: 'appr-big',
        );

        final after = h.store
            .catalogOverlayFor(nodeId, sid)!
            .approvalDetail('appr-big')!;
        expect(after.loadedText, 'PAGE1_BODYPAGE2_BODY');
        expect(after.hasMoreDetail, isFalse);
      },
    );
  });

  group('Mobile-as-host PdaRelayHostCatalogBridge (256 KiB + 64 MiB stream)', () {
    test(
      'projects oversized local snapshot strictly <= 256 KiB, serves entry detail, and streams entry_asset in chunks',
      () async {
        final tmp = Directory.systemTemp.createTempSync('host_catalog_bridge_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final harness = FakeLocalEngineHarness(supportDir: tmp);
        await harness.service.init();
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final pngBytes = List<int>.generate(2048, (i) => i % 251);
        final pngB64 = base64Encode(pngBytes);
        final giantOutput = 'X' * (300 * 1024);

        final rawEntries = <Map<String, Object?>>[
          <String, Object?>{
            'id': 'tc-huge',
            'type': 'tool_call',
            'toolCallId': 'tc-huge',
            'title': 'Huge tool output with image',
            'kind': 'execute',
            'status': 'completed',
            'rawOutput': <String, Object?>{'stdout': giantOutput},
            'content': <Object?>[
              <String, Object?>{
                'type': 'content',
                'content': <String, Object?>{
                  'type': 'image',
                  'mimeType': 'image/png',
                  'data': pngB64,
                },
              },
            ],
            'timestamp': '2026-12-30T00:00:00Z',
          },
        ];

        // Persist into LocalSessionStore via synthetic snapshot.
        harness.emit(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 'sess-host-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-host-1',
                'nodeId': 'android-local',
                'title': 'Phone Host Session',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': rawEntries,
            },
          ).toJson(),
        );
        await pumpEventQueue();
        await harness.service.sessionStore.flush();

        final sent = <HubEnvelope>[];
        final bridge = PdaRelayHostCatalogBridge(
          getLocalAcpd: () => harness.service,
          getLocalIdentity: () => LocalNodeIdentity(
            localEngineNodeId: 'android-local',
            pairedDeviceId: 'dev-phone-host',
          ),
          isConnected: () => true,
          sendEnvelope: sent.add,
        );
        addTearDown(bridge.dispose);

        // 1. Snapshot projection stays strictly <= 256 KiB and omits rawOutput/base64.
        bridge.emitSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 'sess-host-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-host-1',
                'nodeId': 'android-local',
                'title': 'Phone Host Session',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': rawEntries,
            },
          ),
        );
        expect(sent, hasLength(1));
        final snapBytes = utf8.encode(jsonEncode(sent.single.toJson())).length;
        expect(snapBytes, lessThanOrEqualTo(kMaxWirePageBytes));
        final parsedSnap = CatalogSessionSnapshot.fromJson(sent.single.payload);
        expect(parsedSnap.entries.single, isA<ToolCallCatalogEntry>());

        // 2. On-demand detail pagination returns <= 256 KiB pages and extracts image assetId.
        sent.clear();
        bridge.handleEntryDetailGet(
          HubEnvelope(
            type: HubMessageType.sessionEntryDetailGet,
            id: 'req-detail-1',
            nodeId: 'dev-phone-host',
            payload: const SessionEntryDetailGetRequest(
              nodeId: 'dev-phone-host',
              sessionId: 'sess-host-1',
              target: EntryDetailTarget(entryId: 'tc-huge'),
              cursor: null,
            ).toJson(),
          ),
        );
        expect(sent, hasLength(1));
        expect(
          utf8.encode(jsonEncode(sent.single.toJson())).length,
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        var detailPage = SessionEntryDetailResult.fromJson(sent.single.payload);
        final allItems = <DetailPageItem>[...detailPage.items];
        while (detailPage.hasMore && detailPage.nextCursor != null) {
          sent.clear();
          bridge.handleEntryDetailGet(
            HubEnvelope(
              type: HubMessageType.sessionEntryDetailGet,
              id: 'req-detail-next',
              nodeId: 'dev-phone-host',
              payload: SessionEntryDetailGetRequest(
                nodeId: 'dev-phone-host',
                sessionId: 'sess-host-1',
                target: const EntryDetailTarget(entryId: 'tc-huge'),
                cursor: detailPage.nextCursor,
              ).toJson(),
            ),
          );
          expect(
            utf8.encode(jsonEncode(sent.single.toJson())).length,
            lessThanOrEqualTo(kMaxWirePageBytes),
          );
          detailPage = SessionEntryDetailResult.fromJson(sent.single.payload);
          allItems.addAll(detailPage.items);
        }

        final imageItem = allItems.whereType<ImageDetailItem>().single;
        expect(imageItem.mimeType, 'image/png');
        expect(imageItem.byteSize, pngBytes.length);

        // 3. Streaming entry_asset pull decodes base64 cleanly with ETag + 304 support.
        final uploaded = <int>[];
        String? uploadedContentType;
        String? uploadedEtag;
        await bridge.handleEntryAssetStreamPull(
          source: EntryAssetFileStreamSource(source: imageItem.source),
          streamId: 'str-1',
          ifNoneMatch: null,
          uploader: ({
            required nodeId,
            required streamId,
            required body,
            required contentType,
            contentLength,
            etag,
          }) async {
            uploadedContentType = contentType;
            uploadedEtag = etag;
            await for (final chunk in body) {
              uploaded.addAll(chunk);
            }
          },
          reportError: (code, msg, status, {etag}) =>
              fail('Unexpected stream error: $code $msg ($status)'),
        );
        expect(uploadedContentType, 'image/png');
        expect(uploaded, pngBytes);
        expect(uploadedEtag, isNotNull);

        int? notModifiedStatus;
        await bridge.handleEntryAssetStreamPull(
          source: EntryAssetFileStreamSource(source: imageItem.source),
          streamId: 'str-2',
          ifNoneMatch: uploadedEtag,
          uploader: ({
            required nodeId,
            required streamId,
            required body,
            required contentType,
            contentLength,
            etag,
          }) async => fail('Expected 304 Not Modified without upload'),
          reportError: (code, msg, status, {etag}) {
            notModifiedStatus = status;
          },
        );
        expect(notModifiedStatus, HttpStatus.notModified);
      },
    );

    test(
      'R5: rejected malformed/forbidden remote delta does not advance lastSeq so subsequent valid delta at same seq applies',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        expect(
          store.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: 'node-remote-r5',
              sessionId: 'sess-r5',
              seq: 1,
              entries: <Map<String, Object?>>[
                wireToolCallEntry(
                  id: 'tc-1',
                  title: 'Run check',
                  seq: 1,
                  status: 'running',
                  detailTag: 'tag-1',
                ),
              ],
            ),
          ),
          isTrue,
        );
        expect(store.mirrorFor('node-remote-r5', 'sess-r5')!.lastSeq, 1);

        // Malformed delta at seq=2 carrying forbidden `rawOutput` must be
        // rejected BEFORE advancing `lastSeq`.
        expect(
          store.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: 'node-remote-r5',
              sessionId: 'sess-r5',
              seq: 2,
              ops: const <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-1',
                  'toolCallId': 'tc-1',
                  'status': 'completed',
                  'detailTag': 'tag-bad',
                  'rawOutput': <String, Object?>{'stdout': 'forbidden'},
                },
              ],
            ),
          ),
          isFalse,
        );
        expect(store.mirrorFor('node-remote-r5', 'sess-r5')!.lastSeq, 1);
        expect(
          store.mirrorFor('node-remote-r5', 'sess-r5')!.entries.single.status,
          'running',
        );

        // Subsequent valid delta at the SAME seq=2 must NOT be dropped as duplicate.
        expect(
          store.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: 'node-remote-r5',
              sessionId: 'sess-r5',
              seq: 2,
              ops: const <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'entryId': 'tc-1',
                  'toolCallId': 'tc-1',
                  'status': 'completed',
                  'detailTag': 'tag-2',
                },
              ],
            ),
          ),
          isTrue,
        );
        expect(store.mirrorFor('node-remote-r5', 'sess-r5')!.lastSeq, 2);
        expect(
          store.mirrorFor('node-remote-r5', 'sess-r5')!.entries.single.status,
          'completed',
        );
      },
    );

    test(
      'R2: handleSessionDiffsRead enforces <= 256 KiB outer-envelope byte cap across oversized multi-file diffs',
      () async {
        final tmp = Directory.systemTemp.createTempSync('host_diffs_cap_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final harness = FakeLocalEngineHarness(supportDir: tmp);
        await harness.service.init();
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        final bigFileBody = 'line-payload-内容-${'A' * 35000}';
        final diffs = <Map<String, Object?>>[
          for (var i = 0; i < 12; i++)
            <String, Object?>{
              'path': 'lib/file_$i.dart',
              'oldText': 'old-$i',
              'newText': bigFileBody,
            },
        ];

        harness.emit(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 'sess-diffs-cap',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-diffs-cap',
                'nodeId': 'android-local',
                'title': 'Huge Diffs Session',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'tc-diffs',
                  'type': 'tool_call',
                  'toolCallId': 'tc-diffs',
                  'title': 'Massive edit',
                  'kind': 'edit',
                  'status': 'completed',
                  'diffs': diffs,
                  'timestamp': '2026-12-30T00:00:00Z',
                },
              ],
            },
          ).toJson(),
        );
        await pumpEventQueue();
        await harness.service.sessionStore.flush();

        final sent = <HubEnvelope>[];
        final bridge = PdaRelayHostCatalogBridge(
          getLocalAcpd: () => harness.service,
          getLocalIdentity: () => LocalNodeIdentity(
            localEngineNodeId: 'android-local',
            pairedDeviceId: 'dev-phone-host',
          ),
          isConnected: () => true,
          sendEnvelope: sent.add,
        );
        addTearDown(bridge.dispose);

        bridge.handleSessionDiffsRead(
          HubEnvelope(
            type: HubMessageType.sessionDiffsRead,
            id: 'req-diffs-1',
            nodeId: 'dev-phone-host',
            payload: const SessionDiffsReadRequest(
              sessionId: 'sess-diffs-cap',
              includeContent: true,
              maxCharsPerDiff: 64000,
            ).toJson(),
          ),
        );
        expect(sent, hasLength(1));
        final byteLen = utf8.encode(jsonEncode(sent.single.toJson())).length;
        expect(byteLen, lessThanOrEqualTo(kMaxWirePageBytes));
        final parsed = SessionDiffsResult.fromJson(sent.single.payload);
        expect(parsed.diffs, hasLength(12));
        expect(parsed.diffs.every((d) => d.truncated), isTrue);
      },
    );

    test(
      'R4: emitSnapshot registers pendingApprovals so ApprovalDetailTarget pagination succeeds after resetConnection',
      () async {
        final tmp = Directory.systemTemp.createTempSync('host_appr_r4_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final harness = FakeLocalEngineHarness(supportDir: tmp);
        await harness.service.init();
        addTearDown(() async {
          harness.dispose();
          await harness.service.flushPersistedSessions();
        });

        harness.emit(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 'sess-appr-r4',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-appr-r4',
                'nodeId': 'android-local',
                'title': 'Approval Reseed Session',
                'agentId': 'agy',
                'status': 'needs_permission',
              },
              'entries': const <Object?>[],
            },
          ).toJson(),
        );
        await pumpEventQueue();
        await harness.service.sessionStore.flush();

        final sent = <HubEnvelope>[];
        final bridge = PdaRelayHostCatalogBridge(
          getLocalAcpd: () => harness.service,
          getLocalIdentity: () => LocalNodeIdentity(
            localEngineNodeId: 'android-local',
            pairedDeviceId: 'dev-phone-host',
          ),
          isConnected: () => true,
          sendEnvelope: sent.add,
        );
        addTearDown(bridge.dispose);

        // Simulate reconnect clearing active approvals, then snapshot arriving
        // with pendingApprovals still active.
        bridge.resetConnection();
        bridge.emitSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'android-local',
            payload: <String, Object?>{
              'sessionId': 'sess-appr-r4',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-appr-r4',
                'nodeId': 'android-local',
                'title': 'Approval Reseed Session',
                'agentId': 'agy',
                'status': 'needs_permission',
              },
              'entries': const <Object?>[],
              'pendingApprovals': <Map<String, Object?>>[
                <String, Object?>{
                  'approvalId': 'appr-reconnect-1',
                  'nodeId': 'android-local',
                  'sessionId': 'sess-appr-r4',
                  'kind': 'permission',
                  'receivedAt': '2026-12-30T00:00:00Z',
                  'permission': <String, Object?>{
                    'toolCallId': 'tc-perm',
                    'toolName': 'bash',
                    'title': 'Run large script',
                    'kind': 'execute',
                    'toolCall': <String, Object?>{
                      'rawInput': <String, Object?>{
                        'command': 'echo ${'Z' * 4096}',
                      },
                    },
                    'options': const <Map<String, Object?>>[
                      <String, Object?>{
                        'optionId': 'allow',
                        'name': 'Allow',
                        'kind': 'allow_once',
                      },
                    ],
                  },
                },
              ],
            },
          ),
        );

        sent.clear();
        bridge.handleEntryDetailGet(
          HubEnvelope(
            type: HubMessageType.sessionEntryDetailGet,
            id: 'req-appr-detail',
            nodeId: 'dev-phone-host',
            payload: const SessionEntryDetailGetRequest(
              nodeId: 'dev-phone-host',
              sessionId: 'sess-appr-r4',
              target: ApprovalDetailTarget(approvalId: 'appr-reconnect-1'),
              cursor: null,
            ).toJson(),
          ),
        );
        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.sessionEntryDetailResult);
        expect(
          utf8.encode(jsonEncode(sent.single.toJson())).length,
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        final detail = SessionEntryDetailResult.fromJson(sent.single.payload);
        expect(detail.items, isNotEmpty);
      },
    );
  });

  group('Review regression tests (tag ownership & overlay identity)', () {
    const nodeId = 'node-review-reg';
    const sid = 'sess-review-reg';
    final sessionKey = PdaSessionMirrorStore.mirrorKey(nodeId, sid);

    ({
      PdaSessionMirrorStore store,
      PdaRemoteDetailManager manager,
      HubWireSessionBridge bridge,
      Map<String, Map<String, Object?>> hostEntries,
      int Function() fetchCount,
      List<String?> requestedIfNoneMatchTags,
      void Function(Completer<void>? gate) setNextFetchGate,
    })
    createRealBridgeHarness() {
      final bridge = HubWireSessionBridge(throttleWindow: Duration.zero);
      final hostEntries = <String, Map<String, Object?>>{};
      var count = 0;
      final requestedTags = <String?>[];
      Completer<void>? pendingGate;

      late final PdaSessionMirrorStore store;
      late final PdaRemoteDetailManager manager;
      store = PdaSessionMirrorStore(
        streamingCoalesceWindow: Duration.zero,
        onRunningDetailSignal: (k, sig) =>
            manager.onRunningDetailSignal(sessionKey: k, signal: sig),
        onRemoteSnapshotSynced: (k, n, s, overlay) => manager.onSnapshotSynced(
          sessionKey: k,
          nodeId: n,
          sessionId: s,
          overlay: overlay,
        ),
      );
      manager = PdaRemoteDetailManager(
        isConnected: () => true,
        getEntries: store.entriesByKey,
        getOverlay: store.catalogOverlayByKey,
        applyUpdate: store.applyRemoteDetailUpdate,
        onFetchEntryDetail: ({
          required nodeId,
          required sessionId,
          required target,
          kinds,
          cursor,
          ifNoneMatchTag,
          cancelToken,
        }) async {
          count++;
          requestedTags.add(ifNoneMatchTag);
          final gate = pendingGate;
          pendingGate = null;
          if (gate != null) {
            await gate.future;
          }
          final req = SessionEntryDetailGetRequest(
            nodeId: nodeId,
            sessionId: sessionId,
            target: target,
            kinds: kinds,
            cursor: cursor,
            ifNoneMatchTag: ifNoneMatchTag,
          );
          final routed = bridge.handleEntryDetailGet(
            requestEnvelope: HubEnvelope(
              id: 'req-$count',
              type: HubMessageType.sessionEntryDetailGet,
              nodeId: nodeId,
              payload: req.toJson(),
            ),
            effectiveNodeId: nodeId,
            resolveSource: (r) {
              final t = r.target;
              if (t is! EntryDetailTarget) return null;
              final raw = hostEntries[t.entryId];
              if (raw == null) return null;
              return EntryDetailSource(entryId: t.entryId, rawEntry: raw);
            },
            sessionExists: (id) => id == sid,
          );
          return SessionEntryDetailResult.fromJson(
            routed.pageFrames.single.payload,
          );
        },
      );

      addTearDown(() {
        manager.clearAll();
        store.dispose();
      });

      return (
        store: store,
        manager: manager,
        bridge: bridge,
        hostEntries: hostEntries,
        fetchCount: () => count,
        requestedIfNoneMatchTags: requestedTags,
        setNextFetchGate: (gate) => pendingGate = gate,
      );
    }

    Future<void> runMidRefreshInterruptRegression({
      required bool useLeaveSession,
    }) async {
      final h = createRealBridgeHarness();
      h.hostEntries['sh-1'] = <String, Object?>{
        'id': 'sh-1',
        'type': 'local_shell',
        'command': 'echo progress',
        'stdout': 'one',
        'stderr': '',
        'isRunning': true,
        'timestamp': '2026-12-30T00:00:00Z',
      };

      final snapFrames = h.bridge.translateSnapshot(
        rawSnapshot: <String, Object?>{
          'sessionId': sid,
          'seq': 1,
          'header': <String, Object?>{
            'id': sid,
            'nodeId': nodeId,
            'status': 'running',
          },
          'entries': <Map<String, Object?>>[h.hostEntries['sh-1']!],
        },
        effectiveNodeId: nodeId,
      );
      h.store.handleSessionSnapshot(snapFrames.pageFrames.single);
      final initialCatalogTag = h.store
          .catalogOverlayFor(nodeId, sid)!
          .entryMeta('sh-1')!
          .detailTag!;

      // Step 1: Expand running local_shell -> loads "one".
      await h.manager.requestEntryDetail(
        sessionKey: sessionKey,
        nodeId: nodeId,
        sessionId: sid,
        entryId: 'sh-1',
      );
      await pumpEventQueue();
      expect(h.fetchCount(), 1);
      expect(h.store.mirrorFor(nodeId, sid)!.entries.single.stdout, 'one');
      expect(
        h.store.catalogOverlayFor(nodeId, sid)!.entryMeta('sh-1')!.isDetailLoaded,
        isTrue,
      );

      // Step 2: Host completes entry with "one two DONE" and emits final
      // entry_update; hold the triggered refresh RPC in flight.
      final refreshGate = Completer<void>();
      h.setNextFetchGate(refreshGate);

      h.hostEntries['sh-1'] = <String, Object?>{
        'id': 'sh-1',
        'type': 'local_shell',
        'command': 'echo progress',
        'stdout': 'one two DONE',
        'stderr': '',
        'isRunning': false,
        'exitCode': 0,
        'timestamp': '2026-12-30T00:00:00Z',
      };
      final deltaFrames = h.bridge.translateDelta(
        sessionId: sid,
        engineSeq: 2,
        effectiveNodeId: nodeId,
        rawOps: <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_update',
            'entryId': 'sh-1',
            'entry': h.hostEntries['sh-1']!,
          },
        ],
        lookupEntry: (id) =>
            h.hostEntries[id] == null ? null : (entry: h.hostEntries[id]!, seq: 0),
      );
      for (final frame in deltaFrames.deltaFrames) {
        h.store.handleSessionDelta(frame);
      }
      await pumpEventQueue();
      expect(h.fetchCount(), 2);

      final finalCatalogTag = h.store
          .catalogOverlayFor(nodeId, sid)!
          .entryMeta('sh-1')!
          .detailTag!;
      expect(finalCatalogTag, isNot(initialCatalogTag));

      // Step 3: Collapse or leave session while refresh RPC #2 is in flight.
      if (useLeaveSession) {
        h.manager.leaveSession(sessionKey);
      } else {
        h.manager.collapseEntryDetail(sessionKey: sessionKey, entryId: 'sh-1');
      }

      final metaAfterInterrupt = h.store
          .catalogOverlayFor(nodeId, sid)!
          .entryMeta('sh-1')!;
      expect(metaAfterInterrupt.detailTag, finalCatalogTag);
      expect(metaAfterInterrupt.isDetailLoaded, isFalse);
      expect(metaAfterInterrupt.isDetailStale, isTrue);
      expect(metaAfterInterrupt.isDetailLoading, isFalse);
      expect(h.store.mirrorFor(nodeId, sid)!.entries.single.stdout, 'one');

      // Release stale in-flight future (epoch-guarded, must be ignored).
      refreshGate.complete();
      await pumpEventQueue();

      // Step 4: Re-expand -> must fetch final host content "one two DONE".
      await h.manager.requestEntryDetail(
        sessionKey: sessionKey,
        nodeId: nodeId,
        sessionId: sid,
        entryId: 'sh-1',
      );
      await pumpEventQueue();

      expect(h.fetchCount(), 3);
      expect(
        h.store.mirrorFor(nodeId, sid)!.entries.single.stdout,
        'one two DONE',
      );
      final finalMeta = h.store
          .catalogOverlayFor(nodeId, sid)!
          .entryMeta('sh-1')!;
      expect(finalMeta.detailTag, finalCatalogTag);
      expect(finalMeta.isDetailLoaded, isTrue);
      expect(finalMeta.isDetailStale, isFalse);
      expect(finalMeta.isDetailIncomplete, isFalse);
    }

    test(
      'collapse during in-flight refresh keeps newer catalog tag and re-fetches final content on re-expand',
      () => runMidRefreshInterruptRegression(useLeaveSession: false),
    );

    test(
      'leaveSession during in-flight refresh keeps newer catalog tag and re-fetches final content on re-expand',
      () => runMidRefreshInterruptRegression(useLeaveSession: true),
    );

    test(
      'detail response ahead of catalog delta does not overwrite catalog tag or loop',
      () async {
        final h = createRealBridgeHarness();
        h.hostEntries['sh-ahead'] = <String, Object?>{
          'id': 'sh-ahead',
          'type': 'local_shell',
          'command': 'build',
          'stdout': 'one',
          'stderr': 'warn',
          'isRunning': true,
          'timestamp': '2026-12-30T00:00:00Z',
        };

        final snapFrames = h.bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'sessionId': sid,
            'seq': 1,
            'header': <String, Object?>{
              'id': sid,
              'nodeId': nodeId,
              'status': 'running',
            },
            'entries': <Map<String, Object?>>[h.hostEntries['sh-ahead']!],
          },
          effectiveNodeId: nodeId,
        );
        h.store.handleSessionSnapshot(snapFrames.pageFrames.single);
        final snapshotTag = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('sh-ahead')!
            .detailTag!;

        // Host advances before catalog delta reaches mobile.
        h.hostEntries['sh-ahead'] = <String, Object?>{
          'id': 'sh-ahead',
          'type': 'local_shell',
          'command': 'build',
          'stdout': 'one two DONE',
          'stderr': 'warn',
          'isRunning': false,
          'exitCode': 0,
          'timestamp': '2026-12-30T00:00:00Z',
        };

        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'sh-ahead',
        );
        await pumpEventQueue();

        expect(h.fetchCount(), 1);
        expect(
          h.store.mirrorFor(nodeId, sid)!.entries.single.stdout,
          'one two DONE',
        );
        final metaAhead = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('sh-ahead')!;
        expect(metaAhead.detailTag, snapshotTag);
        expect(metaAhead.isDetailLoaded, isFalse);

        // Collapse and re-expand before catalog delta arrives: at most 1
        // conditional ifNoneMatchTag request, zero spin loop.
        h.manager.collapseEntryDetail(
          sessionKey: sessionKey,
          entryId: 'sh-ahead',
        );
        await h.manager.requestEntryDetail(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sid,
          entryId: 'sh-ahead',
        );
        await pumpEventQueue();

        expect(h.fetchCount(), 2);
        expect(h.requestedIfNoneMatchTags.last, isNotNull);
        expect(h.requestedIfNoneMatchTags.last, isNot(snapshotTag));

        // Once the matching catalog delta arrives while expanded, metadata
        // reconciles to loaded/non-stale with 0 extra wire calls.
        final deltaFrames = h.bridge.translateDelta(
          sessionId: sid,
          engineSeq: 2,
          effectiveNodeId: nodeId,
          rawOps: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_update',
              'entryId': 'sh-ahead',
              'entry': h.hostEntries['sh-ahead']!,
            },
          ],
          lookupEntry: (id) => h.hostEntries[id] == null
              ? null
              : (entry: h.hostEntries[id]!, seq: 0),
        );
        for (final frame in deltaFrames.deltaFrames) {
          h.store.handleSessionDelta(frame);
        }
        await pumpEventQueue();

        expect(h.fetchCount(), 2);
        final metaSynced = h.store
            .catalogOverlayFor(nodeId, sid)!
            .entryMeta('sh-ahead')!;
        expect(metaSynced.detailTag, isNot(snapshotTag));
        expect(metaSynced.isDetailLoaded, isTrue);
        expect(metaSynced.isDetailStale, isFalse);
      },
    );

    test(
      'pure text_append preserves remote catalog overlay identity; metadata change replaces overlay',
      () {
        final store = PdaSessionMirrorStore(
          streamingCoalesceWindow: Duration.zero,
        );
        addTearDown(store.dispose);

        store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 1,
            entries: <Map<String, Object?>>[
              <String, Object?>{
                'id': 'a-stream',
                'seq': 0,
                'type': 'assistant_message',
                'text': 'Hello',
                'textSlice': <String, Object?>{
                  'offsetBytes': 0,
                  'lengthBytes': 5,
                  'totalBytes': 5,
                  'isComplete': true,
                },
                'isStreaming': true,
                'timestamp': '2026-12-30T00:00:00Z',
              },
              wireCatalogLocalShellEntry(
                id: 'sh-meta',
                seq: 1,
                command: 'ls',
                exitCode: null,
                isRunning: true,
                detailTag: 'sh-v1',
              ),
            ],
          ),
        );

        final overlayBefore = store.catalogOverlayFor(nodeId, sid);
        expect(overlayBefore, isNotNull);

        // Pure text_append must keep exact overlay object identity so timeline
        // prefix caching stays valid during remote streaming.
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-stream',
                'field': 'text',
                'delta': ' world',
              },
            ],
          ),
        );
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 3,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-stream',
                'field': 'text',
                'delta': '!',
              },
            ],
          ),
        );

        expect(store.mirrorFor(nodeId, sid)!.entries.first.text, 'Hello world!');
        expect(
          identical(store.catalogOverlayFor(nodeId, sid), overlayBefore),
          isTrue,
        );

        // Metadata-changing delta replaces overlay with updated entryMetaById.
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 4,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'local_shell_patch',
                'entryId': 'sh-meta',
                'details': <Map<String, Object?>>[
                  <String, Object?>{
                    'kind': 'shell_stdout',
                    'byteSize': 42,
                    'count': 1,
                  },
                ],
                'detailTag': 'sh-v2',
              },
            ],
          ),
        );

        final overlayAfter = store.catalogOverlayFor(nodeId, sid);
        expect(identical(overlayAfter, overlayBefore), isFalse);
        expect(overlayAfter!.entryMeta('sh-meta')!.detailTag, 'sh-v2');
      },
    );
  });
}
