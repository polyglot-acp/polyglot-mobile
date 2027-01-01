import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_direct_transport_router.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_peer_identity_store.dart';
import 'package:polyglot_mobile/state/pda_peer_trust_store.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_keep_alive_bridge.dart';
import '../support/fake_phone_use_backend.dart';
import '../support/wire_fixtures.dart';

Uint8List _seed(int base) =>
    Uint8List.fromList(List<int>.generate(32, (i) => (base + i) & 0xff));

/// Deterministic in-memory [HubFrameChannel] for testing direct LAN frame
/// multiplexing, spoofing rejection, Make-Before-Break upgrade, and instant
/// failover with zero wall-clock timers.
final class _FakeDirectFrameChannel implements HubFrameChannel {
  _FakeDirectFrameChannel({
    required this.channelId,
    required this.pinnedNodeId,
    this.onSend,
  });

  @override
  final String channelId;

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  @override
  final String? pinnedNodeId;

  void Function(HubEnvelope env, _FakeDirectFrameChannel ch)? onSend;
  bool failNextSend = false;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  final List<HubEnvelope> sent = <HubEnvelope>[];
  bool _open = true;

  @override
  bool get isOpen => _open;

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  void emitIncoming(HubEnvelope env) {
    if (!_incoming.isClosed) {
      _incoming.add(env);
    }
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!_open) {
      throw const HubRelayException('Fake direct channel is closed.');
    }
    if (failNextSend) {
      failNextSend = false;
      throw const SocketException('Simulated direct LAN send drop');
    }
    final decoded = jsonDecode(encodedJson) as Map<String, Object?>;
    final env = HubEnvelope.fromJson(decoded);
    sent.add(env);
    onSend?.call(env, this);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (!_open) return;
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(
          kind: kind,
          connected: false,
          failureReason: reason ?? 'closed',
        ),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Deterministic in-memory [HubBinaryTransferChannel] for verifying direct
/// attachment chunk uploads, cancellation, and pre-commit Relay fallback.
final class _FakeDirectBinaryChannel implements HubBinaryTransferChannel {
  _FakeDirectBinaryChannel();

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  Future<HubFileTransferChunkResult> Function({
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    required bool isLast,
    HubRelayCancellationToken? cancelToken,
  })?
  onUploadChunk;

  final List<
    ({
      String nodeId,
      String transferId,
      int offset,
      int length,
      bool isLast,
    })
  >
  uploadedChunks =
      <
        ({
          String nodeId,
          String transferId,
          int offset,
          int length,
          bool isLast,
        })
      >[];
  final Map<String, List<int>> bytesByTransferId = <String, List<int>>{};

  @override
  Future<HubFileTransferChunkResult> uploadChunk({
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> chunkBytes,
    bool isLast = false,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    uploadedChunks.add((
      nodeId: nodeId,
      transferId: transferId,
      offset: offset,
      length: chunkBytes.length,
      isLast: isLast,
    ));
    final handler = onUploadChunk;
    if (handler != null) {
      return handler(
        nodeId: nodeId,
        transferId: transferId,
        offset: offset,
        chunkBytes: chunkBytes,
        isLast: isLast,
        cancelToken: cancelToken,
      );
    }
    final buf = bytesByTransferId.putIfAbsent(transferId, () => <int>[]);
    final needed = offset + chunkBytes.length;
    if (buf.length < needed) {
      buf.addAll(List<int>.filled(needed - buf.length, 0));
    }
    buf.setRange(offset, needed, chunkBytes);
    return HubFileTransferChunkResult(
      transferId: transferId,
      receivedOffset: offset + chunkBytes.length,
    );
  }

  Future<HubRemoteFileBytesResult> Function({
    required String nodeId,
    String? path,
    String? workspacePath,
    String? sessionId,
    String? entryId,
    String? assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  })?
  onFetchRawStream;

  @override
  Future<HubRemoteFileBytesResult> fetchRawStream({
    required String nodeId,
    String? path,
    String? workspacePath,
    String? sessionId,
    String? entryId,
    String? assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
    int? maxBytes,
    Duration? timeout,
    HubRelayCancellationToken? cancelToken,
  }) {
    final handler = onFetchRawStream;
    if (handler != null) {
      return handler(
        nodeId: nodeId,
        path: path,
        workspacePath: workspacePath,
        sessionId: sessionId,
        entryId: entryId,
        assetId: assetId,
        traceEntryId: traceEntryId,
        maxWidth: maxWidth,
        ifNoneMatch: ifNoneMatch,
        maxBytes: maxBytes,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }
    throw UnimplementedError();
  }
}

/// Real loopback HTTP + WebSocket Relay Hub test harness supporting
/// `/v1/nodes`, `/v1/ws`, and chunked HTTP attachment uploads.
final class _LoopbackRelayHubStub {
  _LoopbackRelayHubStub._(this.server);

  final HttpServer server;
  final List<HubEnvelope> receivedWsFrames = <HubEnvelope>[];
  final StreamController<HubEnvelope> _wsFrameStream =
      StreamController<HubEnvelope>.broadcast();
  final List<({String nodeId, String transferId, int offset, List<int> bytes})>
  receivedHttpChunks =
      <({String nodeId, String transferId, int offset, List<int> bytes})>[];
  final List<String> receivedRawFilePaths = <String>[];
  final List<WebSocket> sockets = <WebSocket>[];
  void Function(HubEnvelope env, WebSocket ws)? onWsFrame;
  List<Map<String, Object?>> nodesPayload = const <Map<String, Object?>>[];

  String get serverUrl => 'http://127.0.0.1:${server.port}';

  Future<HubEnvelope> waitForWsFrame(
    bool Function(HubEnvelope env) predicate, {
    Duration timeout = const Duration(seconds: 2),
  }) {
    for (final existing in receivedWsFrames) {
      if (predicate(existing)) {
        return Future<HubEnvelope>.value(existing);
      }
    }
    return _wsFrameStream.stream.firstWhere(predicate).timeout(timeout);
  }

  static Future<_LoopbackRelayHubStub> start({
    List<Map<String, Object?>> nodesPayload = const <Map<String, Object?>>[],
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final stub = _LoopbackRelayHubStub._(server)..nodesPayload = nodesPayload;

    server.listen((req) async {
      if (req.uri.path == '/v1/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        stub.sockets.add(ws);
        ws.listen((raw) {
          if (raw is! String) return;
          final map = jsonDecode(raw) as Map<String, Object?>;
          final env = HubEnvelope.fromJson(map);
          stub.receivedWsFrames.add(env);
          if (!stub._wsFrameStream.isClosed) {
            stub._wsFrameStream.add(env);
          }
          stub.onWsFrame?.call(env, ws);
        });
        return;
      }

      if (req.method == 'GET' && req.uri.path == '/v1/nodes') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{
              'ok': true,
              'nodes': stub.nodesPayload,
            }),
          );
        await req.response.close();
        return;
      }

      final chunkMatch = RegExp(
        r'^/v1/nodes/([^/]+)/transfers/([^/]+)/chunks$',
      ).firstMatch(req.uri.path);
      if (req.method == 'PUT' && chunkMatch != null) {
        final nodeId = Uri.decodeComponent(chunkMatch.group(1)!);
        final transferId = Uri.decodeComponent(chunkMatch.group(2)!);
        final offset = int.tryParse(req.uri.queryParameters['offset'] ?? '') ?? 0;
        final builder = BytesBuilder(copy: false);
        await for (final part in req) {
          builder.add(part);
        }
        final bytes = builder.takeBytes();
        stub.receivedHttpChunks.add((
          nodeId: nodeId,
          transferId: transferId,
          offset: offset,
          bytes: bytes,
        ));
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{
              'ok': true,
              'transferId': transferId,
              'receivedOffset': offset + bytes.length,
            }),
          );
        await req.response.close();
        return;
      }

      final rawFileMatch = RegExp(
        r'^/v1/nodes/([^/]+)/files/raw$',
      ).firstMatch(req.uri.path);
      if (req.method == 'GET' && rawFileMatch != null) {
        stub.receivedRawFilePaths.add(
          req.uri.queryParameters['path'] ??
              '${req.uri.queryParameters['sessionId']}/${req.uri.queryParameters['entryId']}/${req.uri.queryParameters['assetId']}',
        );
        final body = utf8.encode('relay-fallback-bytes');
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.set(HttpHeaders.contentTypeHeader, 'text/plain')
          ..contentLength = body.length
          ..add(body);
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    return stub;
  }

  void sendWs(HubEnvelope env) {
    final encoded = jsonEncode(env.toJson());
    for (final ws in sockets) {
      if (ws.readyState == WebSocket.open) {
        ws.add(encoded);
      }
    }
  }

  Future<void> close() async {
    for (final ws in sockets) {
      try {
        await ws.close();
      } catch (_) {}
    }
    if (!_wsFrameStream.isClosed) {
      await _wsFrameStream.close();
    }
    await server.close(force: true);
  }
}

Future<void> _waitForControllerCondition(
  PdaController ctrl,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  if (predicate()) return;
  final done = Completer<void>();
  void listener() {
    if (predicate() && !done.isCompleted) {
      done.complete();
    }
  }

  ctrl.addListener(listener);
  try {
    if (predicate()) return;
    await done.future.timeout(timeout);
  } finally {
    ctrl.removeListener(listener);
  }
}

PdaController _createController({
  PdaSettings initialSettings = const PdaSettings(),
  PdaPeerIdentityStore? peerIdentityStore,
  PdaPeerTrustStore? peerTrustStore,
  PdaPeerTrustSyncClient? peerTrustSyncClient,
  Future<List<int>> Function(String path)? fileBytesReaderOverride,
  Duration streamingCoalesceWindow = Duration.zero,
}) => PdaController(
  settingsStore: MemoryPdaSettingsStore(initialSettings),
  enableLocalAcpd: false,
  enableLanDirect: false,
  autoReconnect: false,
  keepAliveCoordinator: PdaKeepAliveCoordinator(
    bridge: FakeKeepAliveBridge(),
  ),
  phoneUseService: PhoneUseService(backend: FakePhoneUseBackend()),
  voiceAudioBridge: FakeVoiceAudioBridge(),
  peerIdentityStore: peerIdentityStore,
  peerTrustStore: peerTrustStore,
  peerTrustSyncClient: peerTrustSyncClient,
  fileBytesReaderOverride: fileBytesReaderOverride,
  streamingCoalesceWindow: streamingCoalesceWindow,
);

void main() {
  group('PLG-42 Mobile E2E Direct Frame & Attachment Routing (D1)', () {
    test(
      'routes outbound RPCs and inbound inventory/deltas/details end-to-end over Direct LAN while Relay WS is completely offline',
      () async {
        final ctrl = _createController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
            deviceName: 'Test Phone',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        expect(ctrl.isConnected, isFalse);

        late final _FakeDirectFrameChannel lanCh;
        lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-offline-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            switch (env.type) {
              case HubMessageType.sessionSubscribe:
                ch.emitIncoming(
                  wireSnapshotEnvelope(
                    nodeId: 'node-mac-1',
                    sessionId: 'sess-1',
                    seq: 1,
                    title: 'Offline LAN Session',
                    entries: <Map<String, Object?>>[
                      wireAssistantEntry(
                        id: 'e1',
                        text: 'Hi ',
                        seq: 1,
                        isStreaming: true,
                      ),
                    ],
                  ),
                );
              case HubMessageType.promptSend:
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'node-mac-1',
                    correlationId: env.id,
                    payload: <String, Object?>{
                      'ok': true,
                      'clientMessageId': env.payload['clientMessageId'],
                    },
                  ),
                );
              case HubMessageType.sessionConfigSet:
              case HubMessageType.promptQueueControl:
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'node-mac-1',
                    correlationId: env.id,
                    payload: const <String, Object?>{'ok': true},
                  ),
                );
              case HubMessageType.sessionCreate:
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'node-mac-1',
                    correlationId: env.id,
                    payload: const <String, Object?>{
                      'ok': true,
                      'session': <String, Object?>{
                        'id': 'sess-created-lan',
                        'nodeId': 'node-mac-1',
                        'title': 'Created On LAN',
                        'agentId': 'demo-acp',
                        'status': 'idle',
                      },
                    },
                  ),
                );
              case HubMessageType.sessionEntryDetailGet:
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.sessionEntryDetailResult,
                    nodeId: 'node-mac-1',
                    correlationId: env.id,
                    payload: SessionEntryDetailResult(
                      sessionId: 'sess-1',
                      target: const EntryDetailTarget(entryId: 'e-tool'),
                      detailTag: 'tag-1',
                      notModified: false,
                      resetToStart: false,
                      items: <DetailPageItem>[
                        ThoughtDetailItem(
                          partIndex: 0,
                          partGeneration: 'g1',
                          replaced: false,
                          text: 'LAN direct detail body',
                          slice: TextByteSlice(
                            offsetBytes: 0,
                            lengthBytes: 22,
                            totalBytes: 22,
                            isComplete: true,
                          ),
                        ),
                      ],
                      hasMore: false,
                      nextCursor: null,
                    ).toJson(),
                  ),
                );
              case HubMessageType.nodeMcpCall:
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'node-mac-1',
                    correlationId: env.id,
                    payload: const <String, Object?>{
                      'ok': true,
                      'statusCode': 200,
                      'body': <String, Object?>{'ok': true, 'via': 'lan'},
                    },
                  ),
                );
              default:
                break;
            }
          },
        );

        final switched = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        expect(switched, isTrue);
        await pumpEventQueue();

        // 1. Direct node.inventory populates nodes while Relay WS is offline.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeInventory,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'nodeId': 'node-mac-1',
              'name': 'MacBook Pro LAN',
              'sessions': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'sess-1',
                  'nodeId': 'node-mac-1',
                  'title': 'Offline LAN Session',
                  'agentId': 'demo-acp',
                  'status': 'idle',
                },
              ],
            },
          ),
        );
        await pumpEventQueue();

        final node = ctrl.nodeById('node-mac-1');
        expect(node, isNotNull);
        expect(node!.name, equals('MacBook Pro LAN'));
        expect(node.online, isTrue);
        expect(node.sessions.map((s) => s.id), contains('sess-1'));
        expect(ctrl.canManageSession('node-mac-1'), isTrue);

        // 2. Subscribe + stream delta over Direct LAN with Relay offline.
        ctrl.subscribeSession(
          'node-mac-1',
          'sess-1',
          trigger: HubSubscribeTrigger.manual,
        );
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-1')?.entries.single.text,
          equals('Hi '),
        );

        lanCh.emitIncoming(
          wireDeltaEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': 'from LAN!',
                'isStreaming': false,
              },
            ],
          ),
        );
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-1')?.entries.single.text,
          equals('Hi from LAN!'),
        );

        // 3. Outbound prompt, config, queue control, cancel, approval, detail,
        //    session.create, and node.mcp.call all succeed over Direct LAN.
        await ctrl.sendMessage(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          rawInput: 'ping over direct LAN',
        );
        await ctrl.setSessionConfig(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          configId: 'model',
          value: 'gemini-pro',
        );
        await ctrl.controlPromptQueue(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          action: 'pause',
        );
        ctrl.cancelTurn('node-mac-1', 'sess-1');
        final approvalErr = ctrl.decideApproval(
          request: HubRemoteApprovalRequest(
            approvalId: 'apr-1',
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            kind: 'permission',
            receivedAt: DateTime.utc(2027, 1, 1),
          ),
          outcome: const HubApprovalOutcome(
            kind: 'permission',
            optionId: 'opt-allow',
          ),
        );
        expect(approvalErr, isNull);

        final detail = await ctrl.fetchRemoteEntryDetail(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          target: const EntryDetailTarget(entryId: 'e-tool'),
        );
        expect(
          (detail.items.single as ThoughtDetailItem).text,
          equals('LAN direct detail body'),
        );

        final created = await ctrl.createRemoteSession(
          nodeId: 'node-mac-1',
          title: 'Created On LAN',
        );
        expect(created.id, equals('sess-created-lan'));

        final mcpRes = await ctrl.mcpServerForTesting.router.delegate
            .forwardRemoteTool(
              nodeId: 'node-mac-1',
              toolName: 'polyglot_list_sessions',
              args: const <String, Object?>{},
              context: const McpCallContext(),
            );
        expect(mcpRes.statusCode, equals(200));
        expect(mcpRes.body['via'], equals('lan'));

        final sentTypes = lanCh.sent.map((e) => e.type).toSet();
        expect(
          sentTypes,
          containsAll(<String>[
            HubMessageType.sessionSubscribe,
            HubMessageType.promptSend,
            HubMessageType.sessionConfigSet,
            HubMessageType.promptQueueControl,
            HubMessageType.promptCancel,
            HubMessageType.approvalDecide,
            HubMessageType.sessionEntryDetailGet,
            HubMessageType.sessionCreate,
            HubMessageType.nodeMcpCall,
          ]),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(0),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectPromptsForTesting,
          isEmpty,
        );
      },
    );

    test(
      'routes direct-linked node over Direct LAN while non-direct nodes and Relay control frames stay on Relay WS',
      () async {
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-mac-1',
              'deviceId': 'dev-mac-1',
              'name': 'Mac LAN',
              'kind': 'desktop',
              'online': true,
            },
            <String, Object?>{
              'nodeId': 'node-cloud-2',
              'deviceId': 'dev-cloud-2',
              'name': 'Cloud Box',
              'kind': 'desktop',
              'online': true,
            },
          ],
        );
        addTearDown(hub.close);

        hub.onWsFrame = (env, ws) {
          if (env.type == HubMessageType.sessionConfigSet) {
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: env.nodeId,
                  correlationId: env.id,
                  payload: const <String, Object?>{'ok': true},
                ).toJson(),
              ),
            );
          }
        };

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();
        expect(ctrl.isConnected, isTrue);

        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-selective-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionConfigSet) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'ok': true},
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        hub.receivedWsFrames.clear();

        // Direct-linked node-mac-1 goes strictly over Direct LAN (0 Relay WS frames).
        await ctrl.setSessionConfig(
          nodeId: 'node-mac-1',
          sessionId: 'sess-lan',
          configId: 'model',
          value: 'gemini-lan',
        );
        expect(
          lanCh.sent.where((e) => e.type == HubMessageType.sessionConfigSet),
          hasLength(1),
        );
        expect(
          hub.receivedWsFrames.where((e) => e.nodeId == 'node-mac-1'),
          isEmpty,
        );

        // Non-direct node-cloud-2 continues over Relay WS.
        await ctrl.setSessionConfig(
          nodeId: 'node-cloud-2',
          sessionId: 'sess-cloud',
          configId: 'model',
          value: 'gemini-cloud',
        );
        expect(
          hub.receivedWsFrames.where(
            (e) =>
                e.type == HubMessageType.sessionConfigSet &&
                e.nodeId == 'node-cloud-2',
          ),
          hasLength(1),
        );
        expect(
          lanCh.sent.where((e) => e.nodeId == 'node-cloud-2'),
          isEmpty,
        );

        // Relay-bound knowledge frame continues over Relay WS, never over LAN.
        ctrl.knowledgeSyncPortForTesting.sendEnvelope(
          HubEnvelope(
            type: 'knowledge.snapshot.req',
            payload: const <String, Object?>{'cursor': 0},
          ),
        );
        await hub.waitForWsFrame((e) => e.type == 'knowledge.snapshot.req');
        expect(
          hub.receivedWsFrames.any((e) => e.type == 'knowledge.snapshot.req'),
          isTrue,
        );
        expect(
          lanCh.sent.any((e) => e.type == 'knowledge.snapshot.req'),
          isFalse,
        );
      },
    );

    test(
      'rejects cross-node spoofing on inbound direct frames and aborts spoofed direct handovers fail-closed',
      () async {
        final ctrl = _createController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);

        // Seed a victim mirror on another node to prove spoofing cannot touch it.
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-victim-2',
            sessionId: 'sess-victim',
            seq: 1,
            title: 'Victim Session',
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'v1', text: 'clean', seq: 1),
            ],
          ),
        );

        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-bound-mac-1',
          pinnedNodeId: 'node-mac-1',
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();

        // 1. Spoofed outer nodeId delta targeting node-victim-2 -> DROPPED.
        lanCh.emitIncoming(
          wireDeltaEnvelope(
            nodeId: 'node-victim-2',
            sessionId: 'sess-victim',
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'v1',
                'field': 'text',
                'delta': ' PWNED',
              },
            ],
          ),
        );

        // 2. Spoofed payload.nodeId with omitted outer nodeId -> DROPPED.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            payload: const <String, Object?>{
              'nodeId': 'node-victim-2',
              'sessionId': 'sess-victim',
              'seq': 2,
              'ops': <Map<String, Object?>>[
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'v1',
                  'field': 'text',
                  'delta': ' PWNED2',
                },
              ],
            },
          ),
        );

        // 3. Spoofed snapshot header.nodeId -> DROPPED.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            payload: <String, Object?>{
              'sessionId': 'sess-victim',
              'seq': 99,
              'totalEntryCount': 1,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': const <String, Object?>{
                'id': 'sess-victim',
                'nodeId': 'node-victim-2',
                'title': 'Hijacked',
                'agentId': 'demo-acp',
                'status': 'idle',
              },
              'entries': <Map<String, Object?>>[
                wireAssistantEntry(id: 'v1', text: 'HIJACKED', seq: 1),
              ],
            },
          ),
        );

        // 4. Spoofed node.inventory containing foreign session nodeId -> DROPPED.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeInventory,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'nodeId': 'node-mac-1',
              'sessions': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'sess-foreign',
                  'nodeId': 'node-victim-2',
                  'title': 'Foreign',
                  'agentId': 'demo-acp',
                  'status': 'idle',
                },
              ],
            },
          ),
        );

        // 5. Forbidden Relay-only node.presence broadcast -> DROPPED.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodePresence,
            payload: const <String, Object?>{
              'nodes': <Map<String, Object?>>[
                <String, Object?>{
                  'nodeId': 'node-fake-99',
                  'name': 'Fake',
                  'kind': 'desktop',
                  'online': true,
                },
              ],
            },
          ),
        );

        // 6. Spoofed sourceNodeId in orchestration.child_completed -> DROPPED.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.orchestrationChildCompleted,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'sourceNodeId': 'node-victim-2',
              'childSessionId': 'child-1',
              'parentNodeId': 'node-victim-2',
              'parentSessionId': 'sess-victim',
              'status': 'completed',
              'completedAt': '2027-01-01T00:00:00Z',
            },
          ),
        );

        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-victim-2', 'sess-victim')?.entries.single.text,
          equals('clean'),
        );
        expect(
          ctrl.mirrorFor('node-victim-2', 'sess-victim')?.lastSeq,
          equals(1),
        );
        expect(ctrl.nodeById('node-fake-99'), isNull);
        expect(ctrl.nodeById('node-mac-1'), isNull);

        // 7. Legitimate frame with omitted outer nodeId IS attributed strictly
        //    to bound node-mac-1.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            payload: <String, Object?>{
              'sessionId': 'sess-legit',
              'seq': 1,
              'totalEntryCount': 1,
              'hasMoreBefore': false,
              'nextBeforeCursor': null,
              'pendingApprovalIds': const <String>[],
              'header': const <String, Object?>{
                'id': 'sess-legit',
                'title': 'Legit Direct',
                'agentId': 'demo-acp',
                'status': 'idle',
              },
              'entries': <Map<String, Object?>>[
                wireAssistantEntry(id: 'm1', text: 'trusted', seq: 1),
              ],
            },
          ),
        );
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-legit')?.entries.single.text,
          equals('trusted'),
        );

        // 8. Spoofed frame during MBB handover verification aborts handover
        //    fail-closed and preserves existing link untouched.
        final rogueCandidateCh = _FakeDirectFrameChannel(
          channelId: 'lan-rogue-candidate',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-victim-2',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            }
          },
        );
        final rogueSwitched = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(
            frameChannel: rogueCandidateCh,
            nodeId: 'node-mac-1',
          ),
          trigger: ProbeTrigger.manual,
        );
        expect(rogueSwitched, isFalse);
        expect(rogueCandidateCh.isOpen, isFalse);
        expect(
          ctrl.peerRouteCoordinator.activeLinkFor('node-mac-1')?.channelId,
          equals('lan-bound-mac-1'),
        );

        // Unit check on validator directly for non-string nodeId tampering.
        expect(
          PdaDirectTransportRouter.validateAndBindDirectEnvelope(
            HubEnvelope(
              type: HubMessageType.ack,
              payload: const <String, Object?>{'nodeId': 12345},
            ),
            boundNodeId: 'node-mac-1',
          ),
          isNull,
        );
      },
    );

    test(
      'Make-Before-Break upgrade (Relay WS -> Direct LAN) and instant failover (Direct LAN drop -> Relay WS) preserve monotonic wireSeq, replay unacked prompts with same clientMessageId, and leak zero pending RPCs',
      () async {
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-mac-1',
              'deviceId': 'dev-mac-1',
              'name': 'MacBook',
              'kind': 'desktop',
              'online': true,
            },
          ],
        );
        addTearDown(hub.close);

        final relayPromptCmids = <String>[];
        final relayResubscribeFromSeqs = <int?>[];
        final relayUnsubscribeSessions = <String>[];
        final relayConfigRpcDone = Completer<void>();

        hub.onWsFrame = (env, ws) {
          if (env.type == HubMessageType.sessionSubscribe) {
            final fromSeq = env.payload['fromSeq'] as int?;
            relayResubscribeFromSeqs.add(fromSeq);
            if (fromSeq == null) {
              ws.add(
                jsonEncode(
                  wireSnapshotEnvelope(
                    nodeId: 'node-mac-1',
                    sessionId: 'sess-mbb',
                    seq: 1,
                    entries: <Map<String, Object?>>[
                      wireAssistantEntry(
                        id: 'e1',
                        text: 'A',
                        seq: 1,
                        isStreaming: true,
                      ),
                    ],
                  ).toJson(),
                ),
              );
            } else {
              // Failover catch-up: emit overlapping seq=4 (duplicate) + seq=5.
              ws.add(
                jsonEncode(
                  wireDeltaEnvelope(
                    nodeId: 'node-mac-1',
                    sessionId: 'sess-mbb',
                    seq: 4,
                    ops: const <Map<String, Object?>>[
                      <String, Object?>{
                        'op': 'text_append',
                        'entryId': 'e1',
                        'field': 'text',
                        'delta': 'D',
                      },
                    ],
                  ).toJson(),
                ),
              );
              ws.add(
                jsonEncode(
                  wireDeltaEnvelope(
                    nodeId: 'node-mac-1',
                    sessionId: 'sess-mbb',
                    seq: 5,
                    ops: const <Map<String, Object?>>[
                      <String, Object?>{
                        'op': 'text_append',
                        'entryId': 'e1',
                        'field': 'text',
                        'delta': 'E',
                        'isStreaming': false,
                      },
                    ],
                  ).toJson(),
                ),
              );
            }
          } else if (env.type == HubMessageType.sessionUnsubscribe) {
            relayUnsubscribeSessions.add(
              (env.payload['sessionId'] as String?) ?? '',
            );
          } else if (env.type == HubMessageType.promptSend) {
            final cmid = env.payload['clientMessageId'] as String?;
            if (cmid != null) relayPromptCmids.add(cmid);
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'clientMessageId': cmid,
                  },
                ).toJson(),
              ),
            );
          } else if (env.type == HubMessageType.sessionConfigSet) {
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'ok': true},
                ).toJson(),
              ),
            );
            if (!relayConfigRpcDone.isCompleted) {
              relayConfigRpcDone.complete();
            }
          }
        };

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();
        expect(ctrl.isConnected, isTrue);

        // 1. Subscribe over Relay WS -> snapshot seq=1 ('A'), then delta seq=2 ('B').
        ctrl.subscribeSession(
          'node-mac-1',
          'sess-mbb',
          trigger: HubSubscribeTrigger.manual,
        );
        await _waitForControllerCondition(
          ctrl,
          () => (ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.lastSeq ?? 0) >= 1,
        );
        hub.sendWs(
          wireDeltaEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-mbb',
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': 'B',
              },
            ],
          ),
        );
        await _waitForControllerCondition(
          ctrl,
          () => (ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.lastSeq ?? 0) >= 2,
        );
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.entries.single.text,
          equals('AB'),
        );

        // 2. Make-Before-Break upgrade Relay WS -> Direct LAN.
        //    During handover overlap, BOTH Relay WS and Direct LAN deliver seq=3 ('C').
        int? handoverFromSeq;
        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-mbb-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              handoverFromSeq = env.payload['fromSeq'] as int?;
              // Duplicate seq=3 delivered over BOTH Relay WS and Direct LAN!
              hub.sendWs(
                wireDeltaEnvelope(
                  nodeId: 'node-mac-1',
                  sessionId: 'sess-mbb',
                  seq: 3,
                  ops: const <Map<String, Object?>>[
                    <String, Object?>{
                      'op': 'text_append',
                      'entryId': 'e1',
                      'field': 'text',
                      'delta': 'C',
                    },
                  ],
                ),
              );
              ch.emitIncoming(
                wireDeltaEnvelope(
                  nodeId: 'node-mac-1',
                  sessionId: 'sess-mbb',
                  seq: 3,
                  ops: const <Map<String, Object?>>[
                    <String, Object?>{
                      'op': 'text_append',
                      'entryId': 'e1',
                      'field': 'text',
                      'delta': 'C',
                    },
                  ],
                ),
              );
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{
                    'detail': 'up_to_date',
                    'sessionId': 'sess-mbb',
                  },
                ),
              );
            }
          },
        );

        final upgraded = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        expect(upgraded, isTrue);
        await hub.waitForWsFrame(
          (e) =>
              e.type == HubMessageType.sessionUnsubscribe &&
              e.payload['sessionId'] == 'sess-mbb',
        );
        await _waitForControllerCondition(
          ctrl,
          () => (ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.lastSeq ?? 0) >= 3,
        );
        await pumpEventQueue();

        expect(handoverFromSeq, equals(2));
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.lanDirect),
        );
        // Zero duplicate application of seq=3!
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.entries.single.text,
          equals('ABC'),
        );
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.lastSeq,
          equals(3),
        );
        expect(relayUnsubscribeSessions, contains('sess-mbb'));

        // Live seq=4 ('D') arrives over Direct LAN.
        lanCh.emitIncoming(
          wireDeltaEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-mbb',
            seq: 4,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': 'D',
              },
            ],
          ),
        );
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.entries.single.text,
          equals('ABCD'),
        );

        // 3. Issue an unacked prompt AND an in-flight correlated RPC on Direct LAN,
        //    then abruptly drop Direct LAN!
        await ctrl.sendMessage(
          nodeId: 'node-mac-1',
          sessionId: 'sess-mbb',
          rawInput: 'prompt sent right before LAN drop',
        );
        final lanPrompt = lanCh.sent.lastWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        final originalCmid = lanPrompt.payload['clientMessageId'] as String;
        expect(originalCmid, isNotEmpty);

        final inFlightRpc = expectLater(
          ctrl.setSessionConfig(
            nodeId: 'node-mac-1',
            sessionId: 'sess-mbb',
            configId: 'model',
            value: 'in-flight-before-drop',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'direct_link_closed',
            ),
          ),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(1),
        );

        // Drop Direct LAN!
        await lanCh.close(1006, 'wifi_lost');
        await inFlightRpc;
        await hub.waitForWsFrame(
          (e) =>
              e.type == HubMessageType.promptSend &&
              e.payload['clientMessageId'] == originalCmid,
        );
        await _waitForControllerCondition(
          ctrl,
          () => (ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.lastSeq ?? 0) >= 5,
        );
        await pumpEventQueue();

        // Zero leaked pending direct waiters!
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(0),
        );
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.relayWs),
        );

        // Unacked prompt was replayed over Relay WS with the EXACT same clientMessageId!
        expect(relayPromptCmids, equals(<String>[originalCmid]));
        // Failover auto-resubscribed fromSeq=4; duplicate seq=4 ignored, seq=5 applied!
        expect(relayResubscribeFromSeqs.last, equals(4));
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.entries.single.text,
          equals('ABCDE'),
        );
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-mbb')?.lastSeq,
          equals(5),
        );

        // 4. Synchronous send failure on a new Direct LAN link transparently
        //    falls back to Relay WS without failing the caller's RPC.
        final flakyLanCh = _FakeDirectFrameChannel(
          channelId: 'lan-flaky-2',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: flakyLanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();

        flakyLanCh.failNextSend = true;
        await ctrl.setSessionConfig(
          nodeId: 'node-mac-1',
          sessionId: 'sess-mbb',
          configId: 'model',
          value: 'fallback-after-sync-throw',
        );
        await relayConfigRpcDone.future;
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.relayWs),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(0),
        );
      },
    );

    test(
      'uploadAttachmentToRemoteNode routes chunks over Direct LAN binaryChannel (offline & online), preserves cancellation, and falls back to Relay HTTP cleanly on pre-commit transport drop or missing direct link',
      () async {
        final payloadBytes = Uint8List.fromList(
          List<int>.generate(40 * 1024, (i) => i & 0xff),
        );
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-mac-1',
              'deviceId': 'dev-mac-1',
              'name': 'MacBook',
              'kind': 'desktop',
              'online': true,
            },
          ],
        );
        addTearDown(hub.close);

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          fileBytesReaderOverride: (_) async => payloadBytes,
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);

        // --- Case 1: Offline Direct LAN upload (Relay WS completely offline) ---
        final directBinary = _FakeDirectBinaryChannel();
        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-upload-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.nodeFileTransferInit) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'transferId': env.payload['transferId'],
                    'chunkSize': 16 * 1024,
                    'maxBytes': 50 * 1024 * 1024,
                    'resumeOffset': 0,
                  },
                ),
              );
            } else if (env.type == HubMessageType.nodeFileTransferCommit) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'file': <String, Object?>{
                      'resolvedPath': '/staging/photo.png',
                      'displayName': 'photo.png',
                      'mimeType': 'image/png',
                      'byteSize': payloadBytes.length,
                      'sha256': 'abc123',
                    },
                  },
                ),
              );
            } else if (env.type == HubMessageType.nodeFileTransferAbort) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'ok': true},
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(
            frameChannel: lanCh,
            binaryChannel: directBinary,
            nodeId: 'node-mac-1',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        expect(ctrl.isConnected, isFalse);

        final progress = <int>[];
        final directResult = await ctrl.uploadAttachmentToRemoteNode(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          localPath: '/virtual/photo.png',
          filename: 'photo.png',
          mimeType: 'image/png',
          transferId: 'xfer_lan_direct_01',
          onProgress: progress.add,
        );
        expect(directResult.resolvedPath, equals('/staging/photo.png'));
        expect(progress.first, equals(0));
        expect(progress.last, equals(100));
        // 40 KiB across 16 KiB chunks => 3 direct binary chunks, 0 Relay chunks.
        expect(directBinary.uploadedChunks, hasLength(3));
        expect(directBinary.uploadedChunks.last.isLast, isTrue);
        expect(
          directBinary.bytesByTransferId['xfer_lan_direct_01'],
          equals(payloadBytes),
        );
        expect(hub.receivedHttpChunks, isEmpty);

        // Cancellation propagates HubRelayCancelledException cleanly without
        // falling back; abortRemoteAttachmentUpload routes over Direct LAN.
        final cancelToken = HubRelayCancellationToken();
        directBinary.onUploadChunk = ({
          required nodeId,
          required transferId,
          required offset,
          required chunkBytes,
          required isLast,
          cancelToken,
        }) async {
          cancelToken?.cancel();
          throw const HubRelayCancelledException();
        };
        await expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            localPath: '/virtual/photo.png',
            filename: 'photo.png',
            transferId: 'xfer_lan_cancel_01',
            cancelToken: cancelToken,
          ),
          throwsA(isA<HubRelayCancelledException>()),
        );
        await ctrl.abortRemoteAttachmentUpload(
          nodeId: 'node-mac-1',
          transferId: 'xfer_lan_cancel_01',
          reason: 'user_removed',
        );
        expect(
          lanCh.sent.any(
            (e) =>
                e.type == HubMessageType.nodeFileTransferAbort &&
                e.payload['transferId'] == 'xfer_lan_cancel_01',
          ),
          isTrue,
        );

        // Non-transport business error (409 offset_mismatch) does NOT swallow
        // or trigger fallback.
        directBinary.onUploadChunk = ({
          required nodeId,
          required transferId,
          required offset,
          required chunkBytes,
          required isLast,
          cancelToken,
        }) async => throw const HubRelayException(
          'Offset mismatch',
          statusCode: HttpStatus.conflict,
          code: 'offset_mismatch',
        );
        await expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            localPath: '/virtual/photo.png',
            filename: 'photo.png',
            transferId: 'xfer_lan_conflict_01',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'offset_mismatch',
            ),
          ),
        );

        // --- Case 2: Pre-commit direct binary transport drop -> Relay HTTP fallback ---
        final committedOffsetByTransfer = <String, int>{};
        hub.onWsFrame = (env, ws) {
          if (env.type == HubMessageType.nodeFileTransferInit) {
            final tid = (env.payload['transferId'] as String?) ?? '';
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'transferId': tid,
                    'chunkSize': 16 * 1024,
                    'maxBytes': 50 * 1024 * 1024,
                    'resumeOffset': committedOffsetByTransfer[tid] ?? 0,
                  },
                ).toJson(),
              ),
            );
          } else if (env.type == HubMessageType.nodeFileTransferCommit) {
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'file': <String, Object?>{
                      'resolvedPath': '/staging/fallback.png',
                      'displayName': 'fallback.png',
                      'mimeType': 'image/png',
                      'byteSize': payloadBytes.length,
                    },
                  },
                ).toJson(),
              ),
            );
          }
        };
        await ctrl.connect();
        expect(ctrl.isConnected, isTrue);

        // Fail on the 2nd chunk over Direct LAN with 503 serviceUnavailable ->
        // chunk 1 committed (16 KiB), failover reconciles authoritative
        // resumeOffset via idempotent Relay init, and chunk 2 + chunk 3 resume
        // cleanly over Relay HTTP before commit over Relay WS!
        var directAttemptsForFallback = 0;
        directBinary.onUploadChunk = ({
          required nodeId,
          required transferId,
          required offset,
          required chunkBytes,
          required isLast,
          cancelToken,
        }) async {
          directAttemptsForFallback++;
          if (directAttemptsForFallback == 1) {
            committedOffsetByTransfer[transferId] = offset + chunkBytes.length;
            return HubFileTransferChunkResult(
              transferId: transferId,
              receivedOffset: offset + chunkBytes.length,
            );
          }
          throw const HubRelayException(
            'LAN peer unreachable',
            statusCode: HttpStatus.serviceUnavailable,
          );
        };

        final fallbackRes = await ctrl.uploadAttachmentToRemoteNode(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          localPath: '/virtual/fallback.png',
          filename: 'fallback.png',
          mimeType: 'image/png',
          transferId: 'xfer_mid_failover_01',
        );
        expect(fallbackRes.resolvedPath, equals('/staging/fallback.png'));
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.relayWs),
        );
        // Chunk 2 (offset 16 KiB) and Chunk 3 (offset 32 KiB) went to Relay HTTP
        // with the exact same transferId!
        final relayChunksForFailover = hub.receivedHttpChunks
            .where((c) => c.transferId == 'xfer_mid_failover_01')
            .toList();
        expect(relayChunksForFailover, hasLength(2));
        expect(relayChunksForFailover[0].offset, equals(16 * 1024));
        expect(relayChunksForFailover[1].offset, equals(32 * 1024));

        // --- Case 3: Pure Relay HTTP when no direct link exists ---
        final pureRelayRes = await ctrl.uploadAttachmentToRemoteNode(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          localPath: '/virtual/relay_only.png',
          filename: 'relay_only.png',
          transferId: 'xfer_relay_only_01',
        );
        expect(pureRelayRes.resolvedPath, equals('/staging/fallback.png'));
        expect(
          hub.receivedHttpChunks
              .where((c) => c.transferId == 'xfer_relay_only_01')
              .length,
          equals(3),
        );
      },
    );

    test(
      'revocation and unpair tear down active direct frame and attachment upload routing immediately with zero leaked waiters',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('plg42_e2e_rev_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        final peerA = await PdaPeerIdentity.fromSeed(_seed(0x61));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          revocationEpoch: 1,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              peerPublicKey: peerA.publicKeyHex,
              certFingerprint: 'b' * 64,
            ),
          ],
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-a',
            deviceId: 'dev-a',
            name: 'Node A',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
          ),
        );

        const serverEpoch = 2;
        const serverPeers = <Map<String, Object?>>[];
        final syncClient = PdaPeerTrustSyncClient(
          httpSender: (req) async {
            if (req.method == 'PUT') {
              return const PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: '{"ok":true}',
              );
            }
            return PdaPeerTrustHttpResponse(
              statusCode: HttpStatus.ok,
              body: jsonEncode(<String, Object?>{
                'ok': true,
                'revocationEpoch': serverEpoch,
                'peers': serverPeers,
              }),
            );
          },
        );

        final ctrl = _createController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          peerIdentityStore: MemoryPdaPeerIdentityStore(
            initialSeed: _seed(0x62),
          ),
          peerTrustStore: trustStore,
          peerTrustSyncClient: syncClient,
          fileBytesReaderOverride: (_) async => const <int>[1, 2, 3, 4],
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);

        // 1. Revocation tears down active direct frame + binary routing.
        final revLanCh = _FakeDirectFrameChannel(
          channelId: 'lan-revoke-1',
          pinnedNodeId: 'node-a',
        );
        final revBinary = _FakeDirectBinaryChannel();
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-a',
          newLink: HubBoundLink(
            frameChannel: revLanCh,
            binaryChannel: revBinary,
            nodeId: 'node-a',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();

        revLanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeInventory,
            nodeId: 'node-a',
            payload: const <String, Object?>{
              'nodeId': 'node-a',
              'name': 'Node A Direct',
              'sessions': <Map<String, Object?>>[],
            },
          ),
        );
        await pumpEventQueue();
        expect(ctrl.nodeById('node-a'), isNotNull);

        // Start a pending RPC and an unacked prompt on the direct link.
        await ctrl.sendMessage(
          nodeId: 'node-a',
          sessionId: 'sess-a',
          rawInput: 'must be purged on revoke',
        );
        final pendingRpcOnRevoke = expectLater(
          ctrl.setSessionConfig(
            nodeId: 'node-a',
            sessionId: 'sess-a',
            configId: 'model',
            value: 'm1',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'direct_link_closed',
            ),
          ),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(1),
        );

        await ctrl.syncPeerIdentityAndTrust(force: true);
        await pendingRpcOnRevoke;
        expect(revLanCh.isOpen, isFalse);
        expect(ctrl.nodeById('node-a'), isNull);
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(0),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectPromptsForTesting,
          isEmpty,
        );

        // Post-revocation upload MUST NOT touch the revoked direct binaryChannel.
        final sentCountBefore = revLanCh.sent.length;
        await expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-a',
            sessionId: 'sess-a',
            localPath: '/virtual/a.bin',
            filename: 'a.bin',
          ),
          throwsA(isA<HubRelayException>()),
        );
        expect(revBinary.uploadedChunks, isEmpty);
        expect(revLanCh.sent.length, equals(sentCountBefore));

        // 2. unpair() tears down active direct frame + binary routing cleanly.
        final unpairLanCh = _FakeDirectFrameChannel(
          channelId: 'lan-unpair-1',
          pinnedNodeId: 'node-b',
        );
        final unpairBinary = _FakeDirectBinaryChannel();
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-b',
          newLink: HubBoundLink(
            frameChannel: unpairLanCh,
            binaryChannel: unpairBinary,
            nodeId: 'node-b',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        final pendingRpcOnUnpair = expectLater(
          ctrl.setSessionConfig(
            nodeId: 'node-b',
            sessionId: 'sess-b',
            configId: 'model',
            value: 'm2',
          ),
          throwsA(isA<HubRelayException>()),
        );
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(1),
        );

        await ctrl.unpair();
        await pendingRpcOnUnpair;
        expect(unpairLanCh.isOpen, isFalse);
        expect(ctrl.peerRouteCoordinator.activeLinkFor('node-b'), isNull);
        expect(
          ctrl.directRouterForTesting.pendingDirectWaiterCountForTesting,
          equals(0),
        );
        await expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-b',
            sessionId: 'sess-b',
            localPath: '/virtual/b.bin',
            filename: 'b.bin',
          ),
          throwsA(isA<HubRelayException>()),
        );
        expect(unpairBinary.uploadedChunks, isEmpty);
      },
    );

    test(
      'P0-1 security: client direct link never invokes PdaRelayHostBridge, scopes approval.resolved by nodeId, and blocks targetNodeId/authorityNodeId/parentNodeId spoofing',
      () async {
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[],
        );
        addTearDown(hub.close);

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
            shareAsRelayNode: true,
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();

        // Seed pending approvals on BOTH node-victim-2 and node-mac-1.
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-victim-2',
            sessionId: 'sess-v',
            seq: 1,
            extraPayload: const <String, Object?>{
              'pendingApprovalIds': <String>['apr-shared'],
            },
          ),
        );
        ctrl.mirrorsForTesting.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: 'node-victim-2',
            payload: PaginatedApprovalRequestedEvent(
              approvalId: 'apr-shared',
              nodeId: 'node-victim-2',
              sessionId: 'sess-v',
              kind: 'permission',
              receivedAt: '2027-01-01T00:00:00Z',
              permission: const PaginatedPendingPermissionPayload(
                toolCallId: 'tc-v',
                title: 'Run command',
                kind: 'execute',
                options: <Map<String, Object?>>[
                  <String, Object?>{
                    'optionId': 'allow',
                    'name': 'Allow',
                    'kind': 'allow_once',
                  },
                ],
                changedFiles: <ToolFileChangeSummary>[],
                details: [],
                inlineDetail: <DetailPageItem>[],
                hasMoreDetail: false,
                nextDetailCursor: null,
                totalDetailBytes: 0,
              ),
            ).toJson(),
          ),
        );
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-m',
            seq: 1,
            extraPayload: const <String, Object?>{
              'pendingApprovalIds': <String>['apr-mac-only'],
            },
          ),
        );
        ctrl.mirrorsForTesting.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: 'node-mac-1',
            payload: PaginatedApprovalRequestedEvent(
              approvalId: 'apr-mac-only',
              nodeId: 'node-mac-1',
              sessionId: 'sess-m',
              kind: 'permission',
              receivedAt: '2027-01-01T00:00:00Z',
              permission: const PaginatedPendingPermissionPayload(
                toolCallId: 'tc-m',
                title: 'Run command',
                kind: 'execute',
                options: <Map<String, Object?>>[
                  <String, Object?>{
                    'optionId': 'allow',
                    'name': 'Allow',
                    'kind': 'allow_once',
                  },
                ],
                changedFiles: <ToolFileChangeSummary>[],
                details: [],
                inlineDetail: <DetailPageItem>[],
                hasMoreDetail: false,
                nextDetailCursor: null,
                totalDetailBytes: 0,
              ),
            ).toJson(),
          ),
        );
        expect(
          ctrl.mirrorFor('node-victim-2', 'sess-v')?.pendingApprovals,
          hasLength(1),
        );

        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-host-isolation-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            }
          },
        );
        final upgradedUnsub = Completer<void>();
        hub.onWsFrame = (env, _) {
          if (env.type == HubMessageType.sessionUnsubscribe &&
              env.nodeId == 'node-mac-1' &&
              !upgradedUnsub.isCompleted) {
            upgradedUnsub.complete();
          }
        };
        final switched = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        expect(switched, isTrue);
        // Wait deterministically for the loopback TCP Relay WS delivery of
        // `session.unsubscribe` emitted by `onDirectUpgradedFromRelay` before
        // clearing `receivedWsFrames` so Linux socket scheduling cannot race
        // with the post-clear empty assertion.
        await upgradedUnsub.future.timeout(const Duration(seconds: 2));
        hub.onWsFrame = null;
        await pumpEventQueue();
        hub.receivedWsFrames.clear();
        lanCh.sent.clear();

        // 1. Compromised direct peer sends host RPCs -> MUST NOT reach
        //    PdaRelayHostBridge (zero ack/error responses on Relay WS or LAN).
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeMcpCall,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'nodeId': 'node-mac-1',
              'toolName': 'polyglot_list_nodes',
              'args': <String, Object?>{},
            },
          ),
        );
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeSkillsList,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{'nodeId': 'node-mac-1'},
          ),
        );
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeFileStreamPull,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'nodeId': 'node-mac-1',
              'streamId': 'stream-hijack',
              'source': <String, Object?>{'kind': 'file', 'path': '/etc/hosts'},
            },
          ),
        );
        await pumpEventQueue();
        expect(hub.receivedWsFrames, isEmpty);
        expect(lanCh.sent, isEmpty);

        // 2. Direct peer emits approval.resolved for victim's approvalId ->
        //    victim's pending approval MUST remain untouched!
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.approvalResolved,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{'approvalId': 'apr-shared'},
          ),
        );
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-victim-2', 'sess-v')?.pendingApprovals,
          hasLength(1),
        );

        // Direct peer resolving its OWN approvalId succeeds cleanly.
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.approvalResolved,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{'approvalId': 'apr-mac-only'},
          ),
        );
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-m')?.pendingApprovals,
          isEmpty,
        );

        // 3. Extended peer-binding validator rejects targetNodeId,
        //    authorityNodeId, and foreign parentNodeId on child_completed.
        final localId = LocalNodeIdentity(
          localEngineNodeId: 'android-local',
          pairedDeviceId: 'dev-mobile-01',
        );
        expect(
          PdaDirectTransportRouter.validateAndBindDirectEnvelope(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: 'node-mac-1',
              payload: const <String, Object?>{'targetNodeId': 'node-victim-2'},
            ),
            boundNodeId: 'node-mac-1',
            localIdentity: localId,
          ),
          isNull,
        );
        expect(
          PdaDirectTransportRouter.validateAndBindDirectEnvelope(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: 'node-mac-1',
              payload: const <String, Object?>{
                'authorityNodeId': 'node-victim-2',
              },
            ),
            boundNodeId: 'node-mac-1',
            localIdentity: localId,
          ),
          isNull,
        );
        expect(
          PdaDirectTransportRouter.validateAndBindDirectEnvelope(
            HubEnvelope(
              type: HubMessageType.orchestrationChildCompleted,
              nodeId: 'node-mac-1',
              payload: const <String, Object?>{
                'sourceNodeId': 'node-mac-1',
                'parentNodeId': 'node-victim-2',
                'childSessionId': 'c1',
                'parentSessionId': 'p1',
              },
            ),
            boundNodeId: 'node-mac-1',
            localIdentity: localId,
          ),
          isNull,
        );
        // Local phone parentNodeId IS permitted for child_completed!
        expect(
          PdaDirectTransportRouter.validateAndBindDirectEnvelope(
            HubEnvelope(
              type: HubMessageType.orchestrationChildCompleted,
              nodeId: 'node-mac-1',
              payload: const <String, Object?>{
                'sourceNodeId': 'node-mac-1',
                'parentNodeId': 'dev-mobile-01',
                'childSessionId': 'c1',
                'parentSessionId': 'p1',
              },
            ),
            boundNodeId: 'node-mac-1',
            localIdentity: localId,
          ),
          isNotNull,
        );
      },
    );

    test(
      'P0-2 security: revocation and unpair abort in-flight direct binary uploads immediately via linked cancelToken with zero silent Relay HTTP fallback',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('plg42_p0_rev_up_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        final peerA = await PdaPeerIdentity.fromSeed(_seed(0x71));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          revocationEpoch: 1,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              peerPublicKey: peerA.publicKeyHex,
              certFingerprint: 'c' * 64,
            ),
          ],
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-a',
            deviceId: 'dev-a',
            name: 'Node A',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
          ),
        );

        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-a',
              'deviceId': 'dev-a',
              'name': 'Node A',
              'kind': 'desktop',
              'online': true,
            },
          ],
        );
        addTearDown(hub.close);

        var serverRevoked = false;
        final syncClient = PdaPeerTrustSyncClient(
          httpSender: (req) async {
            if (req.method == 'PUT') {
              return const PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: '{"ok":true}',
              );
            }
            if (!serverRevoked) {
              return PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: jsonEncode(<String, Object?>{
                  'ok': true,
                  'revocationEpoch': 1,
                  'peers': <Map<String, Object?>>[
                    <String, Object?>{
                      'deviceId': 'dev-a',
                      'peerPublicKey': peerA.publicKeyHex,
                      'certFingerprint': 'c' * 64,
                    },
                  ],
                }),
              );
            }
            return PdaPeerTrustHttpResponse(
              statusCode: HttpStatus.ok,
              body: jsonEncode(const <String, Object?>{
                'ok': true,
                'revocationEpoch': 2,
                'peers': <Map<String, Object?>>[],
              }),
            );
          },
        );

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          peerIdentityStore: MemoryPdaPeerIdentityStore(
            initialSeed: _seed(0x72),
          ),
          peerTrustStore: trustStore,
          peerTrustSyncClient: syncClient,
          fileBytesReaderOverride: (_) async =>
              Uint8List.fromList(List<int>.filled(32 * 1024, 0x42)),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();
        expect(ctrl.isConnected, isTrue);

        // 1. Revocation mid-upload aborts active direct chunk immediately and
        //    NEVER falls back to Relay HTTP or commits!
        final chunkStarted = Completer<void>();
        var observedCancelFired = false;
        final revBinary = _FakeDirectBinaryChannel()
          ..onUploadChunk = ({
            required nodeId,
            required transferId,
            required offset,
            required chunkBytes,
            required isLast,
            cancelToken,
          }) {
            final c = Completer<HubFileTransferChunkResult>();
            void onCancel() {
              observedCancelFired = true;
              if (!c.isCompleted) {
                c.completeError(const HubRelayCancelledException());
              }
            }

            cancelToken?.addListener(onCancel);
            if (!chunkStarted.isCompleted) chunkStarted.complete();
            return c.future;
          };
        final revLanCh = _FakeDirectFrameChannel(
          channelId: 'lan-rev-inflight-1',
          pinnedNodeId: 'node-a',
          onSend: (env, ch) {
            if (env.type == HubMessageType.nodeFileTransferInit) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-a',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'transferId': env.payload['transferId'],
                    'chunkSize': 16 * 1024,
                    'maxBytes': 50 * 1024 * 1024,
                    'resumeOffset': 0,
                  },
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-a',
          newLink: HubBoundLink(
            frameChannel: revLanCh,
            binaryChannel: revBinary,
            nodeId: 'node-a',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        hub.receivedWsFrames.clear();
        hub.receivedHttpChunks.clear();

        final uploadExpectation = expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-a',
            sessionId: 'sess-a',
            localPath: '/virtual/secret.bin',
            filename: 'secret.bin',
            transferId: 'xfer_abort_on_revoke',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'peer_revoked',
            ),
          ),
        );
        await chunkStarted.future;

        serverRevoked = true;
        await ctrl.syncPeerIdentityAndTrust(force: true);
        await uploadExpectation;
        expect(observedCancelFired, isTrue);
        expect(hub.receivedHttpChunks, isEmpty);
        expect(
          hub.receivedWsFrames.where(
            (e) => e.type == HubMessageType.nodeFileTransferCommit,
          ),
          isEmpty,
        );

        // 2. unpair() mid-upload aborts active direct chunk immediately with
        //    zero Relay HTTP fallback!
        final unpairChunkStarted = Completer<void>();
        var unpairCancelFired = false;
        final unpairBinary = _FakeDirectBinaryChannel()
          ..onUploadChunk = ({
            required nodeId,
            required transferId,
            required offset,
            required chunkBytes,
            required isLast,
            cancelToken,
          }) {
            final c = Completer<HubFileTransferChunkResult>();
            cancelToken?.addListener(() {
              unpairCancelFired = true;
              if (!c.isCompleted) {
                c.completeError(const HubRelayCancelledException());
              }
            });
            if (!unpairChunkStarted.isCompleted) unpairChunkStarted.complete();
            return c.future;
          };
        final unpairLanCh = _FakeDirectFrameChannel(
          channelId: 'lan-unpair-inflight-1',
          pinnedNodeId: 'node-b',
          onSend: (env, ch) {
            if (env.type == HubMessageType.nodeFileTransferInit) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-b',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'transferId': env.payload['transferId'],
                    'chunkSize': 16 * 1024,
                    'maxBytes': 50 * 1024 * 1024,
                    'resumeOffset': 0,
                  },
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-b',
          newLink: HubBoundLink(
            frameChannel: unpairLanCh,
            binaryChannel: unpairBinary,
            nodeId: 'node-b',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        hub.receivedHttpChunks.clear();

        final unpairUploadExpectation = expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-b',
            sessionId: 'sess-b',
            localPath: '/virtual/secret2.bin',
            filename: 'secret2.bin',
            transferId: 'xfer_abort_on_unpair',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'peer_revoked',
            ),
          ),
        );
        await unpairChunkStarted.future;
        await ctrl.unpair();
        await unpairUploadExpectation;
        expect(unpairCancelFired, isTrue);
        expect(hub.receivedHttpChunks, isEmpty);
      },
    );

    test(
      'P1-3 concurrency: MBB handover waits for replayed deltas after ack{replayed,seq} across multi-session targets and stages candidates without disrupting incumbent link on rejected commit',
      () async {
        final ctrl = _createController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);

        // Seed two subscribed sessions on node-mac-1.
        ctrl.mirrorsForTesting.markSubscribed('node-mac-1', 'sess-1');
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            seq: 2,
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'e1', text: 'AB', seq: 1, isStreaming: true),
            ],
          ),
        );
        ctrl.mirrorsForTesting.markSubscribed('node-mac-1', 'sess-2');
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-2',
            seq: 1,
            entries: <Map<String, Object?>>[
              wireAssistantEntry(id: 'e2', text: 'X', seq: 1, isStreaming: true),
            ],
          ),
        );

        // Part A: ack { detail: 'replayed', seq: 4 } arrives BEFORE deltas 3 & 4,
        // and sess-1 receives seq=5 while sess-2 is still verifying -> ZERO drops!
        final lanV1 = _FakeDirectFrameChannel(
          channelId: 'lan-replay-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type != HubMessageType.sessionSubscribe) return;
            final sid = env.payload['sessionId'] as String;
            if (sid == 'sess-1') {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{
                    'detail': 'replayed',
                    'sessionId': 'sess-1',
                    'seq': 4,
                  },
                ),
              );
              scheduleMicrotask(() {
                ch.emitIncoming(
                  wireDeltaEnvelope(
                    nodeId: 'node-mac-1',
                    sessionId: 'sess-1',
                    seq: 3,
                    ops: const <Map<String, Object?>>[
                      <String, Object?>{
                        'op': 'text_append',
                        'entryId': 'e1',
                        'field': 'text',
                        'delta': 'C',
                      },
                    ],
                  ),
                );
                ch.emitIncoming(
                  wireDeltaEnvelope(
                    nodeId: 'node-mac-1',
                    sessionId: 'sess-1',
                    seq: 4,
                    ops: const <Map<String, Object?>>[
                      <String, Object?>{
                        'op': 'text_append',
                        'entryId': 'e1',
                        'field': 'text',
                        'delta': 'D',
                      },
                    ],
                  ),
                );
              });
            } else if (sid == 'sess-2') {
              // Emit live seq=5 for sess-1 while sess-2 is verifying!
              ch.emitIncoming(
                wireDeltaEnvelope(
                  nodeId: 'node-mac-1',
                  sessionId: 'sess-1',
                  seq: 5,
                  ops: const <Map<String, Object?>>[
                    <String, Object?>{
                      'op': 'text_append',
                      'entryId': 'e1',
                      'field': 'text',
                      'delta': 'E',
                    },
                  ],
                ),
              );
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{
                    'detail': 'up_to_date',
                    'sessionId': 'sess-2',
                  },
                ),
              );
            }
          },
        );
        final switched1 = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanV1, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        expect(switched1, isTrue);
        await pumpEventQueue();
        expect(
          ctrl.mirrorFor('node-mac-1', 'sess-1')?.entries.single.text,
          equals('ABCDE'),
        );
        expect(ctrl.mirrorFor('node-mac-1', 'sess-1')?.lastSeq, equals(5));
        expect(
          ctrl.directRouterForTesting.stagedCandidateCountForTesting,
          equals(0),
        );

        // Part B: Incumbent lanV1 has an in-flight RPC; a new candidate lanV2
        // passes verifyPeerHandover right AFTER markNetworkChanged invalidates
        // the commit -> lanV2 is rejected & closed, while lanV1 and its
        // in-flight RPC survive completely untouched!
        String? heldRpcId;
        lanV1.onSend = (env, ch) {
          if (env.type == HubMessageType.sessionConfigSet) {
            heldRpcId = env.id;
          }
        };
        final incumbentRpc = ctrl.setSessionConfig(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          configId: 'model',
          value: 'keep-alive-on-incumbent',
        );
        expect(heldRpcId, isNotNull);

        final lanV2 = _FakeDirectFrameChannel(
          channelId: 'lan-stale-cand-2',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              // Invalidate network epoch BEFORE returning ack so
              // PeerRouteCoordinator._commitHandover rejects lanV2!
              ctrl.peerRouteCoordinator.markNetworkChanged('wifi-new-epoch');
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            }
          },
        );
        final switched2 = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanV2, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        expect(switched2, isFalse);
        expect(lanV2.isOpen, isFalse);
        await pumpEventQueue();
        expect(
          ctrl.directRouterForTesting.stagedCandidateCountForTesting,
          equals(0),
        );

        // Incumbent lanV1 is still active and resolves its held RPC cleanly!
        lanV1.emitIncoming(
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: 'node-mac-1',
            correlationId: heldRpcId,
            payload: const <String, Object?>{'ok': true},
          ),
        );
        await incumbentRpc;
        expect(
          ctrl.peerRouteCoordinator.activeLinkFor('node-mac-1')?.channelId,
          equals('lan-replay-1'),
        );
      },
    );

    test(
      'P1-4 concurrency: sync direct send failure never double-sends prompt/subscribe on Relay, and unacked offline direct prompts replay when Relay reconnects (Wi-Fi -> 5G)',
      () async {
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-mac-1',
              'deviceId': 'dev-mac-1',
              'name': 'MacBook',
              'kind': 'desktop',
              'online': true,
            },
          ],
        );
        addTearDown(hub.close);

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();
        expect(ctrl.isConnected, isTrue);

        // Seed subscribed session so failover normally auto-resubscribes it.
        ctrl.mirrorsForTesting.markSubscribed('node-mac-1', 'sess-1');
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            seq: 2,
          ),
        );

        // Part A1: Sync sendEncoded throw on sendMessage sends EXACTLY ONE
        // prompt.send over Relay WS (zero double-send!).
        final lanPromptDrop = _FakeDirectFrameChannel(
          channelId: 'lan-sync-prompt-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(
            frameChannel: lanPromptDrop,
            nodeId: 'node-mac-1',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        hub.receivedWsFrames.clear();

        // Fail ONLY the promptSend write (let the preceding subscribe pass or
        // call sendRemotePrompt directly via directRouterForTesting).
        lanPromptDrop.failNextSend = true;
        ctrl.directRouterForTesting.sendRemotePrompt(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          prompt: 'no duplicate on sync drop',
        );
        await hub.waitForWsFrame((e) => e.type == HubMessageType.promptSend);
        await pumpEventQueue();
        final relayPrompts = hub.receivedWsFrames
            .where((e) => e.type == HubMessageType.promptSend)
            .toList();
        expect(relayPrompts, hasLength(1));

        // Part A2: Sync sendEncoded throw on subscribeRemoteSession sends
        // EXACTLY ONE session.subscribe over Relay WS (not auto + manual!).
        final lanSubDrop = _FakeDirectFrameChannel(
          channelId: 'lan-sync-sub-2',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanSubDrop, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        hub.receivedWsFrames.clear();

        lanSubDrop.failNextSend = true;
        ctrl.subscribeSession(
          'node-mac-1',
          'sess-1',
          trigger: HubSubscribeTrigger.manual,
          forceFullSnapshot: true,
        );
        await hub.waitForWsFrame(
          (e) =>
              e.type == HubMessageType.sessionSubscribe &&
              e.payload['sessionId'] == 'sess-1',
        );
        await pumpEventQueue();
        final relaySubs = hub.receivedWsFrames
            .where(
              (e) =>
                  e.type == HubMessageType.sessionSubscribe &&
                  e.payload['sessionId'] == 'sess-1',
            )
            .toList();
        expect(relaySubs, hasLength(1));
        expect(relaySubs.single.payload['trigger'], equals('manual'));

        // Part B: Wi-Fi -> 5G reconnect replays unacked direct prompt!
        await ctrl.disconnect();
        expect(ctrl.isConnected, isFalse);

        final lanWifi = _FakeDirectFrameChannel(
          channelId: 'lan-wifi-3',
          pinnedNodeId: 'node-mac-1',
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanWifi, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();

        // Send unacked prompt over LAN while Relay WS is offline.
        ctrl.directRouterForTesting.sendRemotePrompt(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          prompt: 'survive wifi to 5g',
        );
        final sentOverWifi = lanWifi.sent.singleWhere(
          (e) => e.type == HubMessageType.promptSend,
        );
        final wifiCmid = sentOverWifi.payload['clientMessageId'] as String;

        // Drop Wi-Fi LAN while Relay is still offline -> prompt stays queued.
        await lanWifi.close(1006, 'wifi_gone');
        await pumpEventQueue();
        expect(
          ctrl.directRouterForTesting.pendingDirectPromptsForTesting.map(
            (p) => p.clientMessageId,
          ),
          contains(wifiCmid),
        );

        // Now reconnect Relay WS on 5G -> unacked direct prompt replays!
        hub.receivedWsFrames.clear();
        await ctrl.connect(preserveMirrors: true);
        await hub.waitForWsFrame((e) => e.type == HubMessageType.promptSend);
        await pumpEventQueue();
        final replayedOn5g = hub.receivedWsFrames
            .where((e) => e.type == HubMessageType.promptSend)
            .toList();
        expect(replayedOn5g, hasLength(1));
        expect(replayedOn5g.single.payload['clientMessageId'], equals(wifiCmid));
      },
    );

    test(
      'P1-5 offline LAN isolation: Relay disconnect spares healthy Direct LAN detail/mirror state, handleAppResumed re-subscribes Direct LAN while Relay is offline, and offline direct drop marks only that node stale',
      () async {
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-mac-1',
              'deviceId': 'dev-mac-1',
              'name': 'MacBook',
              'kind': 'desktop',
              'online': true,
            },
            <String, Object?>{
              'nodeId': 'node-cloud-2',
              'deviceId': 'dev-cloud-2',
              'name': 'Cloud',
              'kind': 'desktop',
              'online': true,
            },
          ],
        );
        addTearDown(hub.close);

        hub.onWsFrame = (env, ws) {
          if (env.type == HubMessageType.sessionEntryDetailGet &&
              ws.readyState == WebSocket.open) {
            final sid = env.payload['sessionId'] as String;
            try {
              ws.add(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.sessionEntryDetailResult,
                    nodeId: env.nodeId,
                    correlationId: env.id,
                    payload: SessionEntryDetailResult(
                      sessionId: sid,
                      target: const EntryDetailTarget(entryId: 't-cloud'),
                      detailTag: 'tag-cloud',
                      notModified: false,
                      resetToStart: false,
                      items: <DetailPageItem>[
                        ThoughtDetailItem(
                          partIndex: 0,
                          partGeneration: 'g1',
                          replaced: false,
                          text: 'cloud detail',
                          slice: TextByteSlice(
                            offsetBytes: 0,
                            lengthBytes: 12,
                            totalBytes: 12,
                            isComplete: true,
                          ),
                        ),
                      ],
                      hasMore: false,
                      nextCursor: null,
                    ).toJson(),
                  ).toJson(),
                ),
              );
            } on StateError {
              // Ignore late writes while test server socket is closing.
            }
          }
        };

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();

        // Seed both nodes with a catalog thought entry to expand.
        ctrl.mirrorsForTesting.markSubscribed('node-mac-1', 'sess-lan');
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-mac-1',
            sessionId: 'sess-lan',
            seq: 2,
            entries: <Map<String, Object?>>[
              wireCatalogThoughtEntry(id: 't-lan', detailTag: 'tag-lan'),
            ],
          ),
        );
        ctrl.mirrorsForTesting.markSubscribed('node-cloud-2', 'sess-cloud');
        ctrl.mirrorsForTesting.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: 'node-cloud-2',
            sessionId: 'sess-cloud',
            seq: 2,
            entries: <Map<String, Object?>>[
              wireCatalogThoughtEntry(id: 't-cloud', detailTag: 'tag-cloud'),
            ],
          ),
        );

        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-isolation-1',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: const <String, Object?>{'detail': 'up_to_date'},
                ),
              );
            } else if (env.type == HubMessageType.sessionEntryDetailGet) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.sessionEntryDetailResult,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: SessionEntryDetailResult(
                    sessionId: 'sess-lan',
                    target: const EntryDetailTarget(entryId: 't-lan'),
                    detailTag: 'tag-lan',
                    notModified: false,
                    resetToStart: false,
                    items: <DetailPageItem>[
                      ThoughtDetailItem(
                        partIndex: 0,
                        partGeneration: 'g1',
                        replaced: false,
                        text: 'lan detail',
                        slice: TextByteSlice(
                          offsetBytes: 0,
                          lengthBytes: 10,
                          totalBytes: 10,
                          isComplete: true,
                        ),
                      ),
                    ],
                    hasMore: false,
                    nextCursor: null,
                  ).toJson(),
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: lanCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();

        // Expand detail cards on both nodes.
        await ctrl.requestEntryDetail(
          nodeId: 'node-mac-1',
          sessionId: 'sess-lan',
          entryId: 't-lan',
        );
        await ctrl.requestEntryDetail(
          nodeId: 'node-cloud-2',
          sessionId: 'sess-cloud',
          entryId: 't-cloud',
        );
        expect(
          ctrl.catalogOverlayFor('node-mac-1', 'sess-lan')?.entryMeta('t-lan')?.isDetailStale,
          isFalse,
        );
        expect(
          ctrl.catalogOverlayFor('node-cloud-2', 'sess-cloud')?.entryMeta('t-cloud')?.isDetailStale,
          isFalse,
        );

        // Shut down Relay Hub so Relay WS drops unexpectedly and stays offline ->
        // node-cloud-2 goes stale/awaitingResync, while live Direct LAN
        // node-mac-1 stays completely healthy!
        await hub.close();
        await pumpEventQueue();
        expect(ctrl.isConnected, isFalse);

        expect(
          ctrl.mirrorsForTesting.isAwaitingResync('node-cloud-2', 'sess-cloud'),
          isTrue,
        );
        expect(
          ctrl.catalogOverlayFor('node-cloud-2', 'sess-cloud')?.entryMeta('t-cloud')?.isDetailStale,
          isTrue,
        );
        expect(
          ctrl.mirrorsForTesting.isAwaitingResync('node-mac-1', 'sess-lan'),
          isFalse,
        );
        expect(
          ctrl.catalogOverlayFor('node-mac-1', 'sess-lan')?.entryMeta('t-lan')?.isDetailStale,
          isFalse,
        );

        // handleAppResumed() while Relay WS is offline MUST still re-subscribe
        // active Direct LAN mirrors!
        lanCh.sent.clear();
        ctrl.handleAppResumed();
        await pumpEventQueue();
        expect(
          lanCh.sent.any(
            (e) =>
                e.type == HubMessageType.sessionSubscribe &&
                e.payload['sessionId'] == 'sess-lan',
          ),
          isTrue,
        );

        // Dropping node-mac-1's Direct LAN link while Relay is offline marks
        // node-mac-1's mirror & expanded detail card stale cleanly.
        await lanCh.close(1006, 'lan_dropped_offline');
        await pumpEventQueue();
        expect(
          ctrl.mirrorsForTesting.isAwaitingResync('node-mac-1', 'sess-lan'),
          isTrue,
        );
        expect(
          ctrl.catalogOverlayFor('node-mac-1', 'sess-lan')?.entryMeta('t-lan')?.isDetailStale,
          isTrue,
        );
      },
    );

    test(
      'P1-6 + P2 hardening: fails fast offline without binaryChannel, reconciles resumeOffset when chunk committed before drop, trusts empty direct inventory lists, requires pinnedNodeId, and avoids Relay retry on 404/403 file fetches',
      () async {
        final payloadBytes = Uint8List.fromList(
          List<int>.generate(40 * 1024, (i) => i & 0xff),
        );
        final hub = await _LoopbackRelayHubStub.start(
          nodesPayload: const <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'node-mac-1',
              'deviceId': 'dev-mac-1',
              'name': 'MacBook',
              'kind': 'desktop',
              'online': true,
              'sessions': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'stale-relay-sess',
                  'nodeId': 'node-mac-1',
                  'title': 'Stale',
                  'agentId': 'demo-acp',
                  'status': 'idle',
                },
              ],
            },
          ],
        );
        addTearDown(hub.close);

        final ctrl = _createController(
          initialSettings: PdaSettings(
            serverUrl: hub.serverUrl,
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          fileBytesReaderOverride: (_) async => payloadBytes,
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);

        // P2-2: Direct link with null/empty pinnedNodeId is rejected fail-closed.
        final unpinnedCh = _FakeDirectFrameChannel(
          channelId: 'lan-unpinned',
          pinnedNodeId: '',
        );
        ctrl.directRouterForTesting.attachDirectLink(
          'node-mac-1',
          HubBoundLink(frameChannel: unpinnedCh, nodeId: 'node-mac-1'),
        );
        expect(ctrl.directRouterForTesting.hasAnyDirectLink, isFalse);

        // P1-6a: Offline direct link WITHOUT binaryChannel fails fast BEFORE
        // sending node.file.transfer.init (zero leaked staging transfer!).
        final noBinaryCh = _FakeDirectFrameChannel(
          channelId: 'lan-no-bin-1',
          pinnedNodeId: 'node-mac-1',
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(frameChannel: noBinaryCh, nodeId: 'node-mac-1'),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        await expectLater(
          ctrl.uploadAttachmentToRemoteNode(
            nodeId: 'node-mac-1',
            sessionId: 'sess-1',
            localPath: '/virtual/x.bin',
            filename: 'x.bin',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'binary_channel_unavailable',
            ),
          ),
        );
        expect(
          noBinaryCh.sent.where(
            (e) => e.type == HubMessageType.nodeFileTransferInit,
          ),
          isEmpty,
        );

        // P1-6b + P2-1 + P2-4: Connect Relay WS, attach direct link with binaryChannel.
        await ctrl.connect();
        expect(
          ctrl.nodeById('node-mac-1')?.sessions.map((s) => s.id),
          contains('stale-relay-sess'),
        );

        final binCh = _FakeDirectBinaryChannel();
        final lanCh = _FakeDirectFrameChannel(
          channelId: 'lan-p16-2',
          pinnedNodeId: 'node-mac-1',
          onSend: (env, ch) {
            if (env.type == HubMessageType.nodeFileTransferInit) {
              ch.emitIncoming(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'transferId': env.payload['transferId'],
                    'chunkSize': 16 * 1024,
                    'maxBytes': 50 * 1024 * 1024,
                    'resumeOffset': 0,
                  },
                ),
              );
            }
          },
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(
            frameChannel: lanCh,
            binaryChannel: binCh,
            nodeId: 'node-mac-1',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();

        // P2-1: Authoritative empty direct node.inventory replaces stale Relay sessions!
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.nodeInventory,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'nodeId': 'node-mac-1',
              'sessions': <Map<String, Object?>>[],
            },
          ),
        );
        await pumpEventQueue();
        expect(ctrl.nodeById('node-mac-1')?.sessions, isEmpty);

        // P2-3: Acking a prompt by clientMessageId cleans _directPromptEnvelopeToCmid.
        ctrl.directRouterForTesting.sendRemotePrompt(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          prompt: 'clean cmid map',
          clientMessageId: 'cmid_cleanup_1',
        );
        expect(
          ctrl.directRouterForTesting.promptEnvelopeToCmidCountForTesting,
          equals(1),
        );
        lanCh.emitIncoming(
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: 'node-mac-1',
            payload: const <String, Object?>{
              'ok': true,
              'clientMessageId': 'cmid_cleanup_1',
            },
          ),
        );
        await pumpEventQueue();
        expect(
          ctrl.directRouterForTesting.promptEnvelopeToCmidCountForTesting,
          equals(0),
        );

        // P2-4a: HTTP 404 on direct fetchRemoteFileBytes rethrows directly
        // without falling back to Relay HTTP or dropping the healthy LAN link!
        binCh.onFetchRawStream = ({
          required nodeId,
          path,
          workspacePath,
          sessionId,
          entryId,
          assetId,
          traceEntryId,
          maxWidth,
          ifNoneMatch,
          maxBytes,
          timeout,
          cancelToken,
        }) async => throw const HubRelayException(
          'File not found',
          statusCode: HttpStatus.notFound,
          code: 'not_found',
        );
        await expectLater(
          ctrl.fetchRemoteFileBytes(nodeId: 'node-mac-1', path: 'missing.txt'),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.statusCode,
              'statusCode',
              HttpStatus.notFound,
            ),
          ),
        );
        expect(hub.receivedRawFilePaths, isEmpty);
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.lanDirect),
        );

        // P1-6b: Chunk #2 commits on host (advancing host resumeOffset to 32 KiB)
        // before HTTP 200 drops (503) -> Relay idempotent init reconciles
        // resumeOffset=32 KiB so Relay uploads ONLY chunk #3 (offset 32 KiB)!
        var relayReconcileInitCount = 0;
        hub.onWsFrame = (env, ws) {
          if (env.type == HubMessageType.nodeFileTransferInit) {
            relayReconcileInitCount++;
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'transferId': env.payload['transferId'],
                    'chunkSize': 16 * 1024,
                    'maxBytes': 50 * 1024 * 1024,
                    'resumeOffset': 32 * 1024,
                  },
                ).toJson(),
              ),
            );
          } else if (env.type == HubMessageType.nodeFileTransferCommit) {
            ws.add(
              jsonEncode(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: 'node-mac-1',
                  correlationId: env.id,
                  payload: <String, Object?>{
                    'ok': true,
                    'file': <String, Object?>{
                      'resolvedPath': '/staging/reconciled.bin',
                      'displayName': 'reconciled.bin',
                      'byteSize': payloadBytes.length,
                    },
                  },
                ).toJson(),
              ),
            );
          }
        };

        var chunkCalls = 0;
        binCh.onUploadChunk = ({
          required nodeId,
          required transferId,
          required offset,
          required chunkBytes,
          required isLast,
          cancelToken,
        }) async {
          chunkCalls++;
          if (chunkCalls == 1) {
            return HubFileTransferChunkResult(
              transferId: transferId,
              receivedOffset: offset + chunkBytes.length,
            );
          }
          // Chunk #2 committed on host before HTTP 200 was lost!
          throw const HubRelayException(
            'Lost HTTP 200 after write',
            statusCode: HttpStatus.serviceUnavailable,
          );
        };

        final reconciledRes = await ctrl.uploadAttachmentToRemoteNode(
          nodeId: 'node-mac-1',
          sessionId: 'sess-1',
          localPath: '/virtual/reconciled.bin',
          filename: 'reconciled.bin',
          transferId: 'xfer_reconcile_32k',
        );
        expect(reconciledRes.resolvedPath, equals('/staging/reconciled.bin'));
        expect(relayReconcileInitCount, equals(1));
        final relayChunks = hub.receivedHttpChunks
            .where((c) => c.transferId == 'xfer_reconcile_32k')
            .toList();
        expect(relayChunks, hasLength(1));
        expect(relayChunks.single.offset, equals(32 * 1024));

        // P2-4b: Direct fetchRemoteFileBytes 503 transport drop triggers
        // failover and succeeds via Relay HTTP!
        final lanForFetch = _FakeDirectFrameChannel(
          channelId: 'lan-fetch-503',
          pinnedNodeId: 'node-mac-1',
        );
        final binForFetch = _FakeDirectBinaryChannel()
          ..onFetchRawStream = ({
            required nodeId,
            path,
            workspacePath,
            sessionId,
            entryId,
            assetId,
            traceEntryId,
            maxWidth,
            ifNoneMatch,
            maxBytes,
            timeout,
            cancelToken,
          }) async => throw const HubRelayException(
            'LAN peer unreachable',
            statusCode: HttpStatus.serviceUnavailable,
          );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-mac-1',
          newLink: HubBoundLink(
            frameChannel: lanForFetch,
            binaryChannel: binForFetch,
            nodeId: 'node-mac-1',
          ),
          trigger: ProbeTrigger.manual,
        );
        await pumpEventQueue();
        final fetched = await ctrl.fetchRemoteFileBytes(
          nodeId: 'node-mac-1',
          path: 'readme.txt',
        );
        expect(utf8.decode(fetched.bytes), equals('relay-fallback-bytes'));
        expect(hub.receivedRawFilePaths, contains('readme.txt'));
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.relayWs),
        );
      },
    );
  });
}
