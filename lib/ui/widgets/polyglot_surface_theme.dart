import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'room_style.dart';

/// Continuous surface palette [ThemeExtension] interpolating smoothly between
/// warm Room Mode ([RoomStyle]) and cool Studio Mode ([PolyglotColors]).
///
/// Consumed through [AnimatedTheme] so switching global `uiMode` morphs
/// chrome surfaces, inks, borders, and accents in place via `Color.lerp`
/// without jarring subtree swaps.
@immutable
final class PolyglotSurfaceTheme extends ThemeExtension<PolyglotSurfaceTheme> {
  const PolyglotSurfaceTheme({
    required this.paperBackground,
    required this.cardSurface,
    required this.slipSurface,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.hairlineBorder,
    required this.accent,
    required this.accentSecondary,
    required this.onAccent,
    required this.modeBlend,
  });

  /// Warm editorial palette derived from [RoomStyle].
  factory PolyglotSurfaceTheme.room(RoomStyle style) => PolyglotSurfaceTheme(
    paperBackground: style.paperBg,
    cardSurface: style.cardBg,
    slipSurface: style.userSlipBg,
    inkPrimary: style.inkPrimary,
    inkSecondary: style.inkSecondary,
    inkMuted: style.inkMuted,
    hairlineBorder: style.hairlineColor,
    accent: style.accentWarm,
    accentSecondary: style.accentFocus,
    onAccent: style.paperBg,
    modeBlend: 0.0,
  );

  /// Cool architectural porcelain (Light) / deep obsidian-navy (Dark) Studio
  /// palette with cobalt accent for unmistakable mode temperature separation.
  factory PolyglotSurfaceTheme.studio(PolyglotColors colors) {
    final isDark = colors.bgCanvas.computeLuminance() < 0.2;
    return PolyglotSurfaceTheme(
      paperBackground: isDark
          ? const Color(0xFF0D1016)
          : const Color(0xFFF2F5FA),
      cardSurface: isDark
          ? const Color(0xFF131822)
          : const Color(0xFFF8FAFE),
      slipSurface: isDark
          ? const Color(0xFF181F2D)
          : const Color(0xFFE7EDF6),
      inkPrimary: colors.textPrimary,
      inkSecondary: colors.textSecondary,
      inkMuted: colors.textMuted,
      hairlineBorder: colors.borderSubtle,
      accent: isDark
          ? const Color(0xFF78B2FF)
          : const Color(0xFF2F63B8),
      accentSecondary: colors.accentSecondary,
      onAccent: colors.accentOnPrimary,
      modeBlend: 1.0,
    );
  }

  /// Resolves the target surface palette for the current global UI mode.
  factory PolyglotSurfaceTheme.resolve({
    required bool isRoomMode,
    required RoomStyle roomStyle,
    required PolyglotColors colors,
  }) => isRoomMode
      ? PolyglotSurfaceTheme.room(roomStyle)
      : PolyglotSurfaceTheme.studio(colors);

  final Color paperBackground;
  final Color cardSurface;
  final Color slipSurface;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color hairlineBorder;
  final Color accent;
  final Color accentSecondary;
  final Color onAccent;

  /// Continuous interpolation factor: `0.0` in Room Mode, `1.0` in Studio Mode.
  final double modeBlend;

  @override
  PolyglotSurfaceTheme copyWith({
    Color? paperBackground,
    Color? cardSurface,
    Color? slipSurface,
    Color? inkPrimary,
    Color? inkSecondary,
    Color? inkMuted,
    Color? hairlineBorder,
    Color? accent,
    Color? accentSecondary,
    Color? onAccent,
    double? modeBlend,
  }) => PolyglotSurfaceTheme(
    paperBackground: paperBackground ?? this.paperBackground,
    cardSurface: cardSurface ?? this.cardSurface,
    slipSurface: slipSurface ?? this.slipSurface,
    inkPrimary: inkPrimary ?? this.inkPrimary,
    inkSecondary: inkSecondary ?? this.inkSecondary,
    inkMuted: inkMuted ?? this.inkMuted,
    hairlineBorder: hairlineBorder ?? this.hairlineBorder,
    accent: accent ?? this.accent,
    accentSecondary: accentSecondary ?? this.accentSecondary,
    onAccent: onAccent ?? this.onAccent,
    modeBlend: modeBlend ?? this.modeBlend,
  );

  @override
  PolyglotSurfaceTheme lerp(
    covariant ThemeExtension<PolyglotSurfaceTheme>? other,
    double t,
  ) {
    if (other is! PolyglotSurfaceTheme) return this;
    final clampedT = t.clamp(0.0, 1.0);
    return PolyglotSurfaceTheme(
      paperBackground:
          Color.lerp(paperBackground, other.paperBackground, clampedT) ??
          other.paperBackground,
      cardSurface:
          Color.lerp(cardSurface, other.cardSurface, clampedT) ??
          other.cardSurface,
      slipSurface:
          Color.lerp(slipSurface, other.slipSurface, clampedT) ??
          other.slipSurface,
      inkPrimary:
          Color.lerp(inkPrimary, other.inkPrimary, clampedT) ??
          other.inkPrimary,
      inkSecondary:
          Color.lerp(inkSecondary, other.inkSecondary, clampedT) ??
          other.inkSecondary,
      inkMuted:
          Color.lerp(inkMuted, other.inkMuted, clampedT) ?? other.inkMuted,
      hairlineBorder:
          Color.lerp(hairlineBorder, other.hairlineBorder, clampedT) ??
          other.hairlineBorder,
      accent: Color.lerp(accent, other.accent, clampedT) ?? other.accent,
      accentSecondary:
          Color.lerp(accentSecondary, other.accentSecondary, clampedT) ??
          other.accentSecondary,
      onAccent:
          Color.lerp(onAccent, other.onAccent, clampedT) ?? other.onAccent,
      modeBlend: lerpDouble(modeBlend, other.modeBlend, clampedT) ?? modeBlend,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PolyglotSurfaceTheme &&
        paperBackground == other.paperBackground &&
        cardSurface == other.cardSurface &&
        slipSurface == other.slipSurface &&
        inkPrimary == other.inkPrimary &&
        inkSecondary == other.inkSecondary &&
        inkMuted == other.inkMuted &&
        hairlineBorder == other.hairlineBorder &&
        accent == other.accent &&
        accentSecondary == other.accentSecondary &&
        onAccent == other.onAccent &&
        modeBlend == other.modeBlend;
  }

  @override
  int get hashCode => Object.hash(
    paperBackground,
    cardSurface,
    slipSurface,
    inkPrimary,
    inkSecondary,
    inkMuted,
    hairlineBorder,
    accent,
    accentSecondary,
    onAccent,
    modeBlend,
  );
}

/// Safe [BuildContext] accessor for [PolyglotSurfaceTheme] with automatic
/// fallback when widgets render inside isolated test harnesses.
extension PolyglotSurfaceThemeContext on BuildContext {
  PolyglotSurfaceTheme? get maybeSurfaceTheme =>
      Theme.of(this).extension<PolyglotSurfaceTheme>();

  PolyglotSurfaceTheme surfaceThemeFor({
    required bool isRoomMode,
    required RoomStyle roomStyle,
  }) =>
      maybeSurfaceTheme ??
      PolyglotSurfaceTheme.resolve(
        isRoomMode: isRoomMode,
        roomStyle: roomStyle,
        colors: colors,
      );
}
