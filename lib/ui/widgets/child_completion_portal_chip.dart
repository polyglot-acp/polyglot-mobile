import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'polyglot_session_portal.dart';

/// Compact semantic completion portal chip rendered inline inside `ChatScreen`
/// for persisted `type: "child_completion"` transcript entries (and as a
/// compatibility fallback for live `orchestration.child_completed` notices from
/// older daemons).
///
/// - Never steals composer focus or auto-navigates away from the active chat.
/// - Displays status, `childTitle ?? childSessionId`, and the node name
///   resolved from `sourceNodeId`.
/// - Tapping the main chip body navigates directly to the completed child
///   session/node via [openMobileSessionPortal] when reachable and distinct
///   from the active session.
/// - Supports cleanly viewing/expanding optional `summary` or `error` detail
///   inline without overflowing narrow 360dp viewports.
final class ChildCompletionPortalChip extends StatefulWidget {
  const ChildCompletionPortalChip({
    super.key,
    required this.notice,
    this.controller,
    this.currentNodeId = '',
    this.currentSessionId = '',
    this.onOpenPortal,
  });

  final PdaChildCompletionNotice notice;
  final PdaController? controller;
  final String currentNodeId;
  final String currentSessionId;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenPortal;

  @override
  State<ChildCompletionPortalChip> createState() =>
      _ChildCompletionPortalChipState();
}

final class _ChildCompletionPortalChipState
    extends State<ChildCompletionPortalChip> {
  bool _expanded = false;

  String _resolveNodeCue() {
    final controller = widget.controller;
    final sourceNodeId = widget.notice.sourceNodeId.trim();
    if (sourceNodeId.isEmpty) return '';
    if (controller == null) {
      return sourceNodeId == kLocalPhoneNodeId ? 'This Phone' : sourceNodeId;
    }
    final resolved = resolveMobileNodeName(controller, sourceNodeId);
    if (resolved != null && resolved.isNotEmpty) {
      return resolved;
    }
    return sourceNodeId == kLocalPhoneNodeId ? 'This Phone' : sourceNodeId;
  }

  (IconData icon, Color tint, String statusWord, String statusLabel)
  _statusVisual(SkyIslandPalette palette) => switch (widget.notice.status) {
    'failed' => (
      Icons.error_outline_rounded,
      palette.dangerAccent,
      'failed',
      'Failed',
    ),
    'cancelled' => (
      Icons.cancel_outlined,
      palette.inkMuted,
      'cancelled',
      'Cancelled',
    ),
    _ => (
      Icons.check_circle_outline_rounded,
      palette.confirmAccent,
      'completed',
      'Completed',
    ),
  };

  void _toggleExpanded() {
    HapticFeedback.selectionClick();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    final palette = SkyIslandPalette.of(context);
    final (icon, tint, statusWord, statusLabel) = _statusVisual(palette);
    final nodeCue = _resolveNodeCue();
    final detailText = notice.detailText;
    final hasDetail = detailText.isNotEmpty;
    final cleanChildId = notice.childSessionId.trim();
    final hasNavigableTargetId = cleanChildId.isNotEmpty;
    final keyScope = (notice.entryId?.trim().isNotEmpty ?? false)
        ? notice.entryId!.trim()
        : cleanChildId;
    final target = PolyglotSessionPortalTarget(
      sessionId: cleanChildId,
      nodeId: notice.sourceNodeId,
    );
    final controller = widget.controller;
    final destination =
        (!hasNavigableTargetId ||
            notice.isInternalSelfLoop ||
            controller == null)
        ? null
        : resolveMobileSessionPortalForController(
            controller: controller,
            target: target,
            currentNodeId: widget.currentNodeId,
            currentSessionId: widget.currentSessionId,
          );
    final canNavigate =
        hasNavigableTargetId &&
        !notice.isInternalSelfLoop &&
        (widget.onOpenPortal != null || destination != null);

    void handlePrimaryTap() {
      if (canNavigate) {
        HapticFeedback.selectionClick();
        if (widget.onOpenPortal != null) {
          widget.onOpenPortal!(target);
        } else {
          openMobileSessionPortal(context, target: target);
        }
      } else if (hasDetail) {
        _toggleExpanded();
      }
    }

    final liveResolvedTitle =
        (notice.childTitle?.trim().isEmpty ?? true) &&
            controller != null &&
            hasNavigableTargetId
        ? resolveMobileSessionTitle(
            controller,
            cleanChildId,
            preferredNodeId: notice.sourceNodeId,
          )
        : null;
    final titleText = (liveResolvedTitle != null && liveResolvedTitle.isNotEmpty)
        ? liveResolvedTitle
        : notice.displayTitle;
    final subtitleText = notice.isInternalSelfLoop || nodeCue.isEmpty
        ? statusWord
        : (notice.status == 'completed'
              ? nodeCue
              : '$statusWord · $nodeCue');
    final isExpandedWithDetail = _expanded && hasDetail;
    final surfaceRadius = isExpandedWithDetail ? 16.0 : 999.0;

    final primaryContent = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44.0),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          SkyIslandTokens.spaceMd,
          SkyIslandTokens.spaceXs,
          hasDetail ? SkyIslandTokens.spaceSm : SkyIslandTokens.spaceMd,
          SkyIslandTokens.spaceXs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: SkyIslandTokens.iconSizeSm, color: tint),
            const SizedBox(width: SkyIslandTokens.spaceXs),
            Flexible(
              flex: 3,
              child: Text(
                titleText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(
                  palette.inkPrimary,
                  size: SkyIslandTokens.textLabel,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: SkyIslandTokens.spaceXs),
            Text(
              '·',
              style: SkyIslandTokens.monoStyle(
                palette.inkMuted,
                size: SkyIslandTokens.textCaption,
              ),
            ),
            const SizedBox(width: SkyIslandTokens.spaceXs),
            Flexible(
              flex: 2,
              child: Text(
                subtitleText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(
                  notice.status == 'failed'
                      ? palette.dangerAccent
                      : palette.inkSecondary,
                  size: SkyIslandTokens.textCaption,
                  weight: FontWeight.w500,
                ),
              ),
            ),
            if (canNavigate) ...[
              const SizedBox(width: SkyIslandTokens.spaceXs),
              Icon(
                Icons.north_east_rounded,
                size: SkyIslandTokens.iconSizeSm,
                color: tint,
              ),
            ],
          ],
        ),
      ),
    );

    final primaryBorderRadius = hasDetail
        ? BorderRadius.only(
            topLeft: Radius.circular(surfaceRadius),
            bottomLeft: Radius.circular(
              isExpandedWithDetail ? 0.0 : surfaceRadius,
            ),
          )
        : BorderRadius.circular(surfaceRadius);

    final primaryWidget = (canNavigate || hasDetail)
        ? Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey<String>('child-completion-tap-$keyScope'),
              borderRadius: primaryBorderRadius,
              onTap: handlePrimaryTap,
              child: primaryContent,
            ),
          )
        : primaryContent;

    final headerRow = Row(
      mainAxisSize: isExpandedWithDetail ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (isExpandedWithDetail)
          Expanded(child: primaryWidget)
        else
          Flexible(child: primaryWidget),
        if (hasDetail) ...[
          Container(
            width: 1.0,
            height: 18.0,
            color: palette.inkMuted.withValues(alpha: 0.22),
          ),
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey<String>('child-completion-detail-toggle-$keyScope'),
              borderRadius: BorderRadius.only(
                topRight: Radius.circular(surfaceRadius),
                bottomRight: Radius.circular(
                  isExpandedWithDetail ? 0.0 : surfaceRadius,
                ),
              ),
              onTap: _toggleExpanded,
              child: Semantics(
                button: true,
                label: _expanded
                    ? 'Hide completion details'
                    : 'Show completion details',
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 44.0,
                    minHeight: 44.0,
                  ),
                  child: Center(
                    child: Icon(
                      _expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: SkyIslandTokens.iconSizeSm + 2,
                      color: palette.inkSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );

    final chipBody = SkyIslandSurface(
      altitude: SkyIslandAltitude.anchoredChrome,
      radius: surfaceRadius,
      accentColor: tint,
      rimStrength: canNavigate
          ? SkyIslandTokens.rimStrengthResting
          : SkyIslandTokens.rimStrengthSubtle,
      skylightTint: SkyIslandTokens.skylightTintSubtle,
      showUndersideLip: false,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: isExpandedWithDetail
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.start,
        children: [
          headerRow,
          if (isExpandedWithDetail)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: palette.inkMuted.withValues(alpha: 0.16),
                  ),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  SkyIslandTokens.spaceMd,
                  SkyIslandTokens.spaceXs + 2,
                  SkyIslandTokens.spaceMd,
                  SkyIslandTokens.spaceSm + 2,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      statusLabel,
                      style: SkyIslandTokens.monoStyle(
                        tint,
                        size: SkyIslandTokens.textCaption,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      detailText,
                      key: ValueKey<String>(
                        'child-completion-detail-$keyScope',
                      ),
                      softWrap: true,
                      style: PolyglotTypography.body(
                        notice.isErrorDetail
                            ? palette.dangerAccent
                            : palette.inkSecondary,
                        size: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );

    return Padding(
      key: ValueKey<String>('child-completion-chip-$keyScope'),
      padding: const EdgeInsets.symmetric(vertical: SkyIslandTokens.spaceXxs),
      child: Semantics(
        button: canNavigate || hasDetail,
        label: canNavigate
            ? '$titleText $statusWord on $nodeCue, tap to open session'
            : '$titleText $statusWord',
        child: isExpandedWithDetail
            ? chipBody
            : Align(
                alignment: AlignmentDirectional.centerStart,
                child: chipBody,
              ),
      ),
    );
  }
}
