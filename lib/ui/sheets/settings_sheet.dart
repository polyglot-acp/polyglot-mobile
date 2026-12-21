import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_keep_alive_coordinator.dart';
import '../../state/pda_self_updater.dart';
import '../diagnostics_log_screen.dart';
import '../widgets/aerospace_controls.dart';
import 'local_providers_sheet.dart';

/// Displays the Aerospace PDA Settings modal bottom sheet (theme, accent,
/// on-device `acpd-ffi` runtime diagnostics, reconnect, and unpair controls).
void showPdaSettingsSheet(BuildContext context, PdaController controller) {
  final colors = context.colors;
  unawaited(controller.selfUpdater.ensureLocalVersionLoaded());
  unawaited(controller.keepAlive.refreshPlatformStatus());
  unawaited(controller.phoneUse.refreshStatus());
  unawaited(
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      backgroundColor: colors.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => ListenableBuilder(
        listenable: controller,
        builder: (sheetCtx, _) {
          final c = sheetCtx.colors;
          final isDark = sheetCtx.isDark;
          final s = controller.settings;
          final diag = controller.localDiagnostics;

          return SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AerospaceSheetHandle(),
                  Text(
                    'PDA Settings',
                    style: PolyglotTypography.displayTitle(c.textPrimary),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    controller.isPaired
                        ? '${s.deviceName} · ${s.serverUrl}'
                        : '${s.deviceName} · Local Mode',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(c.textMuted, size: 11),
                  ),
                  const SizedBox(height: 18),
                  _LocalEngineDiagnosticsCard(
                    diagnostics: diag,
                    mcpRunning: controller.mcpServer.isRunning,
                    mcpPort: controller.mcpServer.port,
                    mcpToolCount:
                        controller.mcpServer.appToolCount +
                        1 +
                        (controller.mcpPhoneUseEnabled
                            ? controller.mcpPhoneUseToolCount
                            : 0),
                    mcpPhoneUseEnabled: controller.mcpPhoneUseEnabled,
                    onProbe: () => unawaited(controller.runLocalExecProbe()),
                    onManageProviders: () {
                      Navigator.of(sheetCtx).pop();
                      showLocalProvidersSheet(context, controller);
                    },
                  ),
                  const SizedBox(height: 12),
                  _PhoneUseCard(controller: controller),
                  const SizedBox(height: 12),
                  _RelayNodeModeCard(controller: controller),
                  const SizedBox(height: 12),
                  _KeepAliveTierCard(controller: controller),
                  const SizedBox(height: 12),
                  _AutoCompactCard(controller: controller),
                  const SizedBox(height: 12),
                  _SelfUpdateCard(updater: controller.selfUpdater),
                  const SizedBox(height: 12),
                  _DiagnosticsLogCard(
                    controller: controller,
                    onOpen: () {
                      Navigator.of(sheetCtx).pop();
                      unawaited(
                        Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                DiagnosticsLogScreen(controller: controller),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Theme',
                    style: PolyglotTypography.uiLabel(c.textSecondary),
                  ),
                  const SizedBox(height: 8),
                  AerospaceSegmentedControl<String>(
                    selected: s.themeMode,
                    options: const [
                      (
                        value: 'dark',
                        label: 'Dark',
                        icon: Icons.dark_mode_outlined,
                      ),
                      (
                        value: 'light',
                        label: 'Light',
                        icon: Icons.light_mode_outlined,
                      ),
                      (
                        value: 'system',
                        label: 'System',
                        icon: Icons.brightness_auto_outlined,
                      ),
                    ],
                    onChanged: (mode) {
                      unawaited(controller.setThemeMode(mode));
                    },
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Accent',
                    style: PolyglotTypography.uiLabel(c.textSecondary),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in AccentPreset.all)
                        AerospacePillOption(
                          label: preset.name,
                          selected: s.accentId == preset.id,
                          swatchColor: isDark
                              ? preset.darkColor
                              : preset.lightColor,
                          onTap: () =>
                              unawaited(controller.setAccentId(preset.id)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  if (controller.isPaired)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.textPrimary,
                              side: BorderSide(color: c.borderStrong),
                              minimumSize: const Size.fromHeight(44),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              unawaited(controller.connect());
                            },
                            child: const Text('Reconnect'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.statusDanger,
                              side: BorderSide(
                                color: c.statusDanger.withValues(alpha: 0.7),
                              ),
                              minimumSize: const Size.fromHeight(44),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              unawaited(controller.unpair());
                            },
                            child: const Text('Unpair'),
                          ),
                        ),
                      ],
                    )
                  else
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.accentPrimary,
                        side: BorderSide(
                          color: c.accentPrimary.withValues(alpha: 0.65),
                        ),
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11),
                        ),
                      ),
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        controller.exitLocalOnlyMode();
                      },
                      child: const Text('Pair Relay Hub'),
                    ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      showLicensePage(
                        context: context,
                        applicationName: 'Polyglot PDA',
                        applicationVersion: '0.1.0',
                      );
                    },
                    child: Text(
                      'Open-source licenses',
                      style: PolyglotTypography.uiLabel(c.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

final class _RelayNodeModeCard extends StatelessWidget {
  const _RelayNodeModeCard({required this.controller});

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
              SizedBox(
                height: 26,
                child: Switch(
                  key: const ValueKey<String>('settings-relay-node-switch'),
                  value: enabled,
                  onChanged: controller.canUseLocalMode
                      ? (v) => unawaited(controller.setShareAsRelayNode(v))
                      : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            enabled
                ? 'Registers this phone as a controllable Node on the Relay Hub so Desktop/Web peers can view sessions, run local agents, and invoke MCP tools (including Phone Use when enabled). Pair with L2 Standby Node for background availability.'
                : 'Off · Phone acts as a Relay client only. Enable to let your Desktop or Web Polyglot control this phone symmetrically.',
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

final class _AutoCompactCard extends StatelessWidget {
  const _AutoCompactCard({required this.controller});

  final PdaController controller;

  static const List<({String id, String label, int? percent, int? tokens})>
  _presets = <({String id, String label, int? percent, int? tokens})>[
    (id: 'pct-70', label: '70%', percent: 70, tokens: null),
    (id: 'pct-80', label: '80%', percent: 80, tokens: null),
    (id: 'pct-90', label: '90%', percent: 90, tokens: null),
    (id: 'tok-128k', label: '128k', percent: null, tokens: 128000),
    (id: 'tok-200k', label: '200k', percent: null, tokens: 200000),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = controller.settings;
    final enabled = s.autoCompactEnabled;

    return Container(
      key: const ValueKey<String>('settings-auto-compact-card'),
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
                Icons.compress_rounded,
                size: 15,
                color: enabled ? c.accentPrimary : c.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Auto-Compact (Local)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                s.autoCompactSummaryLabel,
                style: PolyglotTypography.monoBadge(
                  enabled ? c.accentPrimary : c.textMuted,
                  size: 10.5,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 26,
                child: Switch(
                  key: const ValueKey<String>('settings-auto-compact-switch'),
                  value: enabled,
                  onChanged: (v) =>
                      unawaited(controller.setAutoCompactPolicy(enabled: v)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            enabled
                ? 'Automatically compacts context when usage reaches the selected budget.'
                : 'Off · Trigger compaction manually with /compact or enable a budget below.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
          ),
          const SizedBox(height: 9),
          Row(
            children: [
              for (var i = 0; i < _presets.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: _AutoCompactPresetChip(
                    presetKey: 'auto-compact-${_presets[i].id}',
                    label: _presets[i].label,
                    selected:
                        enabled &&
                        (_presets[i].tokens != null
                            ? s.autoCompactBudgetTokens == _presets[i].tokens
                            : (s.autoCompactBudgetTokens == null &&
                                  s.autoCompactBudgetPercent ==
                                      _presets[i].percent)),
                    onTap: () => unawaited(
                      controller.setAutoCompactPolicy(
                        enabled: true,
                        budgetPercent: _presets[i].percent,
                        clearBudgetPercent: _presets[i].percent == null,
                        budgetTokens: _presets[i].tokens,
                        clearBudgetTokens: _presets[i].tokens == null,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (enabled) ...[
            const SizedBox(height: 8),
            InkWell(
              key: const ValueKey<String>(
                'settings-auto-compact-native-env-toggle',
              ),
              borderRadius: BorderRadius.circular(8),
              onTap: () => unawaited(
                controller.setAutoCompactPolicy(
                  forwardNativeEnv: !s.autoCompactForwardNativeEnv,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Icon(
                      s.autoCompactForwardNativeEnv
                          ? Icons.check_box_rounded
                          : Icons.check_box_outline_blank_rounded,
                      size: 16,
                      color: s.autoCompactForwardNativeEnv
                          ? c.accentPrimary
                          : c.textMuted,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'Forward budget to provider native auto-compact env',
                        style: PolyglotTypography.uiLabel(
                          c.textSecondary,
                          size: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

final class _AutoCompactPresetChip extends StatelessWidget {
  const _AutoCompactPresetChip({
    required this.presetKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String presetKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.bgAccentSubtle : c.bgElevated,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: ValueKey<String>(presetKey),
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? c.accentPrimary : c.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: PolyglotTypography.monoBadge(
              selected ? c.accentPrimary : c.textSecondary,
              size: 10.5,
            ),
          ),
        ),
      ),
    );
  }
}

final class _KeepAliveTierCard extends StatelessWidget {
  const _KeepAliveTierCard({required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final keepAlive = controller.keepAlive;
    return ListenableBuilder(
      listenable: keepAlive,
      builder: (context, _) {
        final c = context.colors;
        final tier = controller.sleepTier;
        final status = keepAlive.status;
        final locks = <String>[
          if (status.serviceRunning) 'FGS (OOM 200)',
          if (status.wakeLockHeld) 'WakeLock',
          if (status.wifiLockHeld) 'Wi-Fi Lock',
        ];
        final lockSummary = locks.isEmpty
            ? 'Idle · No background lock held'
            : 'Active · ${locks.join(' · ')}';

        return Container(
          key: const ValueKey<String>('settings-keep-alive-card'),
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
                      'Background Keep-Alive',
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
              const SizedBox(height: 9),
              Row(
                children: [
                  for (var i = 0; i < PdaSleepTier.values.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Expanded(
                      child: _TierChip(
                        tier: PdaSleepTier.values[i],
                        selected: PdaSleepTier.values[i] == tier,
                        onTap: () => unawaited(
                          controller.setSleepTier(PdaSleepTier.values[i]),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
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
                      maxLines: 1,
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
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        status.isIgnoringBatteryOptimizations
                            ? c.textMuted
                            : c.accentPrimary,
                        size: 10.5,
                      ),
                    ),
                  ),
                  if (!status.isIgnoringBatteryOptimizations)
                    InkWell(
                      key: const ValueKey<String>(
                        'settings-allow-background-btn',
                      ),
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => unawaited(
                        keepAlive.requestIgnoreBatteryOptimizations(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        child: Text(
                          'Allow',
                          style: PolyglotTypography.monoBadge(
                            c.accentPrimary,
                            size: 10.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

final class _TierChip extends StatelessWidget {
  const _TierChip({
    required this.tier,
    required this.selected,
    required this.onTap,
  });

  final PdaSleepTier tier;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.bgAccentSubtle : c.bgElevated,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: ValueKey<String>('sleep-tier-${tier.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? c.accentPrimary : c.borderSubtle,
            ),
          ),
          child: Text(
            tier.shortLabel,
            style: PolyglotTypography.monoBadge(
              selected ? c.accentPrimary : c.textSecondary,
              size: 11,
            ),
          ),
        ),
      ),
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
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onManageProviders,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    'Providers',
                    style: PolyglotTypography.monoBadge(
                      c.accentPrimary,
                      size: 10.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onProbe,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    'Re-test',
                    style: PolyglotTypography.monoBadge(
                      c.accentPrimary,
                      size: 10.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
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

final class _PhoneUseCard extends StatelessWidget {
  const _PhoneUseCard({required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pu = controller.phoneUse;

    return ListenableBuilder(
      listenable: pu,
      builder: (context, _) {
        final enabled = controller.phoneUseEnabled;
        final status = pu.lastStatus;
        final halted = pu.isEmergencyStopped || status.emergencyStopped;
        final ready = enabled && status.isReady && !halted;

        final Color dotColor;
        final String statusLine;
        if (!enabled) {
          dotColor = c.textMuted;
          statusLine =
              'Off · Opt-in screen automation with denylist & STOP overlay';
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
          statusLine = 'Tier 1 Active · $size · $shot · 9 pu_* MCP tools';
        } else {
          dotColor = c.accentPrimary;
          statusLine =
              'Accessibility not enabled yet (Android 13+ sideload: App Info → ⋮ → Allow restricted settings, then enable Accessibility)';
        }

        final latestAudit = pu.auditLog.isNotEmpty ? pu.auditLog.first : null;

        return Container(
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
                      'Phone Use (PU · Tier 1)',
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 26,
                    child: Switch(
                      key: const ValueKey<String>('settings-phone-use-switch'),
                      value: enabled,
                      onChanged: (v) =>
                          unawaited(controller.setPhoneUseEnabled(v)),
                    ),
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
              if (enabled) ...[
                const SizedBox(height: 9),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (!status.isReady) ...[
                      _MiniActionPill(
                        key: const ValueKey<String>(
                          'settings-phone-use-app-info-btn',
                        ),
                        label: '1. App Info',
                        color: c.textPrimary,
                        borderColor: c.borderStrong,
                        onTap: () => unawaited(pu.openAppDetailsSettings()),
                      ),
                      _MiniActionPill(
                        key: const ValueKey<String>(
                          'settings-phone-use-a11y-btn',
                        ),
                        label: '2. Accessibility',
                        color: c.accentPrimary,
                        borderColor: c.accentPrimary.withValues(alpha: 0.7),
                        onTap: () => unawaited(pu.openAccessibilitySettings()),
                      ),
                    ],
                    if (halted)
                      _MiniActionPill(
                        key: const ValueKey<String>(
                          'settings-phone-use-resume-btn',
                        ),
                        label: 'Resume PU',
                        color: c.statusOk,
                        borderColor: c.statusOk.withValues(alpha: 0.7),
                        onTap: () => unawaited(pu.resumeFromEmergencyStop()),
                      )
                    else
                      _MiniActionPill(
                        key: const ValueKey<String>(
                          'settings-phone-use-stop-btn',
                        ),
                        label: 'Emergency STOP',
                        color: c.statusDanger,
                        borderColor: c.statusDanger.withValues(alpha: 0.7),
                        onTap: () => unawaited(
                          pu.emergencyStop(
                            reason: 'Manual Kill-Switch from Settings',
                          ),
                        ),
                      ),
                    _MiniActionPill(
                      label: 'Refresh',
                      color: c.textSecondary,
                      borderColor: c.borderSubtle,
                      onTap: () => unawaited(pu.refreshStatus()),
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
            ],
          ),
        );
      },
    );
  }
}

final class _MiniActionPill extends StatelessWidget {
  const _MiniActionPill({
    super.key,
    required this.label,
    required this.color,
    required this.borderColor,
    required this.onTap,
  });

  final String label;
  final Color color;
  final Color borderColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderColor),
        ),
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(color, size: 10.5),
        ),
      ),
    );
  }
}

final class _SelfUpdateCard extends StatelessWidget {
  const _SelfUpdateCard({required this.updater});

  final PdaSelfUpdater updater;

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
    final c = context.colors;
    final local = updater.localVersion;
    final latest = updater.latestRelease;
    final status = updater.status;

    final dotColor = switch (status) {
      PdaSelfUpdateStatus.available => c.accentPrimary,
      PdaSelfUpdateStatus.upToDate || PdaSelfUpdateStatus.launched => c.statusOk,
      PdaSelfUpdateStatus.checking ||
      PdaSelfUpdateStatus.downloading ||
      PdaSelfUpdateStatus.verifying ||
      PdaSelfUpdateStatus.needsPermission => c.accentSecondary,
      PdaSelfUpdateStatus.error => c.statusDanger,
      PdaSelfUpdateStatus.idle => c.textMuted,
    };

    final statusLine = switch (status) {
      PdaSelfUpdateStatus.idle =>
        'Installed v${local.versionName} (build ${local.versionCode})',
      PdaSelfUpdateStatus.checking => 'Checking GitHub Releases…',
      PdaSelfUpdateStatus.upToDate =>
        'Up to date · build ${local.versionCode}'
            '${latest != null && latest.shortCommit.isNotEmpty ? ' (${latest.shortCommit})' : ''}',
      PdaSelfUpdateStatus.available =>
        'Update ready: build ${latest?.versionCode ?? '?'}'
            '${latest != null && latest.shortCommit.isNotEmpty ? ' · ${latest.shortCommit}' : ''}',
      PdaSelfUpdateStatus.downloading =>
        updater.totalBytes != null && updater.totalBytes! > 0
            ? 'Downloading APK… ${_formatBytes(updater.receivedBytes)} / ${_formatBytes(updater.totalBytes!)}'
            : 'Downloading APK… ${_formatBytes(updater.receivedBytes)}',
      PdaSelfUpdateStatus.verifying => 'Verifying SHA-256 checksum…',
      PdaSelfUpdateStatus.needsPermission =>
        'Allow "Install unknown apps" in Android Settings, then tap Install.',
      PdaSelfUpdateStatus.launched =>
        'Android installer opened — confirm Update to upgrade in place.',
      PdaSelfUpdateStatus.error =>
        updater.errorMessage ?? 'Update check failed.',
    };

    final progress =
        status == PdaSelfUpdateStatus.downloading &&
            updater.totalBytes != null &&
            updater.totalBytes! > 0
        ? (updater.receivedBytes / updater.totalBytes!).clamp(0.0, 1.0)
        : null;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: status == PdaSelfUpdateStatus.available
              ? c.accentPrimary.withValues(alpha: 0.65)
              : c.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.system_update_outlined,
                size: 15,
                color: c.accentPrimary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'App Self-Update (CI)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: updater.isBusy
                    ? null
                    : () => unawaited(updater.checkForUpdate()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    updater.isBusy ? 'Busy…' : 'Check',
                    style: PolyglotTypography.monoBadge(
                      updater.isBusy ? c.textMuted : c.accentPrimary,
                      size: 10.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              StatusDot(
                color: dotColor,
                size: 6,
                pulsing: updater.isBusy,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  statusLine,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    status == PdaSelfUpdateStatus.error
                        ? c.statusDanger
                        : c.textSecondary,
                    size: 10.5,
                  ),
                ),
              ),
            ],
          ),
          if (status == PdaSelfUpdateStatus.downloading ||
              status == PdaSelfUpdateStatus.verifying) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 4,
                backgroundColor: c.borderSubtle,
                valueColor: AlwaysStoppedAnimation<Color>(c.accentPrimary),
              ),
            ),
          ],
          if (latest != null &&
              latest.notes.isNotEmpty &&
              (status == PdaSelfUpdateStatus.available ||
                  status == PdaSelfUpdateStatus.upToDate)) ...[
            const SizedBox(height: 6),
            Text(
              latest.notes,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
            ),
          ],
          if (status == PdaSelfUpdateStatus.available ||
              status == PdaSelfUpdateStatus.needsPermission ||
              (status == PdaSelfUpdateStatus.launched &&
                  updater.hasCachedVerifiedApk)) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: c.accentPrimary,
                  foregroundColor: c.accentOnPrimary,
                  minimumSize: const Size.fromHeight(38),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                onPressed: updater.isBusy
                    ? null
                    : () => unawaited(
                        updater.hasCachedVerifiedApk
                            ? updater.retryInstallDownloaded()
                            : updater.downloadAndInstall(),
                      ),
                icon: Icon(
                  updater.hasCachedVerifiedApk
                      ? Icons.install_mobile_rounded
                      : Icons.download_rounded,
                  size: 16,
                ),
                label: Text(
                  updater.hasCachedVerifiedApk
                      ? 'Install Downloaded APK'
                      : 'Download & Install Update',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

final class _DiagnosticsLogCard extends StatelessWidget {
  const _DiagnosticsLogCard({
    required this.controller,
    required this.onOpen,
  });

  final PdaController controller;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final log = controller.diagnosticsLog;
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) {
        final c = context.colors;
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
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () {
                      final text = log.formatPlainText(
                        version: controller.selfUpdater.localVersion,
                        connectionSummary: controller.isPaired
                            ? 'paired=${controller.connectionState.name}'
                            : 'local-only',
                      );
                      unawaited(Clipboard.setData(ClipboardData(text: text)));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Copied diagnostics (${log.length} lines)',
                          ),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      child: Text(
                        'Copy',
                        style: PolyglotTypography.monoBadge(
                          c.textSecondary,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: onOpen,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      child: Text(
                        'Open',
                        style: PolyglotTypography.monoBadge(
                          c.accentPrimary,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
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
      },
    );
  }
}
