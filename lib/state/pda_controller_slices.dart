import 'package:flutter/foundation.dart';

import 'pda_session_mirror.dart';

final class _SliceNotifier extends ChangeNotifier {
  void notify() {
    if (hasListeners) {
      notifyListeners();
    }
  }
}

final class _ManagedSessionNotifier extends ChangeNotifier {
  _ManagedSessionNotifier(this._attach, this._detach);

  final void Function(_ManagedSessionNotifier notifier) _attach;
  final void Function(_ManagedSessionNotifier notifier) _detach;
  bool _attached = false;

  void notify() {
    if (hasListeners) {
      notifyListeners();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (!_attached) {
      _attached = true;
      _attach(this);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners && _attached) {
      _attached = false;
      _detach(this);
    }
  }
}

/// Manages granular [Listenable] slices for `PdaController` so backgrounded
/// screens (such as `NodesSessionsScreen`) never rebuild during high-frequency
/// streaming transcript deltas.
final class PdaControllerSlices {
  final _SliceNotifier _nodes = _SliceNotifier();
  final _SliceNotifier _settings = _SliceNotifier();
  final Map<String, _ManagedSessionNotifier> _sessions =
      <String, _ManagedSessionNotifier>{};
  bool _disposed = false;

  Listenable get nodesListenable => _nodes;
  Listenable get settingsListenable => _settings;

  int get activeSessionSliceCount => _sessions.length;

  /// Returns a [Listenable] scoped to `(nodeId, sessionId)`.
  ///
  /// Unused per-session notifiers are automatically detached and pruned once
  /// all listeners unsubscribe so opening many sessions never leaks memory.
  Listenable sessionListenableFor(String nodeId, String sessionId) {
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    final existing = _sessions[key];
    if (existing != null) {
      return existing;
    }
    return _ManagedSessionNotifier(
      (notifier) {
        if (_disposed) return;
        _sessions[key] = notifier;
      },
      (notifier) {
        if (identical(_sessions[key], notifier)) {
          _sessions.remove(key);
        }
      },
    );
  }

  void notifyNodes() {
    if (_disposed) return;
    _nodes.notify();
  }

  void notifySettings() {
    if (_disposed) return;
    _settings.notify();
  }

  void notifySession(String nodeId, String sessionId) {
    if (_disposed) return;
    final key = PdaSessionMirrorStore.mirrorKey(nodeId, sessionId);
    _sessions[key]?.notify();
  }

  void notifySessionsForNode(String nodeId) {
    if (_disposed) return;
    final prefix = '$nodeId::';
    final targets = _sessions.entries
        .where((e) => e.key.startsWith(prefix))
        .map((e) => e.value)
        .toList(growable: false);
    for (final notifier in targets) {
      notifier.notify();
    }
  }

  void notifyAllSessions() {
    if (_disposed) return;
    final targets = _sessions.values.toList(growable: false);
    for (final notifier in targets) {
      notifier.notify();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _nodes.dispose();
    _settings.dispose();
    final active = _sessions.values.toList(growable: false);
    _sessions.clear();
    for (final notifier in active) {
      notifier.dispose();
    }
  }
}
