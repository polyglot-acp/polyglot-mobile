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
      // Progressive 2x2: N=5 initially cleaves into 3 models + MORE (+2).
      expect(find.byKey(const ValueKey<String>('sky-fission-shard-more')), findsOneWidget);
      expect(find.text('MORE (+2)'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sky-fission-shard-Delta')), findsNothing);

      // Expand full grid -> reveals Delta + LESS toggle.
      await tester.tap(find.byKey(const ValueKey<String>('sky-fission-shard-more')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('sky-fission-shard-Delta')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('sky-fission-shard-less')), findsOneWidget);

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
      // Commit-on-release: preview updates mid-drag without invoking onChanged.
      expect(index, 1);
      expect(find.text('3/4'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();
      expect(index, greaterThanOrEqualTo(2));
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
      final leverKey = GlobalKey<SkyIslandEffortLeverState>();
      final pressKey = GlobalKey<SkyIslandHydraulicPressState>();
      final tearKey = GlobalKey<SkyIslandTearOffActionState>();
      final fissionKey = GlobalKey<SkyIslandFissionChoiceState>();
      final dialKey = GlobalKey<SkyIslandTopArcDialState>();
      var flipped = false;
      var effort = 0;
      var model = 'A';
      var isStudio = false;
      var pressCommits = 0;
      var tearCommits = 0;

      await tester.pumpWidget(
        _wrapViewport(
          disableAnimations: true,
          child: StatefulBuilder(
            builder: (context, setState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SkyIslandTopArcDial(
                  key: dialKey,
                  isStudioMode: isStudio,
                  title: isStudio ? 'STUDIO' : 'ROOM',
                  onModeChanged: (m) =>
                      setState(() => isStudio = m == SkyIslandMode.studio),
                  onOpenSettings: (_) {},
                ),
                const SizedBox(height: SkyIslandTokens.spaceSm),
                SkyIslandFissionChoice(
                  key: fissionKey,
                  label: 'MODEL',
                  options: const <String>['A', 'B', 'C'],
                  selected: model,
                  onSelected: (v) => setState(() => model = v),
                ),
                const SizedBox(height: SkyIslandTokens.spaceSm),
                Row(
                  children: [
                    Expanded(
                      child: SkyIslandFlipTile(
                        key: flipKey,
                        label: 'BYPASS',
                        value: flipped,
                        onTitle: 'ON',
                        offTitle: 'OFF',
                        onChanged: (v) => setState(() => flipped = v),
                      ),
                    ),
                    const SizedBox(width: SkyIslandTokens.islandGutter),
                    Expanded(
                      child: SkyIslandEffortLever(
                        key: leverKey,
                        label: 'EFFORT',
                        tiers: const <String>['LOW', 'HIGH'],
                        selectedIndex: effort,
                        onChanged: (i) => setState(() => effort = i),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SkyIslandTokens.spaceSm),
                Row(
                  children: [
                    Expanded(
                      child: SkyIslandHydraulicPress(
                        key: pressKey,
                        label: 'COMPACT',
                        idleCaption: 'HOLD',
                        onCommit: () => pressCommits++,
                      ),
                    ),
                    const SizedBox(width: SkyIslandTokens.islandGutter),
                    Expanded(
                      child: SkyIslandTearOffAction(
                        key: tearKey,
                        label: 'DELETE',
                        idleCaption: 'PULL',
                        onCommit: () => tearCommits++,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('sky-flip-tile')));
      await tester.tap(find.byKey(const ValueKey<String>('sky-effort-lever')));
      await tester.tap(find.byKey(const ValueKey<String>('sky-fission-mother-hub')));
      await tester.pump();
      expect(flipped, isTrue);
      expect(effort, 1);
      expect(fissionKey.currentState!.isExpandedForTesting, isTrue);
      await tester.tap(find.byKey(const ValueKey<String>('sky-fission-shard-C')));
      await tester.pump();
      expect(model, 'C');

      final tearCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('sky-tear-off-action')),
      );
      final tearDrag = await tester.startGesture(tearCenter);
      await tearDrag.moveBy(const Offset(0.0, 112.0));
      await tester.pump();
      await tearDrag.up();
      await tester.pump(const Duration(milliseconds: 1500));
      expect(tearCommits, 1);

      final pressCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('sky-hydraulic-press')),
      );
      final pressHold = await tester.startGesture(pressCenter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await pressHold.up();
      await tester.pump(const Duration(milliseconds: 1500));
      expect(pressCommits, 1);

      expect(flipKey.currentState!.isTickerActiveForTesting, isFalse);
      expect(leverKey.currentState!.isTickerActiveForTesting, isFalse);
      expect(fissionKey.currentState!.isTickerActiveForTesting, isFalse);
      expect(pressKey.currentState!.isTickerActiveForTesting, isFalse);
      expect(tearKey.currentState!.isTickerActiveForTesting, isFalse);
      expect(dialKey.currentState!.isTickerActiveForTesting, isFalse);
    });
  });

  group('Sky Islands edge-case & lifecycle regressions (R1-R8)', () {
    testWidgets('effort lever handles 1-tier safely & deduplicates same-frame moves', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // R1: single-tier build must never throw RangeError.
      await tester.pumpWidget(
        _wrapViewport(
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: SkyIslandEffortLever(
                label: 'EFFORT',
                tiers: const <String>['AUTO'],
                selectedIndex: 0,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('AUTO'), findsOneWidget);

      // R4: dragging across tiers commits on release (zero mid-drag spam and
      // zero emission on cancel).
      final key = GlobalKey<SkyIslandEffortLeverState>();
      final emitted = <int>[];
      await tester.pumpWidget(
        _wrapViewport(
          child: Center(
            child: SizedBox(
              width: 160.0,
              child: SkyIslandEffortLever(
                key: key,
                label: 'EFFORT',
                tiers: const <String>['LOW', 'MED', 'HIGH', 'MAX'],
                selectedIndex: 0,
                onChanged: emitted.add,
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(
        find.byKey(const ValueKey<String>('sky-effort-lever')),
      );
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(46.0, 0.0));
      await gesture.moveBy(const Offset(4.0, 0.0));
      await gesture.moveBy(const Offset(4.0, 0.0));
      await tester.pump();
      expect(emitted, isEmpty);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(emitted, isEmpty);
      expect(key.currentState!.hasOverlayForTesting, isFalse);

      // Release commit emits exactly once with final tier.
      final commitDrag = await tester.startGesture(center);
      await commitDrag.moveBy(const Offset(96.0, 0.0));
      await tester.pump();
      expect(emitted, isEmpty);
      await commitDrag.up();
      await tester.pumpAndSettle();
      expect(emitted, const <int>[2]);
    });

    testWidgets('fission N=1 ignores pan & N=5 supports zero-lift press-glide-release + cancel', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // R5: N=1 must not emit phantom shard or stick _reFusing.
      var singleSelected = 0;
      await tester.pumpWidget(
        _wrapViewport(
          child: SkyIslandFissionChoice(
            label: 'MODEL',
            options: const <String>['Solo'],
            selected: 'Solo',
            onSelected: (_) => singleSelected++,
          ),
        ),
      );
      final soloCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('sky-fission-mother-hub')),
      );
      final soloDrag = await tester.startGesture(soloCenter);
      await soloDrag.moveBy(const Offset(40.0, 12.0));
      await tester.pump();
      await soloDrag.up();
      await tester.pumpAndSettle();
      expect(singleSelected, 0);

      // R5: N=5 (with direct expansion) zero-lift press-glide-cancel does not
      // commit; press-glide-release commits.
      var selected = 'Alpha';
      await tester.pumpWidget(
        _wrapViewport(
          child: StatefulBuilder(
            builder: (context, setState) => SkyIslandFissionChoice(
              label: 'MODEL',
              options: const <String>['Alpha', 'Beta', 'Gamma', 'Delta', 'Echo'],
              selected: selected,
              progressiveThreshold: null,
              onSelected: (v) => setState(() => selected = v),
            ),
          ),
        ),
      );

      final hub = find.byKey(const ValueKey<String>('sky-fission-mother-hub'));
      final cancelDrag = await tester.startGesture(tester.getCenter(hub));
      await cancelDrag.moveBy(const Offset(0.0, 20.0));
      await tester.pumpAndSettle();
      final deltaCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('sky-fission-shard-Delta')),
      );
      await cancelDrag.moveTo(deltaCenter);
      await tester.pump();
      await cancelDrag.cancel();
      await tester.pumpAndSettle();
      expect(selected, 'Alpha');

      // Now complete zero-lift commit on Echo.
      await tester.tap(find.byKey(const ValueKey<String>('sky-fission-shard-Echo')));
      await tester.pumpAndSettle();
      expect(selected, 'Echo');
    });

    testWidgets('top arc dial keeps full overlay width without accessories & resets track on rapid drags', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var isStudio = false;
      final modes = <SkyIslandMode>[];
      await tester.pumpWidget(
        _wrapViewport(
          child: StatefulBuilder(
            builder: (context, setState) => SkyIslandTopArcDial(
              isStudioMode: isStudio,
              title: isStudio ? 'STUDIO' : 'ROOM',
              badgeText: 'EXTREMELY-LONG-BADGE-OVERFLOW-GUARD',
              onModeChanged: (m) {
                modes.add(m);
                setState(() => isStudio = m == SkyIslandMode.studio);
              },
              onOpenSettings: (_) {},
            ),
          ),
        ),
      );

      final hubFinder = find.byKey(const ValueKey<String>('sky-top-arc-dial-hub'));
      final g1 = await tester.startGesture(tester.getCenter(hubFinder));
      await g1.moveBy(const Offset(0.0, 22.0), timeStamp: const Duration(milliseconds: 80));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await g1.moveBy(const Offset(0.0, 44.0), timeStamp: const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 40));

      // R6: overlay spans full available header width (~336dp), not 158dp pill width.
      final overlaySize = tester.getSize(
        find.byKey(const ValueKey<String>('sky-top-arc-dial-overlay')),
      );
      expect(overlaySize.width, greaterThan(300.0));

      await g1.up(timeStamp: const Duration(milliseconds: 220));
      // R3: start a second drag immediately before collapse spring finishes.
      await tester.pump(const Duration(milliseconds: 32));
      final g2 = await tester.startGesture(tester.getCenter(hubFinder));
      await g2.moveBy(const Offset(0.0, 12.0), timeStamp: const Duration(milliseconds: 300));
      await tester.pump();
      await g2.moveBy(const Offset(0.0, 56.0), timeStamp: const Duration(milliseconds: 420));
      await tester.pump();
      await g2.up(timeStamp: const Duration(milliseconds: 460));
      await tester.pumpAndSettle();

      expect(modes, const <SkyIslandMode>[
        SkyIslandMode.studio,
        SkyIslandMode.room,
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('synchronous unmount inside callbacks never throws post-dispose errors (R2)', (
      tester,
    ) async {
      tester.view.physicalSize = _kNarrowViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Helper to mount a widget that removes itself synchronously on callback.
      Future<void> verifyUnmount(
        Widget Function(VoidCallback unmount) builder,
        Future<void> Function() trigger,
      ) async {
        var mountedFlag = true;
        await tester.pumpWidget(
          _wrapViewport(
            child: StatefulBuilder(
              builder: (context, setState) => mountedFlag
                  ? Center(
                      child: SizedBox(
                        width: 240.0,
                        child: builder(() => setState(() => mountedFlag = false)),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        );
        await trigger();
        await tester.pump(const Duration(milliseconds: 1600));
        await tester.pumpAndSettle();
        expect(mountedFlag, isFalse);
        expect(tester.takeException(), isNull);
      }

      await verifyUnmount(
        (unmount) => SkyIslandHydraulicPress(
          label: 'COMPACT',
          idleCaption: 'HOLD',
          onCommit: unmount,
        ),
        () async {
          final g = await tester.startGesture(
            tester.getCenter(find.byKey(const ValueKey<String>('sky-hydraulic-press'))),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          await g.up();
        },
      );

      await verifyUnmount(
        (unmount) => SkyIslandTearOffAction(
          label: 'DELETE',
          idleCaption: 'PULL',
          onCommit: unmount,
        ),
        () async {
          final g = await tester.startGesture(
            tester.getCenter(find.byKey(const ValueKey<String>('sky-tear-off-action'))),
          );
          await g.moveBy(const Offset(0.0, 112.0));
          await tester.pump();
          await g.up();
        },
      );

      await verifyUnmount(
        (unmount) => SkyIslandTopArcDial(
          isStudioMode: false,
          title: 'ROOM',
          onModeChanged: (_) => unmount(),
          onOpenSettings: (_) => unmount(),
        ),
        () async {
          await tester.tap(find.byKey(const ValueKey<String>('sky-top-arc-dial-hub')));
        },
      );

      await verifyUnmount(
        (unmount) => SkyIslandFlipTile(
          label: 'BYPASS',
          value: false,
          onTitle: 'ON',
          offTitle: 'OFF',
          onChanged: (_) => unmount(),
        ),
        () async {
          await tester.tap(find.byKey(const ValueKey<String>('sky-flip-tile')));
        },
      );

      await verifyUnmount(
        (unmount) => SkyIslandEffortLever(
          label: 'EFFORT',
          tiers: const <String>['LOW', 'HIGH'],
          selectedIndex: 0,
          onChanged: (_) => unmount(),
        ),
        () async {
          await tester.tap(find.byKey(const ValueKey<String>('sky-effort-lever')));
        },
      );

      // R11: mid-drag unmount while root thumb-arc overlay is mounted.
      final midDragLeverKey = GlobalKey<SkyIslandEffortLeverState>();
      await verifyUnmount(
        (unmount) => SkyIslandEffortLever(
          key: midDragLeverKey,
          label: 'EFFORT',
          tiers: const <String>['LOW', 'MED', 'HIGH', 'MAX'],
          selectedIndex: 0,
          onChanged: (_) => unmount(),
        ),
        () async {
          final g = await tester.startGesture(
            tester.getCenter(find.byKey(const ValueKey<String>('sky-effort-lever'))),
          );
          await g.moveBy(const Offset(18.0, 0.0));
          await tester.pump();
          expect(midDragLeverKey.currentState!.hasOverlayForTesting, isTrue);
          await g.moveBy(const Offset(42.0, 0.0));
          await tester.pump();
          await g.up();
        },
      );

      await verifyUnmount(
        (unmount) => SkyIslandFissionChoice(
          label: 'MODEL',
          options: const <String>['A', 'B'],
          selected: 'A',
          onSelected: (_) => unmount(),
        ),
        () async {
          await tester.tap(find.byKey(const ValueKey<String>('sky-fission-mother-hub')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey<String>('sky-fission-shard-B')));
        },
      );
    });
  });

  group('Sky Islands 120Hz zero-per-frame-rebuild regressions', () {
    testWidgets(
      'effort lever commits once on release with zero per-frame SkyIslandSurface rebuilds across 12+ drag frames',
      (tester) async {
        tester.view.physicalSize = _kNarrowViewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final key = GlobalKey<SkyIslandEffortLeverState>();
        var selectedIdx = 0;
        final emitted = <int>[];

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
                    selectedIndex: selectedIdx,
                    onChanged: (i) {
                      emitted.add(i);
                      setState(() => selectedIdx = i);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final leverFinder = find.byKey(
          const ValueKey<String>('sky-effort-lever'),
        );
        final center = tester.getCenter(leverFinder);
        final gesture = await tester.startGesture(center);
        await tester.pump();

        // Reset counter after pointer-down elevation transition.
        SkyIslandSurface.debugBuildCount = 0;

        // 15 continuous 8dp drag frames (~120dp total, crossing tiers 0 -> 1 -> 2 -> 3).
        for (var frame = 0; frame < 15; frame++) {
          await gesture.moveBy(const Offset(8.0, 0.0));
          await tester.pump(const Duration(milliseconds: 8));
        }

        // Zero mid-drag commits; overlay mounted; discrete surface rebuilds
        // strictly bounded to detent crossings (<= 3), never per-frame (15).
        expect(emitted, isEmpty);
        expect(key.currentState!.hasOverlayForTesting, isTrue);
        expect(
          find.byKey(const ValueKey<String>('sky-effort-thumb-arc-overlay')),
          findsOneWidget,
        );
        expect(SkyIslandSurface.debugBuildCount, lessThanOrEqualTo(3));

        // 10 continuous micro-moves within the SAME detent must produce ZERO
        // SkyIslandSurface rebuilds.
        SkyIslandSurface.debugBuildCount = 0;
        for (var frame = 0; frame < 10; frame++) {
          await gesture.moveBy(
            Offset(frame.isEven ? 1.5 : -1.5, 0.0),
          );
          await tester.pump(const Duration(milliseconds: 8));
        }
        expect(SkyIslandSurface.debugBuildCount, 0);

        // Release commits final tier exactly once and settles without per-frame
        // SkyIslandSurface rebuilds.
        await gesture.up();
        await tester.pump();
        expect(emitted.length, 1);
        expect(emitted.single, greaterThanOrEqualTo(2));
        expect(selectedIdx, emitted.single);

        SkyIslandSurface.debugBuildCount = 0;
        await tester.pumpAndSettle();
        expect(SkyIslandSurface.debugBuildCount, 0);
        expect(key.currentState!.hasOverlayForTesting, isFalse);
        expect(key.currentState!.isTickerActiveForTesting, isFalse);
      },
    );

    testWidgets(
      'flip tile scrubs & settles across 12+ frames with zero per-frame SkyIslandSurface rebuilds',
      (tester) async {
        tester.view.physicalSize = _kNarrowViewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final key = GlobalKey<SkyIslandFlipTileState>();
        var value = false;
        var changeCalls = 0;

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
                    onChanged: (v) {
                      changeCalls++;
                      setState(() => value = v);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final tileFinder = find.byKey(const ValueKey<String>('sky-flip-tile'));
        final center = tester.getCenter(tileFinder);
        final gesture = await tester.startGesture(center);
        await tester.pump();

        // Reset counter after pointer-down elevation change.
        SkyIslandSurface.debugBuildCount = 0;

        // 12 continuous scrub frames across the 90-degree midpoint (~72dp).
        for (var frame = 0; frame < 12; frame++) {
          await gesture.moveBy(const Offset(6.0, 0.0));
          await tester.pump(const Duration(milliseconds: 8));
        }

        // At most 1 face-swap surface build (0 -> 1 when crossing 90 deg),
        // never 12 per-frame rebuilds.
        expect(SkyIslandSurface.debugBuildCount, lessThanOrEqualTo(1));

        await gesture.up();
        await tester.pump();
        expect(changeCalls, 1);
        expect(value, isTrue);

        // Zero SkyIslandSurface rebuilds during the entire spring settle.
        SkyIslandSurface.debugBuildCount = 0;
        await tester.pumpAndSettle();
        expect(SkyIslandSurface.debugBuildCount, 0);
        expect(key.currentState!.isTickerActiveForTesting, isFalse);
      },
    );

    testWidgets(
      'settings constellation places RepaintBoundary inside co-field recoil Transform',
      (tester) async {
        tester.view.physicalSize = _kNarrowViewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var effortIdx = 0;
        var bypass = false;

        await tester.pumpWidget(
          _wrapViewport(
            child: StatefulBuilder(
              builder: (context, setState) => SkyIslandSettingsConstellation(
                crownTitle: 'SETTINGS',
                onCollapse: () {},
                standardRows: <List<SkyConstellationItem>>[
                  <SkyConstellationItem>[
                    SkyConstellationItem(
                      id: 'bypass',
                      child: SkyIslandFlipTile(
                        label: 'BYPASS',
                        value: bypass,
                        onTitle: 'ON',
                        offTitle: 'OFF',
                        onChanged: (v) => setState(() => bypass = v),
                      ),
                    ),
                    SkyConstellationItem(
                      id: 'effort',
                      child: SkyIslandEffortLever(
                        label: 'EFFORT',
                        tiers: const <String>['LOW', 'MED', 'HIGH'],
                        selectedIndex: effortIdx,
                        onChanged: (i) => setState(() => effortIdx = i),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final bypassFinder = find.byKey(
          const ValueKey<String>('sky-flip-tile'),
        );
        final innerBoundary = find
            .ancestor(
              of: bypassFinder,
              matching: find.byType(RepaintBoundary),
            )
            .first;
        // Verify the co-field recoil TweenAnimationBuilder is an ANCESTOR of
        // the slot's RepaintBoundary (not nested inside it).
        expect(
          find.ancestor(
            of: innerBoundary,
            matching: find.byType(TweenAnimationBuilder<double>),
          ),
          findsOneWidget,
        );

        // Pressing EFFORT recoils sibling BYPASS across multiple animation
        // frames without rebuilding BYPASS's SkyIslandSurface.
        final leverCenter = tester.getCenter(
          find.byKey(const ValueKey<String>('sky-effort-lever')),
        );
        final press = await tester.startGesture(leverCenter);
        await tester.pump();

        SkyIslandSurface.debugBuildCount = 0;
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(SkyIslandSurface.debugBuildCount, 0);

        await press.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'effort lever unmounting mid-drag while root overlay is active never throws use-after-dispose',
      (tester) async {
        tester.view.physicalSize = _kNarrowViewport;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final key = GlobalKey<SkyIslandEffortLeverState>();
        await tester.pumpWidget(
          _wrapViewport(
            child: Center(
              child: SizedBox(
                width: 160.0,
                child: SkyIslandEffortLever(
                  key: key,
                  label: 'EFFORT',
                  tiers: const <String>['LOW', 'MED', 'HIGH', 'MAX'],
                  selectedIndex: 0,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        );

        final center = tester.getCenter(
          find.byKey(const ValueKey<String>('sky-effort-lever')),
        );
        final drag = await tester.startGesture(center);
        await drag.moveBy(const Offset(52.0, 0.0));
        await tester.pump();
        expect(key.currentState!.hasOverlayForTesting, isTrue);

        // Unmount the lever during a build frame while pointer is still down
        // and root OverlayEntry is mounted (simulates approval interruption).
        await tester.pumpWidget(
          _wrapViewport(child: const SizedBox.shrink()),
        );
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('sky-effort-thumb-arc-overlay')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
