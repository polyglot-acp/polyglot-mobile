import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/pda_app.dart';
import 'package:polyglot_mobile/ui/sheets/local_providers_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/async_test_helpers.dart';
import 'support/fake_local_engine.dart';

Widget _wrapScreen(Widget child) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'anthropic',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'anthropic',
      ),
      home: child,
    ),
  );
}

void main() {
  test('LocalRuntimeDiagnostics copyWith preserves and clears ffiError', () {
    const base = LocalRuntimeDiagnostics(
      ffiLoaded: false,
      ffiError: 'missing so',
    );
    final loaded = base.copyWith(
      ffiLoaded: true,
      protocolVersion: 1,
      platform: 'android',
      arch: 'aarch64',
      execProbeState: LocalExecProbeState.passed,
      execProbeDetail: 'ELF execve() OK',
      clearFfiError: true,
    );

    expect(loaded.ffiLoaded, isTrue);
    expect(loaded.protocolVersion, 1);
    expect(loaded.platform, 'android');
    expect(loaded.arch, 'aarch64');
    expect(loaded.execProbeState, LocalExecProbeState.passed);
    expect(loaded.ffiError, isNull);
  });

  test('LocalRuntimeStatus.inspect and envOverlay reflect sandbox files', () {
    final tmp = Directory.systemTemp.createTempSync('polyglot_rt_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final rtDir = p.join(tmp.path, 'runtime');
    File(p.join(rtDir, 'bin', 'node'))
      ..createSync(recursive: true)
      ..writeAsStringSync('');
    File(p.join(rtDir, 'bin', 'busybox'))
      ..createSync(recursive: true)
      ..writeAsStringSync('');
    File(p.join(rtDir, 'lib', 'ld-linux-aarch64.so.1'))
      ..createSync(recursive: true)
      ..writeAsStringSync('');
    File(p.join(rtDir, 'etc', 'tls', 'cert.pem'))
      ..createSync(recursive: true)
      ..writeAsStringSync('');
    File(p.join(rtDir, 'etc', 'tls', 'openssl.cnf'))
      ..createSync(recursive: true)
      ..writeAsStringSync('');

    final status = LocalRuntimeStatus.inspect(rtDir);
    expect(status.hasNode, isTrue);
    expect(status.hasBusybox, isTrue);
    expect(status.hasLinker, isTrue);
    expect(status.hasGit, isFalse);
    expect(status.hasCerts, isTrue);
    expect(status.hasOpenSslConf, isTrue);

    final service = LocalAcpdService(
      initialDiagnostics: LocalRuntimeDiagnostics(runtimeDir: rtDir),
    );
    addTearDown(service.dispose);

    final env = service.envOverlay(
      userEnv: const <String, String>{'CUSTOM_API_KEY': 'example0001'},
    );
    expect(env['LD_LIBRARY_PATH'], '$rtDir/lib');
    expect(env['OPENSSL_CONF'], '$rtDir/etc/tls/openssl.cnf');
    expect(env['OPENSSL_MODULES'], '$rtDir/lib/ossl-modules');
    expect(env['SSL_CERT_FILE'], '$rtDir/etc/tls/cert.pem');
    expect(env['NODE_EXTRA_CA_CERTS'], '$rtDir/etc/tls/cert.pem');
    expect(env['NPM_CONFIG_PREFIX'], '$rtDir/npm-global');
    expect(env['NPM_CONFIG_CACHE'], '$rtDir/tmp/npm-cache');
    expect(env['BROWSER'], '$rtDir/bin/xdg-open');
    expect(env['SHELL'], '$rtDir/bin/bash');
    expect(env['POLYGLOT_OPEN_URL_FILE'], '$rtDir/.ipc/open_url.txt');
    expect(env['HOME'], '$rtDir/home');
    expect(env['TMPDIR'], '$rtDir/tmp');
    expect(
      env['PATH'],
      '$rtDir/bin:$rtDir/npm-global/bin:/system/bin:/system/xbin',
    );
    expect(env['CUSTOM_API_KEY'], 'example0001');
  });

  test(
    'LocalAcpdService writes xdg-open shim and drains open URL requests',
    () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_xdg_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final harness = FakeLocalEngineHarness(supportDir: tmp);
      addTearDown(harness.dispose);

      await harness.service.init();
      final shimFile = File(
        p.join(harness.service.runtimeDir, 'bin', 'xdg-open'),
      );
      expect(shimFile.existsSync(), isTrue);
      final shimBody = shimFile.readAsStringSync();
      expect(shimBody, contains('#!/system/bin/sh'));
      expect(shimBody, contains('/system/bin/mv'));

      final bashShimFile = File(
        p.join(harness.service.runtimeDir, 'bin', 'bash'),
      );
      expect(bashShimFile.existsSync(), isTrue);
      final bashShimBody = bashShimFile.readAsStringSync();
      expect(bashShimBody, contains('# polyglot-bash-shim'));
      expect(bashShimBody, contains('exec /system/bin/sh'));

      // Pre-existing real (non-shim) bash binary must never be overwritten.
      bashShimFile.writeAsStringSync('ELF_REAL_BASH_MARKER');
      final harness2 = FakeLocalEngineHarness(supportDir: tmp);
      addTearDown(harness2.dispose);
      await harness2.service.init();
      expect(bashShimFile.readAsStringSync(), 'ELF_REAL_BASH_MARKER');

      final received = <String>[];
      final sub = harness.service.openUrlRequests.listen(received.add);
      addTearDown(sub.cancel);

      final ipcDir = Directory(p.join(harness.service.runtimeDir, '.ipc'))
        ..createSync(recursive: true);
      File(
        p.join(ipcDir.path, 'open_url_101.txt'),
      ).writeAsStringSync('http://127.0.0.1:44947/onboarding?login=true\n');
      File(
        p.join(ipcDir.path, 'open_url_102.txt'),
      ).writeAsStringSync('file:///etc/passwd\n');
      File(
        p.join(ipcDir.path, '.tmp.103'),
      ).writeAsStringSync('https://example.com/ignored-temp\n');

      harness.service.drainOpenUrlDirForTesting(ipcDir.path);
      await flushEventQueue();

      expect(received, <String>[
        'http://127.0.0.1:44947/onboarding?login=true',
      ]);
      expect(
        File(p.join(ipcDir.path, 'open_url_101.txt')).existsSync(),
        isFalse,
      );
      expect(File(p.join(ipcDir.path, '.tmp.103')).existsSync(), isTrue);
    },
  );

  test(
    'LocalAcpdService.installRuntimeArchive unpacks archive and refreshes runtime status',
    () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_install_rt_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final archive = File(p.join(tmp.path, 'polyglot-runtime-arm64.tar.gz'))
        ..writeAsBytesSync(const <int>[0x1f, 0x8b, 0x08]);
      final commands = <String>[];
      final harness = FakeLocalEngineHarness(
        supportDir: tmp,
        processRunner: (exe, args, {workingDirectory, environment}) async {
          commands.add('$exe ${args.join(' ')}');
          final target = workingDirectory ?? '';
          File(p.join(target, 'bin', 'node'))
            ..createSync(recursive: true)
            ..writeAsStringSync('#!/system/bin/sh\n');
          File(p.join(target, 'bin', 'busybox'))
            ..createSync(recursive: true)
            ..writeAsStringSync('#!/system/bin/sh\n');
          File(p.join(target, 'etc', 'tls', 'cert.pem'))
            ..createSync(recursive: true)
            ..writeAsStringSync('CERT\n');
          File(p.join(target, 'etc', 'tls', 'openssl.cnf'))
            ..createSync(recursive: true)
            ..writeAsStringSync('CONF\n');
          return ProcessResult(1, 0, '', '');
        },
      );
      addTearDown(harness.dispose);
      await harness.service.init();

      final status = await harness.service.installRuntimeArchive(archive.path);
      expect(status.hasNode, isTrue);
      expect(status.hasBusybox, isTrue);
      expect(status.hasCerts, isTrue);
      expect(status.hasOpenSslConf, isTrue);
      expect(commands.single, contains('-xzf ${archive.path}'));
    },
  );

  test(
    'LocalAcpdService correlated RPC resolves ack, rejects error, and persists/replays providers',
    () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_rpc_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final harness = FakeLocalEngineHarness(supportDir: tmp);
      addTearDown(harness.dispose);
      await harness.service.init();

      // 1. Upsert provider -> sends providers.upsert with envOverlay + writes local_providers.json
      await harness.service.upsertProvider(
        id: 'node-acp',
        name: 'Node ACP',
        command: 'node',
        args: const <String>['cli.mjs', '--acp'],
        env: const <String, String>{'CUSTOM_API_KEY': 'example0001'},
      );
      final upsertMsg = harness.sent.last;
      expect(upsertMsg.type, LocalHubMessageType.providersUpsert);
      expect(upsertMsg.payload['id'], 'node-acp');
      expect(upsertMsg.payload['command'], 'node');
      final sentEnv = upsertMsg.payload['env']! as Map<String, Object?>;
      expect(sentEnv['CUSTOM_API_KEY'], 'example0001');
      expect(sentEnv['OPENSSL_CONF'], contains('etc/tls/openssl.cnf'));
      expect(harness.service.savedProviders, hasLength(1));

      // 2. Correlated error rejects cleanly with HubRelayException
      harness.customHandler = (env) {
        harness.emitError(
          env.id,
          code: 'provider_not_found',
          message: 'provider "missing" not found',
        );
      };
      await expectLater(
        harness.service.probeProvider('missing'),
        throwsA(
          isA<HubRelayException>()
              .having((e) => e.code, 'code', 'provider_not_found')
              .having(
                (e) => e.message,
                'message',
                contains('provider "missing" not found'),
              ),
        ),
      );
      harness.customHandler = null;

      // 3. provider.auth.stderr streams asynchronously
      final stderrEvents = <({String providerId, String line})>[];
      final firstStderr = Completer<void>();
      final stderrSub = harness.service.authStderrLines.listen((event) {
        stderrEvents.add(event);
        if (!firstStderr.isCompleted) {
          firstStderr.complete();
        }
      });
      addTearDown(stderrSub.cancel);
      harness.emit(<String, Object?>{
        'version': 1,
        'id': 'stderr_1',
        'type': LocalHubMessageType.providerAuthStderr,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'nodeId': kLocalPhoneNodeId,
        'payload': <String, Object?>{
          'providerId': 'node-acp',
          'line': 'Open https://auth.example.com/device and enter ABCD-1234',
        },
      });
      await firstStderr.future.timeout(const Duration(seconds: 5));
      await flushEventQueue();
      expect(stderrEvents, hasLength(1));
      expect(stderrEvents.single.providerId, 'node-acp');
      expect(stderrEvents.single.line, contains('ABCD-1234'));

      // 4. Fresh service instance replays saved providers from local_providers.json on init()
      final replayHarness = FakeLocalEngineHarness(supportDir: tmp);
      addTearDown(replayHarness.dispose);
      await replayHarness.service.init();

      expect(
        replayHarness.sent.any(
          (e) =>
              e.type == LocalHubMessageType.providersUpsert &&
              e.payload['id'] == 'node-acp',
        ),
        isTrue,
      );
      expect(replayHarness.service.savedProviders, hasLength(1));

      // 5. Remove provider cleans up local_providers.json
      await replayHarness.service.removeProvider('node-acp');
      expect(replayHarness.service.savedProviders, isEmpty);
    },
  );

  test(
    'PdaController routes kLocalPhoneNodeId locally without remote Hub connection',
    () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_ctrl_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final harness = FakeLocalEngineHarness(
        supportDir: tmp,
        processRunner:
            (exe, args, {workingDirectory, environment}) async =>
                ProcessResult(1, 0, 'hello-from-local-shell\n', ''),
      );

      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        localAcpdService: harness.service,
        autoReconnect: false,
      );
      addTearDown(() async {
        await harness.service.flushPersistedSessions();
        controller.dispose();
        harness.dispose();
      });
      await controller.init(autoConnect: false);

      expect(controller.isPaired, isFalse);
      expect(controller.isConnected, isFalse);
      expect(controller.isLocalNode(kLocalPhoneNodeId), isTrue);
      expect(controller.canUseLocalMode, isTrue);

      // Create local session with bypassPermissions + subscribe + snapshot
      final created = await controller.createRemoteSession(
        nodeId: kLocalPhoneNodeId,
        agentId: 'demo-acp',
        title: 'Offline Mobile Session',
        bypassPermissions: true,
      );
      expect(created.id, 'local-sess-1');
      expect(
        harness.sent.any(
          (e) =>
              e.type == HubMessageType.sessionCreate &&
              e.payload['bypassPermissions'] == true,
        ),
        isTrue,
      );
      await waitForListenable(
        controller,
        () => controller.mirrorFor(kLocalPhoneNodeId, 'local-sess-1') != null,
        reason: 'local session mirror did not hydrate after createRemoteSession',
      );
      expect(
        controller.mirrorFor(kLocalPhoneNodeId, 'local-sess-1'),
        isNotNull,
      );

      // Prompt send
      await controller.sendMessage(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-sess-1',
        rawInput: 'Summarize workspace',
      );
      expect(
        harness.sent.any(
          (e) =>
              e.type == HubMessageType.promptSend &&
              e.payload['prompt'] == 'Summarize workspace',
        ),
        isTrue,
      );

      // /compact
      await controller.sendMessage(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-sess-1',
        rawInput: '/compact keep key facts',
      );
      expect(
        harness.sent.any(
          (e) =>
              e.type == HubMessageType.sessionCompact &&
              e.payload['instructions'] == 'keep key facts',
        ),
        isTrue,
      );

      // Inline ! shell command executes locally and appends local_shell entry
      await controller.sendMessage(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-sess-1',
        rawInput: '!echo hello',
      );
      await waitForListenable(
        controller,
        () =>
            controller
                .mirrorFor(kLocalPhoneNodeId, 'local-sess-1')
                ?.entries
                .any((e) => e.type == 'local_shell') ??
            false,
        reason: 'local_shell entry was not appended to mirror',
      );
      final mirror = controller.mirrorFor(kLocalPhoneNodeId, 'local-sess-1')!;
      expect(
        mirror.entries.any(
          (e) =>
              e.type == 'local_shell' &&
              e.command == 'echo hello' &&
              e.stdout.contains('hello-from-local-shell'),
        ),
        isTrue,
      );

      // Approval decide routes locally without touching remote transport
      final err = controller.decideApproval(
        request: HubRemoteApprovalRequest(
          approvalId: 'appr-local-1',
          nodeId: kLocalPhoneNodeId,
          sessionId: 'local-sess-1',
          kind: 'permission',
          receivedAt: DateTime.utc(2026, 12, 20),
        ),
        outcome: HubApprovalOutcome.permissionSelected('allow_once'),
      );
      expect(err, isNull);
      expect(
        harness.sent.any(
          (e) =>
              e.type == HubMessageType.approvalDecide &&
              e.payload['approvalId'] == 'appr-local-1',
        ),
        isTrue,
      );

      // Session config set + turn cancel
      await controller.setSessionConfig(
        nodeId: kLocalPhoneNodeId,
        sessionId: 'local-sess-1',
        configId: 'model',
        value: 'demo-model',
      );
      expect(
        harness.sent.any(
          (e) =>
              e.type == HubMessageType.sessionConfigSet &&
              e.payload['configId'] == 'model',
        ),
        isTrue,
      );

      controller.cancelTurn(kLocalPhoneNodeId, 'local-sess-1');
      expect(
        harness.sent.any((e) => e.type == HubMessageType.promptCancel),
        isTrue,
      );
    },
  );

  testWidgets('LocalProvidersSheet renders providers and saves a new profile', (
    tester,
  ) async {
    final tmp = Directory.systemTemp.createTempSync('polyglot_sheet_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final harness = FakeLocalEngineHarness(supportDir: tmp);
    final controller = PdaController(
      settingsStore: MemoryPdaSettingsStore(),
      localAcpdService: harness.service,
      autoReconnect: false,
    );
    await controller.init(autoConnect: false);

    await tester.pumpWidget(
      _wrapScreen(
        Scaffold(body: LocalProvidersSheet(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Local Providers'), findsOneWidget);
    expect(find.text('Demo ACP'), findsOneWidget);

    // Open Add form, enter provider fields, and save.
    await tester.tap(find.byKey(const ValueKey<String>('toggle-add-provider-button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey<String>('local-provider-id-field')),
      'acme-cli',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('local-provider-name-field')),
      'Acme CLI',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('local-provider-command-field')),
      'node',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('local-provider-args-field')),
      'agent.mjs --acp',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('local-provider-env-field')),
      'CUSTOM_API_KEY=example0001',
    );

    final saveBtn = find.byKey(
      const ValueKey<String>('local-provider-save-button'),
    );
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(
      harness.sent.any(
        (e) =>
            e.type == LocalHubMessageType.providersUpsert &&
            e.payload['id'] == 'acme-cli' &&
            e.payload['command'] == 'node',
      ),
      isTrue,
    );
    expect(find.text('Saved provider "acme-cli".'), findsOneWidget);

    controller.dispose();
    harness.dispose();
  });

  testWidgets('PairingScreen Continue in Local Mode opens NodesSessionsScreen', (
    tester,
  ) async {
    final tmp = Directory.systemTemp.createTempSync('polyglot_localmode_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final harness = FakeLocalEngineHarness(supportDir: tmp);
    final controller = PdaController(
      settingsStore: MemoryPdaSettingsStore(),
      localAcpdService: harness.service,
      autoReconnect: false,
    );
    await controller.init(autoConnect: false);

    await tester.pumpWidget(PdaApp(controller: controller));
    await tester.pumpAndSettle();

    final localBtn = find.byKey(const ValueKey<String>('continue-local-mode-button'));
    expect(localBtn, findsOneWidget);
    expect(find.text('Continue in Local Mode'), findsOneWidget);

    await tester.ensureVisible(localBtn);
    await tester.tap(localBtn);
    await tester.pumpAndSettle();

    expect(controller.localOnlyMode, isTrue);
    expect(controller.isRoomMode, isTrue);
    expect(
      find.byKey(const ValueKey<String>('home-archipelago-scaffold')),
      findsOneWidget,
    );

    await tester.drag(
      find.byKey(const ValueKey<String>('home-top-arc-dial')),
      const Offset(0, 72),
    );
    await tester.pumpAndSettle();

    expect(controller.isStudioMode, isTrue);
    expect(
      find.byKey(const ValueKey<String>('home-omnibar-island')),
      findsOneWidget,
    );
    expect(find.text('Providers'), findsNothing);

    controller.dispose();
    harness.dispose();
  });

  testWidgets('NodesSessionsScreen renders Local Node and Settings diagnostics', (
    tester,
  ) async {
    final store = MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Test Phone',
        uiMode: PdaSettings.uiModeStudio,
      ),
    );
    final controller = PdaController(
      settingsStore: store,
      autoReconnect: false,
      enableLocalAcpd: false,
    );
    await controller.init(autoConnect: false);
    controller.setNodesForTesting(const <HubNodeInfo>[
      HubNodeInfo(
        nodeId: kLocalPhoneNodeId,
        name: kLocalPhoneNodeName,
        kind: 'local',
        platform: 'android',
        arch: 'aarch64',
        online: true,
      ),
    ]);

    await tester.pumpWidget(
      _wrapScreen(NodesSessionsScreen(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('home-top-arc-dial')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('home-omnibar-island')),
      findsOneWidget,
    );
    expect(find.text('FFI v1'), findsNothing);
    expect(find.textContaining('aarch64'), findsNothing);
    expect(find.text('Providers'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('home-top-arc-dial')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('home-buoy-settings')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('settings-local-providers-row')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(
      find.byKey(const ValueKey<String>('settings-local-providers-row')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings-local-terminal-row')),
      findsOneWidget,
    );

    final devRow = find.byKey(
      const ValueKey<String>('settings-developer-diagnostics-row'),
    );
    await tester.scrollUntilVisible(
      devRow,
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(devRow);
    await tester.pumpAndSettle();

    expect(find.text('On-Device Engine (Local)'), findsOneWidget);
    expect(find.textContaining('acpd-ffi:'), findsOneWidget);
    expect(find.textContaining('filesDir execve:'), findsOneWidget);

    controller.dispose();
  });
}
