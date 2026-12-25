import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_islands.dart';

const Size _kNarrowViewport = Size(360.0, 792.0);

Widget _wrapViewport({
  required Widget child,
  Brightness brightness = Brightness.dark,
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: MediaQuery(
      data: MediaQueryData(
        size: _kNarrowViewport,
        disableAnimations: disableAnimations,
      ),
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(SkyIslandTokens.spaceMd),
            child: child,
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('Sky Islands 360x792 geometry & zero-idle-ticker backbone', () {
    for (final brightness in Brightness.values) {
      testWidgets(
        'renders full constellation cleanly on 360x792 (${brightness.name}) '
        'with 62dp equal-width standard tiles and zero idle tickers',
        (tester) async {
          tester.view.physicalSize = _kNarrowViewport;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final arcKey = GlobalKey<SkyIslandTopArcDialState>();
          final fissionKey = GlobalKey<SkyIslandFissionChoiceState>();
          final flipKey = GlobalKey<SkyIslandFlipTileState>();
          final leverKey = GlobalKey<SkyIslandEffortLeverState>();
          final pressKey = GlobalKey<SkyIslandHydraulicPressState>();
          final tearOffKey = GlobalKey<SkyIslandTearOffActionState>();

          var isStudio = false;
          var selectedModel = 'Model A';
          var bypassEnabled = false;
          var effortIdx = 1;
          var collapsedCount = 0;

          await tester.pumpWidget(
            _wrapViewport(
              brightness: brightness,
              child: StatefulBuilder(
                builder: (context, setState) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SkyIslandTopArcDial(
                        key: arcKey,
                        isStudioMode: isStudio,
                        title: isStudio ? 'STUDIO' : 'ROOM',
                        badgeText: '1·2',
                        settingsPreviewSummary: '$selectedModel · MED',
                        onModeChanged: (mode) => setState(
                          () => isStudio = mode == SkyIslandMode.studio,
                        ),
                        onOpenSettings: (_) {},
                      ),
                      const SizedBox(height: SkyIslandTokens.spaceLg),
                      SkyIslandSettingsConstellation(
                        crownTitle: 'SETTINGS // ROOM',
                        crownBadge: '0·0',
                        onCollapse: () => collapsedCount++,
                        heroItems: <SkyConstellationItem>[
                          SkyConstellationItem(
                            id: 'model',
                            child: SkyIslandFissionChoice(
                              key: fissionKey,
                              label: 'MODEL',
                              options: const <String>[
                                'Model A',
                                'Model B',
                                'Model C',
                                'Model D',
                                'Model E',
                              ],
                              selected: selectedModel,
                              onSelected: (v) =>
                                  setState(() => selectedModel = v),
                            ),
                          ),
                        ],
                        standardRows: <List<SkyConstellationItem>>[
                          <SkyConstellationItem>[
                            SkyConstellationItem(
                              id: 'bypass',
                              child: SkyIslandFlipTile(
                                key: flipKey,
                                label: 'BYPASS',
                                value: bypassEnabled,
                                onTitle: 'ENABLED',
                                offTitle: 'GUARDED',
                                onChanged: (v) =>
                                    setState(() => bypassEnabled = v),
                              ),
                            ),
                            SkyConstellationItem(
                              id: 'effort',
                              child: SkyIslandEffortLever(
                                key: leverKey,
                                label: 'EFFORT',
                                tiers: const <String>[
                                  'LOW',
                                  'MED',
                                  'HIGH',
                                  'MAX',
                                ],
                                selectedIndex: effortIdx,
                                onChanged: (i) => setState(() => effortIdx = i),
                              ),
                            ),
                          ],
                          <SkyConstellationItem>[
                            SkyConstellationItem(
                              id: 'compact',
                              child: SkyIslandHydraulicPress(
                                key: pressKey,
                                label: 'COMPACT',
                                idleCaption: 'HOLD TO COMPACT',
                                onCommit: () {},
                              ),
                            ),
                            SkyConstellationItem(
                              id: 'delete',
                              child: SkyIslandTearOffAction(
                                key: tearOffKey,
                                label: 'DELETE',
                                idleCaption: 'PULL TO DELETE',
                                onCommit: () {},
                              ),
                            ),
                          ],
                        ],
                        buoys: <Widget>[
                          SkyIslandOpenSkyBuoy(
                            icon: Icons.tune_rounded,
                            label: 'Configure',
                            onTap: () {},
                          ),
                          SkyIslandOpenSkyBuoy(
                            icon: Icons.undo_rounded,
                            label: 'Recall All',
                            onTap: () {},
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          );
          await tester.pump();

          expect(tester.takeException(), isNull);
          expect(find.byType(Slider), findsNothing);

          // All 4 standard tiles have exact 62dp height and symmetric widths
          // (no ad-hoc 44:56 ratio skew).
          final flipSize = tester.getSize(find.byKey(flipKey));
          final leverSize = tester.getSize(find.byKey(leverKey));
          final pressSize = tester.getSize(find.byKey(pressKey));
          final tearOffSize = tester.getSize(find.byKey(tearOffKey));

          expect(flipSize.height, SkyIslandTokens.standardHeight);
          expect(leverSize.height, SkyIslandTokens.standardHeight);
          expect(pressSize.height, SkyIslandTokens.standardHeight);
          expect(tearOffSize.height, SkyIslandTokens.standardHeight);
          expect((flipSize.width - leverSize.width).abs(), lessThan(0.5));
          expect((pressSize.width - tearOffSize.width).abs(), lessThan(0.5));

          // Zero idle tickers at rest across every stateful primitive.
          expect(arcKey.currentState!.isTickerActiveForTesting, isFalse);
          expect(fissionKey.currentState!.isTickerActiveForTesting, isFalse);
          expect(flipKey.currentState!.isTickerActiveForTesting, isFalse);
          expect(leverKey.currentState!.isTickerActiveForTesting, isFalse);
          expect(pressKey.currentState!.isTickerActiveForTesting, isFalse);
          expect(tearOffKey.currentState!.isTickerActiveForTesting, isFalse);

          // Crown tap collapses constellation cleanly.
          await tester.tap(
            find.byKey(const ValueKey<String>('sky-constellation-crown-collapse')),
          );
          await tester.pump();
          expect(collapsedCount, 1);
        },
      );
    }
  });

  group('Sky Islands physical interactions & safety invariants', () {
    testWidgets('top arc dial toggles mode on Stage-1 drag and opens settings on tap', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dialKey = GlobalKey<SkyIslandTopArcDialState>();
      SkyIslandMode? lastMode;
      var openSettingsCalls = 0;

      await tester.pumpWidget(
        _wrapViewport(
          child: SkyIslandTopArcDial(
            key: dialKey,
            isStudioMode: false,
            title: 'ROOM',
            onModeChanged: (m) => lastMode = m,
            onOpenSettings: (_) => openSettingsCalls++,
          ),
        ),
      );

      final hubFinder = find.byKey(const ValueKey<String>('sky-top-arc-dial-hub'));
      await tester.tap(hubFinder);
      await tester.pumpAndSettle();
      expect(openSettingsCalls, 1);

      // Drag downward ~64dp -> Stage 1 (ROOM -> STUDIO).
      final center = tester.getCenter(hubFinder);
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0.0, 20.0), timeStamp: const Duration(milliseconds: 80));
      await tester.pump();
      await gesture.moveBy(const Offset(0.0, 44.0), timeStamp: const Duration(milliseconds: 180));
      await tester.pump();
      await gesture.up(timeStamp: const Duration(milliseconds: 220));
      await tester.pumpAndSettle();

      expect(lastMode, SkyIslandMode.studio);
      expect(dialKey.currentState!.isTickerActiveForTesting, isFalse);
    });

    testWidgets('fission choice expands N shards and re-fuses on shard tap', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey<SkyIslandFissionChoiceState>();
      var selected = 'Alpha';
      final engagedStates = <bool>[];

      await tester.pumpWidget(
        _wrapViewport(
          child: StatefulBuilder(
            builder: (context, setState) => SkyIslandFissionChoice(
              key: key,
              label: 'MODEL',
              options: const <String>['Alpha', 'Beta', 'Gamma', 'Delta', 'Echo'],
              selected: selected,
              onSelected: (v) => setState(() => selected = v),
              onEngagedChanged: engagedStates.add,
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('sky-fission-mother-hub')));
      await tester.pumpAndSettle();
      expect(key.currentState!.isExpandedForTesting, isTrue);
      expect(find.byKey(const ValueKey<String>('sky-fission-shard-Delta')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('sky-fission-shard-Delta')));
      await tester.pumpAndSettle();

      expect(selected, 'Delta');
      expect(key.currentState!.isExpandedForTesting, isFalse);
      expect(key.currentState!.isTickerActiveForTesting, isFalse);
      expect(engagedStates, const <bool>[true, false]);
    });

    testWidgets('effort lever cycles on tap and opens/clears thumb-arc overlay on drag', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey<SkyIslandEffortLeverState>();
      var index = 0;

      await tester.pumpWidget(
        _wrapViewport(
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: StatefulBuilder(
                builder: (context, setState) => SkyIslandEffortLever(
                  key: key,
                  label: 'EFFORT',
                  tiers: const <String>['LOW', 'MED', 'HIGH', 'MAX'],
                  selectedIndex: index,
                  onChanged: (i) => setState(() => index = i),
                ),
              ),
            ),
          ),
        ),
      );

      final leverFinder = find.byKey(const ValueKey<String>('sky-effort-lever'));
      await tester.tap(leverFinder);
      await tester.pumpAndSettle();
      expect(index, 1);

      final center = tester.getCenter(leverFinder);
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(52.0, 0.0));
      await tester.pump();
      expect(key.currentState!.hasOverlayForTesting, isTrue);
      expect(index, greaterThanOrEqualTo(2));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(key.currentState!.hasOverlayForTesting, isFalse);
      expect(key.currentState!.isTickerActiveForTesting, isFalse);
    });

    testWidgets('4-way flip tile flips on tap and vertical/horizontal scrubs', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey<SkyIslandFlipTileState>();
      var value = false;

      await tester.pumpWidget(
        _wrapViewport(
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: StatefulBuilder(
                builder: (context, setState) => SkyIslandFlipTile(
                  key: key,
                  label: 'BYPASS',
                  value: value,
                  onTitle: 'ON',
                  offTitle: 'OFF',
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      );

      final tileFinder = find.byKey(const ValueKey<String>('sky-flip-tile'));
      await tester.tap(tileFinder);
      await tester.pumpAndSettle();
      expect(value, isTrue);

      // Vertical scrub past 90° flips back to false.
      final center = tester.getCenter(tileFinder);
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0.0, 50.0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(value, isFalse);
      expect(key.currentState!.isTickerActiveForTesting, isFalse);
    });

    testWidgets('560ms hydraulic press ignores taps/swipes and commits on steady hold', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey<SkyIslandHydraulicPressState>();
      var commits = 0;

      await tester.pumpWidget(
        _wrapViewport(
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: SkyIslandHydraulicPress(
                key: key,
                label: 'COMPACT',
                idleCaption: 'HOLD',
                onCommit: () => commits++,
              ),
            ),
          ),
        ),
      );

      final pressFinder = find.byKey(const ValueKey<String>('sky-hydraulic-press'));
      // Casual tap -> 0 commits.
      await tester.tap(pressFinder);
      await tester.pump(const Duration(milliseconds: 100));
      expect(commits, 0);

      // Drift > 24dp during hold -> aborts cleanly.
      final center = tester.getCenter(pressFinder);
      final aborted = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 200));
      await aborted.moveBy(const Offset(36.0, 0.0));
      await tester.pump(const Duration(milliseconds: 450));
      await aborted.up();
      await tester.pumpAndSettle();
      expect(commits, 0);

      // Steady 560ms hold -> commits once.
      final steady = await tester.startGesture(center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await steady.up();
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pumpAndSettle();

      expect(commits, 1);
      expect(key.currentState!.isTickerActiveForTesting, isFalse);
    });

    testWidgets('small-control tear-off enforces size assertion, rebound, disarm & snap', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Hard Safety Rule: large control height throws AssertionError.
      expect(
        () => SkyIslandTearOffAction(
          label: 'LARGE',
          idleCaption: 'NOPE',
          height: 140.0,
          onCommit: () {},
        ),
        throwsAssertionError,
      );

      final key = GlobalKey<SkyIslandTearOffActionState>();
      var commits = 0;

      await tester.pumpWidget(
        _wrapViewport(
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: SkyIslandTearOffAction(
                key: key,
                label: 'DELETE',
                idleCaption: 'PULL',
                onCommit: () => commits++,
              ),
            ),
          ),
        ),
      );

      final tearFinder = find.byKey(const ValueKey<String>('sky-tear-off-action'));
      final center = tester.getCenter(tearFinder);

      // Short pull (< 96dp) -> rebounds with 0 commits.
      final shortPull = await tester.startGesture(center);
      await shortPull.moveBy(const Offset(0.0, 48.0));
      await tester.pump();
      expect(key.currentState!.isDetachedForTesting, isTrue);
      expect(key.currentState!.isSnappedForTesting, isFalse);
      await shortPull.up();
      await tester.pumpAndSettle();
      expect(commits, 0);

      // Pull past 96dp then pull back < 70dp -> disarms with 0 commits.
      final disarmedPull = await tester.startGesture(center);
      await disarmedPull.moveBy(const Offset(0.0, 110.0));
      await tester.pump();
      expect(key.currentState!.isSnappedForTesting, isTrue);
      await disarmedPull.moveBy(const Offset(0.0, -60.0));
      await tester.pump();
      expect(key.currentState!.isSnappedForTesting, isFalse);
      await disarmedPull.up();
      await tester.pumpAndSettle();
      expect(commits, 0);

      // Pull past 96dp and release -> commits cleanly.
      final commitPull = await tester.startGesture(center);
      await commitPull.moveBy(const Offset(0.0, 112.0));
      await tester.pump();
      expect(key.currentState!.isSnappedForTesting, isTrue);
      await commitPull.up();
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pumpAndSettle();

      expect(commits, 1);
      expect(key.currentState!.isDetachedForTesting, isFalse);
      expect(key.currentState!.isTickerActiveForTesting, isFalse);
    });

    testWidgets('respects MediaQuery.disableAnimations across interactive controls', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final flipKey = GlobalKey<SkyIslandFlipTileState>();
      var flipped = false;

      await tester.pumpWidget(
        _wrapViewport(
          disableAnimations: true,
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: StatefulBuilder(
                builder: (context, setState) => SkyIslandFlipTile(
                  key: flipKey,
                  label: 'BYPASS',
                  value: flipped,
                  onTitle: 'ON',
                  offTitle: 'OFF',
                  onChanged: (v) => setState(() => flipped = v),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('sky-flip-tile')));
      await tester.pump();
      expect(flipped, isTrue);
      expect(flipKey.currentState!.isTickerActiveForTesting, isFalse);
    });
  });
}
