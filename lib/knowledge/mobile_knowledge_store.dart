import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import '../state/async_file_write_queue.dart';
import '../state/pda_diagnostics_log.dart';

/// Identifies a tenant partition (`hubServerUrl`, `userId`) for local knowledge
/// storage (`ADR 0016 §4.3`).
///
/// Switching Hub servers or user accounts resolves to a distinct storage
/// partition so folders, tags, overlays, outbox patches, and Context Radar
/// digests never cross tenant boundaries.
@immutable
final class KnowledgeTenantScope {
  const KnowledgeTenantScope({
    this.hubServerUrl = '',
    this.userId = '',
  });

  final String hubServerUrl;
  final String userId;

  String get normalizedHubServerUrl {
    var s = hubServerUrl.trim().toLowerCase();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  String get normalizedUserId => userId.trim();

  /// Deterministic, path-traversal-safe directory key for this tenant.
  String get storageKey {
    final server = normalizedHubServerUrl;
    final user = normalizedUserId;
    if (server.isEmpty && user.isEmpty) {
      return 'local_default';
    }
    final digest = sha256.convert(utf8.encode('$server|$user')).toString();
    return 'tenant_${digest.substring(0, 24)}';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KnowledgeTenantScope &&
          normalizedHubServerUrl == other.normalizedHubServerUrl &&
          normalizedUserId == other.normalizedUserId;

  @override
  int get hashCode => Object.hash(normalizedHubServerUrl, normalizedUserId);
}

/// Decoupled, tenant-partitioned local persistence store implementing
/// [KnowledgeStore] for Polyglot Mobile (`ADR 0016`, Node N4).
///
/// Persists knowledge tables, reversible curation patch logs, undo snapshots,
/// and the offline FIFO `kb_sync_outbox` atomically via [AsyncFileWriteQueue]
/// into `<storageRootDir>/knowledge/<tenantKey>/polyglot_knowledge.json`
/// without ever touching `local_sessions/` or blocking the UI isolate.
///
/// Follower optimistic-write invariants:
/// - Clients never invent authoritative `rev` numbers.
/// - Local offline/optimistic writes enqueue in `kb_sync_outbox` and project
///   onto live state via [applyOptimisticPatch] while keeping [currentRev] at
///   the last authoritative Primary Authority revision.
/// - On restart, persisted authoritative state and `kb_sync_outbox` are
///   reloaded and pending outbox patches are replayed optimistically so offline
///   mutations remain immediately visible and converge cleanly once synced.
final class MobileKnowledgeStore extends KnowledgeStore {
  MobileKnowledgeStore({
    String? storageRootDir,
    String? explicitFilePath,
    KnowledgeTenantScope tenant = const KnowledgeTenantScope(),
    String initialAuthorityNodeId = '',
    int initialRev = 0,
    this.maxRetainedPatches = 500,
    this.maxRetainedUndoSnapshots = 64,
    KnowledgeClock? clock,
  }) : _tenant = tenant,
       _authorityNodeId = initialAuthorityNodeId.trim(),
       _currentRev = initialRev,
       _clock = clock ?? systemKnowledgeClockMs,
       _filePath = _resolveFilePath(
         storageRootDir: storageRootDir,
         explicitFilePath: explicitFilePath,
         tenant: tenant,
       ) {
    _writeQueue = AsyncFileWriteQueue(
      onError: (filePath, err, _) {
        PdaDiagnosticsLog.instance.warn(
          'knowledge',
          'Failed persisting knowledge store ${p.basename(filePath)}: $err',
        );
      },
    );
  }

  static const String fileName = 'polyglot_knowledge.json';
  static const int _storageFormatVersion = 1;

  final KnowledgeTenantScope _tenant;
  final String? _filePath;
  final int maxRetainedPatches;
  final int maxRetainedUndoSnapshots;
  final KnowledgeClock _clock;
  late final AsyncFileWriteQueue _writeQueue;

  String _authorityNodeId;
  int _currentRev;

  final Map<String, TopicFolder> _folders = <String, TopicFolder>{};
  final Map<String, TagEntry> _tags = <String, TagEntry>{};
  final Map<String, TagAlias> _aliases = <String, TagAlias>{};
  final Map<String, SessionOverlay> _overlays = <String, SessionOverlay>{};
  final Map<String, KnowledgeCard> _cards = <String, KnowledgeCard>{};
  final Map<String, KnowledgeEdge> _edges = <String, KnowledgeEdge>{};

  final List<CurationPatch> _patchLog = <CurationPatch>[];
  final Map<String, CurationPatch> _byClientOpId = <String, CurationPatch>{};
  final Map<String, CurationPatch> _byPatchId = <String, CurationPatch>{};
  final Map<String, KnowledgeSnapshot> _undoSnapshots =
      <String, KnowledgeSnapshot>{};
  final List<String> _undoOrder = <String>[];
  final List<CurationPatch> _outbox = <CurationPatch>[];

  KnowledgeSnapshot? _committedBaseSnapshot;
  bool _optimisticOverlayActive = false;
  bool _persistSuspended = false;
  bool _disposed = false;

  /// Resolves the decoupled file path for a given root directory and tenant.
  static String resolveTenantFilePath({
    required String storageRootDir,
    KnowledgeTenantScope tenant = const KnowledgeTenantScope(),
  }) => p.join(storageRootDir, 'knowledge', tenant.storageKey, fileName);

  static String? _resolveFilePath({
    String? storageRootDir,
    String? explicitFilePath,
    required KnowledgeTenantScope tenant,
  }) {
    final direct = explicitFilePath?.trim() ?? '';
    if (direct.isNotEmpty) return direct;
    final root = storageRootDir?.trim() ?? '';
    if (root.isEmpty) return null;
    return resolveTenantFilePath(storageRootDir: root, tenant: tenant);
  }

  KnowledgeTenantScope get tenant => _tenant;
  String? get filePath => _filePath;
  bool get hasOptimisticOverlay => _optimisticOverlayActive;

  /// Opens and hydrates a [MobileKnowledgeStore] from disk if present.
  static Future<MobileKnowledgeStore> open({
    String? storageRootDir,
    String? explicitFilePath,
    KnowledgeTenantScope tenant = const KnowledgeTenantScope(),
    String initialAuthorityNodeId = '',
    KnowledgeClock? clock,
  }) async {
    final store = MobileKnowledgeStore(
      storageRootDir: storageRootDir,
      explicitFilePath: explicitFilePath,
      tenant: tenant,
      initialAuthorityNodeId: initialAuthorityNodeId,
      clock: clock,
    );
    await store.load();
    return store;
  }

  /// Loads persisted authoritative state, patch log, undo snapshots, and
  /// `kb_sync_outbox` from disk, then replays any un-acked outbox patches
  /// optimistically onto live working tables without advancing [currentRev].
  Future<void> load() async {
    final path = _filePath;
    if (path == null || path.isEmpty) return;
    final file = File(path);
    if (!file.existsSync()) return;

    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        await _backupCorruptFile(file);
        return;
      }
      _hydrateFromPersistedMap(decoded.cast<String, Object?>());
    } on FormatException catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'knowledge',
        'Corrupt knowledge store ${p.basename(path)}: $err',
      );
      await _backupCorruptFile(file);
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'knowledge',
        'Failed loading knowledge store ${p.basename(path)}: $err',
      );
    }
  }

  /// Awaits completion of all queued atomic disk writes.
  Future<void> flush() => _writeQueue.flush();

  Future<void> dispose() async {
    _disposed = true;
    await _writeQueue.flush();
  }

  // ---------------------------------------------------------------------------
  // Optimistic Follower Overlay Helpers
  // ---------------------------------------------------------------------------

  /// Enqueues [patch] in `kb_sync_outbox` (deduplicated by `clientOpId`) and
  /// applies its ops optimistically onto live working tables without advancing
  /// [currentRev] or polluting the authoritative committed patch index.
  void applyOptimisticPatch(CurationPatch patch) {
    if (_disposed) return;
    if (!_optimisticOverlayActive) {
      _committedBaseSnapshot = _captureCurrentTablesSnapshot(
        generatedAtMs: patch.createdAtMs > 0 ? patch.createdAtMs : _clock(),
      );
    }
    if (!_outbox.any((p) => p.clientOpId == patch.clientOpId)) {
      _outbox.add(patch);
    }
    _projectPatchOptimistically(patch);
    _optimisticOverlayActive = true;
    _schedulePersist();
  }

  /// Atomically applies authoritative updates (remote delta patches or a full
  /// snapshot) onto the clean committed base at [currentRev], then re-projects
  /// any still-pending `kb_sync_outbox` entries on top in a single synchronous
  /// turn so committed remote state is never erased by optimistic rewind.
  void applyAuthoritativeUpdate(void Function() applyAuthoritative) {
    if (_disposed) return;
    _persistSuspended = true;
    try {
      if (_optimisticOverlayActive) {
        _rewindOptimisticToCommitted();
      }
      applyAuthoritative();
      if (_outbox.isNotEmpty) {
        _committedBaseSnapshot = _captureCurrentTablesSnapshot(
          generatedAtMs: _clock(),
        );
        for (final pending in _outbox) {
          _projectPatchOptimistically(pending);
        }
        _optimisticOverlayActive = true;
      } else {
        _committedBaseSnapshot = null;
        _optimisticOverlayActive = false;
      }
    } finally {
      _persistSuspended = false;
    }
    _schedulePersist();
  }

  /// Rewinds live working tables to the clean authoritative snapshot at
  /// [currentRev] without discarding queued `kb_sync_outbox` entries.
  void _rewindOptimisticToCommitted() {
    if (!_optimisticOverlayActive) return;
    final base = _committedBaseSnapshot;
    if (base != null) {
      _loadTablesFromSnapshot(base);
    }
    _committedBaseSnapshot = null;
    _optimisticOverlayActive = false;
  }

  /// Replays all un-acked `kb_sync_outbox` entries optimistically on top of
  /// the current authoritative committed tables at [currentRev].
  void reapplyOutboxOptimistically() {
    if (_disposed) return;
    _persistSuspended = true;
    try {
      if (_optimisticOverlayActive) {
        _rewindOptimisticToCommitted();
      }
      if (_outbox.isEmpty) {
        _committedBaseSnapshot = null;
        _optimisticOverlayActive = false;
      } else {
        _committedBaseSnapshot = _captureCurrentTablesSnapshot(
          generatedAtMs: _clock(),
        );
        for (final pending in _outbox) {
          _projectPatchOptimistically(pending);
        }
        _optimisticOverlayActive = true;
      }
    } finally {
      _persistSuspended = false;
    }
    _schedulePersist();
  }

  void _projectPatchOptimistically(CurationPatch patch) {
    final scratch = InMemoryKnowledgeStore(
      authorityNodeId: _authorityNodeId,
      initialRev: _currentRev,
    );
    scratch.replaceFromSnapshot(
      _captureCurrentTablesSnapshot(
        generatedAtMs: patch.createdAtMs > 0 ? patch.createdAtMs : _clock(),
      ),
    );
    final engine = KnowledgeEngine(scratch, clock: _clock);
    engine.commitPatch(
      CurationPatch(
        patchId: patch.patchId,
        clientOpId: patch.clientOpId,
        baseRev: _currentRev,
        expectedRev: null,
        actor: patch.actor,
        deviceId: patch.deviceId,
        ops: patch.ops,
        reason: patch.reason,
        createdAtMs: patch.createdAtMs > 0 ? patch.createdAtMs : _clock(),
      ),
    );
    _loadTablesFromSnapshot(
      scratch.exportSnapshot(generatedAtMs: _clock()),
      preserveRevisionMetadata: true,
    );
  }

  // ---------------------------------------------------------------------------
  // KnowledgeStore Contract Implementation
  // ---------------------------------------------------------------------------

  @override
  String get authorityNodeId => _authorityNodeId;

  @override
  int get currentRev => _currentRev;

  @override
  List<TopicFolder> listFolders({bool includeArchived = false}) {
    final items = _folders.values
        .where((f) => includeArchived || !f.isArchived)
        .toList(growable: false);
    items.sort((a, b) {
      final orderCmp = a.sortOrder.compareTo(b.sortOrder);
      return orderCmp != 0 ? orderCmp : a.id.compareTo(b.id);
    });
    return items;
  }

  @override
  TopicFolder? getFolder(String folderId) => _folders[folderId];

  @override
  void upsertFolder(TopicFolder folder) {
    _folders[folder.id] = folder;
    _schedulePersist();
  }

  @override
  List<TagEntry> listTags({bool includePruned = false}) {
    final items = _tags.values
        .where((t) => includePruned || t.status == TagStatus.active)
        .toList(growable: false);
    items.sort((a, b) => a.canonicalName.compareTo(b.canonicalName));
    return items;
  }

  @override
  TagEntry? getTag(String tagId) => _tags[tagId];

  @override
  void upsertTag(TagEntry tag) {
    _tags[tag.id] = tag;
    _schedulePersist();
  }

  @override
  List<TagAlias> listAliases() {
    final items = _aliases.values.toList(growable: false);
    items.sort((a, b) => a.aliasNormalized.compareTo(b.aliasNormalized));
    return items;
  }

  @override
  TagAlias? getAlias(String aliasNormalized) => _aliases[aliasNormalized];

  @override
  void upsertAlias(TagAlias alias) {
    _aliases[alias.aliasNormalized] = alias;
    _schedulePersist();
  }

  @override
  List<SessionOverlay> listOverlays() {
    final items = _overlays.values.toList(growable: false);
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  SessionOverlay? getOverlay(String sessionKey) => _overlays[sessionKey];

  @override
  void upsertOverlay(SessionOverlay overlay) {
    _overlays[overlay.anchor.sessionKey] = overlay;
    _schedulePersist();
  }

  @override
  List<KnowledgeCard> listCards({bool includeDeleted = false}) {
    final items = _cards.values
        .where((c) => includeDeleted || !c.isDeleted)
        .toList(growable: false);
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  KnowledgeCard? getCard(String cardId) => _cards[cardId];

  @override
  void upsertCard(KnowledgeCard card) {
    _cards[card.id] = card;
    _schedulePersist();
  }

  @override
  List<KnowledgeEdge> listEdges({bool includeDeleted = false}) {
    final items = _edges.values
        .where((e) => includeDeleted || !e.isDeleted)
        .toList(growable: false);
    items.sort((a, b) => a.id.compareTo(b.id));
    return items;
  }

  @override
  KnowledgeEdge? getEdge(String edgeId) => _edges[edgeId];

  @override
  void upsertEdge(KnowledgeEdge edge) {
    _edges[edge.id] = edge;
    _schedulePersist();
  }

  @override
  CurationPatch? findPatchByClientOpId(String clientOpId) =>
      _byClientOpId[clientOpId];

  @override
  CurationPatch? findPatchById(String patchId) => _byPatchId[patchId];

  @override
  List<CurationPatch> listPatchesAfter(int afterRev, {int limit = 200}) {
    return _patchLog
        .where((p) => (p.rev ?? 0) > afterRev)
        .take(limit)
        .toList(growable: false);
  }

  @override
  void recordCommittedPatch(
    CurationPatch patch, {
    required KnowledgeSnapshot undoBeforeSnapshot,
  }) {
    assert(
      !_optimisticOverlayActive,
      'Committed patches must be applied through applyAuthoritativeUpdate '
      'while optimistic overlay is rewound.',
    );
    final assignedRev = patch.rev ?? (_currentRev + 1);
    final stored = patch.copyWith(rev: assignedRev);
    _currentRev = assignedRev;
    _patchLog.add(stored);
    _byClientOpId[stored.clientOpId] = stored;
    _byPatchId[stored.patchId] = stored;

    _undoSnapshots[stored.patchId] = undoBeforeSnapshot;
    _undoOrder.remove(stored.patchId);
    _undoOrder.add(stored.patchId);

    _trimPatchHistory();
    _committedBaseSnapshot = null;
    _schedulePersist();
  }

  @override
  KnowledgeSnapshot? getUndoSnapshot(String patchId) => _undoSnapshots[patchId];

  @override
  KnowledgeSnapshot exportSnapshot({required int generatedAtMs}) =>
      _captureCurrentTablesSnapshot(generatedAtMs: generatedAtMs);

  @override
  void replaceFromSnapshot(KnowledgeSnapshot snapshot) {
    _loadTablesFromSnapshot(snapshot);
    _committedBaseSnapshot = null;
    _optimisticOverlayActive = false;
    _schedulePersist();
  }

  @override
  void enqueueOutbox(CurationPatch patch) {
    if (_outbox.any((p) => p.clientOpId == patch.clientOpId)) {
      return;
    }
    _outbox.add(patch);
    _schedulePersist();
  }

  @override
  List<CurationPatch> peekOutbox() => List<CurationPatch>.unmodifiable(_outbox);

  @override
  void ackOutbox(String clientOpId) {
    final beforeLen = _outbox.length;
    _outbox.removeWhere((p) => p.clientOpId == clientOpId);
    if (_outbox.length == beforeLen) return;
    if (_optimisticOverlayActive && _outbox.isEmpty) {
      // Restore clean authoritative snapshot at currentRev so follower delta
      // replay (KnowledgeEngine.syncFollower) converges bit-for-bit with
      // Primary without leaving unconfirmed optimistic mutations behind.
      final base = _committedBaseSnapshot;
      if (base != null) {
        _loadTablesFromSnapshot(base);
      }
      _committedBaseSnapshot = null;
      _optimisticOverlayActive = false;
    }
    _schedulePersist();
  }

  // ---------------------------------------------------------------------------
  // Internal Snapshot & Persistence Serialization
  // ---------------------------------------------------------------------------

  KnowledgeSnapshot _captureCurrentTablesSnapshot({
    required int generatedAtMs,
  }) {
    return KnowledgeSnapshot(
      rev: _currentRev,
      authorityNodeId: _authorityNodeId,
      folders: listFolders(includeArchived: true),
      tags: listTags(includePruned: true),
      aliases: listAliases(),
      overlays: listOverlays(),
      cards: listCards(includeDeleted: true),
      edges: listEdges(includeDeleted: true),
      generatedAtMs: generatedAtMs,
    );
  }

  void _loadTablesFromSnapshot(
    KnowledgeSnapshot snapshot, {
    bool preserveRevisionMetadata = false,
  }) {
    if (!preserveRevisionMetadata) {
      _authorityNodeId = snapshot.authorityNodeId;
      _currentRev = snapshot.rev;
    }
    _folders
      ..clear()
      ..addEntries(snapshot.folders.map((f) => MapEntry(f.id, f)));
    _tags
      ..clear()
      ..addEntries(snapshot.tags.map((t) => MapEntry(t.id, t)));
    _aliases
      ..clear()
      ..addEntries(snapshot.aliases.map((a) => MapEntry(a.aliasNormalized, a)));
    _overlays
      ..clear()
      ..addEntries(
        snapshot.overlays.map((o) => MapEntry(o.anchor.sessionKey, o)),
      );
    _cards
      ..clear()
      ..addEntries(snapshot.cards.map((c) => MapEntry(c.id, c)));
    _edges
      ..clear()
      ..addEntries(snapshot.edges.map((e) => MapEntry(e.id, e)));
  }

  void _trimPatchHistory() {
    while (maxRetainedPatches > 0 && _patchLog.length > maxRetainedPatches) {
      final evicted = _patchLog.removeAt(0);
      if (identical(_byClientOpId[evicted.clientOpId], evicted)) {
        _byClientOpId.remove(evicted.clientOpId);
      }
      if (identical(_byPatchId[evicted.patchId], evicted)) {
        _byPatchId.remove(evicted.patchId);
      }
    }
    while (maxRetainedUndoSnapshots > 0 &&
        _undoOrder.length > maxRetainedUndoSnapshots) {
      final oldestPatchId = _undoOrder.removeAt(0);
      _undoSnapshots.remove(oldestPatchId);
    }
  }

  void _hydrateFromPersistedMap(Map<String, Object?> json) {
    _persistSuspended = true;
    try {
      final rawSnap = json['committedSnapshot'];
      if (rawSnap is Map<Object?, Object?>) {
        final snap = KnowledgeSnapshot.fromJson(
          rawSnap.cast<String, Object?>(),
        );
        _loadTablesFromSnapshot(snap);
      }

      _patchLog.clear();
      _byClientOpId.clear();
      _byPatchId.clear();
      final rawPatches = json['patchLog'];
      if (rawPatches is List<Object?>) {
        for (final item in rawPatches) {
          if (item is! Map<Object?, Object?>) continue;
          final patch = CurationPatch.fromJson(item.cast<String, Object?>());
          if (patch.patchId.isEmpty || patch.clientOpId.isEmpty) continue;
          _patchLog.add(patch);
          _byClientOpId[patch.clientOpId] = patch;
          _byPatchId[patch.patchId] = patch;
        }
      }

      _undoSnapshots.clear();
      _undoOrder.clear();
      final rawUndo = json['undoSnapshots'];
      if (rawUndo is Map<Object?, Object?>) {
        for (final entry in rawUndo.entries) {
          final key = entry.key?.toString() ?? '';
          final value = entry.value;
          if (key.isEmpty || value is! Map<Object?, Object?>) continue;
          _undoSnapshots[key] = KnowledgeSnapshot.fromJson(
            value.cast<String, Object?>(),
          );
          _undoOrder.add(key);
        }
      }

      _outbox.clear();
      final rawOutbox = json['outbox'];
      if (rawOutbox is List<Object?>) {
        for (final item in rawOutbox) {
          if (item is! Map<Object?, Object?>) continue;
          final patch = CurationPatch.fromJson(item.cast<String, Object?>());
          if (patch.clientOpId.isEmpty) continue;
          if (!_outbox.any((p) => p.clientOpId == patch.clientOpId)) {
            _outbox.add(patch);
          }
        }
      }

      _committedBaseSnapshot = null;
      _optimisticOverlayActive = false;
      if (_outbox.isNotEmpty) {
        _committedBaseSnapshot = _captureCurrentTablesSnapshot(
          generatedAtMs: _clock(),
        );
        for (final pending in _outbox) {
          _projectPatchOptimistically(pending);
        }
        _optimisticOverlayActive = true;
      }
    } finally {
      _persistSuspended = false;
    }
  }

  Map<String, Object?> _toPersistedJson() {
    final authoritativeSnapshot = _optimisticOverlayActive &&
            _committedBaseSnapshot != null
        ? _committedBaseSnapshot!
        : _captureCurrentTablesSnapshot(generatedAtMs: _clock());
    return <String, Object?>{
      'formatVersion': _storageFormatVersion,
      'tenantKey': _tenant.storageKey,
      'committedSnapshot': authoritativeSnapshot.toJson(),
      'patchLog': _patchLog.map((p) => p.toJson()).toList(growable: false),
      'undoSnapshots': <String, Object?>{
        for (final id in _undoOrder)
          if (_undoSnapshots.containsKey(id)) id: _undoSnapshots[id]!.toJson(),
      },
      'outbox': _outbox.map((p) => p.toJson()).toList(growable: false),
    };
  }

  void _schedulePersist() {
    if (_disposed || _persistSuspended) return;
    final path = _filePath;
    if (path == null || path.isEmpty) return;
    _writeQueue.enqueueWrite(path, jsonEncode(_toPersistedJson()));
  }

  static Future<void> _backupCorruptFile(File file) async {
    try {
      if (!file.existsSync()) return;
      final backupPath = '${file.path}.corrupt';
      final backup = File(backupPath);
      if (backup.existsSync()) {
        await backup.delete();
      }
      await file.rename(backupPath);
    } catch (_) {
      // Best-effort recovery.
    }
  }
}
