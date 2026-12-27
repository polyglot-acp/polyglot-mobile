import 'dart:async';

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/singularity_workspace_controller.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../workspace/peelable_message_wrapper.dart';
import 'home_session_models.dart';

/// Elevated floating island rendered ONLY for Alive sessions (`Running`,
/// `Needs Approval`, or `Pinned`) on the unified Sky Islands Home.
final class HomeAliveSessionIsland extends StatelessWidget {
  const HomeAliveSessionIsland({
    super.key,
    required this.item,
    required this.surface,
    required this.isRoomMode,
    required this.canManage,
    required this.onTap,
    this.onLongPress,
    this.onSemanticLongPress,
    this.canTriggerTap,
  });

  final HomeSessionItem item;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final bool canManage;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSemanticLongPress;
  final bool Function()? canTriggerTap;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final colors = context.colors;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final accent = item.needsApproval
        ? palette.roomAccent
        : item.isError
        ? colors.statusDanger
        : item.isActive
        ? colors.statusOk
        : (isRoomMode ? palette.roomAccent : palette.studioAccent);

    final statusLabel = item.needsApproval
        ? 'NEEDS APPROVAL'
        : item.isActive
        ? 'RUNNING'
        : 'PINNED';

    final timeText = formatHomeRelativeTime(item.updatedAt);
    final metaParts = <String>[
      shortHomeNodeLabel(item.node),
      if (item.knowledgeFolderName != null) item.knowledgeFolderName!,
      if (item.workspaceLabel != null) item.workspaceLabel!,
      if (!isRoomMode && item.modelLabel != null) item.modelLabel!,
      for (final tag in item.knowledgeTagLabels.take(2)) '#$tag',
      if (timeText.isNotEmpty) timeText,
    ];
    final digest = item.digestSummary?.trim();
    final excerpt = (digest != null && digest.isNotEmpty)
        ? digest
        : item.excerpt?.trim();

    return Semantics(
      key: ValueKey<String>(
        'home-session-row-${item.node.nodeId}-${item.session.id}',
      ),
      excludeSemantics: true,
      button: true,
      label: '${item.title}, $statusLabel, ${metaParts.join(', ')}',
      onTap: onTap,
      onLongPress: onSemanticLongPress ?? (canManage ? onLongPress : null),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(SkyIslandTokens.radiusHero),
          onTap: () {
            if (canTriggerTap != null && !canTriggerTap!()) return;
            onTap();
          },
          onLongPress: canManage ? onLongPress : null,
          child: SkyIslandSurface(
            key: ValueKey<String>(
              'home-alive-island-${item.node.nodeId}-${item.session.id}',
            ),
            altitude: item.needsApproval
                ? SkyIslandAltitude.ephemeralFocus
                : SkyIslandAltitude.anchoredChrome,
            radius: SkyIslandTokens.radiusHero,
            baseColor: palette.surfaceBase,
            accentColor: accent,
            rimStrength: item.needsApproval
                ? SkyIslandTokens.rimStrengthActive
                : SkyIslandTokens.rimStrengthResting,
            rimWidth: item.needsApproval
                ? SkyIslandTokens.rimWidthActive
                : SkyIslandTokens.rimWidthDefault,
            skylightTint: item.needsApproval
                ? SkyIslandTokens.skylightTintActive
                : SkyIslandTokens.skylightTintHero,
            glowStrength: item.needsApproval
                ? SkyIslandTokens.glowStrengthSubtle
                : SkyIslandTokens.glowStrengthOff,
            opacity: SkyIslandTokens.surfaceOpacityResting,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    if (item.isActive || item.needsApproval) ...[
                      StatusDot(
                        color: accent,
                        size: 6.5,
                        pulsing: item.isActive && !disableAnimations,
                        glow: true,
                      ),
                      const SizedBox(width: 6),
                    ] else if (item.isPinned) ...[
                      Icon(
                        Icons.push_pin_rounded,
                        size: 12.0,
                        color: accent,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Text(
                      statusLabel,
                      style: SkyIslandTokens.monoStyle(
                        accent,
                        size: SkyIslandTokens.textMicro,
                        weight: FontWeight.w700,
                        letterSpacing: SkyIslandTokens.letterSpacingKicker,
                      ),
                    ),
                    const Spacer(),
                    if (item.isKnowledgePinned) ...[
                      Icon(
                        Icons.push_pin_rounded,
                        key: ValueKey<String>(
                          'home-row-knowledge-pin-${item.session.id}',
                        ),
                        size: 12.0,
                        color: accent,
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (timeText.isNotEmpty)
                      Text(
                        timeText,
                        style: SkyIslandTokens.monoStyle(
                          surface.inkMuted,
                          size: SkyIslandTokens.textCaption,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.heading(
                    surface.inkPrimary,
                    size: 15.5,
                  ).copyWith(height: 1.24, fontWeight: FontWeight.w600),
                ),
                if (excerpt != null && excerpt.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    excerpt,
                    key: (digest != null && digest.isNotEmpty)
                        ? ValueKey<String>(
                            'home-row-digest-${item.session.id}',
                          )
                        : null,
                    maxLines: (digest != null && digest.isNotEmpty) ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      surface.inkSecondary,
                      size: 12.8,
                    ).copyWith(height: 1.38),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  metaParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    surface.inkMuted,
                    size: SkyIslandTokens.textCaption,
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

/// Editorial temporal section header (`TODAY`, `YESTERDAY`, `THIS WEEK`,
/// `THIS MONTH`, `EARLIER`).
final class HomeTemporalChapterHeader extends StatelessWidget {
  const HomeTemporalChapterHeader({
    super.key,
    required this.bucket,
    required this.surface,
  });

  final HomeTemporalBucket bucket;
  final PolyglotSurfaceTheme surface;

  @override
  Widget build(BuildContext context) {
    final label = labelForHomeTemporalBucket(bucket);
    return Padding(
      key: ValueKey<String>('home-temporal-header-${bucket.name}'),
      padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
      child: Row(
        children: [
          Text(
            label,
            style: SkyIslandTokens.monoStyle(
              surface.inkMuted,
              size: SkyIslandTokens.textMicro,
              weight: FontWeight.w600,
              letterSpacing: SkyIslandTokens.letterSpacingArmed,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Container(
              height: 0.5,
              color: surface.hairlineBorder.withValues(alpha: 0.42),
            ),
          ),
        ],
      ),
    );
  }
}

/// Unobstructed open-canvas editorial row for regular history sessions.
///
/// Zero heavy borders, zero chip walls — just calm typography, tiny subtle
/// node/project metadata, and an ultra-faint bottom hairline.
final class HomeEditorialSessionRow extends StatelessWidget {
  const HomeEditorialSessionRow({
    super.key,
    required this.item,
    required this.surface,
    required this.isRoomMode,
    required this.canManage,
    required this.showDivider,
    required this.onTap,
    this.onLongPress,
    this.onSemanticLongPress,
    this.canTriggerTap,
  });

  final HomeSessionItem item;
  final PolyglotSurfaceTheme surface;
  final bool isRoomMode;
  final bool canManage;
  final bool showDivider;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSemanticLongPress;
  final bool Function()? canTriggerTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final palette = SkyIslandPalette.of(context);
    final accent = isRoomMode ? palette.roomAccent : palette.studioAccent;
    final timeText = formatHomeRelativeTime(item.updatedAt);
    final digest = item.digestSummary?.trim();
    final excerpt = (digest != null && digest.isNotEmpty)
        ? digest
        : item.excerpt?.trim();
    final subtleTags = <String>[
      shortHomeNodeLabel(item.node),
      if (item.knowledgeFolderName != null) item.knowledgeFolderName!,
      if (item.workspaceLabel != null) item.workspaceLabel!,
      if (!isRoomMode && item.branchLabel != null) item.branchLabel!,
      for (final tag in item.knowledgeTagLabels.take(2)) '#$tag',
    ];

    final semanticLabel = item.isError
        ? '${item.title}, Error'
        : '${item.title}, ${subtleTags.join(', ')}';

    return Semantics(
      key: ValueKey<String>(
        'home-session-row-${item.node.nodeId}-${item.session.id}',
      ),
      excludeSemantics: true,
      button: true,
      label: semanticLabel,
      onTap: onTap,
      onLongPress: onSemanticLongPress ?? (canManage ? onLongPress : null),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            if (canTriggerTap != null && !canTriggerTap!()) return;
            onTap();
          },
          onLongPress: canManage ? onLongPress : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 11),
            decoration: showDivider
                ? BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: surface.hairlineBorder.withValues(alpha: 0.36),
                        width: 0.5,
                      ),
                    ),
                  )
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    if (item.isError) ...[
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: StatusDot(color: colors.statusDanger, size: 5.5),
                      ),
                    ],
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(
                          surface.inkPrimary,
                          size: 14.5,
                        ).copyWith(fontWeight: FontWeight.w500, height: 1.28),
                      ),
                    ),
                    if (item.isKnowledgePinned) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.push_pin_rounded,
                        key: ValueKey<String>(
                          'home-row-knowledge-pin-${item.session.id}',
                        ),
                        size: 11.5,
                        color: accent,
                      ),
                    ],
                    if (item.isError) ...[
                      const SizedBox(width: 8),
                      Text(
                        'Error',
                        style: SkyIslandTokens.monoStyle(
                          colors.statusDanger,
                          size: SkyIslandTokens.textMicro,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (timeText.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Text(
                        timeText,
                        style: SkyIslandTokens.monoStyle(
                          surface.inkMuted,
                          size: SkyIslandTokens.textCaption,
                        ),
                      ),
                    ],
                  ],
                ),
                if (excerpt != null && excerpt.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    excerpt,
                    key: (digest != null && digest.isNotEmpty)
                        ? ValueKey<String>(
                            'home-row-digest-${item.session.id}',
                          )
                        : null,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      surface.inkSecondary.withValues(alpha: 0.86),
                      size: 12.4,
                    ).copyWith(height: 1.32),
                  ),
                ],
                const SizedBox(height: 3),
                Text(
                  subtleTags.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SkyIslandTokens.monoStyle(
                    surface.inkMuted.withValues(alpha: 0.82),
                    size: SkyIslandTokens.textMicro,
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

/// Zero-conflict horizontal peel wrapper turning any Home session row (Alive
/// Island or Editorial Row) into a **Floating Session Reference Card**, unified
/// 1:1 with Chat's [PeelableMessageWrapper].
///
/// Gesture ergonomics:
/// - **Direct horizontal peel (zero hold wait)**: passive axis-locked pointer
///   [Listener] guarding Android `24dp` edge-back swipes. Vertical slop
///   (`|dy| > 14dp`) yields cleanly to 120Hz `ListView` scrolling; horizontal
///   slop (`|dx| > 18dp` with `|dx| > 1.3 * |dy|`) locks horizontal follow and
///   crossing `52dp` triggers Zero-Lift continuous handoff into
///   `SkyIslandsStageController` (Home Black Hole or Omnibar).
/// - **Stationary long-press (`>= 380ms` with `< 12px` drift)**: invokes
///   [onStationaryLongPress] (Pin / Rename / Delete sheet) without fighting
///   horizontal peel.
/// - **Tap**: passes cleanly to open `ChatScreen` (suppressed when horizontal
///   peel or stationary long-press fires).
final class HomePeelableSessionWrapper extends StatefulWidget {
  const HomePeelableSessionWrapper({
    super.key,
    required this.cardItem,
    required this.surface,
    required this.isFloating,
    required this.isInBlackHole,
    required this.onPeelStart,
    required this.onTapDetached,
    required this.childBuilder,
    this.onStationaryLongPress,
  });

  final WorkspaceCardItem cardItem;
  final PolyglotSurfaceTheme surface;
  final bool isFloating;
  final bool isInBlackHole;
  final PeelMessageStartCallback onPeelStart;
  final VoidCallback onTapDetached;
  final VoidCallback? onStationaryLongPress;
  final Widget Function(BuildContext context, bool Function() canTriggerTap)
      childBuilder;

  @override
  State<HomePeelableSessionWrapper> createState() =>
      _HomePeelableSessionWrapperState();
}

enum _HomePeelAxis { undecided, horizontal, rejected }

final class _HomePeelableSessionWrapperState
    extends State<HomePeelableSessionWrapper> {
  static const double _kPeelThresholdPx = 52.0;
  static const double _kHorizontalSlopPx = 18.0;
  static const double _kHorizontalDominanceRatio = 1.3;
  static const double _kVerticalRejectSlopPx = 14.0;
  static const double _kDiagonalVerticalAbortPx = 32.0;
  static const Duration _kLongPressDuration = Duration(milliseconds: 380);
  static const double _kLongPressMaxDriftPx = 12.0;

  int? _activePointerId;
  Offset? _downGlobalPos;
  Offset _lastGlobalPos = Offset.zero;
  double _rawDragX = 0.0;
  _HomePeelAxis _axis = _HomePeelAxis.undecided;
  Timer? _longPressTimer;
  bool _longPressFired = false;
  bool _peeledInGesture = false;
  bool _suppressingTap = false;

  bool get _isDetached => widget.isFloating || widget.isInBlackHole;

  bool _canTriggerTap() =>
      _axis != _HomePeelAxis.horizontal &&
      !_peeledInGesture &&
      !_longPressFired &&
      !_suppressingTap;

  @override
  void didUpdateWidget(covariant HomePeelableSessionWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasDetached = oldWidget.isFloating || oldWidget.isInBlackHole;
    if (wasDetached != _isDetached) {
      _suppressingTap = false;
      _resetGesture(notify: false);
    }
  }

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  void _cancelLongPressTimer() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
  }

  void _resetGesture({bool notify = true}) {
    _cancelLongPressTimer();
    final hadVisualPull = _rawDragX != 0.0;
    _activePointerId = null;
    _downGlobalPos = null;
    _rawDragX = 0.0;
    _axis = _HomePeelAxis.undecided;
    _longPressFired = false;
    _peeledInGesture = false;
    if (notify && hadVisualPull && mounted) {
      setState(() {});
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointerId != null) {
      // Multi-touch aborts any pending horizontal peel or stationary long-press.
      _cancelLongPressTimer();
      _axis = _HomePeelAxis.rejected;
      if (_rawDragX != 0.0 && mounted) {
        setState(() => _rawDragX = 0.0);
      }
      return;
    }

    final viewport = MediaQuery.sizeOf(context);
    if (SkyIslandTokens.isInHorizontalEdgeExclusion(event.position, viewport)) {
      return;
    }

    _activePointerId = event.pointer;
    _downGlobalPos = event.position;
    _lastGlobalPos = event.position;
    _rawDragX = 0.0;
    _longPressFired = false;
    _peeledInGesture = false;
    _suppressingTap = false;
    _axis = _isDetached ? _HomePeelAxis.rejected : _HomePeelAxis.undecided;

    if (widget.onStationaryLongPress != null) {
      _longPressTimer = Timer(_kLongPressDuration, () {
        _longPressTimer = null;
        if (!mounted || _activePointerId != event.pointer) return;
        _longPressFired = true;
        _axis = _HomePeelAxis.rejected;
        _suppressingTap = true;
        unawaited(HapticFeedback.selectionClick());
        widget.onStationaryLongPress?.call();
      });
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId || _peeledInGesture) return;
    final start = _downGlobalPos;
    if (start == null) return;
    _lastGlobalPos = event.position;

    final total = event.position - start;
    if (_longPressTimer != null && total.distance >= _kLongPressMaxDriftPx) {
      _cancelLongPressTimer();
    }

    if (_isDetached || _axis == _HomePeelAxis.rejected) return;

    final absDx = total.dx.abs();
    final absDy = total.dy.abs();

    if (_axis == _HomePeelAxis.undecided) {
      // Vertical ListView scroll wins cleanly.
      if (absDy > _kVerticalRejectSlopPx && absDy > absDx * 0.85) {
        _axis = _HomePeelAxis.rejected;
        return;
      }
      if (absDx > _kHorizontalSlopPx &&
          absDx > absDy * _kHorizontalDominanceRatio) {
        _cancelLongPressTimer();
        _axis = _HomePeelAxis.horizontal;
        _rawDragX = total.dx;
      } else {
        return;
      }
    } else {
      // Abort peel cleanly if a curved drag turns vertical.
      if (absDy > _kDiagonalVerticalAbortPx && absDy > absDx * 0.9) {
        _axis = _HomePeelAxis.rejected;
        if (_rawDragX != 0.0 && mounted) {
          setState(() => _rawDragX = 0.0);
        }
        return;
      }
      _rawDragX += event.delta.dx;
    }

    if (_rawDragX.abs() >= _kPeelThresholdPx) {
      _peeledInGesture = true;
      _suppressingTap = true;
      final pointerId = event.pointer;
      setState(() => _rawDragX = 0.0);
      widget.onPeelStart(widget.cardItem, event.position, pointerId);
      return;
    }
    setState(() {});
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    final shouldSuppressTap =
        _axis == _HomePeelAxis.horizontal ||
        _peeledInGesture ||
        _longPressFired;
    if (shouldSuppressTap) {
      _suppressingTap = true;
      scheduleMicrotask(() => _suppressingTap = false);
    }
    _resetGesture();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _suppressingTap = false;
    _resetGesture();
  }

  @override
  Widget build(BuildContext context) {
    final surface = widget.surface;
    final detached = _isDetached;
    final card = widget.cardItem;

    final sign = _rawDragX >= 0 ? 1.0 : -1.0;
    final clampedDragX = detached ? 0.0 : _rawDragX.clamp(-64.0, 64.0);
    final peelT = (clampedDragX.abs() / _kPeelThresholdPx).clamp(0.0, 1.0);
    final peelTransform = peelT <= 0.001
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(clampedDragX, -peelT * 2.5, 0.0, 1.0)
            ..rotateZ(sign * peelT * 0.020)
            ..scaleByDouble(
              1.0 + peelT * 0.012,
              1.0 + peelT * 0.012,
              1.0,
              1.0,
            ));

    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        if (!detached)
          const CustomSemanticsAction(label: 'Peel session reference'): () {
            final box = context.findRenderObject() as RenderBox?;
            final center = box != null && box.hasSize
                ? box.localToGlobal(box.size.center(Offset.zero))
                : _lastGlobalPos;
            widget.onPeelStart(card, center, -1);
          },
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Transform(
              alignment: Alignment.center,
              transform: peelTransform,
              child: widget.childBuilder(context, _canTriggerTap),
            ),
            if (detached)
              Positioned(
                left: -6.0,
                top: 4.0,
                bottom: 4.0,
                width: 2.0,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: ValueKey<String>('home-peeled-bar-${card.id}'),
                    decoration: BoxDecoration(
                      color: surface.accent.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                ),
              ),
            if (detached)
              Positioned(
                top: -2.0,
                right: 0.0,
                child: GestureDetector(
                  key: ValueKey<String>('home-peeled-badge-${card.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTapDetached,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6.0,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: surface.cardSurface.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(999.0),
                      border: Border.all(
                        color: surface.accent.withValues(alpha: 0.48),
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 4.5,
                          height: 4.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: surface.accent.withValues(alpha: 0.90),
                          ),
                        ),
                        const SizedBox(width: 4.0),
                        Text(
                          widget.isInBlackHole ? '黑洞' : '悬浮',
                          style: SkyIslandTokens.monoStyle(
                            surface.accent,
                            size: 9.2,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (!detached && peelT > 0.14)
              Positioned(
                top: 6.0,
                right: sign > 0 ? null : 10.0,
                left: sign > 0 ? 10.0 : null,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8.0,
                      vertical: 3.0,
                    ),
                    decoration: BoxDecoration(
                      color: surface.cardSurface.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(999.0),
                      border: Border.all(
                        color: surface.accent.withValues(
                          alpha: 0.45 + 0.45 * peelT,
                        ),
                        width: 0.85,
                      ),
                    ),
                    child: Text(
                      peelT > 0.78 ? '松手成胶囊' : '扯离空间',
                      style: SkyIslandTokens.monoStyle(
                        surface.accent,
                        size: 9.8,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
