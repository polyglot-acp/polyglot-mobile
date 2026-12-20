import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_controller.dart';
import 'widgets/aerospace_controls.dart';
import 'widgets/approval_sheet_card.dart';
import 'widgets/code_quick_bar.dart';
import 'widgets/transcript_entry_card.dart';

/// Display row inside the bottom-anchored mobile transcript list.
sealed class _TranscriptRow {
  const _TranscriptRow();
}

final class _SingleEntryRow extends _TranscriptRow {
  const _SingleEntryRow(this.entry);
  final HubRemoteTranscriptEntry entry;
}

final class _ActivityGroupRow extends _TranscriptRow {
  const _ActivityGroupRow(this.entries);
  final List<HubRemoteTranscriptEntry> entries;
}

/// Full-screen Aerospace streaming session screen for Polyglot PDA.
final class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
  });

  final PdaController controller;
  final String nodeId;
  final String sessionId;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

final class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _composerController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _composerFocusNode = FocusNode();

  bool _atBottom = true;
  bool _sending = false;
  bool _composerFocused = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _composerFocusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _composerFocusNode.removeListener(_onFocusChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _composerController.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_composerFocusNode.hasFocus != _composerFocused) {
      setState(() => _composerFocused = _composerFocusNode.hasFocus);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    // ListView is reverse: true, so offset 0 is the latest message at bottom.
    final nearBottom = _scrollController.offset < 72;
    if (nearBottom != _atBottom) {
      setState(() => _atBottom = nearBottom);
    }
  }

  void _scrollToBottom({bool animated = true}) {
    if (!_scrollController.hasClients) return;
    if (animated) {
      unawaited(
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _handleSend() async {
    final text = _composerController.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.controller.sendMessage(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        rawInput: text,
      );
      if (mounted) {
        _composerController.clear();
        _scrollToBottom();
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Send failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _handleCompact() async {
    try {
      await widget.controller.sendMessage(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        rawInput: '/compact',
      );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Compaction failed: $err')),
        );
      }
    }
  }

  void _insertToken(String token) {
    final value = _composerController.value;
    final sel = value.selection;
    final start = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    final nextText = value.text.replaceRange(start, end, token);
    final caretOffset = token == '{}' || token == '[]'
        ? start + 1
        : token == '```\n\n```'
        ? start + 4
        : start + token.length;
    _composerController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: caretOffset),
    );
    _composerFocusNode.requestFocus();
  }

  static bool _isActivityStep(HubRemoteTranscriptEntry entry) =>
      entry.type == 'thought' ||
      entry.type == 'agent_thought' ||
      entry.type == 'tool_call';

  static List<_TranscriptRow> _groupEntries(
    List<HubRemoteTranscriptEntry> entries,
  ) {
    final rows = <_TranscriptRow>[];
    final pendingSteps = <HubRemoteTranscriptEntry>[];

    void flushSteps() {
      if (pendingSteps.isEmpty) return;
      rows.add(
        _ActivityGroupRow(
          List<HubRemoteTranscriptEntry>.unmodifiable(pendingSteps),
        ),
      );
      pendingSteps.clear();
    }

    for (final entry in entries) {
      if (_isActivityStep(entry)) {
        pendingSteps.add(entry);
      } else {
        flushSteps();
        rows.add(_SingleEntryRow(entry));
      }
    }
    flushSteps();
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final colors = context.colors;
        final mirror = widget.controller.mirrorFor(
          widget.nodeId,
          widget.sessionId,
        );
        final header = mirror?.header;
        final node = widget.controller.nodeById(widget.nodeId);
        final title = (header?.title.trim().isNotEmpty ?? false)
            ? header!.title.trim()
            : 'Remote Session';
        final status = mirror?.status ?? 'idle';
        final isRunning = status == 'running' || status == 'connecting';
        final pendingApprovals =
            mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
        final entries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
        final rows = _groupEntries(entries);
        final hasLoadMore = mirror?.hasMoreBefore ?? false;

        // Prioritize model name first so narrow mobile AppBars never clip it.
        final subtitleParts = <String>[
          if (header?.currentModelLabel != null &&
              header!.currentModelLabel!.isNotEmpty)
            header.currentModelLabel!
          else if (header?.agentId.isNotEmpty ?? false)
            header!.agentId,
          if (node != null && node.name.isNotEmpty) node.name,
        ];

        final showQuickBar =
            _composerFocused || MediaQuery.viewInsetsOf(context).bottom > 80;

        return Scaffold(
          backgroundColor: colors.bgCanvas,
          appBar: AppBar(
            backgroundColor: colors.bgCanvas,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 15,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    StatusDot(
                      color: pendingApprovals.isNotEmpty
                          ? colors.accentPrimary
                          : isRunning
                          ? colors.accentSecondary
                          : colors.statusOk,
                      size: 5.5,
                      pulsing: isRunning || pendingApprovals.isNotEmpty,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        subtitleParts.isEmpty
                            ? status
                            : subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              if (mirror != null && mirror.configOptions.isNotEmpty)
                IconButton(
                  tooltip: 'Session options',
                  icon: Icon(
                    Icons.tune_rounded,
                    size: 20,
                    color: colors.textSecondary,
                  ),
                  onPressed: () =>
                      _showConfigOptionsSheet(context, mirror.configOptions),
                ),
              IconButton(
                tooltip: 'Resync session',
                icon: Icon(
                  Icons.sync_rounded,
                  size: 20,
                  color: colors.textSecondary,
                ),
                onPressed: () => unawaited(
                  widget.controller.forceResyncSession(
                    widget.nodeId,
                    widget.sessionId,
                  ),
                ),
              ),
              const SizedBox(width: 2),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(1),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle,
              ),
            ),
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => FocusScope.of(context).unfocus(),
                    child: Stack(
                      children: [
                        if (rows.isEmpty)
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: (mirror == null ||
                                      (mirror.lastSeq == 0 &&
                                          (mirror.header?.entryCount ?? 0) > 0))
                                  ? Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: colors.accentPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Text(
                                          'Loading transcript…',
                                          style: PolyglotTypography.uiLabel(
                                            colors.textMuted,
                                            size: 12.5,
                                          ),
                                        ),
                                      ],
                                    )
                                  : Text(
                                      mirror.isSubscribed
                                          ? 'Send a prompt, /compact, or !command to get started.'
                                          : 'Subscribing to remote session…',
                                      textAlign: TextAlign.center,
                                      style: PolyglotTypography.body(
                                        colors.textMuted,
                                        size: 14,
                                      ),
                                    ),
                            ),
                          )
                        else
                          ListView.builder(
                            controller: _scrollController,
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                            itemCount: rows.length + (hasLoadMore ? 1 : 0),
                            itemBuilder: (context, reverseIndex) {
                              if (hasLoadMore && reverseIndex == rows.length) {
                                return _buildLoadEarlierButton(
                                  context,
                                  mirror!,
                                );
                              }
                              final row = rows[rows.length - 1 - reverseIndex];
                              return switch (row) {
                                _SingleEntryRow(:final entry) =>
                                  TranscriptEntryCard(
                                    key: ValueKey(entry.id),
                                    entry: entry,
                                  ),
                                _ActivityGroupRow(:final entries) =>
                                  ActivityStepGroupCard(
                                    key: ValueKey(
                                      'grp_${entries.first.id}_${entries.length}',
                                    ),
                                    entries: entries,
                                  ),
                              };
                            },
                          ),
                        if (!_atBottom && rows.isNotEmpty)
                          Positioned(
                            right: 14,
                            bottom: 12,
                            child: FloatingActionButton.small(
                              elevation: 2,
                              backgroundColor: colors.bgElevated,
                              foregroundColor: colors.textPrimary,
                              shape: CircleBorder(
                                side: BorderSide(color: colors.borderStrong),
                              ),
                              onPressed: () {
                                setState(() => _atBottom = true);
                                _scrollToBottom();
                              },
                              child: const Icon(
                                Icons.arrow_downward_rounded,
                                size: 18,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (pendingApprovals.isNotEmpty)
                  ApprovalSheetCard(
                    request: pendingApprovals.first,
                    pendingCount: pendingApprovals.length,
                    onDecide: (outcome) {
                      final err = widget.controller.decideApproval(
                        request: pendingApprovals.first,
                        outcome: outcome,
                      );
                      if (err != null && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Approval failed: $err')),
                        );
                      }
                    },
                  ),
                AnimatedSize(
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: showQuickBar
                      ? CodeQuickBar(
                          onInsertToken: _insertToken,
                          onCompact: () => unawaited(_handleCompact()),
                        )
                      : const SizedBox.shrink(),
                ),
                _buildComposer(context, isRunning: isRunning),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildLoadEarlierButton(
    BuildContext context,
    RemoteSessionMirror mirror,
  ) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Center(
        child: OutlinedButton(
          onPressed: mirror.loadingMoreBefore
              ? null
              : () => unawaited(
                  widget.controller.loadOlderEntries(
                    widget.nodeId,
                    widget.sessionId,
                  ),
                ),
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.textSecondary,
            side: BorderSide(color: colors.borderSubtle),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          ),
          child: mirror.loadingMoreBefore
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.accentPrimary,
                  ),
                )
              : Text(
                  mirror.loadMoreError != null
                      ? 'Retry loading earlier messages'
                      : 'Load earlier messages',
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildComposer(BuildContext context, {required bool isRunning}) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: _composerFocused
                ? colors.accentPrimary.withValues(alpha: 0.75)
                : colors.borderSubtle,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _composerController,
                focusNode: _composerFocusNode,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                style: PolyglotTypography.body(
                  colors.textPrimary,
                  size: 14,
                ).copyWith(height: 1.45),
                decoration: InputDecoration(
                  hintText: 'Ask or type /compact, !cmd…',
                  hintStyle: PolyglotTypography.body(
                    colors.textMuted,
                    size: 13.5,
                  ).copyWith(height: 1.45),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 9),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
            if (isRunning) ...[
              const SizedBox(width: 4),
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: SizedBox(
                  width: 34,
                  height: 34,
                  child: IconButton(
                    tooltip: 'Stop turn',
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: colors.statusDanger.withValues(
                        alpha: 0.16,
                      ),
                      foregroundColor: colors.statusDanger,
                    ),
                    onPressed: () => widget.controller.cancelTurn(
                      widget.nodeId,
                      widget.sessionId,
                    ),
                    icon: const Icon(Icons.stop_rounded, size: 17),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: SizedBox(
                width: 34,
                height: 34,
                child: IconButton(
                  tooltip: 'Send',
                  padding: EdgeInsets.zero,
                  style: IconButton.styleFrom(
                    backgroundColor: colors.accentPrimary,
                    foregroundColor: colors.accentOnPrimary,
                  ),
                  onPressed: _sending ? null : _handleSend,
                  icon: _sending
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colors.accentOnPrimary,
                          ),
                        )
                      : const Icon(Icons.arrow_upward_rounded, size: 18),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showConfigOptionsSheet(
    BuildContext context,
    List<HubRemoteConfigOption> options,
  ) {
    final colors = context.colors;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: colors.bgElevated,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetCtx) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const AerospaceSheetHandle(),
                Text(
                  'Session Configuration',
                  style: PolyglotTypography.displayTitle(colors.textPrimary),
                ),
                const SizedBox(height: 16),
                for (final opt in options) ...[
                  Text(
                    opt.name,
                    style: PolyglotTypography.uiLabel(colors.textSecondary),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final choice in opt.options)
                        AerospacePillOption(
                          label: choice.name,
                          selected: choice.value == opt.currentValue,
                          onTap: () async {
                            Navigator.of(sheetCtx).pop();
                            try {
                              await widget.controller.setSessionConfig(
                                nodeId: widget.nodeId,
                                sessionId: widget.sessionId,
                                configId: opt.id,
                                value: choice.value,
                              );
                            } catch (err) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Failed to update ${opt.name}: $err',
                                    ),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
