part of 'mobile_knowledge_service.dart';

/// Resolved Stage 2 Knowledge Card inspection bundle returned by
/// [MobileKnowledgeServiceKb.readCardWithGraph] for Spatial Navigation UI
/// (Index Lens, Jump Breadcrumb, Card Detail) and `polyglot_kb_read`.
@immutable
final class KnowledgeCardGraphView {
  const KnowledgeCardGraphView({
    required this.card,
    this.edges = const <KnowledgeEdge>[],
    this.anchors = const <SourceAnchor>[],
    this.linkedCards = const <KnowledgeCard>[],
  });

  final KnowledgeCard card;
  final List<KnowledgeEdge> edges;
  final List<SourceAnchor> anchors;
  final List<KnowledgeCard> linkedCards;

  Map<String, Object?> toJson({
    bool includeEdges = true,
    bool includeAnchors = true,
  }) {
    final cardMap = card.toJson();
    if (!includeAnchors) {
      cardMap.remove('anchors');
    }
    return <String, Object?>{
      'card': cardMap,
      if (includeEdges)
        'edges': edges.map((e) => e.toJson()).toList(growable: false),
      if (includeAnchors)
        'anchors': anchors.map((a) => a.toJson()).toList(growable: false),
    };
  }
}

/// Structured result returned by [MobileKnowledgeServiceKb.consolidateCards]
/// pairing Stage A funnel telemetry, Stage B evaluation proposals, and the
/// reversible mutation outcome (`patchId` ready for 1-tap Undo).
@immutable
final class MobileKbConsolidationOutcome {
  const MobileKbConsolidationOutcome({
    required this.funnel,
    required this.report,
    required this.result,
    required this.dryRun,
  });

  final StageAFunnelPackage funnel;
  final ConsolidationEvalReport report;
  final MobileKnowledgeMutationResult result;
  final bool dryRun;

  Map<String, Object?> toJson() => <String, Object?>{
    ...result.toJson(),
    'mode': dryRun ? 'dry_run' : 'apply',
    'funnel': funnel.toJson(),
    'report': report.toJson(),
  };
}

/// Headless Stage 2 Knowledge Base, Black Hole Crystallize, Spatial Navigation,
/// and $O(1)$ Auto-MOC Consolidation APIs for [MobileKnowledgeService]
/// (`ADR 0016 Stage 2`, ready for Wave C1 UI and symmetric `polyglot_kb_*` MCP).
extension MobileKnowledgeServiceKb on MobileKnowledgeService {
  KnowledgeCard? getCard(String cardId) => _store.getCard(cardId);

  List<KnowledgeCard> listCards({bool includeDeleted = false}) =>
      _store.listCards(includeDeleted: includeDeleted);

  List<KnowledgeEdge> listEdges({bool includeDeleted = false}) =>
      _store.listEdges(includeDeleted: includeDeleted);

  Map<String, TopicFolder> _foldersById() => <String, TopicFolder>{
    for (final f in _store.listFolders(includeArchived: true)) f.id: f,
  };

  /// Privacy gate (`ADR 0016 Stage 2`): returns `false` (fail-closed) whenever
  /// [card] is deleted, resides in a [FolderScope.isolated] folder, or
  /// references an unresolvable folder ID.
  bool isCardEligibleForCloudEmbedding(KnowledgeCard card) =>
      canSendCardToCloudEmbedding(card, _foldersById());

  /// Resolves the logical topic folder ID of [sessionId] if filed, or `null`
  /// when unfiled/unknown.
  String? folderIdForSession(String? sessionId) {
    final clean = sessionId?.trim() ?? '';
    if (clean.isEmpty) return null;
    final overlay = findOverlayForSessionId(clean);
    final fId = overlay?.folderId?.trim();
    return (fId == null || fId.isEmpty) ? null : fId;
  }

  /// Searches Knowledge Cards using [MobileKnowledgeStore]'s secondary indexes
  /// (for Bottom Index Lens and `polyglot_kb_search`), enforcing
  /// [FolderScope.isolated] zero-bleed and canonical tag alias folding.
  List<KnowledgeCard> searchCards(
    String query, {
    String? folderId,
    KnowledgeCardKind? kind,
    String? tagId,
    List<String>? tags,
    String? scope,
    bool includeArchived = false,
    bool includeIsolated = false,
    String? callerFolderId,
    int limit = 20,
  }) {
    if (limit <= 0) return const <KnowledgeCard>[];

    final foldersById = _foldersById();
    final resolver = _engine.aliasResolver;
    final cleanFolder = folderId?.trim();
    final effectiveFolderFilter =
        (cleanFolder != null && cleanFolder.isNotEmpty) ? cleanFolder : null;

    // Resolve all requested tags (aliases fold transparently).
    final requiredTags = <String>[];
    if (tagId != null && tagId.trim().isNotEmpty) {
      final resolved = resolver.resolveToCanonicalTagId(tagId);
      if (resolved.isNotEmpty && !requiredTags.contains(resolved)) {
        requiredTags.add(resolved);
      }
    }
    if (tags != null) {
      for (final raw in tags) {
        final resolved = resolver.resolveToCanonicalTagId(raw);
        if (resolved.isNotEmpty && !requiredTags.contains(resolved)) {
          requiredTags.add(resolved);
        }
      }
    }

    // Fail-closed isolation check when callerFolderId is provided.
    final hasCallerScope = callerFolderId != null;
    if (hasCallerScope && effectiveFolderFilter != null) {
      if (!areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: effectiveFolderFilter,
        foldersById: foldersById,
      )) {
        return const <KnowledgeCard>[];
      }
    }

    // If caller resides inside an isolated folder and didn't specify folderId,
    // lock the query strictly to the caller's isolated folder.
    String? queryFolderFilter = effectiveFolderFilter;
    if (queryFolderFilter == null &&
        hasCallerScope &&
        !isInboxFolderId(callerFolderId)) {
      final callerFolder = foldersById[callerFolderId.trim()];
      if (callerFolder == null ||
          callerFolder.policy.scope == FolderScope.isolated) {
        queryFolderFilter = callerFolderId.trim();
      }
    }

    bool passesPolicy(KnowledgeCard card) {
      if (!includeArchived) {
        if (card.isDeleted) return false;
        if (card.folderId != null &&
            (foldersById[card.folderId!]?.isArchived ?? false)) {
          return false;
        }
      }
      if (hasCallerScope) {
        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: callerFolderId,
          targetFolderId: card.folderId,
          foldersById: foldersById,
        )) {
          return false;
        }
      } else if (!includeIsolated &&
          (effectiveFolderFilter == null ||
              effectiveFolderFilter == '__inbox__')) {
        if (!isInboxFolderId(card.folderId)) {
          final folder = foldersById[card.folderId!.trim()];
          if (folder == null || folder.policy.scope == FolderScope.isolated) {
            return false;
          }
        }
      }
      return true;
    }

    return _store.searchCardsFiltered(
      query,
      folderId: queryFolderFilter,
      kind: kind,
      requiredTags: requiredTags.isEmpty ? null : requiredTags.toSet(),
      scope: scope,
      includeDeleted: includeArchived,
      accept: passesPolicy,
      limit: limit,
    );
  }

  /// Lists active Knowledge Cards anchored to [sessionId] (optionally filtered
  /// by [nodeId]) via [MobileKnowledgeStore]'s `sessionId` secondary index.
  ///
  /// Used by Wave C1's invisible Semantic Scrubber to render crystallized card
  /// landmarks without scanning the full card table.
  List<KnowledgeCard> listCardsForSession(
    String sessionId, {
    String? nodeId,
  }) => _store.listCardsBySessionAnchor(sessionId, nodeId: nodeId);

  /// Reads a single Knowledge Card along with its incident active edges,
  /// [SourceAnchor] list, and resolved neighbor cards.
  ///
  /// Enforces [FolderScope.isolated] compatibility whenever [callerFolderId]
  /// is supplied.
  KnowledgeCardGraphView? readCardWithGraph(
    String cardId, {
    bool includeEdges = true,
    bool includeAnchors = true,
    bool includeDeleted = false,
    String? callerFolderId,
  }) {
    final cleanId = cardId.trim();
    if (cleanId.isEmpty) return null;
    final card = _store.getCard(cleanId);
    if (card == null) return null;
    if (card.isDeleted && !includeDeleted) return null;

    final foldersById = _foldersById();
    if (callerFolderId != null &&
        !areFolderIsolationScopesCompatible(
          sourceFolderId: callerFolderId,
          targetFolderId: card.folderId,
          foldersById: foldersById,
        )) {
      return null;
    }

    final edges = includeEdges
        ? _store
              .listEdgesForCard(cleanId, includeDeleted: false)
              .where((edge) {
                final neighborId =
                    edge.fromId == cleanId ? edge.toId : edge.fromId;
                final neighbor = _store.getCard(neighborId);
                if (neighbor == null) return true;
                return areFolderIsolationScopesCompatible(
                  sourceFolderId: card.folderId,
                  targetFolderId: neighbor.folderId,
                  foldersById: foldersById,
                );
              })
              .toList(growable: false)
        : const <KnowledgeEdge>[];

    final linkedCards = <KnowledgeCard>[];
    if (includeEdges) {
      final seenNeighborIds = <String>{};
      for (final edge in edges) {
        final neighborId = edge.fromId == cleanId ? edge.toId : edge.fromId;
        if (!seenNeighborIds.add(neighborId)) continue;
        final neighbor = _store.getCard(neighborId);
        if (neighbor != null && !neighbor.isDeleted) {
          linkedCards.add(neighbor);
        }
      }
    }

    return KnowledgeCardGraphView(
      card: card,
      edges: List<KnowledgeEdge>.unmodifiable(edges),
      anchors: includeAnchors
          ? List<SourceAnchor>.unmodifiable(card.anchors)
          : const <SourceAnchor>[],
      linkedCards: List<KnowledgeCard>.unmodifiable(linkedCards),
    );
  }

  /// Captures or updates a Stage 2 [KnowledgeCard] (`atomic` or `moc`) via a
  /// reversible [CurationPatch], returning `patchId` for 1-tap Undo/Dismiss
  /// and `entityId` for the created/updated `cardId`.
  Future<MobileKnowledgeMutationResult> crystallizeCard({
    String? cardId,
    required String title,
    required String summary,
    List<String>? entities,
    List<String>? topicTags,
    String? folderId,
    List<SourceAnchor>? anchors,
    String? scope,
    KnowledgeCardKind kind = KnowledgeCardKind.atomic,
    bool? userPinned,
    String? embeddingModel,
    bool replaceTags = false,
    String? callerFolderId,
    CurationActor actor = CurationActor.user,
    String? clientOpId,
    String? patchId,
    String? reason,
  }) {
    final cleanTitle = title.trim();
    final cleanSummary = summary.trim();
    if (cleanTitle.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'Card title must be non-empty.',
        ),
      );
    }
    if (cleanSummary.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'Card summary must be non-empty.',
        ),
      );
    }

    final resolvedCardId = (cardId != null && cardId.trim().isNotEmpty)
        ? cardId.trim()
        : _deriveCardId(cleanTitle, kind: kind);
    final existing = _store.getCard(resolvedCardId);

    if (existing != null && existing.userPinned && !actor.isHuman) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          entityId: resolvedCardId,
          conflictCode: 'card_pinned',
          error:
              'Card "$resolvedCardId" is userPinned and cannot be modified by '
              '${actor.wireValue}.',
        ),
      );
    }
    if (existing != null && existing.isDeleted && !actor.isHuman) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          entityId: resolvedCardId,
          conflictCode: 'card_deleted',
          error: 'Card "$resolvedCardId" is deleted and cannot be modified.',
        ),
      );
    }

    final effectiveKind = existing != null && !actor.isHuman
        ? existing.kind
        : kind;
    final cleanAnchors = anchors
        ?.map(
          (a) => SourceAnchor(
            nodeId: a.nodeId.trim().isNotEmpty
                ? a.nodeId.trim()
                : localAnchorNodeId,
            sessionId: a.sessionId.trim(),
            entryId: (a.entryId?.trim().isNotEmpty == true)
                ? a.entryId!.trim()
                : null,
          ),
        )
        .where((a) => a.sessionId.isNotEmpty)
        .toList(growable: false);

    final totalAnchors =
        (cleanAnchors?.length ?? 0) + (existing?.anchors.length ?? 0);
    if (effectiveKind == KnowledgeCardKind.atomic && totalAnchors == 0) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          entityId: resolvedCardId,
          conflictCode: 'missing_anchors',
          error:
              'Atomic KnowledgeCard "$resolvedCardId" requires at least one '
              'SourceAnchor.',
        ),
      );
    }

    final foldersById = _foldersById();
    final targetFolderId = folderId != null
        ? (isInboxFolderId(folderId) ? null : folderId.trim())
        : existing?.folderId;

    if (callerFolderId != null) {
      final callerMatchesTarget = areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: targetFolderId,
        foldersById: foldersById,
      );
      final callerMatchesExisting =
          existing == null ||
          areFolderIsolationScopesCompatible(
            sourceFolderId: callerFolderId,
            targetFolderId: existing.folderId,
            foldersById: foldersById,
          );
      if (!callerMatchesTarget || !callerMatchesExisting) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            entityId: resolvedCardId,
            conflictCode: 'isolation_boundary_crossed',
            error:
                'Cannot write card "$resolvedCardId" across a '
                'FolderScope.isolated boundary.',
          ),
        );
      }
    }
    if (existing != null &&
        !actor.isHuman &&
        !areFolderIsolationScopesCompatible(
          sourceFolderId: existing.folderId,
          targetFolderId: targetFolderId,
          foldersById: foldersById,
        )) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          entityId: resolvedCardId,
          conflictCode: 'isolation_boundary_crossed',
          error:
              'Autonomous actors cannot move card "$resolvedCardId" across '
              'a FolderScope.isolated boundary.',
        ),
      );
    }

    // Fail-closed cloud embedding privacy guard for isolated folders.
    final cleanEmbeddingModel = embeddingModel?.trim();
    if (cleanEmbeddingModel != null && cleanEmbeddingModel.isNotEmpty) {
      final probe = KnowledgeCard(
        id: resolvedCardId,
        folderId: targetFolderId,
        kind: effectiveKind,
        title: cleanTitle,
        summary: cleanSummary,
        createdAtMs: _clock(),
        updatedAtMs: _clock(),
      );
      final isExternal = _embeddingProvider?.isExternalCloud ?? true;
      if (isExternal && !canSendCardToCloudEmbedding(probe, foldersById)) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            entityId: resolvedCardId,
            conflictCode: 'cloud_embedding_isolated_forbidden',
            error:
                'Cards in FolderScope.isolated folders cannot use external '
                'cloud embedding model "$cleanEmbeddingModel".',
          ),
        );
      }
    }

    final now = _clock();
    final effectivePinned = actor.isHuman
        ? (userPinned ?? existing?.userPinned ?? false)
        : (existing?.userPinned ?? false);
    final effectiveScope = (scope != null && scope.trim().isNotEmpty)
        ? normalizeKnowledgeScope(scope)
        : (existing?.scope ?? defaultKnowledgeScope);
    final effectiveTags = (replaceTags && actor.isHuman)
        ? (topicTags ?? const <String>[])
        : <String>[...?existing?.topicTags, ...?topicTags];
    final effectiveAnchors = <SourceAnchor>[
      ...?existing?.anchors,
      ...?cleanAnchors,
    ];

    final fields = <String, Object?>{
      'id': resolvedCardId,
      if (folderId != null) 'folderId': targetFolderId,
      'kind': effectiveKind.wireValue,
      'title': cleanTitle,
      'summary': cleanSummary,
      'entities': ?entities,
      'topicTags': ?topicTags,
      if (cleanAnchors != null)
        'anchors': cleanAnchors.map((a) => a.toJson()).toList(growable: false),
      if (scope != null && scope.trim().isNotEmpty)
        'scope': normalizeKnowledgeScope(scope),
      'userPinned': ?userPinned,
      if (cleanEmbeddingModel != null && cleanEmbeddingModel.isNotEmpty)
        'embeddingModel': cleanEmbeddingModel,
      if (replaceTags && actor.isHuman) 'replaceTags': true,
    };

    final ops = <CurationOp>[CurationOp(op: 'upsert_card', fields: fields)];

    // Instant structural MOC attachment (ADR 0016): attach non-pinned atomic
    // cards to an existing compatible non-tombstoned active MOC inside the
    // same atomic CurationPatch (undo-safe, zero counter wait).
    if (effectiveKind == KnowledgeCardKind.atomic &&
        !effectivePinned &&
        effectiveAnchors.isNotEmpty) {
      final candidateCard = KnowledgeCard(
        id: resolvedCardId,
        folderId: targetFolderId,
        kind: KnowledgeCardKind.atomic,
        title: cleanTitle,
        summary: cleanSummary,
        entities: entities ?? existing?.entities ?? const <String>[],
        topicTags: effectiveTags,
        anchors: effectiveAnchors,
        scope: effectiveScope,
        userPinned: false,
        createdAtMs: existing?.createdAtMs ?? now,
        updatedAtMs: now,
      );
      final compatibleMoc = consolidator.findCompatibleExistingMoc(
        _store,
        candidateCard,
      );
      if (compatibleMoc != null) {
        ops.add(
          consolidator.buildBelongsToMocEdgeOp(
            candidateCard,
            compatibleMoc.id,
            now,
          ),
        );
      }
    }

    return submitPatch(
      ops: ops,
      actor: actor,
      patchId: patchId,
      clientOpId: clientOpId,
      entityId: resolvedCardId,
      reason: reason ?? 'kb_crystallize',
    );
  }

  /// Headless backend action for the Black Hole `◉ N` → `Crystallize → KB`
  /// spatial capture gesture (`ADR 0016 Stage 2`).
  ///
  /// Preserves zero-friction capture (no mandatory folder/tag prompt), merges
  /// exact [SourceAnchor] provenance back-links, enforces [FolderScope.isolated]
  /// boundaries across fused anchors, and returns `patchId` for 1-tap Undo.
  Future<MobileKnowledgeMutationResult> crystallizeFromAnchors({
    required List<SourceAnchor> anchors,
    required String title,
    required String summary,
    List<String>? entities,
    List<String>? topicTags,
    String? folderId,
    String? scope,
    bool userPinned = false,
    CurationActor actor = CurationActor.user,
    String? clientOpId,
    String? reason,
  }) {
    final normalizedAnchors = <SourceAnchor>[];
    final seenKeys = <String>{};
    for (final raw in anchors) {
      final sid = raw.sessionId.trim();
      if (sid.isEmpty) continue;
      final normalized = SourceAnchor(
        nodeId: raw.nodeId.trim().isNotEmpty
            ? raw.nodeId.trim()
            : localAnchorNodeId,
        sessionId: sid,
        entryId: (raw.entryId?.trim().isNotEmpty == true)
            ? raw.entryId!.trim()
            : null,
      );
      if (seenKeys.add(normalized.fullKey)) {
        normalizedAnchors.add(normalized);
      }
    }
    if (normalizedAnchors.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'missing_anchors',
          error: 'At least one valid SourceAnchor is required to crystallize.',
        ),
      );
    }

    // Enforce FolderScope.isolated containment across fused anchors so
    // isolated session excerpts can never bleed into Inbox or another Space.
    final foldersById = _foldersById();
    final isolatedAnchorFolders = <String>{};
    final allAnchorFolderIds = <String?>{};
    for (final anchor in normalizedAnchors) {
      final overlay =
          _store.getOverlay(anchor.sessionKey) ??
          findOverlayForSessionId(
            anchor.sessionId,
            preferredNodeId: anchor.nodeId,
          );
      final overlayFolderId = overlay?.folderId?.trim();
      final effective =
          (overlayFolderId == null || overlayFolderId.isEmpty)
              ? null
              : overlayFolderId;
      allAnchorFolderIds.add(effective);
      if (effective != null) {
        final folder = foldersById[effective];
        if (folder == null || folder.policy.scope == FolderScope.isolated) {
          isolatedAnchorFolders.add(effective);
        }
      }
    }

    var resolvedFolderId = (folderId != null && folderId.trim().isNotEmpty)
        ? folderId.trim()
        : null;
    if (isolatedAnchorFolders.isNotEmpty) {
      if (isolatedAnchorFolders.length > 1 || allAnchorFolderIds.length > 1) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            conflictCode: 'isolation_boundary_crossed',
            error:
                'Cannot fuse anchors across incompatible FolderScope.isolated '
                'boundaries.',
          ),
        );
      }
      final soleIsolated = isolatedAnchorFolders.single;
      if (resolvedFolderId != null && resolvedFolderId != soleIsolated) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            conflictCode: 'isolation_boundary_crossed',
            error:
                'Anchors from isolated folder "$soleIsolated" cannot be '
                'crystallized into "$resolvedFolderId".',
          ),
        );
      }
      resolvedFolderId = soleIsolated;
    }

    return crystallizeCard(
      title: title,
      summary: summary,
      entities: entities,
      topicTags: topicTags,
      folderId: resolvedFolderId,
      anchors: normalizedAnchors,
      scope: scope,
      kind: KnowledgeCardKind.atomic,
      userPinned: userPinned,
      actor: actor,
      clientOpId: clientOpId,
      reason: reason ?? 'black_hole_crystallize',
    );
  }

  /// Soft-deletes a [KnowledgeCard] reversibly via `delete_card`.
  Future<MobileKnowledgeMutationResult> deleteCard({
    required String cardId,
    CurationActor actor = CurationActor.user,
    String? clientOpId,
    String? reason,
  }) {
    final cleanId = cardId.trim();
    if (cleanId.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'cardId must be non-empty.',
        ),
      );
    }
    final existing = _store.getCard(cleanId);
    if (existing == null || existing.isDeleted) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          entityId: cleanId,
          conflictCode: 'card_not_found',
          error: 'Unknown KnowledgeCard "$cleanId".',
        ),
      );
    }
    if (existing.userPinned && !actor.isHuman) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          entityId: cleanId,
          conflictCode: 'card_pinned',
          error: 'Card "$cleanId" is userPinned and cannot be deleted.',
        ),
      );
    }
    return submitPatch(
      ops: <CurationOp>[
        CurationOp(
          op: 'delete_card',
          fields: <String, Object?>{'cardId': cleanId},
        ),
      ],
      actor: actor,
      clientOpId: clientOpId,
      entityId: cleanId,
      reason: reason ?? 'kb_delete_card',
    );
  }

  String _deriveCardId(String title, {required KnowledgeCardKind kind}) {
    final prefix = kind == KnowledgeCardKind.moc ? 'moc' : 'card';
    final slug = normalizeTagName(title);
    final shortId = _idGenerator().substring(0, 8);
    if (slug.isEmpty) {
      return '$prefix-$shortId';
    }
    final cappedSlug = slug.length > 36 ? slug.substring(0, 36) : slug;
    final candidate = '$prefix-$cappedSlug-$shortId';
    if (_store.getCard(candidate) == null) {
      return candidate;
    }
    return '$prefix-$shortId-${_idGenerator().substring(0, 6)}';
  }
}
