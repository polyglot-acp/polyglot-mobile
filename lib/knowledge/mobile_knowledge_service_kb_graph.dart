part of 'mobile_knowledge_service.dart';

/// Stage 2 Knowledge Graph edge mutations, Stage A $O(1)$ retrieval funnel, and
/// Stage B Auto-MOC consolidation APIs for [MobileKnowledgeService]
/// (`ADR 0016 Stage 2`).
extension MobileKnowledgeServiceKbGraph on MobileKnowledgeService {
  /// Creates or reversibly soft-deletes a typed directional [KnowledgeEdge]
  /// (`belongs_to_moc`, `related_to`, `supersedes`, `contradicts`).
  ///
  /// Enforces [FolderScope.isolated], scoped `supersedes`, and `userPinned`
  /// protections before queueing into `kb_sync_outbox`.
  Future<MobileKnowledgeMutationResult> linkEdge({
    required String fromCardId,
    required String toCardId,
    required KnowledgeEdgeKind kind,
    String? scope,
    String? reason,
    bool remove = false,
    String? callerFolderId,
    CurationActor actor = CurationActor.user,
    String? clientOpId,
  }) {
    final cleanFrom = fromCardId.trim();
    final cleanTo = toCardId.trim();
    if (cleanFrom.isEmpty || cleanTo.isEmpty) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_argument',
          error: 'fromCardId and toCardId must be non-empty.',
        ),
      );
    }
    if (cleanFrom == cleanTo) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'invalid_edge',
          error: 'Cannot self-link card "$cleanFrom".',
        ),
      );
    }

    final fromCard = _store.getCard(cleanFrom);
    final toCard = _store.getCard(cleanTo);
    final foldersById = _foldersById();

    if (callerFolderId != null) {
      if ((fromCard != null &&
              !areFolderIsolationScopesCompatible(
                sourceFolderId: callerFolderId,
                targetFolderId: fromCard.folderId,
                foldersById: foldersById,
              )) ||
          (toCard != null &&
              !areFolderIsolationScopesCompatible(
                sourceFolderId: callerFolderId,
                targetFolderId: toCard.folderId,
                foldersById: foldersById,
              ))) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            conflictCode: 'isolation_boundary_crossed',
            error:
                'Cannot link cards across a FolderScope.isolated boundary.',
          ),
        );
      }
    }

    // Locate any existing matching directional edge via secondary index.
    KnowledgeEdge? existingEdge;
    for (final edge in _store.listEdgesForCard(
      cleanFrom,
      kind: kind,
      includeDeleted: true,
    )) {
      if (edge.fromId == cleanFrom && edge.toId == cleanTo) {
        existingEdge = edge;
        break;
      }
    }

    if (remove) {
      if (existingEdge == null || existingEdge.isDeleted) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            conflictCode: 'edge_not_found',
            error:
                'No active ${kind.wireValue} edge found from "$cleanFrom" to '
                '"$cleanTo".',
          ),
        );
      }
      if (existingEdge.createdBy.isHuman && !actor.isHuman) {
        return Future<MobileKnowledgeMutationResult>.value(
          MobileKnowledgeMutationResult(
            ok: false,
            rev: _store.currentRev,
            entityId: existingEdge.id,
            conflictCode: 'edge_protected',
            error:
                'Edge "${existingEdge.id}" was created by a human user and '
                'cannot be removed by ${actor.wireValue}.',
          ),
        );
      }
      return submitPatch(
        ops: <CurationOp>[
          CurationOp(
            op: 'delete_edge',
            fields: <String, Object?>{'edgeId': existingEdge.id},
          ),
        ],
        actor: actor,
        clientOpId: clientOpId,
        entityId: existingEdge.id,
        reason: reason ?? 'kb_unlink_edge',
      );
    }

    if (fromCard == null || fromCard.isDeleted) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'card_not_found',
          error: 'Source card "$cleanFrom" does not exist or is deleted.',
        ),
      );
    }
    if (toCard == null || toCard.isDeleted) {
      return Future<MobileKnowledgeMutationResult>.value(
        MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'card_not_found',
          error: 'Target card "$cleanTo" does not exist or is deleted.',
        ),
      );
    }

    final edgeId = existingEdge?.id ??
        (kind == KnowledgeEdgeKind.belongsToMoc
            ? 'edge-moc-$cleanFrom--$cleanTo'
            : 'edge-${kind.wireValue}-$cleanFrom--$cleanTo');

    final fields = <String, Object?>{
      'id': edgeId,
      'fromId': cleanFrom,
      'toId': cleanTo,
      'kind': kind.wireValue,
      if (scope != null && scope.trim().isNotEmpty)
        'scope': normalizeKnowledgeScope(scope),
      'createdAtMs': _clock(),
    };

    return submitPatch(
      ops: <CurationOp>[CurationOp(op: 'upsert_edge', fields: fields)],
      actor: actor,
      clientOpId: clientOpId,
      entityId: edgeId,
      reason: reason ?? 'kb_link_edge',
    );
  }

  /// Builds the strictly $O(1)$-bounded Stage A retrieval funnel (`<= 5`
  /// related cards + `<= 3` candidate MOCs, `<= 2,500` tokens).
  ///
  /// Local-first by default (`embeddingProvider == null`). When an external
  /// cloud [KnowledgeEmbeddingProvider] is attached, [KbConsolidator.buildFunnel]
  /// enforces [canSendCardToCloudEmbedding] so `FolderScope.isolated` cards
  /// are NEVER transmitted.
  Future<StageAFunnelPackage> buildStageAFunnel({
    KnowledgeCard? targetCard,
    String? folderId,
    String? queryText,
    int maxRelatedCards = KnowledgeGuardrails.maxStageARelatedCards,
    int maxCandidateMocs = KnowledgeGuardrails.maxStageACandidateMocs,
  }) => consolidator.buildFunnel(
    _store,
    targetCard: targetCard,
    folderId: folderId,
    queryText: queryText,
    embeddingProvider: _embeddingProvider,
    maxRelatedCards: maxRelatedCards,
    maxCandidateMocs: maxCandidateMocs,
  );

  MobileKbConsolidationOutcome _rejectedConsolidation({
    required String? folderId,
    required bool isolatedContext,
    required String conflictCode,
    required String error,
    required bool dryRun,
  }) => MobileKbConsolidationOutcome(
    funnel: StageAFunnelPackage(
      folderId: folderId,
      isolatedContext: isolatedContext,
      relatedCards: const <KnowledgeCard>[],
      candidateMocs: const <KnowledgeCard>[],
      promptContext: '',
      estimatedTokens: 0,
      utf8ByteLength: 0,
    ),
    report: ConsolidationEvalReport(
      baseRev: _store.currentRev,
      proposedOps: const <CurationOp>[],
    ),
    result: MobileKnowledgeMutationResult(
      ok: false,
      rev: _store.currentRev,
      conflictCode: conflictCode,
      error: error,
    ),
    dryRun: dryRun,
  );

  /// Builds an isolated/bounded scratch [InMemoryKnowledgeStore] for Stage B
  /// consolidation while keeping tombstoned MOC IDs reserved (preventing ID
  /// collisions & dangling edges) and pinning existing MOC citations.
  InMemoryKnowledgeStore _buildScopedConsolidationStore({
    required Map<String, TopicFolder> foldersById,
    required String? effectiveFolderId,
    required String? callerFolderId,
    List<KnowledgeCard>? selectedCards,
  }) {
    bool isFolderVisible(String? candidateFolderId) {
      if (callerFolderId != null &&
          !areFolderIsolationScopesCompatible(
            sourceFolderId: callerFolderId,
            targetFolderId: candidateFolderId,
            foldersById: foldersById,
          )) {
        return false;
      }
      if (effectiveFolderId != null) {
        if (effectiveFolderId == '__inbox__') {
          return isInboxFolderId(candidateFolderId);
        }
        return candidateFolderId == effectiveFolderId;
      }
      return true;
    }

    final scopedCardsById = <String, KnowledgeCard>{};
    if (selectedCards != null) {
      for (final card in selectedCards) {
        scopedCardsById[card.id] = card;
      }
      final activeMocs = _store.searchCardsFiltered(
        '',
        folderId: effectiveFolderId,
        kind: KnowledgeCardKind.moc,
        accept: (moc) => isFolderVisible(moc.folderId),
        limit: 200,
      );
      for (final moc in activeMocs) {
        scopedCardsById[moc.id] = moc;
        for (final citedId in groundingValidator.extractCitedCardIds(
          moc.summary,
        )) {
          if (scopedCardsById.containsKey(citedId)) continue;
          final cited = _store.getCard(citedId);
          if (cited != null &&
              !cited.isDeleted &&
              isFolderVisible(cited.folderId)) {
            scopedCardsById[citedId] = cited.copyWith(userPinned: true);
          }
        }
      }
    } else {
      for (final card in _store.listCards(includeDeleted: false)) {
        if (isFolderVisible(card.folderId)) {
          scopedCardsById[card.id] = card;
        }
      }
    }

    // Preserve soft-deleted MOC IDs so KbConsolidator.evaluate reserves their
    // deterministic IDs instead of colliding and emitting dangling edges.
    for (final card in _store.listCards(includeDeleted: true)) {
      if (card.isDeleted && card.isMoc && !scopedCardsById.containsKey(card.id)) {
        scopedCardsById[card.id] = card;
      }
    }

    final scopedEdgesById = <String, KnowledgeEdge>{};
    for (final cardId in scopedCardsById.keys) {
      for (final edge in _store.listEdgesForCard(
        cardId,
        includeDeleted: true,
      )) {
        if (scopedCardsById.containsKey(edge.fromId) &&
            scopedCardsById.containsKey(edge.toId)) {
          scopedEdgesById[edge.id] = edge;
        }
      }
    }

    final scoped = InMemoryKnowledgeStore(
      authorityNodeId: _store.authorityNodeId,
      initialRev: _store.currentRev,
    );
    scoped.replaceFromSnapshot(
      KnowledgeSnapshot(
        rev: _store.currentRev,
        authorityNodeId: _store.authorityNodeId,
        folders: _store.listFolders(includeArchived: true),
        tags: _store.listTags(includePruned: true),
        aliases: _store.listAliases(),
        overlays: const <SessionOverlay>[],
        cards: scopedCardsById.values.toList(growable: false),
        edges: scopedEdgesById.values.toList(growable: false),
        generatedAtMs: _clock(),
      ),
    );
    return scoped;
  }

  /// Runs the two-stage $O(1)$ local Knowledge Base consolidation & Auto-MOC
  /// synthesis funnel (`ADR 0016 Stage 2`), supporting `dryRun` preview,
  /// optimistic `expectedRev` CAS, and reversible `patchId` undo.
  Future<MobileKbConsolidationOutcome> consolidateCards({
    String? folderId,
    List<String>? candidateCardIds,
    int? expectedRev,
    bool dryRun = false,
    int maxCandidates =
        KnowledgeGuardrails.maxStageARelatedCards +
        KnowledgeGuardrails.maxStageACandidateMocs,
    int autoMocClusterThreshold = KnowledgeGuardrails.autoMocClusterThreshold,
    int maxAutoMocsPerPass = KnowledgeGuardrails.maxAutoMocsPerPass,
    String? callerFolderId,
    CurationActor actor = CurationActor.librarian,
    String? clientOpId,
  }) async {
    final foldersById = _foldersById();
    final cleanFolder = folderId?.trim();
    var effectiveFolderId =
        (cleanFolder != null && cleanFolder.isNotEmpty) ? cleanFolder : null;

    var callerIsIsolated = false;
    if (callerFolderId != null) {
      if (!isInboxFolderId(callerFolderId)) {
        final callerFolder = foldersById[callerFolderId.trim()];
        callerIsIsolated =
            callerFolder == null ||
            callerFolder.policy.scope == FolderScope.isolated;
      }
      if (effectiveFolderId != null &&
          !areFolderIsolationScopesCompatible(
            sourceFolderId: callerFolderId,
            targetFolderId: effectiveFolderId,
            foldersById: foldersById,
          )) {
        return _rejectedConsolidation(
          folderId: callerFolderId,
          isolatedContext: callerIsIsolated,
          conflictCode: 'isolation_boundary_crossed',
          error:
              'Cannot consolidate folder "$effectiveFolderId" from an '
              'incompatible isolation scope.',
          dryRun: dryRun,
        );
      }
      if (effectiveFolderId == null && callerIsIsolated) {
        effectiveFolderId = callerFolderId.trim();
      }
    }

    final boundedMaxCandidates = maxCandidates.clamp(1, 25);
    final maxMocs = boundedMaxCandidates <
            KnowledgeGuardrails.maxStageACandidateMocs
        ? boundedMaxCandidates
        : KnowledgeGuardrails.maxStageACandidateMocs;
    final maxRelated = (boundedMaxCandidates - maxMocs).clamp(
      0,
      KnowledgeGuardrails.maxStageARelatedCards,
    );

    KnowledgeCard? targetCard;
    KnowledgeStore evalStore = _store;
    if (candidateCardIds != null && candidateCardIds.isNotEmpty) {
      final candidateIds = candidateCardIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .take(boundedMaxCandidates)
          .toSet();
      final selectedCards = <KnowledgeCard>[];
      for (final id in candidateIds) {
        final card = _store.getCard(id);
        if (card == null || card.isDeleted) continue;
        if (callerFolderId != null &&
            !areFolderIsolationScopesCompatible(
              sourceFolderId: callerFolderId,
              targetFolderId: card.folderId,
              foldersById: foldersById,
            )) {
          return _rejectedConsolidation(
            folderId: callerFolderId,
            isolatedContext: callerIsIsolated,
            conflictCode: 'isolation_boundary_crossed',
            error:
                'Candidate card "$id" crosses a FolderScope.isolated '
                'boundary.',
            dryRun: dryRun,
          );
        }
        selectedCards.add(card);
      }
      if (selectedCards.isNotEmpty) {
        targetCard = selectedCards.first;
      }

      evalStore = _buildScopedConsolidationStore(
        foldersById: foldersById,
        effectiveFolderId: effectiveFolderId,
        callerFolderId: callerFolderId,
        selectedCards: selectedCards,
      );
    } else if (callerFolderId != null && effectiveFolderId == null) {
      // Non-isolated caller with no explicit folderId: exclude isolated folders
      // so consolidation neither leaks nor mutates FolderScope.isolated vaults.
      evalStore = _buildScopedConsolidationStore(
        foldersById: foldersById,
        effectiveFolderId: null,
        callerFolderId: callerFolderId,
      );
    }

    final funnel = await consolidator.buildFunnel(
      evalStore,
      targetCard: targetCard,
      folderId: effectiveFolderId,
      embeddingProvider: _embeddingProvider,
      maxRelatedCards: maxRelated,
      maxCandidateMocs: maxMocs,
    );

    final report = consolidator.evaluate(
      evalStore,
      folderId: effectiveFolderId,
      nowMs: _clock(),
      autoMocClusterThreshold: autoMocClusterThreshold,
      maxAutoMocsPerPass: maxAutoMocsPerPass,
    );

    if (dryRun) {
      return MobileKbConsolidationOutcome(
        funnel: funnel,
        report: report,
        result: MobileKnowledgeMutationResult(
          ok: true,
          rev: _store.currentRev,
          appliedOpCount: 0,
        ),
        dryRun: true,
      );
    }

    final casRev = expectedRev ?? report.baseRev;
    if (casRev != _store.currentRev) {
      return MobileKbConsolidationOutcome(
        funnel: funnel,
        report: report,
        result: MobileKnowledgeMutationResult(
          ok: false,
          rev: _store.currentRev,
          conflictCode: 'compaction_stale',
          error:
              'expectedRev $casRev does not match currentRev '
              '${_store.currentRev}.',
        ),
        dryRun: false,
      );
    }

    if (!report.hasChanges) {
      return MobileKbConsolidationOutcome(
        funnel: funnel,
        report: report,
        result: MobileKnowledgeMutationResult(
          ok: true,
          rev: _store.currentRev,
          appliedOpCount: 0,
        ),
        dryRun: false,
      );
    }

    // When the caller explicitly passes expectedRev, enforce it strictly both
    // locally and on the Primary Authority. When omitted and no prior offline
    // outbox patches are pending, bind CAS to report.baseRev; if prior offline
    // patches are queued in FIFO outbox, leave patch expectedRev unset so
    // draining those earlier local patches on reconnect does not self-stale
    // this queued consolidation patch.
    final patchExpectedRev =
        expectedRev ?? (pendingOutboxCount == 0 ? report.baseRev : null);
    final mutation = await submitPatch(
      ops: report.proposedOps,
      actor: actor,
      expectedRev: patchExpectedRev,
      clientOpId: clientOpId,
      reason: 'stage2_auto_moc_consolidation',
    );
    return MobileKbConsolidationOutcome(
      funnel: funnel,
      report: report,
      result: mutation,
      dryRun: false,
    );
  }
}
