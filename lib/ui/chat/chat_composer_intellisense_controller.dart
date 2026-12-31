import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../state/pda_controller.dart';
import '../widgets/composer_intellisense.dart';

/// Owns slash (`/cmd`), mention (`@file`/`@session`), and shell (`!cmd`)
/// completion state for the chat composer without triggering timeline rebuilds.
final class ChatComposerIntellisenseController extends ChangeNotifier {
  ChatComposerIntellisenseController({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
  });

  PdaController _controller;
  String _nodeId;
  String _sessionId;

  PdaComposerShellMode _shellMode = PdaComposerShellMode.none;
  ComposerTrigger? _activeTrigger;
  bool _popoverDismissed = false;
  String _dismissedTriggerKey = '';
  List<String> _workspaceFiles = const <String>[];
  bool _loadingSuggestions = false;
  bool _disposed = false;

  PdaComposerShellMode get shellMode => _shellMode;
  ComposerTrigger? get activeTrigger => _activeTrigger;
  bool get popoverDismissed => _popoverDismissed;
  bool get loadingSuggestions => _loadingSuggestions;

  bool shouldShowPopover({required bool inSideBranch}) =>
      !inSideBranch && _activeTrigger != null && !_popoverDismissed;

  List<PdaSlashSuggestion> slashSuggestions({required bool inSideBranch}) {
    if (!shouldShowPopover(inSideBranch: inSideBranch) ||
        _activeTrigger!.kind != ComposerTriggerKind.slash) {
      return const <PdaSlashSuggestion>[];
    }
    return buildSlashSuggestions(
      query: _activeTrigger!.query,
      availableCommands: _controller.availableCommandsFor(_nodeId, _sessionId),
      skills: _controller.availableSkillsFor(_nodeId, _sessionId),
    );
  }

  List<PdaAtSuggestion> atSuggestions({required bool inSideBranch}) {
    if (!shouldShowPopover(inSideBranch: inSideBranch) ||
        _activeTrigger!.kind != ComposerTriggerKind.at) {
      return const <PdaAtSuggestion>[];
    }
    return buildAtSuggestions(
      query: _activeTrigger!.query,
      workspaceFiles: _workspaceFiles,
      sessions: _controller.mentionableSessionsFor(_nodeId, _sessionId),
    );
  }

  void handleTextChanged(TextEditingController textController) {
    if (_disposed) return;
    final text = textController.text;
    final sel = textController.selection;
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
      _shellMode = nextShellMode;
      _activeTrigger = parsedTrigger;
      _popoverDismissed = nextDismissed;
      _dismissedTriggerKey = nextDismissedKey;
      notifyListeners();
    }

    if (shouldFetch) {
      unawaited(_loadSuggestionsFor(parsedTrigger.kind));
    }
  }

  Future<void> _loadSuggestionsFor(ComposerTriggerKind kind) async {
    if (_disposed) return;
    _loadingSuggestions = true;
    notifyListeners();
    try {
      if (kind == ComposerTriggerKind.slash) {
        await _controller.ensureSkillsAndCommandsLoaded(_nodeId, _sessionId);
      } else {
        final files = await _controller.listWorkspaceFilesFor(
          _nodeId,
          _sessionId,
        );
        if (!_disposed) {
          _workspaceFiles = files;
          notifyListeners();
        }
      }
    } finally {
      if (!_disposed) {
        _loadingSuggestions = false;
        notifyListeners();
      }
    }
  }

  void toggleShellMode(
    TextEditingController textController,
    FocusNode focusNode,
  ) {
    final next = toggleComposerShellPrefix(textController.text);
    textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    focusNode.requestFocus();
  }

  void exitShellMode(
    TextEditingController textController,
    FocusNode focusNode,
  ) {
    final next = stripComposerShellPrefix(textController.text);
    textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    focusNode.requestFocus();
  }

  void applyTriggerReplacement(
    String insertText,
    TextEditingController textController,
    FocusNode focusNode,
  ) {
    final trigger = _activeTrigger;
    if (trigger == null) return;
    final text = textController.text;
    final start = trigger.replaceStart.clamp(0, text.length);
    final end = trigger.replaceEnd.clamp(start, text.length);
    final nextText = text.replaceRange(start, end, insertText);
    final nextOffset = start + insertText.length;
    _activeTrigger = null;
    _popoverDismissed = false;
    _dismissedTriggerKey = '';
    notifyListeners();
    textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    focusNode.requestFocus();
  }

  void dismissPopover() {
    final trigger = _activeTrigger;
    if (trigger == null) return;
    _popoverDismissed = true;
    _dismissedTriggerKey = '${trigger.kind.name}:${trigger.replaceStart}';
    notifyListeners();
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
  }) {
    if (controller != null) {
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
