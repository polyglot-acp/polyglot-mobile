import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/local_runtime_installer.dart';
import '../../state/pda_controller.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import 'local_installed_agent_card.dart';
import 'local_runtime_section.dart';

part 'local_providers_sheet_forms.dart';

/// Opens the Aerospace modal bottom sheet for inspecting on-device runtime
/// readiness and managing local ACP providers on `This Phone (Local)`.
void showLocalProvidersSheet(BuildContext context, PdaController controller) {
  unawaited(
    showAerospaceSheet<void>(
      context: context,
      builder: (_) => LocalProvidersSheet(controller: controller),
    ),
  );
}

/// Modal sheet body for viewing, probing, signing into, adding, and removing
/// local ACP providers on `This Phone (Local)`.
final class LocalProvidersSheet extends StatefulWidget {
  const LocalProvidersSheet({super.key, required this.controller});

  final PdaController controller;

  @override
  State<LocalProvidersSheet> createState() => _LocalProvidersSheetState();
}

final class _LocalProvidersSheetState extends State<LocalProvidersSheet> {
  static final RegExp _urlPattern = RegExp(r'https?://[^\s<>")]+');
  static final RegExp _deviceCodePattern = RegExp(
    r'\b[A-Z0-9]{4}-[A-Z0-9]{4}\b',
  );

  final TextEditingController _idController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _commandController = TextEditingController();
  final TextEditingController _argsController = TextEditingController();
  final TextEditingController _envController = TextEditingController();
  final TextEditingController _authCodeController = TextEditingController();

  StreamSubscription<({String providerId, String line})>? _authStderrSub;
  StreamSubscription<String>? _openUrlSub;

  String _selectedPreset = 'node';
  String _selectedRegistry = kNpmOfficialRegistry;
  bool _showAddForm = false;
  bool _saving = false;
  String? _probingProviderId;
  String? _authingProviderId;
  String? _lastAutoOpenedUrl;
  String? _statusMessage;
  String? _errorMessage;

  final Map<String, List<String>> _discoveredAuthMethods =
      <String, List<String>>{};
  final List<String> _authStderrBuffer = <String>[];

  @override
  void initState() {
    super.initState();
    _authStderrSub = widget.controller.localAuthStderrLines.listen((event) {
      if (!mounted) return;
      if (_authingProviderId != null &&
          event.providerId.isNotEmpty &&
          event.providerId != _authingProviderId) {
        return;
      }
      setState(() {
        _authStderrBuffer.add(event.line);
        if (_authStderrBuffer.length > 40) {
          _authStderrBuffer.removeRange(0, _authStderrBuffer.length - 40);
        }
      });
    });
    _openUrlSub = widget.controller.localOpenUrlRequests.listen((url) {
      if (!mounted) return;
      if (!_authStderrBuffer.contains(url)) {
        setState(() {
          _authStderrBuffer.add(url);
          if (_authStderrBuffer.length > 40) {
            _authStderrBuffer.removeRange(0, _authStderrBuffer.length - 40);
          }
        });
      }
      if (_lastAutoOpenedUrl != url) {
        _lastAutoOpenedUrl = url;
        unawaited(_openBrowserUrl(url));
      }
    });
    _applyPreset('node', notify: false);
    _showAddForm = false;
  }

  @override
  void dispose() {
    unawaited(_authStderrSub?.cancel());
    unawaited(_openUrlSub?.cancel());
    if (_authingProviderId != null) {
      unawaited(_stopKeepAlive());
    }
    _idController.dispose();
    _nameController.dispose();
    _commandController.dispose();
    _argsController.dispose();
    _envController.dispose();
    _authCodeController.dispose();
    super.dispose();
  }

  void _applyPreset(String preset, {bool notify = true}) {
    void update() {
      _selectedPreset = preset;
      if (preset == 'node') {
        _idController.text = 'local-node-acp';
        _nameController.text = 'Local Node ACP';
        _commandController.text = 'node';
        _argsController.text = '';
      } else {
        _idController.text = 'custom-acp';
        _nameController.text = 'Custom CLI';
        _commandController.text = '';
        _argsController.text = '';
      }
      _envController.text = '';
      _errorMessage = null;
    }

    if (notify) {
      setState(update);
    } else {
      update();
    }
  }

  void _populateForEdit(LocalProviderConfig cfg) {
    setState(() {
      _showAddForm = true;
      _selectedPreset = 'custom';
      _idController.text = cfg.id;
      _nameController.text = cfg.name;
      _commandController.text = cfg.command;
      _argsController.text = cfg.args.join(' ');
      _envController.text = cfg.env.entries
          .map((e) => '${e.key}=${e.value}')
          .join('\n');
      _errorMessage = null;
    });
  }

  static List<String> _parseArgs(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const <String>[];
    return trimmed
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
  }

  static Map<String, String> _parseEnvLines(String raw) {
    final env = <String, String>{};
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      final key = trimmed.substring(0, eq).trim();
      final value = trimmed.substring(eq + 1).trim();
      if (key.isNotEmpty) {
        env[key] = value;
      }
    }
    return env;
  }

  Future<void> _handleSaveProvider() async {
    final id = _idController.text.trim();
    final name = _nameController.text.trim();
    final command = _commandController.text.trim();
    if (id.isEmpty || command.isEmpty) {
      setState(() {
        _errorMessage = 'Provider ID and Command are required.';
      });
      return;
    }
    setState(() {
      _saving = true;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final existing = widget.controller.localSavedProviders
          .where((cfg) => cfg.id == id)
          .firstOrNull;
      await widget.controller.upsertLocalProvider(
        id: id,
        name: name.isNotEmpty ? name : id,
        providerKind: existing?.providerKind ?? 'custom',
        command: command,
        args: _parseArgs(_argsController.text),
        env: _parseEnvLines(_envController.text),
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _showAddForm = false;
        _statusMessage = 'Saved provider "$id".';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _errorMessage = err.toString();
      });
    }
  }

  Future<void> _handleProbe(String providerId) async {
    setState(() {
      _probingProviderId = providerId;
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      final ack = await widget.controller.probeLocalProvider(providerId);
      final methods = <String>[];
      final rawMethods = ack['authMethods'];
      if (rawMethods is List) {
        for (final item in rawMethods) {
          if (item is Map && item['id'] is String) {
            final mid = (item['id']! as String).trim();
            if (mid.isNotEmpty) methods.add(mid);
          } else if (item is String && item.trim().isNotEmpty) {
            methods.add(item.trim());
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _probingProviderId = null;
        if (methods.isNotEmpty) {
          _discoveredAuthMethods[providerId] = methods;
        }
        _statusMessage = methods.isNotEmpty
            ? 'Probe OK for "$providerId" (${methods.length} auth method${methods.length == 1 ? '' : 's'}).'
            : 'Probe OK for "$providerId".';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _probingProviderId = null;
        _errorMessage = 'Probe failed: $err';
      });
    }
  }

  static const MethodChannel _browserChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );

  Future<void> _openBrowserUrl(String url) async {
    try {
      await _browserChannel.invokeMethod<bool>('openUrl', <String, Object?>{
        'url': url,
      });
    } catch (err) {
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      setState(() {
        _statusMessage =
            'Could not launch browser ($err); copied OAuth URL to clipboard.';
      });
    }
  }

  Future<void> _startKeepAlive(String reason) async {
    try {
      await _browserChannel.invokeMethod<bool>(
        'startKeepAlive',
        <String, Object?>{'reason': reason},
      );
    } catch (_) {
      // Best-effort on Android; ignored on desktop/tests.
    }
  }

  Future<void> _stopKeepAlive() async {
    try {
      await _browserChannel.invokeMethod<bool>('stopKeepAlive');
    } catch (_) {
      // Best-effort on Android; ignored on desktop/tests.
    }
  }

  Future<void> _handleSignIn(String providerId) async {
    final methods = _discoveredAuthMethods[providerId];
    final catalogMatch = kLocalAgentCatalog
        .where((item) => item.id == providerId)
        .firstOrNull;
    final methodId = (methods != null && methods.isNotEmpty)
        ? methods.first
        : (catalogMatch?.defaultAuthMethodId ?? 'oauth');
    setState(() {
      _authingProviderId = providerId;
      _lastAutoOpenedUrl = null;
      _authCodeController.clear();
      _authStderrBuffer.clear();
      _errorMessage = null;
      _statusMessage = 'Signing in to "$providerId" ($methodId)…';
    });
    await _startKeepAlive('Signing in to $providerId in browser');
    try {
      await widget.controller.authenticateLocalProvider(
        providerId: providerId,
        methodId: methodId,
      );
      if (!mounted) return;
      setState(() {
        _authingProviderId = null;
        _statusMessage = 'Signed in to "$providerId".';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _authingProviderId = null;
        _statusMessage = null;
        _errorMessage = 'Sign-in failed: $err';
      });
    } finally {
      await _stopKeepAlive();
    }
  }

  Future<void> _handleCancelAuth(String providerId) async {
    try {
      await widget.controller.cancelLocalProviderAuth(providerId);
    } catch (_) {
      // Best-effort cancel.
    }
  }

  Future<void> _handleSubmitAuthCode(
    String providerId, {
    String? overrideCode,
  }) async {
    final code = (overrideCode ?? _authCodeController.text).trim();
    if (code.isEmpty) return;
    final ok = await widget.controller.submitLocalProviderAuthInput(
      providerId,
      code,
    );
    if (!mounted) return;
    if (ok) {
      _authCodeController.clear();
      setState(() {
        _statusMessage = 'Submitted authorization code to "$providerId"…';
      });
    } else {
      setState(() {
        _errorMessage = 'Could not submit code; sign-in process is not waiting.';
      });
    }
  }

  Future<void> _handlePasteAndSubmitAuthCode(String providerId) async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = clip?.text?.trim() ?? '';
    if (!mounted) return;
    if (pasted.isEmpty) {
      setState(() {
        _errorMessage = 'Clipboard is empty. Copy the code from Chrome first.';
      });
      return;
    }
    _authCodeController.text = pasted;
    await _handleSubmitAuthCode(providerId, overrideCode: pasted);
  }

  Future<void> _handleRemove(String providerId) async {
    setState(() {
      _errorMessage = null;
      _statusMessage = null;
    });
    try {
      await widget.controller.removeLocalProvider(providerId);
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Removed provider "$providerId".';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Remove failed: $err';
      });
    }
  }

  Future<void> _handleInstallCatalogAgent(LocalAgentCatalogItem item) async {
    try {
      await widget.controller.localRuntimeInstaller.installCatalogAgent(
        item,
        npmRegistry: _selectedRegistry,
      );
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Installed ${item.name}.';
        _errorMessage = null;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Install ${item.name} failed: $err';
        _statusMessage = null;
      });
    }
  }

  Future<void> _handleEditCatalogApiKey(LocalAgentCatalogItem item) =>
      showCatalogApiKeyDialog(
        context,
        controller: widget.controller,
        item: item,
        onStatusMessage: (msg) {
          if (!mounted) return;
          setState(() {
            _statusMessage = msg;
            _errorMessage = null;
          });
        },
        onErrorMessage: (msg) {
          if (!mounted) return;
          setState(() {
            _errorMessage = msg;
            _statusMessage = null;
          });
        },
      );

  Future<void> _copyText(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    setState(() {
      _statusMessage = 'Copied $label to clipboard.';
    });
  }

  InputDecoration _fieldDecoration(PolyglotColors colors, {String? hint}) =>
      InputDecoration(
        hintText: hint,
        hintStyle: PolyglotTypography.body(colors.textMuted, size: 13),
        filled: true,
        fillColor: colors.bgSubtle,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 11,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: colors.accentPrimary),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final c = context.colors;
    final ctrl = widget.controller;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final agents = ctrl.localNode?.agents ?? const <HubRemoteAgent>[];
    final installer = ctrl.localRuntimeInstaller;
    final progress = installer.progress;
    final runtimeStatus = ctrl.localRuntimeStatus;
    final runtimeReady = runtimeStatus.hasNode && runtimeStatus.hasNpm;
    final savedById = <String, LocalProviderConfig>{
      for (final cfg in ctrl.localSavedProviders) cfg.id: cfg,
    };
    final catalogById = <String, LocalAgentCatalogItem>{
      for (final item in kLocalAgentCatalog) item.id: item,
    };
    final agentById = <String, HubRemoteAgent>{
      for (final a in agents) a.id: a,
    };

    final installedIds = <String>[];
    final installedSet = <String>{};
    void addInstalled(String id) {
      if (installedSet.add(id)) installedIds.add(id);
    }

    for (final a in agents) {
      final catalog = catalogById[a.id];
      if (catalog == null ||
          a.installed ||
          savedById.containsKey(a.id) ||
          installer.isCatalogAgentInstalled(catalog)) {
        addInstalled(a.id);
      }
    }
    for (final cfg in ctrl.localSavedProviders) {
      addInstalled(cfg.id);
    }
    for (final item in kLocalAgentCatalog) {
      if (installer.isCatalogAgentInstalled(item)) {
        addInstalled(item.id);
      }
    }
    final availableCatalogItems = kLocalAgentCatalog
        .where((item) => !installedSet.contains(item.id))
        .toList(growable: false);

    final extractedUrls = <String>{};
    final extractedCodes = <String>{};
    for (final line in _authStderrBuffer) {
      for (final m in _urlPattern.allMatches(line)) {
        final u = m.group(0);
        if (u != null) extractedUrls.add(u);
      }
      for (final m in _deviceCodePattern.allMatches(line)) {
        final code = m.group(0);
        if (code != null) extractedCodes.add(code);
      }
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(18, 10, 18, 22 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AerospaceSheetHandle(),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Local Providers',
                          style: PolyglotTypography.displayTitle(c.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'On-device ACP agents for $kLocalPhoneNodeName',
                          style: PolyglotTypography.uiLabel(
                            c.textMuted,
                            size: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    key: const ValueKey<String>('toggle-add-provider-button'),
                    onPressed: () {
                      setState(() {
                        _showAddForm = !_showAddForm;
                        _errorMessage = null;
                      });
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.accentPrimary,
                      side: BorderSide(
                        color: c.accentPrimary.withValues(alpha: 0.55),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    icon: Icon(
                      _showAddForm ? Icons.close_rounded : Icons.add_rounded,
                      size: 15,
                    ),
                    label: Text(_showAddForm ? 'Close' : 'Add'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_statusMessage != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: c.statusOkSubtle,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: c.statusOk.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    _statusMessage!,
                    style: PolyglotTypography.uiLabel(c.statusOk, size: 12),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (_errorMessage != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: c.statusDanger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: c.statusDanger.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Text(
                    _errorMessage!,
                    style: PolyglotTypography.uiLabel(c.statusDanger, size: 12),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (_showAddForm) ...[
                _buildAddProviderForm(c),
                const SizedBox(height: 14),
              ],
              LocalSandboxRuntimeCard(
                controller: ctrl,
                onStatusMessage: (msg) => setState(() {
                  _statusMessage = msg;
                  _errorMessage = null;
                }),
                onErrorMessage: (msg) => setState(() {
                  _errorMessage = msg;
                  _statusMessage = null;
                }),
              ),
              if (_authingProviderId != null ||
                  _authStderrBuffer.isNotEmpty) ...[
                const SizedBox(height: 12),
                _buildAuthConsole(
                  c,
                  extractedUrls: extractedUrls.toList(growable: false),
                  extractedCodes: extractedCodes.toList(growable: false),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Installed Agents',
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (installedIds.isNotEmpty)
                    KbdBadge(label: '${installedIds.length}', highlight: true),
                ],
              ),
              const SizedBox(height: 8),
              if (installedIds.isEmpty)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.bgSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Text(
                    'No local ACP providers installed yet. Install one below or tap Add to configure a custom CLI.',
                    style: PolyglotTypography.uiLabel(c.textMuted, size: 12),
                  ),
                )
              else
                for (final id in installedIds) ...[
                  LocalInstalledAgentCard(
                    id: id,
                    agent: agentById[id],
                    saved: savedById[id],
                    catalog: catalogById[id],
                    runtimeReady: runtimeReady,
                    installBusy: progress.active,
                    isProbing: _probingProviderId == id,
                    isAuthing: _authingProviderId == id,
                    onProbe: () => unawaited(_handleProbe(id)),
                    onSignIn: () => unawaited(_handleSignIn(id)),
                    onEditApiKey: catalogById[id] == null
                        ? null
                        : () => unawaited(
                            _handleEditCatalogApiKey(catalogById[id]!),
                          ),
                    onReinstall: catalogById[id] == null
                        ? null
                        : () => unawaited(
                            _handleInstallCatalogAgent(catalogById[id]!),
                          ),
                    onEdit: savedById[id] == null
                        ? null
                        : () => _populateForEdit(savedById[id]!),
                    onRemove: () => unawaited(_handleRemove(id)),
                  ),
                  const SizedBox(height: 10),
                ],
              if (availableCatalogItems.isNotEmpty) ...[
                Divider(height: 22, color: c.borderSubtle),
                LocalAgentCatalogSection(
                  controller: ctrl,
                  availableItems: availableCatalogItems,
                  selectedRegistry: _selectedRegistry,
                  onRegistryChanged: (reg) =>
                      setState(() => _selectedRegistry = reg),
                  onInstallAgent: _handleInstallCatalogAgent,
                  onEditApiKey: _handleEditCatalogApiKey,
                ),
              ],
              if (progress.active ||
                  progress.logLines.isNotEmpty ||
                  progress.error != null) ...[
                const SizedBox(height: 8),
                LocalInstallLogBox(
                  progress: progress,
                  onClear: () => installer.clearProgress(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

}
