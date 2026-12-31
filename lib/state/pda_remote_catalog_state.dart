import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_attachments.dart';

/// Immutable image asset descriptor projected from `DetailPageItem`
/// (`kind == DetailKind.image`) for on-demand HTTP rendering (`ADR 0007 §4.6`).
@immutable
final class PdaRemoteImageAssetRef {
  const PdaRemoteImageAssetRef({
    required this.assetId,
    required this.mimeType,
    required this.byteSize,
    required this.source,
    this.width,
    this.height,
    this.sha256,
  });

  final String assetId;
  final String mimeType;
  final int byteSize;
  final EntryAssetSource source;
  final int? width;
  final int? height;
  final String? sha256;

  @override
  bool operator ==(Object other) =>
      other is PdaRemoteImageAssetRef &&
      other.assetId == assetId &&
      other.mimeType == mimeType &&
      other.byteSize == byteSize &&
      other.source == source &&
      other.width == width &&
      other.height == height &&
      other.sha256 == sha256;

  @override
  int get hashCode =>
      Object.hash(assetId, mimeType, byteSize, source, width, height, sha256);
}

/// Catalog metadata and on-demand detail load state attached to a single remote
/// transcript entry (or nested `landedTrace` item) (`ADR 0007 §2.4`).
@immutable
final class PdaRemoteCatalogEntryMeta {
  const PdaRemoteCatalogEntryMeta({
    this.toolName,
    this.portal,
    this.changedFiles = const <ToolFileChangeSummary>[],
    this.detailParts = const <DetailPartSummary>[],
    this.detailTag,
    this.durationMs,
    this.isDetailLoading = false,
    this.isDetailLoaded = false,
    this.isDetailIncomplete = false,
    this.isDetailStale = false,
    this.detailError,
    this.detailTimedOut = false,
    this.isTextIncomplete = false,
    this.imageAssets = const <PdaRemoteImageAssetRef>[],
  });

  final String? toolName;
  final SessionPortalMeta? portal;
  final List<ToolFileChangeSummary> changedFiles;
  final List<DetailPartSummary> detailParts;
  final String? detailTag;
  final int? durationMs;

  final bool isDetailLoading;
  final bool isDetailLoaded;
  final bool isDetailIncomplete;

  /// True when previously rendered detail content was retained across a
  /// snapshot resync (`detailTag` changed) or WebSocket disconnect so the card
  /// never silently blanks and clearly surfaces a stale/retry notice.
  final bool isDetailStale;
  final String? detailError;
  final bool detailTimedOut;
  final bool isTextIncomplete;
  final List<PdaRemoteImageAssetRef> imageAssets;

  /// Whether the catalog entry advertises any on-demand detail parts.
  bool get hasDetailContent =>
      detailParts.isNotEmpty || (detailTag != null && detailTag!.isNotEmpty);

  int get totalDetailBytes {
    var total = 0;
    for (final p in detailParts) {
      total += p.byteSize;
    }
    return total;
  }

  int get totalAddedLines {
    var total = 0;
    for (final f in changedFiles) {
      total += f.addedLines;
    }
    return total;
  }

  int get totalRemovedLines {
    var total = 0;
    for (final f in changedFiles) {
      total += f.removedLines;
    }
    return total;
  }

  PdaRemoteCatalogEntryMeta copyWith({
    String? toolName,
    SessionPortalMeta? portal,
    List<ToolFileChangeSummary>? changedFiles,
    List<DetailPartSummary>? detailParts,
    String? detailTag,
    int? durationMs,
    bool? isDetailLoading,
    bool? isDetailLoaded,
    bool? isDetailIncomplete,
    bool? isDetailStale,
    String? detailError,
    bool clearDetailError = false,
    bool? detailTimedOut,
    bool? isTextIncomplete,
    List<PdaRemoteImageAssetRef>? imageAssets,
  }) => PdaRemoteCatalogEntryMeta(
    toolName: toolName ?? this.toolName,
    portal: portal ?? this.portal,
    changedFiles: changedFiles ?? this.changedFiles,
    detailParts: detailParts ?? this.detailParts,
    detailTag: detailTag ?? this.detailTag,
    durationMs: durationMs ?? this.durationMs,
    isDetailLoading: isDetailLoading ?? this.isDetailLoading,
    isDetailLoaded: isDetailLoaded ?? this.isDetailLoaded,
    isDetailIncomplete: isDetailIncomplete ?? this.isDetailIncomplete,
    isDetailStale: isDetailStale ?? this.isDetailStale,
    detailError: clearDetailError ? null : (detailError ?? this.detailError),
    detailTimedOut: detailTimedOut ?? this.detailTimedOut,
    isTextIncomplete: isTextIncomplete ?? this.isTextIncomplete,
    imageAssets: imageAssets ?? this.imageAssets,
  );
}

/// Paginated detail load state for an oversized pending remote approval
/// (`ADR 0007 §4.7`).
@immutable
final class PdaRemoteApprovalDetailState {
  const PdaRemoteApprovalDetailState({
    required this.approvalId,
    this.commandPreview,
    this.changedFiles = const <ToolFileChangeSummary>[],
    this.detailParts = const <DetailPartSummary>[],
    this.loadedText = '',
    this.loadedDiffs = const <HubRemoteDiff>[],
    this.loadedTerminalOutput = '',
    this.detailTag,
    this.hasMoreDetail = false,
    this.nextCursor,
    this.isLoadingMore = false,
    this.loadMoreError,
  });

  final String approvalId;
  final String? commandPreview;
  final List<ToolFileChangeSummary> changedFiles;
  final List<DetailPartSummary> detailParts;
  final String loadedText;
  final List<HubRemoteDiff> loadedDiffs;
  final String loadedTerminalOutput;
  final String? detailTag;
  final bool hasMoreDetail;
  final DetailPageCursor? nextCursor;
  final bool isLoadingMore;
  final String? loadMoreError;

  PdaRemoteApprovalDetailState copyWith({
    String? commandPreview,
    List<ToolFileChangeSummary>? changedFiles,
    List<DetailPartSummary>? detailParts,
    String? loadedText,
    List<HubRemoteDiff>? loadedDiffs,
    String? loadedTerminalOutput,
    String? detailTag,
    bool? hasMoreDetail,
    DetailPageCursor? nextCursor,
    bool clearNextCursor = false,
    bool? isLoadingMore,
    String? loadMoreError,
    bool clearLoadMoreError = false,
  }) => PdaRemoteApprovalDetailState(
    approvalId: approvalId,
    commandPreview: commandPreview ?? this.commandPreview,
    changedFiles: changedFiles ?? this.changedFiles,
    detailParts: detailParts ?? this.detailParts,
    loadedText: loadedText ?? this.loadedText,
    loadedDiffs: loadedDiffs ?? this.loadedDiffs,
    loadedTerminalOutput: loadedTerminalOutput ?? this.loadedTerminalOutput,
    detailTag: detailTag ?? this.detailTag,
    hasMoreDetail: hasMoreDetail ?? this.hasMoreDetail,
    nextCursor: clearNextCursor ? null : (nextCursor ?? this.nextCursor),
    isLoadingMore: isLoadingMore ?? this.isLoadingMore,
    loadMoreError: clearLoadMoreError
        ? null
        : (loadMoreError ?? this.loadMoreError),
  );
}

/// Session-scoped remote catalog overlay tracked alongside
/// [RemoteSessionMirror] in [PdaSessionMirrorStore].
@immutable
final class PdaRemoteSessionCatalogOverlay {
  const PdaRemoteSessionCatalogOverlay({
    this.entryMetaById = const <String, PdaRemoteCatalogEntryMeta>{},
    this.approvalDetailById = const <String, PdaRemoteApprovalDetailState>{},
    this.subscribeError,
  });

  final Map<String, PdaRemoteCatalogEntryMeta> entryMetaById;
  final Map<String, PdaRemoteApprovalDetailState> approvalDetailById;
  final String? subscribeError;

  static String metaKey(String entryId, {String? traceEntryId}) =>
      (traceEntryId != null && traceEntryId.isNotEmpty)
      ? '$entryId/$traceEntryId'
      : entryId;

  PdaRemoteCatalogEntryMeta? entryMeta(
    String entryId, {
    String? traceEntryId,
  }) => entryMetaById[metaKey(entryId, traceEntryId: traceEntryId)];

  PdaRemoteApprovalDetailState? approvalDetail(String approvalId) =>
      approvalDetailById[approvalId];

  PdaRemoteSessionCatalogOverlay withEntryMeta(
    String key,
    PdaRemoteCatalogEntryMeta meta,
  ) => copyWith(
    entryMetaById: Map<String, PdaRemoteCatalogEntryMeta>.unmodifiable(
      <String, PdaRemoteCatalogEntryMeta>{...entryMetaById, key: meta},
    ),
  );

  PdaRemoteSessionCatalogOverlay withApprovalDetail(
    PdaRemoteApprovalDetailState detail,
  ) => copyWith(
    approvalDetailById: Map<String, PdaRemoteApprovalDetailState>.unmodifiable(
      <String, PdaRemoteApprovalDetailState>{
        ...approvalDetailById,
        detail.approvalId: detail,
      },
    ),
  );

  PdaRemoteSessionCatalogOverlay withoutApprovalDetail(String approvalId) {
    if (!approvalDetailById.containsKey(approvalId)) return this;
    final next = Map<String, PdaRemoteApprovalDetailState>.of(
      approvalDetailById,
    )..remove(approvalId);
    return copyWith(
      approvalDetailById:
          Map<String, PdaRemoteApprovalDetailState>.unmodifiable(next),
    );
  }

  PdaRemoteSessionCatalogOverlay copyWith({
    Map<String, PdaRemoteCatalogEntryMeta>? entryMetaById,
    Map<String, PdaRemoteApprovalDetailState>? approvalDetailById,
    String? subscribeError,
    bool clearSubscribeError = false,
  }) => PdaRemoteSessionCatalogOverlay(
    entryMetaById: entryMetaById ?? this.entryMetaById,
    approvalDetailById: approvalDetailById ?? this.approvalDetailById,
    subscribeError: clearSubscribeError
        ? null
        : (subscribeError ?? this.subscribeError),
  );
}

/// Live signal emitted when a remote catalog delta updates a running entry's
/// `detailTag`, allowing [PdaRemoteDetailManager] to pull updates strictly for
/// currently-expanded cards (`ADR 0007 §4.5`).
@immutable
final class PdaRunningDetailSignal {
  const PdaRunningDetailSignal({
    required this.entryId,
    required this.detailTag,
    this.traceEntryId,
  });

  final String entryId;
  final String? traceEntryId;
  final String detailTag;
}

/// Pure-Dart projection helpers translating strict ADR 0007 catalog wire
/// models into mobile [HubRemoteTranscriptEntry], [HubRemoteApprovalRequest],
/// and [PdaRemoteSessionCatalogOverlay] structures.
abstract final class PdaCatalogProjection {
  /// Projects a single validated [CatalogEntry] into a
  /// [HubRemoteTranscriptEntry] while recording its catalog metadata in
  /// [metaOut] and reassembling multi-page prose slices via [proseReassemblers].
  static HubRemoteTranscriptEntry catalogEntryToMirrorEntry(
    CatalogEntry entry, {
    required Map<String, PdaRemoteCatalogEntryMeta> metaOut,
    required Map<String, TextSliceReassembler> proseReassemblers,
    String? fallbackAgentId,
    bool forceIncompleteText = false,
    void Function(String entryId, List<PdaEntryAttachmentSummary> attachments)?
    onAttachments,
  }) {
    final ts = DateTime.tryParse(entry.timestamp)?.toUtc() ?? DateTime.now().toUtc();

    switch (entry) {
      case UserPromptCatalogEntry():
        final textState = _ingestProseSlice(
          entryId: entry.id,
          text: entry.text,
          slice: entry.textSlice,
          proseReassemblers: proseReassemblers,
          forceIncomplete: forceIncompleteText,
        );
        if (textState.isIncomplete || metaOut.containsKey(entry.id)) {
          metaOut[entry.id] =
              (metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta()).copyWith(
                isTextIncomplete: textState.isIncomplete,
              );
        }
        if (entry.attachments.isNotEmpty) {
          onAttachments?.call(
            entry.id,
            PdaEntryAttachmentSummary.listFromJson(entry.attachments),
          );
        }
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'user_prompt',
          timestamp: ts,
          text: textState.text,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
        );

      case AssistantMessageCatalogEntry():
        final textState = _ingestProseSlice(
          entryId: entry.id,
          text: entry.text,
          slice: entry.textSlice,
          proseReassemblers: proseReassemblers,
          forceIncomplete: forceIncompleteText,
        );
        if (textState.isIncomplete || metaOut.containsKey(entry.id)) {
          metaOut[entry.id] =
              (metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta()).copyWith(
                isTextIncomplete: textState.isIncomplete,
              );
        }
        final traceEntries = <HubRemoteTranscriptEntry>[
          for (final t in entry.landedTrace)
            _landedTraceToMirrorEntry(
              parentEntryId: entry.id,
              trace: t,
              metaOut: metaOut,
              fallbackAgentId: entry.agentId ?? fallbackAgentId,
            ),
        ];
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'assistant_message',
          timestamp: ts,
          text: textState.text,
          isStreaming: entry.isStreaming,
          agentId: entry.agentId ?? fallbackAgentId,
          modelLabel: entry.modelLabel,
          durationMs: entry.turnDurationMs,
          branchId: entry.branchId,
          subagentId: entry.subagentId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          summaryOfBranchId: entry.summaryOfBranchId,
          mergeGroupId: entry.mergeGroupId,
          landedBy: entry.landedBy,
          landedTrace: List<HubRemoteTranscriptEntry>.unmodifiable(
            traceEntries,
          ),
          turnMeta: entry.turnMeta,
        );

      case ThoughtCatalogEntry():
        final prev = metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta();
        metaOut[entry.id] = prev.copyWith(
          detailParts: entry.details,
          detailTag: entry.detailTag,
          durationMs: entry.durationMs,
        );
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'thought',
          timestamp: ts,
          text: '',
          isStreaming: entry.completedAt == null,
          agentId: entry.agentId ?? fallbackAgentId,
          durationMs: entry.durationMs,
          branchId: entry.branchId,
          subagentId: entry.subagentId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
        );

      case ToolCallCatalogEntry():
        final prev = metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta();
        metaOut[entry.id] = prev.copyWith(
          toolName: entry.toolName,
          portal: entry.portal,
          changedFiles: entry.changedFiles,
          detailParts: entry.details,
          detailTag: entry.detailTag,
          durationMs: entry.durationMs,
        );
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'tool_call',
          timestamp: ts,
          title: entry.title,
          status: entry.status,
          kind: entry.kind.wireName,
          toolCallId: entry.toolCallId,
          diffFiles: List<String>.unmodifiable(<String>[
            for (final f in entry.changedFiles) f.path,
          ]),
          agentId: entry.agentId ?? fallbackAgentId,
          durationMs: entry.durationMs,
          branchId: entry.branchId,
          subagentId: entry.subagentId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
          turnMeta: entry.turnMeta,
        );

      case LocalShellCatalogEntry():
        final prev = metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta();
        metaOut[entry.id] = prev.copyWith(
          detailParts: entry.details,
          detailTag: entry.detailTag,
          durationMs: entry.durationMs,
        );
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'local_shell',
          timestamp: ts,
          command: entry.command,
          workingDirectory: entry.workingDirectory,
          stdout: '',
          stderr: '',
          exitCode: entry.exitCode,
          isRunning: entry.isRunning,
          sharedWithAgent: entry.sharedWithAgent,
          contextDelivered: entry.contextDelivered,
          durationMs: entry.durationMs,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
        );

      case CompactionCatalogEntry():
        final rawSummary = entry.summary ?? '';
        final textState = _ingestProseSlice(
          entryId: entry.id,
          text: rawSummary,
          slice: entry.summarySlice,
          proseReassemblers: proseReassemblers,
          forceIncomplete: forceIncompleteText,
        );
        if (textState.isIncomplete || metaOut.containsKey(entry.id)) {
          metaOut[entry.id] =
              (metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta()).copyWith(
                isTextIncomplete: textState.isIncomplete,
              );
        }
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'compaction',
          timestamp: ts,
          text: textState.text,
          summary: textState.text,
          status: entry.status,
          error: entry.error,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
        );

      case ProviderHandoffCatalogEntry():
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'provider_handoff',
          timestamp: ts,
          text: entry.summaryNote ?? '',
          title: entry.toAgentName,
          modelLabel: entry.toModelLabel,
          agentId: entry.toAgentId,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
        );

      case ChildCompletionCatalogEntry():
        String? summary = entry.summary;
        if (entry.summary != null && entry.summarySlice != null) {
          final textState = _ingestProseSlice(
            entryId: entry.id,
            text: entry.summary!,
            slice: entry.summarySlice!,
            proseReassemblers: proseReassemblers,
            forceIncomplete: forceIncompleteText,
          );
          summary = textState.text;
          if (textState.isIncomplete) {
            metaOut[entry.id] =
                (metaOut[entry.id] ?? const PdaRemoteCatalogEntryMeta())
                    .copyWith(isTextIncomplete: true);
          }
        }
        return HubRemoteTranscriptEntry(
          id: entry.id,
          type: 'child_completion',
          timestamp: ts,
          text: summary ?? '',
          summary: summary,
          title: entry.childTitle,
          status: entry.status,
          error: entry.error,
          childSessionId: entry.childSessionId,
          childTitle: entry.childTitle,
          sourceNodeId: entry.sourceNodeId,
          branchId: entry.branchId,
          detached: entry.detached,
          detachedAtEpoch: entry.detachedAtEpoch,
        );
    }
  }

  static HubRemoteTranscriptEntry _landedTraceToMirrorEntry({
    required String parentEntryId,
    required LandedTraceCatalogEntry trace,
    required Map<String, PdaRemoteCatalogEntryMeta> metaOut,
    String? fallbackAgentId,
  }) {
    final ts = DateTime.tryParse(trace.timestamp) ?? DateTime.now().toUtc();
    final compositeKey = PdaRemoteSessionCatalogOverlay.metaKey(
      parentEntryId,
      traceEntryId: trace.id,
    );
    switch (trace) {
      case ThoughtLandedTraceCatalogEntry():
        final prev =
            metaOut[compositeKey] ?? const PdaRemoteCatalogEntryMeta();
        metaOut[compositeKey] = prev.copyWith(
          detailParts: trace.details,
          detailTag: trace.detailTag,
          durationMs: trace.durationMs,
        );
        return HubRemoteTranscriptEntry(
          id: trace.id,
          type: 'thought',
          timestamp: ts,
          text: '',
          isStreaming: trace.completedAt == null,
          agentId: trace.agentId ?? fallbackAgentId,
          modelLabel: trace.modelLabel,
          durationMs: trace.durationMs,
          branchId: trace.branchId,
          detached: trace.detached,
          detachedAtEpoch: trace.detachedAtEpoch,
        );

      case ToolCallLandedTraceCatalogEntry():
        final prev =
            metaOut[compositeKey] ?? const PdaRemoteCatalogEntryMeta();
        metaOut[compositeKey] = prev.copyWith(
          toolName: trace.toolName,
          portal: trace.portal,
          changedFiles: trace.changedFiles,
          detailParts: trace.details,
          detailTag: trace.detailTag,
          durationMs: trace.durationMs,
        );
        return HubRemoteTranscriptEntry(
          id: trace.id,
          type: 'tool_call',
          timestamp: ts,
          title: trace.title,
          status: trace.status,
          kind: trace.kind.wireName,
          toolCallId: trace.toolCallId,
          diffFiles: List<String>.unmodifiable(<String>[
            for (final f in trace.changedFiles) f.path,
          ]),
          agentId: trace.agentId ?? fallbackAgentId,
          durationMs: trace.durationMs,
          branchId: trace.branchId,
          detached: trace.detached,
          detachedAtEpoch: trace.detachedAtEpoch,
        );
    }
  }

  /// Rebuilds a [HubRemoteTranscriptEntry] preserving all fields while
  /// overriding fields that [HubRemoteTranscriptEntry.copyWith] does not expose.
  static HubRemoteTranscriptEntry rebuildEntry(
    HubRemoteTranscriptEntry base, {
    String? text,
    bool? isStreaming,
    String? title,
    String? status,
    String? kind,
    String? command,
    String? output,
    Object? rawInput,
    bool replaceRawInput = false,
    List<String>? diffFiles,
    List<HubRemoteDiff>? diffs,
    String? stdout,
    String? stderr,
    int? exitCode,
    bool? isRunning,
    int? durationMs,
    List<HubRemoteTranscriptEntry>? landedTrace,
  }) => HubRemoteTranscriptEntry(
    id: base.id,
    type: base.type,
    timestamp: base.timestamp,
    text: text ?? base.text,
    isStreaming: isStreaming ?? base.isStreaming,
    agentId: base.agentId,
    modelLabel: base.modelLabel,
    title: title ?? base.title,
    status: status ?? base.status,
    kind: kind ?? base.kind,
    command: command ?? base.command,
    output: output ?? base.output,
    error: base.error,
    summary: base.summary,
    childSessionId: base.childSessionId,
    childTitle: base.childTitle,
    sourceNodeId: base.sourceNodeId,
    toolCallId: base.toolCallId,
    rawInput: replaceRawInput ? rawInput : (rawInput ?? base.rawInput),
    diffFiles: diffFiles ?? base.diffFiles,
    diffs: diffs ?? base.diffs,
    senderDeviceName: base.senderDeviceName,
    workingDirectory: base.workingDirectory,
    stdout: stdout ?? base.stdout,
    stderr: stderr ?? base.stderr,
    exitCode: exitCode ?? base.exitCode,
    isRunning: isRunning ?? base.isRunning,
    sharedWithAgent: base.sharedWithAgent,
    contextDelivered: base.contextDelivered,
    durationMs: durationMs ?? base.durationMs,
    branchId: base.branchId,
    subagentId: base.subagentId,
    detached: base.detached,
    detachedAtEpoch: base.detachedAtEpoch,
    summaryOfBranchId: base.summaryOfBranchId,
    mergeGroupId: base.mergeGroupId,
    landedBy: base.landedBy,
    landedTrace: landedTrace ?? base.landedTrace,
    turnMeta: base.turnMeta,
  );

  static ({String text, bool isIncomplete}) _ingestProseSlice({
    required String entryId,
    required String text,
    required TextByteSlice? slice,
    required Map<String, TextSliceReassembler> proseReassemblers,
    required bool forceIncomplete,
  }) {
    if (slice == null) {
      return (text: text, isIncomplete: false);
    }
    final reasm = proseReassemblers.putIfAbsent(
      entryId,
      TextSliceReassembler.new,
    );
    reasm.addSlice(text, slice);
    final incomplete =
        forceIncomplete || reasm.hasIntegrityError || !reasm.isComplete;
    return (text: reasm.buildText(), isIncomplete: incomplete);
  }

  /// Returns true when [entry] already holds non-empty rendered detail content
  /// (so snapshot resyncs / disconnects preserve it instead of blanking).
  static bool hasCachedDetailBody(HubRemoteTranscriptEntry entry) {
    switch (entry.type) {
      case 'thought':
        return entry.text.isNotEmpty;
      case 'local_shell':
        return entry.stdout.isNotEmpty || entry.stderr.isNotEmpty;
      case 'tool_call':
        return entry.rawInput != null ||
            (entry.output != null && entry.output!.isNotEmpty) ||
            entry.diffs.isNotEmpty;
      case 'assistant_message':
        return entry.landedTrace.any(hasCachedDetailBody);
      default:
        return false;
    }
  }

  /// Carries already-rendered detail content from [prev] onto a freshly
  /// projected catalog [next] entry so snapshot resyncs and delta updates
  /// never silently blank expanded cards (`ADR 0007 §2.4`).
  static HubRemoteTranscriptEntry carryCachedDetailBody(
    HubRemoteTranscriptEntry next,
    HubRemoteTranscriptEntry prev,
  ) {
    if (next.type == 'thought') {
      if (next.text.isEmpty && prev.text.isNotEmpty) {
        return next.copyWith(text: prev.text);
      }
      return next;
    }
    if (next.type == 'local_shell') {
      if (next.stdout.isEmpty &&
          next.stderr.isEmpty &&
          (prev.stdout.isNotEmpty || prev.stderr.isNotEmpty)) {
        return rebuildEntry(next, stdout: prev.stdout, stderr: prev.stderr);
      }
      return next;
    }
    if (next.type == 'tool_call') {
      final hasPrev =
          prev.rawInput != null ||
          (prev.output != null && prev.output!.isNotEmpty) ||
          prev.diffs.isNotEmpty;
      if (hasPrev) {
        return rebuildEntry(
          next,
          rawInput: next.rawInput ?? prev.rawInput,
          output: (next.output != null && next.output!.isNotEmpty)
              ? next.output
              : prev.output,
          diffs: next.diffs.isNotEmpty ? next.diffs : prev.diffs,
          diffFiles: next.diffFiles.isNotEmpty
              ? next.diffFiles
              : prev.diffFiles,
        );
      }
      return next;
    }
    if (next.landedTrace.isNotEmpty && prev.landedTrace.isNotEmpty) {
      final prevById = <String, HubRemoteTranscriptEntry>{
        for (final t in prev.landedTrace) t.id: t,
      };
      var changed = false;
      final carried = <HubRemoteTranscriptEntry>[];
      for (final t in next.landedTrace) {
        final prevTrace = prevById[t.id];
        if (prevTrace != null) {
          final merged = carryCachedDetailBody(t, prevTrace);
          if (!identical(merged, t)) changed = true;
          carried.add(merged);
        } else {
          carried.add(t);
        }
      }
      if (changed) {
        return rebuildEntry(
          next,
          landedTrace: List<HubRemoteTranscriptEntry>.unmodifiable(carried),
        );
      }
    }
    return next;
  }

  /// Projects reassembled detail parts from [reassembler] onto the target
  /// transcript entry (or nested `landedTrace` item), preserving any already
  /// rendered content when a reload fails or times out before new parts arrive.
  static ({
    List<HubRemoteTranscriptEntry> entries,
    PdaRemoteSessionCatalogOverlay overlay,
  })
  applyReassembledEntryDetail({
    required List<HubRemoteTranscriptEntry> entries,
    required PdaRemoteSessionCatalogOverlay overlay,
    required String entryId,
    String? traceEntryId,
    required EntryDetailReassembler reassembler,
    required bool isLoading,
    String? error,
    bool timedOut = false,
  }) {
    final metaKey = PdaRemoteSessionCatalogOverlay.metaKey(
      entryId,
      traceEntryId: traceEntryId,
    );
    final prevMeta =
        overlay.entryMetaById[metaKey] ?? const PdaRemoteCatalogEntryMeta();

    final parts = reassembler.parts;
    final hasFreshParts = parts.isNotEmpty;
    final imageRefs = <PdaRemoteImageAssetRef>[];

    for (final p in parts) {
      if (p.kind == DetailKind.image &&
          p.imageAssetId != null &&
          p.imageSource != null) {
        imageRefs.add(
          PdaRemoteImageAssetRef(
            assetId: p.imageAssetId!,
            mimeType: p.imageMimeType ?? 'image/png',
            byteSize: p.imageByteSize ?? 0,
            source: p.imageSource!,
            width: p.imageWidth,
            height: p.imageHeight,
            sha256: p.imageSha256,
          ),
        );
      }
    }

    final catalogTag = prevMeta.detailTag;
    final bodyTag = reassembler.detailTag;
    final hasCatalogTag = catalogTag != null && catalogTag.isNotEmpty;
    final tagMatchesCatalog =
        !hasCatalogTag || (bodyTag != null && bodyTag == catalogTag);
    final completedCleanly =
        !isLoading &&
        error == null &&
        !reassembler.hasMore &&
        !reassembler.isIncomplete &&
        tagMatchesCatalog;
    // `meta.detailTag` is strictly owned by catalog snapshots/deltas so
    // collapsing or leaving mid-refresh cannot overwrite a newer catalog tag
    // with an older cached reassembler tag.
    final nextMeta = prevMeta.copyWith(
      isDetailLoading: isLoading,
      isDetailLoaded: tagMatchesCatalog
          ? (prevMeta.isDetailLoaded || completedCleanly)
          : false,
      isDetailIncomplete:
          reassembler.isIncomplete ||
          reassembler.hasCrossPageTagMismatch ||
          (error != null && reassembler.hasMore) ||
          (!hasFreshParts && error != null && prevMeta.isDetailIncomplete),
      isDetailStale: completedCleanly ? false : prevMeta.isDetailStale,
      detailError: error,
      clearDetailError: error == null,
      detailTimedOut: timedOut,
      imageAssets: hasFreshParts
          ? List<PdaRemoteImageAssetRef>.unmodifiable(imageRefs)
          : prevMeta.imageAssets,
    );

    final nextOverlay = overlay.withEntryMeta(metaKey, nextMeta);
    if (!hasFreshParts) {
      // Preserve previously rendered body if a reload/retry has not produced
      // fresh parts yet or errored out.
      return (entries: entries, overlay: nextOverlay);
    }

    final nextEntries = List<HubRemoteTranscriptEntry>.of(entries);
    final idx = nextEntries.indexWhere((e) => e.id == entryId);
    if (idx >= 0) {
      if (traceEntryId != null && traceEntryId.isNotEmpty) {
        final parent = nextEntries[idx];
        final updatedTrace = parent.landedTrace
            .map(
              (t) => t.id == traceEntryId
                  ? _applyPartsToEntry(t, parts)
                  : t,
            )
            .toList(growable: false);
        nextEntries[idx] = rebuildEntry(
          parent,
          landedTrace: List<HubRemoteTranscriptEntry>.unmodifiable(
            updatedTrace,
          ),
        );
      } else {
        nextEntries[idx] = _applyPartsToEntry(nextEntries[idx], parts);
      }
    }

    return (
      entries: List<HubRemoteTranscriptEntry>.unmodifiable(nextEntries),
      overlay: nextOverlay,
    );
  }

  static HubRemoteTranscriptEntry _applyPartsToEntry(
    HubRemoteTranscriptEntry entry,
    List<ReassembledDetailPart> parts,
  ) {
    if (entry.type == 'thought') {
      final buf = StringBuffer();
      for (final p in parts) {
        if (p.kind == DetailKind.thought && p.text != null) {
          buf.write(p.text);
        }
      }
      return entry.copyWith(text: buf.toString());
    }

    if (entry.type == 'local_shell') {
      final stdoutBuf = StringBuffer();
      final stderrBuf = StringBuffer();
      for (final p in parts) {
        if (p.kind == DetailKind.shellStdout && p.text != null) {
          stdoutBuf.write(p.text);
        } else if (p.kind == DetailKind.shellStderr && p.text != null) {
          stderrBuf.write(p.text);
        }
      }
      return rebuildEntry(
        entry,
        stdout: stdoutBuf.toString(),
        stderr: stderrBuf.toString(),
      );
    }

    if (entry.type == 'tool_call') {
      Object? rawInput = entry.rawInput;
      final outputSegments = <String>[];
      final diffs = <HubRemoteDiff>[];
      final diffFiles = <String>[...entry.diffFiles];
      final seenDiffFiles = diffFiles.toSet();
      String? command = entry.command;

      for (final p in parts) {
        switch (p.kind) {
          case DetailKind.toolInput:
            if (p.text != null && p.text!.isNotEmpty) {
              final decoded = _decodeToolInputMap(p.text!);
              rawInput = decoded;
              final cmd = decoded['command'];
              if (cmd is String && cmd.trim().isNotEmpty) {
                command = cmd.trim();
              }
            }
          case DetailKind.toolOutput:
            if (p.text != null && p.text!.isNotEmpty) {
              outputSegments.add(p.text!);
            }
          case DetailKind.terminal:
            if (p.terminalCommand != null &&
                p.terminalCommand!.trim().isNotEmpty) {
              command = p.terminalCommand!.trim();
            }
            if (p.text != null && p.text!.isNotEmpty) {
              outputSegments.add(p.text!);
            }
          case DetailKind.diff:
            final path = p.diffPath ?? '';
            if (path.isNotEmpty) {
              diffs.add(
                HubRemoteDiff(
                  path: path,
                  oldText: p.diffOldText,
                  newText: p.diffNewText ?? '',
                ),
              );
              if (seenDiffFiles.add(path)) {
                diffFiles.add(path);
              }
            }
          case DetailKind.image:
          case DetailKind.thought:
          case DetailKind.shellStdout:
          case DetailKind.shellStderr:
            break;
        }
      }

      return rebuildEntry(
        entry,
        command: command,
        rawInput: rawInput,
        output: outputSegments.isNotEmpty
            ? outputSegments.join('\n')
            : entry.output,
        diffs: diffs.isNotEmpty
            ? List<HubRemoteDiff>.unmodifiable(diffs)
            : entry.diffs,
        diffFiles: List<String>.unmodifiable(diffFiles),
      );
    }

    return entry;
  }

  static Map<String, Object?> _decodeToolInputMap(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return Map<String, Object?>.unmodifiable(
            decoded.map((k, v) => MapEntry(k.toString(), v)),
          );
        }
      } catch (_) {
        // Partial/truncated JSON falls back to raw text wrapper.
      }
    }
    return Map<String, Object?>.unmodifiable(<String, Object?>{'raw': raw});
  }

  /// Translates a validated [PaginatedApprovalRequestedEvent] into mobile's
  /// [HubRemoteApprovalRequest] plus its initial [PdaRemoteApprovalDetailState]
  /// (`ADR 0007 §4.7`).
  static ({
    HubRemoteApprovalRequest request,
    PdaRemoteApprovalDetailState? detailState,
    EntryDetailReassembler? initialReassembler,
  })
  buildApprovalFromPaginatedEvent(
    PaginatedApprovalRequestedEvent event, {
    required String resolvedNodeId,
  }) {
    final perm = event.permission;
    HubRemotePendingPermission? summaryPerm;
    PdaRemoteApprovalDetailState? detailState;
    EntryDetailReassembler? initialReassembler;

    if (perm != null) {
      final reassembler = EntryDetailReassembler();
      reassembler.applyInlineApprovalItems(
        items: perm.inlineDetail,
        hasMoreDetail: perm.hasMoreDetail,
        nextDetailCursor: perm.nextDetailCursor,
      );
      final extracted = _extractApprovalParts(reassembler.parts);
      final toolCallMap = <String, Object?>{
        if (perm.toolCallId != null) 'toolCallId': perm.toolCallId,
        if (perm.toolName != null) 'name': perm.toolName,
        if (perm.title != null) 'title': perm.title,
        if (perm.kind != null) 'kind': perm.kind,
        if (perm.changedFiles.isNotEmpty)
          'locations': <Map<String, Object?>>[
            for (final f in perm.changedFiles) <String, Object?>{'path': f.path},
          ],
        if (extracted.rawInput != null) 'rawInput': extracted.rawInput,
      };
      summaryPerm = HubRemotePendingPermission(
        toolCallId: perm.toolCallId,
        toolName: perm.toolName,
        title: perm.title,
        kind: perm.kind,
        commandPreview: perm.commandPreview,
        toolCall: Map<String, Object?>.unmodifiable(toolCallMap),
        options: perm.options
            .map(HubRemotePermissionOption.fromJson)
            .toList(growable: false),
      );
      detailState = PdaRemoteApprovalDetailState(
        approvalId: event.approvalId,
        commandPreview: perm.commandPreview,
        changedFiles: perm.changedFiles,
        detailParts: perm.details,
        loadedText: extracted.loadedText,
        loadedDiffs: extracted.diffs,
        loadedTerminalOutput: extracted.terminalOutput,
        detailTag: reassembler.detailTag,
        hasMoreDetail: perm.hasMoreDetail || reassembler.hasMore,
        nextCursor: perm.nextDetailCursor ?? reassembler.nextCursor,
      );
      initialReassembler = reassembler;
    }

    final req = HubRemoteApprovalRequest(
      approvalId: event.approvalId,
      nodeId: resolvedNodeId,
      sessionId: event.sessionId,
      kind: event.kind,
      receivedAt: DateTime.tryParse(event.receivedAt) ?? DateTime.now().toUtc(),
      branchId: event.branchId,
      permission: summaryPerm,
      question: event.question?.toJson(),
    );

    return (
      request: req,
      detailState: detailState,
      initialReassembler: initialReassembler,
    );
  }

  /// Projects updated [reassembler] pages onto an existing
  /// [PdaRemoteApprovalDetailState].
  static PdaRemoteApprovalDetailState applyApprovalDetailReassembler(
    PdaRemoteApprovalDetailState prev,
    EntryDetailReassembler reassembler, {
    required bool isLoadingMore,
    String? loadMoreError,
  }) {
    final extracted = _extractApprovalParts(reassembler.parts);
    return prev.copyWith(
      loadedText: extracted.loadedText.isNotEmpty
          ? extracted.loadedText
          : prev.loadedText,
      loadedDiffs: extracted.diffs.isNotEmpty
          ? extracted.diffs
          : prev.loadedDiffs,
      loadedTerminalOutput: extracted.terminalOutput.isNotEmpty
          ? extracted.terminalOutput
          : prev.loadedTerminalOutput,
      detailTag: reassembler.detailTag ?? prev.detailTag,
      hasMoreDetail: reassembler.hasMore,
      nextCursor: reassembler.nextCursor,
      clearNextCursor: reassembler.nextCursor == null,
      isLoadingMore: isLoadingMore,
      loadMoreError: loadMoreError,
      clearLoadMoreError: loadMoreError == null,
    );
  }

  static ({
    String loadedText,
    List<HubRemoteDiff> diffs,
    String terminalOutput,
    Object? rawInput,
  })
  _extractApprovalParts(List<ReassembledDetailPart> parts) {
    final textBuf = StringBuffer();
    final terminalBuf = StringBuffer();
    final diffs = <HubRemoteDiff>[];
    Object? rawInput;

    for (final p in parts) {
      switch (p.kind) {
        case DetailKind.toolInput:
          if (p.text != null && p.text!.isNotEmpty) {
            if (textBuf.isNotEmpty) textBuf.writeln();
            textBuf.write(p.text);
            rawInput = _decodeToolInputMap(p.text!);
          }
        case DetailKind.toolOutput:
          if (p.text != null && p.text!.isNotEmpty) {
            if (textBuf.isNotEmpty) textBuf.writeln();
            textBuf.write(p.text);
          }
        case DetailKind.terminal:
          if (p.text != null && p.text!.isNotEmpty) {
            if (terminalBuf.isNotEmpty) terminalBuf.writeln();
            terminalBuf.write(p.text);
          }
        case DetailKind.diff:
          if (p.diffPath != null && p.diffPath!.isNotEmpty) {
            diffs.add(
              HubRemoteDiff(
                path: p.diffPath!,
                oldText: p.diffOldText,
                newText: p.diffNewText ?? '',
              ),
            );
          }
        case DetailKind.image:
        case DetailKind.thought:
        case DetailKind.shellStdout:
        case DetailKind.shellStderr:
          break;
      }
    }

    return (
      loadedText: textBuf.toString(),
      diffs: List<HubRemoteDiff>.unmodifiable(diffs),
      terminalOutput: terminalBuf.toString(),
      rawInput: rawInput,
    );
  }
}
