part of 'local_acpd_service.dart';

/// Sandbox runtime, PRoot Linux container bootstrap, provider/session
/// hydration, and FFI event-loop handlers for [LocalAcpdService].
extension LocalAcpdRuntime on LocalAcpdService {
  /// Toggles `PROOT_NO_SECCOMP=1` for both interactive Terminal invocations and
  /// AGY's container `bash` shim (useful if an OEM kernel restricts seccomp).
  void setProotDisableSeccomp(bool disabled) {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) return;
    final flagFile = File(p.join(rtDir, '.proot_no_seccomp'));
    try {
      if (disabled) {
        flagFile
          ..createSync(recursive: true)
          ..writeAsStringSync('1\n', flush: true);
      } else if (flagFile.existsSync()) {
        flagFile.deleteSync();
      }
    } catch (_) {
      // Best-effort toggle.
    }
    _notify();
  }

  /// Re-inspects bundled `libproot.so`, `libproot_loader.so`, Ubuntu rootfs,
  /// and installed developer tools (`git`, `gh`, `python3`, `node`).
  LocalLinuxContainerStatus refreshLinuxContainerStatus() {
    final prev = _linuxContainerStatus;
    _linuxContainerStatus = LocalLinuxContainerStatus.inspect(
      rootfsDir: _rootfsDir,
      nativeLibDir: _nativeLibDir,
      runtimeDir: _diagnostics.runtimeDir,
    );
    final next = _linuxContainerStatus;
    final pathsChanged =
        prev.isReady != next.isReady ||
        prev.prootPath != next.prootPath ||
        prev.loaderPath != next.loaderPath ||
        prev.rootfsDir != next.rootfsDir;
    if (pathsChanged && _diagnostics.runtimeDir.trim().isNotEmpty) {
      unawaited(_ensureSandboxShims(_diagnostics.runtimeDir));
    }
    _notify();
    return _linuxContainerStatus;
  }

  /// Builds a [ProotLaunchSpec] targeting the embedded Ubuntu 24.04 container.
  ProotLaunchSpec buildLinuxContainerLaunchSpec({
    required List<String> command,
    String workingDirectory = '/workspace',
    bool? disableSeccomp,
  }) => LocalLinuxContainer.buildLaunchSpec(
    status: _linuxContainerStatus,
    runtimeDir: _diagnostics.runtimeDir,
    workspacesDir: _diagnostics.workspacesDir,
    command: command,
    workingDirectory: workingDirectory,
    disableSeccomp: disableSeccomp ?? prootDisableSeccomp,
  );

  /// Downloads, verifies (SHA-256), extracts, and provisions the embedded
  /// Ubuntu 24.04 LTS ARM64 container, then upgrades `files/runtime/bin/bash`
  /// so AGY and local shell commands automatically execute inside Ubuntu.
  Future<LocalLinuxContainerStatus> installLinuxContainer({
    String url = kDefaultUbuntuRootfsUrl,
    String? expectedSha256 = kDefaultUbuntuRootfsSha256,
    void Function(int receivedBytes, int? totalBytes)? onProgress,
    void Function(String line)? onLog,
  }) async {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (_rootfsDir.isEmpty || rtDir.isEmpty) {
      throw StateError('Local sandbox directories are not initialized yet.');
    }
    final status = await _linuxContainer.installRootfs(
      rootfsDir: _rootfsDir,
      runtimeDir: rtDir,
      workspacesDir: _diagnostics.workspacesDir,
      nativeLibDir: _nativeLibDir,
      url: url,
      expectedSha256: expectedSha256,
      onProgress: onProgress,
      onLog: onLog,
    );
    _linuxContainerStatus = status;
    await _ensureSandboxShims(rtDir);
    _notify();
    return status;
  }

  /// Runs a fast PRoot + Ubuntu self-test (`uname -m` + `/etc/os-release`).
  Future<ProcessResult> selfTestLinuxContainer() => _linuxContainer.selfTest(
    status: _linuxContainerStatus,
    runtimeDir: _diagnostics.runtimeDir,
    workspacesDir: _diagnostics.workspacesDir,
    disableSeccomp: prootDisableSeccomp,
  );
  bool get isAvailable =>
      !_disposed &&
      ((_runtime != null && !_runtime!.isDisposed) ||
          testEnvelopeSender != null);

  /// Broadcast stream of every Hub Protocol v1 envelope emitted by the local
  /// `AcpdEngine`.
  Stream<HubEnvelope> get envelopeStream => _envelopeController.stream;

  /// Broadcast stream fired whenever local diagnostics, node inventory, or
  /// saved providers change.
  Stream<void> get changeStream => _changeController.stream;

  /// Broadcast stream of live stderr lines emitted during `provider.auth`
  /// (useful for surfacing OAuth URLs and device codes in the UI).
  Stream<({String providerId, String line})> get authStderrLines =>
      _authStderrController.stream;

  /// Broadcast stream of `http://` / `https://` URLs requested by local ACP
  /// providers via the sandbox `bin/xdg-open` / `$BROWSER` shim (used to open
  /// the Android system browser during on-device OAuth sign-in).
  Stream<String> get openUrlRequests => _openUrlController.stream;

  /// Re-inspects on-device runtime binaries and TLS assets under [runtimeDir].
  LocalRuntimeStatus refreshRuntimeStatus() {
    _runtimeStatus = LocalRuntimeStatus.inspect(_diagnostics.runtimeDir);
    _notify();
    return _runtimeStatus;
  }

  /// Extracts a relocatable `polyglot-runtime-arm64.tar.gz` archive into
  /// [runtimeDir] using Android's built-in `/system/bin/tar` (preserving
  /// symlinks and executable permissions without Dart heap spikes).
  Future<LocalRuntimeStatus> installRuntimeArchive(String archivePath) async {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) {
      throw StateError('Runtime directory is not initialized.');
    }
    final archive = File(archivePath);
    if (!archive.existsSync()) {
      throw FileSystemException('Runtime archive not found', archivePath);
    }
    final targetDir = Directory(rtDir);
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }
    final tarExe = (!kIsWeb && Platform.isAndroid) ? '/system/bin/tar' : 'tar';
    final res = await _processRunner(
      tarExe,
      <String>['-xzf', archivePath, '-C', rtDir],
      workingDirectory: rtDir,
    );
    if (res.exitCode != 0) {
      throw ProcessException(
        tarExe,
        <String>['-xzf', archivePath, '-C', rtDir],
        'tar extraction failed: ${res.stderr}'.trim(),
        res.exitCode,
      );
    }
    Directory(p.join(rtDir, 'home')).createSync(recursive: true);
    Directory(p.join(rtDir, 'tmp', 'npm-cache')).createSync(recursive: true);
    Directory(p.join(rtDir, 'npm-global', 'bin')).createSync(recursive: true);
    await _ensureSandboxShims(rtDir);
    final status = refreshRuntimeStatus();
    debugPrint(
      '[LocalAcpdService] Installed runtime archive from $archivePath '
      '(node=${status.hasNode}, busybox=${status.hasBusybox}, certs=${status.hasCerts})',
    );
    return status;
  }

  /// Checks app-private external and internal staging locations for
  /// `polyglot-runtime-arm64.tar.gz` and unpacks it into [runtimeDir] when
  /// present. Returns `true` if a staged archive was installed.
  Future<bool> installStagedRuntimeIfPresent() async {
    const archiveName = 'polyglot-runtime-arm64.tar.gz';
    final candidates = <String>[];
    try {
      final extDir = await getExternalStorageDirectory();
      if (extDir != null) {
        candidates.add(p.join(extDir.path, archiveName));
      }
    } catch (_) {}
    if (_supportDirPath.isNotEmpty) {
      candidates.add(p.join(_supportDirPath, archiveName));
    }
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        try {
          await installRuntimeArchive(candidate);
          return true;
        } catch (err) {
          debugPrint(
            '[LocalAcpdService] Failed unpacking staged runtime $candidate: $err',
          );
        }
      }
    }
    return false;
  }

  /// Builds the canonical Android sandbox environment overlay for child
  /// processes (Node.js ACP providers, npm, BusyBox, OpenSSL TLS) under
  /// `files/runtime/`, merging any user-supplied [userEnv] on top.
  Map<String, String> envOverlay({
    Map<String, String> userEnv = const <String, String>{},
  }) {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (rtDir.isEmpty) {
      return Map<String, String>.of(userEnv);
    }
    final certPath = _resolveCaBundlePath(rtDir);
    final runtimeBinPrefix = '$rtDir/bin:$rtDir/npm-global/bin';
    final base = <String, String>{
      'PATH': '$runtimeBinPrefix:/system/bin:/system/xbin',
      'LD_LIBRARY_PATH': '$rtDir/lib',
      'OPENSSL_CONF': '$rtDir/etc/tls/openssl.cnf',
      'OPENSSL_MODULES': '$rtDir/lib/ossl-modules',
      'SSL_CERT_FILE': certPath,
      'NODE_EXTRA_CA_CERTS': certPath,
      'TERMUX_VERSION': '0.118.0-polyglot',
      'SHELL': '$rtDir/bin/bash',
      'BROWSER': '$rtDir/bin/xdg-open',
      'POLYGLOT_OPEN_URL_FILE': '$rtDir/.ipc/open_url.txt',
      'NPM_CONFIG_PREFIX': '$rtDir/npm-global',
      'NPM_CONFIG_CACHE': '$rtDir/tmp/npm-cache',
      'HOME': '$rtDir/home',
      'TMPDIR': '$rtDir/tmp',
      'GIT_PAGER': 'cat',
      'PAGER': 'cat',
    };

    final merged = <String, String>{...base};
    for (final entry in userEnv.entries) {
      final k = entry.key.trim();
      if (k.isEmpty) continue;
      if (k == 'PATH') {
        final userPath = entry.value.trim();
        if (userPath.isEmpty) continue;
        if (userPath.contains('$rtDir/bin')) {
          merged['PATH'] = userPath;
        } else {
          merged['PATH'] = '$runtimeBinPrefix:$userPath';
        }
      } else {
        merged[k] = entry.value;
      }
    }
    return merged;
  }

  static String _resolveCaBundlePath(String rtDir) {
    final tlsCert = '$rtDir/etc/tls/cert.pem';
    if (File(tlsCert).existsSync()) return tlsCert;
    final sslCert = '$rtDir/etc/ssl/cert.pem';
    if (File(sslCert).existsSync()) return sslCert;
    return tlsCert;
  }

  /// Initializes local sandbox folders, attempts to open `libacpd_ffi.so`,
  /// replays persisted local providers, and runs the Android `filesDir`
  /// `execve()` verification probe.
  Future<void> init() async {
    if (_initialized || _disposed) return;
    _initialized = true;

    final isTestInjected = testEnvelopeSender != null;
    if (!isTestInjected && (kIsWeb || !Platform.isAndroid)) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.unsupported,
        execProbeDetail: 'On-device Android runtime is Android-only',
      );
      _notify();
      return;
    }

    String rootDir = '';
    String runtimeDir = '';
    String providersDir = '';
    String workspacesDir = '';
    try {
      final supportDir = await _supportDirProvider();
      rootDir = supportDir.path;
      _supportDirPath = rootDir;
      runtimeDir = p.join(rootDir, 'runtime');
      providersDir = p.join(rootDir, 'providers');
      workspacesDir = p.join(rootDir, 'workspaces');
      await Directory(runtimeDir).create(recursive: true);
      await Directory(p.join(runtimeDir, 'home')).create(recursive: true);
      await Directory(
        p.join(runtimeDir, 'tmp', 'npm-cache'),
      ).create(recursive: true);
      await Directory(p.join(runtimeDir, 'npm-global')).create(recursive: true);
      await Directory(providersDir).create(recursive: true);
      await Directory(workspacesDir).create(recursive: true);
    } catch (err) {
      _diagnostics = _diagnostics.copyWith(
        ffiError: 'Sandbox directory init failed: $err',
        execProbeState: LocalExecProbeState.failed,
        execProbeDetail: 'Sandbox init failed: $err',
      );
      _notify();
      return;
    }

    _diagnostics = _diagnostics.copyWith(
      runtimeDir: runtimeDir,
      workspacesDir: workspacesDir,
    );
    _rootfsDir = p.join(_supportDirPath, 'rootfs');
    _sessionStore.configureDirectory(p.join(_supportDirPath, 'local_sessions'));
    _nativeLibDir = await _nativeLibDirProvider();
    _linuxContainerStatus = LocalLinuxContainerStatus.inspect(
      rootfsDir: _rootfsDir,
      nativeLibDir: _nativeLibDir,
      runtimeDir: runtimeDir,
    );
    await _ensureSandboxShims(runtimeDir);
    if (!isTestInjected && !kIsWeb) {
      _startOpenUrlWatcher(runtimeDir);
    }
    _runtimeStatus = LocalRuntimeStatus.inspect(runtimeDir);
    if (!isTestInjected && !kIsWeb && Platform.isAndroid && !_runtimeStatus.hasNode) {
      await installStagedRuntimeIfPresent();
    }
    _savedProviders = await _loadSavedProviders();

    if (!isTestInjected) {
      try {
        final rt = AcpdFfiRuntime.tryCreate(
          nodeId: kLocalPhoneNodeId,
          nodeName: kLocalPhoneNodeName,
          providersDir: providersDir,
          dataDir: rootDir,
        );
        if (rt == null) {
          _diagnostics = _diagnostics.copyWith(
            ffiLoaded: false,
            ffiError: 'libacpd_ffi.so not packaged in this APK',
          );
        } else {
          _runtime = rt;
          _eventsSub = rt.engineEvents.listen(_handleRawEngineEvent);
          _hydrateFromRegisterEnvelope(rt);
          debugPrint(
            '[LocalAcpdService] Loaded libacpd_ffi.so '
            '(protocol v${rt.protocolVersion}, '
            'platform=${_diagnostics.platform}, arch=${_diagnostics.arch})',
          );
        }
      } catch (err) {
        _diagnostics = _diagnostics.copyWith(
          ffiLoaded: false,
          ffiError: err.toString(),
        );
        debugPrint('[LocalAcpdService] Failed to open libacpd_ffi.so: $err');
      }
    }

    _notify();
    if (isAvailable) {
      // Warm-start the embedded loopback MCP server before replaying sessions
      // so both Settings status and hydrated sessions get the fresh port/token.
      await _resolveMcpServers(null);
      _notify();
    }
    if (isAvailable && _savedProviders.isNotEmpty) {
      await _replaySavedProviders();
    }
    if (isAvailable) {
      _bootstrapSavedSessions();
    }
    if (!isTestInjected) {
      await runFilesDirExecProbe();
    }
  }

  /// Cold-start index bootstrap (Track B2): loads lightweight session headers
  /// from `sessions_index.json` and populates `_localNode.sessions` immediately
  /// with ZERO eager `session.hydrate` RPCs into `libacpd_ffi.so`.
  void _bootstrapSavedSessions() {
    final saved = _sessionStore.loadIndex();
    if (saved.isEmpty) return;
    final cur = _localNode;
    if (cur == null) return;
    final merged = reconcileLocalNodeInventory(
      cur,
      _sessionStore.records,
      indexEntries: _sessionStore.indexEntries,
      previous: cur,
      hasAgentsField: true,
      pendingApprovalsBySession: _pendingApprovalsBySession,
    );
    _localNode = merged;
    _notify();
    PdaDiagnosticsLog.instance.info(
      'local',
      'Indexed ${saved.length} persisted local session(s) for lazy hydration',
    );
  }

  /// Returns `true` when [sessionId] is persisted in [LocalSessionStore] and
  /// has not yet been hydrated into `libacpd_ffi.so`.
  bool needsSessionHydration(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty || _disposed || !isAvailable) return false;
    if (_deletedSessionIds.contains(cleanId)) return false;
    if (_hydratedSessionIds.contains(cleanId)) return false;
    return _sessionStore.hasSession(cleanId);
  }

  /// Lazily hydrates [sessionId] from [LocalSessionStore] into `libacpd_ffi.so`
  /// on demand with single-flight coalescing so concurrent callers share one
  /// `session.hydrate` RPC.
  Future<void> ensureSessionHydrated(String sessionId) async {
    final cleanId = sessionId.trim();
    if (!needsSessionHydration(cleanId)) return;

    final inFlight = _hydrationInFlight[cleanId];
    if (inFlight != null) {
      return inFlight;
    }

    final future = _hydrateSingleSession(cleanId);
    _hydrationInFlight[cleanId] = future;
    try {
      await future;
    } finally {
      if (identical(_hydrationInFlight[cleanId], future)) {
        unawaited(_hydrationInFlight.remove(cleanId));
      }
    }
  }

  Future<void> _hydrateSingleSession(String sessionId) async {
    if (_disposed || !isAvailable) return;
    if (_hydratedSessionIds.contains(sessionId)) return;
    if (_deletedSessionIds.contains(sessionId)) return;
    final startGen = _currentSessionLifecycleGeneration(sessionId);
    final rec = _sessionStore.loadRecord(sessionId);
    if (rec == null) return;

    bool wasCancelledByLifecycle() =>
        _disposed ||
        _deletedSessionIds.contains(sessionId) ||
        _currentSessionLifecycleGeneration(sessionId) != startGen;

    try {
      final mcpServers = await _resolveMcpServers(rec.sessionId);
      if (wasCancelledByLifecycle()) return;

      _hookPipeline.seedSeenCompactions(
        rec.sessionId,
        _extractCompletedCompactionIds(rec.entries),
      );
      _hookPipeline.seedSeenProviderHandoffs(
        rec.sessionId,
        _extractProviderHandoffIds(rec.entries),
      );
      final lifecycleResult = await _hookPipeline.runSessionHydrate(
        SessionLifecycleContext(
          sessionId: rec.sessionId,
          agentId: rec.agentId,
          workspacePath: rec.workspacePath,
          projectId: rec.projectId,
          supportsSystemPrompt: false,
        ),
      );
      if (wasCancelledByLifecycle()) {
        unawaited(
          _hookPipeline.runSessionEnd(
            SessionEndHookContext(
              sessionId: rec.sessionId,
              agentId: rec.agentId,
              workspacePath: rec.workspacePath,
              projectId: rec.projectId,
            ),
          ),
        );
        return;
      }

      final hookSubscriptions = _hookPipeline
          .collectProtocolSubscriptionsJson();
      final hookSystemPromptText =
          MobileSessionHookPipeline.formatContextEnvelope(
            lifecycleResult.systemPromptBlocks,
          );
      final hydratedModelId =
          LocalAcpdService._extractModelIdFromRawConfigOptions(
            rec.configOptions,
          );
      if (hydratedModelId != null) {
        _sessionActiveModelIds[rec.sessionId] = hydratedModelId;
      }
      final hydratePayload = rec.toHydratePayload();
      hydratePayload['compactionPolicy'] = _resolveCompactionPolicy(
        agentId: rec.agentId,
        modelId: hydratedModelId,
      );
      if (mcpServers.isNotEmpty) {
        hydratePayload['mcpServers'] = mcpServers;
      }
      if (hookSystemPromptText.isNotEmpty) {
        hydratePayload['systemPrompt'] = <String, Object?>{
          'mode': 'append',
          'text': hookSystemPromptText,
        };
      }
      if (lifecycleResult.envOverrides.isNotEmpty) {
        hydratePayload['envOverrides'] = lifecycleResult.envOverrides;
      }
      if (hookSubscriptions.isNotEmpty) {
        hydratePayload['hookSubscriptions'] = hookSubscriptions;
      }
      _pendingEvictionSessionIds.remove(rec.sessionId);
      _pendingEvictionCorrIdBySession.remove(rec.sessionId);
      final env = HubEnvelope(
        type: LocalHubMessageType.sessionHydrate,
        nodeId: kLocalPhoneNodeId,
        payload: hydratePayload,
      );
      final ack = await _sendCorrelated(env);
      if (wasCancelledByLifecycle()) {
        // Session was deleted while `session.hydrate` was already in-flight to
        // Rust: send an immediate cleanup `session.delete` so it cannot stay
        // alive in Rust or re-create `<sid>.json` on disk.
        if (!_disposed && isAvailable) {
          sendEnvelope(
            HubEnvelope(
              type: LocalHubMessageType.sessionDelete,
              nodeId: kLocalPhoneNodeId,
              payload: <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': rec.sessionId,
              },
            ),
          );
        }
        unawaited(
          _hookPipeline.runSessionEnd(
            SessionEndHookContext(
              sessionId: rec.sessionId,
              agentId: rec.agentId,
              workspacePath: rec.workspacePath,
              projectId: rec.projectId,
            ),
          ),
        );
        return;
      }
      _hydratedSessionIds.add(rec.sessionId);
      final rawSession = ack['session'];
      final HubRemoteSession header;
      if (rawSession is Map) {
        final parsed = HubRemoteSession.fromJson(
          rawSession.map((k, v) => MapEntry(k.toString(), v)),
          fallbackNodeId: kLocalPhoneNodeId,
        );
        header = reconcileLocalSessionHeader(
          parsed,
          rec,
          indexEntry: _sessionStore.indexEntryFor(rec.sessionId),
        );
      } else {
        header =
            _sessionStore
                .indexEntryFor(rec.sessionId)
                ?.toHubRemoteSession(nodeId: kLocalPhoneNodeId) ??
            HubRemoteSession(
              id: rec.sessionId,
              nodeId: kLocalPhoneNodeId,
              title: rec.effectiveTitle.trim().isNotEmpty
                  ? rec.effectiveTitle.trim()
                  : 'Session',
              agentId: rec.agentId,
              status: 'idle',
              workspacePath: rec.workspacePath,
              projectId: rec.projectId,
              pinned: rec.pinned,
              entryCount: rec.entries.length,
              updatedAt: rec.sortTimestamp(),
            );
      }
      _upsertLocalNodeSession(header);
      onSessionHydrated?.call(rec.sessionId);
      PdaDiagnosticsLog.instance.debug(
        'local',
        'Lazily hydrated local session ${rec.sessionId} (${rec.entries.length} entries)',
      );
    } catch (err) {
      unawaited(
        _hookPipeline.runSessionEnd(
          SessionEndHookContext(
            sessionId: rec.sessionId,
            agentId: rec.agentId,
            workspacePath: rec.workspacePath,
            projectId: rec.projectId,
          ),
        ),
      );
      if (wasCancelledByLifecycle()) {
        return;
      }
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Failed hydrating local session ${rec.sessionId}: $err',
      );
      rethrow;
    }
  }

  /// Evicts an inactive, completely idle, cleanly persisted local session from
  /// both `libacpd_ffi.so` (`session.disconnect(evict: true)`) and the Dart
  /// full-record LRU cache while preserving its lightweight header in
  /// `localNode.sessions` and `LocalSessionStore.indexEntries`.
  ///
  /// Never evicts sessions with active turns, approvals, queues, side branches,
  /// background tasks, in-flight hydration, in-flight RPCs, or unsaved/pending
  /// disk writes.
  bool evictColdIdleSession(String sessionId) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty || _disposed) return false;
    if (_busySessionIds.contains(cleanId) ||
        _compactingSessionIds.contains(cleanId) ||
        _queuedSessionIds.contains(cleanId) ||
        _steerSessionIds.contains(cleanId) ||
        _sideBranchSessionIds.contains(cleanId) ||
        _backgroundTaskSessionIds.contains(cleanId) ||
        (_pendingApprovalsBySession[cleanId]?.isNotEmpty ?? false) ||
        _hydrationInFlight.containsKey(cleanId) ||
        (_inFlightSessionRpcCounts[cleanId] ?? 0) > 0) {
      return false;
    }
    if (_sessionStore.isRecordDirtyOrPendingWrite(cleanId)) {
      return false;
    }
    final existingSessions = _localNode?.sessions;
    if (existingSessions != null) {
      for (final s in existingSessions) {
        if (s.id == cleanId &&
            (isActiveSessionStatus(s.status) ||
                s.hasPendingPermission ||
                s.hasPendingQuestion ||
                s.queuedPromptCount > 0)) {
          return false;
        }
      }
    }

    var evicted = false;
    if (_hydratedSessionIds.contains(cleanId) &&
        isAvailable &&
        _sessionStore.hasSession(cleanId)) {
      _hydratedSessionIds.remove(cleanId);
      _engineSubscribedSessionIds.remove(cleanId);
      _pendingEvictionSessionIds.add(cleanId);
      _clearIdleTracking(cleanId);
      _sessionActiveModelIds.remove(cleanId);
      final disconnectEnv = HubEnvelope(
        type: LocalHubMessageType.sessionDisconnect,
        nodeId: kLocalPhoneNodeId,
        payload: <String, Object?>{'sessionId': cleanId, 'evict': true},
      );
      _pendingEvictionCorrIdBySession[cleanId] = disconnectEnv.id;
      sendEnvelope(disconnectEnv);
      evicted = true;
    }
    if (_sessionStore.evictRecordIfClean(cleanId)) {
      evicted = true;
    }
    return evicted;
  }

  Future<void> _replaySavedProviders() async {
    for (final cfg in _savedProviders) {
      if (_disposed || !isAvailable) break;
      try {
        await upsertProvider(
          id: cfg.id,
          name: cfg.name,
          providerKind: cfg.providerKind,
          command: cfg.command,
          args: cfg.args,
          env: cfg.env,
          fallbackSearchPaths: cfg.fallbackSearchPaths,
          persist: false,
        );
      } catch (err) {
        debugPrint(
          '[LocalAcpdService] Failed to replay provider "${cfg.id}": $err',
        );
      }
    }
  }

  Future<File?> _resolveProvidersFile() async {
    var root = _supportDirPath;
    if (root.isEmpty) {
      try {
        final dir = await _supportDirProvider();
        root = dir.path;
        _supportDirPath = root;
      } catch (_) {
        return null;
      }
    }
    final dir = Directory(root);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return File(p.join(root, LocalAcpdService._providersFileName));
  }

  Future<List<LocalProviderConfig>> _loadSavedProviders() async {
    try {
      final file = await _resolveProvidersFile();
      if (file == null) return const <LocalProviderConfig>[];
      final rawList = await readEncryptedProvidersFile(file, _secretCipher);
      final parsed = <LocalProviderConfig>[
        for (final map in rawList) LocalProviderConfig.fromJson(map),
      ].where((cfg) => cfg.id.isNotEmpty && cfg.command.isNotEmpty).toList();
      return List<LocalProviderConfig>.unmodifiable(parsed);
    } catch (err) {
      debugPrint('[LocalAcpdService] Failed reading local_providers.json: $err');
      return const <LocalProviderConfig>[];
    }
  }

  Future<void> _persistSavedProviders() async {
    final file = await _resolveProvidersFile();
    if (file == null) return;
    await writeEncryptedProvidersFile(
      file,
      _savedProviders.map((e) => e.toJson()).toList(growable: false),
      _secretCipher,
    );
  }

  void _hydrateFromRegisterEnvelope(AcpdFfiRuntime rt) {
    final regEnv = rt.getNodeRegisterEnvelope();
    final payload = regEnv['payload'];
    final map = payload is Map<Object?, Object?>
        ? payload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    final platform = (map['platform'] as String?)?.trim() ?? 'android';
    final arch = (map['arch'] as String?)?.trim() ?? 'aarch64';
    final appVersion = (map['appVersion'] as String?)?.trim() ?? '';

    final nodeJson = <String, Object?>{
      ...map,
      'nodeId': kLocalPhoneNodeId,
      'name': kLocalPhoneNodeName,
      'kind': 'local',
      'platform': platform,
      'arch': arch,
      'online': true,
      'status': 'online',
    };
    _localNode = HubNodeInfo.fromJson(nodeJson);
    _diagnostics = _diagnostics.copyWith(
      ffiLoaded: true,
      protocolVersion: rt.protocolVersion,
      libraryPath: rt.libraryPath ?? 'libacpd_ffi.so',
      platform: platform,
      arch: arch,
      appVersion: appVersion,
      clearFfiError: true,
    );
  }

  @visibleForTesting
  void handleRawEngineEventForTesting(Map<String, Object?> raw) =>
      _handleRawEngineEvent(raw);

  void _handleRawEngineEvent(Map<String, Object?> raw) {
    if (_disposed) return;
    try {
      final parsed = HubEnvelope.fromJson(raw);
      final env = (parsed.nodeId != null && parsed.nodeId!.isNotEmpty)
          ? parsed
          : HubEnvelope(
              version: parsed.version,
              id: parsed.id,
              type: parsed.type,
              timestamp: parsed.timestamp,
              nodeId: kLocalPhoneNodeId,
              correlationId: parsed.correlationId,
              payload: parsed.payload,
            );

      if (env.type == HubMessageType.hostHookInvoke) {
        unawaited(_handleHostHookInvoke(env));
        return;
      }

      final corrId = env.correlationId;
      if (corrId != null && corrId.isNotEmpty) {
        // Clear pending eviction marker when the correlated disconnect ack lands.
        String? ackedEvictedSid;
        for (final entry in _pendingEvictionCorrIdBySession.entries) {
          if (entry.value == corrId) {
            ackedEvictedSid = entry.key;
            break;
          }
        }
        if (ackedEvictedSid != null) {
          _pendingEvictionCorrIdBySession.remove(ackedEvictedSid);
          _pendingEvictionSessionIds.remove(ackedEvictedSid);
        }
        final pending = _pendingRpcs.remove(corrId);
        if (pending != null && !pending.isCompleted) {
          if (env.type == HubMessageType.error) {
            final code = (env.payload['code'] as String?)?.trim();
            final msg =
                (env.payload['message'] as String?)?.trim() ??
                'Local engine RPC failed';
            PdaDiagnosticsLog.instance.error(
              'local',
              'RPC error${code != null && code.isNotEmpty ? ' [$code]' : ''}: $msg',
            );
            pending.completeError(
              HubRelayException(
                msg.isNotEmpty ? msg : 'Local engine RPC failed',
                code: code,
              ),
            );
          } else {
            pending.complete(env.payload);
          }
        }
      }

      if (env.type == LocalHubMessageType.providerAuthStderr) {
        final providerId = (env.payload['providerId'] as String?)?.trim() ?? '';
        final line = (env.payload['line'] as String?) ?? '';
        if (!_authStderrController.isClosed) {
          _authStderrController.add((providerId: providerId, line: line));
        }
      }

      var eventSessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
      if (eventSessionId.isEmpty && env.payload['header'] is Map) {
        eventSessionId =
            ((env.payload['header']! as Map)['id'] as String?)?.trim() ?? '';
      }
      if (eventSessionId.isNotEmpty &&
          _deletedSessionIds.contains(eventSessionId) &&
          (env.type == HubMessageType.sessionSnapshot ||
              env.type == HubMessageType.sessionDelta ||
              env.type == HubMessageType.approvalRequested ||
              env.type == HubMessageType.approvalResolved)) {
        return;
      }

      if (env.type == HubMessageType.sessionSnapshot ||
          env.type == HubMessageType.sessionDelta ||
          env.type == HubMessageType.nodeInventory) {
        _sessionStore.ingestEnvelope(env);
        _maybeSyncCompactionPolicyFromEnvelope(env);
      }

      _trackIdleLifecycleFromEnvelope(env);
      _observeHookLifecycleFromEnvelope(env);

      if (env.type == HubMessageType.nodeInventory) {
        final payload = env.payload;
        final hasAgentsField =
            payload.containsKey('agents') && payload['agents'] is List;
        final rawUpdated = HubNodeInfo.fromJson(<String, Object?>{
          ...payload,
          'nodeId': kLocalPhoneNodeId,
          'name': kLocalPhoneNodeName,
          'kind': 'local',
          'platform': _diagnostics.platform.isNotEmpty
              ? _diagnostics.platform
              : 'android',
          'arch': _diagnostics.arch.isNotEmpty ? _diagnostics.arch : 'aarch64',
          if (_diagnostics.appVersion.isNotEmpty)
            'appVersion': _diagnostics.appVersion,
          'online': true,
          'status': 'online',
        });
        final filteredSessions = _deletedSessionIds.isEmpty
            ? rawUpdated.sessions
            : rawUpdated.sessions
                  .where((s) => !_deletedSessionIds.contains(s.id.trim()))
                  .toList(growable: false);
        final updated = rawUpdated.copyWith(
          sessions: List<HubRemoteSession>.unmodifiable(filteredSessions),
        );
        final incomingIds = <String>{
          for (final s in updated.sessions)
            if (s.id.trim().isNotEmpty) s.id.trim(),
        };
        for (final evictedId in _pendingEvictionSessionIds.toList()) {
          if (!incomingIds.contains(evictedId)) {
            _pendingEvictionSessionIds.remove(evictedId);
            _pendingEvictionCorrIdBySession.remove(evictedId);
          }
        }
        // Reconcile `_hydratedSessionIds` against authoritative `node.inventory`
        // so Rust-side evictions never leave stale hydrated entries behind.
        final droppedHydrated = <String>[
          for (final id in _hydratedSessionIds)
            if (!incomingIds.contains(id) &&
                !_hydrationInFlight.containsKey(id))
              id,
        ];
        for (final id in droppedHydrated) {
          _hydratedSessionIds.remove(id);
          _engineSubscribedSessionIds.remove(id);
        }
        for (final id in incomingIds) {
          if (!_pendingEvictionSessionIds.contains(id) &&
              !_deletedSessionIds.contains(id)) {
            _hydratedSessionIds.add(id);
          }
        }
        _localNode = reconcileLocalNodeInventory(
          updated,
          _sessionStore.records,
          indexEntries: _sessionStore.indexEntries,
          previous: _localNode,
          hasAgentsField: hasAgentsField,
          pendingApprovalsBySession: _pendingApprovalsBySession,
        );
        _notify();
      } else if (_localNode != null &&
          (env.type == HubMessageType.sessionSnapshot ||
              env.type == HubMessageType.sessionDelta ||
              env.type == HubMessageType.approvalRequested ||
              env.type == HubMessageType.approvalResolved)) {
        final sid = eventSessionId;
        if (sid.isNotEmpty &&
            !_pendingEvictionSessionIds.contains(sid) &&
            !_deletedSessionIds.contains(sid) &&
            (env.type == HubMessageType.sessionSnapshot ||
                env.type == HubMessageType.sessionDelta)) {
          _hydratedSessionIds.add(sid);
          _engineSubscribedSessionIds.add(sid);
        }
        final storeRec =
            sid.isNotEmpty ? _sessionStore.getLoadedRecord(sid) : null;
        final storeIdx =
            sid.isNotEmpty ? _sessionStore.indexEntryFor(sid) : null;
        final projected = projectLocalSessionEnvelope(
          currentNode: _localNode!,
          envelope: env,
          pendingApprovalsBySession: _pendingApprovalsBySession,
          storeRecord: storeRec,
          storeIndexEntry: storeIdx,
          storeEntryCount: storeRec?.entries.length ?? storeIdx?.entryCount,
          storeUpdatedAt: storeRec != null && storeRec.hasAuthoritativeTimestamp
              ? storeRec.sortTimestamp()
              : (storeIdx != null && storeIdx.hasAuthoritativeTimestamp
                    ? storeIdx.sortTimestamp()
                    : null),
          localNodeId: kLocalPhoneNodeId,
        );
        if (projected != null) {
          _localNode = projected;
          _notify();
        }
      }

      if (!_envelopeController.isClosed) {
        _envelopeController.add(env);
      }
      onEnvelope?.call(env);
    } catch (err) {
      debugPrint('[LocalAcpdService] Ignored malformed engine event: $err');
    }
  }

  MobileSessionHookPipeline _buildDefaultHookPipeline() =>
      MobileSessionHookPipeline(
        runners: <LifecycleHookRunner>[
          MobileCapabilityBootstrapHook(
            mountedMcpServerNamesProvider: _resolveMountedMcpServerNames,
            hasExistingTranscriptProvider: _hasExistingTranscriptForSession,
          ),
        ],
      );

  void _cacheResolvedMcpServerNames(List<Map<String, Object?>> servers) {
    if (servers.isEmpty) return;
    final names = <String>[];
    final seen = <String>{};
    for (final server in servers) {
      final raw = (server['name'] as String?)?.trim() ?? '';
      if (raw.isEmpty || !seen.add(raw)) continue;
      names.add(raw);
    }
    if (names.isNotEmpty) {
      _lastResolvedMcpServerNames = List<String>.unmodifiable(names);
    }
  }

  List<String> _resolveMountedMcpServerNames() {
    final provider = _mountedMcpServerNamesProvider;
    if (provider != null) {
      final provided = provider();
      if (provided.isNotEmpty) return provided;
    }
    if (_lastResolvedMcpServerNames.isNotEmpty) {
      return _lastResolvedMcpServerNames;
    }
    return MobileCapabilityBootstrapHook.defaultMcpServerNames;
  }

  bool _hasExistingTranscriptForSession(String sessionId) {
    final rec = _sessionStore.getLoadedRecord(sessionId);
    if (rec != null && rec.entries.isNotEmpty) return true;
    final idx = _sessionStore.indexEntryFor(sessionId);
    if (idx != null && idx.entryCount > 0) return true;
    final sessions = _localNode?.sessions;
    if (sessions != null) {
      for (final s in sessions) {
        if (s.id == sessionId && s.entryCount > 0) return true;
      }
    }
    return false;
  }

  static List<String> _extractCompletedCompactionIds(
    List<Map<String, Object?>> entries,
  ) {
    final ids = <String>[];
    for (final entry in entries) {
      if (entry['type'] != 'compaction') continue;
      if (!isMainlineRawTranscriptEntry(entry)) continue;
      final status = (entry['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status != 'completed') continue;
      final id = (entry['id'] as String?)?.trim() ?? '';
      if (id.isNotEmpty) {
        ids.add(id);
      }
    }
    return ids;
  }

  static List<String> _extractProviderHandoffIds(
    List<Map<String, Object?>> entries,
  ) {
    final ids = <String>[];
    for (final entry in entries) {
      if (entry['type'] != 'provider_handoff') continue;
      if (!isMainlineRawTranscriptEntry(entry)) continue;
      if (!_isEffectiveProviderHandoff(entry)) continue;
      final id = (entry['id'] as String?)?.trim() ?? '';
      if (id.isNotEmpty) {
        ids.add(id);
      }
    }
    return ids;
  }

  static bool _isEffectiveProviderHandoff(Map<String, Object?> entry) {
    final fromAgent = (entry['fromAgentId'] as String?)?.trim() ?? '';
    final toAgent = (entry['toAgentId'] as String?)?.trim() ?? '';
    if (toAgent.isEmpty) return false;
    return fromAgent != toAgent;
  }

  void _observeHookLifecycleFromEnvelope(HubEnvelope env) {
    final headerRaw = env.payload['header'];
    final headerMap = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    var sessionId = (env.payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) {
      sessionId = (headerMap['id'] as String?)?.trim() ?? '';
    }
    if (sessionId.isEmpty) return;

    if (env.type == HubMessageType.sessionSnapshot) {
      final rawEntries = env.payload['entries'];
      final entries = <Map<String, Object?>>[];
      if (rawEntries is List) {
        for (final raw in rawEntries) {
          if (raw is Map) {
            entries.add(raw.map((k, v) => MapEntry(k.toString(), v)));
          }
        }
      }
      _hookPipeline.notifySnapshotResync(
        sessionId,
        completedCompactionIds: _extractCompletedCompactionIds(entries),
        providerHandoffIds: _extractProviderHandoffIds(entries),
        hasTranscript: entries.isNotEmpty,
      );
      return;
    }

    if (env.type != HubMessageType.sessionDelta) return;
    final ops = env.payload['ops'];
    if (ops is! List) return;

    for (final rawOp in ops) {
      if (rawOp is! Map) continue;
      final kind = HubDeltaOpKind.tryParse(rawOp['op'] as String?);
      if (kind != HubDeltaOpKind.entryAppend &&
          kind != HubDeltaOpKind.entryUpdate) {
        continue;
      }
      final rawEntry = rawOp['entry'];
      if (rawEntry is! Map) continue;
      final entryMap = rawEntry.map((k, v) => MapEntry(k.toString(), v));
      if (!isMainlineRawTranscriptEntry(entryMap)) continue;
      final opEntryId = (rawOp['entryId'] as String?)?.trim() ?? '';
      final rawEntryId = opEntryId.isNotEmpty
          ? opEntryId
          : ((entryMap['id'] as String?)?.trim() ?? '');

      final entryType = entryMap['type'];
      if (entryType == 'compaction') {
        final entryStatus =
            (entryMap['status'] as String?)?.trim().toLowerCase() ?? '';
        if (entryStatus == 'completed') {
          _hookPipeline.notifyCompactionCompleted(
            sessionId,
            compactionEntryId: rawEntryId.isNotEmpty ? rawEntryId : null,
          );
        }
      } else if (entryType == 'provider_handoff' &&
          _isEffectiveProviderHandoff(entryMap)) {
        _hookPipeline.notifyProviderSwitched(
          sessionId,
          handoffEntryId: rawEntryId.isNotEmpty ? rawEntryId : null,
        );
      }
    }
  }

  Future<void> _handleHostHookInvoke(HubEnvelope env) async {
    HostHookInvokePayload? invoke;
    Object? parseError;
    try {
      invoke = HostHookInvokePayload.tryFromJson(env.payload);
    } catch (err) {
      parseError = err;
    }

    if (invoke == null) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Malformed host.hook.invoke payload'
            '${parseError != null ? ': $parseError' : ''}',
      );
      final rawInvocationRaw = env.payload['invocationId'];
      final rawSessionRaw = env.payload['sessionId'];
      final rawInvocationId = rawInvocationRaw is String
          ? rawInvocationRaw.trim()
          : '';
      final rawSessionId = rawSessionRaw is String ? rawSessionRaw.trim() : '';
      if (rawInvocationId.isNotEmpty &&
          rawSessionId.isNotEmpty &&
          !_disposed &&
          isAvailable) {
        final rawEventWire = env.payload['event'];
        final rawPolicyWire = env.payload['failurePolicy'];
        final rawEvent = ProtocolHookEvent.fromWire(
          rawEventWire is String ? rawEventWire : null,
        );
        final rawPolicy = HookFailurePolicy.fromWire(
          rawPolicyWire is String ? rawPolicyWire : null,
        );
        final fallback = HostHookResultPayload(
          invocationId: rawInvocationId,
          sessionId: rawSessionId,
          action: rawPolicy == HookFailurePolicy.failClosed
              ? (rawEvent == ProtocolHookEvent.onPermissionRequest
                    ? HookAction.deny
                    : HookAction.reject)
              : (rawEvent == ProtocolHookEvent.onPermissionRequest
                    ? HookAction.ask
                    : HookAction.continueAction),
          error:
              parseError?.toString() ?? 'Malformed host.hook.invoke payload',
        );
        sendEnvelope(
          HubEnvelope(
            type: HubMessageType.hostHookResult,
            nodeId: kLocalPhoneNodeId,
            correlationId: env.id.isNotEmpty ? env.id : null,
            payload: fallback.toJson(),
          ),
        );
      }
      return;
    }

    HostHookResultPayload result;
    try {
      result = await _hookPipeline.evaluateProtocolHook(invoke);
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Hook pipeline failed for ${invoke.event.wireValue}: $err',
      );
      result = HostHookResultPayload(
        invocationId: invoke.invocationId,
        sessionId: invoke.sessionId,
        action: invoke.failurePolicy == HookFailurePolicy.failClosed
            ? (invoke.event == ProtocolHookEvent.onPermissionRequest
                  ? HookAction.deny
                  : HookAction.reject)
            : (invoke.event == ProtocolHookEvent.onPermissionRequest
                  ? HookAction.ask
                  : HookAction.continueAction),
        error: err.toString(),
      );
    }

    if (_disposed || !isAvailable) return;
    sendEnvelope(
      HubEnvelope(
        type: HubMessageType.hostHookResult,
        nodeId: kLocalPhoneNodeId,
        correlationId: env.id.isNotEmpty ? env.id : null,
        payload: result.toJson(),
      ),
    );
  }
}
