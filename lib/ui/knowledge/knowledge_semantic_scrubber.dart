import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';

/// Semantic classification for a landmark tick on [KnowledgeSemanticScrubber].
///
/// - [knowledgeCard]: Gold tick anchored to a crystallized Knowledge Card
///   `SourceAnchor` (`listCardsForSession`).
/// - [toolOrBranch]: Blue tick marking a tool call / activity / side branch.
/// - [userTurn]: White/neutral tick marking a user turn.
enum SemanticScrubberLandmarkKind {
  knowledgeCard,
  toolOrBranch,
  userTurn,
}

/// Immutable timeline landmark rendered on the right-edge Semantic Scrubber.
@immutable
final class SemanticScrubberLandmark {
  const SemanticScrubberLandmark({
    required this.fraction,
    required this.kind,
    required this.label,
    this.entryId,
    this.cardId,
  });

  /// Normalized vertical reading position in `[0.0, 1.0]` (`0.0` = oldest/top,
  /// `1.0` = newest/bottom).
  final double fraction;
  final SemanticScrubberLandmarkKind kind;
  final String label;
  final String? entryId;
  final String? cardId;
}

/// Invisible right-edge touch/scroll-activated Semantic Scrubber for
/// `ChatScreen` (`ADR 0016 Stage 2` & `ADR 0014`).
///
/// - Completely invisible at rest (`opacity == 0.0`, **strictly 0 active
///   tickers**).
/// - Reveals smoothly on timeline scroll or right-edge touch/drag, rendering
///   gold (Knowledge Card `SourceAnchor`), blue (tool/branch), and white
///   (user turn) landmark ticks.
/// - Dragging scrubs the timeline directly and displays a compact landmark
///   callout; fades out cleanly when idle.
final class KnowledgeSemanticScrubber extends StatefulWidget {
  const KnowledgeSemanticScrubber({
    super.key,
    required this.scrollController,
    required this.landmarks,
    required this.surface,
    required this.isDark,
    required this.onScrubToFraction,
    this.onSelectLandmark,
    this.idleFadeDelay = const Duration(milliseconds: 1100),
  });

  final ScrollController scrollController;
  final List<SemanticScrubberLandmark> landmarks;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final ValueChanged<double> onScrubToFraction;
  final ValueChanged<SemanticScrubberLandmark>? onSelectLandmark;
  final Duration idleFadeDelay;

  @override
  State<KnowledgeSemanticScrubber> createState() =>
      KnowledgeSemanticScrubberState();
}

@visibleForTesting
final class KnowledgeSemanticScrubberState
    extends State<KnowledgeSemanticScrubber>
    with SingleTickerProviderStateMixin {
  static const double _kLandmarkSnapRadius = 0.08;

  late final AnimationController _fadeController;
  final ValueNotifier<double> _activeFractionNotifier = ValueNotifier<double>(
    1.0,
  );
  Timer? _idleTimer;
  double? _lastObservedScrollOffset;
  bool _isDragging = false;
  SemanticScrubberLandmark? _highlightedLandmark;

  @visibleForTesting
  bool get isTickerActiveForTesting => _fadeController.isAnimating;

  @visibleForTesting
  double get visibilityForTesting => _fadeController.value;

  @visibleForTesting
  double get activeFractionForTesting => _activeFractionNotifier.value;

  @visibleForTesting
  bool get hasPendingIdleTimerForTesting => _idleTimer?.isActive ?? false;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      value: 0.0,
      duration: const Duration(milliseconds: 160),
      reverseDuration: const Duration(milliseconds: 220),
    );
    widget.scrollController.addListener(_onScrollChanged);
  }

  @override
  void didUpdateWidget(covariant KnowledgeSemanticScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollController, widget.scrollController)) {
      oldWidget.scrollController.removeListener(_onScrollChanged);
      _lastObservedScrollOffset = null;
      widget.scrollController.addListener(_onScrollChanged);
    }
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _idleTimer = null;
    widget.scrollController.removeListener(_onScrollChanged);
    _activeFractionNotifier.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  void _onScrollChanged() {
    if (!mounted || !widget.scrollController.hasClients) return;
    final pos = widget.scrollController.position;
    final offset = pos.pixels;
    final baseline = _lastObservedScrollOffset ?? 0.0;
    _lastObservedScrollOffset = offset;
    if ((offset - baseline).abs() < 1.5) return;
    final maxExtent = pos.maxScrollExtent;
    // ChatScreen ListView has reverse: true -> offset 0 is bottom (1.0),
    // maxScrollExtent is top (0.0).
    final readingFraction = maxExtent <= 0.0
        ? 1.0
        : (1.0 - (offset / maxExtent)).clamp(0.0, 1.0).toDouble();
    if (!_isDragging) {
      _activeFractionNotifier.value = readingFraction;
      _reveal(scheduleAutoHide: true);
    }
  }

  void _reveal({required bool scheduleAutoHide}) {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (MediaQuery.disableAnimationsOf(context)) {
      _fadeController.value = 1.0;
    } else if (_fadeController.value < 1.0 &&
        _fadeController.status != AnimationStatus.forward) {
      unawaited(_fadeController.forward());
    }
    if (scheduleAutoHide) {
      _scheduleIdleHide();
    }
  }

  void _scheduleIdleHide() {
    _idleTimer?.cancel();
    _idleTimer = Timer(widget.idleFadeDelay, () {
      _idleTimer = null;
      if (!mounted || _isDragging) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _fadeController.value = 0.0;
      } else {
        unawaited(_fadeController.reverse());
      }
      if (_highlightedLandmark != null) {
        setState(() => _highlightedLandmark = null);
      }
    });
  }

  SemanticScrubberLandmark? _findNearestLandmark(double fraction) {
    if (widget.landmarks.isEmpty) return null;
    SemanticScrubberLandmark? best;
    var bestDist = double.infinity;
    for (final item in widget.landmarks) {
      final dist = (item.fraction - fraction).abs();
      if (dist < bestDist) {
        bestDist = dist;
        best = item;
      }
    }
    return bestDist <= _kLandmarkSnapRadius ? best : null;
  }

  void _handleTapAtLocalY(double localY, double railHeight) {
    if (railHeight <= 1.0) return;
    final fraction = (localY / railHeight).clamp(0.0, 1.0).toDouble();
    final nearest = _findNearestLandmark(fraction);
    _activeFractionNotifier.value = fraction;
    _reveal(scheduleAutoHide: true);
    widget.onScrubToFraction(fraction);
    if (nearest != null) {
      unawaited(HapticFeedback.selectionClick());
      widget.onSelectLandmark?.call(nearest);
    }
  }

  void _handleScrubAtLocalY(double localY, double railHeight) {
    if (railHeight <= 1.0) return;
    final fraction = (localY / railHeight).clamp(0.0, 1.0).toDouble();
    final nearest = _findNearestLandmark(fraction);
    final changedLandmark =
        nearest != null &&
        (nearest.entryId != _highlightedLandmark?.entryId ||
            nearest.cardId != _highlightedLandmark?.cardId ||
            nearest.kind != _highlightedLandmark?.kind);
    if (changedLandmark) {
      unawaited(HapticFeedback.selectionClick());
    }
    _activeFractionNotifier.value = fraction;
    setState(() {
      _isDragging = true;
      _highlightedLandmark = nearest;
    });
    _reveal(scheduleAutoHide: false);
    widget.onScrubToFraction(fraction);
  }

  void _handleScrubEnd({required bool commitSelection}) {
    final selected = commitSelection ? _highlightedLandmark : null;
    if (_isDragging) {
      setState(() => _isDragging = false);
    }
    if (selected != null) {
      widget.onSelectLandmark?.call(selected);
    }
    _scheduleIdleHide();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.landmarks.isEmpty) {
      return const SizedBox.shrink();
    }
    final palette = SkyIslandPalette.of(context);
    final goldColor = widget.isDark
        ? const Color(0xFFF0C674)
        : const Color(0xFFB87D38);
    final blueColor = widget.isDark
        ? const Color(0xFF78B2FF)
        : const Color(0xFF2F63B8);
    final whiteColor = widget.isDark
        ? const Color(0xFFE4DFD7)
        : const Color(0xFF3E3934);

    return LayoutBuilder(
      builder: (context, constraints) {
        final railHeight = constraints.maxHeight;
        if (railHeight < 48.0) {
          return const SizedBox.shrink();
        }
        final calloutTop = (_activeFractionNotifier.value * (railHeight - 28.0))
            .clamp(0.0, railHeight - 28.0)
            .toDouble();

        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isDragging && _highlightedLandmark != null)
              SizedBox(
                width: 176.0,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      right: 4.0,
                      top: calloutTop,
                      child: _ScrubberCalloutPill(
                        landmark: _highlightedLandmark!,
                        surface: widget.surface,
                        accent: _colorForKind(
                          _highlightedLandmark!.kind,
                          goldColor: goldColor,
                          blueColor: blueColor,
                          whiteColor: whiteColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            GestureDetector(
              key: const ValueKey<String>(
                'knowledge-semantic-scrubber-hit-zone',
              ),
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) =>
                  _handleTapAtLocalY(details.localPosition.dy, railHeight),
              onVerticalDragStart: (details) =>
                  _handleScrubAtLocalY(details.localPosition.dy, railHeight),
              onVerticalDragUpdate: (details) =>
                  _handleScrubAtLocalY(details.localPosition.dy, railHeight),
              onVerticalDragEnd: (_) => _handleScrubEnd(commitSelection: true),
              onVerticalDragCancel: () =>
                  _handleScrubEnd(commitSelection: false),
              child: SizedBox(
                width: 26.0,
                height: railHeight,
                child: AnimatedBuilder(
                  animation: Listenable.merge(<Listenable>[
                    _fadeController,
                    _activeFractionNotifier,
                  ]),
                  builder: (context, _) {
                    final opacity = _fadeController.value.clamp(0.0, 1.0);
                    if (opacity <= 0.004 && !_isDragging) {
                      return const SizedBox.shrink();
                    }
                    return Opacity(
                      key: const ValueKey<String>(
                        'knowledge-semantic-scrubber-rail',
                      ),
                      opacity: _isDragging ? 1.0 : opacity,
                      child: CustomPaint(
                        painter: _SemanticScrubberPainter(
                          landmarks: widget.landmarks,
                          activeFraction: _activeFractionNotifier.value,
                          isDragging: _isDragging,
                          trackColor: palette.hairline,
                          goldColor: goldColor,
                          blueColor: blueColor,
                          whiteColor: whiteColor,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  static Color _colorForKind(
    SemanticScrubberLandmarkKind kind, {
    required Color goldColor,
    required Color blueColor,
    required Color whiteColor,
  }) => switch (kind) {
    SemanticScrubberLandmarkKind.knowledgeCard => goldColor,
    SemanticScrubberLandmarkKind.toolOrBranch => blueColor,
    SemanticScrubberLandmarkKind.userTurn => whiteColor,
  };
}

final class _ScrubberCalloutPill extends StatelessWidget {
  const _ScrubberCalloutPill({
    required this.landmark,
    required this.surface,
    required this.accent,
  });

  final SemanticScrubberLandmark landmark;
  final PolyglotSurfaceTheme surface;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final kindTag = switch (landmark.kind) {
      SemanticScrubberLandmarkKind.knowledgeCard => 'KB',
      SemanticScrubberLandmarkKind.toolOrBranch => 'STEP',
      SemanticScrubberLandmarkKind.userTurn => 'YOU',
    };
    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 168.0),
        child: Container(
          key: const ValueKey<String>('knowledge-semantic-scrubber-callout'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: surface.cardSurface.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: accent.withValues(alpha: 0.65),
              width: 0.85,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                kindTag,
                style: SkyIslandTokens.monoStyle(
                  accent,
                  size: 8.8,
                  weight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  landmark.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    surface.inkPrimary,
                    size: 10.6,
                    weight: FontWeight.w600,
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

final class _SemanticScrubberPainter extends CustomPainter {
  const _SemanticScrubberPainter({
    required this.landmarks,
    required this.activeFraction,
    required this.isDragging,
    required this.trackColor,
    required this.goldColor,
    required this.blueColor,
    required this.whiteColor,
  });

  final List<SemanticScrubberLandmark> landmarks;
  final double activeFraction;
  final bool isDragging;
  final Color trackColor;
  final Color goldColor;
  final Color blueColor;
  final Color whiteColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final railX = size.width - 7.0;
    const padY = 8.0;
    final usableH = (size.height - padY * 2.0).clamp(1.0, double.infinity);

    final trackPaint = Paint()
      ..color = trackColor.withValues(alpha: isDragging ? 0.55 : 0.30)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(railX, padY),
      Offset(railX, size.height - padY),
      trackPaint,
    );

    for (final landmark in landmarks) {
      final y = padY + landmark.fraction.clamp(0.0, 1.0) * usableH;
      final (color, tickWidth, tickHeight) = switch (landmark.kind) {
        SemanticScrubberLandmarkKind.knowledgeCard => (goldColor, 11.0, 3.2),
        SemanticScrubberLandmarkKind.toolOrBranch => (blueColor, 7.5, 2.5),
        SemanticScrubberLandmarkKind.userTurn => (
          whiteColor.withValues(alpha: 0.78),
          5.5,
          2.0,
        ),
      };
      final paint = Paint()..color = color;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(railX - tickWidth * 0.25, y),
          width: tickWidth,
          height: tickHeight,
        ),
        const Radius.circular(2.0),
      );
      canvas.drawRRect(rect, paint);
    }

    // Active position thumb indicator.
    final thumbY = padY + activeFraction.clamp(0.0, 1.0) * usableH;
    final thumbPaint = Paint()
      ..color = isDragging ? goldColor : whiteColor.withValues(alpha: 0.85);
    canvas.drawCircle(
      Offset(railX, thumbY),
      isDragging ? 4.2 : 2.8,
      thumbPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _SemanticScrubberPainter oldDelegate) =>
      oldDelegate.activeFraction != activeFraction ||
      oldDelegate.isDragging != isDragging ||
      !identical(oldDelegate.landmarks, landmarks) ||
      oldDelegate.goldColor != goldColor ||
      oldDelegate.blueColor != blueColor ||
      oldDelegate.whiteColor != whiteColor;
}
