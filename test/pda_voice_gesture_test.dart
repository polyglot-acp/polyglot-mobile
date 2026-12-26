import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/state/pda_voice_stt.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/fake_audio_bridge.dart';

final class _FakeVoiceSttWebSocket implements PdaVoiceWebSocket {
  final StreamController<Object?> incoming = StreamController<Object?>();
  final List<Object> sent = <Object>[];
  bool closed = false;

  @override
  Stream<Object?> get stream => incoming.stream;

  @override
  void add(Object data) => sent.add(data);

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    if (!incoming.isClosed) {
      await incoming.close();
    }
  }
}

Widget _wrapChatScreen(PdaController controller) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ),
      home: ChatScreen(
        controller: controller,
        nodeId: 'node_example_1',
        sessionId: 'sess_voice_1',
      ),
    ),
  );
}

void main() {
  group('ADR 0013 ChatScreen voice gesture & lifecycle regression tests', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pda_voice_gesture_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<PdaController> createController({
      required FakeVoiceAudioBridge bridge,
      PdaVoiceStore? voiceStore,
      PdaVoiceSecretStore? voiceSecretStore,
      VoiceWebSocketConnector? voiceSttConnectorOverride,
    }) async {
      final store =
          voiceStore ??
          PdaVoiceStore(
            directoryProvider: () async => tempDir,
          );
      final controller = PdaController(
        settingsStore: MemoryPdaSettingsStore(),
        voiceStore: store,
        voiceSecretStore: voiceSecretStore ?? MemoryPdaVoiceSecretStore(),
        voiceAudioBridge: bridge,
        voiceSttConnectorOverride: voiceSttConnectorOverride,
        autoReconnect: false,
        enableLocalAcpd: false,
      );
      await controller.init(autoConnect: false);
      controller.mirrorStore.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node_example_1',
          payload: const <String, Object?>{
            'sessionId': 'sess_voice_1',
            'seq': 1,
            'header': <String, Object?>{
              'id': 'sess_voice_1',
              'nodeId': 'node_example_1',
              'title': 'Voice Test',
              'workspacePath': '/workspaces/polyglot-mobile',
              'agentId': 'gemini-cli',
              'status': 'idle',
            },
            'entries': <Object?>[],
          },
        ),
      );
      return controller;
    }

    testWidgets(
      'press-hold + slide-left cancels recording without calling stopRecording',
      (tester) async {
        final bridge = FakeVoiceAudioBridge();
        final controller = await createController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        await tester.pumpWidget(_wrapChatScreen(controller));
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        expect(islandFinder, findsOneWidget);
        final center = tester.getCenter(islandFinder);

        final gesture = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 210));
        expect(bridge.startRecordingCalls, 1);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsOneWidget,
        );
        expect(find.byType(OutlinedButton), findsNothing);
        expect(find.byType(FilledButton), findsNothing);

        // Slide left beyond cancel threshold (64px).
        await gesture.moveBy(const Offset(-90, 0));
        await tester.pump();

        await gesture.up();
        await tester.pumpAndSettle();

        expect(bridge.cancelRecordingCalls, 1);
        expect(bridge.stopRecordingCalls, 0);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'press-hold + slide-up locks hands-free recording and left-swipe cancels without M3 buttons',
      (tester) async {
        final bridge = FakeVoiceAudioBridge();
        final controller = await createController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        await tester.pumpWidget(_wrapChatScreen(controller));
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final center = tester.getCenter(islandFinder);

        final gesture = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 210));
        expect(bridge.startRecordingCalls, 1);

        // Slide up beyond lock threshold (52px).
        await gesture.moveBy(const Offset(0, -80));
        await tester.pump();

        // Releasing pointer locks hands-free recording instead of stopping.
        await gesture.up();
        await tester.pump();
        expect(bridge.stopRecordingCalls, 0);
        expect(bridge.cancelRecordingCalls, 0);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsOneWidget,
        );
        expect(find.byType(OutlinedButton), findsNothing);
        expect(find.byType(FilledButton), findsNothing);

        // Swipe left across the hands-free acoustic ribbon to cancel cleanly.
        await tester.drag(islandFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        expect(bridge.cancelRecordingCalls, 1);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'early release before permission dialog resolves NEVER starts a runaway recording',
      (tester) async {
        final permCompleter = Completer<bool>();
        final bridge = FakeVoiceAudioBridge(
          permissionInitiallyGranted: false,
          requestPermissionCompleter: permCompleter,
        );
        final controller = await createController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        await tester.pumpWidget(_wrapChatScreen(controller));
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final center = tester.getCenter(islandFinder);

        // Hold past 160ms border threshold, then release BEFORE permission resolves.
        final gesture = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 180));
        expect(bridge.requestPermissionCalls, 1);
        expect(bridge.startRecordingCalls, 0);

        await gesture.up();
        await tester.pump();

        // Permission dialog now resolves true; recording MUST NOT start.
        permCompleter.complete(true);
        await tester.pumpAndSettle();

        expect(bridge.startRecordingCalls, 0);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'double-tap / re-entrant press while startup is in flight never overlaps recordings',
      (tester) async {
        final startCompleter = Completer<void>();
        final bridge = FakeVoiceAudioBridge(
          startRecordingCompleter: startCompleter,
        );
        final controller = await createController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        await tester.pumpWidget(_wrapChatScreen(controller));
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final center = tester.getCenter(islandFinder);

        final first = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 180));
        expect(bridge.startRecordingCalls, 1);

        // A second pointerDown while first startRecording is in flight is ignored.
        final second = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 180));
        expect(bridge.startRecordingCalls, 1);

        // Release both before native start completes -> cancels cleanly without runaway.
        await second.up();
        await first.up();
        await tester.pump();

        startCompleter.complete();
        await tester.pumpAndSettle();
        expect(bridge.startRecordingCalls, 1);
        expect(bridge.cancelRecordingCalls, greaterThanOrEqualTo(1));
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'handleAppBackgrounded() during locked voice recording closes STT session and dismisses ribbon',
      (tester) async {
        final bridge = FakeVoiceAudioBridge();
        final fakeWs = _FakeVoiceSttWebSocket();
        final controller = await createController(
          bridge: bridge,
          voiceSecretStore: MemoryPdaVoiceSecretStore('sk-example0001'),
          voiceSttConnectorOverride: (url, {headers}) async => fakeWs,
        );
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });
        // Ensure async _initVoiceState() has loaded the BYOK key.
        await tester.pump(const Duration(milliseconds: 20));
        expect(controller.isVoiceLiveSttReady, isTrue);

        await tester.pumpWidget(_wrapChatScreen(controller));
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final center = tester.getCenter(islandFinder);

        // Press-hold past 160ms, slide up to lock hands-free recording, then release.
        final gesture = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 210));
        await gesture.moveBy(const Offset(0, -80));
        await tester.pump();
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsOneWidget,
        );
        expect(fakeWs.sent, isNotEmpty);
        expect(fakeWs.closed, isFalse);

        // Simulate Android moving app to background.
        controller.handleAppBackgrounded();
        await tester.pumpAndSettle();

        expect(fakeWs.closed, isTrue);
        expect(bridge.cancelRecordingCalls, 1);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'native startRecording returning cancelled=true (false) aborts capture cleanly without zombie ribbon',
      (tester) async {
        final bridge = FakeVoiceAudioBridge(startRecordingResult: false);
        final controller = await createController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        await tester.pumpWidget(_wrapChatScreen(controller));
        await tester.pumpAndSettle();

        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        final gesture = await tester.startGesture(
          tester.getCenter(islandFinder),
        );
        await tester.pump(const Duration(milliseconds: 210));
        await tester.pumpAndSettle();

        expect(bridge.startRecordingCalls, 1);
        expect(
          find.byKey(const ValueKey<String>('solo-composer-acoustic-ribbon')),
          findsNothing,
        );
        await gesture.up();
        await tester.pumpAndSettle();
      },
    );
  });

  group(
    'ADR 0013 PdaControllerVoice sendVoiceMessage safety & footer stripping',
    () {
      late Directory tempDir;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('pda_voice_send_test_');
      });

      tearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (tempDir.existsSync()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
      });

      test(
        'sendVoiceMessage with pinned-cache-full never self-evicts newly recorded .m4a before/after send and rolls back on failure',
        () async {
          final store = PdaVoiceStore(
            directoryProvider: () async => tempDir,
            maxBudgetBytes: 1024,
          );
          await store.load();

          // Fill cache 100% with a pinned clip (1200 > 1024).
          final pinnedFile = File(p.join(tempDir.path, 'pinned.m4a'));
          await pinnedFile.writeAsBytes(List<int>.filled(1200, 7), flush: true);
          final now = DateTime.utc(2026, 12, 23, 12, 0, 0);
          await store.upsert(
            PdaVoiceRecord(
              voiceId: 'pinned_1',
              sessionId: 'sess_1',
              nodeId: kLocalPhoneNodeId,
              localPath: pinnedFile.path,
              storageState: VoiceStorageState.pinned,
              durationMs: 2000,
              byteSize: 1200,
              waveformPeaks: List<int>.filled(36, 30),
              createdAt: now,
              lastPlayedAt: now,
            ),
          );

          final events = StreamController<Map<String, Object?>>.broadcast();
          final sentEnvelopes = <HubEnvelope>[];
          bool fileExistedDuringSend = false;

          final freshFile = File(p.join(tempDir.path, 'fresh_send.m4a'));
          await freshFile.writeAsBytes(List<int>.filled(900, 9), flush: true);

          final localAcpd = LocalAcpdService(
            supportDirProvider: () async => tempDir,
            testEnvelopeSender: (env) {
              sentEnvelopes.add(env);
              if (env.type == HubMessageType.promptSend) {
                fileExistedDuringSend = freshFile.existsSync();
              }
              events.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': const <String, Object?>{'ok': true},
              });
            },
            testEngineEvents: events.stream,
            initialLocalNode: const HubNodeInfo(
              nodeId: kLocalPhoneNodeId,
              name: kLocalPhoneNodeName,
              kind: 'local',
              platform: 'android',
              arch: 'aarch64',
              online: true,
              agents: <HubRemoteAgent>[
                HubRemoteAgent(
                  id: 'demo-acp',
                  name: 'Demo ACP',
                  installed: true,
                  authStatus: 'signed_in',
                  version: '1.0.0',
                ),
              ],
            ),
            initialDiagnostics: LocalRuntimeDiagnostics(
              ffiLoaded: true,
              protocolVersion: 1,
              platform: 'android',
              arch: 'aarch64',
              runtimeDir: p.join(tempDir.path, 'runtime'),
              workspacesDir: p.join(tempDir.path, 'workspaces'),
              execProbeState: LocalExecProbeState.passed,
            ),
          );

          final bridge = FakeVoiceAudioBridge();
          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(),
            localAcpdService: localAcpd,
            voiceStore: store,
            voiceSecretStore: MemoryPdaVoiceSecretStore(),
            voiceAudioBridge: bridge,
            autoReconnect: false,
          );
          addTearDown(() {
            controller.dispose();
            localAcpd.dispose();
            bridge.dispose();
            unawaited(events.close());
          });
          await controller.init(autoConnect: false);

          final freshArtifact = VoiceRecordingArtifact(
            localPath: freshFile.path,
            codec: 'aac',
            mimeType: 'audio/mp4',
            durationMs: 1800,
            byteSize: 900,
            sha256: '1122334455667788',
            waveformPeaks: List<int>.filled(36, 50),
          );

          final saved = await controller.sendVoiceMessage(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess_1',
            artifact: freshArtifact,
            transcript: 'Pinned cache full voice test',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
          );

          expect(fileExistedDuringSend, isTrue);
          expect(freshFile.existsSync(), isTrue);
          expect(
            store.findByVoiceId(saved.voiceId)!.storageState,
            VoiceStorageState.hot,
          );
          final promptSend = sentEnvelopes.firstWhere(
            (e) => e.type == HubMessageType.promptSend,
          );
          final wireAttachments =
              (promptSend.payload['attachments'] as List?) ?? const <Object?>[];
          expect(wireAttachments, hasLength(1));
          final firstAtt = wireAttachments.first! as Map<Object?, Object?>;
          expect(firstAtt['kind'], 'file');
          expect(firstAtt['mimeType'], 'audio/mp4');

          // Now verify failed-send rollback (offline remote node throws).
          final orphanFile = File(p.join(tempDir.path, 'orphan_fail.m4a'));
          await orphanFile.writeAsBytes(List<int>.filled(600, 3), flush: true);
          final failArtifact = VoiceRecordingArtifact(
            localPath: orphanFile.path,
            codec: 'aac',
            mimeType: 'audio/mp4',
            durationMs: 1500,
            byteSize: 600,
            sha256: 'abcdef1234567890',
            waveformPeaks: List<int>.filled(36, 40),
          );

          await expectLater(
            () => controller.sendVoiceMessage(
              nodeId: 'remote_offline_node',
              sessionId: 'sess_fail',
              artifact: failArtifact,
              transcript: 'Will fail to upload',
              transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            ),
            throwsA(isA<Object>()),
          );

          expect(orphanFile.existsSync(), isFalse);
          expect(store.recordsForSession('sess_fail'), isEmpty);
          expect(pinnedFile.existsSync(), isTrue);
        },
      );

      test(
        'stripVoicePromptFooter uses lastIndexOf so user speech mentioning the tag is preserved',
        () {
          const userSpeech =
              'Please fix the parser for [Voice message attached: demo] in tests.';
          final full = formatVoicePromptPayload(
            transcript: userSpeech,
            audioPath: '/data/voice/abc_123.m4a',
            durationLabel: '0:04',
            codec: 'aac',
          );
          expect(stripVoicePromptFooter(full), userSpeech);
        },
      );
    },
  );
}
