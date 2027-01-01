import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'hooks/mobile_capability_bootstrap_hook.dart';
import 'hooks/mobile_session_hook_pipeline.dart';
import 'local_linux_container.dart';
import 'local_session_inventory_projector.dart';
import 'local_session_store.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';
import 'pda_secret_store.dart';
import 'transcript_entry_lifecycle.dart';

part 'local_acpd_auth.dart';
part 'local_acpd_models.dart';
part 'local_acpd_providers.dart';
part 'local_acpd_runtime.dart';
part 'local_acpd_sessions.dart';

/// Manages the in-process Rust `libacpd_ffi.so` engine and private sandbox
/// directories (`runtime/`, `providers/`, `workspaces/`) on Android devices.
///
/// Zero TCP ports, zero cross-app intents, and zero loopback tokens are needed
/// for Dart <-> Rust FFI itself; built-in loopback MCP servers are injected
/// dynamically per session via [mcpServersProvider].
final class LocalAcpdService {
  LocalAcpdService({
    Future<Directory> Function()? supportDirProvider,
    Future<String> Function()? nativeLibDirProvider,
    LocalLinuxContainer? linuxContainer,
    LocalSessionStore? sessionStore,
    PdaSecretCipher? secretCipher,
    LocalMcpServersProvider? mcpServersProvider,
    MobileSessionHookPipeline? hookPipeline,
    this.idleDisconnectTimeout = defaultIdleDisconnectTimeout,
    this.onChanged,
    this.onEnvelope,
    @visibleForTesting this.testEnvelopeSender,
    @visibleForTesting Stream<Map<String, Object?>>? testEngineEvents,
    @visibleForTesting HubNodeInfo? initialLocalNode,
    @visibleForTesting LocalRuntimeDiagnostics? initialDiagnostics,
    @visibleForTesting LocalProcessRunner? processRunner,
    @visibleForTesting LocalProcessStarter? processStarter,
    @visibleForTesting this.authTimeout = const Duration(minutes: 5),
  }) : _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory,
       _nativeLibDirProvider =
           nativeLibDirProvider ?? _defaultNativeLibDirProvider,
       _processRunner = processRunner ?? _defaultProcessRunner,
       _processStarter = processStarter ?? Process.start,
       _hasCustomProcessStarter = processStarter != null,
       _linuxContainer =
           linuxContainer ??
           LocalLinuxContainer(
             processRunner: processRunner ?? _defaultProcessRunner,
           ),
       _sessionStore = sessionStore ?? LocalSessionStore(),
       _secretCipher = secretCipher ?? AndroidKeystoreSecretCipher(),
       _localNode = initialLocalNode,
       _diagnostics = initialDiagnostics ?? const LocalRuntimeDiagnostics() {
    _mcpServersProvider = mcpServersProvider;
    _hookPipeline = hookPipeline ?? _buildDefaultHookPipeline();
    if (_diagnostics.runtimeDir.isNotEmpty) {
      _runtimeStatus = LocalRuntimeStatus.inspect(_diagnostics.runtimeDir);
    }
    if (testEngineEvents != null) {
      _eventsSub = testEngineEvents.listen(_handleRawEngineEvent);
    }
  }

  static const String _providersFileName = 'local_providers.json';

  /// Event-driven one-shot idle timeout after which an idle local ACP child
  /// process is gracefully disconnected (`session.disconnect`, `evict: false`)
  /// to reclaim on-device RAM while keeping session history intact.
  static const Duration defaultIdleDisconnectTimeout = Duration(minutes: 10);

  static const MethodChannel _platformChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );

  static Future<String> _defaultNativeLibDirProvider() async {
    if (kIsWeb || !Platform.isAndroid) return '';
    try {
      final path = await _platformChannel.invokeMethod<String>(
        'getNativeLibraryDir',
      );
      return path?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<ProcessResult> _defaultProcessRunner(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => Process.run(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
  );

  final Future<Directory> Function() _supportDirProvider;
  final Future<String> Function() _nativeLibDirProvider;
  final Duration idleDisconnectTimeout;
  final Map<String, Timer> _idleDisconnectTimers = <String, Timer>{};
  final Set<String> _hydratedSessionIds = <String>{};
  final Set<String> _engineSubscribedSessionIds = <String>{};
  final Set<String> _pendingEvictionSessionIds = <String>{};
  final Map<String, String> _pendingEvictionCorrIdBySession = <String, String>{};
  final Set<String> _deletedSessionIds = <String>{};
  final Map<String, int> _sessionLifecycleGeneration = <String, int>{};
  final Map<String, int> _inFlightSessionRpcCounts = <String, int>{};
  final Map<String, Future<void>> _hydrationInFlight =
      <String, Future<void>>{};
  final Set<String> _warmSessionIds = <String>{};
  final Set<String> _busySessionIds = <String>{};
  final Set<String> _compactingSessionIds = <String>{};
  final Map<String, Set<String>> _activeCompactingEntryIdsBySession =
      <String, Set<String>>{};
  final Set<String> _queuedSessionIds = <String>{};
  final Set<String> _steerSessionIds = <String>{};
  final Set<String> _sideBranchSessionIds = <String>{};
  final Set<String> _backgroundTaskSessionIds = <String>{};
  final Map<String, Map<String, String>> _pendingApprovalsBySession =
      <String, Map<String, String>>{};
  final LocalLinuxContainer _linuxContainer;
  final LocalSessionStore _sessionStore;
  final PdaSecretCipher _secretCipher;
  late final MobileSessionHookPipeline _hookPipeline;
  LocalMcpServersProvider? _mcpServersProvider;
  List<String> Function()? _mountedMcpServerNamesProvider;
  List<String> _lastResolvedMcpServerNames = const <String>[];
  final void Function()? onChanged;
  final void Function(HubEnvelope envelope)? onEnvelope;

  /// Optional callback invoked when a cold persisted session finishes lazy
  /// hydration into `libacpd_ffi.so` (used by `PdaController` to auto-subscribe
  /// open cold mirrors so non-UI hydrations never drop live deltas).
  void Function(String sessionId)? onSessionHydrated;

  /// Active ADR 0008 lifecycle hook pipeline for local on-device sessions.
  MobileSessionHookPipeline get hookPipeline => _hookPipeline;

  /// Registers or replaces the async provider returning built-in ACP
  /// `mcpServers` entries for local sessions.
  void setMcpServersProvider(LocalMcpServersProvider? provider) {
    _mcpServersProvider = provider;
  }

  /// Registers a synchronous provider returning the currently mounted Polyglot
  /// MCP server names for capability bootstrap discovery.
  void setMountedMcpServerNamesProvider(List<String> Function()? provider) {
    _mountedMcpServerNamesProvider = provider;
  }

  /// Resolves the active loopback MCP server specs for [sessionId] (and
  /// optional side [branchId]), used both by local UI/MCP prompts and by
  /// `PdaRelayHostBridge` when forwarding remote peer prompts into this phone's
  /// embedded engine.
  Future<List<Map<String, Object?>>> resolveMcpServers(
    String? sessionId, {
    String? branchId,
    bool includePlan = true,
    bool readOnlyBranch = true,
  }) => _resolveMcpServers(
    sessionId,
    branchId: branchId,
    includePlan: includePlan,
    readOnlyBranch: readOnlyBranch,
  );

  Future<List<Map<String, Object?>>> _resolveMcpServers(
    String? sessionId, {
    String? branchId,
    bool includePlan = true,
    bool readOnlyBranch = true,
  }) async {
    final provider = _mcpServersProvider;
    if (provider == null) return const <Map<String, Object?>>[];
    try {
      final resolved = await provider(
        sessionId,
        branchId: branchId,
        includePlan: includePlan,
        readOnlyBranch: readOnlyBranch,
      );
      if ((branchId == null || branchId.trim().isEmpty) && includePlan) {
        _cacheResolvedMcpServerNames(resolved);
      }
      return resolved;
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Failed resolving built-in MCP servers: $err',
      );
      return const <Map<String, Object?>>[];
    }
  }

  static String _generateLocalSessionId() {
    final rng = Random.secure();
    final buf = StringBuffer('sess_');
    for (var i = 0; i < 8; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }
  @visibleForTesting
  final void Function(HubEnvelope envelope)? testEnvelopeSender;
  final LocalProcessRunner _processRunner;
  final LocalProcessStarter _processStarter;
  final bool _hasCustomProcessStarter;
  @visibleForTesting
  final Duration authTimeout;

  final Map<String, Completer<Map<String, Object?>>> _pendingRpcs =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, Process> _activeAuthProcesses = <String, Process>{};
  final Map<String, int> _authGeneration = <String, int>{};
  final Map<Timer, Process> _authKillTimers = <Timer, Process>{};
  final Map<String, DateTime> _recentOpenUrls = <String, DateTime>{};
  final Set<String> _activeAuthEmittedUrls = <String>{};
  final StreamController<HubEnvelope> _envelopeController =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<void> _changeController =
      StreamController<void>.broadcast();
  final StreamController<({String providerId, String line})>
  _authStderrController =
      StreamController<({String providerId, String line})>.broadcast();
  final StreamController<String> _openUrlController =
      StreamController<String>.broadcast();

  AcpdFfiRuntime? _runtime;
  StreamSubscription<Map<String, Object?>>? _eventsSub;
  StreamSubscription<FileSystemEvent>? _ipcWatchSub;
  HubNodeInfo? _localNode;
  LocalRuntimeDiagnostics _diagnostics;
  LocalRuntimeStatus _runtimeStatus = const LocalRuntimeStatus();
  LocalLinuxContainerStatus _linuxContainerStatus =
      const LocalLinuxContainerStatus();
  List<LocalProviderConfig> _savedProviders = const <LocalProviderConfig>[];
  String _supportDirPath = '';
  String _rootfsDir = '';
  String _nativeLibDir = '';
  bool _initialized = false;
  bool _disposed = false;
  int _shellEntrySeq = 0;
  static Map<String, Object?> _defaultCompactionPolicyResolver({
    required String agentId,
    String? modelId,
  }) => const <String, Object?>{
    'postTurnAutoCompact': false,
    'forwardNativeEnv': false,
  };

  LocalCompactionPolicyResolver _compactionPolicyResolver =
      _defaultCompactionPolicyResolver;
  final Map<String, String> _sessionActiveModelIds = <String, String>{};

  /// Configures the per-model `CompactionPolicy` resolver used for newly
  /// created, hydrated, provider-switched, and live local sessions.
  void setCompactionPolicyResolver(
    LocalCompactionPolicyResolver resolver, {
    bool syncExistingSessions = true,
  }) {
    _compactionPolicyResolver = resolver;
    if (syncExistingSessions) {
      syncCompactionPolicies();
    }
  }

  /// Returns `true` when [sessionId] is currently hydrated inside the embedded
  /// `acpd-core` engine (either created in this process or lazily hydrated).
  bool isSessionHydrated(String sessionId) =>
      _hydratedSessionIds.contains(sessionId.trim());

  /// Returns `true` when `session.subscribe` has been sent to `acpd-core` for
  /// the current hydrated lifecycle of [sessionId].
  bool isSessionSubscribedInEngine(String sessionId) =>
      _engineSubscribedSessionIds.contains(sessionId.trim());

  int _currentSessionLifecycleGeneration(String sessionId) =>
      _sessionLifecycleGeneration[sessionId] ?? 0;

  int _bumpSessionLifecycleGeneration(String sessionId) {
    final next = (_sessionLifecycleGeneration[sessionId] ?? 0) + 1;
    _sessionLifecycleGeneration[sessionId] = next;
    return next;
  }

  Future<T> _runTrackedSessionRpc<T>(
    String sessionId,
    Future<T> Function() action,
  ) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return action();
    _inFlightSessionRpcCounts[cleanId] =
        (_inFlightSessionRpcCounts[cleanId] ?? 0) + 1;
    try {
      return await action();
    } finally {
      final remaining = (_inFlightSessionRpcCounts[cleanId] ?? 1) - 1;
      if (remaining <= 0) {
        _inFlightSessionRpcCounts.remove(cleanId);
      } else {
        _inFlightSessionRpcCounts[cleanId] = remaining;
      }
    }
  }

  /// Pushes updated per-model `CompactionPolicy` payloads to live hydrated
  /// local sessions. Cold un-hydrated sessions receive their resolved policy
  /// lazily upon hydration. When [agentId] (and optionally [modelId]) are
  /// specified, only sessions currently using that provider/model are updated.
  void syncCompactionPolicies({String? agentId, String? modelId}) {
    if (!isAvailable || _disposed) return;
    final filterAgent = agentId?.trim();
    final filterModel = modelId?.trim();
    final sessions = _localNode?.sessions ?? const <HubRemoteSession>[];
    for (final s in sessions) {
      final sid = s.id.trim();
      if (sid.isEmpty) continue;
      if (_sessionStore.hasSession(sid) && !_hydratedSessionIds.contains(sid)) {
        continue;
      }
      final sessionAgentId = s.agentId.trim().isNotEmpty
          ? s.agentId.trim()
          : (_sessionStore.indexEntryFor(sid)?.agentId.trim() ??
                _sessionStore.getLoadedRecord(sid)?.agentId.trim() ??
                '');
      if (sessionAgentId.isEmpty) continue;
      if (filterAgent != null &&
          filterAgent.isNotEmpty &&
          sessionAgentId != filterAgent) {
        continue;
      }
      final sessionModelId = _activeModelIdForSession(sid);
      if (filterModel != null &&
          filterModel.isNotEmpty &&
          sessionModelId != filterModel) {
        continue;
      }
      unawaited(
        _syncSessionCompactionPolicy(
          sid,
          agentId: sessionAgentId,
          modelId: sessionModelId,
        ),
      );
    }
  }

  Map<String, Object?> _resolveCompactionPolicy({
    required String? agentId,
    String? modelId,
  }) {
    final cleanAgent = agentId?.trim() ?? '';
    if (cleanAgent.isEmpty) {
      return const <String, Object?>{
        'postTurnAutoCompact': false,
        'forwardNativeEnv': false,
      };
    }
    final cleanModel = modelId?.trim();
    return _compactionPolicyResolver(
      agentId: cleanAgent,
      modelId: (cleanModel != null && cleanModel.isNotEmpty)
          ? cleanModel
          : null,
    );
  }

  static String? _extractModelIdFromRawConfigOptions(
    List<Map<String, Object?>> configOptions,
  ) {
    for (final opt in configOptions) {
      final id = (opt['id'] as String?)?.trim().toLowerCase() ?? '';
      final cat = (opt['category'] as String?)?.trim().toLowerCase() ?? '';
      if (cat == 'model' || id == 'model') {
        final current = (opt['currentValue'] as String?)?.trim() ?? '';
        if (current.isNotEmpty) return current;
      }
    }
    return null;
  }

  String? _activeModelIdForSession(String sessionId) {
    final direct = _sessionActiveModelIds[sessionId]?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final rec = _sessionStore.getLoadedRecord(sessionId);
    if (rec != null) {
      final fromRec = _extractModelIdFromRawConfigOptions(rec.configOptions);
      if (fromRec != null && fromRec.isNotEmpty) {
        _sessionActiveModelIds[sessionId] = fromRec;
        return fromRec;
      }
    }
    final indexedModel = _sessionStore
        .indexEntryFor(sessionId)
        ?.currentModelId
        ?.trim();
    if (indexedModel != null && indexedModel.isNotEmpty) {
      _sessionActiveModelIds[sessionId] = indexedModel;
      return indexedModel;
    }
    return null;
  }

  String _agentIdForSession(String sessionId) {
    final idxAgent = _sessionStore.indexEntryFor(sessionId)?.agentId.trim();
    if (idxAgent != null && idxAgent.isNotEmpty) return idxAgent;
    final recAgent =
        _sessionStore.getLoadedRecord(sessionId)?.agentId.trim() ?? '';
    if (recAgent.isNotEmpty) return recAgent;
    final sessions = _localNode?.sessions ?? const <HubRemoteSession>[];
    for (final s in sessions) {
      if (s.id == sessionId && s.agentId.trim().isNotEmpty) {
        return s.agentId.trim();
      }
    }
    return '';
  }

  void _maybeSyncCompactionPolicyFromEnvelope(HubEnvelope env) {
    if (!isAvailable || _disposed) return;
    if (env.type != HubMessageType.sessionSnapshot &&
        env.type != HubMessageType.sessionDelta) {
      return;
    }
    final payload = env.payload;
    var sessionId = (payload['sessionId'] as String?)?.trim() ?? '';
    final rawHeader = payload['header'];
    if (sessionId.isEmpty && rawHeader is Map<Object?, Object?>) {
      sessionId = (rawHeader['id'] as String?)?.trim() ?? '';
    }
    if (sessionId.isEmpty) return;

    final rec = _sessionStore.getLoadedRecord(sessionId);
    if (rec == null) return;
    final discoveredModel = _extractModelIdFromRawConfigOptions(
      rec.configOptions,
    );
    if (discoveredModel == null || discoveredModel.isEmpty) return;

    final previousModel = _sessionActiveModelIds[sessionId];
    if (previousModel == discoveredModel) return;
    _sessionActiveModelIds[sessionId] = discoveredModel;

    final agentId = rec.agentId.trim();
    if (agentId.isEmpty) return;
    final policy = _resolveCompactionPolicy(
      agentId: agentId,
      modelId: discoveredModel,
    );
    // Sync when a previously known model changed or when a newly discovered
    // model has a custom compaction policy enabled.
    if ((previousModel != null && previousModel.isNotEmpty) ||
        policy['postTurnAutoCompact'] == true) {
      unawaited(
        _syncSessionCompactionPolicy(
          sessionId,
          agentId: agentId,
          modelId: discoveredModel,
        ),
      );
    }
  }

  Future<void> _syncSessionCompactionPolicy(
    String sessionId, {
    required String agentId,
    String? modelId,
  }) async {
    try {
      final env = HubEnvelope(
        type: LocalHubMessageType.sessionUpdate,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'sessionId': sessionId,
          'compactionPolicy': _resolveCompactionPolicy(
            agentId: agentId,
            modelId: modelId,
          ),
        },
      );
      await _sendCorrelated(env);
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Failed syncing compactionPolicy for $sessionId: $err',
      );
    }
  }

  LocalRuntimeDiagnostics get diagnostics => _diagnostics;
  LocalRuntimeStatus get runtimeStatus => _runtimeStatus;
  LocalLinuxContainerStatus get linuxContainerStatus => _linuxContainerStatus;
  HubNodeInfo? get localNode => _localNode;
  List<LocalProviderConfig> get savedProviders => _savedProviders;
  String get runtimeDir => _diagnostics.runtimeDir;
  String get workspacesDir => _diagnostics.workspacesDir;
  String get supportDirPath => _supportDirPath;
  String get rootfsDir => _rootfsDir;
  String get nativeLibDir => _nativeLibDir;
  LocalSessionStore get sessionStore => _sessionStore;

  /// Flushes all pending debounced local session snapshots atomically to disk.
  Future<void> flushPersistedSessions() => _sessionStore.flush();
  bool get prootDisableSeccomp {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) return false;
    return File(p.join(rtDir, '.proot_no_seccomp')).existsSync();
  }


  /// Sends a Hub Protocol v1 envelope into the local `AcpdEngine` and awaits
  /// its correlated `ack` (or rejects on `error` / timeout).
  Future<Map<String, Object?>> sendCorrelated(
    HubEnvelope envelope, {
    Duration timeout = const Duration(seconds: 25),
  }) => _sendCorrelated(envelope, timeout: timeout);

  Future<Map<String, Object?>> _sendCorrelated(
    HubEnvelope env, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (!isAvailable) {
      throw const HubRelayException(
        'On-device acpd-ffi engine is not available.',
        code: 'local_engine_unavailable',
      );
    }
    final corrKey = (env.correlationId != null && env.correlationId!.isNotEmpty)
        ? env.correlationId!
        : env.id;
    final completer = Completer<Map<String, Object?>>();
    _pendingRpcs[corrKey] = completer;

    final sw = Stopwatch()..start();
    final sent = sendEnvelope(env);
    if (!sent) {
      _pendingRpcs.remove(corrKey);
      PdaDiagnosticsLog.instance.error(
        'local',
        'Local FFI RPC dispatch failed (${env.type})',
      );
      throw const HubRelayException(
        'Failed to dispatch envelope to local acpd-ffi engine.',
        code: 'local_send_failed',
      );
    }

    try {
      final result = await completer.future.timeout(
        timeout,
        onTimeout: () {
          _pendingRpcs.remove(corrKey);
          PdaDiagnosticsLog.instance.error(
            'local',
            'Local FFI RPC timed out after ${timeout.inSeconds}s (${env.type})',
          );
          throw HubRelayException(
            'Timed out waiting for local engine reply (${env.type}).',
            code: 'timeout',
          );
        },
      );
      sw.stop();
      if (env.type == HubMessageType.sessionCreate ||
          env.type == HubMessageType.sessionSwitchProvider ||
          env.type == HubMessageType.sessionCompact ||
          env.type == HubMessageType.sessionBranchBroadcast ||
          env.type == HubMessageType.sessionBranchLand ||
          env.type == HubMessageType.sessionBranchPrune) {
        PdaDiagnosticsLog.instance.debug(
          'local',
          'Local FFI RPC ${env.type} ok (${sw.elapsedMilliseconds}ms)',
        );
      }
      return result;
    } catch (err) {
      sw.stop();
      _pendingRpcs.remove(corrKey);
      if (err is HubRelayException && err.code != 'timeout') {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Local FFI RPC ${env.type} failed (${err.code ?? 'error'}, ${sw.elapsedMilliseconds}ms): ${err.message}',
        );
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Typed Local AcpdEngine RPCs (Hub Protocol v1)
  // ---------------------------------------------------------------------------

  /// Returns cached ACP `configOptions` (models, reasoning levels, modes) for
  /// [agentId] from the live local node descriptor or the persisted
  /// `provider_config_cache.json` store so cold sessions display controls
  /// immediately before the first prompt spawns an ACP child process.
  List<HubRemoteConfigOption> cachedConfigOptionsForAgent(String agentId) {
    final cleanId = agentId.trim();
    if (cleanId.isEmpty) return const <HubRemoteConfigOption>[];
    final localAgents = _localNode?.agents ?? const <HubRemoteAgent>[];
    for (final agent in localAgents) {
      if (agent.id == cleanId && agent.configOptions.isNotEmpty) {
        return agent.configOptions;
      }
    }
    final rawCached = _sessionStore.cachedConfigOptionsForAgent(cleanId);
    if (rawCached.isEmpty) return const <HubRemoteConfigOption>[];
    return List<HubRemoteConfigOption>.unmodifiable(
      rawCached.map(HubRemoteConfigOption.fromJson),
    );
  }

  List<Map<String, Object?>> _cachedRawConfigOptionsForAgent(String? agentId) {
    final cleanId = agentId?.trim() ?? '';
    if (cleanId.isEmpty) return const <Map<String, Object?>>[];
    final cached = _sessionStore.cachedConfigOptionsForAgent(cleanId);
    if (cached.isNotEmpty) return cached;
    final localAgents = _localNode?.agents ?? const <HubRemoteAgent>[];
    for (final agent in localAgents) {
      if (agent.id == cleanId && agent.configOptions.isNotEmpty) {
        return agent.configOptions
            .map(_configOptionToWireJson)
            .toList(growable: false);
      }
    }
    return const <Map<String, Object?>>[];
  }

  static Map<String, Object?> _configOptionToWireJson(
    HubRemoteConfigOption opt,
  ) => <String, Object?>{
    'id': opt.id,
    'name': opt.name,
    if (opt.category != null && opt.category!.isNotEmpty)
      'category': opt.category,
    if (opt.description != null && opt.description!.isNotEmpty)
      'description': opt.description,
    'type': 'select',
    'currentValue': opt.currentValue,
    'options': opt.options
        .map(
          (c) => <String, Object?>{
            'value': c.value,
            'name': c.name,
            if (c.description != null && c.description!.isNotEmpty)
              'description': c.description,
          },
        )
        .toList(growable: false),
  };


  /// Sends a raw Hub Protocol v1 envelope directly into the embedded Rust
  /// `AcpdEngine` over `dart:ffi`.
  bool sendEnvelope(HubEnvelope envelope) {
    if (_disposed) return false;
    final testSender = testEnvelopeSender;
    if (testSender != null) {
      testSender(envelope);
      return true;
    }
    final rt = _runtime;
    if (rt == null || rt.isDisposed) return false;
    rt.sendEngineEnvelope(envelope.toJson());
    return true;
  }

  void _notify() {
    if (_disposed) return;
    if (!_changeController.isClosed) {
      _changeController.add(null);
    }
    onChanged?.call();
  }


  void _markSessionActive(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    _warmSessionIds.add(cleanId);
    _busySessionIds.add(cleanId);
    _cancelIdleTimer(cleanId);
  }

  void _cancelIdleTimer(String sessionId) {
    _idleDisconnectTimers.remove(sessionId)?.cancel();
  }

  void _clearIdleTracking(String sessionId) {
    _cancelIdleTimer(sessionId);
    _warmSessionIds.remove(sessionId);
    _busySessionIds.remove(sessionId);
    _compactingSessionIds.remove(sessionId);
    _activeCompactingEntryIdsBySession.remove(sessionId);
    _queuedSessionIds.remove(sessionId);
    _steerSessionIds.remove(sessionId);
    _sideBranchSessionIds.remove(sessionId);
    _backgroundTaskSessionIds.remove(sessionId);
  }

  void _armOneShotIdleDisconnect(String sessionId) {
    if (_disposed ||
        idleDisconnectTimeout <= Duration.zero ||
        !_warmSessionIds.contains(sessionId) ||
        _busySessionIds.contains(sessionId) ||
        _compactingSessionIds.contains(sessionId) ||
        _queuedSessionIds.contains(sessionId) ||
        _steerSessionIds.contains(sessionId) ||
        _sideBranchSessionIds.contains(sessionId) ||
        _backgroundTaskSessionIds.contains(sessionId)) {
      return;
    }
    _cancelIdleTimer(sessionId);
    _idleDisconnectTimers[sessionId] = Timer(idleDisconnectTimeout, () {
      _idleDisconnectTimers.remove(sessionId);
      if (_disposed ||
          !isAvailable ||
          !_warmSessionIds.contains(sessionId) ||
          _busySessionIds.contains(sessionId) ||
          _compactingSessionIds.contains(sessionId) ||
          _queuedSessionIds.contains(sessionId) ||
          _steerSessionIds.contains(sessionId) ||
          _sideBranchSessionIds.contains(sessionId) ||
          _backgroundTaskSessionIds.contains(sessionId)) {
        return;
      }
      disconnectSession(sessionId, evict: false);
      PdaDiagnosticsLog.instance.info(
        'local',
        'Idle local session $sessionId disconnected after '
            '${idleDisconnectTimeout.inMinutes > 0 ? "${idleDisconnectTimeout.inMinutes}m" : "${idleDisconnectTimeout.inSeconds}s"} '
            'to reclaim child process RAM',
      );
    });
  }

  static bool _hasRunningSideBranches(Object? rawBranches) {
    if (rawBranches is! List) return false;
    for (final raw in rawBranches) {
      if (raw is! Map) continue;
      final turnStatus =
          (raw['turnStatus'] as String?)?.trim().toLowerCase() ?? '';
      if (turnStatus == 'running') {
        return true;
      }
    }
    return false;
  }

  static bool _hasRunningBackgroundTasks(Object? rawTasks) {
    if (rawTasks is! List) return false;
    for (final raw in rawTasks) {
      if (raw is! Map) continue;
      final rawId = (raw['id'] as String?)?.trim() ?? '';
      final rawTitle = (raw['title'] as String?)?.trim() ?? '';
      if (rawId.isEmpty && rawTitle.isEmpty) continue;
      final status = (raw['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status.isEmpty || status == 'running') {
        return true;
      }
    }
    return false;
  }

  void _trackIdleLifecycleFromEnvelope(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    var sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      sessionId = (headerMap['id'] as String?)?.trim() ?? '';
    }
    if (sessionId.isEmpty) return;

    if (env.type == HubMessageType.approvalRequested ||
        env.type == HubMessageType.approvalRequestAlias) {
      _markSessionActive(sessionId);
      return;
    }

    if (env.type == HubMessageType.sessionSnapshot) {
      // Authoritative `session.snapshot` omits empty arrays via serde
      // `skip_serializing_if = "Vec::is_empty"`, so omitted keys MUST clear
      // previously tracked queued / steer / background-task state.
      final rawQueue = env.payload['queuedPrompts'];
      if (rawQueue is List && rawQueue.isNotEmpty) {
        _queuedSessionIds.add(sessionId);
        _cancelIdleTimer(sessionId);
      } else {
        _queuedSessionIds.remove(sessionId);
      }

      final headerStatus =
          (headerMap['status'] as String?)?.trim().toLowerCase() ?? '';
      final activity =
          ((headerMap['activityState'] as String?) ??
                  (env.payload['activityState'] as String?) ??
                  '')
              .trim()
              .toLowerCase();
      final isFailedTerminalSnapshot =
          headerStatus == 'error' ||
          headerStatus == 'cancelled' ||
          headerStatus == 'canceled';

      final rawSteer =
          env.payload['steerBuffer'] ?? env.payload['bufferedPrompts'];
      final steerPhase =
          (env.payload['steerPhase'] as String?)?.trim().toLowerCase() ?? '';
      final hasSteer =
          !isFailedTerminalSnapshot &&
          ((rawSteer is List && rawSteer.isNotEmpty) ||
              (steerPhase.isNotEmpty && steerPhase != 'idle'));
      if (hasSteer) {
        _steerSessionIds.add(sessionId);
        _cancelIdleTimer(sessionId);
      } else {
        _steerSessionIds.remove(sessionId);
      }

      if (_hasRunningSideBranches(env.payload['sideBranches'])) {
        _sideBranchSessionIds.add(sessionId);
        _cancelIdleTimer(sessionId);
      } else {
        _sideBranchSessionIds.remove(sessionId);
      }

      if (_hasRunningBackgroundTasks(env.payload['backgroundTasks'])) {
        _backgroundTaskSessionIds.add(sessionId);
        _cancelIdleTimer(sessionId);
      } else {
        _backgroundTaskSessionIds.remove(sessionId);
      }

      final activeCompactionEntryIds = _activeMainlineCompactionEntryIds(
        env.payload['entries'],
      );
      if (isFailedTerminalSnapshot || activeCompactionEntryIds.isEmpty) {
        _activeCompactingEntryIdsBySession.remove(sessionId);
      } else {
        _activeCompactingEntryIdsBySession[sessionId] =
            activeCompactionEntryIds;
      }
      final snapshotCompacting =
          !isFailedTerminalSnapshot &&
          (isUsageCompactionInProgress(env.payload['usage']) ||
              activeCompactionEntryIds.isNotEmpty);
      if (snapshotCompacting) {
        _warmSessionIds.add(sessionId);
        _compactingSessionIds.add(sessionId);
        _cancelIdleTimer(sessionId);
      } else {
        _compactingSessionIds.remove(sessionId);
      }

      final isRunning =
          !isFailedTerminalSnapshot &&
          (isActiveSessionStatus(headerStatus) ||
              activity == 'thinking' ||
              activity == 'working' ||
              activity == 'talking' ||
              activity == 'connecting');
      if (isRunning) {
        _markSessionActive(sessionId);
      } else {
        if (isTerminalSessionStatus(headerStatus) ||
            (headerStatus.isEmpty && activity == 'idle')) {
          _busySessionIds.remove(sessionId);
        }
        _armOneShotIdleDisconnect(sessionId);
      }
      return;
    }

    if (env.type != HubMessageType.sessionDelta) return;
    final ops = env.payload['ops'];
    if (ops is! List) return;

    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      final kind = HubDeltaOpKind.tryParse(rawOp['op'] as String?);
      if (kind == null) continue;
      switch (kind) {
        case HubDeltaOpKind.queueReplace:
          final rawQueue = rawOp['queuedPrompts'];
          if (rawQueue is List && rawQueue.isNotEmpty) {
            _queuedSessionIds.add(sessionId);
            _cancelIdleTimer(sessionId);
          } else {
            _queuedSessionIds.remove(sessionId);
            _armOneShotIdleDisconnect(sessionId);
          }
        case HubDeltaOpKind.steerStateUpdate:
          final rawSteer = rawOp['bufferedPrompts'] ?? rawOp['steerBuffer'];
          final phase = (rawOp['phase'] as String?)?.trim().toLowerCase() ?? '';
          if ((rawSteer is List && rawSteer.isNotEmpty) ||
              (phase.isNotEmpty && phase != 'idle')) {
            _steerSessionIds.add(sessionId);
            _cancelIdleTimer(sessionId);
          } else {
            _steerSessionIds.remove(sessionId);
            _armOneShotIdleDisconnect(sessionId);
          }
        case HubDeltaOpKind.sideBranchesReplace:
          if (_hasRunningSideBranches(rawOp['sideBranches'])) {
            _sideBranchSessionIds.add(sessionId);
            _cancelIdleTimer(sessionId);
          } else {
            _sideBranchSessionIds.remove(sessionId);
            _armOneShotIdleDisconnect(sessionId);
          }
        case HubDeltaOpKind.backgroundTasksReplace:
          if (_hasRunningBackgroundTasks(
            rawOp['tasks'] ?? rawOp['backgroundTasks'],
          )) {
            _backgroundTaskSessionIds.add(sessionId);
            _cancelIdleTimer(sessionId);
          } else {
            _backgroundTaskSessionIds.remove(sessionId);
            _armOneShotIdleDisconnect(sessionId);
          }
        case HubDeltaOpKind.usageUpdate:
          final rawUsage = rawOp['usage'];
          if (hasUsageCompactionFlag(rawUsage)) {
            if (isUsageCompactionInProgress(rawUsage)) {
              _warmSessionIds.add(sessionId);
              _compactingSessionIds.add(sessionId);
              _cancelIdleTimer(sessionId);
            } else {
              _activeCompactingEntryIdsBySession.remove(sessionId);
              if (_compactingSessionIds.remove(sessionId)) {
                _armOneShotIdleDisconnect(sessionId);
              }
            }
          }
        case HubDeltaOpKind.entryAppend:
        case HubDeltaOpKind.entryUpdate:
          final rawEntry = rawOp['entry'];
          if (rawEntry is Map) {
            final entryMap = rawEntry.map((k, v) => MapEntry(k.toString(), v));
            if (entryMap['type'] == 'compaction' &&
                isMainlineRawTranscriptEntry(entryMap)) {
              final opEntryId = (rawOp['entryId'] as String?)?.trim() ?? '';
              final rawEntryId = opEntryId.isNotEmpty
                  ? opEntryId
                  : ((entryMap['id'] as String?)?.trim() ?? '');
              final trackedId = rawEntryId.isNotEmpty
                  ? rawEntryId
                  : '__anon_compaction__';
              if (isRawTranscriptEntryActive(entryMap)) {
                (_activeCompactingEntryIdsBySession[sessionId] ??= <String>{})
                    .add(trackedId);
                _warmSessionIds.add(sessionId);
                _compactingSessionIds.add(sessionId);
                _cancelIdleTimer(sessionId);
              } else {
                final tracked = _activeCompactingEntryIdsBySession[sessionId];
                if (tracked != null) {
                  tracked.remove(trackedId);
                  if (tracked.isEmpty) {
                    _activeCompactingEntryIdsBySession.remove(sessionId);
                  }
                }
                if (_activeCompactingEntryIdsBySession[sessionId]?.isNotEmpty !=
                    true) {
                  _compactingSessionIds.remove(sessionId);
                  _armOneShotIdleDisconnect(sessionId);
                }
              }
            }
          }
        case HubDeltaOpKind.entryFinalize:
          final entryId = (rawOp['entryId'] as String?)?.trim() ?? '';
          final tracked = _activeCompactingEntryIdsBySession[sessionId];
          if (tracked != null &&
              entryId.isNotEmpty &&
              tracked.remove(entryId)) {
            if (tracked.isEmpty) {
              _activeCompactingEntryIdsBySession.remove(sessionId);
              _compactingSessionIds.remove(sessionId);
              _armOneShotIdleDisconnect(sessionId);
            }
          }
        case HubDeltaOpKind.statusUpdate:
          final status =
              (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
          final activity =
              (rawOp['activityState'] as String?)?.trim().toLowerCase() ?? '';
          if (isTerminalSessionStatus(status)) {
            _busySessionIds.remove(sessionId);
            _steerSessionIds.remove(sessionId);
            _activeCompactingEntryIdsBySession.remove(sessionId);
            _compactingSessionIds.remove(sessionId);
            _armOneShotIdleDisconnect(sessionId);
          } else if (isActiveSessionStatus(status) ||
              activity == 'thinking' ||
              activity == 'working' ||
              activity == 'talking' ||
              activity == 'connecting') {
            _markSessionActive(sessionId);
          }
        default:
          break;
      }
    }
  }

  static Set<String> _activeMainlineCompactionEntryIds(Object? rawEntries) {
    final ids = <String>{};
    if (rawEntries is! List) return ids;
    for (final raw in rawEntries) {
      if (raw is! Map) continue;
      final map = raw.map((k, v) => MapEntry(k.toString(), v));
      if (map['type'] == 'compaction' &&
          isMainlineRawTranscriptEntry(map) &&
          isRawTranscriptEntryActive(map)) {
        final id = (map['id'] as String?)?.trim() ?? '';
        ids.add(id.isNotEmpty ? id : '__anon_compaction__');
      }
    }
    return ids;
  }

  void dispose() {
    if (_disposed) return;
    _sessionStore.dispose();
    _disposed = true;
    for (final timer in _idleDisconnectTimers.values) {
      timer.cancel();
    }
    _idleDisconnectTimers.clear();
    _hydratedSessionIds.clear();
    _engineSubscribedSessionIds.clear();
    _pendingEvictionSessionIds.clear();
    _pendingEvictionCorrIdBySession.clear();
    _deletedSessionIds.clear();
    _sessionLifecycleGeneration.clear();
    _inFlightSessionRpcCounts.clear();
    _hydrationInFlight.clear();
    _warmSessionIds.clear();
    _busySessionIds.clear();
    _compactingSessionIds.clear();
    _activeCompactingEntryIdsBySession.clear();
    _queuedSessionIds.clear();
    _steerSessionIds.clear();
    _sideBranchSessionIds.clear();
    _backgroundTaskSessionIds.clear();
    _sessionActiveModelIds.clear();
    _disposeAuthState();
    for (final completer in _pendingRpcs.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('LocalAcpdService disposed'));
      }
    }
    _pendingRpcs.clear();
    unawaited(_eventsSub?.cancel());
    _eventsSub = null;
    unawaited(_ipcWatchSub?.cancel());
    _ipcWatchSub = null;
    _runtime?.dispose();
    _runtime = null;
    if (!_envelopeController.isClosed) {
      unawaited(_envelopeController.close());
    }
    if (!_changeController.isClosed) {
      unawaited(_changeController.close());
    }
    if (!_authStderrController.isClosed) {
      unawaited(_authStderrController.close());
    }
    if (!_openUrlController.isClosed) {
      unawaited(_openUrlController.close());
    }
  }
}
