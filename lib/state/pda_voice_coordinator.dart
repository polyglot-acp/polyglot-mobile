import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_attachments.dart';
import 'pda_session_mirror.dart';
import 'pda_settings_store.dart';
import 'pda_voice_audio_bridge.dart';
import 'pda_voice_context_extractor.dart';
import 'pda_voice_models.dart';
import 'pda_voice_secret_store.dart';
import 'pda_voice_store.dart';
import 'pda_voice_stt.dart';

/// Coordinates voice settings, BYOK STT secret lifecycle, native audio
/// playback state, and multimodal voice message dispatch (`ADR 0013`).
final class PdaVoiceCoordinator {
  PdaVoiceCoordinator({
    required this._voiceStore,
    required this._voiceSecretStore,
    required this._voiceAudioBridge,
    required this._voiceSttConnectorOverride,
    required this._isDisposed,
    required this._getSettings,
    required this._setSettings,
    required this._saveSettings,
    required this._notifySettingsChanged,
    required this._isLocalNode,
    required this._mirrorFor,
    required this._uploadAttachmentToRemoteNode,
    required this._sendMessage,
  }) {
    _voicePlaybackSub = _voiceAudioBridge.playbackStates.listen((state) {
      if (_isDisposed()) return;
      if (state.status == 'completed' ||
          state.status == 'stopped' ||
          state.status == 'error') {
        _voicePlaybackNotifier.value = PdaVoicePlaybackState.idle;
      } else {
        _voicePlaybackNotifier.value = state;
      }
    });
  }

  final PdaVoiceStore _voiceStore;
  final PdaVoiceSecretStore _voiceSecretStore;
  final PdaVoiceAudioBridge _voiceAudioBridge;
  final VoiceWebSocketConnector? _voiceSttConnectorOverride;
  final bool Function() _isDisposed;
  final PdaSettings Function() _getSettings;
  final void Function(PdaSettings next) _setSettings;
  final Future<void> Function(PdaSettings next) _saveSettings;
  final VoidCallback _notifySettingsChanged;
  final bool Function(String nodeId) _isLocalNode;
  final RemoteSessionMirror? Function(String nodeId, String sessionId)
  _mirrorFor;
  final Future<HubFileTransferResultFile> Function({
    required String nodeId,
    required String sessionId,
    required String localPath,
    required String filename,
    String? mimeType,
  })
  _uploadAttachmentToRemoteNode;
  final Future<void> Function({
    required String nodeId,
    required String sessionId,
    required String rawInput,
    List<Map<String, Object?>> attachments,
    String dispatchMode,
  })
  _sendMessage;

  final ValueNotifier<PdaVoicePlaybackState> _voicePlaybackNotifier =
      ValueNotifier<PdaVoicePlaybackState>(PdaVoicePlaybackState.idle);
  final ValueNotifier<int> _voiceCancelEpoch = ValueNotifier<int>(0);
  late final StreamSubscription<PdaVoicePlaybackState> _voicePlaybackSub;
  String _voiceSttApiKey = '';

  PdaVoiceAudioBridge get voiceAudioBridge => _voiceAudioBridge;
  ValueListenable<int> get voiceCancelEpoch => _voiceCancelEpoch;

  /// Returns true when a BYOK STT API key is currently configured.
  bool get hasVoiceSttApiKey => _voiceSttApiKey.trim().isNotEmpty;

  /// Safe masked preview of the stored BYOK API key for Settings display.
  String get voiceSttApiKeyMasked => maskVoiceApiKey(_voiceSttApiKey);

  /// True when live streaming STT should activate during voice capture.
  bool get isVoiceLiveSttReady {
    final settings = _getSettings();
    return !settings.voiceDirectAudioOnly &&
        settings.voiceLiveTranscriptEnabled &&
        hasVoiceSttApiKey;
  }

  /// Current active audio playback state (`idle`, `playing`, `paused`, ...).
  PdaVoicePlaybackState get voicePlaybackState => _voicePlaybackNotifier.value;

  /// Dedicated listenable for 100 ms playback progress ticks so only voice
  /// bubbles rebuild during playback.
  ValueListenable<PdaVoicePlaybackState> get voicePlaybackListenable =>
      _voicePlaybackNotifier;

  Future<void> initVoiceState() async {
    try {
      final loadedKey = await _voiceSecretStore.loadApiKey();
      if (_isDisposed()) return;
      _voiceSttApiKey = loadedKey;
      await _voiceStore.load();
      if (_isDisposed()) return;
      await _voiceStore.setMaxBudgetBytes(
        _getSettings().voiceCacheMaxMb * 1024 * 1024,
      );
      if (!_isDisposed()) {
        _notifySettingsChanged();
      }
    } catch (_) {
      // Best-effort startup load; safe when path_provider is absent in tests.
    }
  }

  void handleAppBackgrounded() {
    _voiceCancelEpoch.value++;
    unawaited(stopVoicePlayback());
    unawaited(_voiceAudioBridge.cancelRecording());
  }

  Future<void> setVoiceLiveTranscriptEnabled(bool enabled) async {
    final current = _getSettings();
    if (current.voiceLiveTranscriptEnabled == enabled) return;
    final next = current.copyWith(voiceLiveTranscriptEnabled: enabled);
    _setSettings(next);
    _notifySettingsChanged();
    await _saveSettings(next);
  }

  Future<void> setVoiceDirectAudioOnly(bool enabled) async {
    final current = _getSettings();
    if (current.voiceDirectAudioOnly == enabled) return;
    final next = current.copyWith(voiceDirectAudioOnly: enabled);
    _setSettings(next);
    _notifySettingsChanged();
    await _saveSettings(next);
  }

  Future<void> setVoiceSttProvider(String providerId) async {
    final current = _getSettings();
    final provider = VoiceSttProviderRegistry.instance.resolveOrDefault(
      providerId,
    );
    final nextModel = provider.models.any((m) => m.id == current.voiceSttModel)
        ? current.voiceSttModel
        : provider.defaultModel;
    if (current.voiceSttProvider == provider.id &&
        current.voiceSttModel == nextModel) {
      return;
    }
    final next = current.copyWith(
      voiceSttProvider: provider.id,
      voiceSttModel: nextModel,
    );
    _setSettings(next);
    _notifySettingsChanged();
    await _saveSettings(next);
  }

  Future<void> setVoiceSttModel(String model) async {
    final current = _getSettings();
    final provider = VoiceSttProviderRegistry.instance.resolveOrDefault(
      current.voiceSttProvider,
    );
    final clean = model.trim();
    final normalized = provider.models.any((m) => m.id == clean)
        ? clean
        : provider.defaultModel;
    if (current.voiceSttModel == normalized) return;
    final next = current.copyWith(voiceSttModel: normalized);
    _setSettings(next);
    _notifySettingsChanged();
    await _saveSettings(next);
  }

  /// Sets or clears the optional custom `wss://` STT endpoint override.
  ///
  /// Throws [FormatException] when non-empty and not a valid `wss://` URL.
  Future<void> setVoiceSttCustomEndpoint(String rawUrl) async {
    final validated = validateVoiceSttCustomEndpoint(rawUrl);
    final normalized = validated?.toString() ?? '';
    final current = _getSettings();
    if (current.voiceSttCustomEndpoint == normalized) return;
    final next = current.copyWith(voiceSttCustomEndpoint: normalized);
    _setSettings(next);
    _notifySettingsChanged();
    await _saveSettings(next);
  }

  Future<void> setVoiceCacheMaxMb(int maxMb) async {
    final clamped = maxMb.clamp(50, 4096);
    final current = _getSettings();
    if (current.voiceCacheMaxMb == clamped) return;
    final next = current.copyWith(voiceCacheMaxMb: clamped);
    _setSettings(next);
    await _voiceStore.setMaxBudgetBytes(clamped * 1024 * 1024);
    _notifySettingsChanged();
    await _saveSettings(next);
  }

  /// Encrypts and persists the BYOK STT API key in Android Keystore.
  /// Never writes plaintext into `pda_settings.json` or diagnostics logs.
  Future<void> saveVoiceSttApiKey(String rawKey) async {
    final clean = rawKey.trim();
    if (clean.isEmpty) {
      await clearVoiceSttApiKey();
      return;
    }
    await _voiceSecretStore.saveApiKey(clean);
    _voiceSttApiKey = clean;
    _notifySettingsChanged();
  }

  /// Clears the stored BYOK STT API key.
  Future<void> clearVoiceSttApiKey() async {
    await _voiceSecretStore.clearApiKey();
    _voiceSttApiKey = '';
    _notifySettingsChanged();
  }

  /// Creates a live BYOK [PdaVoiceSttSession] pre-seeded with deterministic
  /// L0/L1 technical context extracted from the last 6 turns of `(nodeId, sessionId)`.
  ///
  /// Returns `null` when Direct Audio Only is enabled, live transcript is
  /// toggled off, or no BYOK API key is configured.
  PdaVoiceSttSession? createVoiceSttSessionFor(
    String nodeId,
    String sessionId,
  ) {
    if (!isVoiceLiveSttReady) return null;
    final mirror = _mirrorFor(nodeId, sessionId);
    final entries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
    final recentTexts = <String>[];
    for (var i = entries.length - 1; i >= 0 && recentTexts.length < 6; i--) {
      final entry = entries[i];
      if (isUserTranscriptEntryType(entry.type) ||
          isAssistantTranscriptEntryType(entry.type)) {
        final t = entry.text.trim();
        if (t.isNotEmpty) {
          recentTexts.add(t);
        }
      }
    }
    final sidecar = PdaVoiceContextExtractor.extract(
      workspacePath: mirror?.header?.workspacePath,
      recentTurnTexts: recentTexts.reversed.toList(growable: false),
    );
    final settings = _getSettings();
    return PdaVoiceSttSession(
      apiKey: _voiceSttApiKey,
      providerId: settings.voiceSttProvider,
      model: settings.voiceSttModel,
      corpusText: sidecar.corpusText,
      customEndpointUrl: settings.voiceSttCustomEndpoint,
      webSocketConnector: _voiceSttConnectorOverride,
    );
  }

  /// Toggles play/pause for a recorded voice message (single-active-player
  /// guarantee enforced natively and mirrored here).
  Future<void> toggleVoicePlayback({
    required String voiceId,
    required String localPath,
  }) async {
    final current = _voicePlaybackNotifier.value;
    if (current.isPlayingVoice(voiceId)) {
      await _voiceAudioBridge.pauseAudio();
      return;
    }
    if (current.isPausedVoice(voiceId)) {
      await _voiceAudioBridge.resumeAudio();
      return;
    }
    await _voiceAudioBridge.playAudio(voiceId: voiceId, path: localPath);
    unawaited(_voiceStore.recordPlayback(voiceId));
  }

  Future<void> seekVoicePlayback(String voiceId, int positionMs) async {
    if (_voicePlaybackNotifier.value.voiceId != voiceId) return;
    await _voiceAudioBridge.seekAudio(positionMs);
  }

  Future<void> stopVoicePlayback() async {
    await _voiceAudioBridge.stopAudio();
    _voicePlaybackNotifier.value = PdaVoicePlaybackState.idle;
  }

  Future<void> toggleVoicePin(String voiceId) async {
    await _voiceStore.togglePin(voiceId);
    _notifySettingsChanged();
  }

  /// Uploads a newly recorded [artifact] to a remote node when required,
  /// dispatches it as a first-class audio attachment + transcript prompt
  /// (optionally bundled with [extraAttachments] and [companionText]), and
  /// then persists it into [PdaVoiceStore] with self-eviction protection.
  ///
  /// If upload or message dispatch fails, rolls back cleanly by deleting the
  /// orphan audio file on disk without leaving stale metadata in [PdaVoiceStore].
  Future<PdaVoiceRecord> sendVoiceMessage({
    required String nodeId,
    required String sessionId,
    required VoiceRecordingArtifact artifact,
    required String transcript,
    required VoiceTranscriptSource transcriptSource,
    List<Map<String, Object?>> extraAttachments =
        const <Map<String, Object?>>[],
    String companionText = '',
    String dispatchMode = 'normal',
    bool deleteArtifactOnFailure = true,
  }) async {
    final now = DateTime.now().toUtc();
    final shortHash = artifact.sha256.length >= 12
        ? artifact.sha256.substring(0, 12)
        : '${now.microsecondsSinceEpoch}';
    final voiceId = 'voice_${shortHash}_${now.millisecondsSinceEpoch}';
    final cleanTranscript = transcript.trim();
    final cleanCompanion = companionText.trim();

    final record = PdaVoiceRecord(
      voiceId: voiceId,
      sessionId: sessionId,
      nodeId: nodeId,
      localPath: artifact.localPath,
      storageState: VoiceStorageState.hot,
      codec: artifact.codec,
      mimeType: artifact.mimeType,
      durationMs: artifact.durationMs,
      byteSize: artifact.byteSize,
      waveformPeaks: artifact.waveformPeaks,
      transcript: cleanTranscript,
      transcriptSource: transcriptSource,
      createdAt: now,
      lastPlayedAt: now,
    );

    final isLocal = _isLocalNode(nodeId);
    try {
      String targetPath = artifact.localPath;
      if (!isLocal) {
        final uploaded = await _uploadAttachmentToRemoteNode(
          nodeId: nodeId,
          sessionId: sessionId,
          localPath: artifact.localPath,
          filename: artifact.fileName,
          mimeType: artifact.mimeType,
        );
        targetPath = uploaded.resolvedPath;
      }

      final pending = PdaPendingAttachment(
        id: voiceId,
        kind: 'audio',
        displayName: artifact.fileName,
        mimeType: artifact.mimeType,
        byteSize: artifact.byteSize,
        localPath: artifact.localPath,
        remotePath: isLocal ? null : targetPath,
        durationMs: artifact.durationMs,
        voiceId: voiceId,
      );
      final wire = pending.toWireJson(isLocal: isLocal);
      final mergedAttachments = <Map<String, Object?>>[
        ...extraAttachments,
        ?wire,
      ];
      final combinedText =
          cleanCompanion.isNotEmpty && cleanTranscript.isNotEmpty
          ? '$cleanCompanion\n\n$cleanTranscript'
          : (cleanCompanion.isNotEmpty ? cleanCompanion : cleanTranscript);
      final promptText = formatVoicePromptPayload(
        transcript: combinedText,
        audioPath: targetPath,
        durationLabel: record.durationLabel,
        codec: record.codec,
      );

      await _sendMessage(
        nodeId: nodeId,
        sessionId: sessionId,
        rawInput: promptText,
        attachments: mergedAttachments,
        dispatchMode: dispatchMode,
      );
    } catch (_) {
      if (deleteArtifactOnFailure) {
        await _deleteVoiceArtifactQuietly(artifact.localPath);
      }
      rethrow;
    }

    await _voiceStore.upsert(record, protectRecord: true);
    return record;
  }

  Future<void> _deleteVoiceArtifactQuietly(String path) async {
    final clean = path.trim();
    if (clean.isEmpty) return;
    try {
      final file = File(clean);
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Releases playback subscriptions and notifiers owned by this coordinator.
  ///
  /// Ownership and disposal of [PdaVoiceStore] remains with the composition root.
  void dispose() {
    unawaited(_voicePlaybackSub.cancel());
    _voicePlaybackNotifier.dispose();
    _voiceCancelEpoch.dispose();
  }
}

/// Builds the multimodal prompt payload delivered to the ACP agent so it gets
/// both the finalized transcript (when available) and an explicit native-audio
/// `read_file` + `AudioOptions` hint referencing [audioPath].
String formatVoicePromptPayload({
  required String transcript,
  required String audioPath,
  required String durationLabel,
  required String codec,
}) {
  final clean = transcript.trim();
  final note =
      '[Voice message attached: $audioPath ($durationLabel, $codec). '
      'Inspect the raw audio natively with read_file + AudioOptions when tone or exact phrasing matters.]';
  if (clean.isEmpty) {
    return '[Voice message attached: $audioPath ($durationLabel, $codec). '
        'No external transcript was generated; listen to this audio file natively using read_file with AudioOptions.]';
  }
  return '$clean\n\n$note';
}

/// Strips the synthetic `[Voice message attached: ...]` agent-guidance footer
/// for clean UI rendering inside `TranscriptEntryCard` when an audio bubble is
/// already displayed.
String stripVoicePromptFooter(String rawText) {
  final idx = rawText.lastIndexOf('[Voice message attached:');
  if (idx < 0) return rawText.trim();
  return rawText.substring(0, idx).trim();
}
