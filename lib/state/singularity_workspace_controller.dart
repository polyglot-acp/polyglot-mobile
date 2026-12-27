import 'dart:async' show scheduleMicrotask;
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_attachments.dart';
import 'pda_voice_models.dart';
import 'quoted_prompt_parser.dart';
import 'transcript_entry_lifecycle.dart';

/// Hard cap on cards inside a single temporary fused workspace group.
const int kMaxFusionGroupSize = 6;

/// Active tab inside the unified isomorphic `Black Hole ⇄ KB` space deck.
enum SingularityDeckTab {
  blackHole,
  knowledge,
}

/// Semantic card category mapped from a live [HubRemoteTranscriptEntry],
/// a peeled Home session reference, or a crystallized [KnowledgeCard].
enum WorkspaceCardKind {
  assistant,
  user,
  voice,
  thought,
  quote,
  note,
  session,
  knowledge,
}

/// Domain adapter mapping a real transcript entry into a lightweight spatial
/// workspace card that can float on canvas or persist across sessions inside
/// the Singularity stash.
@immutable
final class WorkspaceCardItem {
  const WorkspaceCardItem({
    required this.id,
    required this.sessionId,
    required this.sessionTitle,
    required this.entryId,
    required this.role,
    required this.kind,
    required this.title,
    required this.preview,
    required this.fullText,
    this.nodeId = '',
    this.nodeName = '',
    this.timestamp = '',
    this.blockIndex,
    this.fullEntryText,
    this.voiceId,
    this.voiceLocalPath,
    this.voiceDurationLabel,
    this.voiceBars = const <int>[],
    this.knowledgeCardId,
  });

  /// Builds a canonical cross-session identifier for
  /// `(nodeId, sessionId, entryId[, blockIndex])`.
  static String buildCardId({
    required String nodeId,
    required String sessionId,
    required String entryId,
    int? blockIndex,
  }) {
    final base = nodeId.isEmpty
        ? '$sessionId::$entryId'
        : '$nodeId::$sessionId::$entryId';
    return blockIndex == null ? base : '$base::b$blockIndex';
  }

  /// Adapts a single parsed block of an assistant Markdown reply into a
  /// fine-grained [WorkspaceCardItem] (`blockIndex != null`).
  static WorkspaceCardItem? fromAssistantBlock({
    required String nodeId,
    required String sessionId,
    required String sessionTitle,
    required HubRemoteTranscriptEntry entry,
    required int blockIndex,
    required String blockMarkdown,
    String? blockPlainText,
    bool isCodeBlock = false,
  }) {
    final trimmedMd = blockMarkdown.trim();
    final trimmedPlain = (blockPlainText ?? trimmedMd).trim();
    if (trimmedMd.isEmpty && trimmedPlain.isEmpty) return null;

    final effectiveText = trimmedMd.isNotEmpty ? trimmedMd : trimmedPlain;
    final hasCalloutOrQuote = _isCalloutOrBlockquote(effectiveText);
    final hasHighlightMark = _hasHighlightOrColorMark(effectiveText);
    final kind = hasCalloutOrQuote
        ? WorkspaceCardKind.quote
        : hasHighlightMark
            ? WorkspaceCardKind.note
            : WorkspaceCardKind.assistant;

    final cleanTitle = isCodeBlock
        ? _deriveCodeTitle(effectiveText)
        : _deriveConciseTitle(
            trimmedPlain.isNotEmpty ? trimmedPlain : effectiveText,
            isVoice: false,
          );
    final cleanPreview = _derivePreview(
      trimmedPlain.isNotEmpty ? trimmedPlain : effectiveText,
    );

    return WorkspaceCardItem(
      id: buildCardId(
        nodeId: nodeId,
        sessionId: sessionId,
        entryId: entry.id,
        blockIndex: blockIndex,
      ),
      nodeId: nodeId,
      sessionId: sessionId,
      sessionTitle: sessionTitle.trim().isNotEmpty
          ? sessionTitle.trim()
          : 'Session',
      entryId: entry.id,
      role: 'assistant',
      kind: kind,
      title: cleanTitle,
      preview: cleanPreview,
      fullText: effectiveText,
      fullEntryText: entry.text.trim(),
      blockIndex: blockIndex,
      timestamp: _formatTimestamp(entry.timestamp),
    );
  }

  /// Creates a floating cross-page Session Reference card peeled directly from
  /// a Home session row (`NodesSessionsScreen`).
  ///
  /// Carries `(nodeId, sessionId, title, excerpt/nodeName)` and formats cleanly
  /// as an `@session:<id>` reference when dropped onto Home's Omnibar or
  /// quoted inside any `ChatScreen`.
  static WorkspaceCardItem fromHomeSession({
    required String nodeId,
    required String nodeName,
    required String sessionId,
    required String title,
    String? excerpt,
    String? workspaceLabel,
    DateTime? updatedAt,
  }) {
    final cleanNodeId = nodeId.trim();
    final cleanNodeName = nodeName.trim();
    final cleanSessionId = sessionId.trim();
    final cleanTitle = title.trim().isNotEmpty
        ? title.trim()
        : 'Untitled conversation';
    final cleanExcerpt = excerpt?.trim() ?? '';
    final cleanWorkspace = workspaceLabel?.trim() ?? '';

    final metaParts = <String>[
      if (cleanNodeName.isNotEmpty) cleanNodeName,
      if (cleanWorkspace.isNotEmpty) cleanWorkspace,
      if (cleanExcerpt.isNotEmpty) cleanExcerpt,
    ];
    final previewText = metaParts.isNotEmpty
        ? _truncateRunes(metaParts.join(' · '), 140)
        : '@session:$cleanSessionId';

    final bodyLines = <String>[
      '@session:$cleanSessionId — $cleanTitle',
      if (cleanNodeName.isNotEmpty || cleanWorkspace.isNotEmpty)
        <String>[
          if (cleanNodeName.isNotEmpty) 'Node: $cleanNodeName',
          if (cleanWorkspace.isNotEmpty) 'Project: $cleanWorkspace',
        ].join(' · '),
      if (cleanExcerpt.isNotEmpty) cleanExcerpt,
    ];

    return WorkspaceCardItem(
      id: buildCardId(
        nodeId: cleanNodeId,
        sessionId: cleanSessionId,
        entryId: 'session_ref',
      ),
      nodeId: cleanNodeId,
      nodeName: cleanNodeName,
      sessionId: cleanSessionId,
      sessionTitle: cleanTitle,
      entryId: 'session_ref',
      role: 'session',
      kind: WorkspaceCardKind.session,
      title: _truncateRunes(cleanTitle, 36),
      preview: previewText,
      fullText: bodyLines.join('\n'),
      timestamp: _formatTimestamp(updatedAt),
    );
  }

  /// Adapts a persisted [KnowledgeCard] into a first-class Sky Islands
  /// [WorkspaceCardItem] (`WorkspaceCardKind.knowledge`) so it natively
  /// inherits 2D physics, collision fusion, composer quoting, and Black Hole
  /// storage without a parallel overlay widget.
  static WorkspaceCardItem fromKnowledgeCard(
    KnowledgeCard card, {
    String? folderName,
    String? sessionTitle,
  }) {
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final cleanTitle = stripMarkdownForPreview(
      card.title,
      maxRunes: 64,
    );
    final resolvedTitle = cleanTitle.isNotEmpty ? cleanTitle : 'Knowledge note';
    final cleanSummary = card.summary.trim();
    final preview = stripMarkdownForPreview(
      cleanSummary.isNotEmpty ? cleanSummary : resolvedTitle,
      maxRunes: 140,
    );
    final cleanSessionTitle = (sessionTitle ?? '').trim().isNotEmpty
        ? sessionTitle!.trim()
        : ((folderName ?? '').trim().isNotEmpty
            ? folderName!.trim()
            : 'Knowledge');
    final updatedAt = card.updatedAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(card.updatedAtMs)
        : null;

    return WorkspaceCardItem(
      id: 'kb::${card.id}',
      nodeId: firstAnchor?.nodeId ?? '',
      sessionId: firstAnchor?.sessionId ?? '',
      sessionTitle: cleanSessionTitle,
      entryId: firstAnchor?.entryId ?? card.id,
      role: 'knowledge',
      kind: WorkspaceCardKind.knowledge,
      title: _truncateRunes(resolvedTitle, 36),
      preview: preview,
      fullText: cleanSummary.isNotEmpty ? cleanSummary : resolvedTitle,
      timestamp: _formatTimestamp(updatedAt),
      knowledgeCardId: card.id,
    );
  }

  /// Creates a floating workspace card from an in-progress composer draft
  /// lifted continuously upward off the Solo Composer island.
  static WorkspaceCardItem? fromComposerDraft({
    required String nodeId,
    required String sessionId,
    required String sessionTitle,
    required String draftId,
    required String text,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final cleanEntryId = draftId.startsWith('draft_')
        ? draftId
        : 'draft_$draftId';
    return WorkspaceCardItem(
      id: buildCardId(
        nodeId: nodeId,
        sessionId: sessionId,
        entryId: cleanEntryId,
      ),
      nodeId: nodeId,
      sessionId: sessionId,
      sessionTitle: sessionTitle.trim().isNotEmpty
          ? sessionTitle.trim()
          : 'Session',
      entryId: cleanEntryId,
      role: 'user',
      kind: WorkspaceCardKind.note,
      title: _deriveConciseTitle(trimmed, isVoice: false),
      preview: _derivePreview(trimmed),
      fullText: trimmed,
      timestamp: _formatTimestamp(DateTime.now()),
    );
  }

  /// Adapts a live [HubRemoteTranscriptEntry] (text or voice transcript) into a
  /// [WorkspaceCardItem]. Returns `null` when the entry carries no peelable
  /// text or voice payload.
  static WorkspaceCardItem? fromTranscriptEntry({
    required String nodeId,
    required String sessionId,
    required String sessionTitle,
    required HubRemoteTranscriptEntry entry,
    List<PdaEntryAttachmentSummary> attachments =
        const <PdaEntryAttachmentSummary>[],
    PdaVoiceRecord? voiceRecord,
  }) {
    final isUser = isUserTranscriptEntryType(entry.type);
    final isAssistant = isAssistantTranscriptEntryType(entry.type);
    final isThought = isThoughtTranscriptEntryType(entry.type);
    if (!isUser && !isAssistant && !isThought) {
      return null;
    }

    final audioAtt = attachments.where((a) => a.isAudio).firstOrNull;
    final hasVoice = audioAtt != null || voiceRecord != null;
    final rawText = hasVoice
        ? _stripVoiceFooter(entry.text)
        : entry.text.trim();
    final transcriptFallback = voiceRecord?.transcript.trim() ?? '';
    final fullText = rawText.isNotEmpty
        ? rawText
        : (transcriptFallback.isNotEmpty
            ? transcriptFallback
            : (hasVoice ? 'Voice note' : ''));
    if (fullText.isEmpty && !hasVoice) {
      return null;
    }

    final durationMs = voiceRecord?.durationMs ?? audioAtt?.durationMs ?? 0;
    final durationLabel = hasVoice && durationMs > 0
        ? formatVoiceDuration(durationMs)
        : (hasVoice ? (audioAtt?.sizeLabel ?? '0:00') : null);
    final voiceId = hasVoice
        ? ((voiceRecord?.voiceId.isNotEmpty ?? false)
            ? voiceRecord!.voiceId
            : (audioAtt?.voiceId?.trim().isNotEmpty ?? false)
                ? audioAtt!.voiceId!.trim()
                : audioAtt?.path?.trim())
        : null;
    final voiceLocalPath = (voiceRecord?.hasLocalAudio ?? false)
        ? voiceRecord!.localPath
        : null;

    final kind = hasVoice
        ? WorkspaceCardKind.voice
        : isThought
            ? WorkspaceCardKind.thought
            : isUser
                ? WorkspaceCardKind.user
                : WorkspaceCardKind.assistant;
    final role = isUser
        ? 'user'
        : isThought
            ? 'thought'
            : 'assistant';

    final parsedUserQuote = isUser ? parseQuotedUserPrompt(fullText) : null;
    final String cleanTitle;
    final String cleanPreview;
    if (parsedUserQuote != null && parsedUserQuote.hasQuotes) {
      final userBody = parsedUserQuote.userBody.trim();
      if (userBody.isNotEmpty) {
        cleanTitle = _deriveConciseTitle(
          userBody,
          isVoice: hasVoice,
          durationLabel: durationLabel,
        );
        cleanPreview = _derivePreview(userBody);
      } else {
        final fallbackTitle = parsedUserQuote.segments.first.title.trim();
        cleanTitle = fallbackTitle.isNotEmpty
            ? _truncateRunes(fallbackTitle, 36)
            : _deriveConciseTitle(
                fullText,
                isVoice: hasVoice,
                durationLabel: durationLabel,
              );
        final fallbackPreview = parsedUserQuote.segments
            .map((segment) => formatQuotePreviewText(segment.body))
            .where((part) => part.isNotEmpty)
            .join(' · ');
        cleanPreview = fallbackPreview.isNotEmpty
            ? _truncateRunes(
                fallbackPreview.replaceAll(_whitespaceRun, ' ').trim(),
                140,
              )
            : _derivePreview(fullText);
      }
    } else {
      cleanTitle = _deriveConciseTitle(
        fullText,
        isVoice: hasVoice,
        durationLabel: durationLabel,
      );
      cleanPreview = _derivePreview(fullText);
    }
    final formattedTime = _formatTimestamp(entry.timestamp);

    return WorkspaceCardItem(
      id: buildCardId(
        nodeId: nodeId,
        sessionId: sessionId,
        entryId: entry.id,
      ),
      nodeId: nodeId,
      sessionId: sessionId,
      sessionTitle: sessionTitle.trim().isNotEmpty
          ? sessionTitle.trim()
          : 'Session',
      entryId: entry.id,
      role: role,
      kind: kind,
      title: cleanTitle,
      preview: cleanPreview,
      fullText: fullText,
      timestamp: formattedTime,
      voiceId: voiceId,
      voiceLocalPath: voiceLocalPath,
      voiceDurationLabel: durationLabel,
      voiceBars: voiceRecord?.waveformPeaks ?? const <int>[],
    );
  }

  final String id;
  final String nodeId;
  final String nodeName;
  final String sessionId;
  final String sessionTitle;
  final String entryId;
  final String role;
  final WorkspaceCardKind kind;
  final String title;
  final String preview;
  final String fullText;
  final String timestamp;
  final int? blockIndex;
  final String? fullEntryText;
  final String? voiceId;
  final String? voiceLocalPath;
  final String? voiceDurationLabel;
  final List<int> voiceBars;
  final String? knowledgeCardId;

  bool get isUser => role == 'user';
  bool get isVoice => kind == WorkspaceCardKind.voice;
  bool get isSessionReference => kind == WorkspaceCardKind.session;
  bool get isKnowledgeCard => kind == WorkspaceCardKind.knowledge;
  bool get isBlockExcerpt => blockIndex != null;
  bool get isComposerDraft => entryId.startsWith('draft_');

  /// Canonical `@session:<id>` reference token for peeled Home sessions.
  String get sessionReferenceToken => '@session:$sessionId';

  /// Promotes a block-level excerpt back into its full parent message card
  /// when [fullEntryText] is present (used by the expanded `取整条` action).
  WorkspaceCardItem? toFullEntryCard() {
    if (!isBlockExcerpt) return null;
    final parentText = (fullEntryText ?? '').trim();
    if (parentText.isEmpty) return null;
    return WorkspaceCardItem(
      id: buildCardId(
        nodeId: nodeId,
        sessionId: sessionId,
        entryId: entryId,
      ),
      nodeId: nodeId,
      sessionId: sessionId,
      sessionTitle: sessionTitle,
      entryId: entryId,
      role: role,
      kind: WorkspaceCardKind.assistant,
      title: _deriveConciseTitle(parentText, isVoice: false),
      preview: _derivePreview(parentText),
      fullText: parentText,
      timestamp: timestamp,
    );
  }

  String get roleLabel => switch (role) {
    'user' => 'You',
    'thought' => 'Reasoning',
    'session' => 'Session',
    'knowledge' => 'Knowledge',
    _ => 'Assistant',
  };

  static final RegExp _markdownHeadingOrQuote = RegExp(
    r'^\s*(?:[#>*+-]+\s+|\d+[.)]\s+)',
  );
  static final RegExp _markdownLink = RegExp(r'\[([^\]]+)\]\([^)]+\)');
  static final RegExp _calloutTag = RegExp(
    r'^\s*\[!(?:NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*',
    caseSensitive: false,
  );
  static final RegExp _htmlTag = RegExp(r'<\/?[a-zA-Z][^>]*>');
  static final RegExp _highlightMarkTag = RegExp(
    r'<mark\b|<span\b[^>]*style\s*=\s*["' "'" r'][^"' "'" r']*(?:color|background)',
    caseSensitive: false,
  );
  static final RegExp _codeFenceHeader = RegExp(
    r'^\s*(?:`{3,}|~{3,})\s*([a-zA-Z0-9_+#.-]*)',
  );
  static final RegExp _markdownInlineDecor = RegExp(r'[*_`~]+');
  static final RegExp _whitespaceRun = RegExp(r'\s+');

  /// Strips Markdown headings, list bullets, bold/italic/code punctuation,
  /// links, callout prefixes, and inline HTML into a single-line plain preview.
  static String stripMarkdownForPreview(String raw, {int maxRunes = 140}) {
    final flat = raw
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map(_stripMarkdownLine)
        .where((line) => line.isNotEmpty && !line.startsWith('```'))
        .join(' ');
    return _truncateRunes(flat, maxRunes);
  }

  static bool _isCalloutOrBlockquote(String text) {
    for (final line in text.split('\n')) {
      final trimmed = line.trimLeft();
      if (trimmed.isEmpty) continue;
      return trimmed.startsWith('>');
    }
    return false;
  }

  static bool _hasHighlightOrColorMark(String text) =>
      _highlightMarkTag.hasMatch(text);

  static String _stripMarkdownLine(String raw) {
    final withoutPrefix = raw
        .replaceFirst(_markdownHeadingOrQuote, '')
        .replaceFirst(_calloutTag, '');
    final withoutLinks = withoutPrefix.replaceAllMapped(
      _markdownLink,
      (m) => m.group(1) ?? '',
    );
    final withoutHtml = withoutLinks.replaceAll(_htmlTag, '');
    final withoutDecor = withoutHtml.replaceAll(_markdownInlineDecor, '');
    return withoutDecor.replaceAll(_whitespaceRun, ' ').trim();
  }

  static String _deriveCodeTitle(String fencedMarkdown) {
    final lines = fencedMarkdown.replaceAll('\r\n', '\n').split('\n');
    var lang = '';
    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty) continue;
      final fence = _codeFenceHeader.firstMatch(trimmed);
      if (fence != null) {
        if (i == 0) {
          lang = (fence.group(1) ?? '').trim();
        }
        continue;
      }
      final snippet = _truncateRunes(
        trimmed.replaceAll(_whitespaceRun, ' '),
        lang.isNotEmpty ? 28 : 36,
      );
      return lang.isNotEmpty ? '$lang · $snippet' : snippet;
    }
    return lang.isNotEmpty ? '代码 · $lang' : '代码块';
  }

  static String _truncateRunes(String text, int maxRunes) {
    final runes = text.runes;
    if (runes.length <= maxRunes) return text;
    return '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
  }

  static String _deriveConciseTitle(
    String fullText, {
    required bool isVoice,
    String? durationLabel,
  }) {
    for (final line in fullText.split('\n')) {
      final clean = _stripMarkdownLine(line);
      if (clean.isEmpty || clean.startsWith('```')) continue;
      return _truncateRunes(clean, 36);
    }
    if (isVoice) {
      return durationLabel != null && durationLabel.isNotEmpty
          ? '语音备忘 · $durationLabel'
          : '语音备忘';
    }
    return '消息摘录';
  }

  static String _derivePreview(String fullText) {
    final flat = fullText
        .replaceAll('\r\n', '\n')
        .split('\n')
        .map(_stripMarkdownLine)
        .where((line) => line.isNotEmpty && !line.startsWith('```'))
        .join(' ');
    return _truncateRunes(flat, 140);
  }

  static String _stripVoiceFooter(String rawText) {
    final idx = rawText.lastIndexOf('[Voice message attached:');
    if (idx < 0) return rawText.trim();
    return rawText.substring(0, idx).trim();
  }

  static String _formatTimestamp(Object? raw) {
    final DateTime? parsed;
    if (raw is DateTime) {
      parsed = raw.toLocal();
    } else if (raw is String && raw.trim().isNotEmpty) {
      parsed = DateTime.tryParse(raw.trim())?.toLocal();
    } else {
      parsed = null;
    }
    if (parsed == null) return '';
    final hh = parsed.hour.toString().padLeft(2, '0');
    final mm = parsed.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }
}

/// Compact context entry stored inside the cross-session Singularity stash
/// (FILO stack order). Supports both single capsules and fused groups (`2..6`).
@immutable
final class SingularityCollectedEntry {
  SingularityCollectedEntry({required List<WorkspaceCardItem> members})
    : assert(members.isNotEmpty, 'SingularityCollectedEntry requires >= 1 card'),
      members = List<WorkspaceCardItem>.unmodifiable(
        members.take(kMaxFusionGroupSize),
      );

  /// Ordered member cards (`1 <= members.length <= 6`).
  final List<WorkspaceCardItem> members;

  WorkspaceCardItem get head => members.first;
  String get id => head.id;
  String get title => head.title;
  String get preview => head.preview;
  WorkspaceCardKind get kind => head.kind;
  String? get voiceDurationLabel => head.voiceDurationLabel;
  bool get isGroup => members.length > 1;
  int get groupSize => members.length;

  bool containsCardId(String cardId) =>
      members.any((m) => m.id == cardId);

  bool containsEntry(String sessionId, String entryId) =>
      members.any((m) => m.sessionId == sessionId && m.entryId == entryId);
}

/// App-scoped cross-session controller for the Singularity stash (`◉ N`).
///
/// Survives session switches inside `PdaController` so cards swallowed in
/// Session A remain immediately available in Session B for White-Hole Jet
/// side-by-side comparison or one-tap quoting into the composer.
final class SingularityWorkspaceController extends ChangeNotifier {
  final List<SingularityCollectedEntry> _collected =
      <SingularityCollectedEntry>[];
  SingularityDeckTab _activeDeckTab = SingularityDeckTab.blackHole;
  bool _disposed = false;

  UnmodifiableListView<SingularityCollectedEntry> get collected =>
      UnmodifiableListView<SingularityCollectedEntry>(_collected);

  /// Currently selected tab in the unified `Black Hole ⇄ KB` space deck.
  SingularityDeckTab get activeDeckTab => _activeDeckTab;

  void setActiveDeckTab(SingularityDeckTab tab) {
    if (_disposed || _activeDeckTab == tab) return;
    _activeDeckTab = tab;
    notifyListeners();
  }

  SingularityDeckTab toggleDeckTab() {
    final next = _activeDeckTab == SingularityDeckTab.blackHole
        ? SingularityDeckTab.knowledge
        : SingularityDeckTab.blackHole;
    setActiveDeckTab(next);
    return next;
  }

  int get entryCount => _collected.length;

  /// Total individual cards held inside the Singularity (summing fused groups).
  int get totalCardCount =>
      _collected.fold<int>(0, (sum, entry) => sum + entry.groupSize);

  bool get isEmpty => _collected.isEmpty;
  bool get isNotEmpty => _collected.isNotEmpty;

  /// Effective gravitational mass multiplier growing gently with collected mass.
  double get effectiveMass => 1.0 + 0.075 * math.min(totalCardCount, 14);

  bool containsCardId(String cardId) =>
      _collected.any((entry) => entry.containsCardId(cardId));

  bool containsEntry(String sessionId, String entryId) =>
      _collected.any((entry) => entry.containsEntry(sessionId, entryId));

  /// Collects a single card or fused group into the Singularity FILO stack,
  /// deduplicating any card ID already held in the stash.
  ///
  /// Set [deferNotify] to `true` when flushing from a build/teardown phase
  /// (`didUpdateWidget` / `dispose`) so data commits synchronously while
  /// external listeners are notified safely in a microtask.
  bool collectMembers(
    List<WorkspaceCardItem> members, {
    bool deferNotify = false,
  }) {
    final fresh = <WorkspaceCardItem>[
      for (final card in members.take(kMaxFusionGroupSize))
        if (!containsCardId(card.id)) card,
    ];
    if (fresh.isEmpty) return false;
    _collected.add(SingularityCollectedEntry(members: fresh));
    if (deferNotify) {
      scheduleMicrotask(() {
        if (!_disposed) notifyListeners();
      });
    } else if (!_disposed) {
      notifyListeners();
    }
    return true;
  }

  /// Pops the most recently collected entry (FILO) for White-Hole Jet launch.
  SingularityCollectedEntry? popLatest() {
    if (_collected.isEmpty) return null;
    final entry = _collected.removeLast();
    notifyListeners();
    return entry;
  }

  /// Removes and returns a specific collected entry by its head card [id].
  SingularityCollectedEntry? removeEntryById(String id) {
    final idx = _collected.indexWhere((entry) => entry.id == id);
    if (idx < 0) return null;
    final removed = _collected.removeAt(idx);
    notifyListeners();
    return removed;
  }

  /// Extracts a single member from a collected fused group, preserving any
  /// remaining members in place inside the stash.
  WorkspaceCardItem? popMemberFromGroup(String groupId, String memberId) {
    final idx = _collected.indexWhere((entry) => entry.id == groupId);
    if (idx < 0) return null;
    final group = _collected[idx];
    final target = group.members
        .where((member) => member.id == memberId)
        .firstOrNull;
    if (target == null) return null;

    final remaining = group.members
        .where((member) => member.id != memberId)
        .toList(growable: false);
    if (remaining.isEmpty) {
      _collected.removeAt(idx);
    } else {
      _collected[idx] = SingularityCollectedEntry(members: remaining);
    }
    notifyListeners();
    return target;
  }

  /// Removes all cards whose IDs match [cardIds] from the Singularity stash,
  /// dropping any entry or fused group that becomes empty.
  bool removeCardsByIds(Iterable<String> cardIds) {
    final idSet = cardIds.toSet();
    if (idSet.isEmpty || _collected.isEmpty) return false;
    var changed = false;
    for (var i = _collected.length - 1; i >= 0; i--) {
      final entry = _collected[i];
      if (!entry.members.any((m) => idSet.contains(m.id))) continue;
      changed = true;
      final remaining = entry.members
          .where((m) => !idSet.contains(m.id))
          .toList(growable: false);
      if (remaining.isEmpty) {
        _collected.removeAt(i);
      } else {
        _collected[i] = SingularityCollectedEntry(members: remaining);
      }
    }
    if (changed && !_disposed) {
      notifyListeners();
    }
    return changed;
  }

  /// Moves an entry from [oldIndex] to destination index [newIndex] inside
  /// [collected] (0-based indices on [collected]). Returns `true` when order
  /// changed.
  bool reorder(int oldIndex, int newIndex) {
    if (_disposed) return false;
    final len = _collected.length;
    if (len < 2 || oldIndex < 0 || oldIndex >= len) return false;
    final clampedTarget = newIndex.clamp(0, len - 1);
    if (oldIndex == clampedTarget) return false;
    final item = _collected.removeAt(oldIndex);
    _collected.insert(clampedTarget, item);
    notifyListeners();
    return true;
  }

  /// Empties the entire cross-session Singularity stash.
  void clear() {
    if (_collected.isEmpty) return;
    _collected.clear();
    notifyListeners();
  }

  /// Formats all collected entries (preserving fused groups) into clean
  /// source-attributed Markdown for system clipboard export.
  static String formatEntriesAsMarkdown(
    List<SingularityCollectedEntry> entries, {
    String? currentSessionId,
  }) {
    if (entries.isEmpty) return '';
    final sections = <String>[];
    for (final entry in entries) {
      if (entry.isGroup) {
        final buf = StringBuffer('## 组合上下文（${entry.groupSize} 条）\n');
        for (var i = 0; i < entry.members.length; i++) {
          final member = entry.members[i];
          final body = member.fullText.trim().isNotEmpty
              ? member.fullText.trim()
              : member.preview.trim();
          if (body.isEmpty) continue;
          final source = _buildSourceHeaderLabel(
            member,
            currentSessionId: currentSessionId,
          );
          buf.writeln();
          buf.writeln('### ${i + 1}. $source');
          buf.writeln();
          buf.writeln(body);
        }
        sections.add(buf.toString().trim());
      } else {
        final card = entry.head;
        final body = card.fullText.trim().isNotEmpty
            ? card.fullText.trim()
            : card.preview.trim();
        if (body.isEmpty) continue;
        final source = _buildSourceHeaderLabel(
          card,
          currentSessionId: currentSessionId,
        );
        sections.add('### $source\n\n$body');
      }
    }
    return sections.join('\n\n---\n\n');
  }

  static String _buildSourceHeaderLabel(
    WorkspaceCardItem card, {
    String? currentSessionId,
  }) {
    if (card.isKnowledgeCard) {
      final parts = <String>[
        'Knowledge',
        if (card.title.trim().isNotEmpty) card.title.trim(),
      ];
      return parts.join(' · ');
    }
    if (card.isSessionReference) {
      final label = card.title.trim().isNotEmpty
          ? card.title.trim()
          : card.sessionTitle.trim();
      final parts = <String>[
        card.sessionReferenceToken,
        if (label.isNotEmpty) label,
        if (card.nodeName.trim().isNotEmpty) card.nodeName.trim(),
      ];
      return parts.join(' · ');
    }
    final isCrossSession =
        currentSessionId == null ||
        currentSessionId.isEmpty ||
        (card.sessionId.isNotEmpty && card.sessionId != currentSessionId);
    final parts = <String>[
      if (isCrossSession && card.sessionTitle.trim().isNotEmpty)
        card.sessionTitle.trim(),
      card.roleLabel,
      if (card.isVoice && (card.voiceDurationLabel?.isNotEmpty ?? false))
        '语音 ${card.voiceDurationLabel}',
      if (card.timestamp.isNotEmpty) card.timestamp,
    ];
    return parts.join(' · ');
  }

  /// Formats collected entries (newest-last chronological or caller order) into
  /// a clean, source-attributed quote snippet suitable for `ChatScreen`'s
  /// native quote pipeline (`QuotedContextPill` + `formatPromptWithQuote`).
  static String formatEntriesForQuote(
    List<SingularityCollectedEntry> entries, {
    String? currentSessionId,
  }) {
    final cards = <WorkspaceCardItem>[
      for (final entry in entries) ...entry.members,
    ];
    return formatCardsForQuote(cards, currentSessionId: currentSessionId);
  }

  /// Formats one or more [WorkspaceCardItem]s with concise provenance labels.
  static String formatCardsForQuote(
    List<WorkspaceCardItem> cards, {
    String? currentSessionId,
  }) {
    if (cards.isEmpty) return '';
    final blocks = <String>[];
    for (final card in cards) {
      final body = card.fullText.trim().isNotEmpty
          ? card.fullText.trim()
          : card.preview.trim();
      if (body.isEmpty) continue;
      final header = '[${_buildSourceHeaderLabel(card, currentSessionId: currentSessionId)}]';
      blocks.add('$header\n$body');
    }
    return blocks.join('\n\n');
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
