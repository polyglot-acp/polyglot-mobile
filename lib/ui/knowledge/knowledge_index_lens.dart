import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import '../widgets/liquid_spring_physics.dart';
import 'knowledge_card_sheet.dart';
import 'knowledge_folder_sheet.dart';

/// Opens the searchable Bottom Index Lens (`ADR 0016 Stage 2`) wired to
/// [MobileKnowledgeServiceKb.searchCards].
///
/// Supports:
/// - Live FTS/tag/entity search with `All` / `Atomic` / `Auto-MOC` filters
/// - Visual `FolderScope.isolated` boundary banner & badges (zero bleed)
/// - Tapping any card to inspect full graph & anchors ([showKnowledgeCardSheet])
/// - **Horizontal tear-off gesture** to detach a card straight into a draggable
///   2D Floating Knowledge Island without leaving chat
Future<void> showKnowledgeIndexLensSheet(
  BuildContext context, {
  required MobileKnowledgeService knowledgeService,
  String? callerFolderId,
  String? Function(String nodeId, String sessionId)? sessionTitleResolver,
  ValueChanged<SourceAnchor>? onJumpToAnchor,
  ValueChanged<KnowledgeCard>? onTearOffToFloatingIsland,
}) {
  return showAerospaceSheet<void>(
    context: context,
    maxHeightFactor: 0.88,
    builder: (sheetCtx) => KnowledgeIndexLensBody(
      knowledgeService: knowledgeService,
      callerFolderId: callerFolderId,
      sessionTitleResolver: sessionTitleResolver,
      onJumpToAnchor: (anchor) {
        Navigator.of(sheetCtx).pop();
        onJumpToAnchor?.call(anchor);
      },
      onTearOffToFloatingIsland: onTearOffToFloatingIsland == null
          ? null
          : (card) {
              Navigator.of(sheetCtx).pop();
              onTearOffToFloatingIsland(card);
            },
      onInspectCard: (card) {
        Navigator.of(sheetCtx).pop();
        if (!context.mounted) return;
        unawaited(
          showKnowledgeCardSheet(
            context,
            knowledgeService: knowledgeService,
            cardId: card.id,
            callerFolderId: callerFolderId,
            sessionTitleResolver: sessionTitleResolver,
            onJumpToAnchor: onJumpToAnchor,
            onTearOffToFloatingIsland: onTearOffToFloatingIsland,
          ),
        );
      },
    ),
  );
}

/// Body widget for the searchable local KB Bottom Index Lens.
final class KnowledgeIndexLensBody extends StatefulWidget {
  const KnowledgeIndexLensBody({
    super.key,
    required this.knowledgeService,
    this.callerFolderId,
    this.sessionTitleResolver,
    this.onInspectCard,
    this.onJumpToAnchor,
    this.onTearOffToFloatingIsland,
  });

  final MobileKnowledgeService knowledgeService;
  final String? callerFolderId;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final ValueChanged<KnowledgeCard>? onInspectCard;
  final ValueChanged<SourceAnchor>? onJumpToAnchor;
  final ValueChanged<KnowledgeCard>? onTearOffToFloatingIsland;

  @override
  State<KnowledgeIndexLensBody> createState() => _KnowledgeIndexLensBodyState();
}

final class _KnowledgeIndexLensBodyState extends State<KnowledgeIndexLensBody> {
  final TextEditingController _queryController = TextEditingController();
  KnowledgeCardKind? _selectedKind;
  String _query = '';

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final callerFolder =
            (widget.callerFolderId != null &&
                widget.callerFolderId!.trim().isNotEmpty)
            ? widget.knowledgeService.getFolder(widget.callerFolderId!.trim())
            : null;
        final isCallerIsolated =
            callerFolder?.policy.scope == FolderScope.isolated;
        final cards = widget.knowledgeService.searchCards(
          _query,
          kind: _selectedKind,
          callerFolderId: widget.callerFolderId,
          limit: 32,
        );

        return SafeArea(
          top: false,
          child: Padding(
            key: const ValueKey<String>('knowledge-index-lens'),
            padding: EdgeInsets.fromLTRB(16, 10, 16, 14 + bottomInset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AerospaceSheetHandle(),
                Row(
                  children: [
                    Icon(
                      Icons.auto_stories_outlined,
                      size: 17,
                      color: palette.roomAccent,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'Knowledge Index Lens',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.displayTitle(c.textPrimary),
                      ),
                    ),
                    Text(
                      '${cards.length}',
                      key: const ValueKey<String>('kb-lens-result-count'),
                      style: SkyIslandTokens.monoStyle(
                        c.textMuted,
                        size: 11.2,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                if (isCallerIsolated && callerFolder != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: const ValueKey<String>('kb-lens-isolated-banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: palette.dangerAccent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: palette.dangerAccent.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 13.5,
                          color: palette.dangerAccent,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Isolated Vault · ${callerFolder.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              c.textPrimary,
                              size: 11.4,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey<String>('kb-lens-search-input'),
                  controller: _queryController,
                  textInputAction: TextInputAction.search,
                  style: PolyglotTypography.body(c.textPrimary, size: 13.0),
                  decoration: InputDecoration(
                    hintText: 'Search cards, symbols, or #tags…',
                    hintStyle: PolyglotTypography.body(c.textMuted, size: 12.2),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 17,
                      color: c.textMuted,
                    ),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            key: const ValueKey<String>('kb-lens-search-clear'),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: c.textMuted,
                            ),
                            onPressed: () {
                              _queryController.clear();
                              setState(() => _query = '');
                            },
                          ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    filled: true,
                    fillColor: c.bgSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(11),
                      borderSide: BorderSide(color: c.borderSubtle),
                    ),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      AerospacePillOption(
                        key: const ValueKey<String>('kb-lens-filter-all'),
                        label: 'All',
                        selected: _selectedKind == null,
                        onTap: () => setState(() => _selectedKind = null),
                      ),
                      const SizedBox(width: 6),
                      AerospacePillOption(
                        key: const ValueKey<String>('kb-lens-filter-atomic'),
                        label: 'Atomic',
                        selected: _selectedKind == KnowledgeCardKind.atomic,
                        onTap: () => setState(
                          () => _selectedKind = KnowledgeCardKind.atomic,
                        ),
                      ),
                      const SizedBox(width: 6),
                      AerospacePillOption(
                        key: const ValueKey<String>('kb-lens-filter-moc'),
                        label: 'Auto-MOC',
                        selected: _selectedKind == KnowledgeCardKind.moc,
                        onTap: () => setState(
                          () => _selectedKind = KnowledgeCardKind.moc,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onTearOffToFloatingIsland != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Tap to inspect · Swipe horizontally to tear off a Floating Island',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(c.textMuted, size: 10.6),
                  ),
                ],
                const SizedBox(height: 8),
                Flexible(
                  child: cards.isEmpty
                      ? Container(
                          key: const ValueKey<String>('kb-lens-empty-state'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 20,
                          ),
                          decoration: BoxDecoration(
                            color: c.bgSubtle,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: c.borderSubtle),
                          ),
                          child: Text(
                            _query.trim().isEmpty
                                ? 'No Knowledge Cards in scope yet. Peel messages into the Black Hole and tap Crystallize → KB.'
                                : 'No Knowledge Cards match "${_query.trim()}".',
                            textAlign: TextAlign.center,
                            style: PolyglotTypography.body(
                              c.textMuted,
                              size: 12.2,
                            ),
                          ),
                        )
                      : ListView.separated(
                          key: const ValueKey<String>('kb-lens-results-list'),
                          shrinkWrap: true,
                          itemCount: cards.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final card = cards[index];
                            return _KnowledgeTearOffCardRow(
                              key: ValueKey<String>('kb-lens-card-${card.id}'),
                              card: card,
                              knowledgeService: widget.knowledgeService,
                              sessionTitleResolver: widget.sessionTitleResolver,
                              onInspect: widget.onInspectCard == null
                                  ? null
                                  : () => widget.onInspectCard!(card),
                              onJumpToAnchor: widget.onJumpToAnchor,
                              onTearOff: widget.onTearOffToFloatingIsland == null
                                  ? null
                                  : () => widget.onTearOffToFloatingIsland!(
                                      card,
                                    ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Interactive KB card row supporting tap-to-inspect and a Sky Islands
/// horizontal tear-off gesture (`RELEASE TO FLOAT`) with spring rebound and
/// **0 active tickers at rest**.
final class _KnowledgeTearOffCardRow extends StatefulWidget {
  const _KnowledgeTearOffCardRow({
    super.key,
    required this.card,
    required this.knowledgeService,
    this.sessionTitleResolver,
    this.onInspect,
    this.onJumpToAnchor,
    this.onTearOff,
  });

  final KnowledgeCard card;
  final MobileKnowledgeService knowledgeService;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final VoidCallback? onInspect;
  final ValueChanged<SourceAnchor>? onJumpToAnchor;
  final VoidCallback? onTearOff;

  @override
  State<_KnowledgeTearOffCardRow> createState() =>
      _KnowledgeTearOffCardRowState();
}

final class _KnowledgeTearOffCardRowState extends State<_KnowledgeTearOffCardRow>
    with SingleTickerProviderStateMixin {
  static const double _kTearThresholdPx = 56.0;

  late final AnimationController _reboundController;
  double _dragDx = 0.0;
  double _reboundStartDx = 0.0;
  int _reboundSeq = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _reboundController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onReboundTick);
  }

  @override
  void dispose() {
    _reboundController
      ..removeListener(_onReboundTick)
      ..dispose();
    super.dispose();
  }

  void _onReboundTick() {
    if (!mounted) return;
    setState(() {
      _dragDx = _reboundStartDx * _reboundController.value.clamp(0.0, 1.2);
    });
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (widget.onTearOff == null) return;
    _reboundSeq++;
    if (_reboundController.isAnimating) {
      _reboundController.stop();
    }
    _armed = false;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (widget.onTearOff == null) return;
    final nextDx = (_dragDx + details.delta.dx).clamp(-120.0, 120.0).toDouble();
    final nextArmed = nextDx.abs() >= _kTearThresholdPx;
    if (nextArmed != _armed) {
      _armed = nextArmed;
      unawaited(
        nextArmed
            ? HapticFeedback.mediumImpact()
            : HapticFeedback.selectionClick(),
      );
    }
    setState(() => _dragDx = nextDx);
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (widget.onTearOff == null) return;
    if (_armed) {
      _armed = false;
      _dragDx = 0.0;
      widget.onTearOff!();
      return;
    }
    _startRebound();
  }

  void _onHorizontalDragCancel() {
    _armed = false;
    _startRebound();
  }

  void _startRebound() {
    if (_dragDx.abs() < 0.5 || MediaQuery.disableAnimationsOf(context)) {
      if (_dragDx != 0.0) {
        setState(() => _dragDx = 0.0);
      }
      return;
    }
    _reboundStartDx = _dragDx;
    final seq = ++_reboundSeq;
    _reboundController.stop();
    _reboundController.value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: -2.0,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _reboundController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _reboundSeq) return;
        _reboundController.value = 0.0;
        if (_dragDx != 0.0) {
          setState(() => _dragDx = 0.0);
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
    final card = widget.card;
    final accent = card.isMoc ? palette.studioAccent : palette.roomAccent;
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? widget.knowledgeService.getFolder(card.folderId!)
        : null;
    final isIsolated = folder?.policy.scope == FolderScope.isolated;
    final firstAnchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final visualDx =
        _dragDx.sign *
        LiquidSpringPhysics.rubberBand(
          _dragDx.abs(),
          maxPull: 68.0,
          resistance: 58.0,
        );
    final tilt = (visualDx / 320.0).clamp(-0.08, 0.08);
    final scale = 1.0 - math.min(0.04, _dragDx.abs() / 1200.0);

    final rowContent = Material(
      color: c.bgSubtle,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: ValueKey<String>('kb-lens-card-tap-${card.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: widget.onInspect,
        child: Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _armed
                  ? accent
                  : (isIsolated
                        ? palette.dangerAccent.withValues(alpha: 0.45)
                        : c.borderSubtle),
              width: _armed ? 1.3 : 0.9,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      labelForKnowledgeCardKind(card.kind),
                      style: SkyIslandTokens.monoStyle(
                        accent,
                        size: 9.5,
                        weight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    folder == null
                        ? Icons.inbox_outlined
                        : (isIsolated
                              ? Icons.lock_outline_rounded
                              : Icons.hub_outlined),
                    key: ValueKey<String>(
                      'kb-lens-card-scope-${card.id}-${isIsolated ? 'isolated' : 'mesh'}',
                    ),
                    size: 11.5,
                    color: isIsolated ? palette.dangerAccent : c.textMuted,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      folder?.name ?? 'Inbox',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        isIsolated ? palette.dangerAccent : c.textMuted,
                        size: 10.6,
                      ),
                    ),
                  ),
                  if (_armed)
                    Container(
                      key: const ValueKey<String>('kb-lens-release-float-cue'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'RELEASE TO FLOAT',
                        style: SkyIslandTokens.monoStyle(
                          accent,
                          size: 8.8,
                          weight: FontWeight.w700,
                        ),
                      ),
                    )
                  else if (widget.onTearOff != null)
                    InkWell(
                      key: ValueKey<String>('kb-lens-float-btn-${card.id}'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: widget.onTearOff,
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          Icons.picture_in_picture_alt_rounded,
                          size: 14,
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                card.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  c.textPrimary,
                  size: 13.0,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                card.summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.body(c.textSecondary, size: 11.6),
              ),
              if (card.topicTags.isNotEmpty ||
                  card.entities.isNotEmpty ||
                  (firstAnchor != null && widget.onJumpToAnchor != null)) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        <String>[
                          for (final tagId in card.topicTags.take(2))
                            '#${displayKnowledgeTagName(widget.knowledgeService, tagId)}',
                          for (final entity in card.entities.take(2)) entity,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(c.textMuted, size: 10.0),
                      ),
                    ),
                    if (firstAnchor != null && widget.onJumpToAnchor != null) ...[
                      const SizedBox(width: 6),
                      InkWell(
                        key: ValueKey<String>('kb-lens-jump-${card.id}'),
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => widget.onJumpToAnchor!(firstAnchor),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Jump',
                                style: SkyIslandTokens.monoStyle(
                                  c.accentPrimary,
                                  size: 10.0,
                                  weight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.north_east_rounded,
                                size: 11.5,
                                color: c.accentPrimary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );

    final transformed = Transform.translate(
      offset: Offset(visualDx, 0),
      child: Transform.rotate(
        angle: tilt,
        child: Transform.scale(scale: scale, child: rowContent),
      ),
    );

    return Semantics(
      customSemanticsActions: widget.onTearOff == null
          ? null
          : <CustomSemanticsAction, VoidCallback>{
              const CustomSemanticsAction(
                label: 'Tear off to floating island',
              ): widget.onTearOff!,
            },
      child: GestureDetector(
        key: ValueKey<String>('kb-lens-tear-gesture-${card.id}'),
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: _onHorizontalDragStart,
        onHorizontalDragUpdate: _onHorizontalDragUpdate,
        onHorizontalDragEnd: _onHorizontalDragEnd,
        onHorizontalDragCancel: _onHorizontalDragCancel,
        child: transformed,
      ),
    );
  }
}
