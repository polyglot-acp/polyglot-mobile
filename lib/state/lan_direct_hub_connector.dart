import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_peer_identity_store.dart';
import 'pda_peer_trust_store.dart';

/// Canonical WebSocket path exposed by Desktop Direct LAN TLS servers (`PLG-42`).
const String kLanDirectWsPath = '/v1/direct/ws';

/// Default mutual Ed25519 handshake timeout after TLS + WebSocket upgrade
/// (`PLG-42`).
const Duration kDefaultLanHandshakeTimeout = Duration(milliseconds: 500);

/// Active-link LAN keepalive ping interval (`5 s`, 5x faster than public Relay
/// `25 s`).
const Duration kDefaultLanPingInterval = Duration(seconds: 5);

/// Active-link LAN keepalive pong timeout (`2.5 s`, ~5x faster than public
/// Relay `12 s`).
const Duration kDefaultLanPongTimeout = Duration(milliseconds: 2500);

/// Maximum number of unique LAN addresses raced in parallel during a single
/// unicast probe attempt (matches [PeerTrustCache.defaultMaxAddrsPerSubnet]).
const int kMaxParallelLanDialTargets = PeerTrustCache.defaultMaxAddrsPerSubnet;

const int _kCertFingerprintHexLength = 64;
const int _kMaxPreListenBufferedFrames = 64;
const int _kLanAuthCloseCode = 4401;
const int _kMaxErrorResponseBodyBytes = 64 * 1024;

final RegExp _strictSha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

/// Parsed LAN direct endpoint carrying canonical `wss://.../v1/direct/ws` and
/// same-port `https://...` base URIs.
@immutable
final class LanDirectEndpoint {
  const LanDirectEndpoint({
    required this.host,
    required this.port,
    required this.canonicalAddr,
    required this.wsUri,
    required this.httpBaseUri,
  });

  final String host;
  final int port;
  final String canonicalAddr;
  final Uri wsUri;
  final Uri httpBaseUri;
}

/// Returns `true` iff [raw] normalizes to a strictly 64-character lowercase
/// hexadecimal SHA-256 certificate fingerprint.
bool isValidCertFingerprintHex(String? raw) {
  if (raw == null) return false;
  final norm = DirectAuthTranscript.normalizeCertFingerprint(raw);
  return norm.length == _kCertFingerprintHexLength &&
      _strictSha256HexPattern.hasMatch(norm);
}

/// Computes the canonical 64-character lowercase hex SHA-256 fingerprint of an
/// [X509Certificate]'s DER encoding.
String computeX509CertFingerprintHex(X509Certificate cert) {
  final der = cert.der;
  if (der.isEmpty) return '';
  return sha256.convert(der).toString().toLowerCase();
}

/// Constant-time comparison of two SHA-256 certificate fingerprints.
///
/// Rejects empty, malformed, or non-64-hex-char fingerprints immediately.
bool constantTimeCertFingerprintEquals(String? a, String? b) {
  if (a == null || b == null) return false;
  final normA = DirectAuthTranscript.normalizeCertFingerprint(a);
  final normB = DirectAuthTranscript.normalizeCertFingerprint(b);
  if (!_strictSha256HexPattern.hasMatch(normA) ||
      !_strictSha256HexPattern.hasMatch(normB)) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < _kCertFingerprintHexLength; i++) {
    diff |= normA.codeUnitAt(i) ^ normB.codeUnitAt(i);
  }
  return diff == 0;
}

bool _constantTimeAsciiEquals(String a, String b) {
  if (a.length != b.length || a.isEmpty) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

String _generateRandomNonceHex({int bytes = 32}) {
  final rng = Random.secure();
  final buf = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Parses a LAN endpoint advertised as `host:port`, `[ipv6]:port`,
/// `https://host:port`, or `wss://host:port/v1/direct/ws`.
LanDirectEndpoint? parseLanDirectEndpoint(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final Uri? parsed;
  if (trimmed.contains('://')) {
    parsed = Uri.tryParse(trimmed);
  } else {
    parsed = Uri.tryParse('https://$trimmed');
  }
  if (parsed == null) return null;

  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'wss') {
    return null;
  }
  final host = parsed.host.trim();
  if (host.isEmpty || !parsed.hasPort) return null;
  final port = parsed.port;
  if (port <= 0 || port > 65535) return null;

  final canonicalAddr = host.contains(':') ? '[$host]:$port' : '$host:$port';
  final httpBaseUri = Uri(scheme: 'https', host: host, port: port);
  final wsUri = Uri(
    scheme: 'wss',
    host: host,
    port: port,
    path: kLanDirectWsPath,
  );
  return LanDirectEndpoint(
    host: host,
    port: port,
    canonicalAddr: canonicalAddr,
    wsUri: wsUri,
    httpBaseUri: httpBaseUri,
  );
}

/// Creates a `dart:io` [HttpClient] locked to TLS certificate pinning against
/// [expectedCertFingerprint] (`sha256(cert.der)` constant-time match).
///
/// Security invariants (`PLG-42`):
/// - Uses `SecurityContext(withTrustedRoots: false)` so no system or rogue CA
///   certificate can ever bypass `badCertificateCallback`.
/// - Forces `DIRECT` proxy mode so system HTTP/SOCKS proxies never hijack LAN
///   connections.
/// - `badCertificateCallback` NEVER returns `true` unconditionally; it returns
///   `true` strictly when `sha256(cert.der)` matches [expectedCertFingerprint]
///   in constant time.
HttpClient createPinnedLanHttpClient({
  required String expectedCertFingerprint,
  required Duration connectionTimeout,
  void Function(String observedFingerprint)? onCertVerified,
}) {
  final expectedNorm = DirectAuthTranscript.normalizeCertFingerprint(
    expectedCertFingerprint,
  );
  if (!_strictSha256HexPattern.hasMatch(expectedNorm)) {
    throw const HubRelayException(
      'Missing or invalid SHA-256 TLS certificate fingerprint for LAN pinning.',
      code: 'invalid_cert_fingerprint',
    );
  }
  final securityContext = SecurityContext(withTrustedRoots: false);
  final client = HttpClient(context: securityContext)
    ..connectionTimeout = connectionTimeout
    ..findProxy = (_) => 'DIRECT';
  client.badCertificateCallback =
      (X509Certificate cert, String host, int port) {
        final observed = computeX509CertFingerprintHex(cert);
        final matched = constantTimeCertFingerprintEquals(
          observed,
          expectedNorm,
        );
        if (matched) {
          onCertVerified?.call(observed);
        }
        return matched;
      };
  return client;
}

Map<String, Object?> _asJsonMap(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is Map) {
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }
  return const <String, Object?>{};
}

String _asString(Object? raw, {String fallback = ''}) =>
    raw is String ? raw : fallback;

/// Active direct LAN WebSocket [HubFrameChannel] bound to a single trusted
/// peer (`PLG-42`).
///
/// Features:
/// - Lightweight LAN keepalive (`5 s` ping / `2.5 s` timeout via `dart:io`
///   RFC 6455 Ping/Pong timer).
/// - Pre-listener bounded frame buffering so immediate post-`direct.ready`
///   envelopes (such as Desktop's initial `node.inventory` push) are never
///   dropped before callers subscribe to [incoming].
/// - Immediate disconnected [HubLinkHealth] emission on socket closure/error
///   so [PeerRouteCoordinator] fails back to Relay WS without stalling.
final class LanDirectFrameChannel implements HubFrameChannel {
  LanDirectFrameChannel._({
    required this.channelId,
    required this.pinnedNodeId,
    required this._socket,
    required this._httpClient,
    required List<HubEnvelope> initialBufferedFrames,
    required this.pingInterval,
    required this.pongTimeout,
    required this._networkId,
    required this._clock,
  }) : _pendingBeforeFirstListener = List<HubEnvelope>.of(
         initialBufferedFrames,
       ) {
    _currentHealth = HubLinkHealth(
      kind: HubTransportKind.lanDirect,
      connected: _socket.readyState == WebSocket.open,
      lastActivityAt: _clock(),
      networkId: _networkId,
    );
    // Dart's `dart:io` `_WebSocketImpl.pingInterval` uses the same duration for
    // both ping cadence and pong deadline; clamping to `min(pingInterval,
    // pongTimeout)` guarantees silent LAN drops close within `pongTimeout`
    // (default 2.5 s) using 2-byte RFC 6455 ping/pong control frames.
    final nativePing = pongTimeout < pingInterval ? pongTimeout : pingInterval;
    if (nativePing > Duration.zero) {
      _socket.pingInterval = nativePing;
    }
    _incomingController = StreamController<HubEnvelope>.broadcast(
      onListen: _flushInitialBufferedFrames,
    );
  }

  static int _nextChannelSeq = 0;

  final WebSocket _socket;
  final HttpClient _httpClient;
  final String? _networkId;
  final DateTime Function() _clock;
  final List<HubEnvelope> _pendingBeforeFirstListener;
  late final StreamController<HubEnvelope> _incomingController;
  final StreamController<HubLinkHealth> _healthController =
      StreamController<HubLinkHealth>.broadcast();
  final Completer<void> _closeCompleter = Completer<void>();

  StreamSubscription<dynamic>? _socketSub;
  late HubLinkHealth _currentHealth;
  bool _hasDeliveredFirstListenFlush = false;
  bool _flushScheduled = false;
  bool _closed = false;

  /// Configured active-link ping cadence (default `5 s`).
  final Duration pingInterval;

  /// Configured active-link pong timeout ceiling (default `2.5 s`).
  final Duration pongTimeout;

  /// Latest observed health snapshot for this direct LAN link.
  HubLinkHealth get currentHealth => _currentHealth;

  @override
  final String channelId;

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  @override
  final String pinnedNodeId;

  @override
  bool get isOpen => !_closed && _socket.readyState == WebSocket.open;

  @override
  Stream<HubEnvelope> get incoming => _incomingController.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _healthController.stream;

  void _attachSocketSubscription(StreamSubscription<dynamic> subscription) {
    _socketSub = subscription;
  }

  void _handleIncomingRawFrame(dynamic raw) {
    if (_closed || raw is! String) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final env = HubEnvelope.fromJson(_asJsonMap(decoded));
      _emitHealth(
        _currentHealth.copyWith(
          connected: isOpen,
          lastActivityAt: _clock(),
        ),
      );
      if (!_hasDeliveredFirstListenFlush ||
          _pendingBeforeFirstListener.isNotEmpty) {
        if (_pendingBeforeFirstListener.length >=
            _kMaxPreListenBufferedFrames) {
          _pendingBeforeFirstListener.removeAt(0);
        }
        _pendingBeforeFirstListener.add(env);
        return;
      }
      if (!_incomingController.isClosed) {
        _incomingController.add(env);
      }
    } catch (err, st) {
      if (!_incomingController.isClosed) {
        _incomingController.addError(err, st);
      }
    }
  }

  void _handleSocketError(Object error, StackTrace stackTrace) {
    if (!_incomingController.isClosed) {
      _incomingController.addError(error, stackTrace);
    }
    unawaited(_handleClosed(reason: error.toString()));
  }

  void _handleSocketDone() {
    unawaited(_handleClosed());
  }

  void _flushInitialBufferedFrames() {
    if (_hasDeliveredFirstListenFlush || _flushScheduled) return;
    if (_pendingBeforeFirstListener.isEmpty || _incomingController.isClosed) {
      _hasDeliveredFirstListenFlush = true;
      _pendingBeforeFirstListener.clear();
      return;
    }
    _flushScheduled = true;
    scheduleMicrotask(() {
      _flushScheduled = false;
      while (_pendingBeforeFirstListener.isNotEmpty &&
          !_incomingController.isClosed &&
          !_closed) {
        final env = _pendingBeforeFirstListener.removeAt(0);
        _incomingController.add(env);
      }
      _hasDeliveredFirstListenFlush = true;
    });
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!isOpen) {
      throw const HubRelayException('LAN direct WebSocket channel is closed.');
    }
    final byteLength = utf8.encode(encodedJson).length;
    if (maxFrameBytes > 0 && byteLength > maxFrameBytes) {
      throw HubRelayException(
        'Outbound LAN frame ($byteLength bytes) exceeds maximum limit '
        '($maxFrameBytes bytes).',
        code: 'payload_too_large',
      );
    }
    _socket.add(encodedJson);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    try {
      await _socket.close(code ?? WebSocketStatus.normalClosure, reason);
    } catch (_) {
      // Ignore close races on already-closed sockets.
    }
    await _handleClosed(reason: reason);
  }

  void _emitHealth(HubLinkHealth health) {
    _currentHealth = health;
    if (!_healthController.isClosed) {
      _healthController.add(health);
    }
  }

  Future<void> _handleClosed({String? reason}) async {
    if (_closed) {
      await _closeCompleter.future;
      return;
    }
    _closed = true;
    _pendingBeforeFirstListener.clear();
    final sub = _socketSub;
    _socketSub = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    try {
      _httpClient.close(force: true);
    } catch (_) {}

    final effectiveReason =
        reason ??
        _socket.closeReason ??
        (_socket.closeCode != null
            ? 'LAN WebSocket closed (${_socket.closeCode})'
            : 'LAN WebSocket closed');
    _emitHealth(
      _currentHealth.copyWith(
        connected: false,
        failureReason: effectiveReason,
        lastActivityAt: _clock(),
      ),
    );
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
    if (!_healthController.isClosed) {
      await _healthController.close();
    }
    if (!_closeCompleter.isCompleted) {
      _closeCompleter.complete();
    }
  }
}

/// Same-port HTTPS binary transfer channel pinned to the peer's TLS certificate
/// fingerprint and authenticated via the per-connection `httpFileToken` minted
/// in `direct.ready` (`PLG-42`).
final class LanDirectBinaryTransferChannel implements HubBinaryTransferChannel {
  const LanDirectBinaryTransferChannel({
    required this.baseUri,
    required this.expectedCertFingerprint,
    required this.httpFileToken,
    this.requestTimeout = const Duration(seconds: 15),
  });

  /// Same-port `https://<host>:<port>` base URI of the peer's LAN listener.
  final Uri baseUri;

  /// Pinned 64-char lowercase hex SHA-256 leaf TLS certificate fingerprint.
  final String expectedCertFingerprint;

  /// Short-lived per-connection bearer token delivered in `direct.ready`.
  final String httpFileToken;

  /// Default timeout for LAN binary requests.
  final Duration requestTimeout;

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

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
    final cleanToken = httpFileToken.trim();
    if (cleanToken.isEmpty) {
      throw const HubRelayException(
        'Missing httpFileToken for LAN direct chunk upload.',
        statusCode: HttpStatus.unauthorized,
        code: 'missing_http_file_token',
      );
    }

    final query = <String, String>{
      'offset': '$offset',
      if (isLast) 'isLast': 'true',
    };
    final uri = baseUri.replace(
      pathSegments: <String>[
        ...baseUri.pathSegments.where((s) => s.isNotEmpty),
        'v1',
        'nodes',
        nodeId,
        'transfers',
        transferId,
        'chunks',
      ],
      queryParameters: query,
    );

    var certVerified = false;
    final client = createPinnedLanHttpClient(
      expectedCertFingerprint: expectedCertFingerprint,
      connectionTimeout: requestTimeout,
      onCertVerified: (_) => certVerified = true,
    );
    void cancelListener() {
      try {
        client.close(force: true);
      } catch (_) {}
    }

    cancelToken?.addListener(cancelListener);
    try {
      final req = await client.openUrl('PUT', uri).timeout(requestTimeout);
      if (!certVerified) {
        req.abort();
        throw const HubRelayException(
          'LAN TLS certificate pinning check was bypassed.',
          code: 'cert_pin_unverified',
        );
      }
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $cleanToken');
      req.contentLength = chunkBytes.length;
      req.add(chunkBytes);
      final resp = await req.close().timeout(requestTimeout);
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      final builder = BytesBuilder(copy: false);
      var receivedBytes = 0;
      await for (final chunk in resp.timeout(requestTimeout)) {
        if (cancelToken?.isCancelled == true) {
          throw const HubRelayCancelledException();
        }
        final remaining = _kMaxErrorResponseBodyBytes - receivedBytes;
        if (remaining <= 0) {
          client.close(force: true);
          throw HubRelayException(
            'LAN chunk upload response exceeded maximum allowed size '
            '($_kMaxErrorResponseBodyBytes bytes).',
            statusCode: resp.statusCode,
            code: 'response_too_large',
          );
        }
        if (chunk.length > remaining) {
          client.close(force: true);
          throw HubRelayException(
            'LAN chunk upload response exceeded maximum allowed size '
            '($_kMaxErrorResponseBodyBytes bytes).',
            statusCode: resp.statusCode,
            code: 'response_too_large',
          );
        }
        builder.add(chunk);
        receivedBytes += chunk.length;
      }
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      final rawBody = utf8.decode(builder.takeBytes(), allowMalformed: true);
      Map<String, Object?> decoded = const <String, Object?>{};
      var jsonMalformed = false;
      if (rawBody.trim().isNotEmpty) {
        try {
          final parsed = jsonDecode(rawBody);
          if (parsed is Map) {
            decoded = _asJsonMap(parsed);
          } else {
            jsonMalformed = true;
          }
        } on FormatException {
          jsonMalformed = true;
        }
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final message = _asString(
          decoded['error'],
          fallback:
              'HTTP ${resp.statusCode} uploading LAN chunk to ${uri.path}',
        );
        final errCode = _asString(decoded['code']);
        throw HubRelayException(
          message,
          statusCode: resp.statusCode,
          code: errCode.isNotEmpty ? errCode : null,
        );
      }
      if (jsonMalformed) {
        throw HubRelayException(
          'Malformed JSON response uploading LAN chunk to ${uri.path}.',
          statusCode: resp.statusCode,
          code: 'invalid_response',
        );
      }
      return HubFileTransferChunkResult.fromJson(decoded);
    } on HubRelayCancelledException {
      rethrow;
    } on TimeoutException {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'Uploading LAN chunk to ${uri.path} timed out.',
        statusCode: HttpStatus.requestTimeout,
      );
    } on HandshakeException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'LAN TLS pinning rejected upload peer ${uri.authority}: ${err.message}',
        code: 'tls_pin_mismatch',
      );
    } on HttpException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'HTTP error uploading LAN chunk to ${uri.authority}: ${err.message}',
        statusCode: HttpStatus.badGateway,
        code: 'http_error',
      );
    } on SocketException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      throw HubRelayException(
        'Cannot reach LAN peer ${uri.authority}: ${err.message}',
        statusCode: HttpStatus.serviceUnavailable,
      );
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(cancelListener);
      client.close(force: true);
    }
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
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException('LAN file download cancelled');
    }
    final cleanToken = httpFileToken.trim();
    if (cleanToken.isEmpty) {
      throw const HubRelayException(
        'Missing httpFileToken for LAN direct file download.',
        statusCode: HttpStatus.unauthorized,
        code: 'missing_http_file_token',
      );
    }

    final cleanSessionId = sessionId?.trim() ?? '';
    final cleanEntryId = entryId?.trim() ?? '';
    final cleanAssetId = assetId?.trim() ?? '';
    final cleanPath = path?.trim() ?? '';

    final Map<String, String> query;
    final String label;
    if (cleanSessionId.isNotEmpty &&
        cleanEntryId.isNotEmpty &&
        cleanAssetId.isNotEmpty) {
      label = '$cleanSessionId/$cleanEntryId/$cleanAssetId';
      query = <String, String>{
        'sessionId': cleanSessionId,
        'entryId': cleanEntryId,
        'assetId': cleanAssetId,
        if (traceEntryId != null && traceEntryId.trim().isNotEmpty)
          'traceEntryId': traceEntryId.trim(),
        if (maxWidth != null && maxWidth > 0) 'maxWidth': '$maxWidth',
      };
    } else if (cleanPath.isNotEmpty) {
      label = cleanPath;
      query = <String, String>{
        'path': cleanPath,
        if (workspacePath != null && workspacePath.trim().isNotEmpty)
          'workspacePath': workspacePath.trim(),
        if (maxWidth != null && maxWidth > 0) 'maxWidth': '$maxWidth',
      };
    } else {
      throw const HubRelayException(
        'fetchRawStream requires either path or (sessionId, entryId, assetId).',
        code: 'invalid_payload',
      );
    }

    final effectiveTimeout = timeout ?? requestTimeout;
    final effectiveMaxBytes = (maxBytes != null && maxBytes > 0)
        ? maxBytes
        : HubRelayClient.defaultMaxRemoteFileStreamBytes;
    final uri = baseUri.replace(
      pathSegments: <String>[
        ...baseUri.pathSegments.where((s) => s.isNotEmpty),
        'v1',
        'nodes',
        nodeId,
        'files',
        'raw',
      ],
      queryParameters: query,
    );

    var certVerified = false;
    final client = createPinnedLanHttpClient(
      expectedCertFingerprint: expectedCertFingerprint,
      connectionTimeout: effectiveTimeout,
      onCertVerified: (_) => certVerified = true,
    );
    void cancelListener() {
      try {
        client.close(force: true);
      } catch (_) {}
    }

    cancelToken?.addListener(cancelListener);
    try {
      final req = await client.openUrl('GET', uri).timeout(effectiveTimeout);
      if (!certVerified) {
        req.abort();
        throw const HubRelayException(
          'LAN TLS certificate pinning check was bypassed.',
          code: 'cert_pin_unverified',
        );
      }
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $cleanToken');
      final cleanIfNoneMatch = ifNoneMatch?.trim();
      if (cleanIfNoneMatch != null && cleanIfNoneMatch.isNotEmpty) {
        req.headers.set(HttpHeaders.ifNoneMatchHeader, cleanIfNoneMatch);
      }
      final resp = await req.close().timeout(effectiveTimeout);
      if (resp.statusCode == HttpStatus.notModified) {
        await resp.drain<void>().timeout(effectiveTimeout);
        final respEtag = resp.headers.value(HttpHeaders.etagHeader)?.trim();
        return HubRemoteFileBytesResult(
          bytes: Uint8List(0),
          mimeType: '',
          etag: (respEtag != null && respEtag.isNotEmpty)
              ? respEtag
              : cleanIfNoneMatch,
          contentLength: 0,
          notModified: true,
        );
      }
      final isSuccess = resp.statusCode >= 200 && resp.statusCode < 300;
      if (isSuccess && resp.contentLength > effectiveMaxBytes) {
        client.close(force: true);
        throw HubRelayException(
          'LAN file stream exceeds maximum allowed size '
          '($effectiveMaxBytes bytes).',
          statusCode: HttpStatus.requestEntityTooLarge,
          code: 'file_too_large',
        );
      }
      final bodyLimit = isSuccess
          ? effectiveMaxBytes
          : _kMaxErrorResponseBodyBytes;
      final builder = BytesBuilder(copy: false);
      var receivedBytes = 0;
      await for (final chunk in resp.timeout(effectiveTimeout)) {
        if (cancelToken?.isCancelled == true) {
          throw const HubRelayCancelledException('LAN file download cancelled');
        }
        receivedBytes += chunk.length;
        if (receivedBytes > bodyLimit) {
          client.close(force: true);
          if (isSuccess) {
            throw HubRelayException(
              'LAN file stream exceeds maximum allowed size '
              '($effectiveMaxBytes bytes).',
              statusCode: HttpStatus.requestEntityTooLarge,
              code: 'file_too_large',
            );
          }
          break;
        }
        builder.add(chunk);
      }
      final rawBytes = builder.takeBytes();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        var message = 'HTTP ${resp.statusCode} downloading $label over LAN';
        String? code;
        try {
          final decoded = _asJsonMap(jsonDecode(utf8.decode(rawBytes)));
          final errText = _asString(decoded['error']);
          if (errText.isNotEmpty) message = errText;
          final errCode = _asString(decoded['code']);
          if (errCode.isNotEmpty) code = errCode;
        } catch (_) {}
        throw HubRelayException(
          message,
          statusCode: resp.statusCode,
          code: code,
        );
      }
      final rawMime = resp.headers.value(HttpHeaders.contentTypeHeader) ?? '';
      final mimeType = rawMime.split(';').first.trim().isNotEmpty
          ? rawMime.split(';').first.trim()
          : 'application/octet-stream';
      final etag = resp.headers.value(HttpHeaders.etagHeader)?.trim();
      final declaredLen = resp.contentLength >= 0 ? resp.contentLength : null;
      return HubRemoteFileBytesResult(
        bytes: rawBytes,
        mimeType: mimeType,
        etag: (etag != null && etag.isNotEmpty) ? etag : null,
        contentLength: declaredLen,
      );
    } on HubRelayCancelledException {
      rethrow;
    } on TimeoutException {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException('LAN file download cancelled');
      }
      throw HubRelayException(
        'Streaming LAN file $label timed out.',
        statusCode: HttpStatus.gatewayTimeout,
        code: 'stream_timeout',
      );
    } on HandshakeException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException('LAN file download cancelled');
      }
      throw HubRelayException(
        'LAN TLS pinning rejected peer ${uri.authority}: ${err.message}',
        code: 'tls_pin_mismatch',
      );
    } on HttpException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException('LAN file download cancelled');
      }
      throw HubRelayException(
        'HTTP error downloading LAN file $label from ${uri.authority}: '
        '${err.message}',
        statusCode: HttpStatus.badGateway,
        code: 'http_error',
      );
    } on SocketException catch (err) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException('LAN file download cancelled');
      }
      throw HubRelayException(
        'Cannot reach LAN peer ${uri.authority}: ${err.message}',
        statusCode: HttpStatus.serviceUnavailable,
        code: 'network_error',
      );
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException('LAN file download cancelled');
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(cancelListener);
      client.close(force: true);
    }
  }
}

/// Pluggable [HubTransportConnector] implementing `HubTransportKind.lanDirect`
/// (`PLG-42`).
///
/// Protocol & security guarantees:
/// 1. Anchors target identity & TLS certificate fingerprint strictly against
///    [PdaPeerTrustStore] (rejecting untrusted, revoked, or small-order keys).
/// 2. Races cached per-subnet LAN addresses + live `directHints.lanAddrs` in
///    parallel within the `800 ms` probe budget, cancelling losing sockets
///    cleanly.
/// 3. Enforces TLS certificate pinning via `SecurityContext(withTrustedRoots:
///    false)` and constant-time `sha256(cert.der)` verification.
/// 4. Completes the mutual Ed25519 WSS first-frame handshake
///    (`direct.challenge` -> `direct.auth` -> `direct.ready`) within `500 ms`
///    over `DirectAuthTranscript`, rejecting forged/reflected signatures and
///    extracting `httpFileToken` for same-port HTTPS binary transfers.
///
/// On-demand bounded (`<= 1500 ms`) mDNS fallback is orchestrated by
/// `PdaConnectionCoordinator` outside the `800 ms` unicast `lanProbeBudget` so
/// `PeerRouteCoordinator` never clips an active mDNS scan or leaks locks.
final class LanDirectHubConnector implements HubTransportConnector {
  LanDirectHubConnector({
    required this._peerIdentityStore,
    required this._peerTrustStore,
    required this._localDeviceIdProvider,
    this._localNodeIdProvider,
    this.handshakeTimeout = kDefaultLanHandshakeTimeout,
    this.pingInterval = kDefaultLanPingInterval,
    this.pongTimeout = kDefaultLanPongTimeout,
    this.binaryRequestTimeout = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) : _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  final PdaPeerIdentityStore _peerIdentityStore;
  final PdaPeerTrustStore _peerTrustStore;
  final String Function() _localDeviceIdProvider;
  final String? Function()? _localNodeIdProvider;
  final Duration handshakeTimeout;
  final Duration pingInterval;
  final Duration pongTimeout;
  final Duration binaryRequestTimeout;
  final DateTime Function() _clock;

  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  PeerTrustRecord? _resolveTrustedRecord(PeerRouteCandidate candidate) {
    final nodeId = candidate.nodeId.trim();
    if (nodeId.isEmpty) return null;
    final trusted = _peerTrustStore.byNodeId(nodeId);
    if (trusted == null) return null;
    if (!isValidEd25519PublicKeyHex(trusted.peerPublicKey)) return null;
    final candidateKey = candidate.peerPublicKey?.trim() ?? '';
    if (candidateKey.isNotEmpty && candidateKey != trusted.peerPublicKey) {
      return null;
    }
    return trusted;
  }

  /// Resolves the pinned SHA-256 TLS certificate fingerprint strictly from the
  /// authoritative [PeerTrustRecord]. Unverified `candidate.certFingerprint`
  /// hints are never trusted as a pinning anchor.
  String? _resolveExpectedCertFingerprint(PeerTrustRecord trusted) {
    final authoritative = trusted.certFingerprint?.trim();
    if (isValidCertFingerprintHex(authoritative)) {
      return DirectAuthTranscript.normalizeCertFingerprint(authoritative!);
    }
    return null;
  }

  List<LanDirectEndpoint> _resolvePrioritizedEndpoints(
    PeerRouteCandidate candidate,
    PeerTrustRecord trusted,
  ) {
    final subnet = (candidate.networkId?.trim().isNotEmpty ?? false)
        ? candidate.networkId!.trim()
        : kDefaultPeerSubnetKey;
    final rawCandidates = <String>[
      ...trusted.lanAddrsForSubnet(subnet),
      ...candidate.lanAddrs,
      ...trusted.allLanAddrs,
    ];
    final seen = <String>{};
    final out = <LanDirectEndpoint>[];
    for (final raw in rawCandidates) {
      final parsed = parseLanDirectEndpoint(raw);
      if (parsed == null) continue;
      if (seen.add(parsed.canonicalAddr)) {
        out.add(parsed);
        if (out.length >= kMaxParallelLanDialTargets) break;
      }
    }
    return out;
  }

  @override
  bool canConnect(PeerRouteCandidate candidate) {
    final trusted = _resolveTrustedRecord(candidate);
    if (trusted == null) return false;
    final certFp = _resolveExpectedCertFingerprint(trusted);
    if (certFp == null) return false;
    final endpoints = _resolvePrioritizedEndpoints(candidate, trusted);
    return endpoints.isNotEmpty;
  }

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async {
    final trusted = _resolveTrustedRecord(candidate);
    if (trusted == null) {
      throw HubRelayException(
        'Refusing LAN direct connect to untrusted peer ${candidate.nodeId}.',
        code: 'untrusted_peer',
      );
    }
    final expectedCertFp = _resolveExpectedCertFingerprint(trusted);
    if (expectedCertFp == null) {
      throw HubRelayException(
        'Missing authoritative pinned SHA-256 TLS certificate fingerprint for '
        '${candidate.nodeId}.',
        code: 'missing_cert_fingerprint',
      );
    }

    final unicastBudget = (timeout != null && timeout > Duration.zero)
        ? timeout
        : PeerRouteCoordinator.defaultLanProbeBudget;
    final endpoints = _resolvePrioritizedEndpoints(candidate, trusted);
    if (endpoints.isEmpty) {
      throw HubRelayException(
        'No LAN direct unicast endpoint candidates for ${candidate.nodeId}.',
        code: 'lan_unreachable',
      );
    }

    final won = await _raceUnicastEndpoints(
      candidate: candidate,
      trusted: trusted,
      expectedCertFp: expectedCertFp,
      endpoints: endpoints,
      budget: unicastBudget,
    );
    _recordWinningEndpoint(
      nodeId: candidate.nodeId,
      networkId: candidate.networkId,
      endpoint: won.endpoint,
    );
    return won.link;
  }

  void _recordWinningEndpoint({
    required String nodeId,
    required String? networkId,
    required LanDirectEndpoint endpoint,
  }) {
    final effectiveSubnet = (networkId?.trim().isNotEmpty ?? false)
        ? networkId!.trim()
        : kDefaultPeerSubnetKey;
    final recorded = _peerTrustStore.cache.recordLanAddr(
      nodeId: nodeId,
      subnetKey: effectiveSubnet,
      addr: endpoint.canonicalAddr,
    );
    if (recorded) {
      unawaited(_peerTrustStore.save());
    }
  }

  Future<({HubBoundLink link, LanDirectEndpoint endpoint})>
  _raceUnicastEndpoints({
    required PeerRouteCandidate candidate,
    required PeerTrustRecord trusted,
    required String expectedCertFp,
    required List<LanDirectEndpoint> endpoints,
    required Duration budget,
  }) {
    final completer =
        Completer<({HubBoundLink link, LanDirectEndpoint endpoint})>();
    var settled = false;
    var remaining = endpoints.length;
    Object? firstError;
    final cancelFns = <void Function()>[];

    void cancelLosers({void Function()? except}) {
      final fns = cancelFns.toList(growable: false);
      cancelFns.clear();
      for (final fn in fns) {
        if (identical(fn, except)) continue;
        try {
          fn();
        } catch (_) {}
      }
    }

    final budgetTimer = Timer(budget, () {
      if (settled) return;
      settled = true;
      cancelLosers();
      completer.completeError(
        HubRelayException(
          'LAN direct unicast probe timed out after ${budget.inMilliseconds} ms '
          'for ${candidate.nodeId}.',
          code: 'lan_probe_timeout',
        ),
      );
    });

    for (final endpoint in endpoints) {
      var cancelled = false;
      void Function()? abortAttempt;
      late final void Function() myCancelFn;
      myCancelFn = () {
        cancelled = true;
        abortAttempt?.call();
      };
      cancelFns.add(myCancelFn);

      unawaited(
        _dialSingleEndpoint(
          candidate: candidate,
          trusted: trusted,
          expectedCertFp: expectedCertFp,
          endpoint: endpoint,
          dialBudget: budget,
          onRegisterAborter: (aborter) {
            abortAttempt = aborter;
            if (cancelled) aborter();
          },
        ).then<void>(
          (link) {
            if (settled) {
              unawaited(link.close(WebSocketStatus.normalClosure, 'race_lost'));
              return;
            }
            settled = true;
            budgetTimer.cancel();
            cancelLosers(except: myCancelFn);
            completer.complete((link: link, endpoint: endpoint));
          },
          onError: (Object err, StackTrace st) {
            firstError ??= err;
            remaining--;
            if (!settled && remaining <= 0) {
              settled = true;
              budgetTimer.cancel();
              completer.completeError(
                firstError ??
                    HubRelayException(
                      'All LAN direct unicast probes failed for '
                      '${candidate.nodeId}.',
                      code: 'lan_unreachable',
                    ),
              );
            }
          },
        ),
      );
    }

    return completer.future;
  }

  Future<HubBoundLink> _dialSingleEndpoint({
    required PeerRouteCandidate candidate,
    required PeerTrustRecord trusted,
    required String expectedCertFp,
    required LanDirectEndpoint endpoint,
    required Duration dialBudget,
    void Function(void Function() aborter)? onRegisterAborter,
  }) async {
    String? verifiedCertFp;
    var aborted = false;
    WebSocket? socket;
    StreamSubscription<dynamic>? socketSub;

    final httpClient = createPinnedLanHttpClient(
      expectedCertFingerprint: expectedCertFp,
      connectionTimeout: dialBudget,
      onCertVerified: (observed) => verifiedCertFp = observed,
    );

    void abortDial() {
      if (aborted) return;
      aborted = true;
      try {
        httpClient.close(force: true);
      } catch (_) {}
      final activeSocket = socket;
      if (activeSocket != null) {
        unawaited(
          activeSocket
              .close(WebSocketStatus.normalClosure, 'probe_aborted')
              .catchError((Object _) {}),
        );
      }
    }

    onRegisterAborter?.call(abortDial);

    try {
      socket = await WebSocket.connect(
        endpoint.wsUri.toString(),
        customClient: httpClient,
      ).timeout(dialBudget);

      if (aborted) {
        throw const HubRelayException('LAN probe aborted.', code: 'aborted');
      }
      if (verifiedCertFp == null ||
          !constantTimeCertFingerprintEquals(verifiedCertFp, expectedCertFp)) {
        throw const HubRelayException(
          'LAN TLS peer certificate fingerprint verification did not match.',
          code: 'tls_pin_mismatch',
        );
      }

      final effectiveHandshakeTimeout = handshakeTimeout < dialBudget
          ? handshakeTimeout
          : dialBudget;
      final handshake = await _performMutualEd25519Handshake(
        socket: socket,
        httpClient: httpClient,
        candidate: candidate,
        trusted: trusted,
        pinnedCertFp: verifiedCertFp!,
        timeout: effectiveHandshakeTimeout,
      );
      socketSub = handshake.subscription;

      if (aborted) {
        await handshake.channel.close(
          WebSocketStatus.normalClosure,
          'probe_aborted',
        );
        throw const HubRelayException('LAN probe aborted.', code: 'aborted');
      }

      final binaryChannel = handshake.httpFileToken.isNotEmpty
          ? LanDirectBinaryTransferChannel(
              baseUri: endpoint.httpBaseUri,
              expectedCertFingerprint: verifiedCertFp!,
              httpFileToken: handshake.httpFileToken,
              requestTimeout: binaryRequestTimeout,
            )
          : null;

      // Ownership of `ws`, `socketSub`, and `httpClient` now belongs to
      // `handshake.channel`.
      return HubBoundLink(
        frameChannel: handshake.channel,
        binaryChannel: binaryChannel,
        nodeId: candidate.nodeId,
        networkId: candidate.networkId,
        endpointLabel: endpoint.canonicalAddr,
        connectedAt: _clock(),
      );
    } catch (err) {
      if (socketSub != null) {
        unawaited(socketSub.cancel().catchError((Object _) {}));
      }
      if (socket != null) {
        final closeCode =
            (err is HubRelayException &&
                (err.code == 'direct_auth_failed' ||
                    err.code == 'invalid_server_signature'))
            ? _kLanAuthCloseCode
            : WebSocketStatus.normalClosure;
        unawaited(socket.close(closeCode).catchError((Object _) {}));
      }
      try {
        httpClient.close(force: true);
      } catch (_) {}
      if (err is HubRelayException) rethrow;
      if (err is HandshakeException) {
        throw HubRelayException(
          'LAN TLS handshake/pinning failed for ${endpoint.canonicalAddr}: '
          '${err.message}',
          code: 'tls_pin_mismatch',
        );
      }
      if (err is TimeoutException) {
        throw HubRelayException(
          'Timed out connecting to LAN peer ${endpoint.canonicalAddr}.',
          code: 'lan_connect_timeout',
        );
      }
      if (err is SocketException) {
        throw HubRelayException(
          'Cannot reach LAN peer ${endpoint.canonicalAddr}: ${err.message}',
          code: 'lan_unreachable',
        );
      }
      rethrow;
    }
  }

  Future<
    ({
      LanDirectFrameChannel channel,
      StreamSubscription<dynamic> subscription,
      String httpFileToken,
    })
  >
  _performMutualEd25519Handshake({
    required WebSocket socket,
    required HttpClient httpClient,
    required PeerRouteCandidate candidate,
    required PeerTrustRecord trusted,
    required String pinnedCertFp,
    required Duration timeout,
  }) async {
    final handshakeCompleter =
        Completer<({LanDirectFrameChannel channel, String httpFileToken})>();
    final bufferedPostReadyFrames = <HubEnvelope>[];
    LanDirectFrameChannel? liveChannel;

    var phase = _LanHandshakePhase.awaitingChallenge;
    DirectAuthTranscript? transcript;
    var processingChallenge = false;
    var processingReady = false;

    void failHandshake(String message, {String code = 'direct_auth_failed'}) {
      if (!handshakeCompleter.isCompleted) {
        handshakeCompleter.completeError(HubRelayException(message, code: code));
      }
    }

    final timer = Timer(timeout, () {
      failHandshake(
        'LAN mutual Ed25519 handshake timed out after '
        '${timeout.inMilliseconds} ms.',
        code: 'direct_auth_timeout',
      );
    });

    late final StreamSubscription<dynamic> sub;
    sub = socket.listen(
      (raw) {
        if (liveChannel != null) {
          liveChannel!._handleIncomingRawFrame(raw);
          return;
        }
        if (raw is! String) {
          failHandshake('Unexpected non-text frame during LAN direct auth.');
          return;
        }
        final HubEnvelope env;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map) {
            failHandshake('Malformed JSON frame during LAN direct auth.');
            return;
          }
          env = HubEnvelope.fromJson(_asJsonMap(decoded));
        } catch (err) {
          failHandshake('Invalid JSON frame during LAN direct auth: $err');
          return;
        }

        if (phase == _LanHandshakePhase.ready) {
          // Buffer immediate post-ready envelopes (e.g. `node.inventory`)
          // until `liveChannel` is constructed.
          if (bufferedPostReadyFrames.length >= _kMaxPreListenBufferedFrames) {
            bufferedPostReadyFrames.removeAt(0);
          }
          bufferedPostReadyFrames.add(env);
          return;
        }

        if (phase == _LanHandshakePhase.awaitingChallenge) {
          if (processingChallenge) {
            failHandshake('Duplicate frame received before direct.auth sent.');
            return;
          }
          if (env.type != DirectAuthMessageType.challenge) {
            failHandshake(
              'Expected ${DirectAuthMessageType.challenge}, got ${env.type}.',
            );
            return;
          }
          processingChallenge = true;
          unawaited(
            _handleChallengeAndSendAuth(
              socket: socket,
              challengeEnv: env,
              candidate: candidate,
              trusted: trusted,
              pinnedCertFp: pinnedCertFp,
            ).then(
              (builtTranscript) {
                if (handshakeCompleter.isCompleted) return;
                transcript = builtTranscript;
                phase = _LanHandshakePhase.awaitingReady;
              },
              onError: (Object err, StackTrace _) {
                final msg = err is HubRelayException ? err.message : '$err';
                final code = err is HubRelayException
                    ? (err.code ?? 'direct_auth_failed')
                    : 'direct_auth_failed';
                failHandshake(msg, code: code);
              },
            ),
          );
          return;
        }

        if (phase == _LanHandshakePhase.awaitingReady) {
          if (processingReady) {
            // Post-ready frames arriving while verifying server Ed25519
            // signature are queued safely until verification finishes.
            if (bufferedPostReadyFrames.length >=
                _kMaxPreListenBufferedFrames) {
              bufferedPostReadyFrames.removeAt(0);
            }
            bufferedPostReadyFrames.add(env);
            return;
          }
          if (env.type != DirectAuthMessageType.ready) {
            failHandshake(
              'Expected ${DirectAuthMessageType.ready}, got ${env.type}.',
            );
            return;
          }
          final activeTranscript = transcript;
          if (activeTranscript == null) {
            failHandshake('Missing direct auth transcript.');
            return;
          }
          processingReady = true;
          unawaited(
            _verifyReadyPayload(
              readyEnv: env,
              candidate: candidate,
              trusted: trusted,
              transcript: activeTranscript,
            ).then(
              (httpFileToken) {
                if (handshakeCompleter.isCompleted) return;
                phase = _LanHandshakePhase.ready;
                final channel = LanDirectFrameChannel._(
                  channelId:
                      'lan-direct-${++LanDirectFrameChannel._nextChannelSeq}',
                  pinnedNodeId: candidate.nodeId,
                  socket: socket,
                  httpClient: httpClient,
                  initialBufferedFrames: bufferedPostReadyFrames,
                  pingInterval: pingInterval,
                  pongTimeout: pongTimeout,
                  networkId: candidate.networkId,
                  clock: _clock,
                );
                // Attach subscription synchronously BEFORE completing the
                // handshake future so a caller closing the channel in the next
                // microtask can never leak `sub`.
                channel._attachSocketSubscription(sub);
                liveChannel = channel;
                bufferedPostReadyFrames.clear();
                handshakeCompleter.complete((
                  channel: channel,
                  httpFileToken: httpFileToken,
                ));
              },
              onError: (Object err, StackTrace _) {
                final msg = err is HubRelayException ? err.message : '$err';
                final code = err is HubRelayException
                    ? (err.code ?? 'direct_auth_failed')
                    : 'direct_auth_failed';
                failHandshake(msg, code: code);
              },
            ),
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (liveChannel != null) {
          liveChannel!._handleSocketError(error, stackTrace);
        } else {
          failHandshake('LAN direct socket error during handshake: $error');
        }
      },
      onDone: () {
        if (liveChannel != null) {
          liveChannel!._handleSocketDone();
        } else {
          failHandshake(
            'LAN direct peer closed socket during handshake '
            '(code=${socket.closeCode}).',
            code: 'direct_auth_closed',
          );
        }
      },
    );

    try {
      final result = await handshakeCompleter.future;
      timer.cancel();
      return (
        channel: result.channel,
        subscription: sub,
        httpFileToken: result.httpFileToken,
      );
    } catch (_) {
      timer.cancel();
      await sub.cancel();
      rethrow;
    }
  }

  Future<DirectAuthTranscript> _handleChallengeAndSendAuth({
    required WebSocket socket,
    required HubEnvelope challengeEnv,
    required PeerRouteCandidate candidate,
    required PeerTrustRecord trusted,
    required String pinnedCertFp,
  }) async {
    final challenge = DirectChallengePayload.fromJson(challengeEnv.payload);
    if (challenge.protocolVersion != kHubProtocolVersion) {
      throw HubRelayException(
        'Unsupported direct protocolVersion ${challenge.protocolVersion}.',
        code: 'direct_auth_failed',
      );
    }
    if (challenge.serverNonce.trim().isEmpty) {
      throw const HubRelayException(
        'Missing serverNonce in direct.challenge.',
        code: 'direct_auth_failed',
      );
    }
    if (!constantTimeCertFingerprintEquals(
      challenge.certFingerprint,
      pinnedCertFp,
    )) {
      throw const HubRelayException(
        'direct.challenge certFingerprint does not match pinned TLS leaf cert.',
        code: 'tls_pin_mismatch',
      );
    }
    if (!isValidEd25519PublicKeyHex(challenge.peerPublicKey) ||
        !_constantTimeAsciiEquals(
          challenge.peerPublicKey.trim(),
          trusted.peerPublicKey,
        )) {
      throw const HubRelayException(
        'direct.challenge peerPublicKey does not match trusted peer record.',
        code: 'direct_auth_failed',
      );
    }
    final challengeNodeId = challenge.nodeId.trim();
    if (challengeNodeId.isNotEmpty &&
        challengeNodeId != candidate.nodeId.trim()) {
      throw HubRelayException(
        'direct.challenge nodeId ($challengeNodeId) mismatch '
        '(expected ${candidate.nodeId}).',
        code: 'direct_auth_failed',
      );
    }

    final clientNonce = _generateRandomNonceHex();
    final transcript = DirectAuthTranscript(
      certFingerprint: pinnedCertFp,
      serverNonce: challenge.serverNonce.trim(),
      clientNonce: clientNonce,
    );
    final identity = await _peerIdentityStore.loadOrCreate();
    final clientSignature = await identity.signDirectTranscript(
      transcript.toClientSigningBytes(),
    );

    final localDeviceId = _localDeviceIdProvider().trim();
    final localNodeId = _localNodeIdProvider?.call()?.trim();
    final authPayload = DirectAuthPayload(
      deviceId: localDeviceId,
      nodeId: (localNodeId != null && localNodeId.isNotEmpty)
          ? localNodeId
          : null,
      peerPublicKey: identity.publicKeyHex,
      clientNonce: clientNonce,
      signature: clientSignature,
      revocationEpoch: _peerTrustStore.revocationEpoch,
    );
    final authEnv = HubEnvelope(
      type: DirectAuthMessageType.auth,
      nodeId: candidate.nodeId,
      payload: authPayload.toJson(),
    );
    socket.add(jsonEncode(authEnv.toJson()));
    return transcript;
  }

  Future<String> _verifyReadyPayload({
    required HubEnvelope readyEnv,
    required PeerRouteCandidate candidate,
    required PeerTrustRecord trusted,
    required DirectAuthTranscript transcript,
  }) async {
    final ready = DirectReadyPayload.fromJson(readyEnv.payload);
    if (!ready.accepted) {
      throw HubRelayException(
        'Peer rejected LAN direct auth (${ready.errorCode ?? 'rejected'}).',
        code: ready.errorCode ?? 'direct_auth_rejected',
      );
    }
    if (!isValidEd25519PublicKeyHex(ready.peerPublicKey) ||
        !_constantTimeAsciiEquals(
          ready.peerPublicKey.trim(),
          trusted.peerPublicKey,
        )) {
      throw const HubRelayException(
        'direct.ready peerPublicKey does not match trusted peer record.',
        code: 'direct_auth_failed',
      );
    }
    final readyNodeId = ready.nodeId.trim();
    if (readyNodeId.isNotEmpty && readyNodeId != candidate.nodeId.trim()) {
      throw HubRelayException(
        'direct.ready nodeId ($readyNodeId) mismatch '
        '(expected ${candidate.nodeId}).',
        code: 'direct_auth_failed',
      );
    }

    final sigValid = await verifyEd25519HexSignature(
      publicKeyHex: trusted.peerPublicKey,
      message: transcript.toServerSigningBytes(),
      signatureHex: ready.serverSignature,
    );
    if (!sigValid) {
      throw const HubRelayException(
        'Invalid Ed25519 serverSignature in direct.ready.',
        code: 'invalid_server_signature',
      );
    }

    return (readyEnv.payload['httpFileToken'] as String?)?.trim() ?? '';
  }
}

enum _LanHandshakePhase { awaitingChallenge, awaitingReady, ready }
