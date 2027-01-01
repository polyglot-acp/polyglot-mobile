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
  }) => throw UnimplementedError();
}

/// Real loopback HTTP + WebSocket Relay Hub test harness supporting
/// `/v1/nodes`, `/v1/ws`, and chunked HTTP attachment uploads.
final class _LoopbackRelayHubStub {
  _LoopbackRelayHubStub._(this.server);

  final HttpServer server;
  final List<HubEnvelope> receivedWsFrames = <HubEnvelope>[];
  final List<({String nodeId, String transferId, int offset, List<int> bytes})>
  receivedHttpChunks =
      <({String nodeId, String transferId, int offset, List<int> bytes})>[];
  final List<WebSocket> sockets = <WebSocket>[];
  void Function(HubEnvelope env, WebSocket ws)? onWsFrame;
  List<Map<String, Object?>> nodesPayload = const <Map<String, Object?>>[];

  String get serverUrl => 'http://127.0.0.1:${server.port}';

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
    await server.close(force: true);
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

        final mcpRes = await ctrl.mcpServerForTesting.delegate
            .callRemoteMcpTool(
              nodeId: 'node-mac-1',
              toolName: 'polyglot_list_sessions',
              args: const <String, Object?>{},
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
        await pumpEventQueue();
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
        await pumpEventQueue();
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
        await pumpEventQueue();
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
        hub.onWsFrame = (env, ws) {
          if (env.type == HubMessageType.nodeFileTransferInit) {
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
                    'resumeOffset': 0,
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
        // chunk 1 stays on Direct LAN, chunk 2 + chunk 3 resume cleanly over Relay HTTP,
        // and commit completes over Relay WS!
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
  });
}
