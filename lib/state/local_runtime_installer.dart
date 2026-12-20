import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'local_acpd_service.dart';

/// Default GitHub Releases archive URL for the relocatable Android ARM64
/// Bionic sandbox runtime (Node.js + npm + BusyBox + OpenSSL + CA certs).
const String kDefaultAndroidRuntimeUrl =
    'https://github.com/polyglot-acp/polyglot-mobile/releases/download/runtime-arm64-v1/polyglot-runtime-arm64.tar.gz';

/// Official npmjs registry endpoint.
const String kNpmOfficialRegistry = 'https://registry.npmjs.org';

/// Mainland China npm mirror endpoint.
const String kNpmMirrorCnRegistry = 'https://registry.npmmirror.com';

/// Catalog descriptor for a one-click installable Node.js ACP agent CLI
/// managed inside the on-device Android sandbox (`files/runtime/`).
@immutable
final class LocalAgentCatalogItem {
  const LocalAgentCatalogItem({
    required this.id,
    required this.name,
    required this.providerKind,
    required this.npmPackage,
    required this.binName,
    this.args = const <String>[],
    required this.apiKeyEnv,
    required this.description,
  });

  final String id;
  final String name;
  final String providerKind;
  final String npmPackage;
  final String binName;
  final List<String> args;
  final String apiKeyEnv;
  final String description;
}

/// Curated catalog of verified Node.js ACP agents supported on Android ARM64.
///
/// All generic stdio ACP CLIs use `providerKind: 'custom'` to match
/// `acpd-core`'s Rust `ProviderKind` enum (`antigravity | codex | grok | custom`).
const List<LocalAgentCatalogItem> kLocalAgentCatalog = <LocalAgentCatalogItem>[
  LocalAgentCatalogItem(
    id: 'gemini',
    name: 'Gemini CLI',
    providerKind: 'custom',
    npmPackage: '@google/gemini-cli',
    binName: 'gemini',
    args: <String>['--experimental-acp'],
    apiKeyEnv: 'GEMINI_API_KEY',
    description: 'Official Google Gemini CLI (Node ACP)',
  ),
  LocalAgentCatalogItem(
    id: 'claude',
    name: 'Claude Agent ACP',
    providerKind: 'custom',
    npmPackage: '@agentclientprotocol/claude-agent-acp',
    binName: 'claude-agent-acp',
    args: <String>[],
    apiKeyEnv: 'ANTHROPIC_API_KEY',
    description: 'Anthropic Claude ACP adapter (Node ACP)',
  ),
];

/// Immutable progress snapshot for runtime downloads and catalog agent installs.
@immutable
final class LocalInstallProgress {
  const LocalInstallProgress({
    this.active = false,
    this.taskLabel = '',
    this.receivedBytes = 0,
    this.totalBytes,
    this.error,
    this.completed = false,
    this.logLines = const <String>[],
  });

  /// Maximum number of rolling log lines retained in memory for UI rendering.
  static const int maxLogLines = 80;

  final bool active;
  final String taskLabel;
  final int receivedBytes;
  final int? totalBytes;
  final String? error;
  final bool completed;
  final List<String> logLines;

  /// Fractional download progress in `[0.0, 1.0]` when [totalBytes] is known.
  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }

  LocalInstallProgress copyWith({
    bool? active,
    String? taskLabel,
    int? receivedBytes,
    int? totalBytes,
    bool clearTotalBytes = false,
    String? error,
    bool clearError = false,
    bool? completed,
    List<String>? logLines,
  }) {
    return LocalInstallProgress(
      active: active ?? this.active,
      taskLabel: taskLabel ?? this.taskLabel,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: clearTotalBytes ? null : (totalBytes ?? this.totalBytes),
      error: clearError ? null : (error ?? this.error),
      completed: completed ?? this.completed,
      logLines: logLines ?? this.logLines,
    );
  }
}

/// Injectable streaming file downloader signature used by [LocalRuntimeInstaller].
typedef LocalFileDownloader =
    Future<void> Function(
      Uri url,
      String destinationPath, {
      required void Function(int receivedBytes, int? totalBytes) onProgress,
    });

/// Injectable streaming process runner signature used for live `npm install`
/// log capture without blocking the UI isolate.
typedef LocalStreamingProcessRunner =
    Future<int> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
      Map<String, String>? environment,
      required void Function(String line) onOutputLine,
    });

/// Orchestrates downloading/verifying the Android Bionic sandbox runtime
/// archive and one-click installation of Node.js ACP CLIs via `npm install -g`.
///
/// Generates self-contained `#!/system/bin/sh` wrapper shims under
/// `<runtimeDir>/bin/<binName>` so `acpd-core` can spawn installed CLIs
/// directly without relying on `/usr/bin/env` (absent on stock Android).
final class LocalRuntimeInstaller extends ChangeNotifier {
  LocalRuntimeInstaller({
    required this._localAcpd,
    LocalFileDownloader? downloader,
    LocalStreamingProcessRunner? streamingProcessRunner,
    @visibleForTesting this._chmodRunner,
  }) : _downloader = downloader ?? _defaultFileDownloader,
       _streamingProcessRunner =
           streamingProcessRunner ?? _defaultStreamingProcessRunner;

  static const int _downloadNotifyStepBytes = 128 * 1024;
  static final RegExp _safeBinNamePattern = RegExp(r'^[A-Za-z0-9._-]+$');

  final LocalAcpdService? _localAcpd;
  final LocalFileDownloader _downloader;
  final LocalStreamingProcessRunner _streamingProcessRunner;
  final LocalProcessRunner? _chmodRunner;

  LocalInstallProgress _progress = const LocalInstallProgress();
  bool _disposed = false;

  LocalInstallProgress get progress => _progress;

  /// Clears a completed or errored installation status and log buffer.
  void clearProgress() {
    if (_progress.active) return;
    _progress = const LocalInstallProgress();
    _notifyIfAlive();
  }

  /// Returns `true` when [item]'s wrapper shim exists under `<runtimeDir>/bin/`
  /// or its provider profile is registered in [LocalAcpdService].
  bool isCatalogAgentInstalled(LocalAgentCatalogItem item) {
    final service = _localAcpd;
    if (service == null) return false;
    final rtDir = service.runtimeDir.trim();
    if (rtDir.isNotEmpty &&
        File(p.join(rtDir, 'bin', item.binName)).existsSync()) {
      return true;
    }
    if (service.savedProviders.any((cfg) => cfg.id == item.id)) {
      return true;
    }
    final agents = service.localNode?.agents;
    if (agents != null &&
        agents.any((a) => a.id == item.id && a.installed)) {
      return true;
    }
    return false;
  }

  /// Downloads `polyglot-runtime-arm64.tar.gz` from [url] (defaulting to
  /// [kDefaultAndroidRuntimeUrl]), verifies [expectedSha256] when supplied,
  /// unpacks it into `files/runtime/`, and removes the temporary `.part` file.
  Future<LocalRuntimeStatus> downloadAndInstallRuntime({
    String? url,
    String? expectedSha256,
  }) async {
    _ensureIdle();
    final service = _requireService();
    final rtDir = service.runtimeDir.trim();
    final supportDir = service.supportDirPath.trim().isNotEmpty
        ? service.supportDirPath.trim()
        : (rtDir.isNotEmpty ? Directory(rtDir).parent.path : '');
    if (rtDir.isEmpty || supportDir.isEmpty) {
      throw StateError('Runtime directory is not initialized.');
    }

    final rawUrl = (url != null && url.trim().isNotEmpty)
        ? url.trim()
        : kDefaultAndroidRuntimeUrl;
    final parsedUri = Uri.tryParse(rawUrl);
    if (parsedUri == null ||
        !(parsedUri.scheme == 'https' || parsedUri.scheme == 'http') ||
        parsedUri.host.isEmpty) {
      throw ArgumentError.value(rawUrl, 'url', 'Invalid runtime archive URL.');
    }

    final partPath = p.join(supportDir, 'runtime-download.tar.gz.part');
    _progress = LocalInstallProgress(
      active: true,
      taskLabel: 'Downloading Sandbox Runtime',
      receivedBytes: 0,
      totalBytes: null,
      error: null,
      completed: false,
      logLines: _trimLogs(<String>['Downloading $rawUrl']),
    );
    _notifyIfAlive();

    try {
      final parentDir = Directory(supportDir);
      if (!parentDir.existsSync()) {
        parentDir.createSync(recursive: true);
      }
      final existingPart = File(partPath);
      if (existingPart.existsSync()) {
        existingPart.deleteSync();
      }

      await _downloader(
        parsedUri,
        partPath,
        onProgress: (receivedBytes, totalBytes) {
          _progress = _progress.copyWith(
            receivedBytes: receivedBytes,
            totalBytes: totalBytes,
            clearTotalBytes: totalBytes == null,
          );
          _notifyIfAlive();
        },
      );

      final expected = expectedSha256?.trim().toLowerCase() ?? '';
      if (expected.isNotEmpty) {
        _setTaskLabel('Verifying SHA-256 checksum');
        _appendLog('Verifying SHA-256 checksum…');
        final actual = (await sha256.bind(File(partPath).openRead()).first)
            .toString()
            .toLowerCase();
        if (actual != expected) {
          throw StateError(
            'Runtime archive SHA-256 mismatch: expected $expected, got $actual',
          );
        }
        _appendLog('SHA-256 verified: ${actual.substring(0, 12)}…');
      }

      _setTaskLabel('Extracting Sandbox Runtime');
      _appendLog('Extracting archive into $rtDir…');
      final status = await service.installRuntimeArchive(partPath);
      _appendLog(
        'Runtime ready (node=${status.hasNode}, npm=${status.hasNpm}, '
        'busybox=${status.hasBusybox}, certs=${status.hasCerts}).',
      );
      _progress = _progress.copyWith(
        active: false,
        completed: true,
        clearError: true,
      );
      _notifyIfAlive();
      return status;
    } catch (err) {
      _appendLog('Error: $err');
      _progress = _progress.copyWith(
        active: false,
        completed: false,
        error: err.toString(),
      );
      _notifyIfAlive();
      rethrow;
    } finally {
      try {
        final partFile = File(partPath);
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
      } catch (_) {}
    }
  }

  /// Installs a catalog Node.js ACP CLI globally into the sandbox runtime,
  /// writes a self-contained `#!/system/bin/sh` wrapper shim at
  /// `<runtimeDir>/bin/<binName>`, and registers the provider in `AcpdEngine`.
  Future<void> installCatalogAgent(
    LocalAgentCatalogItem item, {
    String? npmRegistry,
    String? apiKey,
  }) async {
    _ensureIdle();
    final service = _requireService();
    final rtDir = service.runtimeDir.trim();
    if (rtDir.isEmpty) {
      throw StateError('Runtime directory is not initialized.');
    }
    if (!_safeBinNamePattern.hasMatch(item.binName)) {
      throw ArgumentError.value(
        item.binName,
        'binName',
        'Unsupported binary name for shell wrapper shim.',
      );
    }

    final status = service.refreshRuntimeStatus();
    if (!status.hasNode || !status.hasNpm) {
      throw StateError(
        'Sandbox Runtime with node and npm must be installed before installing ${item.name}.',
      );
    }

    final npmPath = File(p.join(rtDir, 'bin', 'npm')).existsSync()
        ? p.join(rtDir, 'bin', 'npm')
        : p.join(rtDir, 'npm-global', 'bin', 'npm');
    final cleanRegistry = npmRegistry?.trim() ?? '';
    final npmArgs = <String>[
      'install',
      '-g',
      '--no-audit',
      '--no-fund',
      '--omit=optional',
      if (cleanRegistry.isNotEmpty) '--registry=$cleanRegistry',
      item.npmPackage,
    ];

    _progress = LocalInstallProgress(
      active: true,
      taskLabel: 'Installing ${item.name}',
      receivedBytes: 0,
      totalBytes: null,
      error: null,
      completed: false,
      logLines: _trimLogs(<String>[
        '\$ npm ${npmArgs.join(' ')}',
      ]),
    );
    _notifyIfAlive();

    try {
      final exitCode = await _streamingProcessRunner(
        npmPath,
        npmArgs,
        workingDirectory: rtDir,
        environment: service.envOverlay(),
        onOutputLine: _appendLog,
      );
      if (exitCode != 0) {
        throw ProcessException(
          npmPath,
          npmArgs,
          'npm install failed with exit code $exitCode',
          exitCode,
        );
      }

      _setTaskLabel('Creating ${item.binName} launcher shim');
      final shimPath = p.join(rtDir, 'bin', item.binName);
      final shimDir = Directory(p.join(rtDir, 'bin'));
      if (!shimDir.existsSync()) {
        shimDir.createSync(recursive: true);
      }
      final shimContent = buildWrapperShimScript(item.binName);
      File(shimPath).writeAsStringSync(shimContent, flush: true);
      await _makeExecutable(shimPath);
      _appendLog('Created wrapper shim: bin/${item.binName}');

      final existing = service.savedProviders
          .where((cfg) => cfg.id == item.id)
          .firstOrNull;
      final mergedEnv = <String, String>{...?existing?.env};
      final trimmedKey = apiKey?.trim() ?? '';
      if (trimmedKey.isNotEmpty) {
        mergedEnv[item.apiKeyEnv] = trimmedKey;
      }

      _setTaskLabel('Registering ${item.name} provider');
      await service.upsertProvider(
        id: item.id,
        name: item.name,
        providerKind: item.providerKind,
        command: item.binName,
        args: item.args,
        env: mergedEnv,
        persist: true,
      );
      service.refreshRuntimeStatus();
      _appendLog('${item.name} installed and registered.');
      _progress = _progress.copyWith(
        active: false,
        completed: true,
        clearError: true,
      );
      _notifyIfAlive();
    } catch (err) {
      _appendLog('Error: $err');
      _progress = _progress.copyWith(
        active: false,
        completed: false,
        error: err.toString(),
      );
      _notifyIfAlive();
      rethrow;
    }
  }

  /// Generates the LF-normalized `#!/system/bin/sh` wrapper shim that exports
  /// all sandbox Bionic/OpenSSL/TLS/Termux environment variables and execs
  /// `bin/node.bin` with `npm-global/bin/<binName>`.
  @visibleForTesting
  static String buildWrapperShimScript(String binName) {
    final lines = <String>[
      '#!/system/bin/sh',
      'DIR="\$(CDPATH= cd -- "\$(dirname -- "\$0")/.." && pwd)"',
      'export LD_LIBRARY_PATH="\$DIR/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"',
      'export OPENSSL_CONF="\$DIR/etc/tls/openssl.cnf"',
      'export OPENSSL_MODULES="\$DIR/lib/ossl-modules"',
      'if [ -f "\$DIR/etc/tls/cert.pem" ]; then',
      '  CERT_FILE="\$DIR/etc/tls/cert.pem"',
      'else',
      '  CERT_FILE="\$DIR/etc/ssl/cert.pem"',
      'fi',
      'export SSL_CERT_FILE="\$CERT_FILE"',
      'export NODE_EXTRA_CA_CERTS="\$CERT_FILE"',
      'export TERMUX_VERSION="0.118.0-polyglot"',
      'export HOME="\$DIR/home"',
      'export TMPDIR="\$DIR/tmp"',
      'export PATH="\$DIR/bin:\$DIR/npm-global/bin:/system/bin:/system/xbin\${PATH:+:\$PATH}"',
      'exec "\$DIR/bin/node.bin" "\$DIR/npm-global/bin/$binName" "\$@"',
    ];
    return '${lines.join('\n')}\n';
  }

  Future<void> _makeExecutable(String shimPath) async {
    if (kIsWeb || Platform.isWindows) return;
    final chmodExe = Platform.isAndroid ? '/system/bin/chmod' : 'chmod';
    final runner = _chmodRunner;
    final result = runner != null
        ? await runner(chmodExe, <String>['0755', shimPath])
        : await Process.run(chmodExe, <String>['0755', shimPath]);
    if (result.exitCode != 0) {
      throw ProcessException(
        chmodExe,
        <String>['0755', shimPath],
        'chmod 0755 failed: ${result.stderr}'.trim(),
        result.exitCode,
      );
    }
  }

  LocalAcpdService _requireService() {
    final service = _localAcpd;
    if (service == null) {
      throw StateError('On-device local runtime service is not available.');
    }
    return service;
  }

  void _ensureIdle() {
    if (_progress.active) {
      throw StateError('Another installation is already in progress.');
    }
  }

  void _setTaskLabel(String label) {
    _progress = _progress.copyWith(taskLabel: label);
    _notifyIfAlive();
  }

  void _appendLog(String rawLine) {
    final parts = rawLine
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final next = List<String>.of(_progress.logLines);
    for (final part in parts) {
      if (part.isEmpty) continue;
      next.add(part);
    }
    _progress = _progress.copyWith(logLines: _trimLogs(next));
    _notifyIfAlive();
  }

  static List<String> _trimLogs(List<String> lines) {
    if (lines.length <= LocalInstallProgress.maxLogLines) {
      return List<String>.unmodifiable(lines);
    }
    return List<String>.unmodifiable(
      lines.sublist(lines.length - LocalInstallProgress.maxLogLines),
    );
  }

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  static Future<void> _defaultFileDownloader(
    Uri url,
    String destinationPath, {
    required void Function(int receivedBytes, int? totalBytes) onProgress,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    IOSink? sink;
    try {
      final request = await client.getUrl(url);
      request.followRedirects = true;
      request.maxRedirects = 8;
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'HTTP ${response.statusCode} downloading $url',
          uri: url,
        );
      }
      final totalBytes = response.contentLength > 0
          ? response.contentLength
          : null;
      final outFile = File(destinationPath);
      sink = outFile.openWrite();
      var received = 0;
      var lastNotified = 0;
      onProgress(0, totalBytes);
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        if (received - lastNotified >= _downloadNotifyStepBytes ||
            (totalBytes != null && received >= totalBytes)) {
          lastNotified = received;
          onProgress(received, totalBytes);
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (received != lastNotified) {
        onProgress(received, totalBytes);
      }
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      client.close(force: true);
    }
  }

  static Future<int> _defaultStreamingProcessRunner(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    required void Function(String line) onOutputLine,
  }) async {
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    final stdoutDone = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(onOutputLine)
        .asFuture<void>();
    final stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(onOutputLine)
        .asFuture<void>();
    await Future.wait<void>(<Future<void>>[stdoutDone, stderrDone]);
    return process.exitCode;
  }
}
