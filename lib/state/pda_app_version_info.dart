import 'package:flutter/foundation.dart';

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
