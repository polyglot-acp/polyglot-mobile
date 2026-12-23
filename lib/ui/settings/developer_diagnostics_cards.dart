import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';

/// Engineering telemetry card exposing L0–L3 sleep tiers, OOM score, and active
/// WakeLock / Wi-Fi Lock state.
final class DevKeepAliveDiagnosticsCard extends StatelessWidget {
  const DevKeepAliveDiagnosticsCard({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tier = controller.sleepTier;
    final status = controller.keepAlive.status;
    final fgsLabel = status.activeFgsType.isNotEmpty
        ? 'FGS (${status.activeFgsType} · OOM 200)'
        : 'FGS (OOM 200)';
    final locks = <String>[
      if (status.serviceRunning) fgsLabel,
      if (status.wakeLockHeld) 'WakeLock',
      if (status.wifiLockHeld) 'Wi-Fi Lock',
    ];
    final lockSummary = status.timedOut
        ? 'Timed out · OS stopped foreground service'
        : locks.isEmpty
        ? 'Idle · No background lock held'
        : 'Active · ${locks.join(' · ')}';

    return Container(
      key: const ValueKey<String>('dev-keep-alive-diagnostics-card'),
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
              Icon(
                Icons.shield_moon_outlined,
                size: 15,
                color: c.accentPrimary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Keep-Alive Telemetry (L0–L3 / OOM)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '${tier.shortLabel} · ${tier.title}',
                style: PolyglotTypography.monoBadge(
                  c.accentPrimary,
                  size: 10.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            tier.subtitle,
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
          ),
          const SizedBox(height: 7),
          Row(
            children: [
              StatusDot(
                color: status.serviceRunning ? c.statusOk : c.textMuted,
                size: 6,
                pulsing: status.wakeLockHeld,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  lockSummary,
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
              StatusDot(
                color: status.isIgnoringBatteryOptimizations
                    ? c.statusOk
                    : c.accentPrimary,
                size: 6,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  status.isIgnoringBatteryOptimizations
                      ? 'Battery optimization: Unrestricted'
                      : 'Battery optimization: Restricted (OEM may freeze)',
                  style: PolyglotTypography.monoBadge(
                    status.isIgnoringBatteryOptimizations
                        ? c.textMuted
                        : c.accentPrimary,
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

/// Phone Use MCP server port, tool count, and audit telemetry card.
final class DevPhoneUseDiagnosticsCard extends StatelessWidget {
  const DevPhoneUseDiagnosticsCard({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pu = controller.phoneUse;
    final enabled = controller.phoneUseEnabled;
    final status = pu.lastStatus;
    final halted = pu.isEmergencyStopped || status.emergencyStopped;
    final ready = enabled && status.isReady && !halted;
    final mcpPort = controller.mcpServer.port;

    final Color dotColor;
    final String statusLine;
    if (!enabled) {
      dotColor = c.textMuted;
      statusLine =
          'Disabled · ${controller.mcpPhoneUseToolCount} pu_* tools idle';
    } else if (halted) {
      dotColor = c.statusDanger;
      statusLine =
          'Emergency Stopped · ${pu.emergencyStopReason ?? "Halted by Kill-Switch"}';
    } else if (ready) {
      dotColor = c.statusOk;
      final size = status.screenWidthPx > 0
          ? '${status.screenWidthPx}×${status.screenHeightPx}'
          : 'Ready';
      final shot = status.supportsScreenshot ? 'Screenshot OK' : 'API <30';
      final portPart = mcpPort != null ? ' · 127.0.0.1:$mcpPort' : '';
      statusLine =
          'Tier 1 Active · $size · $shot · '
          '${controller.mcpPhoneUseToolCount} pu_* MCP tools$portPart';
    } else {
      dotColor = c.accentPrimary;
      statusLine =
          'Accessibility not enabled · ${controller.mcpPhoneUseToolCount} pu_* MCP tools waiting';
    }

    final latestAudit = pu.auditLog.isNotEmpty ? pu.auditLog.first : null;

    return Container(
      key: const ValueKey<String>('dev-phone-use-diagnostics-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: halted
              ? c.statusDanger.withValues(alpha: 0.65)
              : c.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.touch_app_rounded,
                size: 15,
                color: halted ? c.statusDanger : c.accentPrimary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Phone Use MCP Diagnostics',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => unawaited(pu.refreshStatus()),
                child: const Text('Refresh'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: StatusDot(color: dotColor, size: 6),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  statusLine,
                  style: PolyglotTypography.monoBadge(
                    halted
                        ? c.statusDanger
                        : (ready ? c.textSecondary : c.textMuted),
                    size: 10.5,
                  ),
                ),
              ),
            ],
          ),
          if (latestAudit != null) ...[
            const SizedBox(height: 7),
            Text(
              'Audit (${pu.auditLog.length}): '
              '${latestAudit.allowed ? "OK" : "BLOCKED"} · '
              '${latestAudit.tool} · ${latestAudit.summary}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(c.textMuted, size: 10),
            ),
          ],
        ],
      ),
    );
  }
}

/// Relay Node host-mode card allowing remote peers to control this device.
final class DevRelayNodeModeCard extends StatelessWidget {
  const DevRelayNodeModeCard({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = controller.shareAsRelayNode;
    final paired = controller.isPaired;
    final registered = controller.isRegisteredAsRelayNode;
    final registering = controller.relayNodeRegistering;
    final roleUpgradeRequired = controller.relayNodeRoleUpgradeRequired;
    final regError = controller.relayNodeRegistrationError;

    final String statusLabel;
    final Color statusColor;
    if (!enabled) {
      statusLabel = 'Off';
      statusColor = c.textMuted;
    } else if (!paired) {
      statusLabel = 'Not paired';
      statusColor = c.textMuted;
    } else if (roleUpgradeRequired) {
      statusLabel = 'Re-pair needed';
      statusColor = c.accentSecondary;
    } else if (registering) {
      statusLabel = 'Registering…';
      statusColor = c.accentPrimary;
    } else if (registered && controller.isConnected) {
      statusLabel = 'Online · Node';
      statusColor = c.statusOk;
    } else if (regError != null && regError.isNotEmpty) {
      statusLabel = 'Error';
      statusColor = c.statusDanger;
    } else {
      statusLabel = 'Standby';
      statusColor = c.accentPrimary;
    }

    return Container(
      key: const ValueKey<String>('settings-relay-node-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: registered && enabled
              ? c.statusOk.withValues(alpha: 0.45)
              : c.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.hub_outlined,
                size: 15,
                color: registered && enabled
                    ? c.statusOk
                    : (enabled ? c.accentPrimary : c.textSecondary),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Expose Phone as Relay Node',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                statusLabel,
                style: PolyglotTypography.monoBadge(statusColor, size: 10.5),
              ),
              const SizedBox(width: 8),
              Switch(
                key: const ValueKey<String>('settings-relay-node-switch'),
                value: enabled,
                onChanged: controller.canUseLocalMode
                    ? (v) => unawaited(controller.setShareAsRelayNode(v))
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            enabled
                ? 'Registers this phone as a controllable Node on the Relay Hub so Desktop/Web peers can view sessions, run local agents, and invoke MCP tools. Pair with L2 Standby Node for background availability.'
                : 'Off · Phone acts as a Relay client only. Enable to let Desktop or Web Polyglot control this phone symmetrically.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
          ),
          if (regError != null && regError.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              decoration: BoxDecoration(
                color: (roleUpgradeRequired ? c.accentSecondary : c.statusDanger)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color:
                      (roleUpgradeRequired ? c.accentSecondary : c.statusDanger)
                          .withValues(alpha: 0.4),
                ),
              ),
              child: Text(
                regError,
                style: PolyglotTypography.uiLabel(
                  roleUpgradeRequired ? c.accentSecondary : c.statusDanger,
                  size: 11,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Summary card opening or copying the in-app diagnostics log.
final class DevDiagnosticsLogCard extends StatelessWidget {
  const DevDiagnosticsLogCard({
    super.key,
    required this.controller,
    required this.onOpen,
  });

  final PdaController controller;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final log = controller.diagnosticsLog;
    final errCount = log.errorCount;
    final warnCount = log.warnCount;
    final dotColor = errCount > 0
        ? c.statusDanger
        : warnCount > 0
        ? c.accentSecondary
        : c.statusOk;
    final summary =
        '${log.length}/${log.maxEntries} events · $errCount errors · $warnCount warnings';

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
              Icon(
                Icons.bug_report_outlined,
                size: 15,
                color: c.accentPrimary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Diagnostics Log (No-ADB)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  final text = log.formatPlainText(
                    version: controller.selfUpdater.localVersion,
                    connectionSummary: controller.isPaired
                        ? 'paired=${controller.connectionState.name}'
                        : 'local-only',
                  );
                  unawaited(Clipboard.setData(ClipboardData(text: text)));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Copied diagnostics (${log.length} lines)'),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                },
                child: const Text('Copy'),
              ),
              TextButton(
                onPressed: onOpen,
                child: const Text('Open'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              StatusDot(color: dotColor, size: 6),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    errCount > 0 ? c.statusDanger : c.textSecondary,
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
