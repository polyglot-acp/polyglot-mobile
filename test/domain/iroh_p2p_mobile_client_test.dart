import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';
import 'package:polyglot_mobile/state/lan_mdns_discovery.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_iroh_route_bridge.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_peer_identity_store.dart';
import 'package:polyglot_mobile/state/pda_peer_trust_store.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';
import 'package:polyglot_mobile/ui/settings/settings_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_keep_alive_bridge.dart';
import '../support/fake_phone_use_backend.dart';
import '../support/wire_fixtures.dart';

Uint8List _seed(int base) =>
    Uint8List.fromList(List<int>.generate(32, (i) => (base + i) & 0xff));

/// Standard RFC 8032 Section 7.1 Test Vector 1 valid Ed25519 public key.
const String _kDesktopPeerKey =
    'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a';

/// Standard RFC 8032 Section 7.1 Test Vector 2 valid Ed25519 public key.
const String _kOtherPeerKey =
    '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c';

const String _kRelayExampleUrl = 'https://relay.example.com';
const String _kRelayAltUrl = 'https://relay-alt.example.com:8443';

final class _FakeLanNetworkBridge implements LanNetworkPlatformBridge {
  final StreamController<String> _networkController =
      StreamController<String>.broadcast();
  bool disposed = false;

  void emitNetworkChange(String key) {
    if (!_networkController.isClosed) {
      _networkController.add(key);
    }
  }

  @override
  Stream<String> get networkChanges => _networkController.stream;

  @override
  Future<String?> getCurrentNetworkKey() async => 'wifi:test';

  @override
  Future<bool> acquireMulticastLock({String tag = 'polyglot_mdns'}) async =>
      true;

  @override
  Future<void> releaseMulticastLock() async {}

  @override
  Stream<LanMdnsServiceRecord> discoverServices({
    required String serviceType,
    required Duration timeout,
  }) => const Stream<LanMdnsServiceRecord>.empty();

  @override
  Future<void> stopDiscovery() async {}

  @override
  void dispose() {
    disposed = true;
    unawaited(_networkController.close());
  }
}

/// Failing LAN connector simulating AP isolation / off-LAN peer so 3-layer
/// fallback deterministically moves from LAN Direct -> iroh P2P -> Relay WS.
final class _AlwaysFailingLanConnector implements HubTransportConnector {
  int connectCalls = 0;

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  @override
  bool canConnect(PeerRouteCandidate candidate) =>
      candidate.lanAddrs.isNotEmpty;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async {
    connectCalls++;
    throw const SocketException('Simulated LAN AP isolation');
  }
}

/// Pure-memory bidirectional QUIC stream pair for deterministic iroh tests.
final class _FakeIrohBiStream implements IrohBiStream {
  _FakeIrohBiStream._(this._inbound, this._outbound);

  static ({_FakeIrohBiStream client, _FakeIrohBiStream server}) createPair() {
    // ignore: close_sinks
    final c2s = StreamController<Uint8List>();
    // ignore: close_sinks
    final s2c = StreamController<Uint8List>();
    return (
      client: _FakeIrohBiStream._(s2c, c2s),
      server: _FakeIrohBiStream._(c2s, s2c),
    );
  }

  final StreamController<Uint8List> _inbound;
  final StreamController<Uint8List> _outbound;
  bool _finishedOutbound = false;
  bool _closed = false;

  @override
  Stream<Uint8List> readChunks() => _inbound.stream;

  @override
  Future<void> writeBytes(List<int> bytes) async {
    if (_closed || _finishedOutbound || _outbound.isClosed) {
      throw StateError('FakeIrohBiStream outbound closed');
    }
    _outbound.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> finish() async {
    if (_finishedOutbound) return;
    _finishedOutbound = true;
    if (!_outbound.isClosed) {
      unawaited(_outbound.close());
    }
  }

  @override
  Future<void> close([String? reason]) async {
    if (_closed) return;
    _closed = true;
    _finishedOutbound = true;
    if (!_outbound.isClosed) {
      unawaited(_outbound.close());
    }
    if (!_inbound.isClosed) {
      unawaited(_inbound.close());
    }
  }
}

/// Pure-memory [IrohConnectionHandle] pair supporting Direct UDP vs Relay-only
/// path simulation, active close tracking, and QUIC bi-stream multiplexing.
final class _FakeIrohConnection implements IrohConnectionHandle {
  _FakeIrohConnection._({
    required this.remoteEndpointId,
    required List<IrohPathSnapshot> initialPaths,
  }) : _paths = List<IrohPathSnapshot>.unmodifiable(initialPaths);

  static ({_FakeIrohConnection client, _FakeIrohConnection server}) createPair({
    required String clientEndpointId,
    required String serverEndpointId,
    required List<IrohPathSnapshot> initialClientPaths,
    List<IrohPathSnapshot> initialServerPaths = const <IrohPathSnapshot>[],
  }) {
    final client = _FakeIrohConnection._(
      remoteEndpointId: serverEndpointId,
      initialPaths: initialClientPaths,
    );
    final server = _FakeIrohConnection._(
      remoteEndpointId: clientEndpointId,
      initialPaths: initialServerPaths,
    );
    client._peer = server;
    server._peer = client;
    return (client: client, server: server);
  }

  @override
  final String remoteEndpointId;

  late final _FakeIrohConnection _peer;
  List<IrohPathSnapshot> _paths;
  final StreamController<List<IrohPathSnapshot>> _pathsController =
      StreamController<List<IrohPathSnapshot>>.broadcast();
  final Queue<_FakeIrohBiStream> _incomingStreams = Queue<_FakeIrohBiStream>();
  final Queue<Completer<IrohBiStream?>> _acceptWaiters =
      Queue<Completer<IrohBiStream?>>();
  final List<_FakeIrohBiStream> _openedStreams = <_FakeIrohBiStream>[];
  bool _closed = false;
  String? closeReason;

  @override
  List<IrohPathSnapshot> get paths => _paths;

  @override
  Stream<List<IrohPathSnapshot>> get pathsStream => _pathsController.stream;

  @override
  bool get isClosed => _closed;

  void emitPaths(List<IrohPathSnapshot> next) {
    if (_closed) return;
    _paths = List<IrohPathSnapshot>.unmodifiable(next);
    if (!_pathsController.isClosed) {
      _pathsController.add(_paths);
    }
  }

  @override
  Future<IrohBiStream> openBiStream() async {
    if (_closed || _peer._closed) {
      throw const IrohTransportException(
        'Cannot open bi-stream on closed fake iroh connection.',
        code: 'connection_closed',
      );
    }
    final pair = _FakeIrohBiStream.createPair();
    _openedStreams.add(pair.client);
    _peer._enqueueIncomingStream(pair.server);
    return pair.client;
  }

  void _enqueueIncomingStream(_FakeIrohBiStream stream) {
    if (_closed) {
      unawaited(stream.close('connection_closed'));
      return;
    }
    _openedStreams.add(stream);
    if (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(stream);
      }
      return;
    }
    _incomingStreams.addLast(stream);
  }

  @override
  Future<IrohBiStream?> acceptBiStream() {
    if (_incomingStreams.isNotEmpty) {
      return Future<IrohBiStream?>.value(_incomingStreams.removeFirst());
    }
    if (_closed) {
      return Future<IrohBiStream?>.value(null);
    }
    final waiter = Completer<IrohBiStream?>();
    _acceptWaiters.addLast(waiter);
    return waiter.future;
  }

  @override
  Future<void> close({int code = 0, String? reason}) async {
    if (_closed) return;
    _closed = true;
    closeReason = reason;
    for (final stream in _openedStreams) {
      await stream.close(reason);
    }
    while (_acceptWaiters.isNotEmpty) {
      final waiter = _acceptWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(null);
      }
    }
    if (!_pathsController.isClosed) {
      await _pathsController.close();
    }
    if (!_peer._closed) {
      await _peer.close(code: code, reason: reason);
    }
  }
}

final class _RecordedIrohDial {
  const _RecordedIrohDial({
    required this.remoteEndpointId,
    required this.alpn,
    required this.relayUrl,
    required this.directAddrs,
  });

  final String remoteEndpointId;
  final String alpn;
  final String? relayUrl;
  final List<String> directAddrs;
}

final class _FakeIrohEndpoint implements IrohEndpointHandle {
  _FakeIrohEndpoint({
    required this.localEndpointId,
    required this.config,
    required this.onDial,
  });

  @override
  final String localEndpointId;

  final IrohEndpointConfig config;
  final Future<IrohConnectionHandle> Function(
    _FakeIrohEndpoint endpoint,
    _RecordedIrohDial call,
  )
  onDial;

  final StreamController<IrohConnectionHandle> _incoming =
      StreamController<IrohConnectionHandle>.broadcast();
  final List<_RecordedIrohDial> dialCalls = <_RecordedIrohDial>[];
  int notifyNetworkChangedCount = 0;
  bool closed = false;

  @override
  Stream<IrohConnectionHandle> get incomingConnections => _incoming.stream;

  @override
  Future<IrohConnectionHandle> dial({
    required String remoteEndpointId,
    String alpn = kPolyglotIrohAlpn,
    String? relayUrl,
    List<String> directAddrs = const <String>[],
  }) async {
    if (closed) {
      throw const IrohTransportException(
        'Fake iroh endpoint is closed.',
        code: 'endpoint_closed',
      );
    }
    final call = _RecordedIrohDial(
      remoteEndpointId: remoteEndpointId,
      alpn: alpn,
      relayUrl: relayUrl,
      directAddrs: List<String>.unmodifiable(directAddrs),
    );
    dialCalls.add(call);
    return onDial(this, call);
  }

  @override
  Future<void> notifyNetworkChanged() async {
    notifyNetworkChangedCount++;
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

final class _FakeIrohBackend implements IrohTransportBackend {
  _FakeIrohBackend({this.onDial});

  Future<IrohConnectionHandle> Function(
    _FakeIrohEndpoint endpoint,
    _RecordedIrohDial call,
  )?
  onDial;

  final List<IrohEndpointConfig> bindConfigs = <IrohEndpointConfig>[];
  final List<_FakeIrohEndpoint> boundEndpoints = <_FakeIrohEndpoint>[];

  @override
  Future<IrohEndpointHandle> bind(IrohEndpointConfig config) async {
    config.validate(requireRelayWhenPublicDisabled: true);
    bindConfigs.add(config);
    final epId = config.endpointId ?? _kOtherPeerKey;
    final ep = _FakeIrohEndpoint(
      localEndpointId: epId,
      config: config,
      onDial: (endpoint, call) async {
        final handler = onDial;
        if (handler != null) {
          return handler(endpoint, call);
        }
        final pair = _FakeIrohConnection.createPair(
          clientEndpointId: endpoint.localEndpointId,
          serverEndpointId: call.remoteEndpointId,
          initialClientPaths: <IrohPathSnapshot>[
            IrohPathSnapshot(
              isDirect: true,
              rttMs: 14,
              remoteAddr: '198.51.100.20:41641',
              observedAt: DateTime.utc(2026, 12, 25, 10),
            ),
          ],
        );
        return pair.client;
      },
    );
    boundEndpoints.add(ep);
    return ep;
  }
}

/// Minimal loopback `polyglot-server` stub supporting `/v1/ws` + `/v1/nodes` +
/// `/v1/devices/me/peer-key` + `/v1/devices/trusted-peers` so `PdaController`
/// exercises authentic Relay WS fallback & authoritative revocation sync.
final class _TestRelayHubServer {
  _TestRelayHubServer._(this._server, {required this.initialPeers})
    : trustedPeers = List<Map<String, Object?>>.from(initialPeers);

  static Future<_TestRelayHubServer> start({
    required List<Map<String, Object?>> trustedPeers,
    int revocationEpoch = 1,
    List<Map<String, Object?>> nodes = const <Map<String, Object?>>[],
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final hub = _TestRelayHubServer._(server, initialPeers: trustedPeers)
      ..revocationEpoch = revocationEpoch
      ..nodes = List<Map<String, Object?>>.from(nodes);
    hub._listen();
    return hub;
  }

  final HttpServer _server;
  final List<Map<String, Object?>> initialPeers;
  List<Map<String, Object?>> trustedPeers;
  List<Map<String, Object?>> nodes = <Map<String, Object?>>[];
  int revocationEpoch = 1;
  int relayUploadRequests = 0;
  int relayRawFileRequests = 0;
  final List<HubEnvelope> relayReceivedEnvelopes = <HubEnvelope>[];
  final List<WebSocket> _sockets = <WebSocket>[];

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  void _listen() {
    _server.listen((req) async {
      final path = req.uri.path;
      if (path == '/v1/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        _sockets.add(ws);
        ws.listen(
          (raw) {
            if (raw is! String) return;
            final decoded = jsonDecode(raw) as Map<String, Object?>;
            final env = HubEnvelope.fromJson(decoded);
            relayReceivedEnvelopes.add(env);
            if (env.type == HubMessageType.sessionSubscribe) {
              ws.add(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: env.nodeId,
                    correlationId: env.id,
                    payload: <String, Object?>{
                      'detail': 'up_to_date',
                      'sessionId': env.payload['sessionId'],
                    },
                  ).toJson(),
                ),
              );
            }
          },
          onDone: () => _sockets.remove(ws),
        );
        return;
      }

      if (path == '/v1/nodes') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{'nodes': nodes}));
        await req.response.close();
        return;
      }

      if (path == '/v1/devices/me/peer-key' && req.method == 'PUT') {
        await req.drain<void>();
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{'ok': true}));
        await req.response.close();
        return;
      }

      if (path == '/v1/devices/trusted-peers' && req.method == 'GET') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'revocationEpoch': revocationEpoch,
            'peers': trustedPeers,
          }),
        );
        await req.response.close();
        return;
      }

      if (path.contains('/transfers/')) {
        relayUploadRequests++;
        await req.drain<void>();
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'transferId': 't-relay',
            'receivedBytes': 4,
            'nextOffset': 4,
          }),
        );
        await req.response.close();
        return;
      }

      if (path.contains('/files/raw')) {
        relayRawFileRequests++;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.binary;
        req.response.add(utf8.encode('from-relay-http'));
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
  }

  Future<void> close() async {
    for (final ws in _sockets.toList(growable: false)) {
      await ws.close();
    }
    await _server.close(force: true);
  }
}

/// Starts a lightweight server-side peer over a [_FakeIrohConnection] using the
/// real `polyglot_iroh_transport` wire framing (`IrohHubFrameChannel` +
/// `IrohDirectPeerListener`) so mobile E2E RPC, deltas, and QUIC binary
/// uploads/downloads are tested against the authentic wire protocol.
final class _FakeDesktopIrohPeer {
  _FakeDesktopIrohPeer({
    required this.nodeId,
    required this.desktopPublicKey,
    required this.mobilePublicKey,
    this.onControlFrame,
    this.onUploadChunk,
  }) : trustCache = PeerTrustCache() {
    trustCache.upsert(
      PeerTrustRecord(
        nodeId: 'mobile-phone',
        deviceId: 'mobile-phone',
        peerPublicKey: mobilePublicKey,
        irohEndpointId: mobilePublicKey,
        trustedAt: DateTime.utc(2026, 12, 25, 10),
      ),
    );
  }

  final String nodeId;
  final String desktopPublicKey;
  final String mobilePublicKey;
  final PeerTrustCache trustCache;
  final void Function(HubEnvelope env, HubFrameChannel serverChannel)?
  onControlFrame;
  final Future<HubFileTransferChunkResult> Function(
    IrohBinaryRequestHeader req,
    Uint8List chunkBytes,
  )?
  onUploadChunk;

  final List<HubEnvelope> receivedControlEnvelopes = <HubEnvelope>[];
  final List<({IrohBinaryRequestHeader header, Uint8List chunkBytes})>
  receivedUploads = <({IrohBinaryRequestHeader header, Uint8List chunkBytes})>[];
  final List<IrohBinaryRequestHeader> receivedRawReads =
      <IrohBinaryRequestHeader>[];
  IrohDirectPeerListener? _listener;
  _FakeIrohEndpoint? _serverEndpoint;
  final List<StreamSubscription<HubEnvelope>> _subs =
      <StreamSubscription<HubEnvelope>>[];

  Future<void> attachServerConnection(_FakeIrohConnection serverConn) async {
    if (_listener == null) {
      _serverEndpoint = _FakeIrohEndpoint(
        localEndpointId: desktopPublicKey,
        config: const IrohEndpointConfig(
          customRelayUrl: _kRelayExampleUrl,
          allowDefaultPublicRelays: false,
        ),
        onDial: (_, _) => throw UnimplementedError(),
      );
      _listener = IrohDirectPeerListener(
        endpoint: _serverEndpoint!,
        trustCache: trustCache,
        onPeerConnected: (IrohInboundPeerSession session) {
          _subs.add(
            session.frameChannel.incoming.listen((HubEnvelope env) {
              receivedControlEnvelopes.add(env);
              onControlFrame?.call(env, session.frameChannel);
            }),
          );
        },
        onTransferChunkPut: (
          IrohInboundBinaryContext _,
          IrohBinaryRequestHeader req,
          Uint8List chunkBytes,
        ) async {
          receivedUploads.add((header: req, chunkBytes: chunkBytes));
          if (onUploadChunk != null) {
            return onUploadChunk!(req, chunkBytes);
          }
          return HubFileTransferChunkResult(
            transferId: req.transferId ?? '',
            receivedOffset: (req.offset ?? 0) + chunkBytes.length,
          );
        },
        onFileRawGet: (
          IrohInboundBinaryContext _,
          IrohBinaryRequestHeader req,
        ) async {
          receivedRawReads.add(req);
          final bytes = Uint8List.fromList(utf8.encode('hello-over-iroh-quic'));
          return IrohBinaryFileGetResponse(
            statusCode: 200,
            contentType: 'text/plain',
            bytes: bytes,
            etag: '"iroh-etag-1"',
            contentLength: bytes.length,
          );
        },
      );
      _listener!.start();
    }
    _serverEndpoint!._incoming.add(serverConn);
  }

  Future<void> dispose() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    await _listener?.stop();
    await _serverEndpoint?.close();
  }
}

PdaController _createTestController({
  required PdaSettings initialSettings,
  required PdaPeerIdentityStore identityStore,
  required PdaPeerTrustStore trustStore,
  IrohTransportBackend? irohBackend,
  bool enableIrohP2p = true,
  bool enableLanDirect = false,
  _FakeLanNetworkBridge? lanBridge,
  bool? isWebOverride,
  Duration irohDirectUpgradeBudget = kDefaultIrohDirectUpgradeBudget,
  DateTime Function()? clock,
  Future<List<int>> Function(String path)? fileBytesReaderOverride,
}) {
  return PdaController(
    settingsStore: MemoryPdaSettingsStore(initialSettings),
    enableLocalAcpd: false,
    autoReconnect: false,
    keepAliveCoordinator: PdaKeepAliveCoordinator(
      bridge: FakeKeepAliveBridge(),
    ),
    phoneUseService: PhoneUseService(backend: FakePhoneUseBackend()),
    voiceAudioBridge: FakeVoiceAudioBridge(),
    peerIdentityStore: identityStore,
    peerTrustStore: trustStore,
    lanNetworkBridge: lanBridge ?? _FakeLanNetworkBridge(),
    enableLanDirect: enableLanDirect,
    irohBackend: irohBackend,
    enableIrohP2p: enableIrohP2p,
    irohDirectUpgradeBudget: irohDirectUpgradeBudget,
    isWebOverride: isWebOverride ?? false,
    clock: clock,
    fileBytesReaderOverride: fileBytesReaderOverride,
  );
}

void main() {
  group('PdaSettings.irohRelayUrl validation & persistence', () {
    test('normalizes valid https:// URLs and rejects invalid values', () {
      expect(PdaSettings.tryNormalizeIrohRelayUrl(''), equals(''));
      expect(PdaSettings.tryNormalizeIrohRelayUrl('   '), equals(''));
      expect(PdaSettings.tryNormalizeIrohRelayUrl(null), equals(''));
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('  https://relay.example.com  '),
        equals('https://relay.example.com'),
      );
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('https://relay.example.com:8443/'),
        equals('https://relay.example.com:8443/'),
      );

      // Fail-closed rejections: non-HTTPS, credentials/@, query, fragment, port 0, missing host.
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('http://relay.example.com'),
        isNull,
      );
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('https://user:pass@relay.example.com'),
        isNull,
      );
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('https://@relay.example.com'),
        isNull,
      );
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('https://relay.example.com?foo=1'),
        isNull,
      );
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('https://relay.example.com#frag'),
        isNull,
      );
      expect(
        PdaSettings.tryNormalizeIrohRelayUrl('https://relay.example.com:0'),
        isNull,
      );
      expect(PdaSettings.tryNormalizeIrohRelayUrl('https://'), isNull);
      expect(
        () => PdaSettings.validateIrohRelayUrl('http://relay.example.com'),
        throwsArgumentError,
      );
    });

    test('persists valid irohRelayUrl and sanitizes corrupt JSON values', () {
      const settings = PdaSettings(irohRelayUrl: _kRelayExampleUrl);
      expect(settings.hasValidIrohRelayUrl, isTrue);
      final encoded = settings.toJson();
      expect(encoded['irohRelayUrl'], equals(_kRelayExampleUrl));

      final restored = PdaSettings.fromJson(encoded);
      expect(restored.irohRelayUrl, equals(_kRelayExampleUrl));

      final sanitized = PdaSettings.fromJson(<String, Object?>{
        'irohRelayUrl': 'http://insecure.example.com',
      });
      expect(sanitized.irohRelayUrl, isEmpty);
      expect(sanitized.hasValidIrohRelayUrl, isFalse);
    });
  });

  group('PdaIrohRouteBridge security, privacy & Web invariants', () {
    test(
      'fail-closed privacy: refuses to bind or dial when irohRelayUrl is absent or invalid',
      () async {
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x11),
        );
        final tempDir = await Directory.systemTemp.createTemp('plg43_privacy_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
            ),
          ],
          revocationEpoch: 1,
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'desktop-1',
            deviceId: 'desktop-1',
            name: 'Desktop',
            kind: 'desktop',
            online: true,
            peerPublicKey: _kDesktopPeerKey,
            directHints: PeerDirectHints(
              irohEndpointId: _kDesktopPeerKey,
              // Invalid http:// hint must be ignored by trust absorption too.
              irohRelayUrl: 'http://relay.example.com',
            ),
          ),
        );

        var configuredRelayUrl = '';
        final fakeBackend = _FakeIrohBackend();
        final bridge = PdaIrohRouteBridge(
          peerIdentityStore: identityStore,
          peerTrustStore: trustStore,
          getConfiguredIrohRelayUrl: () => configuredRelayUrl,
          backend: fakeBackend,
          isWebOverride: false,
        );
        addTearDown(bridge.dispose);

        final candidateNoRelay = PeerRouteCandidate(
          nodeId: 'desktop-1',
          peerPublicKey: _kDesktopPeerKey,
          directHints: PeerDirectHints(
            irohEndpointId: _kDesktopPeerKey,
          ),
        );

        expect(bridge.canConnect(candidateNoRelay), isFalse);
        await expectLater(
          bridge.connect(candidateNoRelay, trigger: ProbeTrigger.manual),
          throwsA(isA<IrohTransportException>()),
        );
        expect(fakeBackend.bindConfigs, isEmpty);

        // Even with invalid configured URL, still refuses to bind.
        configuredRelayUrl = 'http://relay.example.com';
        expect(bridge.canConnect(candidateNoRelay), isFalse);
        expect(fakeBackend.bindConfigs, isEmpty);

        // With valid https:// override, binds strictly with allowDefaultPublicRelays == false.
        configuredRelayUrl = _kRelayExampleUrl;
        expect(bridge.canConnect(candidateNoRelay), isTrue);
        final link = await bridge.connect(
          candidateNoRelay,
          trigger: ProbeTrigger.manual,
        );
        addTearDown(() => link.close());

        expect(fakeBackend.bindConfigs, hasLength(1));
        final boundConfig = fakeBackend.bindConfigs.single;
        expect(boundConfig.allowDefaultPublicRelays, isFalse);
        expect(boundConfig.enableLocalMdns, isFalse);
        expect(boundConfig.customRelayUrl, equals(_kRelayExampleUrl));
        expect(boundConfig.secretKeySeedHex, isNotNull);
        expect(boundConfig.secretKeySeedHex!.length, equals(64));
        expect(
          boundConfig.endpointId,
          equals(await identityStore.getPublicKeyHex()),
        );
      },
    );

    test(
      'trust boundary: refuses untrusted, revoked, or mismatched irohEndpointId peers',
      () async {
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x21),
        );
        final tempDir = await Directory.systemTemp.createTemp('plg43_trust_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
            ),
          ],
          revocationEpoch: 1,
        );

        final fakeBackend = _FakeIrohBackend();
        final bridge = PdaIrohRouteBridge(
          peerIdentityStore: identityStore,
          peerTrustStore: trustStore,
          getConfiguredIrohRelayUrl: () => _kRelayExampleUrl,
          backend: fakeBackend,
          isWebOverride: false,
        );
        addTearDown(bridge.dispose);

        // 1. Untrusted node rejected.
        final untrustedCandidate = PeerRouteCandidate(
          nodeId: 'unknown-node',
          peerPublicKey: _kOtherPeerKey,
          directHints: PeerDirectHints(
            irohEndpointId: _kOtherPeerKey,
            irohRelayUrl: _kRelayExampleUrl,
          ),
        );
        expect(bridge.canConnect(untrustedCandidate), isFalse);
        await expectLater(
          bridge.connect(untrustedCandidate, trigger: ProbeTrigger.manual),
          throwsA(isA<IrohTransportException>()),
        );

        // 2. Trusted node with spoofed/mismatched irohEndpointId != trusted.peerPublicKey rejected.
        final mismatchedCandidate = PeerRouteCandidate(
          nodeId: 'desktop-1',
          peerPublicKey: _kDesktopPeerKey,
          directHints: PeerDirectHints(
            irohEndpointId: _kOtherPeerKey,
            irohRelayUrl: _kRelayExampleUrl,
          ),
        );
        expect(bridge.canConnect(mismatchedCandidate), isFalse);
        await expectLater(
          bridge.connect(mismatchedCandidate, trigger: ProbeTrigger.manual),
          throwsA(isA<IrohTransportException>()),
        );

        // 3. Revoked peer rejected.
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[],
          revocationEpoch: 2,
        );
        final revokedCandidate = PeerRouteCandidate(
          nodeId: 'desktop-1',
          peerPublicKey: _kDesktopPeerKey,
          directHints: PeerDirectHints(
            irohEndpointId: _kDesktopPeerKey,
            irohRelayUrl: _kRelayExampleUrl,
          ),
        );
        expect(bridge.canConnect(revokedCandidate), isFalse);
        await expectLater(
          bridge.connect(revokedCandidate, trigger: ProbeTrigger.manual),
          throwsA(isA<IrohTransportException>()),
        );
        expect(fakeBackend.bindConfigs, isEmpty);
      },
    );

    test(
      'Web guard: safely disables iroh bridge and controller connector without touching backend',
      () async {
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x31),
        );
        final tempDir = await Directory.systemTemp.createTemp('plg43_web_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
            ),
          ],
          revocationEpoch: 1,
        );

        var factoryInvoked = false;
        final bridge = PdaIrohRouteBridge(
          peerIdentityStore: identityStore,
          peerTrustStore: trustStore,
          getConfiguredIrohRelayUrl: () => _kRelayExampleUrl,
          backendFactory: () {
            factoryInvoked = true;
            return _FakeIrohBackend();
          },
          isWebOverride: true,
        );

        final candidate = PeerRouteCandidate(
          nodeId: 'desktop-1',
          peerPublicKey: _kDesktopPeerKey,
          directHints: PeerDirectHints(
            irohEndpointId: _kDesktopPeerKey,
            irohRelayUrl: _kRelayExampleUrl,
          ),
        );

        expect(bridge.isEnabled, isFalse);
        expect(bridge.canConnect(candidate), isFalse);
        await expectLater(
          bridge.connect(candidate, trigger: ProbeTrigger.manual),
          throwsA(
            isA<IrohTransportException>().having(
              (e) => e.code,
              'code',
              'unsupported_platform',
            ),
          ),
        );
        await bridge.notifyNetworkChanged();
        await bridge.closeEndpoint();
        await bridge.dispose();
        expect(factoryInvoked, isFalse);

        // Controller on Web also skips registering irohRouteBridge cleanly.
        final ctrl = _createTestController(
          initialSettings: const PdaSettings(irohRelayUrl: _kRelayExampleUrl),
          identityStore: identityStore,
          trustStore: trustStore,
          isWebOverride: true,
        );
        addTearDown(ctrl.dispose);
        expect(ctrl.irohRouteBridge, isNull);
        ctrl.handleNetworkChanged('wifi:web');
        ctrl.handleAppResumed();
      },
    );
  });

  group('PLG-43 Mobile 3-layer fallback, E2E QUIC data plane & lifecycle', () {
    test(
      '3-layer fallback: LAN failure -> iroh P2P Direct UDP -> E2E RPC, delta, attachment upload & download',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x41),
        );
        final mobilePubKey = await identityStore.getPublicKeyHex();
        final tempDir = await Directory.systemTemp.createTemp('plg43_e2e_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );

        final hub = await _TestRelayHubServer.start(
          trustedPeers: <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'desktop-1',
              'peerPublicKey': _kDesktopPeerKey,
              'name': 'Desktop Studio',
              'role': 'host',
            },
          ],
          nodes: <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'desktop-1',
              'deviceId': 'desktop-1',
              'name': 'Desktop Studio',
              'kind': 'desktop',
              'online': true,
              'peerPublicKey': _kDesktopPeerKey,
              'directHints': <String, Object?>{
                'lanAddrs': <String>['192.0.2.50:9443'],
                'irohEndpointId': _kDesktopPeerKey,
                'irohRelayUrl': _kRelayExampleUrl,
              },
              'sessions': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'sess-1',
                  'title': 'Initial',
                  'agentId': 'codex',
                  'workspacePath': '/workspace/demo',
                  'status': 'idle',
                },
              ],
            },
          ],
        );
        addTearDown(hub.close);

        HubFrameChannel? desktopControlChannel;
        final desktopPeer = _FakeDesktopIrohPeer(
          nodeId: 'desktop-1',
          desktopPublicKey: _kDesktopPeerKey,
          mobilePublicKey: mobilePubKey,
          onControlFrame: (env, ch) {
            desktopControlChannel = ch;
            if (env.type == HubMessageType.sessionSubscribe) {
              ch.sendEncoded(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.sessionSnapshot,
                    nodeId: 'desktop-1',
                    correlationId: env.id,
                    payload: <String, Object?>{
                      'sessionId': env.payload['sessionId'],
                      'seq': 0,
                      'header': <String, Object?>{
                        'id': env.payload['sessionId'],
                        'nodeId': 'desktop-1',
                        'title': 'Initial',
                        'agentId': 'codex',
                        'workspacePath': '/workspace/demo',
                        'status': 'idle',
                      },
                      'entries': const <Object?>[],
                    },
                  ).toJson(),
                ),
              );
            } else if (env.type == HubMessageType.promptSend) {
              ch.sendEncoded(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'desktop-1',
                    correlationId: env.id,
                    payload: const <String, Object?>{'ok': true},
                  ).toJson(),
                ),
              );
            } else if (env.type == HubMessageType.nodeFileTransferInit) {
              ch.sendEncoded(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'desktop-1',
                    correlationId: env.id,
                    payload: <String, Object?>{
                      'transferId': env.payload['transferId'],
                      'chunkSize': 1024,
                      'maxBytes': 1024 * 1024,
                      'resumeOffset': 0,
                    },
                  ).toJson(),
                ),
              );
            } else if (env.type == HubMessageType.nodeFileTransferCommit) {
              ch.sendEncoded(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'desktop-1',
                    correlationId: env.id,
                    payload: <String, Object?>{
                      'ok': true,
                      'file': <String, Object?>{
                        'resolvedPath': '/workspace/demo/.polyglot/note.txt',
                        'displayName': 'note.txt',
                        'mimeType': 'text/plain',
                        'byteSize': 14,
                      },
                    },
                  ).toJson(),
                ),
              );
            }
          },
        );
        addTearDown(desktopPeer.dispose);

        final fakeBackend = _FakeIrohBackend(
          onDial: (endpoint, call) async {
            final pair = _FakeIrohConnection.createPair(
              clientEndpointId: endpoint.localEndpointId,
              serverEndpointId: call.remoteEndpointId,
              initialClientPaths: <IrohPathSnapshot>[
                IrohPathSnapshot(
                  isDirect: true,
                  rttMs: 18,
                  remoteAddr: '198.51.100.42:51820',
                  observedAt: DateTime.utc(2026, 12, 25, 10),
                ),
              ],
            );
            await desktopPeer.attachServerConnection(pair.server);
            return pair.client;
          },
        );

        final failingLan = _AlwaysFailingLanConnector();
        final ctrl = _createTestController(
          initialSettings: PdaSettings(
            serverUrl: hub.baseUrl,
            token: 'test-token',
            deviceId: 'mobile-phone',
            deviceName: 'Test Phone',
          ),
          identityStore: identityStore,
          trustStore: trustStore,
          irohBackend: fakeBackend,
          fileBytesReaderOverride: (_) async => utf8.encode('iroh-quic-data'),
        );
        addTearDown(ctrl.dispose);

        ctrl.registerTransportConnector(failingLan);
        await ctrl.init(autoConnect: false);
        await ctrl.connect();
        await ctrl.syncPeerIdentityAndTrust(force: true);
        await pumpEventQueue();

        // Confirm trust store absorbed peer's advertised https:// irohRelayUrl.
        expect(
          trustStore.byNodeId('desktop-1')?.irohRelayUrl,
          equals(_kRelayExampleUrl),
        );

        // Probe route: LAN Direct fails first -> falls through to iroh P2P Direct UDP.
        final link = await ctrl.probePeerRoute(
          'desktop-1',
          trigger: ProbeTrigger.manual,
        );
        expect(failingLan.connectCalls, equals(1));
        expect(link, isNotNull);
        expect(link!.kind, equals(HubTransportKind.irohP2p));
        expect(
          ctrl.activeTransportKindFor('desktop-1'),
          equals(HubTransportKind.irohP2p),
        );
        expect(fakeBackend.boundEndpoints.single.dialCalls, hasLength(1));
        expect(
          fakeBackend.boundEndpoints.single.dialCalls.single.relayUrl,
          equals(_kRelayExampleUrl),
        );

        // 1. E2E HubEnvelope prompt/control RPC over iroh control bi-stream.
        await ctrl.sendMessage(
          nodeId: 'desktop-1',
          sessionId: 'sess-1',
          rawInput: 'Hello Over Iroh',
        );
        await pumpEventQueue();
        expect(
          desktopPeer.receivedControlEnvelopes.any(
            (e) =>
                e.type == HubMessageType.promptSend &&
                e.payload['prompt'] == 'Hello Over Iroh',
          ),
          isTrue,
        );
        expect(
          hub.relayReceivedEnvelopes.where(
            (e) => e.type == HubMessageType.promptSend,
          ),
          isEmpty,
        );

        // 2. Inbound session.delta pushed over iroh control stream updates mirror.
        ctrl.subscribeSession(
          'desktop-1',
          'sess-1',
          trigger: HubSubscribeTrigger.manual,
        );
        await pumpEventQueue();
        desktopControlChannel!.sendEncoded(
          jsonEncode(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: 'desktop-1',
              payload: <String, Object?>{
                'nodeId': 'desktop-1',
                'sessionId': 'sess-1',
                'seq': 1,
                'ops': <Map<String, Object?>>[
                  <String, Object?>{
                    'op': 'entry_append',
                    'entry': wireAssistantEntry(
                      id: 'e-iroh-1',
                      text: 'Streamed via iroh QUIC',
                      seq: 1,
                    ),
                  },
                ],
              },
            ).toJson(),
          ),
        );
        await pumpEventQueue();
        final mirror = ctrl.mirrorFor('desktop-1', 'sess-1');
        expect(mirror, isNotNull);
        expect(
          mirror!.entries.any((e) => e.text == 'Streamed via iroh QUIC'),
          isTrue,
        );

        // 3. Binary attachment upload over IrohBinaryTransferChannel (zero Relay HTTP).
        final uploaded = await ctrl.uploadAttachmentToRemoteNode(
          nodeId: 'desktop-1',
          sessionId: 'sess-1',
          localPath: '/tmp/note.txt',
          filename: 'note.txt',
          mimeType: 'text/plain',
          transferId: 'xfer-iroh-1',
        );
        expect(
          uploaded.resolvedPath,
          equals('/workspace/demo/.polyglot/note.txt'),
        );
        expect(desktopPeer.receivedUploads, hasLength(1));
        expect(
          utf8.decode(desktopPeer.receivedUploads.single.chunkBytes),
          equals('iroh-quic-data'),
        );
        expect(hub.relayUploadRequests, equals(0));

        // 4. Raw file download over IrohBinaryTransferChannel (zero Relay HTTP).
        final downloaded = await ctrl.fetchRemoteFileBytes(
          nodeId: 'desktop-1',
          path: 'README.md',
          workspacePath: '/workspace/demo',
        );
        expect(utf8.decode(downloaded.bytes), equals('hello-over-iroh-quic'));
        expect(desktopPeer.receivedRawReads, hasLength(1));
        expect(hub.relayRawFileRequests, equals(0));
      },
    );

    test(
      '3s Direct UDP upgrade timeout closes iroh connection and stays on Relay WS (FakeAsync)',
      () {
        fakeAsync((async) {
          final now = DateTime.utc(2026, 12, 25, 10);
          DateTime fakeClock() => now.add(async.elapsed);

          final identityStore = MemoryPdaPeerIdentityStore(
            initialSeed: _seed(0x51),
          );
          final trustStore = PdaPeerTrustStore(
            directoryProvider: () async =>
                throw UnsupportedError('in-memory trust store'),
            clock: fakeClock,
          );

          _FakeIrohConnection? createdClientConn;
          final fakeBackend = _FakeIrohBackend(
            onDial: (endpoint, call) async {
              final pair = _FakeIrohConnection.createPair(
                clientEndpointId: endpoint.localEndpointId,
                serverEndpointId: call.remoteEndpointId,
                // Stays Relay-only forever -> must time out after 3.0 s.
                initialClientPaths: <IrohPathSnapshot>[
                  IrohPathSnapshot(
                    isDirect: false,
                    rttMs: 95,
                    relayUrl: _kRelayExampleUrl,
                    observedAt: fakeClock(),
                  ),
                ],
              );
              createdClientConn = pair.client;
              return pair.client;
            },
          );

          // Pre-seed trust record synchronously inside FakeAsync.
          trustStore.cache.upsert(
            PeerTrustRecord(
              nodeId: 'desktop-1',
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
              irohEndpointId: _kDesktopPeerKey,
              irohRelayUrl: _kRelayExampleUrl,
              trustedAt: fakeClock(),
            ),
          );

          final bridge = PdaIrohRouteBridge(
            peerIdentityStore: identityStore,
            peerTrustStore: trustStore,
            getConfiguredIrohRelayUrl: () => _kRelayExampleUrl,
            backend: fakeBackend,
            isWebOverride: false,
            directUpgradeBudget: kDefaultIrohDirectUpgradeBudget,
            clock: fakeClock,
          );
          final coordinator = PeerRouteCoordinator(
            connectors: <HubTransportConnector>[bridge],
            irohDirectBudget: kDefaultIrohDirectUpgradeBudget,
            clock: fakeClock,
          );

          // Install an always-warm Relay WS fallback link.
          final relayFallback = _FakeRelayFallbackChannel();
          coordinator.setFallbackLink(
            HubBoundLink(frameChannel: relayFallback),
          );

          HubBoundLink? resolvedLink;
          unawaited(
            coordinator
                .probeRoute(
                  PeerRouteCandidate(
                    nodeId: 'desktop-1',
                    peerPublicKey: _kDesktopPeerKey,
                    directHints: PeerDirectHints(
                      irohEndpointId: _kDesktopPeerKey,
                      irohRelayUrl: _kRelayExampleUrl,
                    ),
                  ),
                  trigger: ProbeTrigger.manual,
                )
                .then((link) => resolvedLink = link),
          );

          // Flush bind + dial microtasks; connection exists and is still Relay-only.
          async.flushMicrotasks();
          expect(createdClientConn, isNotNull);
          expect(createdClientConn!.isClosed, isFalse);

          // Before 3.0 s: still awaiting Direct UDP upgrade.
          async.elapse(const Duration(milliseconds: 2999));
          expect(createdClientConn!.isClosed, isFalse);
          expect(resolvedLink, isNull);

          // At 3.0 s: iroh connection is actively closed (no double-relaying)
          // and PeerRouteCoordinator stays seamlessly on Relay WS fallback.
          async.elapse(const Duration(milliseconds: 1));
          async.flushMicrotasks();
          expect(createdClientConn!.isClosed, isTrue);
          expect(createdClientConn!.closeReason, equals('direct_upgrade_timeout'));
          expect(resolvedLink, isNotNull);
          expect(resolvedLink!.kind, equals(HubTransportKind.relayWs));
          expect(
            coordinator.activeKindFor('desktop-1'),
            equals(HubTransportKind.relayWs),
          );

          unawaited(bridge.dispose());
          unawaited(coordinator.dispose());
          unawaited(relayFallback.close());
          async.flushMicrotasks();
        });
      },
    );

    test(
      'NetworkCallback Wi-Fi -> 5G and app resume invoke endpoint.notifyNetworkChanged() and trigger probe',
      () async {
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x61),
        );
        final tempDir = await Directory.systemTemp.createTemp('plg43_net_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
            ),
          ],
          revocationEpoch: 1,
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'desktop-1',
            deviceId: 'desktop-1',
            name: 'Desktop',
            kind: 'desktop',
            online: true,
            peerPublicKey: _kDesktopPeerKey,
            directHints: PeerDirectHints(
              irohEndpointId: _kDesktopPeerKey,
              irohRelayUrl: _kRelayExampleUrl,
            ),
          ),
        );

        final fakeBackend = _FakeIrohBackend();
        final lanBridge = _FakeLanNetworkBridge();
        final ctrl = _createTestController(
          initialSettings: const PdaSettings(irohRelayUrl: _kRelayExampleUrl),
          identityStore: identityStore,
          trustStore: trustStore,
          irohBackend: fakeBackend,
          lanBridge: lanBridge,
        );
        addTearDown(ctrl.dispose);

        await ctrl.init(autoConnect: false);
        final firstLink = await ctrl.probePeerRoute(
          'desktop-1',
          trigger: ProbeTrigger.manual,
        );
        expect(firstLink?.kind, equals(HubTransportKind.irohP2p));

        final ep = fakeBackend.boundEndpoints.single;
        expect(ep.notifyNetworkChangedCount, equals(0));
        expect(ep.dialCalls, hasLength(1));

        // Wi-Fi -> 5G OS network callback triggers notifyNetworkChanged + probe.
        lanBridge.emitNetworkChange('cellular:5g');
        await pumpEventQueue();
        expect(ep.notifyNetworkChangedCount, equals(1));
        expect(ep.dialCalls.length, greaterThanOrEqualTo(2));

        // App resume also nudges iroh endpoint to refresh UDP paths.
        ctrl.handleAppResumed();
        await pumpEventQueue();
        expect(ep.notifyNetworkChangedCount, equals(2));
      },
    );

    test(
      'revocation aborts in-flight iroh upload without Relay fallback and closes active iroh link',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x71),
        );
        final mobilePubKey = await identityStore.getPublicKeyHex();
        final tempDir = await Directory.systemTemp.createTemp('plg43_revoke_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );

        final hub = await _TestRelayHubServer.start(
          trustedPeers: <Map<String, Object?>>[
            <String, Object?>{
              'deviceId': 'desktop-1',
              'peerPublicKey': _kDesktopPeerKey,
              'name': 'Desktop',
              'role': 'host',
            },
          ],
          nodes: <Map<String, Object?>>[
            <String, Object?>{
              'nodeId': 'desktop-1',
              'deviceId': 'desktop-1',
              'name': 'Desktop',
              'kind': 'desktop',
              'online': true,
              'peerPublicKey': _kDesktopPeerKey,
              'directHints': <String, Object?>{
                'irohEndpointId': _kDesktopPeerKey,
                'irohRelayUrl': _kRelayExampleUrl,
              },
            },
          ],
        );
        addTearDown(hub.close);

        final uploadStarted = Completer<void>();
        final hangUpload = Completer<HubFileTransferChunkResult>();
        final desktopPeer = _FakeDesktopIrohPeer(
          nodeId: 'desktop-1',
          desktopPublicKey: _kDesktopPeerKey,
          mobilePublicKey: mobilePubKey,
          onControlFrame: (env, ch) {
            if (env.type == HubMessageType.nodeFileTransferInit) {
              ch.sendEncoded(
                jsonEncode(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'desktop-1',
                    correlationId: env.id,
                    payload: <String, Object?>{
                      'transferId': env.payload['transferId'],
                      'chunkSize': 1024,
                      'maxBytes': 1024 * 1024,
                      'resumeOffset': 0,
                    },
                  ).toJson(),
                ),
              );
            }
          },
          onUploadChunk: (_, _) {
            if (!uploadStarted.isCompleted) uploadStarted.complete();
            return hangUpload.future;
          },
        );
        addTearDown(desktopPeer.dispose);

        _FakeIrohConnection? activeConn;
        final fakeBackend = _FakeIrohBackend(
          onDial: (endpoint, call) async {
            final pair = _FakeIrohConnection.createPair(
              clientEndpointId: endpoint.localEndpointId,
              serverEndpointId: call.remoteEndpointId,
              initialClientPaths: <IrohPathSnapshot>[
                IrohPathSnapshot(
                  isDirect: true,
                  rttMs: 12,
                  remoteAddr: '198.51.100.77:41641',
                  observedAt: DateTime.utc(2026, 12, 25, 10),
                ),
              ],
            );
            activeConn = pair.client;
            await desktopPeer.attachServerConnection(pair.server);
            return pair.client;
          },
        );

        final ctrl = _createTestController(
          initialSettings: PdaSettings(
            serverUrl: hub.baseUrl,
            token: 'test-token',
            deviceId: 'mobile-phone',
            deviceName: 'Test Phone',
          ),
          identityStore: identityStore,
          trustStore: trustStore,
          irohBackend: fakeBackend,
          fileBytesReaderOverride: (_) async => utf8.encode('secret-payload'),
        );
        addTearDown(ctrl.dispose);

        await ctrl.init(autoConnect: false);
        await ctrl.connect();
        await ctrl.syncPeerIdentityAndTrust(force: true);
        await pumpEventQueue();

        final link = await ctrl.probePeerRoute(
          'desktop-1',
          trigger: ProbeTrigger.manual,
        );
        expect(link?.kind, equals(HubTransportKind.irohP2p));
        expect(activeConn!.isClosed, isFalse);

        // Begin in-flight attachment upload over iroh.
        final uploadFuture = ctrl.uploadAttachmentToRemoteNode(
          nodeId: 'desktop-1',
          sessionId: 'sess-1',
          localPath: '/tmp/secret.bin',
          filename: 'secret.bin',
          transferId: 'xfer-revoke-1',
        );
        await uploadStarted.future;

        // Server revokes desktop-1 at epoch 2.
        hub.revocationEpoch = 2;
        hub.trustedPeers = <Map<String, Object?>>[];
        final uploadErrorFuture = expectLater(
          uploadFuture,
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'peer_revoked',
            ),
          ),
        );
        await ctrl.syncPeerIdentityAndTrust(force: true);
        await uploadErrorFuture;

        expect(activeConn!.isClosed, isTrue);
        expect(hub.relayUploadRequests, equals(0));
        expect(
          ctrl.activeTransportKindFor('desktop-1'),
          equals(HubTransportKind.relayWs),
        );
      },
    );

    test(
      'setIrohRelayUrl change, unpair(), and dispose() tear down iroh links & close endpoint cleanly',
      () async {
        final identityStore = MemoryPdaPeerIdentityStore(
          initialSeed: _seed(0x81),
        );
        final tempDir = await Directory.systemTemp.createTemp('plg43_life_');
        addTearDown(() => tempDir.delete(recursive: true));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
            ),
          ],
          revocationEpoch: 1,
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'desktop-1',
            deviceId: 'desktop-1',
            name: 'Desktop',
            kind: 'desktop',
            online: true,
            peerPublicKey: _kDesktopPeerKey,
            directHints: PeerDirectHints(irohEndpointId: _kDesktopPeerKey),
          ),
        );

        final createdConns = <_FakeIrohConnection>[];
        final fakeBackend = _FakeIrohBackend(
          onDial: (endpoint, call) async {
            final pair = _FakeIrohConnection.createPair(
              clientEndpointId: endpoint.localEndpointId,
              serverEndpointId: call.remoteEndpointId,
              initialClientPaths: <IrohPathSnapshot>[
                IrohPathSnapshot(
                  isDirect: true,
                  rttMs: 15,
                  remoteAddr: '198.51.100.88:41641',
                  observedAt: DateTime.utc(2026, 12, 25, 10),
                ),
              ],
            );
            createdConns.add(pair.client);
            return pair.client;
          },
        );

        final ctrl = _createTestController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok',
            deviceId: 'mobile-phone',
            irohRelayUrl: _kRelayExampleUrl,
          ),
          identityStore: identityStore,
          trustStore: trustStore,
          irohBackend: fakeBackend,
        );

        await ctrl.init(autoConnect: false);
        final link1 = await ctrl.probePeerRoute(
          'desktop-1',
          trigger: ProbeTrigger.manual,
        );
        expect(link1?.kind, equals(HubTransportKind.irohP2p));
        expect(fakeBackend.boundEndpoints, hasLength(1));
        final ep1 = fakeBackend.boundEndpoints[0];
        expect(ep1.closed, isFalse);

        // Changing irohRelayUrl tears down active link & closes old endpoint.
        await ctrl.setIrohRelayUrl(_kRelayAltUrl);
        expect(ep1.closed, isTrue);
        expect(createdConns.first.isClosed, isTrue);
        expect(ctrl.irohRouteBridge!.hasBoundEndpoint, isFalse);

        // Next probe rebinds cleanly against the new relay URL.
        final link2 = await ctrl.probePeerRoute(
          'desktop-1',
          trigger: ProbeTrigger.manual,
        );
        expect(link2?.kind, equals(HubTransportKind.irohP2p));
        expect(fakeBackend.boundEndpoints, hasLength(2));
        final ep2 = fakeBackend.boundEndpoints[1];
        expect(ep2.config.customRelayUrl, equals(_kRelayAltUrl));
        expect(ep2.closed, isFalse);

        // unpair() closes endpoint and active link cleanly.
        await ctrl.unpair();
        expect(ep2.closed, isTrue);
        expect(createdConns[1].isClosed, isTrue);
        expect(ctrl.irohRouteBridge!.hasBoundEndpoint, isFalse);

        // Re-trust & bind a third endpoint, then verify dispose() closes it.
        await trustStore.reconcileTrustedPeers(
          peers: const <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'desktop-1',
              peerPublicKey: _kDesktopPeerKey,
            ),
          ],
          revocationEpoch: 1,
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'desktop-1',
            deviceId: 'desktop-1',
            name: 'Desktop',
            kind: 'desktop',
            online: true,
            peerPublicKey: _kDesktopPeerKey,
            directHints: PeerDirectHints(irohEndpointId: _kDesktopPeerKey),
          ),
        );
        final link3 = await ctrl.probePeerRoute(
          'desktop-1',
          trigger: ProbeTrigger.manual,
        );
        expect(link3?.kind, equals(HubTransportKind.irohP2p));
        final ep3 = fakeBackend.boundEndpoints[2];
        expect(ep3.closed, isFalse);

        ctrl.dispose();
        await pumpEventQueue();
        expect(ep3.closed, isTrue);
      },
    );
  });

  group('SettingsScreen irohRelayUrl UI', () {
    testWidgets('validates and saves optional https:// irohRelayUrl', (
      tester,
    ) async {
      useNarrowPhoneViewport(tester);
      final identityStore = MemoryPdaPeerIdentityStore(
        initialSeed: _seed(0x91),
      );
      final trustStore = PdaPeerTrustStore(
        directoryProvider: () async =>
            throw UnsupportedError('in-memory trust store'),
      );
      final ctrl = _createTestController(
        initialSettings: const PdaSettings(),
        identityStore: identityStore,
        trustStore: trustStore,
      );
      addTearDown(ctrl.dispose);
      await ctrl.init(autoConnect: false);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: AccentPreset.all.first.id,
          ),
          home: SettingsScreen(controller: ctrl),
        ),
      );
      await tester.pump();

      final fieldFinder = find.byKey(
        const ValueKey<String>('settings-iroh-relay-url-field'),
      );
      final saveFinder = find.byKey(
        const ValueKey<String>('settings-iroh-relay-url-save'),
      );
      await tester.scrollUntilVisible(
        fieldFinder,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await Scrollable.ensureVisible(
        tester.element(saveFinder),
        alignment: 0.5,
      );
      await tester.pump();

      // Rejects invalid http:// URL with inline error and does not mutate setting.
      await tester.enterText(fieldFinder, 'http://relay.example.com');
      await tester.tap(saveFinder);
      await tester.pump();
      expect(ctrl.irohRelayUrl, isEmpty);
      expect(
        find.byKey(const ValueKey<String>('settings-iroh-relay-url-feedback')),
        findsOneWidget,
      );

      // Saves valid https:// URL.
      await Scrollable.ensureVisible(
        tester.element(saveFinder),
        alignment: 0.5,
      );
      await tester.pump();
      await tester.enterText(fieldFinder, _kRelayExampleUrl);
      await tester.tap(saveFinder);
      await tester.pump();
      expect(ctrl.irohRelayUrl, equals(_kRelayExampleUrl));
    });
  });
}

final class _FakeRelayFallbackChannel implements HubFrameChannel {
  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  bool _open = true;

  @override
  String get channelId => 'fake-relay-fallback';

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  @override
  String? get pinnedNodeId => null;

  @override
  bool get isOpen => _open;

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {}

  @override
  Future<void> close([int? code, String? reason]) async {
    _open = false;
    await _incoming.close();
    await _health.close();
  }
}
