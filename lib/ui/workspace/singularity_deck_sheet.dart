import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show DelayedMultiDragGestureRecognizer, MultiDragGestureRecognizer;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../knowledge/mobile_knowledge_service.dart';
import '../knowledge/knowledge_folder_sheet.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'sky_islands_models.dart';

/// Unified zero-button isomorphic `Black Hole ⇄ KB` space deck anchored above
/// [SkyIslandSoloComposer].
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
    required this.onEjectAllViaWhiteHole,
    required this.onQuoteAll,
    required this.onQuoteCards,
    required this.onClearAll,
    required this.onClose,
    this.floatingCount = 0,
    this.remainingEjectSlots,
    this.onVacuumAllFloating,
    this.onOpenNewSession,
    this.creatingNewSession = false,
    this.onCrystallizeToKb,
    this.crystallizingToKb = false,
    this.onCopyMarkdown,
    this.onEjectSingleMemberFromGroup,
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
    this.onJumpToAnchor,
    this.onArchiveKnowledgeCard,
    this.onTogglePinKnowledgeCard,
  });

  final List<SingularityCollectedEntry> items;
  final PolyglotSurfaceTheme surface;
  final bool isDark, creatingNewSession, crystallizingToKb;
  final String currentSessionId;
  final double maxHeight;
  final int floatingCount;
  final int? remainingEjectSlots;
  final ValueChanged<SingularityCollectedEntry> onEjectViaWhiteHole;
  final VoidCallback onEjectAllViaWhiteHole, onQuoteAll, onClearAll, onClose;
  final ValueChanged<List<WorkspaceCardItem>> onQuoteCards;
  final VoidCallback? onVacuumAllFloating, onOpenNewSession, onCrystallizeToKb, onCopyMarkdown;
  final void Function(SingularityCollectedEntry group, WorkspaceCardItem member)?
  onEjectSingleMemberFromGroup;
  final SingularityDeckTab activeTab;
  final ValueChanged<SingularityDeckTab>? onSelectTab;
  final MobileKnowledgeService? knowledgeService;
  final String? callerFolderId;
  final String? Function(String nodeId, String sessionId)? sessionTitleResolver;
  final void Function(int oldStorageIndex, int newStorageIndex)? onReorderEntry;
  final ValueChanged<SingularityCollectedEntry>? onRemoveEntry, onRestoreEntry;
  final Future<MobileKnowledgeMutationResult?> Function(SingularityCollectedEntry entry)?
  onSaveEntryToKb;
  final ValueChanged<KnowledgeCard>? onLaunchKnowledgeCard, onInspectKnowledgeCard;
  final ValueChanged<SourceAnchor>? onJumpToAnchor;
  final Future<MobileKnowledgeMutationResult?> Function(KnowledgeCard card)?
  onArchiveKnowledgeCard, onTogglePinKnowledgeCard;

  @override
  State<SingularityDeckSheet> createState() => _SingularityDeckSheetState();
}

typedef _DeckBanner = ({String message, Color accent, IconData? icon, VoidCallback? onUndo});

final class _SingularityDeckSheetState extends State<SingularityDeckSheet> {
  static const Duration _kUndoDuration = Duration(seconds: 3);

  late SingularityDeckTab _localTab;
  final Set<String> _expandedEntryIds = <String>{};
  final TextEditingController _searchController = TextEditingController();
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
  void initState() { super.initState(); _localTab = widget.activeTab; }

  @override
  void didUpdateWidget(covariant SingularityDeckSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTab != widget.activeTab) _localTab = widget.activeTab;
  }

  @override
  void dispose() { _undoTimer?.cancel(); _undoTimer = null; _searchController.dispose(); super.dispose(); }

  void _selectTab(SingularityDeckTab tab) {
    if (_effectiveTab == tab) return;
    unawaited(HapticFeedback.selectionClick());
    widget.onSelectTab != null ? widget.onSelectTab!(tab) : setState(() => _localTab = tab);
  }

  void _toggleSearch() {
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _searchExpanded = !_searchExpanded;
      if (!_searchExpanded) { _searchController.clear(); _searchQuery = ''; }
    });
  }

  void _showBanner(String message, Color accent, {IconData? icon, VoidCallback? onUndo}) {
    _undoTimer?.cancel();
    final epoch = ++_undoEpoch;
    setState(() => _undoBanner = (message: message, accent: accent, icon: icon, onUndo: onUndo));
    _undoTimer = Timer(_kUndoDuration, () {
      if (!mounted || epoch != _undoEpoch) return;
      _undoTimer = null;
      setState(() => _undoBanner = null);
    });
  }

  void _showError(String message) => _showBanner(
    message, SkyIslandPalette.of(context).dangerAccent, icon: Icons.error_outline_rounded,
  );

  void _dismissBanner() {
    _undoTimer?.cancel(); _undoTimer = null; _undoEpoch++;
    if (_undoBanner != null && mounted) setState(() => _undoBanner = null);
  }

  void _handleReorderItem(int oldDisplay, int newDisplay) {
    final reorder = widget.onReorderEntry;
    final n = widget.items.length;
    if (reorder == null || n < 2 || oldDisplay == newDisplay) return;
    final oldStorage = n - 1 - oldDisplay;
    final newStorage = n - 1 - newDisplay;
    if (oldStorage < 0 || oldStorage >= n || newStorage < 0 || newStorage >= n) return;
    unawaited(HapticFeedback.selectionClick());
    reorder(oldStorage, newStorage);
  }

  Future<MobileKnowledgeMutationResult?> _defaultSaveEntryToKb(SingularityCollectedEntry entry) async {
    final kb = widget.knowledgeService;
    if (kb == null) return null;
    final anchors = <SourceAnchor>[];
    final seen = <String>{};
    for (final item in entry.members) {
      final sid = item.sessionId.trim();
      if (sid.isEmpty) continue;
      final isSessionRef = item.kind == WorkspaceCardKind.session ||
          item.entryId.trim().isEmpty ||
          item.entryId.trim() == '__session__' ||
          item.isComposerDraft;
      final a = SourceAnchor(
        nodeId: item.nodeId.trim().isNotEmpty ? item.nodeId.trim() : kb.localAnchorNodeId,
        sessionId: sid,
        entryId: isSessionRef ? null : item.entryId.trim(),
      );
      if (seen.add(a.fullKey)) anchors.add(a);
    }
    if (anchors.isEmpty) {
      final sid = widget.currentSessionId.trim();
      if (sid.isEmpty) {
        return MobileKnowledgeMutationResult(
          ok: false, rev: kb.currentRev, conflictCode: 'missing_anchors',
          error: 'No source session available for this note.',
        );
      }
      anchors.add(SourceAnchor(nodeId: kb.localAnchorNodeId, sessionId: sid));
    }
    final title = WorkspaceCardItem.stripMarkdownForPreview(entry.title, maxRunes: 72);
    final parts = <String>[
      for (final m in entry.members)
        if (m.fullText.trim().isNotEmpty) m.fullText.trim() else if (m.preview.trim().isNotEmpty) m.preview.trim(),
    ];
    final raw = parts.isNotEmpty ? parts.join('\n') : (title.isNotEmpty ? title : 'Saved note');
    final folder = widget.callerFolderId?.trim();
    return kb.crystallizeFromAnchors(
      anchors: anchors,
      title: title.isNotEmpty ? title : 'Saved note',
      summary: raw.length > 900 ? '${raw.substring(0, 899).trimRight()}…' : raw,
      folderId: (folder != null && folder.isNotEmpty) ? folder : null,
      reason: 'deck_swipe_save_to_kb',
    );
  }

  Future<void> _handleSaveEntryToKb(SingularityCollectedEntry entry) async {
    unawaited(HapticFeedback.mediumImpact());
    final res = widget.onSaveEntryToKb != null
        ? await widget.onSaveEntryToKb!(entry)
        : await _defaultSaveEntryToKb(entry);
    if (!mounted) return;
    if (res != null && !res.ok) return _showError(res.error ?? 'Could not save to KB');
    widget.onRemoveEntry?.call(entry);
    final patchId = res?.patchId;
    final canUndo = widget.onRestoreEntry != null ||
        (patchId != null && patchId.isNotEmpty && widget.knowledgeService != null);
    _showBanner(
      'Saved to KB',
      _kbGold,
      icon: Icons.star_rounded,
      onUndo: !canUndo ? null : () {
        _dismissBanner();
        if (patchId != null && patchId.isNotEmpty) {
          widget.knowledgeService?.undoPatch(targetPatchId: patchId, callerFolderId: widget.callerFolderId);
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
      onUndo: widget.onRestoreEntry == null ? null : () {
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
            cardId: card.id, title: card.title, summary: card.summary, kind: card.kind,
            userPinned: nextPinned, callerFolderId: widget.callerFolderId,
            reason: nextPinned ? 'kb_pin' : 'kb_unpin',
          );
    if (!mounted) return;
    if (res != null && !res.ok) return _showError(res.error ?? 'Could not update pin');
    _showBanner(nextPinned ? 'Pinned' : 'Unpinned', _kbGold, icon: nextPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined);
  }

  Future<void> _handleArchiveCard(KnowledgeCard card) async {
    unawaited(HapticFeedback.lightImpact());
    final res = widget.onArchiveKnowledgeCard != null
        ? await widget.onArchiveKnowledgeCard!(card)
        : await widget.knowledgeService?.deleteCard(cardId: card.id);
    if (!mounted) return;
    if (res != null && !res.ok) return _showError(res.error ?? 'Could not archive note');
    final patchId = res?.patchId;
    final canUndo = patchId != null && patchId.isNotEmpty && widget.knowledgeService != null;
    _showBanner(
      'Archived',
      SkyIslandPalette.of(context).dangerAccent,
      icon: Icons.archive_outlined,
      onUndo: !canUndo ? null : () {
        _dismissBanner();
        widget.knowledgeService!.undoPatch(targetPatchId: patchId, callerFolderId: widget.callerFolderId);
      },
    );
  }

  void _handleQuoteKbCard(KnowledgeCard card) {
    unawaited(HapticFeedback.selectionClick());
    final folder = (card.folderId?.trim().isNotEmpty ?? false)
        ? widget.knowledgeService?.getFolder(card.folderId!)
        : null;
    final anchor = card.anchors.isNotEmpty ? card.anchors.first : null;
    final sessionTitle = anchor == null ? null : widget.sessionTitleResolver?.call(anchor.nodeId, anchor.sessionId);
    widget.onQuoteCards(<WorkspaceCardItem>[
      WorkspaceCardItem.fromKnowledgeCard(card, folderName: folder?.name, sessionTitle: sessionTitle),
    ]);
    widget.onClose();
  }

  void _handleBlackHoleTap(SingularityCollectedEntry entry) {
    final kbId = entry.head.knowledgeCardId;
    if (entry.head.isKnowledgeCard && kbId != null && kbId.isNotEmpty && widget.onInspectKnowledgeCard != null) {
      final resolved = widget.knowledgeService?.getCard(kbId);
      if (resolved != null) return widget.onInspectKnowledgeCard!(resolved);
    }
    setState(() {
      if (!_expandedEntryIds.remove(entry.id)) _expandedEntryIds.add(entry.id);
    });
  }

  List<SingularityCollectedEntry> _filteredBlackHole() {
    final ordered = widget.items.reversed.toList(growable: false);
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return ordered;
    return ordered
        .where((e) =>
            e.title.toLowerCase().contains(q) ||
            e.preview.toLowerCase().contains(q) ||
            e.head.sessionTitle.toLowerCase().contains(q) ||
            e.members.any((m) => m.fullText.toLowerCase().contains(q)))
        .toList(growable: false);
  }

  List<KnowledgeCard> _kbCards(String query) =>
      widget.knowledgeService?.searchCards(query, callerFolderId: widget.callerFolderId, limit: 40) ??
      const <KnowledgeCard>[];

  @override
  Widget build(BuildContext context) {
    final kb = widget.knowledgeService;
    return kb == null
        ? _buildDeckContent(context)
        : ListenableBuilder(listenable: kb, builder: (ctx, _) => _buildDeckContent(ctx));
  }

  Widget _buildDeckContent(BuildContext context) {
    final s = widget.surface;
    final isDark = widget.isDark;
    final tab = _effectiveTab;
    final bhCount = widget.items.fold<int>(0, (sum, e) => sum + e.groupSize);
    final allKb = _kbCards('');
    final visibleKb = _searchQuery.trim().isEmpty ? allKb : _kbCards(_searchQuery);
    final visibleBh = _filteredBlackHole();
    final callerFolder = (widget.callerFolderId?.trim().isNotEmpty ?? false)
        ? widget.knowledgeService?.getFolder(widget.callerFolderId!.trim())
        : null;
    final baseBg = Color.alphaBlend(s.cardSurface.withValues(alpha: 0.99), s.paperBackground);
    final sheetBg = isDark ? Color.alphaBlend(s.inkPrimary.withValues(alpha: 0.045), baseBg) : baseBg;
    final tabAccent = tab == SingularityDeckTab.knowledge ? _kbGold : s.accent;

    return Container(
      key: const ValueKey<String>('singularity-deck-sheet'),
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: isDark ? tabAccent.withValues(alpha: 0.34) : s.hairlineBorder.withValues(alpha: 0.92)),
        boxShadow: <BoxShadow>[
          BoxShadow(color: Colors.black.withValues(alpha: isDark ? 0.78 : 0.24), blurRadius: 30, spreadRadius: 1, offset: const Offset(0, -8)),
          BoxShadow(color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.10), blurRadius: 10, offset: const Offset(0, -2)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          Container(
            width: 34, height: 3.5,
            decoration: BoxDecoration(color: s.inkMuted.withValues(alpha: 0.38), borderRadius: BorderRadius.circular(2)),
          ),
          _buildHeader(s, isDark, tab, bhCount, allKb.length),
          if (_searchExpanded) _buildSearchBar(s),
          if (tab == SingularityDeckTab.knowledge && callerFolder?.policy.scope == FolderScope.isolated)
            _buildBannerRow(
              key: const ValueKey<String>('deck-isolated-banner'),
              accent: SkyIslandPalette.of(context).dangerAccent,
              icon: Icons.lock_outline_rounded,
              message: 'Isolated · ${callerFolder!.name}',
            ),
          if (_undoBanner != null)
            _buildBannerRow(
              key: const ValueKey<String>('deck-undo-pill'),
              accent: _undoBanner!.accent,
              icon: _undoBanner!.icon,
              message: _undoBanner!.message,
              onUndo: _undoBanner!.onUndo,
            ),
          Divider(height: 1, thickness: 0.8, color: s.hairlineBorder.withValues(alpha: 0.72)),
          if (tab == SingularityDeckTab.blackHole) _buildBlackHoleList(visibleBh, s, isDark) else _buildKbList(visibleKb, s, isDark),
        ],
      ),
    );
  }

  Widget _buildTabPill({
    required Key key, required bool selected, required Color accent, required PolyglotSurfaceTheme s,
    required Widget leading, required String label, required int count, required VoidCallback onTap,
  }) => Flexible(
    child: GestureDetector(
      key: key, behavior: HitTestBehavior.opaque, onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140), curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.16) : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? accent.withValues(alpha: 0.44) : Colors.transparent, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading, const SizedBox(width: 5),
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(selected ? s.inkPrimary : s.inkSecondary, size: 11.4, weight: selected ? FontWeight.w700 : FontWeight.w500)),
            ),
            const SizedBox(width: 4),
            Text('$count', style: SkyIslandTokens.monoStyle(selected ? accent : s.inkMuted, size: 10.6, weight: FontWeight.w700)),
          ],
        ),
      ),
    ),
  );

  Widget _buildIconAction({required Key key, required IconData icon, required Color color, required VoidCallback onTap, Color? fill}) =>
      GestureDetector(
        key: key, behavior: HitTestBehavior.opaque, onTap: onTap,
        child: Container(
          width: 30, height: 30, alignment: Alignment.center,
          decoration: fill == null ? null : BoxDecoration(shape: BoxShape.circle, color: fill),
          child: Icon(icon, size: 17, color: color),
        ),
      );

  Widget _buildHeader(PolyglotSurfaceTheme s, bool isDark, SingularityDeckTab tab, int bhCount, int kbCount) {
    final searchActive = _searchExpanded || _searchQuery.trim().isNotEmpty;
    return Padding(
      key: const ValueKey<String>('deck-compact-header'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  color: s.slipSurface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: s.hairlineBorder.withValues(alpha: 0.78), width: 0.85),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildTabPill(
                      key: const ValueKey<String>('deck-tab-black-hole'),
                      selected: tab == SingularityDeckTab.blackHole, accent: s.accent, s: s,
                      leading: Container(
                        width: 9, height: 9,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isDark ? const Color(0xFF030305) : s.inkPrimary,
                          border: Border.all(color: s.accent, width: 1.15),
                        ),
                      ),
                      label: 'Black Hole', count: bhCount, onTap: () => _selectTab(SingularityDeckTab.blackHole),
                    ),
                    const SizedBox(width: 2),
                    _buildTabPill(
                      key: const ValueKey<String>('deck-tab-kb'),
                      selected: tab == SingularityDeckTab.knowledge, accent: _kbGold, s: s,
                      leading: Icon(Icons.star_rounded, size: 12, color: tab == SingularityDeckTab.knowledge ? _kbGold : s.inkMuted),
                      label: 'KB', count: kbCount, onTap: () => _selectTab(SingularityDeckTab.knowledge),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          _buildIconAction(
            key: const ValueKey<String>('deck-search-toggle'),
            icon: Icons.search_rounded, color: searchActive ? s.accent : s.inkMuted,
            fill: searchActive ? s.accent.withValues(alpha: 0.16) : null, onTap: _toggleSearch,
          ),
          const SizedBox(width: 2),
          _buildIconAction(key: const ValueKey<String>('deck-close'), icon: Icons.close_rounded, color: s.inkMuted, onTap: widget.onClose),
        ],
      ),
    );
  }

  Widget _buildSearchBar(PolyglotSurfaceTheme s) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: s.hairlineBorder.withValues(alpha: 0.8)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: SizedBox(
        height: 34,
        child: TextField(
          key: const ValueKey<String>('deck-search-input'),
          controller: _searchController,
          textInputAction: TextInputAction.search,
          style: PolyglotTypography.body(s.inkPrimary, size: 12.4),
          decoration: InputDecoration(
            hintText: _effectiveTab == SingularityDeckTab.knowledge ? 'Search notes or #tags…' : 'Filter Black Hole…',
            hintStyle: PolyglotTypography.body(s.inkMuted, size: 11.8),
            prefixIcon: Icon(Icons.search_rounded, size: 15, color: s.inkMuted),
            prefixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            suffixIcon: _searchQuery.isEmpty ? null : GestureDetector(
              key: const ValueKey<String>('deck-search-clear'),
              behavior: HitTestBehavior.opaque,
              onTap: () { _searchController.clear(); setState(() => _searchQuery = ''); },
              child: Icon(Icons.close_rounded, size: 14, color: s.inkMuted),
            ),
            suffixIconConstraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            isDense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            filled: true, fillColor: s.slipSurface,
            border: border, enabledBorder: border,
            focusedBorder: border.copyWith(borderSide: BorderSide(color: s.accent.withValues(alpha: 0.65))),
          ),
          onChanged: (v) => setState(() => _searchQuery = v),
        ),
      ),
    );
  }

  Widget _buildBannerRow({required Key key, required Color accent, required String message, IconData? icon, VoidCallback? onUndo}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: Container(
          key: key,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.13),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: accent.withValues(alpha: 0.40), width: 0.85),
          ),
          child: Row(
            children: [
              if (icon != null) ...[Icon(icon, size: 13, color: accent), const SizedBox(width: 6)],
              Expanded(
                child: Text(message, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(widget.surface.inkPrimary, size: 11.2, weight: FontWeight.w600)),
              ),
              if (onUndo != null) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  key: const ValueKey<String>('deck-undo-action'),
                  behavior: HitTestBehavior.opaque, onTap: onUndo,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Text('Undo', style: SkyIslandTokens.monoStyle(accent, size: 11.0, weight: FontWeight.w700)),
                  ),
                ),
              ],
            ],
          ),
        ),
      );

  Widget _buildEmpty(Key key, String text, PolyglotSurfaceTheme s) => Padding(
    key: key, padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
    child: Text(text, textAlign: TextAlign.center, style: PolyglotTypography.body(s.inkMuted, size: 12.0)),
  );

  Widget _buildCardBody({
    required PolyglotSurfaceTheme s,
    required String title,
    required String preview,
    int previewMaxLines = 2,
    Widget? leading,
    Widget? trailing,
    Widget? footer,
    List<Widget> extra = const <Widget>[],
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          if (leading != null) ...[leading, const SizedBox(width: 6)],
          Expanded(
            child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(s.inkPrimary, size: 12.6, weight: FontWeight.w600)),
          ),
          if (trailing != null) ...[const SizedBox(width: 6), trailing],
        ],
      ),
      if (preview.isNotEmpty) ...[
        const SizedBox(height: 3),
        Text(preview, maxLines: previewMaxLines, overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.body(s.inkSecondary, size: 11.4)),
      ],
      if (footer != null) ...[const SizedBox(height: 4), footer],
      ...extra,
    ],
  );

  Widget _buildBlackHoleList(List<SingularityCollectedEntry> entries, PolyglotSurfaceTheme s, bool isDark) {
    if (entries.isEmpty) {
      return _buildEmpty(
        const ValueKey<String>('deck-black-hole-empty'),
        _searchQuery.trim().isNotEmpty
            ? 'No items match "${_searchQuery.trim()}".'
            : (widget.floatingCount > 0 ? '${widget.floatingCount} floating on canvas' : 'Black Hole is empty'),
        s,
      );
    }
    if (_searchQuery.trim().isEmpty && entries.length >= 2 && widget.onReorderEntry != null) {
      return Flexible(
        child: ReorderableListView.builder(
          key: const ValueKey<String>('singularity-deck-list'),
          shrinkWrap: true, buildDefaultDragHandles: false,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          itemCount: entries.length,
          onReorderStart: (_) => unawaited(HapticFeedback.mediumImpact()),
          onReorderItem: _handleReorderItem,
          proxyDecorator: (child, _, _) => Material(
            color: Colors.transparent, elevation: 6,
            shadowColor: Colors.black.withValues(alpha: isDark ? 0.55 : 0.18),
            borderRadius: BorderRadius.circular(13), child: child,
          ),
          itemBuilder: (_, i) => Padding(
            key: ValueKey<String>('deck-reorder-slot-${entries[i].id}'),
            padding: EdgeInsets.only(bottom: i == entries.length - 1 ? 0 : 7),
            child: _FastReorderDragStartListener(
              index: i, delay: const Duration(milliseconds: 200),
              child: _buildBlackHoleCard(entries[i], s, isDark),
            ),
          ),
        ),
      );
    }
    return Flexible(
      child: ListView.separated(
        key: const ValueKey<String>('singularity-deck-list'),
        shrinkWrap: true, padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        itemCount: entries.length, separatorBuilder: (_, _) => const SizedBox(height: 7),
        itemBuilder: (_, i) => _buildBlackHoleCard(entries[i], s, isDark),
      ),
    );
  }

  Widget _buildBlackHoleCard(SingularityCollectedEntry entry, PolyglotSurfaceTheme s, bool isDark) {
    final danger = SkyIslandPalette.of(context).dangerAccent;
    final expanded = _expandedEntryIds.contains(entry.id);
    final accent = accentForWorkspaceKind(entry.kind, warmAccent: s.accent, focusAccent: s.accentSecondary, isDark: isDark);
    final isCross = widget.currentSessionId.isNotEmpty &&
        entry.head.sessionId.isNotEmpty && entry.head.sessionId != widget.currentSessionId;
    final title = WorkspaceCardItem.stripMarkdownForPreview(entry.title, maxRunes: 64);
    final preview = WorkspaceCardItem.stripMarkdownForPreview(
      expanded && entry.head.fullText.isNotEmpty ? entry.head.fullText : (entry.preview.isNotEmpty ? entry.preview : entry.head.fullText),
      maxRunes: expanded ? 420 : 140,
    );
    final meta = <String>[
      if (isCross && entry.head.sessionTitle.isNotEmpty) entry.head.sessionTitle,
      if (entry.voiceDurationLabel != null) entry.voiceDurationLabel!,
    ];
    return _IsomorphicDeckCard(
      key: ValueKey<String>('deck-card-${entry.id}'),
      surface: s, isDark: isDark,
      upCue: ('Float', s.accent, 'Eject to Sky Islands'),
      downCue: ('Quote', s.accentSecondary, 'Quote to composer'),
      rightCue: ('Save to KB', _kbGold, 'Save to KB'),
      leftCue: ('Remove', danger, 'Remove from Black Hole'),
      onTap: () => _handleBlackHoleTap(entry),
      onSwipeUp: () { unawaited(HapticFeedback.mediumImpact()); widget.onEjectViaWhiteHole(entry); },
      onSwipeDown: () {
        unawaited(HapticFeedback.selectionClick());
        widget.onQuoteCards(List<WorkspaceCardItem>.of(entry.members));
        widget.onClose();
      },
      onSwipeRight: (widget.onSaveEntryToKb != null || widget.knowledgeService != null)
          ? () => unawaited(_handleSaveEntryToKb(entry)) : null,
      onSwipeLeft: widget.onRemoveEntry != null ? () => _handleRemoveEntry(entry) : null,
      child: _buildCardBody(
        s: s,
        title: title.isNotEmpty ? title : entry.title,
        preview: preview,
        previewMaxLines: expanded ? 6 : 2,
        leading: Icon(entry.isGroup ? Icons.layers_rounded : iconForWorkspaceKind(entry.kind), size: 13, color: entry.isGroup ? s.accent : accent),
        trailing: entry.isGroup ? Text('×${entry.groupSize}', style: SkyIslandTokens.monoStyle(s.accent, size: 10.0, weight: FontWeight.w700)) : null,
        footer: meta.isEmpty ? null : Text(meta.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: SkyIslandTokens.monoStyle(s.inkMuted, size: 9.8)),
        extra: <Widget>[
          if (expanded && entry.isGroup)
            for (final m in entry.members.skip(1))
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  children: [
                    Icon(iconForWorkspaceKind(m.kind), size: 10.5, color: s.inkMuted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(WorkspaceCardItem.stripMarkdownForPreview(m.title, maxRunes: 64),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: PolyglotTypography.body(s.inkMuted, size: 11.0)),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildKbList(List<KnowledgeCard> cards, PolyglotSurfaceTheme s, bool isDark) {
    if (cards.isEmpty) {
      return _buildEmpty(
        const ValueKey<String>('deck-kb-empty'),
        _searchQuery.trim().isNotEmpty ? 'No notes match "${_searchQuery.trim()}".' : 'No saved notes in scope yet',
        s,
      );
    }
    return Flexible(
      child: ListView.separated(
        key: const ValueKey<String>('singularity-kb-list'),
        shrinkWrap: true, padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        itemCount: cards.length, separatorBuilder: (_, _) => const SizedBox(height: 7),
        itemBuilder: (_, i) => _buildKbCard(cards[i], s, isDark),
      ),
    );
  }

  Widget _buildKbCard(KnowledgeCard card, PolyglotSurfaceTheme s, bool isDark) {
    final danger = SkyIslandPalette.of(context).dangerAccent;
    final kb = widget.knowledgeService;
    final folder = (kb != null && (card.folderId?.trim().isNotEmpty ?? false)) ? kb.getFolder(card.folderId!) : null;
    final isolated = folder?.policy.scope == FolderScope.isolated;
    final title = WorkspaceCardItem.stripMarkdownForPreview(card.title, maxRunes: 64);
    final preview = WorkspaceCardItem.stripMarkdownForPreview(card.summary, maxRunes: 140);
    final tags = <String>[if (kb != null) for (final t in card.topicTags.take(2)) '#${displayKnowledgeTagName(kb, t)}'];
    return _IsomorphicDeckCard(
      key: ValueKey<String>('deck-kb-card-${card.id}'),
      surface: s, isDark: isDark,
      borderOverride: isolated ? danger.withValues(alpha: 0.42) : null,
      upCue: ('Float', _kbGold, 'Eject to Sky Islands'),
      downCue: ('Quote', s.accentSecondary, 'Quote to composer'),
      rightCue: (card.userPinned ? 'Unpin' : 'Pin', _kbGold, card.userPinned ? 'Unpin note' : 'Pin note'),
      leftCue: ('Archive', danger, 'Archive note'),
      onTap: widget.onInspectKnowledgeCard == null ? null : () => widget.onInspectKnowledgeCard!(card),
      onSwipeUp: widget.onLaunchKnowledgeCard == null ? null : () {
        unawaited(HapticFeedback.mediumImpact());
        widget.onLaunchKnowledgeCard!(card);
        widget.onClose();
      },
      onSwipeDown: () => _handleQuoteKbCard(card),
      onSwipeRight: (widget.onTogglePinKnowledgeCard != null || kb != null) ? () => unawaited(_handleTogglePin(card)) : null,
      onSwipeLeft: (widget.onArchiveKnowledgeCard != null || kb != null) ? () => unawaited(_handleArchiveCard(card)) : null,
      child: _buildCardBody(
        s: s,
        title: title.isNotEmpty ? title : card.title,
        preview: preview,
        leading: card.isMoc ? Icon(Icons.star_rounded, key: ValueKey<String>('deck-kb-star-${card.id}'), size: 12.5, color: _kbGold) : null,
        trailing: card.userPinned ? Icon(Icons.push_pin_rounded, key: ValueKey<String>('deck-kb-pin-${card.id}'), size: 11.5, color: _kbGold) : null,
        footer: (folder == null && tags.isEmpty) ? null : Row(
          children: [
            if (folder != null) ...[
              Icon(isolated ? Icons.lock_outline_rounded : Icons.folder_outlined, size: 10.5, color: isolated ? danger : s.inkMuted),
              const SizedBox(width: 3),
              Flexible(
                child: Text(folder.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(isolated ? danger : s.inkMuted, size: 9.8)),
              ),
              if (tags.isNotEmpty) const SizedBox(width: 6),
            ],
            if (tags.isNotEmpty)
              Expanded(
                child: Text(tags.join(' '), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: SkyIslandTokens.monoStyle(s.inkMuted, size: 9.8)),
              ),
          ],
        ),
      ),
    );
  }
}

final class _FastReorderDragStartListener extends ReorderableDragStartListener {
  const _FastReorderDragStartListener({required super.child, required super.index, required this.delay});
  final Duration delay;
  @override
  MultiDragGestureRecognizer createRecognizer() => DelayedMultiDragGestureRecognizer(delay: delay, debugOwner: this);
}

typedef _DeckCueSpec = (String label, Color color, String semanticsLabel);
enum _DeckSwipeAxis { none, horizontal, vertical }

final class _IsomorphicDeckCard extends StatefulWidget {
  const _IsomorphicDeckCard({
    super.key,
    required this.surface,
    required this.isDark,
    required this.upCue,
    required this.downCue,
    required this.rightCue,
    required this.leftCue,
    required this.child,
    this.borderOverride,
    this.onTap,
    this.onSwipeUp,
    this.onSwipeDown,
    this.onSwipeRight,
    this.onSwipeLeft,
  });

  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final Color? borderOverride;
  final _DeckCueSpec upCue, downCue, rightCue, leftCue;
  final VoidCallback? onTap, onSwipeUp, onSwipeDown, onSwipeRight, onSwipeLeft;
  final Widget child;

  @override
  State<_IsomorphicDeckCard> createState() => _IsomorphicDeckCardState();
}

final class _IsomorphicDeckCardState extends State<_IsomorphicDeckCard> with SingleTickerProviderStateMixin {
  static const double _kHThreshold = 52.0, _kHVelocity = 400.0, _kVThreshold = 40.0, _kVVelocity = 340.0;

  late final AnimationController _rebound;
  _DeckSwipeAxis _axis = _DeckSwipeAxis.none;
  Offset _drag = Offset.zero, _reboundStart = Offset.zero;
  int _reboundSeq = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _rebound = AnimationController.unbounded(vsync: this, value: 0.0)..addListener(_onTick);
  }

  @override
  void dispose() { _rebound..removeListener(_onTick)..dispose(); super.dispose(); }

  void _onTick() { if (mounted) setState(() => _drag = _reboundStart * _rebound.value.clamp(0.0, 1.2)); }

  void _begin(_DeckSwipeAxis axis) {
    _reboundSeq++;
    if (_rebound.isAnimating) _rebound.stop();
    _axis = axis; _drag = Offset.zero; _armed = false;
  }

  void _updateDrag(double delta, {required bool horizontal}) {
    if (_axis != (horizontal ? _DeckSwipeAxis.horizontal : _DeckSwipeAxis.vertical)) return;
    final next = ((horizontal ? _drag.dx : _drag.dy) + delta).clamp(horizontal ? -140.0 : -110.0, horizontal ? 140.0 : 110.0);
    final enabled = horizontal
        ? (next >= 0 ? widget.onSwipeRight != null : widget.onSwipeLeft != null)
        : (next < 0 ? widget.onSwipeUp != null : widget.onSwipeDown != null);
    final nextArmed = enabled && next.abs() >= (horizontal ? _kHThreshold : _kVThreshold);
    if (nextArmed != _armed) { _armed = nextArmed; unawaited(HapticFeedback.selectionClick()); }
    setState(() => _drag = horizontal ? Offset(next.toDouble(), 0.0) : Offset(0.0, next.toDouble()));
  }

  void _endDrag(double velocity, {required bool horizontal}) {
    if (_axis != (horizontal ? _DeckSwipeAxis.horizontal : _DeckSwipeAxis.vertical)) return;
    final d = horizontal ? _drag.dx : _drag.dy;
    final thr = horizontal ? _kHThreshold : _kVThreshold;
    final vel = horizontal ? _kHVelocity : _kVVelocity;
    _axis = _DeckSwipeAxis.none; _armed = false;
    final posCb = horizontal ? widget.onSwipeRight : widget.onSwipeDown;
    final negCb = horizontal ? widget.onSwipeLeft : widget.onSwipeUp;
    if (posCb != null && (d >= thr || (velocity >= vel && d >= 10.0))) { setState(() => _drag = Offset.zero); return posCb(); }
    if (negCb != null && (d <= -thr || (velocity <= -vel && d <= -10.0))) { setState(() => _drag = Offset.zero); return negCb(); }
    _startRebound();
  }

  void _cancelDrag() { _axis = _DeckSwipeAxis.none; _armed = false; _startRebound(); }

  void _startRebound() {
    if (_drag.distance < 0.5 || MediaQuery.disableAnimationsOf(context)) {
      if (_drag != Offset.zero) setState(() => _drag = Offset.zero);
      return;
    }
    _reboundStart = _drag;
    final seq = ++_reboundSeq;
    _rebound..stop()..value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0, end: 0.0, velocity: -2.0,
      spring: SkyIslandTokens.springBuoyantSettle, tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(_rebound.animateWith(sim).whenComplete(() {
      if (!mounted || seq != _reboundSeq) return;
      _rebound.value = 0.0;
      if (_drag != Offset.zero) setState(() => _drag = Offset.zero);
    }));
  }

  _DeckCueSpec? _activeCue() {
    if (_drag.dx.abs() >= 14.0 && _drag.dx.abs() >= _drag.dy.abs()) {
      return _drag.dx > 0 ? (widget.onSwipeRight != null ? widget.rightCue : null) : (widget.onSwipeLeft != null ? widget.leftCue : null);
    }
    if (_drag.dy.abs() >= 12.0 && _drag.dy.abs() > _drag.dx.abs()) {
      return _drag.dy < 0 ? (widget.onSwipeUp != null ? widget.upCue : null) : (widget.onSwipeDown != null ? widget.downCue : null);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.surface;
    final cue = _activeCue();
    final dx = _drag.dx.sign * LiquidSpringPhysics.rubberBand(_drag.dx.abs(), maxPull: 62.0, resistance: 54.0);
    final dy = _drag.dy.sign * LiquidSpringPhysics.rubberBand(_drag.dy.abs(), maxPull: 40.0, resistance: 38.0);
    final borderColor = cue != null
        ? cue.$2.withValues(alpha: _armed ? 0.88 : 0.45)
        : (widget.borderOverride ?? s.hairlineBorder.withValues(alpha: widget.isDark ? 0.65 : 0.85));
    final actions = <CustomSemanticsAction, VoidCallback>{
      if (widget.onSwipeUp != null) CustomSemanticsAction(label: widget.upCue.$3): widget.onSwipeUp!,
      if (widget.onSwipeDown != null) CustomSemanticsAction(label: widget.downCue.$3): widget.onSwipeDown!,
      if (widget.onSwipeRight != null) CustomSemanticsAction(label: widget.rightCue.$3): widget.onSwipeRight!,
      if (widget.onSwipeLeft != null) CustomSemanticsAction(label: widget.leftCue.$3): widget.onSwipeLeft!,
    };
    final box = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cue != null ? Color.alphaBlend(cue.$2.withValues(alpha: _armed ? 0.14 : 0.06), s.slipSurface) : s.slipSurface,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: borderColor, width: _armed ? 1.25 : 0.85),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (cue != null)
            Positioned(
              right: 0, top: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
                decoration: BoxDecoration(
                  color: cue.$2.withValues(alpha: _armed ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: cue.$2.withValues(alpha: _armed ? 0.72 : 0.36), width: 0.75),
                ),
                child: Text(cue.$1, style: SkyIslandTokens.monoStyle(cue.$2, size: 9.2, weight: FontWeight.w700)),
              ),
            ),
        ],
      ),
    );
    final body = (dx == 0.0 && dy == 0.0) ? box : Transform.translate(
      offset: Offset(dx, dy),
      child: Transform.rotate(
        angle: (dx / 380.0).clamp(-0.06, 0.06),
        child: Transform.scale(scale: 1.0 - math.min(0.03, _drag.distance / 1400.0), child: box),
      ),
    );
    final hasH = widget.onSwipeLeft != null || widget.onSwipeRight != null;
    final hasV = widget.onSwipeUp != null || widget.onSwipeDown != null;

    return Semantics(
      customSemanticsActions: actions.isEmpty ? null : actions,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onHorizontalDragStart: hasH ? (_) => _begin(_DeckSwipeAxis.horizontal) : null,
        onHorizontalDragUpdate: hasH ? (d) => _updateDrag(d.delta.dx, horizontal: true) : null,
        onHorizontalDragEnd: hasH ? (d) => _endDrag(d.primaryVelocity ?? 0.0, horizontal: true) : null,
        onHorizontalDragCancel: hasH ? _cancelDrag : null,
        onVerticalDragStart: hasV ? (_) => _begin(_DeckSwipeAxis.vertical) : null,
        onVerticalDragUpdate: hasV ? (d) => _updateDrag(d.delta.dy, horizontal: false) : null,
        onVerticalDragEnd: hasV ? (d) => _endDrag(d.primaryVelocity ?? 0.0, horizontal: false) : null,
        onVerticalDragCancel: hasV ? _cancelDrag : null,
        child: body,
      ),
    );
  }
}
