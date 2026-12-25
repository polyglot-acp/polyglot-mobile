import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/ui/widgets/composer_intellisense.dart';
import 'package:polyglot_mobile/ui/widgets/morphing_bubble_dock.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Exhaustive active-entry fixture matrix covering every known entry type that
/// can occupy an in-progress/running/streaming state PLUS synthetic future
/// entry types so adding a new active entry type can never silently bypass
/// terminal settlement or Stop-button visibility.
List<({String label, Map<String, Object?> rawEntry})>
_buildActiveEntryMatrix() => <({String label, Map<String, Object?> rawEntry})>[
  (
    label: 'compaction(in_progress)',
    rawEntry: <String, Object?>{
      'id': 'act-compaction',
      'type': 'compaction',
      'timestamp': '2026-12-24T12:00:00Z',
      'status': 'in_progress',
      'trigger': 'manual',
    },
  ),
  (
    label: 'tool_call(in_progress)',
    rawEntry: <String, Object?>{
      'id': 'act-tool-ip',
      'type': 'tool_call',
      'timestamp': '2026-12-24T12:00:01Z',
      'toolCallId': 'call_ip',
      'title': 'search_web',
      'status': 'in_progress',
    },
  ),
  (
    label: 'tool_call(pending)',
    rawEntry: <String, Object?>{
      'id': 'act-tool-pending',
      'type': 'tool_call',
      'timestamp': '2026-12-24T12:00:02Z',
      'toolCallId': 'call_pending',
      'title': 'run_command',
      'status': 'pending',
    },
  ),
  (
    label: 'local_shell(isRunning)',
    rawEntry: <String, Object?>{
      'id': 'act-local-shell',
      'type': 'local_shell',
      'timestamp': '2026-12-24T12:00:03Z',
      'command': 'sleep 30',
      'isRunning': true,
    },
  ),
  (
    label: 'shell_command(isRunning)',
    rawEntry: <String, Object?>{
      'id': 'act-shell-cmd',
      'type': 'shell_command',
      'timestamp': '2026-12-24T12:00:04Z',
      'command': 'tail -f log',
      'isRunning': true,
    },
  ),
  (
    label: 'assistant_message(isStreaming)',
    rawEntry: <String, Object?>{
      'id': 'act-assistant',
      'type': 'assistant_message',
      'timestamp': '2026-12-24T12:00:05Z',
      'text': 'Partial response...',
      'isStreaming': true,
    },
  ),
  (
    label: 'agent_message(isStreaming)',
    rawEntry: <String, Object?>{
      'id': 'act-agent-msg',
      'type': 'agent_message',
      'timestamp': '2026-12-24T12:00:06Z',
      'text': 'Partial reply...',
      'isStreaming': true,
    },
  ),
  (
    label: 'assistant(isStreaming)',
    rawEntry: <String, Object?>{
      'id': 'act-assistant-short',
      'type': 'assistant',
      'timestamp': '2026-12-24T12:00:07Z',
      'text': 'Streaming...',
      'isStreaming': true,
    },
  ),
  (
    label: 'thought(isStreaming+open)',
    rawEntry: <String, Object?>{
      'id': 'act-thought',
      'type': 'thought',
      'timestamp': '2026-12-24T12:00:08Z',
      'text': 'Reasoning...',
      'startedAt': '2026-12-24T12:00:08Z',
      'isStreaming': true,
    },
  ),
  (
    label: 'agent_thought(open)',
    rawEntry: <String, Object?>{
      'id': 'act-agent-thought',
      'type': 'agent_thought',
      'timestamp': '2026-12-24T12:00:09Z',
      'text': 'Thinking...',
      'startedAt': '2026-12-24T12:00:09Z',
      'isStreaming': true,
    },
  ),
  // Synthetic future active entry types: must be handled structurally without
  // hardcoding every entry type name across 4+ settlement sites.
  (
    label: 'future_async_op(status=in_progress)',
    rawEntry: <String, Object?>{
      'id': 'act-future-status',
      'type': 'future_async_op',
      'timestamp': '2026-12-24T12:00:10Z',
      'status': 'in_progress',
    },
  ),
  (
    label: 'future_background_job(isRunning=true)',
    rawEntry: <String, Object?>{
      'id': 'act-future-running',
      'type': 'future_background_job',
      'timestamp': '2026-12-24T12:00:11Z',
      'isRunning': true,
    },
  ),
  (
    label: 'future_stream(isStreaming=true)',
    rawEntry: <String, Object?>{
      'id': 'act-future-stream',
      'type': 'future_stream',
      'timestamp': '2026-12-24T12:00:12Z',
      'text': 'Chunk...',
      'isStreaming': true,
    },
  ),
];

PdaSessionMirrorStore _seedMirrorWithEntries({
  required String nodeId,
  required String sessionId,
  required String headerStatus,
  required List<Map<String, Object?>> rawEntries,
  bool usageCompactionInProgress = false,
}) {
  final store = PdaSessionMirrorStore();
  store.handleSessionSnapshot(
    HubEnvelope(
      type: HubMessageType.sessionSnapshot,
      nodeId: nodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'seq': 1,
        'header': <String, Object?>{
          'id': sessionId,
          'nodeId': nodeId,
          'title': 'Invariant Session',
          'agentId': 'agy',
          'status': headerStatus,
          'entryCount': rawEntries.length,
        },
        'entries': rawEntries,
        if (usageCompactionInProgress)
          'usage': <String, Object?>{
            'contextUsed': 42000,
            'contextSize': 200000,
            'compactionInProgress': true,
          },
      },
    ),
  );
  return store;
}

Widget _wrapDockTest(Widget child) {
  final base = buildPolyglotTheme(
    brightness: Brightness.dark,
    accentId: 'supernova',
  );
  final surface = PolyglotSurfaceTheme.resolve(
    isRoomMode: true,
    roomStyle: RoomStyle.editorialNight,
    colors: base.extension<PolyglotColors>()!,
  );
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: base.copyWith(
        extensions: <ThemeExtension<dynamic>>[
          base.extension<PolyglotColors>()!,
          surface,
        ],
      ),
      home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: child)),
    ),
  );
}

void main() {
  group('Generic Entry-Type Settlement & Interruptibility Invariants', () {
    const nodeId = kLocalPhoneNodeId;
    const sessionId = 'sess-inv-1';

    test(
      'Invariant 0: Active entry matrix covers every active-capable kKnownTranscriptEntryTypes member plus synthetic future types',
      () {
        final matrixTypes = _buildActiveEntryMatrix()
            .map((m) => m.rawEntry['type'] as String)
            .toSet();
        const staticOnlyTypes = <String>{
          'user_prompt',
          'user',
          'provider_handoff',
          'system',
          'error',
        };
        for (final known in kKnownTranscriptEntryTypes) {
          if (staticOnlyTypes.contains(known)) continue;
          expect(
            matrixTypes.contains(known),
            isTrue,
            reason:
                'Known active-capable entry type "$known" must be exercised by _buildActiveEntryMatrix()',
          );
        }
        // Also verify camelCase `inProgress` status normalization.
        expect(isActiveEntryStatus('inProgress'), isTrue);
        expect(isActiveEntryStatus('in_progress'), isTrue);
      },
    );

    test(
      'Invariant 1: status_update(idle|error) settles ZERO active entries across ALL entry types',
      () {
        final matrix = _buildActiveEntryMatrix();
        for (final terminalStatus in const <String>['idle', 'error']) {
          final store = _seedMirrorWithEntries(
            nodeId: nodeId,
            sessionId: sessionId,
            headerStatus: 'running',
            rawEntries: matrix.map((m) => m.rawEntry).toList(growable: false),
            usageCompactionInProgress: true,
          );

          store.handleSessionDelta(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sessionId,
                'seq': 2,
                'ops': <Object?>[
                  <String, Object?>{
                    'op': 'status_update',
                    'status': terminalStatus,
                  },
                ],
              },
            ),
          );

          final mirror = store.mirrorFor(nodeId, sessionId)!;
          final rt = store.runtimeStateFor(nodeId, sessionId);
          final resolved = store.resolveRunStatus(
            nodeId,
            sessionId,
            isLocal: true,
            isConnected: true,
          );

          for (final entry in mirror.entries) {
            expect(
              isTranscriptEntryActive(entry),
              isFalse,
              reason:
                  'Entry ${entry.id} (${entry.type}) stayed active after status_update($terminalStatus)',
            );
          }
          expect(rt.compactionInProgress, isFalse);
          expect(
            resolved.isActive,
            isFalse,
            reason: 'resolveRunStatus stayed active after status_update($terminalStatus)',
          );

          final compaction = mirror.entries.firstWhere(
            (e) => e.id == 'act-compaction',
          );
          expect(
            compaction.status,
            terminalStatus == 'error' ? 'failed' : 'completed',
          );
        }
      },
    );

    test(
      'Invariant 2: syncHeadersFromInventory settles active->terminal & error transitions while preserving idle-initiated compaction/shell on routine idle->idle broadcasts',
      () {
        final matrix = _buildActiveEntryMatrix();
        // 2a. Active -> terminal (`running -> idle`, `running -> error`) and
        // `idle -> error` MUST settle every active mainline entry.
        for (final transition in const <({String from, String to})>[
          (from: 'running', to: 'idle'),
          (from: 'running', to: 'error'),
          (from: 'idle', to: 'error'),
        ]) {
          final store = _seedMirrorWithEntries(
            nodeId: nodeId,
            sessionId: sessionId,
            headerStatus: transition.from,
            rawEntries: matrix.map((m) => m.rawEntry).toList(growable: false),
            usageCompactionInProgress: true,
          );

          store.syncHeadersFromInventory(nodeId, <HubRemoteSession>[
            HubRemoteSession(
              id: sessionId,
              nodeId: nodeId,
              title: 'Invariant Session',
              agentId: 'agy',
              status: transition.to,
              entryCount: matrix.length,
            ),
          ]);

          final mirror = store.mirrorFor(nodeId, sessionId)!;
          final rt = store.runtimeStateFor(nodeId, sessionId);
          final resolved = store.resolveRunStatus(
            nodeId,
            sessionId,
            isLocal: true,
            isConnected: true,
          );

          for (final entry in mirror.entries) {
            expect(
              isTranscriptEntryActive(entry),
              isFalse,
              reason:
                  'Entry ${entry.id} (${entry.type}) stayed active after syncHeadersFromInventory(${transition.from}->${transition.to})',
            );
          }
          expect(rt.compactionInProgress, isFalse);
          expect(resolved.isActive, isFalse);
        }

        // 2b. Routine `idle -> idle` inventory broadcast MUST NOT clobber an
        // actively running idle-initiated compaction or `!shell` command, while
        // STILL settling stale turn-bound streaming entries on an idle header.
        final idleStore = _seedMirrorWithEntries(
          nodeId: nodeId,
          sessionId: sessionId,
          headerStatus: 'idle',
          rawEntries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'idle-stale-msg-1',
              'type': 'agent_message',
              'timestamp': '2026-12-25T00:00:00Z',
              'text': 'Stale streaming message on idle snapshot',
              'isStreaming': true,
            },
            <String, Object?>{
              'id': 'idle-compact-1',
              'type': 'compaction',
              'timestamp': '2026-12-25T00:00:00Z',
              'status': 'in_progress',
              'trigger': 'manual',
            },
            <String, Object?>{
              'id': 'idle-shell-1',
              'type': 'local_shell',
              'timestamp': '2026-12-25T00:00:01Z',
              'command': 'make test',
              'isRunning': true,
            },
          ],
          usageCompactionInProgress: true,
        );
        idleStore.syncHeadersFromInventory(nodeId, <HubRemoteSession>[
          const HubRemoteSession(
            id: sessionId,
            nodeId: nodeId,
            title: 'Invariant Session',
            agentId: 'agy',
            status: 'idle',
            entryCount: 3,
          ),
        ]);
        final preservedMirror = idleStore.mirrorFor(nodeId, sessionId)!;
        final settledStale = preservedMirror.entries.firstWhere(
          (e) => e.id == 'idle-stale-msg-1',
        );
        final activeCompact = preservedMirror.entries.firstWhere(
          (e) => e.id == 'idle-compact-1',
        );
        final activeShell = preservedMirror.entries.firstWhere(
          (e) => e.id == 'idle-shell-1',
        );
        expect(
          isTranscriptEntryActive(settledStale),
          isFalse,
          reason:
              'Routine idle->idle inventory broadcast must still settle stale streaming turn entries',
        );
        expect(
          isTranscriptEntryActive(activeCompact),
          isTrue,
          reason:
              'Routine idle->idle inventory broadcast must NOT clobber active idle-initiated compaction',
        );
        expect(
          isTranscriptEntryActive(activeShell),
          isTrue,
          reason:
              'Routine idle->idle inventory broadcast must NOT clobber active idle-initiated !shell',
        );
        expect(
          idleStore.runtimeStateFor(nodeId, sessionId).compactionInProgress,
          isTrue,
        );
        expect(
          idleStore
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isTrue,
        );
      },
    );

    test(
      'Invariant 3: LocalSessionStore status_update(idle|error) settles ALL persisted entry types & usage flags',
      () async {
        final matrix = _buildActiveEntryMatrix();
        for (final terminalStatus in const <String>['idle', 'error']) {
          final tmp = Directory.systemTemp.createTempSync(
            'polyglot_inv_store_$terminalStatus',
          );
          addTearDown(() {
            if (tmp.existsSync()) tmp.deleteSync(recursive: true);
          });

          final store = LocalSessionStore(
            sessionsDir: p.join(tmp.path, 'sessions'),
            flushDebounce: Duration.zero,
          );
          store.recordCreatedSession(
            const HubRemoteSession(
              id: sessionId,
              nodeId: nodeId,
              title: 'Local Invariant',
              agentId: 'agy',
              status: 'idle',
              workspacePath: '/tmp/ws',
            ),
          );
          store.ingestEnvelope(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sessionId,
                'seq': 2,
                'ops': <Object?>[
                  for (final item in matrix)
                    <String, Object?>{
                      'op': 'entry_append',
                      'entry': item.rawEntry,
                    },
                  <String, Object?>{
                    'op': 'usage_update',
                    'usage': <String, Object?>{
                      'contextUsed': 50000,
                      'contextSize': 200000,
                      'compactionInProgress': true,
                    },
                  },
                ],
              },
            ),
          );
          store.ingestEnvelope(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sessionId,
                'seq': 3,
                'ops': <Object?>[
                  <String, Object?>{
                    'op': 'status_update',
                    'status': terminalStatus,
                  },
                ],
              },
            ),
          );
          await store.flush();
          store.dispose();

          final reloaded = LocalSessionStore(
            sessionsDir: p.join(tmp.path, 'sessions'),
            flushDebounce: Duration.zero,
          );
          final rec = reloaded.loadAll().single;
          for (final entry in rec.entries) {
            expect(
              isRawTranscriptEntryActive(entry),
              isFalse,
              reason:
                  'Persisted entry ${entry['id']} (${entry['type']}) stayed active after status_update($terminalStatus)',
            );
          }
          expect(isUsageCompactionInProgress(rec.usage), isFalse);
          reloaded.dispose();
        }
      },
    );

    test(
      'Invariant 4: Force-kill & cold restart (toHydratePayload) clears ALL active entries including compaction',
      () async {
        final matrix = _buildActiveEntryMatrix();
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_inv_cold_restore_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final store = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'sessions'),
          flushDebounce: Duration.zero,
        );
        store.recordCreatedSession(
          const HubRemoteSession(
            id: sessionId,
            nodeId: nodeId,
            title: 'Crash Recovery',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/tmp/ws',
          ),
        );
        // Persist mid-compaction / mid-turn WITHOUT any terminal status_update
        // to simulate an abrupt process kill or OOM crash.
        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 2,
              'ops': <Object?>[
                for (final item in matrix)
                  <String, Object?>{
                    'op': 'entry_append',
                    'entry': item.rawEntry,
                  },
                <String, Object?>{
                  'op': 'usage_update',
                  'usage': <String, Object?>{
                    'contextUsed': 99000,
                    'contextSize': 200000,
                    'compactionInProgress': true,
                  },
                },
              ],
            },
          ),
        );
        await store.flush();
        store.dispose();

        // Brand-new store simulating cold app restart.
        final restarted = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'sessions'),
          flushDebounce: Duration.zero,
        );
        final hydrate = restarted.loadAll().single.toHydratePayload();
        final restoredEntries = (hydrate['entries']! as List<Object?>)
            .cast<Map<String, Object?>>();

        expect(restoredEntries, hasLength(matrix.length));
        for (final entry in restoredEntries) {
          expect(
            isRawTranscriptEntryActive(entry),
            isFalse,
            reason:
                'Cold-restored entry ${entry['id']} (${entry['type']}) stayed active across restart',
          );
        }

        final compaction = restoredEntries.firstWhere(
          (e) => e['id'] == 'act-compaction',
        );
        expect(compaction['status'], 'failed');
        expect((compaction['error'] as String?)?.isNotEmpty, isTrue);

        final usage = hydrate['usage'] as Map<String, Object?>?;
        expect(isUsageCompactionInProgress(usage), isFalse);
        restarted.dispose();
      },
    );

    test(
      'Invariant 5: Every active entry type (including idle-header compaction) exposes resolveRunStatus.isActive == true',
      () {
        final matrix = _buildActiveEntryMatrix();
        for (final item in matrix) {
          final store = _seedMirrorWithEntries(
            nodeId: nodeId,
            sessionId: sessionId,
            // Deliberately keep header status == 'idle' to catch the exact bug
            // where idle-initiated compaction hid the Stop button.
            headerStatus: 'idle',
            rawEntries: <Map<String, Object?>>[item.rawEntry],
          );

          final resolved = store.resolveRunStatus(
            nodeId,
            sessionId,
            isLocal: true,
            isConnected: true,
          );
          expect(
            resolved.isActive,
            isTrue,
            reason:
                'Active ${item.label} with idle header MUST expose isActive == true so Stop button is visible',
          );
        }

        // Also verify pure `usage_update(compactionInProgress: true)` with no
        // compaction entry yet still exposes `isActive == true`.
        final usageOnlyStore = _seedMirrorWithEntries(
          nodeId: nodeId,
          sessionId: sessionId,
          headerStatus: 'idle',
          rawEntries: const <Map<String, Object?>>[],
        );
        usageOnlyStore.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'usage_update',
                  'usage': <String, Object?>{
                    'contextUsed': 80000,
                    'contextSize': 200000,
                    'compactionInProgress': true,
                  },
                },
              ],
            },
          ),
        );
        final usageResolved = usageOnlyStore.resolveRunStatus(
          nodeId,
          sessionId,
          isLocal: true,
          isConnected: true,
        );
        expect(usageResolved.isActive, isTrue);
        expect(usageResolved.label, 'Compacting context…');
      },
    );

    testWidgets(
      'Invariant 6: MorphingBubbleDock shows Stop orb during idle-initiated compaction and hides it once settled',
      (tester) async {
        final store = _seedMirrorWithEntries(
          nodeId: nodeId,
          sessionId: sessionId,
          headerStatus: 'idle',
          rawEntries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'cmp-ui-1',
              'type': 'compaction',
              'timestamp': '2026-12-24T12:00:00Z',
              'status': 'in_progress',
              'trigger': 'manual',
            },
          ],
        );

        final textController = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textController.dispose();
          focusNode.dispose();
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
          return _wrapDockTest(
            MorphingBubbleDock(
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
              steerSelected: false,
              hintText: 'Message…',
              voiceSnapshot: PdaVoiceRecordingSnapshot.inactive,
              isVoiceStarting: false,
              isVoicePointerDown: false,
              isVoiceLiveSttReady: false,
              onToggleUiMode: () {},
              onPickAttachment: () {},
              onSend: () {},
              onStop: () => stopClicks++,
              onVoiceCancel: () {},
              onVoiceSend: () {},
              onVoiceLockHandsFree: () {},
              onVoicePointerDown: (_) {},
              onVoicePointerMove: (_) {},
              onVoicePointerUp: (_) {},
              onVoicePointerCancel: (_) {},
            ),
          );
        }

        await tester.pumpWidget(buildDock());
        await tester.pump(const Duration(milliseconds: 350));

        final stopButton = find.byKey(
          const ValueKey<String>('morph-dock-stop-button'),
        );
        expect(
          stopButton,
          findsOneWidget,
          reason: 'Stop orb must be visible during active compaction',
        );

        await tester.tap(stopButton);
        await tester.pump();
        expect(stopClicks, 1);

        // Once settled via status_update(idle), Stop orb disappears.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'idle'},
              ],
            },
          ),
        );
        await tester.pumpWidget(buildDock());
        await tester.pump(const Duration(milliseconds: 350));

        expect(stopButton, findsNothing);
      },
    );

    test(
      'Invariant 7: Failed tool_call with stuck running header & steerPhase settles cleanly on Cancel fallback, status_update, inventory sync, and error snapshot',
      () {
        // Reactive wakeup mirror shape: session stayed `running` (and even
        // `steerPhase: cancelling`) after its `tool_call` already failed.
        PdaSessionMirrorStore seedStuckFailedTool({
          String steerPhase = 'cancelling',
        }) {
          final store = PdaSessionMirrorStore();
          store.handleSessionSnapshot(
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sessionId,
                'seq': 10,
                'header': <String, Object?>{
                  'id': sessionId,
                  'nodeId': nodeId,
                  'title': 'Daemon Wakeup Session',
                  'agentId': 'agy',
                  'status': 'running',
                  'entryCount': 1,
                },
                'steerPhase': steerPhase,
                'entries': <Object?>[
                  <String, Object?>{
                    'id': 'tc-wakeup-failed',
                    'type': 'tool_call',
                    'timestamp': '2026-12-25T00:00:00Z',
                    'toolCallId': 'call_failed',
                    'title': 'run_command',
                    'status': 'failed',
                  },
                ],
              },
            ),
          );
          return store;
        }

        // 7a. Client-side `forceSettleCancelled` immediately unlocks running + steering.
        final s1 = seedStuckFailedTool();
        expect(
          s1
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isTrue,
        );
        s1.forceSettleCancelled(nodeId, sessionId);
        expect(
          s1
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isFalse,
        );
        expect(s1.mirrorFor(nodeId, sessionId)!.header!.status, 'idle');
        expect(s1.runtimeStateFor(nodeId, sessionId).steerPhase, 'idle');
        expect(
          s1.runtimeStateFor(nodeId, sessionId).lastStopReason,
          'cancelled',
        );

        // 7b. `status_update(idle|error)` clears stale `steerPhase` too.
        for (final terminal in const <String>['idle', 'error']) {
          final s2 = seedStuckFailedTool();
          s2.handleSessionDelta(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sessionId,
                'seq': 11,
                'ops': <Object?>[
                  <String, Object?>{'op': 'status_update', 'status': terminal},
                ],
              },
            ),
          );
          expect(
            s2
                .resolveRunStatus(
                  nodeId,
                  sessionId,
                  isLocal: true,
                  isConnected: true,
                )
                .isActive,
            isFalse,
            reason: 'status_update($terminal) must clear steerPhase and unlock',
          );
          expect(s2.runtimeStateFor(nodeId, sessionId).steerPhase, 'idle');
        }

        // 7c. `syncHeadersFromInventory(idle|error)` clears stale `steerPhase`.
        for (final terminal in const <String>['idle', 'error']) {
          final s3 = seedStuckFailedTool();
          s3.syncHeadersFromInventory(nodeId, <HubRemoteSession>[
            HubRemoteSession(
              id: sessionId,
              nodeId: nodeId,
              title: 'Daemon Wakeup Session',
              agentId: 'agy',
              status: terminal,
              entryCount: 1,
            ),
          ]);
          expect(
            s3
                .resolveRunStatus(
                  nodeId,
                  sessionId,
                  isLocal: true,
                  isConnected: true,
                )
                .isActive,
            isFalse,
            reason:
                'syncHeadersFromInventory($terminal) must clear steerPhase and unlock',
          );
          expect(s3.runtimeStateFor(nodeId, sessionId).steerPhase, 'idle');
        }

        // 7d. Error `session.snapshot` settles any lingering active entries & flags.
        final s4 = PdaSessionMirrorStore();
        s4.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 20,
              'header': <String, Object?>{
                'id': sessionId,
                'nodeId': nodeId,
                'title': 'Error Snapshot',
                'agentId': 'agy',
                'status': 'error',
                'entryCount': 2,
              },
              'steerPhase': 'cancelling',
              'usage': <String, Object?>{
                'contextUsed': 40000,
                'contextSize': 200000,
                'compactionInProgress': true,
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'cmp-err',
                  'type': 'compaction',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'status': 'in_progress',
                },
                <String, Object?>{
                  'id': 'tc-err',
                  'type': 'tool_call',
                  'timestamp': '2026-12-25T00:00:01Z',
                  'toolCallId': 'call_err',
                  'title': 'run_command',
                  'status': 'in_progress',
                },
              ],
            },
          ),
        );
        for (final entry in s4.mirrorFor(nodeId, sessionId)!.entries) {
          expect(isTranscriptEntryActive(entry), isFalse);
        }
        expect(s4.runtimeStateFor(nodeId, sessionId).compactionInProgress, isFalse);
        expect(s4.runtimeStateFor(nodeId, sessionId).steerPhase, 'idle');
        expect(
          s4
              .resolveRunStatus(
                nodeId,
                sessionId,
                isLocal: true,
                isConnected: true,
              )
              .isActive,
          isFalse,
        );
      },
    );

    test(
      'Invariant 8: PdaController.cancelTurn bounded watchdog unlocks unresponsive running sessions without cancelling subsequent healthy turns',
      () async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          enableLocalAcpd: false,
          autoReconnect: false,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(milliseconds: 60),
        );
        addTearDown(controller.dispose);

        const targetNode = kLocalPhoneNodeId;
        const stuckSid = 'sess-stuck-failed-tool-1';

        // Seed exact wedged `running` + failed `tool_call` state.
        controller.mirrorsForTesting.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: targetNode,
            payload: <String, Object?>{
              'sessionId': stuckSid,
              'seq': 1,
              'header': <String, Object?>{
                'id': stuckSid,
                'nodeId': targetNode,
                'title': 'Stuck Wakeup',
                'agentId': 'agy',
                'status': 'running',
                'entryCount': 1,
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'tc-1',
                  'type': 'tool_call',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'toolCallId': 'call_1',
                  'title': 'run_command',
                  'status': 'failed',
                },
              ],
            },
          ),
        );
        expect(controller.resolveRunStatus(targetNode, stuckSid).isActive, isTrue);

        // User taps Cancel; backend/network drops the reply completely.
        controller.cancelTurn(targetNode, stuckSid);
        await Future<void>.delayed(const Duration(milliseconds: 140));

        // Watchdog MUST have unlocked the session cleanly.
        expect(
          controller.resolveRunStatus(targetNode, stuckSid).isActive,
          isFalse,
          reason:
              'Unresponsive cancelTurn must force-settle active UI state within cancelRecoveryTimeout',
        );
        expect(
          controller.mirrorsForTesting
              .mirrorFor(targetNode, stuckSid)!
              .header!
              .status,
          'idle',
        );
        expect(
          controller.mirrorsForTesting
              .runtimeStateFor(targetNode, stuckSid)
              .lastStopReason,
          'cancelled',
        );

        // Now verify disarmament: if Cancel settles promptly and a NEW turn
        // starts before `cancelRecoveryTimeout`, the old watchdog MUST NOT
        // spuriously cancel the new turn.
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: targetNode,
            payload: <String, Object?>{
              'sessionId': stuckSid,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'running'},
              ],
            },
          ),
        );
        controller.cancelTurn(targetNode, stuckSid);
        // Backend settles immediately at seq=3, disarming the watchdog.
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: targetNode,
            payload: <String, Object?>{
              'sessionId': stuckSid,
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'idle'},
              ],
            },
          ),
        );
        // New turn starts immediately at seq=4.
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: targetNode,
            payload: <String, Object?>{
              'sessionId': stuckSid,
              'seq': 4,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'running'},
              ],
            },
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(
          controller.resolveRunStatus(targetNode, stuckSid).isActive,
          isTrue,
          reason:
              'Disarmed cancel watchdog must NOT spuriously cancel a subsequent healthy turn',
        );
      },
    );

    test(
      'Invariant 9: Side-branch and detached entries stay isolated from mainline resolveRunStatus & mainline settlement, while cold restore / terminal disconnect settle all entries & branch turnStatus',
      () async {
        final store = _seedMirrorWithEntries(
          nodeId: nodeId,
          sessionId: sessionId,
          headerStatus: 'running',
          rawEntries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'main-tool',
              'type': 'tool_call',
              'timestamp': '2026-12-25T00:00:00Z',
              'toolCallId': 'call_main',
              'title': 'main tool',
              'status': 'in_progress',
            },
            <String, Object?>{
              'id': 'branch-tool',
              'type': 'tool_call',
              'timestamp': '2026-12-25T00:00:01Z',
              'toolCallId': 'call_branch',
              'title': 'branch tool',
              'status': 'in_progress',
              'branchId': 'br_1',
            },
            <String, Object?>{
              'id': 'detached-compact',
              'type': 'compaction',
              'timestamp': '2026-12-25T00:00:02Z',
              'status': 'in_progress',
              'detached': true,
            },
          ],
        );

        // Mainline settles to `idle`: mainline tool settles, side-branch & detached remain untouched.
        store.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'idle'},
              ],
            },
          ),
        );
        final mirror = store.mirrorFor(nodeId, sessionId)!;
        expect(
          isTranscriptEntryActive(
            mirror.entries.firstWhere((e) => e.id == 'main-tool'),
          ),
          isFalse,
        );
        expect(
          isTranscriptEntryActive(
            mirror.entries.firstWhere((e) => e.id == 'branch-tool'),
          ),
          isTrue,
          reason: 'Mainline settlement must NOT clobber active side-branch entry',
        );
        expect(
          isTranscriptEntryActive(
            mirror.entries.firstWhere((e) => e.id == 'detached-compact'),
          ),
          isTrue,
        );
        // Active side-branch & detached entries must NOT hijack mainline resolveRunStatus.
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
        );

        // Cold restore (`toHydratePayload`) and `settleSessionAsTerminal` MUST
        // settle side-branch & detached entries AND reset running `sideBranches`.
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_inv_branch_cold_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final localStore = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'sessions'),
          flushDebounce: Duration.zero,
        );
        localStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sessionId,
              'seq': 5,
              'header': <String, Object?>{
                'id': sessionId,
                'nodeId': nodeId,
                'title': 'Branch Cold Restore',
                'agentId': 'agy',
                'status': 'running',
              },
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br_1',
                  'anchorEntryId': 'u1',
                  'agentProfileId': 'agy',
                  'status': 'active',
                  'turnStatus': 'running',
                },
              ],
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'br-msg',
                  'type': 'assistant_message',
                  'timestamp': '2026-12-25T00:00:01Z',
                  'text': 'branch streaming',
                  'isStreaming': true,
                  'branchId': 'br_1',
                },
              ],
            },
          ),
        );
        await localStore.flush();
        final hydrate = localStore.loadAll().single.toHydratePayload();
        final hydratedEntries = (hydrate['entries']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(isRawTranscriptEntryActive(hydratedEntries.single), isFalse);
        final hydratedBranches = (hydrate['sideBranches']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(hydratedBranches.single['turnStatus'], 'idle');

        localStore.settleSessionAsTerminal(sessionId, failed: true);
        await localStore.flush();
        final settledRec = localStore.loadAll().single;
        expect(isRawTranscriptEntryActive(settledRec.entries.single), isFalse);
        expect(settledRec.sideBranches.single['turnStatus'], 'idle');
        localStore.dispose();
      },
    );

    test(
      'Invariant 10: Local cancel watchdog settles LocalAcpdService.localNode.sessions & L1 keep-alive, and usage_update compaction lifecycle does not leak _busySessionIds',
      () async {
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_inv_local_watchdog_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        const sid = 'sess-local-wd-1';
        final localService = LocalAcpdService(
          supportDirProvider: () async => tmp,
          idleDisconnectTimeout: const Duration(milliseconds: 50),
          testEngineEvents: events.stream,
          testEnvelopeSender: sent.add,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: 'This Phone',
            kind: 'mobile_local',
            platform: 'android',
            status: 'online',
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: sid,
                nodeId: kLocalPhoneNodeId,
                title: 'Local Stuck',
                agentId: 'agy',
                status: 'running',
                entryCount: 1,
              ),
            ],
          ),
        );
        final keepAlive = PdaKeepAliveCoordinator();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localService,
          keepAliveCoordinator: keepAlive,
          autoReconnect: false,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(milliseconds: 50),
        );
        addTearDown(() {
          controller.dispose();
          keepAlive.dispose();
        });

        controller.mirrorsForTesting.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 1,
              'header': <String, Object?>{
                'id': sid,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Local Stuck',
                'agentId': 'agy',
                'status': 'running',
                'entryCount': 1,
              },
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-1',
                  'title': 'daemon',
                  'kind': 'daemon',
                  'status': 'running',
                },
              ],
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'tc-local-1',
                  'type': 'tool_call',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'toolCallId': 'call_1',
                  'title': 'run_command',
                  'status': 'failed',
                },
              ],
            },
          ),
        );
        expect(keepAlive.hasActiveWork, isTrue);

        // Cancel with no backend reply -> watchdog must disconnect, settle
        // localNode header to `idle`, clear backgroundTasks, and release keepAlive.
        controller.cancelTurn(kLocalPhoneNodeId, sid);
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(
          localService.localNode!.sessions.single.status,
          'idle',
          reason:
              'Local cancel watchdog must update localNode.sessions status back to idle',
        );
        expect(
          controller.mirrorsForTesting
              .runtimeStateFor(kLocalPhoneNodeId, sid)
              .backgroundTasks,
          isEmpty,
        );
        expect(keepAlive.hasActiveWork, isFalse);

        // Now verify `LocalAcpdService` idle-initiated compaction via
        // `usage_update(compactionInProgress: true -> false)` blocks idle
        // disconnect while compacting and arms it cleanly once finished.
        sent.clear();
        events.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sid,
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{
                  'contextUsed': 90000,
                  'contextSize': 200000,
                  'compactionInProgress': true,
                },
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
          reason: 'Must not idle-disconnect while compactionInProgress is true',
        );

        events.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': sid,
            'seq': 3,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{
                  'contextUsed': 20000,
                  'contextSize': 200000,
                  'compactionInProgress': false,
                },
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          hasLength(1),
          reason:
              'Once compactionInProgress transitions false, idle-disconnect must fire without leaking _busySessionIds',
        );
      },
    );

    test(
      'Invariant 11: Inventory flush disarms cancel watchdog, dispose with armed watchdog is safe, and LocalSessionStore settles error snapshot & agent_thought finalize',
      () async {
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          enableLocalAcpd: false,
          autoReconnect: false,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(milliseconds: 60),
        );

        const targetNode = kLocalPhoneNodeId;
        const sid = 'sess-inv-disarm';
        controller.mirrorsForTesting.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: targetNode,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 1,
              'header': <String, Object?>{
                'id': sid,
                'nodeId': targetNode,
                'title': 'Inventory Disarm Session',
                'agentId': 'agy',
                'status': 'running',
                'entryCount': 0,
              },
              'entries': const <Object?>[],
            },
          ),
        );
        expect(controller.resolveRunStatus(targetNode, sid).isActive, isTrue);
        controller.cancelTurn(targetNode, sid);
        // Settle via `node.inventory` (emits `event.sessionId == null`).
        controller.mirrorsForTesting.syncHeadersFromInventory(
          targetNode,
          const <HubRemoteSession>[
            HubRemoteSession(
              id: sid,
              nodeId: targetNode,
              title: 'Inventory Disarm Session',
              agentId: 'agy',
              status: 'idle',
              entryCount: 0,
            ),
          ],
        );
        expect(controller.resolveRunStatus(targetNode, sid).isActive, isFalse);
        // Immediately start a new turn before `cancelRecoveryTimeout`.
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: targetNode,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'status_update', 'status': 'running'},
              ],
            },
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(
          controller.resolveRunStatus(targetNode, sid).isActive,
          isTrue,
          reason:
              'Inventory-driven settlement (sessionId == null) must disarm the armed cancel watchdog',
        );

        // Arm another watchdog and dispose immediately; must not throw after timeout.
        controller.cancelTurn(targetNode, sid);
        controller.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 90));

        // Verify LocalSessionStore settles error snapshots and `agent_thought` entry_finalize.
        final tmp = Directory.systemTemp.createTempSync(
          'polyglot_inv_err_snap_',
        );
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final localStore = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'sessions'),
          flushDebounce: Duration.zero,
        );
        localStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-err-snap',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-err-snap',
                'nodeId': nodeId,
                'title': 'Error Snap',
                'agentId': 'agy',
                'status': 'error',
              },
              'usage': <String, Object?>{'compactionInProgress': true},
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'cmp-e',
                  'type': 'compaction',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'status': 'in_progress',
                },
              ],
            },
          ),
        );
        localStore.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-err-snap',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'th-1',
                    'type': 'agent_thought',
                    'timestamp': '2026-12-25T00:00:01Z',
                    'text': 'thinking...',
                    'startedAt': '2026-12-25T00:00:01Z',
                    'isStreaming': true,
                  },
                },
                <String, Object?>{
                  'op': 'entry_finalize',
                  'entryId': 'th-1',
                },
              ],
            },
          ),
        );
        await localStore.flush();
        final rec = localStore.loadAll().single;
        expect(isUsageCompactionInProgress(rec.usage), isFalse);
        for (final entry in rec.entries) {
          expect(isRawTranscriptEntryActive(entry), isFalse);
        }
        localStore.dispose();
      },
    );

    test(
      'Invariant 12: cancelled/case-variant status_update resets activityState, '
      'standalone usage_update compaction triggers structural keep-alive, '
      'compaction entry_finalize clears mirror & LocalAcpdService tracking, '
      'and forceSettleCancelled / _markLocalNodeSessionIdle clear pending approvals',
      () async {
        // 12a. status_update with 'cancelled' / 'canceled' / 'IDLE' / 'ERROR'
        // without explicit `activityState` MUST clear `activityState` so
        // `resolveRunStatus().isActive` becomes false (no stuck Stop orb).
        for (final terminalStatus in const <String>[
          'cancelled',
          'canceled',
          'IDLE',
          'ERROR',
        ]) {
          final mirror = PdaSessionMirrorStore();
          final sid = 'sess-term-$terminalStatus';
          mirror.handleSessionSnapshot(
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sid,
                'seq': 1,
                'activityState': 'working',
                'header': <String, Object?>{
                  'id': sid,
                  'nodeId': nodeId,
                  'title': 'Terminal Test',
                  'agentId': 'agy',
                  'status': 'running',
                },
                'entries': <Object?>[
                  <String, Object?>{
                    'id': 'cmp-1',
                    'type': 'compaction',
                    'timestamp': '2026-12-25T00:00:00Z',
                    'status': 'in_progress',
                  },
                ],
              },
            ),
          );
          expect(
            mirror
                .resolveRunStatus(
                  nodeId,
                  sid,
                  isConnected: true,
                  isLocal: false,
                )
                .isActive,
            isTrue,
          );
          mirror.handleSessionDelta(
            HubEnvelope(
              type: HubMessageType.sessionDelta,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sid,
                'seq': 2,
                'ops': <Object?>[
                  <String, Object?>{
                    'op': 'status_update',
                    'status': terminalStatus,
                  },
                ],
              },
            ),
          );
          final resolved = mirror.resolveRunStatus(
            nodeId,
            sid,
            isConnected: true,
            isLocal: false,
          );
          expect(
            resolved.isActive,
            isFalse,
            reason:
                'status_update("$terminalStatus") without activityState must clear working activityState',
          );
          expect(
            mirror.runtimeStateFor(nodeId, sid).compactionInProgress,
            isFalse,
          );
          mirror.dispose();
        }

        // 12b. Standalone `usage_update` toggling `compactionInProgress` MUST
        // emit structural events so L1 keep-alive tracks false -> true -> false,
        // and a detached compaction entry_append must NOT clobber active mainline
        // compaction; `entry_finalize` on a mainline compaction entry clears it.
        final keepAlive = PdaKeepAliveCoordinator();
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          keepAliveCoordinator: keepAlive,
          enableLocalAcpd: false,
          autoReconnect: false,
          streamingCoalesceWindow: Duration.zero,
          cancelRecoveryTimeout: const Duration(milliseconds: 60),
        );
        addTearDown(() {
          keepAlive.dispose();
        });
        const sidCompact = 'sess-usage-keepalive';
        controller.mirrorsForTesting.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sidCompact,
              'seq': 1,
              'header': <String, Object?>{
                'id': sidCompact,
                'nodeId': kLocalPhoneNodeId,
                'title': 'Usage KeepAlive',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );
        expect(keepAlive.hasActiveWork, isFalse);

        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sidCompact,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'usage_update',
                  'usage': <String, Object?>{'compactionInProgress': true},
                },
              ],
            },
          ),
        );
        expect(
          keepAlive.hasActiveWork,
          isTrue,
          reason:
              'Standalone usage_update(compactionInProgress: true) must trigger structural keep-alive sync',
        );

        // Detached compaction append must NOT overwrite active mainline compaction.
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sidCompact,
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'cmp-detached',
                    'type': 'compaction',
                    'timestamp': '2026-12-25T00:00:01Z',
                    'status': 'completed',
                    'detached': true,
                  },
                },
              ],
            },
          ),
        );
        expect(
          controller.mirrorsForTesting
              .runtimeStateFor(kLocalPhoneNodeId, sidCompact)
              .compactionInProgress,
          isTrue,
        );

        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sidCompact,
              'seq': 4,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'usage_update',
                  'usage': <String, Object?>{'compactionInProgress': false},
                },
              ],
            },
          ),
        );
        expect(
          keepAlive.hasActiveWork,
          isFalse,
          reason:
              'Standalone usage_update(compactionInProgress: false) must release keep-alive',
        );

        // Mainline compaction entry_append followed by entry_finalize must clear compactionInProgress.
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sidCompact,
              'seq': 5,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'cmp-main-fin',
                    'type': 'compaction',
                    'timestamp': '2026-12-25T00:00:02Z',
                    'status': 'in_progress',
                  },
                },
              ],
            },
          ),
        );
        expect(keepAlive.hasActiveWork, isTrue);
        controller.mirrorsForTesting.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': sidCompact,
              'seq': 6,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_finalize',
                  'entryId': 'cmp-main-fin',
                },
              ],
            },
          ),
        );
        expect(
          controller.mirrorsForTesting
              .runtimeStateFor(kLocalPhoneNodeId, sidCompact)
              .compactionInProgress,
          isFalse,
        );
        expect(keepAlive.hasActiveWork, isFalse);

        // 12c. `syncHeadersFromInventory` settles `cancelled` with failed mode,
        // and `forceSettleCancelled` clears `pendingApprovals` so resolveRunStatus is idle.
        controller.mirrorsForTesting.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-inv-cancel',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-inv-cancel',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Inv Cancel',
                'agentId': 'agy',
                'status': 'running',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'cmp-ic',
                  'type': 'compaction',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'status': 'in_progress',
                },
              ],
              'pendingApprovals': <Object?>[
                <String, Object?>{
                  'approvalId': 'ap-1',
                  'sessionId': 'sess-inv-cancel',
                  'title': 'Approve?',
                  'kind': 'permission',
                  'options': const <Object?>[],
                },
              ],
            },
          ),
        );
        controller.mirrorsForTesting.syncHeadersFromInventory(
          kLocalPhoneNodeId,
          <HubRemoteSession>[
            const HubRemoteSession(
              id: 'sess-inv-cancel',
              nodeId: kLocalPhoneNodeId,
              title: 'Inv Cancel',
              agentId: 'agy',
              status: 'cancelled',
            ),
          ],
        );
        expect(
          controller.mirrorsForTesting
              .mirrorFor(kLocalPhoneNodeId, 'sess-inv-cancel')!
              .entries
              .single
              .status,
          'failed',
        );
        controller.mirrorsForTesting.forceSettleCancelled(
          kLocalPhoneNodeId,
          'sess-inv-cancel',
          clearDetachedTasks: true,
        );
        expect(
          controller.mirrorsForTesting
              .mirrorFor(kLocalPhoneNodeId, 'sess-inv-cancel')!
              .pendingApprovals,
          isEmpty,
        );
        expect(
          controller.resolveRunStatus(kLocalPhoneNodeId, 'sess-inv-cancel').phase,
          PdaRunPhase.idle,
        );
        controller.dispose();

        // 12d. LocalAcpdService clears `_compactingSessionIds` on compaction `entry_finalize`
        // AND recomputes `localNode.pendingApprovalCount` on `settlePersistedSessionAsInterrupted`.
        final tmp = Directory.systemTemp.createTempSync('polyglot_inv12_acpd_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sent = <HubEnvelope>[];
        final engineEvents = StreamController<Map<String, Object?>>.broadcast();
        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          idleDisconnectTimeout: const Duration(milliseconds: 50),
          sessionStore: LocalSessionStore(
            sessionsDir: p.join(tmp.path, 'sessions'),
            flushDebounce: Duration.zero,
          ),
          testEngineEvents: engineEvents.stream,
          testEnvelopeSender: sent.add,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: 'This Phone',
            kind: 'mobile_local',
            platform: 'android',
            status: 'online',
            pendingApprovalCount: 1,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-local-fin',
                nodeId: kLocalPhoneNodeId,
                title: 'Local Finalize',
                agentId: 'agy',
                status: 'needs_permission',
                hasPendingPermission: true,
              ),
            ],
          ),
        );
        engineEvents.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-local-fin',
            'seq': 1,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'cmp-loc-1',
                  'type': 'compaction',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'status': 'in_progress',
                },
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
          reason:
              'Active compaction entry must block idle disconnect while in_progress',
        );

        engineEvents.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-local-fin',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_finalize',
                'entryId': 'cmp-loc-1',
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          hasLength(1),
          reason:
              'Compaction entry_finalize must release _compactingSessionIds and fire idle disconnect',
        );

        localAcpd.settlePersistedSessionAsInterrupted('sess-local-fin');
        expect(localAcpd.localNode!.pendingApprovalCount, 0);
        expect(localAcpd.localNode!.sessions.single.status, 'idle');
        localAcpd.dispose();
        await engineEvents.close();
      },
    );

    test(
      'Invariant 13: error/cancelled snapshot clears stale active activityState, '
      'sibling pendingApprovalCount is preserved on _markLocalNodeSessionIdle, '
      'and token-only usage_update preserves active local compaction',
      () async {
        // 13a. Snapshot with status='error' or 'cancelled' + stale activityState='working'
        // MUST settle activityState so resolveRunStatus().isActive == false.
        for (final status in const <String>['error', 'cancelled']) {
          final mirror = PdaSessionMirrorStore();
          final sid = 'sess-snap-stale-$status';
          mirror.handleSessionSnapshot(
            HubEnvelope(
              type: HubMessageType.sessionSnapshot,
              nodeId: nodeId,
              payload: <String, Object?>{
                'sessionId': sid,
                'seq': 1,
                'activityState': 'working',
                'header': <String, Object?>{
                  'id': sid,
                  'nodeId': nodeId,
                  'title': 'Stale Activity Snapshot',
                  'agentId': 'agy',
                  'status': status,
                },
                'entries': <Object?>[
                  <String, Object?>{
                    'id': 'cmp-stale',
                    'type': 'compaction',
                    'timestamp': '2026-12-25T00:00:00Z',
                    'status': 'in_progress',
                  },
                ],
              },
            ),
          );
          final resolved = mirror.resolveRunStatus(
            nodeId,
            sid,
            isConnected: true,
            isLocal: false,
          );
          expect(
            resolved.isActive,
            isFalse,
            reason:
                '$status snapshot with stale working activityState must not remain active',
          );
          expect(
            mirror.mirrorFor(nodeId, sid)!.entries.single.status,
            'failed',
          );
          mirror.dispose();
        }

        // 13b. Settling Session B to idle preserves sibling Session A's pendingApprovalCount,
        // and a token-only usage_update without `compactionInProgress` preserves active compaction.
        final tmp = Directory.systemTemp.createTempSync('polyglot_inv13_acpd_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sent = <HubEnvelope>[];
        final engineEvents = StreamController<Map<String, Object?>>.broadcast();
        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          idleDisconnectTimeout: const Duration(milliseconds: 50),
          sessionStore: LocalSessionStore(
            sessionsDir: p.join(tmp.path, 'sessions'),
            flushDebounce: Duration.zero,
          ),
          testEngineEvents: engineEvents.stream,
          testEnvelopeSender: sent.add,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: 'This Phone',
            kind: 'mobile_local',
            platform: 'android',
            status: 'online',
            pendingApprovalCount: 1,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-sibling-perm',
                nodeId: kLocalPhoneNodeId,
                title: 'Sibling Permission',
                agentId: 'agy',
                status: 'needs_permission',
                hasPendingPermission: true,
              ),
              HubRemoteSession(
                id: 'sess-target-compact',
                nodeId: kLocalPhoneNodeId,
                title: 'Target Compact',
                agentId: 'agy',
                status: 'running',
              ),
            ],
          ),
        );

        // Start active mainline compaction on sess-target-compact, then send a
        // token-only usage_update (omitting compactionInProgress): must NOT idle-disconnect.
        engineEvents.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-target-compact',
            'seq': 1,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'cmp-tok-1',
                  'type': 'compaction',
                  'timestamp': '2026-12-25T00:00:00Z',
                  'status': 'in_progress',
                },
              },
            ],
          },
        });
        engineEvents.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-target-compact',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{'contextUsed': 42000},
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
          reason:
              'Token-only usage_update omitting compactionInProgress must not prematurely clear compaction guard',
        );

        // Settling sess-target-compact must preserve sibling sess-sibling-perm's pendingApprovalCount == 1.
        localAcpd.settlePersistedSessionAsInterrupted('sess-target-compact');
        expect(localAcpd.localNode!.pendingApprovalCount, 1);
        expect(
          localAcpd.localNode!.sessions
              .firstWhere((s) => s.id == 'sess-target-compact')
              .status,
          'idle',
        );
        localAcpd.dispose();
        await engineEvents.close();
      },
    );

    test(
      'Invariant 14: token-only usage_update preserves mirror compactionInProgress, '
      'snake_case compaction_in_progress is honored, terminal snapshots/status_update '
      'clear LocalAcpdService _steerSessionIds/_busySessionIds, and inventory idle->cancelled settles',
      () async {
        // 14a. Mirror preserves compactionInProgress on token-only usage_update,
        // honors snake_case compaction_in_progress, and settles idle->cancelled via inventory.
        final mirror = PdaSessionMirrorStore();
        const sid = 'sess-inv14-mirror';
        mirror.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 1,
              'header': <String, Object?>{
                'id': sid,
                'nodeId': nodeId,
                'title': 'Inv14 Mirror',
                'agentId': 'agy',
                'status': 'idle',
              },
              'usage': <String, Object?>{'compaction_in_progress': true},
              'entries': const <Object?>[],
            },
          ),
        );
        expect(mirror.runtimeStateFor(nodeId, sid).compactionInProgress, isTrue);

        // Token-only usage_update omitting compaction flag must preserve compactionInProgress.
        mirror.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'usage_update',
                  'usage': <String, Object?>{'contextUsed': 50000},
                },
              ],
            },
          ),
        );
        expect(
          mirror.runtimeStateFor(nodeId, sid).compactionInProgress,
          isTrue,
          reason:
              'Token-only usage_update must preserve mirror compactionInProgress',
        );
        expect(
          mirror.resolveRunStatus(nodeId, sid, isConnected: true, isLocal: false).isActive,
          isTrue,
        );

        // Inventory idle -> cancelled MUST settle idle-initiated compaction.
        mirror.syncHeadersFromInventory(nodeId, <HubRemoteSession>[
          const HubRemoteSession(
            id: sid,
            nodeId: nodeId,
            title: 'Inv14 Mirror',
            agentId: 'agy',
            status: 'cancelled',
          ),
        ]);
        expect(mirror.runtimeStateFor(nodeId, sid).compactionInProgress, isFalse);
        expect(
          mirror.resolveRunStatus(nodeId, sid, isConnected: true, isLocal: false).isActive,
          isFalse,
        );

        // status_update with terminal status + stale working activityState forces idle/error.
        mirror.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: nodeId,
            payload: <String, Object?>{
              'sessionId': sid,
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'cancelled',
                  'activityState': 'working',
                },
              ],
            },
          ),
        );
        expect(
          mirror.resolveRunStatus(nodeId, sid, isConnected: true, isLocal: false).isActive,
          isFalse,
        );
        mirror.dispose();

        // 14b. LocalAcpdService: snake_case compaction_in_progress blocks idle disconnect,
        // and terminal status_update / failed snapshot clears _steerSessionIds & _busySessionIds.
        final tmp = Directory.systemTemp.createTempSync('polyglot_inv14_acpd_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tmp,
          nativeLibDirProvider: () async => '',
          idleDisconnectTimeout: const Duration(milliseconds: 50),
          sessionStore: LocalSessionStore(
            sessionsDir: p.join(tmp.path, 'sessions'),
            flushDebounce: Duration.zero,
          ),
          testEngineEvents: events.stream,
          testEnvelopeSender: sent.add,
        );

        events.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-snake',
            'seq': 1,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'usage_update',
                'usage': <String, Object?>{'compaction_in_progress': true},
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
          reason:
              'snake_case compaction_in_progress: true must block idle disconnect',
        );

        events.add(<String, Object?>{
          'type': HubMessageType.sessionDelta,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-snake',
            'seq': 2,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'steer_state_update',
                'phase': 'cancelling',
              },
              <String, Object?>{
                'op': 'status_update',
                'status': 'idle',
                'activityState': 'working',
              },
            ],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          hasLength(1),
          reason:
              'Terminal status_update must clear _steerSessionIds/_busySessionIds/_compactingSessionIds and fire idle disconnect',
        );

        // Failed terminal snapshot with stale working activityState & steerPhase must still arm idle disconnect.
        sent.clear();
        events.add(<String, Object?>{
          'type': HubMessageType.sessionSnapshot,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-fail-snap',
            'seq': 1,
            'header': <String, Object?>{
              'id': 'sess-fail-snap',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Running',
              'agentId': 'agy',
              'status': 'running',
            },
            'entries': const <Object?>[],
          },
        });
        events.add(<String, Object?>{
          'type': HubMessageType.sessionSnapshot,
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-fail-snap',
            'seq': 2,
            'activityState': 'working',
            'steerPhase': 'cancelling',
            'header': <String, Object?>{
              'id': 'sess-fail-snap',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Failed Snap',
              'agentId': 'agy',
              'status': 'error',
            },
            'entries': const <Object?>[],
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          hasLength(1),
          reason:
              'Failed terminal snapshot with stale working/steer must clear guards and fire idle disconnect',
        );

        localAcpd.dispose();
        await events.close();
      },
    );
  });
}
