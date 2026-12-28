import 'dart:async';

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_session_mirror.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';

const double _kQueueSwapDownThresholdPx = 42.0;
const double _kQueueTearOffHorizThresholdPx = 72.0;

/// Dynamic 1D Queue Rail Island (`TD-005` / ADR 0014 §3).
///
/// - Completely hidden when [runtimeState.hasQueuedWork] is `false`.
/// - Appears as a compact dynamic 1D micro-anchor (`⇶ ×N` / `⇶ PAUSED · ×N`)
///   hovering above the composer dock and expands into a strict-FIFO 1D list
///   on tap (NO drag-to-reorder).
/// - **1D Queue -> Composer Dock Atomic Swap:** dragging any queued item down
///   toward the composer magnetic lip (`>= 42dp`) invokes [onAtomicSwap] with
///   zero confirmation dialog.
/// - **Small-Control-Only Outward Tear-Off:** dragging a compact queued pill
///   (`<= 44dp` height) horizontally outward (`>= 72dp`, respecting `>= 24dp`
///   Android edge exclusion) cancels that single item, alongside a single-tap
///   `×` button and Semantics custom actions.
final class SkyQueueRailIsland extends StatefulWidget {
  const SkyQueueRailIsland({
    super.key,
    required this.runtimeState,
    required this.onQueueAction,
    required this.onAtomicSwap,
    this.onDropArmedChanged,
    this.swapInFlight = false,
  });

  final PdaSessionRuntimeState runtimeState;
  final Future<void> Function(String action, {String? itemId}) onQueueAction;
  final Future<void> Function(PdaQueuedPrompt item) onAtomicSwap;
  final ValueChanged<bool>? onDropArmedChanged;
  final bool swapInFlight;

  @override
  State<SkyQueueRailIsland> createState() => _SkyQueueRailIslandState();
}

final class _SkyQueueRailIslandState extends State<SkyQueueRailIsland> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<int> _scrollCancelEpoch = ValueNotifier<int>(0);
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant SkyQueueRailIsland oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.runtimeState.hasQueuedWork && _expanded) {
      _expanded = false;
      widget.onDropArmedChanged?.call(false);
    }
  }

  @override
  void dispose() {
    widget.onDropArmedChanged?.call(false);
    _scrollController.dispose();
    _scrollCancelEpoch.dispose();
    super.dispose();
  }

  bool get _canScrollBackUp =>
      _scrollController.hasClients && _scrollController.position.pixels > 0.5;

  @override
  Widget build(BuildContext context) {
    final state = widget.runtimeState;
    if (!state.hasQueuedWork) return const SizedBox.shrink();

    final palette = SkyIslandPalette.of(context);
    final queued = state.queuedPrompts;
    final steerBuffered = state.steerBufferedPrompts;
    final totalCount = queued.length + steerBuffered.length;
    final isPaused = state.isQueuePaused;
    final accent = isPaused ? palette.roomAccent : palette.studioAccent;

    if (!_expanded) {
      final anchorLabel = isPaused
          ? '⇶ PAUSED · ×$totalCount'
          : queued.isNotEmpty
              ? '⇶ ×$totalCount'
              : '⇶ STEER · ×$totalCount';
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          button: true,
          label: isPaused
              ? 'Paused prompt queue, $totalCount items, tap to expand'
              : 'Queued prompts, $totalCount items, tap to expand',
          child: GestureDetector(
            key: const ValueKey<String>('sky-queue-anchor-badge'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              unawaited(HapticFeedback.selectionClick());
              setState(() => _expanded = true);
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: 1.0,
                child: SkyIslandSurface(
                  altitude: SkyIslandAltitude.anchoredChrome,
                  radius: 999.0,
                  accentColor: accent,
                  rimStrength: isPaused
                      ? SkyIslandTokens.rimStrengthActive
                      : SkyIslandTokens.rimStrengthResting,
                  skylightTint: SkyIslandTokens.skylightTintDefault,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  showUndersideLip: false,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        anchorLabel,
                        style: SkyIslandTokens.monoStyle(
                          accent,
                          size: SkyIslandTokens.textLabel,
                          weight: FontWeight.w600,
                          letterSpacing: SkyIslandTokens.letterSpacingTight,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 14,
                        color: palette.inkMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final headerTitle = isPaused
        ? 'Queue Paused (${queued.length})'
        : queued.isNotEmpty
            ? 'Queued (${queued.length})'
            : 'Steering Next (${steerBuffered.length})';

    return SkyIslandSurface(
      key: const ValueKey<String>('chat-prompt-queue-strip'),
      altitude: SkyIslandAltitude.ephemeralFocus,
      radius: SkyIslandTokens.radiusStandard,
      accentColor: accent,
      rimStrength: SkyIslandTokens.rimStrengthHero,
      skylightTint: SkyIslandTokens.skylightTintHero,
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isPaused
                    ? Icons.pause_circle_outline_rounded
                    : Icons.queue_play_next_rounded,
                size: 14,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    accent,
                    size: SkyIslandTokens.textLabel,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              if (isPaused)
                _QueueHeaderAction(
                  label: 'Resume',
                  color: palette.studioAccent,
                  onTap: () => unawaited(widget.onQueueAction('resume')),
                )
              else if (queued.isNotEmpty)
                _QueueHeaderAction(
                  label: 'Pause',
                  color: palette.inkSecondary,
                  onTap: () => unawaited(widget.onQueueAction('pause')),
                ),
              if (queued.isNotEmpty)
                _QueueHeaderAction(
                  label: 'Clear',
                  color: palette.dangerAccent,
                  onTap: () => unawaited(widget.onQueueAction('clear')),
                ),
              Semantics(
                button: true,
                label: 'Collapse queue',
                child: InkWell(
                  key: const ValueKey<String>('sky-queue-collapse-button'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    unawaited(HapticFeedback.selectionClick());
                    setState(() => _expanded = false);
                  },
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: palette.inkMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (isPaused && (state.queuePauseReason?.trim().isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                state.queuePauseReason!.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(palette.inkMuted, size: 11),
              ),
            ),
          if (queued.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                queued.every((q) => q.isChildCompletionNotification)
                    ? 'Waiting for current turn · drag sideways to remove'
                    : 'Drag down to composer to edit · drag sideways to remove',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(
                  palette.inkMuted,
                  size: SkyIslandTokens.textMicro,
                ),
              ),
            ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 152),
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: (notification) {
                if (notification.metrics.axis == Axis.vertical &&
                    (notification.scrollDelta?.abs() ?? 0.0) > 0.5) {
                  _scrollCancelEpoch.value++;
                }
                return false;
              },
              child: SingleChildScrollView(
                controller: _scrollController,
                physics: const ClampingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in steerBuffered)
                      _buildSteerRow(palette, item),
                    for (var i = 0; i < queued.length; i++)
                      _SkyQueuedItemPill(
                        key: ValueKey<String>('sky-queue-item-${queued[i].id}'),
                        index: i + 1,
                        item: queued[i],
                        disabled: widget.swapInFlight,
                        scrollCancelListenable: _scrollCancelEpoch,
                        shouldYieldVerticalScroll: () => _canScrollBackUp,
                        onDropArmedChanged: widget.onDropArmedChanged,
                        onAtomicSwap: () => unawaited(
                          widget.onAtomicSwap(queued[i]),
                        ),
                        onRemove: () => unawaited(
                          widget.onQueueAction('remove', itemId: queued[i].id),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSteerRow(SkyIslandPalette palette, PdaQueuedPrompt item) {
    return Container(
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: palette.surfaceRecessed.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: palette.roomAccent.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Text(
            'STEER',
            style: SkyIslandTokens.monoStyle(
              palette.roomAccent,
              size: SkyIslandTokens.textMicro,
              weight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              item.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(palette.inkPrimary, size: 12),
            ),
          ),
        ],
      ),
    );
  }
}

final class _QueueHeaderAction extends StatelessWidget {
  const _QueueHeaderAction({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              label,
              style: SkyIslandTokens.monoStyle(
                color,
                size: SkyIslandTokens.textLabel,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _QueuePillDragAxis { none, downToComposer, outwardTearOff, rejected }

final class _SkyQueuedItemPill extends StatefulWidget {
  const _SkyQueuedItemPill({
    super.key,
    required this.index,
    required this.item,
    required this.disabled,
    required this.scrollCancelListenable,
    required this.shouldYieldVerticalScroll,
    required this.onAtomicSwap,
    required this.onRemove,
    this.onDropArmedChanged,
  });

  final int index;
  final PdaQueuedPrompt item;
  final bool disabled;
  final Listenable scrollCancelListenable;
  final bool Function() shouldYieldVerticalScroll;
  final VoidCallback onAtomicSwap;
  final VoidCallback onRemove;
  final ValueChanged<bool>? onDropArmedChanged;

  @override
  State<_SkyQueuedItemPill> createState() => _SkyQueuedItemPillState();
}

final class _SkyQueuedItemPillState extends State<_SkyQueuedItemPill> {
  int? _pointerId;
  Offset _downGlobal = Offset.zero;
  Offset _offset = Offset.zero;
  _QueuePillDragAxis _axis = _QueuePillDragAxis.none;
  bool _armedSwap = false;
  bool _armedTearOff = false;

  @override
  void initState() {
    super.initState();
    widget.scrollCancelListenable.addListener(_onParentScroll);
  }

  @override
  void didUpdateWidget(covariant _SkyQueuedItemPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.scrollCancelListenable,
      widget.scrollCancelListenable,
    )) {
      oldWidget.scrollCancelListenable.removeListener(_onParentScroll);
      widget.scrollCancelListenable.addListener(_onParentScroll);
    }
  }

  void _onParentScroll() {
    if (_pointerId == null) return;
    _axis = _QueuePillDragAxis.rejected;
    _setArmedSwap(false);
    _armedTearOff = false;
    if (_offset != Offset.zero && mounted) {
      setState(() => _offset = Offset.zero);
    }
  }

  void _setArmedSwap(bool armed) {
    if (_armedSwap == armed) return;
    _armedSwap = armed;
    if (armed) unawaited(HapticFeedback.selectionClick());
    widget.onDropArmedChanged?.call(armed);
  }

  void _resetDrag() {
    _pointerId = null;
    _axis = _QueuePillDragAxis.none;
    _setArmedSwap(false);
    _armedTearOff = false;
    if (_offset != Offset.zero && mounted) {
      setState(() => _offset = Offset.zero);
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!mounted || widget.disabled || _pointerId != null) return;
    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }
    _pointerId = event.pointer;
    _downGlobal = event.position;
    _axis = _QueuePillDragAxis.none;
    _armedSwap = false;
    _armedTearOff = false;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!mounted ||
        event.pointer != _pointerId ||
        _axis == _QueuePillDragAxis.rejected) {
      return;
    }
    final delta = event.position - _downGlobal;
    if (_axis == _QueuePillDragAxis.none) {
      if (delta.distance < 8.0) return;
      if (delta.dy > delta.dx.abs() && delta.dy > 0) {
        if (widget.item.isChildCompletionNotification ||
            widget.shouldYieldVerticalScroll()) {
          _axis = _QueuePillDragAxis.rejected;
          return;
        }
        _axis = _QueuePillDragAxis.downToComposer;
      } else if (delta.dx.abs() > delta.dy.abs()) {
        _axis = _QueuePillDragAxis.outwardTearOff;
      } else {
        return;
      }
    }

    if (_axis == _QueuePillDragAxis.downToComposer) {
      final dy = delta.dy.clamp(0.0, 64.0).toDouble();
      _setArmedSwap(dy >= _kQueueSwapDownThresholdPx);
      setState(() => _offset = Offset(0.0, dy * 0.55));
    } else if (_axis == _QueuePillDragAxis.outwardTearOff) {
      final dx = delta.dx.clamp(-110.0, 110.0).toDouble();
      final nextTear = dx.abs() >= _kQueueTearOffHorizThresholdPx;
      if (nextTear && !_armedTearOff) {
        unawaited(HapticFeedback.mediumImpact());
      }
      _armedTearOff = nextTear;
      setState(() => _offset = Offset(dx * 0.65, 0.0));
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (!mounted || event.pointer != _pointerId) return;
    final commitSwap = _armedSwap;
    final commitTearOff = _armedTearOff;
    _resetDrag();
    if (commitSwap) {
      widget.onAtomicSwap();
    } else if (commitTearOff) {
      unawaited(HapticFeedback.heavyImpact());
      widget.onRemove();
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (!mounted || event.pointer != _pointerId) return;
    _resetDrag();
  }

  @override
  void dispose() {
    widget.scrollCancelListenable.removeListener(_onParentScroll);
    final wasArmed = _armedSwap;
    _pointerId = null;
    _axis = _QueuePillDragAxis.none;
    _armedSwap = false;
    _armedTearOff = false;
    if (wasArmed) {
      widget.onDropArmedChanged?.call(false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final isChildNotification = widget.item.isChildCompletionNotification;
    final compactText = isChildNotification
        ? 'Child completed · ${widget.item.childNotificationLabel}'
        : widget.item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final borderColor = _armedTearOff
        ? palette.dangerAccent
        : _armedSwap
            ? palette.studioAccent
            : isChildNotification
                ? palette.confirmAccent.withValues(alpha: 0.42)
                : palette.hairline;

    return Semantics(
      label: isChildNotification
          ? 'Queued child notification ${widget.index}: $compactText'
          : 'Queued item ${widget.index}: $compactText',
      hint: isChildNotification
          ? 'Drag sideways to remove'
          : 'Drag down into composer to edit, or drag sideways to remove',
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        if (!isChildNotification)
          const CustomSemanticsAction(label: 'Edit in composer'):
              widget.onAtomicSwap,
        const CustomSemanticsAction(label: 'Remove from queue'):
            widget.onRemove,
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: Transform.translate(
          offset: _offset,
          child: Container(
            constraints: const BoxConstraints(minHeight: 46.0, maxHeight: 46.0),
            margin: const EdgeInsets.only(bottom: 5),
            padding: const EdgeInsets.only(left: 10, right: 2),
            decoration: BoxDecoration(
              color: _armedTearOff
                  ? palette.dangerAccent.withValues(alpha: 0.14)
                  : _armedSwap
                      ? palette.studioAccent.withValues(alpha: 0.14)
                      : palette.surfaceRecessed.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              children: [
                if (isChildNotification)
                  Icon(
                    Icons.subdirectory_arrow_right_rounded,
                    size: 14,
                    color: _armedTearOff
                        ? palette.dangerAccent
                        : palette.confirmAccent,
                  )
                else
                  Text(
                    '#${widget.index}',
                    style: SkyIslandTokens.monoStyle(
                      _armedSwap ? palette.studioAccent : palette.inkMuted,
                      size: SkyIslandTokens.textCaption,
                      weight: FontWeight.w600,
                    ),
                  ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _armedTearOff
                        ? 'Release to remove'
                        : _armedSwap
                            ? 'Release to edit in composer'
                            : compactText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      _armedTearOff
                          ? palette.dangerAccent
                          : _armedSwap
                              ? palette.studioAccent
                              : isChildNotification
                                  ? palette.inkSecondary
                                  : palette.inkPrimary,
                      size: 12,
                    ),
                  ),
                ),
                Semantics(
                  button: true,
                  label: 'Remove queued item ${widget.index}',
                  child: InkWell(
                    key: ValueKey<String>(
                      'sky-queue-item-remove-${widget.item.id}',
                    ),
                    borderRadius: BorderRadius.circular(999),
                    onTap: widget.onRemove,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: palette.inkMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
