import 'package:polyglot_core/polyglot_core.dart' show HostTurnMeta;

import 'tool_call_normalizer.dart';
import 'transcript_entry_lifecycle.dart';

/// Persisted on-device session snapshot matching `acpd-core`'s
/// `SessionHydrateRequest` wire contract for stateless 3-tier cold resume.
///
/// Origin: `polyglot-acpd` stateless-disk FFI engine (`session.hydrate`).
/// Stores raw `acpd-core` JSON maps for `entries`, `configOptions`, `plan`,
/// `availableCommands`, `providerAffinities`, `queuedPrompts`, and `usage` so
/// cold hydration round-trips losslessly without schema drift.
final class LocalSessionRecord {
  LocalSessionRecord({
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
    this.bypassPermissions = false,
    List<Map<String, Object?>>? entries,
    List<Map<String, Object?>>? plan,
    List<Map<String, Object?>>? configOptions,
    List<Map<String, Object?>>? availableCommands,
    Map<String, Object?>? providerAffinities,
    List<Map<String, Object?>>? sideBranches,
    List<Map<String, Object?>>? subagents,
    List<Map<String, Object?>>? queuedPrompts,
    this.isQueuePaused = false,
    this.queuePauseReason,
    this.usage,
    this.schemaVersion = currentSchemaVersion,
    String? cachedLatestPreview,
  }) : entries = entries ?? <Map<String, Object?>>[],
       plan = plan ?? <Map<String, Object?>>[],
       configOptions = configOptions ?? <Map<String, Object?>>[],
       availableCommands = availableCommands ?? <Map<String, Object?>>[],
       providerAffinities = providerAffinities ?? <String, Object?>{},
       sideBranches = sideBranches ?? <Map<String, Object?>>[],
       subagents = subagents ?? <Map<String, Object?>>[],
       queuedPrompts = queuedPrompts ?? <Map<String, Object?>>[],
       cachedLatestPreview =
           cachedLatestPreview ??
           extractLatestSessionPreviewFromMaps(
             entries ?? const <Map<String, Object?>>[],
           );

  static const int currentSchemaVersion = 2;

  int schemaVersion;
  String sessionId;
  String agentId;
  String? projectId;
  String workspacePath;
  String title;
  String? customTitle;
  bool pinned;
  String? createdAt;
  String? updatedAt;
  int seq;
  bool bypassPermissions;
  List<Map<String, Object?>> entries;
  List<Map<String, Object?>> plan;
  List<Map<String, Object?>> configOptions;
  List<Map<String, Object?>> availableCommands;
  Map<String, Object?> providerAffinities;
  List<Map<String, Object?>> sideBranches;
  List<Map<String, Object?>> subagents;
  List<Map<String, Object?>> queuedPrompts;
  bool isQueuePaused;
  String? queuePauseReason;
  Map<String, Object?>? usage;

  /// Transient in-memory cache of the latest human-readable message excerpt
  /// for Home directory previews (zero extra disk reads on startup or build).
  String? cachedLatestPreview;

  /// Recomputes [cachedLatestPreview] from the in-memory [entries] tail.
  void refreshLatestPreview() {
    cachedLatestPreview = extractLatestSessionPreviewFromMaps(entries);
  }

  /// Authoritative user-explicit title override when non-empty.
  String? get authoritativeCustomTitle {
    final trimmed = customTitle?.trim();
    return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  /// Display title reconciled against [customTitle] precedence.
  String get effectiveTitle => authoritativeCustomTitle ?? title;

  /// Applies non-authoritative `node.inventory` session header updates while
  /// preserving persisted user-owned fields (`customTitle`, `pinned`,
  /// `createdAt`, and non-empty `updatedAt`). Returns `true` if mutated.
  bool applyInventoryHeader(Map<String, Object?> map) {
    var changed = false;
    final nextTitle = (map['title'] as String?)?.trim();
    if (nextTitle != null &&
        nextTitle.isNotEmpty &&
        nextTitle != title &&
        authoritativeCustomTitle == null) {
      title = nextTitle;
      changed = true;
    }
    final nextAgentId = (map['agentId'] as String?)?.trim();
    if (nextAgentId != null && nextAgentId.isNotEmpty && nextAgentId != agentId) {
      agentId = nextAgentId;
      changed = true;
    }
    final ws = (map['workspacePath'] as String?)?.trim();
    if (ws != null && ws.isNotEmpty && ws != workspacePath) {
      workspacePath = ws;
      changed = true;
    }
    final nextProjectId = (map['projectId'] as String?)?.trim();
    if (nextProjectId != null &&
        nextProjectId.isNotEmpty &&
        nextProjectId != projectId) {
      projectId = nextProjectId;
      changed = true;
    }
    if (map['currentModeId'] == 'bypass-permissions' && !bypassPermissions) {
      bypassPermissions = true;
      changed = true;
    }
    final incomingUpdatedAt = (map['updatedAt'] as String?)?.trim();
    if ((updatedAt == null || updatedAt!.trim().isEmpty) &&
        incomingUpdatedAt != null &&
        incomingUpdatedAt.isNotEmpty) {
      updatedAt = incomingUpdatedAt;
      changed = true;
    }
    return changed;
  }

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

  /// Scans mainline [entries] and any [sideBranches] entries for the latest
  /// valid ISO-8601 `timestamp`.
  DateTime? latestTranscriptTimestamp() {
    DateTime? latest;
    void scan(Object? rawList) {
      if (rawList is! List) return;
      for (final item in rawList) {
        if (item is! Map) continue;
        final rawTs = item['timestamp'];
        if (rawTs is! String || rawTs.trim().isEmpty) continue;
        final parsed = DateTime.tryParse(rawTs.trim())?.toUtc();
        if (parsed != null && (latest == null || parsed.isAfter(latest!))) {
          latest = parsed;
        }
      }
    }

    scan(entries);
    for (final branch in sideBranches) {
      scan(branch['entries']);
    }
    return latest;
  }

  /// One-shot `schemaVersion: 1 -> 2` self-healing migration: recovers
  /// `updatedAt` from the latest transcript entry timestamp (or `createdAt`
  /// when no dated entries exist) to undo prior cold-start overwrites.
  bool migrateIfNeeded() {
    if (schemaVersion >= currentSchemaVersion) return false;
    final latestEntryTs = latestTranscriptTimestamp();
    if (latestEntryTs != null) {
      updatedAt = latestEntryTs.toUtc().toIso8601String();
    } else if (createdAt != null && createdAt!.trim().isNotEmpty) {
      updatedAt = createdAt!.trim();
    }
    schemaVersion = currentSchemaVersion;
    return true;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': currentSchemaVersion,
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
    'bypassPermissions': bypassPermissions,
    'entries': entries,
    'plan': plan,
    'configOptions': configOptions,
    'availableCommands': availableCommands,
    'providerAffinities': providerAffinities,
    if (sideBranches.isNotEmpty) 'sideBranches': sideBranches,
    if (subagents.isNotEmpty) 'subagents': subagents,
    'queuedPrompts': queuedPrompts,
    'isQueuePaused': isQueuePaused,
    'queuePauseReason': ?queuePauseReason,
    'usage': ?usage,
  };

  /// Builds the exact camelCase `session.hydrate` payload accepted by
  /// `acpd-core`'s `SessionHydrateRequest`, settling any in-flight streaming or
  /// tool entries left open when the previous process exited.
  Map<String, Object?> toHydratePayload() {
    final settledEntries = entries
        .map(_settleEntryForColdRestore)
        .toList(growable: false);
    final settledBranches = sideBranches
        .map((raw) {
          final copy = deepCopyLocalSessionMap(raw);
          final turnStatus =
              (copy['turnStatus'] as String?)?.trim().toLowerCase() ?? '';
          if (turnStatus == 'running') {
            copy['turnStatus'] = 'idle';
          }
          return copy;
        })
        .toList(growable: false);
    final settledSubagents = subagents
        .map((raw) {
          final copy = deepCopyLocalSessionMap(raw);
          final status = (copy['status'] as String?)?.trim().toLowerCase() ?? '';
          if (status == 'running') {
            copy['status'] = 'cancelled';
          }
          return copy;
        })
        .toList(growable: false);
    final hasQueued = queuedPrompts.isNotEmpty;
    final paused = hasQueued ? true : isQueuePaused;
    final pauseReason = paused
        ? ((queuePauseReason != null && queuePauseReason!.trim().isNotEmpty)
              ? queuePauseReason!.trim()
              : 'restored')
        : null;

    final settledUsage = usage != null
        ? settleUsageForTerminalState(deepCopyLocalSessionMap(usage!))
        : null;

    return <String, Object?>{
      'sessionId': sessionId,
      'agentId': agentId,
      if (projectId != null && projectId!.trim().isNotEmpty)
        'projectId': projectId!.trim(),
      'workspacePath': workspacePath,
      'title': title,
      if (customTitle != null && customTitle!.trim().isNotEmpty)
        'customTitle': customTitle!.trim(),
      'pinned': pinned,
      'entries': settledEntries,
      'plan': plan,
      'configOptions': configOptions,
      'availableCommands': availableCommands,
      'providerAffinities': providerAffinities,
      if (settledBranches.isNotEmpty) 'sideBranches': settledBranches,
      if (settledSubagents.isNotEmpty) 'subagents': settledSubagents,
      'initialSeq': seq,
      'bypassPermissions': bypassPermissions,
      'queuedPrompts': queuedPrompts,
      'isQueuePaused': paused,
      'queuePauseReason': ?pauseReason,
      if (createdAt != null && createdAt!.isNotEmpty) 'createdAt': createdAt,
      if (updatedAt != null && updatedAt!.isNotEmpty) 'updatedAt': updatedAt,
      'usage': ?settledUsage,
    };
  }

  static LocalSessionRecord? fromJson(Map<String, Object?> json) {
    final sessionId = (json['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return null;
    final agentId = (json['agentId'] as String?)?.trim() ?? '';
    final entries = copyLocalSessionMapList(json['entries']);
    for (final entry in entries) {
      normalizeRawToolCallEntryInPlace(entry);
    }
    final schemaVersion = json['schemaVersion'] is num
        ? (json['schemaVersion']! as num).toInt()
        : 1;
    return LocalSessionRecord(
      schemaVersion: schemaVersion,
      sessionId: sessionId,
      agentId: agentId,
      projectId: json['projectId'] as String?,
      workspacePath: (json['workspacePath'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      customTitle: json['customTitle'] as String?,
      pinned: json['pinned'] == true,
      createdAt: json['createdAt'] as String?,
      updatedAt: json['updatedAt'] as String?,
      seq: json['seq'] is num ? (json['seq']! as num).toInt() : 0,
      bypassPermissions: json['bypassPermissions'] == true,
      entries: entries,
      plan: copyLocalSessionMapList(json['plan']),
      configOptions: copyLocalSessionMapList(json['configOptions']),
      availableCommands: copyLocalSessionMapList(json['availableCommands']),
      providerAffinities: copyLocalSessionStringMap(json['providerAffinities']),
      sideBranches: copyLocalSessionMapList(json['sideBranches']),
      subagents: copyLocalSessionMapList(json['subagents']),
      queuedPrompts: copyLocalSessionMapList(json['queuedPrompts']),
      isQueuePaused: json['isQueuePaused'] == true,
      queuePauseReason: json['queuePauseReason'] as String?,
      usage: json['usage'] is Map
          ? copyLocalSessionStringMap(json['usage'])
          : null,
    );
  }

  static Map<String, Object?> _settleEntryForColdRestore(
    Map<String, Object?> raw,
  ) {
    final copy = deepCopyLocalSessionMap(raw);
    normalizeRawToolCallEntryInPlace(copy);
    settleRawTranscriptEntryInPlace(
      copy,
      mode: EntrySettleMode.coldRestore,
    );
    return copy;
  }
}

Map<String, Object?> copyLocalSessionStringMap(Object? raw) {
  if (raw is! Map) return <String, Object?>{};
  return deepCopyLocalSessionMap(raw.map((k, v) => MapEntry(k.toString(), v)));
}

List<Map<String, Object?>> copyLocalSessionMapList(Object? raw) {
  if (raw is! List) return <Map<String, Object?>>[];
  final out = <Map<String, Object?>>[];
  for (final item in raw) {
    if (item is Map) {
      out.add(
        deepCopyLocalSessionMap(item.map((k, v) => MapEntry(k.toString(), v))),
      );
    }
  }
  return out;
}

Map<String, Object?> deepCopyLocalSessionMap(Map<String, Object?> src) {
  final out = <String, Object?>{};
  for (final entry in src.entries) {
    out[entry.key] = deepCopyLocalSessionValue(entry.value);
  }
  return out;
}

Object? deepCopyLocalSessionValue(Object? value) {
  if (value is Map) {
    final out = <String, Object?>{};
    for (final entry in value.entries) {
      out[entry.key.toString()] = deepCopyLocalSessionValue(entry.value);
    }
    return out;
  }
  if (value is List) {
    return value.map(deepCopyLocalSessionValue).toList();
  }
  return value;
}

const Set<String> _kPreviewEntryTypes = <String>{
  'agent_message',
  'assistant_message',
  'assistant',
  'user_prompt',
  'user',
};

final RegExp _kPreviewHtmlTagRe = RegExp(r'<[^>]+>');
final RegExp _kPreviewMdLinkRe = RegExp(r'\[([^\]]+)\]\([^\)]+\)');
final RegExp _kPreviewMdDecorationRe = RegExp(r'[*_`~#]+');
final RegExp _kPreviewWhitespaceRe = RegExp(r'\s+');

/// Converts raw transcript text into a concise, single-paragraph editorial
/// excerpt suitable for Home previews (stripping voice footers, inline HTML
/// tags, Markdown syntax noise, and excess whitespace).
String? sanitizeSessionExcerpt(String? raw, {int maxChars = 140}) {
  if (raw == null || raw.isEmpty) return null;
  var text = raw;
  final voiceIdx = text.lastIndexOf('[Voice message attached:');
  if (voiceIdx >= 0) {
    text = text.substring(0, voiceIdx);
  }
  text = text
      .replaceAll(_kPreviewHtmlTagRe, ' ')
      .replaceAllMapped(_kPreviewMdLinkRe, (m) => m.group(1) ?? '')
      .replaceAll(_kPreviewMdDecorationRe, '')
      .replaceAll(RegExp(r'^\s*>\s*', multiLine: true), '')
      .replaceAll(_kPreviewWhitespaceRe, ' ')
      .trim();
  if (text.isEmpty) return null;
  if (text.length <= maxChars) return text;
  var cutIndex = maxChars - 1;
  if (cutIndex > 0 && _isHighSurrogate(text.codeUnitAt(cutIndex - 1))) {
    cutIndex--;
  }
  final cut = text.substring(0, cutIndex).trimRight();
  return '$cut…';
}

bool _isHighSurrogate(int codeUnit) => codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

/// Scans an in-memory local session entry list from newest to oldest and
/// returns the sanitized preview text of the latest user or assistant message.
String? extractLatestSessionPreviewFromMaps(
  List<Map<String, Object?>> entries, {
  int maxChars = 140,
}) {
  for (var i = entries.length - 1; i >= 0; i--) {
    final entry = entries[i];
    if (HostTurnMeta.tryFromJson(entry['turnMeta'])?.isHost == true) {
      continue;
    }
    final type = (entry['type'] as String?)?.trim() ?? '';
    if (!_kPreviewEntryTypes.contains(type)) continue;
    final rawText = entry['text'] as String?;
    final excerpt = sanitizeSessionExcerpt(rawText, maxChars: maxChars);
    if (excerpt != null) return excerpt;
  }
  return null;
}

/// Applies a raw `tool_call_patch` delta op onto a mutable raw entry map.
void applyRawToolCallPatchInPlace(
  Map<String, Object?> cur,
  Map<String, Object?> op,
) {
  if (op['title'] is String) cur['title'] = op['title'];
  if (op['kind'] is String) cur['kind'] = op['kind'];
  if (op['status'] is String) cur['status'] = op['status'];
  if (op['command'] is String &&
      (op['command']! as String).trim().isNotEmpty) {
    cur['command'] = (op['command']! as String).trim();
  }
  if (op['locations'] is List) {
    cur['locations'] = copyLocalSessionMapList(op['locations']);
  }
  if (op['content'] is List) {
    cur['content'] = copyLocalSessionMapList(op['content']);
  }
  if (op.containsKey('rawInput') && op['rawInput'] != null) {
    cur['rawInput'] = deepCopyLocalSessionValue(op['rawInput']);
  }
  if (op['output'] is String && (op['output']! as String).isNotEmpty) {
    cur['output'] = op['output'];
  }
  if (op.containsKey('rawOutput') && op['rawOutput'] != null) {
    cur['rawOutput'] = deepCopyLocalSessionValue(op['rawOutput']);
  } else if (op['terminalOutputDelta'] is String &&
      (op['terminalOutputDelta']! as String).isNotEmpty) {
    final delta = op['terminalOutputDelta']! as String;
    final prev = cur['rawOutput'] is String ? cur['rawOutput']! as String : '';
    cur['rawOutput'] = '$prev$delta';
    final prevOut = cur['output'] is String ? cur['output']! as String : '';
    cur['output'] = '$prevOut$delta';
  }
  normalizeRawToolCallEntryInPlace(
    cur,
    preferDerivedCommand:
        op.containsKey('rawInput') || op.containsKey('content'),
    preferDerivedOutput:
        op.containsKey('rawOutput') || op.containsKey('content'),
  );
}

/// Returns `true` when [nextBranches] contains a branch that newly transitioned
/// to `status == 'landed'` or received a new `summaryEntryId` relative to
/// [prevBranches] (used to flush local session persistence immediately on
/// branch land while debouncing high-frequency `running`/`idle` churn).
bool hasNewlyLandedRawBranch(
  List<Map<String, Object?>> prevBranches,
  List<Map<String, Object?>> nextBranches,
) {
  if (nextBranches.isEmpty) return false;
  final prevById = <String, Map<String, Object?>>{};
  for (final raw in prevBranches) {
    final id = (raw['branchId'] as String?)?.trim() ?? '';
    if (id.isNotEmpty) prevById[id] = raw;
  }
  for (final raw in nextBranches) {
    final status = (raw['status'] as String?)?.trim().toLowerCase() ?? '';
    if (status != 'landed') continue;
    final id = (raw['branchId'] as String?)?.trim() ?? '';
    final prev = prevById[id];
    if (prev == null) return true;
    final prevStatus = (prev['status'] as String?)?.trim().toLowerCase() ?? '';
    if (prevStatus != 'landed') return true;
    final nextSummary = (raw['summaryEntryId'] as String?)?.trim() ?? '';
    final prevSummary = (prev['summaryEntryId'] as String?)?.trim() ?? '';
    if (nextSummary.isNotEmpty && nextSummary != prevSummary) return true;
  }
  return false;
}
