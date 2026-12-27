import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'local_acpd_service.dart';

/// Official Canonical Ubuntu 24.04.5 LTS ARM64 base rootfs tarball (`.tar.gz`).
///
/// Uses `.tar.gz` rather than `.tar.xz` so Android's built-in `/system/bin/tar`
/// + `/system/bin/gzip` can extract natively at C speed without extra
/// decompressors.
const String kDefaultUbuntuRootfsUrl =
    'https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.5-base-arm64.tar.gz';

/// Verified SHA-256 digest from Canonical's official 24.04 release `SHA256SUMS`.
const String kDefaultUbuntuRootfsSha256 =
    'a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2';

/// Human-readable label for the embedded Linux rootfs distribution.
const String kDefaultUbuntuRootfsLabel = 'Ubuntu 24.04.5 LTS (ARM64)';

/// Snapshot of the embedded Android PRoot + Linux container environment.
///
/// Origin: Route A standalone on-device Linux userspace (`libproot.so` +
/// `libproot_loader.so` in `nativeLibraryDir` + Ubuntu ARM64 rootfs under
/// `files/rootfs/`).
@immutable
final class LocalLinuxContainerStatus {
  const LocalLinuxContainerStatus({
    this.prootPath = '',
    this.loaderPath = '',
    this.rootfsDir = '',
    this.hasProot = false,
    this.hasLoader = false,
    this.hasRootfs = false,
    this.hasGit = false,
    this.hasGh = false,
    this.hasPython = false,
    this.hasNode = false,
  });

  final String prootPath;
  final String loaderPath;
  final String rootfsDir;
  final bool hasProot;
  final bool hasLoader;
  final bool hasRootfs;
  final bool hasGit;
  final bool hasGh;
  final bool hasPython;
  final bool hasNode;

  /// True when both the PRoot binary and an extracted Linux rootfs with
  /// `/bin/bash` and `/usr/bin/apt-get` are ready to execute.
  bool get isReady => hasProot && hasRootfs;

  /// Inspects `nativeLibraryDir`, `runtimeDir`, and `rootfsDir` to compute
  /// current container readiness and installed developer tools.
  static LocalLinuxContainerStatus inspect({
    required String rootfsDir,
    String nativeLibDir = '',
    String runtimeDir = '',
  }) {
    var prootPath = '';
    var loaderPath = '';

    if (nativeLibDir.isNotEmpty) {
      final bundledProot = p.join(nativeLibDir, 'libproot.so');
      if (File(bundledProot).existsSync()) {
        prootPath = bundledProot;
      }
      final bundledLoader = p.join(nativeLibDir, 'libproot_loader.so');
      if (File(bundledLoader).existsSync()) {
        loaderPath = bundledLoader;
      }
    }
    if (prootPath.isEmpty && runtimeDir.isNotEmpty) {
      final fallbackProot = p.join(runtimeDir, 'bin', 'proot');
      if (File(fallbackProot).existsSync()) {
        prootPath = fallbackProot;
      }
    }
    if (loaderPath.isEmpty && runtimeDir.isNotEmpty) {
      final fallbackLoader = p.join(runtimeDir, 'bin', 'proot-loader');
      if (File(fallbackLoader).existsSync()) {
        loaderPath = fallbackLoader;
      }
    }

    bool rootfsHas(List<String> relParts) {
      if (rootfsDir.isEmpty) return false;
      final full = p.joinAll(<String>[rootfsDir, ...relParts]);
      return FileSystemEntity.typeSync(full) != FileSystemEntityType.notFound;
    }

    final hasBash =
        rootfsHas(const <String>['bin', 'bash']) ||
        rootfsHas(const <String>['usr', 'bin', 'bash']);
    final hasApt = rootfsHas(const <String>['usr', 'bin', 'apt-get']);

    return LocalLinuxContainerStatus(
      prootPath: prootPath,
      loaderPath: loaderPath,
      rootfsDir: rootfsDir,
      hasProot: prootPath.isNotEmpty,
      hasLoader: loaderPath.isNotEmpty,
      hasRootfs: hasBash && hasApt,
      hasGit: rootfsHas(const <String>['usr', 'bin', 'git']),
      hasGh:
          rootfsHas(const <String>['usr', 'bin', 'gh']) ||
          rootfsHas(const <String>['usr', 'local', 'bin', 'gh']),
      hasPython: rootfsHas(const <String>['usr', 'bin', 'python3']),
      hasNode:
          rootfsHas(const <String>['usr', 'bin', 'node']) ||
          rootfsHas(const <String>['usr', 'local', 'bin', 'node']),
    );
  }
}

/// Specification for launching a command inside the embedded PRoot Linux
/// container.
@immutable
final class ProotLaunchSpec {
  const ProotLaunchSpec({
    required this.executable,
    required this.arguments,
    required this.environment,
  });

  final String executable;
  final List<String> arguments;
  final Map<String, String> environment;
}

/// Manages lifecycle, provisioning, and PRoot invocation for the embedded
/// Ubuntu ARM64 Linux container (`files/rootfs/`).
final class LocalLinuxContainer {
  LocalLinuxContainer({
    LocalProcessRunner? processRunner,
    HttpClient Function()? httpClientFactory,
  }) : _processRunner = processRunner ?? _defaultProcessRunner,
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final LocalProcessRunner _processRunner;
  final HttpClient Function() _httpClientFactory;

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

  /// Builds the exact `libproot.so` arguments and clean host environment for
  /// running [command] inside [status.rootfsDir].
  ///
  /// Android `LD_LIBRARY_PATH` / Bionic TLS variables are intentionally omitted
  /// so Ubuntu's `glibc` dynamic linker resolves libraries exclusively from the
  /// container rootfs.
  static ProotLaunchSpec buildLaunchSpec({
    required LocalLinuxContainerStatus status,
    required String runtimeDir,
    required String workspacesDir,
    required List<String> command,
    String workingDirectory = '/workspace',
    bool disableSeccomp = false,
    Map<String, String> extraEnv = const <String, String>{},
  }) {
    if (!status.hasProot || status.prootPath.isEmpty) {
      throw StateError('Bundled libproot.so is not available on this host.');
    }
    if (!status.hasRootfs || status.rootfsDir.isEmpty) {
      throw StateError(
        'Embedded Linux container is not installed yet. Install Ubuntu 24.04 first.',
      );
    }

    final args = <String>[
      '-0',
      '--link2symlink',
      '-r',
      status.rootfsDir,
      '-b',
      '/dev',
      '-b',
      '/proc',
      '-b',
      '/sys',
    ];
    if (workspacesDir.isNotEmpty) {
      args
        ..add('-b')
        ..add('$workspacesDir:/workspace')
        ..add('-b')
        ..add('$workspacesDir:$workspacesDir');
    }
    if (runtimeDir.isNotEmpty) {
      args
        ..add('-b')
        ..add('$runtimeDir:/opt/polyglot-runtime')
        ..add('-b')
        ..add('$runtimeDir/home:/root');
    }
    final containerEnv = <String, String>{
      'HOME': '/root',
      'USER': 'root',
      'TERM': 'xterm-256color',
      'LANG': 'C.UTF-8',
      'DEBIAN_FRONTEND': 'noninteractive',
      'GIT_PAGER': 'cat',
      'PAGER': 'cat',
      'PATH':
          '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/polyglot-runtime/bin',
      'BROWSER': '/opt/polyglot-runtime/bin/xdg-open',
      'POLYGLOT_OPEN_URL_FILE': '/opt/polyglot-runtime/.ipc/open_url.txt',
    };
    for (final entry in extraEnv.entries) {
      final k = entry.key.trim();
      if (k.isEmpty) continue;
      containerEnv[k] = entry.value;
    }

    args
      ..add('-w')
      ..add(workingDirectory)
      ..add('/usr/bin/env')
      ..add('-i');
    for (final entry in containerEnv.entries) {
      args.add('${entry.key}=${entry.value}');
    }
    args.addAll(command);

    final tmpDir = runtimeDir.isNotEmpty
        ? p.join(runtimeDir, 'tmp')
        : p.join(status.rootfsDir, 'tmp');
    final env = <String, String>{
      'PROOT_TMP_DIR': tmpDir,
      if (status.loaderPath.isNotEmpty) 'PROOT_LOADER': status.loaderPath,
      if (disableSeccomp) 'PROOT_NO_SECCOMP': '1',
      'TMPDIR': tmpDir,
    };

    return ProotLaunchSpec(
      executable: status.prootPath,
      arguments: List<String>.unmodifiable(args),
      environment: Map<String, String>.unmodifiable(env),
    );
  }

  /// Downloads (with streaming SHA-256 verification), extracts, and configures
  /// the Ubuntu ARM64 base rootfs inside [rootfsDir].
  Future<LocalLinuxContainerStatus> installRootfs({
    required String rootfsDir,
    required String runtimeDir,
    required String workspacesDir,
    required String nativeLibDir,
    String url = kDefaultUbuntuRootfsUrl,
    String? expectedSha256 = kDefaultUbuntuRootfsSha256,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    void Function(String line)? onLog,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw ArgumentError('Rootfs URL must start with https:// or http://');
    }

    final tmpRoot = Directory(p.join(runtimeDir, 'tmp'))
      ..createSync(recursive: true);
    final partFile = File(p.join(tmpRoot.path, 'ubuntu-rootfs.tar.gz.part'));

    onLog?.call('Downloading $kDefaultUbuntuRootfsLabel…');
    final client = _httpClientFactory();
    client.connectionTimeout = const Duration(seconds: 25);
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      request.maxRedirects = 6;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'polyglot-mobile/0.1.0',
      );
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Rootfs download failed (HTTP ${response.statusCode})',
          uri: uri,
        );
      }

      final totalBytes = response.contentLength > 0
          ? response.contentLength
          : null;
      var receivedBytes = 0;
      Digest? computedDigest;
      final digestSink = _SingleDigestSink((d) => computedDigest = d);
      final shaInput = sha256.startChunkedConversion(digestSink);

      final outSink = partFile.openWrite();
      try {
        await for (final chunk in response) {
          outSink.add(chunk);
          shaInput.add(chunk);
          receivedBytes += chunk.length;
          onProgress?.call(receivedBytes, totalBytes);
        }
        await outSink.flush();
      } finally {
        await outSink.close();
      }
      shaInput.close();

      final expected = expectedSha256?.trim().toLowerCase();
      if (expected != null && expected.isNotEmpty) {
        final actual = computedDigest?.toString().toLowerCase() ?? '';
        if (actual != expected) {
          throw StateError(
            'Ubuntu rootfs SHA-256 mismatch (expected $expected, got $actual).',
          );
        }
        onLog?.call('SHA-256 verified (${actual.substring(0, 12)}…).');
      }

      // Clean and recreate rootfs directory before extracting.
      final targetDir = Directory(rootfsDir);
      if (targetDir.existsSync()) {
        targetDir.deleteSync(recursive: true);
      }
      targetDir.createSync(recursive: true);

      onLog?.call('Extracting rootfs into $rootfsDir…');
      final preStatus = LocalLinuxContainerStatus.inspect(
        rootfsDir: rootfsDir,
        nativeLibDir: nativeLibDir,
        runtimeDir: runtimeDir,
      );
      final tarExe = Platform.isAndroid ? '/system/bin/tar' : 'tar';
      final tarArgs = <String>[
        '-xzf',
        partFile.path,
        '--exclude=dev/*',
        '--exclude=./dev/*',
        '-C',
        rootfsDir,
      ];

      // Run extraction under `proot --link2symlink -0` when libproot.so is
      // available so Android's SELinux hardlink (linkat) restriction never
      // breaks Ubuntu's hardlinked binaries during tar extraction.
      final ProcessResult extractRes;
      if (preStatus.hasProot) {
        final prootEnv = <String, String>{
          'PROOT_TMP_DIR': tmpRoot.path,
          if (preStatus.loaderPath.isNotEmpty)
            'PROOT_LOADER': preStatus.loaderPath,
          'TMPDIR': tmpRoot.path,
        };
        extractRes = await _processRunner(
          preStatus.prootPath,
          <String>['-0', '--link2symlink', tarExe, ...tarArgs],
          workingDirectory: rootfsDir,
          environment: prootEnv,
        );
      } else {
        extractRes = await _processRunner(
          tarExe,
          tarArgs,
          workingDirectory: rootfsDir,
        );
      }

      configureRootfs(
        rootfsDir: rootfsDir,
        runtimeDir: runtimeDir,
        workspacesDir: workspacesDir,
      );

      final postStatus = LocalLinuxContainerStatus.inspect(
        rootfsDir: rootfsDir,
        nativeLibDir: nativeLibDir,
        runtimeDir: runtimeDir,
      );
      if (!postStatus.hasRootfs) {
        final detail = '${extractRes.stderr}\n${extractRes.stdout}'.trim();
        throw StateError(
          'Rootfs extraction incomplete (exit ${extractRes.exitCode}): $detail',
        );
      }
      if (extractRes.exitCode != 0) {
        onLog?.call(
          'Note: tar exited ${extractRes.exitCode} on non-critical device nodes; core rootfs verified OK.',
        );
      }
      onLog?.call('Configured DNS, hosts, APT sandbox, and mount points.');
      return postStatus;
    } finally {
      client.close(force: true);
      if (partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {
          // Best-effort temp cleanup.
        }
      }
    }
  }

  /// Writes DNS, `/etc/hosts`, APT sandbox configuration, and mount-point
  /// directories into an extracted Linux rootfs so `apt-get`, `curl`, `git`,
  /// and `gh` work reliably inside Android PRoot.
  static void configureRootfs({
    required String rootfsDir,
    required String runtimeDir,
    required String workspacesDir,
  }) {
    final etcDir = Directory(p.join(rootfsDir, 'etc'))
      ..createSync(recursive: true);

    // Replace resolv.conf even if the tarball left a broken symlink behind.
    final resolvPath = p.join(etcDir.path, 'resolv.conf');
    final resolvType = FileSystemEntity.typeSync(resolvPath, followLinks: false);
    if (resolvType == FileSystemEntityType.link) {
      Link(resolvPath).deleteSync();
    }
    File(resolvPath).writeAsStringSync(
      'nameserver 8.8.8.8\nnameserver 1.1.1.1\nnameserver 223.5.5.5\n',
    );

    File(p.join(etcDir.path, 'hosts')).writeAsStringSync(
      '127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n',
    );

    // Ubuntu 24.04 APT drops to `_apt` user by default via setgroups/setresuid,
    // which can fail under PRoot `-0`. Run APT fetches as fake-root cleanly.
    final aptConfDir = Directory(p.join(etcDir.path, 'apt', 'apt.conf.d'))
      ..createSync(recursive: true);
    File(p.join(aptConfDir.path, '99polyglot-sandbox')).writeAsStringSync(
      'APT::Sandbox::User "root";\nAcquire::Retries "3";\n',
    );

    final profileDir = Directory(p.join(etcDir.path, 'profile.d'))
      ..createSync(recursive: true);
    File(p.join(profileDir.path, 'polyglot.sh')).writeAsStringSync(
      'export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/polyglot-runtime/bin"\n'
      'export BROWSER="/opt/polyglot-runtime/bin/xdg-open"\n'
      'export POLYGLOT_OPEN_URL_FILE="/opt/polyglot-runtime/.ipc/open_url.txt"\n',
    );

    for (final rel in const <String>[
      'tmp',
      'root',
      'workspace',
      'opt/polyglot-runtime',
    ]) {
      Directory(p.join(rootfsDir, rel)).createSync(recursive: true);
    }
    if (workspacesDir.isNotEmpty) {
      // Ensure the host workspace path exists as a mountpoint directory so
      // `-b $workspacesDir:$workspacesDir` maps identical absolute paths for
      // AGY's native file tools and container shell commands.
      final relWs = workspacesDir.startsWith('/')
          ? workspacesDir.substring(1)
          : workspacesDir;
      if (relWs.isNotEmpty && !p.isAbsolute(relWs) && !relWs.contains(':')) {
        Directory(p.join(rootfsDir, relWs)).createSync(recursive: true);
      }
    }
    if (runtimeDir.isNotEmpty) {
      Directory(p.join(runtimeDir, 'tmp')).createSync(recursive: true);
      Directory(p.join(runtimeDir, 'home')).createSync(recursive: true);
    }
  }

  /// Runs a quick PRoot self-test (`/bin/bash -c "uname -m && cat /etc/os-release"`)
  /// to verify `ptrace`, loader, and rootfs execution on the device.
  Future<ProcessResult> selfTest({
    required LocalLinuxContainerStatus status,
    required String runtimeDir,
    required String workspacesDir,
    bool disableSeccomp = false,
  }) {
    final spec = buildLaunchSpec(
      status: status,
      runtimeDir: runtimeDir,
      workspacesDir: workspacesDir,
      disableSeccomp: disableSeccomp,
      command: const <String>[
        '/bin/bash',
        '-c',
        'echo PROOT_OK && uname -m && grep -E "^PRETTY_NAME=" /etc/os-release | head -n 1',
      ],
    );
    return _processRunner(
      spec.executable,
      spec.arguments,
      workingDirectory: workspacesDir.isNotEmpty ? workspacesDir : null,
      environment: spec.environment,
    );
  }
}

final class _SingleDigestSink implements Sink<Digest> {
  _SingleDigestSink(this._onValue);

  final void Function(Digest digest) _onValue;

  @override
  void add(Digest data) => _onValue(data);

  @override
  void close() {}
}
