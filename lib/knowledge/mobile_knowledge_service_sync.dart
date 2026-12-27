part of 'mobile_knowledge_service.dart';

/// Event-driven synchronization and Primary Authority election for
/// [MobileKnowledgeService] (`ADR 0016 §4.2`, zero background polling).
extension MobileKnowledgeServiceSync on MobileKnowledgeService {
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
    late final Future<int> future;
    future = _runCoalescedSync(
      epoch: _tenantEpoch,
      authorityNodeIdOverride: authorityNodeIdOverride,
      selfFuture: () => future,
    );
    _inFlightSync = future;
    return future;
  }

  Future<int> _runCoalescedSync({
    required int epoch,
    required Future<int> Function() selfFuture,
    String? authorityNodeIdOverride,
  }) async {
    var nextOverride = authorityNodeIdOverride?.trim();
    try {
      while (!_disposed && epoch == _tenantEpoch) {
        _syncQueuedAgain = false;
        _queuedAuthorityOverride = null;
        await _executeSingleSyncPass(
          epoch: epoch,
          authorityNodeIdOverride: nextOverride,
        );
        if (!_syncQueuedAgain || _disposed || epoch != _tenantEpoch) {
          break;
        }
        nextOverride = _queuedAuthorityOverride;
      }
      return _store.currentRev;
    } finally {
      if (identical(_inFlightSync, selfFuture())) {
        _inFlightSync = null;
        _syncQueuedAgain = false;
        _queuedAuthorityOverride = null;
      }
    }
  }

  Future<void> _executeSingleSyncPass({
    required int epoch,
    String? authorityNodeIdOverride,
  }) async {
    if (_disposed || epoch != _tenantEpoch) return;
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

    var evictedAnyOutbox = false;
    try {
      // 1. Drain offline FIFO outbox idempotently on Primary Authority.
      for (final pending in _store.peekOutbox()) {
        final commitRes = await port.commitPatch(
          authorityNodeId: targetAuthority,
          patch: pending,
        );
        if (_disposed || epoch != _tenantEpoch) return;
        if (commitRes.ok || _isPermanentDomainRejection(commitRes.conflictCode)) {
          if (!commitRes.ok) {
            if (_rejectedOutboxResults.length >= 64) {
              _rejectedOutboxResults.remove(_rejectedOutboxResults.keys.first);
            }
            _rejectedOutboxResults[pending.clientOpId] = (
              conflictCode: commitRes.conflictCode,
              error: commitRes.error,
            );
          }
          _store.ackOutbox(pending.clientOpId);
          evictedAnyOutbox = true;
        } else {
          break;
        }
      }

      // 2. Fetch incremental patches (looping pages if > 200) or full snapshot
      //    while keeping optimistic UI state undisturbed across awaits.
      var cursorRev = _store.currentRev;
      final fetchedPatches = <CurationPatch>[];
      KnowledgeSnapshot? fetchedSnapshot;
      const maxPages = 20;

      for (var page = 0; page < maxPages; page++) {
        final catchUp = await port.fetchPatches(
          authorityNodeId: targetAuthority,
          afterRev: cursorRev,
        );
        if (_disposed || epoch != _tenantEpoch) return;

        final needsSnapshot =
            catchUp.requiresSnapshot ||
            catchUp.patches.any((p) => p.revertsPatchId != null);
        if (needsSnapshot) {
          fetchedSnapshot = await port.fetchSnapshot(
            authorityNodeId: targetAuthority,
            includeArchived: true,
            includePruned: true,
          );
          if (_disposed || epoch != _tenantEpoch) return;
          break;
        }

        var highestRev = cursorRev;
        for (final remotePatch in catchUp.patches) {
          final rev = remotePatch.rev ?? 0;
          if (rev > cursorRev) {
            fetchedPatches.add(remotePatch);
            if (rev > highestRev) highestRev = rev;
          }
        }
        if (highestRev <= cursorRev || highestRev >= catchUp.currentRev) {
          break;
        }
        cursorRev = highestRev;
      }

      // 3. Synchronously rewind optimistic overlay -> apply authoritative
      //    snapshot/patches -> re-project any remaining outbox entries.
      if (fetchedSnapshot != null ||
          fetchedPatches.isNotEmpty ||
          evictedAnyOutbox) {
        _store.applyAuthoritativeUpdate(() {
          if (fetchedSnapshot != null) {
            _store.replaceFromSnapshot(fetchedSnapshot);
            return;
          }
          for (final remotePatch in fetchedPatches) {
            if ((remotePatch.rev ?? 0) <= _store.currentRev) continue;
            _engine.commitPatch(remotePatch);
          }
        });
      }

      _lastSyncedAtMs = _clock();
      _lastSyncError = null;
      _syncStatus = MobileKnowledgeSyncStatus.synced;
      _notifyIfAlive();
    } catch (err) {
      if (_disposed || epoch != _tenantEpoch) return;
      if (evictedAnyOutbox || _store.peekOutbox().isNotEmpty) {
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
  /// 1. Current [_activeAuthorityNodeId] (hysteresis) when still online.
  /// 2. Persisted `store.authorityNodeId` when online.
  /// 3. First online Desktop node (`kind == 'desktop'`).
  /// 4. First online non-local remote node.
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

    if (isOnline(_activeAuthorityNodeId)) return _activeAuthorityNodeId;
    if (isOnline(_store.authorityNodeId)) return _store.authorityNodeId;

    for (final node in onlineRemotes) {
      if (node.kind.toLowerCase() == 'desktop') {
        return node.nodeId;
      }
    }
    return onlineRemotes.first.nodeId;
  }

  static bool _isPermanentDomainRejection(String? conflictCode) {
    return switch (conflictCode) {
      'compaction_stale' ||
      'grounding_failed' ||
      'isolation_boundary_crossed' ||
      'invalid_supersedes_scope' ||
      'invalid_supersedes_endpoints' ||
      'invalid_edge' ||
      'no_effective_ops' ||
      'invalid_patch' ||
      'duplicate_patch_id' => true,
      _ => false,
    };
  }
}
