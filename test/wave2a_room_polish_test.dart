import 'dart:convert';
import 'dart:io';

import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_room_pack_loader.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_mobile/ui/widgets/voice_recorder_overlay.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: brightness,
        accentId: 'supernova',
      ),
      home: disableAnimations
          ? MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: child,
            )
          : child,
    ),
  );
}

Future<PdaController> _makeController({
  PdaSettings? settings,
  File? roomPackFile,
}) async {
  final store = MemoryPdaSettingsStore(
    settings ??
        const PdaSettings(
          serverUrl: 'https://hub.example.com',
          token: 'pgt_example0001',
          deviceName: 'Test Phone',
        ),
  );
  final controller = PdaController(
    settingsStore: store,
    autoReconnect: false,
    enableLocalAcpd: false,
    roomPackLoader: roomPackFile == null
        ? null
        : PdaRoomPackLoader(
            candidateFilesOverride: () async => <File>[roomPackFile],
          ),
  );
  await controller.init(autoConnect: false);
  return controller;
}

List<InlineSpan> _collectSpans(InlineSpan root) {
  final result = <InlineSpan>[root];
  if (root is TextSpan && root.children != null) {
    for (final child in root.children!) {
      result.addAll(_collectSpans(child));
    }
  }
  return result;
}

List<TextSpan> _collectAllTextSpans(WidgetTester tester) {
  final spans = <TextSpan>[];
  for (final element in find.bySubtype<RichText>().evaluate()) {
    final rt = element.widget as RichText;
    for (final span in _collectSpans(rt.text)) {
      if (span is TextSpan) {
        spans.add(span);
      }
    }
  }
  return spans;
}

void main() {
  group('Deliverable A: Room/Studio default & persistence edge cases', () {
    test(
      'local phone sessions always default to room even with non-empty workspacePath',
      () async {
        const settings = PdaSettings();

        // Direct nodeId == kLocalPhoneNodeId even if caller passes isLocal=false.
        expect(
          settings.resolveSessionUiMode(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-local-ws',
            isLocal: false,
            workspacePath: '/data/user/0/dev.polyglot.mobile/files/workspaces',
          ),
          PdaSettings.uiModeRoom,
        );

        // Explicit isLocal=true with non-empty workspacePath.
        expect(
          settings.resolveSessionUiMode(
            nodeId: 'custom-local-node',
            sessionId: 'sess-local-ws-2',
            isLocal: true,
            workspacePath: '/storage/emulated/0/workspaces/project',
          ),
          PdaSettings.uiModeRoom,
        );

        // Remote desktop/cloud session with code workspace defaults to studio.
        expect(
          settings.resolveSessionUiMode(
            nodeId: 'node-desktop-1',
            sessionId: 'sess-remote-code',
            isLocal: false,
            workspacePath: '/workspace/polyglot-mobile',
          ),
          PdaSettings.uiModeStudio,
        );

        // Remote session without workspace defaults to room.
        expect(
          settings.resolveSessionUiMode(
            nodeId: 'node-cloud-1',
            sessionId: 'sess-remote-chat',
            isLocal: false,
            workspacePath: '',
          ),
          PdaSettings.uiModeRoom,
        );

        // Controller-level check with local node carrying default workspacePath.
        final controller = await _makeController();
        addTearDown(controller.dispose);
        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-local-1',
                nodeId: kLocalPhoneNodeId,
                title: 'Daily notes',
                agentId: 'agy',
                status: 'idle',
                workspacePath:
                    '/data/user/0/dev.polyglot.mobile/files/workspaces',
              ),
            ],
          ),
          HubNodeInfo(
            nodeId: 'node-dev-1',
            name: 'Dev Box',
            kind: 'desktop',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-remote-1',
                nodeId: 'node-dev-1',
                title: 'Refactor router',
                agentId: 'agy',
                status: 'idle',
                workspacePath: '/workspace/demo-app',
              ),
            ],
          ),
        ]);

        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'sess-local-1'),
          PdaSettings.uiModeRoom,
        );
        expect(
          controller.sessionUiMode('node-dev-1', 'sess-remote-1'),
          PdaSettings.uiModeStudio,
        );
      },
    );

    testWidgets(
      'local session with non-empty workspacePath opens in Room and explicit toggle survives ChatScreen rebuilds',
      (tester) async {
        final store = MemoryPdaSettingsStore(
          const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            deviceName: 'Test Phone',
          ),
        );
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
        );
        addTearDown(controller.dispose);
        await controller.init(autoConnect: false);

        controller.setNodesForTesting(const <HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-local-persist',
                nodeId: kLocalPhoneNodeId,
                title: 'Local Notes',
                agentId: 'agy',
                status: 'idle',
                workspacePath:
                    '/data/user/0/dev.polyglot.mobile/files/workspaces',
              ),
            ],
          ),
        ]);
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-local-persist',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-local-persist',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Local Notes',
                'agentId': 'agy',
                'workspacePath':
                    '/data/user/0/dev.polyglot.mobile/files/workspaces',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'a1',
                  'type': 'agent_message',
                  'text': 'Hello from local workspace.',
                  'timestamp': '2026-12-23T12:00:00Z',
                },
              ],
            },
          ),
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              key: const ValueKey<String>('chat-mount-1'),
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-local-persist',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Starts in Room mode despite non-empty workspacePath.
        expect(find.byType(RoomCurtainThread), findsOneWidget);
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'sess-local-persist'),
          PdaSettings.uiModeRoom,
        );

        // Toggle explicitly to Studio mode.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-ui-mode-toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'sess-local-persist'),
          PdaSettings.uiModeStudio,
        );
        expect(find.byType(RoomCurtainThread), findsNothing);

        // Simulate navigating back and re-entering a fresh ChatScreen mount.
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              key: const ValueKey<String>('chat-mount-2'),
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-local-persist',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Explicit Studio override survives navigation/remount.
        expect(
          controller.sessionUiMode(kLocalPhoneNodeId, 'sess-local-persist'),
          PdaSettings.uiModeStudio,
        );
        expect(find.byType(RoomCurtainThread), findsNothing);

        // Toggle back to Room mode and verify persistence in settingsStore.
        await tester.tap(
          find.byKey(const ValueKey<String>('chat-ui-mode-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RoomCurtainThread), findsOneWidget);
        final saved = await store.load();
        expect(
          saved.sessionUiModes[PdaSettings.sessionUiModeKey(
            kLocalPhoneNodeId,
            'sess-local-persist',
          )],
          PdaSettings.uiModeRoom,
        );
      },
    );
  });

  group('Deliverable B: Home Screen Dual-Face (Living Room vs Studio)', () {
    test('PdaSettings homeMode defaults to room and persists round-trip', () {
      const defaults = PdaSettings();
      expect(defaults.homeMode, PdaSettings.uiModeRoom);

      final studio = defaults.copyWith(homeMode: PdaSettings.uiModeStudio);
      final parsed = PdaSettings.fromJson(studio.toJson());
      expect(parsed.homeMode, PdaSettings.uiModeStudio);

      final invalid = PdaSettings.fromJson(const <String, Object?>{
        'homeMode': 'unexpected_value',
      });
      expect(invalid.homeMode, PdaSettings.uiModeRoom);
    });

    testWidgets(
      'NodesSessionsScreen defaults to Living Room and toggles cleanly to Studio with zero feature loss',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'polyglot_home_pack_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final packFile = File('${tmpDir.path}/room_pack.json')
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'version': 1,
              'strings': <String, String>{
                'home.title': 'Quiet Desk',
                'home.subtitle': 'Calm evening',
                'home.new_room': 'Start',
              },
            }),
            flush: true,
          );

        final store = MemoryPdaSettingsStore(
          const PdaSettings(
            serverUrl: 'https://hub.example.com',
            token: 'pgt_example0001',
            deviceName: 'Test Phone',
          ),
        );
        final controller = PdaController(
          settingsStore: store,
          autoReconnect: false,
          enableLocalAcpd: false,
          roomPackLoader: PdaRoomPackLoader(
            candidateFilesOverride: () async => <File>[packFile],
          ),
        );
        addTearDown(controller.dispose);
        await tester.runAsync(() async {
          await controller.init(autoConnect: false);
          await controller.reloadRoomPack();
        });
        controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-home-local',
                nodeId: kLocalPhoneNodeId,
                title: 'Evening journal',
                agentId: 'agy',
                status: 'idle',
                entryCount: 2319,
                currentModelLabel: 'Gemini Neon',
                updatedAt: DateTime.utc(2026, 12, 23, 22, 0),
              ),
            ],
          ),
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-home-remote',
                nodeId: 'node-desktop-1',
                title: 'Build pipeline',
                agentId: 'codex',
                status: 'idle',
                workspacePath: '/workspace/demo-app',
                entryCount: 14,
                updatedAt: DateTime.utc(2026, 12, 23, 21, 0),
              ),
            ],
          ),
        ]);

        await tester.pumpWidget(
          _wrapApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        // Living Room face is active by default.
        expect(
          find.byKey(const ValueKey<String>('home-face-room')),
          findsOneWidget,
        );
        expect(find.text('Quiet Desk'), findsOneWidget);
        expect(find.text('Calm evening'), findsOneWidget);
        expect(find.text('Evening journal'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('living-room-new-button')),
          findsOneWidget,
        );
        expect(find.text('Start'), findsOneWidget);

        // Zero DevOps dashboard clutter in Living Room.
        expect(find.text('Providers'), findsNothing);
        expect(find.text('2319'), findsNothing);
        expect(find.text('Gemini Neon'), findsNothing);
        expect(find.text(kLocalPhoneNodeName), findsNothing);

        // Remote sessions tucked behind quiet collapsible section.
        expect(find.text('Build pipeline'), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey<String>('living-room-remote-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Build pipeline'), findsOneWidget);

        // One tap switches to Studio with 100% of mission control intact.
        await tester.tap(
          find.byKey(const ValueKey<String>('home-ui-mode-toggle')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('home-face-studio')),
          findsOneWidget,
        );
        expect(find.text('Polyglot PDA'), findsOneWidget);
        expect(find.text(kLocalPhoneNodeName), findsOneWidget);
        expect(find.text('Providers'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('home-new-chat-fab')),
          findsOneWidget,
        );

        final persisted = await store.load();
        expect(persisted.homeMode, PdaSettings.uiModeStudio);
      },
    );

    testWidgets(
      'LivingRoomHome surfaces offline/reconnect state without subtitle masking, 44dp remote target, and error text label',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync(
          'polyglot_home_offline_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final packFile = File('${tmpDir.path}/room_pack.json')
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'version': 1,
              'strings': <String, String>{
                'home.subtitle': 'Always calm override',
              },
            }),
            flush: true,
          );

        final controller = (await tester.runAsync(
          () => _makeController(roomPackFile: packFile),
        ))!;
        addTearDown(controller.dispose);
        await tester.runAsync(() => controller.reloadRoomPack());

        // Paired, disconnected, zero nodes -> Offline state + Reconnect CTA,
        // and AppBar subtitle must NOT be masked by static home.subtitle.
        await tester.pumpWidget(
          _wrapApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        expect(find.text('Always calm override'), findsNothing);
        expect(find.text('Offline'), findsWidgets);
        expect(
          find.byKey(const ValueKey<String>('living-room-reconnect-button')),
          findsOneWidget,
        );

        // With an error local session and a remote session:
        // - Error session exposes visible "Error" label (not color-only).
        // - Remote toggle header satisfies >=44dp touch target height.
        controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-err-1',
                nodeId: kLocalPhoneNodeId,
                title: 'Failed task',
                agentId: 'agy',
                status: 'error',
              ),
            ],
          ),
          const HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'sess-rem-1',
                nodeId: 'node-desktop-1',
                title: 'Remote job',
                agentId: 'codex',
                status: 'idle',
              ),
            ],
          ),
        ]);
        await tester.pumpAndSettle();

        expect(find.text('Error'), findsOneWidget);
        final remoteToggleSize = tester.getSize(
          find.byKey(const ValueKey<String>('living-room-remote-toggle')),
        );
        expect(remoteToggleSize.height, greaterThanOrEqualTo(44.0));

        // Verify TalkBack/VoiceOver activation actions remain wired alongside
        // single-read semantics on FAB, remote toggle, and conversation rows.
        final semanticsHandle = tester.ensureSemantics();
        try {
          final fabSem = tester.getSemantics(
            find.byKey(const ValueKey<String>('living-room-new-button')),
          );
          expect(fabSem.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

          final remoteSem = tester.getSemantics(
            find.byKey(const ValueKey<String>('living-room-remote-toggle')),
          );
          expect(
            remoteSem.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );

          final rowSem = tester.getSemantics(
            find.byKey(
              const ValueKey<String>(
                'living-room-row-$kLocalPhoneNodeId-sess-err-1',
              ),
            ),
          );
          final rowData = rowSem.getSemanticsData();
          expect(rowData.hasAction(SemanticsAction.tap), isTrue);
          expect(rowData.hasAction(SemanticsAction.longPress), isTrue);
          expect(rowData.label, 'Failed task, Error');
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group(
    'Deliverable C: Room Mode polish (chips, voice slip, composer, smooth strokes)',
    () {
      testWidgets(
        'Room Mode inline code chips use warm charcoal fill and warm ivory ink',
        (tester) async {
          late GptMarkdownThemeData roomTheme;
          late GptMarkdownThemeData studioTheme;

          await tester.pumpWidget(
            _wrapApp(
              Builder(
                builder: (context) {
                  final colors = context.colors;
                  roomTheme = buildAssistantMarkdownTheme(
                    context,
                    colors: colors,
                    isDark: true,
                    isRoomMode: true,
                    roomStyle: RoomStyle.editorialNight,
                  );
                  studioTheme = buildAssistantMarkdownTheme(
                    context,
                    colors: colors,
                    isDark: true,
                    isRoomMode: false,
                    roomStyle: RoomStyle.editorialNight,
                  );
                  return const SizedBox.shrink();
                },
              ),
            ),
          );

          final expectedWarmBg = Color.alphaBlend(
            RoomStyle.editorialNight.accentWarm.withValues(alpha: 0.06),
            RoomStyle.editorialNight.cardBg,
          );
          expect(roomTheme.inlineCode.backgroundColor, expectedWarmBg);
          expect(
            roomTheme.inlineCode.color,
            RoomStyle.editorialNight.inkPrimary,
          );
          expect(
            roomTheme.inlineCode.backgroundColor,
            isNot(studioTheme.inlineCode.backgroundColor),
          );
        },
      );

      testWidgets(
        'Room Mode voice message renders single-layer warm slip without Polyglot PDA header',
        (tester) async {
          const attachment = PdaEntryAttachmentSummary(
            kind: 'audio',
            displayName: 'voice_01.m4a',
            mimeType: 'audio/mp4',
            byteSize: 18432,
            durationMs: 12000,
            voiceId: 'voice-room-1',
          );
          final voiceRecord = PdaVoiceRecord(
            voiceId: 'voice-room-1',
            sessionId: 'sess-voice-1',
            nodeId: kLocalPhoneNodeId,
            localPath: '/tmp/voice_01.m4a',
            codec: 'aac',
            mimeType: 'audio/mp4',
            durationMs: 12000,
            byteSize: 18432,
            waveformPeaks: const <int>[12, 48, 80, 64, 32, 72, 44, 24],
            transcript: 'Good evening, checking in quietly.',
            transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
            createdAt: DateTime.utc(2026, 12, 23, 23, 15),
            lastPlayedAt: DateTime.utc(2026, 12, 23, 23, 15),
          );
          final entry = HubRemoteTranscriptEntry(
            id: 'u-voice-1',
            type: 'user_prompt',
            text: 'Good evening, checking in quietly.',
            senderDeviceName: 'Polyglot PDA',
            timestamp: DateTime.utc(2026, 12, 23, 23, 15),
          );

          await tester.pumpWidget(
            _wrapApp(
              Scaffold(
                backgroundColor: RoomStyle.editorialNight.paperBg,
                body: TranscriptEntryCard(
                  entry: entry,
                  attachments: const <PdaEntryAttachmentSummary>[attachment],
                  voiceRecordResolver: (_) => voiceRecord,
                  onToggleVoicePlay: (_, _) {},
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Single-layer warm voice slip rendered with warm userSlipBg & play orb
          // (no outer AnimatedContainer double-nesting).
          expect(find.byType(AnimatedContainer), findsNothing);
          final slipFinder = find.byKey(
            const ValueKey<String>('voice-bubble-voice-room-1'),
          );
          expect(slipFinder, findsOneWidget);
          final slipContainer = tester.widget<Container>(slipFinder);
          final slipDeco = slipContainer.decoration! as BoxDecoration;
          expect(slipDeco.color, RoomStyle.editorialNight.userSlipBg);

          final playButton = tester.widget<IconButton>(
            find.byKey(const ValueKey<String>('voice-play-voice-room-1')),
          );
          expect(
            playButton.style?.backgroundColor?.resolve(<WidgetState>{}),
            RoomStyle.editorialNight.accentWarm,
          );
          expect(
            playButton.style?.foregroundColor?.resolve(<WidgetState>{}),
            RoomStyle.editorialNight.paperBg,
          );

          // No robotic device header or codec spam.
          expect(find.text('Polyglot PDA'), findsNothing);
          expect(find.text('AAC'), findsNothing);

          // Transcript starts expanded and collapses/re-expands cleanly on tap.
          final transcriptFinder = find.text(
            'Good evening, checking in quietly.',
          );
          expect(transcriptFinder, findsOneWidget);
          expect(find.byIcon(Icons.expand_less_rounded), findsOneWidget);
          await tester.tap(transcriptFinder);
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);
          await tester.tap(transcriptFinder);
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.expand_less_rounded), findsOneWidget);
        },
      );

      testWidgets(
        'Room Mode VoiceRecorderOverlay harmonizes with RoomStyle palette',
        (tester) async {
          await tester.pumpWidget(
            _wrapApp(
              Scaffold(
                body: VoiceRecorderOverlay(
                  snapshot: const PdaVoiceRecordingSnapshot(
                    isRecording: true,
                    elapsedMs: 4000,
                    confirmedText: 'Testing warm voice overlay',
                    livePeaks: <int>[20, 50, 80],
                  ),
                  onCancel: () {},
                  onSend: () {},
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('0:04'), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('voice-recorder-live-caption')),
            findsOneWidget,
          );
        },
      );

      test(
        'PdaRoomStrokeData parses smooth boolean with backward-compatible false default and RoomFooterPainter builds Bezier splines',
        () async {
          final tmpDir = Directory.systemTemp.createTempSync(
            'polyglot_smooth_stroke_',
          );
          addTearDown(() => tmpDir.deleteSync(recursive: true));

          final packFile = File('${tmpDir.path}/room_pack.json');
          await packFile.writeAsString(
            jsonEncode(<String, Object?>{
              'version': 1,
              'footer_strokes': <Object?>[
                <String, Object?>{
                  'points': <List<double>>[
                    <double>[0.1, 0.8],
                    <double>[0.5, 0.2],
                    <double>[0.9, 0.8],
                  ],
                  'smooth': true,
                  'stroke_width': 1.4,
                },
                <String, Object?>{
                  'points': <List<double>>[
                    <double>[0.1, 0.5],
                    <double>[0.9, 0.5],
                  ],
                },
              ],
            }),
          );

          final loader = PdaRoomPackLoader(
            candidateFilesOverride: () async => <File>[packFile],
          );
          final changed = await loader.reloadIfChanged();
          expect(changed, isTrue);
          final pack = loader.currentPack;
          expect(pack, isNotNull);
          expect(pack!.footerStrokes.length, 2);
          expect(pack.footerStrokes[0].smooth, isTrue);
          expect(pack.footerStrokes[1].smooth, isFalse);

          final style = RoomStyle.fromPack(pack, brightness: Brightness.dark);
          expect(style.footerStrokes[0].smooth, isTrue);
          expect(style.footerStrokes[1].smooth, isFalse);

          // Smooth spline differs geometrically from angular polyline at midpoint.
          final smoothPath = RoomFooterPainter.buildStrokePath(
            style.footerStrokes[0],
            const Size(100, 100),
          );
          final angularStroke = RoomFooterStroke(
            points: style.footerStrokes[0].points,
            color: style.footerStrokes[0].color,
            smooth: false,
          );
          final angularPath = RoomFooterPainter.buildStrokePath(
            angularStroke,
            const Size(100, 100),
          );

          final smoothMetric = smoothPath.computeMetrics().single;
          final angularMetric = angularPath.computeMetrics().single;
          final smoothMid = smoothMetric
              .getTangentForOffset(smoothMetric.length / 2)!
              .position;
          final angularMid = angularMetric
              .getTangentForOffset(angularMetric.length / 2)!
              .position;
          // Quadratic Bezier pulls the peak downward compared to the sharp corner.
          expect(smoothMid.dy, greaterThan(angularMid.dy));
        },
      );

      testWidgets(
        'RoomFooterMark uses generous breathing room and cross-fades ambientWhisper on live reload',
        (tester) async {
          const pack1 = PdaRoomPackData(ambientWhisper: 'First whisper');
          const pack2 = PdaRoomPackData(ambientWhisper: 'Second whisper');

          await tester.pumpWidget(
            _wrapApp(
              Scaffold(
                body: RoomFooterMark(
                  roomStyle: RoomStyle.fromPack(
                    pack1,
                    brightness: Brightness.dark,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final padding = tester.widget<Padding>(
            find
                .ancestor(
                  of: find.byKey(const ValueKey<String>('room-ambient-whisper')),
                  matching: find.byType(Padding),
                )
                .first,
          );
          expect(padding.padding, const EdgeInsets.only(top: 28, bottom: 20));
          expect(find.text('First whisper'), findsOneWidget);

          // Live reload with updated whisper cross-fades to new text.
          await tester.pumpWidget(
            _wrapApp(
              Scaffold(
                body: RoomFooterMark(
                  roomStyle: RoomStyle.fromPack(
                    pack2,
                    brightness: Brightness.dark,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Second whisper'), findsOneWidget);
          expect(find.text('First whisper'), findsNothing);
        },
      );
    },
  );

  group('Deliverable D: Safe allowlisted inline HTML, highlighter & shimmer', () {
    test(
      'parseSanitizedHexColor and parseSanitizedInlineStyle validate, clamp, and reject unsafe CSS',
      () {
        // Strict hex validation.
        expect(parseSanitizedHexColor('#abc'), const Color(0xFFAABBCC));
        expect(parseSanitizedHexColor('#E8B4A0'), const Color(0xFFE8B4A0));
        expect(parseSanitizedHexColor('red'), isNull);
        expect(parseSanitizedHexColor('rgb(255, 0, 0)'), isNull);
        expect(parseSanitizedHexColor('#12345678'), isNull);

        // Valid declarations with clamping.
        final parsed = parseSanitizedInlineStyle(
          'color: #E8B4A0; opacity: 0.05; font-size: 2.5em; letter-spacing: 9px; '
          'background-color: #A8C3BC; position: fixed; background-image: url(https://evil.example/a.png);',
          allowBackgroundColor: false,
        );
        expect(parsed.color, const Color(0xFFE8B4A0));
        expect(parsed.opacity, 0.25); // clamped floor
        expect(parsed.fontSizeScale, 1.35); // clamped ceiling
        expect(parsed.letterSpacingPx, 3.0); // clamped ceiling
        expect(parsed.backgroundColor, isNull); // blocked when not allowed

        // Clamping lower bounds & background-color when allowed.
        final markStyle = parseSanitizedInlineStyle(
          'background-color: #A8C3BC; opacity: 2.0; font-size: 0.2em; letter-spacing: -4px;',
          allowBackgroundColor: true,
        );
        expect(markStyle.backgroundColor, const Color(0xFFA8C3BC));
        expect(markStyle.opacity, 1.0);
        expect(markStyle.fontSizeScale, 0.75);
        expect(markStyle.letterSpacingPx, -0.5);

        // Disallowed CSS units & injection attempts rejected.
        final unsafe = parseSanitizedInlineStyle(
          'font-size: 48px; color: expression(alert(1)); '
          'letter-spacing: javascript:void(0); opacity: NaN;',
          allowBackgroundColor: true,
        );
        expect(unsafe.isEmpty, isTrue);

        // Shimmer attribute detection.
        expect(
          isShimmerSpanAttributes(const <String, String>{
            'data-effect': 'shimmer',
          }),
          isTrue,
        );
        expect(
          isShimmerSpanAttributes(const <String, String>{
            'data-shimmer': 'iridescent',
          }),
          isTrue,
        );
        expect(
          isShimmerSpanAttributes(const <String, String>{
            'data-shimmer': 'none',
          }),
          isFalse,
        );
      },
    );

    testWidgets(
      'RichInlineMarkdown renders allowlisted span/mark/small alongside Markdown and rejects XSS/remote images',
      (tester) async {
        final tappedLinks = <String>[];
        const sample = '''
Normal **bold** and *italic* with `inline_code` and [safe link](https://example.com).

<span style="color:#E8B4A0; opacity:0.8; font-size:1.15em; letter-spacing:1.2px">Warm ink</span>
<mark>Default wash</mark>
<mark style="background-color:#A8C3BC">Morandi wash</mark>
<small>Quiet whisper</small>
<script>alert("xss")</script>
<img src="https://evil.example/pixel.png" alt="tracker" />
<a href="javascript:alert(1)">unsafe anchor</a>
<span style="color:#FFF">unclosed graceful fallback
''';

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                child: RichInlineMarkdown(
                  data: sample,
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                  onTapLink: (url, _) => tappedLinks.add(url),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final spans = _collectAllTextSpans(tester);
        final combinedText = spans.map((s) => s.text ?? '').join();

        // Standard Markdown & safe inline HTML content preserved.
        expect(combinedText, contains('bold'));
        expect(combinedText, contains('Warm ink'));
        expect(combinedText, contains('Default wash'));
        expect(combinedText, contains('Morandi wash'));
        expect(combinedText, contains('Quiet whisper'));
        expect(combinedText, contains('unclosed graceful fallback'));

        // <script> content completely stripped.
        expect(combinedText, isNot(contains('alert("xss")')));

        // Zero Image widgets spawned from raw HTML <img>.
        expect(find.byType(Image), findsNothing);

        // Verify styled span attributes applied.
        final warmSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Warm ink'),
        );
        expect(warmSpan.style?.letterSpacing, 1.2);
        expect(warmSpan.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));

        // Verify <mark> background paint applied.
        final morandiSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Morandi wash'),
        );
        expect(morandiSpan.style?.background, isNotNull);
        expect(
          morandiSpan.style!.background!.color.r,
          closeTo(0xA8 / 255.0, 0.02),
        );

        // Verify <small> reduces font size to ~0.84x.
        final smallSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Quiet whisper'),
        );
        expect(smallSpan.style?.fontSize, lessThan(14.0));

        // No unsafe link triggered.
        expect(tappedLinks, isEmpty);
      },
    );

    testWidgets(
      'RichInlineMarkdown bounds nested font-size, preserves inner colors & Markdown links inside mark/span, blocks table/img URL leakage, and skips empty shimmer',
      (tester) async {
        final tappedLinks = <String>[];
        const baseFontSize = 14.0;
        const payload = '''
<span style="font-size:1.35em"><span style="font-size:1.35em"><span style="font-size:1.35em"><span style="font-size:1.35em">Bounded size</span></span></span></span>

<small><span style="color:#E8B4A0">Inner wins</span></small>

<mark>[Docs Link](https://example.com/docs)</mark>

<a href="https://evil.example/phish">Plain anchor label</a>

<img src="https://evil.example/hidden.png" />

<table><tr><td colspan="100">Cell A</td></tr></table>

<span data-effect="shimmer"></span>
''';

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SingleChildScrollView(
                child: RichInlineMarkdown(
                  data: payload,
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                  baseTextStyle: const TextStyle(
                    fontSize: baseFontSize,
                    color: Color(0xFFE4DFD7),
                  ),
                  onTapLink: (url, _) => tappedLinks.add(url),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final spans = _collectAllTextSpans(tester);
        final combinedText = spans.map((s) => s.text ?? '').join();

        // Nested 1.35em^4 must stay strictly clamped <= 1.35 * baseFontSize.
        final boundedSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Bounded size'),
        );
        expect(
          boundedSpan.style?.fontSize,
          lessThanOrEqualTo(baseFontSize * 1.35 + 0.01),
        );

        // Inner span color is preserved inside outer <small>.
        final innerSpan = spans.firstWhere(
          (s) => (s.text ?? '').contains('Inner wins'),
        );
        expect(innerSpan.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));

        // Markdown link inside <mark> keeps its LinkTextSpan & tap handler.
        final linkSpans = spans.whereType<LinkTextSpan>().toList();
        expect(
          linkSpans.any((l) => l.url == 'https://example.com/docs'),
          isTrue,
        );
        final docsLink = linkSpans.firstWhere(
          (l) => l.url == 'https://example.com/docs',
        );
        expect(docsLink.onTap, isNotNull);
        docsLink.onTap!.call();
        expect(tappedLinks, contains('https://example.com/docs'));

        // Raw <a> strips href cleanly; <img> is hidden with zero URL leakage.
        expect(combinedText, contains('Plain anchor label'));
        expect(combinedText, isNot(contains('evil.example/phish')));
        expect(combinedText, isNot(contains('evil.example/hidden.png')));
        expect(
          linkSpans.any((l) => l.url.contains('evil.example')),
          isFalse,
        );

        // Empty shimmer span mounts zero AnimationControllers.
        expect(find.byType(RichInlineShimmerText), findsNothing);
      },
    );

    testWidgets(
      'RoomStyle value equality, cached Room Markdown theme identity, and nested color+opacity preservation',
      (tester) async {
        const pack = PdaRoomPackData(
          colors: <String, int>{'accentWarm': 0xFFE8B4A0},
          ambientWhisper: 'Quiet stream',
        );
        final styleA = RoomStyle.fromPack(pack, brightness: Brightness.dark);
        final styleB = RoomStyle.fromPack(pack, brightness: Brightness.dark);
        expect(styleA, equals(styleB));
        expect(styleA.hashCode, equals(styleB.hashCode));

        late GptMarkdownThemeData theme1;
        late GptMarkdownThemeData theme2;
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Builder(
                builder: (context) {
                  theme1 = buildAssistantMarkdownTheme(
                    context,
                    colors: context.colors,
                    isDark: true,
                    isRoomMode: true,
                    roomStyle: styleA,
                  );
                  theme2 = buildAssistantMarkdownTheme(
                    context,
                    colors: context.colors,
                    isDark: true,
                    isRoomMode: true,
                    roomStyle: styleB,
                  );
                  return const RichInlineMarkdown(
                    data:
                        '<span style="color:#E8B4A0"><span style="opacity:0.6">Soft rose</span></span>',
                    isRoomMode: true,
                    roomStyle: RoomStyle.editorialNight,
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Identical Room Mode theme instance preserves GptMarkdown's segment cache.
        expect(identical(theme1, theme2), isTrue);

        // Nested opacity-only inner span keeps outer RGB color + inner alpha.
        final spans = _collectAllTextSpans(tester);
        final softRose = spans.firstWhere(
          (s) => (s.text ?? '').contains('Soft rose'),
        );
        expect(softRose.style?.color?.r, closeTo(0xE8 / 255.0, 0.02));
        expect(softRose.style?.color?.a, closeTo(0.6, 0.05));
      },
    );

    testWidgets(
      'RichInlineShimmerText animates smoothly, respects disableAnimations, and disposes cleanly',
      (tester) async {
        // 1. Active shimmer animation + clean disposal on unmount.
        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: RichInlineMarkdown(
                data:
                    'Hold <span data-effect="shimmer">starlight</span> and '
                    '<span data-shimmer="iridescent">prism</span>.',
                isRoomMode: true,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byType(RichInlineShimmerText), findsNWidgets(2));
        expect(
          find.byKey(const ValueKey<String>('rich-inline-shimmer-active')),
          findsNWidgets(2),
        );

        // Advance animation several frames and unmount to verify clean dispose.
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        await tester.pumpAndSettle();
        expect(find.byType(RichInlineShimmerText), findsNothing);

        // 2. Respects MediaQuery.disableAnimationsOf(context) == true.
        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: RichInlineMarkdown(
                data: '<span data-effect="shimmer">still starlight</span>',
                isRoomMode: true,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('rich-inline-shimmer-static')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('rich-inline-shimmer-active')),
          findsNothing,
        );
      },
    );
  });
}
