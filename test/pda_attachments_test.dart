import 'dart:async';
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
  group('PdaPendingAttachment isomorphic path-only wire serialization', () {
    test('local image and file serialize pure path with zero bytesBase64', () {
      const image = PdaPendingAttachment(
        id: 'img-1',
        kind: 'image',
        displayName: 'board.png',
        mimeType: 'image/png',
        byteSize: 2048,
        localPath: '/data/local/.attachments/board.png',
      );
      const pdf = PdaPendingAttachment(
        id: 'pdf-1',
        kind: 'file',
        displayName: 'spec.pdf',
        mimeType: 'application/pdf',
        byteSize: 120000,
        localPath: '/data/local/.attachments/spec.pdf',
      );

      final imgJson = image.toWireJson(isLocal: true);
      expect(imgJson, isNotNull);
      expect(imgJson!['kind'], 'image');
      expect(imgJson['path'], image.localPath);
      expect(imgJson.containsKey('bytesBase64'), isFalse);
      expect(imgJson['sizeLabel'], '2.0 KB');

      final pdfJson = pdf.toWireJson(isLocal: true);
      expect(pdfJson, isNotNull);
      expect(pdfJson!['kind'], 'file');
      expect(pdfJson['path'], pdf.localPath);
      expect(pdfJson.containsKey('bytesBase64'), isFalse);
    });

    test('remote attachment uses committed remotePath and blocks while uploading or failed', () {
      const uploading = PdaPendingAttachment(
        id: 'rem-1',
        kind: 'file',
        displayName: 'spec.pdf',
        mimeType: 'application/pdf',
        byteSize: 4096,
        localPath: '/data/cache/spec.pdf',
        transferId: 'xfer_1',
        uploadStatus: PdaAttachmentUploadStatus.uploading,
        uploadProgress: 45,
      );
      final blocked = prepareAttachmentsForWire([uploading], isLocal: false);
      expect(blocked.isBlocked, isTrue);
      expect(blocked.uploadingCount, 1);
      expect(blocked.wireAttachments, isEmpty);

      final failed = uploading.copyWith(
        uploadStatus: PdaAttachmentUploadStatus.failed,
        uploadError: 'network timeout',
      );
      final failedPrep = prepareAttachmentsForWire([failed], isLocal: false);
      expect(failedPrep.isBlocked, isTrue);
      expect(failedPrep.failedCount, 1);

      final ready = uploading.copyWith(
        remotePath: '/home/dev/.polyglot/staging/spec.pdf',
        uploadStatus: PdaAttachmentUploadStatus.ready,
        uploadProgress: 100,
      );
      final readyPrep = prepareAttachmentsForWire([ready], isLocal: false);
      expect(readyPrep.isBlocked, isFalse);
      expect(readyPrep.wireAttachments, hasLength(1));
      final wire = readyPrep.wireAttachments.first;
      expect(wire['kind'], 'file');
      expect(wire['path'], '/home/dev/.polyglot/staging/spec.pdf');
      expect(wire.containsKey('bytesBase64'), isFalse);
      expect(wire.containsKey('transferId'), isFalse);
    });

    test(
      'audio attachment maps wire kind to file for acpd-core and round-trips as isAudio',
      () {
        const acpdCoreAllowedKinds = <String>{
          'file',
          'folder',
          'image',
          'session',
          'quote',
        };
        const voice = PdaPendingAttachment(
          id: 'voice_112233445566_1734970000000',
          kind: 'audio',
          displayName: '112233445566_1734970000000.m4a',
          mimeType: 'audio/mp4',
          byteSize: 43200,
          localPath: '/data/voice/2026-12/112233445566_1734970000000.m4a',
          remotePath: '/home/dev/.polyglot/staging/112233445566_1734970000000.m4a',
          durationMs: 9200,
          voiceId: 'voice_112233445566_1734970000000',
        );

        expect(voice.isAudio, isTrue);

        final localWire = voice.toWireJson(isLocal: true);
        expect(localWire, isNotNull);
        expect(localWire!['kind'], 'file');
        expect(acpdCoreAllowedKinds, contains(localWire['kind']));
        expect(localWire['mimeType'], 'audio/mp4');
        expect(localWire['displayName'], '112233445566_1734970000000.m4a');

        final remoteWire = voice.toWireJson(isLocal: false);
        expect(remoteWire, isNotNull);
        expect(remoteWire!['kind'], 'file');
        expect(acpdCoreAllowedKinds, contains(remoteWire['kind']));
        expect(remoteWire['path'], voice.remotePath);

        // Simulate acpd-core echoing PromptAttachmentSummary back (kind=file,
        // without voiceId or mimeType).
        final echoed = PdaEntryAttachmentSummary.fromJson(
          const <String, Object?>{
            'kind': 'file',
            'displayName': '112233445566_1734970000000.m4a',
            'path': '/data/voice/2026-12/112233445566_1734970000000.m4a',
            'sizeLabel': '42.2 KB',
          },
        );
        expect(echoed.kind, 'file');
        expect(echoed.isAudio, isTrue);

        final echoedWav = PdaEntryAttachmentSummary.fromJson(
          const <String, Object?>{
            'kind': 'file',
            'displayName': 'fallback.wav',
            'path': '/tmp/fallback.wav',
          },
        );
        expect(echoedWav.isAudio, isTrue);
      },
    );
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
            'totalEntryCount': 1,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{'id': 's1', 'status': 'idle'},
            'entries': <Object?>[
              <String, Object?>{
                'id': 'u1',
                'seq': 1,
                'type': 'user_prompt',
                'text': 'Check screenshot',
                'textSlice': <String, Object?>{
                  'offsetBytes': 0,
                  'lengthBytes': 16,
                  'totalBytes': 16,
                  'isComplete': true,
                },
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
                  'seq': 2,
                  'type': 'user_prompt',
                  'text': '',
                  'textSlice': <String, Object?>{
                    'offsetBytes': 0,
                    'lengthBytes': 0,
                    'totalBytes': 0,
                    'isComplete': true,
                  },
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
        const SessionEntriesPageResult(
          sessionId: 's1',
          entries: <CatalogEntry>[
            UserPromptCatalogEntry(
              id: 'u0',
              seq: 1,
              timestamp: '2026-12-21T04:00:00Z',
              text: 'Earlier doc',
              textSlice: TextByteSlice(
                offsetBytes: 0,
                lengthBytes: 11,
                totalBytes: 11,
                isComplete: true,
              ),
              attachments: <Map<String, Object?>>[
                <String, Object?>{
                  'kind': 'file',
                  'displayName': 'README.md',
                  'sizeLabel': '4.2 KB',
                },
              ],
            ),
          ],
          totalEntryCount: 3,
          hasMoreBefore: false,
          nextBeforeCursor: null,
        ),
      );

      final olderAtts = store.attachmentsForEntry('node-1', 's1', 'u0');
      expect(olderAtts, hasLength(1));
      expect(olderAtts.first.displayName, 'README.md');
    });
  });

  group('ChatScreen composer attachments flow', () {
    testWidgets(
      'local session stages photo on disk and sends path-only prompt without base64',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('pda_att_local_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final photoFile = File('${tempDir.path}/photo.png')
          ..writeAsBytesSync(<int>[137, 80, 78, 71]);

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
                byteSize: 4,
                localPath: photoFile.path,
              ),
            ],
          );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localAcpd,
          attachmentPicker: fakePicker,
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

        expect(find.text('arch.png'), findsOneWidget);
        expect(find.text('88 KB'), findsOneWidget);

        // Swipe left on lone island to bloom 3-shard attachment constellation.
        final islandFinder = find.byKey(
          const ValueKey<String>('solo-composer-island'),
        );
        await tester.drag(islandFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('attach-shard-photos')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsOneWidget,
        );
        expect(fakePicker.lastStagingDir, contains('.attachments'));

        await tester.drag(
          find.byKey(const ValueKey<String>('tear-off-attachment-img-local-1')),
          const Offset(72, 0),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-attachment-strip')),
          findsNothing,
        );

        await tester.drag(islandFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('attach-shard-photos')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('solo-composer-send-glyph')),
        );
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
        expect(firstAtt['path'], photoFile.path);
        expect(firstAtt.containsKey('bytesBase64'), isFalse);

        controller.dispose();
        localAcpd.dispose();
      },
    );

    testWidgets(
      'remote session streams binary file via uploadFileToRemoteNode and aborts on remove',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('pda_att_remote_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final pdfFile = File('${tempDir.path}/spec.pdf')
          ..writeAsBytesSync(<int>[37, 80, 68, 70, 45, 49, 46, 55]);

        final uploadStarted = Completer<void>();
        final uploadCompleter = Completer<HubFileTransferResultFile>();
        final abortedTransfers = <String>[];
        List<int>? uploadedBytes;
        String? capturedTransferId;

        final fakePicker = _FakeAttachmentPicker()
          ..filesResult = PdaAttachmentPickResult(
            items: <PdaPendingAttachment>[
              PdaPendingAttachment(
                id: 'pdf-remote-1',
                kind: 'file',
                displayName: 'spec.pdf',
                mimeType: 'application/pdf',
                byteSize: 8,
                localPath: pdfFile.path,
              ),
            ],
          );

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(
            const PdaSettings(
              serverUrl: 'https://hub.example.com',
              token: 'tok_example0001',
              deviceId: 'dev_01',
              deviceName: 'Mobile Lab',
            ),
          ),
          attachmentPicker: fakePicker,
          fileBytesReaderOverride: (path) async => File(path).readAsBytesSync(),
          remoteFileUploaderOverride: ({
            required String filename,
            required List<int> bytes,
            String? mimeType,
            String? transferId,
            void Function(int percent)? onProgress,
            HubRelayCancellationToken? cancelToken,
          }) {
            uploadedBytes = bytes;
            capturedTransferId = transferId;
            onProgress?.call(55);
            if (!uploadStarted.isCompleted) {
              uploadStarted.complete();
            }
            return uploadCompleter.future;
          },
          remoteFileAborterOverride: (transferId, {String? reason}) async {
            abortedTransfers.add('$transferId:${reason ?? ''}');
          },
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        await tester.runAsync(() => controller.init(autoConnect: false));

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: 'node-desktop-1',
            payload: const <String, Object?>{
              'sessionId': 'sess-remote-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-remote-1',
                'nodeId': 'node-desktop-1',
                'title': 'Remote Upload Test',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': <Object?>[],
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
                nodeId: 'node-desktop-1',
                sessionId: 'sess-remote-1',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.drag(
          find.byKey(const ValueKey<String>('solo-composer-island')),
          const Offset(-90, 0),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('attach-shard-files')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(uploadStarted.isCompleted, isTrue);
        expect(uploadedBytes, equals(<int>[37, 80, 68, 70, 45, 49, 46, 55]));
        expect(capturedTransferId, isNotNull);
        expect(find.text('Uploading 55%'), findsOneWidget);

        // Tearing off horizontally while uploading aborts the remote transfer cleanly.
        await tester.drag(
          find.byKey(
            const ValueKey<String>('tear-off-attachment-pdf-remote-1'),
          ),
          const Offset(72, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        expect(abortedTransfers, hasLength(1));
        expect(abortedTransfers.first, contains('user_removed_attachment'));

        if (!uploadCompleter.isCompleted) {
          uploadCompleter.completeError(const HubRelayCancelledException());
        }
        controller.dispose();
      },
    );
  });
}
