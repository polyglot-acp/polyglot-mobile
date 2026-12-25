import 'dart:async' show scheduleMicrotask;
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import 'pda_attachments.dart';
import 'pda_voice_models.dart';

/// Hard cap on cards inside a single temporary fused workspace group.
const int kMaxFusionGroupSize = 6;

/// Semantic card category mapped from a live [HubRemoteTranscriptEntry].
enum WorkspaceCardKind {
  assistant,
  user,
  voice,
  thought,
  quote,
  note,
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
    this.timestamp = '',
    this.voiceId,
    this.voiceLocalPath,
    this.voiceDurationLabel,
    this.voiceBars = const <int>[],
  });

  /// Builds a canonical cross-session identifier for `(nodeId, sessionId, entryId)`.
  static String buildCardId({
    required String nodeId,
    required String sessionId,
    required String entryId,
  }) => nodeId.isEmpty ? '$sessionId::$entryId' : '$nodeId::$sessionId::$entryId';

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
    final type = entry.type.trim().toLowerCase();
    final isUser = type == 'user_prompt' || type == 'user';
    final isAssistant = type == 'agent_message' || type == 'assistant';
    final isThought = type == 'thought' || type == 'agent_thought';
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

    final cleanTitle = _deriveConciseTitle(
      fullText,
      isVoice: hasVoice,
      durationLabel: durationLabel,
    );
    final cleanPreview = _derivePreview(fullText);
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
  final String sessionId;
  final String sessionTitle;
  final String entryId;
  final String role;
  final WorkspaceCardKind kind;
  final String title;
  final String preview;
  final String fullText;
  final String timestamp;
  final String? voiceId;
  final String? voiceLocalPath;
  final String? voiceDurationLabel;
  final List<int> voiceBars;

  bool get isUser => role == 'user';
  bool get isVoice => kind == WorkspaceCardKind.voice;

  String get roleLabel => switch (role) {
    'user' => 'You',
    'thought' => 'Reasoning',
    _ => 'Assistant',
  };

  static final RegExp _markdownHeadingOrQuote = RegExp(
    r'^\s*(?:[#>*+-]+\s+|\d+[.)]\s+)',
  );
  static final RegExp _markdownInlineDecor = RegExp(r'[*_`~]+');
  static final RegExp _whitespaceRun = RegExp(r'\s+');

  static String _stripMarkdownLine(String raw) {
    final withoutPrefix = raw.replaceFirst(_markdownHeadingOrQuote, '');
    final withoutDecor = withoutPrefix.replaceAll(_markdownInlineDecor, '');
    return withoutDecor.replaceAll(_whitespaceRun, ' ').trim();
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
  bool _disposed = false;

  UnmodifiableListView<SingularityCollectedEntry> get collected =>
      UnmodifiableListView<SingularityCollectedEntry>(_collected);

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

  /// Empties the entire cross-session Singularity stash.
  void clear() {
    if (_collected.isEmpty) return;
    _collected.clear();
    notifyListeners();
  }

  /// Formats collected entries (newest-last chronological or caller order) into
  /// a clean, source-attributed quote snippet suitable for `ChatScreen`'s
  /// native quote pipeline (`RoomQuoteStrip` + `formatPromptWithQuote`).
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
      final isCrossSession =
          currentSessionId != null &&
          currentSessionId.isNotEmpty &&
          card.sessionId.isNotEmpty &&
          card.sessionId != currentSessionId;
      final sourceParts = <String>[
        if (isCrossSession && card.sessionTitle.trim().isNotEmpty)
          card.sessionTitle.trim(),
        card.roleLabel,
        if (card.isVoice && (card.voiceDurationLabel?.isNotEmpty ?? false))
          '语音 ${card.voiceDurationLabel}',
        if (card.timestamp.isNotEmpty) card.timestamp,
      ];
      final header = '[${sourceParts.join(' · ')}]';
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
