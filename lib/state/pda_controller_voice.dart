part of 'pda_controller.dart';

/// Voice settings, BYOK secret key lifecycle, native audio playback, and
/// multimodal voice dispatch for [PdaController] (ADR 0013).
extension PdaControllerVoice on PdaController {
  /// Returns true when a BYOK DashScope STT API key is currently configured.
  bool get hasVoiceSttApiKey => _voiceSttApiKey.trim().isNotEmpty;

  /// Safe masked preview of the stored BYOK API key for Settings display.
  String get voiceSttApiKeyMasked => maskVoiceApiKey(_voiceSttApiKey);

  /// True when live streaming STT should activate during voice capture.
  bool get isVoiceLiveSttReady =>
      !_settings.voiceDirectAudioOnly &&
      _settings.voiceLiveTranscriptEnabled &&
      hasVoiceSttApiKey;

  /// Current active audio playback state (`idle`, `playing`, `paused`, ...).
  PdaVoicePlaybackState get voicePlaybackState => _voicePlaybackNotifier.value;

  /// Dedicated listenable for 100 ms playback progress ticks so only voice
  /// bubbles rebuild during playback.
  ValueListenable<PdaVoicePlaybackState> get voicePlaybackListenable =>
      _voicePlaybackNotifier;

  Future<void> setVoiceLiveTranscriptEnabled(bool enabled) async {
    if (_settings.voiceLiveTranscriptEnabled == enabled) return;
    _settings = _settings.copyWith(voiceLiveTranscriptEnabled: enabled);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  Future<void> setVoiceDirectAudioOnly(bool enabled) async {
    if (_settings.voiceDirectAudioOnly == enabled) return;
    _settings = _settings.copyWith(voiceDirectAudioOnly: enabled);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  Future<void> setVoiceSttModel(String model) async {
    final normalized = model == kVoiceSttModelParaformerV2
        ? kVoiceSttModelParaformerV2
        : kVoiceSttModelQwen3AsrFlash;
    if (_settings.voiceSttModel == normalized) return;
    _settings = _settings.copyWith(voiceSttModel: normalized);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  Future<void> setVoiceCacheMaxMb(int maxMb) async {
    final clamped = maxMb.clamp(50, 4096);
    if (_settings.voiceCacheMaxMb == clamped) return;
    _settings = _settings.copyWith(voiceCacheMaxMb: clamped);
    await _voiceStore.setMaxBudgetBytes(clamped * 1024 * 1024);
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Encrypts and persists the BYOK DashScope API key in Android Keystore.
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

  /// Clears the stored BYOK DashScope API key.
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
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final entries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
    final recentTexts = <String>[];
    for (var i = entries.length - 1; i >= 0 && recentTexts.length < 6; i--) {
      final entry = entries[i];
      if (entry.type == 'user_prompt' ||
          entry.type == 'user' ||
          entry.type == 'agent_message') {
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
    return PdaVoiceSttSession(
      apiKey: _voiceSttApiKey,
      model: _settings.voiceSttModel,
      corpusText: sidecar.corpusText,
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

  /// Persists a newly recorded [artifact] in [PdaVoiceStore] (enforcing
  /// sliding-window LRU budget), uploads to a remote node when required, and
  /// dispatches it as a first-class audio attachment + transcript prompt.
  Future<PdaVoiceRecord> sendVoiceMessage({
    required String nodeId,
    required String sessionId,
    required VoiceRecordingArtifact artifact,
    required String transcript,
    required VoiceTranscriptSource transcriptSource,
    String dispatchMode = 'normal',
  }) async {
    final now = DateTime.now().toUtc();
    final shortHash = artifact.sha256.length >= 12
        ? artifact.sha256.substring(0, 12)
        : '${now.microsecondsSinceEpoch}';
    final voiceId = 'voice_${shortHash}_${now.millisecondsSinceEpoch}';
    final cleanTranscript = transcript.trim();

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
    await _voiceStore.upsert(record);

    final isLocal = isLocalNode(nodeId);
    String targetPath = artifact.localPath;
    if (!isLocal) {
      final uploaded = await uploadAttachmentToRemoteNode(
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
    final promptText = formatVoicePromptPayload(
      transcript: cleanTranscript,
      audioPath: targetPath,
      durationLabel: record.durationLabel,
      codec: record.codec,
    );

    await sendMessage(
      nodeId: nodeId,
      sessionId: sessionId,
      rawInput: promptText,
      attachments: wire == null
          ? const <Map<String, Object?>>[]
          : <Map<String, Object?>>[wire],
      dispatchMode: dispatchMode,
    );
    return record;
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
/// for clean UI rendering inside [TranscriptEntryCard] when an audio bubble is
/// already displayed.
String stripVoicePromptFooter(String rawText) {
  final idx = rawText.indexOf('[Voice message attached:');
  if (idx < 0) return rawText.trim();
  return rawText.substring(0, idx).trim();
}
