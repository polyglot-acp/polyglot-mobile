import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/hub_knowledge_sync_port.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';

/// Recording fake external cloud [KnowledgeEmbeddingProvider] used to prove
/// fail-closed `FolderScope.isolated` privacy invariants (`ADR 0016 Stage 2`).
final class _RecordingCloudEmbeddingProvider
    implements KnowledgeEmbeddingProvider {
  _RecordingCloudEmbeddingProvider();

  @override
  String get modelId => 'cloud-embed-test-v1';

  @override
  bool get isExternalCloud => true;

  final List<({String queryText, Set<String> allowedCardIds})> calls =
      <({String queryText, Set<String> allowedCardIds})>[];

  @override
  Future<List<KnowledgeEmbeddingHit>> searchSimilar({
    required String queryText,
    required Set<String> allowedCardIds,
    int limit = 10,
  }) async {
    calls.add((
      queryText: queryText,
      allowedCardIds: Set<String>.of(allowedCardIds),
    ));
    return allowedCardIds
        .take(limit)
        .map((id) => KnowledgeEmbeddingHit(cardId: id, score: 0.9))
        .toList(growable: false);
  }
}

/// Deterministic in-memory Primary Knowledge Authority relay for Stage 2 tests.
final class _Stage2PrimaryRelay {
  _Stage2PrimaryRelay({
    required this.authorityNodeId,
    int Function()? clock,
  }) : primaryStore = InMemoryKnowledgeStore(authorityNodeId: authorityNodeId),
       _clock = clock ?? (() => 1700010000000) {
    primaryEngine = KnowledgeEngine(primaryStore, clock: _clock);
  }

  final String authorityNodeId;
  final InMemoryKnowledgeStore primaryStore;
  late final KnowledgeEngine primaryEngine;
  final int Function() _clock;
  bool connected = false;
  bool forceRequiresSnapshot = false;

  late final HubKnowledgeSyncPort port = HubKnowledgeSyncPort(
    isConnected: () => connected,
    sendEnvelope: _handleSend,
  );

  void _handleSend(HubEnvelope req) {
    scheduleMicrotask(() {
      if (!connected) return;
      switch (req.type) {
        case KnowledgeMessageType.snapshotReq:
          final snap = primaryStore.exportSnapshot(generatedAtMs: _clock());
          port.handleIncomingEnvelope(
            HubEnvelope(
              type: KnowledgeMessageType.snapshotRes,
              nodeId: authorityNodeId,
              correlationId: req.id,
              payload: <String, Object?>{'ok': true, 'snapshot': snap.toJson()},
            ),
          );
        case KnowledgeMessageType.patchesReq:
          final afterRev = (req.payload['afterRev'] as num?)?.toInt() ?? 0;
          final limit = (req.payload['limit'] as num?)?.toInt() ?? 200;
          final patches = forceRequiresSnapshot
              ? const <CurationPatch>[]
              : primaryStore.listPatchesAfter(afterRev, limit: limit);
          port.handleIncomingEnvelope(
            HubEnvelope(
              type: KnowledgeMessageType.patchesRes,
              nodeId: authorityNodeId,
              correlationId: req.id,
              payload: <String, Object?>{
                'ok': true,
                'currentRev': primaryStore.currentRev,
                'requiresSnapshot': forceRequiresSnapshot,
                'patches': patches
                    .map((p) => p.toJson())
                    .toList(growable: false),
              },
            ),
          );
        case KnowledgeMessageType.patchCommitReq:
          final rawPatch =
              (req.payload['patch'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{};
          final res = primaryEngine.commitPatch(
            CurationPatch.fromJson(rawPatch),
          );
          port.handleIncomingEnvelope(
            HubEnvelope(
              type: KnowledgeMessageType.patchCommitRes,
              nodeId: authorityNodeId,
              correlationId: req.id,
              payload: res.toJson(),
            ),
          );
      }
    });
  }
}

void main() {
  group('MobileKnowledgeStore Stage 2 persistence, indexing & undo', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'polyglot_mobile_kb_s2_',
      );
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'persists Stage 2 cards, MOCs, typed edges, rebuilds secondary indexes on reopen, and rolls back cleanly on undo & transaction abort',
      () async {
        const nowMs = 1700010000000;
        const tenant = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-s2',
        );
        final store = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          initialAuthorityNodeId: 'node-desktop-1',
          clock: () => nowMs,
        );
        final engine = KnowledgeEngine(store, clock: () => nowMs);

        expect(store.hasActiveCards(), isFalse);

        // Commit Stage 2 atomic cards, grounded MOC, and typed edge.
        final c1 = engine.commitPatch(
          CurationPatch(
            patchId: 'p-s2-1',
            clientOpId: 'op-s2-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: 'node-desktop-1',
            createdAtMs: nowMs,
            ops: <CurationOp>[
              const CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-rust',
                  'name': 'Rust Runtime',
                  'scope': 'personalMesh',
                  'radarEligible': true,
                },
              ),
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-ffi-1',
                  folderId: 'fld-rust',
                  kind: KnowledgeCardKind.atomic,
                  title: 'AcpdFfiRuntime loads libacpd_ffi.so on ARM64',
                  summary:
                      'Android sideload profile pins targetSdk=28 and invokes '
                      'acpd_mcp_protocol_spec_json over FFI.',
                  entities: <String>[
                    'AcpdFfiRuntime',
                    'libacpd_ffi.so',
                    'acpd_mcp_protocol_spec_json',
                  ],
                  topicTags: <String>['rust-ffi', 'android'],
                  anchors: <SourceAnchor>[
                    SourceAnchor(
                      nodeId: 'local_phone',
                      sessionId: 'sess-ffi-1',
                      entryId: 'entry-42',
                    ),
                  ],
                  scope: 'android-pda',
                  userPinned: true,
                  embeddingModel: 'local-minilm-v1',
                  createdAtMs: nowMs,
                  updatedAtMs: nowMs,
                ).toJson(),
              ),
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-ffi-2',
                  folderId: 'fld-rust',
                  kind: KnowledgeCardKind.atomic,
                  title: 'FFI stream shutdown drains pending frames',
                  summary:
                      'Closing AcpdFfiRuntime must flush pending stdout frames '
                      'before freeing the handle.',
                  entities: <String>['AcpdFfiRuntime', 'acpd_shutdown'],
                  topicTags: <String>['rust-ffi'],
                  anchors: <SourceAnchor>[
                    SourceAnchor(
                      nodeId: 'local_phone',
                      sessionId: 'sess-ffi-1',
                      entryId: 'entry-88',
                    ),
                  ],
                  scope: 'android-pda',
                  createdAtMs: nowMs,
                  updatedAtMs: nowMs,
                ).toJson(),
              ),
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'moc-rust-ffi',
                  folderId: 'fld-rust',
                  kind: KnowledgeCardKind.moc,
                  title: 'Rust FFI — Map of Content',
                  summary:
                      '## Rust FFI\n'
                      '- Loads libacpd_ffi.so cleanly [#card-ffi-1]\n'
                      '- Drains pending frames on shutdown [#card-ffi-2]',
                  entities: <String>['AcpdFfiRuntime'],
                  topicTags: <String>['rust-ffi'],
                  scope: 'android-pda',
                  createdAtMs: nowMs,
                  updatedAtMs: nowMs,
                ).toJson(),
              ),
              CurationOp(
                op: 'upsert_edge',
                fields: const KnowledgeEdge(
                  id: 'edge-moc-card-ffi-1--moc-rust-ffi',
                  fromId: 'card-ffi-1',
                  toId: 'moc-rust-ffi',
                  kind: KnowledgeEdgeKind.belongsToMoc,
                  scope: 'android-pda',
                  createdBy: CurationActor.user,
                  createdAtMs: nowMs,
                ).toJson(),
              ),
              CurationOp(
                op: 'upsert_edge',
                fields: const KnowledgeEdge(
                  id: 'edge-supersedes-card-ffi-2--card-ffi-1',
                  fromId: 'card-ffi-2',
                  toId: 'card-ffi-1',
                  kind: KnowledgeEdgeKind.supersedes,
                  scope: 'android-pda',
                  createdBy: CurationActor.user,
                  createdAtMs: nowMs,
                ).toJson(),
              ),
            ],
          ),
        );
        expect(c1.ok, isTrue);
        expect(c1.rev, 1);
        expect(store.hasActiveCards(), isTrue);

        // Atomic transaction abort test: op 1 adds a valid card, op 2 fails
        // GroundingValidator -> BOTH must roll back completely with zero stale index!
        final abortRes = engine.commitPatch(
          CurationPatch(
            patchId: 'p-s2-abort',
            clientOpId: 'op-s2-abort',
            baseRev: 1,
            actor: CurationActor.user,
            deviceId: 'node-desktop-1',
            createdAtMs: nowMs + 100,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-must-rollback',
                  folderId: 'fld-rust',
                  title: 'Ephemeral Rollback Candidate',
                  summary: 'Must never survive failed transaction.',
                  entities: <String>['ROLLBACK_SENTINEL_TOKEN'],
                  anchors: <SourceAnchor>[
                    SourceAnchor(
                      nodeId: 'local_phone',
                      sessionId: 'sess-rollback',
                    ),
                  ],
                  createdAtMs: nowMs + 100,
                  updatedAtMs: nowMs + 100,
                ).toJson(),
              ),
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'moc-invalid',
                  folderId: 'fld-rust',
                  kind: KnowledgeCardKind.moc,
                  title: 'Invalid Ungrounded MOC',
                  summary: '- Hallucinated bullet without any citation',
                  createdAtMs: nowMs + 100,
                  updatedAtMs: nowMs + 100,
                ).toJson(),
              ),
            ],
          ),
        );
        expect(abortRes.ok, isFalse);
        expect(abortRes.conflictCode, 'grounding_failed');
        expect(store.currentRev, 1);
        expect(store.getCard('card-must-rollback'), isNull);
        expect(store.searchCards('ROLLBACK_SENTINEL_TOKEN'), isEmpty);
        expect(store.listCardsBySessionAnchor('sess-rollback'), isEmpty);

        await store.flush();
        await store.dispose();

        // Reopen from disk and verify full Stage 2 fidelity + rebuilt indexes.
        final reopened = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => nowMs + 2000,
        );
        addTearDown(reopened.dispose);

        expect(reopened.currentRev, 1);
        expect(reopened.hasActiveCards(), isTrue);

        final card1 = reopened.getCard('card-ffi-1');
        expect(card1, isNotNull);
        expect(card1!.kind, KnowledgeCardKind.atomic);
        expect(card1.scope, 'android-pda');
        expect(card1.userPinned, isTrue);
        expect(card1.embeddingModel, 'local-minilm-v1');
        expect(card1.anchors.single.entryId, 'entry-42');
        expect(card1.entities, contains('libacpd_ffi.so'));

        // Secondary index queries after reopen (KnowledgeCardIndexPort):
        // verbatim entity hit ranks #1 ahead of partial token matches.
        final entityHits = reopened.searchCards('libacpd_ffi.so');
        expect(entityHits, isNotEmpty);
        expect(entityHits.first.id, 'card-ffi-1');

        final mocHits = reopened.searchCards('', kind: KnowledgeCardKind.moc);
        expect(mocHits.map((c) => c.id), <String>['moc-rust-ffi']);

        final sessionLandmarks = reopened.listCardsBySessionAnchor(
          'sess-ffi-1',
          nodeId: 'local_phone',
        );
        expect(
          sessionLandmarks.map((c) => c.id),
          containsAll(<String>['card-ffi-1', 'card-ffi-2']),
        );

        final edgesForCard1 = reopened.listEdgesForCard('card-ffi-1');
        expect(edgesForCard1.length, 2);
        expect(
          reopened
              .listEdgesForCard(
                'card-ffi-1',
                kind: KnowledgeEdgeKind.supersedes,
              )
              .single
              .fromId,
          'card-ffi-2',
        );

        // Undo p-s2-1 via KnowledgeEngine restores empty state + clears indexes.
        final reopenedEngine = KnowledgeEngine(
          reopened,
          clock: () => nowMs + 3000,
        );
        final undoRes = reopenedEngine.undoPatch(
          targetPatchId: 'p-s2-1',
          newPatchId: 'p-s2-undo-1',
          clientOpId: 'op-s2-undo-1',
          deviceId: 'node-desktop-1',
        );
        expect(undoRes.ok, isTrue);
        expect(undoRes.rev, 2);
        expect(reopened.hasActiveCards(), isFalse);
        expect(reopened.searchCards('libacpd_ffi.so'), isEmpty);
        expect(reopened.listCardsBySessionAnchor('sess-ffi-1'), isEmpty);
        expect(reopened.listEdgesForCard('card-ffi-1'), isEmpty);
      },
    );
  });

  group('Stage 2 headless Black Hole, spatial queries, isolation & outbox sync', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'polyglot_mobile_kb_s2_svc_',
      );
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'Black Hole crystallizeFromAnchors -> spatial search/landmarks/graph -> 1-tap undoPatch round-trip',
      () async {
        const nowMs = 1700020000000;
        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        await service.upsertFolder(
          folderId: 'fld-audio',
          name: 'Acoustic Tuning',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );

        final created = await service.crystallizeFromAnchors(
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-dsp-1',
              entryId: 'turn-14',
            ),
            SourceAnchor(
              nodeId: 'node-desktop-1',
              sessionId: 'sess-dsp-2',
              entryId: 'turn-7',
            ),
          ],
          title: 'Subwoofer crossover at 80Hz avoids room mode null',
          summary:
              'Setting Linkwitz-Riley 24dB/oct crossover at 80Hz eliminated '
              'the 63Hz desk bounce dip.',
          entities: const <String>['Linkwitz-Riley', '80Hz', '63Hz'],
          topicTags: const <String>['acoustics', 'subwoofer'],
          folderId: 'fld-audio',
          scope: 'desk-2.1',
        );

        expect(created.ok, isTrue);
        expect(created.patchId, isNotNull);
        expect(created.entityId, isNotNull);
        final cardId = created.entityId!;

        // Index Lens search matches verbatim entity.
        final searchHits = service.searchCards('Linkwitz-Riley');
        expect(searchHits.map((c) => c.id), <String>[cardId]);

        // Semantic Scrubber landmarks index both anchored sessions.
        expect(
          service.listCardsForSession('sess-dsp-1', nodeId: kLocalPhoneNodeId),
          hasLength(1),
        );
        expect(
          service.listCardsForSession('sess-dsp-2', nodeId: 'node-desktop-1'),
          hasLength(1),
        );
        expect(
          service.listCardsForSession('sess-dsp-1', nodeId: 'node-desktop-1'),
          isEmpty,
        );

        // Link a second card and verify readCardWithGraph.
        final second = await service.crystallizeFromAnchors(
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-dsp-1',
              entryId: 'turn-29',
            ),
          ],
          title: 'REW sweep confirms +4dB at 80Hz boundary',
          summary: 'Verified with UMIK-1 measurement sweep.',
          entities: const <String>['UMIK-1', 'REW'],
          topicTags: const <String>['acoustics'],
          folderId: 'fld-audio',
          scope: 'desk-2.1',
        );
        expect(second.ok, isTrue);

        final edgeRes = await service.linkEdge(
          fromCardId: second.entityId!,
          toCardId: cardId,
          kind: KnowledgeEdgeKind.relatedTo,
          reason: 'Measurement confirms crossover choice',
        );
        expect(edgeRes.ok, isTrue);

        final graph = service.readCardWithGraph(cardId);
        expect(graph, isNotNull);
        expect(graph!.anchors.length, 2);
        expect(graph.edges.length, 1);
        expect(graph.linkedCards.map((c) => c.id), <String>[second.entityId!]);

        // 1-tap Undo on the Black Hole crystallize patch removes card & index!
        final undo = service.undoPatch(targetPatchId: created.patchId!);
        expect(undo.ok, isTrue);
        expect(service.getCard(cardId), isNull);
        expect(service.searchCards('Linkwitz-Riley'), isEmpty);
        expect(service.listCardsForSession('sess-dsp-2'), isEmpty);
      },
    );

    test(
      'enforces FolderScope.isolated zero-bleed and fail-closed cloud-embedding guard',
      () async {
        const nowMs = 1700030000000;
        final cloudProvider = _RecordingCloudEmbeddingProvider();
        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          embeddingProvider: cloudProvider,
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        await service.upsertFolder(
          folderId: 'fld-secret',
          name: 'Confidential NDA',
          scope: FolderScope.isolated,
          radarEligible: false,
        );
        await service.upsertFolder(
          folderId: 'fld-personal',
          name: 'Personal Research',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );

        await service.fileSession(
          sessionId: 'sess-nda',
          folderId: 'fld-secret',
        );
        await service.fileSession(
          sessionId: 'sess-personal',
          folderId: 'fld-personal',
        );

        // 1. Black Hole capture from an isolated session auto-contains in fld-secret
        //    (never leaks to Inbox) and rejects cross-boundary fusion.
        final crossFusion = await service.crystallizeFromAnchors(
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: kLocalPhoneNodeId, sessionId: 'sess-nda'),
            SourceAnchor(nodeId: kLocalPhoneNodeId, sessionId: 'sess-personal'),
          ],
          title: 'Illegal cross-boundary fusion',
          summary: 'Must be blocked.',
        );
        expect(crossFusion.ok, isFalse);
        expect(crossFusion.conflictCode, 'isolation_boundary_crossed');

        final isolatedCardRes = await service.crystallizeFromAnchors(
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-nda',
              entryId: 'e-1',
            ),
          ],
          title: 'Internal IAM key rotation token',
          summary: 'SECRET_PROJECT_ORION key rotation procedure.',
          entities: const <String>['SECRET_PROJECT_ORION'],
          topicTags: const <String>['security'],
        );
        expect(isolatedCardRes.ok, isTrue);
        final isoCard = service.getCard(isolatedCardRes.entityId!)!;
        expect(isoCard.folderId, 'fld-secret');
        expect(service.isCardEligibleForCloudEmbedding(isoCard), isFalse);

        // 2. Attempting to attach an external cloud embedding model to an isolated card fails closed.
        final cloudTagAttempt = await service.crystallizeCard(
          cardId: isoCard.id,
          title: isoCard.title,
          summary: isoCard.summary,
          folderId: 'fld-secret',
          embeddingModel: cloudProvider.modelId,
        );
        expect(cloudTagAttempt.ok, isFalse);
        expect(
          cloudTagAttempt.conflictCode,
          'cloud_embedding_isolated_forbidden',
        );

        // 3. Seed a personalMesh card and verify general search excludes isolated cards.
        final personalCardRes = await service.crystallizeCard(
          cardId: 'card-personal-1',
          title: 'Public security checklist',
          summary: 'Check HTTPS cert pinning on Android.',
          entities: const <String>['HTTPS', 'Android'],
          topicTags: const <String>['security'],
          folderId: 'fld-personal',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-personal',
            ),
          ],
        );
        expect(personalCardRes.ok, isTrue);
        final personalCard = service.getCard('card-personal-1')!;
        expect(service.isCardEligibleForCloudEmbedding(personalCard), isTrue);

        // Default searchCards hides isolated cards (zero bleed).
        expect(service.searchCards('SECRET_PROJECT_ORION'), isEmpty);
        expect(
          service.searchCards('', tagId: 'security').map((c) => c.id),
          <String>['card-personal-1'],
        );
        // Caller inside fld-personal cannot read isolated card directly.
        expect(
          service.readCardWithGraph(
            isoCard.id,
            callerFolderId: 'fld-personal',
          ),
          isNull,
        );

        // 4. Stage A funnel with external cloud provider NEVER invokes cloud
        //    embedding for an isolated target card or folder.
        final isoFunnel = await service.buildStageAFunnel(
          targetCard: isoCard,
          folderId: 'fld-secret',
        );
        expect(isoFunnel.isolatedContext, isTrue);
        expect(isoFunnel.usedCloudEmbeddings, isFalse);
        expect(isoFunnel.cloudEmbeddingSkippedForPrivacy, isTrue);
        expect(cloudProvider.calls, isEmpty);

        // Stage A funnel in personalMesh MAY call provider, but allowedCardIds
        // MUST NEVER include any isolated card ID.
        await service.crystallizeCard(
          cardId: 'card-personal-2',
          title: 'TLS pinning verification',
          summary: 'Pin SHA-256 leaf fingerprint for HTTPS.',
          entities: const <String>['HTTPS'],
          topicTags: const <String>['security'],
          folderId: 'fld-personal',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-personal',
            ),
          ],
        );
        final meshFunnel = await service.buildStageAFunnel(
          targetCard: personalCard,
          folderId: 'fld-personal',
        );
        expect(meshFunnel.isolatedContext, isFalse);
        expect(meshFunnel.usedCloudEmbeddings, isTrue);
        expect(cloudProvider.calls.length, 1);
        expect(
          cloudProvider.calls.single.allowedCardIds,
          isNot(contains(isoCard.id)),
        );
        expect(
          cloudProvider.calls.single.allowedCardIds,
          contains('card-personal-2'),
        );
      },
    );

    test(
      'Stage 2 offline outbox replays card, edge & consolidation patches idempotently across restart and converges with Primary',
      () async {
        const nowMs = 1700040000000;
        const authorityId = 'node-desktop-1';
        const tenant = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-s2-sync',
        );
        final relay = _Stage2PrimaryRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );
        final nodes = const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: authorityId,
            name: 'Desktop Primary',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        // Phase 1: Mobile offline crystallizes 4 atomic cards, links an edge,
        // and runs local Auto-MOC consolidation into kb_sync_outbox.
        final offlineStore = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => nowMs,
        );
        final offlineService = MobileKnowledgeService(
          store: offlineStore,
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => nodes,
          localHubDeviceIdProvider: () => 'phone-s2-1',
          clock: () => nowMs,
        );

        await offlineService.upsertFolder(
          folderId: 'fld-coffee',
          name: 'Coffee Craft',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );
        for (var i = 1; i <= 4; i++) {
          final res = await offlineService.crystallizeCard(
            cardId: 'card-v60-$i',
            title: 'V60 brew variable #$i',
            summary: 'Dialed parameter #$i for clean sweetness.',
            entities: <String>['V60_PARAM_$i'],
            topicTags: const <String>['pour-over'],
            folderId: 'fld-coffee',
            scope: 'v60-01',
            anchors: <SourceAnchor>[
              SourceAnchor(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-v60',
                entryId: 'e-$i',
              ),
            ],
            clientOpId: 'op-card-v60-$i',
          );
          expect(res.ok, isTrue);
          expect(res.queuedOffline, isTrue);
        }

        // Idempotent duplicate clientOpId does not enqueue twice.
        final dupLocal = await offlineService.crystallizeCard(
          cardId: 'card-v60-1',
          title: 'V60 brew variable #1',
          summary: 'Dialed parameter #1 for clean sweetness.',
          folderId: 'fld-coffee',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-v60',
              entryId: 'e-1',
            ),
          ],
          clientOpId: 'op-card-v60-1',
        );
        expect(dupLocal.ok, isTrue);
        expect(dupLocal.duplicate, isTrue);

        final edgeRes = await offlineService.linkEdge(
          fromCardId: 'card-v60-2',
          toCardId: 'card-v60-1',
          kind: KnowledgeEdgeKind.supersedes,
          scope: 'v60-01',
          clientOpId: 'op-edge-v60-2-1',
        );
        expect(edgeRes.ok, isTrue);

        final consolidated = await offlineService.consolidateCards(
          folderId: 'fld-coffee',
          clientOpId: 'op-consolidate-v60',
        );
        expect(consolidated.result.ok, isTrue);
        expect(consolidated.report.createdMocIds, hasLength(1));
        final mocId = consolidated.report.createdMocIds.single;

        expect(offlineService.pendingOutboxCount, 7);
        await offlineService.flush();
        offlineService.dispose();

        // Phase 2: App restarts offline -> outbox re-projects all Stage 2 cards,
        // edges, and Auto-MOC cleanly before reconnecting.
        final reopenedStore = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => nowMs + 1000,
        );
        final onlineService = MobileKnowledgeService(
          store: reopenedStore,
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => nodes,
          localHubDeviceIdProvider: () => 'phone-s2-1',
          clock: () => nowMs + 1000,
        );
        addTearDown(() async {
          await onlineService.flush();
          onlineService.dispose();
        });

        expect(onlineService.pendingOutboxCount, 7);
        expect(onlineService.getCard(mocId)?.isMoc, isTrue);
        final v60Hits = onlineService.searchCards(
          'V60_PARAM_3',
          kind: KnowledgeCardKind.atomic,
        );
        expect(v60Hits.map((c) => c.id), contains('card-v60-3'));

        // Phase 3: Reconnect -> FIFO drain commits all 7 patches on Primary!
        relay.connected = true;
        final rev = await onlineService.syncWithAuthority();
        expect(rev, 7);
        expect(onlineService.currentRev, 7);
        expect(onlineService.pendingOutboxCount, 0);

        // Primary Authority and Mobile Follower converge identically.
        expect(relay.primaryStore.getCard(mocId)?.isMoc, isTrue);
        expect(onlineService.getCard(mocId)?.isMoc, isTrue);
        expect(
          relay.primaryStore.listEdgesForCard(
            mocId,
            kind: KnowledgeEdgeKind.belongsToMoc,
          ),
          hasLength(4),
        );
        expect(
          onlineService.readCardWithGraph('card-v60-2')?.edges.any(
            (e) => e.kind == KnowledgeEdgeKind.supersedes,
          ),
          isTrue,
        );

        // Snapshot replacement fallback also rebuilds Stage 2 secondary indexes.
        relay.forceRequiresSnapshot = true;
        relay.primaryEngine.commitPatch(
          CurationPatch(
            patchId: 'desk-card-p8',
            clientOpId: 'desk-card-op-8',
            baseRev: 7,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs + 2000,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-desk-snap',
                  folderId: 'fld-coffee',
                  title: 'Desktop espresso ratio note',
                  summary: '1:2.2 extraction in 29s.',
                  entities: <String>['ESPRESSO_SNAP_ENTITY'],
                  anchors: <SourceAnchor>[
                    SourceAnchor(
                      nodeId: authorityId,
                      sessionId: 'desk-sess-99',
                    ),
                  ],
                  createdAtMs: nowMs + 2000,
                  updatedAtMs: nowMs + 2000,
                ).toJson(),
              ),
            ],
          ),
        );

        final revAfterSnap = await onlineService.syncWithAuthority();
        expect(revAfterSnap, 8);
        expect(
          onlineService.searchCards('ESPRESSO_SNAP_ENTITY').map((c) => c.id),
          <String>['card-desk-snap'],
        );
        expect(
          onlineService
              .listCardsForSession('desk-sess-99', nodeId: authorityId)
              .map((c) => c.id),
          <String>['card-desk-snap'],
        );
      },
    );

    test(
      'evicts permanently rejected offline Stage 2 patch from FIFO outbox without deadlocking subsequent valid patches',
      () async {
        const nowMs = 1700045000000;
        const authorityId = 'node-desktop-1';
        final relay = _Stage2PrimaryRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );
        final nodes = const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: authorityId,
            name: 'Desktop Primary',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        // Primary already has a card pinned by the user, plus an existing folder.
        relay.primaryEngine.commitPatch(
          CurationPatch(
            patchId: 'desk-init-1',
            clientOpId: 'desk-init-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-stale-target',
                  title: 'Primary card',
                  summary: 'Original summary.',
                  scope: 'prod-v2',
                  anchors: <SourceAnchor>[
                    SourceAnchor(
                      nodeId: authorityId,
                      sessionId: 'sess-desk',
                    ),
                  ],
                  createdAtMs: nowMs,
                  updatedAtMs: nowMs,
                ).toJson(),
              ),
            ],
          ),
        );

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => nodes,
          localHubDeviceIdProvider: () => 'phone-s2-evict',
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        // Initial sync pulls Primary rev=1.
        relay.connected = true;
        expect(await service.syncWithAuthority(), 1);
        relay.connected = false;

        // While offline, Primary advances rev=2 (invalidating expectedRev=1).
        relay.primaryEngine.commitPatch(
          CurationPatch(
            patchId: 'desk-adv-2',
            clientOpId: 'desk-adv-op-2',
            baseRev: 1,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs + 100,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-desk-adv',
                  title: 'Primary advanced card',
                  summary: 'Advanced while phone was offline.',
                  anchors: <SourceAnchor>[
                    SourceAnchor(
                      nodeId: authorityId,
                      sessionId: 'sess-desk-2',
                    ),
                  ],
                  createdAtMs: nowMs + 100,
                  updatedAtMs: nowMs + 100,
                ).toJson(),
              ),
            ],
          ),
        );

        // Mobile offline enqueues:
        // (1) a stale expectedRev=1 card patch that Primary will permanently reject
        //     with compaction_stale, followed by
        // (2) a valid new card patch without expectedRev.
        final staleRes = await service.submitPatch(
          expectedRev: 1,
          clientOpId: 'op-stale-1',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_card',
              fields: const KnowledgeCard(
                id: 'card-mobile-stale',
                title: 'Stale CAS card',
                summary: 'Guarded by expectedRev=1.',
                anchors: <SourceAnchor>[
                  SourceAnchor(
                    nodeId: kLocalPhoneNodeId,
                    sessionId: 'sess-mobile-1',
                  ),
                ],
                createdAtMs: nowMs + 200,
                updatedAtMs: nowMs + 200,
              ).toJson(),
            ),
          ],
        );
        expect(staleRes.ok, isTrue);

        final validRes = await service.crystallizeCard(
          cardId: 'card-mobile-valid',
          title: 'Fresh mobile insight',
          summary: 'Must still sync after stale head is evicted.',
          entities: const <String>['MOBILE_VALID_SURVIVES'],
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-mobile-2',
            ),
          ],
          clientOpId: 'op-valid-2',
        );
        expect(validRes.ok, isTrue);
        expect(service.pendingOutboxCount, 2);

        // Reconnect: stale head is evicted cleanly, valid second patch commits,
        // and Mobile converges to Primary rev=3 with 0 pending outbox entries.
        relay.connected = true;
        final finalRev = await service.syncWithAuthority();
        expect(finalRev, 3);
        expect(service.pendingOutboxCount, 0);
        expect(service.getCard('card-mobile-stale'), isNull);
        expect(service.getCard('card-mobile-valid'), isNotNull);
        expect(service.getCard('card-desk-adv'), isNotNull);
        expect(
          service.searchCards('MOBILE_VALID_SURVIVES').map((c) => c.id),
          <String>['card-mobile-valid'],
        );

        // R4: Online submitPatch returns ok: false (never ok: true, synced: true)
        //     when Primary Authority permanently rejects and evicts the patch.
        relay.primaryEngine.commitPatch(
          CurationPatch(
            patchId: 'desk-advance-for-r4',
            clientOpId: 'desk-advance-r4-op',
            baseRev: 3,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs + 500,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_card',
                fields: const KnowledgeCard(
                  id: 'card-desk-r4',
                  title: 'Advance rev to 4',
                  summary: 'Causes expectedRev=3 to stale.',
                  anchors: <SourceAnchor>[
                    SourceAnchor(nodeId: authorityId, sessionId: 'sess-r4'),
                  ],
                  createdAtMs: nowMs + 500,
                  updatedAtMs: nowMs + 500,
                ).toJson(),
              ),
            ],
          ),
        );
        final onlineStale = await service.submitPatch(
          expectedRev: 3,
          clientOpId: 'op-online-stale-r4',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_card',
              fields: const KnowledgeCard(
                id: 'card-online-stale-r4',
                title: 'Should fail on Primary',
                summary: 'Stale expectedRev=3 while Primary is at rev=4.',
                anchors: <SourceAnchor>[
                  SourceAnchor(nodeId: kLocalPhoneNodeId, sessionId: 'sess-r4'),
                ],
                createdAtMs: nowMs + 600,
                updatedAtMs: nowMs + 600,
              ).toJson(),
            ),
          ],
        );
        expect(onlineStale.ok, isFalse);
        expect(onlineStale.synced, isFalse);
        expect(onlineStale.conflictCode, 'compaction_stale');
        expect(service.getCard('card-online-stale-r4'), isNull);
        expect(service.currentRev, 4);
      },
    );

    test(
      'R5/R6/S2: preserves tombstoned MOC IDs in scoped consolidation, filters pre-limit multi-tag/archived search, and soft-deletes cards',
      () async {
        const nowMs = 1700048000000;
        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        await service.upsertFolder(
          folderId: 'fld-dsp',
          name: 'DSP Notes',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );
        await service.upsertFolder(
          folderId: 'fld-archived',
          name: 'Old Archive',
          scope: FolderScope.personalMesh,
          retention: RetentionState.archived,
          radarEligible: false,
        );

        // Create 4 cards -> consolidate -> deleteCard(moc) -> scoped re-consolidate
        // must allocate a fresh MOC ID (-2) instead of colliding with deleted MOC.
        final ids = <String>[];
        for (var i = 1; i <= 4; i++) {
          final res = await service.crystallizeCard(
            cardId: 'card-dsp-$i',
            title: 'DSP invariant #$i',
            summary: 'Biquad filter stability rule #$i.',
            topicTags: const <String>['dsp-core'],
            folderId: 'fld-dsp',
            anchors: <SourceAnchor>[
              SourceAnchor(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-dsp',
                entryId: 'e-$i',
              ),
            ],
          );
          expect(res.ok, isTrue);
          ids.add(res.entityId!);
        }
        final firstMocRes = await service.consolidateCards(folderId: 'fld-dsp');
        expect(firstMocRes.result.ok, isTrue);
        final firstMocId = firstMocRes.report.createdMocIds.single;

        final deleteRes = await service.deleteCard(cardId: firstMocId);
        expect(deleteRes.ok, isTrue);
        expect(service.getCard(firstMocId)?.isDeleted, isTrue);
        // Active search hides deleted MOC, includeArchived: true reveals it.
        expect(
          service.searchCards('', kind: KnowledgeCardKind.moc),
          isEmpty,
        );
        expect(
          service
              .searchCards(
                '',
                kind: KnowledgeCardKind.moc,
                includeArchived: true,
              )
              .map((c) => c.id),
          contains(firstMocId),
        );

        // Scoped re-consolidation must reserve tombstoned firstMocId and create a new active MOC.
        final secondMocRes = await service.consolidateCards(
          folderId: 'fld-dsp',
          candidateCardIds: ids,
        );
        expect(secondMocRes.result.ok, isTrue);
        final secondMocId = secondMocRes.report.createdMocIds.single;
        expect(secondMocId, isNot(firstMocId));
        expect(service.getCard(secondMocId)?.isDeleted, isFalse);

        // R6: Pre-limit filtering finds rare multi-tag match even behind >45 archived/single-tag cards.
        for (var i = 0; i < 45; i++) {
          await service.crystallizeCard(
            cardId: 'card-noise-$i',
            title: 'Noise archived card $i',
            summary: 'Carries only tagA.',
            topicTags: const <String>['alpha-tag'],
            folderId: i < 25 ? 'fld-archived' : 'fld-dsp',
            anchors: <SourceAnchor>[
              SourceAnchor(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-noise-$i',
              ),
            ],
          );
        }
        await service.crystallizeCard(
          cardId: 'card-needle',
          title: 'Target dual-tag card',
          summary: 'Has both alpha-tag and beta-tag.',
          topicTags: const <String>['alpha-tag', 'beta-tag'],
          folderId: 'fld-dsp',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: kLocalPhoneNodeId, sessionId: 'sess-needle'),
          ],
        );

        final dualTagHits = service.searchCards(
          '',
          tags: const <String>['alpha-tag', 'beta-tag'],
          limit: 5,
        );
        expect(dualTagHits.map((c) => c.id), <String>['card-needle']);
      },
    );
  });
}
