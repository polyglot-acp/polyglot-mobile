import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_keep_alive_coordinator.dart';
import 'pda_session_mirror.dart';

/// Aggregates active on-device workloads (local turns, background tasks, queued
/// prompts, container installs, provider auth, and Linux terminal commands) and
/// pushes summaries to [PdaKeepAliveCoordinator].
final class PdaKeepAliveWorkloadTracker {
  PdaKeepAliveWorkloadTracker({
    required this._keepAlive,
    required this._mirrors,
    required this._isDisposed,
    required this._isLocalNode,
    required this._getLocalSessions,
    required this._resolveRunStatus,
  });

  final PdaKeepAliveCoordinator _keepAlive;
  final PdaSessionMirrorStore _mirrors;
  final bool Function() _isDisposed;
  final bool Function(String nodeId) _isLocalNode;
  final List<HubRemoteSession> Function() _getLocalSessions;
  final PdaResolvedRunStatus Function(String nodeId, String sessionId)
  _resolveRunStatus;

  bool _terminalBusy = false;
  String _terminalBusyLabel = '';
  int _containerInstallCount = 0;
  int _providerAuthCount = 0;
  String _providerAuthLabel = '';
  int _syncCount = 0;

  int get syncCount => _syncCount;

  /// Reports active Linux Terminal command execution to the keep-alive
  /// coordinator so long-running container commands stay guarded under L1/L2.
  void setTerminalBusy(bool busy, {String label = 'Linux Terminal running'}) {
    _terminalBusy = busy;
    _terminalBusyLabel = busy ? label : '';
    sync();
  }

  /// Tracks an active embedded Ubuntu container install around [run].
  Future<T> trackContainerInstall<T>(Future<T> Function() run) async {
    _containerInstallCount++;
    sync();
    try {
      return await run();
    } finally {
      _containerInstallCount = _containerInstallCount > 0
          ? _containerInstallCount - 1
          : 0;
      sync();
    }
  }

  /// Tracks an active local provider browser OAuth flow around [run].
  Future<T> trackProviderAuth<T>(
    String providerId,
    Future<T> Function() run,
  ) async {
    _providerAuthCount++;
    _providerAuthLabel = 'Signing in to $providerId in browser';
    sync();
    try {
      return await run();
    } finally {
      _providerAuthCount = _providerAuthCount > 0 ? _providerAuthCount - 1 : 0;
      if (_providerAuthCount == 0) {
        _providerAuthLabel = '';
      }
      sync();
    }
  }

  static String _backgroundTaskLabel(PdaBackgroundTask task) {
    final title = task.title.trim();
    final prefix = switch (task.kind) {
      'timer' || 'cron' => 'Scheduled timer',
      'subagent' => 'Subagent running',
      'monitor' => 'Monitor active',
      'daemon' => 'Background daemon',
      'terminal' => 'Background command',
      _ => 'Background task',
    };
    if (title.isEmpty || title.toLowerCase() == prefix.toLowerCase()) {
      return prefix;
    }
    return '$prefix · $title';
  }

  void sync() {
    if (_isDisposed()) return;
    _syncCount++;
    var activeLocalTurns = 0;
    var activeBackgroundTasks = 0;
    var queuedLocalCount = 0;
    var activeLabel = '';
    var backgroundLabel = '';

    void inspectLocalSession(
      String nodeId,
      String sessionId, {
      String? headerStatus,
    }) {
      final resolved = _resolveRunStatus(nodeId, sessionId);
      final rt = _mirrors.runtimeStateFor(nodeId, sessionId);
      if (!rt.isQueuePaused) {
        queuedLocalCount += rt.queuedPrompts.length;
      }
      queuedLocalCount += rt.steerBufferedPrompts.length;

      final branchRunning = rt.sideBranches.any((b) => b.isRunning);
      final runningTasks = rt.backgroundTasks
          .where((task) => task.isRunning)
          .toList(growable: false);
      if (runningTasks.isNotEmpty) {
        activeBackgroundTasks += runningTasks.length;
        if (backgroundLabel.isEmpty) {
          backgroundLabel = _backgroundTaskLabel(runningTasks.first);
        }
      }

      final mirror = _mirrors.mirrorFor(nodeId, sessionId);
      final detachedBgIds = rt.runningBackgroundToolCallIds;
      var runningEntryLabel = '';
      if (mirror != null) {
        for (var i = mirror.entries.length - 1; i >= 0; i--) {
          final entry = mirror.entries[i];
          if (!isActiveMainlineTranscriptEntry(entry)) continue;
          if (isToolCallMatchingIds(entry, detachedBgIds)) {
            continue;
          }
          if (isMainlineCompactionEntryActive(entry)) {
            runningEntryLabel = 'Compacting context…';
            break;
          }
          if (isShellTranscriptEntryType(entry.type)) {
            runningEntryLabel = 'Running shell command';
            break;
          }
          if (entry.type == 'tool_call') {
            final toolTitle = entry.title?.trim() ?? '';
            runningEntryLabel = toolTitle.isNotEmpty
                ? 'Running · $toolTitle'
                : 'Running tool';
            break;
          }
          runningEntryLabel = 'Working…';
          break;
        }
      }

      final status = headerStatus ?? mirror?.header?.status ?? '';
      if (resolved.isActive ||
          branchRunning ||
          runningEntryLabel.isNotEmpty ||
          resolved.phase == PdaRunPhase.needsApproval ||
          status == 'running' ||
          status == 'connecting' ||
          status == 'needs_permission') {
        activeLocalTurns++;
        if (activeLabel.isEmpty) {
          if (resolved.isActive) {
            activeLabel = resolved.label;
          } else if (runningEntryLabel.isNotEmpty) {
            activeLabel = runningEntryLabel;
          } else if (branchRunning) {
            activeLabel = 'Running side branch';
          } else if (resolved.phase == PdaRunPhase.needsApproval ||
              status == 'needs_permission') {
            activeLabel = 'Waiting for approval';
          }
        }
      }
    }

    final localSessions = _getLocalSessions();
    final seenLocalIds = <String>{};
    for (final s in localSessions) {
      seenLocalIds.add(s.id);
      inspectLocalSession(kLocalPhoneNodeId, s.id, headerStatus: s.status);
    }
    for (final mirror in _mirrors.mirrors.values) {
      if (!_isLocalNode(mirror.nodeId) ||
          seenLocalIds.contains(mirror.sessionId)) {
        continue;
      }
      seenLocalIds.add(mirror.sessionId);
      inspectLocalSession(mirror.nodeId, mirror.sessionId);
    }

    final containerInstalling = _containerInstallCount > 0;
    final providerAuthing = _providerAuthCount > 0;
    final busy =
        activeLocalTurns > 0 ||
        activeBackgroundTasks > 0 ||
        queuedLocalCount > 0 ||
        _terminalBusy ||
        containerInstalling ||
        providerAuthing;
    String summary = '';
    if (activeLocalTurns > 0) {
      summary = activeLabel.isNotEmpty
          ? activeLabel
          : '$activeLocalTurns local turn(s) active';
      if (activeBackgroundTasks > 0) {
        summary = '$summary · $activeBackgroundTasks bg task(s)';
      }
      if (queuedLocalCount > 0) {
        summary = '$summary · $queuedLocalCount queued';
      }
    } else if (activeBackgroundTasks > 0) {
      summary = backgroundLabel.isNotEmpty
          ? backgroundLabel
          : '$activeBackgroundTasks background task(s) active';
      if (queuedLocalCount > 0) {
        summary = '$summary · $queuedLocalCount queued';
      }
    } else if (queuedLocalCount > 0) {
      summary = '$queuedLocalCount queued prompt(s)';
    } else if (containerInstalling) {
      summary = 'Installing embedded Ubuntu 24.04 Linux container';
    } else if (providerAuthing) {
      summary = _providerAuthLabel.isNotEmpty
          ? _providerAuthLabel
          : 'Signing in to local provider';
    } else if (_terminalBusy) {
      summary = _terminalBusyLabel.isNotEmpty
          ? _terminalBusyLabel
          : 'Linux Terminal running';
    }
    _keepAlive.updateWorkload(hasActiveWork: busy, activeWorkLabel: summary);
  }
}
