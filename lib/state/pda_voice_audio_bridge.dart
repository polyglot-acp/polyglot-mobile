import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart'
    show EventChannel, MethodChannel, MissingPluginException, PlatformException;
import 'package:meta/meta.dart';

import 'pda_voice_models.dart';

/// Live PCM16 chunk + amplitude frame pushed from native Android `AudioRecord`.
@immutable
final class VoicePcmFrame {
  const VoicePcmFrame({
    required this.pcm,
    required this.peak,
    required this.elapsedMs,
  });

  final Uint8List pcm;
  final int peak;
  final int elapsedMs;
}

/// Abstract platform bridge for native voice capture and audio playback so
/// tests can substitute deterministic fakes.
abstract interface class PdaVoiceAudioBridge {
  bool get isSupported;
  Stream<VoicePcmFrame> get pcmFrames;
  Stream<PdaVoicePlaybackState> get playbackStates;

  Future<bool> hasRecordPermission();
  Future<bool> requestRecordPermission();

  /// Starts native voice capture. Returns `true` when capture is active, or
  /// `false` if the start was cancelled natively before capture began.
  Future<bool> startRecording({String? voiceDir});
  Future<VoiceRecordingArtifact?> stopRecording();
  Future<void> cancelRecording();

  Future<void> playAudio({
    required String voiceId,
    required String path,
    int positionMs = 0,
  });
  Future<void> pauseAudio();
  Future<void> resumeAudio();
  Future<void> seekAudio(int positionMs);
  Future<void> stopAudio();
}

/// Android native voice bridge backed by `VoiceAudioHelper.kt`.
final class AndroidPdaVoiceAudioBridge implements PdaVoiceAudioBridge {
  AndroidPdaVoiceAudioBridge({
    MethodChannel? methodChannel,
    EventChannel? pcmEventChannel,
    EventChannel? playbackEventChannel,
  }) : _methodChannel = methodChannel ?? _defaultMethodChannel,
       _pcmEventChannel = pcmEventChannel ?? _defaultPcmChannel,
       _playbackEventChannel = playbackEventChannel ?? _defaultPlaybackChannel;

  static const MethodChannel _defaultMethodChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/voice_audio',
  );
  static const EventChannel _defaultPcmChannel = EventChannel(
    'dev.polyglot.polyglot_mobile/voice_audio_stream',
  );
  static const EventChannel _defaultPlaybackChannel = EventChannel(
    'dev.polyglot.polyglot_mobile/voice_playback_events',
  );

  final MethodChannel _methodChannel;
  final EventChannel _pcmEventChannel;
  final EventChannel _playbackEventChannel;

  Stream<VoicePcmFrame>? _pcmStream;
  Stream<PdaVoicePlaybackState>? _playbackStream;

  @override
  bool get isSupported => !kIsWeb && Platform.isAndroid;

  @override
  Stream<VoicePcmFrame> get pcmFrames {
    if (!isSupported) return const Stream<VoicePcmFrame>.empty();
    return _pcmStream ??= _pcmEventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) {
          final map = (event as Map).map((k, v) => MapEntry(k.toString(), v));
          final rawPcm = map['pcm'];
          final pcm = rawPcm is Uint8List
              ? rawPcm
              : rawPcm is List<int>
              ? Uint8List.fromList(rawPcm)
              : Uint8List(0);
          final peak = map['peak'] is num
              ? (map['peak']! as num).round().clamp(0, 100)
              : 0;
          final elapsedMs = map['elapsedMs'] is num
              ? (map['elapsedMs']! as num).round().clamp(0, 86400000)
              : 0;
          return VoicePcmFrame(pcm: pcm, peak: peak, elapsedMs: elapsedMs);
        });
  }

  @override
  Stream<PdaVoicePlaybackState> get playbackStates {
    if (!isSupported) return const Stream<PdaVoicePlaybackState>.empty();
    return _playbackStream ??= _playbackEventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) {
          final map = (event as Map).map((k, v) => MapEntry(k.toString(), v));
          return PdaVoicePlaybackState(
            voiceId: (map['voiceId'] as String?)?.trim(),
            status: (map['state'] as String?)?.trim() ?? 'idle',
            positionMs: map['positionMs'] is num
                ? (map['positionMs']! as num).round().clamp(0, 86400000)
                : 0,
            durationMs: map['durationMs'] is num
                ? (map['durationMs']! as num).round().clamp(0, 86400000)
                : 0,
            error: (map['error'] as String?)?.trim(),
          );
        });
  }

  @override
  Future<bool> hasRecordPermission() async {
    if (!isSupported) return false;
    try {
      return await _methodChannel.invokeMethod<bool>('hasRecordPermission') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> requestRecordPermission() async {
    if (!isSupported) return false;
    try {
      return await _methodChannel.invokeMethod<bool>(
            'requestRecordPermission',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> startRecording({String? voiceDir}) async {
    if (!isSupported) {
      throw StateError('Native voice recording is supported on Android only.');
    }
    final raw = await _methodChannel.invokeMethod<Object?>(
      'startRecording',
      <String, Object?>{
        if (voiceDir != null && voiceDir.trim().isNotEmpty)
          'voiceDir': voiceDir.trim(),
      },
    );
    if (raw is Map && raw['cancelled'] == true) {
      return false;
    }
    return true;
  }

  @override
  Future<VoiceRecordingArtifact?> stopRecording() async {
    if (!isSupported) return null;
    final raw = await _methodChannel.invokeMapMethod<Object?, Object?>(
      'stopRecording',
    );
    if (raw == null) return null;
    final error = (raw['error'] as String?)?.trim() ?? '';
    if (error.isNotEmpty) {
      throw StateError(error);
    }
    if (raw['cancelled'] == true) return null;
    final map = raw.map((k, v) => MapEntry(k.toString(), v));
    final localPath = (map['localPath'] as String?)?.trim() ?? '';
    if (localPath.isEmpty) return null;
    final rawPeaks = map['waveformPeaks'];
    final peaks = rawPeaks is List
        ? rawPeaks
              .whereType<num>()
              .map((n) => n.round().clamp(0, 100))
              .toList(growable: false)
        : List<int>.filled(kVoiceWaveformBarCount, 12);
    return VoiceRecordingArtifact(
      localPath: localPath,
      codec: (map['codec'] as String?)?.trim() ?? 'aac',
      mimeType: (map['mimeType'] as String?)?.trim() ?? 'audio/mp4',
      durationMs: map['durationMs'] is num
          ? (map['durationMs']! as num).round().clamp(0, 86400000)
          : 0,
      byteSize: map['byteSize'] is num
          ? (map['byteSize']! as num).round().clamp(0, 1 << 30)
          : 0,
      sha256: (map['sha256'] as String?)?.trim() ?? '',
      waveformPeaks: List<int>.unmodifiable(peaks),
    );
  }

  @override
  Future<void> cancelRecording() async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<Object?>('cancelRecording');
    } catch (_) {}
  }

  @override
  Future<void> playAudio({
    required String voiceId,
    required String path,
    int positionMs = 0,
  }) async {
    if (!isSupported) return;
    await _methodChannel.invokeMethod<Object?>(
      'playAudio',
      <String, Object?>{
        'voiceId': voiceId,
        'path': path,
        'positionMs': positionMs,
      },
    );
  }

  @override
  Future<void> pauseAudio() async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<Object?>('pauseAudio');
    } catch (_) {}
  }

  @override
  Future<void> resumeAudio() async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<Object?>('resumeAudio');
    } catch (_) {}
  }

  @override
  Future<void> seekAudio(int positionMs) async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<Object?>(
        'seekAudio',
        <String, Object?>{'positionMs': positionMs},
      );
    } catch (_) {}
  }

  @override
  Future<void> stopAudio() async {
    if (!isSupported) return;
    try {
      await _methodChannel.invokeMethod<Object?>('stopAudio');
    } catch (_) {}
  }
}
