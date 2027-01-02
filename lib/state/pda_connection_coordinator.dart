import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import '../knowledge/mobile_knowledge_service.dart';
import '../knowledge/mobile_knowledge_store.dart';
import 'lan_direct_hub_connector.dart';
import 'lan_mdns_discovery.dart';
import 'local_acpd_service.dart';
import 'local_linux_container.dart';
import 'pda_diagnostics_log.dart';
import 'pda_direct_transport_router.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_peer_identity_store.dart';
import 'pda_peer_trust_store.dart';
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
    required this._peerIdentityStore,
    required this._peerTrustStore,
    required this._peerTrustSyncClient,
    required this._getPeerRouteCoordinator,
    required this._usesExternalRouteCoordinator,
    this._getLanMdnsDiscovery,
    this._onIrohHasBoundEndpoint,
    this._onIrohPrewarmEndpoint,
    this._onIrohNotifyNetworkChanged,
    this._onIrohCloseEndpoint,
    required this._isDisposed,
    required this._getSettings,
    required this._replaceSettings,
    required this._saveSettings,
    required this._getLocalNodeIdentity,
    required this._isLocalNode,
    required this._getTransport,
    required this._getDirectRouter,
    required this._resetRelayHostConnectionState,
    required this._sendRemoteSubscribe,
    required this._handleSubscribeUpToDate,
    required this._handleDirectPeerEnvelope,
    required this._syncKeepAliveWorkload,
    required this._trackContainerInstall,
    required this._trackProviderAuth,
    required this._refreshRoomPack,
    required this._handleVoiceBackgrounded,
    required this._notifyNodesChanged,
    required this._notifySettingsChanged,
    this.handoverVerifyTimeout = const Duration(seconds: 5),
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
  final PdaPeerIdentityStore _peerIdentityStore;
  final PdaPeerTrustStore _peerTrustStore;
  final PdaPeerTrustSyncClient _peerTrustSyncClient;
  final PeerRouteCoordinator Function() _getPeerRouteCoordinator;
  final bool _usesExternalRouteCoordinator;
  final LanMdnsDiscoveryService? Function()? _getLanMdnsDiscovery;
  final bool Function()? _onIrohHasBoundEndpoint;
  final Future<void> Function({String? relayUrl})? _onIrohPrewarmEndpoint;
  final Future<void> Function()? _onIrohNotifyNetworkChanged;
  final Future<void> Function({String reason})? _onIrohCloseEndpoint;
  final Duration handoverVerifyTimeout;
  final bool Function() _isDisposed;
  final PdaSettings Function() _getSettings;
  final void Function(PdaSettings next) _replaceSettings;
  final Future<void> Function([PdaSettings? next]) _saveSettings;
  final LocalNodeIdentity Function() _getLocalNodeIdentity;
  final bool Function(String nodeId) _isLocalNode;
  final HubClientTransport Function() _getTransport;
  final PdaDirectTransportRouter Function() _getDirectRouter;
  final void Function({bool clearRoleError}) _resetRelayHostConnectionState;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    String? autoReason,
  })
  _sendRemoteSubscribe;
  final void Function(String nodeId, String sessionId) _handleSubscribeUpToDate;
  final void Function(HubEnvelope env, {required String boundNodeId})
  _handleDirectPeerEnvelope;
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
  final Set<String> _activeDirectLinkNodeIds = <String>{};
  final Set<HubTransportKind> _registeredDirectConnectorKinds =
      <HubTransportKind>{};
  final Set<String> _refreshedUnknownPeerKeys = <String>{};
  final Set<void Function()> _activeHandoverCancelers = <void Function()>{};
  final Map<String, Future<HubBoundLink?>> _inFlightPeerProbes =
      <String, Future<HubBoundLink?>>{};
  Future<void>? _idleIrohRebindInFlight;
  Future<void>? _peerSyncInFlight;
  int _peerSyncInFlightEpoch = -1;
  int _pairingEpoch = 0;
  int _managedRelayLinkSeq = 0;
  _ManagedRelayTransportFrameChannel? _managedRelayChannel;
  HubBoundLink? _managedRelayFallbackLink;
  String? _peerKeyUnsupportedServerUrl;
  String? _trustedPeersUnsupportedServerUrl;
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
    final relayRemote = local != null && identity.isPaired
        ? transport.remoteNodes(localNodeId: identity.pairedDeviceId)
        : transport.allNodes;
    final remote = _getDirectRouter().mergeRemoteNodes(relayRemote);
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
    final relayNode = _getTransport().nodeById(nodeId);
    final router = _getDirectRouter();
    if (router.activeDirectLinkFor(nodeId) != null) {
      final merged = router.mergeRemoteNodes(
        relayNode != null ? <HubNodeInfo>[relayNode] : const <HubNodeInfo>[],
      );
      for (final node in merged) {
        if (node.nodeId == nodeId) return node;
      }
    }
    return relayNode;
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
      _pairingEpoch++;
      _peerKeyUnsupportedServerUrl = null;
      _trustedPeersUnsupportedServerUrl = null;
      _refreshedUnknownPeerKeys.clear();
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
    _getDirectRouter().detachAllDirectLinks(
      reason: 'disconnected',
      clearInventories: true,
      cancelTransfers: true,
    );
    await _clearAllDirectLinks();
    await _onIrohCloseEndpoint?.call(reason: 'disconnected');
    detachManagedRelayFallbackLink(reason: 'disconnected');
    await _getTransport().disconnect(clearError: true);
  }

  /// Clears stored pairing credentials, remote peer trust cache, and active
  /// direct peer routes cleanly.
  ///
  /// Policy:
  /// - Increments [_pairingEpoch] first so any in-flight sync/absorption from
  ///   the previous Hub aborts before touching the trust store.
  /// - Snapshots all active remote peer node IDs BEFORE disconnecting the
  ///   Relay transport so every direct link is terminated cleanly.
  /// - Remote trusted peers and `revocationEpoch` in [PdaPeerTrustStore] are
  ///   cleared completely so re-pairing against a fresh Hub server starts with
  ///   a clean epoch baseline.
  /// - The device's Keystore-backed Ed25519 identity in [PdaPeerIdentityStore]
  ///   is intentionally preserved across unpair/re-pair cycles so hardware-bound
  ///   device identity remains stable.
  Future<void> unpair() async {
    _pairingEpoch++;
    final transport = _getTransport();
    final peerNodeIds = _collectRemotePeerNodeIds(transport);
    final routeCoordinator = _getPeerRouteCoordinator();
    _getDirectRouter().detachAllDirectLinks(
      reason: 'unpaired',
      clearInventories: true,
      cancelTransfers: true,
    );
    for (final nodeId in peerNodeIds) {
      await routeCoordinator.clearDirectLink(nodeId);
    }
    await routeCoordinator.clearAllLinks(closeFallbackLink: false);
    _activeDirectLinkNodeIds.clear();
    await _onIrohCloseEndpoint?.call(reason: 'unpaired');
    detachManagedRelayFallbackLink(reason: 'unpaired');
    await transport.disconnect(clearError: true, clearConfig: true);
    _resetRelayHostConnectionState(clearRoleError: true);
    transport.clearLastHealth();
    _peerKeyUnsupportedServerUrl = null;
    _trustedPeersUnsupportedServerUrl = null;
    _refreshedUnknownPeerKeys.clear();
    await _peerTrustStore.resetAll();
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
    unawaited(_onIrohNotifyNetworkChanged?.call());
    _syncKeepAliveWorkload();
    final directRouter = _getDirectRouter();
    final relayConnected = _getTransport().isConnected;
    if (_getSettings().isPaired) {
      if (!relayConnected) {
        _diagnosticsLog.info(
          'sync',
          'App resumed while disconnected; triggering reconnect',
        );
        unawaited(connect(preserveMirrors: true));
      } else {
        unawaited(refreshNodes());
      }
    }
    if (!relayConnected && !directRouter.hasAnyDirectLink) return;
    _scheduleDirectProbesForOnlineTrustedPeers(trigger: ProbeTrigger.startup);
    final targets = _mirrors.resubscribeTargets();
    final reachableTargets = <({String nodeId, String sessionId, int? fromSeq})>[
      for (final target in targets)
        if (!_isLocalNode(target.nodeId) &&
            directRouter.isNodeReachable(target.nodeId))
          target,
    ];
    if (reachableTargets.isNotEmpty) {
      _diagnosticsLog.info(
        'sync',
        'App resumed; re-subscribing ${reachableTargets.length} remote session(s)',
      );
    }
    for (final target in reachableTargets) {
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
      for (final node in transport.allNodes) {
        if (!node.online || _isLocalNode(node.nodeId)) continue;
        if ((node.peerPublicKey?.trim().isNotEmpty ?? false) ||
            (node.directHints?.isNotEmpty ?? false)) {
          unawaited(_absorbOnlineHubNode(node));
        }
      }
      _knowledgeService.handleNodesUpdated();
    }
    _notifyNodesChanged();
  }

  // ---------------------------------------------------------------------------
  // PLG-41 Peer Identity Sync, Trust Absorption & Multi-Transport Routing
  // ---------------------------------------------------------------------------

  /// Attaches a managed [HubBoundLink] wrapping the single active
  /// [HubClientTransport] as [PeerRouteCoordinator.fallbackLink] so direct
  /// probing and failover reuse the existing Relay WebSocket without opening
  /// unmanaged duplicate `/v1/ws` connections.
  void attachManagedRelayFallbackLink({String? endpointLabel}) {
    if (_isDisposed()) return;
    detachManagedRelayFallbackLink(reason: 'replaced');
    final transport = _getTransport();
    final channel = _ManagedRelayTransportFrameChannel(
      channelId: 'managed-relay-ws-${++_managedRelayLinkSeq}',
      isTransportConnected: () => !_isDisposed() && transport.isConnected,
      sendEnvelope: transport.sendIfOpen,
      networkId: _getPeerRouteCoordinator().currentNetworkId,
    );
    final link = HubBoundLink(
      frameChannel: channel,
      networkId: _getPeerRouteCoordinator().currentNetworkId,
      endpointLabel: endpointLabel,
    );
    _managedRelayChannel = channel;
    _managedRelayFallbackLink = link;
    _getPeerRouteCoordinator().setFallbackLink(link);
  }

  /// Detaches the managed Relay fallback link from [PeerRouteCoordinator] and
  /// closes its adapter stream controllers cleanly.
  void detachManagedRelayFallbackLink({String? reason}) {
    final prevChannel = _managedRelayChannel;
    final prevLink = _managedRelayFallbackLink;
    _managedRelayChannel = null;
    _managedRelayFallbackLink = null;
    final coordinator = _getPeerRouteCoordinator();
    if (prevLink != null && identical(coordinator.fallbackLink, prevLink)) {
      coordinator.setFallbackLink(null);
    }
    if (prevChannel != null) {
      unawaited(prevChannel.detach(reason: reason));
    }
  }

  /// Tracks direct-link membership whenever [PeerRouteCoordinator] commits a
  /// route switch so teardown (`disconnect` / `unpair` / `dispose`) never
  /// misses any active peer-pinned link.
  void handleRouteSwitched(PeerRouteSwitchedEvent event) {
    if (event.activeKind.isDirect) {
      _activeDirectLinkNodeIds.add(event.nodeId);
    } else {
      _activeDirectLinkNodeIds.remove(event.nodeId);
    }
    _getDirectRouter().handleRouteSwitched(event);
  }

  Set<String> _collectRemotePeerNodeIds(HubClientTransport transport) =>
      <String>{
        ..._activeDirectLinkNodeIds,
        for (final record in _peerTrustStore.records)
          if (!_isLocalNode(record.nodeId)) record.nodeId,
        for (final node in transport.allNodes)
          if (!_isLocalNode(node.nodeId)) node.nodeId,
        ..._knownOnlineRemoteNodeIds,
      };

  Future<void> _clearAllDirectLinks() async {
    final routeCoordinator = _getPeerRouteCoordinator();
    final peerNodeIds = _collectRemotePeerNodeIds(_getTransport());
    for (final nodeId in peerNodeIds) {
      await routeCoordinator.clearDirectLink(nodeId);
    }
    _activeDirectLinkNodeIds.clear();
  }

  /// Cancels any pending handover verification timers and detaches the managed
  /// Relay fallback adapter on controller disposal.
  void dispose() {
    _pairingEpoch++;
    final cancelers = _activeHandoverCancelers.toList(growable: false);
    _activeHandoverCancelers.clear();
    for (final cancel in cancelers) {
      cancel();
    }
    detachManagedRelayFallbackLink(reason: 'disposed');
    _activeDirectLinkNodeIds.clear();
    _refreshedUnknownPeerKeys.clear();
    _knownOnlineRemoteNodeIds.clear();
  }

  /// Registers a pluggable transport connector (e.g. `PLG-42` LAN Direct or
  /// `PLG-43` iroh P2P) on the active [PeerRouteCoordinator].
  void registerTransportConnector(HubTransportConnector connector) {
    _getPeerRouteCoordinator().registerConnector(connector);
    if (connector.kind.isDirect) {
      _registeredDirectConnectorKinds.add(connector.kind);
    }
  }

  /// Returns the active [HubTransportKind] currently serving [nodeId], or
  /// [HubTransportKind.relayWs] when the Relay Hub WebSocket is connected and
  /// no peer-pinned direct link is active.
  HubTransportKind? activeTransportKindFor(String nodeId) {
    final routed = _getPeerRouteCoordinator().activeKindFor(nodeId);
    if (routed != null) return routed;
    if (_getTransport().isConnected) {
      return HubTransportKind.relayWs;
    }
    return null;
  }

  /// Builds a [PeerRouteCandidate] for [nodeId] strictly anchored on
  /// authoritative [PdaPeerTrustStore] trust records (`PLG-41`).
  ///
  /// Security invariants:
  /// - When [nodeId] is NOT present in [PdaPeerTrustStore] (untrusted or
  ///   revoked), returns ONLY `{nodeId, deviceId, networkId}` with
  ///   `peerPublicKey == null` and `directHints == null`, preventing unverified
  ///   or revoked presence advertisements from reaching direct connectors.
  /// - When trusted, always prefers the authoritative `trusted.certFingerprint`
  ///   over unverified live presence `directHints.certFingerprint` and ignores
  ///   live hints if `liveNode.peerPublicKey` conflicts with `trusted`.
  PeerRouteCandidate buildRouteCandidateFor(
    String nodeId, {
    String? networkId,
  }) {
    final trimmed = nodeId.trim();
    final effectiveNetwork =
        networkId ?? _getPeerRouteCoordinator().currentNetworkId;
    final liveNode = nodeById(trimmed);
    final trusted = _peerTrustStore.byNodeId(trimmed);

    if (trusted == null) {
      final liveDevId = liveNode?.deviceId.trim() ?? '';
      return PeerRouteCandidate(
        nodeId: trimmed,
        deviceId: liveDevId.isEmpty ? null : liveDevId,
        networkId: effectiveNetwork,
      );
    }

    final liveKey = liveNode?.peerPublicKey?.trim() ?? '';
    final liveMatchesTrusted =
        liveNode != null &&
        (liveKey.isEmpty || liveKey == trusted.peerPublicKey);
    final liveHints = liveMatchesTrusted ? liveNode.directHints : null;
    final cachedHints = trusted.toDirectHints(subnetKey: effectiveNetwork);
    final mergedLanAddrs = <String>[
      if (liveHints != null) ...liveHints.lanAddrs,
      ...cachedHints.lanAddrs,
    ];
    final mergedHints = PeerDirectHints(
      lanAddrs: mergedLanAddrs,
      irohEndpointId: liveHints?.irohEndpointId ?? cachedHints.irohEndpointId,
      irohRelayUrl: liveHints?.irohRelayUrl ?? cachedHints.irohRelayUrl,
      certFingerprint: trusted.certFingerprint ?? liveHints?.certFingerprint,
    );
    return PeerRouteCandidate(
      nodeId: trimmed,
      deviceId: trusted.deviceId.isNotEmpty
          ? trusted.deviceId
          : (liveNode != null && liveNode.deviceId.isNotEmpty
                ? liveNode.deviceId
                : null),
      peerPublicKey: trusted.peerPublicKey,
      directHints: mergedHints.isNotEmpty ? mergedHints : null,
      networkId: effectiveNetwork,
    );
  }

  /// Runs an event-driven Happy Eyeballs route probe for [nodeId].
  ///
  /// When fast unicast LAN probing (`800 ms` budget inside
  /// [PeerRouteCoordinator]) does not establish a `lanDirect` link, and either
  /// the Relay Hub is currently offline or [trigger] is [ProbeTrigger.manual],
  /// runs a single bounded (`<= 1500 ms`) on-demand mDNS/NSD discovery pass
  /// OUTSIDE the `800 ms` unicast timeout, injects any `fp`-matched endpoint
  /// into a fresh trust-anchored candidate, and re-probes with
  /// `bypassNegativeCache: true`.
  Future<HubBoundLink?> probePeerRoute(
    String nodeId, {
    ProbeTrigger trigger = ProbeTrigger.manual,
    bool bypassNegativeCache = false,
  }) async {
    if (_isDisposed()) return null;
    final trimmed = nodeId.trim();
    if (trimmed.isEmpty) return null;

    if (trigger != ProbeTrigger.networkChanged &&
        trigger != ProbeTrigger.manual &&
        !bypassNegativeCache) {
      final existingProbe = _inFlightPeerProbes[trimmed];
      if (existingProbe != null) {
        return existingProbe;
      }
    }

    final probeFuture = _runProbePeerRoute(
      trimmed,
      trigger: trigger,
      bypassNegativeCache: bypassNegativeCache,
    );
    _inFlightPeerProbes[trimmed] = probeFuture;
    return probeFuture.whenComplete(() {
      if (identical(_inFlightPeerProbes[trimmed], probeFuture)) {
        _inFlightPeerProbes.remove(trimmed);
      }
    });
  }

  Future<HubBoundLink?> _runProbePeerRoute(
    String trimmed, {
    required ProbeTrigger trigger,
    required bool bypassNegativeCache,
  }) async {
    final startEpoch = _pairingEpoch;
    if (trigger == ProbeTrigger.manual) {
      await _rebindIdleIrohEndpointIfNeeded(
        reason: 'manual_reconnect_rebind',
        prewarmAfterClose: true,
      );
      if (_isDisposed() || _pairingEpoch != startEpoch) return null;
    }
    final coordinator = _getPeerRouteCoordinator();
    final candidate = buildRouteCandidateFor(trimmed);
    final initialLink = await coordinator.probeRoute(
      candidate,
      trigger: trigger,
      bypassNegativeCache: bypassNegativeCache,
    );
    if (_isDisposed() || _pairingEpoch != startEpoch) return initialLink;
    if (initialLink != null && initialLink.kind.isDirect) {
      return initialLink;
    }

    final mdns = _getLanMdnsDiscovery?.call();
    final lanConnectorRegistered =
        _registeredDirectConnectorKinds.contains(HubTransportKind.lanDirect) ||
        _usesExternalRouteCoordinator;
    final hubOffline = !_getTransport().isConnected;
    final allowMdns =
        mdns != null &&
        lanConnectorRegistered &&
        !_isLocalNode(trimmed) &&
        (hubOffline || trigger == ProbeTrigger.manual);
    if (!allowMdns) {
      return initialLink;
    }

    final trusted = _peerTrustStore.byNodeId(trimmed);
    if (trusted == null || !isValidCertFingerprintHex(trusted.certFingerprint)) {
      return initialLink;
    }

    final match = await mdns.discoverPeer(
      trustCache: _peerTrustStore.cache,
      targetNodeId: trimmed,
      expectedPublicKeyHex: trusted.peerPublicKey,
    );
    if (match == null || _isDisposed() || _pairingEpoch != startEpoch) {
      return initialLink;
    }
    if (parseLanDirectEndpoint(match.endpoint) == null) {
      return initialLink;
    }

    final latestCandidate = buildRouteCandidateFor(trimmed);
    if (latestCandidate.peerPublicKey == null) {
      // Peer was revoked while mDNS discovery was in flight.
      return initialLink;
    }
    final existingHints = latestCandidate.directHints;
    final mdnsCandidate = PeerRouteCandidate(
      nodeId: latestCandidate.nodeId,
      deviceId: latestCandidate.deviceId,
      peerPublicKey: latestCandidate.peerPublicKey,
      directHints: PeerDirectHints(
        lanAddrs: <String>[
          match.endpoint,
          if (existingHints != null) ...existingHints.lanAddrs,
        ],
        irohEndpointId: existingHints?.irohEndpointId,
        irohRelayUrl: existingHints?.irohRelayUrl,
        certFingerprint: existingHints?.certFingerprint,
      ),
      networkId: latestCandidate.networkId,
    );
    return coordinator.probeRoute(
      mdnsCandidate,
      trigger: trigger,
      bypassNegativeCache: true,
    );
  }

  /// Handles an OS network / Wi-Fi / cellular transition (`PLG-41`):
  /// clears per-network AP-isolation negative caches on [PeerRouteCoordinator]
  /// and initiates a single event-driven probe pass for trusted remote peers
  /// when direct transport plugins are registered (zero background polling).
  void handleNetworkChanged(String networkKey) {
    if (_isDisposed()) return;
    final trimmedKey = networkKey.trim();
    final coordinator = _getPeerRouteCoordinator();
    coordinator.markNetworkChanged(trimmedKey);
    final isOffline = trimmedKey.toLowerCase() == kLanOfflineNetworkKey;
    final hasActiveIroh = _hasActiveIrohDirectLink();
    if (hasActiveIroh) {
      unawaited(_onIrohNotifyNetworkChanged?.call());
    }
    _diagnosticsLog.info(
      'route',
      'Network changed (${trimmedKey.isEmpty ? 'unknown' : trimmedKey}); '
          'cleared AP-isolation negative cache',
    );

    // 0 ms LAN failover: drop any peer-pinned LAN direct links tied to the
    // previous network immediately so traffic falls back to the warm Relay WS
    // link instead of stalling on half-open Wi-Fi sockets.
    final staleLanNodeIds = <String>[
      for (final nodeId in _activeDirectLinkNodeIds)
        if (coordinator.activeLinkFor(nodeId)?.kind ==
            HubTransportKind.lanDirect)
          nodeId,
    ];
    for (final nodeId in staleLanNodeIds) {
      _activeDirectLinkNodeIds.remove(nodeId);
      unawaited(
        coordinator.clearDirectLink(
          nodeId,
          trigger: ProbeTrigger.networkChanged,
        ),
      );
    }

    if (isOffline) {
      if (!hasActiveIroh) {
        unawaited(
          _rebindIdleIrohEndpointIfNeeded(
            reason: 'network_offline',
            prewarmAfterClose: false,
          ),
        );
      }
      return;
    }

    if (_registeredDirectConnectorKinds.isEmpty &&
        !_usesExternalRouteCoordinator) {
      return;
    }

    final candidateNodeIds = <String>{
      for (final record in _peerTrustStore.records)
        if (!_isLocalNode(record.nodeId)) record.nodeId,
    };
    if (candidateNodeIds.isEmpty) {
      if (!hasActiveIroh) {
        unawaited(
          _rebindIdleIrohEndpointIfNeeded(
            reason: 'network_changed',
            prewarmAfterClose: false,
          ),
        );
      }
      return;
    }

    unawaited(() async {
      if (!hasActiveIroh) {
        await _rebindIdleIrohEndpointIfNeeded(
          reason: 'network_changed',
          prewarmAfterClose: true,
        );
        if (_isDisposed() ||
            coordinator.currentNetworkId?.toLowerCase() ==
                kLanOfflineNetworkKey) {
          return;
        }
      }
      for (final nodeId in candidateNodeIds) {
        final candidate = buildRouteCandidateFor(nodeId, networkId: trimmedKey);
        unawaited(
          coordinator.probeRoute(
            candidate,
            trigger: ProbeTrigger.networkChanged,
          ),
        );
      }
    }());
  }

  bool _hasActiveIrohDirectLink() {
    final coordinator = _getPeerRouteCoordinator();
    for (final nodeId in _collectRemotePeerNodeIds(_getTransport())) {
      if (coordinator.activeLinkFor(nodeId)?.kind == HubTransportKind.irohP2p) {
        return true;
      }
    }
    return false;
  }

  bool _hasTrustedRemotePeers() {
    for (final record in _peerTrustStore.records) {
      if (!_isLocalNode(record.nodeId)) return true;
    }
    return false;
  }

  /// Cleanly closes and optionally rebinds an idle bound `iroh` endpoint
  /// (when no active `iroh` direct link is open) so `iroh_flutter 1.7`'s no-op
  /// `notifyNetworkChanged()` never leaves sockets pinned to a stale OS
  /// interface or VPN route (`PLG-43`). Single-flighted across concurrent
  /// multi-node manual probes so sibling dials never cancel one another.
  Future<void> _rebindIdleIrohEndpointIfNeeded({
    required String reason,
    required bool prewarmAfterClose,
  }) {
    final existing = _idleIrohRebindInFlight;
    if (existing != null) return existing;
    if (_isDisposed() || _hasActiveIrohDirectLink()) {
      return Future<void>.value();
    }
    if (!(_onIrohHasBoundEndpoint?.call() ?? false)) {
      return Future<void>.value();
    }
    final future = () async {
      await _onIrohCloseEndpoint?.call(reason: reason);
      if (prewarmAfterClose &&
          !_isDisposed() &&
          _hasTrustedRemotePeers() &&
          _getPeerRouteCoordinator().currentNetworkId?.toLowerCase() !=
              kLanOfflineNetworkKey) {
        await _onIrohPrewarmEndpoint?.call();
      }
    }();
    _idleIrohRebindInFlight = future;
    return future.whenComplete(() {
      if (identical(_idleIrohRebindInFlight, future)) {
        _idleIrohRebindInFlight = null;
      }
    });
  }

  void _prewarmIrohIfReady({String? relayUrl}) {
    if (_isDisposed()) return;
    if (!_getTransport().isConnected) return;
    if (!_hasTrustedRemotePeers()) return;
    if (_getPeerRouteCoordinator().currentNetworkId?.toLowerCase() ==
        kLanOfflineNetworkKey) {
      return;
    }
    unawaited(_onIrohPrewarmEndpoint?.call(relayUrl: relayUrl));
  }

  /// Tears down active `irohP2p` peer links (aborting any in-flight binary
  /// transfers on those links) and closes the bound local `iroh` endpoint so
  /// subsequent probes rebind cleanly against the updated `irohRelayUrl`.
  Future<void> handleIrohRelayUrlChanged(String normalizedUrl) async {
    if (_isDisposed()) return;
    final coordinator = _getPeerRouteCoordinator();
    final directRouter = _getDirectRouter();
    final irohNodeIds = <String>[
      for (final nodeId in _collectRemotePeerNodeIds(_getTransport()))
        if (coordinator.activeLinkFor(nodeId)?.kind == HubTransportKind.irohP2p)
          nodeId,
    ];
    for (final nodeId in irohNodeIds) {
      _activeDirectLinkNodeIds.remove(nodeId);
      directRouter.detachDirectLinkForNode(
        nodeId,
        reason: 'iroh relay URL changed.',
        cancelTransfers: true,
      );
      await coordinator.clearDirectLink(nodeId, trigger: ProbeTrigger.failover);
    }
    await _onIrohCloseEndpoint?.call(reason: 'relay_url_changed');
    if (normalizedUrl.trim().isNotEmpty) {
      _prewarmIrohIfReady(relayUrl: normalizedUrl);
      _scheduleDirectProbesForOnlineTrustedPeers(
        trigger: ProbeTrigger.manual,
      );
    }
  }

  /// Event-driven direct-route probe trigger for online remote trusted peers
  /// (`PLG-41`/`PLG-42`/`PLG-43`).
  ///
  /// Skips peers already on `lanDirect` (and on non-manual triggers skips
  /// peers already on any direct link) so cold starts, `node.online` hint
  /// arrivals, app resumes, and `irohRelayUrl` updates upgrade seamlessly
  /// without background polling.
  void _scheduleDirectProbesForOnlineTrustedPeers({
    required ProbeTrigger trigger,
    Iterable<String>? onlyNodeIds,
    bool bypassNegativeCache = false,
  }) {
    if (_isDisposed()) return;
    if (_registeredDirectConnectorKinds.isEmpty &&
        !_usesExternalRouteCoordinator) {
      return;
    }
    final coordinator = _getPeerRouteCoordinator();
    if (coordinator.currentNetworkId?.toLowerCase() == kLanOfflineNetworkKey) {
      return;
    }

    final targetNodeIds = <String>{};
    if (onlyNodeIds != null) {
      for (final raw in onlyNodeIds) {
        final clean = raw.trim();
        if (clean.isNotEmpty && !_isLocalNode(clean)) {
          targetNodeIds.add(clean);
        }
      }
    } else {
      for (final node in _getTransport().allNodes) {
        if (!node.online || _isLocalNode(node.nodeId)) continue;
        targetNodeIds.add(node.nodeId.trim());
      }
    }

    for (final nodeId in targetNodeIds) {
      final trusted = _peerTrustStore.byNodeId(nodeId);
      if (trusted == null) continue;
      final activeKind = coordinator.activeLinkFor(nodeId)?.kind;
      if (activeKind == HubTransportKind.lanDirect) continue;
      if (trigger != ProbeTrigger.manual &&
          trigger != ProbeTrigger.networkChanged &&
          activeKind != null &&
          activeKind.isDirect) {
        continue;
      }
      unawaited(
        probePeerRoute(
          nodeId,
          trigger: trigger,
          bypassNegativeCache: bypassNegativeCache,
        ),
      );
    }
  }

  /// Make-Before-Break handover verifier passed to [PeerRouteCoordinator].
  ///
  /// Maintains ONE continuous `incoming` / `healthStream` subscription on
  /// [candidateLink] across every subscribed mirror for [nodeId] so replayed
  /// `session.delta` frames arriving after `ack { detail: 'replayed', seq }`
  /// or for earlier targets are never dropped, and stages [candidateLink]
  /// keyed by `channelId` without touching [previousLink] until
  /// [PeerRouteCoordinator] atomically commits the route swap.
  Future<bool> verifyPeerHandover(
    String nodeId,
    HubBoundLink candidateLink,
    HubBoundLink? previousLink,
  ) async {
    if (_isDisposed() || !candidateLink.isOpen) return false;
    final targets = _mirrors.resubscribeTargetsForNode(nodeId);
    if (targets.isEmpty) {
      final ok = !_isDisposed() && candidateLink.isOpen;
      if (ok && candidateLink.kind.isDirect) {
        _getDirectRouter().stageCandidateDirectLink(nodeId, candidateLink);
      }
      return ok;
    }

    String? activeSessionId;
    String? activeRequestId;
    int? awaitingReplayTargetSeq;
    Completer<bool>? targetCompleter;
    Timer? targetTimeout;
    var linkFailed = false;

    void settleActive(bool ok) {
      targetTimeout?.cancel();
      targetTimeout = null;
      final c = targetCompleter;
      if (c != null && !c.isCompleted) {
        c.complete(ok);
      }
    }

    void failHandover() {
      linkFailed = true;
      settleActive(false);
    }

    void cancelOnDispose() => failHandover();

    _activeHandoverCancelers.add(cancelOnDispose);
    StreamSubscription<HubEnvelope>? incomingSub;
    StreamSubscription<HubLinkHealth>? healthSub;

    try {
      incomingSub = candidateLink.frameChannel.incoming.listen(
        (rawFrame) {
          if (_isDisposed() || linkFailed) return;
          final frame = candidateLink.kind.isDirect
              ? PdaDirectTransportRouter.validateAndBindDirectEnvelope(
                  rawFrame,
                  boundNodeId: nodeId,
                  localIdentity: _getLocalNodeIdentity(),
                )
              : rawFrame;
          if (frame == null) {
            _diagnosticsLog.warn(
              'security',
              'Aborted direct handover for $nodeId: spoofed inbound frame '
                  '(type=${rawFrame.type}, claimedNodeId=${rawFrame.nodeId ?? '-'})',
            );
            failHandover();
            return;
          }
          if (frame.type == HubMessageType.nodeInventory) {
            _getDirectRouter().ingestDirectNodeInventory(nodeId, frame);
            return;
          }
          final curSessionId = activeSessionId;
          final curRequestId = activeRequestId;
          if (frame.type == HubMessageType.error &&
              curRequestId != null &&
              frame.correlationId == curRequestId) {
            failHandover();
            return;
          }
          if (frame.type == HubMessageType.ack && curSessionId != null) {
            final detail = (frame.payload['detail'] as String?)?.trim() ?? '';
            final isCorrelatedAck =
                curRequestId != null && frame.correlationId == curRequestId;
            final isSessionUpToDateAck =
                frame.correlationId == null &&
                detail == 'up_to_date' &&
                _frameMatchesSession(frame, nodeId, curSessionId);
            if (isCorrelatedAck || isSessionUpToDateAck) {
              if (detail == 'up_to_date') {
                _handleSubscribeUpToDate(nodeId, curSessionId);
                settleActive(true);
              } else if (detail == 'replayed') {
                final rawSeq =
                    frame.payload['seq'] ??
                    frame.payload['latestSeq'] ??
                    frame.payload['toSeq'];
                final targetSeq = rawSeq is num ? rawSeq.toInt() : null;
                final currentSeq =
                    _mirrors.mirrorFor(nodeId, curSessionId)?.lastSeq ?? 0;
                if (targetSeq != null && targetSeq > currentSeq) {
                  awaitingReplayTargetSeq = targetSeq;
                } else {
                  settleActive(true);
                }
              } else {
                settleActive(true);
              }
            }
            return;
          }
          if (frame.type == HubMessageType.sessionSnapshot) {
            _handleDirectPeerEnvelope(frame, boundNodeId: nodeId);
            if (curSessionId != null &&
                ((curRequestId != null &&
                        frame.correlationId == curRequestId) ||
                    _frameMatchesSession(frame, nodeId, curSessionId))) {
              settleActive(true);
            }
            return;
          }
          if (frame.type == HubMessageType.sessionDelta) {
            _handleDirectPeerEnvelope(frame, boundNodeId: nodeId);
            if (curSessionId != null &&
                _frameMatchesSession(frame, nodeId, curSessionId)) {
              final currentSeq =
                  _mirrors.mirrorFor(nodeId, curSessionId)?.lastSeq ?? 0;
              if (awaitingReplayTargetSeq != null) {
                if (currentSeq >= awaitingReplayTargetSeq!) {
                  settleActive(true);
                }
              } else if (curRequestId != null &&
                  frame.correlationId == curRequestId) {
                settleActive(true);
              }
            }
          }
        },
        onError: (Object _, StackTrace _) => failHandover(),
        onDone: () => failHandover(),
      );
      healthSub = candidateLink.frameChannel.healthStream.listen(
        (health) {
          if (_isDisposed() || linkFailed) return;
          if (!health.connected) failHandover();
        },
        onDone: () => failHandover(),
      );

      for (final target in targets) {
        if (_isDisposed() || linkFailed || !candidateLink.isOpen) return false;
        final env = HubEnvelope(
          type: HubMessageType.sessionSubscribe,
          nodeId: nodeId,
          payload: <String, Object?>{
            'nodeId': nodeId,
            'sessionId': target.sessionId,
            'trigger': HubSubscribeTrigger.auto.wireValue,
            if (target.fromSeq != null && target.fromSeq! > 0)
              'fromSeq': target.fromSeq,
          },
        );
        activeSessionId = target.sessionId;
        activeRequestId = env.id;
        awaitingReplayTargetSeq = null;
        final completer = Completer<bool>();
        targetCompleter = completer;
        targetTimeout?.cancel();
        targetTimeout = Timer(handoverVerifyTimeout, () => settleActive(false));

        candidateLink.frameChannel.sendEncoded(jsonEncode(env.toJson()));
        final verified = await completer.future;
        targetTimeout?.cancel();
        targetTimeout = null;
        activeSessionId = null;
        activeRequestId = null;
        awaitingReplayTargetSeq = null;
        targetCompleter = null;
        if (!verified) return false;
      }

      final ok = !_isDisposed() && !linkFailed && candidateLink.isOpen;
      if (ok && candidateLink.kind.isDirect) {
        // Stage candidate BEFORE cancelling the handover subscription so there
        // is zero microtask frame-drop gap while leaving the incumbent direct
        // link completely untouched until `PeerRouteCoordinator` commits.
        _getDirectRouter().stageCandidateDirectLink(nodeId, candidateLink);
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      _activeHandoverCancelers.remove(cancelOnDispose);
      targetTimeout?.cancel();
      if (incomingSub != null) {
        unawaited(incomingSub.cancel());
      }
      if (healthSub != null) {
        unawaited(healthSub.cancel());
      }
    }
  }

  static bool _frameMatchesSession(
    HubEnvelope frame,
    String expectedNodeId,
    String expectedSessionId,
  ) {
    final frameNode = (frame.nodeId ?? '').trim();
    if (frameNode.isNotEmpty && frameNode != expectedNodeId) {
      return false;
    }
    final payloadSid = (frame.payload['sessionId'] as String?)?.trim() ?? '';
    if (payloadSid == expectedSessionId) return true;
    final header = frame.payload['header'];
    if (header is Map) {
      final headerSid = (header['id'] as String?)?.trim() ?? '';
      if (headerSid == expectedSessionId) return true;
    }
    return false;
  }

  /// Silently binds this device's Ed25519 public key (`PUT /v1/devices/me/peer-key`)
  /// and reconciles the local [PeerTrustCache] (`GET /v1/devices/trusted-peers`).
  ///
  /// Single-flighted per [_pairingEpoch] and 100% backward-compatible with
  /// legacy `polyglot-server` instances (HTTP 404/405 degrades gracefully
  /// without disrupting Relay WS). Immediately terminates any active direct
  /// links for revoked or key-rotated peers.
  Future<void> syncPeerIdentityAndTrust({bool force = false}) async {
    if (_isDisposed()) return;
    final settings = _getSettings();
    if (!settings.isPaired) return;
    final epoch = _pairingEpoch;
    final existing = _peerSyncInFlight;
    if (existing != null && _peerSyncInFlightEpoch == epoch) {
      return existing;
    }

    final future = _runPeerIdentityAndTrustSync(
      settings: settings,
      force: force,
      epoch: epoch,
    );
    _peerSyncInFlight = future;
    _peerSyncInFlightEpoch = epoch;
    try {
      await future;
    } finally {
      if (identical(_peerSyncInFlight, future)) {
        _peerSyncInFlight = null;
        _peerSyncInFlightEpoch = -1;
      }
    }
  }

  Future<void> _runPeerIdentityAndTrustSync({
    required PdaSettings settings,
    required bool force,
    required int epoch,
  }) async {
    bool isStale() => _isDisposed() || _pairingEpoch != epoch;

    final serverUrl = settings.serverUrl.trim();
    final token = settings.token.trim();
    final deviceId = settings.deviceId.trim();
    if (serverUrl.isEmpty || token.isEmpty) return;

    await _peerTrustStore.load();
    if (isStale()) return;

    // 1. Bind local device Ed25519 public key via PoP signature.
    if (deviceId.isNotEmpty &&
        (force || _peerKeyUnsupportedServerUrl != serverUrl)) {
      PdaPeerIdentity? identity;
      try {
        identity = await _peerIdentityStore.loadOrCreate();
      } catch (err) {
        _diagnosticsLog.debug(
          'route',
          'Skipping peer-key upload (local identity unavailable): $err',
        );
      }
      if (isStale()) return;
      if (identity != null) {
        final uploadResult = await _peerTrustSyncClient.uploadMyPeerKey(
          serverUrl: serverUrl,
          token: token,
          deviceId: deviceId,
          identity: identity,
        );
        if (isStale()) return;
        switch (uploadResult.status) {
          case PeerKeyUploadStatus.uploaded:
            _peerKeyUnsupportedServerUrl = null;
            _diagnosticsLog.info(
              'route',
              'Bound device Ed25519 peer public key with Relay Hub',
            );
          case PeerKeyUploadStatus.unsupportedByServer:
            _peerKeyUnsupportedServerUrl = serverUrl;
            _diagnosticsLog.info(
              'route',
              'Relay Hub returned HTTP ${uploadResult.statusCode} for '
                  '/v1/devices/me/peer-key; degrading gracefully',
            );
          case PeerKeyUploadStatus.failed:
            _diagnosticsLog.warn(
              'route',
              'Peer public key upload skipped: ${uploadResult.error ?? 'unknown error'}',
            );
        }
      }
    }

    // 2. Fetch authoritative trusted peers list + monotonic revocationEpoch.
    if (isStale()) return;
    if (!force && _trustedPeersUnsupportedServerUrl == serverUrl) return;

    final fetchResult = await _peerTrustSyncClient.fetchTrustedPeers(
      serverUrl: serverUrl,
      token: token,
    );
    if (isStale()) return;
    switch (fetchResult.status) {
      case TrustedPeersFetchStatus.synced:
        _trustedPeersUnsupportedServerUrl = null;
        _refreshedUnknownPeerKeys.clear();
        final reconcile = await _peerTrustStore.reconcileTrustedPeers(
          peers: fetchResult.peers,
          revocationEpoch: fetchResult.revocationEpoch,
          excludeDeviceId: deviceId,
        );
        if (isStale()) return;
        if (reconcile.invalidatedNodeIds.isNotEmpty) {
          final routeCoordinator = _getPeerRouteCoordinator();
          final directRouter = _getDirectRouter();
          for (final invalidatedNodeId in reconcile.invalidatedNodeIds) {
            directRouter.detachDirectLinkForNode(
              invalidatedNodeId,
              reason: 'Peer revoked or key rotated.',
              clearInventory: true,
              cancelTransfers: true,
            );
            await routeCoordinator.clearDirectLink(
              invalidatedNodeId,
              trigger: ProbeTrigger.failover,
            );
            _activeDirectLinkNodeIds.remove(invalidatedNodeId);
            if (isStale()) return;
          }
          _diagnosticsLog.warn(
            'route',
            'Dropped ${reconcile.invalidatedNodeIds.length} direct link(s) '
                'after peer revocation or key rotation',
          );
        }
        // Re-apply live online HubNodeInfo hints onto freshly reconciled peers.
        for (final node in _getTransport().allNodes) {
          if (isStale()) return;
          if (!node.online || _isLocalNode(node.nodeId)) continue;
          if ((node.peerPublicKey?.trim().isNotEmpty ?? false) ||
              (node.directHints?.isNotEmpty ?? false)) {
            await _peerTrustStore.absorbNodeInfo(
              node,
              subnetKey: _getPeerRouteCoordinator().currentNetworkId,
            );
          }
        }
        _diagnosticsLog.info(
          'route',
          'Synced ${fetchResult.peers.length} trusted peer(s) '
              '(revocationEpoch=${fetchResult.revocationEpoch})',
        );
        _prewarmIrohIfReady();
        _scheduleDirectProbesForOnlineTrustedPeers(
          trigger: ProbeTrigger.startup,
        );
      case TrustedPeersFetchStatus.unsupportedByServer:
        _trustedPeersUnsupportedServerUrl = serverUrl;
        _diagnosticsLog.info(
          'route',
          'Relay Hub returned HTTP ${fetchResult.statusCode} for '
              '/v1/devices/trusted-peers; degrading gracefully',
        );
      case TrustedPeersFetchStatus.failed:
        _diagnosticsLog.warn(
          'route',
          'Trusted peers sync skipped: ${fetchResult.error ?? 'unknown error'}',
        );
    }
  }

  Future<void> _absorbOnlineHubNode(HubNodeInfo node) async {
    final epoch = _pairingEpoch;
    if (_isDisposed() || _pairingEpoch != epoch) return;
    final result = await _peerTrustStore.absorbNodeInfo(
      node,
      subnetKey: _getPeerRouteCoordinator().currentNetworkId,
    );
    if (_isDisposed() || _pairingEpoch != epoch) return;
    if (!result.needsAuthoritativeRefresh) {
      _prewarmIrohIfReady(relayUrl: node.directHints?.irohRelayUrl);
      if (result.updated ||
          _getPeerRouteCoordinator().activeLinkFor(node.nodeId)?.kind.isDirect !=
              true) {
        _scheduleDirectProbesForOnlineTrustedPeers(
          trigger: ProbeTrigger.startup,
          onlyNodeIds: <String>[node.nodeId],
        );
      }
      return;
    }

    final settings = _getSettings();
    if (!settings.isPaired) return;
    if (_trustedPeersUnsupportedServerUrl == settings.serverUrl.trim()) return;
    final dedupKey = '${node.nodeId.trim()}|${node.peerPublicKey?.trim() ?? ''}';
    if (_refreshedUnknownPeerKeys.length >= 64) {
      _refreshedUnknownPeerKeys.clear();
    }
    if (_refreshedUnknownPeerKeys.add(dedupKey)) {
      unawaited(syncPeerIdentityAndTrust());
    }
  }

  void clearKnownOnlineRemoteNodes() {
    _knownOnlineRemoteNodeIds.clear();
    _refreshedUnknownPeerKeys.clear();
  }

  void clearActionError() {
    if (_actionError == null) return;
    _actionError = null;
    _notifySettingsChanged();
  }
}

/// Passive [HubFrameChannel] adapter exposing the controller's single managed
/// [HubClientTransport] to [PeerRouteCoordinator] as its warm Relay WS
/// fallback link without ever opening a second unmanaged `/v1/ws` socket.
final class _ManagedRelayTransportFrameChannel implements HubFrameChannel {
  _ManagedRelayTransportFrameChannel({
    required this.channelId,
    required this._isTransportConnected,
    required this._sendEnvelope,
    this.networkId,
  });

  @override
  final String channelId;

  final bool Function() _isTransportConnected;
  final void Function(HubEnvelope envelope) _sendEnvelope;
  final String? networkId;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  bool _closed = false;

  @override
  HubTransportKind get kind => HubTransportKind.relayWs;

  @override
  String? get pinnedNodeId => null;

  @override
  bool get isOpen => !_closed && _isTransportConnected();

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!isOpen) {
      throw const HubRelayException('Managed Relay WS fallback is not open.');
    }
    final byteLen = utf8.encode(encodedJson).length;
    if (byteLen > maxFrameBytes) {
      throw HubRelayException(
        'Outbound frame ($byteLen bytes) exceeds limit ($maxFrameBytes bytes).',
        code: 'message_too_big',
      );
    }
    final decoded = jsonDecode(encodedJson);
    if (decoded is! Map<Object?, Object?>) {
      throw const HubRelayException('Encoded frame must be a JSON object.');
    }
    final env = HubEnvelope.fromJson(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
    _sendEnvelope(env);
  }

  Future<void> detach({String? reason}) async {
    if (_closed) return;
    _closed = true;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(
          kind: HubTransportKind.relayWs,
          connected: false,
          failureReason: reason,
          networkId: networkId,
        ),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }

  @override
  Future<void> close([int? code, String? reason]) => detach(reason: reason);
}
