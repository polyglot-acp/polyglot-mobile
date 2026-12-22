import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Centered drag handle indicator for Polyglot PDA bottom sheets.
final class AerospaceSheetHandle extends StatelessWidget {
  const AerospaceSheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Center(
      child: Container(
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: colors.borderStrong.withValues(alpha: 0.75),
          borderRadius: BorderRadius.circular(99),
        ),
      ),
    );
  }
}

/// High-contrast Aerospace selectable pill replacing Material 3 [ChoiceChip]
/// (which defaults to unreadable dark-on-dark selected text in dark mode).
final class AerospacePillOption extends StatelessWidget {
  const AerospacePillOption({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.swatchColor,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? swatchColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final activeColor = swatchColor ?? colors.accentPrimary;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? colors.bgAccentSubtle : colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected ? activeColor : colors.borderSubtle,
                  width: selected ? 1.2 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (swatchColor != null) ...[
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: swatchColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                  ] else if (selected) ...[
                    Icon(Icons.check_rounded, size: 14, color: activeColor),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    label,
                    style: PolyglotTypography.uiLabel(
                      selected ? colors.textPrimary : colors.textSecondary,
                      size: 12.5,
                      weight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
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

/// Single-line, non-wrapping Aerospace segmented control for compact mobile
/// viewports (replaces Material 3 [SegmentedButton]).
final class AerospaceSegmentedControl<T> extends StatelessWidget {
  const AerospaceSegmentedControl({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  final List<({T value, String label, IconData icon})> options;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Row(
        children: [
          for (final item in options)
            Expanded(
              child: _SegmentTile<T>(
                label: item.label,
                icon: item.icon,
                selected: item.value == selected,
                onTap: () => onChanged(item.value),
              ),
            ),
        ],
      ),
    );
  }
}

final class _SegmentTile<T> extends StatelessWidget {
  const _SegmentTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            decoration: BoxDecoration(
              color: selected ? colors.bgElevated : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected
                    ? colors.accentPrimary.withValues(alpha: 0.65)
                    : Colors.transparent,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: selected ? colors.accentPrimary : colors.textMuted,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      selected ? colors.textPrimary : colors.textSecondary,
                      size: 12.5,
                      weight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Extracts a clean display name from either POSIX (`/a/b/c`) or Windows
/// (`C:\a\b\c`) workspace paths even when running on Android.
String formatCrossPlatformWorkspaceName(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return '';
  final normalized = trimmed.replaceAll('\\', '/');
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return trimmed;
  final leaf = segments.last;
  if (leaf.toLowerCase() == 'scratch_workspace') {
    return 'Scratch';
  }
  return leaf;
}

/// Shortens noisy absolute file paths inside tool call titles (e.g.
/// `File /C:/Users/.../pda_app.dart` -> `Read pda_app.dart`).
String formatToolStepLabel(String rawTitle, {String? kind}) {
  final trimmed = rawTitle.trim();
  if (trimmed.isEmpty) {
    return (kind != null && kind.trim().isNotEmpty) ? kind.trim() : 'Tool call';
  }
  final filePrefix = RegExp(r'^File\s+(.+)$', caseSensitive: false);
  final match = filePrefix.firstMatch(trimmed);
  if (match != null) {
    final pathPart = match.group(1)!.trim();
    final leaf = formatCrossPlatformWorkspaceName(pathPart);
    if (leaf.isNotEmpty) {
      return 'Read $leaf';
    }
  }
  return trimmed;
}

/// Horizontally scrollable strip wrapped in a subtle right-edge [ShaderMask]
/// fade whenever more content extends off-screen to the right.
final class HorizontalFadeStrip extends StatefulWidget {
  const HorizontalFadeStrip({super.key, required this.child});

  final Widget child;

  @override
  State<HorizontalFadeStrip> createState() => _HorizontalFadeStripState();
}

final class _HorizontalFadeStripState extends State<HorizontalFadeStrip> {
  final ScrollController _controller = ScrollController();
  bool _canScrollRight = true;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_updateScrollState);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollState());
  }

  @override
  void didUpdateWidget(covariant HorizontalFadeStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollState());
  }

  @override
  void dispose() {
    _controller.removeListener(_updateScrollState);
    _controller.dispose();
    super.dispose();
  }

  void _updateScrollState() {
    if (!mounted || !_controller.hasClients) return;
    final pos = _controller.position;
    final next = pos.maxScrollExtent > 2 && pos.pixels < pos.maxScrollExtent - 2;
    if (next != _canScrollRight) {
      setState(() => _canScrollRight = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scrollView = SingleChildScrollView(
      controller: _controller,
      scrollDirection: Axis.horizontal,
      child: widget.child,
    );
    if (!_canScrollRight) return scrollView;
    return ShaderMask(
      key: const ValueKey<String>('composer-pills-fade-mask'),
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        stops: <double>[0.0, 0.88, 1.0],
        colors: <Color>[Colors.white, Colors.white, Colors.transparent],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: scrollView,
    );
  }
}
