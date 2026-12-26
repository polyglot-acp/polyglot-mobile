part of 'chat_screen.dart';

/// Native press-and-hold / hands-free locked voice recording and live BYOK
/// STT orchestration for [_ChatScreenState] (ADR 0013).
extension _ChatScreenVoice on _ChatScreenState {
  static const int _kMinVoiceDurationMs = 350;
  static const double _kCancelDragThresholdPx = 64.0;
  static const double _kLockDragThresholdPx = 52.0;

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
    // Native recording is already cancelled by handleAppBackgrounded(); clean
    // up Flutter STT/subscriptions/overlay cleanly without a duplicate cancel.
    unawaited(_cleanupVoiceCapture(cancelNative: false));
  }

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
      // If the user released the button (or the Android permission dialog stole
      // focus and cancelled the pointer), abort cleanly without starting a
      // runaway recording.
      if (_isVoiceGestureStale(gestureSeq)) return;

      unawaited(HapticFeedback.mediumImpact());
      final sttSession = widget.controller.createVoiceSttSessionFor(
        widget.nodeId,
        widget.sessionId,
      );
      ownedSttSession = sttSession;
      final directOnly = sttSession == null;

      _voiceSttSession = sttSession;
      // Preserve _voiceHoldOrigin across the active press-and-hold gesture so
      // slide-left cancel and slide-up lock receive real movement deltas.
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

      // If pointer was released or cancelled while native startRecording() was
      // awaiting, cancel native capture immediately — ONLY if this coroutine
      // still owns the active start slot (so a stale coroutine from a previous
      // session never tears down a newer session's capture).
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
    final inCancel = localOffsetFromOrigin.dx < -_kCancelDragThresholdPx;
    final inLock =
        !inCancel && localOffsetFromOrigin.dy < -_kLockDragThresholdPx;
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

  void _stageVoiceClipFromFinalized({
    required VoiceRecordingArtifact artifact,
    required String transcript,
    required VoiceTranscriptSource source,
  }) {
    final prev = _stagedVoiceClip;
    final clipId = 'staged_voice_${DateTime.now().microsecondsSinceEpoch}';
    _updateState(() {
      _stagedVoiceClip = PdaStagedVoiceClip(
        previewVoiceId: clipId,
        artifact: artifact,
        transcript: transcript,
        transcriptSource: source,
      );
      _composerSwallowEpoch++;
    });
    if (prev != null && prev.artifact.localPath != artifact.localPath) {
      _deleteOrphanVoiceFileQuietly(prev.artifact.localPath);
    }
  }

  Future<void> _finishAndStageVoiceRecording() async {
    if (!_voiceSnapshot.isRecording || _voiceSnapshot.isFinalizing) return;
    final gestureSeq = _voiceGestureSeq;
    final targetNodeId = widget.nodeId;
    final targetSessionId = widget.sessionId;
    final finalized = await _finalizeActiveVoiceCapture();
    final artifact = finalized.artifact;
    if (artifact == null) return;
    if (!mounted ||
        !_ownsVoiceCapture(gestureSeq) ||
        widget.nodeId != targetNodeId ||
        widget.sessionId != targetSessionId) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      return;
    }
    if (artifact.durationMs < _kMinVoiceDurationMs &&
        finalized.transcript.isEmpty) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hold longer to record a voice clip.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    _stageVoiceClipFromFinalized(
      artifact: artifact,
      transcript: finalized.transcript,
      source: finalized.source,
    );
  }

  Future<void> _toggleStagedVoicePlayback() async {
    if (_sending) return;
    final clip = _stagedVoiceClip;
    if (clip == null) return;
    await widget.controller.toggleVoicePlayback(
      voiceId: clip.previewVoiceId,
      localPath: clip.artifact.localPath,
    );
  }

  void _removeStagedVoiceClip() {
    if (_sending) return;
    final clip = _stagedVoiceClip;
    if (clip == null) return;
    unawaited(widget.controller.stopVoicePlayback());
    _updateState(() => _stagedVoiceClip = null);
    _deleteOrphanVoiceFileQuietly(clip.artifact.localPath);
  }

  Future<void> _finishAndSendVoiceRecording() async {
    if (!_voiceSnapshot.isRecording || _voiceSnapshot.isFinalizing) return;
    final gestureSeq = _voiceGestureSeq;
    final targetNodeId = widget.nodeId;
    final targetSessionId = widget.sessionId;
    final finalized = await _finalizeActiveVoiceCapture();
    final artifact = finalized.artifact;
    final finalTranscript = finalized.transcript;

    if (artifact == null) return;
    if (!mounted ||
        !_ownsVoiceCapture(gestureSeq) ||
        widget.nodeId != targetNodeId ||
        widget.sessionId != targetSessionId) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      return;
    }
    if (artifact.durationMs < _kMinVoiceDurationMs && finalTranscript.isEmpty) {
      _deleteOrphanVoiceFileQuietly(artifact.localPath);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Hold the island border to record a voice message.'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final isLocal = widget.controller.isLocalNode(widget.nodeId);
    final prepared = prepareAttachmentsForWire(
      _pendingAttachments,
      isLocal: isLocal,
    );
    if (prepared.uploadingCount > 0 || prepared.failedCount > 0) {
      _stageVoiceClipFromFinalized(
        artifact: artifact,
        transcript: finalTranscript,
        source: finalized.source,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            prepared.uploadingCount > 0
                ? 'Voice clip staged while ${prepared.uploadingCount} attachment${prepared.uploadingCount == 1 ? '' : 's'} finish uploading.'
                : 'Voice clip staged — retry or remove failed attachments before sending.',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    final companionRaw = _composerController.text.trim();
    final companionPrompt = formatPromptWithQuote(companionRaw, _quotedSnippet);
    final consumedQuote =
        _quotedSnippet != null && companionPrompt != companionRaw;

    final clearedFanout = _armedFanout != null;
    if (clearedFanout) {
      _updateState(() => _armedFanout = null);
    }

    final resolved = widget.controller.resolveRunStatus(
      widget.nodeId,
      widget.sessionId,
    );
    final isRoomMode = widget.controller.isRoomMode;
    final effectiveDispatchMode = (!isRoomMode && resolved.isActive && isLocal)
        ? _dispatchMode
        : 'normal';

    _updateState(() => _sending = true);
    try {
      await widget.controller.sendVoiceMessage(
        nodeId: targetNodeId,
        sessionId: targetSessionId,
        artifact: artifact,
        transcript: finalTranscript,
        transcriptSource: finalized.source,
        extraAttachments: prepared.wireAttachments,
        companionText: companionPrompt,
        dispatchMode: effectiveDispatchMode,
      );
      if (mounted &&
          widget.nodeId == targetNodeId &&
          widget.sessionId == targetSessionId) {
        if (companionRaw.isNotEmpty) {
          _composerController.clear();
        }
        _updateState(() {
          _pendingAttachments.clear();
          if (consumedQuote) {
            _quotedSnippet = null;
          }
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
      _voiceSnapshot = PdaVoiceRecordingSnapshot.inactive;
    }
  }
}
