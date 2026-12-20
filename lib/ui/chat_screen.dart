import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_controller.dart';
import 'widgets/approval_sheet_card.dart';
import 'widgets/code_quick_bar.dart';
import 'widgets/transcript_entry_card.dart';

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

  bool _stickToBottom = true;
  bool _sending = false;
  int _lastEntryCount = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    widget.controller.addListener(_onControllerUpdated);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerUpdated);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _composerController.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final nearBottom = (pos.maxScrollExtent - pos.pixels) < 72;
    if (nearBottom != _stickToBottom) {
      setState(() => _stickToBottom = nearBottom);
    }
  }

  void _onControllerUpdated() {
    final mirror = widget.controller.mirrorFor(widget.nodeId, widget.sessionId);
    final count = mirror?.entries.length ?? 0;
    final isStreaming =
        mirror?.entries.any((e) => e.isStreaming) ?? false;
    if ((count != _lastEntryCount || isStreaming) && _stickToBottom) {
      _lastEntryCount = count;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } else {
      _lastEntryCount = count;
    }
  }

  void _scrollToBottom({bool animated = false}) {
    if (!_scrollController.hasClients) return;
    final target = _scrollController.position.maxScrollExtent;
    if (animated) {
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  Future<void> _handleSend() async {
    final text = _composerController.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    _stickToBottom = true;
    try {
      await widget.controller.sendMessage(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        rawInput: text,
      );
      if (mounted) {
        _composerController.clear();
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
        final subtitleParts = <String>[
          if (node != null && node.name.isNotEmpty) node.name,
          if (header?.agentId.isNotEmpty ?? false) header!.agentId,
          if (header?.currentModelLabel != null &&
              header!.currentModelLabel!.isNotEmpty)
            header.currentModelLabel!,
        ];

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
                  icon: Icon(Icons.tune_rounded, color: colors.textSecondary),
                  onPressed: () =>
                      _showConfigOptionsSheet(context, mirror.configOptions),
                ),
              IconButton(
                tooltip: 'Resync session',
                icon: Icon(Icons.sync_rounded, color: colors.textSecondary),
                onPressed: () => unawaited(
                  widget.controller.forceResyncSession(
                    widget.nodeId,
                    widget.sessionId,
                  ),
                ),
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      if (entries.isEmpty)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              mirror?.isSubscribed == true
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
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
                          itemCount:
                              entries.length +
                              ((mirror?.hasMoreBefore ?? false) ? 1 : 0),
                          itemBuilder: (context, index) {
                            final hasLoadMore = mirror?.hasMoreBefore ?? false;
                            if (hasLoadMore && index == 0) {
                              return _buildLoadEarlierButton(context, mirror!);
                            }
                            final entryIndex = hasLoadMore ? index - 1 : index;
                            return TranscriptEntryCard(
                              key: ValueKey(entries[entryIndex].id),
                              entry: entries[entryIndex],
                            );
                          },
                        ),
                      if (!_stickToBottom && entries.isNotEmpty)
                        Positioned(
                          right: 14,
                          bottom: 12,
                          child: FloatingActionButton.small(
                            backgroundColor: colors.bgElevated,
                            foregroundColor: colors.textPrimary,
                            onPressed: () {
                              setState(() => _stickToBottom = true);
                              _scrollToBottom(animated: true);
                            },
                            child: const Icon(Icons.arrow_downward_rounded),
                          ),
                        ),
                    ],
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
                CodeQuickBar(
                  onInsertToken: _insertToken,
                  onCompact: () => unawaited(_handleCompact()),
                ),
                const SizedBox(height: 6),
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
      padding: const EdgeInsets.only(bottom: 10),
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
                ),
        ),
      ),
    );
  }

  Widget _buildComposer(BuildContext context, {required bool isRunning}) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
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
              style: PolyglotTypography.body(colors.textPrimary, size: 14.5),
              decoration: InputDecoration(
                hintText: 'Message, /compact, or !command…',
                hintStyle: PolyglotTypography.body(colors.textMuted, size: 14),
                filled: true,
                fillColor: colors.bgSubtle,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: colors.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: colors.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: colors.accentPrimary),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (isRunning) ...[
            SizedBox(
              width: 44,
              height: 44,
              child: IconButton.filledTonal(
                tooltip: 'Stop turn',
                style: IconButton.styleFrom(
                  backgroundColor: colors.statusDanger.withValues(alpha: 0.16),
                  foregroundColor: colors.statusDanger,
                ),
                onPressed: () => widget.controller.cancelTurn(
                  widget.nodeId,
                  widget.sessionId,
                ),
                icon: const Icon(Icons.stop_rounded, size: 20),
              ),
            ),
            const SizedBox(width: 6),
          ],
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton.filled(
              tooltip: 'Send',
              style: IconButton.styleFrom(
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
              ),
              onPressed: _sending ? null : _handleSend,
              icon: _sending
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.accentOnPrimary,
                      ),
                    )
                  : const Icon(Icons.arrow_upward_rounded, size: 20),
            ),
          ),
        ],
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
        backgroundColor: colors.bgElevated,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        builder: (sheetCtx) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Session Configuration',
                  style: PolyglotTypography.displayTitle(colors.textPrimary),
                ),
                const SizedBox(height: 14),
                for (final opt in options) ...[
                  Text(
                    opt.name,
                    style: PolyglotTypography.uiLabel(colors.textSecondary),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final choice in opt.options)
                        ChoiceChip(
                          label: Text(choice.name),
                          selected: choice.value == opt.currentValue,
                          selectedColor: colors.bgAccentSubtle,
                          onSelected: (_) async {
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
                  const SizedBox(height: 14),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
