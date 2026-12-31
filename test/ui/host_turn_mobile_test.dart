import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_session_record.dart';
import 'package:polyglot_mobile/state/pda_branches.dart';
import 'package:polyglot_mobile/state/pda_remote_catalog_state.dart';
import 'package:polyglot_mobile/state/transcript_entry_lifecycle.dart';
import 'package:polyglot_mobile/ui/chat/chat_timeline_incremental_builder.dart';
import 'package:polyglot_mobile/ui/chat/chat_timeline_models.dart';
import 'package:polyglot_mobile/ui/widgets/chat_session_actions_sheet.dart';
import 'package:polyglot_mobile/ui/widgets/host_turn_pill_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

void main() {
  group('ADR 0019 Mobile Host Maintenance Turns', () {
    test(
      'IncrementalTimelineBuilder groups pill entries, omits hidden entries, and preserves prefix-cache equivalence',
      () {
        final ts = DateTime.utc(2026, 12, 31, 14, 0, 0);
        const pillMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_mobile_01',
          pillMeta: HostTurnPillMeta(
            label: 'Distilled 2 knowledge cards',
            icon: 'sparkle',
          ),
        );
        const hiddenMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.hidden,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_hidden_01',
        );

        final entries = <HubRemoteTranscriptEntry>[
          HubRemoteTranscriptEntry(
            id: 'u-1',
            type: 'user_prompt',
            timestamp: ts,
            text: 'Explain WAL checkpoints',
          ),
          HubRemoteTranscriptEntry(
            id: 'a-1',
            type: 'assistant_message',
            timestamp: ts.add(const Duration(seconds: 2)),
            text: 'SQLite WAL checkpoints flush frames back to the main DB.',
          ),
          HubRemoteTranscriptEntry(
            id: 'h-u-1',
            type: 'user_prompt',
            timestamp: ts.add(const Duration(seconds: 4)),
            text: 'Internal distillation prompt',
            turnMeta: pillMeta,
          ),
          HubRemoteTranscriptEntry(
            id: 'h-tc-1',
            type: 'tool_call',
            timestamp: ts.add(const Duration(seconds: 5)),
            title: 'polyglot_kb_crystallize',
            status: 'completed',
            turnMeta: pillMeta,
          ),
          HubRemoteTranscriptEntry(
            id: 'h-a-1',
            type: 'assistant_message',
            timestamp: ts.add(const Duration(seconds: 6)),
            text: 'Saved 2 durable knowledge cards.',
            turnMeta: pillMeta,
          ),
          HubRemoteTranscriptEntry(
            id: 'hid-1',
            type: 'user_prompt',
            timestamp: ts.add(const Duration(seconds: 7)),
            text: 'Silent probe',
            turnMeta: hiddenMeta,
          ),
          HubRemoteTranscriptEntry(
            id: 'u-2',
            type: 'user_prompt',
            timestamp: ts.add(const Duration(seconds: 8)),
            text: 'Thanks!',
          ),
        ];

        for (final isRoomMode in <bool>[false, true]) {
          final inc = IncrementalTimelineBuilder();
          final res1 = inc.build(
            allEntries: entries.sublist(0, 5),
            groupedBranches: const <String, List<PdaSideBranch>>{},
            isRoomMode: isRoomMode,
            showChainOfThought: false,
          );
          final res2 = inc.build(
            allEntries: entries,
            groupedBranches: const <String, List<PdaSideBranch>>{},
            isRoomMode: isRoomMode,
            showChainOfThought: false,
          );

          final fresh = IncrementalTimelineBuilder().build(
            allEntries: entries,
            groupedBranches: const <String, List<PdaSideBranch>>{},
            isRoomMode: isRoomMode,
            showChainOfThought: false,
          );

          expect(res1.timelineItems, hasLength(3));
          expect(res2.toItemSummaries(), fresh.toItemSummaries());
          expect(res2.timelineItems, hasLength(4));
          expect(res2.timelineItems[2], isA<ChatHostTurnPillTimelineItem>());
          final pillItem =
              res2.timelineItems[2] as ChatHostTurnPillTimelineItem;
          expect(pillItem.stableId, 'host:ht_mobile_01');
          expect(pillItem.entries.map((e) => e.id).toList(), <String>[
            'h-u-1',
            'h-tc-1',
            'h-a-1',
          ]);
          // Hidden entry must not appear anywhere in timelineItems.
          expect(
            res2.timelineItems.any((i) => i.stableId.contains('hid-1')),
            isFalse,
          );
        }
      },
    );

    test(
      'catalog mapper, rebuildEntry, settleTranscriptEntry, markdown export, and local preview preserve/filter turnMeta',
      () {
        final ts = DateTime.utc(2026, 12, 31, 14, 5, 0);
        const pillMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_map_01',
          pillMeta: HostTurnPillMeta(label: 'Distilled knowledge'),
        );

        final metaOut = <String, PdaRemoteCatalogEntryMeta>{};
        final mapped = PdaCatalogProjection.catalogEntryToMirrorEntry(
          ToolCallCatalogEntry(
            id: 'tc-host-1',
            seq: 1,
            timestamp: ts.toIso8601String(),
            toolCallId: 'call-host-1',
            title: 'Crystallize',
            kind: ToolCallKind.other,
            status: 'in_progress',
            durationMs: null,
            changedFiles: const <ToolFileChangeSummary>[],
            details: const <DetailPartSummary>[],
            detailTag: 'tag-1',
            turnMeta: pillMeta,
          ),
          metaOut: metaOut,
          proseReassemblers: <String, TextSliceReassembler>{},
        );
        expect(mapped.turnMeta, pillMeta);

        final rebuilt = PdaCatalogProjection.rebuildEntry(
          mapped,
          status: 'completed',
          output: 'done',
        );
        expect(rebuilt.turnMeta, pillMeta);

        final runningShell = HubRemoteTranscriptEntry(
          id: 'run-host-1',
          type: 'tool_call',
          timestamp: ts,
          isRunning: true,
          status: 'in_progress',
          turnMeta: pillMeta,
        );
        final settled = settleTranscriptEntry(
          runningShell,
          mode: EntrySettleMode.completed,
        );
        expect(settled.turnMeta, pillMeta);

        final md = formatTranscriptAsMarkdown(
          title: 'Demo Session',
          entries: <HubRemoteTranscriptEntry>[
            HubRemoteTranscriptEntry(
              id: 'u-1',
              type: 'user_prompt',
              timestamp: ts,
              text: 'Human question',
            ),
            HubRemoteTranscriptEntry(
              id: 'h-1',
              type: 'user_prompt',
              timestamp: ts,
              text: 'Internal maintenance prompt',
              turnMeta: pillMeta,
            ),
            HubRemoteTranscriptEntry(
              id: 'a-1',
              type: 'assistant_message',
              timestamp: ts,
              text: 'Human answer',
            ),
          ],
        );
        expect(md, contains('Human question'));
        expect(md, contains('Human answer'));
        expect(md, isNot(contains('Internal maintenance prompt')));

        final preview = extractLatestSessionPreviewFromMaps(
          <Map<String, Object?>>[
            <String, Object?>{
              'id': 'a-1',
              'type': 'assistant_message',
              'text': 'Latest human visible answer',
            },
            <String, Object?>{
              'id': 'h-a-1',
              'type': 'assistant_message',
              'text': 'Internal host distillation summary',
              'turnMeta': pillMeta.toJson(),
            },
          ],
        );
        expect(preview, 'Latest human visible answer');
      },
    );

    testWidgets(
      'HostTurnPillCard renders cleanly at 360x792dp with zero overflow and toggles expansion',
      (tester) async {
        tester.view.physicalSize = const Size(360, 792);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ts = DateTime.utc(2026, 12, 31, 14, 10, 0);
        const pillMeta = HostTurnMeta(
          origin: TurnOrigin.host,
          presentation: TurnPresentation.pill,
          touchActivityTimestamp: false,
          hostTurnId: 'ht_ui_01',
          pillMeta: HostTurnPillMeta(
            label:
                'Distilled 3 durable architecture knowledge cards with very long label for narrow viewport clipping',
            icon: 'sparkle',
          ),
        );
        final entries = <HubRemoteTranscriptEntry>[
          HubRemoteTranscriptEntry(
            id: 'h-u-1',
            type: 'user_prompt',
            timestamp: ts,
            text: 'Internal distillation instruction',
            turnMeta: pillMeta,
          ),
          HubRemoteTranscriptEntry(
            id: 'h-a-1',
            type: 'assistant_message',
            timestamp: ts,
            text: 'Saved 3 cards into Knowledge Base.',
            turnMeta: pillMeta,
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(14),
                child: HostTurnPillCard(
                  hostTurnId: 'ht_ui_01',
                  turnMeta: pillMeta,
                  entries: entries,
                  buildEntryCard: (e) => Text(
                    e.text,
                    key: ValueKey<String>('inner-${e.id}'),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey<String>('host-turn-pill-ht_ui_01')), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('inner-h-a-1')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey<String>('host-turn-pill-toggle-ht_ui_01')),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey<String>('inner-h-u-1')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('inner-h-a-1')), findsOneWidget);
      },
    );
  });
}
