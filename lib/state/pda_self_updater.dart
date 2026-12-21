import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pda_diagnostics_log.dart';

/// Default GitHub Releases CDN manifest URL published by `.github/workflows/build-apk.yml`.
const String kDefaultSelfUpdateManifestUrl =
    'https://github.com/polyglot-acp/polyglot-mobile/releases/download/pda-nightly/version.json';

/// Installed Android application version metadata retrieved from `PackageManager`.
@immutable
final class PdaAppVersionInfo {
  const PdaAppVersionInfo({
    this.versionName = '0.1.0',
    this.versionCode = 1,
    this.packageName = 'dev.polyglot.polyglot_mobile',
    this.canRequestPackageInstalls = false,
  });

  final String versionName;
  final int versionCode;
  final String packageName;
  final bool canRequestPackageInstalls;
}

/// Remote release manifest emitted by CI alongside `polyglot-pda-arm64.apk`.
///
/// Origin: Free GitHub Actions self-bootstrap loop (`build-apk.yml` ->
/// `pda-nightly` release).
@immutable
final class PdaReleaseManifest {
  const PdaReleaseManifest({
    required this.versionCode,
    required this.versionName,
    required this.apkUrl,
    required this.sha256,
    this.apkName = 'polyglot-pda-arm64.apk',
    this.commitSha = '',
    this.sizeBytes,
    this.publishedAt = '',
    this.notes = '',
  });

  factory PdaReleaseManifest.fromJson(Map<String, Object?> json) {
    final versionCode = json['versionCode'] is num
        ? (json['versionCode']! as num).toInt()
        : 0;
    final versionName = (json['versionName'] as String?)?.trim() ?? '';
    final apkUrl = (json['apkUrl'] as String?)?.trim() ?? '';
    final sha256 = (json['sha256'] as String?)?.trim().toLowerCase() ?? '';
    final apkName = (json['apkName'] as String?)?.trim() ?? '';
    final commitSha = (json['commitSha'] as String?)?.trim() ?? '';
    final sizeBytes = json['sizeBytes'] is num
        ? (json['sizeBytes']! as num).toInt()
        : null;
    final publishedAt = (json['publishedAt'] as String?)?.trim() ?? '';
    final notes = (json['notes'] as String?)?.trim() ?? '';

    if (versionCode <= 0 || apkUrl.isEmpty || sha256.length != 64) {
      throw const FormatException(
        'Invalid update manifest: requires versionCode > 0, apkUrl, and 64-char sha256.',
      );
    }
    return PdaReleaseManifest(
      versionCode: versionCode,
      versionName: versionName.isNotEmpty ? versionName : '0.1.0+$versionCode',
      apkUrl: apkUrl,
      sha256: sha256,
      apkName: apkName.isNotEmpty ? apkName : 'polyglot-pda-arm64.apk',
      commitSha: commitSha,
      sizeBytes: sizeBytes,
      publishedAt: publishedAt,
      notes: notes,
    );
  }

  final int versionCode;
  final String versionName;
  final String apkName;
  final String apkUrl;
  final String sha256;
  final String commitSha;
  final int? sizeBytes;
  final String publishedAt;
  final String notes;

  String get shortCommit =>
      commitSha.length > 7 ? commitSha.substring(0, 7) : commitSha;
}

/// Lifecycle state of the on-demand in-app APK self-updater.
enum PdaSelfUpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  needsPermission,
  launched,
  error,
}

/// Manages on-demand GitHub Releases manifest checks, SHA-256 verified APK
/// downloads into `<cacheDir>/updates/`, and handoff to Android's
/// `PackageInstaller` via `FileProvider`.
///
/// Strictly demand-driven (zero background polling timers).
final class PdaSelfUpdater extends ChangeNotifier {
  PdaSelfUpdater({
    this.manifestUrl = kDefaultSelfUpdateManifestUrl,
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? cacheDirProvider,
    Future<PdaAppVersionInfo> Function()? versionLoader,
    Future<String> Function(String apkPath)? apkInstaller,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _cacheDirProvider = cacheDirProvider ?? getTemporaryDirectory,
       _versionLoader = versionLoader ?? _defaultVersionLoader,
       _apkInstaller = apkInstaller ?? _defaultApkInstaller;

  static const MethodChannel _platformChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );

  static Future<PdaAppVersionInfo> _defaultVersionLoader() async {
    if (kIsWeb || !Platform.isAndroid) {
      return const PdaAppVersionInfo();
    }
    try {
      final raw = await _platformChannel.invokeMapMethod<Object?, Object?>(
        'getAppVersion',
      );
      if (raw == null) return const PdaAppVersionInfo();
      return PdaAppVersionInfo(
        versionName: (raw['versionName'] as String?)?.trim() ?? '0.1.0',
        versionCode: raw['versionCode'] is num
            ? (raw['versionCode']! as num).toInt()
            : 1,
        packageName:
            (raw['packageName'] as String?)?.trim() ??
            'dev.polyglot.polyglot_mobile',
        canRequestPackageInstalls: raw['canRequestPackageInstalls'] == true,
      );
    } catch (_) {
      return const PdaAppVersionInfo();
    }
  }

  static Future<String> _defaultApkInstaller(String apkPath) async {
    if (kIsWeb || !Platform.isAndroid) {
      throw UnsupportedError('APK installation is only supported on Android.');
    }
    final res = await _platformChannel.invokeMethod<String>(
      'installApk',
      <String, Object>{'path': apkPath},
    );
    return res ?? 'launched';
  }

  final String manifestUrl;
  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _cacheDirProvider;
  final Future<PdaAppVersionInfo> Function() _versionLoader;
  final Future<String> Function(String apkPath) _apkInstaller;

  PdaAppVersionInfo _localVersion = const PdaAppVersionInfo();
  PdaReleaseManifest? _latestRelease;
  PdaSelfUpdateStatus _status = PdaSelfUpdateStatus.idle;
  int _receivedBytes = 0;
  int? _totalBytes;
  String? _downloadedApkPath;
  String? _errorMessage;
  bool _versionLoaded = false;
  bool _disposed = false;

  PdaAppVersionInfo get localVersion => _localVersion;
  PdaReleaseManifest? get latestRelease => _latestRelease;
  PdaSelfUpdateStatus get status => _status;
  int get receivedBytes => _receivedBytes;
  int? get totalBytes => _totalBytes;
  String? get downloadedApkPath => _downloadedApkPath;
  String? get errorMessage => _errorMessage;

  bool get isBusy =>
      _status == PdaSelfUpdateStatus.checking ||
      _status == PdaSelfUpdateStatus.downloading ||
      _status == PdaSelfUpdateStatus.verifying;

  bool get hasUpdateAvailable {
    final latest = _latestRelease;
    if (latest == null) return false;
    return latest.versionCode > _localVersion.versionCode;
  }

  /// True when a verified APK for [latestRelease] is already cached on disk.
  bool get hasCachedVerifiedApk =>
      _downloadedApkPath != null && File(_downloadedApkPath!).existsSync();

  Future<PdaAppVersionInfo> ensureLocalVersionLoaded({
    bool force = false,
  }) async {
    if (_versionLoaded && !force) return _localVersion;
    _localVersion = await _versionLoader();
    _versionLoaded = true;
    final latest = _latestRelease;
    if (latest != null && latest.versionCode <= _localVersion.versionCode) {
      _status = PdaSelfUpdateStatus.upToDate;
    }
    _notify();
    return _localVersion;
  }

  Future<File> _resolveTargetApkFile(PdaReleaseManifest manifest) async {
    final cacheDir = await _cacheDirProvider();
    final updatesDir = Directory(p.join(cacheDir.path, 'updates'));
    await updatesDir.create(recursive: true);
    final safeName = p.basename(manifest.apkName).endsWith('.apk')
        ? p.basename(manifest.apkName)
        : 'polyglot-pda-arm64.apk';
    return File(p.join(updatesDir.path, safeName));
  }

  /// Checks whether the APK on disk already matches [manifest.sha256], so
  /// retries after Android install friction or permission-grant process
  /// restarts never re-download the package.
  Future<String?> _findVerifiedCachedApk(PdaReleaseManifest manifest) async {
    try {
      final candidate = await _resolveTargetApkFile(manifest);
      if (!candidate.existsSync()) return null;
      final digest = await sha256.bind(candidate.openRead()).first;
      final actualHex = digest.toString().toLowerCase();
      if (actualHex == manifest.sha256.toLowerCase()) {
        return candidate.path;
      }
    } catch (_) {}
    return null;
  }

  /// Fetches `version.json` once from the release feed and compares its
  /// `versionCode` against the installed package.
  Future<PdaReleaseManifest?> checkForUpdate() async {
    if (isBusy || _disposed) return _latestRelease;
    _errorMessage = null;
    _status = PdaSelfUpdateStatus.checking;
    _notify();

    final client = _httpClientFactory();
    try {
      await ensureLocalVersionLoaded(force: true);
      final uri = Uri.parse(manifestUrl);
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 15));
      req.headers.set(HttpHeaders.userAgentHeader, 'Polyglot-PDA-Updater/1.0');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Release manifest returned HTTP ${resp.statusCode}',
          uri: uri,
        );
      }
      final body = await utf8.decoder
          .bind(resp)
          .join()
          .timeout(const Duration(seconds: 20));
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const FormatException('Manifest payload is not a JSON object.');
      }
      final manifest = PdaReleaseManifest.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
      _latestRelease = manifest;
      if (manifest.versionCode > _localVersion.versionCode) {
        _downloadedApkPath = await _findVerifiedCachedApk(manifest);
        _status = PdaSelfUpdateStatus.available;
      } else {
        _downloadedApkPath = null;
        _status = PdaSelfUpdateStatus.upToDate;
      }
      PdaDiagnosticsLog.instance.info(
        'updater',
        'Checked update: local=${_localVersion.versionName}+${_localVersion.versionCode}, '
            'remote=${manifest.versionName}+${manifest.versionCode} '
            '(${_status.name}, cached=${_downloadedApkPath != null})',
      );
      _notify();
      return manifest;
    } catch (err) {
      _errorMessage = err.toString();
      _status = PdaSelfUpdateStatus.error;
      PdaDiagnosticsLog.instance.error('updater', 'Update check failed: $err');
      _notify();
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads the APK described by [latestRelease], verifies its SHA-256
  /// digest strictly against the manifest, and launches Android's installer.
  /// Reuses a SHA-256-verified cached APK on disk when available.
  Future<void> downloadAndInstall({bool force = false}) async {
    if (isBusy || _disposed) return;
    final manifest = _latestRelease ?? await checkForUpdate();
    if (manifest == null || _disposed) return;
    if (!force && !hasUpdateAvailable) return;

    _errorMessage = null;
    final cachedPath = await _findVerifiedCachedApk(manifest);
    if (cachedPath != null) {
      _downloadedApkPath = cachedPath;
      PdaDiagnosticsLog.instance.info(
        'updater',
        'Reusing SHA-256 verified cached APK for ${manifest.versionName}+${manifest.versionCode}',
      );
      try {
        await _launchInstaller(cachedPath);
      } catch (err) {
        _errorMessage = err.toString();
        _status = PdaSelfUpdateStatus.error;
        PdaDiagnosticsLog.instance.error(
          'updater',
          'Cached APK install failed: $err',
        );
        _notify();
      }
      return;
    }

    _receivedBytes = 0;
    _totalBytes = manifest.sizeBytes;
    _status = PdaSelfUpdateStatus.downloading;
    _notify();

    final client = _httpClientFactory();
    File? tmpFile;
    try {
      final finalFile = await _resolveTargetApkFile(manifest);
      tmpFile = File('${finalFile.path}.part');
      if (tmpFile.existsSync()) {
        await tmpFile.delete();
      }

      final uri = Uri.parse(manifest.apkUrl);
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 20));
      req.headers.set(HttpHeaders.userAgentHeader, 'Polyglot-PDA-Updater/1.0');
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode != HttpStatus.ok) {
        throw HttpException(
          'APK download failed with HTTP ${resp.statusCode}',
          uri: uri,
        );
      }
      if (resp.contentLength > 0) {
        _totalBytes = resp.contentLength;
      }

      final sink = tmpFile.openWrite();
      var lastNotifyMs = 0;
      try {
        await for (final chunk in resp) {
          if (_disposed) {
            throw StateError('Updater disposed during download.');
          }
          sink.add(chunk);
          _receivedBytes += chunk.length;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - lastNotifyMs >= 120) {
            lastNotifyMs = nowMs;
            _notify();
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      _status = PdaSelfUpdateStatus.verifying;
      _notify();

      final digest = await sha256.bind(tmpFile.openRead()).first;
      final actualHex = digest.toString().toLowerCase();
      if (actualHex != manifest.sha256.toLowerCase()) {
        await tmpFile.delete();
        throw StateError(
          'SHA-256 verification failed (expected ${manifest.sha256.substring(0, 12)}…, got ${actualHex.substring(0, 12)}…).',
        );
      }

      if (finalFile.existsSync()) {
        await finalFile.delete();
      }
      await tmpFile.rename(finalFile.path);
      tmpFile = null;
      _downloadedApkPath = finalFile.path;
      PdaDiagnosticsLog.instance.info(
        'updater',
        'Verified APK ${manifest.versionName}+${manifest.versionCode} '
            '(sha256=${actualHex.substring(0, 12)}…)',
      );

      await _launchInstaller(finalFile.path);
    } catch (err) {
      try {
        if (tmpFile != null && tmpFile.existsSync()) {
          await tmpFile.delete();
        }
      } catch (_) {}
      _errorMessage = err.toString();
      _status = PdaSelfUpdateStatus.error;
      PdaDiagnosticsLog.instance.error('updater', 'APK update failed: $err');
      _notify();
    } finally {
      client.close(force: true);
    }
  }

  /// Re-launches the Android package installer for an already-verified APK
  /// (used right after granting `Install unknown apps` permission).
  Future<void> retryInstallDownloaded() async {
    final path = _downloadedApkPath;
    if (path == null || !File(path).existsSync()) {
      await downloadAndInstall(force: true);
      return;
    }
    _errorMessage = null;
    try {
      await _launchInstaller(path);
    } catch (err) {
      _errorMessage = err.toString();
      _status = PdaSelfUpdateStatus.error;
      _notify();
    }
  }

  Future<void> _launchInstaller(String apkPath) async {
    final outcome = await _apkInstaller(apkPath);
    if (outcome == 'needs_permission') {
      _status = PdaSelfUpdateStatus.needsPermission;
    } else {
      _status = PdaSelfUpdateStatus.launched;
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
