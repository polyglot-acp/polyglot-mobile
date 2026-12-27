import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../state/local_acpd_service.dart';
import '../state/pda_diagnostics_log.dart';
import 'hub_knowledge_sync_port.dart';
import 'mobile_knowledge_store.dart';

part 'mobile_knowledge_service_kb.dart';
part 'mobile_knowledge_service_kb_graph.dart';
part 'mobile_knowledge_service_sync.dart';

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
    this.entityId,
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
  final String? entityId;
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
    if (entityId != null) 'entityId': entityId,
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
    KnowledgeEmbeddingProvider? embeddingProvider,
    this.radarBuilder = const ContextRadarBuilder(),
    this.compactionPlanner = const CompactionPlanner(),
    this.consolidator = const KbConsolidator(),
    this.groundingValidator = const GroundingValidator(),
  }) : _store = store ?? MobileKnowledgeStore(),
       _isHubConnectedProvider = isHubConnectedProvider ?? _alwaysFalse,
       _nodesProvider = nodesProvider ?? _emptyNodes,
       _localNodeIdProvider = localNodeIdProvider ?? _defaultLocalNodeId,
       _localHubDeviceIdProvider = localHubDeviceIdProvider ?? _emptyString,
       _clock = clock ?? systemKnowledgeClockMs,
       _idGenerator = idGenerator ?? generateUuidV4 {
    _embeddingProvider = embeddingProvider;
    _engine = KnowledgeEngine(
      _store,
      clock: _clock,
      groundingValidator: groundingValidator,
    );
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
  KnowledgeEmbeddingProvider? _embeddingProvider;
  final ContextRadarBuilder radarBuilder;
  final CompactionPlanner compactionPlanner;
  final KbConsolidator consolidator;
  final GroundingValidator groundingValidator;

  String? _activeAuthorityNodeId;
  MobileKnowledgeSyncStatus _syncStatus = MobileKnowledgeSyncStatus.idle;
  String? _lastSyncError;
  int? _lastSyncedAtMs;
  Future<int>? _inFlightSync;
  bool _syncQueuedAgain = false;
  String? _queuedAuthorityOverride;
  int _tenantEpoch = 0;
  String? _pendingTenantFilePath;
  bool _disposed = false;
  final Map<String, ({String? conflictCode, String? error})>
  _rejectedOutboxResults =
      <String, ({String? conflictCode, String? error})>{};

  // ---------------------------------------------------------------------------
  // Reactive Read Surface (Wave 3 UI, MCP, Radar Hook)
  // ---------------------------------------------------------------------------

  MobileKnowledgeStore get store => _store;
  KnowledgeEngine get engine => _engine;
  KnowledgeEmbeddingProvider? get embeddingProvider => _embeddingProvider;
  KnowledgeTenantScope get tenant => _store.tenant;
  int get currentRev => _store.currentRev;
  String get authorityNodeId => _store.authorityNodeId;
  String? get primaryAuthorityNodeId => _resolveAuthorityNodeId();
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

  /// Attaches or replaces the optional Stage 2 [KnowledgeEmbeddingProvider].
  ///
  /// Defaults to `null` (pure-local lexical + verbatim `entities[]` + canonical
  /// `topicTags` retrieval with zero cloud API calls). External providers are
  /// strictly gated by [canSendCardToCloudEmbedding].
  void attachEmbeddingProvider(KnowledgeEmbeddingProvider? provider) {
    _embeddingProvider = provider;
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

  /// Opens and switches to the tenant-partitioned local store for [tenant].
  ///
  /// Bumps [_tenantEpoch] and fails any in-flight sync RPCs before swapping
  /// stores so switching Hub servers or accounts never leaks state or status
  /// across tenant boundaries.
  Future<void> configureTenant({
    required String storageRootDir,
    required KnowledgeTenantScope tenant,
  }) async {
    if (_disposed) return;
    final expectedPath = MobileKnowledgeStore.resolveTenantFilePath(
      storageRootDir: storageRootDir,
      tenant: tenant,
    );
    if (_pendingTenantFilePath == null &&
        _store.tenant == tenant &&
        _store.filePath == expectedPath) {
      return;
    }

    final epoch = ++_tenantEpoch;
    _pendingTenantFilePath = expectedPath;
    _inFlightSync = null;
    _syncQueuedAgain = false;
    _queuedAuthorityOverride = null;
    if (_syncPort is HubKnowledgeSyncPort) {
      (_syncPort! as HubKnowledgeSyncPort).failPendingRequests(
        'Knowledge tenant switched.',
      );
    }

    final previousStore = _store;
    await previousStore.flush();
    if (_disposed || epoch != _tenantEpoch) return;

    final nextStore = await MobileKnowledgeStore.open(
      storageRootDir: storageRootDir,
      tenant: tenant,
      clock: _clock,
    );
    if (_disposed || epoch != _tenantEpoch) {
      await nextStore.dispose();
      return;
    }

    _pendingTenantFilePath = null;
    _store = nextStore;
    _engine = KnowledgeEngine(
      _store,
      clock: _clock,
      groundingValidator: groundingValidator,
    );
    _activeAuthorityNodeId = _store.authorityNodeId.isNotEmpty
        ? _store.authorityNodeId
        : null;
    _lastSyncError = null;
    _lastSyncedAtMs = null;
    _rejectedOutboxResults.clear();
    _syncStatus = MobileKnowledgeSyncStatus.idle;
    await previousStore.dispose();
    _notifyIfAlive();
  }

  List<TopicFolder> listFolders({bool includeArchived = false}) =>
      _store.listFolders(includeArchived: includeArchived);

  TopicFolder? getFolder(String folderId) => _store.getFolder(folderId);

  List<TagEntry> listTags({bool includePruned = false}) =>
      _store.listTags(includePruned: includePruned);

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
    String? entityId,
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

    final optimisticRes = _store.tryApplyOptimisticPatch(patch);
    if (!optimisticRes.ok) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        patchId: resolvedPatchId,
        clientOpId: resolvedClientOpId,
        entityId: entityId,
        conflictCode: optimisticRes.conflictCode,
        error: optimisticRes.error,
      );
    }

    if (optimisticRes.duplicate) {
      final stillQueuedDup = _store.peekOutbox().any(
        (p) => p.clientOpId == resolvedClientOpId,
      );
      return MobileKnowledgeMutationResult(
        ok: true,
        rev: optimisticRes.rev,
        patchId: resolvedPatchId,
        clientOpId: resolvedClientOpId,
        entityId: entityId,
        queuedOffline: stillQueuedDup,
        synced: !stillQueuedDup,
        duplicate: true,
        appliedOpCount: optimisticRes.appliedOpCount,
      );
    }

    _notifyIfAlive();

    var synced = false;
    ({String? conflictCode, String? error})? remoteRejection;
    if (attemptImmediateSync &&
        _syncPort != null &&
        _isHubConnectedProvider() &&
        _resolveAuthorityNodeId() != null) {
      try {
        await syncWithAuthority();
        remoteRejection = _rejectedOutboxResults.remove(resolvedClientOpId);
        synced =
            remoteRejection == null &&
            !_store.peekOutbox().any(
              (p) => p.clientOpId == resolvedClientOpId,
            );
      } catch (_) {
        // Optimistic patch remains safely queued in kb_sync_outbox.
      }
    }

    if (remoteRejection != null) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        patchId: resolvedPatchId,
        clientOpId: resolvedClientOpId,
        entityId: entityId,
        conflictCode: remoteRejection.conflictCode ?? 'remote_rejected',
        error:
            remoteRejection.error ??
            'Primary Authority rejected patch "$resolvedPatchId".',
      );
    }

    final stillQueued = _store.peekOutbox().any(
      (p) => p.clientOpId == resolvedClientOpId,
    );
    return MobileKnowledgeMutationResult(
      ok: true,
      rev: _store.currentRev,
      patchId: resolvedPatchId,
      clientOpId: resolvedClientOpId,
      entityId: entityId,
      queuedOffline: stillQueued,
      synced: synced && !stillQueued,
      appliedOpCount: optimisticRes.appliedOpCount,
    );
  }

  /// Convenience wrapper to file/tag a session and update its 1-line digest.
  ///
  /// Pass [clearFolder] or [clearDigest] to explicitly clear the existing
  /// folder assignment or digest summary; omitting both leaves those fields
  /// unchanged.
  Future<MobileKnowledgeMutationResult> fileSession({
    required String sessionId,
    String? sourceNodeId,
    String? folderId,
    bool clearFolder = false,
    List<String>? tags,
    List<String>? proposeNewTags,
    bool replaceTags = false,
    String? digestSummary,
    bool clearDigest = false,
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
      if (clearFolder) 'folderId': null else 'folderId': ?folderId,
      'tags': ?tags,
      'proposeNewTags': ?proposeNewTags,
      if (replaceTags) 'replaceTags': true,
      if (clearDigest) 'digestSummary': null else 'digestSummary': ?digestSummary,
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
      entityId: resolvedId,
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

  /// Reverts a pending local `kb_sync_outbox` patch before it commits on the
  /// Primary Authority.
  ///
  /// Followers never fabricate authoritative `rev` numbers locally: attempting
  /// to undo an already-synced patch returns `undo_requires_primary_authority`
  /// so linear `rev` convergence with Primary Authority is preserved.
  MobileKnowledgeMutationResult undoPatch({
    required String targetPatchId,
    CurationActor actor = CurationActor.user,
    String? callerFolderId,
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

    final outboxMatches = _store
        .peekOutbox()
        .where((p) => p.patchId == cleanTarget)
        .toList(growable: false);
    if (outboxMatches.isNotEmpty) {
      if (!actor.isHuman && outboxMatches.any((p) => p.actor.isHuman)) {
        return MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          patchId: cleanTarget,
          conflictCode: 'patch_protected',
          error:
              'Patch "$cleanTarget" was authored by a human user and cannot '
              'be undone by an autonomous actor.',
        );
      }
      if (callerFolderId != null) {
        final foldersById = <String, TopicFolder>{
          for (final f in _store.listFolders(includeArchived: true)) f.id: f,
        };
        for (final match in outboxMatches) {
          if (!_isPatchIsolationCompatible(
            match,
            callerFolderId: callerFolderId,
            foldersById: foldersById,
          )) {
            return MobileKnowledgeMutationResult(
              ok: false,
              rev: _store.currentRev,
              patchId: cleanTarget,
              conflictCode: 'isolation_boundary_crossed',
              error:
                  'Cannot undo patch "$cleanTarget" across a '
                  'FolderScope.isolated boundary.',
            );
          }
        }
      }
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

    if (_store.findPatchById(cleanTarget) != null ||
        _store.getUndoSnapshot(cleanTarget) != null) {
      return MobileKnowledgeMutationResult(
        ok: false,
        rev: _store.currentRev,
        conflictCode: 'undo_requires_primary_authority',
        error:
            'Patch "$cleanTarget" is already synced with Primary Authority and '
            'must be reverted on the Primary Authority node.',
      );
    }

    return MobileKnowledgeMutationResult(
      ok: false,
      rev: _store.currentRev,
      conflictCode: 'undo_snapshot_missing',
      error: 'No pending undoable patch found for "$cleanTarget".',
    );
  }

  bool _isPatchIsolationCompatible(
    CurationPatch patch, {
    required String callerFolderId,
    required Map<String, TopicFolder> foldersById,
  }) {
    bool checkFolder(String? targetFolderId) =>
        areFolderIsolationScopesCompatible(
          sourceFolderId: callerFolderId,
          targetFolderId: targetFolderId,
          foldersById: foldersById,
        );

    for (final op in patch.ops) {
      final f = op.fields;
      final explicitFolder = (f['folderId'] as String?)?.trim();
      if (explicitFolder != null &&
          explicitFolder.isNotEmpty &&
          !checkFolder(explicitFolder)) {
        return false;
      }
      final cardMap =
          (f['card'] as Map<Object?, Object?>?)?.cast<String, Object?>() ?? f;
      final cardFolder = (cardMap['folderId'] as String?)?.trim();
      if (cardFolder != null &&
          cardFolder.isNotEmpty &&
          !checkFolder(cardFolder)) {
        return false;
      }
      for (final idKey in const <String>[
        'cardId',
        'edgeId',
        'id',
        'fromId',
        'toId',
      ]) {
        final rawId = (cardMap[idKey] as String?)?.trim();
        if (rawId != null && rawId.isNotEmpty) {
          final card = _store.getCard(rawId);
          if (card != null && !checkFolder(card.folderId)) {
            return false;
          }
          final edge = _store.getEdge(rawId);
          if (edge != null) {
            final fromCard = _store.getCard(edge.fromId);
            final toCard = _store.getCard(edge.toId);
            if ((fromCard != null && !checkFolder(fromCard.folderId)) ||
                (toCard != null && !checkFolder(toCard.folderId))) {
              return false;
            }
          }
        }
      }
    }
    return true;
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
    _tenantEpoch++;
    if (_syncPort is HubKnowledgeSyncPort) {
      (_syncPort! as HubKnowledgeSyncPort).onKnowledgeChanged = null;
    }
    unawaited(_store.dispose());
    super.dispose();
  }
}
