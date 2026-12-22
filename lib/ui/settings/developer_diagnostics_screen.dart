import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../diagnostics_log_screen.dart';
import '../sheets/local_providers_sheet.dart';
import '../sheets/local_runtime_section.dart';
import 'developer_diagnostics_cards.dart';

/// Dedicated engineering and diagnostics sub-screen (ADR 0012 Wave 2B).
///
/// Houses low-level runtime probes (`acpd-ffi`, `filesDir execve`, sandbox
/// runtime installer), keep-alive OOM/WakeLock telemetry, Phone Use MCP
/// diagnostics, Relay Node host mode, and the in-app diagnostics log.
final class DeveloperDiagnosticsScreen extends StatefulWidget {
  const DeveloperDiagnosticsScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<DeveloperDiagnosticsScreen> createState() =>
      _DeveloperDiagnosticsScreenState();
}

final class _DeveloperDiagnosticsScreenState
    extends State<DeveloperDiagnosticsScreen> {
  late final Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = Listenable.merge(<Listenable>[
      widget.controller.settingsListenable,
      widget.controller.nodesListenable,
      widget.controller.keepAlive,
      widget.controller.phoneUse,
      widget.controller.diagnosticsLog,
      widget.controller.localRuntimeInstaller,
    ]);
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final c = context.colors;
        final ctrl = widget.controller;
        final diag = ctrl.localDiagnostics;

        return Scaffold(
          key: const ValueKey<String>('developer-diagnostics-screen'),
          backgroundColor: c.bgCanvas,
          appBar: AppBar(
            backgroundColor: c.bgCanvas,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            title: Semantics(
              header: true,
              child: Text(
                'Developer & Diagnostics',
                style: PolyglotTypography.displayTitle(c.textPrimary),
              ),
            ),
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Divider(height: 1, thickness: 1, color: c.borderSubtle),
            ),
          ),
          body: SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                _LocalEngineDiagnosticsCard(
                  diagnostics: diag,
                  mcpRunning: ctrl.mcpServer.isRunning,
                  mcpPort: ctrl.mcpServer.port,
                  mcpToolCount:
                      ctrl.mcpServer.appToolCount +
                      1 +
                      (ctrl.mcpPhoneUseEnabled
                          ? ctrl.mcpPhoneUseToolCount
                          : 0),
                  mcpPhoneUseEnabled: ctrl.mcpPhoneUseEnabled,
                  onProbe: () => unawaited(ctrl.runLocalExecProbe()),
                  onManageProviders: () =>
                      showLocalProvidersSheet(context, ctrl),
                ),
                const SizedBox(height: 12),
                LocalSandboxRuntimeCard(
                  controller: ctrl,
                  onStatusMessage: _showSnack,
                  onErrorMessage: _showSnack,
                ),
                const SizedBox(height: 12),
                DevKeepAliveDiagnosticsCard(controller: ctrl),
                const SizedBox(height: 12),
                DevPhoneUseDiagnosticsCard(controller: ctrl),
                const SizedBox(height: 12),
                DevRelayNodeModeCard(controller: ctrl),
                const SizedBox(height: 12),
                DevDiagnosticsLogCard(
                  controller: ctrl,
                  onOpen: () {
                    unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              DiagnosticsLogScreen(controller: ctrl),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

final class _LocalEngineDiagnosticsCard extends StatelessWidget {
  const _LocalEngineDiagnosticsCard({
    required this.diagnostics,
    required this.mcpRunning,
    required this.mcpPort,
    required this.mcpToolCount,
    required this.mcpPhoneUseEnabled,
    required this.onProbe,
    required this.onManageProviders,
  });

  final LocalRuntimeDiagnostics diagnostics;
  final bool mcpRunning;
  final int? mcpPort;
  final int mcpToolCount;
  final bool mcpPhoneUseEnabled;
  final VoidCallback onProbe;
  final VoidCallback onManageProviders;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ffiDotColor = diagnostics.ffiLoaded ? c.statusOk : c.textMuted;
    final ffiSummary = diagnostics.ffiLoaded
        ? 'Loaded · v${diagnostics.protocolVersion ?? 1} · '
              '${diagnostics.platform}/${diagnostics.arch}'
        : (diagnostics.ffiError ?? 'Unavailable on this build');

    final execDotColor = switch (diagnostics.execProbeState) {
      LocalExecProbeState.passed => c.statusOk,
      LocalExecProbeState.failed => c.statusDanger,
      LocalExecProbeState.untested => c.accentSecondary,
      LocalExecProbeState.unsupported => c.textMuted,
    };
    final execLabel = switch (diagnostics.execProbeState) {
      LocalExecProbeState.passed => 'Passed',
      LocalExecProbeState.failed => 'Blocked',
      LocalExecProbeState.untested => 'Pending',
      LocalExecProbeState.unsupported => 'N/A',
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.memory_rounded, size: 15, color: c.accentPrimary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'On-Device Engine (Local)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: onManageProviders,
                child: const Text('Providers'),
              ),
              TextButton(
                key: const ValueKey<String>('dev-exec-probe-btn'),
                onPressed: onProbe,
                child: const Text('Re-test'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              StatusDot(color: ffiDotColor, size: 6),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'acpd-ffi: $ffiSummary',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    c.textSecondary,
                    size: 10.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              StatusDot(color: execDotColor, size: 6),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'filesDir execve: $execLabel · ${diagnostics.execProbeDetail}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(c.textMuted, size: 10.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              StatusDot(
                color: mcpRunning ? c.statusOk : c.textMuted,
                size: 6,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  mcpRunning && mcpPort != null
                      ? 'Built-in MCP: polyglot_app + polyglot_plan'
                            '${mcpPhoneUseEnabled ? " + polyglot_phone_use" : ""}'
                            ' ($mcpToolCount tools · 127.0.0.1:$mcpPort)'
                      : 'Built-in MCP: Standby (starts with local engine)',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    mcpRunning ? c.textSecondary : c.textMuted,
                    size: 10.5,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
