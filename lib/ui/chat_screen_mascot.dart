part of 'chat_screen.dart';

extension _ChatScreenMascot on _ChatScreenState {
  void _initMascotHost() {
    _mascotHost.controller.resetObservedUiModeEpoch(
      widget.controller.uiModeTransitionEpoch.value,
    );
    _roomWhisperPeekNotifier.addListener(_onMascotReactiveSignalChanged);
    _settingsOpenNotifier.addListener(_onMascotReactiveSignalChanged);
    _fleetDrawerOpenNotifier.addListener(_onMascotReactiveSignalChanged);
    _arcRecedeCanvas.addListener(_onMascotReactiveSignalChanged);
    _voiceSnapshotNotifier.addListener(_onMascotReactiveSignalChanged);
    _composerFocusNode.addListener(_onMascotReactiveSignalChanged);
    _composerController.addListener(_onMascotReactiveSignalChanged);
    widget.controller.uiModeTransitionEpoch.addListener(
      _onMascotUiModeEpochChanged,
    );
    _mascotHost.attachDeckListenable(
      _workspaceStage?.deckOpenListenable,
      _onMascotReactiveSignalChanged,
    );
  }

  void _onMascotWidgetUpdated(ChatScreen oldWidget) {
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.uiModeTransitionEpoch.removeListener(
        _onMascotUiModeEpochChanged,
      );
      _mascotHost.controller.resetObservedUiModeEpoch(
        widget.controller.uiModeTransitionEpoch.value,
      );
      widget.controller.uiModeTransitionEpoch.addListener(
        _onMascotUiModeEpochChanged,
      );
    }
    if (!identical(oldWidget.controller, widget.controller) ||
        oldWidget.nodeId != widget.nodeId ||
        oldWidget.sessionId != widget.sessionId) {
      _mascotHost.composerIslandOffset.value = Offset.zero;
    }
    _mascotHost.attachDeckListenable(
      _workspaceStage?.deckOpenListenable,
      _onMascotReactiveSignalChanged,
    );
  }

  void _disposeMascotHost() {
    widget.controller.uiModeTransitionEpoch.removeListener(
      _onMascotUiModeEpochChanged,
    );
    _roomWhisperPeekNotifier.removeListener(_onMascotReactiveSignalChanged);
    _settingsOpenNotifier.removeListener(_onMascotReactiveSignalChanged);
    _fleetDrawerOpenNotifier.removeListener(_onMascotReactiveSignalChanged);
    _arcRecedeCanvas.removeListener(_onMascotReactiveSignalChanged);
    _voiceSnapshotNotifier.removeListener(_onMascotReactiveSignalChanged);
    _composerFocusNode.removeListener(_onMascotReactiveSignalChanged);
    _composerController.removeListener(_onMascotReactiveSignalChanged);
    _mascotHost.dispose();
  }

  void _syncMascotReactiveInput({required bool notify}) {
    _mascotHost.syncInput(
      pack: widget.controller.roomPack?.mascot,
      isComposerFocused: _composerFocusNode.hasFocus,
      hasDraftText: _composerController.text.trim().isNotEmpty,
      whisperPeekProgress: _roomWhisperPeekNotifier.value,
      settingsOpen: _settingsOpenNotifier.value,
      fleetOpen: _fleetDrawerOpenNotifier.value,
      voiceActive:
          _voiceSnapshot.isRecording ||
          _voiceSnapshot.isFinalizing ||
          _voiceStarting,
      arcRecedeActive: _arcRecedeCanvas.value,
      notify: notify,
    );
  }

  void _onMascotReactiveSignalChanged() {
    if (!mounted) return;
    _syncMascotReactiveInput(notify: true);
  }

  void _onMascotUiModeEpochChanged() {
    if (!mounted) return;
    _mascotHost.controller.observeUiModeEpoch(
      widget.controller.uiModeTransitionEpoch.value,
    );
  }

  void _syncMascotHostFromBuild(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
    required bool overlaysAllowed,
    required bool overlaysBlocked,
  }) {
    _mascotHost.attachDeckListenable(
      _workspaceStage?.deckOpenListenable,
      _onMascotReactiveSignalChanged,
    );
    _mascotHost.isRoomMode = widget.controller.isRoomMode;
    _mascotHost.isThinking = resolvedStatus.isActive;
    _mascotHost.isRateLimited429 =
        resolvedStatus.phase == PdaRunPhase.error &&
        (ChatMascotStageHost.isRateLimitSummary(resolvedStatus.detail) ||
            ChatMascotStageHost.isRateLimitSummary(resolvedStatus.label));
    _mascotHost.overlaysAllowed = overlaysAllowed;
    _mascotHost.overlaysBlockedByBuild = overlaysBlocked;
    _mascotHost.animationsDisabled = MediaQuery.disableAnimationsOf(context);
    _syncMascotReactiveInput(notify: false);
  }

  double get _mascotBottomCushionDp =>
      (widget.controller.roomPack?.mascot?.isActive ?? false) ? 54.0 : 28.0;

  List<Widget> _buildMascotTopCurtainLayers(BuildContext context) =>
      _mascotHost.buildTopCurtainLayers(
        context,
        pack: widget.controller.roomPack?.mascot,
      );

  List<Widget> _buildMascotComposerLayers(
    BuildContext context, {
    required Size stageSize,
  }) => _mascotHost.buildComposerLayers(
    context,
    pack: widget.controller.roomPack?.mascot,
    stageSize: stageSize,
    dockHeight: _dockHeight,
  );
}
