part of 'chat_screen.dart';

/// Bottom Solo Translucent Sky Island Composer wiring, branch/fan-out
/// strips, and collapsible [QuotedContextPill] pending-quote slot.
extension _ChatScreenComposer on _ChatScreenState {
  Widget _buildComposer(
    BuildContext context, {
    required String sessionTitle,
    required bool isRunning,
    required PdaResolvedRunStatus resolvedStatus,
    required bool isLocal,
    String? remoteNodeName,
    required String currentAgentId,
    required PdaSideBranch? replyBranch,
    required bool isRoomMode,
    required RoomStyle roomStyle,
    List<Widget> topAccessorySlots = const <Widget>[],
    Widget? singularitySlot,
  }) {
    final colors = context.colors;
    final inSideBranch = replyBranch != null;
    final shellMode = inSideBranch ? PdaComposerShellMode.none : _shellMode;
    final inShellMode = shellMode != PdaComposerShellMode.none;
    final steerSelected =
        !inSideBranch &&
        !inShellMode &&
        !isRoomMode &&
        isRunning &&
        isLocal &&
        _dispatchMode == 'steer';
    final armedFanout = inSideBranch ? null : _armedFanout;

    final surface = context.surfaceThemeFor(
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
    );
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final hintText = inShellMode
        ? (shellMode == PdaComposerShellMode.localOnly
              ? 'Run private shell command…'
              : 'Run shell command (shared with agent)…')
        : inSideBranch
        ? 'Follow up in ${replyBranch.displayLabel}…'
        : armedFanout != null
        ? 'Broadcast prompt to ${armedFanout.targets.length} branches…'
        : (_pendingAttachments.isNotEmpty || _stagedVoiceClip != null)
        ? 'Add a caption or swipe → to send…'
        : steerSelected
        ? 'Steer active turn immediately…'
        : isRoomMode
        ? roomStyle.text(
            'room.input_placeholder',
            fallback: 'Write a message…',
          )
        : isRunning
        ? 'Queue follow-up prompt or !cmd…'
        : 'Ask or type /cmd, @file, !cmd…';

    final hasStagedMedia =
        (!inSideBranch && _pendingAttachments.isNotEmpty) ||
        (!inSideBranch && _stagedVoiceClip != null);
    final liveStatusLabel =
        isRunning &&
            !inShellMode &&
            !hasStagedMedia &&
            armedFanout == null &&
            !steerSelected
        ? (inSideBranch ? 'Thinking…' : resolvedStatus.label)
        : null;
    final liveStatusColor = isRunning
        ? (isRoomMode
              ? roomStyle.accentWarm
              : _ChatScreenActions._statusColor(
                  colors,
                  inSideBranch ? PdaRunPhase.thinking : resolvedStatus.phase,
                ))
        : null;

    final pendingQuoteSegments = _quotedSnippet != null
        ? parseQuotedSnippetSegments(_quotedSnippet!)
        : const <QuotedPromptSegment>[];
    final hasQuotedContext = pendingQuoteSegments.isNotEmpty;

    Widget buildPendingQuotePill() => Padding(
      key: const ValueKey<String>('composer-quoted-context-pill'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: QuotedContextPill(
        segments: pendingQuoteSegments,
        isRoomMode: isRoomMode,
        roomStyle: roomStyle,
        onDismiss: () => _updateState(() {
          _quotedSnippet = null;
        }),
      ),
    );

    final accessories = <Widget>[
      ...topAccessorySlots,
      if (inSideBranch)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: _buildBranchReplyStrip(colors, replyBranch),
        ),
      if (inShellMode)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: PdaComposerShellPill(
            mode: shellMode,
            remoteNodeName: remoteNodeName,
            onToggleMode: _toggleShellMode,
            onExit: _exitShellMode,
          ),
        ),
      if (armedFanout != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: _buildArmedFanoutStrip(colors, armedFanout, currentAgentId),
        ),
      if (disableAnimations)
        if (hasQuotedContext) buildPendingQuotePill() else const SizedBox.shrink()
      else
        AnimatedSize(
          duration: const Duration(milliseconds: 240),
          curve: roomStyle.transitionCurve,
          alignment: Alignment.bottomCenter,
          clipBehavior: Clip.none,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            switchInCurve: roomStyle.transitionCurve,
            switchOutCurve: roomStyle.transitionCurve,
            child: hasQuotedContext
                ? buildPendingQuotePill()
                : const SizedBox.shrink(),
          ),
        ),
    ];

    final attachmentStripSlot = (!inSideBranch && _pendingAttachments.isNotEmpty)
        ? ComposerAttachmentStrip(
            attachments: _pendingAttachments,
            onRemove: _removePendingAttachment,
            onRetry: isLocal ? null : _retryPendingAttachment,
          )
        : null;

    final stage = _workspaceStage;
    final composerListenable = stage != null
        ? Listenable.merge(<Listenable>[
            stage.composerDropArmedListenable,
            _queueDropArmed,
            _voiceSnapshotNotifier,
          ])
        : Listenable.merge(<Listenable>[
            _queueDropArmed,
            _voiceSnapshotNotifier,
          ]);

    return ListenableBuilder(
      listenable: composerListenable,
      builder: (context, _) {
        final cardDropArmed = stage?.composerDropArmedListenable.value ?? false;
        final queueDropArmed = _queueDropArmed.value;
        final isDropArmed = cardDropArmed || queueDropArmed;
        final dropHint = queueDropArmed
            ? 'RELEASE TO EDIT · DRAFT → QUEUE'
            : 'DROP TO ATTACH CONTEXT';

        return SkyIslandSoloComposer(
          key: _composerKey,
          surface: surface,
          roomStyle: roomStyle,
          isRoomMode: isRoomMode,
          textController: _composerController,
          focusNode: _composerFocusNode,
          isFocused: _composerFocused,
          isRunning: isRunning,
          isSending: _sending,
          isPickingAttachment: _pickingAttachment,
          hasPendingAttachments: !inSideBranch && _pendingAttachments.isNotEmpty,
          inSideBranch: inSideBranch,
          inShellMode: inShellMode,
          shellMode: shellMode,
          hintText: hintText,
          liveStatusLabel: liveStatusLabel,
          liveStatusColor: liveStatusColor,
          voiceSnapshot: _voiceSnapshot,
          isVoiceStarting: _voiceStarting,
          voicePlaybackListenable: widget.controller.voicePlaybackListenable,
          stagedVoiceClip: inSideBranch ? null : _stagedVoiceClip,
          onToggleStagedVoicePlay: () =>
              unawaited(_toggleStagedVoicePlayback()),
          onRemoveStagedVoiceClip: _removeStagedVoiceClip,
          hasContextStrips: hasQuotedContext || armedFanout != null,
          isDropTargetArmed: isDropArmed,
          dropTargetHint: dropHint,
          swallowPulseEpoch: _composerSwallowEpoch,
          attachmentStripSlot: attachmentStripSlot,
          topAccessorySlots: accessories,
          singularitySlot: singularitySlot,
          onHeightChanged: (height) {
            if (!mounted || (height - _dockHeight).abs() <= 1.0) return;
            _updateState(() => _dockHeight = height);
          },
          onPickAttachmentSource: (source) => unawaited(
            _handlePickAttachmentFromSource(source, isLocal: isLocal),
          ),
          onSend: ({dispatchModeOverride}) => unawaited(
            _handleSend(dispatchModeOverride: dispatchModeOverride),
          ),
          onStop: () {
            if (inSideBranch) {
              unawaited(_handleCancelBranch(replyBranch));
            } else {
              widget.controller.cancelTurn(widget.nodeId, widget.sessionId);
            }
          },
          onLiftDraftToStage: stage == null
              ? null
              : (globalPos, pointerId) => _handleLiftComposerDraftToStage(
                    globalPos: globalPos,
                    pointerId: pointerId,
                    sessionTitle: sessionTitle,
                  ),
          onVoiceCancel: () => unawaited(_cancelVoiceRecording()),
          onVoiceSend: () => unawaited(_finishAndSendVoiceRecording()),
          onVoiceStageClip: () => unawaited(_finishAndStageVoiceRecording()),
          onVoiceLockHandsFree: _lockVoiceHandsFree,
          onVoiceHoldStart: (origin) {
            if (_sending ||
                _voiceSnapshot.isLocked ||
                _voiceSnapshot.isRecording ||
                _voiceSnapshot.isFinalizing ||
                _voiceStarting) {
              return;
            }
            _voicePointerDown = true;
            _voiceHoldOrigin = origin;
            final gestureSeq = ++_voiceGestureSeq;
            unawaited(_startVoiceHoldRecording(gestureSeq));
          },
          onVoicePointerMove: (event) {
            if (!_voicePointerDown) return;
            final origin = _voiceHoldOrigin;
            if (origin == null) return;
            _updateVoiceHoldGesture(event.position - origin);
          },
          onVoicePointerUp: (_) {
            _voicePointerDown = false;
            _voiceHoldOrigin = null;
            unawaited(_endVoiceHoldGesture());
          },
          onVoicePointerCancel: (_) {
            _voicePointerDown = false;
            _voiceHoldOrigin = null;
            unawaited(_abortVoiceHoldGesture());
          },
        );
      },
    );
  }

  Widget _buildBranchReplyStrip(
    PolyglotColors colors,
    PdaSideBranch branch,
  ) {
    return Container(
      key: const ValueKey<String>('chat-branch-reply-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.reply_rounded,
            size: 14,
            color: colors.accentPrimary,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Following up in ${branch.displayLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          InkWell(
            key: const ValueKey<String>('chat-branch-reply-clear'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => _updateState(() => _replyBranchId = null),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 15,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArmedFanoutStrip(
    PolyglotColors colors,
    PdaFanoutConfig config,
    String currentAgentId,
  ) {
    final labels = config.targets.map((t) => t.displayLabel).join(' · ');
    return Container(
      key: const ValueKey<String>('chat-armed-fanout-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.call_split_rounded,
            size: 14,
            color: colors.accentPrimary,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Fanout (${config.targets.length}): $labels',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => unawaited(_handleConfigureFanout(currentAgentId)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                'Edit',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 10.5,
                ),
              ),
            ),
          ),
          InkWell(
            key: const ValueKey<String>('armed-fanout-dismiss'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => _updateState(() => _armedFanout = null),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 15,
                color: colors.accentPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsOverlay(
    BuildContext context, {
    required bool isRoomMode,
    required bool isBypassPermissions,
    required bool isRunning,
    required bool isLocal,
    required HubRemoteConfigOption? modelOption,
    required HubRemoteConfigOption? effortOption,
    required HubRemoteConfigOption? modeOption,
    required List<HubRemoteConfigOption> extraConfigOptions,
    required bool hasNodeAgents,
    required String currentAgentId,
    required String currentAgentLabel,
    required String title,
    required String nodeName,
    required String workspacePath,
    required int entryCount,
    required String? fallbackSpeakerLabel,
    required List<HubRemoteTranscriptEntry> mainlineEntries,
    required String statusLabel,
  }) {
    return ChatSettingsConstellationOverlay(
      isRoomMode: isRoomMode,
      isBypassPermissions: isBypassPermissions,
      canToggleBypassPermissions: modeOption != null,
      modelOption: modelOption,
      effortOption: effortOption,
      onApplyConfigOption: _applyConfigOption,
      onSelectUiMode: (studio) =>
          unawaited(widget.controller.setUiMode(studio ? 'studio' : 'room')),
      onToggleBypassPermissions: (bypass) {
        if (modeOption == null) return;
        final fallbackNonBypass = modeOption.options
            .where((c) => c.value != _ChatScreenState._kBypassPermissionsValue)
            .firstOrNull;
        final targetValue = bypass
            ? _ChatScreenState._kBypassPermissionsValue
            : (fallbackNonBypass?.value ?? 'default');
        unawaited(_applyConfigOption(modeOption, targetValue));
      },
      onCompact: () {
        _settingsOpenNotifier.value = false;
        unawaited(_handleCompact());
      },
      onDeleteSession: () => unawaited(_handleDeleteCurrentSession()),
      canDeleteSession: widget.controller.canManageSession(widget.nodeId),
      hasNodeAgents: hasNodeAgents,
      currentAgentLabel: currentAgentLabel,
      onSwitchProvider: () => unawaited(_handleSwitchProvider(currentAgentId)),
      onConfigureFanout: () =>
          unawaited(_handleConfigureFanout(currentAgentId)),
      armedFanoutCount: _armedFanout?.targets.length ?? 0,
      showDispatchToggle: isRunning && isLocal && !isRoomMode,
      isSteerMode: _dispatchMode == 'steer',
      onToggleDispatchMode: () => _updateState(
        () => _dispatchMode = _dispatchMode == 'steer' ? 'normal' : 'steer',
      ),
      onResync: () => unawaited(
        widget.controller.forceResyncSession(widget.nodeId, widget.sessionId),
      ),
      onOpenMoreActions: () => unawaited(
        showChatSessionActionsSheet(
          context,
          controller: widget.controller,
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          title: title,
          nodeName: nodeName,
          workspacePath: workspacePath,
          modelLabel: fallbackSpeakerLabel,
          entryCount: entryCount,
          statusLabel: statusLabel,
          entries: mainlineEntries,
          onCompact: _handleCompact,
          onDeleted: () {
            if (mounted) Navigator.of(context).pop();
          },
          advancedOptions: extraConfigOptions,
          onApplyConfigOption: _applyConfigOption,
        ),
      ),
      originOffset: _settingsOriginOffset,
      onClose: () => _settingsOpenNotifier.value = false,
    );
  }

  List<Widget> _buildHeaderAndCurationLayers(
    BuildContext context, {
    required RemoteSessionMirror? mirror,
    required PolyglotSurfaceTheme surface,
    required bool isRoomMode,
    required bool overlaysAllowed,
    required double topClearance,
    required String title,
    required PdaResolvedRunStatus resolvedStatus,
    required Color roomDotColor,
    required Color statusColor,
    required String? fallbackSpeakerLabel,
    required List<HubRemoteApprovalRequest> pendingApprovals,
    required SkyIslandsStageController? workspaceStage,
  }) => <Widget>[
    Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: ListenableBuilder(
        listenable: _headerCrownListenable,
        builder: (context, _) {
          final settingsPreviewSummary = _buildSettingsPreviewSummary(
            mirror,
            fallbackSpeakerLabel: fallbackSpeakerLabel,
          );
          return ChatFloatingHeader(
            surface: surface,
            isRoomMode: isRoomMode,
            isSettingsOpen: overlaysAllowed && _settingsOpenNotifier.value,
            title: title,
            badgeText: _crownAlertBadgeText(resolvedStatus),
            settingsPreviewSummary: settingsPreviewSummary,
            statusDotColor: isRoomMode ? roomDotColor : statusColor,
            statusPulsing:
                resolvedStatus.isActive ||
                resolvedStatus.isSyncing ||
                resolvedStatus.phase == PdaRunPhase.needsApproval,
            statusAttention: resolvedStatus.isAttention,
            onModeChanged: (mode) => unawaited(
              widget.controller.setUiMode(
                mode == SkyIslandMode.room ? 'room' : 'studio',
              ),
            ),
            onOpenSettings: (originOffset) {
              FocusScope.of(context).unfocus();
              workspaceStage?.collapseOverlays();
              if (pendingApprovals.isNotEmpty) {
                _settingsOpenNotifier.value = false;
                _fleetDrawerOpenNotifier.value = false;
                return;
              }
              _settingsOriginOffset = originOffset;
              _fleetDrawerOpenNotifier.value = false;
              _settingsOpenNotifier.value = !_settingsOpenNotifier.value;
            },
            onPreviewChanged: (preview) {
              if (!mounted) return;
              final shouldRecede = preview.canvasDepthT > 0.15;
              if (_arcRecedeCanvas.value != shouldRecede) {
                _arcRecedeCanvas.value = shouldRecede;
              }
            },
          );
        },
      ),
    ),
    if (overlaysAllowed)
      Positioned(
        left: 14,
        right: 14,
        top: topClearance - 4.0,
        child: Center(
          child: SessionCurationPill(
            knowledgeService: widget.controller.knowledgeService,
            nodeId: widget.nodeId,
            sessionId: widget.sessionId,
            sessionTitle: title,
            surface: surface,
            isRoomMode: isRoomMode,
          ),
        ),
      ),
  ];

  Widget _buildFleetDrawerOverlay({
    required List<PdaBackgroundTask> runningTasks,
    required List<HubRemoteTranscriptEntry> parentEntries,
    required double bottomClearance,
  }) => SkyFleetDrawerOverlay(
    controller: widget.controller,
    nodeId: widget.nodeId,
    sessionId: widget.sessionId,
    tasks: runningTasks,
    parentEntries: parentEntries,
    bottomClearance: bottomClearance,
    onCancelTask: (task) => widget.controller.cancelBackgroundTask(
      nodeId: widget.nodeId,
      sessionId: widget.sessionId,
      taskId: task.id,
    ),
    onClose: () => _fleetDrawerOpenNotifier.value = false,
  );

  List<Widget> _buildTopAccessorySlots(
    BuildContext context, {
    required RemoteSessionMirror? mirror,
    required List<HubRemoteApprovalRequest> pendingApprovals,
    required double approvalMaxHeight,
    required bool Function(HubApprovalOutcome outcome) submitApproval,
    required PdaResolvedRunStatus resolvedStatus,
    required PdaSessionRuntimeState runtimeState,
    required bool overlaysAllowed,
    required bool showCompletionPopover,
    required List<PdaSlashSuggestion> slashSuggestions,
    required List<PdaAtSuggestion> atSuggestions,
    required SkyIslandsStageController? workspaceStage,
  }) => <Widget>[
    if (pendingApprovals.isNotEmpty)
      Padding(
        key: const ValueKey<String>('chat-approval-sheet-slot'),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: ValueListenableBuilder<Map<String, String>>(
          valueListenable: _optimisticConfigNotifier,
          builder: (context, _, _) {
            final config = _resolveSettingsConfig(mirror);
            final modeOption = config.modeOption;
            return ApprovalSheetCard(
              request: pendingApprovals.first,
              pendingCount: pendingApprovals.length,
              maxHeight: approvalMaxHeight,
              onDecide: submitApproval,
              onEnableBypassAndDecide: config.isBypassPermissions
                  ? null
                  : (outcome) {
                      if (!submitApproval(outcome)) return;
                      if (modeOption != null) {
                        unawaited(
                          _applyConfigOption(
                            modeOption,
                            _ChatScreenState._kBypassPermissionsValue,
                          ),
                        );
                      }
                    },
            );
          },
        ),
      ),
    if (pendingApprovals.isEmpty &&
        _shouldShowAttentionBanner(
          resolvedStatus,
          hasQueuedWork: runtimeState.hasQueuedWork,
        ))
      Padding(
        key: const ValueKey<String>('chat-attention-status-slot'),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: _buildAttentionStatusCard(
          context,
          resolvedStatus: resolvedStatus,
        ),
      ),
    if (pendingApprovals.isEmpty)
      ValueListenableBuilder<bool>(
        valueListenable: _fleetDrawerOpenNotifier,
        builder: (context, fleetOpen, _) => SkyFleetBuoy(
          key: const ValueKey<String>('chat-sky-fleet-buoy-slot'),
          runningCount: runtimeState.runningBackgroundTaskCount,
          pulseEpoch: runtimeState.childCompletionPulseEpoch,
          isDrawerOpen: overlaysAllowed && fleetOpen,
          onTap: () {
            FocusScope.of(context).unfocus();
            workspaceStage?.collapseOverlays();
            _settingsOpenNotifier.value = false;
            _fleetDrawerOpenNotifier.value = !_fleetDrawerOpenNotifier.value;
          },
        ),
      ),
    if (pendingApprovals.isEmpty && runtimeState.hasQueuedWork)
      Padding(
        key: const ValueKey<String>('chat-sky-queue-rail-slot'),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: SkyQueueRailIsland(
          runtimeState: runtimeState,
          swapInFlight: _queueSwapInFlight,
          onQueueAction: _handleQueueAction,
          onAtomicSwap: _handleQueueAtomicSwap,
          onDropArmedChanged: _setQueueDropArmed,
        ),
      ),
    if (showCompletionPopover)
      Padding(
        key: const ValueKey<String>('chat-completion-popover-slot'),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: PdaComposerCompletionPopover(
          kind: _activeTrigger!.kind,
          query: _activeTrigger!.query,
          slashItems: slashSuggestions,
          atItems: atSuggestions,
          loading: _loadingSuggestions,
          onSelectSlash: (item) => _applyTriggerReplacement(item.insertText),
          onSelectAt: (item) => _applyTriggerReplacement(item.insertText),
          onDismiss: _dismissPopover,
        ),
      ),
  ];
}
