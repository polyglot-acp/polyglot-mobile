part of 'local_acpd_service.dart';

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
  static const String sessionBackgroundTaskCancel =
      'session.background_task.cancel';
  static const String orchestrationChildCompleted =
      HubMessageType.orchestrationChildCompleted;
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

/// Signature for spawning a streaming local child process (injectable for unit tests).
typedef LocalProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
      Map<String, String>? environment,
    });

/// Resolves built-in ACP `mcpServers` descriptors for a local session
/// (invoked freshly on `session.create`, `session.hydrate`, and `prompt.send`).
typedef LocalMcpServersProvider =
    Future<List<Map<String, Object?>>> Function(String? sessionId);

