import 'package:meta/meta.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'widgets/aerospace_controls.dart';

/// Stable identifier for the fallback `General` / `Scratch` folder within a node.
const String kGeneralFolderId = 'general';

/// Display label for the fallback `General` / `Scratch` folder.
const String kGeneralFolderName = 'General';

/// Initial number of sessions displayed per expanded project folder before
/// revealing the inline `Show N more` control.
const int kDefaultVisibleSessionsPerFolder = 5;

/// Increment revealed per tap on `Show N more` inside a project folder.
const int kFolderSessionsPageSize = 10;

/// Initial number of project folders displayed inline per node before revealing
/// `Show N more projects`.
const int kDefaultVisibleFoldersPerNode = 8;

/// Increment revealed per tap on `Show N more projects` for a node.
const int kNodeFoldersPageSize = 8;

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

/// Normalizes a Windows or POSIX path for cross-platform equality and prefix
/// matching on Android/iOS clients.
String normalizeCrossPlatformPath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return '';

  final hadBackslash = trimmed.contains('\\');
  var normalized = trimmed.replaceAll('\\', '/');
  normalized = normalized.replaceAll(RegExp(r'/+'), '/');

  final isWindowsDrive = RegExp(r'^[a-zA-Z]:(?:/|$)').hasMatch(normalized);
  if (normalized.length > 1 && normalized.endsWith('/')) {
    if (!isWindowsDrive || normalized.length > 3) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
  }
  if (isWindowsDrive || hadBackslash) {
    normalized = normalized.toLowerCase();
  }
  return normalized;
}

/// Returns whether [rawPath] is empty or points to Polyglot's built-in
/// `scratch_workspace`.
bool isScratchOrEmptyWorkspacePath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return true;
  final normalized = trimmed.replaceAll('\\', '/');
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return true;
  return segments.last.toLowerCase() == 'scratch_workspace';
}

/// Logical project folder grouping sessions belonging to a single [HubNodeInfo].
@immutable
final class NodeProjectFolderGroup {
  const NodeProjectFolderGroup({
    required this.id,
    required this.displayName,
    required this.sessions,
    this.project,
    this.workspacePath = '',
    this.isGeneral = false,
    this.pinned = false,
  });

  /// Stable folder key scoped to this node (`proj:<id>`, `ws:<norm>`, or `general`).
  final String id;

  /// Human-readable folder title (e.g. `demo-app` or `General`).
  final String displayName;

  /// Deterministically ordered sessions inside this folder.
  final List<HubRemoteSession> sessions;

  /// Backing [HubRemoteProject] advertised by the node, when matched.
  final HubRemoteProject? project;

  /// Associated workspace root path for this folder, if any.
  final String workspacePath;

  /// True for the fallback `General` folder holding unassigned or scratch sessions.
  final bool isGeneral;

  /// True when the backing [HubRemoteProject] is pinned on the host node.
  final bool pinned;

  int get runningCount => sessions.where(isSessionRunning).length;

  int get pendingActionCount => sessions.where(isSessionNeedsAction).length;

  bool get hasRunning => runningCount > 0;

  bool get hasPendingAction => pendingActionCount > 0;
}

/// Groups all projects and sessions advertised by [node] into collapsible
/// [NodeProjectFolderGroup]s matching desktop sidebar semantics:
///
/// 1. Explicit [HubNodeInfo.projects] matched by `session.projectId`, exact
///    normalized `rootPath` / worktree path, or subdirectory prefix.
/// 2. Fallback folders derived from normalized `session.workspacePath` (using
///    [formatCrossPlatformWorkspaceName]) for non-scratch workspaces without an
///    explicit project entry.
/// 3. A single `General` folder for unassigned (`workspacePath == ''`) and
///    `scratch_workspace` sessions.
List<NodeProjectFolderGroup> groupNodeSessionsIntoFolders(HubNodeInfo node) {
  final explicitById = <String, HubRemoteProject>{};
  final explicitBuckets = <String, List<HubRemoteSession>>{};
  final exactPathToProjectId = <String, String>{};
  final prefixRoots = <({String normRoot, String projectId})>[];

  for (final project in node.projects) {
    if (project.id.isEmpty) continue;
    explicitById[project.id] = project;
    explicitBuckets[project.id] = <HubRemoteSession>[];

    final normRoot = normalizeCrossPlatformPath(project.rootPath);
    if (normRoot.isNotEmpty) {
      exactPathToProjectId.putIfAbsent(normRoot, () => project.id);
      prefixRoots.add((normRoot: normRoot, projectId: project.id));
    }
    for (final ws in project.workspaces) {
      final normWs = normalizeCrossPlatformPath(ws.path);
      if (normWs.isNotEmpty) {
        exactPathToProjectId.putIfAbsent(normWs, () => project.id);
      }
    }
  }

  // Match deeper project roots before shallower ancestor paths.
  prefixRoots.sort((a, b) => b.normRoot.length.compareTo(a.normRoot.length));

  final derivedBuckets =
      <String, ({String rawPath, String displayName, List<HubRemoteSession> sessions})>{};
  final generalSessions = <HubRemoteSession>[];

  for (final session in node.sessions) {
    final pid = session.projectId;
    if (pid != null && explicitBuckets.containsKey(pid)) {
      explicitBuckets[pid]!.add(session);
      continue;
    }

    if (isScratchOrEmptyWorkspacePath(session.workspacePath)) {
      generalSessions.add(session);
      continue;
    }

    final normSessionPath = normalizeCrossPlatformPath(session.workspacePath);
    var matchedProjectId = exactPathToProjectId[normSessionPath];
    if (matchedProjectId == null && normSessionPath.isNotEmpty) {
      for (final root in prefixRoots) {
        final prefix = root.normRoot.endsWith('/')
            ? root.normRoot
            : '${root.normRoot}/';
        if (normSessionPath.startsWith(prefix)) {
          matchedProjectId = root.projectId;
          break;
        }
      }
    }

    if (matchedProjectId != null) {
      explicitBuckets[matchedProjectId]!.add(session);
      continue;
    }

    final existingDerived = derivedBuckets[normSessionPath];
    if (existingDerived != null) {
      existingDerived.sessions.add(session);
    } else {
      final label = formatCrossPlatformWorkspaceName(session.workspacePath);
      if (label.isEmpty || label == 'Scratch') {
        generalSessions.add(session);
      } else {
        derivedBuckets[normSessionPath] = (
          rawPath: session.workspacePath.trim(),
          displayName: label,
          sessions: <HubRemoteSession>[session],
        );
      }
    }
  }

  final folders = <NodeProjectFolderGroup>[];

  for (final project in node.projects) {
    if (project.id.isEmpty) continue;
    final sessions = _sortFolderSessions(explicitBuckets[project.id]!);
    final rawName = project.displayName.trim().isNotEmpty
        ? project.displayName.trim()
        : formatCrossPlatformWorkspaceName(project.rootPath);
    folders.add(
      NodeProjectFolderGroup(
        id: 'proj:${project.id}',
        displayName: rawName.isNotEmpty ? rawName : 'Project',
        sessions: sessions,
        project: project,
        workspacePath: project.rootPath,
        pinned: project.pinned,
      ),
    );
  }

  for (final entry in derivedBuckets.entries) {
    folders.add(
      NodeProjectFolderGroup(
        id: 'ws:${entry.key}',
        displayName: entry.value.displayName,
        sessions: _sortFolderSessions(entry.value.sessions),
        workspacePath: entry.value.rawPath,
      ),
    );
  }

  if (generalSessions.isNotEmpty) {
    folders.add(
      NodeProjectFolderGroup(
        id: kGeneralFolderId,
        displayName: kGeneralFolderName,
        sessions: _sortFolderSessions(generalSessions),
        isGeneral: true,
      ),
    );
  }

  folders.sort((a, b) {
    // Keep project folders above the fallback General folder (desktop semantics).
    if (a.isGeneral != b.isGeneral) return a.isGeneral ? 1 : -1;
    if (a.hasPendingAction != b.hasPendingAction) {
      return a.hasPendingAction ? -1 : 1;
    }
    if (a.hasRunning != b.hasRunning) return a.hasRunning ? -1 : 1;
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (a.sessions.length != b.sessions.length) {
      return b.sessions.length.compareTo(a.sessions.length);
    }
    return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
  });

  return List<NodeProjectFolderGroup>.unmodifiable(folders);
}

List<HubRemoteSession> _sortFolderSessions(List<HubRemoteSession> sessions) {
  if (sessions.length <= 1) {
    return List<HubRemoteSession>.unmodifiable(sessions);
  }
  final indexed = <({int index, HubRemoteSession session})>[
    for (var i = 0; i < sessions.length; i++) (index: i, session: sessions[i]),
  ];
  int priority(HubRemoteSession s) {
    if (isSessionNeedsAction(s)) return 0;
    if (isSessionRunning(s)) return 1;
    if (s.isActive) return 2;
    if (s.pinned) return 3;
    return 4;
  }

  indexed.sort((a, b) {
    final pa = priority(a.session);
    final pb = priority(b.session);
    if (pa != pb) return pa.compareTo(pb);
    final ta = a.session.updatedAt?.millisecondsSinceEpoch;
    final tb = b.session.updatedAt?.millisecondsSinceEpoch;
    if (ta != null && tb != null && ta != tb) {
      return tb.compareTo(ta);
    }
    return a.index.compareTo(b.index);
  });
  return List<HubRemoteSession>.unmodifiable(
    indexed.map((e) => e.session),
  );
}

/// Formats a compact relative timestamp matching desktop sidebar style
/// (`now`, `5m`, `2h`, `1d`).
String formatCompactRelativeTime(DateTime? timestamp, {DateTime? now}) {
  if (timestamp == null) return '';
  final ref = (now ?? DateTime.now()).toUtc();
  final diff = ref.difference(timestamp.toUtc());
  if (diff.isNegative || diff.inMinutes < 1) return 'now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  return '${diff.inDays}d';
}
