/// Declarative JSON-RPC `tools/list` schema definitions for the PDA
/// `polyglot_app` MCP server (`PdaMcpServer`).
final List<Map<String, Object?>> pdaAppMcpToolDefinitions =
    _buildAppToolDefinitions();

List<Map<String, Object?>> _buildAppToolDefinitions() {
  const nodeIdSchema = <String, Object?>{
    'type': 'string',
    'description':
        'Optional Polyglot node ID (from polyglot_list_nodes). Omit or pass "android-local" for this phone; pass a remote desktop nodeId to execute on that desktop over the Relay Hub (or "all" on list/search sessions).',
  };
  final out = <Map<String, Object?>>[
    const <String, Object?>{
      'name': 'polyglot_list_nodes',
      'description':
          'List this phone ("android-local") and all online remote Polyglot desktop/cloud nodes connected to the Relay Hub along with their platform, projects, and sessions. Use any returned nodeId with other polyglot_* tools to inspect sessions, read diffs, or dispatch tasks across devices.',
      'annotations': <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
    },
  ];
  for (final raw in _baseAppToolDefinitions) {
    final copy = Map<String, Object?>.of(raw);
    final schema = Map<String, Object?>.of(
      raw['inputSchema']! as Map<String, Object?>,
    );
    final props = Map<String, Object?>.of(
      (schema['properties'] as Map<String, Object?>?) ??
          const <String, Object?>{},
    );
    props['nodeId'] = nodeIdSchema;
    schema['properties'] = props;
    copy['inputSchema'] = schema;
    out.add(copy);
  }
  return List<Map<String, Object?>>.unmodifiable(out);
}

const List<Map<String, Object?>> _baseAppToolDefinitions =
    <Map<String, Object?>>[
      <String, Object?>{
        'name': 'polyglot_list_projects',
        'description':
            'List registered projects and workspaces on this phone or on a remote desktop node (when nodeId is set).',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'refresh': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true on a remote desktop, re-run git worktree discovery before returning.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_add_project',
        'description':
            'Register a directory as a Project locally or on a remote desktop node.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['path'],
          'properties': <String, Object?>{
            'path': <String, Object?>{
              'type': 'string',
              'description': 'Absolute directory path.',
            },
            'name': <String, Object?>{
              'type': 'string',
              'description': 'Optional display name.',
            },
            'createIfMissing': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Create the directory on disk if it does not already exist.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_update_project',
        'description':
            'Rename or pin/unpin a registered project on a remote desktop node.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'name': <String, Object?>{'type': 'string'},
            'pinned': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_remove_project',
        'description':
            'Remove a project from a remote desktop node\'s sidebar without deleting files.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_list_worktrees',
        'description':
            'List Git worktrees and linked workspaces for a project on a remote desktop node.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['projectId'],
          'properties': <String, Object?>{
            'projectId': <String, Object?>{'type': 'string'},
            'refresh': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_create_worktree',
        'description':
            'Create a Git worktree (or linked folder) on a remote desktop node.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['projectId'],
          'properties': <String, Object?>{
            'projectId': <String, Object?>{'type': 'string'},
            'branch': <String, Object?>{'type': 'string'},
            'path': <String, Object?>{'type': 'string'},
            'baseRef': <String, Object?>{'type': 'string'},
            'createBranch': <String, Object?>{'type': 'boolean'},
            'selectActive': <String, Object?>{'type': 'boolean'},
            'kind': <String, Object?>{'type': 'string'},
            'createIfMissing': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_list_sessions',
        'description':
            'List Polyglot sessions on this phone (plus a summary of paired remote desktop sessions), on a specific remote nodeId, or across all nodes with nodeId="all".',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'projectId': <String, Object?>{
              'type': 'string',
              'description': 'Optional project ID filter.',
            },
            'workspacePath': <String, Object?>{
              'type': 'string',
              'description': 'Optional workspace path filter.',
            },
            'pinned': <String, Object?>{
              'type': 'boolean',
              'description': 'Optional pinned status filter.',
            },
            'limit': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum number of sessions to return.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_create_session',
        'description':
            'Create a new Polyglot session on this phone or on a remote desktop node (via nodeId).',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'projectId': <String, Object?>{'type': 'string'},
            'workspacePath': <String, Object?>{'type': 'string'},
            'agentId': <String, Object?>{'type': 'string'},
            'title': <String, Object?>{'type': 'string'},
            'bypassPermissions': <String, Object?>{'type': 'boolean'},
            'select': <String, Object?>{'type': 'boolean'},
            'createFolderIfMissing': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_update_session',
        'description':
            'Update a session\'s title or pinned status locally or on a remote desktop node.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'title': <String, Object?>{'type': 'string'},
            'pinned': <String, Object?>{'type': 'boolean'},
            'workspacePath': <String, Object?>{'type': 'string'},
            'select': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_delete_session',
        'description':
            'Delete a Polyglot session by ID locally or on a remote desktop node.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': true,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_read_session',
        'description':
            'Read bounded transcript entries, active plan, and optional diff summaries from any local phone session OR remote desktop session by ID (auto-routes to the owning remote node if nodeId is omitted).',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{
              'type': 'string',
              'description': 'Target Polyglot session ID.',
            },
            'tailTurns': <String, Object?>{
              'type': 'integer',
              'description':
                  'Return the last N turns (default 12, max 100; ignored when fromEntry is set).',
            },
            'fromEntry': <String, Object?>{
              'type': 'integer',
              'description': 'Optional 0-based transcript entry offset.',
            },
            'maxEntries': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum entries to return (default 80, max 200).',
            },
            'includeThoughts': <String, Object?>{
              'type': 'boolean',
              'description': 'Include agent reasoning blocks (default false).',
            },
            'includeToolOutput': <String, Object?>{
              'type': 'boolean',
              'description': 'Include truncated tool outputs (default false).',
            },
            'includePlan': <String, Object?>{
              'type': 'boolean',
              'description': 'Include current task plan (default true).',
            },
            'includeDiffs': <String, Object?>{
              'type': 'boolean',
              'description': 'Include modified file diff summaries (default false).',
            },
            'maxCharsPerEntry': <String, Object?>{
              'type': 'integer',
              'description': 'Character cap per entry (default 8000, max 32000).',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'enum': <String>['mainline', 'branch', 'all_active'],
            },
            'branchId': <String, Object?>{'type': 'string'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_search_sessions',
        'description':
            'Search sessions (titles and transcripts) locally on this phone, on a remote desktop node (via nodeId, using SQLite FTS5), or across all online nodes (nodeId="all").',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['query'],
          'properties': <String, Object?>{
            'query': <String, Object?>{
              'type': 'string',
              'description': 'Search keywords or phrase.',
            },
            'projectId': <String, Object?>{'type': 'string'},
            'limit': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum matching sessions (default 20, max 100).',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'enum': <String>['mainline', 'branch', 'all_active'],
            },
            'branchId': <String, Object?>{'type': 'string'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_read_session_diffs',
        'description':
            'Read structured file edits/diffs produced in a local or remote Polyglot session.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['id'],
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'includeContent': <String, Object?>{'type': 'boolean'},
            'maxCharsPerDiff': <String, Object?>{'type': 'integer'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_send_to_session',
        'description':
            'Send a prompt to another local or remote Polyglot session (or create a new sibling session and dispatch to it).',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['prompt'],
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{
              'type': 'string',
              'description':
                  'Target session ID (omit to create a new sibling session).',
            },
            'projectId': <String, Object?>{'type': 'string'},
            'workspacePath': <String, Object?>{'type': 'string'},
            'agentId': <String, Object?>{'type': 'string'},
            'title': <String, Object?>{'type': 'string'},
            'prompt': <String, Object?>{
              'type': 'string',
              'description': 'Prompt text to dispatch.',
            },
            'waitForTurn': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Wait for target turn completion and return the reply (default false).',
            },
            'timeoutSec': <String, Object?>{
              'type': 'integer',
              'description': 'Max seconds to wait (default 120, range 5..600).',
            },
            'queueIfBusy': <String, Object?>{'type': 'boolean'},
            'select': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_branch_fanout',
        'description':
            'Fan out a prompt to parallel side branches on a remote desktop Polyglot session.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': true,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['prompt', 'targets'],
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{'type': 'string'},
            'prompt': <String, Object?>{'type': 'string'},
            'targets': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{},
            },
            'anchorEntryId': <String, Object?>{'type': 'string'},
            'autoLand': <String, Object?>{'type': 'boolean'},
            'returnPolicy': <String, Object?>{
              'type': 'string',
              'enum': <String>['direct', 'manual', 'agent_decided'],
            },
            'waitForCompletion': <String, Object?>{'type': 'boolean'},
            'timeoutSec': <String, Object?>{'type': 'integer'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_branch_return',
        'description':
            'Land a side branch back onto canonical mainline on a remote desktop session.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': false,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{'type': 'string'},
            'branchId': <String, Object?>{'type': 'string'},
            'summary': <String, Object?>{'type': 'string'},
            'disposeUpstream': <String, Object?>{'type': 'boolean'},
            'switchAdopted': <String, Object?>{'type': 'boolean'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_branch_peek',
        'description':
            'Peek mainline delta or sibling branch summaries on a remote desktop session.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'sessionId': <String, Object?>{'type': 'string'},
            'branchId': <String, Object?>{'type': 'string'},
            'sinceEntryId': <String, Object?>{'type': 'string'},
            'includeSiblingSummaries': <String, Object?>{'type': 'boolean'},
            'readBranchId': <String, Object?>{'type': 'string'},
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_set_cot_visibility',
        'description':
            'Show or hide agent chain-of-thought (CoT) reasoning cards in the Polyglot UI locally or on a remote desktop node (stored transcript history is never mutated). Defaults to session-scoped isolation for args.sessionId or the calling session so concurrent sessions stay independent; pass scope="global" (or omit session context) to change the app-wide default. Omit "visible" to query the current state.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'visible': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When true, show agent thought cards; when false, hide them for the target session (or global default when scope="global"). Omit to query the current setting.',
            },
            'sessionId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target session ID. Defaults to the calling session when invoked from a session-scoped MCP endpoint.',
            },
            'scope': <String, Object?>{
              'type': 'string',
              'enum': <String>['session', 'global'],
              'description':
                  'Visibility scope: "session" (default whenever sessionId or caller session context is present) or "global" (app-wide default).',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_set_reasoning_effort',
        'description':
            'Query or update the live reasoning / thought-level effort config option for a Polyglot session locally or on a remote desktop node (Last-Write-Wins). Pass a canonical tier ("low", "medium", "high", "xhigh") or an exact value advertised by the session\'s reasoning config option. Omit "effort" to query the current effort and allowed values without mutating state. Disabling / zero-reasoning values ("none", "off", "disabled", "0", budget 0) are rejected.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'effort': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target reasoning effort: canonical tier ("low", "medium", "high", "xhigh") or an exact advertised value from the session\'s reasoning config option. Omit to query without mutating state.',
            },
            'sessionId': <String, Object?>{
              'type': 'string',
              'description':
                  'Optional target session ID. Defaults to the calling session when invoked from a session-scoped MCP endpoint.',
            },
          },
        },
      },
      <String, Object?>{
        'name': 'polyglot_set_ui_mode',
        'description':
            'Switch the unified global Polyglot PDA interface mode between "room" (calm editorial conversation with CoT hidden by default) and "studio" (full engineering cockpit with CoT visible by default). Respects recent manual user toggles unless force=true.',
        'annotations': <String, Object?>{
          'readOnlyHint': false,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'required': <String>['mode'],
          'properties': <String, Object?>{
            'mode': <String, Object?>{
              'type': 'string',
              'enum': <String>['room', 'studio'],
              'description':
                  'Target global interface mode ("room" or "studio").',
            },
            'showCot': <String, Object?>{
              'type': 'boolean',
              'description':
                  'Optional explicit chain-of-thought visibility override alongside the mode switch. Defaults to true in "studio" and false in "room" when omitted.',
            },
            'force': <String, Object?>{
              'type': 'boolean',
              'description':
                  'When false (default), defers to a recent manual user mode toggle and returns applied=false with reason="recent_manual_override". Pass true only when explicitly instructed by the user.',
            },
          },
        },
      },
    ];
