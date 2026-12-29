import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_runtime_installer.dart';
import '../../state/pda_controller.dart';
import '../widgets/aerospace_controls.dart';

/// Opens the quick API key editor dialog for a catalog ACP agent and persists
/// the updated environment entry to [PdaController].
Future<void> showCatalogApiKeyDialog(
  BuildContext context, {
  required PdaController controller,
  required LocalAgentCatalogItem item,
  required ValueChanged<String> onStatusMessage,
  required ValueChanged<String> onErrorMessage,
}) async {
  final existing = controller.localSavedProviders
      .where((cfg) => cfg.id == item.id)
      .firstOrNull;
  final keyController = TextEditingController(
    text: existing?.env[item.apiKeyEnv] ?? '',
  );
  final saved = await showDialog<String>(
    context: context,
    builder: (dialogContext) {
      final c = dialogContext.colors;
      return AlertDialog(
        backgroundColor: c.bgElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.borderSubtle),
        ),
        title: Text(
          '${item.name} API Key',
          style: PolyglotTypography.uiLabel(
            c.textPrimary,
            size: 15,
            weight: FontWeight.w600,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.apiKeyEnv,
              style: PolyglotTypography.monoBadge(c.accentPrimary, size: 11),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ValueKey<String>('apikey-input-${item.id}'),
              controller: keyController,
              autocorrect: false,
              obscureText: true,
              style: PolyglotTypography.mono(c.textPrimary, size: 12.5),
              decoration: InputDecoration(
                hintText: 'Leave empty to clear',
                hintStyle: PolyglotTypography.body(c.textMuted, size: 12.5),
                filled: true,
                fillColor: c.bgSubtle,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: ValueKey<String>('apikey-save-${item.id}'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(keyController.text.trim()),
            child: const Text('Save'),
          ),
        ],
      );
    },
  );
  keyController.dispose();
  if (saved == null) return;

  final mergedEnv = <String, String>{...item.defaultEnv, ...?existing?.env};
  if (saved.isEmpty) {
    mergedEnv.remove(item.apiKeyEnv);
  } else {
    mergedEnv[item.apiKeyEnv] = saved;
  }
  try {
    await controller.upsertLocalProvider(
      id: existing?.id ?? item.id,
      name: existing?.name ?? item.name,
      providerKind: existing?.providerKind ?? item.providerKind,
      command: existing?.command ?? item.binName,
      args: existing?.args ?? item.args,
      env: mergedEnv,
      fallbackSearchPaths: existing?.fallbackSearchPaths ?? const <String>[],
    );
    onStatusMessage(
      saved.isEmpty
          ? 'Cleared ${item.apiKeyEnv} for ${item.name}.'
          : 'Saved ${item.apiKeyEnv} for ${item.name}.',
    );
  } catch (err) {
    onErrorMessage('Failed to save API key: $err');
  }
}

/// Aerospace Sandbox Runtime card with status pills (`node`, `npm`, `busybox`,
/// `tls certs`), one-tap archive download, expandable mirror URL field, and
/// streaming progress indicator.
final class LocalSandboxRuntimeCard extends StatefulWidget {
  const LocalSandboxRuntimeCard({
    super.key,
    required this.controller,
    required this.onStatusMessage,
    required this.onErrorMessage,
  });

  final PdaController controller;
  final ValueChanged<String> onStatusMessage;
  final ValueChanged<String> onErrorMessage;

  @override
  State<LocalSandboxRuntimeCard> createState() =>
      _LocalSandboxRuntimeCardState();
}

final class _LocalSandboxRuntimeCardState
    extends State<LocalSandboxRuntimeCard> {
  late final TextEditingController _urlController;
  bool _showMirrorField = false;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: kDefaultAndroidRuntimeUrl);
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _handleDownloadRuntime() async {
    final url = _urlController.text.trim();
    try {
      final status = await widget.controller.localRuntimeInstaller
          .downloadAndInstallRuntime(url: url.isEmpty ? null : url);
      if (!mounted) return;
      widget.onStatusMessage(
        status.hasNode && status.hasNpm
            ? 'Sandbox Runtime installed (node & npm ready).'
            : 'Sandbox Runtime extracted.',
      );
    } catch (err) {
      if (!mounted) return;
      widget.onErrorMessage('Runtime install failed: $err');
    }
  }

  static String _formatBytes(int received, int? total) {
    final recvMb = (received / (1024 * 1024)).toStringAsFixed(1);
    if (total != null && total > 0) {
      final totalMb = (total / (1024 * 1024)).toStringAsFixed(1);
      return '$recvMb / $totalMb MB';
    }
    return '$recvMb MB';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final status = widget.controller.localRuntimeStatus;
    final progress = widget.controller.localRuntimeInstaller.progress;
    final runtimeReady = status.hasNode && status.hasNpm;

    Widget pill(String label, bool ready) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: ready ? c.statusOkSubtle : c.bgElevated,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: ready ? c.statusOk.withValues(alpha: 0.45) : c.borderSubtle,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StatusDot(
            color: ready ? c.statusOk : c.textMuted,
            size: 5.5,
            glow: false,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: PolyglotTypography.monoBadge(
              ready ? c.statusOk : c.textMuted,
              size: 10.5,
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(11),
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
              Icon(Icons.terminal_rounded, size: 14, color: c.accentPrimary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Sandbox Runtime',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  widget.controller.refreshLocalRuntimeStatus();
                  widget.controller.refreshLocalLinuxContainerStatus();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    'Inspect',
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
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              pill('node', status.hasNode),
              pill('npm', status.hasNpm),
              pill('busybox', status.hasBusybox),
              pill('tls certs', status.hasCerts),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (runtimeReady)
                OutlinedButton.icon(
                  key: const ValueKey<String>('download-runtime-button'),
                  onPressed: progress.active
                      ? null
                      : () => unawaited(_handleDownloadRuntime()),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textSecondary,
                    side: BorderSide(color: c.borderStrong),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 15),
                  label: const Text('Re-download'),
                )
              else
                FilledButton.icon(
                  key: const ValueKey<String>('download-runtime-button'),
                  onPressed: progress.active
                      ? null
                      : () => unawaited(_handleDownloadRuntime()),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accentPrimary,
                    foregroundColor: c.accentOnPrimary,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  icon: const Icon(Icons.download_rounded, size: 15),
                  label: const Text('Download Runtime'),
                ),
              OutlinedButton.icon(
                key: const ValueKey<String>('toggle-runtime-url-button'),
                onPressed: progress.active
                    ? null
                    : () => setState(() => _showMirrorField = !_showMirrorField),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textSecondary,
                  side: BorderSide(color: c.borderSubtle),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                icon: Icon(
                  _showMirrorField
                      ? Icons.expand_less_rounded
                      : Icons.link_rounded,
                  size: 14,
                ),
                label: const Text('Mirror URL'),
              ),
            ],
          ),
          if (_showMirrorField) ...[
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey<String>('runtime-mirror-url-field'),
              controller: _urlController,
              autocorrect: false,
              enabled: !progress.active,
              style: PolyglotTypography.mono(c.textPrimary, size: 11.5),
              decoration: InputDecoration(
                hintText: kDefaultAndroidRuntimeUrl,
                hintStyle: PolyglotTypography.mono(c.textMuted, size: 11),
                filled: true,
                fillColor: c.bgElevated,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: c.accentPrimary),
                ),
              ),
            ),
          ],
          if (progress.active &&
              (progress.receivedBytes > 0 ||
                  progress.taskLabel.toLowerCase().contains('runtime'))) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    progress.taskLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(c.textSecondary, size: 11),
                  ),
                ),
                if (progress.receivedBytes > 0 || progress.totalBytes != null)
                  Text(
                    _formatBytes(progress.receivedBytes, progress.totalBytes),
                    style: PolyglotTypography.monoBadge(
                      c.accentPrimary,
                      size: 10.5,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress.fraction,
                minHeight: 5,
                backgroundColor: c.bgElevated,
                color: c.accentPrimary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Renders only uninstalled catalog ACP agents under `Available to Install` so
/// installed agents never duplicate between catalog and configured provider
/// sections.
final class LocalAgentCatalogSection extends StatelessWidget {
  const LocalAgentCatalogSection({
    super.key,
    required this.controller,
    required this.availableItems,
    required this.selectedRegistry,
    required this.onRegistryChanged,
    required this.onInstallAgent,
    required this.onEditApiKey,
  });

  final PdaController controller;
  final List<LocalAgentCatalogItem> availableItems;
  final String selectedRegistry;
  final ValueChanged<String> onRegistryChanged;
  final Future<void> Function(LocalAgentCatalogItem item) onInstallAgent;
  final Future<void> Function(LocalAgentCatalogItem item) onEditApiKey;

  @override
  Widget build(BuildContext context) {
    if (availableItems.isEmpty) {
      return const SizedBox.shrink();
    }
    final c = context.colors;
    final progress = controller.localRuntimeInstaller.progress;
    final runtimeStatus = controller.localRuntimeStatus;
    final runtimeReady = runtimeStatus.hasNode && runtimeStatus.hasNpm;
    final linuxContainerReady = controller.localLinuxContainerStatus.isReady;
    final hasNativeAvailable = availableItems.any(
      (i) => i.installKind == LocalAgentInstallKind.nativeManifestTarGz,
    );
    final hasNodeAvailable = availableItems.any((i) => i.requiresNodeRuntime);
    final hasProotAvailable = availableItems.any(
      (i) => i.requiresLinuxContainer,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Available to Install',
                style: PolyglotTypography.uiLabel(
                  c.textPrimary,
                  size: 13,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            KbdBadge(label: '${availableItems.length}'),
          ],
        ),
        if (hasNodeAvailable) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AerospacePillOption(
                key: const ValueKey<String>('registry-official-pill'),
                label: 'npm Official',
                selected: selectedRegistry == kNpmOfficialRegistry,
                onTap: () => onRegistryChanged(kNpmOfficialRegistry),
              ),
              AerospacePillOption(
                key: const ValueKey<String>('registry-cn-pill'),
                label: 'npmmirror CN',
                selected: selectedRegistry == kNpmMirrorCnRegistry,
                onTap: () => onRegistryChanged(kNpmMirrorCnRegistry),
              ),
            ],
          ),
        ],
        if (!runtimeReady && hasNodeAvailable) ...[
          const SizedBox(height: 6),
          Text(
            hasNativeAvailable
                ? 'Antigravity (AGY) installs natively; Node ACP agents require Sandbox Runtime above.'
                : 'Node ACP agents require Sandbox Runtime above.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
        ],
        if (!linuxContainerReady && hasProotAvailable) ...[
          const SizedBox(height: 6),
          Text(
            'PRoot Ubuntu agents require Linux Container (Ubuntu 24.04) — install it in Linux Terminal first.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
          ),
        ],
        const SizedBox(height: 8),
        for (final item in availableItems) ...[
          _buildCatalogCard(
            c,
            item: item,
            runtimeReady: runtimeReady,
            linuxContainerReady: linuxContainerReady,
            busy: progress.active,
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildCatalogCard(
    PolyglotColors c, {
    required LocalAgentCatalogItem item,
    required bool runtimeReady,
    required bool linuxContainerReady,
    required bool busy,
  }) {
    final savedCfg = controller.localSavedProviders
        .where((cfg) => cfg.id == item.id)
        .firstOrNull;
    final hasApiKey =
        (savedCfg?.env[item.apiKeyEnv]?.trim().isNotEmpty ?? false);
    final missingNode = item.requiresNodeRuntime && !runtimeReady;
    final missingLinuxContainer =
        item.requiresLinuxContainer && !linuxContainerReady;
    final installDisabled = missingNode || missingLinuxContainer || busy;

    return Container(
      padding: const EdgeInsets.all(11),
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
              StatusDot(color: c.textMuted, size: 6, glow: false),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      item.sourceLabel,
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
            ],
          ),
          const SizedBox(height: 4),
          Text(
            item.description,
            style: PolyglotTypography.uiLabel(c.textSecondary, size: 11.5),
          ),
          if (missingLinuxContainer) ...[
            const SizedBox(height: 6),
            Text(
              key: ValueKey<String>('prereq-linux-container-${item.id}'),
              'Linux Container required — install Ubuntu 24.04 in Linux Terminal first.',
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
            ),
          ],
          const SizedBox(height: 9),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                key: ValueKey<String>('install-agent-${item.id}'),
                onPressed: installDisabled
                    ? null
                    : () => unawaited(onInstallAgent(item)),
                style: FilledButton.styleFrom(
                  backgroundColor: c.accentPrimary,
                  foregroundColor: c.accentOnPrimary,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(
                  Icons.download_for_offline_outlined,
                  size: 14,
                ),
                label: const Text('Install'),
              ),
              OutlinedButton.icon(
                key: ValueKey<String>('apikey-agent-${item.id}'),
                onPressed: busy ? null : () => unawaited(onEditApiKey(item)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textSecondary,
                  side: BorderSide(color: c.borderSubtle),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(Icons.key_rounded, size: 14),
                label: const Text('API Key'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Live scrollable monospace install/reinstall log console shared across
/// runtime downloads, catalog installs, and installed-agent reinstalls.
final class LocalInstallLogBox extends StatelessWidget {
  const LocalInstallLogBox({
    super.key,
    required this.progress,
    required this.onClear,
  });

  final LocalInstallProgress progress;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dotColor = progress.error != null
        ? c.statusDanger
        : progress.active
        ? c.accentPrimary
        : c.statusOk;
    return Container(
      key: const ValueKey<String>('local-install-log-box'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.bgCanvas,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: progress.error != null
              ? c.statusDanger.withValues(alpha: 0.55)
              : c.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StatusDot(
                color: dotColor,
                size: 6,
                pulsing: progress.active,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  progress.taskLabel.isNotEmpty
                      ? progress.taskLabel
                      : 'Install log',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    c.textPrimary,
                    size: 10.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              if (!progress.active)
                InkWell(
                  onTap: onClear,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      'Clear',
                      style: PolyglotTypography.monoBadge(
                        c.textMuted,
                        size: 10,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (progress.active &&
              (progress.receivedBytes > 0 || progress.totalBytes != null)) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: progress.fraction,
                      minHeight: 5,
                      backgroundColor: c.bgElevated,
                      color: c.accentPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${(progress.receivedBytes / (1024 * 1024)).toStringAsFixed(1)}'
                  '${progress.totalBytes != null && progress.totalBytes! > 0 ? ' / ${(progress.totalBytes! / (1024 * 1024)).toStringAsFixed(1)}' : ''} MB',
                  style: PolyglotTypography.monoBadge(
                    c.accentPrimary,
                    size: 10,
                  ),
                ),
              ],
            ),
          ],
          if (progress.logLines.isNotEmpty) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 130),
              child: SingleChildScrollView(
                reverse: true,
                child: SelectableText(
                  progress.logLines.join('\n'),
                  style: PolyglotTypography.mono(c.textSecondary, size: 10.5),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
