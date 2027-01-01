part of 'pda_mcp_server.dart';

/// Local session CRUD, transcript reading, search, diff, prompt dispatch,
/// and payload serialization helpers for [PdaMcpServer].
extension _PdaMcpSessionHandlers on PdaMcpServer {
  static const Set<String> _kSessionNodeEchoTools = <String>{
    'polyglot_create_session',
    'polyglot_send_to_session',
    'polyglot_read_session',
    'polyglot_read_session_diffs',
  };

  String _resolveNodeName(String nodeId) {
    if (delegate.localNodeIdentity.matchesExplicit(nodeId)) {
      final clean = delegate.localDeviceName.trim();
      return clean.isNotEmpty ? clean : kLocalPhoneNodeName;
    }
    for (final node in delegate.allNodes) {
      if (node.nodeId == nodeId && node.name.trim().isNotEmpty) {
        return node.name.trim();
      }
    }
    return '';
  }

  /// Stamps canonical `nodeId` (and `nodeName` when known) onto successful
  /// session-portal MCP tool responses so `PolyglotToolPresenter` can always
  /// build clickable portals for brand-new uncached remote sessions.
  PdaMcpToolResult _withSessionNodeIdentity({
    required String toolName,
    required PdaMcpToolResult result,
    required String nodeId,
  }) {
    if (!result.isSuccess || !_kSessionNodeEchoTools.contains(toolName)) {
      return result;
    }
    final cleanNodeId = nodeId.trim();
    final cleanNodeName = _resolveNodeName(cleanNodeId);
    if (cleanNodeId.isEmpty && cleanNodeName.isEmpty) return result;

    final body = Map<String, Object?>.of(result.body);
    if (cleanNodeId.isNotEmpty) {
      final existing = body['nodeId'];
      if (existing is! String || existing.trim().isEmpty) {
        body['nodeId'] = cleanNodeId;
      }
      final rawSession = body['session'];
      if (rawSession is Map<Object?, Object?>) {
        final sessionMap = rawSession.map((k, v) => MapEntry(k.toString(), v));
        final sessionNodeId = sessionMap['nodeId'];
        if (sessionNodeId is! String || sessionNodeId.trim().isEmpty) {
          sessionMap['nodeId'] = cleanNodeId;
          body['session'] = sessionMap;
        }
      }
    }
    if (cleanNodeName.isNotEmpty) {
      final existingName = body['nodeName'];
      if (existingName is! String || existingName.trim().isEmpty) {
        body['nodeName'] = cleanNodeName;
      }
    }
    return PdaMcpToolResult(statusCode: result.statusCode, body: body);
  }

  static ({
    String? initialPrompt,
    String? reasoningEffort,
    PdaMcpToolResult? error,
  })
  _parseCreateSessionOptionalArgs(Map<String, Object?> args) {
    String? initialPrompt;
    final rawPrompt = args['initialPrompt'];
    if (rawPrompt != null) {
      if (rawPrompt is! String) {
        return (
          initialPrompt: null,
          reasoningEffort: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Argument "initialPrompt" must be a string when provided.',
          ),
        );
      }
      final clean = rawPrompt.trim();
      if (clean.isNotEmpty) {
        initialPrompt = clean;
      }
    }

    String? reasoningEffort;
    final rawEffort = args['reasoningEffort'];
    if (rawEffort != null) {
      if (rawEffort is! String) {
        return (
          initialPrompt: null,
          reasoningEffort: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Argument "reasoningEffort" must be a string when provided.',
          ),
        );
      }
      final clean = rawEffort.trim();
      if (clean.isNotEmpty) {
        if (PdaMcpReasoningEffort.isDisablingReasoningEffort(clean)) {
          return (
            initialPrompt: null,
            reasoningEffort: null,
            error: PdaMcpToolResult.error(
              HttpStatus.badRequest,
              'Disabling reasoning effort ("$clean") is not allowed. '
              'Choose "low" or above.',
            ),
          );
        }
        reasoningEffort = clean;
      }
    }

    return (
      initialPrompt: initialPrompt,
      reasoningEffort: reasoningEffort,
      error: null,
    );
  }

  Future<void> _applyInitialReasoningEffortBestEffort({
    required String nodeId,
    required String sessionId,
    required String reasoningEffort,
  }) async {
    final option = PdaMcpReasoningEffort.findReasoningEffortOption(
      delegate.sessionConfigOptionsFor(nodeId, sessionId),
    );
    if (option == null) return;
    final allowed = option.options
        .where(
          (c) => !PdaMcpReasoningEffort.isDisablingReasoningEffort(
            c.value,
            label: c.name,
          ),
        )
        .toList(growable: false);
    final exact = PdaMcpReasoningEffort._findExactChoice(
      option.options,
      reasoningEffort,
    );
    final matched =
        (exact != null &&
            !PdaMcpReasoningEffort.isDisablingReasoningEffort(
              exact.value,
              label: exact.name,
            ))
        ? exact
        : PdaMcpReasoningEffort._matchCanonicalChoice(allowed, reasoningEffort);
    if (matched == null) return;
    try {
      await delegate.setSessionConfigOption(
        nodeId: nodeId,
        sessionId: sessionId,
        configId: option.id,
        value: matched.value,
      );
    } catch (_) {
      // Best-effort override; reasoningEffort was already seeded on create.
    }
  }

  Future<PdaMcpToolResult> _createLocalSession(
    Map<String, Object?> args, {
    String? callerNodeId,
    String? callerSessionId,
  }) async {
    final parsed = _parseCreateSessionOptionalArgs(args);
    if (parsed.error != null) return parsed.error!;

    final rawWs = args['workspacePath'] ?? args['folderPath'];
    final wsPath = rawWs is String && rawWs.trim().isNotEmpty
        ? rawWs.trim()
        : null;
    if (wsPath != null && args['createFolderIfMissing'] == true) {
      final dir = Directory(wsPath);
      if (!dir.existsSync()) {
        try {
          dir.createSync(recursive: true);
        } catch (err) {
          return PdaMcpToolResult.error(
            HttpStatus.internalServerError,
            'Failed creating workspace "$wsPath": $err',
          );
        }
      }
    }
    final notifyParent =
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: args['notifyParentOnComplete'] is bool
              ? args['notifyParentOnComplete']! as bool
              : null,
          callerSessionId: callerSessionId,
          waitForTurn: parsed.initialPrompt == null,
        );
    try {
      final created = await delegate.createSession(
        nodeId: kLocalPhoneNodeId,
        agentId: args['agentId'] is String ? args['agentId']! as String : null,
        projectId: args['projectId'] is String
            ? args['projectId']! as String
            : null,
        workspacePath: wsPath,
        title: args['title'] is String ? args['title']! as String : null,
        reasoningEffort: parsed.reasoningEffort,
        bypassPermissions: args['bypassPermissions'] == true,
        parentSessionId: callerSessionId,
        parentNodeId: callerNodeId,
        notifyParentOnComplete: notifyParent,
      );
      if (parsed.reasoningEffort != null) {
        await _applyInitialReasoningEffortBestEffort(
          nodeId: kLocalPhoneNodeId,
          sessionId: created.id,
          reasoningEffort: parsed.reasoningEffort!,
        );
      }
      var dispatched = false;
      if (parsed.initialPrompt != null) {
        await delegate.sendLocalPrompt(
          sessionId: created.id,
          prompt: parsed.initialPrompt!,
          sourceNodeId: callerNodeId,
          sourceSessionId: callerSessionId,
          notifyParentOnComplete: notifyParent ? true : null,
        );
        dispatched = true;
      }
      return PdaMcpToolResult.created(<String, Object?>{
        'ok': true,
        'sessionId': created.id,
        'dispatched': dispatched,
        'nodeId': kLocalPhoneNodeId,
        'nodeName': _resolveNodeName(kLocalPhoneNodeId),
        'session': _serializeHubSession(created),
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  Future<PdaMcpToolResult> _updateLocalSession(Map<String, Object?> args) async {
    final sessionId = _PdaMcpAppDispatch._extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id".',
      );
    }
    if (!_hasLocalSession(sessionId)) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    try {
      await delegate.updateLocalSessionMetadata(
        sessionId: sessionId,
        title: args['title'] is String ? args['title']! as String : null,
        pinned: args['pinned'] is bool ? args['pinned']! as bool : null,
      );
      return PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'sessionId': sessionId,
        'updated': true,
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  Future<PdaMcpToolResult> _deleteLocalSession(Map<String, Object?> args) async {
    final sessionId = _PdaMcpAppDispatch._extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id".',
      );
    }
    if (!_hasLocalSession(sessionId)) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }
    try {
      await delegate.deleteLocalSession(sessionId);
      return const PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'deleted': true,
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  Future<PdaMcpToolResult> _readLocalSession(
    Map<String, Object?> args, {
    String? callerNodeId,
    String? callerSessionId,
    bool isRemoteCaller = false,
  }) async {
    final sessionId = _PdaMcpAppDispatch._extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    final record =
        delegate.loadLocalSessionRecord(sessionId) ??
        delegate.localSessionRecords[sessionId];
    final mirror = delegate.mirrorFor(kLocalPhoneNodeId, sessionId);
    HubRemoteSession? header = mirror?.header;
    if (header == null && delegate.localNode != null) {
      for (final s in delegate.localNode!.sessions) {
        if (s.id == sessionId) {
          header = s;
          break;
        }
      }
    }
    if (record == null && mirror == null && header == null) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    // Prefer authoritative persisted LocalSessionRecord entries (which retain
    // full tool inputs/outputs, thoughts, and shell streams per ADR 0007 §3.1)
    // and fall back to live mirror entries only when no local record exists yet.
    final List<Map<String, Object?>> rawEntries;
    if (record != null && record.entries.isNotEmpty) {
      rawEntries = record.entries;
    } else if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
    } else {
      rawEntries = const <Map<String, Object?>>[];
    }

    final livePlan = delegate.planFor(kLocalPhoneNodeId, sessionId);
    final effectivePlan = livePlan.isNotEmpty
        ? livePlan
        : (record?.plan ?? const <Map<String, Object?>>[]);

    final effectiveHeader =
        header ??
        (record != null
            ? HubRemoteSession(
                id: record.sessionId,
                nodeId: kLocalPhoneNodeId,
                title: record.customTitle?.trim().isNotEmpty == true
                    ? record.customTitle!.trim()
                    : (record.title.trim().isNotEmpty
                          ? record.title.trim()
                          : 'Local Session'),
                agentId: record.agentId,
                status: 'idle',
                workspacePath: record.workspacePath,
                projectId: record.projectId,
                entryCount: rawEntries.length,
                updatedAt: record.sortTimestamp(),
              )
            : null);

    final tailTurns = (args['tailTurns'] is num
            ? (args['tailTurns']! as num).toInt()
            : 12)
        .clamp(1, 100);
    final fromEntry = args['fromEntry'] is num
        ? (args['fromEntry']! as num).toInt()
        : null;
    final maxEntries = (args['maxEntries'] is num
            ? (args['maxEntries']! as num).toInt()
            : 80)
        .clamp(1, 200);
    final maxChars = (args['maxCharsPerEntry'] is num
            ? (args['maxCharsPerEntry']! as num).toInt()
            : 8000)
        .clamp(256, 32000);

    final result = _buildReadSessionPayload(
      nodeId: kLocalPhoneNodeId,
      sessionId: sessionId,
      header: effectiveHeader,
      rawEntries: rawEntries,
      plan: effectivePlan,
      tailTurns: tailTurns,
      fromEntry: fromEntry,
      maxEntries: maxEntries,
      includeThoughts: args['includeThoughts'] == true,
      includeToolOutput: args['includeToolOutput'] == true,
      includePlan: args['includePlan'] is bool
          ? args['includePlan']! as bool
          : true,
      includeDiffs: args['includeDiffs'] == true,
      maxCharsPerEntry: maxChars,
    );

    // Advance the LOCAL caller session's monotonic watermark ONLY when the
    // caller is local (`!isRemoteCaller` and `callerNodeId` omitted) and the
    // full tail was returned (`hasMore != true`), preventing remote-caller
    // pollution (including omitted/spoofed callerNodeId) and truncated slice
    // suppression (`PLG-44`).
    final cleanCallerNode = callerNodeId?.trim();
    final cleanCaller = callerSessionId?.trim();
    if (!isRemoteCaller &&
        (cleanCallerNode == null || cleanCallerNode.isEmpty) &&
        cleanCaller != null &&
        cleanCaller.isNotEmpty &&
        cleanCaller != sessionId &&
        result.body['hasMore'] != true) {
      final totalTurns = result.body['totalTurns'] is num
          ? (result.body['totalTurns']! as num).toInt()
          : 0;
      final mainlineEpoch = _localMainlineEpoch(sessionId);
      final effectiveStatus = delegate.isLocalSessionActive(sessionId)
          ? 'running'
          : effectiveHeader?.status;
      final observedCompleted =
          CrossSessionWakeupGate.computeObservedCompletedTurn(
            totalTurns: totalTurns,
            status: effectiveStatus,
          );
      if (observedCompleted > 0) {
        delegate.wakeupGate.recordObservation(
          parentSessionId: cleanCaller,
          childNodeId: '',
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observedCompleted,
        );
        await delegate.sendLocalWakeupControl(
          action: 'observe',
          parentSessionId: cleanCaller,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observedCompleted,
        );
      }
    }
    return result;
  }

  PdaMcpToolResult _buildReadSessionPayload({
    required String nodeId,
    required String sessionId,
    required HubRemoteSession? header,
    required List<Map<String, Object?>> rawEntries,
    required List<Map<String, Object?>> plan,
    required int tailTurns,
    required int? fromEntry,
    required int maxEntries,
    required bool includeThoughts,
    required bool includeToolOutput,
    required bool includePlan,
    required bool includeDiffs,
    required int maxCharsPerEntry,
  }) {
    final visibleEntries = rawEntries
        .where((e) => e['detached'] != true && e['branchId'] == null)
        .toList(growable: false);

    final turnIndices = List<int>.filled(visibleEntries.length, 0);
    final turnStartOffsets = <int>[];
    var currentTurn = 0;
    for (var i = 0; i < visibleEntries.length; i++) {
      if (_isMainlineNonHostUserPrompt(visibleEntries[i])) {
        currentTurn++;
        turnStartOffsets.add(i);
      }
      turnIndices[i] = currentTurn;
    }

    int startIndex;
    if (fromEntry != null) {
      startIndex = fromEntry.clamp(0, visibleEntries.length);
    } else if (turnStartOffsets.length > tailTurns) {
      startIndex = turnStartOffsets[turnStartOffsets.length - tailTurns];
    } else {
      startIndex = 0;
    }

    final serialized = <Map<String, Object?>>[];
    var nextIndex = startIndex;
    for (var i = startIndex; i < visibleEntries.length; i++) {
      nextIndex = i + 1;
      final raw = visibleEntries[i];
      final type = (raw['type'] as String?) ?? '';
      if (!includeThoughts &&
          (type == 'thought' || type == 'agent_thought')) {
        continue;
      }
      if ((type == 'local_shell' || type == 'shell_command') &&
          raw['sharedWithAgent'] == false) {
        continue;
      }
      serialized.add(
        _serializeTranscriptEntry(
          raw,
          index: i,
          turnIndex: turnIndices[i],
          includeToolOutput: includeToolOutput,
          maxChars: maxCharsPerEntry,
        ),
      );
      if (serialized.length >= maxEntries) break;
    }

    final resolvedNodeName = _resolveNodeName(nodeId);
    final payload = <String, Object?>{
      'ok': true,
      'nodeId': nodeId,
      if (resolvedNodeName.isNotEmpty) 'nodeName': resolvedNodeName,
      'scope': 'mainline',
      'session': header != null
          ? _serializeHubSession(header)
          : <String, Object?>{'id': sessionId, 'nodeId': nodeId},
      'totalEntries': visibleEntries.length,
      'totalTurns': currentTurn,
      'mainlineEpoch': header?.mainlineEpoch ?? 0,
      'returnedFromIndex': startIndex,
      'nextEntryIndex': nextIndex,
      'hasMore': nextIndex < visibleEntries.length,
      'entries': serialized,
    };

    if (includePlan) {
      payload['plan'] = plan;
    }
    if (includeDiffs) {
      payload['diffs'] = _extractDiffSummaries(
        visibleEntries,
        includeContent: false,
        maxChars: 6000,
      );
    }
    return PdaMcpToolResult.ok(payload);
  }

  PdaMcpToolResult _searchLocalSessions(Map<String, Object?> args) {
    final rawQuery = args['query'] ?? args['q'];
    if (rawQuery is! String || rawQuery.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "query".',
      );
    }
    final query = rawQuery.trim();
    final tokens = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    final projectFilter = args['projectId'] is String &&
            (args['projectId']! as String).trim().isNotEmpty
        ? (args['projectId']! as String).trim()
        : null;
    final limit = (args['limit'] is num ? (args['limit']! as num).toInt() : 20)
        .clamp(1, 100);

    final hits = <Map<String, Object?>>[];
    final candidates =
        <
          ({
            String sessionId,
            String title,
            String? projectId,
            String workspacePath,
            String agentId,
            DateTime sortTs,
            LocalSessionRecord? loadedRecord,
          })
        >[];
    final seenIds = <String>{};
    for (final entry in delegate.localSessionIndexEntries.values) {
      seenIds.add(entry.sessionId);
      candidates.add((
        sessionId: entry.sessionId,
        title: entry.effectiveTitle.trim(),
        projectId: entry.projectId,
        workspacePath: entry.workspacePath,
        agentId: entry.agentId,
        sortTs: entry.sortTimestamp(),
        loadedRecord: delegate.localSessionRecords[entry.sessionId],
      ));
    }
    for (final rec in delegate.localSessionRecords.values) {
      if (!seenIds.add(rec.sessionId)) continue;
      candidates.add((
        sessionId: rec.sessionId,
        title: rec.effectiveTitle.trim(),
        projectId: rec.projectId,
        workspacePath: rec.workspacePath,
        agentId: rec.agentId,
        sortTs: rec.sortTimestamp(),
        loadedRecord: rec,
      ));
    }
    candidates.sort((a, b) => b.sortTs.compareTo(a.sortTs));

    for (final cand in candidates) {
      if (projectFilter != null && cand.projectId != projectFilter) continue;
      final title = cand.title;

      var matchCount = 0;
      String? bestSnippet;
      String? matchedEntryId;

      if (_matchesAllTokens(title.toLowerCase(), tokens)) {
        matchCount++;
        bestSnippet = title;
      }

      // Stream cold session transcripts one by one without pinning every file
      // in the bounded full-record LRU cache.
      final rec =
          cand.loadedRecord ??
          delegate.readLocalSessionRecordTransient(cand.sessionId);
      if (rec != null) {
        for (final entry in rec.entries) {
          if (entry['detached'] == true) continue;
          final text = _extractEntrySearchableText(entry);
          if (text.isEmpty) continue;
          final lower = text.toLowerCase();
          if (_matchesAllTokens(lower, tokens)) {
            matchCount++;
            bestSnippet ??= _buildSnippet(text, tokens.first);
            matchedEntryId ??= entry['id'] as String?;
          }
        }
      }

      if (matchCount > 0) {
        hits.add(<String, Object?>{
          'nodeId': kLocalPhoneNodeId,
          'sessionId': cand.sessionId,
          'sessionTitle': title.isNotEmpty ? title : 'Local Session',
          if (cand.projectId != null) 'projectId': cand.projectId,
          'workspacePath': cand.workspacePath,
          'activeAgentId': cand.agentId,
          'entryId': ?matchedEntryId,
          'snippet': bestSnippet ?? '',
          'matchCount': matchCount,
          'updatedAt': cand.sortTs.toIso8601String(),
        });
        if (hits.length >= limit) break;
      }
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'query': query,
      'projectId': ?projectFilter,
      'totalHits': hits.length,
      'hits': hits,
    });
  }

  Future<PdaMcpToolResult> _searchAllNodesSessions(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) async {
    final localResult = _searchLocalSessions(args);
    if (!localResult.isSuccess) return localResult;

    final query = ((args['query'] ?? args['q']) as String).trim();
    final limit = (args['limit'] is num ? (args['limit']! as num).toInt() : 20)
        .clamp(1, 100);
    final combinedHits = <Map<String, Object?>>[
      if (localResult.body['hits'] is List)
        ...(localResult.body['hits']! as List)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v))),
    ];

    final remoteNodes = delegate.allNodes
        .where((n) => delegate.localNodeIdentity.isRemote(n.nodeId) && n.online)
        .toList(growable: false);

    if (remoteNodes.isNotEmpty && delegate.isHubConnected) {
      final remoteArgs = Map<String, Object?>.of(args)..remove('nodeId');
      final remoteResults = await Future.wait(
        remoteNodes.map(
          (node) => delegate
              .callRemoteMcpTool(
                nodeId: node.nodeId,
                toolName: 'polyglot_search_sessions',
                args: remoteArgs,
                callerSessionId: callerSessionId,
              )
              .then((res) => (node: node, res: res))
              .catchError(
                (_) => (
                  node: node,
                  res: PdaMcpToolResult.error(
                    HttpStatus.badGateway,
                    'Remote search failed',
                  ),
                ),
              ),
        ),
      );
      for (final item in remoteResults) {
        if (!item.res.isSuccess) continue;
        final rawHits = item.res.body['hits'];
        if (rawHits is! List) continue;
        for (final h in rawHits) {
          if (h is Map<Object?, Object?>) {
            combinedHits.add(<String, Object?>{
              ...h.map((k, v) => MapEntry(k.toString(), v)),
              'nodeId': item.node.nodeId,
              'nodeName': item.node.name,
            });
          }
        }
      }
    }

    combinedHits.sort((a, b) {
      final ta = DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb = DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': 'all',
      'query': query,
      'totalHits': combinedHits.length,
      'hits': combinedHits.take(limit).toList(growable: false),
    });
  }

  PdaMcpToolResult _readLocalSessionDiffs(Map<String, Object?> args) {
    final sessionId = _PdaMcpAppDispatch._extractSessionIdArg(args);
    if (sessionId == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    final record =
        delegate.loadLocalSessionRecord(sessionId) ??
        delegate.localSessionRecords[sessionId];
    final mirror = delegate.mirrorFor(kLocalPhoneNodeId, sessionId);
    if (record == null && mirror == null) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Session not found: $sessionId',
      );
    }

    // Prefer authoritative persisted LocalSessionRecord entries (which retain
    // full history & raw diffs beyond the paginated mirror tail window) and
    // fall back to live mirror entries only when no local record entries exist.
    final rawEntries = (record != null && record.entries.isNotEmpty)
        ? record.entries
        : (mirror != null && mirror.entries.isNotEmpty)
        ? mirror.entries.map(_mirrorEntryToRawMap).toList(growable: false)
        : const <Map<String, Object?>>[];
    final includeContent = args['includeContent'] == true;
    final maxChars = (args['maxCharsPerDiff'] is num
            ? (args['maxCharsPerDiff']! as num).toInt()
            : 6000)
        .clamp(256, 24000);
    final diffs = _extractDiffSummaries(
      rawEntries,
      includeContent: includeContent,
      maxChars: maxChars,
    );

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'nodeName': _resolveNodeName(kLocalPhoneNodeId),
      'sessionId': sessionId,
      'sessionTitle':
          mirror?.header?.title ?? record?.title ?? 'Local Session',
      'workspacePath':
          mirror?.header?.workspacePath ?? record?.workspacePath ?? '',
      'diffCount': diffs.length,
      'diffs': diffs,
    });
  }

  Future<PdaMcpToolResult> _sendToLocalSession(
    Map<String, Object?> args, {
    String? callerNodeId,
    String? callerSessionId,
    bool isRemoteCaller = false,
  }) async {
    final rawPrompt = args['prompt'] ?? args['message'] ?? args['text'];
    if (rawPrompt is! String || rawPrompt.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required non-empty string argument "prompt".',
      );
    }
    final prompt = rawPrompt.trim();
    var targetSessionId = _PdaMcpAppDispatch._extractSessionIdArg(args);

    if (targetSessionId != null &&
        callerSessionId != null &&
        targetSessionId == callerSessionId) {
      return PdaMcpToolResult.error(
        HttpStatus.conflict,
        'Self-dispatch blocked: cannot send a prompt to the calling session itself.',
      );
    }

    final waitForTurn = args['waitForTurn'] == true;
    final cleanCallerNode = callerNodeId?.trim();
    final hasRemoteCallerNode =
        cleanCallerNode != null && cleanCallerNode.isNotEmpty;
    final effectiveIsRemoteCaller = isRemoteCaller || hasRemoteCallerNode;
    final cleanCallerSid = callerSessionId?.trim();
    final hasCallerSid = cleanCallerSid != null && cleanCallerSid.isNotEmpty;
    final rawDispatchId = args['dispatchId'];
    final cleanDispatchId =
        (rawDispatchId is String && rawDispatchId.trim().isNotEmpty)
        ? rawDispatchId.trim()
        : null;
    // Mint a per-dispatch ID ONLY for genuine local parented calls so First-Wins
    // dedup protects same-node sync/async handovers; preserve null for remote
    // callers omitting `dispatchId` (even if `callerNodeId` was omitted/spoofed)
    // so `resolveDelegatedNotifyParentOnComplete` hard-blocks `waitForTurn=true`
    // from double-waking them (`PLG-44`).
    final effectiveDispatchId =
        cleanDispatchId ??
        ((hasCallerSid && !effectiveIsRemoteCaller)
            ? CrossSessionWakeupGate.generateDispatchId()
            : null);
    final notifyParent =
        HubChildCompletionRouting.resolveDelegatedNotifyParentOnComplete(
          explicitValue: args['notifyParentOnComplete'] is bool
              ? args['notifyParentOnComplete']! as bool
              : null,
          callerSessionId: cleanCallerSid,
          waitForTurn: waitForTurn,
          dispatchId: effectiveDispatchId,
        );

    var createdNew = false;
    if (targetSessionId == null) {
      final rawWs = args['workspacePath'] ?? args['folderPath'];
      try {
        final created = await delegate.createSession(
          nodeId: kLocalPhoneNodeId,
          agentId: args['agentId'] is String ? args['agentId']! as String : null,
          projectId: args['projectId'] is String
              ? args['projectId']! as String
              : null,
          workspacePath: rawWs is String ? rawWs : null,
          title: args['title'] is String ? args['title']! as String : null,
          parentSessionId: cleanCallerSid,
          parentNodeId: hasRemoteCallerNode ? cleanCallerNode : null,
          notifyParentOnComplete: notifyParent,
        );
        targetSessionId = created.id;
        createdNew = true;
      } catch (err) {
        return PdaMcpToolResult.error(
          HttpStatus.internalServerError,
          'Failed creating target local session: $err',
        );
      }
    } else if (!_hasLocalSession(targetSessionId)) {
      return PdaMcpToolResult.error(
        HttpStatus.notFound,
        'Target session not found: $targetSessionId',
      );
    }

    final baseTurnCount = _countLocalMainlineTurns(targetSessionId);
    final isLocalParentDispatch =
        hasCallerSid && !effectiveIsRemoteCaller && effectiveDispatchId != null;
    if (isLocalParentDispatch) {
      delegate.wakeupGate.registerDispatch(
        dispatchId: effectiveDispatchId,
        parentSessionId: cleanCallerSid,
        childNodeId: '',
        childSessionId: targetSessionId,
        waitForTurn: waitForTurn,
      );
      await delegate.sendLocalWakeupControl(
        action: 'register',
        parentSessionId: cleanCallerSid,
        dispatchId: effectiveDispatchId,
        waitForTurn: waitForTurn,
        childSessionId: targetSessionId,
      );
    }

    try {
      await delegate.sendLocalPrompt(
        sessionId: targetSessionId,
        prompt: prompt,
        sourceNodeId: hasRemoteCallerNode ? cleanCallerNode : null,
        sourceSessionId: cleanCallerSid,
        notifyParentOnComplete: notifyParent ? true : null,
        dispatchId: effectiveDispatchId,
      );
    } catch (err) {
      if (isLocalParentDispatch) {
        delegate.wakeupGate.cancelPendingDispatch(effectiveDispatchId);
        await delegate.sendLocalWakeupControl(
          action: 'complete_sync',
          parentSessionId: cleanCallerSid,
          dispatchId: effectiveDispatchId,
          completed: false,
          childSessionId: targetSessionId,
        );
      }
      return PdaMcpToolResult.error(
        HttpStatus.internalServerError,
        'Failed dispatching prompt: $err',
      );
    }

    String? reply;
    var completed = false;
    int? childTurnIndex;
    int? childMainlineEpoch;
    if (waitForTurn) {
      final timeoutSec = (args['timeoutSec'] is num
              ? (args['timeoutSec']! as num).toInt()
              : 120)
          .clamp(5, 600);
      try {
        reply = await delegate.waitForLocalTurnCompletion(
          sessionId: targetSessionId,
          timeout: Duration(seconds: timeoutSec),
          baseTurnCount: baseTurnCount,
        );
        final currentTurns = _countLocalMainlineTurns(targetSessionId);
        completed = reply != null && currentTurns > baseTurnCount;
        childTurnIndex = completed ? currentTurns : null;
        childMainlineEpoch =
            childTurnIndex != null ? _localMainlineEpoch(targetSessionId) : null;
      } finally {
        if (isLocalParentDispatch) {
          delegate.wakeupGate.completeSyncDispatch(
            dispatchId: effectiveDispatchId,
            completed: completed,
            childNodeId: '',
            childSessionId: targetSessionId,
            observedMainlineEpoch: childMainlineEpoch,
            observedTurnIndex: childTurnIndex,
          );
          await delegate.sendLocalWakeupControl(
            action: 'complete_sync',
            parentSessionId: cleanCallerSid,
            dispatchId: effectiveDispatchId,
            completed: completed,
            childSessionId: targetSessionId,
            observedMainlineEpoch: childMainlineEpoch,
            observedTurnIndex: childTurnIndex,
          );
        }
      }
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'nodeName': _resolveNodeName(kLocalPhoneNodeId),
      'sessionId': targetSessionId,
      'created': createdNew,
      'dispatched': true,
      'dispatchId': ?effectiveDispatchId,
      if (waitForTurn) 'completed': completed,
      if (waitForTurn && !completed) 'timedOut': true,
      if (childTurnIndex != null && childTurnIndex > 0)
        'childTurnIndex': childTurnIndex,
      if (childMainlineEpoch != null && childMainlineEpoch >= 0)
        'childMainlineEpoch': childMainlineEpoch,
      if (reply != null && (!waitForTurn || completed)) 'reply': reply,
    });
  }

  int _countLocalMainlineTurns(String sessionId) {
    final record =
        delegate.loadLocalSessionRecord(sessionId) ??
        delegate.localSessionRecords[sessionId];
    final mirror = delegate.mirrorFor(kLocalPhoneNodeId, sessionId);
    final List<Map<String, Object?>> rawEntries;
    if (record != null && record.entries.isNotEmpty) {
      rawEntries = record.entries;
    } else if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_mirrorEntryToRawMap)
          .toList(growable: false);
    } else {
      return 0;
    }
    var count = 0;
    for (final entry in rawEntries) {
      if (entry['detached'] == true || entry['branchId'] != null) continue;
      if (_isMainlineNonHostUserPrompt(entry)) count++;
    }
    return count;
  }

  int _localMainlineEpoch(String sessionId) {
    final mirrorEpoch = delegate.mirrorFor(kLocalPhoneNodeId, sessionId)?.header?.mainlineEpoch ?? 0;
    var inventoryEpoch = 0;
    final local = delegate.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == sessionId) {
          inventoryEpoch = s.mainlineEpoch;
          break;
        }
      }
    }
    return mirrorEpoch >= inventoryEpoch ? mirrorEpoch : inventoryEpoch;
  }

  static bool _isMainlineNonHostUserPrompt(Map<String, Object?> entry) {
    final t = (entry['type'] as String?) ?? '';
    if (t != 'user_prompt' && t != 'user_message' && t != 'user') {
      return false;
    }
    final turnMeta = entry['turnMeta'];
    if (turnMeta is Map && turnMeta['origin'] == 'host') {
      return false;
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Serialization & Helper Utilities
  // ---------------------------------------------------------------------------

  static Map<String, Object?> _serializeHubSession(HubRemoteSession s) =>
      <String, Object?>{
        'id': s.id,
        'nodeId': s.nodeId,
        'title': s.title,
        'status': s.status,
        'agentId': s.agentId,
        if (s.projectId != null) 'projectId': s.projectId,
        if (s.workspacePath.isNotEmpty) 'workspacePath': s.workspacePath,
        'entryCount': s.entryCount,
        if (s.currentModelLabel != null)
          'currentModelLabel': s.currentModelLabel,
        if (s.updatedAt != null)
          'updatedAt': s.updatedAt!.toUtc().toIso8601String(),
      };

  static Map<String, Object?> _mirrorEntryToRawMap(
    HubRemoteTranscriptEntry e,
  ) => <String, Object?>{
    'id': e.id,
    'type': e.type,
    'text': e.text,
    if (e.title != null) 'title': e.title,
    if (e.kind != null) 'kind': e.kind,
    if (e.status != null) 'status': e.status,
    if (e.output != null) 'output': e.output,
    if (e.command != null) 'command': e.command,
    if (e.exitCode != null) 'exitCode': e.exitCode,
    'isStreaming': e.isStreaming,
    'isRunning': e.isRunning,
    'sharedWithAgent': e.sharedWithAgent,
    if (e.detached) 'detached': true,
    if (e.branchId != null) 'branchId': e.branchId,
    if (e.turnMeta != null) 'turnMeta': e.turnMeta!.toJson(),
    'timestamp': e.timestamp.toUtc().toIso8601String(),
  };

  static Map<String, Object?> _serializeTranscriptEntry(
    Map<String, Object?> raw, {
    required int index,
    required int turnIndex,
    required bool includeToolOutput,
    required int maxChars,
  }) {
    final type = (raw['type'] as String?) ?? 'unknown';
    final out = <String, Object?>{
      'index': index,
      'turnIndex': turnIndex,
      if (raw['id'] != null) 'id': raw['id'],
      'type': type,
      if (raw['timestamp'] != null) 'timestamp': raw['timestamp'],
    };

    if (type == 'tool_call') {
      if (raw['title'] != null) out['title'] = raw['title'];
      if (raw['kind'] != null) out['kind'] = raw['kind'];
      if (raw['status'] != null) out['status'] = raw['status'];
      if (includeToolOutput) {
        final rawOut = _extractToolOutputText(raw);
        if (rawOut.isNotEmpty) {
          final (text, truncated) = _truncate(rawOut, maxChars);
          out['output'] = text;
          if (truncated) out['truncated'] = true;
        }
      }
      return out;
    }

    if (type == 'local_shell' || type == 'shell_command') {
      if (raw['command'] != null) out['command'] = raw['command'];
      if (raw['exitCode'] != null) out['exitCode'] = raw['exitCode'];
      if (includeToolOutput) {
        final combined = (raw['output'] as String?) ??
            '${(raw['stdout'] as String?) ?? ''}${(raw['stderr'] as String?) ?? ''}';
        if (combined.isNotEmpty) {
          final (text, truncated) = _truncate(combined, maxChars);
          out['output'] = text;
          if (truncated) out['truncated'] = true;
        }
      }
      return out;
    }

    final rawText = (raw['text'] as String?) ?? (raw['content'] as String?) ?? '';
    final (text, truncated) = _truncate(rawText, maxChars);
    out['text'] = text;
    if (truncated) out['truncated'] = true;
    return out;
  }

  static String _extractToolOutputText(Map<String, Object?> raw) {
    final direct = raw['output'];
    if (direct is String && direct.isNotEmpty) return direct;
    final rawOutput = raw['rawOutput'];
    if (rawOutput is String && rawOutput.isNotEmpty) return rawOutput;
    if (rawOutput is Map) {
      return jsonEncode(rawOutput);
    }
    final content = raw['content'];
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is Map) {
          final text = item['text'];
          if (text is String && text.isNotEmpty) parts.add(text);
        }
      }
      return parts.join('\n');
    }
    return '';
  }

  static String _extractEntrySearchableText(Map<String, Object?> raw) {
    final buf = StringBuffer();
    for (final key in const <String>[
      'text',
      'title',
      'command',
      'output',
      'stdout',
      'stderr',
    ]) {
      final v = raw[key];
      if (v is String && v.isNotEmpty) {
        if (buf.isNotEmpty) buf.write(' ');
        buf.write(v);
      }
    }
    return buf.toString();
  }

  static List<Map<String, Object?>> _extractDiffSummaries(
    List<Map<String, Object?>> entries, {
    required bool includeContent,
    required int maxChars,
  }) {
    final diffs = <Map<String, Object?>>[];
    var seq = 0;
    for (final entry in entries) {
      final content = entry['content'];
      if (content is! List) continue;
      for (final item in content) {
        if (item is! Map) continue;
        if (item['type'] != 'diff') continue;
        final path = (item['path'] as String?) ?? '';
        final oldText = item['oldText'] as String?;
        final newText = (item['newText'] as String?) ?? '';
        final map = <String, Object?>{
          'id': 'diff_${++seq}',
          if (entry['id'] != null) 'toolCallId': entry['id'],
          'path': path,
          'displayPath': path.isNotEmpty ? p.basename(path) : '',
          'status': oldText == null ? 'added' : 'modified',
        };
        if (includeContent) {
          final (oldT, oldTrunc) = _truncate(oldText ?? '', maxChars);
          final (newT, newTrunc) = _truncate(newText, maxChars);
          map['oldText'] = oldText == null ? null : oldT;
          map['newText'] = newT;
          if (oldTrunc || newTrunc) map['truncated'] = true;
        }
        diffs.add(map);
      }
    }
    return diffs;
  }

  static bool _matchesAllTokens(String haystackLower, List<String> tokens) {
    for (final token in tokens) {
      if (!haystackLower.contains(token)) return false;
    }
    return true;
  }

  static String _buildSnippet(String text, String firstTokenLower) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final idx = clean.toLowerCase().indexOf(firstTokenLower);
    if (idx < 0 || clean.length <= 160) {
      return clean.length <= 160 ? clean : '${clean.substring(0, 159)}…';
    }
    final start = (idx - 50).clamp(0, clean.length);
    final end = (start + 160).clamp(start, clean.length);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < clean.length ? '…' : '';
    return '$prefix${clean.substring(start, end)}$suffix';
  }

  static (String, bool) _truncate(String input, int maxChars) {
    if (input.length <= maxChars) return (input, false);
    return ('${input.substring(0, maxChars)}\n…[truncated]', true);
  }

}
