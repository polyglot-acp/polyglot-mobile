import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:polyglot_core/polyglot_core.dart';

/// Canonical Android platform channel bridging `polyglot-mobile` to
/// `KeyringBridgeHandler.kt` -> `libkeyring_jni.so` -> `libkeyring_ffi.so`.
const String kPdaKeyringMethodChannelName =
    'dev.polyglot.polyglot_mobile/keyring';

/// Platform-channel [KeyringGatewayClient] bridging Dart to Android's native
/// `KeyringBridgeHandler` (`libkeyring_jni.so` + `libkeyring_ffi.so`).
///
/// Security invariants:
/// - Control Plane operations exclusively invoke `callControlJson` with
///   `plane: "control"`; Data Plane operations exclusively invoke
///   `callDataJson` with `plane: "data"`.
/// - Never logs or caches plaintext API keys or OAuth tokens.
/// - `openAuthorizeUrl` enforces strict `https://` URLs with a non-empty host.
final class MethodChannelKeyringClient implements KeyringGatewayClient {
  MethodChannelKeyringClient({
    this.channel = const MethodChannel(kPdaKeyringMethodChannelName),
    this.config = const KeyringClientConfig(),
    this.forceAndroidPlatform,
    this.controlEnabled = true,
    this.dataEnabled = true,
  });

  final MethodChannel channel;
  final KeyringClientConfig config;
  final bool? forceAndroidPlatform;
  final bool controlEnabled;
  final bool dataEnabled;

  int _nextReqSeq = 0;
  bool _closed = false;

  bool get _isAndroid =>
      forceAndroidPlatform ?? (!kIsWeb && Platform.isAndroid);

  String _nextCorrelationId(KeyringRpcPlane plane) {
    _nextReqSeq++;
    return 'kr-mobile-${plane.wireValue}-$_nextReqSeq';
  }

  /// Opens an OAuth 2.1 `https://` authorization URL in the system browser.
  Future<bool> openAuthorizeUrl(String url) async {
    final trimmed = url.trim();
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        parsed.scheme.toLowerCase() != 'https' ||
        parsed.host.trim().isEmpty) {
      throw KeyringGatewayException.coded(
        'invalid_request',
        'Only https:// URLs with a valid host are allowed for OAuth authorization.',
      );
    }
    if (!_isAndroid) return false;
    try {
      return await channel.invokeMethod<bool>(
            'openAuthorizeUrl',
            <String, Object?>{'url': trimmed},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (err) {
      throw KeyringGatewayException.coded(
        'oauth_error',
        err.message ?? 'Failed to open OAuth authorization URL.',
      );
    }
  }

  Future<Object?> _invoke({
    required KeyringRpcPlane plane,
    required String op,
    required Map<String, Object?> payload,
  }) async {
    if (_closed) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Mobile keyring platform client has been closed.',
      );
    }
    if (plane == KeyringRpcPlane.control && !controlEnabled) {
      throw KeyringGatewayException.coded(
        'plane_forbidden',
        'Control Plane operation "$op" is forbidden on a Data-only Keyring client.',
      );
    }
    if (plane == KeyringRpcPlane.data && !dataEnabled) {
      throw KeyringGatewayException.coded(
        'plane_forbidden',
        'Data Plane operation "$op" is forbidden on a Control-only Keyring client.',
      );
    }
    if (!_isAndroid) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Native Android Keyring vault is only available on Android devices.',
      );
    }

    final reqId = _nextCorrelationId(plane);
    final wireReq = KeyringWireRequest(
      version: kKeyringProtocolVersion,
      id: reqId,
      plane: plane,
      op: op,
      payload: payload,
    );
    final encoded = jsonEncode(wireReq.toJson());
    final method = plane == KeyringRpcPlane.control
        ? 'callControlJson'
        : 'callDataJson';

    final String? rawResp;
    try {
      rawResp = await channel
          .invokeMethod<String>(
            method,
            <String, Object?>{'requestJson': encoded},
          )
          .timeout(
            config.requestTimeout,
            onTimeout: () => throw KeyringGatewayException.coded(
              'upstream_error',
              'Keyring native RPC "$op" timed out after '
                  '${config.requestTimeout.inMilliseconds}ms.',
            ),
          );
    } on KeyringGatewayException {
      rethrow;
    } on MissingPluginException {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Android Keyring platform channel is not registered.',
      );
    } on PlatformException catch (err) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        err.message ?? 'Android Keyring platform bridge error (${err.code}).',
      );
    }

    if (rawResp == null || rawResp.trim().isEmpty) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Received empty response from Android Keyring bridge.',
      );
    }
    if (utf8.encode(rawResp).length > config.maxResponseBytes) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring response exceeded maximum frame size '
            '(${config.maxResponseBytes} bytes).',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(rawResp);
    } on FormatException {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Received malformed JSON response from Android Keyring bridge.',
      );
    }
    if (decoded is! Map<Object?, Object?>) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Expected JSON object response from Android Keyring bridge.',
      );
    }

    final KeyringWireResponse response;
    try {
      response = KeyringWireResponse.fromJson(decoded);
    } on FormatException catch (err) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring response envelope validation failed: ${err.message}',
      );
    }

    if (response.id != null && response.id != reqId) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring response correlation id mismatch.',
      );
    }

    if (!response.ok) {
      final wireErr = response.error;
      if (wireErr != null) {
        throw KeyringGatewayException(wireErr);
      }
      throw KeyringGatewayException.coded(
        'upstream_error',
        'Keyring gateway returned ok=false without an error payload.',
      );
    }

    return response.result;
  }

  Map<Object?, Object?> _expectObjectResult(Object? result, String op) {
    if (result is Map<Object?, Object?>) return result;
    throw KeyringGatewayException.coded(
      'invalid_gateway_response',
      'Operation "$op" returned unexpected non-object result payload.',
    );
  }

  T _parseResult<T>(
    Object? result,
    String op,
    T Function(Map<Object?, Object?>) parser,
  ) {
    final map = _expectObjectResult(result, op);
    try {
      return parser(map);
    } on FormatException catch (err) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Failed to parse "$op" result: ${err.message}',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Host Control Plane (`plane: "control"`)
  // ---------------------------------------------------------------------------

  @override
  Future<KeyringVaultStatus> vaultStatus() async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'vault.status',
      payload: const <String, Object?>{},
    );
    return _parseResult(res, 'vault.status', KeyringVaultStatus.fromJson);
  }

  @override
  Future<List<KeyringConnectorSummary>> listConnectors() async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.list',
      payload: const <String, Object?>{},
    );
    final map = _expectObjectResult(res, 'connector.list');
    final rawList = map['connectors'];
    if (rawList is! List<Object?>) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'connector.list result missing "connectors" array.',
      );
    }
    try {
      return rawList
          .map(
            (item) => item is Map<Object?, Object?>
                ? KeyringConnectorSummary.fromJson(item)
                : throw const FormatException(
                    'Expected object in connectors[]',
                  ),
          )
          .toList(growable: false);
    } on FormatException catch (err) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Failed to parse connector.list: ${err.message}',
      );
    }
  }

  @override
  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  ) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.upsert',
      payload: request.toJson(),
    );
    return _parseResult(
      res,
      'connector.upsert',
      KeyringUpsertConnectorResult.fromJson,
    );
  }

  @override
  Future<KeyringDeleteConnectorResult> deleteConnector(
    String connectorId,
  ) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.delete',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.delete',
      KeyringDeleteConnectorResult.fromJson,
    );
  }

  @override
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.set_policy',
      payload: <String, Object?>{
        'connectorId': connectorId,
        'policy': policy.wireValue,
      },
    );
    return _parseResult(
      res,
      'connector.set_policy',
      KeyringConnectorSummary.fromJson,
    );
  }

  @override
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.set_api_key',
      payload: <String, Object?>{
        'connectorId': connectorId,
        'apiKey': apiKey,
      },
    );
    return _parseResult(
      res,
      'connector.set_api_key',
      KeyringConnectorSummary.fromJson,
    );
  }

  @override
  Future<KeyringOAuthStartResult> startOAuth(String connectorId) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.start_oauth',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.start_oauth',
      KeyringOAuthStartResult.fromJson,
    );
  }

  @override
  Future<KeyringOAuthStatusResult> oauthStatus(String state) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.oauth_status',
      payload: <String, Object?>{'state': state},
    );
    return _parseResult(
      res,
      'connector.oauth_status',
      KeyringOAuthStatusResult.fromJson,
    );
  }

  @override
  Future<KeyringConnectorSummary> completeOAuthCallback({
    required String state,
    required String code,
    String? iss,
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.complete_oauth_callback',
      payload: <String, Object?>{
        'state': state,
        'code': code,
        if (iss != null && iss.isNotEmpty) 'iss': iss,
      },
    );
    return _parseResult(
      res,
      'connector.complete_oauth_callback',
      KeyringConnectorSummary.fromJson,
    );
  }

  @override
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.revoke',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.revoke',
      KeyringRevokeOutcome.fromJson,
    );
  }

  @override
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.sync_catalog',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.sync_catalog',
      KeyringSyncCatalogResult.fromJson,
    );
  }

  @override
  Future<String> issueApprovalToken(String bindingDigest) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'approval.issue',
      payload: <String, Object?>{'bindingDigest': bindingDigest},
    );
    final map = _expectObjectResult(res, 'approval.issue');
    final token = map['approvalToken'];
    if (token is! String || token.trim().isEmpty) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'approval.issue result missing non-empty "approvalToken".',
      );
    }
    return token;
  }

  // ---------------------------------------------------------------------------
  // Agent Data Plane (`plane: "data"`)
  // ---------------------------------------------------------------------------

  @override
  Future<KeyringSearchToolsResult> searchExternalTools(
    KeyringSearchToolsRequest request,
  ) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.data,
      op: 'external_mcp.search',
      payload: request.toJson(),
    );
    return _parseResult(
      res,
      'external_mcp.search',
      KeyringSearchToolsResult.fromJson,
    );
  }

  @override
  Future<KeyringCallToolOutcome> callExternalTool({
    required KeyringCallerContext caller,
    required String connectorId,
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.data,
      op: 'external_mcp.call',
      payload: <String, Object?>{
        'caller': caller.toJson(),
        'connectorId': connectorId,
        'toolName': toolName,
        'arguments': arguments,
      },
    );
    return _parseResult(
      res,
      'external_mcp.call',
      KeyringCallToolOutcome.fromJson,
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_isAndroid) return;
    try {
      await channel.invokeMethod<void>('dispose');
    } on MissingPluginException {
      // No native engine attached (e.g. unit test).
    } on PlatformException {
      // Best-effort teardown.
    }
  }
}
