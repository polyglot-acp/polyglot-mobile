import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';

import '../state/pda_mcp_server.dart';
import 'mobile_knowledge_service.dart';
import 'pda_mcp_kb_tool_definitions.dart';

export 'pda_mcp_kb_tool_definitions.dart';

/// Local handler for the 5 opt-in ADR 0016 Stage 2 `polyglot_kb_*` MCP
/// extension tools mounted on Mobile's `PdaMcpServer`.
///
/// Mirrors `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs` verbatim:
/// strict `additionalProperties: false`, bounded lengths/counts, fail-closed
/// `FolderScope.isolated` containment (including unfiled/sessionless callers),
/// `GroundingValidator` enforcement, scoped `supersedes`, and reversible undo.
final class PdaMcpKbHandler {
  PdaMcpKbHandler({required this.knowledgeService});

  final MobileKnowledgeService knowledgeService;

  static final Map<String, Set<String>> _allowedKeysByTool =
      <String, Set<String>>{
        for (final def in pdaKbMcpToolDefinitions)
          def['name']! as String:
              ((def['inputSchema']! as Map<String, Object?>)['properties']!
                      as Map<String, Object?>)
                  .keys
                  .toSet(),
      };

  static const Set<String> _anchorAllowedKeys = <String>{
    'nodeId',
    'sessionId',
    'entryId',
  };

  static bool isKbTool(String toolName) =>
      PdaKbMcpToolNames.all.contains(toolName);

  /// Dispatches a `polyglot_kb_*` tool call against [knowledgeService].
  Future<PdaMcpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    if (!isKbTool(toolName)) return null;
    try {
      final reader = _KbArgs(args, _allowedKeysByTool[toolName]!);
      // Validate optional nodeId schema even on local execution (empty/non-string
      // values bypass remote forwarding and must still fail closed with 400).
      reader.string('nodeId', maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen);

      switch (toolName) {
        case PdaKbMcpToolNames.crystallize:
          return await _handleCrystallize(
            reader,
            callerSessionId: callerSessionId,
          );
        case PdaKbMcpToolNames.search:
          return _handleSearch(reader, callerSessionId: callerSessionId);
        case PdaKbMcpToolNames.read:
          return _handleRead(reader, callerSessionId: callerSessionId);
        case PdaKbMcpToolNames.linkEdge:
          return await _handleLinkEdge(
            reader,
            callerSessionId: callerSessionId,
          );
        case PdaKbMcpToolNames.consolidate:
          return await _handleConsolidate(
            reader,
            callerSessionId: callerSessionId,
          );
        default:
          return null;
      }
    } on _KbArgError catch (e) {
      return PdaMcpToolResult.error(HttpStatus.badRequest, e.message);
    }
  }

  /// Resolves the caller's isolation scope. Unfiled or sessionless MCP callers
  /// always resolve to `'__inbox__'` (fail-closed against `FolderScope.isolated`).
  String _callerFolderId(String? callerSessionId) {
    final resolved = knowledgeService.folderIdForSession(callerSessionId);
    return (resolved == null || resolved.isEmpty) ? '__inbox__' : resolved;
  }

  Future<PdaMcpToolResult> _handleCrystallize(
    _KbArgs a, {
    String? callerSessionId,
  }) async {
    final cardId = a.string(
      'cardId',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final title = a.string(
      'title',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxTitleLen,
    )!;
    final summary = a.string(
      'summary',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxSummaryLen,
    )!;
    final entities = a.stringList(
      'entities',
      maxItems: PdaKbMcpSchemaBounds.maxEntities,
      maxItemLen: PdaKbMcpSchemaBounds.maxEntityLen,
    );
    final topicTags = a.stringList(
      'topicTags',
      maxItems: PdaKbMcpSchemaBounds.maxTagsPerCard,
      maxItemLen: PdaKbMcpSchemaBounds.maxTagLen,
    );
    final folderId = a.string(
      'folderId',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final anchors = a.anchors();
    final scope = a.string(
      'scope',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final userPinned = a.boolean('userPinned');
    final kind = a.cardKind();

    final resolvedKind =
        kind ??
        (cardId != null ? knowledgeService.getCard(cardId)?.kind : null) ??
        KnowledgeCardKind.atomic;

    final result = await knowledgeService.crystallizeCard(
      cardId: cardId,
      title: title,
      summary: summary,
      entities: entities,
      topicTags: topicTags,
      folderId: folderId,
      anchors: anchors,
      scope: scope,
      userPinned: userPinned,
      kind: resolvedKind,
      callerFolderId: _callerFolderId(callerSessionId),
      actor: CurationActor.agent,
    );
    if (!result.ok) {
      return _conflictResult(result);
    }
    final card = result.entityId != null
        ? knowledgeService.getCard(result.entityId!)
        : null;
    return PdaMcpToolResult.ok(<String, Object?>{
      ...result.toJson(),
      if (card != null) 'card': card.toJson(),
    });
  }

  PdaMcpToolResult _handleSearch(
    _KbArgs a, {
    String? callerSessionId,
  }) {
    final query = a.string(
      'query',
      maxLen: PdaKbMcpSchemaBounds.maxSearchQueryLen,
    );
    final folderId = a.string(
      'folderId',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final tags = a.stringList(
      'tags',
      maxItems: PdaKbMcpSchemaBounds.maxTagsPerCard,
      maxItemLen: PdaKbMcpSchemaBounds.maxTagLen,
    );
    final kind = a.cardKind();
    final includeArchived = a.boolean('includeArchived') ?? false;
    final limit =
        a.integer('limit', min: 1, max: PdaKbMcpSchemaBounds.maxSearchLimit) ??
        10;

    final cards = knowledgeService.searchCards(
      query ?? '',
      folderId: folderId,
      kind: kind,
      tags: tags,
      includeArchived: includeArchived,
      callerFolderId: _callerFolderId(callerSessionId),
      limit: limit,
    );
    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'rev': knowledgeService.currentRev,
      'count': cards.length,
      'cards': cards.map((c) => c.toJson()).toList(growable: false),
    });
  }

  PdaMcpToolResult _handleRead(
    _KbArgs a, {
    String? callerSessionId,
  }) {
    final cardId = a.string(
      'cardId',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    )!;
    final includeEdges = a.boolean('includeEdges') ?? true;
    final includeAnchors = a.boolean('includeAnchors') ?? true;

    final rawCard = knowledgeService.getCard(cardId);
    if (rawCard == null || rawCard.isDeleted) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.notFound,
        body: <String, Object?>{
          'ok': false,
          'conflictCode': 'card_not_found',
          'error': 'Unknown KnowledgeCard "$cardId".',
        },
      );
    }

    final view = knowledgeService.readCardWithGraph(
      cardId,
      includeEdges: includeEdges,
      includeAnchors: includeAnchors,
      callerFolderId: _callerFolderId(callerSessionId),
    );
    if (view == null) {
      return PdaMcpToolResult(
        statusCode: HttpStatus.forbidden,
        body: <String, Object?>{
          'ok': false,
          'conflictCode': 'isolation_boundary_crossed',
          'error':
              'Card "$cardId" is outside the caller isolation boundary.',
        },
      );
    }

    return PdaMcpToolResult.ok(<String, Object?>{
      'ok': true,
      'rev': knowledgeService.currentRev,
      ...view.toJson(
        includeEdges: includeEdges,
        includeAnchors: includeAnchors,
      ),
    });
  }

  Future<PdaMcpToolResult> _handleLinkEdge(
    _KbArgs a, {
    String? callerSessionId,
  }) async {
    final fromCardId = a.string(
      'fromCardId',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    )!;
    final toCardId = a.string(
      'toCardId',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    )!;
    final edgeTypeRaw = a.string(
      'edgeType',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    )!;
    final edgeKind = _parseEdgeType(edgeTypeRaw);
    final scope = a.string(
      'scope',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final reason = a.string(
      'reason',
      maxLen: PdaKbMcpSchemaBounds.maxReasonLen,
    );
    final remove = a.boolean('remove') ?? false;

    final result = await knowledgeService.linkEdge(
      fromCardId: fromCardId,
      toCardId: toCardId,
      kind: edgeKind,
      scope: scope,
      reason: reason,
      remove: remove,
      callerFolderId: _callerFolderId(callerSessionId),
      actor: CurationActor.agent,
    );
    if (!result.ok) {
      return _conflictResult(result);
    }
    return PdaMcpToolResult.ok(<String, Object?>{
      ...result.toJson(),
      'edgeType': edgeKind.wireValue,
      'removed': remove,
    });
  }

  Future<PdaMcpToolResult> _handleConsolidate(
    _KbArgs a, {
    String? callerSessionId,
  }) async {
    final mode = a.string(
      'mode',
      required: true,
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    )!;
    if (mode != 'dry_run' && mode != 'apply' && mode != 'undo') {
      throw const _KbArgError(
        'Argument "mode" must be "dry_run", "apply", or "undo".',
      );
    }

    final callerFolder = _callerFolderId(callerSessionId);
    if (mode == 'undo') {
      final patchId = a.string(
        'patchId',
        required: true,
        maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
      )!;
      final res = knowledgeService.undoPatch(
        targetPatchId: patchId,
        actor: CurationActor.librarian,
        callerFolderId: callerFolder,
      );
      if (!res.ok) return _conflictResult(res);
      return PdaMcpToolResult.ok(<String, Object?>{
        ...res.toJson(),
        'mode': 'undo',
      });
    }

    final folderId = a.string(
      'folderId',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final candidateCardIds = a.stringList(
      'candidateCardIds',
      minItems: 1,
      maxItems: PdaKbMcpSchemaBounds.maxConsolidateCandidates,
      maxItemLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    final expectedRev = a.integer('expectedRev', min: 0);
    final maxCandidates =
        a.integer(
          'maxCandidates',
          min: 1,
          max: PdaKbMcpSchemaBounds.maxConsolidateCandidates,
        ) ??
        8;

    final outcome = await knowledgeService.consolidateCards(
      folderId: folderId,
      candidateCardIds: candidateCardIds,
      expectedRev: expectedRev,
      dryRun: mode == 'dry_run',
      maxCandidates: maxCandidates,
      callerFolderId: callerFolder,
      actor: CurationActor.librarian,
    );
    if (!outcome.result.ok) {
      return PdaMcpToolResult(
        statusCode: _statusCodeForConflict(outcome.result.conflictCode),
        body: outcome.toJson(),
      );
    }
    return PdaMcpToolResult.ok(outcome.toJson());
  }

  static KnowledgeEdgeKind _parseEdgeType(String raw) => switch (raw) {
    'belongs_to_moc' => KnowledgeEdgeKind.belongsToMoc,
    'related_to' => KnowledgeEdgeKind.relatedTo,
    'supersedes' => KnowledgeEdgeKind.supersedes,
    'contradicts' => KnowledgeEdgeKind.contradicts,
    _ => throw const _KbArgError(
      'Argument "edgeType" must be one of "belongs_to_moc", "related_to", '
      '"supersedes", or "contradicts".',
    ),
  };

  static PdaMcpToolResult _conflictResult(MobileKnowledgeMutationResult res) =>
      PdaMcpToolResult(
        statusCode: _statusCodeForConflict(res.conflictCode),
        body: res.toJson(),
      );

  static int _statusCodeForConflict(String? conflictCode) =>
      switch (conflictCode) {
        'isolation_boundary_crossed' ||
        'cloud_embedding_isolated_forbidden' ||
        'card_pinned' ||
        'edge_protected' ||
        'patch_protected' => HttpStatus.forbidden,
        'card_not_found' ||
        'edge_not_found' ||
        'undo_snapshot_missing' => HttpStatus.notFound,
        'compaction_stale' ||
        'grounding_failed' ||
        'invalid_supersedes_scope' ||
        'invalid_supersedes_endpoints' ||
        'undo_requires_primary_authority' => HttpStatus.conflict,
        _ => HttpStatus.badRequest,
      };
}

final class _KbArgError implements Exception {
  const _KbArgError(this.message);
  final String message;
}

/// Compact strict JSON-Schema argument reader enforcing `additionalProperties: false`
/// and exact Stage 2 bounds from [PdaKbMcpSchemaBounds].
final class _KbArgs {
  _KbArgs(this._args, Set<String> allowedKeys) {
    _checkAllowed(_args, allowedKeys, 'arguments');
  }

  final Map<String, Object?> _args;

  static void _checkAllowed(
    Map<String, Object?> map,
    Set<String> allowed,
    String context,
  ) {
    for (final key in map.keys) {
      if (!allowed.contains(key)) {
        throw _KbArgError(
          'Unexpected property "$key" in $context (additionalProperties=false).',
        );
      }
    }
  }

  String? string(
    String key, {
    bool required = false,
    required int maxLen,
    Map<String, Object?>? source,
    String? label,
  }) {
    final map = source ?? _args;
    final name = label ?? key;
    if (!map.containsKey(key) || map[key] == null) {
      if (required) {
        throw _KbArgError(
          'Argument "$name" is required and must be a non-empty string.',
        );
      }
      return null;
    }
    final raw = map[key];
    if (raw is! String) {
      throw _KbArgError('Argument "$name" must be a string.');
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw _KbArgError('Argument "$name" must be at least 1 character(s).');
    }
    if (trimmed.length > maxLen) {
      throw _KbArgError('Argument "$name" exceeds maximum length ($maxLen).');
    }
    return trimmed;
  }

  bool? boolean(String key) {
    if (!_args.containsKey(key) || _args[key] == null) return null;
    final raw = _args[key];
    if (raw is! bool) {
      throw _KbArgError('Argument "$key" must be a boolean.');
    }
    return raw;
  }

  int? integer(String key, {required int min, int? max}) {
    if (!_args.containsKey(key) || _args[key] == null) return null;
    final raw = _args[key];
    if (raw is! int) {
      throw _KbArgError('Argument "$key" must be an integer.');
    }
    if (raw < min || (max != null && raw > max)) {
      final range = max != null ? '$min..=$max' : '>= $min';
      throw _KbArgError('Argument "$key" must be in range $range.');
    }
    return raw;
  }

  List<String>? stringList(
    String key, {
    int minItems = 0,
    required int maxItems,
    required int maxItemLen,
  }) {
    if (!_args.containsKey(key) || _args[key] == null) return null;
    final raw = _args[key];
    if (raw is! List<Object?>) {
      throw _KbArgError('Argument "$key" must be an array of strings.');
    }
    if (raw.length < minItems) {
      throw _KbArgError('Argument "$key" must contain at least $minItems item(s).');
    }
    if (raw.length > maxItems) {
      throw _KbArgError('Argument "$key" exceeds maximum length ($maxItems).');
    }
    final out = <String>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! String) {
        throw _KbArgError('Argument "$key[$i]" must be a string.');
      }
      final trimmed = item.trim();
      if (trimmed.isEmpty || trimmed.length > maxItemLen) {
        throw _KbArgError(
          'Argument "$key[$i]" must be 1..=$maxItemLen characters.',
        );
      }
      out.add(trimmed);
    }
    return out;
  }

  KnowledgeCardKind? cardKind() {
    final raw = string(
      'cardKind',
      maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
    );
    if (raw == null) return null;
    if (raw != 'atomic' && raw != 'moc') {
      throw const _KbArgError('Argument "cardKind" must be "atomic" or "moc".');
    }
    return KnowledgeCardKind.fromWire(raw);
  }

  List<SourceAnchor>? anchors() {
    if (!_args.containsKey('anchors') || _args['anchors'] == null) return null;
    final raw = _args['anchors'];
    if (raw is! List<Object?>) {
      throw const _KbArgError('Argument "anchors" must be an array.');
    }
    if (raw.length > PdaKbMcpSchemaBounds.maxAnchorsPerCard) {
      throw const _KbArgError(
        'Argument "anchors" exceeds maximum length '
        '(${PdaKbMcpSchemaBounds.maxAnchorsPerCard}).',
      );
    }
    final out = <SourceAnchor>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is! Map<Object?, Object?>) {
        throw _KbArgError('Argument "anchors[$i]" must be an object.');
      }
      final map = entry.cast<String, Object?>();
      _checkAllowed(map, PdaMcpKbHandler._anchorAllowedKeys, 'anchors[$i]');
      final nodeId = string(
        'nodeId',
        required: true,
        maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
        source: map,
        label: 'anchors[$i].nodeId',
      )!;
      final sessionId = string(
        'sessionId',
        required: true,
        maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
        source: map,
        label: 'anchors[$i].sessionId',
      )!;
      final entryId = string(
        'entryId',
        maxLen: PdaKbMcpSchemaBounds.maxIdentifierLen,
        source: map,
        label: 'anchors[$i].entryId',
      );
      out.add(
        SourceAnchor(nodeId: nodeId, sessionId: sessionId, entryId: entryId),
      );
    }
    return out;
  }
}
