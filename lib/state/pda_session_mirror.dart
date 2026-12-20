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
  });

  final HubRemoteSession? Function(String nodeId, String sessionId)?
  findKnownSessionHeader;
  final void Function(String nodeId, String sessionId, int fromSeq)?
  onRequestResync;
  final void Function()? onChanged;

  final Map<String, RemoteSessionMirror> _mirrors =
      <String, RemoteSessionMirror>{};
  final Map<String, SessionSyncTracker> _trackers =
      <String, SessionSyncTracker>{};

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

  /// Clears in-flight resync status when the Hub/Node confirms `up_to_date`.
  void handleSubscribeUpToDate(String nodeId, String sessionId) {
    if (nodeId.isEmpty || sessionId.isEmpty) return;
    _trackers[mirrorKey(nodeId, sessionId)]?.markUpToDate();
  }

  /// Marks every tracked mirror for `fromSeq` catch-up after a reconnect.
  void beginReconnectResyncAll() {
    for (final tracker in _trackers.values) {
      tracker.beginReconnectResync();
    }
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
      final decision = tracker.ingestDelta(incomingSeq);
      switch (decision.kind) {
        case DeltaIngestKind.ignoreDuplicate:
        case DeltaIngestKind.awaitingResync:
          return;
        case DeltaIngestKind.requestResync:
          onRequestResync?.call(
            nodeId,
            sessionId,
            decision.fromSeq ?? tracker.lastSeq,
          );
          return;
        case DeltaIngestKind.apply:
          seq = incomingSeq;
      }
    } else {
      seq = existing.lastSeq;
    }

    final rawOps = env.payload['ops'];
    if (rawOps is! List) return;

    final entries = List<HubRemoteTranscriptEntry>.of(existing.entries);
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

    if (header != null && header.entryCount != entries.length) {
      header = header.copyWith(entryCount: entries.length);
    }

    _mirrors[key] = existing.copyWith(
      header: header,
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(entries),
      configOptions: configOptions,
      lastSeq: seq > existing.lastSeq ? seq : existing.lastSeq,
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
