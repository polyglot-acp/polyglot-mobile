import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Persisted pairing credentials and appearance preferences for Polyglot PDA
/// (ADR 0011).
@immutable
final class PdaSettings {
  const PdaSettings({
    this.serverUrl = '',
    this.token = '',
    this.deviceId = '',
    this.deviceName = 'Polyglot PDA',
    this.themeMode = 'dark',
    this.accentId = 'supernova',
    this.sleepTier = 'l1',
    this.phoneUseEnabled = false,
    this.shareAsRelayNode = false,
    this.autoCompactEnabled = false,
    this.autoCompactBudgetPercent,
    this.autoCompactBudgetTokens,
    this.autoCompactForwardNativeEnv = true,
  });

  factory PdaSettings.fromJson(Map<String, Object?> json) {
    final rawPct = json['autoCompactBudgetPercent'];
    final parsedPct = rawPct is num ? rawPct.toInt() : null;
    final budgetPercent = (parsedPct != null && parsedPct >= 1 && parsedPct <= 99)
        ? parsedPct
        : null;
    final rawTokens = json['autoCompactBudgetTokens'];
    final parsedTokens = rawTokens is num ? rawTokens.toInt() : null;
    final budgetTokens = (parsedTokens != null && parsedTokens > 0)
        ? parsedTokens
        : null;

    return PdaSettings(
      serverUrl: (json['serverUrl'] as String?)?.trim() ?? '',
      token: (json['token'] as String?)?.trim() ?? '',
      deviceId: (json['deviceId'] as String?)?.trim() ?? '',
      deviceName: ((json['deviceName'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['deviceName']! as String).trim()
          : 'Polyglot PDA',
      themeMode: switch (json['themeMode']) {
        'light' => 'light',
        'system' => 'system',
        _ => 'dark',
      },
      accentId: ((json['accentId'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['accentId']! as String).trim()
          : 'supernova',
      sleepTier: switch (json['sleepTier']) {
        'l0' => 'l0',
        'l2' => 'l2',
        'l3' => 'l3',
        _ => 'l1',
      },
      phoneUseEnabled: json['phoneUseEnabled'] == true,
      shareAsRelayNode: json['shareAsRelayNode'] == true,
      autoCompactEnabled: json['autoCompactEnabled'] == true,
      autoCompactBudgetPercent: budgetPercent,
      autoCompactBudgetTokens: budgetTokens,
      autoCompactForwardNativeEnv:
          json['autoCompactForwardNativeEnv'] is bool
              ? json['autoCompactForwardNativeEnv']! as bool
              : true,
    );
  }

  /// Normalized Relay Hub base URL (for example `https://hub.example.com`).
  final String serverUrl;

  /// Device bearer token issued by `POST /v1/pair`.
  final String token;

  /// Stable device identifier returned by `POST /v1/pair`.
  final String deviceId;

  /// Human-readable device label stamped on outbound prompts.
  final String deviceName;

  /// Theme preference: `'dark'`, `'light'`, or `'system'`.
  final String themeMode;

  /// Aerospace accent preset ID from `AccentPreset.all`.
  final String accentId;

  /// Background keep-alive / OOM protection tier: `'l0'`, `'l1'`, `'l2'`, or
  /// `'l3'` (defaults to `'l1'` Task Guard).
  final String sleepTier;

  /// Opt-in master switch for on-device Phone Use (`polyglot_phone_use` MCP).
  final bool phoneUseEnabled;

  /// Opt-in switch that registers this phone's embedded `acpd-ffi` engine as a
  /// controllable `dual` Node on the paired Relay Hub (`node.register`).
  final bool shareAsRelayNode;

  /// Enables deterministic post-turn/mid-turn auto-compaction in `acpd-core`
  /// (ADR 0004 `CompactionPolicy.postTurnAutoCompact`).
  final bool autoCompactEnabled;

  /// Optional context window percentage threshold (`1..99`) used when
  /// [autoCompactBudgetTokens] is unset.
  final int? autoCompactBudgetPercent;

  /// Optional absolute token budget (e.g. `128000`, `200000`); takes
  /// precedence over [autoCompactBudgetPercent] when set.
  final int? autoCompactBudgetTokens;

  /// When `true` (default), forwards the configured budget into the provider's
  /// native auto-compact environment variable when declared.
  final bool autoCompactForwardNativeEnv;

  bool get isPaired => serverUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  /// Serializes the active auto-compaction policy into the exact camelCase wire
  /// payload consumed by `acpd-core`'s `CompactionPolicy`.
  Map<String, Object?> toCompactionPolicyJson() => <String, Object?>{
    'postTurnAutoCompact': autoCompactEnabled,
    if (autoCompactBudgetTokens != null && autoCompactBudgetTokens! > 0)
      'budgetTokens': autoCompactBudgetTokens,
    if (autoCompactBudgetTokens == null &&
        autoCompactBudgetPercent != null &&
        autoCompactBudgetPercent! >= 1 &&
        autoCompactBudgetPercent! <= 99)
      'budgetPercent': autoCompactBudgetPercent,
    'forwardNativeEnv': autoCompactForwardNativeEnv,
  };

  /// Concise human-readable badge summarizing the configured auto-compact rule.
  String get autoCompactSummaryLabel {
    if (!autoCompactEnabled) return 'Off';
    if (autoCompactBudgetTokens != null && autoCompactBudgetTokens! > 0) {
      final k = autoCompactBudgetTokens! ~/ 1000;
      return k > 0 ? 'On · ${k}k' : 'On · ${autoCompactBudgetTokens!}';
    }
    if (autoCompactBudgetPercent != null) {
      return 'On · $autoCompactBudgetPercent%';
    }
    return 'On · Native';
  }

  PdaSettings copyWith({
    String? serverUrl,
    String? token,
    String? deviceId,
    String? deviceName,
    String? themeMode,
    String? accentId,
    String? sleepTier,
    bool? phoneUseEnabled,
    bool? shareAsRelayNode,
    bool? autoCompactEnabled,
    int? autoCompactBudgetPercent,
    bool clearAutoCompactBudgetPercent = false,
    int? autoCompactBudgetTokens,
    bool clearAutoCompactBudgetTokens = false,
    bool? autoCompactForwardNativeEnv,
  }) => PdaSettings(
    serverUrl: serverUrl ?? this.serverUrl,
    token: token ?? this.token,
    deviceId: deviceId ?? this.deviceId,
    deviceName: deviceName ?? this.deviceName,
    themeMode: themeMode ?? this.themeMode,
    accentId: accentId ?? this.accentId,
    sleepTier: sleepTier ?? this.sleepTier,
    phoneUseEnabled: phoneUseEnabled ?? this.phoneUseEnabled,
    shareAsRelayNode: shareAsRelayNode ?? this.shareAsRelayNode,
    autoCompactEnabled: autoCompactEnabled ?? this.autoCompactEnabled,
    autoCompactBudgetPercent: clearAutoCompactBudgetPercent
        ? null
        : (autoCompactBudgetPercent ?? this.autoCompactBudgetPercent),
    autoCompactBudgetTokens: clearAutoCompactBudgetTokens
        ? null
        : (autoCompactBudgetTokens ?? this.autoCompactBudgetTokens),
    autoCompactForwardNativeEnv:
        autoCompactForwardNativeEnv ?? this.autoCompactForwardNativeEnv,
  );

  PdaSettings clearPairing() => copyWith(
    token: '',
    deviceId: '',
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'serverUrl': serverUrl,
    'token': token,
    'deviceId': deviceId,
    'deviceName': deviceName,
    'themeMode': themeMode,
    'accentId': accentId,
    'sleepTier': sleepTier,
    'phoneUseEnabled': phoneUseEnabled,
    'shareAsRelayNode': shareAsRelayNode,
    'autoCompactEnabled': autoCompactEnabled,
    if (autoCompactBudgetPercent != null)
      'autoCompactBudgetPercent': autoCompactBudgetPercent,
    if (autoCompactBudgetTokens != null)
      'autoCompactBudgetTokens': autoCompactBudgetTokens,
    'autoCompactForwardNativeEnv': autoCompactForwardNativeEnv,
  };
}

/// Persistence contract for [PdaSettings].
abstract interface class PdaSettingsStore {
  Future<PdaSettings> load();
  Future<void> save(PdaSettings settings);
}

/// Atomic file-backed [PdaSettingsStore] stored inside the platform app
/// support directory.
final class FilePdaSettingsStore implements PdaSettingsStore {
  FilePdaSettingsStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider =
          directoryProvider ?? getApplicationSupportDirectory;

  static const String _fileName = 'pda_settings.json';
  final Future<Directory> Function() _directoryProvider;
  Future<void> _saveQueue = Future<void>.value();
  int _writeSeq = 0;

  Future<File> _resolveFile() async {
    final dir = await _directoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, _fileName));
  }

  @override
  Future<PdaSettings> load() async {
    try {
      final file = await _resolveFile();
      if (!await file.exists()) {
        return const PdaSettings();
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        return PdaSettings.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
    } catch (_) {
      // Fall back cleanly to defaults if settings file is corrupted or absent.
    }
    return const PdaSettings();
  }

  @override
  Future<void> save(PdaSettings settings) {
    final next = _saveQueue.then((_) => _writeAtomic(settings));
    _saveQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writeAtomic(PdaSettings settings) async {
    final file = await _resolveFile();
    final tmp = File('${file.path}.${++_writeSeq}.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(
      settings.toJson(),
    );
    await tmp.writeAsString(encoded, flush: true);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) {
        await file.delete();
      }
      await tmp.rename(file.path);
    }
  }
}

/// In-memory [PdaSettingsStore] for deterministic unit and widget tests.
final class MemoryPdaSettingsStore implements PdaSettingsStore {
  MemoryPdaSettingsStore([PdaSettings initial = const PdaSettings()])
    : _current = initial;

  PdaSettings _current;

  PdaSettings get current => _current;

  @override
  Future<PdaSettings> load() async => _current;

  @override
  Future<void> save(PdaSettings settings) async {
    _current = settings;
  }
}
