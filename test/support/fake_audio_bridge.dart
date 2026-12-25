import 'dart:async';

import 'package:polyglot_mobile/state/pda_voice_audio_bridge.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';

/// Shared boundary fake for [PdaVoiceAudioBridge].
final class FakeVoiceAudioBridge implements PdaVoiceAudioBridge {
  FakeVoiceAudioBridge({
    this.isSupported = true,
    this.permissionInitiallyGranted = true,
    this.requestPermissionCompleter,
    this.startRecordingCompleter,
    this.startRecordingResult = true,
    this.stopRecordingArtifact,
  });

  @override
  bool isSupported;

  bool permissionInitiallyGranted;
  Completer<bool>? requestPermissionCompleter;
  Completer<void>? startRecordingCompleter;
  bool startRecordingResult;
  VoiceRecordingArtifact? stopRecordingArtifact;

  int hasPermissionCalls = 0;
  int requestPermissionCalls = 0;
  int startRecordingCalls = 0;
  int stopRecordingCalls = 0;
  int cancelRecordingCalls = 0;
  int playAudioCalls = 0;
  int pauseAudioCalls = 0;
  int resumeAudioCalls = 0;
  int seekAudioCalls = 0;
  int stopAudioCalls = 0;

  final StreamController<VoicePcmFrame> _pcm =
      StreamController<VoicePcmFrame>.broadcast();
  final StreamController<PdaVoicePlaybackState> _playback =
      StreamController<PdaVoicePlaybackState>.broadcast();

  @override
  Stream<VoicePcmFrame> get pcmFrames => _pcm.stream;

  @override
  Stream<PdaVoicePlaybackState> get playbackStates => _playback.stream;

  void emitPcm(VoicePcmFrame frame) {
    if (!_pcm.isClosed) _pcm.add(frame);
  }

  void emitPlayback(PdaVoicePlaybackState state) {
    if (!_playback.isClosed) _playback.add(state);
  }

  @override
  Future<bool> hasRecordPermission() async {
    hasPermissionCalls++;
    return permissionInitiallyGranted;
  }

  @override
  Future<bool> requestRecordPermission() async {
    requestPermissionCalls++;
    if (requestPermissionCompleter != null) {
      return requestPermissionCompleter!.future;
    }
    return true;
  }

  @override
  Future<bool> startRecording({String? voiceDir}) async {
    startRecordingCalls++;
    if (startRecordingCompleter != null) {
      await startRecordingCompleter!.future;
    }
    return startRecordingResult;
  }

  @override
  Future<VoiceRecordingArtifact?> stopRecording() async {
    stopRecordingCalls++;
    return stopRecordingArtifact;
  }

  @override
  Future<void> cancelRecording() async {
    cancelRecordingCalls++;
  }

  @override
  Future<void> playAudio({
    required String voiceId,
    required String path,
    int positionMs = 0,
  }) async {
    playAudioCalls++;
  }

  @override
  Future<void> pauseAudio() async {
    pauseAudioCalls++;
  }

  @override
  Future<void> resumeAudio() async {
    resumeAudioCalls++;
  }

  @override
  Future<void> seekAudio(int positionMs) async {
    seekAudioCalls++;
  }

  @override
  Future<void> stopAudio() async {
    stopAudioCalls++;
  }

  void dispose() {
    unawaited(_pcm.close());
    unawaited(_playback.close());
  }
}
