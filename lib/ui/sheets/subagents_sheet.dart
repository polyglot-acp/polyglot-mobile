import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_branches.dart';

/// Read-only bottom sheet displaying provider-managed [SubagentRecord]s and
/// their isolated transcript entries (`PLG-26` Mobile PoC).
final class SubagentsSheet extends StatefulWidget {
  const SubagentsSheet({
    super.key,
    required this.subagents,
    required this.allEntries,
  });

  final List<SubagentRecord> subagents;
  final List<HubRemoteTranscriptEntry> allEntries;

  /// Presents [SubagentsSheet] as a modal bottom sheet.
  static Future<void> show(
    BuildContext context, {
    required List<SubagentRecord> subagents,
    required List<HubRemoteTranscriptEntry> allEntries,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => SubagentsSheet(
      subagents: subagents,
      allEntries: allEntries,
    ),
  );

  @override
  State<SubagentsSheet> createState() => _SubagentsSheetState();
}

final class _SubagentsSheetState extends State<SubagentsSheet> {
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _selectedId = _pickDefaultId(widget.subagents);
  }

  static String? _pickDefaultId(List<SubagentRecord> subagents) {
    if (subagents.isEmpty) return null;
    for (final s in subagents.reversed) {
      if (s.status.isRunning) return s.id;
    }
    return subagents.last.id;
  }

  static Color _statusColor(PolyglotColors colors, SubagentStatus status) =>
      switch (status) {
        SubagentStatus.running => colors.accentPrimary,
        SubagentStatus.completed => colors.statusOk,
        SubagentStatus.failed => colors.statusDanger,
        SubagentStatus.idle || SubagentStatus.cancelled => colors.textMuted,
      };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final subagents = widget.subagents;
    final selected = subagents.isEmpty
        ? null
        : subagents.firstWhere(
            (s) => s.id == _selectedId,
            orElse: () => subagents.last,
          );
    final filtered = selected == null
        ? const <HubRemoteTranscriptEntry>[]
        : filterEntriesForSubagent(widget.allEntries, selected.id);

    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 8),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.borderSubtle,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
              child: Row(
                children: [
                  Icon(
                    Icons.hub_outlined,
                    size: 16,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Subagents (${subagents.length})',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 14,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    'Read-only',
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 10.5,
                    ),
                  ),
                ],
              ),
            ),
            if (subagents.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < subagents.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        _SubagentChip(
                          record: subagents[i],
                          selected: subagents[i].id == selected?.id,
                          statusColor: _statusColor(colors, subagents[i].status),
                          onTap: () =>
                              setState(() => _selectedId = subagents[i].id),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            Divider(
              height: 1,
              color: colors.borderSubtle.withValues(alpha: 0.35),
            ),
            Flexible(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: Text(
                          selected?.status.wireName ?? 'No subagent steps yet',
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 11.5,
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final e = filtered[index];
                        final headline = e.type == 'tool_call'
                            ? '${e.title ?? e.toolCallId ?? 'Tool'} (${e.status ?? 'running'})'
                            : e.type == 'thought'
                            ? (e.text.trim().isNotEmpty
                                  ? e.text.trim()
                                  : 'Thinking…')
                            : e.text.trim();
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: colors.bgCanvas.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: colors.borderSubtle.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.type,
                                style: PolyglotTypography.mono(
                                  colors.textMuted,
                                  size: 10,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                headline,
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _SubagentChip extends StatelessWidget {
  const _SubagentChip({
    required this.record,
    required this.selected,
    required this.statusColor,
    required this.onTap,
  });

  final SubagentRecord record;
  final bool selected;
  final Color statusColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? colors.accentPrimary.withValues(alpha: 0.16)
              : colors.bgCanvas.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? colors.accentPrimary.withValues(alpha: 0.48)
                : colors.borderSubtle.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: statusColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                record.displayLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  selected ? colors.textPrimary : colors.textSecondary,
                  size: 11.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            if (record.entryCount > 0) ...[
              const SizedBox(width: 5),
              Text(
                '${record.entryCount}',
                style: PolyglotTypography.mono(colors.textMuted, size: 10),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
