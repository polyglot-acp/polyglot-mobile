part of 'chat_screen.dart';

/// Memoized timeline viewport builder and scroll anchoring for [_ChatScreenState].
extension _ChatScreenRoomPeek on _ChatScreenState {
  static const String _kLoadEarlierStableId = 'timeline-load-earlier-button';

  String? _timelineStableIdAtReverseIndex(int reverseIndex) {
    final len = _cachedTimelineItems.length;
    if (reverseIndex == len) return _kLoadEarlierStableId;
    if (reverseIndex < 0 || reverseIndex > len) return null;
    return _cachedTimelineItems[len - 1 - reverseIndex].stableId;
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    _composer.closeAttachConstellationImmediate();
    // ListView is reverse: true, so offset 0 is the latest message at bottom.
    final nearBottom = _scrollController.offset < 72;
    if (nearBottom != _atBottomNotifier.value) {
      _atBottomNotifier.value = nearBottom;
    }
  }

  void _scrollToBottom({bool animated = true}) {
    _scrollController.resetAnchor(suppressExpandedAnchor: true);
    if (!_scrollController.hasClients) return;
    if (animated) {
      unawaited(
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _scrollController.jumpTo(0);
    }
  }

  AnchoredReverseScrollController _createAnchoredScrollController() {
    return AnchoredReverseScrollController(
      reverseIndexToStableId: _timelineStableIdAtReverseIndex,
      isLastReverseIndex: (reverseIndex) {
        final hasLoadMore =
            widget.controller
                .mirrorFor(widget.nodeId, widget.sessionId)
                ?.hasMoreBefore ??
            false;
        final lastIdx = _cachedTimelineItems.length + (hasLoadMore ? 0 : -1);
        return reverseIndex == lastIdx;
      },
      oldestStableId: () => _cachedTimelineItems.isEmpty
          ? null
          : _cachedTimelineItems.first.stableId,
      shouldLockForExpandedCard: () =>
          _expansionController.hasExplicitlyExpandedCard,
      preferredExpandedAnchorId: () =>
          _expansionController.lastUserExpandedAnchorId,
      onAnchorPixelsCorrected: _onScroll,
    );
  }

  Widget _buildTimelineViewport(
    BuildContext context, {
    required RemoteSessionMirror? mirror,
    required PdaRemoteSessionCatalogOverlay? catalogOverlay,
    required Map<String, List<PdaSideBranch>> groupedBranches,
    required Map<String, List<HubRemoteTranscriptEntry>> branchEntriesById,
    required List<HubRemoteTranscriptEntry> rawMainlineEntries,
    required List<HubRemoteTranscriptEntry> mainlineEntries,
    required List<ChatTimelineItem> timelineItems,
    required IncrementalTimelineBuildResult timelineResult,
    required Set<String> pendingApprovalToolCallIds,
    required Set<String> pendingApprovalNames,
    required PdaSideBranch? replyBranch,
    required bool isRoomMode,
    required bool showChainOfThought,
    required bool showRoomFooter,
    required bool hasLoadMore,
    required RoomStyle roomStyle,
    required PolyglotSurfaceTheme surface,
    required String title,
    required String? fallbackSpeakerLabel,
    required double topClearance,
    required double bottomClearance,
    required String? latestEntryId,
  }) {
    if (timelineItems.isEmpty) {
      return ChatTimelineEmptyState(
        mirror: mirror,
        subscribeError: catalogOverlay?.subscribeError,
        isRoomMode: isRoomMode,
        roomStyle: roomStyle,
        topClearance: topClearance,
        bottomClearance: bottomClearance,
        hasRawEntries: rawMainlineEntries.isNotEmpty,
        showRoomFooter: showRoomFooter,
        mainlineCount: mainlineEntries.length,
        latestEntryId: latestEntryId,
        onRetrySubscribe: () => unawaited(
          widget.controller.forceResyncSession(
            widget.nodeId,
            widget.sessionId,
          ),
        ),
      );
    }
    final isRemoteNode = !widget.controller.isLocalNode(widget.nodeId);
    final remoteMediaContext = isRemoteNode
        ? PdaRemoteMediaContext(
            nodeId: widget.nodeId,
            workspacePath: mirror?.header?.workspacePath,
            cache: widget.controller.remoteMediaCache,
          )
        : null;
    return ChatTimelineExpansionScope(
      controller: _expansionController,
      child: NotificationListener<ScrollNotification>(
        onNotification: _roomWhisperPeek.handleScrollNotification,
        child: _wrapScrollLockableList(
          alwaysScrollable: showRoomFooter,
          (scrollPhysics) => ListView.custom(
            controller: _scrollController,
            physics: scrollPhysics,
            reverse: true,
            padding: EdgeInsets.fromLTRB(
              14,
              topClearance,
              14,
              bottomClearance,
            ),
            childrenDelegate: SliverChildBuilderDelegate(
              (context, reverseIndex) {
                if (hasLoadMore && reverseIndex == timelineItems.length) {
                  return KeyedSubtree(
                    key: const ValueKey<String>(_kLoadEarlierStableId),
                    child: ChatLoadEarlierButton(
                      mirror: mirror!,
                      onLoadEarlier: () => unawaited(
                        widget.controller.loadOlderEntries(
                          widget.nodeId,
                          widget.sessionId,
                        ),
                      ),
                    ),
                  );
                }
                final item =
                    timelineItems[timelineItems.length - 1 - reverseIndex];
                final child = switch (item) {
                  ChatEntryTimelineItem(:final row) => () {
                    if (isChildCompletionTranscriptEntryType(row.entry.type)) {
                      final persisted = widget.controller.entryChildCompletion(
                        widget.nodeId,
                        widget.sessionId,
                        row.entry.id,
                      );
                      final notice =
                          persisted?.toNotice(
                            parentSessionId: widget.sessionId,
                            parentNodeId: widget.nodeId,
                          ) ??
                          PdaChildCompletionNotice(
                            parentNodeId: widget.nodeId,
                            parentSessionId: widget.sessionId,
                            childSessionId: '',
                            childTitle:
                                (row.entry.title?.trim().isNotEmpty ?? false)
                                ? row.entry.title!.trim()
                                : row.entry.id,
                            sourceNodeId: '',
                            sourceSessionId: '',
                            status:
                                PdaChildCompletionNotice.validStatuses.contains(
                                  (row.entry.status ?? '').trim().toLowerCase(),
                                )
                                ? row.entry.status!.trim().toLowerCase()
                                : 'completed',
                            summary: row.entry.text.trim(),
                            error: row.entry.error?.trim(),
                            completedAt: row.entry.timestamp.toUtc(),
                            notifyParentOnComplete: true,
                            entryId: row.entry.id,
                          );
                      return ChildCompletionPortalChip(
                        key: ValueKey<String>(
                          'child-completion-entry-${row.entry.id}',
                        ),
                        notice: notice,
                        controller: widget.controller,
                        currentNodeId: widget.nodeId,
                        currentSessionId: widget.sessionId,
                      );
                    }
                    final entryAttachments = widget.controller.entryAttachments(
                      widget.nodeId,
                      widget.sessionId,
                      row.entry.id,
                    );
                    return _buildPeelableTranscriptCard(
                      entry: row.entry,
                      showSpeakerHeader: row.showSpeakerHeader,
                      fallbackSpeakerLabel: fallbackSpeakerLabel,
                      sessionTitle: title,
                      attachments: entryAttachments,
                      isRoomMode: isRoomMode,
                      roomStyle: roomStyle,
                      surface: surface,
                      catalogOverlay: catalogOverlay,
                    );
                  }(),
                  ChatActivityGroupTimelineItem(
                    :final entries,
                    :final showSpeakerHeader,
                  ) =>
                    ListenableBuilder(
                      listenable: _expansionController,
                      builder: (context, _) {
                        final anchorId = entries.first.id;
                        return ActivityStepGroupCard(
                          key: ValueKey<String>('activity-group-$anchorId'),
                          entries: entries,
                          showSpeakerHeader: showSpeakerHeader,
                          fallbackSpeakerLabel: fallbackSpeakerLabel,
                          onTapLink: (url, _) =>
                              unawaited(openChatExternalUrl(context, url)),
                          isExpanded: _expansionController.isGroupExpanded(
                            anchorId,
                            entries,
                          ),
                          onExpandedChanged: (expanded) {
                            _expansionController.setGroupExpanded(
                              anchorId,
                              expanded,
                            );
                          },
                          isStepExpanded: _expansionController.isStepExpanded,
                          onStepExpandedChanged: (entry, expanded) {
                            _expansionController.setStepExpanded(
                              entry,
                              expanded,
                              owningGroupAnchorId: anchorId,
                            );
                          },
                          onThoughtEngaged: (entry) {
                            _expansionController.pinThoughtOnEngagement(
                              entry.id,
                              owningGroupAnchorId: anchorId,
                            );
                          },
                          isRemoteSession: isRemoteNode,
                          catalogOverlay: catalogOverlay,
                          remoteMediaContext: remoteMediaContext,
                          onRequestEntryDetail: isRemoteNode
                              ? (entry) => unawaited(
                                  widget.controller.requestEntryDetail(
                                    nodeId: widget.nodeId,
                                    sessionId: widget.sessionId,
                                    entryId: entry.id,
                                  ),
                                )
                              : null,
                          onCollapseEntryDetail: isRemoteNode
                              ? (entry) => widget.controller.collapseEntryDetail(
                                  nodeId: widget.nodeId,
                                  sessionId: widget.sessionId,
                                  entryId: entry.id,
                                )
                              : null,
                          onRetryEntryDetail: isRemoteNode
                              ? (entry) => unawaited(
                                  widget.controller.requestEntryDetail(
                                    nodeId: widget.nodeId,
                                    sessionId: widget.sessionId,
                                    entryId: entry.id,
                                    forceRetry: true,
                                  ),
                                )
                              : null,
                        );
                      },
                    ),
                  ChatRoomActionGroupTimelineItem(:final entries) =>
                    RoomActionStatusPill(
                      key: ValueKey<String>(
                        'room-action-group-${entries.first.id}',
                      ),
                      entries: entries,
                      roomStyle: roomStyle,
                      catalogOverlay: catalogOverlay,
                      pendingApprovalToolCallIds: pendingApprovalToolCallIds,
                      pendingApprovalNames: pendingApprovalNames,
                    ),
                  ChatBranchStripTimelineItem(
                    :final anchorEntryId,
                    :final branches,
                    :final isOrphan,
                  ) =>
                    InlineAnchorBranchStrip(
                      key: ValueKey<String>(
                        'branch-strip-host-${anchorEntryId.isEmpty ? 'orphan' : anchorEntryId}',
                      ),
                      anchorEntryId: anchorEntryId,
                      branches: groupedBranches[anchorEntryId] ?? branches,
                      branchEntriesById: branchEntriesById,
                      replyTargetBranchId: replyBranch?.branchId,
                      busy: _composer.branchActionInFlight,
                      isOrphan: isOrphan,
                      showChainOfThought: showChainOfThought,
                      liveListenable: _chatListenable,
                      liveBranchResolver: (branchId) {
                        for (final b in widget.controller.sideBranchesFor(
                          widget.nodeId,
                          widget.sessionId,
                        )) {
                          if (b.branchId == branchId) return b;
                        }
                        return null;
                      },
                      liveEntriesResolver: (branchId) => widget.controller
                          .branchEntriesFor(
                            widget.nodeId,
                            widget.sessionId,
                            branchId,
                          ),
                      attachmentsForEntry: (entryId) => widget.controller
                          .entryAttachments(
                            widget.nodeId,
                            widget.sessionId,
                            entryId,
                          ),
                      remoteMediaContext:
                          widget.controller.isLocalNode(widget.nodeId)
                          ? null
                          : PdaRemoteMediaContext(
                              nodeId: widget.nodeId,
                              workspacePath: widget.controller
                                  .mirrorFor(widget.nodeId, widget.sessionId)
                                  ?.header
                                  ?.workspacePath,
                              cache: widget.controller.remoteMediaCache,
                            ),
                      onToggleReplyTarget: _composer.toggleReplyBranch,
                      onLandBranch: (b) =>
                          unawaited(_composer.handleLandBranch(b)),
                      onPruneBranch: (b) =>
                          unawaited(_composer.handlePruneBranch(b)),
                      onCancelBranch: (b) =>
                          unawaited(_composer.handleCancelBranch(b)),
                      onTapLink: (url, _) =>
                          unawaited(openChatExternalUrl(context, url)),
                    ),
                  ChatChildCompletionTimelineItem(:final notice) =>
                    ChildCompletionPortalChip(
                      key: ValueKey<String>(
                        'child-completion-live-${notice.dedupKey}',
                      ),
                      notice: notice,
                      controller: widget.controller,
                      currentNodeId: widget.nodeId,
                      currentSessionId: widget.sessionId,
                    ),
                };
                return KeyedSubtree(
                  key: ValueKey<String>(item.stableId),
                  child: child,
                );
              },
              childCount: timelineItems.length + (hasLoadMore ? 1 : 0),
              findChildIndexCallback: (Key key) {
                if (key is! ValueKey<String>) return null;
                final id = key.value;
                if (hasLoadMore && id == _kLoadEarlierStableId) {
                  return timelineItems.length;
                }
                return timelineResult.reverseIndexForStableId(id);
              },
            ),
          ),
        ),
      ),
    );
  }
}
