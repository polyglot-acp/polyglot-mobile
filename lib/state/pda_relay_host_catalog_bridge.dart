import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_remote_media_cache.dart';

/// Mobile-as-host adapter around `polyglot_core`'s [HubWireSessionBridge] and
/// [HubOutboundFrameScheduler] enforcing all `ADR 0007` wire invariants:
///
/// - Strict `<= 256 KiB` outer-envelope catalog snapshots, deltas, pages,
///   details, diffs, and paginated approvals.
/// - Strictly contiguous per-session `wireSeq` across snapshots, `250 ms`
///   throttled running-entry flushes, and multi-frame delta splits.
/// - `session.subscribe(fromSeq)` replay, `session.entries.page`,
///   `session.entry.detail.get`, `session.diffs.read`, and `64 MiB` streaming
///   `node.file.stream.pull` (`path` + chunked `entry_asset`).
final class PdaRelayHostCatalogBridge {
  PdaRelayHostCatalogBridge({
    required this.getLocalAcpd,
    required this.getLocalIdentity,
    required this.isConnected,
    required this.sendEnvelope,
    HubWireSessionBridge? bridge,
    HubOutboundFrameScheduler? scheduler,
    DateTime Function()? clock,
  }) : _bridge = bridge ?? HubWireSessionBridge(clock: clock),
       _scheduler = scheduler ?? HubOutboundFrameScheduler(),
       _clock = clock ?? _utcNow;

  static DateTime _utcNow() => DateTime.now().toUtc();

  static const int defaultMaxCharsPerDiff = 16000;
  static const int hardMaxCharsPerDiff = 64000;

  final LocalAcpdService? Function() getLocalAcpd;
  final LocalNodeIdentity Function() getLocalIdentity;
  final bool Function() isConnected;
  final void Function(HubEnvelope envelope) sendEnvelope;

  final HubWireSessionBridge _bridge;
  final HubOutboundFrameScheduler _scheduler;
  final DateTime Function() _clock;

  final Map<String, Map<String, Object?>> _activeApprovalPayloads =
      <String, Map<String, Object?>>{};
  Timer? _throttleTimer;
  bool _disposed = false;

  HubWireSessionBridge get wireBridge => _bridge;

  String get _effectiveNodeId => getLocalIdentity().pairedDeviceId.trim();

  bool get _canSend => !_disposed && isConnected();

  /// Tracks an active local approval payload so `session.entry.detail.get`
  /// (`ApprovalDetailTarget`) can paginate oversized permission details.
  void trackActiveApproval(String approvalId, Map<String, Object?> payload) {
    if (approvalId.isEmpty) return;
    _activeApprovalPayloads[approvalId] = Map<String, Object?>.of(payload);
  }

  void untrackApproval(String approvalId) {
    _activeApprovalPayloads.remove(approvalId);
  }

  /// Handles `session.subscribe(fromSeq)` wire delta replay when possible.
  ///
  /// Returns `true` if satisfied (`up_to_date` or replayed deltas), or `false`
  /// if the caller must emit a fresh catalog snapshot from `acpd-ffi`.
  bool tryHandleSubscribeReplay(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final rawFromSeq = env.payload['fromSeq'];
    if (sessionId.isEmpty || rawFromSeq is! num) return false;
    final fromSeq = rawFromSeq.toInt();
    final corr = _requestCorrelationId(env);
    final nodeId = _effectiveNodeId;

    switch (_bridge.checkSubscribeReplay(sessionId, fromSeq)) {
      case HubWireReplayUpToDate(:final seq):
        _enqueueAndFlush(
          HubRoutedFrames(
            controlFrames: <HubEnvelope>[
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: nodeId.isNotEmpty ? nodeId : null,
                correlationId: corr,
                payload: <String, Object?>{
                  'ok': true,
                  'detail': 'up_to_date',
                  'upToDate': true,
                  'sessionId': sessionId,
                  'seq': seq,
                },
              ),
            ],
          ),
        );
        return true;

      case HubWireReplayDeltas(:final deltas):
        final frames = <HubEnvelope>[
          for (final d in deltas)
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId.isNotEmpty ? nodeId : null,
              payload: d.toJson(),
            ),
        ];
        final latestSeq = deltas.isNotEmpty ? deltas.last.seq : fromSeq;
        _enqueueAndFlush(
          HubRoutedFrames(
            deltaFrames: frames,
            controlFrames: <HubEnvelope>[
              HubEnvelope(
                type: HubMessageType.ack,
                nodeId: nodeId.isNotEmpty ? nodeId : null,
                correlationId: corr,
                payload: <String, Object?>{
                  'ok': true,
                  'detail': 'replayed',
                  'replayed': deltas.length,
                  'sessionId': sessionId,
                  'seq': latestSeq,
                },
              ),
            ],
          ),
        );
        return true;

      case HubWireReplayNeedSnapshot():
        return false;
    }
  }

  /// Translates and transmits a local `session.snapshot` into strict `<= 256 KiB`
  /// ADR 0007 catalog format.
  void emitSnapshot(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    if (nodeId.isEmpty || !_canSend) return;

    final rawSnapshot = _prepareOutboundSnapshotRaw(
      env.payload,
      getLocalIdentity(),
    );
    final rawApprovals = rawSnapshot['pendingApprovals'];
    if (rawApprovals is List) {
      for (final item in rawApprovals) {
        if (item is! Map) continue;
        final approvalMap = item.map((k, v) => MapEntry(k.toString(), v));
        final approvalId = (approvalMap['approvalId'] as String?)?.trim() ?? '';
        if (approvalId.isNotEmpty) {
          trackActiveApproval(approvalId, approvalMap);
        }
      }
    }
    final rawEntries = rawSnapshot['entries'];
    final entryCount = rawEntries is List ? rawEntries.length : 0;
    final routed = _bridge.translateSnapshot(
      rawSnapshot: rawSnapshot,
      effectiveNodeId: nodeId,
      envelopeId: env.id,
      timestamp: env.timestamp.toUtc().toIso8601String(),
      correlationId: env.correlationId,
      windowBaseSeq: 0,
      totalEntryCountOverride: entryCount,
    );
    _enqueueAndFlush(routed);
    _armThrottleTimerIfNeeded();
  }

  /// Translates and transmits a local `session.delta` into strict `<= 256 KiB`
  /// catalog delta frames with `250 ms` running-entry throttling.
  void emitDelta(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    if (nodeId.isEmpty || !_canSend) return;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final rawOps = env.payload['ops'];
    if (rawOps is! List) return;
    final engineSeq = env.payload['seq'] is num
        ? (env.payload['seq']! as num).toInt()
        : 0;
    final identity = getLocalIdentity();
    final ops = <Map<String, Object?>>[
      for (final raw in rawOps)
        if (raw is Map)
          _rewriteChildCompletionOp(
            raw.map((k, v) => MapEntry(k.toString(), v)),
            identity,
          ),
    ];

    final routed = _bridge.translateDelta(
      sessionId: sessionId,
      engineSeq: engineSeq,
      rawOps: ops,
      effectiveNodeId: nodeId,
      lookupEntry: (entryId) => _lookupLocalEntry(sessionId, entryId),
      envelopeId: env.id,
      timestamp: env.timestamp.toUtc().toIso8601String(),
    );
    _enqueueAndFlush(routed);
    _armThrottleTimerIfNeeded();
  }

  /// Translates and transmits a local `approval.requested` into strict
  /// paginated `<= 256 KiB` catalog format.
  void emitApprovalRequested(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    if (nodeId.isEmpty || !_canSend) return;
    final approvalId = (env.payload['approvalId'] as String?)?.trim() ?? '';
    if (approvalId.isNotEmpty) {
      trackActiveApproval(approvalId, env.payload);
    }
    final routed = _bridge.translateApprovalRequested(
      rawApproval: env.payload,
      effectiveNodeId: nodeId,
      envelopeId: env.id,
      timestamp: env.timestamp.toUtc().toIso8601String(),
      correlationId: env.correlationId,
    );
    _enqueueAndFlush(routed);
  }

  /// Translates and transmits a `session.branch.peek.result` within `256 KiB`.
  void emitBranchPeekResult(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    if (nodeId.isEmpty || !_canSend) return;
    final routed = _bridge.translateBranchPeekResult(
      rawPayload: env.payload,
      effectiveNodeId: nodeId,
      envelopeId: env.id,
      timestamp: env.timestamp.toUtc().toIso8601String(),
      correlationId: env.correlationId,
    );
    _enqueueAndFlush(routed);
  }

  /// Handles inbound `session.entries.page` using `CatalogPageCursor` and
  /// `<= 256 KiB` outer-envelope byte budgeting.
  void handleEntriesPage(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    final corr = _requestCorrelationId(env);
    final localAcpd = getLocalAcpd();
    if (localAcpd == null || !localAcpd.isAvailable) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.invalidPayload,
        message: 'On-device engine is not ready.',
      );
      return;
    }

    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final rec = localAcpd.sessionStore.loadRecord(sessionId);
    if (sessionId.isEmpty || rec == null) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.sessionNotFound,
        message: 'Session "$sessionId" not found.',
      );
      return;
    }

    final identity = getLocalIdentity();
    final windowEntries = <Map<String, Object?>>[
      for (final item in rec.entries)
        _rewriteChildCompletionEntry(item, identity),
    ];

    final routed = _bridge.handleEntriesPageFromWindow(
      requestEnvelope: env,
      effectiveNodeId: nodeId,
      totalEntryCount: windowEntries.length,
      windowBaseSeq: 0,
      windowEntries: windowEntries,
    );
    _enqueueAndFlush(routed);
  }

  /// Handles inbound `session.entry.detail.get` for both `EntryDetailTarget`
  /// and `ApprovalDetailTarget`.
  void handleEntryDetailGet(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    final localAcpd = getLocalAcpd();
    if (localAcpd == null || !localAcpd.isAvailable) {
      _emitError(
        correlationId: _requestCorrelationId(env),
        code: CatalogErrorCode.invalidPayload,
        message: 'On-device engine is not ready.',
      );
      return;
    }

    final routed = _bridge.handleEntryDetailGet(
      requestEnvelope: env,
      effectiveNodeId: nodeId,
      sessionExists: (sid) => localAcpd.sessionStore.hasSession(sid),
      resolveSource: (req) => _resolveDetailSource(localAcpd, req),
    );
    _enqueueAndFlush(routed);
  }

  /// Handles inbound `session.diffs.read` (`ADR 0007 §3.2`).
  void handleSessionDiffsRead(HubEnvelope env) {
    final nodeId = _effectiveNodeId;
    final corr = _requestCorrelationId(env);
    final localAcpd = getLocalAcpd();
    if (localAcpd == null || !localAcpd.isAvailable) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.invalidPayload,
        message: 'On-device engine is not ready.',
      );
      return;
    }

    late final SessionDiffsReadRequest req;
    try {
      req = SessionDiffsReadRequest.fromJson(env.payload);
    } on FormatException catch (err) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.invalidPayload,
        message: 'Invalid session.diffs.read payload: ${err.message}',
      );
      return;
    }

    final rec = localAcpd.sessionStore.loadRecord(req.sessionId);
    if (rec == null) {
      _emitError(
        correlationId: corr,
        code: CatalogErrorCode.sessionNotFound,
        message: 'Session "${req.sessionId}" not found.',
      );
      return;
    }

    final maxChars = (req.maxCharsPerDiff ?? defaultMaxCharsPerDiff).clamp(
      256,
      hardMaxCharsPerDiff,
    );
    final rawRecordsByPath =
        <
          String,
          ({
            String id,
            String toolCallId,
            String path,
            String? oldText,
            String newText,
            int addedLines,
            int removedLines,
            String? timestamp,
          })
        >{};
    for (final entry in rec.entries) {
      final rawDiffs = entry['diffs'];
      if (rawDiffs is! List) continue;
      final entryId = (entry['id'] as String?)?.trim() ?? 'entry';
      final toolCallId =
          (entry['toolCallId'] as String?)?.trim() ?? entryId;
      final entryTs = entry['timestamp'] as String?;
      for (final d in rawDiffs) {
        if (d is! Map) continue;
        final path = (d['path'] as String?)?.trim() ?? '';
        if (path.isEmpty) continue;
        final oldText = d['oldText'] as String?;
        final newText = (d['newText'] as String?) ?? '';
        final addedLines = d['addedLines'] is num
            ? (d['addedLines']! as num).toInt()
            : (newText.isEmpty ? 0 : newText.split('\n').length);
        final removedLines = d['removedLines'] is num
            ? (d['removedLines']! as num).toInt()
            : (oldText == null || oldText.isEmpty
                  ? 0
                  : oldText.split('\n').length);
        rawRecordsByPath[path] = (
          id: '$entryId::$path',
          toolCallId: toolCallId,
          path: path,
          oldText: oldText,
          newText: newText,
          addedLines: addedLines,
          removedLines: removedLines,
          timestamp: entryTs,
        );
      }
    }

    final records = rawRecordsByPath.values.toList(growable: false);
    HubEnvelope buildDiffsEnvelope(int charLimit, int entryLimit) {
      final diffsList = List<SessionDiffEntry>.unmodifiable(<SessionDiffEntry>[
        for (var i = 0; i < entryLimit; i++)
          () {
            final r = records[i];
            final includeBody = req.includeContent && charLimit > 0;
            final truncated =
                req.includeContent &&
                (!includeBody ||
                    (r.oldText != null && r.oldText!.length > charLimit) ||
                    r.newText.length > charLimit);
            final clippedOld = !includeBody
                ? null
                : (r.oldText != null && r.oldText!.length > charLimit
                      ? r.oldText!.substring(0, charLimit)
                      : r.oldText);
            final clippedNew = !includeBody
                ? ''
                : (r.newText.length > charLimit
                      ? r.newText.substring(0, charLimit)
                      : r.newText);
            return SessionDiffEntry(
              id: r.id,
              toolCallId: r.toolCallId,
              path: r.path,
              displayPath: r.path,
              oldText: clippedOld,
              newText: clippedNew,
              status: r.oldText == null ? 'created' : 'modified',
              addedLines: r.addedLines,
              removedLines: r.removedLines,
              timestamp: r.timestamp,
              truncated: truncated,
              totalChars: truncated
                  ? (r.oldText?.length ?? 0) + r.newText.length
                  : null,
            );
          }(),
      ]);
      final result = SessionDiffsResult(
        sessionId: req.sessionId,
        sessionTitle: rec.title,
        workspacePath: rec.workspacePath,
        diffCount: diffsList.length,
        diffs: diffsList,
      );
      return HubEnvelope(
        type: HubMessageType.sessionDiffsResult,
        nodeId: nodeId.isNotEmpty ? nodeId : null,
        correlationId: corr,
        payload: result.toJson(),
      );
    }

    int envelopeBytes(HubEnvelope candidate) =>
        utf8.encode(jsonEncode(candidate.toJson())).length;

    var envelope = buildDiffsEnvelope(maxChars, records.length);
    if (envelopeBytes(envelope) > kMaxWirePageBytes) {
      if (req.includeContent && records.isNotEmpty) {
        final metadataOnly = buildDiffsEnvelope(0, records.length);
        if (envelopeBytes(metadataOnly) <= kMaxWirePageBytes) {
          var lo = 0;
          var hi = maxChars;
          var best = metadataOnly;
          while (lo <= hi) {
            final mid = (lo + hi) >> 1;
            final candidate = buildDiffsEnvelope(mid, records.length);
            if (envelopeBytes(candidate) <= kMaxWirePageBytes) {
              best = candidate;
              lo = mid + 1;
            } else {
              hi = mid - 1;
            }
          }
          envelope = best;
        } else {
          envelope = metadataOnly;
        }
      }
      if (envelopeBytes(envelope) > kMaxWirePageBytes) {
        var lo = 0;
        var hi = records.length;
        var best = buildDiffsEnvelope(0, 0);
        while (lo <= hi) {
          final mid = (lo + hi) >> 1;
          final candidate = buildDiffsEnvelope(0, mid);
          if (envelopeBytes(candidate) <= kMaxWirePageBytes) {
            best = candidate;
            lo = mid + 1;
          } else {
            hi = mid - 1;
          }
        }
        envelope = best;
      }
    }

    _enqueueAndFlush(HubRoutedFrames(pageFrames: <HubEnvelope>[envelope]));
  }

  /// Handles `node.file.stream.pull` for `source.kind == 'entry_asset'` by
  /// resolving the base64-backed asset from `LocalSessionStore` and streaming
  /// decoded bytes in bounded chunks up to `kMaxFileStreamBytes` (`64 MiB`).
  Future<void> handleEntryAssetStreamPull({
    required EntryAssetFileStreamSource source,
    required String streamId,
    required String? ifNoneMatch,
    required Future<void> Function({
      required String nodeId,
      required String streamId,
      required Stream<List<int>> body,
      required String contentType,
      int? contentLength,
      String? etag,
    })
    uploader,
    required void Function(
      String code,
      String message,
      int statusCode, {
      String? etag,
    })
    reportError,
  }) async {
    final localAcpd = getLocalAcpd();
    final nodeId = _effectiveNodeId;
    if (localAcpd == null || nodeId.isEmpty) {
      reportError(
        'node_unavailable',
        'Mobile relay node is not ready to stream assets.',
        503,
      );
      return;
    }

    final assetSrc = source.source;
    final rawEntry = _lookupRawEntry(
      localAcpd,
      sessionId: assetSrc.sessionId,
      entryId: assetSrc.entryId,
      traceEntryId: assetSrc.traceEntryId,
    );
    if (rawEntry == null) {
      reportError(
        CatalogErrorCode.entryNotFound.wireName,
        'Entry "${assetSrc.entryId}" not found.',
        404,
      );
      return;
    }

    late final ResolvedEntryAsset asset;
    try {
      asset = resolveEntryAssetFromRawEntry(rawEntry, assetSrc.assetId);
    } on CatalogProtocolException catch (err) {
      reportError(err.code.wireName, err.message, 404);
      return;
    }

    if (asset.byteSize > kMaxFileStreamBytes) {
      reportError(
        'file_too_large',
        'Entry asset exceeds 64 MiB stream limit.',
        413,
      );
      return;
    }

    final etag = '"${asset.sha256}"';
    if (ifNoneMatch != null &&
        ifNoneMatch.isNotEmpty &&
        PdaRemoteMediaCache.etagMatchesIfNoneMatch(ifNoneMatch, etag)) {
      reportError(
        'not_modified',
        'Not Modified',
        HttpStatus.notModified,
        etag: etag,
      );
      return;
    }

    try {
      final chunkStream = Stream<List<int>>.fromIterable(
        decodeBase64Chunks(asset.base64Data),
      );
      await uploader(
        nodeId: nodeId,
        streamId: streamId,
        body: chunkStream,
        contentType: asset.mimeType,
        contentLength: asset.byteSize,
        etag: etag,
      );
    } catch (err) {
      reportError('stream_failed', err.toString(), 502);
    }
  }

  /// Flushes any due `250 ms` throttled running-entry catalog deltas.
  void flushDueThrottled() {
    if (!_canSend) return;
    final frames = _bridge.flushDueThrottled(
      lookupEntry: (sessionId, entryId) =>
          _lookupLocalEntry(sessionId, entryId),
    );
    if (frames.isNotEmpty) {
      _enqueueAndFlush(HubRoutedFrames(deltaFrames: frames));
    }
    _armThrottleTimerIfNeeded();
  }

  void evictSession(String sessionId) {
    _bridge.evictSession(sessionId);
    _armThrottleTimerIfNeeded();
  }

  void resetConnection() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _bridge.resetConnection();
    _scheduler.clear();
    _activeApprovalPayloads.clear();
  }

  void dispose() {
    _disposed = true;
    resetConnection();
  }

  CatalogDetailSource? _resolveDetailSource(
    LocalAcpdService localAcpd,
    SessionEntryDetailGetRequest req,
  ) {
    switch (req.target) {
      case EntryDetailTarget(:final entryId, :final traceEntryId):
        final raw = _lookupRawEntry(
          localAcpd,
          sessionId: req.sessionId,
          entryId: entryId,
          traceEntryId: traceEntryId,
        );
        if (raw == null) return null;
        return EntryDetailSource(
          rawEntry: raw,
          entryId: entryId,
          traceEntryId: traceEntryId,
        );
      case ApprovalDetailTarget(:final approvalId):
        final raw = _activeApprovalPayloads[approvalId];
        if (raw == null) return null;
        return ApprovalDetailSource(rawApproval: raw);
    }
  }

  Map<String, Object?>? _lookupRawEntry(
    LocalAcpdService localAcpd, {
    required String sessionId,
    required String entryId,
    String? traceEntryId,
  }) {
    final rec = localAcpd.sessionStore.loadRecord(sessionId);
    if (rec == null) return null;
    for (final raw in rec.entries) {
      if (raw['id'] == entryId) {
        if (traceEntryId == null || traceEntryId.isEmpty) {
          return raw;
        }
        final trace = raw['landedTrace'];
        if (trace is List) {
          for (final item in trace) {
            if (item is Map && item['id'] == traceEntryId) {
              return item.map((k, v) => MapEntry(k.toString(), v));
            }
          }
        }
        return null;
      }
    }
    return null;
  }

  ({Map<String, Object?> entry, int seq})? _lookupLocalEntry(
    String sessionId,
    String entryId,
  ) {
    final localAcpd = getLocalAcpd();
    final rec = localAcpd?.sessionStore.loadRecord(sessionId);
    if (rec == null) return null;
    final identity = getLocalIdentity();
    for (var i = 0; i < rec.entries.length; i++) {
      final raw = rec.entries[i];
      if (raw['id'] == entryId) {
        return (
          entry: _rewriteChildCompletionEntry(raw, identity),
          seq: i,
        );
      }
    }
    return null;
  }

  void _enqueueAndFlush(HubRoutedFrames routed) {
    if (routed.isEmpty || !_canSend) return;
    _scheduler.enqueueRouted(routed);
    for (final frame in _scheduler.drainAll()) {
      if (!_canSend) break;
      sendEnvelope(frame);
    }
  }

  void _emitError({
    required String correlationId,
    required CatalogErrorCode code,
    required String message,
  }) {
    final nodeId = _effectiveNodeId;
    _enqueueAndFlush(
      HubRoutedFrames(
        controlFrames: <HubEnvelope>[
          HubEnvelope(
            type: HubMessageType.error,
            nodeId: nodeId.isNotEmpty ? nodeId : null,
            correlationId: correlationId,
            payload: <String, Object?>{
              'code': code.wireName,
              'message': message,
              'retryable': code.retryable,
            },
          ),
        ],
      ),
    );
  }

  void _armThrottleTimerIfNeeded() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    if (_disposed) return;
    final deadline = _bridge.nextThrottleDeadline;
    if (deadline == null) return;
    final delay = deadline.difference(_clock());
    final effectiveDelay = delay.isNegative ? Duration.zero : delay;
    _throttleTimer = Timer(effectiveDelay, () {
      _throttleTimer = null;
      flushDueThrottled();
    });
  }

  static String _requestCorrelationId(HubEnvelope env) {
    final corr = env.correlationId?.trim();
    if (corr != null && corr.isNotEmpty) return corr;
    return env.id;
  }

  static Map<String, Object?> _prepareOutboundSnapshotRaw(
    Map<String, Object?> rawSnapshot,
    LocalNodeIdentity identity,
  ) {
    final copy = Map<String, Object?>.of(rawSnapshot);
    final localNodeId = identity.pairedDeviceId.trim();
    if (localNodeId.isNotEmpty && copy['header'] is Map) {
      final header = (copy['header']! as Map).map(
        (k, v) => MapEntry(k.toString(), v),
      );
      header['nodeId'] = localNodeId;
      copy['header'] = header;
    }
    if (identity.isPaired && copy['entries'] is List) {
      final rawEntries = copy['entries']! as List;
      copy['entries'] = <Object?>[
        for (final item in rawEntries)
          item is Map
              ? _rewriteChildCompletionEntry(
                  item.map((k, v) => MapEntry(k.toString(), v)),
                  identity,
                )
              : item,
      ];
    }
    return copy;
  }

  static Map<String, Object?> _rewriteChildCompletionOp(
    Map<String, Object?> op,
    LocalNodeIdentity identity,
  ) {
    if (!identity.isPaired) return op;
    final kind = op['op'];
    if (kind != 'entry_append' && kind != 'entry_update') return op;
    final rawEntry = op['entry'];
    if (rawEntry is! Map || rawEntry['type'] != 'child_completion') return op;
    final rewritten = _rewriteChildCompletionEntry(
      rawEntry.map((k, v) => MapEntry(k.toString(), v)),
      identity,
    );
    return Map<String, Object?>.of(op)..['entry'] = rewritten;
  }

  static Map<String, Object?> _rewriteChildCompletionEntry(
    Map<String, Object?> entry,
    LocalNodeIdentity identity,
  ) {
    if (!identity.isPaired || entry['type'] != 'child_completion') {
      return entry;
    }
    final source = entry['sourceNodeId'] as String?;
    if (!identity.isLocal(source)) return entry;
    return Map<String, Object?>.of(entry)
      ..['sourceNodeId'] = identity.pairedDeviceId;
  }
}
