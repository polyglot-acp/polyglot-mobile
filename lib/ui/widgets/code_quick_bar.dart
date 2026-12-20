import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Slim code & slash-command shortcut strip above the mobile soft keyboard.
final class CodeQuickBar extends StatelessWidget {
  const CodeQuickBar({
    super.key,
    required this.onInsertToken,
    required this.onCompact,
  });

  final void Function(String token) onInsertToken;
  final VoidCallback onCompact;

  static const List<({String label, String token})> _tokens = [
    (label: '/', token: '/'),
    (label: '!', token: '!'),
    (label: '@', token: '@'),
    (label: '`', token: '`'),
    (label: '```', token: '```\n\n```'),
    (label: '{ }', token: '{}'),
    (label: '[ ]', token: '[]'),
    (label: '=>', token: '=> '),
    (label: '--', token: '--'),
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: PolyglotChip(
              onTap: onCompact,
              backgroundColor: colors.bgAccentSubtle,
              borderColor: colors.accentPrimary.withValues(alpha: 0.45),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              borderRadius: 8,
              child: Text(
                '/compact',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 11,
                ),
              ),
            ),
          ),
          for (final item in _tokens)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: PolyglotChip(
                onTap: () => onInsertToken(item.token),
                backgroundColor: colors.bgSubtle,
                borderColor: colors.borderSubtle,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                borderRadius: 8,
                child: Text(
                  item.label,
                  style: PolyglotTypography.monoBadge(
                    colors.textSecondary,
                    size: 11.5,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
