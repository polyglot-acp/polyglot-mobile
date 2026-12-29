import 'package:polyglot_core/polyglot_core.dart';

import '../../state/local_acpd_service.dart';
import '../../state/singularity_workspace_controller.dart';

/// Sentinel device filter value matching sessions across all connected nodes.
const String kHomeDeviceFilterAll = '__all__';

/// First-class peer worlds navigated via horizontal swipe on Home.
enum HomeWorld { sessions, knowledge }

/// Returns whether [session] is currently executing or connecting.
bool isSessionRunning(HubRemoteSession session) =>
    session.status == 'running' || session.status == 'connecting';

/// Returns whether [session] is blocked on a user approval or question.
bool isSessionNeedsAction(HubRemoteSession session) =>
    session.hasPendingPermission ||
    session.hasPendingQuestion ||
    session.status == 'needsPermission' ||
    session.status == 'needs_permission' ||
    session.status == 'awaitingApproval';

/// Temporal grouping buckets for open-canvas editorial history rows.
enum HomeTemporalBucket { today, yesterday, thisWeek, thisMonth, earlier }

/// Classifies [updatedAt] into [HomeTemporalBucket] relative to [now].
HomeTemporalBucket classifyHomeTemporalBucket(
  DateTime? updatedAt, {
  DateTime? now,
}) {
  if (updatedAt == null) return HomeTemporalBucket.earlier;
  final ref = (now ?? DateTime.now()).toLocal();
  final local = updatedAt.toLocal();
  final todayStart = DateTime(ref.year, ref.month, ref.day);
  if (!local.isBefore(todayStart)) return HomeTemporalBucket.today;
  final yesterdayStart = todayStart.subtract(const Duration(days: 1));
  if (!local.isBefore(yesterdayStart)) return HomeTemporalBucket.yesterday;
  final weekStart = todayStart.subtract(const Duration(days: 6));
  if (!local.isBefore(weekStart)) return HomeTemporalBucket.thisWeek;
  final monthStart = todayStart.subtract(const Duration(days: 29));
  if (!local.isBefore(monthStart)) return HomeTemporalBucket.thisMonth;
  return HomeTemporalBucket.earlier;
}

/// Human label for a [HomeTemporalBucket] section header.
String labelForHomeTemporalBucket(HomeTemporalBucket bucket) =>
    switch (bucket) {
      HomeTemporalBucket.today => 'TODAY',
      HomeTemporalBucket.yesterday => 'YESTERDAY',
      HomeTemporalBucket.thisWeek => 'THIS WEEK',
      HomeTemporalBucket.thisMonth => 'THIS MONTH',
      HomeTemporalBucket.earlier => 'EARLIER',
    };

/// Returns `true` when [node] represents the on-device embedded Android node.
bool isHomeLocalNode(HubNodeInfo node) =>
    node.kind.trim().toLowerCase() == 'local' ||
    node.nodeId.trim() == kLocalPhoneNodeId;

/// Short display label for [node] (`Phone` for on-device runtime, otherwise
/// its trimmed hostname/display name).
String shortHomeNodeLabel(HubNodeInfo node) {
  if (isHomeLocalNode(node)) return 'Phone';
  final name = node.name.trim();
  return name.isEmpty ? node.nodeId : name;
}

/// Formats a compact relative timestamp (`now`, `5m`, `2h`, `3d`, `Mar 4`).
String formatHomeRelativeTime(DateTime? dt, {DateTime? now}) {
  if (dt == null) return '';
  final diff = (now ?? DateTime.now()).difference(dt);
  if (diff.isNegative || diff.inMinutes < 1) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 7) return '${diff.inDays}d';
  const months = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final local = dt.toLocal();
  return '${months[local.month - 1]} ${local.day}';
}

/// Canonical session projection rendered on the unified Sky Islands Home.
final class HomeSessionItem {
  const HomeSessionItem({
    required this.node,
    required this.session,
    required this.title,
    required this.updatedAt,
    required this.isLocal,
    required this.isPinned,
    required this.isActive,
    required this.needsApproval,
    required this.isError,
    this.excerpt,
    this.modelLabel,
    this.workspaceLabel,
    this.branchLabel,
    this.knowledgeOverlay,
    this.digestSummary,
    this.knowledgeFolderName,
    this.knowledgeTagLabels = const <String>[],
    this.isKnowledgePinned = false,
  });

  final HubNodeInfo node;
  final HubRemoteSession session;
  final String title;
  final DateTime? updatedAt;
  final bool isLocal;
  final bool isPinned;
  final bool isActive;
  final bool needsApproval;
  final bool isError;
  final String? excerpt;
  final String? modelLabel;
  final String? workspaceLabel;
  final String? branchLabel;
  final SessionOverlay? knowledgeOverlay;
  final String? digestSummary;
  final String? knowledgeFolderName;
  final List<String> knowledgeTagLabels;
  final bool isKnowledgePinned;

  /// Only Running, Needs-Approval, or Pinned sessions elevate into floating
  /// `SkyIslandSurface` cards; regular history remains unobstructed editorial
  /// rows in open canvas.
  bool get isAliveIsland => needsApproval || isActive || isPinned;

  /// Converts this Home session into a peelable [WorkspaceCardItem] carrying
  /// `(nodeId, nodeName, sessionId, title, excerpt)` for the cross-page
  /// Black Hole (Singularity) or Home Omnibar drop target.
  WorkspaceCardItem toSessionReferenceCard() => WorkspaceCardItem.fromHomeSession(
    nodeId: node.nodeId,
    nodeName: shortHomeNodeLabel(node),
    sessionId: session.id,
    title: title,
    excerpt: excerpt,
    workspaceLabel: workspaceLabel,
    updatedAt: updatedAt,
  );
}

/// Returns advertised providers on [node] ordered with installed providers
/// first while preserving relative order.
List<HubRemoteAgent> orderedHomeNodeAgents(HubNodeInfo node) {
  if (node.agents.isEmpty) return const <HubRemoteAgent>[];
  final installed = <HubRemoteAgent>[];
  final others = <HubRemoteAgent>[];
  for (final agent in node.agents) {
    if (agent.installed) {
      installed.add(agent);
    } else {
      others.add(agent);
    }
  }
  if (installed.isEmpty || others.isEmpty) return node.agents;
  return List<HubRemoteAgent>.unmodifiable(<HubRemoteAgent>[
    ...installed,
    ...others,
  ]);
}

/// Compact display label for [agent] (trimmed display name, falling back to
/// its canonical engine ID).
String shortHomeAgentLabel(HubRemoteAgent agent) {
  final name = agent.name.trim();
  return name.isNotEmpty ? name : agent.id.trim();
}

/// Resolves the effective execution provider on [node] in precedence order:
/// [selectedAgentId] -> [preferredAgentId] -> first installed agent -> first
/// advertised agent.
///
/// When at least one agent on [node] is installed, uninstalled agents are
/// skipped so stale persisted defaults gracefully fall back to an available
/// installed provider.
HubRemoteAgent? resolveHomeNodeAgent(
  HubNodeInfo node, {
  String? selectedAgentId,
  String? preferredAgentId,
}) {
  if (node.agents.isEmpty) return null;
  final installed = node.agents
      .where((a) => a.installed)
      .toList(growable: false);
  final pool = installed.isNotEmpty ? installed : node.agents;

  HubRemoteAgent? findById(String? rawId) {
    final clean = rawId?.trim();
    if (clean == null || clean.isEmpty) return null;
    for (final agent in pool) {
      if (agent.id == clean) return agent;
    }
    return null;
  }

  return findById(selectedAgentId) ??
      findById(preferredAgentId) ??
      pool.first;
}

/// Anchored `(Node · Project)` or `General` creation target (plus execution
/// engine) for the Home Omnibar island.
final class HomeOmnibarTarget {
  const HomeOmnibarTarget({
    required this.nodeId,
    required this.nodeName,
    required this.isLocal,
    this.projectId,
    this.projectName,
    this.workspacePath,
    this.agentId,
    this.agentName,
    this.showAgentInPlaceholder = true,
  });

  final String nodeId;
  final String nodeName;
  final bool isLocal;
  final String? projectId;
  final String? projectName;
  final String? workspacePath;
  final String? agentId;
  final String? agentName;
  final bool showAgentInPlaceholder;

  bool get isGeneral =>
      (projectId == null || projectId!.trim().isEmpty) &&
      (workspacePath == null || workspacePath!.trim().isEmpty);

  HomeOmnibarTarget copyWith({
    String? nodeId,
    String? nodeName,
    bool? isLocal,
    String? projectId,
    String? projectName,
    String? workspacePath,
    String? agentId,
    String? agentName,
    bool? showAgentInPlaceholder,
  }) => HomeOmnibarTarget(
    nodeId: nodeId ?? this.nodeId,
    nodeName: nodeName ?? this.nodeName,
    isLocal: isLocal ?? this.isLocal,
    projectId: projectId ?? this.projectId,
    projectName: projectName ?? this.projectName,
    workspacePath: workspacePath ?? this.workspacePath,
    agentId: agentId ?? this.agentId,
    agentName: agentName ?? this.agentName,
    showAgentInPlaceholder:
        showAgentInPlaceholder ?? this.showAgentInPlaceholder,
  );

  /// Subtle placeholder rendered inside the Home Omnibar when idle.
  ///
  /// Compactly surfaces [agentName] when [showAgentInPlaceholder] is `true`
  /// without bloating narrow `360px` viewports:
  /// - General target: `Phone · Claude · Ask…`
  /// - Project target: `Phone · Project · Claude`
  String get placeholderText {
    final proj = projectName?.trim();
    final hasProject = proj != null && proj.isNotEmpty;
    final rawAgent = showAgentInPlaceholder ? agentName?.trim() : null;
    final hasAgent = rawAgent != null && rawAgent.isNotEmpty;
    if (hasProject && hasAgent) {
      return '$nodeName · $proj · $rawAgent';
    }
    if (hasProject) {
      return '$nodeName · $proj · Ask…';
    }
    if (hasAgent) {
      return '$nodeName · $rawAgent · Ask…';
    }
    return '$nodeName · Ask…';
  }

  /// Resolves the active [HomeOmnibarTarget] from [nodes], honoring [selected]
  /// when still available and online, then [preferredNodeFilter], then the
  /// local on-device node (if agents are configured), then the first online
  /// node with agents, then the first online node.
  ///
  /// Resolves the execution provider on the chosen node via
  /// [resolveHomeNodeAgent] (`selected.agentId` -> `preferredAgentByNode[nodeId]`
  /// -> first installed agent -> first advertised agent).
  static HomeOmnibarTarget? resolve({
    required List<HubNodeInfo> nodes,
    HomeOmnibarTarget? selected,
    String preferredNodeFilter = kHomeDeviceFilterAll,
    Map<String, String> preferredAgentByNode = const <String, String>{},
  }) {
    HomeOmnibarTarget buildTarget(
      HubNodeInfo node, {
      HubRemoteProject? project,
      String? selectedAgentId,
    }) {
      final agent = resolveHomeNodeAgent(
        node,
        selectedAgentId: selectedAgentId,
        preferredAgentId: preferredAgentByNode[node.nodeId],
      );
      return HomeOmnibarTarget(
        nodeId: node.nodeId,
        nodeName: shortHomeNodeLabel(node),
        isLocal: isHomeLocalNode(node),
        projectId: project?.id,
        projectName: project == null
            ? null
            : (project.displayName.trim().isNotEmpty
                  ? project.displayName.trim()
                  : project.rootPath),
        workspacePath: project?.rootPath,
        agentId: agent?.id,
        agentName: agent == null ? null : shortHomeAgentLabel(agent),
        showAgentInPlaceholder: node.agents.length > 1,
      );
    }

    if (selected != null) {
      for (final node in nodes) {
        if (node.nodeId == selected.nodeId && node.online) {
          HubRemoteProject? matchedProject;
          if (selected.projectId != null && selected.projectId!.isNotEmpty) {
            for (final project in node.projects) {
              if (project.id == selected.projectId) {
                matchedProject = project;
                break;
              }
            }
          }
          return buildTarget(
            node,
            project: matchedProject,
            selectedAgentId: selected.agentId,
          );
        }
      }
    }

    HubNodeInfo? chosen;
    if (preferredNodeFilter != kHomeDeviceFilterAll) {
      for (final node in nodes) {
        if (node.nodeId == preferredNodeFilter && node.online) {
          chosen = node;
          break;
        }
      }
    }
    if (chosen == null) {
      for (final node in nodes) {
        if (node.online && isHomeLocalNode(node) && node.agents.isNotEmpty) {
          chosen = node;
          break;
        }
      }
    }
    if (chosen == null) {
      for (final node in nodes) {
        if (node.online && node.agents.isNotEmpty) {
          chosen = node;
          break;
        }
      }
    }
    if (chosen == null) {
      for (final node in nodes) {
        if (node.online) {
          chosen = node;
          break;
        }
      }
    }
    if (chosen == null) return null;
    return buildTarget(chosen);
  }
}
