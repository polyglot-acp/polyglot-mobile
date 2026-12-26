import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'sky_islands_models.dart';

/// Callback fired when a single member is pulled/extracted out of a fused group.
typedef GroupMemberExtractHandler = void Function(
  String memberId,
  double horizontalDirection,
);

/// Ultra-slim 2D floating micro-capsule (or temporary fused group up to 6 cards)
/// suspended in free space above the live conversation stream.
///
/// - **Single card**: `36dp` slim title pill (responsive width `152..210dp`);
///   tap expands details with a real「引用」action; double-tap recalls cleanly
///   (disabled while expanded so inspecting details never misfires recall).
/// - **Fused group (`2..6` cards)**: keeps the `36dp` pill height with 1–2
///   subtle staggered card edges + `×N` badge. Supports **two-finger pinch-apart
///   split** (Unzip) in addition to inline tap-expand `拆出` / `散开` / `引用`.
final class FreeFloatingIslandCard extends StatefulWidget {
  const FreeFloatingIslandCard({
    super.key,
    required this.body,
    required this.surface,
    required this.isDark,
    required this.isPlayingVoice,
    this.isComposerDropArmed = false,
    required this.onToggleVoice,
    required this.onTapToggleExpand,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    this.onDragCancel,
    required this.onDoubleTap,
    this.onQuoteCards,
    this.onPromoteToFullEntry,
    this.onExtractMember,
    this.onScatterGroup,
  });

  final SkyIslandBody body;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final bool isPlayingVoice;
  final bool isComposerDropArmed;
  final VoidCallback? onToggleVoice;
  final VoidCallback onTapToggleExpand;
  final void Function(Offset globalPosition) onDragStart;
  final void Function(Offset delta) onDragUpdate;
  final void Function(Offset velocity) onDragEnd;
  final VoidCallback? onDragCancel;
  final VoidCallback onDoubleTap;
  final ValueChanged<List<WorkspaceCardItem>>? onQuoteCards;
  final ValueChanged<WorkspaceCardItem>? onPromoteToFullEntry;
  final GroupMemberExtractHandler? onExtractMember;
  final VoidCallback? onScatterGroup;

  /// Pure-strain tidal tensor stretching along [theta] by [sx] and compressing
  /// orthogonally by [sy] without rotating the text orientation.
  static Matrix4 buildTidalMatrix(double theta, double sx, double sy) {
    final c = math.cos(theta);
    final s = math.sin(theta);
    final m00 = sx * c * c + sy * s * s;
    final m01 = (sx - sy) * c * s;
    final m11 = sx * s * s + sy * c * c;
    return Matrix4.identity()
      ..setEntry(0, 0, m00)
      ..setEntry(0, 1, m01)
      ..setEntry(1, 0, m01)
      ..setEntry(1, 1, m11);
  }

  @override
  State<FreeFloatingIslandCard> createState() => _FreeFloatingIslandCardState();
}

final class _FreeFloatingIslandCardState extends State<FreeFloatingIslandCard> {
  static const double _kPinchSplitThreshold = 1.32;

  bool _dragActive = false;
  bool _pinchSplitFired = false;
  bool _wasExpandedGroup = false;

  @override
  void initState() {
    super.initState();
    _wasExpandedGroup = widget.body.isExpanded && widget.body.isGroup;
  }

  @override
  void didUpdateWidget(covariant FreeFloatingIslandCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final isExpandedGroupNow = widget.body.isExpanded && widget.body.isGroup;
    if (_wasExpandedGroup && !isExpandedGroupNow) {
      _dragActive = false;
      _pinchSplitFired = false;
    }
    _wasExpandedGroup = isExpandedGroupNow;
  }

  void _handleScaleStart(ScaleStartDetails details) {
    _pinchSplitFired = false;
    if (details.pointerCount == 1) {
      _dragActive = true;
      widget.onDragStart(details.focalPoint);
    } else {
      _dragActive = false;
    }
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    if (details.pointerCount >= 2) {
      if (_dragActive) {
        _dragActive = false;
        if (widget.onDragCancel != null) {
          widget.onDragCancel!();
        } else {
          widget.onDragEnd(Offset.zero);
        }
      }
      if (!_pinchSplitFired &&
          widget.body.isGroup &&
          details.scale >= _kPinchSplitThreshold) {
        _pinchSplitFired = true;
        widget.onScatterGroup?.call();
      }
      return;
    }

    if (!_pinchSplitFired) {
      if (!_dragActive) {
        _dragActive = true;
        widget.onDragStart(details.focalPoint);
      }
      widget.onDragUpdate(details.focalPointDelta);
    }
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    final wasDragging = _dragActive;
    final didSplit = _pinchSplitFired;
    _dragActive = false;
    _pinchSplitFired = false;
    if (wasDragging && !didSplit) {
      widget.onDragEnd(details.velocity.pixelsPerSecond);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = widget.body;
    final surface = widget.surface;
    final isDark = widget.isDark;
    final item = body.card;

    final tidal = body.tidalStrength.clamp(0.0, 1.4);
    final tidalVisual = tidal.clamp(0.0, 1.0);
    final preheat = body.fusionPreheat.clamp(0.0, 1.0);
    final blockFlash = (body.fusionBlockFlashSec / 0.38).clamp(0.0, 1.0);

    final radialStretch = 1.0 + 0.30 * tidal;
    final transverseSquash = (1.0 - 0.16 * tidal).clamp(0.70, 1.0);
    final preheatScaleFactor = preheat > 0.04
        ? (body.isDragging ? (1.0 - 0.06 * preheat) : (1.0 + 0.045 * preheat))
        : 1.0;
    final effectiveScale = (body.scale * preheatScaleFactor).clamp(0.08, 1.22);
    final opacity = (1.0 - 0.18 * math.max(0.0, tidal - 0.7)).clamp(0.55, 1.0);
    final isVoice = item.isVoice;
    final isExpanded = body.isExpanded;
    final isGroup = body.isGroup;
    final isExpandedGroup = isExpanded && isGroup;

    final itemAccent = accentForWorkspaceKind(
      item.kind,
      warmAccent: surface.accent,
      focusAccent: surface.accentSecondary,
      isDark: isDark,
    );

    final baseFill = Color.alphaBlend(
      surface.cardSurface.withValues(alpha: isExpanded ? 0.97 : 0.93),
      surface.paperBackground,
    );
    final baseBorder = isDark
        ? Colors.white.withValues(
            alpha: isExpanded ? 0.16 : (isGroup ? 0.15 : 0.11),
          )
        : surface.hairlineBorder.withValues(alpha: isExpanded ? 0.95 : 0.85);

    final Color borderColor;
    if (blockFlash > 0.05) {
      final warningTint = isDark
          ? const Color(0xFFE09F7D)
          : const Color(0xFFB4532A);
      borderColor = Color.lerp(
        baseBorder,
        warningTint,
        blockFlash,
      )!;
    } else if (preheat > 0.05) {
      borderColor = Color.lerp(
        baseBorder,
        surface.accent.withValues(alpha: 0.92),
        preheat,
      )!;
    } else if (tidalVisual > 0.03) {
      borderColor = Color.lerp(
        baseBorder,
        surface.accent.withValues(alpha: 0.85),
        tidalVisual,
      )!;
    } else if (widget.isComposerDropArmed) {
      borderColor = Color.lerp(
        baseBorder,
        surface.accent.withValues(
          alpha: SkyIslandTokens.floatingCardSuctionBorderAlpha,
        ),
        SkyIslandTokens.floatingCardSuctionBorderBlend,
      )!;
    } else if (body.isDragging) {
      borderColor = itemAccent.withValues(alpha: 0.55);
    } else {
      borderColor = baseBorder;
    }

    final cosA = math.cos(body.tidalAngle);
    final sinA = math.sin(body.tidalAngle);
    final rimEnd = Alignment(cosA, sinA);
    final rimStart = Alignment(-cosA, -sinA);

    final transform = FreeFloatingIslandCard.buildTidalMatrix(
      body.tidalAngle,
      radialStretch,
      transverseSquash,
    )..multiply(
      Matrix4.diagonal3Values(effectiveScale, effectiveScale, 1.0),
    );

    final targetWidth = isExpanded
        ? (isGroup
            ? SkyIslandBody.expandedGroupWidth
            : SkyIslandBody.expandedWidth)
        : body.compactWidth;

    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(
      1.0,
      1.6,
    );
    final mainCard = AnimatedContainer(
      duration: const Duration(milliseconds: 170),
      curve: Curves.easeOutCubic,
      width: targetWidth,
      constraints: BoxConstraints(
        minHeight: SkyIslandBody.compactHeight,
        maxHeight: isExpanded
            ? (isGroup ? 300.0 * textScale : 168.0 * textScale)
            : SkyIslandBody.compactHeight,
      ),
      decoration: BoxDecoration(
        color: baseFill,
        gradient: tidalVisual > 0.04
            ? LinearGradient(
                begin: rimStart,
                end: rimEnd,
                colors: <Color>[
                  baseFill,
                  baseFill,
                  Color.lerp(baseFill, surface.accent, 0.24 * tidalVisual)!,
                ],
                stops: const <double>[0.0, 0.62, 1.0],
              )
            : null,
        borderRadius: BorderRadius.circular(isExpanded ? 15 : 18),
        border: Border.all(
          color: borderColor,
          width: 0.95 + 0.45 * math.max(tidalVisual, preheat),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(
              alpha: isDark
                  ? (body.isDragging ? 0.56 : 0.40)
                  : (body.isDragging ? 0.22 : 0.14),
            ),
            blurRadius: body.isDragging ? 18 : 11,
            offset: Offset(0, body.isDragging ? 7 : 4),
          ),
          if (preheat > 0.06)
            BoxShadow(
              color: surface.accent.withValues(alpha: 0.30 * preheat),
              blurRadius: 12.0 * preheat,
              spreadRadius: 1.0 * preheat,
            ),
          if (tidalVisual > 0.06)
            BoxShadow(
              color: surface.accent.withValues(alpha: 0.28 * tidalVisual),
              blurRadius: 10.0 * tidalVisual,
              offset: Offset(cosA * 4.0, sinA * 4.0),
            ),
        ],
      ),
      padding: isExpanded
          ? const EdgeInsets.fromLTRB(12, 9, 11, 10)
          : const EdgeInsets.symmetric(horizontal: 10),
      child: isExpanded
          ? (isGroup
              ? _buildExpandedGroupContent(body, surface, isDark)
              : _buildExpandedSingleContent(item, itemAccent, surface, isVoice))
          : _buildCompactCapsule(body, item, itemAccent, surface, isVoice),
    );

    final stackBackBg = Color.alphaBlend(
      surface.slipSurface.withValues(alpha: 0.85),
      surface.paperBackground,
    );
    final Widget layeredVisual = (!isExpanded && isGroup)
        ? Stack(
            clipBehavior: Clip.none,
            children: [
              if (body.groupSize >= 3)
                Positioned(
                  left: 5.0,
                  right: -5.0,
                  top: 3.5,
                  bottom: -3.5,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: stackBackBg.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: surface.hairlineBorder.withValues(alpha: 0.55),
                        width: 0.8,
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 2.5,
                right: -2.5,
                top: 1.8,
                bottom: -1.8,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: stackBackBg.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: surface.accent.withValues(alpha: 0.24),
                      width: 0.85,
                    ),
                  ),
                ),
              ),
              mainCard,
            ],
          )
        : mainCard;

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final suctionTarget = widget.isComposerDropArmed ? 1.0 : 0.0;
    final transformedVisual = TweenAnimationBuilder<double>(
      tween: Tween<double>(end: suctionTarget),
      duration: disableAnimations
          ? Duration.zero
          : SkyIslandTokens.floatingCardSuctionDuration,
      curve: Curves.easeOutCubic,
      child: Opacity(opacity: opacity, child: layeredVisual),
      builder: (context, suction, child) {
        final suctionScale = lerpDouble(
          1.0,
          SkyIslandTokens.floatingCardSuctionScale,
          suction,
        )!;
        final leanTransform = Matrix4.copy(transform)
          ..multiply(Matrix4.diagonal3Values(suctionScale, suctionScale, 1.0));
        if (suction > 0.005) {
          leanTransform
            ..setEntry(
              3,
              2,
              SkyIslandTokens.floatingCardSuctionPerspective * suction,
            )
            ..rotateX(SkyIslandTokens.floatingCardSuctionPitchRad * suction);
        }
        return Transform.translate(
          offset: Offset(
            0.0,
            SkyIslandTokens.floatingCardSuctionOffsetY * suction,
          ),
          child: Transform.rotate(
            angle: body.tilt.clamp(-0.09, 0.09),
            child: Transform(
              alignment: Alignment.center,
              transform: leanTransform,
              child: child,
            ),
          ),
        );
      },
    );

    // When a fused group is expanded, scope drag/collapse strictly to its top
    // header bar so per-row swipes and buttons never fight outer recognizers.
    return isExpandedGroup
        ? transformedVisual
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTapToggleExpand,
            onScaleStart: _handleScaleStart,
            onScaleUpdate: _handleScaleUpdate,
            onScaleEnd: _handleScaleEnd,
            onDoubleTap: isExpanded ? null : widget.onDoubleTap,
            child: transformedVisual,
          );
  }

  Widget _buildCompactCapsule(
    SkyIslandBody body,
    WorkspaceCardItem item,
    Color itemAccent,
    PolyglotSurfaceTheme surface,
    bool isVoice,
  ) {
    return SizedBox(
      height: SkyIslandBody.compactHeight - 2,
      child: Row(
        children: [
          if (isVoice && !body.isGroup) ...[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onToggleVoice == null
                  ? null
                  : () {
                      unawaited(HapticFeedback.selectionClick());
                      widget.onToggleVoice!();
                    },
              child: Container(
                width: 21,
                height: 21,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: itemAccent.withValues(
                    alpha: widget.isPlayingVoice ? 0.28 : 0.16,
                  ),
                  border: Border.all(
                    color: itemAccent.withValues(alpha: 0.50),
                    width: 0.9,
                  ),
                ),
                child: Icon(
                  widget.isPlayingVoice
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 13,
                  color: itemAccent,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              item.voiceDurationLabel ?? '0:00',
              style: PolyglotTypography.mono(
                itemAccent.withValues(alpha: 0.92),
                size: 10.2,
              ),
            ),
            const SizedBox(width: 6),
          ] else ...[
            Container(
              width: 19,
              height: 19,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: (body.isGroup ? surface.accent : itemAccent).withValues(
                  alpha: 0.14,
                ),
              ),
              child: Icon(
                body.isGroup
                    ? Icons.layers_rounded
                    : iconForWorkspaceKind(item.kind),
                size: 11.5,
                color: body.isGroup ? surface.accent : itemAccent,
              ),
            ),
            const SizedBox(width: 7),
          ],
          Expanded(
            child: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.body(
                surface.inkPrimary,
                size: 12.0,
                weight: FontWeight.w500,
              ),
            ),
          ),
          if (body.isGroup) ...[
            const SizedBox(width: 6),
            Container(
              key: ValueKey<String>('group-badge-${body.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: surface.accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: surface.accent.withValues(alpha: 0.44),
                  width: 0.85,
                ),
              ),
              child: Text(
                '×${body.groupSize}',
                style: PolyglotTypography.mono(
                  surface.accent,
                  size: 10.0,
                  weight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExpandedSingleContent(
    WorkspaceCardItem item,
    Color itemAccent,
    PolyglotSurfaceTheme surface,
    bool isVoice,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              iconForWorkspaceKind(item.kind),
              size: 12.5,
              color: itemAccent,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.heading(
                  surface.inkPrimary,
                  size: 12.4,
                ),
              ),
            ),
            if (item.isBlockExcerpt && widget.onPromoteToFullEntry != null) ...[
              const SizedBox(width: 4),
              GestureDetector(
                key: ValueKey<String>('capsule-promote-full-${item.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  final full = item.toFullEntryCard();
                  if (full != null) {
                    widget.onPromoteToFullEntry!(full);
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6.5,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: surface.slipSurface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: surface.hairlineBorder,
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    '取整条',
                    style: PolyglotTypography.mono(
                      surface.inkSecondary,
                      size: 9.6,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            if (widget.onQuoteCards != null) ...[
              const SizedBox(width: 6),
              GestureDetector(
                key: ValueKey<String>('capsule-quote-${item.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onQuoteCards!(<WorkspaceCardItem>[item]),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: surface.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: surface.accent.withValues(alpha: 0.42),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    '引用',
                    style: PolyglotTypography.mono(
                      surface.accent,
                      size: 9.8,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            Icon(
              Icons.unfold_less_rounded,
              size: 14,
              color: surface.inkMuted,
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (isVoice && widget.onToggleVoice != null) ...[
          Row(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onToggleVoice,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3.5,
                  ),
                  decoration: BoxDecoration(
                    color: itemAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: itemAccent.withValues(alpha: 0.42),
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        widget.isPlayingVoice
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 13,
                        color: itemAccent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        item.voiceDurationLabel ?? '0:00',
                        style: PolyglotTypography.mono(itemAccent, size: 10.0),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.sessionTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(
                    surface.inkMuted,
                    size: 10.0,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
        ],
        Flexible(
          child: Text(
            item.fullText,
            maxLines: isVoice ? 3 : 4,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.body(
              surface.inkSecondary,
              size: 11.6,
            ).copyWith(height: 1.42),
          ),
        ),
      ],
    );
  }

  /// Zero-nested-scroll inline group member sheet (capped strictly at 6 items).
  Widget _buildExpandedGroupContent(
    SkyIslandBody body,
    PolyglotSurfaceTheme surface,
    bool isDark,
  ) {
    return Column(
      key: ValueKey<String>('group-expanded-${body.id}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTapToggleExpand,
          onScaleStart: _handleScaleStart,
          onScaleUpdate: _handleScaleUpdate,
          onScaleEnd: _handleScaleEnd,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Icon(
                  Icons.layers_rounded,
                  size: 13.0,
                  color: surface.accent,
                ),
                const SizedBox(width: 6),
                Text(
                  '临时组合 · ${body.groupSize}/${SkyIslandBody.maxGroupSize}',
                  style: PolyglotTypography.mono(
                    surface.inkPrimary,
                    size: 11.0,
                    weight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                if (widget.onQuoteCards != null) ...[
                  GestureDetector(
                    key: ValueKey<String>('group-quote-${body.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => widget.onQuoteCards!(
                      List<WorkspaceCardItem>.of(body.members),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color: surface.slipSurface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: surface.hairlineBorder,
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        '引用',
                        style: PolyglotTypography.mono(
                          surface.inkSecondary,
                          size: 10.0,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                GestureDetector(
                  key: ValueKey<String>('group-scatter-${body.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onScatterGroup?.call(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: surface.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: surface.accent.withValues(alpha: 0.38),
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      '散开',
                      style: PolyglotTypography.mono(
                        surface.accent,
                        size: 10.0,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.unfold_less_rounded,
                  size: 14,
                  color: surface.inkMuted,
                ),
              ],
            ),
          ),
        ),
        Divider(
          height: 1,
          thickness: 0.7,
          color: surface.hairlineBorder.withValues(alpha: 0.7),
        ),
        const SizedBox(height: 4),
        for (final member in body.members)
          _GroupMemberRow(
            key: ValueKey<String>('group-row-${member.id}'),
            member: member,
            surface: surface,
            isDark: isDark,
            onExtract: (dir) => widget.onExtractMember?.call(member.id, dir),
          ),
      ],
    );
  }
}

final class _GroupMemberRow extends StatefulWidget {
  const _GroupMemberRow({
    super.key,
    required this.member,
    required this.surface,
    required this.isDark,
    required this.onExtract,
  });

  final WorkspaceCardItem member;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final ValueChanged<double> onExtract;

  @override
  State<_GroupMemberRow> createState() => _GroupMemberRowState();
}

final class _GroupMemberRowState extends State<_GroupMemberRow> {
  double _dragDx = 0.0;
  bool _extracted = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.member;
    final surface = widget.surface;
    final accent = accentForWorkspaceKind(
      m.kind,
      warmAccent: surface.accent,
      focusAccent: surface.accentSecondary,
      isDark: widget.isDark,
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (_) {
        _dragDx = 0.0;
        _extracted = false;
      },
      onHorizontalDragUpdate: (details) {
        if (_extracted) return;
        setState(() {
          _dragDx = (_dragDx + details.delta.dx).clamp(-46.0, 46.0);
        });
        if (_dragDx.abs() >= 28.0) {
          _extracted = true;
          widget.onExtract(_dragDx >= 0.0 ? 1.0 : -1.0);
        }
      },
      onHorizontalDragEnd: (_) {
        if (!_extracted && mounted) {
          setState(() => _dragDx = 0.0);
        }
      },
      onHorizontalDragCancel: () {
        if (mounted) setState(() => _dragDx = 0.0);
      },
      child: Transform.translate(
        offset: Offset(_dragDx * 0.45, 0.0),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4.5),
          child: Row(
            children: [
              Container(
                width: 17,
                height: 17,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent.withValues(alpha: 0.14),
                ),
                child: Icon(
                  iconForWorkspaceKind(m.kind),
                  size: 10.5,
                  color: accent,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  m.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.body(
                    surface.inkPrimary,
                    size: 11.4,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                key: ValueKey<String>('group-extract-${m.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onExtract(0.0),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9.0,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color: surface.slipSurface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: surface.hairlineBorder,
                      width: 0.75,
                    ),
                  ),
                  child: Text(
                    '拆出',
                    style: PolyglotTypography.mono(
                      surface.inkSecondary,
                      size: 9.8,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
