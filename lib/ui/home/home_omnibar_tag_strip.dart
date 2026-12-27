import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';

final RegExp _trailingHashTokenPattern = RegExp(r'(?:^|\s)#([^\s#]*)$');

/// Extracts the trailing `#<fragment>` token from [text], or returns `null`
/// when the input does not currently end with a `#` tag trigger.
String? extractTrailingHashQuery(String text) {
  final match = _trailingHashTokenPattern.firstMatch(text);
  return match?.group(1);
}

/// Removes a trailing `#<fragment>` trigger from [text] once the user taps a
/// suggested tag pill.
String stripTrailingHashToken(String text) {
  final match = _trailingHashTokenPattern.firstMatch(text);
  if (match == null) return text;
  final prefix = text.substring(0, match.start).trimRight();
  return prefix;
}

/// Filters [availableTags] against [hashQuery] (including alias matches from
/// [aliases]) while excluding tags already present in [activeTagIds].
List<TagEntry> resolveOmnibarTagSuggestions({
  required List<TagEntry> availableTags,
  required List<TagAlias> aliases,
  required List<String> activeTagIds,
  String? hashQuery,
  int maxResults = 12,
}) {
  if (availableTags.isEmpty) return const <TagEntry>[];
  final activeSet = activeTagIds.toSet();
  final cleanQuery = (hashQuery ?? '').trim().toLowerCase();

  final aliasHitTagIds = <String>{};
  if (cleanQuery.isNotEmpty) {
    for (final alias in aliases) {
      if (alias.aliasNormalized.toLowerCase().contains(cleanQuery)) {
        aliasHitTagIds.add(alias.canonicalTagId);
      }
    }
  }

  final matched = <TagEntry>[];
  for (final tag in availableTags) {
    if (activeSet.contains(tag.id)) continue;
    if (cleanQuery.isEmpty) {
      matched.add(tag);
    } else {
      final nameLower = tag.canonicalName.toLowerCase();
      final idLower = tag.id.toLowerCase();
      if (nameLower.contains(cleanQuery) ||
          idLower.contains(cleanQuery) ||
          aliasHitTagIds.contains(tag.id)) {
        matched.add(tag);
      }
    }
    if (matched.length >= maxResults) break;
  }
  return matched;
}

/// Lightweight frosted `#tag` suggestion strip shown above [HomeOmnibar] when
/// focused, searching, or typing `#`.
///
/// Selecting a pill spawns or magnetically fuses a tag onto Home's
/// `FloatingTagIsland` without Material 3 chip walls.
final class HomeOmnibarTagStrip extends StatelessWidget {
  const HomeOmnibarTagStrip({
    super.key,
    required this.tags,
    required this.isRoomMode,
    required this.accent,
    required this.onSelectTag,
  });

  final List<TagEntry> tags;
  final bool isRoomMode;
  final Color accent;
  final ValueChanged<TagEntry> onSelectTag;

  @override
  Widget build(BuildContext context) {
    if (tags.isEmpty) return const SizedBox.shrink();
    final palette = SkyIslandPalette.of(context);

    return Padding(
      key: const ValueKey<String>('home-omnibar-tag-suggestions'),
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.composerHorizontalMargin,
        0.0,
        SkyIslandTokens.composerHorizontalMargin,
        SkyIslandTokens.spaceXs,
      ),
      child: SizedBox(
        height: 30.0,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const ClampingScrollPhysics(),
          itemCount: tags.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6.0),
          itemBuilder: (context, index) {
            final tag = tags[index];
            return Semantics(
              button: true,
              label: 'Filter by #${tag.canonicalName}',
              child: GestureDetector(
                key: ValueKey<String>('home-omnibar-tag-suggestion-${tag.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  unawaited(HapticFeedback.selectionClick());
                  onSelectTag(tag);
                },
                child: SkyIslandSurface(
                  altitude: SkyIslandAltitude.anchoredChrome,
                  radius: 999.0,
                  baseColor: palette.frostedIslandBase(
                    isRoomMode: isRoomMode,
                  ),
                  accentColor: accent,
                  rimStrength: SkyIslandTokens.rimStrengthResting,
                  opacity: SkyIslandTokens.surfaceOpacityElevated,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10.0,
                    vertical: 4.0,
                  ),
                  child: Center(
                    child: Text(
                      '#${tag.canonicalName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SkyIslandTokens.monoStyle(
                        palette.inkPrimary,
                        size: SkyIslandTokens.textMicro,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
