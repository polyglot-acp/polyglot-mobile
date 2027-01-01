import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_iroh_transport/polyglot_iroh_transport.dart';

import '../knowledge/hub_knowledge_sync_port.dart';
import '../knowledge/mobile_context_radar_hook.dart';
import '../knowledge/mobile_knowledge_service.dart';
import '../knowledge/pda_mcp_kb_handler.dart';
import '../knowledge/pda_mcp_taxonomy_handler.dart';
import 'lan_direct_hub_connector.dart';
import 'lan_mdns_discovery.dart';
import 'local_acpd_service.dart';
import 'local_linux_container.dart';
import 'local_runtime_installer.dart';
import 'pda_attachments.dart';
import 'pda_branches.dart';
import 'pda_connection_coordinator.dart';
import 'pda_controller_mcp_delegate.dart';
import 'pda_controller_slices.dart';
import 'pda_diagnostics_log.dart';
import 'pda_direct_transport_router.dart';
import 'pda_envelope_router.dart';
import 'pda_external_mcp_controller.dart';
import 'pda_iroh_route_bridge.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_keep_alive_workload_tracker.dart';
import 'pda_mcp_phone_use.dart';
import 'pda_peer_identity_store.dart';
import 'pda_peer_trust_store.dart';
import 'pda_project_service.dart';
import 'pda_relay_host_bridge.dart';
import 'pda_remote_detail_manager.dart';
import 'pda_remote_media_cache.dart';
import 'pda_room_pack_loader.dart';
import 'pda_self_updater.dart';
import 'pda_session_config_overlay.dart';
import 'pda_session_dispatcher.dart';
import 'pda_session_lifecycle_service.dart';
import 'pda_session_mirror.dart';
import 'pda_settings_controller.dart';
import 'pda_settings_store.dart';
import 'pda_voice_audio_bridge.dart';
import 'pda_voice_coordinator.dart';
import 'pda_voice_models.dart';
import 'pda_voice_secret_store.dart';
import 'pda_voice_store.dart';
import 'pda_voice_stt.dart';
import 'pda_workspace_catalog_service.dart';
import 'phone_use_service.dart';
import 'rich_inline_capabilities.dart';
import 'singularity_workspace_controller.dart';

/// Top-level application state composition root for Polyglot PDA Stage 1
/// (ADR 0011).
///
/// Wires [HubClientTransport], [LocalAcpdService], [PdaSessionMirrorStore],
/// [PdaSettingsController], and focused state collaborators without circular
/// dependencies, while preserving slice-level listener isolation and unified
/// disposal ownership.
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
    PdaExternalMcpController? externalMcpController,
    PdaAttachmentPicker? attachmentPicker,
    PdaRoomPackLoader? roomPackLoader,
    PdaVoiceStore? voiceStore,
    PdaVoiceSecretStore? voiceSecretStore,
    PdaVoiceAudioBridge? voiceAudioBridge,
    MobileKnowledgeService? knowledgeService,
    Future<Directory> Function()? knowledgeSupportDirProvider,
    PdaPeerIdentityStore? peerIdentityStore,
    PdaPeerTrustStore? peerTrustStore,
    PdaPeerTrustSyncClient? peerTrustSyncClient,
    PeerRouteCoordinator? peerRouteCoordinator,
    LanNetworkPlatformBridge? lanNetworkBridge,
    LanMdnsDiscoveryService? lanMdnsDiscovery,
    LanDirectHubConnector? lanDirectConnector,
    bool enableLanDirect = true,
    IrohTransportBackend? irohBackend,
    bool enableIrohP2p = true,
    Duration irohDirectUpgradeBudget = kDefaultIrohDirectUpgradeBudget,
    Duration irohDegradedGracePeriod = kDefaultIrohDegradedGracePeriod,
    @visibleForTesting bool? isWebOverride,
    Duration handoverVerifyTimeout = const Duration(seconds: 5),
    this.remoteFileUploaderOverride,
    this.remoteFileAborterOverride,
    this.remoteFileBytesFetcherOverride,
    this.remoteEntryAssetBytesFetcherOverride,
    this.remoteEntryDetailFetcherOverride,
    this.remoteMediaCacheDirProvider,
    this.fileBytesReaderOverride,
    this.voiceSttConnectorOverride,
    DateTime Function()? clock,
    bool autoReconnect = true,
    bool enableLocalAcpd = true,
    Duration streamingCoalesceWindow = kDefaultStreamingCoalesceWindow,
    this.cancelRecoveryTimeout = const Duration(seconds: 4),
    int maxInactiveMirrors = kDefaultMaxInactiveMirrors,
    int maxInactiveMirrorEntries = kDefaultMaxInactiveMirrorEntries,
  }) : _diagnosticsLog = diagnosticsLog ?? PdaDiagnosticsLog.instance,
       _attachmentPicker = attachmentPicker ?? AndroidPdaAttachmentPicker(),
       _knowledgeSupportDirProvider =
           knowledgeSupportDirProvider ?? getApplicationSupportDirectory {
    final resolvedSettingsStore = settingsStore ?? FilePdaSettingsStore();
    final resolvedRelayClient = relayClient ?? const HubRelayClient();
    final resolvedVoiceSecretStore =
        voiceSecretStore ?? KeystorePdaVoiceSecretStore();
    final resolvedVoiceAudioBridge =
        voiceAudioBridge ?? AndroidPdaVoiceAudioBridge();
    final resolvedClock = clock ?? DateTime.now;
    if (voiceStore != null) {
      _voiceStore = voiceStore;
      _ownsVoiceStore = false;
    } else {
      _voiceStore = PdaVoiceStore();
      _ownsVoiceStore = true;
    }
    _voiceStore.addListener(_notifySettingsChanged);
    if (phoneUseService != null) {
      _phoneUse = phoneUseService;
      _ownsPhoneUse = false;
    } else {
      _phoneUse = PhoneUseService(
        screenshotDirProvider: () => _localAcpd?.workspacesDir,
      );
      _ownsPhoneUse = true;
    }
    _phoneUse.addListener(_notifySettingsChanged);
    if (keepAliveCoordinator != null) {
      _keepAlive = keepAliveCoordinator;
      _ownsKeepAlive = false;
    } else {
      _keepAlive = PdaKeepAliveCoordinator();
      _ownsKeepAlive = true;
    }
    _keepAlive.addListener(_notifySettingsChanged);
    if (selfUpdater != null) {
      _selfUpdater = selfUpdater;
      _ownsSelfUpdater = false;
    } else {
      _selfUpdater = PdaSelfUpdater();
      _ownsSelfUpdater = true;
    }
    _selfUpdater.addListener(_notifySettingsChanged);
    if (externalMcpController != null) {
      _externalMcp = externalMcpController;
      _ownsExternalMcp = false;
    } else {
      _externalMcp = PdaExternalMcpController();
      _ownsExternalMcp = true;
    }
    _externalMcp.addListener(_notifySettingsChanged);
    _localAcpd = (enableLocalAcpd || localAcpdService != null)
        ? (localAcpdService ?? LocalAcpdService())
        : null;
    final resolvedRoomPackLoader =
        roomPackLoader ??
        PdaRoomPackLoader(
          runtimeHomeDirProvider: () {
            final rt = _localAcpd?.runtimeDir.trim() ?? '';
            return rt.isEmpty ? null : p.join(rt, 'home');
          },
        );
    _settingsController = PdaSettingsController(
      settingsStore: resolvedSettingsStore,
      roomPackLoader: resolvedRoomPackLoader,
      clock: resolvedClock,
      isDisposed: () => _disposed,
      notifySettingsChanged: _notifySettingsChanged,
      onSleepTierChanged: (tier) {
        _keepAlive.setTier(tier);
        _syncKeepAliveWorkload();
      },
      onPhoneUseWillApply: _phoneUse.setEnabled,
      onPhoneUseSaved: (enabled) {
        if (enabled) {
          unawaited(_phoneUse.refreshStatus());
        }
        if (_settingsController.settings.shareAsRelayNode &&
            _transport.isConnected &&
            _transport.isRegisteredAsNode) {
          unawaited(_relayHostBridge.registerWithHub());
        }
      },
      onCompactionPolicyChanged: (agentId, modelId) {
        _localAcpd?.syncCompactionPolicies(agentId: agentId, modelId: modelId);
      },
      onShareAsRelayNodeDisabled: () {
        _relayHostBridge.resetConnectionState(clearRoleError: true);
      },
      onShareAsRelayNodeSaved: (enabled) async {
        if (enabled) {
          if (_transport.isConnected) {
            await _relayHostBridge.registerWithHub();
          } else {
            await connect(preserveMirrors: true);
          }
        } else if (_transport.isConnected && _transport.isRegisteredAsNode) {
          await _transport.disconnect(clearError: true);
          await connect(preserveMirrors: true);
        }
      },
      onIrohRelayUrlChanged: (normalizedUrl) =>
          _connectionCoordinator.handleIrohRelayUrlChanged(normalizedUrl),
      isLocalNode: isLocalNode,
      agentsForNode: agentsForNode,
      cachedConfigOptionsForAgent: cachedConfigOptionsForAgent,
      mirrors: () => _mirrors.mirrors.values,
    );
    _voiceCoordinator = PdaVoiceCoordinator(
      voiceStore: _voiceStore,
      voiceSecretStore: resolvedVoiceSecretStore,
      voiceAudioBridge: resolvedVoiceAudioBridge,
      voiceSttConnectorOverride: voiceSttConnectorOverride,
      isDisposed: () => _disposed,
      getSettings: () => _settingsController.settings,
      setSettings: _settingsController.replaceSettings,
      saveSettings: (next) => _settingsController.saveSettings(next),
      notifySettingsChanged: _notifySettingsChanged,
      isLocalNode: isLocalNode,
      mirrorFor: (nodeId, sessionId) => _mirrors.mirrorFor(nodeId, sessionId),
      uploadAttachmentToRemoteNode: ({
        required nodeId,
        required sessionId,
        required localPath,
        required filename,
        mimeType,
      }) => uploadAttachmentToRemoteNode(
        nodeId: nodeId,
        sessionId: sessionId,
        localPath: localPath,
        filename: filename,
        mimeType: mimeType,
      ),
      sendMessage: ({
        required nodeId,
        required sessionId,
        required rawInput,
        attachments = const <Map<String, Object?>>[],
        dispatchMode = 'normal',
      }) => sendMessage(
        nodeId: nodeId,
        sessionId: sessionId,
        rawInput: rawInput,
        attachments: attachments,
        dispatchMode: dispatchMode,
      ),
    );
    if (_localAcpd != null) {
      _localChangeSub = _localAcpd.changeStream.listen((_) {
        _syncKeepAliveWorkload();
        if (_settingsController.settings.shareAsRelayNode &&
            _transport.isConnected &&
            !_transport.isRegisteredAsNode &&
            !_relayHostBridge.roleUpgradeRequired &&
            !_relayHostBridge.isRegistering) {
          unawaited(_relayHostBridge.registerWithHub());
        } else {
          _relayHostBridge.scheduleInventoryPush();
        }
        _notifyNodesChanged();
      });
      _localEnvelopeSub = _localAcpd.envelopeStream.listen(
        (env) => _envelopeRouter.handleLocalEngineEnvelope(env),
      );
    } else {
      _localChangeSub = null;
      _localEnvelopeSub = null;
    }
    _knowledgeSyncPort = HubKnowledgeSyncPort(
      isConnected: () => _transport.isConnected,
      sendEnvelope: (env) => _transport.sendIfOpen(env),
    );
    if (knowledgeService != null) {
      _knowledgeService = knowledgeService;
      _ownsKnowledgeService = false;
    } else {
      _knowledgeService = MobileKnowledgeService(
        syncPort: _knowledgeSyncPort,
        isHubConnectedProvider: () => _transport.isConnected,
        nodesProvider: () => nodes,
        localNodeIdProvider: () => kLocalPhoneNodeId,
        localHubDeviceIdProvider: () => _settingsController.settings.deviceId,
      );
      _ownsKnowledgeService = true;
    }
    _knowledgeService.addListener(_notifySettingsChanged);
    _mcpDelegate = PdaControllerMcpDelegate(
      localAcpd: _localAcpd,
      requireLocalAcpd: () => _connectionCoordinator.requireLocalAcpd(),
      getMirrors: () => _mirrors,
      getTransport: () => _transport,
      getDirectRouter: () => _directRouter,
      isDisposed: () => _disposed,
      getAppVersion: () {
        final v = _selfUpdater.localVersion.versionName.trim();
        return v.isNotEmpty ? v : '0.1.0';
      },
      getLocalNodeIdentity: () => localNodeIdentity,
      getLocalDeviceName: () => _settingsController.settings.deviceName,
      getAllNodes: () => nodes,
      sessionConfigOptionsFor: sessionConfigOptionsFor,
      runtimeStateFor: runtimeStateFor,
      resolveRunStatus: resolveRunStatus,
      sessionListenableFor: sessionListenableFor,
      subscribeSession: (nodeId, sessionId, {required trigger}) =>
          subscribeSession(nodeId, sessionId, trigger: trigger),
      setSessionConfig: setSessionConfig,
      addLocalProject: addLocalProject,
      createRemoteSession: ({
        required nodeId,
        agentId,
        projectId,
        workspacePath,
        title,
        initialPrompt,
        reasoningEffort,
        bypassPermissions = false,
        parentSessionId,
        parentNodeId,
        notifyParentOnComplete = false,
      }) => createRemoteSession(
        nodeId: nodeId,
        agentId: agentId,
        projectId: projectId,
        workspacePath: workspacePath,
        title: title,
        initialPrompt: initialPrompt,
        reasoningEffort: reasoningEffort,
        bypassPermissions: bypassPermissions,
        parentSessionId: parentSessionId,
        parentNodeId: parentNodeId,
        notifyParentOnComplete: notifyParentOnComplete,
      ),
      deleteLocalSession: (sessionId) =>
          _sessionLifecycle.deleteLocalSessionForMcp(sessionId),
      wakeupGate: _wakeupGate,
      deliverParkedChildCompleted: (payload) =>
          _relayHostBridge.deliverParkedChildCompleted(payload),
      sendMessage: ({
        required nodeId,
        required sessionId,
        required rawInput,
        sourceNodeId,
        sourceSessionId,
        notifyParentOnComplete,
        dispatchId,
      }) => sendMessage(
        nodeId: nodeId,
        sessionId: sessionId,
        rawInput: rawInput,
        sourceNodeId: sourceNodeId,
        sourceSessionId: sourceSessionId,
        notifyParentOnComplete: notifyParentOnComplete,
        dispatchId: dispatchId,
      ),
      syncKeepAliveWorkload: _syncKeepAliveWorkload,
    );
    _phoneUseMcpExtension = PdaPhoneUseMcpExtension(phoneUseService: _phoneUse);
    _mcpRouter = PolyglotMcpRouter(
      delegate: _mcpDelegate,
      extensions: <McpHostExtension>[
        PdaUiModeMcpExtension(setUiModeFromMcp: setUiModeFromMcp),
        PdaMcpTaxonomyHandler(knowledgeService: _knowledgeService),
        PdaMcpKbHandler(knowledgeService: _knowledgeService),
      ],
      getExternalMcpBridge: () => McpExternalKeyringBinding(
        getDispatcher: () => _externalMcp.dispatcher,
        onApprovalRequired: _externalMcp.hasInteractiveApprovalHandler
            ? ({required challenge, callerSessionId}) =>
                  _externalMcp.requestApproval(
                    challenge: challenge,
                    callerSessionId: callerSessionId,
                  )
            : null,
        onConfigureApprovalRequired:
            _externalMcp.hasInteractiveConfigureApprovalHandler
            ? ({required challenge, callerSessionId}) =>
                  _externalMcp.requestConfigureApproval(
                    challenge: challenge,
                    callerSessionId: callerSessionId,
                  )
            : null,
      ),
      buildExtraInstructions: () {
        final servers = _mcpServer.mountedServerNames.join(', ');
        return 'Polyglot Mobile client. Mounted Polyglot MCP servers: $servers. '
            '${RichInlineCapabilities.compactSummary}';
      },
    );
    _mcpServer = PolyglotMcpHttpServer(
      router: _mcpRouter,
      endpointExtensions: <McpEndpointExtension>[_phoneUseMcpExtension],
      onLog: (msg) => _diagnosticsLog.info('local', msg),
    );
    if (_localAcpd != null) {
      _localAcpd.hookPipeline.addRunner(
        MobileContextRadarHook(
          knowledgeService: _knowledgeService,
          hasExistingTranscriptProvider: (sessionId) {
            final store = _localAcpd.sessionStore;
            final rec = store.getLoadedRecord(sessionId);
            if (rec != null) return rec.entries.isNotEmpty;
            return (store.indexEntryFor(sessionId)?.entryCount ?? 0) > 0;
          },
        ),
      );
      _localAcpd.setMcpServersProvider((
        sessionId, {
        String? branchId,
        bool includePlan = true,
        bool readOnlyBranch = true,
      }) async {
        if (_disposed) return const <Map<String, Object?>>[];
        await _mcpServer.ensureStarted();
        final servers = _mcpServer.mcpServersForSession(
          sessionId: sessionId,
          branchId: branchId,
          includePlan: includePlan,
          readOnlyBranch: readOnlyBranch,
        );
        // When spawning read-only side branches before a branchId is minted
        // (`branchId == null && !includePlan`), also strip endpoints disallowed
        // in read-only branches (e.g. `polyglot_phone_use`).
        if ((branchId == null || branchId.trim().isEmpty) &&
            !includePlan &&
            readOnlyBranch) {
          final disallowed = _mcpServer.endpointExtensions
              .where((e) => e.stripInBranch || !e.allowInReadOnlyBranch)
              .map((e) => e.serverName)
              .toSet();
          if (disallowed.isNotEmpty) {
            return servers
                .where((s) => !disallowed.contains(s['name']))
                .toList(growable: false);
          }
        }
        return servers;
      });
      _localAcpd.setMountedMcpServerNamesProvider(
        () => _mcpServer.mountedServerNames,
      );
      _localAcpd.onSessionHydrated = (sessionId) {
        if (_disposed) return;
        final mirror = _mirrors.mirrorFor(kLocalPhoneNodeId, sessionId);
        if (mirror != null &&
            mirror.isSubscribed &&
            !_localAcpd.isSessionSubscribedInEngine(sessionId)) {
          _localAcpd.subscribeSession(
            sessionId,
            fromSeq: mirror.lastSeq > 0 ? mirror.lastSeq : null,
          );
        }
      };
    }
    if (localRuntimeInstaller != null) {
      _localRuntimeInstaller = localRuntimeInstaller;
      _ownsLocalRuntimeInstaller = false;
    } else {
      _localRuntimeInstaller = LocalRuntimeInstaller(localAcpd: _localAcpd);
      _ownsLocalRuntimeInstaller = true;
    }
    _localRuntimeInstaller.addListener(_notifyRuntimeAndSettingsChanged);
    _mirrors = PdaSessionMirrorStore(
      isLocalNode: isLocalNode,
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
        return _directRouter.findKnownDirectSessionHeader(nodeId, sessionId) ??
            _transport.findKnownSessionHeader(nodeId, sessionId);
      },
      onRequestResync: (nodeId, sessionId, fromSeq) {
        if (isLocalNode(nodeId)) {
          _localAcpd?.subscribeSession(
            sessionId,
            fromSeq: fromSeq > 0 ? fromSeq : null,
          );
          return;
        }
        if (_directRouter.isNodeReachable(nodeId)) {
          _envelopeRouter.sendRemoteSubscribe(
            nodeId,
            sessionId,
            trigger: HubSubscribeTrigger.auto,
            fromSeq: fromSeq > 0 ? fromSeq : null,
            autoReason: 'seq_gap',
          );
        }
      },
      onRemoteSnapshotSynced: (sessionKey, nodeId, sessionId, overlay) {
        _remoteDetailManager.onSnapshotSynced(
          sessionKey: sessionKey,
          nodeId: nodeId,
          sessionId: sessionId,
          overlay: overlay,
        );
      },
      onRunningDetailSignal: (sessionKey, signal) {
        _remoteDetailManager.onRunningDetailSignal(
          sessionKey: sessionKey,
          signal: signal,
        );
      },
      onApprovalReassemblerSeeded: (sessionKey, approvalId, reassembler) {
        _remoteDetailManager.seedApprovalReassembler(
          sessionKey: sessionKey,
          approvalId: approvalId,
          reassembler: reassembler,
        );
      },
      onApprovalResolved: (sessionKey, approvalId) {
        _remoteDetailManager.clearApproval(
          sessionKey: sessionKey,
          approvalId: approvalId,
        );
      },
      streamingCoalesceWindow: streamingCoalesceWindow,
      maxInactiveMirrors: maxInactiveMirrors,
      maxInactiveMirrorEntries: maxInactiveMirrorEntries,
      onMirrorChanged: (event) => _envelopeRouter.handleMirrorChanged(event),
    );
    _remoteDetailManager = PdaRemoteDetailManager(
      isConnected: () =>
          _transport.isConnected || _directRouter.hasAnyDirectLink,
      getEntries: _mirrors.entriesByKey,
      getOverlay: _mirrors.catalogOverlayByKey,
      applyUpdate: _mirrors.applyRemoteDetailUpdate,
      onFetchEntryDetail: fetchRemoteEntryDetail,
    );
    _envelopeRouter = PdaEnvelopeRouter(
      mirrors: _mirrors,
      diagnosticsLog: _diagnosticsLog,
      slices: _slices,
      isDisposed: () => _disposed,
      notifyRootIfAlive: _notifyRootIfAlive,
      getLocalNodeIdentity: () => localNodeIdentity,
      isLocalNode: isLocalNode,
      hasLocalAcpd: () => _localAcpd != null,
      getLocalSessions: () =>
          _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[],
      isNodeReachable: (nodeId) => _directRouter.isNodeReachable(nodeId),
      subscribeRemoteTransport: (
        nodeId,
        sessionId, {
        required trigger,
        fromSeq,
      }) => _directRouter.subscribeRemoteSession(
        nodeId,
        sessionId,
        trigger: trigger,
        fromSeq: fromSeq,
      ),
      forwardLocalEnvelopeToRelayHost: (env) =>
          _relayHostBridge.handleLocalEngineEnvelope(env),
      handleKnowledgeEnvelope: _knowledgeSyncPort.handleIncomingEnvelope,
      handleRelayHostEnvelope: (env) =>
          _relayHostBridge.handleIncomingEnvelope(env),
      refreshRoomPack: refreshRoomPack,
      cancelSettledWatchdogs: (event) =>
          _sessionDispatcher.cancelSettledWatchdogs(event),
      syncKeepAliveWorkload: _syncKeepAliveWorkload,
    );
    _peerIdentityStore = peerIdentityStore ?? FilePdaPeerIdentityStore();
    _peerTrustStore = peerTrustStore ?? PdaPeerTrustStore(clock: resolvedClock);
    _peerTrustSyncClient = peerTrustSyncClient ?? PdaPeerTrustSyncClient();
    _connectionCoordinator = PdaConnectionCoordinator(
      localAcpd: _localAcpd,
      mirrors: _mirrors,
      knowledgeService: _knowledgeService,
      ownsKnowledgeService: _ownsKnowledgeService,
      knowledgeSupportDirProvider: _knowledgeSupportDirProvider,
      diagnosticsLog: _diagnosticsLog,
      keepAlive: _keepAlive,
      phoneUse: _phoneUse,
      selfUpdater: _selfUpdater,
      peerIdentityStore: _peerIdentityStore,
      peerTrustStore: _peerTrustStore,
      peerTrustSyncClient: _peerTrustSyncClient,
      getPeerRouteCoordinator: () => _peerRouteCoordinator,
      usesExternalRouteCoordinator: peerRouteCoordinator != null,
      getLanMdnsDiscovery: () => _lanMdnsDiscovery,
      onIrohNotifyNetworkChanged: () =>
          _irohRouteBridge?.notifyNetworkChanged() ?? Future<void>.value(),
      onIrohCloseEndpoint: ({String reason = 'closed'}) =>
          _irohRouteBridge?.closeEndpoint(reason: reason) ??
          Future<void>.value(),
      isDisposed: () => _disposed,
      getSettings: () => _settingsController.settings,
      replaceSettings: _settingsController.replaceSettings,
      saveSettings: _settingsController.saveSettings,
      getLocalNodeIdentity: () => localNodeIdentity,
      isLocalNode: isLocalNode,
      getTransport: () => _transport,
      getDirectRouter: () => _directRouter,
      resetRelayHostConnectionState: ({clearRoleError = false}) =>
          _relayHostBridge.resetConnectionState(clearRoleError: clearRoleError),
      sendRemoteSubscribe: _envelopeRouter.sendRemoteSubscribe,
      handleSubscribeUpToDate: _envelopeRouter.handleSubscribeUpToDate,
      handleDirectPeerEnvelope: _envelopeRouter.handleDirectPeerEnvelope,
      syncKeepAliveWorkload: _syncKeepAliveWorkload,
      trackContainerInstall: (action) =>
          _keepAliveTracker.trackContainerInstall(action),
      trackProviderAuth: (providerId, action) =>
          _keepAliveTracker.trackProviderAuth(providerId, action),
      refreshRoomPack: refreshRoomPack,
      handleVoiceBackgrounded: _voiceCoordinator.handleAppBackgrounded,
      notifyNodesChanged: _notifyNodesChanged,
      notifySettingsChanged: _notifySettingsChanged,
      handoverVerifyTimeout: handoverVerifyTimeout,
    );
    if (peerRouteCoordinator != null) {
      _peerRouteCoordinator = peerRouteCoordinator;
      _ownsPeerRouteCoordinator = false;
    } else {
      // Do not register a raw RelayWsHubConnector that dials an unmanaged
      // duplicate `/v1/ws` socket; instead, _transport lifecycle hooks attach
      // and detach a single managed Relay fallback link automatically.
      _peerRouteCoordinator = PeerRouteCoordinator(
        verifyHandover: _connectionCoordinator.verifyPeerHandover,
        onLog: (msg) => _diagnosticsLog.info('route', msg),
        irohDirectBudget: irohDirectUpgradeBudget,
        clock: resolvedClock,
      );
      _ownsPeerRouteCoordinator = true;
    }
    _directRouter = PdaDirectTransportRouter(
      getTransport: () => _transport,
      getPeerRouteCoordinator: () => _peerRouteCoordinator,
      relayClient: resolvedRelayClient,
      getConnectionConfig: _connectionCoordinator.currentConnectionConfig,
      getLocalNodeIdentity: () => localNodeIdentity,
      isLocalNode: isLocalNode,
      isDisposed: () => _disposed,
      diagnosticsLog: _diagnosticsLog,
      onInboundEnvelope: (env, boundNodeId) =>
          _envelopeRouter.handleDirectPeerEnvelope(
            env,
            boundNodeId: boundNodeId,
          ),
      onSubscribeUpToDate: _envelopeRouter.handleSubscribeUpToDate,
      onAutoResubscribePaused: _envelopeRouter.handleAutoResubscribePaused,
      onNodeInventorySessions: _mirrors.syncHeadersFromInventory,
      onDirectNodesChanged: _notifyNodesChanged,
      onDirectFailoverToRelay: (nodeId, {String? excludeSessionId}) {
        if (_disposed || !_transport.isConnected) return;
        final targets = _mirrors.resubscribeTargetsForNode(nodeId);
        for (final target in targets) {
          if (excludeSessionId != null &&
              target.sessionId == excludeSessionId) {
            continue;
          }
          _envelopeRouter.sendRemoteSubscribe(
            target.nodeId,
            target.sessionId,
            trigger: HubSubscribeTrigger.auto,
            fromSeq: target.fromSeq,
            autoReason: 'direct_failover',
          );
        }
      },
      onDirectUpgradedFromRelay: (nodeId) {
        if (_disposed || !_transport.isConnected) return;
        final targets = _mirrors.resubscribeTargetsForNode(nodeId);
        for (final target in targets) {
          _transport.sendIfOpen(
            HubEnvelope(
              type: HubMessageType.sessionUnsubscribe,
              nodeId: target.nodeId,
              payload: <String, Object?>{
                'nodeId': target.nodeId,
                'sessionId': target.sessionId,
              },
            ),
          );
        }
      },
      onDirectDisconnectedOffline: (nodeId) {
        if (_disposed) return;
        _remoteDetailManager.stopNodeOnDisconnect(nodeId);
        _sessionDispatcher.cancelWatchdogsForNode(nodeId);
        _mirrors.beginReconnectResyncForNode(nodeId);
      },
      clock: resolvedClock,
    );
    _routeSwitchSub = _peerRouteCoordinator.routeSwitches.listen((event) {
      if (_disposed) return;
      _connectionCoordinator.handleRouteSwitched(event);
      _diagnosticsLog.info(
        'route',
        'Route switched for ${event.nodeId}: '
            '${event.previousKind?.wireValue ?? 'none'} -> ${event.activeKind.wireValue} '
            '(trigger=${event.trigger.wireValue})',
      );
      _notifyNodesChanged();
    });
    if (lanNetworkBridge != null) {
      _lanNetworkBridge = lanNetworkBridge;
      _ownsLanNetworkBridge = false;
    } else {
      _lanNetworkBridge = MethodChannelLanNetworkBridge();
      _ownsLanNetworkBridge = true;
    }
    if (lanMdnsDiscovery != null) {
      _lanMdnsDiscovery = lanMdnsDiscovery;
      _ownsLanMdnsDiscovery = false;
    } else {
      _lanMdnsDiscovery = LanMdnsDiscoveryService(
        platformBridge: _lanNetworkBridge,
      );
      _ownsLanMdnsDiscovery = true;
    }
    if (lanDirectConnector != null) {
      _lanDirectConnector = lanDirectConnector;
      _connectionCoordinator.registerTransportConnector(lanDirectConnector);
    } else if (enableLanDirect && peerRouteCoordinator == null) {
      final connector = LanDirectHubConnector(
        peerIdentityStore: _peerIdentityStore,
        peerTrustStore: _peerTrustStore,
        localDeviceIdProvider: () => _settingsController.settings.deviceId,
        localNodeIdProvider: () => localNodeIdentity.isPaired
            ? localNodeIdentity.pairedDeviceId
            : kLocalPhoneNodeId,
        clock: resolvedClock,
      );
      _lanDirectConnector = connector;
      _connectionCoordinator.registerTransportConnector(connector);
    } else {
      _lanDirectConnector = null;
    }
    final isWebPlatform = isWebOverride ?? kIsWeb;
    if (enableIrohP2p &&
        !isWebPlatform &&
        (irohBackend != null || peerRouteCoordinator == null)) {
      final bridge = PdaIrohRouteBridge(
        peerIdentityStore: _peerIdentityStore,
        peerTrustStore: _peerTrustStore,
        getConfiguredIrohRelayUrl: () => _settingsController.settings.irohRelayUrl,
        diagnosticsLog: _diagnosticsLog,
        backend: irohBackend,
        enabled: enableIrohP2p,
        isWebOverride: isWebPlatform,
        directUpgradeBudget: irohDirectUpgradeBudget,
        degradedGracePeriod: irohDegradedGracePeriod,
        clock: resolvedClock,
      );
      _irohRouteBridge = bridge;
      _connectionCoordinator.registerTransportConnector(bridge);
    } else {
      _irohRouteBridge = null;
    }
    _networkChangeSub = _lanNetworkBridge.networkChanges.listen(
      handleNetworkChanged,
      onError: (Object _) {},
    );
    _transport = HubClientTransport(
      client: resolvedRelayClient,
      autoReconnect: autoReconnect,
      configProvider: _connectionCoordinator.currentConnectionConfig,
      shouldReconnect: () => _settingsController.settings.isPaired && !_disposed,
      onStateChanged: _connectionCoordinator.handleTransportStateChanged,
      onConnected: ({
        required config,
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        _diagnosticsLog.info(
          'sync',
          'Hub connected (${config.serverUrl}, reconnect=$isAutoReconnect, shareNode=${config.registerAsNode})',
        );
        _connectionCoordinator.attachManagedRelayFallbackLink(
          endpointLabel: config.serverUrl,
        );
        unawaited(_connectionCoordinator.syncPeerIdentityAndTrust());
        if (config.registerAsNode) {
          unawaited(_relayHostBridge.registerWithHub());
        }
      },
      onSubscribeUpToDate: _envelopeRouter.handleSubscribeUpToDate,
      onAutoResubscribePaused: _envelopeRouter.handleAutoResubscribePaused,
      onNodeInventorySessions: _mirrors.syncHeadersFromInventory,
      onTeardown: ({required preserveMirrors}) {
        _connectionCoordinator.detachManagedRelayFallbackLink(
          reason: 'teardown',
        );
        _connectionCoordinator.clearKnownOnlineRemoteNodes();
        _relayHostBridge.resetConnectionState();
        _knowledgeService.handleHubDisconnected();
        if (preserveMirrors) {
          _remoteDetailManager.stopAllOnDisconnect(
            excludeNodePredicate: (nodeId) =>
                _directRouter.activeDirectLinkFor(nodeId) != null,
          );
          _envelopeRouter.refundUnansweredResubscribes();
        } else {
          _remoteDetailManager.clearAll();
          _envelopeRouter.clearResubscribeBudget();
          _sessionDispatcher.cancelRemoteWatchdogs();
          _mirrors.clearRemoteMirrors(localIdentity: localNodeIdentity);
        }
      },
      onUnexpectedDisconnect: () {
        _diagnosticsLog.warn(
          'sync',
          'Hub WebSocket disconnected unexpectedly; marking remote mirrors for resync',
        );
        _connectionCoordinator.detachManagedRelayFallbackLink(
          reason: 'unexpected_disconnect',
        );
        bool hasDirectLink(String nodeId) =>
            _directRouter.activeDirectLinkFor(nodeId) != null;
        _remoteDetailManager.stopAllOnDisconnect(
          excludeNodePredicate: hasDirectLink,
        );
        _envelopeRouter.refundUnansweredResubscribes();
        _sessionDispatcher.cancelRemoteWatchdogs(
          excludeNodePredicate: hasDirectLink,
        );
        _relayHostBridge.resetConnectionState();
        _knowledgeService.handleHubDisconnected();
        _mirrors.beginReconnectResyncAll(
          excludeIdentity: localNodeIdentity,
          excludeNodePredicate: hasDirectLink,
        );
      },
      onAfterConnectedRefresh: ({
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        _knowledgeService.handleHubConnected();
        // Schedule after `HubClientTransport.connect` finishes its own
        // `_replayPendingIdempotentPrompts()` pass so replayed direct prompts
        // are never immediately re-sent a second time on the same reconnect.
        scheduleMicrotask(_directRouter.replayPendingPromptsOnRelayReconnect);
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
          if (_directRouter.activeDirectLinkFor(target.nodeId) != null) {
            continue;
          }
          if (_transport.isConnected) {
            _envelopeRouter.sendRemoteSubscribe(
              target.nodeId,
              target.sessionId,
              trigger: HubSubscribeTrigger.auto,
              fromSeq: target.fromSeq,
              autoReason: 'ws_reconnect',
            );
          }
        }
      },
      buildHeartbeatPayload: (nodeId) =>
          _relayHostBridge.buildHeartbeatPayload(nodeId),
      onUnhandledEnvelope: _envelopeRouter.handleRemoteHubEnvelope,
    );
    _keepAliveTracker = PdaKeepAliveWorkloadTracker(
      keepAlive: _keepAlive,
      mirrors: _mirrors,
      isDisposed: () => _disposed,
      isLocalNode: isLocalNode,
      getLocalSessions: () =>
          _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[],
      resolveRunStatus: resolveRunStatus,
    );
    _configOverlay = PdaSessionConfigOverlay(
      mirrors: _mirrors,
      isLocalNode: isLocalNode,
      localSessionRecordFor: (sessionId) =>
          _localAcpd?.sessionStore.getLoadedRecord(sessionId),
      localSessionIndexEntryFor: (sessionId) =>
          _localAcpd?.sessionStore.indexEntryFor(sessionId),
      nodeById: nodeById,
      cachedConfigOptionsForAgent: cachedConfigOptionsForAgent,
    );
    _workspaceCatalog = PdaWorkspaceCatalogService(
      mirrors: _mirrors,
      isLocalNode: isLocalNode,
      isNodeReachable: (nodeId) => _directRouter.isNodeReachable(nodeId),
      getLocalRuntimeDir: () => _localAcpd?.runtimeDir ?? '',
      getNodes: () => nodes,
      agentsForNode: agentsForNode,
      getLocalAgents: () =>
          _localAcpd?.localNode?.agents ?? const <HubRemoteAgent>[],
      localSessionRecordFor: (sessionId) =>
          _localAcpd?.sessionStore.getLoadedRecord(sessionId),
      listRemoteSkillsRaw: ({required nodeId, workspacePath, agentId}) =>
          _directRouter.listRemoteSkillsRaw(
            nodeId: nodeId,
            workspacePath: workspacePath,
            agentId: agentId,
          ),
      notifySessionChanged: _notifySessionChanged,
    );
    _sessionDispatcher = PdaSessionDispatcher(
      mirrors: _mirrors,
      diagnosticsLog: _diagnosticsLog,
      cancelRecoveryTimeout: cancelRecoveryTimeout,
      remoteFileUploaderOverride: remoteFileUploaderOverride,
      remoteFileAborterOverride: remoteFileAborterOverride,
      fileBytesReaderOverride: fileBytesReaderOverride,
      isDisposed: () => _disposed,
      getLocalNodeIdentity: () => localNodeIdentity,
      isLocalNode: isLocalNode,
      getLocalAcpd: () => _localAcpd,
      requireLocalAcpd: _connectionCoordinator.requireLocalAcpd,
      getDirectRouter: () => _directRouter,
      getDeviceName: () => _settingsController.settings.deviceName,
      syncKeepAliveWorkload: _syncKeepAliveWorkload,
      subscribeSession: subscribeSession,
      beginConfigWrite: _configOverlay.beginWrite,
      finishConfigWrite: _configOverlay.finishWrite,
    );
    _sessionLifecycle = PdaSessionLifecycleService(
      mirrors: _mirrors,
      remoteDetailManager: _remoteDetailManager,
      voiceStore: _voiceStore,
      diagnosticsLog: _diagnosticsLog,
      isLocalNode: isLocalNode,
      getLocalAcpd: () => _localAcpd,
      requireLocalAcpd: _connectionCoordinator.requireLocalAcpd,
      getDirectRouter: () => _directRouter,
      getDeviceName: () => _settingsController.settings.deviceName,
      nodeById: nodeById,
      getNodesOverride: () => _connectionCoordinator.nodesOverride,
      setNodesOverride: (next) => _connectionCoordinator.nodesOverride = next,
      sendRemoteSubscribe: _envelopeRouter.sendRemoteSubscribe,
      connect: ({preserveMirrors = true}) =>
          connect(preserveMirrors: preserveMirrors),
      refreshNodes: refreshNodes,
      setSessionConfig: setSessionConfig,
      callRemoteMcpTool: ({required nodeId, required toolName, required args}) =>
          _mcpDelegate.callRemoteMcpTool(
            nodeId: nodeId,
            toolName: toolName,
            args: args,
          ),
      clearConfigOverlayForSession: _configOverlay.clearForSession,
      syncKeepAliveWorkload: _syncKeepAliveWorkload,
      notifyNodesChanged: _notifyNodesChanged,
      notifySessionChanged: _notifySessionChanged,
    );
    _projectService = PdaProjectService(
      isLocalNode: isLocalNode,
      getLocalAcpd: () => _localAcpd,
      requireLocalAcpd: _connectionCoordinator.requireLocalAcpd,
      isNodeReachable: (nodeId) => _directRouter.isNodeReachable(nodeId),
      nodeById: nodeById,
      getNodesOverride: () => _connectionCoordinator.nodesOverride,
      setNodesOverride: (next) => _connectionCoordinator.nodesOverride = next,
      callRemoteMcpTool: ({required nodeId, required toolName, required args}) =>
          _mcpDelegate.callRemoteMcpTool(
            nodeId: nodeId,
            toolName: toolName,
            args: args,
          ),
      refreshNodes: refreshNodes,
      notifyNodesChanged: _notifyNodesChanged,
    );
    _relayHostBridge = PdaRelayHostBridge(
      getLocalAcpd: () => _localAcpd,
      getMcpRouter: () => _mcpRouter,
      getPhoneUseMcpExtension: () => _phoneUseMcpExtension,
      isConnected: () => _transport.isConnected,
      isRegisteredAsNode: () => _transport.isRegisteredAsNode,
      isShareEnabled: () =>
          _settingsController.settings.shareAsRelayNode && _localAcpd != null,
      getLocalNodeId: () => _settingsController.settings.deviceId,
      getLocalDeviceName: () => _settingsController.settings.deviceName,
      getAppVersion: () {
        final v = _selfUpdater.localVersion.versionName.trim();
        return v.isNotEmpty ? v : '0.1.0';
      },
      isPhoneUseExposed: () => _phoneUseMcpExtension.isEnabled,
      sendEnvelope: _transport.sendIfOpen,
      sendCorrelatedRpc: _transport.sendCorrelatedRpc,
      markRegisteredAsNode: _transport.markRegisteredAsNode,
      listLocalSkills: ({String? workspacePath}) =>
          _workspaceCatalog.scanLocalSkills(workspacePath),
      availableCommandsForLocal: ({String? agentId}) =>
          _workspaceCatalog.localCommandsForAgent(agentId),
      uploadNodeFileStream: _transport.uploadNodeFileStream,
      wakeupGate: _wakeupGate,
      onStateChanged: _notifySettingsChanged,
    );
    _remoteMediaCache = PdaRemoteMediaCache(
      fetcher: fetchRemoteFileBytes,
      entryAssetFetcher: fetchRemoteEntryAssetBytes,
      cacheDirProvider: remoteMediaCacheDirProvider,
    );
  }

  final PdaDiagnosticsLog _diagnosticsLog;
  final CrossSessionWakeupGate _wakeupGate = CrossSessionWakeupGate();
  final PdaAttachmentPicker _attachmentPicker;
  final Future<Directory> Function() _knowledgeSupportDirProvider;
  final Future<Directory> Function()? remoteMediaCacheDirProvider;
  final Duration cancelRecoveryTimeout;

  /// Window during which non-forced `polyglot_set_ui_mode` MCP calls defer to
  /// a recent manual user mode toggle.
  static const Duration manualUiModeRespectWindow =
      PdaSettingsController.manualUiModeRespectWindow;
  late final PdaVoiceStore _voiceStore;
  late final bool _ownsVoiceStore;
  late final PdaSettingsController _settingsController;
  late final PdaVoiceCoordinator _voiceCoordinator;
  late final PdaKeepAliveWorkloadTracker _keepAliveTracker;
  late final PdaSessionConfigOverlay _configOverlay;
  late final PdaWorkspaceCatalogService _workspaceCatalog;
  late final PdaEnvelopeRouter _envelopeRouter;
  late final PdaConnectionCoordinator _connectionCoordinator;
  late final PdaSessionDispatcher _sessionDispatcher;
  late final PdaSessionLifecycleService _sessionLifecycle;
  late final PdaProjectService _projectService;
  final RemoteFileUploader? remoteFileUploaderOverride;
  final RemoteFileTransferAborter? remoteFileAborterOverride;
  final RemoteFileBytesFetcher? remoteFileBytesFetcherOverride;
  final RemoteEntryAssetBytesFetcher? remoteEntryAssetBytesFetcherOverride;
  final PdaEntryDetailFetcher? remoteEntryDetailFetcherOverride;
  final Future<List<int>> Function(String path)? fileBytesReaderOverride;
  final VoiceWebSocketConnector? voiceSttConnectorOverride;
  late final LocalAcpdService? _localAcpd;
  late final HubKnowledgeSyncPort _knowledgeSyncPort;
  late final MobileKnowledgeService _knowledgeService;
  late final bool _ownsKnowledgeService;
  late final PdaControllerMcpDelegate _mcpDelegate;
  late final PdaPhoneUseMcpExtension _phoneUseMcpExtension;
  late final PolyglotMcpRouter _mcpRouter;
  late final PolyglotMcpHttpServer _mcpServer;
  late final LocalRuntimeInstaller _localRuntimeInstaller;
  late final bool _ownsLocalRuntimeInstaller;
  late final PdaSelfUpdater _selfUpdater;
  late final bool _ownsSelfUpdater;
  late final PdaKeepAliveCoordinator _keepAlive;
  late final bool _ownsKeepAlive;
  late final PhoneUseService _phoneUse;
  late final bool _ownsPhoneUse;
  late final PdaExternalMcpController _externalMcp;
  late final bool _ownsExternalMcp;
  late final PdaPeerIdentityStore _peerIdentityStore;
  late final PdaPeerTrustStore _peerTrustStore;
  late final PdaPeerTrustSyncClient _peerTrustSyncClient;
  late final PeerRouteCoordinator _peerRouteCoordinator;
  late final bool _ownsPeerRouteCoordinator;
  late final PdaDirectTransportRouter _directRouter;
  late final StreamSubscription<PeerRouteSwitchedEvent> _routeSwitchSub;
  late final LanNetworkPlatformBridge _lanNetworkBridge;
  late final bool _ownsLanNetworkBridge;
  late final LanMdnsDiscoveryService _lanMdnsDiscovery;
  late final bool _ownsLanMdnsDiscovery;
  late final LanDirectHubConnector? _lanDirectConnector;
  late final PdaIrohRouteBridge? _irohRouteBridge;
  late final StreamSubscription<String> _networkChangeSub;

  @visibleForTesting
  int get keepAliveSyncCountForTesting => _keepAliveTracker.syncCount;
  @visibleForTesting
  PolyglotMcpHttpServer get mcpServerForTesting => _mcpServer;
  @visibleForTesting
  PdaPhoneUseMcpExtension get phoneUseMcpExtensionForTesting =>
      _phoneUseMcpExtension;
  @visibleForTesting
  HubKnowledgeSyncPort get knowledgeSyncPortForTesting => _knowledgeSyncPort;
  @visibleForTesting
  PdaSessionMirrorStore get mirrorsForTesting => _mirrors;
  @visibleForTesting
  PdaRemoteDetailManager get remoteDetailManagerForTesting =>
      _remoteDetailManager;
  @visibleForTesting
  PdaDirectTransportRouter get directRouterForTesting => _directRouter;
  late final StreamSubscription<void>? _localChangeSub;
  late final StreamSubscription<HubEnvelope>? _localEnvelopeSub;
  late final HubClientTransport _transport;
  late final PdaRelayHostBridge _relayHostBridge;
  late final PdaRemoteMediaCache _remoteMediaCache;
  late final PdaSessionMirrorStore _mirrors;
  late final PdaRemoteDetailManager _remoteDetailManager;
  final PdaControllerSlices _slices = PdaControllerSlices();
  final SingularityWorkspaceController _singularityWorkspace =
      SingularityWorkspaceController();

  Listenable get nodesListenable => _slices.nodesListenable;
  Listenable get settingsListenable => _slices.settingsListenable;
  Listenable sessionListenableFor(String nodeId, String sessionId) =>
      _slices.sessionListenableFor(nodeId, sessionId);
  @visibleForTesting
  int get activeSessionSliceCount => _slices.activeSessionSliceCount;

  /// Returns `true` when automatic resubscribe for `(nodeId, sessionId)` is
  /// paused due to budget exhaustion or a Hub `auto_resubscribe_paused` error.
  bool isSyncPaused(String nodeId, String sessionId) =>
      _envelopeRouter.isSyncPaused(nodeId, sessionId);

  bool _initialized = false;
  bool _disposed = false;

  PdaSettings get settings => _settingsController.settings;
  PdaRoomPackData? get roomPack => _settingsController.roomPack;
  String get uiMode => _settingsController.uiMode;
  bool get isRoomMode => _settingsController.isRoomMode;
  bool get isStudioMode => _settingsController.isStudioMode;
  bool get spatialWorkspaceEnabled =>
      _settingsController.spatialWorkspaceEnabled;
  SingularityWorkspaceController get singularityWorkspace =>
      _singularityWorkspace;
  DateTime? get manualUiModeAt => _settingsController.manualUiModeAt;
  String? get lastManualUiMode => _settingsController.lastManualUiMode;
  PdaDiagnosticsLog get diagnosticsLog => _diagnosticsLog;
  PdaAttachmentPicker get attachmentPicker => _attachmentPicker;
  PdaVoiceStore get voiceStore => _voiceStore;
  PdaVoiceAudioBridge get voiceAudioBridge =>
      _voiceCoordinator.voiceAudioBridge;
  ValueListenable<int> get voiceCancelEpoch =>
      _voiceCoordinator.voiceCancelEpoch;
  bool get hasVoiceSttApiKey => _voiceCoordinator.hasVoiceSttApiKey;
  String get voiceSttApiKeyMasked => _voiceCoordinator.voiceSttApiKeyMasked;
  bool get isVoiceLiveSttReady => _voiceCoordinator.isVoiceLiveSttReady;
  PdaVoicePlaybackState get voicePlaybackState =>
      _voiceCoordinator.voicePlaybackState;
  ValueListenable<PdaVoicePlaybackState> get voicePlaybackListenable =>
      _voiceCoordinator.voicePlaybackListenable;
  PdaKeepAliveCoordinator get keepAlive => _keepAlive;
  PolyglotMcpHttpServer get mcpServer => _mcpServer;
  MobileKnowledgeService get knowledgeService => _knowledgeService;
  PdaSleepTier get sleepTier => _settingsController.sleepTier;
  bool get initialized => _initialized;
  bool get isPaired => _settingsController.isPaired;
  bool get localOnlyMode => _connectionCoordinator.localOnlyMode;
  bool get pairingInFlight => _connectionCoordinator.pairingInFlight;
  bool get healthCheckInFlight => _connectionCoordinator.healthCheckInFlight;
  String? get actionError => _connectionCoordinator.actionError;

  /// Unified local node identity covering both the embedded engine ID
  /// (`android-local`) and the paired Relay Hub `deviceId` (when paired).
  LocalNodeIdentity get localNodeIdentity =>
      _settingsController.localNodeIdentity;

  /// Loads persisted settings and initiates the Relay Hub connection when
  /// already paired.
  Future<void> init({bool autoConnect = true}) async {
    if (_initialized) return;
    await _settingsController.loadInitialSettings();
    final currentSettings = _settingsController.settings;
    _keepAlive.setTier(sleepTier);
    _phoneUse.setEnabled(currentSettings.phoneUseEnabled);
    _localAcpd?.setCompactionPolicyResolver(
      ({required String agentId, String? modelId}) => _settingsController
          .settings
          .toCompactionPolicyJson(agentId: agentId, modelId: modelId),
      syncExistingSessions: false,
    );
    final tenantReady = _connectionCoordinator.configureKnowledgeTenant();
    unawaited(tenantReady);
    unawaited(_peerTrustStore.load());
    unawaited(_voiceCoordinator.initVoiceState());
    unawaited(_keepAlive.refreshPlatformStatus());
    unawaited(_phoneUse.refreshStatus());
    unawaited(refreshRoomPack());
    _initialized = true;
    _notifyNodesChanged(includeSettings: true);
    if (_localAcpd != null) {
      unawaited(
        _localAcpd.init().then((_) {
          if (!_disposed) {
            unawaited(refreshRoomPack());
          }
        }),
      );
    }
    if (autoConnect && _settingsController.settings.isPaired) {
      unawaited(
        tenantReady.then((_) {
          if (!_disposed && _settingsController.settings.isPaired) {
            return connect();
          }
        }),
      );
    }
  }

  // --- Connection, Local Runtime & App Lifecycle delegation ---

  void enterLocalOnlyMode() => _connectionCoordinator.enterLocalOnlyMode();
  void exitLocalOnlyMode() => _connectionCoordinator.exitLocalOnlyMode();
  Future<void> runLocalExecProbe() => _connectionCoordinator.runLocalExecProbe();
  LocalRuntimeStatus refreshLocalRuntimeStatus() =>
      _connectionCoordinator.refreshLocalRuntimeStatus();
  LocalLinuxContainerStatus refreshLocalLinuxContainerStatus() =>
      _connectionCoordinator.refreshLocalLinuxContainerStatus();
  void setProotDisableSeccomp(bool disabled) =>
      _connectionCoordinator.setProotDisableSeccomp(disabled);
  Future<LocalLinuxContainerStatus> installLocalLinuxContainer({
    String url = kDefaultUbuntuRootfsUrl,
    String? expectedSha256 = kDefaultUbuntuRootfsSha256,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    void Function(String line)? onLog,
  }) => _connectionCoordinator.installLocalLinuxContainer(
    url: url,
    expectedSha256: expectedSha256,
    onProgress: onProgress,
    onLog: onLog,
  );
  Future<ProcessResult> selfTestLocalLinuxContainer() =>
      _connectionCoordinator.selfTestLocalLinuxContainer();
  ProotLaunchSpec buildLocalLinuxContainerLaunchSpec({
    required List<String> command,
    String workingDirectory = '/workspace',
    bool? disableSeccomp,
  }) => _connectionCoordinator.buildLocalLinuxContainerLaunchSpec(
    command: command,
    workingDirectory: workingDirectory,
    disableSeccomp: disableSeccomp,
  );
  Future<void> upsertLocalProvider({
    required String id,
    required String name,
    String providerKind = 'custom',
    required String command,
    List<String> args = const <String>[],
    Map<String, String> env = const <String, String>{},
    List<String> fallbackSearchPaths = const <String>[],
  }) => _connectionCoordinator.upsertLocalProvider(
    id: id,
    name: name,
    providerKind: providerKind,
    command: command,
    args: args,
    env: env,
    fallbackSearchPaths: fallbackSearchPaths,
  );
  Future<void> removeLocalProvider(String providerId) =>
      _connectionCoordinator.removeLocalProvider(providerId);
  Future<Map<String, Object?>> probeLocalProvider(
    String providerId, {
    String? workingDirectory,
  }) => _connectionCoordinator.probeLocalProvider(
    providerId,
    workingDirectory: workingDirectory,
  );
  Future<Map<String, Object?>> authenticateLocalProvider({
    required String providerId,
    required String methodId,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
  }) => _connectionCoordinator.authenticateLocalProvider(
    providerId: providerId,
    methodId: methodId,
    meta: meta,
    logoutFirst: logoutFirst,
  );
  Future<void> cancelLocalProviderAuth(String providerId) =>
      _connectionCoordinator.cancelLocalProviderAuth(providerId);
  Future<bool> submitLocalProviderAuthInput(String providerId, String input) =>
      _connectionCoordinator.submitLocalProviderAuthInput(providerId, input);
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrors.mirrorFor(nodeId, sessionId);
  HubNodeInfo? nodeById(String nodeId) =>
      _connectionCoordinator.nodeById(nodeId);
  @visibleForTesting
  void setNodesForTesting(List<HubNodeInfo>? nodes) =>
      _connectionCoordinator.setNodesForTesting(nodes);
  int get totalPendingApprovals => _connectionCoordinator.totalPendingApprovals;
  Future<HubHealthInfo?> testHubHealth(String serverUrl) =>
      _connectionCoordinator.testHubHealth(serverUrl);
  Future<bool> pairAndConnect({
    required String serverUrl,
    required String pairingCode,
    required String deviceName,
  }) => _connectionCoordinator.pairAndConnect(
    serverUrl: serverUrl,
    pairingCode: pairingCode,
    deviceName: deviceName,
  );
  Future<void> connect({bool preserveMirrors = true}) =>
      _connectionCoordinator.connect(preserveMirrors: preserveMirrors);
  Future<void> disconnect() => _connectionCoordinator.disconnect();
  Future<void> unpair() => _connectionCoordinator.unpair();
  Future<void> refreshNodes() => _connectionCoordinator.refreshNodes();
  void handleAppBackgrounded() =>
      _connectionCoordinator.handleAppBackgrounded();
  void handleAppResumed() => _connectionCoordinator.handleAppResumed();
  void clearActionError() => _connectionCoordinator.clearActionError();

  // --- PLG-41 Peer Identity, Trust Cache & Route Coordinator delegation ---

  PdaPeerIdentityStore get peerIdentityStore => _peerIdentityStore;
  PdaPeerTrustStore get peerTrustStore => _peerTrustStore;
  PeerRouteCoordinator get peerRouteCoordinator => _peerRouteCoordinator;
  LanMdnsDiscoveryService get lanMdnsDiscovery => _lanMdnsDiscovery;
  LanDirectHubConnector? get lanDirectConnector => _lanDirectConnector;
  PdaIrohRouteBridge? get irohRouteBridge => _irohRouteBridge;
  String get irohRelayUrl => _settingsController.irohRelayUrl;
  Stream<PeerRouteSwitchedEvent> get peerRouteSwitches =>
      _peerRouteCoordinator.routeSwitches;

  /// Registers a pluggable transport connector (for example `PLG-42` LAN
  /// Direct or `PLG-43` iroh P2P) on [peerRouteCoordinator].
  void registerTransportConnector(HubTransportConnector connector) =>
      _connectionCoordinator.registerTransportConnector(connector);

  /// Returns the currently active [HubTransportKind] serving [nodeId].
  HubTransportKind? activeTransportKindFor(String nodeId) =>
      _connectionCoordinator.activeTransportKindFor(nodeId);

  /// Builds a trust-anchored [PeerRouteCandidate] for [nodeId].
  PeerRouteCandidate buildRouteCandidateFor(
    String nodeId, {
    String? networkId,
  }) => _connectionCoordinator.buildRouteCandidateFor(
    nodeId,
    networkId: networkId,
  );

  /// Triggers an event-driven route probe for [nodeId] using live Hub hints
  /// merged with offline [PeerTrustCache] endpoints.
  Future<HubBoundLink?> probePeerRoute(
    String nodeId, {
    ProbeTrigger trigger = ProbeTrigger.manual,
    bool bypassNegativeCache = false,
  }) => _connectionCoordinator.probePeerRoute(
    nodeId,
    trigger: trigger,
    bypassNegativeCache: bypassNegativeCache,
  );

  /// Uploads this device's Ed25519 public key (PoP) and reconciles the local
  /// [PeerTrustCache] with `polyglot-server`.
  Future<void> syncPeerIdentityAndTrust({bool force = false}) =>
      _connectionCoordinator.syncPeerIdentityAndTrust(force: force);

  /// Handles an OS network transition (Wi-Fi/cellular handoff): clears
  /// AP-isolation negative caches and triggers event-driven route probing.
  void handleNetworkChanged(String networkKey) =>
      _connectionCoordinator.handleNetworkChanged(networkKey);

  // --- Settings & Room Pack delegation ---

  Future<void> setSleepTier(PdaSleepTier tier) =>
      _settingsController.setSleepTier(tier);
  void setTerminalBusy(bool busy, {String label = 'Linux Terminal running'}) =>
      _keepAliveTracker.setTerminalBusy(busy, label: label);
  void _syncKeepAliveWorkload() => _keepAliveTracker.sync();
  Future<void> setThemeMode(String themeMode) =>
      _settingsController.setThemeMode(themeMode);
  Future<void> setAccentId(String accentId) =>
      _settingsController.setAccentId(accentId);
  Future<void> setSpatialWorkspaceEnabled(bool enabled) =>
      _settingsController.setSpatialWorkspaceEnabled(enabled);
  Future<void> setUiMode(String mode, {bool isManual = true}) =>
      _settingsController.setUiMode(mode, isManual: isManual);
  Future<void> toggleUiMode({bool isManual = true}) =>
      _settingsController.toggleUiMode(isManual: isManual);
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  }) => _settingsController.setUiModeFromMcp(mode: mode, force: force);
  Future<bool> refreshRoomPack() => _settingsController.refreshRoomPack();
  Future<bool> reloadRoomPack() => _settingsController.refreshRoomPack();
  Future<void> setPhoneUseEnabled(bool enabled) =>
      _settingsController.setPhoneUseEnabled(enabled);
  Future<void> setModelCompactionPolicy({
    required String agentId,
    required String modelId,
    required ModelCompactionPolicy policy,
  }) => _settingsController.setModelCompactionPolicy(
    agentId: agentId,
    modelId: modelId,
    policy: policy,
  );
  Future<void> removeModelCompactionPolicy(String key) =>
      _settingsController.removeModelCompactionPolicy(key);
  List<LocalCompactionModelOption> discoverLocalCompactionModels() =>
      _settingsController.discoverLocalCompactionModels();
  Future<void> setShareAsRelayNode(bool enabled) =>
      _settingsController.setShareAsRelayNode(enabled);
  Future<void> setIrohRelayUrl(String rawUrl) =>
      _settingsController.setIrohRelayUrl(rawUrl);
  String? preferredAgentForNode(String nodeId) =>
      _settingsController.preferredAgentForNode(nodeId);
  Future<void> setPreferredAgentForNode(String nodeId, String? agentId) =>
      _settingsController.setPreferredAgentForNode(nodeId, agentId);

  // --- Voice delegation ---

  Future<void> setVoiceLiveTranscriptEnabled(bool enabled) =>
      _voiceCoordinator.setVoiceLiveTranscriptEnabled(enabled);
  Future<void> setVoiceDirectAudioOnly(bool enabled) =>
      _voiceCoordinator.setVoiceDirectAudioOnly(enabled);
  Future<void> setVoiceSttProvider(String providerId) =>
      _voiceCoordinator.setVoiceSttProvider(providerId);
  Future<void> setVoiceSttModel(String model) =>
      _voiceCoordinator.setVoiceSttModel(model);
  Future<void> setVoiceSttCustomEndpoint(String rawUrl) =>
      _voiceCoordinator.setVoiceSttCustomEndpoint(rawUrl);
  Future<void> setVoiceCacheMaxMb(int maxMb) =>
      _voiceCoordinator.setVoiceCacheMaxMb(maxMb);
  Future<void> saveVoiceSttApiKey(String rawKey) =>
      _voiceCoordinator.saveVoiceSttApiKey(rawKey);
  Future<void> clearVoiceSttApiKey() => _voiceCoordinator.clearVoiceSttApiKey();
  PdaVoiceSttSession? createVoiceSttSessionFor(
    String nodeId,
    String sessionId,
  ) => _voiceCoordinator.createVoiceSttSessionFor(nodeId, sessionId);
  Future<void> toggleVoicePlayback({
    required String voiceId,
    required String localPath,
  }) => _voiceCoordinator.toggleVoicePlayback(
    voiceId: voiceId,
    localPath: localPath,
  );
  Future<void> seekVoicePlayback(String voiceId, int positionMs) =>
      _voiceCoordinator.seekVoicePlayback(voiceId, positionMs);
  Future<void> stopVoicePlayback() => _voiceCoordinator.stopVoicePlayback();
  Future<void> toggleVoicePin(String voiceId) =>
      _voiceCoordinator.toggleVoicePin(voiceId);
  Future<PdaVoiceRecord> sendVoiceMessage({
    required String nodeId,
    required String sessionId,
    required VoiceRecordingArtifact artifact,
    required String transcript,
    required VoiceTranscriptSource transcriptSource,
    List<Map<String, Object?>> extraAttachments =
        const <Map<String, Object?>>[],
    String companionText = '',
    String dispatchMode = 'normal',
    bool deleteArtifactOnFailure = true,
  }) => _voiceCoordinator.sendVoiceMessage(
    nodeId: nodeId,
    sessionId: sessionId,
    artifact: artifact,
    transcript: transcript,
    transcriptSource: transcriptSource,
    extraAttachments: extraAttachments,
    companionText: companionText,
    dispatchMode: dispatchMode,
    deleteArtifactOnFailure: deleteArtifactOnFailure,
  );

  // --- Workspace catalog & config overlay delegation ---

  List<HubRemoteCommandSummary> availableCommandsFor(
    String nodeId,
    String sessionId,
  ) => _workspaceCatalog.availableCommandsFor(nodeId, sessionId);
  List<HubRemoteSkillSummary> availableSkillsFor(
    String nodeId,
    String sessionId,
  ) => _workspaceCatalog.availableSkillsFor(nodeId, sessionId);
  Future<void> ensureSkillsAndCommandsLoaded(
    String nodeId,
    String sessionId,
  ) => _workspaceCatalog.ensureSkillsAndCommandsLoaded(nodeId, sessionId);
  Future<List<String>> listWorkspaceFilesFor(
    String nodeId,
    String sessionId, {
    int maxFiles = 300,
  }) => _workspaceCatalog.listWorkspaceFilesFor(
    nodeId,
    sessionId,
    maxFiles: maxFiles,
  );
  List<({HubRemoteSession session, String nodeName, bool isLocal})>
  mentionableSessionsFor(String currentNodeId, String currentSessionId) =>
      _workspaceCatalog.mentionableSessionsFor(currentNodeId, currentSessionId);
  List<HubRemoteConfigOption> sessionConfigOptionsFor(
    String nodeId,
    String sessionId,
  ) => _configOverlay.sessionConfigOptionsFor(nodeId, sessionId);

  // --- Session dispatcher delegation ---

  PdaSessionRuntimeState runtimeStateFor(String nodeId, String sessionId) =>
      _sessionDispatcher.runtimeStateFor(nodeId, sessionId);
  PdaResolvedRunStatus resolveRunStatus(String nodeId, String sessionId) =>
      _sessionDispatcher.resolveRunStatus(nodeId, sessionId);
  String? attachmentStagingDirFor(String nodeId, String sessionId) =>
      _sessionDispatcher.attachmentStagingDirFor(nodeId, sessionId);
  Future<HubFileTransferResultFile> uploadAttachmentToRemoteNode({
    required String nodeId,
    required String sessionId,
    required String localPath,
    required String filename,
    String? mimeType,
    String? transferId,
    void Function(int percent)? onProgress,
    HubRelayCancellationToken? cancelToken,
  }) => _sessionDispatcher.uploadAttachmentToRemoteNode(
    nodeId: nodeId,
    sessionId: sessionId,
    localPath: localPath,
    filename: filename,
    mimeType: mimeType,
    transferId: transferId,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );
  Future<void> abortRemoteAttachmentUpload({
    required String nodeId,
    required String transferId,
    String? reason,
  }) => _sessionDispatcher.abortRemoteAttachmentUpload(
    nodeId: nodeId,
    transferId: transferId,
    reason: reason,
  );
  List<PdaEntryAttachmentSummary> entryAttachments(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _sessionDispatcher.entryAttachments(nodeId, sessionId, entryId);
  PdaChildCompletionEntry? entryChildCompletion(
    String nodeId,
    String sessionId,
    String entryId,
  ) => _sessionDispatcher.entryChildCompletion(nodeId, sessionId, entryId);
  Map<String, PdaChildCompletionEntry> entryChildCompletions(
    String nodeId,
    String sessionId,
  ) => _sessionDispatcher.entryChildCompletions(nodeId, sessionId);
  Future<void> sendMessage({
    required String nodeId,
    required String sessionId,
    required String rawInput,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String dispatchMode = 'normal',
    bool forceInterrupt = false,
    String? sourceNodeId,
    String? sourceSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
    HostTurnMeta? turnMeta,
  }) => _sessionDispatcher.sendMessage(
    nodeId: nodeId,
    sessionId: sessionId,
    rawInput: rawInput,
    attachments: attachments,
    dispatchMode: dispatchMode,
    forceInterrupt: forceInterrupt,
    sourceNodeId: sourceNodeId,
    sourceSessionId: sourceSessionId,
    notifyParentOnComplete: notifyParentOnComplete,
    dispatchId: dispatchId,
    turnMeta: turnMeta,
  );
  Future<void> dispatchHostDistillationTurn({
    required String nodeId,
    required String sessionId,
    String? sessionTitle,
  }) => _sessionDispatcher.dispatchHostDistillationTurn(
    nodeId: nodeId,
    sessionId: sessionId,
    sessionTitle: sessionTitle,
  );
  Future<void> cancelBackgroundTask({
    required String nodeId,
    required String sessionId,
    required String taskId,
  }) => _sessionDispatcher.cancelBackgroundTask(
    nodeId: nodeId,
    sessionId: sessionId,
    taskId: taskId,
  );
  Future<void> controlPromptQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) => _sessionDispatcher.controlPromptQueue(
    nodeId: nodeId,
    sessionId: sessionId,
    action: action,
    itemId: itemId,
    text: text,
    workflowModeName: workflowModeName,
    pauseReason: pauseReason,
  );
  void cancelTurn(String nodeId, String sessionId) =>
      _sessionDispatcher.cancelTurn(nodeId, sessionId);
  String? decideApproval({
    required HubRemoteApprovalRequest request,
    required HubApprovalOutcome outcome,
  }) => _sessionDispatcher.decideApproval(request: request, outcome: outcome);
  Future<void> setSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) => _sessionDispatcher.setSessionConfig(
    nodeId: nodeId,
    sessionId: sessionId,
    configId: configId,
    value: value,
  );
  Future<void> loadOlderEntries(
    String nodeId,
    String sessionId, {
    int limit = 60,
  }) => _sessionDispatcher.loadOlderEntries(nodeId, sessionId, limit: limit);
  List<PdaSideBranch> sideBranchesFor(String nodeId, String sessionId) =>
      _mirrors.sideBranchesFor(nodeId, sessionId);
  Map<String, List<HubRemoteTranscriptEntry>> branchEntriesMapFor(
    String nodeId,
    String sessionId,
  ) => _mirrors.branchEntriesMapFor(nodeId, sessionId);
  List<HubRemoteTranscriptEntry> branchEntriesFor(
    String nodeId,
    String sessionId,
    String branchId,
  ) => _mirrors.branchEntriesFor(nodeId, sessionId, branchId);
  Future<List<PdaSideBranch>> broadcastBranches({
    required String nodeId,
    required String sessionId,
    required String prompt,
    required List<PdaBranchTargetSpec> targets,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String returnPolicy = 'manual',
  }) => _sessionDispatcher.broadcastBranches(
    nodeId: nodeId,
    sessionId: sessionId,
    prompt: prompt,
    targets: targets,
    attachments: attachments,
    returnPolicy: returnPolicy,
  );
  Future<void> sendBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) => _sessionDispatcher.sendBranchPrompt(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    prompt: prompt,
    bypassPermissions: bypassPermissions,
  );
  Future<void> landBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    bool switchAdopted = false,
  }) => _sessionDispatcher.landBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
    switchAdopted: switchAdopted,
  );
  Future<void> pruneBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) => _sessionDispatcher.pruneBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
  );
  Future<void> cancelBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) => _sessionDispatcher.cancelBranch(
    nodeId: nodeId,
    sessionId: sessionId,
    branchId: branchId,
  );

  // --- Session lifecycle & actions delegation ---

  void subscribeSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    bool forceFullSnapshot = false,
  }) => _sessionLifecycle.subscribeSession(
    nodeId,
    sessionId,
    trigger: trigger,
    forceFullSnapshot: forceFullSnapshot,
  );
  void enterSession(String nodeId, String sessionId) =>
      _sessionLifecycle.enterSession(nodeId, sessionId);
  Future<void> forceResyncSession(String nodeId, String sessionId) =>
      _sessionLifecycle.forceResyncSession(nodeId, sessionId);
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? initialPrompt,
    String? reasoningEffort,
    bool bypassPermissions = false,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
  }) => _sessionLifecycle.createRemoteSession(
    nodeId: nodeId,
    agentId: agentId,
    projectId: projectId,
    workspacePath: workspacePath,
    title: title,
    modelId: modelId,
    thoughtLevel: thoughtLevel,
    initialPrompt: initialPrompt,
    reasoningEffort: reasoningEffort,
    bypassPermissions: bypassPermissions,
    parentSessionId: parentSessionId,
    parentNodeId: parentNodeId,
    notifyParentOnComplete: notifyParentOnComplete,
  );
  List<HubRemoteAgent> agentsForNode(String nodeId) =>
      _sessionLifecycle.agentsForNode(nodeId);
  List<HubRemoteConfigOption> cachedConfigOptionsForAgent(
    String nodeId,
    String agentId,
  ) => _sessionLifecycle.cachedConfigOptionsForAgent(nodeId, agentId);
  Future<void> switchSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelId,
    String? targetModelLabel,
    String? summaryNote,
  }) => _sessionLifecycle.switchSessionProvider(
    nodeId: nodeId,
    sessionId: sessionId,
    targetAgentId: targetAgentId,
    targetAgentName: targetAgentName,
    targetModelId: targetModelId,
    targetModelLabel: targetModelLabel,
    summaryNote: summaryNote,
  );
  bool canManageSession(String nodeId) =>
      _sessionLifecycle.canManageSession(nodeId);
  Future<void> renameSession({
    required String nodeId,
    required String sessionId,
    required String title,
  }) => _sessionLifecycle.renameSession(
    nodeId: nodeId,
    sessionId: sessionId,
    title: title,
  );
  String? latestSessionPreview(String nodeId, String sessionId) =>
      _sessionLifecycle.latestSessionPreview(nodeId, sessionId);
  Future<void> togglePinSession({
    required String nodeId,
    required String sessionId,
    required bool pinned,
  }) => _sessionLifecycle.togglePinSession(
    nodeId: nodeId,
    sessionId: sessionId,
    pinned: pinned,
  );
  Future<void> deleteSession({
    required String nodeId,
    required String sessionId,
  }) => _sessionLifecycle.deleteSession(nodeId: nodeId, sessionId: sessionId);

  // --- Project service delegation ---

  String get localWorkspacesRootPath => _projectService.localWorkspacesRootPath;
  Future<void> addLocalProject({required String rootPath, String? name}) =>
      _projectService.addLocalProject(rootPath: rootPath, name: name);
  bool canAddProject(String nodeId) => _projectService.canAddProject(nodeId);
  bool supportsProjectRenameOrRemove(String nodeId) =>
      _projectService.supportsProjectRenameOrRemove(nodeId);
  Future<void> addProjectForNode({
    required String nodeId,
    required String rootPath,
    String? name,
    bool createIfMissing = false,
  }) => _projectService.addProjectForNode(
    nodeId: nodeId,
    rootPath: rootPath,
    name: name,
    createIfMissing: createIfMissing,
  );
  Future<void> renameProject({
    required String nodeId,
    required String projectId,
    required String name,
  }) => _projectService.renameProject(
    nodeId: nodeId,
    projectId: projectId,
    name: name,
  );
  Future<void> removeProject({
    required String nodeId,
    required String projectId,
  }) => _projectService.removeProject(nodeId: nodeId, projectId: projectId);

  /// Returns true when [nodeId] explicitly refers to this local device (either
  /// `android-local` or its paired Relay Hub `deviceId`).
  bool isLocalNode(String nodeId) => localNodeIdentity.matchesExplicit(nodeId);

  /// Returns true when the embedded on-device engine is loaded or injected and
  /// ready to operate offline in Local Mode without a Relay Hub.
  bool get canUseLocalMode => _connectionCoordinator.canUseLocalMode;

  HubRelayConnectionState get connectionState => _transport.connectionState;
  bool get isConnected => _transport.isConnected;
  bool get isRegisteredAsRelayNode => _transport.isRegisteredAsNode;
  bool get shareAsRelayNode => _settingsController.settings.shareAsRelayNode;
  bool get relayNodeRegistering => _relayHostBridge.isRegistering;
  bool get relayNodeRoleUpgradeRequired => _relayHostBridge.roleUpgradeRequired;
  String? get relayNodeRegistrationError => _relayHostBridge.registrationError;
  PdaRelayHostBridge get relayHostBridge => _relayHostBridge;

  /// Bounded on-device remote media loader and SHA-256 LRU disk cache.
  PdaRemoteMediaCache get remoteMediaCache => _remoteMediaCache;

  /// Streams raw binary file bytes from a remote Relay Hub node over HTTP
  /// (`GET /v1/nodes/{nodeId}/files/raw`).
  ///
  /// Forwards optional [ifNoneMatch] so the target node can short-circuit with
  /// HTTP 304 Not Modified when the remote file has not changed.
  Future<HubRemoteFileBytesResult> fetchRemoteFileBytes({
    required String nodeId,
    required String path,
    String? workspacePath,
    int? maxWidth,
    String? ifNoneMatch,
  }) async {
    final override = remoteFileBytesFetcherOverride;
    if (override != null) {
      return override(
        nodeId: nodeId,
        path: path,
        workspacePath: workspacePath,
        maxWidth: maxWidth,
        ifNoneMatch: ifNoneMatch,
      );
    }
    return _directRouter.fetchRemoteFileBytes(
      nodeId: nodeId,
      path: path,
      workspacePath: workspacePath,
      maxWidth: maxWidth,
      ifNoneMatch: ifNoneMatch,
    );
  }

  /// Streams an expanded entry image asset from a remote node over HTTP
  /// (`GET /v1/nodes/{nodeId}/files/raw?sourceKind=entry_asset&...`).
  Future<HubRemoteFileBytesResult> fetchRemoteEntryAssetBytes({
    required String nodeId,
    required String sessionId,
    required String entryId,
    required String assetId,
    String? traceEntryId,
    int? maxWidth,
    String? ifNoneMatch,
  }) async {
    final override = remoteEntryAssetBytesFetcherOverride;
    if (override != null) {
      return override(
        nodeId: nodeId,
        sessionId: sessionId,
        entryId: entryId,
        assetId: assetId,
        traceEntryId: traceEntryId,
        maxWidth: maxWidth,
        ifNoneMatch: ifNoneMatch,
      );
    }
    return _directRouter.fetchRemoteEntryAssetBytes(
      nodeId: nodeId,
      sessionId: sessionId,
      entryId: entryId,
      assetId: assetId,
      traceEntryId: traceEntryId,
      maxWidth: maxWidth,
      ifNoneMatch: ifNoneMatch,
    );
  }

  /// Fetches a single paginated detail slice (`session.entry.detail.get`) for
  /// a remote entry or approval through the single-flight page scheduler.
  Future<SessionEntryDetailResult> fetchRemoteEntryDetail({
    required String nodeId,
    required String sessionId,
    required DetailTarget target,
    List<DetailKind>? kinds,
    DetailPageCursor? cursor,
    String? ifNoneMatchTag,
    HubRelayCancellationToken? cancelToken,
  }) {
    final override = remoteEntryDetailFetcherOverride;
    if (override != null) {
      return override(
        nodeId: nodeId,
        sessionId: sessionId,
        target: target,
        kinds: kinds,
        cursor: cursor,
        ifNoneMatchTag: ifNoneMatchTag,
        cancelToken: cancelToken,
      );
    }
    return _directRouter.fetchRemoteSessionEntryDetail(
      nodeId: nodeId,
      sessionId: sessionId,
      target: target,
      kinds: kinds,
      cursor: cursor,
      ifNoneMatchTag: ifNoneMatchTag,
      cancelToken: cancelToken,
    );
  }

  /// Returns the remote ADR 0007 catalog/detail overlay for `(nodeId, sessionId)`.
  PdaRemoteSessionCatalogOverlay? catalogOverlayFor(
    String nodeId,
    String sessionId,
  ) => _mirrors.catalogOverlayFor(nodeId, sessionId);

  /// Requests on-demand detail loading when the user expands a remote card
  /// (`tool_call`, `thought`, `local_shell`, or `landedTrace` item) or taps
  /// manual Retry. No-ops on local `acpd-ffi` sessions.
  Future<void> requestEntryDetail({
    required String nodeId,
    required String sessionId,
    required String entryId,
    String? traceEntryId,
    bool forceRetry = false,
  }) {
    if (isLocalNode(nodeId)) return Future<void>.value();
    return _remoteDetailManager.requestEntryDetail(
      sessionKey: PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
      nodeId: nodeId,
      sessionId: sessionId,
      entryId: entryId,
      traceEntryId: traceEntryId,
      forceRetry: forceRetry,
    );
  }

  /// Stops running detail pulls when the user collapses a remote card.
  void collapseEntryDetail({
    required String nodeId,
    required String sessionId,
    required String entryId,
    String? traceEntryId,
  }) {
    if (isLocalNode(nodeId)) return;
    _remoteDetailManager.collapseEntryDetail(
      sessionKey: PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
      entryId: entryId,
      traceEntryId: traceEntryId,
    );
  }

  /// Loads the next detail page for an oversized pending remote approval.
  Future<void> loadMoreApprovalDetail({
    required String nodeId,
    required String sessionId,
    required String approvalId,
  }) {
    if (isLocalNode(nodeId)) return Future<void>.value();
    return _remoteDetailManager.loadMoreApprovalDetail(
      sessionKey: PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
      nodeId: nodeId,
      sessionId: sessionId,
      approvalId: approvalId,
    );
  }

  /// Marks `(nodeId, sessionId)` inactive, stops active remote detail pulls,
  /// and triggers bounded LRU eviction for inactive idle mirrors.
  void leaveSession(String nodeId, String sessionId) =>
      _sessionLifecycle.leaveSession(nodeId, sessionId);

  /// Evicts all eligible inactive, idle session mirrors under OS memory
  /// pressure while preserving active, running, queued, and pending-approval
  /// sessions. Returns the number of evicted mirrors.
  int handleMemoryPressure() => _sessionLifecycle.handleMemoryPressure();

  String? get connectionError => _transport.lastError;
  HubHealthInfo? get lastHealth => _transport.lastHealth;

  List<HubNodeInfo> get nodes => _connectionCoordinator.nodes;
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
  PdaExternalMcpController get externalMcp => _externalMcp;
  bool get phoneUseEnabled => _settingsController.settings.phoneUseEnabled;
  bool get mcpPhoneUseEnabled => _phoneUseMcpExtension.isEnabled;
  int get mcpPhoneUseToolCount => PdaPhoneUseMcpExtension.toolCount;
  int get mcpAppToolCount => _mcpRouter.protocolSpec
      .buildAppToolsList(
        extensions: _mcpRouter.extensions,
        includeExternalMcpTools:
            _mcpRouter.getExternalMcpBridge?.call() != null,
      )
      .length;
  List<LocalProviderConfig> get localSavedProviders =>
      _localAcpd?.savedProviders ?? const <LocalProviderConfig>[];
  Stream<({String providerId, String line})> get localAuthStderrLines =>
      _localAcpd?.authStderrLines ??
      const Stream<({String providerId, String line})>.empty();
  Stream<String> get localOpenUrlRequests =>
      _localAcpd?.openUrlRequests ?? const Stream<String>.empty();
  PdaSessionMirrorStore get mirrorStore => _mirrors;

  void _notifyNodesChanged({bool includeSettings = false}) {
    if (_disposed) return;
    _slices.notifyNodes();
    _slices.notifyAllSessions();
    if (includeSettings) _slices.notifySettings();
    _notifyRootIfAlive();
  }

  void _notifyRuntimeAndSettingsChanged() =>
      _notifyNodesChanged(includeSettings: true);

  void _notifySettingsChanged() {
    if (_disposed) return;
    _slices.notifySettings();
    _notifyRootIfAlive();
  }

  void _notifySessionChanged(String nodeId, String sessionId) {
    if (_disposed) return;
    _slices.notifySession(nodeId, sessionId);
    _notifyRootIfAlive();
  }

  void _notifyRootIfAlive() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionDispatcher.cancelAllWatchdogs();
    _voiceCoordinator.dispose();
    _voiceStore.removeListener(_notifySettingsChanged);
    if (_ownsVoiceStore) _voiceStore.dispose();
    _localRuntimeInstaller.removeListener(_notifyRuntimeAndSettingsChanged);
    if (_ownsLocalRuntimeInstaller) _localRuntimeInstaller.dispose();
    _selfUpdater.removeListener(_notifySettingsChanged);
    if (_ownsSelfUpdater) _selfUpdater.dispose();
    _keepAlive.removeListener(_notifySettingsChanged);
    if (_ownsKeepAlive) _keepAlive.dispose();
    _phoneUse.removeListener(_notifySettingsChanged);
    if (_ownsPhoneUse) _phoneUse.dispose();
    _externalMcp.removeListener(_notifySettingsChanged);
    if (_ownsExternalMcp) _externalMcp.dispose();
    _knowledgeService.removeListener(_notifySettingsChanged);
    if (_ownsKnowledgeService) _knowledgeService.dispose();
    _knowledgeSyncPort.dispose();
    unawaited(_localChangeSub?.cancel());
    unawaited(_localEnvelopeSub?.cancel());
    unawaited(_routeSwitchSub.cancel());
    unawaited(_networkChangeSub.cancel());
    if (_ownsLanMdnsDiscovery) {
      _lanMdnsDiscovery.dispose();
    }
    if (_ownsLanNetworkBridge) {
      _lanNetworkBridge.dispose();
    }
    _directRouter.dispose();
    _connectionCoordinator.dispose();
    if (_irohRouteBridge != null) {
      unawaited(_irohRouteBridge.dispose());
    }
    if (_ownsPeerRouteCoordinator) {
      unawaited(_peerRouteCoordinator.dispose());
    }
    _remoteDetailManager.clearAll();
    _mirrors.dispose();
    _slices.dispose();
    _singularityWorkspace.dispose();
    _relayHostBridge.dispose();
    unawaited(_mcpServer.close());
    _localAcpd?.dispose();
    _transport.dispose();
    super.dispose();
  }
}
