part of 'pda_mcp_server.dart';

/// `polyglot_app` JSON-RPC routing, node/project listing, and remote
/// forwarding helpers for [PdaMcpServer].
extension _PdaMcpAppDispatch on PdaMcpServer {
  Future<Map<String, Object?>> _dispatchAppRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
    String? callerSessionId,
  }) async {
    switch (method) {
      case 'initialize':
        final requestedVersion = params['protocolVersion'];
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : '2025-06-18',
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': PdaMcpServer.appServerName,
              'version': delegate.appVersion,
            },
            'instructions': buildAppServerInstructions(),
          },
        };

      case 'ping':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        };

      case 'tools/list':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'tools': _effectiveAppToolDefinitions},
        };

      case 'tools/call':
        final toolName = params['name'] as String?;
        final rawArgs = params['arguments'];
        final args = rawArgs is Map<Object?, Object?>
            ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
            : const <String, Object?>{};
        return _handleAppToolCall(
          id: id,
          toolName: toolName,
          args: args,
          callerSessionId: callerSessionId,
        );

      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  Future<Map<String, Object?>> _handleAppToolCall({
    required Object id,
    required String? toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    if (toolName == null || toolName.trim().isEmpty) {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };
    }

    final cleanName = toolName.trim();
    final sw = Stopwatch()..start();
    final PdaMcpToolResult? result = await _executeAppTool(
      toolName: cleanName,
      args: args,
      callerSessionId: callerSessionId,
    );
    sw.stop();

    if (result == null) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'MCP app call unknown tool: $cleanName',
      );
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };
    }

    PdaDiagnosticsLog.instance.record(
      result.isSuccess ? PdaLogLevel.debug : PdaLogLevel.warn,
      'local',
      'MCP $cleanName -> status=${result.statusCode} (${sw.elapsedMilliseconds}ms)',
      detail: result.isSuccess ? null : result.body['error']?.toString(),
    );

    return <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': <String, Object?>{
        'isError': !result.isSuccess,
        'content': <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': jsonEncode(result.body)},
        ],
      },
    };
  }

  Future<PdaMcpToolResult?> _executeAppTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
    bool allowRemoteRouting = true,
  }) async {
    if (toolName == 'polyglot_list_nodes') {
      return PdaMcpToolResult.ok(_describeNodes());
    }

    final isRemoteCaller =
        !allowRemoteRouting ||
        (callerNodeId != null && callerNodeId.trim().isNotEmpty);

    if (toolName == kToolExternalMcpSearch ||
        toolName == kToolExternalMcpCall ||
        toolName == kToolExternalMcpConfigure) {
      if (isRemoteCaller) {
        return PdaMcpToolResult(
          statusCode: HttpStatus.forbidden,
          body: const <String, Object?>{
            'ok': false,
            'code': 'remote_external_mcp_forbidden',
            'error':
                'External MCP keyring tools are local-only and cannot be invoked by remote callers.',
          },
        );
      }
      if (externalMcpController != null) {
        return _handleExternalMcpTool(
          toolName: toolName,
          args: args,
          callerNodeId: callerNodeId,
          callerSessionId: callerSessionId,
        );
      }
    }

    final explicitNodeId = args['nodeId'] is String
        ? (args['nodeId']! as String).trim()
        : '';

    // Cross-node merged convenience modes for listing/searching sessions.
    if (allowRemoteRouting && explicitNodeId.toLowerCase() == 'all') {
      if (toolName == 'polyglot_list_sessions') {
        return _listAllNodesSessions(args);
      }
      if (toolName == 'polyglot_search_sessions') {
        return _searchAllNodesSessions(args, callerSessionId: callerSessionId);
      }
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument nodeId="all" is only supported for polyglot_list_sessions '
        'and polyglot_search_sessions.',
      );
    }

    // Explicit remote target node -> forward via Relay Hub `node.mcp.call`.
    if (allowRemoteRouting &&
        delegate.localNodeIdentity.isRemote(explicitNodeId)) {
      return _forwardToRemoteNode(
        nodeId: explicitNodeId,
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId,
      );
    }

    // Smart auto-routing: when `nodeId` is omitted and the caller supplies a
    // sessionId that belongs to an online remote node (not present locally),
    // automatically forward to that remote node.
    if (allowRemoteRouting &&
        explicitNodeId.isEmpty &&
        _isSessionScopedTool(toolName)) {
      final targetSid = _extractSessionIdArg(args);
      if (targetSid != null && !_hasLocalSession(targetSid)) {
        final isLocalTaxonomyFile =
            _taxonomyHandler != null &&
            toolName == PdaTaxonomyMcpToolNames.fileSession;
        final inferredNodeId = _inferRemoteNodeForSession(
          targetSid,
          allowSingleOnlineFallback: !isLocalTaxonomyFile,
          requireOnlineAndConnected: isLocalTaxonomyFile,
        );
        if (inferredNodeId != null) {
          return _forwardToRemoteNode(
            nodeId: inferredNodeId,
            toolName: toolName,
            args: args,
            callerSessionId: callerSessionId,
          );
        }
      }
    }

    // Local phone execution.
    if (_taxonomyHandler != null &&
        PdaMcpTaxonomyHandler.isTaxonomyTool(toolName)) {
      return _taxonomyHandler.handleToolCall(
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId,
      );
    }
    if (_kbHandler != null && PdaMcpKbHandler.isKbTool(toolName)) {
      return _kbHandler.handleToolCall(
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId,
      );
    }

    switch (toolName) {
      case 'polyglot_list_projects':
      case 'polyglot_list_folders':
        return _listLocalProjects();
      case 'polyglot_add_project':
      case 'polyglot_add_folder':
        return _addLocalProject(args);
      case 'polyglot_list_sessions':
        return _listLocalSessions(args);
      case 'polyglot_create_session':
        return _createLocalSession(
          args,
          callerNodeId: callerNodeId,
          callerSessionId: callerSessionId,
        );
      case 'polyglot_update_session':
        return _updateLocalSession(args);
      case 'polyglot_delete_session':
        return _deleteLocalSession(args);
      case 'polyglot_read_session':
        return _readLocalSession(
          args,
          callerNodeId: callerNodeId,
          callerSessionId: callerSessionId,
          isRemoteCaller: isRemoteCaller,
        );
      case 'polyglot_search_sessions':
        return _searchLocalSessions(args);
      case 'polyglot_read_session_diffs':
        return _readLocalSessionDiffs(args);
      case 'polyglot_send_to_session':
        return _sendToLocalSession(
          args,
          callerNodeId: callerNodeId,
          callerSessionId: callerSessionId,
          isRemoteCaller: isRemoteCaller,
        );
      case 'polyglot_set_reasoning_effort':
        return _handleReasoningEffort(
          args,
          nodeId: kLocalPhoneNodeId,
          callerSessionId: callerSessionId,
        );
      case 'polyglot_set_ui_mode':
        return _setLocalUiMode(args);
      case 'polyglot_update_project':
      case 'polyglot_update_folder':
      case 'polyglot_remove_project':
      case 'polyglot_remove_folder':
      case 'polyglot_list_worktrees':
      case 'polyglot_create_worktree':
      case 'polyglot_branch_fanout':
      case 'polyglot_branch_return':
      case 'polyglot_branch_peek':
        return PdaMcpToolResult.error(
          HttpStatus.notImplemented,
          '"$toolName" is only available on Desktop Polyglot nodes. '
          'Call polyglot_list_nodes and pass a remote desktop nodeId.',
        );
      default:
        return null;
    }
  }

  Future<PdaMcpToolResult> _handleExternalMcpTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
  }) async {
    final controller = externalMcpController!;
    final trimmedNode = callerNodeId?.trim() ?? '';
    final effectiveNodeId = trimmedNode.isNotEmpty
        ? trimmedNode
        : delegate.localNodeIdentity.effectiveNodeId;
    final trimmedSession = callerSessionId?.trim();
    final hasSession = trimmedSession != null && trimmedSession.isNotEmpty;

    // Resolve privilege and provider metadata strictly from trusted host state;
    // never read `bypassPermissions` or `approvalToken` from agent arguments.
    final callerMeta = hasSession
        ? delegate.resolveLocalSessionCallerMeta(trimmedSession)
        : (providerId: null, bypassPermissions: false);

    final ExternalMcpDispatchResult dispatchResult;
    if (toolName == kToolExternalMcpSearch) {
      dispatchResult = await controller.dispatcher.handleSearch(
        callerNodeId: effectiveNodeId,
        callerSessionId: hasSession ? trimmedSession : null,
        callerProviderId: callerMeta.providerId,
        callerBypassPermissions: callerMeta.bypassPermissions,
        args: args,
      );
    } else if (toolName == kToolExternalMcpConfigure) {
      dispatchResult = await controller.dispatcher.handleConfigure(
        callerNodeId: effectiveNodeId,
        callerSessionId: hasSession ? trimmedSession : null,
        callerProviderId: callerMeta.providerId,
        callerBypassPermissions: callerMeta.bypassPermissions,
        args: args,
        requestConfigureApproval:
            controller.hasInteractiveConfigureApprovalHandler
            ? (challenge) => controller.requestConfigureApproval(
                challenge: challenge,
                callerSessionId: hasSession ? trimmedSession : null,
              )
            : null,
      );
    } else {
      dispatchResult = await controller.dispatcher.handleCall(
        callerNodeId: effectiveNodeId,
        callerSessionId: hasSession ? trimmedSession : null,
        callerProviderId: callerMeta.providerId,
        callerBypassPermissions: callerMeta.bypassPermissions,
        args: args,
        requestApproval: controller.hasInteractiveApprovalHandler
            ? (challenge) => controller.requestApproval(
                challenge: challenge,
                callerSessionId: hasSession ? trimmedSession : null,
              )
            : null,
      );
    }
    return PdaMcpToolResult(
      statusCode: dispatchResult.statusCode,
      body: dispatchResult.body,
    );
  }

  Future<PdaMcpToolResult> _setLocalUiMode(Map<String, Object?> args) async {
    final rawMode = args['mode'];
    if (rawMode is! String || rawMode.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" is required and must be "room" or "studio".',
      );
    }
    final normalizedMode = rawMode.trim().toLowerCase();
    if (normalizedMode != 'room' && normalizedMode != 'studio') {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "room" or "studio".',
      );
    }

    final rawForce = args['force'];
    if (rawForce != null && rawForce is! bool) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "force" must be a boolean when provided.',
      );
    }

    final payload = await delegate.setUiModeFromMcp(
      mode: normalizedMode,
      force: (rawForce as bool?) ?? false,
    );
    return PdaMcpToolResult.ok(payload);
  }

  static bool _isSessionScopedTool(String toolName) => const <String>{
    'polyglot_read_session',
    'polyglot_read_session_diffs',
    'polyglot_send_to_session',
    'polyglot_update_session',
    'polyglot_delete_session',
    'polyglot_branch_fanout',
    'polyglot_branch_return',
    'polyglot_branch_peek',
    'polyglot_set_reasoning_effort',
    'polyglot_taxonomy_file_session',
  }.contains(toolName);

  static ({String? sessionId, PdaMcpToolResult? error})
  _parseExplicitSessionIdArgs(Map<String, Object?> args) {
    String? explicitSessionId;
    final rawSid = args['sessionId'];
    if (rawSid != null) {
      if (rawSid is! String || rawSid.trim().isEmpty) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Argument "sessionId" must be a non-empty string.',
          ),
        );
      }
      explicitSessionId = rawSid.trim();
    }
    final rawId = args['id'];
    if (rawId != null) {
      if (rawId is! String || rawId.trim().isEmpty) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Argument "id" must be a non-empty string.',
          ),
        );
      }
      final trimmedId = rawId.trim();
      if (explicitSessionId != null && explicitSessionId != trimmedId) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Conflicting "sessionId" and "id" arguments.',
          ),
        );
      }
      explicitSessionId ??= trimmedId;
    }
    return (sessionId: explicitSessionId, error: null);
  }

  static String? _extractSessionIdArg(Map<String, Object?> args) =>
      _parseExplicitSessionIdArgs(args).sessionId;

  bool _hasLocalSession(String sessionId) {
    if (delegate.localSessionIndexEntries.containsKey(sessionId)) return true;
    if (delegate.localSessionRecords.containsKey(sessionId)) return true;
    final local = delegate.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == sessionId) return true;
      }
    }
    return delegate.mirrorFor(kLocalPhoneNodeId, sessionId) != null;
  }

  String? _inferRemoteNodeForSession(
    String sessionId, {
    bool allowSingleOnlineFallback = true,
    bool requireOnlineAndConnected = false,
  }) {
    if (requireOnlineAndConnected && !delegate.isHubConnected) return null;
    final localIdentity = delegate.localNodeIdentity;
    final onlineRemoteNodes = <HubNodeInfo>[];
    for (final node in delegate.allNodes) {
      if (localIdentity.matchesExplicit(node.nodeId)) continue;
      if (node.online) onlineRemoteNodes.add(node);
      if (requireOnlineAndConnected && !node.online) continue;
      for (final s in node.sessions) {
        if (s.id == sessionId) return node.nodeId;
      }
    }
    // If the session wasn't in the truncated node.inventory preview (e.g. an
    // older desktop session) and exactly one remote node is online, target it.
    // Skip this blind fallback for locally handled taxonomy overlays so an
    // uncached local session is never hijacked to a remote desktop.
    if (allowSingleOnlineFallback &&
        onlineRemoteNodes.length == 1 &&
        delegate.isHubConnected) {
      return onlineRemoteNodes.first.nodeId;
    }
    return null;
  }

  Future<PdaMcpToolResult> _forwardToRemoteNode({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
    final ({
      String? initialPrompt,
      String? reasoningEffort,
      PdaMcpToolResult? error,
    })?
    parsedCreateArgs = toolName == 'polyglot_create_session'
        ? _PdaMcpSessionHandlers._parseCreateSessionOptionalArgs(forwardedArgs)
        : null;
    if (parsedCreateArgs?.error != null) {
      return parsedCreateArgs!.error!;
    }

    final rawChain = args['delegationChain'];
    final chain = rawChain is List
        ? rawChain.whereType<String>().toList(growable: false)
        : const <String>[];

    final result = await delegate.callRemoteMcpTool(
      nodeId: nodeId,
      toolName: toolName,
      args: forwardedArgs,
      callerSessionId: callerSessionId,
      delegationChain: chain,
    );

    if (result.isSuccess) {
      if (toolName == 'polyglot_create_session') {
        final body = Map<String, Object?>.of(result.body);
        final rawSession = body['session'];
        final sessionIdFromSession = rawSession is Map<Object?, Object?>
            ? (rawSession['id'] as String?)?.trim()
            : null;
        final createdId =
            (body['sessionId'] is String &&
                    (body['sessionId']! as String).trim().isNotEmpty)
                ? (body['sessionId']! as String).trim()
                : (sessionIdFromSession != null &&
                          sessionIdFromSession.isNotEmpty
                      ? sessionIdFromSession
                      : null);
        if (createdId != null) {
          body['sessionId'] = createdId;
        }
        final initialPrompt = parsedCreateArgs?.initialPrompt;
        if (initialPrompt != null && body['dispatched'] != true) {
          if (createdId != null) {
            final effort = parsedCreateArgs?.reasoningEffort;
            if (effort != null) {
              try {
                await delegate.callRemoteMcpTool(
                  nodeId: nodeId,
                  toolName: 'polyglot_set_reasoning_effort',
                  args: <String, Object?>{
                    'sessionId': createdId,
                    'effort': effort,
                  },
                  callerSessionId: callerSessionId,
                  delegationChain: chain,
                );
              } catch (_) {
                // Older remote node may not expose reasoning effort control.
              }
            }
            try {
              await delegate.sendRemotePrompt(
                nodeId: nodeId,
                sessionId: createdId,
                prompt: initialPrompt,
              );
              body['dispatched'] = true;
            } catch (err) {
              return PdaMcpToolResult.error(
                HttpStatus.badGateway,
                'Created remote session "$createdId" but failed dispatching initialPrompt: $err',
              );
            }
          }
        }
        return _withSessionNodeIdentity(
          toolName: toolName,
          result: PdaMcpToolResult(statusCode: result.statusCode, body: body),
          nodeId: nodeId,
        );
      }
      return _withSessionNodeIdentity(
        toolName: toolName,
        result: result,
        nodeId: nodeId,
      );
    }

    // Graceful fallback for headless remote `polyglot-acpd` nodes that do not
    // host Desktop's `PolyglotLocalApiService`, keyed strictly on structured
    // error codes (never English message substrings).
    final errorCode = (result.body['code'] as String?)?.trim() ?? '';
    const headlessFallbackErrorCodes = <String>{
      'unknown_tool',
      'local_api_unavailable',
      'unsupported_in_headless_acpd',
      'unsupported_type',
    };
    final fallbackEligible = headlessFallbackErrorCodes.contains(errorCode);

    if (fallbackEligible && toolName == 'polyglot_set_reasoning_effort') {
      return _handleReasoningEffort(
        forwardedArgs,
        nodeId: nodeId,
        callerSessionId: callerSessionId,
        isRemoteFallback: true,
      );
    }
    if (fallbackEligible && toolName == 'polyglot_read_session') {
      final sid = _extractSessionIdArg(forwardedArgs);
      if (sid != null) {
        return _readRemoteSessionFallback(
          nodeId: nodeId,
          sessionId: sid,
          args: forwardedArgs,
          callerSessionId: callerSessionId,
        );
      }
    }
    if (fallbackEligible && toolName == 'polyglot_create_session') {
      try {
        final initialPrompt = parsedCreateArgs?.initialPrompt;
        final reasoningEffort = parsedCreateArgs?.reasoningEffort;
        final created = await delegate.createSession(
          nodeId: nodeId,
          agentId: forwardedArgs['agentId'] is String
              ? forwardedArgs['agentId']! as String
              : null,
          projectId: forwardedArgs['projectId'] is String
              ? forwardedArgs['projectId']! as String
              : null,
          workspacePath:
              (forwardedArgs['workspacePath'] ?? forwardedArgs['folderPath'])
                  is String
              ? (forwardedArgs['workspacePath'] ??
                    forwardedArgs['folderPath'])! as String
              : null,
          title: forwardedArgs['title'] is String
              ? forwardedArgs['title']! as String
              : null,
          initialPrompt: initialPrompt,
          reasoningEffort: reasoningEffort,
          bypassPermissions: forwardedArgs['bypassPermissions'] == true,
        );
        final nodeName = _resolveNodeName(nodeId);
        return PdaMcpToolResult.created(<String, Object?>{
          'ok': true,
          'sessionId': created.id,
          'dispatched': initialPrompt != null,
          'nodeId': nodeId,
          if (nodeName.isNotEmpty) 'nodeName': nodeName,
          'session': _PdaMcpSessionHandlers._serializeHubSession(created),
        });
      } catch (err) {
        return PdaMcpToolResult.error(HttpStatus.badGateway, err.toString());
      }
    }

    return result;
  }

  Future<PdaMcpToolResult> _readRemoteSessionFallback({
    required String nodeId,
    required String sessionId,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    final maxEntries = (args['maxEntries'] is num
            ? (args['maxEntries']! as num).toInt()
            : 80)
        .clamp(1, 200);
    final tailTurns = (args['tailTurns'] is num
            ? (args['tailTurns']! as num).toInt()
            : 12)
        .clamp(1, 100);
    final fromEntry = args['fromEntry'] is num
        ? (args['fromEntry']! as num).toInt()
        : null;
    final includeThoughts = args['includeThoughts'] == true;
    final includeToolOutput = args['includeToolOutput'] == true;
    final maxChars = (args['maxCharsPerEntry'] is num
            ? (args['maxCharsPerEntry']! as num).toInt()
            : 8000)
        .clamp(256, 32000);

    final mirror = delegate.mirrorFor(nodeId, sessionId);
    var hasCompleteHistory = false;
    List<Map<String, Object?>> rawEntries = const <Map<String, Object?>>[];
    if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_PdaMcpSessionHandlers._mirrorEntryToRawMap)
          .toList(growable: false);
      hasCompleteHistory = !mirror.hasMoreBefore;
    } else {
      final page = await delegate.fetchRemoteEntriesFallback(
        nodeId: nodeId,
        sessionId: sessionId,
        limit: maxEntries,
      );
      if (page != null && page.entries.isNotEmpty) {
        rawEntries = page.entries
            .map((e) => e.toJson())
            .toList(growable: false);
        hasCompleteHistory = !page.hasMoreBefore;
      }
    }

    HubRemoteSession? header = mirror?.header;
    if (header == null) {
      for (final node in delegate.allNodes) {
        if (node.nodeId != nodeId) continue;
        for (final s in node.sessions) {
          if (s.id == sessionId) {
            header = s;
            break;
          }
        }
      }
    }

    final result = _buildReadSessionPayload(
      nodeId: nodeId,
      sessionId: sessionId,
      header: header,
      rawEntries: rawEntries,
      plan: delegate.planFor(nodeId, sessionId),
      tailTurns: tailTurns,
      fromEntry: fromEntry,
      maxEntries: maxEntries,
      includeThoughts: includeThoughts,
      includeToolOutput: includeToolOutput,
      includePlan: args['includePlan'] is bool
          ? args['includePlan']! as bool
          : true,
      includeDiffs: args['includeDiffs'] == true,
      maxCharsPerEntry: maxChars,
    );

    final cleanCaller = callerSessionId?.trim();
    final scope = args['scope'] is String
        ? (args['scope']! as String).trim().toLowerCase()
        : '';
    if (cleanCaller != null &&
        cleanCaller.isNotEmpty &&
        (scope.isEmpty || scope == 'mainline') &&
        hasCompleteHistory &&
        result.body['hasMore'] != true) {
      final totalTurns = result.body['totalTurns'] is num
          ? (result.body['totalTurns']! as num).toInt()
          : 0;
      final mainlineEpoch = header?.mainlineEpoch ?? 0;
      final observed = CrossSessionWakeupGate.computeObservedCompletedTurn(
        totalTurns: totalTurns,
        status: header?.status,
      );
      if (observed > 0) {
        delegate.wakeupGate.recordObservation(
          parentSessionId: cleanCaller,
          childNodeId: nodeId,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observed,
        );
        await delegate.sendLocalWakeupControl(
          action: 'observe',
          parentSessionId: cleanCaller,
          childNodeId: nodeId,
          childSessionId: sessionId,
          observedMainlineEpoch: mainlineEpoch,
          observedTurnIndex: observed,
        );
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Local Tool Implementations
  // ---------------------------------------------------------------------------

  Map<String, Object?> _describeNodes() {
    final localIdentity = delegate.localNodeIdentity;
    final nodesList = <Map<String, Object?>>[];
    for (final node in delegate.allNodes) {
      final isLocal = localIdentity.matchesExplicit(node.nodeId);
      nodesList.add(<String, Object?>{
        'nodeId': node.nodeId,
        'name': node.name,
        'platform': node.platform,
        'isLocal': isLocal,
        'online': node.online,
        'activeSessionCount': node.activeSessionCount,
        'runningSessionCount': node.runningSessionCount,
        'pendingApprovalCount': node.pendingApprovalCount,
        'projects': <Map<String, Object?>>[
          for (final proj in node.projects)
            <String, Object?>{
              'id': proj.id,
              'name': proj.displayName,
              'rootPath': proj.rootPath,
              'isGitRepo': proj.isGitRepo,
              'workspaces': <Map<String, Object?>>[
                for (final ws in proj.workspaces)
                  <String, Object?>{
                    'path': ws.path,
                    'kind': ws.kind,
                    'displayLabel': ws.displayLabel,
                    if (ws.branch != null) 'branch': ws.branch,
                  },
              ],
            },
        ],
        'sessions': <Map<String, Object?>>[
          for (final s in node.sessions)
            <String, Object?>{
              'id': s.id,
              'title': s.title,
              'status': s.status,
              'agentId': s.agentId,
              if (s.projectId != null) 'projectId': s.projectId,
              if (s.workspacePath.isNotEmpty) 'workspacePath': s.workspacePath,
              'entryCount': s.entryCount,
              if (s.updatedAt != null)
                'updatedAt': s.updatedAt!.toUtc().toIso8601String(),
            },
        ],
      });
    }
    return <String, Object?>{
      'ok': true,
      'connected': delegate.isHubConnected,
      'localNodeId': kLocalPhoneNodeId,
      'localDeviceName': delegate.localDeviceName,
      'nodes': nodesList,
    };
  }

  PdaMcpToolResult _listLocalProjects() {
    final local = delegate.localNode;
    final projects = <Map<String, Object?>>[];
    final seenPaths = <String>{};
    if (local != null) {
      for (final proj in local.projects) {
        seenPaths.add(proj.rootPath);
        projects.add(<String, Object?>{
          'id': proj.id,
          'name': proj.displayName,
          'rootPath': proj.rootPath,
          'isGitRepo': proj.isGitRepo,
          'workspaces': <Map<String, Object?>>[
            for (final ws in proj.workspaces)
              <String, Object?>{
                'path': ws.path,
                'kind': ws.kind,
                'displayLabel': ws.displayLabel,
                if (ws.branch != null) 'branch': ws.branch,
              },
          ],
        });
      }
    }
    final wsDir = delegate.localWorkspacesDir.trim();
    if (wsDir.isNotEmpty && !seenPaths.contains(wsDir)) {
      projects.add(<String, Object?>{
        'id': 'local-workspace',
        'name': p.basename(wsDir),
        'rootPath': wsDir,
        'isGitRepo': false,
        'workspaces': <Map<String, Object?>>[
          <String, Object?>{
            'path': wsDir,
            'kind': 'main',
            'displayLabel': p.basename(wsDir),
          },
        ],
      });
    }
    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'projects': projects,
    });
  }

  Future<PdaMcpToolResult> _addLocalProject(Map<String, Object?> args) async {
    final rawPath = args['rootPath'] ?? args['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Missing required string argument "path".',
      );
    }
    final cleanPath = rawPath.trim();
    final dir = Directory(cleanPath);
    if (!dir.existsSync()) {
      if (args['createIfMissing'] == true) {
        try {
          dir.createSync(recursive: true);
        } catch (err) {
          return PdaMcpToolResult.error(
            HttpStatus.internalServerError,
            'Failed creating directory "$cleanPath": $err',
          );
        }
      } else {
        return PdaMcpToolResult.error(
          HttpStatus.notFound,
          'Directory does not exist: $cleanPath',
        );
      }
    }
    final name = args['name'] is String && (args['name']! as String).trim().isNotEmpty
        ? (args['name']! as String).trim()
        : null;
    try {
      await delegate.addLocalProject(rootPath: cleanPath, name: name);
      return PdaMcpToolResult.created(<String, Object?>{
        'ok': true,
        'nodeId': kLocalPhoneNodeId,
        'project': <String, Object?>{
          'name': name ?? p.basename(cleanPath),
          'rootPath': cleanPath,
        },
      });
    } catch (err) {
      return PdaMcpToolResult.error(HttpStatus.internalServerError, err.toString());
    }
  }

  List<Map<String, Object?>> _collectLocalSessionMaps({
    String? projectId,
    String? workspacePath,
    bool? pinned,
  }) {
    final byId = <String, Map<String, Object?>>{};
    final indexEntries = delegate.localSessionIndexEntries;
    for (final entry in indexEntries.values) {
      byId[entry.sessionId] = <String, Object?>{
        'id': entry.sessionId,
        'nodeId': kLocalPhoneNodeId,
        'title': entry.effectiveTitle.trim().isNotEmpty
            ? entry.effectiveTitle.trim()
            : 'Local Session',
        'agentId': entry.agentId,
        'status': 'idle',
        'pinned': entry.pinned,
        if (entry.projectId != null) 'projectId': entry.projectId,
        'workspacePath': entry.workspacePath,
        'entryCount': entry.entryCount,
        'updatedAt': entry.sortTimestamp().toIso8601String(),
      };
    }
    final records = delegate.localSessionRecords;
    for (final rec in records.values) {
      if (byId.containsKey(rec.sessionId)) continue;
      byId[rec.sessionId] = <String, Object?>{
        'id': rec.sessionId,
        'nodeId': kLocalPhoneNodeId,
        'title': rec.customTitle?.trim().isNotEmpty == true
            ? rec.customTitle!.trim()
            : (rec.title.trim().isNotEmpty ? rec.title.trim() : 'Local Session'),
        'agentId': rec.agentId,
        'status': 'idle',
        'pinned': rec.pinned,
        if (rec.projectId != null) 'projectId': rec.projectId,
        'workspacePath': rec.workspacePath,
        'entryCount': rec.entries.length,
        'updatedAt': rec.sortTimestamp().toIso8601String(),
      };
    }

    final local = delegate.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        final prev = byId[s.id];
        byId[s.id] = <String, Object?>{
          ...?prev,
          ..._PdaMcpSessionHandlers._serializeHubSession(s),
          'nodeId': kLocalPhoneNodeId,
          'pinned': prev?['pinned'] ?? false,
        };
      }
    }

    final list = byId.values.where((s) {
      if (projectId != null &&
          projectId.isNotEmpty &&
          s['projectId'] != projectId) {
        return false;
      }
      if (workspacePath != null &&
          workspacePath.isNotEmpty &&
          s['workspacePath'] != workspacePath) {
        return false;
      }
      if (pinned != null && (s['pinned'] == true) != pinned) {
        return false;
      }
      return true;
    }).toList();

    list.sort((a, b) {
      final ta = DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb = DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });
    return list;
  }

  PdaMcpToolResult _listLocalSessions(Map<String, Object?> args) {
    final projectId = args['projectId'] is String
        ? (args['projectId']! as String).trim()
        : null;
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    final workspacePath = rawWs is String ? rawWs.trim() : null;
    final pinned = args['pinned'] is bool ? args['pinned']! as bool : null;
    final limit = args['limit'] is num
        ? (args['limit']! as num).toInt().clamp(1, 200)
        : 50;

    final all = _collectLocalSessionMaps(
      projectId: projectId,
      workspacePath: workspacePath,
      pinned: pinned,
    );
    final truncated = all.take(limit).toList(growable: false);

    // Include a concise summary of paired remote nodes' recent sessions so
    // agents invoking `polyglot_list_sessions(limit: 5)` without `nodeId`
    // immediately discover remote desktop sessions too.
    final localIdentity = delegate.localNodeIdentity;
    final remoteNodesSummary = <Map<String, Object?>>[];
    for (final node in delegate.allNodes) {
      if (localIdentity.matchesExplicit(node.nodeId) || !node.online) continue;
      remoteNodesSummary.add(<String, Object?>{
        'nodeId': node.nodeId,
        'name': node.name,
        'platform': node.platform,
        'sessionCount': node.sessions.length,
        'recentSessions': node.sessions
            .take(5)
            .map(_PdaMcpSessionHandlers._serializeHubSession)
            .toList(growable: false),
      });
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': kLocalPhoneNodeId,
      'total': all.length,
      'sessions': truncated,
      if (remoteNodesSummary.isNotEmpty)
        'remoteNodesSummary': remoteNodesSummary,
    });
  }

  PdaMcpToolResult _listAllNodesSessions(Map<String, Object?> args) {
    final projectId = args['projectId'] is String
        ? (args['projectId']! as String).trim()
        : null;
    final rawWs = args['workspacePath'] ?? args['folderPath'];
    final workspacePath = rawWs is String ? rawWs.trim() : null;
    final limit = args['limit'] is num
        ? (args['limit']! as num).toInt().clamp(1, 200)
        : 50;

    final combined = <Map<String, Object?>>[
      for (final s in _collectLocalSessionMaps(
        projectId: projectId,
        workspacePath: workspacePath,
      ))
        <String, Object?>{...s, 'nodeName': kLocalPhoneNodeName, 'isLocal': true},
    ];

    final localIdentity = delegate.localNodeIdentity;
    for (final node in delegate.allNodes) {
      if (localIdentity.matchesExplicit(node.nodeId)) continue;
      for (final s in node.sessions) {
        if (projectId != null &&
            projectId.isNotEmpty &&
            s.projectId != projectId) {
          continue;
        }
        if (workspacePath != null &&
            workspacePath.isNotEmpty &&
            s.workspacePath != workspacePath) {
          continue;
        }
        combined.add(<String, Object?>{
          ..._PdaMcpSessionHandlers._serializeHubSession(s),
          'nodeId': node.nodeId,
          'nodeName': node.name,
          'isLocal': false,
        });
      }
    }

    combined.sort((a, b) {
      final ta = DateTime.tryParse((a['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final tb = DateTime.tryParse((b['updatedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      return tb.compareTo(ta);
    });

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'nodeId': 'all',
      'total': combined.length,
      'sessions': combined.take(limit).toList(growable: false),
    });
  }

}
