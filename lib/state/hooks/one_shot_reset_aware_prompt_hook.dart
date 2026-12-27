import 'package:acp/models.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'mobile_session_hook_pipeline.dart';

/// Shared ADR 0008 one-shot `before_prompt` hook base class that fires once on
/// mainline turn 1 and once after a completed compaction or in-thread provider
/// handoff, rewriting ONLY `blocks` (`prompt: null`) to keep visible user
/// transcripts clean.
abstract base class OneShotResetAwarePromptHook extends BaseLifecycleHookRunner
    implements ContextResetAwareHookRunner {
  OneShotResetAwarePromptHook({this.hasExistingTranscriptProvider});

  final bool Function(String sessionId)? hasExistingTranscriptProvider;

  final Set<String> _armedSessions = <String>{};
  final Set<String> _disarmedSessions = <String>{};
  final Map<String, Set<String>> _seenCompletedCompactionIds =
      <String, Set<String>>{};
  final Map<String, Set<String>> _seenProviderHandoffIds =
      <String, Set<String>>{};

  @override
  List<HookSubscription> get protocolSubscriptions => const <HookSubscription>[
    HookSubscription(
      event: ProtocolHookEvent.beforePrompt,
      timeoutMs: defaultBeforePromptHookTimeoutMs,
      failurePolicy: HookFailurePolicy.failOpen,
    ),
  ];

  /// Whether [sessionId] is currently armed for one-shot envelope injection on
  /// its next mainline `before_prompt` invocation.
  bool isArmed(String sessionId) => _armedSessions.contains(sessionId.trim());

  /// Builds the prompt envelope to prepend for [sessionId], or returns `null`
  /// to pass the turn through unmodified.
  String? buildPromptEnvelope(String sessionId);

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) async {
    final sid = context.sessionId.trim();
    if (sid.isNotEmpty) {
      _arm(sid);
    }
    return null;
  }

  @override
  Future<SessionLifecycleHookResult?> onSessionHydrate(
    SessionLifecycleContext context,
  ) async {
    final sid = context.sessionId.trim();
    if (sid.isEmpty) return null;
    final hasTranscript = hasExistingTranscriptProvider?.call(sid) ?? false;
    if (hasTranscript) {
      _disarm(sid);
    } else {
      _arm(sid);
    }
    return null;
  }

  @override
  void seedSeenCompactions(String sessionId, Iterable<String> entryIds) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return;
    final cleanIds = entryIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (cleanIds.isEmpty) return;
    (_seenCompletedCompactionIds[sid] ??= <String>{}).addAll(cleanIds);
  }

  @override
  void seedSeenProviderHandoffs(String sessionId, Iterable<String> entryIds) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return;
    final cleanIds = entryIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (cleanIds.isEmpty) return;
    (_seenProviderHandoffIds[sid] ??= <String>{}).addAll(cleanIds);
  }

  @override
  void onCompactionCompleted(String sessionId, {String? compactionEntryId}) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return;
    final entryId = compactionEntryId?.trim() ?? '';
    if (entryId.isNotEmpty) {
      final seen = _seenCompletedCompactionIds[sid] ??= <String>{};
      if (!seen.add(entryId)) return;
    }
    _arm(sid);
  }

  @override
  void onProviderSwitched(String sessionId, {String? handoffEntryId}) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return;
    final entryId = handoffEntryId?.trim() ?? '';
    if (entryId.isNotEmpty) {
      final seen = _seenProviderHandoffIds[sid] ??= <String>{};
      if (!seen.add(entryId)) return;
    }
    _arm(sid);
  }

  @override
  void onSnapshotResync(
    String sessionId, {
    required Iterable<String> completedCompactionIds,
    required Iterable<String> providerHandoffIds,
    required bool hasTranscript,
  }) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return;
    final isKnown =
        _armedSessions.contains(sid) || _disarmedSessions.contains(sid);
    if (!isKnown) {
      seedSeenCompactions(sid, completedCompactionIds);
      seedSeenProviderHandoffs(sid, providerHandoffIds);
      if (hasTranscript) {
        _disarm(sid);
      }
      return;
    }
    for (final id in completedCompactionIds) {
      onCompactionCompleted(sid, compactionEntryId: id);
    }
    for (final id in providerHandoffIds) {
      onProviderSwitched(sid, handoffEntryId: id);
    }
  }

  @override
  Future<void> onSessionEnd(SessionEndHookContext context) async {
    final sid = context.sessionId.trim();
    if (sid.isEmpty) return;
    _armedSessions.remove(sid);
    _disarmedSessions.remove(sid);
    _seenCompletedCompactionIds.remove(sid);
    _seenProviderHandoffIds.remove(sid);
  }

  @override
  Future<HostHookResultPayload?> onProtocolHook(
    HostHookInvokePayload invoke,
  ) async {
    if (invoke.event != ProtocolHookEvent.beforePrompt) return null;
    if (invoke.branchScope != HookBranchScope.mainline) return null;

    final sid = invoke.sessionId.trim();
    if (sid.isEmpty || !_shouldInject(sid)) return null;

    _disarm(sid);

    final envelope = buildPromptEnvelope(sid);
    if (envelope == null || envelope.trim().isEmpty) return null;

    final rewrittenBlocks = prependEnvelopeToBlocks(
      envelope: envelope,
      existingBlocks: invoke.blocks,
      fallbackPrompt: invoke.prompt,
    );

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.continueAction,
      blocks: rewrittenBlocks,
    );
  }

  bool _shouldInject(String sessionId) {
    if (_armedSessions.contains(sessionId)) return true;
    if (_disarmedSessions.contains(sessionId)) return false;
    final hasTranscript =
        hasExistingTranscriptProvider?.call(sessionId) ?? false;
    if (hasTranscript) {
      _disarm(sessionId);
      return false;
    }
    return true;
  }

  void _arm(String sessionId) {
    _disarmedSessions.remove(sessionId);
    _armedSessions.add(sessionId);
  }

  void _disarm(String sessionId) {
    _armedSessions.remove(sessionId);
    _disarmedSessions.add(sessionId);
  }

  /// Prepends [envelope] onto [existingBlocks] (or [fallbackPrompt] when
  /// [existingBlocks] is empty) without losing non-text attachment blocks.
  static List<ContentBlock> prependEnvelopeToBlocks({
    required String envelope,
    required List<ContentBlock> existingBlocks,
    String? fallbackPrompt,
  }) {
    final cleanEnvelope = envelope.trim();
    if (cleanEnvelope.isEmpty) return existingBlocks;

    if (existingBlocks.isEmpty) {
      final promptText = fallbackPrompt ?? '';
      final combined = promptText.trim().isNotEmpty
          ? '$cleanEnvelope\n\n$promptText'
          : cleanEnvelope;
      return List<ContentBlock>.unmodifiable(<ContentBlock>[
        TextContent(combined),
      ]);
    }

    final updated = List<ContentBlock>.of(existingBlocks);
    final firstTextIdx = updated.indexWhere((b) => b is TextContent);
    if (firstTextIdx >= 0) {
      final existingText = (updated[firstTextIdx] as TextContent).text;
      updated[firstTextIdx] = TextContent(
        existingText.trim().isNotEmpty
            ? '$cleanEnvelope\n\n$existingText'
            : cleanEnvelope,
      );
    } else {
      updated.insert(0, TextContent(cleanEnvelope));
    }
    return List<ContentBlock>.unmodifiable(updated);
  }
}
