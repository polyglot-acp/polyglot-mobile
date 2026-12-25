part of 'chat_screen.dart';

/// Bottom floating Morphing Bubble Dock wiring, branch/fan-out strips, and
/// Studio configuration pills for [_ChatScreenState] (Wave 3C).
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
    final showConfigBar =
        !isRoomMode &&
        !inSideBranch &&
        (configOptions.isNotEmpty || hasNodeAgents || (isRunning && isLocal));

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
        : 'Ask or type /cmd, @file, !cmd…';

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
        if (_quotedSnippet != null)
          Padding(
            key: const ValueKey<String>('room-quote-strip-wrap'),
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: RoomQuoteStrip(
              snippet: _quotedSnippet!,
              roomStyle: roomStyle,
              isRoomMode: isRoomMode,
              onDismiss: () => _updateState(() {
                _quotedSnippet = null;
              }),
            ),
          )
        else
          const SizedBox.shrink()
      else
        AnimatedSize(
          duration: const Duration(milliseconds: 240),
          curve: roomStyle.transitionCurve,
          alignment: Alignment.bottomCenter,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            switchInCurve: roomStyle.transitionCurve,
            switchOutCurve: roomStyle.transitionCurve,
            child: _quotedSnippet != null
                ? Padding(
                    key: const ValueKey<String>('room-quote-strip-wrap'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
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
      if (_pendingAttachments.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: ComposerAttachmentStrip(
            attachments: _pendingAttachments,
            onRemove: _removePendingAttachment,
            onRetry: isLocal ? null : _retryPendingAttachment,
          ),
        ),
    ];

    return MorphingBubbleDock(
      surface: surface,
      roomStyle: roomStyle,
      isRoomMode: isRoomMode,
      textController: _composerController,
      focusNode: _composerFocusNode,
      isFocused: _composerFocused,
      isRunning: isRunning,
      isSending: _sending,
      isPickingAttachment: _pickingAttachment,
      hasPendingAttachments: _pendingAttachments.isNotEmpty,
      inSideBranch: inSideBranch,
      inShellMode: inShellMode,
      shellMode: shellMode,
      steerSelected: steerSelected,
      hintText: hintText,
      voiceSnapshot: _voiceSnapshot,
      isVoiceStarting: _voiceStarting,
      isVoicePointerDown: _voicePointerDown,
      isVoiceLiveSttReady: widget.controller.isVoiceLiveSttReady,
      hasContextStrips: _quotedSnippet != null || armedFanout != null,
      showStudioConfigBar: showConfigBar,
      studioConfigBar: _buildComposerConfigBar(
        context,
        configOptions,
        showDispatchToggle: isRunning && isLocal,
        currentAgentId: currentAgentId,
        currentAgentLabel: currentAgentLabel,
        hasNodeAgents: hasNodeAgents,
      ),
      topAccessorySlots: accessories,
      singularitySlot: singularitySlot,
      onHeightChanged: (height) {
        if (!mounted || (height - _dockHeight).abs() <= 1.0) return;
        _updateState(() => _dockHeight = height);
      },
      onToggleUiMode: () => unawaited(widget.controller.toggleUiMode()),
      onPickAttachment: () => _handlePickAttachment(isLocal: isLocal),
      onSend: _handleSend,
      onStop: () {
        if (inSideBranch) {
          unawaited(_handleCancelBranch(replyBranch));
        } else {
          widget.controller.cancelTurn(widget.nodeId, widget.sessionId);
        }
      },
      onVoiceCancel: () => unawaited(_cancelVoiceRecording()),
      onVoiceSend: () => unawaited(_finishAndSendVoiceRecording()),
      onVoiceLockHandsFree: _lockVoiceHandsFree,
      onVoicePointerDown: (event) {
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
      onVoicePointerMove: (event) {
        if (!_voicePointerDown) return;
        final origin = _voiceHoldOrigin;
        if (origin == null) return;
        _updateVoiceHoldGesture(event.position - origin);
      },
      onVoicePointerUp: (_) {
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
      onVoicePointerCancel: (_) {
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
            child: FloatingIsland(
              borderRadius: BorderRadius.circular(999),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              elevation: 4.0,
              backgroundColor: backgroundColor,
              borderColor: borderColor,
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
      backgroundColor: colors.bgElevated,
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
    final bg = isArmed ? colors.bgAccentSubtle : colors.bgElevated;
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
    final bg = isSteer ? colors.bgAccentSubtle : colors.bgElevated;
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
        _ChatScreenTimeline._isModeOption(opt) &&
        opt.currentValue == _ChatScreenState._kBypassPermissionsValue;
    final label = _pillLabelForOption(opt);
    final icon = _pillIconForOption(opt);
    final fg = isBypass ? colors.accentPrimary : colors.textSecondary;
    final bg = isBypass ? colors.bgAccentSubtle : colors.bgElevated;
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
