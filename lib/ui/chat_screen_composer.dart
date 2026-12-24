part of 'chat_screen.dart';

/// Bottom composer input card, branch/fan-out strips, and configuration
/// pills for [_ChatScreenState].
extension _ChatScreenComposer on _ChatScreenState {
  Widget _buildComposer(
    BuildContext context, {
    required bool isRunning,
    required bool isLocal,
    String? remoteNodeName,
    required List<HubRemoteConfigOption> configOptions,
    required String currentAgentId,
    required String currentAgentLabel,
    required bool hasNodeAgents,
    required PdaSideBranch? replyBranch,
    required bool isRoomMode,
    required RoomStyle roomStyle,
  }) {
    final colors = context.colors;
    final inSideBranch = replyBranch != null;
    final shellMode = inSideBranch ? PdaComposerShellMode.none : _shellMode;
    final inShellMode = shellMode != PdaComposerShellMode.none;
    final shellAccent = shellMode == PdaComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final steerSelected =
        !inSideBranch &&
        !inShellMode &&
        !isRoomMode &&
        isRunning &&
        isLocal &&
        _dispatchMode == 'steer';
    final armedFanout = inSideBranch ? null : _armedFanout;
    final showConfigBar =
        !isRoomMode &&
        !inSideBranch &&
        (configOptions.isNotEmpty ||
            hasNodeAgents ||
            (isRunning && isLocal));

    final surface = context.surfaceThemeFor(
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
    );
    final composerSurface = surface.paperBackground;
    final composerTopBorder = surface.hairlineBorder;
    final inputFill = surface.slipSurface;
    final inputBorder = inShellMode
        ? shellAccent.withValues(alpha: 0.85)
        : steerSelected
        ? colors.accentPrimary
        : _composerFocused
        ? surface.accent.withValues(alpha: isRoomMode ? 0.65 : 0.75)
        : surface.hairlineBorder;
    final inputTextColor = surface.inkPrimary;
    final inputHintColor = surface.inkMuted;
    final sendBg = inShellMode ? shellAccent : surface.accent;
    final sendFg = inShellMode ? colors.accentOnPrimary : surface.onAccent;

    final voiceIdle =
        !_voiceSnapshot.isRecording &&
        !_voiceSnapshot.isFinalizing &&
        !_voiceStarting &&
        !_voicePointerDown;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final geometryDuration = disableAnimations
        ? Duration.zero
        : roomStyle.transitionDuration;

    return LiquidBubbleTugWrapper(
      key: const ValueKey<String>('chat-composer-tug-wrapper'),
      enabled: voiceIdle,
      canStartDrag: () =>
          !_voiceSnapshot.isRecording &&
          !_voiceSnapshot.isFinalizing &&
          !_voiceStarting &&
          !_voicePointerDown,
      onToggleMode: () => unawaited(widget.controller.toggleUiMode()),
      child: Container(
        padding: EdgeInsets.fromLTRB(12, isRoomMode ? 6 : 2, 12, 8),
        decoration: BoxDecoration(
          color: composerSurface,
          border: Border(top: BorderSide(color: composerTopBorder)),
        ),
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (inSideBranch) ...[
            _buildBranchReplyStrip(colors, replyBranch),
            const SizedBox(height: 6),
          ],
          if (inShellMode) ...[
            PdaComposerShellPill(
              mode: shellMode,
              remoteNodeName: remoteNodeName,
              onToggleMode: _toggleShellMode,
              onExit: _exitShellMode,
            ),
            const SizedBox(height: 6),
          ],
          if (armedFanout != null) ...[
            _buildArmedFanoutStrip(colors, armedFanout, currentAgentId),
            const SizedBox(height: 6),
          ],
          AnimatedSize(
            duration: geometryDuration,
            curve: roomStyle.transitionCurve,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              switchInCurve: roomStyle.transitionCurve,
              switchOutCurve: roomStyle.transitionCurve,
              child: showConfigBar
                  ? Padding(
                      key: const ValueKey<String>('composer-config-bar-wrap'),
                      padding: const EdgeInsets.only(bottom: 2),
                      child: _buildComposerConfigBar(
                        context,
                        configOptions,
                        showDispatchToggle: isRunning && isLocal,
                        currentAgentId: currentAgentId,
                        currentAgentLabel: currentAgentLabel,
                        hasNodeAgents: hasNodeAgents,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          AnimatedSize(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 260),
            curve: roomStyle.transitionCurve,
            alignment: Alignment.bottomCenter,
            child: AnimatedSwitcher(
              duration: disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              switchInCurve: roomStyle.transitionCurve,
              switchOutCurve: roomStyle.transitionCurve,
              child: _quotedSnippet != null
                  ? Padding(
                      key: const ValueKey<String>('room-quote-strip-wrap'),
                      padding: const EdgeInsets.only(bottom: 6),
                      child: RoomQuoteStrip(
                        snippet: _quotedSnippet!,
                        roomStyle: roomStyle,
                        isRoomMode: isRoomMode,
                        onDismiss: () => _updateState(() {
                          _quotedSnippet = null;
                        }),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          if (_voiceSnapshot.isRecording)
            VoiceRecorderOverlay(
              snapshot: _voiceSnapshot,
              isRoomMode: isRoomMode,
              roomStyle: roomStyle,
              onCancel: () => unawaited(_cancelVoiceRecording()),
              onSend: () => unawaited(_finishAndSendVoiceRecording()),
            ),
          if (_pendingAttachments.isNotEmpty) ...[
            ComposerAttachmentStrip(
              attachments: _pendingAttachments,
              onRemove: _removePendingAttachment,
              onRetry: isLocal ? null : _retryPendingAttachment,
            ),
            const SizedBox(height: 6),
          ],
          Container(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            decoration: BoxDecoration(
              color: inShellMode
                  ? Color.alphaBlend(
                      shellAccent.withValues(alpha: context.isDark ? 0.08 : 0.05),
                      inputFill,
                    )
                  : inputFill,
              borderRadius: BorderRadius.circular(
                isRoomMode ? roomStyle.bubbleRadius + 4 : 20,
              ),
              border: Border.all(color: inputBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (inShellMode)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 9),
                    child: Text(
                      shellMode == PdaComposerShellMode.localOnly
                          ? '!! \$'
                          : '! \$',
                      key: const ValueKey<String>('composer-shell-prefix-badge'),
                      style: PolyglotTypography.mono(
                        shellAccent,
                        size: 13,
                        weight: FontWeight.w700,
                      ),
                    ),
                  )
                else if (!inSideBranch)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Semantics(
                      button: true,
                      label: 'Attach photos or files',
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: IconButton(
                          key: const ValueKey<String>('chat-attach-button'),
                          tooltip: 'Attach photos or files',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          style: IconButton.styleFrom(
                            backgroundColor: _pendingAttachments.isNotEmpty
                                ? (isRoomMode
                                      ? roomStyle.accentWarm.withValues(
                                          alpha: 0.14,
                                        )
                                      : colors.bgAccentSubtle)
                                : Colors.transparent,
                            foregroundColor: _pendingAttachments.isNotEmpty
                                ? (isRoomMode
                                      ? roomStyle.accentWarm
                                      : colors.accentPrimary)
                                : (isRoomMode
                                      ? roomStyle.inkSecondary
                                      : colors.textSecondary),
                          ),
                          onPressed: (_pickingAttachment || _sending)
                              ? null
                              : () => _handlePickAttachment(isLocal: isLocal),
                          icon: _pickingAttachment
                              ? SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: isRoomMode
                                        ? roomStyle.accentWarm
                                        : colors.accentPrimary,
                                  ),
                                )
                              : const Icon(Icons.add_rounded, size: 20),
                        ),
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    textField: true,
                    label: 'Message input',
                    child: TextField(
                      controller: _composerController,
                      focusNode: _composerFocusNode,
                      cursorColor: isRoomMode ? roomStyle.accentWarm : null,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.newline,
                      style:
                          (inShellMode
                                  ? PolyglotTypography.mono(
                                      inputTextColor,
                                      size: 13.5,
                                    )
                                  : PolyglotTypography.body(
                                      inputTextColor,
                                      size: 14,
                                    ))
                              .copyWith(height: 1.45),
                      decoration: InputDecoration(
                        hintText: inShellMode
                            ? (shellMode == PdaComposerShellMode.localOnly
                                  ? 'Run private shell command…'
                                  : 'Run shell command (shared with agent)…')
                            : inSideBranch
                            ? 'Follow up in ${replyBranch.displayLabel}…'
                            : armedFanout != null
                            ? 'Broadcast prompt to ${armedFanout.targets.length} branches…'
                            : _pendingAttachments.isNotEmpty
                            ? 'Add a caption or tap Send…'
                            : steerSelected
                            ? 'Steer active turn immediately…'
                            : isRoomMode
                            ? roomStyle.text(
                                'room.input_placeholder',
                                fallback: 'Write a message…',
                              )
                            : isRunning
                            ? 'Queue follow-up prompt or !cmd…'
                            : 'Ask or type /cmd, @file, !cmd…',
                        hintStyle: PolyglotTypography.body(
                          inputHintColor,
                          size: 13.5,
                        ).copyWith(height: 1.45),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 11,
                        ),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                    ),
                  ),
                ),
                if (isRunning) ...[
                  const SizedBox(width: 2),
                  Semantics(
                    button: true,
                    label: 'Stop turn',
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: IconButton(
                        tooltip: 'Stop turn',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        style: IconButton.styleFrom(
                          backgroundColor: colors.statusDanger.withValues(
                            alpha: 0.16,
                          ),
                          foregroundColor: colors.statusDanger,
                        ),
                        onPressed: () {
                          if (inSideBranch) {
                            unawaited(_handleCancelBranch(replyBranch));
                          } else {
                            widget.controller.cancelTurn(
                              widget.nodeId,
                              widget.sessionId,
                            );
                          }
                        },
                        icon: const Icon(Icons.stop_rounded, size: 18),
                      ),
                    ),
                  ),
                ],
                if (!inShellMode && !inSideBranch) ...[
                  const SizedBox(width: 2),
                  _buildVoiceMicButton(
                    colors,
                    isRoomMode: isRoomMode,
                    roomStyle: roomStyle,
                  ),
                ],
                const SizedBox(width: 2),
                Semantics(
                  button: true,
                  label: inShellMode
                      ? 'Run shell command'
                      : steerSelected
                      ? 'Steer turn'
                      : isRunning
                      ? 'Queue prompt'
                      : 'Send message',
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: IconButton(
                      tooltip: inShellMode
                          ? 'Run shell command'
                          : steerSelected
                          ? 'Steer turn'
                          : isRunning
                          ? 'Queue prompt'
                          : 'Send',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      style: IconButton.styleFrom(
                        backgroundColor: sendBg,
                        foregroundColor: sendFg,
                      ),
                      onPressed: _sending ? null : _handleSend,
                      icon: _sending
                          ? SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: sendFg,
                              ),
                            )
                          : Icon(
                              inShellMode
                                  ? Icons.play_arrow_rounded
                                  : steerSelected
                                  ? Icons.bolt_rounded
                                  : isRunning
                                  ? Icons.playlist_add_rounded
                                  : Icons.arrow_upward_rounded,
                              size: 18,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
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

  Widget _buildComposerConfigBar(
    BuildContext context,
    List<HubRemoteConfigOption> options, {
    required bool showDispatchToggle,
    required String currentAgentId,
    required String currentAgentLabel,
    required bool hasNodeAgents,
  }) {
    final colors = context.colors;
    return HorizontalFadeStrip(
      child: Row(
        children: [
          if (showDispatchToggle) ...[
            _buildDispatchModePill(colors),
            const SizedBox(width: 6),
          ],
          if (hasNodeAgents) ...[
            _buildProviderPill(
              colors,
              currentAgentId: currentAgentId,
              label: currentAgentLabel.isNotEmpty
                  ? currentAgentLabel
                  : 'Provider',
            ),
            const SizedBox(width: 6),
          ],
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            _buildConfigPill(context, colors, options[i]),
          ],
          if (hasNodeAgents || currentAgentId.isNotEmpty) ...[
            if (options.isNotEmpty) const SizedBox(width: 6),
            _buildFanoutPill(colors, currentAgentId: currentAgentId),
          ],
          const SizedBox(width: 10),
        ],
      ),
    );
  }

  Widget _buildPillTouchTarget({
    required Key key,
    required String semanticsLabel,
    required Color backgroundColor,
    required Color borderColor,
    required VoidCallback? onTap,
    required Widget child,
  }) {
    return Semantics(
      button: true,
      label: semanticsLabel,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: backgroundColor,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: borderColor),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProviderPill(
    PolyglotColors colors, {
    required String currentAgentId,
    required String label,
  }) {
    return _buildPillTouchTarget(
      key: const ValueKey<String>('composer-provider-pill'),
      semanticsLabel: 'Switch provider, current $label',
      backgroundColor: colors.bgSubtle,
      borderColor: colors.borderSubtle,
      onTap: _switchingProvider
          ? null
          : () => unawaited(_handleSwitchProvider(currentAgentId)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_switchingProvider)
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: colors.accentPrimary,
              ),
            )
          else
            Icon(
              Icons.swap_horiz_rounded,
              size: 13,
              color: colors.textSecondary,
            ),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11.5,
                weight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 2),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 14,
            color: colors.textSecondary.withValues(alpha: 0.78),
          ),
        ],
      ),
    );
  }

  Widget _buildFanoutPill(
    PolyglotColors colors, {
    required String currentAgentId,
  }) {
    final armed = _armedFanout;
    final isArmed = armed != null && armed.targets.isNotEmpty;
    final fg = isArmed ? colors.accentPrimary : colors.textSecondary;
    final bg = isArmed ? colors.bgAccentSubtle : colors.bgSubtle;
    final border = isArmed
        ? colors.accentPrimary.withValues(alpha: 0.7)
        : colors.borderSubtle;
    return _buildPillTouchTarget(
      key: const ValueKey<String>('composer-fanout-pill'),
      semanticsLabel: isArmed
          ? 'Fanout armed with ${armed.targets.length} branches'
          : 'Configure branch fanout',
      backgroundColor: bg,
      borderColor: border,
      onTap: () => unawaited(_handleConfigureFanout(currentAgentId)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.call_split_rounded, size: 12.5, color: fg),
          const SizedBox(width: 4),
          Text(
            isArmed ? 'Fanout (${armed.targets.length})' : 'Fanout',
            style: PolyglotTypography.uiLabel(
              fg,
              size: 11.5,
              weight: isArmed ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDispatchModePill(PolyglotColors colors) {
    final isSteer = _dispatchMode == 'steer';
    final fg = isSteer ? colors.accentPrimary : colors.textSecondary;
    final bg = isSteer ? colors.bgAccentSubtle : colors.bgSubtle;
    final border = isSteer
        ? colors.accentPrimary.withValues(alpha: 0.7)
        : colors.borderSubtle;
    return _buildPillTouchTarget(
      key: const ValueKey<String>('composer-dispatch-mode-toggle'),
      semanticsLabel: isSteer ? 'Dispatch mode Steer' : 'Dispatch mode Queue',
      backgroundColor: bg,
      borderColor: border,
      onTap: () => _updateState(
        () => _dispatchMode = isSteer ? 'normal' : 'steer',
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isSteer ? Icons.bolt_rounded : Icons.queue_play_next_rounded,
            size: 12.5,
            color: fg,
          ),
          const SizedBox(width: 4),
          Text(
            isSteer ? 'Steer' : 'Queue',
            style: PolyglotTypography.uiLabel(
              fg,
              size: 11.5,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConfigPill(
    BuildContext context,
    PolyglotColors colors,
    HubRemoteConfigOption opt,
  ) {
    final isBypass =
        _ChatScreenTimeline._isModeOption(opt) && opt.currentValue == _ChatScreenState._kBypassPermissionsValue;
    final label = _pillLabelForOption(opt);
    final icon = _pillIconForOption(opt);
    final fg = isBypass ? colors.accentPrimary : colors.textSecondary;
    final bg = isBypass ? colors.bgAccentSubtle : colors.bgSubtle;
    final border = isBypass
        ? colors.accentPrimary.withValues(alpha: 0.65)
        : colors.borderSubtle;

    return _buildPillTouchTarget(
      key: ValueKey<String>('composer-cfg-${opt.id}'),
      semanticsLabel: '${opt.name}, $label',
      backgroundColor: bg,
      borderColor: border,
      onTap: () => _showSingleConfigPicker(context, opt),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: fg),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                fg,
                size: 11.5,
                weight: isBypass ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 2),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 14,
            color: fg.withValues(alpha: 0.78),
          ),
        ],
      ),
    );
  }

  Widget _buildVoiceMicButton(
    PolyglotColors colors, {
    required bool isRoomMode,
    required RoomStyle roomStyle,
  }) {
    final active = _voiceSnapshot.isRecording;
    final inCancel = _voiceSnapshot.inCancelZone;
    final accent = isRoomMode ? roomStyle.accentWarm : colors.accentPrimary;
    final onAccent = isRoomMode ? roomStyle.paperBg : colors.accentOnPrimary;
    final muted = isRoomMode ? roomStyle.inkSecondary : colors.textSecondary;
    final bg = active
        ? (inCancel ? colors.statusDanger : accent)
        : Colors.transparent;
    final fg = active
        ? onAccent
        : (widget.controller.isVoiceLiveSttReady ? accent : muted);

    return Semantics(
      button: true,
      label: 'Hold to record voice message',
      child: Listener(
        key: const ValueKey<String>('chat-voice-mic-button'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (_sending ||
              _voiceSnapshot.isLocked ||
              _voiceSnapshot.isRecording ||
              _voiceSnapshot.isFinalizing ||
              _voiceStarting) {
            return;
          }
          _updateState(() {
            _voicePointerDown = true;
            _voiceHoldOrigin = event.position;
          });
          final gestureSeq = ++_voiceGestureSeq;
          unawaited(_startVoiceHoldRecording(gestureSeq));
        },
        onPointerMove: (event) {
          if (!_voicePointerDown) return;
          final origin = _voiceHoldOrigin;
          if (origin == null) return;
          _updateVoiceHoldGesture(event.position - origin);
        },
        onPointerUp: (_) {
          if (_voicePointerDown) {
            _updateState(() {
              _voicePointerDown = false;
              _voiceHoldOrigin = null;
            });
          } else {
            _voiceHoldOrigin = null;
          }
          unawaited(_endVoiceHoldGesture());
        },
        onPointerCancel: (_) {
          if (_voicePointerDown) {
            _updateState(() {
              _voicePointerDown = false;
              _voiceHoldOrigin = null;
            });
          } else {
            _voiceHoldOrigin = null;
          }
          unawaited(_abortVoiceHoldGesture());
        },
        child: Tooltip(
          message: 'Hold to talk · Slide up to lock · Slide left to cancel',
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: active ? 40 : 36,
                height: active ? 40 : 36,
                decoration: BoxDecoration(
                  color: bg,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  active ? Icons.mic_rounded : Icons.mic_none_rounded,
                  size: 20,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showSingleConfigPicker(
    BuildContext context,
    HubRemoteConfigOption opt,
  ) {
    unawaited(
      showChatConfigOptionPickerSheet(
        context,
        option: opt,
        bypassPermissionsValue: _ChatScreenState._kBypassPermissionsValue,
        onSelect: (value) => _applyConfigOption(opt, value),
      ),
    );
  }
}
