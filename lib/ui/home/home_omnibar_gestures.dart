part of 'home_omnibar.dart';

/// 120Hz zero-rebuild pointer/compass gesture engine & input rows for
/// [HomeOmnibarState].
extension _HomeOmnibarGestures on HomeOmnibarState {
  void _triggerVoiceHoldFromTimer() {
    _voiceHoldTimer = null;
    if (!mounted ||
        _activePointerId == null ||
        _axis != HomeOmnibarAxis.none) {
      return;
    }
    if (_isRecording ||
        widget.isVoiceStarting ||
        widget.isSending ||
        widget.isSearchMode) {
      return;
    }
    _axis = HomeOmnibarAxis.voiceHold;
    if (widget.isTargetConstellationOpen) {
      widget.onToggleTargetConstellation(false);
    }
    if (widget.focusNode.hasFocus) {
      widget.focusNode.unfocus();
    }
    _poseNotifier.value = const HomeOmnibarGesturePose(
      axis: HomeOmnibarAxis.voiceHold,
    );
    widget.onVoiceHoldStart(_downGlobal);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    if (!_isRecording &&
        _isGlobalPointInsideKey(_actionGlyphKey, event.position)) {
      return;
    }
    _activePointerId = event.pointer;
    _downGlobal = event.position;
    _axis = HomeOmnibarAxis.none;
    _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
    _downStartedOnRim = false;
    _thresholdHapticFired = false;
    _voiceHoldTimer?.cancel();
    if (_reboundController.isAnimating) {
      _reboundSeq++;
      _reboundController.stop();
      _reboundController.value = 0.0;
      _reboundFrom = Offset.zero;
    }

    if (_isRecording ||
        widget.isSearchMode ||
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
        widget.attachedSessionRefs.isEmpty;
    if (isEmptyAndUnfocused || _downStartedOnRim) {
      _voiceHoldTimer = Timer(
        SkyIslandTokens.composerVoiceLongPressDuration,
        _triggerVoiceHoldFromTimer,
      );
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    final delta = event.position - _downGlobal;

    if (_axis == HomeOmnibarAxis.voiceHold) {
      widget.onVoicePointerMove(event);
      _poseNotifier.value = HomeOmnibarCompassSolver.evaluateVoiceHold(delta);
      return;
    }

    if (_isHandsFree) {
      if (_axis == HomeOmnibarAxis.none &&
          delta.distance >= SkyIslandTokens.composerSwipeEngagePx) {
        _axis = HomeOmnibarAxis.handsFreeDrag;
      }
      if (_axis == HomeOmnibarAxis.handsFreeDrag) {
        final pose = HomeOmnibarCompassSolver.evaluateHandsFreeDrag(delta);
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

    if (_voiceHoldTimer != null &&
        delta.distance > SkyIslandTokens.composerVoiceLongPressDriftPx) {
      _voiceHoldTimer?.cancel();
      _voiceHoldTimer = null;
    }

    if (_axis == HomeOmnibarAxis.none) {
      final activeCtrl = widget.isSearchMode
          ? widget.searchController
          : widget.textController;
      final allowHorizontal = SoloComposerCompassSolver.canStartHorizontalSwipe(
        activeCtrl.selection,
      );
      _axis = HomeOmnibarCompassSolver.resolveDirection(
        delta,
        isSearchMode: widget.isSearchMode,
        allowRightSend:
            allowHorizontal &&
            _hasSendableContent &&
            !widget.isSending &&
            widget.target != null,
        allowLeftSearch: allowHorizontal && !widget.isSending,
        allowUpTarget:
            !widget.isTargetConstellationOpen &&
            widget.nodes.isNotEmpty &&
            !widget.isSending &&
            HomeOmnibarCompassSolver.canStartUpwardTarget(
              textScrollOffset: _textScrollOffset,
              maxScrollExtent: _textMaxScrollExtent,
              startedOnRim: _downStartedOnRim,
            ),
        allowDownCloseTarget:
            widget.isTargetConstellationOpen && !widget.isSending,
        allowDownExitSearch: widget.isSearchMode && !widget.isSending,
      );
      if (_axis == HomeOmnibarAxis.none) return;
    }

    switch (_axis) {
      case HomeOmnibarAxis.rightSend:
        final pose = HomeOmnibarCompassSolver.evaluateRightSend(
          rawDx: delta.dx,
        );
        if (pose.sendProgress >= 1.0 && !_thresholdHapticFired) {
          _thresholdHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case HomeOmnibarAxis.rightExitSearch:
        final pose = HomeOmnibarCompassSolver.evaluateRightExitSearch(
          rawDx: delta.dx,
        );
        if (pose.searchProgress >= 1.0 && !_thresholdHapticFired) {
          _thresholdHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case HomeOmnibarAxis.downExitSearch:
        final pose = HomeOmnibarCompassSolver.evaluateDownExitSearch(
          rawDy: delta.dy,
        );
        if (pose.searchProgress >= 1.0 && !_thresholdHapticFired) {
          _thresholdHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case HomeOmnibarAxis.leftSearch:
        final pose = HomeOmnibarCompassSolver.evaluateLeftSearch(
          rawDx: delta.dx,
        );
        if (pose.searchProgress >= 1.0 && !_thresholdHapticFired) {
          _thresholdHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case HomeOmnibarAxis.upTarget:
        final pose = HomeOmnibarCompassSolver.evaluateUpTarget(
          rawDy: delta.dy,
        );
        if (pose.targetProgress >= 1.0 && !_thresholdHapticFired) {
          _thresholdHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case HomeOmnibarAxis.downCloseTarget:
        final pose = HomeOmnibarCompassSolver.evaluateDownCloseTarget(
          rawDy: delta.dy,
        );
        if (pose.targetProgress >= 1.0 && !_thresholdHapticFired) {
          _thresholdHapticFired = true;
          unawaited(HapticFeedback.selectionClick());
        }
        _poseNotifier.value = pose;

      case HomeOmnibarAxis.none:
      case HomeOmnibarAxis.voiceHold:
      case HomeOmnibarAxis.handsFreeDrag:
        break;
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    _voiceHoldTimer?.cancel();
    _voiceHoldTimer = null;

    final committedAxis = _axis;
    final committedPose = _poseNotifier.value;
    final wasHandsFree = _isHandsFree;
    final thresholdHapticFired = _thresholdHapticFired;
    _activePointerId = null;
    _axis = HomeOmnibarAxis.none;
    _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
    _thresholdHapticFired = false;

    if (committedAxis == HomeOmnibarAxis.voiceHold) {
      widget.onVoicePointerUp(event);
      _springPoseBackToIdle();
      return;
    }

    if (wasHandsFree) {
      _springPoseBackToIdle();
      if (committedAxis == HomeOmnibarAxis.none) {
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

    _springPoseBackToIdle();

    switch (committedAxis) {
      case HomeOmnibarAxis.rightSend:
        if (committedPose.sendProgress >= 1.0) {
          widget.onSend();
        }
      case HomeOmnibarAxis.leftSearch:
        if (committedPose.searchProgress >= 1.0) {
          widget.onEnterSearchMode();
        }
      case HomeOmnibarAxis.rightExitSearch:
      case HomeOmnibarAxis.downExitSearch:
        if (committedPose.searchProgress >= 1.0) {
          if (!thresholdHapticFired) {
            unawaited(HapticFeedback.selectionClick());
          }
          widget.onExitSearchMode();
        }
      case HomeOmnibarAxis.upTarget:
        if (committedPose.targetProgress >= 1.0) {
          widget.onToggleTargetConstellation(true);
        }
      case HomeOmnibarAxis.downCloseTarget:
        if (committedPose.targetProgress >= 1.0) {
          if (!thresholdHapticFired) {
            unawaited(HapticFeedback.selectionClick());
          }
          widget.onToggleTargetConstellation(false);
        }
      case HomeOmnibarAxis.none:
        final isTap =
            (event.position - _downGlobal).distance <
            SkyIslandTokens.composerSwipeEngagePx;
        if (!_isRecording && isTap) {
          if (widget.isSearchMode) {
            if (!widget.searchFocusNode.hasFocus) {
              widget.searchFocusNode.requestFocus();
            }
          } else {
            if (widget.isTargetConstellationOpen) {
              widget.onToggleTargetConstellation(false);
            }
            if (!widget.isFocused) {
              widget.focusNode.requestFocus();
            }
          }
        }
      case HomeOmnibarAxis.voiceHold:
      case HomeOmnibarAxis.handsFreeDrag:
        break;
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _voiceHoldTimer?.cancel();
    _voiceHoldTimer = null;
    final committedAxis = _axis;
    _activePointerId = null;
    _axis = HomeOmnibarAxis.none;
    _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
    _thresholdHapticFired = false;
    if (committedAxis == HomeOmnibarAxis.voiceHold) {
      widget.onVoicePointerCancel(event);
    }
    _springPoseBackToIdle();
  }

  Widget _buildOmnibarRow({
    required SkyIslandPalette palette,
    required PolyglotSurfaceTheme surface,
    required Color activeAccent,
  }) {
    final hint = widget.target?.placeholderText ?? 'Ask anything…';
    final showSendGlyph = _hasSendableContent;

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
            Expanded(
              child: Semantics(
                textField: true,
                label: 'New conversation prompt',
                child: TextField(
                  key: const ValueKey<String>('home-omnibar-text-field'),
                  controller: widget.textController,
                  focusNode: widget.focusNode,
                  scrollController: _textScrollController,
                  cursorColor: widget.isRoomMode
                      ? widget.roomStyle.accentWarm
                      : activeAccent,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) {
                    if (_hasSendableContent && !widget.isSending) {
                      widget.onSend();
                    }
                  },
                  style: PolyglotTypography.body(
                    surface.inkPrimary,
                    size: 14.0,
                  ).copyWith(height: 1.42),
                  decoration: InputDecoration(
                    hintText: hint,
                    hintMaxLines: 1,
                    hintStyle: PolyglotTypography.body(
                      surface.inkMuted,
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
                label: 'Start session and send',
                child: Tooltip(
                  message: 'Send',
                  child: GestureDetector(
                    key: const ValueKey<String>('home-omnibar-send-glyph'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.isSending ? null : widget.onSend,
                    child: SizedBox(
                      key: _actionGlyphKey,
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
                                Icons.arrow_upward_rounded,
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

  Widget _buildSearchRow({
    required SkyIslandPalette palette,
    required PolyglotSurfaceTheme surface,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: SkyIslandTokens.composerMinHeight,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SkyIslandTokens.spaceMd,
          SkyIslandTokens.spaceXxs,
          SkyIslandTokens.spaceXs,
          SkyIslandTokens.spaceXxs,
        ),
        child: Row(
          children: [
            Icon(
              Icons.search_rounded,
              size: 17,
              color: palette.settingsAccent,
            ),
            const SizedBox(width: SkyIslandTokens.spaceSm),
            Expanded(
              child: Semantics(
                textField: true,
                label: 'Search conversations',
                child: TextField(
                  key: const ValueKey<String>('home-omnibar-search-field'),
                  controller: widget.searchController,
                  focusNode: widget.searchFocusNode,
                  cursorColor: palette.settingsAccent,
                  textInputAction: TextInputAction.search,
                  onChanged: widget.onSearchChanged,
                  style: PolyglotTypography.body(
                    surface.inkPrimary,
                    size: 14.0,
                  ).copyWith(height: 1.42),
                  decoration: InputDecoration(
                    hintText: widget.activeWorld == HomeWorld.knowledge
                        ? 'Search notes…'
                        : 'Search sessions…',
                    hintMaxLines: 1,
                    hintStyle: PolyglotTypography.body(
                      surface.inkMuted,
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
            Semantics(
              button: true,
              label: 'Close search',
              child: GestureDetector(
                key: const ValueKey<String>('home-omnibar-search-clear'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onExitSearchMode,
                child: SizedBox(
                  key: _actionGlyphKey,
                  width: SkyIslandTokens.composerSendGlyphSize,
                  height: SkyIslandTokens.composerSendGlyphSize,
                  child: Center(
                    child: Icon(
                      Icons.close_rounded,
                      size: SkyIslandTokens.iconSizeLg,
                      color: palette.inkSecondary,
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
}

/// Zero-rebuild 120Hz dynamic rim highlight driven strictly by [poseNotifier].
final class _HomeOmnibarDynamicRimPainter extends CustomPainter {
  _HomeOmnibarDynamicRimPainter({
    required this.poseNotifier,
    required this.borderRadius,
    required this.palette,
    required this.accentColor,
  }) : super(repaint: poseNotifier);

  final ValueListenable<HomeOmnibarGesturePose> poseNotifier;
  final BorderRadius borderRadius;
  final SkyIslandPalette palette;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final pose = poseNotifier.value;
    Color? rimColor;
    var strength = 0.0;

    switch (pose.axis) {
      case HomeOmnibarAxis.rightSend:
        if (pose.sendProgress > 0.15) {
          rimColor = accentColor;
          strength = pose.sendProgress;
        }
      case HomeOmnibarAxis.leftSearch:
      case HomeOmnibarAxis.rightExitSearch:
      case HomeOmnibarAxis.downExitSearch:
        if (pose.searchProgress > 0.15) {
          rimColor = palette.settingsAccent;
          strength = pose.searchProgress;
        }
      case HomeOmnibarAxis.upTarget:
      case HomeOmnibarAxis.downCloseTarget:
        if (pose.targetProgress > 0.15) {
          rimColor = accentColor;
          strength = pose.targetProgress;
        }
      case HomeOmnibarAxis.voiceHold:
        if (pose.voiceCancelProgress > 0.15) {
          rimColor = palette.dangerAccent;
          strength = pose.voiceCancelProgress;
        }
      case HomeOmnibarAxis.handsFreeDrag:
        if (pose.voiceCancelProgress > 0.15) {
          rimColor = palette.dangerAccent;
          strength = pose.voiceCancelProgress;
        } else if (pose.sendProgress > 0.15) {
          rimColor = accentColor;
          strength = pose.sendProgress;
        }
      case HomeOmnibarAxis.none:
        break;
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
  bool shouldRepaint(covariant _HomeOmnibarDynamicRimPainter old) =>
      old.borderRadius != borderRadius ||
      old.accentColor != accentColor ||
      old.palette.brightness != palette.brightness;
}
