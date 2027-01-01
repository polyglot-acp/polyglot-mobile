import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_peer_identity_store.dart';
import 'package:polyglot_mobile/state/pda_peer_trust_store.dart';
import 'package:polyglot_mobile/state/pda_secret_store.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/phone_use_service.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_keep_alive_bridge.dart';
import '../support/fake_phone_use_backend.dart';
import '../support/wire_fixtures.dart';

/// Deterministic seed helper (32 bytes) for reproducible Ed25519 keypairs.
Uint8List _seedFromByte(int value) =>
    Uint8List.fromList(List<int>.generate(32, (i) => (value + i) & 0xff));

/// Minimal deterministic in-memory [HubFrameChannel] for testing Make-Before-Break
/// handover verification, route failover, and network-change re-probing without
/// real sockets or wall-clock sleeps.
final class _FakeFrameChannel implements HubFrameChannel {
  _FakeFrameChannel({
    required this.channelId,
    required this.kind,
    this.pinnedNodeId,
    this.onSend,
  });

  @override
  final String channelId;

  @override
  final HubTransportKind kind;

  @override
  final String? pinnedNodeId;

  final void Function(HubEnvelope envelope, _FakeFrameChannel channel)? onSend;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  final List<HubEnvelope> sent = <HubEnvelope>[];
  bool _open = true;
  int closeCount = 0;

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
      throw StateError('Channel $channelId is closed');
    }
    final decoded = jsonDecode(encodedJson) as Map<String, Object?>;
    final env = HubEnvelope.fromJson(decoded);
    sent.add(env);
    onSend?.call(env, this);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closeCount++;
    if (!_open) return;
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(
          kind: kind,
          connected: false,
          failureReason: reason,
        ),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Deterministic [HubTransportConnector] stub for testing `PLG-41` plugin slots.
final class _FakeDirectConnector implements HubTransportConnector {
  _FakeDirectConnector({
    required this.kind,
    required this.onConnect,
  });

  @override
  final HubTransportKind kind;

  final Future<HubBoundLink> Function(
    PeerRouteCandidate candidate,
    ProbeTrigger trigger,
    Duration? timeout,
  )
  onConnect;

  final List<({PeerRouteCandidate candidate, ProbeTrigger trigger})> attempts =
      <({PeerRouteCandidate candidate, ProbeTrigger trigger})>[];

  @override
  bool canConnect(PeerRouteCandidate candidate) => true;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) {
    attempts.add((candidate: candidate, trigger: trigger));
    return onConnect(candidate, trigger, timeout);
  }
}

final class _ThrowingEncryptSecretCipher implements PdaSecretCipher {
  @override
  bool isEncrypted(String value) => value.startsWith(kSecretPayloadPrefix);

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String> encrypt(String plaintext) async =>
      throw StateError('Simulated Keystore encrypt failure');

  @override
  Future<String> decrypt(String ciphertext) async => ciphertext;
}

PdaController _createTestController({
  PdaSettings initialSettings = const PdaSettings(),
  PdaPeerIdentityStore? peerIdentityStore,
  PdaPeerTrustStore? peerTrustStore,
  PdaPeerTrustSyncClient? peerTrustSyncClient,
  PeerRouteCoordinator? peerRouteCoordinator,
  Duration handoverVerifyTimeout = const Duration(seconds: 5),
}) => PdaController(
  settingsStore: MemoryPdaSettingsStore(initialSettings),
  enableLocalAcpd: false,
  autoReconnect: false,
  keepAliveCoordinator: PdaKeepAliveCoordinator(
    bridge: FakeKeepAliveBridge(),
  ),
  phoneUseService: PhoneUseService(backend: FakePhoneUseBackend()),
  voiceAudioBridge: FakeVoiceAudioBridge(),
  peerIdentityStore: peerIdentityStore,
  peerTrustStore: peerTrustStore,
  peerTrustSyncClient: peerTrustSyncClient,
  peerRouteCoordinator: peerRouteCoordinator,
  handoverVerifyTimeout: handoverVerifyTimeout,
);

void main() {
  group('PdaPeerIdentityStore (Keystore-backed Ed25519 + PoP parity)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('plg41_peer_id_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'encrypts 32-byte Ed25519 seed via PdaSecretCipher, reloads identically, and never leaks plaintext seed',
      () async {
        final seed = _seedFromByte(0x21);
        final seedB64 = base64Encode(seed);
        final cipher = InMemoryTestSecretCipher();

        final store1 = FilePdaPeerIdentityStore(
          directoryProvider: () async => tempDir,
          secretCipher: cipher,
          seedGenerator: () => Uint8List.fromList(seed),
          clock: () => DateTime.utc(2027, 1, 1, 12, 0, 0),
        );
        final id1 = await store1.loadOrCreate();

        expect(id1.publicKeyHex.length, equals(64));
        expect(isValidEd25519PublicKeyHex(id1.publicKeyHex), isTrue);
        expect(id1.toString(), isNot(contains(seedB64)));
        expect(id1.toString(), contains(id1.publicKeyHex.substring(0, 8)));

        final persistedFile = File(p.join(tempDir.path, 'pda_peer_identity.json'));
        expect(persistedFile.existsSync(), isTrue);
        final rawText = persistedFile.readAsStringSync();
        expect(rawText, isNot(contains(seedB64)));
        final decoded = jsonDecode(rawText) as Map<String, Object?>;
        expect(
          (decoded['encryptedSeed'] as String).startsWith(kSecretPayloadPrefix),
          isTrue,
        );
        expect(decoded['publicKeyHex'], equals(id1.publicKeyHex));

        // Reload in a fresh store instance with a DIFFERENT fallback seed generator
        // to prove persistence reloaded the original encrypted seed.
        final store2 = FilePdaPeerIdentityStore(
          directoryProvider: () async => tempDir,
          secretCipher: cipher,
          seedGenerator: () => _seedFromByte(0x99),
        );
        final id2 = await store2.loadOrCreate();
        expect(id2.publicKeyHex, equals(id1.publicKeyHex));
        expect(id2.publicKeyBytes, equals(id1.publicKeyBytes));

        // Signatures from both instances are identical (Ed25519 is deterministic).
        final sig1 = await id1.signPeerKeyProof('dev-example0001');
        final sig2 = await id2.signPeerKeyProof('dev-example0001');
        expect(sig1, equals(sig2));
      },
    );

    test(
      'refuses plaintext persistence when Keystore cipher is unavailable and rejects plaintext/tampered disk files',
      () async {
        final unavailableStore = FilePdaPeerIdentityStore(
          directoryProvider: () async => tempDir,
          secretCipher: InMemoryTestSecretCipher(available: false),
          seedGenerator: () => _seedFromByte(0x11),
        );
        await expectLater(unavailableStore.loadOrCreate(), throwsStateError);
        expect(
          File(p.join(tempDir.path, 'pda_peer_identity.json')).existsSync(),
          isFalse,
        );

        // Write an unencrypted seed on disk and verify FilePdaPeerIdentityStore
        // refuses to trust it, backs it up, and regenerates an encrypted keypair.
        final file = File(p.join(tempDir.path, 'pda_peer_identity.json'));
        final rogueSeed = _seedFromByte(0x44);
        final rogueId = await PdaPeerIdentity.fromSeed(rogueSeed);
        file.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'version': 1,
            'publicKeyHex': rogueId.publicKeyHex,
            'encryptedSeed': base64Encode(rogueSeed),
          }),
        );

        final hardenedStore = FilePdaPeerIdentityStore(
          directoryProvider: () async => tempDir,
          secretCipher: InMemoryTestSecretCipher(),
          seedGenerator: () => _seedFromByte(0x55),
        );
        final regenerated = await hardenedStore.loadOrCreate();
        expect(regenerated.publicKeyHex, isNot(equals(rogueId.publicKeyHex)));
        final backups = tempDir
            .listSync()
            .where((e) => p.basename(e.path).contains('.corrupt.'))
            .toList();
        expect(backups, hasLength(1));

        // P2 #7: Failing encrypt path still propagates error cleanly and never
        // leaves a plaintext identity file on disk.
        final failDir = Directory.systemTemp.createTempSync('plg41_seed_fail_');
        addTearDown(() {
          if (failDir.existsSync()) failDir.deleteSync(recursive: true);
        });
        final failingStore = FilePdaPeerIdentityStore(
          directoryProvider: () async => failDir,
          secretCipher: _ThrowingEncryptSecretCipher(),
          seedGenerator: () => _seedFromByte(0x66),
        );
        await expectLater(failingStore.loadOrCreate(), throwsStateError);
        expect(
          File(p.join(failDir.path, 'pda_peer_identity.json')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'produces server-aligned PoP signatures for pair, peer-key, and direct transcripts, and rejects small-order public keys',
      () async {
        final store = MemoryPdaPeerIdentityStore(
          initialSeed: _seedFromByte(0x33),
        );
        final identity = await store.loadOrCreate();

        // 1. POST /v1/pair PoP prefix: "polyglot-pair-key-v1:<pairingCode>:<pubKeyHex>"
        final pairProof = await store.signPairKeyProof('  PAIR-1234  ');
        expect(pairProof.length, equals(128));
        expect(
          await verifyEd25519HexSignature(
            publicKeyHex: identity.publicKeyHex,
            message: utf8.encode(
              'polyglot-pair-key-v1:PAIR-1234:${identity.publicKeyHex}',
            ),
            signatureHex: pairProof,
          ),
          isTrue,
        );
        expect(
          await verifyEd25519HexSignature(
            publicKeyHex: identity.publicKeyHex,
            message: utf8.encode(
              'polyglot-peer-key-v1:PAIR-1234:${identity.publicKeyHex}',
            ),
            signatureHex: pairProof,
          ),
          isFalse,
        );

        // 2. PUT /v1/devices/me/peer-key PoP prefix: "polyglot-peer-key-v1:<deviceId>:<pubKeyHex>"
        final peerProof = await store.signPeerKeyProof(' dev-mobile-01 ');
        expect(peerProof.length, equals(128));
        expect(
          await verifyEd25519HexSignature(
            publicKeyHex: identity.publicKeyHex,
            message: utf8.encode(
              'polyglot-peer-key-v1:dev-mobile-01:${identity.publicKeyHex}',
            ),
            signatureHex: peerProof,
          ),
          isTrue,
        );

        // 3. PLG-42 DirectAuthTranscript signing parity.
        const transcript = DirectAuthTranscript(
          certFingerprint:
              'sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          serverNonce: 'srv-nonce-001',
          clientNonce: 'cli-nonce-002',
        );
        final clientBytes = transcript.toClientSigningBytes();
        final directSig = await store.signDirectTranscript(clientBytes);
        expect(
          await verifyEd25519HexSignature(
            publicKeyHex: identity.publicKeyHex,
            message: clientBytes,
            signatureHex: directSig,
          ),
          isTrue,
        );
        // Cross-role reflection must never verify.
        expect(
          await verifyEd25519HexSignature(
            publicKeyHex: identity.publicKeyHex,
            message: transcript.toServerSigningBytes(),
            signatureHex: directSig,
          ),
          isFalse,
        );

        // 4. Reject small-order Ed25519 torsion points & uppercase / short hex.
        expect(
          isValidEd25519PublicKeyHex(
            '01${'00' * 31}', // Order 1 identity point
          ),
          isFalse,
        );
        expect(
          isValidEd25519PublicKeyHex('00' * 32), // Order 4
          isFalse,
        );
        expect(
          isValidEd25519PublicKeyHex(identity.publicKeyHex.toUpperCase()),
          isFalse,
        );
      },
    );
  });

  group('PdaPeerTrustStore & PdaPeerTrustSyncClient', () {
    late Directory tempDir;
    late PdaPeerIdentity peerA;
    late PdaPeerIdentity peerB;
    late PdaPeerIdentity peerC;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('plg41_peer_trust_');
      peerA = await PdaPeerIdentity.fromSeed(_seedFromByte(0x10));
      peerB = await PdaPeerIdentity.fromSeed(_seedFromByte(0x20));
      peerC = await PdaPeerIdentity.fromSeed(_seedFromByte(0x30));
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'persists PeerTrustCache atomically, prunes revoked devices, and enforces monotonic revocationEpoch',
      () async {
        final store = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
          clock: () => DateTime.utc(2027, 1, 1, 12, 0, 0),
        );
        await store.load();

        // Sync epoch 3 with peerA and peerB.
        await store.reconcileTrustedPeers(
          revocationEpoch: 3,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              name: 'MacBook',
              role: 'node',
              peerPublicKey: peerA.publicKeyHex,
              certFingerprint: 'aaaa1111',
            ),
            HubTrustedPeer(
              deviceId: 'dev-b',
              name: 'Desktop',
              role: 'node',
              peerPublicKey: peerB.publicKeyHex,
            ),
          ],
        );
        expect(store.revocationEpoch, equals(3));
        expect(store.isPublicKeyTrusted(peerA.publicKeyHex), isTrue);
        expect(store.isPublicKeyTrusted(peerB.publicKeyHex), isTrue);

        // Absorb directHints from live HubNodeInfo for peerA.
        final absorbRes = await store.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-mac-1',
            deviceId: 'dev-a',
            name: 'MacBook',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.10:8443', '192.0.2.11:8443'],
              irohEndpointId: peerA.publicKeyHex,
              certFingerprint: 'aaaa2222',
            ),
          ),
          subnetKey: 'wifi-home',
        );
        expect(absorbRes.updated, isTrue);
        expect(absorbRes.needsAuthoritativeRefresh, isFalse);

        // Update assertion: authoritative certFingerprint ('aaaa1111') must NOT be
        // overwritten by unverified presence directHints ('aaaa2222').
        final recA = store.byNodeId('node-mac-1');
        expect(recA, isNotNull);
        expect(recA!.deviceId, equals('dev-a'));
        expect(recA.certFingerprint, equals('aaaa1111'));
        expect(
          recA.lanAddrsForSubnet('wifi-home'),
          equals(const <String>['192.0.2.10:8443', '192.0.2.11:8443']),
        );
        expect(recA.irohEndpointId, equals(peerA.publicKeyHex));

        // Poisoned/mismatched irohEndpointId presence hints must be ignored.
        final poisonedRes = await store.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-mac-1',
            deviceId: 'dev-a',
            name: 'MacBook',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
            directHints: PeerDirectHints(irohEndpointId: peerB.publicKeyHex),
          ),
          subnetKey: 'wifi-home',
        );
        expect(poisonedRes.updated, isFalse);
        expect(
          store.byNodeId('node-mac-1')!.irohEndpointId,
          equals(peerA.publicKeyHex),
        );

        // Sync epoch 5 revoking dev-b (omitted from authoritative list).
        final revokeRes = await store.reconcileTrustedPeers(
          revocationEpoch: 5,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              name: 'MacBook',
              role: 'node',
              peerPublicKey: peerA.publicKeyHex,
            ),
          ],
        );
        expect(revokeRes.invalidatedNodeIds, contains('dev-b'));
        expect(store.revocationEpoch, equals(5));
        expect(store.isPublicKeyTrusted(peerA.publicKeyHex), isTrue);
        expect(store.isPublicKeyTrusted(peerB.publicKeyHex), isFalse);
        // Preserved nodeId mapping and cached LAN hints for surviving peerA.
        expect(
          store.byNodeId('node-mac-1')?.lanAddrsForSubnet('wifi-home'),
          equals(const <String>['192.0.2.10:8443', '192.0.2.11:8443']),
        );

        // Stale epoch 4 response must NOT resurrect revoked dev-b or roll back epoch.
        final staleRes = await store.reconcileTrustedPeers(
          revocationEpoch: 4,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              peerPublicKey: peerA.publicKeyHex,
            ),
            HubTrustedPeer(
              deviceId: 'dev-b',
              peerPublicKey: peerB.publicKeyHex,
            ),
          ],
        );
        expect(staleRes.mutatedCount, equals(0));
        expect(staleRes.staleIgnored, isTrue);
        expect(store.revocationEpoch, equals(5));
        expect(store.isPublicKeyTrusted(peerB.publicKeyHex), isFalse);

        // Post-authoritative-sync presence for unrecognized peerC must NOT blind-trust
        // it, instead signaling needsAuthoritativeRefresh.
        final unverifiedRes = await store.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-c',
            deviceId: 'dev-c',
            name: 'New Node',
            kind: 'desktop',
            peerPublicKey: peerC.publicKeyHex,
            directHints: PeerDirectHints(lanAddrs: const <String>['192.0.2.30:8443']),
          ),
          subnetKey: 'wifi-home',
        );
        expect(unverifiedRes.updated, isFalse);
        expect(unverifiedRes.needsAuthoritativeRefresh, isTrue);
        expect(store.isPublicKeyTrusted(peerC.publicKeyHex), isFalse);

        // Reload in a brand-new PdaPeerTrustStore instance from disk and verify parity.
        final reloaded = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await reloaded.load();
        expect(reloaded.revocationEpoch, equals(5));
        expect(reloaded.hasAuthoritativeSync, isTrue);
        expect(reloaded.isPublicKeyTrusted(peerA.publicKeyHex), isTrue);
        expect(reloaded.isPublicKeyTrusted(peerB.publicKeyHex), isFalse);
        expect(
          reloaded.byNodeId('node-mac-1')?.lanAddrsForSubnet('wifi-home'),
          equals(const <String>['192.0.2.10:8443', '192.0.2.11:8443']),
        );
      },
    );

    test(
      'sync client verifies PUT /v1/devices/me/peer-key PoP, GET /v1/devices/trusted-peers, and 404/405 graceful degradation',
      () async {
        final capturedRequests = <PdaPeerTrustHttpRequest>[];
        final syncClient = PdaPeerTrustSyncClient(
          httpSender: (req) async {
            capturedRequests.add(req);
            if (req.method == 'PUT' &&
                req.uri.path == '/v1/devices/me/peer-key') {
              final body = jsonDecode(req.body!) as Map<String, Object?>;
              final pubHex = body['peerPublicKey']! as String;
              final proof = body['peerKeyProof']! as String;
              final valid = await verifyEd25519HexSignature(
                publicKeyHex: pubHex,
                message: utf8.encode(
                  'polyglot-peer-key-v1:dev-mobile-01:$pubHex',
                ),
                signatureHex: proof,
              );
              return PdaPeerTrustHttpResponse(
                statusCode: valid ? HttpStatus.ok : HttpStatus.badRequest,
                body: jsonEncode(<String, Object?>{'ok': valid}),
              );
            }
            if (req.method == 'GET' &&
                req.uri.path == '/v1/devices/trusted-peers') {
              return PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: jsonEncode(<String, Object?>{
                  'ok': true,
                  'revocationEpoch': 7,
                  'peers': <Map<String, Object?>>[
                    <String, Object?>{
                      'deviceId': 'dev-a',
                      'name': 'MacBook',
                      'role': 'node',
                      'peerPublicKey': peerA.publicKeyHex,
                    },
                    // Small-order key must be filtered out defensively.
                    <String, Object?>{
                      'deviceId': 'dev-bad',
                      'name': 'Bad',
                      'role': 'node',
                      'peerPublicKey': '00' * 32,
                    },
                  ],
                }),
              );
            }
            return const PdaPeerTrustHttpResponse(
              statusCode: HttpStatus.notFound,
              body: '{"error":"not_found"}',
            );
          },
        );

        final uploadRes = await syncClient.uploadMyPeerKey(
          serverUrl: 'https://hub.example.com',
          token: 'tok_example0001',
          deviceId: 'dev-mobile-01',
          identity: peerB,
        );
        expect(uploadRes.isUploaded, isTrue);

        final fetchRes = await syncClient.fetchTrustedPeers(
          serverUrl: 'https://hub.example.com',
          token: 'tok_example0001',
        );
        expect(fetchRes.isSynced, isTrue);
        expect(fetchRes.revocationEpoch, equals(7));
        expect(fetchRes.peers, hasLength(1));
        expect(fetchRes.peers.single.deviceId, equals('dev-a'));
        expect(
          capturedRequests.first.headers[HttpHeaders.authorizationHeader],
          equals('Bearer tok_example0001'),
        );

        // Legacy server returning 404 and 405 degrades gracefully without throwing.
        final legacyClient = PdaPeerTrustSyncClient(
          httpSender: (req) async => PdaPeerTrustHttpResponse(
            statusCode: req.method == 'PUT'
                ? HttpStatus.methodNotAllowed
                : HttpStatus.notFound,
            body: 'Not Found',
          ),
        );
        final legacyUpload = await legacyClient.uploadMyPeerKey(
          serverUrl: 'https://hub.example.com',
          token: 'tok_example0001',
          deviceId: 'dev-mobile-01',
          identity: peerB,
        );
        expect(legacyUpload.isUnsupportedByServer, isTrue);
        expect(legacyUpload.statusCode, equals(HttpStatus.methodNotAllowed));

        final legacyFetch = await legacyClient.fetchTrustedPeers(
          serverUrl: 'https://hub.example.com',
          token: 'tok_example0001',
        );
        expect(legacyFetch.isUnsupportedByServer, isTrue);
        expect(legacyFetch.statusCode, equals(HttpStatus.notFound));

        // P2 #9: Captive portal / proxy returning HTTP 200 `{}` (missing `peers`
        // list) must fail cleanly instead of looking like an empty peer list.
        final captivePortalClient = PdaPeerTrustSyncClient(
          httpSender: (_) async => const PdaPeerTrustHttpResponse(
            statusCode: HttpStatus.ok,
            body: '{"ok":true}',
          ),
        );
        final captiveRes = await captivePortalClient.fetchTrustedPeers(
          serverUrl: 'https://hub.example.com',
          token: 'tok_example0001',
        );
        expect(captiveRes.status, equals(TrustedPeersFetchStatus.failed));
      },
    );

    test(
      'P0 regression: absorbNodeInfo never blind-trusts unknown peers pre-sync, awaits cold-start load, and serializes with resetAll',
      () async {
        // 1. Fresh store before any authoritative sync must NEVER insert a peer
        //    from /v1/nodes or node.presence.
        final freshStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        final preSyncRes = await freshStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-rogue',
            deviceId: 'dev-rogue',
            name: 'Rogue',
            kind: 'desktop',
            peerPublicKey: peerC.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.77:8443'],
              certFingerprint: 'badbeef',
            ),
          ),
        );
        expect(preSyncRes.updated, isFalse);
        expect(preSyncRes.needsAuthoritativeRefresh, isTrue);
        expect(freshStore.records, isEmpty);
        expect(freshStore.isPublicKeyTrusted(peerC.publicKeyHex), isFalse);

        // 2. Seed persisted cache at revocationEpoch = 9 on disk.
        await freshStore.reconcileTrustedPeers(
          revocationEpoch: 9,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              peerPublicKey: peerA.publicKeyHex,
              certFingerprint: 'authfp01',
            ),
          ],
        );

        // 3. Cold-start store whose directoryProvider is gated: calling
        //    reconcileTrustedPeers(epoch: 4) before load completes must wait
        //    for disk load and reject epoch 4 instead of wiping epoch 9 -> 0.
        final dirGate = Completer<Directory>();
        final coldStore = PdaPeerTrustStore(
          directoryProvider: () => dirGate.future,
        );
        final staleReconcileFuture = coldStore.reconcileTrustedPeers(
          revocationEpoch: 4,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-b',
              peerPublicKey: peerB.publicKeyHex,
            ),
          ],
        );
        dirGate.complete(tempDir);
        final staleResult = await staleReconcileFuture;
        expect(staleResult.staleIgnored, isTrue);
        expect(coldStore.revocationEpoch, equals(9));
        expect(coldStore.isPublicKeyTrusted(peerA.publicKeyHex), isTrue);
        expect(coldStore.isPublicKeyTrusted(peerB.publicKeyHex), isFalse);

        // 4. Concurrent load() + resetAll() must never resurrect disk records.
        final resetGate = Completer<Directory>();
        final racingStore = PdaPeerTrustStore(
          directoryProvider: () => resetGate.future,
        );
        final loadFuture = racingStore.load();
        final resetFuture = racingStore.resetAll();
        resetGate.complete(tempDir);
        await Future.wait<void>(<Future<void>>[loadFuture, resetFuture]);
        expect(racingStore.records, isEmpty);
        expect(racingStore.revocationEpoch, equals(0));
        expect(racingStore.hasAuthoritativeSync, isFalse);
      },
    );
  });

  group('PdaController PeerRouteCoordinator integration', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('plg41_ctrl_route_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'Make-Before-Break handover verifies subscribed mirror fromSeq before switching and keeps old link intact on timeout',
      () {
        fakeAsync((async) {
          final idStore = MemoryPdaPeerIdentityStore(
            initialSeed: _seedFromByte(0x61),
          );
          final trustStore = PdaPeerTrustStore(
            directoryProvider: () async => tempDir,
          );
          final ctrl = _createTestController(
            initialSettings: const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'tok_example0001',
              deviceId: 'dev-mobile-01',
            ),
            peerIdentityStore: idStore,
            peerTrustStore: trustStore,
            handoverVerifyTimeout: const Duration(milliseconds: 500),
          );
          var ctrlDisposed = false;
          addTearDown(() {
            if (!ctrlDisposed) ctrl.dispose();
          });

          // Establish an active subscribed session mirror at seq = 42.
          ctrl.mirrorsForTesting.markSubscribed('node-1', 'sess-1');
          final applied = ctrl.mirrorsForTesting.handleSessionSnapshot(
            wireSnapshotEnvelope(
              nodeId: 'node-1',
              sessionId: 'sess-1',
              seq: 42,
              title: 'MBB Session',
            ),
          );
          expect(applied, isTrue);

          // Install warm Relay fallback link.
          final relayChannel = _FakeFrameChannel(
            channelId: 'relay-1',
            kind: HubTransportKind.relayWs,
          );
          final relayLink = HubBoundLink(frameChannel: relayChannel);
          ctrl.peerRouteCoordinator.setFallbackLink(relayLink);

          // 1. Failing handover (silent candidate that never replies -> times out at 500ms).
          final silentLanChannel = _FakeFrameChannel(
            channelId: 'lan-silent',
            kind: HubTransportKind.lanDirect,
            pinnedNodeId: 'node-1',
          );
          final silentLanLink = HubBoundLink(
            frameChannel: silentLanChannel,
            nodeId: 'node-1',
          );

          bool? failedSwitchResult;
          unawaited(
            ctrl.peerRouteCoordinator
                .switchToLink(
                  nodeId: 'node-1',
                  newLink: silentLanLink,
                  trigger: ProbeTrigger.manual,
                )
                .then((v) => failedSwitchResult = v),
          );

          async.flushMicrotasks();
          // Verify Hub Protocol v1 session.subscribe wire format:
          // payload carries `nodeId`, no outbound `correlationId`, matches on `env.id`.
          expect(silentLanChannel.sent, hasLength(1));
          final subEnv = silentLanChannel.sent.single;
          expect(subEnv.type, equals(HubMessageType.sessionSubscribe));
          expect(subEnv.correlationId, isNull);
          expect(subEnv.id, isNotEmpty);
          expect(subEnv.payload['nodeId'], equals('node-1'));
          expect(subEnv.payload['sessionId'], equals('sess-1'));
          expect(subEnv.payload['fromSeq'], equals(42));
          expect(
            subEnv.payload['trigger'],
            equals(HubSubscribeTrigger.auto.wireValue),
          );

          // Advance deterministic fake clock past handoverVerifyTimeout.
          async.elapse(const Duration(milliseconds: 500));
          async.flushMicrotasks();

          expect(failedSwitchResult, isFalse);
          expect(silentLanChannel.isOpen, isFalse);
          // Existing Relay fallback link stayed 100% open & active!
          expect(relayChannel.isOpen, isTrue);
          expect(
            ctrl.activeTransportKindFor('node-1'),
            equals(HubTransportKind.relayWs),
          );

          // 2. Immediate abort on correlated Hub Protocol v1 `error` frame.
          final errorLanChannel = _FakeFrameChannel(
            channelId: 'lan-error',
            kind: HubTransportKind.lanDirect,
            pinnedNodeId: 'node-1',
            onSend: (env, ch) {
              if (env.type == HubMessageType.sessionSubscribe) {
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.error,
                    nodeId: 'node-1',
                    correlationId: env.id,
                    payload: const <String, Object?>{
                      'code': 'forbidden',
                      'message': 'Unauthorized session',
                    },
                  ),
                );
              }
            },
          );
          bool? errorSwitchResult;
          unawaited(
            ctrl.peerRouteCoordinator
                .switchToLink(
                  nodeId: 'node-1',
                  newLink: HubBoundLink(
                    frameChannel: errorLanChannel,
                    nodeId: 'node-1',
                  ),
                  trigger: ProbeTrigger.manual,
                )
                .then((v) => errorSwitchResult = v),
          );
          async.flushMicrotasks();
          expect(errorSwitchResult, isFalse);
          expect(errorLanChannel.isOpen, isFalse);
          expect(async.pendingTimers, isEmpty);

          // 3. Successful handover: candidate replays a delta + correlated
          //    `ack(detail: 'replayed', correlationId: env.id)`.
          final healthyLanChannel = _FakeFrameChannel(
            channelId: 'lan-healthy',
            kind: HubTransportKind.lanDirect,
            pinnedNodeId: 'node-1',
            onSend: (env, ch) {
              if (env.type == HubMessageType.sessionSubscribe) {
                ch.emitIncoming(
                  wireDeltaEnvelope(
                    nodeId: 'node-1',
                    sessionId: 'sess-1',
                    seq: 43,
                    ops: <Map<String, Object?>>[
                      <String, Object?>{
                        'op': 'entry_append',
                        'entry': wireAssistantEntry(
                          id: 'a-43',
                          text: 'Caught up over LAN',
                          seq: 43,
                        ),
                      },
                    ],
                  ),
                );
                ch.emitIncoming(
                  HubEnvelope(
                    type: HubMessageType.ack,
                    nodeId: 'node-1',
                    correlationId: env.id,
                    payload: const <String, Object?>{
                      'detail': 'replayed',
                      'sessionId': 'sess-1',
                    },
                  ),
                );
              }
            },
          );
          final healthyLanLink = HubBoundLink(
            frameChannel: healthyLanChannel,
            nodeId: 'node-1',
          );

          final switchedEvents = <PeerRouteSwitchedEvent>[];
          final sub = ctrl.peerRouteSwitches.listen(switchedEvents.add);
          addTearDown(sub.cancel);

          bool? okSwitchResult;
          unawaited(
            ctrl.peerRouteCoordinator
                .switchToLink(
                  nodeId: 'node-1',
                  newLink: healthyLanLink,
                  trigger: ProbeTrigger.manual,
                )
                .then((v) => okSwitchResult = v),
          );
          async.flushMicrotasks();

          expect(okSwitchResult, isTrue);
          expect(ctrl.mirrorFor('node-1', 'sess-1')?.lastSeq, equals(43));
          expect(
            ctrl.activeTransportKindFor('node-1'),
            equals(HubTransportKind.lanDirect),
          );
          expect(switchedEvents, hasLength(1));
          expect(switchedEvents.single.previousKind, equals(HubTransportKind.relayWs));
          expect(switchedEvents.single.activeKind, equals(HubTransportKind.lanDirect));
          // Warm Relay fallback remains open for failover.
          expect(relayChannel.isOpen, isTrue);

          // 4. Disposing controller while a handover is pending cancels timers
          //    cleanly with zero leaks.
          final disposeLanChannel = _FakeFrameChannel(
            channelId: 'lan-dispose',
            kind: HubTransportKind.lanDirect,
            pinnedNodeId: 'node-1',
          );
          unawaited(
            ctrl.peerRouteCoordinator.switchToLink(
              nodeId: 'node-1',
              newLink: HubBoundLink(
                frameChannel: disposeLanChannel,
                nodeId: 'node-1',
              ),
              trigger: ProbeTrigger.manual,
            ),
          );
          async.flushMicrotasks();
          expect(async.pendingTimers, hasLength(1));
          ctrlDisposed = true;
          ctrl.dispose();
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty);
        });
      },
    );

    test(
      'handleNetworkChanged clears AP-isolation negative cache and triggers event-driven probe on registered direct connector',
      () async {
        final peerA = await PdaPeerIdentity.fromSeed(_seedFromByte(0x71));
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          revocationEpoch: 1,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-mac-1',
              peerPublicKey: peerA.publicKeyHex,
            ),
          ],
        );
        await trustStore.absorbNodeInfo(
          HubNodeInfo(
            nodeId: 'node-mac-1',
            deviceId: 'dev-mac-1',
            name: 'MacBook',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.50:8443'],
            ),
          ),
          subnetKey: 'wifi-home',
        );

        final ctrl = _createTestController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          peerIdentityStore: MemoryPdaPeerIdentityStore(
            initialSeed: _seedFromByte(0x72),
          ),
          peerTrustStore: trustStore,
        );
        addTearDown(ctrl.dispose);

        var allowLanSuccess = false;
        final lanProbed = Completer<void>();
        final fakeLan = _FakeDirectConnector(
          kind: HubTransportKind.lanDirect,
          onConnect: (candidate, trigger, timeout) async {
            if (!allowLanSuccess) {
              throw const HubRelayException('AP isolation blocked LAN');
            }
            if (!lanProbed.isCompleted) lanProbed.complete();
            return HubBoundLink(
              frameChannel: _FakeFrameChannel(
                channelId: 'lan-upgraded',
                kind: HubTransportKind.lanDirect,
                pinnedNodeId: candidate.nodeId,
              ),
              nodeId: candidate.nodeId,
              networkId: candidate.networkId,
            );
          },
        );
        ctrl.registerTransportConnector(fakeLan);

        // Set initial network to hotel Wi-Fi (AP isolated) and probe -> negatively cached.
        ctrl.peerRouteCoordinator.markNetworkChanged('wifi-hotel');
        final relayFallback = HubBoundLink(
          frameChannel: _FakeFrameChannel(
            channelId: 'relay-warm',
            kind: HubTransportKind.relayWs,
          ),
        );
        ctrl.peerRouteCoordinator.setFallbackLink(relayFallback);

        await ctrl.probePeerRoute('node-mac-1', trigger: ProbeTrigger.startup);
        expect(
          ctrl.peerRouteCoordinator.isLanNegativelyCached(
            'node-mac-1',
            networkId: 'wifi-hotel',
          ),
          isTrue,
        );
        expect(fakeLan.attempts, hasLength(1));

        // Second probe on same network skips LAN due to negative cache.
        await ctrl.probePeerRoute('node-mac-1', trigger: ProbeTrigger.manual);
        expect(fakeLan.attempts, hasLength(1));

        // Network changes to home Wi-Fi -> clears negative cache and triggers probe!
        allowLanSuccess = true;
        ctrl.handleNetworkChanged('wifi-home');
        await lanProbed.future;
        await pumpEventQueue();

        expect(
          ctrl.peerRouteCoordinator.currentNetworkId,
          equals('wifi-home'),
        );
        expect(ctrl.peerRouteCoordinator.lanNegativeCacheSize, equals(0));
        expect(fakeLan.attempts, hasLength(2));
        expect(
          fakeLan.attempts.last.trigger,
          equals(ProbeTrigger.networkChanged),
        );
        expect(
          ctrl.activeTransportKindFor('node-mac-1'),
          equals(HubTransportKind.lanDirect),
        );
      },
    );

    test(
      'syncPeerIdentityAndTrust handles legacy 404 Hub without repeat spam and unpair resets trust cache while keeping local Ed25519 identity',
      () async {
        final peerA = await PdaPeerIdentity.fromSeed(_seedFromByte(0x81));
        final idStore = FilePdaPeerIdentityStore(
          directoryProvider: () async => tempDir,
          secretCipher: InMemoryTestSecretCipher(),
          seedGenerator: () => _seedFromByte(0x82),
        );
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );

        var putCount = 0;
        var getCount = 0;
        var returnLegacy404 = true;

        final syncClient = PdaPeerTrustSyncClient(
          httpSender: (req) async {
            if (req.method == 'PUT') {
              putCount++;
              if (returnLegacy404) {
                return const PdaPeerTrustHttpResponse(
                  statusCode: HttpStatus.notFound,
                  body: 'Not Found',
                );
              }
              return const PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: '{"ok":true}',
              );
            }
            if (req.method == 'GET') {
              getCount++;
              if (returnLegacy404) {
                return const PdaPeerTrustHttpResponse(
                  statusCode: HttpStatus.notFound,
                  body: 'Not Found',
                );
              }
              return PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: jsonEncode(<String, Object?>{
                  'ok': true,
                  'revocationEpoch': 9,
                  'peers': <Map<String, Object?>>[
                    <String, Object?>{
                      'deviceId': 'dev-a',
                      'peerPublicKey': peerA.publicKeyHex,
                    },
                  ],
                }),
              );
            }
            return const PdaPeerTrustHttpResponse(
              statusCode: HttpStatus.notFound,
              body: '',
            );
          },
        );

        final ctrl = _createTestController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          peerIdentityStore: idStore,
          peerTrustStore: trustStore,
          peerTrustSyncClient: syncClient,
        );
        addTearDown(ctrl.dispose);

        await ctrl.init(autoConnect: false);
        final initialPubKey = await ctrl.peerIdentityStore.getPublicKeyHex();

        // First sync against legacy 404 server degrades gracefully.
        await ctrl.syncPeerIdentityAndTrust();
        expect(putCount, equals(1));
        expect(getCount, equals(1));

        // Subsequent non-forced sync on same legacy server does not re-spam 404s.
        await ctrl.syncPeerIdentityAndTrust();
        expect(putCount, equals(1));
        expect(getCount, equals(1));

        // Upgraded server (force: true) syncs key + trusted peers at epoch 9.
        returnLegacy404 = false;
        await ctrl.syncPeerIdentityAndTrust(force: true);
        expect(putCount, equals(2));
        expect(getCount, equals(2));
        expect(ctrl.peerTrustStore.revocationEpoch, equals(9));
        expect(
          ctrl.peerTrustStore.isPublicKeyTrusted(peerA.publicKeyHex),
          isTrue,
        );

        // Unpair clears remote trusted peers and resets epoch to 0, while
        // preserving the device's Keystore-backed Ed25519 identity.
        await ctrl.unpair();
        expect(ctrl.peerTrustStore.records, isEmpty);
        expect(ctrl.peerTrustStore.revocationEpoch, equals(0));
        expect(ctrl.peerTrustStore.hasAuthoritativeSync, isFalse);
        expect(
          await ctrl.peerIdentityStore.getPublicKeyHex(),
          equals(initialPubKey),
        );
      },
    );

    test(
      'end-to-end loopback Hub pairAndConnect uploads Ed25519 PoP, syncs trusted peers, and absorbs node directHints',
      () async {
        final peerNodeIdentity = await PdaPeerIdentity.fromSeed(
          _seedFromByte(0x91),
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final peerKeyUploaded = Completer<Map<String, Object?>>();
        final trustedPeersFetched = Completer<void>();
        var wsConnectCount = 0;
        WebSocket? activeWs;

        server.listen((req) async {
          if (req.uri.path == '/v1/pair' && req.method == 'POST') {
            await utf8.decoder.bind(req).join();
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(const <String, Object?>{
                  'ok': true,
                  'deviceId': 'dev-mobile-e2e',
                  'deviceName': 'Test Phone',
                  'role': 'dual',
                  'token': 'tok_example0001',
                }),
              );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/ws') {
            wsConnectCount++;
            activeWs = await WebSocketTransformer.upgrade(req);
            activeWs!.listen((_) {});
            return;
          }
          if (req.uri.path == '/v1/devices/me/peer-key' &&
              req.method == 'PUT') {
            final raw = await utf8.decoder.bind(req).join();
            final map = jsonDecode(raw) as Map<String, Object?>;
            final pubHex = map['peerPublicKey']! as String;
            final proof = map['peerKeyProof']! as String;
            final ok = await verifyEd25519HexSignature(
              publicKeyHex: pubHex,
              message: utf8.encode(
                'polyglot-peer-key-v1:dev-mobile-e2e:$pubHex',
              ),
              signatureHex: proof,
            );
            if (!peerKeyUploaded.isCompleted) {
              peerKeyUploaded.complete(map);
            }
            req.response
              ..statusCode = ok ? HttpStatus.ok : HttpStatus.badRequest
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(<String, Object?>{'ok': ok}));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/devices/trusted-peers' &&
              req.method == 'GET') {
            if (!trustedPeersFetched.isCompleted) {
              trustedPeersFetched.complete();
            }
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'ok': true,
                  'revocationEpoch': 2,
                  'peers': <Map<String, Object?>>[
                    <String, Object?>{
                      'deviceId': 'dev-desktop-1',
                      'name': 'Workstation',
                      'role': 'node',
                      'peerPublicKey': peerNodeIdentity.publicKeyHex,
                    },
                  ],
                }),
              );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/nodes' && req.method == 'GET') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'ok': true,
                  'nodes': <Map<String, Object?>>[
                    <String, Object?>{
                      'nodeId': 'node-workstation',
                      'deviceId': 'dev-desktop-1',
                      'name': 'Workstation',
                      'kind': 'desktop',
                      'online': true,
                      'status': 'online',
                      'peerPublicKey': peerNodeIdentity.publicKeyHex,
                      'directHints': <String, Object?>{
                        'lanAddrs': const <String>['192.0.2.99:8443'],
                        'irohEndpointId': peerNodeIdentity.publicKeyHex,
                        'certFingerprint': 'deadbeef01',
                      },
                    },
                  ],
                }),
              );
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        });

        final idStore = FilePdaPeerIdentityStore(
          directoryProvider: () async => tempDir,
          secretCipher: InMemoryTestSecretCipher(),
          seedGenerator: () => _seedFromByte(0x92),
        );
        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        final ctrl = _createTestController(
          peerIdentityStore: idStore,
          peerTrustStore: trustStore,
        );
        addTearDown(() async {
          await activeWs?.close();
          ctrl.dispose();
        });

        await ctrl.init(autoConnect: false);
        final paired = await ctrl.pairAndConnect(
          serverUrl: 'http://127.0.0.1:${server.port}',
          pairingCode: 'PAIR-E2E',
          deviceName: 'Test Phone',
        );
        expect(paired, isTrue);

        final uploadedPayload = await peerKeyUploaded.future;
        await trustedPeersFetched.future;
        // Join the single-flight sync so trust reconciliation and node hint
        // re-absorption have completed deterministically.
        await ctrl.syncPeerIdentityAndTrust();
        await pumpEventQueue();

        expect(
          uploadedPayload['peerPublicKey'],
          equals(await idStore.getPublicKeyHex()),
        );
        expect(ctrl.peerTrustStore.revocationEpoch, equals(2));
        final trustedNode = ctrl.peerTrustStore.byNodeId('node-workstation');
        expect(trustedNode, isNotNull);
        expect(trustedNode!.allLanAddrs, contains('192.0.2.99:8443'));
        expect(trustedNode.irohEndpointId, equals(peerNodeIdentity.publicKeyHex));
        expect(trustedNode.certFingerprint, equals('deadbeef01'));

        // P1 #6: Managed fallbackLink reuses the single /v1/ws connection;
        // probing never opens an unmanaged duplicate WebSocket.
        expect(wsConnectCount, equals(1));
        expect(ctrl.peerRouteCoordinator.fallbackLink, isNotNull);
        await ctrl.probePeerRoute('node-workstation');
        expect(wsConnectCount, equals(1));

        // disconnect() detaches fallbackLink cleanly.
        await ctrl.disconnect();
        expect(ctrl.peerRouteCoordinator.fallbackLink, isNull);
      },
    );

    test(
      'P0/P1 regression: buildRouteCandidateFor strips untrusted nodes, revocation/rotation drops direct links, and unpair epoch blocks stale in-flight sync',
      () async {
        final peerA = await PdaPeerIdentity.fromSeed(_seedFromByte(0xA1));
        final peerARotated = await PdaPeerIdentity.fromSeed(_seedFromByte(0xA2));
        final peerRogue = await PdaPeerIdentity.fromSeed(_seedFromByte(0xA3));

        final trustStore = PdaPeerTrustStore(
          directoryProvider: () async => tempDir,
        );
        await trustStore.reconcileTrustedPeers(
          revocationEpoch: 3,
          peers: <HubTrustedPeer>[
            HubTrustedPeer(
              deviceId: 'dev-a',
              peerPublicKey: peerA.publicKeyHex,
              certFingerprint: 'authoritative-fp-a',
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
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.10:8443'],
              certFingerprint: 'untrusted-presence-fp',
            ),
          ),
        );

        var serverEpoch = 4;
        var serverPeers = <Map<String, Object?>>[
          <String, Object?>{
            'deviceId': 'dev-a',
            'peerPublicKey': peerARotated.publicKeyHex,
          },
        ];
        Completer<PdaPeerTrustHttpResponse>? heldGetCompleter;

        final syncClient = PdaPeerTrustSyncClient(
          httpSender: (req) async {
            if (req.method == 'PUT') {
              return const PdaPeerTrustHttpResponse(
                statusCode: HttpStatus.ok,
                body: '{"ok":true}',
              );
            }
            final gate = heldGetCompleter;
            if (gate != null) {
              return gate.future;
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

        final ctrl = _createTestController(
          initialSettings: const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'tok_example0001',
            deviceId: 'dev-mobile-01',
          ),
          peerIdentityStore: MemoryPdaPeerIdentityStore(
            initialSeed: _seedFromByte(0xA4),
          ),
          peerTrustStore: trustStore,
          peerTrustSyncClient: syncClient,
        );
        addTearDown(ctrl.dispose);
        await ctrl.init(autoConnect: false);

        // 1. P0 #2: Untrusted live node must have peerPublicKey & directHints
        //    stripped; trusted node keeps authoritative certFingerprint.
        ctrl.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: 'node-rogue',
            deviceId: 'dev-rogue',
            name: 'Untrusted',
            kind: 'desktop',
            peerPublicKey: peerRogue.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.88:8443'],
              certFingerprint: 'rogue-fp',
            ),
          ),
          HubNodeInfo(
            nodeId: 'node-a',
            deviceId: 'dev-a',
            name: 'Node A',
            kind: 'desktop',
            peerPublicKey: peerA.publicKeyHex,
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.10:8443'],
              certFingerprint: 'spoofed-live-fp',
            ),
          ),
        ]);

        final rogueCandidate = ctrl.buildRouteCandidateFor('node-rogue');
        expect(rogueCandidate.nodeId, equals('node-rogue'));
        expect(rogueCandidate.peerPublicKey, isNull);
        expect(rogueCandidate.directHints, isNull);

        final trustedCandidate = ctrl.buildRouteCandidateFor('node-a');
        expect(trustedCandidate.peerPublicKey, equals(peerA.publicKeyHex));
        expect(trustedCandidate.certFingerprint, equals('authoritative-fp-a'));

        // 2. P1 #3: Key rotation immediately tears down active direct link.
        final lanCh1 = _FakeFrameChannel(
          channelId: 'lan-before-rotate',
          kind: HubTransportKind.lanDirect,
          pinnedNodeId: 'node-a',
        );
        final switched1 = await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-a',
          newLink: HubBoundLink(frameChannel: lanCh1, nodeId: 'node-a'),
          trigger: ProbeTrigger.manual,
        );
        expect(switched1, isTrue);
        expect(lanCh1.isOpen, isTrue);

        await ctrl.syncPeerIdentityAndTrust(force: true);
        expect(lanCh1.isOpen, isFalse);
        expect(
          ctrl.peerTrustStore.byNodeId('node-a')?.peerPublicKey,
          equals(peerARotated.publicKeyHex),
        );

        // 3. P1 #3: Revocation immediately tears down active direct link.
        final lanCh2 = _FakeFrameChannel(
          channelId: 'lan-before-revoke',
          kind: HubTransportKind.lanDirect,
          pinnedNodeId: 'node-a',
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-a',
          newLink: HubBoundLink(frameChannel: lanCh2, nodeId: 'node-a'),
          trigger: ProbeTrigger.manual,
        );
        expect(lanCh2.isOpen, isTrue);

        serverEpoch = 5;
        serverPeers = const <Map<String, Object?>>[];
        await ctrl.syncPeerIdentityAndTrust(force: true);
        expect(lanCh2.isOpen, isFalse);
        expect(ctrl.peerTrustStore.records, isEmpty);

        // 4. P1 #4: unpair() drops active direct links AND _pairingEpoch blocks
        //    an in-flight old-Hub sync from writing stale peers back to disk.
        final lanCh3 = _FakeFrameChannel(
          channelId: 'lan-before-unpair',
          kind: HubTransportKind.lanDirect,
          pinnedNodeId: 'node-orphan',
        );
        await ctrl.peerRouteCoordinator.switchToLink(
          nodeId: 'node-orphan',
          newLink: HubBoundLink(frameChannel: lanCh3, nodeId: 'node-orphan'),
          trigger: ProbeTrigger.manual,
        );
        expect(lanCh3.isOpen, isTrue);

        heldGetCompleter = Completer<PdaPeerTrustHttpResponse>();
        final staleInflightSync = ctrl.syncPeerIdentityAndTrust(force: true);
        await pumpEventQueue();

        await ctrl.unpair();
        expect(lanCh3.isOpen, isFalse);
        expect(ctrl.peerTrustStore.records, isEmpty);
        expect(ctrl.peerTrustStore.revocationEpoch, equals(0));

        // Release old Hub's response AFTER unpair -> must be discarded!
        heldGetCompleter.complete(
          PdaPeerTrustHttpResponse(
            statusCode: HttpStatus.ok,
            body: jsonEncode(<String, Object?>{
              'ok': true,
              'revocationEpoch': 11,
              'peers': <Map<String, Object?>>[
                <String, Object?>{
                  'deviceId': 'dev-old-hub',
                  'peerPublicKey': peerA.publicKeyHex,
                },
              ],
            }),
          ),
        );
        await staleInflightSync;
        expect(ctrl.peerTrustStore.records, isEmpty);
        expect(ctrl.peerTrustStore.revocationEpoch, equals(0));
      },
    );
  });
}
