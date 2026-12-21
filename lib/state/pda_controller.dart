import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'local_linux_container.dart';
import 'local_runtime_installer.dart';
import 'pda_diagnostics_log.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_self_updater.dart';
import 'pda_session_mirror.dart';
import 'pda_settings_store.dart';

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
    bool autoReconnect = true,
    bool enableLocalAcpd = true,
  }) : _settingsStore = settingsStore ?? FilePdaSettingsStore(),
       _diagnosticsLog = diagnosticsLog ?? PdaDiagnosticsLog.instance {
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
        _notifyIfAlive();
      });
      _localEnvelopeSub = _localAcpd!.envelopeStream.listen(_handleEnvelope);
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
      onSubscribeUpToDate: _mirrors.handleSubscribeUpToDate,
      onNodeInventorySessions: _mirrors.syncHeadersFromInventory,
      onTeardown: ({required preserveMirrors}) {
        _knownOnlineRemoteNodeIds.clear();
        if (!preserveMirrors) {
          _mirrors.clear();
        }
      },
      onUnexpectedDisconnect: () {
        _diagnosticsLog.warn(
          'sync',
          'Hub WebSocket disconnected unexpectedly; marking mirrors for resync',
        );
        _mirrors.beginReconnectResyncAll();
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
      onUnhandledEnvelope: _handleEnvelope,
    );
  }

  final PdaSettingsStore _settingsStore;
  final PdaDiagnosticsLog _diagnosticsLog;
  LocalAcpdService? _localAcpd;
  late final LocalRuntimeInstaller _localRuntimeInstaller;
  late final bool _ownsLocalRuntimeInstaller;
  late final PdaSelfUpdater _selfUpdater;
  late final bool _ownsSelfUpdater;
  late final PdaKeepAliveCoordinator _keepAlive;
  late final bool _ownsKeepAlive;
  bool _terminalBusy = false;
  String _terminalBusyLabel = '';
  StreamSubscription<void>? _localChangeSub;
  StreamSubscription<HubEnvelope>? _localEnvelopeSub;
  late final HubClientTransport _transport;
  late final PdaSessionMirrorStore _mirrors;

  PdaSettings _settings = const PdaSettings();
  List<HubNodeInfo>? _nodesOverride;
  final Set<String> _knownOnlineRemoteNodeIds = <String>{};
  bool _initialized = false;
  bool _localOnlyMode = false;
  bool _pairingInFlight = false;
  bool _healthCheckInFlight = false;
  bool _disposed = false;
  String? _actionError;

  PdaSettings get settings => _settings;
  PdaDiagnosticsLog get diagnosticsLog => _diagnosticsLog;
  PdaKeepAliveCoordinator get keepAlive => _keepAlive;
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
  LocalRuntimeStatus get localRuntimeStatus =>
      _localAcpd?.runtimeStatus ?? const LocalRuntimeStatus();
  LocalLinuxContainerStatus get localLinuxContainerStatus =>
      _localAcpd?.linuxContainerStatus ?? const LocalLinuxContainerStatus();
  bool get prootDisableSeccomp => _localAcpd?.prootDisableSeccomp ?? false;
  LocalRuntimeInstaller get localRuntimeInstaller => _localRuntimeInstaller;
  PdaSelfUpdater get selfUpdater => _selfUpdater;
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
      localDeviceName: _settings.deviceName,
      registerAsNode: false,
    );
  }

  /// Loads persisted settings and initiates the Relay Hub connection when
  /// already paired.
  Future<void> init({bool autoConnect = true}) async {
    if (_initialized) return;
    _settings = await _settingsStore.load();
    _keepAlive.setTier(sleepTier);
    unawaited(_keepAlive.refreshPlatformStatus());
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
      _localOnlyMode = false;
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
    _transport.clearLastHealth();
    _mirrors.clear();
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
      final currentOnline = <String>{
        for (final node in _transport.allNodes)
          if (node.online && !isLocalNode(node.nodeId)) node.nodeId,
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
    bool bypassPermissions = false,
  }) async {
    if (isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().createSession(
        agentId: agentId,
        projectId: projectId,
        workspacePath: workspacePath,
        title: title,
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
      if (resolved.isActive ||
          resolved.phase == PdaRunPhase.needsApproval ||
          s.status == 'running' ||
          s.status == 'connecting' ||
          s.status == 'needs_permission') {
        activeLocalTurns++;
        if (activeLabel.isEmpty) {
          activeLabel = resolved.label;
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

  /// Dispatches a user prompt, `/compact`, or inline `!` / `!!` shell
  /// command to `(nodeId, sessionId)`.
  Future<void> sendMessage({
    required String nodeId,
    required String sessionId,
    required String rawInput,
    String dispatchMode = 'normal',
    bool forceInterrupt = false,
  }) async {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return;

    if (trimmed == '/compact' || trimmed.startsWith('/compact ')) {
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

    if (trimmed.startsWith('!')) {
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

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifyIfAlive();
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
    unawaited(_localChangeSub?.cancel());
    unawaited(_localEnvelopeSub?.cancel());
    _localAcpd?.dispose();
    _transport.dispose();
    super.dispose();
  }
}
