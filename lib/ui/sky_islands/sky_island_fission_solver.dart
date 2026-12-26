import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'sky_island_tokens.dart';

const double _kMotherMaxWidth = 228.0;
const double _kShardHeight = 48.0;
const double _kShardMinWidth = 74.0;
const double _kShardMaxWidth = 156.0;
const double _kGridGap = 8.0;

/// Two-row typographic display parts for a fissioned model shard, mirroring
/// Standard tile grammar (`kicker` on top, crisp short `title` on bottom).
@immutable
final class SkyFissionShardLabel {
  const SkyFissionShardLabel({this.kicker, required this.title});

  final String? kicker;
  final String title;
}

/// A single rendered slot inside a progressive-disclosure fission lattice.
@immutable
final class SkyFissionSlot {
  const SkyFissionSlot.option({
    required this.option,
    required this.label,
    required this.isSelected,
  }) : isMoreToggle = false,
       isLessToggle = false,
       _hiddenCount = 0;

  const SkyFissionSlot.more(int hiddenCount)
    : option = '__sky_fission_more__',
      label = const SkyFissionShardLabel(kicker: 'MODELS', title: ''),
      isSelected = false,
      isMoreToggle = true,
      isLessToggle = false,
      _hiddenCount = hiddenCount;

  const SkyFissionSlot.less()
    : option = '__sky_fission_less__',
      label = const SkyFissionShardLabel(kicker: 'MODELS', title: 'LESS'),
      isSelected = false,
      isMoreToggle = false,
      isLessToggle = true,
      _hiddenCount = 0;

  final String option;
  final SkyFissionShardLabel label;
  final bool isSelected;
  final bool isMoreToggle;
  final bool isLessToggle;
  final int _hiddenCount;

  String get displayTitle => isMoreToggle ? 'MORE (+$_hiddenCount)' : label.title;
  String? get displayKicker => label.kicker;
  String get semanticLabel => isMoreToggle
      ? 'Show $_hiddenCount more options'
      : (isLessToggle ? 'Show fewer options' : option);
  String get shardKey => isMoreToggle
      ? 'sky-fission-shard-more'
      : (isLessToggle ? 'sky-fission-shard-less' : 'sky-fission-shard-$option');
}

/// Deterministic crystal cleavage fracture polyline inside the mother island.
@immutable
final class SkyCrystalSeam {
  const SkyCrystalSeam({required this.points});

  final List<Offset> points;
}

/// Topological and geometric descriptor for a single fissioned shard.
@immutable
final class SkyFissionShardSpec {
  const SkyFissionShardSpec({
    required this.index,
    required this.originRect,
    required this.targetRect,
    required this.recoilAxis,
    required this.cleavedLeft,
    required this.cleavedRight,
    required this.cleavedTop,
    required this.cleavedBottom,
  });

  final int index;
  final Rect originRect;
  final Rect targetRect;
  final Offset recoilAxis;
  final bool cleavedLeft;
  final bool cleavedRight;
  final bool cleavedTop;
  final bool cleavedBottom;
}

/// Adjacent pair of shards sharing a cleaved crystal seam.
@immutable
final class SkyShardTether {
  const SkyShardTether({required this.a, required this.b});

  final int a;
  final int b;
}

/// Complete parametric `N`-shard crystal fission layout for `N >= 2`.
@immutable
final class SkyFissionLayout {
  const SkyFissionLayout({
    required this.rowCounts,
    required this.motherRect,
    required this.shards,
    required this.seams,
    required this.tethers,
    required this.expandedHeight,
  });

  final List<int> rowCounts;
  final Rect motherRect;
  final List<SkyFissionShardSpec> shards;
  final List<SkyCrystalSeam> seams;
  final List<SkyShardTether> tethers;
  final double expandedHeight;
}

/// Live pose of one shard during fission, hover, or gravitational re-fusion.
@immutable
final class SkyFissionShardPose {
  const SkyFissionShardPose({
    required this.rect,
    required this.scaleX,
    required this.scaleY,
    required this.tiltX,
    required this.tiltY,
    required this.bankZ,
    required this.opacity,
    required this.cleaveGlow,
    required this.isNucleus,
  });

  final Rect rect;
  final double scaleX;
  final double scaleY;
  final double tiltX;
  final double tiltY;
  final double bankZ;
  final double opacity;
  final double cleaveGlow;
  final bool isNucleus;
}

/// Pure algorithmic solver for Parametric `N`-Shard Obsidian Crystal Fission
/// (ADR 0014 Section 2.2).
///
/// Computes balanced multi-row crystal topology (`<= 3` per row on `360dp`)
/// for `N = 2..9+`, deterministic fracture polylines, burst recoil arcs, and
/// gravitational-nucleus collapse.
abstract final class SkyFissionGeometrySolver {
  static const double cleavageSplitT = 0.22;
  static const double motherMaxWidth = _kMotherMaxWidth;

  static const Map<String, String> _kKnownFamilyKickers = <String, String>{
    'gemini': 'GEMINI',
    'claude': 'CLAUDE',
    'orchestrator': 'ORCH',
    'orch': 'ORCH',
    'gpt': 'GPT',
    'openai': 'OPENAI',
    'deepseek': 'DEEPSEEK',
    'qwen': 'QWEN',
    'llama': 'LLAMA',
    'grok': 'GROK',
    'mistral': 'MISTRAL',
    'kimi': 'KIMI',
    'glm': 'GLM',
  };

  /// Formats a model option name into a 2-row micro-kicker + crisp short name
  /// so siblings like `Orchestrator (Neon)` vs `Orchestrator (Carbon)` never
  /// truncate identically.
  static SkyFissionShardLabel formatShardLabel(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const SkyFissionShardLabel(title: '');

    // Pattern 1: `Family (Variant)` (e.g. `Orchestrator (Neon)` -> `ORCH` / `Neon`).
    final parenIdx = trimmed.indexOf('(');
    if (parenIdx > 0 && trimmed.endsWith(')')) {
      final prefix = trimmed.substring(0, parenIdx).trim();
      final inside = trimmed.substring(parenIdx + 1, trimmed.length - 1).trim();
      if (inside.isNotEmpty && !prefix.contains(' ')) {
        final kicker =
            _kKnownFamilyKickers[prefix.toLowerCase()] ?? prefix.toUpperCase();
        return SkyFissionShardLabel(kicker: kicker, title: inside);
      }
    }

    // Pattern 2: Known leading family token separated by space or hyphen
    // (e.g. `Gemini 4 Pro` -> `GEMINI` / `4 Pro`, `Claude Opus 5.5` -> `CLAUDE` / `Opus 5.5`).
    final sepIdx = trimmed.indexOf(RegExp(r'[\s\-/]'));
    if (sepIdx > 0 && sepIdx < trimmed.length - 1) {
      final head = trimmed.substring(0, sepIdx).trim();
      final rest = trimmed.substring(sepIdx + 1).trim();
      final mapped = _kKnownFamilyKickers[head.toLowerCase()];
      if (mapped != null && rest.isNotEmpty) {
        return SkyFissionShardLabel(kicker: mapped, title: rest);
      }
    }

    return SkyFissionShardLabel(title: trimmed);
  }

  /// Resolves the progressive-disclosure slot list for [options].
  ///
  /// When `options.length <= progressiveThreshold` (default `4`), cleaves
  /// directly. When `options.length > progressiveThreshold` and [!showAll],
  /// cleaves into a crisp `2×2` grid containing the current selection + top
  /// primary models (3 total) + a `MORE (+N)` toggle shard.
  static List<SkyFissionSlot> resolveSlots({
    required List<String> options,
    required String selected,
    required bool showAll,
    int? progressiveThreshold = SkyIslandTokens.fissionProgressiveThreshold,
  }) {
    final shouldCollapse =
        progressiveThreshold != null &&
        progressiveThreshold >= 2 &&
        options.length > progressiveThreshold;
    if (!shouldCollapse) {
      return options
          .map(
            (opt) => SkyFissionSlot.option(
              option: opt,
              label: formatShardLabel(opt),
              isSelected: opt == selected,
            ),
          )
          .toList(growable: false);
    }

    if (showAll) {
      return <SkyFissionSlot>[
        for (final opt in options)
          SkyFissionSlot.option(
            option: opt,
            label: formatShardLabel(opt),
            isSelected: opt == selected,
          ),
        const SkyFissionSlot.less(),
      ];
    }

    final visibleModelCount = progressiveThreshold - 1;
    final selectedIdx = options.indexOf(selected);
    final chosen = <String>[];
    if (selectedIdx >= 0) {
      chosen.add(options[selectedIdx]);
    }
    for (final opt in options) {
      if (chosen.length >= visibleModelCount) break;
      if (!chosen.contains(opt)) {
        chosen.add(opt);
      }
    }
    final hiddenCount = options.length - chosen.length;
    return <SkyFissionSlot>[
      for (final opt in chosen)
        SkyFissionSlot.option(
          option: opt,
          label: formatShardLabel(opt),
          isSelected: opt == selected,
        ),
      SkyFissionSlot.more(hiddenCount),
    ];
  }

  static List<int> computeRowCounts(
    int count, {
    required double availableWidth,
  }) {
    if (count <= 1) return <int>[math.max(1, count)];
    // Prefer balanced 2×2 grid for 4 shards so double-line labels never cramp.
    if (count == 4) return const <int>[2, 2];
    final maxPerRow = availableWidth >= SkyIslandTokens.fissionWideBreakpoint
        ? SkyIslandTokens.fissionMaxPerRowWide
        : SkyIslandTokens.fissionMaxPerRowNarrow;
    if (count <= maxPerRow) return <int>[count];
    final rows = (count / maxPerRow).ceil();
    final base = count ~/ rows;
    final rem = count % rows;
    return List<int>.generate(
      rows,
      (r) => base + (r < rem ? 1 : 0),
      growable: false,
    );
  }

  static List<Offset> _crystalLine(Offset a, Offset b, {required int seed}) {
    final delta = b - a;
    final len = delta.distance;
    if (len < SkyIslandTokens.spaceXs) return <Offset>[a, b];
    final perp = Offset(-delta.dy / len, delta.dx / len);
    const segments = 4;
    final pts = <Offset>[a];
    for (var i = 1; i < segments; i++) {
      final frac = i / segments;
      final base = Offset.lerp(a, b, frac)!;
      final phase =
          math.sin(seed * 1.91 + i * 2.37) * math.cos(seed * 0.73 + i);
      final envelope = math.sin(frac * math.pi);
      final amp = math.min(3.6, len * 0.085) * envelope;
      pts.add(base + perp * (phase * amp));
    }
    pts.add(b);
    return pts;
  }

  static SkyFissionLayout solveLayout({
    required int count,
    required double availableWidth,
  }) {
    final n = math.max(SkyIslandTokens.fissionMinOptions, count);
    final safeWidth = math.max(_kShardMinWidth, availableWidth);
    final rowCounts = computeRowCounts(n, availableWidth: safeWidth);
    final rows = rowCounts.length;
    final expandedHeight =
        rows * _kShardHeight + (rows - 1) * _kGridGap + SkyIslandTokens.spaceXxs;

    final motherW = math.min(safeWidth, _kMotherMaxWidth);
    final motherLeft = (safeWidth - motherW) * 0.5;
    final motherRect = Rect.fromLTWH(
      motherLeft,
      SkyIslandTokens.spaceXxs * 0.5,
      motherW,
      SkyIslandTokens.heroCollapsedHeight - SkyIslandTokens.spaceXxs,
    );

    final shards = <SkyFissionShardSpec>[];
    final seams = <SkyCrystalSeam>[];
    final tethers = <SkyShardTether>[];
    final rowStartIdx = <int>[];

    for (var r = 1; r < rows; r++) {
      final y = motherRect.top + motherRect.height * (r / rows);
      seams.add(
        SkyCrystalSeam(
          points: _crystalLine(
            Offset(motherRect.left + SkyIslandTokens.spaceXxs, y),
            Offset(motherRect.right - SkyIslandTokens.spaceXxs, y),
            seed: r * 31 + n,
          ),
        ),
      );
    }

    var cursor = 0;
    for (var r = 0; r < rows; r++) {
      rowStartIdx.add(cursor);
      final cols = rowCounts[r];
      final maxCellForRow = (safeWidth - _kGridGap * (cols - 1)) / cols;
      final cellW = maxCellForRow
          .clamp(math.min(_kShardMinWidth, maxCellForRow), _kShardMaxWidth)
          .toDouble();
      final rowTotalW = cols * cellW + (cols - 1) * _kGridGap;
      final rowStartX = (safeWidth - rowTotalW) * 0.5;
      final targetY =
          SkyIslandTokens.spaceXxs * 0.5 + r * (_kShardHeight + _kGridGap);

      final originRowTop = motherRect.top + (r / rows) * motherRect.height;
      final originRowH = motherRect.height / rows;
      final originColW = motherRect.width / cols;

      for (var c = 1; c < cols; c++) {
        final seamX = motherRect.left + c * originColW;
        seams.add(
          SkyCrystalSeam(
            points: _crystalLine(
              Offset(seamX, originRowTop + 2.0),
              Offset(seamX, originRowTop + originRowH - 2.0),
              seed: r * 17 + c * 43 + n,
            ),
          ),
        );
      }

      for (var c = 0; c < cols; c++) {
        final originRect = Rect.fromLTWH(
          motherRect.left + c * originColW,
          originRowTop,
          originColW,
          originRowH,
        );
        final targetRect = Rect.fromLTWH(
          rowStartX + c * (cellW + _kGridGap),
          targetY,
          cellW,
          _kShardHeight,
        );
        final rawRecoil = targetRect.center - motherRect.center;
        final recoilDist = rawRecoil.distance;
        final recoilAxis = recoilDist > 1e-3
            ? rawRecoil / recoilDist
            : Offset.zero;

        shards.add(
          SkyFissionShardSpec(
            index: cursor,
            originRect: originRect,
            targetRect: targetRect,
            recoilAxis: recoilAxis,
            cleavedLeft: c > 0,
            cleavedRight: c < cols - 1,
            cleavedTop: r > 0,
            cleavedBottom: r < rows - 1,
          ),
        );
        if (c > 0) {
          tethers.add(SkyShardTether(a: cursor - 1, b: cursor));
        }
        cursor += 1;
      }
    }

    for (var r = 1; r < rows; r++) {
      final prevStart = rowStartIdx[r - 1];
      final prevCols = rowCounts[r - 1];
      final curStart = rowStartIdx[r];
      final curCols = rowCounts[r];
      for (var c = 0; c < curCols; c++) {
        final mappedPrev = ((c + 0.5) / curCols * prevCols)
            .floor()
            .clamp(0, prevCols - 1);
        tethers.add(SkyShardTether(a: prevStart + mappedPrev, b: curStart + c));
      }
    }

    return SkyFissionLayout(
      rowCounts: rowCounts,
      motherRect: motherRect,
      shards: shards,
      seams: seams,
      tethers: tethers,
      expandedHeight: expandedHeight,
    );
  }

  static SkyFissionShardPose evaluateShard({
    required SkyFissionShardSpec spec,
    required SkyFissionLayout layout,
    required double t,
    required bool reFusing,
    required int nucleusIndex,
    required int? hoveredIndex,
    required int selectedIndex,
  }) {
    final k = t.clamp(0.0, 1.0);
    final isNucleus = spec.index == nucleusIndex;
    final isHovered = hoveredIndex == spec.index;
    final isSelected = selectedIndex == spec.index;

    if (!reFusing) {
      final burstT = ((k - cleavageSplitT) / (1.0 - cleavageSplitT))
          .clamp(0.0, 1.0);
      final eased = Curves.easeOutBack.transform(burstT).clamp(0.0, 1.06);
      final rect = Rect.lerp(spec.originRect, spec.targetRect, eased)!;
      final arcLift =
          -math.sin(burstT * math.pi) * (4.2 + spec.recoilAxis.dx.abs() * 3.0);
      final liftedRect = rect.shift(Offset(0.0, arcLift));

      final recoilEnv = math.sin(burstT * math.pi);
      final tiltY = spec.recoilAxis.dx * 0.16 * recoilEnv;
      final tiltX = -spec.recoilAxis.dy * 0.10 * recoilEnv;
      final bankZ = spec.recoilAxis.dx * 0.04 * recoilEnv;

      final focusScale = isHovered
          ? 1.06
          : isSelected
              ? 1.02
              : (hoveredIndex != null ? 0.94 : 0.97);
      final scale = lerpDouble(0.84, focusScale, burstT)!;
      final hoverTiltY = isHovered ? spec.recoilAxis.dx * -0.06 : 0.0;
      final cleaveGlow =
          (1.0 - burstT * 1.15).clamp(0.0, 1.0) * (burstT > 0.01 ? 1.0 : 0.0);
      final restAlpha = hoveredIndex != null && !isHovered
          ? SkyIslandTokens.alphaSecondaryLabel
          : 1.0;

      return SkyFissionShardPose(
        rect: liftedRect,
        scaleX: scale,
        scaleY: scale,
        tiltX: tiltX,
        tiltY: tiltY + hoverTiltY,
        bankZ: bankZ,
        opacity: (burstT * 4.0).clamp(0.0, 1.0) * restAlpha,
        cleaveGlow: cleaveGlow,
        isNucleus: false,
      );
    }

    final collapseP = (1.0 - k).clamp(0.0, 1.0);
    final nucleusSpec =
        layout.shards[nucleusIndex.clamp(0, layout.shards.length - 1)];

    if (isNucleus) {
      final glideT = Curves.easeInOutCubic.transform(collapseP);
      final rect = Rect.lerp(spec.targetRect, layout.motherRect, glideT)!;
      final pulse = math.sin(collapseP * math.pi) * 0.07;
      return SkyFissionShardPose(
        rect: rect,
        scaleX: 1.0 + pulse,
        scaleY: 1.0 + pulse * 0.65,
        tiltX: 0.0,
        tiltY: 0.0,
        bankZ: 0.0,
        opacity: 1.0,
        cleaveGlow: math.sin(collapseP * math.pi) * 0.85,
        isNucleus: true,
      );
    }

    final pullT = Curves.easeInCubic.transform(
      (collapseP * 1.22).clamp(0.0, 1.0),
    );
    final nucleusCurrentCenter = Offset.lerp(
      nucleusSpec.targetRect.center,
      layout.motherRect.center,
      Curves.easeInOutCubic.transform(collapseP),
    )!;
    final toNucleus = nucleusCurrentCenter - spec.targetRect.center;
    final dist = toNucleus.distance;
    final dir = dist > 1e-3 ? toNucleus / dist : Offset.zero;
    final perp = Offset(-dir.dy, dir.dx);
    final orbitSign = spec.index.isEven ? 1.0 : -1.0;
    final curveOffset = perp * (math.sin(pullT * math.pi) * 9.0 * orbitSign);
    final curCenter =
        Offset.lerp(spec.targetRect.center, nucleusCurrentCenter, pullT)! +
        curveOffset;
    final curW = lerpDouble(spec.targetRect.width, 28.0, pullT)!;
    final curH = lerpDouble(spec.targetRect.height, 18.0, pullT)!;

    final tidal = math.sin(pullT * math.pi);
    final isMostlyHoriz = dir.dx.abs() >= dir.dy.abs();
    final scaleX = isMostlyHoriz ? (1.0 + tidal * 0.16) : (1.0 - tidal * 0.12);
    final scaleY = isMostlyHoriz ? (1.0 - tidal * 0.12) : (1.0 + tidal * 0.16);

    return SkyFissionShardPose(
      rect: Rect.fromCenter(center: curCenter, width: curW, height: curH),
      scaleX: scaleX,
      scaleY: scaleY,
      tiltX: dir.dy * 0.18 * tidal,
      tiltY: dir.dx * 0.18 * tidal,
      bankZ: math.atan2(dir.dy, dir.dx) * 0.06 * tidal,
      opacity: (1.0 - pullT * 1.15).clamp(0.0, 1.0),
      cleaveGlow: tidal * 0.65,
      isNucleus: false,
    );
  }
}
