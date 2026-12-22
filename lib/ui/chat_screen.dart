import 'dart:async';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../state/pda_attachments.dart';
import '../state/pda_branches.dart';
import '../state/pda_controller.dart';
import '../state/pda_session_mirror.dart';
import 'sheets/branch_fanout_sheet.dart';
import 'sheets/switch_provider_sheet.dart';
import 'widgets/aerospace_controls.dart';
import 'widgets/approval_sheet_card.dart';
import 'widgets/code_quick_bar.dart';
import 'widgets/composer_attachments.dart';
import 'widgets/composer_intellisense.dart';
import 'widgets/inline_anchor_branch_strip.dart';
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

/// Chronological item rendered inside the mobile transcript `ListView`,
/// interleaving mainline entries with ADR 0007 inline side-branch strips.
sealed class _ChatTimelineItem {
  const _ChatTimelineItem();
}

final class _EntryTimelineItem extends _ChatTimelineItem {
  const _EntryTimelineItem(this.row);
  final _TranscriptRow row;
}

final class _BranchStripTimelineItem extends _ChatTimelineItem {
  const _BranchStripTimelineItem({
    required this.anchorEntryId,
    required this.branches,
    required this.isOrphan,
  });

  final String anchorEntryId;
  final List<PdaSideBranch> branches;
  final bool isOrphan;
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
  bool _switchingProvider = false;
  bool _branchActionInFlight = false;
  String _dispatchMode = 'normal';
  String? _replyBranchId;
  PdaFanoutConfig? _armedFanout;
  PdaComposerShellMode _shellMode = PdaComposerShellMode.none;
  ComposerTrigger? _activeTrigger;
  bool _popoverDismissed = false;
  String _dismissedTriggerKey = '';
  List<String> _workspaceFiles = const <String>[];
  bool _loadingSuggestions = false;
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
    _composerController.addListener(_onComposerChanged);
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
    _composerController.removeListener(_onComposerChanged);
    _composerFocusNode.removeListener(_onFocusChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _composerController.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  void _onComposerChanged() {
    final text = _composerController.text;
    final sel = _composerController.selection;
    final caret = sel.isValid ? sel.baseOffset : text.length;
    final nextShellMode = detectComposerShellMode(text);
    final parsedTrigger = parseComposerTrigger(text, caret);
    final triggerKey = parsedTrigger == null
        ? ''
        : '${parsedTrigger.kind.name}:${parsedTrigger.replaceStart}';

    var nextDismissed = _popoverDismissed;
    var nextDismissedKey = _dismissedTriggerKey;
    if (parsedTrigger == null || triggerKey != _dismissedTriggerKey) {
      nextDismissed = false;
      nextDismissedKey = '';
    }

    final shouldFetch =
        parsedTrigger != null &&
        !nextDismissed &&
        (_activeTrigger?.kind != parsedTrigger.kind);

    if (nextShellMode != _shellMode ||
        parsedTrigger?.kind != _activeTrigger?.kind ||
        parsedTrigger?.query != _activeTrigger?.query ||
        parsedTrigger?.replaceStart != _activeTrigger?.replaceStart ||
        parsedTrigger?.replaceEnd != _activeTrigger?.replaceEnd ||
        nextDismissed != _popoverDismissed) {
      setState(() {
        _shellMode = nextShellMode;
        _activeTrigger = parsedTrigger;
        _popoverDismissed = nextDismissed;
        _dismissedTriggerKey = nextDismissedKey;
      });
    }

    if (shouldFetch) {
      unawaited(_loadSuggestionsFor(parsedTrigger.kind));
    }
  }

  Future<void> _loadSuggestionsFor(ComposerTriggerKind kind) async {
    if (!mounted) return;
    setState(() => _loadingSuggestions = true);
    try {
      if (kind == ComposerTriggerKind.slash) {
        await widget.controller.ensureSkillsAndCommandsLoaded(
          widget.nodeId,
          widget.sessionId,
        );
      } else {
        final files = await widget.controller.listWorkspaceFilesFor(
          widget.nodeId,
          widget.sessionId,
        );
        if (mounted) {
          setState(() => _workspaceFiles = files);
        }
      }
    } finally {
      if (mounted) {
        setState(() => _loadingSuggestions = false);
      }
    }
  }

  void _toggleShellMode() {
    final next = toggleComposerShellPrefix(_composerController.text);
    _composerController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _composerFocusNode.requestFocus();
  }

  void _exitShellMode() {
    final next = stripComposerShellPrefix(_composerController.text);
    _composerController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _composerFocusNode.requestFocus();
  }

  void _applyTriggerReplacement(String insertText) {
    final trigger = _activeTrigger;
    if (trigger == null) return;
    final text = _composerController.text;
    final start = trigger.replaceStart.clamp(0, text.length);
    final end = trigger.replaceEnd.clamp(start, text.length);
    final nextText = text.replaceRange(start, end, insertText);
    final nextOffset = start + insertText.length;
    setState(() {
      _activeTrigger = null;
      _popoverDismissed = false;
      _dismissedTriggerKey = '';
    });
    _composerController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    _composerFocusNode.requestFocus();
  }

  void _dismissPopover() {
    final trigger = _activeTrigger;
    if (trigger == null) return;
    setState(() {
      _popoverDismissed = true;
      _dismissedTriggerKey = '${trigger.kind.name}:${trigger.replaceStart}';
    });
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
    final replyBranchId = _replyBranchId;
    final armedFanout = replyBranchId == null ? _armedFanout : null;
    final sessionMirror = widget.controller.mirrorFor(
      widget.nodeId,
      widget.sessionId,
    );
    final sessionBypassPermissions = _isSessionBypassPermissions(sessionMirror);
    setState(() => _sending = true);
    try {
      if (replyBranchId != null) {
        if (text.isEmpty) return;
        await widget.controller.sendBranchPrompt(
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          branchId: replyBranchId,
          prompt: text,
          bypassPermissions: sessionBypassPermissions,
        );
      } else if (armedFanout != null && armedFanout.targets.isNotEmpty) {
        await widget.controller.broadcastBranches(
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          prompt: text,
          targets: armedFanout.targets,
          attachments: prepared.wireAttachments,
          returnPolicy: armedFanout.returnPolicy,
        );
        if (mounted) {
          setState(() => _armedFanout = null);
        }
      } else {
        await widget.controller.sendMessage(
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          rawInput: text,
          attachments: prepared.wireAttachments,
          dispatchMode: effectiveDispatchMode,
        );
      }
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

  Future<void> _handleSwitchProvider(String currentAgentId) async {
    if (_switchingProvider) return;
    final selection = await showSwitchProviderSheet(
      context,
      controller: widget.controller,
      nodeId: widget.nodeId,
      currentAgentId: currentAgentId,
    );
    if (selection == null || !mounted) return;
    setState(() => _switchingProvider = true);
    try {
      if (selection.agentId == currentAgentId) {
        if (selection.modelId != null && selection.modelId!.isNotEmpty) {
          await widget.controller.setSessionConfig(
            nodeId: widget.nodeId,
            sessionId: widget.sessionId,
            configId: 'model',
            value: selection.modelId!,
          );
        }
      } else {
        await widget.controller.switchSessionProvider(
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          targetAgentId: selection.agentId,
          targetAgentName: selection.agentName,
          targetModelId: selection.modelId,
          targetModelLabel: selection.modelLabel,
        );
        if (mounted) {
          setState(() => _optimisticConfigValues.clear());
        }
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Switch provider failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _switchingProvider = false);
      }
    }
  }

  Future<void> _handleConfigureFanout(String currentAgentId) async {
    final mirror = widget.controller.mirrorFor(
      widget.nodeId,
      widget.sessionId,
    );
    final result = await showBranchFanoutSheet(
      context,
      controller: widget.controller,
      nodeId: widget.nodeId,
      currentAgentId: currentAgentId,
      initialConfig: _armedFanout,
      defaultBypassPermissions: _isSessionBypassPermissions(mirror),
    );
    if (result == null || !mounted) return;
    setState(() {
      _armedFanout = result.cleared ? null : result.config;
      if (_armedFanout != null) {
        _replyBranchId = null;
      }
    });
  }

  Future<void> _handleLandBranch(PdaSideBranch branch) async {
    if (_branchActionInFlight) return;
    setState(() => _branchActionInFlight = true);
    try {
      await widget.controller.landBranch(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        branchId: branch.branchId,
      );
      if (mounted) {
        setState(() {
          if (_replyBranchId == branch.branchId) {
            _replyBranchId = null;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Landed ${branch.displayLabel} to Main.')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Land failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _branchActionInFlight = false);
      }
    }
  }

  Future<void> _handlePruneBranch(PdaSideBranch branch) async {
    if (_branchActionInFlight) return;
    setState(() => _branchActionInFlight = true);
    try {
      await widget.controller.pruneBranch(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        branchId: branch.branchId,
      );
      if (mounted) {
        setState(() {
          if (_replyBranchId == branch.branchId) {
            _replyBranchId = null;
          }
        });
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Prune failed: $err')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _branchActionInFlight = false);
      }
    }
  }

  Future<void> _handleCancelBranch(PdaSideBranch branch) async {
    try {
      await widget.controller.cancelBranch(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        branchId: branch.branchId,
      );
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cancel failed: $err')),
        );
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

  static bool _isThoughtEntry(HubRemoteTranscriptEntry entry) =>
      entry.type == 'thought' || entry.type == 'agent_thought';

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

  static List<_ChatTimelineItem> _buildTimelineItems({
    required List<_TranscriptRow> mainlineRows,
    required Map<String, List<PdaSideBranch>> groupedBranches,
  }) {
    final items = <_ChatTimelineItem>[];
    final anchoredKeys = <String>{};
    for (final row in mainlineRows) {
      items.add(_EntryTimelineItem(row));
      final anchored = groupedBranches[row.entry.id];
      if (anchored != null && anchored.isNotEmpty) {
        items.add(
          _BranchStripTimelineItem(
            anchorEntryId: row.entry.id,
            branches: anchored,
            isOrphan: false,
          ),
        );
        anchoredKeys.add(row.entry.id);
      }
    }
    for (final entry in groupedBranches.entries) {
      if (anchoredKeys.contains(entry.key)) continue;
      items.add(
        _BranchStripTimelineItem(
          anchorEntryId: entry.key,
          branches: entry.value,
          isOrphan: true,
        ),
      );
    }
    return items;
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
    final mirrorOpts = mirror?.configOptions ?? const <HubRemoteConfigOption>[];
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final raw = mirrorOpts.isNotEmpty
        ? mirrorOpts
        : (agentId.isNotEmpty
              ? widget.controller.cachedConfigOptionsForAgent(
                  widget.nodeId,
                  agentId,
                )
              : const <HubRemoteConfigOption>[]);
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

  bool _isSessionBypassPermissions(RemoteSessionMirror? mirror) {
    for (final opt in _effectiveConfigOptions(mirror)) {
      if (_isModeOption(opt) && opt.currentValue == _kBypassPermissionsValue) {
        return true;
      }
    }
    return mirror?.header?.currentModeId == _kBypassPermissionsValue;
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
            : (isLocal ? 'Local Session' : 'Remote Session');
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
        final sideBranches = widget.controller.sideBranchesFor(
          widget.nodeId,
          widget.sessionId,
        );
        final groupedBranches = groupSideBranchesByAnchor(sideBranches);
        PdaSideBranch? replyBranch;
        if (_replyBranchId != null) {
          for (final group in groupedBranches.values) {
            for (final b in group) {
              if (b.branchId == _replyBranchId) {
                replyBranch = b;
                break;
              }
            }
            if (replyBranch != null) break;
          }
        }
        final showChainOfThought = widget.controller.showChainOfThought;
        final allEntries =
            mirror?.entries ?? const <HubRemoteTranscriptEntry>[];
        final rawMainlineEntries = filterEntriesForBranch(
          allEntries,
          activeBranchId: null,
        );
        final mainlineEntries = showChainOfThought
            ? rawMainlineEntries
            : rawMainlineEntries
                  .where((e) => !_isThoughtEntry(e))
                  .toList(growable: false);
        final rows = _buildRows(mainlineEntries);
        final timelineItems = _buildTimelineItems(
          mainlineRows: rows,
          groupedBranches: groupedBranches,
        );
        final hasLoadMore = mirror?.hasMoreBefore ?? false;
        final effectiveOptions = _effectiveConfigOptions(mirror);
        final currentAgentId = header?.agentId.trim() ?? '';
        final nodeAgents = widget.controller.agentsForNode(widget.nodeId);
        String currentAgentLabel = currentAgentId;
        for (final a in nodeAgents) {
          if (a.id == currentAgentId && a.name.trim().isNotEmpty) {
            currentAgentLabel = a.name.trim();
            break;
          }
        }
        final fallbackSpeakerLabel =
            (header?.currentModelLabel != null &&
                header!.currentModelLabel!.isNotEmpty)
            ? header.currentModelLabel!
            : (currentAgentLabel.isNotEmpty ? currentAgentLabel : null);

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

        final showCompletionPopover =
            replyBranch == null &&
            _activeTrigger != null &&
            !_popoverDismissed;
        final slashSuggestions =
            showCompletionPopover &&
                _activeTrigger!.kind == ComposerTriggerKind.slash
            ? buildSlashSuggestions(
                query: _activeTrigger!.query,
                availableCommands: widget.controller.availableCommandsFor(
                  widget.nodeId,
                  widget.sessionId,
                ),
                skills: widget.controller.availableSkillsFor(
                  widget.nodeId,
                  widget.sessionId,
                ),
              )
            : const <PdaSlashSuggestion>[];
        final atSuggestions =
            showCompletionPopover &&
                _activeTrigger!.kind == ComposerTriggerKind.at
            ? buildAtSuggestions(
                query: _activeTrigger!.query,
                workspaceFiles: _workspaceFiles,
                sessions: widget.controller.mentionableSessionsFor(
                  widget.nodeId,
                  widget.sessionId,
                ),
              )
            : const <PdaAtSuggestion>[];
        final showQuickBar =
            !showCompletionPopover &&
            _composerFocused &&
            MediaQuery.viewInsetsOf(context).bottom > 80;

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
              IconButton(
                key: const ValueKey<String>('chat-toggle-cot'),
                tooltip: showChainOfThought
                    ? 'Hide chain of thought'
                    : 'Show chain of thought',
                icon: Icon(
                  Icons.psychology_outlined,
                  size: 20,
                  color: showChainOfThought
                      ? colors.accentPrimary
                      : colors.textMuted,
                ),
                onPressed: () => unawaited(
                  widget.controller.setShowChainOfThought(!showChainOfThought),
                ),
              ),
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
                        if (timelineItems.isEmpty)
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
                            itemCount:
                                timelineItems.length + (hasLoadMore ? 1 : 0),
                            itemBuilder: (context, reverseIndex) {
                              if (hasLoadMore &&
                                  reverseIndex == timelineItems.length) {
                                return _buildLoadEarlierButton(
                                  context,
                                  mirror!,
                                );
                              }
                              final item =
                                  timelineItems[timelineItems.length -
                                      1 -
                                      reverseIndex];
                              return switch (item) {
                                _EntryTimelineItem(:final row) =>
                                  TranscriptEntryCard(
                                    key: ValueKey(row.entry.id),
                                    entry: row.entry,
                                    showSpeakerHeader: row.showSpeakerHeader,
                                    fallbackSpeakerLabel: fallbackSpeakerLabel,
                                    attachments: widget.controller
                                        .entryAttachments(
                                          widget.nodeId,
                                          widget.sessionId,
                                          row.entry.id,
                                        ),
                                    onTapLink: (url, _) =>
                                        unawaited(_openExternalUrl(url)),
                                  ),
                                _BranchStripTimelineItem(
                                  :final anchorEntryId,
                                  :final branches,
                                  :final isOrphan,
                                ) =>
                                  InlineAnchorBranchStrip(
                                    key: ValueKey<String>(
                                      'branch-strip-host-${anchorEntryId.isEmpty ? 'orphan' : anchorEntryId}',
                                    ),
                                    anchorEntryId: anchorEntryId,
                                    branches: branches,
                                    allEntries: allEntries,
                                    replyTargetBranchId: replyBranch?.branchId,
                                    busy: _branchActionInFlight,
                                    isOrphan: isOrphan,
                                    showChainOfThought: showChainOfThought,
                                    attachmentsForEntry: (entryId) => widget
                                        .controller
                                        .entryAttachments(
                                          widget.nodeId,
                                          widget.sessionId,
                                          entryId,
                                        ),
                                    onToggleReplyTarget: (branch) {
                                      setState(() {
                                        _replyBranchId = branch?.branchId;
                                        if (branch != null) {
                                          _armedFanout = null;
                                        }
                                      });
                                      if (branch != null) {
                                        _composerFocusNode.requestFocus();
                                      }
                                    },
                                    onLandBranch: (b) =>
                                        unawaited(_handleLandBranch(b)),
                                    onPruneBranch: (b) =>
                                        unawaited(_handlePruneBranch(b)),
                                    onCancelBranch: (b) =>
                                        unawaited(_handleCancelBranch(b)),
                                    onTapLink: (url, _) =>
                                        unawaited(_openExternalUrl(url)),
                                  ),
                              };
                            },
                          ),
                        if (!_atBottom && timelineItems.isNotEmpty)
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
                    _shouldShowLiveStatusBanner(resolvedStatus))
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
                if (showCompletionPopover)
                  PdaComposerCompletionPopover(
                    kind: _activeTrigger!.kind,
                    query: _activeTrigger!.query,
                    slashItems: slashSuggestions,
                    atItems: atSuggestions,
                    loading: _loadingSuggestions,
                    onSelectSlash: (item) =>
                        _applyTriggerReplacement(item.insertText),
                    onSelectAt: (item) =>
                        _applyTriggerReplacement(item.insertText),
                    onDismiss: _dismissPopover,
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
                  isRunning: replyBranch != null
                      ? replyBranch.isRunning
                      : isRunning,
                  isLocal: isLocal,
                  remoteNodeName: isLocal ? null : node?.name,
                  configOptions: effectiveOptions,
                  currentAgentId: currentAgentId,
                  currentAgentLabel: currentAgentLabel,
                  hasNodeAgents: nodeAgents.isNotEmpty,
                  replyBranch: replyBranch,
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

  void _showStatusDetailSheet(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
    required String detail,
  }) {
    final colors = context.colors;
    final tint = _statusColor(colors, resolvedStatus.phase);
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: colors.bgElevated,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        builder: (sheetCtx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    StatusDot(color: tint, size: 8),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        resolvedStatus.label,
                        style: PolyglotTypography.heading(
                          colors.textPrimary,
                          size: 16,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey<String>('status-detail-copy-btn'),
                      onPressed: () {
                        unawaited(
                          Clipboard.setData(ClipboardData(text: detail)),
                        );
                        Navigator.of(sheetCtx).pop();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Status detail copied'),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Copy'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: SingleChildScrollView(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.bgSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: tint.withValues(alpha: 0.35),
                        ),
                      ),
                      child: SelectableText(
                        detail,
                        key: const ValueKey<String>('status-detail-full-text'),
                        style: PolyglotTypography.mono(
                          colors.textPrimary,
                          size: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const MethodChannel _browserChannel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );

  bool _shouldShowLiveStatusBanner(PdaResolvedRunStatus resolvedStatus) {
    if (resolvedStatus.isAttention) return true;
    final hasDetail =
        resolvedStatus.detail != null &&
        resolvedStatus.detail!.trim().isNotEmpty;
    if (hasDetail ||
        resolvedStatus.queuedCount > 0 ||
        resolvedStatus.pendingApprovalCount > 0) {
      return resolvedStatus.isActive || resolvedStatus.isSyncing;
    }
    if (resolvedStatus.phase == PdaRunPhase.working ||
        resolvedStatus.phase == PdaRunPhase.syncing) {
      return false;
    }
    return resolvedStatus.isActive;
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return;
    }
    try {
      await _browserChannel.invokeMethod<bool>('openUrl', <String, Object?>{
        'url': uri.toString(),
      });
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: uri.toString()));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Link copied to clipboard'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Widget _buildLiveStatusBanner(
    BuildContext context, {
    required PdaResolvedRunStatus resolvedStatus,
    required bool isLocal,
  }) {
    final colors = context.colors;
    final tint = _statusColor(colors, resolvedStatus.phase);
    final detail = resolvedStatus.detail?.trim();
    final hasDetail = detail != null && detail.isNotEmpty;

    final bannerContent = Container(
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
          if (hasDetail) ...[
            Flexible(
              flex: 0,
              child: Text(
                resolvedStatus.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(tint, size: 10.5),
              ),
            ),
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
            if (resolvedStatus.phase == PdaRunPhase.error) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.open_in_full_rounded,
                size: 12,
                color: tint.withValues(alpha: 0.8),
              ),
            ],
          ] else
            Expanded(
              child: Text(
                resolvedStatus.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(tint, size: 10.5),
              ),
            ),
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

    if (!hasDetail) return bannerContent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showStatusDetailSheet(
        context,
        resolvedStatus: resolvedStatus,
        detail: detail,
      ),
      child: bannerContent,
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
    String? remoteNodeName,
    required List<HubRemoteConfigOption> configOptions,
    required String currentAgentId,
    required String currentAgentLabel,
    required bool hasNodeAgents,
    required PdaSideBranch? replyBranch,
  }) {
    final colors = context.colors;
    final inSideBranch = replyBranch != null;
    final shellMode = inSideBranch ? PdaComposerShellMode.none : _shellMode;
    final inShellMode = shellMode != PdaComposerShellMode.none;
    final shellAccent = shellMode == PdaComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final steerSelected =
        !inSideBranch &&
        !inShellMode &&
        isRunning &&
        isLocal &&
        _dispatchMode == 'steer';
    final armedFanout = inSideBranch ? null : _armedFanout;
    final showConfigBar =
        !inSideBranch &&
        (configOptions.isNotEmpty ||
            hasNodeAgents ||
            (isRunning && isLocal));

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
          if (inSideBranch) ...[
            _buildBranchReplyStrip(colors, replyBranch),
            const SizedBox(height: 6),
          ],
          if (inShellMode) ...[
            PdaComposerShellPill(
              mode: shellMode,
              remoteNodeName: remoteNodeName,
              onToggleMode: _toggleShellMode,
              onExit: _exitShellMode,
            ),
            const SizedBox(height: 6),
          ],
          if (armedFanout != null) ...[
            _buildArmedFanoutStrip(colors, armedFanout, currentAgentId),
            const SizedBox(height: 6),
          ],
          if (showConfigBar) ...[
            _buildComposerConfigBar(
              context,
              configOptions,
              showDispatchToggle: isRunning && isLocal,
              currentAgentId: currentAgentId,
              currentAgentLabel: currentAgentLabel,
              hasNodeAgents: hasNodeAgents,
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
              color: inShellMode
                  ? Color.alphaBlend(
                      shellAccent.withValues(alpha: context.isDark ? 0.08 : 0.05),
                      colors.bgSubtle,
                    )
                  : colors.bgSubtle,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: inShellMode
                    ? shellAccent.withValues(alpha: 0.85)
                    : steerSelected
                    ? colors.accentPrimary
                    : _composerFocused
                    ? colors.accentPrimary.withValues(alpha: 0.75)
                    : colors.borderSubtle,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (inShellMode)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 9),
                    child: Text(
                      shellMode == PdaComposerShellMode.localOnly
                          ? '!! \$'
                          : '! \$',
                      key: const ValueKey<String>('composer-shell-prefix-badge'),
                      style: PolyglotTypography.mono(
                        shellAccent,
                        size: 13,
                        weight: FontWeight.w700,
                      ),
                    ),
                  )
                else if (!inSideBranch)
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
                  )
                else
                  const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _composerController,
                    focusNode: _composerFocusNode,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    style:
                        (inShellMode
                                ? PolyglotTypography.mono(
                                    colors.textPrimary,
                                    size: 13.5,
                                  )
                                : PolyglotTypography.body(
                                    colors.textPrimary,
                                    size: 14,
                                  ))
                            .copyWith(height: 1.45),
                    decoration: InputDecoration(
                      hintText: inShellMode
                          ? (shellMode == PdaComposerShellMode.localOnly
                                ? 'Run private shell command…'
                                : 'Run shell command (shared with agent)…')
                          : inSideBranch
                          ? 'Follow up in ${replyBranch.displayLabel}…'
                          : armedFanout != null
                          ? 'Broadcast prompt to ${armedFanout.targets.length} branches…'
                          : _pendingAttachments.isNotEmpty
                          ? 'Add a caption or tap Send…'
                          : steerSelected
                          ? 'Steer active turn immediately…'
                          : isRunning
                          ? 'Queue follow-up prompt or !cmd…'
                          : 'Ask or type /cmd, @file, !cmd…',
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
                        onPressed: () {
                          if (inSideBranch) {
                            unawaited(_handleCancelBranch(replyBranch));
                          } else {
                            widget.controller.cancelTurn(
                              widget.nodeId,
                              widget.sessionId,
                            );
                          }
                        },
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
                      tooltip: inShellMode
                          ? 'Run shell command'
                          : steerSelected
                          ? 'Steer turn'
                          : isRunning
                          ? 'Queue prompt'
                          : 'Send',
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        backgroundColor: inShellMode
                            ? shellAccent
                            : colors.accentPrimary,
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
                              inShellMode
                                  ? Icons.play_arrow_rounded
                                  : steerSelected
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

  Widget _buildBranchReplyStrip(
    PolyglotColors colors,
    PdaSideBranch branch,
  ) {
    return Container(
      key: const ValueKey<String>('chat-branch-reply-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.reply_rounded,
            size: 14,
            color: colors.accentPrimary,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Following up in ${branch.displayLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          InkWell(
            key: const ValueKey<String>('chat-branch-reply-clear'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _replyBranchId = null),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 15,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildArmedFanoutStrip(
    PolyglotColors colors,
    PdaFanoutConfig config,
    String currentAgentId,
  ) {
    final labels = config.targets.map((t) => t.displayLabel).join(' · ');
    return Container(
      key: const ValueKey<String>('chat-armed-fanout-strip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: colors.accentPrimary.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.call_split_rounded,
            size: 14,
            color: colors.accentPrimary,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              'Fanout (${config.targets.length}): $labels',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.accentPrimary,
                size: 10.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => unawaited(_handleConfigureFanout(currentAgentId)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                'Edit',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 10.5,
                ),
              ),
            ),
          ),
          InkWell(
            key: const ValueKey<String>('armed-fanout-dismiss'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => setState(() => _armedFanout = null),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 15,
                color: colors.accentPrimary,
              ),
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
    required String currentAgentId,
    required String currentAgentLabel,
    required bool hasNodeAgents,
  }) {
    final colors = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          if (showDispatchToggle) ...[
            _buildDispatchModePill(colors),
            const SizedBox(width: 6),
          ],
          if (hasNodeAgents) ...[
            _buildProviderPill(
              colors,
              currentAgentId: currentAgentId,
              label: currentAgentLabel.isNotEmpty
                  ? currentAgentLabel
                  : 'Provider',
            ),
            const SizedBox(width: 6),
          ],
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            _buildConfigPill(context, colors, options[i]),
          ],
          if (hasNodeAgents || currentAgentId.isNotEmpty) ...[
            if (options.isNotEmpty) const SizedBox(width: 6),
            _buildFanoutPill(colors, currentAgentId: currentAgentId),
          ],
        ],
      ),
    );
  }

  Widget _buildProviderPill(
    PolyglotColors colors, {
    required String currentAgentId,
    required String label,
  }) {
    return Material(
      color: colors.bgSubtle,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: const ValueKey<String>('composer-provider-pill'),
        borderRadius: BorderRadius.circular(999),
        onTap: _switchingProvider
            ? null
            : () => unawaited(_handleSwitchProvider(currentAgentId)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_switchingProvider)
                SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: colors.accentPrimary,
                  ),
                )
              else
                Icon(
                  Icons.swap_horiz_rounded,
                  size: 13,
                  color: colors.textSecondary,
                ),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 14,
                color: colors.textSecondary.withValues(alpha: 0.78),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFanoutPill(
    PolyglotColors colors, {
    required String currentAgentId,
  }) {
    final armed = _armedFanout;
    final isArmed = armed != null && armed.targets.isNotEmpty;
    final fg = isArmed ? colors.accentPrimary : colors.textSecondary;
    final bg = isArmed ? colors.bgAccentSubtle : colors.bgSubtle;
    final border = isArmed
        ? colors.accentPrimary.withValues(alpha: 0.7)
        : colors.borderSubtle;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: const ValueKey<String>('composer-fanout-pill'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => unawaited(_handleConfigureFanout(currentAgentId)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.call_split_rounded, size: 12.5, color: fg),
              const SizedBox(width: 4),
              Text(
                isArmed ? 'Fanout (${armed.targets.length})' : 'Fanout',
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11.5,
                  weight: isArmed ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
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
