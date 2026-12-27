import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../knowledge/chat_knowledge_ui_controller.dart';
import '../knowledge/knowledge_folder_sheet.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'singularity_deck_card.dart';
import 'singularity_deck_chrome.dart';
import 'sky_islands_models.dart';

/// Unified zero-button isomorphic `Black Hole ⇄ KB` space deck anchored above
/// `SkyIslandSoloComposer`.
///
/// Shares one compact header (`Black Hole N | KB M` switch, on-demand search
/// toggle, close) and identical 4-way card gestures (`↑` eject to Sky Islands,
/// `↓` quote to composer, `→` save-to-KB with 3s Undo / pin-toggle in KB,
/// `←` remove / archive with 3s Undo, Tap to inspect or expand inline, and
/// 200ms long-press pure drag-to-reorder in Black Hole).
final class SingularityDeckSheet extends StatefulWidget {
  const SingularityDeckSheet({
    super.key,
    required this.items,
    required this.surface,
    required this.isDark,
    required this.currentSessionId,
    required this.maxHeight,
    required this.onEjectViaWhiteHole,
    required this.onQuoteCards,
    required this.onClose,
    this.floatingCount = 0,
    this.activeTab = SingularityDeckTab.blackHole,
    this.onSelectTab,
    this.knowledgeService,
    this.callerFolderId,
    this.sessionTitleResolver,
    this.onReorderEntry,
    this.onRemoveEntry,
    this.onRestoreEntry,
    this.onSaveEntryToKb,
    this.onLaunchKnowledgeCard,
    this.onInspectKnowledgeCard,
    this.onArchiveKnowledgeCard,
    this.onTogglePinKnowledgeCard,
  });

  final List<SingularityCollectedEntry> items;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final String currentSessionId;
  final double maxHeight;
  final int floatingCount;
  final ValueChanged<SingularityCollectedEntry> onEjectViaWhiteHole;
  final ValueChanged<List<WorkspaceCardItem>> onQuoteCards;
  final VoidCallback onClose;
  final SingularityDeckTab activeTab;
  final ValueChanged<SingularityDeckTab>? onSelectTab;
  final MobileKnowledgeService? knowledgeService;
  final String? callerFolderId;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final void Function(int oldStorageIndex, int newStorageIndex)? onReorderEntry;
  final ValueChanged<SingularityCollectedEntry>? onRemoveEntry;
  final ValueChanged<SingularityCollectedEntry>? onRestoreEntry;
  final Future<MobileKnowledgeMutationResult?> Function(
    SingularityCollectedEntry entry,
  )?
  onSaveEntryToKb;
  final ValueChanged<KnowledgeCard>? onLaunchKnowledgeCard;
  final ValueChanged<KnowledgeCard>? onInspectKnowledgeCard;
  final Future<MobileKnowledgeMutationResult?> Function(KnowledgeCard card)?
  onArchiveKnowledgeCard;
  final Future<MobileKnowledgeMutationResult?> Function(KnowledgeCard card)?
  onTogglePinKnowledgeCard;

  @override
  State<SingularityDeckSheet> createState() => _SingularityDeckSheetState();
}

typedef _DeckBanner = ({
  String message,
  Color accent,
  IconData? icon,
  VoidCallback? onUndo,
});

final class _SingularityDeckSheetState extends State<SingularityDeckSheet> {
  static const Duration _kUndoDuration = Duration(seconds: 3);

  late SingularityDeckTab _localTab;
  final Set<String> _expandedEntryIds = <String>{};
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _bhScrollController = ScrollController();
  final ScrollController _kbScrollController = ScrollController();
  bool _bhScrollable = false;
  bool _kbScrollable = false;
  bool _searchExpanded = false;
  String _searchQuery = '';
  _DeckBanner? _undoBanner;
  Timer? _undoTimer;
  int _undoEpoch = 0;

  SingularityDeckTab get _effectiveTab =>
      widget.onSelectTab != null ? widget.activeTab : _localTab;

  Color get _kbGold =>
      widget.isDark ? const Color(0xFFE5BE6B) : const Color(0xFFB8862B);

  @override
  void initState() {
    super.initState();
    _localTab = widget.activeTab;
    _scheduleScrollableCheck();
  }

  @override
  void didUpdateWidget(covariant SingularityDeckSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTab != widget.activeTab) {
      _localTab = widget.activeTab;
      _scheduleScrollableCheck();
    } else if (oldWidget.items.length != widget.items.length ||
        oldWidget.maxHeight != widget.maxHeight) {
      _scheduleScrollableCheck();
    }
  }

  @override
  void dispose() {
    _undoTimer?.cancel();
    _undoTimer = null;
    _searchController.dispose();
    _bhScrollController.dispose();
    _kbScrollController.dispose();
    super.dispose();
  }

  void _scheduleScrollableCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncScrollableFlag(isKb: false);
      _syncScrollableFlag(isKb: true);
    });
  }

  void _syncScrollableFlag({required bool isKb}) {
    final controller = isKb ? _kbScrollController : _bhScrollController;
    if (!controller.hasClients) return;
    final next = controller.position.maxScrollExtent > 0.5;
    if (isKb) {
      if (_kbScrollable != next) setState(() => _kbScrollable = next);
    } else {
      if (_bhScrollable != next) setState(() => _bhScrollable = next);
    }
  }

  bool _onScrollMetricsChanged(
    ScrollMetricsNotification notification, {
    required bool isKb,
  }) {
    final next = notification.metrics.maxScrollExtent > 0.5;
    if (isKb) {
      if (_kbScrollable != next) setState(() => _kbScrollable = next);
    } else {
      if (_bhScrollable != next) setState(() => _bhScrollable = next);
    }
    return false;
  }

  void _selectTab(SingularityDeckTab tab) {
    if (_effectiveTab == tab) return;
    unawaited(HapticFeedback.selectionClick());
    if (widget.onSelectTab != null) {
      widget.onSelectTab!(tab);
    } else {
      setState(() => _localTab = tab);
    }
    _scheduleScrollableCheck();
  }

  void _toggleSearch() {
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _searchExpanded = !_searchExpanded;
      if (!_searchExpanded) {
        _searchController.clear();
        _searchQuery = '';
      }
    });
    _scheduleScrollableCheck();
  }

  void _showBanner(
    String message,
    Color accent, {
    IconData? icon,
    VoidCallback? onUndo,
  }) {
    _undoTimer?.cancel();
    final epoch = ++_undoEpoch;
    setState(
      () => _undoBanner = (
        message: message,
        accent: accent,
        icon: icon,
        onUndo: onUndo,
      ),
    );
    _undoTimer = Timer(_kUndoDuration, () {
      if (!mounted || epoch != _undoEpoch) return;
      _undoTimer = null;
      setState(() => _undoBanner = null);
    });
  }

  void _showError(String message) => _showBanner(
    message,
    SkyIslandPalette.of(context).dangerAccent,
    icon: Icons.error_outline_rounded,
  );

  void _dismissBanner() {
    _undoTimer?.cancel();
    _undoTimer = null;
    _undoEpoch++;
    if (_undoBanner != null && mounted) setState(() => _undoBanner = null);
  }

  void _handleReorderItem(
    List<SingularityCollectedEntry> visibleEntries,
    int oldDisplay,
    int newDisplay,
  ) {
    final reorder = widget.onReorderEntry;
    if (reorder == null ||
        oldDisplay == newDisplay ||
        oldDisplay < 0 ||
        oldDisplay >= visibleEntries.length ||
        newDisplay < 0 ||
        newDisplay >= visibleEntries.length) {
      return;
    }
    final oldStorage = widget.items.indexWhere(
      (e) => e.id == visibleEntries[oldDisplay].id,
    );
    final newStorage = widget.items.indexWhere(
      (e) => e.id == visibleEntries[newDisplay].id,
    );
    if (oldStorage < 0 || newStorage < 0 || oldStorage == newStorage) return;
    unawaited(HapticFeedback.selectionClick());
    reorder(oldStorage, newStorage);
  }

  Future<MobileKnowledgeMutationResult?> _defaultSaveEntryToKb(
    SingularityCollectedEntry entry,
  ) async {
    final kb = widget.knowledgeService;
    if (kb == null) return null;
    final draft = deriveCrystallizedCardDraft(<SingularityCollectedEntry>[
      entry,
    ], knowledgeService: kb);
    final callerFolder = widget.callerFolderId?.trim();
    final normalizedCaller = (callerFolder != null && callerFolder.isNotEmpty)
        ? callerFolder
        : null;
    if (draft == null) {
      final sid = widget.currentSessionId.trim();
      if (sid.isEmpty) {
        return MobileKnowledgeMutationResult(
          ok: false,
          rev: kb.currentRev,
          conflictCode: 'missing_anchors',
          error: 'No source session available for this note.',
        );
      }
      final title = WorkspaceCardItem.stripMarkdownForPreview(
        entry.title,
        maxRunes: 72,
      );
      final summary = WorkspaceCardItem.stripMarkdownForPreview(
        entry.head.fullText.isNotEmpty ? entry.head.fullText : entry.preview,
        maxRunes: 900,
      );
      return kb.crystallizeFromAnchors(
        anchors: <SourceAnchor>[
          SourceAnchor(nodeId: kb.localAnchorNodeId, sessionId: sid),
        ],
        title: title.isNotEmpty ? title : 'Saved note',
        summary: summary.isNotEmpty ? summary : 'Saved note',
        folderId: normalizedCaller,
        reason: 'deck_swipe_save_to_kb',
      );
    }
    final cleanTitle = WorkspaceCardItem.stripMarkdownForPreview(
      draft.title,
      maxRunes: 72,
    );
    return kb.crystallizeFromAnchors(
      anchors: draft.anchors,
      title: cleanTitle.isNotEmpty ? cleanTitle : draft.title,
      summary: draft.summary,
      entities: draft.entities,
      topicTags: draft.topicTags,
      folderId: draft.folderId ?? normalizedCaller,
      reason: 'deck_swipe_save_to_kb',
    );
  }

  Future<void> _handleSaveEntryToKb(SingularityCollectedEntry entry) async {
    unawaited(HapticFeedback.mediumImpact());
    final res = widget.onSaveEntryToKb != null
        ? await widget.onSaveEntryToKb!(entry)
        : await _defaultSaveEntryToKb(entry);
    if (!mounted) return;
    if (res == null || !res.ok) {
      _showError(res?.error ?? 'Could not save to KB');
      return;
    }
    widget.onRemoveEntry?.call(entry);
    final patchId = res.patchId;
    final hasPatchUndo =
        patchId != null &&
        patchId.isNotEmpty &&
        widget.knowledgeService != null;
    final canUndo =
        hasPatchUndo ||
        (widget.onRestoreEntry != null && widget.knowledgeService == null);
    _showBanner(
      'Saved to KB',
      _kbGold,
      icon: Icons.star_rounded,
      onUndo: !canUndo
          ? null
          : () {
              _dismissBanner();
              if (hasPatchUndo) {
                final undoRes = widget.knowledgeService!.undoPatch(
                  targetPatchId: patchId,
                  callerFolderId: widget.callerFolderId,
                );
                if (!undoRes.ok) {
                  _showError(undoRes.error ?? 'Undo unavailable');
                  return;
                }
              }
              widget.onRestoreEntry?.call(entry);
            },
    );
  }

  void _handleRemoveEntry(SingularityCollectedEntry entry) {
    unawaited(HapticFeedback.lightImpact());
    widget.onRemoveEntry?.call(entry);
    _showBanner(
      'Removed from Black Hole',
      widget.surface.inkSecondary,
      icon: Icons.delete_outline_rounded,
      onUndo: widget.onRestoreEntry == null
          ? null
          : () {
              _dismissBanner();
              widget.onRestoreEntry!(entry);
            },
    );
  }

  Future<void> _handleTogglePin(KnowledgeCard card) async {
    unawaited(HapticFeedback.selectionClick());
    final nextPinned = !card.userPinned;
    final res = widget.onTogglePinKnowledgeCard != null
        ? await widget.onTogglePinKnowledgeCard!(card)
        : await widget.knowledgeService?.crystallizeCard(
            cardId: card.id,
            title: card.title,
            summary: card.summary,
            kind: card.kind,
            userPinned: nextPinned,
            callerFolderId: widget.callerFolderId,
            reason: nextPinned ? 'kb_pin' : 'kb_unpin',
          );
    if (!mounted) return;
    if (res == null || !res.ok) {
      _showError(res?.error ?? 'Could not update pin');
      return;
    }
    _showBanner(
      nextPinned ? 'Pinned' : 'Unpinned',
      _kbGold,
      icon: nextPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
    );
  }

  Future<void> _handleArchiveCard(KnowledgeCard card) async {
    unawaited(HapticFeedback.lightImpact());
    final res = widget.onArchiveKnowledgeCard != null
        ? await widget.onArchiveKnowledgeCard!(card)
        : await widget.knowledgeService?.deleteCard(cardId: card.id);
    if (!mounted) return;
    if (res == null || !res.ok) {
      _showError(res?.error ?? 'Could not archive note');
      return;
    }
    final patchId = res.patchId;
    final canUndo =
        patchId != null &&
        patchId.isNotEmpty &&
        widget.knowledgeService != null;
    _showBanner(
      'Archived',
      SkyIslandPalette.of(context).dangerAccent,
      icon: Icons.archive_outlined,
      onUndo: !canUndo
          ? null
          : () {
              _dismissBanner();
              final undoRes = widget.knowledgeService!.undoPatch(
                targetPatchId: patchId,
                callerFolderId: widget.callerFolderId,
              );
              if (!undoRes.ok) {
                _showError(undoRes.error ?? 'Undo unavailable');
              }
            },
    );
  }

  void _handleQuoteKbCard(KnowledgeCard card) {
    unawaited(HapticFeedback.selectionClick());
    final folder = (card.folderId?.trim().isNotEmpty ?? false)
        ? widget.knowledgeService?.getFolder(card.folderId!)
        : null;
    final anchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final sessionTitle = anchor == null
        ? null
        : widget.sessionTitleResolver?.call(anchor.nodeId, anchor.sessionId);
    widget.onQuoteCards(<WorkspaceCardItem>[
      WorkspaceCardItem.fromKnowledgeCard(
        card,
        folderName: folder?.name,
        sessionTitle: sessionTitle,
      ),
    ]);
    widget.onClose();
  }

  void _handleBlackHoleTap(SingularityCollectedEntry entry) {
    final kbId = entry.head.knowledgeCardId;
    if (entry.head.isKnowledgeCard &&
        kbId != null &&
        kbId.isNotEmpty &&
        widget.onInspectKnowledgeCard != null) {
      final resolved = widget.knowledgeService?.readCardWithGraph(
        kbId,
        includeEdges: false,
        includeAnchors: false,
        callerFolderId: widget.callerFolderId,
      );
      if (resolved != null) {
        widget.onInspectKnowledgeCard!(resolved.card);
        return;
      }
    }
    setState(() {
      if (!_expandedEntryIds.remove(entry.id)) {
        _expandedEntryIds.add(entry.id);
      }
    });
  }

  bool _isBlackHoleEntryVisibleInScope(SingularityCollectedEntry entry) {
    final kb = widget.knowledgeService;
    if (kb == null) return true;
    for (final member in entry.members) {
      final kbId = member.knowledgeCardId?.trim();
      if (member.isKnowledgeCard && kbId != null && kbId.isNotEmpty) {
        final allowed = kb.readCardWithGraph(
          kbId,
          includeEdges: false,
          includeAnchors: false,
          callerFolderId: widget.callerFolderId,
        );
        if (allowed == null) return false;
      }
    }
    return true;
  }

  List<SingularityCollectedEntry> _scopedBlackHoleEntries() => widget
      .items
      .reversed
      .where(_isBlackHoleEntryVisibleInScope)
      .toList(growable: false);

  List<SingularityCollectedEntry> _filterBlackHoleByQuery(
    List<SingularityCollectedEntry> scoped,
  ) {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return scoped;
    return scoped
        .where(
          (e) =>
              e.title.toLowerCase().contains(q) ||
              e.preview.toLowerCase().contains(q) ||
              e.head.sessionTitle.toLowerCase().contains(q) ||
              e.members.any((m) => m.fullText.toLowerCase().contains(q)),
        )
        .toList(growable: false);
  }

  List<KnowledgeCard> _kbCards(String query) =>
      widget.knowledgeService?.searchCards(
        query,
        callerFolderId: widget.callerFolderId,
        limit: 40,
      ) ??
      const <KnowledgeCard>[];

  @override
  Widget build(BuildContext context) {
    final kb = widget.knowledgeService;
    return kb == null
        ? _buildDeckContent(context)
        : ListenableBuilder(
            listenable: kb,
            builder: (ctx, _) => _buildDeckContent(ctx),
          );
  }

  Widget _buildDeckContent(BuildContext context) {
    final s = widget.surface;
    final isDark = widget.isDark;
    final tab = _effectiveTab;
    final scopedBh = _scopedBlackHoleEntries();
    final bhCount = scopedBh.fold<int>(0, (sum, e) => sum + e.groupSize);
    final allKb = _kbCards('');
    final visibleKb = _searchQuery.trim().isEmpty
        ? allKb
        : _kbCards(_searchQuery);
    final visibleBh = _filterBlackHoleByQuery(scopedBh);
    final callerFolder = (widget.callerFolderId?.trim().isNotEmpty ?? false)
        ? widget.knowledgeService?.getFolder(widget.callerFolderId!.trim())
        : null;
    final baseBg = Color.alphaBlend(
      s.cardSurface.withValues(alpha: 0.99),
      s.paperBackground,
    );
    final sheetBg = isDark
        ? Color.alphaBlend(s.inkPrimary.withValues(alpha: 0.045), baseBg)
        : baseBg;
    final tabAccent = tab == SingularityDeckTab.knowledge ? _kbGold : s.accent;

    return Container(
      key: const ValueKey<String>('singularity-deck-sheet'),
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(
          color: isDark
              ? tabAccent.withValues(alpha: 0.34)
              : s.hairlineBorder.withValues(alpha: 0.92),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.78 : 0.24),
            blurRadius: 30,
            spreadRadius: 1,
            offset: const Offset(0, -8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.10),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          Container(
            width: 34,
            height: 3.5,
            decoration: BoxDecoration(
              color: s.inkMuted.withValues(alpha: 0.38),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          SingularityDeckHeader(
            surface: s,
            isDark: isDark,
            activeTab: tab,
            blackHoleCount: bhCount,
            knowledgeCount: allKb.length,
            kbGold: _kbGold,
            searchActive: _searchExpanded || _searchQuery.trim().isNotEmpty,
            onSelectTab: _selectTab,
            onToggleSearch: _toggleSearch,
            onClose: widget.onClose,
          ),
          if (_searchExpanded)
            SingularityDeckSearchBar(
              surface: s,
              controller: _searchController,
              activeTab: tab,
              query: _searchQuery,
              onChanged: (v) => setState(() => _searchQuery = v),
              onClear: () {
                _searchController.clear();
                setState(() => _searchQuery = '');
              },
            ),
          if (tab == SingularityDeckTab.knowledge &&
              callerFolder?.policy.scope == FolderScope.isolated)
            SingularityDeckBannerRow(
              key: const ValueKey<String>('deck-isolated-banner'),
              surface: s,
              accent: SkyIslandPalette.of(context).dangerAccent,
              icon: Icons.lock_outline_rounded,
              message: 'Isolated · ${callerFolder!.name}',
            ),
          if (_undoBanner != null)
            SingularityDeckBannerRow(
              key: const ValueKey<String>('deck-undo-pill'),
              surface: s,
              accent: _undoBanner!.accent,
              icon: _undoBanner!.icon,
              message: _undoBanner!.message,
              onUndo: _undoBanner!.onUndo,
            ),
          Divider(
            height: 1,
            thickness: 0.8,
            color: s.hairlineBorder.withValues(alpha: 0.72),
          ),
          if (tab == SingularityDeckTab.blackHole)
            _buildBlackHoleList(visibleBh, s, isDark)
          else
            _buildKbList(visibleKb, s, isDark),
        ],
      ),
    );
  }

  Widget _buildEmpty(Key key, String text, PolyglotSurfaceTheme s) => Padding(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: PolyglotTypography.body(s.inkMuted, size: 12.0),
    ),
  );

  Widget _buildBlackHoleList(
    List<SingularityCollectedEntry> entries,
    PolyglotSurfaceTheme s,
    bool isDark,
  ) {
    if (entries.isEmpty) {
      return _buildEmpty(
        const ValueKey<String>('deck-black-hole-empty'),
        _searchQuery.trim().isNotEmpty
            ? 'No items match "${_searchQuery.trim()}".'
            : (widget.floatingCount > 0
                  ? '${widget.floatingCount} floating on canvas'
                  : 'Black Hole is empty'),
        s,
      );
    }
    final useReorder =
        _searchQuery.trim().isEmpty &&
        entries.length >= 2 &&
        widget.onReorderEntry != null;
    final listWidget = useReorder
        ? ReorderableListView.builder(
            key: const ValueKey<String>('singularity-deck-list'),
            scrollController: _bhScrollController,
            shrinkWrap: true,
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            itemCount: entries.length,
            onReorderStart: (_) => unawaited(HapticFeedback.mediumImpact()),
            onReorderItem: (oldIdx, newIdx) =>
                _handleReorderItem(entries, oldIdx, newIdx),
            proxyDecorator: (child, _, _) => Material(
              color: Colors.transparent,
              elevation: 6,
              shadowColor: Colors.black.withValues(alpha: isDark ? 0.55 : 0.18),
              borderRadius: BorderRadius.circular(13),
              child: child,
            ),
            itemBuilder: (_, i) => Padding(
              key: ValueKey<String>('deck-reorder-slot-${entries[i].id}'),
              padding: EdgeInsets.only(bottom: i == entries.length - 1 ? 0 : 7),
              child: FastReorderDragStartListener(
                index: i,
                delay: const Duration(milliseconds: 200),
                child: _buildBlackHoleCard(entries[i], s, isDark),
              ),
            ),
          )
        : ListView.separated(
            key: const ValueKey<String>('singularity-deck-list'),
            controller: _bhScrollController,
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            itemCount: entries.length,
            separatorBuilder: (_, _) => const SizedBox(height: 7),
            itemBuilder: (_, i) => _buildBlackHoleCard(entries[i], s, isDark),
          );

    return Flexible(
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _onScrollMetricsChanged(n, isKb: false),
        child: listWidget,
      ),
    );
  }

  Widget _buildBlackHoleCard(
    SingularityCollectedEntry entry,
    PolyglotSurfaceTheme s,
    bool isDark,
  ) {
    final danger = SkyIslandPalette.of(context).dangerAccent;
    final expanded = _expandedEntryIds.contains(entry.id);
    final accent = accentForWorkspaceKind(
      entry.kind,
      warmAccent: s.accent,
      focusAccent: s.accentSecondary,
      isDark: isDark,
    );
    final isCross =
        widget.currentSessionId.isNotEmpty &&
        entry.head.sessionId.isNotEmpty &&
        entry.head.sessionId != widget.currentSessionId;
    final title = WorkspaceCardItem.stripMarkdownForPreview(
      entry.title,
      maxRunes: 64,
    );
    final preview = WorkspaceCardItem.stripMarkdownForPreview(
      expanded && entry.head.fullText.isNotEmpty
          ? entry.head.fullText
          : (entry.preview.isNotEmpty ? entry.preview : entry.head.fullText),
      maxRunes: expanded ? 420 : 140,
    );
    final meta = <String>[
      if (isCross && entry.head.sessionTitle.isNotEmpty)
        entry.head.sessionTitle,
      if (entry.voiceDurationLabel != null) entry.voiceDurationLabel!,
    ];
    return IsomorphicDeckCard(
      key: ValueKey<String>('deck-card-${entry.id}'),
      surface: s,
      isDark: isDark,
      verticalDragOnBody: !_bhScrollable,
      verticalGripKey: ValueKey<String>('deck-card-vertical-grip-${entry.id}'),
      upCue: ('Float', s.accent, 'Eject to Sky Islands'),
      downCue: ('Quote', s.accentSecondary, 'Quote to composer'),
      rightCue: ('Save to KB', _kbGold, 'Save to KB'),
      leftCue: ('Remove', danger, 'Remove from Black Hole'),
      onTap: () => _handleBlackHoleTap(entry),
      onSwipeUp: () {
        unawaited(HapticFeedback.mediumImpact());
        widget.onEjectViaWhiteHole(entry);
      },
      onSwipeDown: () {
        unawaited(HapticFeedback.selectionClick());
        widget.onQuoteCards(List<WorkspaceCardItem>.of(entry.members));
        widget.onClose();
      },
      onSwipeRight:
          (widget.onSaveEntryToKb != null || widget.knowledgeService != null)
          ? () => unawaited(_handleSaveEntryToKb(entry))
          : null,
      onSwipeLeft: widget.onRemoveEntry != null
          ? () => _handleRemoveEntry(entry)
          : null,
      child: SingularityDeckCardBody(
        surface: s,
        title: title.isNotEmpty ? title : entry.title,
        preview: preview,
        previewMaxLines: expanded ? 6 : 2,
        leading: Icon(
          entry.isGroup
              ? Icons.layers_rounded
              : iconForWorkspaceKind(entry.kind),
          size: 13,
          color: entry.isGroup ? s.accent : accent,
        ),
        trailing: entry.isGroup
            ? Text(
                '×${entry.groupSize}',
                style: SkyIslandTokens.monoStyle(
                  s.accent,
                  size: 10.0,
                  weight: FontWeight.w700,
                ),
              )
            : null,
        footer: meta.isEmpty
            ? null
            : Text(
                meta.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(s.inkMuted, size: 9.8),
              ),
        extra: <Widget>[
          if (expanded && entry.isGroup)
            for (final m in entry.members.skip(1))
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  children: [
                    Icon(
                      iconForWorkspaceKind(m.kind),
                      size: 10.5,
                      color: s.inkMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        WorkspaceCardItem.stripMarkdownForPreview(
                          m.title,
                          maxRunes: 64,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.body(s.inkMuted, size: 11.0),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildKbList(
    List<KnowledgeCard> cards,
    PolyglotSurfaceTheme s,
    bool isDark,
  ) {
    if (cards.isEmpty) {
      return _buildEmpty(
        const ValueKey<String>('deck-kb-empty'),
        _searchQuery.trim().isNotEmpty
            ? 'No notes match "${_searchQuery.trim()}".'
            : 'No saved notes in scope yet',
        s,
      );
    }
    return Flexible(
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _onScrollMetricsChanged(n, isKb: true),
        child: ListView.separated(
          key: const ValueKey<String>('singularity-kb-list'),
          controller: _kbScrollController,
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          itemCount: cards.length,
          separatorBuilder: (_, _) => const SizedBox(height: 7),
          itemBuilder: (_, i) => _buildKbCard(cards[i], s, isDark),
        ),
      ),
    );
  }

  Widget _buildKbCard(KnowledgeCard card, PolyglotSurfaceTheme s, bool isDark) {
    final danger = SkyIslandPalette.of(context).dangerAccent;
    final kb = widget.knowledgeService;
    final folder = (kb != null && (card.folderId?.trim().isNotEmpty ?? false))
        ? kb.getFolder(card.folderId!)
        : null;
    final isolated = folder?.policy.scope == FolderScope.isolated;
    final title = WorkspaceCardItem.stripMarkdownForPreview(
      card.title,
      maxRunes: 64,
    );
    final preview = WorkspaceCardItem.stripMarkdownForPreview(
      card.summary,
      maxRunes: 140,
    );
    final tags = <String>[
      if (kb != null)
        for (final t in card.topicTags.take(2))
          '#${displayKnowledgeTagName(kb, t)}',
    ];
    return IsomorphicDeckCard(
      key: ValueKey<String>('deck-kb-card-${card.id}'),
      surface: s,
      isDark: isDark,
      borderOverride: isolated ? danger.withValues(alpha: 0.42) : null,
      verticalDragOnBody: !_kbScrollable,
      verticalGripKey: ValueKey<String>('deck-kb-vertical-grip-${card.id}'),
      upCue: ('Float', _kbGold, 'Eject to Sky Islands'),
      downCue: ('Quote', s.accentSecondary, 'Quote to composer'),
      rightCue: (
        card.userPinned ? 'Unpin' : 'Pin',
        _kbGold,
        card.userPinned ? 'Unpin note' : 'Pin note',
      ),
      leftCue: ('Archive', danger, 'Archive note'),
      onTap: widget.onInspectKnowledgeCard == null
          ? null
          : () => widget.onInspectKnowledgeCard!(card),
      onSwipeUp: widget.onLaunchKnowledgeCard == null
          ? null
          : () {
              unawaited(HapticFeedback.mediumImpact());
              widget.onLaunchKnowledgeCard!(card);
              widget.onClose();
            },
      onSwipeDown: () => _handleQuoteKbCard(card),
      onSwipeRight: (widget.onTogglePinKnowledgeCard != null || kb != null)
          ? () => unawaited(_handleTogglePin(card))
          : null,
      onSwipeLeft: (widget.onArchiveKnowledgeCard != null || kb != null)
          ? () => unawaited(_handleArchiveCard(card))
          : null,
      child: SingularityDeckCardBody(
        surface: s,
        title: title.isNotEmpty ? title : card.title,
        preview: preview,
        leading: card.isMoc
            ? Icon(
                Icons.star_rounded,
                key: ValueKey<String>('deck-kb-star-${card.id}'),
                size: 12.5,
                color: _kbGold,
              )
            : null,
        trailing: card.userPinned
            ? Icon(
                Icons.push_pin_rounded,
                key: ValueKey<String>('deck-kb-pin-${card.id}'),
                size: 11.5,
                color: _kbGold,
              )
            : null,
        footer: (folder == null && tags.isEmpty)
            ? null
            : Row(
                children: [
                  if (folder != null) ...[
                    Icon(
                      isolated
                          ? Icons.lock_outline_rounded
                          : Icons.folder_outlined,
                      size: 10.5,
                      color: isolated ? danger : s.inkMuted,
                    ),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(
                        folder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(
                          isolated ? danger : s.inkMuted,
                          size: 9.8,
                        ),
                      ),
                    ),
                    if (tags.isNotEmpty) const SizedBox(width: 6),
                  ],
                  if (tags.isNotEmpty)
                    Expanded(
                      child: Text(
                        tags.join(' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SkyIslandTokens.monoStyle(s.inkMuted, size: 9.8),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
