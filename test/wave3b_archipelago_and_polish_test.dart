import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/local_session_record.dart';
import 'package:polyglot_mobile/state/pda_attachments.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/widgets/archipelago_home_widgets.dart';
import 'package:polyglot_mobile/ui/widgets/floating_island.dart';
import 'package:polyglot_mobile/ui/widgets/liquid_spring_physics.dart';
import 'package:polyglot_mobile/ui/widgets/rich_inline_markdown.dart';
import 'package:polyglot_mobile/ui/widgets/room_action_whitelist.dart';
import 'package:polyglot_mobile/ui/widgets/room_style.dart';
import 'package:polyglot_mobile/ui/widgets/voice_message_bubble.dart';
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
  String uiMode = PdaSettings.uiModeRoom,
}) async {
  final store = MemoryPdaSettingsStore(
    PdaSettings(
      serverUrl: 'https://hub.example.com',
      token: 'pgt_example0001',
      deviceName: 'Pixel Test',
      uiMode: uiMode,
    ),
  );
  final controller = PdaController(
    settingsStore: store,
    autoReconnect: false,
    enableLocalAcpd: false,
  );
  await controller.init(autoConnect: false);
  return controller;
}

void main() {
  group('Wave 3B-A: FloatingIsland, IslandReveal & fluent modifiers', () {
    testWidgets(
      'FloatingIsland, IslandReveal, and fluent modifiers compose flatly and honor disableAnimations',
      (tester) async {
        var toggled = 0;

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Focal Island')
                        .asFloatingIsland(
                          key: const ValueKey<String>('test-island'),
                          accentSpineColors: const <Color>[
                            Color(0xFFE5A46A),
                            Color(0xFF9AC5F4),
                          ],
                        )
                        .withLiquidTug(
                          key: const ValueKey<String>('test-island-tug'),
                          onToggleMode: () => toggled++,
                        ),
                    const Text('Studio Search')
                        .asFloatingIsland()
                        .withIslandReveal(
                          key: const ValueKey<String>('test-reveal'),
                          visible: false,
                          staggerOrder: 1,
                        ),
                  ],
                ),
              ),
            ),
            disableAnimations: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey<String>('test-island')), findsOneWidget);
        expect(find.text('Focal Island'), findsOneWidget);
        // Hidden reveal collapses completely when disableAnimations is true.
        expect(find.text('Studio Search'), findsNothing);

        final animContainer = tester.widget<AnimatedContainer>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('test-island')),
            matching: find.byType(AnimatedContainer),
          ),
        );
        expect(animContainer.duration, Duration.zero);

        // Downward tug via .withLiquidTug triggers mode callback.
        await tester.drag(
          find.byKey(const ValueKey<String>('test-island-tug')),
          const Offset(0, 96),
        );
        await tester.pumpAndSettle();
        expect(toggled, 1);

        // Reveal becomes visible cleanly.
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: const Text('Studio Search')
                    .asFloatingIsland()
                    .withIslandReveal(
                      key: const ValueKey<String>('test-reveal'),
                      visible: true,
                      staggerOrder: 1,
                    ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Studio Search'), findsOneWidget);
      },
    );
  });

  group('Wave 3B-B: Unified Archipelago Home', () {
    test('extractLatestSessionPreviewFromMaps sanitizes excerpts without disk scans', () {
      final preview = extractLatestSessionPreviewFromMaps(const <Map<String, Object?>>[
        <String, Object?>{
          'type': 'user_prompt',
          'text': 'Check **build** status',
        },
        <String, Object?>{
          'type': 'thought',
          'text': 'Internal reasoning hidden from preview',
        },
        <String, Object?>{
          'type': kWireAssistantMessage,
          'text': '## Release Ready\n\nAll `42` checks passed cleanly on [Hub](https://hub.example.com).',
        },
      ]);

      expect(preview, isNotNull);
      expect(preview, contains('Release Ready'));
      expect(preview, contains('42'));
      expect(preview, isNot(contains('##')));
      expect(preview, isNot(contains('https://hub.example.com')));

      final ref = DateTime(2026, 12, 24, 15, 0);
      expect(
        classifyArchipelagoTemporalBucket(DateTime(2026, 12, 24, 9, 0), now: ref),
        ArchipelagoTemporalBucket.today,
      );
      expect(
        classifyArchipelagoTemporalBucket(DateTime(2026, 12, 23, 22, 0), now: ref),
        ArchipelagoTemporalBucket.yesterday,
      );
      expect(
        classifyArchipelagoTemporalBucket(DateTime(2026, 12, 20, 12, 0), now: ref),
        ArchipelagoTemporalBucket.earlier,
      );
      expect(
        classifyArchipelagoTemporalBucket(null, now: ref),
        ArchipelagoTemporalBucket.earlier,
      );
    });

    testWidgets(
      'Single-Scaffold preserves scroll offset across Room <-> Studio, projects Room ⊆ Studio, shows Hero + frameless chapters + excerpt, and retires FAB',
      (tester) async {
        final controller = await _makeController(uiMode: PdaSettings.uiModeRoom);
        addTearDown(controller.dispose);

        final now = DateTime.now();
        final localSessions = <HubRemoteSession>[
          HubRemoteSession(
            id: 'local-hero',
            nodeId: kLocalPhoneNodeId,
            title: 'Latest Local Chat',
            agentId: 'agy',
            status: 'idle',
            updatedAt: now.subtract(const Duration(minutes: 5)),
          ),
          for (var i = 1; i <= 14; i++)
            HubRemoteSession(
              id: 'local-old-$i',
              nodeId: kLocalPhoneNodeId,
              title: 'Local History $i',
              agentId: 'agy',
              status: 'idle',
              updatedAt: i <= 3
                  ? now.subtract(Duration(hours: i))
                  : i <= 6
                  ? now.subtract(const Duration(days: 1, hours: 1))
                  : now.subtract(Duration(days: i + 2)),
            ),
        ];

        controller.setNodesForTesting(<HubNodeInfo>[
          HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            online: true,
            agents: const <HubRemoteAgent>[
              HubRemoteAgent(id: 'agy', name: 'Local Assistant'),
            ],
            sessions: localSessions,
          ),
          HubNodeInfo(
            nodeId: 'node-desktop-1',
            name: 'Workstation',
            kind: 'desktop',
            online: true,
            sessions: <HubRemoteSession>[
              HubRemoteSession(
                id: 'remote-1',
                nodeId: 'node-desktop-1',
                title: 'Remote Build Pipeline',
                agentId: 'codex',
                status: 'idle',
                workspacePath: '/home/dev/demo-repo',
                currentModelLabel: 'Codex',
                updatedAt: now.subtract(const Duration(minutes: 20)),
              ),
            ],
          ),
        ]);

        // Populate mirror preview for local-hero only (zero disk scan).
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-hero',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'local-hero',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Latest Local Chat',
                'agentId': 'agy',
              },
              'entries': <Object?>[
                <String, Object?>{
                  'id': 'e-1',
                  'type': kWireAssistantMessage,
                  'text': 'Ready to ship Wave 3B with clean tests.',
                },
              ],
            },
          ),
        );

        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapApp(NodesSessionsScreen(controller: controller)),
          );
          await tester.pumpAndSettle();

          // Single unified Scaffold and zero bottom-right Material FAB.
          expect(
            find.byKey(const ValueKey<String>('home-archipelago-scaffold')),
            findsOneWidget,
          );
          expect(find.byType(FloatingActionButton), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('home-new-chat-button')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('home-settings-button')),
            findsOneWidget,
          );

          // Verify decoupled floating top bar alignment: title pill left, [⚙] & [+] right-aligned.
          final viewportWidth = tester.getSize(
            find.byKey(const ValueKey<String>('home-archipelago-scaffold')),
          ).width;
          final titleRect = tester.getRect(
            find.byKey(const ValueKey<String>('home-title-island')),
          );
          final settingsRect = tester.getRect(
            find.byKey(const ValueKey<String>('home-settings-button')),
          );
          final composeRect = tester.getRect(
            find.byKey(const ValueKey<String>('home-new-chat-button')),
          );
          expect(titleRect.left, lessThan(32.0));
          expect(composeRect.right, greaterThan(viewportWidth - 24.0));
          expect(settingsRect.right, lessThan(composeRect.left));

          // Exactly ONE Tier 2 Hero Island with real cached excerpt.
          expect(
            find.byKey(
              const ValueKey<String>(
                'home-hero-$kLocalPhoneNodeId-local-hero',
              ),
            ),
            findsOneWidget,
          );
          expect(
            find.text('Ready to ship Wave 3B with clean tests.'),
            findsOneWidget,
          );

          // Tier 3 frameless editorial rows (no FloatingIsland on directory rows).
          final dirRow = find.byKey(
            const ValueKey<String>(
              'home-session-row-$kLocalPhoneNodeId-local-old-1',
            ),
          );
          expect(dirRow, findsOneWidget);
          expect(
            find.ancestor(of: dirRow, matching: find.byType(FloatingIsland)),
            findsNothing,
          );
          expect(find.byKey(const ValueKey<String>('home-chapter-today')), findsOneWidget);

          // Room ⊆ Studio: remote workstation session hidden from Room list.
          expect(find.text('Remote Build Pipeline'), findsNothing);

          // Scroll down before toggling Room -> Studio to verify ScrollController preservation.
          final listFinder = find.byKey(
            const ValueKey<String>('home-archipelago-list'),
          );
          final scrollPosition = tester
              .state<ScrollableState>(
                find.descendant(
                  of: listFinder,
                  matching: find.byType(Scrollable),
                ),
              )
              .position;
          scrollPosition.jumpTo(180.0);
          await tester.pumpAndSettle();
          expect(scrollPosition.pixels, closeTo(180.0, 2.0));

          // Pull down floating title island to toggle Room -> Studio.
          await tester.drag(
            find.byKey(const ValueKey<String>('home-pull-switch')),
            const Offset(0, 140),
          );
          await tester.pumpAndSettle();

          expect(controller.isStudioMode, isTrue);
          // Same ScrollController instance preserves non-zero scroll offset!
          expect(scrollPosition.pixels, greaterThan(100.0));

          // Scroll back to top to inspect Studio floating Search + Filter Chips.
          scrollPosition.jumpTo(0.0);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('home-search-island')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('home-filter-chip-strip')),
            findsOneWidget,
          );
          expect(find.text('Remote Build Pipeline'), findsOneWidget);

          // Filter by Workstation chip.
          await tester.tap(
            find.byKey(const ValueKey<String>('home-filter-node-node-desktop-1')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Remote Build Pipeline'), findsOneWidget);
          expect(find.text('Latest Local Chat'), findsNothing);

          // Unopened remote session gracefully omits excerpt.
          expect(
            find.byKey(const ValueKey<String>('home-hero-excerpt-remote-1')),
            findsNothing,
          );

          // TalkBack/VoiceOver semantics present on floating orbs.
          expect(find.bySemanticsLabel('Settings'), findsOneWidget);
          expect(find.bySemanticsLabel('New chat'), findsOneWidget);

          // Return symmetry (Studio -> Room) preserves scroll offset cleanly.
          await tester.tap(
            find.byKey(const ValueKey<String>('home-filter-all')),
          );
          await tester.pumpAndSettle();
          scrollPosition.jumpTo(140.0);
          await tester.pumpAndSettle();
          await tester.drag(
            find.byKey(const ValueKey<String>('home-pull-switch')),
            const Offset(0, 140),
          );
          await tester.pumpAndSettle();
          expect(controller.isRoomMode, isTrue);
          expect(scrollPosition.pixels, greaterThan(80.0));

          // Mid-rebound unmount must not throw LiquidPullOverlayController use-after-dispose.
          await tester.drag(
            find.byKey(const ValueKey<String>('home-pull-switch')),
            const Offset(0, 90),
          );
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'Unmounting or swapping LiquidFloatingPullTrigger mid-pull while overlay stays mounted never throws during build/finalizeTree',
      (tester) async {
        final stackKey = GlobalKey();
        final controllerA = LiquidPullOverlayController();
        final controllerB = LiquidPullOverlayController();
        addTearDown(controllerA.dispose);
        addTearDown(controllerB.dispose);

        Widget buildHarness({
          required bool showTrigger,
          required LiquidPullOverlayController triggerController,
        }) {
          return _wrapApp(
            Scaffold(
              body: Stack(
                key: stackKey,
                children: [
                  if (showTrigger)
                    Positioned(
                      top: 24,
                      left: 24,
                      child: LiquidFloatingPullTrigger(
                        key: const ValueKey<String>('isolated-pull-trigger'),
                        overlayController: triggerController,
                        stackKey: stackKey,
                        isRoomMode: true,
                        onToggleMode: () {},
                        child: const SizedBox(
                          width: 140,
                          height: 44,
                          child: Text('Pull me'),
                        ),
                      ),
                    ),
                  LiquidPullTeardropOverlay(
                    controller: controllerA,
                    idleColor: Colors.grey,
                    armedColor: Colors.amber,
                    beadHighlightColor: Colors.white,
                  ),
                ],
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildHarness(showTrigger: true, triggerController: controllerA),
        );
        await tester.pumpAndSettle();

        // Start a drag without releasing so pullDistance > 0 while overlay is active.
        final gesture = await tester.startGesture(
          tester.getCenter(
            find.byKey(const ValueKey<String>('isolated-pull-trigger')),
          ),
        );
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump();
        expect(controllerA.value.pullDistance, greaterThan(0.0));

        // Swap overlayController mid-pull while LiquidPullTeardropOverlay stays mounted.
        await tester.pumpWidget(
          buildHarness(showTrigger: true, triggerController: controllerB),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(controllerA.value.pullDistance, 0.0);

        // Start another pull on controllerA, then unmount only the trigger while overlay stays mounted.
        await gesture.up();
        await tester.pumpWidget(
          buildHarness(showTrigger: true, triggerController: controllerA),
        );
        await tester.pump();
        final gesture2 = await tester.startGesture(
          tester.getCenter(
            find.byKey(const ValueKey<String>('isolated-pull-trigger')),
          ),
        );
        await gesture2.moveBy(const Offset(0, 40));
        await tester.pump();
        expect(controllerA.value.pullDistance, greaterThan(0.0));

        await tester.pumpWidget(
          buildHarness(showTrigger: false, triggerController: controllerA),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(controllerA.value.pullDistance, 0.0);
        await gesture2.up();
      },
    );

    test('sanitizeSessionExcerpt avoids splitting UTF-16 surrogate pairs', () {
      // 'aaaa😀bbbb': index 0..3 are 'a', index 4..5 are the surrogate pair for 😀.
      // With maxChars = 6, maxChars - 1 = 5 lands directly inside the surrogate pair.
      final excerpt = sanitizeSessionExcerpt('aaaa😀bbbb', maxChars: 6);
      expect(excerpt, 'aaaa…');
      // Verify no unpaired UTF-16 surrogates exist in the result.
      for (final unit in excerpt!.codeUnits) {
        expect(unit >= 0xD800 && unit <= 0xDFFF, isFalse);
      }
    });
  });

  group('Wave 3B-C: Sculptural Voice Note Island', () {
    testWidgets(
      'Renders compact FloatingIsland with zero stray star icon, tap-to-seek waveform, and 3-line soft-fade expand',
      (tester) async {
        final playback = ValueNotifier<PdaVoicePlaybackState>(
          const PdaVoicePlaybackState(
            voiceId: 'v-sculpt-1',
            status: 'playing',
            positionMs: 11000,
            durationMs: 23000,
          ),
        );
        addTearDown(playback.dispose);

        int? soughtMs;
        String? pinnedId;
        const longTranscript =
            'This is a detailed voice note discussing the Unified Archipelago Home layout, '
            'making sure that long transcripts stay compact at three lines with a soft bottom fade '
            'until the listener chooses to expand them cleanly in place without hijacking half the viewport.';

        final record = PdaVoiceRecord(
          voiceId: 'v-sculpt-1',
          sessionId: 'sess-1',
          nodeId: kLocalPhoneNodeId,
          localPath: '/tmp/v-sculpt-1.m4a',
          codec: 'aac',
          durationMs: 23000,
          byteSize: 48000,
          waveformPeaks: const <int>[], // tests deterministic acoustic fallback
          transcript: longTranscript,
          transcriptSource: VoiceTranscriptSource.dashscopeRealtime,
          createdAt: DateTime.utc(2026, 12, 24, 10, 0),
          lastPlayedAt: DateTime.utc(2026, 12, 24, 10, 0),
        );

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  child: VoiceMessageBubble(
                    attachment: const PdaEntryAttachmentSummary(
                      kind: 'audio',
                      displayName: 'Voice note',
                      mimeType: 'audio/mp4',
                      voiceId: 'v-sculpt-1',
                      durationMs: 23000,
                    ),
                    record: record,
                    playbackListenable: playback,
                    onTogglePlay: (_, _) {},
                    onSeek: (_, posMs) => soughtMs = posMs,
                    onTogglePin: (id) => pinnedId = id,
                    isRoomMode: true,
                    roomStyle: RoomStyle.editorialNight,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hosted in FloatingIsland with zero stray star icon on card face.
        expect(find.byType(FloatingIsland), findsOneWidget);
        expect(find.byIcon(Icons.star_rounded), findsNothing);
        expect(find.byIcon(Icons.star_outline_rounded), findsNothing);

        // Compact 36x36 play orb & tabular duration.
        final orbSize = tester.getSize(
          find.byKey(const ValueKey<String>('voice-play-v-sculpt-1')),
        );
        expect(orbSize.width, 36.0);
        expect(orbSize.height, 36.0);
        expect(find.text('0:11'), findsOneWidget);

        // Tap midpoint of waveform -> seeks near half of 23000ms.
        final waveformFinder = find.byKey(
          const ValueKey<String>('voice-waveform-v-sculpt-1'),
        );
        await tester.tapAt(tester.getCenter(waveformFinder));
        await tester.pump();
        expect(soughtMs, isNotNull);
        expect(soughtMs!, closeTo(11500, 1500));

        // Long transcript defaults clamped to 3 lines with fade + Expand cue.
        expect(
          find.byKey(const ValueKey<String>('voice-transcript-fade-v-sculpt-1')),
          findsOneWidget,
        );
        expect(find.text('Expand'), findsOneWidget);

        // 1-tap expands smoothly and flips cue to Collapse.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('voice-transcript-toggle-v-sculpt-1'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('voice-transcript-fade-v-sculpt-1')),
          findsNothing,
        );
        expect(find.text('Collapse'), findsOneWidget);

        // Long-pressing directly on the active waveform opens the Pin action sheet
        // WITHOUT prematurely triggering onSeek.
        soughtMs = null;
        await tester.longPress(waveformFinder);
        await tester.pumpAndSettle();
        expect(soughtMs, isNull);
        await tester.tap(
          find.byKey(const ValueKey<String>('voice-action-pin-v-sculpt-1')),
        );
        await tester.pumpAndSettle();
        expect(pinnedId, 'v-sculpt-1');
      },
    );
  });

  group('Wave 3B-D: Deterministic-Noise Chisel-Tip Highlighter Brush', () {
    test('ChiselTipHighlightPainter geometry is deterministic and bounded', () {
      const rect = Rect.fromLTWH(0, 0, 120, 22);
      final g1 = ChiselTipHighlightPainter.buildLineStrokeGeometry(
        lineRect: rect,
        seedText: 'Golden ratio highlight',
        lineIndex: 0,
      );
      final g2 = ChiselTipHighlightPainter.buildLineStrokeGeometry(
        lineRect: rect,
        seedText: 'Golden ratio highlight',
        lineIndex: 0,
      );
      final gOther = ChiselTipHighlightPainter.buildLineStrokeGeometry(
        lineRect: rect,
        seedText: 'Different phrase',
        lineIndex: 0,
      );

      expect(g1, equals(g2));
      expect(g1, isNot(equals(gOther)));
      expect(g1.slantDegrees, inInclusiveRange(8.0, 14.0));
      expect(g1.overshootLeft, inInclusiveRange(2.0, 4.0));
      expect(g1.overshootRight, inInclusiveRange(2.0, 4.0));
      for (final wobble in <double>[
        ...g1.topControlOffsets,
        ...g1.bottomControlOffsets,
      ]) {
        expect(wobble, inInclusiveRange(-1.2, 1.2));
      }
    });

    testWidgets(
      'Multi-line wrapped <mark> in narrow width paints cleanly without overflow and preserves custom color & nested links',
      (tester) async {
        final tappedUrls = <String>[];
        const narrowMarkdown =
            'Intro <mark style="background-color:#A8C3BC">'
            'A deliberately long highlighted phrase with **bold words** and '
            '[Docs Link](https://example.com/docs) that must wrap cleanly across multiple narrow lines'
            '</mark> outro.';

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SizedBox(
                width: 180,
                child: SingleChildScrollView(
                  child: RichInlineMarkdown(
                    data: narrowMarkdown,
                    isRoomMode: true,
                    roomStyle: RoomStyle.editorialNight,
                    onTapLink: (url, _) => tappedUrls.add(url),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final markFinder = find.byType(RichInlineChiselMark);
        expect(markFinder, findsOneWidget);
        final markWidget = tester.widget<RichInlineChiselMark>(markFinder);
        expect(markWidget.markerColor, const Color(0xFFA8C3BC));

        // Verify multi-line height (tall enough for >= 2 wrapped lines) and width within 180px.
        final markSize = tester.getSize(markFinder);
        expect(markSize.width, lessThanOrEqualTo(180.0));
        expect(markSize.height, greaterThan(42.0));

        // Verify ChiselTipHighlightPainter is mounted cleanly.
        final painterWidget = tester.widget<CustomPaint>(
          find.descendant(of: markFinder, matching: find.byType(CustomPaint)),
        );
        expect(painterWidget.painter, isA<ChiselTipHighlightPainter>());

        // Verify a real user tap on a Markdown link inside <mark> fires onTapLink!
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Center(
                child: RichInlineMarkdown(
                  data: '<mark>[Docs Link](https://example.com/docs)</mark>',
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                  onTapLink: (url, _) => tappedUrls.add(url),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(RichInlineChiselMark));
        await tester.pumpAndSettle();
        expect(tappedUrls, contains('https://example.com/docs'));

        // Verify <mark> containing WidgetSpan children (inline LaTeX & nested shimmer)
        // never crashes TextPainter.layout.
        await tester.pumpWidget(
          _wrapApp(
            const Scaffold(
              body: SizedBox(
                width: 240,
                child: RichInlineMarkdown(
                  data:
                      '<mark>Formula \$x^2\$ and <span data-effect="shimmer">glow</span></mark>',
                  isRoomMode: true,
                  roomStyle: RoomStyle.editorialNight,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Wave 3B-E: RoomActionWhitelist accurate screen & silent UI labels', () {
    test(
      'Hides polyglot_set_ui_mode & polyglot_set_cot_visibility across all MCP formats and labels pu_screenshot cleanly',
      () {
        final ts = DateTime.utc(2026, 12, 24, 10, 0);
        final uiModeExec = HubRemoteTranscriptEntry(
          id: 'tc-ui-1',
          type: 'tool_call',
          kind: 'execute',
          title: 'mcp_polyglot_app_polyglot_set_ui_mode',
          status: 'completed',
          timestamp: ts,
        );
        final cotSlash = HubRemoteTranscriptEntry(
          id: 'tc-cot-1',
          type: 'tool_call',
          kind: 'execute',
          title: 'Calling polyglot_app/polyglot_set_cot_visibility',
          status: 'completed',
          timestamp: ts,
        );
        final screenshotFlat = HubRemoteTranscriptEntry(
          id: 'tc-pu-1',
          type: 'tool_call',
          kind: 'execute',
          title: 'mcp_phone_use_pu_screenshot',
          status: 'in_progress',
          timestamp: ts,
        );
        final uiTreeSlash = HubRemoteTranscriptEntry(
          id: 'tc-pu-2',
          type: 'tool_call',
          kind: 'read',
          title: 'Call phone_use/pu_ui_tree',
          status: 'in_progress',
          timestamp: ts,
        );
        final clickTool = HubRemoteTranscriptEntry(
          id: 'tc-pu-3',
          type: 'tool_call',
          kind: 'execute',
          title: 'pu_click',
          status: 'in_progress',
          timestamp: ts,
        );
        final readPuSource = HubRemoteTranscriptEntry(
          id: 'tc-read-pu',
          type: 'tool_call',
          kind: 'read',
          title: 'read_file lib/state/pu_service.dart',
          status: 'completed',
          timestamp: ts,
        );

        expect(RoomActionWhitelist.classify(uiModeExec), isNull);
        expect(RoomActionWhitelist.classify(cotSlash), isNull);
        expect(RoomActionWhitelist.classify(readPuSource), isNull);
        expect(
          RoomActionWhitelist.classify(screenshotFlat),
          RoomActionCategory.device,
        );
        expect(
          RoomActionWhitelist.classify(uiTreeSlash),
          RoomActionCategory.device,
        );

        // Mixed group with silent UI mode + pu_screenshot -> "Viewing screen…", NEVER "Running 3 commands…"!
        final viewSummary = RoomActionWhitelist.summarizeGroup(
          <HubRemoteTranscriptEntry>[
            screenshotFlat,
            uiTreeSlash,
            uiModeExec,
            cotSlash,
          ],
        );
        expect(viewSummary.category, RoomActionCategory.device);
        expect(viewSummary.label, 'Viewing screen…');
        expect(viewSummary.count, 2);

        // Interactive pu_click + pu_screenshot + silent UI mode -> "Interacting with screen…".
        final interactSummary = RoomActionWhitelist.summarizeGroup(
          <HubRemoteTranscriptEntry>[
            screenshotFlat,
            clickTool,
            uiModeExec,
          ],
        );
        expect(interactSummary.category, RoomActionCategory.device);
        expect(interactSummary.label, 'Interacting with screen…');
        expect(interactSummary.count, 2);
      },
    );

    testWidgets(
      'RoomActionStatusPill hides itself for silent-only groups and filters silent tools from mixed pills',
      (tester) async {
        final ts = DateTime.utc(2026, 12, 24, 10, 0);
        final silentOnly = <HubRemoteTranscriptEntry>[
          HubRemoteTranscriptEntry(
            id: 's1',
            type: 'tool_call',
            kind: 'execute',
            title: 'polyglot_set_ui_mode',
            status: 'completed',
            timestamp: ts,
          ),
          HubRemoteTranscriptEntry(
            id: 's2',
            type: 'tool_call',
            kind: 'execute',
            title: 'polyglot_set_cot_visibility',
            status: 'completed',
            timestamp: ts,
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: RoomActionStatusPill(
                entries: silentOnly,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(InkWell), findsNothing);

        final mixed = <HubRemoteTranscriptEntry>[
          HubRemoteTranscriptEntry(
            id: 'm1',
            type: 'tool_call',
            kind: 'execute',
            title: 'mcp_phone_use_pu_screenshot',
            status: 'in_progress',
            timestamp: ts,
          ),
          HubRemoteTranscriptEntry(
            id: 'm2',
            type: 'tool_call',
            kind: 'execute',
            title: 'polyglot_set_ui_mode',
            status: 'completed',
            timestamp: ts,
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: RoomActionStatusPill(
                entries: mixed,
                roomStyle: RoomStyle.editorialNight,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Viewing screen…'), findsOneWidget);
        expect(find.textContaining('Running'), findsNothing);
      },
    );
  });

  group('Wave 3B-B Accessibility: CustomSemanticsAction toggles mode cleanly', () {
    testWidgets('Home pull switch exposes TalkBack custom semantics action', (
      tester,
    ) async {
      final controller = await _makeController(uiMode: PdaSettings.uiModeRoom);
      addTearDown(controller.dispose);
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapApp(NodesSessionsScreen(controller: controller)),
        );
        await tester.pumpAndSettle();

        final node = tester.getSemantics(
          find.byKey(const ValueKey<String>('home-pull-switch')),
        );
        final data = node.getSemanticsData();
        expect(data.customSemanticsActionIds, isNotNull);
        expect(data.customSemanticsActionIds, isNotEmpty);
        expect(
          data.hasAction(SemanticsAction.customAction),
          isTrue,
        );
      } finally {
        handle.dispose();
      }
    });
  });
}
