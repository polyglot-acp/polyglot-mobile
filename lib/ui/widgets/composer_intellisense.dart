import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Active inline shell execution prefix detected at the start of the composer
/// draft (matching desktop `ComposerShellMode`).
enum PdaComposerShellMode {
  none,
  /// Single `!` prefix — command output is shared with the agent on next turn.
  shared,
  /// Double `!!` prefix — private local execution hidden from the agent.
  localOnly,
}

/// Detects whether [rawText] starts with `!` (shared) or `!!` (local-only).
PdaComposerShellMode detectComposerShellMode(String rawText) {
  final trimmedLeft = rawText.trimLeft();
  if (trimmedLeft.startsWith('!!')) return PdaComposerShellMode.localOnly;
  if (trimmedLeft.startsWith('!')) return PdaComposerShellMode.shared;
  return PdaComposerShellMode.none;
}

/// Toggles between leading `!` and `!!` while preserving the typed command.
String toggleComposerShellPrefix(String rawText) {
  final leadingLen = rawText.length - rawText.trimLeft().length;
  final leading = rawText.substring(0, leadingLen);
  final body = rawText.substring(leadingLen);
  if (body.startsWith('!!')) {
    return '$leading!${body.substring(2)}';
  }
  if (body.startsWith('!')) {
    return '$leading!!${body.substring(1)}';
  }
  return '!$rawText';
}

/// Strips the leading `!` or `!!` prefix (and a single optional space) to exit
/// shell mode cleanly without losing the draft body.
String stripComposerShellPrefix(String rawText) {
  final leadingLen = rawText.length - rawText.trimLeft().length;
  final body = rawText.substring(leadingLen);
  if (body.startsWith('!!')) {
    final rest = body.substring(2);
    return rest.startsWith(' ') ? rest.substring(1) : rest;
  }
  if (body.startsWith('!')) {
    final rest = body.substring(1);
    return rest.startsWith(' ') ? rest.substring(1) : rest;
  }
  return rawText;
}

/// Active completion trigger parsed around the composer caret.
enum ComposerTriggerKind { slash, at }

/// Parsed `/` or `@` token bounds inside the composer draft.
@immutable
final class ComposerTrigger {
  const ComposerTrigger({
    required this.kind,
    required this.query,
    required this.replaceStart,
    required this.replaceEnd,
  });

  final ComposerTriggerKind kind;
  final String query;
  final int replaceStart;
  final int replaceEnd;
}

/// Parses an active `/` (line-start command/skill) or `@` (file/session
/// mention) trigger at [cursorOffset] inside [text].
ComposerTrigger? parseComposerTrigger(String text, int cursorOffset) {
  if (text.isEmpty) return null;
  final caret = cursorOffset.clamp(0, text.length);
  if (caret == 0) return null;

  // Shell mode (`!` / `!!`) suppresses slash/at popovers to avoid clashes with
  // Unix paths (`/etc/hosts`) or shell arguments.
  if (detectComposerShellMode(text) != PdaComposerShellMode.none) {
    return null;
  }

  // 1. Slash command at start of input (single leading token with no spaces).
  if (text.startsWith('/')) {
    final beforeCaret = text.substring(0, caret);
    if (!RegExp(r'\s').hasMatch(beforeCaret)) {
      return ComposerTrigger(
        kind: ComposerTriggerKind.slash,
        query: beforeCaret.substring(1),
        replaceStart: 0,
        replaceEnd: caret,
      );
    }
  }

  // 2. `@` mention token preceded by start-of-string or whitespace.
  var i = caret - 1;
  while (i >= 0) {
    final ch = text[i];
    if (ch == ' ' || ch == '\n' || ch == '\t' || ch == '\r') {
      return null;
    }
    if (ch == '@') {
      final precededByBoundary =
          i == 0 ||
          text[i - 1] == ' ' ||
          text[i - 1] == '\n' ||
          text[i - 1] == '\t' ||
          text[i - 1] == '\r';
      if (!precededByBoundary) return null;
      return ComposerTrigger(
        kind: ComposerTriggerKind.at,
        query: text.substring(i + 1, caret),
        replaceStart: i,
        replaceEnd: caret,
      );
    }
    i--;
  }
  return null;
}

/// Normalized `/` completion candidate (built-in, ACP command, or skill).
@immutable
final class PdaSlashSuggestion {
  const PdaSlashSuggestion({
    required this.name,
    required this.description,
    required this.group,
    this.inputHint,
    this.executeDirectly = false,
  });

  final String name;
  final String description;
  final String group;
  final String? inputHint;
  final bool executeDirectly;

  String get insertText => '/$name ';
}

/// Normalized `@` completion candidate (workspace file or session reference).
@immutable
final class PdaAtSuggestion {
  const PdaAtSuggestion({
    required this.label,
    required this.insertText,
    required this.group,
    this.subtitle,
    this.isSession = false,
  });

  final String label;
  final String insertText;
  final String group;
  final String? subtitle;
  final bool isSession;
}

/// Builds ranked `/` completion candidates from built-in commands, live ACP
/// `availableCommands`, and discovered skills.
List<PdaSlashSuggestion> buildSlashSuggestions({
  required String query,
  required List<HubRemoteCommandSummary> availableCommands,
  required List<HubRemoteSkillSummary> skills,
  int maxItems = 24,
}) {
  final normalizedQuery = query.trim().toLowerCase();
  final candidates = <PdaSlashSuggestion>[];
  final seen = <String>{};

  void addCandidate(PdaSlashSuggestion item) {
    final cleanName = item.name.trim();
    if (cleanName.isEmpty || !seen.add(cleanName.toLowerCase())) return;
    candidates.add(item);
  }

  addCandidate(
    const PdaSlashSuggestion(
      name: 'compact',
      description: 'Compact conversation history to free context window',
      group: 'Built-in',
      inputHint: '[instructions]',
    ),
  );

  for (final cmd in availableCommands) {
    final clean = cmd.name.trim().startsWith('/')
        ? cmd.name.trim().substring(1)
        : cmd.name.trim();
    addCandidate(
      PdaSlashSuggestion(
        name: clean,
        description: cmd.description.trim(),
        group: 'Commands',
        inputHint: cmd.inputHint,
      ),
    );
  }

  for (final skill in skills) {
    final slug = skill.slug.trim();
    addCandidate(
      PdaSlashSuggestion(
        name: slug,
        description: skill.description.trim(),
        group: 'Skills',
        inputHint: skill.argumentHint,
      ),
    );
  }

  if (normalizedQuery.isEmpty) {
    return List<PdaSlashSuggestion>.unmodifiable(candidates.take(maxItems));
  }

  final scored = <({PdaSlashSuggestion item, int rank})>[];
  for (final item in candidates) {
    final nameLower = item.name.toLowerCase();
    final descLower = item.description.toLowerCase();
    if (nameLower == normalizedQuery) {
      scored.add((item: item, rank: 0));
    } else if (nameLower.startsWith(normalizedQuery)) {
      scored.add((item: item, rank: 1));
    } else if (nameLower.contains(normalizedQuery)) {
      scored.add((item: item, rank: 2));
    } else if (descLower.contains(normalizedQuery)) {
      scored.add((item: item, rank: 3));
    }
  }
  scored.sort((a, b) {
    final cmp = a.rank.compareTo(b.rank);
    if (cmp != 0) return cmp;
    return a.item.name.compareTo(b.item.name);
  });
  return List<PdaSlashSuggestion>.unmodifiable(
    scored.take(maxItems).map((e) => e.item),
  );
}

/// Builds ranked `@` completion candidates combining workspace files and
/// mentionable sessions.
List<PdaAtSuggestion> buildAtSuggestions({
  required String query,
  required List<String> workspaceFiles,
  required List<({HubRemoteSession session, String nodeName, bool isLocal})>
  sessions,
  int maxItems = 24,
}) {
  final q = query.trim().toLowerCase();
  final scored = <({PdaAtSuggestion item, int rank})>[];

  for (final path in workspaceFiles) {
    final clean = path.trim();
    if (clean.isEmpty) continue;
    final lower = clean.toLowerCase();
    final baseName = lower.contains('/')
        ? lower.substring(lower.lastIndexOf('/') + 1)
        : lower;
    int? rank;
    if (q.isEmpty) {
      rank = 1;
    } else if (baseName.startsWith(q)) {
      rank = 0;
    } else if (lower.startsWith(q)) {
      rank = 1;
    } else if (baseName.contains(q)) {
      rank = 2;
    } else if (lower.contains(q)) {
      rank = 3;
    }
    if (rank != null) {
      scored.add((
        item: PdaAtSuggestion(
          label: clean,
          insertText: '@$clean ',
          group: 'Files',
          subtitle: null,
          isSession: false,
        ),
        rank: rank,
      ));
    }
  }

  for (final entry in sessions) {
    final s = entry.session;
    final title = s.title.trim().isNotEmpty ? s.title.trim() : s.id;
    final titleLower = title.toLowerCase();
    final idLower = s.id.toLowerCase();
    final nodeLower = entry.nodeName.toLowerCase();
    int? rank;
    if (q.isEmpty) {
      rank = 2;
    } else if (titleLower.startsWith(q) || idLower.startsWith(q)) {
      rank = 1;
    } else if (titleLower.contains(q) ||
        idLower.contains(q) ||
        nodeLower.contains(q)) {
      rank = 3;
    }
    if (rank != null) {
      final subtitleParts = <String>[
        entry.nodeName,
        if (s.currentModelLabel != null && s.currentModelLabel!.isNotEmpty)
          s.currentModelLabel!,
      ];
      scored.add((
        item: PdaAtSuggestion(
          label: title,
          insertText: '@session:${s.id} ',
          group: 'Sessions',
          subtitle: subtitleParts.join(' · '),
          isSession: true,
        ),
        rank: rank,
      ));
    }
  }

  scored.sort((a, b) {
    final cmp = a.rank.compareTo(b.rank);
    if (cmp != 0) return cmp;
    if (a.item.isSession != b.item.isSession) {
      return a.item.isSession ? 1 : -1;
    }
    return a.item.label.compareTo(b.item.label);
  });

  return List<PdaAtSuggestion>.unmodifiable(
    scored.take(maxItems).map((e) => e.item),
  );
}

/// Inline `!` (agent-shared) / `!!` (private local-only) shell mode indicator
/// pill rendered above the mobile composer (aligned with desktop
/// `ComposerShellModePill`).
final class PdaComposerShellPill extends StatelessWidget {
  const PdaComposerShellPill({
    super.key,
    required this.mode,
    this.remoteNodeName,
    required this.onToggleMode,
    required this.onExit,
  });

  final PdaComposerShellMode mode;
  final String? remoteNodeName;
  final VoidCallback onToggleMode;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isLocalOnly = mode == PdaComposerShellMode.localOnly;
    final accent = isLocalOnly ? colors.accentSecondary : colors.accentPrimary;
    final badgeBg = accent.withValues(alpha: context.isDark ? 0.16 : 0.11);
    final label = isLocalOnly ? '!! Local Shell' : '! Shell';
    final scopeText = isLocalOnly
        ? 'Private · hidden from agent'
        : 'Shared with agent on next turn';
    final subtitle = (remoteNodeName != null && remoteNodeName!.trim().isNotEmpty)
        ? '${remoteNodeName!.trim()} · $scopeText'
        : scopeText;

    return Row(
      children: [
        Expanded(
          child: Material(
            color: badgeBg,
            borderRadius: BorderRadius.circular(9),
            child: InkWell(
              key: const ValueKey<String>('composer-shell-mode-pill'),
              borderRadius: BorderRadius.circular(9),
              onTap: onToggleMode,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: accent.withValues(alpha: 0.42)),
                ),
                child: Row(
                  children: [
                    Icon(
                      isLocalOnly
                          ? Icons.visibility_off_outlined
                          : Icons.terminal_rounded,
                      size: 13.5,
                      color: accent,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: PolyglotTypography.mono(
                        accent,
                        size: 11,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 11,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.swap_horiz_rounded,
                      size: 13,
                      color: accent.withValues(alpha: 0.78),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        InkWell(
          key: const ValueKey<String>('composer-shell-mode-exit'),
          borderRadius: BorderRadius.circular(999),
          onTap: onExit,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(
              Icons.close_rounded,
              size: 15,
              color: colors.textMuted,
            ),
          ),
        ),
      ],
    );
  }
}

/// Docked mobile completion popover rendered directly above the composer when
/// typing `/` (commands & skills) or `@` (workspace files & sessions).
final class PdaComposerCompletionPopover extends StatelessWidget {
  const PdaComposerCompletionPopover({
    super.key,
    required this.kind,
    required this.query,
    required this.slashItems,
    required this.atItems,
    required this.loading,
    required this.onSelectSlash,
    required this.onSelectAt,
    required this.onDismiss,
  });

  final ComposerTriggerKind kind;
  final String query;
  final List<PdaSlashSuggestion> slashItems;
  final List<PdaAtSuggestion> atItems;
  final bool loading;
  final ValueChanged<PdaSlashSuggestion> onSelectSlash;
  final ValueChanged<PdaAtSuggestion> onSelectAt;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isSlash = kind == ComposerTriggerKind.slash;
    final itemCount = isSlash ? slashItems.length : atItems.length;
    final headerTitle = isSlash ? 'Slash Commands & Skills' : 'Mention Files & Sessions';

    return Container(
      key: ValueKey<String>(
        isSlash ? 'composer-slash-popover' : 'composer-at-popover',
      ),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      constraints: const BoxConstraints(maxHeight: 224),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: colors.borderStrong),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: context.isDark ? 0.34 : 0.12),
            blurRadius: 14,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 7, 6, 5),
            child: Row(
              children: [
                Icon(
                  isSlash ? Icons.bolt_rounded : Icons.alternate_email_rounded,
                  size: 13.5,
                  color: colors.accentPrimary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    query.isEmpty
                        ? headerTitle
                        : '$headerTitle · ${isSlash ? '/' : '@'}$query',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textSecondary,
                      size: 10.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (loading) ...[
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.7,
                      color: colors.accentPrimary,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                InkWell(
                  key: const ValueKey<String>('composer-popover-dismiss'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: onDismiss,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: colors.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.borderSubtle),
          if (itemCount == 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              child: Text(
                loading
                    ? 'Loading suggestions…'
                    : (isSlash
                          ? 'No matching commands or skills'
                          : 'No matching workspace files or sessions'),
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: itemCount,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  thickness: 1,
                  indent: 12,
                  endIndent: 12,
                  color: colors.borderSubtle.withValues(alpha: 0.55),
                ),
                itemBuilder: (context, index) {
                  if (isSlash) {
                    return _buildSlashRow(colors, slashItems[index]);
                  }
                  return _buildAtRow(colors, atItems[index]);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSlashRow(PolyglotColors colors, PdaSlashSuggestion item) {
    final isSkill = item.group == 'Skills';
    final badgeColor = isSkill
        ? colors.accentSecondary
        : (item.group == 'Built-in' ? colors.accentPrimary : colors.textMuted);
    return InkWell(
      key: ValueKey<String>('slash-item-${item.name}'),
      onTap: () => onSelectSlash(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          '/${item.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (item.inputHint != null &&
                          item.inputHint!.trim().isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            item.inputHint!.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 11,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (item.description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      item.description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: colors.borderSubtle),
              ),
              child: Text(
                item.group,
                style: PolyglotTypography.monoBadge(badgeColor, size: 9.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAtRow(PolyglotColors colors, PdaAtSuggestion item) {
    final badgeColor = item.isSession
        ? colors.accentSecondary
        : colors.accentPrimary;
    return InkWell(
      key: ValueKey<String>('at-item-${item.label}'),
      onTap: () => onSelectAt(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        child: Row(
          children: [
            Icon(
              item.isSession
                  ? Icons.forum_outlined
                  : Icons.description_outlined,
              size: 14,
              color: badgeColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w500,
                    ),
                  ),
                  if (item.subtitle != null &&
                      item.subtitle!.trim().isNotEmpty) ...[
                    const SizedBox(height: 1.5),
                    Text(
                      item.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: colors.borderSubtle),
              ),
              child: Text(
                item.group,
                style: PolyglotTypography.monoBadge(badgeColor, size: 9.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
