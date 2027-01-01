import 'dart:async';

import 'package:polyglot_core/polyglot_core.dart';

import 'pda_remote_catalog_state.dart';

/// Fetches a single paginated `session.entry.detail.get` response via the
/// connection-wide single-flight scheduler (`ADR 0007 §4.3`).
typedef PdaEntryDetailFetcher =
    Future<SessionEntryDetailResult> Function({
      required String nodeId,
      required String sessionId,
      required DetailTarget target,
      List<DetailKind>? kinds,
      DetailPageCursor? cursor,
      String? ifNoneMatchTag,
      HubRelayCancellationToken? cancelToken,
    });

/// Pure-Dart mobile manager for on-demand remote entry detail fetching,
/// running-entry `detailTag` pull scheduling, and oversized approval detail
/// pagination (`ADR 0007 §2.4, §4.5, §4.7`).
///
/// Hard invariants enforced:
/// - Unopened cards emit **0** detail requests (including across scroll,
///   reconnect, and re-subscribe).
/// - Expanding a card serves from local cache (0 wire requests) when
///   `detailTag` is unchanged and all pages are complete.
/// - Multi-part running entries reload cleanly from start when earlier parts
///   grow (`EntryDetailReassembler.resumeCursor == null`), never silently
///   dropping earlier-part bytes.
/// - Multi-part cross-page `detailTag` drift triggers a bounded 1-shot catch-up
///   reload via [RunningDetailPullController]; persistent drift stops cleanly
///   and flags `isDetailIncomplete = true` for manual Retry (never loops).
/// - Snapshot resync and WebSocket disconnect NEVER silently blank already
///   rendered detail content: expanded cards retain their rendered body with a
///   clear `isDetailStale` / retry state, and reconnect emits **0** automatic
///   detail requests.
/// - Per-page timeouts (`15 s`) never auto-retry; they surface error state for
///   explicit manual retry.
final class PdaRemoteDetailManager {
  PdaRemoteDetailManager({
    required this.isConnected,
    required this.getEntries,
    required this.getOverlay,
    required this.applyUpdate,
    this.onFetchEntryDetail,
  });

  final bool Function() isConnected;
  final List<HubRemoteTranscriptEntry>? Function(String sessionKey) getEntries;
  final PdaRemoteSessionCatalogOverlay? Function(String sessionKey) getOverlay;
  final void Function(
    String sessionKey,
    List<HubRemoteTranscriptEntry> entries,
    PdaRemoteSessionCatalogOverlay overlay,
  )
  applyUpdate;
  final PdaEntryDetailFetcher? onFetchEntryDetail;

  final Map<String, Map<String, EntryDetailReassembler>> _reassemblersBySession =
      <String, Map<String, EntryDetailReassembler>>{};
  final Map<String, Map<String, RunningDetailPullController>>
  _pullControllersBySession =
      <String, Map<String, RunningDetailPullController>>{};
  final Map<String, Map<String, HubRelayCancellationToken>>
  _activeCancelTokens = <String, Map<String, HubRelayCancellationToken>>{};
  final Map<String, Set<String>> _expandedBySession = <String, Set<String>>{};
  final Map<String, Set<String>> _disconnectedExpandedBySession =
      <String, Set<String>>{};
  final Map<String, Map<String, EntryDetailReassembler>>
  _approvalReassemblersBySession =
      <String, Map<String, EntryDetailReassembler>>{};

  static String _entryKey(String entryId, {String? traceEntryId}) =>
      PdaRemoteSessionCatalogOverlay.metaKey(
        entryId,
        traceEntryId: traceEntryId,
      );

  /// Seeds an approval's page-1 [EntryDetailReassembler] when an oversized
  /// `approval.requested` arrives with `inlineDetail`.
  void seedApprovalReassembler({
    required String sessionKey,
    required String approvalId,
    required EntryDetailReassembler reassembler,
  }) {
    _approvalReassemblersBySession
        .putIfAbsent(sessionKey, () => <String, EntryDetailReassembler>{})[
      approvalId
    ] = reassembler;
  }

  /// Removes tracked approval pagination state when resolved.
  void clearApproval({
    required String sessionKey,
    required String approvalId,
  }) {
    _approvalReassemblersBySession[sessionKey]?.remove(approvalId);
  }

  /// Called when the user explicitly expands a remote card (`tool_call`,
  /// `thought`, `local_shell`, or `landedTrace` item) or taps manual Retry.
  Future<void> requestEntryDetail({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    required String entryId,
    String? traceEntryId,
    bool forceRetry = false,
  }) async {
    final fetcher = onFetchEntryDetail;
    if (fetcher == null || !isConnected()) {
      // Offline expand/retry preserves any rendered content and marks stale.
      final entries = getEntries(sessionKey);
      final overlay = getOverlay(sessionKey);
      if (entries != null && overlay != null) {
        final eKey = _entryKey(entryId, traceEntryId: traceEntryId);
        final prevMeta =
            overlay.entryMetaById[eKey] ?? const PdaRemoteCatalogEntryMeta();
        applyUpdate(
          sessionKey,
          entries,
          overlay.withEntryMeta(
            eKey,
            prevMeta.copyWith(
              isDetailLoading: false,
              isDetailStale: true,
              detailError: 'Disconnected. Reconnect and tap Retry to load.',
            ),
          ),
        );
      }
      return;
    }

    final eKey = _entryKey(entryId, traceEntryId: traceEntryId);
    _disconnectedExpandedBySession[sessionKey]?.remove(eKey);
    _expandedBySession
        .putIfAbsent(sessionKey, () => <String>{})
        .add(eKey);

    final overlay = getOverlay(sessionKey);
    final meta = overlay?.entryMeta(entryId, traceEntryId: traceEntryId);

    final reassembler = _reassemblersBySession
        .putIfAbsent(sessionKey, () => <String, EntryDetailReassembler>{})
        .putIfAbsent(eKey, EntryDetailReassembler.new);

    // Serve from local cache with 0 wire requests when detailTag is unchanged
    // and all pages are complete & non-stale.
    if (!forceRetry &&
        meta != null &&
        meta.isDetailLoaded &&
        !meta.isDetailIncomplete &&
        !meta.isDetailStale &&
        !reassembler.hasMore &&
        meta.detailTag != null &&
        reassembler.detailTag == meta.detailTag) {
      return;
    }

    if (forceRetry) {
      reassembler.clear();
    }

    final target = EntryDetailTarget(
      entryId: entryId,
      traceEntryId: traceEntryId,
    );
    late final RunningDetailPullController controller;
    controller = _pullControllersBySession
        .putIfAbsent(
          sessionKey,
          () => <String, RunningDetailPullController>{},
        )
        .putIfAbsent(
          eKey,
          () => RunningDetailPullController(
            target: target,
            reassembler: reassembler,
            fetcher: ({
              required target,
              cursor,
              ifNoneMatchTag,
            }) async {
              final tokens = _activeCancelTokens.putIfAbsent(
                sessionKey,
                () => <String, HubRelayCancellationToken>{},
              );
              tokens[eKey]?.cancel();
              final token = HubRelayCancellationToken();
              tokens[eKey] = token;
              try {
                return await fetcher(
                  nodeId: nodeId,
                  sessionId: sessionId,
                  target: target,
                  cursor: cursor,
                  ifNoneMatchTag: ifNoneMatchTag,
                  cancelToken: token,
                );
              } finally {
                if (identical(tokens[eKey], token)) {
                  tokens.remove(eKey);
                }
              }
            },
            onUpdated: () {
              final curEntries = getEntries(sessionKey);
              final curOverlay = getOverlay(sessionKey);
              if (curEntries == null || curOverlay == null) return;
              final err = controller.lastError;
              final projected = PdaCatalogProjection.applyReassembledEntryDetail(
                entries: curEntries,
                overlay: curOverlay,
                entryId: entryId,
                traceEntryId: traceEntryId,
                reassembler: reassembler,
                isLoading: controller.isLoading,
                error: err?.toString(),
                timedOut: err is HubPageTimeoutException,
              );
              applyUpdate(sessionKey, projected.entries, projected.overlay);
            },
          ),
        );

    if (forceRetry) {
      controller.retry();
    } else {
      controller.expand(currentDetailTag: meta?.detailTag);
    }
  }

  /// Called when a user collapses a remote card: stops any active running pull
  /// immediately without wiping already-cached content.
  void collapseEntryDetail({
    required String sessionKey,
    required String entryId,
    String? traceEntryId,
  }) {
    final eKey = _entryKey(entryId, traceEntryId: traceEntryId);
    _expandedBySession[sessionKey]?.remove(eKey);
    _disconnectedExpandedBySession[sessionKey]?.remove(eKey);
    _pullControllersBySession[sessionKey]?[eKey]?.collapse();
    _activeCancelTokens[sessionKey]?.remove(eKey)?.cancel();
  }

  /// Receives running-entry `detailTag` signals from remote catalog deltas.
  ///
  /// Strictly no-ops when the card is collapsed (0 wire requests). For cards
  /// that were expanded before a disconnect, preserves zero auto-pulls on
  /// reconnect while flagging the retained body stale/incomplete so UI shows
  /// Retry without blanking.
  void onRunningDetailSignal({
    required String sessionKey,
    required PdaRunningDetailSignal signal,
  }) {
    final eKey = _entryKey(signal.entryId, traceEntryId: signal.traceEntryId);
    final expanded = _expandedBySession[sessionKey];
    if (expanded != null && expanded.contains(eKey)) {
      final controller = _pullControllersBySession[sessionKey]?[eKey];
      if (controller == null) return;
      if (controller.isExpanded) {
        controller.onCatalogDetailTagChanged(signal.detailTag);
      } else {
        controller.expand(currentDetailTag: signal.detailTag);
      }
      // If a detail RPC response arrived ahead of the catalog delta, reconcile
      // the catalog metadata cleanly once the matching delta catches up without
      // issuing an extra wire request.
      final reassembler = _reassemblersBySession[sessionKey]?[eKey];
      if (reassembler != null &&
          !controller.isLoading &&
          controller.lastError == null &&
          !reassembler.hasMore &&
          !reassembler.isIncomplete &&
          reassembler.detailTag == signal.detailTag) {
        final curEntries = getEntries(sessionKey);
        final curOverlay = getOverlay(sessionKey);
        final curMeta = curOverlay?.entryMetaById[eKey];
        if (curEntries != null &&
            curOverlay != null &&
            curMeta != null &&
            (!curMeta.isDetailLoaded || curMeta.isDetailStale)) {
          final projected = PdaCatalogProjection.applyReassembledEntryDetail(
            entries: curEntries,
            overlay: curOverlay,
            entryId: signal.entryId,
            traceEntryId: signal.traceEntryId,
            reassembler: reassembler,
            isLoading: false,
          );
          applyUpdate(sessionKey, projected.entries, projected.overlay);
        }
      }
      return;
    }

    final disconnected = _disconnectedExpandedBySession[sessionKey];
    if (disconnected != null && disconnected.contains(eKey)) {
      final reassembler = _reassemblersBySession[sessionKey]?[eKey];
      if (reassembler != null && reassembler.detailTag == signal.detailTag) {
        return;
      }
      final entries = getEntries(sessionKey);
      final overlay = getOverlay(sessionKey);
      final meta = overlay?.entryMetaById[eKey];
      if (entries == null || overlay == null || meta == null) return;
      if (!meta.isDetailStale || !meta.isDetailIncomplete || meta.isDetailLoaded) {
        applyUpdate(
          sessionKey,
          entries,
          overlay.withEntryMeta(
            eKey,
            meta.copyWith(
              isDetailLoaded: false,
              isDetailIncomplete: true,
              isDetailStale: true,
              isDetailLoading: false,
            ),
          ),
        );
      }
    }
  }

  /// Refreshes currently-expanded entries once after an in-session snapshot
  /// resync when their `detailTag` changed while still connected.
  ///
  /// Strictly no-ops after a disconnect because [stopAllOnDisconnect] clears
  /// [_expandedBySession], preserving zero automatic pulls on reconnect while
  /// keeping retained rendered content + stale notice intact.
  void onSnapshotSynced({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    required PdaRemoteSessionCatalogOverlay overlay,
  }) {
    if (!isConnected()) return;
    final expanded = _expandedBySession[sessionKey];
    if (expanded == null || expanded.isEmpty) return;

    final controllers = _pullControllersBySession[sessionKey];
    final reassemblers = _reassemblersBySession[sessionKey];
    for (final eKey in expanded.toList(growable: false)) {
      final meta = overlay.entryMetaById[eKey];
      final nextTag = meta?.detailTag;
      if (nextTag == null || nextTag.isEmpty) continue;
      final reassembler = reassemblers?[eKey];
      if (reassembler != null && reassembler.detailTag == nextTag) continue;

      final controller = controllers?[eKey];
      if (controller != null) {
        if (controller.isExpanded) {
          controller.onCatalogDetailTagChanged(nextTag);
        } else {
          controller.expand(currentDetailTag: nextTag);
        }
      } else {
        final slash = eKey.indexOf('/');
        final entryId = slash > 0 ? eKey.substring(0, slash) : eKey;
        final traceEntryId = slash > 0 && slash + 1 < eKey.length
            ? eKey.substring(slash + 1)
            : null;
        unawaited(
          requestEntryDetail(
            sessionKey: sessionKey,
            nodeId: nodeId,
            sessionId: sessionId,
            entryId: entryId,
            traceEntryId: traceEntryId,
          ),
        );
      }
    }
  }

  /// Loads the next detail page for an oversized pending remote approval
  /// (`ADR 0007 §4.7`). Approve/Reject/Bypass remain enabled regardless.
  Future<void> loadMoreApprovalDetail({
    required String sessionKey,
    required String nodeId,
    required String sessionId,
    required String approvalId,
  }) async {
    final fetcher = onFetchEntryDetail;
    if (fetcher == null || !isConnected()) return;
    final entries = getEntries(sessionKey);
    final overlay = getOverlay(sessionKey);
    final detail = overlay?.approvalDetail(approvalId);
    if (entries == null ||
        overlay == null ||
        detail == null ||
        !detail.hasMoreDetail ||
        detail.isLoadingMore) {
      return;
    }

    applyUpdate(
      sessionKey,
      entries,
      overlay.withApprovalDetail(
        detail.copyWith(isLoadingMore: true, clearLoadMoreError: true),
      ),
    );

    final reassembler = _approvalReassemblersBySession
        .putIfAbsent(sessionKey, () => <String, EntryDetailReassembler>{})
        .putIfAbsent(approvalId, EntryDetailReassembler.new);

    try {
      final result = await fetcher(
        nodeId: nodeId,
        sessionId: sessionId,
        target: ApprovalDetailTarget(approvalId: approvalId),
        cursor: detail.nextCursor ?? reassembler.nextCursor,
      );
      reassembler.applyPage(result);

      final latestEntries = getEntries(sessionKey);
      final latestOverlay = getOverlay(sessionKey);
      final latestDetail = latestOverlay?.approvalDetail(approvalId);
      if (latestEntries == null ||
          latestOverlay == null ||
          latestDetail == null) {
        return;
      }
      applyUpdate(
        sessionKey,
        latestEntries,
        latestOverlay.withApprovalDetail(
          PdaCatalogProjection.applyApprovalDetailReassembler(
            latestDetail,
            reassembler,
            isLoadingMore: false,
          ),
        ),
      );
    } catch (err) {
      final latestEntries = getEntries(sessionKey);
      final latestOverlay = getOverlay(sessionKey);
      final latestDetail = latestOverlay?.approvalDetail(approvalId);
      if (latestEntries == null ||
          latestOverlay == null ||
          latestDetail == null) {
        return;
      }
      applyUpdate(
        sessionKey,
        latestEntries,
        latestOverlay.withApprovalDetail(
          latestDetail.copyWith(
            isLoadingMore: false,
            loadMoreError: err.toString(),
          ),
        ),
      );
    }
  }

  /// Stops all running detail pulls when the user leaves a session screen
  /// (`ADR 0007 §4.5`), keeping cached reassembled details intact if the user
  /// returns while stopping background pulls immediately.
  void leaveSession(String sessionKey) {
    final controllers = _pullControllersBySession[sessionKey];
    if (controllers != null) {
      for (final c in controllers.values) {
        c.collapse();
      }
    }
    final tokens = _activeCancelTokens.remove(sessionKey);
    if (tokens != null) {
      for (final t in tokens.values) {
        t.cancel();
      }
    }
    _expandedBySession.remove(sessionKey);
  }

  /// Stops and discards all detail state for a removed session.
  void clearSession(String sessionKey) {
    leaveSession(sessionKey);
    _pullControllersBySession.remove(sessionKey);
    _disconnectedExpandedBySession.remove(sessionKey);
    _reassemblersBySession.remove(sessionKey);
    _approvalReassemblersBySession.remove(sessionKey);
  }

  /// Stops all running detail pulls across all sessions on transport drop
  /// (`ADR 0007 §4.5`).
  ///
  /// Preserves already-rendered detail content in every expanded card, flags
  /// those expanded entries with `isDetailStale = true` and
  /// `isDetailLoading = false` so the UI surfaces a clear stale/reconnect/retry
  /// notice without blanking, and clears [_expandedBySession] so reconnect
  /// emits **0** automatic detail requests.
  static String _nodeIdFromSessionKey(String sessionKey) {
    final sep = sessionKey.indexOf('::');
    return sep > 0 ? sessionKey.substring(0, sep) : '';
  }

  /// Called on WebSocket disconnect: stops all active running detail pulls and
  /// in-flight detail requests for affected nodes, marks expanded cards with a
  /// stale notice without blanking, and clears [_expandedBySession] so
  /// reconnect emits **0** automatic detail requests.
  ///
  /// When [excludeNodePredicate] returns `true` for a node (e.g. a healthy
  /// peer-pinned direct LAN link), that node's active pulls and expanded
  /// session state remain completely untouched.
  void stopAllOnDisconnect({
    bool Function(String nodeId)? excludeNodePredicate,
  }) {
    bool isExcluded(String sessionKey) =>
        excludeNodePredicate != null &&
        excludeNodePredicate(_nodeIdFromSessionKey(sessionKey));

    for (final entry in _pullControllersBySession.entries.toList()) {
      if (isExcluded(entry.key)) continue;
      for (final c in entry.value.values) {
        c.collapse();
      }
      _pullControllersBySession.remove(entry.key);
    }
    for (final entry in _activeCancelTokens.entries.toList()) {
      if (isExcluded(entry.key)) continue;
      for (final t in entry.value.values) {
        t.cancel();
      }
      _activeCancelTokens.remove(entry.key);
    }

    for (final entry in _expandedBySession.entries.toList()) {
      final sessionKey = entry.key;
      if (isExcluded(sessionKey)) continue;
      final expandedKeys = entry.value;
      _expandedBySession.remove(sessionKey);
      if (expandedKeys.isEmpty) continue;
      _disconnectedExpandedBySession
          .putIfAbsent(sessionKey, () => <String>{})
          .addAll(expandedKeys);

      final curEntries = getEntries(sessionKey);
      final curOverlay = getOverlay(sessionKey);
      if (curEntries == null || curOverlay == null) continue;

      final nextMeta = Map<String, PdaRemoteCatalogEntryMeta>.of(
        curOverlay.entryMetaById,
      );
      var changed = false;
      for (final eKey in expandedKeys) {
        final prev = nextMeta[eKey] ?? const PdaRemoteCatalogEntryMeta();
        if (!prev.isDetailStale || prev.isDetailLoading) {
          nextMeta[eKey] = prev.copyWith(
            isDetailLoading: false,
            isDetailStale: true,
          );
          changed = true;
        }
      }
      if (changed) {
        applyUpdate(
          sessionKey,
          curEntries,
          curOverlay.copyWith(
            entryMetaById: Map<String, PdaRemoteCatalogEntryMeta>.unmodifiable(
              nextMeta,
            ),
          ),
        );
      }
    }
  }

  /// Stops active detail pulls and marks expanded cards stale for a single
  /// remote [nodeId] (used when a direct link drops while Relay WS is offline).
  void stopNodeOnDisconnect(String nodeId) {
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty) return;
    stopAllOnDisconnect(excludeNodePredicate: (n) => n != cleanNodeId);
  }

  void clearAll() {
    stopAllOnDisconnect();
    _disconnectedExpandedBySession.clear();
    _reassemblersBySession.clear();
    _approvalReassemblersBySession.clear();
  }
}
