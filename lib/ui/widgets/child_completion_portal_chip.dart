import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'polyglot_session_portal.dart';

/// Lightweight 1-line semantic completion portal chip rendered inline inside
/// `ChatScreen` when an `orchestration.child_completed` event arrives
/// (`TD-002b`).
///
/// - Never steals composer focus or auto-navigates away from the active chat.
/// - Tapping navigates directly to the completed child session/node via
///   [openMobileSessionPortal] when reachable and distinct from the active
///   session.
/// - Internal self-session subagent completions render unobtrusively without a
///   dead jump affordance.
final class ChildCompletionPortalChip extends StatelessWidget {
  const ChildCompletionPortalChip({
    super.key,
    required this.notice,
    required this.controller,
    required this.currentNodeId,
    required this.currentSessionId,
    this.onOpenPortal,
  });

  final PdaChildCompletionNotice notice;
  final PdaController controller;
  final String currentNodeId;
  final String currentSessionId;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenPortal;

  String _resolveNodeCue() {
    final selfHubId = controller.settings.deviceId.trim();
    final lookupId =
        (selfHubId.isNotEmpty && notice.sourceNodeId == selfHubId)
        ? kLocalPhoneNodeId
        : notice.sourceNodeId;
    final node = controller.nodeById(lookupId);
    if (node != null && node.name.trim().isNotEmpty) {
      return node.name.trim();
    }
    return lookupId == kLocalPhoneNodeId ? 'This Phone' : notice.sourceNodeId;
  }

  (IconData icon, Color tint, String statusWord) _statusVisual(
    SkyIslandPalette palette,
  ) => switch (notice.status) {
    'failed' => (Icons.error_outline_rounded, palette.dangerAccent, 'failed'),
    'cancelled' => (Icons.cancel_outlined, palette.inkMuted, 'cancelled'),
    _ => (
      Icons.check_circle_outline_rounded,
      palette.confirmAccent,
      'completed',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final (icon, tint, statusWord) = _statusVisual(palette);
    final nodeCue = _resolveNodeCue();
    final target = PolyglotSessionPortalTarget(
      sessionId: notice.childSessionId,
      nodeId: notice.sourceNodeId,
    );
    final destination = notice.isInternalSelfLoop
        ? null
        : resolveMobileSessionPortalDestination(
            target: target,
            currentNodeId: currentNodeId,
            currentSessionId: currentSessionId,
            nodes: controller.nodes,
            isRemoteConnected: controller.isConnected,
            localDeviceNodeId: controller.settings.deviceId,
            hasCachedMirror: (nodeId, sessionId) =>
                controller.mirrorFor(nodeId, sessionId) != null,
          );
    final canNavigate =
        !notice.isInternalSelfLoop &&
        (onOpenPortal != null || destination != null);

    void handleTap() {
      if (!canNavigate) return;
      HapticFeedback.selectionClick();
      if (onOpenPortal != null) {
        onOpenPortal!(target);
      } else {
        openMobileSessionPortal(context, target: target);
      }
    }

    final titleText = notice.displayTitle;
    final chipBody = SkyIslandSurface(
      altitude: SkyIslandAltitude.anchoredChrome,
      radius: 999.0,
      accentColor: tint,
      rimStrength: canNavigate
          ? SkyIslandTokens.rimStrengthResting
          : SkyIslandTokens.rimStrengthResting * 0.65,
      skylightTint: SkyIslandTokens.skylightTintDefault * 0.6,
      showUndersideLip: false,
      padding: const EdgeInsets.symmetric(
        horizontal: SkyIslandTokens.spaceMd,
        vertical: 7.0,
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
              notice.isInternalSelfLoop ? statusWord : nodeCue,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SkyIslandTokens.monoStyle(
                palette.inkSecondary,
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
    );

    return Padding(
      key: ValueKey<String>(
        'child-completion-chip-${notice.childSessionId}',
      ),
      padding: const EdgeInsets.symmetric(vertical: SkyIslandTokens.spaceXxs),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          button: canNavigate,
          label: canNavigate
              ? '$titleText $statusWord on $nodeCue, tap to open session'
              : '$titleText $statusWord',
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40.0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: 1.0,
              child: canNavigate
                  ? Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: ValueKey<String>(
                          'child-completion-tap-${notice.childSessionId}',
                        ),
                        borderRadius: BorderRadius.circular(999.0),
                        onTap: handleTap,
                        child: chipBody,
                      ),
                    )
                  : chipBody,
            ),
          ),
        ),
      ),
    );
  }
}
