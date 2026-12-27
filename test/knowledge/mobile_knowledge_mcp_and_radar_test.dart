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
        final createFolderResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 10,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.upsertFolder,
              'arguments': <String, Object?>{
                'folderId': 'fld-tennis',
                'name': 'Tennis',
                'scope': 'personalMesh',
                'retention': 'active',
                'radarEligible': true,
                'anchorTags': <String>['tennis'],
              },
            },
          },
        );
        expect(_isToolError(createFolderResp.body), isFalse);
        final createBody = _decodeToolPayload(createFolderResp.body);
        expect(createBody['ok'], isTrue);
        expect((createBody['folder']! as Map<String, Object?>)['id'], 'fld-tennis');

        // 2. File a session into fld-tennis with digest and tags.
        final fileResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 11,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.fileSession,
              'arguments': <String, Object?>{
                'sessionId': 'local-s1',
                'folderId': 'fld-tennis',
                'tags': <String>['tennis', 'k8s'],
                'proposeNewTags': <String>['serve-toss', 'footwork', 'extra-ignored'],
                'digestSummary': 'Practiced kick serve toss consistency.',
              },
            },
          },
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
        final catResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 12,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.catalog,
              'arguments': <String, Object?>{},
            },
          },
        );
        expect(_isToolError(catResp.body), isFalse);
        final catBody = _decodeToolPayload(catResp.body);
        expect(catBody['ok'], isTrue);
        expect((catBody['folders']! as List<Object?>).length, 1);
        expect(catBody['pendingOutboxCount'], 2);

        // 4. Compact dryRun proposing synonym merge `k8s` -> `tag-kubernetes`.
        final dryRunResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 13,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.compact,
              'arguments': <String, Object?>{
                'mode': 'dryRun',
                'synonymMerges': <Map<String, Object?>>[
                  <String, Object?>{
                    'aliasNormalized': 'k8s',
                    'canonicalTagId': 'tag-kubernetes',
                    'reason': 'canonical_merge',
                  },
                ],
              },
            },
          },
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
        final staleResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 14,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.compact,
              'arguments': <String, Object?>{
                'mode': 'apply',
                'expectedRev': 99,
                'synonymMerges': <Map<String, Object?>>[
                  <String, Object?>{
                    'aliasNormalized': 'k8s',
                    'canonicalTagId': 'tag-kubernetes',
                  },
                ],
              },
            },
          },
        );
        expect(_isToolError(staleResp.body), isTrue);
        expect(
          _decodeToolPayload(staleResp.body)['conflictCode'],
          'compaction_stale',
        );

        // 6. Compact apply with matching expectedRev=0 folds k8s -> tag-kubernetes.
        final applyResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 15,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.compact,
              'arguments': <String, Object?>{
                'mode': 'apply',
                'expectedRev': 0,
                'synonymMerges': <Map<String, Object?>>[
                  <String, Object?>{
                    'aliasNormalized': 'k8s',
                    'canonicalTagId': 'tag-kubernetes',
                  },
                ],
              },
            },
          },
        );
        expect(_isToolError(applyResp.body), isFalse);
        final applyBody = _decodeToolPayload(applyResp.body);
        final compactPatchId = applyBody['patchId']! as String;

        // 7. list_sessions querying by alias "k8s" resolves transparently to tag-kubernetes.
        final listResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 16,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.listSessions,
              'arguments': <String, Object?>{'tag': 'k8s'},
            },
          },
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
        final undoResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: <String, Object?>{
            'jsonrpc': '2.0',
            'id': 17,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.compact,
              'arguments': <String, Object?>{
                'mode': 'undo',
                'undoPatchId': compactPatchId,
              },
            },
          },
        );
        expect(_isToolError(undoResp.body), isFalse);
        expect(
          knowledgeService.getOverlay(kLocalPhoneNodeId, 'local-s1')?.topicTags,
          contains('tag-k8s'),
        );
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

        final capResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 20,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.upsertFolder,
              'arguments': <String, Object?>{'name': 'Folder Overflow'},
            },
          },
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
        final remoteResp = await _postJson(
          mcpUri,
          authHeader: authHeader,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 21,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': PdaTaxonomyMcpToolNames.catalog,
              'arguments': <String, Object?>{'nodeId': 'node-desktop-1'},
            },
          },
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
  });
}
