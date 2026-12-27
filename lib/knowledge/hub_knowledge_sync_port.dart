import 'dart:async';

import 'package:polyglot_core/polyglot_core.dart';

/// Stateless Hub C2C WebSocket implementation of [KnowledgeSyncPort]
/// (`ADR 0016 §4.2`, Node N4).
///
/// Correlates outbound `knowledge.snapshot.req`, `knowledge.patches.req`, and
/// `knowledge.patch.commit.req` envelopes with inbound `knowledge.*.res`
/// responses relayed through `polyglot-server`, and dispatches inbound
/// `knowledge.changed { authorityNodeId, rev }` push notifications without
/// introducing any background polling timers.
final class HubKnowledgeSyncPort implements KnowledgeSyncPort {
  HubKnowledgeSyncPort({
    required this.isConnected,
    required this.sendEnvelope,
    this.onKnowledgeChanged,
    this.requestTimeout = const Duration(seconds: 15),
  });

  final bool Function() isConnected;
  final void Function(HubEnvelope envelope) sendEnvelope;

  /// Callback invoked on inbound `knowledge.changed` push notifications.
  void Function(String authorityNodeId, int rev)? onKnowledgeChanged;

  final Duration requestTimeout;

  final Map<String, Completer<HubEnvelope>> _pendingRequests =
      <String, Completer<HubEnvelope>>{};
  bool _disposed = false;

  /// Number of currently in-flight correlated knowledge RPCs.
  int get pendingRequestCount => _pendingRequests.length;

  /// Handles an inbound Relay Hub envelope.
  ///
  /// Returns `true` when the envelope is a `knowledge.*` frame or an `error`
  /// frame correlated to an active knowledge request.
  bool handleIncomingEnvelope(HubEnvelope env) {
    if (_disposed) return false;
    switch (env.type) {
      case KnowledgeMessageType.snapshotRes:
      case KnowledgeMessageType.patchesRes:
      case KnowledgeMessageType.patchCommitRes:
        final corr = env.correlationId?.trim() ?? '';
        if (corr.isEmpty) return true;
        final waiter = _pendingRequests.remove(corr);
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(env);
        }
        return true;

      case KnowledgeMessageType.changed:
        final authorityNodeId =
            ((env.payload['authorityNodeId'] as String?) ?? env.nodeId ?? '')
                .trim();
        final rawRev = env.payload['rev'];
        final rev = rawRev is num ? rawRev.toInt() : -1;
        if (authorityNodeId.isNotEmpty && rev >= 0) {
          onKnowledgeChanged?.call(authorityNodeId, rev);
        }
        return true;

      case HubMessageType.error:
        final corr = env.correlationId?.trim() ?? '';
        if (corr.isEmpty || !_pendingRequests.containsKey(corr)) {
          return false;
        }
        final waiter = _pendingRequests.remove(corr)!;
        if (!waiter.isCompleted) {
          final message =
              (env.payload['message'] as String?) ?? 'Knowledge relay error';
          final code = env.payload['code'] as String?;
          waiter.completeError(HubRelayException(message, code: code));
        }
        return true;

      default:
        return false;
    }
  }

  /// Fails all in-flight knowledge RPCs immediately (e.g. on WS disconnect or
  /// transport teardown) so callers do not stall waiting for timeouts.
  void failPendingRequests(String reason) {
    if (_pendingRequests.isEmpty) return;
    final pending = Map<String, Completer<HubEnvelope>>.of(_pendingRequests);
    _pendingRequests.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          HubRelayException(reason, code: 'disconnected'),
        );
      }
    }
  }

  void dispose() {
    _disposed = true;
    failPendingRequests('HubKnowledgeSyncPort disposed.');
  }

  @override
  Future<KnowledgeSnapshot> fetchSnapshot({
    required String authorityNodeId,
    bool includePruned = false,
    bool includeArchived = false,
  }) async {
    final target = authorityNodeId.trim();
    if (target.isEmpty) {
      throw const HubRelayException(
        'authorityNodeId must be non-empty.',
        code: 'invalid_argument',
      );
    }
    final res = await _sendCorrelated(
      HubEnvelope(
        type: KnowledgeMessageType.snapshotReq,
        nodeId: target,
        payload: <String, Object?>{
          'nodeId': target,
          'includePruned': includePruned,
          'includeArchived': includeArchived,
        },
      ),
      expectedType: KnowledgeMessageType.snapshotRes,
      timeoutMessage: 'Timed out fetching knowledge snapshot from $target.',
    );

    if (res.payload['ok'] == false) {
      final err =
          (res.payload['error'] as String?) ??
          'Primary knowledge authority rejected snapshot request.';
      throw HubRelayException(err, code: 'snapshot_failed');
    }
    final rawSnapshot = res.payload['snapshot'];
    if (rawSnapshot is! Map<Object?, Object?>) {
      throw const HubRelayException(
        'Malformed knowledge.snapshot.res payload: missing snapshot object.',
        code: 'invalid_response',
      );
    }
    return KnowledgeSnapshot.fromJson(rawSnapshot.cast<String, Object?>());
  }

  @override
  Future<({int currentRev, List<CurationPatch> patches, bool requiresSnapshot})>
  fetchPatches({
    required String authorityNodeId,
    required int afterRev,
    int limit = 200,
  }) async {
    final target = authorityNodeId.trim();
    if (target.isEmpty) {
      throw const HubRelayException(
        'authorityNodeId must be non-empty.',
        code: 'invalid_argument',
      );
    }
    final safeAfterRev = afterRev < 0 ? 0 : afterRev;
    final safeLimit = limit.clamp(1, 500);

    final res = await _sendCorrelated(
      HubEnvelope(
        type: KnowledgeMessageType.patchesReq,
        nodeId: target,
        payload: <String, Object?>{
          'nodeId': target,
          'afterRev': safeAfterRev,
          'limit': safeLimit,
        },
      ),
      expectedType: KnowledgeMessageType.patchesRes,
      timeoutMessage:
          'Timed out fetching knowledge patches after rev $safeAfterRev from $target.',
    );

    if (res.payload['ok'] == false) {
      final err =
          (res.payload['error'] as String?) ??
          'Primary knowledge authority rejected patches request.';
      throw HubRelayException(err, code: 'patches_failed');
    }
    final currentRev = (res.payload['currentRev'] as num?)?.toInt() ?? 0;
    final requiresSnapshot = res.payload['requiresSnapshot'] == true;
    final rawPatches = res.payload['patches'];
    final patches = rawPatches is List<Object?>
        ? rawPatches
              .whereType<Map<Object?, Object?>>()
              .map((m) => CurationPatch.fromJson(m.cast<String, Object?>()))
              .toList(growable: false)
        : const <CurationPatch>[];

    return (
      currentRev: currentRev,
      patches: List<CurationPatch>.unmodifiable(patches),
      requiresSnapshot: requiresSnapshot,
    );
  }

  @override
  Future<KnowledgeCommitResult> commitPatch({
    required String authorityNodeId,
    required CurationPatch patch,
  }) async {
    final target = authorityNodeId.trim();
    if (target.isEmpty) {
      throw const HubRelayException(
        'authorityNodeId must be non-empty.',
        code: 'invalid_argument',
      );
    }
    final res = await _sendCorrelated(
      HubEnvelope(
        type: KnowledgeMessageType.patchCommitReq,
        nodeId: target,
        payload: <String, Object?>{
          'nodeId': target,
          'patch': patch.toJson(),
        },
      ),
      expectedType: KnowledgeMessageType.patchCommitRes,
      timeoutMessage:
          'Timed out committing knowledge patch ${patch.patchId} to $target.',
    );

    return KnowledgeCommitResult.fromJson(res.payload);
  }

  Future<HubEnvelope> _sendCorrelated(
    HubEnvelope env, {
    required String expectedType,
    required String timeoutMessage,
  }) async {
    if (_disposed) {
      throw const HubRelayException(
        'HubKnowledgeSyncPort is disposed.',
        code: 'disposed',
      );
    }
    if (!isConnected()) {
      throw const HubRelayException(
        'Not connected to Relay Hub.',
        code: 'not_connected',
      );
    }
    final completer = Completer<HubEnvelope>();
    _pendingRequests[env.id] = completer;
    try {
      sendEnvelope(env);
    } catch (err) {
      _pendingRequests.remove(env.id);
      rethrow;
    }

    final HubEnvelope reply;
    try {
      reply = await completer.future.timeout(requestTimeout);
    } on TimeoutException {
      _pendingRequests.remove(env.id);
      throw HubRelayException(timeoutMessage, code: 'timeout');
    }
    if (reply.type != expectedType) {
      throw HubRelayException(
        'Unexpected knowledge response type "${reply.type}" '
        '(expected "$expectedType").',
        code: 'unexpected_response',
      );
    }
    return reply;
  }
}
