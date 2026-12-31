import 'package:polyglot_core/polyglot_core.dart';

import 'local_session_record.dart';

/// Lightweight on-disk index entry for a persisted local session (Track B2).
///
/// Origin: Polyglot Mobile Track B2 cold-start memory optimization.
/// Stores header, preview, queue/branch indicators, and compact `configOptions`
/// metadata WITHOUT the multi-MB `entries` transcript array so cold start can
/// populate Home, `polyglot_list_sessions`, and Hub `node.inventory` in O(1)
/// memory while loading full session JSON on demand.
final class LocalSessionIndexEntry {
  const LocalSessionIndexEntry({
    this.schemaVersion = LocalSessionRecord.currentSchemaVersion,
    required this.sessionId,
    required this.agentId,
    this.projectId,
    this.workspacePath = '',
    this.title = '',
    this.customTitle,
    this.pinned = false,
    this.createdAt,
    this.updatedAt,
    this.seq = 0,
    this.entryCount = 0,
    this.cachedLatestPreview,
    this.bypassPermissions = false,
    this.isQueuePaused = false,
    this.queuePauseReason,
    this.hasQueuedPrompts = false,
    this.queuedPromptCount = 0,
    this.hasActiveSideBranches = false,
    this.activeBranchCount = 0,
    this.currentModelId,
    this.currentModelLabel,
    this.configOptions = const <Map<String, Object?>>[],
    this.fileSizeBytes = 0,
    this.fileModifiedMs = 0,
  });

  static const int currentIndexSchemaVersion = 1;

  final int schemaVersion;
  final String sessionId;
  final String agentId;
  final String? projectId;
  final String workspacePath;
  final String title;
  final String? customTitle;
  final bool pinned;
  final String? createdAt;
  final String? updatedAt;
  final int seq;
  final int entryCount;
  final String? cachedLatestPreview;
  final bool bypassPermissions;
  final bool isQueuePaused;
  final String? queuePauseReason;
  final bool hasQueuedPrompts;
  final int queuedPromptCount;
  final bool hasActiveSideBranches;
  final int activeBranchCount;
  final String? currentModelId;
  final String? currentModelLabel;
  final List<Map<String, Object?>> configOptions;
  final int fileSizeBytes;
  final int fileModifiedMs;

  /// Authoritative user-explicit title override when non-empty.
  String? get authoritativeCustomTitle {
    final trimmed = customTitle?.trim();
    return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  /// Display title reconciled against [customTitle] precedence.
  String get effectiveTitle => authoritativeCustomTitle ?? title;

  /// True when either [updatedAt] or [createdAt] holds a valid ISO-8601 timestamp.
  bool get hasAuthoritativeTimestamp {
    final raw = (updatedAt != null && updatedAt!.trim().isNotEmpty)
        ? updatedAt!.trim()
        : createdAt?.trim();
    return raw != null && raw.isNotEmpty && DateTime.tryParse(raw) != null;
  }

  DateTime sortTimestamp() {
    final raw = (updatedAt != null && updatedAt!.trim().isNotEmpty)
        ? updatedAt!.trim()
        : createdAt?.trim();
    if (raw != null && raw.isNotEmpty) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed.toUtc();
    }
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  /// Projects this lightweight index entry into a cold idle [HubRemoteSession]
  /// header for `localNode.sessions`, Home feed, and Relay Hub inventories.
  HubRemoteSession toHubRemoteSession({required String nodeId}) {
    final displayTitle = effectiveTitle.trim().isNotEmpty
        ? effectiveTitle.trim()
        : 'Session';
    return HubRemoteSession(
      id: sessionId,
      nodeId: nodeId,
      title: displayTitle,
      agentId: agentId,
      status: 'idle',
      workspacePath: workspacePath,
      projectId: projectId,
      hasWorkspace: workspacePath.trim().isNotEmpty,
      pinned: pinned,
      isActive: false,
      entryCount: entryCount,
      queuedPromptCount: queuedPromptCount,
      currentModelId: currentModelId,
      currentModelLabel: currentModelLabel,
      currentModeId: bypassPermissions ? 'bypass-permissions' : null,
      activeBranchCount: activeBranchCount,
      updatedAt: hasAuthoritativeTimestamp ? sortTimestamp() : null,
    );
  }

  /// Builds a [LocalSessionIndexEntry] from an in-memory [LocalSessionRecord],
  /// dropping the full transcript `entries` payload immediately.
  factory LocalSessionIndexEntry.fromRecord(
    LocalSessionRecord rec, {
    int fileSizeBytes = 0,
    int fileModifiedMs = 0,
  }) {
    var activeBranches = 0;
    for (final raw in rec.sideBranches) {
      final status = (raw['status'] as String?)?.trim().toLowerCase() ?? '';
      if (status.isEmpty || status == 'active') {
        activeBranches++;
      }
    }
    final model = _extractModelSummary(rec.configOptions);
    final queuedCount = rec.queuedPrompts.length;
    return LocalSessionIndexEntry(
      schemaVersion: rec.schemaVersion,
      sessionId: rec.sessionId,
      agentId: rec.agentId,
      projectId: rec.projectId,
      workspacePath: rec.workspacePath,
      title: rec.title,
      customTitle: rec.customTitle,
      pinned: rec.pinned,
      createdAt: rec.createdAt,
      updatedAt: rec.updatedAt,
      seq: rec.seq,
      entryCount: rec.entries.length,
      cachedLatestPreview: rec.cachedLatestPreview,
      bypassPermissions: rec.bypassPermissions,
      isQueuePaused: rec.isQueuePaused,
      queuePauseReason: rec.queuePauseReason,
      hasQueuedPrompts: queuedCount > 0,
      queuedPromptCount: queuedCount,
      hasActiveSideBranches: activeBranches > 0,
      activeBranchCount: activeBranches,
      currentModelId: model.id,
      currentModelLabel: model.label,
      configOptions: List<Map<String, Object?>>.unmodifiable(
        copyLocalSessionMapList(rec.configOptions),
      ),
      fileSizeBytes: fileSizeBytes,
      fileModifiedMs: fileModifiedMs,
    );
  }

  LocalSessionIndexEntry copyWith({
    int? schemaVersion,
    String? agentId,
    String? projectId,
    bool clearProjectId = false,
    String? workspacePath,
    String? title,
    String? customTitle,
    bool clearCustomTitle = false,
    bool? pinned,
    String? createdAt,
    String? updatedAt,
    int? seq,
    int? entryCount,
    String? cachedLatestPreview,
    bool clearCachedLatestPreview = false,
    bool? bypassPermissions,
    bool? isQueuePaused,
    String? queuePauseReason,
    bool clearQueuePauseReason = false,
    bool? hasQueuedPrompts,
    int? queuedPromptCount,
    bool? hasActiveSideBranches,
    int? activeBranchCount,
    String? currentModelId,
    String? currentModelLabel,
    List<Map<String, Object?>>? configOptions,
    int? fileSizeBytes,
    int? fileModifiedMs,
  }) => LocalSessionIndexEntry(
    schemaVersion: schemaVersion ?? this.schemaVersion,
    sessionId: sessionId,
    agentId: agentId ?? this.agentId,
    projectId: clearProjectId ? null : (projectId ?? this.projectId),
    workspacePath: workspacePath ?? this.workspacePath,
    title: title ?? this.title,
    customTitle: clearCustomTitle ? null : (customTitle ?? this.customTitle),
    pinned: pinned ?? this.pinned,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    seq: seq ?? this.seq,
    entryCount: entryCount ?? this.entryCount,
    cachedLatestPreview: clearCachedLatestPreview
        ? null
        : (cachedLatestPreview ?? this.cachedLatestPreview),
    bypassPermissions: bypassPermissions ?? this.bypassPermissions,
    isQueuePaused: isQueuePaused ?? this.isQueuePaused,
    queuePauseReason: clearQueuePauseReason
        ? null
        : (queuePauseReason ?? this.queuePauseReason),
    hasQueuedPrompts: hasQueuedPrompts ?? this.hasQueuedPrompts,
    queuedPromptCount: queuedPromptCount ?? this.queuedPromptCount,
    hasActiveSideBranches: hasActiveSideBranches ?? this.hasActiveSideBranches,
    activeBranchCount: activeBranchCount ?? this.activeBranchCount,
    currentModelId: currentModelId ?? this.currentModelId,
    currentModelLabel: currentModelLabel ?? this.currentModelLabel,
    configOptions: configOptions ?? this.configOptions,
    fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
    fileModifiedMs: fileModifiedMs ?? this.fileModifiedMs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'sessionId': sessionId,
    'agentId': agentId,
    'projectId': ?projectId,
    'workspacePath': workspacePath,
    'title': title,
    'customTitle': ?customTitle,
    'pinned': pinned,
    'createdAt': ?createdAt,
    'updatedAt': ?updatedAt,
    'seq': seq,
    'entryCount': entryCount,
    'cachedLatestPreview': ?cachedLatestPreview,
    'bypassPermissions': bypassPermissions,
    'isQueuePaused': isQueuePaused,
    'queuePauseReason': ?queuePauseReason,
    'hasQueuedPrompts': hasQueuedPrompts,
    'queuedPromptCount': queuedPromptCount,
    'hasActiveSideBranches': hasActiveSideBranches,
    'activeBranchCount': activeBranchCount,
    'currentModelId': ?currentModelId,
    'currentModelLabel': ?currentModelLabel,
    if (configOptions.isNotEmpty) 'configOptions': configOptions,
    'fileSizeBytes': fileSizeBytes,
    'fileModifiedMs': fileModifiedMs,
  };

  static LocalSessionIndexEntry? fromJson(Map<String, Object?> json) {
    final sessionId = (json['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return null;
    final configOptions = copyLocalSessionMapList(json['configOptions']);
    final fallbackModel = _extractModelSummary(configOptions);
    final rawQueuedCount = json['queuedPromptCount'] is num
        ? (json['queuedPromptCount']! as num).toInt()
        : (json['hasQueuedPrompts'] == true ? 1 : 0);
    final rawActiveBranches = json['activeBranchCount'] is num
        ? (json['activeBranchCount']! as num).toInt()
        : (json['hasActiveSideBranches'] == true ? 1 : 0);
    return LocalSessionIndexEntry(
      schemaVersion: json['schemaVersion'] is num
          ? (json['schemaVersion']! as num).toInt()
          : 1,
      sessionId: sessionId,
      agentId: (json['agentId'] as String?)?.trim() ?? '',
      projectId: json['projectId'] as String?,
      workspacePath: (json['workspacePath'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      customTitle: json['customTitle'] as String?,
      pinned: json['pinned'] == true,
      createdAt: json['createdAt'] as String?,
      updatedAt: json['updatedAt'] as String?,
      seq: json['seq'] is num ? (json['seq']! as num).toInt() : 0,
      entryCount: json['entryCount'] is num
          ? (json['entryCount']! as num).toInt()
          : 0,
      cachedLatestPreview: json['cachedLatestPreview'] as String?,
      bypassPermissions: json['bypassPermissions'] == true,
      isQueuePaused: json['isQueuePaused'] == true,
      queuePauseReason: json['queuePauseReason'] as String?,
      hasQueuedPrompts: json['hasQueuedPrompts'] == true || rawQueuedCount > 0,
      queuedPromptCount: rawQueuedCount,
      hasActiveSideBranches:
          json['hasActiveSideBranches'] == true || rawActiveBranches > 0,
      activeBranchCount: rawActiveBranches,
      currentModelId: (json['currentModelId'] as String?) ?? fallbackModel.id,
      currentModelLabel:
          (json['currentModelLabel'] as String?) ?? fallbackModel.label,
      configOptions: List<Map<String, Object?>>.unmodifiable(configOptions),
      fileSizeBytes: json['fileSizeBytes'] is num
          ? (json['fileSizeBytes']! as num).toInt()
          : 0,
      fileModifiedMs: json['fileModifiedMs'] is num
          ? (json['fileModifiedMs']! as num).toInt()
          : 0,
    );
  }

  static ({String? id, String? label}) _extractModelSummary(
    List<Map<String, Object?>> configOptions,
  ) {
    for (final opt in configOptions) {
      final category =
          (opt['category'] as String?)?.trim().toLowerCase() ?? '';
      final id = (opt['id'] as String?)?.trim().toLowerCase() ?? '';
      if (category != 'model' && id != 'model') continue;
      final currentValue = (opt['currentValue'] as String?)?.trim();
      if (currentValue == null || currentValue.isEmpty) {
        return (id: null, label: null);
      }
      String? label;
      final choices = opt['options'];
      if (choices is List) {
        for (final choice in choices) {
          if (choice is! Map) continue;
          final val = (choice['value'] as String?)?.trim();
          if (val == currentValue) {
            final rawLabel = ((choice['name'] ?? choice['label']) as String?)
                ?.trim();
            if (rawLabel != null && rawLabel.isNotEmpty) {
              label = rawLabel;
            }
            break;
          }
        }
      }
      return (id: currentValue, label: label ?? currentValue);
    }
    return (id: null, label: null);
  }
}
