part of 'pda_relay_host_bridge.dart';

extension _PdaRelayHostBridgeRpc on PdaRelayHostBridge {
  Future<void> _handleSessionCreate(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    try {
      final agentId = (env.payload['agentId'] as String?)?.trim();
      final projectId = (env.payload['projectId'] as String?)?.trim();
      final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
      final title = (env.payload['title'] as String?)?.trim();
      final modelId = (env.payload['modelId'] as String?)?.trim();
      final rawThoughtLevel = (env.payload['thoughtLevel'] as String?)?.trim();
      final rawReasoningEffort =
          (env.payload['reasoningEffort'] as String?)?.trim();
      final effectiveThoughtLevel =
          (rawReasoningEffort != null && rawReasoningEffort.isNotEmpty)
          ? rawReasoningEffort
          : ((rawThoughtLevel != null && rawThoughtLevel.isNotEmpty)
                ? rawThoughtLevel
                : null);
      final initialPrompt = (env.payload['initialPrompt'] as String?)?.trim();
      final senderDeviceName =
          (env.payload['senderDeviceName'] as String?)?.trim();
      final parentSessionId =
          (env.payload['parentSessionId'] as String?)?.trim();
      final rawParentNodeId = (env.payload['parentNodeId'] as String?)?.trim();
      final effectiveParentNodeId =
          (rawParentNodeId != null && localIdentity.isRemote(rawParentNodeId))
          ? rawParentNodeId
          : null;
      final explicitNotify = env.payload['notifyParentOnComplete'] is bool
          ? env.payload['notifyParentOnComplete']! as bool
          : null;
      final effectiveParentSessionId =
          parentSessionId != null && parentSessionId.isNotEmpty
          ? parentSessionId
          : null;
      final notifyParentOnComplete =
          explicitNotify ??
          (initialPrompt != null &&
              initialPrompt.isNotEmpty &&
              effectiveParentSessionId != null);
      final modeId = (env.payload['modeId'] as String?)?.trim();
      final bypassPermissions =
          env.payload['bypassPermissions'] == true ||
          modeId == 'bypass-permissions' ||
          modeId == 'bypassPermissions';

      final created = await localAcpd.createSession(
        agentId: agentId != null && agentId.isNotEmpty ? agentId : null,
        projectId: projectId != null && projectId.isNotEmpty ? projectId : null,
        workspacePath: workspacePath != null && workspacePath.isNotEmpty
            ? workspacePath
            : null,
        title: title != null && title.isNotEmpty ? title : null,
        modelId: modelId != null && modelId.isNotEmpty ? modelId : null,
        thoughtLevel: effectiveThoughtLevel,
        bypassPermissions: bypassPermissions,
        parentSessionId: effectiveParentSessionId,
        parentNodeId: effectiveParentNodeId,
        notifyParentOnComplete: notifyParentOnComplete,
      );

      _relayedSessions.add(created.id);
      var dispatched = false;
      if (initialPrompt != null && initialPrompt.isNotEmpty) {
        await localAcpd.sendPrompt(
          sessionId: created.id,
          prompt: initialPrompt,
          senderDeviceName:
              (senderDeviceName != null && senderDeviceName.isNotEmpty)
              ? senderDeviceName
              : null,
          sourceNodeId: effectiveParentNodeId,
          sourceSessionId: effectiveParentSessionId,
          notifyParentOnComplete: notifyParentOnComplete ? true : null,
        );
        dispatched = true;
      }
      sendNodeInventory();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'session_created',
        'sessionId': created.id,
        'dispatched': dispatched,
        'session': PdaRelayHostBridge._stampSessionJson(
          created,
          getLocalNodeId().trim(),
        ),
      });
    } catch (err) {
      _sendError(corr, 'session_create_failed', err.toString());
    }
  }

  void _handleSessionSubscribe(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      _sendError(corr, 'invalid_payload', 'session.subscribe requires sessionId.');
      return;
    }
    _relayedSessions.add(sessionId);
    if (_catalogBridge.tryHandleSubscribeReplay(env)) {
      return;
    }
    final forwardPayload = Map<String, Object?>.of(env.payload)
      ..remove('fromSeq');
    _forwardPayloadToLocalEnsuringHydrated(
      localAcpd: localAcpd,
      sessionId: sessionId,
      type: env.type,
      corr: corr,
      payload: forwardPayload,
      trackCorrelation: true,
    );
  }

  void _handleSessionUnsubscribe(HubEnvelope env) {
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isNotEmpty) {
      _relayedSessions.remove(sessionId);
      _catalogBridge.evictSession(sessionId);
    }
    _forwardDirectToLocal(env, trackCorrelation: false);
  }

  void _handleSessionEntriesPage(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;
    _catalogBridge.handleEntriesPage(env);
  }

  void _handleSessionEntryDetailGet(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;
    _catalogBridge.handleEntryDetailGet(env);
  }

  void _handleSessionDiffsRead(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;
    _catalogBridge.handleSessionDiffsRead(env);
  }

  Future<void> _handlePromptSend(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      _sendError(corr, 'invalid_payload', 'prompt.send requires sessionId.');
      return;
    }
    _relayedSessions.add(sessionId);

    final payload = Map<String, Object?>.of(env.payload);
    if (!payload.containsKey('mcpServers')) {
      final servers = await localAcpd.resolveMcpServers(sessionId);
      if (_disposed) return;
      if (servers.isNotEmpty) {
        payload['mcpServers'] = servers;
      }
    }
    if (localAcpd.sessionStore.hasSession(sessionId) &&
        !localAcpd.isSessionHydrated(sessionId)) {
      try {
        await localAcpd.ensureSessionHydrated(sessionId);
      } catch (err) {
        if (_disposed) return;
        _sendError(corr, 'session_hydrate_failed', err.toString());
        return;
      }
      if (_disposed) return;
    }
    _forwardPayloadToLocal(
      localAcpd: localAcpd,
      type: HubMessageType.promptSend,
      corr: corr,
      payload: payload,
      trackCorrelation: true,
    );
  }

  void _handlePromptQueueControl(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final action = (env.payload['action'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty || action.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'prompt.queue.control requires sessionId and action.',
      );
      return;
    }
    _forwardDirectToLocal(env, trackCorrelation: true);
  }

  Future<void> _handleBranchPromptForward(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isNotEmpty) {
      _relayedSessions.add(sessionId);
    }
    final payload = Map<String, Object?>.of(env.payload);
    if (sessionId.isNotEmpty && !payload.containsKey('mcpServers')) {
      final isBranchSend = env.type == HubMessageType.sessionBranchSend;
      final rawBranchId = isBranchSend
          ? (payload['branchId'] as String?)?.trim()
          : null;
      var readOnlyBranch = true;
      if (isBranchSend) {
        readOnlyBranch = payload['bypassPermissions'] != true;
      } else {
        final rawTargets = payload['targets'];
        if (rawTargets is List &&
            rawTargets.any(
              (item) => item is Map && item['bypassPermissions'] == true,
            )) {
          readOnlyBranch = false;
        }
      }
      final servers = await localAcpd.resolveMcpServers(
        sessionId,
        branchId: (rawBranchId != null && rawBranchId.isNotEmpty)
            ? rawBranchId
            : null,
        includePlan: false,
        readOnlyBranch: readOnlyBranch,
      );
      if (_disposed) return;
      if (servers.isNotEmpty) {
        payload['mcpServers'] = servers;
      }
    }
    if (sessionId.isNotEmpty &&
        localAcpd.sessionStore.hasSession(sessionId) &&
        !localAcpd.isSessionHydrated(sessionId)) {
      try {
        await localAcpd.ensureSessionHydrated(sessionId);
      } catch (err) {
        if (_disposed) return;
        _sendError(corr, 'session_hydrate_failed', err.toString());
        return;
      }
      if (_disposed) return;
    }
    _forwardPayloadToLocal(
      localAcpd: localAcpd,
      type: env.type,
      corr: corr,
      payload: payload,
      trackCorrelation: true,
    );
  }

  Future<void> _handleSessionShell(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    final command = (env.payload['command'] as String?)?.trim() ?? '';
    final sharedWithAgent = env.payload['sharedWithAgent'] is bool
        ? env.payload['sharedWithAgent']! as bool
        : true;
    if (sessionId.isEmpty || command.isEmpty) {
      _sendError(
        corr,
        'invalid_payload',
        'session.shell requires sessionId and command.',
      );
      return;
    }
    _relayedSessions.add(sessionId);
    try {
      String? wsPath;
      final sessions =
          localAcpd.localNode?.sessions ?? const <HubRemoteSession>[];
      for (final s in sessions) {
        if (s.id == sessionId && s.workspacePath.trim().isNotEmpty) {
          wsPath = s.workspacePath.trim();
          break;
        }
      }
      await localAcpd.runLocalShellCommand(
        sessionId: sessionId,
        command: command,
        sharedWithAgent: sharedWithAgent,
        workspacePath: wsPath,
      );
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'shell_completed',
      });
    } catch (err) {
      _sendError(corr, 'shell_failed', err.toString());
    }
  }

  void _handleNodeSessionsList(HubEnvelope env) {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    final rawLimit = env.payload['limit'];
    final rawOffset = env.payload['offset'];
    final limit = rawLimit is num
        ? rawLimit.toInt().clamp(1, 200)
        : PdaRelayHostBridge.defaultInventorySessionLimit;
    final offset = rawOffset is num ? rawOffset.toInt().clamp(0, 1000000) : 0;
    final projectFilter = (env.payload['projectId'] as String?)?.trim() ?? '';
    final query = (env.payload['query'] as String?)?.trim().toLowerCase() ?? '';

    final all = localAcpd.localNode?.sessions ?? const <HubRemoteSession>[];
    final filtered = <HubRemoteSession>[];
    for (final s in all) {
      if (projectFilter.isNotEmpty && s.projectId != projectFilter) continue;
      if (query.isNotEmpty) {
        final matches =
            s.title.toLowerCase().contains(query) ||
            s.agentId.toLowerCase().contains(query) ||
            s.workspacePath.toLowerCase().contains(query);
        if (!matches) continue;
      }
      filtered.add(s);
    }

    final total = filtered.length;
    final safeStart = offset > total ? total : offset;
    final safeEnd = (safeStart + limit) > total ? total : (safeStart + limit);
    final nodeId = getLocalNodeId().trim();
    final page = filtered
        .sublist(safeStart, safeEnd)
        .map((s) => PdaRelayHostBridge._stampSessionJson(s, nodeId))
        .toList(growable: false);

    _sendAck(corr, <String, Object?>{
      'ok': true,
      'sessions': page,
      'totalCount': total,
      'limit': limit,
      'offset': safeStart,
      'hasMore': safeEnd < total,
      'nextOffset': safeEnd,
    });
  }

  Future<void> _handleNodeSkillsList(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    final agentId = (env.payload['agentId'] as String?)?.trim();
    try {
      final skills = await listLocalSkills(
        workspacePath: workspacePath != null && workspacePath.isNotEmpty
            ? workspacePath
            : null,
      );
      final commands = availableCommandsForLocal(
        agentId: agentId != null && agentId.isNotEmpty ? agentId : null,
      );
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'skills': skills.map((s) => s.toJson()).toList(growable: false),
        'commands': commands.map((c) => c.toJson()).toList(growable: false),
      });
    } catch (err) {
      _sendError(corr, 'skills_list_failed', err.toString());
    }
  }

  Future<void> _handleNodeFileRead(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    final rawPath = (env.payload['path'] as String?)?.trim() ?? '';
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    final maxBytes = env.payload['maxBytes'] is num
        ? (env.payload['maxBytes']! as num).toInt().clamp(
            1024,
            PdaRelayHostBridge.hardMaxRemoteFileReadBytes,
          )
        : 6 * 1024 * 1024;
    if (rawPath.isEmpty) {
      _sendError(corr, 'invalid_payload', 'File path is required.');
      return;
    }

    try {
      final resolved = _resolveSafeWorkspacePath(
        localAcpd: localAcpd,
        rawPath: rawPath,
        workspacePath: workspacePath,
      );
      if (resolved == null) {
        _sendError(
          corr,
          'forbidden_path',
          'Requested file path is outside this phone node workspace boundary.',
        );
        return;
      }
      final file = File(resolved);
      if (!file.existsSync()) {
        _sendAck(corr, <String, Object?>{
          'ok': true,
          'file': HubRemoteFileReadResult(
            path: rawPath,
            resolvedPath: resolved,
            exists: false,
            isBinary: false,
            mimeType: 'application/octet-stream',
            error: 'File not found on mobile node: $resolved',
          ).toJson(),
        });
        return;
      }

      final stat = file.statSync();
      if (stat.size > maxBytes) {
        _sendAck(corr, <String, Object?>{
          'ok': true,
          'file': HubRemoteFileReadResult(
            path: rawPath,
            resolvedPath: resolved,
            exists: true,
            isBinary: true,
            mimeType: 'application/octet-stream',
            byteSize: stat.size,
            truncated: true,
            modifiedAtMs: stat.modified.millisecondsSinceEpoch,
            error:
                'Remote file exceeds transfer limit (${(stat.size / (1024 * 1024)).toStringAsFixed(1)} MB).',
          ).toJson(),
        });
        return;
      }

      final bytes = await file.readAsBytes();
      final isBinary = _looksBinary(bytes);
      final text = isBinary ? null : utf8.decode(bytes, allowMalformed: true);
      final mimeType = isBinary
          ? PdaRemoteMediaCache.sniffImageMimeType(bytes, fallbackPath: resolved)
          : 'text/plain';

      _sendAck(corr, <String, Object?>{
        'ok': true,
        'file': HubRemoteFileReadResult(
          path: rawPath,
          resolvedPath: resolved,
          exists: true,
          isBinary: isBinary,
          mimeType: mimeType,
          byteSize: bytes.length,
          truncated: false,
          text: text,
          error: isBinary
              ? 'Binary file payloads are forbidden over WebSocket JSON; stream raw bytes over HTTP GET /v1/nodes/{nodeId}/files/raw instead.'
              : null,
          modifiedAtMs: stat.modified.millisecondsSinceEpoch,
        ).toJson(),
      });
    } catch (err) {
      _sendError(corr, 'file_read_failed', err.toString());
    }
  }

  /// Handles a Hub `node.file.stream.pull` trigger by streaming raw file bytes
  /// (`path` or `entry_asset` up to `kMaxFileStreamBytes` = `64 MiB`) directly
  /// to the Hub HTTP producer endpoint without Base64-over-WS encoding.
  Future<void> _handleNodeFileStreamPull(HubEnvelope env) async {
    final rawStreamId = (env.payload['streamId'] as String?)?.trim() ?? '';
    if (rawStreamId.isEmpty) return;

    void reportStreamError(
      String code,
      String message,
      int statusCode, {
      String? etag,
    }) {
      sendEnvelope(
        HubEnvelope(
          type: HubMessageType.nodeFileStreamError,
          nodeId: getLocalNodeId().trim(),
          payload: <String, Object?>{
            'streamId': rawStreamId,
            'code': code,
            'message': message,
            'statusCode': statusCode,
            if (etag != null && etag.isNotEmpty) 'etag': etag,
          },
        ),
      );
    }

    late final NodeFileStreamPullRequest req;
    try {
      req = NodeFileStreamPullRequest.fromJson(env.payload);
    } on FormatException catch (err) {
      reportStreamError(
        'invalid_payload',
        'Invalid node.file.stream.pull payload: ${err.message}',
        400,
      );
      return;
    }

    final localAcpd = getLocalAcpd();
    final uploader = uploadNodeFileStream;
    final nodeId = getLocalNodeId().trim();
    if (localAcpd == null || uploader == null || nodeId.isEmpty) {
      reportStreamError(
        'node_unavailable',
        'Mobile relay node is not ready to stream files.',
        503,
      );
      return;
    }

    switch (req.source) {
      case EntryAssetFileStreamSource():
        await _catalogBridge.handleEntryAssetStreamPull(
          source: req.source as EntryAssetFileStreamSource,
          streamId: req.streamId,
          ifNoneMatch: req.ifNoneMatch,
          uploader: uploader,
          reportError: reportStreamError,
        );
        return;
      case PathFileStreamSource(:final path, :final workspacePath):
        try {
          final resolved = _resolveSafeWorkspacePath(
            localAcpd: localAcpd,
            rawPath: path,
            workspacePath: workspacePath,
          );
          if (resolved == null) {
            reportStreamError(
              'forbidden_path',
              'Requested file path is outside this phone node workspace boundary.',
              403,
            );
            return;
          }
          final file = File(resolved);
          if (!file.existsSync()) {
            reportStreamError(
              'not_found',
              'File not found on mobile node: $resolved',
              404,
            );
            return;
          }
          final stat = file.statSync();
          if (stat.size > kMaxFileStreamBytes) {
            reportStreamError(
              'file_too_large',
              'Remote file exceeds 64 MiB stream limit.',
              413,
            );
            return;
          }

          final etag = '"${stat.size}-${stat.modified.millisecondsSinceEpoch}"';
          if (req.ifNoneMatch != null &&
              req.ifNoneMatch!.isNotEmpty &&
              PdaRemoteMediaCache.etagMatchesIfNoneMatch(
                req.ifNoneMatch!,
                etag,
              )) {
            reportStreamError(
              'not_modified',
              'Not Modified',
              HttpStatus.notModified,
              etag: etag,
            );
            return;
          }

          RandomAccessFile? raf;
          var headerBytes = const <int>[];
          try {
            raf = await file.open();
            headerBytes = await raf.read(16);
          } finally {
            await raf?.close();
          }
          final contentType = PdaRemoteMediaCache.sniffImageMimeType(
            headerBytes,
            fallbackPath: resolved,
          );
          await uploader(
            nodeId: nodeId,
            streamId: req.streamId,
            body: file.openRead(),
            contentType: contentType,
            contentLength: stat.size,
            etag: etag,
          );
        } catch (err) {
          reportStreamError('stream_failed', err.toString(), 502);
        }
    }
  }

  Future<void> _handleNodeFileWrite(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;

    final rawPath = (env.payload['path'] as String?)?.trim() ?? '';
    final workspacePath = (env.payload['workspacePath'] as String?)?.trim();
    final text = env.payload['text'] is String
        ? env.payload['text']! as String
        : null;
    if (rawPath.isEmpty || text == null) {
      _sendError(
        corr,
        'invalid_payload',
        'node.file.write requires path and text.',
      );
      return;
    }

    try {
      final resolved = _resolveSafeWorkspacePath(
        localAcpd: localAcpd,
        rawPath: rawPath,
        workspacePath: workspacePath,
      );
      if (resolved == null) {
        _sendError(
          corr,
          'forbidden_path',
          'Requested file path is outside this phone node workspace boundary.',
        );
        return;
      }
      final file = File(resolved);
      if (!file.parent.existsSync()) {
        await file.parent.create(recursive: true);
      }
      await file.writeAsString(text, flush: true);
      final stat = file.statSync();
      _sendAck(corr, <String, Object?>{
        'ok': true,
        'detail': 'file_written',
        'modifiedAtMs': stat.modified.millisecondsSinceEpoch,
      });
    } catch (err) {
      _sendError(corr, 'file_write_failed', err.toString());
    }
  }

  Future<void> _handleNodeMcpCall(HubEnvelope env) async {
    final corr = env.correlationId ?? env.id;
    final toolName = (env.payload['toolName'] as String?)?.trim() ?? '';
    if (toolName.isEmpty) {
      _sendError(corr, 'invalid_payload', 'node.mcp.call requires toolName.');
      return;
    }
    final rawArgs = env.payload['args'];
    final args = rawArgs is Map
        ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final callerSessionId = (env.payload['callerSessionId'] as String?)?.trim();
    final callerBranchId = (env.payload['callerBranchId'] as String?)?.trim();
    final rawCallerNodeId = (env.payload['callerNodeId'] as String?)?.trim();
    final effectiveCallerNodeId =
        (rawCallerNodeId != null && localIdentity.isRemote(rawCallerNodeId))
        ? rawCallerNodeId
        : null;
    final rawChain = env.payload['delegationChain'];
    final delegationChain = rawChain is List
        ? rawChain.whereType<String>().toList(growable: false)
        : const <String>[];

    final sw = Stopwatch()..start();
    try {
      final McpToolResult? resp;
      if (PdaPhoneUseMcpExtension.isPhoneUseTool(toolName)) {
        final puExt = getPhoneUseMcpExtension?.call();
        if (puExt == null || !puExt.isEnabled) {
          resp = McpToolResult.error(
            HttpStatus.forbidden,
            'Phone Use is disabled in Polyglot PDA Settings.',
          );
        } else {
          resp = await puExt.executeRemoteTool(toolName: toolName, args: args);
        }
      } else {
        resp = await getMcpRouter().invokeToolDirect(
          toolName: toolName,
          args: args,
          context: McpCallContext(
            localNodeId: localIdentity.effectiveNodeId,
            callerNodeId: effectiveCallerNodeId,
            callerSessionId:
                (callerSessionId != null && callerSessionId.isNotEmpty)
                ? callerSessionId
                : null,
            callerBranchId:
                (callerBranchId != null && callerBranchId.isNotEmpty)
                ? callerBranchId
                : null,
            delegationChain: delegationChain,
            allowRemoteRouting: false,
          ),
        );
      }
      sw.stop();
      if (resp == null) {
        _sendError(corr, 'unknown_tool', 'Unknown Polyglot MCP tool: $toolName');
        return;
      }
      if (resp.isSuccess && PdaRelayHostBridge._kInventoryMutatingMcpTools.contains(toolName)) {
        sendNodeInventory();
      }
      PdaDiagnosticsLog.instance.record(
        resp.isSuccess ? PdaLogLevel.debug : PdaLogLevel.warn,
        'relay',
        'Remote MCP $toolName -> status=${resp.statusCode} (${sw.elapsedMilliseconds}ms)',
        detail: resp.isSuccess ? null : resp.body['error']?.toString(),
      );
      _sendAck(corr, <String, Object?>{
        'ok': resp.isSuccess,
        'statusCode': resp.statusCode,
        'body': resp.body,
      });
    } catch (err) {
      sw.stop();
      _sendError(corr, 'mcp_call_failed', err.toString());
    }
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  LocalAcpdService? _requireReadyLocal(String? corr) {
    if (!isShareEnabled()) {
      _sendError(
        corr,
        'node_disabled',
        'Phone Relay Node mode is disabled in Polyglot PDA Settings.',
      );
      return null;
    }
    final localAcpd = getLocalAcpd();
    if (localAcpd == null || !localAcpd.isAvailable) {
      _sendError(
        corr,
        'engine_unavailable',
        'On-device acpd-ffi engine is unavailable on this phone.',
      );
      return null;
    }
    return localAcpd;
  }

  void _forwardDirectToLocal(HubEnvelope env, {required bool trackCorrelation}) {
    final corr = env.correlationId ?? env.id;
    final localAcpd = _requireReadyLocal(corr);
    if (localAcpd == null) return;
    final sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isNotEmpty &&
        env.type != HubMessageType.sessionUnsubscribe) {
      _relayedSessions.add(sessionId);
    }
    if (sessionId.isNotEmpty &&
        env.type != HubMessageType.sessionUnsubscribe &&
        env.type != HubMessageType.promptCancel) {
      _forwardPayloadToLocalEnsuringHydrated(
        localAcpd: localAcpd,
        sessionId: sessionId,
        type: env.type,
        corr: corr,
        payload: Map<String, Object?>.of(env.payload),
        trackCorrelation: trackCorrelation,
      );
      return;
    }
    _forwardPayloadToLocal(
      localAcpd: localAcpd,
      type: env.type,
      corr: corr,
      payload: Map<String, Object?>.of(env.payload),
      trackCorrelation: trackCorrelation,
    );
  }

  void _forwardPayloadToLocalEnsuringHydrated({
    required LocalAcpdService localAcpd,
    required String sessionId,
    required String type,
    required String? corr,
    required Map<String, Object?> payload,
    required bool trackCorrelation,
  }) {
    if (localAcpd.isSessionHydrated(sessionId) ||
        !localAcpd.sessionStore.hasSession(sessionId)) {
      _forwardPayloadToLocal(
        localAcpd: localAcpd,
        type: type,
        corr: corr,
        payload: payload,
        trackCorrelation: trackCorrelation,
      );
      return;
    }
    unawaited(
      localAcpd
          .ensureSessionHydrated(sessionId)
          .then((_) {
            if (_disposed) return;
            _forwardPayloadToLocal(
              localAcpd: localAcpd,
              type: type,
              corr: corr,
              payload: payload,
              trackCorrelation: trackCorrelation,
            );
          })
          .catchError((Object err) {
            if (_disposed) return;
            _sendError(corr, 'session_hydrate_failed', err.toString());
          }),
    );
  }

  void _forwardPayloadToLocal({
    required LocalAcpdService localAcpd,
    required String type,
    required String? corr,
    required Map<String, Object?> payload,
    required bool trackCorrelation,
  }) {
    if (payload.containsKey('nodeId')) {
      payload['nodeId'] = kLocalPhoneNodeId;
    }
    if (trackCorrelation && corr != null && corr.isNotEmpty) {
      _forwardedCorrelationIds.add(corr);
    }
    final forwarded = HubEnvelope(
      type: type,
      id: corr != null && corr.isNotEmpty ? corr : null,
      nodeId: kLocalPhoneNodeId,
      correlationId: corr,
      payload: payload,
    );
    final ok = localAcpd.sendEnvelope(forwarded);
    if (!ok) {
      if (corr != null) {
        _forwardedCorrelationIds.remove(corr);
      }
      _sendError(
        corr,
        'local_send_failed',
        'Failed to dispatch $type to on-device acpd-ffi engine.',
      );
    }
  }

  void _sendAck(String? correlationId, Map<String, Object?> payload) {
    final localNodeId = getLocalNodeId().trim();
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.ack,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: correlationId,
        payload: payload,
      ),
    );
  }

  void _sendError(String? correlationId, String code, String message) {
    PdaDiagnosticsLog.instance.warn(
      'relay',
      'Host RPC error ($code): $message',
    );
    final localNodeId = getLocalNodeId().trim();
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.error,
        nodeId: localNodeId.isNotEmpty ? localNodeId : null,
        correlationId: correlationId,
        payload: <String, Object?>{'code': code, 'message': message},
      ),
    );
  }


  String? _resolveSafeWorkspacePath({
    required LocalAcpdService localAcpd,
    required String rawPath,
    String? workspacePath,
  }) {
    final allowedRoots = <String>[];
    final wsDir = localAcpd.diagnostics.workspacesDir.trim();
    if (wsDir.isNotEmpty) allowedRoots.add(wsDir);
    final localNode = localAcpd.localNode;
    if (localNode != null) {
      for (final proj in localNode.projects) {
        if (proj.rootPath.trim().isNotEmpty) {
          allowedRoots.add(proj.rootPath.trim());
        }
      }
      for (final s in localNode.sessions) {
        if (s.workspacePath.trim().isNotEmpty) {
          allowedRoots.add(s.workspacePath.trim());
        }
      }
    }
    return WorkspacePathGuard.resolveSafePath(
      allowedRoots: allowedRoots,
      rawPath: rawPath,
      workspacePath: workspacePath,
    );
  }

  static bool _looksBinary(List<int> bytes) {
    final limit = bytes.length < 4096 ? bytes.length : 4096;
    for (var i = 0; i < limit; i++) {
      if (bytes[i] == 0) return true;
    }
    return false;
  }

}
