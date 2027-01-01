import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_external_mcp_controller.dart';

/// Dedicated obscured modal dialog for submitting a static API key directly to
/// the `polyglot-keyring` Control Plane.
///
/// Clears its [TextEditingController] immediately on submit, cancel, and
/// `dispose()` so plaintext keys are never retained in UI memory.
final class ExternalMcpSetApiKeyDialog extends StatefulWidget {
  const ExternalMcpSetApiKeyDialog({
    super.key,
    required this.connectorName,
    required this.onSubmit,
  });

  final String connectorName;
  final Future<KeyringConnectorSummary> Function(String apiKey) onSubmit;

  @override
  State<ExternalMcpSetApiKeyDialog> createState() =>
      _ExternalMcpSetApiKeyDialogState();
}

final class _ExternalMcpSetApiKeyDialogState
    extends State<ExternalMcpSetApiKeyDialog> {
  final TextEditingController _apiKeyController = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _apiKeyController.clear();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final key = _apiKeyController.text.trim();
    if (key.isEmpty) {
      setState(() => _error = 'API key must not be empty.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSubmit(key);
      if (!mounted) return;
      _apiKeyController.clear();
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = PdaExternalMcpController.formatSafeError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      key: const ValueKey<String>('external-mcp-api-key-dialog'),
      backgroundColor: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.borderStrong),
      ),
      title: Text(
        'Set API Key · ${widget.connectorName}',
        style: PolyglotTypography.uiLabel(
          c.textPrimary,
          size: 15,
          weight: FontWeight.w600,
        ),
      ),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Encrypted directly under AndroidKeyStore inside the local keyring vault. Never stored in app settings.',
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
            ),
            const SizedBox(height: 12),
            _DialogField(
              fieldKey: const ValueKey<String>('ext-mcp-api-key-input'),
              controller: _apiKeyController,
              label: 'API Key',
              hint: 'Paste API key or personal access token',
              mono: true,
              obscureText: true,
              onSubmitted: (_) => unawaited(_save()),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: PolyglotTypography.uiLabel(c.statusDanger, size: 11.5),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving
              ? null
              : () {
                  _apiKeyController.clear();
                  Navigator.of(context).pop(false);
                },
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('ext-mcp-api-key-save-btn'),
          style: FilledButton.styleFrom(
            backgroundColor: c.accentPrimary,
            foregroundColor: c.accentOnPrimary,
          ),
          onPressed: _saving ? null : () => unawaited(_save()),
          child: Text(_saving ? 'Saving…' : 'Save Key'),
        ),
      ],
    );
  }
}

/// Fallback dialog for manually submitting an OAuth 2.1 callback URL or
/// `code` / `state` / `iss` tuple when automatic loopback redirect is blocked.
final class ExternalMcpManualOAuthDialog extends StatefulWidget {
  const ExternalMcpManualOAuthDialog({
    super.key,
    required this.connectorName,
    this.initialState,
    required this.onSubmit,
  });

  final String connectorName;
  final String? initialState;
  final Future<KeyringConnectorSummary> Function({
    required String code,
    String? state,
    String? iss,
  })
  onSubmit;

  @override
  State<ExternalMcpManualOAuthDialog> createState() =>
      _ExternalMcpManualOAuthDialogState();
}

final class _ExternalMcpManualOAuthDialogState
    extends State<ExternalMcpManualOAuthDialog> {
  final TextEditingController _codeOrUrlController = TextEditingController();
  late final TextEditingController _stateController;
  final TextEditingController _issController = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _stateController = TextEditingController(text: widget.initialState ?? '');
  }

  @override
  void dispose() {
    _codeOrUrlController.clear();
    _codeOrUrlController.dispose();
    _stateController.clear();
    _stateController.dispose();
    _issController.clear();
    _issController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final parsed = PdaExternalMcpController.parseManualOAuthInput(
      _codeOrUrlController.text,
      fallbackState: _stateController.text.trim(),
    );
    if (parsed == null || parsed.code.isEmpty) {
      setState(
        () => _error = 'Paste the full callback URL or enter the OAuth code.',
      );
      return;
    }
    final state = (parsed.state?.trim().isNotEmpty == true)
        ? parsed.state!.trim()
        : _stateController.text.trim();
    if (state.isEmpty) {
      setState(() => _error = 'OAuth state is required.');
      return;
    }
    final iss = (parsed.iss?.trim().isNotEmpty == true)
        ? parsed.iss!.trim()
        : (_issController.text.trim().isNotEmpty
              ? _issController.text.trim()
              : null);

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onSubmit(code: parsed.code, state: state, iss: iss);
      if (!mounted) return;
      _codeOrUrlController.clear();
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = PdaExternalMcpController.formatSafeError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      key: const ValueKey<String>('external-mcp-manual-oauth-dialog'),
      backgroundColor: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.borderStrong),
      ),
      title: Text(
        'Manual OAuth Callback · ${widget.connectorName}',
        style: PolyglotTypography.uiLabel(
          c.textPrimary,
          size: 14.5,
          weight: FontWeight.w600,
        ),
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Paste the redirected callback URL (http://127.0.0.1:.../callback?code=...&state=...) or enter the authorization code directly.',
                style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
              ),
              const SizedBox(height: 12),
              _DialogField(
                fieldKey: const ValueKey<String>('ext-mcp-manual-oauth-code'),
                controller: _codeOrUrlController,
                label: 'Callback URL or Code',
                hint: 'Paste callback URL or code',
                mono: true,
              ),
              const SizedBox(height: 10),
              _DialogField(
                fieldKey: const ValueKey<String>('ext-mcp-manual-oauth-state'),
                controller: _stateController,
                label: 'State',
                hint: 'OAuth state parameter',
                mono: true,
              ),
              const SizedBox(height: 10),
              _DialogField(
                fieldKey: const ValueKey<String>('ext-mcp-manual-oauth-iss'),
                controller: _issController,
                label: 'Issuer (iss, optional)',
                hint: 'https://auth.example.com',
                mono: true,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: PolyglotTypography.uiLabel(c.statusDanger, size: 11.5),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('ext-mcp-manual-oauth-submit-btn'),
          style: FilledButton.styleFrom(
            backgroundColor: c.accentPrimary,
            foregroundColor: c.accentOnPrimary,
          ),
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: Text(_submitting ? 'Completing…' : 'Complete'),
        ),
      ],
    );
  }
}

/// Two-step confirmation dialog shown before revoking and deleting a connector.
final class ExternalMcpDeleteConnectorDialog extends StatelessWidget {
  const ExternalMcpDeleteConnectorDialog({
    super.key,
    required this.connectorName,
    required this.connectorId,
  });

  final String connectorName;
  final String connectorId;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      key: const ValueKey<String>('external-mcp-delete-dialog'),
      backgroundColor: c.bgElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.borderStrong),
      ),
      title: Text(
        'Delete "$connectorName"?',
        style: PolyglotTypography.uiLabel(
          c.textPrimary,
          size: 15,
          weight: FontWeight.w600,
        ),
      ),
      content: Text(
        'Polyglot will attempt RFC 7009 remote token revocation, destroy local encrypted credentials, and remove connector "$connectorId" and its cached tool catalog.',
        style: PolyglotTypography.uiLabel(c.textMuted, size: 12),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('ext-mcp-delete-confirm-btn'),
          style: FilledButton.styleFrom(
            backgroundColor: c.statusDanger,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    );
  }
}

final class _DialogField extends StatelessWidget {
  const _DialogField({
    this.fieldKey,
    required this.controller,
    required this.label,
    required this.hint,
    this.mono = false,
    this.obscureText = false,
    this.onSubmitted,
  });

  final Key? fieldKey;
  final TextEditingController controller;
  final String label;
  final String hint;
  final bool mono;
  final bool obscureText;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: PolyglotTypography.uiLabel(
            c.textSecondary,
            size: 11.5,
            weight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 5),
        TextField(
          key: fieldKey,
          controller: controller,
          obscureText: obscureText,
          autocorrect: false,
          enableSuggestions: !obscureText,
          onSubmitted: onSubmitted,
          style: mono
              ? PolyglotTypography.mono(c.textPrimary, size: 12.5)
              : PolyglotTypography.uiLabel(c.textPrimary, size: 13),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: PolyglotTypography.uiLabel(c.textMuted, size: 12),
            isDense: true,
            filled: true,
            fillColor: c.bgSubtle,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 11,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(color: c.borderSubtle),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(color: c.borderSubtle),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(color: c.accentPrimary),
            ),
          ),
        ),
      ],
    );
  }
}
