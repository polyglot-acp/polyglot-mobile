import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../chat_screen.dart';

/// Resolved mobile destination `(nodeId, sessionId)` for a tapped
/// [PolyglotSessionPortalTarget], or `null` when routing is safely suppressed.
typedef MobileSessionPortalDestination = ({String nodeId, String sessionId});

/// Navigable [PolyglotToolPresentation] paired with its resolved tap callback.
typedef ResolvedMobileSessionPortal = ({
  PolyglotToolPresentation presentation,
  ValueChanged<PolyglotSessionPortalTarget> onOpenPortal,
});

final RegExp _hubToolStatusSeparator = RegExp(r'[\s_-]+');

/// Normalizes an ACP / Hub tool status string for consistent comparison.
String normalizeHubToolStatus(String? raw) =>
    (raw ?? '').trim().toLowerCase().replaceAll(_hubToolStatusSeparator, '');

/// Returns `true` when [rawStatus] (raw or pre-normalized) denotes a terminal
/// failure or rejection.
bool isHubToolErrorStatus(String? rawStatus) {
  final norm = normalizeHubToolStatus(rawStatus);
  return norm == 'failed' ||
      norm == 'error' ||
      norm == 'rejected' ||
      norm == 'denied';
}

/// Returns `true` when [entry] is actively streaming, in progress, or pending.
bool isHubToolRunning(HubRemoteTranscriptEntry entry) {
  final norm = normalizeHubToolStatus(entry.status);
  return entry.isStreaming || norm == 'inprogress' || norm == 'pending';
}

/// Adapts a mobile [HubRemoteTranscriptEntry] into a shared
/// [PolyglotToolPresentation] from `polyglot_ui_kit` (`TD-004a` / `TD-004b`),
/// returning `null` for non-`tool_call` entries and 3rd-party / shell / file
/// tools.
PolyglotToolPresentation? presentHubTranscriptToolCall(
  HubRemoteTranscriptEntry entry,
) {
  if (entry.type != 'tool_call') return null;
  return PolyglotToolPresenter.present(
    title: entry.title ?? '',
    kind: entry.kind,
    rawInput: entry.rawInput,
    outputText: entry.output,
    hasDiffs: entry.diffs.isNotEmpty || entry.diffFiles.isNotEmpty,
    hasCommand: entry.command != null && entry.command!.trim().isNotEmpty,
    isFailed: isHubToolErrorStatus(entry.status),
  );
}

/// Routes a tapped [PolyglotSessionPortalTarget] across on-device local
/// sessions and connected Relay Hub remote desktop nodes on mobile.
///
/// Mirrors Desktop's `handleShellSessionPortalNavigation` safety invariants:
/// - Suppresses empty / branch-only targets (side branches render inline in
///   mobile `ChatScreen`).
/// - Suppresses dead portals targeting offline/disconnected relays, offline
///   peer nodes, or unknown peer node IDs.
/// - Normalizes self-node echoes ([kLocalPhoneNodeId] or the phone's paired
///   `deviceId`) back to the local on-device node.
/// - Supports uncached remote session fallback when a session on a connected
///   remote node falls outside the Relay Hub's cached inventory window.
/// - Suppresses redundant navigation to the currently open `(nodeId, sessionId)`.
MobileSessionPortalDestination? resolveMobileSessionPortalDestination({
  required PolyglotSessionPortalTarget target,
  required String currentNodeId,
  required String currentSessionId,
  required List<HubNodeInfo> nodes,
  required bool isRemoteConnected,
  String? localDeviceNodeId,
  bool Function(String nodeId, String sessionId)? hasCachedMirror,
}) {
  final sessionId = target.sessionId?.trim();
  if (sessionId == null || sessionId.isEmpty) return null;

  final rawNodeId = target.nodeId?.trim();
  final hasNode = rawNodeId != null && rawNodeId.isNotEmpty;
  final trimmedCurrentNode = currentNodeId.trim();
  final cleanLocalDeviceId = localDeviceNodeId?.trim();

  bool isSelfNodeAlias(String id) =>
      id == kLocalPhoneNodeId ||
      (cleanLocalDeviceId != null &&
          cleanLocalDeviceId.isNotEmpty &&
          id == cleanLocalDeviceId);

  bool isLocalNodeInfo(HubNodeInfo node) =>
      node.nodeId == kLocalPhoneNodeId || node.kind.toLowerCase() == 'local';

  final isExplicitSelf = hasNode && isSelfNodeAlias(rawNodeId);

  HubNodeInfo? localNode;
  for (final node in nodes) {
    if (isLocalNodeInfo(node)) {
      localNode = node;
      break;
    }
  }
  final localNodeKey = localNode?.nodeId ?? kLocalPhoneNodeId;

  bool hasLocalSession(String sid) =>
      (localNode != null && localNode.sessions.any((s) => s.id == sid)) ||
      (hasCachedMirror?.call(localNodeKey, sid) ?? false);

  bool canRouteRemoteNode(String id) {
    if (!isRemoteConnected || isSelfNodeAlias(id)) return false;
    for (final node in nodes) {
      if (node.nodeId == id && !isLocalNodeInfo(node) && node.online) {
        return true;
      }
    }
    return false;
  }

  String? findRemoteNodeForSession(String sid) {
    for (final node in nodes) {
      if (isLocalNodeInfo(node) || !canRouteRemoteNode(node.nodeId)) continue;
      if (node.sessions.any((s) => s.id == sid)) {
        return node.nodeId;
      }
    }
    return null;
  }

  String? resolvedNodeId;
  if (hasNode && !isExplicitSelf) {
    if (canRouteRemoteNode(rawNodeId)) {
      final hitNodeId = findRemoteNodeForSession(sessionId);
      if (hitNodeId == rawNodeId || !hasLocalSession(sessionId)) {
        resolvedNodeId = rawNodeId;
      } else {
        resolvedNodeId = localNodeKey;
      }
    } else if (hasLocalSession(sessionId)) {
      resolvedNodeId = localNodeKey;
    } else {
      return null;
    }
  } else if (hasLocalSession(sessionId)) {
    resolvedNodeId = localNodeKey;
  } else if (!isExplicitSelf) {
    final hitNodeId = findRemoteNodeForSession(sessionId);
    if (hitNodeId != null) {
      resolvedNodeId = hitNodeId;
    } else if (canRouteRemoteNode(trimmedCurrentNode)) {
      // Uncached remote session fallback when a session on the active remote
      // desktop node is outside the Relay Hub's inventory cache.
      resolvedNodeId = trimmedCurrentNode;
    }
  }

  if (resolvedNodeId == null) return null;

  final normalizedCurrentNode = isSelfNodeAlias(trimmedCurrentNode)
      ? localNodeKey
      : trimmedCurrentNode;
  if (resolvedNodeId == normalizedCurrentNode &&
      sessionId == currentSessionId.trim()) {
    return null;
  }

  return (nodeId: resolvedNodeId, sessionId: sessionId);
}

/// Resolves a mobile portal destination using live state from [controller].
MobileSessionPortalDestination? resolveMobileSessionPortalForController({
  required PdaController controller,
  required PolyglotSessionPortalTarget target,
  required String currentNodeId,
  required String currentSessionId,
}) => resolveMobileSessionPortalDestination(
  target: target,
  currentNodeId: currentNodeId,
  currentSessionId: currentSessionId,
  nodes: controller.nodes,
  isRemoteConnected: controller.isConnected,
  localDeviceNodeId: controller.settings.deviceId,
  hasCachedMirror: (nodeId, sessionId) =>
      controller.mirrorFor(nodeId, sessionId) != null,
);

MobileSessionPortalDestination? _resolveDestinationForChat(
  ChatScreen chat,
  PolyglotSessionPortalTarget target,
) => resolveMobileSessionPortalForController(
  controller: chat.controller,
  target: target,
  currentNodeId: chat.nodeId,
  currentSessionId: chat.sessionId,
);

/// Resolves the portal tap callback for a [PolyglotToolPresentation] without
/// requiring callers to thread a callback through `ChatScreen`.
///
/// Returns `null` when [presentation] has no navigable portal, or when using
/// the default mobile `ChatScreen` router and the target is currently
/// unreachable, branch-only, or points to the active session itself.
ValueChanged<PolyglotSessionPortalTarget>? resolveMobileSessionPortalCallback(
  BuildContext context, {
  required PolyglotToolPresentation presentation,
  ValueChanged<PolyglotSessionPortalTarget>? override,
}) {
  final target = presentation.portalTarget;
  if (!presentation.hasNavigablePortal || target == null) return null;
  if (override != null) return override;
  if (!target.hasSession) return null;
  final hostChat = context.findAncestorWidgetOfExactType<ChatScreen>();
  if (hostChat == null || _resolveDestinationForChat(hostChat, target) == null) {
    return null;
  }
  return (tapped) => openMobileSessionPortal(
    context,
    target: tapped,
    hostChat: hostChat,
  );
}

/// Returns the latest reachable session portal from [presentations] so
/// collapsed group headers and Room pills surface a live jump target without
/// letting dead or self-session portals shadow earlier reachable ones.
ResolvedMobileSessionPortal? resolveLatestMobileSessionPortal(
  BuildContext context, {
  required List<PolyglotToolPresentation?> presentations,
  ValueChanged<PolyglotSessionPortalTarget>? override,
}) {
  for (var i = presentations.length - 1; i >= 0; i--) {
    final presentation = presentations[i];
    if (presentation == null || !presentation.hasNavigablePortal) continue;
    final callback = resolveMobileSessionPortalCallback(
      context,
      presentation: presentation,
      override: override,
    );
    if (callback != null) {
      return (presentation: presentation, onOpenPortal: callback);
    }
  }
  return null;
}

/// Executes mobile session portal navigation from [hostChat] to [target],
/// subscribing and pushing a new [ChatScreen] when the resolved destination is
/// reachable and distinct from the currently open session.
bool openMobileSessionPortal(
  BuildContext context, {
  required PolyglotSessionPortalTarget target,
  ChatScreen? hostChat,
}) {
  if (!context.mounted) return false;
  final chat = hostChat ?? context.findAncestorWidgetOfExactType<ChatScreen>();
  if (chat == null) return false;

  final destination = _resolveDestinationForChat(chat, target);
  if (destination == null) return false;

  final navigator = Navigator.maybeOf(context);
  if (navigator == null) return false;

  final controller = chat.controller;
  controller.subscribeSession(destination.nodeId, destination.sessionId);
  unawaited(
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          controller: controller,
          nodeId: destination.nodeId,
          sessionId: destination.sessionId,
        ),
      ),
    ),
  );
  return true;
}
