import 'dart:convert';

import 'package:acp/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_context_radar_hook.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/state/hooks/mobile_capability_bootstrap_hook.dart';
import 'package:polyglot_mobile/state/hooks/mobile_session_hook_pipeline.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';


void main() {
  group('MobileContextRadarHook (ADR 0008 + ADR 0016 §3.4)', () {
    late MobileKnowledgeService knowledgeService;
    late MobileContextRadarHook radarHook;
    late MobileSessionHookPipeline pipeline;

    setUp(() async {
      knowledgeService = MobileKnowledgeService(
        store: MobileKnowledgeStore(clock: () => 1700006000000),
        clock: () => 1700006000000,
      );
      radarHook = MobileContextRadarHook(knowledgeService: knowledgeService);
      pipeline = MobileSessionHookPipeline(
        runners: <LifecycleHookRunner>[
          MobileCapabilityBootstrapHook(),
          radarHook,
        ],
      );

      // Seed one personalMesh folder and one strictly isolated folder.
      await knowledgeService.upsertFolder(
        folderId: 'fld-personal',
        name: 'Personal Mesh',
        scope: FolderScope.personalMesh,
        radarEligible: true,
        anchorTags: const <String>['tennis'],
      );
      await knowledgeService.upsertFolder(
        folderId: 'fld-isolated',
        name: 'Confidential Work',
        scope: FolderScope.isolated,
        radarEligible: false,
        anchorTags: const <String>['secret-corp'],
      );
      await knowledgeService.fileSession(
        sessionId: 'desk-personal-1',
        sourceNodeId: 'node-desktop-1',
        folderId: 'fld-personal',
        tags: const <String>['tennis'],
        digestSummary: 'Cross-node tennis string tension notes.',
      );
      await knowledgeService.fileSession(
        sessionId: 'desk-secret-1',
        sourceNodeId: 'node-desktop-1',
        folderId: 'fld-isolated',
        tags: const <String>['secret-corp'],
        digestSummary: 'TOP_SECRET_ISOLATED_DIGEST_MUST_NEVER_LEAK',
      );
    });

    tearDown(() {
      knowledgeService.dispose();
    });

    test(
      'enforces strict zero-bleed for isolated active folders and never leaks isolated digests into personalMesh',
      () async {
        // Assign active session mob-iso to isolated folder.
        await knowledgeService.fileSession(
          sessionId: 'mob-iso',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-isolated',
        );

        final standalonePipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[radarHook],
        );

        // 1. Session in isolated folder gets ZERO radar injection.
        final isoResult = await standalonePipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv-iso',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'mob-iso',
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            prompt: 'Review NDA',
            blocks: <ContentBlock>[TextContent('Review NDA')],
          ),
        );
        expect(isoResult.action, HookAction.continueAction);
        expect(isoResult.prompt, isNull);
        expect(isoResult.blocks, isNull);

        // 2. Session in personalMesh folder gets personalMesh digest but ZERO isolated bleed.
        await knowledgeService.fileSession(
          sessionId: 'mob-mesh',
          sourceNodeId: kLocalPhoneNodeId,
          folderId: 'fld-personal',
          digestSummary: 'SELF_SESSION_DIGEST_EXCLUDED',
        );
        final meshResult = await standalonePipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv-mesh',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'mob-mesh',
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            prompt: 'Plan weekend practice',
            blocks: <ContentBlock>[
              ImageContent(data: 'abc', mimeType: 'image/png'),
              TextContent('Plan weekend practice'),
            ],
          ),
        );
        expect(meshResult.action, HookAction.continueAction);
        expect(meshResult.prompt, isNull);
        expect(meshResult.blocks, isNotNull);
        expect(meshResult.blocks!.length, 2);
        expect(meshResult.blocks!.first, isA<ImageContent>());

        final injectedText = (meshResult.blocks![1] as TextContent).text;
        expect(injectedText, contains('<polyglot_context_radar>'));
        expect(injectedText, contains('Cross-node tennis string tension notes.'));
        expect(injectedText, isNot(contains('TOP_SECRET_ISOLATED_DIGEST_MUST_NEVER_LEAK')));
        expect(injectedText, isNot(contains('Confidential Work')));
        expect(injectedText, isNot(contains('SELF_SESSION_DIGEST_EXCLUDED')));

        // 3. Turn 2 is disarmed (zero per-turn tax); side-branch is ignored; compaction re-arms once.
        final turn2 = await standalonePipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv-mesh-2',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'mob-mesh',
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            prompt: 'Follow-up turn',
            blocks: <ContentBlock>[TextContent('Follow-up turn')],
          ),
        );
        expect(turn2.blocks, isNull);

        standalonePipeline.notifyCompactionCompleted(
          'mob-mesh',
          compactionEntryId: 'cmp-1',
        );
        final sideBranch = await standalonePipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv-side',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'mob-mesh',
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            branchScope: HookBranchScope.sideBranch,
            prompt: 'Side branch query',
            blocks: <ContentBlock>[TextContent('Side branch query')],
          ),
        );
        expect(sideBranch.blocks, isNull);

        final afterCompaction = await standalonePipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv-mesh-3',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'mob-mesh',
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            prompt: 'Post-compaction turn',
            blocks: <ContentBlock>[TextContent('Post-compaction turn')],
          ),
        );
        expect(afterCompaction.blocks, isNotNull);
        expect(
          (afterCompaction.blocks!.single as TextContent).text,
          contains('<polyglot_context_radar>'),
        );
      },
    );

    test(
      'strictly enforces <= 1536 UTF-8 byte ceiling including wrapper tags with multi-byte CJK/emoji digests and composes with capability bootstrap hook',
      () async {
        // Populate dense multi-byte folders and digests well beyond 1.5 KB.
        for (var i = 0; i < 16; i++) {
          await knowledgeService.upsertFolder(
            folderId: 'fld-cjk-$i',
            name: '知识星空岛屿分组-$i-✨',
            scope: FolderScope.personalMesh,
            radarEligible: true,
            anchorTags: <String>['天文摄影-$i', '咖啡冲煮-$i'],
          );
          await knowledgeService.fileSession(
            sessionId: 'desk-cjk-$i',
            sourceNodeId: 'node-desktop-1',
            folderId: 'fld-cjk-$i',
            digestSummary:
                '跨设备多字节摘要测试第$i条：记录赤道仪极轴校准误差与手冲研磨度调整参数，验证严格字节上限不越界。🌟🚀',
          );
        }

        final envelope = radarHook.buildRadarEnvelopeForSession('mob-new-1');
        expect(envelope, isNotNull);
        final byteLen = utf8.encode(envelope!).length;
        expect(byteLen, greaterThan(0));
        expect(byteLen, lessThanOrEqualTo(KnowledgeGuardrails.maxRadarUtf8Bytes));
        expect(envelope.startsWith('<polyglot_context_radar>\n'), isTrue);
        expect(envelope.endsWith('\n</polyglot_context_radar>'), isTrue);

        // Verify composition with MobileCapabilityBootstrapHook in the full pipeline.
        final combined = await pipeline.evaluateProtocolHook(
          const HostHookInvokePayload(
            invocationId: 'inv-composed',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: 'mob-new-1',
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            prompt: 'Hello world',
            blocks: <ContentBlock>[TextContent('Hello world')],
          ),
        );
        expect(combined.action, HookAction.continueAction);
        expect(combined.prompt, isNull);
        expect(combined.blocks, isNotNull);
        final text = (combined.blocks!.single as TextContent).text;
        expect(text, contains('<polyglot_session_context>'));
        expect(text, contains('<polyglot_context_radar>'));
        expect(text, endsWith('Hello world'));
      },
    );

    test(
      'deduplicates strictly per (sessionId, rev) across turns 1..4 and re-injects once on rev bump, compaction, or provider handoff while keeping prompt null',
      () async {
        final standalonePipeline = MobileSessionHookPipeline(
          runners: <LifecycleHookRunner>[radarHook],
        );

        Future<HostHookResultPayload> sendTurn(
          String sessionId,
          int turnNum,
          String userText,
        ) => standalonePipeline.evaluateProtocolHook(
          HostHookInvokePayload(
            invocationId: 'inv-$sessionId-$turnNum',
            event: ProtocolHookEvent.beforePrompt,
            sessionId: sessionId,
            agentId: 'agy',
            timeoutMs: defaultBeforePromptHookTimeoutMs,
            prompt: userText,
            blocks: <ContentBlock>[TextContent(userText)],
          ),
        );

        // Authoritative rev 1 snapshot with personalMesh folder & digest.
        knowledgeService.store.replaceFromSnapshot(
          KnowledgeSnapshot(
            rev: 1,
            authorityNodeId: 'node-desktop-1',
            generatedAtMs: 1700006001000,
            folders: const <TopicFolder>[
              TopicFolder(
                id: 'fld-mesh',
                name: 'Mesh',
                policy: FolderPolicy(
                  scope: FolderScope.personalMesh,
                  radarEligible: true,
                ),
                anchorTags: <String>['tennis'],
                createdAtMs: 1,
                updatedAtMs: 1,
              ),
            ],
            tags: const <TagEntry>[],
            aliases: const <TagAlias>[],
            overlays: const <SessionOverlay>[
              SessionOverlay(
                anchor: SourceAnchor(
                  nodeId: 'node-desktop-1',
                  sessionId: 'desk-1',
                ),
                folderId: 'fld-mesh',
                topicTags: <String>['tag-tennis'],
                digestSummary: 'Rev-1 tennis drill notes',
                updatedAtMs: 100,
              ),
            ],
          ),
        );

        // Turn 1 at rev=1: injects once in blocks ONLY (prompt stays null).
        final t1 = await sendTurn('mob-rev', 1, 'Turn 1 question');
        expect(t1.prompt, isNull);
        expect(t1.toJson().containsKey('prompt'), isFalse);
        expect(t1.blocks, isNotNull);
        expect(
          (t1.blocks!.single as TextContent).text,
          contains('Rev-1 tennis drill notes'),
        );
        expect(radarHook.lastInjectedRevision('mob-rev'), 1);
        expect(radarHook.isArmed('mob-rev'), isFalse);

        // Turns 2, 3, 4 at same rev=1: zero repeat injections.
        for (var turn = 2; turn <= 4; turn++) {
          final res = await sendTurn('mob-rev', turn, 'Turn $turn follow-up');
          expect(res.prompt, isNull, reason: 'Turn $turn must not mutate prompt');
          expect(res.blocks, isNull, reason: 'Turn $turn must stay deduped at rev=1');
        }

        // Authoritative rev advances 1 -> 2 with updated digest -> re-arms once.
        knowledgeService.store.replaceFromSnapshot(
          KnowledgeSnapshot(
            rev: 2,
            authorityNodeId: 'node-desktop-1',
            generatedAtMs: 1700006002000,
            folders: const <TopicFolder>[
              TopicFolder(
                id: 'fld-mesh',
                name: 'Mesh',
                policy: FolderPolicy(
                  scope: FolderScope.personalMesh,
                  radarEligible: true,
                ),
                anchorTags: <String>['tennis'],
                createdAtMs: 1,
                updatedAtMs: 2,
              ),
            ],
            tags: const <TagEntry>[],
            aliases: const <TagAlias>[],
            overlays: const <SessionOverlay>[
              SessionOverlay(
                anchor: SourceAnchor(
                  nodeId: 'node-desktop-1',
                  sessionId: 'desk-1',
                ),
                folderId: 'fld-mesh',
                topicTags: <String>['tag-tennis'],
                digestSummary: 'Rev-2 updated serve breakdown',
                updatedAtMs: 200,
              ),
            ],
          ),
        );
        expect(radarHook.isArmed('mob-rev'), isTrue);

        final t5 = await sendTurn('mob-rev', 5, 'Turn 5 after rev bump');
        expect(t5.prompt, isNull);
        expect(t5.blocks, isNotNull);
        expect(
          (t5.blocks!.single as TextContent).text,
          contains('Rev-2 updated serve breakdown'),
        );
        expect(radarHook.lastInjectedRevision('mob-rev'), 2);
        expect(radarHook.isArmed('mob-rev'), isFalse);

        // Turn 6 at rev=2: deduped again.
        final t6 = await sendTurn('mob-rev', 6, 'Turn 6 at rev 2');
        expect(t6.blocks, isNull);

        // Compaction resets dedupe state -> injects once at rev=2, then dedupes.
        standalonePipeline.notifyCompactionCompleted(
          'mob-rev',
          compactionEntryId: 'cmp-rev-1',
        );
        final t7 = await sendTurn('mob-rev', 7, 'Turn 7 post-compaction');
        expect(t7.prompt, isNull);
        expect(t7.blocks, isNotNull);
        expect(
          (t7.blocks!.single as TextContent).text,
          contains('<polyglot_context_radar>'),
        );
        final t8 = await sendTurn('mob-rev', 8, 'Turn 8 post-compaction');
        expect(t8.blocks, isNull);

        // Provider handoff resets dedupe state -> injects once at rev=2, then dedupes.
        standalonePipeline.notifyProviderSwitched(
          'mob-rev',
          handoffEntryId: 'ho-rev-1',
        );
        final t9 = await sendTurn('mob-rev', 9, 'Turn 9 post-handoff');
        expect(t9.prompt, isNull);
        expect(t9.blocks, isNotNull);
        expect(
          (t9.blocks!.single as TextContent).text,
          contains('<polyglot_context_radar>'),
        );
        final t10 = await sendTurn('mob-rev', 10, 'Turn 10 post-handoff');
        expect(t10.blocks, isNull);
      },
    );

    test(
      'mobile inherits core autoFile policy, radar curation hint, fail-closed dangling folder, and instant Black Hole MOC attach',
      () async {
        // 1. Seed active autoFile=true + autoFile=false folders.
        await knowledgeService.upsertFolder(
          folderId: 'fld-tt',
          name: 'Table Tennis',
          scope: FolderScope.personalMesh,
          autoFile: true,
          radarEligible: true,
          anchorTags: const <String>['table-tennis'],
        );
        await knowledgeService.upsertFolder(
          folderId: 'fld-private-plan',
          name: 'Life Planning',
          scope: FolderScope.personalMesh,
          autoFile: false,
          radarEligible: true,
          anchorTags: const <String>['career'],
        );

        // Agent explicitly filing into autoFile=false fails closed with auto_file_disallowed.
        final denied = await knowledgeService.fileSession(
          sourceNodeId: kLocalPhoneNodeId,
          sessionId: 'mob-life-1',
          folderId: 'fld-private-plan',
          tags: const <String>['career'],
          actor: CurationActor.agent,
        );
        expect(denied.ok, isFalse);
        expect(
          denied.conflictCode,
          KnowledgeConflictCode.autoFileDisallowed.wireName,
        );

        // Unfiled session matching unique autoFile=true anchorTag auto-files immediately.
        final autoFiled = await knowledgeService.fileSession(
          sourceNodeId: kLocalPhoneNodeId,
          sessionId: 'mob-tt-1',
          tags: const <String>['table-tennis'],
          actor: CurationActor.agent,
        );
        expect(autoFiled.ok, isTrue);
        expect(
          knowledgeService.getOverlay(kLocalPhoneNodeId, 'mob-tt-1')?.folderId,
          'fld-tt',
        );

        // Non-isolated radar includes the concise curation hint within <= 1536 bytes.
        final radarEnvelope = radarHook.buildRadarEnvelopeForSession('mob-tt-1');
        expect(radarEnvelope, isNotNull);
        expect(radarEnvelope, contains('polyglot_taxonomy_file_session'));
        expect(radarEnvelope, contains('polyglot_kb_crystallize'));
        expect(
          utf8.encode(radarEnvelope!).length,
          lessThanOrEqualTo(KnowledgeGuardrails.maxRadarUtf8Bytes),
        );

        // Unknown/dangling overlay folderId fails closed (returns null).
        await knowledgeService.fileSession(
          sourceNodeId: kLocalPhoneNodeId,
          sessionId: 'mob-dangling',
          folderId: 'fld-missing',
          actor: CurationActor.user,
        );
        expect(radarHook.buildRadarEnvelopeForSession('mob-dangling'), isNull);

        // Black Hole crystallizeFromAnchors immediately attaches non-pinned atomic
        // card to an existing compatible active MOC in the same atomic patch.
        final seedCard = await knowledgeService.crystallizeCard(
          cardId: 'card-tt-seed',
          title: 'Fan A Blade',
          summary: '87.7g Fan A blade baseline.',
          topicTags: const <String>['table-tennis'],
          folderId: 'fld-tt',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: kLocalPhoneNodeId, sessionId: 'mob-tt-1'),
          ],
        );
        expect(seedCard.ok, isTrue);
        final mocRes = await knowledgeService.crystallizeCard(
          cardId: 'moc-tt',
          kind: KnowledgeCardKind.moc,
          title: 'Table Tennis Hub',
          summary: '- Fan A blade baseline [#card-tt-seed]',
          topicTags: const <String>['table-tennis'],
          folderId: 'fld-tt',
        );
        expect(mocRes.ok, isTrue);

        final bhRes = await knowledgeService.crystallizeFromAnchors(
          title: 'D09C Care',
          summary: 'Clean with Butterfly 75810 foam after practice.',
          topicTags: const <String>['table-tennis'],
          folderId: 'fld-tt',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: kLocalPhoneNodeId,
              sessionId: 'mob-tt-1',
              entryId: 'msg-42',
            ),
          ],
        );
        expect(bhRes.ok, isTrue);
        final bhCardId = bhRes.entityId!;
        final graph = knowledgeService.readCardWithGraph(bhCardId)!;
        expect(
          graph.edges.any(
            (e) =>
                e.kind == KnowledgeEdgeKind.belongsToMoc && e.toId == 'moc-tt',
          ),
          isTrue,
        );

        // 1-tap Undo reverts both the card and its instant belongs_to_moc edge.
        final undone = knowledgeService.undoPatch(targetPatchId: bhRes.patchId!);
        expect(undone.ok, isTrue);
        expect(knowledgeService.getCard(bhCardId), isNull);
        expect(
          knowledgeService.store.listEdgesForCard(
            bhCardId,
            kind: KnowledgeEdgeKind.belongsToMoc,
          ),
          isEmpty,
        );
      },
    );
  });
}
