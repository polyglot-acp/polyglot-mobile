import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'aerospace_controls.dart';
import 'aerospace_sheet.dart';

/// Opens an Aerospace bottom sheet displaying the full status or error detail
/// text with one-tap copy.
Future<void> showChatStatusDetailSheet(
  BuildContext context, {
  required String statusLabel,
  required Color tint,
  required String detail,
}) {
  return showAerospaceSheet<void>(
    context: context,
    maxHeightFactor: null,
    builder: (sheetCtx) {
      final colors = sheetCtx.colors;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  StatusDot(color: tint, size: 8),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      statusLabel,
                      style: PolyglotTypography.heading(
                        colors.textPrimary,
                        size: 16,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey<String>('status-detail-copy-btn'),
                    onPressed: () {
                      unawaited(Clipboard.setData(ClipboardData(text: detail)));
                      Navigator.of(sheetCtx).pop();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Status detail copied'),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: SingleChildScrollView(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.bgSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: tint.withValues(alpha: 0.35),
                      ),
                    ),
                    child: SelectableText(
                      detail,
                      key: const ValueKey<String>('status-detail-full-text'),
                      style: PolyglotTypography.mono(
                        colors.textPrimary,
                        size: 12,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Opens an Aerospace bottom sheet letting the user choose a value for a single
/// composer configuration pill (model, thought effort, permission mode, etc.).
Future<void> showChatConfigOptionPickerSheet(
  BuildContext context, {
  required HubRemoteConfigOption option,
  required String bypassPermissionsValue,
  required Future<void> Function(String value) onSelect,
}) {
  return showAerospaceSheet<void>(
    context: context,
    maxHeightFactor: 0.85,
    builder: (sheetCtx) {
      final colors = sheetCtx.colors;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AerospaceSheetHandle(),
              Text(
                option.name,
                style: PolyglotTypography.displayTitle(colors.textPrimary),
              ),
              const SizedBox(height: 12),
              for (final choice in option.options) ...[
                _ConfigChoiceTile(
                  option: option,
                  choice: choice,
                  bypassPermissionsValue: bypassPermissionsValue,
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    unawaited(onSelect(choice.value));
                  },
                ),
                const SizedBox(height: 6),
              ],
            ],
          ),
        ),
      );
    },
  );
}

final class _ConfigChoiceTile extends StatelessWidget {
  const _ConfigChoiceTile({
    required this.option,
    required this.choice,
    required this.bypassPermissionsValue,
    required this.onTap,
  });

  final HubRemoteConfigOption option;
  final HubRemoteConfigChoice choice;
  final String bypassPermissionsValue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final selected = choice.value == option.currentValue;
    final isBypassChoice = choice.value == bypassPermissionsValue;
    return Semantics(
      button: true,
      selected: selected,
      label: choice.name,
      child: Material(
        color: selected ? colors.bgAccentSubtle : colors.bgSubtle,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: selected ? colors.accentPrimary : colors.borderSubtle,
                ),
              ),
              child: Row(
                children: [
                  if (isBypassChoice) ...[
                    Icon(
                      Icons.bolt_rounded,
                      size: 15,
                      color: selected
                          ? colors.accentPrimary
                          : colors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          choice.name,
                          style: PolyglotTypography.uiLabel(
                            selected
                                ? colors.accentPrimary
                                : colors.textPrimary,
                            size: 13,
                            weight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        if (choice.description != null &&
                            choice.description!.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            choice.description!.trim(),
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 11.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_rounded,
                      size: 17,
                      color: colors.accentPrimary,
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
