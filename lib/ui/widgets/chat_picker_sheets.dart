import 'dart:async' show unawaited;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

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
