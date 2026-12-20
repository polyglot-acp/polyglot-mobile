import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Slim code & slash-command shortcut strip shown above the mobile soft
/// keyboard with centered, single-line pill geometry.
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
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _QuickChip(
                label: '/compact',
                highlighted: true,
                onTap: onCompact,
              ),
            ),
          ),
          for (final item in _tokens)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _QuickChip(
                  label: item.label,
                  highlighted: false,
                  onTap: () => onInsertToken(item.token),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

final class _QuickChip extends StatelessWidget {
  const _QuickChip({
    required this.label,
    required this.highlighted,
    required this.onTap,
  });

  final String label;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: highlighted ? colors.bgAccentSubtle : colors.bgSubtle,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Container(
          height: 28,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: highlighted
                  ? colors.accentPrimary.withValues(alpha: 0.55)
                  : colors.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: PolyglotTypography.monoBadge(
              highlighted ? colors.accentPrimary : colors.textSecondary,
              size: 11.5,
              weight: highlighted ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
