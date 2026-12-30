/// Identifies a session owned by a remote node.
typedef RemoteSessionRef = ({String nodeId, String sessionId});

/// Reports sessions, or a whole node, whose sync-paused state changed.
typedef SyncPauseChanged = void Function({
  List<RemoteSessionRef> sessions,
  String? nodeId,
});

/// Bounds automatic `session.subscribe` requests per remote session.
///
/// All automatic triggers (node-online, WS reconnect, app resume, delta seq-gap
/// resync, cancel recovery watchdog) share one budget. It refills only on an
/// explicit manual subscribe or when the session receives `session.snapshot`,
/// `session.delta`, or `ack up_to_date`. Callers pass trimmed, non-local IDs.
final class AutoResubscribeBudget {
  AutoResubscribeBudget({required this.onPauseChanged});

  /// Automatic subscribes allowed without confirmed session progress.
  static const int limit = 1;

  final SyncPauseChanged onPauseChanged;

  final Map<RemoteSessionRef, int> _remaining = <RemoteSessionRef, int>{};
  final Set<RemoteSessionRef> _unanswered = <RemoteSessionRef>{};
  final Set<RemoteSessionRef> _pausedSessions = <RemoteSessionRef>{};
  final Set<String> _pausedNodes = <String>{};

  /// Whether automatic resubscribe is paused by budget exhaustion or a Hub
  /// `auto_resubscribe_paused` error.
  bool isPaused(RemoteSessionRef ref) =>
      _pausedSessions.contains(ref) || _pausedNodes.contains(ref.nodeId);

  /// Restores the full budget after a manual subscribe or session progress.
  void refill(RemoteSessionRef ref, {bool clearNodePause = false}) {
    _remaining[ref] = limit;
    _unanswered.remove(ref);
    final clearedSession = _pausedSessions.remove(ref);
    final clearedNode = clearNodePause && _pausedNodes.remove(ref.nodeId);
    if (clearedNode) {
      onPauseChanged(nodeId: ref.nodeId);
    } else if (clearedSession) {
      onPauseChanged(sessions: [ref]);
    }
  }

  /// Spends one automatic subscribe, or pauses the session and returns `false`.
  bool trySpend(RemoteSessionRef ref) {
    final remaining = _remaining[ref] ?? limit;
    if (_pausedNodes.contains(ref.nodeId) || remaining <= 0) {
      if (_pausedSessions.add(ref)) onPauseChanged(sessions: [ref]);
      return false;
    }
    _remaining[ref] = remaining - 1;
    _unanswered.add(ref);
    return true;
  }

  /// Returns spent budget for automatic subscribes that got no reply before the
  /// phone's own connection dropped. Node offline presence must not call this.
  void refundUnanswered() {
    final refunded = _unanswered.toList(growable: false);
    _unanswered.clear();
    final resumed = <RemoteSessionRef>[];
    for (final ref in refunded) {
      _remaining[ref] = ((_remaining[ref] ?? 0) + 1).clamp(0, limit);
      if (_pausedSessions.remove(ref)) resumed.add(ref);
    }
    if (resumed.isNotEmpty) onPauseChanged(sessions: resumed);
  }

  /// Records a Hub `auto_resubscribe_paused` error for one session.
  void pauseSession(RemoteSessionRef ref) {
    _unanswered.remove(ref);
    _remaining[ref] = 0;
    if (_pausedSessions.add(ref)) onPauseChanged(sessions: [ref]);
  }

  /// Records an unsolicited Hub `auto_resubscribe_paused` error for a node.
  void pauseNode(String nodeId) {
    _unanswered.removeWhere((ref) => ref.nodeId == nodeId);
    if (_pausedNodes.add(nodeId)) onPauseChanged(nodeId: nodeId);
  }

  void clear() {
    _remaining.clear();
    _unanswered.clear();
    _pausedSessions.clear();
    _pausedNodes.clear();
  }
}
