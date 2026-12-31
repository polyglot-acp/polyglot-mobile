import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, ValueNotifier, VoidCallback;
import 'package:flutter/gestures.dart' show PointerMoveEvent;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/widgets.dart' show Offset, WidgetsBinding;

import '../../state/pda_controller.dart';
import '../../state/pda_voice_audio_bridge.dart';
import '../../state/pda_voice_models.dart';
import '../../state/pda_voice_stt.dart';

/// Finalized native audio artifact plus resolved live STT transcript.
typedef ChatFinalizedVoiceCapture = ({
  VoiceRecordingArtifact artifact,
  String transcript,
  VoiceTranscriptSource source,
});

/// Native press-and-hold / hands-free locked voice recording and live BYOK
/// STT controller for a mounted chat session (ADR 0013).
///
/// High-frequency PCM peak and STT updates flow exclusively through
/// [snapshotListenable] so voice waveforms animate at 120Hz without rebuilding
/// outer screen layers or the chat timeline.
final class ChatVoiceCaptureController extends ChangeNotifier {
  ChatVoiceCaptureController({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
    required this._onShowMessage,
    required this._onSwallowPulse,
  }) {
    _controller.voiceCancelEpoch.addListener(_handleBackgroundCancel);
  }

  static const int _kMinVoiceDurationMs = 350;
  static const double _kCancelDragThresholdPx = 64.0;
  static const double _kLockDragThresholdPx = 52.0;

  PdaController _controller;
  String _nodeId;
  String _sessionId;
  final void Function(String message, {Duration? duration}) _onShowMessage;
  final VoidCallback _onSwallowPulse;

  final ValueNotifier<PdaVoiceRecordingSnapshot> _snapshotNotifier =
      ValueNotifier<PdaVoiceRecordingSnapshot>(
        PdaVoiceRecordingSnapshot.inactive,
      );
  PdaStagedVoiceClip? _stagedVoiceClip;
  PdaVoiceSttSession? _voiceSttSession;
  StreamSubscription<VoicePcmFrame>? _voicePcmSub;
  StreamSubscription<PdaVoiceSttUpdate>? _voiceSttSub;
  Offset? _voiceHoldOrigin;
  int _voiceGestureSeq = 0;
  int? _voiceActiveStartSeq;
  bool _voicePointerDown = false;
  bool _voiceStarting = false;
  bool _disposed = false;

  ValueListenable<PdaVoiceRecordingSnapshot> get snapshotListenable =>
      _snapshotNotifier;

  PdaVoiceRecordingSnapshot get snapshot => _snapshotNotifier.value;

  set _snapshot(PdaVoiceRecordingSnapshot value) {
    if (_disposed || _snapshotNotifier.value == value) return;
    _snapshotNotifier.value = value;
  }

  PdaStagedVoiceClip? get stagedVoiceClip => _stagedVoiceClip;

  bool get isVoiceStarting => _voiceStarting;

  void _notifySafely() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  bool _isVoiceGestureStale(int gestureSeq) =>
      _disposed || !_voicePointerDown || _voiceGestureSeq != gestureSeq;

  bool _ownsActiveStartSlot(int gestureSeq) =>
      _voiceActiveStartSeq == gestureSeq;

  bool _ownsVoiceCapture(int gestureSeq) => _voiceGestureSeq == gestureSeq;

  void _handleBackgroundCancel() {
    if (!snapshot.isRecording && !_voiceStarting) return;
    _voiceGestureSeq++;
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    _voiceStarting = false;
    _voiceActiveStartSeq = null;
    // Native recording is already cancelled by handleAppBackgrounded(); clean
    // up Flutter STT/subscriptions/overlay cleanly without a duplicate cancel.
    unawaited(_cleanupVoiceCapture(cancelNative: false));
  }

  void onVoiceHoldStart(Offset origin, {required bool isSending}) {
    if (isSending ||
        snapshot.isLocked ||
        snapshot.isRecording ||
        snapshot.isFinalizing ||
        _voiceStarting) {
      return;
    }
    _voicePointerDown = true;
    _voiceHoldOrigin = origin;
    final gestureSeq = ++_voiceGestureSeq;
    unawaited(_startVoiceHoldRecording(gestureSeq, isSending: isSending));
  }

  void onVoicePointerMove(PointerMoveEvent event) {
    if (!_voicePointerDown) return;
    final origin = _voiceHoldOrigin;
    if (origin == null) return;
    _updateVoiceHoldGesture(event.position - origin);
  }

  Future<void> onVoicePointerUp({
    required Future<void> Function() onFinishAndSend,
  }) async {
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    if (_voiceStarting) {
      _voiceGestureSeq++;
      return;
    }
    if (!snapshot.isRecording || snapshot.isLocked || snapshot.isFinalizing) {
      return;
    }
    if (snapshot.inCancelZone) {
      await cancelRecording();
      return;
    }
    if (snapshot.inLockZone) {
      _voiceHoldOrigin = null;
      unawaited(HapticFeedback.mediumImpact());
      _snapshot = snapshot.copyWith(
        isLocked: true,
        inLockZone: false,
        inCancelZone: false,
      );
      return;
    }
    await onFinishAndSend();
  }

  Future<void> onVoicePointerCancel() async {
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    if (_voiceStarting) {
      _voiceGestureSeq++;
      return;
    }
    if (snapshot.isRecording && !snapshot.isLocked) {
      await cancelRecording();
    }
  }

  Future<void> _startVoiceHoldRecording(
    int gestureSeq, {
    required bool isSending,
  }) async {
    if (_voiceStarting ||
        snapshot.isRecording ||
        snapshot.isFinalizing ||
        isSending) {
      return;
    }
    final bridge = _controller.voiceAudioBridge;
    if (!bridge.isSupported) {
      if (!_disposed) {
        _onShowMessage('Native voice recording is supported on Android.');
      }
      return;
    }

    _voiceStarting = true;
    _voiceActiveStartSeq = gestureSeq;
    PdaVoiceSttSession? ownedSttSession;
    try {
      var permitted = await bridge.hasRecordPermission();
      if (!_ownsActiveStartSlot(gestureSeq) ||
          _isVoiceGestureStale(gestureSeq)) {
        return;
      }
      if (!permitted) {
        permitted = await bridge.requestRecordPermission();
      }
      if (_disposed || !_ownsActiveStartSlot(gestureSeq)) return;
      if (!permitted) {
        if (_ownsVoiceCapture(gestureSeq)) {
          _onShowMessage(
            'Microphone permission is required to record voice messages.',
          );
        }
        return;
      }
      if (_isVoiceGestureStale(gestureSeq)) return;

      unawaited(HapticFeedback.mediumImpact());
      final sttSession = _controller.createVoiceSttSessionFor(
        _nodeId,
        _sessionId,
      );
      ownedSttSession = sttSession;
      final directOnly = sttSession == null;

      _voiceSttSession = sttSession;
      _snapshot = PdaVoiceRecordingSnapshot(
        isRecording: true,
        directAudioOnly: directOnly,
        statusHint: directOnly
            ? 'Direct native audio — your agent will listen directly.'
            : 'Connecting live transcript…',
      );

      unawaited(_voicePcmSub?.cancel());
      _voicePcmSub = bridge.pcmFrames.listen((frame) {
        if (_disposed ||
            !snapshot.isRecording ||
            !_ownsVoiceCapture(gestureSeq)) {
          return;
        }
        _voiceSttSession?.appendPcmChunk(frame.pcm);
        final nextPeaks = List<int>.of(snapshot.livePeaks)..add(frame.peak);
        if (nextPeaks.length > 48) {
          nextPeaks.removeRange(0, nextPeaks.length - 48);
        }
        _snapshot = snapshot.copyWith(
          elapsedMs: frame.elapsedMs,
          livePeaks: nextPeaks,
        );
      });

      if (sttSession != null) {
        unawaited(_voiceSttSub?.cancel());
        _voiceSttSub = sttSession.updates.listen((update) {
          if (_disposed ||
              !snapshot.isRecording ||
              !_ownsVoiceCapture(gestureSeq)) {
            return;
          }
          _snapshot = snapshot.copyWith(
            confirmedText: update.confirmedText,
            interimStash: update.interimStash,
            sttConnected: update.connected,
            statusHint: update.error != null
                ? 'Live STT fallback: audio still recording'
                : 'Listening…',
          );
        });
        unawaited(sttSession.start());
      }

      final bool started;
      try {
        started = await bridge.startRecording();
      } catch (err) {
        if (_ownsActiveStartSlot(gestureSeq)) {
          await _cleanupVoiceCapture(cancelNative: true);
          if (!_disposed) {
            _onShowMessage('Could not start voice recording: $err');
          }
        } else if (ownedSttSession != null &&
            !identical(ownedSttSession, _voiceSttSession)) {
          unawaited(ownedSttSession.close());
        }
        return;
      }

      if (!started) {
        if (_ownsActiveStartSlot(gestureSeq)) {
          await _cleanupVoiceCapture(cancelNative: false);
        } else if (ownedSttSession != null &&
            !identical(ownedSttSession, _voiceSttSession)) {
          unawaited(ownedSttSession.close());
        }
        return;
      }

      if (_isVoiceGestureStale(gestureSeq)) {
        if (_ownsActiveStartSlot(gestureSeq)) {
          await _cleanupVoiceCapture(cancelNative: true);
        } else if (ownedSttSession != null &&
            !identical(ownedSttSession, _voiceSttSession)) {
          unawaited(ownedSttSession.close());
        }
      }
    } finally {
      if (_voiceActiveStartSeq == gestureSeq) {
        _voiceStarting = false;
        _voiceActiveStartSeq = null;
      }
    }
  }

  void _updateVoiceHoldGesture(Offset localOffsetFromOrigin) {
    if (!snapshot.isRecording || snapshot.isLocked || snapshot.isFinalizing) {
      return;
    }
    final inCancel = localOffsetFromOrigin.dx < -_kCancelDragThresholdPx;
    final inLock =
        !inCancel && localOffsetFromOrigin.dy < -_kLockDragThresholdPx;
    if (inCancel != snapshot.inCancelZone || inLock != snapshot.inLockZone) {
      if (inCancel || inLock) {
        unawaited(HapticFeedback.selectionClick());
      }
      _snapshot = snapshot.copyWith(inCancelZone: inCancel, inLockZone: inLock);
    }
  }

  void lockHandsFree() {
    if (!snapshot.isRecording || snapshot.isLocked || snapshot.isFinalizing) {
      return;
    }
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    _snapshot = snapshot.copyWith(
      isLocked: true,
      inLockZone: false,
      inCancelZone: false,
    );
  }

  Future<void> cancelRecording() async {
    _voiceHoldOrigin = null;
    unawaited(HapticFeedback.lightImpact());
    await _cleanupVoiceCapture(cancelNative: true);
  }

  Future<
    ({
      VoiceRecordingArtifact? artifact,
      String transcript,
      VoiceTranscriptSource source,
    })
  >
  _finalizeActiveCapture() async {
    _voiceHoldOrigin = null;
    _snapshot = snapshot.copyWith(
      isFinalizing: true,
      inCancelZone: false,
      inLockZone: false,
    );

    final stt = _voiceSttSession;
    _voiceSttSession = null;
    unawaited(_voicePcmSub?.cancel());
    _voicePcmSub = null;
    unawaited(_voiceSttSub?.cancel());
    _voiceSttSub = null;

    VoiceRecordingArtifact? artifact;
    String finalTranscript = '';
    try {
      final stopFuture = _controller.voiceAudioBridge.stopRecording();
      final sttFuture = stt != null
          ? stt.finishAndGetTranscript()
          : Future<String>.value('');
      final results = await Future.wait<Object?>(<Future<Object?>>[
        stopFuture,
        sttFuture,
      ]);
      artifact = results[0] as VoiceRecordingArtifact?;
      finalTranscript = (results[1] as String?)?.trim() ?? '';
    } catch (err) {
      unawaited(stt?.close());
      if (!_disposed) {
        _onShowMessage('Voice finalize failed: $err');
      }
    } finally {
      if (!_disposed) {
        _snapshot = PdaVoiceRecordingSnapshot.inactive;
      }
    }

    final source = stt != null && finalTranscript.isNotEmpty
        ? VoiceTranscriptSource.dashscopeRealtime
        : VoiceTranscriptSource.directAudio;
    return (artifact: artifact, transcript: finalTranscript, source: source);
  }

  void stageClipFromFinalized({
    required VoiceRecordingArtifact artifact,
    required String transcript,
    required VoiceTranscriptSource source,
  }) {
    final prev = _stagedVoiceClip;
    final clipId = 'staged_voice_${DateTime.now().microsecondsSinceEpoch}';
    _stagedVoiceClip = PdaStagedVoiceClip(
      previewVoiceId: clipId,
      artifact: artifact,
      transcript: transcript,
      transcriptSource: source,
    );
    _onSwallowPulse();
    _notifySafely();
    if (prev != null && prev.artifact.localPath != artifact.localPath) {
      deleteOrphanVoiceFileQuietly(prev.artifact.localPath);
    }
  }

  Future<void> finishAndStageRecording() async {
    if (!snapshot.isRecording || snapshot.isFinalizing) return;
    final gestureSeq = _voiceGestureSeq;
    final targetNodeId = _nodeId;
    final targetSessionId = _sessionId;
    final finalized = await _finalizeActiveCapture();
    final artifact = finalized.artifact;
    if (artifact == null) return;
    if (_disposed ||
        !_ownsVoiceCapture(gestureSeq) ||
        _nodeId != targetNodeId ||
        _sessionId != targetSessionId) {
      deleteOrphanVoiceFileQuietly(artifact.localPath);
      return;
    }
    if (artifact.durationMs < _kMinVoiceDurationMs &&
        finalized.transcript.isEmpty) {
      deleteOrphanVoiceFileQuietly(artifact.localPath);
      _onShowMessage(
        'Hold longer to record a voice clip.',
        duration: const Duration(seconds: 2),
      );
      return;
    }
    stageClipFromFinalized(
      artifact: artifact,
      transcript: finalized.transcript,
      source: finalized.source,
    );
  }

  Future<ChatFinalizedVoiceCapture?> finalizeForSend() async {
    if (!snapshot.isRecording || snapshot.isFinalizing) return null;
    final gestureSeq = _voiceGestureSeq;
    final targetNodeId = _nodeId;
    final targetSessionId = _sessionId;
    final finalized = await _finalizeActiveCapture();
    final artifact = finalized.artifact;
    final finalTranscript = finalized.transcript;

    if (artifact == null) return null;
    if (_disposed ||
        !_ownsVoiceCapture(gestureSeq) ||
        _nodeId != targetNodeId ||
        _sessionId != targetSessionId) {
      deleteOrphanVoiceFileQuietly(artifact.localPath);
      return null;
    }
    if (artifact.durationMs < _kMinVoiceDurationMs && finalTranscript.isEmpty) {
      deleteOrphanVoiceFileQuietly(artifact.localPath);
      _onShowMessage(
        'Hold the island border to record a voice message.',
        duration: const Duration(seconds: 2),
      );
      return null;
    }
    return (
      artifact: artifact,
      transcript: finalTranscript,
      source: finalized.source,
    );
  }

  Future<void> toggleStagedVoicePlayback({required bool isSending}) async {
    if (isSending) return;
    final clip = _stagedVoiceClip;
    if (clip == null) return;
    await _controller.toggleVoicePlayback(
      voiceId: clip.previewVoiceId,
      localPath: clip.artifact.localPath,
    );
  }

  void removeStagedVoiceClip({required bool isSending}) {
    if (isSending) return;
    final clip = _stagedVoiceClip;
    if (clip == null) return;
    unawaited(_controller.stopVoicePlayback());
    _stagedVoiceClip = null;
    _notifySafely();
    deleteOrphanVoiceFileQuietly(clip.artifact.localPath);
  }

  void clearStagedVoiceClipAfterSend() {
    if (_stagedVoiceClip == null) return;
    _stagedVoiceClip = null;
    _notifySafely();
  }

  static void deleteOrphanVoiceFileQuietly(String path) {
    final clean = path.trim();
    if (clean.isEmpty) return;
    unawaited(File(clean).delete().catchError((Object _) => File(clean)));
  }

  Future<void> _cleanupVoiceCapture({
    required bool cancelNative,
    PdaController? bridgeController,
  }) async {
    _voiceHoldOrigin = null;
    final stt = _voiceSttSession;
    _voiceSttSession = null;
    unawaited(_voicePcmSub?.cancel());
    _voicePcmSub = null;
    unawaited(_voiceSttSub?.cancel());
    _voiceSttSub = null;
    if (stt != null) {
      unawaited(stt.close());
    }
    if (cancelNative) {
      unawaited((bridgeController ?? _controller).voiceAudioBridge.cancelRecording());
    }
    if (!_disposed) {
      _snapshot = PdaVoiceRecordingSnapshot.inactive;
    }
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
    bool isSending = false,
  }) {
    final prevController = _controller;
    if (controller != null && !identical(prevController, controller)) {
      prevController.voiceCancelEpoch.removeListener(_handleBackgroundCancel);
      controller.voiceCancelEpoch.addListener(_handleBackgroundCancel);
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;

    _voiceGestureSeq++;
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    final hadActiveVoice = snapshot.isRecording || _voiceStarting;
    _voiceStarting = false;
    _voiceActiveStartSeq = null;
    unawaited(prevController.stopVoicePlayback());
    if (hadActiveVoice) {
      unawaited(
        _cleanupVoiceCapture(
          cancelNative: true,
          bridgeController: _controller,
        ),
      );
    }
    final prevStagedVoice = _stagedVoiceClip;
    _stagedVoiceClip = null;
    if (prevStagedVoice != null && !isSending) {
      deleteOrphanVoiceFileQuietly(prevStagedVoice.artifact.localPath);
    }
  }

  @override
  void dispose() {
    _controller.voiceCancelEpoch.removeListener(_handleBackgroundCancel);
    _voiceGestureSeq++;
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    final hadActiveVoice = snapshot.isRecording || _voiceStarting;
    _voiceStarting = false;
    _voiceActiveStartSeq = null;
    unawaited(_voicePcmSub?.cancel());
    _voicePcmSub = null;
    unawaited(_voiceSttSub?.cancel());
    _voiceSttSub = null;
    unawaited(_voiceSttSession?.close());
    _voiceSttSession = null;
    if (hadActiveVoice) {
      unawaited(_controller.voiceAudioBridge.cancelRecording());
    }
    final orphanStaged = _stagedVoiceClip;
    _stagedVoiceClip = null;
    if (orphanStaged != null) {
      deleteOrphanVoiceFileQuietly(orphanStaged.artifact.localPath);
    }
    unawaited(_controller.stopVoicePlayback());
    _disposed = true;
    _snapshotNotifier.dispose();
    super.dispose();
  }
}
