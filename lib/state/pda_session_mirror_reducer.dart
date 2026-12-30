part of 'pda_session_mirror.dart';

extension _PdaSessionMirrorReducer on PdaSessionMirrorStore {
  /// Applies an authoritative `session.snapshot` envelope.
  void _applySessionSnapshot(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final nodeId = env.nodeId ?? (headerMap['nodeId'] as String?) ?? '';
    final sessionId =
        (headerMap['id'] as String?) ??
        (env.payload['sessionId'] as String?) ??
        '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : (existing?.header ?? findKnownSessionHeader?.call(nodeId, sessionId));

    final rawEntries = env.payload['entries'];
    final entries = <HubRemoteTranscriptEntry>[];
    final snapshotChildCompletions = <String, PdaChildCompletionEntry>{};
    if (rawEntries is List) {
      for (final raw in rawEntries) {
        if (raw is! Map) continue;
        final map = raw.map((k, v) => MapEntry(k.toString(), v));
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

    final hasMoreBefore = env.payload['hasMoreBefore'] == true;
    final oldestSeq = env.payload['oldestSeq'] is num
        ? (env.payload['oldestSeq']! as num).toInt()
        : null;
    final totalEntryCount = env.payload['totalEntryCount'] is num
        ? (env.payload['totalEntryCount']! as num).toInt()
        : entries.length;

    final rawActivity =
        (headerMap['activityState'] as String?) ??
        (env.payload['activityState'] as String?) ??
        (header?.status == 'error' ? 'error' : 'idle');
    final queuedPrompts = PdaSessionMirrorStore._parseQueuedPrompts(env.payload['queuedPrompts']);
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
    final parsedSideBranches = PdaSideBranch.listFromJson(
      env.payload['sideBranches'],
    );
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
              configOptions: configOptions,
              pendingApprovals: parsedApprovals,
              lastSeq: seq,
              isSubscribed: true,
              hasMoreBefore: hasMoreBefore,
              oldestSeq: oldestSeq,
              clearOldestSeq: oldestSeq == null,
              totalEntryCount: totalEntryCount,
              loadingMoreBefore: false,
              clearLoadMoreError: true,
            );
    _rebuildBranchIndex(key, unmodifiableEntries);
    PdaDiagnosticsLog.instance.debug(
      'sync',
      'Snapshot applied ($nodeId/$sessionId, seq=$seq, entries=${entries.length}, branches=${parsedSideBranches.length})',
    );
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }

  /// Applies an incremental `session.delta` envelope with `seq` gap detection.
  void _applySessionDelta(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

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
    final int seq;
    if (rawSeq is num && rawSeq.toInt() > 0) {
      final incomingSeq = rawSeq.toInt();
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
        return;
      }
      final decision = tracker.ingestDelta(incomingSeq);
      switch (decision.kind) {
        case DeltaIngestKind.ignoreDuplicate:
          return;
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
          return;
        case DeltaIngestKind.requestResync:
          _resyncRequestedAt[key] = _clock();
          final fromSeq = decision.fromSeq ?? tracker.lastSeq;
          PdaDiagnosticsLog.instance.warn(
            'sync',
            'Session $nodeId/$sessionId delta seq gap (incoming=$incomingSeq, local=${tracker.lastSeq}); requesting catch-up fromSeq=$fromSeq',
          );
          onRequestResync?.call(
            nodeId,
            sessionId,
            fromSeq,
          );
          return;
        case DeltaIngestKind.apply:
          _resyncRequestedAt.remove(key);
          seq = incomingSeq;
      }
    } else {
      seq = existing.lastSeq;
    }

    final rawOps = env.payload['ops'];
    if (rawOps is! List) return;

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
    final branchStage = _branchIndexFor(key).beginDelta();
    var rebuildBranchIndexOnExit = false;
    var appendedNewEntries = 0;
    var header = existing.header;
    var configOptions = existing.configOptions;
    var runtimeState =
        _runtimeStates[key] ?? const PdaSessionRuntimeState();
    final prevCompacting = runtimeState.compactionInProgress;
    var effectiveBgToolCallIds = runtimeState.runningBackgroundToolCallIds;
    final preParsedBgTasks = <int, List<PdaBackgroundTask>>{};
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
        preParsedBgTasks[i] = nextTasks;
        effectiveBgToolCallIds =
            PdaSessionRuntimeState.collectRunningBackgroundToolCallIds(
              nextTasks,
            );
      }
    }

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
              appendedNewEntries++;
            }
            if (parsed.type == 'compaction' &&
                isMainlineTranscriptEntry(parsed)) {
              runtimeState = runtimeState.copyWith(
                compactionInProgress: entries.any(
                  isMainlineCompactionEntryActive,
                ),
              );
            }
          }
        case HubDeltaOpKind.textAppend:
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final isStreaming = op['isStreaming'] as bool?;
          if (entryId != null) {
            final idx = entries.lastIndexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              final prev = entries[idx];
              final updated = prev.copyWith(
                text: '${prev.text}$delta',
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
                final updated = _finalizeLocalShell(
                  cur,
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
                if (cur.type == 'compaction' &&
                    isMainlineTranscriptEntry(cur)) {
                  runtimeState = runtimeState.copyWith(
                    compactionInProgress: entries.any(
                      isMainlineCompactionEntryActive,
                    ),
                  );
                }
              }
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
        case HubDeltaOpKind.configOptionsReplace:
          final rawOpts = op['configOptions'];
          if (rawOpts is List) {
            configOptions = List<HubRemoteConfigOption>.unmodifiable(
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
            runtimeState = runtimeState.copyWith(
              availableCommands: PdaSessionMirrorStore._parseCommands(op['commands']),
            );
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
                rebuildBranchIndexOnExit = true;
              } else {
                branchStage.upsert(parsed, previous: prev);
              }
            } else {
              entries.add(parsed);
              branchStage.upsert(parsed);
            }
            if (parsed.type == 'compaction' &&
                isMainlineTranscriptEntry(parsed)) {
              runtimeState = runtimeState.copyWith(
                compactionInProgress: entries.any(
                  isMainlineCompactionEntryActive,
                ),
              );
            }
          }
        case HubDeltaOpKind.usageUpdate:
          if (hasUsageCompactionFlag(op['usage'])) {
            runtimeState = runtimeState.copyWith(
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
            header =
                (header ??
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
            header =
                (header ??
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
              : runtimeState.activityState;
          runtimeState = runtimeState.copyWith(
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
            rebuildBranchIndexOnExit = true;
          }
        case HubDeltaOpKind.queueReplace:
          final nextQueue = PdaSessionMirrorStore._parseQueuedPrompts(op['queuedPrompts']);
          final nextPaused = op['isPaused'] == true;
          final nextReason = (op['pauseReason'] as String?)?.trim();
          runtimeState = runtimeState.copyWith(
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
          runtimeState = runtimeState.copyWith(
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
            runtimeState = runtimeState.copyWith(plan: nextPlan);
          }
        case HubDeltaOpKind.sideBranchesReplace:
          final rawBranches = op['sideBranches'];
          if (rawBranches == null || rawBranches is List) {
            runtimeState = runtimeState.copyWith(
              sideBranches: PdaSideBranch.listFromJson(rawBranches),
            );
          }
        case HubDeltaOpKind.backgroundTasksReplace:
          final reconciled = preParsedBgTasks[opIndex];
          if (reconciled != null) {
            runtimeState = runtimeState.copyWith(backgroundTasks: reconciled);
          }
        case HubDeltaOpKind.goalUpdate:
        case HubDeltaOpKind.affinitiesReplace:
        case HubDeltaOpKind.mainlineReset:
        case HubDeltaOpKind.mainlineUndoReset:
        case HubDeltaOpKind.branchHandlesReplace:
          // Not rendered directly on mobile mirror state.
          break;
      }
    }

    final nextTotal =
        (existing.totalEntryCount ?? existing.entries.length) +
        appendedNewEntries;
    final effectiveTotal = nextTotal > entries.length
        ? nextTotal
        : entries.length;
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
    _runtimeStates[key] = runtimeState;
    _mirrors[key] = existing.copyWith(
      header: header,
      entries: nextEntries,
      configOptions: configOptions,
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
      totalEntryCount: effectiveTotal,
    );
    if (rebuildBranchIndexOnExit) {
      _rebuildBranchIndex(key, nextEntries);
    } else if (entriesChanged) {
      branchStage.commit();
    }
    final compactionChanged =
        runtimeState.compactionInProgress != prevCompacting;
    if (!compactionChanged &&
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(rawOps)) {
      _coalescer.scheduleStreaming(nodeId, sessionId);
    } else {
      _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
    }
  }

  static HubRemoteTranscriptEntry _finalizeLocalShell(
    HubRemoteTranscriptEntry cur, {
    int? exitCode,
    int? durationMs,
  }) => HubRemoteTranscriptEntry(
    id: cur.id,
    type: cur.type,
    timestamp: cur.timestamp,
    text: cur.text,
    isStreaming: false,
    agentId: cur.agentId,
    modelLabel: cur.modelLabel,
    title: cur.title,
    status: cur.status,
    kind: cur.kind,
    command: cur.command,
    output: cur.output,
    error: cur.error,
    toolCallId: cur.toolCallId,
    rawInput: cur.rawInput,
    diffFiles: cur.diffFiles,
    diffs: cur.diffs,
    senderDeviceName: cur.senderDeviceName,
    workingDirectory: cur.workingDirectory,
    stdout: cur.stdout,
    stderr: cur.stderr,
    exitCode: exitCode ?? cur.exitCode,
    isRunning: false,
    sharedWithAgent: cur.sharedWithAgent,
    contextDelivered: cur.contextDelivered,
    durationMs: durationMs ?? cur.durationMs,
    branchId: cur.branchId,
    detached: cur.detached,
    summaryOfBranchId: cur.summaryOfBranchId,
    mergeGroupId: cur.mergeGroupId,
    landedBy: cur.landedBy,
    landedTrace: cur.landedTrace,
  );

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

  /// Handles `approval.resolved` across all mirrors.
  void _applyApprovalResolved(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?) ?? '';
    if (approvalId.isEmpty) return;
    final affected = <({String nodeId, String sessionId})>[];
    for (final entry in _mirrors.entries.toList()) {
      final before = entry.value.pendingApprovals;
      final after = before
          .where((a) => a.approvalId != approvalId)
          .toList(growable: false);
      if (after.length != before.length) {
        _mirrors[entry.key] = entry.value.copyWith(pendingApprovals: after);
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

  /// Prepends a deduplicated reverse-chronological page returned by
  /// `session.entries.page`.
  void _applyPrependOlderPage(
    String nodeId,
    String sessionId,
    RemoteSessionEntriesPage page,
  ) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;
    final existingIds = <String>{
      for (final e in cur.entries)
        if (e.id.isNotEmpty) e.id,
    };
    for (final raw in page.rawEntries) {
      final id = (raw['id'] as String?) ?? '';
      if (id.isEmpty || existingIds.contains(id)) continue;
      _recordEntryAttachments(key, id, raw['attachments']);
      _recordEntryChildCompletion(key, id, raw);
    }
    final normalizedPageEntries =
        page.rawEntries.length == page.entries.length &&
            page.rawEntries.isNotEmpty
        ? page.rawEntries
              .map(parseNormalizedTranscriptEntry)
              .toList(growable: false)
        : page.entries;
    final prepended = <HubRemoteTranscriptEntry>[
      for (final e in normalizedPageEntries)
        if (e.id.isEmpty || !existingIds.contains(e.id)) e,
    ];
    final nextEntries = List<HubRemoteTranscriptEntry>.unmodifiable(
      <HubRemoteTranscriptEntry>[...prepended, ...cur.entries],
    );
    _mirrors[key] = cur.copyWith(
      entries: nextEntries,
      hasMoreBefore: page.hasMoreBefore,
      oldestSeq: page.oldestSeq,
      clearOldestSeq: page.oldestSeq == null,
      totalEntryCount: page.totalEntryCount ?? cur.totalEntryCount,
      loadingMoreBefore: false,
      clearLoadMoreError: true,
    );
    _rebuildBranchIndex(key, nextEntries);
    _coalescer.flushStructural(nodeId: nodeId, sessionId: sessionId);
  }
}
