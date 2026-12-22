import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Default bounded request body size cap (2 MiB) for loopback MCP HTTP traffic.
const int kDefaultMaxMcpBodyBytes = 2 * 1024 * 1024;

/// Thrown when an incoming HTTP request body exceeds [maxBytes].
final class PayloadTooLargeException implements Exception {
  const PayloadTooLargeException(this.maxBytes);
  final int maxBytes;

  @override
  String toString() => 'PayloadTooLargeException(limit: $maxBytes bytes)';
}

/// Validates that an HTTP `Host` header strictly targets a loopback address
/// (`127.0.0.1`, `localhost`, `[::1]`, or `::1`, with optional `:port`).
bool isAllowedLoopbackHostHeader(String? rawHost) {
  if (rawHost == null) return false;
  final trimmed = rawHost.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'[\s/@\\]'))) return false;
  if (trimmed == '::1') return true;
  if (trimmed.startsWith('[')) {
    final closeIdx = trimmed.indexOf(']');
    if (closeIdx < 0) return false;
    if (trimmed.substring(1, closeIdx).toLowerCase() != '::1') return false;
    final rest = trimmed.substring(closeIdx + 1);
    return rest.isEmpty || (rest.startsWith(':') && _isValidPort(rest.substring(1)));
  }
  final colonIdx = trimmed.lastIndexOf(':');
  final String hostOnly;
  if (colonIdx >= 0) {
    if (trimmed.indexOf(':') != colonIdx) return false;
    if (!_isValidPort(trimmed.substring(colonIdx + 1))) return false;
    hostOnly = trimmed.substring(0, colonIdx).toLowerCase();
  } else {
    hostOnly = trimmed.toLowerCase();
  }
  return hostOnly == '127.0.0.1' || hostOnly == 'localhost';
}

/// Validates an optional `Origin` header (`null`/empty allowed for native CLI
/// clients; otherwise strictly `http(s)://` loopback hosts).
bool isAllowedLoopbackOriginHeader(String? rawOrigin) {
  if (rawOrigin == null) return true;
  final trimmed = rawOrigin.trim();
  if (trimmed.isEmpty) return true;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.userInfo.isNotEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

/// Validates `Host` and `Origin` headers; returns `null` when allowed.
({int statusCode, Map<String, Object?> body})? validateMcpHttpHeaders(
  HttpRequest request,
) {
  if (!isAllowedLoopbackHostHeader(request.headers.value(HttpHeaders.hostHeader))) {
    return (
      statusCode: HttpStatus.forbidden,
      body: const <String, Object?>{'ok': false, 'error': 'Forbidden: non-loopback Host header'},
    );
  }
  if (!isAllowedLoopbackOriginHeader(request.headers.value('origin'))) {
    return (
      statusCode: HttpStatus.forbidden,
      body: const <String, Object?>{'ok': false, 'error': 'Forbidden: cross-origin Origin header rejected'},
    );
  }
  return null;
}

/// Reads a UTF-8 stream while enforcing a strict [maxBytes] cap, aborting
/// immediately once exceeded without buffering further bytes.
Future<String> readBoundedUtf8Body(
  Stream<List<int>> stream, {
  required int maxBytes,
  bool cancelOnOverflow = true,
}) {
  final completer = Completer<String>();
  final builder = BytesBuilder(copy: false);
  var totalBytes = 0;
  late StreamSubscription<List<int>> sub;
  sub = stream.listen(
    (chunk) {
      totalBytes += chunk.length;
      if (totalBytes > maxBytes) {
        sub.pause();
        if (cancelOnOverflow) {
          unawaited(sub.cancel());
        }
        if (!completer.isCompleted) {
          completer.completeError(PayloadTooLargeException(maxBytes));
        }
        return;
      }
      builder.add(chunk);
    },
    onError: (Object err, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(err, st);
    },
    onDone: () {
      if (!completer.isCompleted) {
        try {
          completer.complete(utf8.decode(builder.takeBytes()));
        } catch (err, st) {
          completer.completeError(err, st);
        }
      }
    },
    cancelOnError: true,
  );
  return completer.future;
}

/// Reads the bounded UTF-8 body for [request] or returns a `413` rejection.
Future<({String? body, ({int statusCode, Map<String, Object?> body})? rejection})>
readBoundedMcpBodyOrReject(HttpRequest request, {required int maxBytes}) async {
  ({int statusCode, Map<String, Object?> body}) tooLarge() => (
    statusCode: HttpStatus.requestEntityTooLarge,
    body: <String, Object?>{'ok': false, 'error': 'Payload too large (limit: $maxBytes bytes)'},
  );
  if (request.contentLength > maxBytes) {
    return (body: null, rejection: tooLarge());
  }
  try {
    // Pause (rather than cancelling early) on overflow so dart:io flushes the
    // 413 response before tearing down the non-persistent TCP connection.
    final text = await readBoundedUtf8Body(
      request,
      maxBytes: maxBytes,
      cancelOnOverflow: false,
    );
    return (body: text, rejection: null);
  } on PayloadTooLargeException {
    return (body: null, rejection: tooLarge());
  }
}

/// Constant-time string equality check for Bearer token comparison.
bool constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  if (aBytes.length != bBytes.length) return false;
  var diff = 0;
  for (var i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff == 0;
}

/// Writes a UTF-8 JSON object response with explicit Content-Length.
Future<void> writeMcpJsonResponse(
  HttpResponse response,
  Map<String, Object?> payload, {
  int statusCode = HttpStatus.ok,
}) async {
  final encoded = utf8.encode(jsonEncode(payload));
  if (statusCode == HttpStatus.requestEntityTooLarge ||
      statusCode == HttpStatus.forbidden) {
    response.persistentConnection = false;
  }
  response
    ..statusCode = statusCode
    ..headers.contentType = ContentType.json
    ..headers.contentLength = encoded.length
    ..add(encoded);
  await response.flush();
  await response.close();
}

bool _isValidPort(String rawPort) {
  if (rawPort.isEmpty || rawPort.length > 5) return false;
  final port = int.tryParse(rawPort);
  return port != null && port >= 1 && port <= 65535;
}
