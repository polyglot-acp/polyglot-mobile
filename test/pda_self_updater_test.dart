import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_self_updater.dart';

final class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('PdaSelfUpdater', () {
    test('checks manifest, verifies SHA-256, and invokes installer', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final tempDir = await Directory.systemTemp.createTemp(
          'pda_self_updater_test_',
        );
        final apkBytes = utf8.encode('PK\x03\x04fake-signed-apk-payload-v2');
        final apkSha = sha256.convert(apkBytes).toString();

        late final HttpServer server;
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          if (req.uri.path == '/version.json') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'versionCode': 105,
                  'versionName': '0.1.0+105',
                  'commitSha': 'abcdef1234567890',
                  'apkName': 'polyglot-pda-arm64.apk',
                  'apkUrl': 'http://127.0.0.1:${server.port}/polyglot-pda-arm64.apk',
                  'sha256': apkSha,
                  'sizeBytes': apkBytes.length,
                  'notes': 'Sync fix + self-update',
                }),
              );
          } else if (req.uri.path == '/polyglot-pda-arm64.apk') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentLength = apkBytes.length
              ..add(apkBytes);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        try {
          String? installedPath;
          final updater = PdaSelfUpdater(
            manifestUrl: 'http://127.0.0.1:${server.port}/version.json',
            cacheDirProvider: () async => tempDir,
            versionLoader: () async => const PdaAppVersionInfo(
              versionName: '0.1.0',
              versionCode: 100,
            ),
            apkInstaller: (path) async {
              installedPath = path;
              return 'launched';
            },
          );

          final manifest = await updater.checkForUpdate();
          expect(manifest, isNotNull);
          expect(updater.hasUpdateAvailable, isTrue);
          expect(updater.status, PdaSelfUpdateStatus.available);
          expect(manifest!.shortCommit, 'abcdef1');

          await updater.downloadAndInstall();
          expect(updater.status, PdaSelfUpdateStatus.launched);
          expect(installedPath, isNotNull);
          expect(File(installedPath!).existsSync(), isTrue);
          expect(p.basename(installedPath!), 'polyglot-pda-arm64.apk');
          updater.dispose();
        } finally {
          await server.close(force: true);
          await tempDir.delete(recursive: true);
        }
      }, _RealHttpOverrides());
    });

    test('rejects APK when SHA-256 mismatches manifest', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final tempDir = await Directory.systemTemp.createTemp(
          'pda_self_updater_badsha_',
        );
        final apkBytes = utf8.encode('tampered-apk-bytes');

        late final HttpServer server;
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          if (req.uri.path == '/version.json') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'versionCode': 106,
                  'versionName': '0.1.0+106',
                  'apkUrl': 'http://127.0.0.1:${server.port}/polyglot-pda-arm64.apk',
                  'sha256': List<String>.filled(64, 'a').join(),
                }),
              );
          } else {
            req.response
              ..statusCode = HttpStatus.ok
              ..add(apkBytes);
          }
          await req.response.close();
        });

        try {
          var installCalled = false;
          final updater = PdaSelfUpdater(
            manifestUrl: 'http://127.0.0.1:${server.port}/version.json',
            cacheDirProvider: () async => tempDir,
            versionLoader: () async => const PdaAppVersionInfo(
              versionName: '0.1.0',
              versionCode: 100,
            ),
            apkInstaller: (_) async {
              installCalled = true;
              return 'launched';
            },
          );

          await updater.checkForUpdate();
          await updater.downloadAndInstall();
          expect(installCalled, isFalse);
          expect(updater.status, PdaSelfUpdateStatus.error);
          expect(updater.errorMessage, contains('SHA-256 verification failed'));
          updater.dispose();
        } finally {
          await server.close(force: true);
          await tempDir.delete(recursive: true);
        }
      }, _RealHttpOverrides());
    });
  });
}
