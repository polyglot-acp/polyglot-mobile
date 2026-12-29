part of 'local_providers_sheet.dart';

extension _LocalProvidersSheetForms on _LocalProvidersSheetState {
  Widget _buildAuthConsole(
    PolyglotColors c, {
    required List<String> extractedUrls,
    required List<String> extractedCodes,
  }) {
    final activeId = _authingProviderId;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: c.bgCanvas,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: c.accentPrimary.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StatusDot(
                color: c.accentPrimary,
                size: 6,
                pulsing: activeId != null,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  activeId != null
                      ? 'Auth output ($activeId)'
                      : 'Last auth output',
                  style: PolyglotTypography.monoBadge(
                    c.textPrimary,
                    size: 11,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              if (activeId != null)
                TextButton(
                  onPressed: () => unawaited(_handleCancelAuth(activeId)),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: c.statusDanger,
                  ),
                  child: const Text('Cancel'),
                ),
            ],
          ),
          if (extractedUrls.isNotEmpty || extractedCodes.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final code in extractedCodes)
                  LocalActionChipButton(
                    label: 'Copy code $code',
                    icon: Icons.copy_rounded,
                    accent: true,
                    onTap: () => unawaited(_copyText(code, 'device code')),
                  ),
                for (final url in extractedUrls) ...[
                  LocalActionChipButton(
                    label: 'Open in Browser',
                    icon: Icons.open_in_browser_rounded,
                    accent: true,
                    onTap: () => unawaited(_openBrowserUrl(url)),
                  ),
                  LocalActionChipButton(
                    label: 'Copy OAuth URL',
                    icon: Icons.link_rounded,
                    onTap: () => unawaited(_copyText(url, 'OAuth URL')),
                  ),
                ],
              ],
            ),
          ],
          if (activeId == 'agy' || activeId == 'claude') ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _authCodeController,
                    style: PolyglotTypography.mono(c.textPrimary, size: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Paste code or callback URL',
                      hintStyle: PolyglotTypography.mono(
                        c.textMuted,
                        size: 11.5,
                      ),
                      filled: true,
                      fillColor: c.bgElevated,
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
                    ),
                    onSubmitted: (_) =>
                        unawaited(_handleSubmitAuthCode(activeId!)),
                  ),
                ),
                const SizedBox(width: 6),
                LocalActionChipButton(
                  label: 'Paste & Submit',
                  icon: Icons.content_paste_go_rounded,
                  accent: true,
                  onTap: () =>
                      unawaited(_handlePasteAndSubmitAuthCode(activeId!)),
                ),
              ],
            ),
          ],
          if (_authStderrBuffer.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 120),
              child: SingleChildScrollView(
                child: SelectableText(
                  _authStderrBuffer.join('\n'),
                  style: PolyglotTypography.mono(c.textSecondary, size: 11),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAddProviderForm(PolyglotColors c) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.bgSubtle.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: c.borderStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Configure Local Provider',
            style: PolyglotTypography.uiLabel(
              c.textPrimary,
              size: 13.5,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AerospacePillOption(
                label: 'Local Node ACP',
                selected: _selectedPreset == 'node',
                onTap: () => _applyPreset('node'),
              ),
              AerospacePillOption(
                label: 'Custom CLI',
                selected: _selectedPreset == 'custom',
                onTap: () => _applyPreset('custom'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('Provider ID', style: PolyglotTypography.uiLabel(c.textSecondary)),
          const SizedBox(height: 5),
          TextField(
            key: const ValueKey<String>('local-provider-id-field'),
            controller: _idController,
            autocorrect: false,
            style: PolyglotTypography.mono(c.textPrimary, size: 13),
            decoration: _fieldDecoration(c, hint: 'local-node-acp'),
          ),
          const SizedBox(height: 10),
          Text('Display Name', style: PolyglotTypography.uiLabel(c.textSecondary)),
          const SizedBox(height: 5),
          TextField(
            key: const ValueKey<String>('local-provider-name-field'),
            controller: _nameController,
            style: PolyglotTypography.body(c.textPrimary, size: 13.5),
            decoration: _fieldDecoration(c, hint: 'Local Node ACP'),
          ),
          const SizedBox(height: 10),
          Text('Command', style: PolyglotTypography.uiLabel(c.textSecondary)),
          const SizedBox(height: 5),
          TextField(
            key: const ValueKey<String>('local-provider-command-field'),
            controller: _commandController,
            autocorrect: false,
            style: PolyglotTypography.mono(c.textPrimary, size: 13),
            decoration: _fieldDecoration(c, hint: 'node or executable name'),
          ),
          const SizedBox(height: 10),
          Text(
            'Arguments (space-separated)',
            style: PolyglotTypography.uiLabel(c.textSecondary),
          ),
          const SizedBox(height: 5),
          TextField(
            key: const ValueKey<String>('local-provider-args-field'),
            controller: _argsController,
            autocorrect: false,
            style: PolyglotTypography.mono(c.textPrimary, size: 13),
            decoration: _fieldDecoration(c, hint: '--experimental-acp'),
          ),
          const SizedBox(height: 10),
          Text(
            'Environment (KEY=VALUE per line)',
            style: PolyglotTypography.uiLabel(c.textSecondary),
          ),
          const SizedBox(height: 5),
          TextField(
            key: const ValueKey<String>('local-provider-env-field'),
            controller: _envController,
            minLines: 2,
            maxLines: 4,
            autocorrect: false,
            style: PolyglotTypography.mono(c.textPrimary, size: 12.5),
            decoration: _fieldDecoration(c, hint: 'CUSTOM_API_KEY=example0001'),
          ),
          const SizedBox(height: 6),
          Text(
            'Runtime PATH, LD_LIBRARY_PATH, OPENSSL_CONF & TLS certs are injected automatically.',
            style: PolyglotTypography.uiLabel(c.textMuted, size: 11),
          ),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey<String>('local-provider-save-button'),
            onPressed: _saving ? null : _handleSaveProvider,
            style: FilledButton.styleFrom(
              backgroundColor: c.accentPrimary,
              foregroundColor: c.accentOnPrimary,
              minimumSize: const Size.fromHeight(44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            child: _saving
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.accentOnPrimary,
                    ),
                  )
                : const Text('Save Provider'),
          ),
        ],
      ),
    );
  }
}
