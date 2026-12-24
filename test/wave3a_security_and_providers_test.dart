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
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/mcp_http_security.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_secret_store.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/sheets/local_providers_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapSheet(Widget child) => PolyglotWindowScope(
  isWindowFocused: true,
  glowEnabled: false,
  fileIconThemeId: 'catppuccin',
  accentId: 'anthropic',
  child: MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'anthropic',
    ),
    home: Scaffold(body: child),
  ),
);

final class _MinimalMcpDelegate implements PdaMcpDelegate {
  @override
  String get appVersion => '0.1.0-test';

  @override
  bool get isHubConnected => false;

  @override
  String get localDeviceName => 'Test PDA';

  @override
  String get localWorkspacesDir => '/tmp/workspaces';

  @override
  bool showChainOfThought = true;

  @override
  String uiMode = 'room';

  @override
  bool showChainOfThoughtForSession(String? sessionId) => showChainOfThought;

  @override
  List<HubNodeInfo> get allNodes => const <HubNodeInfo>[];

  @override
  HubNodeInfo? get localNode => null;

  @override
  Map<String, LocalSessionRecord> get localSessionRecords =>
      const <String, LocalSessionRecord>{};

  @override
  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) => null;

  @override
  List<Map<String, Object?>> planFor(String nodeId, String sessionId) =>
      const <Map<String, Object?>>[];

  @override
  void updateLocalPlan(String sessionId, List<Map<String, Object?>> steps) {}

  @override
  Future<void> addLocalProject({required String rootPath, String? name}) async {}

  @override
  Future<HubRemoteSession> createSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    bool bypassPermissions = false,
  }) async => HubRemoteSession(
    id: 'sess_example0001',
    nodeId: nodeId,
    title: title ?? 'Test',
    agentId: agentId ?? 'agy',
    status: 'idle',
    workspacePath: workspacePath ?? localWorkspacesDir,
    projectId: projectId,
  );

  @override
  Future<void> deleteLocalSession(String sessionId) async {}

  @override
  Future<void> updateLocalSessionMetadata({
    required String sessionId,
    String? title,
    bool? pinned,
  }) async {}

  @override
  Future<void> setShowChainOfThought(bool visible) async {
    showChainOfThought = visible;
  }

  @override
  Future<void> setSessionShowChainOfThought(
    String sessionId,
    bool visible,
  ) async {}

  @override
  Future<void> clearSessionShowChainOfThought(String sessionId) async {}

  @override
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool? showCot,
    bool force = false,
  }) async {
    uiMode = mode;
    return <String, Object?>{
      'ok': true,
      'applied': true,
      'currentMode': mode,
      'showCot': showCot ?? (mode == 'studio'),
    };
  }

  @override
  Future<void> sendLocalPrompt({
    required String sessionId,
    required String prompt,
  }) async {}

  @override
  Future<String?> waitForLocalTurnCompletion({
    required String sessionId,
    required Duration timeout,
  }) async => null;

  @override
  Future<PdaMcpToolResult> callRemoteMcpTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    List<String> delegationChain = const <String>[],
  }) async => PdaMcpToolResult.ok(const <String, Object?>{'ok': true});

  @override
  Future<RemoteSessionEntriesPage?> fetchRemoteEntriesFallback({
    required String nodeId,
    required String sessionId,
    int limit = 80,
  }) async => null;
}

final class _FakeLocalEngine {
  _FakeLocalEngine({
    required Directory supportDir,
    PdaSecretCipher? secretCipher,
    HubNodeInfo? initialNode,
    LocalProcessRunner? processRunner,
  }) {
    service = LocalAcpdService(
      supportDirProvider: () async => supportDir,
      nativeLibDirProvider: () async => '',
      secretCipher: secretCipher,
      processRunner: processRunner,
      testEnvelopeSender: _onOutbound,
      testEngineEvents: _events.stream,
      initialLocalNode:
          initialNode ??
          const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
          ),
      initialDiagnostics: LocalRuntimeDiagnostics(
        ffiLoaded: true,
        runtimeDir: p.join(supportDir.path, 'runtime'),
        workspacesDir: p.join(supportDir.path, 'workspaces'),
      ),
    );
  }

  late final LocalAcpdService service;
  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  final List<HubEnvelope> sent = <HubEnvelope>[];

  bool _onOutbound(HubEnvelope env) {
    sent.add(env);
    if (env.type == LocalHubMessageType.providersUpsert ||
        env.type == LocalHubMessageType.providersRemove) {
      scheduleMicrotask(() {
        _events.add(<String, Object?>{
          'version': 1,
          'id': 'ack_${env.id}',
          'type': HubMessageType.ack,
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'correlationId': env.id,
          'payload': <String, Object?>{'ok': true},
        });
      });
    }
    return true;
  }

  void dispose() {
    unawaited(_events.close());
    service.dispose();
  }
}

void main() {
  group('1. WorkspacePathGuard & PdaRelayHostBridge symlink boundary', () {
    test(
      'blocks symlink escapes (existing & non-existent targets) while allowing valid workspace paths',
      () {
        final rootTmp = Directory.systemTemp.createTempSync('polyglot_w3a_sym_');
        addTearDown(() => rootTmp.deleteSync(recursive: true));

        final wsDir = Directory(p.join(rootTmp.path, 'workspace'))
          ..createSync(recursive: true);
        final nestedDir = Directory(p.join(wsDir.path, 'sub'))
          ..createSync(recursive: true);
        final allowedFile = File(p.join(nestedDir.path, 'notes.txt'))
          ..writeAsStringSync('hello');

        final outsideDir = Directory(p.join(rootTmp.path, 'outside'))
          ..createSync(recursive: true);
        final outsideSecret = File(p.join(outsideDir.path, 'secret.txt'))
          ..writeAsStringSync('top-secret-example0001');

        // Directory symlink/junction inside workspace pointing outside.
        final dirLinkPath = p.join(wsDir.path, 'escape_dir');
        Link(dirLinkPath).createSync(outsideDir.path);

        // File symlink inside workspace pointing outside (best-effort on
        // Windows hosts where unprivileged file symlinks may be restricted).
        final fileLinkPath = p.join(wsDir.path, 'escape_file.txt');
        var createdFileSymlink = false;
        try {
          Link(fileLinkPath).createSync(outsideSecret.path);
          createdFileSymlink = true;
        } on FileSystemException {
          createdFileSymlink = false;
        }

        // Valid existing nested file is allowed.
        final okExisting = WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[wsDir.path],
          rawPath: p.join('sub', 'notes.txt'),
        );
        expect(okExisting, isNotNull);
        expect(
          p.equals(
            okExisting!,
            File(allowedFile.path).resolveSymbolicLinksSync(),
          ),
          isTrue,
        );

        // Valid non-existent nested target inside workspace is allowed.
        final okNew = WorkspacePathGuard.resolveSafePath(
          allowedRoots: <String>[wsDir.path],
          rawPath: p.join('sub', 'brand_new_dir', 'fresh.txt'),
        );
        expect(okNew, isNotNull);
        expect(
          p.isWithin(wsDir.resolveSymbolicLinksSync(), okNew!),
          isTrue,
        );

        // Lexical traversal and null-byte injection are blocked.
        expect(
          WorkspacePathGuard.resolveSafePath(
            allowedRoots: <String>[wsDir.path],
            rawPath: p.join('..', 'outside', 'secret.txt'),
          ),
          isNull,
        );
        expect(
          WorkspacePathGuard.resolveSafePath(
            allowedRoots: <String>[wsDir.path],
            rawPath: 'sub/notes.txt\u0000.md',
          ),
          isNull,
        );

        // Existing file accessed through symlinked directory is blocked.
        expect(
          WorkspacePathGuard.resolveSafePath(
            allowedRoots: <String>[wsDir.path],
            rawPath: p.join('escape_dir', 'secret.txt'),
          ),
          isNull,
        );

        // Non-existent new file created through symlinked directory is blocked.
        expect(
          WorkspacePathGuard.resolveSafePath(
            allowedRoots: <String>[wsDir.path],
            rawPath: p.join('escape_dir', 'deep', 'new_escape.txt'),
          ),
          isNull,
        );

        // Direct file symlink escape is blocked whenever OS allows creating it.
        if (createdFileSymlink) {
          expect(
            WorkspacePathGuard.resolveSafePath(
              allowedRoots: <String>[wsDir.path],
              rawPath: 'escape_file.txt',
            ),
            isNull,
          );
        }

        // Also verify PdaRelayHostBridge delegates directly to the guard.
        final engine = _FakeLocalEngine(supportDir: rootTmp);
        addTearDown(engine.dispose);
        final mcpServer = PdaMcpServer(delegate: _MinimalMcpDelegate());
        addTearDown(mcpServer.close);
        final bridge = PdaRelayHostBridge(
          getLocalAcpd: () => engine.service,
          getMcpServer: () => mcpServer,
          isConnected: () => false,
          isRegisteredAsNode: () => false,
          isShareEnabled: () => false,
          getLocalNodeId: () => kLocalPhoneNodeId,
          getLocalDeviceName: () => kLocalPhoneNodeName,
          getAppVersion: () => '0.1.0-test',
          isPhoneUseExposed: () => false,
          sendEnvelope: (_) {},
          sendCorrelatedRpc:
              (
                _, {
                Duration timeout = const Duration(seconds: 5),
                required String timeoutMessage,
              }) async => const <String, Object?>{'ok': true},
          markRegisteredAsNode: () {},
          listLocalSkills: ({String? workspacePath}) async =>
              const <HubRemoteSkillSummary>[],
          availableCommandsForLocal: ({String? agentId}) =>
              const <HubRemoteCommandSummary>[],
          onStateChanged: () {},
        );
        final engineWs = Directory(p.join(rootTmp.path, 'workspaces'))
          ..createSync(recursive: true);
        Link(p.join(engineWs.path, 'link_out')).createSync(outsideDir.path);

        expect(
          bridge.resolveSafeWorkspacePathForTesting(
            localAcpd: engine.service,
            rawPath: p.join('link_out', 'secret.txt'),
          ),
          isNull,
        );
        expect(
          bridge.resolveSafeWorkspacePathForTesting(
            localAcpd: engine.service,
            rawPath: p.join('inner', 'new_doc.md'),
          ),
          isNotNull,
        );
      },
    );
  });

  group('2. Secret encryption, transparent migration & corrupt settings backup', () {
    test('encrypts Relay token on disk and decrypts transparently on load', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_sec_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final cipher = InMemoryTestSecretCipher();
      final store = FilePdaSettingsStore(
        directoryProvider: () async => tmp,
        secretCipher: cipher,
      );
      const token = 'example0001-relay-bearer-secret';
      await store.save(
        const PdaSettings(
          serverUrl: 'https://hub.example.com',
          token: token,
          deviceId: 'dev_example0001',
        ),
      );

      final rawDisk = File(p.join(tmp.path, 'pda_settings.json')).readAsStringSync();
      expect(rawDisk, contains(kSecretPayloadPrefix));
      expect(rawDisk, isNot(contains(token)));

      final loaded = await store.load();
      expect(loaded.token, token);
      expect(loaded.serverUrl, 'https://hub.example.com');
    });

    test('transparently migrates legacy plaintext token on first load', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_mig_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      const legacyToken = 'legacy-plain-token-example0001';
      final settingsFile = File(p.join(tmp.path, 'pda_settings.json'));
      settingsFile.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'serverUrl': 'https://hub.example.com',
          'token': legacyToken,
          'deviceId': 'dev_legacy',
        }),
      );

      final store = FilePdaSettingsStore(
        directoryProvider: () async => tmp,
        secretCipher: InMemoryTestSecretCipher(),
      );
      final loaded = await store.load();
      expect(loaded.token, legacyToken);

      final migratedDisk = settingsFile.readAsStringSync();
      expect(migratedDisk, contains(kSecretPayloadPrefix));
      expect(migratedDisk, isNot(contains(legacyToken)));

      // Second load continues to return exact decrypted token.
      final reloaded = await store.load();
      expect(reloaded.token, legacyToken);
    });

    test('backs up corrupt pda_settings.json before returning defaults', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_corrupt_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      const corruptPayload = '{not-valid-json:::';
      final settingsFile = File(p.join(tmp.path, 'pda_settings.json'))
        ..writeAsStringSync(corruptPayload);

      final store = FilePdaSettingsStore(
        directoryProvider: () async => tmp,
        secretCipher: InMemoryTestSecretCipher(),
      );
      final loaded = await store.load();
      expect(loaded.serverUrl, isEmpty);
      expect(loaded.token, isEmpty);

      final backups = tmp
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('pda_settings.json.corrupt.'))
          .toList();
      expect(backups, hasLength(1));
      expect(backups.single.readAsStringSync(), corruptPayload);
      expect(settingsFile.existsSync(), isTrue);
    });

    test('encrypts sensitive env keys in local_providers.json and migrates legacy plaintext', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_prov_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final cipher = InMemoryTestSecretCipher();
      const apiKey = 'example0001-gemini-api-key';

      final engine1 = _FakeLocalEngine(supportDir: tmp, secretCipher: cipher);
      addTearDown(engine1.dispose);
      await engine1.service.init();
      await engine1.service.upsertProvider(
        id: 'agy',
        name: 'Antigravity (AGY)',
        providerKind: 'antigravity',
        command: 'agy',
        args: const <String>['acp'],
        env: const <String, String>{
          'GEMINI_API_KEY': apiKey,
          'POLYGLOT_LOG_LEVEL': 'info',
        },
        persist: true,
      );

      final providersFile = File(p.join(tmp.path, 'local_providers.json'));
      final rawDisk = providersFile.readAsStringSync();
      expect(rawDisk, contains(kSecretPayloadPrefix));
      expect(rawDisk, isNot(contains(apiKey)));
      expect(rawDisk, contains('POLYGLOT_LOG_LEVEL'));
      expect(rawDisk, contains('info'));

      // Reload into fresh LocalAcpdService -> plaintext decrypted in memory.
      final engine2 = _FakeLocalEngine(supportDir: tmp, secretCipher: cipher);
      addTearDown(engine2.dispose);
      await engine2.service.init();
      expect(engine2.service.savedProviders, hasLength(1));
      expect(engine2.service.savedProviders.single.env['GEMINI_API_KEY'], apiKey);
      expect(engine2.service.savedProviders.single.env['POLYGLOT_LOG_LEVEL'], 'info');

      // Now overwrite disk with legacy plaintext and verify automatic migration.
      const legacyKey = 'example0001-legacy-anthropic-key';
      providersFile.writeAsStringSync(
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'id': 'claude',
            'name': 'Claude Agent ACP',
            'providerKind': 'custom',
            'command': 'claude-agent-acp',
            'args': const <String>[],
            'env': const <String, String>{'ANTHROPIC_API_KEY': legacyKey},
          },
        ]),
      );

      final engine3 = _FakeLocalEngine(supportDir: tmp, secretCipher: cipher);
      addTearDown(engine3.dispose);
      await engine3.service.init();
      expect(engine3.service.savedProviders.single.env['ANTHROPIC_API_KEY'], legacyKey);
      final migratedDisk = providersFile.readAsStringSync();
      expect(migratedDisk, contains(kSecretPayloadPrefix));
      expect(migratedDisk, isNot(contains(legacyKey)));
    });
  });

  group('3. Loopback MCP HTTP hardening', () {
    late PdaMcpServer server;
    late HttpClient client;
    HttpOverrides? savedOverrides;

    setUp(() async {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = PdaMcpServer(
        delegate: _MinimalMcpDelegate(),
        maxBodyBytes: 256,
      );
      await server.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.close();
      HttpOverrides.global = savedOverrides;
    });

    Future<({int statusCode, String body})> sendPost({
      String? hostOverride,
      String? originHeader,
      required String body,
      bool chunked = false,
    }) async {
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.port}/mcp'),
      );
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${server.authTokenForTesting}',
      );
      req.headers.contentType = ContentType.json;
      if (hostOverride != null) {
        req.headers.set(HttpHeaders.hostHeader, hostOverride);
      }
      if (originHeader != null) {
        req.headers.set('origin', originHeader);
      }
      final bytes = utf8.encode(body);
      if (chunked) {
        req.headers.chunkedTransferEncoding = true;
        req.contentLength = -1;
      } else {
        req.contentLength = bytes.length;
      }
      req.add(bytes);
      final resp = await req.close();
      final text = await utf8.decoder.bind(resp).join();
      return (statusCode: resp.statusCode, body: text);
    }

    test('rejects non-loopback Host and cross-origin Origin with 403', () async {
      final initPayload = jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': const <String, Object?>{},
      });

      final evilHost = await sendPost(
        hostOverride: 'attacker.example',
        body: initPayload,
      );
      expect(evilHost.statusCode, HttpStatus.forbidden);
      expect(evilHost.body, contains('Host'));

      final evilOrigin = await sendPost(
        originHeader: 'https://evil.example',
        body: initPayload,
      );
      expect(evilOrigin.statusCode, HttpStatus.forbidden);
      expect(evilOrigin.body, contains('Origin'));
    });

    test('allows loopback Host with loopback Origin or omitted Origin', () async {
      final initPayload = jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'initialize',
        'params': const <String, Object?>{},
      });

      final withOrigin = await sendPost(
        hostOverride: '127.0.0.1:${server.port}',
        originHeader: 'http://localhost:3000',
        body: initPayload,
      );
      expect(withOrigin.statusCode, HttpStatus.ok);

      final withoutOrigin = await sendPost(
        hostOverride: 'localhost:${server.port}',
        body: initPayload,
      );
      expect(withoutOrigin.statusCode, HttpStatus.ok);

      expect(isAllowedLoopbackHostHeader('[::1]:8080'), isTrue);
      expect(isAllowedLoopbackHostHeader('::1'), isTrue);
      expect(isAllowedLoopbackHostHeader('127.0.0.1.attacker.example'), isFalse);
      expect(isAllowedLoopbackOriginHeader('http://[::1]:3000'), isTrue);
      expect(isAllowedLoopbackOriginHeader('null'), isFalse);
    });

    test('rejects oversized POST body (known length & chunked) with 413', () async {
      final oversized = jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'initialize',
        'params': <String, Object?>{'pad': 'x' * 512},
      });

      final knownLength = await sendPost(body: oversized, chunked: false);
      expect(knownLength.statusCode, HttpStatus.requestEntityTooLarge);
      expect(knownLength.body, contains('Payload too large'));

      final chunked = await sendPost(body: oversized, chunked: true);
      expect(chunked.statusCode, HttpStatus.requestEntityTooLarge);
      expect(chunked.body, contains('Payload too large'));
    });
  });

  group('4. Runtime installer HTTPS & SHA-256 guard', () {
    HttpOverrides? savedOverrides;

    setUp(() {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
    });

    tearDown(() {
      HttpOverrides.global = savedOverrides;
    });

    test('rejects plaintext remote http:// download URL', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_http_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final engine = _FakeLocalEngine(supportDir: tmp);
      addTearDown(engine.dispose);
      await engine.service.init();

      final installer = LocalRuntimeInstaller(localAcpd: engine.service);
      addTearDown(installer.dispose);

      await expectLater(
        () => installer.downloadAndInstallRuntime(
          url: 'http://example.com/runtime.tar.gz',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message.toString(),
            'message',
            contains('https://'),
          ),
        ),
      );
    });

    test(
      'aborts before extraction on SHA-256 mismatch and succeeds when checksum matches loopback server',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_sha_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final archiveBytes = utf8.encode('synthetic-runtime-archive-example0001');
        final expectedHash = sha256.convert(archiveBytes).toString();

        final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => httpServer.close(force: true));
        httpServer.listen((req) {
          req.response
            ..statusCode = HttpStatus.ok
            ..contentLength = archiveBytes.length
            ..add(archiveBytes);
          unawaited(req.response.close());
        });

        var extractCount = 0;
        final engine = _FakeLocalEngine(
          supportDir: tmp,
          processRunner: (exe, args, {workingDirectory, environment}) async {
            extractCount++;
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
        addTearDown(engine.dispose);
        await engine.service.init();

        final installer = LocalRuntimeInstaller(localAcpd: engine.service);
        addTearDown(installer.dispose);

        final loopbackUrl = 'http://127.0.0.1:${httpServer.port}/runtime.tar.gz';

        // Wrong checksum aborts before extraction.
        await expectLater(
          () => installer.downloadAndInstallRuntime(
            url: loopbackUrl,
            expectedSha256: '0' * 64,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('SHA-256 mismatch'),
            ),
          ),
        );
        expect(extractCount, 0);

        // Matching checksum succeeds cleanly.
        final status = await installer.downloadAndInstallRuntime(
          url: loopbackUrl,
          expectedSha256: expectedHash,
        );
        expect(extractCount, 1);
        expect(status.hasNode, isTrue);
        expect(status.hasNpm, isTrue);
      },
    );
  });

  group('5. LocalProvidersSheet zero duplicate AGY cards', () {
    testWidgets(
      'renders installed AGY once under Installed Agents and uninstalled agents under Available to Install',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_w3a_ui_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        // Create installed AGY binary shim + localNode agent + saved provider.
        File(p.join(tmp.path, 'runtime', 'bin', 'agy'))
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/system/bin/sh\n');

        final engine = _FakeLocalEngine(
          supportDir: tmp,
          initialNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            arch: 'aarch64',
            online: true,
            agents: <HubRemoteAgent>[
              HubRemoteAgent(
                id: 'agy',
                name: 'Antigravity (AGY)',
                installed: true,
                authStatus: 'signed_in',
                version: '1.0.0',
              ),
            ],
          ),
        );
        addTearDown(engine.dispose);

        final installer = LocalRuntimeInstaller(localAcpd: engine.service);
        addTearDown(installer.dispose);

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: engine.service,
          localRuntimeInstaller: installer,
          autoReconnect: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);
        await controller.upsertLocalProvider(
          id: 'agy',
          name: 'Antigravity (AGY)',
          providerKind: 'antigravity',
          command: 'agy',
          args: const <String>['acp'],
          env: const <String, String>{},
        );

        await tester.pumpWidget(
          _wrapSheet(LocalProvidersSheet(controller: controller)),
        );
        await tester.pumpAndSettle();

        // Both section headers present.
        expect(find.text('Installed Agents'), findsOneWidget);
        expect(find.text('Available to Install'), findsOneWidget);

        // AGY appears EXACTLY ONCE (zero duplicates!) inside Installed Agents.
        expect(find.text('Antigravity (AGY)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('installed-agent-card-agy')),
          findsOneWidget,
        );
        expect(find.text('Probe'), findsOneWidget);
        expect(find.text('Sign In'), findsOneWidget);
        expect(find.text('Reinstall'), findsOneWidget);
        expect(find.text('Edit'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);

        // Uninstalled catalog agents appear once each under Available to Install.
        expect(find.text('Gemini CLI'), findsOneWidget);
        expect(find.text('Claude Agent ACP'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('installed-agent-card-gemini')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('installed-agent-card-claude')),
          findsNothing,
        );
      },
    );
  });
}
