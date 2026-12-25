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
          'result': <String, Object?>{'tools': PdaMcpServer._appToolDefinitions},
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
    String? callerSessionId,
    bool allowRemoteRouting = true,
  }) async {
    if (toolName == 'polyglot_list_nodes') {
      return PdaMcpToolResult.ok(_describeNodes());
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
        explicitNodeId.isNotEmpty &&
        explicitNodeId != kLocalPhoneNodeId) {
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
        final inferredNodeId = _inferRemoteNodeForSession(targetSid);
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
        return _createLocalSession(args);
      case 'polyglot_update_session':
        return _updateLocalSession(args);
      case 'polyglot_delete_session':
        return _deleteLocalSession(args);
      case 'polyglot_read_session':
        return _readLocalSession(args);
      case 'polyglot_search_sessions':
        return _searchLocalSessions(args);
      case 'polyglot_read_session_diffs':
        return _readLocalSessionDiffs(args);
      case 'polyglot_send_to_session':
        return _sendToLocalSession(args, callerSessionId: callerSessionId);
      case 'polyglot_set_cot_visibility':
        return _setLocalCotVisibility(args, callerSessionId: callerSessionId);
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

  Future<PdaMcpToolResult> _setLocalCotVisibility(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) async {
    final rawVisible = args['visible'];
    if (rawVisible != null && rawVisible is! bool) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "visible" must be a boolean when provided.',
      );
    }

    final rawScope = args['scope'];
    String? scope;
    if (rawScope != null) {
      if (rawScope is! String) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "scope" must be "session" or "global".',
        );
      }
      final normalized = rawScope.trim().toLowerCase();
      if (normalized != 'session' && normalized != 'global') {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "scope" must be "session" or "global".',
        );
      }
      scope = normalized;
    }

    final parsedSid = _parseExplicitSessionIdArgs(args);
    if (parsedSid.error != null) return parsedSid.error!;
    final explicitSessionId = parsedSid.sessionId;

    if (scope == 'global' && explicitSessionId != null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Cannot specify "sessionId" when scope is "global".',
      );
    }

    final cleanCallerSessionId =
        (callerSessionId != null && callerSessionId.trim().isNotEmpty)
        ? callerSessionId.trim()
        : null;

    if (scope == 'global' ||
        (scope == null &&
            explicitSessionId == null &&
            cleanCallerSessionId == null)) {
      final previous = delegate.showChainOfThought;
      if (rawVisible == null) {
        return PdaMcpToolResult.ok(<String, Object?>{
          'ok': true,
          'scope': 'global',
          'showChainOfThought': previous,
          'previous': previous,
          'changed': false,
        });
      }
      final next = rawVisible as bool;
      if (next != previous) {
        await delegate.setShowChainOfThought(next);
      }
      final current = delegate.showChainOfThought;
      return PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'scope': 'global',
        'showChainOfThought': current,
        'previous': previous,
        'changed': current != previous,
      });
    }

    final String targetSessionId;
    if (explicitSessionId != null) {
      if (!_hasLocalSession(explicitSessionId)) {
        return PdaMcpToolResult.error(
          HttpStatus.notFound,
          'Local session "$explicitSessionId" not found.',
        );
      }
      targetSessionId = explicitSessionId;
    } else if (cleanCallerSessionId != null) {
      if (!_hasLocalSession(cleanCallerSessionId)) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Caller session "$cleanCallerSessionId" does not exist on this device. '
          'Pass a valid local "sessionId" or set scope="global".',
        );
      }
      targetSessionId = cleanCallerSessionId;
    } else {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "sessionId" is required when scope is "session" without a caller session context.',
      );
    }

    final previous = delegate.showChainOfThoughtForSession(targetSessionId);
    if (rawVisible == null) {
      return PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'scope': 'session',
        'sessionId': targetSessionId,
        'showChainOfThought': previous,
        'previous': previous,
        'changed': false,
      });
    }
    final next = rawVisible as bool;
    await delegate.setSessionShowChainOfThought(targetSessionId, next);
    final current = delegate.showChainOfThoughtForSession(targetSessionId);
    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'scope': 'session',
      'sessionId': targetSessionId,
      'showChainOfThought': current,
      'previous': previous,
      'changed': current != previous,
    });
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

    final rawShowCot = args['showCot'];
    if (rawShowCot != null && rawShowCot is! bool) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "showCot" must be a boolean when provided.',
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
      showCot: rawShowCot as bool?,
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
  }.contains(toolName);

  static ({String? sessionId, PdaMcpToolResult? error})
  _parseExplicitSessionIdArgs(Map<String, Object?> args) {
    String? explicitSessionId;
    if (args.containsKey('sessionId')) {
      final raw = args['sessionId'];
      if (raw is! String || raw.trim().isEmpty) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Argument "sessionId" must be a non-empty string.',
          ),
        );
      }
      explicitSessionId = raw.trim();
    }
    if (args.containsKey('id')) {
      final raw = args['id'];
      if (raw is! String || raw.trim().isEmpty) {
        return (
          sessionId: null,
          error: PdaMcpToolResult.error(
            HttpStatus.badRequest,
            'Argument "id" must be a non-empty string.',
          ),
        );
      }
      final trimmedId = raw.trim();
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

  static String? _extractSessionIdArg(Map<String, Object?> args) {
    final rawId = args['id'];
    final rawSid = args['sessionId'];
    final idStr = rawId is String && rawId.trim().isNotEmpty
        ? rawId.trim()
        : null;
    final sidStr = rawSid is String && rawSid.trim().isNotEmpty
        ? rawSid.trim()
        : null;
    if (idStr != null && sidStr != null && idStr != sidStr) return null;
    return idStr ?? sidStr;
  }

  bool _hasLocalSession(String sessionId) {
    if (delegate.localSessionRecords.containsKey(sessionId)) return true;
    final local = delegate.localNode;
    if (local != null) {
      for (final s in local.sessions) {
        if (s.id == sessionId) return true;
      }
    }
    return delegate.mirrorFor(kLocalPhoneNodeId, sessionId) != null;
  }

  String? _inferRemoteNodeForSession(String sessionId) {
    final onlineRemoteNodes = <HubNodeInfo>[];
    for (final node in delegate.allNodes) {
      if (node.nodeId == kLocalPhoneNodeId) continue;
      if (node.online) onlineRemoteNodes.add(node);
      for (final s in node.sessions) {
        if (s.id == sessionId) return node.nodeId;
      }
    }
    // If the session wasn't in the truncated node.inventory preview (e.g. an
    // older desktop session) and exactly one remote node is online, target it.
    if (onlineRemoteNodes.length == 1 && delegate.isHubConnected) {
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
      if (toolName == 'polyglot_delete_session') {
        final targetSid = _extractSessionIdArg(forwardedArgs);
        if (targetSid != null) {
          await delegate.clearSessionShowChainOfThought(targetSid);
        }
      }
      return result;
    }

    // Graceful fallback for headless remote `polyglot-acpd` nodes that do not
    // host Desktop's `PolyglotLocalApiService`.
    final errorMsg = (result.body['error'] as String?) ?? '';
    final errorCode = (result.body['code'] as String?) ?? '';
    final fallbackEligible =
        errorCode == 'unknown_tool' ||
        errorCode == 'local_api_unavailable' ||
        errorMsg.contains('local_api_unavailable') ||
        errorMsg.contains('unknown_tool') ||
        errorMsg.contains('Unknown tool') ||
        errorMsg.contains('Unknown Polyglot MCP tool') ||
        errorMsg.contains('Local Polyglot API service is unavailable');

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
        );
      }
    }
    if (fallbackEligible && toolName == 'polyglot_create_session') {
      try {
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
        );
        return PdaMcpToolResult.created(<String, Object?>{
          'ok': true,
          'nodeId': nodeId,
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
    List<Map<String, Object?>> rawEntries = const <Map<String, Object?>>[];
    if (mirror != null && mirror.entries.isNotEmpty) {
      rawEntries = mirror.entries
          .map(_PdaMcpSessionHandlers._mirrorEntryToRawMap)
          .toList(growable: false);
    } else {
      final page = await delegate.fetchRemoteEntriesFallback(
        nodeId: nodeId,
        sessionId: sessionId,
        limit: maxEntries,
      );
      if (page != null && page.rawEntries.isNotEmpty) {
        rawEntries = page.rawEntries;
      } else if (page != null && page.entries.isNotEmpty) {
        rawEntries = page.entries
            .map(_PdaMcpSessionHandlers._mirrorEntryToRawMap)
            .toList(growable: false);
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

    return _buildReadSessionPayload(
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
  }

  // ---------------------------------------------------------------------------
  // Local Tool Implementations
  // ---------------------------------------------------------------------------

  Map<String, Object?> _describeNodes() {
    final nodesList = <Map<String, Object?>>[];
    for (final node in delegate.allNodes) {
      final isLocal = node.nodeId == kLocalPhoneNodeId;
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
    final records = delegate.localSessionRecords;
    for (final rec in records.values) {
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
    final remoteNodesSummary = <Map<String, Object?>>[];
    for (final node in delegate.allNodes) {
      if (node.nodeId == kLocalPhoneNodeId || !node.online) continue;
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

    for (final node in delegate.allNodes) {
      if (node.nodeId == kLocalPhoneNodeId) continue;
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
