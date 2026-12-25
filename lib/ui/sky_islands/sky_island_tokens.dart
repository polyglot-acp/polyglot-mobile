import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../widgets/polyglot_surface_theme.dart';

/// Four spatial altitude tiers for the Sky Islands design system (ADR 0014).
///
/// - [canvas] (`0`): Primary chat timeline canvas; recedes gently
///   (`scale 1.0 -> 0.985`) when higher-altitude layers open.
/// - [anchoredChrome] (`1`): Resting floating islands (top crown hub,
///   resting settings islands, collapsed 1D anchors, docked Singularity orb).
/// - [ephemeralFocus] (`2`): Active/priority surfaces (engaged islands, open
///   borderless `SETTINGS` constellation, interrupting Approval/Question cards).
/// - [orbital] (`3`): Unclipped mid-flight overlays (detached tear-off cards,
///   active thumb-arc rails, orbital Singularity interactions).
enum SkyIslandAltitude {
  canvas(0),
  anchoredChrome(1),
  ephemeralFocus(2),
  orbital(3);

  const SkyIslandAltitude(this.level);

  /// Numeric altitude level (`0..3`).
  final int level;
}

/// Three canonical size classes replacing ad-hoc per-card flex ratios
/// (ADR 0014).
enum SkyIslandSizeClass {
  /// Full-width centered primary entity (top crown hub, expandable `MODEL`
  /// fission hub).
  hero,

  /// Fixed ergonomic `62dp` single-thumb control block (`BYPASS`, `EFFORT`,
  /// `COMPACT`, `DELETE`).
  standard,

  /// Borderless ambient text action floating in open sky below a cluster.
  openSkyBuoy,
}

/// Immutable elevation shadow parameters for a [SkyIslandAltitude] and
/// [Brightness].
@immutable
final class SkyIslandElevationSpec {
  const SkyIslandElevationSpec({
    required this.farOffsetY,
    required this.farBlur,
    required this.farSpread,
    required this.farAlpha,
    required this.nearOffsetY,
    required this.nearBlur,
    required this.nearAlpha,
  });

  final double farOffsetY;
  final double farBlur;
  final double farSpread;
  final double farAlpha;
  final double nearOffsetY;
  final double nearBlur;
  final double nearAlpha;
}

/// Light- and dark-theme-aware material palette for Sky Islands surfaces.
@immutable
final class SkyIslandPalette {
  const SkyIslandPalette({
    required this.brightness,
    required this.surfaceBase,
    required this.surfaceRecessed,
    required this.surfaceBackFace,
    required this.surfaceRoom,
    required this.surfaceStudio,
    required this.surfaceSettings,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.hairline,
    required this.roomAccent,
    required this.studioAccent,
    required this.settingsAccent,
    required this.confirmAccent,
    required this.dangerAccent,
    required this.crestHighlight,
    required this.shadowColor,
    required this.scrimColor,
  });

  /// Smoked-obsidian darkroom palette for dark mode.
  static const SkyIslandPalette dark = SkyIslandPalette(
    brightness: Brightness.dark,
    surfaceBase: Color(0xFF151412),
    surfaceRecessed: Color(0xFF07090D),
    surfaceBackFace: Color(0xFF0A0D12),
    surfaceRoom: Color(0xFF1A1510),
    surfaceStudio: Color(0xFF0E1523),
    surfaceSettings: Color(0xFF12161D),
    inkPrimary: Color(0xFFE4DFD7),
    inkSecondary: Color(0xFF9E988F),
    inkMuted: Color(0xFF6E6961),
    hairline: Color(0x24E4DFD7),
    roomAccent: Color(0xFFF0C674),
    studioAccent: Color(0xFF78B2FF),
    settingsAccent: Color(0xFF9AD6E8),
    confirmAccent: Color(0xFF8EA6D8),
    dangerAccent: Color(0xFFE06464),
    crestHighlight: Color(0xFFFFFFFF),
    shadowColor: Color(0xFF000000),
    scrimColor: Color(0xFF000000),
  );

  /// Warm mineral frosted palette for light mode with crisp ink contrast.
  static const SkyIslandPalette light = SkyIslandPalette(
    brightness: Brightness.light,
    surfaceBase: Color(0xFFFBF9F5),
    surfaceRecessed: Color(0xFFEBE4D8),
    surfaceBackFace: Color(0xFFE6DFD2),
    surfaceRoom: Color(0xFFF8F3EA),
    surfaceStudio: Color(0xFFEFF4FB),
    surfaceSettings: Color(0xFFF2F5F8),
    inkPrimary: Color(0xFF231F1B),
    inkSecondary: Color(0xFF5C554C),
    inkMuted: Color(0xFF7A7268),
    hairline: Color(0x24231F1B),
    roomAccent: Color(0xFF9C6F3F),
    studioAccent: Color(0xFF2F63B8),
    settingsAccent: Color(0xFF3E6F88),
    confirmAccent: Color(0xFF3E6A9A),
    dangerAccent: Color(0xFFC23B3B),
    crestHighlight: Color(0xFFFFFFFF),
    shadowColor: Color(0xFF1A1612),
    scrimColor: Color(0xFF1A1612),
  );

  /// Resolves the palette from [context], harmonizing with
  /// [PolyglotSurfaceTheme] when present in the active theme.
  static SkyIslandPalette of(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final base = brightness == Brightness.light ? light : dark;
    final surfaceTheme = context.maybeSurfaceTheme;
    if (surfaceTheme == null) return base;
    return SkyIslandPalette(
      brightness: brightness,
      surfaceBase: surfaceTheme.cardSurface,
      surfaceRecessed: surfaceTheme.slipSurface,
      surfaceBackFace: base.surfaceBackFace,
      surfaceRoom: base.surfaceRoom,
      surfaceStudio: base.surfaceStudio,
      surfaceSettings: base.surfaceSettings,
      inkPrimary: surfaceTheme.inkPrimary,
      inkSecondary: surfaceTheme.inkSecondary,
      inkMuted: surfaceTheme.inkMuted,
      hairline: surfaceTheme.hairlineBorder,
      roomAccent: base.roomAccent,
      studioAccent: base.studioAccent,
      settingsAccent: base.settingsAccent,
      confirmAccent: surfaceTheme.accentSecondary,
      dangerAccent: base.dangerAccent,
      crestHighlight: base.crestHighlight,
      shadowColor: base.shadowColor,
      scrimColor: base.scrimColor,
    );
  }

  final Brightness brightness;
  final Color surfaceBase;
  final Color surfaceRecessed;
  final Color surfaceBackFace;
  final Color surfaceRoom;
  final Color surfaceStudio;
  final Color surfaceSettings;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color hairline;
  final Color roomAccent;
  final Color studioAccent;
  final Color settingsAccent;
  final Color confirmAccent;
  final Color dangerAccent;
  final Color crestHighlight;
  final Color shadowColor;
  final Color scrimColor;

  bool get isDark => brightness == Brightness.dark;
}

/// Closed Visual, Geometry, Typography & Motion Token contract for Sky Islands
/// (ADR 0014 / TD-009).
///
/// All widgets under `lib/ui/sky_islands/` MUST consume tokens from this file
/// rather than embedding raw spring, radius, alpha, or color magic literals.
abstract final class SkyIslandTokens {
  // ---------------------------------------------------------------------------
  // 1. Canonical Size Classes & Spacing Rhythm
  // ---------------------------------------------------------------------------

  static const double spaceXxs = 4.0;
  static const double spaceXs = 6.0;
  static const double spaceSm = 8.0;
  static const double spaceMd = 12.0;
  static const double spaceLg = 16.0;
  static const double spaceXl = 20.0;

  /// Horizontal air-sea gutter between paired Standard Islands.
  static const double islandGutter = 12.0;

  /// Vertical breathing rhythm between rows in a borderless constellation.
  static const double clusterVerticalGap = 14.0;

  /// Horizontal inset applied to centered Hero islands inside a constellation.
  static const double heroHorizontalInset = 8.0;

  /// Fixed ergonomic height of a [SkyIslandSizeClass.standard] single-thumb
  /// control block (`62dp`).
  static const double standardHeight = 62.0;

  /// Resting collapsed height of a [SkyIslandSizeClass.hero] fission hub.
  static const double heroCollapsedHeight = 48.0;

  /// Resting top crown island width and height.
  static const double crownRestWidth = 152.0;
  static const double crownRestHeight = 34.0;
  static const double crownExpandedWidth = 224.0;

  /// Minimum touch height for an [SkyIslandSizeClass.openSkyBuoy] trigger.
  static const double buoyMinTouchHeight = 36.0;

  /// Standard internal padding for [SkyIslandSizeClass.standard] tiles.
  static const EdgeInsets standardPadding = EdgeInsets.fromLTRB(
    12.0,
    9.0,
    12.0,
    9.0,
  );

  /// Standard internal padding for [SkyIslandSizeClass.hero] hubs.
  static const EdgeInsets heroPadding = EdgeInsets.symmetric(horizontal: 14.0);

  /// Standard internal padding for [SkyIslandSizeClass.openSkyBuoy] actions.
  static const EdgeInsets buoyPadding = EdgeInsets.symmetric(
    horizontal: 10.0,
    vertical: 8.0,
  );

  /// Android gesture-navigation horizontal edge exclusion margin (`>= 24dp`,
  /// ADR 0014 Section 6.1).
  static const double androidEdgeExclusionMargin = 24.0;

  // ---------------------------------------------------------------------------
  // 2. Nested Corner Radius Formula (`R_outer = R_inner + padding`)
  // ---------------------------------------------------------------------------

  static const double minInnerRadius = 4.0;
  static const double radiusShardCleaved = 6.0;
  static const double radiusShardOuter = 13.0;
  static const double radiusStudioRest = 6.0;
  static const double radiusSettingsPreview = 12.0;
  static const double radiusPocket = 14.0;
  static const double radiusStandard = 15.0;
  static const double radiusHero = 16.0;
  static const double radiusRoomRest = 16.0;
  static const double radiusRoomMorph = 19.0;
  static const double radiusMicroDot = 1.5;

  /// Canonical nested corner radius formula: `R_outer = R_inner + padding`.
  static double outerRadius(double innerRadius, double padding) =>
      (innerRadius + padding).clamp(minInnerRadius, 64.0);

  /// Inverse nested corner radius formula: `R_inner = max(min, R_outer - padding)`.
  static double innerRadius(double outerRadius, double padding) =>
      (outerRadius - padding).clamp(minInnerRadius, outerRadius);

  // ---------------------------------------------------------------------------
  // 3. Closed Typography Scale Steps
  // ---------------------------------------------------------------------------

  static const double textMicro = 8.6;
  static const double textCaption = 9.6;
  static const double textLabel = 10.5;
  static const double textBody = 11.4;
  static const double textEmphasis = 12.0;

  static const double letterSpacingTight = 0.4;
  static const double letterSpacingKicker = 0.8;
  static const double letterSpacingArmed = 1.2;

  static const double iconSizeSm = 12.5;
  static const double iconSizeMd = 14.0;
  static const double iconSizeLg = 16.0;

  static const double statusDotSm = 4.5;
  static const double statusDotMd = 6.0;
  static const double buoySeparatorSize = 2.5;

  static TextStyle monoStyle(
    Color color, {
    required double size,
    FontWeight weight = FontWeight.w500,
    double? letterSpacing,
    bool suppressDecoration = false,
    List<Shadow>? shadows,
  }) {
    final base = PolyglotTypography.mono(color, size: size, weight: weight);
    return base.copyWith(
      letterSpacing: letterSpacing,
      decoration: suppressDecoration ? TextDecoration.none : null,
      shadows: shadows,
    );
  }

  // ---------------------------------------------------------------------------
  // 4. Closed Surface, Bevel & Hairline Alpha Table
  // ---------------------------------------------------------------------------

  static const double surfaceOpacityResting = 0.89;
  static const double surfaceOpacityHero = 0.90;
  static const double surfaceOpacityElevated = 0.92;
  static const double surfaceOpacityBottomBoost = 0.05;

  static const double bevelCrestWidth = 0.85;
  static const double rimWidthSubtle = 0.85;
  static const double rimWidthDefault = 0.92;
  static const double rimWidthActive = 1.12;
  static const double rimWidthArmed = 1.25;
  static const double undersideLipHeight = 2.6;
  static const double undersideLipMinCardHeight = 26.0;

  static const double rimStrengthSubtle = 0.24;
  static const double rimStrengthResting = 0.34;
  static const double rimStrengthHero = 0.46;
  static const double rimStrengthActive = 0.72;
  static const double rimStrengthArmed = 0.92;

  static const double skylightTintSubtle = 0.14;
  static const double skylightTintDefault = 0.24;
  static const double skylightTintHero = 0.32;
  static const double skylightTintActive = 0.42;

  static const double glowStrengthOff = 0.0;
  static const double glowStrengthSubtle = 0.22;
  static const double glowStrengthActive = 0.45;
  static const double glowStrengthArmed = 0.80;

  static const double alphaZero = 0.0;
  static const double alphaHairlineSubtle = 0.14;
  static const double alphaHairlineDefault = 0.28;
  static const double alphaHairlineStrong = 0.48;
  static const double alphaCrestMin = 0.16;
  static const double alphaCrestMax = 0.54;
  static const double alphaRimTopMin = 0.20;
  static const double alphaRimTopMax = 0.82;
  static const double alphaRimMidMin = 0.10;
  static const double alphaRimMidMax = 0.52;
  static const double alphaRimBottomDark = 0.52;
  static const double alphaRimBottomLight = 0.16;
  static const double alphaUndersideLipDark = 0.42;
  static const double alphaUndersideLipLight = 0.12;
  static const double alphaGlowCap = 0.24;
  static const double alphaPocketFill = 0.72;
  static const double alphaBackdropDim = 0.07;
  static const double alphaRecededIsland = 0.62;
  static const double alphaRecededBuoy = 0.35;
  static const double alphaDimmedLabel = 0.42;
  static const double alphaSecondaryLabel = 0.72;
  static const double alphaActiveLabel = 0.92;
  static const double alphaHaloShadow = 0.45;
  static const double alphaTetherRest = 0.32;
  static const double alphaTetherPeak = 0.86;
  static const double alphaShutterMin = 0.08;
  static const double alphaShutterMax = 0.24;
  static const double alphaSeamPeak = 0.85;
  static const double alphaFull = 1.0;

  static const double strokeHairline = 0.85;
  static const double strokeStandard = 1.0;
  static const double strokeActive = 1.4;
  static const double strokeHalo = 3.5;

  /// Elevation specs for the 4 [SkyIslandAltitude] tiers, tuned for both
  /// darkroom obsidian and warm lightroom clarity.
  static SkyIslandElevationSpec elevationFor(
    SkyIslandAltitude altitude, {
    Brightness brightness = Brightness.dark,
  }) {
    final lightScale = brightness == Brightness.light ? 0.32 : 1.0;
    return switch (altitude) {
      SkyIslandAltitude.canvas => SkyIslandElevationSpec(
        farOffsetY: 0.0,
        farBlur: 0.0,
        farSpread: 0.0,
        farAlpha: 0.0,
        nearOffsetY: 0.0,
        nearBlur: 0.0,
        nearAlpha: 0.0,
      ),
      SkyIslandAltitude.anchoredChrome => SkyIslandElevationSpec(
        farOffsetY: 14.0,
        farBlur: 24.0,
        farSpread: -4.0,
        farAlpha: 0.48 * lightScale,
        nearOffsetY: 4.0,
        nearBlur: 8.0,
        nearAlpha: 0.26 * lightScale,
      ),
      SkyIslandAltitude.ephemeralFocus => SkyIslandElevationSpec(
        farOffsetY: 18.0,
        farBlur: 32.0,
        farSpread: -4.0,
        farAlpha: 0.56 * lightScale,
        nearOffsetY: 5.0,
        nearBlur: 10.0,
        nearAlpha: 0.30 * lightScale,
      ),
      SkyIslandAltitude.orbital => SkyIslandElevationSpec(
        farOffsetY: 22.0,
        farBlur: 38.0,
        farSpread: -4.0,
        farAlpha: 0.62 * lightScale,
        nearOffsetY: 6.0,
        nearBlur: 12.0,
        nearAlpha: 0.34 * lightScale,
      ),
    };
  }

  /// Resolves glow halo blur radius from normalized [glowStrength] (`0..1`).
  static double glowBlurRadius(double glowStrength) =>
      lerpDouble(12.0, 22.0, glowStrength.clamp(0.0, 1.0))!;

  // ---------------------------------------------------------------------------
  // 5. Three Canonical Spring Presets & Closed Motion Durations
  // ---------------------------------------------------------------------------

  /// Preset 1: Crisp mechanical detent lock (top arc dial, thumb-arc effort
  /// lever settle).
  static const SpringDescription springTautDetent = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 40.0,
  );

  /// Preset 2: Buoyant spatial settle (borderless constellation bloom, 4-way
  /// 3D flip coin, sibling recoil).
  static const SpringDescription springBuoyantSettle = SpringDescription(
    mass: 1.0,
    stiffness: 460.0,
    damping: 34.0,
  );

  /// Preset 3: Elastic hydraulic rebound (inward hydraulic press & outward
  /// tear-off spring-back).
  static const SpringDescription springHydraulicPress = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 32.0,
  );

  static const Tolerance unitTolerance = Tolerance(
    distance: 0.004,
    velocity: 0.02,
  );
  static const Tolerance angleTolerance = Tolerance(
    distance: 0.006,
    velocity: 0.02,
  );
  static const Tolerance pixelTolerance = Tolerance(
    distance: 0.25,
    velocity: 0.5,
  );

  /// Exact `560ms` inward hydraulic press hold threshold (ADR 0014 / TD-009).
  static const Duration hydraulicHoldDuration = Duration(milliseconds: 560);
  static const Duration hydraulicReverseDuration = Duration(milliseconds: 200);
  static const Duration hydraulicBurstDuration = Duration(milliseconds: 360);

  static const Duration fissionExpandDuration = Duration(milliseconds: 400);
  static const Duration fissionFuseDuration = Duration(milliseconds: 340);

  static const Duration tearOffReboundDuration = Duration(milliseconds: 240);
  static const Duration tearOffImplodeDuration = Duration(milliseconds: 240);

  static const Duration coFieldDuration = Duration(milliseconds: 190);
  static const Duration chromeMorphDuration = Duration(milliseconds: 200);
  static const Duration feedbackDisplayDuration = Duration(milliseconds: 1400);
  static const Duration hintDisplayDuration = Duration(milliseconds: 900);
  static const Duration doubleBeatHapticDelay = Duration(milliseconds: 75);

  // ---------------------------------------------------------------------------
  // 6. Closed Spatial Physics & Gesture Threshold Constants
  // ---------------------------------------------------------------------------

  /// Canvas Altitude-0 recession scale when an Altitude-2 overlay opens.
  static const double canvasRecedeScale = 0.985;

  /// Sibling island Co-Field recoil parameters.
  static const double coFieldRecedeScale = 0.965;
  static const double coFieldRecoilShiftPx = 3.5;

  // Top Adaptive Vector Arc Dial (Two-Stage Detent)
  static const double arcEngageDragThreshold = 6.0;
  static const double arcVectorLockThreshold = 16.0;
  static const double arcVectorSettleMaxDist = 18.0;
  static const double arcStage1CamStrength = 0.105;
  static const double arcStage2CamStrength = 0.165;
  static const double arcStage2ResistanceMultiplier = 1.85;
  static const double arcStage2FlickSpeedCapPxPerSec = 880.0;
  static const double arcStage1CommitU = 0.50;
  static const double arcStage1ReleaseU = 0.42;
  static const double arcStage2CommitU = 1.68;
  static const double arcStage2CommitFromZeroU = 1.70;
  static const double arcStage2ReleaseU = 1.54;
  static const double arcStepMin = 48.0;
  static const double arcStepMax = 60.0;
  static const double arcOverlayHeight = 196.0;
  static const double arcPerspective = 0.0018;
  static const double arcMaxTiltRad = 0.16;
  static const double arcMaxBankRad = 0.068;
  static const double arcStudioMorphWidth = 162.0;
  static const double arcStudioMorphHeight = 36.0;
  static const double arcRoomMorphWidth = 158.0;
  static const double arcRoomMorphHeight = 38.0;
  static const double arcSettingsPreviewWidth = 216.0;
  static const double arcSettingsPreviewHeight = 68.0;

  // Parametric N-Shard Crystal Fission
  static const int fissionMinOptions = 2;
  static const int fissionMaxPerRowWide = 3;
  static const int fissionMaxPerRowNarrow = 2;
  static const double fissionWideBreakpoint = 300.0;
  static const double fissionMotherMaxWidth = 196.0;
  static const double fissionShardHeight = 42.0;
  static const double fissionShardMinWidth = 74.0;
  static const double fissionShardMaxWidth = 118.0;
  static const double fissionGridGap = 8.0;
  static const double fissionCleavageSplitT = 0.22;
  static const double fissionHoverInflate = 8.0;
  static const double fissionPerspective = 0.0020;

  // Omnidirectional Thumb-Arc Mechanical Effort Lever
  static const double leverLockDistPx = 10.0;
  static const double leverMinStepPx = 38.0;
  static const double leverPreferredStepPx = 46.0;
  static const double leverMaxSagittaPx = 15.0;
  static const double leverSafeMarginX = 34.0;
  static const double leverSafeMarginTop = 54.0;
  static const double leverSafeMarginBottom = 50.0;
  static const double leverCamWeight = 0.14;
  static const double leverPerspective = 0.0020;

  // 4-Way 180-Degree 3D Flip Tile
  static const double flipAxisLockPx = 6.0;
  static const double flipHorizSpanPx = 86.0;
  static const double flipVertSpanPx = 70.0;
  static const double flipCommitVelocityPxPerSec = 220.0;
  static const double flipPerspective = 0.0022;

  // 560ms Hydraulic Press
  static const double hydraulicMaxDriftPx = 24.0;
  static const double hydraulicCompressScale = 0.93;
  static const double hydraulicSnapScale = 0.90;

  // Small-Control-Only Outward Tether Tear-Off (ADR 0014 Hard Safety Rule)
  static const double tearOffDetachSlopPx = 8.0;
  static const double tearOffSnapDistancePx = 96.0;
  static const double tearOffReattachDistancePx = 70.0;
  static const double tearOffAnchoredLag = 0.72;
  static const double tearOffSnappedFollow = 0.88;

  /// Hard upper bound enforcing that outward tear-off is ONLY ever bound to
  /// compact, intentionally targeted small controls (never large scrollable
  /// cards or branch bodies).
  static const double tearOffMaxControlHeight = 88.0;
  static const double tearOffMaxControlWidth = 220.0;

  /// Returns `true` when [globalPosition] lies inside the Android gesture-nav
  /// horizontal edge exclusion zone (`< 24dp` from either screen edge).
  static bool isInHorizontalEdgeExclusion(
    Offset globalPosition,
    Size viewportSize,
  ) {
    if (viewportSize.width <= androidEdgeExclusionMargin * 2.0) return false;
    return globalPosition.dx < androidEdgeExclusionMargin ||
        globalPosition.dx > viewportSize.width - androidEdgeExclusionMargin;
  }
}
