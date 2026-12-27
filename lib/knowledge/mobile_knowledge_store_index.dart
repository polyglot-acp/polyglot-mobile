part of 'mobile_knowledge_store.dart';

/// Stage 2 secondary lookup indexes and [KnowledgeCardIndexPort] query methods
/// for [MobileKnowledgeStore] (`ADR 0016 Stage 2`).
///
/// Maintained incrementally on every card/edge upsert and rebuilt cleanly on
/// snapshot load, transaction rollback, and optimistic outbox projection so
/// searches, session-anchor landmarks, and incident edge reads never fall back
/// to silent full-table scans.
extension _MobileKnowledgeStoreIndexing on MobileKnowledgeStore {
  static String _folderIndexKey(String? folderId) =>
      isInboxFolderId(folderId) ? '__inbox__' : folderId!.trim();

  static Set<String> _indexTokensForCard(KnowledgeCard card) {
    final out = <String>{
      ...tokenizeKnowledgeText(card.title),
      ...tokenizeKnowledgeText(card.summary),
    };
    for (final entity in card.entities) {
      final lower = entity.trim().toLowerCase();
      if (lower.isNotEmpty) out.add(lower);
      out.addAll(tokenizeKnowledgeText(entity));
    }
    for (final tag in card.topicTags) {
      final norm = normalizeTagName(tag);
      if (norm.isNotEmpty) out.add(norm);
    }
    return out;
  }

  void _deindexCard(KnowledgeCard oldCard) {
    _activeCardIds.remove(oldCard.id);
    _activeMocIds.remove(oldCard.id);

    final fKey = _folderIndexKey(oldCard.folderId);
    final folderBucket = _cardsByFolderId[fKey];
    if (folderBucket != null) {
      folderBucket.remove(oldCard.id);
      if (folderBucket.isEmpty) _cardsByFolderId.remove(fKey);
    }

    for (final anchor in oldCard.anchors) {
      final bucket = _cardsBySessionId[anchor.sessionId];
      if (bucket != null) {
        bucket.remove(oldCard.id);
        if (bucket.isEmpty) _cardsBySessionId.remove(anchor.sessionId);
      }
    }
    for (final tag in oldCard.topicTags) {
      final bucket = _cardsByTag[tag];
      if (bucket != null) {
        bucket.remove(oldCard.id);
        if (bucket.isEmpty) _cardsByTag.remove(tag);
      }
    }
    for (final token in _indexTokensForCard(oldCard)) {
      final bucket = _cardsByToken[token];
      if (bucket != null) {
        bucket.remove(oldCard.id);
        if (bucket.isEmpty) _cardsByToken.remove(token);
      }
    }
  }

  void _indexCard(KnowledgeCard card) {
    if (card.isDeleted) return;
    _activeCardIds.add(card.id);
    if (card.isMoc) {
      _activeMocIds.add(card.id);
    }
    final fKey = _folderIndexKey(card.folderId);
    _cardsByFolderId.putIfAbsent(fKey, () => <String>{}).add(card.id);

    for (final anchor in card.anchors) {
      if (anchor.sessionId.isNotEmpty) {
        _cardsBySessionId
            .putIfAbsent(anchor.sessionId, () => <String>{})
            .add(card.id);
      }
    }
    for (final tag in card.topicTags) {
      _cardsByTag.putIfAbsent(tag, () => <String>{}).add(card.id);
    }
    for (final token in _indexTokensForCard(card)) {
      _cardsByToken.putIfAbsent(token, () => <String>{}).add(card.id);
    }
  }

  void _deindexEdge(KnowledgeEdge oldEdge) {
    for (final endpoint in <String>[oldEdge.fromId, oldEdge.toId]) {
      final bucket = _edgesByCardId[endpoint];
      if (bucket != null) {
        bucket.remove(oldEdge.id);
        if (bucket.isEmpty) _edgesByCardId.remove(endpoint);
      }
    }
  }

  void _indexEdge(KnowledgeEdge edge) {
    _edgesByCardId.putIfAbsent(edge.fromId, () => <String>{}).add(edge.id);
    _edgesByCardId.putIfAbsent(edge.toId, () => <String>{}).add(edge.id);
  }

  void _rebuildSecondaryIndexes() {
    _activeCardIds.clear();
    _activeMocIds.clear();
    _cardsByFolderId.clear();
    _cardsBySessionId.clear();
    _cardsByTag.clear();
    _cardsByToken.clear();
    _edgesByCardId.clear();

    for (final card in _cards.values) {
      _indexCard(card);
    }
    for (final edge in _edges.values) {
      _indexEdge(edge);
    }
  }

  List<KnowledgeCard> _searchCardsIndexed(
    String query, {
    String? folderId,
    KnowledgeCardKind? kind,
    String? tagId,
    Set<String>? requiredTags,
    String? scope,
    bool includeDeleted = false,
    bool Function(KnowledgeCard card)? accept,
    int limit = 20,
  }) {
    if (limit <= 0) return const <KnowledgeCard>[];
    final trimmedQuery = query.trim();
    final normalizedTag = (tagId != null && tagId.trim().isNotEmpty)
        ? canonicalTagIdFor(tagId)
        : null;
    final allRequiredTags = <String>{
      if (normalizedTag != null && normalizedTag.isNotEmpty) normalizedTag,
      ...?requiredTags,
    };

    // Resolve narrowest secondary index bucket first (zero silent full scans
    // for active queries; includeDeleted still uses bounded map iteration).
    Iterable<KnowledgeCard> candidatePool;
    if (includeDeleted) {
      candidatePool = _cards.values;
    } else {
      Iterable<String> candidateIds;
      if (allRequiredTags.isNotEmpty) {
        Set<String>? intersected;
        for (final tag in allRequiredTags) {
          final bucket = _cardsByTag[tag];
          if (bucket == null || bucket.isEmpty) {
            return const <KnowledgeCard>[];
          }
          if (intersected == null) {
            intersected = Set<String>.of(bucket);
          } else {
            intersected.retainAll(bucket);
            if (intersected.isEmpty) return const <KnowledgeCard>[];
          }
        }
        if (kind == KnowledgeCardKind.moc) {
          intersected!.retainAll(_activeMocIds);
        }
        if (folderId != null) {
          intersected!.retainAll(
            _cardsByFolderId[_folderIndexKey(folderId)] ?? const <String>{},
          );
        }
        candidateIds = intersected!;
      } else if (kind == KnowledgeCardKind.moc) {
        if (folderId != null) {
          final folderSet =
              _cardsByFolderId[_folderIndexKey(folderId)] ?? const <String>{};
          candidateIds = _activeMocIds.where(folderSet.contains);
        } else {
          candidateIds = _activeMocIds;
        }
      } else if (trimmedQuery.isNotEmpty) {
        final qTokens = tokenizeKnowledgeText(trimmedQuery);
        final qLower = trimmedQuery.toLowerCase();
        final matched = <String>{};
        final direct = _cardsByToken[qLower];
        if (direct != null) matched.addAll(direct);
        for (final tok in qTokens) {
          final hits = _cardsByToken[tok];
          if (hits != null) matched.addAll(hits);
        }
        if (folderId != null) {
          final folderSet =
              _cardsByFolderId[_folderIndexKey(folderId)] ?? const <String>{};
          matched.retainAll(folderSet);
        }
        candidateIds = matched;
      } else if (folderId != null) {
        candidateIds =
            _cardsByFolderId[_folderIndexKey(folderId)] ?? const <String>{};
      } else {
        candidateIds = _activeCardIds;
      }

      candidatePool = candidateIds
          .map((id) => _cards[id])
          .whereType<KnowledgeCard>();
    }

    final normalizedScope = (scope != null && scope.trim().isNotEmpty)
        ? normalizeKnowledgeScope(scope).toLowerCase()
        : null;
    final queryTokens = tokenizeKnowledgeText(trimmedQuery);
    final queryLower = trimmedQuery.toLowerCase();

    final scored = <({KnowledgeCard card, double score})>[];
    for (final card in candidatePool) {
      if (!includeDeleted && card.isDeleted) continue;
      if (folderId != null) {
        if (folderId == '__inbox__') {
          if (card.folderId != null && card.folderId!.isNotEmpty) continue;
        } else if (card.folderId != folderId) {
          continue;
        }
      }
      if (kind != null && card.kind != kind) continue;
      if (allRequiredTags.isNotEmpty &&
          !allRequiredTags.every(card.topicTags.contains)) {
        continue;
      }
      if (normalizedScope != null &&
          normalizeKnowledgeScope(card.scope).toLowerCase() !=
              normalizedScope) {
        continue;
      }
      if (accept != null && !accept(card)) continue;

      if (trimmedQuery.isEmpty) {
        scored.add((card: card, score: 0.0));
        continue;
      }
      final score = scoreKnowledgeCard(
        card,
        queryRaw: trimmedQuery,
        queryLower: queryLower,
        queryTokens: queryTokens,
      );
      if (score > 0.0) {
        scored.add((card: card, score: score));
      }
    }

    scored.sort((a, b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      final timeCmp = b.card.updatedAtMs.compareTo(a.card.updatedAtMs);
      if (timeCmp != 0) return timeCmp;
      return a.card.id.compareTo(b.card.id);
    });
    return scored.take(limit).map((e) => e.card).toList(growable: false);
  }

  List<KnowledgeCard> _listCardsBySessionAnchorIndexed(
    String sessionId, {
    String? nodeId,
  }) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return const <KnowledgeCard>[];
    final ids = _cardsBySessionId[trimmed];
    if (ids == null || ids.isEmpty) return const <KnowledgeCard>[];
    return defaultListCardsBySessionAnchor(
      ids.map((id) => _cards[id]).whereType<KnowledgeCard>(),
      sessionId: trimmed,
      nodeId: nodeId,
    );
  }

  List<KnowledgeEdge> _listEdgesForCardIndexed(
    String cardId, {
    KnowledgeEdgeKind? kind,
    bool includeDeleted = false,
  }) {
    final trimmed = cardId.trim();
    if (trimmed.isEmpty) return const <KnowledgeEdge>[];
    final edgeIds = _edgesByCardId[trimmed];
    if (edgeIds == null || edgeIds.isEmpty) return const <KnowledgeEdge>[];
    final edges = edgeIds
        .map((id) => _edges[id])
        .whereType<KnowledgeEdge>()
        .where((e) => includeDeleted || !e.isDeleted);
    return defaultListEdgesForCard(edges, cardId: trimmed, kind: kind);
  }
}
