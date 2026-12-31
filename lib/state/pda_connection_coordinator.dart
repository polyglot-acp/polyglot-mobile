import 'dart:async';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import '../knowledge/mobile_knowledge_service.dart';
import '../knowledge/mobile_knowledge_store.dart';
import 'local_acpd_service.dart';
import 'local_linux_container.dart';
import 'pda_diagnostics_log.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_self_updater.dart';
import 'pda_session_mirror.dart';
import 'pda_settings_store.dart';
import 'phone_use_service.dart';

/// Coordinates Relay Hub pairing/connection, on-device Local Mode & runtime
/// proxy operations, node inventory/visibility, knowledge tenant binding, and
/// app background/resume/transport-state lifecycle hooks.
final class PdaConnectionCoordinator {
  PdaConnectionCoordinator({
    required this._localAcpd,
    required this._mirrors,
    required this._knowledgeService,
    required this._ownsKnowledgeService,
    required this._knowledgeSupportDirProvider,
    required this._diagnosticsLog,
    required this._keepAlive,
    required this._phoneUse,
    required this._selfUpdater,
    required this._isDisposed,
    required this._getSettings,
    required this._replaceSettings,
    required this._saveSettings,
    required this._getLocalNodeIdentity,
    required this._isLocalNode,
    required this._getTransport,
    required this._resetRelayHostConnectionState,
    required this._sendRemoteSubscribe,
    required this._syncKeepAliveWorkload,
    required this._trackContainerInstall,
    required this._trackProviderAuth,
    required this._refreshRoomPack,
    required this._handleVoiceBackgrounded,
    required this._notifyNodesChanged,
    required this._notifySettingsChanged,
  });

  final LocalAcpdService? _localAcpd;
  final PdaSessionMirrorStore _mirrors;
  final MobileKnowledgeService _knowledgeService;
  final bool _ownsKnowledgeService;
  final Future<Directory> Function() _knowledgeSupportDirProvider;
  final PdaDiagnosticsLog _diagnosticsLog;
  final PdaKeepAliveCoordinator _keepAlive;
  final PhoneUseService _phoneUse;
  final PdaSelfUpdater _selfUpdater;
  final bool Function() _isDisposed;
  final PdaSettings Function() _getSettings;
  final void Function(PdaSettings next) _replaceSettings;
  final Future<void> Function([PdaSettings? next]) _saveSettings;
  final LocalNodeIdentity Function() _getLocalNodeIdentity;
  final bool Function(String nodeId) _isLocalNode;
  final HubClientTransport Function() _getTransport;
  final void Function({bool clearRoleError}) _resetRelayHostConnectionState;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    String? autoReason,
  })
  _sendRemoteSubscribe;
  final void Function() _syncKeepAliveWorkload;
  final Future<LocalLinuxContainerStatus> Function(
    Future<LocalLinuxContainerStatus> Function() action,
  )
  _trackContainerInstall;
  final Future<Map<String, Object?>> Function(
    String providerId,
    Future<Map<String, Object?>> Function() action,
  )
  _trackProviderAuth;
  final Future<bool> Function() _refreshRoomPack;
  final void Function() _handleVoiceBackgrounded;
  final void Function({bool includeSettings}) _notifyNodesChanged;
  final void Function() _notifySettingsChanged;

  List<HubNodeInfo>? nodesOverride;
  final Set<String> _knownOnlineRemoteNodeIds = <String>{};
  bool _localOnlyMode = false;
  bool _pairingInFlight = false;
  bool _healthCheckInFlight = false;
  String? _actionError;

  bool get localOnlyMode => _localOnlyMode;
  bool get pairingInFlight => _pairingInFlight;
  bool get healthCheckInFlight => _healthCheckInFlight;
  String? get actionError => _actionError;

  /// Returns true when the embedded on-device engine is loaded or injected and
  /// ready to operate offline in Local Mode without a Relay Hub.
  bool get canUseLocalMode =>
      _localAcpd != null &&
      (_localAcpd.isAvailable ||
          _localAcpd.diagnostics.ffiLoaded ||
          _localAcpd.localNode != null);

  static List<HubNodeInfo> _orderLocalFirst(List<HubNodeInfo> list) {
    if (list.length <= 1) return list;
    final locals = <HubNodeInfo>[];
    final remotes = <HubNodeInfo>[];
    for (final node in list) {
      if (node.kind.toLowerCase() == 'local' ||
          node.nodeId == kLocalPhoneNodeId) {
        locals.add(node);
      } else {
        remotes.add(node);
      }
    }
    if (locals.isEmpty) return list;
    return List<HubNodeInfo>.unmodifiable(<HubNodeInfo>[...locals, ...remotes]);
  }

  List<HubNodeInfo> get nodes {
    final override = nodesOverride;
    if (override != null) return _orderLocalFirst(override);
    final local = _localAcpd?.localNode;
    final identity = _getLocalNodeIdentity();
    final transport = _getTransport();
    final remote = local != null && identity.isPaired
        ? transport.remoteNodes(localNodeId: identity.pairedDeviceId)
        : transport.allNodes;
    if (local == null) return remote;
    return <HubNodeInfo>[local, ...remote];
  }

  HubNodeInfo? nodeById(String nodeId) {
    final override = nodesOverride;
    if (override != null) {
      for (final node in override) {
        if (node.nodeId == nodeId) return node;
      }
      if (_isLocalNode(nodeId)) {
        for (final node in override) {
          if (_isLocalNode(node.nodeId)) return node;
        }
      }
      return null;
    }
    final local = _localAcpd?.localNode;
    if (local != null && _isLocalNode(nodeId)) return local;
    return _getTransport().nodeById(nodeId);
  }

  /// Replaces the visible node inventory in deterministic widget tests and
  /// notifies listeners (simulating `node.inventory` / heartbeat updates).
  void setNodesForTesting(List<HubNodeInfo>? nodes) {
    nodesOverride = nodes == null ? null : List<HubNodeInfo>.unmodifiable(nodes);
    _notifyNodesChanged();
  }

  int get totalPendingApprovals {
    var count = 0;
    for (final node in nodes) {
      count += node.pendingApprovalCount;
    }
    return count;
  }

  /// Enters offline / on-device Local Mode directly without pairing to a
  /// remote Relay Hub.
  void enterLocalOnlyMode() {
    if (_localOnlyMode) return;
    _localOnlyMode = true;
    _notifyNodesChanged(includeSettings: true);
  }

  /// Exits Local Mode (returning unpaired users to the Relay Hub pairing screen).
  void exitLocalOnlyMode() {
    if (!_localOnlyMode) return;
    _localOnlyMode = false;
    _notifyNodesChanged(includeSettings: true);
  }

  Future<void> runLocalExecProbe() async {
    await _localAcpd?.runFilesDirExecProbe();
  }

  LocalRuntimeStatus refreshLocalRuntimeStatus() =>
      _localAcpd?.refreshRuntimeStatus() ?? const LocalRuntimeStatus();

  LocalLinuxContainerStatus refreshLocalLinuxContainerStatus() =>
      _localAcpd?.refreshLinuxContainerStatus() ??
      const LocalLinuxContainerStatus();

  void setProotDisableSeccomp(bool disabled) {
    _localAcpd?.setProotDisableSeccomp(disabled);
  }

  Future<LocalLinuxContainerStatus> installLocalLinuxContainer({
    String url = kDefaultUbuntuRootfsUrl,
    String? expectedSha256 = kDefaultUbuntuRootfsSha256,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    void Function(String line)? onLog,
  }) async {
    final local = requireLocalAcpd();
    return _trackContainerInstall(
      () => local.installLinuxContainer(
        url: url,
        expectedSha256: expectedSha256,
        onProgress: onProgress,
        onLog: onLog,
      ),
    );
  }

  Future<ProcessResult> selfTestLocalLinuxContainer() =>
      requireLocalAcpd().selfTestLinuxContainer();

  ProotLaunchSpec buildLocalLinuxContainerLaunchSpec({
    required List<String> command,
    String workingDirectory = '/workspace',
    bool? disableSeccomp,
  }) => requireLocalAcpd().buildLinuxContainerLaunchSpec(
    command: command,
    workingDirectory: workingDirectory,
    disableSeccomp: disableSeccomp,
  );

  LocalAcpdService requireLocalAcpd() {
    final local = _localAcpd;
    if (local == null || !local.isAvailable) {
      throw const HubRelayException(
        'On-device acpd-ffi engine is not available.',
        code: 'local_engine_unavailable',
      );
    }
    return local;
  }

  Future<void> upsertLocalProvider({
    required String id,
    required String name,
    String providerKind = 'custom',
    required String command,
    List<String> args = const <String>[],
    Map<String, String> env = const <String, String>{},
    List<String> fallbackSearchPaths = const <String>[],
  }) => requireLocalAcpd().upsertProvider(
    id: id,
    name: name,
    providerKind: providerKind,
    command: command,
    args: args,
    env: env,
    fallbackSearchPaths: fallbackSearchPaths,
  );

  Future<void> removeLocalProvider(String providerId) =>
      requireLocalAcpd().removeProvider(providerId);

  Future<Map<String, Object?>> probeLocalProvider(
    String providerId, {
    String? workingDirectory,
  }) => requireLocalAcpd().probeProvider(
    providerId,
    workingDirectory: workingDirectory,
  );

  Future<Map<String, Object?>> authenticateLocalProvider({
    required String providerId,
    required String methodId,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
  }) async {
    final local = requireLocalAcpd();
    return _trackProviderAuth(
      providerId,
      () => local.authenticateProvider(
        providerId: providerId,
        methodId: methodId,
        meta: meta,
        logoutFirst: logoutFirst,
      ),
    );
  }

  Future<void> cancelLocalProviderAuth(String providerId) =>
      requireLocalAcpd().cancelProviderAuth(providerId);

  Future<bool> submitLocalProviderAuthInput(String providerId, String input) =>
      requireLocalAcpd().submitProviderAuthInput(providerId, input);

  HubClientConnectionConfig? currentConnectionConfig() {
    final settings = _getSettings();
    if (!settings.isPaired) return null;
    return HubClientConnectionConfig(
      serverUrl: settings.serverUrl,
      token: settings.token,
      localNodeId: settings.deviceId,
      localDeviceName: settings.deviceName,
      registerAsNode: settings.shareAsRelayNode && _localAcpd != null,
    );
  }

  Future<void> configureKnowledgeTenant() async {
    if (!_ownsKnowledgeService) return;
    try {
      final supportDir = await _knowledgeSupportDirProvider();
      if (_isDisposed()) return;
      final settings = _getSettings();
      final scope = settings.isPaired
          ? KnowledgeTenantScope(
              hubServerUrl: settings.serverUrl,
              userId: settings.deviceId,
            )
          : const KnowledgeTenantScope();
      await _knowledgeService.configureTenant(
        storageRootDir: supportDir.path,
        tenant: scope,
      );
      if (!_isDisposed() && _getTransport().isConnected) {
        _knowledgeService.handleHubConnected();
      }
    } catch (_) {
      // Best-effort startup load; safe when path_provider is absent in tests.
    }
  }

  /// Checks `/v1/health` against [serverUrl] prior to pairing.
  Future<HubHealthInfo?> testHubHealth(String serverUrl) async {
    _actionError = null;
    _healthCheckInFlight = true;
    _notifySettingsChanged();
    try {
      return await _getTransport().testConnection(serverUrl);
    } on HubRelayException catch (err) {
      _actionError = err.message;
      return null;
    } catch (err) {
      _actionError = err.toString();
      return null;
    } finally {
      _healthCheckInFlight = false;
      _notifySettingsChanged();
    }
  }

  /// Redeems a short-lived pairing code (`role: 'dual'`), persists the
  /// issued bearer token, and opens the authenticated Relay WebSocket so this
  /// phone can act both as a remote controller and (when enabled in Settings)
  /// as a controllable Relay Node.
  Future<bool> pairAndConnect({
    required String serverUrl,
    required String pairingCode,
    required String deviceName,
  }) async {
    _actionError = null;
    _pairingInFlight = true;
    _notifySettingsChanged();
    try {
      final normalizedUri = parseHubBaseUri(serverUrl);
      final cleanName = deviceName.trim().isEmpty
          ? 'Polyglot PDA'
          : deviceName.trim();
      final transport = _getTransport();
      final response = await transport.pairWithCode(
        serverUrl: normalizedUri.toString(),
        pairingCode: pairingCode.trim(),
        deviceName: cleanName,
        role: 'dual',
      );
      final nextSettings = _getSettings().copyWith(
        serverUrl: normalizedUri.toString(),
        token: response.token,
        deviceId: response.deviceId,
        deviceName: response.deviceName.isNotEmpty
            ? response.deviceName
            : cleanName,
      );
      _replaceSettings(nextSettings);
      _resetRelayHostConnectionState(clearRoleError: true);
      _localOnlyMode = false;
      await _saveSettings();
      await configureKnowledgeTenant();
      _diagnosticsLog.info(
        'sync',
        'Paired device ${nextSettings.deviceId} (${nextSettings.deviceName}) with $normalizedUri as dual role',
      );
      await transport.connect(config: currentConnectionConfig());
      return true;
    } on HubRelayException catch (err) {
      _actionError = err.message;
      _diagnosticsLog.error(
        'sync',
        'Pairing failed (${err.code ?? 'error'}): ${err.message}',
      );
      return false;
    } catch (err) {
      _actionError = err.toString();
      _diagnosticsLog.error('sync', 'Pairing failed: $err');
      return false;
    } finally {
      _pairingInFlight = false;
      _notifyNodesChanged(includeSettings: true);
    }
  }

  Future<void> connect({bool preserveMirrors = true}) async {
    _actionError = null;
    if (!_getSettings().isPaired) return;
    await _getTransport().connect(
      config: currentConnectionConfig(),
      preserveMirrors: preserveMirrors,
    );
  }

  Future<void> disconnect() async {
    await _getTransport().disconnect(clearError: true);
  }

  /// Clears stored pairing credentials and disconnects cleanly.
  Future<void> unpair() async {
    final transport = _getTransport();
    await transport.disconnect(clearError: true, clearConfig: true);
    _resetRelayHostConnectionState(clearRoleError: true);
    transport.clearLastHealth();
    _mirrors.clearRemoteMirrors(localIdentity: _getLocalNodeIdentity());
    _replaceSettings(_getSettings().clearPairing());
    _localOnlyMode = false;
    _actionError = null;
    await _saveSettings();
    await configureKnowledgeTenant();
    _notifyNodesChanged(includeSettings: true);
  }

  Future<void> refreshNodes() async {
    if (_localAcpd != null) {
      _localAcpd.refreshRuntimeStatus();
    }
    if (_getSettings().isPaired) {
      await _getTransport().refreshNodes(config: currentConnectionConfig());
    }
  }

  /// Flushes debounced on-device session state atomically to disk when Android
  /// moves the app to the background or begins process teardown.
  void handleAppBackgrounded() {
    if (_isDisposed()) return;
    _diagnosticsLog.debug('app', 'App backgrounded; flushing local sessions');
    _handleVoiceBackgrounded();
    unawaited(_localAcpd?.flushPersistedSessions());
    unawaited(_knowledgeService.flush());
  }

  /// Called when the mobile app returns to the foreground (`AppLifecycleState.resumed`).
  ///
  /// Reconnects if the OS suspended the WebSocket while backgrounded, or
  /// re-subscribes active remote mirrors so missed `session.delta` frames
  /// catch up immediately without leaving the screen.
  void handleAppResumed() {
    if (_isDisposed()) return;
    unawaited(_keepAlive.refreshPlatformStatus());
    unawaited(_phoneUse.refreshStatus());
    unawaited(_selfUpdater.ensureLocalVersionLoaded(force: true));
    unawaited(_refreshRoomPack());
    _syncKeepAliveWorkload();
    if (!_getSettings().isPaired) return;
    if (!_getTransport().isConnected) {
      _diagnosticsLog.info(
        'sync',
        'App resumed while disconnected; triggering reconnect',
      );
      unawaited(connect(preserveMirrors: true));
      return;
    }
    unawaited(refreshNodes());
    final targets = _mirrors.resubscribeTargets();
    if (targets.isNotEmpty) {
      _diagnosticsLog.info(
        'sync',
        'App resumed; re-subscribing ${targets.length} remote session(s)',
      );
    }
    for (final target in targets) {
      if (_isLocalNode(target.nodeId)) continue;
      _sendRemoteSubscribe(
        target.nodeId,
        target.sessionId,
        trigger: HubSubscribeTrigger.auto,
        fromSeq: target.fromSeq,
        autoReason: 'app_resumed',
      );
    }
  }

  void handleTransportStateChanged() {
    if (_isDisposed()) return;
    final transport = _getTransport();
    if (transport.isConnected) {
      final currentOnline = <String>{
        for (final node in transport.allNodes)
          if (node.online && !_isLocalNode(node.nodeId)) node.nodeId,
      };
      for (final nodeId in currentOnline) {
        if (!_knownOnlineRemoteNodeIds.contains(nodeId)) {
          final targets = _mirrors.resubscribeTargetsForNode(nodeId);
          if (targets.isNotEmpty) {
            _diagnosticsLog.info(
              'sync',
              'Node $nodeId back online; re-subscribing ${targets.length} session(s)',
            );
          }
          for (final target in targets) {
            _sendRemoteSubscribe(
              target.nodeId,
              target.sessionId,
              trigger: HubSubscribeTrigger.auto,
              fromSeq: target.fromSeq,
              autoReason: 'node_online',
            );
          }
        }
      }
      _knownOnlineRemoteNodeIds
        ..clear()
        ..addAll(currentOnline);
      _knowledgeService.handleNodesUpdated();
    }
    _notifyNodesChanged();
  }

  void clearKnownOnlineRemoteNodes() {
    _knownOnlineRemoteNodeIds.clear();
  }

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifySettingsChanged();
  }
}
