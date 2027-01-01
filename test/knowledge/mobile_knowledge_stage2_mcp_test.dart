import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/knowledge/pda_mcp_kb_tool_definitions.dart';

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

}
