import 'package:flutter/rendering.dart'
    show RenderBox, RenderObject, RenderSliverMultiBoxAdaptor, SliverMultiBoxAdaptorParentData;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../state/pda_session_mirror.dart' show isThoughtTranscriptEntryType;

/// Lifted persistent expansion state for a single `ChatScreen` session.
///
/// Keyed by stable IDs (`entries.first.id` for groups, `entry.id` for steps)
/// so expansion survives offscreen `ListView` recycling, streaming group
/// growth, and `isStreaming: true -> false` settlement whenever the user has
/// explicitly interacted with a thought or tool step.
final class ChatTimelineExpansionController extends ChangeNotifier {
  final Set<String> _expandedGroupIds = <String>{};
  final Set<String> _collapsedGroupIds = <String>{};
  final Set<String> _expandedStepIds = <String>{};
  final Set<String> _userCollapsedThoughtIds = <String>{};

  /// Whether streaming thoughts auto-expand without an explicit user tap.
  ///
  /// Kept `true` for local `acpd-ffi` sessions (which carry full inline text)
  /// and set to `false` on remote catalog sessions so Studio streaming thoughts
  /// remain collapsed with zero automatic detail fetches (`ADR 0007 §3.1 #12`).
  bool autoExpandStreamingThoughts = true;

  String? _lastUserExpandedAnchorId;
  bool _lastChangeExpanded = false;

  /// The timeline `stableId` (`group:<id>` or `entry:<id>`) most recently
  /// expanded by the user, cleared when collapsed or reset.
  String? get lastUserExpandedAnchorId => _lastUserExpandedAnchorId;

  /// Whether the most recent user mutation expanded/engaged a card (vs
  /// collapsing or resetting).
  bool get lastChangeExpanded => _lastChangeExpanded;

  @visibleForTesting
  Set<String> get expandedGroupIds => Set<String>.unmodifiable(_expandedGroupIds);

  @visibleForTesting
  Set<String> get expandedStepIds => Set<String>.unmodifiable(_expandedStepIds);

  /// Returns `true` when [groupAnchorId] is explicitly expanded or auto-inherits
  /// expansion because one of its member entries is expanded or user-pinned.
  bool isGroupExpanded(
    String groupAnchorId,
    List<HubRemoteTranscriptEntry> entries,
  ) {
    if (_collapsedGroupIds.contains(groupAnchorId)) return false;
    if (_expandedGroupIds.contains(groupAnchorId)) return true;
    for (final entry in entries) {
      if (_expandedStepIds.contains(entry.id)) {
        return true;
      }
    }
    return false;
  }

  /// Sets the explicit expanded state for an activity step group keyed by its
  /// stable anchor (`entries.first.id`).
  void setGroupExpanded(String groupAnchorId, bool expanded) {
    var changed = false;
    if (expanded) {
      changed = _collapsedGroupIds.remove(groupAnchorId) || changed;
      changed = _expandedGroupIds.add(groupAnchorId) || changed;
      _lastUserExpandedAnchorId = 'group:$groupAnchorId';
    } else {
      changed = _expandedGroupIds.remove(groupAnchorId) || changed;
      changed = _collapsedGroupIds.add(groupAnchorId) || changed;
      if (_lastUserExpandedAnchorId == 'group:$groupAnchorId') {
        _lastUserExpandedAnchorId = null;
      }
    }
    if (changed) {
      _lastChangeExpanded = expanded;
      notifyListeners();
    }
  }

  /// Resolves the effective expanded state for a standalone or grouped
  /// transcript entry (`thought`, `agent_thought`, or `tool_call`).
  bool isStepExpanded(HubRemoteTranscriptEntry entry) {
    final id = entry.id;
    if (isThoughtTranscriptEntryType(entry.type)) {
      if (_userCollapsedThoughtIds.contains(id)) return false;
      if (_expandedStepIds.contains(id)) return true;
      return autoExpandStreamingThoughts && entry.isStreaming;
    }
    return _expandedStepIds.contains(id);
  }

  /// Records an explicit user toggle on a transcript entry.
  ///
  /// Expanding a thought adds it to [_expandedStepIds] so a later
  /// `isStreaming: true -> false` transition never slams it shut unexpectedly.
  void setStepExpanded(
    HubRemoteTranscriptEntry entry,
    bool expanded, {
    String? owningGroupAnchorId,
  }) {
    final id = entry.id;
    final isThought = isThoughtTranscriptEntryType(entry.type);
    var changed = false;
    if (isThought) {
      if (expanded) {
        changed = _userCollapsedThoughtIds.remove(id) || changed;
        changed = _expandedStepIds.add(id) || changed;
        if (owningGroupAnchorId != null) {
          changed = _collapsedGroupIds.remove(owningGroupAnchorId) || changed;
          _lastUserExpandedAnchorId = 'group:$owningGroupAnchorId';
        } else {
          _lastUserExpandedAnchorId = 'entry:$id';
        }
      } else {
        changed = _expandedStepIds.remove(id) || changed;
        changed = _userCollapsedThoughtIds.add(id) || changed;
        if (_lastUserExpandedAnchorId == 'entry:$id') {
          _lastUserExpandedAnchorId = null;
        }
      }
    } else {
      if (expanded) {
        changed = _expandedStepIds.add(id) || changed;
        if (owningGroupAnchorId != null) {
          changed = _collapsedGroupIds.remove(owningGroupAnchorId) || changed;
          _lastUserExpandedAnchorId = 'group:$owningGroupAnchorId';
        } else {
          _lastUserExpandedAnchorId = 'entry:$id';
        }
      } else {
        changed = _expandedStepIds.remove(id) || changed;
        if (_lastUserExpandedAnchorId == 'entry:$id') {
          _lastUserExpandedAnchorId = null;
        }
      }
    }
    if (changed) {
      _lastChangeExpanded = expanded;
      notifyListeners();
    }
  }

  /// Marks a thought entry as engaged by the user (e.g. tapping or reading its
  /// expanded body while streaming) so settlement never auto-collapses it.
  void pinThoughtOnEngagement(String entryId, {String? owningGroupAnchorId}) {
    if (_userCollapsedThoughtIds.contains(entryId)) return;
    var changed = _expandedStepIds.add(entryId);
    if (owningGroupAnchorId != null) {
      changed = _collapsedGroupIds.remove(owningGroupAnchorId) || changed;
      _lastUserExpandedAnchorId = 'group:$owningGroupAnchorId';
    } else {
      _lastUserExpandedAnchorId = 'entry:$entryId';
    }
    if (changed) {
      _lastChangeExpanded = true;
      notifyListeners();
    }
  }

  /// Returns `true` if the user currently has an actively expanded card anchor.
  bool get hasExplicitlyExpandedCard =>
      _lastUserExpandedAnchorId != null &&
      (_expandedGroupIds.isNotEmpty || _expandedStepIds.isNotEmpty);

  /// Clears all expansion state (called when switching sessions).
  void reset({bool notify = true}) {
    final hadAny =
        _expandedGroupIds.isNotEmpty ||
        _collapsedGroupIds.isNotEmpty ||
        _expandedStepIds.isNotEmpty ||
        _userCollapsedThoughtIds.isNotEmpty ||
        _lastUserExpandedAnchorId != null;
    _expandedGroupIds.clear();
    _collapsedGroupIds.clear();
    _expandedStepIds.clear();
    _userCollapsedThoughtIds.clear();
    _lastUserExpandedAnchorId = null;
    _lastChangeExpanded = false;
    if (hadAny && notify) notifyListeners();
  }
}

/// Inherited scope exposing [ChatTimelineExpansionController] to timeline rows
/// (including cards wrapped inside `PeelableMessageWrapper`) without forcing
/// every visible card to rebuild on unrelated toggles.
final class ChatTimelineExpansionScope extends InheritedWidget {
  const ChatTimelineExpansionScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final ChatTimelineExpansionController controller;

  static ChatTimelineExpansionController? maybeOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ChatTimelineExpansionScope>()
          ?.controller;

  @override
  bool updateShouldNotify(covariant ChatTimelineExpansionScope oldWidget) =>
      !identical(oldWidget.controller, controller);
}

/// Anti-drift `reverse: true` [ScrollController] for streaming chat timelines.
///
/// When the user is scrolled up reading history (`offset > anchorThreshold`) OR
/// is actively inspecting an expanded card (`preferredExpandedAnchorId != null`),
/// [_AnchoredReverseScrollPosition.applyContentDimensions] measures the exact
/// top-edge shift (`layoutOffset + size.height`) of the visible anchor child in
/// the `RenderSliverMultiBoxAdaptor` and compensates `correctPixels` in the
/// very same layout pass before painting.
///
/// Guarantees:
/// - Zero idle tickers / background timers (`pumpAndSettle` settles cleanly).
/// - Zero 1-frame visual flash or post-frame jump jitter.
/// - Smooth auto-follow when pinned at the bottom (`offset <= anchorThreshold`)
///   with no expanded inspection lock.
/// - Zero false jumps when older history is prepended at the top (`loadOlderEntries`).
final class AnchoredReverseScrollController extends ScrollController {
  AnchoredReverseScrollController({
    required this.reverseIndexToStableId,
    required this.isLastReverseIndex,
    required this.oldestStableId,
    required this.shouldLockForExpandedCard,
    this.preferredExpandedAnchorId,
    this.onAnchorPixelsCorrected,
    this.anchorThreshold = 24.0,
    super.initialScrollOffset,
    super.keepScrollOffset,
    super.debugLabel,
  });

  final String? Function(int reverseIndex) reverseIndexToStableId;
  final bool Function(int reverseIndex) isLastReverseIndex;
  final String? Function() oldestStableId;
  final bool Function() shouldLockForExpandedCard;
  final String? Function()? preferredExpandedAnchorId;
  final VoidCallback? onAnchorPixelsCorrected;
  final double anchorThreshold;

  bool _suppressExpandedAnchor = false;

  /// Resets the captured anchor (e.g. on session switch or explicit scroll to
  /// bottom). When [suppressExpandedAnchor] is `true`, expanded-card anchoring
  /// pauses until the user expands/engages a card again.
  void resetAnchor({bool suppressExpandedAnchor = false}) {
    _suppressExpandedAnchor = suppressExpandedAnchor;
    for (final pos in positions) {
      if (pos is _AnchoredReverseScrollPosition) {
        pos.clearAnchor(recapture: false);
      }
    }
  }

  /// Updates expanded-card anchoring after a user expansion/collapse toggle.
  ///
  /// Only explicit expand/engage actions re-arm expanded-card anchoring;
  /// collapses clear any stale anchor without re-locking bottom auto-follow.
  void onUserExpansionChanged({bool rearmExpandedAnchor = true}) {
    if (rearmExpandedAnchor) {
      _suppressExpandedAnchor = false;
    }
    for (final pos in positions) {
      if (pos is _AnchoredReverseScrollPosition) {
        pos.markNeedsRecapture();
      }
    }
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _AnchoredReverseScrollPosition(
      controller: this,
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

final class _AnchoredReverseScrollPosition
    extends ScrollPositionWithSingleContext {
  _AnchoredReverseScrollPosition({
    required this.controller,
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  final AnchoredReverseScrollController controller;

  String? _anchorStableId;
  double? _anchorTopOffset;
  Map<String, double> _visibleTopOffsets = const <String, double>{};
  double? _prevMaxScrollExtent;
  String? _prevOldestStableId;
  bool _needsRecapture = true;
  int _consecutiveCorrections = 0;

  bool get _isActiveUserOrProgrammaticScroll =>
      activity is DragScrollActivity ||
      activity is BallisticScrollActivity ||
      activity is DrivenScrollActivity;

  void clearAnchor({required bool recapture}) {
    _anchorStableId = null;
    _anchorTopOffset = null;
    _visibleTopOffsets = const <String, double>{};
    _prevMaxScrollExtent = null;
    _prevOldestStableId = null;
    _needsRecapture = recapture;
    _consecutiveCorrections = 0;
  }

  void markNeedsRecapture() {
    _needsRecapture = true;
    _anchorStableId = null;
    _anchorTopOffset = null;
    _visibleTopOffsets = const <String, double>{};
    _consecutiveCorrections = 0;
  }

  @override
  void applyUserOffset(double delta) {
    markNeedsRecapture();
    super.applyUserOffset(delta);
  }

  @override
  void jumpTo(double value) {
    if (value <= controller.anchorThreshold) {
      controller._suppressExpandedAnchor = true;
    }
    markNeedsRecapture();
    super.jumpTo(value);
  }

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if (to <= controller.anchorThreshold) {
      controller._suppressExpandedAnchor = true;
    }
    markNeedsRecapture();
    return super.animateTo(to, duration: duration, curve: curve);
  }

  @override
  void goIdle() {
    // Only a genuine scroll gesture settling at the bottom suppresses
    // expanded-card anchoring; a simple tap's HoldScrollActivity -> goIdle()
    // must NOT cancel anchoring for the card that was just tapped to expand.
    final wasScrolling =
        activity is DragScrollActivity || activity is BallisticScrollActivity;
    super.goIdle();
    if (hasPixels && hasContentDimensions) {
      if (wasScrolling && pixels <= controller.anchorThreshold) {
        controller._suppressExpandedAnchor = true;
      }
      final sliver = _findSliverList(context.notificationContext?.findRenderObject());
      if (sliver != null && !sliver.debugNeedsLayout) {
        _captureSnapshot(
          sliver: sliver,
          maxExtent: maxScrollExtent,
        );
      }
    }
  }

  bool _shouldAnchorNow() {
    if (!hasPixels) return false;
    if (pixels > controller.anchorThreshold) return true;
    if (!controller._suppressExpandedAnchor &&
        controller.shouldLockForExpandedCard()) {
      return true;
    }
    return false;
  }

  static RenderSliverMultiBoxAdaptor? _findSliverList(RenderObject? root) {
    if (root == null) return null;
    if (root is RenderSliverMultiBoxAdaptor) return root;
    RenderSliverMultiBoxAdaptor? found;
    root.visitChildren((child) {
      found ??= _findSliverList(child);
    });
    return found;
  }

  Map<String, ({double bottom, double top})> _readLaidOutBounds(
    RenderSliverMultiBoxAdaptor sliver,
  ) {
    final result = <String, ({double bottom, double top})>{};
    final totalScrollExtent = sliver.geometry?.scrollExtent;
    RenderBox? child = sliver.firstChild;
    while (child != null) {
      final next = sliver.childAfter(child);
      final pd = child.parentData;
      if (pd is SliverMultiBoxAdaptorParentData &&
          pd.index != null &&
          pd.layoutOffset != null) {
        final stableId = controller.reverseIndexToStableId(pd.index!);
        if (stableId != null) {
          final bottom = pd.layoutOffset!;
          double? top;
          if (next != null) {
            final nextPd = next.parentData;
            if (nextPd is SliverMultiBoxAdaptorParentData &&
                nextPd.layoutOffset != null) {
              top = nextPd.layoutOffset!;
            }
          } else if (totalScrollExtent != null &&
              totalScrollExtent >= bottom &&
              controller.isLastReverseIndex(pd.index!)) {
            top = totalScrollExtent;
          }
          result[stableId] = (bottom: bottom, top: top ?? bottom);
        }
      }
      child = next;
    }
    return result;
  }

  void _captureSnapshot({
    required RenderSliverMultiBoxAdaptor sliver,
    required double maxExtent,
  }) {
    final bounds = _readLaidOutBounds(sliver);
    _prevMaxScrollExtent = maxExtent;
    _prevOldestStableId = controller.oldestStableId();
    _visibleTopOffsets = <String, double>{
      for (final entry in bounds.entries) entry.key: entry.value.top,
    };

    if (!_shouldAnchorNow() || bounds.isEmpty) {
      _anchorStableId = null;
      _anchorTopOffset = null;
      _needsRecapture = false;
      return;
    }

    final preferredId = !controller._suppressExpandedAnchor
        ? controller.preferredExpandedAnchorId?.call()
        : null;
    if (preferredId != null && bounds.containsKey(preferredId)) {
      _anchorStableId = preferredId;
      _anchorTopOffset = bounds[preferredId]!.top;
      _needsRecapture = false;
      return;
    }

    // At the bottom (`pixels <= anchorThreshold`), never fall back to anchoring
    // a generic topmost item when no actively expanded card is visible; doing
    // so would permanently disable bottom auto-follow.
    if (pixels <= controller.anchorThreshold) {
      _anchorStableId = null;
      _anchorTopOffset = null;
      _needsRecapture = false;
      return;
    }

    // Pick the highest-offset (oldest / nearest top of viewport) visible child
    // inside the sliver's painted window so reading position stays rock-solid.
    final visibleStart = sliver.constraints.scrollOffset;
    final visibleEnd = visibleStart + sliver.constraints.remainingPaintExtent;
    String? bestId;
    double bestTop = -double.infinity;
    for (final entry in bounds.entries) {
      final b = entry.value;
      final intersectsViewport = b.top > visibleStart && b.bottom < visibleEnd;
      if (intersectsViewport && b.top > bestTop) {
        bestTop = b.top;
        bestId = entry.key;
      }
    }
    if (bestId == null) {
      // Fallback: pick any laid-out item with highest top.
      for (final entry in bounds.entries) {
        if (entry.value.top > bestTop) {
          bestTop = entry.value.top;
          bestId = entry.key;
        }
      }
    }
    _anchorStableId = bestId;
    _anchorTopOffset = bestId != null ? bestTop : null;
    _needsRecapture = false;
  }

  void _notifyAnchorCorrected() {
    final cb = controller.onAnchorPixelsCorrected;
    if (cb == null) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) => cb());
    } else {
      cb();
    }
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final sliver = _findSliverList(context.notificationContext?.findRenderObject());
    final canAnchor =
        sliver != null &&
        hasPixels &&
        !_isActiveUserOrProgrammaticScroll &&
        _shouldAnchorNow();

    if (canAnchor &&
        !_needsRecapture &&
        _anchorStableId != null &&
        _anchorTopOffset != null &&
        _consecutiveCorrections < 2) {
      final bounds = _readLaidOutBounds(sliver);
      double? delta;

      // Tier 1: Exact top-edge delta of the anchored item.
      final anchorBounds = bounds[_anchorStableId!];
      if (anchorBounds != null) {
        delta = anchorBounds.top - _anchorTopOffset!;
      } else if (_visibleTopOffsets.isNotEmpty) {
        // Tier 2: Any other previously visible item still laid out.
        for (final entry in bounds.entries) {
          final prevTop = _visibleTopOffsets[entry.key];
          if (prevTop != null) {
            delta = entry.value.top - prevTop;
            break;
          }
        }
      }

      // Tier 3: Giant single-frame burst (> viewport + cacheExtent) at bottom
      // while the oldest item at the top did NOT change (not a prepend).
      if (delta == null &&
          _prevMaxScrollExtent != null &&
          _prevOldestStableId != null &&
          _prevOldestStableId == controller.oldestStableId()) {
        final extentDelta = maxScrollExtent - _prevMaxScrollExtent!;
        if (extentDelta.abs() > 0.5) {
          delta = extentDelta;
        }
      }

      if (delta != null && delta.abs() > 0.5) {
        final target = (pixels + delta)
            .clamp(minScrollExtent, maxScrollExtent)
            .toDouble();
        if ((target - pixels).abs() > 0.5) {
          _consecutiveCorrections++;
          correctPixels(target);
          _prevMaxScrollExtent = maxScrollExtent;
          _prevOldestStableId = controller.oldestStableId();
          if (anchorBounds != null) {
            _anchorTopOffset = anchorBounds.top;
          }
          _visibleTopOffsets = <String, double>{
            for (final entry in bounds.entries) entry.key: entry.value.top,
          };
          _notifyAnchorCorrected();
          return false;
        }
      }
    }

    _consecutiveCorrections = 0;
    final result = super.applyContentDimensions(
      minScrollExtent,
      maxScrollExtent,
    );
    if (result && sliver != null && !_isActiveUserOrProgrammaticScroll) {
      _captureSnapshot(sliver: sliver, maxExtent: maxScrollExtent);
    } else if (!canAnchor) {
      _prevMaxScrollExtent = maxScrollExtent;
      _prevOldestStableId = controller.oldestStableId();
      if (!_shouldAnchorNow()) {
        _anchorStableId = null;
        _anchorTopOffset = null;
        _visibleTopOffsets = const <String, double>{};
      }
    }
    return result;
  }
}
