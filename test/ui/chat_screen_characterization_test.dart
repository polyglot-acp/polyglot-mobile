import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/ui/chat/chat_session_host_scope.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/knowledge/knowledge_jump_breadcrumb.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_session_portal.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/async_test_helpers.dart';
import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

final class _DirectHttpOverrides extends HttpOverrides {}

final class _MinimalRemoteHubServer {
  late final HttpServer server;
  final List<WebSocket> _sockets = <WebSocket>[];

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/v1/nodes') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(const <String, Object?>{'nodes': <Object?>[]}));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/v1/ws') {
        final ws = await WebSocketTransformer.upgrade(req);
        _sockets.add(ws);
        ws.listen((_) {});
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
  }

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> close() async {
    for (final ws in _sockets) {
      await ws.close();
    }
    await server.close(force: true);
  }
}

final class _FakeAttachmentPicker implements PdaAttachmentPicker {
  PdaAttachmentPickResult filesResult = const PdaAttachmentPickResult();

  @override
  Future<PdaAttachmentPickResult> pickImages({String? stagingDir}) async =>
      const PdaAttachmentPickResult();

  @override
  Future<PdaAttachmentPickResult> capturePhoto({String? stagingDir}) async =>
      const PdaAttachmentPickResult();

  @override
  Future<PdaAttachmentPickResult> pickFiles({String? stagingDir}) async =>
      filesResult;
}

const List<Map<String, Object?>> _kModeConfigOptions = <Map<String, Object?>>[
  <String, Object?>{
    'id': 'mode',
    'name': 'Permission',
    'category': 'mode',
    'currentValue': 'default',
    'options': <Map<String, Object?>>[
      <String, Object?>{
        'value': 'default',
        'name': 'Ask Permissions',
        'description': 'Prompt before risky tool calls',
      },
      <String, Object?>{
        'value': 'bypass-permissions',
        'name': 'Bypass Permissions',
        'description': 'Auto-approve all permission requests in this session',
      },
    ],
  },
];

const Map<String, Object?> _kSampleRoomPack = <String, Object?>{
  'ambientWhisper': 'quiet midnight tea',
  'footerStrokes': <Object?>[
    <String, Object?>{
      'd': 'M 4 12 L 16 4 L 28 12',
      'color': '#CFA97C',
      'smooth': true,
    },
  ],
};

Widget _wrapNarrowChatApp(
  Widget home, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(
      brightness: brightness,
      accentId: 'supernova',
    ).copyWith(platform: TargetPlatform.android),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        size: kNarrowPhoneViewport,
        padding: const EdgeInsets.only(top: 44, bottom: 24),
        viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        disableAnimations: disableAnimations,
      ),
      child: child!,
    ),
    home: home,
  ),
);

HubEnvelope _snapshotWithConfig({
  required String nodeId,
  required String sessionId,
  required String title,
  List<Map<String, Object?>> entries = const <Map<String, Object?>>[],
}) => HubEnvelope(
  type: HubMessageType.sessionSnapshot,
  nodeId: nodeId,
  payload: <String, Object?>{
    'sessionId': sessionId,
    'seq': entries.length + 1,
    'totalEntryCount': entries.length,
    'hasMoreBefore': false,
    'nextBeforeCursor': null,
    'pendingApprovalIds': const <String>[],
    'header': <String, Object?>{
      'id': sessionId,
      'nodeId': nodeId,
      'title': title,
      'agentId': 'demo-acp',
      'status': 'idle',
      'workspacePath': '/tmp/polyglot-mobile',
      'configOptions': _kModeConfigOptions,
    },
    'entries': entries,
  },
);

Future<
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
>
_createLocalRig({
  String uiMode = PdaSettings.uiModeStudio,
  Map<String, Object?>? roomPackJson,
}) async {
  final dir = Directory.systemTemp.createTempSync('chat_char_local_');
  final packDir = Directory(p.join(dir.path, 'pack'))..createSync();
  if (roomPackJson != null) {
    File(
      p.join(packDir.path, 'room_pack.json'),
    ).writeAsStringSync(jsonEncode(roomPackJson));
  }
  final roomPackLoader = PdaRoomPackLoader(
    runtimeHomeDirProvider: () => null,
    supportDirProvider: () async => packDir,
  );
  await roomPackLoader.reloadIfChanged();

  const localNode = HubNodeInfo(
    nodeId: kLocalPhoneNodeId,
    name: kLocalPhoneNodeName,
    kind: 'local',
    platform: 'android',
    arch: 'aarch64',
    online: true,
    agents: <HubRemoteAgent>[
      HubRemoteAgent(
        id: 'demo-acp',
        name: 'Demo ACP',
        installed: true,
        authStatus: 'signed_in',
      ),
    ],
    sessions: <HubRemoteSession>[
      HubRemoteSession(
        id: 'sess-example-a',
        nodeId: kLocalPhoneNodeId,
        title: 'Example Alpha',
        agentId: 'demo-acp',
        status: 'idle',
      ),
      HubRemoteSession(
        id: 'sess-example-b',
        nodeId: kLocalPhoneNodeId,
        title: 'Example Beta',
        agentId: 'demo-acp',
        status: 'idle',
      ),
    ],
  );
  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode: localNode,
    defaultSessionId: 'sess-example-a',
  );
  final bridge = FakeVoiceAudioBridge();
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceId: 'dev_example_01',
        deviceName: 'Test Phone',
        uiMode: uiMode,
        spatialWorkspaceEnabled: true,
      ),
    ),
    localAcpdService: harness.service,
    voiceStore: PdaVoiceStore(directoryProvider: () async => dir),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    roomPackLoader: roomPackLoader,
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  return (dir: dir, harness: harness, bridge: bridge, controller: controller);
}

Future<void> _startHandsFreeVoiceRecording(
  WidgetTester tester, {
  bool onRim = false,
}) async {
  final island = find.byKey(const ValueKey<String>('solo-composer-island'));
  expect(island, findsOneWidget);
  final rect = tester.getRect(island);
  final startPoint = onRim
      ? Offset(rect.center.dx, rect.top + 4.0)
      : rect.center;
  final gesture = await tester.startGesture(startPoint);
  await tester.pump(const Duration(milliseconds: 210));
  await gesture.moveBy(const Offset(0, -80));
  await tester.pump();
  await gesture.up();
  await tester.pump();
  expect(
    find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
    findsOneWidget,
  );
}

Future<void> _triggerDeferredBypassConfigWrite(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey<String>('chat-top-arc-dial')));
  await tester.pumpAndSettle();
  final bypassTile = find.byKey(
    const ValueKey<String>('settings-bypass-flip-tile'),
  );
  expect(bypassTile, findsOneWidget);
  await tester.tap(bypassTile);
  // Stay well inside the 260ms deferDispatch window so the timer is still live.
  await tester.pump(const Duration(milliseconds: 20));
}

void main() {
  group('1 · Lifecycle cleanup symmetry (didUpdateWidget vs dispose)', () {
    testWidgets(
      'didUpdateWidget session switch flushes deferred config to old session and cancels active voice recording',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = (await tester.runAsync(_createLocalRig))!;
        addTearDown(() {
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) rig.dir.deleteSync(recursive: true);
        });

        rig.controller.mirrorStore.handleSessionSnapshot(
          _snapshotWithConfig(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-example-a',
            title: 'Example Alpha',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'a1', text: 'Alpha greeting.'),
            ],
          ),
        );
        rig.controller.mirrorStore.handleSessionSnapshot(
          _snapshotWithConfig(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-example-b',
            title: 'Example Beta',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'b1', text: 'Beta greeting.'),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-example-a',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Lock an active voice capture first, then arm the 260ms deferred
        // config write right before switching sessions so flush is guaranteed
        // to originate synchronously from didUpdateWidget.
        await _startHandsFreeVoiceRecording(tester);
        expect(rig.bridge.startRecordingCalls, 1);

        await _triggerDeferredBypassConfigWrite(tester);
        expect(
          rig.harness.sent.where((e) => e.type == HubMessageType.sessionConfigSet),
          isEmpty,
        );

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-example-b',
            ),
          ),
        );
        await tester.pump();

        final flushedConfigs = rig.harness.sent
            .where((e) => e.type == HubMessageType.sessionConfigSet)
            .toList();
        expect(flushedConfigs, hasLength(1));
        expect(flushedConfigs.single.payload['sessionId'], 'sess-example-a');
        expect(flushedConfigs.single.payload['configId'], 'mode');
        expect(flushedConfigs.single.payload['value'], 'bypass-permissions');
        expect(rig.bridge.cancelRecordingCalls, 1);
        expect(rig.bridge.stopAudioCalls, greaterThanOrEqualTo(1));
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
        expect(find.text('Beta greeting.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'dispose flushes deferred config write and cancels active voice recording symmetrically',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = (await tester.runAsync(_createLocalRig))!;
        addTearDown(() {
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) rig.dir.deleteSync(recursive: true);
        });

        rig.controller.mirrorStore.handleSessionSnapshot(
          _snapshotWithConfig(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-example-a',
            title: 'Example Alpha',
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-example-a',
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _startHandsFreeVoiceRecording(tester);
        expect(rig.bridge.startRecordingCalls, 1);

        await _triggerDeferredBypassConfigWrite(tester);
        expect(
          rig.harness.sent.where((e) => e.type == HubMessageType.sessionConfigSet),
          isEmpty,
        );

        // Dispose ChatScreen immediately before the 260ms timer expires.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        final flushed = rig.harness.sent
            .where((e) => e.type == HubMessageType.sessionConfigSet)
            .toList();
        expect(flushed, hasLength(1));
        expect(flushed.single.payload['sessionId'], 'sess-example-a');
        expect(flushed.single.payload['value'], 'bypass-permissions');
        expect(rig.bridge.cancelRecordingCalls, 1);
        expect(rig.bridge.stopAudioCalls, greaterThanOrEqualTo(1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'remote didUpdateWidget invokes leaveSession (cancelling in-flight detail pull) and cancels active voice',
      (tester) async {
        await HttpOverrides.runWithHttpOverrides(() async {
          useNarrowPhoneViewport(tester);
          const remoteNodeId = 'node-example-remote';
          final hub = _MinimalRemoteHubServer();
          await tester.runAsync(hub.start);
          final bridge = FakeVoiceAudioBridge();
          final detailStarted = Completer<void>();
          final detailCompleter = Completer<SessionEntryDetailResult>();
          HubRelayCancellationToken? detailCancelToken;

          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              PdaSettings(
                serverUrl: hub.baseUrl,
                token: 'pgt_example0001',
                deviceId: 'dev_example_01',
                deviceName: 'Test Phone',
              ),
            ),
            voiceAudioBridge: bridge,
            voiceSecretStore: MemoryPdaVoiceSecretStore(),
            remoteEntryDetailFetcherOverride: ({
              required nodeId,
              required sessionId,
              required target,
              kinds,
              cursor,
              ifNoneMatchTag,
              cancelToken,
            }) {
              detailCancelToken = cancelToken;
              if (!detailStarted.isCompleted) detailStarted.complete();
              return detailCompleter.future;
            },
            autoReconnect: false,
            enableLocalAcpd: false,
          );
          await tester.runAsync(() async {
            await controller.init(autoConnect: false);
            await controller.connect();
            await waitForListenable(
              controller,
              () => controller.isConnected,
              reason: 'controller did not connect to stub hub',
            );
          });
          addTearDown(() async {
            if (!detailCompleter.isCompleted) {
              detailCompleter.completeError(const HubRelayCancelledException());
            }
            controller.dispose();
            bridge.dispose();
            await hub.close();
          });

          controller.mirrorStore.handleSessionSnapshot(
            _snapshotWithConfig(
              nodeId: remoteNodeId,
              sessionId: 'sess-remote-a',
              title: 'Remote Alpha',
              entries: <Map<String, Object?>>[
                wireCatalogThoughtEntry(id: 'th-1', detailByteSize: 128),
              ],
            ),
          );
          controller.mirrorStore.handleSessionSnapshot(
            _snapshotWithConfig(
              nodeId: remoteNodeId,
              sessionId: 'sess-remote-b',
              title: 'Remote Beta',
            ),
          );

          await tester.pumpWidget(
            _wrapNarrowChatApp(
              ChatScreen(
                controller: controller,
                nodeId: remoteNodeId,
                sessionId: 'sess-remote-a',
              ),
            ),
          );
          await tester.pumpAndSettle();

          unawaited(
            controller.requestEntryDetail(
              nodeId: remoteNodeId,
              sessionId: 'sess-remote-a',
              entryId: 'th-1',
            ),
          );
          await tester.runAsync(() => detailStarted.future);
          expect(detailCancelToken, isNotNull);
          expect(detailCancelToken!.isCancelled, isFalse);

          await _startHandsFreeVoiceRecording(tester);
          expect(bridge.startRecordingCalls, 1);

          // Switch to another remote session -> triggers didUpdateWidget cleanup.
          await tester.pumpWidget(
            _wrapNarrowChatApp(
              ChatScreen(
                controller: controller,
                nodeId: remoteNodeId,
                sessionId: 'sess-remote-b',
              ),
            ),
          );
          await tester.pump();

          expect(detailCancelToken!.isCancelled, isTrue);
          expect(bridge.cancelRecordingCalls, 1);
          expect(bridge.stopAudioCalls, greaterThanOrEqualTo(1));
          expect(tester.takeException(), isNull);
        }, _DirectHttpOverrides());
      },
    );

    testWidgets(
      'remote dispose cancels in-flight attachment upload (aborting transfer), cancels voice, and invokes leaveSession',
      (tester) async {
        await HttpOverrides.runWithHttpOverrides(() async {
          useNarrowPhoneViewport(tester);
          const remoteNodeId = 'node-example-remote';
          final hub = _MinimalRemoteHubServer();
          await tester.runAsync(hub.start);
          final tempDir = Directory.systemTemp.createTempSync('chat_char_att_');
          final sampleFile = File(p.join(tempDir.path, 'spec.pdf'))
            ..writeAsBytesSync(<int>[37, 80, 68, 70, 45, 49, 46, 55]);

          final bridge = FakeVoiceAudioBridge();
          final uploadStarted = Completer<void>();
          final uploadCompleter = Completer<HubFileTransferResultFile>();
          final detailStarted = Completer<void>();
          final detailCompleter = Completer<SessionEntryDetailResult>();
          HubRelayCancellationToken? uploadCancelToken;
          HubRelayCancellationToken? detailCancelToken;
          final abortedTransfers = <String>[];

          final picker = _FakeAttachmentPicker()
            ..filesResult = PdaAttachmentPickResult(
              items: <PdaPendingAttachment>[
                PdaPendingAttachment(
                  id: 'att-dispose-1',
                  kind: 'file',
                  displayName: 'spec.pdf',
                  mimeType: 'application/pdf',
                  byteSize: 8,
                  localPath: sampleFile.path,
                ),
              ],
            );

          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(
              PdaSettings(
                serverUrl: hub.baseUrl,
                token: 'pgt_example0001',
                deviceId: 'dev_example_01',
                deviceName: 'Test Phone',
              ),
            ),
            attachmentPicker: picker,
            voiceAudioBridge: bridge,
            voiceSecretStore: MemoryPdaVoiceSecretStore(),
            fileBytesReaderOverride: (path) async =>
                File(path).readAsBytesSync(),
            remoteFileUploaderOverride: ({
              required filename,
              required bytes,
              mimeType,
              transferId,
              onProgress,
              cancelToken,
            }) {
              uploadCancelToken = cancelToken;
              onProgress?.call(40);
              if (!uploadStarted.isCompleted) uploadStarted.complete();
              return uploadCompleter.future;
            },
            remoteFileAborterOverride: (transferId, {reason}) async {
              abortedTransfers.add('$transferId:${reason ?? ''}');
            },
            remoteEntryDetailFetcherOverride: ({
              required nodeId,
              required sessionId,
              required target,
              kinds,
              cursor,
              ifNoneMatchTag,
              cancelToken,
            }) {
              detailCancelToken = cancelToken;
              if (!detailStarted.isCompleted) detailStarted.complete();
              return detailCompleter.future;
            },
            autoReconnect: false,
            enableLocalAcpd: false,
          );
          await tester.runAsync(() async {
            await controller.init(autoConnect: false);
            await controller.connect();
            await waitForListenable(
              controller,
              () => controller.isConnected,
              reason: 'controller did not connect to stub hub',
            );
          });
          addTearDown(() async {
            if (!uploadCompleter.isCompleted) {
              uploadCompleter.completeError(const HubRelayCancelledException());
            }
            if (!detailCompleter.isCompleted) {
              detailCompleter.completeError(const HubRelayCancelledException());
            }
            controller.dispose();
            bridge.dispose();
            await hub.close();
            if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
          });

          controller.mirrorStore.handleSessionSnapshot(
            _snapshotWithConfig(
              nodeId: remoteNodeId,
              sessionId: 'sess-remote-a',
              title: 'Remote Alpha',
              entries: <Map<String, Object?>>[
                wireCatalogThoughtEntry(id: 'th-dispose', detailByteSize: 128),
              ],
            ),
          );

          await tester.pumpWidget(
            _wrapNarrowChatApp(
              ChatScreen(
                controller: controller,
                nodeId: remoteNodeId,
                sessionId: 'sess-remote-a',
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Start in-flight remote entry detail pull.
          unawaited(
            controller.requestEntryDetail(
              nodeId: remoteNodeId,
              sessionId: 'sess-remote-a',
              entryId: 'th-dispose',
            ),
          );
          await tester.runAsync(() => detailStarted.future);
          expect(detailCancelToken?.isCancelled, isFalse);

          // Trigger in-flight remote attachment upload via composer attach shard.
          await tester.drag(
            find.byKey(const ValueKey<String>('solo-composer-island')),
            const Offset(-90, 0),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('attach-shard-files')),
          );
          await tester.runAsync(() => uploadStarted.future);
          await tester.pump(const Duration(milliseconds: 350));
          expect(uploadCancelToken?.isCancelled, isFalse);

          // Start hands-free voice recording as well (via top rim since an
          // attachment is staged in the composer).
          await _startHandsFreeVoiceRecording(tester, onRim: true);
          expect(bridge.startRecordingCalls, 1);

          // Dispose ChatScreen -> must cancel upload, abort remote transfer,
          // cancel voice capture, and invoke leaveSession.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();

          expect(uploadCancelToken!.isCancelled, isTrue);
          expect(abortedTransfers, hasLength(1));
          expect(abortedTransfers.single, contains('chat_screen_disposed'));
          expect(detailCancelToken!.isCancelled, isTrue);
          expect(bridge.cancelRecordingCalls, 1);
          expect(bridge.stopAudioCalls, greaterThanOrEqualTo(1));
          expect(tester.takeException(), isNull);
        }, _DirectHttpOverrides());
      },
    );
  });

  group('2 · 360x792 narrow viewport & 120Hz zero-timeline-rebuild guard', () {
    testWidgets(
      'draft typing, settings overlay toggle, and Room overscroll peek incur zero overflow and debugTimelineBuildCount == 0',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = (await tester.runAsync(
          () => _createLocalRig(
            uiMode: PdaSettings.uiModeRoom,
            roomPackJson: _kSampleRoomPack,
          ),
        ))!;
        addTearDown(() {
          rig.controller.dispose();
          rig.bridge.dispose();
          rig.harness.dispose();
          if (rig.dir.existsSync()) rig.dir.deleteSync(recursive: true);
        });

        rig.controller.mirrorStore.handleSessionSnapshot(
          _snapshotWithConfig(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-example-a',
            title: 'Quiet Room Session',
            entries: <Map<String, Object?>>[
              wireUserEntry(id: 'u1', text: 'Evening check-in.'),
              wireAssistantEntry(
                id: 'a1',
                text: 'Timeline should stay frozen during composer & overlays.',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatScreen(
              controller: rig.controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-example-a',
            ),
            brightness: Brightness.light,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Focus composer once so its resting dock height settles, then assert
        // zero timeline rebuilds across single-line draft edits.
        final textField = find.byType(TextField);
        expect(textField, findsOneWidget);
        await tester.tap(textField);
        await tester.pumpAndSettle();
        ChatScreen.debugTimelineBuildCount = 0;

        // 1. Draft typing must NOT rebuild the memoized timeline viewport.
        await tester.enterText(textField, 'Hello');
        await tester.pump();
        await tester.enterText(textField, 'Hello Room');
        await tester.pump();
        expect(ChatScreen.debugTimelineBuildCount, 0);
        expect(tester.takeException(), isNull);

        // Unfocus before overlay toggles so dock height settles cleanly, then
        // re-zero the counter for overlay & Room Peek 120Hz guards.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        ChatScreen.debugTimelineBuildCount = 0;

        // 2. Opening & closing the SETTINGS constellation overlay must NOT
        //    rebuild the memoized timeline viewport.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('chat-settings-constellation-overlay'),
          ),
          findsOneWidget,
        );
        expect(ChatScreen.debugTimelineBuildCount, 0);
        expect(tester.takeException(), isNull);

        await tester.tapAt(const Offset(18.0, 760.0));
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('chat-settings-constellation-overlay'),
          ),
          findsNothing,
        );
        expect(ChatScreen.debugTimelineBuildCount, 0);

        // 3. Room bottom overscroll whisper peek reveals & retracts cleanly
        //    with zero timeline rebuilds and zero lingering idle tickers.
        final listFinder = find.byType(ListView);
        expect(listFinder, findsOneWidget);
        final peekGesture = await tester.startGesture(
          tester.getCenter(listFinder),
        );
        await peekGesture.moveBy(const Offset(0.0, -30.0));
        await tester.pump();
        await peekGesture.moveBy(const Offset(0.0, -70.0));
        await tester.pump();

        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsOneWidget,
        );
        expect(find.byType(RoomFooterMark), findsOneWidget);
        expect(ChatScreen.debugTimelineBuildCount, 0);

        await peekGesture.up();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('room-whisper-peek-band')),
          findsNothing,
        );
        expect(ChatScreen.debugTimelineBuildCount, 0);
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('3 · ChatSessionHostScope portal jump & return-stack restoration', () {
    testWidgets(
      'standalone ChatSessionHostScope decouples portal resolution, route creation, and origin restoration without ChatScreen ancestor',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              deviceId: 'dev_example_01',
              deviceName: 'Test Phone',
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await tester.runAsync(() => controller.init(autoConnect: false));
        final returnStack = KnowledgeJumpReturnStack();
        addTearDown(() {
          returnStack.dispose();
          controller.dispose();
        });

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-origin',
                nodeId: kLocalPhoneNodeId,
                title: 'Origin Host',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-dest',
                nodeId: kLocalPhoneNodeId,
                title: 'Destination Host',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);

        String? builtDestNode;
        String? builtDestSession;
        double? restoredOffset;
        String? restoredEntryId;
        PdaController? resolvedController;

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatSessionHostScope(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-origin',
              jumpReturnStack: returnStack,
              readJumpContext: () => (
                returnStack: returnStack,
                scrollOffset: 164.0,
              ),
              restoreJumpOrigin: ({scrollOffset, entryId}) {
                restoredOffset = scrollOffset;
                restoredEntryId = entryId;
              },
              buildSessionRoute: ({
                required controller,
                required nodeId,
                required sessionId,
                jumpReturnStack,
              }) {
                builtDestNode = nodeId;
                builtDestSession = sessionId;
                return MaterialPageRoute<void>(
                  builder: (routeContext) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        key: const ValueKey<String>('dest-back-button'),
                        onPressed: () => Navigator.of(routeContext).pop(),
                        child: Text('Routed:$sessionId'),
                      ),
                    ),
                  ),
                );
              },
              child: Scaffold(
                body: Builder(
                  builder: (hostContext) {
                    resolvedController = resolveHostChatController(hostContext);
                    return ElevatedButton(
                      key: const ValueKey<String>('host-portal-trigger'),
                      onPressed: () {
                        openMobileSessionPortal(
                          hostContext,
                          target: const PolyglotSessionPortalTarget(
                            sessionId: 'sess-dest',
                          ),
                          sourceScrollOffset: 164.0,
                          sourceEntryId: 'entry-origin-42',
                        );
                      },
                      child: const Text('Jump'),
                    );
                  },
                ),
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(identical(resolvedController, controller), isTrue);

        await tester.tap(
          find.byKey(const ValueKey<String>('host-portal-trigger')),
        );
        await tester.pumpAndSettle();

        expect(builtDestNode, kLocalPhoneNodeId);
        expect(builtDestSession, 'sess-dest');
        expect(find.text('Routed:sess-dest'), findsOneWidget);
        expect(returnStack.length, 1);
        expect(returnStack.peek?.sessionId, 'sess-origin');
        expect(returnStack.peek?.scrollOffset, closeTo(164.0, 0.01));
        expect(returnStack.peek?.entryId, 'entry-origin-42');

        // Pop destination route -> unwinds return stack and restores origin.
        await tester.tap(find.byKey(const ValueKey<String>('dest-back-button')));
        await tester.pumpAndSettle();

        expect(returnStack.isEmpty, isTrue);
        expect(restoredOffset, closeTo(164.0, 0.01));
        expect(restoredEntryId, 'entry-origin-42');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ChatScreen wires ChatSessionHostScope end-to-end so portal jump restores exact prior scroll offset on return',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'pgt_example0001',
              deviceId: 'dev_example_01',
              deviceName: 'Test Phone',
              uiMode: PdaSettings.uiModeStudio,
            ),
          ),
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await tester.runAsync(() => controller.init(autoConnect: false));
        addTearDown(controller.dispose);

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-alpha',
                nodeId: kLocalPhoneNodeId,
                title: 'Alpha Thread',
                agentId: 'demo-acp',
                status: 'idle',
              ),
              HubRemoteSession(
                id: 'sess-beta',
                nodeId: kLocalPhoneNodeId,
                title: 'Beta Thread',
                agentId: 'demo-acp',
                status: 'idle',
              ),
            ],
          ),
        ]);

        controller.mirrorStore.handleSessionSnapshot(
          _snapshotWithConfig(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-alpha',
            title: 'Alpha Thread',
            entries: <Map<String, Object?>>[
              for (var i = 0; i < 24; i++)
                wireAssistantEntry(
                  id: 'alpha-msg-$i',
                  text: 'Alpha scrollable paragraph #$i for scroll restoration.',
                ),
            ],
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          _snapshotWithConfig(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-beta',
            title: 'Beta Thread',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'beta-msg-1', text: 'Arrived in Beta.'),
            ],
          ),
        );

        await tester.pumpWidget(
          _wrapNarrowChatApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-alpha',
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();

        final alphaScrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        alphaScrollable.position.jumpTo(120.0);
        await tester.pumpAndSettle();
        final savedOffset = alphaScrollable.position.pixels;
        expect(savedOffset, closeTo(120.0, 1.0));

        // Verify ChatSessionHostScope is present inside ChatScreen subtree and
        // reports the live scroll offset before jumping.
        final hostContext = tester.element(find.byType(ListView));
        final hostScope = ChatSessionHostScope.maybeOf(hostContext);
        expect(hostScope, isNotNull);
        expect(hostScope!.readJumpContext()?.scrollOffset, closeTo(120.0, 1.0));

        final opened = openMobileSessionPortal(
          hostContext,
          target: const PolyglotSessionPortalTarget(sessionId: 'sess-beta'),
          sourceScrollOffset: savedOffset,
        );
        expect(opened, isTrue);
        await tester.pumpAndSettle();

        expect(find.text('Arrived in Beta.'), findsOneWidget);
        expect(find.byType(KnowledgeJumpBreadcrumb), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('knowledge-jump-breadcrumb-back')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(KnowledgeJumpBreadcrumb), findsNothing);
        expect(alphaScrollable.position.pixels, closeTo(savedOffset, 1.0));
        expect(tester.binding.transientCallbackCount, 0);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
