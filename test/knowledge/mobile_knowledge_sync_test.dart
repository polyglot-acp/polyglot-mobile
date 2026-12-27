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
  final List<HubEnvelope> sentEnvelopes = <HubEnvelope>[];
  late final HubKnowledgeSyncPort port = HubKnowledgeSyncPort(
    isConnected: () => connected,
    sendEnvelope: _handleClientSend,
  );

  void _handleClientSend(HubEnvelope env) {
    sentEnvelopes.add(env);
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
            ops: const <CurationOp>[],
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
  });
}
