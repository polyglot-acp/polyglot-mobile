part of 'nodes_sessions_screen.dart';

/// Native border long-press / hands-free voice capture for the Home Omnibar
/// (Baton 2), matching `ChatScreen`'s acoustic ribbon ergonomics and creating
/// a fresh session on the anchored `(Node, Project)` target on send.
extension _NodesSessionsScreenVoice on _NodesSessionsScreenState {
  static const int _kHomeMinVoiceDurationMs = 350;
  static const double _kHomeCancelDragThresholdPx = 64.0;
  static const double _kHomeLockDragThresholdPx = 52.0;

  bool _isVoiceGestureStale(int gestureSeq) =>
      !mounted || !_voicePointerDown || _voiceGestureSeq != gestureSeq;

  bool _ownsActiveStartSlot(int gestureSeq) =>
      _voiceActiveStartSeq == gestureSeq;

  bool _ownsVoiceCapture(int gestureSeq) => _voiceGestureSeq == gestureSeq;

  void _handleVoiceBackgroundCancel() {
    if (!_voiceSnapshot.isRecording && !_voiceStarting) return;
    _voiceGestureSeq++;
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    _voiceStarting = false;
    _voiceActiveStartSeq = null;
    unawaited(_cleanupVoiceCapture(cancelNative: false));
  }

  Future<void> _startVoiceHoldRecording(int gestureSeq) async {
    if (_voiceStarting ||
        _voiceSnapshot.isRecording ||
        _voiceSnapshot.isFinalizing ||
        _sending) {
      return;
    }
    final bridge = _controller.voiceAudioBridge;
    if (!bridge.isSupported) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Native voice recording is supported on Android.'),
          ),
        );
      }
      return;
    }

    _voiceStarting = true;
    _voiceActiveStartSeq = gestureSeq;
    PdaVoiceSttSession? ownedSttSession;
    try {
      var permitted = await bridge.hasRecordPermission();
      if (!_ownsActiveStartSlot(gestureSeq) || _isVoiceGestureStale(gestureSeq)) {
        return;
      }
      if (!permitted) {
        permitted = await bridge.requestRecordPermission();
      }
      if (!mounted || !_ownsActiveStartSlot(gestureSeq)) return;
      if (!permitted) {
        if (_ownsVoiceCapture(gestureSeq)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Microphone permission is required to record voice messages.',
              ),
            ),
          );
        }
        return;
      }
      if (_isVoiceGestureStale(gestureSeq)) return;

      unawaited(HapticFeedback.mediumImpact());
      final target = _resolveActiveTarget(_controller.nodes);
      final sttSession = target == null
          ? null
          : _controller.createVoiceSttSessionFor(target.nodeId, '__home__');
      ownedSttSession = sttSession;
      final directOnly = sttSession == null;

      _voiceSttSession = sttSession;
      _voiceSnapshot = PdaVoiceRecordingSnapshot(
        isRecording: true,
        directAudioOnly: directOnly,
        statusHint: directOnly
            ? 'Direct native audio — your agent will listen directly.'
            : 'Connecting live transcript…',
      );

      unawaited(_voicePcmSub?.cancel());
      _voicePcmSub = bridge.pcmFrames.listen((frame) {
        if (!mounted ||
            !_voiceSnapshot.isRecording ||
            !_ownsVoiceCapture(gestureSeq)) {
          return;
        }
        _voiceSttSession?.appendPcmChunk(frame.pcm);
        final nextPeaks = List<int>.of(_voiceSnapshot.livePeaks)
          ..add(frame.peak);
        if (nextPeaks.length > 48) {
          nextPeaks.removeRange(0, nextPeaks.length - 48);
        }
        _voiceSnapshot = _voiceSnapshot.copyWith(
          elapsedMs: frame.elapsedMs,
          livePeaks: nextPeaks,
        );
      });

      if (sttSession != null) {
        unawaited(_voiceSttSub?.cancel());
        _voiceSttSub = sttSession.updates.listen((update) {
          if (!mounted ||
              !_voiceSnapshot.isRecording ||
              !_ownsVoiceCapture(gestureSeq)) {
            return;
          }
          _voiceSnapshot = _voiceSnapshot.copyWith(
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
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Could not start voice recording: $err')),
            );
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
    if (!_voiceSnapshot.isRecording ||
        _voiceSnapshot.isLocked ||
        _voiceSnapshot.isFinalizing) {
      return;
    }
    final inCancel = localOffsetFromOrigin.dx < -_kHomeCancelDragThresholdPx;
    final inLock =
        !inCancel && localOffsetFromOrigin.dy < -_kHomeLockDragThresholdPx;
    if (inCancel != _voiceSnapshot.inCancelZone ||
        inLock != _voiceSnapshot.inLockZone) {
      if (inCancel || inLock) {
        unawaited(HapticFeedback.selectionClick());
      }
      _voiceSnapshot = _voiceSnapshot.copyWith(
        inCancelZone: inCancel,
        inLockZone: inLock,
      );
    }
  }

  Future<void> _endVoiceHoldGesture() async {
    if (_voiceStarting) {
      _voiceGestureSeq++;
      return;
    }
    if (!_voiceSnapshot.isRecording ||
        _voiceSnapshot.isLocked ||
        _voiceSnapshot.isFinalizing) {
      return;
    }
    if (_voiceSnapshot.inCancelZone) {
      await _cancelVoiceRecording();
      return;
    }
    if (_voiceSnapshot.inLockZone) {
      _voiceHoldOrigin = null;
      unawaited(HapticFeedback.mediumImpact());
      _voiceSnapshot = _voiceSnapshot.copyWith(
        isLocked: true,
        inLockZone: false,
        inCancelZone: false,
      );
      return;
    }
    await _finishAndSendVoiceRecording();
  }

  Future<void> _abortVoiceHoldGesture() async {
    if (_voiceStarting) {
      _voiceGestureSeq++;
      return;
    }
    if (_voiceSnapshot.isRecording && !_voiceSnapshot.isLocked) {
      await _cancelVoiceRecording();
    }
  }

  void _lockVoiceHandsFree() {
    if (!_voiceSnapshot.isRecording ||
        _voiceSnapshot.isLocked ||
        _voiceSnapshot.isFinalizing) {
      return;
    }
    _voicePointerDown = false;
    _voiceHoldOrigin = null;
    _voiceSnapshot = _voiceSnapshot.copyWith(
      isLocked: true,
      inLockZone: false,
      inCancelZone: false,
    );
  }

  Future<void> _cancelVoiceRecording() async {
    _voiceHoldOrigin = null;
    unawaited(HapticFeedback.lightImpact());
    await _cleanupVoiceCapture(cancelNative: true);
  }

  Future<({
    VoiceRecordingArtifact? artifact,
    String transcript,
    VoiceTranscriptSource source,
  })> _finalizeActiveVoiceCapture() async {
    _voiceHoldOrigin = null;
    _voiceSnapshot = _voiceSnapshot.copyWith(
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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Voice finalize failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        _voiceSnapshot = PdaVoiceRecordingSnapshot.inactive;
      }
    }

    final source = stt != null && finalTranscript.isNotEmpty
        ? VoiceTranscriptSource.dashscopeRealtime
        : VoiceTranscriptSource.directAudio;
    return (artifact: artifact, transcript: finalTranscript, source: source);
  }

  Future<void> _finishAndStageVoiceRecording() async {
    if (!_voiceSnapshot.isRecording || _voiceSnapshot.isFinalizing) return;
    final gestureSeq = _voiceGestureSeq;
    final finalized = await _finalizeActiveVoiceCapture();
    final artifact = finalized.artifact;
    if (artifact == null) return;
    if (!mounted || !_ownsVoiceCapture(gestureSeq)) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      return;
    }
    if (artifact.durationMs < _kHomeMinVoiceDurationMs &&
        finalized.transcript.isEmpty) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      return;
    }
    final prev = _stagedVoiceClip;
    final clipId = 'home_staged_voice_${DateTime.now().microsecondsSinceEpoch}';
    _updateState(() {
      _stagedVoiceClip = PdaStagedVoiceClip(
        previewVoiceId: clipId,
        artifact: artifact,
        transcript: finalized.transcript,
        transcriptSource: finalized.source,
      );
      _omnibarSwallowEpoch++;
    });
    if (prev != null && prev.artifact.localPath != artifact.localPath) {
      _deleteOrphanVoiceFileQuietly(prev.artifact.localPath);
    }
  }

  Future<void> _finishAndSendVoiceRecording() async {
    if (!_voiceSnapshot.isRecording || _voiceSnapshot.isFinalizing) return;
    final gestureSeq = _voiceGestureSeq;
    final finalized = await _finalizeActiveVoiceCapture();
    final artifact = finalized.artifact;
    if (artifact == null) return;
    if (!mounted || !_ownsVoiceCapture(gestureSeq)) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      return;
    }
    if (artifact.durationMs < _kHomeMinVoiceDurationMs &&
        finalized.transcript.isEmpty) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hold the island border to record a voice message.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final clip = PdaStagedVoiceClip(
      previewVoiceId: 'home_voice_${DateTime.now().microsecondsSinceEpoch}',
      artifact: artifact,
      transcript: finalized.transcript,
      transcriptSource: finalized.source,
    );
    await _dispatchOmnibarCreateAndSend(inlineVoiceClip: clip);
  }

  Future<void> _toggleStagedVoicePlayback() async {
    if (_sending) return;
    final clip = _stagedVoiceClip;
    if (clip == null) return;
    await _controller.toggleVoicePlayback(
      voiceId: clip.previewVoiceId,
      localPath: clip.artifact.localPath,
    );
  }

  void _removeStagedVoiceClip() {
    if (_sending) return;
    final clip = _stagedVoiceClip;
    if (clip == null) return;
    unawaited(_controller.stopVoicePlayback());
    _updateState(() => _stagedVoiceClip = null);
    _deleteOrphanVoiceFileQuietly(clip.artifact.localPath);
  }

  void _deleteOrphanVoiceFileQuietly(String path) {
    final clean = path.trim();
    if (clean.isEmpty) return;
    unawaited(File(clean).delete().catchError((Object _) => File(clean)));
  }

  Future<void> _cleanupVoiceCapture({required bool cancelNative}) async {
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
      unawaited(_controller.voiceAudioBridge.cancelRecording());
    }
    if (mounted) {
      _voiceSnapshot = PdaVoiceRecordingSnapshot.inactive;
    }
  }
}
