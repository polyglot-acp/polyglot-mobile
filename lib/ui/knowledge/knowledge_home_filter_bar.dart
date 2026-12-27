import 'package:flutter/foundation.dart' show immutable;
import 'package:polyglot_core/polyglot_core.dart';

/// Canonical sentinel folder filter ID matching unfiled (Inbox) items.
const String kKnowledgeInboxFolderId = '__inbox__';

/// Immutable Home filter state for folder scoping and multi-tag AND
/// intersection across both peer `Sessions` and `Knowledge` worlds.
@immutable
final class KnowledgeHomeFilterState {
  const KnowledgeHomeFilterState({
    this.selectedFolderId,
    this.activeTagIds = const <String>[],
  });

  final String? selectedFolderId;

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
    return List<String>.unmodifiable(result);
  }

  bool get hasFolderFilter =>
      selectedFolderId != null && selectedFolderId!.trim().isNotEmpty;

  bool get hasTagFilter => effectiveTagIds.isNotEmpty;

  bool get hasNarrowingFilter => hasFolderFilter || hasTagFilter;

  /// Returns a new state with [tagId] appended to [activeTagIds] if absent.
  KnowledgeHomeFilterState withAddedTag(String tagId) {
    final clean = tagId.trim();
    if (clean.isEmpty) return this;
    final next = List<String>.of(effectiveTagIds);
    if (!next.contains(clean)) {
      next.add(clean);
    }
    return copyWith(activeTagIds: List<String>.unmodifiable(next));
  }

  /// Returns a new state with [tagId] removed from [activeTagIds].
  KnowledgeHomeFilterState withRemovedTag(String tagId) {
    final clean = tagId.trim();
    final next = effectiveTagIds
        .where((id) => id != clean)
        .toList(growable: false);
    return copyWith(activeTagIds: next);
  }

  /// Returns a new state with all active tag filters cleared.
  KnowledgeHomeFilterState clearedTags() =>
      copyWith(activeTagIds: const <String>[]);

  KnowledgeHomeFilterState copyWith({
    Object? selectedFolderId = _omit,
    List<String>? activeTagIds,
  }) {
    return KnowledgeHomeFilterState(
      selectedFolderId: identical(selectedFolderId, _omit)
          ? this.selectedFolderId
          : selectedFolderId as String?,
      activeTagIds: activeTagIds ?? this.activeTagIds,
    );
  }
}

/// Evaluates whether a session with optional [overlay] matches [filter],
/// applying folder scoping and multi-tag AND intersection with transparent
/// alias folding via [aliasResolver].
bool matchesKnowledgeHomeFilter({
  required KnowledgeHomeFilterState filter,
  required DateTime? updatedAt,
  required SessionOverlay? overlay,
  required AliasResolver aliasResolver,
  DateTime? now,
}) {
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

const Object _omit = Object();
