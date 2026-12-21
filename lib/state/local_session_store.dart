import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_diagnostics_log.dart';

/// Debounce window for coalescing rapid streaming `text_append` writes before
/// atomically flushing a local session JSON file to disk.
const Duration kLocalSessionFlushDebounce = Duration(milliseconds: 500);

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
    List<Map<String, Object?>>? queuedPrompts,
    this.isQueuePaused = false,
    this.queuePauseReason,
    this.usage,
  }) : entries = entries ?? <Map<String, Object?>>[],
       plan = plan ?? <Map<String, Object?>>[],
       configOptions = configOptions ?? <Map<String, Object?>>[],
       availableCommands = availableCommands ?? <Map<String, Object?>>[],
       providerAffinities = providerAffinities ?? <String, Object?>{},
       sideBranches = sideBranches ?? <Map<String, Object?>>[],
       queuedPrompts = queuedPrompts ?? <Map<String, Object?>>[];

  static const int currentSchemaVersion = 1;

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
  List<Map<String, Object?>> queuedPrompts;
  bool isQueuePaused;
  String? queuePauseReason;
  Map<String, Object?>? usage;

  DateTime sortTimestamp() {
    final raw = updatedAt ?? createdAt;
    if (raw != null && raw.isNotEmpty) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed.toUtc();
    }
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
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
    final hasQueued = queuedPrompts.isNotEmpty;
    final paused = hasQueued ? true : isQueuePaused;
    final pauseReason = paused
        ? ((queuePauseReason != null && queuePauseReason!.trim().isNotEmpty)
              ? queuePauseReason!.trim()
              : 'restored')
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
      if (sideBranches.isNotEmpty) 'sideBranches': sideBranches,
      'initialSeq': seq,
      'bypassPermissions': bypassPermissions,
      'queuedPrompts': queuedPrompts,
      'isQueuePaused': paused,
      'queuePauseReason': ?pauseReason,
      if (createdAt != null && createdAt!.isNotEmpty) 'createdAt': createdAt,
      if (updatedAt != null && updatedAt!.isNotEmpty) 'updatedAt': updatedAt,
      'usage': ?usage,
    };
  }

  static LocalSessionRecord? fromJson(Map<String, Object?> json) {
    final sessionId = (json['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return null;
    final agentId = (json['agentId'] as String?)?.trim() ?? '';
    return LocalSessionRecord(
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
      entries: _copyMapList(json['entries']),
      plan: _copyMapList(json['plan']),
      configOptions: _copyMapList(json['configOptions']),
      availableCommands: _copyMapList(json['availableCommands']),
      providerAffinities: _copyStringMap(json['providerAffinities']),
      sideBranches: _copyMapList(json['sideBranches']),
      queuedPrompts: _copyMapList(json['queuedPrompts']),
      isQueuePaused: json['isQueuePaused'] == true,
      queuePauseReason: json['queuePauseReason'] as String?,
      usage: json['usage'] is Map
          ? _copyStringMap(json['usage'])
          : null,
    );
  }

  static Map<String, Object?> _settleEntryForColdRestore(
    Map<String, Object?> raw,
  ) {
    final copy = _deepCopyMap(raw);
    final type = (copy['type'] as String?) ?? '';
    if (type == 'assistant_message' || type == 'agent_message') {
      if (copy['isStreaming'] == true) {
        copy['isStreaming'] = false;
      }
    } else if (type == 'local_shell' || type == 'shell_command') {
      if (copy['isRunning'] == true) {
        copy['isRunning'] = false;
      }
    } else if (type == 'tool_call') {
      final status = (copy['status'] as String?) ?? '';
      if (status == 'in_progress' || status == 'pending') {
        copy['status'] = 'failed';
      }
    }
    return copy;
  }
}

/// Event-driven atomic JSON persistence store for on-device local sessions.
///
/// Writes one file per session under `<sessionsDir>/<safeSessionId>.json`.
/// Streaming `text_append` chunks coalesce behind a single cancellable
/// per-session debounce timer; snapshots, affinity updates, queue changes,
/// turn completions, backgrounding, and disposal flush immediately.
final class LocalSessionStore {
  LocalSessionStore({
    String? sessionsDir,
    this.flushDebounce = kLocalSessionFlushDebounce,
  }) : _sessionsDir = sessionsDir ?? '';

  static const String _providerConfigCacheFileName =
      'provider_config_cache.json';

  final Duration flushDebounce;

  String _sessionsDir;
  final Map<String, LocalSessionRecord> _records =
      <String, LocalSessionRecord>{};
  final Map<String, List<Map<String, Object?>>> _providerConfigCache =
      <String, List<Map<String, Object?>>>{};
  final Set<String> _dirtyIds = <String>{};
  final Map<String, Timer> _flushTimers = <String, Timer>{};
  bool _disposed = false;

  String get sessionsDir => _sessionsDir;

  Map<String, LocalSessionRecord> get records =>
      Map<String, LocalSessionRecord>.unmodifiable(_records);

  /// Configures the backing directory (e.g. `<supportDir>/local_sessions`).
  void configureDirectory(String sessionsDir) {
    _sessionsDir = sessionsDir.trim();
    _loadProviderConfigCache();
  }

  /// Returns a deep copy of the most recently observed ACP `configOptions`
  /// (models, reasoning levels, modes) for [agentId], or an empty list if none
  /// have been cached yet.
  List<Map<String, Object?>> cachedConfigOptionsForAgent(String agentId) {
    final cleanId = agentId.trim();
    if (cleanId.isEmpty) return const <Map<String, Object?>>[];
    final cached = _providerConfigCache[cleanId];
    if (cached != null && cached.isNotEmpty) {
      return _copyMapList(cached);
    }
    // Fallback to newest loaded session record for the same provider.
    LocalSessionRecord? newest;
    for (final rec in _records.values) {
      if (rec.agentId.trim() != cleanId || rec.configOptions.isEmpty) continue;
      if (newest == null ||
          rec.sortTimestamp().isAfter(newest.sortTimestamp())) {
        newest = rec;
      }
    }
    if (newest == null) return const <Map<String, Object?>>[];
    return _copyMapList(newest.configOptions);
  }

  void _cacheProviderConfigOptions(
    String agentId,
    List<Map<String, Object?>> configOptions,
  ) {
    final cleanId = agentId.trim();
    if (_disposed || cleanId.isEmpty || configOptions.isEmpty) return;
    _providerConfigCache[cleanId] = _copyMapList(configOptions);
    _writeProviderConfigCacheSync();
  }

  void _loadProviderConfigCache() {
    if (_sessionsDir.isEmpty) return;
    final file = File(p.join(_sessionsDir, _providerConfigCacheFileName));
    if (!file.existsSync()) return;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<Object?, Object?>) return;
      for (final entry in decoded.entries) {
        final agentId = entry.key.toString().trim();
        if (agentId.isEmpty) continue;
        final list = _copyMapList(entry.value);
        if (list.isNotEmpty) {
          _providerConfigCache[agentId] = list;
        }
      }
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Skipped unreadable $_providerConfigCacheFileName: $err',
      );
    }
  }

  void _writeProviderConfigCacheSync() {
    if (_sessionsDir.isEmpty || _providerConfigCache.isEmpty) return;
    try {
      final dir = Directory(_sessionsDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final target = File(p.join(_sessionsDir, _providerConfigCacheFileName));
      final tmp = File('${target.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(_providerConfigCache), flush: true);
      try {
        tmp.renameSync(target.path);
      } on FileSystemException {
        if (target.existsSync()) {
          target.deleteSync();
        }
        tmp.renameSync(target.path);
      }
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Failed persisting $_providerConfigCacheFileName: $err',
      );
    }
  }

  /// Computes a path-traversal-safe filename for [sessionId].
  static String safeFileNameForSession(String sessionId) {
    final trimmed = sessionId.trim();
    final safe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$');
    if (safe.hasMatch(trimmed) && !trimmed.contains('..')) {
      return '$trimmed.json';
    }
    final digest = sha256.convert(utf8.encode(trimmed)).toString();
    return 'sess_${digest.substring(0, 24)}.json';
  }

  /// Loads all persisted session records from disk, sorted newest-first.
  List<LocalSessionRecord> loadAll() {
    if (_sessionsDir.isEmpty) return const <LocalSessionRecord>[];
    final dir = Directory(_sessionsDir);
    if (!dir.existsSync()) return const <LocalSessionRecord>[];

    _loadProviderConfigCache();
    final loaded = <LocalSessionRecord>[];
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.endsWith('.json') || name == _providerConfigCacheFileName) {
        continue;
      }
      try {
        final raw = entity.readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is! Map<Object?, Object?>) continue;
        final rec = LocalSessionRecord.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (rec == null || rec.sessionId.isEmpty) continue;
        _records[rec.sessionId] = rec;
        loaded.add(rec);
      } catch (err) {
        PdaDiagnosticsLog.instance.warn(
          'local',
          'Skipped unreadable local session file $name: $err',
        );
      }
    }

    loaded.sort((a, b) => b.sortTimestamp().compareTo(a.sortTimestamp()));
    var seededCache = false;
    for (final rec in loaded) {
      final agentId = rec.agentId.trim();
      if (agentId.isNotEmpty &&
          rec.configOptions.isNotEmpty &&
          !_providerConfigCache.containsKey(agentId)) {
        _providerConfigCache[agentId] = _copyMapList(rec.configOptions);
        seededCache = true;
      }
    }
    if (seededCache) {
      _writeProviderConfigCacheSync();
    }
    return List<LocalSessionRecord>.unmodifiable(loaded);
  }

  /// Persists a freshly created local session immediately so even empty
  /// sessions survive app restarts.
  void recordCreatedSession(
    HubRemoteSession session, {
    bool bypassPermissions = false,
    List<Map<String, Object?>> configOptions = const <Map<String, Object?>>[],
  }) {
    if (_disposed || session.id.isEmpty) return;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existing = _records[session.id];
    if (existing != null) {
      if (session.title.trim().isNotEmpty) {
        existing.title = session.title.trim();
      }
      if (session.agentId.trim().isNotEmpty) {
        existing.agentId = session.agentId.trim();
      }
      if (session.workspacePath.trim().isNotEmpty) {
        existing.workspacePath = session.workspacePath.trim();
      }
      if (session.projectId != null && session.projectId!.trim().isNotEmpty) {
        existing.projectId = session.projectId!.trim();
      }
      if (bypassPermissions) {
        existing.bypassPermissions = true;
      }
      if (configOptions.isNotEmpty && existing.configOptions.isEmpty) {
        existing.configOptions = _copyMapList(configOptions);
      }
      existing.updatedAt = nowIso;
    } else {
      _records[session.id] = LocalSessionRecord(
        sessionId: session.id,
        agentId: session.agentId,
        projectId: session.projectId,
        workspacePath: session.workspacePath,
        title: session.title,
        createdAt: session.updatedAt?.toUtc().toIso8601String() ?? nowIso,
        updatedAt: session.updatedAt?.toUtc().toIso8601String() ?? nowIso,
        bypassPermissions: bypassPermissions,
        configOptions: _copyMapList(configOptions),
      );
    }
    _markDirtyAndFlush(session.id, immediate: true);
  }

  /// Persists an updated config option override (especially permission mode /
  /// `bypass-permissions`) immediately.
  void recordConfigOverride(
    String sessionId, {
    required String configId,
    required String value,
  }) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId];
    if (rec == null) return;
    final lower = configId.toLowerCase();
    if (lower == 'mode' ||
        lower == 'permission_mode' ||
        lower.contains('permission')) {
      rec.bypassPermissions = value == 'bypass-permissions';
    }
    for (final opt in rec.configOptions) {
      if (opt['id'] == configId) {
        opt['currentValue'] = value;
      }
    }
    rec.updatedAt = DateTime.now().toUtc().toIso8601String();
    _markDirtyAndFlush(sessionId, immediate: true);
  }

  /// Persists an updated execution plan (e.g. from `polyglot_plan:update_plan`).
  void recordPlanUpdate(
    String sessionId,
    List<Map<String, Object?>> steps,
  ) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId];
    if (rec == null) return;
    rec.plan = _copyMapList(steps);
    rec.updatedAt = DateTime.now().toUtc().toIso8601String();
    _markDirtyAndFlush(sessionId, immediate: true);
  }

  /// Persists updated session title and/or pinned state immediately.
  void recordMetadataUpdate(
    String sessionId, {
    String? title,
    bool? pinned,
  }) {
    if (_disposed || sessionId.trim().isEmpty) return;
    final rec = _records[sessionId];
    if (rec == null) return;
    if (title != null) {
      final clean = title.trim();
      rec.title = clean.isNotEmpty ? clean : rec.title;
      rec.customTitle = clean.isNotEmpty ? clean : null;
    }
    if (pinned != null) {
      rec.pinned = pinned;
    }
    rec.updatedAt = DateTime.now().toUtc().toIso8601String();
    _markDirtyAndFlush(sessionId, immediate: true);
  }

  /// Ingests an outbound `acpd-core` envelope (`session.snapshot`,
  /// `session.delta`, or `node.inventory`) to keep disk state synchronized.
  void ingestEnvelope(HubEnvelope env) {
    if (_disposed) return;
    switch (env.type) {
      case HubMessageType.sessionSnapshot:
        _ingestSnapshot(env.payload);
      case HubMessageType.sessionDelta:
        _ingestDelta(env.payload);
      case HubMessageType.nodeInventory:
        _ingestInventory(env.payload);
    }
  }

  void _ingestSnapshot(Map<String, Object?> payload) {
    final headerRaw = payload['header'];
    final header = headerRaw is Map
        ? headerRaw.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final sessionId =
        ((header['id'] as String?) ?? (payload['sessionId'] as String?) ?? '')
            .trim();
    if (sessionId.isEmpty) return;

    final existing = _records[sessionId];
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final agentId =
        (header['agentId'] as String?)?.trim() ?? existing?.agentId ?? '';
    final title = (header['title'] as String?) ?? existing?.title ?? '';
    final customTitle =
        (header['customTitle'] as String?) ?? existing?.customTitle;
    final workspacePath =
        (header['workspacePath'] as String?) ?? existing?.workspacePath ?? '';
    final projectId = (header['projectId'] as String?) ?? existing?.projectId;
    final pinned = header.containsKey('pinned')
        ? header['pinned'] == true
        : (existing?.pinned ?? false);
    final createdAt =
        (header['createdAt'] as String?) ?? existing?.createdAt ?? nowIso;
    final updatedAt = (header['updatedAt'] as String?) ?? nowIso;
    final seq = payload['seq'] is num
        ? (payload['seq']! as num).toInt()
        : (existing?.seq ?? 0);
    final bypass = payload.containsKey('bypassPermissions')
        ? payload['bypassPermissions'] == true
        : (header['currentModeId'] == 'bypass-permissions' ||
              (existing?.bypassPermissions ?? false));

    final rec = LocalSessionRecord(
      sessionId: sessionId,
      agentId: agentId,
      projectId: projectId,
      workspacePath: workspacePath,
      title: title,
      customTitle: customTitle,
      pinned: pinned,
      createdAt: createdAt,
      updatedAt: updatedAt,
      seq: seq,
      bypassPermissions: bypass,
      entries: payload.containsKey('entries')
          ? _copyMapList(payload['entries'])
          : (existing?.entries ?? <Map<String, Object?>>[]),
      plan: payload.containsKey('plan')
          ? _copyMapList(payload['plan'])
          : (existing?.plan ?? <Map<String, Object?>>[]),
      configOptions: payload.containsKey('configOptions')
          ? _copyMapList(payload['configOptions'])
          : (existing?.configOptions ?? <Map<String, Object?>>[]),
      availableCommands: payload.containsKey('availableCommands')
          ? _copyMapList(payload['availableCommands'])
          : (existing?.availableCommands ?? <Map<String, Object?>>[]),
      providerAffinities: payload.containsKey('providerAffinities')
          ? _copyStringMap(payload['providerAffinities'])
          : (existing?.providerAffinities ?? <String, Object?>{}),
      sideBranches: payload.containsKey('sideBranches')
          ? _copyMapList(payload['sideBranches'])
          : (existing?.sideBranches ?? <Map<String, Object?>>[]),
      queuedPrompts: payload.containsKey('queuedPrompts')
          ? _copyMapList(payload['queuedPrompts'])
          : (existing?.queuedPrompts ?? <Map<String, Object?>>[]),
      isQueuePaused: payload.containsKey('isQueuePaused')
          ? payload['isQueuePaused'] == true
          : (existing?.isQueuePaused ?? false),
      queuePauseReason: payload.containsKey('queuePauseReason')
          ? payload['queuePauseReason'] as String?
          : existing?.queuePauseReason,
      usage: payload['usage'] is Map
          ? _copyStringMap(payload['usage'])
          : existing?.usage,
    );

    _records[sessionId] = rec;
    if (rec.agentId.isNotEmpty && rec.configOptions.isNotEmpty) {
      _cacheProviderConfigOptions(rec.agentId, rec.configOptions);
    }
    _markDirtyAndFlush(sessionId, immediate: true);
  }

  static const Set<String> _streamableTextTypes = <String>{
    'assistant',
    'assistant_message',
    'agent_message',
  };

  void _ingestDelta(Map<String, Object?> payload) {
    final sessionId = (payload['sessionId'] as String?)?.trim() ?? '';
    if (sessionId.isEmpty) return;
    final rawOps = payload['ops'];
    if (rawOps is! List || rawOps.isEmpty) return;

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rec = _records.putIfAbsent(
      sessionId,
      () => LocalSessionRecord(
        sessionId: sessionId,
        agentId: '',
        createdAt: nowIso,
        updatedAt: nowIso,
      ),
    );

    final rawSeq = payload['seq'];
    if (rawSeq is num && rawSeq.toInt() > rec.seq) {
      rec.seq = rawSeq.toInt();
    }

    var changed = false;
    var flushImmediately = false;

    for (final rawOp in rawOps) {
      if (rawOp is! Map) continue;
      final op = rawOp.map((k, v) => MapEntry(k.toString(), v));
      switch (op['op']) {
        case 'entry_append':
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final entry = _copyStringMap(rawEntry);
            final entryId = (entry['id'] as String?) ?? '';
            final idx = entryId.isNotEmpty
                ? rec.entries.indexWhere((e) => e['id'] == entryId)
                : -1;
            if (idx >= 0) {
              rec.entries[idx] = entry;
            } else {
              for (final prev in rec.entries) {
                if (prev['isStreaming'] == true &&
                    _streamableTextTypes.contains(prev['type'])) {
                  prev['isStreaming'] = false;
                }
              }
              rec.entries.add(entry);
            }
            changed = true;
            if (entry['type'] == 'user_prompt' ||
                entry['type'] == 'local_shell') {
              flushImmediately = true;
            }
          }
        case 'text_append':
          final entryId = op['entryId'] as String?;
          final delta = (op['delta'] as String?) ?? '';
          final field = (op['field'] as String?)?.trim();
          final targetField = (field != null && field.isNotEmpty)
              ? field
              : 'text';
          if (entryId != null && entryId.isNotEmpty) {
            final idx = rec.entries.indexWhere((e) => e['id'] == entryId);
            if (idx >= 0) {
              final cur = rec.entries[idx];
              final prev = (cur[targetField] as String?) ?? '';
              cur[targetField] = '$prev$delta';
              if (op['isStreaming'] is bool) {
                cur['isStreaming'] = op['isStreaming'];
              }
              changed = true;
            }
          }
        case 'entry_finalize':
          final entryId = op['entryId'] as String?;
          if (entryId != null && entryId.isNotEmpty) {
            final idx = rec.entries.indexWhere((e) => e['id'] == entryId);
            if (idx >= 0) {
              final cur = rec.entries[idx];
              final type = (cur['type'] as String?) ?? '';
              if (type == 'local_shell' || type == 'shell_command') {
                cur['isRunning'] = false;
                if (op['exitCode'] is num) {
                  cur['exitCode'] = (op['exitCode']! as num).toInt();
                }
                if (op['durationMs'] is num) {
                  cur['durationMs'] = (op['durationMs']! as num).toInt();
                }
              } else if (type == 'thought') {
                if (op['completedAt'] is String) {
                  cur['completedAt'] = op['completedAt'];
                }
              } else {
                cur['isStreaming'] = false;
                if (op['turnUsage'] is Map) {
                  cur['turnUsage'] = _copyStringMap(op['turnUsage']);
                }
                if (op['turnDurationMs'] is num) {
                  cur['turnDurationMs'] = (op['turnDurationMs']! as num)
                      .toInt();
                }
              }
              changed = true;
              flushImmediately = true;
            }
          }
        case 'tool_call_patch':
          final entryId = op['entryId'] as String?;
          final toolCallId = op['toolCallId'] as String?;
          final idx = rec.entries.lastIndexWhere(
            (e) =>
                (entryId != null && e['id'] == entryId) ||
                (toolCallId != null && e['toolCallId'] == toolCallId),
          );
          if (idx >= 0) {
            final cur = rec.entries[idx];
            if (op['title'] is String) cur['title'] = op['title'];
            if (op['kind'] is String) cur['kind'] = op['kind'];
            if (op['status'] is String) cur['status'] = op['status'];
            if (op['locations'] is List) {
              cur['locations'] = _copyMapList(op['locations']);
            }
            if (op['content'] is List) {
              cur['content'] = _copyMapList(op['content']);
            }
            if (op.containsKey('rawInput') && op['rawInput'] != null) {
              cur['rawInput'] = _deepCopyValue(op['rawInput']);
            }
            if (op.containsKey('rawOutput') && op['rawOutput'] != null) {
              cur['rawOutput'] = _deepCopyValue(op['rawOutput']);
            } else if (op['terminalOutputDelta'] is String &&
                (op['terminalOutputDelta']! as String).isNotEmpty) {
              final prev = cur['rawOutput'] is String
                  ? cur['rawOutput']! as String
                  : '';
              cur['rawOutput'] = '$prev${op['terminalOutputDelta']! as String}';
            }
            changed = true;
            if (op['status'] == 'completed' || op['status'] == 'failed') {
              flushImmediately = true;
            }
          }
        case 'entry_update':
          final entryId = op['entryId'] as String?;
          final rawEntry = op['entry'];
          if (rawEntry is Map) {
            final entry = _copyStringMap(rawEntry);
            final targetId = entryId ?? (entry['id'] as String?);
            final idx = (targetId != null && targetId.isNotEmpty)
                ? rec.entries.indexWhere((e) => e['id'] == targetId)
                : -1;
            if (idx >= 0) {
              rec.entries[idx] = entry;
            } else {
              rec.entries.add(entry);
            }
            changed = true;
            flushImmediately = true;
          }
        case 'plan_replace':
          if (op['entries'] is List) {
            rec.plan = _copyMapList(op['entries']);
            changed = true;
          }
        case 'usage_update':
          if (op['usage'] is Map) {
            rec.usage = _copyStringMap(op['usage']);
            changed = true;
          }
        case 'config_options_replace':
          if (op['configOptions'] is List) {
            rec.configOptions = _copyMapList(op['configOptions']);
            for (final opt in rec.configOptions) {
              final id = (opt['id'] as String?)?.toLowerCase() ?? '';
              final cat = (opt['category'] as String?)?.toLowerCase() ?? '';
              if (id == 'mode' || cat == 'mode') {
                if (opt['currentValue'] == 'bypass-permissions') {
                  rec.bypassPermissions = true;
                }
              }
            }
            if (rec.agentId.isNotEmpty && rec.configOptions.isNotEmpty) {
              _cacheProviderConfigOptions(rec.agentId, rec.configOptions);
            }
            changed = true;
            flushImmediately = true;
          }
        case 'commands_replace':
          if (op['commands'] is List) {
            rec.availableCommands = _copyMapList(op['commands']);
            changed = true;
          }
        case 'title_update':
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null && nextTitle.isNotEmpty) {
            rec.title = nextTitle;
            changed = true;
            flushImmediately = true;
          }
        case 'status_update':
          final nextStatus = op['status'] as String?;
          final nextTitle = (op['title'] as String?)?.trim();
          if (nextTitle != null && nextTitle.isNotEmpty) {
            rec.title = nextTitle;
            changed = true;
          }
          if (nextStatus == 'idle' || nextStatus == 'error') {
            final failed = nextStatus == 'error';
            for (final entry in rec.entries) {
              final type = (entry['type'] as String?) ?? '';
              if (type == 'local_shell' && entry['isRunning'] == true) {
                entry['isRunning'] = false;
              } else if (type == 'tool_call' &&
                  (entry['status'] == 'in_progress' ||
                      entry['status'] == 'pending')) {
                entry['status'] = failed ? 'failed' : 'completed';
              } else if (entry['isStreaming'] == true) {
                entry['isStreaming'] = false;
              }
            }
            changed = true;
            flushImmediately = true;
          }
        case 'queue_replace':
          rec.queuedPrompts = _copyMapList(op['queuedPrompts']);
          rec.isQueuePaused = op['isPaused'] == true;
          final reason = (op['pauseReason'] as String?)?.trim();
          rec.queuePauseReason =
              (rec.isQueuePaused && reason != null && reason.isNotEmpty)
              ? reason
              : null;
          changed = true;
          flushImmediately = true;
        case 'affinities_replace':
          if (op['providerAffinities'] is Map) {
            rec.providerAffinities = _copyStringMap(op['providerAffinities']);
            changed = true;
            flushImmediately = true;
          }
        case 'side_branches_replace':
          if (op['sideBranches'] is List) {
            rec.sideBranches = _copyMapList(op['sideBranches']);
            changed = true;
            flushImmediately = true;
          }
      }
    }

    if (changed) {
      rec.updatedAt = nowIso;
      _markDirtyAndFlush(sessionId, immediate: flushImmediately);
    }
  }

  void _ingestInventory(Map<String, Object?> payload) {
    final rawSessions = payload['sessions'];
    if (rawSessions is! List) return;
    for (final raw in rawSessions) {
      if (raw is! Map) continue;
      final map = raw.map((k, v) => MapEntry(k.toString(), v));
      final id = (map['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) continue;
      final rec = _records[id];
      if (rec == null) continue;
      var changed = false;
      final title = (map['title'] as String?)?.trim();
      if (title != null && title.isNotEmpty && title != rec.title) {
        rec.title = title;
        changed = true;
      }
      final agentId = (map['agentId'] as String?)?.trim();
      if (agentId != null && agentId.isNotEmpty && agentId != rec.agentId) {
        rec.agentId = agentId;
        changed = true;
      }
      final ws = (map['workspacePath'] as String?)?.trim();
      if (ws != null && ws.isNotEmpty && ws != rec.workspacePath) {
        rec.workspacePath = ws;
        changed = true;
      }
      final projectId = (map['projectId'] as String?)?.trim();
      if (projectId != null &&
          projectId.isNotEmpty &&
          projectId != rec.projectId) {
        rec.projectId = projectId;
        changed = true;
      }
      if (map['currentModeId'] == 'bypass-permissions' &&
          !rec.bypassPermissions) {
        rec.bypassPermissions = true;
        changed = true;
      }
      final updatedAt = map['updatedAt'] as String?;
      if (updatedAt != null &&
          updatedAt.isNotEmpty &&
          updatedAt != rec.updatedAt) {
        rec.updatedAt = updatedAt;
        changed = true;
      }
      if (changed) {
        _markDirtyAndFlush(id, immediate: false);
      }
    }
  }

  /// Removes [sessionId] from memory and deletes its persisted JSON file.
  void deleteSession(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return;
    _flushTimers.remove(trimmed)?.cancel();
    _dirtyIds.remove(trimmed);
    _records.remove(trimmed);
    if (_sessionsDir.isEmpty) return;
    try {
      final file = File(p.join(_sessionsDir, safeFileNameForSession(trimmed)));
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Failed deleting local session file for $trimmed: $err',
      );
    }
  }

  /// Flushes all pending dirty session records atomically to disk immediately.
  void flushAll() {
    for (final timer in _flushTimers.values) {
      timer.cancel();
    }
    _flushTimers.clear();
    final pending = _dirtyIds.toList(growable: false);
    _dirtyIds.clear();
    for (final id in pending) {
      _writeSessionSync(id);
    }
  }

  void _markDirtyAndFlush(String sessionId, {required bool immediate}) {
    if (_disposed || _sessionsDir.isEmpty) return;
    _dirtyIds.add(sessionId);
    if (immediate || flushDebounce <= Duration.zero) {
      _flushTimers.remove(sessionId)?.cancel();
      _dirtyIds.remove(sessionId);
      _writeSessionSync(sessionId);
      return;
    }
    _flushTimers[sessionId]?.cancel();
    _flushTimers[sessionId] = Timer(flushDebounce, () {
      _flushTimers.remove(sessionId);
      if (_disposed) return;
      if (_dirtyIds.remove(sessionId)) {
        _writeSessionSync(sessionId);
      }
    });
  }

  void _writeSessionSync(String sessionId) {
    final rec = _records[sessionId];
    if (rec == null || _sessionsDir.isEmpty) return;
    try {
      final dir = Directory(_sessionsDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final target = File(
        p.join(_sessionsDir, safeFileNameForSession(sessionId)),
      );
      final tmp = File('${target.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(rec.toJson()), flush: true);
      try {
        tmp.renameSync(target.path);
      } on FileSystemException {
        if (target.existsSync()) {
          target.deleteSync();
        }
        tmp.renameSync(target.path);
      }
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Failed persisting local session $sessionId: $err',
      );
    }
  }

  void dispose() {
    if (_disposed) return;
    flushAll();
    _disposed = true;
  }
}

Map<String, Object?> _copyStringMap(Object? raw) {
  if (raw is! Map) return <String, Object?>{};
  return _deepCopyMap(raw.map((k, v) => MapEntry(k.toString(), v)));
}

List<Map<String, Object?>> _copyMapList(Object? raw) {
  if (raw is! List) return <Map<String, Object?>>[];
  final out = <Map<String, Object?>>[];
  for (final item in raw) {
    if (item is Map) {
      out.add(_deepCopyMap(item.map((k, v) => MapEntry(k.toString(), v))));
    }
  }
  return out;
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> src) {
  final out = <String, Object?>{};
  for (final entry in src.entries) {
    out[entry.key] = _deepCopyValue(entry.value);
  }
  return out;
}

Object? _deepCopyValue(Object? value) {
  if (value is Map) {
    final out = <String, Object?>{};
    for (final entry in value.entries) {
      out[entry.key.toString()] = _deepCopyValue(entry.value);
    }
    return out;
  }
  if (value is List) {
    return value.map(_deepCopyValue).toList();
  }
  return value;
}
