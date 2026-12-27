import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'knowledge_folder_sheet.dart';
import 'session_curation_sheet.dart';

export 'session_curation_sheet.dart' show showSessionCurationSheet;

/// Compact non-chat Curation Pill rendered in the Chat header (never inside
/// the conversation transcript as a synthetic chat bubble, `ADR 0016`, N6).
///
/// Displays the session's logical Topic Folder (or `Inbox`), subtle `userPinned`
/// indicator, up to 2 canonical tags, and an offline outbox sync badge when
/// local curation writes are queued awaiting Primary Authority reconnect.
final class SessionCurationPill extends StatelessWidget {
  const SessionCurationPill({
    super.key,
    required this.knowledgeService,
    required this.nodeId,
    required this.sessionId,
    required this.sessionTitle,
    required this.surface,
    required this.isRoomMode,
    this.onTap,
  });

  final MobileKnowledgeService knowledgeService;
  final String nodeId;
  final String sessionId;
  final String sessionTitle;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = isRoomMode ? palette.roomAccent : palette.studioAccent;

    return ListenableBuilder(
      listenable: knowledgeService,
      builder: (context, _) {
        final overlay = knowledgeService.findOverlayForSessionId(
          sessionId,
          preferredNodeId: nodeId,
        );
        final folder =
            (overlay?.folderId != null && overlay!.folderId!.trim().isNotEmpty)
            ? knowledgeService.getFolder(overlay.folderId!)
            : null;
        final folderLabel = folder?.name ?? 'Inbox';
        final isIsolated = folder?.policy.scope == FolderScope.isolated;
        final isPinned = overlay?.userPinned ?? false;
        final tagNames = (overlay?.topicTags ?? const <String>[])
            .map((id) => displayKnowledgeTagName(knowledgeService, id))
            .where((n) => n.isNotEmpty)
            .toList(growable: false);
        final pendingOutbox = knowledgeService.pendingOutboxCount;
        final hasDigest =
            overlay?.digestSummary != null &&
            overlay!.digestSummary!.trim().isNotEmpty;

        final visibleTags = tagNames.take(2).toList(growable: false);
        final extraTagCount = tagNames.length - visibleTags.length;

        final semanticParts = <String>[
          'Organize session',
          folderLabel,
          if (isPinned) 'Pinned',
          if (tagNames.isNotEmpty) tagNames.map((t) => '#$t').join(' '),
          if (pendingOutbox > 0) '$pendingOutbox queued for sync',
        ];

        return Semantics(
          button: true,
          label: semanticParts.join(', '),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 332, minHeight: 28),
            child: Material(
              color: surface.cardSurface.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                key: ValueKey<String>('session-curation-pill-$sessionId'),
                borderRadius: BorderRadius.circular(999),
                onTap:
                    onTap ??
                    () => unawaited(
                      showSessionCurationSheet(
                        context,
                        knowledgeService: knowledgeService,
                        nodeId: nodeId,
                        sessionId: sessionId,
                        sessionTitle: sessionTitle,
                      ),
                    ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: (folder != null || isPinned || tagNames.isNotEmpty)
                          ? accent.withValues(alpha: 0.42)
                          : surface.hairlineBorder.withValues(alpha: 0.55),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        folder == null
                            ? Icons.inbox_outlined
                            : (isIsolated
                                  ? Icons.lock_outline_rounded
                                  : Icons.hub_outlined),
                        size: 12,
                        color: folder != null ? accent : surface.inkMuted,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          folderLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            surface.inkPrimary,
                            size: 11.2,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (isPinned) ...[
                        const SizedBox(width: 5),
                        Icon(
                          Icons.push_pin_rounded,
                          key: const ValueKey<String>('curation-pill-pin-icon'),
                          size: 11,
                          color: accent,
                        ),
                      ],
                      if (visibleTags.isNotEmpty) ...[
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '${visibleTags.map((t) => '#$t').join(' ')}'
                            '${extraTagCount > 0 ? ' +$extraTagCount' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkyIslandTokens.monoStyle(
                              surface.inkSecondary,
                              size: 10.2,
                            ),
                          ),
                        ),
                      ] else if (hasDigest) ...[
                        const SizedBox(width: 5),
                        Icon(
                          Icons.notes_rounded,
                          size: 11,
                          color: surface.inkMuted,
                        ),
                      ],
                      if (pendingOutbox > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          key: const ValueKey<String>(
                            'curation-pill-outbox-badge',
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: palette.roomAccent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: palette.roomAccent.withValues(alpha: 0.55),
                              width: 0.65,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.cloud_upload_outlined,
                                size: 10,
                                color: palette.roomAccent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '$pendingOutbox',
                                style: SkyIslandTokens.monoStyle(
                                  palette.roomAccent,
                                  size: 9.4,
                                  weight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
