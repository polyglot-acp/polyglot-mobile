part of 'pda_controller.dart';

/// Session subscription, creation, provider switching, skills/files, and
/// branch orchestration methods for [PdaController].
extension PdaControllerSessions on PdaController {
  /// Subscribes to live snapshots/deltas for `(nodeId, sessionId)`.
  ///
  /// [trigger] is required with no default so every call site explicitly marks
  /// user-initiated subscribes ([HubSubscribeTrigger.manual]) vs automatic
  /// recovery/resubscribe paths ([HubSubscribeTrigger.auto]).
  void subscribeSession(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    bool forceFullSnapshot = false,
  }) {
    final fromSeq = _mirrors.markSubscribed(nodeId, sessionId);
    if (isLocalNode(nodeId)) {
      _localAcpd?.subscribeSession(
        sessionId,
        fromSeq: forceFullSnapshot ? null : fromSeq,
      );
      return;
    }
    _sendRemoteSubscribe(
      nodeId,
      sessionId,
      trigger: trigger,
      fromSeq: forceFullSnapshot ? null : fromSeq,
    );
  }

  /// Single remote `session.subscribe` exit shared by manual and automatic paths.
  ///
  /// Manual subscribes refill the session's auto-resubscribe budget; automatic
  /// subscribes spend 1 unit from the shared per-session budget and are skipped
  /// once exhausted until the user manually subscribes or the session makes
  /// confirmed progress (`session.snapshot`, `session.delta`, `ack up_to_date`).
  bool _sendRemoteSubscribe(
    String nodeId,
    String sessionId, {
    required HubSubscribeTrigger trigger,
    int? fromSeq,
    String? autoReason,
  }) {
    final ref = _remoteSessionRef(nodeId, sessionId);
    if (ref == null || !_transport.isConnected) return false;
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
    _transport.subscribeRemoteSession(
      ref.nodeId,
      ref.sessionId,
      trigger: trigger,
      fromSeq: fromSeq,
    );
    return true;
  }

  /// Forces a fresh `session.snapshot` (reconnecting first if offline on a
  /// remote node).
  Future<void> forceResyncSession(String nodeId, String sessionId) async {
    _diagnosticsLog.info(
      'sync',
      'Manual resync requested for $nodeId/$sessionId',
    );
    if (isLocalNode(nodeId)) {
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: true,
      );
      return;
    }
    if (!_transport.isConnected) {
      await connect(preserveMirrors: true);
    }
    subscribeSession(
      nodeId,
      sessionId,
      trigger: HubSubscribeTrigger.manual,
      forceFullSnapshot: true,
    );
  }

  /// Creates a new session on [nodeId] (local FFI or remote Relay Hub),
  /// immediately subscribes, and optionally dispatches [initialPrompt]
  /// atomically (with safe fallback when targeting an older remote host).
  Future<HubRemoteSession> createRemoteSession({
    required String nodeId,
    String? agentId,
    String? projectId,
    String? workspacePath,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? initialPrompt,
    String? reasoningEffort,
    bool bypassPermissions = false,
    String? parentSessionId,
    String? parentNodeId,
    bool notifyParentOnComplete = false,
  }) async {
    final cleanInitialPrompt = initialPrompt?.trim();
    final hasInitialPrompt =
        cleanInitialPrompt != null && cleanInitialPrompt.isNotEmpty;
    final cleanReasoningEffort = reasoningEffort?.trim();
    final effectiveThoughtLevel =
        (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
        ? cleanReasoningEffort
        : ((thoughtLevel != null && thoughtLevel.trim().isNotEmpty)
              ? thoughtLevel.trim()
              : null);

    if (isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().createSession(
        agentId: agentId,
        projectId: projectId,
        workspacePath: workspacePath,
        title: title,
        modelId: modelId,
        thoughtLevel: effectiveThoughtLevel,
        bypassPermissions: bypassPermissions,
        parentSessionId: parentSessionId,
        parentNodeId: parentNodeId,
        notifyParentOnComplete: notifyParentOnComplete,
      );
      subscribeSession(
        nodeId,
        created.id,
        trigger: HubSubscribeTrigger.manual,
      );
      if (hasInitialPrompt) {
        await _requireLocalAcpd().sendPrompt(
          sessionId: created.id,
          prompt: cleanInitialPrompt,
          senderDeviceName: _settings.deviceName,
          sourceNodeId: parentNodeId,
          sourceSessionId: parentSessionId,
          notifyParentOnComplete: notifyParentOnComplete ? true : null,
        );
        _syncKeepAliveWorkload();
      }
      return created;
    }

    final result = await _transport.createRemoteSessionWithResult(
      nodeId: nodeId,
      agentId: agentId,
      projectId: projectId,
      workspacePath: workspacePath,
      title: title,
      modelId: modelId,
      thoughtLevel: effectiveThoughtLevel,
      modeId: bypassPermissions ? 'bypass-permissions' : null,
      initialPrompt: hasInitialPrompt ? cleanInitialPrompt : null,
      reasoningEffort:
          (cleanReasoningEffort != null && cleanReasoningEffort.isNotEmpty)
          ? cleanReasoningEffort
          : null,
      parentSessionId: parentSessionId,
      parentNodeId: parentNodeId,
      notifyParentOnComplete: notifyParentOnComplete,
    );
    final created = result.session;
    subscribeSession(
      nodeId,
      created.id,
      trigger: HubSubscribeTrigger.manual,
    );

    if (hasInitialPrompt) {
      if (result.dispatched) {
        return created;
      }
      if (effectiveThoughtLevel != null && effectiveThoughtLevel.isNotEmpty) {
        try {
          await setSessionConfig(
            nodeId: nodeId,
            sessionId: created.id,
            configId: 'thought_level',
            value: effectiveThoughtLevel,
          );
        } catch (err) {
          debugPrint(
            '[PdaController] Failed setting initial reasoning effort before fallback dispatch: $err',
          );
        }
      }
      _transport.sendRemotePrompt(
        nodeId: nodeId,
        sessionId: created.id,
        prompt: cleanInitialPrompt,
        senderDeviceName: _settings.deviceName,
      );
      return created;
    }

    if (modelId != null && modelId.trim().isNotEmpty) {
      unawaited(
        setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'model',
          value: modelId.trim(),
        ).catchError((Object err) {
          debugPrint('[PdaController] Failed setting initial model: $err');
        }),
      );
    }
    if (effectiveThoughtLevel != null && effectiveThoughtLevel.isNotEmpty) {
      unawaited(
        setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'thought_level',
          value: effectiveThoughtLevel,
        ).catchError((Object err) {
          debugPrint(
            '[PdaController] Failed setting initial thought level: $err',
          );
        }),
      );
    }
    if (bypassPermissions) {
      unawaited(
        setSessionConfig(
          nodeId: nodeId,
          sessionId: created.id,
          configId: 'mode',
          value: 'bypass-permissions',
        ).catchError((Object err) {
          debugPrint('[PdaController] Failed setting bypass-permissions: $err');
        }),
      );
    }
    return created;
  }

  /// Returns the advertised providers on [nodeId], ordered with installed
  /// providers first.
  List<HubRemoteAgent> agentsForNode(String nodeId) {
    final node = nodeById(nodeId);
    if (node == null || node.agents.isEmpty) return const <HubRemoteAgent>[];
    final installed = node.agents.where((a) => a.installed).toList();
    final others = node.agents.where((a) => !a.installed).toList();
    return List<HubRemoteAgent>.unmodifiable(<HubRemoteAgent>[
      ...installed,
      ...others,
    ]);
  }

  /// Returns the persisted default execution provider ID for [nodeId], or
  /// `null` when unset.
  String? preferredAgentForNode(String nodeId) =>
      _settings.preferredAgentForNode(nodeId);

  /// Persists [agentId] as the default execution provider for [nodeId] (or
  /// clears it when [agentId] is `null`/blank).
  Future<void> setPreferredAgentForNode(
    String nodeId,
    String? agentId,
  ) async {
    final next = _settings.withPreferredAgentForNode(nodeId, agentId);
    if (identical(next, _settings)) return;
    _settings = next;
    _notifySettingsChanged();
    await _settingsStore.save(_settings);
  }

  /// Returns cached ACP `configOptions` (models, reasoning levels, modes) for
  /// [agentId] on [nodeId] so newly created cold sessions render controls
  /// immediately before the first prompt spawns an ACP child process.
  List<HubRemoteConfigOption> cachedConfigOptionsForAgent(
    String nodeId,
    String agentId,
  ) {
    final cleanAgentId = agentId.trim();
    if (cleanAgentId.isEmpty) return const <HubRemoteConfigOption>[];
    final node = nodeById(nodeId);
    if (node != null) {
      for (final agent in node.agents) {
        if (agent.id == cleanAgentId && agent.configOptions.isNotEmpty) {
          return agent.configOptions;
        }
      }
    }
    if (isLocalNode(nodeId)) {
      return _localAcpd?.cachedConfigOptionsForAgent(cleanAgentId) ??
          const <HubRemoteConfigOption>[];
    }
    // Fallback to any already-hydrated mirror on the same remote node with
    // the same provider.
    for (final mirror in _mirrors.mirrors.values) {
      if (mirror.nodeId == nodeId &&
          mirror.header?.agentId == cleanAgentId &&
          mirror.configOptions.isNotEmpty) {
        return mirror.configOptions;
      }
    }
    return const <HubRemoteConfigOption>[];
  }

  /// Returns tracked ADR 0007 side branches for `(nodeId, sessionId)`.
  List<PdaSideBranch> sideBranchesFor(String nodeId, String sessionId) =>
      _mirrors.sideBranchesFor(nodeId, sessionId);

  /// Returns an immutable per-`branchId` entry index for `(nodeId, sessionId)`.
  Map<String, List<HubRemoteTranscriptEntry>> branchEntriesMapFor(
    String nodeId,
    String sessionId,
  ) => _mirrors.branchEntriesMapFor(nodeId, sessionId);

  /// Returns cached non-detached transcript entries for [branchId] in $O(1)$.
  List<HubRemoteTranscriptEntry> branchEntriesFor(
    String nodeId,
    String sessionId,
    String branchId,
  ) => _mirrors.branchEntriesFor(nodeId, sessionId, branchId);

  /// Switches the active ACP provider of `(nodeId, sessionId)` in-thread.
  Future<void> switchSessionProvider({
    required String nodeId,
    required String sessionId,
    required String targetAgentId,
    String? targetAgentName,
    String? targetModelId,
    String? targetModelLabel,
    String? summaryNote,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().switchSessionProvider(
        sessionId: sessionId,
        targetAgentId: targetAgentId,
        targetAgentName: targetAgentName,
        targetModelId: targetModelId,
        targetModelLabel: targetModelLabel,
        summaryNote: summaryNote,
      );
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: true,
      );
      return;
    }
    await _transport.switchRemoteSessionProvider(
      nodeId: nodeId,
      sessionId: sessionId,
      targetAgentId: targetAgentId,
      targetModelId: targetModelId,
      summaryNote: summaryNote,
    );
    subscribeSession(
      nodeId,
      sessionId,
      trigger: HubSubscribeTrigger.manual,
      forceFullSnapshot: true,
    );
  }

  static String _skillsCacheKey(
    String nodeId, {
    String? workspacePath,
    String? agentId,
  }) => '$nodeId::${agentId?.trim() ?? ''}::${workspacePath?.trim() ?? ''}';

  /// Returns merged ACP slash commands for `(nodeId, sessionId)` combining the
  /// live session mirror, provider descriptor cache, local persisted record,
  /// and any fetched `node.skills.list` commands.
  List<HubRemoteCommandSummary> availableCommandsFor(
    String nodeId,
    String sessionId,
  ) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final merged = <HubRemoteCommandSummary>[];
    final seen = <String>{};

    void addAll(Iterable<HubRemoteCommandSummary> items) {
      for (final item in items) {
        final name = item.name.trim();
        if (name.isEmpty) continue;
        final key = name.startsWith('/') ? name.substring(1) : name;
        if (key.isEmpty || !seen.add(key.toLowerCase())) continue;
        merged.add(
          HubRemoteCommandSummary(
            name: key,
            description: item.description,
            inputHint: item.inputHint,
          ),
        );
      }
    }

    addAll(_mirrors.availableCommandsFor(nodeId, sessionId));

    if (agentId.isNotEmpty) {
      for (final agent in agentsForNode(nodeId)) {
        if (agent.id == agentId) {
          addAll(agent.availableCommands);
          break;
        }
      }
      if (isLocalNode(nodeId)) {
        final rec = _localAcpd?.sessionStore.records[sessionId];
        if (rec != null && rec.availableCommands.isNotEmpty) {
          addAll(rec.availableCommands.map(HubRemoteCommandSummary.fromJson));
        }
      }
    }

    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    final cached = _skillsCatalogCache[cacheKey];
    if (cached != null) {
      addAll(cached.commands);
    }
    return List<HubRemoteCommandSummary>.unmodifiable(merged);
  }

  /// Returns cached skills discovered for `(nodeId, sessionId)`.
  List<HubRemoteSkillSummary> availableSkillsFor(
    String nodeId,
    String sessionId,
  ) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    return _skillsCatalogCache[cacheKey]?.skills ??
        const <HubRemoteSkillSummary>[];
  }

  /// Lazily fetches slash commands and skills for `(nodeId, sessionId)` once
  /// per cache TTL (60s) when the user opens the `/` completion popover.
  Future<void> ensureSkillsAndCommandsLoaded(
    String nodeId,
    String sessionId,
  ) async {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    final existing = _skillsCatalogCache[cacheKey];
    if (existing != null &&
        DateTime.now().difference(existing.fetchedAt) <
            const Duration(seconds: 60)) {
      return;
    }
    if (!_skillsFetchInFlight.add(cacheKey)) return;
    try {
      if (isLocalNode(nodeId)) {
        final localSkills = await _scanLocalSkills(workspacePath);
        _skillsCatalogCache[cacheKey] = (
          skills: localSkills,
          commands: const <HubRemoteCommandSummary>[],
          fetchedAt: DateTime.now(),
        );
        _notifySessionChanged(nodeId, sessionId);
        return;
      }
      if (!_transport.isConnected) return;
      final fetched = await _transport.listRemoteSkillsRaw(
        nodeId: nodeId,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
        agentId: agentId.isNotEmpty ? agentId : null,
      );
      _skillsCatalogCache[cacheKey] = (
        skills: fetched.skills,
        commands: fetched.commands,
        fetchedAt: DateTime.now(),
      );
      _notifySessionChanged(nodeId, sessionId);
    } catch (_) {
      // Best-effort popover enrichment; silently degrade to built-in + live ACP commands.
    } finally {
      _skillsFetchInFlight.remove(cacheKey);
    }
  }

  Future<List<HubRemoteSkillSummary>> _scanLocalSkills(
    String? workspacePath,
  ) async {
    final roots = <({String path, String source})>[
      if (workspacePath != null && workspacePath.trim().isNotEmpty) ...[
        (
          path: p.join(workspacePath.trim(), '.gemini', 'skills'),
          source: 'workspace',
        ),
        (
          path: p.join(workspacePath.trim(), '.claude', 'skills'),
          source: 'workspace',
        ),
        (
          path: p.join(workspacePath.trim(), '.agents', 'skills'),
          source: 'workspace',
        ),
      ],
      if (_localAcpd != null && _localAcpd!.runtimeDir.trim().isNotEmpty) ...[
        (
          path: p.join(
            _localAcpd!.runtimeDir.trim(),
            'home',
            '.gemini',
            'skills',
          ),
          source: 'user',
        ),
        (
          path: p.join(
            _localAcpd!.runtimeDir.trim(),
            'home',
            '.claude',
            'skills',
          ),
          source: 'user',
        ),
      ],
    ];
    final results = <HubRemoteSkillSummary>[];
    final seen = <String>{};
    for (final root in roots) {
      if (results.length >= 60) break;
      final dir = Directory(root.path);
      if (!dir.existsSync()) continue;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (results.length >= 60) break;
          if (entity is! Directory) continue;
          final slug = p.basename(entity.path).trim();
          if (slug.isEmpty || slug.startsWith('.') || !seen.add(slug)) continue;
          final skillMd = File(p.join(entity.path, 'SKILL.md'));
          if (!skillMd.existsSync()) continue;
          var desc = '';
          try {
            final raw = await skillMd.readAsString();
            final match = RegExp(
              r'^description:\s*(.+)$',
              multiLine: true,
            ).firstMatch(raw);
            if (match != null) {
              desc = match
                  .group(1)!
                  .trim()
                  .replaceAll(RegExp(r'^["' "'" r']|["' "'" r']$'), '');
            }
          } catch (_) {
            // Keep empty description if unreadable.
          }
          results.add(
            HubRemoteSkillSummary(
              slug: slug,
              name: slug,
              description: desc,
              sourceId: root.source,
            ),
          );
        }
      } catch (_) {
        // Ignore inaccessible directories.
      }
    }
    return List<HubRemoteSkillSummary>.unmodifiable(results);
  }

  /// Returns candidate workspace file paths for `@` mention completion.
  ///
  /// Local sessions perform a bounded breadth-first scan of `workspacePath`
  /// (capped at [maxFiles] with 30s TTL cache); remote sessions surface unique
  /// paths already seen in the session's diffs/tool calls.
  Future<List<String>> listWorkspaceFilesFor(
    String nodeId,
    String sessionId, {
    int maxFiles = 300,
  }) async {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final seen = <String>{};
    final out = <String>[];

    void addPath(String raw) {
      final cleaned = raw.trim().replaceAll('\\', '/');
      if (cleaned.isEmpty || !seen.add(cleaned)) return;
      out.add(cleaned);
    }

    if (mirror != null) {
      for (final entry in mirror.entries.reversed) {
        for (final f in entry.diffFiles) {
          addPath(f);
        }
        for (final d in entry.diffs) {
          addPath(d.path);
        }
      }
    }

    if (!isLocalNode(nodeId)) {
      return List<String>.unmodifiable(out);
    }

    final workspace = mirror?.header?.workspacePath.trim() ?? '';
    if (workspace.isEmpty) {
      return List<String>.unmodifiable(out);
    }

    final cached = _workspaceFilesCache[workspace];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(seconds: 30)) {
      for (final f in cached.files) {
        addPath(f);
      }
      return List<String>.unmodifiable(out);
    }

    final rootDir = Directory(workspace);
    if (!rootDir.existsSync()) {
      return List<String>.unmodifiable(out);
    }

    const skipDirs = <String>{
      '.git',
      'node_modules',
      'build',
      '.dart_tool',
      '.gradle',
      'target',
      '.attachments',
      '.idea',
      '.vscode',
      '__pycache__',
      '.venv',
    };

    final scanned = <String>[];
    final queue = <Directory>[rootDir];
    try {
      while (queue.isNotEmpty && scanned.length < maxFiles) {
        final current = queue.removeAt(0);
        await for (final entity in current.list(followLinks: false)) {
          if (scanned.length >= maxFiles) break;
          final base = p.basename(entity.path);
          if (base.isEmpty) continue;
          if (entity is Directory) {
            if (skipDirs.contains(base) || base.startsWith('.')) continue;
            queue.add(entity);
          } else if (entity is File) {
            final rel = p
                .relative(entity.path, from: workspace)
                .replaceAll('\\', '/');
            if (rel.isNotEmpty && !rel.startsWith('..')) {
              scanned.add(rel);
            }
          }
        }
      }
    } catch (_) {
      // Partial scan is fine for autocomplete.
    }

    _workspaceFilesCache[workspace] = (
      files: List<String>.unmodifiable(scanned),
      fetchedAt: DateTime.now(),
    );
    for (final f in scanned) {
      addPath(f);
    }
    return List<String>.unmodifiable(out);
  }

  /// Returns other sessions available for `@` session reference completion,
  /// prioritizing sessions on [currentNodeId].
  List<({HubRemoteSession session, String nodeName, bool isLocal})>
  mentionableSessionsFor(String currentNodeId, String currentSessionId) {
    final result =
        <({HubRemoteSession session, String nodeName, bool isLocal})>[];
    final orderedNodes = List<HubNodeInfo>.of(nodes)
      ..sort((a, b) {
        if (a.nodeId == currentNodeId && b.nodeId != currentNodeId) return -1;
        if (b.nodeId == currentNodeId && a.nodeId != currentNodeId) return 1;
        return a.name.compareTo(b.name);
      });
    for (final node in orderedNodes) {
      for (final s in node.sessions) {
        if (node.nodeId == currentNodeId && s.id == currentSessionId) continue;
        result.add((
          session: s,
          nodeName: node.name,
          isLocal: isLocalNode(node.nodeId),
        ));
      }
    }
    return List<
      ({HubRemoteSession session, String nodeName, bool isLocal})
    >.unmodifiable(result);
  }

  /// Spawns parallel ADR 0007 side branches (`session.branch.broadcast`) for
  /// `(nodeId, sessionId)` on either the local FFI engine or a remote Node.
  Future<List<PdaSideBranch>> broadcastBranches({
    required String nodeId,
    required String sessionId,
    required String prompt,
    required List<PdaBranchTargetSpec> targets,
    List<Map<String, Object?>> attachments = const <Map<String, Object?>>[],
    String returnPolicy = 'manual',
  }) async {
    if (targets.isEmpty) return const <PdaSideBranch>[];
    if (isLocalNode(nodeId)) {
      final created = await _requireLocalAcpd().broadcastBranches(
        sessionId: sessionId,
        prompt: prompt,
        targets: targets,
        attachments: attachments,
        returnPolicy: returnPolicy,
      );
      _mirrors.mergeSideBranches(nodeId, sessionId, created);
      _syncKeepAliveWorkload();
      return created;
    }
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchBroadcast,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'prompt': prompt.trim(),
        'targets': targets.map((t) => t.toJson()).toList(growable: false),
        'returnPolicy': returnPolicy,
        if (attachments.isNotEmpty) 'attachments': attachments,
      },
    );
    final result = await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out broadcasting side branches.',
    );
    final created = PdaSideBranch.listFromJson(result['branches']);
    _mirrors.mergeSideBranches(nodeId, sessionId, created);
    return created;
  }

  /// Sends a follow-up prompt directly inside an ADR 0007 side branch
  /// (`session.branch.send`).
  Future<void> sendBranchPrompt({
    required String nodeId,
    required String sessionId,
    required String branchId,
    required String prompt,
    bool bypassPermissions = false,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().sendBranchPrompt(
        sessionId: sessionId,
        branchId: branchId,
        prompt: trimmed,
        bypassPermissions: bypassPermissions,
      );
      _syncKeepAliveWorkload();
      return;
    }
    if (_transport.isConnected) {
      final stuck = _mirrors.isAwaitingResync(nodeId, sessionId);
      subscribeSession(
        nodeId,
        sessionId,
        trigger: HubSubscribeTrigger.manual,
        forceFullSnapshot: stuck,
      );
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchSend,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'prompt': trimmed,
        if (bypassPermissions) 'bypassPermissions': true,
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out sending branch prompt.',
    );
  }

  /// Lands an ADR 0007 side branch onto the mainline (`session.branch.land`).
  Future<void> landBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
    bool switchAdopted = false,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().landBranch(
        sessionId: sessionId,
        branchId: branchId,
        switchAdopted: switchAdopted,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchLand,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'disposeUpstream': true,
        if (switchAdopted) 'switchAdopted': true,
        'landedBy': 'user',
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out landing side branch.',
    );
  }

  /// Prunes and disposes an ADR 0007 side branch (`session.branch.prune`).
  Future<void> pruneBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().pruneBranch(
        sessionId: sessionId,
        branchId: branchId,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchPrune,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
        'reason': 'pruned',
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out pruning side branch.',
    );
  }

  /// Cancels an active turn inside an ADR 0007 side branch
  /// (`session.branch.cancel`).
  Future<void> cancelBranch({
    required String nodeId,
    required String sessionId,
    required String branchId,
  }) async {
    if (isLocalNode(nodeId)) {
      await _requireLocalAcpd().cancelBranch(
        sessionId: sessionId,
        branchId: branchId,
      );
      return;
    }
    final env = HubEnvelope(
      type: HubMessageType.sessionBranchCancel,
      nodeId: nodeId,
      payload: <String, Object?>{
        'nodeId': nodeId,
        'sessionId': sessionId,
        'branchId': branchId,
      },
    );
    await _transport.sendCorrelatedRpc(
      env,
      timeoutMessage: 'Timed out cancelling side branch.',
    );
  }

}
