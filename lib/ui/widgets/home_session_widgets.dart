import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../project_folder_groups.dart';
import 'aerospace_controls.dart';

export 'session_action_dialogs.dart';

/// Top-of-Home real-time search bar filtering sessions across nodes by title,
/// workspace, folder name, agent, or model.
final class HomeSearchBar extends StatelessWidget {
  const HomeSearchBar({
    super.key,
    required this.controller,
    required this.query,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      textField: true,
      label: 'Search sessions',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
        child: Container(
          decoration: BoxDecoration(
            color: c.bgSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(Icons.search_rounded, size: 18, color: c.textMuted),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const ValueKey<String>('home-search-field'),
                  controller: controller,
                  onChanged: onChanged,
                  style: PolyglotTypography.body(c.textPrimary, size: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Search chats, workspaces, or models…',
                    hintStyle: PolyglotTypography.body(c.textMuted, size: 13.5),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                  ),
                ),
              ),
              if (query.isNotEmpty)
                Semantics(
                  button: true,
                  label: 'Clear search',
                  child: IconButton(
                    key: const ValueKey<String>('home-search-clear'),
                    tooltip: 'Clear search',
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: c.textMuted,
                    ),
                    onPressed: onClear,
                  ),
                )
              else
                const SizedBox(width: 12),
            ],
          ),
        ),
      ),
    );
  }
}

/// Collapsible footer grouping empty `0`-session project folders per node so
/// active chats stay front and center.
final class EmptyWorkspacesFooter extends StatelessWidget {
  const EmptyWorkspacesFooter({
    super.key,
    required this.nodeId,
    required this.count,
    required this.expanded,
    required this.onToggle,
  });

  final String nodeId;
  final int count;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = 'Empty workspace${count == 1 ? '' : 's'} ($count)';
    return Semantics(
      button: true,
      label: expanded ? 'Hide $label' : 'Show $label',
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: c.bgSubtle.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.borderSubtle),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            key: ValueKey<String>('node-empty-folders-$nodeId'),
            borderRadius: BorderRadius.circular(10),
            onTap: onToggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_right_rounded,
                      size: 18,
                      color: c.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        label,
                        style: PolyglotTypography.uiLabel(
                          c.textMuted,
                          size: 12,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    Text(
                      expanded ? 'Hide' : 'Show',
                      style: PolyglotTypography.uiLabel(
                        c.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Calm Aerospace session row with neutral idle status dot, long-press and
/// overflow `...` actions, and accessible `Semantics`.
final class HomeSessionRow extends StatelessWidget {
  const HomeSessionRow({
    super.key,
    required this.controller,
    required this.node,
    required this.folder,
    required this.session,
    required this.onTap,
    required this.onMoreActions,
  });

  final PdaController controller;
  final HubNodeInfo node;
  final NodeProjectFolderGroup folder;
  final HubRemoteSession session;
  final VoidCallback onTap;
  final VoidCallback? onMoreActions;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final mirror = controller.mirrorFor(node.nodeId, session.id);
    final resolved = controller.resolveRunStatus(node.nodeId, session.id);
    final liveHeader = mirror?.header;

    final liveTitle = liveHeader?.title.trim();
    final effectiveTitle = (liveTitle != null && liveTitle.isNotEmpty)
        ? liveTitle
        : (session.title.trim().isEmpty
              ? 'Untitled session'
              : session.title.trim());

    final effectiveEntryCount = math.max(
      session.entryCount,
      math.max(liveHeader?.entryCount ?? 0, mirror?.entries.length ?? 0),
    );

    final liveModelLabel = liveHeader?.currentModelLabel?.trim();
    final effectiveModelLabel =
        (liveModelLabel != null && liveModelLabel.isNotEmpty)
        ? liveModelLabel
        : session.currentModelLabel;

    final liveUpdatedAt = liveHeader?.updatedAt;
    final effectiveUpdatedAt =
        (liveUpdatedAt != null &&
            (session.updatedAt == null ||
                liveUpdatedAt.isAfter(session.updatedAt!)))
        ? liveUpdatedAt
        : session.updatedAt;

    final needsAction =
        isSessionNeedsAction(session) ||
        (mirror != null && mirror.pendingApprovals.isNotEmpty) ||
        resolved.phase == PdaRunPhase.needsApproval;
    final isRunning =
        !needsAction && (isSessionRunning(session) || resolved.isActive);
    final isError =
        resolved.phase == PdaRunPhase.error || session.status == 'error';

    // Calm neutral idle dot; reserve high-contrast semantic dots strictly for
    // active, needsApproval, and error states.
    final dotColor = needsAction
        ? colors.accentPrimary
        : isRunning
        ? colors.accentSecondary
        : isError
        ? colors.statusDanger
        : colors.textMuted.withValues(alpha: 0.45);

    final metaParts = <String>[];
    if (effectiveModelLabel != null && effectiveModelLabel.isNotEmpty) {
      metaParts.add(effectiveModelLabel);
    } else if (session.agentId.isNotEmpty) {
      metaParts.add(session.agentId);
    }

    if (session.worktreeBranch != null &&
        session.worktreeBranch!.trim().isNotEmpty) {
      metaParts.add(session.worktreeBranch!.trim());
    } else {
      final workspaceLabel = formatCrossPlatformWorkspaceName(
        session.workspacePath,
      );
      if (folder.isGeneral) {
        if (workspaceLabel == 'Scratch') {
          metaParts.add('Scratch');
        }
      } else if (workspaceLabel.isNotEmpty &&
          workspaceLabel.toLowerCase() != folder.displayName.toLowerCase()) {
        metaParts.add(workspaceLabel);
      }
    }

    final relTime = formatCompactRelativeTime(effectiveUpdatedAt);
    if (relTime.isNotEmpty && !isRunning && !needsAction) {
      metaParts.add(relTime);
    }

    final statusSummary = needsAction
        ? 'Needs approval'
        : isRunning
        ? 'Running'
        : isError
        ? 'Error'
        : 'Idle';

    return Semantics(
      button: true,
      label: '$effectiveTitle, $statusSummary, $effectiveEntryCount messages',
      child: Material(
        color: needsAction
            ? colors.bgAccentSubtle.withValues(alpha: 0.24)
            : colors.bgElevated,
        child: InkWell(
          key: ValueKey<String>('session-row-${node.nodeId}-${session.id}'),
          splashColor: colors.bgHover,
          highlightColor: colors.bgHover.withValues(alpha: 0.45),
          onTap: onTap,
          onLongPress: onMoreActions,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(13, 10, 6, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          StatusDot(
                            color: dotColor,
                            size: 6.5,
                            pulsing: isRunning || needsAction,
                            glow: isRunning || needsAction,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              effectiveTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.body(
                                colors.textPrimary,
                                size: 13.5,
                                weight: FontWeight.w600,
                              ).copyWith(height: 1.3),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '$effectiveEntryCount',
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10.5,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const SizedBox(width: 15.5),
                          Expanded(
                            child: Text(
                              metaParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.textSecondary,
                                size: 10.5,
                              ),
                            ),
                          ),
                          if (needsAction) ...[
                            const SizedBox(width: 8),
                            const KbdBadge(
                              label: 'Needs approval',
                              highlight: true,
                            ),
                          ] else if (isRunning) ...[
                            const SizedBox(width: 8),
                            Text(
                              'Running',
                              style: PolyglotTypography.monoBadge(
                                colors.accentSecondary,
                                size: 10.5,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (onMoreActions != null)
                  Semantics(
                    button: true,
                    label: 'Session actions for $effectiveTitle',
                    child: IconButton(
                      key: ValueKey<String>(
                        'session-actions-${node.nodeId}-${session.id}',
                      ),
                      tooltip: 'Session actions',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 18,
                        color: colors.textMuted,
                      ),
                      onPressed: onMoreActions,
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.keyboard_arrow_right_rounded,
                      size: 18,
                      color: colors.textMuted,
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
