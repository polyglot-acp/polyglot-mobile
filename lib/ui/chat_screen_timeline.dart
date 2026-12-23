part of 'chat_screen.dart';

/// Transcript timeline grouping, config option resolution, live status
/// banners, and prompt queue strip builders for [_ChatScreenState].
extension _ChatScreenTimeline on _ChatScreenState {
  static bool _isThoughtEntry(HubRemoteTranscriptEntry entry) =>
      entry.type == 'thought' || entry.type == 'agent_thought';

  static String _normalizeToolStatus(String? raw) =>
      (raw ?? '').trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

  static bool _isSafetyRelevantToolStatus(String normalizedStatus) =>
      normalizedStatus == 'failed' ||
      normalizedStatus == 'error' ||
      normalizedStatus == 'needspermission' ||
      normalizedStatus == 'awaitingapproval' ||
      normalizedStatus == 'rejected' ||
      normalizedStatus == 'denied';

  static bool _isTerminalCompletedToolStatus(String normalizedStatus) =>
      normalizedStatus == 'completed' ||
      normalizedStatus == 'done' ||
      normalizedStatus == 'succeeded' ||
      normalizedStatus == 'success';

  /// Safety invariant for Room Mode timeline declutter:
  /// hides quiet non-error, non-approval `tool_call` noise while NEVER hiding
  /// failed/error tool cards, permission prompts, or active pending approvals.
  static bool _shouldDisplayEntryInRoomMode(
    HubRemoteTranscriptEntry entry, {
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
  }) {
    if (entry.type != 'tool_call') return true;
    final normStatus = _normalizeToolStatus(entry.status);
    if (_isSafetyRelevantToolStatus(normStatus)) {
      return true;
    }
    final tcId = (entry.toolCallId ?? '').trim();
    if (tcId.isNotEmpty && pendingApprovalToolCallIds.contains(tcId)) {
      return true;
    }
    if (pendingApprovalNames.isNotEmpty &&
        !_isTerminalCompletedToolStatus(normStatus)) {
      final kind = (entry.kind ?? '').trim().toLowerCase();
      final title = (entry.title ?? '').trim().toLowerCase();
      if ((kind.isNotEmpty && pendingApprovalNames.contains(kind)) ||
          (title.isNotEmpty && pendingApprovalNames.contains(title))) {
        return true;
      }
    }
    return false;
  }

  static bool _isAssistantSideEntry(HubRemoteTranscriptEntry entry) =>
      entry.type == 'agent_message' ||
      entry.type == 'thought' ||
      entry.type == 'agent_thought' ||
      entry.type == 'tool_call';

  static List<_TranscriptRow> _buildRows(
    List<HubRemoteTranscriptEntry> entries, {
    bool isRoomMode = false,
  }) {
    final rows = <_TranscriptRow>[];
    var inAssistantTurn = false;
    for (final entry in entries) {
      if (_isAssistantSideEntry(entry)) {
        rows.add(
          _TranscriptRow(
            entry: entry,
            showSpeakerHeader: !isRoomMode && !inAssistantTurn,
          ),
        );
        inAssistantTurn = true;
      } else {
        inAssistantTurn = false;
        rows.add(_TranscriptRow(entry: entry, showSpeakerHeader: false));
      }
    }
    return rows;
  }

  static bool _isGroupableIntermediateEntry(
    HubRemoteTranscriptEntry entry, {
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
  }) {
    final isIntermediate = entry.type == 'tool_call' || _isThoughtEntry(entry);
    if (!isIntermediate) return false;
    final normStatus = _normalizeToolStatus(entry.status);
    if (entry.isStreaming ||
        normStatus == 'inprogress' ||
        normStatus == 'pending' ||
        normStatus == 'needspermission' ||
        normStatus == 'awaitingapproval') {
      return false;
    }
    if (entry.type == 'tool_call') {
      final tcId = (entry.toolCallId ?? '').trim();
      if (tcId.isNotEmpty && pendingApprovalToolCallIds.contains(tcId)) {
        return false;
      }
      if (pendingApprovalNames.isNotEmpty &&
          !_isTerminalCompletedToolStatus(normStatus)) {
        final kind = (entry.kind ?? '').trim().toLowerCase();
        final title = (entry.title ?? '').trim().toLowerCase();
        if ((kind.isNotEmpty && pendingApprovalNames.contains(kind)) ||
            (title.isNotEmpty && pendingApprovalNames.contains(title))) {
          return false;
        }
      }
    }
    return true;
  }

  static List<_ChatTimelineItem> _buildTimelineItems({
    required List<_TranscriptRow> mainlineRows,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
    bool isRoomMode = false,
  }) {
    final items = <_ChatTimelineItem>[];
    final anchoredKeys = <String>{};
    final pendingGroup = <_TranscriptRow>[];

    void flushGroup() {
      if (pendingGroup.isEmpty) return;
      final thoughtCount = pendingGroup
          .where((r) => _isThoughtEntry(r.entry))
          .length;
      final toolCount = pendingGroup.length - thoughtCount;
      if (!isRoomMode &&
          (toolCount >= 2 || pendingGroup.length >= 3 || thoughtCount >= 2)) {
        items.add(
          _ActivityGroupTimelineItem(
            entries: List<HubRemoteTranscriptEntry>.unmodifiable(
              pendingGroup.map((r) => r.entry),
            ),
            showSpeakerHeader: pendingGroup.first.showSpeakerHeader,
          ),
        );
      } else {
        for (final r in pendingGroup) {
          items.add(_EntryTimelineItem(r));
        }
      }
      pendingGroup.clear();
    }

    for (final row in mainlineRows) {
      final anchored = groupedBranches[row.entry.id];
      final hasAnchoredBranches = anchored != null && anchored.isNotEmpty;
      if (!isRoomMode &&
          !hasAnchoredBranches &&
          _isGroupableIntermediateEntry(
            row.entry,
            pendingApprovalToolCallIds: pendingApprovalToolCallIds,
            pendingApprovalNames: pendingApprovalNames,
          )) {
        pendingGroup.add(row);
        continue;
      }
      flushGroup();
      items.add(_EntryTimelineItem(row));
      if (hasAnchoredBranches) {
        items.add(
          _BranchStripTimelineItem(
            anchorEntryId: row.entry.id,
            branches: anchored,
            isOrphan: false,
          ),
        );
        anchoredKeys.add(row.entry.id);
      }
    }
    flushGroup();
    for (final entry in groupedBranches.entries) {
      if (anchoredKeys.contains(entry.key)) continue;
      items.add(
        _BranchStripTimelineItem(
          anchorEntryId: entry.key,
          branches: entry.value,
          isOrphan: true,
        ),
      );
    }
    return items;
  }

  static bool _isModelOption(HubRemoteConfigOption opt) =>
      opt.category == 'model' || opt.id == 'model';

  static bool _isThoughtOption(HubRemoteConfigOption opt) {
    final id = opt.id.toLowerCase();
    return opt.category == 'thought_level' ||
        id.contains('thought') ||
        id.contains('reason') ||
        id.contains('effort');
  }

  static bool _isModeOption(HubRemoteConfigOption opt) {
    if (_isModelOption(opt)) return false;
    final id = opt.id.toLowerCase();
    return opt.category == 'mode' ||
        id == 'mode' ||
        id == 'permission_mode' ||
        id.contains('permission');
  }

  static int _optionSortRank(HubRemoteConfigOption opt) {
    if (_isModelOption(opt)) return 0;
    if (_isThoughtOption(opt)) return 1;
    if (_isModeOption(opt)) return 2;
    return 3;
  }

  List<HubRemoteConfigOption> _effectiveConfigOptions(
    RemoteSessionMirror? mirror,
  ) {
    final mirrorOpts = mirror?.configOptions ?? const <HubRemoteConfigOption>[];
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final raw = mirrorOpts.isNotEmpty
        ? mirrorOpts
        : (agentId.isNotEmpty
              ? widget.controller.cachedConfigOptionsForAgent(
                  widget.nodeId,
                  agentId,
                )
              : const <HubRemoteConfigOption>[]);
    final headerIsBypass =
        mirror?.header?.currentModeId == _ChatScreenState._kBypassPermissionsValue;
    final result = <HubRemoteConfigOption>[];
    var hasMode = false;

    for (final opt in raw) {
      final optimistic = _optimisticConfigValues[opt.id];
      if (_isModeOption(opt)) {
        hasMode = true;
        final hasBypassChoice = opt.options.any(
          (c) => c.value == _ChatScreenState._kBypassPermissionsValue,
        );
        final choices = hasBypassChoice
            ? opt.options
            : <HubRemoteConfigChoice>[
                ...opt.options,
                const HubRemoteConfigChoice(
                  value: _ChatScreenState._kBypassPermissionsValue,
                  name: 'Bypass Permissions',
                  description:
                      'Auto-approve all permission requests in this session',
                ),
              ];
        final effectiveValue = optimistic ??
            (headerIsBypass ? _ChatScreenState._kBypassPermissionsValue : opt.currentValue);
        result.add(
          HubRemoteConfigOption(
            id: opt.id,
            name: opt.name,
            category: opt.category ?? 'mode',
            description: opt.description,
            currentValue: effectiveValue,
            options: choices,
          ),
        );
      } else {
        result.add(
          optimistic != null && optimistic != opt.currentValue
              ? HubRemoteConfigOption(
                  id: opt.id,
                  name: opt.name,
                  category: opt.category,
                  description: opt.description,
                  currentValue: optimistic,
                  options: opt.options,
                )
              : opt,
        );
      }
    }

    if (!hasMode) {
      final modeValue = _optimisticConfigValues['mode'] ??
          (headerIsBypass ? _ChatScreenState._kBypassPermissionsValue : 'default');
      result.add(
        HubRemoteConfigOption(
          id: 'mode',
          name: 'Permission',
          category: 'mode',
          currentValue: modeValue,
          options: const <HubRemoteConfigChoice>[
            HubRemoteConfigChoice(
              value: 'default',
              name: 'Ask Permissions',
              description: 'Prompt before risky tool calls',
            ),
            HubRemoteConfigChoice(
              value: _ChatScreenState._kBypassPermissionsValue,
              name: 'Bypass Permissions',
              description:
                  'Auto-approve all permission requests in this session',
            ),
          ],
        ),
      );
    }

    result.sort((a, b) => _optionSortRank(a).compareTo(_optionSortRank(b)));
    return result;
  }

  bool _isSessionBypassPermissions(RemoteSessionMirror? mirror) {
    for (final opt in _effectiveConfigOptions(mirror)) {
      if (_isModeOption(opt) && opt.currentValue == _ChatScreenState._kBypassPermissionsValue) {
        return true;
      }
    }
    return mirror?.header?.currentModeId == _ChatScreenState._kBypassPermissionsValue;
  }

  Future<void> _applyConfigOption(
    HubRemoteConfigOption opt,
    String value,
  ) async {
    _updateState(() => _optimisticConfigValues[opt.id] = value);
    try {
      await widget.controller.setSessionConfig(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        configId: opt.id,
        value: value,
      );
    } catch (err) {
      if (mounted) {
        _updateState(() => _optimisticConfigValues.remove(opt.id));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to update ${opt.name}: $err')),
        );
      }
    }
  }

  String _pillLabelForOption(HubRemoteConfigOption opt) {
    if (_isModeOption(opt) && opt.currentValue == _ChatScreenState._kBypassPermissionsValue) {
      return 'Bypass';
    }
    for (final choice in opt.options) {
      if (choice.value == opt.currentValue) {
        if (_isModeOption(opt) && choice.value == 'default') {
          return 'Ask';
        }
        return choice.name;
      }
    }
    return opt.currentValue.isNotEmpty ? opt.currentValue : opt.name;
  }

  IconData _pillIconForOption(HubRemoteConfigOption opt) {
    if (_isModelOption(opt)) return Icons.auto_awesome_outlined;
    if (_isThoughtOption(opt)) return Icons.psychology_alt_outlined;
    if (_isModeOption(opt)) {
      return opt.currentValue == _ChatScreenState._kBypassPermissionsValue
          ? Icons.bolt_rounded
          : Icons.shield_outlined;
    }
    return Icons.tune_rounded;
  }


  Widget _buildLoadEarlierButton(
    BuildContext context,
    RemoteSessionMirror mirror,
  ) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Center(
        child: OutlinedButton(
          onPressed: mirror.loadingMoreBefore
              ? null
              : () => unawaited(
                  widget.controller.loadOlderEntries(
                    widget.nodeId,
                    widget.sessionId,
                  ),
                ),
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.textSecondary,
            side: BorderSide(color: colors.borderSubtle),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
          child: mirror.loadingMoreBefore
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.accentPrimary,
                  ),
                )
              : Text(
                  mirror.loadMoreError != null
                      ? 'Retry loading earlier messages'
                      : 'Load earlier messages',
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12,
                  ),
                ),
        ),
      ),
    );
  }

  void _showStatusDetailSheet(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
    required String detail,
  }) {
    unawaited(
      showChatStatusDetailSheet(
        context,
        statusLabel: resolvedStatus.label,
        tint: _ChatScreenActions._statusColor(context.colors, resolvedStatus.phase),
        detail: detail,
      ),
    );
  }

  static const MethodChannel _browserChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );

  bool _shouldShowLiveStatusBanner(PdaResolvedRunStatus resolvedStatus) {
    if (resolvedStatus.isAttention) return true;
    final hasDetail =
        resolvedStatus.detail != null &&
        resolvedStatus.detail!.trim().isNotEmpty;
    if (hasDetail ||
        resolvedStatus.queuedCount > 0 ||
        resolvedStatus.pendingApprovalCount > 0) {
      return resolvedStatus.isActive || resolvedStatus.isSyncing;
    }
    if (resolvedStatus.phase == PdaRunPhase.working ||
        resolvedStatus.phase == PdaRunPhase.syncing) {
      return false;
    }
    return resolvedStatus.isActive;
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return;
    }
    try {
      await _browserChannel.invokeMethod<bool>('openUrl', <String, Object?>{
        'url': uri.toString(),
      });
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: uri.toString()));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Link copied to clipboard'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Widget _buildLiveStatusBanner(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
    required bool isLocal,
  }) {
    final colors = context.colors;
    final tint = _ChatScreenActions._statusColor(colors, resolvedStatus.phase);
    final detail = resolvedStatus.detail?.trim();
    final hasDetail = detail != null && detail.isNotEmpty;

    final bannerContent = Container(
      key: const ValueKey<String>('chat-live-status-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        border: Border(
          top: BorderSide(color: tint.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          StatusDot(
            color: tint,
            size: 6,
            pulsing: resolvedStatus.isActive || resolvedStatus.isSyncing,
          ),
          const SizedBox(width: 7),
          if (hasDetail) ...[
            Flexible(
              flex: 0,
              child: Text(
                resolvedStatus.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(tint, size: 10.5),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '· $detail',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11,
                ),
              ),
            ),
            if (resolvedStatus.phase == PdaRunPhase.error) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.open_in_full_rounded,
                size: 12,
                color: tint.withValues(alpha: 0.8),
              ),
            ],
          ] else
            Expanded(
              child: Text(
                resolvedStatus.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(tint, size: 10.5),
              ),
            ),
          if (resolvedStatus.queuedCount > 0 &&
              resolvedStatus.phase != PdaRunPhase.queuePaused) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 1.5,
              ),
              decoration: BoxDecoration(
                color: colors.bgAccentSubtle,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '+${resolvedStatus.queuedCount} queued',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 9.5,
                ),
              ),
            ),
          ],
          if (resolvedStatus.phase == PdaRunPhase.disconnected)
            _buildBannerAction(
              label: 'Resync',
              color: colors.accentPrimary,
              onTap: () => unawaited(
                widget.controller.forceResyncSession(
                  widget.nodeId,
                  widget.sessionId,
                ),
              ),
            )
          else if (resolvedStatus.phase == PdaRunPhase.queuePaused && isLocal)
            _buildBannerAction(
              label: 'Resume',
              color: colors.accentPrimary,
              onTap: () => unawaited(_handleQueueAction('resume')),
            ),
        ],
      ),
    );

    if (!hasDetail) return bannerContent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showStatusDetailSheet(
        context,
        resolvedStatus: resolvedStatus,
        detail: detail,
      ),
      child: bannerContent,
    );
  }

  Widget _buildBannerAction({
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(color, size: 10.5),
        ),
      ),
    );
  }

  Widget _buildPromptQueueStrip(
    BuildContext context, {
    required PdaSessionRuntimeState runtimeState,
    required bool isLocal,
  }) {
    final colors = context.colors;
    final queued = runtimeState.queuedPrompts;
    final steerBuffered = runtimeState.steerBufferedPrompts;
    final isPaused = runtimeState.isQueuePaused;
    final headerColor = isPaused ? colors.accentPrimary : colors.textSecondary;
    final headerTitle = isPaused
        ? 'Queue Paused (${queued.length})'
        : queued.isNotEmpty
        ? 'Queued (${queued.length})'
        : 'Steering Next (${steerBuffered.length})';

    return Container(
      key: const ValueKey<String>('chat-prompt-queue-strip'),
      padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isPaused
                    ? Icons.pause_circle_outline_rounded
                    : Icons.queue_play_next_rounded,
                size: 14,
                color: headerColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(headerColor, size: 10.5),
                ),
              ),
              if (isLocal && isPaused)
                _buildBannerAction(
                  label: 'Resume',
                  color: colors.accentPrimary,
                  onTap: () => unawaited(_handleQueueAction('resume')),
                )
              else if (isLocal && queued.isNotEmpty)
                _buildBannerAction(
                  label: 'Pause',
                  color: colors.textSecondary,
                  onTap: () => unawaited(_handleQueueAction('pause')),
                ),
              if (isLocal && queued.isNotEmpty)
                _buildBannerAction(
                  label: 'Clear',
                  color: colors.statusDanger,
                  onTap: () => unawaited(_handleQueueAction('clear')),
                ),
            ],
          ),
          if (isPaused &&
              (runtimeState.queuePauseReason?.trim().isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                runtimeState.queuePauseReason!.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
              ),
            ),
          if (steerBuffered.isNotEmpty || queued.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 116),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in steerBuffered)
                      _buildQueuedPromptRow(
                        colors,
                        badge: 'STEER',
                        badgeColor: colors.accentPrimary,
                        text: item.text,
                      ),
                    for (var i = 0; i < queued.length; i++)
                      _buildQueuedPromptRow(
                        colors,
                        badge: '#${i + 1}',
                        badgeColor: colors.textMuted,
                        text: queued[i].text,
                        onRemove: isLocal
                            ? () => unawaited(
                                _handleQueueAction(
                                  'remove',
                                  itemId: queued[i].id,
                                ),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildQueuedPromptRow(
    PolyglotColors colors, {
    required String badge,
    required Color badgeColor,
    required String text,
    VoidCallback? onRemove,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Text(
              badge,
              style: PolyglotTypography.monoBadge(badgeColor, size: 9.5),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text.replaceAll(RegExp(r'\s+'), ' ').trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(colors.textPrimary, size: 12),
            ),
          ),
          if (onRemove != null)
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onRemove,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  Icons.close_rounded,
                  size: 14,
                  color: colors.textMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }

}
