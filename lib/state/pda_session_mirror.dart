import 'package:polyglot_core/polyglot_core.dart';

/// Pure-Dart remote session mirror store for Polyglot PDA (ADR 0011).
///
/// Tracks per-session snapshots, ordered `session.delta` updates guarded by
/// [SessionSyncTracker], pending remote approvals (`approval.requested` /
/// `approval.resolved`), and paginated reverse-chronological history without
/// coupling to any Flutter UI or desktop `SessionController`.
final class PdaSessionMirrorStore {
  PdaSessionMirrorStore({
    this.findKnownSessionHeader,
    this.onRequestResync,
    this.onChanged,
    DateTime Function()? clock,
    this.resyncStallTimeout = const Duration(seconds: 3),
  }) : _clock = clock ?? DateTime.now;

  final HubRemoteSession? Function(String nodeId, String sessionId)?
  findKnownSessionHeader;
  final void Function(String nodeId, String sessionId, int fromSeq)?
  onRequestResync;
  final void Function()? onChanged;
  final DateTime Function() _clock;

  /// Maximum duration a session may remain stuck in `awaitingResync` while
  /// newer out-of-order `session.delta` frames arrive before escalating to a
  /// full `session.snapshot` (`fromSeq == 0`) recovery request.
  final Duration resyncStallTimeout;

  final Map<String, RemoteSessionMirror> _mirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, SessionSyncTracker> _trackers =
      <String, SessionSyncTracker>{};
  final Map<String, DateTime> _resyncRequestedAt = <String, DateTime>{};

  static String mirrorKey(String nodeId, String sessionId) =>
      '$nodeId::$sessionId';

  Map<String, RemoteSessionMirror> get mirrors =>
      Map<String, RemoteSessionMirror>.unmodifiable(_mirrors);

  RemoteSessionMirror? mirrorFor(String nodeId, String sessionId) =>
      _mirrors[mirrorKey(nodeId, sessionId)];

  List<RemoteSessionMirror> get subscribedMirrors => _mirrors.values
      .where((m) => m.isSubscribed)
      .toList(growable: false);

  SessionSyncTracker _trackerFor(String key, {int initialSeq = 0}) =>
      _trackers.putIfAbsent(
        key,
        () => SessionSyncTracker(initialSeq: initialSeq),
      );

  /// Marks `(nodeId, sessionId)` subscribed locally and returns the `fromSeq`
  /// cursor when resuming an existing mirror, or `null` for a fresh snapshot.
  int? markSubscribed(String nodeId, String sessionId) {
    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final knownHeader = findKnownSessionHeader?.call(nodeId, sessionId);
    final tracker = _trackerFor(key, initialSeq: existing?.lastSeq ?? 0);
    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: existing?.header ?? knownHeader,
              isSubscribed: true,
            );
    onChanged?.call();
    return (existing != null && tracker.lastSeq > 0) ? tracker.lastSeq : null;
  }

  /// Returns true when `(nodeId, sessionId)` is currently waiting for a
  /// catch-up replay or authoritative snapshot after a gap or reconnect.
  bool isAwaitingResync(String nodeId, String sessionId) =>
      _trackers[mirrorKey(nodeId, sessionId)]?.awaitingResync ?? false;

  /// Clears in-flight resync status when the Hub/Node confirms `up_to_date`.
  ///
  /// When [sessionId] is omitted by the Hub's generic `ack(detail: up_to_date)`
  /// frame, clears all awaiting-resync trackers belonging to [nodeId] so a
  /// reconnect `up_to_date` ack can never deadlock subsequent delta ingestion.
  void handleSubscribeUpToDate(String nodeId, String sessionId) {
    if (nodeId.isEmpty) return;
    if (sessionId.isNotEmpty) {
      final key = mirrorKey(nodeId, sessionId);
      _trackers[key]?.markUpToDate();
      _resyncRequestedAt.remove(key);
      return;
    }
    final prefix = '$nodeId::';
    for (final entry in _trackers.entries) {
      if (entry.key.startsWith(prefix)) {
        entry.value.markUpToDate();
        _resyncRequestedAt.remove(entry.key);
      }
    }
  }

  /// Marks every tracked mirror for `fromSeq` catch-up after a reconnect.
  void beginReconnectResyncAll() {
    final now = _clock();
    for (final entry in _trackers.entries) {
      entry.value.beginReconnectResync();
      _resyncRequestedAt[entry.key] = now;
    }
  }

  /// Returns subscribed `(nodeId, sessionId, fromSeq)` targets for a single
  /// [nodeId] (e.g. when a remote Node reconnects and the Hub resets its
  /// per-node subscription table).
  List<({String nodeId, String sessionId, int? fromSeq})>
  resubscribeTargetsForNode(String nodeId) {
    if (nodeId.isEmpty) return const [];
    final targets = <({String nodeId, String sessionId, int? fromSeq})>[];
    for (final entry in _mirrors.entries) {
      final mirror = entry.value;
      if (!mirror.isSubscribed || mirror.nodeId != nodeId) continue;
      final tracker = _trackers[entry.key];
      final seq = tracker?.lastSeq ?? mirror.lastSeq;
      targets.add((
        nodeId: mirror.nodeId,
        sessionId: mirror.sessionId,
        fromSeq: seq > 0 ? seq : null,
      ));
    }
    return targets;
  }

  /// Returns `(nodeId, sessionId, fromSeq)` entries to resubscribe after a
  /// transport reconnect.
  List<({String nodeId, String sessionId, int? fromSeq})>
  resubscribeTargets() {
    final targets = <({String nodeId, String sessionId, int? fromSeq})>[];
    for (final entry in _mirrors.entries) {
      final mirror = entry.value;
      if (!mirror.isSubscribed) continue;
      final tracker = _trackers[entry.key];
      final seq = tracker?.lastSeq ?? mirror.lastSeq;
      targets.add((
        nodeId: mirror.nodeId,
        sessionId: mirror.sessionId,
        fromSeq: seq > 0 ? seq : null,
      ));
    }
    return targets;
  }

  void clear() {
    _mirrors.clear();
    _trackers.clear();
    _resyncRequestedAt.clear();
    onChanged?.call();
  }

  static const Set<String> _streamableTextEntryTypes = <String>{
    'assistant',
    'assistant_message',
    'agent_message',
    'thought',
    'agent_thought',
  };

  /// Keeps mirror headers synchronized with `node.inventory` broadcasts.
  void syncHeadersFromInventory(
    String nodeId,
    List<HubRemoteSession> sessions,
  ) {
    final byId = <String, HubRemoteSession>{
      for (final s in sessions) s.id: s,
    };
    var changed = false;
    for (final entry in _mirrors.entries.toList()) {
      final mirror = entry.value;
      if (mirror.nodeId != nodeId) continue;
      final incoming = byId[mirror.sessionId];
      if (incoming == null) continue;
      final prev = mirror.header;
      final shouldSettle =
          (incoming.status == 'idle' || incoming.status == 'error') &&
          mirror.entries.any(
            (e) =>
                e.isStreaming ||
                (e.type == 'local_shell' && e.isRunning) ||
                (e.type == 'tool_call' &&
                    (e.status == 'in_progress' || e.status == 'pending')),
          );
      final headerUnchanged =
          prev != null &&
          prev.title == incoming.title &&
          prev.status == incoming.status &&
          prev.workspacePath == incoming.workspacePath &&
          prev.agentId == incoming.agentId &&
          prev.currentModelLabel == incoming.currentModelLabel;
      if (headerUnchanged && !shouldSettle) {
        continue;
      }
      if (shouldSettle) {
        final entries = List<HubRemoteTranscriptEntry>.of(mirror.entries);
        _settleOpenEntries(entries, failed: incoming.status == 'error');
        _mirrors[entry.key] = mirror.copyWith(
          header: incoming,
          entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
        );
      } else {
        _mirrors[entry.key] = mirror.copyWith(header: incoming);
      }
      changed = true;
    }
    if (changed) {
      onChanged?.call();
    }

    // Self-heal silently dropped Hub subscriptions: if `node.inventory`
    // advertises a higher entry count than our subscribed mirror has observed,
    // trigger a throttled `fromSeq` catch-up (with cooldown to avoid races
    // with normal 16 ms delta coalescing).
    final now = _clock();
    for (final entry in _mirrors.entries.toList()) {
      final mirror = entry.value;
      if (!mirror.isSubscribed || mirror.nodeId != nodeId) continue;
      final incoming = byId[mirror.sessionId];
      if (incoming == null) continue;
      final knownTotal =
          (mirror.totalEntryCount ?? 0) > mirror.entries.length
          ? mirror.totalEntryCount!
          : mirror.entries.length;
      if (incoming.entryCount > knownTotal && mirror.lastSeq > 0) {
        final lastReq = _resyncRequestedAt[entry.key];
        if (lastReq == null || now.difference(lastReq) >= resyncStallTimeout) {
          _resyncRequestedAt[entry.key] = now;
          final tracker = _trackers[entry.key];
          onRequestResync?.call(
            nodeId,
            mirror.sessionId,
            tracker?.lastSeq ?? mirror.lastSeq,
          );
        }
      }
    }
  }

  /// Applies an authoritative `session.snapshot` envelope.
  void handleSessionSnapshot(HubEnvelope env) {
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

    final key = mirrorKey(nodeId, sessionId);
    final existing = _mirrors[key];
    final header = headerMap.isNotEmpty
        ? HubRemoteSession.fromJson(headerMap, fallbackNodeId: nodeId)
        : (existing?.header ?? findKnownSessionHeader?.call(nodeId, sessionId));

    final rawEntries = env.payload['entries'];
    final entries = rawEntries is List
        ? rawEntries
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteTranscriptEntry.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : const <HubRemoteTranscriptEntry>[];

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

    _mirrors[key] =
        (existing ?? RemoteSessionMirror(nodeId: nodeId, sessionId: sessionId))
            .copyWith(
              header: header,
              entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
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
    onChanged?.call();
  }

  /// Applies an incremental `session.delta` envelope with `seq` gap detection.
  void handleSessionDelta(HubEnvelope env) {
    final nodeId = (env.payload['nodeId'] as String?) ?? env.nodeId ?? '';
    final sessionId = (env.payload['sessionId'] as String?) ?? '';
    if (nodeId.isEmpty || sessionId.isEmpty) return;

    final key = mirrorKey(nodeId, sessionId);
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
            onRequestResync?.call(nodeId, sessionId, 0);
          }
          return;
        case DeltaIngestKind.requestResync:
          _resyncRequestedAt[key] = _clock();
          onRequestResync?.call(
            nodeId,
            sessionId,
            decision.fromSeq ?? tracker.lastSeq,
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
    var appendedNewEntries = 0;
    var header = existing.header;
    var configOptions = existing.configOptions;

    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      switch (op['op']) {
        case 'entry_append':
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final parsed = HubRemoteTranscriptEntry.fromJson(
              entryRaw.map((k, v) => MapEntry(k.toString(), v)),
            );
            final existingIdx = entries.indexWhere((e) => e.id == parsed.id);
            if (existingIdx >= 0) {
              entries[existingIdx] = parsed;
            } else {
              for (var i = 0; i < entries.length; i++) {
                final prev = entries[i];
                if (prev.isStreaming &&
                    _streamableTextEntryTypes.contains(prev.type)) {
                  entries[i] = prev.copyWith(isStreaming: false);
                }
              }
              entries.add(parsed);
              appendedNewEntries++;
            }
          }
        case 'text_append':
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final isStreaming = op['isStreaming'] as bool?;
          if (entryId != null) {
            final idx = entries.indexWhere((e) => e.id == entryId);
            if (idx >= 0) {
              entries[idx] = entries[idx].copyWith(
                text: '${entries[idx].text}$delta',
                isStreaming: isStreaming ?? entries[idx].isStreaming,
              );
            }
          }
        case 'entry_finalize':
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
                entries[idx] = _finalizeLocalShell(
                  cur,
                  exitCode: exitCode,
                  durationMs: durationMs,
                );
              } else {
                entries[idx] = cur.copyWith(isStreaming: false);
              }
            }
          }
        case 'tool_call_patch':
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final idx = entries.lastIndexWhere(
            (e) =>
                (entryId != null && e.id == entryId) ||
                (toolCallId != null && e.toolCallId == toolCallId),
          );
          if (idx >= 0) {
            final cur = entries[idx];
            final termDelta = op['terminalOutputDelta'] as String?;
            var nextOutput = cur.output;
            if (termDelta != null && termDelta.isNotEmpty) {
              nextOutput = '${cur.output ?? ''}$termDelta';
            } else if (op['rawOutput'] is String &&
                (op['rawOutput']! as String).isNotEmpty) {
              nextOutput = op['rawOutput']! as String;
            }
            entries[idx] = cur.copyWith(
              title: op['title'] is String ? op['title']! as String : null,
              status: op['status'] is String ? op['status']! as String : null,
              output: nextOutput,
              isStreaming: op['status'] == 'completed' ||
                      op['status'] == 'failed'
                  ? false
                  : cur.isStreaming,
            );
          }
        case 'config_options_replace':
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
        case 'entry_update':
          final entryId = op['entryId'] as String?;
          final entryRaw = op['entry'];
          if (entryRaw is Map) {
            final parsed = HubRemoteTranscriptEntry.fromJson(
              entryRaw.map((k, v) => MapEntry(k.toString(), v)),
            );
            final targetId = entryId ?? parsed.id;
            final idx = entries.indexWhere((e) => e.id == targetId);
            if (idx >= 0) {
              entries[idx] = parsed;
            } else {
              entries.add(parsed);
            }
          }
        case 'title_update':
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null && nextTitle.isNotEmpty) {
            header =
                (header ??
                        HubRemoteSession(
                          id: sessionId,
                          nodeId: nodeId,
                          title: nextTitle,
                          agentId: '',
                          status: 'idle',
                        ))
                    .copyWith(
                      title: nextTitle,
                      entryCount: entries.length,
                      updatedAt: DateTime.now().toUtc(),
                    );
          }
        case 'status_update':
          final nextStatus = op['status'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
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
          if (nextStatus == 'idle' || nextStatus == 'error') {
            _settleOpenEntries(entries, failed: nextStatus == 'error');
          }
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

    _mirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      configOptions: configOptions,
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
      totalEntryCount: effectiveTotal,
    );
    onChanged?.call();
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
    toolCallId: cur.toolCallId,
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
  }) {
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.type == 'local_shell' && entry.isRunning) {
        entries[i] = _finalizeLocalShell(entry);
      } else if (entry.type == 'tool_call' &&
          (entry.isStreaming ||
              entry.status == 'in_progress' ||
              entry.status == 'pending')) {
        entries[i] = entry.copyWith(
          isStreaming: false,
          status: failed ? 'failed' : 'completed',
        );
      } else if (entry.isStreaming) {
        entries[i] = entry.copyWith(isStreaming: false);
      }
    }
  }

  /// Handles `approval.requested` / `approval.request`.
  void handleApprovalRequested(HubEnvelope env) {
    final req = HubRemoteApprovalRequest.fromJson(
      env.payload,
      fallbackNodeId: env.nodeId ?? '',
    );
    if (req.approvalId.isEmpty || req.nodeId.isEmpty || req.sessionId.isEmpty) {
      return;
    }
    final key = mirrorKey(req.nodeId, req.sessionId);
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
    onChanged?.call();
  }

  /// Handles `approval.resolved` across all mirrors.
  void handleApprovalResolved(HubEnvelope env) {
    final approvalId = (env.payload['approvalId'] as String?) ?? '';
    if (approvalId.isEmpty) return;
    var changed = false;
    for (final entry in _mirrors.entries.toList()) {
      final before = entry.value.pendingApprovals;
      final after = before
          .where((a) => a.approvalId != approvalId)
          .toList(growable: false);
      if (after.length != before.length) {
        _mirrors[entry.key] = entry.value.copyWith(pendingApprovals: after);
        changed = true;
      }
    }
    if (changed) {
      onChanged?.call();
    }
  }

  /// Marks `(nodeId, sessionId)` as loading older entries.
  void setLoadingMoreBefore(
    String nodeId,
    String sessionId, {
    required bool loading,
    String? error,
  }) {
    final key = mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;
    _mirrors[key] = cur.copyWith(
      loadingMoreBefore: loading,
      loadMoreError: error,
      clearLoadMoreError: error == null,
    );
    onChanged?.call();
  }

  /// Prepends a deduplicated reverse-chronological page returned by
  /// `session.entries.page`.
  void prependOlderPage(
    String nodeId,
    String sessionId,
    RemoteSessionEntriesPage page,
  ) {
    final key = mirrorKey(nodeId, sessionId);
    final cur = _mirrors[key];
    if (cur == null) return;
    final existingIds = <String>{
      for (final e in cur.entries)
        if (e.id.isNotEmpty) e.id,
    };
    final prepended = <HubRemoteTranscriptEntry>[
      for (final e in page.entries)
        if (e.id.isEmpty || !existingIds.contains(e.id)) e,
    ];
    _mirrors[key] = cur.copyWith(
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(<HubRemoteTranscriptEntry>[
        ...prepended,
        ...cur.entries,
      ]),
      hasMoreBefore: page.hasMoreBefore,
      oldestSeq: page.oldestSeq,
      clearOldestSeq: page.oldestSeq == null,
      totalEntryCount: page.totalEntryCount ?? cur.totalEntryCount,
      loadingMoreBefore: false,
      clearLoadMoreError: true,
    );
    onChanged?.call();
  }
}
