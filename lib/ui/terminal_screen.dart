import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/local_linux_container.dart';
import '../state/pda_controller.dart';

enum _TerminalLineKind { command, stdout, stderr, system }

@immutable
final class _TerminalLine {
  const _TerminalLine(this.text, this.kind);
  final String text;
  final _TerminalLineKind kind;
}

/// Embedded Aerospace Linux Terminal backed by bundled `libproot.so` +
/// Ubuntu 24.04 LTS ARM64 rootfs (`files/rootfs/`).
///
/// Shares `/workspace` (`files/workspaces/`) and `/opt/polyglot-runtime` with
/// on-device ACP agents (such as AGY), so packages installed via `apt-get`
/// (`git`, `gh`, `python3`, `nodejs`, `ripgrep`, etc.) are immediately usable
/// inside agent shell tool calls.
final class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

final class _TerminalScreenState extends State<TerminalScreen> {
  static const MethodChannel _platformChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );
  static const int _maxLines = 400;
  static final RegExp _ansiEscapeRe = RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]');

  final TextEditingController _cmdController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _cmdFocusNode = FocusNode();
  final List<_TerminalLine> _lines = <_TerminalLine>[];

  Process? _activeProcess;
  bool _installing = false;
  bool _isNearBottom = true;
  int _receivedBytes = 0;
  int? _totalBytes;
  String? _installError;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    final status = widget.controller.refreshLocalLinuxContainerStatus();
    if (status.isReady) {
      _appendLine(
        'Embedded $kDefaultUbuntuRootfsLabel ready (PRoot · /workspace).',
        _TerminalLineKind.system,
      );
      _appendLine(
        'Packages installed via apt-get are shared automatically with local AGY shell tools.',
        _TerminalLineKind.system,
      );
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    _isNearBottom = (pos.maxScrollExtent - pos.pixels) <= 48.0;
  }

  @override
  void dispose() {
    _activeProcess?.kill();
    _activeProcess = null;
    _cmdController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _cmdFocusNode.dispose();
    super.dispose();
  }

  void _appendLine(String text, _TerminalLineKind kind) {
    final clean = text.replaceAll(_ansiEscapeRe, '').replaceAll('\r', '');
    if (!mounted) return;
    final shouldAutoScroll = _isNearBottom || !_scrollController.hasClients;
    setState(() {
      _lines.add(_TerminalLine(clean, kind));
      if (_lines.length > _maxLines) {
        _lines.removeRange(0, _lines.length - _maxLines);
      }
    });
    if (!shouldAutoScroll) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients || !_isNearBottom) return;
      unawaited(
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  Future<void> _setKeepAlive(bool active, {String reason = ''}) async {
    widget.controller.setTerminalBusy(
      active,
      label: reason.trim().isNotEmpty ? reason.trim() : 'Linux Terminal running',
    );
    if (kIsWeb || !Platform.isAndroid) return;
    if (active) {
      try {
        await _platformChannel.invokeMethod<bool>(
          'startKeepAlive',
          <String, Object>{
            'reason': reason.trim().isNotEmpty
                ? reason.trim()
                : 'Linux Terminal running',
            'wakeLock': true,
            'wifiLock': true,
          },
        );
      } catch (_) {
        // Best-effort keep-alive.
      }
    }
  }

  Future<void> _installContainer() async {
    if (_installing) return;
    setState(() {
      _installing = true;
      _receivedBytes = 0;
      _totalBytes = null;
      _installError = null;
    });
    _appendLine(
      'Starting $kDefaultUbuntuRootfsLabel container setup…',
      _TerminalLineKind.system,
    );
    try {
      await widget.controller.installLocalLinuxContainer(
        onProgress: (rx, total) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = rx;
            _totalBytes = total;
          });
        },
        onLog: (line) => _appendLine(line, _TerminalLineKind.system),
      );
      _appendLine('Running PRoot container self-test…', _TerminalLineKind.system);
      final res = await widget.controller.selfTestLocalLinuxContainer();
      final out = '${res.stdout}\n${res.stderr}'.trim();
      for (final line in out.split('\n')) {
        if (line.trim().isNotEmpty) {
          _appendLine(
            line,
            res.exitCode == 0
                ? _TerminalLineKind.stdout
                : _TerminalLineKind.stderr,
          );
        }
      }
      if (res.exitCode == 0) {
        _appendLine(
          'Container verified OK. AGY bash tool now routes into Ubuntu 24.04.',
          _TerminalLineKind.system,
        );
      } else {
        _appendLine(
          'Self-test exited ${res.exitCode}. Try toggling Seccomp off in the top bar and re-running uname -a.',
          _TerminalLineKind.stderr,
        );
      }
    } catch (err) {
      if (mounted) {
        setState(() => _installError = err.toString());
      }
      _appendLine('Install failed: $err', _TerminalLineKind.stderr);
    } finally {
      if (mounted) {
        setState(() => _installing = false);
      }
    }
  }

  Future<void> _runCommand([String? explicit]) async {
    final cmd = (explicit ?? _cmdController.text).trim();
    if (cmd.isEmpty || _activeProcess != null) return;
    if (explicit == null) {
      _cmdController.clear();
    }
    _appendLine('root@polyglot:/workspace# $cmd', _TerminalLineKind.command);

    ProotLaunchSpec spec;
    try {
      spec = widget.controller.buildLocalLinuxContainerLaunchSpec(
        command: <String>['/bin/bash', '-lc', cmd],
      );
    } catch (err) {
      _appendLine('$err', _TerminalLineKind.stderr);
      return;
    }

    await _setKeepAlive(true, reason: 'Running Linux container command');
    try {
      final proc = await Process.start(
        spec.executable,
        spec.arguments,
        environment: spec.environment,
      );
      if (mounted) {
        setState(() => _activeProcess = proc);
      }
      final stdoutDone = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => _appendLine(line, _TerminalLineKind.stdout))
          .asFuture<void>();
      final stderrDone = proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => _appendLine(line, _TerminalLineKind.stderr))
          .asFuture<void>();

      final exitCode = await proc.exitCode;
      await Future.wait(<Future<void>>[stdoutDone, stderrDone]);
      _appendLine(
        '[exit $exitCode]',
        exitCode == 0 ? _TerminalLineKind.system : _TerminalLineKind.stderr,
      );
    } catch (err) {
      _appendLine('Process error: $err', _TerminalLineKind.stderr);
    } finally {
      await _setKeepAlive(false);
      widget.controller.refreshLocalLinuxContainerStatus();
      if (mounted) {
        setState(() => _activeProcess = null);
      }
    }
  }

  void _stopActiveProcess() {
    final proc = _activeProcess;
    if (proc == null) return;
    proc.kill();
    _appendLine('^C (terminated)', _TerminalLineKind.stderr);
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final colors = context.colors;
        final status = widget.controller.localLinuxContainerStatus;
        final noSeccomp = widget.controller.prootDisableSeccomp;
        final running = _activeProcess != null;

        return Scaffold(
          backgroundColor: colors.bgCanvas,
          appBar: AppBar(
            backgroundColor: colors.bgCanvas,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Linux Terminal',
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 15,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    StatusDot(
                      color: running
                          ? colors.accentSecondary
                          : status.isReady
                          ? colors.statusOk
                          : colors.textMuted,
                      size: 5.5,
                      pulsing: running || _installing,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        status.isReady
                            ? 'Ubuntu 24.04 · PRoot'
                            : (status.hasProot
                                  ? 'PRoot bundled · Rootfs not installed'
                                  : 'PRoot binary missing'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  widget.controller.setProotDisableSeccomp(!noSeccomp);
                  _appendLine(
                    noSeccomp
                        ? 'Seccomp-BPF filter enabled (faster syscalls).'
                        : 'PROOT_NO_SECCOMP=1 enabled (compatibility mode).',
                    _TerminalLineKind.system,
                  );
                },
                child: Text(
                  noSeccomp ? 'Seccomp: OFF' : 'Seccomp: ON',
                  style: PolyglotTypography.monoBadge(
                    noSeccomp ? colors.accentPrimary : colors.textSecondary,
                    size: 10.5,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Clear output',
                icon: Icon(
                  Icons.delete_sweep_outlined,
                  size: 19,
                  color: colors.textSecondary,
                ),
                onPressed: () => setState(_lines.clear),
              ),
              const SizedBox(width: 2),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle,
              ),
            ),
          ),
          body: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!status.isReady)
                  _buildSetupBanner(context, status)
                else
                  _buildQuickChips(context, status, running: running),
                Expanded(
                  child: Container(
                    color: colors.bgCanvas,
                    child: _lines.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                status.isReady
                                    ? 'Run any Ubuntu ARM64 command below or tap a quick preset above.'
                                    : 'Install the ~30 MB Ubuntu 24.04 ARM64 container above to enable apt-get, git, gh, python3, and full GNU bash.',
                                textAlign: TextAlign.center,
                                style: PolyglotTypography.body(
                                  colors.textMuted,
                                  size: 13.5,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
                            itemCount: _lines.length,
                            itemBuilder: (context, idx) {
                              final item = _lines[idx];
                              final color = switch (item.kind) {
                                _TerminalLineKind.command =>
                                  colors.accentPrimary,
                                _TerminalLineKind.stdout => colors.textPrimary,
                                _TerminalLineKind.stderr => colors.statusDanger,
                                _TerminalLineKind.system => colors.textMuted,
                              };
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: SelectableText(
                                  item.text,
                                  style: PolyglotTypography.monoBadge(
                                    color,
                                    size: 11.5,
                                    weight:
                                        item.kind == _TerminalLineKind.command
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ).copyWith(height: 1.45),
                                ),
                              );
                            },
                          ),
                  ),
                ),
                if (status.isReady) _buildCommandInput(context, running: running),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSetupBanner(
    BuildContext context,
    LocalLinuxContainerStatus status,
  ) {
    final colors = context.colors;
    final fraction = (_totalBytes != null && _totalBytes! > 0)
        ? (_receivedBytes / _totalBytes!).clamp(0.0, 1.0)
        : null;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.terminal_rounded,
                size: 18,
                color: colors.accentPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  kDefaultUbuntuRootfsLabel,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              KbdBadge(
                label: status.hasProot ? 'PRoot OK' : 'No PRoot',
                highlight: status.hasProot,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Self-contained ARM64 Linux userspace inside Polyglot PDA (~30 MB download). Unlocks apt-get, git, gh, python3, and full GNU bash for both Terminal and AGY.',
            style: PolyglotTypography.uiLabel(colors.textSecondary, size: 12),
          ),
          if (_installing) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
              value: fraction,
              color: colors.accentPrimary,
              backgroundColor: colors.bgElevated,
            ),
            const SizedBox(height: 6),
            Text(
              _totalBytes != null
                  ? 'Downloading ${_formatBytes(_receivedBytes)} / ${_formatBytes(_totalBytes!)}'
                  : 'Preparing container…',
              style: PolyglotTypography.monoBadge(colors.textMuted, size: 10.5),
            ),
          ],
          if (_installError != null) ...[
            const SizedBox(height: 8),
            Text(
              _installError!,
              style: PolyglotTypography.uiLabel(colors.statusDanger, size: 11.5),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey<String>('install-ubuntu-container-button'),
            onPressed: _installing || !status.hasProot ? null : _installContainer,
            style: FilledButton.styleFrom(
              backgroundColor: colors.accentPrimary,
              foregroundColor: colors.accentOnPrimary,
              minimumSize: const Size.fromHeight(42),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: const Icon(Icons.download_rounded, size: 17),
            label: Text(
              _installing
                  ? 'Installing Ubuntu 24.04…'
                  : 'Install Ubuntu 24.04 Container',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickChips(
    BuildContext context,
    LocalLinuxContainerStatus status, {
    required bool running,
  }) {
    final colors = context.colors;
    final presets = <({String label, String cmd})>[
      (label: 'uname -a', cmd: 'uname -a && cat /etc/os-release | head -n 2'),
      (
        label: status.hasGit && status.hasGh
            ? 'git & gh ✓'
            : 'Install git + gh',
        cmd:
            'apt-get update && apt-get install -y ca-certificates curl git gh',
      ),
      (
        label: status.hasPython ? 'python3 ✓' : 'Install python3',
        cmd: 'apt-get update && apt-get install -y python3 python3-pip',
      ),
      (label: 'ls /workspace', cmd: 'ls -la /workspace'),
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        border: Border(bottom: BorderSide(color: colors.borderSubtle)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < presets.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Material(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: running ? null : () => unawaited(_runCommand(presets[i].cmd)),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: colors.borderSubtle),
                    ),
                    child: Text(
                      presets[i].label,
                      style: PolyglotTypography.monoBadge(
                        running ? colors.textMuted : colors.textSecondary,
                        size: 11,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCommandInput(BuildContext context, {required bool running}) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.borderSubtle),
        ),
        child: Row(
          children: [
            Text(
              '#',
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 13,
                weight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const ValueKey<String>('linux-terminal-input'),
                controller: _cmdController,
                focusNode: _cmdFocusNode,
                enabled: !running,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => unawaited(_runCommand()),
                style: PolyglotTypography.monoBadge(
                  colors.textPrimary,
                  size: 12.5,
                ),
                decoration: InputDecoration(
                  hintText: 'apt-get install -y git gh…',
                  hintStyle: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 12,
                  ),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 34,
              height: 34,
              child: IconButton(
                tooltip: running ? 'Stop command' : 'Run command',
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  backgroundColor: running
                      ? colors.statusDanger.withValues(alpha: 0.16)
                      : colors.accentPrimary,
                  foregroundColor: running
                      ? colors.statusDanger
                      : colors.accentOnPrimary,
                ),
                onPressed: running ? _stopActiveProcess : () => unawaited(_runCommand()),
                icon: Icon(
                  running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                  size: 18,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
