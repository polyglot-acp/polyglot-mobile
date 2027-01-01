import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_external_mcp_controller.dart';
import '../widgets/aerospace_controls.dart';
import 'external_mcp_dialogs.dart';
import 'settings_sections.dart';

/// Full-screen mobile Settings route hosting [ExternalMcpSettingsSection]
/// ("one-and-a-half page" external MCP connector management, `PLG-9`).
final class ExternalMcpSettingsScreen extends StatelessWidget {
  const ExternalMcpSettingsScreen({super.key, required this.controller});

  final PdaExternalMcpController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      key: const ValueKey<String>('external-mcp-settings-screen'),
      backgroundColor: c.bgCanvas,
      appBar: AppBar(
        backgroundColor: c.bgCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Semantics(
          header: true,
          child: Text(
            'External MCP Connectors',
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
            ExternalMcpSettingsSection(controller: controller),
          ],
        ),
      ),
    );
  }
}

/// Lightweight "one-and-a-half page" mobile Settings section for managing
/// local `polyglot-keyring` external MCP connectors (`PLG-9`).
///
/// Surfaces:
/// - Vault backend health (`android_strongbox` / `android_tee` / unavailable)
/// - Connector list (name, endpoint URL, auth status badge, tool count,
///   `Standard` / `Read Only` toggle)
/// - OAuth 2.1 **Authorize** with bounded polling + manual callback fallback
/// - Dedicated obscured **Set API Key** dialog
/// - **Sync**, **Revoke** (RFC 7009), **Delete** (two-step confirmation), and
///   **Add Connector**
final class ExternalMcpSettingsSection extends StatefulWidget {
  const ExternalMcpSettingsSection({
    super.key,
    required this.controller,
    this.autoRefreshOnInit = true,
  });

  final PdaExternalMcpController controller;
  final bool autoRefreshOnInit;

  @override
  State<ExternalMcpSettingsSection> createState() =>
      _ExternalMcpSettingsSectionState();
}

final class _ExternalMcpSettingsSectionState
    extends State<ExternalMcpSettingsSection> {
  @override
  void initState() {
    super.initState();
    if (widget.autoRefreshOnInit &&
        !widget.controller.hasLoadedOnce &&
        !widget.controller.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(widget.controller.refresh());
      });
    }
  }

  Future<void> _openAddConnectorDialog() async {
    final request = await showDialog<KeyringUpsertConnectorRequest>(
      context: context,
      builder: (_) => const ExternalMcpAddConnectorDialog(),
    );
    if (request == null || !mounted) return;
    try {
      await widget.controller.upsertConnector(request);
    } catch (_) {
      // Error surfaced reactively through controller.lastError.
    }
  }

  Future<void> _openSetApiKeyDialog(KeyringConnectorSummary summary) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => ExternalMcpSetApiKeyDialog(
        connectorName: summary.config.name,
        onSubmit: (key) => widget.controller.setApiKey(
          connectorId: summary.config.id,
          apiKey: key,
        ),
      ),
    );
  }

  Future<void> _openManualOAuthDialog() async {
    final ctrl = widget.controller;
    await showDialog<bool>(
      context: context,
      builder: (_) => ExternalMcpManualOAuthDialog(
        connectorName:
            ctrl.activeOAuthConnectorName ??
            ctrl.activeOAuthConnectorId ??
            'Connector',
        initialState: ctrl.activeOAuthState,
        onSubmit: ({required code, state, iss}) =>
            ctrl.completeManualOAuthCallback(
              code: code,
              state: state,
              iss: iss,
            ),
      ),
    );
  }

  Future<void> _confirmAndDelete(KeyringConnectorSummary summary) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ExternalMcpDeleteConnectorDialog(
        connectorName: summary.config.name,
        connectorId: summary.config.id,
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.controller.deleteConnector(summary.config.id);
    } catch (_) {
      // Error surfaced reactively through controller.lastError.
    }
  }

  Future<void> _safeRun(Future<Object?> Function() action) async {
    try {
      await action();
    } catch (_) {
      // Error surfaced reactively through controller.lastError.
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = context.colors;
        final ctrl = widget.controller;
        final vault = ctrl.vaultStatus;
        final connectors = ctrl.connectors;
        final ready = ctrl.isVaultAvailable;

        return SettingsSectionCard(
          key: const ValueKey<String>('settings-external-mcp-card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.extension_outlined,
                    size: 18,
                    color: ready ? c.accentPrimary : c.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'External MCP Connectors',
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey<String>('ext-mcp-refresh-btn'),
                    tooltip: 'Refresh keyring vault',
                    visualDensity: VisualDensity.compact,
                    onPressed: ctrl.isLoading
                        ? null
                        : () => unawaited(ctrl.refresh(clearMessages: true)),
                    icon: ctrl.isLoading
                        ? SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: c.accentPrimary,
                            ),
                          )
                        : Icon(
                            Icons.refresh_rounded,
                            size: 18,
                            color: c.textSecondary,
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _VaultStatusRow(vault: vault, isLoading: ctrl.isLoading),
              const SizedBox(height: 8),
              Text(
                'Credentials stay hardware-wrapped in AndroidKeyStore and never enter chat context or app settings.',
                style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
              ),
              if (ctrl.hasActiveOAuth) ...[
                const SizedBox(height: 10),
                _ActiveOAuthBanner(
                  connectorLabel:
                      ctrl.activeOAuthConnectorName ??
                      ctrl.activeOAuthConnectorId ??
                      'Connector',
                  onManualCallback: () => unawaited(_openManualOAuthDialog()),
                  onCancel: () => ctrl.cancelOAuthPolling(),
                ),
              ],
              if (ctrl.lastError != null) ...[
                const SizedBox(height: 10),
                _FeedbackBanner(
                  key: const ValueKey<String>('ext-mcp-error-banner'),
                  message: ctrl.lastError!,
                  color: c.statusDanger,
                  onDismiss: ctrl.clearNotice,
                ),
              ] else if (ctrl.statusNotice != null) ...[
                const SizedBox(height: 10),
                _FeedbackBanner(
                  key: const ValueKey<String>('ext-mcp-notice-banner'),
                  message: ctrl.statusNotice!,
                  color: c.statusOk,
                  onDismiss: ctrl.clearNotice,
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const ValueKey<String>('ext-mcp-add-btn'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.accentPrimary,
                    side: BorderSide(
                      color: c.accentPrimary.withValues(alpha: 0.65),
                    ),
                    minimumSize: const Size.fromHeight(42),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: ready ? () => unawaited(_openAddConnectorDialog()) : null,
                  icon: const Icon(Icons.add_rounded, size: 17),
                  label: const Text('Add Connector'),
                ),
              ),
              const SizedBox(height: 12),
              if (connectors.isEmpty)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.bgElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Text(
                    ready
                        ? 'No external MCP connectors configured yet. Add an HTTPS Streamable HTTP MCP server to discover tools on demand.'
                        : 'Keyring vault unavailable on this runtime. Build with libkeyring_ffi.so on Android or tap Refresh to retry.',
                    style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
                  ),
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < connectors.length; i++) ...[
                      if (i > 0) const SizedBox(height: 10),
                      _ConnectorCard(
                        summary: connectors[i],
                        busy: ctrl.busyConnectorId == connectors[i].config.id,
                        oauthPending:
                            ctrl.activeOAuthConnectorId ==
                            connectors[i].config.id,
                        onPolicyChanged: (policy) => unawaited(
                          _safeRun(
                            () => ctrl.setPolicy(
                              connectorId: connectors[i].config.id,
                              policy: policy,
                            ),
                          ),
                        ),
                        onAuthorize: () => unawaited(
                          _safeRun(
                            () => ctrl.startOAuth(
                              connectors[i].config.id,
                              connectorName: connectors[i].config.name,
                            ),
                          ),
                        ),
                        onSetApiKey: () =>
                            unawaited(_openSetApiKeyDialog(connectors[i])),
                        onSync: () => unawaited(
                          _safeRun(
                            () => ctrl.syncCatalog(connectors[i].config.id),
                          ),
                        ),
                        onRevoke: () => unawaited(
                          _safeRun(
                            () => ctrl.revokeConnector(connectors[i].config.id),
                          ),
                        ),
                        onDelete: () =>
                            unawaited(_confirmAndDelete(connectors[i])),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

final class _VaultStatusRow extends StatelessWidget {
  const _VaultStatusRow({required this.vault, required this.isLoading});

  final KeyringVaultStatus? vault;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (vault == null) {
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          _StatusPill(
            key: const ValueKey<String>('ext-mcp-vault-badge'),
            label: isLoading ? 'Checking vault…' : 'vault_unavailable',
            color: isLoading ? c.accentPrimary : c.accentSecondary,
            showDot: true,
          ),
        ],
      );
    }
    final isStrongBox =
        vault!.securityLevel == KeyringSecurityLevel.androidStrongbox;
    final tierColor = isStrongBox ? c.statusOk : c.accentPrimary;
    final count = vault!.connectorCount;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        _StatusPill(
          key: const ValueKey<String>('ext-mcp-vault-badge'),
          label: vault!.securityLevel.wireValue,
          color: tierColor,
          showDot: true,
        ),
        _StatusPill(label: vault!.backendId, color: c.textSecondary),
        _StatusPill(
          label: '$count ${count == 1 ? 'connector' : 'connectors'}',
          color: c.accentPrimary,
        ),
      ],
    );
  }
}

final class _ActiveOAuthBanner extends StatelessWidget {
  const _ActiveOAuthBanner({
    required this.connectorLabel,
    required this.onManualCallback,
    required this.onCancel,
  });

  final String connectorLabel;
  final VoidCallback onManualCallback;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: const ValueKey<String>('ext-mcp-oauth-pending-banner'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.bgAccentSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.accentPrimary.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: c.accentPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Waiting for OAuth callback for "$connectorLabel"…',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                key: const ValueKey<String>('ext-mcp-manual-oauth-btn'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: c.accentPrimary,
                  side: BorderSide(
                    color: c.accentPrimary.withValues(alpha: 0.6),
                  ),
                ),
                onPressed: onManualCallback,
                child: const Text('Manual Callback'),
              ),
              TextButton(
                key: const ValueKey<String>('ext-mcp-cancel-oauth-btn'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: onCancel,
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _FeedbackBanner extends StatelessWidget {
  const _FeedbackBanner({
    super.key,
    required this.message,
    required this.color,
    required this.onDismiss,
  });

  final String message;
  final Color color;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          StatusDot(color: color, size: 6),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: PolyglotTypography.uiLabel(color, size: 11.5),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
            icon: Icon(Icons.close_rounded, size: 15, color: color),
          ),
        ],
      ),
    );
  }
}

final class _ConnectorCard extends StatelessWidget {
  const _ConnectorCard({
    required this.summary,
    required this.busy,
    required this.oauthPending,
    required this.onPolicyChanged,
    required this.onAuthorize,
    required this.onSetApiKey,
    required this.onSync,
    required this.onRevoke,
    required this.onDelete,
  });

  final KeyringConnectorSummary summary;
  final bool busy;
  final bool oauthPending;
  final ValueChanged<KeyringPermissionPolicy> onPolicyChanged;
  final VoidCallback onAuthorize;
  final VoidCallback onSetApiKey;
  final VoidCallback onSync;
  final VoidCallback onRevoke;
  final VoidCallback onDelete;

  static (String, Color) _authBadge(BuildContext context, KeyringAuthStatus s) {
    final c = context.colors;
    return switch (s) {
      KeyringAuthStatus.authorized => ('Authorized', c.statusOk),
      KeyringAuthStatus.refreshable => ('Refreshable', c.accentPrimary),
      KeyringAuthStatus.needsReauth => ('Needs Reauth', c.accentSecondary),
      KeyringAuthStatus.unauthenticated => ('Unauthenticated', c.textMuted),
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final cfg = summary.config;
    final (authLabel, authColor) = _authBadge(context, summary.authStatus);
    final authModeLabel = cfg.authMode == KeyringAuthMode.oauth21
        ? 'OAuth 2.1'
        : 'API Key';
    final toolsCount = summary.cachedToolCount;

    return Container(
      key: ValueKey<String>('ext-mcp-connector-${cfg.id}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.bgElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                cfg.name,
                style: PolyglotTypography.uiLabel(
                  c.textPrimary,
                  size: 13.5,
                  weight: FontWeight.w600,
                ),
              ),
              _StatusPill(
                label: authLabel,
                color: authColor,
                showDot: true,
              ),
              _StatusPill(label: authModeLabel, color: c.textSecondary),
              _StatusPill(
                label: '$toolsCount ${toolsCount == 1 ? 'tool' : 'tools'}',
                color: c.textMuted,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            cfg.endpointUrl,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(c.textMuted, size: 11),
          ),
          const SizedBox(height: 10),
          AerospaceSegmentedControl<KeyringPermissionPolicy>(
            key: ValueKey<String>('ext-mcp-policy-${cfg.id}'),
            selected: cfg.policy,
            options: const [
              (
                value: KeyringPermissionPolicy.standard,
                label: 'Standard',
                icon: Icons.verified_user_outlined,
              ),
              (
                value: KeyringPermissionPolicy.readOnly,
                label: 'Read Only',
                icon: Icons.lock_outline_rounded,
              ),
            ],
            onChanged: busy
                ? (_) {}
                : (next) {
                    if (next != cfg.policy) onPolicyChanged(next);
                  },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (cfg.authMode == KeyringAuthMode.oauth21)
                FilledButton.icon(
                  key: ValueKey<String>('ext-mcp-auth-${cfg.id}'),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accentPrimary,
                    foregroundColor: c.accentOnPrimary,
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(44, 38),
                  ),
                  onPressed: (busy || oauthPending) ? null : onAuthorize,
                  icon: const Icon(Icons.open_in_browser_rounded, size: 15),
                  label: Text(oauthPending ? 'Authorizing…' : 'Authorize'),
                )
              else
                FilledButton.icon(
                  key: ValueKey<String>('ext-mcp-apikey-${cfg.id}'),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accentPrimary,
                    foregroundColor: c.accentOnPrimary,
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(44, 38),
                  ),
                  onPressed: busy ? null : onSetApiKey,
                  icon: const Icon(Icons.key_rounded, size: 15),
                  label: const Text('Set API Key'),
                ),
              OutlinedButton.icon(
                key: ValueKey<String>('ext-mcp-sync-${cfg.id}'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textPrimary,
                  side: BorderSide(color: c.borderStrong),
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(44, 38),
                ),
                onPressed: busy ? null : onSync,
                icon: const Icon(Icons.sync_rounded, size: 15),
                label: const Text('Sync'),
              ),
              OutlinedButton.icon(
                key: ValueKey<String>('ext-mcp-revoke-${cfg.id}'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textSecondary,
                  side: BorderSide(color: c.borderSubtle),
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(44, 38),
                ),
                onPressed: busy ? null : onRevoke,
                icon: const Icon(Icons.link_off_rounded, size: 15),
                label: const Text('Revoke'),
              ),
              OutlinedButton.icon(
                key: ValueKey<String>('ext-mcp-delete-${cfg.id}'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.statusDanger,
                  side: BorderSide(
                    color: c.statusDanger.withValues(alpha: 0.55),
                  ),
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(44, 38),
                ),
                onPressed: busy ? null : onDelete,
                icon: const Icon(Icons.delete_outline_rounded, size: 15),
                label: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _StatusPill extends StatelessWidget {
  const _StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.showDot = false,
  });

  final String label;
  final Color color;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.36)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            StatusDot(color: color, size: 5.5),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: PolyglotTypography.monoBadge(color, size: 10),
          ),
        ],
      ),
    );
  }
}
