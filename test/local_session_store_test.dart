import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_store.dart';
import 'package:polyglot_mobile/state/pda_self_updater.dart';

void main() {
  group('LocalSessionStore', () {
    test(
      'persists created sessions, streaming deltas, affinities, and settles on cold hydrate',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_sess_store_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final store = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );

        store.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-alpha',
            nodeId: kLocalPhoneNodeId,
            title: 'Local AGY Chat',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace/demo',
            projectId: 'proj-1',
          ),
          bypassPermissions: true,
        );

        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-alpha',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'u1',
                    'type': 'user_prompt',
                    'timestamp': '2026-12-21T10:00:00Z',
                    'text': 'Check status',
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'a1',
                    'type': 'assistant_message',
                    'timestamp': '2026-12-21T10:00:01Z',
                    'text': 'Hello ',
                    'isStreaming': true,
                  },
                },
                <String, Object?>{
                  'op': 'text_append',
                  'entryId': 'a1',
                  'field': 'text',
                  'delta': 'from phone!',
                  'isStreaming': true,
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc1',
                    'type': 'tool_call',
                    'timestamp': '2026-12-21T10:00:02Z',
                    'toolCallId': 'call_1',
                    'title': 'bash',
                    'status': 'in_progress',
                  },
                },
                <String, Object?>{
                  'op': 'affinities_replace',
                  'providerAffinities': <String, Object?>{
                    'agy': <String, Object?>{
                      'providerId': 'agy',
                      'acpSessionId': 'acp-1234',
                    },
                  },
                },
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': <Object?>[
                    <String, Object?>{'id': 'q1', 'text': 'Next step'},
                  ],
                  'isPaused': false,
                },
              ],
            },
          ),
        );
        await store.flush();
        store.dispose();

        // Reload in a brand-new store simulating an app restart / APK upgrade.
        final reloaded = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        final all = reloaded.loadAll();
        expect(all, hasLength(1));

        final hydrate = all.single.toHydratePayload();
        expect(hydrate['sessionId'], 'sess-alpha');
        expect(hydrate['agentId'], 'agy');
        expect(hydrate['workspacePath'], '/workspace/demo');
        expect(hydrate['bypassPermissions'], isTrue);
        expect(hydrate['initialSeq'], 2);

        final affinities = hydrate['providerAffinities']! as Map;
        expect((affinities['agy'] as Map)['acpSessionId'], 'acp-1234');

        // Queued prompts are restored paused with reason 'restored'.
        expect(hydrate['isQueuePaused'], isTrue);
        expect(hydrate['queuePauseReason'], 'restored');

        // Streaming assistant message & in-progress tool are settled cleanly.
        final entries = (hydrate['entries']! as List).cast<Map<String, Object?>>();
        expect(entries, hasLength(3));
        expect(entries[1]['text'], 'Hello from phone!');
        expect(entries[1]['isStreaming'], isFalse);
        expect(entries[2]['status'], 'failed');

        reloaded.deleteSession('sess-alpha');
        await reloaded.flush();
        expect(reloaded.loadAll(), isEmpty);
        reloaded.dispose();
      },
    );

    test('sanitizes unsafe session IDs against path traversal', () {
      expect(
        LocalSessionStore.safeFileNameForSession('sess_abc-123'),
        'sess_abc-123.json',
      );
      final traversal = LocalSessionStore.safeFileNameForSession(
        '../../etc/passwd',
      );
      expect(traversal.contains('/'), isFalse);
      expect(traversal.contains('..'), isFalse);
      expect(traversal.endsWith('.json'), isTrue);
    });

    test(
      'normalizes execute tool_call command and output on delta ingestion, disk reload, and cold hydration',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_tool_norm_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final sessionsDir = p.join(tmp.path, 'local_sessions');
        final store = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
        );

        store.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-norm-1',
            nodeId: kLocalPhoneNodeId,
            title: 'Tool Normalization',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace',
          ),
        );

        store.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-norm-1',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-1',
                    'type': 'tool_call',
                    'toolCallId': 'call_1',
                    'kind': 'execute',
                    'title': 'bash',
                    'status': 'in_progress',
                    'rawInput': <String, Object?>{
                      'CommandLine': 'git log -n 3 --oneline',
                    },
                  },
                },
                <String, Object?>{
                  'op': 'tool_call_patch',
                  'toolCallId': 'call_1',
                  'status': 'completed',
                  'rawOutput': <String, Object?>{
                    'stdout': 'abc1234 fix(mobile): normalize tool calls\n',
                    'exitCode': 0,
                  },
                },
                <String, Object?>{
                  'op': 'entry_append',
                  'entry': <String, Object?>{
                    'id': 'tc-2',
                    'type': 'tool_call',
                    'toolCallId': 'call_2',
                    'kind': 'execute',
                    'title': 'uname -a',
                    'status': 'completed',
                    'content': <Object?>[
                      <String, Object?>{
                        'type': 'content',
                        'content': <String, Object?>{
                          'type': 'text',
                          'text': 'Linux localhost aarch64',
                        },
                      },
                    ],
                  },
                },
              ],
            },
          ),
        );
        await store.flush();
        store.dispose();

        // Write a legacy persisted session JSON lacking top-level command/output.
        final legacyFile = File(p.join(sessionsDir, 'sess-legacy-raw.json'));
        legacyFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'sessionId': 'sess-legacy-raw',
            'agentId': 'agy',
            'title': 'Legacy Raw',
            'entries': <Object?>[
              <String, Object?>{
                'id': 'tc-old',
                'type': 'tool_call',
                'toolCallId': 'call_old',
                'kind': 'execute',
                'title': 'bash',
                'status': 'completed',
                'rawInput': <String, Object?>{'cmd': 'pwd'},
                'rawOutput': <String, Object?>{'output': '/workspace\n'},
              },
            ],
          }),
        );

        // Reload in a brand-new LocalSessionStore simulating restart.
        final reloaded = LocalSessionStore(
          sessionsDir: sessionsDir,
          flushDebounce: Duration.zero,
        );
        reloaded.loadAll();

        final normHydrate = reloaded.records['sess-norm-1']!.toHydratePayload();
        final normEntries =
            (normHydrate['entries']! as List).cast<Map<String, Object?>>();
        expect(normEntries[0]['command'], 'git log -n 3 --oneline');
        expect(
          normEntries[0]['output'],
          'abc1234 fix(mobile): normalize tool calls\n',
        );
        // Title-only execute rows without rawInput keep command null (UI handles title fallback).
        expect(normEntries[1]['command'], isNull);
        expect(normEntries[1]['output'], 'Linux localhost aarch64');

        // HubRemoteTranscriptEntry deserialization from hydrated entries has parity.
        final hydratedEntry0 = HubRemoteTranscriptEntry.fromJson(normEntries[0]);
        expect(hydratedEntry0.command, 'git log -n 3 --oneline');
        expect(
          hydratedEntry0.output,
          'abc1234 fix(mobile): normalize tool calls\n',
        );

        final legacyHydrate =
            reloaded.records['sess-legacy-raw']!.toHydratePayload();
        final legacyEntry =
            ((legacyHydrate['entries']! as List).single! as Map<String, Object?>);
        expect(legacyEntry['command'], 'pwd');
        expect(legacyEntry['output'], '/workspace\n');

        // tool_output_append targeting field='output' must not double-append.
        reloaded.ingestEnvelope(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-norm-1',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'tool_output_append',
                  'entryId': 'tc-2',
                  'field': 'output',
                  'delta': '\nextra line',
                },
              ],
            },
          ),
        );
        final afterAppend = reloaded.records['sess-norm-1']!.entries[1];
        expect(afterAppend['output'], 'Linux localhost aarch64\nextra line');

        reloaded.dispose();
      },
    );
  });

  group('LocalAcpdService cold-resume hydration', () {
    test(
      'init replays persisted local sessions via session.hydrate and restores localNode list',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_hydrate_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // Pre-populate a persisted local session on disk.
        final preStore = LocalSessionStore(
          sessionsDir: p.join(tmp.path, 'local_sessions'),
          flushDebounce: Duration.zero,
        );
        preStore.recordCreatedSession(
          const HubRemoteSession(
            id: 'sess-restored-1',
            nodeId: kLocalPhoneNodeId,
            title: 'Previous Mobile Chat',
            agentId: 'agy',
            status: 'idle',
            workspacePath: '/workspace',
          ),
          bypassPermissions: true,
        );
        await preStore.flush();
        preStore.dispose();

        final events = StreamController<Map<String, Object?>>.broadcast();
        final sent = <HubEnvelope>[];
        late final LocalAcpdService svc;
        svc = LocalAcpdService(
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
            sent.add(env);
            if (env.type == LocalHubMessageType.sessionHydrate) {
              scheduleMicrotask(() {
                events.add(<String, Object?>{
                  'version': 1,
                  'id': 'ack-hydrate-1',
                  'type': HubMessageType.ack,
                  'nodeId': kLocalPhoneNodeId,
                  'correlationId': env.id,
                  'payload': <String, Object?>{
                    'ok': true,
                    'detail': 'session_hydrated',
                    'session': <String, Object?>{
                      'id': env.payload['sessionId'],
                      'nodeId': kLocalPhoneNodeId,
                      'title': env.payload['title'],
                      'agentId': env.payload['agentId'],
                      'status': 'idle',
                      'workspacePath': env.payload['workspacePath'],
                    },
                  },
                });
              });
            }
          },
        );

        await svc.init();

        expect(
          sent.any((e) => e.type == LocalHubMessageType.sessionHydrate),
          isTrue,
        );
        expect(svc.localNode?.sessions, hasLength(1));
        expect(svc.localNode?.sessions.single.id, 'sess-restored-1');
        expect(svc.localNode?.sessions.single.title, 'Previous Mobile Chat');

        svc.dispose();
        await events.close();
      },
    );
  });

  group('PdaSelfUpdater cached APK reuse', () {
    test(
      'reuses SHA-256 verified cached APK after process restart without re-downloading',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_upd_cache_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final apkBytes = utf8.encode('FAKE-SIGNED-APK-PAYLOAD-1006');
        final apkSha = sha256.convert(apkBytes).toString();
        var apkDownloads = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path == '/version.json') {
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(<String, Object?>{
                  'versionCode': 1006,
                  'versionName': '0.1.0',
                  'apkName': 'polyglot-pda-arm64.apk',
                  'apkUrl':
                      'http://127.0.0.1:${server.port}/polyglot-pda-arm64.apk',
                  'sha256': apkSha,
                  'sizeBytes': apkBytes.length,
                }),
              );
            await req.response.close();
          } else if (req.uri.path == '/polyglot-pda-arm64.apk') {
            apkDownloads++;
            req.response
              ..statusCode = HttpStatus.ok
              ..add(apkBytes);
            await req.response.close();
          }
        });

        final manifestUrl = 'http://127.0.0.1:${server.port}/version.json';

        // 1st run: downloads APK, installer asks for permission (Android restarts app).
        final firstUpdater = PdaSelfUpdater(
          manifestUrl: manifestUrl,
          cacheDirProvider: () async => tmp,
          versionLoader: () async => const PdaAppVersionInfo(versionCode: 1005),
          apkInstaller: (_) async => 'needs_permission',
        );
        await firstUpdater.checkForUpdate();
        await firstUpdater.downloadAndInstall();
        expect(apkDownloads, 1);
        expect(firstUpdater.status, PdaSelfUpdateStatus.needsPermission);
        firstUpdater.dispose();

        // 2nd run (fresh PdaSelfUpdater after Android process restart): detects
        // verified cached APK on disk and installs with ZERO extra download.
        var installedPath = '';
        final secondUpdater = PdaSelfUpdater(
          manifestUrl: manifestUrl,
          cacheDirProvider: () async => tmp,
          versionLoader: () async => const PdaAppVersionInfo(
            versionCode: 1005,
            canRequestPackageInstalls: true,
          ),
          apkInstaller: (path) async {
            installedPath = path;
            return 'launched';
          },
        );
        await secondUpdater.checkForUpdate();
        expect(secondUpdater.hasCachedVerifiedApk, isTrue);
        await secondUpdater.downloadAndInstall();
        expect(apkDownloads, 1); // Still 1: zero re-downloads!
        expect(secondUpdater.status, PdaSelfUpdateStatus.launched);
        expect(installedPath, endsWith('polyglot-pda-arm64.apk'));
        secondUpdater.dispose();
      },
    );
  });
}
