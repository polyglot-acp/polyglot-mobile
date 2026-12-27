import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/hub_knowledge_sync_port.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';

/// Deterministic in-memory Hub C2C relay harness pairing a Primary Desktop
/// [KnowledgeEngine] with Mobile's [HubKnowledgeSyncPort].
final class _FakePrimaryKnowledgeRelay {
  _FakePrimaryKnowledgeRelay({
    required this.authorityNodeId,
    int Function()? clock,
  }) : primaryStore = InMemoryKnowledgeStore(authorityNodeId: authorityNodeId),
       _clock = clock ?? (() => 1700001000000) {
    primaryEngine = KnowledgeEngine(primaryStore, clock: _clock);
  }

  final String authorityNodeId;
  final InMemoryKnowledgeStore primaryStore;
  late final KnowledgeEngine primaryEngine;
  final int Function() _clock;

  bool connected = false;
  bool forceRequiresSnapshot = false;
  void Function(HubEnvelope req, void Function() deliver)? interceptRequest;
  final List<HubEnvelope> sentEnvelopes = <HubEnvelope>[];
  late final HubKnowledgeSyncPort port = HubKnowledgeSyncPort(
    isConnected: () => connected,
    sendEnvelope: _handleClientSend,
  );

  void _handleClientSend(HubEnvelope env) {
    sentEnvelopes.add(env);
    final interceptor = interceptRequest;
    if (interceptor != null) {
      interceptor(env, () => _dispatchPrimaryResponse(env));
      return;
    }
    // Deliver correlated response asynchronously via microtask (zero sleeps).
    scheduleMicrotask(() => _dispatchPrimaryResponse(env));
  }

  void _dispatchPrimaryResponse(HubEnvelope req) {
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
              'patches': patches.map((p) => p.toJson()).toList(growable: false),
            },
          ),
        );
      case KnowledgeMessageType.patchCommitReq:
        final rawPatch =
            (req.payload['patch'] as Map<Object?, Object?>?)
                ?.cast<String, Object?>() ??
            const <String, Object?>{};
        final patch = CurationPatch.fromJson(rawPatch);
        final res = primaryEngine.commitPatch(patch);
        port.handleIncomingEnvelope(
          HubEnvelope(
            type: KnowledgeMessageType.patchCommitRes,
            nodeId: authorityNodeId,
            correlationId: req.id,
            payload: res.toJson(),
          ),
        );
    }
  }

  void pushKnowledgeChanged() {
    port.handleIncomingEnvelope(
      HubEnvelope(
        type: KnowledgeMessageType.changed,
        nodeId: authorityNodeId,
        payload: <String, Object?>{
          'authorityNodeId': authorityNodeId,
          'rev': primaryStore.currentRev,
        },
      ),
    );
  }
}

void main() {
  group('HubKnowledgeSyncPort & MobileKnowledgeService sync', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'polyglot_mobile_kb_sync_',
      );
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'offline writes persist across restart, drain idempotently on reconnect, and converge with Primary conflicts',
      () async {
        const nowMs = 1700002000000;
        const authorityId = 'node-desktop-1';
        const tenant = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-sync',
        );

        final relay = _FakePrimaryKnowledgeRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );

        // Primary Desktop starts with rev=1: pinned session in fld-desktop.
        relay.primaryEngine.commitPatch(
          CurationPatch(
            patchId: 'desk-p1',
            clientOpId: 'desk-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs,
            ops: <CurationOp>[
              const CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-desktop',
                  'name': 'Desktop Projects',
                  'scope': 'personalMesh',
                  'radarEligible': true,
                },
              ),
              CurationOp(
                op: 'file_session',
                fields: <String, Object?>{
                  'anchor': const SourceAnchor(
                    nodeId: authorityId,
                    sessionId: 'shared-s1',
                  ).toJson(),
                  'folderId': 'fld-desktop',
                  'tags': const <String>['rust'],
                  'digestSummary': 'Pinned by human on Desktop.',
                  'userPinned': true,
                },
              ),
            ],
          ),
        );
        expect(relay.primaryStore.currentRev, 1);

        final onlineNodes = <HubNodeInfo>[
          const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
          const HubNodeInfo(
            nodeId: authorityId,
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        // Phase 1: Mobile is OFFLINE, creates a folder and files two sessions.
        final offlineStore = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => nowMs,
        );
        final offlineService = MobileKnowledgeService(
          store: offlineStore,
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => onlineNodes,
          localHubDeviceIdProvider: () => 'phone-dev-1',
          clock: () => nowMs,
        );

        final m1 = await offlineService.upsertFolder(
          folderId: 'fld-mobile-notes',
          name: 'Mobile Notes',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );
        expect(m1.ok, isTrue);
        expect(m1.queuedOffline, isTrue);
        expect(m1.synced, isFalse);

        // Agent on offline Mobile tries to move the userPinned Desktop session
        // and add a tag. Human userPinned must win on Primary while tags merge!
        final m2 = await offlineService.fileSession(
          sessionId: 'shared-s1',
          sourceNodeId: authorityId,
          folderId: 'fld-mobile-notes',
          tags: const <String>['mobile-followup'],
          actor: CurationActor.agent,
        );
        expect(m2.ok, isTrue);
        expect(m2.queuedOffline, isTrue);
        expect(offlineService.pendingOutboxCount, 2);
        expect(offlineService.currentRev, 0);

        await offlineService.flush();
        offlineService.dispose();

        // Phase 2: App restarts, Hub connects, reconnect flush drains outbox!
        final restartedStore = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => nowMs + 5000,
        );
        final onlineService = MobileKnowledgeService(
          store: restartedStore,
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => onlineNodes,
          localHubDeviceIdProvider: () => 'phone-dev-1',
          clock: () => nowMs + 5000,
        );
        addTearDown(() async {
          await onlineService.flush();
          onlineService.dispose();
        });

        expect(onlineService.pendingOutboxCount, 2);
        expect(onlineService.getFolder('fld-mobile-notes')?.name, 'Mobile Notes');

        relay.connected = true;
        final syncedRev = await onlineService.syncWithAuthority();

        expect(syncedRev, 3);
        expect(onlineService.currentRev, 3);
        expect(onlineService.pendingOutboxCount, 0);
        expect(onlineService.syncStatus, MobileKnowledgeSyncStatus.synced);

        // Verify convergence with Primary:
        // 1. Mobile's folder was committed on Primary & synced back.
        expect(onlineService.getFolder('fld-mobile-notes')?.name, 'Mobile Notes');
        expect(relay.primaryStore.getFolder('fld-mobile-notes')?.name, 'Mobile Notes');
        // 2. Desktop's human userPinned folder assignment won over Mobile's agent op,
        //    while tags merged commutatively (`tag-rust` + `tag-mobile-followup`).
        final converged = onlineService.getOverlay(authorityId, 'shared-s1');
        expect(converged, isNotNull);
        expect(converged!.folderId, 'fld-desktop');
        expect(converged.userPinned, isTrue);
        expect(
          converged.topicTags,
          containsAll(<String>['tag-rust', 'tag-mobile-followup']),
        );

        // 3. Idempotent retry of an already-committed clientOpId returns duplicate=true.
        final dupResult = await relay.port.commitPatch(
          authorityNodeId: authorityId,
          patch: CurationPatch(
            patchId: m1.patchId!,
            clientOpId: m1.clientOpId!,
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: 'phone-dev-1',
            createdAtMs: nowMs,
            ops: const <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-mobile-notes',
                  'name': 'Mobile Notes',
                },
              ),
            ],
          ),
        );
        expect(dupResult.ok, isTrue);
        expect(dupResult.duplicate, isTrue);
        expect(relay.primaryStore.currentRev, 3);
      },
    );

    test(
      'knowledge.changed push triggers incremental catch-up and skips redundant rev',
      () async {
        const authorityId = 'node-desktop-1';
        final relay = _FakePrimaryKnowledgeRelay(authorityNodeId: authorityId);
        relay.connected = true;

        final nodes = <HubNodeInfo>[
          const HubNodeInfo(
            nodeId: authorityId,
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => nodes,
        );
        addTearDown(service.dispose);

        // Primary commits rev=1 and pushes knowledge.changed.
        relay.primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'desk-p1',
            clientOpId: 'desk-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: 1700003000000,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-astro',
                  'name': 'Astrophotography',
                  'scope': 'personalMesh',
                  'radarEligible': true,
                },
              ),
            ],
          ),
        );

        relay.pushKnowledgeChanged();
        await pumpEventQueue();

        expect(service.currentRev, 1);
        expect(service.getFolder('fld-astro')?.name, 'Astrophotography');

        // Re-sending knowledge.changed at rev=1 must NOT trigger any network RPC.
        final countBefore = relay.sentEnvelopes.length;
        relay.pushKnowledgeChanged();
        await pumpEventQueue();
        expect(relay.sentEnvelopes.length, countBefore);
      },
    );

    test(
      'falls back to knowledge.snapshot.req when authority reports requiresSnapshot=true',
      () async {
        const authorityId = 'node-desktop-1';
        final relay = _FakePrimaryKnowledgeRelay(authorityNodeId: authorityId);
        relay.connected = true;
        relay.forceRequiresSnapshot = true;

        relay.primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'desk-snap-1',
            clientOpId: 'desk-snap-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: 1700004000000,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-piano',
                  'name': 'Piano Practice',
                  'scope': 'personalMesh',
                  'radarEligible': true,
                },
              ),
            ],
          ),
        );

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: authorityId,
              name: 'Workstation',
              kind: 'desktop',
              platform: 'windows',
              online: true,
            ),
          ],
        );
        addTearDown(service.dispose);

        final rev = await service.syncWithAuthority();
        expect(rev, 1);
        expect(service.getFolder('fld-piano')?.name, 'Piano Practice');
        expect(
          relay.sentEnvelopes.map((e) => e.type),
          containsAllInOrder(<String>[
            KnowledgeMessageType.patchesReq,
            KnowledgeMessageType.snapshotReq,
          ]),
        );
      },
    );

    test(
      'selects online Desktop node as Primary Authority with hysteresis and fails fast on disconnect',
      () async {
        var nodes = <HubNodeInfo>[
          const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
          const HubNodeInfo(
            nodeId: 'phone-self-hub-id',
            name: 'Self Phone Relay',
            kind: 'mobile',
            platform: 'android',
            online: true,
          ),
          const HubNodeInfo(
            nodeId: 'node-headless-1',
            name: 'Cloud Runner',
            kind: 'headless',
            platform: 'linux',
            online: true,
          ),
          const HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Primary Desktop',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        final port = HubKnowledgeSyncPort(
          isConnected: () => true,
          sendEnvelope: (_) {},
        );
        addTearDown(port.dispose);

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(),
          syncPort: port,
          isHubConnectedProvider: () => true,
          nodesProvider: () => nodes,
          localHubDeviceIdProvider: () => 'phone-self-hub-id',
        );
        addTearDown(service.dispose);

        // Prefers online desktop over headless/local/self.
        expect(service.primaryAuthorityNodeId, 'node-desktop-1');

        // Start a pending RPC and simulate unexpected disconnect -> fails immediately.
        final pendingRpc = port.fetchSnapshot(
          authorityNodeId: 'node-desktop-1',
        );
        expect(port.pendingRequestCount, 1);
        service.handleHubDisconnected();
        await expectLater(
          pendingRpc,
          throwsA(
            isA<HubRelayException>().having(
              (e) => e.code,
              'code',
              'disconnected',
            ),
          ),
        );
        expect(port.pendingRequestCount, 0);
        expect(service.syncStatus, MobileKnowledgeSyncStatus.offline);

        // If Desktop goes offline, fails over to remaining online remote node.
        nodes = <HubNodeInfo>[
          const HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Primary Desktop',
            kind: 'desktop',
            platform: 'windows',
            online: false,
          ),
          const HubNodeInfo(
            nodeId: 'node-headless-1',
            name: 'Cloud Runner',
            kind: 'headless',
            platform: 'linux',
            online: true,
          ),
        ];
        expect(service.primaryAuthorityNodeId, 'node-headless-1');
      },
    );

    test(
      'R1: concurrent local edit queued during in-flight sync preserves committed remote patches without poisoning clientOpId',
      () async {
        const nowMs = 1700005000000;
        const authorityId = 'node-desktop-1';
        final relay = _FakePrimaryKnowledgeRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );
        relay.connected = true;

        final nodes = <HubNodeInfo>[
          const HubNodeInfo(
            nodeId: authorityId,
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => nodes,
          localHubDeviceIdProvider: () => 'phone-dev-1',
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        // Seed offline P1 on follower.
        relay.connected = false;
        await service.upsertFolder(folderId: 'fld-p1', name: 'Local P1');
        expect(service.pendingOutboxCount, 1);

        // Primary independently commits a remote folder.
        relay.primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'desk-remote-1',
            clientOpId: 'desk-remote-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-remote',
                  'name': 'Desktop Remote',
                },
              ),
            ],
          ),
        );

        // Intercept the first commitPatch(P1) so we can enqueue P2 while P1 is in flight.
        final p1Gate = Completer<void>();
        var pausedP1 = false;
        relay.interceptRequest = (req, deliver) {
          if (!pausedP1 && req.type == KnowledgeMessageType.patchCommitReq) {
            pausedP1 = true;
            unawaited(p1Gate.future.then((_) => deliver()));
            return;
          }
          scheduleMicrotask(deliver);
        };

        relay.connected = true;
        final syncFuture = service.syncWithAuthority();
        await pumpEventQueue();
        expect(pausedP1, isTrue);

        // Enqueue P2 locally while P1 is still awaiting Primary ack.
        // upsertFolder enqueues synchronously and awaits the coalesced sync.
        final p2Future = service.upsertFolder(
          folderId: 'fld-p2',
          name: 'Local P2',
        );
        expect(service.pendingOutboxCount, 2);

        // Release P1 -> sync pass 1 drains P1, fetches Remote + P1, and keeps P2
        // projected; coalesced pass 2 drains P2 cleanly.
        p1Gate.complete();
        final results = await Future.wait<Object?>(<Future<Object?>>[
          syncFuture,
          p2Future,
        ]);
        final finalRev = results[0]! as int;
        final p2Result = results[1]! as MobileKnowledgeMutationResult;
        expect(p2Result.ok, isTrue);
        expect(p2Result.synced, isTrue);

        expect(finalRev, 3);
        expect(service.currentRev, 3);
        expect(service.pendingOutboxCount, 0);
        expect(service.getFolder('fld-remote')?.name, 'Desktop Remote');
        expect(service.getFolder('fld-p1')?.name, 'Local P1');
        expect(service.getFolder('fld-p2')?.name, 'Local P2');
      },
    );

    test(
      'R2: follower undo rejects already-committed patches without inventing local rev and stays in sync with Primary',
      () async {
        const nowMs = 1700006000000;
        const authorityId = 'node-desktop-1';
        final relay = _FakePrimaryKnowledgeRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );
        relay.connected = true;

        final nodes = <HubNodeInfo>[
          const HubNodeInfo(
            nodeId: authorityId,
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ];

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => nodes,
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        final created = await service.upsertFolder(
          folderId: 'fld-committed',
          name: 'Committed Folder',
        );
        expect(created.ok, isTrue);
        expect(created.synced, isTrue);
        expect(service.currentRev, 1);

        // Attempting local undo on a synced patch must fail cleanly without bumping rev.
        final undoRes = service.undoPatch(targetPatchId: created.patchId!);
        expect(undoRes.ok, isFalse);
        expect(undoRes.conflictCode, 'undo_requires_primary_authority');
        expect(service.currentRev, 1);
        expect(service.getFolder('fld-committed')?.name, 'Committed Folder');

        // Primary commits rev=2 and pushes knowledge.changed -> follower catches up cleanly.
        relay.primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'desk-rev-2',
            clientOpId: 'desk-op-2',
            baseRev: 1,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs + 1000,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-primary-2',
                  'name': 'Primary Rev 2',
                },
              ),
            ],
          ),
        );
        relay.pushKnowledgeChanged();
        await pumpEventQueue();
        expect(service.currentRev, 2);
        expect(service.getFolder('fld-primary-2')?.name, 'Primary Rev 2');
      },
    );

    test(
      'R3: configureTenant fences in-flight syncs and concurrent tenant switches without cross-tenant contamination',
      () async {
        const nowMs = 1700007000000;
        const authorityId = 'node-desktop-1';
        final relay = _FakePrimaryKnowledgeRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );
        relay.connected = true;
        relay.primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'tenant-a-p1',
            clientOpId: 'tenant-a-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-tenant-a',
                  'name': 'Tenant A Secret',
                },
              ),
            ],
          ),
        );

        final holdPatches = Completer<void>();
        relay.interceptRequest = (req, deliver) {
          unawaited(holdPatches.future.then((_) => deliver()));
        };

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: authorityId,
              name: 'Workstation',
              kind: 'desktop',
              platform: 'windows',
              online: true,
            ),
          ],
          clock: () => nowMs,
        );
        addTearDown(() async {
          await service.flush();
          service.dispose();
        });

        const tenantA = KnowledgeTenantScope(
          hubServerUrl: 'https://hub-a.example.com',
          userId: 'user-a',
        );
        const tenantB = KnowledgeTenantScope(
          hubServerUrl: 'https://hub-b.example.com',
          userId: 'user-b',
        );
        await service.configureTenant(
          storageRootDir: tempRoot.path,
          tenant: tenantA,
        );

        // Start a sync for Tenant A that blocks on patches.req.
        final staleSync = service.syncWithAuthority();
        await pumpEventQueue();
        expect(relay.port.pendingRequestCount, 1);

        // Switch to Tenant B mid-sync -> pending RPCs fail fast and Tenant B stays isolated.
        await service.configureTenant(
          storageRootDir: tempRoot.path,
          tenant: tenantB,
        );
        holdPatches.complete();
        await staleSync;
        await pumpEventQueue();

        expect(service.tenant, tenantB);
        expect(service.currentRev, 0);
        expect(service.syncStatus, MobileKnowledgeSyncStatus.idle);
        expect(service.getFolder('fld-tenant-a'), isNull);
        expect(service.lastSyncedAtMs, isNull);
      },
    );

    test(
      'evicts compaction_stale outbox patches and rewinds optimistic overlay on reconnect',
      () async {
        const nowMs = 1700008000000;
        const authorityId = 'node-desktop-1';
        final relay = _FakePrimaryKnowledgeRelay(
          authorityNodeId: authorityId,
          clock: () => nowMs,
        );
        relay.primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'desk-1',
            clientOpId: 'desk-op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: authorityId,
            createdAtMs: nowMs,
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-primary',
                  'name': 'Primary Folder',
                },
              ),
            ],
          ),
        );

        final service = MobileKnowledgeService(
          store: MobileKnowledgeStore(clock: () => nowMs),
          syncPort: relay.port,
          isHubConnectedProvider: () => relay.connected,
          nodesProvider: () => const <HubNodeInfo>[
            HubNodeInfo(
              nodeId: authorityId,
              name: 'Workstation',
              kind: 'desktop',
              platform: 'windows',
              online: true,
            ),
          ],
          clock: () => nowMs,
        );
        addTearDown(service.dispose);

        // Offline follower submits a CAS-guarded compaction patch at stale expectedRev=0.
        final stalePatch = await service.submitPatch(
          expectedRev: 0,
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-stale-promoted',
                'name': 'Stale Promoted',
              },
            ),
          ],
          reason: 'counter_triggered_compaction',
        );
        expect(stalePatch.ok, isTrue);
        expect(service.getFolder('fld-stale-promoted'), isNotNull);

        // Reconnect: Primary rejects with compaction_stale -> follower evicts outbox
        // and rewinds optimistic state cleanly to Primary's authoritative rev=1.
        relay.connected = true;
        final syncedRev = await service.syncWithAuthority();
        expect(syncedRev, 1);
        expect(service.pendingOutboxCount, 0);
        expect(service.getFolder('fld-stale-promoted'), isNull);
        expect(service.getFolder('fld-primary')?.name, 'Primary Folder');
      },
    );
  });
}
