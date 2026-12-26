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
  });

  /// Smoked-obsidian darkroom palette for dark mode.
  static const SkyIslandPalette dark = SkyIslandPalette(
    brightness: Brightness.dark,
    surfaceBase: Color(0xFF151412),
    surfaceRecessed: Color(0xFF07090D),
    surfaceBackFace: Color(0xFF0A0D12),
    surfaceRoom: Color(0xFF1D1711),
    surfaceStudio: Color(0xFF0F1624),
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
  );

  /// Warm mineral frosted palette for light mode with crisp ink contrast.
  static const SkyIslandPalette light = SkyIslandPalette(
    brightness: Brightness.light,
    surfaceBase: Color(0xFFFBF9F5),
    surfaceRecessed: Color(0xFFEBE4D8),
    surfaceBackFace: Color(0xFFE6DFD2),
    surfaceRoom: Color(0xFFF9F2E4),
    surfaceStudio: Color(0xFFEBF1FA),
    surfaceSettings: Color(0xFFF2F5F8),
    inkPrimary: Color(0xFF231F1B),
    inkSecondary: Color(0xFF5C554C),
    inkMuted: Color(0xFF7A7268),
    hairline: Color(0x24231F1B),
    roomAccent: Color(0xFFB87D38),
    studioAccent: Color(0xFF2F63B8),
    settingsAccent: Color(0xFF3E6F88),
    confirmAccent: Color(0xFF3E6A9A),
    dangerAccent: Color(0xFFC23B3B),
    crestHighlight: Color(0xFFFFFFFF),
    shadowColor: Color(0xFF1A1612),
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

  bool get isDark => brightness == Brightness.dark;

  /// Whisper-subtle mode-tinted glass base (`~5%` cool mist tint in Studio vs
  /// `~6.5%` warm cream-amber tint in Room) preserving neutral light hairlines.
  Color frostedIslandBase({required bool isRoomMode}) {
    final tint = isRoomMode ? roomAccent : studioAccent;
    final blend = isRoomMode
        ? (isDark ? 0.07 : 0.065)
        : (isDark ? 0.06 : 0.05);
    return Color.lerp(surfaceBase, tint, blend) ?? surfaceBase;
  }
}

/// Closed Visual, Geometry, Typography & Motion Token contract for Sky Islands
/// (ADR 0014 / TD-009).
///
/// All widgets under `lib/ui/sky_islands/` MUST consume visual, spring, alpha,
/// radius, and duration tokens from this file rather than embedding raw design
/// literals.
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

  /// Resting top crown island dimensions & adaptive width bounds.
  static const double crownRestWidth = 152.0;
  static const double crownRestMinWidth = 120.0;
  static const double crownRestMaxWidth = 360.0;
  static const double crownHeaderHorizontalPadding = 12.0;
  static const double crownSideSlotExtent = 44.0;
  static const double crownTrailingDotSlotWidth = 20.0;
  static const double crownRestEdgeMargin = 28.0;
  static const double crownRestTrailingEdgeMargin = 32.0;
  static const double crownRestHeight = 34.0;
  static const double crownExpandedWidth = 224.0;

  /// Maximum resting crown width leaving generous symmetric edge breathing
  /// margins (`stageWidth - 56dp` at rest = `304dp` on a `360dp` phone;
  /// `stageWidth - 64dp` = `296dp` when the compact trailing status dot is
  /// visible), clamped to `[crownRestMinWidth, crownRestMaxWidth]`.
  static double adaptiveCrownRestWidth(
    double stageWidth, {
    bool hasTrailingSlot = false,
  }) {
    final margin = hasTrailingSlot
        ? crownRestTrailingEdgeMargin
        : crownRestEdgeMargin;
    final usable = stageWidth - margin * 2.0;
    return usable.clamp(crownRestMinWidth, crownRestMaxWidth);
  }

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
  static const double radiusStudioRest = 18.0;
  static const double radiusSettingsPreview = 18.0;
  static const double radiusPocket = 14.0;
  static const double radiusStandard = 15.0;
  static const double radiusHero = 16.0;
  static const double radiusRoomRest = 24.0;
  static const double radiusRoomMorph = 24.0;
  static const double radiusMicroDot = 1.5;

  /// Canonical nested corner radius formula: `R_outer = R_inner + padding`.
  static double outerRadius(double innerRadius, double padding) =>
      (innerRadius + padding).clamp(minInnerRadius, 64.0);

  /// Inverse nested corner radius formula: `R_inner = max(min, R_outer - padding)`.
  static double innerRadius(double outerRadius, double padding) =>
      (outerRadius - padding).clamp(minInnerRadius, outerRadius);

  // ---------------------------------------------------------------------------
  // 3. Closed Typography Scale Steps & Micro Geometry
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
  static const double detentDotRadius = 2.5;
  static const double detentMicroRadius = 1.5;
  static const double dividerThickness = 0.85;
  static const double dividerHeightSm = 10.5;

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
  // 4. Closed Surface, Bevel & 10-Step Semantic Opacity Scale
  // ---------------------------------------------------------------------------

  static const double surfaceOpacityResting = 0.89;
  static const double surfaceOpacityHero = 0.90;
  static const double surfaceOpacityElevated = 0.92;
  static const double surfaceOpacityBottomBoost = 0.05;

  /// Backdrop blur sigma applied strictly to the two static frosted chrome
  /// islands (Top Crown & Bottom Composer/Omnibar). Settings tiles and feed
  /// cards remain zero-blur (`0.0`) for 120Hz headroom.
  static const double frostedBlurSigmaChrome = 15.0;

  /// Airy liquid-frosted chrome opacities for the Top Crown & Bottom Lone
  /// Island: smoked obsidian (`0.60 -> 0.80`) in dark mode and airy mineral
  /// glass (`0.72 -> 0.84`) in light mode.
  static const double surfaceOpacityCrownDark = 0.60;
  static const double surfaceOpacityCrownLight = 0.72;
  static const double surfaceOpacityActiveDark = 0.80;
  static const double surfaceOpacityActiveLight = 0.84;

  /// Status-bar protection top scrim (`0 .. topInset + 14dp`) and bottom
  /// composer fade ceilings.
  static const double headerScrimAlphaTop = 0.98;
  static const double headerScrimAlphaMid = 0.82;
  static const double headerStatusBarScrimBleed = 14.0;
  static const double composerScrimAlphaMid = 0.38;
  static const double composerScrimAlphaBottom = 0.62;

  /// Resolves frosted chrome opacity for [brightness] and [active] state.
  static double translucentChromeOpacity(
    Brightness brightness, {
    required bool active,
  }) => brightness == Brightness.dark
      ? (active ? surfaceOpacityActiveDark : surfaceOpacityCrownDark)
      : (active ? surfaceOpacityActiveLight : surfaceOpacityCrownLight);

  /// Light-mode modern frosted glass hairline & top specular constants.
  static const double lightGlassHairlineWidth = 0.75;
  static const Color lightGlassHairlineColor = Color(0x14000000);
  static const double lightGlassTopSpecularAlpha = 0.72;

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

  // Closed 10-step semantic opacity scale (preserving dark/light low-alpha clarity).
  static const double alphaWhisper = 0.10;
  static const double alphaHairlineSubtle = 0.14;
  static const double alphaLightTint = 0.18;
  static const double alphaHairlineDefault = 0.26;
  static const double alphaTetherRest = 0.34;
  static const double alphaDimmedLabel = 0.44;
  static const double alphaHairlineStrong = 0.52;
  static const double alphaRecededIsland = 0.62;
  static const double alphaSecondaryLabel = 0.72;
  static const double alphaActiveLabel = 0.88;

  /// Altitude-2 `SETTINGS` scrim opacity & low-altitude buoy backing opacity.
  static const double settingsScrimAlphaDark = 0.62;
  static const double settingsScrimAlphaLight = 0.84;
  static const double buoyBackingAlphaDark = 0.72;
  static const double buoyBackingAlphaLight = 0.92;

  static const double strokeHairline = 0.85;
  static const double strokeStandard = 1.0;
  static const double strokeActive = 1.4;
  static const double strokeHalo = 3.5;

  /// Elevation specs for the 4 [SkyIslandAltitude] tiers, tuned for smoked
  /// obsidian dark mode and diffused neutral ambient shadows in light mode.
  static SkyIslandElevationSpec elevationFor(
    SkyIslandAltitude altitude, {
    Brightness brightness = Brightness.dark,
  }) {
    if (brightness == Brightness.light) {
      return switch (altitude) {
        SkyIslandAltitude.canvas => const SkyIslandElevationSpec(
          farOffsetY: 0.0,
          farBlur: 0.0,
          farSpread: 0.0,
          farAlpha: 0.0,
          nearOffsetY: 0.0,
          nearBlur: 0.0,
          nearAlpha: 0.0,
        ),
        SkyIslandAltitude.anchoredChrome => const SkyIslandElevationSpec(
          farOffsetY: 8.0,
          farBlur: 18.0,
          farSpread: 0.0,
          farAlpha: 0.06,
          nearOffsetY: 2.0,
          nearBlur: 6.0,
          nearAlpha: 0.03,
        ),
        SkyIslandAltitude.ephemeralFocus => const SkyIslandElevationSpec(
          farOffsetY: 10.0,
          farBlur: 22.0,
          farSpread: 0.0,
          farAlpha: 0.08,
          nearOffsetY: 3.0,
          nearBlur: 8.0,
          nearAlpha: 0.04,
        ),
        SkyIslandAltitude.orbital => const SkyIslandElevationSpec(
          farOffsetY: 14.0,
          farBlur: 26.0,
          farSpread: 0.0,
          farAlpha: 0.10,
          nearOffsetY: 4.0,
          nearBlur: 10.0,
          nearAlpha: 0.05,
        ),
      };
    }
    return switch (altitude) {
      SkyIslandAltitude.canvas => const SkyIslandElevationSpec(
        farOffsetY: 0.0,
        farBlur: 0.0,
        farSpread: 0.0,
        farAlpha: 0.0,
        nearOffsetY: 0.0,
        nearBlur: 0.0,
        nearAlpha: 0.0,
      ),
      SkyIslandAltitude.anchoredChrome => const SkyIslandElevationSpec(
        farOffsetY: 14.0,
        farBlur: 24.0,
        farSpread: -4.0,
        farAlpha: 0.48,
        nearOffsetY: 4.0,
        nearBlur: 8.0,
        nearAlpha: 0.26,
      ),
      SkyIslandAltitude.ephemeralFocus => const SkyIslandElevationSpec(
        farOffsetY: 18.0,
        farBlur: 32.0,
        farSpread: -4.0,
        farAlpha: 0.56,
        nearOffsetY: 5.0,
        nearBlur: 10.0,
        nearAlpha: 0.30,
      ),
      SkyIslandAltitude.orbital => const SkyIslandElevationSpec(
        farOffsetY: 22.0,
        farBlur: 38.0,
        farSpread: -4.0,
        farAlpha: 0.62,
        nearOffsetY: 6.0,
        nearBlur: 12.0,
        nearAlpha: 0.34,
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

  /// Preset 3: Elastic hydraulic rebound (outward tear-off spring-back &
  /// hydraulic press release settle).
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

  /// Exact `560ms` inward hydraulic press hold threshold (ADR 0014 / TD-009).
  static const Duration hydraulicHoldDuration = Duration(milliseconds: 560);
  static const Duration hydraulicReverseDuration = Duration(milliseconds: 200);
  static const Duration hydraulicBurstDuration = Duration(milliseconds: 360);

  static const Duration fissionExpandDuration = Duration(milliseconds: 400);
  static const Duration fissionFuseDuration = Duration(milliseconds: 340);
  static const Duration tearOffImplodeDuration = Duration(milliseconds: 240);

  static const Duration coFieldDuration = Duration(milliseconds: 190);
  static const Duration chromeMorphDuration = Duration(milliseconds: 200);
  static const Duration crownModeBadgeDuration = Duration(milliseconds: 1800);
  static const Duration feedbackDisplayDuration = Duration(milliseconds: 1400);
  static const Duration hintDisplayDuration = Duration(milliseconds: 900);
  static const Duration doubleBeatHapticDelay = Duration(milliseconds: 75);

  // ---------------------------------------------------------------------------
  // 6. ADR-Mandated Spatial Physics & Safety Contract Constants
  // ---------------------------------------------------------------------------

  /// Canvas Altitude-0 recession scale when an Altitude-2 overlay opens.
  static const double canvasRecedeScale = 0.985;

  /// Sibling island Co-Field recoil parameters.
  static const double coFieldRecedeScale = 0.965;
  static const double coFieldRecoilShiftPx = 3.5;

  /// Top Adaptive Vector Arc Stage-2 safety gate (`1.85x` resistance + `880px/s`
  /// ballistic flick cap).
  static const double arcStage2ResistanceMultiplier = 1.85;
  static const double arcStage2FlickSpeedCapPxPerSec = 880.0;

  /// Parametric `N`-shard fission topology bounds (`<= 3` per row on `360dp`).
  static const int fissionMinOptions = 2;
  static const int fissionProgressiveThreshold = 4;
  static const int fissionMaxPerRowWide = 3;
  static const int fissionMaxPerRowNarrow = 2;
  static const double fissionWideBreakpoint = 300.0;

  /// Inward `560ms` hydraulic press drift abort radius (`24dp`).
  static const double hydraulicMaxDriftPx = 24.0;

  /// Small-control-only outward tether tear-off hysteresis & hard size guard.
  static const double tearOffSnapDistancePx = 96.0;
  static const double tearOffReattachDistancePx = 70.0;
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

  // ---------------------------------------------------------------------------
  // 7. Solo Translucent Composer Compass, Voice Ribbon & Stop Pebble Tokens
  // ---------------------------------------------------------------------------

  static const double composerHorizontalMargin = 14.0;
  static const double composerMinHeight = 48.0;
  static const double composerRoomRadius = 24.0;
  static const double composerStudioRadius = 18.0;
  static const double composerChipRadius = 12.0;
  static const double preComposerTrayMaxHeightFraction = 0.45;
  static const double preComposerTrayMaxHeightCeiling = 460.0;

  /// Caps vertically stacked pre-composer trays (session refs, quotes, voice
  /// clips, attachments) at `<= 45%` of available height so 8+ attached chips
  /// never bury the feed or push the composer offscreen.
  static double preComposerTrayMaxHeight(double availableHeight) =>
      (availableHeight * preComposerTrayMaxHeightFraction).clamp(
        0.0,
        preComposerTrayMaxHeightCeiling,
      );

  /// Computes the pre-composer tray height cap from the remaining visible
  /// viewport above the soft keyboard (`size.height - viewInsets.bottom`).
  ///
  /// Reads the enclosing [Scaffold]'s ancestor [MediaQuery] when mounted inside
  /// a [Scaffold] (since `Scaffold` removes `viewInsets.bottom` from its body's
  /// descendant `MediaQuery` while leaving `size.height` unchanged).
  static double preComposerTrayMaxHeightFor(BuildContext context) {
    final scaffoldContext = Scaffold.maybeOf(context)?.context;
    final media = MediaQuery.of(scaffoldContext ?? context);
    final availableHeight =
        (media.size.height - media.viewInsets.bottom).clamp(
          0.0,
          double.infinity,
        );
    return preComposerTrayMaxHeight(availableHeight);
  }
  static const double composerPillRadius = 999.0;
  static const double composerRimTriggerBand = 12.0;
  static const double composerVoiceMaxHeight = 112.0;
  static const double composerAcousticHaloMinExpand = 2.0;
  static const double composerAcousticHaloMaxExpand = 10.0;
  static const double composerStopPebbleSize = 36.0;
  static const double composerStopPebbleHitTarget = 44.0;
  static const double composerStopPebbleRadius = 18.0;
  static const double composerSendGlyphSize = 34.0;
  static const double composerAttachShardHeight = 44.0;
  static const double composerAttachShardRadius = 13.0;

  static const double composerSwipeEngagePx = 12.0;
  static const double composerSwipeHorizontalRatio = 1.7;
  static const double composerSwipeUpRatio = 1.3;
  static const double composerSendThresholdPx = 56.0;
  static const double composerSteerThresholdPx = 112.0;
  static const double composerSteerResistance = 1.85;
  static const double composerAttachThresholdPx = 44.0;
  static const double composerDraftLiftThresholdPx = 38.0;
  static const double composerVoiceCancelThresholdPx = 64.0;
  static const double composerVoiceLockThresholdPx = 52.0;
  static const double composerVoiceSendThresholdPx = 56.0;
  static const double composerVoiceLongPressDriftPx = 10.0;

  static const Duration composerVoiceLongPressDuration = Duration(
    milliseconds: 160,
  );
  static const Duration composerAcousticHaloSmoothDuration = Duration(
    milliseconds: 180,
  );
  static const Duration composerSurfaceMorphDuration = Duration(
    milliseconds: 190,
  );
  static const Duration composerOverlayFadeDuration = Duration(
    milliseconds: 160,
  );
  static const Duration composerSteerDoubleHapticDelay = Duration(
    milliseconds: 75,
  );

  // ---------------------------------------------------------------------------
  // 8. Composer Swallow-In Mouth Dilation & Unified Tear-Off Chip Tokens
  // ---------------------------------------------------------------------------

  static const double composerMouthDilationPadTop = 16.0;
  static const double composerMouthDilationScaleX = 1.028;
  static const double composerMouthDilationScaleY = 1.06;
  static const double composerSwallowSquashScaleY = 0.94;
  static const double composerSwallowSquashScaleX = 1.02;
  static const double composerSwallowReboundScaleY = 1.025;
  static const double composerSwallowReboundScaleX = 0.995;
  static const Duration composerMouthDilationDuration = Duration(
    milliseconds: 165,
  );
  static const Duration composerSwallowReboundDuration = Duration(
    milliseconds: 220,
  );

  static const double composerIntakeWarmBlend = 0.35;
  static const double composerIntakeCrestBlendDark = 0.42;
  static const double composerIntakeCrestBlendLight = 0.25;
  static const double composerIntakeLightAlphaScale = 0.78;
  static const double composerIntakeWaveLightAlphaScale = 0.82;
  static const double composerIntakeBloomAlphaPeak = 0.34;
  static const double composerIntakeBloomAlphaMid = 0.12;
  static const double composerIntakeArcAlpha = 0.85;
  static const double composerIntakeWaveAlpha = 0.92;
  static const double composerIntakeWaveBloomAlpha = 0.30;

  static const Duration floatingCardSuctionDuration = Duration(
    milliseconds: 140,
  );
  static const double floatingCardSuctionBorderAlpha = 0.90;
  static const double floatingCardSuctionBorderBlend = 0.78;
  static const double floatingCardSuctionScale = 0.90;
  static const double floatingCardSuctionPerspective = 0.0018;
  static const double floatingCardSuctionPitchRad = 0.16;
  static const double floatingCardSuctionOffsetY = 4.5;

  static const double tearOffChipEngagePx = 10.0;
  static const double tearOffChipThresholdPx = 40.0;
  static const double tearOffChipHorizontalThresholdPx = 44.0;
  static const double tearOffChipHorizontalDominanceRatio = 1.4;
  static const double tearOffChipReattachPx = 32.0;
  static const double tearOffChipMaxPullPx = 72.0;
  static const double tearOffChipResistancePx = 64.0;
  static const double tearOffChipMinScale = 0.92;
  static const double tearOffChipShatterScale = 0.64;
  static const double tearOffChipShatterDriftPx = 14.0;
  static const double tearOffChipTiltDivisor = 180.0;
  static const double tearOffChipMaxTiltRad = 0.14;
  static const double tearOffCueOffsetY = 8.0;
  static const double tearOffCuePaddingH = 8.0;
  static const double tearOffCuePaddingV = 3.0;
  static const double tearOffCueShadowAlphaDark = 0.36;
  static const double tearOffCueShadowAlphaLight = 0.12;
  static const Duration tearOffChipShatterDuration = Duration(
    milliseconds: 150,
  );
}
