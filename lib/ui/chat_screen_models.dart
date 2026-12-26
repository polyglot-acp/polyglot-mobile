part of 'chat_screen.dart';

/// Display row inside the bottom-anchored mobile transcript list.
final class _TranscriptRow {
  const _TranscriptRow({
    required this.entry,
    required this.showSpeakerHeader,
  });

  final HubRemoteTranscriptEntry entry;
  final bool showSpeakerHeader;
}

/// Chronological item rendered inside the mobile transcript `ListView`,
/// interleaving mainline entries with ADR 0007 inline side-branch strips.
sealed class _ChatTimelineItem {
  const _ChatTimelineItem();
}

final class _EntryTimelineItem extends _ChatTimelineItem {
  const _EntryTimelineItem(this.row);
  final _TranscriptRow row;
}

final class _ActivityGroupTimelineItem extends _ChatTimelineItem {
  const _ActivityGroupTimelineItem({
    required this.entries,
    required this.showSpeakerHeader,
  });

  final List<HubRemoteTranscriptEntry> entries;
  final bool showSpeakerHeader;
}

final class _RoomActionGroupTimelineItem extends _ChatTimelineItem {
  const _RoomActionGroupTimelineItem({required this.entries});

  final List<HubRemoteTranscriptEntry> entries;
}

final class _BranchStripTimelineItem extends _ChatTimelineItem {
  const _BranchStripTimelineItem({
    required this.anchorEntryId,
    required this.branches,
    required this.isOrphan,
  });

  final String anchorEntryId;
  final List<PdaSideBranch> branches;
  final bool isOrphan;
}

final class _ChildCompletionTimelineItem extends _ChatTimelineItem {
  const _ChildCompletionTimelineItem(this.notice);

  final PdaChildCompletionNotice notice;
}
