import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_runtime_installer.dart';
import 'package:polyglot_mobile/state/mcp_http_security.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_relay_host_bridge.dart';
import 'package:polyglot_mobile/state/pda_secret_store.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pu_screenshot_cache.dart';
import 'package:polyglot_mobile/ui/sheets/local_providers_sheet.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_local_engine.dart';
import '../support/fake_mcp_delegate.dart';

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

void main() {
  group('WorkspacePathGuard & symlink boundary', () {
    test('blocks symlink escapes, lexical traversal & null bytes while allowing valid workspace paths', () {
      final rootTmp = Directory.systemTemp.createTempSync('domain_sec_sym_');
      addTearDown(() => rootTmp.deleteSync(recursive: true));

      final wsDir = Directory(p.join(rootTmp.path, 'workspace'))..createSync(recursive: true);
      final nestedDir = Directory(p.join(wsDir.path, 'sub'))..createSync(recursive: true);
      final allowedFile = File(p.join(nestedDir.path, 'notes.txt'))..writeAsStringSync('hello');

      final outsideDir = Directory(p.join(rootTmp.path, 'outside'))..createSync(recursive: true);
      final outsideSecret = File(p.join(outsideDir.path, 'secret.txt'))
        ..writeAsStringSync('top-secret-example0001');

      Link(p.join(wsDir.path, 'escape_dir')).createSync(outsideDir.path);
      var createdFileSymlink = false;
      try {
        Link(p.join(wsDir.path, 'escape_file.txt')).createSync(outsideSecret.path);
        createdFileSymlink = true;
      } on FileSystemException {
        createdFileSymlink = false;
      }

      final okExisting = WorkspacePathGuard.resolveSafePath(
        allowedRoots: <String>[wsDir.path],
        rawPath: p.join('sub', 'notes.txt'),
      );
      expect(okExisting, isNotNull);
      expect(p.equals(okExisting!, File(allowedFile.path).resolveSymbolicLinksSync()), isTrue);

      final okNew = WorkspacePathGuard.resolveSafePath(
        allowedRoots: <String>[wsDir.path],
        rawPath: p.join('sub', 'brand_new_dir', 'fresh.txt'),
      );
      expect(okNew, isNotNull);
      expect(p.isWithin(wsDir.resolveSymbolicLinksSync(), okNew!), isTrue);

      expect(WorkspacePathGuard.resolveSafePath(allowedRoots: <String>[wsDir.path], rawPath: p.join('..', 'outside', 'secret.txt')), isNull);
      expect(WorkspacePathGuard.resolveSafePath(allowedRoots: <String>[wsDir.path], rawPath: 'sub/notes.txt\u0000.md'), isNull);
      expect(WorkspacePathGuard.resolveSafePath(allowedRoots: <String>[wsDir.path], rawPath: p.join('escape_dir', 'secret.txt')), isNull);
      expect(WorkspacePathGuard.resolveSafePath(allowedRoots: <String>[wsDir.path], rawPath: p.join('escape_dir', 'deep', 'new.txt')), isNull);
      if (createdFileSymlink) {
        expect(WorkspacePathGuard.resolveSafePath(allowedRoots: <String>[wsDir.path], rawPath: 'escape_file.txt'), isNull);
      }

      final engine = FakeLocalEngineHarness(supportDir: rootTmp);
      addTearDown(engine.dispose);
      final mcpServer = PdaMcpServer(delegate: FakeMcpDelegate());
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
        sendCorrelatedRpc: (_, {Duration timeout = const Duration(seconds: 5), required String timeoutMessage}) async =>
            const <String, Object?>{'ok': true},
        markRegisteredAsNode: () {},
        listLocalSkills: ({String? workspacePath}) async => const <HubRemoteSkillSummary>[],
        availableCommandsForLocal: ({String? agentId}) => const <HubRemoteCommandSummary>[],
        onStateChanged: () {},
      );
      final engineWs = Directory(p.join(rootTmp.path, 'workspaces'))..createSync(recursive: true);
      Link(p.join(engineWs.path, 'link_out')).createSync(outsideDir.path);

      expect(bridge.resolveSafeWorkspacePathForTesting(localAcpd: engine.service, rawPath: p.join('link_out', 'secret.txt')), isNull);
      expect(bridge.resolveSafeWorkspacePathForTesting(localAcpd: engine.service, rawPath: p.join('inner', 'new_doc.md')), isNotNull);
    });
  });

  group('Secret encryption, plaintext migration & corrupt settings backup', () {
    test('encrypts Relay token, migrates legacy plaintext, and backs up corrupt pda_settings.json', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_sec_store_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final cipher = InMemoryTestSecretCipher();
      final store = FilePdaSettingsStore(directoryProvider: () async => tmp, secretCipher: cipher);
      const token = 'example0001-relay-bearer-secret';
      await store.save(const PdaSettings(serverUrl: 'https://hub.example.com', token: token, deviceId: 'dev_example0001'));

      final settingsFile = File(p.join(tmp.path, 'pda_settings.json'));
      expect(settingsFile.readAsStringSync(), contains(kSecretPayloadPrefix));
      expect(settingsFile.readAsStringSync(), isNot(contains(token)));
      expect((await store.load()).token, token);

      // Legacy plaintext token transparently encrypted on first load.
      const legacyToken = 'legacy-plain-token-example0001';
      settingsFile.writeAsStringSync(
        jsonEncode(<String, Object?>{'serverUrl': 'https://hub.example.com', 'token': legacyToken, 'deviceId': 'dev_legacy'}),
      );
      expect((await store.load()).token, legacyToken);
      expect(settingsFile.readAsStringSync(), contains(kSecretPayloadPrefix));
      expect(settingsFile.readAsStringSync(), isNot(contains(legacyToken)));

      // Corrupt JSON backed up before returning defaults.
      const corrupt = '{not-valid-json:::';
      settingsFile.writeAsStringSync(corrupt);
      final defaults = await store.load();
      expect(defaults.serverUrl, isEmpty);
      expect(defaults.token, isEmpty);
      final backups = tmp.listSync().whereType<File>().where((f) => p.basename(f.path).startsWith('pda_settings.json.corrupt.')).toList();
      expect(backups, hasLength(1));
      expect(backups.single.readAsStringSync(), corrupt);
    });

    test('encrypts sensitive env keys in local_providers.json and migrates legacy plaintext', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_sec_prov_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final cipher = InMemoryTestSecretCipher();
      const apiKey = 'example0001-gemini-api-key';
      final engine1 = FakeLocalEngineHarness(supportDir: tmp, secretCipher: cipher);
      addTearDown(engine1.dispose);
      await engine1.service.init();
      await engine1.service.upsertProvider(
        id: 'agy',
        name: 'Antigravity (AGY)',
        providerKind: 'antigravity',
        command: 'agy',
        args: const <String>['acp'],
        env: const <String, String>{'GEMINI_API_KEY': apiKey, 'POLYGLOT_LOG_LEVEL': 'info'},
        persist: true,
      );

      final providersFile = File(p.join(tmp.path, 'local_providers.json'));
      expect(providersFile.readAsStringSync(), contains(kSecretPayloadPrefix));
      expect(providersFile.readAsStringSync(), isNot(contains(apiKey)));

      final engine2 = FakeLocalEngineHarness(supportDir: tmp, secretCipher: cipher);
      addTearDown(engine2.dispose);
      await engine2.service.init();
      expect(engine2.service.savedProviders.single.env['GEMINI_API_KEY'], apiKey);
      expect(engine2.service.savedProviders.single.env['POLYGLOT_LOG_LEVEL'], 'info');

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
      final engine3 = FakeLocalEngineHarness(supportDir: tmp, secretCipher: cipher);
      addTearDown(engine3.dispose);
      await engine3.service.init();
      expect(engine3.service.savedProviders.single.env['ANTHROPIC_API_KEY'], legacyKey);
      expect(providersFile.readAsStringSync(), isNot(contains(legacyKey)));
    });
  });

  group('Loopback MCP HTTP hardening', () {
    late PdaMcpServer server;
    late HttpClient client;
    HttpOverrides? savedOverrides;

    setUp(() async {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = PdaMcpServer(delegate: FakeMcpDelegate(), maxBodyBytes: 256);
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
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:${server.port}/mcp'));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${server.authTokenForTesting}');
      req.headers.contentType = ContentType.json;
      if (hostOverride != null) req.headers.set(HttpHeaders.hostHeader, hostOverride);
      if (originHeader != null) req.headers.set('origin', originHeader);
      final bytes = utf8.encode(body);
      if (chunked) {
        req.headers.chunkedTransferEncoding = true;
        req.contentLength = -1;
      } else {
        req.contentLength = bytes.length;
      }
      req.add(bytes);
      final resp = await req.close();
      return (statusCode: resp.statusCode, body: await utf8.decoder.bind(resp).join());
    }

    test('enforces loopback Host/Origin allowlist (403) and body size limit (413)', () async {
      final initPayload = jsonEncode(const <String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': <String, Object?>{},
      });

      expect((await sendPost(hostOverride: 'attacker.example', body: initPayload)).statusCode, HttpStatus.forbidden);
      expect((await sendPost(originHeader: 'https://evil.example', body: initPayload)).statusCode, HttpStatus.forbidden);
      expect(
        (await sendPost(hostOverride: '127.0.0.1:${server.port}', originHeader: 'http://localhost:3000', body: initPayload)).statusCode,
        HttpStatus.ok,
      );
      expect((await sendPost(hostOverride: 'localhost:${server.port}', body: initPayload)).statusCode, HttpStatus.ok);

      expect(isAllowedLoopbackHostHeader('[::1]:8080'), isTrue);
      expect(isAllowedLoopbackHostHeader('127.0.0.1.attacker.example'), isFalse);
      expect(isAllowedLoopbackOriginHeader('http://[::1]:3000'), isTrue);
      expect(isAllowedLoopbackOriginHeader('null'), isFalse);

      final oversized = jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'initialize',
        'params': <String, Object?>{'pad': 'x' * 512},
      });
      expect((await sendPost(body: oversized, chunked: false)).statusCode, HttpStatus.requestEntityTooLarge);
      expect((await sendPost(body: oversized, chunked: true)).statusCode, HttpStatus.requestEntityTooLarge);
    });
  });

  group('Runtime installer HTTPS/SHA-256 guard, LocalProvidersSheet & PuScreenshotCache', () {
    HttpOverrides? savedOverrides;
    setUp(() {
      savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
    });
    tearDown(() => HttpOverrides.global = savedOverrides);

    test('rejects remote http:// URLs, aborts before extraction on SHA-256 mismatch, and extracts matching archive', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_sec_inst_');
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
      final engine = FakeLocalEngineHarness(
        supportDir: tmp,
        processRunner: (exe, args, {workingDirectory, environment}) async {
          extractCount++;
          for (final rel in const <String>['bin/node', 'bin/npm', 'bin/busybox', 'etc/tls/cert.pem']) {
            File(p.join(workingDirectory!, rel))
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

      await expectLater(
        () => installer.downloadAndInstallRuntime(url: 'http://example.com/runtime.tar.gz'),
        throwsA(isA<ArgumentError>().having((e) => e.message.toString(), 'message', contains('https://'))),
      );

      final loopbackUrl = 'http://127.0.0.1:${httpServer.port}/runtime.tar.gz';
      await expectLater(
        () => installer.downloadAndInstallRuntime(url: loopbackUrl, expectedSha256: '0' * 64),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('SHA-256 mismatch'))),
      );
      expect(extractCount, 0);

      final status = await installer.downloadAndInstallRuntime(url: loopbackUrl, expectedSha256: expectedHash);
      expect(extractCount, 1);
      expect(status.hasNode && status.hasNpm, isTrue);
    });

    test('PuScreenshotCache writes 12 concurrent screenshots atomically, prunes legacy/tmp files, and enforces LRU cap', () async {
      final tmp = Directory.systemTemp.createTempSync('domain_pu_cache_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      for (var i = 0; i < 6; i++) {
        File(p.join(tmp.path, 'pu_shot_$i.jpg')).writeAsBytesSync(<int>[0xFF, 0xD8, i, 0xD9]);
      }
      File(p.join(tmp.path, 'pu_shot_1700000000000_0.jpg.tmp')).writeAsBytesSync(<int>[1, 2, 3]);

      var tick = 1700000000000;
      final cache = PuScreenshotCache(
        maxFiles: PuScreenshotCache.defaultMaxFiles,
        clock: () => DateTime.fromMillisecondsSinceEpoch(tick += 5),
      );
      final payloads = List<Uint8List>.generate(
        12,
        (i) => Uint8List.fromList(<int>[0xFF, 0xD8, 0xFE, i, i * 7, 0xD9]),
      );
      final writtenPaths = (await Future.wait(payloads.map((b) => cache.write(tmp, b)))).whereType<String>().toList();

      expect(writtenPaths, hasLength(12));
      expect(writtenPaths.toSet(), hasLength(12));
      final filesAfter = tmp.listSync().whereType<File>().toList();
      expect(filesAfter.where((f) => f.path.endsWith('.tmp')), isEmpty);
      expect(filesAfter, hasLength(PuScreenshotCache.defaultMaxFiles));
      for (var i = 0; i < 4; i++) {
        expect(File(writtenPaths[i]).existsSync(), isFalse);
      }
      for (var i = 4; i < 12; i++) {
        expect(File(writtenPaths[i]).readAsBytesSync(), orderedEquals(payloads[i]));
      }
    });

    testWidgets('LocalProvidersSheet deduplicates installed AGY card across Installed vs Available sections', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('domain_sec_ui_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      File(p.join(tmp.path, 'runtime', 'bin', 'agy'))
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/system/bin/sh\n');

      final engine = FakeLocalEngineHarness(
        supportDir: tmp,
        initialNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          arch: 'aarch64',
          online: true,
          agents: <HubRemoteAgent>[
            HubRemoteAgent(id: 'agy', name: 'Antigravity (AGY)', installed: true, authStatus: 'signed_in', version: '1.0.0'),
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

      await tester.pumpWidget(_wrapSheet(LocalProvidersSheet(controller: controller)));
      await tester.pumpAndSettle();

      expect(find.text('Installed Agents'), findsOneWidget);
      expect(find.text('Available to Install'), findsOneWidget);
      expect(find.text('Antigravity (AGY)'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('installed-agent-card-agy')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('installed-agent-card-gemini')), findsNothing);
    });
  });
}
