import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_linux_container.dart';
import 'local_runtime_installer.dart';
import 'local_session_store.dart';
import 'pda_attachments.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_mcp_server.dart';
import 'pda_relay_host_bridge.dart';
import 'pda_self_updater.dart';
import 'pda_session_mirror.dart';
import 'pda_settings_store.dart';
import 'phone_use_service.dart';

/// Discovered local `(agentId, modelId)` choice presented in Auto-Compact
/// settings (`ADR 0009 v2`).
typedef LocalCompactionModelOption = ({
  String agentId,
  String agentName,
  String modelId,
  String modelLabel,
});

/// Top-level application state coordinator for Polyglot PDA Stage 1 (ADR 0011).
///
/// Connects [HubClientTransport] (pure-Dart WebSocket + REST Relay client),
/// [LocalAcpdService] (in-process Rust `acpd-ffi` on-device engine),
/// [PdaSessionMirrorStore] (sequenced session mirrors & approvals), and
/// [PdaSettingsStore] (persisted pairing credentials & Aerospace theme prefs).
final class PdaController extends ChangeNotifier {
  PdaController({
    PdaSettingsStore? settingsStore,
    HubRelayClient? relayClient,
    LocalAcpdService? localAcpdService,
    LocalRuntimeInstaller? localRuntimeInstaller,
    PdaSelfUpdater? selfUpdater,
    PdaDiagnosticsLog? diagnosticsLog,
    PdaKeepAliveCoordinator? keepAliveCoordinator,
    PhoneUseService? phoneUseService,
    PdaAttachmentPicker? attachmentPicker,
    this.remoteFileUploaderOverride,
    this.remoteFileAborterOverride,
    this.fileBytesReaderOverride,
    bool autoReconnect = true,
    bool enableLocalAcpd = true,
  }) : _settingsStore = settingsStore ?? FilePdaSettingsStore(),
       _diagnosticsLog = diagnosticsLog ?? PdaDiagnosticsLog.instance,
       _attachmentPicker = attachmentPicker ?? AndroidPdaAttachmentPicker() {
    if (phoneUseService != null) {
      _phoneUse = phoneUseService;
      _ownsPhoneUse = false;
    } else {
      _phoneUse = PhoneUseService(
        screenshotDirProvider: () => _localAcpd?.workspacesDir,
      );
      _ownsPhoneUse = true;
    }
    _phoneUse.addListener(_notifyIfAlive);
    if (keepAliveCoordinator != null) {
      _keepAlive = keepAliveCoordinator;
      _ownsKeepAlive = false;
    } else {
      _keepAlive = PdaKeepAliveCoordinator();
      _ownsKeepAlive = true;
    }
    _keepAlive.addListener(_notifyIfAlive);
    if (selfUpdater != null) {
      _selfUpdater = selfUpdater;
      _ownsSelfUpdater = false;
    } else {
      _selfUpdater = PdaSelfUpdater();
      _ownsSelfUpdater = true;
    }
    _selfUpdater.addListener(_notifyIfAlive);
    if (enableLocalAcpd || localAcpdService != null) {
      _localAcpd = localAcpdService ?? LocalAcpdService();
      _localChangeSub = _localAcpd!.changeStream.listen((_) {
        _syncKeepAliveWorkload();
        if (_settings.shareAsRelayNode &&
            _transport.isConnected &&
            !_transport.isRegisteredAsNode &&
            !_relayHostBridge.roleUpgradeRequired &&
            !_relayHostBridge.isRegistering) {
          unawaited(_relayHostBridge.registerWithHub());
        } else {
          _relayHostBridge.scheduleInventoryPush();
        }
        _notifyIfAlive();
      });
      _localEnvelopeSub = _localAcpd!.envelopeStream.listen(
        _handleLocalEngineEnvelope,
      );
    }
    _mcpServer = PdaMcpServer(
      delegate: _PdaControllerMcpDelegate(this),
      phoneUseService: _phoneUse,
    );
    if (_localAcpd != null) {
      _localAcpd!.setMcpServersProvider((sessionId) async {
        if (_disposed) return const <Map<String, Object?>>[];
        await _mcpServer.ensureStarted();
        return _mcpServer.mcpServersForSession(sessionId);
      });
    }
    if (localRuntimeInstaller != null) {
      _localRuntimeInstaller = localRuntimeInstaller;
      _ownsLocalRuntimeInstaller = false;
    } else {
      _localRuntimeInstaller = LocalRuntimeInstaller(localAcpd: _localAcpd);
      _ownsLocalRuntimeInstaller = true;
    }
    _localRuntimeInstaller.addListener(_notifyIfAlive);
    _mirrors = PdaSessionMirrorStore(
      findKnownSessionHeader: (nodeId, sessionId) {
        if (isLocalNode(nodeId)) {
          final sessions = _localAcpd?.localNode?.sessions;
          if (sessions != null) {
            for (final s in sessions) {
              if (s.id == sessionId) return s;
            }
          }
          return null;
        }
        return _transport.findKnownSessionHeader(nodeId, sessionId);
      },
      onRequestResync: (nodeId, sessionId, fromSeq) {
        if (isLocalNode(nodeId)) {
          _localAcpd?.subscribeSession(
            sessionId,
            fromSeq: fromSeq > 0 ? fromSeq : null,
          );
          return;
        }
        if (_transport.isConnected) {
          _transport.subscribeRemoteSession(
            nodeId,
            sessionId,
            fromSeq: fromSeq > 0 ? fromSeq : null,
          );
        }
      },
      onChanged: () {
        _syncKeepAliveWorkload();
        _notifyIfAlive();
      },
    );
    _transport = HubClientTransport(
      client: relayClient,
      autoReconnect: autoReconnect,
      configProvider: _currentConnectionConfig,
      shouldReconnect: () => _settings.isPaired && !_disposed,
      onStateChanged: _handleTransportStateChanged,
      onConnected: ({
        required config,
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        _diagnosticsLog.info(
          'sync',
          'Hub connected (${config.serverUrl}, reconnect=$isAutoReconnect, shareNode=${config.registerAsNode})',
        );
        if (config.registerAsNode) {
          unawaited(_relayHostBridge.registerWithHub());
        }
      },
      onSubscribeUpToDate: _mirrors.handleSubscribeUpToDate,
      onNodeInventorySessions: _mirrors.syncHeadersFromInventory,
      onTeardown: ({required preserveMirrors}) {
        _knownOnlineRemoteNodeIds.clear();
        _relayHostBridge.resetConnectionState();
        if (!preserveMirrors) {
          _mirrors.clearRemoteMirrors(localNodeId: kLocalPhoneNodeId);
        }
      },
      onUnexpectedDisconnect: () {
        _diagnosticsLog.warn(
          'sync',
          'Hub WebSocket disconnected unexpectedly; marking remote mirrors for resync',
        );
        _relayHostBridge.resetConnectionState();
        _mirrors.beginReconnectResyncAll(excludeNodeId: kLocalPhoneNodeId);
      },
      onAfterConnectedRefresh: ({
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        if (!isAutoReconnect && !preserveMirrors) return;
        final targets = _mirrors.resubscribeTargets();
        if (targets.isNotEmpty) {
          _diagnosticsLog.info(
            'sync',
            'Reconnected; re-subscribing ${targets.length} active session(s)',
          );
        }
        for (final target in targets) {
          if (isLocalNode(target.nodeId)) continue;
          if (_transport.isConnected) {
            _transport.subscribeRemoteSession(
              target.nodeId,
              target.sessionId,
              fromSeq: target.fromSeq,
            );
          }
        }
      },
      buildHeartbeatPayload: (nodeId) =>
          _relayHostBridge.buildHeartbeatPayload(nodeId),
      onUnhandledEnvelope: _handleRemoteHubEnvelope,
    );
    _relayHostBridge = PdaRelayHostBridge(
      getLocalAcpd: () => _localAcpd,
      getMcpServer: () => _mcpServer,
      isConnected: () => _transport.isConnected,
      isRegisteredAsNode: () => _transport.isRegisteredAsNode,
      isShareEnabled: () => _settings.shareAsRelayNode && _localAcpd != null,
      getLocalNodeId: () => _settings.deviceId,
      getLocalDeviceName: () => _settings.deviceName,
      getAppVersion: () {
        final v = _selfUpdater.localVersion.versionName.trim();
        return v.isNotEmpty ? v : '0.1.0';
      },
      isPhoneUseExposed: () => _mcpServer.isPhoneUseExposed,
      sendEnvelope: _transport.sendIfOpen,
      sendCorrelatedRpc: _transport.sendCorrelatedRpc,
      markRegisteredAsNode: _transport.markRegisteredAsNode,
      listLocalSkills: ({String? workspacePath}) =>
          _scanLocalSkills(workspacePath),
      availableCommandsForLocal: ({String? agentId}) =>
          _localCommandsForAgent(agentId),
      onStateChanged: _notifyIfAlive,
    );
  }

  final PdaSettingsStore _settingsStore;
  final PdaDiagnosticsLog _diagnosticsLog;
  final PdaAttachmentPicker _attachmentPicker;
  final RemoteFileUploader? remoteFileUploaderOverride;
  final RemoteFileTransferAborter? remoteFileAborterOverride;
  final Future<List<int>> Function(String path)? fileBytesReaderOverride;
  LocalAcpdService? _localAcpd;
  late final PdaMcpServer _mcpServer;
  late final LocalRuntimeInstaller _localRuntimeInstaller;
  late final bool _ownsLocalRuntimeInstaller;
  late final PdaSelfUpdater _selfUpdater;
  late final bool _ownsSelfUpdater;
  late final PdaKeepAliveCoordinator _keepAlive;
  late final bool _ownsKeepAlive;
  late final PhoneUseService _phoneUse;
  late final bool _ownsPhoneUse;
  bool _terminalBusy = false;
  String _terminalBusyLabel = '';
  StreamSubscription<void>? _localChangeSub;
  StreamSubscription<HubEnvelope>? _localEnvelopeSub;
  late final HubClientTransport _transport;
  late final PdaRelayHostBridge _relayHostBridge;
  late final PdaSessionMirrorStore _mirrors;

  PdaSettings _settings = const PdaSettings();
  List<HubNodeInfo>? _nodesOverride;
  final Set<String> _knownOnlineRemoteNodeIds = <String>{};
  final Map<
    String,
    ({
      List<HubRemoteSkillSummary> skills,
      List<HubRemoteCommandSummary> commands,
      DateTime fetchedAt,
    })
  >
  _skillsCatalogCache =
      <
        String,
        ({
          List<HubRemoteSkillSummary> skills,
          List<HubRemoteCommandSummary> commands,
          DateTime fetchedAt,
        })
      >{};
  final Set<String> _skillsFetchInFlight = <String>{};
  final Map<String, ({List<String> files, DateTime fetchedAt})>
  _workspaceFilesCache = <String, ({List<String> files, DateTime fetchedAt})>{};
  bool _initialized = false;
  bool _localOnlyMode = false;
  bool _pairingInFlight = false;
  bool _healthCheckInFlight = false;
  bool _disposed = false;
  String? _actionError;

  PdaSettings get settings => _settings;
  bool get showChainOfThought => _settings.showChainOfThought;
  PdaDiagnosticsLog get diagnosticsLog => _diagnosticsLog;
  PdaAttachmentPicker get attachmentPicker => _attachmentPicker;
  PdaKeepAliveCoordinator get keepAlive => _keepAlive;
  PdaMcpServer get mcpServer => _mcpServer;
  PdaSleepTier get sleepTier => PdaSleepTier.fromId(_settings.sleepTier);
  bool get initialized => _initialized;
  bool get isPaired => _settings.isPaired;
  bool get localOnlyMode => _localOnlyMode;
  bool get pairingInFlight => _pairingInFlight;
  bool get healthCheckInFlight => _healthCheckInFlight;
  String? get actionError => _actionError;

  /// Returns true when [nodeId] refers to the embedded on-device `acpd-ffi`
  /// engine (`This Phone (Local)`).
  bool isLocalNode(String nodeId) => nodeId == kLocalPhoneNodeId;

  /// Returns true when the embedded on-device engine is loaded or injected and
  /// ready to operate offline in Local Mode without a Relay Hub.
  bool get canUseLocalMode =>
      _localAcpd != null &&
      (_localAcpd!.isAvailable ||
          _localAcpd!.diagnostics.ffiLoaded ||
          _localAcpd!.localNode != null);

  HubRelayConnectionState get connectionState => _transport.connectionState;
  bool get isConnected => _transport.isConnected;
  bool get isRegisteredAsRelayNode => _transport.isRegisteredAsNode;
  bool get shareAsRelayNode => _settings.shareAsRelayNode;
  bool get relayNodeRegistering => _relayHostBridge.isRegistering;
  bool get relayNodeRoleUpgradeRequired => _relayHostBridge.roleUpgradeRequired;
  String? get relayNodeRegistrationError => _relayHostBridge.registrationError;
  PdaRelayHostBridge get relayHostBridge => _relayHostBridge;
  String? get connectionError => _transport.lastError;
  HubHealthInfo? get lastHealth => _transport.lastHealth;

  List<HubNodeInfo> get nodes {
    final override = _nodesOverride;
    if (override != null) return override;
    final local = _localAcpd?.localNode;
    final selfHubId = local != null ? _settings.deviceId.trim() : '';
    final remote = selfHubId.isNotEmpty
        ? _transport.remoteNodes(localNodeId: selfHubId)
        : _transport.allNodes;
    if (local == null) return remote;
    return <HubNodeInfo>[...remote, local];
  }

  HubNodeInfo? get localNode => _localAcpd?.localNode;
  LocalRuntimeDiagnostics get localDiagnostics =>
      _localAcpd?.diagnostics ?? const LocalRuntimeDiagnostics();
  LocalRuntimeStatus get localRuntimeStatus =>
      _localAcpd?.runtimeStatus ?? const LocalRuntimeStatus();
  LocalLinuxContainerStatus get localLinuxContainerStatus =>
      _localAcpd?.linuxContainerStatus ?? const LocalLinuxContainerStatus();
  bool get prootDisableSeccomp => _localAcpd?.prootDisableSeccomp ?? false;
  LocalRuntimeInstaller get localRuntimeInstaller => _localRuntimeInstaller;
  PdaSelfUpdater get selfUpdater => _selfUpdater;
  PhoneUseService get phoneUse => _phoneUse;
  bool get phoneUseEnabled => _settings.phoneUseEnabled;
  bool get mcpPhoneUseEnabled => _mcpServer.isPhoneUseExposed;
  int get mcpPhoneUseToolCount => _mcpServer.phoneUseToolCount;
  List<LocalProviderConfig> get localSavedProviders =>
      _localAcpd?.savedProviders ?? const <LocalProviderConfig>[];
  Stream<({String providerId, String line})> get localAuthStderrLines =>
      _localAcpd?.authStderrLines ??
      const Stream<({String providerId, String line})>.empty();
  Stream<String> get localOpenUrlRequests =>
      _localAcpd?.openUrlRequests ?? const Stream<String>.empty();
  PdaSessionMirrorStore get mirrorStore => _mirrors;

  /// Enters offline / on-device Local Mode directly without pairing to a
  /// remote Relay Hub.
  void enterLocalOnlyMode() {
    if (_localOnlyMode) return;
    _localOnlyMode = true;
    _notifyIfAlive();
  }

  /// Exits Local Mode (returning unpaired users to the Relay Hub pairing screen).
  void exitLocalOnlyMode() {
    if (!_localOnlyMode) return;
    _localOnlyMode = false;
    _notifyIfAlive();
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
  }) => _requireLocalAcpd().installLinuxContainer(
    url: url,
    expectedSha256: expectedSha256,
    onProgress: onProgress,
    onLog: onLog,
  );

  Future<ProcessResult> selfTestLocalLinuxContainer() =>
      _requireLocalAcpd().selfTestLinuxContainer();

  ProotLaunchSpec buildLocalLinuxContainerLaunchSpec({
    required List<String> command,
    String workingDirectory = '/workspace',
    bool? disableSeccomp,
  }) => _requireLocalAcpd().buildLinuxContainerLaunchSpec(
    command: command,
    workingDirectory: workingDirectory,
    disableSeccomp: disableSeccomp,
  );

  LocalAcpdService _requireLocalAcpd() {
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
  }) => _requireLocalAcpd().upsertProvider(
    id: id,
    name: name,
    providerKind: providerKind,
    command: command,
    args: args,
    env: env,
    fallbackSearchPaths: fallbackSearchPaths,
  );

  Future<void> removeLocalProvider(String providerId) =>
      _requireLocalAcpd().removeProvider(providerId);

  Future<Map<String, Object?>> probeLocalProvider(
    String providerId, {
    String? workingDirectory,
  }) => _requireLocalAcpd().probeProvider(
    providerId,
    workingDirectory: workingDirectory,
  );

  Future<Map<String, Object?>> authenticateLocalProvider({
    required String providerId,
    required String methodId,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
  }) => _requireLocalAcpd().authenticateProvider(
    providerId: providerId,
    methodId: methodId,
    meta: meta,
    logoutFirst: logoutFirst,
  );

  Future<void> cancelLocalProviderAuth(String providerId) =>
      _requireLocalAcpd().cancelProviderAuth(providerId);

  Future<bool> submitLocalProviderAuthInput(String providerId, String input) =>
      _requireLocalAcpd().submitProviderAuthInput(providerId, input);

  Future<void> addLocalProject({required String rootPath, String? name}) =>
      _requireLocalAcpd().addProject(rootPath: rootPath, name: name);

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
      localNodeId: _settings.deviceId,
      localDeviceName: _settings.deviceName,
      registerAsNode: _settings.shareAsRelayNode && _localAcpd != null,
    );
  }

  /// Loads persisted settings and initiates the Relay Hub connection when
  /// already paired.
  Future<void> init({bool autoConnect = true}) async {
    if (_initialized) return;
    _settings = await _settingsStore.load();
    _keepAlive.setTier(sleepTier);
    _phoneUse.setEnabled(_settings.phoneUseEnabled);
    _localAcpd?.setCompactionPolicyResolver(
      ({required String agentId, String? modelId}) => _settings
          .toCompactionPolicyJson(agentId: agentId, modelId: modelId),
      syncExistingSessions: false,
    );
    unawaited(_keepAlive.refreshPlatformStatus());
    unawaited(_phoneUse.refreshStatus());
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
        role: 'dual',
      );
      _settings = _settings.copyWith(
        serverUrl: normalizedUri.toString(),
        token: response.token,
        deviceId: response.deviceId,
        deviceName: response.deviceName.isNotEmpty
            ? response.deviceName
            : cleanName,
      );
      _relayHostBridge.resetConnectionState(clearRoleError: true);
      _localOnlyMode = false;
      await _settingsStore.save(_settings);
      _diagnosticsLog.info(
        'sync',
        'Paired device ${_settings.deviceId} (${_settings.deviceName}) with $normalizedUri as dual role',
      );
      await _transport.connect(config: _currentConnectionConfig());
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
      _notifyIfAlive();
    }
  }

  Future<void> connect({bool preserveMirrors = true}) async {
    _actionError = null;
    if (!_settings.isPaired) return;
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
    _relayHostBridge.resetConnectionState(clearRoleError: true);
    _transport.clearLastHealth();
    _mirrors.clearRemoteMirrors(localNodeId: kLocalPhoneNodeId);
    _settings = _settings.clearPairing();
    _localOnlyMode = false;
    _actionError = null;
    await _settingsStore.save(_settings);
    _notifyIfAlive();
  }

  Future<void> refreshNodes() async {
    if (_localAcpd != null) {
      _localAcpd!.refreshRuntimeStatus();
    }
    if (_settings.isPaired) {
      await _transport.refreshNodes(config: _currentConnectionConfig());
    }
  }

  /// Flushes debounced on-device session state atomically to disk when Android
  /// moves the app to the background or begins process teardown.
  void handleAppBackgrounded() {
    if (_disposed) return;
    _diagnosticsLog.debug('app', 'App backgrounded; flushing local sessions');
    _localAcpd?.flushPersistedSessions();
  }

  /// Called when the mobile app returns to the foreground (`AppLifecycleState.resumed`).
  ///
  /// Reconnects if the OS suspended the WebSocket while backgrounded, or
  /// re-subscribes active remote mirrors so missed `session.delta` frames
  /// catch up immediately without leaving the screen.
  void handleAppResumed() {
    if (_disposed) return;
    unawaited(_keepAlive.refreshPlatformStatus());
    unawaited(_phoneUse.refreshStatus());
    unawaited(_selfUpdater.ensureLocalVersionLoaded(force: true));
    _syncKeepAliveWorkload();
    if (!_settings.isPaired) return;
    if (!_transport.isConnected) {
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
      if (isLocalNode(target.nodeId)) continue;
      _transport.subscribeRemoteSession(
        target.nodeId,
        target.sessionId,
        fromSeq: target.fromSeq,
      );
    }
  }

  void _handleTransportStateChanged() {
    if (_disposed) return;
    if (_transport.isConnected) {
      final selfHubId = _settings.deviceId.trim();
      final currentOnline = <String>{
        for (final node in _transport.allNodes)
          if (node.online &&
              !isLocalNode(node.nodeId) &&
              (selfHubId.isEmpty || node.nodeId != selfHubId))
            node.nodeId,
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
            _transport.subscribeRemoteSession(
              target.nodeId,
              target.sessionId,
              fromSeq: target.fromSeq,
            );
          }
        }
      }
      _knownOnlineRemoteNodeIds
        ..clear()
        ..addAll(currentOnline);
    }
    _notifyIfAlive();
  }

  /// Subscribes to live snapshots/deltas for `(nodeId, sessionId)`.
  void subscribeSession(
    String nodeId,
    String sessionId, {
    bool forceFullSnapshot = false,
  }) {
    final fromSeq = _mirrors.markSubscribed(nodeId, sessionId);
    if (isLocalNode(nodeId)) {
      _localAcpd?.subscribeSession(
        sessionId,
        fromSeq: forceFullSnapshot ? null : fromSeq,
      );
      return;
    }
    if (_transport.isConnected) {
      _transport.subscribeRemoteSession(
        nodeId,
        sessionId,
        fromSeq: forceFullSnapshot ? null : fromSeq,
      );
    }
  }

  /// Forces a fresh `session.snapshot` (reconnecting first if offline on a
  /// remote node).
  Future<void> forceResyncSession(String nodeId, String sessionId) async {
    _diagnosticsLog.info(
      'sync',
      'Manual resync requested for $nodeId/$sessionId',
    );
    if (isLocalNode(nodeId)) {
      subscribeSession(nodeId, sessionId, forceFullSnapshot: true);
      return;
    }
    if (!_transport.isConnected) {
      await connect(preserveMirrors: true);
    }
    subscribeSession(nodeId, sessionId, forceFullSnapshot: true);
  }

  /// Creates a new session on [nodeId] (local FFI or remote Relay Hub) and
  /// immediately subscribes.
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? modelId,
    String? thoughtLevel,
    bool bypassPermissions = false,
  }) async {
    if (isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().createSession(
        agentId: agentId,
        projectId: projectId,
        workspacePath: workspacePath,
        title: title,
        modelId: modelId,
        thoughtLevel: thoughtLevel,
        bypassPermissions: bypassPermissions,
      );
      subscribeSession(nodeId, created.id);
      return created;
    }
    final created = await _transport.createRemoteSession(
      nodeId: nodeId,
      agentId: agentId,
      projectId: projectId,
      workspacePath: workspacePath,
      title: title,
    );
    subscribeSession(nodeId, created.id);
    if (modelId != null && modelId.trim().isNotEmpty) {
      unawaited(
        setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'model',
          value: modelId.trim(),
        ).catchError((Object err) {
          debugPrint('[PdaController] Failed setting initial model: $err');
        }),
      );
    }
    if (thoughtLevel != null && thoughtLevel.trim().isNotEmpty) {
      unawaited(
        setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'thought_level',
          value: thoughtLevel.trim(),
        ).catchError((Object err) {
          debugPrint(
            '[PdaController] Failed setting initial thought level: $err',
          );
        }),
      );
    }
    if (bypassPermissions) {
      unawaited(
        setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'mode',
          value: 'bypass-permissions',
        ).catchError((Object err) {
          debugPrint('[PdaController] Failed setting bypass-permissions: $err');
        }),
      );
    }
    return created;
  }

  /// Returns the advertised providers on [nodeId], ordered with installed
  /// providers first.
  List<HubRemoteAgent> agentsForNode(String nodeId) {
    final node = nodeById(nodeId);
    if (node == null || node.agents.isEmpty) return const <HubRemoteAgent>[];
    final installed = node.agents.where((a) => a.installed).toList();
    final others = node.agents.where((a) => !a.installed).toList();
    return List<HubRemoteAgent>.unmodifiable(<HubRemoteAgent>[
      ...installed,
      ...others,
    ]);
  }

  /// Returns cached ACP `configOptions` (models, reasoning levels, modes) for
  /// [agentId] on [nodeId] so newly created cold sessions render controls
  /// immediately before the first prompt spawns an ACP child process.
  List<HubRemoteConfigOption> cachedConfigOptionsForAgent(
    String nodeId,
    String agentId,
  ) {
    final cleanAgentId = agentId.trim();
    if (cleanAgentId.isEmpty) return const <HubRemoteConfigOption>[];
    final node = nodeById(nodeId);
    if (node != null) {
      for (final agent in node.agents) {
        if (agent.id == cleanAgentId && agent.configOptions.isNotEmpty) {
          return agent.configOptions;
        }
      }
    }
    if (isLocalNode(nodeId)) {
      return _localAcpd?.cachedConfigOptionsForAgent(cleanAgentId) ??
          const <HubRemoteConfigOption>[];
    }
    // Fallback to any already-hydrated mirror on the same remote node with
    // the same provider.
    for (final mirror in _mirrors.mirrors.values) {
      if (mirror.nodeId == nodeId &&
          mirror.header?.agentId == cleanAgentId &&
          mirror.configOptions.isNotEmpty) {
        return mirror.configOptions;
      }
    }
    return const <HubRemoteConfigOption>[];
  }

  /// Returns tracked ADR 0007 side branches for `(nodeId, sessionId)`.
  List<PdaSideBranch> sideBranchesFor(String nodeId, String sessionId) =>
      _mirrors.sideBranchesFor(nodeId, sessionId);

  /// Switches the active ACP provider of `(nodeId, sessionId)` in-thread.
  Future<void> switchSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelId,
    String? targetModelLabel,
    String? summaryNote,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().switchSessionProvider(
        sessionId: sessionId,
        targetAgentId: targetAgentId,
        targetAgentName: targetAgentName,
        targetModelId: targetModelId,
        targetModelLabel: targetModelLabel,
        summaryNote: summaryNote,
      );
      subscribeSession(nodeId, sessionId, forceFullSnapshot: true);
      return;
    }
    await _transport.switchRemoteSessionProvider(
      nodeId: nodeId,
      sessionId: sessionId,
      targetAgentId: targetAgentId,
      targetModelId: targetModelId,
      summaryNote: summaryNote,
    );
    subscribeSession(nodeId, sessionId, forceFullSnapshot: true);
  }

  static String _skillsCacheKey(
    String nodeId, {
    String? workspacePath,
    String? agentId,
  }) => '$nodeId::${agentId?.trim() ?? ''}::${workspacePath?.trim() ?? ''}';

  /// Returns merged ACP slash commands for `(nodeId, sessionId)` combining the
  /// live session mirror, provider descriptor cache, local persisted record,
  /// and any fetched `node.skills.list` commands.
  List<HubRemoteCommandSummary> availableCommandsFor(
    String nodeId,
    String sessionId,
  ) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final merged = <HubRemoteCommandSummary>[];
    final seen = <String>{};

    void addAll(Iterable<HubRemoteCommandSummary> items) {
      for (final item in items) {
        final name = item.name.trim();
        if (name.isEmpty) continue;
        final key = name.startsWith('/') ? name.substring(1) : name;
        if (key.isEmpty || !seen.add(key.toLowerCase())) continue;
        merged.add(
          HubRemoteCommandSummary(
            name: key,
            description: item.description,
            inputHint: item.inputHint,
          ),
        );
      }
    }

    addAll(_mirrors.availableCommandsFor(nodeId, sessionId));

    if (agentId.isNotEmpty) {
      for (final agent in agentsForNode(nodeId)) {
        if (agent.id == agentId) {
          addAll(agent.availableCommands);
          break;
        }
      }
      if (isLocalNode(nodeId)) {
        final rec = _localAcpd?.sessionStore.records[sessionId];
        if (rec != null && rec.availableCommands.isNotEmpty) {
          addAll(rec.availableCommands.map(HubRemoteCommandSummary.fromJson));
        }
      }
    }

    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    final cached = _skillsCatalogCache[cacheKey];
    if (cached != null) {
      addAll(cached.commands);
    }
    return List<HubRemoteCommandSummary>.unmodifiable(merged);
  }

  /// Returns cached skills discovered for `(nodeId, sessionId)`.
  List<HubRemoteSkillSummary> availableSkillsFor(
    String nodeId,
    String sessionId,
  ) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    return _skillsCatalogCache[cacheKey]?.skills ??
        const <HubRemoteSkillSummary>[];
  }

  /// Lazily fetches slash commands and skills for `(nodeId, sessionId)` once
  /// per cache TTL (60s) when the user opens the `/` completion popover.
  Future<void> ensureSkillsAndCommandsLoaded(
    String nodeId,
    String sessionId,
  ) async {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    final existing = _skillsCatalogCache[cacheKey];
    if (existing != null &&
        DateTime.now().difference(existing.fetchedAt) <
            const Duration(seconds: 60)) {
      return;
    }
    if (!_skillsFetchInFlight.add(cacheKey)) return;
    try {
      if (isLocalNode(nodeId)) {
        final localSkills = await _scanLocalSkills(workspacePath);
        _skillsCatalogCache[cacheKey] = (
          skills: localSkills,
          commands: const <HubRemoteCommandSummary>[],
          fetchedAt: DateTime.now(),
        );
        _notifyIfAlive();
        return;
      }
      if (!_transport.isConnected) return;
      final fetched = await _transport.listRemoteSkillsRaw(
        nodeId: nodeId,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
        agentId: agentId.isNotEmpty ? agentId : null,
      );
      _skillsCatalogCache[cacheKey] = (
        skills: fetched.skills,
        commands: fetched.commands,
        fetchedAt: DateTime.now(),
      );
      _notifyIfAlive();
    } catch (_) {
      // Best-effort popover enrichment; silently degrade to built-in + live ACP commands.
    } finally {
      _skillsFetchInFlight.remove(cacheKey);
    }
  }

  Future<List<HubRemoteSkillSummary>> _scanLocalSkills(
    String? workspacePath,
  ) async {
    final roots = <({String path, String source})>[
      if (workspacePath != null && workspacePath.trim().isNotEmpty) ...[
        (
          path: p.join(workspacePath.trim(), '.gemini', 'skills'),
          source: 'workspace',
        ),
        (
          path: p.join(workspacePath.trim(), '.claude', 'skills'),
          source: 'workspace',
        ),
        (
          path: p.join(workspacePath.trim(), '.agents', 'skills'),
          source: 'workspace',
        ),
      ],
      if (_localAcpd != null && _localAcpd!.runtimeDir.trim().isNotEmpty) ...[
        (
          path: p.join(
            _localAcpd!.runtimeDir.trim(),
            'home',
            '.gemini',
            'skills',
          ),
          source: 'user',
        ),
        (
          path: p.join(
            _localAcpd!.runtimeDir.trim(),
            'home',
            '.claude',
            'skills',
          ),
          source: 'user',
        ),
      ],
    ];
    final results = <HubRemoteSkillSummary>[];
    final seen = <String>{};
    for (final root in roots) {
      if (results.length >= 60) break;
      final dir = Directory(root.path);
      if (!dir.existsSync()) continue;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (results.length >= 60) break;
          if (entity is! Directory) continue;
          final slug = p.basename(entity.path).trim();
          if (slug.isEmpty || slug.startsWith('.') || !seen.add(slug)) continue;
          final skillMd = File(p.join(entity.path, 'SKILL.md'));
          if (!skillMd.existsSync()) continue;
          var desc = '';
          try {
            final raw = await skillMd.readAsString();
            final match = RegExp(
              r'^description:\s*(.+)$',
              multiLine: true,
            ).firstMatch(raw);
            if (match != null) {
              desc = match
                  .group(1)!
                  .trim()
                  .replaceAll(RegExp(r'^["' "'" r']|["' "'" r']$'), '');
            }
          } catch (_) {
            // Keep empty description if unreadable.
          }
          results.add(
            HubRemoteSkillSummary(
              slug: slug,
              name: slug,
              description: desc,
              sourceId: root.source,
            ),
          );
        }
      } catch (_) {
        // Ignore inaccessible directories.
      }
    }
    return List<HubRemoteSkillSummary>.unmodifiable(results);
  }

  /// Returns candidate workspace file paths for `@` mention completion.
  ///
  /// Local sessions perform a bounded breadth-first scan of `workspacePath`
  /// (capped at [maxFiles] with 30s TTL cache); remote sessions surface unique
  /// paths already seen in the session's diffs/tool calls.
  Future<List<String>> listWorkspaceFilesFor(
    String nodeId,
    String sessionId, {
    int maxFiles = 300,
  }) async {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final seen = <String>{};
    final out = <String>[];

    void addPath(String raw) {
      final cleaned = raw.trim().replaceAll('\\', '/');
      if (cleaned.isEmpty || !seen.add(cleaned)) return;
      out.add(cleaned);
    }

    if (mirror != null) {
      for (final entry in mirror.entries.reversed) {
        for (final f in entry.diffFiles) {
          addPath(f);
        }
        for (final d in entry.diffs) {
          addPath(d.path);
        }
      }
    }

    if (!isLocalNode(nodeId)) {
      return List<String>.unmodifiable(out);
    }

    final workspace = mirror?.header?.workspacePath.trim() ?? '';
    if (workspace.isEmpty) {
      return List<String>.unmodifiable(out);
    }

    final cached = _workspaceFilesCache[workspace];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(seconds: 30)) {
      for (final f in cached.files) {
        addPath(f);
      }
      return List<String>.unmodifiable(out);
    }

    final rootDir = Directory(workspace);
    if (!rootDir.existsSync()) {
      return List<String>.unmodifiable(out);
    }

    const skipDirs = <String>{
      '.git',
      'node_modules',
      'build',
      '.dart_tool',
      '.gradle',
      'target',
      '.attachments',
      '.idea',
      '.vscode',
      '__pycache__',
      '.venv',
    };

    final scanned = <String>[];
    final queue = <Directory>[rootDir];
    try {
      while (queue.isNotEmpty && scanned.length < maxFiles) {
        final current = queue.removeAt(0);
        await for (final entity in current.list(followLinks: false)) {
          if (scanned.length >= maxFiles) break;
          final base = p.basename(entity.path);
          if (base.isEmpty) continue;
          if (entity is Directory) {
            if (skipDirs.contains(base) || base.startsWith('.')) continue;
            queue.add(entity);
          } else if (entity is File) {
            final rel = p
                .relative(entity.path, from: workspace)
                .replaceAll('\\', '/');
            if (rel.isNotEmpty && !rel.startsWith('..')) {
              scanned.add(rel);
            }
          }
        }
      }
    } catch (_) {
      // Partial scan is fine for autocomplete.
    }

    _workspaceFilesCache[workspace] = (
      files: List<String>.unmodifiable(scanned),
      fetchedAt: DateTime.now(),
    );
    for (final f in scanned) {
      addPath(f);
    }
    return List<String>.unmodifiable(out);
  }

  /// Returns other sessions available for `@` session reference completion,
  /// prioritizing sessions on [currentNodeId].
  List<({HubRemoteSession session, String nodeName, bool isLocal})>
  mentionableSessionsFor(String currentNodeId, String currentSessionId) {
    final result =
        <({HubRemoteSession session, String nodeName, bool isLocal})>[];
    final orderedNodes = List<HubNodeInfo>.of(nodes)
      ..sort((a, b) {
        if (a.nodeId == currentNodeId && b.nodeId != currentNodeId) return -1;
        if (b.nodeId == currentNodeId && a.nodeId != currentNodeId) return 1;
        return a.name.compareTo(b.name);
      });
    for (final node in orderedNodes) {
      for (final s in node.sessions) {
        if (node.nodeId == currentNodeId && s.id == currentSessionId) continue;
        result.add((
          session: s,
          nodeName: node.name,
          isLocal: isLocalNode(node.nodeId),
        ));
      }
    }
    return List<
      ({HubRemoteSession session, String nodeName, bool isLocal})
    >.unmodifiable(result);
  }

  /// Spawns parallel ADR 0007 side branches (`session.branch.broadcast`) for
  /// `(nodeId, sessionId)` on either the local FFI engine or a remote Node.
  Future<List<PdaSideBranch>> broadcastBranches({
    required String nodeId,
    required String sessionId,
    required String prompt,
    required List<PdaBranchTargetSpec> targets,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String returnPolicy = 'manual',
  }) async {
    if (targets.isEmpty) return const <PdaSideBranch>[];
    if (isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().broadcastBranches(
        sessionId: sessionId,
        prompt: prompt,
        targets: targets,
        attachments: attachments,
        returnPolicy: returnPolicy,
      );
      _mirrors.mergeSideBranches(nodeId, sessionId, created);
      _syncKeepAliveWorkload();
      return created;
    }
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(nodeId, sessionId, forceFullSnapshot: stuck);
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'prompt': prompt.trim(),
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        'returnPolicy': returnPolicy,
        if (attachments.isNotEmpty) 'attachments': attachments,
      },
    );
    final result = await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out broadcasting side branches.',
    );
    final created = PdaSideBranch.listFromJson(result['branches']);
    _mirrors.mergeSideBranches(nodeId, sessionId, created);
    return created;
  }

  /// Sends a follow-up prompt directly inside an ADR 0007 side branch
  /// (`session.branch.send`).
  Future<void> sendBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().sendBranchPrompt(
        sessionId: sessionId,
        branchId: branchId,
        prompt: trimmed,
        bypassPermissions: bypassPermissions,
      );
      _syncKeepAliveWorkload();
      return;
    }
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(nodeId, sessionId, forceFullSnapshot: stuck);
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'prompt': trimmed,
        if (bypassPermissions) 'bypassPermissions': true,
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out sending branch prompt.',
    );
  }

  /// Lands an ADR 0007 side branch onto the mainline (`session.branch.land`).
  Future<void> landBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    bool switchAdopted = false,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().landBranch(
        sessionId: sessionId,
        branchId: branchId,
        switchAdopted: switchAdopted,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'disposeUpstream': true,
        if (switchAdopted) 'switchAdopted': true,
        'landedBy': 'user',
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out landing side branch.',
    );
  }

  /// Prunes and disposes an ADR 0007 side branch (`session.branch.prune`).
  Future<void> pruneBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().pruneBranch(
        sessionId: sessionId,
        branchId: branchId,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'reason': 'pruned',
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out pruning side branch.',
    );
  }

  /// Cancels an active turn inside an ADR 0007 side branch
  /// (`session.branch.cancel`).
  Future<void> cancelBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().cancelBranch(
        sessionId: sessionId,
        branchId: branchId,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out cancelling side branch.',
    );
  }

  /// Returns the live queue, steer, and activity state for `(nodeId, sessionId)`.
  PdaSessionRuntimeState runtimeStateFor(String nodeId, String sessionId) =>
      _mirrors.runtimeStateFor(nodeId, sessionId);

  /// Derives a clear human-readable run status for `(nodeId, sessionId)`.
  PdaResolvedRunStatus resolveRunStatus(String nodeId, String sessionId) =>
      _mirrors.resolveRunStatus(
        nodeId,
        sessionId,
        isLocal: isLocalNode(nodeId),
        isConnected: isConnected,
      );

  /// Updates the user's preferred Android sleep / OOM protection tier (`L0`–`L3`).
  Future<void> setSleepTier(PdaSleepTier tier) async {
    if (_settings.sleepTier == tier.id) return;
    _settings = _settings.copyWith(sleepTier: tier.id);
    _keepAlive.setTier(tier);
    _syncKeepAliveWorkload();
    _notifyIfAlive();
    await _settingsStore.save(_settings);
  }

  /// Reports active Linux Terminal command execution to the keep-alive
  /// coordinator so long-running container commands stay guarded under L1/L2.
  void setTerminalBusy(bool busy, {String label = 'Linux Terminal running'}) {
    _terminalBusy = busy;
    _terminalBusyLabel = busy ? label : '';
    _syncKeepAliveWorkload();
  }

  void _syncKeepAliveWorkload() {
    if (_disposed) return;
    var activeLocalTurns = 0;
    var queuedLocalCount = 0;
    var activeLabel = '';

    final localSessions =
        _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[];
    final seenLocalIds = <String>{};
    for (final s in localSessions) {
      seenLocalIds.add(s.id);
      final resolved = resolveRunStatus(kLocalPhoneNodeId, s.id);
      final rt = _mirrors.runtimeStateFor(kLocalPhoneNodeId, s.id);
      if (!rt.isQueuePaused) {
        queuedLocalCount += rt.queuedPrompts.length;
      }
      final branchRunning = rt.sideBranches.any((b) => b.isRunning);
      if (resolved.isActive ||
          branchRunning ||
          resolved.phase == PdaRunPhase.needsApproval ||
          s.status == 'running' ||
          s.status == 'connecting' ||
          s.status == 'needs_permission') {
        activeLocalTurns++;
        if (activeLabel.isEmpty) {
          activeLabel = resolved.isActive
              ? resolved.label
              : 'Running side branch';
        }
      }
    }
    for (final mirror in _mirrors.mirrors.values) {
      if (!isLocalNode(mirror.nodeId) ||
          seenLocalIds.contains(mirror.sessionId)) {
        continue;
      }
      final resolved = resolveRunStatus(mirror.nodeId, mirror.sessionId);
      final rt = _mirrors.runtimeStateFor(mirror.nodeId, mirror.sessionId);
      if (!rt.isQueuePaused) {
        queuedLocalCount += rt.queuedPrompts.length;
      }
      if (resolved.isActive || resolved.phase == PdaRunPhase.needsApproval) {
        activeLocalTurns++;
        if (activeLabel.isEmpty) {
          activeLabel = resolved.label;
        }
      }
    }

    final busy = activeLocalTurns > 0 || queuedLocalCount > 0 || _terminalBusy;
    String summary = '';
    if (activeLocalTurns > 0) {
      summary = activeLabel.isNotEmpty
          ? activeLabel
          : '$activeLocalTurns local turn(s) active';
      if (queuedLocalCount > 0) {
        summary = '$summary · $queuedLocalCount queued';
      }
    } else if (queuedLocalCount > 0) {
      summary = '$queuedLocalCount queued prompt(s)';
    } else if (_terminalBusy) {
      summary = _terminalBusyLabel.isNotEmpty
          ? _terminalBusyLabel
          : 'Linux Terminal running';
    }
    _keepAlive.updateWorkload(hasActiveWork: busy, activeWorkLabel: summary);
  }

  /// Returns the staging directory for attachments picked inside
  /// `(nodeId, sessionId)`: local sessions stage into `<workspace>/.attachments`
  /// so on-device agents (`acpd-ffi` / Ubuntu PRoot) can directly read the
  /// files, while remote sessions stage into the OS app cache (`null`).
  String? attachmentStagingDirFor(String nodeId, String sessionId) {
    if (!isLocalNode(nodeId)) return null;
    final workspace = _mirrors
        .mirrorFor(nodeId, sessionId)
        ?.header
        ?.workspacePath
        .trim();
    if (workspace != null && workspace.isNotEmpty) {
      return p.join(workspace, '.attachments');
    }
    final defaultWorkspaces = _localAcpd?.diagnostics.workspacesDir.trim();
    if (defaultWorkspaces != null && defaultWorkspaces.isNotEmpty) {
      return p.join(defaultWorkspaces, '.attachments');
    }
    return null;
  }

  /// Uploads a locally staged file to a remote peer node via the canonical
  /// `node.file.transfer.*` zero-disk chunked HTTP binary transfer protocol.
  Future<HubFileTransferResultFile> uploadAttachmentToRemoteNode({
    required String nodeId,
    required String sessionId,
    required String localPath,
    required String filename,
    String? mimeType,
    String? transferId,
    void Function(int percent)? onProgress,
    HubRelayCancellationToken? cancelToken,
  }) async {
    final bytes = fileBytesReaderOverride != null
        ? await fileBytesReaderOverride!(localPath)
        : await File(localPath).readAsBytes();
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    final uploader = remoteFileUploaderOverride;
    if (uploader != null) {
      return uploader(
        filename: filename,
        bytes: bytes,
        mimeType: mimeType,
        transferId: transferId,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    final workspacePath = _mirrors
        .mirrorFor(nodeId, sessionId)
        ?.header
        ?.workspacePath
        .trim();
    return _transport.uploadFileToRemoteNode(
      nodeId: nodeId,
      filename: filename,
      bytes: bytes,
      mimeType: mimeType,
      sessionId: sessionId,
      workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
          ? workspacePath
          : null,
      transferId: transferId,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  /// Best-effort cancellation of an in-flight remote file transfer when the
  /// user removes an uploading attachment or leaves the screen.
  Future<void> abortRemoteAttachmentUpload({
    required String nodeId,
    required String transferId,
    String? reason,
  }) {
    final aborter = remoteFileAborterOverride;
    if (aborter != null) {
      return aborter(transferId, reason: reason);
    }
    return _transport.abortRemoteFileTransfer(
      nodeId: nodeId,
      transferId: transferId,
      reason: reason,
    );
  }

  /// Returns attachment summaries attached to transcript entry [entryId] inside
  /// `(nodeId, sessionId)`.
  List<PdaEntryAttachmentSummary> entryAttachments(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _mirrors.attachmentsForEntry(nodeId, sessionId, entryId);

  /// Dispatches a user prompt, `/compact`, or inline `!` / `!!` shell
  /// command to `(nodeId, sessionId)`.
  Future<void> sendMessage({
    required String nodeId,
    required String sessionId,
    required String rawInput,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String dispatchMode = 'normal',
    bool forceInterrupt = false,
  }) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;

    if (attachments.isEmpty &&
        (trimmed == '/compact' || trimmed.startsWith('/compact '))) {
      final instructions = trimmed.length > '/compact'.length
          ? trimmed.substring('/compact'.length).trim()
          : null;
      if (isLocalNode(nodeId)) {
        await _requireLocalAcpd().compactSession(
          sessionId: sessionId,
          instructions: instructions,
        );
        return;
      }
      await _transport.compactRemoteSession(
        nodeId: nodeId,
        sessionId: sessionId,
        instructions: instructions,
      );
      return;
    }

    if (attachments.isEmpty && trimmed.startsWith('!')) {
      final isPrivate = trimmed.startsWith('!!');
      final cmd = trimmed.substring(isPrivate ? 2 : 1).trim();
      if (cmd.isEmpty) return;
      final workspacePath = _mirrors
          .mirrorFor(nodeId, sessionId)
          ?.header
          ?.workspacePath;
      if (isLocalNode(nodeId)) {
        await _requireLocalAcpd().runLocalShellCommand(
          sessionId: sessionId,
          command: cmd,
          sharedWithAgent: !isPrivate,
          workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
              ? workspacePath
              : null,
        );
        return;
      }
      await _transport.runRemoteShellCommand(
        nodeId: nodeId,
        sessionId: sessionId,
        command: cmd,
        sharedWithAgent: !isPrivate,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
      );
      return;
    }

    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().sendPrompt(
        sessionId: sessionId,
        prompt: trimmed,
        attachments: attachments,
        senderDeviceName: _settings.deviceName,
        dispatchMode: dispatchMode,
        forceInterrupt: forceInterrupt,
      );
      _syncKeepAliveWorkload();
      return;
    }

    // Re-assert subscription right before sending a remote prompt so even if
    // the Hub cleared `h.subs` during a brief peer-node restart or a stalled
    // resync, live `session.delta` frames stream back immediately.
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(nodeId, sessionId, forceFullSnapshot: stuck);
    }

    _transport.sendRemotePrompt(
      nodeId: nodeId,
      sessionId: sessionId,
      prompt: trimmed,
      attachments: attachments,
      senderDeviceName: _settings.deviceName,
    );
  }

  /// Controls the FIFO prompt queue on `(nodeId, sessionId)` (`remove`,
  /// `clear`, `pause`, `resume`, `update`).
  Future<void> controlPromptQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().controlPromptQueue(
        sessionId: sessionId,
        action: action,
        itemId: itemId,
        text: text,
      );
      _syncKeepAliveWorkload();
      return;
    }
    throw UnsupportedError(
      'Queue control is currently supported for on-device local sessions.',
    );
  }

  void cancelTurn(String nodeId, String sessionId) {
    if (isLocalNode(nodeId)) {
      _localAcpd?.cancelTurn(sessionId);
      return;
    }
    _transport.cancelRemoteTurn(nodeId: nodeId, sessionId: sessionId);
  }

  /// Submits an approval decision, returning an error message if disconnected
  /// or unavailable instead of throwing an uncaught exception.
  String? decideApproval({
    required HubRemoteApprovalRequest request,
    required HubApprovalOutcome outcome,
  }) {
    if (isLocalNode(request.nodeId)) {
      final local = _localAcpd;
      if (local == null || !local.isAvailable) {
        return 'On-device acpd-ffi engine is not available.';
      }
      unawaited(
        local
            .decideApproval(
              approvalId: request.approvalId,
              sessionId: request.sessionId,
              outcome: outcome,
            )
            .catchError((Object err) {
              debugPrint('[PdaController] Local approval decide failed: $err');
            }),
      );
      return null;
    }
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
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().setSessionConfig(
        sessionId: sessionId,
        configId: configId,
        value: value,
      );
      return;
    }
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
    if (isLocalNode(nodeId)) return;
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

  /// Toggles pure display visibility of model chain-of-thought (`thought` /
  /// `agent_thought`) blocks across transcripts and inline side branches.
  Future<void> setShowChainOfThought(bool enabled) async {
    if (_settings.showChainOfThought == enabled) return;
    _settings = _settings.copyWith(showChainOfThought: enabled);
    _notifyIfAlive();
    await _settingsStore.save(_settings);
  }

  Future<void> setPhoneUseEnabled(bool enabled) async {
    if (_settings.phoneUseEnabled == enabled) return;
    _settings = _settings.copyWith(phoneUseEnabled: enabled);
    _phoneUse.setEnabled(enabled);
    _notifyIfAlive();
    await _settingsStore.save(_settings);
    if (enabled) {
      unawaited(_phoneUse.refreshStatus());
    }
    if (_settings.shareAsRelayNode &&
        _transport.isConnected &&
        _transport.isRegisteredAsNode) {
      unawaited(_relayHostBridge.registerWithHub());
    }
  }

  /// Saves a per-model Auto-Compact policy (`ADR 0004`, `ADR 0009 v2`) under
  /// `agentId::modelId` and immediately pushes it to matching local sessions.
  Future<void> setModelCompactionPolicy({
    required String agentId,
    required String modelId,
    required ModelCompactionPolicy policy,
  }) async {
    final cleanAgent = agentId.trim();
    final cleanModel = modelId.trim();
    if (cleanAgent.isEmpty || cleanModel.isEmpty) return;
    _settings = _settings.withModelCompactionPolicy(
      agentId: cleanAgent,
      modelId: cleanModel,
      policy: policy,
    );
    _localAcpd?.syncCompactionPolicies(
      agentId: cleanAgent,
      modelId: cleanModel,
    );
    _notifyIfAlive();
    await _settingsStore.save(_settings);
  }

  /// Removes a saved per-model Auto-Compact policy by its canonical key
  /// (`agentId::modelId`) and reverts matching local sessions to provider
  /// native compaction.
  Future<void> removeModelCompactionPolicy(String key) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return;
    final parts = PdaSettings.parseCompactionModelKey(cleanKey);
    _settings = _settings.withoutModelCompactionPolicy(cleanKey);
    _localAcpd?.syncCompactionPolicies(
      agentId: parts.agentId,
      modelId: parts.modelId,
    );
    _notifyIfAlive();
    await _settingsStore.save(_settings);
  }

  /// Discovers known `(agentId, modelId)` pairs available on this phone from
  /// local provider metadata, cached ACP `configOptions`, and observed local
  /// session mirrors so Settings can offer a per-model `+ Add model` picker.
  List<LocalCompactionModelOption> discoverLocalCompactionModels() {
    final out = <LocalCompactionModelOption>[];
    final seen = <String>{};
    final agentNames = <String, String>{};

    void addModel({
      required String agentId,
      required String agentName,
      required String modelId,
      String? modelLabel,
    }) {
      final cleanAgent = agentId.trim();
      final cleanModel = modelId.trim();
      if (cleanAgent.isEmpty || cleanModel.isEmpty) return;
      final key = PdaSettings.compactionModelKey(cleanAgent, cleanModel);
      if (!seen.add(key)) return;
      final label = (modelLabel != null && modelLabel.trim().isNotEmpty)
          ? modelLabel.trim()
          : cleanModel;
      out.add((
        agentId: cleanAgent,
        agentName: agentName.trim().isNotEmpty ? agentName.trim() : cleanAgent,
        modelId: cleanModel,
        modelLabel: label,
      ));
    }

    void collectFromOptions({
      required String agentId,
      required String agentName,
      required List<HubRemoteConfigOption> options,
    }) {
      for (final opt in options) {
        final isModel =
            opt.category?.trim().toLowerCase() == 'model' ||
            opt.id.trim().toLowerCase() == 'model';
        if (!isModel) continue;
        for (final choice in opt.options) {
          addModel(
            agentId: agentId,
            agentName: agentName,
            modelId: choice.value,
            modelLabel: choice.name,
          );
        }
        if (opt.currentValue.trim().isNotEmpty) {
          addModel(
            agentId: agentId,
            agentName: agentName,
            modelId: opt.currentValue,
          );
        }
      }
    }

    final localAgents = agentsForNode(kLocalPhoneNodeId);
    for (final agent in localAgents) {
      final agentName = agent.name.trim().isNotEmpty
          ? agent.name.trim()
          : agent.id;
      agentNames[agent.id] = agentName;
      collectFromOptions(
        agentId: agent.id,
        agentName: agentName,
        options: cachedConfigOptionsForAgent(kLocalPhoneNodeId, agent.id),
      );
      for (final modelKey in agent.modelConfigOptions.keys) {
        addModel(
          agentId: agent.id,
          agentName: agentName,
          modelId: modelKey,
        );
      }
    }

    for (final mirror in _mirrors.mirrors.values) {
      if (mirror.nodeId != kLocalPhoneNodeId) continue;
      final agentId = mirror.header?.agentId.trim() ?? '';
      if (agentId.isEmpty) continue;
      final agentName = agentNames[agentId] ?? agentId;
      collectFromOptions(
        agentId: agentId,
        agentName: agentName,
        options: mirror.configOptions,
      );
    }

    return List<LocalCompactionModelOption>.unmodifiable(out);
  }

  /// Toggles exposing this phone's embedded `acpd-ffi` engine as a controllable
  /// Relay Node on the paired Hub (`node.register`).
  Future<void> setShareAsRelayNode(bool enabled) async {
    if (_settings.shareAsRelayNode == enabled) return;
    _settings = _settings.copyWith(shareAsRelayNode: enabled);
    if (!enabled) {
      _relayHostBridge.resetConnectionState(clearRoleError: true);
    }
    _notifyIfAlive();
    await _settingsStore.save(_settings);
    if (!_settings.isPaired) return;
    if (enabled) {
      if (_transport.isConnected) {
        await _relayHostBridge.registerWithHub();
      } else {
        await connect(preserveMirrors: true);
      }
    } else if (_transport.isConnected && _transport.isRegisteredAsNode) {
      // Reconnect as client-only so the Hub immediately drops this node from
      // peer presence lists.
      await _transport.disconnect(clearError: true);
      await connect(preserveMirrors: true);
    }
  }

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifyIfAlive();
  }

  List<HubRemoteCommandSummary> _localCommandsForAgent(String? agentId) {
    final merged = <HubRemoteCommandSummary>[];
    final seen = <String>{};
    final agents = _localAcpd?.localNode?.agents ?? const <HubRemoteAgent>[];
    for (final agent in agents) {
      if (agentId != null && agentId.isNotEmpty && agent.id != agentId) {
        continue;
      }
      for (final cmd in agent.availableCommands) {
        final key = cmd.name.trim().toLowerCase();
        if (key.isNotEmpty && seen.add(key)) {
          merged.add(cmd);
        }
      }
    }
    return List<HubRemoteCommandSummary>.unmodifiable(merged);
  }

  void _handleLocalEngineEnvelope(HubEnvelope env) {
    _handleEnvelope(env);
    _relayHostBridge.handleLocalEngineEnvelope(env);
  }

  void _handleRemoteHubEnvelope(HubEnvelope env) {
    if (_relayHostBridge.handleIncomingEnvelope(env)) {
      return;
    }
    final selfHubId = _settings.deviceId.trim();
    if (_localAcpd != null &&
        selfHubId.isNotEmpty &&
        env.nodeId == selfHubId) {
      return;
    }
    _handleEnvelope(env);
  }

  void _handleEnvelope(HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.ack:
        if (env.payload['detail'] == 'up_to_date') {
          final nodeId = env.nodeId ?? '';
          final sessionId = (env.payload['sessionId'] as String?) ?? '';
          if (nodeId.isNotEmpty) {
            _mirrors.handleSubscribeUpToDate(nodeId, sessionId);
          }
        }
      case HubMessageType.nodeInventory:
        if (env.nodeId == kLocalPhoneNodeId) {
          final sessions =
              _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[];
          _mirrors.syncHeadersFromInventory(kLocalPhoneNodeId, sessions);
        }
      case HubMessageType.sessionSnapshot:
        _mirrors.handleSessionSnapshot(env);
      case HubMessageType.sessionDelta:
        _logSessionDeltaErrors(env);
        _mirrors.handleSessionDelta(env);
      case HubMessageType.error:
        final code = (env.payload['code'] as String?)?.trim() ?? '';
        final message = (env.payload['message'] as String?)?.trim() ?? '';
        if (message.isNotEmpty || code.isNotEmpty) {
          final scope = isLocalNode(env.nodeId ?? '') ? 'local' : 'sync';
          final prefix = code.isNotEmpty ? '[$code] ' : '';
          _diagnosticsLog.error(scope, 'Hub error: $prefix$message');
        }
      case HubMessageType.approvalRequested:
      case HubMessageType.approvalRequestAlias:
        _mirrors.handleApprovalRequested(env);
      case HubMessageType.approvalResolved:
        _mirrors.handleApprovalResolved(env);
      case HubMessageType.sessionBranchDisposed:
        _mirrors.handleBranchDisposed(env);
      default:
        break;
    }
  }

  void _logSessionDeltaErrors(HubEnvelope env) {
    final ops = env.payload['ops'];
    if (ops is! List || ops.isEmpty) return;
    final nodeId = (env.nodeId ?? '').trim();
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final scope = isLocalNode(nodeId) ? 'local' : 'sync';
    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      final op = (rawOp['op'] as String?)?.trim();
      if (op != 'status_update') continue;
      final status = (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status != 'error') continue;
      final detail = (rawOp['detail'] as String?)?.trim() ?? '';
      final sidLabel = sessionId.isNotEmpty ? ' ($sessionId)' : '';
      _diagnosticsLog.error(
        scope,
        'Session error$sidLabel: ${detail.isNotEmpty ? detail : 'unknown error'}',
      );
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
    _localRuntimeInstaller.removeListener(_notifyIfAlive);
    if (_ownsLocalRuntimeInstaller) {
      _localRuntimeInstaller.dispose();
    }
    _selfUpdater.removeListener(_notifyIfAlive);
    if (_ownsSelfUpdater) {
      _selfUpdater.dispose();
    }
    _keepAlive.removeListener(_notifyIfAlive);
    if (_ownsKeepAlive) {
      _keepAlive.dispose();
    }
    _phoneUse.removeListener(_notifyIfAlive);
    if (_ownsPhoneUse) {
      _phoneUse.dispose();
    }
    unawaited(_localChangeSub?.cancel());
    unawaited(_localEnvelopeSub?.cancel());
    _relayHostBridge.dispose();
    unawaited(_mcpServer.close());
    _localAcpd?.dispose();
    _transport.dispose();
    super.dispose();
  }

  Future<PdaMcpToolResult> _callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) async {
    if (!_transport.isConnected) {
      return PdaMcpToolResult.error(
        HttpStatus.serviceUnavailable,
        'Not connected to Relay Hub.',
      );
    }
    final nextChain = <String>[
      ...delegationChain,
      if (!delegationChain.contains(kLocalPhoneNodeId)) kLocalPhoneNodeId,
    ];
    final waitForTurn =
        toolName == 'polyglot_send_to_session' && args['waitForTurn'] == true;
    final requestedTimeoutSec = args['timeoutSec'] is num
        ? (args['timeoutSec']! as num).toInt()
        : 120;
    final timeout = waitForTurn
        ? Duration(seconds: (requestedTimeoutSec + 15).clamp(20, 620))
        : const Duration(seconds: 30);

    final env = HubEnvelope(
      type: HubMessageType.nodeMcpCall,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'toolName': toolName,
        'args': args,
        'callerNodeId': kLocalPhoneNodeId,
        if (callerSessionId != null && callerSessionId.isNotEmpty)
          'callerSessionId': callerSessionId,
        if (nextChain.isNotEmpty) 'delegationChain': nextChain,
      },
    );
    try {
      final ack = await _transport.sendCorrelatedRpc(
        env,
        timeout: timeout,
        timeoutMessage:
            'Timed out invoking remote MCP tool "$toolName" on $nodeId.',
      );
      final statusCode = ack['statusCode'] is num
          ? (ack['statusCode']! as num).toInt()
          : (ack['ok'] == false
                ? HttpStatus.internalServerError
                : HttpStatus.ok);
      final rawBody = ack['body'];
      final body = rawBody is Map
          ? rawBody.map((k, v) => MapEntry(k.toString(), v))
          : Map<String, Object?>.of(ack);
      return PdaMcpToolResult(statusCode: statusCode, body: body);
    } on HubRelayException catch (err) {
      final status = err.code == 'node_offline'
          ? HttpStatus.serviceUnavailable
          : HttpStatus.badGateway;
      return PdaMcpToolResult.error(status, err.message);
    }
  }

  Future<RemoteSessionEntriesPage?> _fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async {
    if (!_transport.isConnected) return null;
    try {
      return await _transport.fetchRemoteSessionEntriesPage(
        nodeId: nodeId,
        sessionId: sessionId,
        limit: limit,
      );
    } catch (_) {
      return null;
    }
  }

  Future<String?> _waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) async {
    if (_disposed) return null;
    subscribeSession(kLocalPhoneNodeId, sessionId);
    final completer = Completer<String?>();
    var sawActive = false;

    String? extractLastReply() {
      final mirror = _mirrors.mirrorFor(kLocalPhoneNodeId, sessionId);
      if (mirror != null) {
        for (var i = mirror.entries.length - 1; i >= 0; i--) {
          final e = mirror.entries[i];
          if ((e.type == 'assistant_message' ||
                  e.type == 'agent_message' ||
                  e.type == 'assistant') &&
              e.text.trim().isNotEmpty) {
            return e.text.trim();
          }
        }
      }
      final rec = _localAcpd?.sessionStore.records[sessionId];
      if (rec != null) {
        for (var i = rec.entries.length - 1; i >= 0; i--) {
          final e = rec.entries[i];
          final t = e['type'] as String?;
          final txt = e['text'] as String?;
          if ((t == 'assistant_message' ||
                  t == 'agent_message' ||
                  t == 'assistant') &&
              txt != null &&
              txt.trim().isNotEmpty) {
            return txt.trim();
          }
        }
      }
      return null;
    }

    late final VoidCallback listener;
    listener = () {
      if (completer.isCompleted || _disposed) return;
      final resolved = resolveRunStatus(kLocalPhoneNodeId, sessionId);
      if (resolved.isActive) {
        sawActive = true;
        return;
      }
      if (sawActive &&
          (resolved.phase == PdaRunPhase.idle ||
              resolved.phase == PdaRunPhase.error)) {
        completer.complete(extractLastReply() ?? '');
      }
    };

    addListener(listener);
    try {
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } finally {
      removeListener(listener);
    }
  }
}

final class _PdaControllerMcpDelegate implements PdaMcpDelegate {
  const _PdaControllerMcpDelegate(this._controller);

  final PdaController _controller;

  @override
  String get appVersion {
    final v = _controller.selfUpdater.localVersion.versionName.trim();
    return v.isNotEmpty ? v : '0.1.0';
  }

  @override
  bool get isHubConnected => _controller.isConnected;

  @override
  String get localDeviceName => _controller.settings.deviceName;

  @override
  String get localWorkspacesDir => _controller._localAcpd?.workspacesDir ?? '';

  @override
  List<HubNodeInfo> get allNodes => _controller.nodes;

  @override
  HubNodeInfo? get localNode => _controller.localNode;

  @override
  Map<String, LocalSessionRecord> get localSessionRecords =>
      _controller._localAcpd?.sessionStore.records ??
      const <String, LocalSessionRecord>{};

  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _controller.mirrorFor(nodeId, sessionId);

  @override
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      _controller.runtimeStateFor(nodeId, sessionId).plan;

  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {
    _controller._mirrors.updatePlan(kLocalPhoneNodeId, sessionId, steps);
    _controller._localAcpd?.sessionStore.recordPlanUpdate(sessionId, steps);
  }

  @override
  Future<void> addLocalProject({required String rootPath, String? name}) =>
      _controller.addLocalProject(rootPath: rootPath, name: name);

  @override
  Future<HubRemoteSession> createSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    bool bypassPermissions = false,
  }) => _controller.createRemoteSession(
    nodeId: nodeId,
    agentId: agentId,
    projectId: projectId,
    workspacePath: workspacePath,
    title: title,
    bypassPermissions: bypassPermissions,
  );

  @override
  Future<void> deleteLocalSession(String sessionId) =>
      _controller._requireLocalAcpd().deleteSession(sessionId);

  @override
  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) => _controller._requireLocalAcpd().updateSessionMetadata(
    sessionId: sessionId,
    title: title,
    pinned: pinned,
  );

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
  }) => _controller.sendMessage(
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    rawInput: prompt,
  );

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) => _controller._waitForLocalTurnCompletion(
    sessionId: sessionId,
    timeout: timeout,
  );

  @override
  Future<PdaMcpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) => _controller._callRemoteMcpTool(
    nodeId: nodeId,
    toolName: toolName,
    args: args,
    callerSessionId: callerSessionId,
    delegationChain: delegationChain,
  );

  @override
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) => _controller._fetchRemoteEntriesFallback(
    nodeId: nodeId,
    sessionId: sessionId,
    limit: limit,
  );
}
