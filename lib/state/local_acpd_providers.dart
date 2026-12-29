part of 'local_acpd_service.dart';

/// Provider CRUD, probe/auth flows, local shell execution, exec probe,
/// and sandbox shim management for [LocalAcpdService].
extension LocalAcpdProviders on LocalAcpdService {
  /// Registers or updates a local ACP provider manifest in `AcpdEngine`,
  /// injecting the Android sandbox runtime environment overlay and optionally
  /// persisting the user profile to `<supportDir>/local_providers.json`.
  Future<void> upsertProvider({
    required String id,
    required String name,
    String providerKind = 'custom',
    required String command,
    List<String> args = const <String>[],
    Map<String, String> env = const <String, String>{},
    List<String> fallbackSearchPaths = const <String>[],
    bool persist = true,
  }) async {
    final cleanId = id.trim();
    final cleanName = name.trim().isNotEmpty ? name.trim() : cleanId;
    final cleanCommand = command.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError.value(id, 'id', 'Provider ID cannot be empty.');
    }
    if (cleanCommand.isEmpty) {
      throw ArgumentError.value(
        command,
        'command',
        'Provider command cannot be empty.',
      );
    }

    final rtDir = _diagnostics.runtimeDir.trim();
    final effectiveFallbacks = <String>{
      if (rtDir.isNotEmpty) '$rtDir/bin',
      if (rtDir.isNotEmpty) '$rtDir/npm-global/bin',
      for (final pathEntry in fallbackSearchPaths)
        if (pathEntry.trim().isNotEmpty) pathEntry.trim(),
    }.toList(growable: false);

    final effectiveEnv = envOverlay(userEnv: env);

    final wireEnv = HubEnvelope(
      type: LocalHubMessageType.providersUpsert,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'id': cleanId,
        'name': cleanName,
        'providerKind': providerKind.trim().isNotEmpty
            ? providerKind.trim()
            : 'custom',
        'command': cleanCommand,
        'args': args,
        'env': effectiveEnv,
        'fallbackSearchPaths': effectiveFallbacks,
      },
    );
    await _sendCorrelated(wireEnv);

    if (persist) {
      final config = LocalProviderConfig(
        id: cleanId,
        name: cleanName,
        providerKind: providerKind.trim().isNotEmpty
            ? providerKind.trim()
            : 'custom',
        command: cleanCommand,
        args: List<String>.unmodifiable(args),
        env: Map<String, String>.unmodifiable(env),
        fallbackSearchPaths: List<String>.unmodifiable(fallbackSearchPaths),
      );
      final next = List<LocalProviderConfig>.of(_savedProviders);
      final idx = next.indexWhere((p) => p.id == cleanId);
      if (idx >= 0) {
        next[idx] = config;
      } else {
        next.add(config);
      }
      _savedProviders = List<LocalProviderConfig>.unmodifiable(next);
      await _persistSavedProviders();
      _notify();
    }
  }

  /// Removes a local ACP provider from `AcpdEngine` and `<supportDir>/local_providers.json`.
  Future<void> removeProvider(String providerId, {bool persist = true}) async {
    final cleanId = providerId.trim();
    if (cleanId.isEmpty) return;
    final env = HubEnvelope(
      type: LocalHubMessageType.providersRemove,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{'providerId': cleanId},
    );
    await _sendCorrelated(env);
    if (persist) {
      _savedProviders = List<LocalProviderConfig>.unmodifiable(
        _savedProviders.where((p) => p.id != cleanId),
      );
      await _persistSavedProviders();
      _notify();
    }
  }

  /// Runs an ACP `initialize` + optional `session/new` probe for [providerId].
  Future<Map<String, Object?>> probeProvider(
    String providerId, {
    String? workingDirectory,
    bool includeSessionProbe = true,
    bool includeModelConfigProbe = false,
  }) async {
    final cwd = (workingDirectory != null && workingDirectory.trim().isNotEmpty)
        ? workingDirectory.trim()
        : (_diagnostics.workspacesDir.trim().isNotEmpty
              ? _diagnostics.workspacesDir.trim()
              : null);
    final env = HubEnvelope(
      type: LocalHubMessageType.providerProbe,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'providerId': providerId.trim(),
        'workingDirectory': ?cwd,
        'includeSessionProbe': includeSessionProbe,
        'includeModelConfigProbe': includeModelConfigProbe,
      },
    );
    return _sendCorrelated(env, timeout: const Duration(seconds: 60));
  }

  /// Starts an ACP `authenticate` flow for [providerId]. Live stderr lines
  /// (OAuth URLs / device codes) stream on [authStderrLines].
  ///
  /// For native Android `agy` (`oauth-personal`), uses `agy login --no-browser`
  /// directly (lightweight `https://accounts.google.com/o/oauth2/auth` OAuth
  /// URL + pasted callback code/URL) instead of `agy`'s 15.6 MB desktop
  /// `/onboarding` web SPA, which freezes mobile Chrome.
  Future<Map<String, Object?>> authenticateProvider({
    required String providerId,
    required String methodId,
    String? workingDirectory,
    Map<String, Object?>? meta,
    bool logoutFirst = false,
  }) async {
    final cleanId = providerId.trim();
    final cleanMethod = methodId.trim();
    final cwd = (workingDirectory != null && workingDirectory.trim().isNotEmpty)
        ? workingDirectory.trim()
        : (_diagnostics.workspacesDir.trim().isNotEmpty
              ? _diagnostics.workspacesDir.trim()
              : null);

    final allowCliAuth = testEnvelopeSender == null || _hasCustomProcessStarter;
    if (allowCliAuth &&
        cleanId == 'agy' &&
        (cleanMethod == 'oauth-personal' || cleanMethod == 'oauth')) {
      final savedCfg = _savedProviders
          .where((cfg) => cfg.id == cleanId)
          .firstOrNull;
      final rawCmd = (savedCfg != null && savedCfg.command.trim().isNotEmpty)
          ? savedCfg.command.trim()
          : 'agy';
      final candidateCmd = p.isAbsolute(rawCmd)
          ? rawCmd
          : (runtimeDir.isNotEmpty ? p.join(runtimeDir, 'bin', rawCmd) : '');
      if (candidateCmd.isNotEmpty && File(candidateCmd).existsSync()) {
        return _authenticateAgyViaCliLogin(
          agyBin: candidateCmd,
          savedEnv: savedCfg?.env ?? const <String, String>{},
          cwd: cwd,
        );
      }
    }

    if (allowCliAuth &&
        cleanId == 'claude' &&
        (cleanMethod == 'oauth' || cleanMethod == 'claude-login')) {
      final savedCfg = _savedProviders
          .where((cfg) => cfg.id == cleanId)
          .firstOrNull;
      final claudeBin = runtimeDir.isNotEmpty
          ? p.join(runtimeDir, 'bin', 'claude')
          : '';
      if (claudeBin.isNotEmpty && File(claudeBin).existsSync()) {
        return _authenticateClaudeViaCliLogin(
          claudeBin: claudeBin,
          savedEnv: savedCfg?.env ?? const <String, String>{},
          cwd: cwd,
        );
      }
    }

    final env = HubEnvelope(
      type: LocalHubMessageType.providerAuth,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'providerId': cleanId,
        'methodId': cleanMethod,
        'workingDirectory': ?cwd,
        if (meta != null && meta.isNotEmpty) 'meta': meta,
        if (logoutFirst) 'logoutFirst': true,
      },
    );
    return _sendCorrelated(env, timeout: const Duration(minutes: 5));
  }

  static const Duration _openUrlDedupeWindow = Duration(seconds: 30);
  static final RegExp _ansiEscapePattern = RegExp(
    r'\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))',
  );
  static final RegExp _claudeOAuthUrlPattern = RegExp(
    r'https://claude\.ai/[^\s<>")]+',
  );

  bool _emitOpenUrl(String rawUrl) {
    final url = rawUrl.trim();
    if (url.isEmpty || _openUrlController.isClosed) return false;
    final now = DateTime.now();
    _recentOpenUrls.removeWhere(
      (_, seenAt) => now.difference(seenAt) > _openUrlDedupeWindow,
    );
    if (_activeAuthProcesses.isNotEmpty &&
        _activeAuthEmittedUrls.contains(url)) {
      return false;
    }
    if (_recentOpenUrls.containsKey(url)) {
      return false;
    }
    _recentOpenUrls[url] = now;
    if (_activeAuthProcesses.isNotEmpty) {
      _activeAuthEmittedUrls.add(url);
    }
    _openUrlController.add(url);
    return true;
  }

  Future<Map<String, Object?>> _authenticateAgyViaCliLogin({
    required String agyBin,
    required Map<String, String> savedEnv,
    required String? cwd,
  }) async {
    final prior = _activeAuthProcesses.remove('agy');
    prior?.kill();
    _activeAuthEmittedUrls.clear();
    _recentOpenUrls.clear();

    final proc = await _processStarter(
      agyBin,
      const <String>['login', '--no-browser'],
      workingDirectory: cwd,
      environment: envOverlay(userEnv: savedEnv),
    );
    _activeAuthProcesses['agy'] = proc;

    final recentLines = <String>[];
    final oauthUrlPattern = RegExp(r'https://accounts\.google\.com/[^\s<>")]+');
    void recordLine(String line) {
      final trimmed = line.trimRight();
      if (trimmed.isEmpty) return;
      recentLines.add(trimmed);
      if (recentLines.length > 12) recentLines.removeAt(0);
      if (!_authStderrController.isClosed) {
        _authStderrController.add((providerId: 'agy', line: trimmed));
      }
      final match = oauthUrlPattern.firstMatch(trimmed);
      final url = match?.group(0);
      if (url != null) {
        _emitOpenUrl(url);
      }
    }

    final stdoutDone = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(recordLine)
        .asFuture<void>();
    final stderrDone = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(recordLine)
        .asFuture<void>();

    try {
      final exitCode = await proc.exitCode.timeout(
        authTimeout,
        onTimeout: () {
          proc.kill();
          throw const HubRelayException(
            'Antigravity sign-in timed out after 5 minutes.',
            code: 'auth_timeout',
          );
        },
      );
      await Future.wait(<Future<void>>[
        stdoutDone.catchError((_) {}),
        stderrDone.catchError((_) {}),
      ]);
      if (exitCode != 0) {
        final detail = recentLines.isNotEmpty
            ? recentLines.last
            : 'exit code $exitCode';
        throw HubRelayException(
          'Antigravity sign-in failed: $detail',
          code: 'auth_failed',
        );
      }
      unawaited(
        probeProvider('agy').catchError((_) => const <String, Object?>{}),
      );
      return const <String, Object?>{'ok': true, 'method': 'agy_cli_login'};
    } finally {
      if (identical(_activeAuthProcesses['agy'], proc)) {
        _activeAuthProcesses.remove('agy');
      }
      _activeAuthEmittedUrls.clear();
    }
  }

  Future<Map<String, Object?>> _authenticateClaudeViaCliLogin({
    required String claudeBin,
    required Map<String, String> savedEnv,
    required String? cwd,
  }) async {
    final prior = _activeAuthProcesses.remove('claude');
    prior?.kill();
    _activeAuthEmittedUrls.clear();
    _recentOpenUrls.clear();

    final authEnv = envOverlay(userEnv: savedEnv);
    if ((authEnv['ANTHROPIC_API_KEY'] ?? '').trim().isEmpty) {
      authEnv.remove('ANTHROPIC_API_KEY');
    }
    authEnv['POLYGLOT_PROOT_PTY'] = '1';

    final proc = await _processStarter(
      claudeBin,
      const <String>['auth', 'login'],
      workingDirectory: cwd,
      environment: authEnv,
    );
    _activeAuthProcesses['claude'] = proc;

    final recentLines = <String>[];
    void recordLine(String rawLine) {
      final cleaned = rawLine
          .replaceAll(_ansiEscapePattern, '')
          .replaceAll('\r', '')
          .trimRight();
      if (cleaned.isEmpty) return;
      recentLines.add(cleaned);
      if (recentLines.length > 16) recentLines.removeAt(0);
      if (!_authStderrController.isClosed) {
        _authStderrController.add((providerId: 'claude', line: cleaned));
      }
      for (final match in _claudeOAuthUrlPattern.allMatches(cleaned)) {
        final url = match.group(0);
        if (url != null) {
          _emitOpenUrl(url);
        }
      }
    }

    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    final stdoutSub = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          recordLine,
          onError: (_) {
            if (!stdoutDone.isCompleted) stdoutDone.complete();
          },
          onDone: () {
            if (!stdoutDone.isCompleted) stdoutDone.complete();
          },
        );
    final stderrSub = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          recordLine,
          onError: (_) {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
          onDone: () {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
        );

    try {
      final exitCode = await proc.exitCode.timeout(
        authTimeout,
        onTimeout: () {
          proc.kill();
          throw const HubRelayException(
            'Claude sign-in timed out after 5 minutes.',
            code: 'auth_timeout',
          );
        },
      );
      await Future.wait(<Future<void>>[
        stdoutDone.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        ),
        stderrDone.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        ),
      ]);
      if (exitCode != 0) {
        final detail = recentLines.isNotEmpty
            ? recentLines.last
            : 'exit code $exitCode';
        throw HubRelayException(
          'Claude sign-in failed: $detail',
          code: 'auth_failed',
        );
      }
      unawaited(
        probeProvider('claude').catchError((_) => const <String, Object?>{}),
      );
      return const <String, Object?>{'ok': true, 'method': 'claude_cli_login'};
    } finally {
      if (identical(_activeAuthProcesses['claude'], proc)) {
        _activeAuthProcesses.remove('claude');
      }
      _activeAuthEmittedUrls.clear();
      unawaited(stdoutSub.cancel());
      unawaited(stderrSub.cancel());
    }
  }

  /// Sends an authorization code or callback URL to the stdin of an in-flight
  /// CLI login process (such as `agy login --no-browser`).
  Future<bool> submitProviderAuthInput(String providerId, String input) async {
    final cleanId = providerId.trim();
    final trimmed = input.trim();
    final proc = _activeAuthProcesses[cleanId];
    if (proc == null || trimmed.isEmpty) return false;
    try {
      proc.stdin.writeln(trimmed);
      await proc.stdin.flush();
      return true;
    } catch (err) {
      debugPrint(
        '[LocalAcpdService] Failed writing auth input to "$cleanId": $err',
      );
      return false;
    }
  }

  /// Aborts an in-flight `provider.auth` flow for [providerId].
  Future<void> cancelProviderAuth(String providerId) async {
    final cleanId = providerId.trim();
    final activeProc = _activeAuthProcesses.remove(cleanId);
    if (activeProc != null) {
      activeProc.kill();
      return;
    }
    final env = HubEnvelope(
      type: LocalHubMessageType.providerAuthCancel,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{'providerId': cleanId},
    );
    await _sendCorrelated(env, timeout: const Duration(seconds: 10));
  }

  /// Registers a local workspace folder as a Project on `AcpdEngine`.
  Future<void> addProject({required String rootPath, String? name}) async {
    final env = HubEnvelope(
      type: LocalHubMessageType.projectsAdd,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'rootPath': rootPath.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
    );
    await _sendCorrelated(env);
  }

  /// Executes an inline `!` / `!!` shell command directly on-device inside
  /// [workspacePath] (falling back to [workspacesDir]) with [envOverlay] and
  /// appends a `local_shell` transcript entry via `session.entry.append`.
  Future<void> runLocalShellCommand({
    required String sessionId,
    required String command,
    required bool sharedWithAgent,
    String? workspacePath,
  }) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return;

    final cwd = _resolveWorkingDirectory(workspacePath);
    final overlay = envOverlay();
    final shellSpec = _resolveShellExecutable(trimmed);

    final stopwatch = Stopwatch()..start();
    String stdoutText = '';
    String stderrText = '';
    int exitCode = 0;

    try {
      final result = await _processRunner(
        shellSpec.executable,
        shellSpec.arguments,
        workingDirectory: cwd,
        environment: overlay.isNotEmpty ? overlay : null,
      );
      stdoutText = result.stdout?.toString() ?? '';
      stderrText = result.stderr?.toString() ?? '';
      exitCode = result.exitCode;
    } catch (err) {
      stderrText = err.toString();
      exitCode = -1;
    } finally {
      stopwatch.stop();
    }

    final entryId =
        'local_shell_${DateTime.now().microsecondsSinceEpoch}_${++_shellEntrySeq}';
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final entryJson = <String, Object?>{
      'type': 'local_shell',
      'id': entryId,
      'timestamp': timestamp,
      'command': trimmed,
      'workingDirectory': cwd,
      'stdout': stdoutText,
      'stderr': stderrText,
      'exitCode': exitCode,
      'isRunning': false,
      'sharedWithAgent': sharedWithAgent,
      'contextDelivered': false,
      'durationMs': stopwatch.elapsedMilliseconds,
    };

    if (isAvailable) {
      try {
        await _sendCorrelated(
          HubEnvelope(
            type: LocalHubMessageType.sessionEntryAppend,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'entry': entryJson,
              'upsert': true,
            },
          ),
          timeout: const Duration(seconds: 10),
        );
        return;
      } catch (err) {
        debugPrint(
          '[LocalAcpdService] session.entry.append failed, falling back to local delta: $err',
        );
      }
    }

    // Fallback when running without an active AcpdEngine session (e.g. tests).
    final fallbackDelta = HubEnvelope(
      type: HubMessageType.sessionDelta,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'nodeId': kLocalPhoneNodeId,
        'sessionId': sessionId,
        'ops': <Object?>[
          <String, Object?>{'op': 'entry_append', 'entry': entryJson},
        ],
      },
    );
    _sessionStore.ingestEnvelope(fallbackDelta);
    if (!_envelopeController.isClosed) {
      _envelopeController.add(fallbackDelta);
    }
    onEnvelope?.call(fallbackDelta);
  }

  String _resolveWorkingDirectory(String? requested) {
    final trimmed = requested?.trim() ?? '';
    if (trimmed.isNotEmpty && Directory(trimmed).existsSync()) {
      return trimmed;
    }
    final ws = _diagnostics.workspacesDir.trim();
    if (ws.isNotEmpty && Directory(ws).existsSync()) {
      return ws;
    }
    return Directory.current.path;
  }

  ({String executable, List<String> arguments}) _resolveShellExecutable(
    String command,
  ) {
    final rtDir = _diagnostics.runtimeDir.trim();
    if (!kIsWeb && Platform.isAndroid) {
      if (rtDir.isNotEmpty) {
        if (_linuxContainerStatus.isReady) {
          final rtBash = p.join(rtDir, 'bin', 'bash');
          if (File(rtBash).existsSync()) {
            return (executable: rtBash, arguments: <String>['-lc', command]);
          }
        }
        final rtSh = p.join(rtDir, 'bin', 'sh');
        if (File(rtSh).existsSync()) {
          return (executable: rtSh, arguments: <String>['-c', command]);
        }
        final rtBusybox = p.join(rtDir, 'bin', 'busybox');
        if (File(rtBusybox).existsSync()) {
          return (
            executable: rtBusybox,
            arguments: <String>['sh', '-c', command],
          );
        }
      }
      return (executable: '/system/bin/sh', arguments: <String>['-c', command]);
    }
    if (!kIsWeb && Platform.isWindows) {
      return (executable: 'cmd', arguments: <String>['/c', command]);
    }
    return (executable: '/bin/sh', arguments: <String>['-c', command]);
  }

  /// Copies a real AArch64 ELF binary (`/system/bin/echo`) into the app's
  /// writable `files/runtime/` directory, marks it executable, and invokes it
  /// via `Process.run` from inside the app's own SELinux domain.
  ///
  /// On Android 10–16 with `targetSdk >= 29`, SELinux blocks this with
  /// `Permission denied` (`EACCES`). With `targetSdk = 28`, it succeeds.
  Future<void> runFilesDirExecProbe() async {
    if (_disposed) return;
    if (kIsWeb || !Platform.isAndroid) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.unsupported,
        execProbeDetail: 'Android-only probe',
      );
      _notify();
      return;
    }

    final runtimeDir = _diagnostics.runtimeDir;
    if (runtimeDir.isEmpty) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.failed,
        execProbeDetail: 'Runtime directory unavailable',
      );
      _notify();
      return;
    }

    const token = 'POLYGLOT_EXECVE_OK';
    // Android's `/system/bin/echo` is a multi-call `toybox` ELF that dispatches
    // by `argv[0]` basename, so keep the copied probe filename as `echo` inside
    // a private scratch subdir under `files/runtime/`.
    final probeDir = Directory(p.join(runtimeDir, '.exec_probe'));
    final probeFile = File(p.join(probeDir.path, 'echo'));
    try {
      final sourceEcho = File('/system/bin/echo');
      if (!sourceEcho.existsSync()) {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.failed,
          execProbeDetail: '/system/bin/echo not found on device',
        );
        _notify();
        return;
      }

      await probeDir.create(recursive: true);
      if (probeFile.existsSync()) {
        await probeFile.delete();
      }
      await sourceEcho.copy(probeFile.path);

      final chmodRes = await Process.run('/system/bin/chmod', <String>[
        '0700',
        probeFile.path,
      ]);
      if (chmodRes.exitCode != 0) {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.failed,
          execProbeDetail:
              'chmod failed (${chmodRes.exitCode}): ${chmodRes.stderr}'.trim(),
        );
        _notify();
        return;
      }

      final execRes = await Process.run(probeFile.path, const <String>[token]);
      final stdoutText = (execRes.stdout?.toString() ?? '').trim();
      final stderrText = (execRes.stderr?.toString() ?? '').trim();
      if (execRes.exitCode == 0 && stdoutText == token) {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.passed,
          execProbeDetail: 'ELF execve() OK inside files/runtime/',
        );
        debugPrint(
          '[LocalAcpdService] filesDir execve probe PASSED: '
          '${probeFile.path} -> "$stdoutText"',
        );
      } else {
        _diagnostics = _diagnostics.copyWith(
          execProbeState: LocalExecProbeState.failed,
          execProbeDetail:
              'exit=${execRes.exitCode} out="$stdoutText" err="$stderrText"',
        );
        debugPrint(
          '[LocalAcpdService] filesDir execve probe FAILED: '
          '${_diagnostics.execProbeDetail}',
        );
      }
    } catch (err) {
      _diagnostics = _diagnostics.copyWith(
        execProbeState: LocalExecProbeState.failed,
        execProbeDetail: err.toString(),
      );
      debugPrint('[LocalAcpdService] filesDir execve probe ERROR: $err');
    } finally {
      try {
        if (probeDir.existsSync()) {
          await probeDir.delete(recursive: true);
        }
      } catch (_) {}
    }

    _notify();
  }


  Future<void> _ensureSandboxShims(String rtDir) async {
    if (rtDir.trim().isEmpty) return;
    try {
      final binDir = Directory(p.join(rtDir, 'bin'));
      final ipcDir = Directory(p.join(rtDir, '.ipc'));
      final homeDir = Directory(p.join(rtDir, 'home'));
      if (!binDir.existsSync()) binDir.createSync(recursive: true);
      if (!ipcDir.existsSync()) ipcDir.createSync(recursive: true);
      if (!homeDir.existsSync()) homeDir.createSync(recursive: true);

      final xdgFile = File(p.join(binDir.path, 'xdg-open'));
      final escapedIpc = ipcDir.path.replaceAll("'", "'\\''");
      final xdgScript =
          '#!/system/bin/sh\n'
          'if [ -d "/opt/polyglot-runtime/.ipc" ]; then\n'
          "  IPC_DIR='/opt/polyglot-runtime/.ipc'\n"
          'else\n'
          "  IPC_DIR='$escapedIpc'\n"
          'fi\n'
          "MV_BIN='/system/bin/mv'\n"
          'if [ ! -x "\$MV_BIN" ]; then MV_BIN=mv; fi\n'
          'URL=""\n'
          'for arg in "\$@"; do\n'
          '  case "\$arg" in\n'
          '    http://*|https://*) URL="\$arg"; break ;;\n'
          '  esac\n'
          'done\n'
          'if [ -z "\$URL" ]; then URL="\$1"; fi\n'
          'if [ -n "\$URL" ]; then\n'
          '  printf \'%s\\n\' "\$URL" >&2\n'
          '  TMP="\$IPC_DIR/.tmp.\$\$"\n'
          '  OUT="\$IPC_DIR/open_url_\$\$.txt"\n'
          '  printf \'%s\\n\' "\$URL" > "\$TMP" && "\$MV_BIN" "\$TMP" "\$OUT"\n'
          'fi\n'
          'exit 0\n';
      xdgFile.writeAsStringSync(xdgScript, flush: true);

      // Provide a `bash` fallback shim delegating to Android `/system/bin/sh`
      // (`mksh`, which supports `-c`, `-lc`, and `set -o pipefail`) when a real
      // GNU `bash` binary is not installed, so ACP shell tools never fail with
      // `exec: "bash": executable file not found in $PATH`.
      final bashFile = File(p.join(binDir.path, 'bash'));
      var writeBashShim = !bashFile.existsSync();
      if (!writeBashShim) {
        try {
          final existing = bashFile.readAsStringSync();
          if (existing.contains('# polyglot-bash-shim')) {
            writeBashShim = true;
          }
        } catch (_) {
          // Real ELF binary; keep intact.
        }
      }
      if (writeBashShim) {
        final container = _linuxContainerStatus;
        final wsDir = _diagnostics.workspacesDir.trim();
        final bashScript = container.isReady
            ? '#!/system/bin/sh\n'
                  '# polyglot-bash-shim\n'
                  'PROOT="${container.prootPath}"\n'
                  'ROOTFS="${container.rootfsDir}"\n'
                  'LOADER="${container.loaderPath}"\n'
                  'WS="$wsDir"\n'
                  'RT="$rtDir"\n'
                  'if [ -x "\$PROOT" ] && [ -e "\$ROOTFS/bin/bash" ]; then\n'
                  '  unset LD_LIBRARY_PATH OPENSSL_CONF OPENSSL_MODULES SSL_CERT_FILE NODE_EXTRA_CA_CERTS\n'
                  '  export PROOT_TMP_DIR="\$RT/tmp"\n'
                  '  if [ -n "\$LOADER" ]; then export PROOT_LOADER="\$LOADER"; fi\n'
                  '  if [ -f "\$RT/.proot_no_seccomp" ]; then export PROOT_NO_SECCOMP=1; fi\n'
                  '  /system/bin/mkdir -p "\$RT/home" 2>/dev/null || true\n'
                  '  CWD="\$(pwd 2>/dev/null || echo /workspace)"\n'
                  '  case "\$CWD" in\n'
                  '    "\$WS"|"\$WS"/*) WORK="\$CWD" ;;\n'
                  '    *) WORK="/workspace" ;;\n'
                  '  esac\n'
                  '  exec "\$PROOT" -0 --link2symlink -r "\$ROOTFS" \\\n'
                  '    -b /dev -b /proc -b /sys \\\n'
                  '    -b "\$WS:/workspace" -b "\$WS:\$WS" -b "\$RT:/opt/polyglot-runtime" \\\n'
                  '    -b "\$RT/home:/root" \\\n'
                  '    -w "\$WORK" \\\n'
                  '    /usr/bin/env -i \\\n'
                  '      HOME=/root USER=root TERM=xterm-256color LANG=C.UTF-8 \\\n'
                  '      DEBIAN_FRONTEND=noninteractive \\\n'
                  '      PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/polyglot-runtime/bin \\\n'
                  '      BROWSER=/opt/polyglot-runtime/bin/xdg-open \\\n'
                  '      POLYGLOT_OPEN_URL_FILE=/opt/polyglot-runtime/.ipc/open_url.txt \\\n'
                  '      /bin/bash "\$@"\n'
                  'fi\n'
                  'while [ \$# -gt 0 ]; do\n'
                  '  case "\$1" in\n'
                  '    --login|--noprofile|--norc|-l) shift ;;\n'
                  '    -lc) shift; exec /system/bin/sh -c "\$@" ;;\n'
                  '    *) break ;;\n'
                  '  esac\n'
                  'done\n'
                  'exec /system/bin/sh "\$@"\n'
            : '#!/system/bin/sh\n'
                  '# polyglot-bash-shim\n'
                  'while [ \$# -gt 0 ]; do\n'
                  '  case "\$1" in\n'
                  '    --login|--noprofile|--norc|-l) shift ;;\n'
                  '    -lc) shift; exec /system/bin/sh -c "\$@" ;;\n'
                  '    *) break ;;\n'
                  '  esac\n'
                  'done\n'
                  'exec /system/bin/sh "\$@"\n';
        bashFile.writeAsStringSync(bashScript, flush: true);
      }

      final refreshedProotShims = <String>[];
      final container = _linuxContainerStatus;
      if (container.isReady) {
        LocalLinuxContainer.ensureRootfsSystemShLink(container.rootfsDir);
        final wsDir = _diagnostics.workspacesDir.trim();
        for (final entity in binDir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final base = p.basename(entity.path);
          if (base == 'xdg-open' || base == 'bash') continue;
          try {
            if (entity.lengthSync() > 16384) continue;
            final existing = entity.readAsStringSync();
            final meta = LocalLinuxContainer.parseAgentProotShimMetadata(
              existing,
            );
            if (meta == null) continue;
            final updated = LocalLinuxContainer.buildAgentProotShim(
              status: container,
              runtimeDir: rtDir,
              workspacesDir: wsDir,
              agentId: meta.agentId,
              targetRelativePath: meta.targetRelativePath,
              claudeCodeExecutableRelPath: meta.claudeCodeExecutableRelPath,
            );
            if (updated != existing) {
              entity.writeAsStringSync(updated, flush: true);
              refreshedProotShims.add(entity.path);
            }
          } catch (_) {
            // Skip binary/non-UTF-8 files cleanly.
          }
        }
      }

      if (testEnvelopeSender == null && !kIsWeb && Platform.isAndroid) {
        await _processRunner('/system/bin/chmod', <String>[
          '0755',
          xdgFile.path,
          if (writeBashShim) bashFile.path,
          ...refreshedProotShims,
        ]);
      }
    } catch (err) {
      debugPrint('[LocalAcpdService] Failed creating sandbox shims: $err');
    }
  }

  void _startOpenUrlWatcher(String rtDir) {
    unawaited(_ipcWatchSub?.cancel());
    _ipcWatchSub = null;
    if (_disposed || rtDir.trim().isEmpty) return;
    final ipcDir = Directory(p.join(rtDir, '.ipc'));
    try {
      if (!ipcDir.existsSync()) ipcDir.createSync(recursive: true);
      _drainOpenUrlDir(ipcDir.path);
      _ipcWatchSub = ipcDir
          .watch(events: FileSystemEvent.all)
          .listen(
            (_) => _drainOpenUrlDir(ipcDir.path),
            onError: (Object err) {
              debugPrint('[LocalAcpdService] open_url watcher error: $err');
            },
          );
    } catch (err) {
      debugPrint('[LocalAcpdService] Failed starting open_url watcher: $err');
    }
  }

  @visibleForTesting
  void drainOpenUrlDirForTesting(String ipcDirPath) =>
      _drainOpenUrlDir(ipcDirPath);

  void _drainOpenUrlDir(String ipcDirPath) {
    if (_disposed) return;
    final dir = Directory(ipcDirPath);
    if (!dir.existsSync()) return;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final entity in entries) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('open_url_') || !name.endsWith('.txt')) continue;
      String raw = '';
      try {
        raw = entity.readAsStringSync().trim();
        entity.deleteSync();
      } catch (_) {
        continue;
      }
      if (raw.isEmpty) continue;
      final firstLine = raw.split('\n').first.trim();
      final parsed = Uri.tryParse(firstLine);
      if (parsed == null ||
          (parsed.scheme != 'http' && parsed.scheme != 'https')) {
        continue;
      }
      _emitOpenUrl(firstLine);
    }
  }

}
