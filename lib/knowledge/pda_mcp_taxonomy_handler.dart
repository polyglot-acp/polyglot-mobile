import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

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
/// [MobileKnowledgeService] as a [PolyglotMcpRouter] [McpHostExtension].
final class PdaMcpTaxonomyHandler implements McpHostExtension {
  const PdaMcpTaxonomyHandler({required this.knowledgeService});

  final MobileKnowledgeService knowledgeService;

  @override
  String get id => 'polyglot_taxonomy';

  @override
  List<Map<String, Object?>> get toolDefinitions =>
      pdaTaxonomyMcpToolDefinitions;

  @override
  String? get additionalInstructions => null;

  @override
  bool get injectNodeIdProperty => true;

  @override
  bool handlesTool(String toolName) => isTaxonomyTool(toolName);

  static bool isTaxonomyTool(String toolName) =>
      PdaTaxonomyMcpToolNames.all.contains(toolName);

  @override
  Future<McpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async {
    switch (toolName) {
      case PdaTaxonomyMcpToolNames.catalog:
        return _handleCatalog(args);
      case PdaTaxonomyMcpToolNames.listSessions:
        return _handleListSessions(args);
      case PdaTaxonomyMcpToolNames.fileSession:
        return _handleFileSession(
          args,
          callerSessionId: context.callerSessionId,
        );
      case PdaTaxonomyMcpToolNames.upsertFolder:
        return _handleUpsertFolder(args);
      case PdaTaxonomyMcpToolNames.compact:
        return _handleCompact(args);
      default:
        return null;
    }
  }

  McpToolResult _handleCatalog(Map<String, Object?> args) {
    final includeArchived = args['includeArchived'] == true;
    final includePruned = args['includePruned'] == true;
    final catalog = knowledgeService.exportCatalog(
      includeArchived: includeArchived,
      includePruned: includePruned,
    );
    return McpToolResult.ok(<String, Object?>{'ok': true, ...catalog});
  }

  McpToolResult _handleListSessions(Map<String, Object?> args) {
    final folderIdArg = _parseOptionalString(args, 'folderId');
    if (folderIdArg.error != null) return folderIdArg.error!;
    final folderId =
        folderIdArg.value != null && folderIdArg.value!.trim().isNotEmpty
        ? folderIdArg.value!.trim()
        : null;

    final tagArg = _parseOptionalString(args, 'tag');
    if (tagArg.error != null) return tagArg.error!;
    final tag = tagArg.value != null && tagArg.value!.trim().isNotEmpty
        ? tagArg.value!.trim()
        : null;

    RetentionState? retention;
    final retentionArg = _parseOptionalString(args, 'retention');
    if (retentionArg.error != null) return retentionArg.error!;
    if (retentionArg.value != null && retentionArg.value!.trim().isNotEmpty) {
      final clean = retentionArg.value!.trim();
      if (clean != 'active' && clean != 'parked' && clean != 'archived') {
        return McpToolResult.error(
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
        return McpToolResult.error(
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
        return McpToolResult.error(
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
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'rev': knowledgeService.currentRev,
      'count': sessions.length,
      'sessions': sessions.map((o) => o.toJson()).toList(growable: false),
    });
  }

  Future<McpToolResult> _handleFileSession(
    Map<String, Object?> args, {
    String? callerSessionId,
  }) async {
    final sessionIdArg = _parseOptionalString(args, 'sessionId');
    if (sessionIdArg.error != null) return sessionIdArg.error!;
    final sessionId =
        sessionIdArg.value != null && sessionIdArg.value!.trim().isNotEmpty
        ? sessionIdArg.value!.trim()
        : (callerSessionId?.trim() ?? '');
    if (sessionId.isEmpty) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "sessionId" is required and must be a non-empty string.',
      );
    }

    final sourceNodeArg = _parseOptionalString(args, 'sourceNodeId');
    if (sourceNodeArg.error != null) return sourceNodeArg.error!;
    final sourceNodeId =
        sourceNodeArg.value != null && sourceNodeArg.value!.trim().isNotEmpty
        ? sourceNodeArg.value!.trim()
        : knowledgeService.localAnchorNodeId;

    final folderIdArg = _parseOptionalString(args, 'folderId');
    if (folderIdArg.error != null) return folderIdArg.error!;
    final clearFolder =
        args.containsKey('folderId') &&
        (folderIdArg.value == null || folderIdArg.value!.trim().isEmpty);

    final tagsArg = _parseOptionalStringList(args, 'tags');
    if (tagsArg.error != null) return tagsArg.error!;

    final proposeArg = _parseOptionalStringList(args, 'proposeNewTags');
    if (proposeArg.error != null) return proposeArg.error!;

    final digestArg = _parseOptionalString(args, 'digestSummary');
    if (digestArg.error != null) return digestArg.error!;
    final clearDigest =
        args.containsKey('digestSummary') &&
        (digestArg.value == null || digestArg.value!.trim().isEmpty);

    final pinnedArg = _parseOptionalBool(args, 'userPinned');
    if (pinnedArg.error != null) return pinnedArg.error!;

    final result = await knowledgeService.fileSession(
      sessionId: sessionId,
      sourceNodeId: sourceNodeId,
      folderId: clearFolder ? null : folderIdArg.value,
      clearFolder: clearFolder,
      tags: tagsArg.value,
      proposeNewTags: proposeArg.value,
      digestSummary: clearDigest ? null : digestArg.value,
      clearDigest: clearDigest,
      userPinned: pinnedArg.value,
      actor: CurationActor.agent,
    );

    if (!result.ok) {
      return McpToolResult(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          result.conflictCode,
        ),
        body: result.toJson(),
      );
    }
    final overlay = knowledgeService.getOverlay(sourceNodeId, sessionId);
    return McpToolResult.ok(<String, Object?>{
      ...result.toJson(),
      if (overlay != null) 'overlay': overlay.toJson(),
    });
  }

  Future<McpToolResult> _handleUpsertFolder(
    Map<String, Object?> args,
  ) async {
    final folderIdArg = _parseOptionalString(args, 'folderId');
    if (folderIdArg.error != null) return folderIdArg.error!;
    final folderId = folderIdArg.value?.trim();

    final archiveArg = _parseOptionalBool(args, 'archive');
    if (archiveArg.error != null) return archiveArg.error!;
    if (archiveArg.value == true) {
      if (folderId == null || folderId.isEmpty) {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "folderId" is required when archive=true.',
        );
      }
      final result = await knowledgeService.archiveFolder(
        folderId: folderId,
        actor: CurationActor.agent,
      );
      if (!result.ok) {
        return McpToolResult(
          statusCode: KnowledgeConflictCode.httpStatusForWireCode(
            result.conflictCode,
          ),
          body: result.toJson(),
        );
      }
      final updated = knowledgeService.getFolder(folderId);
      return McpToolResult.ok(<String, Object?>{
        ...result.toJson(),
        if (updated != null) 'folder': updated.toJson(),
      });
    }

    final rawName = args['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "name" is required and must be a non-empty string.',
      );
    }

    final iconArg = _parseOptionalString(args, 'icon');
    if (iconArg.error != null) return iconArg.error!;
    final colorTokenArg = _parseOptionalString(args, 'colorToken');
    if (colorTokenArg.error != null) return colorTokenArg.error!;
    final autoFileArg = _parseOptionalBool(args, 'autoFile');
    if (autoFileArg.error != null) return autoFileArg.error!;
    final radarEligibleArg = _parseOptionalBool(args, 'radarEligible');
    if (radarEligibleArg.error != null) return radarEligibleArg.error!;

    FolderScope? scope;
    final scopeArg = _parseOptionalString(args, 'scope');
    if (scopeArg.error != null) return scopeArg.error!;
    if (scopeArg.value != null) {
      final rawScope = scopeArg.value!;
      if (rawScope != 'isolated' && rawScope != 'personalMesh') {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "scope" must be "isolated" or "personalMesh".',
        );
      }
      scope = FolderScope.fromWire(rawScope);
    }

    RetentionState? retention;
    final retentionArg = _parseOptionalString(args, 'retention');
    if (retentionArg.error != null) return retentionArg.error!;
    if (retentionArg.value != null) {
      final rawRetention = retentionArg.value!;
      if (rawRetention != 'active' &&
          rawRetention != 'parked' &&
          rawRetention != 'archived') {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "retention" must be "active", "parked", or "archived".',
        );
      }
      retention = RetentionState.fromWire(rawRetention);
    }

    final anchorTagsArg = _parseOptionalStringList(args, 'anchorTags');
    if (anchorTagsArg.error != null) return anchorTagsArg.error!;

    final result = await knowledgeService.upsertFolder(
      folderId: folderId,
      name: rawName.trim(),
      icon: iconArg.value,
      colorToken: colorTokenArg.value,
      scope: scope,
      retention: retention,
      autoFile: autoFileArg.value,
      radarEligible: radarEligibleArg.value,
      anchorTags: anchorTagsArg.value,
      actor: CurationActor.agent,
    );
    if (!result.ok) {
      return McpToolResult(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          result.conflictCode,
        ),
        body: result.toJson(),
      );
    }

    final resolvedId = result.entityId ?? folderId;
    final folder = (resolvedId != null && resolvedId.isNotEmpty)
        ? knowledgeService.getFolder(resolvedId)
        : null;
    return McpToolResult.ok(<String, Object?>{
      ...result.toJson(),
      if (folder != null) 'folder': folder.toJson(),
    });
  }

  Future<McpToolResult> _handleCompact(Map<String, Object?> args) async {
    final rawMode = args['mode'];
    if (rawMode is! String || rawMode.trim().isEmpty) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" is required and must be "dryRun", "apply", or "undo".',
      );
    }
    final mode = rawMode.trim();
    if (mode != 'dryRun' && mode != 'apply' && mode != 'undo') {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "mode" must be "dryRun", "apply", or "undo".',
      );
    }

    if (mode == 'undo') {
      final rawUndoPatchId = args['undoPatchId'];
      if (rawUndoPatchId is! String || rawUndoPatchId.trim().isEmpty) {
        return McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "undoPatchId" is required when mode="undo".',
        );
      }
      final result = knowledgeService.undoPatch(
        targetPatchId: rawUndoPatchId.trim(),
        actor: CurationActor.agent,
      );
      if (!result.ok) {
        return McpToolResult(
          statusCode: KnowledgeConflictCode.httpStatusForWireCode(
            result.conflictCode,
          ),
          body: result.toJson(),
        );
      }
      return McpToolResult.ok(<String, Object?>{
        ...result.toJson(),
        'mode': 'undo',
      });
    }

    final merges = _parseSynonymMerges(args['synonymMerges']);
    if (merges == null) {
      return McpToolResult.error(
        HttpStatus.badRequest,
        'Argument "synonymMerges" must be an array of '
        '{"aliasNormalized": string, "canonicalTagId": string}.',
      );
    }

    if (mode == 'dryRun') {
      final report = knowledgeService.evaluateCompaction(
        proposedSynonymMerges: merges,
      );
      return McpToolResult.ok(<String, Object?>{
        'ok': true,
        'mode': 'dryRun',
        'report': report.toJson(),
      });
    }

    int? expectedRev;
    final rawExpectedRev = args['expectedRev'];
    if (rawExpectedRev != null) {
      if (rawExpectedRev is! num || rawExpectedRev < 0) {
        return McpToolResult.error(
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
      return McpToolResult(
        statusCode: KnowledgeConflictCode.httpStatusForWireCode(
          outcome.result.conflictCode,
        ),
        body: <String, Object?>{
          ...outcome.result.toJson(),
          'mode': 'apply',
          'report': outcome.report.toJson(),
        },
      );
    }

    return McpToolResult.ok(<String, Object?>{
      ...outcome.result.toJson(),
      'mode': 'apply',
      'report': outcome.report.toJson(),
    });
  }

  static ({String? value, McpToolResult? error}) _parseOptionalString(
    Map<String, Object?> args,
    String key,
  ) {
    final raw = args[key];
    if (raw == null) return (value: null, error: null);
    if (raw is! String) {
      return (
        value: null,
        error: McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "$key" must be a string.',
        ),
      );
    }
    return (value: raw, error: null);
  }

  static ({bool? value, McpToolResult? error}) _parseOptionalBool(
    Map<String, Object?> args,
    String key,
  ) {
    final raw = args[key];
    if (raw == null) return (value: null, error: null);
    if (raw is! bool) {
      return (
        value: null,
        error: McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "$key" must be a boolean.',
        ),
      );
    }
    return (value: raw, error: null);
  }

  static ({List<String>? value, McpToolResult? error})
  _parseOptionalStringList(Map<String, Object?> args, String key) {
    if (!args.containsKey(key) || args[key] == null) {
      return (value: null, error: null);
    }
    final raw = args[key];
    if (raw is! List<Object?>) {
      return (
        value: null,
        error: McpToolResult.error(
          HttpStatus.badRequest,
          'Argument "$key" must be an array of strings.',
        ),
      );
    }
    final items = raw
        .whereType<String>()
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    return (value: items, error: null);
  }

  List<TagAlias>? _parseSynonymMerges(Object? raw) {
    if (raw == null) return const <TagAlias>[];
    if (raw is! List<Object?>) return null;
    final out = <TagAlias>[];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final item in raw) {
      if (item is! Map<Object?, Object?>) return null;
      final rawAlias = item['aliasNormalized'];
      final rawCanonical = item['canonicalTagId'];
      final rawReason = item['reason'];
      if (rawAlias is! String ||
          rawCanonical is! String ||
          (rawReason != null && rawReason is! String)) {
        return null;
      }
      final aliasNormalized = rawAlias.trim();
      final canonicalTagId = rawCanonical.trim();
      if (aliasNormalized.isEmpty || canonicalTagId.isEmpty) {
        return null;
      }
      out.add(
        TagAlias(
          aliasNormalized: aliasNormalized,
          canonicalTagId: canonicalTagId,
          createdAtMs: nowMs,
          reason: rawReason is String ? rawReason : null,
        ),
      );
    }
    return List<TagAlias>.unmodifiable(out);
  }
}
