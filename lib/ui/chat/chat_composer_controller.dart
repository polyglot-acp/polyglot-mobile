import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';

import '../../state/pda_branches.dart';
import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../../state/quoted_prompt_parser.dart';
import '../sheets/branch_fanout_sheet.dart';
import '../sheets/switch_provider_sheet.dart';
import '../sky_islands/sky_island_solo_composer.dart';
import '../widgets/composer_attachments.dart';
import '../widgets/quoted_context_pill.dart';
import 'chat_attachment_queue_controller.dart';
import 'chat_composer_intellisense_controller.dart';
import 'chat_session_config_controller.dart';
import 'chat_voice_capture_controller.dart';

/// Coordinates composer draft text, focus, attachments, intellisense, voice
/// capture, send/queue actions, provider switching, and side-branch actions.
///
/// Kept completely outside the top-level chat timeline listenable so typing,
/// focus changes, voice waveforms, and attachment staging never trigger
/// timeline rebuilds.
final class ChatComposerController extends ChangeNotifier {
  ChatComposerController({
    required PdaController controller,
    required String nodeId,
    required String sessionId,
    required this._configController,
    required this._onScrollToBottom,
    required this._onDismissSettingsOverlay,
    required this._onSessionDeleted,
    required void Function(String message, {Duration? duration}) onShowMessage,
    String? initialQuotedSnippet,
  }) : _controller = controller,
       _nodeId = nodeId,
       _sessionId = sessionId,
       _onShowMessage = onShowMessage {
    final initialQuote = initialQuotedSnippet?.trim() ?? '';
    if (initialQuote.isNotEmpty) {
      _quotedSnippet = initialQuote;
    }
    intellisense = ChatComposerIntellisenseController(
      controller: controller,
      nodeId: nodeId,
      sessionId: sessionId,
    );
    attachments = ChatAttachmentQueueController(
      controller: controller,
      nodeId: nodeId,
      sessionId: sessionId,
    );
    voice = ChatVoiceCaptureController(
      controller: controller,
      nodeId: nodeId,
      sessionId: sessionId,
      onShowMessage: onShowMessage,
      onSwallowPulse: bumpSwallowEpoch,
    );
    focusNode.addListener(_onFocusChanged);
    textController.addListener(_onTextChanged);
  }

  PdaController _controller;
  String _nodeId;
  String _sessionId;
  final ChatSessionConfigController _configController;
  final VoidCallback _onScrollToBottom;
  final VoidCallback _onDismissSettingsOverlay;
  final VoidCallback _onSessionDeleted;
  final void Function(String message, {Duration? duration}) _onShowMessage;

  final TextEditingController textController = TextEditingController();
  final FocusNode focusNode = FocusNode();
  final GlobalKey<SkyIslandSoloComposerState> composerKey = GlobalKey();
  late final ChatComposerIntellisenseController intellisense;
  late final ChatAttachmentQueueController attachments;
  late final ChatVoiceCaptureController voice;

  final ValueNotifier<double> _dockHeightNotifier = ValueNotifier<double>(96.0);
  final ValueNotifier<bool> _queueDropArmedNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<String?> _replyBranchIdNotifier = ValueNotifier<String?>(
    null,
  );
  final ValueNotifier<bool> _branchActionInFlightNotifier = ValueNotifier<bool>(
    false,
  );

  bool _sending = false;
  bool _composerFocused = false;
  bool _switchingProvider = false;
  bool _queueSwapInFlight = false;
  String _dispatchMode = 'normal';
  String? _quotedSnippet;
  PdaFanoutConfig? _armedFanout;
  int _composerSwallowEpoch = 0;
  bool _disposed = false;

  ValueListenable<double> get dockHeightListenable => _dockHeightNotifier;
  double get dockHeight => _dockHeightNotifier.value;

  ValueListenable<bool> get queueDropArmedListenable => _queueDropArmedNotifier;
  bool get queueDropArmed => _queueDropArmedNotifier.value;

  ValueListenable<String?> get replyBranchIdListenable =>
      _replyBranchIdNotifier;
  String? get replyBranchId => _replyBranchIdNotifier.value;

  ValueListenable<bool> get branchActionInFlightListenable =>
      _branchActionInFlightNotifier;
  bool get branchActionInFlight => _branchActionInFlightNotifier.value;

  bool get isSending => _sending;
  bool get isFocused => _composerFocused;
  bool get isQueueSwapInFlight => _queueSwapInFlight;
  String get dispatchMode => _dispatchMode;
  String? get quotedSnippet => _quotedSnippet;
  PdaFanoutConfig? get armedFanout => _armedFanout;
  int get swallowEpoch => _composerSwallowEpoch;

  void _notifySafely() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  void _setNotifier<T>(ValueNotifier<T> notifier, T value) {
    if (_disposed || notifier.value == value) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && notifier.value != value) {
          notifier.value = value;
        }
      });
      return;
    }
    notifier.value = value;
  }

  void _onTextChanged() => intellisense.handleTextChanged(textController);

  void _onFocusChanged() {
    final focused = focusNode.hasFocus;
    if (focused) {
      _onDismissSettingsOverlay();
    }
    if (focused != _composerFocused) {
      _composerFocused = focused;
      _notifySafely();
    }
  }

  void updateDockHeight(double height) {
    if (_disposed || (height - _dockHeightNotifier.value).abs() <= 1.0) return;
    _setNotifier(_dockHeightNotifier, height);
  }

  void setQueueDropArmed(bool armed) =>
      _setNotifier(_queueDropArmedNotifier, armed);

  void closeAttachConstellationImmediate() =>
      composerKey.currentState?.closeAttachConstellation();

  void dismissComposerAttach() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      composerKey.currentState?.closeAttachConstellation();
    });
  }

  void bumpSwallowEpoch() {
    _composerSwallowEpoch++;
    _notifySafely();
  }

  void clearQuotedSnippet() {
    if (_quotedSnippet == null) return;
    _quotedSnippet = null;
    _notifySafely();
  }

  void removeQuotedSegment(int index) {
    _quotedSnippet = removeQuotedSnippetSegment(_quotedSnippet, index);
    _notifySafely();
  }

  void appendQuotedSnippet(String snippet) {
    _onDismissSettingsOverlay();
    final existing = _quotedSnippet?.trim() ?? '';
    if (existing.isEmpty) {
      _quotedSnippet = snippet;
      _composerSwallowEpoch++;
      _notifySafely();
    } else if (!existing.contains(snippet)) {
      _quotedSnippet = '$existing\n\n$snippet';
      _composerSwallowEpoch++;
      _notifySafely();
    }
    focusNode.requestFocus();
  }

  void restoreDraftText(String text) {
    _onDismissSettingsOverlay();
    textController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _composerSwallowEpoch++;
    _notifySafely();
    focusNode.requestFocus();
  }

  void toggleReplyBranch(PdaSideBranch? branch) {
    _setNotifier(_replyBranchIdNotifier, branch?.branchId);
    if (branch != null) {
      if (_armedFanout != null) {
        _armedFanout = null;
        _notifySafely();
      }
      focusNode.requestFocus();
    }
  }

  void clearReplyBranch() => _setNotifier(_replyBranchIdNotifier, null);

  void clearArmedFanout() {
    if (_armedFanout == null) return;
    _armedFanout = null;
    _notifySafely();
  }

  void toggleDispatchMode() {
    _dispatchMode = _dispatchMode == 'steer' ? 'normal' : 'steer';
    _notifySafely();
  }

  Future<void> handlePickAttachmentFromSource(
    PdaAttachmentSource source, {
    required bool isLocal,
  }) => attachments.pickFromSource(
    source,
    isLocal: isLocal,
    isSending: _sending,
    onSwallowPulse: bumpSwallowEpoch,
    onShowMessage: (msg) => _onShowMessage(msg),
  );

  void retryPendingAttachment(String id) => attachments.retryAttachment(
    id,
    onShowMessage: (msg) => _onShowMessage(msg),
  );

  void removePendingAttachment(String id) => attachments.removeAttachment(id);

  Future<void> handleSend({String? dispatchModeOverride}) async {
    final text = textController.text.trim();
    final stagedVoice = voice.stagedVoiceClip;
    if ((text.isEmpty &&
            !attachments.hasPendingAttachments &&
            stagedVoice == null) ||
        _sending) {
      return;
    }
    final resolved = _controller.resolveRunStatus(_nodeId, _sessionId);
    final isLocal = _controller.isLocalNode(_nodeId);
    final prepared = attachments.prepareForWire(isLocal: isLocal);
    if (prepared.uploadingCount > 0) {
      if (!_disposed) {
        _onShowMessage(
          'Waiting for ${prepared.uploadingCount} attachment upload${prepared.uploadingCount == 1 ? '' : 's'} to finish…',
        );
      }
      return;
    }
    if (prepared.failedCount > 0) {
      if (!_disposed) {
        _onShowMessage(
          'Tap failed attachments to retry upload, or remove them before sending.',
        );
      }
      return;
    }
    if (text.isEmpty &&
        prepared.wireAttachments.isEmpty &&
        stagedVoice == null) {
      return;
    }
    final outboundPrompt = formatPromptWithQuote(text, _quotedSnippet);
    final consumedQuote = _quotedSnippet != null && outboundPrompt != text;

    final isRoomMode = _controller.isRoomMode;
    final effectiveDispatchMode = dispatchModeOverride != null
        ? (resolved.isActive ? dispatchModeOverride : 'normal')
        : ((!isRoomMode && resolved.isActive && isLocal)
              ? _dispatchMode
              : 'normal');
    final targetNodeId = _nodeId;
    final targetSessionId = _sessionId;
    final replyBranchId = _replyBranchIdNotifier.value;
    final armedFanout = replyBranchId == null ? _armedFanout : null;
    final sessionMirror = _controller.mirrorFor(targetNodeId, targetSessionId);
    final sessionBypassPermissions = _configController
        .isSessionBypassPermissions(sessionMirror);
    if (replyBranchId != null && outboundPrompt.isEmpty) {
      if (!_disposed) {
        _onShowMessage(
          'Side-branch replies support text only.',
          duration: const Duration(seconds: 2),
        );
      }
      return;
    }
    _sending = true;
    _notifySafely();
    try {
      if (stagedVoice != null && replyBranchId == null) {
        final clearedFanout = _armedFanout != null;
        if (clearedFanout) {
          _armedFanout = null;
          _notifySafely();
        }
        await _controller.stopVoicePlayback();
        await _controller.sendVoiceMessage(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          artifact: stagedVoice.artifact,
          transcript: stagedVoice.transcript,
          transcriptSource: stagedVoice.transcriptSource,
          extraAttachments: prepared.wireAttachments,
          companionText: outboundPrompt,
          dispatchMode: effectiveDispatchMode,
          deleteArtifactOnFailure: false,
        );
        if (!_disposed &&
            _nodeId == targetNodeId &&
            _sessionId == targetSessionId) {
          textController.clear();
          voice.clearStagedVoiceClipAfterSend();
          attachments.clearPendingAttachments();
          if (consumedQuote) {
            _quotedSnippet = null;
          }
          if (_dispatchMode != 'normal') {
            _dispatchMode = 'normal';
          }
          _notifySafely();
          if (clearedFanout) {
            _onShowMessage(
              'Voice message sent to main thread; branch fanout cleared.',
              duration: const Duration(seconds: 2),
            );
          }
          _onScrollToBottom();
        }
        return;
      }
      if (replyBranchId != null) {
        await _controller.sendBranchPrompt(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          branchId: replyBranchId,
          prompt: outboundPrompt,
          bypassPermissions: sessionBypassPermissions,
        );
      } else if (armedFanout != null && armedFanout.targets.isNotEmpty) {
        await _controller.broadcastBranches(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          prompt: outboundPrompt,
          targets: armedFanout.targets,
          attachments: prepared.wireAttachments,
          returnPolicy: armedFanout.returnPolicy,
        );
        if (!_disposed &&
            _nodeId == targetNodeId &&
            _sessionId == targetSessionId) {
          _armedFanout = null;
          _notifySafely();
        }
      } else {
        await _controller.sendMessage(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          rawInput: outboundPrompt,
          attachments: prepared.wireAttachments,
          dispatchMode: effectiveDispatchMode,
        );
      }
      if (!_disposed &&
          _nodeId == targetNodeId &&
          _sessionId == targetSessionId) {
        textController.clear();
        if (replyBranchId == null) {
          attachments.clearPendingAttachments();
        }
        if (consumedQuote) {
          _quotedSnippet = null;
        }
        if (_dispatchMode != 'normal') {
          _dispatchMode = 'normal';
        }
        _notifySafely();
        _onScrollToBottom();
      }
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Send failed: $err');
      }
    } finally {
      if (!_disposed) {
        _sending = false;
        _notifySafely();
      }
    }
  }

  Future<void> handleFinishAndSendVoiceRecording() async {
    final targetNodeId = _nodeId;
    final targetSessionId = _sessionId;
    final finalized = await voice.finalizeForSend();
    if (finalized == null || _disposed) return;

    final isLocal = _controller.isLocalNode(_nodeId);
    final prepared = attachments.prepareForWire(isLocal: isLocal);
    if (prepared.uploadingCount > 0 || prepared.failedCount > 0) {
      voice.stageClipFromFinalized(
        artifact: finalized.artifact,
        transcript: finalized.transcript,
        source: finalized.source,
      );
      _onShowMessage(
        prepared.uploadingCount > 0
            ? 'Voice clip staged while ${prepared.uploadingCount} attachment${prepared.uploadingCount == 1 ? '' : 's'} finish uploading.'
            : 'Voice clip staged — retry or remove failed attachments before sending.',
        duration: const Duration(seconds: 2),
      );
      return;
    }

    final companionRaw = textController.text.trim();
    final companionPrompt = formatPromptWithQuote(companionRaw, _quotedSnippet);
    final consumedQuote =
        _quotedSnippet != null && companionPrompt != companionRaw;

    final clearedFanout = _armedFanout != null;
    if (clearedFanout) {
      _armedFanout = null;
      _notifySafely();
    }

    final resolved = _controller.resolveRunStatus(_nodeId, _sessionId);
    final isRoomMode = _controller.isRoomMode;
    final effectiveDispatchMode = (!isRoomMode && resolved.isActive && isLocal)
        ? _dispatchMode
        : 'normal';

    _sending = true;
    _notifySafely();
    try {
      await _controller.sendVoiceMessage(
        nodeId: targetNodeId,
        sessionId: targetSessionId,
        artifact: finalized.artifact,
        transcript: finalized.transcript,
        transcriptSource: finalized.source,
        extraAttachments: prepared.wireAttachments,
        companionText: companionPrompt,
        dispatchMode: effectiveDispatchMode,
      );
      if (!_disposed &&
          _nodeId == targetNodeId &&
          _sessionId == targetSessionId) {
        if (companionRaw.isNotEmpty) {
          textController.clear();
        }
        attachments.clearPendingAttachments();
        if (consumedQuote) {
          _quotedSnippet = null;
        }
        if (_dispatchMode != 'normal') {
          _dispatchMode = 'normal';
        }
        _notifySafely();
        if (clearedFanout) {
          _onShowMessage(
            'Voice message sent to main thread; branch fanout cleared.',
            duration: const Duration(seconds: 2),
          );
        }
        _onScrollToBottom();
      }
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Voice send failed: $err');
      }
    } finally {
      if (!_disposed) {
        _sending = false;
        _notifySafely();
      }
    }
  }

  Future<void> handleSwitchProvider(
    BuildContext context,
    String currentAgentId,
  ) async {
    if (_switchingProvider) return;
    final selection = await showSwitchProviderSheet(
      context,
      controller: _controller,
      nodeId: _nodeId,
      currentAgentId: currentAgentId,
    );
    if (selection == null || _disposed) return;
    _switchingProvider = true;
    _notifySafely();
    try {
      if (selection.agentId == currentAgentId) {
        if (selection.modelId != null && selection.modelId!.isNotEmpty) {
          await _controller.setSessionConfig(
            nodeId: _nodeId,
            sessionId: _sessionId,
            configId: 'model',
            value: selection.modelId!,
          );
        }
      } else {
        await _controller.switchSessionProvider(
          nodeId: _nodeId,
          sessionId: _sessionId,
          targetAgentId: selection.agentId,
          targetAgentName: selection.agentName,
          targetModelId: selection.modelId,
          targetModelLabel: selection.modelLabel,
        );
        if (!_disposed) {
          _configController.clearOptimisticOverrides();
        }
      }
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Switch provider failed: $err');
      }
    } finally {
      if (!_disposed) {
        _switchingProvider = false;
        _notifySafely();
      }
    }
  }

  Future<void> handleConfigureFanout(
    BuildContext context,
    String currentAgentId,
  ) async {
    final mirror = _controller.mirrorFor(_nodeId, _sessionId);
    final result = await showBranchFanoutSheet(
      context,
      controller: _controller,
      nodeId: _nodeId,
      currentAgentId: currentAgentId,
      initialConfig: _armedFanout,
      defaultBypassPermissions: _configController.isSessionBypassPermissions(
        mirror,
      ),
    );
    if (result == null || _disposed) return;
    _armedFanout = result.cleared ? null : result.config;
    if (_armedFanout != null) {
      _setNotifier(_replyBranchIdNotifier, null);
    }
    _notifySafely();
  }

  Future<void> handleLandBranch(PdaSideBranch branch) async {
    if (_branchActionInFlightNotifier.value) return;
    _setNotifier(_branchActionInFlightNotifier, true);
    try {
      await _controller.landBranch(
        nodeId: _nodeId,
        sessionId: _sessionId,
        branchId: branch.branchId,
      );
      if (!_disposed) {
        if (_replyBranchIdNotifier.value == branch.branchId) {
          _setNotifier(_replyBranchIdNotifier, null);
        }
        _onShowMessage('Landed ${branch.displayLabel} to Main.');
      }
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Land failed: $err');
      }
    } finally {
      if (!_disposed) {
        _setNotifier(_branchActionInFlightNotifier, false);
      }
    }
  }

  Future<void> handlePruneBranch(PdaSideBranch branch) async {
    if (_branchActionInFlightNotifier.value) return;
    _setNotifier(_branchActionInFlightNotifier, true);
    try {
      await _controller.pruneBranch(
        nodeId: _nodeId,
        sessionId: _sessionId,
        branchId: branch.branchId,
      );
      if (!_disposed) {
        if (_replyBranchIdNotifier.value == branch.branchId) {
          _setNotifier(_replyBranchIdNotifier, null);
        }
      }
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Prune failed: $err');
      }
    } finally {
      if (!_disposed) {
        _setNotifier(_branchActionInFlightNotifier, false);
      }
    }
  }

  Future<void> handleCancelBranch(PdaSideBranch branch) async {
    try {
      await _controller.cancelBranch(
        nodeId: _nodeId,
        sessionId: _sessionId,
        branchId: branch.branchId,
      );
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Cancel failed: $err');
      }
    }
  }

  Future<void> handleQueueAction(String action, {String? itemId}) async {
    try {
      await _controller.controlPromptQueue(
        nodeId: _nodeId,
        sessionId: _sessionId,
        action: action,
        itemId: itemId,
      );
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Queue action failed: $err');
      }
    }
  }

  /// Atomic 1D Queue -> Composer Dock swap (`TD-005`, zero confirmation
  /// dialog, zero lost draft text).
  Future<void> handleQueueAtomicSwap(PdaQueuedPrompt item) async {
    if (_queueSwapInFlight || _sending || item.isChildCompletionNotification) {
      return;
    }
    if (attachments.hasPendingAttachments || voice.stagedVoiceClip != null) {
      if (!_disposed) {
        _onShowMessage(
          'Send or clear staged attachments/voice before swapping a queued prompt.',
        );
      }
      return;
    }
    if (_replyBranchIdNotifier.value != null) {
      if (!_disposed) {
        _onShowMessage(
          'Exit side-branch reply before swapping a queued prompt.',
        );
      }
      return;
    }

    final existingText = textController.text.trim();
    final existingQuote = _quotedSnippet;
    final existingDraft = formatPromptWithQuote(existingText, existingQuote);
    final quoteIncluded =
        existingQuote != null &&
        existingQuote.trim().isNotEmpty &&
        existingDraft != existingText;

    var enqueuedDraft = false;
    _queueSwapInFlight = true;
    _notifySafely();
    try {
      if (existingDraft.isNotEmpty) {
        await _controller.sendMessage(
          nodeId: _nodeId,
          sessionId: _sessionId,
          rawInput: existingDraft,
          dispatchMode: 'normal',
        );
        enqueuedDraft = true;
      }
      await _controller.controlPromptQueue(
        nodeId: _nodeId,
        sessionId: _sessionId,
        action: 'remove',
        itemId: item.id,
      );
      if (_disposed) return;
      final currentText = textController.text.trim();
      final nextText = (currentText.isNotEmpty && currentText != existingText)
          ? '${item.text}\n$currentText'
          : item.text;
      textController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
      _onDismissSettingsOverlay();
      if (quoteIncluded) {
        _quotedSnippet = null;
      }
      _composerSwallowEpoch++;
      _notifySafely();
      focusNode.requestFocus();
    } catch (err) {
      if (!_disposed) {
        if (enqueuedDraft) {
          if (textController.text.trim() == existingText) {
            textController.clear();
          }
          if (quoteIncluded && _quotedSnippet == existingQuote) {
            _quotedSnippet = null;
            _notifySafely();
          }
        }
        _onShowMessage(
          enqueuedDraft
              ? 'Draft moved to queue; failed to pull queued item: $err'
              : 'Queue swap failed: $err',
        );
      }
    } finally {
      if (!_disposed) {
        _queueSwapInFlight = false;
        _notifySafely();
      }
    }
  }

  Future<void> handleDeleteCurrentSession() async {
    try {
      await _controller.deleteSession(nodeId: _nodeId, sessionId: _sessionId);
      if (!_disposed) {
        _onDismissSettingsOverlay();
        _onSessionDeleted();
      }
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Delete failed: $err');
      }
    }
  }

  Future<void> handleCompact() async {
    try {
      await _controller.sendMessage(
        nodeId: _nodeId,
        sessionId: _sessionId,
        rawInput: '/compact',
      );
    } catch (err) {
      if (!_disposed) {
        _onShowMessage('Compaction failed: $err');
      }
    }
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
    String? initialQuotedSnippet,
  }) {
    voice.resetForSessionSwitch(
      nodeId: nodeId,
      sessionId: sessionId,
      controller: controller,
      isSending: _sending,
    );
    intellisense.resetForSessionSwitch(
      nodeId: nodeId,
      sessionId: sessionId,
      controller: controller,
    );
    attachments.resetForSessionSwitch(
      nodeId: nodeId,
      sessionId: sessionId,
      controller: controller,
    );
    if (controller != null) {
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
    final nextInitialQuote = initialQuotedSnippet?.trim() ?? '';
    _quotedSnippet = nextInitialQuote.isNotEmpty ? nextInitialQuote : null;
    dismissComposerAttach();
    setQueueDropArmed(false);
  }

  @override
  void dispose() {
    textController.removeListener(_onTextChanged);
    focusNode.removeListener(_onFocusChanged);
    voice.dispose();
    attachments.dispose();
    intellisense.dispose();
    _dockHeightNotifier.dispose();
    _queueDropArmedNotifier.dispose();
    _replyBranchIdNotifier.dispose();
    _branchActionInFlightNotifier.dispose();
    textController.dispose();
    focusNode.dispose();
    _disposed = true;
    super.dispose();
  }
}
