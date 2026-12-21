import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_attachments.dart';
import '../state/pda_controller.dart';
import '../state/pda_session_mirror.dart';
import 'widgets/aerospace_controls.dart';
import 'widgets/approval_sheet_card.dart';
import 'widgets/code_quick_bar.dart';
import 'widgets/composer_attachments.dart';
import 'widgets/transcript_entry_card.dart';

/// Display row inside the bottom-anchored mobile transcript list.
final class _TranscriptRow {
  const _TranscriptRow({
    required this.entry,
    required this.showSpeakerHeader,
  });

  final HubRemoteTranscriptEntry entry;
  final bool showSpeakerHeader;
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

  static const String _kBypassPermissionsValue = 'bypass-permissions';

  bool _atBottom = true;
  bool _sending = false;
  bool _pickingAttachment = false;
  bool _composerFocused = false;
  String _dispatchMode = 'normal';
  final List<PdaPendingAttachment> _pendingAttachments =
      <PdaPendingAttachment>[];
  final Map<String, HubRelayCancellationToken> _uploadCancelTokens =
      <String, HubRelayCancellationToken>{};
  final Map<String, String> _optimisticConfigValues = <String, String>{};

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _composerFocusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    for (final token in _uploadCancelTokens.values) {
      token.cancel();
    }
    _uploadCancelTokens.clear();
    for (final item in _pendingAttachments) {
      final transferId = item.transferId;
      if (item.isUploading && transferId != null && transferId.isNotEmpty) {
        unawaited(
          widget.controller.abortRemoteAttachmentUpload(
            nodeId: widget.nodeId,
            transferId: transferId,
            reason: 'chat_screen_disposed',
          ),
        );
      }
    }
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

  Future<void> _handlePickAttachment({required bool isLocal}) async {
    if (_pickingAttachment || _sending) return;
    if (_pendingAttachments.length >= kMaxPendingAttachments) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Up to $kMaxPendingAttachments attachments per message.',
          ),
        ),
      );
      return;
    }

    final source = await showAttachmentSourceSheet(context, isLocal: isLocal);
    if (source == null || !mounted) return;

    setState(() => _pickingAttachment = true);
    try {
      final stagingDir = widget.controller.attachmentStagingDirFor(
        widget.nodeId,
        widget.sessionId,
      );
      final picker = widget.controller.attachmentPicker;
      final result = switch (source) {
        PdaAttachmentSource.photos => await picker.pickImages(
          stagingDir: stagingDir,
        ),
        PdaAttachmentSource.camera => await picker.capturePhoto(
          stagingDir: stagingDir,
        ),
        PdaAttachmentSource.files => await picker.pickFiles(
          stagingDir: stagingDir,
        ),
      };
      if (!mounted) return;

      final warnings = <String>[...result.skipped];
      final accepted = <PdaPendingAttachment>[];
      final remainingSlots = kMaxPendingAttachments - _pendingAttachments.length;

      for (final item in result.items) {
        if (accepted.length >= remainingSlots) {
          warnings.add(
            'Kept first $kMaxPendingAttachments attachments for this message.',
          );
          break;
        }
        if (isLocal) {
          accepted.add(item);
        } else {
          accepted.add(
            item.copyWith(
              transferId: generateHubTransferId(),
              uploadStatus: PdaAttachmentUploadStatus.uploading,
              uploadProgress: 0,
              clearUploadError: true,
            ),
          );
        }
      }

      if (accepted.isNotEmpty) {
        setState(() => _pendingAttachments.addAll(accepted));
        if (!isLocal) {
          for (final item in accepted) {
            unawaited(_uploadPendingAttachment(item));
          }
        }
      }
      if (warnings.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(warnings.join('\n'))),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Attachment failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pickingAttachment = false);
      }
    }
  }

  void _updatePendingAttachment(
    String id,
    PdaPendingAttachment Function(PdaPendingAttachment current) transform,
  ) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0 || !mounted) return;
    setState(() {
      _pendingAttachments[idx] = transform(_pendingAttachments[idx]);
    });
  }

  Future<void> _uploadPendingAttachment(PdaPendingAttachment item) async {
    final transferId = item.transferId ?? generateHubTransferId();
    final cancelToken = HubRelayCancellationToken();
    _uploadCancelTokens[item.id]?.cancel();
    _uploadCancelTokens[item.id] = cancelToken;

    try {
      final uploaded = await widget.controller.uploadAttachmentToRemoteNode(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        localPath: item.localPath,
        filename: item.displayName,
        mimeType: item.mimeType,
        transferId: transferId,
        cancelToken: cancelToken,
        onProgress: (percent) {
          if (cancelToken.isCancelled || !mounted) return;
          _updatePendingAttachment(
            item.id,
            (cur) => cur.copyWith(uploadProgress: percent.clamp(0, 100)),
          );
        },
      );
      if (cancelToken.isCancelled || !mounted) return;

      _updatePendingAttachment(
        item.id,
        (cur) => cur.copyWith(
          kind: uploaded.isImage ? 'image' : cur.kind,
          displayName: uploaded.displayName.isNotEmpty
              ? uploaded.displayName
              : cur.displayName,
          mimeType: (uploaded.mimeType != null && uploaded.mimeType!.isNotEmpty)
              ? uploaded.mimeType
              : cur.mimeType,
          byteSize: uploaded.byteSize > 0 ? uploaded.byteSize : cur.byteSize,
          remotePath: uploaded.resolvedPath,
          uploadStatus: PdaAttachmentUploadStatus.ready,
          uploadProgress: 100,
          clearUploadError: true,
        ),
      );
    } on HubRelayCancelledException {
      // User removed the attachment or left the screen.
    } catch (err) {
      if (cancelToken.isCancelled || !mounted) return;
      _updatePendingAttachment(
        item.id,
        (cur) => cur.copyWith(
          uploadStatus: PdaAttachmentUploadStatus.failed,
          uploadError: err.toString(),
        ),
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Upload failed (${item.displayName}): $err')),
      );
    } finally {
      if (identical(_uploadCancelTokens[item.id], cancelToken)) {
        _uploadCancelTokens.remove(item.id);
      }
    }
  }

  void _retryPendingAttachment(String id) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0) return;
    final next = _pendingAttachments[idx].copyWith(
      transferId: generateHubTransferId(),
      uploadStatus: PdaAttachmentUploadStatus.uploading,
      uploadProgress: 0,
      clearUploadError: true,
    );
    setState(() => _pendingAttachments[idx] = next);
    unawaited(_uploadPendingAttachment(next));
  }

  void _removePendingAttachment(String id) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0) return;
    final removed = _pendingAttachments[idx];
    _uploadCancelTokens.remove(id)?.cancel();
    setState(() {
      _pendingAttachments.removeAt(idx);
    });
    final transferId = removed.transferId;
    if (removed.isUploading && transferId != null && transferId.isNotEmpty) {
      unawaited(
        widget.controller.abortRemoteAttachmentUpload(
          nodeId: widget.nodeId,
          transferId: transferId,
          reason: 'user_removed_attachment',
        ),
      );
    }
  }

  Future<void> _handleSend() async {
    final text = _composerController.text.trim();
    if ((text.isEmpty && _pendingAttachments.isEmpty) || _sending) return;
    final resolved = widget.controller.resolveRunStatus(
      widget.nodeId,
      widget.sessionId,
    );
    final isLocal = widget.controller.isLocalNode(widget.nodeId);
    final prepared = prepareAttachmentsForWire(
      _pendingAttachments,
      isLocal: isLocal,
    );
    if (prepared.uploadingCount > 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Waiting for ${prepared.uploadingCount} attachment upload${prepared.uploadingCount == 1 ? '' : 's'} to finish…',
            ),
          ),
        );
      }
      return;
    }
    if (prepared.failedCount > 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Tap failed attachments to retry upload, or remove them before sending.',
            ),
          ),
        );
      }
      return;
    }
    if (text.isEmpty && prepared.wireAttachments.isEmpty) {
      return;
    }

    final effectiveDispatchMode = (resolved.isActive && isLocal)
        ? _dispatchMode
        : 'normal';
    setState(() => _sending = true);
    try {
      await widget.controller.sendMessage(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        rawInput: text,
        attachments: prepared.wireAttachments,
        dispatchMode: effectiveDispatchMode,
      );
      if (mounted) {
        _composerController.clear();
        setState(() {
          _pendingAttachments.clear();
          if (_dispatchMode != 'normal') {
            _dispatchMode = 'normal';
          }
        });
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

  Future<void> _handleQueueAction(String action, {String? itemId}) async {
    try {
      await widget.controller.controlPromptQueue(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        action: action,
        itemId: itemId,
      );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Queue action failed: $err')),
        );
      }
    }
  }

  static Color _statusColor(PolyglotColors colors, PdaRunPhase phase) =>
      switch (phase) {
        PdaRunPhase.error || PdaRunPhase.disconnected => colors.statusDanger,
        PdaRunPhase.needsApproval ||
        PdaRunPhase.queuePaused ||
        PdaRunPhase.steering => colors.accentPrimary,
        PdaRunPhase.connecting ||
        PdaRunPhase.syncing ||
        PdaRunPhase.thinking ||
        PdaRunPhase.working ||
        PdaRunPhase.talking => colors.accentSecondary,
        PdaRunPhase.idle => colors.statusOk,
      };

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

  static bool _isAssistantSideEntry(HubRemoteTranscriptEntry entry) =>
      entry.type == 'agent_message' ||
      entry.type == 'thought' ||
      entry.type == 'agent_thought' ||
      entry.type == 'tool_call';

  static List<_TranscriptRow> _buildRows(
    List<HubRemoteTranscriptEntry> entries,
  ) {
    final rows = <_TranscriptRow>[];
    var inAssistantTurn = false;
    for (final entry in entries) {
      if (_isAssistantSideEntry(entry)) {
        rows.add(
          _TranscriptRow(
            entry: entry,
            showSpeakerHeader: !inAssistantTurn,
          ),
        );
        inAssistantTurn = true;
      } else {
        inAssistantTurn = false;
        rows.add(_TranscriptRow(entry: entry, showSpeakerHeader: false));
      }
    }
    return rows;
  }

  static bool _isModelOption(HubRemoteConfigOption opt) =>
      opt.category == 'model' || opt.id == 'model';

  static bool _isThoughtOption(HubRemoteConfigOption opt) {
    final id = opt.id.toLowerCase();
    return opt.category == 'thought_level' ||
        id.contains('thought') ||
        id.contains('reason') ||
        id.contains('effort');
  }

  static bool _isModeOption(HubRemoteConfigOption opt) {
    if (_isModelOption(opt)) return false;
    final id = opt.id.toLowerCase();
    return opt.category == 'mode' ||
        id == 'mode' ||
        id == 'permission_mode' ||
        id.contains('permission');
  }

  static int _optionSortRank(HubRemoteConfigOption opt) {
    if (_isModelOption(opt)) return 0;
    if (_isThoughtOption(opt)) return 1;
    if (_isModeOption(opt)) return 2;
    return 3;
  }

  List<HubRemoteConfigOption> _effectiveConfigOptions(
    RemoteSessionMirror? mirror,
  ) {
    final raw = mirror?.configOptions ?? const <HubRemoteConfigOption>[];
    final headerIsBypass =
        mirror?.header?.currentModeId == _kBypassPermissionsValue;
    final result = <HubRemoteConfigOption>[];
    var hasMode = false;

    for (final opt in raw) {
      final optimistic = _optimisticConfigValues[opt.id];
      if (_isModeOption(opt)) {
        hasMode = true;
        final hasBypassChoice = opt.options.any(
          (c) => c.value == _kBypassPermissionsValue,
        );
        final choices = hasBypassChoice
            ? opt.options
            : <HubRemoteConfigChoice>[
                ...opt.options,
                const HubRemoteConfigChoice(
                  value: _kBypassPermissionsValue,
                  name: 'Bypass Permissions',
                  description:
                      'Auto-approve all permission requests in this session',
                ),
              ];
        final effectiveValue = optimistic ??
            (headerIsBypass ? _kBypassPermissionsValue : opt.currentValue);
        result.add(
          HubRemoteConfigOption(
            id: opt.id,
            name: opt.name,
            category: opt.category ?? 'mode',
            description: opt.description,
            currentValue: effectiveValue,
            options: choices,
          ),
        );
      } else {
        result.add(
          optimistic != null && optimistic != opt.currentValue
              ? HubRemoteConfigOption(
                  id: opt.id,
                  name: opt.name,
                  category: opt.category,
                  description: opt.description,
                  currentValue: optimistic,
                  options: opt.options,
                )
              : opt,
        );
      }
    }

    if (!hasMode) {
      final modeValue = _optimisticConfigValues['mode'] ??
          (headerIsBypass ? _kBypassPermissionsValue : 'default');
      result.add(
        HubRemoteConfigOption(
          id: 'mode',
          name: 'Permission',
          category: 'mode',
          currentValue: modeValue,
          options: const <HubRemoteConfigChoice>[
            HubRemoteConfigChoice(
              value: 'default',
              name: 'Ask Permissions',
              description: 'Prompt before risky tool calls',
            ),
            HubRemoteConfigChoice(
              value: _kBypassPermissionsValue,
              name: 'Bypass Permissions',
              description:
                  'Auto-approve all permission requests in this session',
            ),
          ],
        ),
      );
    }

    result.sort((a, b) => _optionSortRank(a).compareTo(_optionSortRank(b)));
    return result;
  }

  Future<void> _applyConfigOption(
    HubRemoteConfigOption opt,
    String value,
  ) async {
    setState(() => _optimisticConfigValues[opt.id] = value);
    try {
      await widget.controller.setSessionConfig(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        configId: opt.id,
        value: value,
      );
    } catch (err) {
      if (mounted) {
        setState(() => _optimisticConfigValues.remove(opt.id));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to update ${opt.name}: $err')),
        );
      }
    }
  }

  String _pillLabelForOption(HubRemoteConfigOption opt) {
    if (_isModeOption(opt) && opt.currentValue == _kBypassPermissionsValue) {
      return 'Bypass';
    }
    for (final choice in opt.options) {
      if (choice.value == opt.currentValue) {
        if (_isModeOption(opt) && choice.value == 'default') {
          return 'Ask';
        }
        return choice.name;
      }
    }
    return opt.currentValue.isNotEmpty ? opt.currentValue : opt.name;
  }

  IconData _pillIconForOption(HubRemoteConfigOption opt) {
    if (_isModelOption(opt)) return Icons.auto_awesome_outlined;
    if (_isThoughtOption(opt)) return Icons.psychology_alt_outlined;
    if (_isModeOption(opt)) {
      return opt.currentValue == _kBypassPermissionsValue
          ? Icons.bolt_rounded
          : Icons.shield_outlined;
    }
    return Icons.tune_rounded;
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
        final isLocal = widget.controller.isLocalNode(widget.nodeId);
        final title = (header?.title.trim().isNotEmpty ?? false)
            ? header!.title.trim()
            : 'Remote Session';
        final resolvedStatus = widget.controller.resolveRunStatus(
          widget.nodeId,
          widget.sessionId,
        );
        final runtimeState = widget.controller.runtimeStateFor(
          widget.nodeId,
          widget.sessionId,
        );
        final isRunning = resolvedStatus.isActive;
        final statusColor = _statusColor(colors, resolvedStatus.phase);
        final pendingApprovals =
            mirror?.pendingApprovals ?? const <HubRemoteApprovalRequest>[];
        final entries = mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
        final rows = _buildRows(entries);
        final hasLoadMore = mirror?.hasMoreBefore ?? false;
        final effectiveOptions = _effectiveConfigOptions(mirror);
        final fallbackSpeakerLabel =
            (header?.currentModelLabel != null &&
                header!.currentModelLabel!.isNotEmpty)
            ? header.currentModelLabel!
            : (header?.agentId.isNotEmpty ?? false ? header!.agentId : null);

        // Surface live non-idle phase first so narrow mobile AppBars always show
        // what the agent is doing right now, followed by model and node name.
        final subtitleParts = <String>[
          if (resolvedStatus.phase != PdaRunPhase.idle) resolvedStatus.label,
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
                      color: statusColor,
                      size: 5.5,
                      pulsing:
                          resolvedStatus.isActive ||
                          resolvedStatus.isSyncing ||
                          resolvedStatus.phase == PdaRunPhase.needsApproval,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        subtitleParts.isEmpty
                            ? resolvedStatus.label
                            : subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.monoBadge(
                          resolvedStatus.isAttention
                              ? statusColor
                              : colors.textMuted,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              if (effectiveOptions.isNotEmpty)
                IconButton(
                  tooltip: 'Session options',
                  icon: Icon(
                    Icons.tune_rounded,
                    size: 20,
                    color: colors.textSecondary,
                  ),
                  onPressed: () =>
                      _showConfigOptionsSheet(context, effectiveOptions),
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
                                          ? 'Choose model, effort, or permissions below and start typing.'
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
                              return TranscriptEntryCard(
                                key: ValueKey(row.entry.id),
                                entry: row.entry,
                                showSpeakerHeader: row.showSpeakerHeader,
                                fallbackSpeakerLabel: fallbackSpeakerLabel,
                                attachments: widget.controller.entryAttachments(
                                  widget.nodeId,
                                  widget.sessionId,
                                  row.entry.id,
                                ),
                              );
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
                if (pendingApprovals.isEmpty &&
                    (resolvedStatus.isActive ||
                        resolvedStatus.isSyncing ||
                        resolvedStatus.isAttention))
                  _buildLiveStatusBanner(
                    context,
                    resolvedStatus: resolvedStatus,
                    isLocal: isLocal,
                  ),
                if (runtimeState.hasQueuedWork)
                  _buildPromptQueueStrip(
                    context,
                    runtimeState: runtimeState,
                    isLocal: isLocal,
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
                _buildComposer(
                  context,
                  isRunning: isRunning,
                  isLocal: isLocal,
                  configOptions: effectiveOptions,
                ),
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

  Widget _buildLiveStatusBanner(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
    required bool isLocal,
  }) {
    final colors = context.colors;
    final tint = _statusColor(colors, resolvedStatus.phase);
    final detail = resolvedStatus.detail?.trim();

    return Container(
      key: const ValueKey<String>('chat-live-status-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        border: Border(
          top: BorderSide(color: tint.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          StatusDot(
            color: tint,
            size: 6,
            pulsing: resolvedStatus.isActive || resolvedStatus.isSyncing,
          ),
          const SizedBox(width: 7),
          Flexible(
            flex: detail != null && detail.isNotEmpty ? 0 : 1,
            child: Text(
              resolvedStatus.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(tint, size: 10.5),
            ),
          ),
          if (detail != null && detail.isNotEmpty) ...[
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '· $detail',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11,
                ),
              ),
            ),
          ] else
            const Spacer(),
          if (resolvedStatus.queuedCount > 0 &&
              resolvedStatus.phase != PdaRunPhase.queuePaused) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 1.5,
              ),
              decoration: BoxDecoration(
                color: colors.bgAccentSubtle,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '+${resolvedStatus.queuedCount} queued',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 9.5,
                ),
              ),
            ),
          ],
          if (resolvedStatus.phase == PdaRunPhase.disconnected)
            _buildBannerAction(
              label: 'Resync',
              color: colors.accentPrimary,
              onTap: () => unawaited(
                widget.controller.forceResyncSession(
                  widget.nodeId,
                  widget.sessionId,
                ),
              ),
            )
          else if (resolvedStatus.phase == PdaRunPhase.queuePaused && isLocal)
            _buildBannerAction(
              label: 'Resume',
              color: colors.accentPrimary,
              onTap: () => unawaited(_handleQueueAction('resume')),
            ),
        ],
      ),
    );
  }

  Widget _buildBannerAction({
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(
          label,
          style: PolyglotTypography.monoBadge(color, size: 10.5),
        ),
      ),
    );
  }

  Widget _buildPromptQueueStrip(
    BuildContext context, {
    required PdaSessionRuntimeState runtimeState,
    required bool isLocal,
  }) {
    final colors = context.colors;
    final queued = runtimeState.queuedPrompts;
    final steerBuffered = runtimeState.steerBufferedPrompts;
    final isPaused = runtimeState.isQueuePaused;
    final headerColor = isPaused ? colors.accentPrimary : colors.textSecondary;
    final headerTitle = isPaused
        ? 'Queue Paused (${queued.length})'
        : queued.isNotEmpty
        ? 'Queued (${queued.length})'
        : 'Steering Next (${steerBuffered.length})';

    return Container(
      key: const ValueKey<String>('chat-prompt-queue-strip'),
      padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isPaused
                    ? Icons.pause_circle_outline_rounded
                    : Icons.queue_play_next_rounded,
                size: 14,
                color: headerColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(headerColor, size: 10.5),
                ),
              ),
              if (isLocal && isPaused)
                _buildBannerAction(
                  label: 'Resume',
                  color: colors.accentPrimary,
                  onTap: () => unawaited(_handleQueueAction('resume')),
                )
              else if (isLocal && queued.isNotEmpty)
                _buildBannerAction(
                  label: 'Pause',
                  color: colors.textSecondary,
                  onTap: () => unawaited(_handleQueueAction('pause')),
                ),
              if (isLocal && queued.isNotEmpty)
                _buildBannerAction(
                  label: 'Clear',
                  color: colors.statusDanger,
                  onTap: () => unawaited(_handleQueueAction('clear')),
                ),
            ],
          ),
          if (isPaused &&
              (runtimeState.queuePauseReason?.trim().isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                runtimeState.queuePauseReason!.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
              ),
            ),
          if (steerBuffered.isNotEmpty || queued.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 116),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in steerBuffered)
                      _buildQueuedPromptRow(
                        colors,
                        badge: 'STEER',
                        badgeColor: colors.accentPrimary,
                        text: item.text,
                      ),
                    for (var i = 0; i < queued.length; i++)
                      _buildQueuedPromptRow(
                        colors,
                        badge: '#${i + 1}',
                        badgeColor: colors.textMuted,
                        text: queued[i].text,
                        onRemove: isLocal
                            ? () => unawaited(
                                _handleQueueAction(
                                  'remove',
                                  itemId: queued[i].id,
                                ),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildQueuedPromptRow(
    PolyglotColors colors, {
    required String badge,
    required Color badgeColor,
    required String text,
    VoidCallback? onRemove,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Text(
              badge,
              style: PolyglotTypography.monoBadge(badgeColor, size: 9.5),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text.replaceAll(RegExp(r'\s+'), ' ').trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(colors.textPrimary, size: 12),
            ),
          ),
          if (onRemove != null)
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onRemove,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  Icons.close_rounded,
                  size: 14,
                  color: colors.textMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildComposer(
    BuildContext context, {
    required bool isRunning,
    required bool isLocal,
    required List<HubRemoteConfigOption> configOptions,
  }) {
    final colors = context.colors;
    final steerSelected = isRunning && isLocal && _dispatchMode == 'steer';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (configOptions.isNotEmpty || (isRunning && isLocal)) ...[
            _buildComposerConfigBar(
              context,
              configOptions,
              showDispatchToggle: isRunning && isLocal,
            ),
            const SizedBox(height: 6),
          ],
          if (_pendingAttachments.isNotEmpty) ...[
            ComposerAttachmentStrip(
              attachments: _pendingAttachments,
              onRemove: _removePendingAttachment,
              onRetry: isLocal ? null : _retryPendingAttachment,
            ),
            const SizedBox(height: 6),
          ],
          Container(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: steerSelected
                    ? colors.accentPrimary
                    : _composerFocused
                    ? colors.accentPrimary.withValues(alpha: 0.75)
                    : colors.borderSubtle,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 2, right: 4),
                  child: SizedBox(
                    width: 34,
                    height: 34,
                    child: IconButton(
                      key: const ValueKey<String>('chat-attach-button'),
                      tooltip: 'Attach photos or files',
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        backgroundColor: _pendingAttachments.isNotEmpty
                            ? colors.bgAccentSubtle
                            : Colors.transparent,
                        foregroundColor: _pendingAttachments.isNotEmpty
                            ? colors.accentPrimary
                            : colors.textSecondary,
                      ),
                      onPressed: (_pickingAttachment || _sending)
                          ? null
                          : () => _handlePickAttachment(isLocal: isLocal),
                      icon: _pickingAttachment
                          ? SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colors.accentPrimary,
                              ),
                            )
                          : const Icon(Icons.add_rounded, size: 20),
                    ),
                  ),
                ),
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
                      hintText: _pendingAttachments.isNotEmpty
                          ? 'Add a caption or tap Send…'
                          : steerSelected
                          ? 'Steer active turn immediately…'
                          : isRunning
                          ? 'Queue follow-up prompt or !cmd…'
                          : 'Ask or type /compact, !cmd…',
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
                      tooltip: steerSelected
                          ? 'Steer turn'
                          : isRunning
                          ? 'Queue prompt'
                          : 'Send',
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
                          : Icon(
                              steerSelected
                                  ? Icons.bolt_rounded
                                  : isRunning
                                  ? Icons.playlist_add_rounded
                                  : Icons.arrow_upward_rounded,
                              size: 18,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildComposerConfigBar(
    BuildContext context,
    List<HubRemoteConfigOption> options, {
    required bool showDispatchToggle,
  }) {
    final colors = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          if (showDispatchToggle) ...[
            _buildDispatchModePill(colors),
            if (options.isNotEmpty) const SizedBox(width: 6),
          ],
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            _buildConfigPill(context, colors, options[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildDispatchModePill(PolyglotColors colors) {
    final isSteer = _dispatchMode == 'steer';
    final fg = isSteer ? colors.accentPrimary : colors.textSecondary;
    final bg = isSteer ? colors.bgAccentSubtle : colors.bgSubtle;
    final border = isSteer
        ? colors.accentPrimary.withValues(alpha: 0.7)
        : colors.borderSubtle;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: const ValueKey<String>('composer-dispatch-mode-toggle'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => setState(
          () => _dispatchMode = isSteer ? 'normal' : 'steer',
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isSteer ? Icons.bolt_rounded : Icons.queue_play_next_rounded,
                size: 12.5,
                color: fg,
              ),
              const SizedBox(width: 4),
              Text(
                isSteer ? 'Steer' : 'Queue',
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfigPill(
    BuildContext context,
    PolyglotColors colors,
    HubRemoteConfigOption opt,
  ) {
    final isBypass =
        _isModeOption(opt) && opt.currentValue == _kBypassPermissionsValue;
    final label = _pillLabelForOption(opt);
    final icon = _pillIconForOption(opt);
    final fg = isBypass ? colors.accentPrimary : colors.textSecondary;
    final bg = isBypass ? colors.bgAccentSubtle : colors.bgSubtle;
    final border = isBypass
        ? colors.accentPrimary.withValues(alpha: 0.65)
        : colors.borderSubtle;

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: ValueKey<String>('composer-cfg-${opt.id}'),
        borderRadius: BorderRadius.circular(999),
        splashColor: colors.accentPrimary.withValues(alpha: 0.14),
        onTap: () => _showSingleConfigPicker(context, opt),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12.5, color: fg),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    fg,
                    size: 11.5,
                    weight: isBypass ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 14,
                color: fg.withValues(alpha: 0.78),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSingleConfigPicker(
    BuildContext context,
    HubRemoteConfigOption opt,
  ) {
    final colors = context.colors;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        backgroundColor: colors.bgElevated,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetCtx) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AerospaceSheetHandle(),
                Text(
                  opt.name,
                  style: PolyglotTypography.displayTitle(colors.textPrimary),
                ),
                const SizedBox(height: 12),
                for (final choice in opt.options) ...[
                  _buildChoiceTile(
                    sheetCtx,
                    colors,
                    opt: opt,
                    choice: choice,
                  ),
                  const SizedBox(height: 6),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChoiceTile(
    BuildContext sheetCtx,
    PolyglotColors colors, {
    required HubRemoteConfigOption opt,
    required HubRemoteConfigChoice choice,
  }) {
    final selected = choice.value == opt.currentValue;
    final isBypassChoice = choice.value == _kBypassPermissionsValue;
    return Material(
      color: selected ? colors.bgAccentSubtle : colors.bgSubtle,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: () {
          Navigator.of(sheetCtx).pop();
          unawaited(_applyConfigOption(opt, choice.value));
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected ? colors.accentPrimary : colors.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              if (isBypassChoice) ...[
                Icon(
                  Icons.bolt_rounded,
                  size: 15,
                  color: selected ? colors.accentPrimary : colors.textSecondary,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      choice.name,
                      style: PolyglotTypography.uiLabel(
                        selected ? colors.accentPrimary : colors.textPrimary,
                        size: 13,
                        weight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                    if (choice.description != null &&
                        choice.description!.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        choice.description!.trim(),
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selected)
                Icon(
                  Icons.check_rounded,
                  size: 17,
                  color: colors.accentPrimary,
                ),
            ],
          ),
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
        useSafeArea: true,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        backgroundColor: colors.bgElevated,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetCtx) => SafeArea(
          top: false,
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
                          label: choice.value == _kBypassPermissionsValue
                              ? '⚡ ${choice.name}'
                              : choice.name,
                          selected: choice.value == opt.currentValue,
                          onTap: () {
                            Navigator.of(sheetCtx).pop();
                            unawaited(_applyConfigOption(opt, choice.value));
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
