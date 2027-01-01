import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'local_session_record.dart';
import 'pda_session_mirror.dart';

/// Cached discovery service for ACP slash commands, local/remote skills,
/// workspace file paths (`@` completion), and mentionable sibling sessions.
final class PdaWorkspaceCatalogService {
  PdaWorkspaceCatalogService({
    required this._mirrors,
    required this._isLocalNode,
    required this._isNodeReachable,
    required this._getLocalRuntimeDir,
    required this._getNodes,
    required this._agentsForNode,
    required this._getLocalAgents,
    required this._localSessionRecordFor,
    required this._listRemoteSkillsRaw,
    required this._notifySessionChanged,
  });

  final PdaSessionMirrorStore _mirrors;
  final bool Function(String nodeId) _isLocalNode;
  final bool Function(String nodeId) _isNodeReachable;
  final String Function() _getLocalRuntimeDir;
  final List<HubNodeInfo> Function() _getNodes;
  final List<HubRemoteAgent> Function(String nodeId) _agentsForNode;
  final List<HubRemoteAgent> Function() _getLocalAgents;
  final LocalSessionRecord? Function(String sessionId) _localSessionRecordFor;
  final Future<
    ({
      List<HubRemoteSkillSummary> skills,
      List<HubRemoteCommandSummary> commands,
    })
  >
  Function({required String nodeId, String? workspacePath, String? agentId})
  _listRemoteSkillsRaw;
  final void Function(String nodeId, String sessionId) _notifySessionChanged;

  final Map<
    String,
    ({
      List<HubRemoteSkillSummary> skills,
      List<HubRemoteCommandSummary> commands,
      DateTime fetchedAt,
    })
  >
  _skillsCatalogCache =
      <
        String,
        ({
          List<HubRemoteSkillSummary> skills,
          List<HubRemoteCommandSummary> commands,
          DateTime fetchedAt,
        })
      >{};
  final Set<String> _skillsFetchInFlight = <String>{};
  final Map<String, ({List<String> files, DateTime fetchedAt})>
  _workspaceFilesCache = <String, ({List<String> files, DateTime fetchedAt})>{};

  static String _skillsCacheKey(
    String nodeId, {
    String? workspacePath,
    String? agentId,
  }) => '$nodeId::${agentId?.trim() ?? ''}::${workspacePath?.trim() ?? ''}';

  /// Returns merged ACP slash commands for `(nodeId, sessionId)` combining the
  /// live session mirror, provider descriptor cache, local persisted record,
  /// and any fetched `node.skills.list` commands.
  List<HubRemoteCommandSummary> availableCommandsFor(
    String nodeId,
    String sessionId,
  ) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final merged = <HubRemoteCommandSummary>[];
    final seen = <String>{};

    void addAll(Iterable<HubRemoteCommandSummary> items) {
      for (final item in items) {
        final name = item.name.trim();
        if (name.isEmpty) continue;
        final key = name.startsWith('/') ? name.substring(1) : name;
        if (key.isEmpty || !seen.add(key.toLowerCase())) continue;
        merged.add(
          HubRemoteCommandSummary(
            name: key,
            description: item.description,
            inputHint: item.inputHint,
          ),
        );
      }
    }

    addAll(_mirrors.availableCommandsFor(nodeId, sessionId));

    if (agentId.isNotEmpty) {
      for (final agent in _agentsForNode(nodeId)) {
        if (agent.id == agentId) {
          addAll(agent.availableCommands);
          break;
        }
      }
      if (_isLocalNode(nodeId)) {
        final rec = _localSessionRecordFor(sessionId);
        if (rec != null && rec.availableCommands.isNotEmpty) {
          addAll(rec.availableCommands.map(HubRemoteCommandSummary.fromJson));
        }
      }
    }

    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    final cached = _skillsCatalogCache[cacheKey];
    if (cached != null) {
      addAll(cached.commands);
    }
    return List<HubRemoteCommandSummary>.unmodifiable(merged);
  }

  /// Returns cached skills discovered for `(nodeId, sessionId)`.
  List<HubRemoteSkillSummary> availableSkillsFor(
    String nodeId,
    String sessionId,
  ) {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    return _skillsCatalogCache[cacheKey]?.skills ??
        const <HubRemoteSkillSummary>[];
  }

  /// Lazily fetches slash commands and skills for `(nodeId, sessionId)` once
  /// per cache TTL (60s) when the user opens the `/` completion popover.
  Future<void> ensureSkillsAndCommandsLoaded(
    String nodeId,
    String sessionId,
  ) async {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final workspacePath = mirror?.header?.workspacePath.trim();
    final cacheKey = _skillsCacheKey(
      nodeId,
      workspacePath: workspacePath,
      agentId: agentId,
    );
    final existing = _skillsCatalogCache[cacheKey];
    if (existing != null &&
        DateTime.now().difference(existing.fetchedAt) <
            const Duration(seconds: 60)) {
      return;
    }
    if (!_skillsFetchInFlight.add(cacheKey)) return;
    try {
      if (_isLocalNode(nodeId)) {
        final localSkills = await scanLocalSkills(workspacePath);
        _skillsCatalogCache[cacheKey] = (
          skills: localSkills,
          commands: const <HubRemoteCommandSummary>[],
          fetchedAt: DateTime.now(),
        );
        _notifySessionChanged(nodeId, sessionId);
        return;
      }
      if (!_isNodeReachable(nodeId)) return;
      final fetched = await _listRemoteSkillsRaw(
        nodeId: nodeId,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
        agentId: agentId.isNotEmpty ? agentId : null,
      );
      _skillsCatalogCache[cacheKey] = (
        skills: fetched.skills,
        commands: fetched.commands,
        fetchedAt: DateTime.now(),
      );
      _notifySessionChanged(nodeId, sessionId);
    } catch (_) {
      // Best-effort popover enrichment; silently degrade to built-in + live ACP commands.
    } finally {
      _skillsFetchInFlight.remove(cacheKey);
    }
  }

  Future<List<HubRemoteSkillSummary>> scanLocalSkills(
    String? workspacePath,
  ) async {
    final runtimeDir = _getLocalRuntimeDir().trim();
    final roots = <({String path, String source})>[
      if (workspacePath != null && workspacePath.trim().isNotEmpty) ...[
        (
          path: p.join(workspacePath.trim(), '.gemini', 'skills'),
          source: 'workspace',
        ),
        (
          path: p.join(workspacePath.trim(), '.claude', 'skills'),
          source: 'workspace',
        ),
        (
          path: p.join(workspacePath.trim(), '.agents', 'skills'),
          source: 'workspace',
        ),
      ],
      if (runtimeDir.isNotEmpty) ...[
        (
          path: p.join(runtimeDir, 'home', '.gemini', 'skills'),
          source: 'user',
        ),
        (
          path: p.join(runtimeDir, 'home', '.claude', 'skills'),
          source: 'user',
        ),
      ],
    ];
    final results = <HubRemoteSkillSummary>[];
    final seen = <String>{};
    for (final root in roots) {
      if (results.length >= 60) break;
      final dir = Directory(root.path);
      if (!dir.existsSync()) continue;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (results.length >= 60) break;
          if (entity is! Directory) continue;
          final slug = p.basename(entity.path).trim();
          if (slug.isEmpty || slug.startsWith('.') || !seen.add(slug)) continue;
          final skillMd = File(p.join(entity.path, 'SKILL.md'));
          if (!skillMd.existsSync()) continue;
          var desc = '';
          try {
            final raw = await skillMd.readAsString();
            final match = RegExp(
              r'^description:\s*(.+)$',
              multiLine: true,
            ).firstMatch(raw);
            if (match != null) {
              desc = match
                  .group(1)!
                  .trim()
                  .replaceAll(RegExp(r'^["' "'" r']|["' "'" r']$'), '');
            }
          } catch (_) {
            // Keep empty description if unreadable.
          }
          results.add(
            HubRemoteSkillSummary(
              slug: slug,
              name: slug,
              description: desc,
              sourceId: root.source,
            ),
          );
        }
      } catch (_) {
        // Ignore inaccessible directories.
      }
    }
    return List<HubRemoteSkillSummary>.unmodifiable(results);
  }

  List<HubRemoteCommandSummary> localCommandsForAgent(String? agentId) {
    final merged = <HubRemoteCommandSummary>[];
    final seen = <String>{};
    for (final agent in _getLocalAgents()) {
      if (agentId != null && agentId.isNotEmpty && agent.id != agentId) {
        continue;
      }
      for (final cmd in agent.availableCommands) {
        final key = cmd.name.trim().toLowerCase();
        if (key.isNotEmpty && seen.add(key)) {
          merged.add(cmd);
        }
      }
    }
    return List<HubRemoteCommandSummary>.unmodifiable(merged);
  }

  /// Returns candidate workspace file paths for `@` mention completion.
  Future<List<String>> listWorkspaceFilesFor(
    String nodeId,
    String sessionId, {
    int maxFiles = 300,
  }) async {
    final mirror = _mirrors.mirrorFor(nodeId, sessionId);
    final seen = <String>{};
    final out = <String>[];

    void addPath(String raw) {
      final cleaned = raw.trim().replaceAll('\\', '/');
      if (cleaned.isEmpty || !seen.add(cleaned)) return;
      out.add(cleaned);
    }

    if (mirror != null) {
      for (final entry in mirror.entries.reversed) {
        for (final f in entry.diffFiles) {
          addPath(f);
        }
        for (final d in entry.diffs) {
          addPath(d.path);
        }
      }
    }

    if (!_isLocalNode(nodeId)) {
      return List<String>.unmodifiable(out);
    }

    final workspace = mirror?.header?.workspacePath.trim() ?? '';
    if (workspace.isEmpty) {
      return List<String>.unmodifiable(out);
    }

    final cached = _workspaceFilesCache[workspace];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(seconds: 30)) {
      for (final f in cached.files) {
        addPath(f);
      }
      return List<String>.unmodifiable(out);
    }

    final rootDir = Directory(workspace);
    if (!rootDir.existsSync()) {
      return List<String>.unmodifiable(out);
    }

    const skipDirs = <String>{
      '.git',
      'node_modules',
      'build',
      '.dart_tool',
      '.gradle',
      'target',
      '.attachments',
      '.idea',
      '.vscode',
      '__pycache__',
      '.venv',
    };

    final scanned = <String>[];
    final queue = <Directory>[rootDir];
    try {
      while (queue.isNotEmpty && scanned.length < maxFiles) {
        final current = queue.removeAt(0);
        await for (final entity in current.list(followLinks: false)) {
          if (scanned.length >= maxFiles) break;
          final base = p.basename(entity.path);
          if (base.isEmpty) continue;
          if (entity is Directory) {
            if (skipDirs.contains(base) || base.startsWith('.')) continue;
            queue.add(entity);
          } else if (entity is File) {
            final rel = p
                .relative(entity.path, from: workspace)
                .replaceAll('\\', '/');
            if (rel.isNotEmpty && !rel.startsWith('..')) {
              scanned.add(rel);
            }
          }
        }
      }
    } catch (_) {
      // Partial scan is fine for autocomplete.
    }

    _workspaceFilesCache[workspace] = (
      files: List<String>.unmodifiable(scanned),
      fetchedAt: DateTime.now(),
    );
    for (final f in scanned) {
      addPath(f);
    }
    return List<String>.unmodifiable(out);
  }

  /// Returns other sessions available for `@` session reference completion,
  /// prioritizing sessions on [currentNodeId].
  List<({HubRemoteSession session, String nodeName, bool isLocal})>
  mentionableSessionsFor(String currentNodeId, String currentSessionId) {
    final result =
        <({HubRemoteSession session, String nodeName, bool isLocal})>[];
    final orderedNodes = List<HubNodeInfo>.of(_getNodes())
      ..sort((a, b) {
        if (a.nodeId == currentNodeId && b.nodeId != currentNodeId) return -1;
        if (b.nodeId == currentNodeId && a.nodeId != currentNodeId) return 1;
        return a.name.compareTo(b.name);
      });
    for (final node in orderedNodes) {
      for (final s in node.sessions) {
        if (node.nodeId == currentNodeId && s.id == currentSessionId) continue;
        result.add((
          session: s,
          nodeName: node.name,
          isLocal: _isLocalNode(node.nodeId),
        ));
      }
    }
    return List<
      ({HubRemoteSession session, String nodeName, bool isLocal})
    >.unmodifiable(result);
  }
}
