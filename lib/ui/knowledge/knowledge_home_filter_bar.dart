import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../home/home_session_models.dart';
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

/// Human label for a [KnowledgeTimeRange] filter chip.
String labelForKnowledgeTimeRange(KnowledgeTimeRange range) => switch (range) {
  KnowledgeTimeRange.all => 'All',
  KnowledgeTimeRange.today => 'Today',
  KnowledgeTimeRange.thisWeek => 'This Week',
  KnowledgeTimeRange.thisMonth => 'This Month',
  KnowledgeTimeRange.earlier => 'Earlier',
};

/// Returns whether [updatedAt] falls inside the cumulative dynamic [range]
/// window (e.g. `thisWeek` includes `today`, `yesterday`, and `thisWeek`).
bool matchesKnowledgeTimeRange(
  DateTime? updatedAt,
  KnowledgeTimeRange range, {
  DateTime? now,
}) {
  if (range == KnowledgeTimeRange.all) return true;
  final bucket = classifyHomeTemporalBucket(updatedAt, now: now);
  return switch (range) {
    KnowledgeTimeRange.all => true,
    KnowledgeTimeRange.today => bucket == HomeTemporalBucket.today,
    KnowledgeTimeRange.thisWeek =>
      bucket == HomeTemporalBucket.today ||
          bucket == HomeTemporalBucket.yesterday ||
          bucket == HomeTemporalBucket.thisWeek,
    KnowledgeTimeRange.thisMonth =>
      bucket == HomeTemporalBucket.today ||
          bucket == HomeTemporalBucket.yesterday ||
          bucket == HomeTemporalBucket.thisWeek ||
          bucket == HomeTemporalBucket.thisMonth,
    KnowledgeTimeRange.earlier => bucket == HomeTemporalBucket.earlier,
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
/// zero `BackdropFilter` overhead, and zero raw internal IDs.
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
    this.onOpenIndexLens,
    this.onConsolidationApplied,
  });

  final MobileKnowledgeService knowledgeService;
  final KnowledgeHomeFilterState filter;
  final ValueChanged<KnowledgeHomeFilterState> onFilterChanged;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final int inboxCount;
  final Map<String, int> folderSessionCounts;
  final VoidCallback? onOpenIndexLens;
  final ValueChanged<MobileKbConsolidationOutcome>? onConsolidationApplied;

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
      widget.onFilterChanged(widget.filter.copyWith(selectedTagOrAlias: null));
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
    final activeCanonicalTag =
        (filter.selectedTagOrAlias?.trim().isNotEmpty == true)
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
                        if (widget.onOpenIndexLens != null) ...[
                          _KnowledgeBarPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-index-lens-btn',
                            ),
                            icon: Icons.auto_awesome_mosaic_outlined,
                            semanticLabel: 'Open Knowledge Base Index Lens',
                            tooltip: 'Knowledge Base Index Lens',
                            surface: surface,
                            accent: accent,
                            compact: true,
                            onTap: widget.onOpenIndexLens!,
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (pendingOutbox > 0) ...[
                          _KnowledgeBarPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-home-outbox-badge',
                            ),
                            icon: Icons.cloud_upload_outlined,
                            label: '$pendingOutbox',
                            semanticLabel:
                                '$pendingOutbox local curation changes queued for sync',
                            tooltip:
                                '$pendingOutbox local curation changes queued for sync',
                            surface: surface,
                            accent: palette.roomAccent,
                            selected: true,
                            compact: true,
                            onTap: () => unawaited(service.syncWithAuthority()),
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (filter.viewMode == KnowledgeHomeViewMode.topics) ...[
                          _KnowledgeBarPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-new-folder-btn',
                            ),
                            icon: Icons.create_new_folder_outlined,
                            semanticLabel: 'Create topic folder',
                            tooltip: 'Create topic folder',
                            surface: surface,
                            accent: accent,
                            compact: true,
                            onTap: () => unawaited(
                              showKnowledgeFolderSheet(
                                context,
                                knowledgeService: service,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          _KnowledgeBarPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-compact-btn',
                            ),
                            icon: Icons.auto_fix_high_rounded,
                            semanticLabel: 'Open taxonomy compaction and undo',
                            tooltip: 'Open taxonomy compaction and undo',
                            surface: surface,
                            accent: accent,
                            compact: true,
                            onTap: () => unawaited(
                              showKnowledgeCompactionSheet(
                                context,
                                knowledgeService: service,
                                callerFolderId: filter.hasFolderFilter &&
                                        filter.selectedFolderId !=
                                            kKnowledgeInboxFolderId
                                    ? filter.selectedFolderId
                                    : '',
                                onConsolidationApplied:
                                    widget.onConsolidationApplied,
                              ),
                            ),
                          ),
                        ] else if (filter.hasNarrowingFilter) ...[
                          _KnowledgeBarPill(
                            pillKey: const ValueKey<String>(
                              'knowledge-filter-reset-btn',
                            ),
                            icon: Icons.close_rounded,
                            label: 'Clear',
                            semanticLabel: 'Clear active filters',
                            tooltip: 'Clear active filters',
                            surface: surface,
                            accent: accent,
                            compact: true,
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
                  for (
                    var i = 0;
                    i < KnowledgeTimeRange.values.length;
                    i++
                  ) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _KnowledgeBarPill(
                      pillKey: ValueKey<String>(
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
                  _KnowledgeBarPill(
                    pillKey: const ValueKey<String>('knowledge-folder-chip-all'),
                    label: 'All',
                    selected: filter.selectedFolderId == null,
                    surface: surface,
                    accent: accent,
                    onTap: () => widget.onFilterChanged(
                      filter.copyWith(selectedFolderId: null),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _KnowledgeBarPill(
                    pillKey: const ValueKey<String>(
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
                    _buildFolderChip(
                      context,
                      folder: folder,
                      sessionCount: widget.folderSessionCounts[folder.id] ?? 0,
                      selected: filter.selectedFolderId == folder.id,
                      surface: surface,
                      accent: accent,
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

  Widget _buildFolderChip(
    BuildContext context, {
    required TopicFolder folder,
    required int sessionCount,
    required bool selected,
    required PolyglotSurfaceTheme surface,
    required Color accent,
  }) {
    final isIsolated = folder.policy.scope == FolderScope.isolated;
    final policyLabel = isIsolated ? 'isolated' : 'personal mesh';
    final countSuffix = sessionCount > 0 ? ' · $sessionCount' : '';
    void openEdit() => unawaited(
      showKnowledgeFolderSheet(
        context,
        knowledgeService: widget.knowledgeService,
        existingFolder: folder,
      ),
    );
    return _KnowledgeBarPill(
      pillKey: ValueKey<String>('knowledge-folder-chip-${folder.id}'),
      icon: isIsolated ? Icons.lock_outline_rounded : Icons.hub_outlined,
      iconKey: ValueKey<String>(
        'knowledge-folder-policy-${folder.id}-${folder.policy.scope.wireValue}',
      ),
      label: '${folder.name}$countSuffix',
      semanticLabel: '${folder.name}, $policyLabel folder$countSuffix',
      selected: selected,
      surface: surface,
      accent: accent,
      maxWidth: 210,
      onTap: () => widget.onFilterChanged(
        widget.filter.copyWith(selectedFolderId: folder.id),
      ),
      onLongPress: openEdit,
      trailing: [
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
            key: ValueKey<String>('knowledge-folder-edit-${folder.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: openEdit,
            child: Icon(Icons.edit_outlined, size: 12.5, color: accent),
          ),
        ],
      ],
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
      _KnowledgeBarPill(
        pillKey: const ValueKey<String>('knowledge-tag-alias-input-toggle'),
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
          _KnowledgeBarPill(
            pillKey: ValueKey<String>('knowledge-tag-chip-$activeCanonicalTag'),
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
          _KnowledgeBarPill(
            pillKey: ValueKey<String>('knowledge-tag-chip-${tag.id}'),
            label: '#${tag.canonicalName}',
            selected: activeCanonicalTag == tag.id,
            surface: surface,
            accent: accent,
            onTap: () => widget.onFilterChanged(
              filter.copyWith(
                selectedTagOrAlias: activeCanonicalTag == tag.id
                    ? null
                    : tag.id,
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
    Widget segment(Key key, String label, KnowledgeHomeViewMode value) {
      final selected = mode == value;
      return Semantics(
        button: true,
        selected: selected,
        label: label,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(value),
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
          segment(
            const ValueKey<String>('knowledge-view-recent'),
            'Recent',
            KnowledgeHomeViewMode.recent,
          ),
          segment(
            const ValueKey<String>('knowledge-view-topics'),
            'Topics',
            KnowledgeHomeViewMode.topics,
          ),
        ],
      ),
    );
  }
}

/// Composable rounded hairline pill used across Home action buttons, Dynamic
/// Time chips, Topic Folder chips, and canonical tag filters.
final class _KnowledgeBarPill extends StatelessWidget {
  const _KnowledgeBarPill({
    required this.pillKey,
    required this.surface,
    required this.accent,
    required this.onTap,
    this.onLongPress,
    this.icon,
    this.iconKey,
    this.label,
    this.semanticLabel,
    this.tooltip,
    this.selected = false,
    this.compact = false,
    this.maxWidth,
    this.trailing = const <Widget>[],
  });

  final Key pillKey;
  final PolyglotSurfaceTheme surface;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final IconData? icon;
  final Key? iconKey;
  final String? label;
  final String? semanticLabel;
  final String? tooltip;
  final bool selected;
  final bool compact;
  final double? maxWidth;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final text = label;
    final hasLabel = text != null && text.isNotEmpty;
    final textWidget = hasLabel
        ? Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(
              compact
                  ? (selected ? accent : surface.inkSecondary)
                  : (selected ? surface.inkPrimary : surface.inkSecondary),
              size: compact ? 11.0 : 11.5,
              weight: (selected || compact)
                  ? FontWeight.w600
                  : FontWeight.w500,
            ),
          )
        : null;

    Widget pill = Semantics(
      button: true,
      selected: compact ? null : selected,
      label: semanticLabel ?? text ?? '',
      child: Material(
        color: selected
            ? accent.withValues(alpha: 0.16)
            : surface.cardSurface.withValues(alpha: compact ? 0.65 : 0.52),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          key: pillKey,
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Container(
            constraints: BoxConstraints(
              minWidth: compact && !hasLabel ? 34 : 0,
              minHeight: compact ? 30 : 32,
              maxWidth: maxWidth ?? double.infinity,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? (hasLabel ? 7.5 : 8) : 10,
              vertical: compact ? 4.5 : 5,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected
                    ? accent.withValues(alpha: compact ? 0.55 : 0.62)
                    : surface.hairlineBorder.withValues(alpha: 0.45),
                width: 0.75,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    key: iconKey,
                    size: compact ? 14 : 12.2,
                    color: selected
                        ? accent
                        : (compact ? surface.inkSecondary : surface.inkMuted),
                  ),
                  if (hasLabel) SizedBox(width: compact ? 3.5 : 4),
                ],
                if (textWidget != null)
                  if (maxWidth != null)
                    Flexible(child: textWidget)
                  else
                    textWidget,
                ...trailing,
              ],
            ),
          ),
        ),
      ),
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      pill = Tooltip(message: tooltip!, child: pill);
    }
    return pill;
  }
}

const Object _omit = Object();
