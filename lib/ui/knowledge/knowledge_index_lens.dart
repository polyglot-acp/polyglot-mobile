import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../../state/singularity_workspace_controller.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/aerospace_controls.dart';
import '../widgets/aerospace_sheet.dart';
import '../widgets/liquid_spring_physics.dart';
import 'knowledge_card_sheet.dart';
import 'knowledge_folder_sheet.dart';

/// Opens the compact local Knowledge Base drawer wired to
/// [MobileKnowledgeServiceKb.searchCards].
///
/// Supports:
/// - Compact single-line header with on-demand inline search toggle
/// - Visual `FolderScope.isolated` boundary banner & lock indicator (zero bleed)
/// - Tapping any card to inspect full details ([showKnowledgeCardSheet])
/// - Horizontal tear-off gesture to float a card straight onto the Sky Islands
///   2D physics stage without leaving chat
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

/// Body widget for the compact local Knowledge Base drawer.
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
  bool _searchExpanded = false;
  String _query = '';

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _searchExpanded = !_searchExpanded;
      if (!_searchExpanded) {
        _queryController.clear();
        _query = '';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final palette = SkyIslandPalette.of(context);
    final kbGold = palette.isDark
        ? const Color(0xFFE5BE6B)
        : const Color(0xFFB8862B);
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
                    Icon(Icons.star_rounded, size: 16, color: kbGold),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              'Knowledge',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.heading(
                                c.textPrimary,
                                size: 14.0,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${cards.length}',
                            key: const ValueKey<String>('kb-lens-result-count'),
                            style: SkyIslandTokens.monoStyle(
                              kbGold,
                              size: 11.2,
                              weight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    GestureDetector(
                      key: const ValueKey<String>('kb-lens-search-toggle'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleSearch,
                      child: Container(
                        width: 30,
                        height: 30,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (_searchExpanded || _query.trim().isNotEmpty)
                              ? kbGold.withValues(alpha: 0.16)
                              : Colors.transparent,
                        ),
                        child: Icon(
                          Icons.search_rounded,
                          size: 17,
                          color: (_searchExpanded || _query.trim().isNotEmpty)
                              ? kbGold
                              : c.textMuted,
                        ),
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
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: palette.dangerAccent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: palette.dangerAccent.withValues(alpha: 0.42),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 13,
                          color: palette.dangerAccent,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Isolated · ${callerFolder.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              c.textPrimary,
                              size: 11.2,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_searchExpanded) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 36,
                    child: TextField(
                      key: const ValueKey<String>('kb-lens-search-input'),
                      controller: _queryController,
                      textInputAction: TextInputAction.search,
                      style: PolyglotTypography.body(c.textPrimary, size: 12.6),
                      decoration: InputDecoration(
                        hintText: 'Search notes or #tags…',
                        hintStyle: PolyglotTypography.body(
                          c.textMuted,
                          size: 12.0,
                        ),
                        prefixIcon: Icon(
                          Icons.search_rounded,
                          size: 16,
                          color: c.textMuted,
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        suffixIcon: _query.isEmpty
                            ? null
                            : GestureDetector(
                                key: const ValueKey<String>(
                                  'kb-lens-search-clear',
                                ),
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  _queryController.clear();
                                  setState(() => _query = '');
                                },
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 15,
                                  color: c.textMuted,
                                ),
                              ),
                        suffixIconConstraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        filled: true,
                        fillColor: c.bgSubtle,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: c.borderSubtle),
                        ),
                      ),
                      onChanged: (value) => setState(() => _query = value),
                    ),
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
                                ? 'No saved notes in scope yet.'
                                : 'No notes match "${_query.trim()}".',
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
                              kbGold: kbGold,
                              onInspect: widget.onInspectCard == null
                                  ? null
                                  : () => widget.onInspectCard!(card),
                              onTearOff:
                                  widget.onTearOffToFloatingIsland == null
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

/// Interactive KB card row supporting tap-to-inspect and horizontal tear-off
/// onto the 2D Sky Islands canvas with spring rebound and **0 active tickers
/// at rest**.
final class _KnowledgeTearOffCardRow extends StatefulWidget {
  const _KnowledgeTearOffCardRow({
    super.key,
    required this.card,
    required this.knowledgeService,
    required this.kbGold,
    this.onInspect,
    this.onTearOff,
  });

  final KnowledgeCard card;
  final MobileKnowledgeService knowledgeService;
  final Color kbGold;
  final VoidCallback? onInspect;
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
    final accent = widget.kbGold;
    final folder =
        (card.folderId != null && card.folderId!.trim().isNotEmpty)
        ? widget.knowledgeService.getFolder(card.folderId!)
        : null;
    final isIsolated = folder?.policy.scope == FolderScope.isolated;
    final cleanTitle = WorkspaceCardItem.stripMarkdownForPreview(
      card.title,
      maxRunes: 64,
    );
    final cleanSummary = WorkspaceCardItem.stripMarkdownForPreview(
      card.summary,
      maxRunes: 140,
    );
    final tagLabels = <String>[
      for (final tagId in card.topicTags.take(2))
        '#${displayKnowledgeTagName(widget.knowledgeService, tagId)}',
    ];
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
                  if (card.isMoc) ...[
                    Icon(Icons.star_rounded, size: 12.5, color: accent),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Text(
                      cleanTitle.isNotEmpty ? cleanTitle : card.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        c.textPrimary,
                        size: 13.0,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_armed) ...[
                    const SizedBox(width: 6),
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
                        'Float',
                        style: SkyIslandTokens.monoStyle(
                          accent,
                          size: 9.2,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ] else if (card.userPinned) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.push_pin_rounded, size: 11.5, color: accent),
                  ],
                ],
              ),
              if (cleanSummary.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  cleanSummary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.body(c.textSecondary, size: 11.6),
                ),
              ],
              if (folder != null || tagLabels.isNotEmpty) ...[
                const SizedBox(height: 5),
                Row(
                  children: [
                    if (folder != null) ...[
                      Icon(
                        isIsolated
                            ? Icons.lock_outline_rounded
                            : Icons.folder_outlined,
                        key: ValueKey<String>(
                          'kb-lens-card-scope-${card.id}-${isIsolated ? 'isolated' : 'mesh'}',
                        ),
                        size: 11,
                        color: isIsolated ? palette.dangerAccent : c.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SkyIslandTokens.monoStyle(
                            isIsolated ? palette.dangerAccent : c.textMuted,
                            size: 10.0,
                          ),
                        ),
                      ),
                      if (tagLabels.isNotEmpty) const SizedBox(width: 6),
                    ],
                    if (tagLabels.isNotEmpty)
                      Expanded(
                        child: Text(
                          tagLabels.join(' '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SkyIslandTokens.monoStyle(
                            c.textMuted,
                            size: 10.0,
                          ),
                        ),
                      ),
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
                label: 'Float card onto canvas',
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
