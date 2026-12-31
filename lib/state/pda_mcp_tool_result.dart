import 'dart:io';

import 'package:flutter/foundation.dart';

/// Structured response returned by `PdaMcpDelegate` and local MCP tool
/// handlers, serialized into MCP JSON-RPC `tools/call` text payloads.
@immutable
final class PdaMcpToolResult {
  const PdaMcpToolResult({required this.statusCode, required this.body});

  const PdaMcpToolResult.ok(Map<String, Object?> payload)
    : statusCode = HttpStatus.ok,
      body = payload;

  const PdaMcpToolResult.created(Map<String, Object?> payload)
    : statusCode = HttpStatus.created,
      body = payload;

  factory PdaMcpToolResult.error(
    int statusCode,
    String message, {
    String? code,
  }) => PdaMcpToolResult(
    statusCode: statusCode,
    body: <String, Object?>{
      'ok': false,
      'error': message,
      if (code != null && code.trim().isNotEmpty) 'code': code.trim(),
    },
  );

  final int statusCode;
  final Map<String, Object?> body;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}
