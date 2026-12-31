import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_branches.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat/chat_timeline_incremental_builder.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/wire_fixtures.dart';

Widget _wrapNarrowApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  Size viewportSize = kNarrowPhoneViewport,
}) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: viewportSize,
        padding: const EdgeInsets.only(top: 44, bottom: 24),
        viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        disableAnimations: true,
      ),
      child: child!,
    ),
    home: home,
  ),
);

Future<PdaController> _makeController({
  String uiMode = PdaSettings.uiModeStudio,
  bool spatialWorkspaceEnabled = false,
}) async {
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceId: 'dev_mobile_example0001',
        deviceName: 'Test PDA',
        uiMode: uiMode,
        spatialWorkspaceEnabled: spatialWorkspaceEnabled,
      ),
    ),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

HubRemoteTranscriptEntry _entry({
  required String id,
  required String type,
  String text = '',
  String? title,
  String? kind,
  String? status,
  String? command,
  String? output,
  bool isStreaming = false,
  String? toolCallId,
  String? branchId,
  DateTime? timestamp,
}) => HubRemoteTranscriptEntry(
  id: id,
  type: type,
  text: text,
  title: title,
  kind: kind,
  status: status,
  command: command,
  output: output,
  isStreaming: isStreaming,
  toolCallId: toolCallId,
  branchId: branchId,
  timestamp: timestamp ?? DateTime.utc(2026, 12, 27, 10, 0),
);

Map<String, Object?> _thoughtWire({
  required String id,
  required String text,
  bool isStreaming = false,
  DateTime? timestamp,
}) => <String, Object?>{
  'id': id,
  'type': 'agent_thought',
  'text': text,
  'isStreaming': isStreaming,
  'timestamp': (timestamp ?? DateTime.utc(2026, 12, 27, 10, 0))
      .toIso8601String(),
};

void main() {
  group('#2 · Compact 360dp Session MCP rows & group portal chips', () {
    testWidgets(
      'Session MCP row renders 14dp iconOnly badge + compactHeaderLine (Read · <title>) without SESSION pill or 360dp overflow',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final readSessionEntry = _entry(
          id: 'tc-read-compact',
          type: kWireToolCall,
          toolCallId: 'tc-read-compact',
          title: 'mcp__polyglot_app__polyglot_read_session',
          kind: 'other',
          status: 'completed',
          output: jsonEncode(<String, Object?>{
            'ok': true,
            'nodeId': 'node-desktop-1',
            'nodeName': 'Workstation',
            'session': <String, Object?>{
              'id': 'sess_target_20261227_579-23',
              'title': 'Streaming Timeline Audit',
            },
          }),
        );

        for (final brightness in const <Brightness>[
          Brightness.dark,
          Brightness.light,
        ]) {
          PolyglotSessionPortalTarget? tapped;
          await tester.pumpWidget(
            _wrapNarrowApp(
              Scaffold(
                body: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TranscriptEntryCard(
                        key: ValueKey<String>('row-${brightness.name}'),
                        entry: readSessionEntry,
                        showSpeakerHeader: false,
                        onOpenSessionPortal: (target) => tapped = target,
                      ),
                      ActivityStepGroupCard(
                        key: ValueKey<String>('grp-${brightness.name}'),
                        entries: <HubRemoteTranscriptEntry>[
                          readSessionEntry,
                          _entry(
                            id: 'tc-other',
                            type: kWireToolCall,
                            toolCallId: 'tc-other',
                            title: 'Read file lib/ui/chat_screen.dart',
                            kind: 'read',
                            status: 'completed',
                          ),
                        ],
                        onOpenSessionPortal: (target) => tapped = target,
                      ),
                    ],
                  ),
                ),
              ),
              brightness: brightness,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // Wide '[SESSION]' pill text is replaced by iconOnly 14dp icon badge.
          expect(find.text('SESSION'), findsNothing);
          final badge = tester.widget<PolyglotToolBadge>(
            find.byType(PolyglotToolBadge),
          );
          expect(badge.iconOnly, isTrue);

          // Compact header line renders 'Read · Streaming Timeline Audit'.
          expect(find.text('Read · Streaming Timeline Audit'), findsOneWidget);

          // Both inline row portal and group header portal are compact & tappable.
          final groupPortal = find.byKey(
            const ValueKey<String>('activity-group-portal-tc-read-compact'),
          );
          expect(groupPortal, findsOneWidget);
          final groupChip = tester.widget<PolyglotToolPortalChip>(groupPortal);
          expect(groupChip.compact, isTrue);

          await tester.tap(groupPortal);
          await tester.pump();
          expect(tapped?.sessionId, 'sess_target_20261227_579-23');

          // Expand row and verify PolyglotToolSummaryCard renders cleanly within 360dp.
          await tester.tap(
            find.byKey(const ValueKey<String>('tool-entry-row-tc-read-compact')),
          );
          await tester.pumpAndSettle();
          expect(find.byType(PolyglotToolSummaryCard), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });

  group('#7 · Local execute tool row expandability fallback', () {
    testWidgets(
      'kind == execute with empty command/output and non-empty title is expandable and previews full title',
      (tester) async {
        useNarrowPhoneViewport(tester);

        const fullCommandTitle =
            'flutter test test/chat_timeline_stability_test.dart --reporter expanded --no-pub';
        final executeEntry = _entry(
          id: 'tc-exec-fallback',
          type: kWireToolCall,
          toolCallId: 'tc-exec-fallback',
          kind: 'execute',
          title: fullCommandTitle,
          status: 'in_progress',
          command: null,
          output: null,
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            Scaffold(
              body: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: TranscriptEntryCard(
                  entry: executeEntry,
                  showSpeakerHeader: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Chevron is visible -> row is expandable even before output arrives.
        expect(find.byIcon(Icons.keyboard_arrow_right_rounded), findsOneWidget);
        expect(
          find.byKey(
            const ValueKey<String>('tool-command-preview-tc-exec-fallback'),
          ),
          findsNothing,
        );

        // Tap row to expand -> full title renders inside command preview block.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('tool-entry-row-tc-exec-fallback'),
          ),
        );
        await tester.pumpAndSettle();

        final previewFinder = find.byKey(
          const ValueKey<String>('tool-command-preview-tc-exec-fallback'),
        );
        expect(previewFinder, findsOneWidget);
        expect(
          find.descendant(
            of: previewFinder,
            matching: find.text(fullCommandTitle),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('#8a · Stable streaming grouping without splitting or bouncing', () {
    test(
      'streaming thought + tool_call + concurrent background tool stay in ONE stable group slot across settlement',
      () {
        final builder = IncrementalTimelineBuilder();
        final baseTime = DateTime.utc(2026, 12, 27, 10, 0);

        List<ChatTimelineItemSummary> run(
          List<HubRemoteTranscriptEntry> entries, {
          Set<String> pendingApprovalIds = const <String>{},
        }) => builder
            .build(
              allEntries: entries,
              sideBranches: const <PdaSideBranch>[],
              groupedBranches: const <String, List<PdaSideBranch>>{},
              pendingApprovalToolCallIds: pendingApprovalIds,
              isRoomMode: false,
              showChainOfThought: true,
            )
            .toItemSummaries();

        final u1 = _entry(
          id: 'u1',
          type: 'user_prompt',
          text: 'Inspect repo and run tests',
          timestamp: baseTime,
        );

        // Phase 1: streaming thought + in-progress tool_call -> ONE group anchored by th-1.
        final p1 = run(<HubRemoteTranscriptEntry>[
          u1,
          _entry(
            id: 'th-1',
            type: 'agent_thought',
            text: 'Planning checks…',
            isStreaming: true,
            timestamp: baseTime.add(const Duration(seconds: 1)),
          ),
          _entry(
            id: 'tc-bg',
            type: 'tool_call',
            toolCallId: 'tc-bg',
            title: 'Long background build',
            kind: 'execute',
            status: 'in_progress',
            timestamp: baseTime.add(const Duration(seconds: 2)),
          ),
        ]);
        expect(p1.length, 2);
        expect(p1[1].kind, 'activity_group');
        expect(p1[1].stableId, 'group:th-1');
        expect(p1[1].entryIds, <String>['th-1', 'tc-bg']);

        // Phase 2: th-1 settles, tc-bg stays in_progress, tc-2 + tc-3 complete after it.
        // Must STILL be ONE group 'group:th-1' (never split around tc-bg!).
        final p2 = run(<HubRemoteTranscriptEntry>[
          u1,
          _entry(
            id: 'th-1',
            type: 'agent_thought',
            text: 'Planning checks done.',
            isStreaming: false,
            timestamp: baseTime.add(const Duration(seconds: 1)),
          ),
          _entry(
            id: 'tc-bg',
            type: 'tool_call',
            toolCallId: 'tc-bg',
            title: 'Long background build',
            kind: 'execute',
            status: 'in_progress',
            timestamp: baseTime.add(const Duration(seconds: 2)),
          ),
          _entry(
            id: 'tc-2',
            type: 'tool_call',
            toolCallId: 'tc-2',
            title: 'Read file A',
            kind: 'read',
            status: 'completed',
            timestamp: baseTime.add(const Duration(seconds: 3)),
          ),
          _entry(
            id: 'tc-3',
            type: 'tool_call',
            toolCallId: 'tc-3',
            title: 'Read file B',
            kind: 'read',
            status: 'pending',
            timestamp: baseTime.add(const Duration(seconds: 4)),
          ),
        ]);
        expect(p2.length, 2);
        expect(p2[1].kind, 'activity_group');
        expect(p2[1].stableId, 'group:th-1');
        expect(p2[1].entryIds, <String>['th-1', 'tc-bg', 'tc-2', 'tc-3']);

        // Phase 3: all settle -> STILL the exact same single group 'group:th-1'.
        final p3 = run(<HubRemoteTranscriptEntry>[
          u1,
          _entry(
            id: 'th-1',
            type: 'agent_thought',
            text: 'Planning checks done.',
            isStreaming: false,
            timestamp: baseTime.add(const Duration(seconds: 1)),
          ),
          _entry(
            id: 'tc-bg',
            type: 'tool_call',
            toolCallId: 'tc-bg',
            title: 'Long background build',
            kind: 'execute',
            status: 'completed',
            timestamp: baseTime.add(const Duration(seconds: 2)),
          ),
          _entry(
            id: 'tc-2',
            type: 'tool_call',
            toolCallId: 'tc-2',
            title: 'Read file A',
            kind: 'read',
            status: 'completed',
            timestamp: baseTime.add(const Duration(seconds: 3)),
          ),
          _entry(
            id: 'tc-3',
            type: 'tool_call',
            toolCallId: 'tc-3',
            title: 'Read file B',
            kind: 'read',
            status: 'completed',
            timestamp: baseTime.add(const Duration(seconds: 4)),
          ),
        ]);
        expect(p3.length, 2);
        expect(p3[1].kind, 'activity_group');
        expect(p3[1].stableId, 'group:th-1');
        expect(p3[1].entryIds, <String>['th-1', 'tc-bg', 'tc-2', 'tc-3']);

        // Phase 4: a tool actively awaiting user approval IS still excluded from grouping.
        final p4 = run(
          <HubRemoteTranscriptEntry>[
            u1,
            _entry(
              id: 'th-1',
              type: 'agent_thought',
              text: 'Need shell permission',
              isStreaming: false,
              timestamp: baseTime.add(const Duration(seconds: 1)),
            ),
            _entry(
              id: 'tc-approve',
              type: 'tool_call',
              toolCallId: 'tc-approve',
              title: 'rm -rf build',
              kind: 'execute',
              status: 'needs_permission',
              timestamp: baseTime.add(const Duration(seconds: 2)),
            ),
          ],
          pendingApprovalIds: const <String>{'tc-approve'},
        );
        expect(p4.map((s) => s.stableId).toList(), <String>[
          'entry:u1',
          'entry:th-1',
          'entry:tc-approve',
        ]);
      },
    );
  });

  group('#8b · Lifted persistent expansion state & user intent preservation', () {
    testWidgets(
      'expansion survives offscreen ListView recycling, user-pinned thought stays open on settle, and group inherits member expansion',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = await _makeController(
          uiMode: PdaSettings.uiModeStudio,
        );
        addTearDown(controller.dispose);

        const sid = 'sess-lifted-expansion';
        final entries = <Map<String, Object?>>[
          wireUserEntry(id: 'u-top', text: 'First turn at top of history'),
          _thoughtWire(
            id: 'th-group-1',
            text: 'Detailed reasoning inside activity group',
          ),
          wireToolCallEntry(
            id: 'tc-group-1',
            title: 'flutter analyze --fatal-infos',
            kind: 'execute',
            status: 'completed',
            output: 'No issues found!',
          ),
          // Filler turns tall enough to push the top group completely offscreen
          // (beyond viewport + cacheExtent) when scrolled to bottom.
          for (var i = 1; i <= 18; i++) ...[
            wireUserEntry(id: 'u-pad-$i', text: 'Padding prompt #$i'),
            wireAssistantEntry(
              id: 'a-pad-$i',
              text:
                  'Padding assistant reply #$i with multiple lines of text to '
                  'force offscreen widget recycling inside ListView.custom.\n\n'
                  'Second paragraph of reply #$i for guaranteed height.',
            ),
          ],
          wireUserEntry(id: 'u-live', text: 'Run live check'),
          _thoughtWire(
            id: 'th-pinned',
            text: 'Streaming live thought that user engages with',
            isStreaming: true,
          ),
        ];

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 1,
            title: 'Lifted Expansion Test',
            entries: entries,
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. User engages with streaming thought body -> pins it open.
        final pinnedBody = find.byKey(
          const ValueKey<String>('thought-body-th-pinned'),
        );
        expect(pinnedBody, findsOneWidget);
        await tester.tap(pinnedBody);
        await tester.pump();

        // Settle th-pinned (isStreaming: true -> false) AND append a sibling
        // tool_call so [th-pinned, tc-live] promotes into an ActivityStepGroupCard.
        // Group MUST auto-inherit expanded state AND th-pinned MUST stay open!
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 2,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_finalize',
                'entryId': 'th-pinned',
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireToolCallEntry(
                  id: 'tc-live',
                  title: 'git status -sb',
                  kind: 'execute',
                  status: 'in_progress',
                ),
              },
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('activity-group-th-pinned')),
          findsOneWidget,
        );
        // Group auto-inherited expansion from pinned member th-pinned, and
        // th-pinned stayed open despite isStreaming: true -> false!
        expect(
          find.byKey(const ValueKey<String>('thought-body-th-pinned')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('tool-entry-row-tc-live')),
          findsOneWidget,
        );

        // 2. Scroll all the way up to the top group, expand group + tool row,
        //    scroll all the way back to bottom (unmounting top group), then
        //    scroll back up -> expansion state MUST survive offscreen recycling!
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();

        final topGroup = find.byKey(
          const ValueKey<String>('activity-group-th-group-1'),
        );
        expect(topGroup, findsOneWidget);
        await tester.tap(topGroup);
        await tester.pumpAndSettle();

        final topToolRow = find.byKey(
          const ValueKey<String>('tool-entry-row-tc-group-1'),
        );
        expect(topToolRow, findsOneWidget);
        await tester.tap(topToolRow);
        await tester.pumpAndSettle();
        expect(find.text('No issues found!'), findsOneWidget);

        // Scroll far back to bottom -> top group is recycled completely offscreen.
        scrollable.position.jumpTo(0.0);
        await tester.pumpAndSettle();
        expect(topGroup, findsNothing);
        expect(find.text('No issues found!'), findsNothing);

        // Scroll back to top -> both group and inner tool output are STILL expanded!
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(topGroup, findsOneWidget);
        expect(find.text('No issues found!'), findsOneWidget);

        // 3. Switching sessions cleanly resets lifted expansion state.
        const sid2 = 'sess-lifted-expansion-2';
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid2,
            seq: 1,
            title: 'Second Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u-top', text: 'Same ID in new session'),
              _thoughtWire(
                id: 'th-group-1',
                text: 'Thought in second session',
              ),
              wireToolCallEntry(
                id: 'tc-group-1',
                title: 'echo second',
                kind: 'execute',
                status: 'completed',
                output: 'second output',
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid2,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('second output'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('#8c · Anti-drift viewport anchoring & findChildIndexCallback', () {
    testWidgets(
      'scrolling up to read history keeps target item dy stationary while streaming grows at bottom (360x792dp)',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = await _makeController(
          uiMode: PdaSettings.uiModeStudio,
        );
        addTearDown(controller.dispose);

        const sid = 'sess-anti-drift';
        final entries = <Map<String, Object?>>[
          for (var i = 1; i <= 14; i++) ...[
            wireUserEntry(id: 'u-$i', text: 'History question #$i'),
            wireAssistantEntry(
              id: 'a-$i',
              text:
                  'History answer #$i with enough detail to span a few lines '
                  'inside the 360x792 viewport cleanly.',
            ),
          ],
          wireUserEntry(id: 'u-stream', text: 'Write a long streaming report'),
          wireAssistantEntry(
            id: 'a-stream',
            text: 'Line 1 of streaming output.',
            isStreaming: true,
          ),
        ];

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 1,
            title: 'Anti-Drift Anchoring',
            status: 'running',
            entries: entries,
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );

        // Scroll up into history to read message u-8 / a-8.
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent * 0.45);
        await tester.pumpAndSettle();

        // Pick a visible history card inside the middle of the viewport.
        Finder? targetFinder;
        double? initialTopDy;
        for (var i = 1; i <= 14; i++) {
          final candidate = find.byKey(ValueKey<String>('u-$i'));
          if (candidate.evaluate().isEmpty) continue;
          final rect = tester.getRect(candidate);
          if (rect.top >= 120 && rect.bottom <= 620) {
            targetFinder = candidate;
            initialTopDy = rect.top;
            break;
          }
        }
        expect(targetFinder, isNotNull);
        expect(initialTopDy, isNotNull);

        // Capture exact State object identity before bottom insertions to verify
        // findChildIndexCallback prevents Element/State churn.
        final stateBefore = tester.state(targetFinder!);

        // Stream 10 multi-line chunks + append a brand-new message at bottom!
        var seq = 2;
        for (var chunk = 1; chunk <= 6; chunk++) {
          controller.mirrorStore.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              seq: seq++,
              ops: <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a-stream',
                  'delta':
                      '\n\nStreaming paragraph $chunk with plenty of content '
                      'that grows the bottom card vertically by several lines.',
                  'isStreaming': true,
                },
              ],
            ),
          );
          await tester.pumpAndSettle();
        }
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: seq++,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireAssistantEntry(
                  id: 'a-stream-followup',
                  text:
                      'Follow-up assistant message inserted at reverseIndex 0\n'
                      'spanning multiple lines at the bottom of the chat.',
                ),
              },
            ],
          ),
        );
        await tester.pumpAndSettle();

        // 1. Target item's viewport dy must stay stationary (zero upward shove!).
        expect(targetFinder, findsOneWidget);
        final afterTopDy = tester.getRect(targetFinder).top;
        expect(
          (afterTopDy - initialTopDy!).abs(),
          lessThanOrEqualTo(1.5),
          reason:
              'Expected anchored item dy=$initialTopDy to stay stationary, got $afterTopDy',
        );

        // 2. findChildIndexCallback preserved exact State identity across bottom insertions!
        final stateAfter = tester.state(targetFinder);
        expect(
          identical(stateBefore, stateAfter),
          isTrue,
          reason:
              'findChildIndexCallback must preserve TranscriptEntryCard State identity on bottom insertions',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'expanding an active streaming card at bottom anchors its top dy while streaming grows below',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = await _makeController(
          uiMode: PdaSettings.uiModeStudio,
        );
        addTearDown(controller.dispose);

        const sid = 'sess-expanded-anchor';
        final entries = <Map<String, Object?>>[
          for (var i = 1; i <= 10; i++) ...[
            wireUserEntry(id: 'u-bg-$i', text: 'Earlier message #$i'),
            wireAssistantEntry(
              id: 'a-bg-$i',
              text: 'Earlier assistant reply #$i with multiple lines of text.',
            ),
          ],
          wireUserEntry(id: 'u-cur', text: 'Analyze streaming logs'),
          _thoughtWire(
            id: 'th-cur',
            text: 'Inspecting log segment 1.',
            isStreaming: true,
          ),
          wireToolCallEntry(
            id: 'tc-cur',
            title: 'flutter test --reporter expanded',
            kind: 'execute',
            status: 'in_progress',
          ),
          wireAssistantEntry(
            id: 'a-cur',
            text: 'Initial streaming reply line.',
            isStreaming: true,
          ),
        ];

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 1,
            title: 'Expanded Card Anchor',
            status: 'running',
            entries: entries,
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // User is at bottom (offset == 0) and expands the active ActivityStepGroupCard.
        final groupFinder = find.byKey(
          const ValueKey<String>('activity-group-th-cur'),
        );
        expect(groupFinder, findsOneWidget);
        await tester.tap(groupFinder);
        await tester.pumpAndSettle();

        final initialGroupTop = tester.getRect(groupFinder).top;

        // Stream substantial text into a-cur below the expanded group.
        for (var k = 1; k <= 5; k++) {
          controller.mirrorStore.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              seq: k + 1,
              ops: <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a-cur',
                  'delta':
                      '\n\nStreaming reply section $k with several wrapped lines '
                      'below the expanded activity group card.',
                  'isStreaming': true,
                },
              ],
            ),
          );
          await tester.pumpAndSettle();
        }

        // The expanded group's top dy must stay anchored instead of being
        // shoved off the top of the viewport!
        expect(groupFinder, findsOneWidget);
        final afterGroupTop = tester.getRect(groupFinder).top;
        expect(
          (afterGroupTop - initialGroupTop).abs(),
          lessThanOrEqualTo(1.5),
          reason:
              'Expanded card top dy drifted from $initialGroupTop to $afterGroupTop',
        );

        // Tapping the Scroll-to-Bottom orb returns cleanly to live bottom auto-follow.
        final orb = find.byKey(
          const ValueKey<String>('chat-scroll-to-bottom-orb'),
        );
        if (orb.evaluate().isNotEmpty) {
          await tester.tap(orb);
          await tester.pumpAndSettle();
        }
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(scrollable.position.pixels, closeTo(0.0, 1.0));
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 7,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-cur',
                'delta': '\n\nFinal auto-followed streaming line at bottom.',
                'isStreaming': false,
              },
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(scrollable.position.pixels, closeTo(0.0, 1.0));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'R1: collapsing a group with an expanded inner step at bottom preserves auto-follow, and returning to bottom resumes auto-follow even when an earlier card stays expanded',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = await _makeController(
          uiMode: PdaSettings.uiModeStudio,
        );
        addTearDown(controller.dispose);

        const sid = 'sess-r1-autofollow';
        final entries = <Map<String, Object?>>[
          wireUserEntry(id: 'u-early', text: 'Earlier turn'),
          _thoughtWire(
            id: 'th-early',
            text: 'Earlier thought left expanded',
          ),
          wireToolCallEntry(
            id: 'tc-early',
            title: 'echo early',
            kind: 'execute',
            status: 'completed',
            output: 'early output',
          ),
          for (var i = 1; i <= 10; i++) ...[
            wireUserEntry(id: 'u-fill-$i', text: 'Filler #$i'),
            wireAssistantEntry(
              id: 'a-fill-$i',
              text: 'Filler assistant message #$i with multiple lines of prose.',
            ),
          ],
          wireUserEntry(id: 'u-live', text: 'Live streaming turn'),
          _thoughtWire(
            id: 'th-live',
            text: 'Live thought inside group',
            isStreaming: true,
          ),
          wireToolCallEntry(
            id: 'tc-live',
            title: 'flutter test',
            kind: 'execute',
            status: 'in_progress',
            output: 'running…',
          ),
          wireAssistantEntry(
            id: 'a-live',
            text: 'Streaming answer line 1.',
            isStreaming: true,
          ),
        ];

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: 1,
            title: 'R1 Auto-Follow Guard',
            status: 'running',
            entries: entries,
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );

        // Case 1: Expand bottom group -> expand inner tool step -> collapse outer group at pixels == 0.
        // Inner step ID stays recorded in expandedStepIds, yet collapsing the group MUST NOT lock
        // the viewport out of bottom auto-follow!
        final liveGroup = find.byKey(
          const ValueKey<String>('activity-group-th-live'),
        );
        expect(liveGroup, findsOneWidget);
        await tester.tap(liveGroup);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('tool-entry-row-tc-live')),
        );
        await tester.pumpAndSettle();
        // Collapse outer group while still at bottom.
        await tester.tap(
          find.descendant(
            of: liveGroup,
            matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
          ).first,
        );
        await tester.pumpAndSettle();
        expect(scrollable.position.pixels, closeTo(0.0, 1.0));

        var seq = 2;
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: sid,
            seq: seq++,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-live',
                'delta':
                    '\n\nNew streaming lines after collapsing group must auto-follow at bottom.',
                'isStreaming': true,
              },
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(scrollable.position.pixels, closeTo(0.0, 1.0));

        // Case 2: Scroll up to history, expand an earlier group, then scroll manually
        // back to pixels == 0. Subsequent bottom streaming MUST auto-follow at pixels == 0!
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();
        final earlyGroup = find.byKey(
          const ValueKey<String>('activity-group-th-early'),
        );
        expect(earlyGroup, findsOneWidget);
        await tester.tap(earlyGroup);
        await tester.pumpAndSettle();

        // Manually scroll back to bottom (pixels == 0) via drag/jump + idle settle.
        scrollable.position.jumpTo(0.0);
        await tester.pumpAndSettle();
        expect(scrollable.position.pixels, closeTo(0.0, 1.0));

        for (var k = 1; k <= 3; k++) {
          controller.mirrorStore.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: kLocalPhoneNodeId,
              sessionId: sid,
              seq: seq++,
              ops: <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a-live',
                  'delta':
                      '\n\nPost-return streaming paragraph $k that must stay pinned to bottom.',
                  'isStreaming': k < 3,
                },
              ],
            ),
          );
          await tester.pumpAndSettle();
        }
        expect(scrollable.position.pixels, closeTo(0.0, 1.0));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('#8d · O(1) tail-only IncrementalTimelineBuilder over 1,500+ entries', () {
    test(
      'streaming tail deltas over 1,500+ entries reuse settled prefix cache and match full rebuild identically',
      () {
        final builder = IncrementalTimelineBuilder();
        final baseTime = DateTime.utc(2026, 12, 27, 8, 0);

        // Construct 1,500 settled history entries (500 turns of user + thought + tool + assistant = 1,500+).
        final entries = <HubRemoteTranscriptEntry>[];
        for (var i = 0; i < 380; i++) {
          final t = baseTime.add(Duration(seconds: i * 10));
          entries.add(
            _entry(
              id: 'u-$i',
              type: 'user_prompt',
              text: 'User turn $i',
              timestamp: t,
            ),
          );
          entries.add(
            _entry(
              id: 'th-$i',
              type: 'agent_thought',
              text: 'Thought $i',
              timestamp: t.add(const Duration(seconds: 1)),
            ),
          );
          entries.add(
            _entry(
              id: 'tc-$i',
              type: 'tool_call',
              toolCallId: 'tc-$i',
              title: 'Read file_$i.dart',
              kind: 'read',
              status: 'completed',
              timestamp: t.add(const Duration(seconds: 2)),
            ),
          );
          entries.add(
            _entry(
              id: 'a-$i',
              type: 'assistant_message',
              text: 'Assistant reply $i',
              timestamp: t.add(const Duration(seconds: 3)),
            ),
          );
        }
        // 380 * 4 = 1,520 settled entries + active streaming tail!
        entries.add(
          _entry(
            id: 'u-live',
            type: 'user_prompt',
            text: 'Stream something long',
            timestamp: baseTime.add(const Duration(hours: 2)),
          ),
        );
        entries.add(
          _entry(
            id: 'a-live',
            type: 'assistant_message',
            text: 'Chunk 0',
            isStreaming: true,
            timestamp: baseTime.add(const Duration(hours: 2, seconds: 1)),
          ),
        );
        expect(entries.length, greaterThanOrEqualTo(1522));

        // 1. Cold full build.
        final cold = builder.build(
          allEntries: entries,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(cold.hitPrefixCache, isFalse);
        expect(builder.fullRebuildCount, 1);
        expect(builder.prefixCacheHits, 0);
        expect(builder.settledPrefixEntryCount, entries.length - 1);

        // 2. Simulate 20 streaming token deltas replacing only the tail entry
        //    (just like PdaSessionMirrorStore copies the list and replaces tail).
        var currentEntries = List<HubRemoteTranscriptEntry>.of(entries);
        for (var delta = 1; delta <= 20; delta++) {
          final nextEntries = List<HubRemoteTranscriptEntry>.of(currentEntries);
          final prevTail = nextEntries.last;
          nextEntries[nextEntries.length - 1] = prevTail.copyWith(
            text: '${prevTail.text} token_$delta',
            isStreaming: delta < 20,
          );
          currentEntries = nextEntries;

          final inc = builder.build(
            allEntries: currentEntries,
            sideBranches: const <PdaSideBranch>[],
            groupedBranches: const <String, List<PdaSideBranch>>{},
            isRoomMode: false,
            showChainOfThought: true,
          );
          expect(inc.hitPrefixCache, isTrue, reason: 'delta #$delta');
          expect(
            inc.tailEntriesProcessed,
            1,
            reason: 'delta #$delta must only process the single tail entry',
          );
          expect(builder.lastTailEntriesProcessed, 1);
          expect(builder.prefixCacheHits, delta);
          expect(builder.fullRebuildCount, 1);

          // Assert byte-for-byte / item-for-item equivalence against a fresh full build!
          final fresh = IncrementalTimelineBuilder().build(
            allEntries: currentEntries,
            sideBranches: const <PdaSideBranch>[],
            groupedBranches: const <String, List<PdaSideBranch>>{},
            isRoomMode: false,
            showChainOfThought: true,
          );
          expect(inc.toItemSummaries(), fresh.toItemSummaries());
          expect(inc.mainlineEntries.length, fresh.mainlineEntries.length);

          // Verify O(1) reverseIndexForStableId matches chronological order.
          expect(inc.reverseIndexForStableId('entry:a-live'), 0);
          expect(
            inc.reverseIndexForStableId('entry:u-0'),
            inc.itemCount - 1,
          );
        }

        // 3. Append a new streaming thought + tool_call at tail -> still O(tail) cache hit!
        final withNewTurn = <HubRemoteTranscriptEntry>[
          ...currentEntries,
          _entry(
            id: 'u-next',
            type: 'user_prompt',
            text: 'Next turn',
            timestamp: baseTime.add(const Duration(hours: 2, seconds: 5)),
          ),
          _entry(
            id: 'th-next',
            type: 'agent_thought',
            text: 'Thinking…',
            isStreaming: true,
            timestamp: baseTime.add(const Duration(hours: 2, seconds: 6)),
          ),
          _entry(
            id: 'tc-next',
            type: 'tool_call',
            toolCallId: 'tc-next',
            title: 'Run tests',
            kind: 'execute',
            status: 'in_progress',
            timestamp: baseTime.add(const Duration(hours: 2, seconds: 7)),
          ),
        ];
        final incTurn = builder.build(
          allEntries: withNewTurn,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(incTurn.hitPrefixCache, isTrue);
        expect(incTurn.tailEntriesProcessed, 4);
        final freshTurn = IncrementalTimelineBuilder().build(
          allEntries: withNewTurn,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(incTurn.toItemSummaries(), freshTurn.toItemSummaries());

        // 4. Prepending older history at index 0 invalidates prefix cleanly.
        final prepended = <HubRemoteTranscriptEntry>[
          _entry(
            id: 'u-older',
            type: 'user_prompt',
            text: 'Older history message',
            timestamp: baseTime.subtract(const Duration(minutes: 5)),
          ),
          ...withNewTurn,
        ];
        final afterPrepend = builder.build(
          allEntries: prepended,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(afterPrepend.hitPrefixCache, isFalse);
        expect(builder.fullRebuildCount, 2);
        final freshPrepend = IncrementalTimelineBuilder().build(
          allEntries: prepended,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(afterPrepend.toItemSummaries(), freshPrepend.toItemSummaries());
      },
    );

    test(
      'R3: active local_shell inside settled prefix is watched and invalidates prefix cache on mutation',
      () {
        final builder = IncrementalTimelineBuilder();
        final baseTime = DateTime.utc(2026, 12, 27, 9, 0);

        final runningShell = HubRemoteTranscriptEntry(
          id: 'sh-1',
          type: 'local_shell',
          timestamp: baseTime,
          command: 'sleep 10 && echo done',
          isRunning: true,
          sharedWithAgent: false,
          contextDelivered: false,
        );
        final u2 = _entry(
          id: 'u-2',
          type: 'user_prompt',
          text: 'Continue while shell runs',
          timestamp: baseTime.add(const Duration(seconds: 1)),
        );
        final a2 = _entry(
          id: 'a-2',
          type: 'assistant_message',
          text: 'Streaming chunk 1',
          isStreaming: true,
          timestamp: baseTime.add(const Duration(seconds: 2)),
        );

        final initial = <HubRemoteTranscriptEntry>[runningShell, u2, a2];
        final cold = builder.build(
          allEntries: initial,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(cold.hitPrefixCache, isFalse);
        expect(builder.settledPrefixEntryCount, 2);

        // Mutating only the tail hits the prefix cache while sh-1 is unchanged.
        final tailUpdated = <HubRemoteTranscriptEntry>[
          runningShell,
          u2,
          a2.copyWith(text: 'Streaming chunk 2'),
        ];
        final hit = builder.build(
          allEntries: tailUpdated,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(hit.hitPrefixCache, isTrue);

        // Replacing runningShell inside the settled prefix MUST invalidate cache!
        final completedShell = HubRemoteTranscriptEntry(
          id: 'sh-1',
          type: 'local_shell',
          timestamp: baseTime,
          command: 'sleep 10 && echo done',
          stdout: 'done\n',
          exitCode: 0,
          isRunning: false,
          sharedWithAgent: true,
          contextDelivered: false,
        );
        final shellFinished = <HubRemoteTranscriptEntry>[
          completedShell,
          u2,
          tailUpdated.last,
        ];
        final miss1 = builder.build(
          allEntries: shellFinished,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(miss1.hitPrefixCache, isFalse);

        // Because completedShell still has sharedWithAgent && !contextDelivered,
        // marking contextDelivered: true inside the settled prefix MUST ALSO invalidate!
        final deliveredShell = HubRemoteTranscriptEntry(
          id: 'sh-1',
          type: 'local_shell',
          timestamp: baseTime,
          command: 'sleep 10 && echo done',
          stdout: 'done\n',
          exitCode: 0,
          isRunning: false,
          sharedWithAgent: true,
          contextDelivered: true,
        );
        final shellDelivered = <HubRemoteTranscriptEntry>[
          deliveredShell,
          u2,
          tailUpdated.last,
        ];
        final miss2 = builder.build(
          allEntries: shellDelivered,
          sideBranches: const <PdaSideBranch>[],
          groupedBranches: const <String, List<PdaSideBranch>>{},
          isRoomMode: false,
          showChainOfThought: true,
        );
        expect(miss2.hitPrefixCache, isFalse);
      },
    );
  });
}
