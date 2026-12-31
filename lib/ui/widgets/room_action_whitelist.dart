import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_remote_catalog_state.dart';
import 'aerospace_controls.dart';
import 'polyglot_session_portal.dart';
import 'room_style.dart';

/// High-impact action categories surfaced inside Room Mode so users always see
/// perceptible side effects (screen interactions, file edits, shell commands,
/// cross-node delegation, web lookups, or pending approvals/failures) instead
/// of silent mystery delays behind a bare thinking indicator.
enum RoomActionCategory {
  approval,
  error,
  device,
  delegation,
  fileMutation,
  shell,
  web,
}

/// Concise merged summary for a single or concurrent group of Room Mode
/// whitelisted tool calls.
@immutable
final class RoomActionSummary {
  const RoomActionSummary({
    required this.category,
    required this.label,
    required this.isActive,
    required this.isError,
    required this.needsApproval,
    required this.count,
  });

  final RoomActionCategory category;
  final String label;
  final bool isActive;
  final bool isError;
  final bool needsApproval;
  final int count;
}

/// Deterministic whitelist classifier and concise copy builder for Room Mode
/// tool-call visibility.
final class RoomActionWhitelist {
  const RoomActionWhitelist._();

  static const Set<String> _silentHousekeepingTools = <String>{
    'read_file',
    'view_file',
    'view_file_outline',
    'view_code_item',
    'list_dir',
    'find_by_name',
    'grep_search',
    'glob',
    'polyglot_list_sessions',
    'polyglot_read_session',
    'polyglot_list_nodes',
    'polyglot_list_projects',
    'polyglot_list_folders',
    'polyglot_list_worktrees',
    'polyglot_search_sessions',
    'polyglot_read_session_diffs',
    'polyglot_branch_peek',
    'polyglot_set_ui_mode',
    'polyglot_set_reasoning_effort',
    'polyglot_taxonomy_catalog',
    'polyglot_taxonomy_list_sessions',
    'polyglot_taxonomy_file_session',
    'polyglot_taxonomy_upsert_folder',
    'polyglot_taxonomy_compact',
    'polyglot_kb_crystallize',
    'polyglot_kb_search',
    'polyglot_kb_read',
    'polyglot_kb_link_edge',
    'polyglot_kb_consolidate',
    'update_steps',
    'update_plan',
    'todo_write',
  };

  static const Set<String> _deviceTools = <String>{
    'pu_screenshot',
    'pu_click',
    'pu_swipe',
    'pu_type',
    'pu_open_app',
    'pu_batch',
    'pu_ui_tree',
    'pu_key',
    'pu_list_apps',
    'pu_status',
  };

  static const Set<String> _deviceObservationTools = <String>{
    'pu_screenshot',
    'pu_ui_tree',
    'pu_list_apps',
    'pu_status',
  };

  static const Set<String> _delegationTools = <String>{
    'polyglot_send_to_session',
    'polyglot_create_session',
    'polyglot_branch_fanout',
    'polyglot_branch_return',
    'invoke_subagent',
    'run_workflow',
  };

  static const Set<String> _fileMutationTools = <String>{
    'write_file',
    'edit_file',
    'write_to_file',
    'replace_file_content',
    'multi_replace_file_content',
    'delete_file',
    'apply_patch',
    'patch_file',
  };

  static const Set<String> _shellTools = <String>{
    'run_command',
    'run_shell',
    'shell',
    'execute',
    'bash',
    'terminal',
  };

  static const Set<String> _webTools = <String>{
    'search_web',
    'web_search',
    'read_url_content',
    'fetch_url',
    'web_fetch',
  };

  static final RegExp _leadingToolVerbPrefixPattern = RegExp(
    r'^(?:(?:call(?:ing)?|run(?:ning)?|exec(?:ute|uting)?|invok(?:e|ing)|mcp|tool)\s*[:\-]?\s+)+',
  );

  static final RegExp _leadingToolIdentifierPattern = RegExp(
    r'^\s*([a-z][a-z0-9_.:/-]{0,119}[a-z0-9_-])(?=$|[\s:(])',
  );

  static const Set<String> _allKnownToolNames = <String>{
    ..._silentHousekeepingTools,
    ..._deviceTools,
    ..._delegationTools,
    ..._fileMutationTools,
    ..._shellTools,
    ..._webTools,
  };

  static bool _looksLikeFilesystemPath(String candidate) {
    if (candidate.startsWith('/') ||
        candidate.startsWith('./') ||
        candidate.startsWith('../') ||
        candidate.contains('\\')) {
      return true;
    }
    if (!candidate.contains('/')) return false;
    final segments = candidate.split('/');
    if (segments.length > 3) return true;
    final tail = segments.last;
    if (tail.contains('.')) return true;
    const pathRoots = <String>{
      'lib',
      'src',
      'test',
      'android',
      'ios',
      'packages',
      'docs',
      'home',
      'users',
      'var',
      'tmp',
      'etc',
    };
    return pathRoots.contains(segments.first);
  }

  static String normalizeStatus(String? raw) => normalizeHubToolStatus(raw);

  static bool isErrorStatus(String normalizedStatus) =>
      isHubToolErrorStatus(normalizedStatus);

  static bool isApprovalStatus(String normalizedStatus) =>
      normalizedStatus == 'needspermission' ||
      normalizedStatus == 'awaitingapproval';

  static bool isTerminalCompletedStatus(String normalizedStatus) =>
      normalizedStatus == 'completed' ||
      normalizedStatus == 'done' ||
      normalizedStatus == 'succeeded' ||
      normalizedStatus == 'success';

  static bool isRunningEntry(HubRemoteTranscriptEntry entry) =>
      isHubToolRunning(entry);

  /// Extracts canonical tool identifier candidates from [entry.kind] and the
  /// leading identifier of [entry.title], unwrapping MCP namespaces such as
  /// `mcp__phone_use__pu_screenshot`, `mcp_polyglot_app_polyglot_set_ui_mode`,
  /// `phone_use/pu_screenshot`, or `polyglot_app:polyglot_send_to_session`
  /// without scanning arbitrary argument text or file paths.
  static Set<String> _extractToolIdentifierTokens(
    HubRemoteTranscriptEntry entry, {
    String? catalogToolName,
  }) {
    final tokens = <String>{};

    void unwrapFlatMcpIdentifier(String candidate) {
      if (!candidate.startsWith('mcp_') || candidate.contains('.')) return;
      for (final known in _allKnownToolNames) {
        if (candidate.endsWith('_$known')) {
          tokens.add(known);
        }
      }
      final puIdx = candidate.lastIndexOf('_pu_');
      if (puIdx > 0 && puIdx + 4 < candidate.length) {
        tokens.add(candidate.substring(puIdx + 1));
      }
      final pgIdx = candidate.lastIndexOf('_polyglot_');
      if (pgIdx > 0 && pgIdx + 10 < candidate.length) {
        tokens.add(candidate.substring(pgIdx + 1));
      }
    }

    void addIdentifier(String raw) {
      final lower = raw.trim().toLowerCase().replaceFirst(RegExp(r':+$'), '');
      if (lower.isEmpty) return;
      tokens.add(lower);

      // Unwrap MCP double-underscore prefixes (e.g. `mcp__server__tool_name`).
      if (lower.contains('__')) {
        final tail = lower.split('__').last.trim();
        if (tail.isNotEmpty) {
          tokens.add(tail);
          unwrapFlatMcpIdentifier(tail);
        }
      }
      // Unwrap colon tool namespaces (e.g. `server:tool`),
      // excluding filesystem paths like `/home/dev/foo.dart` or `lib/a.dart`.
      final colonIdx = lower.lastIndexOf(':');
      if (colonIdx > 0 && colonIdx + 1 < lower.length) {
        final tail = lower.substring(colonIdx + 1).trim();
        if (tail.isNotEmpty && !tail.contains('/')) {
          tokens.add(tail);
          unwrapFlatMcpIdentifier(tail);
        }
      }
      // Unwrap slash MCP tool namespaces (e.g. `phone_use/pu_screenshot`)
      // while rejecting filesystem paths.
      if (lower.contains('/') && !_looksLikeFilesystemPath(lower)) {
        final tail = lower.split('/').last.trim();
        if (tail.isNotEmpty && !tail.contains('.')) {
          tokens.add(tail);
          unwrapFlatMcpIdentifier(tail);
        }
      }
      // Unwrap flat single-underscore MCP prefixes (e.g. `mcp_srv_pu_screenshot`).
      unwrapFlatMcpIdentifier(lower);
    }

    final cleanCatalogName = (catalogToolName ?? '').trim();
    if (cleanCatalogName.isNotEmpty) {
      addIdentifier(cleanCatalogName);
    }

    final kind = (entry.kind ?? '').trim();
    if (kind.isNotEmpty) {
      addIdentifier(kind);
    }

    final rawTitle = (entry.title ?? '').trim().toLowerCase();
    if (rawTitle.isNotEmpty) {
      final strippedTitle = rawTitle.replaceFirst(
        _leadingToolVerbPrefixPattern,
        '',
      );
      for (final candidateTitle in <String>{rawTitle, strippedTitle}) {
        final lead = _leadingToolIdentifierPattern
            .firstMatch(candidateTitle)
            ?.group(1);
        if (lead != null &&
            lead.isNotEmpty &&
            !lead.contains('\\') &&
            !_looksLikeFilesystemPath(lead)) {
          addIdentifier(lead);
        }
      }
    }

    return tokens;
  }

  /// Classifies a `tool_call` [entry] for Room Mode display.
  ///
  /// Returns `null` when [entry] is routine read-only housekeeping that should
  /// remain silently hidden in Room Mode.
  static RoomActionCategory? classify(
    HubRemoteTranscriptEntry entry, {
    String? catalogToolName,
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
  }) {
    if (entry.type != 'tool_call') return null;

    final normStatus = normalizeStatus(entry.status);
    if (isErrorStatus(normStatus)) {
      return RoomActionCategory.error;
    }
    if (isApprovalStatus(normStatus)) {
      return RoomActionCategory.approval;
    }
    final tcId = (entry.toolCallId ?? '').trim();
    if (tcId.isNotEmpty && pendingApprovalToolCallIds.contains(tcId)) {
      return RoomActionCategory.approval;
    }

    final toolTokens = _extractToolIdentifierTokens(
      entry,
      catalogToolName: catalogToolName,
    );
    final kindLower = (entry.kind ?? '').trim().toLowerCase();

    if (pendingApprovalNames.isNotEmpty &&
        !isTerminalCompletedStatus(normStatus)) {
      final titleLower = (entry.title ?? '').trim().toLowerCase();
      if ((kindLower.isNotEmpty && pendingApprovalNames.contains(kindLower)) ||
          (titleLower.isNotEmpty &&
              pendingApprovalNames.contains(titleLower)) ||
          toolTokens.any(pendingApprovalNames.contains)) {
        return RoomActionCategory.approval;
      }
    }

    // 1. Check explicit silent housekeeping tool identifiers first so a routine
    //    `read_file lib/state/pu_service.dart` or `polyglot_set_ui_mode` (even
    //    when emitted with `kind: 'execute'`) stays silently hidden.
    if (toolTokens.any(_silentHousekeepingTools.contains)) {
      return null;
    }

    // 2. Check explicit high-impact tool identifiers in strict precedence
    //    across ALL tokens before generic `kind` or shell fallbacks so a
    //    generic `kind: 'execute'` never overrides `pu_screenshot` or
    //    `polyglot_send_to_session`. Require `!tok.contains('.')` on the `pu_`
    //    prefix fallback so bare filenames like `pu_notes.dart` stay hidden.
    if (toolTokens.any(
      (tok) =>
          _deviceTools.contains(tok) ||
          (tok.startsWith('pu_') && !tok.contains('.')),
    )) {
      return RoomActionCategory.device;
    }
    if (toolTokens.any(_delegationTools.contains)) {
      return RoomActionCategory.delegation;
    }
    if (toolTokens.any(_fileMutationTools.contains)) {
      return RoomActionCategory.fileMutation;
    }
    if (toolTokens.any(_webTools.contains)) {
      return RoomActionCategory.web;
    }
    if (toolTokens.any(_shellTools.contains)) {
      return RoomActionCategory.shell;
    }

    // 3. Generic read/think tool kinds remain silently hidden unless matched
    //    by an explicit high-impact tool above.
    if (kindLower == 'read' || kindLower == 'think') {
      return null;
    }

    // Semantic ACP `kind` and structural signals.
    if (kindLower == 'edit' ||
        kindLower == 'write' ||
        kindLower == 'delete' ||
        entry.diffs.isNotEmpty ||
        entry.diffFiles.isNotEmpty) {
      return RoomActionCategory.fileMutation;
    }
    if (kindLower == 'execute' ||
        (entry.command != null && entry.command!.trim().isNotEmpty)) {
      return RoomActionCategory.shell;
    }
    if (kindLower == 'search' || kindLower == 'fetch') {
      return RoomActionCategory.web;
    }

    return null;
  }

  /// Convenience predicate for timeline filtering in Room Mode.
  static bool shouldDisplayInRoomMode(
    HubRemoteTranscriptEntry entry, {
    String? catalogToolName,
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
  }) {
    if (entry.type != 'tool_call') return true;
    return classify(
          entry,
          catalogToolName: catalogToolName,
          pendingApprovalToolCallIds: pendingApprovalToolCallIds,
          pendingApprovalNames: pendingApprovalNames,
        ) !=
        null;
  }

  /// Builds one concise merged status summary for a group of whitelisted Room
  /// Mode tool calls, ignoring any silent ambient/housekeeping tools so they
  /// never inflate counts or override screen/action labels.
  static RoomActionSummary summarizeGroup(
    List<HubRemoteTranscriptEntry> entries, {
    RoomStyle roomStyle = RoomStyle.editorialNight,
    PdaRemoteSessionCatalogOverlay? catalogOverlay,
    Set<String> pendingApprovalToolCallIds = const <String>{},
    Set<String> pendingApprovalNames = const <String>{},
  }) {
    assert(entries.isNotEmpty);
    final categories = <RoomActionCategory>[];
    var anyRunning = false;
    var errorCount = 0;
    var approvalCount = 0;
    var allDeviceObservation = true;
    final touchedFiles = <String>{};

    for (final entry in entries) {
      final meta = catalogOverlay?.entryMeta(entry.id);
      final cat = classify(
        entry,
        catalogToolName: meta?.toolName,
        pendingApprovalToolCallIds: pendingApprovalToolCallIds,
        pendingApprovalNames: pendingApprovalNames,
      );
      if (cat == null) continue;
      final effectiveCat =
          cat != RoomActionCategory.approval &&
              cat != RoomActionCategory.error &&
              (presentHubTranscriptToolCall(entry, catalogMeta: meta)?.isError ??
                  false)
          ? RoomActionCategory.error
          : cat;
      categories.add(effectiveCat);
      if (isRunningEntry(entry)) anyRunning = true;
      if (effectiveCat == RoomActionCategory.error) errorCount++;
      if (effectiveCat == RoomActionCategory.approval) approvalCount++;
      if (effectiveCat == RoomActionCategory.device) {
        final tokens = _extractToolIdentifierTokens(
          entry,
          catalogToolName: meta?.toolName,
        );
        final isObs = tokens.any(_deviceObservationTools.contains);
        if (!isObs) allDeviceObservation = false;
      }
      for (final f in entry.diffFiles) {
        if (f.trim().isNotEmpty) touchedFiles.add(f.trim());
      }
      for (final d in entry.diffs) {
        if (d.path.trim().isNotEmpty) touchedFiles.add(d.path.trim());
      }
      if (meta != null) {
        for (final f in meta.changedFiles) {
          if (f.path.trim().isNotEmpty) touchedFiles.add(f.path.trim());
        }
      }
    }

    if (categories.isEmpty) {
      return const RoomActionSummary(
        category: RoomActionCategory.shell,
        label: '',
        isActive: false,
        isError: false,
        needsApproval: false,
        count: 0,
      );
    }

    final anyError = errorCount > 0;
    final anyApproval = approvalCount > 0;
    final primaryCategory = anyApproval
        ? RoomActionCategory.approval
        : anyError
        ? RoomActionCategory.error
        : _pickDominantCategory(categories);

    final count = categories.length;
    final fileCount = touchedFiles.isNotEmpty ? touchedFiles.length : count;

    final label = _formatLabel(
      category: primaryCategory,
      count: count,
      fileCount: fileCount,
      errorCount: errorCount,
      approvalCount: approvalCount,
      isActive: anyRunning,
      allDeviceObservation: allDeviceObservation,
      hasMixedCategories: categories.toSet().length > 1,
      roomStyle: roomStyle,
    );

    return RoomActionSummary(
      category: primaryCategory,
      label: label,
      isActive: anyRunning,
      isError: anyError,
      needsApproval: anyApproval,
      count: count,
    );
  }

  static RoomActionCategory _pickDominantCategory(
    List<RoomActionCategory> categories,
  ) {
    const priority = <RoomActionCategory>[
      RoomActionCategory.device,
      RoomActionCategory.delegation,
      RoomActionCategory.fileMutation,
      RoomActionCategory.shell,
      RoomActionCategory.web,
    ];
    for (final cat in priority) {
      if (categories.contains(cat)) return cat;
    }
    return categories.first;
  }

  static String _formatLabel({
    required RoomActionCategory category,
    required int count,
    required int fileCount,
    required int errorCount,
    required int approvalCount,
    required bool isActive,
    required bool allDeviceObservation,
    required bool hasMixedCategories,
    required RoomStyle roomStyle,
  }) {
    if (category == RoomActionCategory.approval) {
      return roomStyle.text(
        'room.action.approval',
        fallback: approvalCount == 1
            ? 'Waiting for approval…'
            : 'Waiting for $approvalCount approvals…',
      );
    }
    if (category == RoomActionCategory.error) {
      return roomStyle.text(
        'room.action.error',
        fallback: errorCount == 1
            ? 'Action failed'
            : '$errorCount actions failed',
      );
    }
    if (hasMixedCategories && count > 1) {
      return isActive
          ? roomStyle.text(
              'room.action.mixed_active',
              fallback: 'Running $count actions…',
            )
          : roomStyle.text(
              'room.action.mixed_done',
              fallback: 'Completed $count actions',
            );
    }

    return switch (category) {
      RoomActionCategory.device =>
        allDeviceObservation
            ? (isActive
                  ? roomStyle.text(
                      'room.action.device_view_active',
                      fallback: 'Viewing screen…',
                    )
                  : roomStyle.text(
                      'room.action.device_view_done',
                      fallback: count == 1
                          ? 'Checked screen'
                          : 'Checked screen ($count steps)',
                    ))
            : (isActive
                  ? roomStyle.text(
                      'room.action.device_act_active',
                      fallback: 'Interacting with screen…',
                    )
                  : roomStyle.text(
                      'room.action.device_act_done',
                      fallback: count == 1
                          ? 'Updated screen'
                          : 'Updated screen ($count steps)',
                    )),
      RoomActionCategory.delegation =>
        isActive
            ? roomStyle.text(
                'room.action.delegation_active',
                fallback: count == 1
                    ? 'Dispatching to workstation…'
                    : 'Dispatching $count tasks…',
              )
            : roomStyle.text(
                'room.action.delegation_done',
                fallback: count == 1
                    ? 'Dispatched to workstation'
                    : 'Dispatched $count tasks',
              ),
      RoomActionCategory.fileMutation =>
        isActive
            ? roomStyle.text(
                'room.action.file_active',
                fallback: fileCount == 1
                    ? 'Updating file…'
                    : 'Updating $fileCount files…',
              )
            : roomStyle.text(
                'room.action.file_done',
                fallback: fileCount == 1
                    ? 'Updated file'
                    : 'Updated $fileCount files',
              ),
      RoomActionCategory.shell =>
        isActive
            ? roomStyle.text(
                'room.action.shell_active',
                fallback: count == 1
                    ? 'Running command…'
                    : 'Running $count commands…',
              )
            : roomStyle.text(
                'room.action.shell_done',
                fallback: count == 1 ? 'Ran command' : 'Ran $count commands',
              ),
      RoomActionCategory.web =>
        isActive
            ? roomStyle.text(
                'room.action.web_active',
                fallback: count == 1
                    ? 'Searching the web…'
                    : 'Searching $count web sources…',
              )
            : roomStyle.text(
                'room.action.web_done',
                fallback: count == 1
                    ? 'Searched the web'
                    : 'Searched $count web sources',
              ),
      RoomActionCategory.approval || RoomActionCategory.error => '',
    };
  }
}

/// Refined single-line Room Mode status pill for whitelisted high-impact
/// actions.
///
/// Highlights active actions with a warm amber accent, softens cleanly into a
/// muted footprint once finished, and expands inline on tap to inspect full
/// tool-call details.
final class RoomActionStatusPill extends StatefulWidget {
  const RoomActionStatusPill({
    super.key,
    required this.entries,
    required this.roomStyle,
    this.catalogOverlay,
    this.pendingApprovalToolCallIds = const <String>{},
    this.pendingApprovalNames = const <String>{},
    this.onOpenSessionPortal,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final RoomStyle roomStyle;
  final PdaRemoteSessionCatalogOverlay? catalogOverlay;
  final Set<String> pendingApprovalToolCallIds;
  final Set<String> pendingApprovalNames;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;

  @override
  State<RoomActionStatusPill> createState() => _RoomActionStatusPillState();
}

final class _RoomActionStatusPillState extends State<RoomActionStatusPill> {
  bool _expanded = false;

  IconData _iconFor(RoomActionCategory category) => switch (category) {
    RoomActionCategory.device => Icons.smartphone_rounded,
    RoomActionCategory.delegation => Icons.hub_outlined,
    RoomActionCategory.fileMutation => Icons.edit_note_rounded,
    RoomActionCategory.shell => Icons.terminal_rounded,
    RoomActionCategory.web => Icons.public_rounded,
    RoomActionCategory.approval => Icons.shield_outlined,
    RoomActionCategory.error => Icons.error_outline_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final visibleEntries = widget.entries
        .where(
          (e) =>
              RoomActionWhitelist.classify(
                e,
                catalogToolName: widget.catalogOverlay
                    ?.entryMeta(e.id)
                    ?.toolName,
                pendingApprovalToolCallIds: widget.pendingApprovalToolCallIds,
                pendingApprovalNames: widget.pendingApprovalNames,
              ) !=
              null,
        )
        .toList(growable: false);
    if (visibleEntries.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final style = widget.roomStyle;
    final summary = RoomActionWhitelist.summarizeGroup(
      visibleEntries,
      roomStyle: style,
      catalogOverlay: widget.catalogOverlay,
      pendingApprovalToolCallIds: widget.pendingApprovalToolCallIds,
      pendingApprovalNames: widget.pendingApprovalNames,
    );
    if (summary.count == 0 || summary.label.isEmpty) {
      return const SizedBox.shrink();
    }

    final isPrimaryError = summary.category == RoomActionCategory.error;
    final isWarmActive = summary.isActive || summary.needsApproval;
    final accentColor = isPrimaryError
        ? colors.statusDanger
        : isWarmActive
        ? style.accentWarm
        : style.inkMuted;
    final pillBg = isPrimaryError
        ? colors.statusDanger.withValues(alpha: 0.10)
        : isWarmActive
        ? style.accentWarm.withValues(alpha: 0.12)
        : style.cardBg.withValues(alpha: 0.72);
    final pillBorder = isPrimaryError
        ? colors.statusDanger.withValues(alpha: 0.40)
        : isWarmActive
        ? style.accentWarm.withValues(alpha: 0.36)
        : style.hairlineColor;
    final textColor = isPrimaryError
        ? colors.statusDanger
        : isWarmActive
        ? style.inkPrimary
        : style.inkMuted;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final presentations = <PolyglotToolPresentation?>[
      for (final e in visibleEntries)
        presentHubTranscriptToolCallInContext(
          context,
          e,
          catalogMeta: widget.catalogOverlay?.entryMeta(e.id),
        ),
    ];
    final primaryPortal = resolveLatestMobileSessionPortal(
      context,
      presentations: presentations,
      override: widget.onOpenSessionPortal,
    );

    final pillControl = Semantics(
      button: true,
      expanded: _expanded,
      label: '${summary.label}, tap to inspect details',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey<String>(
            'room-action-pill-${widget.entries.first.id}',
          ),
          borderRadius: BorderRadius.circular(999),
          onTap: () => setState(() => _expanded = !_expanded),
          child: AnimatedContainer(
            duration: disableAnimations
                ? Duration.zero
                : const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(
              horizontal: 11,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: pillBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusDot(
                  color: accentColor,
                  size: 5.5,
                  pulsing: isWarmActive,
                  glow: isWarmActive,
                ),
                const SizedBox(width: 7),
                Icon(
                  _iconFor(summary.category),
                  size: 13.5,
                  color: accentColor,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    summary.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      textColor,
                      size: 12,
                      weight: isWarmActive
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_right_rounded,
                  size: 15,
                  color: style.inkMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (primaryPortal != null)
            LayoutBuilder(
              builder: (context, constraints) {
                final chipMaxWidth = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : 280.0;
                return Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    pillControl,
                    PolyglotToolPortalChip(
                      key: ValueKey<String>(
                        'room-action-portal-${widget.entries.first.id}',
                      ),
                      presentation: primaryPortal.presentation,
                      onOpenPortal: primaryPortal.onOpenPortal,
                      compact: true,
                      maxWidth: chipMaxWidth,
                    ),
                  ],
                );
              },
            )
          else
            pillControl,
          if (_expanded)
            Container(
              key: ValueKey<String>(
                'room-action-details-${widget.entries.first.id}',
              ),
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: style.cardBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: style.hairlineColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < visibleEntries.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 12,
                        thickness: 1,
                        color: style.hairlineColor,
                      ),
                    _buildDetailRow(
                      context,
                      visibleEntries[i],
                      style,
                      presentation: presentations[i],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDetailRow(
    BuildContext context,
    HubRemoteTranscriptEntry entry,
    RoomStyle style, {
    PolyglotToolPresentation? presentation,
  }) {
    final colors = context.colors;
    final isErr =
        isHubToolErrorStatus(entry.status) || (presentation?.isError ?? false);
    final portalCallback = presentation != null
        ? resolveMobileSessionPortalCallback(
            context,
            presentation: presentation,
            override: widget.onOpenSessionPortal,
          )
        : null;
    final suppressRawOutput =
        presentation != null &&
        !isErr &&
        (presentation.category == PolyglotToolCategory.uiControl ||
            presentation.hasNavigablePortal);

    Widget buildFallbackHeader() {
      final isApproval =
          RoomActionWhitelist.classify(
            entry,
            catalogToolName: widget.catalogOverlay
                ?.entryMeta(entry.id)
                ?.toolName,
            pendingApprovalToolCallIds: widget.pendingApprovalToolCallIds,
            pendingApprovalNames: widget.pendingApprovalNames,
          ) ==
          RoomActionCategory.approval;
      final isWarmActive = isHubToolRunning(entry) || isApproval;
      final statusColor = isErr
          ? colors.statusDanger
          : isWarmActive
          ? style.accentWarm
          : style.inkMuted;
      return Row(
        children: [
          StatusDot(color: statusColor, size: 5, pulsing: isWarmActive),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              formatToolStepLabel(entry.title ?? '', kind: entry.kind),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(
                isErr ? colors.statusDanger : style.inkPrimary,
                size: 11.5,
                weight: FontWeight.w500,
              ),
            ),
          ),
          if ((entry.status ?? '').trim().isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              entry.status!.trim(),
              style: PolyglotTypography.monoBadge(statusColor, size: 9.5),
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (presentation != null)
          PolyglotToolSummaryCard(
            presentation: presentation,
            onOpenPortal: portalCallback,
          )
        else
          buildFallbackHeader(),
        if (entry.command != null && entry.command!.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              entry.command!.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(style.inkSecondary, size: 11),
            ),
          ),
        if (entry.diffFiles.isNotEmpty || entry.diffs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Wrap(
              spacing: 5,
              runSpacing: 4,
              children: [
                for (final f in <String>{...entry.diffFiles, ...entry.diffs.map((d) => d.path)})
                  if (f.trim().isNotEmpty) KbdBadge(label: formatCrossPlatformWorkspaceName(f)),
              ],
            ),
          ),
        if (!suppressRawOutput &&
            entry.output != null &&
            entry.output!.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              entry.output!.trim(),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(style.inkMuted, size: 10.5),
            ),
          ),
      ],
    );
  }
}
