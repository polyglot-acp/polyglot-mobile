part of 'chat_screen.dart';

/// Reactive mascot stage bridge owned by [_ChatScreenState].
///
/// Isolates all mascot state synchronization, high-frequency gesture/scroll
/// listeners, and `uiModeTransitionCue` observation away from `chat_screen.dart`
/// so toggling mascot poses or dragging the composer never triggers full
/// timeline rebuilds.
final class _ChatScreenMascotHost {
  final PdaMascotController controller = PdaMascotController();
  final ValueNotifier<Offset> composerIslandOffset = ValueNotifier<Offset>(
    Offset.zero,
  );
  final ValueNotifier<int> crownTugPulseEpoch = ValueNotifier<int>(0);

  PdaMascotPackConfig? _pack;
  bool _isRoomMode = true;
  bool _isThinking = false;
  bool _isRateLimited429 = false;
  bool _hasPendingApprovals = false;
  bool _showCompletionPopover = false;
  bool _overlaysAllowed = true;
  bool _animationsDisabled = false;
  ValueListenable<bool>? _deckOpenListenable;

  void attachDeckListenable(
    ValueListenable<bool>? next,
    VoidCallback onChanged,
  ) {
    if (identical(_deckOpenListenable, next)) return;
    _deckOpenListenable?.removeListener(onChanged);
    _deckOpenListenable = next;
    _deckOpenListenable?.addListener(onChanged);
  }

  void dispose(VoidCallback onDeckChanged) {
    _deckOpenListenable?.removeListener(onDeckChanged);
    _deckOpenListenable = null;
    controller.dispose();
    composerIslandOffset.dispose();
    crownTugPulseEpoch.dispose();
  }
}

extension _ChatScreenMascot on _ChatScreenState {
  void _initMascotHost() {
    _roomWhisperPeekNotifier.addListener(_onMascotReactiveSignalChanged);
    _settingsOpenNotifier.addListener(_onMascotReactiveSignalChanged);
    _fleetDrawerOpenNotifier.addListener(_onMascotReactiveSignalChanged);
    _arcRecedeCanvas.addListener(_onMascotReactiveSignalChanged);
    _voiceSnapshotNotifier.addListener(_onMascotReactiveSignalChanged);
    _composerFocusNode.addListener(_onMascotReactiveSignalChanged);
    _composerController.addListener(_onMascotReactiveSignalChanged);
    widget.controller.uiModeTransitionCue.addListener(
      _onMascotUiModeCueChanged,
    );
    _mascotHost.attachDeckListenable(
      _workspaceStage?.deckOpenListenable,
      _onMascotReactiveSignalChanged,
    );
  }

  void _onMascotWidgetUpdated(ChatScreen oldWidget) {
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.uiModeTransitionCue.removeListener(
        _onMascotUiModeCueChanged,
      );
      widget.controller.uiModeTransitionCue.addListener(
        _onMascotUiModeCueChanged,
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
    widget.controller.uiModeTransitionCue.removeListener(
      _onMascotUiModeCueChanged,
    );
    _roomWhisperPeekNotifier.removeListener(_onMascotReactiveSignalChanged);
    _settingsOpenNotifier.removeListener(_onMascotReactiveSignalChanged);
    _fleetDrawerOpenNotifier.removeListener(_onMascotReactiveSignalChanged);
    _arcRecedeCanvas.removeListener(_onMascotReactiveSignalChanged);
    _voiceSnapshotNotifier.removeListener(_onMascotReactiveSignalChanged);
    _composerFocusNode.removeListener(_onMascotReactiveSignalChanged);
    _composerController.removeListener(_onMascotReactiveSignalChanged);
    _mascotHost.dispose(_onMascotReactiveSignalChanged);
  }

  PdaMascotStageInput _composeMascotInput() {
    final deckOpen = _mascotHost._deckOpenListenable?.value ?? false;
    final settingsOpen =
        _mascotHost._overlaysAllowed && _settingsOpenNotifier.value;
    final fleetOpen =
        _mascotHost._overlaysAllowed && _fleetDrawerOpenNotifier.value;
    final voiceActive =
        _voiceSnapshot.isRecording ||
        _voiceSnapshot.isFinalizing ||
        _voiceStarting;
    final overlaysBlocking =
        _mascotHost._hasPendingApprovals ||
        _mascotHost._showCompletionPopover ||
        settingsOpen ||
        fleetOpen ||
        voiceActive ||
        _arcRecedeCanvas.value ||
        deckOpen;
    return PdaMascotStageInput(
      pack: _mascotHost._pack,
      isRoomMode: _mascotHost._isRoomMode,
      isThinking: _mascotHost._isThinking,
      isRateLimited429: _mascotHost._isRateLimited429,
      isComposerFocused: _composerFocusNode.hasFocus,
      hasDraftText: _composerController.text.trim().isNotEmpty,
      whisperPeekProgress: _roomWhisperPeekNotifier.value,
      overlaysBlocking: overlaysBlocking,
      animationsDisabled: _mascotHost._animationsDisabled,
    );
  }

  void _onMascotReactiveSignalChanged() {
    if (!mounted) return;
    _mascotHost.controller.syncInput(_composeMascotInput(), notify: true);
  }

  void _onMascotUiModeCueChanged() {
    if (!mounted) return;
    _mascotHost.controller.observeUiModeCue(
      widget.controller.uiModeTransitionCue.value,
    );
  }

  void _syncMascotHostFromBuild(
    BuildContext context, {
    required bool isRoomMode,
    required PdaResolvedRunStatus resolvedStatus,
    required bool overlaysAllowed,
    required List<HubRemoteApprovalRequest> pendingApprovals,
    required bool showCompletionPopover,
    required SkyIslandsStageController? workspaceStage,
  }) {
    _mascotHost.attachDeckListenable(
      workspaceStage?.deckOpenListenable,
      _onMascotReactiveSignalChanged,
    );
    _mascotHost._pack = widget.controller.roomPack?.mascot;
    _mascotHost._isRoomMode = isRoomMode;
    _mascotHost._isThinking = resolvedStatus.isActive;
    _mascotHost._isRateLimited429 =
        resolvedStatus.phase == PdaRunPhase.error &&
        (PdaMascotController.isRateLimitSummary(resolvedStatus.detail) ||
            PdaMascotController.isRateLimitSummary(resolvedStatus.label));
    _mascotHost._hasPendingApprovals = pendingApprovals.isNotEmpty;
    _mascotHost._showCompletionPopover = showCompletionPopover;
    _mascotHost._overlaysAllowed = overlaysAllowed;
    _mascotHost._animationsDisabled = MediaQuery.disableAnimationsOf(context);
    _mascotHost.controller.syncInput(_composeMascotInput(), notify: false);
  }

  List<Widget> _buildMascotTopCurtainLayers(BuildContext context) {
    final pack = _mascotHost._pack;
    if (pack == null || !pack.isActive) {
      return const <Widget>[];
    }
    final topAnchorPx =
        MediaQuery.paddingOf(context).top +
        SkyIslandTokens.spaceXs +
        SkyIslandTokens.crownSideSlotExtent -
        6.0;
    return <Widget>[
      Positioned(
        left: 0,
        right: 0,
        top: topAnchorPx,
        child: ListenableBuilder(
          listenable: _mascotHost.controller,
          builder: (context, _) => MascotTopCurtainActor(
            state: _mascotHost.controller.state,
            onCrownTugImpulse: () {
              if (!mounted) return;
              _mascotHost.crownTugPulseEpoch.value++;
            },
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildMascotComposerLayers(
    BuildContext context, {
    required Size stageSize,
  }) {
    final pack = _mascotHost._pack;
    if (pack == null || !pack.isActive) {
      return const <Widget>[];
    }
    const maxRimOverlap = 24.0;
    var maxSpriteSize = pack.baseSizeDp;
    for (final clip in pack.clips.values) {
      final candidate = (pack.baseSizeDp * clip.scale).clamp(52.0, 140.0);
      if (candidate > maxSpriteSize) maxSpriteSize = candidate;
    }
    final margin = SkyIslandTokens.composerHorizontalMargin;
    final usableWidth = stageSize.width - margin * 2.0;
    final effectiveWidth = usableWidth > maxSpriteSize
        ? usableWidth
        : maxSpriteSize;
    final maxLeft = margin + effectiveWidth - maxSpriteSize;
    final rawLeft =
        margin + effectiveWidth * pack.composerAlignX - maxSpriteSize * 0.5;
    final spriteLeft = rawLeft.clamp(margin, maxLeft > margin ? maxLeft : margin);
    final bottomAnchorPx = (_dockHeight - SkyIslandTokens.spaceMd).clamp(
      0.0,
      stageSize.height,
    );
    final positionedBottom = (bottomAnchorPx - maxRimOverlap).clamp(
      0.0,
      stageSize.height,
    );
    final effectiveMaxRim = bottomAnchorPx - positionedBottom;

    return <Widget>[
      Positioned(
        left: spriteLeft,
        bottom: positionedBottom,
        width: maxSpriteSize,
        height: maxSpriteSize + 18.0 + effectiveMaxRim,
        child: ListenableBuilder(
          listenable: _mascotHost.controller,
          builder: (context, _) => MascotComposerAnchor(
            state: _mascotHost.controller.state,
            maxRimOverlapDp: effectiveMaxRim,
            islandOffsetListenable: _mascotHost.composerIslandOffset,
            onTap: _mascotHost.controller.registerTap,
          ),
        ),
      ),
    ];
  }
}
