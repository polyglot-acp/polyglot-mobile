import 'dart:convert';

import 'package:polyglot_core/polyglot_core.dart';

import '../state/hooks/one_shot_reset_aware_prompt_hook.dart';
import 'mobile_knowledge_service.dart';

/// ADR 0008 `before_prompt` lifecycle hook that injects a strictly
/// policy-scoped, byte-bounded Active Context Radar (`<= 1,536` UTF-8 bytes)
/// once per `(sessionId, rev)` on mainline turns and once again after
/// compaction, provider handoff, or knowledge `rev` advancement
/// (`ADR 0016 §3.4`, Node N4).
final class MobileContextRadarHook extends OneShotResetAwarePromptHook {
  MobileContextRadarHook({
    required this.knowledgeService,
    this.activeFolderResolver,
    super.hasExistingTranscriptProvider,
    this.maxUtf8Bytes = KnowledgeGuardrails.maxRadarUtf8Bytes,
  });

  static const String runnerId = 'mobile-context-radar';
  static const String _openTag = '<polyglot_context_radar>\n';
  static const String _closeTag = '\n</polyglot_context_radar>';

  final MobileKnowledgeService knowledgeService;
  final TopicFolder? Function(String sessionId)? activeFolderResolver;
  final int maxUtf8Bytes;

  @override
  String get id => runnerId;

  @override
  Object? currentEnvelopeRevision(String sessionId) =>
      knowledgeService.currentRev;

  @override
  String? buildPromptEnvelope(String sessionId) =>
      buildRadarEnvelopeForSession(sessionId);

  /// Builds the `<polyglot_context_radar>` envelope for [sessionId], or
  /// returns `null` when the session is in an `isolated` folder or when no
  /// eligible `personalMesh` folders/digests exist.
  String? buildRadarEnvelopeForSession(String sessionId) {
    final sid = sessionId.trim();
    if (sid.isEmpty) return null;

    final overlay = knowledgeService.findOverlayForSessionId(sid);
    TopicFolder? activeFolder = activeFolderResolver?.call(sid);
    if (activeFolder == null &&
        overlay != null &&
        !isInboxFolderId(overlay.folderId)) {
      activeFolder = knowledgeService.getFolder(overlay.folderId!.trim());
      if (activeFolder == null) {
        // Fail closed when a session references an unknown/unresolvable folder.
        return null;
      }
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
    assert(
      utf8.encode(envelope).length <= maxUtf8Bytes,
      'ContextRadarBuilder exceeded innerBudget ($innerBudget bytes).',
    );
    return envelope;
  }
}
