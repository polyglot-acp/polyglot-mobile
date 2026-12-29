part of 'local_acpd_service.dart';

/// CLI OAuth authentication bridges (`agy`, `claude` via PRoot) and sandbox
/// `open_url` IPC watcher for [LocalAcpdService].
extension LocalAcpdAuth on LocalAcpdService {
  static const Duration _openUrlDedupeWindow = Duration(seconds: 30);

  /// Grace window between `SIGQUIT` and fallback `SIGKILL` when tearing down
  /// PRoot-wrapped CLI auth processes.
  @visibleForTesting
  static Duration prootSigkillGrace = const Duration(milliseconds: 500);

  static final RegExp _ansiEscapePattern = RegExp(
    r'\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))',
  );
  static final RegExp _claudeOAuthUrlPattern = RegExp(
    r'https://claude\.ai/[^\s<>")]+',
  );

  void _killAuthProcess(Process proc, {bool isProot = false}) {
    if (!isProot) {
      try {
        proc.kill();
      } catch (_) {}
      return;
    }
    // PRoot intercepts/forwards default SIGTERM without exiting itself; send
    // SIGQUIT first and escalate to SIGKILL if it has not exited within grace.
    try {
      proc.kill(ProcessSignal.sigquit);
    } catch (_) {}
    if (_disposed) {
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
      return;
    }
    var exited = false;
    Timer? killTimer;
    void cancelKillTimer() {
      exited = true;
      final timer = killTimer;
      if (timer != null) {
        timer.cancel();
        _authKillTimers.remove(timer);
      }
    }

    unawaited(
      proc.exitCode.then(
        (_) => cancelKillTimer(),
        onError: (_) => cancelKillTimer(),
      ),
    );
    killTimer = Timer(prootSigkillGrace, () {
      _authKillTimers.remove(killTimer);
      if (exited || _disposed) return;
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
    });
    _authKillTimers[killTimer] = proc;
  }

  void _disposeAuthState() {
    for (final entry in _authKillTimers.entries) {
      entry.key.cancel();
      try {
        entry.value.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
    _authKillTimers.clear();
    _authGeneration.clear();
    for (final entry in _activeAuthProcesses.entries) {
      _killAuthProcess(entry.value, isProot: entry.key == 'claude');
    }
    _activeAuthProcesses.clear();
  }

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
    final gen = (_authGeneration['agy'] ?? 0) + 1;
    _authGeneration['agy'] = gen;
    final prior = _activeAuthProcesses.remove('agy');
    if (prior != null) _killAuthProcess(prior);
    _activeAuthEmittedUrls.clear();
    _recentOpenUrls.clear();

    final proc = await _processStarter(
      agyBin,
      const <String>['login', '--no-browser'],
      workingDirectory: cwd,
      environment: envOverlay(userEnv: savedEnv),
    );
    if (_disposed || _authGeneration['agy'] != gen) {
      _killAuthProcess(proc);
      throw const HubRelayException(
        'Antigravity sign-in was superseded by a newer request.',
        code: 'auth_cancelled',
      );
    }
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
          _killAuthProcess(proc);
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
      if (_authGeneration['agy'] == gen) {
        _activeAuthEmittedUrls.clear();
      }
    }
  }

  Future<Map<String, Object?>> _authenticateClaudeViaCliLogin({
    required String claudeBin,
    required Map<String, String> savedEnv,
    required String? cwd,
  }) async {
    final gen = (_authGeneration['claude'] ?? 0) + 1;
    _authGeneration['claude'] = gen;
    final prior = _activeAuthProcesses.remove('claude');
    if (prior != null) _killAuthProcess(prior, isProot: true);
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
    if (_disposed || _authGeneration['claude'] != gen) {
      _killAuthProcess(proc, isProot: true);
      throw const HubRelayException(
        'Claude sign-in was superseded by a newer request.',
        code: 'auth_cancelled',
      );
    }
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
          _killAuthProcess(proc, isProot: true);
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
      if (_authGeneration['claude'] == gen) {
        _activeAuthEmittedUrls.clear();
      }
      unawaited(stdoutSub.cancel());
      unawaited(stderrSub.cancel());
    }
  }

  /// Sends an authorization code or callback URL to the stdin of an in-flight
  /// CLI login process (such as `agy login --no-browser` or `claude auth login`).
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
    if (cleanId.isNotEmpty) {
      _authGeneration[cleanId] = (_authGeneration[cleanId] ?? 0) + 1;
    }
    final activeProc = _activeAuthProcesses.remove(cleanId);
    if (activeProc != null) {
      _killAuthProcess(activeProc, isProot: cleanId == 'claude');
      return;
    }
    final env = HubEnvelope(
      type: LocalHubMessageType.providerAuthCancel,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{'providerId': cleanId},
    );
    await _sendCorrelated(env, timeout: const Duration(seconds: 10));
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
