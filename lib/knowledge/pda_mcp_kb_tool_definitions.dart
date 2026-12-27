/// Canonical opt-in ADR 0016 Stage 2 Knowledge Base MCP extension tool names
/// (aligned 1:1 with `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs`).
abstract final class PdaKbMcpToolNames {
  static const String crystallize = 'polyglot_kb_crystallize';
  static const String search = 'polyglot_kb_search';
  static const String read = 'polyglot_kb_read';
  static const String linkEdge = 'polyglot_kb_link_edge';
  static const String consolidate = 'polyglot_kb_consolidate';

  static const Set<String> all = <String>{
    crystallize,
    search,
    read,
    linkEdge,
    consolidate,
  };
}

/// ADR 0016 Stage 2 protocol schema bounds (mirrored 1:1 with `extensions.rs`).
abstract final class PdaKbMcpSchemaBounds {
  static const int maxIdentifierLen = 128;
  static const int maxTitleLen = 160;
  static const int maxSummaryLen = 4000;
  static const int maxEntityLen = 160;
  static const int maxEntities = 32;
  static const int maxTagLen = 64;
  static const int maxTagsPerCard = 5;
  static const int maxAnchorsPerCard = 24;
  static const int maxSearchQueryLen = 512;
  static const int maxSearchLimit = 50;
  static const int maxReasonLen = 280;
  static const int maxConsolidateCandidates = 25;
}

/// Opt-in MCP `tools/list` schema definitions for the 5 ADR 0016 Stage 2
/// Knowledge Base extension tools mounted on Mobile's `polyglot_app` loopback
/// MCP server. Matches `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs`
/// verbatim.
final List<Map<String, Object?>> pdaKbMcpToolDefinitions =
    List<Map<String, Object?>>.unmodifiable(<Map<String, Object?>>[
      <String, Object?>{
        'name': PdaKbMcpToolNames.crystallize,
        'description':
            'Capture or update an atomic KnowledgeCard (verified conclusion, '
            'decision, or root cause) or synthesized Auto-MOC card in the '
            'Primary Knowledge Authority. Preserves verbatim technical '
            'entities[] for FTS5 grounding, caps topicTags[] at 5 canonical '
            'tags (aliases fold transparently), attaches exact SourceAnchor '
            'back-links (nodeId, sessionId, optional entryId), and respects '
            'userPinned protection.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['title', 'summary'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'cardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional existing KnowledgeCard ID to update in place. Omit '
                  'to crystallize a new card.',
            },
            'title': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxTitleLen,
              'description':
                  'Concise, glanceable card headline summarizing the distilled '
                  'takeaway (1..=160 characters).',
            },
            'summary': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxSummaryLen,
              'description':
                  'Distilled card body preserving exact technical reasoning '
                  '(1..=4000 characters). For cardKind="moc", every bullet '
                  'must cite at least one valid [#card_id].',
            },
            'entities': <String, Object?>{
              'type': 'array',
              'maxItems': PdaKbMcpSchemaBounds.maxEntities,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': PdaKbMcpSchemaBounds.maxEntityLen,
              },
              'description':
                  'Optional verbatim technical tokens (symbol names, error '
                  'codes, CLI flags, API routes, file paths) indexed by FTS5 '
                  'to prevent summary decay (max 32 items).',
            },
            'topicTags': <String, Object?>{
              'type': 'array',
              'maxItems': PdaKbMcpSchemaBounds.maxTagsPerCard,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': PdaKbMcpSchemaBounds.maxTagLen,
              },
              'description':
                  'Optional canonical low-cardinality tag names or aliases '
                  '(aliases fold transparently; hard cap of 5 tags per card).',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional logical topic folder ID (Space). Omit to leave the '
                  'card in Inbox or preserve its current folder on update.',
            },
            'anchors': <String, Object?>{
              'type': 'array',
              'maxItems': PdaKbMcpSchemaBounds.maxAnchorsPerCard,
              'items': <String, Object?>{
                'type': 'object',
                'required': <String>['nodeId', 'sessionId'],
                'additionalProperties': false,
                'properties': <String, Object?>{
                  'nodeId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                    'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
                    'description':
                        'Polyglot node ID hosting the originating session.',
                  },
                  'sessionId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                    'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
                    'description':
                        'Originating session ID providing provenance evidence.',
                  },
                  'entryId': <String, Object?>{
                    'type': 'string',
                    'minLength': 1,
                    'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
                    'description':
                        'Optional specific transcript entry ID for one-tap '
                        'jump portal precision.',
                  },
                },
              },
              'description':
                  'SourceAnchor coordinates (up to 24) linking this card back '
                  'to immutable originating session evidence. Must contain at '
                  'least 1 anchor when cardKind is "atomic" (or omitted); may '
                  'be omitted or empty for cardKind="moc" grounded via '
                  '[#card_id] citations.',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional environment or context scope identifier (e.g. '
                  '"acme-demo-v1", "android-pda") used to prevent false '
                  'cross-context supersedence.',
            },
            'userPinned': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Optional lock flag protecting the card from automated '
                  'agent/librarian edits or consolidation rewrites.',
            },
            'cardKind': <String, Object?>{
              'type': 'string',
              'enum': <String>['atomic', 'moc'],
              'description':
                  'Optional card classification: "atomic" (default, single '
                  'distilled insight) or "moc" (Map of Content hub citing '
                  'member cards).',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional target Primary Knowledge Authority node ID (from '
                  'polyglot_list_nodes). Omit to apply via the local knowledge '
                  'authority.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaKbMcpToolNames.search,
        'description':
            'Run bounded local FTS5 full-text and canonical tag search across '
            'KnowledgeCards (atomic cards and Auto-MOCs). Matches titles, '
            'summaries, and verbatim technical entities[] without scanning '
            'full transcripts.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'additionalProperties': false,
          'properties': <String, Object?>{
            'query': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxSearchQueryLen,
              'description':
                  'Optional FTS5 search query matched against card titles, '
                  'summaries, and verbatim technical entities[] (1..=512 '
                  'characters).',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional logical topic folder ID filter. Use "__inbox__" to '
                  'restrict search to unfiled cards.',
            },
            'tags': <String, Object?>{
              'type': 'array',
              'maxItems': PdaKbMcpSchemaBounds.maxTagsPerCard,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': PdaKbMcpSchemaBounds.maxTagLen,
              },
              'description':
                  'Optional canonical tag names or aliases to filter by '
                  '(aliases fold transparently; max 5 tags).',
            },
            'cardKind': <String, Object?>{
              'type': 'string',
              'enum': <String>['atomic', 'moc'],
              'description': 'Optional card kind filter ("atomic" or "moc").',
            },
            'includeArchived': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, include cards inside archived folders or '
                  'soft-deleted tombstones. Defaults to false.',
            },
            'limit': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'maximum': PdaKbMcpSchemaBounds.maxSearchLimit,
              'description':
                  'Maximum number of matching cards to return (1..=50, '
                  'default 10).',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional target Primary Knowledge Authority node ID (from '
                  'polyglot_list_nodes). Omit to query locally.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaKbMcpToolNames.read,
        'description':
            'Read a specific KnowledgeCard (atomic card or Auto-MOC) by '
            'cardId, optionally including its active typed graph edges and '
            'SourceAnchor coordinates for transcript jump portals.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['cardId'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'cardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description': 'Unique identifier of the KnowledgeCard to inspect.',
            },
            'includeEdges': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (default), include active typed KnowledgeEdges '
                  'connected to this card.',
            },
            'includeAnchors': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true (default), include full SourceAnchor coordinates '
                  '(nodeId, sessionId, entryId) attached to this card.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional target Primary Knowledge Authority node ID (from '
                  'polyglot_list_nodes). Omit to query locally.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaKbMcpToolNames.linkEdge,
        'description':
            'Create or reversibly soft-delete a typed directional '
            'KnowledgeEdge between two KnowledgeCards ("belongs_to_moc", '
            '"related_to", "supersedes", or "contradicts"). Never deletes or '
            'overwrites target cards; supports scope isolation to prevent '
            'false cross-environment supersedence.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['fromCardId', 'toCardId', 'edgeType'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'fromCardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description': 'Source KnowledgeCard ID for the directed edge.',
            },
            'toCardId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Target KnowledgeCard ID (or Auto-MOC card ID when '
                  'edgeType="belongs_to_moc").',
            },
            'edgeType': <String, Object?>{
              'type': 'string',
              'enum': <String>[
                'belongs_to_moc',
                'related_to',
                'supersedes',
                'contradicts',
              ],
              'description':
                  'Canonical typed relationship kind between fromCardId and '
                  'toCardId.',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional environment/context scope binding required to '
                  'prevent cross-environment false supersedes edges.',
            },
            'reason': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxReasonLen,
              'description':
                  'Optional concise rationale recorded in the reversible '
                  'curation patch log (1..=280 characters).',
            },
            'remove': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, soft-deletes (tombstones) the matching edge '
                  'reversibly instead of creating or restoring it. Defaults to '
                  'false.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional target Primary Knowledge Authority node ID (from '
                  'polyglot_list_nodes). Omit to apply locally.',
            },
          },
        },
      },
      <String, Object?>{
        'name': PdaKbMcpToolNames.consolidate,
        'description':
            'Run O(1) two-stage Knowledge Base consolidation and grounded '
            'Auto-MOC synthesis ("dry_run" previews bounded Top-K proposals '
            'without mutating state; "apply" commits a GroundingValidator-'
            'checked reversible patch guarded by expectedRev CAS; "undo" '
            'reverts a prior patch by patchId).',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['mode'],
          'additionalProperties': false,
          'properties': <String, Object?>{
            'mode': <String, Object?>{
              'type': 'string',
              'enum': <String>['dry_run', 'apply', 'undo'],
              'description':
                  'Consolidation action: "dry_run" evaluates proposals without '
                  'mutating state; "apply" commits a reversible grounded '
                  'patch; "undo" reverts a prior patchId.',
            },
            'folderId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional logical topic folder ID restricting Stage A '
                  'candidate retrieval.',
            },
            'candidateCardIds': <String, Object?>{
              'type': 'array',
              'minItems': 1,
              'maxItems': PdaKbMcpSchemaBounds.maxConsolidateCandidates,
              'items': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              },
              'description':
                  'Optional explicit bounded list of candidate KnowledgeCard '
                  'IDs (1..=25) supplied to Stage B synthesis.',
            },
            'expectedRev': <String, Object?>{
              'type': 'integer',
              'minimum': 0,
              'description':
                  'Optimistic CAS revision guard for mode="apply"; fails '
                  'cleanly with conflictCode="compaction_stale" if authority '
                  'rev advanced.',
            },
            'patchId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Target curation patchId to revert when mode="undo".',
            },
            'maxCandidates': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'maximum': PdaKbMcpSchemaBounds.maxConsolidateCandidates,
              'description':
                  'Upper bound on Stage A local retrieval candidates (1..=25, '
                  'default 8) to preserve O(1) constant-token consolidation.',
            },
            'nodeId': <String, Object?>{
              'type': 'string',
              'minLength': 1,
              'maxLength': PdaKbMcpSchemaBounds.maxIdentifierLen,
              'description':
                  'Optional target Primary Knowledge Authority node ID (from '
                  'polyglot_list_nodes). Omit to execute locally.',
            },
          },
        },
      },
    ]);
