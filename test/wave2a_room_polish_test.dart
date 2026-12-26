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
import 'package:polyglot_mobile/ui/sky_islands/sky_island_solo_composer.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/widgets/floating_island.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/transcript_entry_card.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';
import 'support/wire_fixtures.dart';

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

void main() {
  group('Deliverable A: Unified global Room/Studio persistence', () {
    test(
      'global uiMode defaults to room regardless of session workspacePath and persists cleanly',
      () async {
        const settings = PdaSettings();
        expect(settings.uiMode, PdaSettings.uiModeRoom);

        final controller = await _makeController();
        addTearDown(controller.dispose);
        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(controller.isRoomMode, isTrue);

        await controller.setUiMode(PdaSettings.uiModeStudio);
        expect(controller.uiMode, PdaSettings.uiModeStudio);
        expect(controller.isStudioMode, isTrue);
      },
    );

    testWidgets(
      'ChatScreen opens in Room by default and AppBar pull-down toggle survives ChatScreen rebuilds',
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
                  'type': kWireAssistantMessage,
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

        // Starts in Room mode despite non-empty workspacePath; idle crown
        // hides the ROOM badge at rest and reveals mode badges transiently.
        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(find.text('ROOM'), findsNothing);

        // Stage-1 drag on Top Arc dial switches ROOM -> STUDIO and reveals
        // the transient STUDIO confirmation badge.
        await tester.drag(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
          const Offset(0, 72),
        );
        await tester.pumpAndSettle();
        expect(controller.uiMode, PdaSettings.uiModeStudio);
        expect(find.text('STUDIO'), findsOneWidget);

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

        // Global Studio mode survives navigation/remount (idle badge hidden).
        expect(controller.uiMode, PdaSettings.uiModeStudio);
        expect(find.text('STUDIO'), findsNothing);

        // Stage-1 drag again returns to Room mode and verifies persistence.
        await tester.drag(
          find.byKey(const ValueKey<String>('chat-top-arc-dial')),
          const Offset(0, 72),
        );
        await tester.pumpAndSettle();
        expect(controller.uiMode, PdaSettings.uiModeRoom);
        expect(find.text('ROOM'), findsOneWidget);
        final saved = await store.load();
        expect(saved.uiMode, PdaSettings.uiModeRoom);
      },
    );
  });

  group('Deliverable B: Home Screen Dual-Face (Living Room vs Studio)', () {
    test('PdaSettings uiMode defaults to room and persists round-trip', () {
      const defaults = PdaSettings();
      expect(defaults.uiMode, PdaSettings.uiModeRoom);

      final studio = defaults.copyWith(uiMode: PdaSettings.uiModeStudio);
      final parsed = PdaSettings.fromJson(studio.toJson());
      expect(parsed.uiMode, PdaSettings.uiModeStudio);

      final invalid = PdaSettings.fromJson(const <String, Object?>{
        'uiMode': 'unexpected_value',
      });
      expect(invalid.uiMode, PdaSettings.uiModeRoom);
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

        // Unified Sky Islands Home starts in Room mode by default.
        expect(controller.isRoomMode, isTrue);
        expect(
          find.byKey(const ValueKey<String>('home-archipelago-scaffold')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
          findsOneWidget,
        );
        expect(find.text('Quiet Desk'), findsOneWidget);
        expect(find.text('Evening journal'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          findsOneWidget,
        );
        expect(find.byType(FloatingActionButton), findsNothing);

        // Zero DevOps dashboard clutter in Room mode.
        expect(find.text('Providers'), findsNothing);
        expect(find.text('2319'), findsNothing);
        expect(find.text('Gemini Neon'), findsNothing);
        expect(find.text(kLocalPhoneNodeName), findsNothing);

        // Remote sessions hidden from Room list behind quiet Studio cue.
        expect(find.text('Build pipeline'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('home-room-remote-cue')),
          findsOneWidget,
        );

        // Stage-1 drag on centered Top Crown switches Room -> Studio.
        await tester.drag(
          find.byKey(const ValueKey<String>('home-top-arc-dial')),
          const Offset(0, 72),
        );
        await tester.pumpAndSettle();

        expect(controller.isStudioMode, isTrue);
        expect(find.text('Quiet Desk'), findsOneWidget);
        expect(find.text('Build pipeline'), findsOneWidget);
        expect(find.text('Providers'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
          findsOneWidget,
        );

        final persisted = await store.load();
        expect(persisted.uiMode, PdaSettings.uiModeStudio);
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
          find.byKey(const ValueKey<String>('home-reconnect-button')),
          findsOneWidget,
        );

        // With an error local session and a remote session:
        // - Error session exposes visible "Error" label (not color-only).
        // - Quiet remote cue satisfies >=44dp touch target height.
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
        final remoteCueSize = tester.getSize(
          find.byKey(const ValueKey<String>('home-room-remote-cue')),
        );
        expect(remoteCueSize.height, greaterThanOrEqualTo(44.0));

        // Verify TalkBack/VoiceOver activation actions remain wired alongside
        // single-read semantics on Top Crown, remote cue, and session rows.
        final semanticsHandle = tester.ensureSemantics();
        try {
          final crownSem = tester.getSemantics(
            find.byKey(const ValueKey<String>('home-top-arc-dial')),
          );
          expect(
            crownSem.getSemanticsData().hasAction(SemanticsAction.customAction),
            isTrue,
          );

          final remoteSem = tester.getSemantics(
            find.byKey(const ValueKey<String>('home-room-remote-cue')),
          );
          expect(
            remoteSem.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );

          final rowSem = tester.getSemantics(
            find.byKey(
              const ValueKey<String>(
                'home-session-row-$kLocalPhoneNodeId-sess-err-1',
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

          // Single-layer Sculptural Voice Note Island rendered via FloatingIsland
          // with warm userSlipBg & 36px play orb (zero outer card double-nesting).
          final slipFinder = find.byKey(
            const ValueKey<String>('voice-bubble-voice-room-1'),
          );
          expect(slipFinder, findsOneWidget);
          final slipIsland = tester.widget<FloatingIsland>(slipFinder);
          expect(slipIsland.backgroundColor, RoomStyle.editorialNight.userSlipBg);

          final playOrb = tester.widget<Container>(
            find.byKey(const ValueKey<String>('voice-play-voice-room-1')),
          );
          final orbDeco = playOrb.decoration! as BoxDecoration;
          expect(orbDeco.color, RoomStyle.editorialNight.accentWarm);

          // No robotic device header, codec spam, or stray star icon on card face.
          expect(find.text('Polyglot PDA'), findsNothing);
          expect(find.text('AAC'), findsNothing);
          expect(find.byIcon(Icons.star_outline_rounded), findsNothing);

          // Short transcript renders cleanly in full without overflow expand cue.
          expect(
            find.text('Good evening, checking in quietly.'),
            findsOneWidget,
          );
          expect(find.text('Expand'), findsNothing);
        },
      );

      testWidgets(
        'Room Mode SkyIslandAcousticHalo & interior SkyIslandVoiceTranscript harmonize cleanly',
        (tester) async {
          const snapshot = PdaVoiceRecordingSnapshot(
            isRecording: true,
            elapsedMs: 4000,
            confirmedText: 'Testing warm voice transcript',
            livePeaks: <int>[20, 50, 80],
          );
          await tester.pumpWidget(
            _wrapApp(
              Scaffold(
                body: Center(
                  child: SkyIslandAcousticHalo(
                    active: true,
                    borderRadius: BorderRadius.circular(
                      SkyIslandTokens.composerRoomRadius,
                    ),
                    accentColor: RoomStyle.editorialNight.accentWarm,
                    rmsLevel: 0.6,
                    elapsedMs: snapshot.elapsedMs,
                    isCancelArmed: false,
                    isHandsFree: false,
                    child: SkyIslandSurface(
                      radius: SkyIslandTokens.composerRoomRadius,
                      frostedBlurSigma: SkyIslandTokens.frostedBlurSigmaChrome,
                      child: const SkyIslandVoiceTranscript(
                        snapshot: snapshot,
                        isCancelArmed: false,
                        isHandsFree: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('00:04'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(SkyIslandSurface),
              matching: find.byKey(
                const ValueKey<String>('voice-recorder-live-caption'),
              ),
            ),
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

}
