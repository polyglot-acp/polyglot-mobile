import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';

export 'settings_automation_cards.dart';

/// Section heading inside [SettingsScreen] with semantic header role.
final class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.only(left: 2),
        child: Text(
          title,
          style: PolyglotTypography.uiLabel(
            c.textMuted,
            size: 12,
            weight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Standard Aerospace container card used across Settings sections.
final class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    required this.child,
    this.borderColor,
  });

  final Widget child;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor ?? c.borderSubtle),
      ),
      child: child,
    );
  }
}

/// Full-width tappable navigation tile inside Settings with >= 56dp height and
/// explicit accessibility semantics.
final class SettingsNavigationTileCard extends StatelessWidget {
  const SettingsNavigationTileCard({
    super.key,
    this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final Key? tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: title,
      hint: subtitle,
      child: Material(
        color: c.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: tileKey,
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.borderSubtle),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: c.accentPrimary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: PolyglotTypography.uiLabel(
                            c.textPrimary,
                            size: 13.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: PolyglotTypography.uiLabel(
                            c.textMuted,
                            size: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.keyboard_arrow_right_rounded,
                    size: 20,
                    color: c.textMuted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Toggle controlling whether model reasoning steps render in conversations.
final class SettingsReasoningToggleRow extends StatelessWidget {
  const SettingsReasoningToggleRow({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = controller.showChainOfThought;
    return Container(
      key: const ValueKey<String>('settings-show-cot-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.psychology_outlined,
                size: 16,
                color: enabled ? c.accentPrimary : c.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Show Reasoning',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Semantics(
                label: 'Show Reasoning',
                toggled: enabled,
                child: Switch(
                  key: const ValueKey<String>('settings-show-cot-switch'),
                  value: enabled,
                  onChanged: (v) =>
                      unawaited(controller.setShowChainOfThought(v)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            enabled
                ? 'Default on for conversations and side branches. Each chat top bar can override independently.'
                : 'Default off for conversations. Individual chats can still toggle reasoning on without mutating history.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
        ],
      ),
    );
  }
}

/// Relay Hub pairing, device name, online node summary, and reconnect/unpair.
final class SettingsConnectionNodesCard extends StatelessWidget {
  const SettingsConnectionNodesCard({
    super.key,
    required this.controller,
    required this.onlineNodeCount,
  });

  final PdaController controller;
  final int onlineNodeCount;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = controller.settings;
    final isPaired = controller.isPaired;
    final connected = controller.isConnected;
    final statusLabel = !isPaired
        ? 'Local only'
        : connected
        ? 'Connected'
        : 'Offline';
    final statusColor = !isPaired
        ? c.textMuted
        : connected
        ? c.statusOk
        : c.accentSecondary;

    return SettingsSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StatusDot(color: statusColor, size: 7, glow: connected),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isPaired ? s.serverUrl : 'Relay Hub not paired',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textMuted,
                        size: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$statusLabel · $onlineNodeCount online',
                style: PolyglotTypography.monoBadge(statusColor, size: 10.5),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (isPaired)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.textPrimary,
                      side: BorderSide(color: c.borderStrong),
                      minimumSize: const Size.fromHeight(44),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => unawaited(controller.connect()),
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
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () {
                      Navigator.of(context).pop();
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
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () {
                Navigator.of(context).pop();
                controller.exitLocalOnlyMode();
              },
              child: const Text('Pair Relay Hub'),
            ),
        ],
      ),
    );
  }
}

/// Persisted toggle for the Wave 4A 2D Spatial Workspace (Sky Islands).
final class SettingsSpatialWorkspaceCard extends StatelessWidget {
  const SettingsSpatialWorkspaceCard({super.key, required this.controller});

  final PdaController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = controller.spatialWorkspaceEnabled;

    return SettingsSectionCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: enabled ? c.bgAccentSubtle : c.bgSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: enabled
                    ? c.accentPrimary.withValues(alpha: 0.45)
                    : c.borderSubtle,
              ),
            ),
            child: Icon(
              Icons.layers_outlined,
              size: 18,
              color: enabled ? c.accentPrimary : c.textSecondary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Spatial Workspace (Sky Islands)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Peel messages into floating 2D capsules and stash cross-session context in the bottom-right Singularity. Turn off for classic linear chat.',
                  style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Semantics(
            toggled: enabled,
            label: 'Spatial Workspace (Sky Islands)',
            child: Switch.adaptive(
              key: const ValueKey<String>('settings-spatial-workspace-switch'),
              value: enabled,
              onChanged: (value) =>
                  unawaited(controller.setSpatialWorkspaceEnabled(value)),
            ),
          ),
        ],
      ),
    );
  }
}
