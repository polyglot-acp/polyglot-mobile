import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/state/pda_voice_models.dart';
import 'package:polyglot_mobile/state/pda_voice_secret_store.dart';
import 'package:polyglot_mobile/state/pda_voice_store.dart';
import 'package:polyglot_mobile/state/singularity_workspace_controller.dart';
import 'package:polyglot_mobile/ui/nodes_sessions_screen.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_arc_dial_overlay.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_arc_dial_solver.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_effort_lever.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_surface.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_island_tokens.dart';
import 'package:polyglot_mobile/ui/workspace/sky_islands_stage_controller.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../support/fake_audio_bridge.dart';
import '../support/fake_local_engine.dart';
import '../support/wire_fixtures.dart';

Widget _wrapHomeApp(PdaController controller) {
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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          size: kNarrowPhoneViewport,
          padding: const EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: child!,
      ),
      home: NodesSessionsScreen(controller: controller),
    ),
  );
}

Future<
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
>
_createHomeRig({
  List<HubRemoteProject> localProjects = const <HubRemoteProject>[],
  List<HubRemoteSession> localSessions = const <HubRemoteSession>[],
}) async {
  final dir = Directory.systemTemp.createTempSync('sky_inverse_route_');
  final voiceFile = File('${dir.path}/voice_clip.m4a')
    ..writeAsBytesSync(List<int>.filled(256, 3));

  final localNode = HubNodeInfo(
    nodeId: kLocalPhoneNodeId,
    name: kLocalPhoneNodeName,
    kind: 'local',
    platform: 'android',
    arch: 'aarch64',
    online: true,
    agents: const <HubRemoteAgent>[
      HubRemoteAgent(
        id: 'demo-acp',
        name: 'Demo ACP',
        installed: true,
        authStatus: 'signed_in',
      ),
    ],
    projects: localProjects,
    sessions: localSessions,
  );

  final harness = FakeLocalEngineHarness(
    supportDir: dir,
    initialNode: localNode,
    defaultSessionId: 'sess-created-1',
  );
  final bridge = FakeVoiceAudioBridge(
    stopRecordingArtifact: VoiceRecordingArtifact(
      localPath: voiceFile.path,
      codec: 'aac',
      mimeType: 'audio/mp4',
      durationMs: 1200,
      byteSize: 256,
      sha256: '0011223344556677',
      waveformPeaks: const <int>[16, 42, 60, 32],
    ),
  );
  final controller = PdaController(
    settingsStore: MemoryPdaSettingsStore(
      const PdaSettings(
        serverUrl: 'https://hub.example.com',
        token: 'pgt_example0001',
        deviceName: 'Pixel Inverse Test',
        uiMode: PdaSettings.uiModeStudio,
        spatialWorkspaceEnabled: true,
      ),
    ),
    localAcpdService: harness.service,
    voiceStore: PdaVoiceStore(directoryProvider: () async => dir),
    voiceAudioBridge: bridge,
    voiceSecretStore: MemoryPdaVoiceSecretStore(),
    autoReconnect: false,
    enableLocalAcpd: true,
  );
  await controller.init(autoConnect: false);
  return (dir: dir, harness: harness, bridge: bridge, controller: controller);
}

void _disposeHomeRig(
  ({
    Directory dir,
    FakeLocalEngineHarness harness,
    FakeVoiceAudioBridge bridge,
    PdaController controller,
  })
  rig,
) {
  PaintingBinding.instance.imageCache.clear();
  rig.controller.dispose();
  rig.bridge.dispose();
  rig.harness.dispose();
  if (rig.dir.existsSync()) {
    try {
      rig.dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Ignore transient Windows temp lock during cleanup.
    }
  }
}

List<HubRemoteSession> _manySessions(int count) {
  final now = DateTime.now().toUtc();
  return List<HubRemoteSession>.generate(
    count,
    (i) => HubRemoteSession(
      id: 'sess-$i',
      nodeId: kLocalPhoneNodeId,
      title: 'Conversation $i',
      agentId: 'demo-acp',
      status: 'idle',
      updatedAt: now.subtract(Duration(minutes: i + 1)),
    ),
  );
}

void main() {
  group('Deliverable 1 — Home Reversible Inverse Gestures', () {
    testWidgets(
      'Target Constellation opens via ↑ and closes via ↓ on Omnibar, ↓ on Constellation, tap outside, and feed scroll',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(
          localProjects: const <HubRemoteProject>[
            HubRemoteProject(
              id: 'proj-alpha',
              rootPath: '/workspace/alpha',
              displayName: 'Alpha',
            ),
          ],
          localSessions: _manySessions(14),
        );
        addTearDown(() => _disposeHomeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final constellationFinder = find.byKey(
          const ValueKey<String>('home-target-constellation'),
        );

        Future<void> openTargetConstellation() async {
          await tester.drag(omnibarFinder, const Offset(0, -80));
          await tester.pumpAndSettle();
          expect(constellationFinder, findsOneWidget);
        }

        // 1. Swipe ↓ on Home Omnibar closes open Target Constellation.
        await openTargetConstellation();
        await tester.drag(omnibarFinder, const Offset(0, 80));
        await tester.pumpAndSettle();
        expect(constellationFinder, findsNothing);

        // 2. Swipe ↓ directly on Target Constellation closes it.
        await openTargetConstellation();
        await tester.drag(constellationFinder, const Offset(0, 80));
        await tester.pumpAndSettle();
        expect(constellationFinder, findsNothing);

        // 3. Tapping anywhere on Home feed outside closes Target Constellation.
        await openTargetConstellation();
        await tester.tapAt(const Offset(180, 180));
        await tester.pumpAndSettle();
        expect(constellationFinder, findsNothing);

        // 4. Starting to scroll the Home feed auto-closes Target Constellation.
        await openTargetConstellation();
        final list = tester.widget<ListView>(
          find.byKey(const ValueKey<String>('home-archipelago-list')),
        );
        list.controller!.jumpTo(48.0);
        await tester.pumpAndSettle();
        expect(constellationFinder, findsNothing);
      },
    );

    testWidgets(
      'Search mode opens via ← and exits via ↓ swipe and tap-outside when empty',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(localSessions: _manySessions(4));
        addTearDown(() => _disposeHomeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        final omnibarFinder = find.byKey(
          const ValueKey<String>('home-omnibar-island'),
        );
        final searchFieldFinder = find.byKey(
          const ValueKey<String>('home-omnibar-search-field'),
        );

        // Enter search via ← swipe.
        await tester.drag(omnibarFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsOneWidget);

        // Exit search via ↓ downward swipe on the search omnibar.
        await tester.drag(omnibarFinder, const Offset(0, 80));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsNothing);

        // Re-enter search via ← swipe; → right swipe also exits cleanly.
        await tester.drag(omnibarFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsOneWidget);

        await tester.drag(omnibarFinder, const Offset(90, 0));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsNothing);

        // Re-enter search via ← swipe; tap outside with empty query exits.
        await tester.drag(omnibarFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsOneWidget);

        await tester.tapAt(const Offset(180, 200));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsNothing);

        // Re-enter search and enter non-empty query; tap outside keeps search open.
        await tester.drag(omnibarFinder, const Offset(-90, 0));
        await tester.pumpAndSettle();
        await tester.enterText(searchFieldFinder, 'Conversation 1');
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(180, 200));
        await tester.pumpAndSettle();
        expect(searchFieldFinder, findsOneWidget);
      },
    );

    testWidgets(
      'HomeSettingsConstellation and HomeProjectsOverlay close via scrim tap and ↓ swipe on header',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(localSessions: _manySessions(2));
        addTearDown(() => _disposeHomeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        final topCrown = find.byKey(
          const ValueKey<String>('home-top-arc-dial'),
        );
        final settingsOverlay = find.byKey(
          const ValueKey<String>('home-settings-constellation-overlay'),
        );
        final projectsOverlay = find.byKey(
          const ValueKey<String>('home-projects-overlay'),
        );

        // 1. Open HomeSettingsConstellation -> ↓ swipe on header closes cleanly.
        await tester.tap(topCrown);
        await tester.pumpAndSettle();
        expect(settingsOverlay, findsOneWidget);

        await tester.drag(
          find.byKey(const ValueKey<String>('sky-constellation-crown-collapse')),
          const Offset(0, 72),
        );
        await tester.pumpAndSettle();
        expect(settingsOverlay, findsNothing);

        // 2. Open HomeSettingsConstellation -> tapping scrim outside closes cleanly.
        await tester.tap(topCrown);
        await tester.pumpAndSettle();
        expect(settingsOverlay, findsOneWidget);

        await tester.tapAt(const Offset(180, 740));
        await tester.pumpAndSettle();
        expect(settingsOverlay, findsNothing);

        // 3. Open HomeProjectsOverlay -> ↓ swipe on header closes cleanly.
        await tester.tap(topCrown);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-projects-island')),
        );
        await tester.pumpAndSettle();
        expect(projectsOverlay, findsOneWidget);

        await tester.drag(
          find.byKey(const ValueKey<String>('home-projects-close-crown')),
          const Offset(0, 72),
        );
        await tester.pumpAndSettle();
        expect(projectsOverlay, findsNothing);

        // 4. Open HomeProjectsOverlay -> tapping scrim outside closes cleanly.
        await tester.tap(topCrown);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('home-settings-projects-island')),
        );
        await tester.pumpAndSettle();
        expect(projectsOverlay, findsOneWidget);

        await tester.tapAt(const Offset(180, 740));
        await tester.pumpAndSettle();
        expect(projectsOverlay, findsNothing);
      },
    );
  });

  group('Deliverable 2 — High-Contrast Micro-Capsule Backing for Cue Labels', () {
    testWidgets(
      'HomeOmnibar compass cue renders with translucent micro-capsule backing',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final rig = await _createHomeRig(localSessions: _manySessions(2));
        addTearDown(() => _disposeHomeRig(rig));

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        final omnibarCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('home-omnibar-island')),
        );
        final gesture = await tester.startGesture(omnibarCenter);
        await gesture.moveBy(const Offset(-40, 0));
        await tester.pump();

        final pillFinder = find.byKey(
          const ValueKey<String>('home-omnibar-compass-cue-pill'),
        );
        expect(pillFinder, findsOneWidget);
        expect(find.text('← SEARCH SESSIONS'), findsOneWidget);

        final decorated = tester.widget<DecoratedBox>(pillFinder);
        final box = decorated.decoration as BoxDecoration;
        expect(box.borderRadius, BorderRadius.circular(999.0));
        expect(box.color, isNotNull);
        expect(box.color!.a, closeTo(0.92, 0.02));
        expect(box.border, isNotNull);
        expect(box.boxShadow, isNotEmpty);

        await gesture.cancel();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'SkyArcDialOverlay and SkyIslandEffortLever floating labels render with micro-pill backing',
      (tester) async {
        useNarrowPhoneViewport(tester);

        // 1. SkyArcDialOverlay detent labels (verified at 1.35x text scale on 360px).
        const palette = SkyIslandPalette.dark;
        const track = SkyArcTrack(
          unitDir: Offset(0, 1),
          unitNormal: Offset(-1, 0),
          radius: 180.0,
          stepLength: 56.0,
          slots: <SkyIslandMode>[
            SkyIslandMode.room,
            SkyIslandMode.studio,
            SkyIslandMode.settings,
          ],
        );
        const sample = SkyArcSample(
          visualSlot: 2.0,
          lateralOffset: 0.0,
          activeDetentIndex: 2,
          camStrain: 0.0,
          crestFactor: 0.0,
          track: track,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.35)),
              child: child!,
            ),
            home: Scaffold(
              body: SizedBox(
                width: 360,
                height: SkyArcDialOverlay.overlayHeight,
                child: SkyArcDialOverlay(
                  track: track,
                  sample: sample,
                  unfold: 1.0,
                  restRadius: SkyIslandTokens.radiusRoomRest,
                  palette: palette,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final arcPillFinder = find.byKey(
          const ValueKey<String>('sky-arc-detent-pill-settings'),
        );
        final arcPill = tester.widget<DecoratedBox>(arcPillFinder);
        final arcBox = arcPill.decoration as BoxDecoration;
        expect(arcBox.borderRadius, BorderRadius.circular(999.0));
        expect(arcBox.color!.a, closeTo(0.90, 0.02));
        expect(arcBox.border, isNotNull);
        expect(tester.getSize(arcPillFinder).width, lessThanOrEqualTo(120.0));

        // 2. SkyIslandEffortLever thumb-arc detent labels at 1.35x text scale.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.35)),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: Builder(
                  builder: (context) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.noScaling),
                    child: SizedBox(
                      width: 160,
                      child: SkyIslandEffortLever(
                        label: 'EFFORT',
                        tiers: const <String>['MINIMAL', 'MEDIUM', 'THINKING'],
                        selectedIndex: 2,
                        onChanged: (_) {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final leverCenter = tester.getCenter(find.byType(SkyIslandEffortLever));
        final drag = await tester.startGesture(leverCenter);
        await drag.moveBy(const Offset(0, -32));
        await tester.pump();
        expect(tester.takeException(), isNull);

        final effortPillFinder = find.byKey(
          const ValueKey<String>('sky-effort-detent-pill-2'),
        );
        expect(effortPillFinder, findsOneWidget);
        final effortBox =
            tester.widget<DecoratedBox>(effortPillFinder).decoration
                as BoxDecoration;
        expect(effortBox.borderRadius, BorderRadius.circular(999.0));
        expect(effortBox.color!.a, closeTo(0.90, 0.02));
        expect(effortBox.border, isNotNull);
        expect(tester.getSize(effortPillFinder).height, greaterThan(20.0));

        await drag.cancel();
        await tester.pumpAndSettle();
      },
    );
  });

  group('Deliverable 3 — 120Hz Session Route-Entry Smoothness', () {
    testWidgets(
      'SkyIslandSurface suspends BackdropFilter during forward/reverse route transitions and mounts once completed',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final navKey = GlobalKey<NavigatorState>();

        Widget frostedIsland(
          String keyName, {
          double opacity = SkyIslandTokens.surfaceOpacityCrownDark,
        }) => SkyIslandSurface(
          key: ValueKey<String>(keyName),
          frostedBlurSigma: SkyIslandTokens.frostedBlurSigmaChrome,
          opacity: opacity,
          child: const SizedBox(width: 120, height: 34),
        );

        double surfaceAlphaOf(String keyName) {
          final box = tester.widget<DecoratedBox>(
            find.descendant(
              of: find.byKey(ValueKey<String>(keyName)),
              matching: find.byType(DecoratedBox),
            ),
          );
          final gradient = (box.decoration as BoxDecoration).gradient!
              as LinearGradient;
          return gradient.colors[1].a;
        }

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(body: Center(child: frostedIsland('home-island'))),
          ),
        );
        await tester.pumpAndSettle();

        // Settled Home route mounts its BackdropFilter at resting 0.60 opacity.
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(surfaceAlphaOf('home-island'), closeTo(0.60, 0.01));

        // Push second route with both a 0.60 and a 0.92 frosted island;
        // mid-slide BOTH routes suspend BackdropFilter with max(opacity, 0.86).
        navKey.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  frostedIsland('chat-island'),
                  frostedIsland('chat-high-opacity', opacity: 0.92),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(surfaceAlphaOf('home-island'), closeTo(0.86, 0.01));
        expect(surfaceAlphaOf('chat-island'), closeTo(0.86, 0.01));
        expect(surfaceAlphaOf('chat-high-opacity'), closeTo(0.92, 0.01));

        // Once route push completes, Chat route mounts BackdropFilter at resting opacities.
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('chat-island')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(surfaceAlphaOf('chat-island'), closeTo(0.60, 0.01));
        expect(surfaceAlphaOf('chat-high-opacity'), closeTo(0.92, 0.01));

        // Pop back: mid-reverse transition suspends BackdropFilter with firmer opacity.
        navKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(BackdropFilter), findsNothing);
        expect(surfaceAlphaOf('home-island'), closeTo(0.86, 0.01));
        expect(surfaceAlphaOf('chat-island'), closeTo(0.86, 0.01));
        expect(surfaceAlphaOf('chat-high-opacity'), closeTo(0.92, 0.01));

        // Once pop settles, Home mounts its BackdropFilter again at 0.60.
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('home-island')),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
        expect(surfaceAlphaOf('home-island'), closeTo(0.60, 0.01));
      },
    );

    testWidgets(
      'SkyIslandsStageController caches FragmentProgram process-wide across instances',
      (tester) async {
        SkyIslandsStageController.resetLensProgramCacheForTesting();
        addTearDown(SkyIslandsStageController.resetLensProgramCacheForTesting);

        var loadCalls = 0;
        SkyIslandsStageController.debugLensProgramLoader = (asset) async {
          loadCalls++;
          return null;
        };

        final store = SingularityWorkspaceController();
        addTearDown(store.dispose);

        final first = SkyIslandsStageController(
          vsync: const TestVSync(),
          singularityStore: store,
          stageKey: GlobalKey(),
        );
        final second = SkyIslandsStageController(
          vsync: const TestVSync(),
          singularityStore: store,
          stageKey: GlobalKey(),
        );
        addTearDown(() {
          first.dispose();
          second.dispose();
        });

        await tester.pump();
        expect(loadCalls, 1);

        // Third controller created after first load also hits the static cache.
        final third = SkyIslandsStageController(
          vsync: const TestVSync(),
          singularityStore: store,
          stageKey: GlobalKey(),
        );
        addTearDown(third.dispose);
        await tester.pump();
        expect(loadCalls, 1);

        // Transient exception clears cache so a subsequent controller retries.
        SkyIslandsStageController.resetLensProgramCacheForTesting();
        var retryCalls = 0;
        SkyIslandsStageController.debugLensProgramLoader = (asset) async {
          retryCalls++;
          if (retryCalls == 1) throw StateError('transient shader io');
          return null;
        };
        final failing = SkyIslandsStageController(
          vsync: const TestVSync(),
          singularityStore: store,
          stageKey: GlobalKey(),
        );
        addTearDown(failing.dispose);
        await tester.pump();
        expect(retryCalls, 1);

        final recovered = SkyIslandsStageController(
          vsync: const TestVSync(),
          singularityStore: store,
          stageKey: GlobalKey(),
        );
        addTearDown(recovered.dispose);
        await tester.pump();
        expect(retryCalls, 2);
      },
    );

    testWidgets(
      '_openSession defers subscribeSession until route animation completes for cached sessions, but subscribes immediately for cold sessions',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final now = DateTime.now().toUtc();
        final rig = await _createHomeRig(
          localSessions: <HubRemoteSession>[
            HubRemoteSession(
              id: 'sess-cached',
              nodeId: kLocalPhoneNodeId,
              title: 'Cached Session',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: now.subtract(const Duration(minutes: 1)),
            ),
            HubRemoteSession(
              id: 'sess-cold',
              nodeId: kLocalPhoneNodeId,
              title: 'Cold Session',
              agentId: 'demo-acp',
              status: 'idle',
              updatedAt: now.subtract(const Duration(minutes: 2)),
            ),
          ],
        );
        addTearDown(() => _disposeHomeRig(rig));

        rig.harness.customHandler = (env) {
          if (env.type != HubMessageType.sessionSubscribe) return;
          final sid = (env.payload['sessionId'] as String?) ?? 'sess-cached';
          final isCached = sid == 'sess-cached';
          rig.harness.emit(<String, Object?>{
            'version': 1,
            'id': 'snap_${env.id}',
            'type': HubMessageType.sessionSnapshot,
            'timestamp': now.toIso8601String(),
            'nodeId': kLocalPhoneNodeId,
            'correlationId': env.id,
            'payload': <String, Object?>{
              'sessionId': sid,
              'seq': 3,
              'header': <String, Object?>{
                'id': sid,
                'nodeId': kLocalPhoneNodeId,
                'title': isCached ? 'Cached Session' : 'Cold Session',
                'agentId': 'demo-acp',
                'status': 'idle',
              },
              'entries': isCached
                  ? <Map<String, Object?>>[
                      <String, Object?>{
                        'id': 'e1',
                        'role': 'user',
                        'kind': 'message',
                        'text': 'Already cached message',
                        'timestamp': now.toIso8601String(),
                      },
                    ]
                  : const <Object?>[],
              'pendingApprovals': const <Object?>[],
              'configOptions': const <Object?>[],
            },
          });
        };

        // Pre-seed cached mirror entries for `sess-cached`.
        rig.harness.emit(<String, Object?>{
          'version': 1,
          'id': 'seed_snap_cached',
          'type': HubMessageType.sessionSnapshot,
          'timestamp': now.toIso8601String(),
          'nodeId': kLocalPhoneNodeId,
          'payload': <String, Object?>{
            'sessionId': 'sess-cached',
            'seq': 2,
            'header': <String, Object?>{
              'id': 'sess-cached',
              'nodeId': kLocalPhoneNodeId,
              'title': 'Cached Session',
              'agentId': 'demo-acp',
              'status': 'idle',
            },
            'entries': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'e1',
                'role': 'user',
                'kind': 'message',
                'text': 'Already cached message',
                'timestamp': now.toIso8601String(),
              },
            ],
            'pendingApprovals': const <Object?>[],
            'configOptions': const <Object?>[],
          },
        });
        await tester.pump();
        expect(
          rig.controller.mirrorFor(kLocalPhoneNodeId, 'sess-cached')?.entries,
          isNotEmpty,
        );
        expect(
          rig.controller.mirrorFor(kLocalPhoneNodeId, 'sess-cold'),
          isNull,
        );

        await tester.pumpWidget(_wrapHomeApp(rig.controller));
        await tester.pumpAndSettle();

        int subscribeCountFor(String sid) => rig.harness.sent
            .where(
              (env) =>
                  env.type == HubMessageType.sessionSubscribe &&
                  env.payload['sessionId'] == sid,
            )
            .length;

        // 1. Tap cached session -> NOT subscribed mid-slide, subscribed once settled.
        rig.harness.sent.clear();
        await tester.tap(find.text('Cached Session'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(subscribeCountFor('sess-cached'), 0);

        await tester.pumpAndSettle();
        expect(subscribeCountFor('sess-cached'), 1);

        // Return to Home.
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();

        // 2. Tap cached session and pop mid-slide -> deferred subscribe is cancelled.
        rig.harness.sent.clear();
        await tester.tap(find.text('Cached Session'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(subscribeCountFor('sess-cached'), 0);
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
        expect(subscribeCountFor('sess-cached'), 0);

        // 3. Tap cold uncached session -> subscribed immediately before slide finishes.
        rig.harness.sent.clear();
        await tester.tap(find.text('Cold Session'));
        await tester.pump();
        expect(subscribeCountFor('sess-cold'), 1);
        await tester.pumpAndSettle();
      },
    );
  });
}
