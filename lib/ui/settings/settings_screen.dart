import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../../state/pda_settings_store.dart';
import '../sheets/local_providers_sheet.dart';
import '../terminal_screen.dart';
import '../widgets/aerospace_controls.dart';
import 'auto_compact_section.dart';
import 'developer_diagnostics_screen.dart';
import 'external_mcp_settings_section.dart';
import 'settings_sections.dart';
import 'voice_settings_section.dart';

/// User-first full-screen Settings route (ADR 0012 Wave 2B & Wave 3A).
///
/// Ordered from everyday preferences to advanced tooling:
/// 1. Appearance (Interface Mode, Theme, Accent)
/// 2. Connection & Nodes
/// 3. AI & Automation (Auto-Compact, Background Keep-Alive, Android Phone Use,
///    Voice Input)
/// 4. About (App version, Check for Updates, Open-source licenses)
/// 5. Runtime & Advanced (Local Providers, Linux Terminal, Developer &
///    Diagnostics)
final class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

final class _SettingsScreenState extends State<SettingsScreen> {
  late final Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = Listenable.merge(<Listenable>[
      widget.controller.settingsListenable,
      widget.controller.nodesListenable,
      widget.controller.selfUpdater,
      widget.controller.keepAlive,
      widget.controller.phoneUse,
      widget.controller.externalMcp,
      widget.controller.voiceStore,
    ]);
    unawaited(widget.controller.selfUpdater.ensureLocalVersionLoaded());
    unawaited(widget.controller.keepAlive.refreshPlatformStatus());
    unawaited(widget.controller.phoneUse.refreshStatus());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final c = context.colors;
        final isDark = context.isDark;
        final ctrl = widget.controller;
        final s = ctrl.settings;
        final onlineNodes = ctrl.nodes.where((n) => n.online).length;

        return Scaffold(
          key: const ValueKey<String>('settings-screen-scaffold'),
          backgroundColor: c.bgCanvas,
          appBar: AppBar(
            backgroundColor: c.bgCanvas,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            title: Semantics(
              header: true,
              child: Text(
                'Settings',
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
                const SettingsSectionHeader(title: 'Appearance'),
                const SizedBox(height: 8),
                SettingsSectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Interface Mode',
                        style: PolyglotTypography.uiLabel(
                          c.textSecondary,
                          size: 12.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      AerospaceSegmentedControl<String>(
                        key: const ValueKey<String>(
                          'settings-ui-mode-segmented',
                        ),
                        selected: ctrl.uiMode,
                        options: const [
                          (
                            value: PdaSettings.uiModeRoom,
                            label: 'Room',
                            icon: Icons.book_outlined,
                          ),
                          (
                            value: PdaSettings.uiModeStudio,
                            label: 'Studio',
                            icon: Icons.tune_rounded,
                          ),
                        ],
                        onChanged: (mode) => unawaited(ctrl.setUiMode(mode)),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Drag down the top arc or open Settings in chat to switch between Room and Studio anytime.',
                        style: PolyglotTypography.uiLabel(
                          c.textMuted,
                          size: 11.5,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Theme',
                        style: PolyglotTypography.uiLabel(
                          c.textSecondary,
                          size: 12.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      AerospaceSegmentedControl<String>(
                        key: const ValueKey<String>('settings-theme-segmented'),
                        selected: s.themeMode,
                        options: const [
                          (
                            value: 'system',
                            label: 'System',
                            icon: Icons.brightness_auto_outlined,
                          ),
                          (
                            value: 'light',
                            label: 'Light',
                            icon: Icons.light_mode_outlined,
                          ),
                          (
                            value: 'dark',
                            label: 'Dark',
                            icon: Icons.dark_mode_outlined,
                          ),
                        ],
                        onChanged: (mode) => unawaited(ctrl.setThemeMode(mode)),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Accent Color',
                        style: PolyglotTypography.uiLabel(
                          c.textSecondary,
                          size: 12.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in AccentPreset.all)
                            AerospacePillOption(
                              key: ValueKey<String>(
                                'settings-accent-${preset.id}',
                              ),
                              label: preset.name,
                              selected: s.accentId == preset.id,
                              swatchColor: isDark
                                  ? preset.darkColor
                                  : preset.lightColor,
                              onTap: () =>
                                  unawaited(ctrl.setAccentId(preset.id)),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                const SettingsSectionHeader(title: 'Connection & Nodes'),
                const SizedBox(height: 8),
                SettingsConnectionNodesCard(
                  controller: ctrl,
                  onlineNodeCount: onlineNodes,
                ),
                const SizedBox(height: 22),
                const SettingsSectionHeader(title: 'AI & Automation'),
                const SizedBox(height: 8),
                AutoCompactSection(controller: ctrl),
                const SizedBox(height: 10),
                SettingsKeepAlivePrimaryCard(controller: ctrl),
                const SizedBox(height: 10),
                SettingsPhoneUsePrimaryCard(controller: ctrl),
                const SizedBox(height: 10),
                VoiceSettingsCard(controller: ctrl),
                const SizedBox(height: 22),
                const SettingsSectionHeader(title: 'About'),
                const SizedBox(height: 8),
                SettingsAboutUpdateCard(updater: ctrl.selfUpdater),
                const SizedBox(height: 10),
                SettingsNavigationTileCard(
                  tileKey: const ValueKey<String>('settings-licenses-row'),
                  icon: Icons.description_outlined,
                  title: 'Open-source licenses',
                  subtitle: 'Third-party packages and attributions',
                  onTap: () {
                    final localVer = ctrl.selfUpdater.localVersion;
                    final appVersion = localVer.versionCode > 0
                        ? '${localVer.versionName}+${localVer.versionCode}'
                        : localVer.versionName;
                    showLicensePage(
                      context: context,
                      applicationName: 'Polyglot PDA',
                      applicationVersion: appVersion,
                    );
                  },
                ),
                const SizedBox(height: 22),
                const SettingsSectionHeader(title: 'Runtime & Advanced'),
                const SizedBox(height: 8),
                SettingsNavigationTileCard(
                  tileKey: const ValueKey<String>(
                    'settings-local-providers-row',
                  ),
                  icon: Icons.smart_toy_outlined,
                  title: 'Local Providers',
                  subtitle: 'Manage on-device AI models, keys, and sign-in',
                  onTap: () => showLocalProvidersSheet(context, ctrl),
                ),
                const SizedBox(height: 10),
                SettingsNavigationTileCard(
                  tileKey: const ValueKey<String>(
                    'settings-local-terminal-row',
                  ),
                  icon: Icons.terminal_rounded,
                  title: 'Linux Terminal',
                  subtitle:
                      'Embedded Ubuntu container, packages, and local shell',
                  onTap: () {
                    unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => TerminalScreen(controller: ctrl),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
                SettingsNavigationTileCard(
                  tileKey: const ValueKey<String>(
                    'settings-developer-diagnostics-row',
                  ),
                  icon: Icons.developer_mode_rounded,
                  title: 'Developer & Diagnostics',
                  subtitle:
                      'Engine probes, keep-alive internals, relay node & logs',
                  onTap: () {
                    unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              DeveloperDiagnosticsScreen(controller: ctrl),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
                SettingsNavigationTileCard(
                  tileKey: const ValueKey<String>('settings-external-mcp-row'),
                  icon: Icons.extension_outlined,
                  title: 'External MCP Connectors',
                  subtitle: ctrl.externalMcp.vaultStatus != null
                      ? '${ctrl.externalMcp.vaultStatus!.securityLevel.wireValue} · '
                            '${ctrl.externalMcp.connectors.length} '
                            '${ctrl.externalMcp.connectors.length == 1 ? 'connector' : 'connectors'}'
                      : 'Local keyring vault, OAuth 2.1 & API key connectors',
                  onTap: () {
                    unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => ExternalMcpSettingsScreen(
                            controller: ctrl.externalMcp,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
                SettingsSpatialWorkspaceCard(controller: ctrl),
              ],
            ),
          ),
        );
      },
    );
  }
}
