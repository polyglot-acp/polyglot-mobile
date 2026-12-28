import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/async_test_helpers.dart';
import 'support/fake_keep_alive_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

/// Exhaustive active-entry fixture matrix covering every active-capable
/// [kKnownTranscriptEntryTypes] member plus synthetic future entry types.
List<({String label, Map<String, Object?> rawEntry})>
_buildActiveEntryMatrix() => <({String label, Map<String, Object?> rawEntry})>[
  (
    label: 'compaction(in_progress)',
    rawEntry: wireCompactionEntry(id: 'act-compaction', status: 'in_progress'),
  ),
  (
    label: 'tool_call(in_progress)',
    rawEntry: wireToolCallEntry(
      id: 'act-tool-ip',
      title: 'search_web',
      status: 'in_progress',
    ),
  ),
  (
    label: 'tool_call(pending)',
    rawEntry: wireToolCallEntry(
      id: 'act-tool-pending',
      title: 'run_command',
      status: 'pending',
    ),
  ),
  (
    label: 'local_shell(isRunning)',
    rawEntry: <String, Object?>{
      'id': 'act-local-shell',
      'type': kWireLocalShell,
      'timestamp': '2026-12-25T10:00:03Z',
      'command': 'sleep 30',
      'isRunning': true,
    },
  ),
  (
    label: 'shell_command(isRunning)',
    rawEntry: <String, Object?>{
      'id': 'act-shell-cmd',
      'type': 'shell_command',
      'timestamp': '2026-12-25T10:00:04Z',
      'command': 'tail -f log',
      'isRunning': true,
    },
  ),
  (
    label: 'assistant_message(isStreaming)',
    rawEntry: wireAssistantEntry(
      id: 'act-assistant',
      text: 'Partial response...',
      isStreaming: true,
    ),
  ),
  (
    label: 'legacy_agent_message(isStreaming)',
    rawEntry: <String, Object?>{
      'id': 'act-agent-msg',
      'type': kWireLegacyAgentMessage,
      'timestamp': '2026-12-25T10:00:06Z',
      'text': 'Legacy alias...',
      'isStreaming': true,
    },
  ),
  (
    label: 'assistant(isStreaming)',
    rawEntry: <String, Object?>{
      'id': 'act-assistant-short',
      'type': 'assistant',
      'timestamp': '2026-12-25T10:00:07Z',
      'text': 'Streaming...',
      'isStreaming': true,
    },
  ),
  (
    label: 'thought(isStreaming+open)',
    rawEntry: wireThoughtEntry(
      id: 'act-thought',
      text: 'Reasoning...',
      isStreaming: true,
      startedAt: '2026-12-25T10:00:08Z',
    ),
  ),
  (
    label: 'agent_thought(open)',
    rawEntry: <String, Object?>{
      'id': 'act-agent-thought',
      'type': 'agent_thought',
      'timestamp': '2026-12-25T10:00:09Z',
      'text': 'Thinking...',
      'startedAt': '2026-12-25T10:00:09Z',
      'isStreaming': true,
    },
  ),
  (
    label: 'future_async_op(status=in_progress)',
    rawEntry: <String, Object?>{
      'id': 'act-future-status',
      'type': 'future_async_op',
      'timestamp': '2026-12-25T10:00:10Z',
      'status': 'in_progress',
    },
  ),
  (
    label: 'future_background_job(isRunning=true)',
    rawEntry: <String, Object?>{
      'id': 'act-future-running',
      'type': 'future_background_job',
      'timestamp': '2026-12-25T10:00:11Z',
      'isRunning': true,
    },
  ),
  (
    label: 'future_stream(isStreaming=true)',
    rawEntry: <String, Object?>{
      'id': 'act-future-stream',
      'type': 'future_stream',
      'timestamp': '2026-12-25T10:00:12Z',
      'text': 'Chunk...',
      'isStreaming': true,
    },
  ),
];

PdaSessionMirrorStore _seedMirror({
  required String nodeId,
  required String sessionId,
  required List<Map<String, Object?>> entries,
  String headerStatus = 'running',
  Map<String, Object?> extraPayload = const <String, Object?>{},
}) {
  final store = PdaSessionMirrorStore();
  store.handleSessionSnapshot(
    wireSnapshotEnvelope(
      nodeId: nodeId,
      sessionId: sessionId,
      status: headerStatus,
      entries: entries,
      extraPayload: extraPayload,
    ),
  );
  return store;
}

Widget _wrapDock(Widget child) {
  final theme = buildPolyglotTheme(
    brightness: Brightness.dark,
    accentId: 'supernova',
  );
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: theme,
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  const nodeId = kLocalPhoneNodeId;
  const sessionId = 'sess-liveness-1';

  group('Generic Entry-Type Settlement & Interruptibility Backbone', () {
    test(
      'Invariant 0: active entry matrix covers all active-capable kKnownTranscriptEntryTypes plus future types',
      () {
        const nonActive = <String>{
          'user_prompt',
          'user',
          'child_completion',
          'provider_handoff',
          'system',
          'error',
        };
        final matrix = _buildActiveEntryMatrix();
        final covered = matrix.map((m) => m.rawEntry['type'] as String).toSet();
        for (final known in kKnownTranscriptEntryTypes.difference(nonActive)) {
          expect(covered, contains(known));
        }
        expect(isActiveEntryStatus('inProgress'), isTrue);
        for (final item in matrix) {
          expect(isRawTranscriptEntryActive(item.rawEntry), isTrue);
        }
      },
    );

    test(
      'Mirror & Persistence Settlement Backbone: status_update(idle|error|cancelled|case-variant), '
      'inventory sync, side-branch isolation, cold-restart hydrate, steerPhase & token-only usage',
      () async {
        // 1. Every active entry type exposes resolveRunStatus.isActive == true (even with idle header),
        // and settles cleanly to ZERO active entries on terminal status_update variants.
        for (final terminal in const <String>[
          'idle',
          'error',
          'cancelled',
          'canceled',
          'IDLE',
          'ERROR',
        ]) {
          final store = _seedMirror(
            nodeId: nodeId,
            sessionId: sessionId,
            headerStatus: 'running',
            entries: _buildActiveEntryMatrix().map((m) => m.rawEntry).toList(),
            extraPayload: const <String, Object?>{
              'activityState': 'thinking',
              'steerPhase': 'cancelling',
            },
          );
          expect(
            store
                .resolveRunStatus(
                  nodeId,
                  sessionId,
                  isLocal: true,
                  isConnected: true,
                )
                .isActive,
            isTrue,
          );

          store.handleSessionDelta(
            wireDeltaEnvelope(
              nodeId: nodeId,
              sessionId: sessionId,
              seq: 2,
              ops: <Map<String, Object?>>[
                <String, Object?>{'op': 'status_update', 'status': terminal},
              ],
            ),
          );
          final mirror = store.mirrorFor(nodeId, sessionId)!;
          expect(
            mirror.entries.where(isTranscriptEntryActive),
            isEmpty,
            reason: 'terminal status_update($terminal) must settle all entries',
          );
          expect(
            store
                .resolveRunStatus(
                  nodeId,
                  sessionId,
                  isLocal: true,
                  isConnected: true,
                )
                .isActive,
            isFalse,
            reason: 'terminal status_update($terminal) must clear activityState/steerPhase',
          );
        }

        // 2. Idle-initiated compaction & shell remain active on routine idle->idle inventory sync,
        // while active->idle/cancelled settles mainline and isolates side-branches & detached entries.
        final isoStore = _seedMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          headerStatus: 'idle',
          entries: <Map<String, Object?>>[
            wireCompactionEntry(id: 'cmp-idle', status: 'in_progress'),
            wireToolCallEntry(
              id: 'side-tool',
              title: 'side',
              status: 'in_progress',
              branchId: 'br-1',
            ),
            wireAssistantEntry(
              id: 'det-msg',
              text: 'old',
              isStreaming: true,
              detached: true,
            ),
          ],
        );
        expect(
          isoStore
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isTrue,
        );
        isoStore.syncHeadersFromInventory(nodeId, const <HubRemoteSession>[
          HubRemoteSession(
            id: sessionId,
            nodeId: nodeId,
            title: 'Test',
            agentId: 'demo-acp',
            status: 'idle',
          ),
        ]);
        // Idle-initiated compaction stays active on idle->idle sync.
        expect(
          isTranscriptEntryActive(
            isoStore
                .mirrorFor(nodeId, sessionId)!
                .entries
                .firstWhere((e) => e.id == 'cmp-idle'),
          ),
          isTrue,
        );
        // Mainline terminal status_update settles mainline compaction while leaving side-branch/detached intact.
        isoStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{'op': 'status_update', 'status': 'idle'},
            ],
          ),
        );
        final afterIso = isoStore.mirrorFor(nodeId, sessionId)!.entries;
        expect(
          isTranscriptEntryActive(afterIso.firstWhere((e) => e.id == 'cmp-idle')),
          isFalse,
        );
        expect(
          isTranscriptEntryActive(
            afterIso.firstWhere((e) => e.id == 'side-tool'),
          ),
          isTrue,
        );
        expect(
          isTranscriptEntryActive(afterIso.firstWhere((e) => e.id == 'det-msg')),
          isTrue,
        );
        // Side-branch/detached alone must NOT force mainline resolveRunStatus.isActive == true.
        expect(
          isoStore
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isFalse,
        );

        // 3. Token-only usage_update preserves compactionInProgress; error/cancelled snapshot clears stale activityState.
        isoStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 3,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{'compactionInProgress': true},
              },
            ],
          ),
        );
        expect(
          isoStore.runtimeStateFor(nodeId, sessionId).compactionInProgress,
          isTrue,
        );
        isoStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 4,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{'inputTokens': 420},
              },
            ],
          ),
        );
        expect(
          isoStore.runtimeStateFor(nodeId, sessionId).compactionInProgress,
          isTrue,
        );
        isoStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 5,
            status: 'cancelled',
            extraPayload: const <String, Object?>{
              'activityState': 'working',
              'steerPhase': 'cancelling',
            },
          ),
        );
        expect(
          isoStore
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isFalse,
        );

        // 4. LocalSessionStore persistence settlement & cold-restart toHydratePayload clears ALL active entries.
        final tmpDir = Directory.systemTemp.createTempSync('liveness_store_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final localStore = LocalSessionStore(
          sessionsDir: tmpDir.path,
          flushDebounce: Duration.zero,
        );
        localStore.loadAll();
        localStore.recordCreatedSession(
          HubRemoteSession(
            id: sessionId,
            nodeId: nodeId,
            agentId: 'demo-acp',
            title: 'Persist',
            workspacePath: tmpDir.path,
            status: 'running',
          ),
        );
        localStore.ingestEnvelope(
          wireSnapshotEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 1,
            status: 'running',
            entries: _buildActiveEntryMatrix()
                .map((m) => Map<String, Object?>.of(m.rawEntry))
                .toList(),
            extraPayload: const <String, Object?>{
              'usage': <String, Object?>{'compactionInProgress': true},
            },
          ),
        );
        await localStore.flushAll();

        // Cold restart hydration payload must clear ALL active entries & compactionInProgress.
        final restarted = LocalSessionStore(sessionsDir: tmpDir.path);
        final hydratePayload = restarted.loadAll().single.toHydratePayload();
        final hydratedEntries = (hydratePayload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(hydratedEntries.where(isRawTranscriptEntryActive), isEmpty);

        // Explicit terminal status_update settles persisted entries & usage flags.
        localStore.ingestEnvelope(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{'op': 'status_update', 'status': 'error'},
            ],
          ),
        );
        await localStore.flushAll();
        final reloaded = LocalSessionStore(sessionsDir: tmpDir.path);
        final persisted = reloaded.loadAll().single;
        expect(persisted.entries.where(isRawTranscriptEntryActive), isEmpty);
        expect(persisted.usage?['compactionInProgress'], isFalse);
      },
    );

    testWidgets(
      'Cancel Watchdog & Local Liveness Backbone: bounded watchdog unlocks stuck session '
      'without affecting sibling, settles L1 keep-alive & approval count, disarms on inventory flush, '
      'and tracks compaction entry_finalize + detached compaction isolation',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('liveness_wd_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        late FakeLocalEngineHarness harness;
        harness = FakeLocalEngineHarness(
          supportDir: tmpDir,
          initialNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
            pendingApprovalCount: 2,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-stuck',
                nodeId: kLocalPhoneNodeId,
                title: 'Stuck',
                agentId: 'demo-acp',
                status: 'running',
              ),
              HubRemoteSession(
                id: 'sess-sibling',
                nodeId: kLocalPhoneNodeId,
                title: 'Sibling',
                agentId: 'demo-acp',
                status: 'running',
              ),
            ],
          ),
          customHandler: (env) {
            // Intentionally ignore promptCancel so watchdog fires.
            if (env.type != HubMessageType.promptCancel) {
              harness.emitAck(env.id);
            }
          },
        );
        addTearDown(harness.dispose);
        await tester.runAsync(() => harness.service.init());

        final bridge = FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: harness.service,
          keepAliveCoordinator: coord,
          cancelRecoveryTimeout: const Duration(milliseconds: 80),
        );
        addTearDown(controller.dispose);

        try {
          // Seed stuck running session (failed tool_call + running header + steerPhase) and active sibling with pending approval.
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-stuck',
            status: 'running',
            entries: <Map<String, Object?>>[
              wireToolCallEntry(
                id: 'tc-fail',
                title: 'run',
                status: 'failed',
              ),
            ],
            extraPayload: const <String, Object?>{'steerPhase': 'cancelling'},
          ),
        );
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-sibling',
            status: 'running',
          ),
        );
        controller.mirrorStore.handleApprovalRequested(
          HubEnvelope(
            type: HubMessageType.approvalRequested,
            nodeId: kLocalPhoneNodeId,
            payload: const <String, Object?>{
              'approvalId': 'req-sib',
              'nodeId': kLocalPhoneNodeId,
              'sessionId': 'sess-sibling',
              'kind': 'permission',
              'permission': <String, Object?>{
                'toolName': 'shell',
                'title': 'Approve sibling',
              },
            },
          ),
        );
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);

        // 1. Cancel stuck session -> bounded watchdog settles sess-stuck while keeping sess-sibling intact.
        controller.cancelTurn(kLocalPhoneNodeId, 'sess-stuck');
        await tester.pump(const Duration(milliseconds: 85));
        await coord.reconcileIdle;

        expect(
          controller
              .resolveRunStatus(kLocalPhoneNodeId, 'sess-stuck')
              .isActive,
          isFalse,
        );
        expect(
          controller
              .mirrorFor(kLocalPhoneNodeId, 'sess-sibling')!
              .pendingApprovals,
          hasLength(1),
        );

        // 1b. forceSettleCancelled clears pendingApprovals so resolveRunStatus is idle.
        controller.mirrorStore.forceSettleCancelled(
          kLocalPhoneNodeId,
          'sess-sibling',
        );
        expect(
          controller
              .mirrorFor(kLocalPhoneNodeId, 'sess-sibling')!
              .pendingApprovals,
          isEmpty,
        );
        expect(
          controller
              .resolveRunStatus(kLocalPhoneNodeId, 'sess-sibling')
              .isActive,
          isFalse,
        );

        // 2. Standalone usage_update toggles compactionInProgress -> L1 tracks it,
        // detached compaction does NOT clobber mainline, and mainline entry_finalize clears it.
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-stuck',
            seq: 2,
            ops: <Map<String, Object?>>[
              const <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{'compactionInProgress': true},
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireCompactionEntry(
                  id: 'cmp-main',
                  status: 'in_progress',
                ),
              },
            ],
          ),
        );
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-stuck',
            seq: 3,
            ops: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': wireCompactionEntry(
                  id: 'cmp-det',
                  status: 'completed',
                  detached: true,
                ),
              },
            ],
          ),
        );
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'sess-stuck')
              .compactionInProgress,
          isTrue,
        );
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-stuck',
            seq: 4,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_finalize',
                'entryId': 'cmp-main',
                'status': 'completed',
              },
            ],
          ),
        );
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'sess-stuck')
              .compactionInProgress,
          isFalse,
        );

        // 3. Disposing controller while a cancel watchdog is armed is safe (no leaked timer throw).
        controller.cancelTurn(kLocalPhoneNodeId, 'sess-sibling');
        } finally {
          var flushed = false;
          unawaited(
            harness.service.flushPersistedSessions().whenComplete(() {
              flushed = true;
            }),
          );
          await pumpUntil(
            tester,
            () => flushed,
            reason: 'local session writes did not flush before teardown',
          );
        }
      },
    );

    testWidgets(
      'Invariant 6: SkyIslandSoloComposer shows ephemeral Stop Pebble during idle-initiated compaction and retracts it once settled (360x792)',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final store = _seedMirror(
          nodeId: nodeId,
          sessionId: sessionId,
          headerStatus: 'idle',
          entries: <Map<String, Object?>>[
            wireCompactionEntry(id: 'cmp-ui-1', status: 'in_progress'),
          ],
        );

        final textController = TextEditingController();
        final focusNode = FocusNode();
        final playbackNotifier = ValueNotifier<PdaVoicePlaybackState>(
          PdaVoicePlaybackState.idle,
        );
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
          playbackNotifier.dispose();
        });

        var stopClicks = 0;
        final base = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        );
        final surface = PolyglotSurfaceTheme.resolve(
          isRoomMode: true,
          roomStyle: RoomStyle.editorialNight,
          colors: base.extension<PolyglotColors>()!,
        );

        Widget buildDock() {
          final resolved = store.resolveRunStatus(
            nodeId,
            sessionId,
            isLocal: true,
            isConnected: true,
          );
          return _wrapDock(
            SkyIslandSoloComposer(
              surface: surface,
              roomStyle: RoomStyle.editorialNight,
              isRoomMode: true,
              textController: textController,
              focusNode: focusNode,
              isFocused: false,
              isRunning: resolved.isActive,
              isSending: false,
              isPickingAttachment: false,
              hasPendingAttachments: false,
              inSideBranch: false,
              inShellMode: false,
              shellMode: PdaComposerShellMode.none,
              hintText: 'Message…',
              voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
              isVoiceStarting: false,
              voicePlaybackListenable: playbackNotifier,
              onPickAttachmentSource: (_) {},
              onSend: ({dispatchModeOverride}) {},
              onStop: () => stopClicks++,
              onVoiceHoldStart: (_) {},
              onVoicePointerMove: (_) {},
              onVoicePointerUp: (_) {},
              onVoicePointerCancel: (_) {},
              onVoiceCancel: () {},
              onVoiceSend: () {},
              onVoiceStageClip: () {},
              onVoiceLockHandsFree: () {},
            ),
          );
        }

        await tester.pumpWidget(buildDock());
        await tester.pump(const Duration(milliseconds: 350));

        final stopButton = find.byKey(
          const ValueKey<String>('solo-composer-stop-pebble'),
        );
        expect(stopButton, findsOneWidget);
        await tester.tap(stopButton);
        await tester.pump();
        expect(stopClicks, 1);

        store.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: nodeId,
            sessionId: sessionId,
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{'op': 'status_update', 'status': 'idle'},
            ],
          ),
        );
        await tester.pumpWidget(buildDock());
        await tester.pumpAndSettle();
        expect(stopButton, findsNothing);
      },
    );
  });
}
