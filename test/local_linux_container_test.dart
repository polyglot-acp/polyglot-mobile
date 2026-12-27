import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_linux_container.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/terminal_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrap(Widget child) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'supernova',
  child: MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    ),
    home: child,
  ),
);

final class _RealHttpOverrides extends HttpOverrides {}

void main() {
  test('LocalLinuxContainerStatus.inspect detects bundled proot, loader, rootfs, and tools', () {
    final tmp = Directory.systemTemp.createTempSync('polyglot_lc_inspect_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final nativeDir = Directory(p.join(tmp.path, 'native'))..createSync();
    final rootfsDir = Directory(p.join(tmp.path, 'rootfs'))..createSync();
    final rtDir = Directory(p.join(tmp.path, 'runtime'))..createSync();

    File(p.join(nativeDir.path, 'libproot.so')).writeAsStringSync('ELF');
    File(p.join(nativeDir.path, 'libproot_loader.so')).writeAsStringSync('ELF');

    var status = LocalLinuxContainerStatus.inspect(
      rootfsDir: rootfsDir.path,
      nativeLibDir: nativeDir.path,
      runtimeDir: rtDir.path,
    );
    expect(status.hasProot, isTrue);
    expect(status.hasLoader, isTrue);
    expect(status.hasRootfs, isFalse);
    expect(status.isReady, isFalse);

    File(p.join(rootfsDir.path, 'bin', 'bash'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');
    File(p.join(rootfsDir.path, 'usr', 'bin', 'apt-get'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');
    File(p.join(rootfsDir.path, 'usr', 'bin', 'git'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');
    File(p.join(rootfsDir.path, 'usr', 'bin', 'gh'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');

    status = LocalLinuxContainerStatus.inspect(
      rootfsDir: rootfsDir.path,
      nativeLibDir: nativeDir.path,
      runtimeDir: rtDir.path,
    );
    expect(status.hasRootfs, isTrue);
    expect(status.isReady, isTrue);
    expect(status.hasGit, isTrue);
    expect(status.hasGh, isTrue);
    expect(status.hasPython, isFalse);
  });

  test('LocalLinuxContainer.buildLaunchSpec builds clean PRoot args and strips Bionic env', () {
    const status = LocalLinuxContainerStatus(
      prootPath: '/data/app/lib/arm64/libproot.so',
      loaderPath: '/data/app/lib/arm64/libproot_loader.so',
      rootfsDir: '/data/user/0/dev.polyglot.polyglot_mobile/files/rootfs',
      hasProot: true,
      hasLoader: true,
      hasRootfs: true,
    );

    final spec = LocalLinuxContainer.buildLaunchSpec(
      status: status,
      runtimeDir: '/data/user/0/dev.polyglot.polyglot_mobile/files/runtime',
      workspacesDir:
          '/data/user/0/dev.polyglot.polyglot_mobile/files/workspaces',
      command: const <String>['/bin/bash', '-lc', 'uname -a'],
      disableSeccomp: true,
    );

    expect(spec.executable, '/data/app/lib/arm64/libproot.so');
    expect(spec.arguments, containsAllInOrder(<String>['-0', '--link2symlink', '-r', status.rootfsDir]));
    expect(spec.arguments, contains('/data/user/0/dev.polyglot.polyglot_mobile/files/workspaces:/workspace'));
    expect(spec.arguments, contains('/data/user/0/dev.polyglot.polyglot_mobile/files/runtime/home:/root'));
    expect(spec.arguments, contains('/usr/bin/env'));
    expect(spec.arguments, contains('-i'));
    expect(spec.arguments, contains('GIT_PAGER=cat'));
    expect(spec.arguments, contains('PAGER=cat'));
    expect(spec.arguments.last, 'uname -a');
    expect(spec.environment['PROOT_LOADER'], '/data/app/lib/arm64/libproot_loader.so');
    expect(spec.environment['PROOT_NO_SECCOMP'], '1');
    expect(spec.environment.containsKey('LD_LIBRARY_PATH'), isFalse);
    expect(spec.environment.containsKey('SSL_CERT_FILE'), isFalse);

    final customSpec = LocalLinuxContainer.buildLaunchSpec(
      status: status,
      runtimeDir: '/data/user/0/dev.polyglot.polyglot_mobile/files/runtime',
      workspacesDir:
          '/data/user/0/dev.polyglot.polyglot_mobile/files/workspaces',
      command: const <String>['/bin/bash', '-lc', 'git log -n 1'],
      extraEnv: const <String, String>{
        'GIT_PAGER': 'less -FRX',
        'PAGER': 'more',
      },
    );
    expect(customSpec.arguments, contains('GIT_PAGER=less -FRX'));
    expect(customSpec.arguments, contains('PAGER=more'));
    expect(customSpec.arguments, isNot(contains('GIT_PAGER=cat')));
    expect(customSpec.arguments, isNot(contains('PAGER=cat')));
  });

  test('LocalLinuxContainer.installRootfs verifies SHA-256, extracts via proot, and configures APT/DNS', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
    final tmp = Directory.systemTemp.createTempSync('polyglot_lc_install_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final payload = List<int>.generate(1024, (i) => i % 251);
    final digest = sha256.convert(payload).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    unawaited(
      server.forEach((req) async {
        req.response.headers.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      }),
    );

    final nativeDir = Directory(p.join(tmp.path, 'native'))..createSync();
    File(p.join(nativeDir.path, 'libproot.so')).writeAsStringSync('ELF');
    File(p.join(nativeDir.path, 'libproot_loader.so')).writeAsStringSync('ELF');

    final rootfsDir = p.join(tmp.path, 'rootfs');
    final rtDir = p.join(tmp.path, 'runtime');
    final wsDir = p.join(tmp.path, 'workspaces');
    final invocations = <String>[];

    final container = LocalLinuxContainer(
      processRunner: (exe, args, {workingDirectory, environment}) async {
        invocations.add('$exe ${args.join(' ')}');
        File(p.join(rootfsDir, 'bin', 'bash'))
          ..createSync(recursive: true)
          ..writeAsStringSync('ELF');
        File(p.join(rootfsDir, 'usr', 'bin', 'apt-get'))
          ..createSync(recursive: true)
          ..writeAsStringSync('ELF');
        return ProcessResult(1, 0, '', '');
      },
    );

    final url = 'http://127.0.0.1:${server.port}/ubuntu-base.tar.gz';

    // 1. Mismatched SHA-256 fails fast before extraction
    await expectLater(
      container.installRootfs(
        rootfsDir: rootfsDir,
        runtimeDir: rtDir,
        workspacesDir: wsDir,
        nativeLibDir: nativeDir.path,
        url: url,
        expectedSha256: '0' * 64,
      ),
      throwsA(isA<StateError>()),
    );
    expect(invocations, isEmpty);

    // 2. Matching SHA-256 extracts under proot -0 --link2symlink and writes resolv.conf + APT config
    final status = await container.installRootfs(
      rootfsDir: rootfsDir,
      runtimeDir: rtDir,
      workspacesDir: wsDir,
      nativeLibDir: nativeDir.path,
      url: url,
      expectedSha256: digest,
    );
    expect(status.isReady, isTrue);
    expect(invocations.single, contains('libproot.so -0 --link2symlink'));
    expect(invocations.single, contains('--exclude=dev/*'));
    expect(
      File(p.join(rootfsDir, 'etc', 'resolv.conf')).readAsStringSync(),
      contains('nameserver 8.8.8.8'),
    );
    expect(
      File(p.join(rootfsDir, 'etc', 'apt', 'apt.conf.d', '99polyglot-sandbox'))
          .readAsStringSync(),
      contains('APT::Sandbox::User "root";'),
    );
    expect(Directory(p.join(rtDir, 'home')).existsSync(), isTrue);
    }, _RealHttpOverrides());
  });

  test('LocalAcpdService upgrades bin/bash shim to route through PRoot when container is ready', () async {
    final tmp = Directory.systemTemp.createTempSync('polyglot_lc_shim_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final nativeDir = Directory(p.join(tmp.path, 'native'))..createSync();
    File(p.join(nativeDir.path, 'libproot.so')).writeAsStringSync('ELF');
    File(p.join(nativeDir.path, 'libproot_loader.so')).writeAsStringSync('ELF');

    final rootfsDir = Directory(p.join(tmp.path, 'rootfs'))..createSync();
    File(p.join(rootfsDir.path, 'bin', 'bash'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');
    File(p.join(rootfsDir.path, 'usr', 'bin', 'apt-get'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');

    final service = LocalAcpdService(
      supportDirProvider: () async => tmp,
      nativeLibDirProvider: () async => nativeDir.path,
      testEnvelopeSender: (_) {},
    );
    addTearDown(service.dispose);
    await service.init();

    expect(service.linuxContainerStatus.isReady, isTrue);
    final bashShim = File(p.join(service.runtimeDir, 'bin', 'bash'))
        .readAsStringSync();
    expect(bashShim, contains('# polyglot-bash-shim'));
    expect(bashShim, contains('--link2symlink'));
    expect(bashShim, contains('unset LD_LIBRARY_PATH'));
    expect(bashShim, contains('PROOT_LOADER'));
    expect(bashShim, contains(r'-b "$RT/home:/root"'));
    expect(bashShim, contains(r'GIT_PAGER="${GIT_PAGER:-cat}"'));
    expect(bashShim, contains(r'PAGER="${PAGER:-cat}"'));

    final defaultEnv = service.envOverlay();
    expect(defaultEnv['GIT_PAGER'], 'cat');
    expect(defaultEnv['PAGER'], 'cat');

    final customEnv = service.envOverlay(
      userEnv: const <String, String>{
        'GIT_PAGER': 'less -FRX',
        'PAGER': 'less',
      },
    );
    expect(customEnv['GIT_PAGER'], 'less -FRX');
    expect(customEnv['PAGER'], 'less');
  });

  testWidgets('TerminalScreen shows setup CTA before install and quick presets when ready', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('polyglot_term_ui_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final nativeDir = Directory(p.join(tmp.path, 'native'))..createSync();
    File(p.join(nativeDir.path, 'libproot.so')).writeAsStringSync('ELF');
    File(p.join(nativeDir.path, 'libproot_loader.so')).writeAsStringSync('ELF');

    final service = LocalAcpdService(
      supportDirProvider: () async => tmp,
      nativeLibDirProvider: () async => nativeDir.path,
      testEnvelopeSender: (_) {},
    );
    final controller = PdaController(
      settingsStore: MemoryPdaSettingsStore(),
      localAcpdService: service,
      autoReconnect: false,
    );
    await tester.runAsync(() async {
      await service.init();
      await controller.init(autoConnect: false);
    });

    await tester.pumpWidget(_wrap(TerminalScreen(controller: controller)));
    await tester.pumpAndSettle();

    expect(find.text('Linux Terminal'), findsOneWidget);
    expect(find.text('Install Ubuntu 24.04 Container'), findsOneWidget);
    expect(find.text('PRoot bundled · Rootfs not installed'), findsOneWidget);

    // Simulate installed rootfs and refresh -> quick chips + command input appear.
    File(p.join(tmp.path, 'rootfs', 'bin', 'bash'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');
    File(p.join(tmp.path, 'rootfs', 'usr', 'bin', 'apt-get'))
      ..createSync(recursive: true)
      ..writeAsStringSync('ELF');
    controller.refreshLocalLinuxContainerStatus();
    await tester.pumpAndSettle();

    expect(find.text('Install git + gh'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('linux-terminal-input')), findsOneWidget);

    controller.dispose();
    service.dispose();
  });
}
