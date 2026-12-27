import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../home/home_session_models.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Canonical sentinel folder filter ID matching unfiled (Inbox) items.
const String kKnowledgeInboxFolderId = '__inbox__';

/// Legacy Home projection mode preserved for filter state compatibility.
enum KnowledgeHomeViewMode { recent, topics }

/// Dynamic Time filter windows projected over sessions without baking dates
/// into folder trees (`ADR 0016`).
enum KnowledgeTimeRange { all, today, thisWeek, thisMonth, earlier }

/// Human label for a [KnowledgeTimeRange] window.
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

/// Immutable Home filter state for folder scoping and multi-tag AND
/// intersection across both peer `Sessions` and `Knowledge` worlds.
@immutable
final class KnowledgeHomeFilterState {
  const KnowledgeHomeFilterState({
    this.viewMode = KnowledgeHomeViewMode.recent,
    this.timeRange = KnowledgeTimeRange.all,
    this.selectedFolderId,
    this.selectedTagOrAlias,
    this.activeTagIds = const <String>[],
  });

  final KnowledgeHomeViewMode viewMode;
  final KnowledgeTimeRange timeRange;
  final String? selectedFolderId;

  /// Legacy single-tag field kept for compatibility; merged into
  /// [effectiveTagIds] alongside [activeTagIds].
  final String? selectedTagOrAlias;

  /// Ordered canonical tag IDs fused into the Floating Tag Island (AND filter).
  final List<String> activeTagIds;

  /// Combined ordered list of active tag IDs / aliases (deduplicated).
  List<String> get effectiveTagIds {
    final result = <String>[];
    for (final raw in activeTagIds) {
      final clean = raw.trim();
      if (clean.isNotEmpty && !result.contains(clean)) {
        result.add(clean);
      }
    }
    final legacy = selectedTagOrAlias?.trim();
    if (legacy != null && legacy.isNotEmpty && !result.contains(legacy)) {
      result.add(legacy);
    }
    return List<String>.unmodifiable(result);
  }

  bool get hasTimeFilter => timeRange != KnowledgeTimeRange.all;

  bool get hasFolderFilter =>
      selectedFolderId != null && selectedFolderId!.trim().isNotEmpty;

  bool get hasTagFilter => effectiveTagIds.isNotEmpty;

  bool get hasNarrowingFilter =>
      hasTimeFilter || hasFolderFilter || hasTagFilter;

  /// Returns a new state with [tagId] appended to [activeTagIds] if absent.
  KnowledgeHomeFilterState withAddedTag(String tagId) {
    final clean = tagId.trim();
    if (clean.isEmpty) return this;
    final next = List<String>.of(effectiveTagIds);
    if (!next.contains(clean)) {
      next.add(clean);
    }
    return copyWith(
      activeTagIds: List<String>.unmodifiable(next),
      selectedTagOrAlias: null,
    );
  }

  /// Returns a new state with [tagId] removed from [activeTagIds].
  KnowledgeHomeFilterState withRemovedTag(String tagId) {
    final clean = tagId.trim();
    final next = effectiveTagIds
        .where((id) => id != clean)
        .toList(growable: false);
    return copyWith(
      activeTagIds: next,
      selectedTagOrAlias: null,
    );
  }

  /// Returns a new state with all active tag filters cleared.
  KnowledgeHomeFilterState clearedTags() => copyWith(
    activeTagIds: const <String>[],
    selectedTagOrAlias: null,
  );

  KnowledgeHomeFilterState copyWith({
    KnowledgeHomeViewMode? viewMode,
    KnowledgeTimeRange? timeRange,
    Object? selectedFolderId = _omit,
    Object? selectedTagOrAlias = _omit,
    List<String>? activeTagIds,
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
      activeTagIds: activeTagIds ?? this.activeTagIds,
    );
  }
}

/// Evaluates whether a session with [updatedAt] and optional [overlay] matches
/// [filter], applying folder scoping and multi-tag AND intersection with
/// transparent alias folding via [aliasResolver].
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

  if (filter.hasFolderFilter) {
    final targetFolder = filter.selectedFolderId!.trim();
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

  final activeTags = filter.effectiveTagIds;
  if (activeTags.isNotEmpty) {
    if (overlay == null || overlay.topicTags.isEmpty) return false;
    final resolvedOverlayTags = <String>{
      for (final t in overlay.topicTags) ...<String>[
        t,
        aliasResolver.resolveToCanonicalTagId(t),
      ],
    }..removeWhere((t) => t.isEmpty);

    for (final rawTag in activeTags) {
      final canonical = aliasResolver.resolveToCanonicalTagId(rawTag);
      final target = canonical.isNotEmpty ? canonical : rawTag;
      if (!resolvedOverlayTags.contains(target)) {
        return false;
      }
    }
  }

  return true;
}

/// Deprecated compatibility placeholder kept only so external test imports of
/// [KnowledgeHomeFilterBar] continue to compile cleanly after Home
/// de-materialization removed the 3 Material 3 chip rows from the reading
/// canvas.
@Deprecated(
  'Home filter chips were replaced by peer Worlds, Settings Constellation '
  'folder cluster, and FloatingTagIsland.',
)
final class KnowledgeHomeFilterBar extends StatelessWidget {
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
  Widget build(BuildContext context) => const SizedBox.shrink();
}

const Object _omit = Object();
