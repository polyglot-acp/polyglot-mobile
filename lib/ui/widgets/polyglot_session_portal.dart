import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/local_acpd_service.dart';
import '../../state/pda_controller.dart';
import '../chat_screen.dart';
import '../knowledge/knowledge_jump_breadcrumb.dart';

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

const Set<String> _kPlaceholderSessionTitles = <String>{
  'new session',
  'untitled',
  'untitled session',
  'untitled conversation',
  'local session',
  'remote session',
};

String? _cleanResolvedSessionTitle(String? raw, {required String sessionId}) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  if (trimmed == sessionId) return null;
  if (_kPlaceholderSessionTitles.contains(trimmed.toLowerCase())) {
    return null;
  }
  return trimmed;
}

/// Resolves a human-readable live session title for [sessionId] from
/// [controller]'s cached session mirrors and live node session headers,
/// ignoring empty or generic placeholder titles so callers can cleanly fall
/// back to [formatPolyglotShortId].
String? resolveMobileSessionTitle(
  PdaController controller,
  String sessionId, {
  String? preferredNodeId,
}) {
  final cleanSessionId = sessionId.trim();
  if (cleanSessionId.isEmpty) return null;

  final cleanPreferredNode = preferredNodeId?.trim();
  if (cleanPreferredNode != null && cleanPreferredNode.isNotEmpty) {
    final preferredMirrorTitle = _cleanResolvedSessionTitle(
      controller.mirrorFor(cleanPreferredNode, cleanSessionId)?.header?.title,
      sessionId: cleanSessionId,
    );
    if (preferredMirrorTitle != null) return preferredMirrorTitle;

    final preferredNode = controller.nodeById(cleanPreferredNode);
    if (preferredNode != null) {
      for (final session in preferredNode.sessions) {
        if (session.id == cleanSessionId) {
          final resolved = _cleanResolvedSessionTitle(
            session.title,
            sessionId: cleanSessionId,
          );
          if (resolved != null) return resolved;
        }
      }
    }
  }

  for (final mirror in controller.mirrorStore.mirrors.values) {
    if (mirror.sessionId != cleanSessionId) continue;
    final resolved = _cleanResolvedSessionTitle(
      mirror.header?.title,
      sessionId: cleanSessionId,
    );
    if (resolved != null) return resolved;
  }

  for (final node in controller.nodes) {
    for (final session in node.sessions) {
      if (session.id != cleanSessionId) continue;
      final resolved = _cleanResolvedSessionTitle(
        session.title,
        sessionId: cleanSessionId,
      );
      if (resolved != null) return resolved;
    }
  }

  return null;
}

/// Resolves a friendly node display name for [nodeId] from [controller]'s live
/// node inventory and local device metadata, returning `null` when unknown so
/// callers can fall back to [formatPolyglotShortId].
String? resolveMobileNodeName(PdaController controller, String nodeId) {
  final cleanNodeId = nodeId.trim();
  if (cleanNodeId.isEmpty) return null;

  final selfHubId = controller.settings.deviceId.trim();
  final isSelfAlias =
      cleanNodeId == kLocalPhoneNodeId ||
      (selfHubId.isNotEmpty && cleanNodeId == selfHubId);

  if (isSelfAlias) {
    for (final node in controller.nodes) {
      if (node.nodeId == kLocalPhoneNodeId ||
          node.kind.toLowerCase() == 'local') {
        final name = node.name.trim();
        if (name.isNotEmpty) return name;
      }
    }
    final localNodeName = controller.localNode?.name.trim() ?? '';
    if (localNodeName.isNotEmpty) return localNodeName;
    final deviceName = controller.settings.deviceName.trim();
    if (deviceName.isNotEmpty) return deviceName;
    return kLocalPhoneNodeName;
  }

  final direct = controller.nodeById(cleanNodeId);
  if (direct != null && direct.name.trim().isNotEmpty) {
    return direct.name.trim();
  }
  for (final node in controller.nodes) {
    if (node.nodeId == cleanNodeId && node.name.trim().isNotEmpty) {
      return node.name.trim();
    }
  }
  return null;
}

/// Resolves the best display title for an origin session pushed onto the
/// universal cross-session return stack.
String resolveMobileReturnOriginTitle(
  PdaController controller, {
  required String nodeId,
  required String sessionId,
  String? explicitTitle,
}) {
  final cleanExplicit = explicitTitle?.trim();
  if (cleanExplicit != null && cleanExplicit.isNotEmpty) {
    return cleanExplicit;
  }
  final resolved = resolveMobileSessionTitle(
    controller,
    sessionId,
    preferredNodeId: nodeId,
  );
  if (resolved != null) return resolved;
  final rawMirrorTitle = controller
      .mirrorFor(nodeId, sessionId)
      ?.header
      ?.title
      .trim();
  if (rawMirrorTitle != null && rawMirrorTitle.isNotEmpty) {
    return rawMirrorTitle;
  }
  final cleanSessionId = sessionId.trim();
  if (cleanSessionId.isNotEmpty) {
    return formatPolyglotShortId(cleanSessionId);
  }
  return controller.isLocalNode(nodeId) ? 'Local Session' : 'Remote Session';
}

/// Returns the enclosing [ChatScreen]'s [PdaController], or `null` when called
/// outside a [ChatScreen] subtree.
PdaController? resolveHostChatController(BuildContext context) =>
    context.findAncestorWidgetOfExactType<ChatScreen>()?.controller;

/// Adapts a mobile [HubRemoteTranscriptEntry] into a shared
/// [PolyglotToolPresentation] from `polyglot_ui_kit` (`TD-004a` / `TD-004b`),
/// returning `null` for non-`tool_call` entries and 3rd-party / shell / file
/// tools.
///
/// When [controller] (or explicit [sessionTitleResolver] / [nodeNameResolver])
/// is provided, Session MCP portals resolve live session titles and friendly
/// node names before falling back to [formatPolyglotShortId].
PolyglotToolPresentation? presentHubTranscriptToolCall(
  HubRemoteTranscriptEntry entry, {
  PdaController? controller,
  String? Function(String sessionId)? sessionTitleResolver,
  String? Function(String nodeId)? nodeNameResolver,
}) {
  if (entry.type != 'tool_call') return null;
  final effectiveTitleResolver =
      sessionTitleResolver ??
      (controller != null
          ? (String sid) => resolveMobileSessionTitle(controller, sid)
          : null);
  final effectiveNodeResolver =
      nodeNameResolver ??
      (controller != null
          ? (String nid) => resolveMobileNodeName(controller, nid)
          : null);
  return PolyglotToolPresenter.present(
    title: entry.title ?? '',
    kind: entry.kind,
    rawInput: entry.rawInput,
    outputText: entry.output,
    hasDiffs: entry.diffs.isNotEmpty || entry.diffFiles.isNotEmpty,
    hasCommand: entry.command != null && entry.command!.trim().isNotEmpty,
    isFailed: isHubToolErrorStatus(entry.status),
    sessionTitleResolver: effectiveTitleResolver,
    nodeNameResolver: effectiveNodeResolver,
  );
}

/// Convenience wrapper around [presentHubTranscriptToolCall] that discovers
/// the enclosing [ChatScreen]'s [PdaController] from [context].
PolyglotToolPresentation? presentHubTranscriptToolCallInContext(
  BuildContext context,
  HubRemoteTranscriptEntry entry, {
  PdaController? controller,
  String? Function(String sessionId)? sessionTitleResolver,
  String? Function(String nodeId)? nodeNameResolver,
}) => presentHubTranscriptToolCall(
  entry,
  controller: controller ?? resolveHostChatController(context),
  sessionTitleResolver: sessionTitleResolver,
  nodeNameResolver: nodeNameResolver,
);

PolyglotToolPresentation _enrichPortalPresentation(
  PolyglotToolPresentation presentation,
  PdaController controller,
) {
  final target = presentation.portalTarget;
  if (presentation.category != PolyglotToolCategory.sessionPortal ||
      presentation.isError ||
      target == null ||
      !target.isNavigable) {
    return presentation;
  }

  final existingTitle = target.displayTitle?.trim();
  final resolvedTitle =
      (existingTitle != null && existingTitle.isNotEmpty)
      ? existingTitle
      : (target.hasSession
            ? resolveMobileSessionTitle(
                controller,
                target.sessionId!,
                preferredNodeId: target.nodeId,
              )
            : null);

  final existingNodeLabel = target.nodeLabel?.trim();
  final resolvedNodeLabel =
      (existingNodeLabel != null && existingNodeLabel.isNotEmpty)
      ? existingNodeLabel
      : (target.hasNode ? resolveMobileNodeName(controller, target.nodeId!) : null);

  final titleChanged =
      resolvedTitle != null && resolvedTitle != existingTitle;
  final nodeChanged =
      resolvedNodeLabel != null && resolvedNodeLabel != existingNodeLabel;
  if (!titleChanged && !nodeChanged) return presentation;

  final updatedTarget = PolyglotSessionPortalTarget(
    sessionId: target.sessionId,
    nodeId: target.nodeId,
    nodeLabel: resolvedNodeLabel ?? target.nodeLabel,
    branchId: target.branchId,
    displayTitle: resolvedTitle ?? target.displayTitle,
  );

  final effectiveNode = updatedTarget.effectiveNodeLabel;
  final primary = updatedTarget.shortLabel;
  final updatedSummary = (effectiveNode != null && effectiveNode.isNotEmpty)
      ? '$primary · @$effectiveNode'
      : primary;

  final rawNodeChip = target.hasNode
      ? '@${formatPolyglotShortId(target.nodeId!)}'
      : null;
  final updatedChips = <String>[
    for (final chip in presentation.metadataChips)
      if (nodeChanged && rawNodeChip != null && chip == rawNodeChip)
        '@$resolvedNodeLabel'
      else
        chip,
  ];
  if (nodeChanged && !updatedChips.contains('@$resolvedNodeLabel')) {
    updatedChips.add('@$resolvedNodeLabel');
  }

  return PolyglotToolPresentation(
    canonicalToolName: presentation.canonicalToolName,
    category: presentation.category,
    badgeLabel: presentation.badgeLabel,
    title: presentation.title,
    summary: updatedSummary,
    portalTarget: updatedTarget,
    accent: presentation.accent,
    icon: presentation.icon,
    isError: presentation.isError,
    metadataChips: List<String>.unmodifiable(updatedChips),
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
  final hostController = resolveHostChatController(context);
  for (var i = presentations.length - 1; i >= 0; i--) {
    final presentation = presentations[i];
    if (presentation == null || !presentation.hasNavigablePortal) continue;
    final callback = resolveMobileSessionPortalCallback(
      context,
      presentation: presentation,
      override: override,
    );
    if (callback != null) {
      final resolvedPresentation = hostController != null
          ? _enrichPortalPresentation(presentation, hostController)
          : presentation;
      return (presentation: resolvedPresentation, onOpenPortal: callback);
    }
  }
  return null;
}

/// Executes mobile session portal navigation from [hostChat] to [target],
/// pushing the current session onto the universal cross-session return stack
/// and subscribing/pushing a new [ChatScreen] when the resolved destination is
/// reachable and distinct from the currently open session.
bool openMobileSessionPortal(
  BuildContext context, {
  required PolyglotSessionPortalTarget target,
  ChatScreen? hostChat,
  String? sourceTitle,
  double? sourceScrollOffset,
  String? sourceEntryId,
  CrossSessionJumpKind sourceKind = CrossSessionJumpKind.sessionPortal,
  KnowledgeJumpReturnStack? returnStack,
}) {
  if (!context.mounted) return false;
  final chat = hostChat ?? context.findAncestorWidgetOfExactType<ChatScreen>();
  if (chat == null) return false;

  final destination = _resolveDestinationForChat(chat, target);
  if (destination == null) return false;

  final navigator = Navigator.maybeOf(context);
  if (navigator == null) return false;

  final controller = chat.controller;
  final jumpContext = readChatScreenJumpContext(context);
  final ownsTempStack =
      returnStack == null &&
      jumpContext == null &&
      chat.jumpReturnStack == null;
  final effectiveStack =
      returnStack ??
      jumpContext?.returnStack ??
      chat.jumpReturnStack ??
      KnowledgeJumpReturnStack();
  final effectiveScrollOffset =
      sourceScrollOffset ?? jumpContext?.scrollOffset ?? 0.0;
  final resolvedOriginTitle = resolveMobileReturnOriginTitle(
    controller,
    nodeId: chat.nodeId,
    sessionId: chat.sessionId,
    explicitTitle: sourceTitle,
  );
  final token = effectiveStack.allocateJumpToken();
  effectiveStack.push(
    CrossSessionJumpFrame(
      nodeId: chat.nodeId,
      sessionId: chat.sessionId,
      sessionTitle: resolvedOriginTitle,
      scrollOffset: effectiveScrollOffset,
      entryId: sourceEntryId,
      jumpToken: token,
      sourceKind: sourceKind,
    ),
  );

  controller.subscribeSession(destination.nodeId, destination.sessionId);
  unawaited(
    navigator
        .push(
          MaterialPageRoute<void>(
            builder: (_) => ChatScreen(
              controller: controller,
              nodeId: destination.nodeId,
              sessionId: destination.sessionId,
              jumpReturnStack: effectiveStack,
            ),
          ),
        )
        .whenComplete(() {
          effectiveStack.unwindToToken(token);
          if (context.mounted &&
              (sourceEntryId != null || sourceScrollOffset != null)) {
            restoreChatScreenJumpOrigin(
              context,
              scrollOffset: sourceScrollOffset,
              entryId: sourceEntryId,
            );
          }
          if (ownsTempStack) {
            effectiveStack.dispose();
          }
        }),
  );
  return true;
}
