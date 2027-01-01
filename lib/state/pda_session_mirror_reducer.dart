part of 'pda_session_mirror.dart';

final class _DeltaLoopState {
  _DeltaLoopState({
    required this.header,
    required this.configOptions,
    required this.runtimeState,
  });

  HubRemoteSession? header;
  List<HubRemoteConfigOption> configOptions;
  PdaSessionRuntimeState runtimeState;
  bool rebuildBranchIndexOnExit = false;
  int appendedNewEntries = 0;
}

extension _PdaSessionMirrorReducer on PdaSessionMirrorStore {
  static const Set<String> _kForbiddenRemotePatchFields = <String>{
    'rawInput',
    'rawOutput',
    'content',
    'output',
    'text',
    'stdout',
    'stderr',
    'diffs',
  };

  static ({
    List<Map<String, Object?>> windowEntries,
    int tailStart,
    bool hasMoreBefore,
    CatalogPageCursor? nextBeforeCursor,
    int totalEntryCount,
  })
  _selectLocalTailWindow(
    List<Map<String, Object?>> allEntries,
    List<PdaSideBranch> sideBranches, {
    required int pageSize,
  }) {
    final total = allEntries.length;
    if (pageSize <= 0 || total <= pageSize) {
      return (
        windowEntries: allEntries,
        tailStart: 0,
        hasMoreBefore: false,
        nextBeforeCursor: null,
        totalEntryCount: total,
      );
    }

    final tailStart = total - pageSize;
    final activeBranchIds = <String>{
      for (final b in sideBranches)
        if (b.isActive && b.branchId.trim().isNotEmpty) b.branchId.trim(),
    };
    final window = <Map<String, Object?>>[];
    if (activeBranchIds.isNotEmpty) {
      for (var i = 0; i < tailStart; i++) {
        final raw = allEntries[i];
        final bid = normalizeBranchId(raw['branchId'] as String?);
        if (bid != null && activeBranchIds.contains(bid)) {
          window.add(raw);
        }
      }
    }
    window.addAll(allEntries.sublist(tailStart));
    return (
      windowEntries: window,
      tailStart: tailStart,
      hasMoreBefore: tailStart > 0,
      nextBeforeCursor: tailStart > 0
          ? CatalogPageCursor(entrySeq: tailStart)
          : null,
      totalEntryCount: total,
    );
  }

  /// Applies an authoritative `session.snapshot` envelope.
  ///
  /// Returns `true` only when the snapshot passed validation and was applied.
  bool _applySessionSnapshot(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final nodeId = (env.nodeId ?? (headerMap['nodeId'] as String?) ?? '').trim();
    final sessionId =
        ((headerMap['id'] as String?) ??
                (env.payload['sessionId'] as String?) ??
                '')
            .trim();
    if (nodeId.isEmpty || sessionId.isEmpty) return false;

    if (!_isLocalEngineNode(nodeId)) {
      return _applyRemoteCatalogSnapshot(
        env,
        resolvedNodeId: nodeId,
        resolvedSessionId: sessionId,
      );
    }

    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : (existing?.header ?? findKnownSessionHeader?.call(nodeId, sessionId));

    final parsedSideBranches = PdaSideBranch.listFromJson(
      env.payload['sideBranches'],
    );

    final rawEntries = env.payload['entries'];
    final allRawEntryMaps = <Map<String, Object?>>[];
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is! Map) continue;
        allRawEntryMaps.add(raw.map((k, v) => MapEntry(k.toString(), v)));
      }
    }

    final bool payloadSpecifiesPagination =
        env.payload.containsKey('hasMoreBefore') ||
        env.payload.containsKey('nextBeforeCursor');
    final int effectivePageSize = math.max(
      localInitialSnapshotPageSize,
      existing?.entries.length ?? 0,
    );
    final bool applyLocalWindow =
        !payloadSpecifiesPagination &&
        localInitialSnapshotPageSize > 0 &&
        allRawEntryMaps.length > effectivePageSize;

    final List<Map<String, Object?>> selectedRawEntries;
    final bool hasMoreBefore;
    final CatalogPageCursor? nextBeforeCursor;
    final int totalEntryCount;
    if (applyLocalWindow) {
      final sliced = _selectLocalTailWindow(
        allRawEntryMaps,
        parsedSideBranches,
        pageSize: effectivePageSize,
      );
      selectedRawEntries = sliced.windowEntries;
      hasMoreBefore = sliced.hasMoreBefore;
      nextBeforeCursor = sliced.nextBeforeCursor;
      totalEntryCount = sliced.totalEntryCount;
    } else {
      selectedRawEntries = allRawEntryMaps;
      hasMoreBefore = env.payload['hasMoreBefore'] == true;
      final rawCursor = env.payload['nextBeforeCursor'];
      CatalogPageCursor? parsedCursor;
      if (rawCursor is Map) {
        try {
          parsedCursor = CatalogPageCursor.fromJson(
            rawCursor.map((k, v) => MapEntry(k.toString(), v)),
          );
        } on FormatException {
          parsedCursor = null;
        }
      }
      nextBeforeCursor = parsedCursor;
      totalEntryCount = env.payload['totalEntryCount'] is num
          ? (env.payload['totalEntryCount']! as num).toInt()
          : selectedRawEntries.length;
    }

    final entries = <HubRemoteTranscriptEntry>[];
    final snapshotChildCompletions = <String, PdaChildCompletionEntry>{};
    for (final map in selectedRawEntries) {
      final parsed = parseNormalizedTranscriptEntry(map);
      entries.add(parsed);
      _recordEntryAttachments(key, parsed.id, map['attachments']);
      if (map['type'] == 'child_completion' && parsed.id.isNotEmpty) {
        final cc = PdaChildCompletionEntry.tryFromJson(map);
        if (cc != null) {
          snapshotChildCompletions[parsed.id] = cc;
        }
      }
    }
    _replaceEntryChildCompletions(key, snapshotChildCompletions);

    final providerChanged =
        header != null &&
        existing?.header != null &&
        header.agentId.isNotEmpty &&
        header.agentId != existing!.header!.agentId;

    final rawConfigOptions = env.payload['configOptions'];
    final configOptions = rawConfigOptions is List
        ? rawConfigOptions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteConfigOption.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : (providerChanged
              ? const <HubRemoteConfigOption>[]
              : (existing?.configOptions ?? const <HubRemoteConfigOption>[]));

    final seq = env.payload['seq'] is num
        ? (env.payload['seq']! as num).toInt()
        : (existing?.lastSeq ?? 0);
    _trackerFor(key).applySnapshot(seq);
    _resyncRequestedAt.remove(key);

    List<HubRemoteApprovalRequest>? parsedApprovals;
    if (env.payload.containsKey('pendingApprovals') ||
        env.payload.containsKey('pendingApproval')) {
      final collected = <HubRemoteApprovalRequest>[];
      final seenIds = <String>{};
      void ingest(Object? raw) {
        if (raw is! Map) return;
        final map = raw.map((k, v) => MapEntry(k.toString(), v));
        final parsed = HubRemoteApprovalRequest.fromJson(
          map,
          fallbackNodeId: nodeId,
        );
        if (parsed.approvalId.isEmpty || !seenIds.add(parsed.approvalId)) {
          return;
        }
        collected.add(
          parsed.sessionId.isNotEmpty
              ? parsed
              : HubRemoteApprovalRequest(
                  approvalId: parsed.approvalId,
                  nodeId: parsed.nodeId.isNotEmpty ? parsed.nodeId : nodeId,
                  sessionId: sessionId,
                  kind: parsed.kind,
                  receivedAt: parsed.receivedAt,
                  branchId: parsed.branchId,
                  permission: parsed.permission,
                  question: parsed.question,
                ),
        );
      }

      ingest(env.payload['pendingApproval']);
      final rawList = env.payload['pendingApprovals'];
      if (rawList is List) {
        for (final item in rawList) {
          ingest(item);
        }
      }
      parsedApprovals = List<HubRemoteApprovalRequest>.unmodifiable(collected);
    }

    final rawActivity =
        (headerMap['activityState'] as String?) ??
        (env.payload['activityState'] as String?) ??
        (header?.status == 'error' ? 'error' : 'idle');
    final queuedPrompts = PdaSessionMirrorStore._parseQueuedPrompts(
      env.payload['queuedPrompts'],
    );
    final steerBuffered = PdaSessionMirrorStore._parseQueuedPrompts(
      env.payload['steerBuffer'] ?? env.payload['bufferedPrompts'],
    );
    final isQueuePaused = env.payload['isQueuePaused'] == true;
    final queuePauseReason = env.payload['queuePauseReason'] as String?;
    final steerPhase = (env.payload['steerPhase'] as String?) ?? 'idle';
    final snapshotDetail = env.payload['detail'] as String?;
    final snapshotStopReason =
        (headerMap['lastStopReason'] as String?) ??
        (env.payload['lastStopReason'] as String?);

    final parsedPlan =
        StreamingDeltaCoalescer.parsePlanSteps(env.payload['plan']) ??
        (_runtimeStates[key]?.plan ?? const <Map<String, Object?>>[]);
    // Authoritative `session.snapshot` omits empty `sideBranches` and
    // `backgroundTasks` arrays (`#[serde(skip_serializing_if = "Vec::is_empty")]`),
    // so absence MUST reset to empty rather than retaining stale running items.
    final prevRt = _runtimeStates[key];
    final prevCompletions =
        prevRt?.childCompletions ?? const <PdaChildCompletionNotice>[];
    final rawSubagents = _parseSubagentsList(env.payload['subagents']);
    final parsedBackgroundTasks =
        _PdaSessionMirrorBackground.reconcileBackgroundTasksWithCompletions(
          PdaBackgroundTask.listFromJson(env.payload['backgroundTasks']),
          prevCompletions,
        );
    final parsedCommands = env.payload.containsKey('availableCommands')
        ? PdaSessionMirrorStore._parseCommands(env.payload['availableCommands'])
        : (providerChanged
              ? const <HubRemoteCommandSummary>[]
              : (_runtimeStates[key]?.availableCommands ??
                    const <HubRemoteCommandSummary>[]));

    final normalizedHeaderStatus =
        header?.status.trim().toLowerCase() ?? '';
    final isFailedTerminalSnapshot =
        normalizedHeaderStatus == 'error' ||
        normalizedHeaderStatus == 'cancelled' ||
        normalizedHeaderStatus == 'canceled';
    if (isFailedTerminalSnapshot) {
      settleOpenTranscriptEntries(
        entries,
        mode: EntrySettleMode.failed,
        excludedToolCallIds:
            PdaSessionRuntimeState.collectRunningBackgroundToolCallIds(
              parsedBackgroundTasks,
            ),
      );
    }
    final snapshotCompacting =
        !isFailedTerminalSnapshot &&
        (isUsageCompactionInProgress(env.payload['usage']) ||
            entries.any(isMainlineCompactionEntryActive));
    final effectiveActivity = isFailedTerminalSnapshot
        ? (normalizedHeaderStatus == 'error' ? 'error' : 'idle')
        : (rawActivity.isNotEmpty ? rawActivity : 'idle');
    final effectiveSteerPhase = isFailedTerminalSnapshot
        ? 'idle'
        : (steerPhase.isNotEmpty ? steerPhase : 'idle');
    final effectiveSteerBuffered = isFailedTerminalSnapshot
        ? const <PdaQueuedPrompt>[]
        : steerBuffered;

    final parsedSubagents = isFailedTerminalSnapshot
        ? _settleRunningSubagents(rawSubagents, SubagentStatus.failed)
        : rawSubagents;

    _runtimeStates[key] = PdaSessionRuntimeState(
      activityState: effectiveActivity,
      detail: snapshotDetail,
      lastStopReason: snapshotStopReason,
      queuedPrompts: queuedPrompts,
      isQueuePaused: isQueuePaused,
      queuePauseReason: isQueuePaused ? queuePauseReason : null,
      steerPhase: effectiveSteerPhase,
      steerBufferedPrompts: effectiveSteerBuffered,
      plan: List<Map<String, Object?>>.unmodifiable(parsedPlan),
      sideBranches: parsedSideBranches,
      subagents: parsedSubagents,
      backgroundTasks: parsedBackgroundTasks,
      childCompletions: prevCompletions,
      childCompletionPulseEpoch: prevRt?.childCompletionPulseEpoch ?? 0,
      availableCommands: parsedCommands,
      compactionInProgress: snapshotCompacting,
    );

    final unmodifiableEntries =
        List<HubRemoteTranscriptEntry>.unmodifiable(entries);
    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: header,
              entries: unmodifiableEntries,
              subagents: parsedSubagents,
              configOptions: configOptions,
              pendingApprovals: parsedApprovals,
              lastSeq: seq,
              isSubscribed: true,
              hasMoreBefore: hasMoreBefore,
              nextBeforeCursor: nextBeforeCursor,
              clearNextBeforeCursor: nextBeforeCursor == null,
              totalEntryCount: totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
              clearSubscribeError: true,
            );
    _rebuildBranchIndex(key, unmodifiableEntries);
    _touchLru(key);
    PdaDiagnosticsLog.instance.debug(
      'sync',
      'Snapshot applied ($nodeId/$sessionId, seq=$seq, entries=${entries.length}/$totalEntryCount, branches=${parsedSideBranches.length})',
    );
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
    return true;
  }

  /// Materializes a paginated initial tail window for a cold (un-hydrated)
  /// local session directly from [LocalSessionRecord] without hydrating
  /// `libacpd_ffi.so`.
  void _applyColdLocalRecord({
    required String nodeId,
    required LocalSessionRecord record,
    HubRemoteSession? header,
  }) {
    final sessionId = record.sessionId.trim();
    if (nodeId.trim().isEmpty || sessionId.isEmpty) return;
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];

    final settledBranches = PdaSideBranch.listFromJson(record.sideBranches)
        .map((b) => b.isRunning ? b.copyWith(turnStatus: 'idle') : b)
        .toList(growable: false);
    final settledSubagents = _settleRunningSubagents(
      _parseSubagentsList(record.subagents),
      SubagentStatus.cancelled,
    );

    final effectivePageSize = math.max(
      localInitialSnapshotPageSize,
      existing?.entries.length ?? 0,
    );
    final sliced = _selectLocalTailWindow(
      record.entries,
      settledBranches,
      pageSize: effectivePageSize,
    );

    final entries = <HubRemoteTranscriptEntry>[];
    final snapshotChildCompletions = <String, PdaChildCompletionEntry>{};
    for (final raw in sliced.windowEntries) {
      final parsed = settleTranscriptEntry(
        parseNormalizedTranscriptEntry(raw),
        mode: EntrySettleMode.coldRestore,
      );
      entries.add(parsed);
      _recordEntryAttachments(key, parsed.id, raw['attachments']);
      if (raw['type'] == 'child_completion' && parsed.id.isNotEmpty) {
        final cc = PdaChildCompletionEntry.tryFromJson(raw);
        if (cc != null) {
          snapshotChildCompletions[parsed.id] = cc;
        }
      }
    }
    _replaceEntryChildCompletions(key, snapshotChildCompletions);

    final configOptions = List<HubRemoteConfigOption>.unmodifiable(
      record.configOptions.map(HubRemoteConfigOption.fromJson),
    );
    final queuedPrompts = PdaSessionMirrorStore._parseQueuedPrompts(
      record.queuedPrompts,
    );
    final isQueuePaused = queuedPrompts.isNotEmpty || record.isQueuePaused;
    final cleanPauseReason = record.queuePauseReason?.trim();
    final queuePauseReason = isQueuePaused
        ? ((cleanPauseReason != null && cleanPauseReason.isNotEmpty)
              ? cleanPauseReason
              : (queuedPrompts.isNotEmpty ? 'restored' : null))
        : null;
    final parsedPlan =
        StreamingDeltaCoalescer.parsePlanSteps(record.plan) ??
        const <Map<String, Object?>>[];
    final parsedCommands = PdaSessionMirrorStore._parseCommands(
      record.availableCommands,
    );

    final resolvedHeader =
        header ??
        existing?.header ??
        findKnownSessionHeader?.call(nodeId, sessionId) ??
        HubRemoteSession(
          id: sessionId,
          nodeId: nodeId,
          title: record.effectiveTitle.trim().isNotEmpty
              ? record.effectiveTitle.trim()
              : 'Session',
          agentId: record.agentId,
          status: 'idle',
          workspacePath: record.workspacePath,
          projectId: record.projectId,
          pinned: record.pinned,
          entryCount: record.entries.length,
          queuedPromptCount: queuedPrompts.length,
          activeBranchCount: settledBranches.where((b) => b.isActive).length,
          updatedAt: record.hasAuthoritativeTimestamp
              ? record.sortTimestamp()
              : null,
        );

    _trackerFor(key).applySnapshot(record.seq);
    _resyncRequestedAt.remove(key);

    final prevRt = _runtimeStates[key];
    _runtimeStates[key] = PdaSessionRuntimeState(
      activityState: 'idle',
      queuedPrompts: queuedPrompts,
      isQueuePaused: isQueuePaused,
      queuePauseReason: queuePauseReason,
      steerPhase: 'idle',
      steerBufferedPrompts: const <PdaQueuedPrompt>[],
      plan: List<Map<String, Object?>>.unmodifiable(parsedPlan),
      sideBranches: List<PdaSideBranch>.unmodifiable(settledBranches),
      subagents: settledSubagents,
      backgroundTasks: const <PdaBackgroundTask>[],
      childCompletions:
          prevRt?.childCompletions ?? const <PdaChildCompletionNotice>[],
      childCompletionPulseEpoch: prevRt?.childCompletionPulseEpoch ?? 0,
      availableCommands: parsedCommands,
      compactionInProgress: false,
    );

    final unmodifiableEntries =
        List<HubRemoteTranscriptEntry>.unmodifiable(entries);
    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: resolvedHeader,
              entries: unmodifiableEntries,
              subagents: settledSubagents,
              configOptions: configOptions,
              pendingApprovals: const <HubRemoteApprovalRequest>[],
              lastSeq: record.seq,
              isSubscribed: true,
              hasMoreBefore: sliced.hasMoreBefore,
              nextBeforeCursor: sliced.nextBeforeCursor,
              clearNextBeforeCursor: sliced.nextBeforeCursor == null,
              totalEntryCount: sliced.totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
              clearSubscribeError: true,
            );
    _rebuildBranchIndex(key, unmodifiableEntries);
    _touchLru(key);
    PdaDiagnosticsLog.instance.debug(
      'sync',
      'Cold local snapshot materialized ($nodeId/$sessionId, seq=${record.seq}, entries=${entries.length}/${sliced.totalEntryCount})',
    );
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Strict ADR 0007 catalog snapshot reducer for remote Relay Hub sessions.
  ///
  /// Zero legacy fallback: payloads missing required ADR 0007 fields or
  /// carrying forbidden legacy fields fail validation immediately and surface
  /// `subscribeError`.
  bool _applyRemoteCatalogSnapshot(
    HubEnvelope env, {
    required String resolvedNodeId,
    required String resolvedSessionId,
  }) {
    late final CatalogSessionSnapshot snap;
    try {
      snap = CatalogSessionSnapshot.fromJson(env.payload);
    } on FormatException catch (err) {
      PdaDiagnosticsLog.instance.error(
        'sync',
        'Rejected invalid remote catalog snapshot ($resolvedNodeId/$resolvedSessionId): ${err.message}',
      );
      handleSubscribeFailure(
        resolvedNodeId,
        resolvedSessionId,
        'Protocol error: invalid catalog snapshot (${err.message})',
      );
      return false;
    }

    final headerMap = snap.header;
    final nodeId = resolvedNodeId;
    final sessionId = (headerMap['id'] as String?)?.trim().isNotEmpty == true
        ? (headerMap['id']! as String).trim()
        : resolvedSessionId;
    if (nodeId.isEmpty || sessionId.isEmpty) return false;

    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final prevOverlay =
        _catalogOverlays[key] ?? const PdaRemoteSessionCatalogOverlay();
    final prevEntriesById = <String, HubRemoteTranscriptEntry>{
      if (existing != null)
        for (final e in existing.entries) e.id: e,
    };

    final header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : (existing?.header ?? findKnownSessionHeader?.call(nodeId, sessionId));
    final fallbackAgentId = header?.agentId ?? existing?.header?.agentId;

    final reassemblers = <String, TextSliceReassembler>{};
    _proseReassemblers[key] = reassemblers;

    final nextMeta = <String, PdaRemoteCatalogEntryMeta>{};
    final entries = <HubRemoteTranscriptEntry>[];
    final snapshotChildCompletions = <String, PdaChildCompletionEntry>{};

    for (final catEntry in snap.entries) {
      var projected = PdaCatalogProjection.catalogEntryToMirrorEntry(
        catEntry,
        metaOut: nextMeta,
        proseReassemblers: reassemblers,
        fallbackAgentId: fallbackAgentId,
        onAttachments: (entryId, attachments) {
          if (attachments.isEmpty) return;
          final map = _entryAttachments.putIfAbsent(
            key,
            () => <String, List<PdaEntryAttachmentSummary>>{},
          );
          map[entryId] = attachments;
        },
      );
      if (catEntry is ChildCompletionCatalogEntry && catEntry.id.isNotEmpty) {
        final cc = PdaChildCompletionEntry.tryFromJson(catEntry.toJson());
        if (cc != null) {
          snapshotChildCompletions[catEntry.id] = cc;
        }
      }

      // Preserve already-rendered detail content across snapshot resyncs so
      // expanded cards NEVER silently blank (ADR 0007 §2.4).
      final prevEntry = prevEntriesById[catEntry.id];
      final prevMeta = prevOverlay.entryMeta(catEntry.id);
      final curMeta = nextMeta[catEntry.id];
      if (prevEntry != null &&
          (prevMeta?.isDetailLoaded == true ||
              PdaCatalogProjection.hasCachedDetailBody(prevEntry))) {
        projected = PdaCatalogProjection.carryCachedDetailBody(
          projected,
          prevEntry,
        );
        if (prevMeta != null && curMeta != null) {
          final tagUnchanged =
              prevMeta.detailTag != null &&
              prevMeta.detailTag == curMeta.detailTag;
          nextMeta[catEntry.id] = curMeta.copyWith(
            isDetailLoaded: tagUnchanged ? prevMeta.isDetailLoaded : false,
            isDetailIncomplete: tagUnchanged
                ? prevMeta.isDetailIncomplete
                : true,
            isDetailStale: tagUnchanged ? prevMeta.isDetailStale : true,
            isDetailLoading: false,
            detailError: tagUnchanged ? prevMeta.detailError : null,
            clearDetailError: !tagUnchanged,
            detailTimedOut: tagUnchanged ? prevMeta.detailTimedOut : false,
            imageAssets: prevMeta.imageAssets,
          );
        }
      }

      // Also carry forward detail metadata for nested `landedTrace` items.
      if (prevEntry != null && projected.landedTrace.isNotEmpty) {
        for (final trace in projected.landedTrace) {
          final tKey = PdaRemoteSessionCatalogOverlay.metaKey(
            catEntry.id,
            traceEntryId: trace.id,
          );
          final prevTraceMeta = prevOverlay.entryMetaById[tKey];
          final curTraceMeta = nextMeta[tKey];
          if (prevTraceMeta != null &&
              curTraceMeta != null &&
              (prevTraceMeta.isDetailLoaded ||
                  PdaCatalogProjection.hasCachedDetailBody(trace))) {
            final tagUnchanged =
                prevTraceMeta.detailTag != null &&
                prevTraceMeta.detailTag == curTraceMeta.detailTag;
            nextMeta[tKey] = curTraceMeta.copyWith(
              isDetailLoaded: tagUnchanged
                  ? prevTraceMeta.isDetailLoaded
                  : false,
              isDetailIncomplete: tagUnchanged
                  ? prevTraceMeta.isDetailIncomplete
                  : true,
              isDetailStale: tagUnchanged ? prevTraceMeta.isDetailStale : true,
              isDetailLoading: false,
              imageAssets: prevTraceMeta.imageAssets,
            );
          }
        }
      }

      entries.add(projected);
    }
    _replaceEntryChildCompletions(key, snapshotChildCompletions);

    final providerChanged =
        header != null &&
        existing?.header != null &&
        header.agentId.isNotEmpty &&
        header.agentId != existing!.header!.agentId;

    final configOptions = snap.configOptions.isNotEmpty
        ? snap.configOptions
              .map(HubRemoteConfigOption.fromJson)
              .toList(growable: false)
        : (providerChanged
              ? const <HubRemoteConfigOption>[]
              : (existing?.configOptions ?? const <HubRemoteConfigOption>[]));

    _trackerFor(key).applySnapshot(snap.seq);
    _resyncRequestedAt.remove(key);

    final pendingIdSet = snap.pendingApprovalIds.toSet();
    final retainedApprovals = (existing?.pendingApprovals ??
            const <HubRemoteApprovalRequest>[])
        .where((a) => pendingIdSet.contains(a.approvalId))
        .toList(growable: false);
    final retainedApprovalDetails = <String, PdaRemoteApprovalDetailState>{
      for (final item in prevOverlay.approvalDetailById.entries)
        if (pendingIdSet.contains(item.key)) item.key: item.value,
    };

    final rawActivity =
        (headerMap['activityState'] as String?) ??
        (env.payload['activityState'] as String?) ??
        (header?.status == 'error' ? 'error' : 'idle');
    final queuedPrompts = PdaSessionMirrorStore._parseQueuedPrompts(
      snap.queuedPrompts,
    );
    final steerBuffered = PdaSessionMirrorStore._parseQueuedPrompts(
      env.payload['steerBuffer'] ?? env.payload['bufferedPrompts'],
    );
    final isQueuePaused = env.payload['isQueuePaused'] == true;
    final queuePauseReason = env.payload['queuePauseReason'] as String?;
    final steerPhase = (env.payload['steerPhase'] as String?) ?? 'idle';
    final snapshotDetail = env.payload['detail'] as String?;
    final snapshotStopReason =
        (headerMap['lastStopReason'] as String?) ??
        (env.payload['lastStopReason'] as String?);

    final parsedPlan =
        StreamingDeltaCoalescer.parsePlanSteps(snap.plan) ??
        (_runtimeStates[key]?.plan ?? const <Map<String, Object?>>[]);
    final prevRt = _runtimeStates[key];
    final prevCompletions =
        prevRt?.childCompletions ?? const <PdaChildCompletionNotice>[];
    final parsedSideBranches = PdaSideBranch.listFromJson(snap.sideBranches);
    final parsedBackgroundTasks =
        _PdaSessionMirrorBackground.reconcileBackgroundTasksWithCompletions(
          PdaBackgroundTask.listFromJson(snap.backgroundTasks),
          prevCompletions,
        );
    final parsedCommands = env.payload.containsKey('availableCommands')
        ? PdaSessionMirrorStore._parseCommands(snap.availableCommands)
        : (providerChanged
              ? const <HubRemoteCommandSummary>[]
              : (_runtimeStates[key]?.availableCommands ??
                    const <HubRemoteCommandSummary>[]));

    final normalizedHeaderStatus = header?.status.trim().toLowerCase() ?? '';
    final isFailedTerminalSnapshot =
        normalizedHeaderStatus == 'error' ||
        normalizedHeaderStatus == 'cancelled' ||
        normalizedHeaderStatus == 'canceled';
    if (isFailedTerminalSnapshot) {
      settleOpenTranscriptEntries(
        entries,
        mode: EntrySettleMode.failed,
        excludedToolCallIds:
            PdaSessionRuntimeState.collectRunningBackgroundToolCallIds(
              parsedBackgroundTasks,
            ),
      );
    }
    final snapshotCompacting =
        !isFailedTerminalSnapshot &&
        (isUsageCompactionInProgress(snap.usage) ||
            entries.any(isMainlineCompactionEntryActive));
    final effectiveActivity = isFailedTerminalSnapshot
        ? (normalizedHeaderStatus == 'error' ? 'error' : 'idle')
        : (rawActivity.isNotEmpty ? rawActivity : 'idle');
    final effectiveSteerPhase = isFailedTerminalSnapshot
        ? 'idle'
        : (steerPhase.isNotEmpty ? steerPhase : 'idle');
    final effectiveSteerBuffered = isFailedTerminalSnapshot
        ? const <PdaQueuedPrompt>[]
        : steerBuffered;

    final parsedCatalogSubagents = isFailedTerminalSnapshot
        ? _settleRunningSubagents(snap.subagents, SubagentStatus.failed)
        : snap.subagents;

    _runtimeStates[key] = PdaSessionRuntimeState(
      activityState: effectiveActivity,
      detail: snapshotDetail,
      lastStopReason: snapshotStopReason,
      queuedPrompts: queuedPrompts,
      isQueuePaused: isQueuePaused,
      queuePauseReason: isQueuePaused ? queuePauseReason : null,
      steerPhase: effectiveSteerPhase,
      steerBufferedPrompts: effectiveSteerBuffered,
      plan: List<Map<String, Object?>>.unmodifiable(parsedPlan),
      sideBranches: parsedSideBranches,
      subagents: parsedCatalogSubagents,
      backgroundTasks: parsedBackgroundTasks,
      childCompletions: prevCompletions,
      childCompletionPulseEpoch: prevRt?.childCompletionPulseEpoch ?? 0,
      availableCommands: parsedCommands,
      compactionInProgress: snapshotCompacting,
    );

    final nextOverlay = PdaRemoteSessionCatalogOverlay(
      entryMetaById: Map<String, PdaRemoteCatalogEntryMeta>.unmodifiable(
        nextMeta,
      ),
      approvalDetailById:
          Map<String, PdaRemoteApprovalDetailState>.unmodifiable(
            retainedApprovalDetails,
          ),
      subscribeError: null,
    );
    _catalogOverlays[key] = nextOverlay;

    final unmodifiableEntries = List<HubRemoteTranscriptEntry>.unmodifiable(
      entries,
    );
    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: header,
              entries: unmodifiableEntries,
              subagents: parsedCatalogSubagents,
              configOptions: List<HubRemoteConfigOption>.unmodifiable(
                configOptions,
              ),
              pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(
                retainedApprovals,
              ),
              lastSeq: snap.seq,
              isSubscribed: true,
              hasMoreBefore: snap.hasMoreBefore,
              nextBeforeCursor: snap.nextBeforeCursor,
              clearNextBeforeCursor: snap.nextBeforeCursor == null,
              totalEntryCount: snap.totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
              clearSubscribeError: true,
            );
    _rebuildBranchIndex(key, unmodifiableEntries);
    _touchLru(key);
    PdaDiagnosticsLog.instance.debug(
      'sync',
      'Catalog snapshot applied ($nodeId/$sessionId, seq=${snap.seq}, entries=${entries.length})',
    );
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
    onRemoteSnapshotSynced?.call(key, nodeId, sessionId, nextOverlay);
    return true;
  }

  /// Validates and ingests [incomingSeq] against `(nodeId, sessionId)`'s sync
  /// tracker. Returns the applied sequence number, or `null` when the delta
  /// must be dropped (duplicate, seq reset, gap, or awaiting resync).
  int? _ingestDeltaSeq({
    required String key,
    required String nodeId,
    required String sessionId,
    required RemoteSessionMirror existing,
    required int incomingSeq,
  }) {
    if (incomingSeq <= 0) {
      return existing.lastSeq;
    }
    final tracker = _trackerFor(key, initialSeq: existing.lastSeq);
    // Host restart detection: if the owning Node restarted and reset its
    // per-session sequence counter back to 1 while we hold a higher cursor,
    // escalate to a full `session.snapshot` (`fromSeq == 0`) instead of
    // silently dropping every new turn as a duplicate.
    if (incomingSeq == 1 && tracker.lastSeq > 1) {
      final now = _clock();
      final lastReq = _resyncRequestedAt[key];
      if (lastReq == null || now.difference(lastReq) >= resyncStallTimeout) {
        _resyncRequestedAt[key] = now;
        PdaDiagnosticsLog.instance.warn(
          'sync',
          'Session $nodeId/$sessionId seq reset (incoming=1, local=${tracker.lastSeq}); requesting full snapshot',
        );
        onRequestResync?.call(nodeId, sessionId, 0);
      }
      return null;
    }
    final decision = tracker.ingestDelta(incomingSeq);
    switch (decision.kind) {
      case DeltaIngestKind.ignoreDuplicate:
        return null;
      case DeltaIngestKind.awaitingResync:
        final now = _clock();
        final requestedAt = _resyncRequestedAt[key];
        if (requestedAt == null ||
            now.difference(requestedAt) >= resyncStallTimeout) {
          _resyncRequestedAt[key] = now;
          PdaDiagnosticsLog.instance.warn(
            'sync',
            'Session $nodeId/$sessionId resync stalled (>=${resyncStallTimeout.inSeconds}s); requesting full snapshot',
          );
          onRequestResync?.call(nodeId, sessionId, 0);
        }
        return null;
      case DeltaIngestKind.requestResync:
        _resyncRequestedAt[key] = _clock();
        final fromSeq = decision.fromSeq ?? tracker.lastSeq;
        PdaDiagnosticsLog.instance.warn(
          'sync',
          'Session $nodeId/$sessionId delta seq gap (incoming=$incomingSeq, local=${tracker.lastSeq}); requesting catch-up fromSeq=$fromSeq',
        );
        onRequestResync?.call(nodeId, sessionId, fromSeq);
        return null;
      case DeltaIngestKind.apply:
        _resyncRequestedAt.remove(key);
        return incomingSeq;
    }
  }

  ({
    Map<int, List<PdaBackgroundTask>> preParsed,
    Set<String> effectiveBgToolCallIds,
  })
  _preParseBackgroundTasks(
    List<Object?> rawOps,
    PdaSessionRuntimeState runtimeState,
  ) {
    var effectiveBgToolCallIds = runtimeState.runningBackgroundToolCallIds;
    final preParsed = <int, List<PdaBackgroundTask>>{};
    for (var i = 0; i < rawOps.length; i++) {
      final rawOp = rawOps[i];
      if (rawOp is! Map ||
          HubDeltaOpKind.tryParse(rawOp['op'] as String?) !=
              HubDeltaOpKind.backgroundTasksReplace) {
        continue;
      }
      final rawTasks = rawOp['tasks'];
      if (rawTasks == null || rawTasks is List) {
        final nextTasks =
            _PdaSessionMirrorBackground.reconcileBackgroundTasksWithCompletions(
              PdaBackgroundTask.listFromJson(rawTasks),
              runtimeState.childCompletions,
            );
        preParsed[i] = nextTasks;
        effectiveBgToolCallIds =
            PdaSessionRuntimeState.collectRunningBackgroundToolCallIds(
              nextTasks,
            );
      }
    }
    return (
      preParsed: preParsed,
      effectiveBgToolCallIds: effectiveBgToolCallIds,
    );
  }

  /// Applies format-agnostic delta ops shared between in-process local sessions
  /// and remote ADR 0007 catalog sessions.
  void _applyCommonDeltaOp({
    required HubDeltaOpKind kind,
    required Map<String, Object?> op,
    required int opIndex,
    required String nodeId,
    required String sessionId,
    required List<HubRemoteTranscriptEntry> entries,
    required BranchEntryDeltaStage branchStage,
    required Map<int, List<PdaBackgroundTask>> preParsedBgTasks,
    required Set<String> effectiveBgToolCallIds,
    required _DeltaLoopState state,
  }) {
    switch (kind) {
      case HubDeltaOpKind.textAppend:
        final entryId = op['entryId'] as String?;
        final deltaText = (op['delta'] as String?) ?? '';
        final isStreaming = op['isStreaming'] as bool?;
        if (entryId != null) {
          final idx = entries.lastIndexWhere((e) => e.id == entryId);
          if (idx >= 0) {
            final prev = entries[idx];
            final updated = prev.copyWith(
              text: '${prev.text}$deltaText',
              isStreaming: isStreaming ?? prev.isStreaming,
            );
            entries[idx] = updated;
            branchStage.upsert(updated, previous: prev);
          }
        }
      case HubDeltaOpKind.entryFinalize:
        final entryId = op['entryId'] as String?;
        if (entryId != null) {
          final idx = entries.indexWhere((e) => e.id == entryId);
          if (idx >= 0) {
            final cur = entries[idx];
            if (cur.type == 'local_shell' || cur.type == 'shell_command') {
              final exitCode = op['exitCode'] is num
                  ? (op['exitCode']! as num).toInt()
                  : cur.exitCode;
              final durationMs = op['durationMs'] is num
                  ? (op['durationMs']! as num).toInt()
                  : cur.durationMs;
              final updated = PdaCatalogProjection.rebuildEntry(
                cur,
                isStreaming: false,
                isRunning: false,
                exitCode: exitCode,
                durationMs: durationMs,
              );
              entries[idx] = updated;
              branchStage.upsert(updated, previous: cur);
            } else {
              final updated = settleTranscriptEntry(
                cur,
                mode: EntrySettleMode.completed,
              );
              entries[idx] = updated;
              branchStage.upsert(updated, previous: cur);
              if (cur.type == 'compaction' && isMainlineTranscriptEntry(cur)) {
                state.runtimeState = state.runtimeState.copyWith(
                  compactionInProgress: entries.any(
                    isMainlineCompactionEntryActive,
                  ),
                );
              }
            }
          }
        }
      case HubDeltaOpKind.configOptionsReplace:
        final rawOpts = op['configOptions'];
        if (rawOpts is List) {
          state.configOptions = List<HubRemoteConfigOption>.unmodifiable(
            rawOpts
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => HubRemoteConfigOption.fromJson(
                    m.map((k, v) => MapEntry(k.toString(), v)),
                  ),
                ),
          );
        }
      case HubDeltaOpKind.commandsReplace:
        if (op['commands'] is List) {
          state.runtimeState = state.runtimeState.copyWith(
            availableCommands: PdaSessionMirrorStore._parseCommands(
              op['commands'],
            ),
          );
        }
      case HubDeltaOpKind.usageUpdate:
        if (hasUsageCompactionFlag(op['usage'])) {
          state.runtimeState = state.runtimeState.copyWith(
            compactionInProgress: isUsageCompactionInProgress(op['usage']),
          );
        }
      case HubDeltaOpKind.titleUpdate:
      case HubDeltaOpKind.sessionMetaUpdate:
        final nextTitle = (op['title'] as String?)?.trim();
        final nextStatus = kind == HubDeltaOpKind.sessionMetaUpdate
            ? (op['status'] as String?)?.trim()
            : null;
        if ((nextTitle != null && nextTitle.isNotEmpty) ||
            (nextStatus != null && nextStatus.isNotEmpty)) {
          state.header =
              (state.header ??
                      HubRemoteSession(
                        id: sessionId,
                        nodeId: nodeId,
                        title: (nextTitle != null && nextTitle.isNotEmpty)
                            ? nextTitle
                            : 'Remote Session',
                        agentId: '',
                        status: (nextStatus != null && nextStatus.isNotEmpty)
                            ? nextStatus
                            : 'idle',
                      ))
                  .copyWith(
                    title: (nextTitle != null && nextTitle.isNotEmpty)
                        ? nextTitle
                        : null,
                    status: (nextStatus != null && nextStatus.isNotEmpty)
                        ? nextStatus
                        : null,
                    entryCount: entries.length,
                    updatedAt: DateTime.now().toUtc(),
                  );
        }
      case HubDeltaOpKind.statusUpdate:
        final nextStatus = op['status'] as String?;
        final nextTitle = (op['title'] as String?)?.trim();
        final nextActivity = (op['activityState'] as String?)?.trim();
        final nextDetail = op['detail'] as String?;
        final nextStopReason = op['lastStopReason'] as String?;
        if ((nextStatus != null && nextStatus.isNotEmpty) ||
            (nextTitle != null && nextTitle.isNotEmpty)) {
          state.header =
              (state.header ??
                      HubRemoteSession(
                        id: sessionId,
                        nodeId: nodeId,
                        title: (nextTitle != null && nextTitle.isNotEmpty)
                            ? nextTitle
                            : 'Remote Session',
                        agentId: '',
                        status: nextStatus ?? 'idle',
                      ))
                  .copyWith(
                    status: (nextStatus != null && nextStatus.isNotEmpty)
                        ? nextStatus
                        : null,
                    title: (nextTitle != null && nextTitle.isNotEmpty)
                        ? nextTitle
                        : null,
                    entryCount: entries.length,
                    updatedAt: DateTime.now().toUtc(),
                  );
        }
        final normalizedStatus = nextStatus?.trim().toLowerCase() ?? '';
        final isTerminalStatus = isTerminalSessionStatus(nextStatus);
        final resolvedActivity = isTerminalStatus
            ? (normalizedStatus == 'error' ? 'error' : 'idle')
            : (nextActivity != null && nextActivity.isNotEmpty)
            ? (nextActivity == 'done' ? 'idle' : nextActivity)
            : state.runtimeState.activityState;
        state.runtimeState = state.runtimeState.copyWith(
          activityState: resolvedActivity,
          detail: nextDetail,
          clearDetail:
              nextDetail == null &&
              (isTerminalStatus || resolvedActivity == 'idle'),
          lastStopReason: nextStopReason,
          compactionInProgress: isTerminalStatus ? false : null,
          steerPhase: isTerminalStatus ? 'idle' : null,
          steerBufferedPrompts: isTerminalStatus
              ? const <PdaQueuedPrompt>[]
              : null,
        );
        if (isTerminalStatus) {
          final failed =
              normalizedStatus.isNotEmpty && normalizedStatus != 'idle';
          _settleOpenEntries(
            entries,
            failed: failed,
            excludedToolCallIds: effectiveBgToolCallIds,
          );
          state.rebuildBranchIndexOnExit = true;
        }
      case HubDeltaOpKind.queueReplace:
        final nextQueue = PdaSessionMirrorStore._parseQueuedPrompts(
          op['queuedPrompts'],
        );
        final nextPaused = op['isPaused'] == true;
        final nextReason = (op['pauseReason'] as String?)?.trim();
        state.runtimeState = state.runtimeState.copyWith(
          queuedPrompts: nextQueue,
          isQueuePaused: nextPaused,
          queuePauseReason: nextPaused ? nextReason : null,
          clearQueuePauseReason: !nextPaused || nextReason == null,
        );
      case HubDeltaOpKind.steerStateUpdate:
        final nextPhase = (op['phase'] as String?)?.trim();
        final nextBuffered = PdaSessionMirrorStore._parseQueuedPrompts(
          op['bufferedPrompts'] ?? op['steerBuffer'],
        );
        state.runtimeState = state.runtimeState.copyWith(
          steerPhase: (nextPhase != null && nextPhase.isNotEmpty)
              ? nextPhase
              : 'idle',
          steerBufferedPrompts: nextBuffered,
        );
      case HubDeltaOpKind.planReplace:
        final nextPlan = StreamingDeltaCoalescer.parsePlanSteps(
          op['entries'] ?? op['steps'] ?? op['plan'],
        );
        if (nextPlan != null) {
          state.runtimeState = state.runtimeState.copyWith(plan: nextPlan);
        }
      case HubDeltaOpKind.sideBranchesReplace:
        final rawBranches = op['sideBranches'];
        if (rawBranches == null || rawBranches is List) {
          state.runtimeState = state.runtimeState.copyWith(
            sideBranches: PdaSideBranch.listFromJson(rawBranches),
          );
        }
      case HubDeltaOpKind.subagentsReplace:
        final rawSubagents = op['subagents'];
        if (rawSubagents == null || rawSubagents is List) {
          state.runtimeState = state.runtimeState.copyWith(
            subagents: _parseSubagentsList(rawSubagents),
          );
        }
      case HubDeltaOpKind.backgroundTasksReplace:
        final reconciled = preParsedBgTasks[opIndex];
        if (reconciled != null) {
          state.runtimeState = state.runtimeState.copyWith(
            backgroundTasks: reconciled,
          );
        }
      case HubDeltaOpKind.mainlineReset:
      case HubDeltaOpKind.mainlineUndoReset:
        final rawEpoch = op['mainlineEpoch'];
        if (rawEpoch is num && rawEpoch.toInt() >= 0) {
          final nextEpoch = rawEpoch.toInt();
          final currentHeader = state.header;
          if (currentHeader != null && currentHeader.mainlineEpoch != nextEpoch) {
            state.header = currentHeader.copyWith(mainlineEpoch: nextEpoch);
          }
        }
      case HubDeltaOpKind.goalUpdate:
      case HubDeltaOpKind.affinitiesReplace:
      case HubDeltaOpKind.branchHandlesReplace:
      case HubDeltaOpKind.entryAppend:
      case HubDeltaOpKind.entryUpdate:
      case HubDeltaOpKind.thoughtPatch:
      case HubDeltaOpKind.localShellPatch:
      case HubDeltaOpKind.toolCallPatch:
        break;
    }
  }

  void _commitDeltaEntries({
    required String key,
    required String nodeId,
    required String sessionId,
    required RemoteSessionMirror existing,
    required List<HubRemoteTranscriptEntry> entries,
    required BranchEntryDeltaStage branchStage,
    required _DeltaLoopState state,
    required int seq,
    required bool prevCompacting,
    required List<Object?> rawOpsForCoalescer,
  }) {
    final nextTotal =
        (existing.totalEntryCount ?? existing.entries.length) +
        state.appendedNewEntries;
    final effectiveTotal =
        nextTotal > entries.length ? nextTotal : entries.length;
    var header = state.header;
    if (header != null && header.entryCount != effectiveTotal) {
      header = header.copyWith(entryCount: effectiveTotal);
    }

    var entriesChanged = entries.length != existing.entries.length;
    if (!entriesChanged) {
      for (var i = 0; i < entries.length; i++) {
        if (!identical(entries[i], existing.entries[i])) {
          entriesChanged = true;
          break;
        }
      }
    }

    final nextEntries = entriesChanged
        ? List<HubRemoteTranscriptEntry>.unmodifiable(entries)
        : existing.entries;
    _runtimeStates[key] = state.runtimeState;
    _mirrors[key] = existing.copyWith(
      header: header,
      entries: nextEntries,
      subagents: state.runtimeState.subagents,
      configOptions: state.configOptions,
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
      totalEntryCount: effectiveTotal,
    );
    _touchLru(key);
    if (state.rebuildBranchIndexOnExit) {
      _rebuildBranchIndex(key, nextEntries);
    } else if (entriesChanged) {
      branchStage.commit();
    }
    final compactionChanged =
        state.runtimeState.compactionInProgress != prevCompacting;
    if (!compactionChanged &&
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(rawOpsForCoalescer)) {
      _coalescer.scheduleStreaming(nodeId, sessionId);
    } else {
      _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
    }
  }

  /// Applies an incremental `session.delta` envelope with `seq` gap detection.
  ///
  /// Returns `true` only when the delta passed validation and was applied.
  bool _applySessionDelta(HubEnvelope env) {
    final nodeId = ((env.payload['nodeId'] as String?) ?? env.nodeId ?? '').trim();
    final sessionId = ((env.payload['sessionId'] as String?) ?? '').trim();
    if (nodeId.isEmpty || sessionId.isEmpty) return false;

    if (!_isLocalEngineNode(nodeId)) {
      return _applyRemoteCatalogDelta(
        env,
        resolvedNodeId: nodeId,
        resolvedSessionId: sessionId,
      );
    }

    final rawOps = env.payload['ops'];
    if (rawOps is! List) return false;

    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing =
        _mirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader?.call(nodeId, sessionId),
          isSubscribed: true,
        );

    final rawSeq = env.payload['seq'];
    final incomingSeq = rawSeq is num ? rawSeq.toInt() : 0;
    final seq = _ingestDeltaSeq(
      key: key,
      nodeId: nodeId,
      sessionId: sessionId,
      existing: existing,
      incomingSeq: incomingSeq,
    );
    if (seq == null) return false;

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
    final branchStage = _branchIndexFor(key).beginDelta();
    final state = _DeltaLoopState(
      header: existing.header,
      configOptions: existing.configOptions,
      runtimeState: _runtimeStates[key] ?? const PdaSessionRuntimeState(),
    );
    final prevCompacting = state.runtimeState.compactionInProgress;
    final bgPrep = _preParseBackgroundTasks(rawOps, state.runtimeState);

    for (var opIndex = 0; opIndex < rawOps.length; opIndex++) {
      final rawOp = rawOps[opIndex];
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      final rawOpName = (op['op'] as String?)?.trim();
      final kind = HubDeltaOpKind.tryParse(
        rawOpName == 'thought_append'
            ? HubDeltaOpKind.textAppend.wireName
            : rawOpName == 'plan_update'
            ? HubDeltaOpKind.planReplace.wireName
            : rawOpName,
      );
      if (kind == null) {
        if (rawOpName == 'tool_output_append') {
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final delta =
              (op['delta'] as String?) ??
              (op['terminalOutputDelta'] as String?) ??
              '';
          if (delta.isNotEmpty) {
            final idx = entries.lastIndexWhere(
              (e) =>
                  (entryId != null && e.id == entryId) ||
                  (toolCallId != null && e.toolCallId == toolCallId),
            );
            if (idx >= 0) {
              final cur = entries[idx];
              final updated = cur.copyWith(output: '${cur.output ?? ''}$delta');
              entries[idx] = updated;
              branchStage.upsert(updated, previous: cur);
            }
          }
        }
        continue;
      }
      switch (kind) {
        case HubDeltaOpKind.entryAppend:
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final entryMap = entryRaw.map((k, v) => MapEntry(k.toString(), v));
            final parsed = parseNormalizedTranscriptEntry(entryMap);
            _recordEntryAttachments(key, parsed.id, entryMap['attachments']);
            _recordEntryChildCompletion(key, parsed.id, entryMap);
            final existingIdx = entries.indexWhere((e) => e.id == parsed.id);
            if (existingIdx >= 0) {
              final prev = entries[existingIdx];
              entries[existingIdx] = parsed;
              branchStage.upsert(parsed, previous: prev);
            } else {
              final targetBranchId = normalizeBranchId(parsed.branchId);
              for (var i = 0; i < entries.length; i++) {
                final prev = entries[i];
                if (prev.isStreaming &&
                    normalizeBranchId(prev.branchId) == targetBranchId &&
                    PdaSessionMirrorStore._streamableTextEntryTypes.contains(
                      prev.type,
                    )) {
                  final settled = prev.copyWith(isStreaming: false);
                  entries[i] = settled;
                  branchStage.upsert(settled, previous: prev);
                }
              }
              entries.add(parsed);
              branchStage.upsert(parsed);
              state.appendedNewEntries++;
            }
            if (parsed.type == 'compaction' &&
                isMainlineTranscriptEntry(parsed)) {
              state.runtimeState = state.runtimeState.copyWith(
                compactionInProgress: entries.any(
                  isMainlineCompactionEntryActive,
                ),
              );
            }
          }
        case HubDeltaOpKind.thoughtPatch:
          final entryId = op['entryId'] as String?;
          if (entryId != null) {
            final idx = entries.lastIndexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              final prev = entries[idx];
              final completedAt = op['completedAt'] as String?;
              final durationMs = op['durationMs'] is num
                  ? (op['durationMs']! as num).toInt()
                  : prev.durationMs;
              final updated = PdaCatalogProjection.rebuildEntry(
                prev,
                isStreaming: completedAt == null ? prev.isStreaming : false,
                durationMs: durationMs,
              );
              entries[idx] = updated;
              branchStage.upsert(updated, previous: prev);
            }
          }
        case HubDeltaOpKind.localShellPatch:
          final entryId = op['entryId'] as String?;
          if (entryId != null) {
            final idx = entries.lastIndexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              final prev = entries[idx];
              final updated = PdaCatalogProjection.rebuildEntry(
                prev,
                exitCode: op['exitCode'] is num
                    ? (op['exitCode']! as num).toInt()
                    : prev.exitCode,
                isRunning: op['isRunning'] is bool
                    ? op['isRunning']! as bool
                    : prev.isRunning,
                durationMs: op['durationMs'] is num
                    ? (op['durationMs']! as num).toInt()
                    : prev.durationMs,
              );
              entries[idx] = updated;
              branchStage.upsert(updated, previous: prev);
            }
          }
        case HubDeltaOpKind.toolCallPatch:
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final idx = entries.lastIndexWhere(
            (e) =>
                (entryId != null && e.id == entryId) ||
                (toolCallId != null && e.toolCallId == toolCallId),
          );
          if (idx >= 0) {
            final prev = entries[idx];
            final updated = patchToolCallTranscriptEntry(prev, op);
            entries[idx] = updated;
            branchStage.upsert(updated, previous: prev);
          }
        case HubDeltaOpKind.entryUpdate:
          final entryId = op['entryId'] as String?;
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final entryMap = entryRaw.map((k, v) => MapEntry(k.toString(), v));
            final parsed = parseNormalizedTranscriptEntry(entryMap);
            final targetId = entryId ?? parsed.id;
            _recordEntryAttachments(key, targetId, entryMap['attachments']);
            _recordEntryChildCompletion(key, targetId, entryMap);
            final idx = entries.indexWhere((e) => e.id == targetId);
            if (idx >= 0) {
              final prev = entries[idx];
              entries[idx] = parsed;
              if (prev.detached != parsed.detached ||
                  normalizeBranchId(prev.branchId) !=
                      normalizeBranchId(parsed.branchId)) {
                state.rebuildBranchIndexOnExit = true;
              } else {
                branchStage.upsert(parsed, previous: prev);
              }
            } else {
              entries.add(parsed);
              branchStage.upsert(parsed);
            }
            if (parsed.type == 'compaction' &&
                isMainlineTranscriptEntry(parsed)) {
              state.runtimeState = state.runtimeState.copyWith(
                compactionInProgress: entries.any(
                  isMainlineCompactionEntryActive,
                ),
              );
            }
          }
        default:
          _applyCommonDeltaOp(
            kind: kind,
            op: op,
            opIndex: opIndex,
            nodeId: nodeId,
            sessionId: sessionId,
            entries: entries,
            branchStage: branchStage,
            preParsedBgTasks: bgPrep.preParsed,
            effectiveBgToolCallIds: bgPrep.effectiveBgToolCallIds,
            state: state,
          );
      }
    }

    _commitDeltaEntries(
      key: key,
      nodeId: nodeId,
      sessionId: sessionId,
      existing: existing,
      entries: entries,
      branchStage: branchStage,
      state: state,
      seq: seq,
      prevCompacting: prevCompacting,
      rawOpsForCoalescer: rawOps,
    );
    return true;
  }

  /// Strict ADR 0007 catalog delta reducer for remote Relay Hub sessions.
  ///
  /// Zero legacy fallback: rejects invalid delta envelopes, invalid catalog
  /// entries, or patch ops carrying forbidden legacy inline fields before
  /// mutating `lastSeq` or mirror state.
  bool _applyRemoteCatalogDelta(
    HubEnvelope env, {
    required String resolvedNodeId,
    required String resolvedSessionId,
  }) {
    late final CatalogSessionDelta delta;
    try {
      delta = CatalogSessionDelta.fromJson(env.payload);
    } on FormatException catch (err) {
      PdaDiagnosticsLog.instance.error(
        'sync',
        'Rejected invalid remote catalog delta ($resolvedNodeId/$resolvedSessionId): ${err.message}',
      );
      return false;
    }

    final nodeId = resolvedNodeId;
    final sessionId = delta.sessionId.trim().isNotEmpty
        ? delta.sessionId.trim()
        : resolvedSessionId;
    if (nodeId.isEmpty || sessionId.isEmpty) return false;

    // Strict pre-validation BEFORE advancing `lastSeq` or mutating state:
    // reject forbidden legacy ops/fields and invalid catalog entry payloads.
    final parsedEntriesByOp = <int, CatalogEntry>{};
    for (var i = 0; i < delta.ops.length; i++) {
      final op = delta.ops[i];
      final rawOpName = (op['op'] as String?)?.trim() ?? '';
      if (rawOpName == 'tool_output_append' || rawOpName == 'thought_append') {
        PdaDiagnosticsLog.instance.error(
          'sync',
          'Rejected forbidden legacy remote delta op "$rawOpName" ($nodeId/$sessionId)',
        );
        return false;
      }
      final opKind = HubDeltaOpKind.tryParse(rawOpName);
      if (opKind == HubDeltaOpKind.toolCallPatch ||
          opKind == HubDeltaOpKind.thoughtPatch ||
          opKind == HubDeltaOpKind.localShellPatch) {
        for (final forbidden in _kForbiddenRemotePatchFields) {
          if (op.containsKey(forbidden)) {
            PdaDiagnosticsLog.instance.error(
              'sync',
              'Rejected remote $rawOpName carrying forbidden legacy field "$forbidden" ($nodeId/$sessionId)',
            );
            return false;
          }
        }
      }
      if (opKind == HubDeltaOpKind.entryAppend ||
          opKind == HubDeltaOpKind.entryUpdate) {
        final rawEntry = op['entry'];
        if (rawEntry is! Map) {
          PdaDiagnosticsLog.instance.error(
            'sync',
            'Rejected remote $rawOpName missing entry map ($nodeId/$sessionId)',
          );
          return false;
        }
        try {
          parsedEntriesByOp[i] = CatalogEntry.fromJson(
            rawEntry.map((k, v) => MapEntry(k.toString(), v)),
          );
        } on FormatException catch (err) {
          PdaDiagnosticsLog.instance.error(
            'sync',
            'Rejected invalid remote catalog entry in $rawOpName ($nodeId/$sessionId): ${err.message}',
          );
          return false;
        }
      }
    }

    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing =
        _mirrors[key] ??
        RemoteSessionMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          header: findKnownSessionHeader?.call(nodeId, sessionId),
          isSubscribed: true,
        );

    final seq = _ingestDeltaSeq(
      key: key,
      nodeId: nodeId,
      sessionId: sessionId,
      existing: existing,
      incomingSeq: delta.seq,
    );
    if (seq == null) return false;

    final prevOverlay =
        _catalogOverlays[key] ?? const PdaRemoteSessionCatalogOverlay();
    Map<String, PdaRemoteCatalogEntryMeta>? nextMeta;
    var metaChanged = false;
    PdaRemoteCatalogEntryMeta? readMeta(String id) =>
        (nextMeta ?? prevOverlay.entryMetaById)[id];
    Map<String, PdaRemoteCatalogEntryMeta> mutableMeta() =>
        nextMeta ??= Map<String, PdaRemoteCatalogEntryMeta>.of(
          prevOverlay.entryMetaById,
        );
    final reassemblers = _proseReassemblers.putIfAbsent(
      key,
      () => <String, TextSliceReassembler>{},
    );
    final runningSignals = <PdaRunningDetailSignal>[];

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
    final branchStage = _branchIndexFor(key).beginDelta();
    final state = _DeltaLoopState(
      header: existing.header,
      configOptions: existing.configOptions,
      runtimeState: _runtimeStates[key] ?? const PdaSessionRuntimeState(),
    );
    final prevCompacting = state.runtimeState.compactionInProgress;
    final bgPrep = _preParseBackgroundTasks(delta.ops, state.runtimeState);

    for (var opIndex = 0; opIndex < delta.ops.length; opIndex++) {
      final op = delta.ops[opIndex];
      final rawOpName = (op['op'] as String?)?.trim() ?? '';
      final kind = HubDeltaOpKind.tryParse(rawOpName);
      if (kind == null) continue;

      switch (kind) {
        case HubDeltaOpKind.localShellPatch:
          final entryId = (op['entryId'] as String?)?.trim() ?? '';
          if (entryId.isEmpty) continue;
          final prevMeta =
              readMeta(entryId) ?? const PdaRemoteCatalogEntryMeta();
          final nextDetails = op['details'] is List
              ? (op['details']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => DetailPartSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.detailParts;
          final nextTag = (op['detailTag'] as String?) ?? prevMeta.detailTag;
          final nextDurationMs = op['durationMs'] is num
              ? (op['durationMs']! as num).toInt()
              : prevMeta.durationMs;
          final nextExitCode = op['exitCode'] is num
              ? (op['exitCode']! as num).toInt()
              : null;
          final nextIsRunning = op['isRunning'] as bool?;

          final idx = entries.lastIndexWhere((e) => e.id == entryId);
          final tagChanged =
              nextTag != null &&
              prevMeta.detailTag != null &&
              prevMeta.detailTag != nextTag;
          final hadLoadedBody =
              prevMeta.isDetailLoaded ||
              (idx >= 0 &&
                  PdaCatalogProjection.hasCachedDetailBody(entries[idx]));
          mutableMeta()[entryId] = prevMeta.copyWith(
            detailParts: nextDetails,
            detailTag: nextTag,
            durationMs: nextDurationMs,
            isDetailLoaded: tagChanged && hadLoadedBody ? false : null,
            isDetailStale: tagChanged && hadLoadedBody ? true : null,
          );
          metaChanged = true;
          if (idx >= 0) {
            final prev = entries[idx];
            final updated = PdaCatalogProjection.rebuildEntry(
              prev,
              exitCode: nextExitCode ?? prev.exitCode,
              isRunning: nextIsRunning ?? prev.isRunning,
              durationMs: nextDurationMs ?? prev.durationMs,
            );
            entries[idx] = updated;
            branchStage.upsert(updated, previous: prev);
          }
          if (nextTag != null && nextTag.isNotEmpty) {
            runningSignals.add(
              PdaRunningDetailSignal(entryId: entryId, detailTag: nextTag),
            );
          }

        case HubDeltaOpKind.entryAppend:
        case HubDeltaOpKind.entryUpdate:
          final cat = parsedEntriesByOp[opIndex]!;
          final prevMeta = readMeta(cat.id);
          final entryMetaScratch = <String, PdaRemoteCatalogEntryMeta>{
            cat.id: ?prevMeta,
          };
          if (cat is AssistantMessageCatalogEntry &&
              cat.landedTrace.isNotEmpty) {
            for (final t in cat.landedTrace) {
              final tKey = PdaRemoteSessionCatalogOverlay.metaKey(
                cat.id,
                traceEntryId: t.id,
              );
              final prevTraceMeta = readMeta(tKey);
              if (prevTraceMeta != null) {
                entryMetaScratch[tKey] = prevTraceMeta;
              }
            }
          }
          final prevScratchSnapshot =
              Map<String, PdaRemoteCatalogEntryMeta>.of(entryMetaScratch);
          var projected = PdaCatalogProjection.catalogEntryToMirrorEntry(
            cat,
            metaOut: entryMetaScratch,
            proseReassemblers: reassemblers,
            fallbackAgentId: state.header?.agentId,
            onAttachments: (entryId, attachments) {
              if (attachments.isEmpty) return;
              final map = _entryAttachments.putIfAbsent(
                key,
                () => <String, List<PdaEntryAttachmentSummary>>{},
              );
              map[entryId] = attachments;
            },
          );
          if (cat is ChildCompletionCatalogEntry) {
            _recordEntryChildCompletion(key, cat.id, cat.toJson());
          }
          final targetId = (kind == HubDeltaOpKind.entryUpdate
                  ? (op['entryId'] as String?)
                  : null) ??
              projected.id;
          final existingIdx = entries.indexWhere((e) => e.id == targetId);
          if (existingIdx >= 0) {
            final prev = entries[existingIdx];
            final nextEntryMeta = entryMetaScratch[cat.id];
            if (prevMeta != null &&
                (prevMeta.isDetailLoaded ||
                    PdaCatalogProjection.hasCachedDetailBody(prev))) {
              projected = PdaCatalogProjection.carryCachedDetailBody(
                projected,
                prev,
              );
              if (nextEntryMeta != null &&
                  prevMeta.detailTag != null &&
                  prevMeta.detailTag != nextEntryMeta.detailTag) {
                entryMetaScratch[cat.id] = nextEntryMeta.copyWith(
                  isDetailLoaded: false,
                  isDetailStale: true,
                );
              }
            }
            entries[existingIdx] = projected;
            if (prev.detached != projected.detached ||
                normalizeBranchId(prev.branchId) !=
                    normalizeBranchId(projected.branchId)) {
              state.rebuildBranchIndexOnExit = true;
            } else {
              branchStage.upsert(projected, previous: prev);
            }
          } else {
            if (kind == HubDeltaOpKind.entryAppend) {
              final targetBranchId = normalizeBranchId(projected.branchId);
              for (var i = 0; i < entries.length; i++) {
                final prev = entries[i];
                if (prev.isStreaming &&
                    normalizeBranchId(prev.branchId) == targetBranchId &&
                    PdaSessionMirrorStore._streamableTextEntryTypes.contains(
                      prev.type,
                    )) {
                  final settled = prev.copyWith(isStreaming: false);
                  entries[i] = settled;
                  branchStage.upsert(settled, previous: prev);
                }
              }
              state.appendedNewEntries++;
            }
            entries.add(projected);
            branchStage.upsert(projected);
          }

          for (final kv in entryMetaScratch.entries) {
            if (!identical(prevScratchSnapshot[kv.key], kv.value)) {
              mutableMeta()[kv.key] = kv.value;
              metaChanged = true;
            }
          }

          if (cat is ToolCallCatalogEntry) {
            runningSignals.add(
              PdaRunningDetailSignal(entryId: cat.id, detailTag: cat.detailTag),
            );
          } else if (cat is ThoughtCatalogEntry) {
            runningSignals.add(
              PdaRunningDetailSignal(entryId: cat.id, detailTag: cat.detailTag),
            );
          } else if (cat is LocalShellCatalogEntry) {
            runningSignals.add(
              PdaRunningDetailSignal(entryId: cat.id, detailTag: cat.detailTag),
            );
          }
          if (projected.type == 'compaction' &&
              isMainlineTranscriptEntry(projected)) {
            state.runtimeState = state.runtimeState.copyWith(
              compactionInProgress: entries.any(
                isMainlineCompactionEntryActive,
              ),
            );
          }

        case HubDeltaOpKind.toolCallPatch:
          final entryId = (op['entryId'] as String?)?.trim() ?? '';
          final toolCallId = (op['toolCallId'] as String?)?.trim();
          final idx = entries.lastIndexWhere(
            (e) =>
                (entryId.isNotEmpty && e.id == entryId) ||
                (toolCallId != null &&
                    toolCallId.isNotEmpty &&
                    e.toolCallId == toolCallId),
          );
          final resolvedEntryId =
              entryId.isNotEmpty ? entryId : (idx >= 0 ? entries[idx].id : '');
          if (resolvedEntryId.isEmpty) continue;

          final prevMeta =
              readMeta(resolvedEntryId) ?? const PdaRemoteCatalogEntryMeta();
          final nextDetails = op['details'] is List
              ? (op['details']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => DetailPartSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.detailParts;
          final nextChangedFiles = op['changedFiles'] is List
              ? (op['changedFiles']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => ToolFileChangeSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.changedFiles;
          final nextPortal = op['portal'] is Map
              ? SessionPortalMeta.fromJson(
                  (op['portal']! as Map).map((k, v) => MapEntry(k.toString(), v)),
                )
              : prevMeta.portal;
          final nextTag = (op['detailTag'] as String?) ?? prevMeta.detailTag;
          final nextStatus = op['status'] as String?;
          final nextTitle = op['title'] as String?;
          final nextKind = op['kind'] as String?;
          final nextToolName = op['toolName'] as String?;
          final nextDurationMs = op['durationMs'] is num
              ? (op['durationMs']! as num).toInt()
              : prevMeta.durationMs;

          final tagChanged =
              nextTag != null &&
              prevMeta.detailTag != null &&
              prevMeta.detailTag != nextTag;
          final hadLoadedBody =
              prevMeta.isDetailLoaded ||
              (idx >= 0 &&
                  PdaCatalogProjection.hasCachedDetailBody(entries[idx]));
          mutableMeta()[resolvedEntryId] = prevMeta.copyWith(
            toolName: nextToolName ?? prevMeta.toolName,
            portal: nextPortal,
            changedFiles: nextChangedFiles,
            detailParts: nextDetails,
            detailTag: nextTag,
            durationMs: nextDurationMs,
            isDetailLoaded: tagChanged && hadLoadedBody ? false : null,
            isDetailStale: tagChanged && hadLoadedBody ? true : null,
          );
          metaChanged = true;
          if (idx >= 0) {
            final prev = entries[idx];
            final updated = PdaCatalogProjection.rebuildEntry(
              prev,
              title: nextTitle ?? prev.title,
              status: nextStatus ?? prev.status,
              kind: nextKind ?? prev.kind,
              durationMs: nextDurationMs ?? prev.durationMs,
              diffFiles: nextChangedFiles.isNotEmpty
                  ? List<String>.unmodifiable(<String>[
                      for (final f in nextChangedFiles) f.path,
                    ])
                  : prev.diffFiles,
            );
            entries[idx] = updated;
            branchStage.upsert(updated, previous: prev);
          }
          if (nextTag != null && nextTag.isNotEmpty) {
            runningSignals.add(
              PdaRunningDetailSignal(
                entryId: resolvedEntryId,
                detailTag: nextTag,
              ),
            );
          }

        case HubDeltaOpKind.thoughtPatch:
          final entryId = (op['entryId'] as String?)?.trim() ?? '';
          if (entryId.isEmpty) continue;
          final prevMeta =
              readMeta(entryId) ?? const PdaRemoteCatalogEntryMeta();
          final nextDetails = op['details'] is List
              ? (op['details']! as List)
                    .whereType<Map<Object?, Object?>>()
                    .map(
                      (m) => DetailPartSummary.fromJson(
                        m.map((k, v) => MapEntry(k.toString(), v)),
                      ),
                    )
                    .toList(growable: false)
              : prevMeta.detailParts;
          final nextTag = (op['detailTag'] as String?) ?? prevMeta.detailTag;
          final nextDurationMs = op['durationMs'] is num
              ? (op['durationMs']! as num).toInt()
              : prevMeta.durationMs;
          final completedAt = op['completedAt'] as String?;

          final idx = entries.lastIndexWhere((e) => e.id == entryId);
          final tagChanged =
              nextTag != null &&
              prevMeta.detailTag != null &&
              prevMeta.detailTag != nextTag;
          final hadLoadedBody =
              prevMeta.isDetailLoaded ||
              (idx >= 0 &&
                  PdaCatalogProjection.hasCachedDetailBody(entries[idx]));
          mutableMeta()[entryId] = prevMeta.copyWith(
            detailParts: nextDetails,
            detailTag: nextTag,
            durationMs: nextDurationMs,
            isDetailLoaded: tagChanged && hadLoadedBody ? false : null,
            isDetailStale: tagChanged && hadLoadedBody ? true : null,
          );
          metaChanged = true;
          if (idx >= 0) {
            final prev = entries[idx];
            final updated = PdaCatalogProjection.rebuildEntry(
              prev,
              isStreaming: completedAt == null ? prev.isStreaming : false,
              durationMs: nextDurationMs ?? prev.durationMs,
            );
            entries[idx] = updated;
            branchStage.upsert(updated, previous: prev);
          }
          if (nextTag != null && nextTag.isNotEmpty) {
            runningSignals.add(
              PdaRunningDetailSignal(entryId: entryId, detailTag: nextTag),
            );
          }

        default:
          _applyCommonDeltaOp(
            kind: kind,
            op: op,
            opIndex: opIndex,
            nodeId: nodeId,
            sessionId: sessionId,
            entries: entries,
            branchStage: branchStage,
            preParsedBgTasks: bgPrep.preParsed,
            effectiveBgToolCallIds: bgPrep.effectiveBgToolCallIds,
            state: state,
          );
      }
    }

    if (metaChanged && nextMeta != null) {
      _catalogOverlays[key] = prevOverlay.copyWith(
        entryMetaById: Map<String, PdaRemoteCatalogEntryMeta>.unmodifiable(
          nextMeta!,
        ),
      );
    }
    _commitDeltaEntries(
      key: key,
      nodeId: nodeId,
      sessionId: sessionId,
      existing: existing,
      entries: entries,
      branchStage: branchStage,
      state: state,
      seq: seq,
      prevCompacting: prevCompacting,
      rawOpsForCoalescer: delta.ops,
    );

    for (final signal in runningSignals) {
      onRunningDetailSignal?.call(key, signal);
    }
    return true;
  }

  static void _settleOpenEntries(
    List<HubRemoteTranscriptEntry> entries, {
    required bool failed,
    Set<String> excludedToolCallIds = const <String>{},
  }) {
    settleOpenTranscriptEntries(
      entries,
      mode: failed ? EntrySettleMode.failed : EntrySettleMode.completed,
      excludedToolCallIds: excludedToolCallIds,
    );
  }

  /// Handles `approval.requested` / `approval.request`.
  void _applyApprovalRequested(HubEnvelope env) {
    final rawNodeId =
        ((env.payload['nodeId'] as String?) ?? env.nodeId ?? '').trim();
    if (rawNodeId.isNotEmpty && !_isLocalEngineNode(rawNodeId)) {
      late final PaginatedApprovalRequestedEvent event;
      try {
        event = PaginatedApprovalRequestedEvent.fromJson(env.payload);
      } on FormatException catch (err) {
        PdaDiagnosticsLog.instance.error(
          'sync',
          'Rejected invalid remote approval.requested payload ($rawNodeId): ${err.message}',
        );
        return;
      }
      final eventNodeId = event.nodeId?.trim();
      final nodeId = (eventNodeId != null && eventNodeId.isNotEmpty)
          ? eventNodeId
          : rawNodeId;
      if (event.approvalId.isEmpty ||
          nodeId.isEmpty ||
          event.sessionId.isEmpty) {
        return;
      }
      final key = PdaSessionMirrorStore.mirrorKey(nodeId, event.sessionId);
      final existing =
          _mirrors[key] ??
          RemoteSessionMirror(
            nodeId: nodeId,
            sessionId: event.sessionId,
            header: findKnownSessionHeader?.call(nodeId, event.sessionId),
            isSubscribed: true,
          );
      final built = PdaCatalogProjection.buildApprovalFromPaginatedEvent(
        event,
        resolvedNodeId: nodeId,
      );
      final filtered = existing.pendingApprovals
          .where((a) => a.approvalId != event.approvalId)
          .toList();
      filtered.add(built.request);
      _mirrors[key] = existing.copyWith(
        pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(filtered),
      );
      if (built.detailState != null) {
        final prevOverlay =
            _catalogOverlays[key] ?? const PdaRemoteSessionCatalogOverlay();
        _catalogOverlays[key] = prevOverlay.withApprovalDetail(
          built.detailState!,
        );
      }
      if (built.initialReassembler != null) {
        onApprovalReassemblerSeeded?.call(
          key,
          event.approvalId,
          built.initialReassembler!,
        );
      }
      _coalescer.flushStructural(nodeId: nodeId, sessionId: event.sessionId);
      return;
    }

    final req = HubRemoteApprovalRequest.fromJson(
      env.payload,
      fallbackNodeId: env.nodeId ?? '',
    );
    if (req.approvalId.isEmpty || req.nodeId.isEmpty || req.sessionId.isEmpty) {
      return;
    }
    final key = PdaSessionMirrorStore.mirrorKey(req.nodeId, req.sessionId);
    final existing =
        _mirrors[key] ??
        RemoteSessionMirror(
          nodeId: req.nodeId,
          sessionId: req.sessionId,
          header: findKnownSessionHeader?.call(req.nodeId, req.sessionId),
          isSubscribed: true,
        );
    final filtered = existing.pendingApprovals
        .where((a) => a.approvalId != req.approvalId)
        .toList();
    filtered.add(req);
    _mirrors[key] = existing.copyWith(
      pendingApprovals: List<HubRemoteApprovalRequest>.unmodifiable(filtered),
    );
    _coalescer.flushStructural(nodeId: req.nodeId, sessionId: req.sessionId);
  }

  /// Handles `approval.resolved`, scoped strictly to the owning `nodeId`
  /// whenever `env.nodeId` (or `payload['nodeId']`) is present so a peer
  /// cannot dismiss pending approvals belonging to another node.
  void _applyApprovalResolved(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?) ?? '';
    if (approvalId.isEmpty) return;
    final scopedNodeId =
        (env.nodeId ?? (env.payload['nodeId'] as String?) ?? '').trim();
    final scopeIsLocal =
        scopedNodeId.isNotEmpty && _isLocalEngineNode(scopedNodeId);
    final affected = <({String nodeId, String sessionId})>[];
    for (final entry in _mirrors.entries.toList()) {
      if (scopedNodeId.isNotEmpty) {
        final mirrorNodeId = entry.value.nodeId.trim();
        final matchesScope = scopeIsLocal
            ? _isLocalEngineNode(mirrorNodeId)
            : mirrorNodeId == scopedNodeId;
        if (!matchesScope) continue;
      }
      final before = entry.value.pendingApprovals;
      final after = before
          .where((a) => a.approvalId != approvalId)
          .toList(growable: false);
      if (after.length != before.length) {
        _mirrors[entry.key] = entry.value.copyWith(pendingApprovals: after);
        final prevOverlay = _catalogOverlays[entry.key];
        if (prevOverlay != null) {
          _catalogOverlays[entry.key] = prevOverlay.withoutApprovalDetail(
            approvalId,
          );
        }
        onApprovalResolved?.call(entry.key, approvalId);
        affected.add((
          nodeId: entry.value.nodeId,
          sessionId: entry.value.sessionId,
        ));
      }
    }
    if (affected.length == 1) {
      _coalescer.flushStructural(
        nodeId: affected.single.nodeId,
        sessionId: affected.single.sessionId,
      );
    } else if (affected.isNotEmpty) {
      _coalescer.flushStructural();
    }
  }

  /// Marks `(nodeId, sessionId)` as loading older entries.
  void _applySetLoadingMoreBefore(
    String nodeId,
    String sessionId, {
    required bool loading,
    String? error,
  }) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;
    _mirrors[key] = cur.copyWith(
      loadingMoreBefore: loading,
      loadMoreError: error,
      clearLoadMoreError: error == null,
    );
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Prepends a deduplicated reverse-chronological catalog page returned by
  /// `session.entries.page`, reassembling multi-page prose `TextByteSlice`
  /// entries in place and flagging missing cursors or byte gaps (`ADR 0007 §4.3`).
  void _applyPrependOlderPage(
    String nodeId,
    String sessionId,
    SessionEntriesPageResult page,
  ) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;

    final prevOverlay =
        _catalogOverlays[key] ?? const PdaRemoteSessionCatalogOverlay();
    final nextMeta = Map<String, PdaRemoteCatalogEntryMeta>.of(
      prevOverlay.entryMetaById,
    );
    final reassemblers = _proseReassemblers.putIfAbsent(
      key,
      () => <String, TextSliceReassembler>{},
    );
    final existingEntries = List<HubRemoteTranscriptEntry>.of(cur.entries);
    final indexById = <String, int>{
      for (var i = 0; i < existingEntries.length; i++)
        if (existingEntries[i].id.isNotEmpty) existingEntries[i].id: i,
    };
    final missingCursorFault =
        page.hasMoreBefore && page.nextBeforeCursor == null;

    final prepended = <HubRemoteTranscriptEntry>[];
    for (final catEntry in page.entries) {
      final existingIdx = indexById[catEntry.id];
      final TextByteSlice? incomingSlice = switch (catEntry) {
        UserPromptCatalogEntry() => catEntry.textSlice,
        AssistantMessageCatalogEntry() => catEntry.textSlice,
        CompactionCatalogEntry() => catEntry.summarySlice,
        ChildCompletionCatalogEntry() => catEntry.summarySlice,
        _ => null,
      };
      final existingReassembler = reassemblers[catEntry.id];
      final isProseSliceContinuation =
          incomingSlice != null &&
          (!incomingSlice.isComplete ||
              incomingSlice.offsetBytes > 0 ||
              (existingReassembler != null && !existingReassembler.isComplete));
      if (existingIdx != null && !isProseSliceContinuation) {
        continue;
      }
      final projected = PdaCatalogProjection.catalogEntryToMirrorEntry(
        catEntry,
        metaOut: nextMeta,
        proseReassemblers: reassemblers,
        fallbackAgentId: cur.header?.agentId,
        forceIncompleteText: missingCursorFault,
        onAttachments: (entryId, attachments) {
          if (attachments.isEmpty) return;
          final map = _entryAttachments.putIfAbsent(
            key,
            () => <String, List<PdaEntryAttachmentSummary>>{},
          );
          map[entryId] = attachments;
        },
      );
      if (catEntry is ChildCompletionCatalogEntry &&
          catEntry.id.isNotEmpty &&
          existingIdx == null) {
        _recordEntryChildCompletion(key, catEntry.id, catEntry.toJson());
      }
      if (existingIdx != null) {
        existingEntries[existingIdx] = projected;
      } else {
        prepended.add(projected);
      }
    }

    if (!page.hasMoreBefore || missingCursorFault) {
      for (final reasmEntry in reassemblers.entries) {
        if (!reasmEntry.value.isComplete) {
          nextMeta[reasmEntry.key] =
              (nextMeta[reasmEntry.key] ?? const PdaRemoteCatalogEntryMeta())
                  .copyWith(isTextIncomplete: true);
        }
      }
    }

    final nextEntries = List<HubRemoteTranscriptEntry>.unmodifiable(
      <HubRemoteTranscriptEntry>[...prepended, ...existingEntries],
    );
    _catalogOverlays[key] = prevOverlay.copyWith(
      entryMetaById: Map<String, PdaRemoteCatalogEntryMeta>.unmodifiable(
        nextMeta,
      ),
    );
    _mirrors[key] = cur.copyWith(
      entries: nextEntries,
      hasMoreBefore: missingCursorFault ? false : page.hasMoreBefore,
      nextBeforeCursor: page.nextBeforeCursor,
      clearNextBeforeCursor: page.nextBeforeCursor == null,
      totalEntryCount: page.totalEntryCount,
      loadingMoreBefore: false,
      loadMoreError: missingCursorFault
          ? 'Pagination terminated early: missing nextBeforeCursor.'
          : null,
      clearLoadMoreError: !missingCursorFault,
    );
    _rebuildBranchIndex(key, nextEntries);
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Prepends a deduplicated page of older raw local transcript entries loaded
  /// from [LocalSessionStore] in chronological order.
  void _applyPrependLocalOlderEntries({
    required String nodeId,
    required String sessionId,
    required List<Map<String, Object?>> rawEntries,
    required CatalogPageCursor? nextBeforeCursor,
    required bool hasMoreBefore,
    required int totalEntryCount,
    bool settleColdEntries = false,
  }) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;

    final existingIds = <String>{
      for (final e in cur.entries)
        if (e.id.isNotEmpty) e.id,
    };
    final prepended = <HubRemoteTranscriptEntry>[];
    for (final raw in rawEntries) {
      var parsed = parseNormalizedTranscriptEntry(raw);
      if (parsed.id.isNotEmpty && !existingIds.add(parsed.id)) {
        continue;
      }
      if (settleColdEntries) {
        parsed = settleTranscriptEntry(
          parsed,
          mode: EntrySettleMode.coldRestore,
        );
      }
      prepended.add(parsed);
      _recordEntryAttachments(key, parsed.id, raw['attachments']);
      if (raw['type'] == 'child_completion' && parsed.id.isNotEmpty) {
        _recordEntryChildCompletion(key, parsed.id, raw);
      }
    }

    final nextEntries = List<HubRemoteTranscriptEntry>.unmodifiable(
      <HubRemoteTranscriptEntry>[...prepended, ...cur.entries],
    );
    _mirrors[key] = cur.copyWith(
      entries: nextEntries,
      hasMoreBefore: hasMoreBefore,
      nextBeforeCursor: nextBeforeCursor,
      clearNextBeforeCursor: nextBeforeCursor == null,
      totalEntryCount: math.max(totalEntryCount, nextEntries.length),
      loadingMoreBefore: false,
      clearLoadMoreError: true,
    );
    _rebuildBranchIndex(key, nextEntries);
    _touchLru(key);
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  static List<SubagentRecord> _parseSubagentsList(Object? raw) {
    if (raw is! List) return const <SubagentRecord>[];
    final out = <SubagentRecord>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = item.map((k, v) => MapEntry(k.toString(), v));
      final id = (map['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) continue;
      out.add(
        SubagentRecord(
          id: id,
          title: (map['title'] as String?)?.trim().isNotEmpty == true
              ? (map['title'] as String).trim()
              : null,
          description:
              (map['description'] as String?)?.trim().isNotEmpty == true
              ? (map['description'] as String).trim()
              : null,
          status: SubagentStatus.fromWire(map['status'] as String?),
          parentToolCallId:
              (map['parentToolCallId'] as String?)?.trim().isNotEmpty == true
              ? (map['parentToolCallId'] as String).trim()
              : null,
          cwd: (map['cwd'] as String?)?.trim().isNotEmpty == true
              ? (map['cwd'] as String).trim()
              : null,
          startedAt: map['startedAt'] as String?,
          completedAt: map['completedAt'] as String?,
          entryCount: map['entryCount'] is num
              ? (map['entryCount']! as num).toInt().clamp(0, 1 << 30)
              : 0,
        ),
      );
    }
    return List<SubagentRecord>.unmodifiable(out);
  }

  static List<SubagentRecord> _settleRunningSubagents(
    List<SubagentRecord> subagents,
    SubagentStatus terminal,
  ) {
    if (subagents.isEmpty || !subagents.any((s) => s.status.isRunning)) {
      return subagents;
    }
    return List<SubagentRecord>.unmodifiable(<SubagentRecord>[
      for (final s in subagents)
        s.status.isRunning ? s.copyWith(status: terminal) : s,
    ]);
  }
}
