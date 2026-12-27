import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'knowledge_compaction_sheet.dart';
import 'knowledge_folder_sheet.dart';

/// Canonical sentinel folder filter ID matching unfiled (Inbox) sessions.
const String kKnowledgeInboxFolderId = '__inbox__';

/// Top-level Home projection mode between Dynamic Time (`Recent`) and logical
/// cross-node `TopicFolder`s (`Topics`).
enum KnowledgeHomeViewMode { recent, topics }

/// Dynamic Time filter windows projected over sessions without baking dates
/// into folder trees (`ADR 0016`).
enum KnowledgeTimeRange { all, today, thisWeek, thisMonth, earlier }

/// Dynamic Time editorial chapter buckets for Home history rows.
enum KnowledgeTimeBucket { today, thisWeek, thisMonth, earlier }

/// Classifies [updatedAt] into [KnowledgeTimeBucket] relative to [now].
KnowledgeTimeBucket classifyKnowledgeTimeBucket(
  DateTime? updatedAt, {
  DateTime? now,
}) {
  if (updatedAt == null) return KnowledgeTimeBucket.earlier;
  final ref = (now ?? DateTime.now()).toLocal();
  final local = updatedAt.toLocal();
  final todayStart = DateTime(ref.year, ref.month, ref.day);
  if (!local.isBefore(todayStart)) return KnowledgeTimeBucket.today;
  final weekStart = todayStart.subtract(const Duration(days: 6));
  if (!local.isBefore(weekStart)) return KnowledgeTimeBucket.thisWeek;
  final monthStart = todayStart.subtract(const Duration(days: 29));
  if (!local.isBefore(monthStart)) return KnowledgeTimeBucket.thisMonth;
  return KnowledgeTimeBucket.earlier;
}

/// Human label for a [KnowledgeTimeBucket] section header.
String labelForKnowledgeTimeBucket(KnowledgeTimeBucket bucket) =>
    switch (bucket) {
      KnowledgeTimeBucket.today => 'TODAY',
      KnowledgeTimeBucket.thisWeek => 'THIS WEEK',
      KnowledgeTimeBucket.thisMonth => 'THIS MONTH',
      KnowledgeTimeBucket.earlier => 'EARLIER',
    };

/// Human label for a [KnowledgeTimeRange] filter chip.
String labelForKnowledgeTimeRange(KnowledgeTimeRange range) => switch (range) {
  KnowledgeTimeRange.all => 'All',
  KnowledgeTimeRange.today => 'Today',
  KnowledgeTimeRange.thisWeek => 'This Week',
  KnowledgeTimeRange.thisMonth => 'This Month',
  KnowledgeTimeRange.earlier => 'Earlier',
};

/// Returns whether [updatedAt] falls inside the dynamic [range] window.
bool matchesKnowledgeTimeRange(
  DateTime? updatedAt,
  KnowledgeTimeRange range, {
  DateTime? now,
}) {
  if (range == KnowledgeTimeRange.all) return true;
  final bucket = classifyKnowledgeTimeBucket(updatedAt, now: now);
  return switch (range) {
    KnowledgeTimeRange.all => true,
    KnowledgeTimeRange.today => bucket == KnowledgeTimeBucket.today,
    KnowledgeTimeRange.thisWeek =>
      bucket == KnowledgeTimeBucket.today ||
          bucket == KnowledgeTimeBucket.thisWeek,
    KnowledgeTimeRange.thisMonth =>
      bucket == KnowledgeTimeBucket.today ||
          bucket == KnowledgeTimeBucket.thisWeek ||
          bucket == KnowledgeTimeBucket.thisMonth,
    KnowledgeTimeRange.earlier => bucket == KnowledgeTimeBucket.earlier,
  };
}

/// Immutable filter state controlled by [KnowledgeHomeFilterBar].
@immutable
final class KnowledgeHomeFilterState {
  const KnowledgeHomeFilterState({
    this.viewMode = KnowledgeHomeViewMode.recent,
    this.timeRange = KnowledgeTimeRange.all,
    this.selectedFolderId,
    this.selectedTagOrAlias,
  });

  final KnowledgeHomeViewMode viewMode;
  final KnowledgeTimeRange timeRange;
  final String? selectedFolderId;
  final String? selectedTagOrAlias;

  bool get hasTimeFilter => timeRange != KnowledgeTimeRange.all;
  bool get hasFolderFilter =>
      viewMode == KnowledgeHomeViewMode.topics &&
      selectedFolderId != null &&
      selectedFolderId!.isNotEmpty;
  bool get hasTagFilter =>
      selectedTagOrAlias != null && selectedTagOrAlias!.trim().isNotEmpty;
  bool get hasNarrowingFilter =>
      hasTimeFilter || hasFolderFilter || hasTagFilter;

  KnowledgeHomeFilterState copyWith({
    KnowledgeHomeViewMode? viewMode,
    KnowledgeTimeRange? timeRange,
    Object? selectedFolderId = _omit,
    Object? selectedTagOrAlias = _omit,
  }) {
    return KnowledgeHomeFilterState(
      viewMode: viewMode ?? this.viewMode,
      timeRange: timeRange ?? this.timeRange,
      selectedFolderId: identical(selectedFolderId, _omit)
          ? this.selectedFolderId
          : selectedFolderId as String?,
      selectedTagOrAlias: identical(selectedTagOrAlias, _omit)
          ? this.selectedTagOrAlias
          : selectedTagOrAlias as String?,
    );
  }
}

/// Evaluates whether a session with [updatedAt] and optional [overlay] matches
/// [filter], transparently folding tag aliases via [aliasResolver].
bool matchesKnowledgeHomeFilter({
  required KnowledgeHomeFilterState filter,
  required DateTime? updatedAt,
  required SessionOverlay? overlay,
  required AliasResolver aliasResolver,
  DateTime? now,
}) {
  if (!matchesKnowledgeTimeRange(updatedAt, filter.timeRange, now: now)) {
    return false;
  }

  if (filter.viewMode == KnowledgeHomeViewMode.topics &&
      filter.selectedFolderId != null &&
      filter.selectedFolderId!.isNotEmpty) {
    final targetFolder = filter.selectedFolderId!;
    if (targetFolder == kKnowledgeInboxFolderId) {
      if (overlay != null &&
          overlay.folderId != null &&
          overlay.folderId!.trim().isNotEmpty) {
        return false;
      }
    } else if (overlay?.folderId != targetFolder) {
      return false;
    }
  }

  final rawTag = filter.selectedTagOrAlias?.trim() ?? '';
  if (rawTag.isNotEmpty) {
    final canonicalFilterTag = aliasResolver.resolveToCanonicalTagId(rawTag);
    if (canonicalFilterTag.isEmpty) return false;
    if (overlay == null || overlay.topicTags.isEmpty) return false;
    final matchesTag = overlay.topicTags.any(
      (t) =>
          t == canonicalFilterTag ||
          aliasResolver.resolveToCanonicalTagId(t) == canonicalFilterTag,
    );
    if (!matchesTag) return false;
  }

  return true;
}

/// Compact Sky Islands Home switcher & filter bar for `ADR 0016` (Node N6).
///
/// Designed strictly for `360×792dp` glanceability with zero idle tickers,
/// zero `BackdropFilter` overhead, and zero raw internal IDs:
/// - Instant switcher between **Recent (Dynamic Time)** and **Topic Folders**
/// - Subtle `isolated` (lock) vs `personalMesh` (mesh) policy indicator
/// - `Inbox` (`__inbox__`) unfiled bucket + Create/Edit Topic Folder sheet
/// - Canonical tag chips with transparent alias folding
/// - Non-intrusive Compaction (`dryRun` / `apply` / `undo`) trigger
final class KnowledgeHomeFilterBar extends StatefulWidget {
  const KnowledgeHomeFilterBar({
    super.key,
    required this.knowledgeService,
    required this.filter,
    required this.onFilterChanged,
    required this.surface,
    required this.isRoomMode,
    required this.inboxCount,
    required this.folderSessionCounts,
    this.proposedSynonymMerges = const <TagAlias>[],
  });

  final MobileKnowledgeService knowledgeService;
  final KnowledgeHomeFilterState filter;
  final ValueChanged<KnowledgeHomeFilterState> onFilterChanged;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final int inboxCount;
  final Map<String, int> folderSessionCounts;
  final List<TagAlias> proposedSynonymMerges;

  @override
  State<KnowledgeHomeFilterBar> createState() => _KnowledgeHomeFilterBarState();
}

final class _KnowledgeHomeFilterBarState extends State<KnowledgeHomeFilterBar> {
  final TextEditingController _tagFilterController = TextEditingController();
  bool _tagInputOpen = false;

  @override
  void dispose() {
    _tagFilterController.dispose();
    super.dispose();
  }

  void _applyTagAliasInput(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) {
      widget.onFilterChanged(
        widget.filter.copyWith(selectedTagOrAlias: null),
      );
      setState(() => _tagInputOpen = false);
      return;
    }
    final canonicalId = widget.knowledgeService.engine.aliasResolver
        .resolveToCanonicalTagId(clean);
    widget.onFilterChanged(
      widget.filter.copyWith(
        selectedTagOrAlias: canonicalId.isNotEmpty ? canonicalId : clean,
      ),
    );
    _tagFilterController.clear();
    setState(() => _tagInputOpen = false);
  }

  @override
  Widget build(BuildContext context) {
    final surface = widget.surface;
    final palette = SkyIslandPalette.of(context);
    final accent = widget.isRoomMode
        ? palette.roomAccent
        : palette.studioAccent;
    final service = widget.knowledgeService;
    final filter = widget.filter;
    final folders = service.listFolders(includeArchived: false);
    final tags = service.listTags(includePruned: false);
    final resolver = service.engine.aliasResolver;
    final activeCanonicalTag = (filter.selectedTagOrAlias?.trim().isNotEmpty ==
            true)
        ? resolver.resolveToCanonicalTagId(filter.selectedTagOrAlias!)
        : null;
    final pendingOutbox = service.pendingOutboxCount;

    return Padding(
      key: const ValueKey<String>('knowledge-home-filter-bar'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Row 1: Recent <-> Topics switcher + compact Topics actions.
          Row(
            children: [
              _ViewModeSwitch(
                mode: filter.viewMode,
                surface: surface,
                accent: accent,
                onChanged: (nextMode) {
                  if (nextMode == filter.viewMode) return;
                  widget.onFilterChanged(
                    filter.copyWith(
                      viewMode: nextMode,
                      selectedFolderId: nextMode == KnowledgeHomeViewMode.recent
                          ? null
                          : filter.selectedFolderId,
                    ),
                  );
                },
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (pendingOutbox > 0) ...[
                          _CompactActionPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-home-outbox-badge',
                            ),
                            icon: Icons.cloud_upload_outlined,
                            label: '$pendingOutbox',
                            semanticLabel:
                                '$pendingOutbox local curation changes queued for sync',
                            surface: surface,
                            accent: palette.roomAccent,
                            highlighted: true,
                            onTap: () => unawaited(service.syncWithAuthority()),
                          ),
                          const SizedBox(width: 5),
                        ],
                        if (filter.viewMode == KnowledgeHomeViewMode.topics) ...[
                          _CompactActionPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-new-folder-btn',
                            ),
                            icon: Icons.create_new_folder_outlined,
                            semanticLabel: 'Create topic folder',
                            surface: surface,
                            accent: accent,
                            onTap: () => unawaited(
                              showKnowledgeFolderSheet(
                                context,
                                knowledgeService: service,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                          _CompactActionPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-compact-btn',
                            ),
                            icon: Icons.auto_fix_high_rounded,
                            semanticLabel: 'Open taxonomy compaction and undo',
                            surface: surface,
                            accent: accent,
                            onTap: () => unawaited(
                              showKnowledgeCompactionSheet(
                                context,
                                knowledgeService: service,
                                proposedSynonymMerges:
                                    widget.proposedSynonymMerges,
                              ),
                            ),
                          ),
                        ] else if (filter.hasNarrowingFilter) ...[
                          _CompactActionPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-filter-reset-btn',
                            ),
                            icon: Icons.close_rounded,
                            label: 'Clear',
                            semanticLabel: 'Clear active filters',
                            surface: surface,
                            accent: accent,
                            onTap: () => widget.onFilterChanged(
                              KnowledgeHomeFilterState(
                                viewMode: filter.viewMode,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Row 2: Dynamic Time chips (Recent) OR Topic Folder chips (Topics).
          if (filter.viewMode == KnowledgeHomeViewMode.recent)
            SingleChildScrollView(
              key: const ValueKey<String>('knowledge-time-chip-strip'),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0;
                      i < KnowledgeTimeRange.values.length;
                      i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _FilterChipPill(
                      chipKey: ValueKey<String>(
                        'knowledge-time-chip-${KnowledgeTimeRange.values[i].name}',
                      ),
                      label: labelForKnowledgeTimeRange(
                        KnowledgeTimeRange.values[i],
                      ),
                      selected:
                          filter.timeRange == KnowledgeTimeRange.values[i],
                      surface: surface,
                      accent: accent,
                      onTap: () => widget.onFilterChanged(
                        filter.copyWith(
                          timeRange: KnowledgeTimeRange.values[i],
                        ),
                      ),
                    ),
                  ],
                  if (tags.isNotEmpty || activeCanonicalTag != null) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Container(
                        width: 1,
                        height: 16,
                        color: surface.hairlineBorder.withValues(alpha: 0.45),
                      ),
                    ),
                    ..._buildTagFilterChips(
                      tags: tags,
                      activeCanonicalTag: activeCanonicalTag,
                      surface: surface,
                      accent: accent,
                    ),
                  ],
                ],
              ),
            )
          else ...[
            SingleChildScrollView(
              key: const ValueKey<String>('knowledge-folder-chip-strip'),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _FilterChipPill(
                    chipKey: const ValueKey<String>('knowledge-folder-chip-all'),
                    label: 'All',
                    selected: filter.selectedFolderId == null,
                    surface: surface,
                    accent: accent,
                    onTap: () => widget.onFilterChanged(
                      filter.copyWith(selectedFolderId: null),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _FilterChipPill(
                    chipKey: const ValueKey<String>(
                      'knowledge-folder-chip-inbox',
                    ),
                    icon: Icons.inbox_outlined,
                    label: widget.inboxCount > 0
                        ? 'Inbox · ${widget.inboxCount}'
                        : 'Inbox',
                    selected:
                        filter.selectedFolderId == kKnowledgeInboxFolderId,
                    surface: surface,
                    accent: accent,
                    onTap: () => widget.onFilterChanged(
                      filter.copyWith(
                        selectedFolderId: kKnowledgeInboxFolderId,
                      ),
                    ),
                  ),
                  for (final folder in folders) ...[
                    const SizedBox(width: 6),
                    _TopicFolderChip(
                      folder: folder,
                      sessionCount: widget.folderSessionCounts[folder.id] ?? 0,
                      selected: filter.selectedFolderId == folder.id,
                      surface: surface,
                      accent: accent,
                      onTap: () => widget.onFilterChanged(
                        filter.copyWith(selectedFolderId: folder.id),
                      ),
                      onEdit: () => unawaited(
                        showKnowledgeFolderSheet(
                          context,
                          knowledgeService: service,
                          existingFolder: folder,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (tags.isNotEmpty ||
                activeCanonicalTag != null ||
                _tagInputOpen) ...[
              const SizedBox(height: 6),
              SingleChildScrollView(
                key: const ValueKey<String>('knowledge-tag-chip-strip'),
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _buildTagFilterChips(
                    tags: tags,
                    activeCanonicalTag: activeCanonicalTag,
                    surface: surface,
                    accent: accent,
                  ),
                ),
              ),
            ],
          ],

          // Optional compact alias/tag filter input when toggled.
          if (_tagInputOpen) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('knowledge-tag-alias-input'),
                    controller: _tagFilterController,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    style: PolyglotTypography.body(
                      surface.inkPrimary,
                      size: 13,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Filter by tag or alias (e.g. k8s)…',
                      hintStyle: PolyglotTypography.body(
                        surface.inkMuted,
                        size: 12.2,
                      ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 9,
                      ),
                      filled: true,
                      fillColor: surface.cardSurface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: surface.hairlineBorder),
                      ),
                    ),
                    onSubmitted: _applyTagAliasInput,
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  key: const ValueKey<String>('knowledge-tag-alias-apply-btn'),
                  onPressed: () =>
                      _applyTagAliasInput(_tagFilterController.text),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: const Text('Apply'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildTagFilterChips({
    required List<TagEntry> tags,
    required String? activeCanonicalTag,
    required PolyglotSurfaceTheme surface,
    required Color accent,
  }) {
    final service = widget.knowledgeService;
    final filter = widget.filter;
    final chips = <Widget>[
      _FilterChipPill(
        chipKey: const ValueKey<String>('knowledge-tag-alias-input-toggle'),
        icon: Icons.tag_rounded,
        label: _tagInputOpen ? 'Close' : 'Filter',
        selected: _tagInputOpen,
        surface: surface,
        accent: accent,
        onTap: () => setState(() => _tagInputOpen = !_tagInputOpen),
      ),
    ];

    final shownIds = <String>{};
    if (activeCanonicalTag != null && activeCanonicalTag.isNotEmpty) {
      shownIds.add(activeCanonicalTag);
      chips
        ..add(const SizedBox(width: 6))
        ..add(
          _FilterChipPill(
            chipKey: ValueKey<String>('knowledge-tag-chip-$activeCanonicalTag'),
            label: '#${displayKnowledgeTagName(service, activeCanonicalTag)} ×',
            selected: true,
            surface: surface,
            accent: accent,
            onTap: () => widget.onFilterChanged(
              filter.copyWith(selectedTagOrAlias: null),
            ),
          ),
        );
    }

    for (final tag in tags) {
      if (!shownIds.add(tag.id)) continue;
      chips
        ..add(const SizedBox(width: 6))
        ..add(
          _FilterChipPill(
            chipKey: ValueKey<String>('knowledge-tag-chip-${tag.id}'),
            label: '#${tag.canonicalName}',
            selected: activeCanonicalTag == tag.id,
            surface: surface,
            accent: accent,
            onTap: () => widget.onFilterChanged(
              filter.copyWith(
                selectedTagOrAlias:
                    activeCanonicalTag == tag.id ? null : tag.id,
              ),
            ),
          ),
        );
    }
    return chips;
  }
}

final class _ViewModeSwitch extends StatelessWidget {
  const _ViewModeSwitch({
    required this.mode,
    required this.surface,
    required this.accent,
    required this.onChanged,
  });

  final KnowledgeHomeViewMode mode;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final ValueChanged<KnowledgeHomeViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: surface.cardSurface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: surface.hairlineBorder.withValues(alpha: 0.55),
          width: 0.75,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SegmentButton(
            buttonKey: const ValueKey<String>('knowledge-view-recent'),
            label: 'Recent',
            selected: mode == KnowledgeHomeViewMode.recent,
            surface: surface,
            accent: accent,
            onTap: () => onChanged(KnowledgeHomeViewMode.recent),
          ),
          _SegmentButton(
            buttonKey: const ValueKey<String>('knowledge-view-topics'),
            label: 'Topics',
            selected: mode == KnowledgeHomeViewMode.topics,
            surface: surface,
            accent: accent,
            onTap: () => onChanged(KnowledgeHomeViewMode.topics),
          ),
        ],
      ),
    );
  }
}

final class _SegmentButton extends StatelessWidget {
  const _SegmentButton({
    required this.buttonKey,
    required this.label,
    required this.selected,
    required this.surface,
    required this.accent,
    required this.onTap,
  });

  final Key buttonKey;
  final String label;
  final bool selected;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        key: buttonKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 30),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.18)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: 0.55)
                  : Colors.transparent,
              width: 0.75,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              selected ? surface.inkPrimary : surface.inkMuted,
              size: 11.2,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _CompactActionPill extends StatelessWidget {
  const _CompactActionPill({
    required this.pillKey,
    required this.icon,
    this.label,
    required this.semanticLabel,
    required this.surface,
    required this.accent,
    required this.onTap,
    this.highlighted = false,
  });

  final Key pillKey;
  final IconData icon;
  final String? label;
  final String semanticLabel;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final text = label;
    final hasLabel = text != null && text.isNotEmpty;
    return Tooltip(
      message: semanticLabel,
      child: Semantics(
        button: true,
        label: semanticLabel,
        child: Material(
          color: highlighted
              ? accent.withValues(alpha: 0.16)
              : surface.cardSurface.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            key: pillKey,
            borderRadius: BorderRadius.circular(999),
            onTap: onTap,
            child: Container(
              constraints: BoxConstraints(
                minWidth: hasLabel ? 0 : 34,
                minHeight: 30,
              ),
              padding: EdgeInsets.symmetric(
                horizontal: hasLabel ? 7.5 : 8,
                vertical: 4.5,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: highlighted
                      ? accent.withValues(alpha: 0.55)
                      : surface.hairlineBorder.withValues(alpha: 0.50),
                  width: 0.75,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: 14,
                    color: highlighted ? accent : surface.inkSecondary,
                  ),
                  if (hasLabel) ...[
                    const SizedBox(width: 3.5),
                    Text(
                      text,
                      style: PolyglotTypography.uiLabel(
                        highlighted ? accent : surface.inkSecondary,
                        size: 11.0,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.chipKey,
    required this.label,
    required this.selected,
    required this.surface,
    required this.accent,
    required this.onTap,
    this.icon,
  });

  final Key chipKey;
  final String label;
  final bool selected;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected
            ? accent.withValues(alpha: 0.16)
            : surface.cardSurface.withValues(alpha: 0.50),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          key: chipKey,
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 32),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected
                    ? accent.withValues(alpha: 0.62)
                    : surface.hairlineBorder.withValues(alpha: 0.45),
                width: 0.75,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 12.5,
                    color: selected ? accent : surface.inkMuted,
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    selected ? surface.inkPrimary : surface.inkSecondary,
                    size: 11.5,
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _TopicFolderChip extends StatelessWidget {
  const _TopicFolderChip({
    required this.folder,
    required this.sessionCount,
    required this.selected,
    required this.surface,
    required this.accent,
    required this.onTap,
    required this.onEdit,
  });

  final TopicFolder folder;
  final int sessionCount;
  final bool selected;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final isIsolated = folder.policy.scope == FolderScope.isolated;
    final policyLabel = isIsolated ? 'isolated' : 'personal mesh';
    final countSuffix = sessionCount > 0 ? ' · $sessionCount' : '';
    return Semantics(
      button: true,
      selected: selected,
      label: '${folder.name}, $policyLabel folder$countSuffix',
      child: Material(
        color: selected
            ? accent.withValues(alpha: 0.16)
            : surface.cardSurface.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          key: ValueKey<String>('knowledge-folder-chip-${folder.id}'),
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          onLongPress: onEdit,
          child: Container(
            constraints: const BoxConstraints(minHeight: 32, maxWidth: 210),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected
                    ? accent.withValues(alpha: 0.65)
                    : surface.hairlineBorder.withValues(alpha: 0.45),
                width: 0.75,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  key: ValueKey<String>(
                    'knowledge-folder-policy-${folder.id}-${folder.policy.scope.wireValue}',
                  ),
                  isIsolated
                      ? Icons.lock_outline_rounded
                      : Icons.hub_outlined,
                  size: 12,
                  color: selected ? accent : surface.inkMuted,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '${folder.name}$countSuffix',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      selected ? surface.inkPrimary : surface.inkSecondary,
                      size: 11.5,
                      weight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (folder.userPinned) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.push_pin_rounded,
                    size: 10.5,
                    color: selected ? accent : surface.inkMuted,
                  ),
                ],
                if (selected) ...[
                  const SizedBox(width: 5),
                  GestureDetector(
                    key: ValueKey<String>(
                      'knowledge-folder-edit-${folder.id}',
                    ),
                    behavior: HitTestBehavior.opaque,
                    onTap: onEdit,
                    child: Icon(
                      Icons.edit_outlined,
                      size: 12.5,
                      color: accent,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const Object _omit = Object();
