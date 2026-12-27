import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_jump_breadcrumb.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_session_portal.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/wire_fixtures.dart';

HubRemoteTranscriptEntry _toolEntry({
  required String id,
  required String title,
  String? kind = 'execute',
  String status = 'completed',
  String? output,
  Object? rawInput,
}) => HubRemoteTranscriptEntry(
  id: id,
  type: kWireToolCall,
  toolCallId: id,
  title: title,
  kind: kind,
  status: status,
  output: output,
  rawInput: rawInput,
  timestamp: DateTime.utc(2026, 12, 27, 15, 0),
);

HubRemoteSession _session(
  String id, {
  String nodeId = kLocalPhoneNodeId,
  required String title,
  String agentId = 'agy',
}) => HubRemoteSession(
  id: id,
  nodeId: nodeId,
  title: title,
  agentId: agentId,
  status: 'idle',
);

HubNodeInfo _node(
  String nodeId, {
  required String name,
  String kind = 'desktop',
  bool online = true,
  List<HubRemoteSession> sessions = const <HubRemoteSession>[],
}) => HubNodeInfo(
  nodeId: nodeId,
  name: name,
  kind: kind,
  online: online,
  sessions: sessions,
);

Widget _wrapNarrowApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
}) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: kNarrowPhoneViewport,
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
  String deviceId = 'dev_mobile_pixel9',
  String deviceName = 'Pixel 9 Pro',
}) async {
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceId: deviceId,
        deviceName: deviceName,
        uiMode: uiMode,
      ),
    ),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('Mobile Session Portal Resolver Wiring', () {
    test(
      'resolveMobileSessionTitle & resolveMobileNodeName resolve live headers, '
      'mirrors, self-node aliases, and ignore placeholder titles',
      () async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        const remoteNodeId = 'dev_b037f6bd8293772c';
        controller.setNodesForTesting(<HubNodeInfo>[
          _node(
            kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            sessions: <HubRemoteSession>[
              _session('sess-local-live', title: 'Local Planner'),
              _session('sess-placeholder-node', title: 'Local Session'),
              _session('sess-raw-id', title: 'sess-raw-id'),
            ],
          ),
          _node(
            remoteNodeId,
            name: 'Desktop Rig',
            sessions: <HubRemoteSession>[
              _session(
                'sess-remote-inventory',
                nodeId: remoteNodeId,
                title: 'Rust Kernel Audit',
              ),
              _session(
                'sess-mirror-beats-empty',
                nodeId: remoteNodeId,
                title: '',
              ),
              _session(
                'sess-node-beats-placeholder-mirror',
                nodeId: remoteNodeId,
                title: 'Real Inventory Title',
              ),
            ],
          ),
        ]);

        // Mirror with real title overrides empty node header.
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: remoteNodeId,
            sessionId: 'sess-mirror-beats-empty',
            seq: 1,
            title: 'Mirrored Live Title',
          ),
        );
        // Mirror with placeholder title falls through to real inventory title.
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: remoteNodeId,
            sessionId: 'sess-node-beats-placeholder-mirror',
            seq: 1,
            title: 'Remote Session',
          ),
        );

        expect(
          resolveMobileSessionTitle(controller, 'sess-local-live'),
          'Local Planner',
        );
        expect(
          resolveMobileSessionTitle(controller, 'sess-remote-inventory'),
          'Rust Kernel Audit',
        );
        expect(
          resolveMobileSessionTitle(controller, 'sess-mirror-beats-empty'),
          'Mirrored Live Title',
        );
        expect(
          resolveMobileSessionTitle(
            controller,
            'sess-node-beats-placeholder-mirror',
          ),
          'Real Inventory Title',
        );
        // Placeholders and raw session IDs return null so Wave 0 short-id fallback applies.
        expect(
          resolveMobileSessionTitle(controller, 'sess-placeholder-node'),
          isNull,
        );
        expect(resolveMobileSessionTitle(controller, 'sess-raw-id'), isNull);
        expect(resolveMobileSessionTitle(controller, 'sess-unknown-1'), isNull);

        // Node name resolution: remote, local, self-device alias, unknown.
        expect(resolveMobileNodeName(controller, remoteNodeId), 'Desktop Rig');
        expect(
          resolveMobileNodeName(controller, kLocalPhoneNodeId),
          kLocalPhoneNodeName,
        );
        expect(
          resolveMobileNodeName(controller, 'dev_mobile_pixel9'),
          kLocalPhoneNodeName,
        );
        expect(resolveMobileNodeName(controller, 'dev_unknown_9999'), isNull);

        // When no local node exists in inventory, self alias falls back to deviceName.
        controller.setNodesForTesting(<HubNodeInfo>[
          _node(remoteNodeId, name: 'Desktop Rig'),
        ]);
        expect(
          resolveMobileNodeName(controller, kLocalPhoneNodeId),
          'Pixel 9 Pro',
        );
        expect(
          resolveMobileNodeName(controller, 'dev_mobile_pixel9'),
          'Pixel 9 Pro',
        );
      },
    );

    test(
      'presentHubTranscriptToolCall wires live controller resolvers and preserves '
      'distinct tail-suffix fallback for unknown concurrent sessions',
      () async {
        final controller = await _makeController();
        addTearDown(controller.dispose);

        const remoteNodeId = 'dev_b037f6bd8293772c';
        controller.setNodesForTesting(<HubNodeInfo>[
          _node(
            remoteNodeId,
            name: 'Mac Studio',
            sessions: <HubRemoteSession>[
              _session(
                'session-1766840123579-21',
                nodeId: remoteNodeId,
                title: 'Timeline Jitter Fix',
              ),
            ],
          ),
        ]);

        // Tool payload only carries raw IDs (e.g., AGY large-output rawInput).
        final knownEntry = _toolEntry(
          id: 'tc-known',
          title: 'MCP Tool polyglot_read_session',
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_read_session',
            'Arguments': <String, Object?>{
              'id': 'session-1766840123579-21',
              'nodeId': remoteNodeId,
            },
          },
          output: 'Saved large output to disk.',
        );

        final resolved = presentHubTranscriptToolCall(
          knownEntry,
          controller: controller,
        )!;
        expect(resolved.portalTarget?.displayTitle, 'Timeline Jitter Fix');
        expect(resolved.portalTarget?.nodeLabel, 'Mac Studio');
        expect(resolved.compactHeaderLine, 'Read · Timeline Jitter Fix');
        expect(resolved.summary, 'Timeline Jitter Fix · @Mac Studio');
        expect(resolved.metadataChips, contains('@Mac Studio'));

        // Explicit custom resolver overrides win cleanly.
        final overridden = presentHubTranscriptToolCall(
          knownEntry,
          sessionTitleResolver: (_) => 'Override Title',
          nodeNameResolver: (_) => 'Override Node',
        )!;
        expect(overridden.portalTarget?.displayTitle, 'Override Title');
        expect(overridden.portalTarget?.nodeLabel, 'Override Node');

        // Unknown concurrent sessions fall back to Wave 0's distinct tail suffix.
        final unknownA = presentHubTranscriptToolCall(
          _toolEntry(
            id: 'tc-unk-a',
            title: 'polyglot_send_to_session',
            rawInput: const <String, Object?>{
              'id': 'session-1766840123579-23',
              'nodeId': 'dev_unknown_abcdef11',
            },
            output: jsonEncode(const <String, Object?>{'ok': true}),
          ),
          controller: controller,
        )!;
        final unknownB = presentHubTranscriptToolCall(
          _toolEntry(
            id: 'tc-unk-b',
            title: 'polyglot_send_to_session',
            rawInput: const <String, Object?>{
              'id': 'session-1766840123579-24',
              'nodeId': 'dev_unknown_abcdef22',
            },
            output: jsonEncode(const <String, Object?>{'ok': true}),
          ),
          controller: controller,
        )!;
        expect(unknownA.portalTarget?.shortLabel, '…579-23');
        expect(unknownB.portalTarget?.shortLabel, '…579-24');
        expect(unknownA.compactHeaderLine, 'Sent · …579-23');
        expect(unknownB.compactHeaderLine, 'Sent · …579-24');
        expect(unknownA.portalTarget?.effectiveNodeLabel, '…cdef11');
        expect(unknownB.portalTarget?.effectiveNodeLabel, '…cdef22');
      },
    );
  });

  group('Universal Cross-Session Return Stack', () {
    test(
      'CrossSessionReturnStack stores typed frames, unwinds by token symmetrically, '
      'and bounds depth to maxDepth',
      () {
        final stack = CrossSessionReturnStack();
        addTearDown(stack.dispose);

        final kbFrame = KnowledgeJumpOrigin(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-kb',
          sessionTitle: 'KB Origin',
          scrollOffset: 120.5,
          entryId: 'e-1',
        );
        expect(kbFrame.sourceKind, CrossSessionJumpKind.knowledgeAnchor);
        expect(kbFrame.sourceNodeId, kLocalPhoneNodeId);
        expect(kbFrame.sourceSessionId, 'sess-kb');
        expect(kbFrame.sourceTitle, 'KB Origin');

        final t1 = stack.allocateJumpToken();
        final t2 = stack.allocateJumpToken();
        expect(t2, greaterThan(t1));

        stack.push(
          CrossSessionJumpFrame(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-a',
            sessionTitle: 'Alpha',
            scrollOffset: 240.0,
            jumpToken: t1,
            sourceKind: CrossSessionJumpKind.sessionPortal,
          ),
        );
        stack.push(
          CrossSessionJumpFrame(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-b',
            sessionTitle: 'Beta',
            scrollOffset: 90.0,
            entryId: 'e-b2',
            jumpToken: t2,
            sourceKind: CrossSessionJumpKind.sessionReference,
          ),
        );
        // Nested same-session jump pushed inside C (no jumpToken).
        stack.push(kbFrame);
        expect(stack.length, 3);
        expect(stack.frames.length, 3);

        // Unwinding route C's token removes both the nested frame and Beta cleanly.
        expect(stack.unwindToToken(t2), isTrue);
        expect(stack.length, 1);
        expect(stack.peek?.sourceSessionId, 'sess-a');
        expect(stack.unwindToToken(t2), isFalse);

        // Depth is bounded to maxDepth.
        for (var i = 0; i < KnowledgeJumpReturnStack.maxDepth + 5; i++) {
          stack.push(
            CrossSessionJumpFrame(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-$i',
              sessionTitle: 'Session $i',
              sourceKind: CrossSessionJumpKind.sessionPortal,
            ),
          );
        }
        expect(stack.length, KnowledgeJumpReturnStack.maxDepth);
        expect(stack.peek?.sourceTitle, 'Session ${KnowledgeJumpReturnStack.maxDepth + 4}');
      },
    );

    testWidgets(
      'Multi-hop A -> B -> C via openMobileSessionPortal resolves live chip titles, '
      'returns cleanly via return pill with preserved scroll offset, and unwinds cleanly on system Back (360x792dp)',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = await _makeController(uiMode: PdaSettings.uiModeStudio);
        addTearDown(controller.dispose);

        controller.setNodesForTesting(<HubNodeInfo>[
          _node(
            kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            sessions: <HubRemoteSession>[
              _session('sess-a', title: 'Alpha Coordinator'),
              _session('sess-b', title: 'Beta Worker'),
              _session('sess-c', title: 'Gamma Reviewer'),
            ],
          ),
        ]);

        // Populate enough entries in A so the timeline is scrollable.
        final alphaEntries = <Map<String, Object?>>[
          for (var i = 0; i < 18; i++)
            wireAssistantEntry(
              id: 'a-msg-$i',
              text: 'Alpha milestone note #$i discussing cross-session hops.',
            ),
          // Raw Session MCP tool call WITHOUT sessionTitle in payload — live
          // resolver must fill in "Beta Worker" on the portal chip!
          <String, Object?>{
            ...wireToolCallEntry(
              id: 'tc-hop-ab-1',
              title: 'polyglot_read_session',
              output: 'Saved large output to disk.',
            ),
            'rawInput': const <String, Object?>{'id': 'sess-b'},
          },
          <String, Object?>{
            ...wireToolCallEntry(
              id: 'tc-hop-ab-2',
              title: 'polyglot_send_to_session',
              output: jsonEncode(const <String, Object?>{'ok': true}),
            ),
            'rawInput': const <String, Object?>{'id': 'sess-b'},
          },
        ];

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-a',
            seq: alphaEntries.length,
            title: 'Alpha Coordinator',
            entries: alphaEntries,
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-b',
            seq: 3,
            title: 'Beta Worker',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'b-msg-1',
                text: 'Inside Beta Worker session.',
              ),
              <String, Object?>{
                ...wireToolCallEntry(
                  id: 'tc-hop-bc-1',
                  title: 'polyglot_read_session',
                  output: 'Saved large output to disk.',
                ),
                'rawInput': const <String, Object?>{'id': 'sess-c'},
              },
              <String, Object?>{
                ...wireToolCallEntry(
                  id: 'tc-hop-bc-2',
                  title: 'polyglot_send_to_session',
                  output: jsonEncode(const <String, Object?>{'ok': true}),
                ),
                'rawInput': const <String, Object?>{'id': 'sess-c'},
              },
            ],
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-c',
            seq: 1,
            title: 'Gamma Reviewer',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'c-msg-1',
                text: 'Inside Gamma Reviewer session.',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-a',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);

        // Live title enrichment surfaces "Beta Worker" on the collapsed group portal chip.
        final abPortalChip = find.byKey(
          const ValueKey<String>('activity-group-portal-tc-hop-ab-1'),
        );
        expect(abPortalChip, findsOneWidget);
        expect(
          find.descendant(of: abPortalChip, matching: find.text('Beta Worker')),
          findsOneWidget,
        );

        // Scroll A slightly upward before hopping, while keeping the portal chip visible.
        final alphaScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        alphaScrollable.position.jumpTo(48.0);
        await tester.pumpAndSettle();
        final capturedAlphaOffset = alphaScrollable.position.pixels;
        expect(capturedAlphaOffset, closeTo(48.0, 1.0));

        // Hop 1: A -> B via Session MCP portal chip.
        await tester.tap(abPortalChip);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Inside Beta Worker session.'), findsOneWidget);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.text('Alpha Coordinator'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.byIcon(Icons.arrow_back_rounded),
          ),
          findsOneWidget,
        );

        // Hop 2: B -> C via openMobileSessionPortal (@session reference kind).
        final betaContext = tester.element(find.text('Inside Beta Worker session.'));
        final openedC = openMobileSessionPortal(
          betaContext,
          target: const PolyglotSessionPortalTarget(sessionId: 'sess-c'),
          sourceKind: CrossSessionJumpKind.sessionReference,
        );
        expect(openedC, isTrue);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Inside Gamma Reviewer session.'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.text('Beta Worker'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );

        // 1-tap return pill on C pops back to B, keeping A on the stack (depth 1).
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Inside Beta Worker session.'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.text('Alpha Coordinator'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.text('2'),
          ),
          findsNothing,
        );

        // 1-tap return pill on B pops back to A, preserving scroll offset and clearing stack.
        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);
        expect(alphaScrollable.position.pixels, closeTo(capturedAlphaOffset, 1.0));
        expect(tester.binding.transientCallbackCount, 0);

        // Now verify System Back unwind symmetry with nested frame on C -> B -> A!
        await tester.tap(abPortalChip);
        await tester.pumpAndSettle();
        final betaCtx2 = tester.element(find.text('Inside Beta Worker session.'));
        expect(
          openMobileSessionPortal(
            betaCtx2,
            target: const PolyglotSessionPortalTarget(sessionId: 'sess-c'),
          ),
          isTrue,
        );
        await tester.pumpAndSettle();

        // Push an extra same-session frame inside C to verify unwindToToken clears it too.
        final gammaJumpCtx = readChatScreenJumpContext(
          tester.element(find.text('Inside Gamma Reviewer session.')),
        );
        expect(gammaJumpCtx, isNotNull);
        gammaJumpCtx!.returnStack.push(
          const KnowledgeJumpOrigin(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-c',
            sessionTitle: 'Gamma Reviewer',
            scrollOffset: 30.0,
          ),
        );
        await tester.pumpAndSettle();
        expect(gammaJumpCtx.returnStack.length, 3);

        // System Back from C -> unwinds C's nested frame + B's hop token cleanly.
        await Navigator.of(
          tester.element(find.text('Inside Gamma Reviewer session.')),
        ).maybePop();
        await tester.pumpAndSettle();
        expect(find.text('Inside Beta Worker session.'), findsOneWidget);
        expect(gammaJumpCtx.returnStack.length, 1);
        expect(
          find.descendant(
            of: find.byType(KnowledgeJumpBreadcrumb),
            matching: find.text('Alpha Coordinator'),
          ),
          findsOneWidget,
        );

        // System Back from B -> unwinds A's hop token cleanly -> zero ghost breadcrumb!
        await Navigator.of(
          tester.element(find.text('Inside Beta Worker session.')),
        ).maybePop();
        await tester.pumpAndSettle();
        expect(gammaJumpCtx.returnStack.isEmpty, isTrue);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);
        expect(tester.takeException(), isNull);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      'KnowledgeJumpBreadcrumb renders compactly with zero overflow and zero idle '
      'tickers at 360x792dp across Light/Dark themes and all CrossSessionJumpKinds',
      (tester) async {
        useNarrowPhoneViewport(tester);

        for (final brightness in const <Brightness>[
          Brightness.light,
          Brightness.dark,
        ]) {
          for (final kind in CrossSessionJumpKind.values) {
            final stack = CrossSessionReturnStack();
            addTearDown(stack.dispose);

            stack.push(
              CrossSessionJumpFrame(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-1',
                sessionTitle: 'First Origin',
                sourceKind: kind,
              ),
            );
            stack.push(
              CrossSessionJumpFrame(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-2',
                sessionTitle:
                    'Extremely Long Multi-Hop Session Title That Must Ellipsize Cleanly On Narrow 360dp Mobile Viewports',
                sourceKind: kind,
              ),
            );

            KnowledgeJumpOrigin? returned;
            await tester.pumpWidget(
              _wrapNarrowApp(
                Builder(
                  builder: (context) {
                    final surface = context.surfaceThemeFor(
                      isRoomMode: false,
                      roomStyle: brightness == Brightness.dark
                          ? RoomStyle.editorialNight
                          : RoomStyle.editorialLight,
                    );
                    return Scaffold(
                      body: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 16,
                        ),
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: KnowledgeJumpBreadcrumb(
                            returnStack: stack,
                            currentSessionId: 'sess-current',
                            surface: surface,
                            isRoomMode: false,
                            onReturnToOrigin: (origin) => returned = origin,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                brightness: brightness,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(tester.binding.transientCallbackCount, 0);

            final box =
                tester.renderObject(find.byType(KnowledgeJumpBreadcrumb))
                    as RenderBox;
            expect(
              box.size.width,
              lessThanOrEqualTo(332.0),
              reason:
                  'Breadcrumb exceeded 332dp max width for ${brightness.name}/${kind.name}',
            );

            await tester.tap(
              find.byKey(
                const ValueKey<String>('knowledge-jump-breadcrumb-back'),
              ),
            );
            await tester.pumpAndSettle();
            expect(returned?.sourceSessionId, 'sess-2');
            expect(returned?.sourceKind, kind);
            expect(stack.length, 1);
          }
        }
      },
    );
  });
}
