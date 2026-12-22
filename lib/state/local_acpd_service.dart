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

import 'local_linux_container.dart';
import 'local_session_inventory_projector.dart';
import 'local_session_store.dart';
import 'pda_branches.dart';
import 'pda_diagnostics_log.dart';

/// Stable node identifier for the embedded on-device `polyglot-acpd` engine.
const String kLocalPhoneNodeId = 'android-local';

/// Default display name for the embedded on-device `polyglot-acpd` engine.
const String kLocalPhoneNodeName = 'This Phone (Local)';

/// Resolves the wire `CompactionPolicy` JSON for a local `(agentId, modelId)`
/// pair (`ADR 0004`, `ADR 0009 v2`).
typedef LocalCompactionPolicyResolver =
    Map<String, Object?> Function({
      required String agentId,
      String? modelId,
    });

/// Additional Hub Protocol v1 message types handled by embedded `AcpdEngine`
/// for local provider management, project registration, and transcript appends.
abstract final class LocalHubMessageType {
  static const String providersUpsert = 'providers.upsert';
  static const String providersRemove = 'providers.remove';
  static const String providerProbe = 'provider.probe';
  static const String providerAuth = 'provider.auth';
  static const String providerAuthCancel = 'provider.auth.cancel';
  static const String providerAuthStderr = 'provider.auth.stderr';
  static const String projectsAdd = 'projects.add';
  static const String sessionEntryAppend = 'session.entry.append';
  static const String sessionHydrate = 'session.hydrate';
  static const String sessionUpdate = 'session.update';
  static const String sessionDisconnect = 'session.disconnect';
  static const String sessionDelete = 'session.delete';
  static const String promptQueueControl = 'prompt.queue.control';
}

/// Outcome of the in-process `execve()` verification inside `files/runtime/`.
enum LocalExecProbeState { untested, passed, failed, unsupported }

/// Snapshot of on-device binaries and TLS assets unpacked inside
/// `files/runtime/`.
@immutable
final class LocalRuntimeStatus {
  const LocalRuntimeStatus({
    this.runtimeDir = '',
    this.hasBusybox = false,
    this.hasNode = false,
    this.hasNpm = false,
    this.hasLinker = false,
    this.hasGit = false,
    this.hasCerts = false,
    this.hasOpenSslConf = false,
  });

  factory LocalRuntimeStatus.inspect(String runtimeDir) {
    final trimmed = runtimeDir.trim();
    if (trimmed.isEmpty) {
      return const LocalRuntimeStatus();
    }
    bool existsAny(List<String> relPaths) {
      for (final rel in relPaths) {
        if (File(p.join(trimmed, rel)).existsSync()) return true;
      }
      return false;
    }

    return LocalRuntimeStatus(
      runtimeDir: trimmed,
      hasBusybox: existsAny(const <String>['bin/busybox', 'busybox']),
      hasNode: existsAny(const <String>['bin/node', 'node']),
      hasNpm: existsAny(const <String>['bin/npm', 'npm-global/bin/npm']),
      hasLinker:
          (!kIsWeb &&
              Platform.isAndroid &&
              File('/system/bin/linker64').existsSync()) ||
          existsAny(const <String>[
            'lib/ld-linux-aarch64.so.1',
            'ld-linux-aarch64.so.1',
          ]),
      hasGit: existsAny(const <String>['bin/git', 'git']),
      hasCerts: existsAny(const <String>[
        'etc/tls/cert.pem',
        'etc/ssl/cert.pem',
      ]),
      hasOpenSslConf: existsAny(const <String>['etc/tls/openssl.cnf']),
    );
  }

  final String runtimeDir;
  final bool hasBusybox;
  final bool hasNode;
  final bool hasNpm;
  final bool hasLinker;
  final bool hasGit;
  final bool hasCerts;
  final bool hasOpenSslConf;

  bool get hasAnyTool =>
      hasBusybox || hasNode || hasNpm || hasLinker || hasGit;
}

/// Persisted user-configured local ACP provider profile stored in
/// `<supportDir>/local_providers.json` and replayed into `AcpdEngine` on boot.
@immutable
final class LocalProviderConfig {
  const LocalProviderConfig({
    required this.id,
    required this.name,
    this.providerKind = 'custom',
    required this.command,
    this.args = const <String>[],
    this.env = const <String, String>{},
    this.fallbackSearchPaths = const <String>[],
  });

  factory LocalProviderConfig.fromJson(Map<String, Object?> json) {
    final rawArgs = json['args'];
    final args = rawArgs is List
        ? rawArgs.whereType<Object>().map((e) => e.toString()).toList()
        : const <String>[];
    final rawEnv = json['env'];
    final env = <String, String>{};
    if (rawEnv is Map) {
      for (final entry in rawEnv.entries) {
        final k = entry.key.toString().trim();
        if (k.isNotEmpty && entry.value != null) {
          env[k] = entry.value.toString();
        }
      }
    }
    final rawFallbacks = json['fallbackSearchPaths'];
    final fallbacks = rawFallbacks is List
        ? rawFallbacks.whereType<Object>().map((e) => e.toString()).toList()
        : const <String>[];

    final id = (json['id'] as String?)?.trim() ?? '';
    final name = (json['name'] as String?)?.trim() ?? '';
    return LocalProviderConfig(
      id: id,
      name: name.isNotEmpty ? name : id,
      providerKind:
          ((json['providerKind'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['providerKind']! as String).trim()
          : 'custom',
      command: (json['command'] as String?)?.trim() ?? '',
      args: List<String>.unmodifiable(args),
      env: Map<String, String>.unmodifiable(env),
      fallbackSearchPaths: List<String>.unmodifiable(fallbacks),
    );
  }

  final String id;
  final String name;
  final String providerKind;
  final String command;
  final List<String> args;
  final Map<String, String> env;
  final List<String> fallbackSearchPaths;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'providerKind': providerKind,
    'command': command,
    'args': args,
    'env': env,
    'fallbackSearchPaths': fallbackSearchPaths,
  };
}

/// Snapshot of the embedded Android `acpd-ffi` engine and local sandbox status
/// (ADR 0011 Stage 1.5 Option 3A).
@immutable
final class LocalRuntimeDiagnostics {
  const LocalRuntimeDiagnostics({
    this.ffiLoaded = false,
    this.protocolVersion,
    this.libraryPath,
    this.platform = '',
    this.arch = '',
    this.appVersion = '',
    this.runtimeDir = '',
    this.workspacesDir = '',
    this.execProbeState = LocalExecProbeState.untested,
    this.execProbeDetail = 'Not tested yet',
    this.ffiError,
  });

  final bool ffiLoaded;
  final int? protocolVersion;
  final String? libraryPath;
  final String platform;
  final String arch;
  final String appVersion;
  final String runtimeDir;
  final String workspacesDir;
  final LocalExecProbeState execProbeState;
  final String execProbeDetail;
  final String? ffiError;

  LocalRuntimeDiagnostics copyWith({
    bool? ffiLoaded,
    int? protocolVersion,
    String? libraryPath,
    String? platform,
    String? arch,
    String? appVersion,
    String? runtimeDir,
    String? workspacesDir,
    LocalExecProbeState? execProbeState,
    String? execProbeDetail,
    String? ffiError,
    bool clearFfiError = false,
  }) {
    return LocalRuntimeDiagnostics(
      ffiLoaded: ffiLoaded ?? this.ffiLoaded,
      protocolVersion: protocolVersion ?? this.protocolVersion,
      libraryPath: libraryPath ?? this.libraryPath,
      platform: platform ?? this.platform,
      arch: arch ?? this.arch,
      appVersion: appVersion ?? this.appVersion,
      runtimeDir: runtimeDir ?? this.runtimeDir,
      workspacesDir: workspacesDir ?? this.workspacesDir,
      execProbeState: execProbeState ?? this.execProbeState,
      execProbeDetail: execProbeDetail ?? this.execProbeDetail,
      ffiError: clearFfiError ? null : (ffiError ?? this.ffiError),
    );
  }
}

/// Signature for executing a local shell process (injectable for unit tests).
typedef LocalProcessRunner =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
      Map<String, String>? environment,
    });

/// Resolves built-in ACP `mcpServers` descriptors for a local session
/// (invoked freshly on `session.create`, `session.hydrate`, and `prompt.send`).
typedef LocalMcpServersProvider =
    Future<List<Map<String, Object?>>> Function(String? sessionId);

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
    LocalMcpServersProvider? mcpServersProvider,
    this.idleDisconnectTimeout = defaultIdleDisconnectTimeout,
    this.onChanged,
    this.onEnvelope,
    @visibleForTesting this.testEnvelopeSender,
    @visibleForTesting Stream<Map<String, Object?>>? testEngineEvents,
    @visibleForTesting HubNodeInfo? initialLocalNode,
    @visibleForTesting LocalRuntimeDiagnostics? initialDiagnostics,
    @visibleForTesting LocalProcessRunner? processRunner,
  }) : _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory,
       _nativeLibDirProvider =
           nativeLibDirProvider ?? _defaultNativeLibDirProvider,
       _processRunner = processRunner ?? _defaultProcessRunner,
       _linuxContainer =
           linuxContainer ??
           LocalLinuxContainer(
             processRunner: processRunner ?? _defaultProcessRunner,
           ),
       _sessionStore = sessionStore ?? LocalSessionStore(),
       _localNode = initialLocalNode,
       _diagnostics = initialDiagnostics ?? const LocalRuntimeDiagnostics() {
    _mcpServersProvider = mcpServersProvider;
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
  final Set<String> _warmSessionIds = <String>{};
  final Set<String> _busySessionIds = <String>{};
  final Set<String> _queuedSessionIds = <String>{};
  final Map<String, Map<String, String>> _pendingApprovalsBySession =
      <String, Map<String, String>>{};
  final LocalLinuxContainer _linuxContainer;
  final LocalSessionStore _sessionStore;
  LocalMcpServersProvider? _mcpServersProvider;
  final void Function()? onChanged;
  final void Function(HubEnvelope envelope)? onEnvelope;

  /// Registers or replaces the async provider returning built-in ACP
  /// `mcpServers` entries for local sessions.
  void setMcpServersProvider(LocalMcpServersProvider? provider) {
    _mcpServersProvider = provider;
  }

  /// Resolves the active loopback MCP server specs for [sessionId] (used both
  /// by local UI prompts and by `PdaRelayHostBridge` when forwarding remote
  /// peer prompts into this phone's embedded engine).
  Future<List<Map<String, Object?>>> resolveMcpServers(String? sessionId) =>
      _resolveMcpServers(sessionId);

  Future<List<Map<String, Object?>>> _resolveMcpServers(
    String? sessionId,
  ) async {
    final provider = _mcpServersProvider;
    if (provider == null) return const <Map<String, Object?>>[];
    try {
      return await provider(sessionId);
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

  final Map<String, Completer<Map<String, Object?>>> _pendingRpcs =
      <String, Completer<Map<String, Object?>>>{};
  final Map<String, Process> _activeAuthProcesses = <String, Process>{};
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

  /// Pushes updated per-model `CompactionPolicy` payloads to live local
  /// sessions. When [agentId] (and optionally [modelId]) are specified, only
  /// sessions currently using that provider/model are updated.
  void syncCompactionPolicies({String? agentId, String? modelId}) {
    if (!isAvailable || _disposed) return;
    final filterAgent = agentId?.trim();
    final filterModel = modelId?.trim();
    final sessions = _localNode?.sessions ?? const <HubRemoteSession>[];
    for (final s in sessions) {
      final sid = s.id.trim();
      if (sid.isEmpty) continue;
      final sessionAgentId = s.agentId.trim().isNotEmpty
          ? s.agentId.trim()
          : (_sessionStore.records[sid]?.agentId.trim() ?? '');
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
    final rec = _sessionStore.records[sessionId];
    if (rec != null) {
      final fromRec = _extractModelIdFromRawConfigOptions(rec.configOptions);
      if (fromRec != null && fromRec.isNotEmpty) {
        _sessionActiveModelIds[sessionId] = fromRec;
        return fromRec;
      }
    }
    return null;
  }

  String _agentIdForSession(String sessionId) {
    final recAgent = _sessionStore.records[sessionId]?.agentId.trim() ?? '';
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

    final rec = _sessionStore.records[sessionId];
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

  /// Toggles `PROOT_NO_SECCOMP=1` for both interactive Terminal invocations and
  /// AGY's container `bash` shim (useful if an OEM kernel restricts seccomp).
  void setProotDisableSeccomp(bool disabled) {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) return;
    final flagFile = File(p.join(rtDir, '.proot_no_seccomp'));
    try {
      if (disabled) {
        flagFile
          ..createSync(recursive: true)
          ..writeAsStringSync('1\n', flush: true);
      } else if (flagFile.existsSync()) {
        flagFile.deleteSync();
      }
    } catch (_) {
      // Best-effort toggle.
    }
    _notify();
  }

  /// Re-inspects bundled `libproot.so`, `libproot_loader.so`, Ubuntu rootfs,
  /// and installed developer tools (`git`, `gh`, `python3`, `node`).
  LocalLinuxContainerStatus refreshLinuxContainerStatus() {
    _linuxContainerStatus = LocalLinuxContainerStatus.inspect(
      rootfsDir: _rootfsDir,
      nativeLibDir: _nativeLibDir,
      runtimeDir: _diagnostics.runtimeDir,
    );
    _notify();
    return _linuxContainerStatus;
  }

  /// Builds a [ProotLaunchSpec] targeting the embedded Ubuntu 24.04 container.
  ProotLaunchSpec buildLinuxContainerLaunchSpec({
    required List<String> command,
    String workingDirectory = '/workspace',
    bool? disableSeccomp,
  }) => LocalLinuxContainer.buildLaunchSpec(
    status: _linuxContainerStatus,
    runtimeDir: _diagnostics.runtimeDir,
    workspacesDir: _diagnostics.workspacesDir,
    command: command,
    workingDirectory: workingDirectory,
    disableSeccomp: disableSeccomp ?? prootDisableSeccomp,
  );

  /// Downloads, verifies (SHA-256), extracts, and provisions the embedded
  /// Ubuntu 24.04 LTS ARM64 container, then upgrades `files/runtime/bin/bash`
  /// so AGY and local shell commands automatically execute inside Ubuntu.
  Future<LocalLinuxContainerStatus> installLinuxContainer({
    String url = kDefaultUbuntuRootfsUrl,
    String? expectedSha256 = kDefaultUbuntuRootfsSha256,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    void Function(String line)? onLog,
  }) async {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (_rootfsDir.isEmpty || rtDir.isEmpty) {
      throw StateError('Local sandbox directories are not initialized yet.');
    }
    if (!kIsWeb && Platform.isAndroid && testEnvelopeSender == null) {
      try {
        await _platformChannel.invokeMethod<bool>('startKeepAlive', <String, Object>{
          'reason': 'Installing embedded Ubuntu 24.04 Linux container',
        });
      } catch (_) {}
    }
    try {
      final status = await _linuxContainer.installRootfs(
        rootfsDir: _rootfsDir,
        runtimeDir: rtDir,
        workspacesDir: _diagnostics.workspacesDir,
        nativeLibDir: _nativeLibDir,
        url: url,
        expectedSha256: expectedSha256,
        onProgress: onProgress,
        onLog: onLog,
      );
      _linuxContainerStatus = status;
      await _ensureSandboxShims(rtDir);
      _notify();
      return status;
    } finally {
      if (!kIsWeb && Platform.isAndroid && testEnvelopeSender == null) {
        try {
          await _platformChannel.invokeMethod<bool>('stopKeepAlive');
        } catch (_) {}
      }
    }
  }

  /// Runs a fast PRoot + Ubuntu self-test (`uname -m` + `/etc/os-release`).
  Future<ProcessResult> selfTestLinuxContainer() => _linuxContainer.selfTest(
    status: _linuxContainerStatus,
    runtimeDir: _diagnostics.runtimeDir,
    workspacesDir: _diagnostics.workspacesDir,
    disableSeccomp: prootDisableSeccomp,
  );
  bool get isAvailable =>
      !_disposed &&
      ((_runtime != null && !_runtime!.isDisposed) ||
          testEnvelopeSender != null);

  /// Broadcast stream of every Hub Protocol v1 envelope emitted by the local
  /// `AcpdEngine`.
  Stream<HubEnvelope> get envelopeStream => _envelopeController.stream;

  /// Broadcast stream fired whenever local diagnostics, node inventory, or
  /// saved providers change.
  Stream<void> get changeStream => _changeController.stream;

  /// Broadcast stream of live stderr lines emitted during `provider.auth`
  /// (useful for surfacing OAuth URLs and device codes in the UI).
  Stream<({String providerId, String line})> get authStderrLines =>
      _authStderrController.stream;

  /// Broadcast stream of `http://` / `https://` URLs requested by local ACP
  /// providers via the sandbox `bin/xdg-open` / `$BROWSER` shim (used to open
  /// the Android system browser during on-device OAuth sign-in).
  Stream<String> get openUrlRequests => _openUrlController.stream;

  /// Re-inspects on-device runtime binaries and TLS assets under [runtimeDir].
  LocalRuntimeStatus refreshRuntimeStatus() {
    _runtimeStatus = LocalRuntimeStatus.inspect(_diagnostics.runtimeDir);
    _notify();
    return _runtimeStatus;
  }

  /// Extracts a relocatable `polyglot-runtime-arm64.tar.gz` archive into
  /// [runtimeDir] using Android's built-in `/system/bin/tar` (preserving
  /// symlinks and executable permissions without Dart heap spikes).
  Future<LocalRuntimeStatus> installRuntimeArchive(String archivePath) async {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) {
      throw StateError('Runtime directory is not initialized.');
    }
    final archive = File(archivePath);
    if (!archive.existsSync()) {
      throw FileSystemException('Runtime archive not found', archivePath);
    }
    final targetDir = Directory(rtDir);
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }
    final tarExe = (!kIsWeb && Platform.isAndroid) ? '/system/bin/tar' : 'tar';
    final res = await _processRunner(
      tarExe,
      <String>['-xzf', archivePath, '-C', rtDir],
      workingDirectory: rtDir,
    );
    if (res.exitCode != 0) {
      throw ProcessException(
        tarExe,
        <String>['-xzf', archivePath, '-C', rtDir],
        'tar extraction failed: ${res.stderr}'.trim(),
        res.exitCode,
      );
    }
    Directory(p.join(rtDir, 'home')).createSync(recursive: true);
    Directory(p.join(rtDir, 'tmp', 'npm-cache')).createSync(recursive: true);
    Directory(p.join(rtDir, 'npm-global', 'bin')).createSync(recursive: true);
    await _ensureSandboxShims(rtDir);
    final status = refreshRuntimeStatus();
    debugPrint(
      '[LocalAcpdService] Installed runtime archive from $archivePath '
      '(node=${status.hasNode}, busybox=${status.hasBusybox}, certs=${status.hasCerts})',
    );
    return status;
  }

  /// Checks app-private external and internal staging locations for
  /// `polyglot-runtime-arm64.tar.gz` and unpacks it into [runtimeDir] when
  /// present. Returns `true` if a staged archive was installed.
  Future<bool> installStagedRuntimeIfPresent() async {
    const archiveName = 'polyglot-runtime-arm64.tar.gz';
    final candidates = <String>[];
    try {
      final extDir = await getExternalStorageDirectory();
      if (extDir != null) {
        candidates.add(p.join(extDir.path, archiveName));
      }
    } catch (_) {}
    if (_supportDirPath.isNotEmpty) {
      candidates.add(p.join(_supportDirPath, archiveName));
    }
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        try {
          await installRuntimeArchive(candidate);
          return true;
        } catch (err) {
          debugPrint(
            '[LocalAcpdService] Failed unpacking staged runtime $candidate: $err',
          );
        }
      }
    }
    return false;
  }

  /// Builds the canonical Android sandbox environment overlay for child
  /// processes (Node.js ACP providers, npm, BusyBox, OpenSSL TLS) under
  /// `files/runtime/`, merging any user-supplied [userEnv] on top.
  Map<String, String> envOverlay({
    Map<String, String> userEnv = const <String, String>{},
  }) {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) {
      return Map<String, String>.of(userEnv);
    }
    final certPath = _resolveCaBundlePath(rtDir);
    final runtimeBinPrefix = '$rtDir/bin:$rtDir/npm-global/bin';
    final base = <String, String>{
      'PATH': '$runtimeBinPrefix:/system/bin:/system/xbin',
      'LD_LIBRARY_PATH': '$rtDir/lib',
      'OPENSSL_CONF': '$rtDir/etc/tls/openssl.cnf',
      'OPENSSL_MODULES': '$rtDir/lib/ossl-modules',
      'SSL_CERT_FILE': certPath,
      'NODE_EXTRA_CA_CERTS': certPath,
      'TERMUX_VERSION': '0.118.0-polyglot',
      'SHELL': '$rtDir/bin/bash',
      'BROWSER': '$rtDir/bin/xdg-open',
      'POLYGLOT_OPEN_URL_FILE': '$rtDir/.ipc/open_url.txt',
      'NPM_CONFIG_PREFIX': '$rtDir/npm-global',
      'NPM_CONFIG_CACHE': '$rtDir/tmp/npm-cache',
      'HOME': '$rtDir/home',
      'TMPDIR': '$rtDir/tmp',
    };

    final merged = <String, String>{...base};
    for (final entry in userEnv.entries) {
      final k = entry.key.trim();
      if (k.isEmpty) continue;
      if (k == 'PATH') {
        final userPath = entry.value.trim();
        if (userPath.isEmpty) continue;
        if (userPath.contains('$rtDir/bin')) {
          merged['PATH'] = userPath;
        } else {
          merged['PATH'] = '$runtimeBinPrefix:$userPath';
        }
      } else {
        merged[k] = entry.value;
      }
    }
    return merged;
  }

  static String _resolveCaBundlePath(String rtDir) {
    final tlsCert = '$rtDir/etc/tls/cert.pem';
    if (File(tlsCert).existsSync()) return tlsCert;
    final sslCert = '$rtDir/etc/ssl/cert.pem';
    if (File(sslCert).existsSync()) return sslCert;
    return tlsCert;
  }

  /// Initializes local sandbox folders, attempts to open `libacpd_ffi.so`,
  /// replays persisted local providers, and runs the Android `filesDir`
  /// `execve()` verification probe.
  Future<void> init() async {
    if (_initialized || _disposed) return;
    _initialized = true;

    final isTestInjected = testEnvelopeSender != null;
    if (!isTestInjected && (kIsWeb || !Platform.isAndroid)) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.unsupported,
        execProbeDetail: 'On-device Android runtime is Android-only',
      );
      _notify();
      return;
    }

    String rootDir = '';
    String runtimeDir = '';
    String providersDir = '';
    String workspacesDir = '';
    try {
      final supportDir = await _supportDirProvider();
      rootDir = supportDir.path;
      _supportDirPath = rootDir;
      runtimeDir = p.join(rootDir, 'runtime');
      providersDir = p.join(rootDir, 'providers');
      workspacesDir = p.join(rootDir, 'workspaces');
      await Directory(runtimeDir).create(recursive: true);
      await Directory(p.join(runtimeDir, 'home')).create(recursive: true);
      await Directory(
        p.join(runtimeDir, 'tmp', 'npm-cache'),
      ).create(recursive: true);
      await Directory(p.join(runtimeDir, 'npm-global')).create(recursive: true);
      await Directory(providersDir).create(recursive: true);
      await Directory(workspacesDir).create(recursive: true);
    } catch (err) {
      _diagnostics = _diagnostics.copyWith(
        ffiError: 'Sandbox directory init failed: $err',
        execProbeState: LocalExecProbeState.failed,
        execProbeDetail: 'Sandbox init failed: $err',
      );
      _notify();
      return;
    }

    _diagnostics = _diagnostics.copyWith(
      runtimeDir: runtimeDir,
      workspacesDir: workspacesDir,
    );
    _rootfsDir = p.join(_supportDirPath, 'rootfs');
    _sessionStore.configureDirectory(p.join(_supportDirPath, 'local_sessions'));
    _nativeLibDir = await _nativeLibDirProvider();
    _linuxContainerStatus = LocalLinuxContainerStatus.inspect(
      rootfsDir: _rootfsDir,
      nativeLibDir: _nativeLibDir,
      runtimeDir: runtimeDir,
    );
    await _ensureSandboxShims(runtimeDir);
    if (!isTestInjected && !kIsWeb) {
      _startOpenUrlWatcher(runtimeDir);
    }
    _runtimeStatus = LocalRuntimeStatus.inspect(runtimeDir);
    if (!isTestInjected && !kIsWeb && Platform.isAndroid && !_runtimeStatus.hasNode) {
      await installStagedRuntimeIfPresent();
    }
    _savedProviders = await _loadSavedProviders();

    if (!isTestInjected) {
      try {
        final rt = AcpdFfiRuntime.tryCreate(
          nodeId: kLocalPhoneNodeId,
          nodeName: kLocalPhoneNodeName,
          providersDir: providersDir,
          dataDir: rootDir,
        );
        if (rt == null) {
          _diagnostics = _diagnostics.copyWith(
            ffiLoaded: false,
            ffiError: 'libacpd_ffi.so not packaged in this APK',
          );
        } else {
          _runtime = rt;
          _eventsSub = rt.engineEvents.listen(_handleRawEngineEvent);
          _hydrateFromRegisterEnvelope(rt);
          debugPrint(
            '[LocalAcpdService] Loaded libacpd_ffi.so '
            '(protocol v${rt.protocolVersion}, '
            'platform=${_diagnostics.platform}, arch=${_diagnostics.arch})',
          );
        }
      } catch (err) {
        _diagnostics = _diagnostics.copyWith(
          ffiLoaded: false,
          ffiError: err.toString(),
        );
        debugPrint('[LocalAcpdService] Failed to open libacpd_ffi.so: $err');
      }
    }

    _notify();
    if (isAvailable) {
      // Warm-start the embedded loopback MCP server before replaying sessions
      // so both Settings status and hydrated sessions get the fresh port/token.
      await _resolveMcpServers(null);
      _notify();
    }
    if (isAvailable && _savedProviders.isNotEmpty) {
      await _replaySavedProviders();
    }
    if (isAvailable) {
      await _hydrateSavedSessions();
    }
    if (!isTestInjected) {
      await runFilesDirExecProbe();
    }
  }

  Future<void> _hydrateSavedSessions() async {
    final saved = _sessionStore.loadAll();
    if (saved.isEmpty) return;
    var hydrated = 0;
    // Hydrate oldest -> newest so `_upsertLocalNodeSession` leaves the most
    // recently updated session at the top of `_localNode.sessions`.
    for (final rec in saved.reversed) {
      if (_disposed || !isAvailable) break;
      try {
        final mcpServers = await _resolveMcpServers(rec.sessionId);
        final hydratedModelId = _extractModelIdFromRawConfigOptions(
          rec.configOptions,
        );
        if (hydratedModelId != null) {
          _sessionActiveModelIds[rec.sessionId] = hydratedModelId;
        }
        final hydratePayload = rec.toHydratePayload();
        hydratePayload['compactionPolicy'] = _resolveCompactionPolicy(
          agentId: rec.agentId,
          modelId: hydratedModelId,
        );
        if (mcpServers.isNotEmpty) {
          hydratePayload['mcpServers'] = mcpServers;
        }
        final env = HubEnvelope(
          type: LocalHubMessageType.sessionHydrate,
          nodeId: kLocalPhoneNodeId,
          payload: hydratePayload,
        );
        final ack = await _sendCorrelated(env);
        final rawSession = ack['session'];
        final HubRemoteSession header;
        if (rawSession is Map) {
          header = HubRemoteSession.fromJson(
            rawSession.map((k, v) => MapEntry(k.toString(), v)),
            fallbackNodeId: kLocalPhoneNodeId,
          );
        } else {
          header = HubRemoteSession(
            id: rec.sessionId,
            nodeId: kLocalPhoneNodeId,
            title: rec.title.trim().isNotEmpty ? rec.title.trim() : 'Session',
            agentId: rec.agentId,
            status: 'idle',
            workspacePath: rec.workspacePath,
            projectId: rec.projectId,
            entryCount: rec.entries.length,
            updatedAt: rec.sortTimestamp(),
          );
        }
        _upsertLocalNodeSession(header);
        hydrated++;
      } catch (err) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Failed hydrating local session ${rec.sessionId}: $err',
        );
      }
    }
    if (hydrated > 0) {
      PdaDiagnosticsLog.instance.info(
        'local',
        'Hydrated $hydrated/${saved.length} persisted local session(s)',
      );
    }
  }

  Future<void> _replaySavedProviders() async {
    for (final cfg in _savedProviders) {
      if (_disposed || !isAvailable) break;
      try {
        await upsertProvider(
          id: cfg.id,
          name: cfg.name,
          providerKind: cfg.providerKind,
          command: cfg.command,
          args: cfg.args,
          env: cfg.env,
          fallbackSearchPaths: cfg.fallbackSearchPaths,
          persist: false,
        );
      } catch (err) {
        debugPrint(
          '[LocalAcpdService] Failed to replay provider "${cfg.id}": $err',
        );
      }
    }
  }

  Future<File?> _resolveProvidersFile() async {
    var root = _supportDirPath;
    if (root.isEmpty) {
      try {
        final dir = await _supportDirProvider();
        root = dir.path;
        _supportDirPath = root;
      } catch (_) {
        return null;
      }
    }
    final dir = Directory(root);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return File(p.join(root, _providersFileName));
  }

  Future<List<LocalProviderConfig>> _loadSavedProviders() async {
    try {
      final file = await _resolveProvidersFile();
      if (file == null || !file.existsSync()) {
        return const <LocalProviderConfig>[];
      }
      final raw = file.readAsStringSync();
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <LocalProviderConfig>[];
      final parsed = <LocalProviderConfig>[];
      for (final item in decoded) {
        if (item is Map<Object?, Object?>) {
          final cfg = LocalProviderConfig.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (cfg.id.isNotEmpty && cfg.command.isNotEmpty) {
            parsed.add(cfg);
          }
        }
      }
      return List<LocalProviderConfig>.unmodifiable(parsed);
    } catch (err) {
      debugPrint('[LocalAcpdService] Failed reading local_providers.json: $err');
      return const <LocalProviderConfig>[];
    }
  }

  Future<void> _persistSavedProviders() async {
    final file = await _resolveProvidersFile();
    if (file == null) return;
    final tmp = File('${file.path}.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(
      _savedProviders.map((e) => e.toJson()).toList(growable: false),
    );
    tmp.writeAsStringSync(encoded, flush: true);
    try {
      tmp.renameSync(file.path);
    } on FileSystemException {
      if (file.existsSync()) {
        file.deleteSync();
      }
      tmp.renameSync(file.path);
    }
  }

  void _hydrateFromRegisterEnvelope(AcpdFfiRuntime rt) {
    final regEnv = rt.getNodeRegisterEnvelope();
    final payload = regEnv['payload'];
    final map = payload is Map<Object?, Object?>
        ? payload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    final platform = (map['platform'] as String?)?.trim() ?? 'android';
    final arch = (map['arch'] as String?)?.trim() ?? 'aarch64';
    final appVersion = (map['appVersion'] as String?)?.trim() ?? '';

    final nodeJson = <String, Object?>{
      ...map,
      'nodeId': kLocalPhoneNodeId,
      'name': kLocalPhoneNodeName,
      'kind': 'local',
      'platform': platform,
      'arch': arch,
      'online': true,
      'status': 'online',
    };
    _localNode = HubNodeInfo.fromJson(nodeJson);
    _diagnostics = _diagnostics.copyWith(
      ffiLoaded: true,
      protocolVersion: rt.protocolVersion,
      libraryPath: rt.libraryPath ?? 'libacpd_ffi.so',
      platform: platform,
      arch: arch,
      appVersion: appVersion,
      clearFfiError: true,
    );
  }

  @visibleForTesting
  void handleRawEngineEventForTesting(Map<String, Object?> raw) =>
      _handleRawEngineEvent(raw);

  static const Set<String> _correlatedResultTypes = <String>{
    HubMessageType.ack,
    HubMessageType.sessionBranchBroadcastResult,
    HubMessageType.sessionBranchLandResult,
    HubMessageType.sessionBranchLandBatchResult,
    HubMessageType.sessionBranchPeekResult,
    HubMessageType.sessionBranchDisposed,
    HubMessageType.sessionMainlineResetResult,
  };

  void _handleRawEngineEvent(Map<String, Object?> raw) {
    if (_disposed) return;
    try {
      final parsed = HubEnvelope.fromJson(raw);
      final env = (parsed.nodeId != null && parsed.nodeId!.isNotEmpty)
          ? parsed
          : HubEnvelope(
              version: parsed.version,
              id: parsed.id,
              type: parsed.type,
              timestamp: parsed.timestamp,
              nodeId: kLocalPhoneNodeId,
              correlationId: parsed.correlationId,
              payload: parsed.payload,
            );

      final corrId = env.correlationId;
      if (corrId != null && corrId.isNotEmpty) {
        final pending = _pendingRpcs[corrId];
        if (pending != null) {
          if (_correlatedResultTypes.contains(env.type)) {
            _pendingRpcs.remove(corrId);
            if (!pending.isCompleted) {
              pending.complete(env.payload);
            }
          } else if (env.type == HubMessageType.error) {
            _pendingRpcs.remove(corrId);
            final code = (env.payload['code'] as String?)?.trim();
            final msg =
                (env.payload['message'] as String?)?.trim() ??
                'Local engine RPC failed';
            PdaDiagnosticsLog.instance.error(
              'local',
              'RPC error${code != null && code.isNotEmpty ? ' [$code]' : ''}: $msg',
            );
            if (!pending.isCompleted) {
              pending.completeError(
                HubRelayException(
                  msg.isNotEmpty ? msg : 'Local engine RPC failed',
                  code: code,
                ),
              );
            }
          }
        }
      }

      if (env.type == LocalHubMessageType.providerAuthStderr) {
        final providerId = (env.payload['providerId'] as String?)?.trim() ?? '';
        final line = (env.payload['line'] as String?) ?? '';
        if (!_authStderrController.isClosed) {
          _authStderrController.add((providerId: providerId, line: line));
        }
      }

      if (env.type == HubMessageType.sessionSnapshot ||
          env.type == HubMessageType.sessionDelta ||
          env.type == HubMessageType.nodeInventory) {
        _sessionStore.ingestEnvelope(env);
        _maybeSyncCompactionPolicyFromEnvelope(env);
      }

      _trackIdleLifecycleFromEnvelope(env);

      if (env.type == HubMessageType.nodeInventory) {
        final payload = env.payload;
        final updated = HubNodeInfo.fromJson(<String, Object?>{
          ...payload,
          'nodeId': kLocalPhoneNodeId,
          'name': kLocalPhoneNodeName,
          'kind': 'local',
          'platform': _diagnostics.platform.isNotEmpty
              ? _diagnostics.platform
              : 'android',
          'arch': _diagnostics.arch.isNotEmpty ? _diagnostics.arch : 'aarch64',
          'online': true,
          'status': 'online',
        });
        _localNode = updated;
        _notify();
      } else if (_localNode != null &&
          (env.type == HubMessageType.sessionSnapshot ||
              env.type == HubMessageType.sessionDelta ||
              env.type == HubMessageType.approvalRequested ||
              env.type == HubMessageType.approvalResolved)) {
        final sid = (env.payload['sessionId'] as String?)?.trim() ?? '';
        final projected = projectLocalSessionEnvelope(
          currentNode: _localNode!,
          envelope: env,
          pendingApprovalsBySession: _pendingApprovalsBySession,
          storeEntryCount: sid.isNotEmpty
              ? _sessionStore.records[sid]?.entries.length
              : null,
          localNodeId: kLocalPhoneNodeId,
        );
        if (projected != null) {
          _localNode = projected;
          _notify();
        }
      }

      if (!_envelopeController.isClosed) {
        _envelopeController.add(env);
      }
      onEnvelope?.call(env);
    } catch (err) {
      debugPrint('[LocalAcpdService] Ignored malformed engine event: $err');
    }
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

  /// Creates a new session on the embedded on-device `AcpdEngine`.
  Future<HubRemoteSession> createSession({
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? modelId,
    String? thoughtLevel,
    bool bypassPermissions = false,
  }) async {
    final effectiveWorkspace =
        (workspacePath != null && workspacePath.trim().isNotEmpty)
        ? workspacePath.trim()
        : (_diagnostics.workspacesDir.trim().isNotEmpty
              ? _diagnostics.workspacesDir.trim()
              : null);

    final sessionId = _generateLocalSessionId();
    final mcpServers = await _resolveMcpServers(sessionId);
    final seededConfigOptions = _cachedRawConfigOptionsForAgent(agentId);
    for (final opt in seededConfigOptions) {
      final id = (opt['id'] as String?)?.toLowerCase() ?? '';
      final cat = (opt['category'] as String?)?.toLowerCase() ?? '';
      if (modelId != null &&
          modelId.trim().isNotEmpty &&
          (cat == 'model' || id == 'model')) {
        opt['currentValue'] = modelId.trim();
      } else if (thoughtLevel != null &&
          thoughtLevel.trim().isNotEmpty &&
          (cat == 'thought_level' ||
              id.contains('thought') ||
              id.contains('reason') ||
              id.contains('effort'))) {
        opt['currentValue'] = thoughtLevel.trim();
      } else if (bypassPermissions &&
          (cat == 'mode' || id == 'mode' || id.contains('permission'))) {
        opt['currentValue'] = 'bypass-permissions';
      }
    }

    final resolvedModelId = (modelId != null && modelId.trim().isNotEmpty)
        ? modelId.trim()
        : _extractModelIdFromRawConfigOptions(seededConfigOptions);

    final env = HubEnvelope(
      type: HubMessageType.sessionCreate,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        if (agentId != null && agentId.trim().isNotEmpty)
          'agentId': agentId.trim(),
        if (projectId != null && projectId.trim().isNotEmpty)
          'projectId': projectId.trim(),
        'workspacePath': ?effectiveWorkspace,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
        if (modelId != null && modelId.trim().isNotEmpty)
          'modelId': modelId.trim(),
        if (thoughtLevel != null && thoughtLevel.trim().isNotEmpty)
          'thoughtLevel': thoughtLevel.trim(),
        if (bypassPermissions) 'bypassPermissions': true,
        if (seededConfigOptions.isNotEmpty)
          'configOptions': seededConfigOptions,
        'compactionPolicy': _resolveCompactionPolicy(
          agentId: agentId,
          modelId: resolvedModelId,
        ),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );

    final ack = await _sendCorrelated(env);
    final rawSession = ack['session'];
    HubRemoteSession? created;
    if (rawSession is Map) {
      created = HubRemoteSession.fromJson(
        rawSession.map((k, v) => MapEntry(k.toString(), v)),
        fallbackNodeId: kLocalPhoneNodeId,
      );
    } else {
      final ackSessionId = (ack['sessionId'] as String?)?.trim() ?? '';
      final knownSessions = _localNode?.sessions ?? const <HubRemoteSession>[];
      if (ackSessionId.isNotEmpty) {
        for (final s in knownSessions) {
          if (s.id == ackSessionId) {
            created = s;
            break;
          }
        }
        created ??= HubRemoteSession(
          id: ackSessionId,
          nodeId: kLocalPhoneNodeId,
          title: (title != null && title.trim().isNotEmpty)
              ? title.trim()
              : 'Local Session',
          agentId: agentId?.trim() ?? '',
          status: 'idle',
          workspacePath: effectiveWorkspace ?? '',
          projectId: projectId,
        );
      }
    }

    if (created == null || created.id.isEmpty) {
      throw const HubRelayException(
        'Local engine did not return created session metadata.',
        code: 'invalid_ack',
      );
    }

    if (resolvedModelId != null && resolvedModelId.isNotEmpty) {
      _sessionActiveModelIds[created.id] = resolvedModelId;
    }
    _sessionStore.recordCreatedSession(
      created,
      bypassPermissions: bypassPermissions,
      configOptions: seededConfigOptions,
    );
    _upsertLocalNodeSession(created);
    return created;
  }

  /// Updates a local session's title and/or pinned state via `session.update`
  /// and persists the metadata change atomically.
  Future<void> updateSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    final env = HubEnvelope(
      type: LocalHubMessageType.sessionUpdate,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanId,
        if (title != null) 'title': title.trim(),
        'pinned': ?pinned,
      },
    );
    await _sendCorrelated(env);
    _sessionStore.recordMetadataUpdate(cleanId, title: title, pinned: pinned);
    final cur = _localNode;
    if (cur != null && title != null && title.trim().isNotEmpty) {
      final next = cur.sessions
          .map((s) => s.id == cleanId ? s.copyWith(title: title.trim()) : s)
          .toList(growable: false);
      _localNode = cur.copyWith(
        sessions: List<HubRemoteSession>.unmodifiable(next),
      );
      _notify();
    }
  }

  /// Deletes a local session from `AcpdEngine` and removes its persisted file.
  Future<void> deleteSession(String sessionId) async {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    _clearIdleTracking(cleanId);
    final env = HubEnvelope(
      type: LocalHubMessageType.sessionDelete,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': cleanId,
      },
    );
    await _sendCorrelated(env);
    _pendingApprovalsBySession.remove(cleanId);
    _sessionStore.deleteSession(cleanId);
    final cur = _localNode;
    if (cur != null) {
      final next = cur.sessions
          .where((s) => s.id != cleanId)
          .toList(growable: false);
      _localNode = cur.copyWith(
        sessions: List<HubRemoteSession>.unmodifiable(next),
        activeSessionCount: next.length,
      );
      _notify();
    }
  }

  void _upsertLocalNodeSession(HubRemoteSession session) {
    final cur = _localNode;
    if (cur == null) return;
    final next = List<HubRemoteSession>.of(cur.sessions);
    final idx = next.indexWhere((s) => s.id == session.id);
    if (idx >= 0) {
      next[idx] = session;
    } else {
      next.insert(0, session);
    }
    _localNode = cur.copyWith(
      sessions: List<HubRemoteSession>.unmodifiable(next),
      activeSessionCount: next.length,
    );
    _notify();
  }

  /// Subscribes to live `session.snapshot` / `session.delta` frames for a local
  /// session on `AcpdEngine`.
  void subscribeSession(String sessionId, {int? fromSeq}) {
    if (!isAvailable || sessionId.trim().isEmpty) return;
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.sessionSubscribe,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': sessionId,
          if (fromSeq != null && fromSeq > 0) 'fromSeq': fromSeq,
        },
      ),
    );
  }

  /// Gracefully disconnects an idle local ACP child process (`evict: false`
  /// preserves transcript/metadata for seamless cold respawn on next prompt).
  void disconnectSession(String sessionId, {bool evict = false}) {
    final cleanId = sessionId.trim();
    if (!isAvailable || cleanId.isEmpty) return;
    _cancelIdleTimer(cleanId);
    _warmSessionIds.remove(cleanId);
    _busySessionIds.remove(cleanId);
    sendEnvelope(
      HubEnvelope(
        type: LocalHubMessageType.sessionDisconnect,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{'sessionId': cleanId, 'evict': evict},
      ),
    );
  }

  /// Dispatches a user prompt to a local session (`dispatchMode`: `'normal'`
  /// auto-queues FIFO when busy; `'steer'` injects mid-turn steering).
  Future<void> sendPrompt({
    required String sessionId,
    required String prompt,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String? senderDeviceName,
    String dispatchMode = 'normal',
    bool forceInterrupt = false,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;
    _markSessionActive(sessionId);
    final normalizedMode = dispatchMode == 'steer' ? 'steer' : 'normal';
    final mcpServers = await _resolveMcpServers(sessionId);
    final env = HubEnvelope(
      type: HubMessageType.promptSend,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'prompt': trimmed,
        'dispatchMode': normalizedMode,
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (forceInterrupt) 'forceInterrupt': true,
        if (senderDeviceName != null && senderDeviceName.trim().isNotEmpty)
          'senderDeviceName': senderDeviceName.trim(),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    await _sendCorrelated(env);
  }

  /// Controls a local session's FIFO prompt queue (`remove`, `clear`, `pause`,
  /// `resume`, or `update`).
  Future<void> controlPromptQueue({
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
  }) async {
    final env = HubEnvelope(
      type: LocalHubMessageType.promptQueueControl,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'action': action,
        if (itemId != null && itemId.isNotEmpty) 'itemId': itemId,
        'text': ?text,
      },
    );
    await _sendCorrelated(env);
  }

  /// Cancels an active turn on a local session.
  void cancelTurn(String sessionId) {
    if (!isAvailable || sessionId.trim().isEmpty) return;
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.promptCancel,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': sessionId,
        },
      ),
    );
  }

  /// Resolves a pending local tool/permission approval on `AcpdEngine`.
  Future<void> decideApproval({
    required String approvalId,
    required String sessionId,
    required HubApprovalOutcome outcome,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.approvalDecide,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'approvalId': approvalId,
        'sessionId': sessionId,
        'outcome': outcome.toJson(),
      },
    );
    await _sendCorrelated(env);
  }

  /// Updates an ACP configuration option (`model`, `thought_level`, `mode`,
  /// etc.) on a local session.
  Future<void> setSessionConfig({
    required String sessionId,
    required String configId,
    required String value,
    bool syncCompactionPolicy = true,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionConfigSet,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        'configId': configId,
        'value': value,
      },
    );
    await _sendCorrelated(env);
    _sessionStore.recordConfigOverride(
      sessionId,
      configId: configId,
      value: value,
    );
    if (configId.trim().toLowerCase() == 'model') {
      final cleanModel = value.trim();
      if (cleanModel.isNotEmpty) {
        _sessionActiveModelIds[sessionId] = cleanModel;
      } else {
        _sessionActiveModelIds.remove(sessionId);
      }
      if (syncCompactionPolicy && isAvailable && !_disposed) {
        final agentId = _agentIdForSession(sessionId);
        if (agentId.isNotEmpty) {
          await _syncSessionCompactionPolicy(
            sessionId,
            agentId: agentId,
            modelId: cleanModel.isNotEmpty ? cleanModel : null,
          );
        }
      }
    }
  }

  /// Triggers provider compaction (`session.compact`) on a local session.
  Future<void> compactSession({
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) async {
    final trimmed = instructions?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCompact,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        if (trimmed != null && trimmed.isNotEmpty) 'instructions': trimmed,
        'trigger': trigger,
      },
    );
    await _sendCorrelated(env);
  }

  /// Switches the active ACP provider of a local session in-thread via
  /// `session.switch_provider`, optionally applying an initial [targetModelId].
  Future<HubRemoteSession?> switchSessionProvider({
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelId,
    String? targetModelLabel,
    String? summaryNote,
  }) async {
    final cleanSessionId = sessionId.trim();
    final cleanTargetId = targetAgentId.trim();
    if (cleanSessionId.isEmpty || cleanTargetId.isEmpty) return null;
    final mcpServers = await _resolveMcpServers(cleanSessionId);
    final resolvedTargetModelId =
        (targetModelId != null && targetModelId.trim().isNotEmpty)
        ? targetModelId.trim()
        : _extractModelIdFromRawConfigOptions(
            _cachedRawConfigOptionsForAgent(cleanTargetId),
          );
    final env = HubEnvelope(
      type: HubMessageType.sessionSwitchProvider,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanSessionId,
        'targetAgentId': cleanTargetId,
        if (targetAgentName != null && targetAgentName.trim().isNotEmpty)
          'targetAgentName': targetAgentName.trim(),
        if (targetModelLabel != null && targetModelLabel.trim().isNotEmpty)
          'targetModelLabel': targetModelLabel.trim(),
        if (summaryNote != null && summaryNote.trim().isNotEmpty)
          'summaryNote': summaryNote.trim(),
        'compactionPolicy': _resolveCompactionPolicy(
          agentId: cleanTargetId,
          modelId: resolvedTargetModelId,
        ),
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    final ack = await _sendCorrelated(env);
    if (resolvedTargetModelId != null && resolvedTargetModelId.isNotEmpty) {
      _sessionActiveModelIds[cleanSessionId] = resolvedTargetModelId;
    } else {
      _sessionActiveModelIds.remove(cleanSessionId);
    }
    HubRemoteSession? updated;
    final rawSession = ack['session'];
    if (rawSession is Map) {
      updated = HubRemoteSession.fromJson(
        rawSession.map((k, v) => MapEntry(k.toString(), v)),
        fallbackNodeId: kLocalPhoneNodeId,
      );
      _upsertLocalNodeSession(updated);
    }
    if (targetModelId != null && targetModelId.trim().isNotEmpty) {
      await setSessionConfig(
        sessionId: cleanSessionId,
        configId: 'model',
        value: targetModelId.trim(),
        syncCompactionPolicy: false,
      );
    }
    return updated;
  }

  /// Spawns parallel ADR 0007 side branches (`session.branch.broadcast`) on a
  /// local session and returns the created [PdaSideBranch] descriptors.
  Future<List<PdaSideBranch>> broadcastBranches({
    required String sessionId,
    required String prompt,
    required List<PdaBranchTargetSpec> targets,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String returnPolicy = 'manual',
  }) async {
    final cleanSessionId = sessionId.trim();
    final trimmedPrompt = prompt.trim();
    if (cleanSessionId.isEmpty || targets.isEmpty) {
      return const <PdaSideBranch>[];
    }
    _markSessionActive(cleanSessionId);
    final mcpServers = await _resolveMcpServers(cleanSessionId);
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': cleanSessionId,
        'prompt': trimmedPrompt,
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        'returnPolicy': returnPolicy,
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    final result = await _sendCorrelated(env);
    return PdaSideBranch.listFromJson(result['branches']);
  }

  /// Sends a multi-turn follow-up prompt directly to an active ADR 0007 side
  /// branch (`session.branch.send`) on a local session.
  Future<void> sendBranchPrompt({
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    final trimmed = prompt.trim();
    if (sessionId.trim().isEmpty || branchId.trim().isEmpty || trimmed.isEmpty) {
      return;
    }
    _markSessionActive(sessionId);
    final mcpServers = await _resolveMcpServers(sessionId);
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
        'prompt': trimmed,
        if (bypassPermissions) 'bypassPermissions': true,
        if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
      },
    );
    await _sendCorrelated(env);
  }

  /// Lands an ADR 0007 side branch back onto the session mainline
  /// (`session.branch.land`).
  Future<Map<String, Object?>> landBranch({
    required String sessionId,
    required String branchId,
    bool disposeUpstream = true,
    bool switchAdopted = false,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
        'disposeUpstream': disposeUpstream,
        if (switchAdopted) 'switchAdopted': true,
        'landedBy': 'user',
      },
    );
    return _sendCorrelated(env);
  }

  /// Prunes and disposes an ADR 0007 side branch (`session.branch.prune`).
  Future<void> pruneBranch({
    required String sessionId,
    required String branchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
        'reason': 'pruned',
      },
    );
    await _sendCorrelated(env);
  }

  /// Cancels an active turn inside an ADR 0007 side branch
  /// (`session.branch.cancel`).
  Future<void> cancelBranch({
    required String sessionId,
    required String branchId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId.trim(),
        'branchId': branchId.trim(),
      },
    );
    await _sendCorrelated(env);
  }

  /// Registers or updates a local ACP provider manifest in `AcpdEngine`,
  /// injecting the Android sandbox runtime environment overlay and optionally
  /// persisting the user profile to `<supportDir>/local_providers.json`.
  Future<void> upsertProvider({
    required String id,
    required String name,
    String providerKind = 'custom',
    required String command,
    List<String> args = const <String>[],
    Map<String, String> env = const <String, String>{},
    List<String> fallbackSearchPaths = const <String>[],
    bool persist = true,
  }) async {
    final cleanId = id.trim();
    final cleanName = name.trim().isNotEmpty ? name.trim() : cleanId;
    final cleanCommand = command.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError.value(id, 'id', 'Provider ID cannot be empty.');
    }
    if (cleanCommand.isEmpty) {
      throw ArgumentError.value(
        command,
        'command',
        'Provider command cannot be empty.',
      );
    }

    final rtDir = _diagnostics.runtimeDir.trim();
    final effectiveFallbacks = <String>{
      if (rtDir.isNotEmpty) '$rtDir/bin',
      if (rtDir.isNotEmpty) '$rtDir/npm-global/bin',
      for (final pathEntry in fallbackSearchPaths)
        if (pathEntry.trim().isNotEmpty) pathEntry.trim(),
    }.toList(growable: false);

    final effectiveEnv = envOverlay(userEnv: env);

    final wireEnv = HubEnvelope(
      type: LocalHubMessageType.providersUpsert,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'id': cleanId,
        'name': cleanName,
        'providerKind': providerKind.trim().isNotEmpty
            ? providerKind.trim()
            : 'custom',
        'command': cleanCommand,
        'args': args,
        'env': effectiveEnv,
        'fallbackSearchPaths': effectiveFallbacks,
      },
    );
    await _sendCorrelated(wireEnv);

    if (persist) {
      final config = LocalProviderConfig(
        id: cleanId,
        name: cleanName,
        providerKind: providerKind.trim().isNotEmpty
            ? providerKind.trim()
            : 'custom',
        command: cleanCommand,
        args: List<String>.unmodifiable(args),
        env: Map<String, String>.unmodifiable(env),
        fallbackSearchPaths: List<String>.unmodifiable(fallbackSearchPaths),
      );
      final next = List<LocalProviderConfig>.of(_savedProviders);
      final idx = next.indexWhere((p) => p.id == cleanId);
      if (idx >= 0) {
        next[idx] = config;
      } else {
        next.add(config);
      }
      _savedProviders = List<LocalProviderConfig>.unmodifiable(next);
      await _persistSavedProviders();
      _notify();
    }
  }

  /// Removes a local ACP provider from `AcpdEngine` and `<supportDir>/local_providers.json`.
  Future<void> removeProvider(String providerId, {bool persist = true}) async {
    final cleanId = providerId.trim();
    if (cleanId.isEmpty) return;
    final env = HubEnvelope(
      type: LocalHubMessageType.providersRemove,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{'providerId': cleanId},
    );
    await _sendCorrelated(env);
    if (persist) {
      _savedProviders = List<LocalProviderConfig>.unmodifiable(
        _savedProviders.where((p) => p.id != cleanId),
      );
      await _persistSavedProviders();
      _notify();
    }
  }

  /// Runs an ACP `initialize` + optional `session/new` probe for [providerId].
  Future<Map<String, Object?>> probeProvider(
    String providerId, {
    String? workingDirectory,
    bool includeSessionProbe = true,
    bool includeModelConfigProbe = false,
  }) async {
    final cwd = (workingDirectory != null && workingDirectory.trim().isNotEmpty)
        ? workingDirectory.trim()
        : (_diagnostics.workspacesDir.trim().isNotEmpty
              ? _diagnostics.workspacesDir.trim()
              : null);
    final env = HubEnvelope(
      type: LocalHubMessageType.providerProbe,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'providerId': providerId.trim(),
        'workingDirectory': ?cwd,
        'includeSessionProbe': includeSessionProbe,
        'includeModelConfigProbe': includeModelConfigProbe,
      },
    );
    return _sendCorrelated(env, timeout: const Duration(seconds: 60));
  }

  /// Starts an ACP `authenticate` flow for [providerId]. Live stderr lines
  /// (OAuth URLs / device codes) stream on [authStderrLines].
  ///
  /// For native Android `agy` (`oauth-personal`), uses `agy login --no-browser`
  /// directly (lightweight `https://accounts.google.com/o/oauth2/auth` OAuth
  /// URL + pasted callback code/URL) instead of `agy`'s 15.6 MB desktop
  /// `/onboarding` web SPA, which freezes mobile Chrome.
  Future<Map<String, Object?>> authenticateProvider({
    required String providerId,
    required String methodId,
    String? workingDirectory,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
  }) async {
    final cleanId = providerId.trim();
    final cleanMethod = methodId.trim();
    final cwd = (workingDirectory != null && workingDirectory.trim().isNotEmpty)
        ? workingDirectory.trim()
        : (_diagnostics.workspacesDir.trim().isNotEmpty
              ? _diagnostics.workspacesDir.trim()
              : null);

    if (testEnvelopeSender == null &&
        cleanId == 'agy' &&
        (cleanMethod == 'oauth-personal' || cleanMethod == 'oauth')) {
      final savedCfg = _savedProviders
          .where((cfg) => cfg.id == cleanId)
          .firstOrNull;
      final rawCmd = (savedCfg != null && savedCfg.command.trim().isNotEmpty)
          ? savedCfg.command.trim()
          : 'agy';
      final candidateCmd = p.isAbsolute(rawCmd)
          ? rawCmd
          : (runtimeDir.isNotEmpty ? p.join(runtimeDir, 'bin', rawCmd) : '');
      if (candidateCmd.isNotEmpty && File(candidateCmd).existsSync()) {
        return _authenticateAgyViaCliLogin(
          agyBin: candidateCmd,
          savedEnv: savedCfg?.env ?? const <String, String>{},
          cwd: cwd,
        );
      }
    }

    final env = HubEnvelope(
      type: LocalHubMessageType.providerAuth,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'providerId': cleanId,
        'methodId': cleanMethod,
        'workingDirectory': ?cwd,
        if (meta != null && meta.isNotEmpty) 'meta': meta,
        if (logoutFirst) 'logoutFirst': true,
      },
    );
    return _sendCorrelated(env, timeout: const Duration(minutes: 5));
  }

  Future<Map<String, Object?>> _authenticateAgyViaCliLogin({
    required String agyBin,
    required Map<String, String> savedEnv,
    required String? cwd,
  }) async {
    final prior = _activeAuthProcesses.remove('agy');
    prior?.kill();

    final proc = await Process.start(
      agyBin,
      const <String>['login', '--no-browser'],
      workingDirectory: cwd,
      environment: envOverlay(userEnv: savedEnv),
    );
    _activeAuthProcesses['agy'] = proc;

    final recentLines = <String>[];
    final oauthUrlPattern = RegExp(r'https://accounts\.google\.com/[^\s<>")]+');
    void recordLine(String line) {
      final trimmed = line.trimRight();
      if (trimmed.isEmpty) return;
      recentLines.add(trimmed);
      if (recentLines.length > 12) recentLines.removeAt(0);
      if (!_authStderrController.isClosed) {
        _authStderrController.add((providerId: 'agy', line: trimmed));
      }
      final match = oauthUrlPattern.firstMatch(trimmed);
      final url = match?.group(0);
      if (url != null && !_openUrlController.isClosed) {
        _openUrlController.add(url);
      }
    }

    final stdoutDone = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(recordLine)
        .asFuture<void>();
    final stderrDone = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(recordLine)
        .asFuture<void>();

    try {
      final exitCode = await proc.exitCode.timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          proc.kill();
          throw const HubRelayException(
            'Antigravity sign-in timed out after 5 minutes.',
            code: 'auth_timeout',
          );
        },
      );
      await Future.wait(<Future<void>>[
        stdoutDone.catchError((_) {}),
        stderrDone.catchError((_) {}),
      ]);
      if (exitCode != 0) {
        final detail = recentLines.isNotEmpty
            ? recentLines.last
            : 'exit code $exitCode';
        throw HubRelayException(
          'Antigravity sign-in failed: $detail',
          code: 'auth_failed',
        );
      }
      unawaited(
        probeProvider('agy').catchError((_) => const <String, Object?>{}),
      );
      return const <String, Object?>{'ok': true, 'method': 'agy_cli_login'};
    } finally {
      if (identical(_activeAuthProcesses['agy'], proc)) {
        _activeAuthProcesses.remove('agy');
      }
    }
  }

  /// Sends an authorization code or callback URL to the stdin of an in-flight
  /// CLI login process (such as `agy login --no-browser`).
  Future<bool> submitProviderAuthInput(String providerId, String input) async {
    final cleanId = providerId.trim();
    final trimmed = input.trim();
    final proc = _activeAuthProcesses[cleanId];
    if (proc == null || trimmed.isEmpty) return false;
    try {
      proc.stdin.writeln(trimmed);
      await proc.stdin.flush();
      return true;
    } catch (err) {
      debugPrint(
        '[LocalAcpdService] Failed writing auth input to "$cleanId": $err',
      );
      return false;
    }
  }

  /// Aborts an in-flight `provider.auth` flow for [providerId].
  Future<void> cancelProviderAuth(String providerId) async {
    final cleanId = providerId.trim();
    final activeProc = _activeAuthProcesses.remove(cleanId);
    if (activeProc != null) {
      activeProc.kill();
      return;
    }
    final env = HubEnvelope(
      type: LocalHubMessageType.providerAuthCancel,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{'providerId': cleanId},
    );
    await _sendCorrelated(env, timeout: const Duration(seconds: 10));
  }

  /// Registers a local workspace folder as a Project on `AcpdEngine`.
  Future<void> addProject({required String rootPath, String? name}) async {
    final env = HubEnvelope(
      type: LocalHubMessageType.projectsAdd,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'rootPath': rootPath.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
    );
    await _sendCorrelated(env);
  }

  /// Executes an inline `!` / `!!` shell command directly on-device inside
  /// [workspacePath] (falling back to [workspacesDir]) with [envOverlay] and
  /// appends a `local_shell` transcript entry via `session.entry.append`.
  Future<void> runLocalShellCommand({
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;

    final cwd = _resolveWorkingDirectory(workspacePath);
    final overlay = envOverlay();
    final shellSpec = _resolveShellExecutable(trimmed);

    final stopwatch = Stopwatch()..start();
    String stdoutText = '';
    String stderrText = '';
    int exitCode = 0;

    try {
      final result = await _processRunner(
        shellSpec.executable,
        shellSpec.arguments,
        workingDirectory: cwd,
        environment: overlay.isNotEmpty ? overlay : null,
      );
      stdoutText = result.stdout?.toString() ?? '';
      stderrText = result.stderr?.toString() ?? '';
      exitCode = result.exitCode;
    } catch (err) {
      stderrText = err.toString();
      exitCode = -1;
    } finally {
      stopwatch.stop();
    }

    final entryId =
        'local_shell_${DateTime.now().microsecondsSinceEpoch}_${++_shellEntrySeq}';
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final entryJson = <String, Object?>{
      'type': 'local_shell',
      'id': entryId,
      'timestamp': timestamp,
      'command': trimmed,
      'workingDirectory': cwd,
      'stdout': stdoutText,
      'stderr': stderrText,
      'exitCode': exitCode,
      'isRunning': false,
      'sharedWithAgent': sharedWithAgent,
      'contextDelivered': false,
      'durationMs': stopwatch.elapsedMilliseconds,
    };

    if (isAvailable) {
      try {
        await _sendCorrelated(
          HubEnvelope(
            type: LocalHubMessageType.sessionEntryAppend,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'entry': entryJson,
              'upsert': true,
            },
          ),
          timeout: const Duration(seconds: 10),
        );
        return;
      } catch (err) {
        debugPrint(
          '[LocalAcpdService] session.entry.append failed, falling back to local delta: $err',
        );
      }
    }

    // Fallback when running without an active AcpdEngine session (e.g. tests).
    final fallbackDelta = HubEnvelope(
      type: HubMessageType.sessionDelta,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        'ops': <Object?>[
          <String, Object?>{'op': 'entry_append', 'entry': entryJson},
        ],
      },
    );
    _sessionStore.ingestEnvelope(fallbackDelta);
    if (!_envelopeController.isClosed) {
      _envelopeController.add(fallbackDelta);
    }
    onEnvelope?.call(fallbackDelta);
  }

  String _resolveWorkingDirectory(String? requested) {
    final trimmed = requested?.trim() ?? '';
    if (trimmed.isNotEmpty && Directory(trimmed).existsSync()) {
      return trimmed;
    }
    final ws = _diagnostics.workspacesDir.trim();
    if (ws.isNotEmpty && Directory(ws).existsSync()) {
      return ws;
    }
    return Directory.current.path;
  }

  ({String executable, List<String> arguments}) _resolveShellExecutable(
    String command,
  ) {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (!kIsWeb && Platform.isAndroid) {
      if (rtDir.isNotEmpty) {
        if (_linuxContainerStatus.isReady) {
          final rtBash = p.join(rtDir, 'bin', 'bash');
          if (File(rtBash).existsSync()) {
            return (executable: rtBash, arguments: <String>['-lc', command]);
          }
        }
        final rtSh = p.join(rtDir, 'bin', 'sh');
        if (File(rtSh).existsSync()) {
          return (executable: rtSh, arguments: <String>['-c', command]);
        }
        final rtBusybox = p.join(rtDir, 'bin', 'busybox');
        if (File(rtBusybox).existsSync()) {
          return (
            executable: rtBusybox,
            arguments: <String>['sh', '-c', command],
          );
        }
      }
      return (executable: '/system/bin/sh', arguments: <String>['-c', command]);
    }
    if (!kIsWeb && Platform.isWindows) {
      return (executable: 'cmd', arguments: <String>['/c', command]);
    }
    return (executable: '/bin/sh', arguments: <String>['-c', command]);
  }

  /// Copies a real AArch64 ELF binary (`/system/bin/echo`) into the app's
  /// writable `files/runtime/` directory, marks it executable, and invokes it
  /// via `Process.run` from inside the app's own SELinux domain.
  ///
  /// On Android 10–16 with `targetSdk >= 29`, SELinux blocks this with
  /// `Permission denied` (`EACCES`). With `targetSdk = 28`, it succeeds.
  Future<void> runFilesDirExecProbe() async {
    if (_disposed) return;
    if (kIsWeb || !Platform.isAndroid) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.unsupported,
        execProbeDetail: 'Android-only probe',
      );
      _notify();
      return;
    }

    final runtimeDir = _diagnostics.runtimeDir;
    if (runtimeDir.isEmpty) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.failed,
        execProbeDetail: 'Runtime directory unavailable',
      );
      _notify();
      return;
    }

    const token = 'POLYGLOT_EXECVE_OK';
    // Android's `/system/bin/echo` is a multi-call `toybox` ELF that dispatches
    // by `argv[0]` basename, so keep the copied probe filename as `echo` inside
    // a private scratch subdir under `files/runtime/`.
    final probeDir = Directory(p.join(runtimeDir, '.exec_probe'));
    final probeFile = File(p.join(probeDir.path, 'echo'));
    try {
      final sourceEcho = File('/system/bin/echo');
      if (!sourceEcho.existsSync()) {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.failed,
          execProbeDetail: '/system/bin/echo not found on device',
        );
        _notify();
        return;
      }

      await probeDir.create(recursive: true);
      if (probeFile.existsSync()) {
        await probeFile.delete();
      }
      await sourceEcho.copy(probeFile.path);

      final chmodRes = await Process.run('/system/bin/chmod', <String>[
        '0700',
        probeFile.path,
      ]);
      if (chmodRes.exitCode != 0) {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.failed,
          execProbeDetail:
              'chmod failed (${chmodRes.exitCode}): ${chmodRes.stderr}'.trim(),
        );
        _notify();
        return;
      }

      final execRes = await Process.run(probeFile.path, const <String>[token]);
      final stdoutText = (execRes.stdout?.toString() ?? '').trim();
      final stderrText = (execRes.stderr?.toString() ?? '').trim();
      if (execRes.exitCode == 0 && stdoutText == token) {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.passed,
          execProbeDetail: 'ELF execve() OK inside files/runtime/',
        );
        debugPrint(
          '[LocalAcpdService] filesDir execve probe PASSED: '
          '${probeFile.path} -> "$stdoutText"',
        );
      } else {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.failed,
          execProbeDetail:
              'exit=${execRes.exitCode} out="$stdoutText" err="$stderrText"',
        );
        debugPrint(
          '[LocalAcpdService] filesDir execve probe FAILED: '
          '${_diagnostics.execProbeDetail}',
        );
      }
    } catch (err) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.failed,
        execProbeDetail: err.toString(),
      );
      debugPrint('[LocalAcpdService] filesDir execve probe ERROR: $err');
    } finally {
      try {
        if (probeDir.existsSync()) {
          await probeDir.delete(recursive: true);
        }
      } catch (_) {}
    }

    _notify();
  }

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

  Future<void> _ensureSandboxShims(String rtDir) async {
    if (rtDir.trim().isEmpty) return;
    try {
      final binDir = Directory(p.join(rtDir, 'bin'));
      final ipcDir = Directory(p.join(rtDir, '.ipc'));
      final homeDir = Directory(p.join(rtDir, 'home'));
      if (!binDir.existsSync()) binDir.createSync(recursive: true);
      if (!ipcDir.existsSync()) ipcDir.createSync(recursive: true);
      if (!homeDir.existsSync()) homeDir.createSync(recursive: true);

      final xdgFile = File(p.join(binDir.path, 'xdg-open'));
      final escapedIpc = ipcDir.path.replaceAll("'", "'\\''");
      final xdgScript =
          '#!/system/bin/sh\n'
          "IPC_DIR='$escapedIpc'\n"
          'URL=""\n'
          'for arg in "\$@"; do\n'
          '  case "\$arg" in\n'
          '    http://*|https://*) URL="\$arg"; break ;;\n'
          '  esac\n'
          'done\n'
          'if [ -z "\$URL" ]; then URL="\$1"; fi\n'
          'if [ -n "\$URL" ]; then\n'
          '  printf \'%s\\n\' "\$URL" >&2\n'
          '  TMP="\$IPC_DIR/.tmp.\$\$"\n'
          '  OUT="\$IPC_DIR/open_url_\$\$.txt"\n'
          '  printf \'%s\\n\' "\$URL" > "\$TMP" && /system/bin/mv "\$TMP" "\$OUT"\n'
          'fi\n'
          'exit 0\n';
      xdgFile.writeAsStringSync(xdgScript, flush: true);

      // Provide a `bash` fallback shim delegating to Android `/system/bin/sh`
      // (`mksh`, which supports `-c`, `-lc`, and `set -o pipefail`) when a real
      // GNU `bash` binary is not installed, so ACP shell tools never fail with
      // `exec: "bash": executable file not found in $PATH`.
      final bashFile = File(p.join(binDir.path, 'bash'));
      var writeBashShim = !bashFile.existsSync();
      if (!writeBashShim) {
        try {
          final existing = bashFile.readAsStringSync();
          if (existing.contains('# polyglot-bash-shim')) {
            writeBashShim = true;
          }
        } catch (_) {
          // Real ELF binary; keep intact.
        }
      }
      if (writeBashShim) {
        final container = _linuxContainerStatus;
        final wsDir = _diagnostics.workspacesDir.trim();
        final bashScript = container.isReady
            ? '#!/system/bin/sh\n'
                  '# polyglot-bash-shim\n'
                  'PROOT="${container.prootPath}"\n'
                  'ROOTFS="${container.rootfsDir}"\n'
                  'LOADER="${container.loaderPath}"\n'
                  'WS="$wsDir"\n'
                  'RT="$rtDir"\n'
                  'if [ -x "\$PROOT" ] && [ -e "\$ROOTFS/bin/bash" ]; then\n'
                  '  unset LD_LIBRARY_PATH OPENSSL_CONF OPENSSL_MODULES SSL_CERT_FILE NODE_EXTRA_CA_CERTS\n'
                  '  export PROOT_TMP_DIR="\$RT/tmp"\n'
                  '  if [ -n "\$LOADER" ]; then export PROOT_LOADER="\$LOADER"; fi\n'
                  '  if [ -f "\$RT/.proot_no_seccomp" ]; then export PROOT_NO_SECCOMP=1; fi\n'
                  '  /system/bin/mkdir -p "\$RT/home" 2>/dev/null || true\n'
                  '  CWD="\$(pwd 2>/dev/null || echo /workspace)"\n'
                  '  case "\$CWD" in\n'
                  '    "\$WS"|"\$WS"/*) WORK="\$CWD" ;;\n'
                  '    *) WORK="/workspace" ;;\n'
                  '  esac\n'
                  '  exec "\$PROOT" -0 --link2symlink -r "\$ROOTFS" \\\n'
                  '    -b /dev -b /proc -b /sys \\\n'
                  '    -b "\$WS:/workspace" -b "\$WS:\$WS" -b "\$RT:/opt/polyglot-runtime" \\\n'
                  '    -b "\$RT/home:/root" \\\n'
                  '    -w "\$WORK" \\\n'
                  '    /usr/bin/env -i \\\n'
                  '      HOME=/root USER=root TERM=xterm-256color LANG=C.UTF-8 \\\n'
                  '      DEBIAN_FRONTEND=noninteractive \\\n'
                  '      PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/polyglot-runtime/bin \\\n'
                  '      BROWSER=/opt/polyglot-runtime/bin/xdg-open \\\n'
                  '      POLYGLOT_OPEN_URL_FILE=/opt/polyglot-runtime/.ipc/open_url.txt \\\n'
                  '      /bin/bash "\$@"\n'
                  'fi\n'
                  'while [ \$# -gt 0 ]; do\n'
                  '  case "\$1" in\n'
                  '    --login|--noprofile|--norc|-l) shift ;;\n'
                  '    -lc) shift; exec /system/bin/sh -c "\$@" ;;\n'
                  '    *) break ;;\n'
                  '  esac\n'
                  'done\n'
                  'exec /system/bin/sh "\$@"\n'
            : '#!/system/bin/sh\n'
                  '# polyglot-bash-shim\n'
                  'while [ \$# -gt 0 ]; do\n'
                  '  case "\$1" in\n'
                  '    --login|--noprofile|--norc|-l) shift ;;\n'
                  '    -lc) shift; exec /system/bin/sh -c "\$@" ;;\n'
                  '    *) break ;;\n'
                  '  esac\n'
                  'done\n'
                  'exec /system/bin/sh "\$@"\n';
        bashFile.writeAsStringSync(bashScript, flush: true);
      }

      if (testEnvelopeSender == null && !kIsWeb && Platform.isAndroid) {
        await _processRunner('/system/bin/chmod', <String>[
          '0755',
          xdgFile.path,
          if (writeBashShim) bashFile.path,
        ]);
      }
    } catch (err) {
      debugPrint('[LocalAcpdService] Failed creating sandbox shims: $err');
    }
  }

  void _startOpenUrlWatcher(String rtDir) {
    unawaited(_ipcWatchSub?.cancel());
    _ipcWatchSub = null;
    if (_disposed || rtDir.trim().isEmpty) return;
    final ipcDir = Directory(p.join(rtDir, '.ipc'));
    try {
      if (!ipcDir.existsSync()) ipcDir.createSync(recursive: true);
      _drainOpenUrlDir(ipcDir.path);
      _ipcWatchSub = ipcDir
          .watch(events: FileSystemEvent.all)
          .listen(
            (_) => _drainOpenUrlDir(ipcDir.path),
            onError: (Object err) {
              debugPrint('[LocalAcpdService] open_url watcher error: $err');
            },
          );
    } catch (err) {
      debugPrint('[LocalAcpdService] Failed starting open_url watcher: $err');
    }
  }

  @visibleForTesting
  void drainOpenUrlDirForTesting(String ipcDirPath) =>
      _drainOpenUrlDir(ipcDirPath);

  void _drainOpenUrlDir(String ipcDirPath) {
    if (_disposed) return;
    final dir = Directory(ipcDirPath);
    if (!dir.existsSync()) return;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final entity in entries) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('open_url_') || !name.endsWith('.txt')) continue;
      String raw = '';
      try {
        raw = entity.readAsStringSync().trim();
        entity.deleteSync();
      } catch (_) {
        continue;
      }
      if (raw.isEmpty) continue;
      final firstLine = raw.split('\n').first.trim();
      final parsed = Uri.tryParse(firstLine);
      if (parsed == null ||
          (parsed.scheme != 'http' && parsed.scheme != 'https')) {
        continue;
      }
      if (!_openUrlController.isClosed) {
        _openUrlController.add(firstLine);
      }
    }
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
    _queuedSessionIds.remove(sessionId);
  }

  void _armOneShotIdleDisconnect(String sessionId) {
    if (_disposed ||
        idleDisconnectTimeout <= Duration.zero ||
        !_warmSessionIds.contains(sessionId) ||
        _busySessionIds.contains(sessionId) ||
        _queuedSessionIds.contains(sessionId)) {
      return;
    }
    _cancelIdleTimer(sessionId);
    _idleDisconnectTimers[sessionId] = Timer(idleDisconnectTimeout, () {
      _idleDisconnectTimers.remove(sessionId);
      if (_disposed ||
          !isAvailable ||
          !_warmSessionIds.contains(sessionId) ||
          _busySessionIds.contains(sessionId) ||
          _queuedSessionIds.contains(sessionId)) {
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

  void _trackIdleLifecycleFromEnvelope(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;

    if (env.type == HubMessageType.approvalRequested ||
        env.type == HubMessageType.approvalRequestAlias) {
      _markSessionActive(sessionId);
      return;
    }

    if (env.type != HubMessageType.sessionDelta) return;
    final ops = env.payload['ops'];
    if (ops is! List) return;

    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      final op = (rawOp['op'] as String?)?.trim() ?? '';
      if (op == 'queue_replace') {
        final rawQueue = rawOp['queuedPrompts'];
        final hasQueued = rawQueue is List && rawQueue.isNotEmpty;
        if (hasQueued) {
          _queuedSessionIds.add(sessionId);
          _cancelIdleTimer(sessionId);
        } else {
          _queuedSessionIds.remove(sessionId);
        }
      } else if (op == 'status_update') {
        final status = (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
        final activity =
            (rawOp['activityState'] as String?)?.trim().toLowerCase() ?? '';
        final isRunning =
            status == 'running' ||
            activity == 'thinking' ||
            activity == 'working' ||
            activity == 'talking' ||
            activity == 'connecting';
        if (isRunning) {
          _markSessionActive(sessionId);
        } else if (status == 'idle' ||
            status == 'error' ||
            status == 'cancelled' ||
            status == 'canceled') {
          _busySessionIds.remove(sessionId);
          _armOneShotIdleDisconnect(sessionId);
        }
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _sessionStore.dispose();
    _disposed = true;
    for (final timer in _idleDisconnectTimers.values) {
      timer.cancel();
    }
    _idleDisconnectTimers.clear();
    _warmSessionIds.clear();
    _busySessionIds.clear();
    _queuedSessionIds.clear();
    _sessionActiveModelIds.clear();
    for (final proc in _activeAuthProcesses.values) {
      proc.kill();
    }
    _activeAuthProcesses.clear();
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
