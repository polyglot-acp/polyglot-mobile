import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_peer_identity_store.dart';
import 'pda_secret_store.dart';
import 'pda_settings_store.dart';

/// Fallback subnet bucket key used when absorbing LAN direct hints before an
/// OS network/SSID identifier is reported.
const String kDefaultPeerSubnetKey = '__default__';

/// Request envelope dispatched by [PdaPeerTrustSyncClient] over HTTP(S).
@immutable
final class PdaPeerTrustHttpRequest {
  const PdaPeerTrustHttpRequest({
    required this.method,
    required this.uri,
    required this.headers,
    this.body,
    this.timeout = const Duration(seconds: 12),
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String? body;
  final Duration timeout;
}

/// Response envelope returned to [PdaPeerTrustSyncClient].
@immutable
final class PdaPeerTrustHttpResponse {
  const PdaPeerTrustHttpResponse({
    required this.statusCode,
    required this.body,
  });

  final int statusCode;
  final String body;
}

/// Injectable HTTP transport callback enabling deterministic unit tests
/// without binding real sockets.
typedef PdaPeerTrustHttpSender =
    Future<PdaPeerTrustHttpResponse> Function(PdaPeerTrustHttpRequest request);

/// Tenant-scoped trusted peer device view returned by
/// `GET /v1/devices/trusted-peers` (`polyglot-server/internal/auth/peer_key.go`).
@immutable
final class HubTrustedPeer {
  const HubTrustedPeer({
    required this.deviceId,
    required this.peerPublicKey,
    this.userId = '',
    this.name = '',
    this.role = '',
    this.certFingerprint,
    this.createdAt,
    this.lastSeenAt,
  });

  factory HubTrustedPeer.fromJson(Map<String, Object?> json) {
    final rawCert = (json['certFingerprint'] as String?)?.trim() ?? '';
    return HubTrustedPeer(
      deviceId: (json['deviceId'] as String?)?.trim() ?? '',
      userId: (json['userId'] as String?)?.trim() ?? '',
      name: (json['name'] as String?)?.trim() ?? '',
      role: (json['role'] as String?)?.trim() ?? '',
      peerPublicKey: (json['peerPublicKey'] as String?)?.trim() ?? '',
      certFingerprint: rawCert.isEmpty ? null : rawCert,
      createdAt: _parseIsoUtc(json['createdAt']),
      lastSeenAt: _parseIsoUtc(json['lastSeenAt']),
    );
  }

  final String deviceId;
  final String userId;
  final String name;
  final String role;
  final String peerPublicKey;
  final String? certFingerprint;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;

  static DateTime? _parseIsoUtc(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw.trim())?.toUtc();
  }
}

/// Optional Ed25519 Proof-of-Possession fields for `POST /v1/pair`.
@immutable
final class PeerPairKeyPayload {
  const PeerPairKeyPayload({
    required this.peerPublicKey,
    required this.peerKeyProof,
    this.certFingerprint,
  });

  final String peerPublicKey;
  final String peerKeyProof;
  final String? certFingerprint;

  Map<String, Object?> toJson() => <String, Object?>{
    'peerPublicKey': peerPublicKey,
    'peerKeyProof': peerKeyProof,
    if (certFingerprint != null && certFingerprint!.trim().isNotEmpty)
      'certFingerprint': certFingerprint!.trim(),
  };
}

/// Outcome of `PUT /v1/devices/me/peer-key`.
enum PeerKeyUploadStatus { uploaded, unsupportedByServer, failed }

@immutable
final class PeerKeyUploadResult {
  const PeerKeyUploadResult({
    required this.status,
    this.statusCode,
    this.error,
  });

  const PeerKeyUploadResult.uploaded({int statusCode = HttpStatus.ok})
    : this(status: PeerKeyUploadStatus.uploaded, statusCode: statusCode);

  const PeerKeyUploadResult.unsupportedByServer({required int statusCode})
    : this(
        status: PeerKeyUploadStatus.unsupportedByServer,
        statusCode: statusCode,
      );

  const PeerKeyUploadResult.failed(String error, {int? statusCode})
    : this(
        status: PeerKeyUploadStatus.failed,
        statusCode: statusCode,
        error: error,
      );

  final PeerKeyUploadStatus status;
  final int? statusCode;
  final String? error;

  bool get isUploaded => status == PeerKeyUploadStatus.uploaded;
  bool get isUnsupportedByServer =>
      status == PeerKeyUploadStatus.unsupportedByServer;
}

/// Outcome of `GET /v1/devices/trusted-peers`.
enum TrustedPeersFetchStatus { synced, unsupportedByServer, failed }

@immutable
final class TrustedPeersFetchResult {
  const TrustedPeersFetchResult({
    required this.status,
    this.revocationEpoch = 0,
    this.peers = const <HubTrustedPeer>[],
    this.statusCode,
    this.error,
  });

  const TrustedPeersFetchResult.synced({
    required int revocationEpoch,
    required List<HubTrustedPeer> peers,
    int statusCode = HttpStatus.ok,
  }) : this(
         status: TrustedPeersFetchStatus.synced,
         revocationEpoch: revocationEpoch,
         peers: peers,
         statusCode: statusCode,
       );

  const TrustedPeersFetchResult.unsupportedByServer({required int statusCode})
    : this(
        status: TrustedPeersFetchStatus.unsupportedByServer,
        statusCode: statusCode,
      );

  const TrustedPeersFetchResult.failed(String error, {int? statusCode})
    : this(
        status: TrustedPeersFetchStatus.failed,
        statusCode: statusCode,
        error: error,
      );

  final TrustedPeersFetchStatus status;
  final int revocationEpoch;
  final List<HubTrustedPeer> peers;
  final int? statusCode;
  final String? error;

  bool get isSynced => status == TrustedPeersFetchStatus.synced;
  bool get isUnsupportedByServer =>
      status == TrustedPeersFetchStatus.unsupportedByServer;
}

/// HTTP sync client for `polyglot-server` peer-identity registration and
/// trusted-peer key directory (`PLG-41`).
///
/// Degrades gracefully (`unsupportedByServer`) when talking to legacy Hub
/// servers that return HTTP 404 or 405 for `/v1/devices/me/peer-key` or
/// `/v1/devices/trusted-peers`.
final class PdaPeerTrustSyncClient {
  PdaPeerTrustSyncClient({
    PdaPeerTrustHttpSender? httpSender,
    this.requestTimeout = const Duration(seconds: 12),
  }) : _httpSender = httpSender ?? _defaultHttpSend;

  final PdaPeerTrustHttpSender _httpSender;
  final Duration requestTimeout;

  /// Builds signed `POST /v1/pair` PoP registration fields.
  Future<PeerPairKeyPayload> buildPairKeyPayload({
    required String pairingCode,
    required PdaPeerIdentity identity,
    String? certFingerprint,
  }) async {
    final proof = await identity.signPairKeyProof(pairingCode);
    final cleanCert = certFingerprint?.trim();
    return PeerPairKeyPayload(
      peerPublicKey: identity.publicKeyHex,
      peerKeyProof: proof,
      certFingerprint: (cleanCert != null && cleanCert.isNotEmpty)
          ? cleanCert
          : null,
    );
  }

  /// Binds this device's Ed25519 public key via `PUT /v1/devices/me/peer-key`
  /// with a Proof-of-Possession signature over `"polyglot-peer-key-v1:<deviceId>:<pubKeyHex>"`.
  Future<PeerKeyUploadResult> uploadMyPeerKey({
    required String serverUrl,
    required String token,
    required String deviceId,
    required PdaPeerIdentity identity,
    String? certFingerprint,
  }) async {
    final cleanToken = token.trim();
    final cleanDeviceId = deviceId.trim();
    if (cleanToken.isEmpty || cleanDeviceId.isEmpty) {
      return const PeerKeyUploadResult.failed(
        'Missing pairing token or deviceId for peer key upload.',
      );
    }

    final Uri uri;
    try {
      final baseUri = parseHubBaseUri(serverUrl);
      uri = resolveHubEndpoint(baseUri, '/v1/devices/me/peer-key');
    } catch (err) {
      return PeerKeyUploadResult.failed(err.toString());
    }

    try {
      final proof = await identity.signPeerKeyProof(cleanDeviceId);
      final cleanCert = certFingerprint?.trim();
      final body = jsonEncode(<String, Object?>{
        'peerPublicKey': identity.publicKeyHex,
        'peerKeyProof': proof,
        if (cleanCert != null && cleanCert.isNotEmpty)
          'certFingerprint': cleanCert,
      });
      final response = await _httpSender(
        PdaPeerTrustHttpRequest(
          method: 'PUT',
          uri: uri,
          headers: <String, String>{
            HttpHeaders.authorizationHeader: 'Bearer $cleanToken',
            HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
            HttpHeaders.acceptHeader: 'application/json',
          },
          body: body,
          timeout: requestTimeout,
        ),
      );
      if (response.statusCode == HttpStatus.notFound ||
          response.statusCode == HttpStatus.methodNotAllowed) {
        return PeerKeyUploadResult.unsupportedByServer(
          statusCode: response.statusCode,
        );
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return PeerKeyUploadResult.uploaded(statusCode: response.statusCode);
      }
      return PeerKeyUploadResult.failed(
        _extractHttpErrorMessage(response.body, response.statusCode),
        statusCode: response.statusCode,
      );
    } catch (err) {
      return PeerKeyUploadResult.failed(err.toString());
    }
  }

  /// Fetches the authoritative list of non-revoked same-account devices and
  /// monotonic `revocationEpoch` via `GET /v1/devices/trusted-peers`.
  Future<TrustedPeersFetchResult> fetchTrustedPeers({
    required String serverUrl,
    required String token,
  }) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      return const TrustedPeersFetchResult.failed(
        'Missing pairing token for trusted peers fetch.',
      );
    }

    final Uri uri;
    try {
      final baseUri = parseHubBaseUri(serverUrl);
      uri = resolveHubEndpoint(baseUri, '/v1/devices/trusted-peers');
    } catch (err) {
      return TrustedPeersFetchResult.failed(err.toString());
    }

    try {
      final response = await _httpSender(
        PdaPeerTrustHttpRequest(
          method: 'GET',
          uri: uri,
          headers: <String, String>{
            HttpHeaders.authorizationHeader: 'Bearer $cleanToken',
            HttpHeaders.acceptHeader: 'application/json',
          },
          timeout: requestTimeout,
        ),
      );
      if (response.statusCode == HttpStatus.notFound ||
          response.statusCode == HttpStatus.methodNotAllowed) {
        return TrustedPeersFetchResult.unsupportedByServer(
          statusCode: response.statusCode,
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return TrustedPeersFetchResult.failed(
          _extractHttpErrorMessage(response.body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<Object?, Object?>) {
        return TrustedPeersFetchResult.failed(
          'Malformed trusted-peers response body.',
          statusCode: response.statusCode,
        );
      }
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));
      final rawEpoch = map['revocationEpoch'];
      final epoch = rawEpoch is num ? rawEpoch.toInt() : 0;
      final rawPeers = map['peers'];
      if (rawPeers is! List) {
        return TrustedPeersFetchResult.failed(
          'Malformed trusted-peers response: missing "peers" list.',
          statusCode: response.statusCode,
        );
      }
      final peers = <HubTrustedPeer>[];
      for (final item in rawPeers) {
        if (item is! Map) continue;
        final parsed = HubTrustedPeer.fromJson(
          item.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (parsed.deviceId.isEmpty) continue;
        if (!isValidEd25519PublicKeyHex(parsed.peerPublicKey)) continue;
        peers.add(parsed);
      }
      return TrustedPeersFetchResult.synced(
        revocationEpoch: epoch < 0 ? 0 : epoch,
        peers: List<HubTrustedPeer>.unmodifiable(peers),
        statusCode: response.statusCode,
      );
    } catch (err) {
      return TrustedPeersFetchResult.failed(err.toString());
    }
  }

  static String _extractHttpErrorMessage(String rawBody, int statusCode) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map) {
        final msg = (decoded['error'] ?? decoded['message'])?.toString().trim();
        if (msg != null && msg.isNotEmpty) {
          return 'HTTP $statusCode: $msg';
        }
      }
    } catch (_) {
      // Ignore non-JSON error payloads.
    }
    return 'HTTP $statusCode';
  }

  static Future<PdaPeerTrustHttpResponse> _defaultHttpSend(
    PdaPeerTrustHttpRequest req,
  ) async {
    final client = PolyglotHttpClient.create(connectionTimeout: req.timeout);
    try {
      final httpReq = await client
          .openUrl(req.method, req.uri)
          .timeout(req.timeout);
      for (final entry in req.headers.entries) {
        httpReq.headers.set(entry.key, entry.value);
      }
      if (req.body != null) {
        httpReq.add(utf8.encode(req.body!));
      }
      final httpRes = await httpReq.close().timeout(req.timeout);
      final responseBody = await httpRes
          .transform(utf8.decoder)
          .join()
          .timeout(req.timeout);
      return PdaPeerTrustHttpResponse(
        statusCode: httpRes.statusCode,
        body: responseBody,
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// Result of reconciling [PdaPeerTrustStore] against an authoritative
/// `GET /v1/devices/trusted-peers` snapshot (`PLG-41`).
@immutable
final class TrustedPeersReconcileResult {
  const TrustedPeersReconcileResult({
    this.mutatedCount = 0,
    this.invalidatedNodeIds = const <String>{},
    this.staleIgnored = false,
  });

  /// Number of peer records added, updated, or pruned.
  final int mutatedCount;

  /// Node IDs whose trust was revoked or whose `peerPublicKey` rotated during
  /// reconciliation and whose active direct links must be terminated
  /// immediately.
  final Set<String> invalidatedNodeIds;

  /// `true` when the incoming snapshot carried a lower `revocationEpoch` than
  /// the local cache and was ignored to prevent rollback/resurrection.
  final bool staleIgnored;
}

/// Result of absorbing an online [HubNodeInfo] snapshot into [PdaPeerTrustStore].
@immutable
final class NodeTrustAbsorptionResult {
  const NodeTrustAbsorptionResult({
    this.updated = false,
    this.needsAuthoritativeRefresh = false,
  });

  /// Whether the trust cache mutated and persisted.
  final bool updated;

  /// Whether an online node carried a valid `peerPublicKey` that is not yet
  /// verified by the authoritative `/v1/devices/trusted-peers` snapshot (or
  /// mismatched an existing record), indicating a one-shot refresh is warranted.
  final bool needsAuthoritativeRefresh;
}

/// Atomic file-backed persistence wrapper around `polyglot_core`'s
/// [PeerTrustCache] (`PLG-41`).
///
/// Tracks monotonic [revocationEpoch], prunes revoked peer devices upon
/// authoritative Hub sync, and safely absorbs online [HubNodeInfo]
/// `directHints` without allowing stale presence frames to resurrect revoked
/// peers.
final class PdaPeerTrustStore {
  PdaPeerTrustStore({
    Future<Directory> Function()? directoryProvider,
    DateTime Function()? clock,
    this.maxPeers = PeerTrustCache.defaultMaxPeers,
    this.maxSubnetsPerPeer = PeerTrustCache.defaultMaxSubnetsPerPeer,
    this.maxAddrsPerSubnet = PeerTrustCache.defaultMaxAddrsPerSubnet,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationSupportDirectory,
       _clock = clock ?? _utcNow,
       _cache = PeerTrustCache(
         maxPeers: maxPeers,
         maxSubnetsPerPeer: maxSubnetsPerPeer,
         maxAddrsPerSubnet: maxAddrsPerSubnet,
       );

  static DateTime _utcNow() => DateTime.now().toUtc();
  static const String _fileName = 'pda_peer_trust_cache.json';

  final Future<Directory> Function() _directoryProvider;
  final DateTime Function() _clock;
  final int maxPeers;
  final int maxSubnetsPerPeer;
  final int maxAddrsPerSubnet;

  PeerTrustCache _cache;
  bool _loaded = false;
  Future<void>? _loadInFlight;
  int _resetGeneration = 0;
  bool _hasAuthoritativeSync = false;
  Future<void> _writeQueue = Future<void>.value();
  int _writeSeq = 0;

  PeerTrustCache get cache => _cache;
  int get revocationEpoch => _cache.revocationEpoch;
  bool get isLoaded => _loaded;
  bool get hasAuthoritativeSync => _hasAuthoritativeSync;
  List<PeerTrustRecord> get records => _cache.records;

  PeerTrustRecord? byNodeId(String nodeId) => _cache.byNodeId(nodeId);
  PeerTrustRecord? byPublicKey(String peerPublicKey) =>
      _cache.byPublicKey(peerPublicKey);
  bool isPublicKeyTrusted(String peerPublicKey) =>
      _cache.isPublicKeyTrusted(peerPublicKey);

  PeerTrustRecord? byDeviceId(String deviceId) {
    final target = deviceId.trim();
    if (target.isEmpty) return null;
    for (final record in _cache.records) {
      if (record.deviceId == target) return record;
    }
    return null;
  }

  Future<File?> _tryResolveFile() async {
    try {
      final dir = await _directoryProvider();
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      return File(p.join(dir.path, _fileName));
    } catch (_) {
      // Safe fallback when path_provider is absent in headless host tests.
      return null;
    }
  }

  /// Loads any persisted [PeerTrustCache] snapshot from disk (single-flight).
  Future<void> load() async {
    if (_loaded) return;
    final inflight = _loadInFlight;
    if (inflight != null) return inflight;

    final future = _loadInternal();
    _loadInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_loadInFlight, future)) {
        _loadInFlight = null;
      }
    }
  }

  Future<void> _loadInternal() async {
    final startGen = _resetGeneration;
    final file = await _tryResolveFile();
    if (_resetGeneration != startGen) return;
    if (file == null || !file.existsSync()) {
      _loaded = true;
      return;
    }
    try {
      final raw = await file.readAsString();
      if (_resetGeneration != startGen) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        await backupCorruptJsonFile(file);
        return;
      }
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));
      final loadedCache = PeerTrustCache.fromJson(
        map,
        maxPeers: maxPeers,
        maxSubnetsPerPeer: maxSubnetsPerPeer,
        maxAddrsPerSubnet: maxAddrsPerSubnet,
      );
      if (_resetGeneration != startGen) return;
      _cache = loadedCache;
      if (map['hasAuthoritativeSync'] == true || loadedCache.revocationEpoch > 0) {
        _hasAuthoritativeSync = true;
      }
    } on FormatException {
      if (_resetGeneration == startGen) {
        await backupCorruptJsonFile(file);
      }
    } catch (_) {
      // Keep clean in-memory cache on unreadable disk state.
    } finally {
      if (_resetGeneration == startGen) {
        _loaded = true;
      }
    }
  }

  /// Atomically persists the current [PeerTrustCache] snapshot to disk.
  Future<void> save() {
    final payload = <String, Object?>{
      ..._cache.toJson(),
      'hasAuthoritativeSync': _hasAuthoritativeSync,
    };
    final next = _writeQueue.then((_) async {
      final file = await _tryResolveFile();
      if (file == null) return;
      final tmp = File('${file.path}.${++_writeSeq}.tmp');
      final encoded = const JsonEncoder.withIndent('  ').convert(payload);
      await tmp.writeAsString(encoded, flush: true);
      try {
        await tmp.rename(file.path);
      } on FileSystemException {
        if (file.existsSync()) {
          await file.delete();
        }
        await tmp.rename(file.path);
      }
    });
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  /// Reconciles the local cache against an authoritative
  /// `GET /v1/devices/trusted-peers` snapshot stamped with [revocationEpoch].
  ///
  /// Always awaits [load] before mutating so cold-start races can never wipe a
  /// persisted `revocationEpoch`. Enforces monotonic [revocationEpoch]:
  /// responses older than the local epoch are ignored so stale responses can
  /// never resurrect revoked peers. Any previously cached peer absent from
  /// [peers] is pruned immediately, and all revoked or key-rotated node IDs are
  /// returned in [TrustedPeersReconcileResult.invalidatedNodeIds] so callers
  /// can immediately terminate active direct links.
  Future<TrustedPeersReconcileResult> reconcileTrustedPeers({
    required List<HubTrustedPeer> peers,
    required int revocationEpoch,
    String? excludeDeviceId,
  }) async {
    final startGen = _resetGeneration;
    await load();
    if (_resetGeneration != startGen) {
      return const TrustedPeersReconcileResult(staleIgnored: true);
    }
    if (revocationEpoch < _cache.revocationEpoch) {
      return const TrustedPeersReconcileResult(staleIgnored: true);
    }

    final excluded = excludeDeviceId?.trim() ?? '';
    final validPeers = <String, HubTrustedPeer>{};
    for (final peer in peers) {
      final devId = peer.deviceId.trim();
      if (devId.isEmpty) continue;
      if (excluded.isNotEmpty && devId == excluded) continue;
      if (!isValidEd25519PublicKeyHex(peer.peerPublicKey)) continue;
      validPeers[devId] = peer;
    }

    final previousEpoch = _cache.revocationEpoch;
    final wasAuthoritative = _hasAuthoritativeSync;
    final existingByDeviceId = <String, PeerTrustRecord>{
      for (final record in _cache.records)
        if (record.deviceId.isNotEmpty) record.deviceId: record,
    };

    final revokedNodeIds = <String>[];
    final revokedDeviceIds = <String>[];
    final invalidatedNodeIds = <String>{};
    for (final record in _cache.records) {
      if (record.deviceId.isEmpty) {
        revokedNodeIds.add(record.nodeId);
        if (record.nodeId.isNotEmpty) invalidatedNodeIds.add(record.nodeId);
      } else if (!validPeers.containsKey(record.deviceId)) {
        revokedDeviceIds.add(record.deviceId);
        if (record.nodeId.isNotEmpty) invalidatedNodeIds.add(record.nodeId);
      }
    }

    final removedCount = _cache.applyRevocationList(
      revokedNodeIds: revokedNodeIds,
      revokedDeviceIds: revokedDeviceIds,
      revocationEpoch: revocationEpoch,
    );

    var mutatedCount = removedCount;
    final now = _clock().toUtc();
    for (final peer in validPeers.values) {
      final prev = existingByDeviceId[peer.deviceId];
      final keyRotated =
          prev != null && prev.peerPublicKey != peer.peerPublicKey;
      if (keyRotated && prev.nodeId.isNotEmpty) {
        invalidatedNodeIds.add(prev.nodeId);
      }
      final resolvedNodeId =
          (prev != null && prev.nodeId.isNotEmpty) ? prev.nodeId : peer.deviceId;
      final resolvedCertFp =
          peer.certFingerprint ?? (keyRotated ? null : prev?.certFingerprint);
      final nextRecord = PeerTrustRecord(
        nodeId: resolvedNodeId,
        deviceId: peer.deviceId,
        peerPublicKey: peer.peerPublicKey,
        certFingerprint: resolvedCertFp,
        lanAddrsBySubnet: prev?.lanAddrsBySubnet ?? const <String, List<String>>{},
        irohEndpointId: keyRotated ? null : prev?.irohEndpointId,
        irohRelayUrl: keyRotated ? null : prev?.irohRelayUrl,
        revocationEpoch: revocationEpoch,
        trustedAt: now,
      );

      final changed =
          prev == null ||
          prev.nodeId != nextRecord.nodeId ||
          prev.peerPublicKey != nextRecord.peerPublicKey ||
          prev.certFingerprint != nextRecord.certFingerprint ||
          prev.revocationEpoch != nextRecord.revocationEpoch;
      if (_cache.upsert(nextRecord) && changed) {
        mutatedCount++;
      }
    }

    _hasAuthoritativeSync = true;
    if (mutatedCount > 0 ||
        _cache.revocationEpoch != previousEpoch ||
        !wasAuthoritative) {
      await save();
    }
    return TrustedPeersReconcileResult(
      mutatedCount: mutatedCount,
      invalidatedNodeIds: Set<String>.unmodifiable(invalidatedNodeIds),
    );
  }

  /// Absorbs `directHints` and `nodeId` binding from an online [HubNodeInfo]
  /// delivered by `/v1/nodes` or `node.presence` for ALREADY-TRUSTED peers.
  ///
  /// Security invariants (`PLG-41`):
  /// - Always awaits [load] first so cold-start presence can never overwrite a
  ///   persisted `revocationEpoch`.
  /// - NEVER trusts or inserts a brand-new peer from `/v1/nodes` or
  ///   `node.presence` (even before the first authoritative sync completes).
  ///   New trust records originate strictly from authoritative
  ///   [reconcileTrustedPeers]; unknown nodes with a valid `peerPublicKey`
  ///   signal [NodeTrustAbsorptionResult.needsAuthoritativeRefresh].
  /// - Malformed or small-order `peerPublicKey` values are always rejected.
  /// - Never overwrites an already-pinned authoritative `certFingerprint` with
  ///   an unverified presence `directHints.certFingerprint`.
  Future<NodeTrustAbsorptionResult> absorbNodeInfo(
    HubNodeInfo node, {
    String? subnetKey,
  }) async {
    final nodeId = node.nodeId.trim();
    if (nodeId.isEmpty || !node.online) {
      return const NodeTrustAbsorptionResult();
    }

    final startGen = _resetGeneration;
    await load();
    if (_resetGeneration != startGen) {
      return const NodeTrustAbsorptionResult();
    }

    final rawPubKey = node.peerPublicKey?.trim() ?? '';
    final hasValidPubKey =
        rawPubKey.isNotEmpty && isValidEd25519PublicKeyHex(rawPubKey);
    if (rawPubKey.isNotEmpty && !hasValidPubKey) {
      return const NodeTrustAbsorptionResult();
    }

    final deviceId = node.deviceId.trim();
    final existing =
        _cache.byNodeId(nodeId) ??
        (deviceId.isNotEmpty ? byDeviceId(deviceId) : null);

    if (existing != null) {
      if (hasValidPubKey && rawPubKey != existing.peerPublicKey) {
        return const NodeTrustAbsorptionResult(
          needsAuthoritativeRefresh: true,
        );
      }

      var updatedRecord = existing;
      var changed = false;

      if (existing.nodeId != nodeId) {
        if (existing.nodeId == existing.deviceId) {
          _cache.revokeByNodeId(existing.nodeId);
        }
        updatedRecord = updatedRecord.copyWith(nodeId: nodeId);
        changed = true;
      }

      final hints = node.directHints;
      if (hints != null && hints.isNotEmpty) {
        if (hints.irohEndpointId != null &&
            hints.irohEndpointId == updatedRecord.peerPublicKey &&
            hints.irohEndpointId != updatedRecord.irohEndpointId) {
          updatedRecord = updatedRecord.copyWith(
            irohEndpointId: hints.irohEndpointId,
          );
          changed = true;
        }
        final rawIrohRelayUrl = hints.irohRelayUrl;
        if (rawIrohRelayUrl != null) {
          final normalizedRelayUrl = PdaSettings.tryNormalizeIrohRelayUrl(
            rawIrohRelayUrl,
          );
          if (normalizedRelayUrl != null &&
              normalizedRelayUrl.isNotEmpty &&
              normalizedRelayUrl != updatedRecord.irohRelayUrl) {
            updatedRecord = updatedRecord.copyWith(
              irohRelayUrl: normalizedRelayUrl,
            );
            changed = true;
          }
        }
        // Authoritative certFingerprint pinned from `/v1/devices/trusted-peers`
        // must never be overwritten by unverified presence hints.
        if (updatedRecord.certFingerprint == null &&
            hints.certFingerprint != null) {
          updatedRecord = updatedRecord.copyWith(
            certFingerprint: hints.certFingerprint,
          );
          changed = true;
        }
      }

      if (changed) {
        _cache.upsert(updatedRecord);
      }

      if (hints != null && hints.lanAddrs.isNotEmpty) {
        final effectiveSubnet = _normalizeSubnetKey(subnetKey);
        final beforeAddrs = _cache.byNodeId(nodeId)?.lanAddrsForSubnet(
          effectiveSubnet,
        );
        // Record in reverse order so the first advertised address lands at MRU index 0.
        for (var i = hints.lanAddrs.length - 1; i >= 0; i--) {
          _cache.recordLanAddr(
            nodeId: nodeId,
            subnetKey: effectiveSubnet,
            addr: hints.lanAddrs[i],
          );
        }
        final afterAddrs = _cache.byNodeId(nodeId)?.lanAddrsForSubnet(
          effectiveSubnet,
        );
        if (!_stringListEquals(beforeAddrs, afterAddrs)) {
          changed = true;
        }
      }

      if (changed) {
        await save();
      }
      return NodeTrustAbsorptionResult(updated: changed);
    }

    if (hasValidPubKey) {
      return const NodeTrustAbsorptionResult(needsAuthoritativeRefresh: true);
    }
    return const NodeTrustAbsorptionResult();
  }

  /// Clears all cached peer records and resets [revocationEpoch] to `0`,
  /// deleting the persisted cache file.
  ///
  /// Serializes cleanly with any in-flight [load] via [_resetGeneration] so a
  /// stale cold-start read can never resurrect cleared peer records.
  ///
  /// Invoked during `unpair()` so re-pairing against a different Hub server
  /// starts with a clean trust ledger and epoch baseline while the device's
  /// own Keystore-backed Ed25519 identity remains intact.
  Future<void> resetAll() async {
    _resetGeneration++;
    _cache = PeerTrustCache(
      maxPeers: maxPeers,
      maxSubnetsPerPeer: maxSubnetsPerPeer,
      maxAddrsPerSubnet: maxAddrsPerSubnet,
    );
    _hasAuthoritativeSync = false;
    _loaded = true;

    final inflightLoad = _loadInFlight;
    if (inflightLoad != null) {
      try {
        await inflightLoad;
      } catch (_) {
        // Ignore stale load error while resetting.
      }
    }

    final next = _writeQueue.then((_) async {
      final file = await _tryResolveFile();
      if (file != null && file.existsSync()) {
        await file.delete();
      }
    });
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  static String _normalizeSubnetKey(String? raw) {
    final trimmed = raw?.trim() ?? '';
    return trimmed.isEmpty ? kDefaultPeerSubnetKey : trimmed;
  }

  static bool _stringListEquals(List<String>? a, List<String>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
