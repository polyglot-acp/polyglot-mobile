import 'package:acp/models.dart';

import '../rich_inline_capabilities.dart';
import 'mobile_session_hook_pipeline.dart';
import 'one_shot_reset_aware_prompt_hook.dart';

/// Built-in ADR 0008 lifecycle hook injecting a compact, one-shot Polyglot
/// Mobile capability & tool-discovery envelope on turn 1 (and once again after
/// a completed compaction or in-thread provider switch).
final class MobileCapabilityBootstrapHook extends OneShotResetAwarePromptHook {
  MobileCapabilityBootstrapHook({
    this.mountedMcpServerNamesProvider,
    super.hasExistingTranscriptProvider,
  });

  static const String runnerId = 'mobile-capability-bootstrap';
  static const List<String> defaultMcpServerNames = <String>[
    'polyglot_app',
    'polyglot_plan',
  ];

  final List<String> Function()? mountedMcpServerNamesProvider;

  @override
  String get id => runnerId;

  @override
  String buildPromptEnvelope(String sessionId) => buildCapabilityEnvelope();

  /// Resolves the sanitized, deduplicated list of mounted Polyglot MCP server
  /// names for the capability envelope.
  List<String> resolveMountedMcpServerNames() {
    final raw = mountedMcpServerNamesProvider?.call();
    if (raw == null || raw.isEmpty) return defaultMcpServerNames;
    final out = <String>[];
    final seen = <String>{};
    for (final name in raw) {
      final clean = name.trim();
      if (clean.isEmpty || !seen.add(clean)) continue;
      out.add(clean);
    }
    return out.isEmpty ? defaultMcpServerNames : List<String>.unmodifiable(out);
  }

  /// Builds the ultra-compact (~85-110 tokens), vendor-neutral capability and
  /// tool-discovery envelope wrapped in `<polyglot_session_context>`.
  String buildCapabilityEnvelope() {
    final servers = resolveMountedMcpServerNames().join(', ');
    final body =
        'Client: Polyglot Mobile. Mounted Polyglot MCP servers: $servers '
        '- use freely (inspect tool schemas via MCP tools/list or your '
        'client MCP schema directory).\n'
        '${RichInlineCapabilities.compactSummary}';
    return MobileSessionHookPipeline.formatContextEnvelope(<String>[body]);
  }

  /// Prepends [envelope] onto [existingBlocks] (or [fallbackPrompt] when
  /// [existingBlocks] is empty) without losing non-text attachment blocks.
  static List<ContentBlock> prependEnvelopeToBlocks({
    required String envelope,
    required List<ContentBlock> existingBlocks,
    String? fallbackPrompt,
  }) => OneShotResetAwarePromptHook.prependEnvelopeToBlocks(
    envelope: envelope,
    existingBlocks: existingBlocks,
    fallbackPrompt: fallbackPrompt,
  );
}
