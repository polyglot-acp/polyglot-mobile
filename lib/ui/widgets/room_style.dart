import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_room_pack_loader.dart';

/// Decorative polyline stroke rendered inside the optional `46×16` Room Mode
/// timeline footer mark.
@immutable
final class RoomFooterStroke {
  const RoomFooterStroke({
    required this.points,
    required this.color,
    this.strokeWidth = 1.2,
    this.smooth = false,
  });

  final List<Offset> points;
  final Color color;
  final double strokeWidth;
  final bool smooth;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! RoomFooterStroke) return false;
    if (color != other.color ||
        strokeWidth != other.strokeWidth ||
        smooth != other.smooth) {
      return false;
    }
    if (points.length != other.points.length) return false;
    for (var i = 0; i < points.length; i++) {
      if (points[i] != other.points[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(points), color, strokeWidth, smooth);
}

/// Editorial visual palette, micro-motion parameters, and $O(1)$ string
/// overlay model for Room Mode.
///
/// Built-in defaults ([editorialNight] and [editorialLight]) are completely
/// neutral warm darkroom / warm cotton palettes with zero decorative strokes.
@immutable
final class RoomStyle {
  const RoomStyle({
    required this.paperBg,
    required this.userSlipBg,
    required this.cardBg,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.hairlineColor,
    required this.accentWarm,
    required this.accentFocus,
    required this.curtainWarmColors,
    required this.curtainFocusColors,
    this.cardRadius = 14.0,
    this.bubbleRadius = 16.0,
    this.transitionDuration = const Duration(milliseconds: 280),
    this.transitionCurve = Curves.easeOutQuart,
    this.strings = const <String, String>{},
    this.ambientWhisper,
    this.footerStrokes = const <RoomFooterStroke>[],
  });

  /// Default "Editorial Night" warm darkroom journal palette.
  static const RoomStyle editorialNight = RoomStyle(
    paperBg: Color(0xFF0D0C0B),
    userSlipBg: Color(0xFF191815),
    cardBg: Color(0xFF151412),
    inkPrimary: Color(0xFFE4DFD7),
    inkSecondary: Color(0xFF9E988F),
    inkMuted: Color(0xFF6E6961),
    hairlineColor: Color(0x14E4DFD7),
    accentWarm: Color(0xFFCFA97C),
    accentFocus: Color(0xFF8EA6D8),
    curtainWarmColors: <Color>[
      Color(0x00CFA97C),
      Color(0xCCCFA97C),
      Color(0x00CFA97C),
    ],
    curtainFocusColors: <Color>[
      Color(0x008EA6D8),
      Color(0xCC8EA6D8),
      Color(0x008EA6D8),
    ],
  );

  /// Clean warm cotton paper adaptation for Light Mode.
  static const RoomStyle editorialLight = RoomStyle(
    paperBg: Color(0xFFF6F2EB),
    userSlipBg: Color(0xFFEBE4D8),
    cardBg: Color(0xFFFBF9F5),
    inkPrimary: Color(0xFF231F1B),
    inkSecondary: Color(0xFF5C554C),
    inkMuted: Color(0xFF867E73),
    hairlineColor: Color(0x17231F1B),
    accentWarm: Color(0xFF9C6F3F),
    accentFocus: Color(0xFF4F6B9A),
    curtainWarmColors: <Color>[
      Color(0x009C6F3F),
      Color(0xCC9C6F3F),
      Color(0x009C6F3F),
    ],
    curtainFocusColors: <Color>[
      Color(0x004F6B9A),
      Color(0xCC4F6B9A),
      Color(0x004F6B9A),
    ],
  );

  /// Resolves a [RoomStyle] for [brightness], applying any valid overrides
  /// from an optional local [pack].
  factory RoomStyle.fromPack(
    PdaRoomPackData? pack, {
    Brightness brightness = Brightness.dark,
  }) {
    final base = brightness == Brightness.light
        ? editorialLight
        : editorialNight;
    if (pack == null || pack.isEmpty) return base;

    final paletteOverrides = brightness == Brightness.light
        ? pack.lightColors
        : pack.colors;

    Color pickColor(String key, Color fallback) {
      final argb = paletteOverrides[key];
      return argb != null ? Color(argb) : fallback;
    }

    List<Color> pickCurtain(List<int> raw, List<Color> fallback) {
      if (raw.isEmpty) return fallback;
      if (raw.length == 1) {
        final c = Color(raw.first);
        return <Color>[
          c.withValues(alpha: 0),
          c.withValues(alpha: 0.8),
          c.withValues(alpha: 0),
        ];
      }
      return List<Color>.unmodifiable(raw.map(Color.new));
    }

    final defaultStrokeColor = pickColor('inkMuted', base.inkMuted);
    final strokes = pack.footerStrokes
        .map(
          (s) => RoomFooterStroke(
            points: List<Offset>.unmodifiable(
              s.points.map((pt) => Offset(pt.x, pt.y)),
            ),
            color: s.colorArgb != null
                ? Color(s.colorArgb!)
                : defaultStrokeColor,
            strokeWidth: s.strokeWidth,
            smooth: s.smooth,
          ),
        )
        .toList(growable: false);

    return RoomStyle(
      paperBg: pickColor('paperBg', base.paperBg),
      userSlipBg: pickColor('userSlipBg', base.userSlipBg),
      cardBg: pickColor('cardBg', base.cardBg),
      inkPrimary: pickColor('inkPrimary', base.inkPrimary),
      inkSecondary: pickColor('inkSecondary', base.inkSecondary),
      inkMuted: pickColor('inkMuted', base.inkMuted),
      hairlineColor: pickColor('hairlineColor', base.hairlineColor),
      accentWarm: pickColor('accentWarm', base.accentWarm),
      accentFocus: pickColor('accentFocus', base.accentFocus),
      curtainWarmColors: brightness == Brightness.dark
          ? pickCurtain(pack.curtainWarmColors, base.curtainWarmColors)
          : base.curtainWarmColors,
      curtainFocusColors: brightness == Brightness.dark
          ? pickCurtain(pack.curtainFocusColors, base.curtainFocusColors)
          : base.curtainFocusColors,
      cardRadius: pack.cardRadius ?? base.cardRadius,
      bubbleRadius: pack.bubbleRadius ?? base.bubbleRadius,
      transitionDuration: pack.transitionMs != null
          ? Duration(milliseconds: pack.transitionMs!)
          : base.transitionDuration,
      transitionCurve: base.transitionCurve,
      strings: pack.strings,
      ambientWhisper: pack.ambientWhisper,
      footerStrokes: List<RoomFooterStroke>.unmodifiable(strokes),
    );
  }

  final Color paperBg;
  final Color userSlipBg;
  final Color cardBg;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color hairlineColor;
  final Color accentWarm;
  final Color accentFocus;
  final List<Color> curtainWarmColors;
  final List<Color> curtainFocusColors;
  final double cardRadius;
  final double bubbleRadius;
  final Duration transitionDuration;
  final Curve transitionCurve;
  final Map<String, String> strings;
  final String? ambientWhisper;
  final List<RoomFooterStroke> footerStrokes;

  /// $O(1)$ lookup for optional local UI microcopy overrides with safe
  /// fallback to built-in neutral copy.
  String text(String key, {required String fallback}) {
    final override = strings[key];
    if (override == null) return fallback;
    final trimmed = override.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }

  bool get hasFooterDecoration =>
      footerStrokes.isNotEmpty ||
      (ambientWhisper != null && ambientWhisper!.trim().isNotEmpty);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! RoomStyle) return false;
    return paperBg == other.paperBg &&
        userSlipBg == other.userSlipBg &&
        cardBg == other.cardBg &&
        inkPrimary == other.inkPrimary &&
        inkSecondary == other.inkSecondary &&
        inkMuted == other.inkMuted &&
        hairlineColor == other.hairlineColor &&
        accentWarm == other.accentWarm &&
        accentFocus == other.accentFocus &&
        cardRadius == other.cardRadius &&
        bubbleRadius == other.bubbleRadius &&
        transitionDuration == other.transitionDuration &&
        transitionCurve == other.transitionCurve &&
        ambientWhisper == other.ambientWhisper &&
        listEquals(curtainWarmColors, other.curtainWarmColors) &&
        listEquals(curtainFocusColors, other.curtainFocusColors) &&
        mapEquals(strings, other.strings) &&
        listEquals(footerStrokes, other.footerStrokes);
  }

  @override
  int get hashCode => Object.hash(
    paperBg,
    userSlipBg,
    cardBg,
    inkPrimary,
    inkSecondary,
    inkMuted,
    hairlineColor,
    accentWarm,
    accentFocus,
    cardRadius,
    bubbleRadius,
    transitionDuration,
    transitionCurve,
    ambientWhisper,
    Object.hashAll(curtainWarmColors),
    Object.hashAll(curtainFocusColors),
    Object.hashAllUnordered(
      strings.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAll(footerStrokes),
  );
}

/// Razor-thin 1.5px interactive Curtain Thread placed along the bottom edge of
/// the Room Mode AppBar.
///
/// Tapping toggles per-session Chain-of-Thought visibility cleanly with gentle
/// tactile feedback and smooth warm-bronze <-> cool-slate transition.
final class RoomCurtainThread extends StatelessWidget {
  const RoomCurtainThread({
    super.key,
    required this.roomStyle,
    required this.showChainOfThought,
    required this.onToggle,
  });

  final RoomStyle roomStyle;
  final bool showChainOfThought;
  final VoidCallback onToggle;

  static List<Color> _lerpGradient(
    List<Color> a,
    List<Color> b,
    double t,
  ) {
    if (a.isEmpty && b.isEmpty) {
      return const <Color>[Colors.transparent, Colors.transparent];
    }
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    final len = a.length >= b.length ? a.length : b.length;
    return List<Color>.generate(len, (i) {
      final ca = a[i.clamp(0, a.length - 1)];
      final cb = b[i.clamp(0, b.length - 1)];
      return Color.lerp(ca, cb, t) ?? cb;
    });
  }

  @override
  Widget build(BuildContext context) {
    final label = showChainOfThought
        ? roomStyle.text(
            'room.curtain_hide_label',
            fallback: 'Hide chain of thought',
          )
        : roomStyle.text(
            'room.curtain_show_label',
            fallback: 'Show chain of thought',
          );
    return Semantics(
      button: true,
      toggled: showChainOfThought,
      label: label,
      child: Tooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.lightImpact();
            onToggle();
          },
          child: SizedBox(
            height: 18,
            width: double.infinity,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: showChainOfThought ? 1.0 : 0.0),
                duration: roomStyle.transitionDuration,
                curve: roomStyle.transitionCurve,
                builder: (context, t, _) {
                  final gradientColors = _lerpGradient(
                    roomStyle.curtainWarmColors,
                    roomStyle.curtainFocusColors,
                    t,
                  );
                  return Container(
                    height: 1.5,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: gradientColors.length >= 2
                            ? gradientColors
                            : <Color>[
                                Colors.transparent,
                                gradientColors.first,
                                Colors.transparent,
                              ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Optional editorial footer mark rendered at the bottom of the Room Mode
/// timeline when a local overlay supplies [RoomStyle.footerStrokes] or
/// [RoomStyle.ambientWhisper]. Renders nothing by default.
///
/// Features subtle, non-mechanical organic micro-motion when strokes are
/// supplied:
/// - Rests silently at zero background frame cost most of the time.
/// - Fires a brief asymmetric spring-damped micro-twitch (`~8°–11°`) on one
///   half of the vector mark when [activityPulseCount] increments,
///   [lastEntryId] advances, or the user gently taps the mark.
/// - Schedules an optional rare deterministic one-shot idle micro-perk every
///   16–28 seconds (cleanly cancelled on [dispose]).
/// - Strictly respects [MediaQuery.disableAnimationsOf] (zero motion and zero
///   timers when reduced motion is enabled).
final class RoomFooterMark extends StatefulWidget {
  const RoomFooterMark({
    super.key,
    required this.roomStyle,
    this.activityPulseCount = 0,
    this.lastEntryId,
    this.enableIdlePerk = true,
  });

  final RoomStyle roomStyle;

  /// Reactive activity pulse counter (e.g. total visible transcript entries).
  /// Incrementing triggers a brief asymmetric micro-twitch.
  final int activityPulseCount;

  /// Optional identifier of the latest timeline entry; advancing to a new
  /// non-empty ID triggers a brief asymmetric micro-twitch.
  final String? lastEntryId;

  /// Enables the rare deterministic 16–28s one-shot idle micro-perk when
  /// animations are permitted.
  final bool enableIdlePerk;

  @override
  State<RoomFooterMark> createState() => _RoomFooterMarkState();
}

final class _RoomFooterMarkState extends State<RoomFooterMark>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _kTwitchSpring = SpringDescription(
    mass: 1.0,
    stiffness: 460.0,
    damping: 20.0,
  );
  static const Tolerance _kTwitchTolerance = Tolerance(
    distance: 0.002,
    velocity: 0.01,
  );
  static const List<double> _kPeakVelocityTable = <double>[
    5.55,
    5.05,
    6.15,
    4.95,
    5.85,
  ];
  static const List<int> _kHalfPattern = <int>[-1, 1, 1, -1, 1, -1, -1];

  late final AnimationController _twitchController;
  Timer? _idleTimer;
  bool _disableAnimations = false;
  int _twitchSeq = 0;
  int _idleSeq = 0;
  int _activeHalf = -1; // -1 = left half, +1 = right half

  @visibleForTesting
  bool get hasPendingIdleTimerForTesting => _idleTimer?.isActive ?? false;

  @visibleForTesting
  bool get isTwitchAnimatingForTesting => _twitchController.isAnimating;

  @visibleForTesting
  double get leftAngleRadForTesting =>
      _activeHalf < 0 ? _twitchController.value : 0.0;

  @visibleForTesting
  double get rightAngleRadForTesting =>
      _activeHalf > 0 ? _twitchController.value : 0.0;

  @override
  void initState() {
    super.initState();
    _twitchController = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.disableAnimationsOf(context);
    if (disable != _disableAnimations) {
      _disableAnimations = disable;
      if (disable) {
        _cancelIdleTimer();
        _twitchController.stop();
        _twitchController.value = 0.0;
      }
    }
    _syncIdleSchedule();
  }

  @override
  void didUpdateWidget(covariant RoomFooterMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pulseChanged =
        widget.activityPulseCount != oldWidget.activityPulseCount &&
        widget.activityPulseCount > oldWidget.activityPulseCount;
    final entryChanged =
        widget.lastEntryId != null &&
        widget.lastEntryId!.isNotEmpty &&
        widget.lastEntryId != oldWidget.lastEntryId;

    if (pulseChanged || entryChanged) {
      _triggerMicroTwitch(scale: 1.0);
    }

    if (oldWidget.enableIdlePerk != widget.enableIdlePerk ||
        oldWidget.roomStyle.footerStrokes.isEmpty !=
            widget.roomStyle.footerStrokes.isEmpty) {
      _syncIdleSchedule();
    }
  }

  @override
  void dispose() {
    _cancelIdleTimer();
    _twitchController.dispose();
    super.dispose();
  }

  void _cancelIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  bool get _canRunIdlePerk =>
      !_disableAnimations &&
      widget.enableIdlePerk &&
      widget.roomStyle.footerStrokes.isNotEmpty;

  void _syncIdleSchedule() {
    if (!_canRunIdlePerk) {
      _cancelIdleTimer();
      return;
    }
    if (_idleTimer == null || !_idleTimer!.isActive) {
      _scheduleNextIdlePerk();
    }
  }

  void _scheduleNextIdlePerk() {
    _cancelIdleTimer();
    if (!_canRunIdlePerk) return;
    final delaySec = 16 + ((_idleSeq * 7 + 3) % 13);
    _idleSeq++;
    _idleTimer = Timer(Duration(seconds: delaySec), () {
      _idleTimer = null;
      if (!mounted || !_canRunIdlePerk) return;
      if (!_twitchController.isAnimating) {
        _triggerMicroTwitch(scale: 0.82, rescheduleIdle: false);
      }
      _scheduleNextIdlePerk();
    });
  }

  void _triggerMicroTwitch({
    required double scale,
    bool rescheduleIdle = true,
  }) {
    if (_disableAnimations || widget.roomStyle.footerStrokes.isEmpty) return;

    final seq = _twitchSeq++;
    final half = _kHalfPattern[seq % _kHalfPattern.length];
    final baseVelocity = _kPeakVelocityTable[seq % _kPeakVelocityTable.length];
    final signedVelocity = half * baseVelocity * scale;

    _activeHalf = half;
    _twitchController.stop();
    _twitchController.value = 0.0;
    final sim = SpringSimulation(
      _kTwitchSpring,
      0.0,
      0.0,
      signedVelocity,
      tolerance: _kTwitchTolerance,
    );
    unawaited(_twitchController.animateWith(sim));

    if (rescheduleIdle) {
      _scheduleNextIdlePerk();
    }
  }

  void _handleTapMark() {
    if (_disableAnimations || widget.roomStyle.footerStrokes.isEmpty) return;
    unawaited(HapticFeedback.selectionClick());
    _triggerMicroTwitch(scale: 1.0);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.roomStyle.hasFooterDecoration) {
      return const SizedBox.shrink();
    }
    final whisper = widget.roomStyle.ambientWhisper?.trim();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final animDuration = disableAnimations
        ? Duration.zero
        : widget.roomStyle.transitionDuration;

    return Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 20),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: disableAnimations ? 1.0 : 0.0, end: 1.0),
        duration: animDuration,
        curve: Curves.easeOutQuart,
        builder: (context, opacity, child) => Opacity(
          opacity: opacity,
          child: child,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.roomStyle.footerStrokes.isNotEmpty)
              GestureDetector(
                key: const ValueKey<String>('room-footer-mark-tap'),
                behavior: HitTestBehavior.opaque,
                onTap: _handleTapMark,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _twitchController,
                      builder: (context, _) {
                        final angle = disableAnimations
                            ? 0.0
                            : _twitchController.value.clamp(-0.24, 0.24);
                        final leftAngle = _activeHalf < 0 ? angle : 0.0;
                        final rightAngle = _activeHalf > 0 ? angle : 0.0;
                        return CustomPaint(
                          key: const ValueKey<String>('room-footer-strokes'),
                          size: const Size(46, 16),
                          painter: RoomFooterPainter(
                            widget.roomStyle.footerStrokes,
                            leftAngleRad: leftAngle,
                            rightAngleRad: rightAngle,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            if (whisper != null && whisper.isNotEmpty) ...[
              if (widget.roomStyle.footerStrokes.isNotEmpty)
                const SizedBox(height: 6),
              AnimatedSwitcher(
                duration: animDuration,
                switchInCurve: Curves.easeOutQuart,
                switchOutCurve: Curves.easeInCubic,
                child: KeyedSubtree(
                  key: ValueKey<String>('room-ambient-whisper-slot-$whisper'),
                  child: Text(
                    whisper,
                    key: const ValueKey<String>('room-ambient-whisper'),
                    textAlign: TextAlign.center,
                    style: PolyglotTypography.body(
                      widget.roomStyle.inkMuted,
                      size: 11.5,
                    ).copyWith(fontStyle: FontStyle.italic, height: 1.45),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Partitioned left/right stroke groups and base pivot coordinates used by
/// [RoomFooterPainter] for independent asymmetric micro-twitches.
typedef RoomFooterStrokePartition = ({
  List<RoomFooterStroke> leftStrokes,
  List<RoomFooterStroke> rightStrokes,
  Offset leftPivot,
  Offset rightPivot,
});

/// Custom painter drawing optional `46×16` Room Mode footer vector strokes,
/// supporting both crisp polylines (`smooth == false`) and smooth quadratic
/// Bezier mid-point splines (`smooth == true`), with optional independent
/// left/right base-pivoted micro-rotation angles.
final class RoomFooterPainter extends CustomPainter {
  const RoomFooterPainter(
    this.strokes, {
    this.leftAngleRad = 0.0,
    this.rightAngleRad = 0.0,
  });

  final List<RoomFooterStroke> strokes;
  final double leftAngleRad;
  final double rightAngleRad;

  /// Splits [strokes] naturally into left and right groups around the
  /// horizontal center of the strokes' bounding box and computes each group's
  /// base pivot point.
  static RoomFooterStrokePartition partitionStrokeGroups(
    List<RoomFooterStroke> strokes,
    Size size,
  ) {
    final valid = strokes.where((s) => s.points.length >= 2).toList();
    if (valid.isEmpty) {
      return (
        leftStrokes: const <RoomFooterStroke>[],
        rightStrokes: const <RoomFooterStroke>[],
        leftPivot: Offset(size.width * 0.25, size.height),
        rightPivot: Offset(size.width * 0.75, size.height),
      );
    }

    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    final means = <double>[];
    for (final stroke in valid) {
      var sumX = 0.0;
      for (final pt in stroke.points) {
        final cx = pt.dx.clamp(0.0, size.width);
        minX = math.min(minX, cx);
        maxX = math.max(maxX, cx);
        sumX += cx;
      }
      means.add(sumX / stroke.points.length);
    }

    final splitX = (maxX - minX) > 1e-3 ? (minX + maxX) * 0.5 : size.width * 0.5;
    final left = <RoomFooterStroke>[];
    final right = <RoomFooterStroke>[];

    for (var i = 0; i < valid.length; i++) {
      if (means[i] < splitX) {
        left.add(valid[i]);
      } else {
        right.add(valid[i]);
      }
    }

    // If all strokes landed on one side and there are >= 2 strokes, split by
    // index so left/right halves can still animate independently.
    if ((left.isEmpty || right.isEmpty) && valid.length >= 2) {
      left.clear();
      right.clear();
      for (var i = 0; i < valid.length; i++) {
        if (i.isEven) {
          left.add(valid[i]);
        } else {
          right.add(valid[i]);
        }
      }
    }

    Offset computePivot(List<RoomFooterStroke> group, Offset fallback) {
      if (group.isEmpty) return fallback;
      var sumX = 0.0;
      var count = 0;
      var maxY = 0.0;
      for (final stroke in group) {
        for (final pt in stroke.points) {
          sumX += pt.dx.clamp(0.0, size.width);
          maxY = math.max(maxY, pt.dy.clamp(0.0, size.height));
          count++;
        }
      }
      if (count == 0) return fallback;
      return Offset(sumX / count, maxY);
    }

    return (
      leftStrokes: left,
      rightStrokes: right,
      leftPivot: computePivot(left, Offset(size.width * 0.25, size.height)),
      rightPivot: computePivot(right, Offset(size.width * 0.75, size.height)),
    );
  }

  /// Builds the [Path] for a single [stroke] within [size].
  static Path buildStrokePath(RoomFooterStroke stroke, Size size) {
    final path = Path();
    if (stroke.points.length < 2) return path;
    final pts = stroke.points
        .map(
          (pt) => Offset(
            pt.dx.clamp(0.0, size.width),
            pt.dy.clamp(0.0, size.height),
          ),
        )
        .toList(growable: false);
    path.moveTo(pts.first.dx, pts.first.dy);
    if (stroke.smooth && pts.length >= 3) {
      for (var i = 1; i < pts.length - 1; i++) {
        final midX = (pts[i].dx + pts[i + 1].dx) * 0.5;
        final midY = (pts[i].dy + pts[i + 1].dy) * 0.5;
        path.quadraticBezierTo(pts[i].dx, pts[i].dy, midX, midY);
      }
      path.lineTo(pts.last.dx, pts.last.dy);
    } else {
      for (var i = 1; i < pts.length; i++) {
        path.lineTo(pts[i].dx, pts[i].dy);
      }
    }
    return path;
  }

  void _paintGroup(
    Canvas canvas,
    Size size,
    List<RoomFooterStroke> group, {
    required Offset pivot,
    required double angleRad,
  }) {
    if (group.isEmpty) return;
    final rotated = angleRad.abs() > 1e-4;
    if (rotated) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(angleRad);
      canvas.translate(-pivot.dx, -pivot.dy);
    }
    for (final stroke in group) {
      if (stroke.points.length < 2) continue;
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
      canvas.drawPath(buildStrokePath(stroke, size), paint);
    }
    if (rotated) {
      canvas.restore();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (leftAngleRad.abs() <= 1e-4 && rightAngleRad.abs() <= 1e-4) {
      _paintGroup(
        canvas,
        size,
        strokes,
        pivot: Offset.zero,
        angleRad: 0.0,
      );
      return;
    }
    final partition = partitionStrokeGroups(strokes, size);
    final singleGroupAngle = leftAngleRad + rightAngleRad;
    _paintGroup(
      canvas,
      size,
      partition.leftStrokes,
      pivot: partition.leftPivot,
      angleRad: partition.rightStrokes.isEmpty
          ? singleGroupAngle
          : leftAngleRad,
    );
    _paintGroup(
      canvas,
      size,
      partition.rightStrokes,
      pivot: partition.rightPivot,
      angleRad: partition.leftStrokes.isEmpty
          ? singleGroupAngle
          : rightAngleRad,
    );
  }

  @override
  bool shouldRepaint(covariant RoomFooterPainter oldDelegate) {
    if (oldDelegate.leftAngleRad != leftAngleRad ||
        oldDelegate.rightAngleRad != rightAngleRad) {
      return true;
    }
    if (oldDelegate.strokes.length != strokes.length) return true;
    for (var i = 0; i < strokes.length; i++) {
      if (oldDelegate.strokes[i] != strokes[i]) return true;
    }
    return false;
  }
}
