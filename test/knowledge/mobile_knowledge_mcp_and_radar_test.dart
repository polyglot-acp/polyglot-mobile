import 'dart:convert';
import 'dart:io';

import 'package:acp/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_context_radar_hook.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/knowledge/pda_mcp_taxonomy_handler.dart';
import 'package:polyglot_mobile/state/hooks/mobile_capability_bootstrap_hook.dart';
import 'package:polyglot_mobile/state/hooks/mobile_session_hook_pipeline.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_mcp_server.dart';
import 'package:polyglot_mobile/state/pda_mcp_tool_result.dart';

import '../support/fake_mcp_delegate.dart';

Future<({int statusCode, String body})> _postJson(
  Uri uri, {
  required String authHeader,
  required Object payload,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.set(HttpHeaders.authorizationHeader, authHeader);
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(payload));
    final resp = await req.close();
    final body = await utf8.decoder.bind(resp).join();
    return (statusCode: resp.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

Map<String, Object?> _decodeToolPayload(String rawBody) {
  final outer = (jsonDecode(rawBody) as Map<Object?, Object?>)
      .cast<String, Object?>();
  final result = (outer['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = result['content']! as List<Object?>;
  final text = (content.first! as Map<Object?, Object?>)['text']! as String;
  return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
}

bool _isToolError(String rawBody) {
  final outer = (jsonDecode(rawBody) as Map<Object?, Object?>)
      .cast<String, Object?>();
  final result = (outer['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  return result['isError'] == true;
}

void main() {
  group('PDA MCP polyglot_taxonomy_* extension tools', () {
    late FakeMcpDelegate delegate;
    late MobileKnowledgeService knowledgeService;
    late PdaMcpServer server;
    late Uri mcpUri;
    late String authHeader;
    late int clockMs;

    setUp(() async {
      clockMs = 1700005000000;
      delegate = FakeMcpDelegate(
        allNodes: const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            platform: 'windows',
            online: true,
          ),
        ],
        localNode: const HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          platform: 'android',
          online: true,
        ),
      );
      knowledgeService = MobileKnowledgeService(
        store: MobileKnowledgeStore(clock: () => clockMs),
        clock: () => clockMs,
      );
      server = PdaMcpServer(
        delegate: delegate,
        knowledgeService: knowledgeService,
      );
      await server.ensureStarted();
      mcpUri = Uri.parse('http://127.0.0.1:${server.port}/mcp/local-s1');
      authHeader = 'Bearer ${server.authTokenForTesting!}';
    });

    tearDown(() async {
      await server.close();
      knowledgeService.dispose();
    });

    Future<({int statusCode, String body})> callTool(
      String name,
      Map<String, Object?> arguments, {
      int id = 1,
    }) => _postJson(
      mcpUri,
      authHeader: authHeader,
      payload: <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': name,
          'arguments': arguments,
        },
      },
    );

    test(
      'opt-in tools/list omits taxonomy tools when unmounted and exposes all 5 when mounted',
      () async {
        final baseServer = PdaMcpServer(delegate: delegate);
        await baseServer.ensureStarted();
        addTearDown(baseServer.close);

        final baseResp = await _postJson(
          Uri.parse('http://127.0.0.1:${baseServer.port}/mcp'),
          authHeader: 'Bearer ${baseServer.authTokenForTesting!}',
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/list',
          },
        );
        final baseTools =
            (((jsonDecode(baseResp.body) as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!
                    as List<Object?>)
                .map((t) => (t! as Map<String, Object?>)['name']! as String)
                .toSet();
        expect(baseServer.isTaxonomyExposed, isFalse);
        expect(
          baseTools.intersection(PdaTaxonomyMcpToolNames.all),
          isEmpty,
        );

        final mountedResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/list',
          },
        );
        final mountedTools =
            (((jsonDecode(mountedResp.body) as Map<String, Object?>)['result']!
                        as Map<String, Object?>)['tools']!
                    as List<Object?>)
                .map((t) => (t! as Map<String, Object?>)['name']! as String)
                .toSet();
        expect(server.isTaxonomyExposed, isTrue);
        expect(mountedTools, containsAll(PdaTaxonomyMcpToolNames.all));
      },
    );

    test(
      'upsert_folder, file_session, catalog, list_sessions, and compact dryRun/apply/undo work end-to-end',
      () async {
        // 1. Create a personalMesh folder.
        final createFolderResp = await callTool(
          PdaTaxonomyMcpToolNames.upsertFolder,
          const <String, Object?>{
            'folderId': 'fld-tennis',
            'name': 'Tennis',
            'scope': 'personalMesh',
            'retention': 'active',
            'radarEligible': true,
            'anchorTags': <String>['tennis'],
          },
          id: 10,
        );
        expect(_isToolError(createFolderResp.body), isFalse);
        final createBody = _decodeToolPayload(createFolderResp.body);
        expect(createBody['ok'], isTrue);
        expect((createBody['folder']! as Map<String, Object?>)['id'], 'fld-tennis');

        // 2. File a session into fld-tennis with digest and tags.
        final fileResp = await callTool(
          PdaTaxonomyMcpToolNames.fileSession,
          const <String, Object?>{
            'sessionId': 'local-s1',
            'folderId': 'fld-tennis',
            'tags': <String>['tennis', 'k8s'],
            'proposeNewTags': <String>['serve-toss', 'footwork', 'extra-ignored'],
            'digestSummary': 'Practiced kick serve toss consistency.',
          },
          id: 11,
        );
        expect(_isToolError(fileResp.body), isFalse);
        final fileBody = _decodeToolPayload(fileResp.body);
        final overlay = fileBody['overlay']! as Map<String, Object?>;
        expect(overlay['folderId'], 'fld-tennis');
        // proposeNewTags is capped at 2 so 'extra-ignored' must not be added.
        final tags = (overlay['topicTags']! as List<Object?>).cast<String>();
        expect(tags, containsAll(<String>['tag-tennis', 'tag-k8s', 'tag-serve-toss', 'tag-footwork']));
        expect(tags, isNot(contains('tag-extra-ignored')));

        // 3. Query catalog.
        final catResp = await callTool(
          PdaTaxonomyMcpToolNames.catalog,
          const <String, Object?>{},
          id: 12,
        );
        expect(_isToolError(catResp.body), isFalse);
        final catBody = _decodeToolPayload(catResp.body);
        expect(catBody['ok'], isTrue);
        expect((catBody['folders']! as List<Object?>).length, 1);
        expect(catBody['pendingOutboxCount'], 2);

        // 4. Compact dryRun proposing synonym merge `k8s` -> `tag-kubernetes`.
        final dryRunResp = await callTool(
          PdaTaxonomyMcpToolNames.compact,
          const <String, Object?>{
            'mode': 'dryRun',
            'synonymMerges': <Map<String, Object?>>[
              <String, Object?>{
                'aliasNormalized': 'k8s',
                'canonicalTagId': 'tag-kubernetes',
                'reason': 'canonical_merge',
              },
            ],
          },
          id: 13,
        );
        expect(_isToolError(dryRunResp.body), isFalse);
        final dryRunBody = _decodeToolPayload(dryRunResp.body);
        expect(dryRunBody['mode'], 'dryRun');
        expect(
          ((dryRunBody['report']! as Map<String, Object?>)['synonymMerges']!
                  as List<Object?>)
              .length,
          1,
        );

        // 5. Compact apply with stale expectedRev returns compaction_stale.
        final staleResp = await callTool(
          PdaTaxonomyMcpToolNames.compact,
          const <String, Object?>{
            'mode': 'apply',
            'expectedRev': 99,
            'synonymMerges': <Map<String, Object?>>[
              <String, Object?>{
                'aliasNormalized': 'k8s',
                'canonicalTagId': 'tag-kubernetes',
              },
            ],
          },
          id: 14,
        );
        expect(_isToolError(staleResp.body), isTrue);
        expect(
          _decodeToolPayload(staleResp.body)['conflictCode'],
          'compaction_stale',
        );

        // 6. Compact apply with matching expectedRev=0 folds k8s -> tag-kubernetes.
        final applyResp = await callTool(
          PdaTaxonomyMcpToolNames.compact,
          const <String, Object?>{
            'mode': 'apply',
            'expectedRev': 0,
            'synonymMerges': <Map<String, Object?>>[
              <String, Object?>{
                'aliasNormalized': 'k8s',
                'canonicalTagId': 'tag-kubernetes',
              },
            ],
          },
          id: 15,
        );
        expect(_isToolError(applyResp.body), isFalse);
        final applyBody = _decodeToolPayload(applyResp.body);
        final compactPatchId = applyBody['patchId']! as String;

        // 7. list_sessions querying by alias "k8s" resolves transparently to tag-kubernetes.
        final listResp = await callTool(
          PdaTaxonomyMcpToolNames.listSessions,
          const <String, Object?>{'tag': 'k8s'},
          id: 16,
        );
        expect(_isToolError(listResp.body), isFalse);
        final listBody = _decodeToolPayload(listResp.body);
        expect(listBody['count'], 1);
        final listedSession =
            (listBody['sessions']! as List<Object?>).first!
                as Map<String, Object?>;
        expect(
          (listedSession['topicTags']! as List<Object?>).cast<String>(),
          contains('tag-kubernetes'),
        );

        // 8. Undo the compaction patch cleanly restores pre-compaction tag.
        final undoResp = await callTool(
          PdaTaxonomyMcpToolNames.compact,
          <String, Object?>{
            'mode': 'undo',
            'undoPatchId': compactPatchId,
          },
          id: 17,
        );
        expect(_isToolError(undoResp.body), isFalse);
        expect(
          knowledgeService.getOverlay(kLocalPhoneNodeId, 'local-s1')?.topicTags,
          contains('tag-k8s'),
        );
      },
    );

    test(
      'R4: rejects malformed non-string/non-bool MCP arguments with structured 400 errors instead of TypeError',
      () async {
        final badFileFolder = await callTool(
          PdaTaxonomyMcpToolNames.fileSession,
          const <String, Object?>{'sessionId': 'local-s1', 'folderId': 42},
          id: 30,
        );
        expect(_isToolError(badFileFolder.body), isTrue);
        expect(_decodeToolPayload(badFileFolder.body)['error'], contains('folderId'));

        final badFileDigest = await callTool(
          PdaTaxonomyMcpToolNames.fileSession,
          const <String, Object?>{'sessionId': 'local-s1', 'digestSummary': 99},
          id: 31,
        );
        expect(_isToolError(badFileDigest.body), isTrue);
        expect(_decodeToolPayload(badFileDigest.body)['error'], contains('digestSummary'));

        final badUpsertBool = await callTool(
          PdaTaxonomyMcpToolNames.upsertFolder,
          const <String, Object?>{'name': 'Work', 'autoFile': 'true'},
          id: 32,
        );
        expect(_isToolError(badUpsertBool.body), isTrue);
        expect(_decodeToolPayload(badUpsertBool.body)['error'], contains('autoFile'));

        final badListTag = await callTool(
          PdaTaxonomyMcpToolNames.listSessions,
          const <String, Object?>{'tag': 123},
          id: 33,
        );
        expect(_isToolError(badListTag.body), isTrue);
        expect(_decodeToolPayload(badListTag.body)['error'], contains('tag'));

        final badMerges = await callTool(
          PdaTaxonomyMcpToolNames.compact,
          const <String, Object?>{
            'mode': 'dryRun',
            'synonymMerges': <Map<String, Object?>>[
              <String, Object?>{'aliasNormalized': 7, 'canonicalTagId': 'tag-x'},
            ],
          },
          id: 34,
        );
        expect(_isToolError(badMerges.body), isTrue);
        expect(_decodeToolPayload(badMerges.body)['error'], contains('synonymMerges'));
      },
    );

    test(
      'enforces 24 active folder soft cap for agent calls and forwards explicit remote nodeId',
      () async {
        for (var i = 0; i < KnowledgeGuardrails.activeFolderSoftCap; i++) {
          final res = await knowledgeService.upsertFolder(
            folderId: 'fld-$i',
            name: 'Folder $i',
          );
          expect(res.ok, isTrue);
        }

        final capResp = await callTool(
          PdaTaxonomyMcpToolNames.upsertFolder,
          const <String, Object?>{'name': 'Folder Overflow'},
          id: 20,
        );
        expect(_isToolError(capResp.body), isTrue);
        expect(
          _decodeToolPayload(capResp.body)['conflictCode'],
          'active_folder_cap_reached',
        );

        // Explicit remote nodeId forwards to Relay Hub `node.mcp.call`.
        delegate.remoteMcpHandler = (nodeId, toolName, args, callerSid) async =>
            const PdaMcpToolResult.ok(<String, Object?>{
              'ok': true,
              'rev': 42,
              'folders': <Object?>[],
            });
        final remoteResp = await callTool(
          PdaTaxonomyMcpToolNames.catalog,
          const <String, Object?>{'nodeId': 'node-desktop-1'},
          id: 21,
        );
        expect(_isToolError(remoteResp.body), isFalse);
        expect(_decodeToolPayload(remoteResp.body)['rev'], 42);
        expect(delegate.forwardedRemoteCalls.single.nodeId, 'node-desktop-1');
        expect(
          delegate.forwardedRemoteCalls.single.toolName,
          PdaTaxonomyMcpToolNames.catalog,
        );
      },
    );
  });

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
