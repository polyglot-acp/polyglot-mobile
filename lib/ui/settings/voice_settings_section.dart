import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_attachments.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_voice_stt.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import 'settings_sections.dart';

/// Everyday Settings card for **Voice & Live Transcript (BYOK)** (ADR 0013).
///
/// Configures live streaming STT, one-tap Direct Voice Only privacy bypass,
/// pluggable STT provider & model selection, optional custom `wss://` endpoint
/// override, and Keystore-encrypted BYOK API key entry via modal sheets so
/// Everyday Settings stays uncluttered and scroll-friendly.
final class VoiceSettingsCard extends StatefulWidget {
  const VoiceSettingsCard({super.key, required this.controller});

  final PdaController controller;

  @override
  State<VoiceSettingsCard> createState() => _VoiceSettingsCardState();
}

final class _VoiceSettingsCardState extends State<VoiceSettingsCard> {
  bool _busy = false;
  String? _feedback;

  Future<void> _openApiKeySheet(VoiceSttProvider provider) async {
    final saved = await showAerospaceSheet<String>(
      context: context,
      maxHeightFactor: null,
      builder: (sheetCtx) => _VoiceApiKeySheet(
        providerName: provider.displayName,
        hasExistingKey: widget.controller.hasVoiceSttApiKey,
        maskedKey: widget.controller.voiceSttApiKeyMasked,
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      _busy = true;
      _feedback = null;
    });
    try {
      await widget.controller.saveVoiceSttApiKey(saved);
      if (mounted) {
        setState(() => _feedback = 'API key saved securely to OS Keystore');
      }
    } catch (err) {
      if (mounted) {
        setState(() => _feedback = 'Failed saving key: $err');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openEndpointSheet(VoiceSttProvider provider) async {
    final saved = await showAerospaceSheet<String>(
      context: context,
      maxHeightFactor: null,
      builder: (sheetCtx) => _VoiceCustomEndpointSheet(
        providerName: provider.displayName,
        defaultHint: provider.defaultEndpointHint,
        initialValue: widget.controller.settings.voiceSttCustomEndpoint,
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      _busy = true;
      _feedback = null;
    });
    try {
      await widget.controller.setVoiceSttCustomEndpoint(saved);
      if (mounted) {
        setState(
          () => _feedback = saved.trim().isEmpty
              ? 'Reverted to default ${provider.displayName} endpoint'
              : 'Custom wss:// STT endpoint saved',
        );
      }
    } catch (err) {
      if (mounted) {
        setState(() => _feedback = 'Invalid endpoint: $err');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearApiKey() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _feedback = null;
    });
    try {
      await widget.controller.clearVoiceSttApiKey();
      if (mounted) {
        setState(
          () => _feedback = 'API key cleared · using Direct Native Audio',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ctrl = widget.controller;
    final s = ctrl.settings;
    final registry = VoiceSttProviderRegistry.instance;
    final provider = registry.resolveOrDefault(s.voiceSttProvider);
    final providers = registry.allProviders;
    final hasKey = ctrl.hasVoiceSttApiKey;
    final sttReady = ctrl.isVoiceLiveSttReady;
    final directOnly = s.voiceDirectAudioOnly;
    final customEndpoint = s.voiceSttCustomEndpoint.trim();
    final store = ctrl.voiceStore;
    final usedLabel = formatAttachmentSize(store.totalCachedBytes);

    final statusLabel = directOnly
        ? 'Direct Audio Only'
        : sttReady
        ? 'Live STT Active'
        : hasKey
        ? 'Transcript Off'
        : 'Direct Audio (No Key)';
    final statusColor = directOnly
        ? c.accentSecondary
        : sttReady
        ? c.statusOk
        : c.textMuted;

    final selectedModel = provider.models.any((m) => m.id == s.voiceSttModel)
        ? s.voiceSttModel
        : provider.defaultModel;

    return SettingsSectionCard(
      key: const ValueKey<String>('settings-voice-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.mic_none_rounded,
                size: 18,
                color: sttReady ? c.accentPrimary : c.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Voice & Live Transcript (BYOK)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 13.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.4),
                  ),
                ),
                child: Text(
                  statusLabel,
                  style: PolyglotTypography.monoBadge(statusColor, size: 9.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Enable Live Transcript',
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasKey
                          ? 'Stream real-time captions alongside native M4A audio.'
                          : 'Set a ${provider.displayName} API key below, or record Direct Native Audio without STT.',
                      style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
                    ),
                  ],
                ),
              ),
              Switch(
                key: const ValueKey<String>(
                  'settings-voice-live-transcript-switch',
                ),
                value: s.voiceLiveTranscriptEnabled && !directOnly,
                onChanged: directOnly
                    ? null
                    : (v) => unawaited(ctrl.setVoiceLiveTranscriptEnabled(v)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(height: 1, color: c.borderSubtle),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Direct Voice Only (Bypass External STT)',
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'One-tap privacy mode: send raw native audio directly to your agent without calling external STT.',
                      style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
                    ),
                  ],
                ),
              ),
              Switch(
                key: const ValueKey<String>(
                  'settings-voice-direct-only-switch',
                ),
                value: directOnly,
                onChanged: (v) => unawaited(ctrl.setVoiceDirectAudioOnly(v)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(height: 1, color: c.borderSubtle),
          const SizedBox(height: 12),
          if (providers.length > 1) ...[
            Text(
              'STT Provider',
              style: PolyglotTypography.uiLabel(
                c.textSecondary,
                size: 12,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            AerospaceSegmentedControl<String>(
              key: const ValueKey<String>('settings-voice-provider-segmented'),
              selected: provider.id,
              options: [
                for (final p in providers)
                  (
                    value: p.id,
                    label: p.displayName,
                    icon: Icons.cloud_outlined,
                  ),
              ],
              onChanged: (id) => unawaited(ctrl.setVoiceSttProvider(id)),
            ),
            const SizedBox(height: 12),
          ],
          Text(
            '${provider.displayName} Model',
            style: PolyglotTypography.uiLabel(
              c.textSecondary,
              size: 12,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          AerospaceSegmentedControl<String>(
            key: const ValueKey<String>('settings-voice-model-segmented'),
            selected: selectedModel,
            options: [
              for (final m in provider.models)
                (
                  value: m.id,
                  label: m.label,
                  icon: m.isDefault
                      ? Icons.bolt_rounded
                      : Icons.graphic_eq_rounded,
                ),
            ],
            onChanged: (model) => unawaited(ctrl.setVoiceSttModel(model)),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${provider.displayName} API Key',
                      style: PolyglotTypography.uiLabel(
                        c.textSecondary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasKey
                          ? 'Keystore encrypted · ${ctrl.voiceSttApiKeyMasked}'
                          : 'Not configured (Direct Native Audio fallback)',
                      key: const ValueKey<String>('settings-voice-key-status'),
                      style: PolyglotTypography.monoBadge(
                        hasKey ? c.statusOk : c.textMuted,
                        size: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: const ValueKey<String>('settings-voice-api-key-edit'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.accentPrimary,
                  side: BorderSide(
                    color: c.accentPrimary.withValues(alpha: 0.65),
                  ),
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: _busy ? null : () => _openApiKeySheet(provider),
                child: Text(hasKey ? 'Update Key' : 'Set Key'),
              ),
              if (hasKey) ...[
                const SizedBox(width: 6),
                OutlinedButton(
                  key: const ValueKey<String>('settings-voice-api-key-clear'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.statusDanger,
                    side: BorderSide(
                      color: c.statusDanger.withValues(alpha: 0.6),
                    ),
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: _busy ? null : _clearApiKey,
                  child: const Text('Clear'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Custom Endpoint (Optional)',
                      style: PolyglotTypography.uiLabel(
                        c.textSecondary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      customEndpoint.isNotEmpty
                          ? customEndpoint
                          : provider.defaultEndpointHint,
                      key: const ValueKey<String>(
                        'settings-voice-endpoint-status',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        customEndpoint.isNotEmpty
                            ? c.accentPrimary
                            : c.textMuted,
                        size: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: const ValueKey<String>('settings-voice-endpoint-edit'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textSecondary,
                  side: BorderSide(color: c.borderStrong),
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: _busy ? null : () => _openEndpointSheet(provider),
                child: Text(customEndpoint.isNotEmpty ? 'Edit' : 'Override'),
              ),
            ],
          ),
          if (_feedback != null) ...[
            const SizedBox(height: 6),
            Text(
              _feedback!,
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Local audio cache: ${usedLabel.isEmpty ? "0 B" : usedLabel} / ${s.voiceCacheMaxMb} MB · ${store.hotFileCount} hot, ${store.pinnedFileCount} pinned',
            style: PolyglotTypography.monoBadge(c.textMuted, size: 10),
          ),
        ],
      ),
    );
  }
}

final class _VoiceApiKeySheet extends StatefulWidget {
  const _VoiceApiKeySheet({
    required this.providerName,
    required this.hasExistingKey,
    required this.maskedKey,
  });

  final String providerName;
  final bool hasExistingKey;
  final String maskedKey;

  @override
  State<_VoiceApiKeySheet> createState() => _VoiceApiKeySheetState();
}

final class _VoiceApiKeySheetState extends State<_VoiceApiKeySheet> {
  final TextEditingController _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          12,
          16,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${widget.providerName} API Key',
              style: PolyglotTypography.uiLabel(
                c.textPrimary,
                size: 14.5,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.hasExistingKey
                  ? 'Current key (${widget.maskedKey}) is encrypted in Android Keystore. Enter a new key to replace it.'
                  : 'Stored encrypted via Android Keystore (never written in plaintext to settings.json or logs).',
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('settings-voice-api-key-input'),
              controller: _controller,
              autofocus: true,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              style: PolyglotTypography.mono(c.textPrimary, size: 13),
              decoration: InputDecoration(
                hintText: 'sk-…',
                hintStyle: PolyglotTypography.mono(c.textMuted, size: 13),
                filled: true,
                fillColor: c.bgCanvas,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show key' : 'Hide key',
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                    color: c.textMuted,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey<String>('settings-voice-api-key-save'),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accentPrimary,
                    foregroundColor: c.accentOnPrimary,
                  ),
                  onPressed: () {
                    final raw = _controller.text.trim();
                    if (raw.isEmpty) return;
                    Navigator.of(context).pop(raw);
                  },
                  child: const Text('Save to Keystore'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

final class _VoiceCustomEndpointSheet extends StatefulWidget {
  const _VoiceCustomEndpointSheet({
    required this.providerName,
    required this.defaultHint,
    required this.initialValue,
  });

  final String providerName;
  final String defaultHint;
  final String initialValue;

  @override
  State<_VoiceCustomEndpointSheet> createState() =>
      _VoiceCustomEndpointSheetState();
}

final class _VoiceCustomEndpointSheetState
    extends State<_VoiceCustomEndpointSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final raw = _controller.text.trim();
    try {
      validateVoiceSttCustomEndpoint(raw);
    } on FormatException catch (err) {
      setState(() => _error = err.message);
      return;
    }
    Navigator.of(context).pop(raw);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          12,
          16,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Custom ${widget.providerName} Endpoint',
              style: PolyglotTypography.uiLabel(
                c.textPrimary,
                size: 14.5,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Leave empty to use ${widget.defaultHint}, or enter a workspace-dedicated wss:// realtime endpoint.',
              style: PolyglotTypography.uiLabel(c.textMuted, size: 11.5),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('settings-voice-endpoint-input'),
              controller: _controller,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              style: PolyglotTypography.mono(c.textPrimary, size: 12.5),
              decoration: InputDecoration(
                hintText: 'wss://stt.example.com/api-ws/v1/realtime',
                hintStyle: PolyglotTypography.mono(c.textMuted, size: 12),
                errorText: _error,
                filled: true,
                fillColor: c.bgCanvas,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (widget.initialValue.trim().isNotEmpty)
                  TextButton(
                    key: const ValueKey<String>(
                      'settings-voice-endpoint-clear',
                    ),
                    onPressed: () => Navigator.of(context).pop(''),
                    child: const Text('Use Default'),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey<String>('settings-voice-endpoint-save'),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.accentPrimary,
                    foregroundColor: c.accentOnPrimary,
                  ),
                  onPressed: _save,
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
