part of 'chat_screen.dart';

/// Transcript timeline grouping, config option resolution, attention status
/// cards, and prompt queue strip builders for [_ChatScreenState].
extension _ChatScreenTimeline on _ChatScreenState {
  static bool _isThoughtEntry(HubRemoteTranscriptEntry entry) =>
      isThoughtTranscriptEntryType(entry.type);

  static String _normalizeToolStatus(String? raw) =>
      (raw ?? '').trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

  static bool _isTerminalCompletedToolStatus(String normalizedStatus) =>
      normalizedStatus == 'completed' ||
      normalizedStatus == 'done' ||
      normalizedStatus == 'succeeded' ||
      normalizedStatus == 'success';

  /// Room Mode timeline visibility filter delegated to [RoomActionWhitelist].
  ///
  /// Silently hides routine read-only housekeeping while always surfacing
  /// perceptible high-impact actions (`pu_*`, delegation, file mutations,
  /// shell execution, web lookups, failures, and pending approvals).
  static bool _shouldDisplayEntryInRoomMode(
    HubRemoteTranscriptEntry entry, {
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
  }) => RoomActionWhitelist.shouldDisplayInRoomMode(
    entry,
    pendingApprovalToolCallIds: pendingApprovalToolCallIds,
    pendingApprovalNames: pendingApprovalNames,
  );

  static bool _isAssistantSideEntry(HubRemoteTranscriptEntry entry) =>
      isAssistantTranscriptEntryType(entry.type) ||
      isThoughtTranscriptEntryType(entry.type) ||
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
    List<PdaChildCompletionNotice> childCompletions =
        const <PdaChildCompletionNotice>[],
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
    bool isRoomMode = false,
  }) {
    final items = <_ChatTimelineItem>[];
    final anchoredKeys = <String>{};
    final pendingGroup = <_TranscriptRow>[];
    final pendingRoomActions = <HubRemoteTranscriptEntry>[];
    var completionCursor = 0;
    final sortedCompletions = childCompletions.length <= 1
        ? childCompletions
        : (List<PdaChildCompletionNotice>.of(childCompletions)
            ..sort((a, b) => a.completedAt.compareTo(b.completedAt)));

    void flushRoomActions() {
      if (pendingRoomActions.isEmpty) return;
      items.add(
        _RoomActionGroupTimelineItem(
          entries: List<HubRemoteTranscriptEntry>.unmodifiable(
            pendingRoomActions,
          ),
        ),
      );
      pendingRoomActions.clear();
    }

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

    void flushCompletionsUpTo(DateTime? entryTime) {
      if (entryTime == null || completionCursor >= sortedCompletions.length) {
        return;
      }
      final utcEntryTime = entryTime.toUtc();
      while (completionCursor < sortedCompletions.length &&
          !sortedCompletions[completionCursor].completedAt.isAfter(
            utcEntryTime,
          )) {
        flushRoomActions();
        flushGroup();
        items.add(
          _ChildCompletionTimelineItem(sortedCompletions[completionCursor]),
        );
        completionCursor++;
      }
    }

    for (final row in mainlineRows) {
      flushCompletionsUpTo(row.entry.timestamp);
      final anchored = groupedBranches[row.entry.id];
      final hasAnchoredBranches = anchored != null && anchored.isNotEmpty;
      if (isRoomMode &&
          !hasAnchoredBranches &&
          row.entry.type == 'tool_call') {
        pendingRoomActions.add(row.entry);
        continue;
      }
      flushRoomActions();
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
    flushRoomActions();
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
    while (completionCursor < sortedCompletions.length) {
      items.add(
        _ChildCompletionTimelineItem(sortedCompletions[completionCursor]),
      );
      completionCursor++;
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
    final overrides = _optimisticConfigNotifier.value;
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
      final optimistic = overrides[opt.id];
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
      final modeValue = overrides['mode'] ??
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

  ({
    HubRemoteConfigOption? modelOption,
    HubRemoteConfigOption? effortOption,
    HubRemoteConfigOption? modeOption,
    bool isBypassPermissions,
    List<HubRemoteConfigOption> extraConfigOptions,
  })
  _resolveSettingsConfig(RemoteSessionMirror? mirror) {
    final effectiveOptions = _effectiveConfigOptions(mirror);
    final modelOption = effectiveOptions.where(_isModelOption).firstOrNull;
    final effortOption = effectiveOptions.where(_isThoughtOption).firstOrNull;
    final modeOption = effectiveOptions.where(_isModeOption).firstOrNull;
    final isBypassPermissions =
        modeOption?.currentValue == _ChatScreenState._kBypassPermissionsValue;
    final extraConfigOptions = effectiveOptions
        .where(
          (opt) =>
              !_isModelOption(opt) &&
              !_isThoughtOption(opt) &&
              !_isModeOption(opt),
        )
        .toList(growable: false);
    return (
      modelOption: modelOption,
      effortOption: effortOption,
      modeOption: modeOption,
      isBypassPermissions: isBypassPermissions,
      extraConfigOptions: extraConfigOptions,
    );
  }

  String? _buildSettingsPreviewSummary(
    RemoteSessionMirror? mirror, {
    required String? fallbackSpeakerLabel,
  }) {
    final config = _resolveSettingsConfig(mirror);
    final effortOption = config.effortOption;
    final effortChoices =
        ChatSettingsConstellationOverlay.allowedEffortChoices(effortOption);
    String? effortSummary;
    if (effortOption != null && effortChoices.isNotEmpty) {
      final activeChoice = effortChoices
          .where((c) => c.value == effortOption.currentValue)
          .firstOrNull;
      effortSummary = (activeChoice?.name.trim().isNotEmpty ?? false)
          ? activeChoice!.name.trim()
          : effortChoices.first.name.trim();
    }
    final parts = <String>[
      if (fallbackSpeakerLabel != null && fallbackSpeakerLabel.isNotEmpty)
        fallbackSpeakerLabel,
      if (effortSummary != null && effortSummary.isNotEmpty) effortSummary,
      if (config.isBypassPermissions) 'Bypass',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  bool _isSessionBypassPermissions(RemoteSessionMirror? mirror) =>
      _resolveSettingsConfig(mirror).isBypassPermissions;

  Future<void> _applyConfigOption(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch = Duration.zero,
  }) async {
    _setNotifier(
      _optimisticConfigNotifier,
      Map<String, String>.unmodifiable(<String, String>{
        ..._optimisticConfigNotifier.value,
        opt.id: value,
      }),
    );
    final superseded = _deferredConfigTimers.remove(opt.id);
    if (superseded != null) {
      superseded.timer.cancel();
      if (!superseded.completer.isCompleted) {
        superseded.completer.complete();
      }
    }
    if (deferDispatch > Duration.zero &&
        mounted &&
        !MediaQuery.disableAnimationsOf(context)) {
      final completer = Completer<void>();
      final timer = Timer(deferDispatch, () {
        _deferredConfigTimers.remove(opt.id);
        if (!mounted) {
          if (!completer.isCompleted) completer.complete();
          return;
        }
        unawaited(
          _dispatchConfigOption(opt, value).whenComplete(() {
            if (!completer.isCompleted) completer.complete();
          }),
        );
      });
      _deferredConfigTimers[opt.id] = (
        timer: timer,
        completer: completer,
        opt: opt,
        value: value,
      );
      return completer.future;
    }
    await _dispatchConfigOption(opt, value);
  }

  Future<void> _dispatchConfigOption(
    HubRemoteConfigOption opt,
    String value,
  ) async {
    try {
      await widget.controller.setSessionConfig(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        configId: opt.id,
        value: value,
      );
    } catch (err) {
      if (mounted) {
        if (_optimisticConfigNotifier.value[opt.id] == value) {
          final next = Map<String, String>.of(_optimisticConfigNotifier.value)
            ..remove(opt.id);
          _setNotifier(
            _optimisticConfigNotifier,
            Map<String, String>.unmodifiable(next),
          );
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to update ${opt.name}: $err')),
        );
      }
    }
  }

  void _flushDeferredConfigWrites({
    required PdaController controller,
    required String nodeId,
    required String sessionId,
  }) {
    if (_deferredConfigTimers.isEmpty) return;
    final pending = _deferredConfigTimers.values.toList(growable: false);
    _deferredConfigTimers.clear();
    for (final entry in pending) {
      entry.timer.cancel();
      if (!entry.completer.isCompleted) {
        entry.completer.complete();
      }
      unawaited(
        controller
            .setSessionConfig(
              nodeId: nodeId,
              sessionId: sessionId,
              configId: entry.opt.id,
              value: entry.value,
            )
            .catchError((_) {}),
      );
    }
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

  /// Compact Top Crown alert badge shown ONLY for genuine attention states so
  /// normal running/thinking turns keep full unobstructed title width.
  String? _crownAlertBadgeText(PdaResolvedRunStatus resolvedStatus) =>
      switch (resolvedStatus.phase) {
        PdaRunPhase.error => 'Error',
        PdaRunPhase.disconnected => 'Offline',
        PdaRunPhase.needsApproval =>
          resolvedStatus.pendingApprovalCount > 1
              ? 'Approval (${resolvedStatus.pendingApprovalCount})'
              : 'Approval',
        PdaRunPhase.queuePaused => 'Paused',
        PdaRunPhase.idle ||
        PdaRunPhase.connecting ||
        PdaRunPhase.syncing ||
        PdaRunPhase.thinking ||
        PdaRunPhase.working ||
        PdaRunPhase.talking ||
        PdaRunPhase.steering => null,
      };

  /// Only surface a compact attention card for actionable non-approval alerts
  /// (`error`, `disconnected`, or an empty paused queue). Live thinking/working
  /// status lives directly inside [SkyIslandSoloComposer].
  bool _shouldShowAttentionBanner(
    PdaResolvedRunStatus resolvedStatus, {
    required bool hasQueuedWork,
  }) =>
      resolvedStatus.phase == PdaRunPhase.error ||
      resolvedStatus.phase == PdaRunPhase.disconnected ||
      (resolvedStatus.phase == PdaRunPhase.queuePaused && !hasQueuedWork);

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

  Widget _buildAttentionStatusCard(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
  }) {
    final colors = context.colors;
    final tint = _ChatScreenActions._statusColor(colors, resolvedStatus.phase);
    final detail = resolvedStatus.detail?.trim();
    final hasDetail = detail != null && detail.isNotEmpty;

    final cardContent = Container(
      key: const ValueKey<String>('chat-attention-status-card'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tint.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          StatusDot(color: tint, size: 6, pulsing: false),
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
          else if (resolvedStatus.phase == PdaRunPhase.queuePaused)
            _buildBannerAction(
              label: 'Resume',
              color: colors.accentPrimary,
              onTap: () => unawaited(_handleQueueAction('resume')),
            ),
        ],
      ),
    );

    if (!hasDetail) return cardContent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showStatusDetailSheet(
        context,
        resolvedStatus: resolvedStatus,
        detail: detail,
      ),
      child: cardContent,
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

  Widget _buildScrollToBottomOrb({
    required PolyglotSurfaceTheme surface,
    required double bottomClearance,
  }) => Positioned(
    right: 14,
    bottom: bottomClearance + 4,
    child: ValueListenableBuilder<bool>(
      valueListenable: _atBottomNotifier,
      builder: (context, atBottom, _) => atBottom
          ? const SizedBox.shrink()
          : Semantics(
              button: true,
              label: 'Scroll to latest message',
              child: FloatingIsland(
                key: const ValueKey<String>('chat-scroll-to-bottom-orb'),
                borderRadius: BorderRadius.circular(999),
                padding: EdgeInsets.zero,
                elevation: 8.0,
                backgroundColor: surface.cardSurface,
                borderColor: surface.hairlineBorder,
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      _atBottomNotifier.value = true;
                      _scrollToBottom();
                    },
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          Icons.arrow_downward_rounded,
                          size: 18,
                          color: surface.inkPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    ),
  );

  Widget _buildTimelineEmptyState(
    BuildContext context, {
    required RemoteSessionMirror? mirror,
    required bool isRoomMode,
    required RoomStyle roomStyle,
    required double topClearance,
    required double bottomClearance,
    required bool hasRawEntries,
    required bool showRoomFooter,
    required int mainlineCount,
    required String? latestEntryId,
  }) {
    final colors = context.colors;
    final isLoading =
        mirror == null ||
        (mirror.lastSeq == 0 && (mirror.header?.entryCount ?? 0) > 0);
    return Center(
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(24, topClearance, 24, bottomClearance),
        child: isLoading
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: isRoomMode
                          ? roomStyle.accentWarm
                          : colors.accentPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Loading transcript…',
                    style: PolyglotTypography.uiLabel(
                      isRoomMode ? roomStyle.inkMuted : colors.textMuted,
                      size: 12.5,
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    mirror.isSubscribed
                        ? (hasRawEntries
                              ? roomStyle.text(
                                  'room.filtered_empty',
                                  fallback: 'Background activity hidden.',
                                )
                              : (isRoomMode
                                    ? roomStyle.text(
                                        'room.empty_prompt',
                                        fallback: 'Begin a quiet conversation.',
                                      )
                                    : 'Tap the top dial for model, effort, or permissions and start typing.'))
                        : 'Subscribing to remote session…',
                    textAlign: TextAlign.center,
                    style: PolyglotTypography.body(
                      isRoomMode ? roomStyle.inkMuted : colors.textMuted,
                      size: 14,
                    ),
                  ),
                  if (showRoomFooter)
                    RoomFooterMark(
                      roomStyle: roomStyle,
                      activityPulseCount: mainlineCount,
                      lastEntryId: latestEntryId,
                    ),
                ],
              ),
      ),
    );
  }
}
