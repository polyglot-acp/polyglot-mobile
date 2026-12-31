import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_session_record.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/wire_fixtures.dart';

Widget _wrapNarrowCard(
  HubRemoteTranscriptEntry entry, {
  Brightness brightness = Brightness.dark,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: brightness,
        accentId: 'supernova',
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(size: kNarrowPhoneViewport),
        child: child!,
      ),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: TranscriptEntryCard(entry: entry),
        ),
      ),
    ),
  );
}

void main() {
  group('Compaction error propagation (data & mirror invariants)', () {
    test(
      'LocalSessionRecord preserves compaction error across JSON and cold-restore hydration',
      () {
        final rawFailed = wireCompactionEntry(
          id: 'cmp-fail-local',
          status: 'failed',
          text: '',
          error: 'Timed out waiting for summary response',
        );
        final rawActive = wireCompactionEntry(
          id: 'cmp-active-local',
          status: 'in_progress',
          text: '',
        );

        final record = LocalSessionRecord.fromJson(<String, Object?>{
          'schemaVersion': 2,
          'sessionId': 'sess-local-1',
          'agentId': 'demo-acp',
          'entries': <Map<String, Object?>>[rawFailed, rawActive],
        });
        expect(record, isNotNull);

        final persisted = LocalSessionRecord.fromJson(record!.toJson());
        expect(persisted, isNotNull);
        expect(
          persisted!.entries.first['error'],
          'Timed out waiting for summary response',
        );

        final hydrate = persisted.toHydratePayload();
        final hydratedEntries = (hydrate['entries']! as List)
            .cast<Map<String, Object?>>();
        expect(
          hydratedEntries[0]['error'],
          'Timed out waiting for summary response',
        );
        expect(hydratedEntries[1]['status'], 'failed');
        expect(
          hydratedEntries[1]['error'],
          'Compaction interrupted by app restart.',
        );
      },
    );

    test(
      'PdaSessionMirrorStore preserves compaction error across snapshot, delta, and pagination',
      () {
        final store = PdaSessionMirrorStore();
        addTearDown(store.dispose);

        const nodeId = 'node-1';
        const sid = 'sess-mirror-1';

        // 1. Snapshot preserves failed compaction error.
        store.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 2,
            entries: <Map<String, Object?>>[
              wireCompactionEntry(
                id: 'cmp-snap-fail',
                status: 'failed',
                text: '',
                error: 'Provider rate limited (429)',
              ),
            ],
          ),
        );
        var entries = store.mirrorFor(nodeId, sid)!.entries;
        expect(entries.single.status, 'failed');
        expect(entries.single.error, 'Provider rate limited (429)');

        // 2. Delta entry_append (in_progress) -> entry_update (failed with error).
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 3,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireCompactionEntry(
                  id: 'cmp-delta-1',
                  status: 'in_progress',
                  text: '',
                ),
              },
            ],
          ),
        );
        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sid,
            seq: 4,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_update',
                'entryId': 'cmp-delta-1',
                'entry': wireCompactionEntry(
                  id: 'cmp-delta-1',
                  status: 'failed',
                  text: '',
                  error: 'Context window exceeded during compaction',
                ),
              },
            ],
          ),
        );
        entries = store.mirrorFor(nodeId, sid)!.entries;
        final updated = entries.firstWhere((e) => e.id == 'cmp-delta-1');
        expect(updated.status, 'failed');
        expect(updated.error, 'Context window exceeded during compaction');

        // 3. Reverse-chronological page prepend preserves error.
        store.prependOlderPage(
          nodeId,
          sid,
          SessionEntriesPageResult(
            sessionId: sid,
            entries: <CatalogEntry>[
              CompactionCatalogEntry(
                id: 'cmp-older-fail',
                seq: 1,
                timestamp: '2026-12-28T09:00:00Z',
                status: 'failed',
                summary: '',
                error: 'Upstream socket closed mid-summary',
              ),
            ],
            totalEntryCount: 2,
            hasMoreBefore: false,
            nextBeforeCursor: null,
          ),
        );
        entries = store.mirrorFor(nodeId, sid)!.entries;
        final older = entries.firstWhere((e) => e.id == 'cmp-older-fail');
        expect(older.error, 'Upstream socket closed mid-summary');
      },
    );
  });

  group('Compaction card UI at 360x792dp narrow viewport', () {
    testWidgets(
      'failed compaction card renders concise entry.error visibly with zero overflow',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final entry = HubRemoteTranscriptEntry.fromJson(
          wireCompactionEntry(
            id: 'cmp-ui-fail',
            status: 'failed',
            text: '',
            error: 'Timed out: provider did not finish compaction summary',
          ),
        );

        await tester.pumpWidget(_wrapNarrowCard(entry));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Context compaction (failed)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('compaction-error-cmp-ui-fail')),
          findsOneWidget,
        );
        expect(
          find.text('Timed out: provider did not finish compaction summary'),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('compaction-error-toggle-cmp-ui-fail'),
          ),
          findsNothing,
        );

        final bannerRect = tester.getRect(
          find.byKey(const ValueKey<String>('compaction-banner-cmp-ui-fail')),
        );
        expect(bannerRect.left, greaterThanOrEqualTo(0));
        expect(bannerRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));

        // Verify light theme too.
        await tester.pumpWidget(
          _wrapNarrowCard(entry, brightness: Brightness.light),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'long failed compaction error collapses cleanly and expands on tap without 360dp overflow',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final longError =
            'Provider rejected compaction request with HTTP 502 Bad Gateway: '
            'upstream_gateway_timeout_while_streaming_summary_payload_for_session_abc1234567890 '
            'after retrying connection pool across regional endpoints.';
        final entry = HubRemoteTranscriptEntry.fromJson(
          wireCompactionEntry(
            id: 'cmp-ui-long',
            status: 'failed',
            text: '',
            error: longError,
          ),
        );

        await tester.pumpWidget(_wrapNarrowCard(entry));
        await tester.pump();

        expect(tester.takeException(), isNull);
        final errorFinder = find.byKey(
          const ValueKey<String>('compaction-error-cmp-ui-long'),
        );
        final toggleFinder = find.byKey(
          const ValueKey<String>('compaction-error-toggle-cmp-ui-long'),
        );
        expect(errorFinder, findsOneWidget);
        expect(toggleFinder, findsOneWidget);
        expect(tester.widget<Text>(errorFinder).maxLines, 2);
        expect(find.text('Show more'), findsOneWidget);

        final collapsedHeight = tester.getSize(errorFinder).height;

        await tester.tap(toggleFinder);
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(tester.widget<Text>(errorFinder).maxLines, isNull);
        expect(find.text('Show less'), findsOneWidget);
        expect(
          tester.getSize(errorFinder).height,
          greaterThan(collapsedHeight),
        );
        final bannerRect = tester.getRect(
          find.byKey(const ValueKey<String>('compaction-banner-cmp-ui-long')),
        );
        expect(bannerRect.right, lessThanOrEqualTo(kNarrowPhoneViewport.width));
      },
    );

    testWidgets(
      'completed and in-progress compaction cards stay clean without error snippet',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final completed = HubRemoteTranscriptEntry.fromJson(
          wireCompactionEntry(
            id: 'cmp-ui-done',
            status: 'completed',
            text: '',
            error: 'should not display on completed',
          ),
        );
        await tester.pumpWidget(_wrapNarrowCard(completed));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Context compaction (completed)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('compaction-error-cmp-ui-done')),
          findsNothing,
        );
        expect(find.text('should not display on completed'), findsNothing);

        final inProgress = HubRemoteTranscriptEntry.fromJson(
          wireCompactionEntry(
            id: 'cmp-ui-run',
            status: 'in_progress',
            text: '',
          ),
        );
        await tester.pumpWidget(_wrapNarrowCard(inProgress));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Context compaction (in_progress)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('compaction-error-cmp-ui-run')),
          findsNothing,
        );
      },
    );
  });
}
