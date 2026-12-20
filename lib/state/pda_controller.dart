import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_session_mirror.dart';
import 'pda_settings_store.dart';

/// Top-level application state coordinator for Polyglot PDA Stage 1 (ADR 0011).
///
/// Connects [HubClientTransport] (pure-Dart WebSocket + REST Relay client),
/// [PdaSessionMirrorStore] (sequenced session mirrors & approvals), and
/// [PdaSettingsStore] (persisted pairing credentials & Aerospace theme prefs).
final class PdaController extends ChangeNotifier {
  PdaController({
    PdaSettingsStore? settingsStore,
    HubRelayClient? relayClient,
    LocalAcpdService? localAcpdService,
    bool autoReconnect = true,
    bool enableLocalAcpd = true,
  }) : _settingsStore = settingsStore ?? FilePdaSettingsStore() {
    if (enableLocalAcpd) {
      _localAcpd =
          localAcpdService ??
          LocalAcpdService(
            onChanged: _notifyIfAlive,
            onEnvelope: _handleEnvelope,
          );
    }
    _mirrors = PdaSessionMirrorStore(
      findKnownSessionHeader: (nodeId, sessionId) =>
          _transport.findKnownSessionHeader(nodeId, sessionId),
      onRequestResync: (nodeId, sessionId, fromSeq) {
        if (_transport.isConnected) {
          _transport.subscribeRemoteSession(
            nodeId,
            sessionId,
            fromSeq: fromSeq > 0 ? fromSeq : null,
          );
        }
      },
      onChanged: _notifyIfAlive,
    );
    _transport = HubClientTransport(
      client: relayClient,
      autoReconnect: autoReconnect,
      configProvider: _currentConnectionConfig,
      shouldReconnect: () => _settings.isPaired && !_disposed,
      onStateChanged: _notifyIfAlive,
      onSubscribeUpToDate: _mirrors.handleSubscribeUpToDate,
      onNodeInventorySessions: _mirrors.syncHeadersFromInventory,
      onTeardown: ({required preserveMirrors}) {
        if (!preserveMirrors) {
          _mirrors.clear();
        }
      },
      onUnexpectedDisconnect: () {
        _mirrors.beginReconnectResyncAll();
      },
      onAfterConnectedRefresh: ({
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        if (!isAutoReconnect && !preserveMirrors) return;
        for (final target in _mirrors.resubscribeTargets()) {
          if (_transport.isConnected) {
            _transport.subscribeRemoteSession(
              target.nodeId,
              target.sessionId,
              fromSeq: target.fromSeq,
            );
          }
        }
      },
      onUnhandledEnvelope: _handleEnvelope,
    );
  }

  final PdaSettingsStore _settingsStore;
  LocalAcpdService? _localAcpd;
  late final HubClientTransport _transport;
  late final PdaSessionMirrorStore _mirrors;

  PdaSettings _settings = const PdaSettings();
  List<HubNodeInfo>? _nodesOverride;
  bool _initialized = false;
  bool _pairingInFlight = false;
  bool _healthCheckInFlight = false;
  bool _disposed = false;
  String? _actionError;

  PdaSettings get settings => _settings;
  bool get initialized => _initialized;
  bool get isPaired => _settings.isPaired;
  bool get pairingInFlight => _pairingInFlight;
  bool get healthCheckInFlight => _healthCheckInFlight;
  String? get actionError => _actionError;

  HubRelayConnectionState get connectionState => _transport.connectionState;
  bool get isConnected => _transport.isConnected;
  String? get connectionError => _transport.lastError;
  HubHealthInfo? get lastHealth => _transport.lastHealth;
  List<HubNodeInfo> get nodes {
    final override = _nodesOverride;
    if (override != null) return override;
    final remote = _transport.allNodes;
    final local = _localAcpd?.localNode;
    if (local == null) return remote;
    return <HubNodeInfo>[...remote, local];
  }

  HubNodeInfo? get localNode => _localAcpd?.localNode;
  LocalRuntimeDiagnostics get localDiagnostics =>
      _localAcpd?.diagnostics ?? const LocalRuntimeDiagnostics();
  PdaSessionMirrorStore get mirrorStore => _mirrors;

  Future<void> runLocalExecProbe() async {
    await _localAcpd?.runFilesDirExecProbe();
  }

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrors.mirrorFor(nodeId, sessionId);

  HubNodeInfo? nodeById(String nodeId) {
    final override = _nodesOverride;
    if (override != null) {
      for (final node in override) {
        if (node.nodeId == nodeId) return node;
      }
      return null;
    }
    final local = _localAcpd?.localNode;
    if (local != null && local.nodeId == nodeId) return local;
    return _transport.nodeById(nodeId);
  }

  /// Replaces the visible node inventory in deterministic widget tests and
  /// notifies listeners (simulating `node.inventory` / heartbeat updates).
  @visibleForTesting
  void setNodesForTesting(List<HubNodeInfo>? nodes) {
    _nodesOverride = nodes == null ? null : List<HubNodeInfo>.unmodifiable(nodes);
    _notifyIfAlive();
  }

  int get totalPendingApprovals {
    var count = 0;
    for (final node in nodes) {
      count += node.pendingApprovalCount;
    }
    return count;
  }

  HubClientConnectionConfig? _currentConnectionConfig() {
    if (!_settings.isPaired) return null;
    return HubClientConnectionConfig(
      serverUrl: _settings.serverUrl,
      token: _settings.token,
      localDeviceName: _settings.deviceName,
      registerAsNode: false,
    );
  }

  /// Loads persisted settings and initiates the Relay Hub connection when
  /// already paired.
  Future<void> init({bool autoConnect = true}) async {
    if (_initialized) return;
    _settings = await _settingsStore.load();
    _initialized = true;
    _notifyIfAlive();
    if (_localAcpd != null) {
      unawaited(_localAcpd!.init());
    }
    if (autoConnect && _settings.isPaired) {
      unawaited(connect());
    }
  }

  /// Checks `/v1/health` against [serverUrl] prior to pairing.
  Future<HubHealthInfo?> testHubHealth(String serverUrl) async {
    _actionError = null;
    _healthCheckInFlight = true;
    _notifyIfAlive();
    try {
      return await _transport.testConnection(serverUrl);
    } on HubRelayException catch (err) {
      _actionError = err.message;
      return null;
    } catch (err) {
      _actionError = err.toString();
      return null;
    } finally {
      _healthCheckInFlight = false;
      _notifyIfAlive();
    }
  }

  /// Redeems a short-lived pairing code (`role: 'client'`), persists the
  /// issued bearer token, and opens the authenticated Relay WebSocket.
  Future<bool> pairAndConnect({
    required String serverUrl,
    required String pairingCode,
    required String deviceName,
  }) async {
    _actionError = null;
    _pairingInFlight = true;
    _notifyIfAlive();
    try {
      final normalizedUri = parseHubBaseUri(serverUrl);
      final cleanName = deviceName.trim().isEmpty
          ? 'Polyglot PDA'
          : deviceName.trim();
      final response = await _transport.pairWithCode(
        serverUrl: normalizedUri.toString(),
        pairingCode: pairingCode.trim(),
        deviceName: cleanName,
        role: 'client',
      );
      _settings = _settings.copyWith(
        serverUrl: normalizedUri.toString(),
        token: response.token,
        deviceId: response.deviceId,
        deviceName: response.deviceName.isNotEmpty
            ? response.deviceName
            : cleanName,
      );
      await _settingsStore.save(_settings);
      await _transport.connect(config: _currentConnectionConfig());
      return true;
    } on HubRelayException catch (err) {
      _actionError = err.message;
      return false;
    } catch (err) {
      _actionError = err.toString();
      return false;
    } finally {
      _pairingInFlight = false;
      _notifyIfAlive();
    }
  }

  Future<void> connect({bool preserveMirrors = true}) async {
    _actionError = null;
    await _transport.connect(
      config: _currentConnectionConfig(),
      preserveMirrors: preserveMirrors,
    );
  }

  Future<void> disconnect() async {
    await _transport.disconnect(clearError: true);
  }

  /// Clears stored pairing credentials and disconnects cleanly.
  Future<void> unpair() async {
    await _transport.disconnect(clearError: true, clearConfig: true);
    _transport.clearLastHealth();
    _mirrors.clear();
    _settings = _settings.clearPairing();
    _actionError = null;
    await _settingsStore.save(_settings);
    _notifyIfAlive();
  }

  Future<void> refreshNodes() async {
    await _transport.refreshNodes(config: _currentConnectionConfig());
  }

  /// Subscribes to live snapshots/deltas for `(nodeId, sessionId)`.
  void subscribeSession(
    String nodeId,
    String sessionId, {
    bool forceFullSnapshot = false,
  }) {
    final fromSeq = _mirrors.markSubscribed(nodeId, sessionId);
    if (_transport.isConnected) {
      _transport.subscribeRemoteSession(
        nodeId,
        sessionId,
        fromSeq: forceFullSnapshot ? null : fromSeq,
      );
    }
  }

  /// Forces a fresh `session.snapshot` (reconnecting first if offline).
  Future<void> forceResyncSession(String nodeId, String sessionId) async {
    if (!_transport.isConnected) {
      await connect(preserveMirrors: true);
    }
    subscribeSession(nodeId, sessionId, forceFullSnapshot: true);
  }

  /// Creates a new remote session on [nodeId] and immediately subscribes.
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
  }) async {
    final created = await _transport.createRemoteSession(
      nodeId: nodeId,
      agentId: agentId,
      projectId: projectId,
      workspacePath: workspacePath,
      title: title,
    );
    subscribeSession(nodeId, created.id);
    return created;
  }

  /// Dispatches a user prompt, `/compact`, or inline `!` / `!!` remote shell
  /// command to `(nodeId, sessionId)`.
  Future<void> sendMessage({
    required String nodeId,
    required String sessionId,
    required String rawInput,
  }) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return;

    if (trimmed == '/compact' || trimmed.startsWith('/compact ')) {
      final instructions = trimmed.length > '/compact'.length
          ? trimmed.substring('/compact'.length).trim()
          : null;
      await _transport.compactRemoteSession(
        nodeId: nodeId,
        sessionId: sessionId,
        instructions: instructions,
      );
      return;
    }

    if (trimmed.startsWith('!')) {
      final isPrivate = trimmed.startsWith('!!');
      final cmd = trimmed.substring(isPrivate ? 2 : 1).trim();
      if (cmd.isEmpty) return;
      final workspacePath =
          _mirrors.mirrorFor(nodeId, sessionId)?.header?.workspacePath;
      await _transport.runRemoteShellCommand(
        nodeId: nodeId,
        sessionId: sessionId,
        command: cmd,
        sharedWithAgent: !isPrivate,
        workspacePath:
            (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
      );
      return;
    }

    _transport.sendRemotePrompt(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: trimmed,
      senderDeviceName: _settings.deviceName,
    );
  }

  void cancelTurn(String nodeId, String sessionId) {
    _transport.cancelRemoteTurn(nodeId: nodeId, sessionId: sessionId);
  }

  /// Submits a remote approval decision, returning an error message if
  /// disconnected instead of throwing an uncaught exception.
  String? decideApproval({
    required HubRemoteApprovalRequest request,
    required HubApprovalOutcome outcome,
  }) {
    try {
      _transport.decideRemoteApproval(
        approvalId: request.approvalId,
        nodeId: request.nodeId,
        sessionId: request.sessionId,
        outcome: outcome,
      );
      return null;
    } on HubRelayException catch (err) {
      return err.message;
    } catch (err) {
      return err.toString();
    }
  }

  Future<void> setSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    await _transport.setRemoteSessionConfig(
      nodeId: nodeId,
      sessionId: sessionId,
      configId: configId,
      value: value,
    );
  }

  Future<void> loadOlderEntries(
    String nodeId,
    String sessionId, {
    int limit = 60,
  }) async {
    final cur = _mirrors.mirrorFor(nodeId, sessionId);
    if (cur == null || !cur.hasMoreBefore || cur.loadingMoreBefore) return;
    if (!_transport.isConnected) return;

    _mirrors.setLoadingMoreBefore(nodeId, sessionId, loading: true);
    try {
      final page = await _transport.fetchRemoteSessionEntriesPage(
        nodeId: nodeId,
        sessionId: sessionId,
        beforeSeq: cur.oldestSeq,
        limit: limit,
      );
      _mirrors.prependOlderPage(nodeId, sessionId, page);
    } catch (err) {
      _mirrors.setLoadingMoreBefore(
        nodeId,
        sessionId,
        loading: false,
        error: err.toString(),
      );
    }
  }

  Future<void> setThemeMode(String themeMode) async {
    if (_settings.themeMode == themeMode) return;
    _settings = _settings.copyWith(themeMode: themeMode);
    _notifyIfAlive();
    await _settingsStore.save(_settings);
  }

  Future<void> setAccentId(String accentId) async {
    if (_settings.accentId == accentId) return;
    _settings = _settings.copyWith(accentId: accentId);
    _notifyIfAlive();
    await _settingsStore.save(_settings);
  }

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifyIfAlive();
  }

  void _handleEnvelope(HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.sessionSnapshot:
        _mirrors.handleSessionSnapshot(env);
      case HubMessageType.sessionDelta:
        _mirrors.handleSessionDelta(env);
      case HubMessageType.approvalRequested:
      case HubMessageType.approvalRequestAlias:
        _mirrors.handleApprovalRequested(env);
      case HubMessageType.approvalResolved:
        _mirrors.handleApprovalResolved(env);
      default:
        break;
    }
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _localAcpd?.dispose();
    _transport.dispose();
    super.dispose();
  }
}
