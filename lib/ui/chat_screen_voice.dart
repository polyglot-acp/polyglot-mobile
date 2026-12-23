part of 'chat_screen.dart';

/// Native press-and-hold / hands-free locked voice recording and live BYOK
/// STT orchestration for [_ChatScreenState] (ADR 0013).
extension _ChatScreenVoice on _ChatScreenState {
  static const int _kMinVoiceDurationMs = 350;
  static const double _kCancelDragThresholdPx = 64.0;
  static const double _kLockDragThresholdPx = 52.0;

  bool _isVoiceGestureStale(int gestureSeq) =>
      !mounted || !_voicePointerDown || _voiceGestureSeq != gestureSeq;

  Future<void> _startVoiceHoldRecording(int gestureSeq) async {
    if (_voiceStarting ||
        _voiceSnapshot.isRecording ||
        _voiceSnapshot.isFinalizing ||
        _sending) {
      return;
    }
    final bridge = widget.controller.voiceAudioBridge;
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
    try {
      var permitted = await bridge.hasRecordPermission();
      if (_isVoiceGestureStale(gestureSeq)) return;
      if (!permitted) {
        permitted = await bridge.requestRecordPermission();
      }
      if (!mounted) return;
      if (!permitted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Microphone permission is required to record voice messages.',
            ),
          ),
        );
        return;
      }
      // If the user released the button (or the Android permission dialog stole
      // focus and cancelled the pointer), abort cleanly without starting a
      // runaway recording.
      if (_isVoiceGestureStale(gestureSeq)) return;

      unawaited(HapticFeedback.mediumImpact());
      final sttSession = widget.controller.createVoiceSttSessionFor(
        widget.nodeId,
        widget.sessionId,
      );
      final directOnly = sttSession == null;

      _voiceSttSession = sttSession;
      // Preserve _voiceHoldOrigin across the active press-and-hold gesture so
      // slide-left cancel and slide-up lock receive real movement deltas.
      _updateState(() {
        _voiceSnapshot = PdaVoiceRecordingSnapshot(
          isRecording: true,
          directAudioOnly: directOnly,
          statusHint: directOnly
              ? 'Direct native audio — your agent will listen directly.'
              : 'Connecting live transcript…',
        );
      });

      unawaited(_voicePcmSub?.cancel());
      _voicePcmSub = bridge.pcmFrames.listen((frame) {
        if (!mounted || !_voiceSnapshot.isRecording) return;
        _voiceSttSession?.appendPcmChunk(frame.pcm);
        final nextPeaks = List<int>.of(_voiceSnapshot.livePeaks)
          ..add(frame.peak);
        if (nextPeaks.length > 48) {
          nextPeaks.removeRange(0, nextPeaks.length - 48);
        }
        _updateState(() {
          _voiceSnapshot = _voiceSnapshot.copyWith(
            elapsedMs: frame.elapsedMs,
            livePeaks: nextPeaks,
          );
        });
      });

      if (sttSession != null) {
        unawaited(_voiceSttSub?.cancel());
        _voiceSttSub = sttSession.updates.listen((update) {
          if (!mounted || !_voiceSnapshot.isRecording) return;
          _updateState(() {
            _voiceSnapshot = _voiceSnapshot.copyWith(
              confirmedText: update.confirmedText,
              interimStash: update.interimStash,
              sttConnected: update.connected,
              statusHint: update.error != null
                  ? 'Live STT fallback: audio still recording'
                  : 'Listening…',
            );
          });
        });
        unawaited(sttSession.start());
      }

      try {
        await bridge.startRecording();
      } catch (err) {
        await _cleanupVoiceCapture(cancelNative: true);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not start voice recording: $err')),
          );
        }
        return;
      }

      // If pointer was released or cancelled while native startRecording() was
      // awaiting, cancel native capture immediately instead of running away.
      if (_isVoiceGestureStale(gestureSeq)) {
        await _cleanupVoiceCapture(cancelNative: true);
      }
    } finally {
      _voiceStarting = false;
    }
  }

  void _updateVoiceHoldGesture(Offset localOffsetFromOrigin) {
    if (!_voiceSnapshot.isRecording ||
        _voiceSnapshot.isLocked ||
        _voiceSnapshot.isFinalizing) {
      return;
    }
    final inCancel = localOffsetFromOrigin.dx < -_kCancelDragThresholdPx;
    final inLock =
        !inCancel && localOffsetFromOrigin.dy < -_kLockDragThresholdPx;
    if (inCancel != _voiceSnapshot.inCancelZone ||
        inLock != _voiceSnapshot.inLockZone) {
      if (inCancel || inLock) {
        unawaited(HapticFeedback.selectionClick());
      }
      _updateState(() {
        _voiceSnapshot = _voiceSnapshot.copyWith(
          inCancelZone: inCancel,
          inLockZone: inLock,
        );
      });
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
      _updateState(() {
        _voiceSnapshot = _voiceSnapshot.copyWith(
          isLocked: true,
          inLockZone: false,
          inCancelZone: false,
        );
      });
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

  Future<void> _cancelVoiceRecording() async {
    _voiceHoldOrigin = null;
    unawaited(HapticFeedback.lightImpact());
    await _cleanupVoiceCapture(cancelNative: true);
  }

  Future<void> _finishAndSendVoiceRecording() async {
    if (!_voiceSnapshot.isRecording || _voiceSnapshot.isFinalizing) return;
    _voiceHoldOrigin = null;
    _updateState(() {
      _voiceSnapshot = _voiceSnapshot.copyWith(
        isFinalizing: true,
        inCancelZone: false,
        inLockZone: false,
      );
    });

    final stt = _voiceSttSession;
    _voiceSttSession = null;
    unawaited(_voicePcmSub?.cancel());
    _voicePcmSub = null;
    unawaited(_voiceSttSub?.cancel());
    _voiceSttSub = null;

    VoiceRecordingArtifact? artifact;
    String finalTranscript = '';
    try {
      final stopFuture = widget.controller.voiceAudioBridge.stopRecording();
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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Voice finalize failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        _updateState(() => _voiceSnapshot = PdaVoiceRecordingSnapshot.inactive);
      }
    }

    if (!mounted || artifact == null) return;
    if (artifact.durationMs < _kMinVoiceDurationMs && finalTranscript.isEmpty) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hold the mic button to record a voice message.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final clearedFanout = _armedFanout != null;
    if (clearedFanout) {
      _updateState(() => _armedFanout = null);
    }

    final resolved = widget.controller.resolveRunStatus(
      widget.nodeId,
      widget.sessionId,
    );
    final isLocal = widget.controller.isLocalNode(widget.nodeId);
    final effectiveDispatchMode = (resolved.isActive && isLocal)
        ? _dispatchMode
        : 'normal';

    _updateState(() => _sending = true);
    try {
      await widget.controller.sendVoiceMessage(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        artifact: artifact,
        transcript: finalTranscript,
        transcriptSource: stt != null && finalTranscript.isNotEmpty
            ? VoiceTranscriptSource.dashscopeRealtime
            : VoiceTranscriptSource.directAudio,
        dispatchMode: effectiveDispatchMode,
      );
      if (mounted) {
        _updateState(() {
          if (_dispatchMode != 'normal') {
            _dispatchMode = 'normal';
          }
        });
        if (clearedFanout) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Voice message sent to main thread; branch fanout cleared.',
              ),
              duration: Duration(seconds: 2),
            ),
          );
        }
        _scrollToBottom();
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Voice send failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        _updateState(() => _sending = false);
      }
    }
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
      unawaited(widget.controller.voiceAudioBridge.cancelRecording());
    }
    if (mounted) {
      _updateState(() => _voiceSnapshot = PdaVoiceRecordingSnapshot.inactive);
    }
  }
}
