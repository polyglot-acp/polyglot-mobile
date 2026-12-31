import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_result.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_session_portal.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/fake_mcp_delegate.dart';
import 'support/wire_fixtures.dart';

final class _PassthroughHttpOverrides extends HttpOverrides {}

HubRemoteTranscriptEntry _toolEntry({
  required String id,
  required String title,
  String type = kWireToolCall,
  String? kind = 'execute',
  String status = 'completed',
  String? command,
  String? output,
  Object? rawInput,
  List<String> diffFiles = const <String>[],
}) => HubRemoteTranscriptEntry(
  id: id, type: type, toolCallId: id, title: title, kind: kind,
  status: status, command: command, output: output, rawInput: rawInput,
  diffFiles: diffFiles,
  timestamp: DateTime.utc(2026, 12, 26, 4, 45),
);

HubRemoteSession _session(
  String id, {
  String nodeId = kLocalPhoneNodeId,
  String title = 'Session',
  String agentId = 'agy',
}) => HubRemoteSession(
  id: id, nodeId: nodeId, title: title, agentId: agentId, status: 'idle',
);

HubNodeInfo _node(
  String nodeId, {
  required String name,
  String kind = 'desktop',
  bool online = true,
  List<HubRemoteSession> sessions = const <HubRemoteSession>[],
}) => HubNodeInfo(
  nodeId: nodeId, name: name, kind: kind, online: online, sessions: sessions,
);

Widget _wrapApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  Size? viewportSize,
}) => PolyglotWindowScope(
  isWindowFocused: true, glowEnabled: false,
  fileIconThemeId: 'catppuccin', accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
    builder: viewportSize == null
        ? null
        : (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: viewportSize, disableAnimations: true,
            ),
            child: child!,
          ),
    home: home,
  ),
);

Future<PdaController> _makeController({required String uiMode}) async {
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceId: 'dev_mobile_example0001',
        deviceName: 'Test PDA',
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
  group('TD-004b: Mobile adapter, Room whitelist & portal routing', () {
    test(
      'presentHubTranscriptToolCall guards non-tool entries/commands/diffs; '
      'RoomActionWhitelist silences reasoning_effort and lifts semantic MCP errors',
      () {
        expect(
          presentHubTranscriptToolCall(_toolEntry(
            id: 'non-tc', type: kWireAssistantMessage, title: 'polyglot_create_session',
          )),
          isNull,
        );
        expect(
          presentHubTranscriptToolCall(_toolEntry(
            id: 'cmd', title: 'polyglot_create_session', command: 'echo hi',
          )),
          isNull,
        );
        expect(
          presentHubTranscriptToolCall(_toolEntry(
            id: 'diff', title: 'polyglot_create_session', diffFiles: const <String>['lib/a.dart'],
          )),
          isNull,
        );

        final created = presentHubTranscriptToolCall(_toolEntry(
          id: 'tc-create',
          title: 'mcp__polyglot_app__polyglot_create_session',
          output: jsonEncode(<String, Object?>{
            'ok': true,
            'nodeId': 'node-desktop-1',
            'session': <String, Object?>{'id': 'sess_child_01', 'title': 'Audit Refactor'},
          }),
        ))!;
        expect(created.badgeLabel, 'SESSION');
        expect(created.hasNavigablePortal, isTrue);
        expect(created.portalTarget?.sessionId, 'sess_child_01');

        // TD-003 PR #21 R3: silence polyglot_set_reasoning_effort in Room Mode
        // unless ACP itself failed.
        expect(
          RoomActionWhitelist.classify(_toolEntry(
            id: 'tc-e1', title: 'mcp_polyglot_app_polyglot_set_reasoning_effort',
          )),
          isNull,
        );
        expect(
          RoomActionWhitelist.classify(_toolEntry(
            id: 'tc-e2', title: 'polyglot_set_reasoning_effort',
          )),
          isNull,
        );
        expect(
          RoomActionWhitelist.classify(_toolEntry(
            id: 'tc-e3', title: 'polyglot_set_reasoning_effort', status: 'failed',
          )),
          RoomActionCategory.error,
        );

        // R2: Whitelisted Room Mode MCP call with status='completed' and semantic
        // {"ok": false} surfaces as RoomActionCategory.error in summarizeGroup.
        final summary = RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
          _toolEntry(
            id: 'tc-sem-err',
            title: 'polyglot_send_to_session',
            status: 'completed',
            output: jsonEncode(<String, Object?>{
              'ok': false, 'error': 'Target session not found',
            }),
          ),
        ]);
        expect(summary.category, RoomActionCategory.error);
        expect(summary.isError, isTrue);
        expect(summary.label, 'Action failed');
      },
    );

    test(
      'resolveMobileSessionPortalDestination enforces local, remote, uncached fallback, '
      'self-node normalization, and dead-portal suppression',
      () {
        final nodes = <HubNodeInfo>[
          _node(kLocalPhoneNodeId, name: kLocalPhoneNodeName, kind: 'local', sessions: <HubRemoteSession>[
            _session('sess_local_1', title: 'Local Main'),
            _session('sess_local_2', title: 'Local Worker'),
          ]),
          _node('node-desktop-1', name: 'Workstation', sessions: <HubRemoteSession>[
            _session('sess_remote_1', nodeId: 'node-desktop-1', agentId: 'claude'),
          ]),
          _node('node-desktop-off', name: 'Sleeping Laptop', online: false, sessions: <HubRemoteSession>[
            _session('sess_off_1', nodeId: 'node-desktop-off'),
          ]),
        ];

        MobileSessionPortalDestination? resolve(
          PolyglotSessionPortalTarget target, {
          String curNode = kLocalPhoneNodeId,
          String curSession = 'sess_local_1',
          bool connected = true,
        }) => resolveMobileSessionPortalDestination(
          target: target,
          currentNodeId: curNode,
          currentSessionId: curSession,
          nodes: nodes,
          isRemoteConnected: connected,
          localDeviceNodeId: 'dev_mobile_example0001',
        );

        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_local_2', nodeId: 'dev_mobile_example0001')),
          (nodeId: kLocalPhoneNodeId, sessionId: 'sess_local_2'),
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_local_1', nodeId: kLocalPhoneNodeId)),
          isNull,
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_remote_1')),
          (nodeId: 'node-desktop-1', sessionId: 'sess_remote_1'),
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_remote_uncached_99', nodeId: 'node-desktop-1')),
          (nodeId: 'node-desktop-1', sessionId: 'sess_remote_uncached_99'),
        );
        expect(
          resolve(
            const PolyglotSessionPortalTarget(sessionId: 'sess_remote_uncached_100'),
            curNode: 'node-desktop-1', curSession: 'sess_remote_1',
          ),
          (nodeId: 'node-desktop-1', sessionId: 'sess_remote_uncached_100'),
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_remote_1', nodeId: 'node-desktop-1'), connected: false),
          isNull,
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_off_1', nodeId: 'node-desktop-off')),
          isNull,
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(sessionId: 'sess_ghost', nodeId: 'node-unknown')),
          isNull,
        );
        expect(resolve(const PolyglotSessionPortalTarget(branchId: 'br_only_1')), isNull);
      },
    );
  });

  group('TD-004b: Clickable portal navigation backbone & 360x792 layout gate', () {
    testWidgets(
      'Collapsed Studio group & Room pill surface live portal without dead-portal '
      'shadowing and jump cleanly to target ChatScreen',
      (tester) async {
        final controller = await _makeController(uiMode: PdaSettings.uiModeStudio);
        addTearDown(controller.dispose);

        controller.setNodesForTesting(<HubNodeInfo>[
          _node(kLocalPhoneNodeId, name: kLocalPhoneNodeName, kind: 'local', sessions: <HubRemoteSession>[
            _session('sess_parent', title: 'Coordinator'),
            _session('sess_target', title: 'Target Child Session'),
          ]),
          _node('node-desktop-1', name: 'Workstation', sessions: <HubRemoteSession>[
            _session('sess_remote_dead', nodeId: 'node-desktop-1', agentId: 'claude'),
          ]),
        ]);

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId, sessionId: 'sess_parent', seq: 2, title: 'Coordinator',
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-portal-local',
                title: 'polyglot_create_session',
                output: jsonEncode(<String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{'id': 'sess_target', 'title': 'Target Child Session'},
                }),
              ),
              wireToolCallEntry(
                id: 'tc-portal-dead',
                title: 'polyglot_send_to_session',
                output: jsonEncode(<String, Object?>{
                  'ok': true, 'nodeId': 'node-desktop-1', 'nodeName': 'Workstation',
                  'sessionId': 'sess_remote_dead', 'sessionTitle': 'Disconnected Remote',
                }),
              ),
            ],
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId, sessionId: 'sess_target', seq: 1, title: 'Target Child Session',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'a-target-1', text: 'Welcome to Target Child Session.'),
            ],
          ),
        );

        await tester.pumpWidget(_wrapApp(ChatScreen(
          controller: controller, nodeId: kLocalPhoneNodeId, sessionId: 'sess_parent',
        )));
        await tester.pumpAndSettle();

        // R1: Collapsed Studio ActivityStepGroupCard skips dead tc-portal-dead
        // and surfaces the live sess_target portal chip directly.
        expect(find.byType(ActivityStepGroupCard), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('activity-group-portal-tc-portal-local')));
        await tester.pumpAndSettle();
        expect(find.text('Welcome to Target Child Session.'), findsOneWidget);
        expect(controller.mirrorStore.mirrorFor(kLocalPhoneNodeId, 'sess_target')?.isSubscribed, isTrue);

        // Return to parent via system back, expand Studio group: dead remote portal chip is suppressed.
        await Navigator.of(tester.element(find.byType(ChatScreen))).maybePop();
        await tester.pumpAndSettle();
        await tester.tap(find.text('2 tool calls'));
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotToolBadge), findsNWidgets(2));
        expect(find.byKey(const ValueKey<String>('tool-row-portal-tc-portal-dead')), findsNothing);
        expect(find.byKey(const ValueKey<String>('tool-row-portal-tc-portal-local')), findsOneWidget);

        // Switch to Room Mode: collapsed pill surfaces live portal directly.
        await controller.setUiMode(PdaSettings.uiModeRoom);
        await tester.pumpAndSettle();
        expect(find.byType(RoomActionStatusPill), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('room-action-portal-tc-portal-local')));
        await tester.pumpAndSettle();
        expect(find.text('Welcome to Target Child Session.'), findsOneWidget);
      },
    );

    testWidgets(
      '360x792 narrow viewport renders semantic badges, portals, and expanded cards '
      'with zero overflow in both Light and Dark themes',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final portalEntry = _toolEntry(
          id: 'vp-portal',
          title: 'polyglot_create_session',
          output: jsonEncode(<String, Object?>{
            'ok': true, 'nodeId': 'node-desktop-long', 'nodeName': 'Studio-Workstation-East-Primary',
            'session': <String, Object?>{
              'id': 'sess_very_long_identifier_0123456789',
              'title': 'Very Long Cross-Session Portal Title That Must Ellipsize Cleanly',
              'agentId': 'claude-code-sonnet',
            },
          }),
        );
        final effortRejected = _toolEntry(
          id: 'vp-effort',
          title: 'polyglot_set_reasoning_effort',
          output: jsonEncode(<String, Object?>{
            'ok': false, 'reason': 'lower_bound_rejected', 'current': 'low',
          }),
        );
        final phoneEntry = _toolEntry(
          id: 'vp-phone',
          title: 'pu_screenshot',
          output: jsonEncode(<String, Object?>{'width': 1080, 'height': 2400, 'device': 'Pixel-9-Pro-XL'}),
        );

        for (final brightness in const <Brightness>[Brightness.light, Brightness.dark]) {
          PolyglotSessionPortalTarget? tapped;
          final roomStyle = brightness == Brightness.dark
              ? RoomStyle.editorialNight
              : RoomStyle.editorialLight;

          await tester.pumpWidget(_wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TranscriptEntryCard(
                      key: ValueKey<String>('card-portal-${brightness.name}'),
                      entry: portalEntry, showSpeakerHeader: false,
                      onOpenSessionPortal: (t) => tapped = t,
                    ),
                    TranscriptEntryCard(
                      key: ValueKey<String>('card-effort-${brightness.name}'),
                      entry: effortRejected, showSpeakerHeader: false,
                    ),
                    ActivityStepGroupCard(
                      key: ValueKey<String>('group-${brightness.name}'),
                      entries: <HubRemoteTranscriptEntry>[portalEntry, effortRejected, phoneEntry],
                      onOpenSessionPortal: (t) => tapped = t,
                    ),
                    RoomActionStatusPill(
                      key: ValueKey<String>('room-${brightness.name}'),
                      entries: <HubRemoteTranscriptEntry>[portalEntry, phoneEntry],
                      roomStyle: roomStyle,
                      onOpenSessionPortal: (t) => tapped = t,
                    ),
                  ],
                ),
              ),
            ),
            brightness: brightness,
            viewportSize: kNarrowPhoneViewport,
          ));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await tester.tap(find.byKey(const ValueKey<String>('tool-entry-row-vp-portal')));
          await tester.tap(find.byKey(const ValueKey<String>('tool-entry-row-vp-effort')));
          await tester.tap(find.text('3 tool calls'));
          await tester.tap(find.byKey(const ValueKey<String>('room-action-pill-vp-portal')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final roomPortalFinder = find.byKey(const ValueKey<String>('room-action-portal-vp-portal'));
          await tester.ensureVisible(roomPortalFinder);
          await tester.pumpAndSettle();
          await tester.tap(roomPortalFinder);
          await tester.pump();
          expect(tapped?.sessionId, 'sess_very_long_identifier_0123456789');

          for (final type in const <Type>[TranscriptEntryCard, ActivityStepGroupCard, RoomActionStatusPill]) {
            for (final element in find.byType(type).evaluate()) {
              final box = element.renderObject! as RenderBox;
              expect(
                box.size.width,
                lessThanOrEqualTo(kNarrowPhoneViewport.width),
                reason: '$type exceeded 360dp width in ${brightness.name}',
              );
            }
          }
        }
      },
    );

    testWidgets(
      'empty semantic tool shell does not duplicate PolyglotToolSummaryCard when expanded inside ActivityStepGroupCard',
      (tester) async {
        useNarrowPhoneViewport(tester);

        final bareShellWithOutput = _toolEntry(
          id: 'tc-bare-read',
          title: 'MCP Tool polyglot_read_session',
          output:
              'The output was large and was saved to: file:///tmp/large_output.txt',
        );
        final bareShellEmpty = _toolEntry(
          id: 'tc-bare-empty',
          title: 'MCP Tool polyglot_read_session',
        );

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: ActivityStepGroupCard(
                  entries: <HubRemoteTranscriptEntry>[
                    bareShellWithOutput,
                    bareShellEmpty,
                  ],
                ),
              ),
            ),
            viewportSize: kNarrowPhoneViewport,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('2 tool calls'));
        await tester.pumpAndSettle();

        // Expanding bareShellWithOutput reveals only the raw output block, never
        // a duplicate empty "Read session" PolyglotToolSummaryCard.
        await tester.tap(
          find.byKey(const ValueKey<String>('tool-entry-row-tc-bare-read')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotToolSummaryCard), findsNothing);
        expect(find.textContaining('saved to: file:///tmp/large_output.txt'), findsOneWidget);

        // bareShellEmpty has no output/summary/portal and stays unexpandable.
        await tester.tap(
          find.byKey(const ValueKey<String>('tool-entry-row-tc-bare-empty')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotToolSummaryCard), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'local phone session calling remote desktop create/send/read on uncached session '
      'echoes nodeId/nodeName so portal resolves to (dev_..., session-...) and is clickable',
      (tester) async {
        const remoteNodeId = 'dev_b037f6bd8293772c';
        const remoteNodeName = 'Desktop Rig';
        const brandNewSessionId = 'session-brand-new-uncached-7';

        // 1. Call real PdaMcpServer while remote desktop returns bare JSON without nodeId/nodeName
        //    and brandNewSessionId is NOT yet in remoteNode.sessions cache.
        final nodes = <HubNodeInfo>[
          _node(
            kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            sessions: <HubRemoteSession>[
              _session('sess_phone_main', title: 'Phone Main'),
            ],
          ),
          _node(
            remoteNodeId,
            name: remoteNodeName,
            sessions: const <HubRemoteSession>[], // uncached!
          ),
        ];

        final mcpDelegate = FakeMcpDelegate(allNodes: nodes)
          ..remoteMcpHandler = (nodeId, toolName, args, callerSid) async {
            return PdaMcpToolResult.ok(const <String, Object?>{
              'ok': true,
              'session': <String, Object?>{
                'id': brandNewSessionId,
                'title': 'Remote Uncached Job',
              },
            });
          };
        final mcpServer = PdaMcpServer(delegate: mcpDelegate);
        await tester.runAsync(mcpServer.ensureStarted);
        addTearDown(() => tester.runAsync(mcpServer.close));

        Future<String> callRemoteMcpRawText(String toolName) async {
          final text = await tester.runAsync<String>(() async {
            return HttpOverrides.runWithHttpOverrides(() async {
              final http = HttpClient();
              try {
                final req = await http.postUrl(
                  Uri.parse('http://127.0.0.1:${mcpServer.port}/mcp'),
                );
                req.headers.set(
                  HttpHeaders.authorizationHeader,
                  'Bearer ${mcpServer.authTokenForTesting}',
                );
                req.headers.contentType = ContentType.json;
                req.write(
                  jsonEncode(<String, Object?>{
                    'jsonrpc': '2.0',
                    'id': 1,
                    'method': 'tools/call',
                    'params': <String, Object?>{
                      'name': toolName,
                      'arguments': <String, Object?>{
                        'nodeId': remoteNodeId,
                        'id': brandNewSessionId,
                        'prompt': 'status?',
                      },
                    },
                  }),
                );
                final resp = await req.close();
                final raw = await utf8.decoder.bind(resp).join();
                final rpc = (jsonDecode(raw) as Map<Object?, Object?>)
                    .cast<String, Object?>();
                final content =
                    ((rpc['result']! as Map<Object?, Object?>)['content']!
                            as List<Object?>)
                        .first!
                        as Map<Object?, Object?>;
                return content['text']! as String;
              } finally {
                http.close(force: true);
              }
            }, _PassthroughHttpOverrides());
          });
          return text!;
        }

        // 2. Verify all 3 session tools resolve cleanly to (remoteNodeId, brandNewSessionId)
        //    from inside a local phone session (android-local) even with empty remote cache.
        late HubRemoteTranscriptEntry createEntry;
        for (final tool in const <String>[
          'polyglot_create_session',
          'polyglot_send_to_session',
          'polyglot_read_session',
        ]) {
          final echoedJson = await callRemoteMcpRawText(tool);
          final entry = _toolEntry(
            id: 'tc-$tool',
            title: 'mcp__polyglot_app__$tool',
            output: echoedJson,
          );
          if (tool == 'polyglot_create_session') createEntry = entry;

          final pres = presentHubTranscriptToolCall(entry);
          expect(pres, isNotNull, reason: tool);
          expect(pres!.hasNavigablePortal, isTrue, reason: tool);
          expect(pres.portalTarget?.nodeId, remoteNodeId, reason: tool);
          expect(pres.portalTarget?.sessionId, brandNewSessionId, reason: tool);
          expect(pres.metadataChips, contains('@$remoteNodeName'), reason: tool);

          final dest = resolveMobileSessionPortalDestination(
            target: pres.portalTarget!,
            currentNodeId: kLocalPhoneNodeId,
            currentSessionId: 'sess_phone_main',
            nodes: nodes,
            isRemoteConnected: true,
          );
          expect(dest, (nodeId: remoteNodeId, sessionId: brandNewSessionId), reason: tool);
        }

        // 3. Render in narrow 360x792 ActivityStepGroupCard and tap the clickable portal pill!
        useNarrowPhoneViewport(tester);
        PolyglotSessionPortalTarget? tapped;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: ActivityStepGroupCard(
                  entries: <HubRemoteTranscriptEntry>[createEntry],
                  onOpenSessionPortal: (target) {
                    if (resolveMobileSessionPortalDestination(
                          target: target,
                          currentNodeId: kLocalPhoneNodeId,
                          currentSessionId: 'sess_phone_main',
                          nodes: nodes,
                          isRemoteConnected: true,
                        ) !=
                        null) {
                      tapped = target;
                    }
                  },
                ),
              ),
            ),
            viewportSize: kNarrowPhoneViewport,
          ),
        );
        await tester.pumpAndSettle();

        final portalChip = find.byKey(
          const ValueKey<String>(
            'activity-group-portal-tc-polyglot_create_session',
          ),
        );
        expect(portalChip, findsOneWidget);
        await tester.tap(portalChip);
        await tester.pumpAndSettle();

        expect(tapped?.nodeId, remoteNodeId);
        expect(tapped?.sessionId, brandNewSessionId);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'presentHubTranscriptToolCall recovers clickable session portal from bounded '
      'entry.rawInput (AGY call_mcp_tool wrapper) when output is saved to disk',
      () {
        const remoteNodeId = 'dev_b037f6bd8293772c';
        const targetSessionId = 'session-large-output-42';
        final entry = _toolEntry(
          id: 'tc-large-read',
          title: 'MCP Tool polyglot_read_session',
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_read_session',
            'Arguments': <String, Object?>{
              'id': targetSessionId,
              'nodeId': remoteNodeId,
            },
          },
          output:
              'The output was large and was saved to: file:///tmp/large_output.txt',
        );

        final pres = presentHubTranscriptToolCall(entry);
        expect(pres, isNotNull);
        expect(pres!.hasNavigablePortal, isTrue);
        expect(pres.portalTarget?.sessionId, targetSessionId);
        expect(pres.portalTarget?.nodeId, remoteNodeId);

        final nodes = <HubNodeInfo>[
          _node(
            kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            sessions: <HubRemoteSession>[
              _session('sess_phone_main', title: 'Phone Main'),
            ],
          ),
          _node(remoteNodeId, name: 'Desktop Rig'),
        ];
        final dest = resolveMobileSessionPortalDestination(
          target: pres.portalTarget!,
          currentNodeId: kLocalPhoneNodeId,
          currentSessionId: 'sess_phone_main',
          nodes: nodes,
          isRemoteConnected: true,
        );
        expect(dest, (nodeId: remoteNodeId, sessionId: targetSessionId));
      },
    );

    test(
      'PdaSessionMirrorStore tool_call_patch propagates rawInput and preserves it '
      'across subsequent completion patches omitting rawInput',
      () async {
        final controller = await _makeController(uiMode: PdaSettings.uiModeStudio);
        addTearDown(controller.dispose);

        const rawInput = <String, Object?>{
          'ServerName': 'polyglot_app',
          'ToolName': 'polyglot_read_session',
          'Arguments': <String, Object?>{
            'id': 'session-mirrored-99',
            'nodeId': 'dev_b037f6bd8293772c',
          },
        };

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_parent',
            seq: 1,
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-patch-1',
                title: 'MCP Tool polyglot_read_session',
                status: 'in_progress',
              ),
            ],
          ),
        );

        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_parent',
            seq: 2,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'entryId': 'tc-patch-1',
                'toolCallId': 'tc-patch-1',
                'rawInput': rawInput,
              },
            ],
          ),
        );

        // Completion patch omits rawInput and sets AGY large-output file notice.
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_parent',
            seq: 3,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'entryId': 'tc-patch-1',
                'toolCallId': 'tc-patch-1',
                'status': 'completed',
                'rawOutput':
                    'The output was large and was saved to: file:///tmp/big.json',
              },
            ],
          ),
        );

        final mirrored = controller.mirrorStore
            .mirrorFor(kLocalPhoneNodeId, 'sess_parent')!
            .entries
            .single;
        expect(mirrored.status, 'completed');
        expect(mirrored.rawInput, rawInput);
        expect(
          mirrored.output,
          'The output was large and was saved to: file:///tmp/big.json',
        );

        final pres = presentHubTranscriptToolCall(mirrored);
        expect(pres?.hasNavigablePortal, isTrue);
        expect(pres?.portalTarget?.sessionId, 'session-mirrored-99');
        expect(pres?.portalTarget?.nodeId, 'dev_b037f6bd8293772c');
      },
    );
  });
}
