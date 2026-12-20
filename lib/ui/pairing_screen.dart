import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_controller.dart';

/// Onboarding & Relay Hub pairing screen for Polyglot PDA.
final class PairingScreen extends StatefulWidget {
  const PairingScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

final class _PairingScreenState extends State<PairingScreen> {
  late final TextEditingController _urlController;
  final TextEditingController _codeController = TextEditingController();
  late final TextEditingController _deviceController;

  @override
  void initState() {
    super.initState();
    final settings = widget.controller.settings;
    _urlController = TextEditingController(text: settings.serverUrl);
    _deviceController = TextEditingController(text: settings.deviceName);
  }

  @override
  void dispose() {
    _urlController.dispose();
    _codeController.dispose();
    _deviceController.dispose();
    super.dispose();
  }

  Future<void> _handleHealthCheck() async {
    FocusScope.of(context).unfocus();
    await widget.controller.testHubHealth(_urlController.text);
  }

  Future<void> _handlePair() async {
    FocusScope.of(context).unfocus();
    await widget.controller.pairAndConnect(
      serverUrl: _urlController.text,
      pairingCode: _codeController.text,
      deviceName: _deviceController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final colors = context.colors;
    final ctrl = widget.controller;
    final health = ctrl.lastHealth;
    final errorText = ctrl.actionError ?? ctrl.connectionError;

    return Scaffold(
      backgroundColor: colors.bgCanvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: colors.accentPrimary,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'POLYGLOT PDA',
                        style: PolyglotTypography.monoBadge(
                          colors.accentPrimary,
                          size: 11,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      PolyglotIconButton(
                        icon: context.isDark
                            ? Icons.light_mode_outlined
                            : Icons.dark_mode_outlined,
                        tooltip: 'Toggle theme',
                        onPressed: () {
                          unawaited(
                            ctrl.setThemeMode(
                              context.isDark ? 'light' : 'dark',
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Mission Control in your pocket.',
                    style: PolyglotTypography.displayHero(
                      colors.textPrimary,
                    ).copyWith(fontSize: 30),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Pair with your Polyglot Relay Hub to drive Cloud Sandbox and Desktop sessions over WebSocket.',
                    style: PolyglotTypography.body(
                      colors.textSecondary,
                      size: 14,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: colors.bgElevated,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: colors.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Relay Hub URL',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _urlController,
                                keyboardType: TextInputType.url,
                                autocorrect: false,
                                enableSuggestions: false,
                                style: PolyglotTypography.mono(
                                  colors.textPrimary,
                                  size: 13,
                                ),
                                decoration: _inputDecoration(
                                  colors,
                                  hint: 'https://hub.example.com',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              height: 46,
                              child: OutlinedButton(
                                onPressed: ctrl.healthCheckInFlight
                                    ? null
                                    : _handleHealthCheck,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: colors.textPrimary,
                                  side: BorderSide(color: colors.borderStrong),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                child: ctrl.healthCheckInFlight
                                    ? SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: colors.accentPrimary,
                                        ),
                                      )
                                    : const Text('Test'),
                              ),
                            ),
                          ],
                        ),
                        if (health != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: colors.statusOkSubtle,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: colors.statusOk.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              children: [
                                StatusDot(
                                  color: colors.statusOk,
                                  size: 6,
                                  glow: false,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Hub reachable · v${health.version} · ${health.onlineNodes} online node${health.onlineNodes == 1 ? '' : 's'}',
                                    style: PolyglotTypography.monoBadge(
                                      colors.statusOk,
                                      size: 11,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Text(
                          'Pairing Code',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _codeController,
                          autocorrect: false,
                          enableSuggestions: false,
                          textCapitalization: TextCapitalization.characters,
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 14,
                            weight: FontWeight.w500,
                          ),
                          decoration: _inputDecoration(
                            colors,
                            hint: 'Mint on Desktop or polyglot-server',
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Device Name',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _deviceController,
                          style: PolyglotTypography.body(
                            colors.textPrimary,
                            size: 14,
                          ),
                          decoration: _inputDecoration(
                            colors,
                            hint: 'Polyglot PDA',
                          ),
                        ),
                        if (errorText != null && errorText.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colors.statusDanger.withValues(
                                alpha: 0.12,
                              ),
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: colors.statusDanger.withValues(
                                  alpha: 0.6,
                                ),
                              ),
                            ),
                            child: Text(
                              errorText,
                              style: PolyglotTypography.uiLabel(
                                colors.statusDanger,
                                size: 12,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        FilledButton(
                          onPressed: ctrl.pairingInFlight ? null : _handlePair,
                          style: FilledButton.styleFrom(
                            backgroundColor: colors.accentPrimary,
                            foregroundColor: colors.accentOnPrimary,
                            minimumSize: const Size.fromHeight(48),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: ctrl.pairingInFlight
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: colors.accentOnPrimary,
                                  ),
                                )
                              : const Text('Pair & Connect'),
                        ),
                        if (ctrl.canUseLocalMode) ...[
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            key: const ValueKey<String>(
                              'continue-local-mode-button',
                            ),
                            onPressed: ctrl.pairingInFlight
                                ? null
                                : ctrl.enterLocalOnlyMode,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: colors.textPrimary,
                              side: BorderSide(color: colors.borderStrong),
                              minimumSize: const Size.fromHeight(46),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            icon: Icon(
                              Icons.memory_rounded,
                              size: 16,
                              color: colors.accentPrimary,
                            ),
                            label: const Text('Continue in Local Mode'),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final preset in AccentPreset.all)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: GestureDetector(
                            onTap: () => unawaited(ctrl.setAccentId(preset.id)),
                            child: Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: context.isDark
                                    ? preset.darkColor
                                    : preset.lightColor,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: ctrl.settings.accentId == preset.id
                                      ? colors.textPrimary
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(
    PolyglotColors colors, {
    required String hint,
  }) => InputDecoration(
    hintText: hint,
    hintStyle: PolyglotTypography.body(colors.textMuted, size: 13.5),
    filled: true,
    fillColor: colors.bgSubtle,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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
}
