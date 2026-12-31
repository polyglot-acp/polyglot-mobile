part of 'chat_screen.dart';

/// Active-chat Room Mode bottom overscroll whisper peek (`RoomFooterMark`) and
/// memoized timeline viewport builder for [_ChatScreenState].
extension _ChatScreenRoomPeek on _ChatScreenState {
  static const double _kRoomWhisperPeekStartPx = 20.0;
  static const double _kRoomWhisperPeekFullPx = 72.0;

  void _resetRoomWhisperPeek({required bool immediate}) {
    final seq = ++_roomWhisperRetractSeq;
    _roomWhisperOverscrollPx = 0.0;
    _roomWhisperHapticFired = false;
    final current = _roomWhisperPeekNotifier.value;
    final inBuildPhase =
        SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle;
    if (current <= 0.005) {
      _roomWhisperRetractController.stop();
      if (current != 0.0) {
        if (inBuildPhase) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || seq != _roomWhisperRetractSeq) return;
            _roomWhisperRetractController.value = 0.0;
            _roomWhisperPeekNotifier.value = 0.0;
          });
        } else {
          _roomWhisperRetractController.value = 0.0;
          _roomWhisperPeekNotifier.value = 0.0;
        }
      }
      return;
    }
    if (immediate || !mounted || MediaQuery.disableAnimationsOf(context)) {
      _roomWhisperRetractController.stop();
      if (inBuildPhase) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || seq != _roomWhisperRetractSeq) return;
          _roomWhisperRetractController.value = 0.0;
          _roomWhisperPeekNotifier.value = 0.0;
        });
      } else {
        _roomWhisperRetractController.value = 0.0;
        _roomWhisperPeekNotifier.value = 0.0;
      }
      return;
    }
    _roomWhisperRetractController.stop();
    _roomWhisperRetractController.value = current;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: current,
      end: 0.0,
      velocity: -1.6,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _roomWhisperRetractController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _roomWhisperRetractSeq) return;
        _roomWhisperRetractController.value = 0.0;
        _roomWhisperPeekNotifier.value = 0.0;
      }),
    );
  }

  void _updateRoomWhisperFromOverscrollPx(double nextPx) {
    final clampedPx = nextPx.clamp(0.0, 96.0);
    _roomWhisperOverscrollPx = clampedPx;
    final progress =
        ((clampedPx - _kRoomWhisperPeekStartPx) /
                (_kRoomWhisperPeekFullPx - _kRoomWhisperPeekStartPx))
            .clamp(0.0, 1.0);
    if (progress != _roomWhisperPeekNotifier.value) {
      _roomWhisperPeekNotifier.value = progress;
    }
    if (progress >= 0.85 && !_roomWhisperHapticFired) {
      _roomWhisperHapticFired = true;
      unawaited(HapticFeedback.selectionClick());
    } else if (progress < 0.40 && _roomWhisperHapticFired) {
      _roomWhisperHapticFired = false;
    }
  }

  bool _handleTimelineScrollNotification(ScrollNotification notification) {
    if (!_roomWhisperPeekEnabled ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      if (_roomWhisperRetractController.isAnimating) {
        _roomWhisperRetractSeq++;
        _roomWhisperRetractController.stop();
        final current = _roomWhisperPeekNotifier.value;
        if (current > 0.0) {
          _roomWhisperOverscrollPx =
              _kRoomWhisperPeekStartPx +
              current * (_kRoomWhisperPeekFullPx - _kRoomWhisperPeekStartPx);
        }
      }
      return false;
    }
    if (notification is OverscrollNotification) {
      if (notification.dragDetails == null) return false;
      if (notification.overscroll < 0.0) {
        _updateRoomWhisperFromOverscrollPx(
          _roomWhisperOverscrollPx + (-notification.overscroll),
        );
      } else if (notification.overscroll > 0.0 &&
          _roomWhisperOverscrollPx > 0.0) {
        _updateRoomWhisperFromOverscrollPx(
          _roomWhisperOverscrollPx - notification.overscroll,
        );
      }
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      if (notification.metrics.pixels < 0.0) {
        _updateRoomWhisperFromOverscrollPx(-notification.metrics.pixels);
      } else if (notification.metrics.pixels > 0.0 &&
          (_roomWhisperOverscrollPx > 0.0 ||
              _roomWhisperPeekNotifier.value > 0.0)) {
        _resetRoomWhisperPeek(immediate: true);
      }
      return false;
    }
    if (notification is ScrollEndNotification) {
      _resetRoomWhisperPeek(immediate: false);
    }
    return false;
  }

  Widget _buildRoomWhisperPeekBand({
    required RoomStyle roomStyle,
    required int mainlineCount,
    required String? latestEntryId,
    required double dockHeight,
  }) {
    return Positioned(
      left: 16.0,
      right: 16.0,
      bottom: dockHeight + 6.0,
      child: IgnorePointer(
        child: ValueListenableBuilder<double>(
          valueListenable: _roomWhisperPeekNotifier,
          builder: (context, progress, _) {
            if (progress <= 0.005) {
              return const SizedBox.shrink();
            }
            final eased = Curves.easeOutCubic.transform(
              progress.clamp(0.0, 1.0),
            );
            return Opacity(
              key: const ValueKey<String>('room-whisper-peek-band'),
              opacity: eased,
              child: Transform.translate(
                offset: Offset(0.0, (1.0 - eased) * 24.0),
                child: Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: roomStyle.cardBg.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(
                        SkyIslandTokens.radiusRoomRest,
                      ),
                      border: Border.all(
                        color: roomStyle.hairlineColor,
                        width: SkyIslandTokens.lightGlassHairlineWidth,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18.0,
                        vertical: SkyIslandTokens.spaceSm,
                      ),
                      child: RoomFooterMark(
                        roomStyle: roomStyle,
                        activityPulseCount: mainlineCount,
                        lastEntryId: latestEntryId,
                        enableIdlePerk: false,
                        twitchOnMount: true,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  static const String _kLoadEarlierStableId = 'timeline-load-earlier-button';

  String? _timelineStableIdAtReverseIndex(int reverseIndex) {
    final len = _cachedTimelineItems.length;
    if (reverseIndex == len) return _kLoadEarlierStableId;
    if (reverseIndex < 0 || reverseIndex > len) return null;
    return _cachedTimelineItems[len - 1 - reverseIndex].stableId;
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
    required List<_ChatTimelineItem> timelineItems,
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
      return _buildTimelineEmptyState(
        context,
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
        onNotification: _handleTimelineScrollNotification,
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
                    child: _buildLoadEarlierButton(context, mirror!),
                  );
                }
                final item =
                    timelineItems[timelineItems.length - 1 - reverseIndex];
                final child = switch (item) {
                  _EntryTimelineItem(:final row) => () {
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
                  _ActivityGroupTimelineItem(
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
                              unawaited(_openExternalUrl(url)),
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
                  _RoomActionGroupTimelineItem(:final entries) =>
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
                  _BranchStripTimelineItem(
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
                      busy: _branchActionInFlight,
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
                      onToggleReplyTarget: (branch) {
                        _updateState(() {
                          _replyBranchId = branch?.branchId;
                          if (branch != null) {
                            _armedFanout = null;
                          }
                        });
                        if (branch != null) {
                          _composerFocusNode.requestFocus();
                        }
                      },
                      onLandBranch: (b) => unawaited(_handleLandBranch(b)),
                      onPruneBranch: (b) => unawaited(_handlePruneBranch(b)),
                      onCancelBranch: (b) => unawaited(_handleCancelBranch(b)),
                      onTapLink: (url, _) => unawaited(_openExternalUrl(url)),
                    ),
                  _ChildCompletionTimelineItem(:final notice) =>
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
