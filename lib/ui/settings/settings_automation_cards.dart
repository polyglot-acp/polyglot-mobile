import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../../state/pda_keep_alive_coordinator.dart';
import '../../state/pda_self_updater.dart';
import 'settings_sections.dart';

/// User-facing Background Keep-Alive card using plain labels (`Off`, `Active`,
/// `Standby`, `Always On`).
final class SettingsKeepAlivePrimaryCard extends StatelessWidget {
  const SettingsKeepAlivePrimaryCard({super.key, required this.controller});

  final PdaController controller;

  static String humanLabel(PdaSleepTier tier) => switch (tier) {
    PdaSleepTier.l0PowerSaver => 'Off',
    PdaSleepTier.l1TaskGuard => 'Active',
    PdaSleepTier.l2StandbyNode => 'Standby',
    PdaSleepTier.l3Workstation => 'Always On',
  };

  static String humanDescription(PdaSleepTier tier) => switch (tier) {
    PdaSleepTier.l0PowerSaver =>
      'Lets Android pause background work to save battery.',
    PdaSleepTier.l1TaskGuard =>
      'Stays active while an AI task or command is running (Recommended).',
    PdaSleepTier.l2StandbyNode =>
      'Keeps the app ready in the background for quick resume.',
    PdaSleepTier.l3Workstation =>
      'Keeps processing and Wi-Fi awake continuously.',
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final keepAlive = controller.keepAlive;
    final tier = controller.sleepTier;
    final status = keepAlive.status;

    return SettingsSectionCard(
      key: const ValueKey<String>('settings-keep-alive-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.shield_moon_outlined,
                size: 16,
                color: c.accentPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Background Keep-Alive',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                humanLabel(tier),
                style: PolyglotTypography.uiLabel(
                  c.accentPrimary,
                  size: 12,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (var i = 0; i < PdaSleepTier.values.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: _KeepAliveOptionButton(
                    tier: PdaSleepTier.values[i],
                    label: humanLabel(PdaSleepTier.values[i]),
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
            humanDescription(tier),
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
          if (!status.isIgnoringBatteryOptimizations) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                StatusDot(color: c.accentPrimary, size: 6),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'Battery optimization is restricting background tasks.',
                    style: PolyglotTypography.uiLabel(
                      c.textSecondary,
                      size: 11.5,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey<String>('settings-allow-background-btn'),
                  onPressed: () => unawaited(
                    keepAlive.requestIgnoreBatteryOptimizations(),
                  ),
                  child: const Text('Allow'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

final class _KeepAliveOptionButton extends StatelessWidget {
  const _KeepAliveOptionButton({
    required this.tier,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final PdaSleepTier tier;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Background Keep-Alive $label',
      child: Material(
        color: selected ? c.bgAccentSubtle : c.bgElevated,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          key: ValueKey<String>('sleep-tier-${tier.id}'),
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: selected ? c.accentPrimary : c.borderSubtle,
                ),
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  selected ? c.accentPrimary : c.textSecondary,
                  size: 11.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Plain-language Android Phone Use card in primary Settings.
final class SettingsPhoneUsePrimaryCard extends StatelessWidget {
  const SettingsPhoneUsePrimaryCard({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pu = controller.phoneUse;
    final enabled = controller.phoneUseEnabled;
    final status = pu.lastStatus;
    final halted = pu.isEmergencyStopped || status.emergencyStopped;
    final ready = enabled && status.isReady && !halted;

    final String statusText;
    final Color statusColor;
    if (!enabled) {
      statusText =
          'Off · Allow assistants to interact with apps on your screen when needed.';
      statusColor = c.textMuted;
    } else if (halted) {
      statusText = 'Paused by safety stop.';
      statusColor = c.statusDanger;
    } else if (ready) {
      statusText = 'Ready · Accessibility permission granted.';
      statusColor = c.statusOk;
    } else {
      statusText =
          'Setup required · Allow restricted settings in App Info, then enable Accessibility.';
      statusColor = c.accentPrimary;
    }

    return SettingsSectionCard(
      borderColor: halted ? c.statusDanger.withValues(alpha: 0.65) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.touch_app_rounded,
                size: 16,
                color: halted ? c.statusDanger : c.accentPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Android Phone Use',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Semantics(
                label: 'Android Phone Use',
                toggled: enabled,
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
                padding: const EdgeInsets.only(top: 5),
                child: StatusDot(color: statusColor, size: 6),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  statusText,
                  style: PolyglotTypography.uiLabel(
                    halted ? c.statusDanger : c.textMuted,
                    size: 11.5,
                  ),
                ),
              ),
            ],
          ),
          if (enabled) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!status.isReady) ...[
                  OutlinedButton(
                    key: const ValueKey<String>(
                      'settings-phone-use-app-info-btn',
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.textPrimary,
                      side: BorderSide(color: c.borderStrong),
                      minimumSize: const Size(44, 40),
                    ),
                    onPressed: () => unawaited(pu.openAppDetailsSettings()),
                    child: const Text('1. App Info'),
                  ),
                  OutlinedButton(
                    key: const ValueKey<String>('settings-phone-use-a11y-btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.accentPrimary,
                      side: BorderSide(
                        color: c.accentPrimary.withValues(alpha: 0.7),
                      ),
                      minimumSize: const Size(44, 40),
                    ),
                    onPressed: () => unawaited(pu.openAccessibilitySettings()),
                    child: const Text('2. Accessibility'),
                  ),
                ],
                if (halted)
                  OutlinedButton(
                    key: const ValueKey<String>(
                      'settings-phone-use-resume-btn',
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.statusOk,
                      side: BorderSide(
                        color: c.statusOk.withValues(alpha: 0.7),
                      ),
                      minimumSize: const Size(44, 40),
                    ),
                    onPressed: () => unawaited(pu.resumeFromEmergencyStop()),
                    child: const Text('Resume'),
                  )
                else
                  OutlinedButton(
                    key: const ValueKey<String>('settings-phone-use-stop-btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.statusDanger,
                      side: BorderSide(
                        color: c.statusDanger.withValues(alpha: 0.7),
                      ),
                      minimumSize: const Size(44, 40),
                    ),
                    onPressed: () => unawaited(
                      pu.emergencyStop(
                        reason: 'Manual safety stop from Settings',
                      ),
                    ),
                    child: const Text('Safety Stop'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// App version and self-update status card for the About section.
final class SettingsAboutUpdateCard extends StatelessWidget {
  const SettingsAboutUpdateCard({super.key, required this.updater});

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

    final statusLine = switch (status) {
      PdaSelfUpdateStatus.idle =>
        'Version ${local.versionName} (Build ${local.versionCode})',
      PdaSelfUpdateStatus.checking => 'Checking for updates…',
      PdaSelfUpdateStatus.upToDate =>
        'Up to date · v${local.versionName} (Build ${local.versionCode})',
      PdaSelfUpdateStatus.available =>
        'Update available · Build ${latest?.versionCode ?? '?'}',
      PdaSelfUpdateStatus.downloading =>
        updater.totalBytes != null && updater.totalBytes! > 0
            ? 'Downloading… ${_formatBytes(updater.receivedBytes)} / ${_formatBytes(updater.totalBytes!)}'
            : 'Downloading… ${_formatBytes(updater.receivedBytes)}',
      PdaSelfUpdateStatus.verifying => 'Verifying update package…',
      PdaSelfUpdateStatus.needsPermission =>
        'Allow "Install unknown apps" in Android Settings, then tap Install.',
      PdaSelfUpdateStatus.launched =>
        'Installer opened — confirm Update to finish.',
      PdaSelfUpdateStatus.error =>
        updater.errorMessage ?? 'Could not check for updates.',
    };

    final progress =
        status == PdaSelfUpdateStatus.downloading &&
            updater.totalBytes != null &&
            updater.totalBytes! > 0
        ? (updater.receivedBytes / updater.totalBytes!).clamp(0.0, 1.0)
        : null;

    return SettingsSectionCard(
      borderColor: status == PdaSelfUpdateStatus.available
          ? c.accentPrimary.withValues(alpha: 0.65)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.system_update_outlined,
                size: 16,
                color: c.accentPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Polyglot PDA',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: updater.isBusy
                    ? null
                    : () => unawaited(updater.checkForUpdate()),
                child: Text(updater.isBusy ? 'Checking…' : 'Check for Updates'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            statusLine,
            style: PolyglotTypography.uiLabel(
              status == PdaSelfUpdateStatus.error
                  ? c.statusDanger
                  : c.textSecondary,
              size: 12,
            ),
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
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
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
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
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
                      ? 'Install Downloaded Update'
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
