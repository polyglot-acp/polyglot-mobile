import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/quoted_prompt_parser.dart';
import '../sky_islands/sky_island_tear_off_chip.dart';
import 'room_style.dart';

/// Serializes [segments] back into the canonical multi-segment quote snippet
/// string accepted by [parseQuotedSnippetSegments] and [formatPromptWithQuote].
///
/// Returns `null` when [segments] is empty.
String? serializeQuotedSnippetSegments(List<QuotedPromptSegment> segments) {
  if (segments.isEmpty) return null;
  final blocks = <String>[];
  for (final segment in segments) {
    final body = segment.body.trim();
    final source = segment.source.trim();
    if (source.isNotEmpty) {
      blocks.add(body.isNotEmpty ? '[$source]\n$body' : '[$source]');
    } else if (body.isNotEmpty) {
      blocks.add(body);
    }
  }
  if (blocks.isEmpty) return null;
  return blocks.join('\n\n');
}

/// Returns [rawSnippet] with the parsed segment at [index] removed, or `null`
/// when no segments remain.
///
/// Out-of-range indices leave [rawSnippet] unchanged.
String? removeQuotedSnippetSegment(String? rawSnippet, int index) {
  if (rawSnippet == null) return null;
  final segments = parseQuotedSnippetSegments(rawSnippet);
  if (index < 0 || index >= segments.length) return rawSnippet;
  if (segments.length <= 1) return null;
  final remaining = <QuotedPromptSegment>[
    for (var i = 0; i < segments.length; i++)
      if (i != index) segments[i],
  ];
  return serializeQuotedSnippetSegments(remaining);
}

/// Collapsible darkroom quote capsule rendered inside a user message bubble
/// whenever the outgoing prompt carries leading `> [...]` quoted context.
///
/// - 1 segment: compact single-line quote strip (source + title) expanding
///   in-place on tap to reveal the full quoted passage.
/// - >= 2 segments: compact `引用 N 段上下文 ▾` badge expanding in-place into
///   a scannable stack of per-segment cards (each individually tear-off
///   dismissible when [onDismissSegment] is supplied).
final class QuotedContextPill extends StatefulWidget {
  const QuotedContextPill({
    super.key,
    required this.segments,
    required this.isRoomMode,
    required this.roomStyle,
    this.onDismiss,
    this.onDismissSegment,
    this.allowVerticalScrollCoexistence = false,
  });

  final List<QuotedPromptSegment> segments;
  final bool isRoomMode;
  final RoomStyle roomStyle;

  /// Optional dismiss callback used when rendered as a pending quote inside
  /// the composer dock (dismisses the whole quote bundle).
  final VoidCallback? onDismiss;

  /// Optional per-segment dismiss callback used in multi-quote mode (`>= 2`
  /// segments) so individual expanded quote cards can be torn off without
  /// clearing the rest of the bundle.
  final void Function(int index)? onDismissSegment;

  /// Enables horizontal-only tear-off so vertical scrolling inside a stacked
  /// pre-composer tray stays orthogonal to chip dismissal.
  final bool allowVerticalScrollCoexistence;

  @override
  State<QuotedContextPill> createState() => _QuotedContextPillState();
}

final class _QuotedContextPillState extends State<QuotedContextPill> {
  static const double _kMaxExpandedListHeight = 240.0;

  bool _expanded = false;
  bool _hasVerticalOverflow = false;
  bool _canScrollDown = false;
  final ScrollController _listScrollController = ScrollController();

  int _nextSegmentId = 0;
  List<int> _segmentIds = <int>[];
  final Set<int> _pendingDismissedIds = <int>{};

  static String _segmentSignature(QuotedPromptSegment segment) =>
      '${segment.source}\u0000${segment.body}';

  @override
  void initState() {
    super.initState();
    _segmentIds = List<int>.generate(
      widget.segments.length,
      (_) => _nextSegmentId++,
    );
    _listScrollController.addListener(_syncScrollCue);
  }

  @override
  void didUpdateWidget(covariant QuotedContextPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    _reconcileSegmentIds(oldWidget.segments, widget.segments);
    if (oldWidget.segments.length >= 2 && widget.segments.length <= 1) {
      _expanded = false;
      _hasVerticalOverflow = false;
      _canScrollDown = false;
    } else if (_expanded &&
        oldWidget.segments.length != widget.segments.length) {
      _scheduleScrollCueCheck();
    }
  }

  void _reconcileSegmentIds(
    List<QuotedPromptSegment> oldSegments,
    List<QuotedPromptSegment> newSegments,
  ) {
    final buckets = <String, List<int>>{};
    for (var i = 0; i < oldSegments.length && i < _segmentIds.length; i++) {
      final id = _segmentIds[i];
      if (_pendingDismissedIds.contains(id)) continue;
      final sig = _segmentSignature(oldSegments[i]);
      buckets.putIfAbsent(sig, () => <int>[]).add(id);
    }
    _pendingDismissedIds.clear();

    final nextIds = <int>[];
    for (final segment in newSegments) {
      final sig = _segmentSignature(segment);
      final bucket = buckets[sig];
      if (bucket != null && bucket.isNotEmpty) {
        nextIds.add(bucket.removeAt(0));
      } else {
        nextIds.add(_nextSegmentId++);
      }
    }
    _segmentIds = nextIds;
  }

  @override
  void dispose() {
    _listScrollController
      ..removeListener(_syncScrollCue)
      ..dispose();
    super.dispose();
  }

  void _syncScrollCue() {
    if (!mounted || !_listScrollController.hasClients) return;
    final pos = _listScrollController.position;
    final hasOverflow = pos.maxScrollExtent > 2.0;
    final canScrollDown =
        hasOverflow && pos.pixels < pos.maxScrollExtent - 2.0;
    if (hasOverflow != _hasVerticalOverflow ||
        canScrollDown != _canScrollDown) {
      setState(() {
        _hasVerticalOverflow = hasOverflow;
        _canScrollDown = canScrollDown;
      });
    }
  }

  void _scheduleScrollCueCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _expanded) {
        _syncScrollCue();
      }
    });
  }

  void _toggle() {
    HapticFeedback.selectionClick();
    setState(() {
      _expanded = !_expanded;
      if (!_expanded) {
        _hasVerticalOverflow = false;
        _canScrollDown = false;
      }
    });
    if (_expanded) {
      _scheduleScrollCueCheck();
    }
  }

  void _handleDismissSegment(int index, int segmentId) {
    final callback = widget.onDismissSegment;
    if (callback == null) return;
    _pendingDismissedIds.add(segmentId);
    callback(index);
  }

  @override
  Widget build(BuildContext context) {
    final segments = widget.segments;
    if (segments.isEmpty) return const SizedBox.shrink();

    final colors = context.colors;
    final style = widget.roomStyle;
    final isRoom = widget.isRoomMode;
    final accent = isRoom ? style.accentWarm : colors.accentPrimary;
    final pillBg = isRoom
        ? Color.alphaBlend(
            accent.withValues(alpha: 0.06),
            style.cardBg,
          )
        : colors.bgSubtle;
    final fadeBase = isRoom ? style.userSlipBg : colors.bgUserCard;
    final border = isRoom
        ? accent.withValues(alpha: 0.28)
        : colors.borderSubtle;
    final primaryInk = isRoom ? style.inkPrimary : colors.textPrimary;
    final secondaryInk = isRoom ? style.inkSecondary : colors.textSecondary;
    final mutedInk = isRoom ? style.inkMuted : colors.textMuted;

    if (segments.length == 1) {
      return _buildSingleSegment(
        segment: segments.first,
        accent: accent,
        pillBg: pillBg,
        border: border,
        primaryInk: primaryInk,
        secondaryInk: secondaryInk,
        mutedInk: mutedInk,
      );
    }

    return _buildMultiSegments(
      segments: segments,
      accent: accent,
      pillBg: pillBg,
      fadeBase: fadeBase,
      border: border,
      primaryInk: primaryInk,
      secondaryInk: secondaryInk,
      mutedInk: mutedInk,
    );
  }

  Widget _buildSingleSegment({
    required QuotedPromptSegment segment,
    required Color accent,
    required Color pillBg,
    required Color border,
    required Color primaryInk,
    required Color secondaryInk,
    required Color mutedInk,
  }) {
    final hasSource = segment.source.isNotEmpty;
    final previewText = formatQuotePreviewText(segment.body);
    final pill = GestureDetector(
      key: const ValueKey<String>('user-quote-pill-single'),
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
        decoration: BoxDecoration(
          color: pillBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border, width: 0.85),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 2.5,
                  height: 15,
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    hasSource
                        ? '${segment.source} · ${segment.title}'
                        : segment.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      secondaryInk,
                      size: 11.6,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 15,
                  color: mutedInk,
                ),
              ],
            ),
            if (_expanded) ...[
              const SizedBox(height: 6),
              Container(
                key: const ValueKey<String>('user-quote-pill-expanded-body'),
                width: double.infinity,
                padding: const EdgeInsets.only(left: 9.5, top: 2),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: accent.withValues(alpha: 0.45),
                      width: 1.5,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasSource)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          segment.source,
                          style: PolyglotTypography.mono(
                            accent,
                            size: 10.0,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    SelectableText(
                      previewText.isNotEmpty ? previewText : segment.body,
                      style: PolyglotTypography.body(
                        primaryInk,
                        size: 12.2,
                      ).copyWith(height: 1.46),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (widget.onDismiss == null) return pill;
    return SkyIslandTearOffChip(
      key: const ValueKey<String>('quoted-context-pill-tear-off'),
      onDismiss: widget.onDismiss,
      dismissSemanticLabel: 'Remove quoted context',
      allowVerticalScrollCoexistence: widget.allowVerticalScrollCoexistence,
      borderRadius: 10.0,
      child: pill,
    );
  }

  Widget _buildMultiSegments({
    required List<QuotedPromptSegment> segments,
    required Color accent,
    required Color pillBg,
    required Color fadeBase,
    required Color border,
    required Color primaryInk,
    required Color secondaryInk,
    required Color mutedInk,
  }) {
    final badgeLabel =
        '引用 ${segments.length} 段上下文 ${_expanded ? '▴' : '▾'}';
    final headerPill = GestureDetector(
      key: const ValueKey<String>('user-quote-pill-multi'),
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
        decoration: BoxDecoration(
          color: pillBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border, width: 0.85),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.format_quote_rounded,
              size: 13.5,
              color: accent,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                badgeLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(
                  accent,
                  size: 11.2,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.onDismiss != null)
          SkyIslandTearOffChip(
            key: const ValueKey<String>('quoted-context-pill-tear-off'),
            onDismiss: widget.onDismiss,
            dismissSemanticLabel: 'Remove quoted context',
            allowVerticalScrollCoexistence:
                widget.allowVerticalScrollCoexistence,
            borderRadius: 999.0,
            child: headerPill,
          )
        else
          headerPill,
        if (_expanded) ...[
          Container(
            key: const ValueKey<String>('user-quote-pill-expanded-list'),
            margin: const EdgeInsets.only(top: 7),
            constraints: const BoxConstraints(
              maxHeight: _kMaxExpandedListHeight,
            ),
            child: Stack(
              clipBehavior: widget.onDismissSegment != null
                  ? Clip.none
                  : Clip.hardEdge,
              children: [
                NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) {
                    final metrics = notification.metrics;
                    final hasOverflow = metrics.maxScrollExtent > 2.0;
                    final canScrollDown =
                        hasOverflow &&
                        metrics.pixels < metrics.maxScrollExtent - 2.0;
                    if (hasOverflow != _hasVerticalOverflow ||
                        canScrollDown != _canScrollDown) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted || !_expanded) return;
                        setState(() {
                          _hasVerticalOverflow = hasOverflow;
                          _canScrollDown = canScrollDown;
                        });
                      });
                    }
                    return false;
                  },
                  child: _wrapExpandedSegmentScroll(
                    SingleChildScrollView(
                      controller: _listScrollController,
                      clipBehavior: widget.onDismissSegment != null
                          ? Clip.none
                          : Clip.hardEdge,
                      padding: EdgeInsets.only(
                        bottom: _canScrollDown ? 18 : 0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < segments.length; i++)
                            _buildMultiSegmentCard(
                              index: i,
                              segmentId: i < _segmentIds.length
                                  ? _segmentIds[i]
                                  : i,
                              segment: segments[i],
                              isLast: i == segments.length - 1,
                              accent: accent,
                              pillBg: pillBg,
                              border: border,
                              secondaryInk: secondaryInk,
                              mutedInk: mutedInk,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_canScrollDown)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: Container(
                        key: const ValueKey<String>(
                          'user-quote-pill-overflow-fade',
                        ),
                        height: 30,
                        decoration: BoxDecoration(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(9),
                          ),
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: <Color>[
                              fadeBase.withValues(alpha: 0.0),
                              fadeBase.withValues(alpha: 0.92),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_canScrollDown)
            Padding(
              key: const ValueKey<String>('user-quote-pill-scroll-cue'),
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 13,
                    color: mutedInk,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '下滑查看全部 ${segments.length} 段',
                    style: PolyglotTypography.mono(
                      mutedInk,
                      size: 9.8,
                      weight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _wrapExpandedSegmentScroll(Widget scrollView) {
    if (widget.onDismissSegment == null) return scrollView;
    return SkyIslandVerticalTearOffClip(child: scrollView);
  }

  Widget _buildMultiSegmentCard({
    required int index,
    required int segmentId,
    required QuotedPromptSegment segment,
    required bool isLast,
    required Color accent,
    required Color pillBg,
    required Color border,
    required Color secondaryInk,
    required Color mutedInk,
  }) {
    final previewText = formatQuotePreviewText(segment.body);
    final card = Container(
      key: ValueKey<String>('user-quote-pill-segment-card-$index'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6.5),
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: border, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                '#${index + 1}',
                style: PolyglotTypography.mono(
                  mutedInk,
                  size: 9.8,
                  weight: FontWeight.w600,
                ),
              ),
              if (segment.source.isNotEmpty) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    segment.source,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      accent,
                      size: 10.0,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 3),
          Text(
            previewText.isNotEmpty ? previewText : segment.body,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.body(
              secondaryInk,
              size: 11.8,
            ).copyWith(height: 1.42),
          ),
        ],
      ),
    );
    final dismissibleCard = widget.onDismissSegment != null
        ? SkyIslandTearOffChip(
            key: ValueKey<String>(
              'quoted-context-segment-tear-off-$segmentId',
            ),
            onDismiss: () => _handleDismissSegment(index, segmentId),
            dismissSemanticLabel: 'Remove quoted context #${index + 1}',
            allowVerticalScrollCoexistence: true,
            borderRadius: 9.0,
            child: card,
          )
        : card;
    return Padding(
      key: ValueKey<String>('quoted-context-segment-item-$segmentId'),
      padding: EdgeInsets.only(bottom: isLast ? 0 : 5),
      child: dismissibleCard,
    );
  }
}
