import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../state/local_acpd_service.dart';
import '../state/pda_diagnostics_log.dart';
import 'hub_knowledge_sync_port.dart';
import 'mobile_knowledge_store.dart';

/// High-level synchronization state exposed to reactive Wave 3 UI consumers.
enum MobileKnowledgeSyncStatus {
  idle,
  syncing,
  synced,
  offline,
  waitingForAuthority,
  error,
}

/// Outcome of a local optimistic mutation submitted through
/// [MobileKnowledgeService].
@immutable
final class MobileKnowledgeMutationResult {
  const MobileKnowledgeMutationResult({
    required this.ok,
    required this.rev,
    this.patchId,
    this.clientOpId,
    this.queuedOffline = false,
    this.synced = false,
    this.duplicate = false,
    this.appliedOpCount = 0,
    this.conflictCode,
    this.error,
  });

  final bool ok;
  final int rev;
  final String? patchId;
  final String? clientOpId;
  final bool queuedOffline;
  final bool synced;
  final bool duplicate;
  final int appliedOpCount;
  final String? conflictCode;
  final String? error;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'rev': rev,
    if (patchId != null) 'patchId': patchId,
    if (clientOpId != null) 'clientOpId': clientOpId,
    'queuedOffline': queuedOffline,
    'synced': synced,
    'duplicate': duplicate,
    'appliedOpCount': appliedOpCount,
    if (conflictCode != null) 'conflictCode': conflictCode,
    if (error != null) 'error': error,
  };
}

/// Follower-side coordinator for ADR 0016 Unified Knowledge & Context Radar on
/// Polyglot Mobile (Node N4).
///
/// Responsibilities:
/// - Owns the decoupled, tenant-partitioned [MobileKnowledgeStore] and
///   [KnowledgeEngine] without touching `local_sessions/`.
/// - Applies local writes optimistically and queues them in `kb_sync_outbox`
///   with UUID v4 `clientOpId` values for idempotent drain.
/// - Elects the tenant's Primary Knowledge Authority (preferring an online
///   Desktop node with hysteresis).
/// - Runs strictly event-driven synchronization (zero background polling or
///   idle timers): triggers only on WS connect/reconnect, inbound
///   `knowledge.changed` push, authority online discovery, or local writes.
/// - Exposes reactive [ChangeNotifier] state for Wave 3 Sky Islands UI.
final class MobileKnowledgeService extends ChangeNotifier {
  MobileKnowledgeService({
    MobileKnowledgeStore? store,
    KnowledgeSyncPort? syncPort,
    bool Function()? isHubConnectedProvider,
    List<HubNodeInfo> Function()? nodesProvider,
    String Function()? localNodeIdProvider,
    String Function()? localHubDeviceIdProvider,
    KnowledgeClock? clock,
    String Function()? idGenerator,
    this.radarBuilder = const ContextRadarBuilder(),
    this.compactionPlanner = const CompactionPlanner(),
  }) : _store = store ?? MobileKnowledgeStore(),
       _isHubConnectedProvider = isHubConnectedProvider ?? _alwaysFalse,
       _nodesProvider = nodesProvider ?? _emptyNodes,
       _localNodeIdProvider = localNodeIdProvider ?? _defaultLocalNodeId,
       _localHubDeviceIdProvider = localHubDeviceIdProvider ?? _emptyString,
       _clock = clock ?? systemKnowledgeClockMs,
       _idGenerator = idGenerator ?? generateUuidV4 {
    _engine = KnowledgeEngine(_store, clock: _clock);
    attachSyncPort(syncPort);
  }

  static bool _alwaysFalse() => false;
  static List<HubNodeInfo> _emptyNodes() => const <HubNodeInfo>[];
  static String _defaultLocalNodeId() => kLocalPhoneNodeId;
  static String _emptyString() => '';

  /// Generates a RFC 4122 version 4 UUID string for `clientOpId` / `patchId`.
  static String generateUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int i) => bytes[i].toRadixString(16).padLeft(2, '0');
    return '${hex(0)}${hex(1)}${hex(2)}${hex(3)}-'
        '${hex(4)}${hex(5)}-'
        '${hex(6)}${hex(7)}-'
        '${hex(8)}${hex(9)}-'
        '${hex(10)}${hex(11)}${hex(12)}${hex(13)}${hex(14)}${hex(15)}';
  }

  MobileKnowledgeStore _store;
  late KnowledgeEngine _engine;
  KnowledgeSyncPort? _syncPort;
  final bool Function() _isHubConnectedProvider;
  final List<HubNodeInfo> Function() _nodesProvider;
  final String Function() _localNodeIdProvider;
  final String Function() _localHubDeviceIdProvider;
  final KnowledgeClock _clock;
  final String Function() _idGenerator;
  final ContextRadarBuilder radarBuilder;
  final CompactionPlanner compactionPlanner;

  String? _preferredAuthorityNodeId;
  String? _activeAuthorityNodeId;
  MobileKnowledgeSyncStatus _syncStatus = MobileKnowledgeSyncStatus.idle;
  String? _lastSyncError;
  int? _lastSyncedAtMs;
  Future<int>? _inFlightSync;
  bool _syncQueuedAgain = false;
  String? _queuedAuthorityOverride;
  bool _disposed = false;

  // ---------------------------------------------------------------------------
  // Reactive Read Surface (Wave 3 UI, MCP, Radar Hook)
  // ---------------------------------------------------------------------------

  MobileKnowledgeStore get store => _store;
  KnowledgeEngine get engine => _engine;
  KnowledgeTenantScope get tenant => _store.tenant;
  int get currentRev => _store.currentRev;
  String get authorityNodeId => _store.authorityNodeId;
  String? get primaryAuthorityNodeId => _resolveAuthorityNodeId();
  String? get preferredAuthorityNodeId => _preferredAuthorityNodeId;
  MobileKnowledgeSyncStatus get syncStatus => _syncStatus;
  bool get isSyncing => _inFlightSync != null;
  int get pendingOutboxCount => _store.peekOutbox().length;
  bool get hasPendingOutbox => _store.peekOutbox().isNotEmpty;
  String? get lastSyncError => _lastSyncError;
  int? get lastSyncedAtMs => _lastSyncedAtMs;
  String get localAnchorNodeId {
    final configured = _localNodeIdProvider().trim();
    return configured.isNotEmpty ? configured : kLocalPhoneNodeId;
  }

  String get localDeviceId {
    final hubId = _localHubDeviceIdProvider().trim();
    if (hubId.isNotEmpty) return hubId;
    return localAnchorNodeId;
  }

  /// Attaches or replaces the [KnowledgeSyncPort] after construction.
  void attachSyncPort(KnowledgeSyncPort? port) {
    if (_syncPort is HubKnowledgeSyncPort) {
      (_syncPort! as HubKnowledgeSyncPort).onKnowledgeChanged = null;
    }
    _syncPort = port;
    if (port is HubKnowledgeSyncPort) {
      port.onKnowledgeChanged = handleKnowledgeChanged;
    }
  }

  /// Sets an explicit user-preferred Primary Knowledge Authority node ID
  /// (pass null or blank to revert to automatic online Desktop selection).
  void setPreferredAuthorityNodeId(String? nodeId) {
    final clean = nodeId?.trim() ?? '';
    final next = clean.isEmpty ? null : clean;
    if (_preferredAuthorityNodeId == next) return;
    _preferredAuthorityNodeId = next;
    _activeAuthorityNodeId = _resolveAuthorityNodeId();
    _notifyIfAlive();
  }

  /// Opens and switches to the tenant-partitioned local store for [tenant].
  ///
  /// Flushes the previous store cleanly before loading the new partition so
  /// switching Hub servers or accounts never leaks knowledge across tenants.
  Future<void> configureTenant({
    required String storageRootDir,
    required KnowledgeTenantScope tenant,
  }) async {
    if (_disposed) return;
    final expectedPath = MobileKnowledgeStore.resolveTenantFilePath(
      storageRootDir: storageRootDir,
      tenant: tenant,
    );
    if (_store.tenant == tenant && _store.filePath == expectedPath) {
      return;
    }

    final previousStore = _store;
    await previousStore.flush();
    if (_disposed) return;

    final nextStore = await MobileKnowledgeStore.open(
      storageRootDir: storageRootDir,
      tenant: tenant,
      clock: _clock,
    );
    if (_disposed) {
      await nextStore.dispose();
      return;
    }

    _store = nextStore;
    _engine = KnowledgeEngine(_store, clock: _clock);
    _activeAuthorityNodeId = _store.authorityNodeId.isNotEmpty
        ? _store.authorityNodeId
        : null;
    _lastSyncError = null;
    _lastSyncedAtMs = null;
    _syncStatus = MobileKnowledgeSyncStatus.idle;
    await previousStore.dispose();
    _notifyIfAlive();
  }

  List<TopicFolder> listFolders({bool includeArchived = false}) =>
      _store.listFolders(includeArchived: includeArchived);

  TopicFolder? getFolder(String folderId) => _store.getFolder(folderId);

  List<TagEntry> listTags({bool includePruned = false}) =>
      _store.listTags(includePruned: includePruned);

  List<TagAlias> listAliases() => _store.listAliases();

  List<SessionOverlay> listOverlays() => _store.listOverlays();

  SessionOverlay? getOverlay(String nodeId, String sessionId) =>
      _store.getOverlay(
        SourceAnchor(nodeId: nodeId, sessionId: sessionId).sessionKey,
      );

  /// Finds an overlay matching [sessionId], checking [preferredNodeId], the
  /// local phone node ID, and the Hub device ID before falling back to any
  /// matching session anchor.
  SessionOverlay? findOverlayForSessionId(
    String sessionId, {
    String? preferredNodeId,
  }) {
    final cleanSid = sessionId.trim();
    if (cleanSid.isEmpty) return null;
    final candidates = <String>[
      if (preferredNodeId != null && preferredNodeId.trim().isNotEmpty)
        preferredNodeId.trim(),
      localAnchorNodeId,
      localDeviceId,
    ];
    for (final nodeId in candidates) {
      final direct = getOverlay(nodeId, cleanSid);
      if (direct != null) return direct;
    }
    for (final overlay in _store.listOverlays()) {
      if (overlay.anchor.sessionId == cleanSid) {
        return overlay;
      }
    }
    return null;
  }

  List<SessionOverlay> queryOverlays({
    String? folderId,
    String? tagOrAlias,
    RetentionState? retention,
    int? sinceMs,
    int limit = 50,
  }) => _engine.queryOverlays(
    folderId: folderId,
    tagOrAlias: tagOrAlias,
    retention: retention,
    sinceMs: sinceMs,
    limit: limit,
  );

  /// Returns a compact token-bounded catalog snapshot for MCP and UI pickers.
  Map<String, Object?> exportCatalog({
    bool includeArchived = false,
    bool includePruned = false,
  }) {
    final folders = _store.listFolders(includeArchived: includeArchived);
    final tags = _store.listTags(includePruned: includePruned);
    final aliases = _store.listAliases();
    return <String, Object?>{
      'rev': _store.currentRev,
      'authorityNodeId': _store.authorityNodeId.isNotEmpty
          ? _store.authorityNodeId
          : (primaryAuthorityNodeId ?? ''),
      'pendingOutboxCount': pendingOutboxCount,
      'folders': folders.map((f) => f.toJson()).toList(growable: false),
      'tags': tags.map((t) => t.toJson()).toList(growable: false),
      'aliases': aliases.map((a) => a.toJson()).toList(growable: false),
    };
  }

  /// Builds a policy-scoped, strictly byte-bounded Active Context Radar.
  ActiveContextRadar buildContextRadar({
    TopicFolder? activeFolder,
    String? excludeSessionKey,
    int maxUtf8Bytes = KnowledgeGuardrails.maxRadarUtf8Bytes,
  }) => radarBuilder.build(
    _store,
    activeFolder: activeFolder,
    excludeSessionKey: excludeSessionKey,
    maxUtf8Bytes: maxUtf8Bytes,
  );

  // ---------------------------------------------------------------------------
  // Offline-First Optimistic Writes -> kb_sync_outbox
  // ---------------------------------------------------------------------------

  /// Applies [ops] optimistically onto local working state, persists a
  /// `CurationPatch` with UUID `clientOpId` into `kb_sync_outbox`, and drains
  /// immediately if connected to an online Primary Authority.
  Future<MobileKnowledgeMutationResult> submitPatch({
    required List<CurationOp> ops,
    CurationActor actor = CurationActor.user,
    String? reason,
    int? expectedRev,
    String? patchId,
    String? clientOpId,
    bool attemptImmediateSync = true,
  }) async {
    if (_disposed) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        conflictCode: 'disposed',
        error: 'MobileKnowledgeService is disposed.',
      );
    }
    if (ops.isEmpty) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        conflictCode: 'empty_patch',
        error: 'At least one curation operation is required.',
      );
    }
    if (expectedRev != null && expectedRev != _store.currentRev) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        conflictCode: 'compaction_stale',
        error:
            'expectedRev $expectedRev does not match currentRev ${_store.currentRev}.',
      );
    }

    final resolvedClientOpId = (clientOpId?.trim().isNotEmpty == true)
        ? clientOpId!.trim()
        : _idGenerator();
    final resolvedPatchId = (patchId?.trim().isNotEmpty == true)
        ? patchId!.trim()
        : 'patch_${_idGenerator()}';

    final patch = CurationPatch(
      patchId: resolvedPatchId,
      clientOpId: resolvedClientOpId,
      baseRev: _store.currentRev,
      expectedRev: expectedRev,
      actor: actor,
      deviceId: localDeviceId,
      ops: List<CurationOp>.unmodifiable(ops),
      reason: reason,
      createdAtMs: _clock(),
    );

    _store.applyOptimisticPatch(patch);
    _notifyIfAlive();

    var synced = false;
    if (attemptImmediateSync &&
        _syncPort != null &&
        _isHubConnectedProvider() &&
        _resolveAuthorityNodeId() != null) {
      try {
        await syncWithAuthority();
        synced = !_store.peekOutbox().any(
          (p) => p.clientOpId == resolvedClientOpId,
        );
      } catch (_) {
        // Optimistic patch remains safely queued in kb_sync_outbox.
      }
    }

    final stillQueued = _store.peekOutbox().any(
      (p) => p.clientOpId == resolvedClientOpId,
    );
    return MobileKnowledgeMutationResult(
      ok: true,
      rev: _store.currentRev,
      patchId: resolvedPatchId,
      clientOpId: resolvedClientOpId,
      queuedOffline: stillQueued,
      synced: synced && !stillQueued,
      appliedOpCount: ops.length,
    );
  }

  /// Convenience wrapper to file/tag a session and update its 1-line digest.
  Future<MobileKnowledgeMutationResult> fileSession({
    required String sessionId,
    String? sourceNodeId,
    Object? folderId = _omitField,
    List<String>? tags,
    List<String>? proposeNewTags,
    bool replaceTags = false,
    Object? digestSummary = _omitField,
    bool? userPinned,
    CurationActor actor = CurationActor.user,
    String? reason,
  }) {
    final cleanSid = sessionId.trim();
    if (cleanSid.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'sessionId must be non-empty.',
        ),
      );
    }
    final resolvedNodeId = (sourceNodeId?.trim().isNotEmpty == true)
        ? sourceNodeId!.trim()
        : localAnchorNodeId;
    final fields = <String, Object?>{
      'anchor': SourceAnchor(
        nodeId: resolvedNodeId,
        sessionId: cleanSid,
      ).toJson(),
      if (!identical(folderId, _omitField)) 'folderId': folderId as String?,
      'tags': ?tags,
      'proposeNewTags': ?proposeNewTags,
      if (replaceTags) 'replaceTags': true,
      if (!identical(digestSummary, _omitField))
        'digestSummary': digestSummary as String?,
      'userPinned': ?userPinned,
    };
    return submitPatch(
      ops: <CurationOp>[CurationOp(op: 'file_session', fields: fields)],
      actor: actor,
      reason: reason ?? 'file_session',
    );
  }

  /// Convenience wrapper to create or update a logical [TopicFolder].
  Future<MobileKnowledgeMutationResult> upsertFolder({
    String? folderId,
    required String name,
    String? icon,
    String? colorToken,
    FolderScope? scope,
    RetentionState? retention,
    bool? autoFile,
    bool? radarEligible,
    List<String>? anchorTags,
    bool? userPinned,
    int? sortOrder,
    CurationActor actor = CurationActor.user,
    String? reason,
  }) {
    final cleanName = name.trim();
    if (cleanName.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'Folder name must be non-empty.',
        ),
      );
    }
    final resolvedId = (folderId?.trim().isNotEmpty == true)
        ? folderId!.trim()
        : _deriveFolderId(cleanName);
    final existing = _store.getFolder(resolvedId);
    if (existing == null &&
        !actor.isHuman &&
        _store.listFolders(includeArchived: false).length >=
            KnowledgeGuardrails.activeFolderSoftCap) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'active_folder_cap_reached',
          error:
              'Active folder soft cap (${KnowledgeGuardrails.activeFolderSoftCap}) reached.',
        ),
      );
    }

    final fields = <String, Object?>{
      'folderId': resolvedId,
      'name': cleanName,
      'icon': ?icon,
      'colorToken': ?colorToken,
      if (scope != null) 'scope': scope.wireValue,
      if (retention != null) 'retention': retention.wireValue,
      'autoFile': ?autoFile,
      'radarEligible': ?radarEligible,
      'anchorTags': ?anchorTags,
      'userPinned': ?userPinned,
      'sortOrder': ?sortOrder,
    };
    return submitPatch(
      ops: <CurationOp>[CurationOp(op: 'upsert_folder', fields: fields)],
      actor: actor,
      reason: reason ?? 'upsert_folder',
    );
  }

  /// Soft-archives a logical [TopicFolder] without deleting any sessions.
  Future<MobileKnowledgeMutationResult> archiveFolder({
    required String folderId,
    CurationActor actor = CurationActor.user,
    String? reason,
  }) {
    final cleanId = folderId.trim();
    if (cleanId.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'folderId must be non-empty.',
        ),
      );
    }
    if (_store.getFolder(cleanId) == null) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'folder_not_found',
          error: 'Unknown folder "$cleanId".',
        ),
      );
    }
    return submitPatch(
      ops: <CurationOp>[
        CurationOp(
          op: 'archive_folder',
          fields: <String, Object?>{'folderId': cleanId},
        ),
      ],
      actor: actor,
      reason: reason ?? 'archive_folder',
    );
  }

  /// Evaluates deterministic taxonomy compaction proposals without mutating
  /// state (`dryRun`).
  CompactionEvalReport evaluateCompaction({
    List<TagAlias> proposedSynonymMerges = const <TagAlias>[],
    int coldOrphanPruneDays = KnowledgeGuardrails.coldOrphanPruneDays,
    int inboxPromotionThreshold = KnowledgeGuardrails.inboxPromotionThreshold,
  }) => compactionPlanner.evaluate(
    _store,
    nowMs: _clock(),
    proposedSynonymMerges: proposedSynonymMerges,
    coldOrphanPruneDays: coldOrphanPruneDays,
    inboxPromotionThreshold: inboxPromotionThreshold,
  );

  /// Evaluates and applies a CAS-guarded compaction patch (`autoWithUndo`).
  Future<({CompactionEvalReport report, MobileKnowledgeMutationResult result})>
  applyCompaction({
    int? expectedRev,
    List<TagAlias> proposedSynonymMerges = const <TagAlias>[],
    CurationActor actor = CurationActor.agent,
  }) async {
    final report = evaluateCompaction(
      proposedSynonymMerges: proposedSynonymMerges,
    );
    final casRev = expectedRev ?? report.baseRev;
    if (casRev != _store.currentRev) {
      return (
        report: report,
        result: MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'compaction_stale',
          error:
              'expectedRev $casRev does not match currentRev ${_store.currentRev}.',
        ),
      );
    }
    if (!report.hasChanges) {
      return (
        report: report,
        result: MobileKnowledgeMutationResult(
          ok: true,
          rev: _store.currentRev,
          appliedOpCount: 0,
        ),
      );
    }
    final mutation = await submitPatch(
      ops: report.proposedOps,
      actor: actor,
      expectedRev: casRev,
      reason: 'counter_triggered_compaction',
    );
    return (report: report, result: mutation);
  }

  /// Reverts a pending local outbox patch or a locally retained committed
  /// patch using its pre-mutation undo snapshot.
  MobileKnowledgeMutationResult undoPatch({
    required String targetPatchId,
    CurationActor actor = CurationActor.user,
  }) {
    final cleanTarget = targetPatchId.trim();
    if (cleanTarget.isEmpty) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        conflictCode: 'invalid_argument',
        error: 'undoPatchId must be non-empty.',
      );
    }

    // 1. If the target patch is still un-acked in the offline outbox, remove it
    // cleanly and replay remaining queued patches on top of authoritative state.
    final outboxMatches = _store
        .peekOutbox()
        .where((p) => p.patchId == cleanTarget)
        .toList(growable: false);
    if (outboxMatches.isNotEmpty) {
      for (final match in outboxMatches) {
        _store.ackOutbox(match.clientOpId);
      }
      _store.reapplyOutboxOptimistically();
      _notifyIfAlive();
      return MobileKnowledgeMutationResult(
        ok: true,
        rev: _store.currentRev,
        patchId: cleanTarget,
        appliedOpCount: 1,
      );
    }

    // 2. Otherwise check locally retained undo snapshots.
    final result = _engine.undoPatch(
      targetPatchId: cleanTarget,
      newPatchId: 'patch_${_idGenerator()}',
      clientOpId: _idGenerator(),
      deviceId: localDeviceId,
      actor: actor,
    );
    if (result.ok) {
      _notifyIfAlive();
    }
    return MobileKnowledgeMutationResult(
      ok: result.ok,
      rev: result.rev,
      duplicate: result.duplicate,
      appliedOpCount: result.appliedOpCount,
      conflictCode: result.conflictCode,
      error: result.error,
    );
  }

  // ---------------------------------------------------------------------------
  // Event-Driven Synchronization (Zero Background Polling)
  // ---------------------------------------------------------------------------

  /// Triggered on Relay Hub WebSocket connect / reconnect.
  void handleHubConnected() {
    if (_disposed) return;
    _activeAuthorityNodeId = _resolveAuthorityNodeId();
    if (_activeAuthorityNodeId == null) {
      _syncStatus = MobileKnowledgeSyncStatus.waitingForAuthority;
      _notifyIfAlive();
      return;
    }
    unawaited(syncWithAuthority());
  }

  /// Triggered whenever the Hub node inventory updates (e.g. Desktop comes
  /// online after Mobile booted offline).
  void handleNodesUpdated() {
    if (_disposed || !_isHubConnectedProvider()) return;
    final previousAuthority = _activeAuthorityNodeId;
    final nextAuthority = _resolveAuthorityNodeId();
    if (nextAuthority == null) {
      if (_syncStatus != MobileKnowledgeSyncStatus.waitingForAuthority) {
        _syncStatus = MobileKnowledgeSyncStatus.waitingForAuthority;
        _notifyIfAlive();
      }
      return;
    }
    final authorityChanged = nextAuthority != previousAuthority;
    _activeAuthorityNodeId = nextAuthority;
    if (authorityChanged ||
        hasPendingOutbox ||
        _lastSyncedAtMs == null ||
        _syncStatus == MobileKnowledgeSyncStatus.waitingForAuthority ||
        _syncStatus == MobileKnowledgeSyncStatus.offline) {
      unawaited(syncWithAuthority());
    }
  }

  /// Triggered on Relay Hub WebSocket teardown or unexpected disconnect.
  void handleHubDisconnected() {
    if (_disposed) return;
    if (_syncPort is HubKnowledgeSyncPort) {
      (_syncPort! as HubKnowledgeSyncPort).failPendingRequests(
        'Relay Hub disconnected.',
      );
    }
    _syncStatus = MobileKnowledgeSyncStatus.offline;
    _notifyIfAlive();
  }

  /// Triggered on inbound `knowledge.changed { authorityNodeId, rev }` push.
  void handleKnowledgeChanged(String authorityNodeId, int rev) {
    if (_disposed) return;
    final cleanAuthority = authorityNodeId.trim();
    if (cleanAuthority.isEmpty) return;
    if (rev <= _store.currentRev && !hasPendingOutbox) {
      return;
    }
    _activeAuthorityNodeId = cleanAuthority;
    unawaited(syncWithAuthority(authorityNodeIdOverride: cleanAuthority));
  }

  /// Runs a coalesced single-flight follower sync: drains `kb_sync_outbox`
  /// idempotently and catches up via `knowledge.patches.req` (with automatic
  /// `knowledge.snapshot.req` fallback when required).
  Future<int> syncWithAuthority({String? authorityNodeIdOverride}) {
    if (_disposed) return Future<int>.value(_store.currentRev);
    if (_inFlightSync != null) {
      _syncQueuedAgain = true;
      if (authorityNodeIdOverride != null &&
          authorityNodeIdOverride.trim().isNotEmpty) {
        _queuedAuthorityOverride = authorityNodeIdOverride.trim();
      }
      return _inFlightSync!;
    }
    final future = _runCoalescedSync(
      authorityNodeIdOverride: authorityNodeIdOverride,
    );
    _inFlightSync = future;
    return future;
  }

  Future<int> _runCoalescedSync({String? authorityNodeIdOverride}) async {
    var nextOverride = authorityNodeIdOverride?.trim();
    try {
      while (!_disposed) {
        _syncQueuedAgain = false;
        _queuedAuthorityOverride = null;
        await _executeSingleSyncPass(authorityNodeIdOverride: nextOverride);
        if (!_syncQueuedAgain || _disposed) {
          break;
        }
        nextOverride = _queuedAuthorityOverride;
      }
      return _store.currentRev;
    } finally {
      _inFlightSync = null;
      _syncQueuedAgain = false;
      _queuedAuthorityOverride = null;
    }
  }

  Future<void> _executeSingleSyncPass({String? authorityNodeIdOverride}) async {
    final port = _syncPort;
    if (port == null || !_isHubConnectedProvider()) {
      _syncStatus = MobileKnowledgeSyncStatus.offline;
      _notifyIfAlive();
      return;
    }

    final targetAuthority = (authorityNodeIdOverride?.isNotEmpty == true)
        ? authorityNodeIdOverride!
        : _resolveAuthorityNodeId();
    if (targetAuthority == null || targetAuthority.isEmpty) {
      _syncStatus = MobileKnowledgeSyncStatus.waitingForAuthority;
      _notifyIfAlive();
      return;
    }

    _activeAuthorityNodeId = targetAuthority;
    _syncStatus = MobileKnowledgeSyncStatus.syncing;
    _lastSyncError = null;
    _notifyIfAlive();

    try {
      await _engine.syncFollower(
        syncPort: port,
        authorityNodeId: targetAuthority,
      );
      if (_store.peekOutbox().isNotEmpty) {
        // Re-project any still-pending local mutations on top of newly synced
        // authoritative state so the user never sees local edits vanish.
        _store.reapplyOutboxOptimistically();
      }
      _lastSyncedAtMs = _clock();
      _lastSyncError = null;
      _syncStatus = MobileKnowledgeSyncStatus.synced;
      _notifyIfAlive();
    } catch (err) {
      if (_store.peekOutbox().isNotEmpty) {
        _store.reapplyOutboxOptimistically();
      }
      _lastSyncError = err.toString();
      _syncStatus = _isHubConnectedProvider()
          ? MobileKnowledgeSyncStatus.error
          : MobileKnowledgeSyncStatus.offline;
      PdaDiagnosticsLog.instance.warn(
        'knowledge',
        'Follower knowledge sync with $targetAuthority failed: $err',
      );
      _notifyIfAlive();
    }
  }

  /// Elects the tenant's Primary Knowledge Authority node ID.
  ///
  /// Selection order:
  /// 1. Explicit [preferredAuthorityNodeId] when online.
  /// 2. Current [_activeAuthorityNodeId] (hysteresis) when still online.
  /// 3. Persisted `store.authorityNodeId` when online.
  /// 4. First online Desktop node (`kind == 'desktop'`).
  /// 5. First online non-local remote node.
  String? _resolveAuthorityNodeId() {
    final selfHubId = _localHubDeviceIdProvider().trim();
    final onlineRemotes = _nodesProvider()
        .where((node) {
          if (!node.online) return false;
          final id = node.nodeId.trim();
          if (id.isEmpty || id == kLocalPhoneNodeId) return false;
          if (node.kind.toLowerCase() == 'local') return false;
          if (selfHubId.isNotEmpty && id == selfHubId) return false;
          return true;
        })
        .toList(growable: false);
    if (onlineRemotes.isEmpty) return null;

    bool isOnline(String? id) {
      final clean = id?.trim() ?? '';
      if (clean.isEmpty) return false;
      return onlineRemotes.any((n) => n.nodeId == clean);
    }

    if (isOnline(_preferredAuthorityNodeId)) return _preferredAuthorityNodeId;
    if (isOnline(_activeAuthorityNodeId)) return _activeAuthorityNodeId;
    if (isOnline(_store.authorityNodeId)) return _store.authorityNodeId;

    for (final node in onlineRemotes) {
      if (node.kind.toLowerCase() == 'desktop') {
        return node.nodeId;
      }
    }
    return onlineRemotes.first.nodeId;
  }

  String _deriveFolderId(String name) {
    final slug = normalizeTagName(name);
    if (slug.isEmpty) {
      return 'fld-${_idGenerator().substring(0, 8)}';
    }
    final candidate = 'fld-$slug';
    if (_store.getFolder(candidate) == null) {
      return candidate;
    }
    return '$candidate-${_idGenerator().substring(0, 6)}';
  }

  /// Flushes any queued atomic disk writes on backgrounding or shutdown.
  Future<void> flush() => _store.flush();

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_syncPort is HubKnowledgeSyncPort) {
      (_syncPort! as HubKnowledgeSyncPort).onKnowledgeChanged = null;
    }
    unawaited(_store.dispose());
    super.dispose();
  }
}

const Object _omitField = Object();
