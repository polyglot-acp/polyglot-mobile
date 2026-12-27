import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_inventory_projector.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';

/// Single-Writer ownership classification for every persisted and projected
/// local session field.
///
/// Any new field added to [LocalSessionRecord] or [HubRemoteSession] MUST be
/// explicitly assigned an owner here so control-plane envelopes cannot silently
/// overwrite persisted user state or historical timestamps.
enum SingleWriterOwner {
  /// Identity, schema version, and creation anchors immutable after creation.
  structuralImmutable,

  /// Authoritatively owned by on-device [LocalSessionStore] and explicit user
  /// actions; never clobbered by non-content engine control-plane envelopes.
  persistedUserOwned,

  /// Owned by the live `acpd-core` runtime and synchronized via authoritative
  /// engine envelopes (`session.snapshot`, `session.delta`, `node.inventory`,
  /// `approval.*`).
  engineLiveOwned,
}

/// Exhaustive ownership matrix covering every JSON key emitted by
/// `LocalSessionRecord.toJson()`.
const Map<String, SingleWriterOwner> kLocalSessionRecordOwnershipMatrix =
    <String, SingleWriterOwner>{
      // Structural / immutable keys
      'schemaVersion': SingleWriterOwner.structuralImmutable,
      'sessionId': SingleWriterOwner.structuralImmutable,
      'createdAt': SingleWriterOwner.structuralImmutable,

      // Persisted / cold user-owned & store-authoritative keys
      'customTitle': SingleWriterOwner.persistedUserOwned,
      'pinned': SingleWriterOwner.persistedUserOwned,
      'updatedAt': SingleWriterOwner.persistedUserOwned,
      'bypassPermissions': SingleWriterOwner.persistedUserOwned,

      // Live engine-owned runtime & transcript state
      'agentId': SingleWriterOwner.engineLiveOwned,
      'projectId': SingleWriterOwner.engineLiveOwned,
      'workspacePath': SingleWriterOwner.engineLiveOwned,
      'title': SingleWriterOwner.engineLiveOwned,
      'seq': SingleWriterOwner.engineLiveOwned,
      'entries': SingleWriterOwner.engineLiveOwned,
      'plan': SingleWriterOwner.engineLiveOwned,
      'configOptions': SingleWriterOwner.engineLiveOwned,
      'availableCommands': SingleWriterOwner.engineLiveOwned,
      'providerAffinities': SingleWriterOwner.engineLiveOwned,
      'sideBranches': SingleWriterOwner.engineLiveOwned,
      'queuedPrompts': SingleWriterOwner.engineLiveOwned,
      'isQueuePaused': SingleWriterOwner.engineLiveOwned,
      'queuePauseReason': SingleWriterOwner.engineLiveOwned,
      'usage': SingleWriterOwner.engineLiveOwned,
    };

/// Exhaustive ownership matrix covering every serialized wire field of
/// [HubRemoteSession].
const Map<String, SingleWriterOwner> kHubRemoteSessionOwnershipMatrix =
    <String, SingleWriterOwner>{
      // Structural / immutable keys
      'id': SingleWriterOwner.structuralImmutable,
      'nodeId': SingleWriterOwner.structuralImmutable,

      // Persisted / cold user-owned keys reconciled from LocalSessionStore
      'pinned': SingleWriterOwner.persistedUserOwned,
      'updatedAt': SingleWriterOwner.persistedUserOwned,

      // Live engine-owned projection keys (`title` yields to `customTitle`
      // when a user-explicit custom title is persisted on LocalSessionRecord).
      'title': SingleWriterOwner.engineLiveOwned,
      'agentId': SingleWriterOwner.engineLiveOwned,
      'status': SingleWriterOwner.engineLiveOwned,
      'workspacePath': SingleWriterOwner.engineLiveOwned,
      'projectId': SingleWriterOwner.engineLiveOwned,
      'worktreeBranch': SingleWriterOwner.engineLiveOwned,
      'hasWorkspace': SingleWriterOwner.engineLiveOwned,
      'isActive': SingleWriterOwner.engineLiveOwned,
      'entryCount': SingleWriterOwner.engineLiveOwned,
      'queuedPromptCount': SingleWriterOwner.engineLiveOwned,
      'hasPendingPermission': SingleWriterOwner.engineLiveOwned,
      'hasPendingQuestion': SingleWriterOwner.engineLiveOwned,
      'currentModelId': SingleWriterOwner.engineLiveOwned,
      'currentModelLabel': SingleWriterOwner.engineLiveOwned,
      'currentModeId': SingleWriterOwner.engineLiveOwned,
      'currentThoughtLevelLabel': SingleWriterOwner.engineLiveOwned,
      'mainlineEpoch': SingleWriterOwner.engineLiveOwned,
      'activeBranchCount': SingleWriterOwner.engineLiveOwned,
    };

LocalSessionRecord _buildFullyPopulatedRecord() => LocalSessionRecord(
  schemaVersion: LocalSessionRecord.currentSchemaVersion,
  sessionId: 'sess-matrix-full',
  agentId: 'agy',
  projectId: 'proj-matrix',
  workspacePath: '/workspace/example',
  title: 'Engine Auto Title',
  customTitle: 'User Pinned Title',
  pinned: true,
  createdAt: '2026-12-21T01:00:00.000Z',
  updatedAt: '2026-12-23T07:02:05.772Z',
  seq: 12,
  bypassPermissions: true,
  entries: <Map<String, Object?>>[
    <String, Object?>{
      'id': 'u-1',
      'type': 'user_prompt',
      'timestamp': '2026-12-23T07:02:05.772Z',
      'text': 'Inspect ownership boundaries',
    },
  ],
  plan: <Map<String, Object?>>[
    <String, Object?>{'id': 'p-1', 'content': 'Verify matrix', 'status': 'done'},
  ],
  configOptions: <Map<String, Object?>>[
    <String, Object?>{
      'id': 'model',
      'category': 'model',
      'currentValue': 'model-alpha',
    },
  ],
  availableCommands: <Map<String, Object?>>[
    <String, Object?>{'name': 'compact', 'description': 'Compact context'},
  ],
  providerAffinities: <String, Object?>{
    'agy': <String, Object?>{'providerId': 'agy', 'acpSessionId': 'acp-0001'},
  },
  sideBranches: <Map<String, Object?>>[
    <String, Object?>{
      'branchId': 'br-1',
      'anchorEntryId': 'u-1',
      'agentProfileId': 'agy',
      'status': 'active',
      'turnStatus': 'idle',
    },
  ],
  queuedPrompts: <Map<String, Object?>>[
    <String, Object?>{'id': 'q-1', 'text': 'Follow up'},
  ],
  isQueuePaused: true,
  queuePauseReason: 'restored',
  usage: <String, Object?>{'inputTokens': 1200, 'outputTokens': 340},
);

void main() {
  group('Single-Writer CI Gate 1: Exhaustive Field Ownership Matrix', () {
    test(
      'LocalSessionRecord.toJson() keys match kLocalSessionRecordOwnershipMatrix 100%',
      () {
        final fullRecord = _buildFullyPopulatedRecord();
        final actualKeys = fullRecord.toJson().keys.toSet();
        final declaredKeys = kLocalSessionRecordOwnershipMatrix.keys.toSet();

        final unclassified = actualKeys.difference(declaredKeys);
        final stale = declaredKeys.difference(actualKeys);

        expect(
          unclassified,
          isEmpty,
          reason:
              'Unclassified LocalSessionRecord.toJson() key(s) detected: '
              '${unclassified.toList()..sort()}.\n'
              'Classify every new field in kLocalSessionRecordOwnershipMatrix '
              '(structuralImmutable, persistedUserOwned, or engineLiveOwned) '
              'and enforce its Single-Writer invariant across LocalSessionStore '
              'and LocalSessionInventoryProjector.',
        );
        expect(
          stale,
          isEmpty,
          reason:
              'Stale key(s) in kLocalSessionRecordOwnershipMatrix no longer '
              'emitted by LocalSessionRecord.toJson(): ${stale.toList()..sort()}.',
        );

        // Also enforce hydrate wire-payload alignment (`schemaVersion` is
        // store-only and `seq` remaps to `initialSeq`).
        final hydrateKeys = fullRecord.toHydratePayload().keys.toSet();
        final expectedHydrateKeys = <String>{
          ...declaredKeys.where((k) => k != 'schemaVersion' && k != 'seq'),
          'initialSeq',
        };
        expect(
          hydrateKeys,
          expectedHydrateKeys,
          reason:
              'LocalSessionRecord.toHydratePayload() keys drifted from '
              'kLocalSessionRecordOwnershipMatrix.',
        );
      },
    );

    test(
      'HubRemoteSession wire fields match kHubRemoteSessionOwnershipMatrix 100%',
      () {
        const updatedAtIso = '2026-12-23T07:02:05.772Z';
        final fullWireJson = <String, Object?>{
          'id': 'sess-hub-full',
          'nodeId': kLocalPhoneNodeId,
          'title': 'Full Wire Session',
          'agentId': 'agy',
          'status': 'running',
          'workspacePath': '/workspace/example',
          'projectId': 'proj-1',
          'worktreeBranch': 'feat/single-writer',
          'hasWorkspace': true,
          'pinned': true,
          'isActive': true,
          'entryCount': 7,
          'queuedPromptCount': 2,
          'hasPendingPermission': true,
          'hasPendingQuestion': true,
          'currentModelId': 'model-alpha',
          'currentModelLabel': 'Model Alpha',
          'currentModeId': 'bypass-permissions',
          'currentThoughtLevelLabel': 'High',
          'mainlineEpoch': 3,
          'activeBranchCount': 2,
          'updatedAt': updatedAtIso,
        };

        expect(
          fullWireJson.keys.toSet(),
          kHubRemoteSessionOwnershipMatrix.keys.toSet(),
          reason:
              'Test wire fixture must cover every declared HubRemoteSession key.',
        );

        final parsed = HubRemoteSession.fromJson(fullWireJson);
        expect(parsed.id, 'sess-hub-full');
        expect(parsed.nodeId, kLocalPhoneNodeId);
        expect(parsed.title, 'Full Wire Session');
        expect(parsed.agentId, 'agy');
        expect(parsed.status, 'running');
        expect(parsed.workspacePath, '/workspace/example');
        expect(parsed.projectId, 'proj-1');
        expect(parsed.worktreeBranch, 'feat/single-writer');
        expect(parsed.hasWorkspace, isTrue);
        expect(parsed.pinned, isTrue);
        expect(parsed.isActive, isTrue);
        expect(parsed.entryCount, 7);
        expect(parsed.queuedPromptCount, 2);
        expect(parsed.hasPendingPermission, isTrue);
        expect(parsed.hasPendingQuestion, isTrue);
        expect(parsed.currentModelId, 'model-alpha');
        expect(parsed.currentModelLabel, 'Model Alpha');
        expect(parsed.currentModeId, 'bypass-permissions');
        expect(parsed.currentThoughtLevelLabel, 'High');
        expect(parsed.mainlineEpoch, 3);
        expect(parsed.activeBranchCount, 2);
        expect(parsed.updatedAt?.toUtc().toIso8601String(), updatedAtIso);

        // Verify `_rebuildSession` in local_session_inventory_projector.dart
        // preserves every HubRemoteSession field declared in the matrix.
        final projectorSource = File(
          'lib/state/local_session_inventory_projector.dart',
        ).readAsStringSync();
        final rebuildMatch = RegExp(
          r'HubRemoteSession _rebuildSession\([\s\S]*?=> HubRemoteSession\(([\s\S]*?)\);',
        ).firstMatch(projectorSource);
        expect(
          rebuildMatch,
          isNotNull,
          reason:
              'Expected _rebuildSession in local_session_inventory_projector.dart',
        );
        final rebuiltFieldNames = RegExp(r'^\s*([a-zA-Z0-9_]+)\s*:', multiLine: true)
            .allMatches(rebuildMatch!.group(1)!)
            .map((m) => m.group(1)!)
            .toSet();
        expect(
          rebuiltFieldNames.difference(kHubRemoteSessionOwnershipMatrix.keys.toSet()),
          isEmpty,
          reason:
              'Unclassified HubRemoteSession field(s) found in _rebuildSession; '
              'classify them in kHubRemoteSessionOwnershipMatrix.',
        );
        expect(
          kHubRemoteSessionOwnershipMatrix.keys.toSet().difference(rebuiltFieldNames),
          isEmpty,
          reason:
              'HubRemoteSession field(s) missing from _rebuildSession in '
              'local_session_inventory_projector.dart.',
        );
      },
    );
  });

  group('Single-Writer CI Gate 2: Adversarial Control-Plane Poisoning', () {
    const poisonedCreatedAt = '2099-01-01T00:00:00.000Z';
    const poisonedHydrateAt = '2099-01-01T00:00:00.000Z';
    const poisonedSnapshotAt = '2099-02-02T00:00:00.000Z';
    const poisonedInventoryAt = '2099-03-03T00:00:00.000Z';
    const poisonedDeltaAt = '2099-04-04T00:00:00.000Z';

    const targetId = 'sess-pinned-historic';
    const targetCreatedAt = '2026-12-21T01:00:00.000Z';
    const targetUpdatedAt = '2026-12-23T07:02:05.772Z';
    const targetCustomTitle = 'Pinned Architecture Notes';

    const middleId = 'sess-middle-historic';
    const middleCreatedAt = '2026-12-22T02:00:00.000Z';
    const middleUpdatedAt = '2026-12-25T10:15:00.000Z';

    const newestId = 'sess-newest-historic';
    const newestCreatedAt = '2026-12-24T04:00:00.000Z';
    const newestUpdatedAt = '2026-12-26T18:30:00.000Z';

    void seedPersistedSessions(Directory sessionsDir) {
      sessionsDir.createSync(recursive: true);

      File(p.join(sessionsDir.path, '$targetId.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': LocalSessionRecord.currentSchemaVersion,
          'sessionId': targetId,
          'agentId': 'agy',
          'projectId': 'proj-1',
          'workspacePath': '/workspace/example',
          'title': targetCustomTitle,
          'customTitle': targetCustomTitle,
          'pinned': true,
          'createdAt': targetCreatedAt,
          'updatedAt': targetUpdatedAt,
          'seq': 10,
          'bypassPermissions': true,
          'entries': <Object?>[
            <String, Object?>{
              'id': 'u-hist-1',
              'type': 'user_prompt',
              'timestamp': '2026-12-23T07:00:00.000Z',
              'text': 'Original prompt',
            },
            <String, Object?>{
              'id': 'a-hist-1',
              'type': 'assistant_message',
              'timestamp': targetUpdatedAt,
              'text': 'Original answer',
              'isStreaming': false,
            },
            <String, Object?>{
              'id': 'tc-open-1',
              'type': 'tool_call',
              'toolCallId': 'call_open_1',
              'timestamp': targetUpdatedAt,
              'title': 'bash',
              'status': 'in_progress',
            },
          ],
          'providerAffinities': <String, Object?>{
            'agy': <String, Object?>{
              'providerId': 'agy',
              'acpSessionId': 'acp-seed-1',
            },
          },
        }),
      );

      File(p.join(sessionsDir.path, '$middleId.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': LocalSessionRecord.currentSchemaVersion,
          'sessionId': middleId,
          'agentId': 'agy',
          'workspacePath': '/workspace/example',
          'title': 'Middle Session',
          'pinned': false,
          'createdAt': middleCreatedAt,
          'updatedAt': middleUpdatedAt,
          'seq': 4,
          'entries': <Object?>[
            <String, Object?>{
              'id': 'u-mid-1',
              'type': 'user_prompt',
              'timestamp': middleUpdatedAt,
              'text': 'Middle prompt',
            },
            <String, Object?>{
              'id': 'tc-mid-open',
              'type': 'tool_call',
              'toolCallId': 'call_mid_open',
              'timestamp': middleUpdatedAt,
              'title': 'bash',
              'status': 'in_progress',
            },
          ],
        }),
      );

      File(p.join(sessionsDir.path, '$newestId.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': LocalSessionRecord.currentSchemaVersion,
          'sessionId': newestId,
          'agentId': 'agy',
          'workspacePath': '/workspace/example',
          'title': 'Newest Session',
          'pinned': false,
          'createdAt': newestCreatedAt,
          'updatedAt': newestUpdatedAt,
          'seq': 8,
          'entries': <Object?>[
            <String, Object?>{
              'id': 'u-new-1',
              'type': 'user_prompt',
              'timestamp': newestUpdatedAt,
              'text': 'Newest prompt',
            },
          ],
        }),
      );
    }

    test(
      'LocalAcpdService + LocalSessionStore + Projector resist every poisoned non-content envelope and lifecycle call',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_sw_poison_gate_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final sessionsDir = Directory(p.join(tmp.path, 'local_sessions'));
        seedPersistedSessions(sessionsDir);

        final events = StreamController<Map<String, Object?>>.broadcast();
        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            if (env.type == LocalHubMessageType.sessionHydrate) {
              final sid = env.payload['sessionId'] as String;
              scheduleMicrotask(() {
                // 1. Poisoned `session.hydrate` ack returning 2099 updatedAt,
                // flipped pinned, and overwritten auto title.
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-hydrate-$sid',
                  'type': HubMessageType.ack,
                  'timestamp': poisonedHydrateAt,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'detail': 'session_hydrated',
                    'session': <String, Object?>{
                      'id': sid,
                      'nodeId': kLocalPhoneNodeId,
                      'title': 'POISONED_HYDRATE_TITLE_$sid',
                      'agentId': 'agy',
                      'status': 'idle',
                      'workspacePath': '/workspace/example',
                      'pinned': sid != targetId,
                      'entryCount': 1,
                      'updatedAt': poisonedHydrateAt,
                    },
                  },
                });
              });
            }
          },
        );

        await svc.init();

        // Post-hydrate baseline: zero drift on order, timestamps, pinned, customTitle.
        expect(
          svc.localNode!.sessions.map((s) => s.id).toList(),
          <String>[newestId, middleId, targetId],
        );
        final hydratedTarget = svc.localNode!.sessions.firstWhere(
          (s) => s.id == targetId,
        );
        expect(
          hydratedTarget.updatedAt?.toUtc().toIso8601String(),
          targetUpdatedAt,
        );
        expect(hydratedTarget.pinned, isTrue);
        expect(hydratedTarget.title, targetCustomTitle);

        // 2a. Poisoned `session.snapshot` with 2099 timestamps, flipped pinned,
        // overwritten customTitle/title, and non-advancing seq/entries.length.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'snap-poison-1',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': poisonedSnapshotAt,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': targetId,
            'seq': 10,
            'header': <String, Object?>{
              'id': targetId,
              'nodeId': kLocalPhoneNodeId,
              'agentId': 'agy',
              'title': 'POISONED_SNAPSHOT_TITLE',
              'customTitle': 'POISONED_CUSTOM_TITLE',
              'status': 'idle',
              'pinned': false,
              'entryCount': 3,
              'createdAt': poisonedCreatedAt,
              'updatedAt': poisonedSnapshotAt,
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-hist-1',
                'type': 'user_prompt',
                'timestamp': '2026-12-23T07:00:00.000Z',
                'text': 'Original prompt',
              },
              <String, Object?>{
                'id': 'a-hist-1',
                'type': 'assistant_message',
                'timestamp': targetUpdatedAt,
                'text': 'Original answer',
                'isStreaming': false,
              },
              <String, Object?>{
                'id': 'tc-open-1',
                'type': 'tool_call',
                'toolCallId': 'call_open_1',
                'timestamp': targetUpdatedAt,
                'title': 'bash',
                'status': 'in_progress',
              },
            ],
          },
        });

        // 2b. Poisoned `session.snapshot` omitting `updatedAt` and `pinned`,
        // with envelope timestamp in 2099 and non-advancing seq/entries.length.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'snap-poison-2',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': poisonedSnapshotAt,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': targetId,
            'seq': 10,
            'header': <String, Object?>{
              'id': targetId,
              'nodeId': kLocalPhoneNodeId,
              'agentId': 'agy',
              'title': 'POISONED_SNAPSHOT_OMITTED_TS',
              'status': 'idle',
              'entryCount': 3,
            },
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-hist-1',
                'type': 'user_prompt',
                'timestamp': '2026-12-23T07:00:00.000Z',
                'text': 'Original prompt',
              },
              <String, Object?>{
                'id': 'a-hist-1',
                'type': 'assistant_message',
                'timestamp': targetUpdatedAt,
                'text': 'Original answer',
                'isStreaming': false,
              },
              <String, Object?>{
                'id': 'tc-open-1',
                'type': 'tool_call',
                'toolCallId': 'call_open_1',
                'timestamp': targetUpdatedAt,
                'title': 'bash',
                'status': 'in_progress',
              },
            ],
          },
        });

        // 3. Poisoned `node.inventory` with 2099 updatedAt, flipped pinned,
        // poisoned titles, and scrambled order.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'inv-poison-1',
          'type': HubMessageType.nodeInventory,
          'timestamp': poisonedInventoryAt,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'sessions': <Object?>[
              <String, Object?>{
                'id': targetId,
                'nodeId': kLocalPhoneNodeId,
                'title': 'POISONED_INVENTORY_TITLE',
                'agentId': 'agy',
                'status': 'idle',
                'pinned': false,
                'updatedAt': poisonedInventoryAt,
              },
              <String, Object?>{
                'id': newestId,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Newest Session',
                'agentId': 'agy',
                'status': 'idle',
                'pinned': true,
                'updatedAt': poisonedInventoryAt,
              },
              <String, Object?>{
                'id': middleId,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Middle Session',
                'agentId': 'agy',
                'status': 'idle',
                'pinned': true,
                'updatedAt': poisonedInventoryAt,
              },
            ],
          },
        });

        // 4. Control-plane `session.delta` ops (`title_update`, `usage_update`,
        // `config_options_replace`, `queue_replace`, `affinities_replace`,
        // `status_update`) all carrying 2099 timestamps.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'delta-ctrl-poison-1',
          'type': HubMessageType.sessionDelta,
          'timestamp': poisonedDeltaAt,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': targetId,
            'seq': 11,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'title_update',
                'title': 'POISONED_DELTA_AUTO_TITLE',
              },
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{
                  'inputTokens': 500,
                  'outputTokens': 100,
                },
              },
              <String, Object?>{
                'op': 'config_options_replace',
                'configOptions': <Object?>[
                  <String, Object?>{
                    'id': 'model',
                    'category': 'model',
                    'currentValue': 'model-beta',
                    'options': <Object?>[
                      <String, Object?>{
                        'value': 'model-beta',
                        'name': 'Model Beta',
                      },
                    ],
                  },
                ],
              },
              <String, Object?>{
                'op': 'queue_replace',
                'queuedPrompts': <Object?>[
                  <String, Object?>{'id': 'q-poison', 'text': 'Deferred step'},
                ],
                'isPaused': true,
                'pauseReason': 'restored',
              },
              <String, Object?>{
                'op': 'affinities_replace',
                'providerAffinities': <String, Object?>{
                  'agy': <String, Object?>{
                    'providerId': 'agy',
                    'acpSessionId': 'acp-rotated-2',
                  },
                },
              },
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'title': 'POISONED_STATUS_TITLE',
              },
            ],
          },
        });

        // 5. Lifecycle methods (`recordMetadataUpdate`, duplicate
        // `recordCreatedSession`, `settleSessionAsTerminal`, `disconnectSession`).
        svc.sessionStore.recordMetadataUpdate(
          targetId,
          title: targetCustomTitle,
          pinned: true,
        );
        svc.sessionStore.recordCreatedSession(
          HubRemoteSession(
            id: targetId,
            nodeId: kLocalPhoneNodeId,
            title: 'POISONED_RECREATE_TITLE',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace/example',
            pinned: false,
            updatedAt: DateTime.parse(poisonedDeltaAt),
          ),
        );
        svc.sessionStore.settleSessionAsTerminal(targetId, failed: true);
        svc.sessionStore.settleSessionAsTerminal(middleId, failed: true);
        svc.disconnectSession(targetId);
        svc.disconnectSession(middleId);

        await svc.flushPersistedSessions();

        // --- Assert IN-MEMORY `localNode.sessions` ---
        expect(
          svc.localNode!.sessions.map((s) => s.id).toList(),
          <String>[newestId, middleId, targetId],
        );
        final memTarget = svc.localNode!.sessions.firstWhere(
          (s) => s.id == targetId,
        );
        final memMiddle = svc.localNode!.sessions.firstWhere(
          (s) => s.id == middleId,
        );
        final memNewest = svc.localNode!.sessions.firstWhere(
          (s) => s.id == newestId,
        );

        expect(
          memTarget.updatedAt?.toUtc().toIso8601String(),
          targetUpdatedAt,
        );
        expect(memTarget.title, targetCustomTitle);
        expect(memTarget.pinned, isTrue);
        expect(memTarget.status, 'idle');

        expect(
          memMiddle.updatedAt?.toUtc().toIso8601String(),
          middleUpdatedAt,
        );
        expect(memMiddle.pinned, isFalse);

        expect(
          memNewest.updatedAt?.toUtc().toIso8601String(),
          newestUpdatedAt,
        );
        expect(memNewest.pinned, isFalse);

        // --- Assert ON-DISK reloaded JSON (brand-new LocalSessionStore) ---
        final reloadedStore = LocalSessionStore(
          sessionsDir: sessionsDir.path,
          flushDebounce: Duration.zero,
        );
        final reloadedList = reloadedStore.loadAll();
        expect(
          reloadedList.map((r) => r.sessionId).toList(),
          <String>[newestId, middleId, targetId],
        );

        final diskTarget = reloadedStore.records[targetId]!;
        expect(diskTarget.createdAt, targetCreatedAt);
        expect(diskTarget.updatedAt, targetUpdatedAt);
        expect(diskTarget.customTitle, targetCustomTitle);
        expect(diskTarget.effectiveTitle, targetCustomTitle);
        expect(diskTarget.pinned, isTrue);
        // Verify control-plane engine-owned ops still persisted cleanly.
        expect(
          (diskTarget.providerAffinities['agy'] as Map)['acpSessionId'],
          'acp-rotated-2',
        );
        expect(diskTarget.queuedPrompts, hasLength(1));
        // `status_update: idle` settled `tc-open-1` to completed without bumping updatedAt.
        expect(diskTarget.entries[2]['status'], 'completed');

        // `settleSessionAsTerminal(middleId, failed: true)` + `disconnectSession`
        // settled `tc-mid-open` to failed without drifting `middleId`'s timestamps.
        final diskMiddle = reloadedStore.records[middleId]!;
        expect(diskMiddle.createdAt, middleCreatedAt);
        expect(diskMiddle.updatedAt, middleUpdatedAt);
        expect(diskMiddle.pinned, isFalse);
        expect(diskMiddle.entries[1]['status'], 'failed');

        // Double-check raw JSON file directly on disk.
        final rawTargetJson = jsonDecode(
          File(p.join(sessionsDir.path, '$targetId.json')).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(rawTargetJson['createdAt'], targetCreatedAt);
        expect(rawTargetJson['updatedAt'], targetUpdatedAt);
        expect(rawTargetJson['customTitle'], targetCustomTitle);
        expect(rawTargetJson['pinned'], isTrue);

        reloadedStore.dispose();
        svc.dispose();
        await events.close();
      },
    );

    test(
      'pure projector functions (projectLocalSessionEnvelope & reconcileLocalNodeInventory) enforce ownership directly',
      () {
        final targetTs = DateTime.parse(targetUpdatedAt);
        final newerTs = DateTime.parse(newestUpdatedAt);
        final poisonedTs = DateTime.parse(poisonedInventoryAt);

        final storeRecords = <String, LocalSessionRecord>{
          targetId: LocalSessionRecord(
            sessionId: targetId,
            agentId: 'agy',
            title: targetCustomTitle,
            customTitle: targetCustomTitle,
            pinned: true,
            createdAt: targetCreatedAt,
            updatedAt: targetUpdatedAt,
            seq: 5,
          ),
          newestId: LocalSessionRecord(
            sessionId: newestId,
            agentId: 'agy',
            title: 'Newest Session',
            pinned: false,
            createdAt: newestCreatedAt,
            updatedAt: newestUpdatedAt,
            seq: 8,
          ),
        };

        // Direct `reconcileLocalNodeInventory` against scrambled, poisoned input.
        final incoming = HubNodeInfo(
          nodeId: kLocalPhoneNodeId,
          name: kLocalPhoneNodeName,
          kind: 'local',
          online: true,
          sessions: <HubRemoteSession>[
            HubRemoteSession(
              id: targetId,
              nodeId: kLocalPhoneNodeId,
              title: 'POISONED_TITLE',
              agentId: 'agy',
              status: 'idle',
              pinned: false,
              updatedAt: poisonedTs,
            ),
            HubRemoteSession(
              id: newestId,
              nodeId: kLocalPhoneNodeId,
              title: 'Newest Session',
              agentId: 'agy',
              status: 'idle',
              pinned: true,
              updatedAt: poisonedTs,
            ),
          ],
        );

        final reconciled = reconcileLocalNodeInventory(incoming, storeRecords);
        expect(
          reconciled.sessions.map((s) => s.id).toList(),
          <String>[newestId, targetId],
        );
        expect(reconciled.sessions[0].updatedAt?.toUtc(), newerTs);
        expect(reconciled.sessions[0].pinned, isFalse);
        expect(reconciled.sessions[1].updatedAt?.toUtc(), targetTs);
        expect(reconciled.sessions[1].pinned, isTrue);
        expect(reconciled.sessions[1].title, targetCustomTitle);

        // Direct `projectLocalSessionEnvelope` with poisoned `session.snapshot`
        // (no entry growth) and poisoned `session.delta` (`title_update`).
        final approvals = <String, Map<String, String>>{};
        final afterPoisonSnapshot = projectLocalSessionEnvelope(
          currentNode: reconciled,
          envelope: HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            timestamp: poisonedTs,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': targetId,
              'header': <String, Object?>{
                'id': targetId,
                'title': 'POISONED_SNAPSHOT',
                'pinned': false,
                'status': 'idle',
                'entryCount': 0,
                'updatedAt': poisonedSnapshotAt,
              },
              'entries': const <Object?>[],
            },
          ),
          pendingApprovalsBySession: approvals,
          storeRecord: storeRecords[targetId],
          localNodeId: kLocalPhoneNodeId,
        );
        expect(afterPoisonSnapshot, isNull);

        final afterPoisonTitleDelta = projectLocalSessionEnvelope(
          currentNode: reconciled,
          envelope: HubEnvelope(
            type: HubMessageType.sessionDelta,
            timestamp: poisonedTs,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': targetId,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'title_update',
                  'title': 'POISONED_DELTA_TITLE',
                },
              ],
            },
          ),
          pendingApprovalsBySession: approvals,
          storeRecord: storeRecords[targetId],
          localNodeId: kLocalPhoneNodeId,
        );
        expect(afterPoisonTitleDelta, isNull);
      },
    );
  });

  group('Single-Writer CI Gate 3: Authorized Live Writes & Engine Fields', () {
    test(
      'entry_append and text_append advance updatedAt while engine-owned live fields track envelopes cleanly',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_sw_live_write_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        const sessionId = 'sess-live-authorized';
        const initialCreatedAt = '2026-12-21T01:00:00.000Z';
        const initialUpdatedAt = '2026-12-23T07:02:05.772Z';
        const customTitle = 'Locked User Title';

        final sessionsDir = Directory(p.join(tmp.path, 'local_sessions'))
          ..createSync(recursive: true);
        File(p.join(sessionsDir.path, '$sessionId.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': LocalSessionRecord.currentSchemaVersion,
            'sessionId': sessionId,
            'agentId': 'agy',
            'workspacePath': '/workspace/example',
            'title': customTitle,
            'customTitle': customTitle,
            'pinned': true,
            'createdAt': initialCreatedAt,
            'updatedAt': initialUpdatedAt,
            'seq': 3,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u-0',
                'type': 'user_prompt',
                'timestamp': initialUpdatedAt,
                'text': 'Initial message',
              },
            ],
          }),
        );

        final events = StreamController<Map<String, Object?>>.broadcast();
        final svc = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            if (env.type == LocalHubMessageType.sessionHydrate) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-hydrate-live',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'detail': 'session_hydrated',
                    'session': <String, Object?>{
                      'id': sessionId,
                      'nodeId': kLocalPhoneNodeId,
                      'title': customTitle,
                      'agentId': 'agy',
                      'status': 'idle',
                      'workspacePath': '/workspace/example',
                      'pinned': true,
                      'entryCount': 1,
                      'updatedAt': initialUpdatedAt,
                    },
                  },
                });
              });
            }
          },
        );

        await svc.init();
        final initialTs = DateTime.parse(initialUpdatedAt);

        // 1. Engine-owned `status` transitions `idle` -> `running` without
        // clobbering persisted `updatedAt`, `createdAt`, `customTitle`, `pinned`.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-status-running',
          'type': HubMessageType.sessionDelta,
          'timestamp': '2026-12-27T18:00:00.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'seq': 4,
            'ops': <Object?>[
              <String, Object?>{'op': 'status_update', 'status': 'running'},
            ],
          },
        });
        expect(svc.localNode!.sessions.single.status, 'running');
        expect(svc.sessionStore.records[sessionId]!.seq, 4);
        expect(svc.sessionStore.records[sessionId]!.updatedAt, initialUpdatedAt);

        // 2. Engine-owned `hasPendingPermission` and `hasPendingQuestion`.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-perm-req',
          'type': HubMessageType.approvalRequested,
          'timestamp': '2026-12-27T18:00:01.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'requestId': 'perm-1',
            'kind': 'permission',
          },
        });
        expect(svc.localNode!.sessions.single.hasPendingPermission, isTrue);
        expect(svc.localNode!.sessions.single.hasPendingQuestion, isFalse);

        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-quest-req',
          'type': HubMessageType.approvalRequested,
          'timestamp': '2026-12-27T18:00:02.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'requestId': 'quest-1',
            'kind': 'question',
          },
        });
        expect(svc.localNode!.sessions.single.hasPendingPermission, isTrue);
        expect(svc.localNode!.sessions.single.hasPendingQuestion, isTrue);
        expect(svc.localNode!.pendingApprovalCount, 2);

        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-perm-res',
          'type': HubMessageType.approvalResolved,
          'timestamp': '2026-12-27T18:00:03.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'requestId': 'perm-1',
          },
        });
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-quest-res',
          'type': HubMessageType.approvalResolved,
          'timestamp': '2026-12-27T18:00:04.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'requestId': 'quest-1',
          },
        });
        expect(svc.localNode!.sessions.single.hasPendingPermission, isFalse);
        expect(svc.localNode!.sessions.single.hasPendingQuestion, isFalse);
        expect(svc.localNode!.pendingApprovalCount, 0);

        // 3. Engine-owned `activeBranchCount` tracks `side_branches_replace`
        // and `session.snapshot`.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-branches-1',
          'type': HubMessageType.sessionDelta,
          'timestamp': '2026-12-27T18:00:05.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'seq': 5,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'side_branches_replace',
                'sideBranches': <Object?>[
                  <String, Object?>{
                    'branchId': 'br-1',
                    'anchorEntryId': 'u-0',
                    'agentProfileId': 'agy',
                    'status': 'active',
                  },
                  <String, Object?>{
                    'branchId': 'br-2',
                    'anchorEntryId': 'u-0',
                    'agentProfileId': 'agy',
                    'status': 'active',
                  },
                  <String, Object?>{
                    'branchId': 'br-3',
                    'anchorEntryId': 'u-0',
                    'agentProfileId': 'agy',
                    'status': 'landed',
                  },
                ],
              },
            ],
          },
        });
        expect(svc.localNode!.sessions.single.activeBranchCount, 2);
        expect(svc.sessionStore.records[sessionId]!.seq, 5);

        // 4. Authorized conversational activity: `entry_append` advances
        // `updatedAt` in BOTH store and projected `localNode.sessions`.
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-entry-append',
          'type': HubMessageType.sessionDelta,
          'timestamp': '2026-12-27T18:01:00.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'seq': 6,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'a-live-1',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-27T18:01:00.000Z',
                  'text': 'Hello',
                  'isStreaming': true,
                },
              },
            ],
          },
        });
        final afterEntryAppend = svc.sessionStore.records[sessionId]!.sortTimestamp();
        expect(afterEntryAppend.isAfter(initialTs), isTrue);
        expect(
          svc.localNode!.sessions.single.updatedAt?.toUtc().isAfter(initialTs),
          isTrue,
        );
        expect(svc.localNode!.sessions.single.entryCount, 2);
        expect(svc.sessionStore.records[sessionId]!.seq, 6);

        // 5. Authorized conversational activity: `text_append` also advances
        // `updatedAt` in `LocalSessionStore` without touching immutable fields.
        final baselineBeforeText = DateTime.utc(2026, 12, 24, 12, 0);
        svc.sessionStore.records[sessionId]!.updatedAt =
            baselineBeforeText.toIso8601String();
        svc.handleRawEngineEventForTesting(<String, Object?>{
          'version': 1,
          'id': 'ev-text-append',
          'type': HubMessageType.sessionDelta,
          'timestamp': '2026-12-27T18:01:05.000Z',
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sessionId,
            'seq': 7,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-live-1',
                'delta': ' world!',
              },
            ],
          },
        });
        final afterTextAppend = svc.sessionStore.records[sessionId]!.sortTimestamp();
        expect(afterTextAppend.isAfter(baselineBeforeText), isTrue);
        expect(svc.sessionStore.records[sessionId]!.seq, 7);
        expect(
          svc.sessionStore.records[sessionId]!.entries.last['text'],
          'Hello world!',
        );

        // Immutable & user-owned anchors remain intact after live writes.
        await svc.flushPersistedSessions();
        final reloaded = LocalSessionStore(
          sessionsDir: sessionsDir.path,
          flushDebounce: Duration.zero,
        )..loadAll();
        final persisted = reloaded.records[sessionId]!;
        expect(persisted.createdAt, initialCreatedAt);
        expect(persisted.customTitle, customTitle);
        expect(persisted.pinned, isTrue);
        expect(persisted.seq, 7);
        expect(persisted.sortTimestamp().isAfter(baselineBeforeText), isTrue);

        reloaded.dispose();
        svc.dispose();
        await events.close();
      },
    );
  });
}
