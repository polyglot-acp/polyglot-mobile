import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pda_secret_store.dart';
import 'pda_voice_models.dart';

/// Per-model auto-compaction ceiling policy (`ADR 0004`, `ADR 0009 v2`).
///
/// Keyed in [PdaSettings.modelCompactionPolicies] by canonical
/// `agentId::modelId` so models with different context windows maintain
/// independent compaction budgets.
@immutable
final class ModelCompactionPolicy {
  const ModelCompactionPolicy({
    this.enabled = false,
    this.budgetTokens,
    this.budgetPercent,
    this.forwardNativeEnv = true,
  });

  factory ModelCompactionPolicy.fromJson(Map<String, Object?> json) {
    final rawTokens = json['budgetTokens'];
    final parsedTokens = rawTokens is num ? rawTokens.round() : null;
    final tokens = (parsedTokens != null && parsedTokens > 0)
        ? parsedTokens
        : null;
    final rawPct = json['budgetPercent'];
    final parsedPct = rawPct is num ? rawPct.round() : null;
    final percent = (parsedPct != null && parsedPct >= 1 && parsedPct <= 99)
        ? parsedPct
        : null;
    return ModelCompactionPolicy(
      enabled: json['enabled'] == true,
      budgetTokens: tokens,
      budgetPercent: tokens == null ? percent : null,
      forwardNativeEnv: json['forwardNativeEnv'] is bool
          ? json['forwardNativeEnv']! as bool
          : true,
    );
  }

  static const ModelCompactionPolicy nativeDefault = ModelCompactionPolicy();

  final bool enabled;
  final int? budgetTokens;
  final int? budgetPercent;
  final bool forwardNativeEnv;

  bool get isNativeDefault =>
      !enabled && budgetTokens == null && budgetPercent == null;

  bool get hasConfiguredBudget =>
      (budgetTokens != null && budgetTokens! > 0) ||
      (budgetPercent != null && budgetPercent! >= 1 && budgetPercent! <= 99);

  /// Formats the configured threshold for UI chips and input prefill
  /// (for example `"50%"`, `"200k"`, `"1.5m"`), or `""` when unset.
  String formatBudgetLabel() {
    if (budgetTokens != null && budgetTokens! > 0) {
      final t = budgetTokens!;
      if (t >= 1000000) {
        if (t % 1000000 == 0) return '${t ~/ 1000000}m';
        final formatted = (t / 1000000).toStringAsFixed(1);
        return formatted.endsWith('.0')
            ? '${formatted.substring(0, formatted.length - 2)}m'
            : '${formatted}m';
      }
      if (t >= 1000) {
        if (t % 1000 == 0) return '${t ~/ 1000}k';
        final formatted = (t / 1000).toStringAsFixed(1);
        return formatted.endsWith('.0')
            ? '${formatted.substring(0, formatted.length - 2)}k'
            : '${formatted}k';
      }
      return '$t';
    }
    if (budgetPercent != null && budgetPercent! >= 1 && budgetPercent! <= 99) {
      return '$budgetPercent%';
    }
    return '';
  }

  ModelCompactionPolicy copyWith({
    bool? enabled,
    int? budgetTokens,
    bool clearBudgetTokens = false,
    int? budgetPercent,
    bool clearBudgetPercent = false,
    bool? forwardNativeEnv,
  }) => ModelCompactionPolicy(
    enabled: enabled ?? this.enabled,
    budgetTokens: clearBudgetTokens
        ? null
        : (budgetTokens ?? this.budgetTokens),
    budgetPercent: clearBudgetPercent
        ? null
        : (budgetPercent ?? this.budgetPercent),
    forwardNativeEnv: forwardNativeEnv ?? this.forwardNativeEnv,
  );

  /// Parses flexible custom user budget strings such as `"25%"`, `"180k"`,
  /// `"0.5m"`, `"256,000"`, or `"200000"`. Returns `null` when invalid.
  static ({int? tokens, int? percent})? parseCustomBudget(String raw) {
    final trimmed = raw.trim().replaceAll(',', '').replaceAll('_', '');
    if (trimmed.isEmpty) return null;
    if (trimmed.endsWith('%')) {
      final numPart = trimmed.substring(0, trimmed.length - 1).trim();
      final parsed = double.tryParse(numPart);
      if (parsed == null || parsed.isNaN || !parsed.isFinite) return null;
      final pct = parsed.round();
      if (pct < 5 || pct > 99) return null;
      return (tokens: null, percent: pct);
    }
    final lower = trimmed.toLowerCase();
    var multiplier = 1.0;
    var numPart = lower;
    if (lower.endsWith('k')) {
      multiplier = 1000.0;
      numPart = lower.substring(0, lower.length - 1).trim();
    } else if (lower.endsWith('m')) {
      multiplier = 1000000.0;
      numPart = lower.substring(0, lower.length - 1).trim();
    }
    final parsed = double.tryParse(numPart);
    if (parsed == null || parsed.isNaN || !parsed.isFinite || parsed <= 0) {
      return null;
    }
    final tokens = (parsed * multiplier).round();
    if (tokens < 4000 || tokens > 10000000) return null;
    return (tokens: tokens, percent: null);
  }

  /// Wire payload consumed by Rust `acpd-core` (`ADR 0004`).
  ///
  /// When [enabled] is `false` (Native default), omits budget limits and
  /// disables native env forwarding so the provider uses its own ceiling.
  Map<String, Object?> toCompactionPolicyJson() => <String, Object?>{
    'postTurnAutoCompact': enabled,
    if (enabled && budgetTokens != null && budgetTokens! > 0)
      'budgetTokens': budgetTokens,
    if (enabled &&
        budgetTokens == null &&
        budgetPercent != null &&
        budgetPercent! >= 1 &&
        budgetPercent! <= 99)
      'budgetPercent': budgetPercent,
    'forwardNativeEnv': enabled && forwardNativeEnv,
  };

  Map<String, Object?> toJson() => <String, Object?>{
    'enabled': enabled,
    if (budgetTokens != null) 'budgetTokens': budgetTokens,
    if (budgetPercent != null) 'budgetPercent': budgetPercent,
    'forwardNativeEnv': forwardNativeEnv,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ModelCompactionPolicy &&
          enabled == other.enabled &&
          budgetTokens == other.budgetTokens &&
          budgetPercent == other.budgetPercent &&
          forwardNativeEnv == other.forwardNativeEnv;

  @override
  int get hashCode =>
      Object.hash(enabled, budgetTokens, budgetPercent, forwardNativeEnv);
}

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
    this.modelCompactionPolicies = const <String, ModelCompactionPolicy>{},
    bool? showChainOfThought,
    this.sessionChainOfThoughtOverrides = const <String, bool>{},
    this.uiMode = uiModeRoom,
    this.voiceLiveTranscriptEnabled = true,
    this.voiceDirectAudioOnly = false,
    this.voiceSttProvider = kVoiceSttProviderDashScope,
    this.voiceSttModel = kVoiceSttModelQwen3AsrFlash,
    this.voiceSttCustomEndpoint = '',
    this.voiceCacheMaxMb = kDefaultVoiceCacheMaxMb,
    this.spatialWorkspaceEnabled = true,
  }) : showChainOfThoughtOverride = showChainOfThought;

  static const String uiModeRoom = 'room';
  static const String uiModeStudio = 'studio';

  /// Default CoT visibility coupled to [uiMode]: hidden in Room, visible in
  /// Studio.
  static bool defaultCotForUiMode(String uiMode) => uiMode == uiModeStudio;

  factory PdaSettings.fromJson(Map<String, Object?> json) {
    final policies = <String, ModelCompactionPolicy>{};
    final rawPolicies = json['modelCompactionPolicies'];
    if (rawPolicies is Map<Object?, Object?>) {
      for (final entry in rawPolicies.entries) {
        final key = entry.key?.toString().trim() ?? '';
        final val = entry.value;
        if (key.isEmpty || val is! Map<Object?, Object?>) continue;
        final policy = ModelCompactionPolicy.fromJson(
          val.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (!policy.isNativeDefault) {
          policies[key] = policy;
        }
      }
    }

    final cotOverrides = <String, bool>{};
    final rawCotOverrides = json['sessionChainOfThoughtOverrides'];
    if (rawCotOverrides is Map<Object?, Object?>) {
      for (final entry in rawCotOverrides.entries) {
        final key = entry.key?.toString().trim() ?? '';
        final val = entry.value;
        if (key.isEmpty || val is! bool) continue;
        cotOverrides[key] = val;
      }
    }

    // Migrate cleanly from legacy `homeMode` / `sessionUiModes` JSON payloads:
    // prefer `uiMode` when valid, else fall back to `homeMode`, else `'room'`.
    final rawUiMode = json['uiMode'] is String
        ? (json['uiMode']! as String).trim().toLowerCase()
        : null;
    final rawHomeMode = json['homeMode'] is String
        ? (json['homeMode']! as String).trim().toLowerCase()
        : null;
    final resolvedUiMode = switch (rawUiMode) {
      uiModeRoom => uiModeRoom,
      uiModeStudio => uiModeStudio,
      _ => rawHomeMode == uiModeStudio ? uiModeStudio : uiModeRoom,
    };

    // Resolve explicit CoT override:
    // - Explicit `showChainOfThoughtOverride` bool always wins.
    // - When `uiMode` is present in JSON and `showChainOfThought` is a bool,
    //   honor it as an explicit override only if it differs from the mode
    //   default (or preserve explicit override field).
    // - Legacy JSON (no `uiMode` key) previously defaulted `showChainOfThought`
    //   to `true`; preserve an explicit legacy `false` opt-out, while letting
    //   untouched legacy `true` adopt the new mode-coupled default cleanly.
    final hasValidUiMode =
        rawUiMode == uiModeRoom || rawUiMode == uiModeStudio;
    final bool? resolvedCotOverride;
    if (json['showChainOfThoughtOverride'] is bool) {
      resolvedCotOverride = json['showChainOfThoughtOverride']! as bool;
    } else if (hasValidUiMode && json['showChainOfThought'] is bool) {
      resolvedCotOverride = json['showChainOfThought']! as bool;
    } else if (!hasValidUiMode && json['showChainOfThought'] == false) {
      resolvedCotOverride = false;
    } else {
      resolvedCotOverride = null;
    }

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
      modelCompactionPolicies:
          Map<String, ModelCompactionPolicy>.unmodifiable(policies),
      showChainOfThought: resolvedCotOverride,
      sessionChainOfThoughtOverrides: Map<String, bool>.unmodifiable(
        cotOverrides,
      ),
      uiMode: resolvedUiMode,
      voiceLiveTranscriptEnabled: json['voiceLiveTranscriptEnabled'] is bool
          ? json['voiceLiveTranscriptEnabled']! as bool
          : true,
      voiceDirectAudioOnly: json['voiceDirectAudioOnly'] == true,
      voiceSttProvider:
          ((json['voiceSttProvider'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['voiceSttProvider']! as String).trim()
          : kVoiceSttProviderDashScope,
      voiceSttModel:
          ((json['voiceSttModel'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['voiceSttModel']! as String).trim()
          : kVoiceSttModelQwen3AsrFlash,
      voiceSttCustomEndpoint:
          (json['voiceSttCustomEndpoint'] as String?)?.trim() ?? '',
      voiceCacheMaxMb: json['voiceCacheMaxMb'] is num
          ? (json['voiceCacheMaxMb']! as num).round().clamp(50, 4096)
          : kDefaultVoiceCacheMaxMb,
      spatialWorkspaceEnabled: json['spatialWorkspaceEnabled'] is bool
          ? json['spatialWorkspaceEnabled']! as bool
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

  /// Per-model auto-compaction policies keyed by `agentId::modelId`
  /// (`ADR 0009 v2`).
  final Map<String, ModelCompactionPolicy> modelCompactionPolicies;

  /// Optional explicit app-wide CoT visibility override (`null` follows the
  /// active [uiMode] default: hidden in Room, visible in Studio).
  final bool? showChainOfThoughtOverride;

  /// Effective app-wide CoT visibility for sessions without an explicit
  /// per-session override.
  bool get showChainOfThought =>
      showChainOfThoughtOverride ?? defaultCotForUiMode(uiMode);

  /// Per-session CoT visibility overrides keyed by `sessionId`, isolating
  /// individual chats from the global [showChainOfThought] default.
  final Map<String, bool> sessionChainOfThoughtOverrides;

  /// Single unified global interface mode (`'room'` default on phone, or
  /// `'studio'` mission control).
  final String uiMode;

  /// Enables live streaming BYOK STT captions while recording (ADR 0013).
  final bool voiceLiveTranscriptEnabled;

  /// One-tap privacy switch that bypasses external STT completely and sends
  /// direct native audio only.
  final bool voiceDirectAudioOnly;

  /// Selected BYOK streaming STT provider (default: `dashscope_realtime`).
  final String voiceSttProvider;

  /// Selected realtime ASR model for the active STT provider.
  final String voiceSttModel;

  /// Optional custom `wss://` endpoint override (empty = provider default).
  final String voiceSttCustomEndpoint;

  /// Sliding-window local voice cache budget in MiB (default 500 MiB).
  final int voiceCacheMaxMb;

  /// Enables the 2D Spatial Workspace (Sky Islands floating capsules &
  /// Singularity stash) on `ChatScreen`. Defaults to `true`.
  final bool spatialWorkspaceEnabled;

  /// Returns a copy switched to global [mode] (`'room'` or `'studio'`).
  ///
  /// Resets any prior global or per-session CoT overrides so CoT visibility
  /// couples cleanly to the new mode default (`room` -> hidden, `studio` ->
  /// visible), unless an explicit [showCot] override is provided alongside the
  /// switch.
  PdaSettings withUiMode(String mode, {bool? showCot}) {
    final cleanMode = mode.trim().toLowerCase();
    if (cleanMode != uiModeRoom && cleanMode != uiModeStudio) {
      return this;
    }
    final nextOverride = showCot;
    if (uiMode == cleanMode &&
        showChainOfThoughtOverride == nextOverride &&
        sessionChainOfThoughtOverrides.isEmpty) {
      return this;
    }
    return copyWith(
      uiMode: cleanMode,
      showChainOfThought: nextOverride,
      clearShowChainOfThoughtOverride: nextOverride == null,
      sessionChainOfThoughtOverrides: const <String, bool>{},
    );
  }

  /// Resolves the effective CoT visibility for [sessionId], falling back to
  /// the global [showChainOfThought] default when unset or empty.
  bool showChainOfThoughtForSession(String? sessionId) {
    final clean = sessionId?.trim() ?? '';
    if (clean.isEmpty) return showChainOfThought;
    return sessionChainOfThoughtOverrides[clean] ?? showChainOfThought;
  }

  /// Returns a copy with an explicit per-session CoT visibility override set
  /// for [sessionId].
  PdaSettings withSessionChainOfThought(String sessionId, bool visible) {
    final clean = sessionId.trim();
    if (clean.isEmpty) return this;
    if (sessionChainOfThoughtOverrides.containsKey(clean) &&
        sessionChainOfThoughtOverrides[clean] == visible) {
      return this;
    }
    final next = Map<String, bool>.from(sessionChainOfThoughtOverrides)
      ..[clean] = visible;
    return copyWith(
      sessionChainOfThoughtOverrides: Map<String, bool>.unmodifiable(next),
    );
  }

  /// Returns a copy with any stored per-session CoT override removed for
  /// [sessionId].
  PdaSettings withoutSessionChainOfThought(String sessionId) {
    final clean = sessionId.trim();
    if (clean.isEmpty || !sessionChainOfThoughtOverrides.containsKey(clean)) {
      return this;
    }
    final next = Map<String, bool>.from(sessionChainOfThoughtOverrides)
      ..remove(clean);
    return copyWith(
      sessionChainOfThoughtOverrides: Map<String, bool>.unmodifiable(next),
    );
  }

  bool get isPaired => serverUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  /// Canonical storage key for a per-model compaction policy.
  static String compactionModelKey(String agentId, [String? modelId]) {
    final normAgent = agentId.trim();
    final normModel = modelId?.trim() ?? '';
    return normModel.isEmpty ? normAgent : '$normAgent::$normModel';
  }

  /// Splits a stored compaction policy key back into `(agentId, modelId)`.
  static ({String agentId, String? modelId}) parseCompactionModelKey(
    String key,
  ) {
    final idx = key.indexOf('::');
    if (idx < 0) {
      return (agentId: key.trim(), modelId: null);
    }
    final agentId = key.substring(0, idx).trim();
    final modelId = key.substring(idx + 2).trim();
    return (agentId: agentId, modelId: modelId.isEmpty ? null : modelId);
  }

  /// Resolves the exact per-model compaction policy for `(agentId, modelId)`.
  ///
  /// Never falls back from a specific `agentId::modelId` to a bare `agentId`
  /// entry so policies saved for one model never leak across sibling models.
  ModelCompactionPolicy compactionPolicyFor({
    required String agentId,
    String? modelId,
  }) {
    final normAgent = agentId.trim();
    final normModel = modelId?.trim() ?? '';
    if (normAgent.isEmpty || normModel.isEmpty) {
      return ModelCompactionPolicy.nativeDefault;
    }
    final exactKey = compactionModelKey(normAgent, normModel);
    return modelCompactionPolicies[exactKey] ??
        ModelCompactionPolicy.nativeDefault;
  }

  /// Returns a copy with [policy] saved under `agentId::modelId` (preserving
  /// disabled entries that remember a custom threshold so re-enabling restores
  /// it).
  PdaSettings withModelCompactionPolicy({
    required String agentId,
    String? modelId,
    required ModelCompactionPolicy policy,
  }) {
    final normAgent = agentId.trim();
    final normModel = modelId?.trim() ?? '';
    if (normAgent.isEmpty || normModel.isEmpty) return this;
    final key = compactionModelKey(normAgent, normModel);
    final next = Map<String, ModelCompactionPolicy>.from(
      modelCompactionPolicies,
    );
    if (policy.isNativeDefault) {
      next.remove(key);
    } else {
      next[key] = policy;
    }
    return copyWith(
      modelCompactionPolicies: Map<String, ModelCompactionPolicy>.unmodifiable(
        next,
      ),
    );
  }

  /// Returns a copy with the saved model policy at [key] removed.
  PdaSettings withoutModelCompactionPolicy(String key) {
    if (!modelCompactionPolicies.containsKey(key)) return this;
    final next = Map<String, ModelCompactionPolicy>.from(
      modelCompactionPolicies,
    )..remove(key);
    return copyWith(
      modelCompactionPolicies: Map<String, ModelCompactionPolicy>.unmodifiable(
        next,
      ),
    );
  }

  /// Serializes the active compaction policy for `(agentId, modelId)` into the
  /// exact camelCase wire payload consumed by `acpd-core`'s `CompactionPolicy`.
  Map<String, Object?> toCompactionPolicyJson({
    String? agentId,
    String? modelId,
  }) {
    if (agentId != null && agentId.trim().isNotEmpty) {
      return compactionPolicyFor(
        agentId: agentId,
        modelId: modelId,
      ).toCompactionPolicyJson();
    }
    return ModelCompactionPolicy.nativeDefault.toCompactionPolicyJson();
  }

  /// Concise human-readable badge summarizing active custom model policies.
  String get autoCompactSummaryLabel {
    var activeCount = 0;
    for (final policy in modelCompactionPolicies.values) {
      if (policy.enabled && policy.hasConfiguredBudget) {
        activeCount++;
      }
    }
    if (activeCount == 0) return 'Native';
    return '$activeCount custom';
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
    Map<String, ModelCompactionPolicy>? modelCompactionPolicies,
    bool? showChainOfThought,
    bool clearShowChainOfThoughtOverride = false,
    Map<String, bool>? sessionChainOfThoughtOverrides,
    String? uiMode,
    bool? voiceLiveTranscriptEnabled,
    bool? voiceDirectAudioOnly,
    String? voiceSttProvider,
    String? voiceSttModel,
    String? voiceSttCustomEndpoint,
    int? voiceCacheMaxMb,
    bool? spatialWorkspaceEnabled,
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
    modelCompactionPolicies:
        modelCompactionPolicies ?? this.modelCompactionPolicies,
    showChainOfThought: clearShowChainOfThoughtOverride
        ? null
        : (showChainOfThought ?? showChainOfThoughtOverride),
    sessionChainOfThoughtOverrides:
        sessionChainOfThoughtOverrides ?? this.sessionChainOfThoughtOverrides,
    uiMode: uiMode ?? this.uiMode,
    voiceLiveTranscriptEnabled:
        voiceLiveTranscriptEnabled ?? this.voiceLiveTranscriptEnabled,
    voiceDirectAudioOnly: voiceDirectAudioOnly ?? this.voiceDirectAudioOnly,
    voiceSttProvider: voiceSttProvider ?? this.voiceSttProvider,
    voiceSttModel: voiceSttModel ?? this.voiceSttModel,
    voiceSttCustomEndpoint:
        voiceSttCustomEndpoint ?? this.voiceSttCustomEndpoint,
    voiceCacheMaxMb: voiceCacheMaxMb ?? this.voiceCacheMaxMb,
    spatialWorkspaceEnabled:
        spatialWorkspaceEnabled ?? this.spatialWorkspaceEnabled,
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
    if (modelCompactionPolicies.isNotEmpty)
      'modelCompactionPolicies': <String, Object?>{
        for (final entry in modelCompactionPolicies.entries)
          entry.key: entry.value.toJson(),
      },
    'uiMode': uiMode,
    if (showChainOfThoughtOverride != null)
      'showChainOfThoughtOverride': showChainOfThoughtOverride,
    if (sessionChainOfThoughtOverrides.isNotEmpty)
      'sessionChainOfThoughtOverrides': sessionChainOfThoughtOverrides,
    'voiceLiveTranscriptEnabled': voiceLiveTranscriptEnabled,
    'voiceDirectAudioOnly': voiceDirectAudioOnly,
    'voiceSttProvider': voiceSttProvider,
    'voiceSttModel': voiceSttModel,
    if (voiceSttCustomEndpoint.trim().isNotEmpty)
      'voiceSttCustomEndpoint': voiceSttCustomEndpoint.trim(),
    'voiceCacheMaxMb': voiceCacheMaxMb,
    'spatialWorkspaceEnabled': spatialWorkspaceEnabled,
  };
}

/// Persistence contract for [PdaSettings].
abstract interface class PdaSettingsStore {
  Future<PdaSettings> load();
  Future<void> save(PdaSettings settings);
}

/// Atomic file-backed [PdaSettingsStore] stored inside the platform app
/// support directory, with optional hardware-backed secret encryption for
/// [PdaSettings.token].
final class FilePdaSettingsStore implements PdaSettingsStore {
  FilePdaSettingsStore({
    Future<Directory> Function()? directoryProvider,
    PdaSecretCipher? secretCipher,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationSupportDirectory,
       _secretCipher = secretCipher ?? AndroidKeystoreSecretCipher();

  static const String _fileName = 'pda_settings.json';
  final Future<Directory> Function() _directoryProvider;
  final PdaSecretCipher _secretCipher;
  Future<void> _saveQueue = Future<void>.value();
  int _writeSeq = 0;

  Future<File> _resolveFile() async {
    final dir = await _directoryProvider();
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, _fileName));
  }

  @override
  Future<PdaSettings> load() async {
    final File file;
    try {
      file = await _resolveFile();
      if (!file.existsSync()) {
        return const PdaSettings();
      }
    } catch (_) {
      return const PdaSettings();
    }

    final Object? decoded;
    try {
      final raw = await file.readAsString();
      decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        await backupCorruptJsonFile(file);
        return const PdaSettings();
      }
    } on FormatException {
      await backupCorruptJsonFile(file);
      return const PdaSettings();
    } catch (_) {
      return const PdaSettings();
    }

    final settings = PdaSettings.fromJson(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
    final rawToken = settings.token;
    if (rawToken.isEmpty) {
      return settings;
    }

    if (_secretCipher.isEncrypted(rawToken)) {
      try {
        final decrypted = await _secretCipher.decrypt(rawToken);
        return settings.copyWith(token: decrypted);
      } catch (err) {
        debugPrint('[FilePdaSettingsStore] Failed decrypting token: $err');
        return settings.copyWith(token: '');
      }
    }

    // Legacy plaintext token on disk: keep decrypted value in memory and
    // transparently migrate disk file to encrypted format once.
    if (await _secretCipher.isAvailable()) {
      try {
        await save(settings);
      } catch (err) {
        debugPrint(
          '[FilePdaSettingsStore] Plaintext token migration skipped: $err',
        );
      }
    }
    return settings;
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
    final json = settings.toJson();
    if (settings.token.isNotEmpty && await _secretCipher.isAvailable()) {
      json['token'] = await _secretCipher.encrypt(settings.token);
    }
    final encoded = const JsonEncoder.withIndent('  ').convert(json);
    await tmp.writeAsString(encoded, flush: true);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      if (file.existsSync()) {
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
