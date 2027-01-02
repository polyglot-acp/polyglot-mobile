import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_iroh_flutter/polyglot_iroh_flutter.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

import 'pda_diagnostics_log.dart';
import 'pda_peer_identity_store.dart' hide isValidEd25519PublicKeyHex;
import 'pda_peer_trust_store.dart';
import 'pda_settings_store.dart';

final class _ResolvedIrohDialTarget {
  const _ResolvedIrohDialTarget({
    required this.nodeId,
    required this.trustedPublicKey,
    required this.relayUrl,
    required this.candidate,
  });

  final String nodeId;
  final String trustedPublicKey;
  final String relayUrl;
  final PeerRouteCandidate candidate;
}

String _encodeLowerHex(Uint8List bytes) {
  final buf = StringBuffer();
  for (final byte in bytes) {
    buf.write((byte & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Mobile `iroh` P2P route connector and lazy single-endpoint coordinator
/// (`PLG-43` Wave 2.5 `D2b`).
///
/// Architectural & security invariants:
/// 1. **Fail-closed self-hosted relay privacy:** Never binds or dials with
///    `allowDefaultPublicRelays: true`. Requires a validated `https://`
///    `irohRelayUrl` from either [PdaSettings.irohRelayUrl] or the trusted
///    peer's verified [PeerDirectHints.irohRelayUrl].
/// 2. **Strict `PeerTrustCache` authority:** Refuses to dial untrusted or
///    revoked peers and requires `irohEndpointId == trusted.peerPublicKey`
///    across every async boundary.
/// 3. **Lazy per-relay endpoint pooling with seed zeroization:** Lazily binds
///    ONE local [IrohEndpointHandle] per normalized self-hosted `irohRelayUrl`
///    (so same-relay peers share a single endpoint while distinct relays never
///    tear down each other's live connections), using Mobile's hardware-backed
///    Ed25519 identity from [PdaPeerIdentityStore] and wiping temporary seed
///    byte buffers in `try/finally`. Never touches FFI on Web or when disabled.
/// 4. **8.0 s Direct UDP upgrade budget:** Delegates QUIC dialing and Direct
///    path monitoring to [IrohHubTransportConnector], closing relay-only
///    connections on timeout to avoid double-relaying. Cold `Iroh.init()` and
///    `Endpoint.bind()` setup runs outside the Direct upgrade budget so initial
///    native bootstrap never truncates UDP hole-punching.
/// 5. **OS network & lifecycle hygiene:** Propagates Android `NetworkCallback`
///    and app-resume transitions via [notifyNetworkChanged] and cleanly closes
///    / rebinds the endpoint on `unpair()`, `irohRelayUrl` changes, or
///    [dispose].
final class PdaIrohRouteBridge implements HubTransportConnector {
  PdaIrohRouteBridge({
    required this._peerIdentityStore,
    required this._peerTrustStore,
    required this._getConfiguredIrohRelayUrl,
    PdaDiagnosticsLog? diagnosticsLog,
    this._backend,
    IrohTransportBackend Function()? backendFactory,
    this._enabled = true,
    bool? isWebOverride,
    this.alpn = kPolyglotIrohAlpn,
    this.directUpgradeBudget = kDefaultIrohDirectUpgradeBudget,
    this.degradedGracePeriod = kDefaultIrohDegradedGracePeriod,
    this.maxAcceptableRttMs,
    DateTime Function()? clock,
  }) : _diagnosticsLog = diagnosticsLog ?? PdaDiagnosticsLog.instance,
       _backendFactory = backendFactory ?? _defaultNativeBackendFactory,
       _isWeb = isWebOverride ?? kIsWeb,
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  static IrohTransportBackend _defaultNativeBackendFactory() =>
      IrohFlutterTransportBackend();

  final PdaPeerIdentityStore _peerIdentityStore;
  final PdaPeerTrustStore _peerTrustStore;
  final String Function() _getConfiguredIrohRelayUrl;
  final PdaDiagnosticsLog _diagnosticsLog;
  final IrohTransportBackend Function() _backendFactory;
  final bool _enabled;
  final bool _isWeb;
  final DateTime Function() _clock;

  /// QUIC ALPN identifier (defaults to [kPolyglotIrohAlpn]).
  final String alpn;

  /// Direct UDP hole-punching upgrade budget (defaults to `8.0 s`).
  final Duration directUpgradeBudget;

  /// Grace period before a degraded active iroh link closes and fails over.
  final Duration degradedGracePeriod;

  /// Optional RTT ceiling (ms) required to accept a Direct UDP path.
  final int? maxAcceptableRttMs;

  IrohTransportBackend? _backend;
  final Map<String, IrohEndpointHandle> _endpointsByRelay =
      <String, IrohEndpointHandle>{};
  String? _boundLocalEndpointId;
  int _endpointGeneration = 0;
  Future<void>? _endpointOp;
  bool _disposed = false;

  @override
  HubTransportKind get kind => HubTransportKind.irohP2p;

  /// Whether iroh P2P dialing is enabled on this platform (always `false` on
  /// Web or after [dispose]).
  bool get isEnabled => _enabled && !_isWeb && !_disposed;

  /// Whether at least one local [IrohEndpointHandle] is currently bound.
  bool get hasBoundEndpoint => !_disposed && _endpointsByRelay.isNotEmpty;

  /// Unmodifiable set of self-hosted `https://` `iroh-relay` URLs that
  /// currently have a bound endpoint in the pool.
  Set<String> get boundRelayUrls => _disposed
      ? const <String>{}
      : Set<String>.unmodifiable(_endpointsByRelay.keys);

  /// Primary active self-hosted `https://` `iroh-relay` URL, or `null` when
  /// unbound.
  String? get boundRelayUrl =>
      hasBoundEndpoint ? _endpointsByRelay.keys.first : null;

  /// Bound local Ed25519 `EndpointId` (64 lowercase hex), or `null` when
  /// unbound.
  String? get boundLocalEndpointId =>
      hasBoundEndpoint ? _boundLocalEndpointId : null;

  @override
  bool canConnect(PeerRouteCandidate candidate) =>
      _resolveTargetAndRelay(candidate) != null;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async {
    if (_isWeb) {
      throw const IrohTransportException(
        'iroh P2P transport is unsupported on Web.',
        code: 'unsupported_platform',
      );
    }
    if (!isEnabled) {
      throw const IrohTransportException(
        'iroh P2P transport is disabled or disposed.',
        code: 'iroh_disabled',
      );
    }

    final resolved = _resolveTargetAndRelay(candidate);
    if (resolved == null) {
      throw IrohTransportException(
        'Candidate ${candidate.nodeId} is untrusted, has mismatched '
        'irohEndpointId, or lacks a valid https:// irohRelayUrl.',
        code: 'iroh_target_rejected',
      );
    }

    final effectiveBudget =
        (timeout != null && timeout < directUpgradeBudget)
        ? timeout
        : directUpgradeBudget;
    if (effectiveBudget <= Duration.zero) {
      throw IrohDirectUpgradeTimeoutException(
        remoteEndpointId: resolved.trustedPublicKey,
        budget: effectiveBudget,
      );
    }

    // Cold FFI init + native Endpoint.bind() do not consume the Direct UDP
    // hole-punching budget; the full effectiveBudget applies to dial +
    // Direct path upgrade + control bi-stream setup.
    final startGen = _endpointGeneration;
    final bound = await _ensureBoundEndpoint(
      relayUrl: resolved.relayUrl,
      expectedGeneration: startGen,
    );
    final endpoint = bound.endpoint;
    final activeGen = bound.generation;

    if (_disposed || _endpointGeneration != activeGen) {
      throw const IrohTransportException(
        'iroh endpoint was closed or rebound while preparing dial.',
        code: 'endpoint_closed',
      );
    }

    // Re-verify trust after async bind (revocation TOCTOU protection).
    if (!_isPeerStillTrusted(resolved.nodeId, resolved.trustedPublicKey)) {
      throw IrohTransportException(
        'Peer ${resolved.nodeId} was revoked before iroh dial started.',
        code: 'peer_revoked',
      );
    }

    final connector = IrohHubTransportConnector(
      endpoint: endpoint,
      trustCache: _peerTrustStore.cache,
      customRelayUrl: resolved.relayUrl,
      alpn: alpn,
      directUpgradeBudget: effectiveBudget,
      maxAcceptableRttMs: maxAcceptableRttMs,
      degradedGracePeriod: degradedGracePeriod,
      clock: _clock,
    );

    final link = await connector.connect(
      resolved.candidate,
      trigger: trigger,
      timeout: effectiveBudget,
    );

    if (_disposed ||
        _endpointGeneration != activeGen ||
        !_isPeerStillTrusted(resolved.nodeId, resolved.trustedPublicKey)) {
      await _safeCloseLink(link, reason: 'iroh_endpoint_invalidated');
      throw const IrohTransportException(
        'iroh endpoint or peer trust invalidated during connect.',
        code: 'endpoint_closed',
      );
    }

    return link;
  }

  /// Pre-warms and binds the local `iroh` endpoint asynchronously against the
  /// active self-hosted `https://` `iroh-relay` URL once Hub + trust store +
  /// relay configuration are ready, so initial `net_report` / QAD discovery
  /// completes before the user triggers a probe (`PLG-43`).
  ///
  /// Fail-closed no-op when disabled, on Web, when no trusted peers exist, or
  /// when no valid `https://` relay URL is configured.
  Future<void> prewarmEndpoint({String? relayUrl}) async {
    if (!isEnabled) return;
    final targetRelay = _resolvePrewarmRelayUrl(preferredRelayUrl: relayUrl);
    if (targetRelay == null) return;
    try {
      await _ensureBoundEndpoint(
        relayUrl: targetRelay,
        expectedGeneration: _endpointGeneration,
      );
    } catch (err) {
      _diagnosticsLog.debug(
        'route',
        'Skipped iroh P2P pre-warm bind ($targetRelay): $err',
      );
    }
  }

  String? _resolvePrewarmRelayUrl({String? preferredRelayUrl}) {
    final fromConfigured = _resolveValidRelayUrl(
      candidateRelayUrl: preferredRelayUrl,
    );
    if (fromConfigured != null) return fromConfigured;
    for (final record in _peerTrustStore.records) {
      final candidate = PdaSettings.tryNormalizeIrohRelayUrl(
        record.irohRelayUrl,
      );
      if (candidate != null && candidate.isNotEmpty) {
        return candidate;
      }
    }
    return null;
  }

  /// Notifies all active bound `iroh 1.7` endpoints of an OS network
  /// transition (Wi-Fi ↔ 5G switch, IP change, or app resume) so UDP path
  /// probing refreshes immediately. Safe no-op when unbound or on Web.
  Future<void> notifyNetworkChanged() async {
    if (!isEnabled) return;
    final endpoints = _endpointsByRelay.values.toList(growable: false);
    if (endpoints.isEmpty) return;
    await Future.wait<void>(<Future<void>>[
      for (final ep in endpoints)
        ep.notifyNetworkChanged().then<void>(
          (_) {
            _diagnosticsLog.debug(
              'route',
              'Notified iroh endpoint of OS network change',
            );
          },
          onError: (Object err) {
            _diagnosticsLog.warn(
              'route',
              'Failed notifying iroh endpoint of network change: $err',
            );
          },
        ),
    ]);
  }

  /// Immediately invalidates in-flight dials and closes all currently bound
  /// [IrohEndpointHandle]s (used on `unpair()`, `disconnect()`, and
  /// `irohRelayUrl` changes).
  Future<void> closeEndpoint({String reason = 'closed'}) {
    _endpointGeneration++;
    return _enqueueEndpointOp(() => _closeAllEndpointsInternal(reason: reason));
  }

  /// Permanently disposes this bridge and closes all bound native endpoints.
  Future<void> dispose() {
    if (_disposed) return _endpointOp ?? Future<void>.value();
    _disposed = true;
    _endpointGeneration++;
    return _enqueueEndpointOp(
      () => _closeAllEndpointsInternal(reason: 'disposed'),
    );
  }

  bool _isPeerStillTrusted(String nodeId, String expectedPubKey) {
    final record = _peerTrustStore.byNodeId(nodeId);
    return record != null &&
        record.peerPublicKey == expectedPubKey &&
        _peerTrustStore.isPublicKeyTrusted(expectedPubKey);
  }

  _ResolvedIrohDialTarget? _resolveTargetAndRelay(
    PeerRouteCandidate candidate,
  ) {
    if (!isEnabled) return null;

    final nodeId = candidate.nodeId.trim();
    if (nodeId.isEmpty) return null;

    final trusted = _peerTrustStore.byNodeId(nodeId);
    if (trusted == null) return null;

    final trustedPubKey = trusted.peerPublicKey.trim();
    if (!isValidEd25519PublicKeyHex(trustedPubKey) ||
        !_peerTrustStore.isPublicKeyTrusted(trustedPubKey)) {
      return null;
    }

    final candidatePubKey = candidate.peerPublicKey?.trim() ?? '';
    if (candidatePubKey.isNotEmpty && candidatePubKey != trustedPubKey) {
      return null;
    }

    final candidateEpId = candidate.irohEndpointId?.trim() ?? '';
    final trustedEpId = trusted.irohEndpointId?.trim() ?? '';
    final effectiveEpId = candidateEpId.isNotEmpty
        ? candidateEpId
        : trustedEpId;
    if (effectiveEpId.isEmpty || effectiveEpId != trustedPubKey) {
      return null;
    }

    final relayUrl = _resolveValidRelayUrl(
      candidateRelayUrl: candidate.irohRelayUrl,
      trustedRelayUrl: trusted.irohRelayUrl,
    );
    if (relayUrl == null) return null;

    final pinnedCandidate = PeerRouteCandidate(
      nodeId: nodeId,
      deviceId: trusted.deviceId.isNotEmpty
          ? trusted.deviceId
          : candidate.deviceId,
      peerPublicKey: trustedPubKey,
      directHints: PeerDirectHints(
        lanAddrs: candidate.lanAddrs,
        irohEndpointId: trustedPubKey,
        irohRelayUrl: relayUrl,
        certFingerprint: trusted.certFingerprint ?? candidate.certFingerprint,
      ),
      networkId: candidate.networkId,
    );

    return _ResolvedIrohDialTarget(
      nodeId: nodeId,
      trustedPublicKey: trustedPubKey,
      relayUrl: relayUrl,
      candidate: pinnedCandidate,
    );
  }

  String? _resolveValidRelayUrl({
    String? candidateRelayUrl,
    String? trustedRelayUrl,
  }) {
    final rawConfigured = _getConfiguredIrohRelayUrl().trim();
    if (rawConfigured.isNotEmpty) {
      final configured = PdaSettings.tryNormalizeIrohRelayUrl(rawConfigured);
      return (configured != null && configured.isNotEmpty) ? configured : null;
    }
    final fromCandidate = PdaSettings.tryNormalizeIrohRelayUrl(
      candidateRelayUrl,
    );
    if (fromCandidate != null && fromCandidate.isNotEmpty) {
      return fromCandidate;
    }
    final fromTrusted = PdaSettings.tryNormalizeIrohRelayUrl(trustedRelayUrl);
    if (fromTrusted != null && fromTrusted.isNotEmpty) {
      return fromTrusted;
    }
    return null;
  }

  Future<({IrohEndpointHandle endpoint, int generation})> _ensureBoundEndpoint({
    required String relayUrl,
    required int expectedGeneration,
  }) {
    final completer = Completer<({IrohEndpointHandle endpoint, int generation})>();
    unawaited(
      _enqueueEndpointOp(() async {
        try {
          final bound = await _ensureBoundEndpointLocked(
            relayUrl: relayUrl,
            expectedGeneration: expectedGeneration,
          );
          if (!completer.isCompleted) {
            completer.complete(bound);
          }
        } catch (err, st) {
          if (!completer.isCompleted) {
            completer.completeError(err, st);
          }
        }
      }),
    );
    return completer.future;
  }

  Future<({IrohEndpointHandle endpoint, int generation})>
  _ensureBoundEndpointLocked({
    required String relayUrl,
    required int expectedGeneration,
  }) async {
    if (_disposed || _endpointGeneration != expectedGeneration) {
      throw const IrohTransportException(
        'iroh endpoint bind aborted because bridge was closed or rebound.',
        code: 'endpoint_closed',
      );
    }

    final normalizedRelay = PdaSettings.tryNormalizeIrohRelayUrl(relayUrl);
    if (normalizedRelay == null || normalizedRelay.isEmpty) {
      throw const IrohTransportException(
        'Refusing to bind iroh endpoint without a valid https:// customRelayUrl.',
        code: 'iroh_relay_unconfigured',
      );
    }

    final identity = await _peerIdentityStore.loadOrCreate();
    if (_disposed || _endpointGeneration != expectedGeneration) {
      throw const IrohTransportException(
        'iroh endpoint bind aborted after loading identity.',
        code: 'endpoint_closed',
      );
    }

    var activeGen = expectedGeneration;
    if (_endpointsByRelay.isNotEmpty &&
        _boundLocalEndpointId != identity.publicKeyHex) {
      // Local Ed25519 identity changed: bump generation to fence prior in-flight
      // dials and tear down all pooled endpoints bound to the previous seed.
      _endpointGeneration++;
      activeGen = _endpointGeneration;
      await _closeAllEndpointsInternal(reason: 'identity_rotated');
      if (_disposed || _endpointGeneration != activeGen) {
        throw const IrohTransportException(
          'iroh endpoint rebind aborted after identity rotation.',
          code: 'endpoint_closed',
        );
      }
    }

    final existing = _endpointsByRelay[normalizedRelay];
    if (existing != null && _boundLocalEndpointId == identity.publicKeyHex) {
      return (endpoint: existing, generation: activeGen);
    }

    final seedBytes = await _peerIdentityStore.extractTransportSeedBytes();
    final String seedHex;
    try {
      seedHex = _encodeLowerHex(seedBytes);
    } finally {
      seedBytes.fillRange(0, seedBytes.length, 0);
    }

    final config = IrohEndpointConfig(
      secretKeySeedHex: seedHex,
      endpointId: identity.publicKeyHex,
      customRelayUrl: normalizedRelay,
      allowDefaultPublicRelays: false,
      enableLocalMdns: false,
      alpn: alpn,
    );
    config.validate(requireRelayWhenPublicDisabled: true);

    final backend = _backend ??= _backendFactory();
    final bound = await backend.bind(config);

    if (_disposed || _endpointGeneration != activeGen) {
      await _safeCloseEndpoint(bound);
      throw const IrohTransportException(
        'iroh endpoint invalidated during native bind.',
        code: 'endpoint_closed',
      );
    }

    if (bound.localEndpointId != identity.publicKeyHex) {
      await _safeCloseEndpoint(bound);
      throw const IrohTransportException(
        'Bound iroh localEndpointId did not match device Ed25519 identity.',
        code: 'local_endpoint_id_mismatch',
      );
    }

    _endpointsByRelay[normalizedRelay] = bound;
    _boundLocalEndpointId = identity.publicKeyHex;
    _diagnosticsLog.info(
      'route',
      'Bound iroh P2P endpoint (${identity.publicKeyHex.substring(0, 8)}...) '
          'with self-hosted relay $normalizedRelay',
    );
    return (endpoint: bound, generation: activeGen);
  }

  Future<void> _closeAllEndpointsInternal({required String reason}) async {
    if (_endpointsByRelay.isEmpty) {
      _boundLocalEndpointId = null;
      return;
    }
    final endpoints = _endpointsByRelay.values.toList(growable: false);
    _endpointsByRelay.clear();
    _boundLocalEndpointId = null;
    await Future.wait<void>(<Future<void>>[
      for (final ep in endpoints) _safeCloseEndpoint(ep),
    ]);
    _diagnosticsLog.debug(
      'route',
      'Closed ${endpoints.length} iroh P2P endpoint(s) (reason=$reason)',
    );
  }

  Future<void> _enqueueEndpointOp(Future<void> Function() action) {
    final prior = _endpointOp;
    final Future<void> next = prior == null
        ? Future<void>.sync(action)
        : prior.then<void>(
            (_) => action(),
            onError: (Object _, StackTrace _) => action(),
          );
    final tracked = next.catchError((Object _, StackTrace _) {});
    _endpointOp = tracked;
    unawaited(
      tracked.whenComplete(() {
        if (identical(_endpointOp, tracked)) {
          _endpointOp = null;
        }
      }),
    );
    return next;
  }

  static Future<void> _safeCloseEndpoint(IrohEndpointHandle ep) async {
    try {
      await ep.close();
    } catch (_) {
      // Ignore endpoint close races.
    }
  }

  static Future<void> _safeCloseLink(
    HubBoundLink link, {
    required String reason,
  }) async {
    try {
      await link.close(null, reason);
    } catch (_) {
      // Ignore link close races.
    }
  }
}
