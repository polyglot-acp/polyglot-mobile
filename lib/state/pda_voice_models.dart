import 'package:meta/meta.dart';

/// Supported BYOK streaming speech-to-text providers (ADR 0013).
const String kVoiceSttProviderDashScope = 'dashscope_realtime';

/// Default DashScope realtime ASR model.
const String kVoiceSttModelQwen3AsrFlash = 'qwen3-asr-flash-realtime';

/// Optional DashScope realtime ASR model.
const String kVoiceSttModelParaformerV2 = 'paraformer-realtime-v2';

/// Default local sliding-window cache budget (500 MiB).
const int kDefaultVoiceCacheMaxMb = 500;

/// Target number of normalized waveform bars per recorded voice message.
const int kVoiceWaveformBarCount = 36;

/// Local storage lifecycle state for a recorded voice asset.
enum VoiceStorageState {
  /// Audio file is present on local disk and eligible for LRU eviction.
  hot,

  /// Local audio file was evicted (or unavailable); transcript, duration, and
  /// waveform peaks remain intact.
  cold,

  /// Audio file is pinned on local disk and exempt from sliding-window LRU
  /// eviction.
  pinned;

  static VoiceStorageState fromWire(Object? raw) => switch (raw?.toString()) {
    'cold' => VoiceStorageState.cold,
    'pinned' => VoiceStorageState.pinned,
    _ => VoiceStorageState.hot,
  };
}

/// Origin of a voice message's transcript text.
enum VoiceTranscriptSource {
  dashscopeRealtime('dashscope_realtime'),
  directAudio('direct_audio'),
  manual('manual'),
  none('none');

  const VoiceTranscriptSource(this.wireValue);
  final String wireValue;

  static VoiceTranscriptSource fromWire(Object? raw) =>
      switch (raw?.toString()) {
        'dashscope_realtime' => VoiceTranscriptSource.dashscopeRealtime,
        'direct_audio' => VoiceTranscriptSource.directAudio,
        'manual' => VoiceTranscriptSource.manual,
        _ => VoiceTranscriptSource.none,
      };
}

/// Formats a millisecond duration into compact `m:ss` (e.g. `0:07`, `2:15`).
String formatVoiceDuration(int durationMs) {
  final totalSeconds = (durationMs / 1000).round().clamp(0, 86400);
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Persistent lightweight metadata for a recorded voice message stored outside
/// SQLite blobs (ADR 0013).
@immutable
final class PdaVoiceRecord {
  const PdaVoiceRecord({
    required this.voiceId,
    required this.sessionId,
    required this.nodeId,
    this.localPath,
    this.remoteObjectKey,
    this.storageState = VoiceStorageState.hot,
    this.codec = 'aac',
    this.mimeType = 'audio/mp4',
    required this.durationMs,
    required this.byteSize,
    required this.waveformPeaks,
    this.transcript = '',
    this.transcriptSource = VoiceTranscriptSource.none,
    required this.createdAt,
    required this.lastPlayedAt,
  });

  factory PdaVoiceRecord.fromJson(Map<String, Object?> json) {
    final rawPeaks = json['waveformPeaks'];
    final peaks = rawPeaks is List
        ? rawPeaks
              .whereType<num>()
              .map((n) => n.round().clamp(0, 100))
              .toList(growable: false)
        : const <int>[];
    final createdRaw = (json['createdAt'] as String?) ?? '';
    final lastPlayedRaw = (json['lastPlayedAt'] as String?) ?? createdRaw;
    final createdAt =
        DateTime.tryParse(createdRaw)?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final lastPlayedAt =
        DateTime.tryParse(lastPlayedRaw)?.toUtc() ?? createdAt;

    final rawLocalPath = (json['localPath'] as String?)?.trim();
    final rawRemoteKey = (json['remoteObjectKey'] as String?)?.trim();
    final codec = ((json['codec'] as String?)?.trim().isNotEmpty ?? false)
        ? (json['codec']! as String).trim()
        : 'aac';
    final mimeType = ((json['mimeType'] as String?)?.trim().isNotEmpty ?? false)
        ? (json['mimeType']! as String).trim()
        : (codec == 'wav' ? 'audio/wav' : 'audio/mp4');

    return PdaVoiceRecord(
      voiceId: (json['voiceId'] as String?)?.trim() ?? '',
      sessionId: (json['sessionId'] as String?)?.trim() ?? '',
      nodeId: (json['nodeId'] as String?)?.trim() ?? '',
      localPath: (rawLocalPath != null && rawLocalPath.isNotEmpty)
          ? rawLocalPath
          : null,
      remoteObjectKey: (rawRemoteKey != null && rawRemoteKey.isNotEmpty)
          ? rawRemoteKey
          : null,
      storageState: VoiceStorageState.fromWire(json['storageState']),
      codec: codec,
      mimeType: mimeType,
      durationMs: json['durationMs'] is num
          ? (json['durationMs']! as num).round().clamp(0, 86400000)
          : 0,
      byteSize: json['byteSize'] is num
          ? (json['byteSize']! as num).round().clamp(0, 1 << 30)
          : 0,
      waveformPeaks: List<int>.unmodifiable(
        peaks.isEmpty ? List<int>.filled(kVoiceWaveformBarCount, 12) : peaks,
      ),
      transcript: (json['transcript'] as String?) ?? '',
      transcriptSource: VoiceTranscriptSource.fromWire(
        json['transcriptSource'],
      ),
      createdAt: createdAt,
      lastPlayedAt: lastPlayedAt,
    );
  }

  final String voiceId;
  final String sessionId;
  final String nodeId;
  final String? localPath;
  final String? remoteObjectKey;
  final VoiceStorageState storageState;
  final String codec;
  final String mimeType;
  final int durationMs;
  final int byteSize;
  final List<int> waveformPeaks;
  final String transcript;
  final VoiceTranscriptSource transcriptSource;
  final DateTime createdAt;
  final DateTime lastPlayedAt;

  bool get isPinned => storageState == VoiceStorageState.pinned;
  bool get isCold =>
      storageState == VoiceStorageState.cold ||
      localPath == null ||
      localPath!.isEmpty;
  bool get hasLocalAudio => !isCold && localPath != null && localPath!.isNotEmpty;
  String get durationLabel => formatVoiceDuration(durationMs);

  PdaVoiceRecord copyWith({
    String? localPath,
    bool clearLocalPath = false,
    String? remoteObjectKey,
    VoiceStorageState? storageState,
    String? codec,
    String? mimeType,
    int? durationMs,
    int? byteSize,
    List<int>? waveformPeaks,
    String? transcript,
    VoiceTranscriptSource? transcriptSource,
    DateTime? createdAt,
    DateTime? lastPlayedAt,
  }) => PdaVoiceRecord(
    voiceId: voiceId,
    sessionId: sessionId,
    nodeId: nodeId,
    localPath: clearLocalPath ? null : (localPath ?? this.localPath),
    remoteObjectKey: remoteObjectKey ?? this.remoteObjectKey,
    storageState: storageState ?? this.storageState,
    codec: codec ?? this.codec,
    mimeType: mimeType ?? this.mimeType,
    durationMs: durationMs ?? this.durationMs,
    byteSize: byteSize ?? this.byteSize,
    waveformPeaks: waveformPeaks ?? this.waveformPeaks,
    transcript: transcript ?? this.transcript,
    transcriptSource: transcriptSource ?? this.transcriptSource,
    createdAt: createdAt ?? this.createdAt,
    lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'voiceId': voiceId,
    'sessionId': sessionId,
    'nodeId': nodeId,
    if (localPath != null && localPath!.isNotEmpty) 'localPath': localPath,
    if (remoteObjectKey != null && remoteObjectKey!.isNotEmpty)
      'remoteObjectKey': remoteObjectKey,
    'storageState': storageState.name,
    'codec': codec,
    'mimeType': mimeType,
    'durationMs': durationMs,
    'byteSize': byteSize,
    'waveformPeaks': waveformPeaks,
    'transcript': transcript,
    'transcriptSource': transcriptSource.wireValue,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'lastPlayedAt': lastPlayedAt.toUtc().toIso8601String(),
  };
}

/// Live audio playback state emitted by the native single-active player.
@immutable
final class PdaVoicePlaybackState {
  const PdaVoicePlaybackState({
    this.voiceId,
    this.status = 'idle',
    this.positionMs = 0,
    this.durationMs = 0,
    this.error,
  });

  static const PdaVoicePlaybackState idle = PdaVoicePlaybackState();

  final String? voiceId;
  final String status;
  final int positionMs;
  final int durationMs;
  final String? error;

  bool get isPlaying => status == 'playing';
  bool get isPaused => status == 'paused';
  bool get isActive => isPlaying || isPaused;

  bool isPlayingVoice(String id) => isPlaying && voiceId == id;
  bool isPausedVoice(String id) => isPaused && voiceId == id;

  double progressFor(String id, {int? fallbackDurationMs}) {
    if (voiceId != id || !isActive) return 0.0;
    final total = durationMs > 0 ? durationMs : (fallbackDurationMs ?? 0);
    if (total <= 0) return 0.0;
    return (positionMs / total).clamp(0.0, 1.0);
  }
}

/// Result returned when native Android recording finalizes cleanly.
@immutable
final class VoiceRecordingArtifact {
  const VoiceRecordingArtifact({
    required this.localPath,
    required this.codec,
    required this.mimeType,
    required this.durationMs,
    required this.byteSize,
    required this.sha256,
    required this.waveformPeaks,
  });

  final String localPath;
  final String codec;
  final String mimeType;
  final int durationMs;
  final int byteSize;
  final String sha256;
  final List<int> waveformPeaks;

  String get fileName =>
      'voice_${sha256.length >= 12 ? sha256.substring(0, 12) : sha256}.${codec == 'wav' ? 'wav' : 'm4a'}';
}

/// A finalized voice recording staged above the Solo Composer so the user
/// can pair it with photos/files and/or companion text before sending as a
/// single multimodal turn.
@immutable
final class PdaStagedVoiceClip {
  const PdaStagedVoiceClip({
    required this.previewVoiceId,
    required this.artifact,
    required this.transcript,
    required this.transcriptSource,
  });

  final String previewVoiceId;
  final VoiceRecordingArtifact artifact;
  final String transcript;
  final VoiceTranscriptSource transcriptSource;

  String get durationLabel => formatVoiceDuration(artifact.durationMs);
}

/// Live UI snapshot while a voice message is being captured and transcribed.
@immutable
final class PdaVoiceRecordingSnapshot {
  const PdaVoiceRecordingSnapshot({
    this.isRecording = false,
    this.isLocked = false,
    this.inCancelZone = false,
    this.inLockZone = false,
    this.isFinalizing = false,
    this.elapsedMs = 0,
    this.livePeaks = const <int>[],
    this.confirmedText = '',
    this.interimStash = '',
    this.sttConnected = false,
    this.directAudioOnly = false,
    this.statusHint,
  });

  static const PdaVoiceRecordingSnapshot inactive = PdaVoiceRecordingSnapshot();

  final bool isRecording;
  final bool isLocked;
  final bool inCancelZone;
  final bool inLockZone;
  final bool isFinalizing;
  final int elapsedMs;
  final List<int> livePeaks;
  final String confirmedText;
  final String interimStash;
  final bool sttConnected;
  final bool directAudioOnly;
  final String? statusHint;

  bool get hasAnyCaption =>
      confirmedText.trim().isNotEmpty || interimStash.trim().isNotEmpty;

  PdaVoiceRecordingSnapshot copyWith({
    bool? isRecording,
    bool? isLocked,
    bool? inCancelZone,
    bool? inLockZone,
    bool? isFinalizing,
    int? elapsedMs,
    List<int>? livePeaks,
    String? confirmedText,
    String? interimStash,
    bool? sttConnected,
    bool? directAudioOnly,
    String? statusHint,
    bool clearStatusHint = false,
  }) => PdaVoiceRecordingSnapshot(
    isRecording: isRecording ?? this.isRecording,
    isLocked: isLocked ?? this.isLocked,
    inCancelZone: inCancelZone ?? this.inCancelZone,
    inLockZone: inLockZone ?? this.inLockZone,
    isFinalizing: isFinalizing ?? this.isFinalizing,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    livePeaks: livePeaks ?? this.livePeaks,
    confirmedText: confirmedText ?? this.confirmedText,
    interimStash: interimStash ?? this.interimStash,
    sttConnected: sttConnected ?? this.sttConnected,
    directAudioOnly: directAudioOnly ?? this.directAudioOnly,
    statusHint: clearStatusHint ? null : (statusHint ?? this.statusHint),
  );
}
