import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/widgets.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import '../widgets/room_style.dart';

/// Controller managing tactile Room Mode bottom-overscroll whisper peek
/// progress without coupling a `TickerProvider` onto the outer screen shell.
///
/// The spring retraction ticker lives exclusively inside
/// [ChatRoomWhisperPeekHost].
final class ChatRoomWhisperPeekController {
  static const double _kPeekStartPx = 20.0;
  static const double _kPeekFullPx = 72.0;

  final ValueNotifier<double> _progressNotifier = ValueNotifier<double>(0.0);
  double _overscrollPx = 0.0;
  bool _hapticFired = false;
  bool _enabled = false;
  int _retractSeq = 0;
  bool _disposed = false;
  _ChatRoomWhisperPeekHostState? _host;

  ValueListenable<double> get progressListenable => _progressNotifier;

  bool get enabled => _enabled;

  void syncEnabled(bool nextEnabled) {
    if (_enabled && !nextEnabled) {
      reset(immediate: true);
    }
    _enabled = nextEnabled;
  }

  void _attachHost(_ChatRoomWhisperPeekHostState host) {
    _host = host;
  }

  void _detachHost(_ChatRoomWhisperPeekHostState host) {
    if (identical(_host, host)) {
      _host = null;
    }
  }

  void _setProgressFromAnimation(double rawValue) {
    if (_disposed) return;
    _progressNotifier.value = rawValue.clamp(0.0, 1.0);
  }

  void _clearProgress({required int seq, required bool inBuildPhase}) {
    if (inBuildPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed || seq != _retractSeq) return;
        _host?._snapToZero();
        _progressNotifier.value = 0.0;
      });
    } else {
      _host?._snapToZero();
      _progressNotifier.value = 0.0;
    }
  }

  void reset({required bool immediate}) {
    if (_disposed) return;
    final seq = ++_retractSeq;
    _overscrollPx = 0.0;
    _hapticFired = false;
    final current = _progressNotifier.value;
    final inBuildPhase =
        SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle;
    if (current <= 0.005) {
      _host?._stopAnimation();
      if (current != 0.0) {
        _clearProgress(seq: seq, inBuildPhase: inBuildPhase);
      }
      return;
    }
    final host = _host;
    if (immediate || host == null || !host._canAnimateRetract) {
      host?._stopAnimation();
      _clearProgress(seq: seq, inBuildPhase: inBuildPhase);
      return;
    }
    host._startSpringRetract(
      from: current,
      onComplete: () {
        if (_disposed || seq != _retractSeq) return;
        _host?._snapToZero();
        _progressNotifier.value = 0.0;
      },
    );
  }

  void _updateFromOverscrollPx(double nextPx) {
    final clampedPx = nextPx.clamp(0.0, 96.0);
    _overscrollPx = clampedPx;
    final progress =
        ((clampedPx - _kPeekStartPx) / (_kPeekFullPx - _kPeekStartPx)).clamp(
          0.0,
          1.0,
        );
    if (progress != _progressNotifier.value) {
      _progressNotifier.value = progress;
    }
    if (progress >= 0.85 && !_hapticFired) {
      _hapticFired = true;
      unawaited(HapticFeedback.selectionClick());
    } else if (progress < 0.40 && _hapticFired) {
      _hapticFired = false;
    }
  }

  bool handleScrollNotification(ScrollNotification notification) {
    if (!_enabled ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      if (_host?._isAnimating ?? false) {
        _retractSeq++;
        _host?._stopAnimation();
        final current = _progressNotifier.value;
        if (current > 0.0) {
          _overscrollPx =
              _kPeekStartPx + current * (_kPeekFullPx - _kPeekStartPx);
        }
      }
      return false;
    }
    if (notification is OverscrollNotification) {
      if (notification.dragDetails == null) return false;
      if (notification.overscroll < 0.0) {
        _updateFromOverscrollPx(_overscrollPx + (-notification.overscroll));
      } else if (notification.overscroll > 0.0 && _overscrollPx > 0.0) {
        _updateFromOverscrollPx(_overscrollPx - notification.overscroll);
      }
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      if (notification.metrics.pixels < 0.0) {
        _updateFromOverscrollPx(-notification.metrics.pixels);
      } else if (notification.metrics.pixels > 0.0 &&
          (_overscrollPx > 0.0 || _progressNotifier.value > 0.0)) {
        reset(immediate: true);
      }
      return false;
    }
    if (notification is ScrollEndNotification) {
      reset(immediate: false);
    }
    return false;
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
  }) {
    reset(immediate: true);
    _enabled = false;
  }

  void dispose() {
    _host?._stopAnimation();
    _host = null;
    _disposed = true;
    _progressNotifier.dispose();
  }
}

/// Self-contained Room Mode overscroll whisper peek band owning its own
/// [SingleTickerProviderStateMixin] for spring retraction (0 dp at rest,
/// zero idle tickers).
final class ChatRoomWhisperPeekHost extends StatefulWidget {
  const ChatRoomWhisperPeekHost({
    super.key,
    required this.controller,
    required this.roomStyle,
    required this.mainlineCount,
    required this.latestEntryId,
  });

  final ChatRoomWhisperPeekController controller;
  final RoomStyle roomStyle;
  final int mainlineCount;
  final String? latestEntryId;

  @override
  State<ChatRoomWhisperPeekHost> createState() =>
      _ChatRoomWhisperPeekHostState();
}

final class _ChatRoomWhisperPeekHostState extends State<ChatRoomWhisperPeekHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _retractController;

  bool get _isAnimating => _retractController.isAnimating;

  bool get _canAnimateRetract =>
      mounted && !MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    _retractController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onRetractTick);
    widget.controller._attachHost(this);
  }

  @override
  void didUpdateWidget(covariant ChatRoomWhisperPeekHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller._detachHost(this);
      widget.controller._attachHost(this);
    }
  }

  @override
  void dispose() {
    widget.controller._detachHost(this);
    _retractController
      ..removeListener(_onRetractTick)
      ..dispose();
    super.dispose();
  }

  void _onRetractTick() {
    if (!mounted) return;
    widget.controller._setProgressFromAnimation(_retractController.value);
  }

  void _stopAnimation() => _retractController.stop();

  void _snapToZero() => _retractController.value = 0.0;

  void _startSpringRetract({
    required double from,
    required VoidCallback onComplete,
  }) {
    _retractController.stop();
    _retractController.value = from;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: from,
      end: 0.0,
      velocity: -1.6,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(_retractController.animateWith(sim).whenComplete(onComplete));
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<double>(
        valueListenable: widget.controller.progressListenable,
        builder: (context, progress, _) {
          if (progress <= 0.005) {
            return const SizedBox.shrink();
          }
          final eased = Curves.easeOutCubic.transform(
            progress.clamp(0.0, 1.0),
          );
          return Opacity(
            key: const ValueKey<String>('room-whisper-peek-band'),
            opacity: eased,
            child: Transform.translate(
              offset: Offset(0.0, (1.0 - eased) * 24.0),
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.roomStyle.cardBg.withValues(alpha: 0.90),
                    borderRadius: BorderRadius.circular(
                      SkyIslandTokens.radiusRoomRest,
                    ),
                    border: Border.all(
                      color: widget.roomStyle.hairlineColor,
                      width: SkyIslandTokens.lightGlassHairlineWidth,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18.0,
                      vertical: SkyIslandTokens.spaceSm,
                    ),
                    child: RoomFooterMark(
                      roomStyle: widget.roomStyle,
                      activityPulseCount: widget.mainlineCount,
                      lastEntryId: widget.latestEntryId,
                      enableIdlePerk: false,
                      twitchOnMount: true,
                      padding: EdgeInsets.zero,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
