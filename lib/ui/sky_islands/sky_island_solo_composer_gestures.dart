part of 'sky_island_solo_composer.dart';

/// 120Hz zero-rebuild pointer/compass gesture engine for
/// [SkyIslandSoloComposerState].
extension _SkyIslandSoloComposerGestures on SkyIslandSoloComposerState {
  void _syncIslandOffset() {
    final notifier = widget.islandOffsetNotifier;
    if (notifier == null) return;
    final pose = _poseNotifier.value;
    final reboundT = _reboundController.value.clamp(0.0, 1.0);
    final next = pose.isDragging
        ? Offset(pose.translateX, pose.translateY)
        : _reboundFrom * reboundT;
    if (notifier.value == next) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_deferredOffsetSyncScheduled) return;
      _deferredOffsetSyncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _deferredOffsetSyncScheduled = false;
        if (!mounted) return;
        _syncIslandOffset();
      });
      return;
    }
    notifier.value = next;
  }

  void _triggerVoiceHoldFromTimer() {
    _voiceHoldTimer = null;
    if (!mounted || _activePointerId == null || _axis != SoloComposerAxis.none) {
      return;
    }
    if (_isRecording || widget.isVoiceStarting || widget.isSending) return;
    _axis = SoloComposerAxis.voiceHold;
    _closeAttachConstellation();
    if (widget.focusNode.hasFocus) {
      widget.focusNode.unfocus();
    }
    _poseNotifier.value = const SoloComposerGesturePose(
      axis: SoloComposerAxis.voiceHold,
    );
    widget.onVoiceHoldStart(_downGlobal);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    if (!_isRecording && _isGlobalPointInsideKey(_sendGlyphKey, event.position)) {
      return;
    }
    _activePointerId = event.pointer;
    _downGlobal = event.position;
    _prevGlobal = event.position;
    _prevTimeStamp = event.timeStamp;
    _smoothedSpeedPxPerSec = 0.0;
    _axis = SoloComposerAxis.none;
    _lastSendStage = SoloComposerSendStage.none;
    _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
    _draftLiftedThisGesture = false;
    _attachCloseHapticFired = false;
    _downStartedOnRim = false;
    _voiceHoldTimer?.cancel();
    _steerSecondHapticTimer?.cancel();
    if (_reboundController.isAnimating) {
      _reboundSeq++;
      _reboundController.stop();
      _reboundController.value = 0.0;
      _reboundFrom = Offset.zero;
    }

    if (_isRecording) return;
    if (widget.inShellMode ||
        widget.inSideBranch ||
        widget.isSending ||
        widget.isVoiceStarting) {
      return;
    }

    final box = _islandKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final localPos = box.globalToLocal(event.position);
    _downStartedOnRim = SoloComposerCompassSolver.isInVoiceTriggerZone(
      localPos: localPos,
      boxSize: box.size,
      isEmptyAndUnfocused: false,
    );
    final isEmptyAndUnfocused =
        !widget.isFocused &&
        !_hasSendableContent &&
        !widget.inShellMode &&
        !widget.inSideBranch;
    if (isEmptyAndUnfocused || _downStartedOnRim) {
      _voiceHoldTimer = Timer(
        SkyIslandTokens.composerVoiceLongPressDuration,
        _triggerVoiceHoldFromTimer,
      );
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    final dtSec =
        (event.timeStamp - _prevTimeStamp).inMicroseconds / 1000000.0;
    if (dtSec > 0.001 && dtSec < 0.25) {
      final instSpeed = (event.position - _prevGlobal).distance / dtSec;
      _smoothedSpeedPxPerSec =
          _smoothedSpeedPxPerSec * 0.55 + instSpeed * 0.45;
    }
    _prevGlobal = event.position;
    _prevTimeStamp = event.timeStamp;

    final delta = event.position - _downGlobal;

    // 1. Active hold-recording pointer stream.
    if (_axis == SoloComposerAxis.voiceHold) {
      widget.onVoicePointerMove(event);
      _poseNotifier.value = SoloComposerCompassSolver.evaluateVoiceHold(delta);
      return;
    }

    // 2. Hands-free acoustic ribbon gestures (`→` send, `←` cancel, `↑` stage).
    if (_isHandsFree) {
      if (_axis == SoloComposerAxis.none &&
          delta.distance >= SkyIslandTokens.composerSwipeEngagePx) {
        _axis = SoloComposerAxis.handsFreeDrag;
      }
      if (_axis == SoloComposerAxis.handsFreeDrag) {
        final pose = SoloComposerCompassSolver.evaluateHandsFreeDrag(delta);
        if (pose.handsFreeAction != _lastHandsFreeAction &&
            pose.handsFreeAction != SoloComposerHandsFreeAction.none) {
          unawaited(HapticFeedback.selectionClick());
        }
        _lastHandsFreeAction = pose.handsFreeAction;
        _poseNotifier.value = pose;
      }
      return;
    }

    if (_isRecording) return;

    // Cancel pending 160ms voice long-press as soon as thumb starts swiping.
    if (_voiceHoldTimer != null &&
        delta.distance > SkyIslandTokens.composerVoiceLongPressDriftPx) {
      _voiceHoldTimer?.cancel();
      _voiceHoldTimer = null;
    }

    // 3. Lock 4-way compass direction once displacement passes engage threshold.
    if (_axis == SoloComposerAxis.none) {
      final attachOpen = _attachOpenNotifier.value;
      final allowHorizontal = SoloComposerCompassSolver.canStartHorizontalSwipe(
        widget.textController.selection,
      );
      final allowRightCloseAttach =
          allowHorizontal && attachOpen && !_hasTextDraft && !widget.isSending;
      final allowRight =
          allowHorizontal && _hasSendableContent && !widget.isSending;
      final allowLeft =
          allowHorizontal &&
          !widget.inSideBranch &&
          !widget.isPickingAttachment &&
          !widget.isSending;
      final allowUp =
          widget.onLiftDraftToStage != null &&
          SoloComposerCompassSolver.canStartUpwardDraftLift(
            hasDraft: _hasTextDraft,
            textScrollOffset: _textScrollOffset,
            maxScrollExtent: _textMaxScrollExtent,
            startedOnRim: _downStartedOnRim,
          );
      final allowDownCloseAttach =
          attachOpen &&
          !widget.isSending &&
          (!_hasTextDraft || _textMaxScrollExtent <= 0.5 || _downStartedOnRim);
      _axis = SoloComposerCompassSolver.resolveDirection(
        delta,
        allowRight: allowRight,
        allowLeft: allowLeft,
        allowUp: allowUp,
        allowRightCloseAttach: allowRightCloseAttach,
        allowDownCloseAttach: allowDownCloseAttach,
      );
      if (_axis == SoloComposerAxis.rightSend ||
          _axis == SoloComposerAxis.upDraftLift) {
        _closeAttachConstellation();
      }
      if (_axis == SoloComposerAxis.none) return;
    }

    switch (_axis) {
      case SoloComposerAxis.rightSend:
        final pose = SoloComposerCompassSolver.evaluateRightSwipe(
          rawDx: delta.dx,
          isRunning: _canQueueOrSteer,
          flickSpeedPxPerSec: _smoothedSpeedPxPerSec,
          previousStage: _lastSendStage,
        );
        if (pose.sendStage != _lastSendStage) {
          if (pose.sendStage == SoloComposerSendStage.steer) {
            unawaited(HapticFeedback.heavyImpact());
            _steerSecondHapticTimer?.cancel();
            _steerSecondHapticTimer = Timer(
              SkyIslandTokens.composerSteerDoubleHapticDelay,
              () => unawaited(HapticFeedback.mediumImpact()),
            );
          } else if (pose.sendStage == SoloComposerSendStage.sendOrQueue) {
            unawaited(HapticFeedback.selectionClick());
          }
        }
        _lastSendStage = pose.sendStage;
        _poseNotifier.value = pose;

      case SoloComposerAxis.leftAttach:
        final alreadyOpen = _attachOpenNotifier.value;
        if (!alreadyOpen &&
            -delta.dx >= SkyIslandTokens.composerAttachThresholdPx) {
          _attachOpenNotifier.value = true;
          unawaited(HapticFeedback.selectionClick());
        }
        int? hovered;
        if (_attachOpenNotifier.value) {
          hovered = SoloComposerCompassSolver.resolveHoveredAttachIndex(
            globalPosition: event.position,
            shardRects: _readShardRects(),
          );
          if (hovered != _hoveredAttachNotifier.value) {
            _hoveredAttachNotifier.value = hovered;
            if (hovered != null) {
              unawaited(HapticFeedback.selectionClick());
            }
          }
        }
        _poseNotifier.value = SoloComposerCompassSolver.evaluateLeftAttach(
          rawDx: delta.dx,
          alreadyOpen: _attachOpenNotifier.value,
          hoveredAttachIndex: hovered,
        );

      case SoloComposerAxis.rightCloseAttach:
        final pose = SoloComposerCompassSolver.evaluateRightCloseAttach(
          rawDx: delta.dx,
        );
        if (pose.attachProgress >= 1.0 && !_attachCloseHapticFired) {
          _attachCloseHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case SoloComposerAxis.downCloseAttach:
        final pose = SoloComposerCompassSolver.evaluateDownCloseAttach(
          rawDy: delta.dy,
        );
        if (pose.attachProgress >= 1.0 && !_attachCloseHapticFired) {
          _attachCloseHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case SoloComposerAxis.upDraftLift:
        if (_draftLiftedThisGesture) return;
        final pose = SoloComposerCompassSolver.evaluateUpDraftLift(
          rawDy: delta.dy,
        );
        _poseNotifier.value = pose;
        if (pose.draftLiftProgress >= 1.0) {
          _draftLiftedThisGesture = true;
          _springPoseBackToIdle();
          widget.onLiftDraftToStage?.call(event.position, event.pointer);
        }

      case SoloComposerAxis.none:
      case SoloComposerAxis.voiceHold:
      case SoloComposerAxis.handsFreeDrag:
        break;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _voiceHoldTimer?.cancel();
    _voiceHoldTimer = null;
    _steerSecondHapticTimer?.cancel();
    _steerSecondHapticTimer = null;

    final committedAxis = _axis;
    final committedPose = _poseNotifier.value;
    final wasHandsFree = _isHandsFree;
    _activePointerId = null;
    _axis = SoloComposerAxis.none;
    _lastSendStage = SoloComposerSendStage.none;
    _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
    _attachCloseHapticFired = false;

    if (committedAxis == SoloComposerAxis.voiceHold) {
      widget.onVoicePointerUp(event);
      _springPoseBackToIdle();
      return;
    }

    if (wasHandsFree) {
      _springPoseBackToIdle();
      if (committedAxis == SoloComposerAxis.none) {
        unawaited(HapticFeedback.selectionClick());
        widget.onVoiceStageClip();
        return;
      }
      switch (committedPose.handsFreeAction) {
        case SoloComposerHandsFreeAction.send:
          unawaited(HapticFeedback.mediumImpact());
          widget.onVoiceSend();
        case SoloComposerHandsFreeAction.cancel:
          widget.onVoiceCancel();
        case SoloComposerHandsFreeAction.stage:
          unawaited(HapticFeedback.selectionClick());
          widget.onVoiceStageClip();
        case SoloComposerHandsFreeAction.none:
          break;
      }
      return;
    }

    if (committedAxis == SoloComposerAxis.rightSend) {
      _springPoseBackToIdle();
      if (committedPose.sendStage == SoloComposerSendStage.steer &&
          _canQueueOrSteer) {
        widget.onSend(dispatchModeOverride: 'steer');
      } else if (committedPose.sendStage == SoloComposerSendStage.sendOrQueue) {
        widget.onSend(
          dispatchModeOverride: _canQueueOrSteer ? 'normal' : null,
        );
      }
      return;
    }

    if (committedAxis == SoloComposerAxis.leftAttach) {
      final hovered = _hoveredAttachNotifier.value;
      _hoveredAttachNotifier.value = null;
      _springPoseBackToIdle();
      if (hovered != null &&
          hovered >= 0 &&
          hovered < kSoloComposerAttachShards.length) {
        _closeAttachConstellation();
        unawaited(HapticFeedback.mediumImpact());
        widget.onPickAttachmentSource(
          kSoloComposerAttachShards[hovered].source,
        );
      }
      return;
    }

    if (committedAxis == SoloComposerAxis.rightCloseAttach ||
        committedAxis == SoloComposerAxis.downCloseAttach) {
      _springPoseBackToIdle();
      if (committedPose.attachProgress >= 1.0) {
        _closeAttachConstellation();
      }
      return;
    }

    if (committedAxis == SoloComposerAxis.upDraftLift) {
      final wasLifted = _draftLiftedThisGesture;
      _draftLiftedThisGesture = false;
      if (!wasLifted) {
        _springPoseBackToIdle();
      }
      return;
    }

    // Clean tap on the lone island focuses TextField and dismisses attach shards.
    final isTap =
        (event.position - _downGlobal).distance <
        SkyIslandTokens.composerSwipeEngagePx;
    if (!_isRecording && isTap) {
      _closeAttachConstellation();
      if (!widget.isFocused) {
        widget.focusNode.requestFocus();
      }
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _voiceHoldTimer?.cancel();
    _voiceHoldTimer = null;
    _steerSecondHapticTimer?.cancel();
    _steerSecondHapticTimer = null;
    final committedAxis = _axis;
    final wasLifted = _draftLiftedThisGesture;
    _activePointerId = null;
    _axis = SoloComposerAxis.none;
    _draftLiftedThisGesture = false;
    _attachCloseHapticFired = false;
    _lastSendStage = SoloComposerSendStage.none;
    _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
    _hoveredAttachNotifier.value = null;
    if (committedAxis == SoloComposerAxis.voiceHold) {
      widget.onVoicePointerCancel(event);
    }
    if (committedAxis != SoloComposerAxis.upDraftLift || !wasLifted) {
      _springPoseBackToIdle();
    }
  }

  Widget _buildTypingRow(
    BuildContext context, {
    required SkyIslandPalette palette,
    required PolyglotColors colors,
    required PolyglotSurfaceTheme surface,
    required Color shellAccent,
    required Color activeAccent,
    required bool showSendGlyph,
    required bool disableAnimations,
  }) {
    final sendLabel = widget.inShellMode
        ? 'Run shell command'
        : _canQueueOrSteer
        ? 'Queue prompt (long press to steer)'
        : 'Send';
    final trimmedLiveLabel = widget.liveStatusLabel?.trim();
    final hasLiveLabel =
        trimmedLiveLabel != null && trimmedLiveLabel.isNotEmpty;
    final showInlineLiveStatus =
        widget.isRunning &&
        !_isRecording &&
        !widget.inShellMode &&
        (hasLiveLabel || widget.liveStatusColor != null);
    final effectiveLiveColor =
        widget.liveStatusColor ??
        (widget.isRoomMode ? palette.roomAccent : activeAccent);
    final useLiveHint = showInlineLiveStatus && hasLiveLabel;
    final effectiveHintText = useLiveHint ? trimmedLiveLabel : widget.hintText;
    final effectiveHintColor = useLiveHint
        ? Color.lerp(surface.inkSecondary, effectiveLiveColor, 0.45)!
        : surface.inkMuted;

    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: SkyIslandTokens.composerMinHeight,
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          SkyIslandTokens.spaceMd,
          SkyIslandTokens.spaceXxs,
          showSendGlyph ? SkyIslandTokens.spaceXs : SkyIslandTokens.spaceMd,
          SkyIslandTokens.spaceXxs,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (widget.inShellMode)
              Padding(
                padding: const EdgeInsets.only(
                  right: SkyIslandTokens.spaceXs,
                  bottom: 10.0,
                ),
                child: Text(
                  widget.shellMode == PdaComposerShellMode.localOnly
                      ? '!! \$'
                      : '! \$',
                  key: const ValueKey<String>('composer-shell-prefix-badge'),
                  style: SkyIslandTokens.monoStyle(
                    shellAccent,
                    size: SkyIslandTokens.textEmphasis,
                    weight: FontWeight.w700,
                  ),
                ),
              )
            else if (showInlineLiveStatus)
              Padding(
                key: const ValueKey<String>('solo-composer-live-status-dot'),
                padding: const EdgeInsets.only(right: SkyIslandTokens.spaceSm),
                child: SizedBox(
                  height: 40.0,
                  child: Center(
                    child: StatusDot(
                      color: effectiveLiveColor,
                      size: SkyIslandTokens.statusDotMd,
                      pulsing: !disableAnimations,
                      glow: true,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Semantics(
                textField: true,
                label: 'Message input',
                child: TextField(
                  key: const ValueKey<String>('solo-composer-text-field'),
                  controller: widget.textController,
                  scrollController: _textScrollController,
                  focusNode: widget.focusNode,
                  cursorColor: widget.isRoomMode
                      ? widget.roomStyle.accentWarm
                      : activeAccent,
                  minLines: 1,
                  maxLines: 5,
                  textInputAction: TextInputAction.newline,
                  style:
                      (widget.inShellMode
                              ? PolyglotTypography.mono(
                                  surface.inkPrimary,
                                  size: 13.5,
                                )
                              : PolyglotTypography.body(
                                  surface.inkPrimary,
                                  size: 14.0,
                                ))
                          .copyWith(height: 1.42),
                  decoration: InputDecoration(
                    hintText: effectiveHintText,
                    hintMaxLines: 1,
                    hintStyle: PolyglotTypography.body(
                      effectiveHintColor,
                      size: 13.5,
                    ).copyWith(height: 1.42),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10.0),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                  ),
                ),
              ),
            ),
            if (showSendGlyph)
              Semantics(
                button: true,
                label: sendLabel,
                child: Tooltip(
                  message: sendLabel,
                  child: GestureDetector(
                    key: const ValueKey<String>('solo-composer-send-glyph'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.isSending
                        ? null
                        : () => widget.onSend(
                            dispatchModeOverride: _canQueueOrSteer
                                ? 'normal'
                                : null,
                          ),
                    onLongPress: (_canQueueOrSteer && !widget.isSending)
                        ? () {
                            unawaited(HapticFeedback.heavyImpact());
                            widget.onSend(dispatchModeOverride: 'steer');
                          }
                        : null,
                    child: SizedBox(
                      key: _sendGlyphKey,
                      width: SkyIslandTokens.composerSendGlyphSize,
                      height: SkyIslandTokens.composerSendGlyphSize,
                      child: Center(
                        child: widget.isSending
                            ? SizedBox(
                                width: SkyIslandTokens.iconSizeMd,
                                height: SkyIslandTokens.iconSizeMd,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: activeAccent,
                                ),
                              )
                            : Icon(
                                widget.inShellMode
                                    ? Icons.terminal_rounded
                                    : Icons.arrow_upward_rounded,
                                size: SkyIslandTokens.iconSizeLg,
                                color: activeAccent.withValues(
                                  alpha: SkyIslandTokens.alphaActiveLabel,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompassCue({
    required SoloComposerGesturePose pose,
    required SkyIslandPalette palette,
    required Color activeAccent,
  }) {
    String? label;
    Color color = activeAccent;

    if (widget.isDropTargetArmed && !_isRecording) {
      label = widget.dropTargetHint ?? 'DROP TO ATTACH CONTEXT';
    } else if (pose.axis == SoloComposerAxis.rightSend) {
      if (pose.sendStage == SoloComposerSendStage.steer && _canQueueOrSteer) {
        label = 'STEER ⚡';
        color = palette.roomAccent;
      } else if (pose.sendStage == SoloComposerSendStage.sendOrQueue) {
        label = _canQueueOrSteer ? 'QUEUE →' : 'SEND →';
      } else if (pose.sendProgress > 0.25) {
        label = _canQueueOrSteer ? 'QUEUE →' : 'SEND →';
        color = palette.inkSecondary;
      }
    } else if (pose.axis == SoloComposerAxis.rightCloseAttach &&
        pose.attachProgress > 0.20) {
      label = 'CLOSE ATTACH →';
      color = palette.inkSecondary;
    } else if (pose.axis == SoloComposerAxis.downCloseAttach &&
        pose.attachProgress > 0.20) {
      label = '↓ CLOSE ATTACH';
      color = palette.inkSecondary;
    } else if (pose.axis == SoloComposerAxis.upDraftLift &&
        pose.draftLiftProgress > 0.20) {
      label = '↑ LIFT DRAFT';
    } else if (pose.axis == SoloComposerAxis.handsFreeDrag) {
      switch (pose.handsFreeAction) {
        case SoloComposerHandsFreeAction.send:
          label = 'SEND VOICE →';
        case SoloComposerHandsFreeAction.cancel:
          label = '← DISCARD';
          color = palette.dangerAccent;
        case SoloComposerHandsFreeAction.stage:
          label = '↑ STAGE CLIP';
          color = palette.settingsAccent;
        case SoloComposerHandsFreeAction.none:
          break;
      }
    }

    if (label == null) return const SizedBox.shrink();
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        key: widget.isDropTargetArmed
            ? const ValueKey<String>('composer-magnetic-lip-hint')
            : const ValueKey<String>('solo-composer-compass-cue'),
        padding: const EdgeInsets.only(bottom: SkyIslandTokens.spaceXs),
        child: DecoratedBox(
          key: const ValueKey<String>('solo-composer-compass-cue-pill'),
          decoration: BoxDecoration(
            color: palette.surfaceBase.withValues(
              alpha: SkyIslandTokens.surfaceOpacityElevated,
            ),
            borderRadius: BorderRadius.circular(
              SkyIslandTokens.composerPillRadius,
            ),
            border: Border.all(
              color: palette.hairline,
              width: SkyIslandTokens.lightGlassHairlineWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: palette.shadowColor.withValues(alpha: 0.08),
                blurRadius: SkyIslandTokens.spaceSm,
                offset: const Offset(0.0, 2.0),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 10.0,
              vertical: 4.0,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SkyIslandTokens.monoStyle(
                color,
                size: SkyIslandTokens.textMicro,
                weight: FontWeight.w700,
                letterSpacing: SkyIslandTokens.letterSpacingArmed,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Zero-rebuild 120Hz dynamic rim painter driven solely by [poseNotifier] for
/// Stage-2 amber Steer flash and danger-amber voice cancel rim transitions.
final class _SoloComposerDynamicRimPainter extends CustomPainter {
  _SoloComposerDynamicRimPainter({
    required this.poseNotifier,
    required this.borderRadius,
    required this.palette,
    required this.accentColor,
  }) : super(repaint: poseNotifier);

  final ValueListenable<SoloComposerGesturePose> poseNotifier;
  final BorderRadius borderRadius;
  final SkyIslandPalette palette;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final pose = poseNotifier.value;
    Color? rimColor;
    var strength = 0.0;

    if (pose.axis == SoloComposerAxis.rightSend) {
      if (pose.sendStage == SoloComposerSendStage.steer) {
        rimColor = palette.roomAccent;
        strength = 1.0;
      } else if (pose.steerProgress > 0.05) {
        rimColor = Color.lerp(
          accentColor,
          palette.roomAccent,
          pose.steerProgress,
        );
        strength = SkyIslandTokens.alphaActiveLabel;
      } else if (pose.sendStage == SoloComposerSendStage.sendOrQueue) {
        rimColor = accentColor;
        strength = SkyIslandTokens.alphaSecondaryLabel;
      }
    } else if ((pose.axis == SoloComposerAxis.rightCloseAttach ||
            pose.axis == SoloComposerAxis.downCloseAttach) &&
        pose.attachProgress > 0.15) {
      rimColor = accentColor;
      strength = pose.attachProgress * SkyIslandTokens.alphaSecondaryLabel;
    } else if (pose.axis == SoloComposerAxis.voiceHold &&
        pose.voiceCancelProgress > 0.15) {
      rimColor = palette.dangerAccent;
      strength = pose.voiceCancelProgress;
    } else if (pose.axis == SoloComposerAxis.handsFreeDrag) {
      if (pose.voiceCancelProgress > 0.15) {
        rimColor = palette.dangerAccent;
        strength = pose.voiceCancelProgress;
      } else if (pose.sendProgress > 0.15) {
        rimColor = accentColor;
        strength = pose.sendProgress;
      } else if (pose.draftLiftProgress > 0.15) {
        rimColor = palette.settingsAccent;
        strength = pose.draftLiftProgress;
      }
    }

    if (rimColor == null || strength <= 0.01) return;
    final rect = Offset.zero & size;
    final strokeRRect = borderRadius
        .toRRect(rect)
        .deflate(SkyIslandTokens.rimWidthArmed * 0.5);
    canvas.drawRRect(
      strokeRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = SkyIslandTokens.rimWidthArmed
        ..color = rimColor.withValues(alpha: strength.clamp(0.0, 1.0)),
    );
  }

  @override
  bool shouldRepaint(covariant _SoloComposerDynamicRimPainter old) =>
      old.borderRadius != borderRadius ||
      old.accentColor != accentColor ||
      old.palette.brightness != palette.brightness;
}
