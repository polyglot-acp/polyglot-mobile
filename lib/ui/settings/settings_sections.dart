import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../../state/pda_settings_store.dart';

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
    final remoteNodes = <HubNodeInfo>[
      for (final node in controller.nodes)
        if (node.online && !controller.isLocalNode(node.nodeId)) node,
    ];
    String? transportSummary;
    Color transportColor = c.textMuted;
    if (isPaired && remoteNodes.isNotEmpty) {
      HubTransportKind? best;
      for (final node in remoteNodes) {
        final kind = controller.activeTransportKindFor(node.nodeId);
        if (kind == HubTransportKind.lanDirect) {
          best = kind;
          break;
        }
        if (kind == HubTransportKind.irohP2p &&
            best != HubTransportKind.lanDirect) {
          best = kind;
        } else if (kind != null && best == null) {
          best = kind;
        }
      }
      if (best == HubTransportKind.lanDirect) {
        transportSummary = 'LAN Direct';
        transportColor = c.statusOk;
      } else if (best == HubTransportKind.irohP2p) {
        transportSummary = 'iroh P2P';
        transportColor = c.accentPrimary;
      } else if (best == HubTransportKind.relayWs) {
        transportSummary = 'Cloud Relay';
        transportColor = c.textMuted;
      }
    }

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
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$statusLabel · $onlineNodeCount online',
                    style: PolyglotTypography.monoBadge(statusColor, size: 10.5),
                  ),
                  if (transportSummary != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      transportSummary,
                      key: const ValueKey<String>('settings-transport-tier'),
                      style: PolyglotTypography.monoBadge(
                        transportColor,
                        size: 10,
                      ),
                    ),
                  ],
                ],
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
                    onPressed: () {
                      unawaited(controller.connect());
                      for (final node in remoteNodes) {
                        unawaited(
                          controller.probePeerRoute(
                            node.nodeId,
                            trigger: ProbeTrigger.manual,
                            bypassNegativeCache: true,
                          ),
                        );
                      }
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
          const SizedBox(height: 12),
          Divider(height: 1, thickness: 1, color: c.borderSubtle),
          const SizedBox(height: 12),
          _SettingsIrohRelayUrlRow(controller: controller),
        ],
      ),
    );
  }
}

final class _SettingsIrohRelayUrlRow extends StatelessWidget {
  const _SettingsIrohRelayUrlRow({required this.controller});

  final PdaController controller;

  Future<void> _openEditDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _IrohRelayUrlEditDialog(controller: controller),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final currentUrl = controller.irohRelayUrl;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'iroh P2P Relay (Optional)',
                style: PolyglotTypography.uiLabel(
                  c.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                currentUrl.isEmpty
                    ? 'Trusted peer hints only (self-hosted https:// override)'
                    : currentUrl,
                key: const ValueKey<String>('settings-iroh-relay-url-value'),
                style: currentUrl.isEmpty
                    ? PolyglotTypography.uiLabel(c.textMuted, size: 11)
                    : PolyglotTypography.mono(c.textSecondary, size: 11.5),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          key: const ValueKey<String>('settings-iroh-relay-url-edit'),
          style: OutlinedButton.styleFrom(
            foregroundColor: c.accentPrimary,
            side: BorderSide(color: c.accentPrimary.withValues(alpha: 0.65)),
            minimumSize: const Size(64, 36),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          onPressed: () => unawaited(_openEditDialog(context)),
          child: const Text('Edit'),
        ),
      ],
    );
  }
}

final class _IrohRelayUrlEditDialog extends StatefulWidget {
  const _IrohRelayUrlEditDialog({required this.controller});

  final PdaController controller;

  @override
  State<_IrohRelayUrlEditDialog> createState() =>
      _IrohRelayUrlEditDialogState();
}

final class _IrohRelayUrlEditDialogState
    extends State<_IrohRelayUrlEditDialog> {
  late final TextEditingController _textController;
  bool _saving = false;
  String? _feedback;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(
      text: widget.controller.irohRelayUrl,
    );
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final raw = _textController.text.trim();
    if (PdaSettings.tryNormalizeIrohRelayUrl(raw) == null) {
      setState(() {
        _isError = true;
        _feedback =
            'Enter a valid https:// URL without credentials, query, or fragment (or leave empty).';
      });
      return;
    }
    setState(() {
      _saving = true;
      _feedback = null;
      _isError = false;
    });
    try {
      await widget.controller.setIrohRelayUrl(raw);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _isError = true;
        _feedback = err.toString();
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      backgroundColor: c.bgElevated,
      title: Text(
        'iroh P2P Relay (Optional)',
        style: PolyglotTypography.uiLabel(
          c.textPrimary,
          size: 15,
          weight: FontWeight.w600,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Self-hosted https:// iroh-relay for Direct UDP hole-punching outside LAN. Leave empty to use trusted peer hints only.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey<String>('settings-iroh-relay-url-field'),
            controller: _textController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            style: PolyglotTypography.mono(c.textPrimary, size: 12),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'https://relay.example.com',
              hintStyle: PolyglotTypography.mono(c.textMuted, size: 12),
              filled: true,
              fillColor: c.bgCanvas,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: c.borderSubtle),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: c.borderSubtle),
              ),
            ),
            onSubmitted: (_) => unawaited(_save()),
          ),
          if (_feedback != null) ...[
            const SizedBox(height: 8),
            Text(
              _feedback!,
              key: const ValueKey<String>('settings-iroh-relay-url-feedback'),
              style: PolyglotTypography.uiLabel(
                _isError ? c.statusDanger : c.statusOk,
                size: 11,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('settings-iroh-relay-url-save'),
          onPressed: _saving ? null : () => unawaited(_save()),
          child: const Text('Save'),
        ),
      ],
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
