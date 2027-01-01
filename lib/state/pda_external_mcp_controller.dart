import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_keyring_channel.dart';

/// Default interval between Control Plane `connector.oauth_status` polls while
/// an interactive browser OAuth 2.1 transaction is pending.
const Duration kDefaultPdaOAuthPollInterval = Duration(seconds: 2);

/// Hard upper bound for active mobile OAuth 2.1 status polling (aligned with
/// `KeyringConfig::oauth_callback_timeout` in `polyglot-keyring`).
const Duration kDefaultPdaOAuthPollTimeout = Duration(minutes: 5);

/// Maximum wait duration for an interactive mobile external MCP approval prompt
/// before automatically denying the request.
const Duration kDefaultPdaExternalMcpApprovalTimeout = Duration(minutes: 5);

/// Pending interactive external MCP tool approval prompt on Mobile (`PLG-9`).
@immutable
final class PendingPdaExternalMcpApproval {
  const PendingPdaExternalMcpApproval({
    required this.id,
    required this.challenge,
    required this.createdAt,
    this.callerSessionId,
  });

  final String id;
  final KeyringApprovalChallenge challenge;
  final String? callerSessionId;
  final DateTime createdAt;
}

/// Pending interactive confirmation prompt for `polyglot_external_mcp_configure`
/// on Mobile (`PLG-9` Plan A).
@immutable
final class PendingPdaExternalMcpConfigureApproval {
  const PendingPdaExternalMcpConfigureApproval({
    required this.id,
    required this.challenge,
    required this.createdAt,
    this.callerSessionId,
  });

  final String id;
  final KeyringConfigureApprovalChallenge challenge;
  final String? callerSessionId;
  final DateTime createdAt;
}

/// Parsed fields from either a pasted OAuth callback URL or raw code string.
@immutable
final class ParsedOAuthCallbackInput {
  const ParsedOAuthCallbackInput({
    required this.code,
    this.state,
    this.iss,
  });

  final String code;
  final String? state;
  final String? iss;
}

/// Lightweight widget-free state controller managing Mobile's local
/// `polyglot-keyring` vault status, external MCP connectors, bounded OAuth 2.1
/// polling + manual callback fallback, and `ExternalMcpGatewayDispatcher`
/// (`PLG-9`).
final class PdaExternalMcpController extends ChangeNotifier {
  PdaExternalMcpController({
    KeyringGatewayClient? client,
    Future<bool> Function(String url)? openAuthorizeUrl,
    this.approvalHandler,
    this.configureApprovalHandler,
    this.oauthPollInterval = kDefaultPdaOAuthPollInterval,
    this.oauthPollTimeout = kDefaultPdaOAuthPollTimeout,
    this.approvalTimeout = kDefaultPdaExternalMcpApprovalTimeout,
    DateTime Function()? clock,
  }) : _ownsClient = client == null,
       _client = client ?? MethodChannelKeyringClient(),
       _clock = clock ?? DateTime.now {
    _openAuthorizeUrl =
        openAuthorizeUrl ??
        ((String url) {
          final current = _client;
          if (current is MethodChannelKeyringClient) {
            return current.openAuthorizeUrl(url);
          }
          return Future<bool>.value(false);
        });
    _dispatcher = ExternalMcpGatewayDispatcher(
      dataClient: _client,
      controlClient: _client,
      onConfigured: () => refresh(),
    );
  }

  final bool _ownsClient;
  final KeyringGatewayClient _client;
  late final Future<bool> Function(String url) _openAuthorizeUrl;
  late final ExternalMcpGatewayDispatcher _dispatcher;
  final DateTime Function() _clock;

  /// Optional interactive approval callback (e.g. host modal or test hook).
  /// When `null` and no interactive approval listener is attached, Data Plane
  /// calls return structured `approval_required` JSON guidance immediately.
  final Future<bool> Function(PendingPdaExternalMcpApproval request)?
  approvalHandler;

  /// Optional interactive confirmation callback for challenged
  /// `polyglot_external_mcp_configure` requests (Plan A). When `null` and no
  /// listener is attached to [pendingConfigureApprovals], challenged writes
  /// fail closed with `403 approval_required`.
  final Future<bool> Function(PendingPdaExternalMcpConfigureApproval request)?
  configureApprovalHandler;

  final Duration oauthPollInterval;
  final Duration oauthPollTimeout;
  final Duration approvalTimeout;

  final ValueNotifier<List<PendingPdaExternalMcpApproval>> _pendingApprovals =
      ValueNotifier<List<PendingPdaExternalMcpApproval>>(
        const <PendingPdaExternalMcpApproval>[],
      );
  final Map<String, Completer<bool>> _approvalCompleters =
      <String, Completer<bool>>{};
  final ValueNotifier<List<PendingPdaExternalMcpConfigureApproval>>
  _pendingConfigureApprovals =
      ValueNotifier<List<PendingPdaExternalMcpConfigureApproval>>(
        const <PendingPdaExternalMcpConfigureApproval>[],
      );
  final Map<String, Completer<bool>> _configureApprovalCompleters =
      <String, Completer<bool>>{};
  int _approvalSeq = 0;

  KeyringVaultStatus? _vaultStatus;
  List<KeyringConnectorSummary> _connectors = const <KeyringConnectorSummary>[];
  bool _isLoading = false;
  String? _busyConnectorId;
  String? _lastError;
  String? _statusNotice;
  bool _hasLoadedOnce = false;
  bool _disposed = false;

  // Active OAuth 2.1 transaction state (chained one-shot Timer; never overlaps).
  String? _activeOAuthState;
  String? _activeOAuthConnectorId;
  String? _activeOAuthConnectorName;
  String? _activeOAuthAuthorizeUrl;
  Timer? _oauthPollTimer;
  DateTime? _oauthDeadline;

  ExternalMcpGatewayDispatcher get dispatcher => _dispatcher;
  KeyringVaultStatus? get vaultStatus => _vaultStatus;
  bool get isVaultAvailable => _vaultStatus != null;
  List<KeyringConnectorSummary> get connectors => _connectors;
  bool get isLoading => _isLoading;
  String? get busyConnectorId => _busyConnectorId;
  String? get lastError => _lastError;
  String? get statusNotice => _statusNotice;
  bool get hasLoadedOnce => _hasLoadedOnce;

  bool get hasActiveOAuth => _activeOAuthState != null;
  String? get activeOAuthState => _activeOAuthState;
  String? get activeOAuthConnectorId => _activeOAuthConnectorId;
  String? get activeOAuthConnectorName => _activeOAuthConnectorName;
  String? get activeOAuthAuthorizeUrl => _activeOAuthAuthorizeUrl;

  ValueListenable<List<PendingPdaExternalMcpApproval>> get pendingApprovals =>
      _pendingApprovals;

  ValueListenable<List<PendingPdaExternalMcpConfigureApproval>>
  get pendingConfigureApprovals => _pendingConfigureApprovals;

  /// True when an interactive approval handler (or UI subscriber) can answer
  /// `approval_required` challenges synchronously.
  bool get hasInteractiveApprovalHandler =>
      approvalHandler != null || _pendingApprovals.hasListeners;

  /// True when an interactive confirmation handler (or UI subscriber) can
  /// answer `polyglot_external_mcp_configure` Plan A challenges synchronously.
  bool get hasInteractiveConfigureApprovalHandler =>
      configureApprovalHandler != null ||
      _pendingConfigureApprovals.hasListeners;

  /// Parses either a pasted OAuth redirect URL (`?code=...&state=...&iss=...`)
  /// or a raw authorization code string for manual callback submission.
  static ParsedOAuthCallbackInput? parseManualOAuthInput(
    String rawInput, {
    String? fallbackState,
  }) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains('://') && trimmed.contains('?')) {
      final uri = Uri.tryParse(trimmed);
      final code = uri?.queryParameters['code']?.trim() ?? '';
      if (code.isNotEmpty) {
        final state = uri?.queryParameters['state']?.trim();
        final iss = uri?.queryParameters['iss']?.trim();
        return ParsedOAuthCallbackInput(
          code: code,
          state: (state != null && state.isNotEmpty) ? state : fallbackState,
          iss: (iss != null && iss.isNotEmpty) ? iss : null,
        );
      }
    }
    return ParsedOAuthCallbackInput(
      code: trimmed,
      state: fallbackState,
    );
  }

  /// Requests host user approval for an external MCP write/destructive call.
  Future<bool> requestApproval({
    required KeyringApprovalChallenge challenge,
    String? callerSessionId,
  }) async {
    if (_disposed) return false;
    _approvalSeq++;
    final id = 'pda-ext-mcp-approval-$_approvalSeq';
    final pending = PendingPdaExternalMcpApproval(
      id: id,
      challenge: challenge,
      callerSessionId: callerSessionId,
      createdAt: _clock().toUtc(),
    );

    if (approvalHandler != null) {
      return approvalHandler!(pending);
    }

    if (!_pendingApprovals.hasListeners) {
      return false;
    }

    final completer = Completer<bool>();
    _approvalCompleters[id] = completer;
    _pendingApprovals.value = List<PendingPdaExternalMcpApproval>.unmodifiable(
      <PendingPdaExternalMcpApproval>[..._pendingApprovals.value, pending],
    );

    try {
      return await completer.future.timeout(
        approvalTimeout,
        onTimeout: () {
          resolveApproval(id, false);
          return false;
        },
      );
    } catch (_) {
      resolveApproval(id, false);
      return false;
    }
  }

  /// Resolves a pending interactive approval card by [approvalId].
  void resolveApproval(String approvalId, bool approved) {
    final completer = _approvalCompleters.remove(approvalId);
    _pendingApprovals.value = List<PendingPdaExternalMcpApproval>.unmodifiable(
      _pendingApprovals.value.where((item) => item.id != approvalId),
    );
    if (completer != null && !completer.isCompleted) {
      completer.complete(approved);
    }
  }

  /// Requests host user confirmation for a challenged
  /// `polyglot_external_mcp_configure` call (`PLG-9` Plan A).
  Future<bool> requestConfigureApproval({
    required KeyringConfigureApprovalChallenge challenge,
    String? callerSessionId,
  }) async {
    if (_disposed) return false;
    _approvalSeq++;
    final id = 'pda-ext-mcp-configure-$_approvalSeq';
    final pending = PendingPdaExternalMcpConfigureApproval(
      id: id,
      challenge: challenge,
      callerSessionId: callerSessionId,
      createdAt: _clock().toUtc(),
    );

    if (configureApprovalHandler != null) {
      return configureApprovalHandler!(pending);
    }

    if (!_pendingConfigureApprovals.hasListeners) {
      return false;
    }

    final completer = Completer<bool>();
    _configureApprovalCompleters[id] = completer;
    _pendingConfigureApprovals.value =
        List<PendingPdaExternalMcpConfigureApproval>.unmodifiable(
          <PendingPdaExternalMcpConfigureApproval>[
            ..._pendingConfigureApprovals.value,
            pending,
          ],
        );

    try {
      return await completer.future.timeout(
        approvalTimeout,
        onTimeout: () {
          resolveConfigureApproval(id, false);
          return false;
        },
      );
    } catch (_) {
      resolveConfigureApproval(id, false);
      return false;
    }
  }

  /// Resolves a pending interactive configure approval card by [approvalId].
  void resolveConfigureApproval(String approvalId, bool approved) {
    final completer = _configureApprovalCompleters.remove(approvalId);
    _pendingConfigureApprovals.value =
        List<PendingPdaExternalMcpConfigureApproval>.unmodifiable(
          _pendingConfigureApprovals.value.where(
            (item) => item.id != approvalId,
          ),
        );
    if (completer != null && !completer.isCompleted) {
      completer.complete(approved);
    }
  }

  void clearNotice() {
    if (_statusNotice == null && _lastError == null) return;
    _statusNotice = null;
    _lastError = null;
    _notifyIfAlive();
  }

  /// Refreshes vault backend health and configured connectors from Control Plane.
  Future<void> refresh({bool clearMessages = false}) async {
    if (_disposed) return;
    _isLoading = true;
    if (clearMessages) {
      _lastError = null;
      _statusNotice = null;
    }
    _notifyIfAlive();
    try {
      final status = await _client.vaultStatus();
      final list = await _client.listConnectors();
      if (_disposed) return;
      _vaultStatus = status;
      _connectors = List<KeyringConnectorSummary>.unmodifiable(list);
      _lastError = null;
    } catch (error) {
      if (_disposed) return;
      if (error is KeyringGatewayException &&
          error.code == 'vault_unavailable') {
        _vaultStatus = null;
        _connectors = const <KeyringConnectorSummary>[];
      }
      _lastError = formatSafeError(error);
    } finally {
      if (!_disposed) {
        _hasLoadedOnce = true;
        _isLoading = false;
        _notifyIfAlive();
      }
    }
  }

  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) async {
    return _runConnectorAction(connectorId, () async {
      final updated = await _client.setPolicy(
        connectorId: connectorId,
        policy: policy,
      );
      final label = policy == KeyringPermissionPolicy.readOnly
          ? 'Read Only'
          : 'Standard';
      _statusNotice = 'Updated "${updated.config.name}" policy to $label.';
      _lastError = null;
      await refresh();
      return updated;
    });
  }

  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) async {
    return _runConnectorAction(connectorId, () async {
      final updated = await _client.setApiKey(
        connectorId: connectorId,
        apiKey: apiKey,
      );
      _statusNotice = 'Encrypted API key stored for "${updated.config.name}".';
      _lastError = null;
      await refresh();
      return updated;
    });
  }

  /// Starts an interactive OAuth 2.1 browser authorization flow with bounded
  /// 5-minute polling (`oauth_status`) and manual callback fallback support.
  Future<KeyringOAuthStartResult> startOAuth(
    String connectorId, {
    String? connectorName,
  }) async {
    cancelOAuthPolling(silent: true);
    return _runConnectorAction(connectorId, () async {
      final started = await _client.startOAuth(connectorId);
      if (_disposed) return started;

      var opened = false;
      try {
        opened = await _openAuthorizeUrl(started.authorizeUrl);
      } catch (_) {
        opened = false;
      }
      if (_disposed) return started;

      final label = connectorName ?? connectorId;
      _activeOAuthState = started.state;
      _activeOAuthConnectorId = connectorId;
      _activeOAuthConnectorName = label;
      _activeOAuthAuthorizeUrl = started.authorizeUrl;
      _oauthDeadline = _clock().add(oauthPollTimeout);
      _lastError = null;
      _statusNotice = opened
          ? 'Browser opened for "$label". Finish sign-in or paste the callback code manually.'
          : 'Could not launch browser automatically for "$label". Open the link or paste the callback code manually.';
      _notifyIfAlive();
      _scheduleNextOAuthCheck(started.state);
      return started;
    });
  }

  /// Submits a manual OAuth callback (`code`, optional `state`, optional `iss`)
  /// when Android loopback redirect could not reach the app automatically.
  Future<KeyringConnectorSummary> completeManualOAuthCallback({
    required String code,
    String? state,
    String? iss,
  }) async {
    final trimmedCode = code.trim();
    final effectiveState = (state?.trim().isNotEmpty == true)
        ? state!.trim()
        : (_activeOAuthState ?? '');
    if (trimmedCode.isEmpty || effectiveState.isEmpty) {
      throw KeyringGatewayException.coded(
        'invalid_request',
        'Both authorization code and OAuth state are required.',
      );
    }
    final targetConnectorId = _activeOAuthConnectorId;
    final targetConnectorName = _activeOAuthConnectorName;

    _busyConnectorId = targetConnectorId;
    _lastError = null;
    _notifyIfAlive();
    try {
      final summary = await _client.completeOAuthCallback(
        state: effectiveState,
        code: trimmedCode,
        iss: (iss?.trim().isNotEmpty == true) ? iss!.trim() : null,
      );
      if (_disposed) return summary;
      cancelOAuthPolling(silent: true);
      final label = targetConnectorName ?? summary.config.name;
      try {
        final synced = await _client.syncCatalog(summary.config.id);
        if (!_disposed) {
          _statusNotice =
              'Authorized "$label" and synced ${synced.toolCount} tools.';
        }
      } catch (syncErr) {
        if (!_disposed) {
          _statusNotice =
              'Authorized "$label", but tool sync failed: ${formatSafeError(syncErr)}';
        }
      }
      await refresh();
      return summary;
    } catch (error) {
      if (!_disposed) {
        _lastError = formatSafeError(error);
        _notifyIfAlive();
      }
      rethrow;
    } finally {
      if (!_disposed) {
        _busyConnectorId = null;
        _notifyIfAlive();
      }
    }
  }

  void cancelOAuthPolling({bool silent = false}) {
    _oauthPollTimer?.cancel();
    _oauthPollTimer = null;
    _activeOAuthState = null;
    _activeOAuthConnectorId = null;
    _activeOAuthConnectorName = null;
    _activeOAuthAuthorizeUrl = null;
    _oauthDeadline = null;
    if (!silent && !_disposed) {
      _statusNotice = 'OAuth authorization polling cancelled.';
      _notifyIfAlive();
    }
  }

  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) async {
    return _runConnectorAction(connectorId, () async {
      final synced = await _client.syncCatalog(connectorId);
      _statusNotice = 'Synced ${synced.toolCount} tools for "$connectorId".';
      _lastError = null;
      await refresh();
      return synced;
    });
  }

  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) async {
    return _runConnectorAction(connectorId, () async {
      final outcome = await _client.revokeConnector(connectorId);
      final localPart = outcome.localCleared
          ? 'Local credentials cleared'
          : 'Local credentials unchanged';
      final remotePart = outcome.remoteRevoked
          ? 'Remote RFC 7009 revoked'
          : 'Remote not revoked${outcome.remoteNote != null ? ' (${outcome.remoteNote})' : ''}';
      _statusNotice = '"$connectorId": $localPart · $remotePart.';
      _lastError = null;
      await refresh();
      return outcome;
    });
  }

  Future<KeyringDeleteConnectorResult> deleteConnector(
    String connectorId,
  ) async {
    if (_activeOAuthConnectorId == connectorId) {
      cancelOAuthPolling(silent: true);
    }
    return _runConnectorAction(connectorId, () async {
      final result = await _client.deleteConnector(connectorId);
      final remoteNote = result.remoteRevoked
          ? 'Remote credentials revoked.'
          : (result.remoteNote != null
                ? 'Remote note: ${result.remoteNote}'
                : 'Local connector removed.');
      _statusNotice = 'Deleted "$connectorId". $remoteNote';
      _lastError = null;
      await refresh();
      return result;
    });
  }

  void _scheduleNextOAuthCheck(String expectedState) {
    _oauthPollTimer?.cancel();
    if (_disposed || _activeOAuthState != expectedState) return;
    _oauthPollTimer = Timer(
      oauthPollInterval,
      () => unawaited(_pollOAuthStatus(expectedState)),
    );
  }

  Future<void> _pollOAuthStatus(String expectedState) async {
    final connectorId = _activeOAuthConnectorId;
    final connectorName = _activeOAuthConnectorName;
    if (_disposed || _activeOAuthState != expectedState || connectorId == null) {
      return;
    }
    final deadline = _oauthDeadline;
    if (deadline != null && _clock().isAfter(deadline)) {
      cancelOAuthPolling(silent: true);
      _lastError =
          'OAuth authorization for "${connectorName ?? connectorId}" timed out after 5 minutes.';
      _notifyIfAlive();
      return;
    }

    try {
      final statusRes = await _client.oauthStatus(expectedState);
      if (_disposed || _activeOAuthState != expectedState) return;
      switch (statusRes.status) {
        case KeyringOAuthFlowStatus.pending:
          _scheduleNextOAuthCheck(expectedState);
        case KeyringOAuthFlowStatus.completed:
          cancelOAuthPolling(silent: true);
          try {
            final synced = await _client.syncCatalog(connectorId);
            if (!_disposed) {
              _statusNotice =
                  'Authorized "${connectorName ?? connectorId}" and synced ${synced.toolCount} tools.';
              _lastError = null;
            }
          } catch (syncErr) {
            if (!_disposed) {
              _statusNotice =
                  'Authorized "${connectorName ?? connectorId}", but tool sync failed: ${formatSafeError(syncErr)}';
            }
          }
          await refresh();
        case KeyringOAuthFlowStatus.failed:
          cancelOAuthPolling(silent: true);
          final detail = statusRes.error?.message ?? 'authorization failed';
          _lastError =
              'OAuth failed for "${connectorName ?? connectorId}": $detail';
          _notifyIfAlive();
      }
    } catch (error) {
      if (_disposed || _activeOAuthState != expectedState) return;
      cancelOAuthPolling(silent: true);
      _lastError = formatSafeError(error);
      _notifyIfAlive();
    }
  }

  Future<T> _runConnectorAction<T>(
    String connectorId,
    Future<T> Function() action,
  ) async {
    _busyConnectorId = connectorId;
    _lastError = null;
    _notifyIfAlive();
    try {
      return await action();
    } catch (error) {
      if (!_disposed) {
        _lastError = formatSafeError(error);
        _notifyIfAlive();
      }
      rethrow;
    } finally {
      if (!_disposed) {
        _busyConnectorId = null;
        _notifyIfAlive();
      }
    }
  }

  static String formatSafeError(Object error) {
    if (error is KeyringGatewayException) {
      return '${error.code}: ${error.message}';
    }
    return error.toString();
  }

  void _notifyIfAlive() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _oauthPollTimer?.cancel();
    _oauthPollTimer = null;
    final pending = Map<String, Completer<bool>>.of(_approvalCompleters);
    _approvalCompleters.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    }
    _pendingApprovals.value = const <PendingPdaExternalMcpApproval>[];
    _pendingApprovals.dispose();
    final pendingConfigure = Map<String, Completer<bool>>.of(
      _configureApprovalCompleters,
    );
    _configureApprovalCompleters.clear();
    for (final completer in pendingConfigure.values) {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    }
    _pendingConfigureApprovals.value =
        const <PendingPdaExternalMcpConfigureApproval>[];
    _pendingConfigureApprovals.dispose();
    if (_ownsClient) {
      unawaited(_client.close());
    }
    super.dispose();
  }
}
