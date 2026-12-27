import 'dart:convert';

import 'package:polyglot_core/polyglot_core.dart';

import '../state/hooks/mobile_capability_bootstrap_hook.dart';
import '../state/hooks/mobile_session_hook_pipeline.dart';
import 'mobile_knowledge_service.dart';

/// ADR 0008 `before_prompt` lifecycle hook that injects a strictly
/// policy-scoped, byte-bounded Active Context Radar (`<= 1,536` UTF-8 bytes)
/// once on mainline turn 1 and once after compaction/provider handoff
/// (`ADR 0016 §3.4`, Node N4).
///
/// Hard invariants:
/// - **Strict zero-bleed for `isolated` folders**: when the session's active
///   folder has `scope: isolated`, returns `null` (0 bytes injected).
/// - **Strict `<= 1536` UTF-8 byte ceiling**: includes the surrounding
///   `<polyglot_context_radar>...</polyglot_context_radar>` wrapper tags in
///   the byte budget so multi-byte CJK/emoji digests never exceed the cap.
/// - **Clean visible user transcript**: rewrites ONLY `blocks` (`prompt: null`)
///   via [MobileCapabilityBootstrapHook.prependEnvelopeToBlocks], preserving
///   non-text attachments and composing cleanly with sibling runners.
/// - **Fail-open & zero polling**: never blocks a user prompt and never spawns
///   background timers.
final class MobileContextRadarHook extends BaseLifecycleHookRunner
    implements ContextResetAwareHookRunner {
  MobileContextRadarHook({
    required this.knowledgeService,
    this.activeFolderResolver,
    this.hasExistingTranscriptProvider,
    this.maxUtf8Bytes = KnowledgeGuardrails.maxRadarUtf8Bytes,
  });

  static const String runnerId = 'mobile-context-radar';
  static const String _openTag = '<polyglot_context_radar>\n';
  static const String _closeTag = '\n</polyglot_context_radar>';

  final MobileKnowledgeService knowledgeService;
  final TopicFolder? Function(String sessionId)? activeFolderResolver;
  final bool Function(String sessionId)? hasExistingTranscriptProvider;
  final int maxUtf8Bytes;

  final Set<String> _armedSessions = <String>{};
  final Set<String> _disarmedSessions = <String>{};
  final Map<String, Set<String>> _seenCompletedCompactionIds =
      <String, Set<String>>{};
  final Map<String, Set<String>> _seenProviderHandoffIds =
      <String, Set<String>>{};

  @override
  String get id => runnerId;

  @override
  List<HookSubscription> get protocolSubscriptions => const <HookSubscription>[
    HookSubscription(
      event: ProtocolHookEvent.beforePrompt,
      timeoutMs: defaultBeforePromptHookTimeoutMs,
      failurePolicy: HookFailurePolicy.failOpen,
    ),
  ];

  bool isArmed(String sessionId) => _armedSessions.contains(sessionId.trim());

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
    if (sid.isEmpty) return null;
    if (!_shouldInject(sid)) return null;

    _disarm(sid);

    final envelope = buildRadarEnvelopeForSession(sid);
    if (envelope == null || envelope.isEmpty) {
      return null;
    }

    final rewrittenBlocks =
        MobileCapabilityBootstrapHook.prependEnvelopeToBlocks(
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

  /// Builds the `<polyglot_context_radar>` envelope for [sessionId], or
  /// returns `null` when the session is in an `isolated` folder or when no
  /// eligible `personalMesh` folders/digests exist.
  String? buildRadarEnvelopeForSession(String sessionId) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return null;

    final overlay = knowledgeService.findOverlayForSessionId(sid);
    TopicFolder? activeFolder = activeFolderResolver?.call(sid);
    if (activeFolder == null && overlay?.folderId != null) {
      activeFolder = knowledgeService.getFolder(overlay!.folderId!);
    }

    final wrapperBytes = utf8.encode('$_openTag$_closeTag').length;
    final innerBudget = maxUtf8Bytes - wrapperBytes;
    if (innerBudget <= 0) return null;

    final radar = knowledgeService.buildContextRadar(
      activeFolder: activeFolder,
      excludeSessionKey: overlay?.anchor.sessionKey,
      maxUtf8Bytes: innerBudget,
    );

    if (radar.isolated) return null;
    if (radar.promptText.trim().isEmpty) return null;
    if (radar.includedFolderNames.isEmpty &&
        radar.includedDigestAnchors.isEmpty) {
      return null;
    }

    final envelope = '$_openTag${radar.promptText}$_closeTag';
    if (utf8.encode(envelope).length > maxUtf8Bytes) {
      return _truncateUtf8Safely(envelope, maxUtf8Bytes);
    }
    return envelope;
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

  static String _truncateUtf8Safely(String text, int maxBytes) {
    final bytes = utf8.encode(text);
    if (bytes.length <= maxBytes) return text;
    var end = maxBytes;
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return utf8.decode(bytes.sublist(0, end), allowMalformed: false);
  }
}
