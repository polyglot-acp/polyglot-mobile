import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/local_runtime_installer.dart';

/// Unified card rendered once per installed/configured local ACP agent in
/// `LocalProvidersSheet` under `Installed Agents`.
final class LocalInstalledAgentCard extends StatelessWidget {
  const LocalInstalledAgentCard({
    super.key,
    required this.id,
    required this.agent,
    required this.saved,
    required this.catalog,
    required this.runtimeReady,
    this.linuxContainerReady = false,
    required this.installBusy,
    required this.isProbing,
    required this.isAuthing,
    required this.onProbe,
    required this.onSignIn,
    required this.onEditApiKey,
    required this.onReinstall,
    required this.onEdit,
    required this.onRemove,
  });

  final String id;
  final HubRemoteAgent? agent;
  final LocalProviderConfig? saved;
  final LocalAgentCatalogItem? catalog;
  final bool runtimeReady;
  final bool linuxContainerReady;
  final bool installBusy;
  final bool isProbing;
  final bool isAuthing;
  final VoidCallback onProbe;
  final VoidCallback onSignIn;
  final VoidCallback? onEditApiKey;
  final VoidCallback? onReinstall;
  final VoidCallback? onEdit;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final name = agent?.name ?? saved?.name ?? catalog?.name ?? id;
    final installed = agent?.installed ?? (catalog != null || saved != null);
    final authStatus = agent?.authStatus ?? 'unknown';
    final version = agent?.version;
    final hasApiKey =
        catalog != null &&
        (saved?.env[catalog!.apiKeyEnv]?.trim().isNotEmpty ?? false);
    final canReinstall =
        catalog != null &&
        onReinstall != null &&
        !installBusy &&
        (!catalog!.requiresNodeRuntime || runtimeReady) &&
        (!catalog!.requiresLinuxContainer || linuxContainerReady);

    final authLabel = switch (authStatus) {
      'signed_in' => 'Signed in',
      'not_signed_in' => 'Not signed in',
      _ => 'Auth unknown',
    };

    return Container(
      key: ValueKey<String>('installed-agent-card-$id'),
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
              StatusDot(
                color: installed ? c.statusOk : c.statusDanger,
                size: 6.5,
                glow: installed,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '$id'
                      '${installed ? ' · installed' : ' · missing'}'
                      '${version != null && version.isNotEmpty ? ' · $version' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        c.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasApiKey)
                const Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: KbdBadge(label: 'Key set', highlight: true),
                ),
              const SizedBox(width: 6),
              KbdBadge(
                label: authLabel,
                highlight: authStatus == 'signed_in',
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 7,
            runSpacing: 6,
            children: [
              LocalActionChipButton(
                label: isProbing ? 'Probing…' : 'Probe',
                icon: Icons.radar_rounded,
                onTap: isProbing ? null : onProbe,
              ),
              LocalActionChipButton(
                label: isAuthing ? 'Signing in…' : 'Sign In',
                icon: Icons.vpn_key_outlined,
                accent: true,
                onTap: isAuthing ? null : onSignIn,
              ),
              if (catalog != null && onEditApiKey != null)
                LocalActionChipButton(
                  key: ValueKey<String>('apikey-agent-${catalog!.id}'),
                  label: 'API Key',
                  icon: Icons.key_rounded,
                  onTap: installBusy ? null : onEditApiKey,
                ),
              if (catalog != null)
                LocalActionChipButton(
                  key: ValueKey<String>('install-agent-${catalog!.id}'),
                  label: 'Reinstall',
                  icon: Icons.refresh_rounded,
                  onTap: canReinstall ? onReinstall : null,
                ),
              if (saved != null && onEdit != null)
                LocalActionChipButton(
                  label: 'Edit',
                  icon: Icons.edit_outlined,
                  onTap: onEdit,
                ),
              LocalActionChipButton(
                label: 'Remove',
                icon: Icons.delete_outline_rounded,
                danger: true,
                onTap: onRemove,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact Aerospace action chip shared by installed-agent cards and the auth
/// console inside `LocalProvidersSheet`.
final class LocalActionChipButton extends StatelessWidget {
  const LocalActionChipButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.accent = false,
    this.danger = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool accent;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = danger
        ? c.statusDanger
        : accent
        ? c.accentPrimary
        : c.textSecondary;
    final border = danger
        ? c.statusDanger.withValues(alpha: 0.45)
        : accent
        ? c.accentPrimary.withValues(alpha: 0.45)
        : c.borderSubtle;
    return Material(
      color: c.bgElevated,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13.5, color: fg),
              const SizedBox(width: 4),
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
