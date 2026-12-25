/// Single source of truth for Polyglot Mobile's allowlisted rich inline HTML
/// rendering specification.
///
/// Consumed by both:
/// - `lib/ui/widgets/rich_inline_markdown.dart` / `rich_inline_style_shimmer.dart`
///   to enforce exact sanitizer bounds and attribute names, and
/// - `lib/state/hooks/mobile_capability_bootstrap_hook.dart` / `PdaMcpServer`
///   to advertise accurate client rendering capabilities without drift.
///
/// Kept pure-Dart (zero Flutter widget imports) to honor ADR 0012 layer
/// boundaries.
abstract final class RichInlineCapabilities {
  /// Minimum allowed inline CSS `opacity` value.
  static const double minOpacity = 0.25;

  /// Maximum allowed inline CSS `opacity` value.
  static const double maxOpacity = 1.0;

  /// Minimum allowed inline CSS `font-size` `em` multiplier.
  static const double minFontSizeScale = 0.75;

  /// Maximum allowed inline CSS `font-size` `em` multiplier.
  static const double maxFontSizeScale = 1.35;

  /// Default `em` scale applied to `<small>` when no explicit `font-size` is set.
  static const double defaultSmallFontSizeScale = 0.84;

  /// Minimum allowed inline CSS `letter-spacing` value in `px`.
  static const double minLetterSpacingPx = -0.5;

  /// Maximum allowed inline CSS `letter-spacing` value in `px`.
  static const double maxLetterSpacingPx = 3.0;

  /// Canonical attribute name requesting inline shimmer on `<span>`.
  static const String shimmerEffectAttribute = 'data-effect';

  /// Canonical attribute value requesting inline shimmer on `<span>`.
  static const String shimmerEffectValue = 'shimmer';

  /// Alternate shimmer attribute accepted for backward compatibility.
  static const String shimmerLegacyAttribute = 'data-shimmer';

  /// Compact, vendor-neutral 1-line capability summary injected via the
  /// ADR 0008 bootstrap hook and advertised in MCP `initialize.instructions`.
  static String get compactSummary =>
      'Rich inline HTML (use sparingly for subtle emphasis): '
      '<mark> or <mark style="background-color:#HEX">, '
      '<small>, '
      '<span style="color:#HEX;'
      'opacity:$minOpacity-$maxOpacity;'
      'font-size:$minFontSizeScale-${maxFontSizeScale}em;'
      'letter-spacing:$minLetterSpacingPx-${maxLetterSpacingPx}px">, '
      '<span $shimmerEffectAttribute="$shimmerEffectValue">.';
}
