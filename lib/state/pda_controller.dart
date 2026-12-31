import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../knowledge/hub_knowledge_sync_port.dart';
import '../knowledge/mobile_context_radar_hook.dart';
import '../knowledge/mobile_knowledge_service.dart';
import '../knowledge/mobile_knowledge_store.dart';
import 'auto_resubscribe_budget.dart';
import 'local_acpd_service.dart';
import 'local_linux_container.dart';
import 'local_runtime_installer.dart';
import 'local_session_record.dart';
import 'pda_attachments.dart';
import 'pda_branches.dart';
import 'pda_controller_slices.dart';
import 'pda_diagnostics_log.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_keep_alive_workload_tracker.dart';
import 'pda_mcp_server.dart';
import 'pda_mcp_tool_result.dart';
import 'pda_relay_host_bridge.dart';
import 'pda_remote_detail_manager.dart';
import 'pda_remote_media_cache.dart';
import 'pda_room_pack_loader.dart';
import 'pda_self_updater.dart';
import 'pda_session_config_overlay.dart';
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
import 'singularity_workspace_controller.dart';

part 'pda_controller_mcp_delegate.dart';
part 'pda_controller_projects.dart';
part 'pda_controller_session_actions.dart';
part 'pda_controller_connection.dart';
part 'pda_controller_prompts.dart';
part 'pda_controller_sessions.dart';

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
    PdaRoomPackLoader? roomPackLoader,
    PdaVoiceStore? voiceStore,
    PdaVoiceSecretStore? voiceSecretStore,
    PdaVoiceAudioBridge? voiceAudioBridge,
    MobileKnowledgeService? knowledgeService,
    Future<Directory> Function()? knowledgeSupportDirProvider,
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
  }) : _diagnosticsLog = diagnosticsLog ?? PdaDiagnosticsLog.instance,
       _attachmentPicker = attachmentPicker ?? AndroidPdaAttachmentPicker(),
       _knowledgeSupportDirProvider =
           knowledgeSupportDirProvider ?? getApplicationSupportDirectory {
    final resolvedSettingsStore = settingsStore ?? FilePdaSettingsStore();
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
    if (enableLocalAcpd || localAcpdService != null) {
      _localAcpd = localAcpdService ?? LocalAcpdService();
    }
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
        if (_settings.shareAsRelayNode &&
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
        _notifyNodesChanged();
      });
      _localEnvelopeSub = _localAcpd!.envelopeStream.listen(
        _handleLocalEngineEnvelope,
      );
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
        localHubDeviceIdProvider: () => _settings.deviceId,
      );
      _ownsKnowledgeService = true;
    }
    _knowledgeService.addListener(_notifySettingsChanged);
    _mcpServer = PdaMcpServer(
      delegate: _PdaControllerMcpDelegate(this),
      phoneUseService: _phoneUse,
      knowledgeService: _knowledgeService,
    );
    if (_localAcpd != null) {
      _localAcpd!.hookPipeline.addRunner(
        MobileContextRadarHook(
          knowledgeService: _knowledgeService,
          hasExistingTranscriptProvider: (sessionId) {
            final rec = _localAcpd?.sessionStore.records[sessionId];
            return rec != null && rec.entries.isNotEmpty;
          },
        ),
      );
      _localAcpd!.setMcpServersProvider((sessionId) async {
        if (_disposed) return const <Map<String, Object?>>[];
        await _mcpServer.ensureStarted();
        return _mcpServer.mcpServersForSession(sessionId);
      });
      _localAcpd!.setMountedMcpServerNamesProvider(
        () => _mcpServer.mountedServerNames,
      );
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
          _sendRemoteSubscribe(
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
      onMirrorChanged: _handleMirrorChanged,
    );
    _remoteDetailManager = PdaRemoteDetailManager(
      isConnected: () => _transport.isConnected,
      getEntries: _mirrors.entriesByKey,
      getOverlay: _mirrors.catalogOverlayByKey,
      applyUpdate: _mirrors.applyRemoteDetailUpdate,
      onFetchEntryDetail: fetchRemoteEntryDetail,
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
      onSubscribeUpToDate: (nodeId, sessionId) {
        _refillAutoResubscribeBudget(nodeId, sessionId);
        _mirrors.handleSubscribeUpToDate(nodeId, sessionId);
        _diagnosticsLog.info(
          'sync',
          'Session up to date ($nodeId/$sessionId)',
        );
      },
      onAutoResubscribePaused: _handleAutoResubscribePaused,
      onNodeInventorySessions: _mirrors.syncHeadersFromInventory,
      onTeardown: ({required preserveMirrors}) {
        _knownOnlineRemoteNodeIds.clear();
        _relayHostBridge.resetConnectionState();
        _knowledgeService.handleHubDisconnected();
        if (preserveMirrors) {
          _remoteDetailManager.stopAllOnDisconnect();
          _autoResubscribe.refundUnanswered();
        } else {
          _remoteDetailManager.clearAll();
          _autoResubscribe.clear();
          _cancelRemoteWatchdogs();
          _mirrors.clearRemoteMirrors(localIdentity: localNodeIdentity);
        }
      },
      onUnexpectedDisconnect: () {
        _diagnosticsLog.warn(
          'sync',
          'Hub WebSocket disconnected unexpectedly; marking remote mirrors for resync',
        );
        _remoteDetailManager.stopAllOnDisconnect();
        _autoResubscribe.refundUnanswered();
        _cancelRemoteWatchdogs();
        _relayHostBridge.resetConnectionState();
        _knowledgeService.handleHubDisconnected();
        _mirrors.beginReconnectResyncAll(excludeIdentity: localNodeIdentity);
      },
      onAfterConnectedRefresh: ({
        required isAutoReconnect,
        required preserveMirrors,
      }) {
        _knowledgeService.handleHubConnected();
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
            _sendRemoteSubscribe(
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
      onUnhandledEnvelope: _handleRemoteHubEnvelope,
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
          _localAcpd?.sessionStore.records[sessionId],
      nodeById: nodeById,
      cachedConfigOptionsForAgent: cachedConfigOptionsForAgent,
    );
    _workspaceCatalog = PdaWorkspaceCatalogService(
      mirrors: _mirrors,
      isLocalNode: isLocalNode,
      isTransportConnected: () => _transport.isConnected,
      getLocalRuntimeDir: () => _localAcpd?.runtimeDir ?? '',
      getNodes: () => nodes,
      agentsForNode: agentsForNode,
      getLocalAgents: () =>
          _localAcpd?.localNode?.agents ?? const <HubRemoteAgent>[],
      localSessionRecordFor: (sessionId) =>
          _localAcpd?.sessionStore.records[sessionId],
      listRemoteSkillsRaw: ({required nodeId, workspacePath, agentId}) =>
          _transport.listRemoteSkillsRaw(
            nodeId: nodeId,
            workspacePath: workspacePath,
            agentId: agentId,
          ),
      notifySessionChanged: _notifySessionChanged,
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
          _workspaceCatalog.scanLocalSkills(workspacePath),
      availableCommandsForLocal: ({String? agentId}) =>
          _workspaceCatalog.localCommandsForAgent(agentId),
      uploadNodeFileStream: _transport.uploadNodeFileStream,
      onStateChanged: _notifySettingsChanged,
    );
    _remoteMediaCache = PdaRemoteMediaCache(
      fetcher: fetchRemoteFileBytes,
      entryAssetFetcher: fetchRemoteEntryAssetBytes,
      cacheDirProvider: remoteMediaCacheDirProvider,
    );
  }

  final PdaDiagnosticsLog _diagnosticsLog;
  final PdaAttachmentPicker _attachmentPicker;
  final Future<Directory> Function() _knowledgeSupportDirProvider;
  final Future<Directory> Function()? remoteMediaCacheDirProvider;
  final Duration cancelRecoveryTimeout;
  final Map<String, Timer> _cancelWatchdogs = <String, Timer>{};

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
  final RemoteFileUploader? remoteFileUploaderOverride;
  final RemoteFileTransferAborter? remoteFileAborterOverride;
  final RemoteFileBytesFetcher? remoteFileBytesFetcherOverride;
  final RemoteEntryAssetBytesFetcher? remoteEntryAssetBytesFetcherOverride;
  final PdaEntryDetailFetcher? remoteEntryDetailFetcherOverride;
  final Future<List<int>> Function(String path)? fileBytesReaderOverride;
  final VoiceWebSocketConnector? voiceSttConnectorOverride;
  LocalAcpdService? _localAcpd;
  late final HubKnowledgeSyncPort _knowledgeSyncPort;
  late final MobileKnowledgeService _knowledgeService;
  late final bool _ownsKnowledgeService;
  late final PdaMcpServer _mcpServer;
  late final LocalRuntimeInstaller _localRuntimeInstaller;
  late final bool _ownsLocalRuntimeInstaller;
  late final PdaSelfUpdater _selfUpdater;
  late final bool _ownsSelfUpdater;
  late final PdaKeepAliveCoordinator _keepAlive;
  late final bool _ownsKeepAlive;
  late final PhoneUseService _phoneUse;
  late final bool _ownsPhoneUse;

  @visibleForTesting
  int get keepAliveSyncCountForTesting => _keepAliveTracker.syncCount;
  @visibleForTesting
  PdaMcpServer get mcpServerForTesting => _mcpServer;
  @visibleForTesting
  HubKnowledgeSyncPort get knowledgeSyncPortForTesting => _knowledgeSyncPort;
  @visibleForTesting
  PdaSessionMirrorStore get mirrorsForTesting => _mirrors;
  @visibleForTesting
  PdaRemoteDetailManager get remoteDetailManagerForTesting =>
      _remoteDetailManager;
  StreamSubscription<void>? _localChangeSub;
  StreamSubscription<HubEnvelope>? _localEnvelopeSub;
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

  PdaSettings get _settings => _settingsController.settings;
  set _settings(PdaSettings value) =>
      _settingsController.replaceSettings(value);
  List<HubNodeInfo>? _nodesOverride;
  final Set<String> _knownOnlineRemoteNodeIds = <String>{};

  late final AutoResubscribeBudget _autoResubscribe = AutoResubscribeBudget(
    onPauseChanged: _handleSyncPauseChanged,
  );

  void _handleSyncPauseChanged({
    List<RemoteSessionRef> sessions = const <RemoteSessionRef>[],
    String? nodeId,
  }) {
    if (nodeId != null) _slices.notifySessionsForNode(nodeId);
    for (final ref in sessions) {
      _slices.notifySession(ref.nodeId, ref.sessionId);
    }
    notifyListeners();
  }

  /// Returns a normalized reference, or `null` for local or incomplete IDs.
  RemoteSessionRef? _remoteSessionRef(String nodeId, String sessionId) {
    final ref = (nodeId: nodeId.trim(), sessionId: sessionId.trim());
    if (ref.nodeId.isEmpty || ref.sessionId.isEmpty) return null;
    return isLocalNode(ref.nodeId) ? null : ref;
  }

  /// Returns `true` when automatic resubscribe for `(nodeId, sessionId)` is
  /// paused due to budget exhaustion or a Hub `auto_resubscribe_paused` error.
  bool isSyncPaused(String nodeId, String sessionId) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    return ref != null && _autoResubscribe.isPaused(ref);
  }

  void _refillAutoResubscribeBudget(
    String nodeId,
    String sessionId, {
    bool clearNodePause = false,
  }) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref == null) return;
    _autoResubscribe.refill(ref, clearNodePause: clearNodePause);
  }

  void _handleAutoResubscribePaused(String nodeId, String sessionId) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref != null) {
      _autoResubscribe.pauseSession(ref);
      return;
    }
    final cleanNode = nodeId.trim();
    if (cleanNode.isEmpty || isLocalNode(cleanNode)) return;
    _autoResubscribe.pauseNode(cleanNode);
  }

  bool _initialized = false;
  bool _localOnlyMode = false;
  bool _pairingInFlight = false;
  bool _healthCheckInFlight = false;
  bool _disposed = false;
  String? _actionError;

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
  PdaMcpServer get mcpServer => _mcpServer;
  MobileKnowledgeService get knowledgeService => _knowledgeService;
  PdaSleepTier get sleepTier => _settingsController.sleepTier;
  bool get initialized => _initialized;
  bool get isPaired => _settingsController.isPaired;
  bool get localOnlyMode => _localOnlyMode;
  bool get pairingInFlight => _pairingInFlight;
  bool get healthCheckInFlight => _healthCheckInFlight;
  String? get actionError => _actionError;

  /// Unified local node identity covering both the embedded engine ID
  /// (`android-local`) and the paired Relay Hub `deviceId` (when paired).
  LocalNodeIdentity get localNodeIdentity =>
      _settingsController.localNodeIdentity;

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

  /// Returns true when [nodeId] explicitly refers to this local device (either
  /// `android-local` or its paired Relay Hub `deviceId`).
  bool isLocalNode(String nodeId) => localNodeIdentity.matchesExplicit(nodeId);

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
  }) {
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
    return _transport.fetchRemoteFileBytes(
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
  }) {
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
    return _transport.fetchRemoteEntryAssetBytes(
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
    return _transport.fetchRemoteSessionEntryDetail(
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

  /// Stops active running detail pulls when leaving a remote session screen.
  void leaveSession(String nodeId, String sessionId) {
    if (isLocalNode(nodeId)) return;
    _remoteDetailManager.leaveSession(
      PdaSessionMirrorStore.mirrorKey(nodeId, sessionId),
    );
  }

  String? get connectionError => _transport.lastError;
  HubHealthInfo? get lastHealth => _transport.lastHealth;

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
    final override = _nodesOverride;
    if (override != null) return _orderLocalFirst(override);
    final local = _localAcpd?.localNode;
    final identity = localNodeIdentity;
    final remote = local != null && identity.isPaired
        ? _transport.remoteNodes(localNodeId: identity.pairedDeviceId)
        : _transport.allNodes;
    if (local == null) return remote;
    return <HubNodeInfo>[local, ...remote];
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

  void _handleLocalEngineEnvelope(HubEnvelope env) {
    _handleEnvelope(env);
    _relayHostBridge.handleLocalEngineEnvelope(env);
  }

  void _handleRemoteHubEnvelope(HubEnvelope env) {
    if (_knowledgeSyncPort.handleIncomingEnvelope(env)) {
      return;
    }
    final isChildCompleted =
        env.type == HubMessageType.orchestrationChildCompleted;
    if (_relayHostBridge.handleIncomingEnvelope(env)) {
      if (isChildCompleted) {
        _handleEnvelope(env);
      }
      return;
    }
    if (!isChildCompleted &&
        _localAcpd != null &&
        localNodeIdentity.matchesExplicit(env.nodeId)) {
      return;
    }
    _handleEnvelope(env);
  }

  String? _resolveSessionTitleForNotice(String nodeId, String sessionId) {
    final cleanNode = nodeId.trim();
    final cleanSession = sessionId.trim();
    if (cleanSession.isEmpty) return null;
    final fromMirror = _mirrors.mirrorFor(cleanNode, cleanSession)?.header?.title;
    if (fromMirror != null && fromMirror.trim().isNotEmpty) {
      return fromMirror.trim();
    }
    final fromInventory = _mirrors.findKnownSessionHeader
        ?.call(cleanNode, cleanSession)
        ?.title;
    if (fromInventory != null && fromInventory.trim().isNotEmpty) {
      return fromInventory.trim();
    }
    return null;
  }

  void _handleEnvelope(HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.ack:
        if (env.payload['detail'] == 'up_to_date') {
          final nodeId = env.nodeId ?? '';
          final sessionId = (env.payload['sessionId'] as String?) ?? '';
          if (nodeId.isNotEmpty) {
            _refillAutoResubscribeBudget(nodeId, sessionId);
            _mirrors.handleSubscribeUpToDate(nodeId, sessionId);
          }
        }
      case HubMessageType.nodeInventory:
        if (localNodeIdentity.matchesExplicit(env.nodeId)) {
          final sessions =
              _localAcpd?.localNode?.sessions ?? const <HubRemoteSession>[];
          _mirrors.syncHeadersFromInventory(kLocalPhoneNodeId, sessions);
        }
      case HubMessageType.sessionSnapshot:
        final snapHeader = env.payload['header'];
        final snapNodeId =
            (env.nodeId ??
                    (snapHeader is Map ? snapHeader['nodeId'] as String? : null) ??
                    '')
                .trim();
        final snapSessionId =
            ((snapHeader is Map ? snapHeader['id'] as String? : null) ??
                    (env.payload['sessionId'] as String?) ??
                    '')
                .trim();
        if (_mirrors.handleSessionSnapshot(env)) {
          _refillAutoResubscribeBudget(
            snapNodeId,
            snapSessionId,
            clearNodePause: true,
          );
          unawaited(refreshRoomPack());
        }
      case HubMessageType.sessionDelta:
        final deltaNodeId = (env.nodeId ?? '').trim();
        final deltaSessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
        _logSessionDeltaErrors(env);
        if (_mirrors.handleSessionDelta(env)) {
          _refillAutoResubscribeBudget(deltaNodeId, deltaSessionId);
          if (_shouldRefreshRoomPackForDelta(env)) {
            unawaited(refreshRoomPack());
          }
        }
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
      case HubMessageType.orchestrationChildCompleted:
        _mirrors.handleChildCompleted(
          env,
          localIdentity: localNodeIdentity,
          resolveChildTitle: _resolveSessionTitleForNotice,
        );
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
      if (HubDeltaOpKind.tryParse(rawOp['op'] as String?) !=
          HubDeltaOpKind.statusUpdate) {
        continue;
      }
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

  /// Returns `true` when [env] represents a turn/tool completion or session
  /// return to `idle`, triggering a zero-polling event-driven `room_pack.json`
  /// mtime check without touching hot streaming text deltas.
  static bool _shouldRefreshRoomPackForDelta(HubEnvelope env) {
    final ops = env.payload['ops'];
    if (ops is! List || ops.isEmpty) return false;
    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      final kind = HubDeltaOpKind.tryParse(rawOp['op'] as String?);
      if (kind == null) continue;
      switch (kind) {
        case HubDeltaOpKind.entryFinalize:
          return true;
        case HubDeltaOpKind.statusUpdate:
          final status =
              (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
          final activity =
              (rawOp['activityState'] as String?)?.trim().toLowerCase() ?? '';
          if (status == 'idle' ||
              status == 'done' ||
              status == 'completed' ||
              activity == 'idle' ||
              activity == 'done') {
            return true;
          }
        case HubDeltaOpKind.toolCallPatch:
          final status =
              (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
          if (status == 'completed' ||
              status == 'failed' ||
              status == 'done' ||
              status == 'succeeded') {
            return true;
          }
        case HubDeltaOpKind.entryUpdate:
        case HubDeltaOpKind.entryAppend:
          final entry = rawOp['entry'];
          if (entry is Map) {
            final type = (entry['type'] as String?)?.trim();
            if ((type == 'local_shell' || type == 'shell_command') &&
                entry['isRunning'] == false) {
              return true;
            }
            if (type == 'tool_call') {
              final status =
                  (entry['status'] as String?)?.trim().toLowerCase() ?? '';
              if (status == 'completed' ||
                  status == 'failed' ||
                  status == 'done' ||
                  status == 'succeeded') {
                return true;
              }
            }
          }
        default:
          break;
      }
    }
    return false;
  }

  void _cancelRemoteWatchdogs() {
    if (_cancelWatchdogs.isEmpty) return;
    final identity = localNodeIdentity;
    for (final key in _cancelWatchdogs.keys.toList(growable: false)) {
      final sep = key.indexOf('::');
      final nId = sep > 0 ? key.substring(0, sep) : '';
      if (!identity.matchesExplicit(nId)) {
        _cancelWatchdogs.remove(key)?.cancel();
      }
    }
  }

  void _handleMirrorChanged(PdaMirrorChangeEvent event) {
    if (_disposed) return;
    if (_cancelWatchdogs.isNotEmpty) {
      if (event.nodeId != null && event.sessionId != null) {
        if (!resolveRunStatus(event.nodeId!, event.sessionId!).isActive) {
          _cancelWatchdogs
              .remove(
                PdaSessionMirrorStore.mirrorKey(event.nodeId!, event.sessionId!),
              )
              ?.cancel();
        }
      } else {
        final prefix = event.nodeId != null ? '${event.nodeId!}::' : null;
        for (final key in _cancelWatchdogs.keys.toList(growable: false)) {
          if (prefix != null && !key.startsWith(prefix)) continue;
          final sep = key.indexOf('::');
          if (sep <= 0) continue;
          final nId = key.substring(0, sep);
          final sId = key.substring(sep + 2);
          if (!resolveRunStatus(nId, sId).isActive) {
            _cancelWatchdogs.remove(key)?.cancel();
          }
        }
      }
    }
    if (!event.isStructural &&
        event.nodeId != null &&
        event.sessionId != null) {
      _slices.notifySession(event.nodeId!, event.sessionId!);
      _notifyRootIfAlive();
      return;
    }
    _syncKeepAliveWorkload();
    _slices.notifyNodes();
    if (event.nodeId != null && event.sessionId != null) {
      _slices.notifySession(event.nodeId!, event.sessionId!);
    } else if (event.nodeId != null) {
      _slices.notifySessionsForNode(event.nodeId!);
    } else {
      _slices.notifyAllSessions();
    }
    _notifyRootIfAlive();
  }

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
    for (final timer in _cancelWatchdogs.values) {
      timer.cancel();
    }
    _cancelWatchdogs.clear();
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
    _knowledgeService.removeListener(_notifySettingsChanged);
    if (_ownsKnowledgeService) _knowledgeService.dispose();
    _knowledgeSyncPort.dispose();
    unawaited(_localChangeSub?.cancel());
    unawaited(_localEnvelopeSub?.cancel());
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
