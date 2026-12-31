import 'dart:math' as math;

import 'package:polyglot_core/polyglot_core.dart';

import 'local_session_index.dart';
import 'local_session_record.dart';

/// Returns `true` when [session] should be counted in a node's
/// `runningSessionCount` (matching `HubClientTransport` semantics).
bool isSessionCountedAsRunning(HubRemoteSession session) =>
    session.status == 'running' ||
    session.status == 'connecting' ||
    session.status == 'needsPermission' ||
    session.status == 'needs_permission';

/// Counts sessions in [sessions] that qualify for `runningSessionCount`.
int countRunningHubSessions(Iterable<HubRemoteSession> sessions) =>
    sessions.where(isSessionCountedAsRunning).length;

/// Returns a copy of [session] with [updatedAt] replaced by the store's
/// authoritative timestamp.
HubRemoteSession withAuthoritativeUpdatedAt(
  HubRemoteSession session,
  DateTime updatedAt,
) => _rebuildSession(session, updatedAt: updatedAt);

/// Reconciles an incoming engine session header against persisted store-owned
/// fields (`updatedAt`, `pinned`, and `customTitle` override), falling back to
/// lightweight [indexEntry] metadata when the full record is cold on disk.
HubRemoteSession reconcileLocalSessionHeader(
  HubRemoteSession session,
  LocalSessionRecord? record, {
  LocalSessionIndexEntry? indexEntry,
}) {
  if (record != null) {
    return _rebuildSession(
      session,
      title: record.authoritativeCustomTitle ?? session.title,
      pinned: record.pinned,
      updatedAt: record.hasAuthoritativeTimestamp
          ? record.sortTimestamp()
          : session.updatedAt,
    );
  }
  if (indexEntry != null) {
    return _rebuildSession(
      session,
      title: indexEntry.authoritativeCustomTitle ?? session.title,
      pinned: indexEntry.pinned,
      updatedAt: indexEntry.hasAuthoritativeTimestamp
          ? indexEntry.sortTimestamp()
          : session.updatedAt,
    );
  }
  return session;
}

/// Reconciles an incoming `node.inventory` snapshot against persisted
/// [LocalSessionRecord] and lightweight [LocalSessionIndexEntry] ownership
/// (`updatedAt`, `pinned`, `customTitle`), preserves cold un-hydrated sessions
/// present in [indexEntries], preserves previously advertised metadata and
/// `agents` when omitted by incremental `acpd-core` broadcasts
/// (`hasAgentsField == false`), and recomputes `runningSessionCount` and
/// `pendingApprovalCount`.
///
/// Sessions are returned sorted newest-first with a deterministic ID
/// tie-breaker.
HubNodeInfo reconcileLocalNodeInventory(
  HubNodeInfo incoming,
  Map<String, LocalSessionRecord> records, {
  Map<String, LocalSessionIndexEntry> indexEntries =
      const <String, LocalSessionIndexEntry>{},
  HubNodeInfo? previous,
  required bool hasAgentsField,
  Map<String, Map<String, String>> pendingApprovalsBySession =
      const <String, Map<String, String>>{},
}) {
  final resolvedNodeId = incoming.nodeId.isNotEmpty
      ? incoming.nodeId
      : (previous?.nodeId ?? '');
  final seenIds = <String>{};
  final reconciled = <HubRemoteSession>[];

  HubRemoteSession mergeApprovals(HubRemoteSession base) {
    final tracked = pendingApprovalsBySession[base.id];
    if (tracked == null || tracked.isEmpty) return base;
    final hasPerm =
        base.hasPendingPermission ||
        _hasApprovalKind(tracked, isQuestion: false);
    final hasQuest =
        base.hasPendingQuestion || _hasApprovalKind(tracked, isQuestion: true);
    if (hasPerm == base.hasPendingPermission &&
        hasQuest == base.hasPendingQuestion) {
      return base;
    }
    return _rebuildSession(
      base,
      hasPendingPermission: hasPerm,
      hasPendingQuestion: hasQuest,
    );
  }

  for (final raw in incoming.sessions) {
    seenIds.add(raw.id);
    final base = reconcileLocalSessionHeader(
      raw,
      records[raw.id],
      indexEntry: indexEntries[raw.id],
    );
    reconciled.add(mergeApprovals(base));
  }

  // Preserve cold un-hydrated persisted sessions that are absent from
  // `acpd-core`'s in-memory `node.inventory` so they never vanish from Home
  // or Relay Hub inventories.
  for (final entry in indexEntries.values) {
    if (seenIds.contains(entry.sessionId)) continue;
    final coldHeader = entry.toHubRemoteSession(nodeId: resolvedNodeId);
    reconciled.add(mergeApprovals(coldHeader));
  }

  DateTime ts(HubRemoteSession s) =>
      s.updatedAt?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  reconciled.sort((a, b) {
    final cmp = ts(b).compareTo(ts(a));
    return cmp != 0 ? cmp : a.id.compareTo(b.id);
  });
  final preservedAgents = hasAgentsField
      ? incoming.agents
      : (previous?.agents ?? incoming.agents);
  return HubNodeInfo(
    nodeId: resolvedNodeId,
    deviceId: incoming.deviceId.isNotEmpty
        ? incoming.deviceId
        : (previous?.deviceId ?? ''),
    name: incoming.name.isNotEmpty ? incoming.name : (previous?.name ?? ''),
    kind: incoming.kind.isNotEmpty
        ? incoming.kind
        : (previous?.kind ?? 'local'),
    platform: incoming.platform.isNotEmpty
        ? incoming.platform
        : (previous?.platform ?? ''),
    arch: incoming.arch.isNotEmpty ? incoming.arch : (previous?.arch ?? ''),
    appVersion: incoming.appVersion.isNotEmpty
        ? incoming.appVersion
        : (previous?.appVersion ?? ''),
    online: incoming.online,
    status: incoming.status.isNotEmpty
        ? incoming.status
        : (previous?.status ?? 'online'),
    connectedAt: incoming.connectedAt ?? previous?.connectedAt,
    lastSeenAt: incoming.lastSeenAt ?? previous?.lastSeenAt,
    activeSessionCount: reconciled.length,
    runningSessionCount: countRunningHubSessions(reconciled),
    pendingApprovalCount: _totalPendingApprovals(
      reconciled,
      pendingApprovalsBySession,
    ),
    agents: List<HubRemoteAgent>.unmodifiable(preservedAgents),
    projects: incoming.projects,
    sessions: List<HubRemoteSession>.unmodifiable(reconciled),
  );
}

/// Pure projection of live local engine session and approval envelopes onto
/// `LocalAcpdService`'s cached `HubNodeInfo` inventory (ADR 0012 Wave 1).
///
/// Keeps `localNode.sessions` and `localNode.pendingApprovalCount` fresh across
/// `session.snapshot`, `session.delta`, `approval.requested`, and
/// `approval.resolved` without triggering notifications on pure streaming
/// `text_append` tokens.
HubNodeInfo? projectLocalSessionEnvelope({
  required HubNodeInfo currentNode,
  required HubEnvelope envelope,
  required Map<String, Map<String, String>> pendingApprovalsBySession,
  LocalSessionRecord? storeRecord,
  LocalSessionIndexEntry? storeIndexEntry,
  int? storeEntryCount,
  DateTime? storeUpdatedAt,
  required String localNodeId,
}) {
  final payload = envelope.payload;
  var sessionId = (payload['sessionId'] as String?)?.trim() ?? '';
  if (sessionId.isEmpty) {
    final rawHeader = payload['header'];
    if (rawHeader is Map) {
      sessionId = (rawHeader['id'] as String?)?.trim() ?? '';
    }
  }
  if (sessionId.isEmpty) return null;

  final effectiveStoreEntryCount =
      storeEntryCount ??
      storeRecord?.entries.length ??
      storeIndexEntry?.entryCount;
  final effectiveStoreUpdatedAt =
      storeUpdatedAt ??
      (storeRecord != null && storeRecord.hasAuthoritativeTimestamp
          ? storeRecord.sortTimestamp()
          : (storeIndexEntry != null &&
                    storeIndexEntry.hasAuthoritativeTimestamp
                ? storeIndexEntry.sortTimestamp()
                : null));
  final effectiveCustomTitle =
      storeRecord?.authoritativeCustomTitle ??
      storeIndexEntry?.authoritativeCustomTitle;
  final effectivePinned = storeRecord?.pinned ?? storeIndexEntry?.pinned;

  switch (envelope.type) {
    case HubMessageType.sessionSnapshot:
      return _projectSnapshot(
        currentNode: currentNode,
        envelope: envelope,
        sessionId: sessionId,
        pendingApprovalsBySession: pendingApprovalsBySession,
        storeCustomTitle: effectiveCustomTitle,
        storePinned: effectivePinned,
        storeEntryCount: effectiveStoreEntryCount,
        storeUpdatedAt: effectiveStoreUpdatedAt,
        localNodeId: localNodeId,
      );
    case HubMessageType.sessionDelta:
      return _projectDelta(
        currentNode: currentNode,
        envelope: envelope,
        sessionId: sessionId,
        pendingApprovalsBySession: pendingApprovalsBySession,
        storeCustomTitle: effectiveCustomTitle,
        storePinned: effectivePinned,
        storeEntryCount: effectiveStoreEntryCount,
        storeUpdatedAt: effectiveStoreUpdatedAt,
      );
    case HubMessageType.approvalRequested:
      return _projectApprovalRequested(
        currentNode: currentNode,
        envelope: envelope,
        sessionId: sessionId,
        pendingApprovalsBySession: pendingApprovalsBySession,
      );
    case HubMessageType.approvalResolved:
      return _projectApprovalResolved(
        currentNode: currentNode,
        envelope: envelope,
        sessionId: sessionId,
        pendingApprovalsBySession: pendingApprovalsBySession,
      );
    default:
      return null;
  }
}

HubNodeInfo? _projectSnapshot({
  required HubNodeInfo currentNode,
  required HubEnvelope envelope,
  required String sessionId,
  required Map<String, Map<String, String>> pendingApprovalsBySession,
  required String? storeCustomTitle,
  required bool? storePinned,
  required int? storeEntryCount,
  required DateTime? storeUpdatedAt,
  required String localNodeId,
}) {
  final payload = envelope.payload;
  final rawHeader = payload['header'];
  final header = rawHeader is Map
      ? rawHeader.map((k, v) => MapEntry(k.toString(), v))
      : null;
  final rawEntries = payload['entries'];
  final snapshotEntryCount = rawEntries is List ? rawEntries.length : 0;

  if (payload['pendingApprovals'] is List) {
    final map = <String, String>{};
    for (final raw in payload['pendingApprovals']! as List<Object?>) {
      if (raw is! Map) continue;
      final reqId =
          ((raw['requestId'] ?? raw['id']) as String?)?.trim() ?? '';
      if (reqId.isEmpty) continue;
      final kind = ((raw['kind'] as String?) ?? 'permission').toLowerCase();
      map[reqId] = kind;
    }
    if (map.isEmpty) {
      pendingApprovalsBySession.remove(sessionId);
    } else {
      pendingApprovalsBySession[sessionId] = map;
    }
  }

  final configModel = _extractModelFromConfigOptions(payload['configOptions']);
  final sessions = List<HubRemoteSession>.of(currentNode.sessions);
  final idx = sessions.indexWhere((s) => s.id == sessionId);
  final existing = idx >= 0 ? sessions[idx] : null;

  final headerEntryCount = header != null && header['entryCount'] is num
      ? (header['entryCount']! as num).toInt()
      : 0;
  final computedEntryCount = math.max(
    math.max(headerEntryCount, snapshotEntryCount),
    math.max(storeEntryCount ?? 0, existing?.entryCount ?? 0),
  );

  final trackedApprovals = pendingApprovalsBySession[sessionId];
  final hasApprovalsFromPayload = payload['pendingApprovals'] is List;
  final payloadActiveBranchCount = header?['activeBranchCount'] is num
      ? (header!['activeBranchCount']! as num).toInt()
      : (payload.containsKey('sideBranches')
            ? _countActiveSideBranches(payload['sideBranches'])
            : null);

  if (existing == null) {
    if (header == null) return null;
    final parsed = HubRemoteSession.fromJson(
      <String, Object?>{...header, 'id': sessionId},
      fallbackNodeId: localNodeId,
    );
    final hasPerm = hasApprovalsFromPayload
        ? _hasApprovalKind(trackedApprovals, isQuestion: false)
        : (parsed.hasPendingPermission ||
              _hasApprovalKind(trackedApprovals, isQuestion: false));
    final hasQuest = hasApprovalsFromPayload
        ? _hasApprovalKind(trackedApprovals, isQuestion: true)
        : (parsed.hasPendingQuestion ||
              _hasApprovalKind(trackedApprovals, isQuestion: true));
    final inserted = _rebuildSession(
      parsed,
      title: storeCustomTitle ?? parsed.title,
      pinned: storePinned ?? parsed.pinned,
      entryCount: computedEntryCount,
      currentModelId: _nonEmpty(parsed.currentModelId) ?? configModel.id,
      currentModelLabel:
          _nonEmpty(parsed.currentModelLabel) ?? configModel.label,
      hasPendingPermission: hasPerm,
      hasPendingQuestion: hasQuest,
      activeBranchCount: payloadActiveBranchCount ?? parsed.activeBranchCount,
      updatedAt:
          storeUpdatedAt ?? parsed.updatedAt ?? _parseEnvelopeTimestamp(envelope),
    );
    sessions.insert(0, inserted);
    return currentNode.copyWith(
      sessions: List<HubRemoteSession>.unmodifiable(sessions),
      activeSessionCount: sessions.length,
      runningSessionCount: countRunningHubSessions(sessions),
      pendingApprovalCount: _totalPendingApprovals(
        sessions,
        pendingApprovalsBySession,
      ),
    );
  }

  final headerTitle = _nonEmpty(header?['title'] as String?);
  final headerStatus = _nonEmpty(header?['status'] as String?);
  final headerModelId = _nonEmpty(header?['currentModelId'] as String?);
  final headerModelLabel = _nonEmpty(header?['currentModelLabel'] as String?);
  final headerUpdatedAt = _parseDateTime(header?['updatedAt']);

  final nextTitle = storeCustomTitle ?? headerTitle ?? existing.title;
  final nextPinned = storePinned ?? existing.pinned;
  final nextStatus = headerStatus ?? existing.status;
  final nextModelId = headerModelId ?? configModel.id ?? existing.currentModelId;
  final nextModelLabel =
      headerModelLabel ?? configModel.label ?? existing.currentModelLabel;
  final nextHasPerm = hasApprovalsFromPayload
      ? _hasApprovalKind(trackedApprovals, isQuestion: false)
      : (header?['hasPendingPermission'] is bool
            ? header!['hasPendingPermission']! as bool
            : existing.hasPendingPermission);
  final nextHasQuest = hasApprovalsFromPayload
      ? _hasApprovalKind(trackedApprovals, isQuestion: true)
      : (header?['hasPendingQuestion'] is bool
            ? header!['hasPendingQuestion']! as bool
            : existing.hasPendingQuestion);
  final nextActiveBranchCount =
      payloadActiveBranchCount ?? existing.activeBranchCount;
  final rawSnapshotEpoch = header?['mainlineEpoch'] ?? payload['mainlineEpoch'];
  final nextMainlineEpoch = rawSnapshotEpoch is num && rawSnapshotEpoch.toInt() >= 0
      ? rawSnapshotEpoch.toInt()
      : existing.mainlineEpoch;

  final metadataChanged =
      nextTitle != existing.title ||
      nextPinned != existing.pinned ||
      nextStatus != existing.status ||
      computedEntryCount != existing.entryCount ||
      nextModelId != existing.currentModelId ||
      nextModelLabel != existing.currentModelLabel ||
      nextHasPerm != existing.hasPendingPermission ||
      nextHasQuest != existing.hasPendingQuestion ||
      nextMainlineEpoch != existing.mainlineEpoch ||
      nextActiveBranchCount != existing.activeBranchCount;

  final hasTranscriptGrowth = computedEntryCount > existing.entryCount;
  final DateTime? nextUpdatedAt;
  if (existing.updatedAt != null && !hasTranscriptGrowth) {
    nextUpdatedAt = storeUpdatedAt ?? existing.updatedAt;
  } else {
    nextUpdatedAt =
        storeUpdatedAt ?? headerUpdatedAt ?? _parseEnvelopeTimestamp(envelope);
  }

  final updated = _rebuildSession(
    existing,
    title: nextTitle,
    pinned: nextPinned,
    status: nextStatus,
    entryCount: computedEntryCount,
    currentModelId: nextModelId,
    currentModelLabel: nextModelLabel,
    hasPendingPermission: nextHasPerm,
    hasPendingQuestion: nextHasQuest,
    mainlineEpoch: nextMainlineEpoch,
    activeBranchCount: nextActiveBranchCount,
    updatedAt: nextUpdatedAt,
  );
  sessions[idx] = updated;

  final nextRunningCount = countRunningHubSessions(sessions);
  final nextPendingCount = _totalPendingApprovals(
    sessions,
    pendingApprovalsBySession,
  );
  if (!metadataChanged &&
      nextUpdatedAt == existing.updatedAt &&
      nextRunningCount == currentNode.runningSessionCount &&
      nextPendingCount == currentNode.pendingApprovalCount) {
    return null;
  }

  return currentNode.copyWith(
    sessions: List<HubRemoteSession>.unmodifiable(sessions),
    activeSessionCount: sessions.length,
    runningSessionCount: nextRunningCount,
    pendingApprovalCount: nextPendingCount,
  );
}

HubNodeInfo? _projectDelta({
  required HubNodeInfo currentNode,
  required HubEnvelope envelope,
  required String sessionId,
  required Map<String, Map<String, String>> pendingApprovalsBySession,
  required String? storeCustomTitle,
  required bool? storePinned,
  required int? storeEntryCount,
  required DateTime? storeUpdatedAt,
}) {
  final rawOps = envelope.payload['ops'];
  if (rawOps is! List || rawOps.isEmpty) return null;

  final sessions = List<HubRemoteSession>.of(currentNode.sessions);
  final idx = sessions.indexWhere((s) => s.id == sessionId);
  if (idx < 0) return null;
  final existing = sessions[idx];

  final lockedTitle = storeCustomTitle;
  var nextTitle = lockedTitle ?? existing.title;
  final nextPinned = storePinned ?? existing.pinned;
  var nextStatus = existing.status;
  var nextModelId = existing.currentModelId;
  var nextModelLabel = existing.currentModelLabel;
  var nextMainlineEpoch = existing.mainlineEpoch;
  var nextActiveBranchCount = existing.activeBranchCount;
  var appendedCount = 0;
  int? explicitEntryCount;

  for (final rawOp in rawOps) {
    if (rawOp is! Map) continue;
    final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
    final kind = HubDeltaOpKind.tryParse(op['op'] as String?);
    if (kind == null) continue;
    switch (kind) {
      case HubDeltaOpKind.titleUpdate:
        final t = _nonEmpty(op['title'] as String?);
        if (t != null && lockedTitle == null) nextTitle = t;
      case HubDeltaOpKind.statusUpdate:
        final st = _nonEmpty(op['status'] as String?);
        if (st != null) {
          nextStatus = st;
        } else {
          final activity = _nonEmpty(op['activityState'] as String?)
              ?.toLowerCase();
          if (activity == 'working' ||
              activity == 'thinking' ||
              activity == 'talking' ||
              activity == 'running') {
            nextStatus = 'running';
          } else if (activity == 'idle') {
            nextStatus = 'idle';
          } else if (activity == 'error') {
            nextStatus = 'error';
          }
        }
      case HubDeltaOpKind.entryAppend:
        appendedCount += 1;
      case HubDeltaOpKind.configOptionsReplace:
        final directId = _nonEmpty(op['currentModelId'] as String?);
        final directLabel = _nonEmpty(op['currentModelLabel'] as String?);
        final fromOpts = _extractModelFromConfigOptions(op['configOptions']);
        nextModelId = directId ?? fromOpts.id ?? nextModelId;
        nextModelLabel = directLabel ?? fromOpts.label ?? nextModelLabel;
      case HubDeltaOpKind.sideBranchesReplace:
        nextActiveBranchCount = _countActiveSideBranches(op['sideBranches']);
      case HubDeltaOpKind.sessionMetaUpdate:
        final rawHeader = op['header'] is Map ? op['header']! as Map : op;
        final h = rawHeader.map((k, v) => MapEntry(k.toString(), v));
        if (lockedTitle == null) {
          nextTitle = _nonEmpty(h['title'] as String?) ?? nextTitle;
        }
        nextStatus = _nonEmpty(h['status'] as String?) ?? nextStatus;
        nextModelId =
            _nonEmpty(h['currentModelId'] as String?) ?? nextModelId;
        nextModelLabel =
            _nonEmpty(h['currentModelLabel'] as String?) ?? nextModelLabel;
        if (h['entryCount'] is num) {
          explicitEntryCount = (h['entryCount']! as num).toInt();
        }
        if (h['activeBranchCount'] is num) {
          nextActiveBranchCount = (h['activeBranchCount']! as num).toInt();
        }
        if (h['mainlineEpoch'] is num && (h['mainlineEpoch']! as num).toInt() >= 0) {
          nextMainlineEpoch = (h['mainlineEpoch']! as num).toInt();
        }
      case HubDeltaOpKind.mainlineReset:
      case HubDeltaOpKind.mainlineUndoReset:
        final rawEpoch = op['mainlineEpoch'];
        if (rawEpoch is num && rawEpoch.toInt() >= 0) {
          nextMainlineEpoch = rawEpoch.toInt();
        }
      case HubDeltaOpKind.textAppend:
      case HubDeltaOpKind.entryFinalize:
      case HubDeltaOpKind.toolCallPatch:
      case HubDeltaOpKind.thoughtPatch:
      case HubDeltaOpKind.localShellPatch:
      case HubDeltaOpKind.planReplace:
      case HubDeltaOpKind.goalUpdate:
      case HubDeltaOpKind.usageUpdate:
      case HubDeltaOpKind.commandsReplace:
      case HubDeltaOpKind.entryUpdate:
      case HubDeltaOpKind.queueReplace:
      case HubDeltaOpKind.affinitiesReplace:
      case HubDeltaOpKind.steerStateUpdate:
      case HubDeltaOpKind.backgroundTasksReplace:
      case HubDeltaOpKind.branchHandlesReplace:
      case HubDeltaOpKind.subagentsReplace:
        // Pure streaming or non-inventory-header ops.
        break;
    }
  }

  var nextEntryCount = existing.entryCount;
  if (explicitEntryCount != null && explicitEntryCount > nextEntryCount) {
    nextEntryCount = explicitEntryCount;
  }
  if (appendedCount > 0) {
    if (storeEntryCount != null && storeEntryCount > existing.entryCount) {
      nextEntryCount = math.max(nextEntryCount, storeEntryCount);
    } else if (storeEntryCount == null ||
        storeEntryCount < existing.entryCount) {
      nextEntryCount = math.max(
        nextEntryCount,
        existing.entryCount + appendedCount,
      );
    }
  }

  final metadataChanged =
      nextTitle != existing.title ||
      nextPinned != existing.pinned ||
      nextStatus != existing.status ||
      nextEntryCount != existing.entryCount ||
      nextModelId != existing.currentModelId ||
      nextModelLabel != existing.currentModelLabel ||
      nextMainlineEpoch != existing.mainlineEpoch ||
      nextActiveBranchCount != existing.activeBranchCount;

  if (!metadataChanged) return null;

  final hasActivityUpdate =
      appendedCount > 0 || nextEntryCount > existing.entryCount;

  sessions[idx] = _rebuildSession(
    existing,
    title: nextTitle,
    pinned: nextPinned,
    status: nextStatus,
    entryCount: nextEntryCount,
    currentModelId: nextModelId,
    currentModelLabel: nextModelLabel,
    mainlineEpoch: nextMainlineEpoch,
    activeBranchCount: nextActiveBranchCount,
    updatedAt: hasActivityUpdate
        ? (storeUpdatedAt ?? _parseEnvelopeTimestamp(envelope))
        : (storeUpdatedAt ?? existing.updatedAt),
  );
  return currentNode.copyWith(
    sessions: List<HubRemoteSession>.unmodifiable(sessions),
    activeSessionCount: sessions.length,
    runningSessionCount: countRunningHubSessions(sessions),
    pendingApprovalCount: _totalPendingApprovals(
      sessions,
      pendingApprovalsBySession,
    ),
  );
}

HubNodeInfo? _projectApprovalRequested({
  required HubNodeInfo currentNode,
  required HubEnvelope envelope,
  required String sessionId,
  required Map<String, Map<String, String>> pendingApprovalsBySession,
}) {
  final payload = envelope.payload;
  final requestId =
      _nonEmpty((payload['requestId'] ?? payload['id']) as String?) ??
      'pending_${envelope.id}';
  final kind = ((payload['kind'] as String?) ?? 'permission').toLowerCase();
  pendingApprovalsBySession.putIfAbsent(
    sessionId,
    () => <String, String>{},
  )[requestId] = kind;

  return _applyApprovalFlags(
    currentNode: currentNode,
    envelope: envelope,
    sessionId: sessionId,
    pendingApprovalsBySession: pendingApprovalsBySession,
  );
}

HubNodeInfo? _projectApprovalResolved({
  required HubNodeInfo currentNode,
  required HubEnvelope envelope,
  required String sessionId,
  required Map<String, Map<String, String>> pendingApprovalsBySession,
}) {
  final payload = envelope.payload;
  final requestId = _nonEmpty(
    (payload['requestId'] ?? payload['id']) as String?,
  );
  if (requestId == null) {
    pendingApprovalsBySession.remove(sessionId);
  } else {
    final map = pendingApprovalsBySession[sessionId];
    map?.remove(requestId);
    if (map != null && map.isEmpty) {
      pendingApprovalsBySession.remove(sessionId);
    }
  }

  return _applyApprovalFlags(
    currentNode: currentNode,
    envelope: envelope,
    sessionId: sessionId,
    pendingApprovalsBySession: pendingApprovalsBySession,
  );
}

HubNodeInfo? _applyApprovalFlags({
  required HubNodeInfo currentNode,
  required HubEnvelope envelope,
  required String sessionId,
  required Map<String, Map<String, String>> pendingApprovalsBySession,
}) {
  final sessions = List<HubRemoteSession>.of(currentNode.sessions);
  final idx = sessions.indexWhere((s) => s.id == sessionId);
  final tracked = pendingApprovalsBySession[sessionId];
  final nextHasPerm = _hasApprovalKind(tracked, isQuestion: false);
  final nextHasQuest = _hasApprovalKind(tracked, isQuestion: true);

  var changed = false;
  if (idx >= 0) {
    final existing = sessions[idx];
    if (existing.hasPendingPermission != nextHasPerm ||
        existing.hasPendingQuestion != nextHasQuest) {
      sessions[idx] = _rebuildSession(
        existing,
        hasPendingPermission: nextHasPerm,
        hasPendingQuestion: nextHasQuest,
        updatedAt: existing.updatedAt,
      );
      changed = true;
    }
  }

  final nextPendingCount = _totalPendingApprovals(
    sessions,
    pendingApprovalsBySession,
  );
  if (!changed && nextPendingCount == currentNode.pendingApprovalCount) {
    return null;
  }

  return currentNode.copyWith(
    sessions: List<HubRemoteSession>.unmodifiable(sessions),
    activeSessionCount: sessions.length,
    pendingApprovalCount: nextPendingCount,
  );
}

bool _hasApprovalKind(
  Map<String, String>? tracked, {
  required bool isQuestion,
}) {
  if (tracked == null || tracked.isEmpty) return false;
  return tracked.values.any(
    (k) => isQuestion ? k == 'question' : k != 'question',
  );
}

int _totalPendingApprovals(
  List<HubRemoteSession> sessions,
  Map<String, Map<String, String>> pendingApprovalsBySession,
) {
  var total = 0;
  final countedSessions = <String>{};
  for (final entry in pendingApprovalsBySession.entries) {
    if (entry.value.isNotEmpty) {
      total += entry.value.length;
      countedSessions.add(entry.key);
    }
  }
  for (final s in sessions) {
    if (countedSessions.contains(s.id)) continue;
    if (s.hasPendingPermission) total += 1;
    if (s.hasPendingQuestion) total += 1;
  }
  return total;
}

({String? id, String? label}) _extractModelFromConfigOptions(Object? raw) {
  if (raw is! List) return (id: null, label: null);
  for (final item in raw) {
    if (item is! Map) continue;
    final map = item.map((k, v) => MapEntry(k.toString(), v));
    final category = (map['category'] as String?)?.trim().toLowerCase() ?? '';
    final id = (map['id'] as String?)?.trim().toLowerCase() ?? '';
    if (category != 'model' && id != 'model') continue;
    final currentValue = _nonEmpty(map['currentValue'] as String?);
    if (currentValue == null) return (id: null, label: null);
    String? label;
    final opts = map['options'];
    if (opts is List) {
      for (final opt in opts) {
        if (opt is! Map) continue;
        final optVal = (opt['value'] as String?)?.trim();
        if (optVal == currentValue) {
          label = _nonEmpty((opt['name'] ?? opt['label']) as String?);
          break;
        }
      }
    }
    return (id: currentValue, label: label ?? currentValue);
  }
  return (id: null, label: null);
}

int _countActiveSideBranches(Object? raw) {
  if (raw is! List) return 0;
  var count = 0;
  for (final item in raw) {
    if (item is! Map) continue;
    final status = (item['status'] as String?)?.trim().toLowerCase() ?? '';
    if (status.isEmpty || status == 'active') {
      count += 1;
    }
  }
  return count;
}

HubRemoteSession _rebuildSession(
  HubRemoteSession base, {
  String? title,
  bool? pinned,
  String? status,
  int? entryCount,
  bool? hasPendingPermission,
  bool? hasPendingQuestion,
  String? currentModelId,
  String? currentModelLabel,
  int? mainlineEpoch,
  int? activeBranchCount,
  DateTime? updatedAt,
}) => HubRemoteSession(
  id: base.id,
  nodeId: base.nodeId,
  title: title ?? base.title,
  agentId: base.agentId,
  status: status ?? base.status,
  workspacePath: base.workspacePath,
  projectId: base.projectId,
  worktreeBranch: base.worktreeBranch,
  hasWorkspace: base.hasWorkspace,
  pinned: pinned ?? base.pinned,
  isActive: base.isActive,
  entryCount: entryCount ?? base.entryCount,
  queuedPromptCount: base.queuedPromptCount,
  hasPendingPermission: hasPendingPermission ?? base.hasPendingPermission,
  hasPendingQuestion: hasPendingQuestion ?? base.hasPendingQuestion,
  currentModelId: currentModelId ?? base.currentModelId,
  currentModelLabel: currentModelLabel ?? base.currentModelLabel,
  currentModeId: base.currentModeId,
  currentThoughtLevelLabel: base.currentThoughtLevelLabel,
  mainlineEpoch: mainlineEpoch ?? base.mainlineEpoch,
  activeBranchCount: activeBranchCount ?? base.activeBranchCount,
  updatedAt: updatedAt ?? base.updatedAt,
);

String? _nonEmpty(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

DateTime? _parseDateTime(Object? raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    return DateTime.tryParse(raw.trim());
  }
  return null;
}

DateTime _parseEnvelopeTimestamp(HubEnvelope env) => env.timestamp;
