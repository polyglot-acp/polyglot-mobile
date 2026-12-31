import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/transcript_entry_lifecycle.dart';

/// Compact collapsible timeline capsule rendering one ADR 0019 host maintenance
/// turn (`turnMeta.presentation == 'pill'`) grouped by `hostTurnId`.
///
/// Designed for narrow mobile viewports (`360x792dp`) with zero overflow: the
/// single-line header ellipsizes long labels while keeping status, count, and
/// toggle affordance legible, and expands inline on tap to inspect the
/// contained maintenance trace.
final class HostTurnPillCard extends StatefulWidget {
  const HostTurnPillCard({
    super.key,
    required this.hostTurnId,
    required this.turnMeta,
    required this.entries,
    required this.buildEntryCard,
    this.isExpanded,
    this.onExpandedChanged,
  });

  final String hostTurnId;
  final HostTurnMeta turnMeta;
  final List<HubRemoteTranscriptEntry> entries;
  final Widget Function(HubRemoteTranscriptEntry entry) buildEntryCard;
  final bool? isExpanded;
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<HostTurnPillCard> createState() => _HostTurnPillCardState();
}

final class _HostTurnPillCardState extends State<HostTurnPillCard> {
  bool _localExpanded = false;

  bool get _expanded => widget.isExpanded ?? _localExpanded;

  void _toggle() {
    final next = !_expanded;
    widget.onExpandedChanged?.call(next);
    if (widget.isExpanded == null) {
      setState(() => _localExpanded = next);
    }
  }

  static IconData _resolveIcon(String? token) =>
      switch (token?.trim().toLowerCase()) {
        'sparkle' || 'sparkles' || 'distill' || 'auto_awesome' =>
          Icons.auto_awesome_outlined,
        'tag' || 'folder' || 'taxonomy' => Icons.label_outline_rounded,
        'sync' || 'refresh' => Icons.sync_rounded,
        'title' || 'edit' => Icons.title_rounded,
        'summary' || 'handoff' => Icons.summarize_outlined,
        _ => Icons.tune_rounded,
      };

  bool get _isRunning => widget.entries.any(isTranscriptEntryActive);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pillMeta = widget.turnMeta.pillMeta;
    final label = (pillMeta != null && pillMeta.label.trim().isNotEmpty)
        ? pillMeta.label.trim()
        : 'Host maintenance';
    final running = _isRunning;
    final icon = _resolveIcon(pillMeta?.icon);
    final accent = running ? c.accentPrimary : c.textMuted;

    return Container(
      key: ValueKey<String>('host-turn-pill-${widget.hostTurnId}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: c.bgSubtle.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: running
              ? c.accentPrimary.withValues(alpha: 0.45)
              : c.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: ValueKey<String>('host-turn-pill-toggle-${widget.hostTurnId}'),
            borderRadius: BorderRadius.circular(10),
            onTap: _toggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  if (running)
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        valueColor: AlwaysStoppedAnimation<Color>(accent),
                      ),
                    )
                  else
                    Icon(icon, size: 14, color: accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        running ? c.textPrimary : c.textSecondary,
                        size: 12.2,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: c.bgHover,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${widget.entries.length}',
                      style: PolyglotTypography.mono(
                        c.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: c.textMuted,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            Divider(height: 1, thickness: 1, color: c.borderSubtle),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < widget.entries.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    widget.buildEntryCard(widget.entries[i]),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
