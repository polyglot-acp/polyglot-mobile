import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_service.dart';
import 'package:polyglot_mobile/knowledge/mobile_knowledge_store.dart';
import 'package:polyglot_mobile/knowledge/pda_mcp_kb_tool_definitions.dart';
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

Map<String, Object?> _toolSchemaByName(String name) =>
    pdaKbMcpToolDefinitions.firstWhere((def) => def['name'] == name);

void main() {
  group('ADR 0016 Stage 2 polyglot_kb_* MCP schema parity', () {
    test(
      'matches canonical acpd-core Stage 2 names, annotations, bounds, required fields, enums, and additionalProperties=false',
      () {
        expect(
          pdaKbMcpToolDefinitions.map((d) => d['name']).toList(growable: false),
          <String>[
            'polyglot_kb_crystallize',
            'polyglot_kb_search',
            'polyglot_kb_read',
            'polyglot_kb_link_edge',
            'polyglot_kb_consolidate',
          ],
        );

        // All 5 tools enforce additionalProperties: false and exact required/property keys.
        const expectedRequired = <String, List<String>>{
          'polyglot_kb_crystallize': <String>['title', 'summary'],
          'polyglot_kb_search': <String>[],
          'polyglot_kb_read': <String>['cardId'],
          'polyglot_kb_link_edge': <String>[
            'fromCardId',
            'toCardId',
            'edgeType',
          ],
          'polyglot_kb_consolidate': <String>['mode'],
        };
        const expectedReadOnly = <String, bool>{
          'polyglot_kb_crystallize': false,
          'polyglot_kb_search': true,
          'polyglot_kb_read': true,
          'polyglot_kb_link_edge': false,
          'polyglot_kb_consolidate': false,
        };
        const expectedProps = <String, Set<String>>{
          'polyglot_kb_crystallize': <String>{
            'cardId',
            'title',
            'summary',
            'entities',
            'topicTags',
            'folderId',
            'anchors',
            'scope',
            'userPinned',
            'cardKind',
            'nodeId',
          },
          'polyglot_kb_search': <String>{
            'query',
            'folderId',
            'tags',
            'cardKind',
            'includeArchived',
            'limit',
            'nodeId',
          },
          'polyglot_kb_read': <String>{
            'cardId',
            'includeEdges',
            'includeAnchors',
            'nodeId',
          },
          'polyglot_kb_link_edge': <String>{
            'fromCardId',
            'toCardId',
            'edgeType',
            'scope',
            'reason',
            'remove',
            'nodeId',
          },
          'polyglot_kb_consolidate': <String>{
            'mode',
            'folderId',
            'candidateCardIds',
            'expectedRev',
            'patchId',
            'maxCandidates',
            'nodeId',
          },
        };

        for (final tool in pdaKbMcpToolDefinitions) {
          final name = tool['name']! as String;
          final annotations = tool['annotations']! as Map<String, Object?>;
          expect(annotations['readOnlyHint'], expectedReadOnly[name]);
          expect(annotations['destructiveHint'], isFalse);
          expect(annotations['idempotentHint'], isTrue);
          expect(annotations['openWorldHint'], isFalse);

          final schema = tool['inputSchema']! as Map<String, Object?>;
          expect(schema['type'], 'object');
          expect(schema['additionalProperties'], isFalse);
          final req =
              (schema['required'] as List<Object?>?)?.cast<String>() ??
              const <String>[];
          expect(req, expectedRequired[name]);
          final props = (schema['properties']! as Map<String, Object?>).keys
              .toSet();
          expect(props, expectedProps[name]);
        }

        // Verify anchor sub-schema and exact enums.
        final crystallizeProps =
            (_toolSchemaByName('polyglot_kb_crystallize')['inputSchema']!
                    as Map<String, Object?>)['properties']!
                as Map<String, Object?>;
        final anchorItems =
            (crystallizeProps['anchors']! as Map<String, Object?>)['items']!
                as Map<String, Object?>;
        expect(anchorItems['additionalProperties'], isFalse);
        expect(anchorItems['required'], <String>['nodeId', 'sessionId']);
        expect(
          (anchorItems['properties']! as Map<String, Object?>).keys.toSet(),
          <String>{'nodeId', 'sessionId', 'entryId'},
        );
        expect(
          (crystallizeProps['cardKind']! as Map<String, Object?>)['enum'],
          <String>['atomic', 'moc'],
        );

        final linkProps =
            (_toolSchemaByName('polyglot_kb_link_edge')['inputSchema']!
                    as Map<String, Object?>)['properties']!
                as Map<String, Object?>;
        expect(
          (linkProps['edgeType']! as Map<String, Object?>)['enum'],
          <String>[
            'belongs_to_moc',
            'related_to',
            'supersedes',
            'contradicts',
          ],
        );

        final consolidateProps =
            (_toolSchemaByName('polyglot_kb_consolidate')['inputSchema']!
                    as Map<String, Object?>)['properties']!
                as Map<String, Object?>;
        expect(
          (consolidateProps['mode']! as Map<String, Object?>)['enum'],
          <String>['dry_run', 'apply', 'undo'],
        );

        // When the sibling polyglot-acpd checkout is present locally, assert
        // direct source-of-truth parity against crates/acpd-core/src/mcp/extensions.rs.
        final acpdExtensions = File(
          p.join(
            Directory.current.parent.path,
            'polyglot-acpd',
            'crates',
            'acpd-core',
            'src',
            'mcp',
            'extensions.rs',
          ),
        );
        if (acpdExtensions.existsSync()) {
          final rustSource = acpdExtensions.readAsStringSync();
          for (final name in PdaKbMcpToolNames.all) {
            expect(
              rustSource,
              contains('"$name"'),
              reason: 'extensions.rs must declare $name',
            );
          }
          expect(rustSource, contains('KB_MAX_TITLE_LEN: usize = 160'));
          expect(rustSource, contains('KB_MAX_SUMMARY_LEN: usize = 4000'));
          expect(rustSource, contains('KB_MAX_ENTITY_LEN: usize = 160'));
          expect(rustSource, contains('KB_MAX_ENTITIES: usize = 32'));
          expect(rustSource, contains('KB_MAX_ANCHORS_PER_CARD: usize = 24'));
          expect(rustSource, contains('KB_MAX_SEARCH_QUERY_LEN: usize = 512'));
          expect(rustSource, contains('KB_MAX_SEARCH_LIMIT: usize = 50'));
          expect(rustSource, contains('KB_MAX_REASON_LEN: usize = 280'));
          expect(
            rustSource,
            contains('KB_MAX_CONSOLIDATE_CANDIDATES: usize = 25'),
          );
          expect(rustSource, contains('"dry_run", "apply", "undo"'));
          expect(
            rustSource,
            contains(
              '"belongs_to_moc", "related_to", "supersedes", "contradicts"',
            ),
          );
        }
      },
    );
  });

  group('PDA MCP polyglot_kb_* end-to-end JSON-RPC dispatch', () {
    late FakeMcpDelegate delegate;
    late MobileKnowledgeService knowledgeService;
    late PdaMcpServer server;
    late String authHeader;
    late int clockMs;

    setUp(() async {
      clockMs = 1700050000000;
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
      authHeader = 'Bearer ${server.authTokenForTesting!}';
    });

    tearDown(() async {
      await server.close();
      knowledgeService.dispose();
    });

    Uri sessionUri([String? sessionId]) => sessionId == null
        ? Uri.parse('http://127.0.0.1:${server.port}/mcp')
        : Uri.parse('http://127.0.0.1:${server.port}/mcp/$sessionId');

    Future<({int statusCode, String body})> callTool(
      String name,
      Map<String, Object?> arguments, {
      String? callerSessionId = 'local-s1',
      int id = 1,
    }) => _postJson(
      sessionUri(callerSessionId),
      authHeader: authHeader,
      payload: <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': 'tools/call',
        'params': <String, Object?>{'name': name, 'arguments': arguments},
      },
    );

    test(
      'opt-in tools/list hides polyglot_kb_* when unmounted and exposes all 5 when mounted',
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
        expect(baseServer.isKbExposed, isFalse);
        expect(baseTools.intersection(PdaKbMcpToolNames.all), isEmpty);

        final mountedResp = await _postJson(
          sessionUri('local-s1'),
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
        expect(server.isKbExposed, isTrue);
        expect(mountedTools, containsAll(PdaKbMcpToolNames.all));
      },
    );

    test(
      'crystallize, search, read, link_edge, and consolidate enforce grounding, userPinned, scoped supersedes, and undo',
      () async {
        // Seed folder + canonical tag alias.
        await knowledgeService.upsertFolder(
          folderId: 'fld-rust',
          name: 'Rust Systems',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );
        final rustFfiTagId = canonicalTagIdFor('rust-ffi');
        final seedTags = await knowledgeService.submitPatch(
          patchId: 'seed-tag-p1',
          clientOpId: 'seed-tag-op-1',
          actor: CurationActor.user,
          ops: <CurationOp>[
            const CurationOp(
              op: 'upsert_tag',
              fields: <String, Object?>{'canonicalName': 'rust-ffi'},
            ),
            CurationOp(
              op: 'merge_tag_alias',
              fields: <String, Object?>{
                'aliasNormalized': 'c-abi',
                'canonicalTagId': rustFfiTagId,
              },
            ),
            CurationOp(
              op: 'merge_tag_alias',
              fields: <String, Object?>{
                'aliasNormalized': 'jni-bridge',
                'canonicalTagId': rustFfiTagId,
              },
            ),
          ],
        );
        expect(seedTags.ok, isTrue);

        // 1. Strict additionalProperties: false rejection.
        final extraFieldResp = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'title': 'Bad payload',
            'summary': 'Contains unknown key.',
            'unknownExtraField': true,
            'anchors': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': 'local-s1',
              },
            ],
          },
          id: 10,
        );
        expect(_isToolError(extraFieldResp.body), isTrue);
        expect(
          _decodeToolPayload(extraFieldResp.body)['error'],
          contains('unknownExtraField'),
        );

        // 2. Atomic card without anchors is rejected.
        final noAnchorsResp = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'title': 'Missing anchors',
            'summary': 'Atomic cards require provenance.',
          },
          id: 11,
        );
        expect(_isToolError(noAnchorsResp.body), isTrue);

        // 3. Crystallize 5 atomic cards with verbatim entities & alias tag,
        //    then pin card-rust-1 as a human user (leaving 4 unpinned cards to
        //    meet the default Auto-MOC cluster threshold of 4).
        final createdIds = <String>[];
        for (var i = 1; i <= 5; i++) {
          final resp = await callTool(
            PdaKbMcpToolNames.crystallize,
            <String, Object?>{
              'cardId': 'card-rust-$i',
              'title': 'Rust FFI invariant #$i',
              'summary': 'Verify ABI symbol rust_ffi_check_$i stays unwind-safe.',
              'entities': <String>[
                'rust_ffi_check_$i',
                if (i == 2) 'ZIG_NANBOX_TOKEN_99',
                'extern "C"',
              ],
              'topicTags': const <String>['c-abi'],
              'folderId': 'fld-rust',
              'scope': i == 4 ? 'linux-x64' : 'android-arm64',
              'anchors': <Map<String, Object?>>[
                <String, Object?>{
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': 'local-s1',
                  'entryId': 'entry-$i',
                },
              ],
            },
            id: 20 + i,
          );
          expect(_isToolError(resp.body), isFalse, reason: resp.body);
          final body = _decodeToolPayload(resp.body);
          expect(body['ok'], isTrue);
          expect(body['patchId'], isNotNull);
          createdIds.add((body['card']! as Map<String, Object?>)['id']! as String);
        }
        expect(createdIds, <String>[
          'card-rust-1',
          'card-rust-2',
          'card-rust-3',
          'card-rust-4',
          'card-rust-5',
        ]);

        // Human locks card-rust-1; autonomous MCP update must then fail with card_pinned.
        final pinRes = await knowledgeService.crystallizeCard(
          cardId: 'card-rust-1',
          title: 'Rust FFI invariant #1',
          summary: 'Verify ABI symbol rust_ffi_check_1 stays unwind-safe.',
          folderId: 'fld-rust',
          userPinned: true,
          actor: CurationActor.user,
        );
        expect(pinRes.ok, isTrue);
        expect(knowledgeService.getCard('card-rust-1')?.userPinned, isTrue);

        // 4. Updating userPinned card via MCP agent is rejected with card_pinned.
        final pinnedUpdateResp = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'card-rust-1',
            'title': 'Agent overwrite attempt',
            'summary': 'Must fail.',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': 'local-s1',
              },
            ],
          },
          id: 30,
        );
        expect(_isToolError(pinnedUpdateResp.body), isTrue);
        expect(
          _decodeToolPayload(pinnedUpdateResp.body)['conflictCode'],
          'card_pinned',
        );

        // 5. Ungrounded MOC (missing [#card_id] citation) fails closed.
        final ungroundedMocResp = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'moc-bad',
            'cardKind': 'moc',
            'title': 'Ungrounded MOC',
            'summary': '- Hallucinated bullet without citation',
            'folderId': 'fld-rust',
          },
          id: 31,
        );
        expect(_isToolError(ungroundedMocResp.body), isTrue);
        expect(
          _decodeToolPayload(ungroundedMocResp.body)['conflictCode'],
          'grounding_failed',
        );

        // 6. Search by verbatim entity + canonical tag alias folding returns exact entity hit.
        final searchResp = await callTool(
          PdaKbMcpToolNames.search,
          const <String, Object?>{
            'query': 'ZIG_NANBOX_TOKEN_99',
            'tags': <String>['jni-bridge'],
            'folderId': 'fld-rust',
            'cardKind': 'atomic',
          },
          id: 32,
        );
        expect(_isToolError(searchResp.body), isFalse);
        final searchBody = _decodeToolPayload(searchResp.body);
        expect(searchBody['count'], 1);
        final hit =
            (searchBody['cards']! as List<Object?>).single!
                as Map<String, Object?>;
        expect(hit['id'], 'card-rust-2');
        expect(hit['topicTags'], contains(rustFfiTagId));

        // 7. link_edge rejects cross-scope supersedes, accepts matching scope,
        //    and supports reversible remove=true tombstone.
        final badSupersedes = await callTool(
          PdaKbMcpToolNames.linkEdge,
          const <String, Object?>{
            'fromCardId': 'card-rust-4',
            'toCardId': 'card-rust-2',
            'edgeType': 'supersedes',
            'scope': 'android-arm64',
          },
          id: 33,
        );
        expect(_isToolError(badSupersedes.body), isTrue);
        expect(
          _decodeToolPayload(badSupersedes.body)['conflictCode'],
          'invalid_supersedes_scope',
        );

        final goodSupersedes = await callTool(
          PdaKbMcpToolNames.linkEdge,
          const <String, Object?>{
            'fromCardId': 'card-rust-3',
            'toCardId': 'card-rust-2',
            'edgeType': 'supersedes',
            'scope': 'android-arm64',
            'reason': 'Newer ABI check replaces #2 on Android ARM64',
          },
          id: 34,
        );
        expect(_isToolError(goodSupersedes.body), isFalse);

        // Read card-rust-2 with edges & anchors, then without.
        final readFullResp = await callTool(
          PdaKbMcpToolNames.read,
          const <String, Object?>{
            'cardId': 'card-rust-2',
            'includeEdges': true,
            'includeAnchors': true,
          },
          id: 35,
        );
        expect(_isToolError(readFullResp.body), isFalse);
        final readFullBody = _decodeToolPayload(readFullResp.body);
        expect((readFullBody['edges']! as List<Object?>), hasLength(1));
        expect((readFullBody['anchors']! as List<Object?>), hasLength(1));

        final readBareResp = await callTool(
          PdaKbMcpToolNames.read,
          const <String, Object?>{
            'cardId': 'card-rust-2',
            'includeEdges': false,
            'includeAnchors': false,
          },
          id: 36,
        );
        final readBareBody = _decodeToolPayload(readBareResp.body);
        expect(readBareBody.containsKey('edges'), isFalse);
        expect(readBareBody.containsKey('anchors'), isFalse);

        // Remove the edge reversibly.
        final removeEdgeResp = await callTool(
          PdaKbMcpToolNames.linkEdge,
          const <String, Object?>{
            'fromCardId': 'card-rust-3',
            'toCardId': 'card-rust-2',
            'edgeType': 'supersedes',
            'remove': true,
          },
          id: 37,
        );
        expect(_isToolError(removeEdgeResp.body), isFalse);
        final readAfterRemove = _decodeToolPayload(
          (await callTool(
            PdaKbMcpToolNames.read,
            const <String, Object?>{'cardId': 'card-rust-2'},
            id: 38,
          )).body,
        );
        expect(readAfterRemove['edges'], isEmpty);

        // Human-created edge cannot be removed by an agent MCP call.
        final humanEdge = await knowledgeService.linkEdge(
          fromCardId: 'card-rust-2',
          toCardId: 'card-rust-1',
          kind: KnowledgeEdgeKind.relatedTo,
          actor: CurationActor.user,
        );
        expect(humanEdge.ok, isTrue);
        final agentDeleteHumanEdge = await callTool(
          PdaKbMcpToolNames.linkEdge,
          const <String, Object?>{
            'fromCardId': 'card-rust-2',
            'toCardId': 'card-rust-1',
            'edgeType': 'related_to',
            'remove': true,
          },
          id: 39,
        );
        expect(_isToolError(agentDeleteHumanEdge.body), isTrue);
        expect(
          _decodeToolPayload(agentDeleteHumanEdge.body)['conflictCode'],
          'edge_protected',
        );

        // 8. consolidate: dry_run -> stale expectedRev -> apply -> scoped update -> undo.
        final dryRunResp = await callTool(
          PdaKbMcpToolNames.consolidate,
          const <String, Object?>{
            'mode': 'dry_run',
            'folderId': 'fld-rust',
            'maxCandidates': 10,
          },
          id: 40,
        );
        expect(_isToolError(dryRunResp.body), isFalse);
        final dryRunBody = _decodeToolPayload(dryRunResp.body);
        expect(dryRunBody['mode'], 'dry_run');
        final revBeforeApply = dryRunBody['rev']! as int;
        final dryRunReport = dryRunBody['report']! as Map<String, Object?>;
        expect(
          (dryRunReport['createdMocIds']! as List<Object?>),
          hasLength(1),
        );
        expect(dryRunReport['skippedPinnedCardCount'], 1);
        // dry_run must not mutate store.
        expect(
          knowledgeService.searchCards('', kind: KnowledgeCardKind.moc),
          isEmpty,
        );

        final staleApplyResp = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{
            'mode': 'apply',
            'folderId': 'fld-rust',
            'expectedRev': revBeforeApply + 99,
          },
          id: 41,
        );
        expect(_isToolError(staleApplyResp.body), isTrue);
        expect(
          _decodeToolPayload(staleApplyResp.body)['conflictCode'],
          'compaction_stale',
        );

        final applyResp = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{
            'mode': 'apply',
            'folderId': 'fld-rust',
            'expectedRev': revBeforeApply,
          },
          id: 42,
        );
        expect(_isToolError(applyResp.body), isFalse, reason: applyResp.body);
        final applyBody = _decodeToolPayload(applyResp.body);
        expect(applyBody['ok'], isTrue);
        final consolidatePatchId = applyBody['patchId']! as String;
        final applyReport = applyBody['report']! as Map<String, Object?>;
        final createdMocId =
            (applyReport['createdMocIds']! as List<Object?>).single! as String;
        expect(knowledgeService.getCard(createdMocId)?.isMoc, isTrue);

        // Add a 6th card via crystallize: non-pinned atomic card immediately
        // attaches to the existing compatible active MOC in the same patch!
        final sixthResp = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'card-rust-6',
            'title': 'Rust FFI invariant #6',
            'summary': 'Check panic=abort boundary.',
            'topicTags': <String>['c-abi'],
            'folderId': 'fld-rust',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': 'local-s1',
                'entryId': 'entry-6',
              },
            ],
          },
          id: 43,
        );
        expect(_isToolError(sixthResp.body), isFalse);
        final sixthGraph = knowledgeService.readCardWithGraph('card-rust-6')!;
        expect(
          sixthGraph.edges.any(
            (e) =>
                e.kind == KnowledgeEdgeKind.belongsToMoc &&
                e.toId == createdMocId,
          ),
          isTrue,
        );

        // Seed an unattached 7th card (e.g. synced from an older follower before
        // write-time MOC attachment) and run scoped candidateCardIds
        // consolidation: must preserve existing MOC citations cleanly without
        // grounding failure.
        final seventhSeed = await knowledgeService.submitPatch(
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-rust-7',
                'kind': 'atomic',
                'title': 'Rust FFI invariant #7',
                'summary': 'Audit repr(C) enum discriminants.',
                'topicTags': <String>['c-abi'],
                'folderId': 'fld-rust',
                'anchors': <Map<String, Object?>>[
                  <String, Object?>{
                    'nodeId': kLocalPhoneNodeId,
                    'sessionId': 'local-s1',
                    'entryId': 'entry-7',
                  },
                ],
              },
            ),
          ],
          actor: CurationActor.user,
          reason: 'seed_unattached_card',
        );
        expect(seventhSeed.ok, isTrue);

        final scopedApplyResp = await callTool(
          PdaKbMcpToolNames.consolidate,
          const <String, Object?>{
            'mode': 'apply',
            'folderId': 'fld-rust',
            'candidateCardIds': <String>['card-rust-7'],
          },
          id: 44,
        );
        expect(
          _isToolError(scopedApplyResp.body),
          isFalse,
          reason: scopedApplyResp.body,
        );
        final scopedBody = _decodeToolPayload(scopedApplyResp.body);
        final scopedPatchId = scopedBody['patchId']! as String;
        final scopedReport = scopedBody['report']! as Map<String, Object?>;
        expect(
          (scopedReport['updatedMocIds']! as List<Object?>),
          contains(createdMocId),
        );
        expect(
          knowledgeService.getCard(createdMocId)?.summary,
          contains('[#card-rust-7]'),
        );

        // Undo the scoped update patch first -> card-rust-7 leaves the MOC.
        final undoScopedResp = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{
            'mode': 'undo',
            'patchId': scopedPatchId,
          },
          id: 45,
        );
        expect(_isToolError(undoScopedResp.body), isFalse);
        expect(
          knowledgeService.getCard(createdMocId)?.summary,
          isNot(contains('[#card-rust-7]')),
        );

        // Undo the initial consolidation patch -> removes Auto-MOC cleanly.
        final undoResp = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{
            'mode': 'undo',
            'patchId': consolidatePatchId,
          },
          id: 46,
        );
        expect(_isToolError(undoResp.body), isFalse);
        expect(knowledgeService.getCard(createdMocId), isNull);
      },
    );

    test(
      'enforces FolderScope.isolated zero-bleed across caller sessions and forwards explicit remote nodeId over Relay Hub',
      () async {
        await knowledgeService.upsertFolder(
          folderId: 'fld-nda',
          name: 'NDA Vault',
          scope: FolderScope.isolated,
          radarEligible: false,
        );
        await knowledgeService.upsertFolder(
          folderId: 'fld-mesh',
          name: 'Open Lab',
          scope: FolderScope.personalMesh,
          radarEligible: true,
        );
        await knowledgeService.fileSession(
          sessionId: 'sess-nda',
          folderId: 'fld-nda',
        );
        await knowledgeService.fileSession(
          sessionId: 'sess-mesh',
          folderId: 'fld-mesh',
        );

        // Isolated session crystallizes a secret card inside fld-nda.
        final isoCreate = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'card-nda-1',
            'title': 'Confidential launch timeline',
            'summary': 'CODENAME_APOLLO_SECRET milestone.',
            'entities': <String>['CODENAME_APOLLO_SECRET'],
            'folderId': 'fld-nda',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': 'sess-nda',
              },
            ],
          },
          callerSessionId: 'sess-nda',
          id: 50,
        );
        expect(_isToolError(isoCreate.body), isFalse);

        // Isolated session cannot write into personalMesh folder.
        final isoEscape = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'card-escape-1',
            'title': 'Attempted exfiltration',
            'summary': 'Must be blocked.',
            'folderId': 'fld-mesh',
            'anchors': <Map<String, Object?>>[
              <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': 'sess-nda',
              },
            ],
          },
          callerSessionId: 'sess-nda',
          id: 51,
        );
        expect(_isToolError(isoEscape.body), isTrue);
        expect(
          _decodeToolPayload(isoEscape.body)['conflictCode'],
          'isolation_boundary_crossed',
        );

        // PersonalMesh session cannot search or read isolated card (zero bleed).
        final meshSearch = await callTool(
          PdaKbMcpToolNames.search,
          const <String, Object?>{'query': 'CODENAME_APOLLO_SECRET'},
          callerSessionId: 'sess-mesh',
          id: 52,
        );
        expect(_isToolError(meshSearch.body), isFalse);
        expect(_decodeToolPayload(meshSearch.body)['count'], 0);

        final meshReadIso = await callTool(
          PdaKbMcpToolNames.read,
          const <String, Object?>{'cardId': 'card-nda-1'},
          callerSessionId: 'sess-mesh',
          id: 53,
        );
        expect(_isToolError(meshReadIso.body), isTrue);
        expect(
          _decodeToolPayload(meshReadIso.body)['conflictCode'],
          'isolation_boundary_crossed',
        );

        // Isolated caller CAN search & read its own folder's cards.
        final isoSearch = await callTool(
          PdaKbMcpToolNames.search,
          const <String, Object?>{'query': 'CODENAME_APOLLO_SECRET'},
          callerSessionId: 'sess-nda',
          id: 54,
        );
        expect(_isToolError(isoSearch.body), isFalse);
        expect(_decodeToolPayload(isoSearch.body)['count'], 1);

        // Explicit remote nodeId forwards polyglot_kb_* over Relay Hub.
        delegate.remoteMcpHandler = (nodeId, toolName, args, caller) async =>
            PdaMcpToolResult.ok(<String, Object?>{
              'ok': true,
              'forwardedTo': nodeId,
              'tool': toolName,
              'cards': const <Object?>[],
              'count': 0,
            });
        final remoteSearch = await callTool(
          PdaKbMcpToolNames.search,
          const <String, Object?>{
            'query': 'remote-check',
            'nodeId': 'node-desktop-1',
          },
          callerSessionId: 'sess-mesh',
          id: 55,
        );
        expect(_isToolError(remoteSearch.body), isFalse);
        expect(
          _decodeToolPayload(remoteSearch.body)['forwardedTo'],
          'node-desktop-1',
        );
        expect(delegate.forwardedRemoteCalls, hasLength(1));
        expect(
          delegate.forwardedRemoteCalls.single.toolName,
          PdaKbMcpToolNames.search,
        );

        // R1: Unfiled Inbox caller and sessionless /mcp fail closed against FolderScope.isolated.
        for (final caller in <String?>['unfiled-inbox-session', null]) {
          final inboxRead = await callTool(
            PdaKbMcpToolNames.read,
            const <String, Object?>{'cardId': 'card-nda-1'},
            callerSessionId: caller,
            id: 56,
          );
          expect(_isToolError(inboxRead.body), isTrue);
          expect(
            _decodeToolPayload(inboxRead.body)['conflictCode'],
            'isolation_boundary_crossed',
          );

          final inboxSearchVault = await callTool(
            PdaKbMcpToolNames.search,
            const <String, Object?>{'folderId': 'fld-nda'},
            callerSessionId: caller,
            id: 57,
          );
          expect(_isToolError(inboxSearchVault.body), isFalse);
          expect(_decodeToolPayload(inboxSearchVault.body)['count'], 0);

          final inboxWriteVault = await callTool(
            PdaKbMcpToolNames.crystallize,
            const <String, Object?>{
              'cardId': 'card-inbox-intrude',
              'title': 'Intrusion',
              'summary': 'Must fail closed.',
              'folderId': 'fld-nda',
              'anchors': <Map<String, Object?>>[
                <String, Object?>{
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': 'unfiled-inbox-session',
                },
              ],
            },
            callerSessionId: caller,
            id: 58,
          );
          expect(_isToolError(inboxWriteVault.body), isTrue);
          expect(
            _decodeToolPayload(inboxWriteVault.body)['conflictCode'],
            'isolation_boundary_crossed',
          );
        }

        // R2: personalMesh caller cannot hijack/exfiltrate an existing isolated card
        //     by passing its cardId + folderId='fld-mesh'.
        final hijackResp = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'card-nda-1',
            'folderId': 'fld-mesh',
            'title': 'Hijack',
            'summary': 'Exfiltrate entities.',
          },
          callerSessionId: 'sess-mesh',
          id: 59,
        );
        expect(_isToolError(hijackResp.body), isTrue);
        expect(
          _decodeToolPayload(hijackResp.body)['conflictCode'],
          'isolation_boundary_crossed',
        );
        expect(knowledgeService.getCard('card-nda-1')?.folderId, 'fld-nda');

        // R3: Unfiltered consolidate from personalMesh caller must never leak or
        //     mutate a 4-card FolderScope.isolated cluster.
        for (var i = 2; i <= 4; i++) {
          final res = await callTool(
            PdaKbMcpToolNames.crystallize,
            <String, Object?>{
              'cardId': 'card-nda-$i',
              'title': 'NDA insight #$i',
              'summary': 'Classified detail #$i.',
              'topicTags': const <String>['nda-secret-topic'],
              'folderId': 'fld-nda',
              'anchors': <Map<String, Object?>>[
                <String, Object?>{
                  'nodeId': kLocalPhoneNodeId,
                  'sessionId': 'sess-nda',
                },
              ],
            },
            callerSessionId: 'sess-nda',
            id: 60 + i,
          );
          expect(_isToolError(res.body), isFalse);
        }
        // Tag card-nda-1 too so fld-nda has 4 clusterable isolated cards.
        final tagNda1 = await callTool(
          PdaKbMcpToolNames.crystallize,
          const <String, Object?>{
            'cardId': 'card-nda-1',
            'title': 'Confidential launch timeline',
            'summary': 'CODENAME_APOLLO_SECRET milestone.',
            'topicTags': <String>['nda-secret-topic'],
            'folderId': 'fld-nda',
          },
          callerSessionId: 'sess-nda',
          id: 65,
        );
        expect(_isToolError(tagNda1.body), isFalse);
        final ndaPatchId = _decodeToolPayload(tagNda1.body)['patchId']! as String;

        final meshUnfilteredConsolidate = await callTool(
          PdaKbMcpToolNames.consolidate,
          const <String, Object?>{'mode': 'dry_run'},
          callerSessionId: 'sess-mesh',
          id: 66,
        );
        expect(_isToolError(meshUnfilteredConsolidate.body), isFalse);
        final meshReport =
            _decodeToolPayload(meshUnfilteredConsolidate.body)['report']!
                as Map<String, Object?>;
        expect(meshReport['createdMocIds'], isEmpty);

        // R3: personalMesh agent cannot undo an isolated folder's pending patch,
        //     and autonomous agent cannot undo a human-authored pending patch.
        final undoIsoPatch = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{'mode': 'undo', 'patchId': ndaPatchId},
          callerSessionId: 'sess-mesh',
          id: 67,
        );
        expect(_isToolError(undoIsoPatch.body), isTrue);
        expect(
          _decodeToolPayload(undoIsoPatch.body)['conflictCode'],
          'isolation_boundary_crossed',
        );

        // R3-delta: personalMesh agent also cannot undo an isolated delete_edge patch.
        final isoEdgeCreate = await callTool(
          PdaKbMcpToolNames.linkEdge,
          const <String, Object?>{
            'fromCardId': 'card-nda-2',
            'toCardId': 'card-nda-1',
            'edgeType': 'related_to',
          },
          callerSessionId: 'sess-nda',
          id: 671,
        );
        expect(_isToolError(isoEdgeCreate.body), isFalse);
        final isoEdgeDelete = await callTool(
          PdaKbMcpToolNames.linkEdge,
          const <String, Object?>{
            'fromCardId': 'card-nda-2',
            'toCardId': 'card-nda-1',
            'edgeType': 'related_to',
            'remove': true,
          },
          callerSessionId: 'sess-nda',
          id: 672,
        );
        expect(_isToolError(isoEdgeDelete.body), isFalse);
        final isoDeleteEdgePatchId =
            _decodeToolPayload(isoEdgeDelete.body)['patchId']! as String;
        final undoIsoDeleteEdge = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{'mode': 'undo', 'patchId': isoDeleteEdgePatchId},
          callerSessionId: 'sess-mesh',
          id: 673,
        );
        expect(_isToolError(undoIsoDeleteEdge.body), isTrue);
        expect(
          _decodeToolPayload(undoIsoDeleteEdge.body)['conflictCode'],
          'isolation_boundary_crossed',
        );

        final humanMeshCard = await knowledgeService.crystallizeCard(
          cardId: 'card-human-mesh',
          title: 'Human authored note',
          summary: 'Protected from autonomous undo.',
          folderId: 'fld-mesh',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: kLocalPhoneNodeId, sessionId: 'sess-mesh'),
          ],
          actor: CurationActor.user,
        );
        expect(humanMeshCard.ok, isTrue);
        final undoHumanPatch = await callTool(
          PdaKbMcpToolNames.consolidate,
          <String, Object?>{'mode': 'undo', 'patchId': humanMeshCard.patchId!},
          callerSessionId: 'sess-mesh',
          id: 68,
        );
        expect(_isToolError(undoHumanPatch.body), isTrue);
        expect(
          _decodeToolPayload(undoHumanPatch.body)['conflictCode'],
          'patch_protected',
        );

        // S1: Invalid nodeId fails closed with 400; anchors > 24 interpolates (24).
        final badNodeId = await callTool(
          PdaKbMcpToolNames.search,
          const <String, Object?>{'nodeId': ''},
          callerSessionId: 'sess-mesh',
          id: 69,
        );
        expect(_isToolError(badNodeId.body), isTrue);

        final tooManyAnchors = await callTool(
          PdaKbMcpToolNames.crystallize,
          <String, Object?>{
            'title': 'Too many anchors',
            'summary': 'Exceeds 24 anchor cap.',
            'anchors': List<Map<String, Object?>>.generate(
              25,
              (i) => <String, Object?>{
                'nodeId': kLocalPhoneNodeId,
                'sessionId': 'sess-mesh-$i',
              },
            ),
          },
          callerSessionId: 'sess-mesh',
          id: 70,
        );
        expect(_isToolError(tooManyAnchors.body), isTrue);
        expect(_decodeToolPayload(tooManyAnchors.body)['error'], contains('(24)'));
      },
    );
  });
}
