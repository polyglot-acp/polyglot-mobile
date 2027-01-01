import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';

import '../support/wire_fixtures.dart';
import 'domain_test_helpers.dart';

final class _PassThroughHttpOverrides extends HttpOverrides {}

Future<({int statusCode, String body})> _postJson(
  Uri url, {
  required String authHeader,
  required Map<String, Object?> payload,
}) {
  return HttpOverrides.runWithHttpOverrides(() async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(url);
      req.headers.set(HttpHeaders.authorizationHeader, authHeader);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.write(jsonEncode(payload));
      final resp = await req.close();
      final body = await utf8.decoder.bind(resp).join();
      return (statusCode: resp.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }, _PassThroughHttpOverrides());
}

Map<String, Object?> _decodeToolResultJson(String rpcBody) {
  final rpc = jsonDecode(rpcBody) as Map<String, Object?>;
  final result = rpc['result'] as Map<String, Object?>?;
  final content = result?['content'] as List<Object?>?;
  final first = content?.first as Map<String, Object?>?;
  return jsonDecode((first?['text'] as String?) ?? '{}') as Map<String, Object?>;
}

HubRemoteTranscriptEntry _toolEntry({
  required String id,
  required String title,
  String? kind,
  String status = 'in_progress',
  List<String> diffFiles = const <String>[],
  String? command,
}) {
  return HubRemoteTranscriptEntry(
    id: id,
    type: kWireToolCall,
    title: title,
    kind: kind,
    status: status,
    diffFiles: diffFiles,
    command: command,
    timestamp: DateTime.utc(2026, 12, 24, 10, 0),
  );
}

void main() {
  group('Global UI mode settings & polyglot_set_ui_mode MCP contract', () {
    test('defaults to room, persists round-trip, and migrates legacy homeMode safely', () async {
      expect(const PdaSettings().uiMode, PdaSettings.uiModeRoom);
      expect(
        PdaSettings.fromJson(const <String, Object?>{
          'homeMode': 'studio',
          'sessionUiModes': <String, Object?>{'local-phone::s1': 'room'},
        }).uiMode,
        PdaSettings.uiModeStudio,
      );
      expect(
        PdaSettings.fromJson(const <String, Object?>{
          'uiMode': 'room',
          'homeMode': 'studio',
        }).uiMode,
        PdaSettings.uiModeRoom,
      );
      expect(
        PdaSettings.fromJson(const <String, Object?>{
          'uiMode': 42,
          'homeMode': true,
        }).uiMode,
        PdaSettings.uiModeRoom,
      );

      final store = MemoryPdaSettingsStore();
      final controller = PdaController(
        settingsStore: store,
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);
      expect(controller.isRoomMode, isTrue);

      await controller.setUiMode(PdaSettings.uiModeStudio);
      expect(controller.isStudioMode, isTrue);
      expect(PdaSettings.fromJson(store.current.toJson()).uiMode, PdaSettings.uiModeStudio);
    });

    test('polyglot_set_ui_mode respects 120s manual override unless force=true', () async {
      var now = DateTime.utc(2026, 12, 24, 10, 0);
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        autoReconnect: false,
        enableLocalAcpd: false,
        clock: () => now,
      );
      addTearDown(controller.dispose);
      await controller.init(autoConnect: false);

      final mcpServer = controller.mcpServerForTesting;
      await mcpServer.ensureStarted();
      final url = Uri.parse('http://127.0.0.1:${mcpServer.port}/mcp/s1');
      final auth = 'Bearer ${mcpServer.authToken}';

      final listResp = await _postJson(
        url,
        authHeader: auth,
        payload: const <String, Object?>{'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'},
      );
      final tools = (((jsonDecode(listResp.body) as Map<String, Object?>)['result']
              as Map<String, Object?>)['tools'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(tools.any((t) => t['name'] == 'polyglot_set_ui_mode'), isTrue);

      final toStudio = _decodeToolResultJson(
        (await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'studio'},
            },
          },
        )).body,
      );
      expect(toStudio['applied'], isTrue);
      expect(controller.isStudioMode, isTrue);

      await controller.setUiMode(PdaSettings.uiModeStudio, isManual: true);
      now = now.add(const Duration(seconds: 45));
      final blocked = _decodeToolResultJson(
        (await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 3,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room'},
            },
          },
        )).body,
      );
      expect(blocked['applied'], isFalse);
      expect(blocked['reason'], 'recent_manual_override');
      expect(controller.isStudioMode, isTrue);

      final forced = _decodeToolResultJson(
        (await _postJson(
          url,
          authHeader: auth,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 4,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_set_ui_mode',
              'arguments': <String, Object?>{'mode': 'room', 'force': true},
            },
          },
        )).body,
      );
      expect(forced['applied'], isTrue);
      expect(controller.isRoomMode, isTrue);

      await controller.setUiMode(PdaSettings.uiModeStudio, isManual: true);
      now = now.add(const Duration(seconds: 121));
      final afterWindow = await controller.setUiModeFromMcp(mode: 'room');
      expect(afterWindow['applied'], isTrue);
      expect(controller.isRoomMode, isTrue);

      final invalid = await controller.setUiModeFromMcp(mode: 'invalid');
      expect(invalid['ok'], isFalse);
      expect(invalid['reason'], 'invalid_mode');
    });
  });

  group('RoomActionWhitelist & Room Mode safety invariants', () {
    test('hides read-only & silent UI tools, classifies MCP/colon/space prefixes, and avoids path false positives', () {
      for (final hidden in <HubRemoteTranscriptEntry>[
        _toolEntry(id: 'h1', title: 'read_file', status: 'completed'),
        _toolEntry(id: 'h2', title: 'polyglot_list_sessions', status: 'completed'),
        _toolEntry(id: 'h3', title: 'mcp_polyglot_app_polyglot_set_ui_mode', kind: 'execute', status: 'completed'),
        _toolEntry(id: 'h4', title: 'MCP Tool polyglot_set_ui_mode', kind: 'execute', status: 'completed'),
        _toolEntry(id: 'h5', title: 'Calling polyglot_app/polyglot_set_ui_mode', kind: 'execute', status: 'completed'),
        _toolEntry(id: 'h6', title: 'read_file lib/state/pu_service.dart', kind: 'read', status: 'completed'),
        _toolEntry(id: 'h7', title: 'Read edit_file_dialog.dart', kind: 'read', status: 'completed'),
      ]) {
        expect(RoomActionWhitelist.classify(hidden), isNull, reason: hidden.title);
        expect(RoomActionWhitelist.shouldDisplayInRoomMode(hidden), isFalse, reason: hidden.title);
      }

      expect(RoomActionWhitelist.classify(_toolEntry(id: 'd1', kind: 'read', title: 'mcp__phone_use__pu_screenshot')), RoomActionCategory.device);
      expect(RoomActionWhitelist.classify(_toolEntry(id: 'd2', kind: 'execute', title: 'MCP Tool pu_screenshot')), RoomActionCategory.device);
      expect(RoomActionWhitelist.classify(_toolEntry(id: 'd3', kind: 'execute', title: 'Tool: pu_screenshot')), RoomActionCategory.device);
      expect(RoomActionWhitelist.classify(_toolEntry(id: 'f1', title: 'edit_file: lib/main.dart')), RoomActionCategory.fileMutation);
      expect(RoomActionWhitelist.classify(_toolEntry(id: 's1', title: 'run_command')), RoomActionCategory.shell);
      expect(RoomActionWhitelist.classify(_toolEntry(id: 'g1', title: 'mcp__polyglot_app__polyglot_send_to_session')), RoomActionCategory.delegation);
      expect(RoomActionWhitelist.classify(_toolEntry(id: 'w1', kind: 'read', title: 'read_url_content: https://example.com')), RoomActionCategory.web);

      final viewOnly = RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
        _toolEntry(id: 'p1', kind: 'execute', title: 'MCP Tool pu_screenshot'),
        _toolEntry(id: 'p2', kind: 'execute', title: 'polyglot_set_ui_mode', status: 'completed'),
      ]);
      expect(viewOnly.label, 'Viewing screen…');
      expect(viewOnly.count, 1);

      final interact = RoomActionWhitelist.summarizeGroup(<HubRemoteTranscriptEntry>[
        _toolEntry(id: 'p1', kind: 'execute', title: 'MCP Tool pu_screenshot'),
        _toolEntry(id: 'p2', kind: 'execute', title: 'MCP Tool pu_click'),
      ]);
      expect(interact.label, 'Interacting with screen…');

      final customStyle = RoomStyle.fromPack(
        PdaRoomPackData.tryParseJsonString(
          jsonEncode(<String, Object?>{
            'strings': <String, String>{'room.action.delegation_active': 'Handing off…'},
          }),
        ),
      );
      expect(
        RoomActionWhitelist.summarizeGroup(
          <HubRemoteTranscriptEntry>[_toolEntry(id: 'g2', title: 'invoke_subagent')],
          roomStyle: customStyle,
        ).label,
        'Handing off…',
      );
    });

    testWidgets(
      'Room mode hides quiet tools & thought while ALWAYS keeping pending approvals and failed tools visible, and hot-reloads room_pack without streaming IO',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('domain_room_safety_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final packFile = File(p.join(tmp.path, 'room_pack.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'colors': <String, Object?>{'paperBg': '#0D0C0B'},
              'strings': <String, Object?>{'room.input_placeholder': 'Write quietly…'},
              'ambientWhisper': 'quiet note',
            }),
          );

        var loaderChecks = 0;
        final loader = PdaRoomPackLoader(
          candidateFilesOverride: () async {
            loaderChecks++;
            return <File>[packFile];
          },
        );

        late final LocalAcpdService localAcpd;
        late final PdaController controller;
        await tester.runAsync(() async {
          localAcpd = LocalAcpdService(testEnvelopeSender: (_) async {});
          localAcpd.setMcpServersProvider(
            (
              _, {
              String? branchId,
              bool includePlan = true,
              bool readOnlyBranch = true,
            }) async => const <Map<String, Object?>>[],
          );
          controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(),
            localAcpdService: localAcpd,
            roomPackLoader: loader,
            autoReconnect: false,
          );
          await controller.init(autoConnect: false);
          await controller.refreshRoomPack();
          localAcpd.handleRawEngineEventForTesting(<String, Object?>{
            'v': 1,
            'id': 'snap-room-safety',
            'type': HubMessageType.sessionSnapshot,
            'ts': '2026-12-24T00:10:00Z',
            'nodeId': kLocalPhoneNodeId,
            'payload': <String, Object?>{
              'sessionId': 'sess-room-safety',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-room-safety',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Safety Room',
                'agentId': 'agy',
                'status': 'needsPermission',
              },
              'entries': <Object?>[
                <String, Object?>{'id': 'tc-quiet', 'type': kWireToolCall, 'title': 'quiet_read_file', 'status': 'completed'},
                <String, Object?>{'id': 'tc-run', 'type': kWireToolCall, 'kind': 'run_command', 'title': 'edit_file', 'toolCallId': 'call-edit', 'status': 'in_progress'},
                <String, Object?>{'id': 'tc-appr', 'type': kWireToolCall, 'toolCallId': 'call-perm', 'title': 'Opaque runner step', 'status': 'pending'},
                <String, Object?>{'id': 'tc-fail', 'type': kWireToolCall, 'title': 'deploy_check_failed', 'status': 'failed'},
                <String, Object?>{'id': 'th-1', 'type': kWireThought, 'text': 'Hidden internal thought'},
                <String, Object?>{'id': 'a-1', 'type': kWireAssistantMessage, 'text': 'One check failed.'},
              ],
              'pendingApprovals': <Object?>[
                <String, Object?>{
                  'approvalId': 'appr-1',
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': 'sess-room-safety',
                  'kind': 'permission',
                  'permission': <String, Object?>{
                    'toolCallId': 'call-perm',
                    'toolName': 'run_command',
                    'title': 'Approve shell action',
                    'options': <Object?>[
                      <String, Object?>{'optionId': 'allow_once', 'name': 'Allow once', 'kind': 'allow_once'},
                    ],
                  },
                },
              ],
            },
          });
          // Drain snapshot-triggered single-flight reload in the real async zone.
          await controller.refreshRoomPack();
        });
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          wrapDomainTestApp(ChatScreen(controller: controller, nodeId: kLocalPhoneNodeId, sessionId: 'sess-room-safety')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Room declutter invariants: quiet tools, activity group & thought hidden.
        // In active Room chats, RoomFooterMark takes 0 dp at rest and peeks on bottom overscroll.
        expect(find.text('quiet_read_file'), findsNothing);
        expect(find.byType(ActivityStepGroupCard), findsNothing);
        expect(find.text('Hidden internal thought'), findsNothing);
        expect(find.text('Write quietly…'), findsOneWidget);
        expect(find.text('quiet note'), findsNothing);

        final listRect = tester.getRect(find.byType(ListView));
        final peekOrigin = Offset(listRect.center.dx, listRect.top + 140.0);
        final initialPeek = await tester.startGesture(peekOrigin);
        await initialPeek.moveBy(const Offset(0.0, -30.0));
        await tester.pump();
        await initialPeek.moveBy(const Offset(0.0, -76.0));
        await tester.pump();
        expect(find.text('quiet note'), findsOneWidget);
        await initialPeek.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('quiet note'), findsNothing);

        // SAFETY INVARIANT: pending approval & failed tool stay visible & expandable.
        expect(find.text('Permission Required'), findsOneWidget);
        expect(find.text('Allow once'), findsOneWidget);
        final pill = find.byKey(const ValueKey<String>('room-action-pill-tc-run'));
        expect(pill, findsOneWidget);
        await tester.tap(pill);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Opaque runner step'), findsOneWidget);
        expect(find.text('deploy_check_failed'), findsOneWidget);

        // Streaming text_append must NOT trigger filesystem stat checks.
        // Drain any in-flight single-flight room_pack refresh started during
        // ChatScreen mount/interactions before sampling the baseline count.
        await tester.runAsync(() async {
          await controller.refreshRoomPack();
          await pumpEventQueue();
        });
        await tester.pump();
        final checksBeforeStream = loaderChecks;
        await tester.runAsync(() async {
          localAcpd.handleRawEngineEventForTesting(<String, Object?>{
            'v': 1,
            'id': 'delta-stream',
            'type': HubMessageType.sessionDelta,
            'ts': '2026-12-24T00:10:01Z',
            'nodeId': kLocalPhoneNodeId,
            'payload': <String, Object?>{
              'sessionId': 'sess-room-safety',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'text_append', 'entryId': 'a-1', 'delta': ' Streaming…'},
              ],
            },
          });
          await pumpEventQueue();
        });
        await tester.pump();
        expect(loaderChecks, checksBeforeStream);

        // Tool completion triggers deterministic room_pack hot-reload.
        packFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'colors': <String, Object?>{'paperBg': '#141218'},
            'ambientWhisper': 'after tool completion',
          }),
        );
        packFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 2)));
        await tester.runAsync(() async {
          final reloaded = Completer<void>();
          void onSettingsChanged() {
            if (controller.roomPack?.ambientWhisper == 'after tool completion' &&
                !reloaded.isCompleted) {
              reloaded.complete();
            }
          }
          controller.settingsListenable.addListener(onSettingsChanged);
          try {
            localAcpd.handleRawEngineEventForTesting(<String, Object?>{
              'v': 1,
              'id': 'delta-tool-done',
              'type': HubMessageType.sessionDelta,
              'ts': '2026-12-24T00:10:02Z',
              'nodeId': kLocalPhoneNodeId,
              'payload': <String, Object?>{
                'sessionId': 'sess-room-safety',
                'seq': 3,
                'ops': <Object?>[
                  <String, Object?>{'op': 'tool_call_patch', 'toolCallId': 'call-edit', 'status': 'completed'},
                ],
              },
            });
            await reloaded.future.timeout(const Duration(seconds: 3));
          } finally {
            controller.settingsListenable.removeListener(onSettingsChanged);
          }
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(controller.roomPack?.ambientWhisper, 'after tool completion');
        expect(find.text('after tool completion'), findsNothing);
        final reloadedPeek = await tester.startGesture(peekOrigin);
        await reloadedPeek.moveBy(const Offset(0.0, -30.0));
        await tester.pump();
        await reloadedPeek.moveBy(const Offset(0.0, -76.0));
        await tester.pump();
        expect(find.text('after tool completion'), findsOneWidget);
        await reloadedPeek.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          const Color(0xFF141218),
        );
      },
    );
  });
}
