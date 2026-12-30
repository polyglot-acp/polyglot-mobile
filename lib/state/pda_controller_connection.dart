part of 'pda_controller.dart';

/// Local runtime proxy methods, Hub pairing, connection, and app lifecycle
/// handlers for [PdaController].
extension PdaControllerConnection on PdaController {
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
    final local = _requireLocalAcpd();
    _containerInstallCount++;
    _syncKeepAliveWorkload();
    try {
      return await local.installLinuxContainer(
        url: url,
        expectedSha256: expectedSha256,
        onProgress: onProgress,
        onLog: onLog,
      );
    } finally {
      _containerInstallCount = _containerInstallCount > 0
          ? _containerInstallCount - 1
          : 0;
      _syncKeepAliveWorkload();
    }
  }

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
  }) async {
    final local = _requireLocalAcpd();
    _providerAuthCount++;
    _providerAuthLabel = 'Signing in to $providerId in browser';
    _syncKeepAliveWorkload();
    try {
      return await local.authenticateProvider(
        providerId: providerId,
        methodId: methodId,
        meta: meta,
        logoutFirst: logoutFirst,
      );
    } finally {
      _providerAuthCount = _providerAuthCount > 0 ? _providerAuthCount - 1 : 0;
      if (_providerAuthCount == 0) {
        _providerAuthLabel = '';
      }
      _syncKeepAliveWorkload();
    }
  }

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
      if (isLocalNode(nodeId)) {
        for (final node in override) {
          if (isLocalNode(node.nodeId)) return node;
        }
      }
      return null;
    }
    final local = _localAcpd?.localNode;
    if (local != null && isLocalNode(nodeId)) return local;
    return _transport.nodeById(nodeId);
  }

  /// Replaces the visible node inventory in deterministic widget tests and
  /// notifies listeners (simulating `node.inventory` / heartbeat updates).
  @visibleForTesting
  void setNodesForTesting(List<HubNodeInfo>? nodes) {
    _nodesOverride = nodes == null ? null : List<HubNodeInfo>.unmodifiable(nodes);
    _notifyNodesChanged();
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
    final tenantReady = _configureKnowledgeTenant();
    unawaited(tenantReady);
    unawaited(_initVoiceState());
    unawaited(_keepAlive.refreshPlatformStatus());
    unawaited(_phoneUse.refreshStatus());
    unawaited(refreshRoomPack());
    _initialized = true;
    _notifyNodesChanged(includeSettings: true);
    if (_localAcpd != null) {
      unawaited(
        _localAcpd!.init().then((_) {
          if (!_disposed) {
            unawaited(refreshRoomPack());
          }
        }),
      );
    }
    if (autoConnect && _settings.isPaired) {
      unawaited(
        tenantReady.then((_) {
          if (!_disposed && _settings.isPaired) {
            return connect();
          }
        }),
      );
    }
  }

  Future<void> _configureKnowledgeTenant() async {
    if (!_ownsKnowledgeService) return;
    try {
      final supportDir = await _knowledgeSupportDirProvider();
      if (_disposed) return;
      final scope = _settings.isPaired
          ? KnowledgeTenantScope(
              hubServerUrl: _settings.serverUrl,
              userId: _settings.deviceId,
            )
          : const KnowledgeTenantScope();
      await _knowledgeService.configureTenant(
        storageRootDir: supportDir.path,
        tenant: scope,
      );
      if (!_disposed && _transport.isConnected) {
        _knowledgeService.handleHubConnected();
      }
    } catch (_) {
      // Best-effort startup load; safe when path_provider is absent in tests.
    }
  }

  Future<void> _initVoiceState() async {
    try {
      final loadedKey = await _voiceSecretStore.loadApiKey();
      if (_disposed) return;
      _voiceSttApiKey = loadedKey;
      await _voiceStore.load();
      if (_disposed) return;
      await _voiceStore.setMaxBudgetBytes(
        _settings.voiceCacheMaxMb * 1024 * 1024,
      );
      if (!_disposed) {
        _notifySettingsChanged();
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
      return await _transport.testConnection(serverUrl);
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
      await _configureKnowledgeTenant();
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
      _notifyNodesChanged(includeSettings: true);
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
    _mirrors.clearRemoteMirrors(localIdentity: localNodeIdentity);
    _settings = _settings.clearPairing();
    _localOnlyMode = false;
    _actionError = null;
    await _settingsStore.save(_settings);
    await _configureKnowledgeTenant();
    _notifyNodesChanged(includeSettings: true);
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
    _voiceCancelEpoch.value++;
    unawaited(stopVoicePlayback());
    unawaited(_voiceAudioBridge.cancelRecording());
    unawaited(_localAcpd?.flushPersistedSessions());
    unawaited(_knowledgeService.flush());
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
    unawaited(refreshRoomPack());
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
      _sendRemoteSubscribe(
        target.nodeId,
        target.sessionId,
        trigger: HubSubscribeTrigger.auto,
        fromSeq: target.fromSeq,
        autoReason: 'app_resumed',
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

}
