import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pda_app_version_info.dart';

/// Maximum number of in-memory diagnostic entries retained in the ring buffer.
const int kDefaultMaxDiagnosticLogEntries = 1500;

/// Severity level for in-app diagnostic breadcrumbs and captured exceptions.
enum PdaLogLevel { debug, info, warn, error }

/// Immutable diagnostic event captured inside the mobile app for ADB-free
/// troubleshooting on the road.
///
/// Origin: In-app ring-buffer diagnostics log (`PdaDiagnosticsLog`).
@immutable
final class PdaLogEntry {
  const PdaLogEntry({
    required this.timestamp,
    required this.level,
    required this.category,
    required this.message,
    this.detail,
  });

  final DateTime timestamp;
  final PdaLogLevel level;
  final String category;
  final String message;
  final String? detail;

  String get formattedTime {
    final t = timestamp;
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    final s = t.second.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  String get levelTag => switch (level) {
    PdaLogLevel.debug => 'DBG',
    PdaLogLevel.info => 'INF',
    PdaLogLevel.warn => 'WRN',
    PdaLogLevel.error => 'ERR',
  };

  String formatLine() {
    final base = '[$formattedTime] [$levelTag] [$category] $message';
    final d = detail?.trim();
    if (d == null || d.isEmpty) return base;
    return '$base\n$d';
  }
}

/// Bounded in-memory ring-buffer diagnostics log for Polyglot PDA.
///
/// Captures uncaught Flutter/platform exceptions, `debugPrint` output, and
/// structured sync / local-runtime / self-updater breadcrumbs without touching
/// disk or running background timers.
final class PdaDiagnosticsLog extends ChangeNotifier {
  PdaDiagnosticsLog({
    this.maxEntries = kDefaultMaxDiagnosticLogEntries,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Process-wide singleton used by `main()`, `PdaController`, and
  /// `PdaSelfUpdater`.
  static final PdaDiagnosticsLog instance = PdaDiagnosticsLog();

  static final RegExp _bearerRe = RegExp(
    r'Bearer\s+[A-Za-z0-9._\-+/=]+',
    caseSensitive: false,
  );
  static final RegExp _kvSecretRe = RegExp(
    r'((?:access_token|refresh_token|device_token|token|password|passwd|secret|api_key|apikey)\s*[=:]\s*)([^\s&",;}\]]+)',
    caseSensitive: false,
  );
  static final RegExp _tagPrefixRe = RegExp(r'^\[([A-Za-z0-9_.-]+)\]\s*(.*)$');

  final int maxEntries;
  final DateTime Function() _clock;
  final ListQueue<PdaLogEntry> _entries = ListQueue<PdaLogEntry>();
  bool _hooksInstalled = false;
  bool _capturingDebugPrint = false;

  List<PdaLogEntry> get entries => List<PdaLogEntry>.unmodifiable(_entries);
  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;

  int get errorCount =>
      _entries.where((e) => e.level == PdaLogLevel.error).length;
  int get warnCount =>
      _entries.where((e) => e.level == PdaLogLevel.warn).length;

  /// Installs global Flutter framework, Dart platform dispatcher, and
  /// `debugPrint` hooks once per process.
  void installGlobalHooks() {
    if (_hooksInstalled) return;
    _hooksInstalled = true;

    final previousFlutterError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      record(
        PdaLogLevel.error,
        'flutter',
        details.exceptionAsString(),
        detail: details.stack?.toString(),
      );
      if (previousFlutterError != null) {
        previousFlutterError(details);
      } else {
        FlutterError.presentError(details);
      }
    };

    final previousPlatformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object err, StackTrace stack) {
      record(
        PdaLogLevel.error,
        'runtime',
        err.toString(),
        detail: stack.toString(),
      );
      if (previousPlatformError != null) {
        return previousPlatformError(err, stack);
      }
      return false;
    };

    final previousDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      previousDebugPrint(message, wrapWidth: wrapWidth);
      if (message != null && message.trim().isNotEmpty) {
        captureDebugPrint(message);
      }
    };
  }

  /// Redacts bearer tokens and key=value secrets before storing or exporting.
  static String redactSecrets(String raw) {
    var sanitized = raw.replaceAll(_bearerRe, 'Bearer [REDACTED]');
    sanitized = sanitized.replaceAllMapped(
      _kvSecretRe,
      (m) => '${m.group(1)}[REDACTED]',
    );
    return sanitized;
  }

  /// Parses a raw `debugPrint` message, inferring category & severity from
  /// bracketed prefixes such as `[LocalAcpdService]` or `[PdaController]`.
  void captureDebugPrint(String raw) {
    if (_capturingDebugPrint) return;
    _capturingDebugPrint = true;
    try {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      var category = 'app';
      var body = trimmed;
      final match = _tagPrefixRe.firstMatch(trimmed);
      if (match != null) {
        final rawTag = match.group(1)!.toLowerCase();
        body = match.group(2)!.trim();
        if (rawTag.contains('phoneuse') ||
            rawTag.contains('phone_use') ||
            rawTag == 'pu') {
          category = 'pu';
        } else if (rawTag.contains('relay')) {
          category = 'relay';
        } else if (rawTag.contains('local') ||
            rawTag.contains('acpd') ||
            rawTag.contains('proot') ||
            rawTag.contains('linux') ||
            rawTag.contains('mcp')) {
          category = 'local';
        } else if (rawTag.contains('sync') ||
            rawTag.contains('mirror') ||
            rawTag.contains('hub') ||
            rawTag.contains('transport') ||
            rawTag.contains('controller')) {
          category = 'sync';
        } else if (rawTag.contains('update')) {
          category = 'updater';
        } else {
          category = rawTag;
        }
      }
      final lower = body.toLowerCase();
      final level =
          (lower.contains('error') ||
              lower.contains('failed') ||
              lower.contains('exception'))
          ? PdaLogLevel.error
          : lower.contains('warn')
          ? PdaLogLevel.warn
          : PdaLogLevel.info;
      record(level, category, body);
    } finally {
      _capturingDebugPrint = false;
    }
  }

  void record(
    PdaLogLevel level,
    String category,
    String message, {
    String? detail,
  }) {
    final cleanMessage = redactSecrets(message.trim());
    if (cleanMessage.isEmpty) return;
    final cleanDetail = detail != null && detail.trim().isNotEmpty
        ? redactSecrets(detail.trim())
        : null;
    _entries.addLast(
      PdaLogEntry(
        timestamp: _clock(),
        level: level,
        category: category.trim().isEmpty ? 'app' : category.trim(),
        message: cleanMessage,
        detail: cleanDetail,
      ),
    );
    while (_entries.length > maxEntries) {
      _entries.removeFirst();
    }
    notifyListeners();
  }

  void debug(String category, String message, {String? detail}) =>
      record(PdaLogLevel.debug, category, message, detail: detail);

  void info(String category, String message, {String? detail}) =>
      record(PdaLogLevel.info, category, message, detail: detail);

  void warn(String category, String message, {String? detail}) =>
      record(PdaLogLevel.warn, category, message, detail: detail);

  void error(String category, String message, {String? detail}) =>
      record(PdaLogLevel.error, category, message, detail: detail);

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  /// Filters entries by optional [minLevel] and/or normalized [category].
  List<PdaLogEntry> filtered({PdaLogLevel? minLevel, String? category}) {
    final normalizedCategory = category?.trim().toLowerCase();
    return _entries.where((entry) {
      if (minLevel != null && entry.level.index < minLevel.index) {
        return false;
      }
      if (normalizedCategory != null &&
          normalizedCategory.isNotEmpty &&
          entry.category.toLowerCase() != normalizedCategory) {
        return false;
      }
      return true;
    }).toList();
  }

  /// Formats a plain-text report suitable for pasting straight into an Agent
  /// chat or GitHub issue.
  String formatPlainText({
    PdaLogLevel? minLevel,
    String? category,
    PdaAppVersionInfo? version,
    String? connectionSummary,
  }) {
    final items = filtered(minLevel: minLevel, category: category);
    final buf = StringBuffer()
      ..writeln('=== Polyglot PDA Diagnostics ===')
      ..writeln('Captured: ${_clock().toUtc().toIso8601String()}');
    if (version != null) {
      buf.writeln('App: ${version.versionName}+${version.versionCode}');
    }
    if (!kIsWeb) {
      buf.writeln(
        'Platform: ${Platform.operatingSystem} (${Platform.operatingSystemVersion})',
      );
    }
    if (connectionSummary != null && connectionSummary.trim().isNotEmpty) {
      buf.writeln('State: ${redactSecrets(connectionSummary.trim())}');
    }
    buf
      ..writeln(
        'Entries: ${items.length} (errors: $errorCount, warnings: $warnCount)',
      )
      ..writeln('--------------------------------');
    if (items.isEmpty) {
      buf.writeln('(no matching log entries)');
    } else {
      for (final entry in items) {
        buf.writeln(entry.formatLine());
      }
    }
    return buf.toString();
  }
}
