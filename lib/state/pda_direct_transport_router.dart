import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_diagnostics_log.dart';

/// Maximum number of timed-out or cancelled direct page request IDs retained
/// to ignore late responses cleanly (matches `HubClientTransport`).
const int _kMaxExpiredDirectPageRequestIds = 128;

/// Default per-page deadline for direct `session.entries.page` and
/// `session.entry.detail.get` RPCs (`ADR 0007 §4.3`).
const Duration _kDefaultDirectPageDeadline = Duration(seconds: 15);

final class _ActiveDirectSubscription {
  _ActiveDirectSubscription({
    required this.nodeId,
    required this.link,
    required void Function(HubEnvelope env) onData,
    required void Function(Object err, StackTrace st) onError,
    required void Function() onDone,
    required void Function(HubLinkHealth health) onHealth,
    required void Function() onHealthDone,
  }) {
    _incomingSub = link.frameChannel.incoming.listen(
      onData,
      onError: onError,
      onDone: onDone,
    );
    _healthSub = link.frameChannel.healthStream.listen(
      onHealth,
      onDone: onHealthDone,
    );
  }

  final String nodeId;
  final HubBoundLink link;
  late final StreamSubscription<HubEnvelope> _incomingSub;
  late final StreamSubscription<HubLinkHealth> _healthSub;

  String get channelId => link.channelId;

  Future<void> cancel() async {
    await _incomingSub.cancel();
    await _healthSub.cancel();
  }
}

final class _PendingDirectWaiter<T> {
  _PendingDirectWaiter({
    required this.completer,
    required this.nodeId,
    required this.channelId,
    this.sessionId,
  });

  final Completer<T> completer;
  final String nodeId;
  final String channelId;
  final String? sessionId;
}

final class _PendingDirectSubscribe {
  const _PendingDirectSubscribe({
    required this.nodeId,
    required this.sessionId,
    required this.channelId,
  });

  final String nodeId;
  final String sessionId;
  final String channelId;
}

bool _isRetryableTransferError(Object err) {
  if (err is HubRelayCancelledException) return false;
  if (err is HubRelayException) {
    final code = err.statusCode;
    return code == HttpStatus.requestTimeout ||
        code == HttpStatus.tooManyRequests ||
        code == HttpStatus.badGateway ||
        code == HttpStatus.serviceUnavailable ||
        code == HttpStatus.gatewayTimeout;
  }
  return false;
}

/// Returns `true` when [err] represents a direct binary transport drop or
/// authentication/TLS link failure that can safely fail over to Relay HTTP
/// before `node.file.transfer.commit`.
bool _isDirectBinaryFailoverError(Object err) {
  if (err is HubRelayCancelledException) return false;
  if (err is SocketException ||
      err is HttpException ||
      err is HandshakeException ||
      err is TimeoutException ||
      err is StateError) {
    return true;
  }
  if (err is HubRelayException) {
    final code = err.code?.trim().toLowerCase();
    if (code == 'file_too_large' ||
        code == 'invalid_payload' ||
        code == 'offset_mismatch' ||
        code == 'response_too_large') {
      return false;
    }
    final status = err.statusCode;
    if (status == null) return true;
    return status == HttpStatus.unauthorized ||
        status == HttpStatus.requestTimeout ||
        status == HttpStatus.badGateway ||
        status == HttpStatus.serviceUnavailable ||
        status == HttpStatus.gatewayTimeout;
  }
  return false;
}

Future<void> _delayWithCancellation(
  Duration duration,
  HubRelayCancellationToken? cancelToken,
) {
  if (cancelToken?.isCancelled == true) {
    return Future<void>.error(const HubRelayCancelledException());
  }
  if (cancelToken == null) {
    return Future<void>.delayed(duration);
  }
  final completer = Completer<void>();
  late final Timer timer;
  void onCancel() {
    timer.cancel();
    cancelToken.removeListener(onCancel);
    if (!completer.isCompleted) {
      completer.completeError(const HubRelayCancelledException());
    }
  }

  timer = Timer(duration, () {
    cancelToken.removeListener(onCancel);
    if (!completer.isCompleted) {
      completer.complete();
    }
  });
  cancelToken.addListener(onCancel);
  return completer.future;
}

/// Unified end-to-end frame and attachment chunk router bridging
/// [PeerRouteCoordinator]'s active peer-pinned direct links (`PLG-42` LAN
/// Direct / future `PLG-43` iroh P2P) with [HubClientTransport]'s always-warm
/// Relay WebSocket + HTTP fallback.
///
/// Responsibilities:
/// - Multiplexes outbound node-bound `HubEnvelope` control/RPC/delta frames
///   onto `PeerRouteCoordinator.activeLinkFor(nodeId).frameChannel` when an
///   open direct link exists, while leaving Relay Hub control frames on
///   [HubClientTransport].
/// - Subscribes to inbound direct `frameChannel.incoming` streams with strict
///   fail-closed peer-binding validation (rejecting cross-node spoofing and
///   Relay-only `node.presence` frames).
/// - Maintains direct-link `node.inventory` state so trusted LAN peers work
///   end-to-end even while the Relay Hub WebSocket is offline.
/// - Handles zero-drop failover (Direct -> Relay WS): fails pending direct
///   RPC futures immediately without leaks, replays unacknowledged
///   `clientMessageId`-protected `prompt.send` frames, and notifies callers to
///   resubscribe active mirrors from `fromSeq`.
/// - Routes `node.file.transfer.*` chunk uploads over
///   `activeLink.binaryChannel.uploadChunk(...)` with clean pre-commit
///   fallback to Relay HTTP when Relay is online.
final class PdaDirectTransportRouter {
  PdaDirectTransportRouter({
    required this._getTransport,
    required this._getPeerRouteCoordinator,
    required this._relayClient,
    required this._getConnectionConfig,
    required this._isLocalNode,
    required this._isDisposed,
    required this._diagnosticsLog,
    required this._onInboundEnvelope,
    required this._onSubscribeUpToDate,
    required this._onAutoResubscribePaused,
    required this._onNodeInventorySessions,
    required this._onDirectNodesChanged,
    required this._onDirectFailoverToRelay,
    required this._onDirectUpgradedFromRelay,
    DateTime Function()? clock,
    this._promptRetryMaxAge = HubClientTransport.defaultPromptRetryMaxAge,
    this._maxOutboundFrameBytes =
        HubClientTransport.defaultMaxOutboundFrameBytes,
  }) : _clock = clock ?? _utcNow,
       _directPromptIdempotency = PromptIdempotencyTracker(clock: clock);

  static DateTime _utcNow() => DateTime.now().toUtc();

  final HubClientTransport Function() _getTransport;
  final PeerRouteCoordinator Function() _getPeerRouteCoordinator;
  final HubRelayClient _relayClient;
  final HubClientConnectionConfig? Function() _getConnectionConfig;
  final bool Function(String nodeId) _isLocalNode;
  final bool Function() _isDisposed;
  final PdaDiagnosticsLog _diagnosticsLog;
  final void Function(HubEnvelope env) _onInboundEnvelope;
  final void Function(String nodeId, String sessionId) _onSubscribeUpToDate;
  final void Function(String nodeId, String sessionId) _onAutoResubscribePaused;
  final void Function(String nodeId, List<HubRemoteSession> sessions)
  _onNodeInventorySessions;
  final void Function() _onDirectNodesChanged;
  final void Function(String nodeId) _onDirectFailoverToRelay;
  final void Function(String nodeId) _onDirectUpgradedFromRelay;
  final DateTime Function() _clock;
  final Duration _promptRetryMaxAge;
  final int _maxOutboundFrameBytes;

  final PromptIdempotencyTracker _directPromptIdempotency;
  final Map<String, String> _directPromptEnvelopeToCmid = <String, String>{};
  final Map<String, _ActiveDirectSubscription> _directSubs =
      <String, _ActiveDirectSubscription>{};
  final Map<String, _PendingDirectWaiter<Map<String, Object?>>>
  _directAckWaiters = <String, _PendingDirectWaiter<Map<String, Object?>>>{};
  final Map<String, _PendingDirectWaiter<Map<String, Object?>>>
  _directDispatchWaiters =
      <String, _PendingDirectWaiter<Map<String, Object?>>>{};
  final Map<String, _PendingDirectWaiter<Object?>> _directPageWaiters =
      <String, _PendingDirectWaiter<Object?>>{};
  final Map<String, _PendingDirectSubscribe> _pendingDirectSubscribes =
      <String, _PendingDirectSubscribe>{};
  final Set<String> _expiredDirectPageRequestIds = <String>{};
  final Map<String, HubNodeInfo> _directNodes = <String, HubNodeInfo>{};
  final Map<String, String> _lastFailoverChannelByNode = <String, String>{};

  /// Number of currently pending direct correlated/page/dispatch RPC waiters.
  @visibleForTesting
  int get pendingDirectWaiterCountForTesting =>
      _directAckWaiters.length +
      _directDispatchWaiters.length +
      _directPageWaiters.length;

  /// Unacknowledged direct prompts awaiting ack or failover replay.
  @visibleForTesting
  List<PendingIdempotentPrompt> get pendingDirectPromptsForTesting =>
      _directPromptIdempotency.pendingRetries;

  /// Direct-link node inventories received from live peer-pinned connections.
  Map<String, HubNodeInfo> get directNodes =>
      Map<String, HubNodeInfo>.unmodifiable(_directNodes);

  /// Returns `true` if at least one remote peer currently has an open direct
  /// link attached.
  bool get hasAnyDirectLink {
    for (final entry in _directSubs.entries) {
      if (entry.value.link.isOpen) return true;
    }
    return false;
  }

  /// Returns the open peer-pinned direct [HubBoundLink] currently serving
  /// [nodeId], lazily binding its inbound stream if a route switch committed
  /// synchronously before the broadcast stream listener ran.
  HubBoundLink? activeDirectLinkFor(String nodeId) {
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty || _isLocalNode(cleanNodeId) || _isDisposed()) {
      return null;
    }
    final link = _getPeerRouteCoordinator().activeLinkFor(cleanNodeId);
    if (link == null || !link.kind.isDirect || !link.isOpen) {
      return null;
    }
    final existing = _directSubs[cleanNodeId];
    if (existing == null || existing.channelId != link.channelId) {
      attachDirectLink(cleanNodeId, link);
    }
    return link;
  }

  /// Returns `true` when [nodeId] is reachable via either an active direct
  /// link or the Relay Hub WebSocket.
  bool isNodeReachable(String nodeId) {
    if (_isDisposed()) return false;
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty || _isLocalNode(cleanNodeId)) return false;
    if (activeDirectLinkFor(cleanNodeId) != null) return true;
    return _getTransport().isConnected;
  }

  /// Returns a cached [HubNodeInfo] received over a direct link for [nodeId].
  HubNodeInfo? directNodeById(String nodeId) => _directNodes[nodeId.trim()];

  /// Looks up a session header known via direct `node.inventory` or direct
  /// `session.create` / `session.switch_provider` for `(nodeId, sessionId)`.
  HubRemoteSession? findKnownDirectSessionHeader(
    String nodeId,
    String sessionId,
  ) {
    final node = _directNodes[nodeId.trim()];
    if (node == null) return null;
    for (final session in node.sessions) {
      if (session.id == sessionId) return session;
    }
    return null;
  }

  /// Merges [relayNodes] with live direct-link node inventories so offline LAN
  /// peers remain visible and online while Relay WS is disconnected, and live
  /// direct inventories overlay stale Relay snapshots seamlessly.
  List<HubNodeInfo> mergeRemoteNodes(List<HubNodeInfo> relayNodes) {
    if (_directNodes.isEmpty) return relayNodes;
    final byId = <String, HubNodeInfo>{
      for (final node in relayNodes) node.nodeId: node,
    };
    final orderedIds = <String>[
      for (final node in relayNodes) node.nodeId,
    ];
    for (final entry in _directNodes.entries) {
      final nodeId = entry.key;
      final directLinkOpen = activeDirectLinkFor(nodeId) != null;
      final directNode = entry.value;
      final existing = byId[nodeId];
      if (existing == null) {
        if (!directLinkOpen) continue;
        byId[nodeId] = directNode.copyWith(online: true);
        orderedIds.add(nodeId);
      } else if (directLinkOpen) {
        byId[nodeId] = existing.copyWith(
          name: directNode.name.isNotEmpty && directNode.name != nodeId
              ? directNode.name
              : existing.name,
          online: true,
          agents: directNode.agents.isNotEmpty
              ? directNode.agents
              : existing.agents,
          projects: directNode.projects.isNotEmpty
              ? directNode.projects
              : existing.projects,
          sessions: directNode.sessions.isNotEmpty
              ? directNode.sessions
              : existing.sessions,
          activeSessionCount: directNode.sessions.isNotEmpty
              ? directNode.sessions.length
              : existing.activeSessionCount,
          runningSessionCount: directNode.sessions.isNotEmpty
              ? directNode.runningSessionCount
              : existing.runningSessionCount,
          lastSeenAt: directNode.lastSeenAt ?? existing.lastSeenAt,
        );
      }
    }
    return List<HubNodeInfo>.unmodifiable(<HubNodeInfo>[
      for (final id in orderedIds)
        if (byId[id] != null) byId[id]!,
    ]);
  }

  /// Fail-closed peer-binding validator for every inbound [HubEnvelope]
  /// arriving on a direct link pinned to [boundNodeId].
  ///
  /// Rejects (returns `null`):
  /// - Multi-node Relay Hub broadcasts (`node.presence`).
  /// - Any envelope whose outer `nodeId`, `payload['nodeId']`,
  ///   `payload['sourceNodeId']`, `payload['childNodeId']`,
  ///   `payload['header']['nodeId']`, `payload['session']['nodeId']`,
  ///   `payload['sessions'][i]['nodeId']`,
  ///   `payload['pendingApproval']['nodeId']`, or
  ///   `payload['pendingApprovals'][i]['nodeId']` is non-string or claims a
  ///   different node ID than [boundNodeId].
  ///
  /// When valid and outer `env.nodeId` was omitted, stamps `nodeId: boundNodeId`
  /// so downstream mirror and inventory reducers attribute the frame strictly
  /// to this peer.
  static HubEnvelope? validateAndBindDirectEnvelope(
    HubEnvelope env, {
    required String boundNodeId,
  }) {
    final cleanBound = boundNodeId.trim();
    if (cleanBound.isEmpty) return null;

    if (env.type == HubMessageType.nodePresence) {
      return null;
    }

    bool mismatch(Object? raw) {
      if (raw == null) return false;
      if (raw is! String) return true;
      final trimmed = raw.trim();
      return trimmed.isNotEmpty && trimmed != cleanBound;
    }

    if (mismatch(env.nodeId)) return null;

    final payload = env.payload;
    if (mismatch(payload['nodeId']) ||
        mismatch(payload['sourceNodeId']) ||
        mismatch(payload['childNodeId'])) {
      return null;
    }

    final header = payload['header'];
    if (header is Map && mismatch(header['nodeId'])) {
      return null;
    }

    final session = payload['session'];
    if (session is Map && mismatch(session['nodeId'])) {
      return null;
    }

    final sessions = payload['sessions'];
    if (sessions is List) {
      for (final item in sessions) {
        if (item is Map && mismatch(item['nodeId'])) {
          return null;
        }
      }
    }

    final pendingApproval = payload['pendingApproval'];
    if (pendingApproval is Map && mismatch(pendingApproval['nodeId'])) {
      return null;
    }

    final pendingApprovals = payload['pendingApprovals'];
    if (pendingApprovals is List) {
      for (final item in pendingApprovals) {
        if (item is Map && mismatch(item['nodeId'])) {
          return null;
        }
      }
    }

    if ((env.nodeId ?? '').trim() == cleanBound) {
      return env;
    }
    return HubEnvelope(
      version: env.version,
      id: env.id,
      type: env.type,
      timestamp: env.timestamp,
      nodeId: cleanBound,
      correlationId: env.correlationId,
      payload: env.payload,
    );
  }

  /// Attaches inbound frame and health listeners to a peer-pinned direct
  /// [link] for [nodeId] (idempotent when already attached to the same
  /// `channelId`).
  void attachDirectLink(String nodeId, HubBoundLink link) {
    if (_isDisposed()) return;
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty ||
        _isLocalNode(cleanNodeId) ||
        !link.kind.isDirect ||
        !link.isOpen) {
      return;
    }
    final linkNode = link.nodeId?.trim() ?? '';
    final pinnedNode = link.frameChannel.pinnedNodeId?.trim() ?? '';
    if ((linkNode.isNotEmpty && linkNode != cleanNodeId) ||
        (pinnedNode.isNotEmpty && pinnedNode != cleanNodeId)) {
      _diagnosticsLog.warn(
        'security',
        'Refused attaching direct link ${link.channelId} with mismatched '
            'peer binding (expected=$cleanNodeId, linkNode=$linkNode, '
            'pinned=$pinnedNode)',
      );
      return;
    }

    final existing = _directSubs[cleanNodeId];
    if (existing != null && existing.channelId == link.channelId) {
      return;
    }
    if (existing != null) {
      _directSubs.remove(cleanNodeId);
      unawaited(existing.cancel());
      _failWaitersForChannel(
        existing.channelId,
        reason: 'Direct link replaced by newer channel.',
      );
    }

    _directSubs[cleanNodeId] = _ActiveDirectSubscription(
      nodeId: cleanNodeId,
      link: link,
      onData: (env) => _handleDirectIncomingFrame(cleanNodeId, link, env),
      onError: (Object err, StackTrace _) {
        _diagnosticsLog.warn(
          'route',
          'Direct frame error on $cleanNodeId (${link.channelId}): $err',
        );
      },
      onDone: () => _handleDirectChannelDropped(
        cleanNodeId,
        link,
        reason: 'Direct link closed.',
      ),
      onHealth: (health) {
        if (!health.connected) {
          _handleDirectChannelDropped(
            cleanNodeId,
            link,
            reason: health.failureReason ?? 'Direct link disconnected.',
          );
        }
      },
      onHealthDone: () => _handleDirectChannelDropped(
        cleanNodeId,
        link,
        reason: 'Direct link health stream closed.',
      ),
    );
    _lastFailoverChannelByNode.remove(cleanNodeId);
  }

  /// Processes an authoritative [PeerRouteSwitchedEvent] from
  /// [PeerRouteCoordinator], keeping inbound direct subscriptions, pending
  /// waiters, MBB Relay unsubscribe hygiene, and failover replay synchronized.
  void handleRouteSwitched(PeerRouteSwitchedEvent event) {
    if (_isDisposed()) return;
    final cleanNodeId = event.nodeId.trim();
    if (cleanNodeId.isEmpty || _isLocalNode(cleanNodeId)) return;

    if (event.activeKind.isDirect) {
      final link = _getPeerRouteCoordinator().activeLinkFor(cleanNodeId);
      if (link != null && link.kind.isDirect && link.isOpen) {
        attachDirectLink(cleanNodeId, link);
        if (event.previousKind == HubTransportKind.relayWs) {
          _onDirectUpgradedFromRelay(cleanNodeId);
        }
      }
      return;
    }

    // Switched away from direct onto Relay WS (or failover).
    final prevSub = _directSubs.remove(cleanNodeId);
    if (prevSub != null) {
      unawaited(prevSub.cancel());
      _failWaitersForChannel(
        prevSub.channelId,
        reason: 'Direct link switched to ${event.activeKind.wireValue}.',
      );
    }
    final prevChannelId = event.previousChannelId?.trim();
    if (prevChannelId != null &&
        prevChannelId.isNotEmpty &&
        prevChannelId != prevSub?.channelId) {
      _failWaitersForChannel(
        prevChannelId,
        reason: 'Direct link switched to ${event.activeKind.wireValue}.',
      );
    }
    if (event.previousKind?.isDirect == true &&
        event.activeKind == HubTransportKind.relayWs) {
      _triggerFailoverToRelayOnce(
        cleanNodeId,
        droppedChannelId: prevChannelId ?? prevSub?.channelId ?? '',
      );
    }
  }

  /// Detaches and fails pending direct operations for a single [nodeId] (used
  /// on revocation, key rotation, or explicit direct-link teardown).
  void detachDirectLinkForNode(
    String nodeId, {
    String reason = 'Direct link closed.',
    bool clearInventory = false,
  }) {
    final cleanNodeId = nodeId.trim();
    if (cleanNodeId.isEmpty) return;
    final sub = _directSubs.remove(cleanNodeId);
    if (sub != null) {
      unawaited(sub.cancel());
      _failWaitersForChannel(sub.channelId, reason: reason);
    }
    _failWaitersForNode(cleanNodeId, reason: reason);
    if (clearInventory) {
      _purgePendingPromptsForNode(cleanNodeId);
      final removed = _directNodes.remove(cleanNodeId);
      if (removed != null && !_isDisposed()) {
        _onDirectNodesChanged();
      }
    }
  }

  /// Detaches all active direct link listeners and fails all pending direct
  /// RPC waiters (used on `disconnect`, `unpair`, and `dispose`).
  void detachAllDirectLinks({
    String reason = 'Direct links detached.',
    bool clearInventories = false,
  }) {
    final subs = _directSubs.values.toList(growable: false);
    _directSubs.clear();
    for (final sub in subs) {
      unawaited(sub.cancel());
      _failWaitersForChannel(sub.channelId, reason: reason);
    }
    _failAllRemainingWaiters(reason);
    _lastFailoverChannelByNode.clear();
    if (clearInventories) {
      _directPromptEnvelopeToCmid.clear();
      _directPromptIdempotency.clear();
      _expiredDirectPageRequestIds.clear();
      if (_directNodes.isNotEmpty) {
        _directNodes.clear();
        if (!_isDisposed()) {
          _onDirectNodesChanged();
        }
      }
    }
  }

  /// Ingests a validated direct `node.inventory` envelope (also callable from
  /// handover verification so initial post-`direct.ready` inventory pushes are
  /// never dropped).
  void ingestDirectNodeInventory(String boundNodeId, HubEnvelope env) {
    final validated = validateAndBindDirectEnvelope(
      env,
      boundNodeId: boundNodeId,
    );
    if (validated == null || validated.type != HubMessageType.nodeInventory) {
      return;
    }
    _handleDirectNodeInventory(boundNodeId.trim(), validated);
  }

  // ---------------------------------------------------------------------------
  // Outbound Node-Bound Frame & RPC Multiplexing
  // ---------------------------------------------------------------------------

  /// Subscribes to `(nodeId, sessionId)` over the active direct link when
  /// available, transparently falling back to Relay WS on send failure.
  void subscribeRemoteSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
  }) {
    final cleanNodeId = nodeId.trim();
    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final env = HubEnvelope(
        type: HubMessageType.sessionSubscribe,
        nodeId: cleanNodeId,
        payload: <String, Object?>{
          'nodeId': cleanNodeId,
          'sessionId': sessionId,
          'trigger': trigger.wireValue,
          'fromSeq': ?fromSeq,
        },
      );
      _pendingDirectSubscribes[env.id] = _PendingDirectSubscribe(
        nodeId: cleanNodeId,
        sessionId: sessionId,
        channelId: directLink.channelId,
      );
      final sent = _sendEncodedOnDirectLink(
        directLink,
        cleanNodeId,
        env,
        throwOnOversize: true,
      );
      if (sent) return;
      _pendingDirectSubscribes.remove(env.id);
      if (!_getTransport().isConnected) {
        throw HubRelayException(
          'Direct link to $cleanNodeId closed while subscribing to $sessionId.',
          code: 'direct_link_closed',
        );
      }
    }
    _getTransport().subscribeRemoteSession(
      cleanNodeId,
      sessionId,
      trigger: trigger,
      fromSeq: fromSeq,
    );
  }

  /// Unsubscribes `(nodeId, sessionId)` over the active direct link (or Relay
  /// WS when not directly linked) and cancels pending direct page requests.
  void unsubscribeRemoteSession(String nodeId, String sessionId) {
    final cleanNodeId = nodeId.trim();
    _cancelDirectPageWaitersForSession(
      cleanNodeId,
      sessionId,
      reason: 'Unsubscribed from remote session.',
    );
    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final env = HubEnvelope(
        type: HubMessageType.sessionUnsubscribe,
        nodeId: cleanNodeId,
        payload: <String, Object?>{
          'nodeId': cleanNodeId,
          'sessionId': sessionId,
        },
      );
      if (_sendEncodedOnDirectLink(directLink, cleanNodeId, env)) {
        return;
      }
    }
    if (_getTransport().isConnected) {
      _getTransport().unsubscribeRemoteSession(cleanNodeId, sessionId);
    }
  }

  /// Sends a `prompt.send` frame with stable `clientMessageId` idempotency
  /// over the active direct link when available, failing over cleanly to Relay
  /// WS (preserving the exact same `clientMessageId`) if the direct link drops.
  void sendRemotePrompt({
    required String nodeId,
    required String sessionId,
    required String prompt,
    String dispatchMode = 'normal',
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String? senderDeviceName,
    String? workflowModeName,
    Map<String, String>? configOverrides,
    Map<String, String>? restoreConfigAfterTurn,
    bool forceInterrupt = false,
    String? clientMessageId,
    HostTurnMeta? turnMeta,
  }) {
    final cleanNodeId = nodeId.trim();
    final trimmed = prompt.trim();
    final trimmedWorkflow = workflowModeName?.trim();
    if (trimmed.isEmpty &&
        attachments.isEmpty &&
        (trimmedWorkflow == null || trimmedWorkflow.isEmpty) &&
        !forceInterrupt) {
      return;
    }

    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final deviceName =
          (senderDeviceName != null && senderDeviceName.isNotEmpty)
          ? senderDeviceName
          : (_getConnectionConfig()?.localDeviceName ?? '');
      final pending = _directPromptIdempotency.register(
        nodeId: cleanNodeId,
        sessionId: sessionId,
        prompt: trimmed,
        dispatchMode: dispatchMode,
        attachments: attachments,
        senderDeviceName: deviceName.isNotEmpty ? deviceName : null,
        workflowModeName: trimmedWorkflow,
        configOverrides: configOverrides,
        restoreConfigAfterTurn: restoreConfigAfterTurn,
        forceInterrupt: forceInterrupt,
        explicitClientMessageId: clientMessageId,
        turnMeta: turnMeta,
      );
      final env = _buildPromptSendEnvelope(pending);
      _directPromptEnvelopeToCmid[env.id] = pending.clientMessageId;
      try {
        final sent = _sendEncodedOnDirectLink(
          directLink,
          cleanNodeId,
          env,
          throwOnOversize: true,
        );
        if (sent) return;
      } catch (_) {
        _directPromptEnvelopeToCmid.remove(env.id);
        _directPromptIdempotency.acknowledge(pending.clientMessageId);
        rethrow;
      }
      _directPromptEnvelopeToCmid.remove(env.id);
      _directPromptIdempotency.acknowledge(pending.clientMessageId);
      if (_getTransport().isConnected) {
        _getTransport().sendRemotePrompt(
          nodeId: cleanNodeId,
          sessionId: sessionId,
          prompt: trimmed,
          dispatchMode: dispatchMode,
          attachments: attachments,
          senderDeviceName: senderDeviceName,
          workflowModeName: workflowModeName,
          configOverrides: configOverrides,
          restoreConfigAfterTurn: restoreConfigAfterTurn,
          forceInterrupt: forceInterrupt,
          clientMessageId: pending.clientMessageId,
          turnMeta: turnMeta,
        );
        return;
      }
      throw HubRelayException(
        'Direct link to $cleanNodeId closed and Relay Hub is offline.',
        code: 'direct_link_closed',
      );
    }

    _getTransport().sendRemotePrompt(
      nodeId: cleanNodeId,
      sessionId: sessionId,
      prompt: trimmed,
      dispatchMode: dispatchMode,
      attachments: attachments,
      senderDeviceName: senderDeviceName,
      workflowModeName: workflowModeName,
      configOverrides: configOverrides,
      restoreConfigAfterTurn: restoreConfigAfterTurn,
      forceInterrupt: forceInterrupt,
      clientMessageId: clientMessageId,
      turnMeta: turnMeta,
    );
  }

  /// Sends `prompt.cancel` over the active direct link when available, falling
  /// back to Relay WS if needed.
  void cancelRemoteTurn({required String nodeId, required String sessionId}) {
    final cleanNodeId = nodeId.trim();
    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final env = HubEnvelope(
        type: HubMessageType.promptCancel,
        nodeId: cleanNodeId,
        payload: <String, Object?>{
          'nodeId': cleanNodeId,
          'sessionId': sessionId,
        },
      );
      if (_sendEncodedOnDirectLink(directLink, cleanNodeId, env)) {
        return;
      }
    }
    if (_getTransport().isConnected) {
      _getTransport().cancelRemoteTurn(
        nodeId: cleanNodeId,
        sessionId: sessionId,
      );
    }
  }

  /// Sends `approval.decide` over the active direct link when available,
  /// failing over cleanly to Relay WS on direct send drop.
  void decideRemoteApproval({
    required String approvalId,
    required HubApprovalOutcome outcome,
    required String nodeId,
    String? sessionId,
  }) {
    final cleanNodeId = nodeId.trim();
    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final env = HubEnvelope(
        type: HubMessageType.approvalDecide,
        nodeId: cleanNodeId,
        payload: <String, Object?>{
          'approvalId': approvalId,
          'nodeId': cleanNodeId,
          if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
          'outcome': outcome.toJson(),
        },
      );
      final sent = _sendEncodedOnDirectLink(
        directLink,
        cleanNodeId,
        env,
        throwOnOversize: true,
      );
      if (sent) return;
      if (!_getTransport().isConnected) {
        throw HubRelayException(
          'Direct link to $cleanNodeId closed and Relay Hub is offline.',
          code: 'direct_link_closed',
        );
      }
    }
    _getTransport().decideRemoteApproval(
      approvalId: approvalId,
      nodeId: cleanNodeId,
      sessionId: sessionId,
      outcome: outcome,
    );
  }

  /// Sends a correlated request/response [HubEnvelope] to its target `nodeId`,
  /// routing over the active direct link when open and failing over cleanly to
  /// Relay WS if the direct write fails synchronously.
  Future<Map<String, Object?>> sendCorrelatedRpc(
    HubEnvelope env, {
    Duration timeout = const Duration(seconds: 15),
    required String timeoutMessage,
  }) async {
    final targetNodeId = _extractTargetNodeId(env);
    final directLink = activeDirectLinkFor(targetNodeId);
    if (directLink != null) {
      final completer = Completer<Map<String, Object?>>();
      _directAckWaiters[env.id] = _PendingDirectWaiter<Map<String, Object?>>(
        completer: completer,
        nodeId: targetNodeId,
        channelId: directLink.channelId,
      );
      bool sent;
      try {
        sent = _sendEncodedOnDirectLink(
          directLink,
          targetNodeId,
          env,
          throwOnOversize: true,
        );
      } catch (_) {
        _directAckWaiters.remove(env.id);
        rethrow;
      }
      if (sent) {
        try {
          return await completer.future.timeout(timeout);
        } on TimeoutException {
          _directAckWaiters.remove(env.id);
          throw HubRelayException(timeoutMessage);
        }
      }
      _directAckWaiters.remove(env.id);
      if (!_getTransport().isConnected) {
        throw HubRelayException(
          'Direct link to $targetNodeId closed and Relay Hub is offline.',
          code: 'direct_link_closed',
        );
      }
    }
    return _getTransport().sendCorrelatedRpc(
      env,
      timeout: timeout,
      timeoutMessage: timeoutMessage,
    );
  }

  /// Sends `prompt.queue.control` via direct link or Relay WS.
  Future<void> controlRemoteQueue({
    required String nodeId,
    required String sessionId,
    required String action,
    String? itemId,
    String? text,
    String? workflowModeName,
    String? pauseReason,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.promptQueueControl,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'action': action,
        if (itemId != null && itemId.isNotEmpty) 'itemId': itemId,
        'text': ?text,
        'workflowModeName': ?workflowModeName,
        if (pauseReason != null && pauseReason.isNotEmpty)
          'pauseReason': pauseReason,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out updating remote prompt queue.',
    );
  }

  /// Sends `session.config.set` via direct link or Relay WS.
  Future<void> setRemoteSessionConfig({
    required String nodeId,
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionConfigSet,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'configId': configId,
        'value': value,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out updating remote session config.',
    );
  }

  /// Sends `session.compact` via direct link or Relay WS.
  Future<void> compactRemoteSession({
    required String nodeId,
    required String sessionId,
    String? instructions,
    String trigger = 'manual',
  }) async {
    final trimmed = instructions?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCompact,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        if (trimmed != null && trimmed.isNotEmpty) 'instructions': trimmed,
        'trigger': trigger,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out starting remote session compaction.',
    );
  }

  /// Sends `session.shell` via direct link or Relay WS.
  Future<void> runRemoteShellCommand({
    required String nodeId,
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;
    final env = HubEnvelope(
      type: HubMessageType.sessionShell,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'command': trimmed,
        'sharedWithAgent': sharedWithAgent,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
      },
    );
    await sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 70),
      timeoutMessage: 'Timed out waiting for remote shell command.',
    );
  }

  /// Sends `session.create` via direct link or Relay WS and upserts the
  /// returned session header into direct/Relay node caches.
  Future<({HubRemoteSession session, bool dispatched})>
  createRemoteSessionWithResult({
    required String nodeId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
    bool select = false,
  }) async {
    final cleanInitialPrompt = initialPrompt?.trim();
    final cleanReasoningEffort = reasoningEffort?.trim();
    final cleanParentSessionId = parentSessionId?.trim();
    final cleanParentNodeId = parentNodeId?.trim();
    final env = HubEnvelope(
      type: HubMessageType.sessionCreate,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
        if (title != null && title.isNotEmpty) 'title': title,
        if (modelId != null && modelId.isNotEmpty) 'modelId': modelId,
        if (thoughtLevel != null && thoughtLevel.isNotEmpty)
          'thoughtLevel': thoughtLevel,
        if (modeId != null && modeId.isNotEmpty) 'modeId': modeId,
        if (cleanInitialPrompt != null && cleanInitialPrompt.isNotEmpty)
          'initialPrompt': cleanInitialPrompt,
        if (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
          'reasoningEffort': cleanReasoningEffort,
        if (cleanParentSessionId != null && cleanParentSessionId.isNotEmpty)
          'parentSessionId': cleanParentSessionId,
        if (cleanParentNodeId != null && cleanParentNodeId.isNotEmpty)
          'parentNodeId': cleanParentNodeId,
        if (notifyParentOnComplete) 'notifyParentOnComplete': true,
        'select': select,
      },
    );
    final ackPayload = await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out creating remote session.',
    );
    final rawSession = ackPayload['session'];
    if (rawSession is! Map) {
      throw const HubRelayException(
        'Remote node did not return created session metadata.',
      );
    }
    final created = HubRemoteSession.fromJson(
      rawSession.map((k, v) => MapEntry(k.toString(), v)),
      fallbackNodeId: nodeId,
    );
    _upsertKnownSession(nodeId, created);
    return (session: created, dispatched: ackPayload['dispatched'] == true);
  }

  /// Sends `session.switch_provider` via direct link or Relay WS.
  Future<HubRemoteSession?> switchRemoteSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetModelId,
    String? targetThoughtLevel,
    String? targetModeId,
    String? summaryNote,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.sessionSwitchProvider,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'targetAgentId': targetAgentId,
        if (targetModelId != null && targetModelId.trim().isNotEmpty)
          'targetModelId': targetModelId.trim(),
        if (targetThoughtLevel != null && targetThoughtLevel.trim().isNotEmpty)
          'targetThoughtLevel': targetThoughtLevel.trim(),
        if (targetModeId != null && targetModeId.trim().isNotEmpty)
          'targetModeId': targetModeId.trim(),
        if (summaryNote != null && summaryNote.trim().isNotEmpty)
          'summaryNote': summaryNote.trim(),
      },
    );
    final ackPayload = await sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out switching remote session provider.',
    );
    final rawSession = ackPayload['session'];
    if (rawSession is Map) {
      final updated = HubRemoteSession.fromJson(
        rawSession.map((k, v) => MapEntry(k.toString(), v)),
        fallbackNodeId: nodeId,
      );
      _upsertKnownSession(nodeId, updated);
      return updated;
    }
    return null;
  }

  /// Sends `node.skills.list` via direct link or Relay WS.
  Future<
    ({
      List<HubRemoteSkillSummary> skills,
      List<HubRemoteCommandSummary> commands,
    })
  >
  listRemoteSkillsRaw({
    required String nodeId,
    String? workspacePath,
    String? agentId,
  }) async {
    final env = HubEnvelope(
      type: HubMessageType.nodeSkillsList,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        if (workspacePath != null && workspacePath.isNotEmpty)
          'workspacePath': workspacePath,
        if (agentId != null && agentId.isNotEmpty) 'agentId': agentId,
      },
    );
    final ack = await sendCorrelatedRpc(
      env,
      timeout: const Duration(seconds: 10),
      timeoutMessage: 'Timed out loading remote skills.',
    );
    final skills = <HubRemoteSkillSummary>[];
    final rawSkills = ack['skills'];
    if (rawSkills is List) {
      for (final raw in rawSkills) {
        if (raw is Map) {
          final parsed = HubRemoteSkillSummary.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed.slug.isNotEmpty) skills.add(parsed);
        }
      }
    }
    final commands = <HubRemoteCommandSummary>[];
    final rawCommands = ack['commands'];
    if (rawCommands is List) {
      for (final raw in rawCommands) {
        if (raw is Map) {
          final parsed = HubRemoteCommandSummary.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed.name.isNotEmpty) commands.add(parsed);
        }
      }
    }
    return (
      skills: List<HubRemoteSkillSummary>.unmodifiable(skills),
      commands: List<HubRemoteCommandSummary>.unmodifiable(commands),
    );
  }

  /// Requests an older catalog page (`session.entries.page`) over the active
  /// direct link when available, falling back to Relay WS.
  Future<SessionEntriesPageResult> fetchRemoteSessionEntriesPage({
    required String nodeId,
    required String sessionId,
    CatalogPageCursor? beforeCursor,
    int? maxEntries,
    Duration? deadline,
  }) async {
    final cleanNodeId = nodeId.trim();
    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final request = SessionEntriesPageRequest(
        nodeId: cleanNodeId,
        sessionId: sessionId,
        beforeCursor: beforeCursor,
        maxEntries: maxEntries,
      );
      final env = HubEnvelope(
        type: HubMessageType.sessionEntriesPage,
        nodeId: cleanNodeId,
        payload: request.toJson(),
      );
      final result = await _sendDirectPageRpc(
        directLink: directLink,
        nodeId: cleanNodeId,
        sessionId: sessionId,
        env: env,
        deadline: deadline ?? _kDefaultDirectPageDeadline,
      );
      if (result != null) {
        return SessionEntriesPageResult.fromJson(result);
      }
      if (!_getTransport().isConnected) {
        throw HubRelayException(
          'Direct link to $cleanNodeId closed and Relay Hub is offline.',
          code: 'direct_link_closed',
        );
      }
    }
    return _getTransport().fetchRemoteSessionEntriesPage(
      nodeId: cleanNodeId,
      sessionId: sessionId,
      beforeCursor: beforeCursor,
      maxEntries: maxEntries,
      deadline: deadline,
    );
  }

  /// Requests a paginated entry/approval detail slice
  /// (`session.entry.detail.get`) over the active direct link when available,
  /// falling back to Relay WS.
  Future<SessionEntryDetailResult> fetchRemoteSessionEntryDetail({
    required String nodeId,
    required String sessionId,
    required DetailTarget target,
    List<DetailKind>? kinds,
    DetailPageCursor? cursor,
    String? ifNoneMatchTag,
    Duration? deadline,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw const HubPageCancelledException('detail_cancelled');
    }
    final cleanNodeId = nodeId.trim();
    final directLink = activeDirectLinkFor(cleanNodeId);
    if (directLink != null) {
      final request = SessionEntryDetailGetRequest(
        nodeId: cleanNodeId,
        sessionId: sessionId,
        target: target,
        kinds: kinds,
        cursor: cursor,
        ifNoneMatchTag: ifNoneMatchTag,
      );
      final env = HubEnvelope(
        type: HubMessageType.sessionEntryDetailGet,
        nodeId: cleanNodeId,
        payload: request.toJson(),
      );
      final result = await _sendDirectPageRpc(
        directLink: directLink,
        nodeId: cleanNodeId,
        sessionId: sessionId,
        env: env,
        deadline: deadline ?? _kDefaultDirectPageDeadline,
        cancelToken: cancelToken,
      );
      if (result != null) {
        return SessionEntryDetailResult.fromJson(result);
      }
      if (!_getTransport().isConnected) {
        throw HubRelayException(
          'Direct link to $cleanNodeId closed and Relay Hub is offline.',
          code: 'direct_link_closed',
        );
      }
    }
    return _getTransport().fetchRemoteSessionEntryDetail(
      nodeId: cleanNodeId,
      sessionId: sessionId,
      target: target,
      kinds: kinds,
      cursor: cursor,
      ifNoneMatchTag: ifNoneMatchTag,
      deadline: deadline,
      cancelToken: cancelToken,
    );
  }

  // ---------------------------------------------------------------------------
  // Attachment Chunk Upload Routing (Direct Binary Channel + Relay Fallback)
  // ---------------------------------------------------------------------------

  /// Uploads file bytes to [nodeId] via the canonical `node.file.transfer.*`
  /// protocol, routing `init` / `commit` control RPCs over the active direct
  /// `frameChannel` and raw chunks over `activeLink.binaryChannel.uploadChunk`
  /// when available, with clean pre-commit fallback to Relay HTTP when Relay
  /// WS is online.
  Future<HubFileTransferResultFile> uploadFileToRemoteNode({
    required String nodeId,
    required String filename,
    required List<int> bytes,
    String? mimeType,
    String? sessionId,
    String? workspacePath,
    String? transferId,
    void Function(int percent)? onProgress,
    HubRelayCancellationToken? cancelToken,
  }) async {
    if (bytes.length > HubClientTransport.maxUploadFileBytes) {
      final mb = (HubClientTransport.maxUploadFileBytes / (1024 * 1024))
          .toStringAsFixed(0);
      throw HubRelayException(
        'File "$filename" exceeds the $mb MB upload limit.',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }

    final cleanNodeId = nodeId.trim();
    final initialDirect = activeDirectLinkFor(cleanNodeId);
    if (initialDirect == null) {
      return _getTransport().uploadFileToRemoteNode(
        nodeId: cleanNodeId,
        filename: filename,
        bytes: bytes,
        mimeType: mimeType,
        sessionId: sessionId,
        workspacePath: workspacePath,
        transferId: transferId,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }

    final effectiveTransferId =
        (transferId != null && transferId.trim().isNotEmpty)
        ? transferId.trim()
        : generateHubTransferId();
    onProgress?.call(0);

    final initPayload = await sendCorrelatedRpc(
      HubEnvelope(
        type: HubMessageType.nodeFileTransferInit,
        nodeId: cleanNodeId,
        payload: <String, Object?>{
          'nodeId': cleanNodeId,
          'transferId': effectiveTransferId,
          'filename': filename.trim().isEmpty ? 'attachment.bin' : filename,
          'byteSize': bytes.length,
          if (mimeType != null && mimeType.trim().isNotEmpty)
            'mimeType': mimeType.trim(),
          if (sessionId != null && sessionId.trim().isNotEmpty)
            'sessionId': sessionId.trim(),
          if (workspacePath != null && workspacePath.trim().isNotEmpty)
            'workspacePath': workspacePath.trim(),
          'targetScope': 'staging',
          'preferredTransport': 'relay_chunked',
        },
      ),
      timeoutMessage: 'Timed out initializing remote file transfer.',
    );
    final init = HubFileTransferInitResult.fromJson(initPayload);
    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }
    if (init.alreadyCommitted && init.file != null) {
      onProgress?.call(100);
      return init.file!;
    }
    if (bytes.length > init.maxBytes) {
      final mb = (init.maxBytes / (1024 * 1024)).toStringAsFixed(0);
      throw HubRelayException(
        'File "$filename" exceeds remote node limit ($mb MB).',
      );
    }

    final chunkSize =
        (init.chunkSize > 0
                ? init.chunkSize
                : HubClientTransport.defaultUploadChunkBytes)
            .clamp(16 * 1024, HubClientTransport.maxUploadChunkBytes);
    var offset = init.resumeOffset.clamp(0, bytes.length);
    if (bytes.isNotEmpty && offset > 0) {
      onProgress?.call(((offset * 100) ~/ bytes.length).clamp(0, 99));
    }

    while (offset < bytes.length) {
      if (cancelToken?.isCancelled == true) {
        throw const HubRelayCancelledException();
      }
      final end = (offset + chunkSize).clamp(offset, bytes.length);
      final slice = bytes.sublist(offset, end);
      final isLast = end >= bytes.length;

      final chunkAck = await _uploadSingleChunkDirectOrFallback(
        nodeId: cleanNodeId,
        transferId: effectiveTransferId,
        offset: offset,
        slice: slice,
        isLast: isLast,
        cancelToken: cancelToken,
      );
      offset = chunkAck.receivedOffset > end ? chunkAck.receivedOffset : end;
      onProgress?.call(((offset * 100) ~/ bytes.length).clamp(0, 99));
    }

    if (cancelToken?.isCancelled == true) {
      throw const HubRelayCancelledException();
    }

    final commitPayload = await sendCorrelatedRpc(
      HubEnvelope(
        type: HubMessageType.nodeFileTransferCommit,
        nodeId: cleanNodeId,
        payload: <String, Object?>{
          'nodeId': cleanNodeId,
          'transferId': effectiveTransferId,
        },
      ),
      timeoutMessage: 'Timed out committing remote file transfer.',
    );
    final rawFile = commitPayload['file'];
    if (rawFile is! Map) {
      throw const HubRelayException(
        'Remote node did not return staged file metadata on commit.',
      );
    }
    onProgress?.call(100);
    return HubFileTransferResultFile.fromJson(
      rawFile.map((k, v) => MapEntry(k.toString(), v)),
    );
  }

  /// Best-effort cancellation notification for an aborted remote file transfer
  /// routed over direct link or Relay WS.
  Future<void> abortRemoteFileTransfer({
    required String nodeId,
    required String transferId,
    String? reason,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanTransferId = transferId.trim();
    if (cleanNodeId.isEmpty ||
        cleanTransferId.isEmpty ||
        !isNodeReachable(cleanNodeId)) {
      return;
    }
    try {
      await sendCorrelatedRpc(
        HubEnvelope(
          type: HubMessageType.nodeFileTransferAbort,
          nodeId: cleanNodeId,
          payload: <String, Object?>{
            'nodeId': cleanNodeId,
            'transferId': cleanTransferId,
            if (reason != null && reason.trim().isNotEmpty)
              'reason': reason.trim(),
          },
        ),
        timeout: const Duration(seconds: 10),
        timeoutMessage: 'Timed out aborting remote file transfer.',
      );
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  Future<HubFileTransferChunkResult> _uploadSingleChunkDirectOrFallback({
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> slice,
    required bool isLast,
    HubRelayCancellationToken? cancelToken,
  }) async {
    final activeDirect = activeDirectLinkFor(nodeId);
    final directBinary = activeDirect?.binaryChannel;
    if (directBinary != null && activeDirect != null) {
      var attempt = 0;
      while (true) {
        try {
          return await directBinary.uploadChunk(
            nodeId: nodeId,
            transferId: transferId,
            offset: offset,
            chunkBytes: slice,
            isLast: isLast,
            cancelToken: cancelToken,
          );
        } on HubRelayCancelledException {
          rethrow;
        } catch (err) {
          if (_isDirectBinaryFailoverError(err)) {
            final relayConfig = _getConnectionConfig();
            final canFallbackToRelay =
                _getTransport().isConnected &&
                relayConfig != null &&
                relayConfig.hasPairing;
            if (canFallbackToRelay) {
              _diagnosticsLog.warn(
                'route',
                'Direct binary chunk upload failed for $nodeId ($transferId@$offset); '
                    'failing over to Relay HTTP: $err',
              );
              _handleDirectChannelDropped(
                nodeId,
                activeDirect,
                reason: 'Direct binary chunk upload failed: $err',
              );
              return _uploadChunkViaRelayWithRetry(
                config: relayConfig,
                nodeId: nodeId,
                transferId: transferId,
                offset: offset,
                slice: slice,
                isLast: isLast,
                cancelToken: cancelToken,
              );
            }
          }
          if (attempt >= HubClientTransport.maxUploadChunkRetries ||
              !_isRetryableTransferError(err)) {
            rethrow;
          }
          attempt += 1;
          await _delayWithCancellation(
            Duration(milliseconds: 300 * attempt * attempt),
            cancelToken,
          );
        }
      }
    }

    final relayConfig = _getConnectionConfig();
    if (!_getTransport().isConnected ||
        relayConfig == null ||
        !relayConfig.hasPairing) {
      throw HubRelayException(
        'No binary upload channel available for $nodeId and Relay Hub is offline.',
        code: 'binary_channel_unavailable',
      );
    }
    return _uploadChunkViaRelayWithRetry(
      config: relayConfig,
      nodeId: nodeId,
      transferId: transferId,
      offset: offset,
      slice: slice,
      isLast: isLast,
      cancelToken: cancelToken,
    );
  }

  Future<HubFileTransferChunkResult> _uploadChunkViaRelayWithRetry({
    required HubClientConnectionConfig config,
    required String nodeId,
    required String transferId,
    required int offset,
    required List<int> slice,
    required bool isLast,
    HubRelayCancellationToken? cancelToken,
  }) async {
    final baseUri = parseHubBaseUri(config.serverUrl);
    var attempt = 0;
    while (true) {
      try {
        return await _relayClient.uploadFileTransferChunk(
          baseUri: baseUri,
          token: config.token,
          nodeId: nodeId,
          transferId: transferId,
          offset: offset,
          chunkBytes: slice,
          isLast: isLast,
          cancelToken: cancelToken,
        );
      } catch (err) {
        if (attempt >= HubClientTransport.maxUploadChunkRetries ||
            !_isRetryableTransferError(err)) {
          rethrow;
        }
        attempt += 1;
        await _delayWithCancellation(
          Duration(milliseconds: 300 * attempt * attempt),
          cancelToken,
        );
        if (cancelToken?.isCancelled == true) {
          throw const HubRelayCancelledException();
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Internal Direct Inbound Handling & Failover
  // ---------------------------------------------------------------------------

  void _handleDirectIncomingFrame(
    String boundNodeId,
    HubBoundLink sourceLink,
    HubEnvelope rawEnv,
  ) {
    if (_isDisposed()) return;
    // Ignore late frames from a detached/superseded direct channel.
    if (!identical(_directSubs[boundNodeId]?.link, sourceLink)) return;

    final env = validateAndBindDirectEnvelope(
      rawEnv,
      boundNodeId: boundNodeId,
    );
    if (env == null) {
      _diagnosticsLog.warn(
        'security',
        'Rejected spoofed or unauthorized direct frame on $boundNodeId '
            '(${sourceLink.channelId}): type=${rawEnv.type}, '
            'claimedNodeId=${rawEnv.nodeId ?? '-'}',
      );
      return;
    }

    switch (env.type) {
      case HubMessageType.ack:
        final detail = env.payload['detail'];
        // Host Relay registration acks belong exclusively to polyglot-server.
        if (detail == 'registered') return;
        final corr = env.correlationId;
        if (corr != null && _expiredDirectPageRequestIds.contains(corr)) {
          return;
        }
        final pendingSub = corr != null
            ? _pendingDirectSubscribes.remove(corr)
            : null;
        if (detail == 'up_to_date') {
          final ackSessionId =
              pendingSub?.sessionId ??
              (env.payload['sessionId'] as String?) ??
              '';
          _onSubscribeUpToDate(boundNodeId, ackSessionId);
        }
        final ackCmid = env.payload['clientMessageId'];
        if (ackCmid is String && ackCmid.isNotEmpty) {
          _directPromptIdempotency.acknowledge(ackCmid);
        }
        if (corr != null) {
          final trackedCmid = _directPromptEnvelopeToCmid.remove(corr);
          if (trackedCmid != null && trackedCmid.isNotEmpty) {
            _directPromptIdempotency.acknowledge(trackedCmid);
          }
          final pageWaiter = _directPageWaiters.remove(corr);
          if (pageWaiter != null) {
            if (!pageWaiter.completer.isCompleted) {
              pageWaiter.completer.complete(env);
            }
            return;
          }
          final ackWaiter = _directAckWaiters.remove(corr);
          if (ackWaiter != null && !ackWaiter.completer.isCompleted) {
            ackWaiter.completer.complete(env.payload);
          }
        }
      case HubMessageType.error:
        final msg =
            (env.payload['message'] as String?) ?? 'Direct peer protocol error';
        final code = env.payload['code'] as String?;
        final corr = env.correlationId;
        final pendingSub = corr != null
            ? _pendingDirectSubscribes.remove(corr)
            : null;
        if (code == 'auto_resubscribe_paused') {
          final pausedSessionId =
              pendingSub?.sessionId ??
              (env.payload['sessionId'] as String?) ??
              '';
          _onAutoResubscribePaused(boundNodeId, pausedSessionId);
        }
        if (corr != null) {
          if (_expiredDirectPageRequestIds.contains(corr)) return;
          final trackedCmid = _directPromptEnvelopeToCmid.remove(corr);
          if (trackedCmid != null && trackedCmid.isNotEmpty) {
            _directPromptIdempotency.acknowledge(trackedCmid);
          }
          final err = HubRelayException(msg, code: code);
          final pageWaiter = _directPageWaiters.remove(corr);
          if (pageWaiter != null) {
            if (!pageWaiter.completer.isCompleted) {
              pageWaiter.completer.completeError(err);
            }
            return;
          }
          final dispatchWaiter = _directDispatchWaiters.remove(corr);
          if (dispatchWaiter != null && !dispatchWaiter.completer.isCompleted) {
            dispatchWaiter.completer.completeError(err);
          }
          final ackWaiter = _directAckWaiters.remove(corr);
          if (ackWaiter != null && !ackWaiter.completer.isCompleted) {
            ackWaiter.completer.completeError(err);
          }
        } else {
          _onInboundEnvelope(env);
        }
      case HubMessageType.nodeInventory:
        _handleDirectNodeInventory(boundNodeId, env);
      case HubMessageType.sessionBranchDisposed:
        final corr = env.correlationId;
        if (corr != null) {
          final waiter = _directAckWaiters.remove(corr);
          if (waiter != null && !waiter.completer.isCompleted) {
            waiter.completer.complete(env.payload);
          }
        }
        _onInboundEnvelope(env);
      case HubMessageType.sendToSessionResult:
        final corr = env.correlationId;
        if (corr != null && corr.isNotEmpty) {
          final waiter = _directDispatchWaiters.remove(corr);
          if (waiter != null && !waiter.completer.isCompleted) {
            waiter.completer.complete(env.payload);
          }
        }
      case HubMessageType.sessionEntriesPageResult:
      case HubMessageType.sessionEntryDetailResult:
        final corr = env.correlationId;
        if (corr != null && corr.isNotEmpty) {
          final waiter = _directPageWaiters.remove(corr);
          if (waiter != null && !waiter.completer.isCompleted) {
            waiter.completer.complete(env.payload);
          }
        }
      case HubMessageType.sessionSnapshot:
        final corr = env.correlationId;
        if (corr != null && _expiredDirectPageRequestIds.contains(corr)) {
          return;
        }
        if (corr != null) {
          _pendingDirectSubscribes.remove(corr);
        }
        try {
          _onInboundEnvelope(env);
        } finally {
          if (corr != null) {
            final waiter = _directPageWaiters.remove(corr);
            if (waiter != null && !waiter.completer.isCompleted) {
              waiter.completer.complete(env);
            }
          }
        }
      default:
        final corr = env.correlationId;
        final isRpcReplyType =
            env.type != HubMessageType.hostHookResult &&
            (env.type.endsWith('.result') || env.type.endsWith('.res'));
        if (isRpcReplyType && corr != null && corr.isNotEmpty) {
          final ackWaiter = _directAckWaiters.remove(corr);
          if (ackWaiter != null) {
            if (!ackWaiter.completer.isCompleted) {
              ackWaiter.completer.complete(env.payload);
            }
            return;
          }
        }
        _onInboundEnvelope(env);
    }
  }

  void _handleDirectNodeInventory(String boundNodeId, HubEnvelope env) {
    final rawProjects = env.payload['projects'];
    final projects = rawProjects is List
        ? rawProjects
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteProject.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .toList(growable: false)
        : null;

    final rawSessions = env.payload['sessions'];
    final sessions = rawSessions is List
        ? rawSessions
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteSession.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                  fallbackNodeId: boundNodeId,
                ),
              )
              .toList(growable: false)
        : null;

    final rawAgents = env.payload['agents'];
    final agents = rawAgents is List
        ? rawAgents
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => HubRemoteAgent.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v)),
                ),
              )
              .where((a) => a.id.isNotEmpty)
              .toList(growable: false)
        : null;

    final existing =
        _directNodes[boundNodeId] ?? _getTransport().nodeById(boundNodeId);
    final payloadName = (env.payload['name'] as String?)?.trim();
    final payloadDeviceId = (env.payload['deviceId'] as String?)?.trim();
    final payloadKind = (env.payload['kind'] as String?)?.trim();
    final nextSessions =
        sessions ?? existing?.sessions ?? const <HubRemoteSession>[];
    final runningCount = nextSessions
        .where(
          (s) =>
              s.status == 'running' ||
              s.status == 'connecting' ||
              s.status == 'needsPermission' ||
              s.status == 'needs_permission',
        )
        .length;

    final updated = existing != null
        ? existing.copyWith(
            name: (payloadName != null && payloadName.isNotEmpty)
                ? payloadName
                : existing.name,
            online: true,
            agents: agents ?? existing.agents,
            projects: projects ?? existing.projects,
            sessions: nextSessions,
            activeSessionCount: nextSessions.length,
            runningSessionCount: runningCount,
            lastSeenAt: _clock(),
          )
        : HubNodeInfo(
            nodeId: boundNodeId,
            deviceId: (payloadDeviceId != null && payloadDeviceId.isNotEmpty)
                ? payloadDeviceId
                : '',
            name: (payloadName != null && payloadName.isNotEmpty)
                ? payloadName
                : boundNodeId,
            kind: (payloadKind != null && payloadKind.isNotEmpty)
                ? payloadKind
                : 'desktop',
            online: true,
            agents: agents ?? const <HubRemoteAgent>[],
            projects: projects ?? const <HubRemoteProject>[],
            sessions: nextSessions,
            activeSessionCount: nextSessions.length,
            runningSessionCount: runningCount,
            lastSeenAt: _clock(),
          );
    _directNodes[boundNodeId] = updated;
    if (sessions != null) {
      _onNodeInventorySessions(boundNodeId, sessions);
    }
    _onDirectNodesChanged();
  }

  void _upsertKnownSession(String nodeId, HubRemoteSession session) {
    final cleanNodeId = nodeId.trim();
    final transport = _getTransport();
    if (transport.nodeById(cleanNodeId) != null) {
      transport.upsertKnownRemoteSession(cleanNodeId, session);
    }
    final existingDirect = _directNodes[cleanNodeId];
    if (existingDirect != null) {
      final filtered = existingDirect.sessions
          .where((s) => s.id != session.id)
          .toList();
      filtered.insert(0, session);
      _directNodes[cleanNodeId] = existingDirect.copyWith(
        sessions: List<HubRemoteSession>.unmodifiable(filtered),
        activeSessionCount: filtered.length,
      );
      _onDirectNodesChanged();
    }
  }

  void _handleDirectChannelDropped(
    String nodeId,
    HubBoundLink droppedLink, {
    required String reason,
  }) {
    final current = _directSubs[nodeId];
    if (current == null || !identical(current.link, droppedLink)) return;

    _directSubs.remove(nodeId);
    unawaited(current.cancel());
    _failWaitersForChannel(droppedLink.channelId, reason: reason);

    final coordinator = _getPeerRouteCoordinator();
    if (identical(coordinator.activeLinkFor(nodeId), droppedLink)) {
      unawaited(
        coordinator.clearDirectLink(
          nodeId,
          trigger: ProbeTrigger.failover,
          closeLink: true,
        ),
      );
    }

    if (!_isDisposed()) {
      if (_getTransport().isConnected) {
        _triggerFailoverToRelayOnce(
          nodeId,
          droppedChannelId: droppedLink.channelId,
        );
      }
      _onDirectNodesChanged();
    }
  }

  void _triggerFailoverToRelayOnce(
    String nodeId, {
    required String droppedChannelId,
  }) {
    if (_isDisposed() || !_getTransport().isConnected) return;
    if (droppedChannelId.isNotEmpty &&
        _lastFailoverChannelByNode[nodeId] == droppedChannelId) {
      return;
    }
    if (droppedChannelId.isNotEmpty) {
      _lastFailoverChannelByNode[nodeId] = droppedChannelId;
    }
    _replayPendingDirectPromptsOverRelay(nodeId);
    _onDirectFailoverToRelay(nodeId);
  }

  void _replayPendingDirectPromptsOverRelay(String nodeId) {
    final transport = _getTransport();
    if (!transport.isConnected) return;
    _directPromptIdempotency.pruneExpired(_promptRetryMaxAge);
    final retries = _directPromptIdempotency.pendingRetries
        .where((p) => p.nodeId == nodeId)
        .toList(growable: false);
    if (retries.isEmpty) return;
    _diagnosticsLog.info(
      'route',
      'Replaying ${retries.length} unacknowledged direct prompt(s) for $nodeId over Relay WS',
    );
    for (final pending in retries) {
      _directPromptIdempotency.acknowledge(pending.clientMessageId);
      _directPromptEnvelopeToCmid.removeWhere(
        (_, cmid) => cmid == pending.clientMessageId,
      );
      if (!transport.isConnected) break;
      try {
        transport.sendRemotePrompt(
          nodeId: pending.nodeId,
          sessionId: pending.sessionId,
          prompt: pending.prompt,
          dispatchMode: pending.dispatchMode,
          attachments: pending.attachments,
          senderDeviceName: pending.senderDeviceName,
          workflowModeName: pending.workflowModeName,
          configOverrides: pending.configOverrides,
          restoreConfigAfterTurn: pending.restoreConfigAfterTurn,
          forceInterrupt: pending.forceInterrupt,
          clientMessageId: pending.clientMessageId,
          turnMeta: pending.turnMeta,
        );
      } catch (err) {
        _diagnosticsLog.warn(
          'route',
          'Failed replaying prompt ${pending.clientMessageId} over Relay WS: $err',
        );
      }
    }
  }

  void _purgePendingPromptsForNode(String nodeId) {
    final matching = _directPromptIdempotency.pendingRetries
        .where((p) => p.nodeId == nodeId)
        .toList(growable: false);
    for (final pending in matching) {
      _directPromptIdempotency.acknowledge(pending.clientMessageId);
      _directPromptEnvelopeToCmid.removeWhere(
        (_, cmid) => cmid == pending.clientMessageId,
      );
    }
  }

  Future<Map<String, Object?>?> _sendDirectPageRpc({
    required HubBoundLink directLink,
    required String nodeId,
    required String sessionId,
    required HubEnvelope env,
    required Duration deadline,
    HubRelayCancellationToken? cancelToken,
  }) async {
    final completer = Completer<Object?>();
    _directPageWaiters[env.id] = _PendingDirectWaiter<Object?>(
      completer: completer,
      nodeId: nodeId,
      channelId: directLink.channelId,
      sessionId: sessionId,
    );
    void onCancel() {
      final waiter = _directPageWaiters.remove(env.id);
      _recordExpiredPageRequestId(env.id);
      if (waiter != null && !waiter.completer.isCompleted) {
        waiter.completer.completeError(
          const HubPageCancelledException('detail_cancelled'),
        );
      }
    }

    cancelToken?.addListener(onCancel);
    bool sent;
    try {
      sent = _sendEncodedOnDirectLink(
        directLink,
        nodeId,
        env,
        throwOnOversize: true,
      );
    } catch (_) {
      cancelToken?.removeListener(onCancel);
      _directPageWaiters.remove(env.id);
      rethrow;
    }
    if (!sent) {
      cancelToken?.removeListener(onCancel);
      _directPageWaiters.remove(env.id);
      return null;
    }

    try {
      final raw = await completer.future.timeout(deadline);
      if (raw is Map<String, Object?>) return raw;
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      throw const HubRelayException(
        'Direct peer returned invalid page payload.',
        code: 'invalid_response',
      );
    } on TimeoutException {
      _directPageWaiters.remove(env.id);
      _recordExpiredPageRequestId(env.id);
      throw HubPageTimeoutException(
        message:
            'Direct page request timed out after ${deadline.inMilliseconds}ms.',
        requestId: env.id,
        sessionId: sessionId,
        deadline: deadline,
      );
    } finally {
      cancelToken?.removeListener(onCancel);
    }
  }

  bool _sendEncodedOnDirectLink(
    HubBoundLink link,
    String nodeId,
    HubEnvelope env, {
    bool throwOnOversize = false,
  }) {
    final encoded = jsonEncode(env.toJson());
    final byteLength = utf8.encode(encoded).length;
    if (_maxOutboundFrameBytes > 0 && byteLength > _maxOutboundFrameBytes) {
      final err = HubRelayException(
        'Outbound ${env.type} frame ($byteLength bytes) exceeds maximum '
        'limit ($_maxOutboundFrameBytes bytes).',
        code: 'payload_too_large',
      );
      if (throwOnOversize) throw err;
      _diagnosticsLog.warn('route', err.message);
      return false;
    }
    try {
      link.frameChannel.sendEncoded(
        encoded,
        maxFrameBytes: _maxOutboundFrameBytes,
      );
      return true;
    } on HubRelayException catch (err) {
      if (err.code == 'payload_too_large' || err.code == 'message_too_big') {
        if (throwOnOversize) rethrow;
        return false;
      }
      // Detach this request's own waiter before failing unrelated in-flight
      // waiters on the dead channel so synchronous Relay fallback never leaves
      // an unhandled error on an unawaited completer.
      _directAckWaiters.remove(env.id);
      _directDispatchWaiters.remove(env.id);
      _directPageWaiters.remove(env.id);
      _pendingDirectSubscribes.remove(env.id);
      _handleDirectChannelDropped(
        nodeId,
        link,
        reason: 'Direct send failed: ${err.message}',
      );
      return false;
    } catch (err) {
      _directAckWaiters.remove(env.id);
      _directDispatchWaiters.remove(env.id);
      _directPageWaiters.remove(env.id);
      _pendingDirectSubscribes.remove(env.id);
      _handleDirectChannelDropped(
        nodeId,
        link,
        reason: 'Direct send failed: $err',
      );
      return false;
    }
  }

  void _failWaitersForChannel(String channelId, {required String reason}) {
    final err = HubRelayException(reason, code: 'direct_link_closed');
    _failMatchingWaiters(
      _directAckWaiters,
      (w) => w.channelId == channelId,
      err,
    );
    _failMatchingWaiters(
      _directDispatchWaiters,
      (w) => w.channelId == channelId,
      err,
    );
    _failMatchingWaiters(
      _directPageWaiters,
      (w) => w.channelId == channelId,
      err,
    );
    _pendingDirectSubscribes.removeWhere((_, s) => s.channelId == channelId);
  }

  void _failWaitersForNode(String nodeId, {required String reason}) {
    final err = HubRelayException(reason, code: 'direct_link_closed');
    _failMatchingWaiters(_directAckWaiters, (w) => w.nodeId == nodeId, err);
    _failMatchingWaiters(
      _directDispatchWaiters,
      (w) => w.nodeId == nodeId,
      err,
    );
    _failMatchingWaiters(_directPageWaiters, (w) => w.nodeId == nodeId, err);
    _pendingDirectSubscribes.removeWhere((_, s) => s.nodeId == nodeId);
  }

  void _failAllRemainingWaiters(String reason) {
    final err = HubRelayException(reason, code: 'direct_link_closed');
    _failMatchingWaiters(_directAckWaiters, (_) => true, err);
    _failMatchingWaiters(_directDispatchWaiters, (_) => true, err);
    _failMatchingWaiters(_directPageWaiters, (_) => true, err);
    _pendingDirectSubscribes.clear();
  }

  void _cancelDirectPageWaitersForSession(
    String nodeId,
    String sessionId, {
    required String reason,
  }) {
    final err = HubPageCancelledException(reason);
    final toCancel = <String>[
      for (final entry in _directPageWaiters.entries)
        if (entry.value.nodeId == nodeId && entry.value.sessionId == sessionId)
          entry.key,
    ];
    for (final key in toCancel) {
      final waiter = _directPageWaiters.remove(key);
      _recordExpiredPageRequestId(key);
      if (waiter != null && !waiter.completer.isCompleted) {
        waiter.completer.completeError(err);
      }
    }
  }

  static void _failMatchingWaiters<T>(
    Map<String, _PendingDirectWaiter<T>> map,
    bool Function(_PendingDirectWaiter<T> waiter) predicate,
    Object error,
  ) {
    final keys = <String>[
      for (final entry in map.entries)
        if (predicate(entry.value)) entry.key,
    ];
    for (final key in keys) {
      final waiter = map.remove(key);
      if (waiter != null && !waiter.completer.isCompleted) {
        waiter.completer.completeError(error);
      }
    }
  }

  void _recordExpiredPageRequestId(String requestId) {
    if (requestId.isEmpty) return;
    _expiredDirectPageRequestIds.remove(requestId);
    _expiredDirectPageRequestIds.add(requestId);
    while (_expiredDirectPageRequestIds.length >
        _kMaxExpiredDirectPageRequestIds) {
      _expiredDirectPageRequestIds.remove(_expiredDirectPageRequestIds.first);
    }
  }

  static String _extractTargetNodeId(HubEnvelope env) {
    final outer = env.nodeId?.trim();
    if (outer != null && outer.isNotEmpty) return outer;
    final payloadNode = env.payload['nodeId'];
    if (payloadNode is String && payloadNode.trim().isNotEmpty) {
      return payloadNode.trim();
    }
    final targetNode = env.payload['targetNodeId'];
    if (targetNode is String && targetNode.trim().isNotEmpty) {
      return targetNode.trim();
    }
    return '';
  }

  static HubEnvelope _buildPromptSendEnvelope(PendingIdempotentPrompt pending) =>
      HubEnvelope(
        type: HubMessageType.promptSend,
        nodeId: pending.nodeId,
        payload: <String, Object?>{
          'nodeId': pending.nodeId,
          'sessionId': pending.sessionId,
          'prompt': pending.prompt,
          if (pending.attachments.isNotEmpty)
            'attachments': pending.attachments,
          'dispatchMode': pending.dispatchMode,
          'clientMessageId': pending.clientMessageId,
          if (pending.senderDeviceName != null &&
              pending.senderDeviceName!.isNotEmpty)
            'senderDeviceName': pending.senderDeviceName,
          if (pending.workflowModeName != null &&
              pending.workflowModeName!.isNotEmpty)
            'workflowModeName': pending.workflowModeName,
          if (pending.configOverrides != null &&
              pending.configOverrides!.isNotEmpty)
            'configOverrides': pending.configOverrides,
          if (pending.restoreConfigAfterTurn != null &&
              pending.restoreConfigAfterTurn!.isNotEmpty)
            'restoreConfigAfterTurn': pending.restoreConfigAfterTurn,
          if (pending.forceInterrupt) 'forceInterrupt': true,
          if (pending.turnMeta != null) 'turnMeta': pending.turnMeta!.toJson(),
        },
      );

  /// Releases all direct subscriptions, waiters, and cached direct state.
  void dispose() {
    detachAllDirectLinks(
      reason: 'Direct transport router disposed.',
      clearInventories: true,
    );
  }
}
