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
    _linuxContainerStatus = LocalLinuxContainerStatus.inspect(
      rootfsDir: _rootfsDir,
      nativeLibDir: _nativeLibDir,
      runtimeDir: _diagnostics.runtimeDir,
    );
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
    if (!kIsWeb && Platform.isAndroid && testEnvelopeSender == null) {
      try {
        await LocalAcpdService._platformChannel.invokeMethod<bool>('startKeepAlive', <String, Object>{
          'reason': 'Installing embedded Ubuntu 24.04 Linux container',
        });
      } catch (_) {}
    }
    try {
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
    } finally {
      if (!kIsWeb && Platform.isAndroid && testEnvelopeSender == null) {
        try {
          await LocalAcpdService._platformChannel.invokeMethod<bool>('stopKeepAlive');
        } catch (_) {}
      }
    }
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
      await _hydrateSavedSessions();
    }
    if (!isTestInjected) {
      await runFilesDirExecProbe();
    }
  }

  Future<void> _hydrateSavedSessions() async {
    final saved = _sessionStore.loadAll();
    if (saved.isEmpty) return;
    var hydrated = 0;
    // Hydrate oldest -> newest so `_upsertLocalNodeSession` leaves the most
    // recently updated session at the top of `_localNode.sessions`.
    for (final rec in saved.reversed) {
      if (_disposed || !isAvailable) break;
      try {
        final mcpServers = await _resolveMcpServers(rec.sessionId);
        final hydratedModelId = LocalAcpdService._extractModelIdFromRawConfigOptions(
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
        final env = HubEnvelope(
          type: LocalHubMessageType.sessionHydrate,
          nodeId: kLocalPhoneNodeId,
          payload: hydratePayload,
        );
        final ack = await _sendCorrelated(env);
        final rawSession = ack['session'];
        final HubRemoteSession header;
        if (rawSession is Map) {
          header = HubRemoteSession.fromJson(
            rawSession.map((k, v) => MapEntry(k.toString(), v)),
            fallbackNodeId: kLocalPhoneNodeId,
          );
        } else {
          header = HubRemoteSession(
            id: rec.sessionId,
            nodeId: kLocalPhoneNodeId,
            title: rec.title.trim().isNotEmpty ? rec.title.trim() : 'Session',
            agentId: rec.agentId,
            status: 'idle',
            workspacePath: rec.workspacePath,
            projectId: rec.projectId,
            entryCount: rec.entries.length,
            updatedAt: rec.sortTimestamp(),
          );
        }
        _upsertLocalNodeSession(header);
        hydrated++;
      } catch (err) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Failed hydrating local session ${rec.sessionId}: $err',
        );
      }
    }
    if (hydrated > 0) {
      PdaDiagnosticsLog.instance.info(
        'local',
        'Hydrated $hydrated/${saved.length} persisted local session(s)',
      );
    }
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

  static const Set<String> _correlatedResultTypes = <String>{
    HubMessageType.ack,
    HubMessageType.sessionBranchBroadcastResult,
    HubMessageType.sessionBranchLandResult,
    HubMessageType.sessionBranchLandBatchResult,
    HubMessageType.sessionBranchPeekResult,
    HubMessageType.sessionBranchDisposed,
    HubMessageType.sessionMainlineResetResult,
  };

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

      final corrId = env.correlationId;
      if (corrId != null && corrId.isNotEmpty) {
        final pending = _pendingRpcs[corrId];
        if (pending != null) {
          if (_correlatedResultTypes.contains(env.type)) {
            _pendingRpcs.remove(corrId);
            if (!pending.isCompleted) {
              pending.complete(env.payload);
            }
          } else if (env.type == HubMessageType.error) {
            _pendingRpcs.remove(corrId);
            final code = (env.payload['code'] as String?)?.trim();
            final msg =
                (env.payload['message'] as String?)?.trim() ??
                'Local engine RPC failed';
            PdaDiagnosticsLog.instance.error(
              'local',
              'RPC error${code != null && code.isNotEmpty ? ' [$code]' : ''}: $msg',
            );
            if (!pending.isCompleted) {
              pending.completeError(
                HubRelayException(
                  msg.isNotEmpty ? msg : 'Local engine RPC failed',
                  code: code,
                ),
              );
            }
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

      if (env.type == HubMessageType.sessionSnapshot ||
          env.type == HubMessageType.sessionDelta ||
          env.type == HubMessageType.nodeInventory) {
        _sessionStore.ingestEnvelope(env);
        _maybeSyncCompactionPolicyFromEnvelope(env);
      }

      _trackIdleLifecycleFromEnvelope(env);

      if (env.type == HubMessageType.nodeInventory) {
        final payload = env.payload;
        final updated = HubNodeInfo.fromJson(<String, Object?>{
          ...payload,
          'nodeId': kLocalPhoneNodeId,
          'name': kLocalPhoneNodeName,
          'kind': 'local',
          'platform': _diagnostics.platform.isNotEmpty
              ? _diagnostics.platform
              : 'android',
          'arch': _diagnostics.arch.isNotEmpty ? _diagnostics.arch : 'aarch64',
          'online': true,
          'status': 'online',
        });
        _localNode = updated;
        _notify();
      } else if (_localNode != null &&
          (env.type == HubMessageType.sessionSnapshot ||
              env.type == HubMessageType.sessionDelta ||
              env.type == HubMessageType.approvalRequested ||
              env.type == HubMessageType.approvalResolved)) {
        final sid = (env.payload['sessionId'] as String?)?.trim() ?? '';
        final projected = projectLocalSessionEnvelope(
          currentNode: _localNode!,
          envelope: env,
          pendingApprovalsBySession: _pendingApprovalsBySession,
          storeEntryCount: sid.isNotEmpty
              ? _sessionStore.records[sid]?.entries.length
              : null,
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

}
