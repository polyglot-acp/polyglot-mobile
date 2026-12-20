import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../widgets/aerospace_controls.dart';
import 'local_providers_sheet.dart';

/// Displays the Aerospace PDA Settings modal bottom sheet (theme, accent,
/// on-device `acpd-ffi` runtime diagnostics, reconnect, and unpair controls).
void showPdaSettingsSheet(BuildContext context, PdaController controller) {
  final colors = context.colors;
  unawaited(
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.bgElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => ListenableBuilder(
        listenable: controller,
        builder: (sheetCtx, _) {
          final c = sheetCtx.colors;
          final isDark = sheetCtx.isDark;
          final s = controller.settings;
          final diag = controller.localDiagnostics;

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const AerospaceSheetHandle(),
                  Text(
                    'PDA Settings',
                    style: PolyglotTypography.displayTitle(c.textPrimary),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    controller.isPaired
                        ? '${s.deviceName} · ${s.serverUrl}'
                        : '${s.deviceName} · Local Mode',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(c.textMuted, size: 11),
                  ),
                  const SizedBox(height: 18),
                  _LocalEngineDiagnosticsCard(
                    diagnostics: diag,
                    onProbe: () => unawaited(controller.runLocalExecProbe()),
                    onManageProviders: () {
                      Navigator.of(sheetCtx).pop();
                      showLocalProvidersSheet(context, controller);
                    },
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Theme',
                    style: PolyglotTypography.uiLabel(c.textSecondary),
                  ),
                  const SizedBox(height: 8),
                  AerospaceSegmentedControl<String>(
                    selected: s.themeMode,
                    options: const [
                      (
                        value: 'dark',
                        label: 'Dark',
                        icon: Icons.dark_mode_outlined,
                      ),
                      (
                        value: 'light',
                        label: 'Light',
                        icon: Icons.light_mode_outlined,
                      ),
                      (
                        value: 'system',
                        label: 'System',
                        icon: Icons.brightness_auto_outlined,
                      ),
                    ],
                    onChanged: (mode) {
                      unawaited(controller.setThemeMode(mode));
                    },
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Accent',
                    style: PolyglotTypography.uiLabel(c.textSecondary),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in AccentPreset.all)
                        AerospacePillOption(
                          label: preset.name,
                          selected: s.accentId == preset.id,
                          swatchColor: isDark
                              ? preset.darkColor
                              : preset.lightColor,
                          onTap: () =>
                              unawaited(controller.setAccentId(preset.id)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  if (controller.isPaired)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.textPrimary,
                              side: BorderSide(color: c.borderStrong),
                              minimumSize: const Size.fromHeight(44),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              unawaited(controller.connect());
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
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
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
                          borderRadius: BorderRadius.circular(11),
                        ),
                      ),
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        controller.exitLocalOnlyMode();
                      },
                      child: const Text('Pair Relay Hub'),
                    ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      showLicensePage(
                        context: context,
                        applicationName: 'Polyglot PDA',
                        applicationVersion: '0.1.0',
                      );
                    },
                    child: Text(
                      'Open-source licenses',
                      style: PolyglotTypography.uiLabel(c.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

final class _LocalEngineDiagnosticsCard extends StatelessWidget {
  const _LocalEngineDiagnosticsCard({
    required this.diagnostics,
    required this.onProbe,
    required this.onManageProviders,
  });

  final LocalRuntimeDiagnostics diagnostics;
  final VoidCallback onProbe;
  final VoidCallback onManageProviders;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final ffiDotColor = diagnostics.ffiLoaded ? c.statusOk : c.textMuted;
    final ffiSummary = diagnostics.ffiLoaded
        ? 'Loaded · v${diagnostics.protocolVersion ?? 1} · '
              '${diagnostics.platform}/${diagnostics.arch}'
        : (diagnostics.ffiError ?? 'Unavailable on this build');

    final execDotColor = switch (diagnostics.execProbeState) {
      LocalExecProbeState.passed => c.statusOk,
      LocalExecProbeState.failed => c.statusDanger,
      LocalExecProbeState.untested => c.accentSecondary,
      LocalExecProbeState.unsupported => c.textMuted,
    };
    final execLabel = switch (diagnostics.execProbeState) {
      LocalExecProbeState.passed => 'Passed',
      LocalExecProbeState.failed => 'Blocked',
      LocalExecProbeState.untested => 'Pending',
      LocalExecProbeState.unsupported => 'N/A',
    };

    return Container(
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
              Icon(Icons.memory_rounded, size: 15, color: c.accentPrimary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'On-Device Engine (Local)',
                  style: PolyglotTypography.uiLabel(
                    c.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onManageProviders,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    'Providers',
                    style: PolyglotTypography.monoBadge(
                      c.accentPrimary,
                      size: 10.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onProbe,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    'Re-test',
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
          Row(
            children: [
              StatusDot(color: ffiDotColor, size: 6),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'acpd-ffi: $ffiSummary',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    c.textSecondary,
                    size: 10.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              StatusDot(color: execDotColor, size: 6),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'filesDir execve: $execLabel · ${diagnostics.execProbeDetail}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(c.textMuted, size: 10.5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
