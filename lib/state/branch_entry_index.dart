import 'package:polyglot_core/polyglot_core.dart';

import 'pda_branches.dart';

/// Incremental per-`branchId` transcript entry index for a single session.
///
/// Maintains an immutable `Map<String, List<HubRemoteTranscriptEntry>>` of
/// non-detached side-branch entries keyed by normalized `branchId`. Mutations
/// replace **only** the `List` reference for affected branch IDs so unchanged
/// sibling branches retain `identical()` list references for zero-rebuild UI
/// isolation.
final class BranchEntryIndex {
  Map<String, List<HubRemoteTranscriptEntry>> _byBranch =
      const <String, List<HubRemoteTranscriptEntry>>{};

  /// Unmodifiable map of `branchId -> entries`. Map reference only changes when
  /// at least one branch bucket changes.
  Map<String, List<HubRemoteTranscriptEntry>> get entriesByBranch => _byBranch;

  /// Returns the cached immutable entry list for [branchId] in $O(1)$.
  List<HubRemoteTranscriptEntry> entriesFor(String branchId) {
    final normalized = normalizeBranchId(branchId);
    if (normalized == null) return const <HubRemoteTranscriptEntry>[];
    return _byBranch[normalized] ?? const <HubRemoteTranscriptEntry>[];
  }

  /// Rebuilds the index from a full entry list while preserving `identical()`
  /// list references for every branch whose entries did not change.
  void replaceAll(List<HubRemoteTranscriptEntry> allEntries) {
    final grouped = <String, List<HubRemoteTranscriptEntry>>{};
    for (final entry in allEntries) {
      if (entry.detached) continue;
      final branchId = normalizeBranchId(entry.branchId);
      if (branchId == null) continue;
      (grouped[branchId] ??= <HubRemoteTranscriptEntry>[]).add(entry);
    }

    if (grouped.isEmpty) {
      if (_byBranch.isNotEmpty) {
        _byBranch = const <String, List<HubRemoteTranscriptEntry>>{};
      }
      return;
    }

    final prev = _byBranch;
    var anyChanged = grouped.length != prev.length;
    final next = <String, List<HubRemoteTranscriptEntry>>{};
    for (final kv in grouped.entries) {
      final oldList = prev[kv.key];
      if (oldList != null && _listIdentical(oldList, kv.value)) {
        next[kv.key] = oldList;
      } else {
        next[kv.key] = List<HubRemoteTranscriptEntry>.unmodifiable(kv.value);
        anyChanged = true;
      }
    }
    if (anyChanged) {
      _byBranch = Map<String, List<HubRemoteTranscriptEntry>>.unmodifiable(
        next,
      );
    }
  }

  /// Begins a staged delta mutation batch against the current index.
  BranchEntryDeltaStage beginDelta() => BranchEntryDeltaStage._(this);

  void _commitStage(Map<String, List<HubRemoteTranscriptEntry>> staged) {
    if (staged.isEmpty) return;
    final next = Map<String, List<HubRemoteTranscriptEntry>>.of(_byBranch);
    var anyChanged = false;
    for (final kv in staged.entries) {
      final oldList = _byBranch[kv.key];
      if (kv.value.isEmpty) {
        if (next.remove(kv.key) != null) {
          anyChanged = true;
        }
      } else if (oldList == null || !_listIdentical(oldList, kv.value)) {
        next[kv.key] = List<HubRemoteTranscriptEntry>.unmodifiable(kv.value);
        anyChanged = true;
      }
    }
    if (anyChanged) {
      _byBranch = next.isEmpty
          ? const <String, List<HubRemoteTranscriptEntry>>{}
          : Map<String, List<HubRemoteTranscriptEntry>>.unmodifiable(next);
    }
  }

  static bool _listIdentical(
    List<HubRemoteTranscriptEntry> a,
    List<HubRemoteTranscriptEntry> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }
}

/// Staged incremental mutations applied to a single [BranchEntryIndex] during
/// one `session.delta` pass. Only touched branch buckets are copied.
final class BranchEntryDeltaStage {
  BranchEntryDeltaStage._(this._owner);

  final BranchEntryIndex _owner;
  final Map<String, List<HubRemoteTranscriptEntry>> _staged =
      <String, List<HubRemoteTranscriptEntry>>{};

  List<HubRemoteTranscriptEntry> _mutableBucket(String branchId) =>
      _staged.putIfAbsent(
        branchId,
        () => List<HubRemoteTranscriptEntry>.of(
          _owner._byBranch[branchId] ?? const <HubRemoteTranscriptEntry>[],
        ),
      );

  /// Records a newly appended or updated entry. If [previous] belonged to a
  /// different branch (or became detached), removes it from its old bucket.
  void upsert(
    HubRemoteTranscriptEntry next, {
    HubRemoteTranscriptEntry? previous,
  }) {
    final prevBranch = previous != null && !previous.detached
        ? normalizeBranchId(previous.branchId)
        : null;
    final nextBranch = next.detached ? null : normalizeBranchId(next.branchId);

    if (prevBranch != null && prevBranch != nextBranch) {
      _removeById(prevBranch, previous!.id);
    }
    if (nextBranch == null) return;

    final bucket = _mutableBucket(nextBranch);
    if (next.id.isNotEmpty) {
      for (var i = bucket.length - 1; i >= 0; i--) {
        if (bucket[i].id == next.id) {
          bucket[i] = next;
          return;
        }
      }
    }
    bucket.add(next);
  }

  void _removeById(String branchId, String entryId) {
    if (entryId.isEmpty) return;
    final normalized = normalizeBranchId(branchId);
    if (normalized == null) return;
    if (!_staged.containsKey(normalized) &&
        !_owner._byBranch.containsKey(normalized)) {
      return;
    }
    final bucket = _mutableBucket(normalized);
    bucket.removeWhere((e) => e.id == entryId);
  }

  /// Commits all staged mutations back to the owning [BranchEntryIndex].
  void commit() => _owner._commitStage(_staged);
}
