import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_audio_bridge.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/quoted_prompt_parser.dart';
import 'package:polyglot_mobile/ui/chat_screen.dart';
import 'package:polyglot_mobile/ui/widgets/polyglot_surface_theme.dart';
import 'package:polyglot_mobile/ui/widgets/quoted_context_pill.dart';
import 'package:polyglot_mobile/ui/widgets/room_quote_strip.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/workspace/singularity_deck_sheet.dart';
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

Future<PdaController> _buildController({
  required _FakeAudioBridge bridge,
  bool isRoomMode = true,
}) async {
  final store = MemoryPdaSettingsStore(
    PdaSettings(
      serverUrl: 'https://hub.example.com',
      token: 'pgt_example0001',
      uiMode: isRoomMode ? PdaSettings.uiModeRoom : PdaSettings.uiModeStudio,
      spatialWorkspaceEnabled: true,
    ),
  );
  final controller = PdaController(
    settingsStore: store,
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void _seedSession(
  PdaController controller, {
  required String sessionId,
  required String title,
  required List<Map<String, Object?>> entries,
  String status = 'idle',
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
          'agentId': 'demo-acp',
          'currentModelLabel': 'Gemini',
          'status': status,
          'workspacePath': '/tmp/example-ws',
          'entryCount': entries.length,
        },
        'entries': entries,
      },
    ),
  );
}

WorkspaceCardItem _syntheticCard(
  int index, {
  String sessionId = 'sess-qa',
  String sessionTitle = 'QA Polish Session',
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
    role: 'assistant',
    kind: WorkspaceCardKind.assistant,
    title: 'Context card $index',
    preview: 'Concise preview for card $index.',
    fullText: 'Full context payload for card $index.',
    timestamp: '21:${(10 + index % 40).toString().padLeft(2, '0')}',
  );
}

void main() {
  group('Wave 4A.3 Unit: Viewport-Aware Upper-Half Capacity Geometry', () {
    test(
      'scales dynamically across compact phone (360dp), tall phone (412dp), keyboard-shrunk viewport, and tablet (768dp / 1024dp)',
      () {
        const dockH = 96.0;
        const phonePad = EdgeInsets.only(top: 36, bottom: 24);
        const tabletPad = EdgeInsets.only(top: 24, bottom: 20);

        final compact360 =
            SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
              stageSize: const Size(360, 640),
              safePadding: const EdgeInsets.only(top: 24, bottom: 20),
              bottomDockHeight: dockH,
            );
        final phone360 =
            SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
              stageSize: const Size(360, 800),
              safePadding: phonePad,
              bottomDockHeight: dockH,
            );
        final tallPhone412 =
            SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
              stageSize: const Size(412, 915),
              safePadding: phonePad,
              bottomDockHeight: dockH,
            );
        final tabletPortrait =
            SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
              stageSize: const Size(768, 1024),
              safePadding: tabletPad,
              bottomDockHeight: dockH,
            );
        final tabletLandscape =
            SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
              stageSize: const Size(1024, 768),
              safePadding: tabletPad,
              bottomDockHeight: dockH,
            );
        final keyboardShrunk =
            SkyIslandsSingularityGeometry.computeUpperHalfGridLayout(
              stageSize: const Size(360, 420),
              safePadding: const EdgeInsets.only(top: 24, bottom: 0),
              bottomDockHeight: dockH,
            );

        // Responsive column counts adapt to width & cardWidth (never hardcoded).
        expect(phone360.columns, 2);
        expect(phone360.cardWidth, 164.0);
        expect(tallPhone412.columns, 2);
        expect(tabletPortrait.columns, greaterThanOrEqualTo(3));
        expect(tabletLandscape.columns, greaterThanOrEqualTo(4));

        // Capacity adapts monotonically with usable upper-half stage area.
        expect(keyboardShrunk.capacity, lessThan(compact360.capacity));
        expect(compact360.capacity, lessThan(phone360.capacity));
        expect(phone360.capacity, lessThan(tallPhone412.capacity));
        expect(tallPhone412.capacity, lessThan(tabletPortrait.capacity));
        expect(phone360.capacity, lessThan(22));

        // Every generated slot stays strictly inside the upper ~55% of the
        // usable physics stage above the composer dock.
        for (final grid in <SkyIslandsUpperHalfGrid>[
          compact360,
          phone360,
          tallPhone412,
          tabletPortrait,
          tabletLandscape,
          keyboardShrunk,
        ]) {
          expect(grid.slots.length, grid.capacity);
          final maxBottomY = grid.usableTop + grid.usableHeight * 0.56;
          for (final slot in grid.slots) {
            final cardBottom = slot.dy + grid.cardHeight * 0.5;
            expect(
              cardBottom,
              lessThanOrEqualTo(maxBottomY + 1.0),
              reason: 'Upper-half slot must leave lower stage clear',
            );
          }
        }
      },
    );
  });

  group('Wave 4A.3 Unit: Quote Preview Markdown Strip & User Card Title', () {
    test(
      'formatQuotePreviewText strips lightweight Markdown cleanly while preserving snake_case and raw payload',
      () {
        const raw =
            '### 物理参数\n'
            '- **中枢零位移**：使用 `atan2` 与 `compute_upper_half` 计算\n'
            '- 参考 [ADR 文档](https://example.com/adr) 与 <mark>关键边界</mark>\n'
            '> [!NOTE]\n'
            '> 保持 _斜体_ 与 ~~删除线~~ 干净展示';

        final preview = formatQuotePreviewText(raw);
        expect(preview, contains('物理参数'));
        expect(preview, contains('• 中枢零位移：使用 atan2 与 compute_upper_half 计算'));
        expect(preview, contains('• 参考 ADR 文档 与 关键边界'));
        expect(preview, contains('保持 斜体 与 删除线 干净展示'));
        expect(preview, isNot(contains('**')));
        expect(preview, isNot(contains('`')));
        expect(preview, isNot(contains('###')));
        expect(preview, isNot(contains('<mark>')));
        expect(preview, isNot(contains('[!NOTE]')));
      },
    );

    test(
      'WorkspaceCardItem.fromTranscriptEntry prioritizes user body over leading quote headers and falls back cleanly on quote-only messages',
      () {
        final quotedUserEntry = HubRemoteTranscriptEntry(
          id: 'u-quoted-1',
          type: 'user_prompt',
          text:
              '> [Assistant · 21:50]\n'
              '> - **中枢零位移** 与 `atan2` 收敛\n'
              '>\n'
              '对了没',
          timestamp: DateTime.parse('2026-12-25T13:50:00Z'),
        );
        final cardWithBody = WorkspaceCardItem.fromTranscriptEntry(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-qa',
          sessionTitle: 'QA Session',
          entry: quotedUserEntry,
        );
        expect(cardWithBody, isNotNull);
        expect(cardWithBody!.title, '对了没');
        expect(cardWithBody.preview, '对了没');
        expect(cardWithBody.fullText, contains('[Assistant · 21:50]'));

        final quoteOnlyUserEntry = HubRemoteTranscriptEntry(
          id: 'u-quoted-2',
          type: 'user_prompt',
          text: '> [Assistant · 21:50]\n> - **核心修复方案**\n',
          timestamp: DateTime.parse('2026-12-25T13:51:00Z'),
        );
        final cardQuoteOnly = WorkspaceCardItem.fromTranscriptEntry(
          nodeId: kLocalPhoneNodeId,
          sessionId: 'sess-qa',
          sessionTitle: 'QA Session',
          entry: quoteOnlyUserEntry,
        );
        expect(cardQuoteOnly, isNotNull);
        expect(cardQuoteOnly!.title, '核心修复方案');
        expect(cardQuoteOnly.title, isNot(contains('[Assistant · 21:50]')));
        expect(cardQuoteOnly.preview, contains('核心修复方案'));
      },
    );
  });

  group('Wave 4A.3 Widget & Integration: All 6 Real-Device QA Fixes', () {
    testWidgets(
      '1, 2 & 6. Viewport-capped salvo on 360dp leaves excess in Black Hole, shows dynamic labels & 舞台已满, darkroom scrim dismisses, and Vacuum All works with stashed == 0',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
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
          sessionId: 'sess-salvo-cap',
          title: 'Viewport Cap & Vacuum',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'm1',
              'type': 'assistant_message',
              'text': 'Background conversation content behind Singularity Deck.',
              'timestamp': '2026-12-25T13:50:00Z',
            },
          ],
        );

        // Seed 22 stashed items into the Black Hole (exact QA reproduction).
        for (var i = 1; i <= 22; i++) {
          controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
            _syntheticCard(i, sessionId: 'sess-salvo-cap'),
          ]);
        }

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-salvo-cap',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final overlay = tester.widget<SkyIslandsPhysicsStageOverlay>(
          find.byType(SkyIslandsPhysicsStageOverlay),
        );
        final stage = overlay.stageController;
        final expectedCap = stage.maxUpperHalfStageCapacity;
        expect(expectedCap, greaterThan(0));
        expect(expectedCap, lessThan(22));

        // Open deck -> verify capped button label (`喷出 N 条`) & darkroom scrim.
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsOneWidget);
        expect(find.text('喷出 $expectedCap 条'), findsOneWidget);

        final scrimFinder = find.byKey(
          const ValueKey<String>('singularity-deck-scrim'),
        );
        expect(scrimFinder, findsOneWidget);

        // Issue 6: Tapping outside on darkroom scrim dismisses the deck.
        await tester.tapAt(const Offset(180, 120));
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsNothing);

        // Re-open deck and trigger capped salvo.
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('deck-eject-all')));
        await tester.pump(Duration(milliseconds: expectedCap * 85 + 200));
        await tester.pumpAndSettle();

        // Exactly `expectedCap` cards launched onto stage; remaining stay safely
        // inside the Black Hole (`◉ N`).
        expect(stage.activeFloatingCount, expectedCap);
        expect(controller.singularityWorkspace.totalCardCount, 22 - expectedCap);
        expect(find.byType(FreeFloatingIslandCard), findsNWidgets(expectedCap));

        // Re-open deck while stage is full: button is disabled (`舞台已满`) and
        // `全部吸回` is available!
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
        );
        await tester.pumpAndSettle();
        expect(find.text('舞台已满'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('deck-vacuum-all')),
          findsOneWidget,
        );

        // Tapping disabled `舞台已满` does not launch any extra cards.
        await tester.tap(find.byKey(const ValueKey<String>('deck-eject-all')));
        await tester.pumpAndSettle();
        expect(stage.activeFloatingCount, expectedCap);
        expect(controller.singularityWorkspace.totalCardCount, 22 - expectedCap);

        // Tap `全部吸回` -> all floating cards swirl back into Black Hole (22 total).
        await tester.tap(find.byKey(const ValueKey<String>('deck-vacuum-all')));
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpAndSettle();
        expect(stage.activeFloatingCount, 0);
        expect(find.byType(FreeFloatingIslandCard), findsNothing);
        expect(controller.singularityWorkspace.totalCardCount, 22);
        expect(tester.binding.transientCallbackCount, 0);

        // Now verify `stashed == 0 && floating > 0` Vacuum All flow:
        // Clear stash, seed 3 items, eject all 3 (`全部喷出`), confirm compact
        // `composer-mass-slot` remains accessible on 360dp, open deck, and
        // tap `全部吸回` to pull all 3 back in!
        controller.singularityWorkspace.clear();
        for (var i = 101; i <= 103; i++) {
          controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
            _syntheticCard(i, sessionId: 'sess-salvo-cap'),
          ]);
        }
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
        );
        await tester.pumpAndSettle();
        expect(find.text('全部喷出'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('deck-eject-all')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        expect(controller.singularityWorkspace.totalCardCount, 0);
        expect(stage.activeFloatingCount, 3);
        // Subtle ◉ affordance stays available when stashed == 0 && floating > 0.
        final floatingSlot = find.byKey(
          const ValueKey<String>('composer-mass-slot'),
        );
        expect(floatingSlot, findsOneWidget);
        expect(tester.getSize(floatingSlot).width, lessThanOrEqualTo(52.0));

        await tester.tap(floatingSlot);
        await tester.pumpAndSettle();
        expect(find.byType(SingularityDeckSheet), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('deck-vacuum-all')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey<String>('deck-vacuum-all')));
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pumpAndSettle();

        expect(stage.activeFloatingCount, 0);
        expect(controller.singularityWorkspace.totalCardCount, 3);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );

    testWidgets(
      '3. Narrow 360dp composer keeps single-line hint height even when running with ◉ 1 singularity slot',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeAudioBridge();
        final controller = await _buildController(
          bridge: bridge,
          isRoomMode: false, // Studio mode shows Send orb + Stop orb + Mic + Attach
        );
        addTearDown(() {
          controller.dispose();
          bridge.dispose();
        });

        _seedSession(
          controller,
          sessionId: 'sess-narrow-composer',
          title: '360dp Composer',
          status: 'running',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'nc-1',
              'type': 'assistant_message',
              'text': 'Running turn to force longest follow-up hint.',
              'timestamp': '2026-12-25T13:55:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-narrow-composer',
            ),
            isRoomMode: false,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final dockFinder = find.byKey(
          const ValueKey<String>('morphing-bubble-dock'),
        );
        final fieldFinder = find.byKey(
          const ValueKey<String>('morph-dock-text-field'),
        );
        expect(dockFinder, findsOneWidget);
        expect(fieldFinder, findsOneWidget);

        final textField = tester.widget<TextField>(fieldFinder);
        expect(textField.decoration?.hintMaxLines, 1);

        final baselineDockHeight = tester.getSize(dockFinder).height;
        final baselineFieldHeight = tester.getSize(fieldFinder).height;

        // Now add ◉ 1 to the Singularity stash — composer MUST stay single-line!
        controller.singularityWorkspace.collectMembers(<WorkspaceCardItem>[
          _syntheticCard(1, sessionId: 'sess-narrow-composer'),
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.byKey(const ValueKey<String>('composer-mass-slot')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        final heightWithMassSlot = tester.getSize(dockFinder).height;
        final fieldHeightWithMassSlot = tester.getSize(fieldFinder).height;
        expect(
          (heightWithMassSlot - baselineDockHeight).abs(),
          lessThanOrEqualTo(2.0),
          reason: '360dp composer must not wrap hint into multiple vertical lines',
        );
        expect(
          (fieldHeightWithMassSlot - baselineFieldHeight).abs(),
          lessThanOrEqualTo(2.0),
        );
        expect(heightWithMassSlot, lessThan(70.0));
      },
    );

    testWidgets(
      '4 & 5. Expanded multi-segment quote pill strips Markdown, shows darkroom bottom fade & scroll cue on overflow, and peeled quoted user card shows user body title',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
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

        final fiveMarkdownSegments = <WorkspaceCardItem>[
          for (var i = 1; i <= 5; i++)
            WorkspaceCardItem(
              id: WorkspaceCardItem.buildCardId(
                nodeId: kLocalPhoneNodeId,
                sessionId: 'sess-src',
                entryId: 'md-$i',
              ),
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-src',
              sessionTitle: 'Physics Spec',
              entryId: 'md-$i',
              role: 'assistant',
              kind: WorkspaceCardKind.assistant,
              title: 'Point $i',
              preview: 'Point $i',
              fullText:
                  '- **中枢零位移** #$i：使用 `atan2` 与 `sky_islands` 引擎验证\n'
                  '- 详细展开段落 #$i 用于确保列表高度超过 240dp 以便验证底部暗房渐变与滚动提示。',
              timestamp: '21:5$i',
            ),
        ];
        final quoteSnippet = SingularityWorkspaceController.formatCardsForQuote(
          fiveMarkdownSegments,
          currentSessionId: 'sess-quote-ui',
        );
        final fullPromptPayload = formatPromptWithQuote('对了没', quoteSnippet);

        _seedSession(
          controller,
          sessionId: 'sess-quote-ui',
          title: 'Quote Preview QA',
          entries: <Map<String, Object?>>[
            <String, Object?>{
              'id': 'u-5quotes',
              'type': 'user_prompt',
              'text': fullPromptPayload,
              'timestamp': '2026-12-25T13:56:00Z',
            },
          ],
        );

        await tester.pumpWidget(
          _wrapApp(
            ChatScreen(
              controller: controller,
              nodeId: kLocalPhoneNodeId,
              sessionId: 'sess-quote-ui',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(QuotedContextPill), findsOneWidget);
        expect(find.text('对了没'), findsOneWidget);

        // Expand `引用 5 段上下文 ▾`.
        await tester.tap(
          find.byKey(const ValueKey<String>('user-quote-pill-multi')),
        );
        await tester.pumpAndSettle();

        // Markdown syntax is stripped in preview snippets (no raw `**` or `` ` ``).
        expect(find.textContaining('• 中枢零位移 #1：使用 atan2'), findsOneWidget);
        expect(find.textContaining('**中枢零位移**'), findsNothing);
        expect(find.textContaining('`atan2`'), findsNothing);

        // Overflowing expanded list renders darkroom bottom fade & scroll cue.
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-overflow-fade')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-scroll-cue')),
          findsOneWidget,
        );
        expect(find.text('下滑查看全部 5 段'), findsOneWidget);

        // Scrolling to the bottom dismisses the overflow fade & scroll cue.
        await tester.drag(
          find.byKey(const ValueKey<String>('user-quote-pill-expanded-list')),
          const Offset(0, -600),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-overflow-fade')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('user-quote-pill-scroll-cue')),
          findsNothing,
        );

        // Collapse again before peeling the user message.
        await tester.tap(
          find.byKey(const ValueKey<String>('user-quote-pill-multi')),
        );
        await tester.pumpAndSettle();
        // Wait past PeelableMessageWrapper's 360ms double-tap selection guard.
        await tester.pump(const Duration(milliseconds: 450));

        // Issue 5: Peel the quoted user message onto the stage -> capsule title
        // must be `"对了没"`, NOT `"[Physics Spec · Assistant · 21:51]"`.
        final userBodyFinder = find.text('对了没');
        final gesture = await tester.startGesture(
          tester.getCenter(userBodyFinder),
        );
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(-12, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 60));
        await gesture.up();
        await tester.pumpAndSettle();

        final floatedCard = tester.widget<FreeFloatingIslandCard>(
          find.byType(FreeFloatingIslandCard),
        );
        expect(floatedCard.body.card.title, '对了没');
        expect(floatedCard.body.card.title, isNot(contains('Assistant')));
        expect(floatedCard.body.card.fullText, contains('**中枢零位移**'));
      },
    );
  });
}
