import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/lan_direct_hub_connector.dart';
import 'package:polyglot_mobile/state/lan_mdns_discovery.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_peer_identity_store.dart';
import 'package:polyglot_mobile/state/pda_peer_trust_store.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_keep_alive_bridge.dart';
import '../support/fake_phone_use_backend.dart';

Uint8List _seed(int base) =>
    Uint8List.fromList(List<int>.generate(32, (i) => (base + i) & 0xff));

// ---------------------------------------------------------------------------
// Minimal pure-Dart ECDSA P-256 (secp256r1) + ASN.1 DER self-signed X.509 v3
// cert builder so real loopback `HttpServer.bindSecure` TLS 1.3 tests run
// offline with zero external `openssl` binary dependency across OSes.
// ---------------------------------------------------------------------------

final BigInt _p256P = BigInt.parse(
  'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
  radix: 16,
);
final BigInt _p256A = _p256P - BigInt.from(3);
final BigInt _p256N = BigInt.parse(
  'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
  radix: 16,
);
final BigInt _p256Gx = BigInt.parse(
  '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
  radix: 16,
);
final BigInt _p256Gy = BigInt.parse(
  '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
  radix: 16,
);

BigInt _modP(BigInt v) {
  final r = v % _p256P;
  return r.isNegative ? r + _p256P : r;
}

BigInt _modN(BigInt v) {
  final r = v % _p256N;
  return r.isNegative ? r + _p256N : r;
}

({BigInt x, BigInt y})? _p256Add(
  ({BigInt x, BigInt y})? p1,
  ({BigInt x, BigInt y})? p2,
) {
  if (p1 == null) return p2;
  if (p2 == null) return p1;
  if (p1.x == p2.x) {
    if (_modP(p1.y + p2.y) == BigInt.zero) return null;
    final num = _modP(BigInt.from(3) * p1.x * p1.x + _p256A);
    final den = _modP(BigInt.two * p1.y).modInverse(_p256P);
    final lam = _modP(num * den);
    final x3 = _modP(lam * lam - BigInt.two * p1.x);
    final y3 = _modP(lam * (p1.x - x3) - p1.y);
    return (x: x3, y: y3);
  }
  final num = _modP(p2.y - p1.y);
  final den = _modP(p2.x - p1.x).modInverse(_p256P);
  final lam = _modP(num * den);
  final x3 = _modP(lam * lam - p1.x - p2.x);
  final y3 = _modP(lam * (p1.x - x3) - p1.y);
  return (x: x3, y: y3);
}

({BigInt x, BigInt y}) _p256ScalarMul(BigInt k, ({BigInt x, BigInt y}) point) {
  ({BigInt x, BigInt y})? res;
  ({BigInt x, BigInt y})? addend = point;
  var scalar = k;
  while (scalar > BigInt.zero) {
    if (scalar.isOdd) {
      res = _p256Add(res, addend);
    }
    addend = _p256Add(addend, addend);
    scalar >>= 1;
  }
  return res!;
}

BigInt _bytesToBigInt(List<int> bytes) {
  var out = BigInt.zero;
  for (final b in bytes) {
    out = (out << 8) | BigInt.from(b & 0xff);
  }
  return out;
}

List<int> _bigIntTo32Bytes(BigInt value) {
  final out = List<int>.filled(32, 0);
  var v = value;
  for (var i = 31; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v >>= 8;
  }
  return out;
}

List<int> _derLength(int length) {
  if (length < 0x80) return <int>[length];
  final bytes = <int>[];
  var v = length;
  while (v > 0) {
    bytes.insert(0, v & 0xff);
    v >>= 8;
  }
  return <int>[0x80 | bytes.length, ...bytes];
}

List<int> _derTag(int tag, List<int> content) => <int>[
  tag,
  ..._derLength(content.length),
  ...content,
];

List<int> _derSeq(List<List<int>> items) =>
    _derTag(0x30, <int>[for (final item in items) ...item]);

List<int> _derSet(List<List<int>> items) =>
    _derTag(0x31, <int>[for (final item in items) ...item]);

List<int> _derIntBytes(List<int> rawUnsigned) {
  var start = 0;
  while (start < rawUnsigned.length - 1 && rawUnsigned[start] == 0) {
    start++;
  }
  final trimmed = rawUnsigned.sublist(start);
  if (trimmed.isEmpty) return _derTag(0x02, const <int>[0]);
  if ((trimmed[0] & 0x80) != 0) {
    return _derTag(0x02, <int>[0x00, ...trimmed]);
  }
  return _derTag(0x02, trimmed);
}

List<int> _derInt(int value) {
  if (value == 0) return _derTag(0x02, const <int>[0]);
  final bytes = <int>[];
  var v = value;
  while (v > 0) {
    bytes.insert(0, v & 0xff);
    v >>= 8;
  }
  return _derIntBytes(bytes);
}

List<int> _derOid(List<int> arcs) {
  final out = <int>[arcs[0] * 40 + arcs[1]];
  for (var i = 2; i < arcs.length; i++) {
    var v = arcs[i];
    final tmp = <int>[v & 0x7f];
    v >>= 7;
    while (v > 0) {
      tmp.insert(0, (v & 0x7f) | 0x80);
      v >>= 7;
    }
    out.addAll(tmp);
  }
  return _derTag(0x06, out);
}

List<int> _derBitString(List<int> bytes) => _derTag(0x03, <int>[0x00, ...bytes]);

List<int> _derOctetString(List<int> bytes) => _derTag(0x04, bytes);

List<int> _derUtf8String(String text) => _derTag(0x0c, utf8.encode(text));

List<int> _derUtcTime(String yyMmDdHhMmSsZ) =>
    _derTag(0x17, ascii.encode(yyMmDdHhMmSsZ));

String _wrapPem(String label, List<int> der) {
  final b64 = base64Encode(der);
  final buf = StringBuffer('-----BEGIN $label-----\n');
  for (var i = 0; i < b64.length; i += 64) {
    final end = (i + 64 < b64.length) ? i + 64 : b64.length;
    buf.writeln(b64.substring(i, end));
  }
  buf.writeln('-----END $label-----');
  return buf.toString();
}

Future<({String certPem, String keyPem, String certFingerprint})>
_generateSelfSignedP256Cert({
  String commonName = 'polyglot-lan-test',
  int seedBase = 0x77,
}) async {
  final d = _modN(_bytesToBigInt(_seed(seedBase)) + BigInt.one);
  final g = (x: _p256Gx, y: _p256Gy);
  final pub = _p256ScalarMul(d, g);
  final dBytes = _bigIntTo32Bytes(d);
  final uncompressedPub = <int>[
    0x04,
    ..._bigIntTo32Bytes(pub.x),
    ..._bigIntTo32Bytes(pub.y),
  ];

  // OIDs: id-ecPublicKey, prime256v1, ecdsa-with-SHA256, CN
  final oidEcPublicKey = _derOid(const <int>[1, 2, 840, 10045, 2, 1]);
  final oidPrime256v1 = _derOid(const <int>[1, 2, 840, 10045, 3, 1, 7]);
  final oidEcdsaSha256 = _derOid(const <int>[1, 2, 840, 10045, 4, 3, 2]);
  final oidCommonName = _derOid(const <int>[2, 5, 4, 3]);

  // PKCS#8 PrivateKeyInfo wrapping SEC1 ECPrivateKey
  final ecPrivateKey = _derSeq(<List<int>>[
    _derInt(1),
    _derOctetString(dBytes),
    _derTag(0xa1, _derBitString(uncompressedPub)),
  ]);
  final pkcs8Der = _derSeq(<List<int>>[
    _derInt(0),
    _derSeq(<List<int>>[oidEcPublicKey, oidPrime256v1]),
    _derOctetString(ecPrivateKey),
  ]);

  // X.509 v3 TBSCertificate
  final sigAlg = _derSeq(<List<int>>[oidEcdsaSha256]);
  final name = _derSeq(<List<int>>[
    _derSet(<List<int>>[
      _derSeq(<List<int>>[oidCommonName, _derUtf8String(commonName)]),
    ]),
  ]);
  final validity = _derSeq(<List<int>>[
    _derUtcTime('250101000000Z'),
    _derUtcTime('350101000000Z'),
  ]);
  final spki = _derSeq(<List<int>>[
    _derSeq(<List<int>>[oidEcPublicKey, oidPrime256v1]),
    _derBitString(uncompressedPub),
  ]);
  final tbsDer = _derSeq(<List<int>>[
    _derTag(0xa0, _derInt(2)), // v3
    _derInt(0x10203040 + seedBase),
    sigAlg,
    name,
    validity,
    name,
    spki,
  ]);

  // Deterministic ECDSA-SHA256 signature over TBSCertificate
  final z = _bytesToBigInt(sha256.convert(tbsDer).bytes);
  final k = _modN(_bytesToBigInt(sha256.convert(<int>[...dBytes, ...tbsDer]).bytes) + BigInt.one);
  final rPoint = _p256ScalarMul(k, g);
  final r = _modN(rPoint.x);
  final s = _modN(k.modInverse(_p256N) * (z + r * d));
  final ecdsaSigDer = _derSeq(<List<int>>[
    _derIntBytes(_bigIntTo32Bytes(r)),
    _derIntBytes(_bigIntTo32Bytes(s)),
  ]);
  final certDer = _derSeq(<List<int>>[
    tbsDer,
    sigAlg,
    _derBitString(ecdsaSigDer),
  ]);

  return (
    certPem: _wrapPem('CERTIFICATE', certDer),
    keyPem: _wrapPem('PRIVATE KEY', pkcs8Der),
    certFingerprint: sha256.convert(certDer).toString().toLowerCase(),
  );
}

// ---------------------------------------------------------------------------
// Real loopback TLS 1.3 LAN Direct test server stub mirroring C1a protocol.
// ---------------------------------------------------------------------------

final class _LoopbackLanServerStub {
  _LoopbackLanServerStub._({
    required this.server,
    required this.certFingerprint,
    required this.serverIdentity,
    required this.nodeId,
    required this.deviceId,
    required this.httpFileToken,
  });

  final HttpServer server;
  final String certFingerprint;
  final PdaPeerIdentity serverIdentity;
  final String nodeId;
  final String deviceId;
  final String httpFileToken;

  int wsUpgradeCount = 0;
  String? lastClientAuthDeviceId;
  String? lastUploadRawPath;
  Future<void> Function(HttpRequest req)? customUploadHandler;
  final List<HubEnvelope> receivedFrames = <HubEnvelope>[];
  final List<WebSocket> sockets = <WebSocket>[];
  final Map<String, ({Uint8List bytes, String mimeType, String etag})> files =
      <String, ({Uint8List bytes, String mimeType, String etag})>{};
  final Map<String, List<int>> uploadedChunks = <String, List<int>>{};

  String get endpoint => '127.0.0.1:${server.port}';

  static Future<_LoopbackLanServerStub> start({
    required PdaPeerIdentity serverIdentity,
    required String expectedClientPublicKeyHex,
    String nodeId = 'node-desktop-lan',
    String deviceId = 'dev-desktop-lan',
    String httpFileToken =
        'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90',
    bool tamperServerSignature = false,
    bool reflectClientSignature = false,
    HubEnvelope? immediatePostReadyEnvelope,
  }) async {
    final cert = await _generateSelfSignedP256Cert();
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(cert.certPem))
      ..usePrivateKeyBytes(utf8.encode(cert.keyPem));
    final httpServer = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      ctx,
    );

    final stub = _LoopbackLanServerStub._(
      server: httpServer,
      certFingerprint: cert.certFingerprint,
      serverIdentity: serverIdentity,
      nodeId: nodeId,
      deviceId: deviceId,
      httpFileToken: httpFileToken,
    );

    httpServer.listen((req) async {
      if (req.uri.path == kLanDirectWsPath &&
          WebSocketTransformer.isUpgradeRequest(req)) {
        stub.wsUpgradeCount++;
        final ws = await WebSocketTransformer.upgrade(req);
        stub.sockets.add(ws);
        await stub._handleWs(
          ws,
          expectedClientPublicKeyHex: expectedClientPublicKeyHex,
          tamperServerSignature: tamperServerSignature,
          reflectClientSignature: reflectClientSignature,
          immediatePostReadyEnvelope: immediatePostReadyEnvelope,
        );
        return;
      }

      // Same-port authorized HTTPS file endpoints.
      final authHeader =
          req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (authHeader != 'Bearer ${stub.httpFileToken}') {
        req.response
          ..statusCode = HttpStatus.unauthorized
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(const <String, Object?>{'error': 'unauthorized'}));
        await req.response.close();
        return;
      }

      if (req.method == 'GET' &&
          req.uri.path == '/v1/nodes/${stub.nodeId}/files/raw') {
        final key = req.uri.queryParameters['path'] ??
            '${req.uri.queryParameters['sessionId']}/${req.uri.queryParameters['entryId']}/${req.uri.queryParameters['assetId']}';
        final entry = stub.files[key];
        if (entry == null) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        final ifNoneMatch =
            req.headers.value(HttpHeaders.ifNoneMatchHeader)?.trim() ?? '';
        if (ifNoneMatch.isNotEmpty && ifNoneMatch == entry.etag) {
          req.response
            ..statusCode = HttpStatus.notModified
            ..headers.set(HttpHeaders.etagHeader, entry.etag);
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.set(HttpHeaders.contentTypeHeader, entry.mimeType)
          ..headers.set(HttpHeaders.etagHeader, entry.etag)
          ..contentLength = entry.bytes.length
          ..add(entry.bytes);
        await req.response.close();
        return;
      }

      final uploadMatch = RegExp(
        r'^/v1/nodes/([^/]+)/transfers/([^/]+)/chunks$',
      ).firstMatch(req.uri.path);
      if (req.method == 'PUT' && uploadMatch != null) {
        stub.lastUploadRawPath = req.uri.path;
        final customHandler = stub.customUploadHandler;
        if (customHandler != null) {
          await customHandler(req);
          return;
        }
        final transferId = Uri.decodeComponent(uploadMatch.group(2)!);
        final offset = int.tryParse(req.uri.queryParameters['offset'] ?? '') ?? 0;
        final builder = BytesBuilder(copy: false);
        await for (final chunk in req) {
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        stub.uploadedChunks.putIfAbsent(transferId, () => <int>[]).addAll(bytes);
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{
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

  Future<void> _handleWs(
    WebSocket ws, {
    required String expectedClientPublicKeyHex,
    required bool tamperServerSignature,
    required bool reflectClientSignature,
    required HubEnvelope? immediatePostReadyEnvelope,
  }) async {
    const serverNonce =
        '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
    final challenge = DirectChallengePayload(
      protocolVersion: kHubProtocolVersion,
      nodeId: nodeId,
      deviceId: deviceId,
      peerPublicKey: serverIdentity.publicKeyHex,
      certFingerprint: certFingerprint,
      serverNonce: serverNonce,
      revocationEpoch: 3,
    );
    ws.add(
      jsonEncode(
        HubEnvelope(
          type: DirectAuthMessageType.challenge,
          nodeId: nodeId,
          payload: challenge.toJson(),
        ).toJson(),
      ),
    );

    var authed = false;
    ws.listen((raw) async {
      if (raw is! String) return;
      final env = HubEnvelope.fromJson(
        (jsonDecode(raw) as Map<Object?, Object?>).map(
          (k, v) => MapEntry(k.toString(), v),
        ),
      );
      if (!authed) {
        if (env.type != DirectAuthMessageType.auth) {
          await ws.close(4401, 'expected_auth');
          return;
        }
        final auth = DirectAuthPayload.fromJson(env.payload);
        lastClientAuthDeviceId = auth.deviceId;
        final transcript = DirectAuthTranscript(
          certFingerprint: certFingerprint,
          serverNonce: serverNonce,
          clientNonce: auth.clientNonce,
        );
        final validClient =
            auth.peerPublicKey == expectedClientPublicKeyHex &&
            await verifyEd25519HexSignature(
              publicKeyHex: expectedClientPublicKeyHex,
              message: transcript.toClientSigningBytes(),
              signatureHex: auth.signature,
            );
        if (!validClient) {
          await ws.close(4401, 'bad_client_auth');
          return;
        }
        var serverSig = await serverIdentity.signDirectTranscript(
          transcript.toServerSigningBytes(),
        );
        if (reflectClientSignature) {
          serverSig = auth.signature;
        } else if (tamperServerSignature) {
          final flippedFirst = serverSig.startsWith('0') ? '1' : '0';
          serverSig = '$flippedFirst${serverSig.substring(1)}';
        }
        final readyPayload = DirectReadyPayload(
          nodeId: nodeId,
          deviceId: deviceId,
          peerPublicKey: serverIdentity.publicKeyHex,
          serverSignature: serverSig,
          revocationEpoch: 3,
          accepted: true,
        ).toJson();
        readyPayload['httpFileToken'] = httpFileToken;
        ws.add(
          jsonEncode(
            HubEnvelope(
              type: DirectAuthMessageType.ready,
              nodeId: nodeId,
              payload: readyPayload,
            ).toJson(),
          ),
        );
        authed = true;
        if (immediatePostReadyEnvelope != null) {
          ws.add(jsonEncode(immediatePostReadyEnvelope.toJson()));
        }
        return;
      }
      receivedFrames.add(env);
      if (env.type == HubMessageType.nodeSessionsList) {
        ws.add(
          jsonEncode(
            HubEnvelope(
              type: HubMessageType.ack,
              nodeId: nodeId,
              correlationId: env.id,
              payload: const <String, Object?>{'detail': 'ok'},
            ).toJson(),
          ),
        );
      }
    });
  }

  Future<void> closeAllSockets() async {
    for (final ws in sockets.toList(growable: false)) {
      try {
        await ws.close(WebSocketStatus.goingAway, 'server_drop');
      } catch (_) {}
    }
    sockets.clear();
  }

  Future<void> close() async {
    await closeAllSockets();
    await server.close(force: true);
  }
}

// ---------------------------------------------------------------------------
// Deterministic fake platform bridge for mDNS / MulticastLock / NetworkCallback
// ---------------------------------------------------------------------------

final class _FakeLanNetworkPlatformBridge implements LanNetworkPlatformBridge {
  final StreamController<String> _networkController =
      StreamController<String>.broadcast();
  StreamController<LanMdnsServiceRecord>? _activeMdnsController;

  int acquireCount = 0;
  int releaseCount = 0;
  int heldLocks = 0;
  int maxConcurrentLocks = 0;
  int discoverStartCount = 0;
  int stopDiscoveryCount = 0;
  Duration? lastRequestedTimeout;
  String? lastServiceType;
  bool disposed = false;

  void Function(StreamController<LanMdnsServiceRecord> controller)?
  onDiscoverStarted;

  @override
  Stream<String> get networkChanges => _networkController.stream;

  void emitNetworkChange(String networkKey) {
    if (!_networkController.isClosed) {
      _networkController.add(networkKey);
    }
  }

  @override
  Future<String?> getCurrentNetworkKey() async => 'wifi:test';

  @override
  Future<bool> acquireMulticastLock({String tag = 'polyglot_mdns'}) async {
    acquireCount++;
    heldLocks++;
    if (heldLocks > maxConcurrentLocks) {
      maxConcurrentLocks = heldLocks;
    }
    return true;
  }

  @override
  Future<void> releaseMulticastLock() async {
    releaseCount++;
    heldLocks--;
  }

  @override
  Stream<LanMdnsServiceRecord> discoverServices({
    required String serviceType,
    required Duration timeout,
  }) {
    discoverStartCount++;
    lastServiceType = serviceType;
    lastRequestedTimeout = timeout;
    _activeMdnsController = StreamController<LanMdnsServiceRecord>.broadcast(
      onListen: () {
        onDiscoverStarted?.call(_activeMdnsController!);
      },
    );
    return _activeMdnsController!.stream;
  }

  @override
  Future<void> stopDiscovery() async {
    stopDiscoveryCount++;
    final ctrl = _activeMdnsController;
    _activeMdnsController = null;
    if (ctrl != null && !ctrl.isClosed) {
      await ctrl.close();
    }
  }

  @override
  void dispose() {
    disposed = true;
    unawaited(_networkController.close());
    unawaited(_activeMdnsController?.close());
    _activeMdnsController = null;
    unawaited(stopDiscovery());
  }
}

final class _FakeFrameChannel implements HubFrameChannel {
  _FakeFrameChannel({
    required this.channelId,
    required this.kind,
    this.pinnedNodeId,
  });

  @override
  final String channelId;
  @override
  final HubTransportKind kind;
  @override
  final String? pinnedNodeId;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  bool _open = true;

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
    if (!_open) return;
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(kind: kind, connected: false, failureReason: reason),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

final class _FakeDirectConnector implements HubTransportConnector {
  _FakeDirectConnector({required this.onConnect});

  final Future<HubBoundLink> Function(
    PeerRouteCandidate candidate,
    ProbeTrigger trigger,
  )
  onConnect;

  final List<({String nodeId, String? networkId, ProbeTrigger trigger})>
  attempts = <({String nodeId, String? networkId, ProbeTrigger trigger})>[];

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  @override
  bool canConnect(PeerRouteCandidate candidate) => true;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) {
    attempts.add((
      nodeId: candidate.nodeId,
      networkId: candidate.networkId,
      trigger: trigger,
    ));
    return onConnect(candidate, trigger);
  }
}

void main() {
  group('LanDirectHubConnector (real loopback TLS 1.3 + mutual Ed25519)', () {
    HttpOverrides? savedOverrides;
    late Directory tempDir;
    late MemoryPdaPeerIdentityStore clientIdentityStore;
    late PdaPeerIdentity clientIdentity;
    late PdaPeerIdentity serverIdentity;
    late PdaPeerTrustStore trustStore;

    setUp(() async {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      tempDir = Directory.systemTemp.createTempSync('plg42_lan_test_');
      clientIdentityStore = MemoryPdaPeerIdentityStore(initialSeed: _seed(0x11));
      clientIdentity = await clientIdentityStore.loadOrCreate();
      serverIdentity = await PdaPeerIdentity.fromSeed(_seed(0x22));
      trustStore = PdaPeerTrustStore(directoryProvider: () async => tempDir);
      await trustStore.load();
    });

    tearDown(() async {
      HttpOverrides.global = savedOverrides;
      await trustStore.save();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    Future<void> seedTrustedDesktop({
      required String certFingerprint,
      required List<String> lanAddrs,
      String subnetKey = 'wifi:home',
      int revocationEpoch = 3,
    }) async {
      await trustStore.reconcileTrustedPeers(
        revocationEpoch: revocationEpoch,
        peers: <HubTrustedPeer>[
          HubTrustedPeer(
            deviceId: 'dev-desktop-lan',
            name: 'Desktop',
            role: 'node',
            peerPublicKey: serverIdentity.publicKeyHex,
            certFingerprint: certFingerprint,
          ),
        ],
      );
      await trustStore.absorbNodeInfo(
        HubNodeInfo(
          nodeId: 'node-desktop-lan',
          deviceId: 'dev-desktop-lan',
          name: 'Desktop',
          kind: 'desktop',
          peerPublicKey: serverIdentity.publicKeyHex,
          directHints: PeerDirectHints(
            lanAddrs: lanAddrs,
            certFingerprint: certFingerprint,
          ),
        ),
        subnetKey: subnetKey,
      );
    }

    test(
      'completes TLS cert-pinned mutual Ed25519 handshake, preserves post-ready inventory, runs same-port HTTPS binary transfers, and fails over to Relay on drop',
      () async {
        final inventoryPush = HubEnvelope(
          type: HubMessageType.nodeInventory,
          nodeId: 'node-desktop-lan',
          payload: const <String, Object?>{'sessions': <Object?>[]},
        );
        final server = await _LoopbackLanServerStub.start(
          serverIdentity: serverIdentity,
          expectedClientPublicKeyHex: clientIdentity.publicKeyHex,
          immediatePostReadyEnvelope: inventoryPush,
        );
        addTearDown(server.close);

        final fileBytes = Uint8List.fromList(utf8.encode('hello-lan-binary-01'));
        server.files['README.md'] = (
          bytes: fileBytes,
          mimeType: 'text/markdown',
          etag: '"etag-readme-v1"',
        );
        final assetBytes = Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 1, 2]);
        server.files['sess-1/entry-1/asset-1'] = (
          bytes: assetBytes,
          mimeType: 'image/png',
          etag: '"etag-asset-v1"',
        );

        // Include an unreachable loopback port alongside the live port to verify
        // parallel unicast racing.
        final closedProbe = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final deadPort = closedProbe.port;
        await closedProbe.close();

        await seedTrustedDesktop(
          certFingerprint: server.certFingerprint,
          lanAddrs: <String>['127.0.0.1:$deadPort', server.endpoint],
        );

        final connector = LanDirectHubConnector(
          peerIdentityStore: clientIdentityStore,
          peerTrustStore: trustStore,
          localDeviceIdProvider: () => 'dev-mobile-01',
          localNodeIdProvider: () => 'dev-mobile-01',
        );

        final candidate = PeerRouteCandidate.fromTrustRecord(
          trustStore.byNodeId('node-desktop-lan')!,
          subnetKey: 'wifi:home',
          networkId: 'wifi:home',
        );
        expect(connector.canConnect(candidate), isTrue);

        final link = await connector.connect(
          candidate,
          trigger: ProbeTrigger.startup,
        );
        addTearDown(link.close);

        expect(link.kind, equals(HubTransportKind.lanDirect));
        expect(link.nodeId, equals('node-desktop-lan'));
        expect(link.endpointLabel, equals(server.endpoint));
        expect(link.isOpen, isTrue);
        expect(link.binaryChannel, isA<LanDirectBinaryTransferChannel>());

        // Winning endpoint promoted to MRU index 0 in PeerTrustStore.
        expect(
          trustStore
              .byNodeId('node-desktop-lan')
              ?.lanAddrsForSubnet('wifi:home')
              .first,
          equals(server.endpoint),
        );

        // Post-ready `node.inventory` pushed immediately after `direct.ready`
        // must be buffered and delivered to the first subscriber with zero loss.
        final firstFrame = await link.frameChannel.incoming.first;
        expect(firstFrame.type, equals(HubMessageType.nodeInventory));

        // Bidirectional frame traffic over active LAN WSS link.
        final ackFuture = link.frameChannel.incoming.firstWhere(
          (env) => env.type == HubMessageType.ack,
        );
        final probeEnv = HubEnvelope(
          type: HubMessageType.nodeSessionsList,
          nodeId: 'node-desktop-lan',
          payload: const <String, Object?>{},
        );
        link.frameChannel.sendEncoded(jsonEncode(probeEnv.toJson()));
        final ack = await ackFuture;
        expect(ack.correlationId, equals(probeEnv.id));

        // Same-port HTTPS file download + 304 ETag + entry asset + chunk upload.
        final binary = link.binaryChannel!;
        final fetched = await binary.fetchRawStream(
          nodeId: 'node-desktop-lan',
          path: 'README.md',
        );
        expect(fetched.bytes, orderedEquals(fileBytes));
        expect(fetched.mimeType, equals('text/markdown'));
        expect(fetched.etag, equals('"etag-readme-v1"'));
        expect(fetched.notModified, isFalse);

        final cached = await binary.fetchRawStream(
          nodeId: 'node-desktop-lan',
          path: 'README.md',
          ifNoneMatch: '"etag-readme-v1"',
        );
        expect(cached.notModified, isTrue);
        expect(cached.bytes, isEmpty);

        final fetchedAsset = await binary.fetchRawStream(
          nodeId: 'node-desktop-lan',
          sessionId: 'sess-1',
          entryId: 'entry-1',
          assetId: 'asset-1',
        );
        expect(fetchedAsset.bytes, orderedEquals(assetBytes));
        expect(fetchedAsset.mimeType, equals('image/png'));

        final uploadPayload = Uint8List.fromList(utf8.encode('chunk-payload-42'));
        final chunkRes = await binary.uploadChunk(
          nodeId: 'node-desktop-lan',
          transferId: 'xfer-lan-1',
          offset: 0,
          chunkBytes: uploadPayload,
          isLast: true,
        );
        expect(chunkRes.transferId, equals('xfer-lan-1'));
        expect(chunkRes.receivedOffset, equals(uploadPayload.length));
        expect(server.uploadedChunks['xfer-lan-1'], orderedEquals(uploadPayload));

        // Wrong httpFileToken is rejected with HTTP 401 by the peer server.
        final badTokenBinary = LanDirectBinaryTransferChannel(
          baseUri: Uri.parse('https://${server.endpoint}'),
          expectedCertFingerprint: server.certFingerprint,
          httpFileToken: 'invalid-token',
        );
        await expectLater(
          badTokenBinary.fetchRawStream(
            nodeId: 'node-desktop-lan',
            path: 'README.md',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.statusCode,
              'statusCode',
              HttpStatus.unauthorized,
            ),
          ),
        );

        // Wrong certFingerprint on binary channel is rejected by TLS pinning.
        final badPin =
            '${server.certFingerprint.startsWith('0') ? '1' : '0'}${server.certFingerprint.substring(1)}';
        final badPinBinary = LanDirectBinaryTransferChannel(
          baseUri: Uri.parse('https://${server.endpoint}'),
          expectedCertFingerprint: badPin,
          httpFileToken: server.httpFileToken,
        );
        await expectLater(
          badPinBinary.fetchRawStream(
            nodeId: 'node-desktop-lan',
            path: 'README.md',
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'tls_pin_mismatch',
            ),
          ),
        );

        // Register link in PeerRouteCoordinator with warm Relay fallback and
        // verify server disconnect triggers immediate failover via healthStream.
        final coordinator = PeerRouteCoordinator();
        addTearDown(coordinator.dispose);
        final relayFallback = HubBoundLink(
          frameChannel: _FakeFrameChannel(
            channelId: 'relay-warm-1',
            kind: HubTransportKind.relayWs,
          ),
        );
        coordinator.setFallbackLink(relayFallback);
        final switched = await coordinator.switchToLink(
          nodeId: 'node-desktop-lan',
          newLink: link,
          trigger: ProbeTrigger.startup,
        );
        expect(switched, isTrue);
        expect(
          coordinator.activeKindFor('node-desktop-lan'),
          equals(HubTransportKind.lanDirect),
        );

        final failoverEventFuture = coordinator.routeSwitches.firstWhere(
          (e) =>
              e.nodeId == 'node-desktop-lan' &&
              e.activeKind == HubTransportKind.relayWs,
        );
        await server.closeAllSockets();
        final failoverEvent = await failoverEventFuture;
        expect(failoverEvent.previousKind, equals(HubTransportKind.lanDirect));
        expect(failoverEvent.trigger, equals(ProbeTrigger.failover));
        expect(
          coordinator.activeKindFor('node-desktop-lan'),
          equals(HubTransportKind.relayWs),
        );
      },
    );

    test(
      'rejects peer with mismatched TLS certificate fingerprint before WebSocket upgrade',
      () async {
        final server = await _LoopbackLanServerStub.start(
          serverIdentity: serverIdentity,
          expectedClientPublicKeyHex: clientIdentity.publicKeyHex,
        );
        addTearDown(server.close);

        final wrongCertFp =
            '${server.certFingerprint.startsWith('a') ? 'b' : 'a'}${server.certFingerprint.substring(1)}';
        await seedTrustedDesktop(
          certFingerprint: wrongCertFp,
          lanAddrs: <String>[server.endpoint],
        );

        final connector = LanDirectHubConnector(
          peerIdentityStore: clientIdentityStore,
          peerTrustStore: trustStore,
          localDeviceIdProvider: () => 'dev-mobile-01',
        );
        final candidate = PeerRouteCandidate.fromTrustRecord(
          trustStore.byNodeId('node-desktop-lan')!,
          subnetKey: 'wifi:home',
          networkId: 'wifi:home',
        );

        await expectLater(
          connector.connect(candidate, trigger: ProbeTrigger.manual),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'tls_pin_mismatch',
            ),
          ),
        );
        expect(server.wsUpgradeCount, equals(0));
      },
    );

    test(
      'rejects forged and client-reflected Ed25519 serverSignature in direct.ready',
      () async {
        final forgedServer = await _LoopbackLanServerStub.start(
          serverIdentity: serverIdentity,
          expectedClientPublicKeyHex: clientIdentity.publicKeyHex,
          tamperServerSignature: true,
        );
        addTearDown(forgedServer.close);

        await seedTrustedDesktop(
          certFingerprint: forgedServer.certFingerprint,
          lanAddrs: <String>[forgedServer.endpoint],
        );
        final connector = LanDirectHubConnector(
          peerIdentityStore: clientIdentityStore,
          peerTrustStore: trustStore,
          localDeviceIdProvider: () => 'dev-mobile-01',
        );
        final candidate1 = PeerRouteCandidate.fromTrustRecord(
          trustStore.byNodeId('node-desktop-lan')!,
          subnetKey: 'wifi:home',
          networkId: 'wifi:home',
        );
        await expectLater(
          connector.connect(candidate1, trigger: ProbeTrigger.manual),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'invalid_server_signature',
            ),
          ),
        );

        // Cross-role signature reflection attack: server echoes client's own
        // signature instead of signing `toServerSigningBytes()`.
        final reflectingServer = await _LoopbackLanServerStub.start(
          serverIdentity: serverIdentity,
          expectedClientPublicKeyHex: clientIdentity.publicKeyHex,
          reflectClientSignature: true,
        );
        addTearDown(reflectingServer.close);

        await seedTrustedDesktop(
          certFingerprint: reflectingServer.certFingerprint,
          lanAddrs: <String>[reflectingServer.endpoint],
        );
        final candidate2 = PeerRouteCandidate.fromTrustRecord(
          trustStore.byNodeId('node-desktop-lan')!,
          subnetKey: 'wifi:home',
          networkId: 'wifi:home',
        );
        await expectLater(
          connector.connect(candidate2, trigger: ProbeTrigger.manual),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'invalid_server_signature',
            ),
          ),
        );
      },
    );

    test(
      'PdaConnectionCoordinator orchestrates on-demand mDNS outside 800 ms unicast budget when Hub is offline, bypasses negative cache, and releases MulticastLock',
      () async {
        final server = await _LoopbackLanServerStub.start(
          serverIdentity: serverIdentity,
          expectedClientPublicKeyHex: clientIdentity.publicKeyHex,
        );
        addTearDown(server.close);

        final closedProbe = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final stalePort = closedProbe.port;
        await closedProbe.close();

        await seedTrustedDesktop(
          certFingerprint: server.certFingerprint,
          lanAddrs: <String>['127.0.0.1:$stalePort'],
        );

        final shortHash = computePeerPublicKeyShortHash(
          serverIdentity.publicKeyHex,
        );
        final bridge = _FakeLanNetworkPlatformBridge();
        bridge.onDiscoverStarted = (ctrl) {
          scheduleMicrotask(() {
            if (!ctrl.isClosed) {
              ctrl.add(
                LanMdnsServiceRecord(
                  serviceName: 'Polyglot Desktop',
                  host: '127.0.0.1',
                  port: server.server.port,
                  txt: <String, String>{
                    'fp': shortHash,
                    'nodeId': 'node-desktop-lan',
                  },
                ),
              );
            }
          });
        };

        final ctrl = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
            ),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          phoneUseService: PhoneUseService(backend: FakePhoneUseBackend()),
          voiceAudioBridge: FakeVoiceAudioBridge(),
          peerIdentityStore: clientIdentityStore,
          peerTrustStore: trustStore,
          lanNetworkBridge: bridge,
          enableLanDirect: true,
        );
        addTearDown(() {
          ctrl.dispose();
          bridge.dispose();
        });

        // Hub is offline (`isConnected == false`); first unicast dial fails
        // against `stalePort` (negatively caching `node-desktop-lan`), then
        // PdaConnectionCoordinator runs mDNS outside the 800 ms probe budget
        // and re-probes with `bypassNegativeCache: true`.
        final link = await ctrl.probePeerRoute(
          'node-desktop-lan',
          trigger: ProbeTrigger.startup,
        );
        expect(link, isNotNull);
        expect(link!.kind, equals(HubTransportKind.lanDirect));
        expect(link.isOpen, isTrue);
        expect(link.endpointLabel, equals(server.endpoint));
        expect(bridge.discoverStartCount, equals(1));
        expect(bridge.lastServiceType, equals(kPolyglotMdnsServiceType));
        expect(bridge.acquireCount, equals(1));
        expect(bridge.releaseCount, equals(1));
        expect(bridge.heldLocks, equals(0));
      },
    );

    test(
      'P1/P2 hardening: rejects untrusted candidate certFingerprint fallback, bounds uploadChunk response & JSON errors, translates cancel to HubRelayCancelledException, avoids double % encoding, and preserves empty localDeviceId',
      () async {
        final server = await _LoopbackLanServerStub.start(
          serverIdentity: serverIdentity,
          expectedClientPublicKeyHex: clientIdentity.publicKeyHex,
        );
        addTearDown(server.close);

        // 1. P2 #6: Peer trusted WITHOUT authoritative `certFingerprint` MUST
        //    NOT trust an unverified `candidate.directHints.certFingerprint`.
        await trustStore.reconcileTrustedPeers(
          revocationEpoch: 4,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-no-cert',
              name: 'NoCert',
              role: 'node',
              peerPublicKey: serverIdentity.publicKeyHex,
            ),
          ],
        );
        final unpinnedConnector = LanDirectHubConnector(
          peerIdentityStore: clientIdentityStore,
          peerTrustStore: trustStore,
          localDeviceIdProvider: () => '',
        );
        final forgedHintCandidate = PeerRouteCandidate(
          nodeId: 'dev-no-cert',
          deviceId: 'dev-no-cert',
          peerPublicKey: serverIdentity.publicKeyHex,
          directHints: PeerDirectHints(
            lanAddrs: <String>[server.endpoint],
            certFingerprint: server.certFingerprint,
          ),
        );
        expect(unpinnedConnector.canConnect(forgedHintCandidate), isFalse);
        await expectLater(
          unpinnedConnector.connect(
            forgedHintCandidate,
            trigger: ProbeTrigger.manual,
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'missing_cert_fingerprint',
            ),
          ),
        );

        // 2. P2 #7: Empty `localDeviceIdProvider` must stay `""` (not fabricated
        //    `'mobile-pda'`).
        await seedTrustedDesktop(
          certFingerprint: server.certFingerprint,
          lanAddrs: <String>[server.endpoint],
          revocationEpoch: 5,
        );
        final emptyIdConnector = LanDirectHubConnector(
          peerIdentityStore: clientIdentityStore,
          peerTrustStore: trustStore,
          localDeviceIdProvider: () => '',
        );
        final validCandidate = PeerRouteCandidate.fromTrustRecord(
          trustStore.byNodeId('node-desktop-lan')!,
          subnetKey: 'wifi:home',
          networkId: 'wifi:home',
        );
        final link = await emptyIdConnector.connect(
          validCandidate,
          trigger: ProbeTrigger.manual,
        );
        addTearDown(link.close);
        expect(server.lastClientAuthDeviceId, equals(''));

        // 3. P2 #7: `pathSegments` single-encodes special chars (`%`, spaces)
        //    with zero double `%25` encoding.
        final binary = link.binaryChannel!;
        final specialRes = await binary.uploadChunk(
          nodeId: 'node-desktop-lan',
          transferId: 'xfer 50%#1',
          offset: 0,
          chunkBytes: const <int>[1, 2, 3],
          isLast: true,
        );
        expect(specialRes.transferId, equals('xfer 50%#1'));
        expect(
          server.lastUploadRawPath,
          equals('/v1/nodes/node-desktop-lan/transfers/xfer%2050%25%231/chunks'),
        );

        // 4. P1 #4a: Oversized response (> 64 KiB) rejected with response_too_large.
        server.customUploadHandler = (req) async {
          await req.drain<void>();
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..add(List<int>.filled(70 * 1024, 0x61));
          await req.response.close();
        };
        await expectLater(
          binary.uploadChunk(
            nodeId: 'node-desktop-lan',
            transferId: 'xfer-oversize',
            offset: 0,
            chunkBytes: const <int>[9],
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'response_too_large',
            ),
          ),
        );

        // 5. P1 #4b: Non-2xx JSON extracts `code`, and malformed 200 JSON throws
        //    HubRelayException(code: 'invalid_response') instead of FormatException.
        server.customUploadHandler = (req) async {
          await req.drain<void>();
          req.response
            ..statusCode = HttpStatus.conflict
            ..headers.contentType = ContentType.json
            ..write('{"error":"offset mismatch","code":"offset_mismatch"}');
          await req.response.close();
        };
        await expectLater(
          binary.uploadChunk(
            nodeId: 'node-desktop-lan',
            transferId: 'xfer-conflict',
            offset: 0,
            chunkBytes: const <int>[9],
          ),
          throwsA(
            isA<HubRelayException>()
                .having((e) => e.statusCode, 'statusCode', HttpStatus.conflict)
                .having((e) => e.code, 'code', 'offset_mismatch'),
          ),
        );

        server.customUploadHandler = (req) async {
          await req.drain<void>();
          req.response
            ..statusCode = HttpStatus.ok
            ..write('not-valid-json{{{');
          await req.response.close();
        };
        await expectLater(
          binary.uploadChunk(
            nodeId: 'node-desktop-lan',
            transferId: 'xfer-malformed',
            offset: 0,
            chunkBytes: const <int>[9],
          ),
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'invalid_response',
            ),
          ),
        );

        // 6. P1 #4c: Cancelling an in-flight uploadChunk force-closing HttpClient
        //    translates cleanly to HubRelayCancelledException (never bare HttpException).
        final requestReachedServer = Completer<void>();
        final releaseHeldResponse = Completer<void>();
        server.customUploadHandler = (req) async {
          await req.drain<void>();
          if (!requestReachedServer.isCompleted) {
            requestReachedServer.complete();
          }
          await releaseHeldResponse.future;
          try {
            req.response.statusCode = HttpStatus.ok;
            await req.response.close();
          } catch (_) {}
        };
        final cancelToken = HubRelayCancellationToken();
        final uploadFuture = binary.uploadChunk(
          nodeId: 'node-desktop-lan',
          transferId: 'xfer-cancel',
          offset: 0,
          chunkBytes: const <int>[7, 8],
          cancelToken: cancelToken,
        );
        await requestReachedServer.future;
        cancelToken.cancel();
        await expectLater(uploadFuture, throwsA(isA<HubRelayCancelledException>()));
        if (!releaseHeldResponse.isCompleted) {
          releaseHeldResponse.complete();
        }
      },
    );
  });

  group('LanMdnsDiscoveryService (bounded 1500 ms window & MulticastLock)', () {
    late PdaPeerIdentity trustedPeer;
    late PdaPeerIdentity roguePeer;
    late PeerTrustCache trustCache;

    setUp(() async {
      trustedPeer = await PdaPeerIdentity.fromSeed(_seed(0x31));
      roguePeer = await PdaPeerIdentity.fromSeed(_seed(0x32));
      trustCache = PeerTrustCache();
      trustCache.upsert(
        PeerTrustRecord(
          nodeId: 'node-mac-1',
          deviceId: 'dev-mac-1',
          peerPublicKey: trustedPeer.publicKeyHex,
          trustedAt: DateTime.utc(2027, 1, 1),
        ),
      );
    });

    test(
      'stops immediately upon matching trusted fp and releases MulticastLock with zero pending timers',
      () {
        fakeAsync((async) {
          final bridge = _FakeLanNetworkPlatformBridge();
          final mdns = LanMdnsDiscoveryService(platformBridge: bridge);
          final trustedFp = computePeerPublicKeyShortHash(
            trustedPeer.publicKeyHex,
          );
          final rogueFp = computePeerPublicKeyShortHash(roguePeer.publicKeyHex);

          bridge.onDiscoverStarted = (ctrl) {
            // Unrecognized peer at 30 ms must be ignored.
            Timer(const Duration(milliseconds: 30), () {
              if (!ctrl.isClosed) {
                ctrl.add(
                  LanMdnsServiceRecord(
                    serviceName: 'Unknown Peer',
                    host: '192.0.2.99',
                    port: 37890,
                    txt: <String, String>{'fp': rogueFp},
                  ),
                );
              }
            });
            // Trusted peer arrives at 80 ms -> immediate match & stop!
            Timer(const Duration(milliseconds: 80), () {
              if (!ctrl.isClosed) {
                ctrl.add(
                  LanMdnsServiceRecord(
                    serviceName: 'MacBook',
                    host: '192.0.2.42',
                    port: 37890,
                    txt: <String, String>{'fp': trustedFp},
                  ),
                );
              }
            });
          };

          LanMdnsDiscoveryMatch? result;
          var completed = false;
          unawaited(
            mdns
                .discoverPeer(
                  trustCache: trustCache,
                  targetNodeId: 'node-mac-1',
                )
                .then((m) {
                  result = m;
                  completed = true;
                }),
          );

          async.flushMicrotasks();
          expect(bridge.heldLocks, equals(1));
          expect(completed, isFalse);

          async.elapse(const Duration(milliseconds: 40));
          expect(completed, isFalse);
          expect(bridge.heldLocks, equals(1));

          async.elapse(const Duration(milliseconds: 45));
          async.flushMicrotasks();
          expect(
            completed,
            isTrue,
            reason:
                'acq=${bridge.acquireCount} rel=${bridge.releaseCount} '
                'stop=${bridge.stopDiscoveryCount} timers=${async.pendingTimers.length}',
          );
          expect(result, isNotNull);
          expect(result!.endpoint, equals('192.0.2.42:37890'));
          expect(result!.peer.nodeId, equals('node-mac-1'));
          expect(bridge.acquireCount, equals(1));
          expect(bridge.releaseCount, equals(1));
          expect(bridge.heldLocks, equals(0));
          expect(bridge.stopDiscoveryCount, greaterThanOrEqualTo(1));
          expect(async.pendingTimers, isEmpty);

          mdns.dispose();
          bridge.dispose();
        });
      },
    );

    test(
      'enforces hard 1500 ms ceiling and releases MulticastLock on timeout and stream errors',
      () {
        fakeAsync((async) {
          final bridge = _FakeLanNetworkPlatformBridge();
          final mdns = LanMdnsDiscoveryService(platformBridge: bridge);

          // 1. Oversized timeout request (10 s) is strictly clamped to 1500 ms.
          LanMdnsDiscoveryMatch? timeoutResult;
          var timeoutDone = false;
          unawaited(
            mdns
                .discoverPeer(
                  trustCache: trustCache,
                  timeout: const Duration(seconds: 10),
                )
                .then((m) {
                  timeoutResult = m;
                  timeoutDone = true;
                }),
          );

          async.flushMicrotasks();
          expect(bridge.lastRequestedTimeout, equals(kMaxMdnsDiscoveryWindow));
          expect(bridge.heldLocks, equals(1));

          async.elapse(const Duration(milliseconds: 1499));
          expect(timeoutDone, isFalse);

          async.elapse(const Duration(milliseconds: 1));
          async.flushMicrotasks();
          expect(
            timeoutDone,
            isTrue,
            reason:
                'acq=${bridge.acquireCount} rel=${bridge.releaseCount} '
                'stop=${bridge.stopDiscoveryCount} timers=${async.pendingTimers.length}',
          );
          expect(timeoutResult, isNull);
          expect(bridge.acquireCount, equals(1));
          expect(bridge.releaseCount, equals(1));
          expect(bridge.heldLocks, equals(0));
          expect(async.pendingTimers, isEmpty);

          // 2. Stream error still releases MulticastLock cleanly in `finally`.
          bridge.onDiscoverStarted = (ctrl) {
            scheduleMicrotask(() {
              if (!ctrl.isClosed) {
                ctrl.addError(const SocketException('NSD failed'));
              }
            });
          };
          var errorDone = false;
          unawaited(
            mdns.discoverPeer(trustCache: trustCache).then((_) {
              errorDone = true;
            }),
          );
          async.flushMicrotasks();
          expect(errorDone, isTrue);
          expect(bridge.acquireCount, equals(2));
          expect(bridge.releaseCount, equals(2));
          expect(bridge.heldLocks, equals(0));

          mdns.dispose();
          bridge.dispose();
        });
      },
    );

    test(
      'serializes overlapping discoverPeer calls so finally cleanup never aborts a subsequent scan or leaks MulticastLock',
      () {
        fakeAsync((async) {
          final bridge = _FakeLanNetworkPlatformBridge();
          final mdns = LanMdnsDiscoveryService(platformBridge: bridge);
          final trustedFp = computePeerPublicKeyShortHash(
            trustedPeer.publicKeyHex,
          );

          var round = 0;
          bridge.onDiscoverStarted = (ctrl) {
            final currentRound = ++round;
            Timer(const Duration(milliseconds: 50), () {
              if (!ctrl.isClosed) {
                ctrl.add(
                  LanMdnsServiceRecord(
                    serviceName: 'MacBook-$currentRound',
                    host: '192.0.2.${40 + currentRound}',
                    port: 37890,
                    txt: <String, String>{'fp': trustedFp},
                  ),
                );
              }
            });
          };

          LanMdnsDiscoveryMatch? match1;
          LanMdnsDiscoveryMatch? match2;
          unawaited(
            mdns
                .discoverPeer(trustCache: trustCache, targetNodeId: 'node-mac-1')
                .then((m) => match1 = m),
          );
          unawaited(
            mdns
                .discoverPeer(trustCache: trustCache, targetNodeId: 'node-mac-1')
                .then((m) => match2 = m),
          );

          async.flushMicrotasks();
          // Strictly serialized: only one scan/lock active at t=0.
          expect(bridge.discoverStartCount, equals(1));
          expect(bridge.heldLocks, equals(1));
          expect(bridge.maxConcurrentLocks, equals(1));

          // First scan completes at 50 ms, releasing lock and starting scan #2.
          async.elapse(const Duration(milliseconds: 55));
          async.flushMicrotasks();
          expect(match1?.endpoint, equals('192.0.2.41:37890'));
          expect(match2, isNull);
          expect(bridge.discoverStartCount, equals(2));
          expect(bridge.heldLocks, equals(1));
          expect(bridge.maxConcurrentLocks, equals(1));

          // Second scan completes 50 ms later cleanly with zero leaked locks/timers.
          async.elapse(const Duration(milliseconds: 55));
          async.flushMicrotasks();
          expect(match2?.endpoint, equals('192.0.2.42:37890'));
          expect(bridge.acquireCount, equals(2));
          expect(bridge.releaseCount, equals(2));
          expect(bridge.heldLocks, equals(0));
          expect(bridge.maxConcurrentLocks, equals(1));
          expect(async.pendingTimers, isEmpty);

          mdns.dispose();
          bridge.dispose();
        });
      },
    );
  });

  group('PdaController NetworkCallback failover & negative-cache reset', () {
    late Directory tempDir;
    late PdaPeerIdentity peerA;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('plg42_ctrl_net_');
      peerA = await PdaPeerIdentity.fromSeed(_seed(0x51));
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'NetworkCallback offline drops active LAN link in 0 ms back to Relay, clears negative cache, and new Wi-Fi re-probes cleanly',
      () async {
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          revocationEpoch: 1,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              peerPublicKey: peerA.publicKeyHex,
              certFingerprint: 'a' * 64,
            ),
          ],
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-a',
            deviceId: 'dev-a',
            name: 'Workstation',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.10:37890'],
              certFingerprint: 'a' * 64,
            ),
          ),
          subnetKey: 'wifi:100:192.0.2.0/24',
        );

        final netBridge = _FakeLanNetworkPlatformBridge();
        final ctrl = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
            ),
          ),
          enableLocalAcpd: false,
          autoReconnect: false,
          keepAliveCoordinator: PdaKeepAliveCoordinator(
            bridge: FakeKeepAliveBridge(),
          ),
          phoneUseService: PhoneUseService(backend: FakePhoneUseBackend()),
          voiceAudioBridge: FakeVoiceAudioBridge(),
          peerIdentityStore: MemoryPdaPeerIdentityStore(
            initialSeed: _seed(0x52),
          ),
          peerTrustStore: trustStore,
          lanNetworkBridge: netBridge,
          enableLanDirect: true,
        );

        // Verify default LanDirectHubConnector was registered automatically.
        expect(ctrl.lanDirectConnector, isNotNull);

        // Install warm Relay fallback and replace connector with deterministic stub.
        final relayFallback = HubBoundLink(
          frameChannel: _FakeFrameChannel(
            channelId: 'relay-warm',
            kind: HubTransportKind.relayWs,
          ),
        );
        ctrl.peerRouteCoordinator.setFallbackLink(relayFallback);

        var allowLan = true;
        var linkSeq = 0;
        final upgradedOnNewWifi = Completer<void>();
        final fakeDirect = _FakeDirectConnector(
          onConnect: (candidate, trigger) async {
            if (!allowLan) {
              throw const HubRelayException('AP isolated');
            }
            final ch = _FakeFrameChannel(
              channelId: 'lan-${++linkSeq}',
              kind: HubTransportKind.lanDirect,
              pinnedNodeId: candidate.nodeId,
            );
            if (candidate.networkId == 'wifi:200:198.51.100.0/24' &&
                !upgradedOnNewWifi.isCompleted) {
              upgradedOnNewWifi.complete();
            }
            return HubBoundLink(
              frameChannel: ch,
              nodeId: candidate.nodeId,
              networkId: candidate.networkId,
            );
          },
        );
        ctrl.registerTransportConnector(fakeDirect);

        // 1. Connect over LAN on initial Wi-Fi network.
        ctrl.peerRouteCoordinator.markNetworkChanged('wifi:100:192.0.2.0/24');
        await ctrl.probePeerRoute('node-a', trigger: ProbeTrigger.startup);
        expect(
          ctrl.activeTransportKindFor('node-a'),
          equals(HubTransportKind.lanDirect),
        );

        // Populate an AP-isolation negative cache entry on another node.
        allowLan = false;
        await ctrl.probePeerRoute('node-other', trigger: ProbeTrigger.startup);
        expect(
          ctrl.peerRouteCoordinator.isLanNegativelyCached(
            'node-other',
            networkId: 'wifi:100:192.0.2.0/24',
          ),
          isTrue,
        );
        final attemptsBeforeOffline = fakeDirect.attempts.length;

        // 2. OS NetworkCallback fires `offline` (Wi-Fi dropped) ->
        //    0 ms failover to Relay, negative cache cleared, zero offline probes.
        netBridge.emitNetworkChange(kLanOfflineNetworkKey);
        await pumpEventQueue();

        expect(
          ctrl.activeTransportKindFor('node-a'),
          equals(HubTransportKind.relayWs),
        );
        expect(ctrl.peerRouteCoordinator.lanNegativeCacheSize, equals(0));
        expect(fakeDirect.attempts.length, equals(attemptsBeforeOffline));

        // 3. OS NetworkCallback fires new Wi-Fi network ->
        //    triggers immediate networkChanged probe and upgrades back to LAN!
        allowLan = true;
        netBridge.emitNetworkChange('wifi:200:198.51.100.0/24');
        await upgradedOnNewWifi.future;
        await pumpEventQueue();

        expect(
          ctrl.peerRouteCoordinator.currentNetworkId,
          equals('wifi:200:198.51.100.0/24'),
        );
        expect(
          ctrl.activeTransportKindFor('node-a'),
          equals(HubTransportKind.lanDirect),
        );

        ctrl.dispose();
        netBridge.dispose();
      },
    );
  });
}
