import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_runtime_installer.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/sheets/local_providers_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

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

final class _FakeInstallerEngine {
  _FakeInstallerEngine({
    required this.supportDir,
    LocalProcessRunner? processRunner,
  }) {
    final runtimeDir = p.join(supportDir.path, 'runtime');
    final workspacesDir = p.join(supportDir.path, 'workspaces');
    service = LocalAcpdService(
      supportDirProvider: () async => supportDir,
      testEnvelopeSender: _onOutbound,
      testEngineEvents: _events.stream,
      initialLocalNode: const HubNodeInfo(
        nodeId: kLocalPhoneNodeId,
        name: kLocalPhoneNodeName,
        kind: 'local',
        platform: 'android',
        arch: 'aarch64',
        online: true,
      ),
      initialDiagnostics: LocalRuntimeDiagnostics(
        ffiLoaded: true,
        protocolVersion: 1,
        platform: 'android',
        arch: 'aarch64',
        runtimeDir: runtimeDir,
        workspacesDir: workspacesDir,
        execProbeState: LocalExecProbeState.passed,
        execProbeDetail: 'ELF execve() OK',
      ),
      processRunner: processRunner,
    );
  }

  final Directory supportDir;
  final List<HubEnvelope> sent = <HubEnvelope>[];
  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  late final LocalAcpdService service;

  void _onOutbound(HubEnvelope env) {
    sent.add(env);
    _events.add(<String, Object?>{
      'version': 1,
      'id': 'ack_${env.id}',
      'type': HubMessageType.ack,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'nodeId': kLocalPhoneNodeId,
      'correlationId': env.id,
      'payload': const <String, Object?>{'ok': true, 'detail': 'ok'},
    });
  }

  void dispose() {
    service.dispose();
    unawaited(_events.close());
  }
}

void main() {
  group('LocalRuntimeInstaller', () {
    test(
      'downloadAndInstallRuntime reports progress, verifies SHA-256, extracts archive, and cleans up temp file',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_rt_dl_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final archivePayload = utf8.encode('synthetic-runtime-tarball-payload');
        final expectedHash = sha256.convert(archivePayload).toString();
        final tarCalls = <String>[];

        final engine = _FakeInstallerEngine(
          supportDir: tmp,
          processRunner: (exe, args, {workingDirectory, environment}) async {
            tarCalls.add('$exe ${args.join(' ')}');
            final rtDir = workingDirectory!;
            for (final rel in const <String>[
              'bin/node',
              'bin/npm',
              'bin/busybox',
              'etc/tls/cert.pem',
              'etc/tls/openssl.cnf',
            ]) {
              File(p.join(rtDir, rel))
                ..createSync(recursive: true)
                ..writeAsStringSync('stub\n');
            }
            return ProcessResult(1, 0, '', '');
          },
        );
        addTearDown(engine.dispose);
        await engine.service.init();

        final observedBytes = <int>[];
        late LocalRuntimeInstaller installer;
        installer = LocalRuntimeInstaller(
          localAcpd: engine.service,
          downloader: (uri, destPath, {required onProgress}) async {
            expect(uri.toString(), 'https://downloads.example.com/rt.tar.gz');
            onProgress(0, archivePayload.length);
            onProgress(10, archivePayload.length);
            File(destPath).writeAsBytesSync(archivePayload, flush: true);
            onProgress(archivePayload.length, archivePayload.length);
          },
        );
        installer.addListener(() {
          observedBytes.add(installer.progress.receivedBytes);
        });
        addTearDown(installer.dispose);

        final status = await installer.downloadAndInstallRuntime(
          url: 'https://downloads.example.com/rt.tar.gz',
          expectedSha256: expectedHash,
        );

        expect(status.hasNode, isTrue);
        expect(status.hasNpm, isTrue);
        expect(status.hasBusybox, isTrue);
        expect(status.hasCerts, isTrue);
        expect(tarCalls, hasLength(1));
        expect(tarCalls.single, contains('-xzf'));
        expect(observedBytes, contains(10));
        expect(observedBytes, contains(archivePayload.length));
        expect(installer.progress.active, isFalse);
        expect(installer.progress.completed, isTrue);
        expect(installer.progress.error, isNull);
        expect(
          File(p.join(tmp.path, 'runtime-download.tar.gz.part')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'downloadAndInstallRuntime rejects SHA-256 mismatch and skips extraction',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_rt_sha_bad_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        var tarCalled = false;
        final engine = _FakeInstallerEngine(
          supportDir: tmp,
          processRunner: (exe, args, {workingDirectory, environment}) async {
            tarCalled = true;
            return ProcessResult(1, 0, '', '');
          },
        );
        addTearDown(engine.dispose);
        await engine.service.init();

        final installer = LocalRuntimeInstaller(
          localAcpd: engine.service,
          downloader: (uri, destPath, {required onProgress}) async {
            File(destPath).writeAsBytesSync(utf8.encode('corrupted'), flush: true);
            onProgress(9, 9);
          },
        );
        addTearDown(installer.dispose);

        await expectLater(
          installer.downloadAndInstallRuntime(
            url: 'https://downloads.example.com/rt.tar.gz',
            expectedSha256:
                '0000000000000000000000000000000000000000000000000000000000000000',
          ),
          throwsA(isA<StateError>()),
        );

        expect(tarCalled, isFalse);
        expect(installer.progress.active, isFalse);
        expect(installer.progress.completed, isFalse);
        expect(installer.progress.error, contains('SHA-256 mismatch'));
        expect(
          File(p.join(tmp.path, 'runtime-download.tar.gz.part')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'installCatalogAgent runs npm with --omit=optional & registry, writes LF wrapper shim, and upserts provider',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_npm_cat_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final engine = _FakeInstallerEngine(supportDir: tmp);
        addTearDown(engine.dispose);
        await engine.service.init();

        final rtDir = engine.service.runtimeDir;
        File(p.join(rtDir, 'bin', 'node'))
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/system/bin/sh\n');
        File(p.join(rtDir, 'bin', 'npm'))
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/system/bin/sh\n');
        engine.service.refreshRuntimeStatus();

        // Seed an existing saved env key so we verify preservation on reinstall.
        await engine.service.upsertProvider(
          id: 'gemini',
          name: 'Gemini CLI',
          providerKind: 'custom',
          command: 'gemini',
          args: const <String>['--experimental-acp'],
          env: const <String, String>{'CUSTOM_FLAG': 'keep-me'},
        );

        String? invokedExe;
        List<String>? invokedArgs;
        Map<String, String>? invokedEnv;
        final installer = LocalRuntimeInstaller(
          localAcpd: engine.service,
          chmodRunner: (exe, args, {workingDirectory, environment}) async =>
              ProcessResult(1, 0, '', ''),
          streamingProcessRunner:
              (
                exe,
                args, {
                workingDirectory,
                environment,
                required onOutputLine,
              }) async {
                invokedExe = exe;
                invokedArgs = args;
                invokedEnv = environment;
                for (var i = 0; i < 95; i++) {
                  onOutputLine('npm progress line $i');
                }
                return 0;
              },
        );
        addTearDown(installer.dispose);

        final geminiItem = kLocalAgentCatalog.firstWhere(
          (item) => item.id == 'gemini',
        );
        await installer.installCatalogAgent(
          geminiItem,
          npmRegistry: kNpmMirrorCnRegistry,
          apiKey: 'example0001',
        );

        expect(invokedExe, p.join(rtDir, 'bin', 'npm'));
        expect(
          invokedArgs,
          containsAllInOrder(<String>[
            'install',
            '-g',
            '--no-audit',
            '--no-fund',
            '--omit=optional',
            '--registry=$kNpmMirrorCnRegistry',
            '@google/gemini-cli',
          ]),
        );
        expect(invokedEnv?['TERMUX_VERSION'], '0.118.0-polyglot');
        expect(
          installer.progress.logLines.length,
          lessThanOrEqualTo(LocalInstallProgress.maxLogLines),
        );
        expect(installer.progress.completed, isTrue);

        final shimFile = File(p.join(rtDir, 'bin', 'gemini'));
        expect(shimFile.existsSync(), isTrue);
        final shimText = shimFile.readAsStringSync();
        expect(shimText.contains('\r'), isFalse);
        expect(shimText, startsWith('#!/system/bin/sh\n'));
        expect(shimText, contains('export TERMUX_VERSION="0.118.0-polyglot"'));
        expect(
          shimText,
          contains('exec "\$DIR/bin/node.bin" "\$DIR/npm-global/bin/gemini" "\$@"'),
        );

        final lastUpsert = engine.sent.lastWhere(
          (e) => e.type == LocalHubMessageType.providersUpsert,
        );
        expect(lastUpsert.payload['id'], 'gemini');
        expect(lastUpsert.payload['command'], 'gemini');
        expect(lastUpsert.payload['args'], const <String>['--experimental-acp']);
        final sentEnv = lastUpsert.payload['env']! as Map<String, Object?>;
        expect(sentEnv['TERMUX_VERSION'], '0.118.0-polyglot');
        expect(sentEnv['GEMINI_API_KEY'], 'example0001');
        expect(sentEnv['CUSTOM_FLAG'], 'keep-me');
        expect(installer.isCatalogAgentInstalled(geminiItem), isTrue);
      },
    );

    test(
      'installCatalogAgent throws clear StateError when runtime node/npm is missing',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_npm_missing_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final engine = _FakeInstallerEngine(supportDir: tmp);
        addTearDown(engine.dispose);
        await engine.service.init();

        final installer = LocalRuntimeInstaller(localAcpd: engine.service);
        addTearDown(installer.dispose);

        final nodeAgent = kLocalAgentCatalog.firstWhere(
          (item) => item.requiresNodeRuntime,
        );
        await expectLater(
          installer.installCatalogAgent(nodeAgent),
          throwsA(isA<StateError>()),
        );
      },
    );
  });

  group('PdaSessionMirrorStore stale Streaming settle', () {
    test(
      'syncHeadersFromInventory settles open streaming entries when session is idle or error',
      () {
        final store = PdaSessionMirrorStore();
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 's-idle',
              'seq': 1,
              'header': <String, Object?>{
                'id': 's-idle',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Local Chat',
                'agentId': 'gemini',
                'status': 'idle',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'm1',
                  'type': kWireAssistantMessage,
                  'text': 'Finished reply',
                  'isStreaming': true,
                  'timestamp': '2026-12-20T12:00:00Z',
                },
              ],
            },
          ),
        );

        expect(
          store.mirrorFor(kLocalPhoneNodeId, 's-idle')!.entries.single.isStreaming,
          isTrue,
        );

        // Even though header status was already 'idle', inventory sync settles
        // lingering isStreaming entries.
        store.syncHeadersFromInventory(kLocalPhoneNodeId, const <HubRemoteSession>[
          HubRemoteSession(
            id: 's-idle',
            nodeId: kLocalPhoneNodeId,
            title: 'Local Chat',
            agentId: 'gemini',
            status: 'idle',
          ),
        ]);

        expect(
          store.mirrorFor(kLocalPhoneNodeId, 's-idle')!.entries.single.isStreaming,
          isFalse,
        );
      },
    );

    test(
      'entry_append settles prior streaming non-tool entries while leaving tool calls active',
      () {
        final store = PdaSessionMirrorStore();
        store.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 's-append',
              'seq': 1,
              'entries': <Object?>[
                <String, Object?>{
                  'id': 't1',
                  'type': 'thought',
                  'text': 'Thinking...',
                  'isStreaming': true,
                  'timestamp': '2026-12-20T12:00:00Z',
                },
                <String, Object?>{
                  'id': 'tc1',
                  'type': 'tool_call',
                  'toolCallId': 'call_1',
                  'title': 'Read file',
                  'status': 'in_progress',
                  'isStreaming': true,
                  'timestamp': '2026-12-20T12:00:01Z',
                },
                <String, Object?>{
                  'id': 'm1',
                  'type': 'assistant',
                  'text': 'Drafting...',
                  'isStreaming': true,
                  'timestamp': '2026-12-20T12:00:02Z',
                },
              ],
            },
          ),
        );

        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'nodeId': kLocalPhoneNodeId,
              'sessionId': 's-append',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'm2',
                    'type': kWireAssistantMessage,
                    'text': 'Final answer',
                    'isStreaming': true,
                    'timestamp': '2026-12-20T12:00:03Z',
                  },
                },
              ],
            },
          ),
        );

        final entries =
            store.mirrorFor(kLocalPhoneNodeId, 's-append')!.entries;
        expect(entries, hasLength(4));
        expect(entries[0].isStreaming, isFalse); // thought settled
        expect(entries[1].isStreaming, isTrue); // tool_call untouched
        expect(entries[2].isStreaming, isFalse); // assistant settled
        expect(entries[3].isStreaming, isTrue); // newly appended entry active
      },
    );
  });

  testWidgets(
    'LocalProvidersSheet renders Download Runtime and One-Click Agent Catalog controls',
    (tester) async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_ui_cat_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      Directory(p.join(tmp.path, 'runtime')).createSync(recursive: true);
      final engine = _FakeInstallerEngine(
        supportDir: tmp,
        processRunner: (exe, args, {workingDirectory, environment}) async {
          final rtDir = workingDirectory!;
          for (final rel in const <String>[
            'bin/node',
            'bin/npm',
            'bin/busybox',
            'etc/tls/cert.pem',
          ]) {
            File(p.join(rtDir, rel))
              ..createSync(recursive: true)
              ..writeAsStringSync('stub\n');
          }
          return ProcessResult(1, 0, '', '');
        },
      );

      final installedPackages = <String>[];
      final installer = LocalRuntimeInstaller(
        localAcpd: engine.service,
        chmodRunner: (exe, args, {workingDirectory, environment}) async =>
            ProcessResult(1, 0, '', ''),
        downloader: (uri, destPath, {required onProgress}) async {
          File(destPath).writeAsBytesSync(const <int>[1, 2, 3, 4], flush: true);
          onProgress(4, 4);
        },
        streamingProcessRunner:
            (
              exe,
              args, {
              workingDirectory,
              environment,
              required onOutputLine,
            }) async {
              installedPackages.add(args.join(' '));
              onOutputLine('added 1 package in 2s');
              return 0;
            },
      );

      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        localAcpdService: engine.service,
        localRuntimeInstaller: installer,
        autoReconnect: false,
      );
      await controller.init(autoConnect: false);

      await tester.pumpWidget(
        _wrapScreen(Scaffold(body: LocalProvidersSheet(controller: controller))),
      );
      await tester.pumpAndSettle();

      // Sandbox Runtime controls + badges
      expect(find.text('Sandbox Runtime'), findsOneWidget);
      expect(find.text('node'), findsOneWidget);
      expect(find.text('npm'), findsOneWidget);
      expect(find.text('busybox'), findsOneWidget);
      expect(find.text('tls certs'), findsOneWidget);
      expect(find.text('Download Runtime'), findsOneWidget);

      // Expandable mirror URL pre-filled with default URL
      await tester.tap(
        find.byKey(const ValueKey<String>('toggle-runtime-url-button')),
      );
      await tester.pumpAndSettle();
      final urlField = tester.widget<TextField>(
        find.byKey(const ValueKey<String>('runtime-mirror-url-field')),
      );
      expect(urlField.controller?.text, kDefaultAndroidRuntimeUrl);

      // Available to Install catalog visible: AGY is natively enabled even before Node runtime
      expect(find.text('Available to Install'), findsOneWidget);
      expect(find.text('Antigravity (AGY)'), findsOneWidget);
      expect(find.text('npm Official'), findsOneWidget);
      expect(find.text('npmmirror CN'), findsOneWidget);
      expect(find.text('Gemini CLI'), findsOneWidget);
      expect(find.text('Claude Agent ACP'), findsOneWidget);
      expect(
        find.text(
          'Antigravity (AGY) installs natively; Node ACP agents require Sandbox Runtime above.',
        ),
        findsOneWidget,
      );
      final agyBtnBeforeRuntime = tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('install-agent-agy')),
      );
      expect(agyBtnBeforeRuntime.onPressed, isNotNull);

      // Tap Download Runtime -> extracts fake runtime and enables Node agent installs
      await tester.tap(
        find.byKey(const ValueKey<String>('download-runtime-button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Re-download'), findsOneWidget);
      expect(
        find.text(
          'Antigravity (AGY) installs natively; Node ACP agents require Sandbox Runtime above.',
        ),
        findsNothing,
      );

      // Switch to npmmirror CN and install Gemini CLI
      final cnPill = find.byKey(const ValueKey<String>('registry-cn-pill'));
      await tester.ensureVisible(cnPill);
      await tester.tap(cnPill);
      await tester.pumpAndSettle();

      final geminiInstallBtn = find.byKey(
        const ValueKey<String>('install-agent-gemini'),
      );
      await tester.ensureVisible(geminiInstallBtn);
      await tester.tap(geminiInstallBtn);
      await tester.pumpAndSettle();

      expect(installedPackages, hasLength(1));
      expect(installedPackages.single, contains('--registry=$kNpmMirrorCnRegistry'));
      expect(installedPackages.single, contains('@google/gemini-cli'));
      expect(
        find.byKey(const ValueKey<String>('local-install-log-box')),
        findsOneWidget,
      );
      expect(find.textContaining('added 1 package in 2s'), findsOneWidget);

      controller.dispose();
      installer.dispose();
      engine.dispose();
    },
  );

  group('Native Android ARM64 AGY manifest installer', () {
    test(
      'installs Antigravity (AGY) without Node runtime, verifies SHA-512, and registers providerKind antigravity',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_agy_native_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final engine = _FakeInstallerEngine(supportDir: tmp);
        addTearDown(engine.dispose);
        await engine.service.init();

        final payload = <int>[0x1f, 0x8b, 0x08, 0x00, 0x41, 0x47, 0x59];
        final expectedSha512 = sha512.convert(payload).toString();
        final tarInvocations = <String>[];

        final installer = LocalRuntimeInstaller(
          localAcpd: engine.service,
          chmodRunner: (exe, args, {workingDirectory, environment}) async =>
              ProcessResult(1, 0, '', ''),
          manifestFetcher: (uri) async {
            expect(uri.toString(), kAntigravityAndroidManifestUrl);
            return <String, Object?>{
              'version': '1.6.1',
              'url': 'https://example.com/cli_android_arm64.tar.gz',
              'sha512': expectedSha512,
            };
          },
          downloader: (uri, destPath, {required onProgress}) async {
            expect(uri.toString(), 'https://example.com/cli_android_arm64.tar.gz');
            File(destPath).writeAsBytesSync(payload, flush: true);
            onProgress(payload.length, payload.length);
          },
          streamingProcessRunner:
              (
                exe,
                args, {
                workingDirectory,
                environment,
                required onOutputLine,
              }) async {
                tarInvocations.add('$exe ${args.join(' ')}');
                File(p.join(workingDirectory!, 'antigravity'))
                  ..createSync(recursive: true)
                  ..writeAsBytesSync(const <int>[0x7f, 0x45, 0x4c, 0x46]);
                return 0;
              },
        );
        addTearDown(installer.dispose);

        final agyItem = kLocalAgentCatalog.firstWhere((e) => e.id == 'agy');
        expect(agyItem.requiresNodeRuntime, isFalse);
        await installer.installCatalogAgent(agyItem);

        expect(tarInvocations, hasLength(1));
        expect(tarInvocations.single, contains('antigravity'));
        expect(
          File(p.join(engine.service.runtimeDir, 'bin', 'agy')).existsSync(),
          isTrue,
        );
        expect(installer.isCatalogAgentInstalled(agyItem), isTrue);
        expect(installer.progress.completed, isTrue);

        final upsertEnv = engine.sent.lastWhere(
          (e) => e.type == LocalHubMessageType.providersUpsert,
        );
        expect(upsertEnv.payload['id'], 'agy');
        expect(upsertEnv.payload['providerKind'], 'antigravity');
        expect(upsertEnv.payload['command'], 'agy');
        expect(upsertEnv.payload['args'], const <String>['acp']);
      },
    );

    test(
      'rejects Antigravity (AGY) install on SHA-512 mismatch and cleans up temp file',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_agy_badsha_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final engine = _FakeInstallerEngine(supportDir: tmp);
        addTearDown(engine.dispose);
        await engine.service.init();

        var tarRan = false;
        final installer = LocalRuntimeInstaller(
          localAcpd: engine.service,
          manifestFetcher: (_) async => <String, Object?>{
            'version': '1.6.1',
            'url': 'https://example.com/cli_android_arm64.tar.gz',
            'sha512': '0' * 128,
          },
          downloader: (uri, destPath, {required onProgress}) async {
            File(destPath).writeAsBytesSync(const <int>[1, 2, 3], flush: true);
            onProgress(3, 3);
          },
          streamingProcessRunner:
              (
                exe,
                args, {
                workingDirectory,
                environment,
                required onOutputLine,
              }) async {
                tarRan = true;
                return 0;
              },
        );
        addTearDown(installer.dispose);

        final agyItem = kLocalAgentCatalog.firstWhere((e) => e.id == 'agy');
        await expectLater(
          installer.installCatalogAgent(agyItem),
          throwsA(isA<StateError>()),
        );
        expect(tarRan, isFalse);
        expect(installer.progress.error, contains('SHA-512 mismatch'));
        expect(
          File(p.join(tmp.path, 'agy-download.tar.gz.part')).existsSync(),
          isFalse,
        );
      },
    );
  });
}
