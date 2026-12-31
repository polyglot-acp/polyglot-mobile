import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_session_mirror.dart';
import '../widgets/chat_picker_sheets.dart';
import '../widgets/floating_island.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/room_style.dart';

const MethodChannel _kChatBrowserChannel = MethodChannel(
  'dev.polyglot.polyglot_mobile/browser',
);

/// Canonical status tint color shared across chat crown, composer, and banners.
Color chatStatusColor(PolyglotColors colors, PdaRunPhase phase) =>
    switch (phase) {
      PdaRunPhase.error || PdaRunPhase.disconnected => colors.statusDanger,
      PdaRunPhase.needsApproval ||
      PdaRunPhase.queuePaused ||
      PdaRunPhase.steering => colors.accentPrimary,
      PdaRunPhase.connecting ||
      PdaRunPhase.syncing ||
      PdaRunPhase.thinking ||
      PdaRunPhase.working ||
      PdaRunPhase.talking => colors.accentSecondary,
      PdaRunPhase.idle => colors.statusOk,
    };

/// Compact Top Crown alert badge shown ONLY for genuine attention states so
/// normal running/thinking turns keep full unobstructed title width.
String? chatCrownAlertBadgeText(PdaResolvedRunStatus resolvedStatus) =>
    switch (resolvedStatus.phase) {
      PdaRunPhase.error => 'Error',
      PdaRunPhase.disconnected => 'Offline',
      PdaRunPhase.needsApproval =>
        resolvedStatus.pendingApprovalCount > 1
            ? 'Approval (${resolvedStatus.pendingApprovalCount})'
            : 'Approval',
      PdaRunPhase.queuePaused => 'Paused',
      PdaRunPhase.idle ||
      PdaRunPhase.connecting ||
      PdaRunPhase.syncing ||
      PdaRunPhase.thinking ||
      PdaRunPhase.working ||
      PdaRunPhase.talking ||
      PdaRunPhase.steering => null,
    };

/// Only surface a compact attention card for actionable non-approval alerts
/// (`error`, `disconnected`, or an empty paused queue). Live thinking/working
/// status lives directly inside the solo composer.
bool shouldShowChatAttentionBanner(
  PdaResolvedRunStatus resolvedStatus, {
  required bool hasQueuedWork,
}) =>
    resolvedStatus.phase == PdaRunPhase.error ||
    resolvedStatus.phase == PdaRunPhase.disconnected ||
    (resolvedStatus.phase == PdaRunPhase.queuePaused && !hasQueuedWork);

/// Opens an external HTTP(S) URL via the native Android browser channel,
/// falling back to copying the link to the clipboard.
Future<void> openChatExternalUrl(BuildContext context, String rawUrl) async {
  final trimmed = rawUrl.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return;
  }
  try {
    await _kChatBrowserChannel.invokeMethod<bool>('openUrl', <String, Object?>{
      'url': uri.toString(),
    });
  } catch (_) {
    await Clipboard.setData(ClipboardData(text: uri.toString()));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Link copied to clipboard'),
        duration: Duration(seconds: 2),
      ),
    );
  }
}

/// Top pagination trigger shown at the oldest end of a reverse chat timeline.
final class ChatLoadEarlierButton extends StatelessWidget {
  const ChatLoadEarlierButton({
    super.key,
    required this.mirror,
    required this.onLoadEarlier,
  });

  final RemoteSessionMirror mirror;
  final VoidCallback onLoadEarlier;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Center(
        child: OutlinedButton(
          onPressed: mirror.loadingMoreBefore ? null : onLoadEarlier,
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.textSecondary,
            side: BorderSide(color: colors.borderSubtle),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
          child: mirror.loadingMoreBefore
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.accentPrimary,
                  ),
                )
              : Text(
                  mirror.loadMoreError != null
                      ? 'Retry loading earlier messages'
                      : 'Load earlier messages',
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12,
                  ),
                ),
        ),
      ),
    );
  }
}

/// Tap-to-retry banner rendered when session synchronization is paused.
final class ChatSyncPausedBanner extends StatelessWidget {
  const ChatSyncPausedBanner({super.key, required this.onResync});

  final VoidCallback onResync;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tint = chatStatusColor(colors, PdaRunPhase.queuePaused);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const ValueKey<String>('chat-sync-paused-banner'),
        borderRadius: BorderRadius.circular(12),
        onTap: onResync,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tint.withValues(alpha: 0.45)),
          ),
          child: Row(
            children: [
              StatusDot(color: tint, size: 6, pulsing: false),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '已暂停同步，点按重试',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.refresh_rounded,
                size: 14,
                color: colors.accentPrimary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact attention banner for actionable session states (`error`,
/// `disconnected`, or empty `queuePaused`).
final class ChatAttentionStatusCard extends StatelessWidget {
  const ChatAttentionStatusCard({
    super.key,
    required this.resolvedStatus,
    required this.onResync,
    required this.onResumeQueue,
  });

  final PdaResolvedRunStatus resolvedStatus;
  final VoidCallback onResync;
  final VoidCallback onResumeQueue;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tint = chatStatusColor(colors, resolvedStatus.phase);
    final detail = resolvedStatus.detail?.trim();
    final hasDetail = detail != null && detail.isNotEmpty;

    final cardContent = Container(
      key: const ValueKey<String>('chat-attention-status-card'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tint.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          StatusDot(color: tint, size: 6, pulsing: false),
          const SizedBox(width: 7),
          if (hasDetail) ...[
            Flexible(
              flex: 0,
              child: Text(
                resolvedStatus.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(tint, size: 10.5),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '· $detail',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
              ),
            ),
            if (resolvedStatus.phase == PdaRunPhase.error) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.open_in_full_rounded,
                size: 12,
                color: tint.withValues(alpha: 0.8),
              ),
            ],
          ] else
            Expanded(
              child: Text(
                resolvedStatus.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(tint, size: 10.5),
              ),
            ),
          if (resolvedStatus.phase == PdaRunPhase.disconnected)
            _ChatBannerAction(
              label: 'Resync',
              color: colors.accentPrimary,
              onTap: onResync,
            )
          else if (resolvedStatus.phase == PdaRunPhase.queuePaused)
            _ChatBannerAction(
              label: 'Resume',
              color: colors.accentPrimary,
              onTap: onResumeQueue,
            ),
        ],
      ),
    );

    if (!hasDetail) return cardContent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => unawaited(
        showChatStatusDetailSheet(
          context,
          statusLabel: resolvedStatus.label,
          tint: tint,
          detail: detail,
        ),
      ),
      child: cardContent,
    );
  }
}

final class _ChatBannerAction extends StatelessWidget {
  const _ChatBannerAction({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(color, size: 10.5),
        ),
      ),
    );
  }
}

/// Floating scroll-to-bottom orb hovering above the composer dock, driven by
/// [atBottomListenable] so crossing the bottom threshold never rebuilds outer
/// screen layers.
final class ChatScrollToBottomOrb extends StatelessWidget {
  const ChatScrollToBottomOrb({
    super.key,
    required this.atBottomListenable,
    required this.surface,
    required this.onScrollToBottom,
  });

  final ValueListenable<bool> atBottomListenable;
  final PolyglotSurfaceTheme surface;
  final VoidCallback onScrollToBottom;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: atBottomListenable,
      builder: (context, atBottom, _) => atBottom
          ? const SizedBox.shrink()
          : Semantics(
              button: true,
              label: 'Scroll to latest message',
              child: FloatingIsland(
                key: const ValueKey<String>('chat-scroll-to-bottom-orb'),
                borderRadius: BorderRadius.circular(999),
                padding: EdgeInsets.zero,
                elevation: 8.0,
                backgroundColor: surface.cardSurface,
                borderColor: surface.hairlineBorder,
                child: Material(
                  color: Colors.transparent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onScrollToBottom,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          Icons.arrow_downward_rounded,
                          size: 18,
                          color: surface.inkPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// Empty, loading, or subscribe-error fallback rendered when the chat timeline
/// has no visible items.
final class ChatTimelineEmptyState extends StatelessWidget {
  const ChatTimelineEmptyState({
    super.key,
    required this.mirror,
    required this.subscribeError,
    required this.isRoomMode,
    required this.roomStyle,
    required this.topClearance,
    required this.bottomClearance,
    required this.hasRawEntries,
    required this.showRoomFooter,
    required this.mainlineCount,
    required this.latestEntryId,
    required this.onRetrySubscribe,
  });

  final RemoteSessionMirror? mirror;
  final String? subscribeError;
  final bool isRoomMode;
  final RoomStyle roomStyle;
  final double topClearance;
  final double bottomClearance;
  final bool hasRawEntries;
  final bool showRoomFooter;
  final int mainlineCount;
  final String? latestEntryId;
  final VoidCallback onRetrySubscribe;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cleanSubError = subscribeError?.trim();
    final hasSubscribeError = cleanSubError != null && cleanSubError.isNotEmpty;
    final isLoading =
        !hasSubscribeError &&
        (mirror == null ||
            (mirror!.lastSeq == 0 && (mirror!.header?.entryCount ?? 0) > 0));
    return Center(
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(24, topClearance, 24, bottomClearance),
        child: hasSubscribeError
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 22,
                    color: colors.statusDanger,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    cleanSubError,
                    key: const ValueKey<String>('chat-subscribe-error-text'),
                    textAlign: TextAlign.center,
                    style: PolyglotTypography.body(
                      colors.statusDanger,
                      size: 13,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    key: const ValueKey<String>('chat-subscribe-retry-button'),
                    onPressed: onRetrySubscribe,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.accentPrimary,
                      side: BorderSide(color: colors.accentPrimary),
                    ),
                    child: const Text('Retry'),
                  ),
                ],
              )
            : isLoading
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: isRoomMode
                          ? roomStyle.accentWarm
                          : colors.accentPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Loading transcript…',
                    style: PolyglotTypography.uiLabel(
                      isRoomMode ? roomStyle.inkMuted : colors.textMuted,
                      size: 12.5,
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    (mirror?.isSubscribed ?? false)
                        ? (hasRawEntries
                              ? roomStyle.text(
                                  'room.filtered_empty',
                                  fallback: 'Background activity hidden.',
                                )
                              : (isRoomMode
                                    ? roomStyle.text(
                                        'room.empty_prompt',
                                        fallback: 'Begin a quiet conversation.',
                                      )
                                    : 'Tap the top dial for model, effort, or permissions and start typing.'))
                        : 'Subscribing to remote session…',
                    textAlign: TextAlign.center,
                    style: PolyglotTypography.body(
                      isRoomMode ? roomStyle.inkMuted : colors.textMuted,
                      size: 14,
                    ),
                  ),
                  if (showRoomFooter)
                    RoomFooterMark(
                      roomStyle: roomStyle,
                      activityPulseCount: mainlineCount,
                      lastEntryId: latestEntryId,
                    ),
                ],
              ),
      ),
    );
  }
}
