import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'auto_resubscribe_budget.dart';
import 'local_acpd_service.dart';
import 'pda_controller_slices.dart';
import 'pda_diagnostics_log.dart';
import 'pda_session_mirror.dart';

/// Routes inbound local-engine and Relay Hub envelopes into
/// [PdaSessionMirrorStore], enforces per-session auto-resubscribe budgets, and
/// fans out mirror mutations with exact slice-isolation granularity.
final class PdaEnvelopeRouter {
  PdaEnvelopeRouter({
    required this._mirrors,
    required this._diagnosticsLog,
    required this._slices,
    required this._isDisposed,
    required this._notifyRootIfAlive,
    required this._getLocalNodeIdentity,
    required this._isLocalNode,
    required this._hasLocalAcpd,
    required this._getLocalSessions,
    required this._isNodeReachable,
    required this._subscribeRemoteTransport,
    required this._forwardLocalEnvelopeToRelayHost,
    required this._handleKnowledgeEnvelope,
    required this._handleRelayHostEnvelope,
    required this._refreshRoomPack,
    required this._cancelSettledWatchdogs,
    required this._syncKeepAliveWorkload,
  });

  final PdaSessionMirrorStore _mirrors;
  final PdaDiagnosticsLog _diagnosticsLog;
  final PdaControllerSlices _slices;
  final bool Function() _isDisposed;
  final VoidCallback _notifyRootIfAlive;
  final LocalNodeIdentity Function() _getLocalNodeIdentity;
  final bool Function(String nodeId) _isLocalNode;
  final bool Function() _hasLocalAcpd;
  final List<HubRemoteSession> Function() _getLocalSessions;
  final bool Function(String nodeId) _isNodeReachable;
  final void Function(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
  })
  _subscribeRemoteTransport;
  final void Function(HubEnvelope env) _forwardLocalEnvelopeToRelayHost;
  final bool Function(HubEnvelope env) _handleKnowledgeEnvelope;
  final bool Function(HubEnvelope env) _handleRelayHostEnvelope;
  final Future<bool> Function() _refreshRoomPack;
  final void Function(PdaMirrorChangeEvent event) _cancelSettledWatchdogs;
  final VoidCallback _syncKeepAliveWorkload;

  late final AutoResubscribeBudget _autoResubscribe = AutoResubscribeBudget(
    onPauseChanged: _handleSyncPauseChanged,
  );

  void _handleSyncPauseChanged({
    List<RemoteSessionRef> sessions = const <RemoteSessionRef>[],
    String? nodeId,
  }) {
    if (nodeId != null) _slices.notifySessionsForNode(nodeId);
    for (final ref in sessions) {
      _slices.notifySession(ref.nodeId, ref.sessionId);
    }
    _notifyRootIfAlive();
  }

  /// Returns a normalized reference, or `null` for local or incomplete IDs.
  RemoteSessionRef? _remoteSessionRef(String nodeId, String sessionId) {
    final ref = (nodeId: nodeId.trim(), sessionId: sessionId.trim());
    if (ref.nodeId.isEmpty || ref.sessionId.isEmpty) return null;
    return _isLocalNode(ref.nodeId) ? null : ref;
  }

  /// Returns `true` when automatic resubscribe for `(nodeId, sessionId)` is
  /// paused due to budget exhaustion or a Hub `auto_resubscribe_paused` error.
  bool isSyncPaused(String nodeId, String sessionId) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    return ref != null && _autoResubscribe.isPaused(ref);
  }

  void refillAutoResubscribeBudget(
    String nodeId,
    String sessionId, {
    bool clearNodePause = false,
  }) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref == null) return;
    _autoResubscribe.refill(ref, clearNodePause: clearNodePause);
  }

  void handleAutoResubscribePaused(String nodeId, String sessionId) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref != null) {
      _autoResubscribe.pauseSession(ref);
      return;
    }
    final cleanNode = nodeId.trim();
    if (cleanNode.isEmpty || _isLocalNode(cleanNode)) return;
    _autoResubscribe.pauseNode(cleanNode);
  }

  void handleSubscribeUpToDate(String nodeId, String sessionId) {
    refillAutoResubscribeBudget(nodeId, sessionId);
    _mirrors.handleSubscribeUpToDate(nodeId, sessionId);
    _diagnosticsLog.info('sync', 'Session up to date ($nodeId/$sessionId)');
  }

  void refundUnansweredResubscribes() => _autoResubscribe.refundUnanswered();

  void clearResubscribeBudget() => _autoResubscribe.clear();

  /// Single remote `session.subscribe` exit shared by manual and automatic paths.
  bool sendRemoteSubscribe(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    String? autoReason,
  }) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref == null || !_isNodeReachable(ref.nodeId)) return false;
    if (trigger == HubSubscribeTrigger.manual) {
      _autoResubscribe.refill(ref, clearNodePause: true);
    } else if (!_autoResubscribe.trySpend(ref)) {
      _diagnosticsLog.warn(
        'sync',
        'Auto-resubscribe budget exhausted for ${ref.nodeId}/${ref.sessionId}'
            '${autoReason != null ? ' ($autoReason)' : ''}; '
            'waiting for manual resync or live session progress',
      );
      return false;
    }
    _subscribeRemoteTransport(
      ref.nodeId,
      ref.sessionId,
      trigger: trigger,
      fromSeq: fromSeq,
    );
    return true;
  }

  void handleLocalEngineEnvelope(HubEnvelope env) {
    _handleEnvelope(env);
    _forwardLocalEnvelopeToRelayHost(env);
  }

  void handleRemoteHubEnvelope(HubEnvelope env) {
    if (_handleKnowledgeEnvelope(env)) {
      return;
    }
    final isChildCompleted =
        env.type == HubMessageType.orchestrationChildCompleted;
    if (_handleRelayHostEnvelope(env)) {
      if (isChildCompleted) {
        _handleEnvelope(env);
      }
      return;
    }
    if (!isChildCompleted &&
        _hasLocalAcpd() &&
        _getLocalNodeIdentity().matchesExplicit(env.nodeId)) {
      return;
    }
    _handleEnvelope(env);
  }

  /// Client-only inbound envelope handler for peer-pinned direct links
  /// (`PLG-42` LAN Direct / future `PLG-43` iroh P2P).
  ///
  /// Security invariant: NEVER routes through [PdaRelayHostBridge] or
  /// [HubKnowledgeSyncPort], so a compromised remote peer on a client-dialed
  /// direct link cannot invoke host RPCs (`node.mcp.call`,
  /// `node.file.stream.pull`, `node.skills.list`, etc.) on the phone.
  void handleDirectPeerEnvelope(
    HubEnvelope env, {
    required String boundNodeId,
  }) {
    if (_isDisposed()) return;
    final cleanBound = boundNodeId.trim();
    if (cleanBound.isEmpty || _isLocalNode(cleanBound)) return;
    _handleEnvelope(env);
  }

  String? _resolveSessionTitleForNotice(String nodeId, String sessionId) {
    final cleanNode = nodeId.trim();
    final cleanSession = sessionId.trim();
    if (cleanSession.isEmpty) return null;
    final fromMirror = _mirrors.mirrorFor(cleanNode, cleanSession)?.header?.title;
    if (fromMirror != null && fromMirror.trim().isNotEmpty) {
      return fromMirror.trim();
    }
    final fromInventory = _mirrors.findKnownSessionHeader
        ?.call(cleanNode, cleanSession)
        ?.title;
    if (fromInventory != null && fromInventory.trim().isNotEmpty) {
      return fromInventory.trim();
    }
    return null;
  }

  void _handleEnvelope(HubEnvelope env) {
    switch (env.type) {
      case HubMessageType.ack:
        if (env.payload['detail'] == 'up_to_date') {
          final nodeId = env.nodeId ?? '';
          final sessionId = (env.payload['sessionId'] as String?) ?? '';
          if (nodeId.isNotEmpty) {
            refillAutoResubscribeBudget(nodeId, sessionId);
            _mirrors.handleSubscribeUpToDate(nodeId, sessionId);
          }
        }
      case HubMessageType.nodeInventory:
        if (_getLocalNodeIdentity().matchesExplicit(env.nodeId)) {
          _mirrors.syncHeadersFromInventory(
            kLocalPhoneNodeId,
            _getLocalSessions(),
          );
        }
      case HubMessageType.sessionSnapshot:
        final snapHeader = env.payload['header'];
        final snapNodeId =
            (env.nodeId ??
                    (snapHeader is Map
                        ? snapHeader['nodeId'] as String?
                        : null) ??
                    '')
                .trim();
        final snapSessionId =
            ((snapHeader is Map ? snapHeader['id'] as String? : null) ??
                    (env.payload['sessionId'] as String?) ??
                    '')
                .trim();
        if (_mirrors.handleSessionSnapshot(env)) {
          refillAutoResubscribeBudget(
            snapNodeId,
            snapSessionId,
            clearNodePause: true,
          );
          unawaited(_refreshRoomPack());
        }
      case HubMessageType.sessionDelta:
        final deltaNodeId = (env.nodeId ?? '').trim();
        final deltaSessionId =
            (env.payload['sessionId'] as String?)?.trim() ?? '';
        _logSessionDeltaErrors(env);
        if (_mirrors.handleSessionDelta(env)) {
          refillAutoResubscribeBudget(deltaNodeId, deltaSessionId);
          if (_shouldRefreshRoomPackForDelta(env)) {
            unawaited(_refreshRoomPack());
          }
        }
      case HubMessageType.error:
        final code = (env.payload['code'] as String?)?.trim() ?? '';
        final message = (env.payload['message'] as String?)?.trim() ?? '';
        if (message.isNotEmpty || code.isNotEmpty) {
          final scope = _isLocalNode(env.nodeId ?? '') ? 'local' : 'sync';
          final prefix = code.isNotEmpty ? '[$code] ' : '';
          _diagnosticsLog.error(scope, 'Hub error: $prefix$message');
        }
      case HubMessageType.approvalRequested:
      case HubMessageType.approvalRequestAlias:
        _mirrors.handleApprovalRequested(env);
      case HubMessageType.approvalResolved:
        _mirrors.handleApprovalResolved(env);
      case HubMessageType.sessionBranchDisposed:
        _mirrors.handleBranchDisposed(env);
      case HubMessageType.orchestrationChildCompleted:
        _mirrors.handleChildCompleted(
          env,
          localIdentity: _getLocalNodeIdentity(),
          resolveChildTitle: _resolveSessionTitleForNotice,
        );
      default:
        break;
    }
  }

  void _logSessionDeltaErrors(HubEnvelope env) {
    final ops = env.payload['ops'];
    if (ops is! List || ops.isEmpty) return;
    final nodeId = (env.nodeId ?? '').trim();
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final scope = _isLocalNode(nodeId) ? 'local' : 'sync';
    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      if (HubDeltaOpKind.tryParse(rawOp['op'] as String?) !=
          HubDeltaOpKind.statusUpdate) {
        continue;
      }
      final status = (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status != 'error') continue;
      final detail = (rawOp['detail'] as String?)?.trim() ?? '';
      final sidLabel = sessionId.isNotEmpty ? ' ($sessionId)' : '';
      _diagnosticsLog.error(
        scope,
        'Session error$sidLabel: ${detail.isNotEmpty ? detail : 'unknown error'}',
      );
    }
  }

  /// Returns `true` when [env] represents a turn/tool completion or session
  /// return to `idle`, triggering a zero-polling event-driven `room_pack.json`
  /// mtime check without touching hot streaming text deltas.
  static bool _shouldRefreshRoomPackForDelta(HubEnvelope env) {
    final ops = env.payload['ops'];
    if (ops is! List || ops.isEmpty) return false;
    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      final kind = HubDeltaOpKind.tryParse(rawOp['op'] as String?);
      if (kind == null) continue;
      switch (kind) {
        case HubDeltaOpKind.entryFinalize:
          return true;
        case HubDeltaOpKind.statusUpdate:
          final status =
              (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
          final activity =
              (rawOp['activityState'] as String?)?.trim().toLowerCase() ?? '';
          if (status == 'idle' ||
              status == 'done' ||
              status == 'completed' ||
              activity == 'idle' ||
              activity == 'done') {
            return true;
          }
        case HubDeltaOpKind.toolCallPatch:
          final status =
              (rawOp['status'] as String?)?.trim().toLowerCase() ?? '';
          if (status == 'completed' ||
              status == 'failed' ||
              status == 'done' ||
              status == 'succeeded') {
            return true;
          }
        case HubDeltaOpKind.entryUpdate:
        case HubDeltaOpKind.entryAppend:
          final entry = rawOp['entry'];
          if (entry is Map) {
            final type = (entry['type'] as String?)?.trim();
            if ((type == 'local_shell' || type == 'shell_command') &&
                entry['isRunning'] == false) {
              return true;
            }
            if (type == 'tool_call') {
              final status =
                  (entry['status'] as String?)?.trim().toLowerCase() ?? '';
              if (status == 'completed' ||
                  status == 'failed' ||
                  status == 'done' ||
                  status == 'succeeded') {
                return true;
              }
            }
          }
        default:
          break;
      }
    }
    return false;
  }

  /// Dispatches mirror change notifications preserving exact slice isolation:
  /// non-structural streaming deltas notify only the active session slice and
  /// never trigger keep-alive workload scans or `nodesListenable`.
  void handleMirrorChanged(PdaMirrorChangeEvent event) {
    if (_isDisposed()) return;
    _cancelSettledWatchdogs(event);
    if (!event.isStructural &&
        event.nodeId != null &&
        event.sessionId != null) {
      _slices.notifySession(event.nodeId!, event.sessionId!);
      _notifyRootIfAlive();
      return;
    }
    _syncKeepAliveWorkload();
    _slices.notifyNodes();
    if (event.nodeId != null && event.sessionId != null) {
      _slices.notifySession(event.nodeId!, event.sessionId!);
    } else if (event.nodeId != null) {
      _slices.notifySessionsForNode(event.nodeId!);
    } else {
      _slices.notifyAllSessions();
    }
    _notifyRootIfAlive();
  }
}
