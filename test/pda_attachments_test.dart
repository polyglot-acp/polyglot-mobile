import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_session_mirror.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

// 1x1 transparent PNG in base64 for deterministic Image.memory tests.
const String _kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

final class _FakeAttachmentPicker implements PdaAttachmentPicker {
  PdaAttachmentPickResult photosResult = const PdaAttachmentPickResult();
  PdaAttachmentPickResult cameraResult = const PdaAttachmentPickResult();
  PdaAttachmentPickResult filesResult = const PdaAttachmentPickResult();
  String? lastStagingDir;

  @override
  Future<PdaAttachmentPickResult> pickImages({String? stagingDir}) async {
    lastStagingDir = stagingDir;
    return photosResult;
  }

  @override
  Future<PdaAttachmentPickResult> capturePhoto({String? stagingDir}) async {
    lastStagingDir = stagingDir;
    return cameraResult;
  }

  @override
  Future<PdaAttachmentPickResult> pickFiles({String? stagingDir}) async {
    lastStagingDir = stagingDir;
    return filesResult;
  }
}

void main() {
  group('PdaPendingAttachment wire serialization', () {
    test('image keeps path locally and strips Android path remotely', () {
      final image = PdaPendingAttachment(
        id: 'img-1',
        kind: 'image',
        displayName: 'board.png',
        mimeType: 'image/png',
        byteSize: 2048,
        localPath: '/data/user/0/dev.polyglot.mobile/files/workspaces/.attachments/board.png',
        bytesBase64: _kTinyPngBase64,
      );

      final localJson = image.toWireJson(isLocal: true);
      expect(localJson, isNotNull);
      expect(localJson!['kind'], 'image');
      expect(localJson['displayName'], 'board.png');
      expect(localJson['bytesBase64'], _kTinyPngBase64);
      expect(localJson['path'], image.localPath);
      expect(localJson['sizeLabel'], '2.0 KB');

      final remoteJson = image.toWireJson(isLocal: false);
      expect(remoteJson, isNotNull);
      expect(remoteJson!['kind'], 'image');
      expect(remoteJson['bytesBase64'], _kTinyPngBase64);
      expect(remoteJson.containsKey('path'), isFalse);
    });

    test('UTF-8 text file sends as file locally and quote remotely', () {
      final file = PdaPendingAttachment(
        id: 'txt-1',
        kind: 'file',
        displayName: 'notes.md',
        mimeType: 'text/markdown',
        byteSize: 42,
        localPath: '/workspace/.attachments/notes.md',
        textContent: '# Hello\nworld',
      );

      final localJson = file.toWireJson(isLocal: true);
      expect(localJson, isNotNull);
      expect(localJson!['kind'], 'file');
      expect(localJson['path'], '/workspace/.attachments/notes.md');

      final remoteJson = file.toWireJson(isLocal: false);
      expect(remoteJson, isNotNull);
      expect(remoteJson!['kind'], 'quote');
      expect(remoteJson['displayName'], 'notes.md');
      expect(remoteJson['quotedText'], '# Hello\nworld');
      expect(remoteJson['comment'], contains('notes.md'));
    });

    test('binary non-image file works locally and warns remotely', () {
      final pdf = PdaPendingAttachment(
        id: 'pdf-1',
        kind: 'file',
        displayName: 'spec.pdf',
        mimeType: 'application/pdf',
        byteSize: 120000,
        localPath: '/workspace/.attachments/spec.pdf',
      );

      expect(pdf.supportsTarget(isLocal: true), isTrue);
      expect(pdf.supportsTarget(isLocal: false), isFalse);

      final localPrepared = prepareAttachmentsForWire([pdf], isLocal: true);
      expect(localPrepared.wireAttachments, hasLength(1));
      expect(localPrepared.skippedReasons, isEmpty);

      final remotePrepared = prepareAttachmentsForWire([pdf], isLocal: false);
      expect(remotePrepared.wireAttachments, isEmpty);
      expect(remotePrepared.skippedReasons, hasLength(1));
      expect(remotePrepared.skippedReasons.first, contains('spec.pdf'));
    });

    test('remote wire cap skips attachments exceeding total byte limit', () {
      final bigB64 = base64Encode(List<int>.filled(600, 65));
      final a = PdaPendingAttachment(
        id: 'a',
        kind: 'image',
        displayName: 'a.jpg',
        mimeType: 'image/jpeg',
        byteSize: 600,
        localPath: '/a.jpg',
        bytesBase64: bigB64,
      );
      final b = PdaPendingAttachment(
        id: 'b',
        kind: 'image',
        displayName: 'b.jpg',
        mimeType: 'image/jpeg',
        byteSize: 600,
        localPath: '/b.jpg',
        bytesBase64: bigB64,
      );

      final prepared = prepareAttachmentsForWire(
        [a, b],
        isLocal: false,
        maxRemoteBytes: bigB64.length + 10,
      );
      expect(prepared.wireAttachments, hasLength(1));
      expect(prepared.wireAttachments.first['displayName'], 'a.jpg');
      expect(prepared.skippedReasons, hasLength(1));
      expect(prepared.skippedReasons.first, contains('b.jpg'));
    });
  });

  group('PdaSessionMirrorStore entry attachments', () {
    test('extracts attachments from snapshot, delta, and older pages', () {
      final store = PdaSessionMirrorStore();
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's1',
            'seq': 2,
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'type': 'user_prompt',
                'text': 'Check screenshot',
                'timestamp': '2026-12-21T05:00:00Z',
                'attachments': <Object?>[
                  <String, Object?>{
                    'kind': 'image',
                    'displayName': 'screen.png',
                    'sizeLabel': '120 KB',
                  },
                ],
              },
            ],
          },
        ),
      );

      final snapAtts = store.attachmentsForEntry('node-1', 's1', 'u1');
      expect(snapAtts, hasLength(1));
      expect(snapAtts.first.isImage, isTrue);
      expect(snapAtts.first.displayName, 'screen.png');

      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: <String, Object?>{
            'sessionId': 's1',
            'seq': 3,
            'ops': <Object?>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'id': 'u2',
                  'type': 'user_prompt',
                  'text': '',
                  'timestamp': '2026-12-21T05:01:00Z',
                  'attachments': <Object?>[
                    <String, Object?>{
                      'kind': 'file',
                      'displayName': 'log.txt',
                      'byteSize': 512,
                    },
                  ],
                },
              },
            ],
          },
        ),
      );

      final deltaAtts = store.attachmentsForEntry('node-1', 's1', 'u2');
      expect(deltaAtts, hasLength(1));
      expect(deltaAtts.first.displayName, 'log.txt');
      expect(deltaAtts.first.sizeLabel, '512 B');

      store.prependOlderPage(
        'node-1',
        's1',
        RemoteSessionEntriesPage(
          entries: <HubRemoteTranscriptEntry>[
            HubRemoteTranscriptEntry(
              id: 'u0',
              type: 'user_prompt',
              timestamp: DateTime.utc(2026, 12, 21, 4),
              text: 'Earlier doc',
            ),
          ],
          rawEntries: const <Map<String, Object?>>[
            <String, Object?>{
              'id': 'u0',
              'attachments': <Object?>[
                <String, Object?>{
                  'kind': 'quote',
                  'displayName': 'README.md',
                  'sizeLabel': '4.2 KB',
                },
              ],
            },
          ],
          hasMoreBefore: false,
        ),
      );

      final olderAtts = store.attachmentsForEntry('node-1', 's1', 'u0');
      expect(olderAtts, hasLength(1));
      expect(olderAtts.first.displayName, 'README.md');
    });
  });

  group('ChatScreen composer attachments flow', () {
    testWidgets(
      'picks, removes, sends attachment-only prompt locally, and renders user attachment badges',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('pda_att_test_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final sentEnvelopes = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localAcpd = LocalAcpdService(
          supportDirProvider: () async => tempDir,
          nativeLibDirProvider: () async => '',
          testEngineEvents: events.stream,
          testEnvelopeSender: (env) {
            sentEnvelopes.add(env);
            if (env.type == HubMessageType.promptSend) {
              events.add(<String, Object?>{
                'version': 1,
                'id': 'ack_${env.id}',
                'type': HubMessageType.ack,
                'timestamp': DateTime.now().toUtc().toIso8601String(),
                'nodeId': kLocalPhoneNodeId,
                'correlationId': env.id,
                'payload': const <String, Object?>{'ok': true},
              });
            }
          },
        );
        await tester.runAsync(() => localAcpd.init());

        final fakePicker = _FakeAttachmentPicker()
          ..photosResult = PdaAttachmentPickResult(
            items: <PdaPendingAttachment>[
              PdaPendingAttachment(
                id: 'img-local-1',
                kind: 'image',
                displayName: 'photo.png',
                mimeType: 'image/png',
                byteSize: 1024,
                localPath: '${tempDir.path}/photo.png',
                bytesBase64: _kTinyPngBase64,
              ),
            ],
          );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          attachmentPicker: fakePicker,
          autoReconnect: false,
        );
        // Avoid binding a real loopback HttpServer inside FakeAsync widget tests.
        localAcpd.setMcpServersProvider(
          (_) async => const <Map<String, Object?>>[],
        );
        await tester.runAsync(() => controller.init(autoConnect: false));

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-local-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-local-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Attachment Test',
                'agentId': 'agy',
                'status': 'idle',
                'workspacePath': tempDir.path,
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'u-existing',
                  'type': 'user_prompt',
                  'text': 'Look at this diagram',
                  'timestamp': '2026-12-21T05:00:00Z',
                  'attachments': <Object?>[
                    <String, Object?>{
                      'kind': 'image',
                      'displayName': 'arch.png',
                      'sizeLabel': '88 KB',
                    },
                  ],
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          PolyglotWindowScope(
            isWindowFocused: true,
            glowEnabled: false,
            fileIconThemeId: 'catppuccin',
            accentId: 'nasa',
            child: MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'nasa',
              ),
              home: ChatScreen(
                controller: controller,
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-local-1',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Existing user bubble displays its attachment summary badge.
        expect(find.text('arch.png'), findsOneWidget);
        expect(find.text('88 KB'), findsOneWidget);

        // Open attach sheet and pick photo.
        await tester.tap(find.byKey(const ValueKey<String>('chat-attach-button')));
        await tester.pumpAndSettle();
        expect(find.text('Attach to Prompt'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('attach-source-photos')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsOneWidget,
        );
        expect(fakePicker.lastStagingDir, contains('.attachments'));

        // Remove the staged attachment and verify strip hides.
        await tester.tap(
          find.byKey(const ValueKey<String>('remove-attachment-img-local-1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsNothing,
        );

        // Pick again and send with EMPTY text (attachment-only prompt).
        await tester.tap(find.byKey(const ValueKey<String>('chat-attach-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('attach-source-photos')));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Send'));
        await tester.pumpAndSettle();

        final promptSends = sentEnvelopes
            .where((e) => e.type == HubMessageType.promptSend)
            .toList();
        expect(promptSends, hasLength(1));
        final payload = promptSends.first.payload;
        expect(payload['prompt'], '');
        final sentAttachments = payload['attachments'] as List<Object?>?;
        expect(sentAttachments, isNotNull);
        expect(sentAttachments, hasLength(1));
        final firstAtt = sentAttachments!.first! as Map<String, Object?>;
        expect(firstAtt['kind'], 'image');
        expect(firstAtt['displayName'], 'photo.png');
        expect(firstAtt['bytesBase64'], _kTinyPngBase64);
        expect(firstAtt['path'], '${tempDir.path}/photo.png');

        // Strip cleared after send.
        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsNothing,
        );

        controller.dispose();
        localAcpd.dispose();
      },
    );
  });
}
