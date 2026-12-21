import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_branches.dart';

/// Compact Aerospace track bar rendered directly below the Chat AppBar when a
/// session has active or landed ADR 0007 side branches.
final class BranchTrackBar extends StatelessWidget {
  const BranchTrackBar({
    super.key,
    required this.branches,
    required this.activeBranchId,
    required this.busy,
    required this.onSelectBranch,
    required this.onLandBranch,
    required this.onPruneBranch,
    required this.onCancelBranch,
  });

  final List<PdaSideBranch> branches;
  final String? activeBranchId;
  final bool busy;
  final ValueChanged<String?> onSelectBranch;
  final ValueChanged<PdaSideBranch> onLandBranch;
  final ValueChanged<PdaSideBranch> onPruneBranch;
  final ValueChanged<PdaSideBranch> onCancelBranch;

  @override
  Widget build(BuildContext context) {
    final visible = branches.where((b) => !b.isDetached).toList(growable: false);
    if (visible.isEmpty) return const SizedBox.shrink();

    final colors = context.colors;
    PdaSideBranch? selected;
    if (activeBranchId != null) {
      for (final b in visible) {
        if (b.branchId == activeBranchId) {
          selected = b;
          break;
        }
      }
    }

    return Container(
      key: const ValueKey<String>('chat-branch-track-bar'),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        border: Border(bottom: BorderSide(color: colors.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              children: [
                _buildTrackChip(
                  colors,
                  key: const ValueKey<String>('branch-tab-main'),
                  label: 'Main',
                  icon: Icons.commit_rounded,
                  selected: selected == null,
                  dotColor: colors.statusOk,
                  pulsing: false,
                  onTap: () => onSelectBranch(null),
                ),
                for (final branch in visible) ...[
                  const SizedBox(width: 6),
                  _buildTrackChip(
                    colors,
                    key: ValueKey<String>('branch-tab-${branch.branchId}'),
                    label: branch.displayLabel,
                    icon: branch.isLanded
                        ? Icons.check_circle_outline_rounded
                        : Icons.call_split_rounded,
                    selected: selected?.branchId == branch.branchId,
                    dotColor: branch.isError
                        ? colors.statusDanger
                        : branch.isRunning
                        ? colors.accentSecondary
                        : branch.isLanded
                        ? colors.statusOk
                        : colors.accentPrimary,
                    pulsing: branch.isRunning,
                    onTap: () => onSelectBranch(branch.branchId),
                  ),
                ],
              ],
            ),
          ),
          if (selected != null) _buildSelectedActionsRow(colors, selected),
        ],
      ),
    );
  }

  Widget _buildTrackChip(
    PolyglotColors colors, {
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required Color dotColor,
    required bool pulsing,
    required VoidCallback onTap,
  }) {
    final fg = selected ? colors.accentPrimary : colors.textSecondary;
    final bg = selected ? colors.bgAccentSubtle : colors.bgCanvas;
    final border = selected
        ? colors.accentPrimary.withValues(alpha: 0.75)
        : colors.borderSubtle;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusDot(color: dotColor, size: 5.5, pulsing: pulsing),
              const SizedBox(width: 5),
              Icon(icon, size: 12.5, color: fg),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 136),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    fg,
                    size: 11.5,
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedActionsRow(
    PolyglotColors colors,
    PdaSideBranch branch,
  ) {
    final statusLabel = branch.isRunning
        ? 'Running'
        : branch.isError
        ? 'Error'
        : branch.isLanded
        ? (branch.hasUnlandedUpdates ? 'Landed · Updated' : 'Landed')
        : 'Active';
    final canLand =
        !busy && !branch.isRunning && (branch.isActive || branch.hasUnlandedUpdates);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 10, 6),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${branch.agentProfileId} · $statusLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.textMuted,
                size: 10.5,
              ),
            ),
          ),
          if (branch.isRunning)
            _buildActionButton(
              key: ValueKey<String>('branch-cancel-${branch.branchId}'),
              label: 'Stop',
              color: colors.statusDanger,
              onTap: busy ? null : () => onCancelBranch(branch),
            ),
          if (canLand)
            _buildActionButton(
              key: ValueKey<String>('branch-land-${branch.branchId}'),
              label: 'Land',
              color: colors.accentPrimary,
              onTap: () => onLandBranch(branch),
            ),
          if (!branch.isDetached)
            _buildActionButton(
              key: ValueKey<String>('branch-prune-${branch.branchId}'),
              label: 'Prune',
              color: colors.statusDanger,
              onTap: busy ? null : () => onPruneBranch(branch),
            ),
        ],
      ),
    );
  }

  Widget _buildActionButton({
    required Key key,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(
            onTap == null ? color.withValues(alpha: 0.4) : color,
            size: 10.5,
            weight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
