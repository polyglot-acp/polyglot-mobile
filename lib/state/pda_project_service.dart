import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import 'local_acpd_service.dart';
import 'pda_mcp_tool_result.dart';

/// Stateless capability-checked project CRUD service across local on-device
/// `acpd` and remote desktop Polyglot nodes.
///
/// Honors exact capability boundaries:
/// - Local phone node (`android-local`): supports registering local project
///   directories via `projects.add` (`addLocalProject`), and fails closed for
///   rename/remove because embedded `acpd` does not implement project rename or
///   removal.
/// - Remote desktop nodes: supports add, rename, and remove via Relay Hub
///   `polyglot_add_project`, `polyglot_update_project`, and
///   `polyglot_remove_project` MCP tools.
final class PdaProjectService {
  const PdaProjectService({
    required this._isLocalNode,
    required this._getLocalAcpd,
    required this._requireLocalAcpd,
    required this._isNodeReachable,
    required this._nodeById,
    required this._getNodesOverride,
    required this._setNodesOverride,
    required this._callRemoteMcpTool,
    required this._refreshNodes,
    required this._notifyNodesChanged,
  });

  final bool Function(String nodeId) _isLocalNode;
  final LocalAcpdService? Function() _getLocalAcpd;
  final LocalAcpdService Function() _requireLocalAcpd;
  final bool Function(String nodeId) _isNodeReachable;
  final HubNodeInfo? Function(String nodeId) _nodeById;
  final List<HubNodeInfo>? Function() _getNodesOverride;
  final void Function(List<HubNodeInfo>? next) _setNodesOverride;
  final Future<PdaMcpToolResult> Function({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
  })
  _callRemoteMcpTool;
  final Future<void> Function() _refreshNodes;
  final void Function({bool includeSettings}) _notifyNodesChanged;

  /// Default sandbox workspaces root directory for local phone projects.
  String get localWorkspacesRootPath =>
      _getLocalAcpd()?.workspacesDir.trim() ?? '';

  Future<void> addLocalProject({required String rootPath, String? name}) =>
      _requireLocalAcpd().addProject(rootPath: rootPath, name: name);

  /// Returns whether registering a project directory is currently available on
  /// [nodeId].
  bool canAddProject(String nodeId) {
    final node = _nodeById(nodeId);
    if (node != null && !node.online) return false;
    final hasOverride = _getNodesOverride() != null;
    if (_isLocalNode(nodeId)) {
      return _getLocalAcpd() != null || hasOverride;
    }
    return _isNodeReachable(nodeId) || hasOverride;
  }

  /// Returns whether renaming or removing existing projects is supported on
  /// [nodeId]. Local on-device `acpd` currently supports add-only, so this
  /// fails closed for [kLocalPhoneNodeId].
  bool supportsProjectRenameOrRemove(String nodeId) {
    if (_isLocalNode(nodeId)) return false;
    final node = _nodeById(nodeId);
    if (node != null && !node.online) return false;
    return _isNodeReachable(nodeId) || _getNodesOverride() != null;
  }

  /// Registers a directory as a Project on [nodeId] (local phone or remote
  /// desktop). When [createIfMissing] is `true` for a local node, creates the
  /// directory on disk if it does not already exist.
  Future<void> addProjectForNode({
    required String nodeId,
    required String rootPath,
    String? name,
    bool createIfMissing = false,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanPath = rootPath.trim();
    final cleanName = name?.trim();
    final effectiveName = (cleanName != null && cleanName.isNotEmpty)
        ? cleanName
        : null;
    if (cleanNodeId.isEmpty) {
      throw ArgumentError.value(nodeId, 'nodeId', 'Node ID is required.');
    }
    if (cleanPath.isEmpty) {
      throw ArgumentError.value(
        rootPath,
        'rootPath',
        'Directory path is required.',
      );
    }

    final localAcpd = _getLocalAcpd();
    final override = _getNodesOverride();
    if (_isLocalNode(cleanNodeId)) {
      if (localAcpd != null) {
        final dir = Directory(cleanPath);
        if (!dir.existsSync()) {
          if (createIfMissing) {
            dir.createSync(recursive: true);
          } else {
            throw StateError('Directory does not exist: $cleanPath');
          }
        }
        await localAcpd.addProject(rootPath: cleanPath, name: effectiveName);
      } else if (override == null) {
        throw StateError('On-device runtime is unavailable.');
      }
    } else if (_isNodeReachable(cleanNodeId)) {
      final res = await _callRemoteMcpTool(
        nodeId: cleanNodeId,
        toolName: 'polyglot_add_project',
        args: <String, Object?>{
          'path': cleanPath,
          'name': ?effectiveName,
          if (createIfMissing) 'createIfMissing': true,
        },
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to add remote project.',
        );
      }
      await _refreshNodes().catchError((Object _) {});
    } else if (override == null) {
      throw StateError('Remote node is offline.');
    }

    final latestOverride = _getNodesOverride();
    if (latestOverride != null) {
      final fallbackLabel = _deriveProjectDisplayName(cleanPath);
      final newProject = HubRemoteProject(
        id: 'proj_${DateTime.now().microsecondsSinceEpoch}',
        rootPath: cleanPath,
        displayName: effectiveName ?? fallbackLabel,
      );
      _setNodesOverride(
        List<HubNodeInfo>.unmodifiable(
          latestOverride.map((n) {
            if (n.nodeId != cleanNodeId) return n;
            final alreadyExists = n.projects.any(
              (proj) => proj.rootPath.trim() == cleanPath,
            );
            if (alreadyExists) return n;
            return n.copyWith(
              projects: List<HubRemoteProject>.unmodifiable(<HubRemoteProject>[
                ...n.projects,
                newProject,
              ]),
            );
          }),
        ),
      );
    }
    _notifyNodesChanged();
  }

  /// Renames a registered project on a remote desktop node via
  /// `polyglot_update_project`. Fails closed on local phone nodes.
  Future<void> renameProject({
    required String nodeId,
    required String projectId,
    required String name,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanProjectId = projectId.trim();
    final cleanName = name.trim();
    if (cleanProjectId.isEmpty || cleanName.isEmpty) return;

    if (_isLocalNode(cleanNodeId)) {
      throw UnsupportedError(
        'Renaming projects is only supported on Desktop Polyglot nodes.',
      );
    }
    final override = _getNodesOverride();
    if (_isNodeReachable(cleanNodeId)) {
      final res = await _callRemoteMcpTool(
        nodeId: cleanNodeId,
        toolName: 'polyglot_update_project',
        args: <String, Object?>{'id': cleanProjectId, 'name': cleanName},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to rename remote project.',
        );
      }
      await _refreshNodes().catchError((Object _) {});
    } else if (override == null) {
      throw StateError('Remote node is offline.');
    }

    final latestOverride = _getNodesOverride();
    if (latestOverride != null) {
      _setNodesOverride(
        List<HubNodeInfo>.unmodifiable(
          latestOverride.map((n) {
            if (n.nodeId != cleanNodeId) return n;
            return n.copyWith(
              projects: List<HubRemoteProject>.unmodifiable(
                n.projects.map(
                  (proj) => proj.id == cleanProjectId
                      ? HubRemoteProject(
                          id: proj.id,
                          rootPath: proj.rootPath,
                          displayName: cleanName,
                          isGitRepo: proj.isGitRepo,
                          pinned: proj.pinned,
                          workspaces: proj.workspaces,
                        )
                      : proj,
                ),
              ),
            );
          }),
        ),
      );
    }
    _notifyNodesChanged();
  }

  /// Removes a project registration from a remote desktop node via
  /// `polyglot_remove_project` without deleting files. Fails closed on local
  /// phone nodes.
  Future<void> removeProject({
    required String nodeId,
    required String projectId,
  }) async {
    final cleanNodeId = nodeId.trim();
    final cleanProjectId = projectId.trim();
    if (cleanProjectId.isEmpty) return;

    if (_isLocalNode(cleanNodeId)) {
      throw UnsupportedError(
        'Removing projects is only supported on Desktop Polyglot nodes.',
      );
    }
    final override = _getNodesOverride();
    if (_isNodeReachable(cleanNodeId)) {
      final res = await _callRemoteMcpTool(
        nodeId: cleanNodeId,
        toolName: 'polyglot_remove_project',
        args: <String, Object?>{'id': cleanProjectId},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to remove remote project.',
        );
      }
      await _refreshNodes().catchError((Object _) {});
    } else if (override == null) {
      throw StateError('Remote node is offline.');
    }

    final latestOverride = _getNodesOverride();
    if (latestOverride != null) {
      _setNodesOverride(
        List<HubNodeInfo>.unmodifiable(
          latestOverride.map((n) {
            if (n.nodeId != cleanNodeId) return n;
            return n.copyWith(
              projects: List<HubRemoteProject>.unmodifiable(
                n.projects.where((proj) => proj.id != cleanProjectId),
              ),
            );
          }),
        ),
      );
    }
    _notifyNodesChanged();
  }

  static String _deriveProjectDisplayName(String rawPath) {
    final normalized = rawPath.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) return 'Project';
    return segments.last;
  }
}
