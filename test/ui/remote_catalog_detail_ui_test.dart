import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_remote_catalog_state.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/approval_sheet_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/async_test_helpers.dart';
import '../support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

final class _CatalogDetailTestHubServer {
  late final HttpServer server;
  WebSocket? activeSocket;
  final List<HubEnvelope> received = <HubEnvelope>[];
  final TestSignal receivedSignal = TestSignal();
  bool _closed = false;
  int detailRequestCount = 0;
  String shellStdoutPayload = 'ok: rendered shell output v1\n';
  String shellDetailTag = 'sh-v1';

  static const String nodeId = 'node-ui-catalog-1';
  static const String sessionId = 'sess-ui-catalog-1';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handleRequest);
  }

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> _handleRequest(HttpRequest req) async {
    if (req.uri.path == '/v1/nodes') {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'nodes': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': nodeId,
                'name': 'Remote Workstation',
                'kind': 'desktop',
                'platform': 'linux',
                'arch': 'x86_64',
                'online': true,
                'agents': const <Map<String, Object?>>[],
                'sessions': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': sessionId,
                    'nodeId': nodeId,
                    'title': 'ADR 0007 Mobile UI Session',
                    'agentId': 'agy',
                    'status': 'running',
                    'workspacePath': '/workspace/demo',
                  },
                ],
              },
            ],
          }),
        );
      await req.response.close();
      return;
    }

    if (req.uri.path == '/v1/ws') {
      final ws = await WebSocketTransformer.upgrade(req);
      activeSocket = ws;
      ws.listen((raw) {
        if (_closed || raw is! String) return;
        final env = HubEnvelope.fromJson(
          (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>(),
        );
        received.add(env);
        _onEnvelope(ws, env);
        receivedSignal.emit();
      });
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _send(WebSocket ws, HubEnvelope env) {
    if (_closed) return;
    ws.add(jsonEncode(env.toJson()));
  }

  SessionEntryDetailResult buildDetailResult(DetailTarget target) {
    detailRequestCount++;
    final entryTarget = target as EntryDetailTarget;
    final items = entryTarget.entryId == 'sh-1'
        ? <DetailPageItem>[
            ShellStdoutDetailItem(
              partIndex: 0,
              partGeneration: 'g1',
              replaced: false,
              data: shellStdoutPayload,
              slice: TextByteSlice.fullByteLength(
                utf8.encode(shellStdoutPayload).length,
              ),
            ),
          ]
        : <DetailPageItem>[
            ThoughtDetailItem(
              partIndex: 0,
              partGeneration: 'g1',
              replaced: false,
              text: 'On-demand thought details loaded.',
              slice: TextByteSlice.fullByteLength(
                utf8.encode('On-demand thought details loaded.').length,
              ),
            ),
          ];
    return SessionEntryDetailResult(
      sessionId: sessionId,
      target: entryTarget,
      detailTag: entryTarget.entryId == 'sh-1' ? shellDetailTag : 'th-v1',
      notModified: false,
      resetToStart: false,
      items: items,
      hasMore: false,
      nextCursor: null,
    );
  }

  void _onEnvelope(WebSocket ws, HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.sessionSubscribe:
        _send(
          ws,
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 1,
            title: 'ADR 0007 Mobile UI Session',
            status: 'running',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u-1', seq: 1, text: 'Inspect remote build'),
              wireCatalogThoughtEntry(
                id: 'th-stream',
                seq: 2,
                isStreaming: true,
                detailByteSize: 64,
                detailTag: 'th-v1',
              ),
              wireCatalogLocalShellEntry(
                id: 'sh-1',
                seq: 3,
                command: 'flutter test',
                exitCode: 0,
                isRunning: false,
                details: const <Map<String, Object?>>[
                  <String, Object?>{
                    'kind': 'shell_stdout',
                    'byteSize': 29,
                    'count': 1,
                  },
                ],
                detailTag: shellDetailTag,
              ),
            ],
          ),
        );
      case HubMessageType.sessionEntryDetailGet:
        final req = SessionEntryDetailGetRequest.fromJson(env.payload);
        _send(
          ws,
          HubEnvelope(
            type: HubMessageType.sessionEntryDetailResult,
            nodeId: nodeId,
            correlationId: env.id,
            payload: buildDetailResult(req.target).toJson(),
          ),
        );
      default:
        break;
    }
  }

  Future<void> close() async {
    _closed = true;
    try {
      await activeSocket?.close();
    } catch (_) {}
    await server.close(force: true);
    receivedSignal.dispose();
  }
}

Widget _wrapApp(Widget child, {Brightness brightness = Brightness.dark}) =>
    PolyglotWindowScope(
      isWindowFocused: false,
      glowEnabled: false,
      fileIconThemeId: 'catppuccin',
      accentId: 'supernova',
      child: MaterialApp(
        theme: buildPolyglotTheme(
          brightness: brightness,
          accentId: 'supernova',
        ),
        home: Scaffold(body: child),
      ),
    );

void main() {
  group('ADR 0007 Mobile UI on-demand catalog/detail behavior', () {
    testWidgets(
      'remote streaming thought starts collapsed (0 detail fetches); tapping shell loads detail; disconnect + resync keeps rendered body visible with Retry banner on 360x792',
      (tester) async {
        useNarrowPhoneViewport(tester);
        await HttpOverrides.runWithHttpOverrides(() async {
          final hub = _CatalogDetailTestHubServer();
          await tester.runAsync(hub.start);
          addTearDown(() => tester.runAsync(hub.close));

          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              PdaSettings(
                serverUrl: hub.baseUrl,
                token: 'tok-ui-test',
                deviceId: 'dev-mobile-ui',
                deviceName: 'Mobile Lab',
                uiMode: PdaSettings.uiModeStudio,
              ),
            ),
            autoReconnect: false,
            enableLocalAcpd: false,
            remoteEntryDetailFetcherOverride: ({
              required nodeId,
              required sessionId,
              required target,
              kinds,
              cursor,
              ifNoneMatchTag,
              cancelToken,
            }) async => hub.buildDetailResult(target),
          );
          addTearDown(controller.dispose);

          await tester.runAsync(() async {
            await controller.init(autoConnect: false);
            await controller.connect();
            await waitForListenable(
              controller,
              () => controller.isConnected,
              reason: 'controller did not connect to test hub',
            );
            controller.subscribeSession(
              _CatalogDetailTestHubServer.nodeId,
              _CatalogDetailTestHubServer.sessionId,
              trigger: HubSubscribeTrigger.manual,
            );
            await waitForListenable(
              controller,
              () =>
                  controller
                      .mirrorFor(
                        _CatalogDetailTestHubServer.nodeId,
                        _CatalogDetailTestHubServer.sessionId,
                      )
                      ?.entries
                      .length ==
                  3,
              reason: 'remote catalog snapshot did not arrive',
            );
          });

          await tester.pumpWidget(
            _wrapApp(
              ChatScreen(
                controller: controller,
                nodeId: _CatalogDetailTestHubServer.nodeId,
                sessionId: _CatalogDetailTestHubServer.sessionId,
              ),
            ),
          );
          await tester.pump();

          // Remote streaming thought MUST start collapsed -> 0 detail requests!
          expect(hub.detailRequestCount, 0);
          expect(find.text('On-demand thought details loaded.'), findsNothing);
          expect(find.text('! \$ flutter test'), findsOneWidget);

          // Tap shell card -> triggers on-demand detail fetch & renders stdout.
          await tester.tap(find.text('! \$ flutter test'));
          await tester.pump();
          expect(hub.detailRequestCount, 1);
          expect(
            controller
                .mirrorFor(
                  _CatalogDetailTestHubServer.nodeId,
                  _CatalogDetailTestHubServer.sessionId,
                )
                ?.entries[2]
                .stdout,
            'ok: rendered shell output v1\n',
          );
          expect(
            find.textContaining('ok: rendered shell output v1'),
            findsOneWidget,
          );

          // Disconnect + reconnect + snapshot resync with new detailTag:
          // MUST NOT blank rendered output; MUST show stale banner + Retry, 0 auto fetches.
          hub.shellDetailTag = 'sh-v2';
          hub.shellStdoutPayload = 'ok: rendered shell output v2\n';
          await tester.runAsync(() async {
            await hub.activeSocket?.close(
              WebSocketStatus.goingAway,
              'simulated disconnect',
            );
            await waitForListenable(
              controller,
              () => !controller.isConnected,
              reason: 'controller did not observe WebSocket disconnect',
            );
          });
          await tester.pump();

          expect(
            find.textContaining('ok: rendered shell output v1'),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('remote-detail-stale-sh-1')),
            findsOneWidget,
          );
          expect(hub.detailRequestCount, 1);

          // Reconnect + snapshot resync -> still 0 automatic detail fetches;
          // user taps Retry -> loads v2.
          await tester.runAsync(() async {
            await controller.connect(preserveMirrors: true);
            await waitForListenable(
              controller,
              () => controller.isConnected,
              reason: 'controller did not reconnect',
            );
            controller.subscribeSession(
              _CatalogDetailTestHubServer.nodeId,
              _CatalogDetailTestHubServer.sessionId,
              trigger: HubSubscribeTrigger.manual,
            );
            await waitForListenable(
              controller,
              () =>
                  controller.mirrorStore
                      .catalogOverlayFor(
                        _CatalogDetailTestHubServer.nodeId,
                        _CatalogDetailTestHubServer.sessionId,
                      )
                      ?.entryMeta('sh-1')
                      ?.detailTag ==
                  'sh-v2',
              reason: 'resynced snapshot with sh-v2 detailTag did not arrive',
            );
          });
          await tester.pump();
          expect(hub.detailRequestCount, 1);
          expect(
            find.textContaining('ok: rendered shell output v1'),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('remote-detail-stale-sh-1')),
            findsOneWidget,
          );

          await tester.tap(
            find.byKey(const ValueKey<String>('remote-detail-retry-sh-1')),
          );
          await tester.pump();
          expect(hub.detailRequestCount, 2);
          expect(
            controller
                .mirrorFor(
                  _CatalogDetailTestHubServer.nodeId,
                  _CatalogDetailTestHubServer.sessionId,
                )
                ?.entries[2]
                .stdout,
            'ok: rendered shell output v2\n',
          );
          expect(
            find.textContaining('ok: rendered shell output v2'),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('remote-detail-stale-sh-1')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        }, _DirectHttpOverrides());
      },
    );

    testWidgets(
      'local Studio streaming thought still auto-expands without regression',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(uiMode: PdaSettings.uiModeStudio),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-local-thought',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-local-thought',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Local Session',
                'agentId': 'agy',
                'status': 'running',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'th-local-stream',
                  'type': 'thought',
                  'text': 'Local streaming thought stays auto-expanded.',
                  'isStreaming': true,
                  'timestamp': '2026-12-30T00:00:00Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-local-thought',
            ),
          ),
        );
        await tester.pump();

        expect(
          find.text('Local streaming thought stays auto-expanded.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    for (final brightness in const <Brightness>[
      Brightness.dark,
      Brightness.light,
    ]) {
      testWidgets(
        'oversized ApprovalSheetCard (${brightness.name}, 360x792) shows partial banner + Load more while Allow Always / Allow Once / Cancel stay immediately clickable',
        (tester) async {
          useNarrowPhoneViewport(tester);
          HubApprovalOutcome? decided;
          var loadMoreTaps = 0;

          final req = HubRemoteApprovalRequest(
            approvalId: 'appr-oversize-1',
            nodeId: 'node-remote-1',
            sessionId: 'sess-1',
            kind: 'permission',
            receivedAt: DateTime.utc(2026, 12, 30),
            permission: const HubRemotePendingPermission(
              toolName: 'apply_patch',
              title: 'Apply large multi-file refactor',
              commandPreview: 'git apply huge.patch',
              options: <HubRemotePermissionOption>[
                HubRemotePermissionOption(
                  optionId: 'allow_always',
                  name: 'Allow Always',
                  kind: 'allow_always',
                ),
                HubRemotePermissionOption(
                  optionId: 'allow_once',
                  name: 'Allow once',
                  kind: 'allow_once',
                ),
                HubRemotePermissionOption(
                  optionId: 'reject_once',
                  name: 'Reject',
                  kind: 'reject_once',
                ),
              ],
            ),
          );

          const detail = PdaRemoteApprovalDetailState(
            approvalId: 'appr-oversize-1',
            commandPreview: 'git apply huge.patch',
            changedFiles: <ToolFileChangeSummary>[
              ToolFileChangeSummary(
                path: 'lib/state/pda_remote_detail_manager.dart',
                addedLines: 400,
                removedLines: 12,
                isDeleted: false,
              ),
            ],
            loadedText: '@@ -1,4 +1,40 @@\n+first page preview chunk',
            hasMoreDetail: true,
          );

          await tester.pumpWidget(
            _wrapApp(
              Align(
                alignment: Alignment.bottomCenter,
                child: ApprovalSheetCard(
                  request: req,
                  detailState: detail,
                  onLoadMoreDetail: () => loadMoreTaps++,
                  onDecide: (outcome) => decided = outcome,
                ),
              ),
              brightness: brightness,
            ),
          );
          await tester.pump();

          expect(
            find.byKey(
              const ValueKey<String>('approval-inline-detail-appr-oversize-1'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey<String>('approval-partial-banner-appr-oversize-1'),
            ),
            findsOneWidget,
          );
          expect(find.text('Content partially shown'), findsOneWidget);

          await tester.tap(
            find.byKey(
              const ValueKey<String>('approval-load-more-appr-oversize-1'),
            ),
          );
          await tester.pump();
          expect(loadMoreTaps, 1);

          // Approve is immediately clickable without waiting for remaining pages.
          await tester.tap(find.text('Allow Always'));
          await tester.pump();
          expect(decided?.optionId, 'allow_always');
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
