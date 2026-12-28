part of 'chat_screen.dart';

/// Composer trigger handling, attachment staging/upload, send/queue,
/// provider switch, and side-branch actions for [_ChatScreenState].
extension _ChatScreenActions on _ChatScreenState {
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
      _updateState(() {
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
    _updateState(() => _loadingSuggestions = true);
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
          _updateState(() => _workspaceFiles = files);
        }
      }
    } finally {
      if (mounted) {
        _updateState(() => _loadingSuggestions = false);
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
    _updateState(() {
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
    _updateState(() {
      _popoverDismissed = true;
      _dismissedTriggerKey = '${trigger.kind.name}:${trigger.replaceStart}';
    });
  }

  void _onFocusChanged() {
    final focused = _composerFocusNode.hasFocus;
    if (focused && _settingsOpenNotifier.value) {
      _settingsOpenNotifier.value = false;
    }
    if (focused != _composerFocused) {
      _updateState(() => _composerFocused = focused);
    }
  }

  void _dismissComposerAttach() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _composerKey.currentState?.closeAttachConstellation();
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    _composerKey.currentState?.closeAttachConstellation();
    // ListView is reverse: true, so offset 0 is the latest message at bottom.
    final nearBottom = _scrollController.offset < 72;
    if (nearBottom != _atBottomNotifier.value) {
      _atBottomNotifier.value = nearBottom;
    }
  }

  void _scrollToBottom({bool animated = true}) {
    _scrollController.resetAnchor(suppressExpandedAnchor: true);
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

  Future<void> _handlePickAttachmentFromSource(
    PdaAttachmentSource source, {
    required bool isLocal,
  }) async {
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

    _updateState(() => _pickingAttachment = true);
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
        _updateState(() {
          _pendingAttachments.addAll(accepted);
          _composerSwallowEpoch++;
        });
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
        _updateState(() => _pickingAttachment = false);
      }
    }
  }

  void _updatePendingAttachment(
    String id,
    PdaPendingAttachment Function(PdaPendingAttachment current) transform,
  ) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0 || !mounted) return;
    _updateState(() {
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
    _updateState(() => _pendingAttachments[idx] = next);
    unawaited(_uploadPendingAttachment(next));
  }

  void _removePendingAttachment(String id) {
    final idx = _pendingAttachments.indexWhere((item) => item.id == id);
    if (idx < 0) return;
    final removed = _pendingAttachments[idx];
    _uploadCancelTokens.remove(id)?.cancel();
    _updateState(() {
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

  Future<void> _handleSend({String? dispatchModeOverride}) async {
    final text = _composerController.text.trim();
    final stagedVoice = _stagedVoiceClip;
    if ((text.isEmpty && _pendingAttachments.isEmpty && stagedVoice == null) ||
        _sending) {
      return;
    }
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
    if (text.isEmpty &&
        prepared.wireAttachments.isEmpty &&
        stagedVoice == null) {
      return;
    }
    final outboundPrompt = formatPromptWithQuote(text, _quotedSnippet);
    final consumedQuote = _quotedSnippet != null && outboundPrompt != text;

    final isRoomMode = widget.controller.isRoomMode;
    final effectiveDispatchMode = dispatchModeOverride != null
        ? (resolved.isActive ? dispatchModeOverride : 'normal')
        : ((!isRoomMode && resolved.isActive && isLocal)
              ? _dispatchMode
              : 'normal');
    final targetNodeId = widget.nodeId;
    final targetSessionId = widget.sessionId;
    final replyBranchId = _replyBranchId;
    final armedFanout = replyBranchId == null ? _armedFanout : null;
    final sessionMirror = widget.controller.mirrorFor(
      targetNodeId,
      targetSessionId,
    );
    final sessionBypassPermissions = _isSessionBypassPermissions(sessionMirror);
    if (replyBranchId != null && outboundPrompt.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Side-branch replies support text only.'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    _updateState(() => _sending = true);
    try {
      if (stagedVoice != null && replyBranchId == null) {
        final clearedFanout = _armedFanout != null;
        if (clearedFanout) {
          _updateState(() => _armedFanout = null);
        }
        await widget.controller.stopVoicePlayback();
        await widget.controller.sendVoiceMessage(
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
        if (mounted &&
            widget.nodeId == targetNodeId &&
            widget.sessionId == targetSessionId) {
          _composerController.clear();
          _updateState(() {
            _stagedVoiceClip = null;
            _pendingAttachments.clear();
            if (consumedQuote) {
              _quotedSnippet = null;
            }
            if (_dispatchMode != 'normal') {
              _dispatchMode = 'normal';
            }
          });
          if (clearedFanout) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Voice message sent to main thread; branch fanout cleared.',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          }
          _scrollToBottom();
        }
        return;
      }
      if (replyBranchId != null) {
        await widget.controller.sendBranchPrompt(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          branchId: replyBranchId,
          prompt: outboundPrompt,
          bypassPermissions: sessionBypassPermissions,
        );
      } else if (armedFanout != null && armedFanout.targets.isNotEmpty) {
        await widget.controller.broadcastBranches(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          prompt: outboundPrompt,
          targets: armedFanout.targets,
          attachments: prepared.wireAttachments,
          returnPolicy: armedFanout.returnPolicy,
        );
        if (mounted &&
            widget.nodeId == targetNodeId &&
            widget.sessionId == targetSessionId) {
          _updateState(() => _armedFanout = null);
        }
      } else {
        await widget.controller.sendMessage(
          nodeId: targetNodeId,
          sessionId: targetSessionId,
          rawInput: outboundPrompt,
          attachments: prepared.wireAttachments,
          dispatchMode: effectiveDispatchMode,
        );
      }
      if (mounted &&
          widget.nodeId == targetNodeId &&
          widget.sessionId == targetSessionId) {
        _composerController.clear();
        _updateState(() {
          if (replyBranchId == null) {
            _pendingAttachments.clear();
          }
          if (consumedQuote) {
            _quotedSnippet = null;
          }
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
        _updateState(() => _sending = false);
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
    _updateState(() => _switchingProvider = true);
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
          _setNotifier(_optimisticConfigNotifier, const <String, String>{});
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
        _updateState(() => _switchingProvider = false);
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
    _updateState(() {
      _armedFanout = result.cleared ? null : result.config;
      if (_armedFanout != null) {
        _replyBranchId = null;
      }
    });
  }

  Future<void> _handleLandBranch(PdaSideBranch branch) async {
    if (_branchActionInFlight) return;
    _updateState(() => _branchActionInFlight = true);
    try {
      await widget.controller.landBranch(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        branchId: branch.branchId,
      );
      if (mounted) {
        _updateState(() {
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
        _updateState(() => _branchActionInFlight = false);
      }
    }
  }

  Future<void> _handlePruneBranch(PdaSideBranch branch) async {
    if (_branchActionInFlight) return;
    _updateState(() => _branchActionInFlight = true);
    try {
      await widget.controller.pruneBranch(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        branchId: branch.branchId,
      );
      if (mounted) {
        _updateState(() {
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
        _updateState(() => _branchActionInFlight = false);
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

  /// Atomic 1D Queue -> Composer Dock swap (`TD-005`, zero confirmation
  /// dialog, zero lost draft text):
  /// 1. Guard against active attachments or side-branch reply context that
  ///    cannot be represented as a plain-text mainline queue entry.
  /// 2. If the composer holds an existing draft/quote, enqueue it to the tail
  ///    of the 1D FIFO queue FIRST so a paused single-item queue cannot
  ///    auto-unpause before enqueueing.
  /// 3. Remove the dragged [item] from the queue. If removal fails after the
  ///    draft was already enqueued, clear only the already-enqueued draft (and
  ///    consumed quote) so retrying never creates a duplicate queued prompt.
  /// 4. Populate the composer with [item.text] while preserving any unconsumed
  ///    quote (e.g., on `!cmd` / `/compact`) and any concurrent user edits.
  Future<void> _handleQueueAtomicSwap(PdaQueuedPrompt item) async {
    if (_queueSwapInFlight || _sending || item.isChildCompletionNotification) {
      return;
    }
    if (_pendingAttachments.isNotEmpty || _stagedVoiceClip != null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Send or clear staged attachments/voice before swapping a queued prompt.',
            ),
          ),
        );
      }
      return;
    }
    if (_replyBranchId != null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Exit side-branch reply before swapping a queued prompt.',
            ),
          ),
        );
      }
      return;
    }

    final existingText = _composerController.text.trim();
    final existingQuote = _quotedSnippet;
    final existingDraft = formatPromptWithQuote(existingText, existingQuote);
    final quoteIncluded =
        existingQuote != null &&
        existingQuote.trim().isNotEmpty &&
        existingDraft != existingText;

    var enqueuedDraft = false;
    _updateState(() => _queueSwapInFlight = true);
    try {
      if (existingDraft.isNotEmpty) {
        await widget.controller.sendMessage(
          nodeId: widget.nodeId,
          sessionId: widget.sessionId,
          rawInput: existingDraft,
          dispatchMode: 'normal',
        );
        enqueuedDraft = true;
      }
      await widget.controller.controlPromptQueue(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
        action: 'remove',
        itemId: item.id,
      );
      if (!mounted) return;
      final currentText = _composerController.text.trim();
      final nextText =
          (currentText.isNotEmpty && currentText != existingText)
          ? '${item.text}\n$currentText'
          : item.text;
      _composerController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
      _settingsOpenNotifier.value = false;
      _updateState(() {
        if (quoteIncluded) {
          _quotedSnippet = null;
        }
        _composerSwallowEpoch++;
      });
      _composerFocusNode.requestFocus();
    } catch (err) {
      if (mounted) {
        if (enqueuedDraft) {
          // Draft is already safely stored at the tail of the FIFO queue;
          // clear it locally (only if unchanged) so retrying never duplicates.
          if (_composerController.text.trim() == existingText) {
            _composerController.clear();
          }
          if (quoteIncluded && _quotedSnippet == existingQuote) {
            _updateState(() => _quotedSnippet = null);
          }
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              enqueuedDraft
                  ? 'Draft moved to queue; failed to pull queued item: $err'
                  : 'Queue swap failed: $err',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        _updateState(() => _queueSwapInFlight = false);
      }
    }
  }

  Future<void> _handleDeleteCurrentSession() async {
    try {
      await widget.controller.deleteSession(
        nodeId: widget.nodeId,
        sessionId: widget.sessionId,
      );
      if (mounted) {
        _settingsOpenNotifier.value = false;
        Navigator.of(context).pop();
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Delete failed: $err')),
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
}
