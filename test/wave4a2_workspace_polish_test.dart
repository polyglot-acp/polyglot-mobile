import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_audio_bridge.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/morphing_bubble_dock.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/room_quote_strip.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_capsule_card.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_engine.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_models.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_overlay_layers.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool isRoomMode = true,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  final base = buildPolyglotTheme(
    brightness: brightness,
    accentId: 'supernova',
  );
  final surface = PolyglotSurfaceTheme.resolve(
    isRoomMode: isRoomMode,
    roomStyle: brightness == Brightness.light
        ? RoomStyle.editorialLight
        : RoomStyle.editorialNight,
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
      builder: viewInsets == EdgeInsets.zero
          ? null
          : (context, appChild) => MediaQuery(
              data: MediaQuery.of(context).copyWith(viewInsets: viewInsets),
              child: appChild!,
            ),
      home: child,
    ),
  );
}

final class _FakeAudioBridge implements PdaVoiceAudioBridge {
  final StreamController<VoicePcmFrame> _pcm =
      StreamController<VoicePcmFrame>.broadcast();
  final StreamController<PdaVoicePlaybackState> _playback =
      StreamController<PdaVoicePlaybackState>.broadcast();

  @override
  bool get isSupported => true;

  @override
  Stream<VoicePcmFrame> get pcmFrames => _pcm.stream;

  @override
  Stream<PdaVoicePlaybackState> get playbackStates => _playback.stream;

  @override
  Future<bool> hasRecordPermission() async => true;

  @override
  Future<bool> requestRecordPermission() async => true;

  @override
  Future<bool> startRecording({String? voiceDir}) async => true;

  @override
  Future<VoiceRecordingArtifact?> stopRecording() async => null;

  @override
  Future<void> cancelRecording() async {}

  @override
  Future<void> playAudio({
    required String voiceId,
    required String path,
    int positionMs = 0,
  }) async {}

  @override
  Future<void> pauseAudio() async {}

  @override
  Future<void> resumeAudio() async {}

  @override
  Future<void> seekAudio(int positionMs) async {}

  @override
  Future<void> stopAudio() async {}

  void dispose() {
    unawaited(_pcm.close());
    unawaited(_playback.close());
  }
}

final class _FakeLocalCreateHarness {
  _FakeLocalCreateHarness(this.supportDir) {
    final runtimeDir = p.join(supportDir.path, 'runtime');
    final workspacesDir = p.join(supportDir.path, 'workspaces');
    service = LocalAcpdService(
      supportDirProvider: () async => supportDir,
      testEnvelopeSender: _onOutbound,
      testEngineEvents: _events.stream,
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
        runtimeDir: runtimeDir,
        workspacesDir: workspacesDir,
        execProbeState: LocalExecProbeState.passed,
        execProbeDetail: 'ELF execve() OK',
      ),
    );
  }

  final Directory supportDir;
  final List<HubEnvelope> sent = <HubEnvelope>[];
  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  late final LocalAcpdService service;

  void _onOutbound(HubEnvelope env) {
    sent.add(env);
    if (env.type == HubMessageType.sessionCreate) {
      final agentId = (env.payload['agentId'] as String?) ?? 'demo-acp';
      final workspacePath =
          (env.payload['workspacePath'] as String?) ?? '/tmp/example-ws';
      final projectId = env.payload['projectId'] as String?;
      _events.add(<String, Object?>{
        'version': 1,
        'id': 'ack_${env.id}',
        'type': HubMessageType.ack,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'nodeId': kLocalPhoneNodeId,
        'correlationId': env.id,
        'payload': <String, Object?>{
          'ok': true,
          'detail': 'session_created',
          'session': <String, Object?>{
            'id': 'sess-created-001',
            'nodeId': kLocalPhoneNodeId,
            'title': 'New Context Session',
            'agentId': agentId,
            'status': 'idle',
            'workspacePath': workspacePath,
            'projectId': projectId,
          },
        },
      });
    } else if (env.type == HubMessageType.sessionSubscribe) {
      final sessionId = (env.payload['sessionId'] as String?) ?? 'sess-created-001';
      _events.add(<String, Object?>{
        'version': 1,
        'id': 'snap_$sessionId',
        'type': HubMessageType.sessionSnapshot,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'nodeId': kLocalPhoneNodeId,
        'payload': <String, Object?>{
          'sessionId': sessionId,
          'seq': 1,
          'header': <String, Object?>{
            'id': sessionId,
            'nodeId': kLocalPhoneNodeId,
            'title': 'New Context Session',
            'agentId': 'demo-acp',
            'status': 'idle',
            'workspacePath': '/tmp/example-ws',
          },
          'entries': const <Object?>[],
        },
      });
    }
  }

  void dispose() {
    unawaited(_events.close());
    service.dispose();
  }
}

Future<PdaController> _buildController({
  required _FakeAudioBridge bridge,
  bool spatialWorkspaceEnabled = true,
  bool isRoomMode = true,
  LocalAcpdService? localAcpdService,
}) async {
  final store = MemoryPdaSettingsStore(
    PdaSettings(
      serverUrl: 'https://hub.example.com',
      token: 'pgt_example0001',
      uiMode: isRoomMode ? PdaSettings.uiModeRoom : PdaSettings.uiModeStudio,
      spatialWorkspaceEnabled: spatialWorkspaceEnabled,
    ),
  );
  final controller = PdaController(
    settingsStore: store,
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    localAcpdService: localAcpdService,
    autoReconnect: false,
    enableLocalAcpd: localAcpdService != null,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void _seedSession(
  PdaController controller, {
  required String sessionId,
  required String title,
  required List<Map<String, Object?>> entries,
  String workspacePath = '/tmp/example-ws',
  String agentId = 'demo-acp',
  String? projectId,
}) {
  controller.mirrorStore.handleSessionSnapshot(
    HubEnvelope(
      type: HubMessageType.sessionSnapshot,
      nodeId: kLocalPhoneNodeId,
      payload: <String, Object?>{
        'sessionId': sessionId,
        'seq': entries.length,
        'header': <String, Object?>{
          'id': sessionId,
          'nodeId': kLocalPhoneNodeId,
          'title': title,
          'agentId': agentId,
          'currentModelLabel': 'Gemini',
          'status': 'idle',
          'workspacePath': workspacePath,
          'projectId': projectId,
          'entryCount': entries.length,
        },
        'entries': entries,
      },
    ),
  );
}

WorkspaceCardItem _syntheticCard(
  int index, {
  String sessionId = 'sess-demo',
  String sessionTitle = 'Demo Session',
  String role = 'assistant',
}) {
  return WorkspaceCardItem(
    id: WorkspaceCardItem.buildCardId(
      nodeId: kLocalPhoneNodeId,
      sessionId: sessionId,
      entryId: 'entry-$index',
    ),
    nodeId: kLocalPhoneNodeId,
    sessionId: sessionId,
    sessionTitle: sessionTitle,
    entryId: 'entry-$index',
    role: role,
    kind: role == 'user'
        ? WorkspaceCardKind.user
        : WorkspaceCardKind.assistant,
    title: 'Context snippet $index',
    preview: 'Body content for snippet $index.',
    fullText: 'Full context paragraph number $index from $sessionTitle.',
    timestamp: '10:0${index % 10}',
  );
}

void main() {
  group('Wave 4A.2 Unit: Quoted Prompt Parser & Markdown Export', () {
    test(
      'parseQuotedUserPrompt splits 1-segment and 10-segment formatted quotes cleanly',
      () {
        final singleCards = <WorkspaceCardItem>[_syntheticCard(1)];
        final singleSnippet = SingularityWorkspaceController.formatCardsForQuote(
          singleCards,
          currentSessionId: 'other-session',
        );
        final singlePayload = formatPromptWithQuote(
          'Please double-check this.',
          singleSnippet,
        );
        final parsedSingle = parseQuotedUserPrompt(singlePayload);
        expect(parsedSingle.hasQuotes, isTrue);
        expect(parsedSingle.segments.length, 1);
        expect(parsedSingle.segments.single.source, contains('Demo Session'));
        expect(
          parsedSingle.segments.single.body,
          contains('Full context paragraph number 1'),
        );
        expect(parsedSingle.userBody, 'Please double-check this.');

        final tenCards = <WorkspaceCardItem>[
          for (var i = 1; i <= 10; i++) _syntheticCard(i),
        ];
        final tenSnippet = SingularityWorkspaceController.formatCardsForQuote(
          tenCards,
          currentSessionId: 'other-session',
        );
        final tenPayload = formatPromptWithQuote('Boom', tenSnippet);
        final parsedTen = parseQuotedUserPrompt(tenPayload);
        expect(parsedTen.hasQuotes, isTrue);
        expect(parsedTen.segments.length, 10);
        expect(parsedTen.userBody, 'Boom');
        expect(
          parsedTen.segments.last.body,
          contains('Full context paragraph number 10'),
        );

        // Plain user prompt without leading `> ` stays untouched.
        final plain = parseQuotedUserPrompt('Just a normal message');
        expect(plain.hasQuotes, isFalse);
        expect(plain.userBody, 'Just a normal message');

        // GitHub callout inside quote is NOT mistaken for a source header.
        final calloutQuote = parseQuotedUserPrompt(
          '> [Source · Assistant · 10:01]\n> [!NOTE]\n> Keep TLS enabled.\n\nConfirm?',
        );
        expect(calloutQuote.segments.length, 1);
        expect(calloutQuote.segments.single.source, 'Source · Assistant · 10:01');
        expect(calloutQuote.userBody, 'Confirm?');

        // Fenced TOML/JSON code blocks containing `[dependencies]` or `[1, 2, 3]`
        // must NOT split into bogus segments.
        const tomlCodeBlock =
            '[Config · Assistant · 10:02]\n'
            '```toml\n'
            '[dependencies]\n'
            'tokio = "1.0"\n'
            'features = ["full"]\n'
            '```\n'
            '```json\n'
            '[1, 2, 3]\n'
            '```';
        final tomlPayload = formatPromptWithQuote('Update version?', tomlCodeBlock);
        final parsedToml = parseQuotedUserPrompt(tomlPayload);
        expect(parsedToml.segments.length, 1);
        expect(parsedToml.segments.single.source, 'Config · Assistant · 10:02');
        expect(parsedToml.segments.single.body, contains('[dependencies]'));
        expect(parsedToml.segments.single.body, contains('[1, 2, 3]'));
        expect(parsedToml.userBody, 'Update version?');
      },
    );
  });

  group('Wave 4A.2 Physics: Dynamic Dock Bottom Wall & Soft Keyboard Lift', () {
    test(
      'island released inside 200dp dock zone rebounds strictly above bottom wall',
      () {
        final store = SingularityWorkspaceController();
        addTearDown(store.dispose);
        final singularity = SingularityStageState(store: store);
        final islands = <SkyIslandBody>[];
        final waves = <HorizonWaveRipple>[];
        final engine = SkyIslandsPhysicsEngine(
          singularity: singularity,
          islands: islands,
          waves: waves,
          warmAccent: const Color(0xFFD9A566),
          onEmitWave: (_, _, {startRadius = 22.0, maxRadius = 64.0, durationSec = 0.44, isHorizonWave = false}) {},
          hapticsEnabled: false,
        );
        const stageSize = Size(390, 844);
        const safePadding = EdgeInsets.only(top: 44, bottom: 24);
        const dockHeight = 200.0;

        final card = _syntheticCard(1);
        // Drop near bottom-left (outside bottom-right Black Hole capture zone)
        // right inside the 200dp composer dock zone (y = 760).
        final body = SkyIslandBody(
          id: card.id,
          card: card,
          position: const Offset(110, 760),
          zOrder: 1,
          compactWidth: SkyIslandBody.compactWidthForViewport(stageSize.width),
        );
        islands.add(body);

        for (var i = 0; i < 120; i++) {
          engine.step(
            dt: 1 / 60,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stageSize,
            safePadding: safePadding,
            bottomDockHeight: dockHeight,
            keyboardOpen: false,
          );
        }

        final bottomEdge = body.position.dy + SkyIslandBody.compactHeight * 0.5;
        expect(
          bottomEdge,
          lessThanOrEqualTo(stageSize.height - dockHeight - 9.0),
          reason:
              'Uncaptured capsule must rebound strictly above 200dp dock wall',
        );
        expect(store.isEmpty, isTrue);
      },
    );

    test(
      'soft keyboard open lifts singularity center and capture throat cleanly above shrunk viewport dock',
      () {
        const shrunkStage = Size(390, 544); // 844 - 300 keyboard viewInsets
        const dockHeight = 112.0;

        final normalCenter = SkyIslandsSingularityGeometry.singularityCenter(
          const Size(390, 844),
          bottomDockHeight: dockHeight,
          keyboardOpen: false,
        );
        final kbCenter = SkyIslandsSingularityGeometry.singularityCenter(
          shrunkStage,
          bottomDockHeight: dockHeight,
          keyboardOpen: true,
        );

        expect(kbCenter.dy, lessThan(normalCenter.dy - 300.0));
        final visibleHorizonTopY =
            kbCenter.dy - SkyIslandsSingularityGeometry.horizonRadius(shrunkStage);
        expect(
          visibleHorizonTopY,
          lessThan(shrunkStage.height - dockHeight),
          reason:
              'Visible event horizon rim must lift cleanly above shrunk dock',
        );

        // Capsule released near the lifted bottom-right corner captures cleanly.
        final releasePoint = Offset(
          shrunkStage.width - 36.0,
          kbCenter.dy - 36.0,
        );
        expect(
          SkyIslandsSingularityGeometry.shouldCaptureOnRelease(
            position: releasePoint,
            releaseVelocity: const Offset(120, 120),
            stageSize: shrunkStage,
            tuning: SkyPhysicsTuning.defaults,
            effectiveMass: 1.0,
            bottomDockHeight: dockHeight,
            keyboardOpen: true,
          ),
          isTrue,
        );
      },
    );

    test(
      'accordion expand and scatterGroup respect 200dp bottomDockHeight without pinning cards over dock',
      () {
        final store = SingularityWorkspaceController();
        addTearDown(store.dispose);
        final singularity = SingularityStageState(store: store);
        final islands = <SkyIslandBody>[];
        final waves = <HorizonWaveRipple>[];
        final engine = SkyIslandsPhysicsEngine(
          singularity: singularity,
          islands: islands,
          waves: waves,
          warmAccent: const Color(0xFFD9A566),
          onEmitWave: (_, _, {startRadius = 22.0, maxRadius = 64.0, durationSec = 0.44, isHorizonWave = false}) {},
          hapticsEnabled: false,
        );
        const stageSize = Size(390, 844);
        const safePadding = EdgeInsets.only(top: 44, bottom: 24);
        const dockHeight = 200.0;
        final dockTopWall = stageSize.height - dockHeight - 10.0;

        // 1) Accordion expand on stacked column right above 200dp dock.
        final topCard = SkyIslandBody(
          id: _syntheticCard(1).id,
          card: _syntheticCard(1),
          position: const Offset(180, 520),
          zOrder: 1,
          compactWidth: 180,
        );
        final bottomCard = SkyIslandBody(
          id: _syntheticCard(2).id,
          card: _syntheticCard(2),
          position: const Offset(180, 570),
          zOrder: 2,
          compactWidth: 180,
        );
        islands.addAll(<SkyIslandBody>[topCard, bottomCard]);
        engine.toggleExpandedIsland(
          topCard,
          stageSize: stageSize,
          safePadding: safePadding,
          bottomDockHeight: dockHeight,
        );
        for (var i = 0; i < 90; i++) {
          engine.step(
            dt: 1 / 60,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stageSize,
            safePadding: safePadding,
            bottomDockHeight: dockHeight,
            keyboardOpen: false,
          );
        }
        expect(
          bottomCard.position.dy + SkyIslandBody.compactHeight * 0.5,
          lessThanOrEqualTo(dockTopWall + 1.0),
          reason: 'Accordion neighbor must stay above 200dp dock',
        );

        // 2) scatterGroup on a 3-card fused group right above 200dp dock.
        islands.clear();
        final group = SkyIslandBody(
          id: _syntheticCard(3).id,
          card: _syntheticCard(3),
          position: const Offset(180, 610),
          zOrder: 3,
          compactWidth: 180,
        );
        group.members.addAll(<WorkspaceCardItem>[
          _syntheticCard(4),
          _syntheticCard(5),
        ]);
        islands.add(group);
        var z = 10;
        final scattered = engine.scatterGroup(
          group: group,
          allocateZOrder: () => ++z,
          stageSize: stageSize,
          safePadding: safePadding,
          bottomDockHeight: dockHeight,
        );
        for (var i = 0; i < 90; i++) {
          engine.step(
            dt: 1 / 60,
            tuning: SkyPhysicsTuning.defaults,
            stageSize: stageSize,
            safePadding: safePadding,
            bottomDockHeight: dockHeight,
            keyboardOpen: false,
          );
        }
        for (final card in scattered) {
          expect(
            card.position.dy + SkyIslandBody.compactHeight * 0.5,
            lessThanOrEqualTo(dockTopWall + 1.0),
            reason: 'Scattered group card must stay above 200dp dock',
          );
        }
      },
    );
  });

  group('Wave 4A.2 Integration: All 6 Real-Device Upgrade Contracts', () {
    testWidgets(
      '1. Layer 4.2 sits above MorphingBubbleDock without blocking composer tap/typing',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-zorder',
          title: 'Z-Order Check',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'zo-1',
              'type': 'assistant_message',
              'text': 'Single block message ready to float above composer.',
              'timestamp': '2026-12-25T10:00:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-zorder',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Confirm Z-Order: SkyIslandsPhysicsStageOverlay is mounted AFTER
        // MorphingBubbleDock inside the main ChatScreen Stack.
        final stackElement = tester.element(
          find
              .ancestor(
                of: find.byType(SkyIslandsPhysicsStageOverlay),
                matching: find.byType(Stack),
              )
              .first,
        );
        final childElements = <Element>[];
        stackElement.visitChildren(childElements.add);
        int findSlotIndex(Type targetType) {
          for (var i = 0; i < childElements.length; i++) {
            var found = false;
            void scan(Element el) {
              if (el.widget.runtimeType == targetType) {
                found = true;
                return;
              }
              if (!found) el.visitChildren(scan);
            }
            scan(childElements[i]);
            if (found) return i;
          }
          return -1;
        }
        final dockIdx = findSlotIndex(MorphingBubbleDock);
        final stageIdx = findSlotIndex(SkyIslandsPhysicsStageOverlay);
        expect(dockIdx, greaterThanOrEqualTo(0));
        expect(stageIdx, greaterThan(dockIdx));

        // Peel the message so a floating capsule is live on Layer 4.2.
        final msgFinder = find.textContaining(
          'Single block message',
          findRichText: true,
        );
        final gesture = await tester.startGesture(tester.getCenter(msgFinder));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(22, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);

        // Composer TextField remains 100% interactive with zero pointer blockage.
        final inputFinder = find.byType(TextField);
        expect(inputFinder, findsOneWidget);
        await tester.tap(inputFinder);
        await tester.pump();
        await tester.enterText(inputFinder, 'Typing works under Layer 4.2');
        await tester.pump();
        expect(find.text('Typing works under Layer 4.2'), findsOneWidget);
      },
    );

    testWidgets(
      '1b. Soft keyboard viewInsets.bottom = 300 keeps lifted Black Hole horizon capturable',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-kb',
          title: 'Keyboard Capture',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'kb-1',
              'type': 'assistant_message',
              'text': 'Peel this while soft keyboard is open at 300dp.',
              'timestamp': '2026-12-25T10:05:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-kb',
            ),
            viewInsets: const EdgeInsets.only(bottom: 300),
          ),
        );
        await tester.pumpAndSettle();

        final overlay = tester.widget<SkyIslandsPhysicsStageOverlay>(
          find.byType(SkyIslandsPhysicsStageOverlay),
        );
        expect(overlay.stageController.keyboardOpen, isTrue);

        final msgFinder = find.textContaining(
          'soft keyboard is open',
          findRichText: true,
        );
        expect(msgFinder, findsOneWidget);

        final gesture = await tester.startGesture(tester.getCenter(msgFinder));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(22, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);

        // Drag into the lifted bottom-right capture region (above 300dp keyboard
        // and composer dock).
        final stage = overlay.stageController;
        final liftedSingularity =
            SkyIslandsSingularityGeometry.singularityCenter(
              stage.stageSize,
              bottomDockHeight: stage.bottomDockHeight,
              keyboardOpen: true,
            );
        await gesture.moveTo(
          Offset(
            (liftedSingularity.dx - 32).clamp(20.0, 380.0),
            (liftedSingularity.dy - 36).clamp(80.0, 520.0),
          ),
        );
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up();
        await tester.pumpAndSettle();

        expect(controller.singularityWorkspace.totalCardCount, 1);
      },
    );

    testWidgets(
      '2. Lossless peel keeps full original text & height intact with 2px warm-gold bar and quiet badge',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        const longBody =
            'Lossless extraction invariant: this multi-line assistant paragraph '
            'must never collapse into a dimmed placeholder or jump the list '
            'scroll offset when peeled onto the floating stage or Black Hole.';
        _seedSession(
          controller,
          sessionId: 'sess-lossless',
          title: 'Lossless Check',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'll-1',
              'type': 'assistant_message',
              'text': longBody,
              'timestamp': '2026-12-25T10:10:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-lossless',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cardId = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-lossless',
          entryId: 'll-1',
        );
        final timelineList = find.byType(ListView);
        final textFinder = find.descendant(
          of: timelineList,
          matching: find.textContaining(
            'Lossless extraction invariant',
            findRichText: true,
          ),
        );
        final beforeHeight = tester.getSize(textFinder).height;

        // Peel into floating state.
        final gesture = await tester.startGesture(tester.getCenter(textFinder));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(textFinder, findsOneWidget);
        expect(
          (tester.getSize(textFinder).height - beforeHeight).abs(),
          lessThan(1.0),
        );
        expect(
          find.byKey(ValueKey<String>('peeled-accent-bar-$cardId')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('peeled-badge-$cardId')),
          findsOneWidget,
        );
        expect(find.text('悬浮'), findsOneWidget);

        // Drop into Black Hole.
        await gesture.moveTo(const Offset(350, 770));
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.up();
        await tester.pumpAndSettle();

        expect(textFinder, findsOneWidget);
        expect(
          (tester.getSize(textFinder).height - beforeHeight).abs(),
          lessThan(1.0),
        );
        expect(
          find.byKey(ValueKey<String>('peeled-accent-bar-$cardId')),
          findsOneWidget,
        );
        expect(find.text('黑洞'), findsOneWidget);
      },
    );

    testWidgets(
      '3. Multi-block assistant_message peels per block (<mark> & code block), supports 浮起 & 取整条',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        const multiBlockMarkdown =
            'Intro overview paragraph before highlighted finding.\n\n'
            'Critical finding: <mark>always clamp dock bottom wall</mark> cleanly.\n\n'
            '```dart\nfinal wallOffset = 10.0;\n```\n\n'
            '> [!NOTE]\n> Keep release manifests HTTPS strict.';

        _seedSession(
          controller,
          sessionId: 'sess-blocks',
          title: 'Block Granularity',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'mb-1',
              'type': 'assistant_message',
              'text': multiBlockMarkdown,
              'timestamp': '2026-12-25T10:15:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-blocks',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final block0Id = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-blocks',
          entryId: 'mb-1',
          blockIndex: 0,
        );
        final block1Id = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-blocks',
          entryId: 'mb-1',
          blockIndex: 1,
        );
        final block2Id = WorkspaceCardItem.buildCardId(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-blocks',
          entryId: 'mb-1',
          blockIndex: 2,
        );

        // A. Zero-Lift horizontal peel on Block 1 (<mark> highlight paragraph).
        final markFinder = find.textContaining(
          'always clamp dock bottom wall',
          findRichText: true,
        );
        expect(markFinder, findsOneWidget);
        final gesture = await tester.startGesture(tester.getCenter(markFinder));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(24, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(find.byType(FreeFloatingIslandCard), findsOneWidget);
        expect(
          find.byKey(ValueKey<String>('peeled-accent-bar-$block1Id')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey<String>('peeled-accent-bar-$block0Id')),
          findsNothing,
        );
        expect(
          find.byKey(ValueKey<String>('peeled-accent-bar-$block2Id')),
          findsNothing,
        );

        final floatedBlock1 = tester.widget<FreeFloatingIslandCard>(
          find.byType(FreeFloatingIslandCard),
        );
        expect(floatedBlock1.body.card.blockIndex, 1);
        expect(floatedBlock1.body.card.kind, WorkspaceCardKind.note);

        // B. Tap the floating block capsule to expand -> tap `取整条` fallback.
        await tester.tap(find.byType(FreeFloatingIslandCard));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        final promoteFinder = find.byKey(
          ValueKey<String>('capsule-promote-full-$block1Id'),
        );
        expect(promoteFinder, findsOneWidget);
        await tester.tap(promoteFinder);
        await tester.pumpAndSettle();

        final promotedCard = tester.widget<FreeFloatingIslandCard>(
          find.byType(FreeFloatingIslandCard),
        );
        expect(promotedCard.body.card.isBlockExcerpt, isFalse);
        expect(promotedCard.body.card.fullText, contains('Intro overview'));

        // Collapse expanded capsule so timeline is unobstructed.
        await tester.tap(find.byType(FreeFloatingIslandCard));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        // C. Tap the fenced code block -> tap `浮起` inside RoomParagraphQuoteBar.
        final codeBlockFinder = find.byKey(
          const ValueKey<String>('assistant-code-block-mb-1::code-2'),
        );
        expect(codeBlockFinder, findsOneWidget);
        await tester.tap(codeBlockFinder);
        await tester.pumpAndSettle();

        final floatBtn = find.byKey(
          const ValueKey<String>('room-paragraph-float-btn'),
        );
        expect(floatBtn, findsOneWidget);
        await tester.tap(floatBtn);
        await tester.pumpAndSettle();

        expect(
          find.byKey(ValueKey<String>('peeled-accent-bar-$block2Id')),
          findsOneWidget,
        );
        expect(find.byType(FreeFloatingIslandCard), findsNWidgets(2));
      },
    );

    testWidgets(
      '4. User bubbles with 1-segment & 10-segment quotes collapse cleanly into pills and expand on tap',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeAudioBridge();
        final controller = await _buildController(bridge: bridge);
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        final oneQuoteSnippet =
            SingularityWorkspaceController.formatCardsForQuote(
              <WorkspaceCardItem>[_syntheticCard(1)],
              currentSessionId: 'other-session',
            );
        final tenQuoteSnippet =
            SingularityWorkspaceController.formatCardsForQuote(
              <WorkspaceCardItem>[
                for (var i = 1; i <= 10; i++) _syntheticCard(i),
              ],
              currentSessionId: 'other-session',
            );

        _seedSession(
          controller,
          sessionId: 'sess-quotes',
          title: 'Collapsed Quotes',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'u-one',
              'type': 'user_prompt',
              'text': formatPromptWithQuote('Single check', oneQuoteSnippet),
              'timestamp': '2026-12-25T10:20:00Z',
            },
            <String, Object?>{
              'id': 'u-ten',
              'type': 'user_prompt',
              'text': formatPromptWithQuote('Boom', tenQuoteSnippet),
              'timestamp': '2026-12-25T10:21:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-quotes',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Both user bodies are cleanly visible, while the raw 10-paragraph quote
        // wall is collapsed by default.
        expect(find.text('Single check'), findsOneWidget);
        expect(find.text('Boom'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-single')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-multi')),
          findsOneWidget,
        );
        expect(find.textContaining('引用 10 段上下文'), findsOneWidget);
        expect(
          find.textContaining('Full context paragraph number 10'),
          findsNothing,
        );

        // Tap 10-segment pill to expand in-place -> all 10 bodies become visible.
        await tester.tap(
          find.byKey(const ValueKey<String>('user-quote-pill-multi')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Full context paragraph number 10'),
          findsOneWidget,
        );

        // Tap again to collapse cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('user-quote-pill-multi')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Full context paragraph number 10'),
          findsNothing,
        );
      },
    );

    testWidgets(
      '5 & 6. SingularityDeckSheet 360dp 3-exit bar: 复制 keeps stash, 带去引用 clears stash, 新会话 opens prefilled session',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        String? copiedClipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<Object?, Object?>?;
                copiedClipboardText = args?['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final tempDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('polyglot_wave4a2_test_'),
        );
        addTearDown(() async {
          await tester.runAsync(() async {
            if (tempDir != null && tempDir.existsSync()) {
              await tempDir.delete(recursive: true);
            }
          });
        });

        final harness = _FakeLocalCreateHarness(tempDir!);
        final bridge = _FakeAudioBridge();
        final controller = await tester.runAsync(
          () => _buildController(
            bridge: bridge,
            localAcpdService: harness.service,
          ),
        );
        addTearDown(() {
          controller!.dispose();
          bridge.dispose();
          harness.dispose();
        });

        _seedSession(
          controller!,
          sessionId: 'sess-origin',
          title: 'Origin Session',
          workspacePath: '/tmp/example-ws',
          agentId: 'demo-acp',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'o-1',
              'type': 'assistant_message',
              'text': 'Origin message in current session.',
              'timestamp': '2026-12-25T10:30:00Z',
            },
          ],
        );

        // Seed 3 cards in Black Hole (1 fused group of 2 + 1 single card).
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(1, sessionId: 'sess-origin', sessionTitle: 'Origin Session'),
          _syntheticCard(2, sessionId: 'sess-origin', sessionTitle: 'Origin Session'),
        ]);
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(3, sessionId: 'sess-other', sessionTitle: 'Other Spec'),
        ]);

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-origin',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Singularity Deck on narrow 360dp viewport (assert zero overflow).
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('deck-quote-all')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('deck-new-session')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('deck-copy-markdown')),
          findsOneWidget,
        );

        // A. `复制`: writes structured Markdown to clipboard & keeps Black Hole intact.
        await tester.tap(
          find.byKey(const ValueKey<String>('deck-copy-markdown')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(copiedClipboardText, isNotNull);
        expect(copiedClipboardText, contains('组合上下文（2 条）'));
        expect(copiedClipboardText, contains('Other Spec'));
        expect(copiedClipboardText, contains('Full context paragraph number 3'));
        expect(controller.singularityWorkspace.totalCardCount, 3);

        // B. `带去引用`: transfers to compact RoomQuoteStrip & clears Black Hole!
        await tester.tap(
          find.byKey(const ValueKey<String>('deck-quote-all')),
        );
        await tester.pumpAndSettle();
        expect(controller.singularityWorkspace.isEmpty, isTrue);
        expect(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
          findsNothing,
        );
        expect(find.byType(RoomQuoteStrip), findsOneWidget);
        expect(find.text('引用 3 段上下文'), findsOneWidget);

        // C. Re-collect 2 items -> open deck -> tap `新会话`:
        // creates new session on current node/workspace, pushes new ChatScreen
        // prefilled with collected context, and clears Black Hole!
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(4, sessionId: 'sess-origin', sessionTitle: 'Origin Session'),
        ]);
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(5, sessionId: 'sess-other', sessionTitle: 'Other Spec'),
        ]);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('deck-new-session')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pumpAndSettle();

        expect(
          harness.sent.any(
            (env) =>
                env.type == HubMessageType.sessionCreate &&
                env.payload['agentId'] == 'demo-acp' &&
                env.payload['workspacePath'] == '/tmp/example-ws',
          ),
          isTrue,
        );
        expect(controller.singularityWorkspace.isEmpty, isTrue);

        // New ChatScreen is now top route with prefilled RoomQuoteStrip
        // preserving full provenance session titles from both sources.
        final activeChatScreens = tester
            .widgetList<ChatScreen>(find.byType(ChatScreen))
            .toList();
        expect(
          activeChatScreens.any((s) => s.sessionId == 'sess-created-001'),
          isTrue,
        );
        expect(find.text('引用 2 段上下文'), findsOneWidget);
        final quoteStrip = tester.widget<RoomQuoteStrip>(
          find.byType(RoomQuoteStrip).last,
        );
        expect(quoteStrip.snippet, contains('Origin Session'));
        expect(quoteStrip.snippet, contains('Other Spec'));
      },
    );
  });
}
