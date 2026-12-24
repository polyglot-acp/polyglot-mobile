import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../project_folder_groups.dart';
import 'home_session_widgets.dart';
import 'liquid_spring_physics.dart';
import 'polyglot_surface_theme.dart';
import 'room_style.dart';

/// Editorial "Living Room" Home face for [NodesSessionsScreen].
///
/// Surfaces local and recent conversations with warm paper tones, generous
/// breathing room, and zero DevOps dashboard clutter, while keeping Studio
/// mission control accessible via the top pull-down lamp cord switch.
final class LivingRoomHome extends StatefulWidget {
  const LivingRoomHome({
    super.key,
    required this.controller,
    required this.roomStyle,
    required this.onToggleStudio,
    required this.onOpenSettings,
    required this.onOpenSession,
    required this.onNewChat,
    required this.onRefresh,
    required this.onOpenProviders,
  });

  final PdaController controller;
  final RoomStyle roomStyle;
  final VoidCallback onToggleStudio;
  final VoidCallback onOpenSettings;
  final void Function(String nodeId, String sessionId) onOpenSession;
  final VoidCallback? onNewChat;
  final Future<void> Function() onRefresh;
  final VoidCallback onOpenProviders;

  @override
  State<LivingRoomHome> createState() => _LivingRoomHomeState();
}

typedef _LivingRoomSessionItem = ({
  HubNodeInfo node,
  HubRemoteSession session,
  String title,
  DateTime? updatedAt,
  bool isActive,
  bool needsApproval,
  bool isError,
});

final class _LivingRoomHomeState extends State<LivingRoomHome> {
  bool? _remoteExpandedOverride;

  PdaController get _controller => widget.controller;

  static bool _isLocal(HubNodeInfo node) =>
      node.kind.trim().toLowerCase() == 'local' ||
      node.nodeId.trim() == kLocalPhoneNodeId;

  _LivingRoomSessionItem _projectSession(
    HubNodeInfo node,
    HubRemoteSession session,
  ) {
    final mirror = _controller.mirrorFor(node.nodeId, session.id);
    final resolved = _controller.resolveRunStatus(node.nodeId, session.id);
    final liveHeader = mirror?.header;

    final liveTitle = liveHeader?.title.trim();
    final title = (liveTitle != null && liveTitle.isNotEmpty)
        ? liveTitle
        : (session.title.trim().isEmpty
              ? 'Untitled conversation'
              : session.title.trim());

    final liveUpdatedAt = liveHeader?.updatedAt;
    final updatedAt =
        (liveUpdatedAt != null &&
            (session.updatedAt == null ||
                liveUpdatedAt.isAfter(session.updatedAt!)))
        ? liveUpdatedAt
        : session.updatedAt;

    final needsApproval =
        isSessionNeedsAction(session) ||
        (mirror != null && mirror.pendingApprovals.isNotEmpty) ||
        resolved.phase == PdaRunPhase.needsApproval;
    final isActive =
        !needsApproval && (isSessionRunning(session) || resolved.isActive);
    final isError =
        resolved.phase == PdaRunPhase.error || session.status == 'error';

    return (
      node: node,
      session: session,
      title: title,
      updatedAt: updatedAt,
      isActive: isActive,
      needsApproval: needsApproval,
      isError: isError,
    );
  }

  static int _compareItems(_LivingRoomSessionItem a, _LivingRoomSessionItem b) {
    final aTime = a.updatedAt?.millisecondsSinceEpoch ?? -1;
    final bTime = b.updatedAt?.millisecondsSinceEpoch ?? -1;
    if (aTime != bTime) return bTime.compareTo(aTime);
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = widget.roomStyle;
    final nodes = _controller.nodes;
    final connState = _controller.connectionState;
    final isLocalOnly = !_controller.isPaired && _controller.localOnlyMode;

    final localItems = <_LivingRoomSessionItem>[];
    final remoteItems = <_LivingRoomSessionItem>[];
    HubNodeInfo? localNode;

    for (final node in nodes) {
      if (_isLocal(node)) {
        localNode = node;
        for (final s in node.sessions) {
          localItems.add(_projectSession(node, s));
        }
      } else {
        for (final s in node.sessions) {
          remoteItems.add(_projectSession(node, s));
        }
      }
    }
    localItems.sort(_compareItems);
    remoteItems.sort(_compareItems);

    final anyActive =
        localItems.any((i) => i.isActive || i.needsApproval) ||
        remoteItems.any((i) => i.isActive || i.needsApproval);

    final isConnecting =
        !isLocalOnly && connState == HubRelayConnectionState.connecting;
    final isConnectionError =
        !isLocalOnly && connState == HubRelayConnectionState.error;
    final isOffline =
        !isLocalOnly &&
        nodes.isEmpty &&
        (connState == HubRelayConnectionState.disconnected ||
            connState == HubRelayConnectionState.error);

    final dotColor = isConnectionError
        ? colors.statusDanger
        : isConnecting
        ? style.accentWarm
        : (isOffline ||
              (!isLocalOnly &&
                  localNode == null &&
                  connState == HubRelayConnectionState.disconnected))
        ? style.inkMuted
        : style.accentWarm;

    final defaultSubtitle = isLocalOnly
        ? 'Ready'
        : switch (connState) {
            HubRelayConnectionState.connected =>
              nodes.length > 1 ? '${nodes.length} devices' : 'Ready',
            HubRelayConnectionState.connecting => 'Connecting…',
            HubRelayConnectionState.error => 'Reconnecting…',
            HubRelayConnectionState.disconnected =>
              localNode != null ? 'Ready on phone' : 'Offline',
          };
    final connectionHealthyOrLocal =
        isLocalOnly ||
        connState == HubRelayConnectionState.connected ||
        (localNode != null &&
            connState == HubRelayConnectionState.disconnected);
    final subtitle = connectionHealthyOrLocal
        ? style.text('home.subtitle', fallback: defaultSubtitle)
        : defaultSubtitle;
    final headerTitle = style.text('home.title', fallback: 'Polyglot');
    final newLabel = style.text('home.new_room', fallback: 'New');

    final remoteExpanded =
        _remoteExpandedOverride ?? (localItems.isEmpty && remoteItems.isNotEmpty);
    final surface = context.surfaceThemeFor(isRoomMode: true, roomStyle: style);

    return Scaffold(
      backgroundColor: surface.paperBackground,
      appBar: LiquidAppBarPullSwitch(
        key: const ValueKey<String>('home-room-pull-switch'),
        isRoomMode: true,
        idleColor: style.inkMuted,
        armedColor: colors.accentPrimary,
        beadHighlightColor: surface.paperBackground,
        onToggleMode: widget.onToggleStudio,
        child: AppBar(
          backgroundColor: surface.paperBackground,
          foregroundColor: surface.inkPrimary,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          titleSpacing: 18,
          title: Semantics(
            header: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.displayTitle(surface.inkPrimary),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatusDot(
                      color: dotColor,
                      size: 5.5,
                      pulsing: isConnecting || anyActive,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          surface.inkSecondary,
                          size: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            Semantics(
              button: true,
              label: 'Settings',
              child: IconButton(
                key: const ValueKey<String>('home-settings-button'),
                tooltip: 'Settings',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                icon: Icon(
                  Icons.settings_outlined,
                  size: 20,
                  color: surface.inkSecondary,
                ),
                onPressed: widget.onOpenSettings,
              ),
            ),
            const SizedBox(width: 6),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
              height: 1,
              thickness: 1,
              color: surface.hairlineBorder,
            ),
          ),
        ),
      ),
      floatingActionButton: widget.onNewChat == null
          ? null
          : Semantics(
              button: true,
              label: newLabel,
              child: Material(
                color: style.accentWarm,
                elevation: 2,
                shadowColor: Colors.black.withValues(alpha: 0.32),
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  key: const ValueKey<String>('living-room-new-button'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    unawaited(HapticFeedback.lightImpact());
                    widget.onNewChat!();
                  },
                  child: ExcludeSemantics(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.edit_outlined,
                              size: 17,
                              color: style.paperBg,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              newLabel,
                              style: PolyglotTypography.uiLabel(
                                style.paperBg,
                                size: 14,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
      body: RefreshIndicator(
        color: style.accentWarm,
        backgroundColor: style.cardBg,
        onRefresh: widget.onRefresh,
        child: (localItems.isEmpty && remoteItems.isEmpty)
            ? _buildEmptyState(
                context,
                style,
                localNode: localNode,
                isConnecting: isConnecting && nodes.isEmpty,
                isOffline: isOffline,
                isConnectionError: isConnectionError,
              )
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 96),
                children: [
                  for (var i = 0; i < localItems.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    _buildConversationTile(context, style, localItems[i]),
                  ],
                  if (remoteItems.isNotEmpty) ...[
                    if (localItems.isNotEmpty) const SizedBox(height: 18),
                    _buildRemoteSectionHeader(
                      context,
                      style,
                      count: remoteItems.length,
                      expanded: remoteExpanded,
                    ),
                    if (remoteExpanded) ...[
                      const SizedBox(height: 8),
                      for (var i = 0; i < remoteItems.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        _buildConversationTile(
                          context,
                          style,
                          remoteItems[i],
                          showNodeLabel: true,
                        ),
                      ],
                    ],
                  ],
                  if (style.hasFooterDecoration)
                    RoomFooterMark(roomStyle: style),
                ],
              ),
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    RoomStyle style, {
    required HubNodeInfo? localNode,
    required bool isConnecting,
    required bool isOffline,
    required bool isConnectionError,
  }) {
    final needsProvider = localNode != null && localNode.agents.isEmpty;
    final connErrorText = _controller.connectionError?.trim();

    if (isConnecting) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 84),
        children: [
          Center(
            child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.0,
                color: style.accentWarm,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Connecting…',
            textAlign: TextAlign.center,
            style: PolyglotTypography.heading(style.inkPrimary, size: 18),
          ),
          const SizedBox(height: 8),
          Text(
            'Reaching your devices quietly in the background.',
            textAlign: TextAlign.center,
            style: PolyglotTypography.body(
              style.inkSecondary,
              size: 14,
            ).copyWith(height: 1.55),
          ),
          if (style.hasFooterDecoration) RoomFooterMark(roomStyle: style),
        ],
      );
    }

    if (isOffline) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 72),
        children: [
          Text(
            isConnectionError ? 'Reconnecting…' : 'Offline',
            textAlign: TextAlign.center,
            style: PolyglotTypography.heading(style.inkPrimary, size: 19),
          ),
          const SizedBox(height: 10),
          Text(
            (connErrorText != null && connErrorText.isNotEmpty)
                ? connErrorText
                : 'Unable to reach your Relay Hub.',
            textAlign: TextAlign.center,
            style: PolyglotTypography.body(
              style.inkSecondary,
              size: 14,
            ).copyWith(height: 1.55),
          ),
          const SizedBox(height: 20),
          Center(
            child: OutlinedButton(
              key: const ValueKey<String>('living-room-reconnect-button'),
              style: OutlinedButton.styleFrom(
                foregroundColor: style.accentWarm,
                side: BorderSide(
                  color: style.accentWarm.withValues(alpha: 0.45),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 11,
                ),
              ),
              onPressed: () => unawaited(_controller.connect()),
              child: const Text('Reconnect'),
            ),
          ),
          if (style.hasFooterDecoration) RoomFooterMark(roomStyle: style),
        ],
      );
    }

    final noOnlineDevices = !needsProvider && widget.onNewChat == null;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 72),
      children: [
        Text(
          noOnlineDevices
              ? 'No online devices yet'
              : style.text('home.empty_title', fallback: 'A quiet room'),
          textAlign: TextAlign.center,
          style: PolyglotTypography.heading(style.inkPrimary, size: 19),
        ),
        const SizedBox(height: 10),
        Text(
          needsProvider
              ? style.text(
                  'home.empty_setup',
                  fallback:
                      'Connect a local assistant or switch to Studio to manage devices.',
                )
              : noOnlineDevices
              ? 'Pull down to refresh or switch to Studio to inspect paired nodes.'
              : style.text(
                  'home.empty_subtitle',
                  fallback: 'Start a fresh conversation whenever you are ready.',
                ),
          textAlign: TextAlign.center,
          style: PolyglotTypography.body(
            style.inkSecondary,
            size: 14,
          ).copyWith(height: 1.55),
        ),
        if (needsProvider) ...[
          const SizedBox(height: 20),
          Center(
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: style.accentWarm,
                side: BorderSide(
                  color: style.accentWarm.withValues(alpha: 0.45),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
              ),
              onPressed: widget.onOpenProviders,
              child: const Text('Set up assistant'),
            ),
          ),
        ],
        if (style.hasFooterDecoration) RoomFooterMark(roomStyle: style),
      ],
    );
  }

  Widget _buildRemoteSectionHeader(
    BuildContext context,
    RoomStyle style, {
    required int count,
    required bool expanded,
  }) {
    final sectionLabel = style.text(
      'home.remote_section',
      fallback: 'Remote workstations',
    );
    return Semantics(
      button: true,
      toggled: expanded,
      label: '$sectionLabel, $count conversation${count == 1 ? '' : 's'}',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey<String>('living-room-remote-toggle'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _remoteExpandedOverride = !expanded),
          child: ExcludeSemantics(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_right_rounded,
                      size: 17,
                      color: style.inkMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        sectionLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          style.inkSecondary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$count',
                      style: PolyglotTypography.uiLabel(
                        style.inkMuted,
                        size: 11.5,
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

  Widget _buildConversationTile(
    BuildContext context,
    RoomStyle style,
    _LivingRoomSessionItem item, {
    bool showNodeLabel = false,
  }) {
    final colors = context.colors;
    final relTime = formatCompactRelativeTime(item.updatedAt);
    final trailingLabel = item.isError
        ? 'Error'
        : item.needsApproval
        ? 'Approval'
        : item.isActive
        ? 'Active'
        : relTime;
    final trailingColor = item.isError
        ? colors.statusDanger
        : (item.isActive || item.needsApproval)
        ? style.accentWarm
        : style.inkMuted;
    final dotColor = item.isError
        ? colors.statusDanger
        : (item.isActive || item.needsApproval)
        ? style.accentWarm
        : style.inkMuted.withValues(alpha: 0.45);
    final canManage = _controller.canManageSession(item.node.nodeId);
    final semanticParts = <String>[
      item.title,
      if (showNodeLabel && item.node.name.trim().isNotEmpty)
        item.node.name.trim(),
      if (trailingLabel.isNotEmpty) trailingLabel,
    ];

    return Semantics(
      button: true,
      label: semanticParts.join(', '),
      onLongPressHint: canManage ? 'Session options' : null,
      child: Material(
        color: style.cardBg,
        borderRadius: BorderRadius.circular(style.cardRadius),
        child: InkWell(
          key: ValueKey<String>(
            'living-room-row-${item.node.nodeId}-${item.session.id}',
          ),
          borderRadius: BorderRadius.circular(style.cardRadius),
          splashColor: style.accentWarm.withValues(alpha: 0.08),
          highlightColor: style.accentWarm.withValues(alpha: 0.04),
          onTap: () => widget.onOpenSession(item.node.nodeId, item.session.id),
          onLongPress: canManage
              ? () => unawaited(
                  showHomeSessionActionsSheet(
                    context,
                    controller: _controller,
                    node: item.node,
                    session: item.session,
                    currentTitle: item.title,
                  ),
                )
              : null,
          child: ExcludeSemantics(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(style.cardRadius),
                border: Border.all(
                  color: item.isError
                      ? colors.statusDanger.withValues(alpha: 0.35)
                      : (item.isActive || item.needsApproval)
                      ? style.accentWarm.withValues(alpha: 0.28)
                      : style.hairlineColor,
                ),
              ),
              child: Row(
                children: [
                  StatusDot(
                    color: dotColor,
                    size: 6,
                    pulsing: item.isActive || item.needsApproval,
                    glow: item.isActive || item.needsApproval,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.body(
                            style.inkPrimary,
                            size: 15,
                            weight: FontWeight.w500,
                          ).copyWith(height: 1.35),
                        ),
                        if (showNodeLabel) ...[
                          const SizedBox(height: 2),
                          Text(
                            item.node.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              style.inkMuted,
                              size: 11.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (trailingLabel.isNotEmpty) ...[
                    const SizedBox(width: 12),
                    Text(
                      trailingLabel,
                      style: PolyglotTypography.uiLabel(
                        trailingColor,
                        size: 12,
                        weight: (item.isError ||
                                item.isActive ||
                                item.needsApproval)
                            ? FontWeight.w500
                            : FontWeight.w400,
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
  }
}
