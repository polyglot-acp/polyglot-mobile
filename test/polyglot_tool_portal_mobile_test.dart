import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_session_portal.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/wire_fixtures.dart';

HubRemoteTranscriptEntry _toolEntry({
  required String id,
  required String title,
  String? kind = 'execute',
  String status = 'completed',
  String? command,
  String? output,
  List<String> diffFiles = const <String>[],
}) => HubRemoteTranscriptEntry(
  id: id,
  type: kWireToolCall,
  toolCallId: id,
  title: title,
  kind: kind,
  status: status,
  command: command,
  output: output,
  diffFiles: diffFiles,
  timestamp: DateTime.utc(2026, 12, 26, 4, 45),
);

HubRemoteSession _session(
  String id, {
  String nodeId = kLocalPhoneNodeId,
  String title = 'Session',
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

Widget _wrapApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  Size? viewportSize,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
      builder: viewportSize == null
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: viewportSize,
                disableAnimations: true,
              ),
              child: child!,
            ),
      home: home,
    ),
  );
}

Future<PdaController> _makeController({required String uiMode}) async {
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceId: 'dev_mobile_example0001',
        deviceName: 'Test PDA',
        uiMode: uiMode,
        showChainOfThought: uiMode == PdaSettings.uiModeStudio,
      ),
    ),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('TD-004b: Mobile semantic MCP presenter & Room whitelist', () {
    test(
      'presentHubTranscriptToolCall classifies Polyglot MCP families and skips generic tools; '
      'RoomActionWhitelist silences polyglot_set_reasoning_effort',
      () {
        final created = _toolEntry(
          id: 'tc-create',
          title: 'mcp__polyglot_app__polyglot_create_session',
          output: jsonEncode(<String, Object?>{
            'ok': true,
            'nodeId': 'node-desktop-1',
            'nodeName': 'Workstation',
            'session': <String, Object?>{
              'id': 'sess_child_01',
              'title': 'Audit Refactor',
              'agentId': 'claude',
            },
          }),
        );
        final createdPres = presentHubTranscriptToolCall(created)!;
        expect(createdPres.category, PolyglotToolCategory.sessionPortal);
        expect(createdPres.badgeLabel, 'SESSION');
        expect(createdPres.hasNavigablePortal, isTrue);
        expect(createdPres.portalTarget?.sessionId, 'sess_child_01');
        expect(createdPres.portalTarget?.nodeId, 'node-desktop-1');
        expect(createdPres.portalTarget?.displayTitle, 'Audit Refactor');

        final effortOk = _toolEntry(
          id: 'tc-effort-ok',
          title: 'mcp_polyglot_app_polyglot_set_reasoning_effort',
          kind: 'execute',
          output: jsonEncode(<String, Object?>{
            'ok': true,
            'previous': 'high',
            'current': 'low',
            'changed': true,
          }),
        );
        final effortOkPres = presentHubTranscriptToolCall(effortOk)!;
        expect(effortOkPres.category, PolyglotToolCategory.uiControl);
        expect(effortOkPres.badgeLabel, 'CTRL');
        expect(effortOkPres.title, 'Effort · low');
        expect(effortOkPres.isError, isFalse);

        // TD-003 PR #21 R3 follow-up: keep reasoning_effort silent in Room Mode.
        expect(RoomActionWhitelist.classify(effortOk), isNull);
        expect(
          RoomActionWhitelist.classify(
            _toolEntry(id: 'tc-e2', title: 'polyglot_set_reasoning_effort'),
          ),
          isNull,
        );
        expect(
          RoomActionWhitelist.classify(
            _toolEntry(
              id: 'tc-e3',
              title: 'polyglot_set_reasoning_effort',
              status: 'failed',
            ),
          ),
          RoomActionCategory.error,
        );

        final effortRejected = presentHubTranscriptToolCall(
          _toolEntry(
            id: 'tc-effort-reject',
            title: 'polyglot_set_reasoning_effort',
            output: jsonEncode(<String, Object?>{
              'ok': false,
              'reason': 'lower_bound_rejected',
              'current': 'low',
            }),
          ),
        )!;
        expect(effortRejected.isError, isTrue);
        expect(effortRejected.title, contains('Lower-bound rejected'));

        final phonePres = presentHubTranscriptToolCall(
          _toolEntry(
            id: 'tc-phone',
            title: 'pu_screenshot',
            output: jsonEncode(<String, Object?>{'width': 1080, 'height': 2400}),
          ),
        )!;
        expect(phonePres.category, PolyglotToolCategory.deviceControl);
        expect(phonePres.badgeLabel, 'PHONE');
        expect(phonePres.summary, '1080×2400');

        // Shell, diff, and 3rd-party tools return null.
        expect(
          presentHubTranscriptToolCall(
            _toolEntry(id: 's', title: 'run_command', command: 'flutter test'),
          ),
          isNull,
        );
        expect(
          presentHubTranscriptToolCall(
            _toolEntry(
              id: 'e',
              title: 'edit_file',
              kind: 'edit',
              diffFiles: const <String>['lib/a.dart'],
            ),
          ),
          isNull,
        );
        expect(
          presentHubTranscriptToolCall(
            _toolEntry(id: 't3', title: 'mcp__github__list_pull_requests'),
          ),
          isNull,
        );
      },
    );

    test(
      'resolveMobileSessionPortalDestination enforces local, remote, uncached fallback, '
      'self-node normalization, and dead-portal suppression',
      () {
        final nodes = <HubNodeInfo>[
          _node(
            kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            sessions: <HubRemoteSession>[
              _session('sess_local_1', title: 'Local Main'),
              _session('sess_local_2', title: 'Local Worker'),
            ],
          ),
          _node(
            'node-desktop-1',
            name: 'Workstation',
            sessions: <HubRemoteSession>[
              _session(
                'sess_remote_1',
                nodeId: 'node-desktop-1',
                title: 'Desktop Main',
                agentId: 'claude',
              ),
            ],
          ),
          _node(
            'node-desktop-off',
            name: 'Sleeping Laptop',
            online: false,
            sessions: <HubRemoteSession>[
              _session('sess_off_1', nodeId: 'node-desktop-off'),
            ],
          ),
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

        // Local jump + self-node deviceId echo normalization.
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_local_2',
              nodeId: 'dev_mobile_example0001',
            ),
          ),
          (nodeId: kLocalPhoneNodeId, sessionId: 'sess_local_2'),
        );
        // Same-session no-op.
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_local_1',
              nodeId: kLocalPhoneNodeId,
            ),
          ),
          isNull,
        );
        // Connected remote jump via inventory lookup.
        expect(
          resolve(
            const PolyglotSessionPortalTarget(sessionId: 'sess_remote_1'),
          ),
          (nodeId: 'node-desktop-1', sessionId: 'sess_remote_1'),
        );
        // Uncached remote session fallback (explicit node + active remote node).
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_remote_uncached_99',
              nodeId: 'node-desktop-1',
            ),
          ),
          (nodeId: 'node-desktop-1', sessionId: 'sess_remote_uncached_99'),
        );
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_remote_uncached_100',
            ),
            curNode: 'node-desktop-1',
            curSession: 'sess_remote_1',
          ),
          (nodeId: 'node-desktop-1', sessionId: 'sess_remote_uncached_100'),
        );
        // Dead-portal suppression: disconnected Hub, offline node, unknown node, branch-only.
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_remote_1',
              nodeId: 'node-desktop-1',
            ),
            connected: false,
          ),
          isNull,
        );
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_off_1',
              nodeId: 'node-desktop-off',
            ),
          ),
          isNull,
        );
        expect(
          resolve(
            const PolyglotSessionPortalTarget(
              sessionId: 'sess_ghost',
              nodeId: 'node-unknown',
            ),
          ),
          isNull,
        );
        expect(
          resolve(const PolyglotSessionPortalTarget(branchId: 'br_only_1')),
          isNull,
        );
      },
    );
  });

  group('TD-004b: Clickable portal navigation backbone & 360x792 layout gate', () {
    testWidgets(
      'Studio and Room Mode portal chips jump to target session inside ChatScreen '
      'and suppress dead remote portals when disconnected',
      (tester) async {
        final controller = await _makeController(
          uiMode: PdaSettings.uiModeStudio,
        );
        addTearDown(controller.dispose);

        controller.setNodesForTesting(<HubNodeInfo>[
          _node(
            kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            sessions: <HubRemoteSession>[
              _session('sess_parent', title: 'Coordinator'),
              _session('sess_target', title: 'Target Child Session'),
            ],
          ),
          _node(
            'node-desktop-1',
            name: 'Workstation',
            sessions: <HubRemoteSession>[
              _session(
                'sess_remote_dead',
                nodeId: 'node-desktop-1',
                title: 'Disconnected Remote',
                agentId: 'claude',
              ),
            ],
          ),
        ]);

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_parent',
            seq: 2,
            title: 'Coordinator',
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-portal-local',
                title: 'polyglot_create_session',
                output: jsonEncode(<String, Object?>{
                  'ok': true,
                  'session': <String, Object?>{
                    'id': 'sess_target',
                    'title': 'Target Child Session',
                    'agentId': 'agy',
                  },
                }),
              ),
              wireToolCallEntry(
                id: 'tc-portal-dead',
                title: 'polyglot_send_to_session',
                output: jsonEncode(<String, Object?>{
                  'ok': true,
                  'nodeId': 'node-desktop-1',
                  'nodeName': 'Workstation',
                  'sessionId': 'sess_remote_dead',
                  'sessionTitle': 'Disconnected Remote',
                }),
              ),
            ],
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_target',
            seq: 1,
            title: 'Target Child Session',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(
                id: 'a-target-1',
                text: 'Welcome to Target Child Session.',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess_parent',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ActivityStepGroupCard), findsOneWidget);
        await tester.tap(find.text('2 tool calls'));
        await tester.pumpAndSettle();

        expect(find.byType(PolyglotToolBadge), findsNWidgets(2));
        expect(find.text('SESSION'), findsNWidgets(2));

        // Dead remote portal (isConnected == false) stays on sess_parent.
        await tester.tap(
          find.byKey(const ValueKey<String>('tool-row-portal-tc-portal-dead')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Welcome to Target Child Session.'), findsNothing);

        // Live local portal subscribes and navigates cleanly to sess_target.
        await tester.tap(
          find.byKey(const ValueKey<String>('tool-row-portal-tc-portal-local')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Welcome to Target Child Session.'), findsOneWidget);
        expect(
          controller.mirrorStore
              .mirrorFor(kLocalPhoneNodeId, 'sess_target')
              ?.isSubscribed,
          isTrue,
        );

        // Back to Coordinator, switch to Room Mode, and verify Room portal jump.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await controller.setUiMode(PdaSettings.uiModeRoom);
        await tester.pumpAndSettle();

        expect(find.byType(RoomActionStatusPill), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('room-action-pill-tc-portal-local')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PolyglotToolSummaryCard), findsNWidgets(2));

        await tester.tap(
          find
              .byKey(
                const ValueKey<String>(
                  'polyglot-tool-card-portal-polyglot_create_session',
                ),
              )
              .first,
        );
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
            'ok': true,
            'nodeId': 'node-desktop-long',
            'nodeName': 'Studio-Workstation-East-Primary',
            'session': <String, Object?>{
              'id': 'sess_very_long_identifier_0123456789',
              'title':
                  'Very Long Cross-Session Portal Title That Must Ellipsize Cleanly',
              'agentId': 'claude-code-sonnet',
            },
          }),
        );
        final effortRejected = _toolEntry(
          id: 'vp-effort',
          title: 'polyglot_set_reasoning_effort',
          output: jsonEncode(<String, Object?>{
            'ok': false,
            'reason': 'lower_bound_rejected',
            'current': 'low',
          }),
        );
        final phoneEntry = _toolEntry(
          id: 'vp-phone',
          title: 'pu_screenshot',
          output: jsonEncode(<String, Object?>{
            'width': 1080,
            'height': 2400,
            'device': 'Pixel-9-Pro-XL',
          }),
        );

        for (final brightness in const <Brightness>[
          Brightness.light,
          Brightness.dark,
        ]) {
          PolyglotSessionPortalTarget? tapped;
          final roomStyle = brightness == Brightness.dark
              ? RoomStyle.editorialNight
              : RoomStyle.editorialLight;

          await tester.pumpWidget(
            _wrapApp(
              Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TranscriptEntryCard(
                        key: ValueKey<String>('card-portal-${brightness.name}'),
                        entry: portalEntry,
                        showSpeakerHeader: false,
                        onOpenSessionPortal: (t) => tapped = t,
                      ),
                      TranscriptEntryCard(
                        key: ValueKey<String>('card-effort-${brightness.name}'),
                        entry: effortRejected,
                        showSpeakerHeader: false,
                      ),
                      ActivityStepGroupCard(
                        key: ValueKey<String>('group-${brightness.name}'),
                        entries: <HubRemoteTranscriptEntry>[
                          portalEntry,
                          effortRejected,
                          phoneEntry,
                        ],
                        onOpenSessionPortal: (t) => tapped = t,
                      ),
                      RoomActionStatusPill(
                        key: ValueKey<String>('room-${brightness.name}'),
                        entries: <HubRemoteTranscriptEntry>[
                          portalEntry,
                          phoneEntry,
                        ],
                        roomStyle: roomStyle,
                        onOpenSessionPortal: (t) => tapped = t,
                      ),
                    ],
                  ),
                ),
              ),
              brightness: brightness,
              viewportSize: kNarrowPhoneViewport,
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await tester.tap(
            find.byKey(const ValueKey<String>('tool-entry-row-vp-portal')),
          );
          await tester.tap(
            find.byKey(const ValueKey<String>('tool-entry-row-vp-effort')),
          );
          await tester.tap(find.text('3 tool calls'));
          await tester.tap(
            find.byKey(const ValueKey<String>('room-action-pill-vp-portal')),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final roomPortalFinder = find.byKey(
            const ValueKey<String>('room-action-portal-vp-portal'),
          );
          await tester.ensureVisible(roomPortalFinder);
          await tester.pumpAndSettle();
          await tester.tap(roomPortalFinder);
          await tester.pump();
          expect(tapped?.sessionId, 'sess_very_long_identifier_0123456789');

          for (final type in const <Type>[
            TranscriptEntryCard,
            ActivityStepGroupCard,
            RoomActionStatusPill,
          ]) {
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
  });
}
