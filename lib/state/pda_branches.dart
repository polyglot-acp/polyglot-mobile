import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

/// Immutable PDA mirror of an ADR 0007 `SideBranchRecord` emitted by
/// `acpd-core` inside `session.snapshot`, `session.delta`
/// (`side_branches_replace`), and `session.branch.broadcast.result`.
@immutable
final class PdaSideBranch {
  const PdaSideBranch({
    required this.branchId,
    required this.anchorEntryId,
    required this.agentProfileId,
    this.status = 'active',
    this.mainlineEpoch = 0,
    this.title,
    this.summaryEntryId,
    this.mergeGroupId,
    this.returnPolicy,
    this.landedBy,
    this.turnStatus,
    this.hasUnlandedUpdates = false,
    this.createdAt,
    this.updatedAt,
  });

  final String branchId;
  final String anchorEntryId;
  final String agentProfileId;
  final String status;
  final int mainlineEpoch;
  final String? title;
  final String? summaryEntryId;
  final String? mergeGroupId;
  final String? returnPolicy;
  final String? landedBy;
  final String? turnStatus;
  final bool hasUnlandedUpdates;
  final String? createdAt;
  final String? updatedAt;

  bool get isActive => status == 'active';
  bool get isLanded => status == 'landed';
  bool get isDetached => status == 'detached';
  bool get isRunning => turnStatus == 'running';
  bool get isError => turnStatus == 'error';

  /// Compact user-facing label for branch track tabs and action sheets.
  String get displayLabel {
    final cleanTitle = title?.trim() ?? '';
    if (cleanTitle.isNotEmpty) return cleanTitle;
    final cleanAgent = agentProfileId.trim();
    if (cleanAgent.isNotEmpty) return cleanAgent;
    return branchId.length > 8 ? branchId.substring(0, 8) : branchId;
  }

  PdaSideBranch copyWith({
    String? status,
    String? title,
    String? summaryEntryId,
    String? turnStatus,
    bool? hasUnlandedUpdates,
    String? updatedAt,
  }) => PdaSideBranch(
    branchId: branchId,
    anchorEntryId: anchorEntryId,
    agentProfileId: agentProfileId,
    status: status ?? this.status,
    mainlineEpoch: mainlineEpoch,
    title: title ?? this.title,
    summaryEntryId: summaryEntryId ?? this.summaryEntryId,
    mergeGroupId: mergeGroupId,
    returnPolicy: returnPolicy,
    landedBy: landedBy,
    turnStatus: turnStatus ?? this.turnStatus,
    hasUnlandedUpdates: hasUnlandedUpdates ?? this.hasUnlandedUpdates,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdaSideBranch &&
        branchId == other.branchId &&
        anchorEntryId == other.anchorEntryId &&
        agentProfileId == other.agentProfileId &&
        status == other.status &&
        mainlineEpoch == other.mainlineEpoch &&
        title == other.title &&
        summaryEntryId == other.summaryEntryId &&
        mergeGroupId == other.mergeGroupId &&
        returnPolicy == other.returnPolicy &&
        landedBy == other.landedBy &&
        turnStatus == other.turnStatus &&
        hasUnlandedUpdates == other.hasUnlandedUpdates &&
        createdAt == other.createdAt &&
        updatedAt == other.updatedAt;
  }

  @override
  int get hashCode => Object.hash(
    branchId,
    anchorEntryId,
    agentProfileId,
    status,
    mainlineEpoch,
    title,
    summaryEntryId,
    mergeGroupId,
    returnPolicy,
    landedBy,
    turnStatus,
    hasUnlandedUpdates,
    createdAt,
    updatedAt,
  );

  factory PdaSideBranch.fromJson(Map<String, Object?> json) => PdaSideBranch(
    branchId: (json['branchId'] as String?)?.trim() ?? '',
    anchorEntryId: (json['anchorEntryId'] as String?)?.trim() ?? '',
    agentProfileId: (json['agentProfileId'] as String?)?.trim() ?? '',
    status: (json['status'] as String?)?.trim().isNotEmpty == true
        ? (json['status']! as String).trim()
        : 'active',
    mainlineEpoch: json['mainlineEpoch'] is num
        ? (json['mainlineEpoch']! as num).toInt()
        : 0,
    title: json['title'] as String?,
    summaryEntryId: json['summaryEntryId'] as String?,
    mergeGroupId: json['mergeGroupId'] as String?,
    returnPolicy: json['returnPolicy'] as String?,
    landedBy: json['landedBy'] as String?,
    turnStatus: json['turnStatus'] as String?,
    hasUnlandedUpdates: json['hasUnlandedUpdates'] == true,
    createdAt: json['createdAt'] as String?,
    updatedAt: json['updatedAt'] as String?,
  );

  static List<PdaSideBranch> listFromJson(Object? raw) {
    if (raw is! List) return const <PdaSideBranch>[];
    final out = <PdaSideBranch>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final parsed = PdaSideBranch.fromJson(
        item.map((k, v) => MapEntry(k.toString(), v)),
      );
      if (parsed.branchId.isNotEmpty) {
        out.add(parsed);
      }
    }
    return List<PdaSideBranch>.unmodifiable(out);
  }
}

/// Target specification for one parallel side branch spawned via ADR 0007
/// `session.branch.broadcast`.
@immutable
final class PdaBranchTargetSpec {
  const PdaBranchTargetSpec({
    required this.agentProfileId,
    this.title,
    this.bypassPermissions = false,
    this.configOverrides = const <String, String>{},
  });

  final String agentProfileId;
  final String? title;
  final bool bypassPermissions;
  final Map<String, String> configOverrides;

  String get displayLabel {
    final cleanTitle = title?.trim() ?? '';
    if (cleanTitle.isNotEmpty) return cleanTitle;
    final model = configOverrides['model']?.trim() ?? '';
    if (model.isNotEmpty) return '$agentProfileId · $model';
    return agentProfileId;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'agentProfileId': agentProfileId,
    if (title != null && title!.trim().isNotEmpty) 'title': title!.trim(),
    if (bypassPermissions) 'bypassPermissions': true,
    if (configOverrides.isNotEmpty) 'configOverrides': configOverrides,
  };
}

/// Normalizes a raw `branchId` string so `null`, empty, and whitespace-only
/// values all map cleanly to `null` (mainline), while non-empty IDs are
/// trimmed.
String? normalizeBranchId(String? raw) {
  final trimmed = raw?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

/// Filters transcript entries for either the session mainline (`activeBranchId == null`)
/// or a specific ADR 0007 side branch (`activeBranchId != null`), hiding
/// detached reset history.
List<HubRemoteTranscriptEntry> filterEntriesForBranch(
  List<HubRemoteTranscriptEntry> entries, {
  String? activeBranchId,
}) {
  final target = normalizeBranchId(activeBranchId);
  if (target == null) {
    return entries
        .where(
          (e) =>
              !e.detached &&
              normalizeBranchId(e.branchId) == null &&
              normalizeBranchId(e.subagentId) == null,
        )
        .toList(growable: false);
  }
  return entries
      .where(
        (e) =>
            !e.detached &&
            normalizeBranchId(e.branchId) == target &&
            normalizeBranchId(e.subagentId) == null,
      )
      .toList(growable: false);
}

/// Filters non-detached transcript entries attributed to [subagentId].
List<HubRemoteTranscriptEntry> filterEntriesForSubagent(
  List<HubRemoteTranscriptEntry> entries,
  String subagentId,
) {
  final target = normalizeBranchId(subagentId);
  if (target == null) return const <HubRemoteTranscriptEntry>[];
  return entries
      .where((e) => !e.detached && normalizeBranchId(e.subagentId) == target)
      .toList(growable: false);
}

/// Returns `true` when an anchor's inline side-branch strip should be rendered.
///
/// Mirrors Desktop ADR 0007 v2's zero-double-vision rule: once every
/// non-detached branch at an anchor is `landed` and has no unlanded follow-up
/// updates, its content already lives on the mainline, so the inline branch
/// strip auto-collapses out of the way.
bool shouldShowAnchorBranchStrip(List<PdaSideBranch> branches) {
  final visible = branches.where((b) => !b.isDetached);
  if (visible.isEmpty) return false;
  return visible.any((b) => !b.isLanded || b.hasUnlandedUpdates);
}

/// Groups visible ADR 0007 side branches by their `anchorEntryId` in
/// chronological order, omitting anchors that should auto-collapse under
/// [shouldShowAnchorBranchStrip].
Map<String, List<PdaSideBranch>> groupSideBranchesByAnchor(
  List<PdaSideBranch> branches,
) {
  final raw = <String, List<PdaSideBranch>>{};
  for (final branch in branches) {
    if (branch.isDetached) continue;
    final key = branch.anchorEntryId.trim();
    raw.putIfAbsent(key, () => <PdaSideBranch>[]).add(branch);
  }
  final out = <String, List<PdaSideBranch>>{};
  for (final entry in raw.entries) {
    if (shouldShowAnchorBranchStrip(entry.value)) {
      out[entry.key] = List<PdaSideBranch>.unmodifiable(entry.value);
    }
  }
  return out;
}
