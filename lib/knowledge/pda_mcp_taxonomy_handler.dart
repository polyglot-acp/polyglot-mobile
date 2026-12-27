import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import '../state/pda_mcp_server.dart';
import 'mobile_knowledge_service.dart';

/// Canonical opt-in ADR 0016 taxonomy MCP extension tool names (aligned 1:1
/// with `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs`).
abstract final class PdaTaxonomyMcpToolNames {
  static const String catalog = 'polyglot_taxonomy_catalog';
  static const String listSessions = 'polyglot_taxonomy_list_sessions';
  static const String fileSession = 'polyglot_taxonomy_file_session';
  static const String upsertFolder = 'polyglot_taxonomy_upsert_folder';
  static const String compact = 'polyglot_taxonomy_compact';

  static const Set<String> all = <String>{
    catalog,
    listSessions,
    fileSession,
    upsertFolder,
    compact,
  };
}

/// Opt-in MCP `tools/list` schema definitions for the 5 ADR 0016 taxonomy
/// extension tools mounted on Mobile's `polyglot_app` loopback MCP server.
final List<Map<String, Object?>> pdaTaxonomyMcpToolDefinitions =
    List<Map<String, Object?>>.unmodifiable(<Map<String, Object?>>[
      <String, Object?>{
        'name': PdaTaxonomyMcpToolNames.catalog,
        'description':
            'Inspect the current tenant\'s active logical topic folders (with '
            'scope, retention, autoFile, radarEligible policies and anchor '
            'tags), canonical low-cardinality tags (usage count, lastUsedAtMs, '
            'status), tag aliases, and current revision. Returns a compact '
            'token-bounded catalog (< 500 tokens typical) so agents reuse '
            'existing folders and canonical tags before proposing new ones.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'includeArchived': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, include archived topic folders in the returned '
                  'catalog. Defaults to false.',
            },
            'includePruned': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, include pruned historical tags alongside active '
                  'canonical tags. Defaults to false.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target Primary Knowledge Authority node ID (from '
                  'polyglot_list_nodes). Omit to query the local knowledge cache.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaTaxonomyMcpToolNames.listSessions,
        'description':
            'List cross-node session taxonomy overlays filtered by logical '
            'topic folder, canonical tag (aliases are transparently folded), '
            'folder retention state, or recent time window. Returns each '
            'session\'s SourceAnchor (nodeId, sessionId), folderId, topicTags, '
            '1-line digestSummary, and userPinned flag.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'folderId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional logical topic folder ID to filter by. Use '
                  '"__inbox__" to list unfiled Inbox sessions.',
            },
            'tag': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional tag name or alias to filter by; known aliases are '
                  'automatically resolved to their canonical tag ID.',
            },
            'retention': <String, Object?>{
              'type': 'string',
              'enum': <String>['active', 'parked', 'archived'],
              'description':
                  'Optional folder retention filter ("active", "parked", or '
                  '"archived").',
            },
            'sinceMs': <String, Object?>{
              'type': 'integer',
              'minimum': 0,
              'description':
                  'Optional UTC epoch milliseconds lower bound on session '
                  'overlay updatedAtMs.',
            },
            'limit': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'maximum': 200,
              'description':
                  'Maximum number of session overlays to return (1..=200, '
                  'default 50).',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target Primary Knowledge Authority node ID. Omit '
                  'to query the local knowledge cache.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaTaxonomyMcpToolNames.fileSession,
        'description':
            'File a session into a logical topic folder, attach canonical '
            'low-cardinality tags (max 5 tags per session; aliases fold '
            'transparently), and update its 1-line digest summary (<= 140 '
            'chars). Respects human authority: when userPinned=true, automated '
            'agent calls cannot overwrite folderId or unpin the session.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['sessionId'],
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'description': 'Target session ID to file or tag.',
            },
            'sourceNodeId': <String, Object?>{
              'type': 'string',
              'description':
                  'Node ID hosting the target session (part of SourceAnchor). '
                  'Defaults to the local node ID when omitted.',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'description':
                  'Target logical topic folder ID. Omit to keep current folder '
                  'assignment unchanged, or pass empty string to return the '
                  'session to Inbox.',
            },
            'tags': <String, Object?>{
              'type': 'array',
              'maxItems': 5,
              'items': <String, Object?>{'type': 'string', 'minLength': 1},
              'description':
                  'Existing canonical tag names or aliases to attach (aliases '
                  'fold transparently; capped at 5 tags per session).',
            },
            'proposeNewTags': <String, Object?>{
              'type': 'array',
              'maxItems': 2,
              'items': <String, Object?>{'type': 'string', 'minLength': 1},
              'description':
                  'Optional brand-new tag names proposed when no existing '
                  'canonical tag fits (hard cap of 2 new tag proposals per call).',
            },
            'digestSummary': <String, Object?>{
              'type': 'string',
              'maxLength': 140,
              'description':
                  'Optional 1-line glanceable session digest summary (<= 140 '
                  'characters) surfaced in the Active Context Radar and folder '
                  'views.',
            },
            'userPinned': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Optional pin flag protecting the session\'s folder '
                  'assignment from automated recategorization.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target Primary Knowledge Authority node ID. Omit '
                  'to apply via the local knowledge cache and sync outbox.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaTaxonomyMcpToolNames.upsertFolder,
        'description':
            'Create, update, or archive a logical topic folder with explicit '
            'isolation/retention policy and anchor tags. Enforces the active '
            'folder soft cap (24 active folders) to preserve visual '
            'glanceability across Desktop and Mobile.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['name'],
          'properties': <String, Object?>{
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'description':
                  'Existing folder ID to update. Omit to create a new logical '
                  'topic folder.',
            },
            'name': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'description':
                  'Human-readable folder display name (short, glanceable title '
                  'without cryptic IDs).',
            },
            'icon': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional semantic icon token (e.g. "sports_tennis", "code").',
            },
            'colorToken': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional theme palette token (e.g. "amber", "cyan").',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'enum': <String>['isolated', 'personalMesh'],
              'description':
                  'Cross-session context policy: "isolated" blocks '
                  'cross-session radar bleed; "personalMesh" allows 1-line '
                  'digest sharing across personal nodes.',
            },
            'retention': <String, Object?>{
              'type': 'string',
              'enum': <String>['active', 'parked', 'archived'],
              'description':
                  'Folder lifecycle state: "active", "parked", or "archived".',
            },
            'autoFile': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, agents may automatically file matching sessions '
                  'into this folder.',
            },
            'radarEligible': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (and scope is "personalMesh"), sessions in this '
                  'folder may contribute 1-line digests to the Active Context '
                  'Radar.',
            },
            'anchorTags': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string', 'minLength': 1},
              'description':
                  'Canonical tag names or IDs associated with this folder for '
                  'automatic filing and Inbox promotion.',
            },
            'archive': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, soft-archives the folder without deleting any '
                  'underlying sessions.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target Primary Knowledge Authority node ID. Omit '
                  'to apply locally.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaTaxonomyMcpToolNames.compact,
        'description':
            'Run deterministic taxonomy compaction (synonym folding into '
            'TagAlias, 30-day cold single-use orphan tag pruning, and Inbox '
            'tag-cluster folder promotion), preview compaction proposals in '
            'dryRun evaluation mode, or undo a previously applied compaction '
            'patch by patchId.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['mode'],
          'properties': <String, Object?>{
            'mode': <String, Object?>{
              'type': 'string',
              'enum': <String>['dryRun', 'apply', 'undo'],
              'description':
                  'Compaction action: "dryRun" evaluates without mutating; '
                  '"apply" commits a reversible patch guarded by expectedRev '
                  'CAS; "undo" reverts a prior patchId.',
            },
            'expectedRev': <String, Object?>{
              'type': 'integer',
              'minimum': 0,
              'description':
                  'Optimistic CAS revision guard for mode="apply"; fails '
                  'cleanly with conflictCode="compaction_stale" on mismatch.',
            },
            'undoPatchId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'description':
                  'Target curation patchId to revert when mode="undo".',
            },
            'synonymMerges': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{
                'type': 'object',
                'required': <String>['aliasNormalized', 'canonicalTagId'],
                'properties': <String, Object?>{
                  'aliasNormalized': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                  },
                  'canonicalTagId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                  },
                  'reason': <String, Object?>{'type': 'string'},
                },
              },
              'description':
                  'Optional explicit alias-to-canonical tag merges proposed '
                  'during compaction.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target Primary Knowledge Authority node ID. Omit '
                  'to execute on the local knowledge cache.',
            },
          },
        },
      },
    ]);

/// Handles Mobile PDA MCP `polyglot_taxonomy_*` extension calls against
/// [MobileKnowledgeService].
final class PdaMcpTaxonomyHandler {
  const PdaMcpTaxonomyHandler({required this.knowledgeService});

  final MobileKnowledgeService knowledgeService;

  static bool isTaxonomyTool(String toolName) =>
      PdaTaxonomyMcpToolNames.all.contains(toolName);

  Future<PdaMcpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    switch (toolName) {
      case PdaTaxonomyMcpToolNames.catalog:
        return _handleCatalog(args);
      case PdaTaxonomyMcpToolNames.listSessions:
        return _handleListSessions(args);
      case PdaTaxonomyMcpToolNames.fileSession:
        return _handleFileSession(args, callerSessionId: callerSessionId);
      case PdaTaxonomyMcpToolNames.upsertFolder:
        return _handleUpsertFolder(args);
      case PdaTaxonomyMcpToolNames.compact:
        return _handleCompact(args);
      default:
        return null;
    }
  }

  PdaMcpToolResult _handleCatalog(Map<String, Object?> args) {
    final includeArchived = args['includeArchived'] == true;
    final includePruned = args['includePruned'] == true;
    final catalog = knowledgeService.exportCatalog(
      includeArchived: includeArchived,
      includePruned: includePruned,
    );
    return PdaMcpToolResult.ok(<String, Object?>{'ok': true, ...catalog});
  }

  PdaMcpToolResult _handleListSessions(Map<String, Object?> args) {
    final rawFolderId = args['folderId'] as String?;
    final folderId = rawFolderId != null && rawFolderId.trim().isNotEmpty
        ? rawFolderId.trim()
        : null;
    final rawTag = args['tag'] as String?;
    final tag = rawTag != null && rawTag.trim().isNotEmpty
        ? rawTag.trim()
        : null;

    RetentionState? retention;
    final rawRetention = args['retention'];
    if (rawRetention is String && rawRetention.trim().isNotEmpty) {
      final clean = rawRetention.trim();
      if (clean != 'active' && clean != 'parked' && clean != 'archived') {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "retention" must be "active", "parked", or "archived".',
        );
      }
      retention = RetentionState.fromWire(clean);
    }

    int? sinceMs;
    final rawSinceMs = args['sinceMs'];
    if (rawSinceMs != null) {
      if (rawSinceMs is! num || rawSinceMs < 0) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "sinceMs" must be a non-negative integer.',
        );
      }
      sinceMs = rawSinceMs.toInt();
    }

    var limit = 50;
    final rawLimit = args['limit'];
    if (rawLimit != null) {
      if (rawLimit is! num) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "limit" must be an integer between 1 and 200.',
        );
      }
      limit = rawLimit.toInt().clamp(1, 200);
    }

    final sessions = knowledgeService.queryOverlays(
      folderId: folderId,
      tagOrAlias: tag,
      retention: retention,
      sinceMs: sinceMs,
      limit: limit,
    );
    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'rev': knowledgeService.currentRev,
      'count': sessions.length,
      'sessions': sessions.map((o) => o.toJson()).toList(growable: false),
    });
  }

  Future<PdaMcpToolResult> _handleFileSession(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) async {
    final rawSessionId = args['sessionId'];
    final sessionId = rawSessionId is String && rawSessionId.trim().isNotEmpty
        ? rawSessionId.trim()
        : (callerSessionId?.trim() ?? '');
    if (sessionId.isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "sessionId" is required and must be a non-empty string.',
      );
    }

    final rawSourceNodeId = args['sourceNodeId'];
    final sourceNodeId =
        rawSourceNodeId is String && rawSourceNodeId.trim().isNotEmpty
        ? rawSourceNodeId.trim()
        : knowledgeService.localAnchorNodeId;

    final hasFolderId = args.containsKey('folderId');
    final folderIdValue = hasFolderId ? (args['folderId'] as String?) : null;
    if (hasFolderId &&
        args['folderId'] != null &&
        args['folderId'] is! String) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "folderId" must be a string.',
      );
    }

    List<String>? tags;
    if (args.containsKey('tags')) {
      final rawTags = args['tags'];
      if (rawTags is! List<Object?>) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "tags" must be an array of strings.',
        );
      }
      tags = rawTags
          .whereType<String>()
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .take(KnowledgeGuardrails.maxTagsPerItem)
          .toList(growable: false);
    }

    List<String>? proposeNewTags;
    if (args.containsKey('proposeNewTags')) {
      final rawProposed = args['proposeNewTags'];
      if (rawProposed is! List<Object?>) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "proposeNewTags" must be an array of strings.',
        );
      }
      proposeNewTags = rawProposed
          .whereType<String>()
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .take(KnowledgeGuardrails.maxNewTagProposalsPerCall)
          .toList(growable: false);
    }

    final hasDigest = args.containsKey('digestSummary');
    final digestSummary = hasDigest ? (args['digestSummary'] as String?) : null;
    if (hasDigest &&
        args['digestSummary'] != null &&
        args['digestSummary'] is! String) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "digestSummary" must be a string.',
      );
    }

    bool? userPinned;
    if (args.containsKey('userPinned')) {
      final rawPinned = args['userPinned'];
      if (rawPinned is! bool) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "userPinned" must be a boolean.',
        );
      }
      userPinned = rawPinned;
    }

    final result = hasFolderId && hasDigest
        ? await knowledgeService.fileSession(
            sessionId: sessionId,
            sourceNodeId: sourceNodeId,
            folderId: folderIdValue,
            tags: tags,
            proposeNewTags: proposeNewTags,
            digestSummary: digestSummary,
            userPinned: userPinned,
            actor: CurationActor.agent,
          )
        : hasFolderId
        ? await knowledgeService.fileSession(
            sessionId: sessionId,
            sourceNodeId: sourceNodeId,
            folderId: folderIdValue,
            tags: tags,
            proposeNewTags: proposeNewTags,
            userPinned: userPinned,
            actor: CurationActor.agent,
          )
        : hasDigest
        ? await knowledgeService.fileSession(
            sessionId: sessionId,
            sourceNodeId: sourceNodeId,
            tags: tags,
            proposeNewTags: proposeNewTags,
            digestSummary: digestSummary,
            userPinned: userPinned,
            actor: CurationActor.agent,
          )
        : await knowledgeService.fileSession(
            sessionId: sessionId,
            sourceNodeId: sourceNodeId,
            tags: tags,
            proposeNewTags: proposeNewTags,
            userPinned: userPinned,
            actor: CurationActor.agent,
          );

    if (!result.ok) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.badRequest,
        body: result.toJson(),
      );
    }
    final overlay = knowledgeService.getOverlay(sourceNodeId, sessionId);
    return PdaMcpToolResult.ok(<String, Object?>{
      ...result.toJson(),
      if (overlay != null) 'overlay': overlay.toJson(),
    });
  }

  Future<PdaMcpToolResult> _handleUpsertFolder(
    Map<String, Object?> args,
  ) async {
    final folderId = (args['folderId'] as String?)?.trim();
    final archive = args['archive'] == true;
    if (archive) {
      if (folderId == null || folderId.isEmpty) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "folderId" is required when archive=true.',
        );
      }
      final result = await knowledgeService.archiveFolder(
        folderId: folderId,
        actor: CurationActor.agent,
      );
      if (!result.ok) {
        final code = result.conflictCode == 'folder_not_found'
            ? HttpStatus.notFound
            : HttpStatus.badRequest;
        return PdaMcpToolResult(statusCode: code, body: result.toJson());
      }
      final updated = knowledgeService.getFolder(folderId);
      return PdaMcpToolResult.ok(<String, Object?>{
        ...result.toJson(),
        if (updated != null) 'folder': updated.toJson(),
      });
    }

    final rawName = args['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "name" is required and must be a non-empty string.',
      );
    }

    FolderScope? scope;
    if (args.containsKey('scope') && args['scope'] != null) {
      final rawScope = args['scope'];
      if (rawScope != 'isolated' && rawScope != 'personalMesh') {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "scope" must be "isolated" or "personalMesh".',
        );
      }
      scope = FolderScope.fromWire(rawScope as String);
    }

    RetentionState? retention;
    if (args.containsKey('retention') && args['retention'] != null) {
      final rawRetention = args['retention'];
      if (rawRetention != 'active' &&
          rawRetention != 'parked' &&
          rawRetention != 'archived') {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "retention" must be "active", "parked", or "archived".',
        );
      }
      retention = RetentionState.fromWire(rawRetention as String);
    }

    List<String>? anchorTags;
    if (args.containsKey('anchorTags') && args['anchorTags'] != null) {
      final rawAnchorTags = args['anchorTags'];
      if (rawAnchorTags is! List<Object?>) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "anchorTags" must be an array of strings.',
        );
      }
      anchorTags = rawAnchorTags
          .whereType<String>()
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList(growable: false);
    }

    final beforeIds = knowledgeService
        .listFolders(includeArchived: true)
        .map((f) => f.id)
        .toSet();

    final result = await knowledgeService.upsertFolder(
      folderId: folderId,
      name: rawName.trim(),
      icon: args['icon'] as String?,
      colorToken: args['colorToken'] as String?,
      scope: scope,
      retention: retention,
      autoFile: args['autoFile'] as bool?,
      radarEligible: args['radarEligible'] as bool?,
      anchorTags: anchorTags,
      actor: CurationActor.agent,
    );
    if (!result.ok) {
      final status = result.conflictCode == 'active_folder_cap_reached'
          ? HttpStatus.conflict
          : HttpStatus.badRequest;
      return PdaMcpToolResult(statusCode: status, body: result.toJson());
    }

    TopicFolder? folder;
    if (folderId != null && folderId.isNotEmpty) {
      folder = knowledgeService.getFolder(folderId);
    } else {
      for (final candidate in knowledgeService.listFolders(
        includeArchived: true,
      )) {
        if (!beforeIds.contains(candidate.id)) {
          folder = candidate;
          break;
        }
      }
    }
    return PdaMcpToolResult.ok(<String, Object?>{
      ...result.toJson(),
      if (folder != null) 'folder': folder.toJson(),
    });
  }

  Future<PdaMcpToolResult> _handleCompact(Map<String, Object?> args) async {
    final rawMode = args['mode'];
    if (rawMode is! String || rawMode.trim().isEmpty) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" is required and must be "dryRun", "apply", or "undo".',
      );
    }
    final mode = rawMode.trim();
    if (mode != 'dryRun' && mode != 'apply' && mode != 'undo') {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "dryRun", "apply", or "undo".',
      );
    }

    if (mode == 'undo') {
      final rawUndoPatchId = args['undoPatchId'];
      if (rawUndoPatchId is! String || rawUndoPatchId.trim().isEmpty) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "undoPatchId" is required when mode="undo".',
        );
      }
      final result = knowledgeService.undoPatch(
        targetPatchId: rawUndoPatchId.trim(),
        actor: CurationActor.agent,
      );
      if (!result.ok) {
        final status = result.conflictCode == 'undo_snapshot_missing'
            ? HttpStatus.notFound
            : HttpStatus.badRequest;
        return PdaMcpToolResult(statusCode: status, body: result.toJson());
      }
      return PdaMcpToolResult.ok(<String, Object?>{
        ...result.toJson(),
        'mode': 'undo',
      });
    }

    final merges = _parseSynonymMerges(args['synonymMerges']);
    if (merges == null) {
      return PdaMcpToolResult.error(
        HttpStatus.badRequest,
        'Argument "synonymMerges" must be an array of '
        '{"aliasNormalized": string, "canonicalTagId": string}.',
      );
    }

    if (mode == 'dryRun') {
      final report = knowledgeService.evaluateCompaction(
        proposedSynonymMerges: merges,
      );
      return PdaMcpToolResult.ok(<String, Object?>{
        'ok': true,
        'mode': 'dryRun',
        'report': report.toJson(),
      });
    }

    int? expectedRev;
    final rawExpectedRev = args['expectedRev'];
    if (rawExpectedRev != null) {
      if (rawExpectedRev is! num || rawExpectedRev < 0) {
        return PdaMcpToolResult.error(
          HttpStatus.badRequest,
          'Argument "expectedRev" must be a non-negative integer.',
        );
      }
      expectedRev = rawExpectedRev.toInt();
    }

    final outcome = await knowledgeService.applyCompaction(
      expectedRev: expectedRev,
      proposedSynonymMerges: merges,
      actor: CurationActor.agent,
    );
    if (!outcome.result.ok) {
      final status = outcome.result.conflictCode == 'compaction_stale'
          ? HttpStatus.conflict
          : HttpStatus.badRequest;
      return PdaMcpToolResult(
        statusCode: status,
        body: <String, Object?>{
          ...outcome.result.toJson(),
          'mode': 'apply',
          'report': outcome.report.toJson(),
        },
      );
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      ...outcome.result.toJson(),
      'mode': 'apply',
      'report': outcome.report.toJson(),
    });
  }

  List<TagAlias>? _parseSynonymMerges(Object? raw) {
    if (raw == null) return const <TagAlias>[];
    if (raw is! List<Object?>) return null;
    final out = <TagAlias>[];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final item in raw) {
      if (item is! Map<Object?, Object?>) return null;
      final aliasNormalized = (item['aliasNormalized'] as String?)?.trim();
      final canonicalTagId = (item['canonicalTagId'] as String?)?.trim();
      if (aliasNormalized == null ||
          aliasNormalized.isEmpty ||
          canonicalTagId == null ||
          canonicalTagId.isEmpty) {
        return null;
      }
      out.add(
        TagAlias(
          aliasNormalized: aliasNormalized,
          canonicalTagId: canonicalTagId,
          createdAtMs: nowMs,
          reason: item['reason'] as String?,
        ),
      );
    }
    return List<TagAlias>.unmodifiable(out);
  }
}
