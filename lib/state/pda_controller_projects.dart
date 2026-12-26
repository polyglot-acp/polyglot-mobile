part of 'pda_controller.dart';

/// Project management mutations across local on-device `acpd` and remote
/// desktop Polyglot nodes (Baton 2).
///
/// Honors exact capability boundaries:
/// - Local phone node (`android-local`): supports registering local project
///   directories via `projects.add` (`addLocalProject`), and fails closed for
///   rename/remove because embedded `acpd` does not implement project rename or
///   removal.
/// - Remote desktop nodes: supports add, rename, and remove via Relay Hub
///   `polyglot_add_project`, `polyglot_update_project`, and
///   `polyglot_remove_project` MCP tools.
extension PdaControllerProjects on PdaController {
  /// Default sandbox workspaces root directory for local phone projects.
  String get localWorkspacesRootPath => _localAcpd?.workspacesDir.trim() ?? '';

  /// Returns whether registering a project directory is currently available on
  /// [nodeId].
  bool canAddProject(String nodeId) {
    final node = nodeById(nodeId);
    if (node != null && !node.online) return false;
    if (isLocalNode(nodeId)) {
      return _localAcpd != null || _nodesOverride != null;
    }
    return _transport.isConnected || _nodesOverride != null;
  }

  /// Returns whether renaming or removing existing projects is supported on
  /// [nodeId]. Local on-device `acpd` currently supports add-only, so this
  /// fails closed for [kLocalPhoneNodeId].
  bool supportsProjectRenameOrRemove(String nodeId) {
    if (isLocalNode(nodeId)) return false;
    final node = nodeById(nodeId);
    if (node != null && !node.online) return false;
    return _transport.isConnected || _nodesOverride != null;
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
      throw ArgumentError.value(rootPath, 'rootPath', 'Directory path is required.');
    }

    if (isLocalNode(cleanNodeId)) {
      if (_localAcpd != null) {
        final dir = Directory(cleanPath);
        if (!dir.existsSync()) {
          if (createIfMissing) {
            dir.createSync(recursive: true);
          } else {
            throw StateError('Directory does not exist: $cleanPath');
          }
        }
        await _localAcpd!.addProject(rootPath: cleanPath, name: effectiveName);
      } else if (_nodesOverride == null) {
        throw StateError('On-device runtime is unavailable.');
      }
    } else if (_transport.isConnected) {
      final res = await _mcpServer.delegate.callRemoteMcpTool(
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
      await refreshNodes().catchError((Object _) {});
    } else if (_nodesOverride == null) {
      throw StateError('Remote node is offline.');
    }

    if (_nodesOverride != null) {
      final fallbackLabel = _deriveProjectDisplayName(cleanPath);
      final newProject = HubRemoteProject(
        id: 'proj_${DateTime.now().microsecondsSinceEpoch}',
        rootPath: cleanPath,
        displayName: effectiveName ?? fallbackLabel,
      );
      _nodesOverride = List<HubNodeInfo>.unmodifiable(
        _nodesOverride!.map((n) {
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

    if (isLocalNode(cleanNodeId)) {
      throw UnsupportedError(
        'Renaming projects is only supported on Desktop Polyglot nodes.',
      );
    }
    if (_transport.isConnected) {
      final res = await _mcpServer.delegate.callRemoteMcpTool(
        nodeId: cleanNodeId,
        toolName: 'polyglot_update_project',
        args: <String, Object?>{'id': cleanProjectId, 'name': cleanName},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to rename remote project.',
        );
      }
      await refreshNodes().catchError((Object _) {});
    } else if (_nodesOverride == null) {
      throw StateError('Remote node is offline.');
    }

    if (_nodesOverride != null) {
      _nodesOverride = List<HubNodeInfo>.unmodifiable(
        _nodesOverride!.map((n) {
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

    if (isLocalNode(cleanNodeId)) {
      throw UnsupportedError(
        'Removing projects is only supported on Desktop Polyglot nodes.',
      );
    }
    if (_transport.isConnected) {
      final res = await _mcpServer.delegate.callRemoteMcpTool(
        nodeId: cleanNodeId,
        toolName: 'polyglot_remove_project',
        args: <String, Object?>{'id': cleanProjectId},
      );
      if (res.statusCode >= 400) {
        throw StateError(
          res.body['error']?.toString() ?? 'Failed to remove remote project.',
        );
      }
      await refreshNodes().catchError((Object _) {});
    } else if (_nodesOverride == null) {
      throw StateError('Remote node is offline.');
    }

    if (_nodesOverride != null) {
      _nodesOverride = List<HubNodeInfo>.unmodifiable(
        _nodesOverride!.map((n) {
          if (n.nodeId != cleanNodeId) return n;
          return n.copyWith(
            projects: List<HubRemoteProject>.unmodifiable(
              n.projects.where((proj) => proj.id != cleanProjectId),
            ),
          );
        }),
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
