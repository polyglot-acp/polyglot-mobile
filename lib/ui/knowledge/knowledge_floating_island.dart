import 'dart:collection';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/floating_island.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'knowledge_card_sheet.dart';
import 'knowledge_folder_sheet.dart';

/// Immutable layout state for a single torn-off 2D Floating Knowledge Island.
@immutable
final class FloatingKnowledgeCardState {
  const FloatingKnowledgeCardState({
    required this.cardId,
    required this.position,
    required this.zOrder,
    this.expanded = false,
  });

  final String cardId;
  final Offset position;
  final int zOrder;
  final bool expanded;

  FloatingKnowledgeCardState copyWith({
    Offset? position,
    int? zOrder,
    bool? expanded,
  }) => FloatingKnowledgeCardState(
    cardId: cardId,
    position: position ?? this.position,
    zOrder: zOrder ?? this.zOrder,
    expanded: expanded ?? this.expanded,
  );
}

/// Manages draggable 2D Floating Knowledge Islands layered above a screen so
/// users can read distilled Knowledge Cards side-by-side without leaving chat
/// (`ADR 0016 Stage 2`). Zero background tickers.
final class KnowledgeFloatingIslandController extends ChangeNotifier {
  static const int maxFloatingCards = 3;

  final List<FloatingKnowledgeCardState> _cards =
      <FloatingKnowledgeCardState>[];
  int _zCounter = 0;
  bool _disposed = false;

  UnmodifiableListView<FloatingKnowledgeCardState> get cards =>
      UnmodifiableListView<FloatingKnowledgeCardState>(_cards);

  bool get isEmpty => _cards.isEmpty;
  bool get isNotEmpty => _cards.isNotEmpty;

  void floatCard(KnowledgeCard card, {Offset? initialPosition}) {
    if (_disposed) return;
    final idx = _cards.indexWhere((c) => c.cardId == card.id);
    if (idx >= 0) {
      _cards[idx] = _cards[idx].copyWith(
        zOrder: ++_zCounter,
        position: initialPosition ?? _cards[idx].position,
      );
      notifyListeners();
      return;
    }
    if (_cards.length >= maxFloatingCards) {
      _cards.removeAt(0);
    }
    final stagger = _cards.length * 18.0;
    final pos = initialPosition ?? Offset(18.0 + stagger, 136.0 + stagger);
    _cards.add(
      FloatingKnowledgeCardState(
        cardId: card.id,
        position: pos,
        zOrder: ++_zCounter,
      ),
    );
    notifyListeners();
  }

  void moveCard(String cardId, Offset nextPosition) {
    if (_disposed) return;
    final idx = _cards.indexWhere((c) => c.cardId == cardId);
    if (idx < 0) return;
    _cards[idx] = _cards[idx].copyWith(
      position: nextPosition,
      zOrder: ++_zCounter,
    );
    notifyListeners();
  }

  void toggleExpanded(String cardId) {
    if (_disposed) return;
    final idx = _cards.indexWhere((c) => c.cardId == cardId);
    if (idx < 0) return;
    _cards[idx] = _cards[idx].copyWith(
      expanded: !_cards[idx].expanded,
      zOrder: ++_zCounter,
    );
    notifyListeners();
  }

  void bringToFront(String cardId) {
    if (_disposed) return;
    final idx = _cards.indexWhere((c) => c.cardId == cardId);
    if (idx < 0) return;
    _cards[idx] = _cards[idx].copyWith(zOrder: ++_zCounter);
    notifyListeners();
  }

  void dismissCard(String cardId) {
    if (_disposed) return;
    final before = _cards.length;
    _cards.removeWhere((c) => c.cardId == cardId);
    if (_cards.length != before) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Renders torn-off [KnowledgeCard]s as draggable 2D Floating Knowledge
/// Islands clamped safely within `360x792dp` viewport & keyboard bounds.
///
/// Uses direct `Offset` updates via [KnowledgeFloatingIslandController] with
/// **0 active tickers at rest**.
final class KnowledgeFloatingIslandOverlay extends StatelessWidget {
  const KnowledgeFloatingIslandOverlay({
    super.key,
    required this.controller,
    required this.knowledgeService,
    required this.surface,
    required this.stageSize,
    required this.topClearance,
    required this.bottomClearance,
    this.callerFolderId,
    this.sessionTitleResolver,
    this.onInspectCard,
    this.onJumpToAnchor,
  });

  final KnowledgeFloatingIslandController controller;
  final MobileKnowledgeService knowledgeService;
  final PolyglotSurfaceTheme surface;
  final Size stageSize;
  final double topClearance;
  final double bottomClearance;
  final String? callerFolderId;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final ValueChanged<KnowledgeCard>? onInspectCard;
  final ValueChanged<SourceAnchor>? onJumpToAnchor;

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[controller, knowledgeService]),
      builder: (context, _) {
        if (controller.isEmpty) {
          return const SizedBox.shrink();
        }
        final ordered = List<FloatingKnowledgeCardState>.of(controller.cards)
          ..sort((a, b) => a.zOrder.compareTo(b.zOrder));
        final resolvedWidth = math
            .min(264.0, math.max(210.0, stageSize.width - 24.0))
            .toDouble();
        final minY = math.max(12.0, topClearance);
        final bottomReserve = math.max(bottomClearance, keyboardInset) + 12.0;

        return Stack(
          key: const ValueKey<String>('knowledge-floating-island-overlay'),
          clipBehavior: Clip.none,
          children: [
            for (final item in ordered)
              _buildFloatingItem(
                context,
                item: item,
                cardWidth: resolvedWidth,
                minY: minY,
                bottomReserve: bottomReserve,
              ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingItem(
    BuildContext context, {
    required FloatingKnowledgeCardState item,
    required double cardWidth,
    required double minY,
    required double bottomReserve,
  }) {
    final graph = knowledgeService.readCardWithGraph(
      item.cardId,
      includeEdges: false,
      callerFolderId: callerFolderId,
    );
    if (graph == null) {
      return const SizedBox.shrink();
    }
    final card = graph.card;
    final estimatedHeight = item.expanded ? 228.0 : 144.0;
    final maxX = math.max(12.0, stageSize.width - cardWidth - 12.0);
    final maxY = math.max(minY, stageSize.height - bottomReserve - estimatedHeight);
    final clampedPos = Offset(
      item.position.dx.clamp(12.0, maxX).toDouble(),
      item.position.dy.clamp(minY, maxY).toDouble(),
    );

    return Positioned(
      key: ValueKey<String>('kb-floating-island-${card.id}'),
      left: clampedPos.dx,
      top: clampedPos.dy,
      width: cardWidth,
      child: _KnowledgeFloatingIslandCard(
        card: card,
        expanded: item.expanded,
        knowledgeService: knowledgeService,
        surface: surface,
        sessionTitleResolver: sessionTitleResolver,
        onTap: () => controller.bringToFront(card.id),
        onPanUpdate: (delta) {
          final next = Offset(
            (clampedPos.dx + delta.dx).clamp(12.0, maxX).toDouble(),
            (clampedPos.dy + delta.dy).clamp(minY, maxY).toDouble(),
          );
          controller.moveCard(card.id, next);
        },
        onToggleExpanded: () => controller.toggleExpanded(card.id),
        onInspect: onInspectCard == null ? null : () => onInspectCard!(card),
        onJumpToAnchor: onJumpToAnchor,
        onDismiss: () => controller.dismissCard(card.id),
      ),
    );
  }
}

final class _KnowledgeFloatingIslandCard extends StatelessWidget {
  const _KnowledgeFloatingIslandCard({
    required this.card,
    required this.expanded,
    required this.knowledgeService,
    required this.surface,
    required this.onTap,
    required this.onPanUpdate,
    required this.onToggleExpanded,
    required this.onDismiss,
    this.sessionTitleResolver,
    this.onInspect,
    this.onJumpToAnchor,
  });

  final KnowledgeCard card;
  final bool expanded;
  final MobileKnowledgeService knowledgeService;
  final PolyglotSurfaceTheme surface;
  final VoidCallback onTap;
  final ValueChanged<Offset> onPanUpdate;
  final VoidCallback onToggleExpanded;
  final VoidCallback onDismiss;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final VoidCallback? onInspect;
  final ValueChanged<SourceAnchor>? onJumpToAnchor;

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final accent = card.isMoc ? palette.studioAccent : palette.roomAccent;
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? knowledgeService.getFolder(card.folderId!)
        : null;
    final isIsolated = folder?.policy.scope == FolderScope.isolated;
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;

    return GestureDetector(
      key: ValueKey<String>('kb-floating-drag-${card.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onPanUpdate: (details) => onPanUpdate(details.delta),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: expanded ? 228.0 : 144.0,
        ),
        child: FloatingIsland(
          duration: Duration.zero,
          borderRadius: BorderRadius.circular(15),
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          elevation: 10,
          backgroundColor: surface.cardSurface.withValues(alpha: 0.96),
          borderColor: accent.withValues(alpha: 0.52),
          accentSpineColors: <Color>[accent],
          accentSpineWidth: 3.0,
          child: SingleChildScrollView(
            physics: expanded
                ? const ClampingScrollPhysics()
                : const NeverScrollableScrollPhysics(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.drag_indicator_rounded,
                      size: 13,
                      color: surface.inkMuted,
                    ),
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5.5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        labelForKnowledgeCardKind(card.kind),
                        style: SkyIslandTokens.monoStyle(
                          accent,
                          size: 9.2,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (isIsolated) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.lock_outline_rounded,
                        key: ValueKey<String>('kb-floating-isolated-${card.id}'),
                        size: 11.5,
                        color: palette.dangerAccent,
                      ),
                    ],
                    const Spacer(),
                    _MiniIconTap(
                      tapKey: ValueKey<String>('kb-floating-toggle-${card.id}'),
                      icon: expanded
                          ? Icons.unfold_less_rounded
                          : Icons.unfold_more_rounded,
                      color: surface.inkSecondary,
                      onTap: onToggleExpanded,
                    ),
                    if (onInspect != null)
                      _MiniIconTap(
                        tapKey: ValueKey<String>('kb-floating-inspect-${card.id}'),
                        icon: Icons.open_in_full_rounded,
                        color: surface.inkSecondary,
                        onTap: onInspect!,
                      ),
                    _MiniIconTap(
                      tapKey: ValueKey<String>('kb-floating-close-${card.id}'),
                      icon: Icons.close_rounded,
                      color: surface.inkMuted,
                      onTap: onDismiss,
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  card.title,
                  maxLines: expanded ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    surface.inkPrimary,
                    size: 12.2,
                    weight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  card.summary,
                  maxLines: expanded ? null : 2,
                  overflow: expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: PolyglotTypography.body(
                    surface.inkSecondary,
                    size: 11.2,
                  ),
                ),
                if (expanded &&
                    (card.entities.isNotEmpty || card.topicTags.isNotEmpty)) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final entity in card.entities.take(3))
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: surface.slipSurface,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: surface.hairlineBorder,
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            entity,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SkyIslandTokens.monoStyle(
                              surface.inkPrimary,
                              size: 9.8,
                            ),
                          ),
                        ),
                      for (final tagId in card.topicTags.take(2))
                        Text(
                          '#${displayKnowledgeTagName(knowledgeService, tagId)}',
                          style: SkyIslandTokens.monoStyle(accent, size: 9.8),
                        ),
                    ],
                  ),
                ],
                if (firstAnchor != null && onJumpToAnchor != null) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: InkWell(
                      key: ValueKey<String>('kb-floating-jump-${card.id}'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => onJumpToAnchor!(firstAnchor),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.44),
                            width: 0.7,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.north_east_rounded,
                              size: 11,
                              color: accent,
                            ),
                            const SizedBox(width: 4),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 196),
                              child: Text(
                                formatSourceAnchorLabel(
                                  firstAnchor,
                                  sessionTitleResolver: sessionTitleResolver,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SkyIslandTokens.monoStyle(
                                  accent,
                                  size: 9.8,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _MiniIconTap extends StatelessWidget {
  const _MiniIconTap({
    required this.tapKey,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final Key tapKey;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: tapKey,
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(icon, size: 14.5, color: color),
      ),
    );
  }
}
