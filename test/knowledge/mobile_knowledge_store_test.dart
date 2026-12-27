import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';

void main() {
  group('MobileKnowledgeStore', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'polyglot_mobile_kb_store_',
      );
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'persists authoritative state and patch history in decoupled storage across restart',
      () async {
        const nowMs = 1700000000000;
        const tenant = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com/',
          userId: 'user-alpha',
        );

        final store = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          initialAuthorityNodeId: 'node-desktop-1',
          clock: () => nowMs,
        );
        final engine = KnowledgeEngine(store, clock: () => nowMs);

        final commit = engine.commitPatch(
          CurationPatch(
            patchId: 'patch-1',
            clientOpId: 'op-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: 'node-desktop-1',
            createdAtMs: nowMs,
            ops: <CurationOp>[
              const CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-tennis',
                  'name': 'Tennis',
                  'scope': 'personalMesh',
                  'retention': 'active',
                  'radarEligible': true,
                  'anchorTags': <String>['tennis'],
                },
              ),
              CurationOp(
                op: 'file_session',
                fields: <String, Object?>{
                  'anchor': const SourceAnchor(
                    nodeId: 'node-desktop-1',
                    sessionId: 'sess-1',
                  ).toJson(),
                  'folderId': 'fld-tennis',
                  'tags': const <String>['tennis', 'serve-mechanics'],
                  'digestSummary': 'Dialed in second-serve kick toss height.',
                  'userPinned': true,
                },
              ),
            ],
          ),
        );
        expect(commit.ok, isTrue);
        expect(commit.rev, 1);

        await store.flush();
        await store.dispose();

        // Storage must live under knowledge/<tenantKey>/ and never create local_sessions/.
        expect(
          Directory(p.join(tempRoot.path, 'local_sessions')).existsSync(),
          isFalse,
        );
        final persistedFile = File(
          MobileKnowledgeStore.resolveTenantFilePath(
            storageRootDir: tempRoot.path,
            tenant: tenant,
          ),
        );
        expect(persistedFile.existsSync(), isTrue);

        // Reopen fresh instance from disk.
        final reopened = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => nowMs + 1000,
        );
        addTearDown(reopened.dispose);

        expect(reopened.currentRev, 1);
        expect(reopened.authorityNodeId, 'node-desktop-1');
        expect(reopened.getFolder('fld-tennis')?.name, 'Tennis');
        expect(
          reopened.getFolder('fld-tennis')?.policy.allowsRadarSharing,
          isTrue,
        );
        final overlay = reopened.getOverlay('node-desktop-1::sess-1');
        expect(overlay, isNotNull);
        expect(overlay!.folderId, 'fld-tennis');
        expect(overlay.userPinned, isTrue);
        expect(
          overlay.digestSummary,
          'Dialed in second-serve kick toss height.',
        );
        expect(reopened.findPatchByClientOpId('op-1')?.rev, 1);
        expect(reopened.getUndoSnapshot('patch-1'), isNotNull);
      },
    );

    test(
      'persists kb_sync_outbox and replays optimistic writes across restart without advancing rev',
      () async {
        const tenant = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-alpha',
        );
        final store = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => 1700000100000,
        );

        // Seed authoritative rev=3 snapshot from Primary.
        store.replaceFromSnapshot(
          const KnowledgeSnapshot(
            rev: 3,
            authorityNodeId: 'node-desktop-1',
            folders: <TopicFolder>[
              TopicFolder(
                id: 'fld-work',
                name: 'Work',
                policy: FolderPolicy(
                  scope: FolderScope.isolated,
                  retention: RetentionState.active,
                ),
                createdAtMs: 1700000000000,
                updatedAtMs: 1700000000000,
              ),
            ],
            generatedAtMs: 1700000050000,
          ),
        );

        // Apply offline optimistic patch on mobile.
        store.applyOptimisticPatch(
          CurationPatch(
            patchId: 'patch-mobile-1',
            clientOpId: 'uuid-mobile-1',
            baseRev: 3,
            actor: CurationActor.user,
            deviceId: 'phone-1',
            createdAtMs: 1700000100000,
            ops: <CurationOp>[
              const CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-coffee',
                  'name': 'Coffee',
                  'scope': 'personalMesh',
                  'radarEligible': true,
                },
              ),
              CurationOp(
                op: 'file_session',
                fields: <String, Object?>{
                  'anchor': const SourceAnchor(
                    nodeId: 'local_phone',
                    sessionId: 'mob-s1',
                  ).toJson(),
                  'folderId': 'fld-coffee',
                  'tags': const <String>['pour-over'],
                  'digestSummary': '92C V60 bloom recipe.',
                },
              ),
            ],
          ),
        );

        // Optimistic writes are visible immediately while rev stays at 3.
        expect(store.currentRev, 3);
        expect(store.hasOptimisticOverlay, isTrue);
        expect(store.peekOutbox().length, 1);
        expect(store.getFolder('fld-coffee')?.name, 'Coffee');
        expect(
          store.getOverlay('local_phone::mob-s1')?.folderId,
          'fld-coffee',
        );

        await store.flush();
        await store.dispose();

        // Simulate app restart.
        final reopened = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
          clock: () => 1700000200000,
        );
        addTearDown(reopened.dispose);

        expect(reopened.currentRev, 3);
        expect(reopened.hasOptimisticOverlay, isTrue);
        expect(reopened.peekOutbox().map((e) => e.clientOpId), <String>[
          'uuid-mobile-1',
        ]);
        expect(reopened.getFolder('fld-coffee')?.name, 'Coffee');
        expect(
          reopened.getOverlay('local_phone::mob-s1')?.digestSummary,
          '92C V60 bloom recipe.',
        );
        expect(reopened.findPatchByClientOpId('uuid-mobile-1'), isNull);

        // Acking the sole outbox entry rewinds live tables back to clean rev=3 base.
        reopened.ackOutbox('uuid-mobile-1');
        expect(reopened.peekOutbox(), isEmpty);
        expect(reopened.hasOptimisticOverlay, isFalse);
        expect(reopened.getFolder('fld-coffee'), isNull);
        expect(reopened.getFolder('fld-work')?.name, 'Work');
      },
    );

    test(
      'partitions storage strictly by (hubServerUrl, userId) tenant scope',
      () async {
        const tenantA = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-alpha',
        );
        const tenantB = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-beta',
        );
        const tenantC = KnowledgeTenantScope(
          hubServerUrl: 'https://hub-other.example.com',
          userId: 'user-alpha',
        );

        expect(tenantA.storageKey, isNot(tenantB.storageKey));
        expect(tenantA.storageKey, isNot(tenantC.storageKey));
        expect(tenantB.storageKey, isNot(tenantC.storageKey));

        final storeA = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenantA,
        );
        storeA.upsertFolder(
          const TopicFolder(
            id: 'fld-secret-a',
            name: 'Alpha Only',
            policy: FolderPolicy(),
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        );
        await storeA.flush();
        await storeA.dispose();

        final storeB = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenantB,
        );
        addTearDown(storeB.dispose);

        expect(storeB.listFolders(includeArchived: true), isEmpty);
        expect(storeB.getFolder('fld-secret-a'), isNull);
      },
    );

    test(
      'recovers gracefully from corrupt persisted JSON by backing it up',
      () async {
        const tenant = KnowledgeTenantScope(
          hubServerUrl: 'https://hub.example.com',
          userId: 'user-corrupt',
        );
        final path = MobileKnowledgeStore.resolveTenantFilePath(
          storageRootDir: tempRoot.path,
          tenant: tenant,
        );
        final file = File(path);
        await file.parent.create(recursive: true);
        await file.writeAsString('{not valid json!!!');

        final store = await MobileKnowledgeStore.open(
          storageRootDir: tempRoot.path,
          tenant: tenant,
        );
        addTearDown(store.dispose);

        expect(store.currentRev, 0);
        expect(store.listFolders(includeArchived: true), isEmpty);
        expect(File('$path.corrupt').existsSync(), isTrue);
      },
    );
  });
}
