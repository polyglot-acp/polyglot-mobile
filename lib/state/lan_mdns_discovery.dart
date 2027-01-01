import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_peer_identity_store.dart';

/// Canonical DNS-SD / mDNS service type advertised by Polyglot LAN peers
/// (`PLG-42`).
const String kPolyglotMdnsServiceType = '_polyglot-node._tcp';

/// Default and hard ceiling duration for a single on-demand mDNS/NSD discovery
/// window (`PLG-42`): strictly bounded to `1500 ms` with zero background
/// scanning.
const Duration kMaxMdnsDiscoveryWindow = Duration(milliseconds: 1500);

/// Canonical network key emitted when the device loses all active network
/// connectivity (e.g. Wi-Fi disconnected with no fallback transport).
const String kLanOfflineNetworkKey = 'offline';

const int _kMinShortFingerprintHexChars = 8;

/// Immutable record for a single LAN peer service discovered via mDNS/NSD.
@immutable
final class LanMdnsServiceRecord {
  LanMdnsServiceRecord({
    required this.serviceName,
    required this.host,
    required this.port,
    Map<String, String> txt = const <String, String>{},
  }) : txt = Map<String, String>.unmodifiable(txt);

  factory LanMdnsServiceRecord.fromPlatformMap(Map<Object?, Object?> raw) {
    final rawTxt = raw['txt'];
    final parsedTxt = <String, String>{};
    if (rawTxt is Map) {
      for (final entry in rawTxt.entries) {
        final key = entry.key?.toString().trim() ?? '';
        if (key.isEmpty) continue;
        final value = entry.value?.toString().trim() ?? '';
        parsedTxt[key] = value;
      }
    }
    final rawPort = raw['port'];
    final port = rawPort is num
        ? rawPort.toInt()
        : int.tryParse(rawPort?.toString() ?? '') ?? 0;
    return LanMdnsServiceRecord(
      serviceName: (raw['serviceName'] as String?)?.trim() ?? '',
      host: (raw['host'] as String?)?.trim() ?? '',
      port: port,
      txt: parsedTxt,
    );
  }

  /// Advertised DNS-SD service instance name.
  final String serviceName;

  /// Resolved IPv4 or IPv6 host address.
  final String host;

  /// Resolved TCP/TLS port (`1..65535`).
  final int port;

  /// Decoded mDNS TXT record attributes (e.g. `fp`, `nodeId`).
  final Map<String, String> txt;

  /// Peer public-key short hash carried in TXT record `fp`.
  String get fingerprint => (txt['fp'] ?? txt['FP'] ?? '').trim();

  /// Optional peer `nodeId` hint carried in TXT record.
  String get nodeId => (txt['nodeId'] ?? txt['node_id'] ?? '').trim();

  /// Returns whether this record carries a syntactically valid host and port.
  bool get hasValidEndpoint =>
      host.trim().isNotEmpty && port > 0 && port <= 65535;

  /// Formats `host:port` (bracketing IPv6 literals when needed).
  String get endpoint {
    final cleanHost = host.trim();
    if (cleanHost.contains(':') &&
        !cleanHost.startsWith('[') &&
        !cleanHost.endsWith(']')) {
      return '[$cleanHost]:$port';
    }
    return '$cleanHost:$port';
  }
}

/// Matched peer record returned by [LanMdnsDiscoveryService.discoverPeer].
@immutable
final class LanMdnsDiscoveryMatch {
  const LanMdnsDiscoveryMatch({
    required this.record,
    required this.peer,
    required this.endpoint,
  });

  final LanMdnsServiceRecord record;
  final PeerTrustRecord peer;
  final String endpoint;
}

Uint8List? _decodeStrictLowerHex32(String hex) {
  if (hex.length != 64) return null;
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    final hi = _hexNibble(hex.codeUnitAt(i * 2));
    final lo = _hexNibble(hex.codeUnitAt(i * 2 + 1));
    if (hi < 0 || lo < 0) return null;
    out[i] = (hi << 4) | lo;
  }
  return out;
}

int _hexNibble(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  return -1;
}

String _normalizeShortFingerprint(String raw) {
  var normalized = raw.trim().toLowerCase();
  if (normalized.startsWith('sha256:')) {
    normalized = normalized.substring('sha256:'.length).trim();
  }
  return normalized.replaceAll(':', '');
}

bool _constantTimePrefixMatch(String candidateHex, String fullHex) {
  if (candidateHex.isEmpty || candidateHex.length > fullHex.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < candidateHex.length; i++) {
    diff |= candidateHex.codeUnitAt(i) ^ fullHex.codeUnitAt(i);
  }
  return diff == 0;
}

final RegExp _strictHexPattern = RegExp(r'^[0-9a-f]+$');

/// Computes the canonical lowercase hex short hash (`fp` TXT value) for a
/// validated 64-character lowercase hex Ed25519 public key:
/// `sha256(raw32BytePublicKey).substring(0, hexChars)`.
String computePeerPublicKeyShortHash(
  String peerPublicKeyHex, {
  int hexChars = 16,
}) {
  final clean = peerPublicKeyHex.trim();
  if (!isValidEd25519PublicKeyHex(clean)) {
    throw ArgumentError.value(
      peerPublicKeyHex,
      'peerPublicKeyHex',
      'Expected a valid canonical 64-char lowercase hex Ed25519 public key.',
    );
  }
  final rawBytes = _decodeStrictLowerHex32(clean)!;
  final digestHex = sha256.convert(rawBytes).toString().toLowerCase();
  final clamped = hexChars.clamp(_kMinShortFingerprintHexChars, 64);
  return digestHex.substring(0, clamped);
}

/// Returns `true` iff an mDNS TXT `fp` value matches [peer]'s trusted Ed25519
/// public key (`sha256(rawPubKeyBytes)` prefix, `sha256(utf8(pubKeyHex))`
/// prefix, or direct `pubKeyHex` prefix with at least 8 hex characters).
///
/// Discovery matching is strictly a candidate-address filter and never grants
/// trust on its own; full TLS certificate pinning and mutual Ed25519
/// authentication still run on the dialed socket.
bool matchesPeerShortFingerprint(String advertisedFp, PeerTrustRecord peer) {
  final normFp = _normalizeShortFingerprint(advertisedFp);
  if (normFp.length < _kMinShortFingerprintHexChars ||
      normFp.length > 64 ||
      !_strictHexPattern.hasMatch(normFp)) {
    return false;
  }
  final pubHex = peer.peerPublicKey.trim();
  if (!isValidEd25519PublicKeyHex(pubHex)) {
    return false;
  }
  final rawBytes = _decodeStrictLowerHex32(pubHex);
  if (rawBytes == null) return false;

  final rawKeyHash = sha256.convert(rawBytes).toString().toLowerCase();
  if (_constantTimePrefixMatch(normFp, rawKeyHash)) return true;

  final utf8KeyHash = sha256
      .convert(utf8.encode(pubHex))
      .toString()
      .toLowerCase();
  if (_constantTimePrefixMatch(normFp, utf8KeyHash)) return true;

  return _constantTimePrefixMatch(normFp, pubHex);
}

/// Native platform bridge for Android `ConnectivityManager.NetworkCallback`,
/// reference-counted `WifiManager.MulticastLock`, and on-demand `NsdManager`
/// service discovery (`PLG-42`).
abstract interface class LanNetworkPlatformBridge {
  /// Broadcast stream of OS network key transitions (e.g. `"wifi:..."`,
  /// `"cellular:..."`, or `"offline"`).
  Stream<String> get networkChanges;

  /// Queries the current OS network key, or `null` if unavailable.
  Future<String?> getCurrentNetworkKey();

  /// Acquires the Android `WifiManager.MulticastLock` (reference-counted).
  /// Returns `true` iff a lock reference was acquired and must later be
  /// released via [releaseMulticastLock].
  Future<bool> acquireMulticastLock({String tag = 'polyglot_mdns'});

  /// Releases one reference to the Android `WifiManager.MulticastLock`.
  Future<void> releaseMulticastLock();

  /// Opens a single on-demand discovery stream for [serviceType] bounded by
  /// [timeout]. Callers must call [stopDiscovery] once finished.
  Stream<LanMdnsServiceRecord> discoverServices({
    required String serviceType,
    required Duration timeout,
  });

  /// Stops any active native mDNS/NSD discovery session.
  Future<void> stopDiscovery();

  /// Tears down native listeners and releases any held resources.
  void dispose();
}

/// Android `MethodChannel` + `EventChannel` implementation of
/// [LanNetworkPlatformBridge]. Safe no-op on non-Android hosts and headless
/// unit tests unless [forcePlatformEnabled] is set.
final class MethodChannelLanNetworkBridge implements LanNetworkPlatformBridge {
  MethodChannelLanNetworkBridge({
    MethodChannel? methodChannel,
    EventChannel? networkEventChannel,
    EventChannel? mdnsEventChannel,
    @visibleForTesting this.forcePlatformEnabled = false,
  }) : _methodChannel = methodChannel ?? _defaultMethodChannel,
       _networkEventChannel =
           networkEventChannel ?? _defaultNetworkEventChannel,
       _mdnsEventChannel = mdnsEventChannel ?? _defaultMdnsEventChannel;

  static const String methodChannelName =
      'dev.polyglot.polyglot_mobile/lan_network';
  static const String networkEventChannelName =
      'dev.polyglot.polyglot_mobile/lan_network_events';
  static const String mdnsEventChannelName =
      'dev.polyglot.polyglot_mobile/lan_mdns_events';

  static const MethodChannel _defaultMethodChannel = MethodChannel(
    methodChannelName,
  );
  static const EventChannel _defaultNetworkEventChannel = EventChannel(
    networkEventChannelName,
  );
  static const EventChannel _defaultMdnsEventChannel = EventChannel(
    mdnsEventChannelName,
  );

  final MethodChannel _methodChannel;
  final EventChannel _networkEventChannel;
  final EventChannel _mdnsEventChannel;

  @visibleForTesting
  final bool forcePlatformEnabled;

  StreamController<String>? _networkController;
  StreamSubscription<dynamic>? _nativeNetworkSub;
  StreamController<LanMdnsServiceRecord>? _activeMdnsController;
  StreamSubscription<dynamic>? _activeMdnsSub;
  bool _disposed = false;

  bool get _isAndroidSupported =>
      forcePlatformEnabled || (!kIsWeb && Platform.isAndroid);

  @override
  Stream<String> get networkChanges {
    if (!_isAndroidSupported || _disposed) {
      return const Stream<String>.empty();
    }
    _networkController ??= StreamController<String>.broadcast(
      onListen: _ensureNativeNetworkSubscribed,
      onCancel: _cancelNativeNetworkIfIdle,
    );
    return _networkController!.stream;
  }

  void _ensureNativeNetworkSubscribed() {
    if (_disposed || _nativeNetworkSub != null || !_isAndroidSupported) return;
    try {
      _nativeNetworkSub = _networkEventChannel.receiveBroadcastStream().listen(
        (event) {
          if (_disposed) return;
          final key = event?.toString().trim() ?? '';
          if (key.isEmpty) return;
          final controller = _networkController;
          if (controller != null && !controller.isClosed) {
            controller.add(key);
          }
        },
        onError: (Object _) {
          // Swallow platform stream errors when bindings/plugin are absent.
        },
      );
    } catch (_) {
      // Safe fallback when Flutter bindings are not initialized.
    }
  }

  void _cancelNativeNetworkIfIdle() {
    final controller = _networkController;
    if (controller != null && controller.hasListener) return;
    final sub = _nativeNetworkSub;
    _nativeNetworkSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  @override
  Future<String?> getCurrentNetworkKey() async {
    if (!_isAndroidSupported || _disposed) return null;
    try {
      final raw = await _methodChannel.invokeMethod<String>(
        'getCurrentNetworkKey',
      );
      final trimmed = raw?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> acquireMulticastLock({String tag = 'polyglot_mdns'}) async {
    if (!_isAndroidSupported || _disposed) return false;
    try {
      final ok = await _methodChannel.invokeMethod<bool>(
        'acquireMulticastLock',
        <String, Object>{'tag': tag},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> releaseMulticastLock() async {
    if (!_isAndroidSupported) return;
    try {
      await _methodChannel.invokeMethod<bool>('releaseMulticastLock');
    } catch (_) {
      // Ignore teardown races.
    }
  }

  @override
  Stream<LanMdnsServiceRecord> discoverServices({
    required String serviceType,
    required Duration timeout,
  }) {
    if (!_isAndroidSupported || _disposed) {
      return const Stream<LanMdnsServiceRecord>.empty();
    }
    // Snapshot and clear any prior active stream synchronously BEFORE assigning
    // the new controller so async close can never clobber the fresh scan.
    final prevSub = _activeMdnsSub;
    final prevCtrl = _activeMdnsController;
    _activeMdnsSub = null;
    _activeMdnsController = null;
    unawaited(_closeStreamPair(prevSub, prevCtrl));

    late final StreamController<LanMdnsServiceRecord> controller;
    controller = StreamController<LanMdnsServiceRecord>.broadcast(
      onListen: () {
        if (_disposed || !identical(_activeMdnsController, controller)) {
          return;
        }
        try {
          _activeMdnsSub = _mdnsEventChannel.receiveBroadcastStream().listen(
            (event) {
              if (controller.isClosed ||
                  !identical(_activeMdnsController, controller)) {
                return;
              }
              if (event is Map) {
                final record = LanMdnsServiceRecord.fromPlatformMap(event);
                if (record.hasValidEndpoint) {
                  controller.add(record);
                }
              }
            },
            onError: (Object error, StackTrace st) {
              if (!controller.isClosed &&
                  identical(_activeMdnsController, controller)) {
                controller.addError(error, st);
              }
            },
            onDone: () {
              if (!controller.isClosed &&
                  identical(_activeMdnsController, controller)) {
                unawaited(controller.close());
              }
            },
          );
          unawaited(
            _methodChannel
                .invokeMethod<bool>('startNsdDiscovery', <String, Object>{
                  'serviceType': serviceType,
                  'timeoutMs': timeout.inMilliseconds,
                })
                .then<void>((_) {}, onError: (Object _) {}),
          );
        } catch (_) {
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
        }
      },
      onCancel: () {
        // Guard against stale stream teardown cancelling a newer active scan.
        if (!identical(_activeMdnsController, controller)) return;
        final sub = _activeMdnsSub;
        _activeMdnsSub = null;
        if (sub != null) {
          unawaited(sub.cancel().catchError((Object _) {}));
        }
        unawaited(_stopNativeNsdDiscovery());
      },
    );
    _activeMdnsController = controller;
    return controller.stream;
  }

  Future<void> _closeStreamPair(
    StreamSubscription<dynamic>? sub,
    StreamController<LanMdnsServiceRecord>? ctrl,
  ) async {
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (ctrl != null && !ctrl.isClosed) {
      try {
        await ctrl.close();
      } catch (_) {}
    }
  }

  Future<void> _closeActiveMdnsStream() async {
    final sub = _activeMdnsSub;
    final ctrl = _activeMdnsController;
    _activeMdnsSub = null;
    _activeMdnsController = null;
    await _closeStreamPair(sub, ctrl);
  }

  Future<void> _stopNativeNsdDiscovery() async {
    if (!_isAndroidSupported) return;
    try {
      await _methodChannel.invokeMethod<bool>('stopNsdDiscovery');
    } catch (_) {
      // Ignore teardown races.
    }
  }

  @override
  Future<void> stopDiscovery() async {
    await _closeActiveMdnsStream();
    await _stopNativeNsdDiscovery();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_nativeNetworkSub?.cancel());
    _nativeNetworkSub = null;
    if (_networkController != null && !_networkController!.isClosed) {
      unawaited(_networkController?.close());
    }
    _networkController = null;
    unawaited(_activeMdnsSub?.cancel());
    _activeMdnsSub = null;
    if (_activeMdnsController != null && !_activeMdnsController!.isClosed) {
      unawaited(_activeMdnsController?.close());
    }
    _activeMdnsController = null;
    unawaited(stopDiscovery());
  }
}

/// On-demand, strictly bounded (`<= 1500 ms`) mDNS/NSD discovery fallback for
/// `_polyglot-node._tcp` (`PLG-42`).
///
/// Guarantees:
/// - Zero background or periodic scanning.
/// - Hard `1500 ms` maximum window per invocation.
/// - Immediately stops discovery and releases Android `MulticastLock` inside
///   `try / finally` the instant a matching trusted peer is discovered, on
///   timeout, on stream error, or on [dispose].
final class LanMdnsDiscoveryService {
  LanMdnsDiscoveryService({
    required LanNetworkPlatformBridge platformBridge,
    Duration maxWindow = kMaxMdnsDiscoveryWindow,
    this.serviceType = kPolyglotMdnsServiceType,
  }) : _bridge = platformBridge,
       maxWindow =
           (maxWindow <= Duration.zero || maxWindow > kMaxMdnsDiscoveryWindow)
           ? kMaxMdnsDiscoveryWindow
           : maxWindow;

  final LanNetworkPlatformBridge _bridge;

  /// Hard upper bound for any single discovery window (capped at `1500 ms`).
  final Duration maxWindow;

  /// DNS-SD service type (`_polyglot-node._tcp`).
  final String serviceType;

  final Set<void Function()> _activeCancelers = <void Function()>{};
  Future<void> _discoverySerialGate = Future<void>.value();
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// Runs a single bounded mDNS/NSD discovery window for a trusted peer in
  /// [trustCache].
  ///
  /// Overlapping calls are strictly serialized so one invocation's `finally`
  /// cleanup can never abort a newer native NSD scan or race `MulticastLock`
  /// release. When [targetNodeId] or [expectedPublicKeyHex] is provided, only
  /// peers matching those constraints are eligible. Immediately stops scanning
  /// and releases Android's `MulticastLock` as soon as the first trusted match
  /// is observed or [timeout] (clamped to `<= 1500 ms`) elapses.
  Future<LanMdnsDiscoveryMatch?> discoverPeer({
    required PeerTrustCache trustCache,
    String? targetNodeId,
    String? expectedPublicKeyHex,
    Duration? timeout,
  }) {
    if (_disposed) return Future<LanMdnsDiscoveryMatch?>.value(null);
    final candidates = _selectCandidatePeers(
      trustCache: trustCache,
      targetNodeId: targetNodeId,
      expectedPublicKeyHex: expectedPublicKeyHex,
    );
    if (candidates.isEmpty) return Future<LanMdnsDiscoveryMatch?>.value(null);

    final prevGate = _discoverySerialGate;
    final currentGate = Completer<void>();
    _discoverySerialGate = currentGate.future;

    return _runSerializedDiscovery(
      prevGate: prevGate,
      currentGate: currentGate,
      candidates: candidates,
      timeout: timeout,
    );
  }

  Future<LanMdnsDiscoveryMatch?> _runSerializedDiscovery({
    required Future<void> prevGate,
    required Completer<void> currentGate,
    required List<PeerTrustRecord> candidates,
    required Duration? timeout,
  }) async {
    try {
      await prevGate;
      if (_disposed) return null;
      return await _discoverPeerExclusive(
        candidates: candidates,
        timeout: timeout,
      );
    } finally {
      if (!currentGate.isCompleted) {
        currentGate.complete();
      }
    }
  }

  Future<LanMdnsDiscoveryMatch?> _discoverPeerExclusive({
    required List<PeerTrustRecord> candidates,
    required Duration? timeout,
  }) async {
    if (_disposed) return null;

    final effectiveWindow =
        (timeout == null || timeout <= Duration.zero || timeout > maxWindow)
        ? maxWindow
        : timeout;

    var lockAcquired = false;
    StreamSubscription<LanMdnsServiceRecord>? sub;
    Timer? windowTimer;
    void Function()? canceler;

    try {
      lockAcquired = await _bridge.acquireMulticastLock();
      if (_disposed) return null;

      final completer = Completer<LanMdnsDiscoveryMatch?>();
      void settle(LanMdnsDiscoveryMatch? match) {
        if (!completer.isCompleted) {
          completer.complete(match);
        }
      }

      canceler = () => settle(null);
      _activeCancelers.add(canceler);
      windowTimer = Timer(effectiveWindow, () => settle(null));

      sub = _bridge
          .discoverServices(serviceType: serviceType, timeout: effectiveWindow)
          .listen(
            (record) {
              if (_disposed || completer.isCompleted) return;
              if (!record.hasValidEndpoint) return;
              final matchedPeer = _matchRecord(record, candidates);
              if (matchedPeer != null) {
                settle(
                  LanMdnsDiscoveryMatch(
                    record: record,
                    peer: matchedPeer,
                    endpoint: record.endpoint,
                  ),
                );
              }
            },
            onError: (Object _, StackTrace _) => settle(null),
            onDone: () => settle(null),
          );

      return await completer.future;
    } finally {
      if (canceler != null) {
        _activeCancelers.remove(canceler);
      }
      windowTimer?.cancel();
      if (sub != null) {
        // Detach subscription synchronously; do not block `finally` cleanup on
        // broadcast stream cancel futures (e.g. `Future._nullFuture`).
        unawaited(sub.cancel().catchError((Object _) {}));
      }
      try {
        await _bridge.stopDiscovery();
      } catch (_) {
        // Ignore stop races.
      }
      if (lockAcquired) {
        try {
          await _bridge.releaseMulticastLock();
        } catch (_) {
          // Ignore release races.
        }
      }
    }
  }

  List<PeerTrustRecord> _selectCandidatePeers({
    required PeerTrustCache trustCache,
    String? targetNodeId,
    String? expectedPublicKeyHex,
  }) {
    final cleanNodeId = targetNodeId?.trim() ?? '';
    final cleanPubKey = expectedPublicKeyHex?.trim() ?? '';
    if (cleanPubKey.isNotEmpty && !isValidEd25519PublicKeyHex(cleanPubKey)) {
      return const <PeerTrustRecord>[];
    }

    if (cleanNodeId.isNotEmpty) {
      final byNode = trustCache.byNodeId(cleanNodeId);
      if (byNode == null) return const <PeerTrustRecord>[];
      if (!isValidEd25519PublicKeyHex(byNode.peerPublicKey)) {
        return const <PeerTrustRecord>[];
      }
      if (cleanPubKey.isNotEmpty && byNode.peerPublicKey != cleanPubKey) {
        return const <PeerTrustRecord>[];
      }
      return <PeerTrustRecord>[byNode];
    }

    if (cleanPubKey.isNotEmpty) {
      final byKey = trustCache.byPublicKey(cleanPubKey);
      if (byKey == null) return const <PeerTrustRecord>[];
      return <PeerTrustRecord>[byKey];
    }

    return <PeerTrustRecord>[
      for (final record in trustCache.records)
        if (isValidEd25519PublicKeyHex(record.peerPublicKey)) record,
    ];
  }

  PeerTrustRecord? _matchRecord(
    LanMdnsServiceRecord record,
    List<PeerTrustRecord> candidates,
  ) {
    final advertisedFp = record.fingerprint;
    if (advertisedFp.isEmpty) return null;
    final advertisedNodeId = record.nodeId;
    for (final peer in candidates) {
      if (advertisedNodeId.isNotEmpty && advertisedNodeId != peer.nodeId) {
        continue;
      }
      if (matchesPeerShortFingerprint(advertisedFp, peer)) {
        return peer;
      }
    }
    return null;
  }

  /// Cancels any in-flight discovery window immediately, triggering `finally`
  /// cleanup and `MulticastLock` release.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final cancelers = _activeCancelers.toList(growable: false);
    _activeCancelers.clear();
    for (final cancel in cancelers) {
      cancel();
    }
  }
}
