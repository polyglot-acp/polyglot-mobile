import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_mobile/ui/sky_islands/sky_islands.dart';

String _normalizePath(String path) => path.replaceAll('\\', '/');

List<File> _skyIslandFiles() {
  final dir = Directory('lib/ui/sky_islands');
  expect(dir.existsSync(), isTrue, reason: 'lib/ui/sky_islands must exist');
  final files = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((a, b) => _normalizePath(a.path).compareTo(_normalizePath(b.path)));
  return files;
}

void main() {
  group('TD-009 closed design & motion token contract', () {
    test('defines 4 altitude tiers with monotonic elevations in dark & light', () {
      expect(SkyIslandAltitude.values.length, 4);
      expect(
        SkyIslandAltitude.values.map((a) => a.level).toList(),
        <int>[0, 1, 2, 3],
      );

      for (final brightness in Brightness.values) {
        final specs = SkyIslandAltitude.values
            .map(
              (a) => SkyIslandTokens.elevationFor(a, brightness: brightness),
            )
            .toList();
        expect(specs[0].farAlpha, 0.0);
        for (var i = 1; i < specs.length; i++) {
          expect(specs[i].farOffsetY, greaterThan(specs[i - 1].farOffsetY));
          expect(specs[i].farBlur, greaterThan(specs[i - 1].farBlur));
          expect(specs[i].farAlpha, greaterThan(specs[i - 1].farAlpha));
        }
      }
    });

    test('enforces nested corner radius formula, 3 size classes, and springs', () {
      expect(SkyIslandTokens.outerRadius(10.0, 6.0), 16.0);
      expect(SkyIslandTokens.innerRadius(16.0, 6.0), 10.0);
      expect(
        SkyIslandTokens.innerRadius(8.0, 10.0),
        SkyIslandTokens.minInnerRadius,
      );

      expect(SkyIslandSizeClass.values, const <SkyIslandSizeClass>[
        SkyIslandSizeClass.hero,
        SkyIslandSizeClass.standard,
        SkyIslandSizeClass.openSkyBuoy,
      ]);
      expect(SkyIslandTokens.standardHeight, 62.0);
      expect(
        SkyIslandTokens.hydraulicHoldDuration,
        const Duration(milliseconds: 560),
      );
      expect(SkyIslandTokens.androidEdgeExclusionMargin, 24.0);

      expect(SkyIslandTokens.springTautDetent.stiffness, greaterThan(0.0));
      expect(SkyIslandTokens.springBuoyantSettle.stiffness, greaterThan(0.0));
      expect(SkyIslandTokens.springHydraulicPress.stiffness, greaterThan(0.0));

      expect(
        SkyIslandTokens.isInHorizontalEdgeExclusion(
          const Offset(10.0, 200.0),
          const Size(360.0, 792.0),
        ),
        isTrue,
      );
      expect(
        SkyIslandTokens.isInHorizontalEdgeExclusion(
          const Offset(350.0, 200.0),
          const Size(360.0, 792.0),
        ),
        isTrue,
      );
      expect(
        SkyIslandTokens.isInHorizontalEdgeExclusion(
          const Offset(180.0, 200.0),
          const Size(360.0, 792.0),
        ),
        isFalse,
      );
    });

    test('forbids raw visual/spring/alpha literals outside sky_island_tokens.dart', () {
      final violations = <String>[];
      // Permit explicit 0.0 / 1.0 endpoints while forbidding intermediate raw
      // numeric alpha magic literals outside the closed opacity scale.
      final rawAlphaPattern = RegExp(
        r'\.withValues\(\s*alpha:\s*(?!0(?:\.0+)?\b|1(?:\.0+)?\b)\d',
      );
      final rawLegacyAlphaPattern = RegExp(r'\.(withOpacity|withAlpha)\s*\(');
      final rawColorPattern = RegExp(r'\b(Color\(\s*0x|Colors\.)');
      final rawSpringPattern = RegExp(r'\bSpringDescription\(');
      final rawDurationPattern = RegExp(
        r'\bDuration\(\s*(seconds|milliseconds|microseconds)\s*:',
      );
      final rawRadiusPattern = RegExp(r'(BorderRadius|Radius)\.circular\(\s*\d');
      final adHocFlexPattern = RegExp(r'\bflex:\s*(44|56)\b');
      final spikeRefPattern = RegExp(r'\bspike\b', caseSensitive: false);
      final idleTickerPattern = RegExp(r'(Timer\.periodic\s*\(|\.repeat\s*\()');

      for (final file in _skyIslandFiles()) {
        final relPath = _normalizePath(file.path);
        final raw = file.readAsStringSync();
        final lines = raw.split('\n');

        if (raw.contains('\r')) {
          violations.add('$relPath contains CRLF line endings (pure LF required)');
        }
        if (lines.length >= 800) {
          violations.add('$relPath has ${lines.length} LOC (ADR 0012 target: < 800)');
        }
        if (spikeRefPattern.hasMatch(raw)) {
          violations.add('$relPath contains forbidden prototype reference');
        }
        if (adHocFlexPattern.hasMatch(raw)) {
          violations.add('$relPath contains ad-hoc 44/56 flex ratio');
        }
        if (idleTickerPattern.hasMatch(raw)) {
          violations.add('$relPath contains forbidden idle ticker / periodic timer');
        }

        if (relPath.endsWith('sky_island_tokens.dart')) continue;

        if (rawSpringPattern.hasMatch(raw)) {
          violations.add('$relPath instantiates raw SpringDescription outside tokens');
        }
        if (rawColorPattern.hasMatch(raw)) {
          violations.add('$relPath embeds raw Color literal outside tokens');
        }
        if (rawAlphaPattern.hasMatch(raw) || rawLegacyAlphaPattern.hasMatch(raw)) {
          violations.add('$relPath embeds raw numeric/legacy alpha outside tokens');
        }
        if (rawDurationPattern.hasMatch(raw)) {
          violations.add('$relPath embeds raw Duration(...) outside tokens');
        }
        if (rawRadiusPattern.hasMatch(raw)) {
          violations.add('$relPath embeds raw circular radius literal outside tokens');
        }
      }

      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('pure solvers enforce N=2..9 fission lattice & Stage-2 arc flick guard', () {
      for (var n = 2; n <= 9; n++) {
        final layout = SkyFissionGeometrySolver.solveLayout(
          count: n,
          availableWidth: 332.0,
        );
        expect(layout.shards.length, n);
        expect(
          layout.rowCounts.every((c) => c <= 3),
          isTrue,
          reason: 'N=$n must keep <= 3 shards/row on 360dp viewport',
        );
        for (final shard in layout.shards) {
          expect(shard.targetRect.left, greaterThanOrEqualTo(0.0));
          expect(shard.targetRect.right, lessThanOrEqualTo(332.0 + 0.01));
        }
      }

      // Stage-2 flick guard: high-speed flick stops at Stage 1 (ROOM<->STUDIO).
      final track = SkyArcDialSolver.lockTrack(
        initialDelta: const Offset(0.0, 24.0),
        currentMode: SkyIslandMode.room,
        stageWidth: 360.0,
      );
      expect(track.slots, const <SkyIslandMode>[
        SkyIslandMode.room,
        SkyIslandMode.studio,
        SkyIslandMode.settings,
      ]);

      final farPull = Offset(0.0, track.stepLength * 2.9);
      final fastFlick = SkyArcDialSolver.evaluate(
        deltaFromOrigin: farPull,
        track: track,
        previousDetentIndex: 1,
        flickSpeedPxPerSec: 1200.0,
      );
      expect(fastFlick.activeDetentIndex, 1);
      expect(fastFlick.activeMode, SkyIslandMode.studio);

      final deliberatePull = SkyArcDialSolver.evaluate(
        deltaFromOrigin: farPull,
        track: track,
        previousDetentIndex: 1,
        flickSpeedPxPerSec: 220.0,
      );
      expect(deliberatePull.activeDetentIndex, 2);
      expect(deliberatePull.activeMode, SkyIslandMode.settings);

      // Effort thumb-arc solver redirects near a right wall and returns null
      // when viewport is impossibly narrow.
      final redirected = SkyThumbArcSolver.solveTrack(
        originGlobal: const Offset(320.0, 320.0),
        rawDir: const Offset(1.0, 0.0),
        dragStartIdx: 1,
        tierCount: 4,
        screenSize: const Size(360.0, 792.0),
      );
      expect(redirected, isNotNull);
      expect(redirected!.wasRedirected, isTrue);

      final impossible = SkyThumbArcSolver.solveTrack(
        originGlobal: const Offset(50.0, 50.0),
        rawDir: const Offset(1.0, 0.0),
        dragStartIdx: 0,
        tierCount: 6,
        screenSize: const Size(120.0, 120.0),
      );
      expect(impossible, isNull);
    });
  });
}
