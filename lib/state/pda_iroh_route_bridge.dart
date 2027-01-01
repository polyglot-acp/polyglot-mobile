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
/// 3. **Lazy single-endpoint binding with seed zeroization:** Binds ONE local
///    [IrohEndpointHandle] on first valid dial using Mobile's hardware-backed
///    Ed25519 identity from [PdaPeerIdentityStore], wiping temporary seed byte
///    buffers in `try/finally`. Never touches FFI on Web or when disabled.
/// 4. **3.0 s Direct UDP upgrade budget:** Delegates QUIC dialing and Direct
///    path monitoring to [IrohHubTransportConnector], closing relay-only
///    connections on timeout to avoid double-relaying.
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

  /// Direct UDP hole-punching upgrade budget (defaults to `3.0 s`).
  final Duration directUpgradeBudget;

  /// Grace period before a degraded active iroh link closes and fails over.
  final Duration degradedGracePeriod;

  /// Optional RTT ceiling (ms) required to accept a Direct UDP path.
  final int? maxAcceptableRttMs;

  IrohTransportBackend? _backend;
  IrohEndpointHandle? _endpoint;
  String? _boundRelayUrl;
  String? _boundLocalEndpointId;
  int _endpointGeneration = 0;
  Future<void>? _endpointOp;
  bool _disposed = false;

  @override
  HubTransportKind get kind => HubTransportKind.irohP2p;

  /// Whether iroh P2P dialing is enabled on this platform (always `false` on
  /// Web or after [dispose]).
  bool get isEnabled => _enabled && !_isWeb && !_disposed;

  /// Whether a local [IrohEndpointHandle] is currently bound.
  bool get hasBoundEndpoint => !_disposed && _endpoint != null;

  /// Active self-hosted `https://` `iroh-relay` URL of the currently bound
  /// endpoint, or `null` when unbound.
  String? get boundRelayUrl => hasBoundEndpoint ? _boundRelayUrl : null;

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

    final startTime = _clock();
    final startGen = _endpointGeneration;
    final endpoint = await _ensureBoundEndpoint(
      relayUrl: resolved.relayUrl,
      expectedGeneration: startGen,
    );

    if (_disposed || _endpointGeneration != startGen) {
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

    final elapsed = _clock().difference(startTime);
    final remainingBudget = elapsed >= effectiveBudget
        ? Duration.zero
        : effectiveBudget - elapsed;
    if (remainingBudget <= Duration.zero) {
      throw IrohDirectUpgradeTimeoutException(
        remoteEndpointId: resolved.trustedPublicKey,
        budget: effectiveBudget,
      );
    }

    final connector = IrohHubTransportConnector(
      endpoint: endpoint,
      trustCache: _peerTrustStore.cache,
      customRelayUrl: resolved.relayUrl,
      alpn: alpn,
      directUpgradeBudget: remainingBudget,
      maxAcceptableRttMs: maxAcceptableRttMs,
      degradedGracePeriod: degradedGracePeriod,
      clock: _clock,
    );

    final link = await connector.connect(
      resolved.candidate,
      trigger: trigger,
      timeout: remainingBudget,
    );

    if (_disposed ||
        _endpointGeneration != startGen ||
        !_isPeerStillTrusted(resolved.nodeId, resolved.trustedPublicKey)) {
      await _safeCloseLink(link, reason: 'iroh_endpoint_invalidated');
      throw const IrohTransportException(
        'iroh endpoint or peer trust invalidated during connect.',
        code: 'endpoint_closed',
      );
    }

    return link;
  }

  /// Notifies the bound `iroh 1.7` endpoint of an OS network transition
  /// (Wi-Fi ↔ 5G switch, IP change, or app resume) so UDP path probing
  /// refreshes immediately. Safe no-op when unbound or on Web.
  Future<void> notifyNetworkChanged() async {
    if (!isEnabled) return;
    final ep = _endpoint;
    if (ep == null) return;
    try {
      await ep.notifyNetworkChanged();
      _diagnosticsLog.debug(
        'route',
        'Notified iroh endpoint of OS network change',
      );
    } catch (err) {
      _diagnosticsLog.warn(
        'route',
        'Failed notifying iroh endpoint of network change: $err',
      );
    }
  }

  /// Immediately invalidates in-flight dials and closes the currently bound
  /// [IrohEndpointHandle] (used on `unpair()`, `disconnect()`, and
  /// `irohRelayUrl` changes).
  Future<void> closeEndpoint({String reason = 'closed'}) {
    _endpointGeneration++;
    return _enqueueEndpointOp(() => _closeEndpointInternal(reason: reason));
  }

  /// Permanently disposes this bridge and closes any bound native endpoint.
  Future<void> dispose() {
    if (_disposed) return _endpointOp ?? Future<void>.value();
    _disposed = true;
    _endpointGeneration++;
    return _enqueueEndpointOp(() => _closeEndpointInternal(reason: 'disposed'));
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
    final configured = PdaSettings.tryNormalizeIrohRelayUrl(
      _getConfiguredIrohRelayUrl(),
    );
    if (configured != null && configured.isNotEmpty) {
      return configured;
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

  Future<IrohEndpointHandle> _ensureBoundEndpoint({
    required String relayUrl,
    required int expectedGeneration,
  }) {
    final completer = Completer<IrohEndpointHandle>();
    unawaited(
      _enqueueEndpointOp(() async {
        try {
          final endpoint = await _ensureBoundEndpointLocked(
            relayUrl: relayUrl,
            expectedGeneration: expectedGeneration,
          );
          if (!completer.isCompleted) {
            completer.complete(endpoint);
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

  Future<IrohEndpointHandle> _ensureBoundEndpointLocked({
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

    final existing = _endpoint;
    if (existing != null &&
        _boundRelayUrl == normalizedRelay &&
        _boundLocalEndpointId == identity.publicKeyHex) {
      return existing;
    }

    if (existing != null) {
      await _closeEndpointInternal(reason: 'rebind');
      if (_disposed || _endpointGeneration != expectedGeneration) {
        throw const IrohTransportException(
          'iroh endpoint rebind aborted.',
          code: 'endpoint_closed',
        );
      }
    }

    final seedBytes = await identity.extractTransportSeedBytes();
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

    if (_disposed || _endpointGeneration != expectedGeneration) {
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

    _endpoint = bound;
    _boundRelayUrl = normalizedRelay;
    _boundLocalEndpointId = identity.publicKeyHex;
    _diagnosticsLog.info(
      'route',
      'Bound iroh P2P endpoint (${identity.publicKeyHex.substring(0, 8)}...) '
          'with self-hosted relay $normalizedRelay',
    );
    return bound;
  }

  Future<void> _closeEndpointInternal({required String reason}) async {
    final prev = _endpoint;
    _endpoint = null;
    _boundRelayUrl = null;
    _boundLocalEndpointId = null;
    if (prev == null) return;
    await _safeCloseEndpoint(prev);
    _diagnosticsLog.debug('route', 'Closed iroh P2P endpoint (reason=$reason)');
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
