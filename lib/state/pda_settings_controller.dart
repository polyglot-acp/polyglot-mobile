import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_room_pack_loader.dart';
import 'pda_settings_store.dart';

/// Discovered local `(agentId, modelId)` choice presented in Auto-Compact
/// settings (`ADR 0009 v2`).
typedef LocalCompactionModelOption = ({
  String agentId,
  String agentName,
  String modelId,
  String modelLabel,
});

/// Owns persisted [PdaSettings], Room/Studio UI mode arbitration, optional
/// `room_pack.json` reload notifications, and per-model compaction policies.
final class PdaSettingsController {
  PdaSettingsController({
    required this._settingsStore,
    required this._roomPackLoader,
    required this._clock,
    required this._isDisposed,
    required this._notifySettingsChanged,
    required this._onSleepTierChanged,
    required this._onPhoneUseWillApply,
    required this._onPhoneUseSaved,
    required this._onCompactionPolicyChanged,
    required this._onShareAsRelayNodeDisabled,
    required this._onShareAsRelayNodeSaved,
    this._onIrohRelayUrlChanged,
    required this._isLocalNode,
    required this._agentsForNode,
    required this._cachedConfigOptionsForAgent,
    required this._mirrors,
  }) {
    _lastNotifiedRoomPack = _roomPackLoader.currentPack;
  }

  /// Window during which non-forced `polyglot_set_ui_mode` MCP calls defer to
  /// a recent manual user mode toggle.
  static const Duration manualUiModeRespectWindow = Duration(seconds: 120);

  final PdaSettingsStore _settingsStore;
  final PdaRoomPackLoader _roomPackLoader;
  final DateTime Function() _clock;
  final bool Function() _isDisposed;
  final VoidCallback _notifySettingsChanged;
  final void Function(PdaSleepTier tier) _onSleepTierChanged;
  final void Function(bool enabled) _onPhoneUseWillApply;
  final void Function(bool enabled) _onPhoneUseSaved;
  final void Function(String? agentId, String? modelId)
  _onCompactionPolicyChanged;
  final VoidCallback _onShareAsRelayNodeDisabled;
  final Future<void> Function(bool enabled) _onShareAsRelayNodeSaved;
  final Future<void> Function(String normalizedUrl)? _onIrohRelayUrlChanged;
  final bool Function(String nodeId) _isLocalNode;
  final List<HubRemoteAgent> Function(String nodeId) _agentsForNode;
  final List<HubRemoteConfigOption> Function(String nodeId, String agentId)
  _cachedConfigOptionsForAgent;
  final Iterable<RemoteSessionMirror> Function() _mirrors;

  PdaSettings _settings = const PdaSettings();
  DateTime? _manualUiModeAt;
  String? _lastManualUiMode;
  PdaRoomPackData? _lastNotifiedRoomPack;

  PdaSettings get settings => _settings;
  PdaRoomPackData? get roomPack => _roomPackLoader.currentPack;
  String get uiMode => _settings.uiMode;
  bool get isRoomMode => _settings.uiMode == PdaSettings.uiModeRoom;
  bool get isStudioMode => _settings.uiMode == PdaSettings.uiModeStudio;
  bool get spatialWorkspaceEnabled => _settings.spatialWorkspaceEnabled;
  DateTime? get manualUiModeAt => _manualUiModeAt;
  String? get lastManualUiMode => _lastManualUiMode;
  PdaSleepTier get sleepTier => PdaSleepTier.fromId(_settings.sleepTier);
  bool get isPaired => _settings.isPaired;
  bool get shareAsRelayNode => _settings.shareAsRelayNode;
  String get irohRelayUrl => _settings.irohRelayUrl;
  bool get phoneUseEnabled => _settings.phoneUseEnabled;

  /// Unified local node identity covering both the embedded engine ID
  /// (`android-local`) and the paired Relay Hub `deviceId` (when paired).
  LocalNodeIdentity get localNodeIdentity => LocalNodeIdentity(
    localEngineNodeId: kLocalPhoneNodeId,
    pairedDeviceId: _settings.deviceId,
  );

  Future<PdaSettings> loadInitialSettings() async {
    _settings = await _settingsStore.load();
    return _settings;
  }

  void replaceSettings(PdaSettings next) {
    _settings = next;
  }

  Future<void> saveSettings([PdaSettings? next]) {
    if (next != null) {
      _settings = next;
    }
    return _settingsStore.save(_settings);
  }

  /// Updates the user's preferred Android sleep / OOM protection tier (`L0`–`L3`).
  Future<void> setSleepTier(PdaSleepTier tier) async {
    if (_settings.sleepTier == tier.id) return;
    _settings = _settings.copyWith(sleepTier: tier.id);
    _onSleepTierChanged(tier);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  Future<void> setThemeMode(String themeMode) async {
    if (_settings.themeMode == themeMode) return;
    _settings = _settings.copyWith(themeMode: themeMode);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  Future<void> setAccentId(String accentId) async {
    if (_settings.accentId == accentId) return;
    _settings = _settings.copyWith(accentId: accentId);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Toggles the Spatial Workspace (Sky Islands) floating physics layer and
  /// cross-session Singularity stash on `ChatScreen`.
  Future<void> setSpatialWorkspaceEnabled(bool enabled) async {
    if (_settings.spatialWorkspaceEnabled == enabled) return;
    _settings = _settings.copyWith(spatialWorkspaceEnabled: enabled);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Persists the unified global interface mode (`'room'` or `'studio'`).
  Future<void> setUiMode(String mode, {bool isManual = true}) async {
    final clean = mode.trim().toLowerCase();
    if (clean != PdaSettings.uiModeRoom && clean != PdaSettings.uiModeStudio) {
      return;
    }
    if (isManual) {
      _manualUiModeAt = _clock();
      _lastManualUiMode = clean;
    }
    final next = _settings.withUiMode(clean);
    if (identical(next, _settings)) return;
    _settings = next;
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Convenience toggle flipping global [uiMode] between `'room'` and
  /// `'studio'`.
  Future<void> toggleUiMode({bool isManual = true}) => setUiMode(
    isRoomMode ? PdaSettings.uiModeStudio : PdaSettings.uiModeRoom,
    isManual: isManual,
  );

  /// Executes a `polyglot_set_ui_mode` MCP request with manual-override
  /// respect semantics.
  Future<Map<String, Object?>> setUiModeFromMcp({
    required String mode,
    bool force = false,
  }) async {
    final clean = mode.trim().toLowerCase();
    final previousMode = _settings.uiMode;
    if (clean != PdaSettings.uiModeRoom && clean != PdaSettings.uiModeStudio) {
      return <String, Object?>{
        'ok': false,
        'applied': false,
        'changed': false,
        'reason': 'invalid_mode',
        'currentMode': previousMode,
      };
    }
    final manualAt = _manualUiModeAt;

    if (!force && manualAt != null) {
      final elapsed = _clock().difference(manualAt);
      if (!elapsed.isNegative && elapsed < manualUiModeRespectWindow) {
        return <String, Object?>{
          'ok': true,
          'applied': false,
          'changed': false,
          'reason': 'recent_manual_override',
          'currentMode': previousMode,
          'manualOverrideAgeSeconds': elapsed.inSeconds,
          if (_lastManualUiMode != null) 'lastManualUiMode': _lastManualUiMode,
        };
      }
    }

    await setUiMode(clean, isManual: false);
    final currentMode = _settings.uiMode;
    return <String, Object?>{
      'ok': true,
      'applied': true,
      'changed': previousMode != currentMode,
      'currentMode': currentMode,
      'previousMode': previousMode,
      if (force) 'forced': true,
    };
  }

  /// Silently checks the optional local `room_pack.json` overlay (following
  /// symlinks) and reloads only when the resolved target path, mtime, or byte
  /// size changed, notifying UI listeners once per actual pack transition.
  Future<bool> refreshRoomPack() async {
    if (_isDisposed()) return false;
    final changed = await _roomPackLoader.reloadIfChanged();
    if (_isDisposed()) return false;
    final current = _roomPackLoader.currentPack;
    final notified = current != _lastNotifiedRoomPack;
    if (notified) {
      _lastNotifiedRoomPack = current;
      _notifySettingsChanged();
    }
    return changed || notified;
  }

  Future<void> setPhoneUseEnabled(bool enabled) async {
    if (_settings.phoneUseEnabled == enabled) return;
    _settings = _settings.copyWith(phoneUseEnabled: enabled);
    _onPhoneUseWillApply(enabled);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
    _onPhoneUseSaved(enabled);
  }

  /// Saves a per-model Auto-Compact policy (`ADR 0004`, `ADR 0009 v2`) under
  /// `agentId::modelId` and immediately pushes it to matching local sessions.
  Future<void> setModelCompactionPolicy({
    required String agentId,
    required String modelId,
    required ModelCompactionPolicy policy,
  }) async {
    final cleanAgent = agentId.trim();
    final cleanModel = modelId.trim();
    if (cleanAgent.isEmpty || cleanModel.isEmpty) return;
    _settings = _settings.withModelCompactionPolicy(
      agentId: cleanAgent,
      modelId: cleanModel,
      policy: policy,
    );
    _onCompactionPolicyChanged(cleanAgent, cleanModel);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Removes a saved per-model Auto-Compact policy by its canonical key
  /// (`agentId::modelId`) and reverts matching local sessions to provider
  /// native compaction.
  Future<void> removeModelCompactionPolicy(String key) async {
    final cleanKey = key.trim();
    if (cleanKey.isEmpty) return;
    final parts = PdaSettings.parseCompactionModelKey(cleanKey);
    _settings = _settings.withoutModelCompactionPolicy(cleanKey);
    _onCompactionPolicyChanged(parts.agentId, parts.modelId);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Discovers known `(agentId, modelId)` pairs available on this phone from
  /// local provider metadata, cached ACP `configOptions`, and observed local
  /// session mirrors so Settings can offer a per-model `+ Add model` picker.
  List<LocalCompactionModelOption> discoverLocalCompactionModels() {
    final out = <LocalCompactionModelOption>[];
    final seen = <String>{};
    final agentNames = <String, String>{};

    void addModel({
      required String agentId,
      required String agentName,
      required String modelId,
      String? modelLabel,
    }) {
      final cleanAgent = agentId.trim();
      final cleanModel = modelId.trim();
      if (cleanAgent.isEmpty || cleanModel.isEmpty) return;
      final key = PdaSettings.compactionModelKey(cleanAgent, cleanModel);
      if (!seen.add(key)) return;
      final label = (modelLabel != null && modelLabel.trim().isNotEmpty)
          ? modelLabel.trim()
          : cleanModel;
      out.add((
        agentId: cleanAgent,
        agentName: agentName.trim().isNotEmpty ? agentName.trim() : cleanAgent,
        modelId: cleanModel,
        modelLabel: label,
      ));
    }

    void collectFromOptions({
      required String agentId,
      required String agentName,
      required List<HubRemoteConfigOption> options,
    }) {
      for (final opt in options) {
        final isModel =
            opt.category?.trim().toLowerCase() == 'model' ||
            opt.id.trim().toLowerCase() == 'model';
        if (!isModel) continue;
        for (final choice in opt.options) {
          addModel(
            agentId: agentId,
            agentName: agentName,
            modelId: choice.value,
            modelLabel: choice.name,
          );
        }
        if (opt.currentValue.trim().isNotEmpty) {
          addModel(
            agentId: agentId,
            agentName: agentName,
            modelId: opt.currentValue,
          );
        }
      }
    }

    final localAgents = _agentsForNode(kLocalPhoneNodeId);
    for (final agent in localAgents) {
      final agentName = agent.name.trim().isNotEmpty
          ? agent.name.trim()
          : agent.id;
      agentNames[agent.id] = agentName;
      collectFromOptions(
        agentId: agent.id,
        agentName: agentName,
        options: _cachedConfigOptionsForAgent(kLocalPhoneNodeId, agent.id),
      );
      for (final modelKey in agent.modelConfigOptions.keys) {
        addModel(agentId: agent.id, agentName: agentName, modelId: modelKey);
      }
    }

    for (final mirror in _mirrors()) {
      if (!_isLocalNode(mirror.nodeId)) continue;
      final agentId = mirror.header?.agentId.trim() ?? '';
      if (agentId.isEmpty) continue;
      final agentName = agentNames[agentId] ?? agentId;
      collectFromOptions(
        agentId: agentId,
        agentName: agentName,
        options: mirror.configOptions,
      );
    }

    return List<LocalCompactionModelOption>.unmodifiable(out);
  }

  /// Toggles exposing this phone's embedded `acpd-ffi` engine as a controllable
  /// Relay Node on the paired Hub (`node.register`).
  Future<void> setShareAsRelayNode(bool enabled) async {
    if (_settings.shareAsRelayNode == enabled) return;
    _settings = _settings.copyWith(shareAsRelayNode: enabled);
    if (!enabled) {
      _onShareAsRelayNodeDisabled();
    }
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
    if (!_settings.isPaired) return;
    await _onShareAsRelayNodeSaved(enabled);
  }

  /// Validates and persists the optional self-hosted `https://` `iroh-relay`
  /// URL override (`PLG-43`), triggering immediate iroh endpoint teardown /
  /// rebind when the normalized URL changes.
  ///
  /// Passing an empty or whitespace string clears the override. Throws
  /// [ArgumentError] if [rawUrl] is non-empty and fails strict `https://`
  /// validation.
  Future<void> setIrohRelayUrl(String rawUrl) async {
    final normalized = PdaSettings.validateIrohRelayUrl(rawUrl);
    if (_settings.irohRelayUrl == normalized) return;
    _settings = _settings.copyWith(irohRelayUrl: normalized);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
    if (_isDisposed()) return;
    final callback = _onIrohRelayUrlChanged;
    if (callback != null) {
      await callback(normalized);
    }
  }

  /// Returns the persisted default execution provider ID for [nodeId], or
  /// `null` when unset.
  String? preferredAgentForNode(String nodeId) =>
      _settings.preferredAgentForNode(nodeId);

  /// Persists [agentId] as the default execution provider for [nodeId] (or
  /// clears it when [agentId] is `null`/blank).
  Future<void> setPreferredAgentForNode(String nodeId, String? agentId) async {
    final next = _settings.withPreferredAgentForNode(nodeId, agentId);
    if (identical(next, _settings)) return;
    _settings = next;
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }
}
