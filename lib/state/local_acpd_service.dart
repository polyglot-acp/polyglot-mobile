import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:polyglot_core/polyglot_core.dart';

/// Stable node identifier for the embedded on-device `polyglot-acpd` engine.
const String kLocalPhoneNodeId = 'android-local';

/// Default display name for the embedded on-device `polyglot-acpd` engine.
const String kLocalPhoneNodeName = 'This Phone (Local)';

/// Outcome of the in-process `execve()` verification inside `files/runtime/`.
enum LocalExecProbeState { untested, passed, failed, unsupported }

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

/// Manages the in-process Rust `libacpd_ffi.so` engine and private sandbox
/// directories (`runtime/`, `providers/`, `workspaces/`) on Android devices.
///
/// Zero TCP ports, zero cross-app intents, and zero loopback tokens are needed:
/// Dart communicates directly with Rust `AcpdEngine` over `dart:ffi`.
final class LocalAcpdService {
  LocalAcpdService({
    Future<Directory> Function()? supportDirProvider,
    this.onChanged,
    this.onEnvelope,
  }) : _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirProvider;
  final void Function()? onChanged;
  final void Function(HubEnvelope envelope)? onEnvelope;

  AcpdFfiRuntime? _runtime;
  StreamSubscription<Map<String, Object?>>? _eventsSub;
  HubNodeInfo? _localNode;
  LocalRuntimeDiagnostics _diagnostics = const LocalRuntimeDiagnostics();
  bool _initialized = false;
  bool _disposed = false;

  LocalRuntimeDiagnostics get diagnostics => _diagnostics;
  HubNodeInfo? get localNode => _localNode;
  bool get isAvailable => !_disposed && _runtime != null && !_runtime!.isDisposed;

  /// Initializes local sandbox folders, attempts to open `libacpd_ffi.so`, and
  /// runs the Android `filesDir` `execve()` verification probe.
  Future<void> init() async {
    if (_initialized || _disposed) return;
    _initialized = true;

    if (kIsWeb || !Platform.isAndroid) {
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
      runtimeDir = p.join(rootDir, 'runtime');
      providersDir = p.join(rootDir, 'providers');
      workspacesDir = p.join(rootDir, 'workspaces');
      await Directory(runtimeDir).create(recursive: true);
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

    _notify();
    await runFilesDirExecProbe();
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

  void _handleRawEngineEvent(Map<String, Object?> raw) {
    if (_disposed) return;
    try {
      final env = HubEnvelope.fromJson(raw);
      if (env.type == HubMessageType.nodeInventory && _localNode != null) {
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
      }
      onEnvelope?.call(env);
    } catch (err) {
      debugPrint('[LocalAcpdService] Ignored malformed engine event: $err');
    }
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

      final chmodRes = await Process.run(
        '/system/bin/chmod',
        <String>['0700', probeFile.path],
      );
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
    final rt = _runtime;
    if (_disposed || rt == null || rt.isDisposed) return false;
    rt.sendEngineEnvelope(envelope.toJson());
    return true;
  }

  void _notify() {
    if (!_disposed) {
      onChanged?.call();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_eventsSub?.cancel());
    _eventsSub = null;
    _runtime?.dispose();
    _runtime = null;
  }
}
