import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_branches.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

List<Map<String, Object?>> _sampleConfigOptions() => <Map<String, Object?>>[
  <String, Object?>{
    'id': 'model',
    'name': 'Model',
    'category': 'model',
    'currentValue': 'gemini-neon',
    'options': <Map<String, Object?>>[
      <String, Object?>{'value': 'gemini-neon', 'name': 'Gemini Neon'},
      <String, Object?>{'value': 'gemini-flash', 'name': 'Gemini Flash'},
    ],
  },
  <String, Object?>{
    'id': 'thought_level',
    'name': 'Reasoning',
    'category': 'thought_level',
    'currentValue': 'high',
    'options': <Map<String, Object?>>[
      <String, Object?>{'value': 'low', 'name': 'Low'},
      <String, Object?>{'value': 'high', 'name': 'High'},
    ],
  },
];

void main() {
  group('LocalSessionStore provider configOptions cache', () {
    test(
      'persists provider_config_cache.json across restart and survives session deletion',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'pda_provider_cfg_cache_',
        );
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final store = LocalSessionStore(
          sessionsDir: tempDir.path,
          flushDebounce: Duration.zero,
        );
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'header': <String, Object?>{
                'id': 'sess-1',
                'agentId': 'agy',
                'title': 'Warm session',
              },
              'seq': 3,
              'entries': const <Object?>[],
              'configOptions': _sampleConfigOptions(),
            },
          ),
        );
        // Deleting the session must not wipe the cached provider options.
        store.deleteSession('sess-1');
        await store.flush();
        store.dispose();

        final reloaded = LocalSessionStore(
          sessionsDir: tempDir.path,
          flushDebounce: Duration.zero,
        );
        final loadedSessions = reloaded.loadAll();
        expect(loadedSessions, isEmpty);
        final cached = reloaded.cachedConfigOptionsForAgent('agy');
        expect(cached, hasLength(2));
        expect(cached.first['id'], 'model');
        expect(cached.last['id'], 'thought_level');
        reloaded.dispose();
      },
    );
  });

  group('PdaSessionMirrorStore ADR 0007 side branches', () {
    test('tracks snapshot, side_branches_replace, disposed, and track filter', () {
      final store = PdaSessionMirrorStore();
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 'sess-b',
            'header': <String, Object?>{
              'id': 'sess-b',
              'agentId': 'agy',
              'title': 'Branch test',
            },
            'seq': 1,
            'totalEntryCount': 2,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'entries': <Map<String, Object?>>[
              wireUserEntry(id: 'e-main-1', seq: 1, text: 'Main question'),
              wireAssistantEntry(
                id: 'e-b1-1',
                seq: 2,
                text: 'Branch 1 answer',
                branchId: 'br-1',
              ),
            ],
            'sideBranches': <Map<String, Object?>>[
              <String, Object?>{
                'branchId': 'br-1',
                'anchorEntryId': 'e-main-1',
                'agentProfileId': 'agy',
                'status': 'active',
                'title': 'Agy · Flash',
                'turnStatus': 'running',
                'createdAt': '2026-12-21T00:00:00Z',
              },
            ],
          },
        ),
      );

      final branches = store.sideBranchesFor('node-1', 'sess-b');
      expect(branches, hasLength(1));
      expect(branches.first.isRunning, isTrue);
      expect(branches.first.displayLabel, 'Agy · Flash');

      final allEntries = store.mirrorFor('node-1', 'sess-b')!.entries;
      expect(
        filterEntriesForBranch(allEntries).map((e) => e.id),
        <String>['e-main-1'],
      );
      expect(
        filterEntriesForBranch(allEntries, activeBranchId: 'br-1')
            .map((e) => e.id),
        <String>['e-b1-1'],
      );

      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 'sess-b',
            'seq': 2,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'side_branches_replace',
                'sideBranches': <Map<String, Object?>>[
                  <String, Object?>{
                    'branchId': 'br-1',
                    'anchorEntryId': 'e-main-1',
                    'agentProfileId': 'agy',
                    'status': 'active',
                    'title': 'Agy · Flash',
                    'turnStatus': 'idle',
                    'createdAt': '2026-12-21T00:00:00Z',
                  },
                ],
              },
            ],
          },
        ),
      );
      expect(store.sideBranchesFor('node-1', 'sess-b').first.isRunning, isFalse);

      store.handleBranchDisposed(
        HubEnvelope(
          type: HubMessageType.sessionBranchDisposed,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 'sess-b',
            'branchId': 'br-1',
            'reason': 'pruned',
          },
        ),
      );
      expect(
        store.sideBranchesFor('node-1', 'sess-b').first.isDetached,
        isTrue,
      );
    });
  });

  group('ChatScreen cold config hydration, provider switch & ADR 0007 fanout', () {
    testWidgets(
      'hydrates cached configOptions on cold session, switches provider, and runs fanout broadcast/send/land/prune',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync(
          'pda_provider_branch_ui_',
        );
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final sentEnvelopes = <HubEnvelope>[];
        late LocalAcpdService localAcpd;
        localAcpd = LocalAcpdService(
          supportDirProvider: () async => tempDir,
          nativeLibDirProvider: () async => '',
          testEnvelopeSender: (env) {
            sentEnvelopes.add(env);
            if (env.type == HubMessageType.sessionCreate) {
              scheduleMicrotask(() {
                localAcpd.handleRawEngineEventForTesting(<String, Object?>{
                  'v': 1,
                  'id': 'ack_create_${env.id}',
                  'type': HubMessageType.ack,
                  'ts': DateTime.now().toUtc().toIso8601String(),
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'session': <String, Object?>{
                      'id': env.payload['sessionId'],
                      'nodeId': kLocalPhoneNodeId,
                      'title': 'Cold Session',
                      'agentId': env.payload['agentId'] ?? 'agy',
                      'status': 'idle',
                    },
                  },
                });
              });
            } else if (env.type == HubMessageType.sessionSwitchProvider) {
              scheduleMicrotask(() {
                localAcpd.handleRawEngineEventForTesting(<String, Object?>{
                  'v': 1,
                  'id': 'ack_switch_${env.id}',
                  'type': HubMessageType.ack,
                  'ts': DateTime.now().toUtc().toIso8601String(),
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'session': <String, Object?>{
                      'id': env.payload['sessionId'],
                      'nodeId': kLocalPhoneNodeId,
                      'title': 'Cold Session',
                      'agentId': env.payload['targetAgentId'],
                      'status': 'idle',
                    },
                  },
                });
              });
            } else if (env.type == HubMessageType.sessionBranchBroadcast) {
              scheduleMicrotask(() {
                localAcpd.handleRawEngineEventForTesting(<String, Object?>{
                  'v': 1,
                  'id': 'res_bcast_${env.id}',
                  'type': HubMessageType.sessionBranchBroadcastResult,
                  'ts': DateTime.now().toUtc().toIso8601String(),
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'sessionId': env.payload['sessionId'],
                    'anchorEntryId': 'e-anchor',
                    'mainlineEpoch': 1,
                    'branches': <Map<String, Object?>>[
                      <String, Object?>{
                        'branchId': 'br-neon',
                        'anchorEntryId': 'e-anchor',
                        'agentProfileId': 'agy',
                        'status': 'active',
                        'title': 'Antigravity · Gemini Neon',
                        'turnStatus': 'idle',
                        'createdAt': '2026-12-21T00:00:00Z',
                      },
                      <String, Object?>{
                        'branchId': 'br-codex',
                        'anchorEntryId': 'e-anchor',
                        'agentProfileId': 'codex',
                        'status': 'active',
                        'title': 'Codex',
                        'turnStatus': 'idle',
                        'createdAt': '2026-12-21T00:00:00Z',
                      },
                    ],
                  },
                });
              });
            } else if (env.type == HubMessageType.sessionBranchLand) {
              scheduleMicrotask(() {
                localAcpd.handleRawEngineEventForTesting(<String, Object?>{
                  'v': 1,
                  'id': 'res_land_${env.id}',
                  'type': HubMessageType.sessionBranchLandResult,
                  'ts': DateTime.now().toUtc().toIso8601String(),
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'sessionId': env.payload['sessionId'],
                    'branchId': env.payload['branchId'],
                    'summaryEntryId': 'sum-1',
                    'directInserted': true,
                    'disposedUpstream': true,
                  },
                });
              });
            } else if (env.type == HubMessageType.sessionBranchSend ||
                env.type == HubMessageType.sessionBranchPrune ||
                env.type == HubMessageType.sessionConfigSet) {
              scheduleMicrotask(() {
                localAcpd.handleRawEngineEventForTesting(<String, Object?>{
                  'v': 1,
                  'id': 'ack_${env.id}',
                  'type': HubMessageType.ack,
                  'ts': DateTime.now().toUtc().toIso8601String(),
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': const <String, Object?>{'ok': true},
                });
              });
            }
          },
        );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
        );
        localAcpd.setMcpServersProvider(
          (
            _, {
            String? branchId,
            bool includePlan = true,
            bool readOnlyBranch = true,
          }) async => const <Map<String, Object?>>[],
        );
        addTearDown(controller.dispose);

        await tester.runAsync(() async {
          await localAcpd.init();
        });

        // Advertise 2 installed providers on local node and warm agy config cache.
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'inv-1',
          'type': HubMessageType.nodeInventory,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'nodeId': kLocalPhoneNodeId,
            'agents': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'agy',
                'name': 'Antigravity',
                'installed': true,
              },
              <String, Object?>{
                'id': 'codex',
                'name': 'Codex',
                'installed': true,
              },
            ],
            'sessions': const <Object?>[],
          },
        });
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'snap-warm',
          'type': HubMessageType.sessionSnapshot,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-prev',
              'agentId': 'agy',
              'title': 'Previous session',
            },
            'seq': 2,
            'entries': const <Object?>[],
            'configOptions': _sampleConfigOptions(),
          },
        });

        // Create a brand-new cold session: session.create must seed cached configOptions.
        final created = await tester.runAsync(
          () => controller.createRemoteSession(
            nodeId: kLocalPhoneNodeId,
            agentId: 'agy',
            modelId: 'gemini-flash',
            thoughtLevel: 'low',
          ),
        );
        expect(created, isNotNull);
        final createEnv = sentEnvelopes.lastWhere(
          (e) => e.type == HubMessageType.sessionCreate,
        );
        expect(createEnv.payload['modelId'], 'gemini-flash');
        expect(createEnv.payload['thoughtLevel'], 'low');
        final seeded = createEnv.payload['configOptions'] as List?;
        expect(seeded, isNotNull);
        expect(seeded, hasLength(2));

        // Simulate cold snapshot returning empty configOptions (as on remote/cold start):
        // ChatScreen must still render Model & Reasoning pills from cache!
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'snap-cold',
          'type': HubMessageType.sessionSnapshot,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'header': <String, Object?>{
              'id': created!.id,
              'agentId': 'agy',
              'title': 'Cold Session',
            },
            'seq': 1,
            'entries': const <Object?>[],
            'configOptions': const <Object?>[],
          },
        });

        await tester.runAsync<void>(
          () => controller.setUiMode(PdaSettings.uiModeStudio),
        );

        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'nasa',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'nasa',
              ),
              home: ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: created.id,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Cold session opens borderless SETTINGS with cached Model, Effort, Provider & Fanout.
        await tester.tap(find.byKey(const ValueKey('chat-top-arc-dial')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('settings-model-fission')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-effort-lever')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-buoy-provider')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-buoy-fanout')), findsOneWidget);

        // 2. Switch Provider sheet dispatches session.switch_provider to codex.
        await tester.tap(find.byKey(const ValueKey('settings-buoy-provider')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('switch-provider-item-codex')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('switch-provider-confirm')));
        await tester.pumpAndSettle();

        final switchEnv = sentEnvelopes.lastWhere(
          (e) => e.type == HubMessageType.sessionSwitchProvider,
        );
        expect(switchEnv.payload['sessionId'], created.id);
        expect(switchEnv.payload['targetAgentId'], 'codex');

        // 3. Re-open SETTINGS -> Arm Parallel Fanout & broadcast prompt.
        await tester.tap(find.byKey(const ValueKey('chat-top-arc-dial')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-buoy-fanout')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('fanout-arm-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('chat-armed-fanout-strip')),
          findsOneWidget,
        );

        await tester.enterText(find.byType(TextField), 'Compare architectures');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await tester.pumpAndSettle();

        final bcastEnv = sentEnvelopes.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchBroadcast,
        );
        expect(bcastEnv.payload['prompt'], 'Compare architectures');
        expect((bcastEnv.payload['targets'] as List).length, 2);
        // One-shot armed fanout auto-clears after broadcast.
        expect(
          find.byKey(const ValueKey('chat-armed-fanout-strip')),
          findsNothing,
        );
        // Fixed top BranchTrackBar is replaced by inline anchor branch strip.
        expect(
          find.byKey(const ValueKey('chat-branch-track-bar')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('inline-branch-strip-e-anchor')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('branch-tab-br-neon')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('branch-tab-br-codex')),
          findsOneWidget,
        );

        // 4. Select side branch tab, arm Follow up, send prompt, then Land branch.
        await tester.tap(find.byKey(const ValueKey('branch-tab-br-neon')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('branch-reply-br-neon')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('chat-branch-reply-strip')),
          findsOneWidget,
        );

        await tester.enterText(find.byType(TextField), 'Dig deeper');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await tester.pumpAndSettle();

        final branchSendEnv = sentEnvelopes.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchSend,
        );
        expect(branchSendEnv.payload['branchId'], 'br-neon');
        expect(branchSendEnv.payload['prompt'], 'Dig deeper');

        await tester.tap(find.byKey(const ValueKey('branch-land-br-neon')));
        await tester.pumpAndSettle();

        final landEnv = sentEnvelopes.lastWhere(
          (e) => e.type == HubMessageType.sessionBranchLand,
        );
        expect(landEnv.payload['branchId'], 'br-neon');
        expect(landEnv.payload['landedBy'], 'user');
        expect(
          find.byKey(const ValueKey('chat-branch-reply-strip')),
          findsNothing,
        );

        // 5. Zero double-vision: once all non-detached branches at an anchor
        // are landed with no unlanded updates, the inline strip auto-collapses.
        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'delta-landed',
          'type': HubMessageType.sessionDelta,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': created.id,
            'seq': 2,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'side_branches_replace',
                'sideBranches': <Map<String, Object?>>[
                  <String, Object?>{
                    'branchId': 'br-neon',
                    'anchorEntryId': 'e-anchor',
                    'agentProfileId': 'agy',
                    'status': 'landed',
                    'hasUnlandedUpdates': false,
                    'title': 'Antigravity · Gemini Neon',
                  },
                  <String, Object?>{
                    'branchId': 'br-codex',
                    'anchorEntryId': 'e-anchor',
                    'agentProfileId': 'codex',
                    'status': 'landed',
                    'hasUnlandedUpdates': false,
                    'title': 'Codex',
                  },
                ],
              },
            ],
          },
        });
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('inline-branch-strip-e-anchor')),
          findsNothing,
        );
      },
    );

    test(
      'groupSideBranchesByAnchor enforces zero double-vision and anchor grouping',
      () {
        final grouped = groupSideBranchesByAnchor(const <PdaSideBranch>[
          PdaSideBranch(
            branchId: 'b-landed-clean',
            anchorEntryId: 'u-done',
            agentProfileId: 'agy',
            status: 'landed',
            hasUnlandedUpdates: false,
          ),
          PdaSideBranch(
            branchId: 'b-detached',
            anchorEntryId: 'u-done',
            agentProfileId: 'codex',
            status: 'detached',
          ),
          PdaSideBranch(
            branchId: 'b-landed-dirty',
            anchorEntryId: 'u-reland',
            agentProfileId: 'agy',
            status: 'landed',
            hasUnlandedUpdates: true,
          ),
          PdaSideBranch(
            branchId: 'b-mixed-landed',
            anchorEntryId: 'u-mixed',
            agentProfileId: 'agy',
            status: 'landed',
          ),
          PdaSideBranch(
            branchId: 'b-mixed-active',
            anchorEntryId: 'u-mixed',
            agentProfileId: 'codex',
            status: 'active',
          ),
        ]);

        expect(grouped.containsKey('u-done'), isFalse);
        expect(grouped.keys.toList(), <String>['u-reland', 'u-mixed']);
        expect(grouped['u-mixed']!.map((b) => b.branchId), <String>[
          'b-mixed-landed',
          'b-mixed-active',
        ]);
      },
    );

    testWidgets(
      'ChatScreen anchors inline strips beneath each prompt and renders orphan fallback',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync(
          'pda_inline_branch_ui_',
        );
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tempDir,
          nativeLibDirProvider: () async => '',
          testEnvelopeSender: (_) {},
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          autoReconnect: false,
        );
        localAcpd.setMcpServersProvider(
          (
            _, {
            String? branchId,
            bool includePlan = true,
            bool readOnlyBranch = true,
          }) async => const <Map<String, Object?>>[],
        );
        addTearDown(controller.dispose);

        await tester.runAsync(() async {
          await localAcpd.init();
        });

        localAcpd.handleRawEngineEventForTesting(<String, Object?>{
          'v': 1,
          'id': 'snap-multi-anchor',
          'type': HubMessageType.sessionSnapshot,
          'ts': DateTime.now().toUtc().toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'header': <String, Object?>{
              'id': 'sess-inline',
              'agentId': 'agy',
              'title': 'Inline Branch Session',
            },
            'seq': 4,
            'entries': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'u1',
                'type': 'user_prompt',
                'text': 'First prompt',
              },
              <String, Object?>{
                'id': 'b1-msg',
                'type': kWireAssistantMessage,
                'branchId': 'br-a',
                'text': 'Branch A response',
              },
              <String, Object?>{
                'id': 'm1',
                'type': kWireAssistantMessage,
                'text': 'Mainline answer',
              },
              <String, Object?>{
                'id': 'u2',
                'type': 'user_prompt',
                'text': 'Second prompt',
              },
              <String, Object?>{
                'id': 'b2-msg',
                'type': kWireAssistantMessage,
                'branchId': 'br-b',
                'text': 'Branch B response',
              },
            ],
            'sideBranches': <Map<String, Object?>>[
              <String, Object?>{
                'branchId': 'br-a',
                'anchorEntryId': 'u1',
                'agentProfileId': 'agy',
                'status': 'active',
                'title': 'Neon A',
              },
              <String, Object?>{
                'branchId': 'br-b',
                'anchorEntryId': 'u2',
                'agentProfileId': 'codex',
                'status': 'active',
                'title': 'Codex B',
              },
              <String, Object?>{
                'branchId': 'br-orphan',
                'anchorEntryId': 'u-older-page',
                'agentProfileId': 'claude',
                'status': 'active',
                'title': 'Orphan C',
              },
            ],
          },
        });

        // Tall surface so all 3 fixed-height inline branch strips (~40% viewport
        // height, clamped to 420dp each) and mainline anchors fit simultaneously.
        await tester.binding.setSurfaceSize(const Size(412, 2200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'nasa',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'nasa',
              ),
              home: ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-inline',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Mainline messages and all inline strips stay visible together.
        expect(find.text('First prompt'), findsOneWidget);
        expect(find.text('Mainline answer'), findsOneWidget);
        expect(find.text('Second prompt'), findsOneWidget);
        expect(find.text('Branch A response'), findsOneWidget);
        expect(find.text('Branch B response'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('inline-branch-strip-u1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('inline-branch-strip-u2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('inline-branch-strip-u-older-page')),
          findsOneWidget,
        );

        // Verify top-to-bottom visual anchoring:
        // u1 -> strip(u1) -> m1 -> u2 -> strip(u2) -> orphan strip.
        final u1Y = tester.getTopLeft(find.text('First prompt')).dy;
        final strip1Y = tester
            .getTopLeft(find.byKey(const ValueKey('inline-branch-strip-u1')))
            .dy;
        final m1Y = tester.getTopLeft(find.text('Mainline answer')).dy;
        final u2Y = tester.getTopLeft(find.text('Second prompt')).dy;
        final strip2Y = tester
            .getTopLeft(find.byKey(const ValueKey('inline-branch-strip-u2')))
            .dy;
        final orphanY = tester
            .getTopLeft(
              find.byKey(const ValueKey('inline-branch-strip-u-older-page')),
            )
            .dy;
        expect(u1Y, lessThan(strip1Y));
        expect(strip1Y, lessThan(m1Y));
        expect(m1Y, lessThan(u2Y));
        expect(u2Y, lessThan(strip2Y));
        expect(strip2Y, lessThan(orphanY));

        // Collapse and re-expand the first inline strip.
        await tester.tap(find.byKey(const ValueKey('branch-strip-toggle-u1')));
        await tester.pumpAndSettle();
        expect(find.text('Branch A response'), findsNothing);
        expect(find.byKey(const ValueKey('branch-tab-br-a')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('branch-strip-toggle-u1')));
        await tester.pumpAndSettle();
        expect(find.text('Branch A response'), findsOneWidget);
      },
    );
  });
}
