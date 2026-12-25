import 'package:acp/models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Shared geometry constants for Altitude-2 interruption islands (ADR 0014).
///
/// Enforces exact nested radius geometry (`R_outer = R_inner + padding`).
const double kApprovalIslandPadding = 12.0;
const double kApprovalInnerRadius = 12.0;
const double kApprovalOuterRadius =
    kApprovalInnerRadius + kApprovalIslandPadding;

/// Structured `ask_question` / ACP `elicitation/create` (`form` and `url`)
/// body rendered inside [ApprovalSheetCard].
///
/// Parses the canonical first-party [ElicitationRequest] wire map via
/// [PendingQuestionPrompt.fromElicitationRequest] and emits exact
/// [PendingQuestionPrompt.buildElicitationContent] payloads on submit.
final class ApprovalQuestionBody extends StatefulWidget {
  const ApprovalQuestionBody({
    super.key,
    required this.request,
    required this.onDecide,
  });

  final HubRemoteApprovalRequest request;
  final void Function(HubApprovalOutcome outcome) onDecide;

  @override
  State<ApprovalQuestionBody> createState() => _ApprovalQuestionBodyState();
}

final class _ApprovalQuestionBodyState extends State<ApprovalQuestionBody> {
  late PendingQuestionPrompt _prompt;
  int _activeIndex = 0;
  final Map<String, Set<String>> _selectedByQuestion = <String, Set<String>>{};
  final Map<String, bool> _otherEnabledByQuestion = <String, bool>{};
  final Map<String, TextEditingController> _otherControllers =
      <String, TextEditingController>{};
  final Map<String, FocusNode> _otherFocusNodes = <String, FocusNode>{};

  @override
  void initState() {
    super.initState();
    _prompt = _parsePrompt(widget.request);
    _syncControllers();
  }

  @override
  void didUpdateWidget(covariant ApprovalQuestionBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.approvalId != widget.request.approvalId) {
      _disposeControllers();
      _selectedByQuestion.clear();
      _otherEnabledByQuestion.clear();
      _activeIndex = 0;
      _prompt = _parsePrompt(widget.request);
      _syncControllers();
    }
  }

  static PendingQuestionPrompt _parsePrompt(HubRemoteApprovalRequest req) {
    final raw = req.question;
    if (raw != null && raw.isNotEmpty) {
      try {
        final elicit = ElicitationRequest.fromJson(raw);
        return PendingQuestionPrompt.fromElicitationRequest(
          elicit,
          now: req.receivedAt,
        );
      } catch (_) {
        // Malformed wire payload: fall back to a single free-text prompt.
      }
    }
    final fallbackMsg = (raw?['message'] as String?)?.trim();
    final text = (fallbackMsg != null && fallbackMsg.isNotEmpty)
        ? fallbackMsg
        : 'The agent is asking for input.';
    return PendingQuestionPrompt(
      id: req.approvalId,
      mode: QuestionReplyMode.elicitationForm,
      receivedAt: req.receivedAt,
      message: text,
      questions: <UserQuestionItem>[
        UserQuestionItem(id: 'answer', question: text, allowOther: true),
      ],
    );
  }

  TextEditingController _controllerFor(String questionId) =>
      _otherControllers.putIfAbsent(
        questionId,
        () => TextEditingController()..addListener(_onInputChanged),
      );

  FocusNode _focusNodeFor(String questionId) => _otherFocusNodes.putIfAbsent(
    questionId,
    () => FocusNode()..addListener(_onInputChanged),
  );

  void _syncControllers() {
    for (final q in _prompt.questions) {
      _controllerFor(q.id);
      _focusNodeFor(q.id);
      if (q.options.isEmpty) {
        _otherEnabledByQuestion[q.id] = true;
      }
    }
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  void _disposeControllers() {
    for (final c in _otherControllers.values) {
      c
        ..removeListener(_onInputChanged)
        ..dispose();
    }
    _otherControllers.clear();
    for (final f in _otherFocusNodes.values) {
      f
        ..removeListener(_onInputChanged)
        ..dispose();
    }
    _otherFocusNodes.clear();
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  UserQuestionAnswer _answerFor(UserQuestionItem q) {
    final selected =
        _selectedByQuestion[q.id]?.toList(growable: false) ?? const <String>[];
    final otherActive =
        q.options.isEmpty || (_otherEnabledByQuestion[q.id] ?? false);
    final custom = otherActive ? _otherControllers[q.id]?.text.trim() : null;
    return UserQuestionAnswer(
      selectedValues: selected,
      customText: (custom != null && custom.isNotEmpty) ? custom : null,
    );
  }

  bool _isAnswered(UserQuestionItem q) => _answerFor(q).isNotEmpty;

  bool get _hasAnyAnswer =>
      _prompt.isUrlPrompt || _prompt.questions.any(_isAnswered);

  void _toggleOption(UserQuestionItem q, UserQuestionOption option) {
    setState(() {
      final set = _selectedByQuestion.putIfAbsent(q.id, () => <String>{});
      if (q.isMultiSelect) {
        if (!set.remove(option.value)) {
          set.add(option.value);
        }
      } else {
        set
          ..clear()
          ..add(option.value);
        _otherEnabledByQuestion[q.id] = false;
      }
    });
  }

  void _toggleOther(UserQuestionItem q) {
    setState(() {
      final next = !(_otherEnabledByQuestion[q.id] ?? false);
      _otherEnabledByQuestion[q.id] = next;
      if (next && !q.isMultiSelect) {
        _selectedByQuestion[q.id]?.clear();
      }
      if (next) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _otherFocusNodes[q.id]?.requestFocus();
        });
      }
    });
  }

  void _handlePrimaryAction() {
    if (_prompt.isUrlPrompt) {
      widget.onDecide(HubApprovalOutcome.elicitationAccept());
      return;
    }
    if (_activeIndex < _prompt.questions.length - 1) {
      setState(() => _activeIndex++);
      return;
    }
    final answers = <String, UserQuestionAnswer>{
      for (final q in _prompt.questions) q.id: _answerFor(q),
    };
    final content = _prompt.buildElicitationContent(answers);
    widget.onDecide(HubApprovalOutcome.elicitationAccept(content));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final questions = _prompt.questions;
    final isMultiStep = !_prompt.isUrlPrompt && questions.length > 1;
    final currentQuestion = questions.isNotEmpty
        ? questions[_activeIndex.clamp(0, questions.length - 1)]
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isMultiStep) ...[
          _StepRibbon(
            total: questions.length,
            activeIndex: _activeIndex,
            isAnswered: (i) => _isAnswered(questions[i]),
            onSelect: (i) => setState(() => _activeIndex = i),
          ),
          const SizedBox(height: 8),
        ],
        Flexible(
          child: SingleChildScrollView(
            child: _prompt.isUrlPrompt
                ? _buildUrlPrompt(colors)
                : (currentQuestion != null
                      ? _buildQuestionItem(context, colors, currentQuestion)
                      : const SizedBox.shrink()),
          ),
        ),
        const SizedBox(height: 10),
        _buildActionBar(
          colors,
          isMultiStep: isMultiStep,
          hasNextStep:
              !_prompt.isUrlPrompt && _activeIndex < questions.length - 1,
        ),
      ],
    );
  }

  Widget _buildUrlPrompt(PolyglotColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (_prompt.message != null && _prompt.message!.isNotEmpty) ...[
        Text(
          _prompt.message!,
          style: PolyglotTypography.body(
            colors.textPrimary,
            size: 13.5,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 8),
      ],
      if (_prompt.url != null && _prompt.url!.isNotEmpty)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(kApprovalInnerRadius),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: SelectableText(
            _prompt.url!,
            style: PolyglotTypography.mono(colors.textSecondary, size: 11.5),
          ),
        ),
    ],
  );

  Widget _buildQuestionItem(
    BuildContext context,
    PolyglotColors colors,
    UserQuestionItem q,
  ) {
    final selected = _selectedByQuestion[q.id] ?? const <String>{};
    final otherActive =
        q.options.isEmpty || (_otherEnabledByQuestion[q.id] ?? false);
    final headerText = q.header?.trim();
    final isShortTag =
        headerText != null && headerText.isNotEmpty && headerText.length <= 32;
    final isLongDescription = headerText != null && headerText.length > 32;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isShortTag) ...[
          Text(
            headerText.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.7),
          ),
          const SizedBox(height: 3),
        ],
        Text(
          q.question,
          style: PolyglotTypography.body(
            colors.textPrimary,
            size: 14,
            weight: FontWeight.w600,
          ),
        ),
        if (isLongDescription) ...[
          const SizedBox(height: 3),
          Text(
            headerText,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11.5,
              weight: FontWeight.w400,
            ),
          ),
        ],
        if (q.options.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (var i = 0; i < q.options.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _ChoicePill(
              option: q.options[i],
              selected: selected.contains(q.options[i].value),
              multiSelect: q.isMultiSelect,
              onTap: () => _toggleOption(q, q.options[i]),
            ),
          ],
        ],
        if (q.allowOther || q.options.isEmpty) ...[
          const SizedBox(height: 8),
          if (q.options.isNotEmpty)
            _ChoicePill(
              option: const UserQuestionOption(value: '_other', label: 'Other…'),
              selected: otherActive,
              multiSelect: q.isMultiSelect,
              onTap: () => _toggleOther(q),
            ),
          if (otherActive) ...[
            if (q.options.isNotEmpty) const SizedBox(height: 6),
            TextField(
              key: ValueKey<String>('approval-question-input-${q.id}'),
              controller: _controllerFor(q.id),
              focusNode: _focusNodeFor(q.id),
              obscureText: q.isSecret,
              keyboardType: q.isNumeric
                  ? const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    )
                  : TextInputType.text,
              minLines: 1,
              maxLines: q.isSecret ? 1 : 3,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (_hasAnyAnswer) _handlePrimaryAction();
              },
              style: PolyglotTypography.body(colors.textPrimary, size: 13.5),
              decoration: InputDecoration(
                hintText: q.customPlaceholder ?? 'Type your answer…',
                hintStyle: PolyglotTypography.body(colors.textMuted, size: 13.5),
                filled: true,
                fillColor: colors.bgSubtle,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                  borderSide: BorderSide(color: colors.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                  borderSide: BorderSide(color: colors.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                  borderSide: BorderSide(
                    color: colors.accentPrimary.withValues(alpha: 0.75),
                  ),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildActionBar(
    PolyglotColors colors, {
    required bool isMultiStep,
    required bool hasNextStep,
  }) {
    final primaryLabel = _prompt.isUrlPrompt
        ? 'Accept'
        : (hasNextStep ? 'Next' : 'Submit');
    final primaryEnabled = hasNextStep || _hasAnyAnswer;

    final secondaryStyle = OutlinedButton.styleFrom(
      foregroundColor: colors.textSecondary,
      side: BorderSide(color: colors.borderSubtle),
      minimumSize: const Size(0, 38),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kApprovalInnerRadius),
      ),
    );

    return Row(
      children: [
        if (isMultiStep && _activeIndex > 0) ...[
          OutlinedButton(
            onPressed: () => setState(() => _activeIndex--),
            style: secondaryStyle,
            child: const Text('Back'),
          ),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: FilledButton(
            key: const ValueKey<String>('approval-question-primary'),
            onPressed: primaryEnabled ? _handlePrimaryAction : null,
            style: FilledButton.styleFrom(
              backgroundColor: colors.accentPrimary,
              foregroundColor: colors.accentOnPrimary,
              disabledBackgroundColor: colors.bgSubtle,
              disabledForegroundColor: colors.textMuted,
              minimumSize: const Size(0, 42),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(kApprovalInnerRadius),
              ),
            ),
            child: Text(
              primaryLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        const SizedBox(width: 6),
        OutlinedButton(
          onPressed: () =>
              widget.onDecide(HubApprovalOutcome.elicitationDecline()),
          style: secondaryStyle,
          child: const Text('Decline'),
        ),
        const SizedBox(width: 2),
        TextButton(
          onPressed: () =>
              widget.onDecide(HubApprovalOutcome.elicitationCancel()),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 38),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: Text(
            'Cancel',
            style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
          ),
        ),
      ],
    );
  }
}

final class _StepRibbon extends StatelessWidget {
  const _StepRibbon({
    required this.total,
    required this.activeIndex,
    required this.isAnswered,
    required this.onSelect,
  });

  final int total;
  final int activeIndex;
  final bool Function(int index) isAnswered;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          Text(
            '${activeIndex + 1} / $total',
            style: PolyglotTypography.mono(
              colors.textMuted,
              size: 11,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          for (var i = 0; i < total; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            _StepPill(
              index: i,
              active: i == activeIndex,
              answered: isAnswered(i),
              onTap: () => onSelect(i),
            ),
          ],
        ],
      ),
    );
  }
}

final class _StepPill extends StatelessWidget {
  const _StepPill({
    required this.index,
    required this.active,
    required this.answered,
    required this.onTap,
  });

  final int index;
  final bool active;
  final bool answered;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      selected: active,
      label: 'Question ${index + 1}${answered ? ', answered' : ''}',
      child: GestureDetector(
        key: ValueKey<String>('approval-question-step-$index'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minWidth: 28, minHeight: 26),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: active
                ? colors.bgAccentSubtle
                : (answered
                      ? colors.statusOk.withValues(alpha: 0.14)
                      : colors.bgSubtle),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active
                  ? colors.accentPrimary.withValues(alpha: 0.65)
                  : colors.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${index + 1}',
                style: PolyglotTypography.mono(
                  active
                      ? colors.accentPrimary
                      : (answered ? colors.statusOk : colors.textMuted),
                  size: 11,
                  weight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              if (answered && !active) ...[
                const SizedBox(width: 3),
                Icon(Icons.check_rounded, size: 11, color: colors.statusOk),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _ChoicePill extends StatelessWidget {
  const _ChoicePill({
    required this.option,
    required this.selected,
    required this.multiSelect,
    required this.onTap,
  });

  final UserQuestionOption option;
  final bool selected;
  final bool multiSelect;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 140);

    return Semantics(
      button: true,
      selected: selected,
      label: option.isRecommended
          ? '${option.label}, Recommended'
          : option.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: duration,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: isDark ? 0.72 : 0.90)
                : colors.bgSubtle.withValues(alpha: isDark ? 0.68 : 0.86),
            borderRadius: BorderRadius.circular(kApprovalInnerRadius),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary.withValues(alpha: 0.72)
                  : colors.borderSubtle,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: _SelectionIndicator(
                  selected: selected,
                  multiSelect: multiSelect,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          option.label,
                          style: PolyglotTypography.body(
                            colors.textPrimary,
                            size: 13,
                            weight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        if (option.isRecommended)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: colors.accentPrimary.withValues(
                                alpha: 0.16,
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Recommended',
                              style: PolyglotTypography.uiLabel(
                                colors.accentPrimary,
                                size: 10,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (option.description != null &&
                        option.description!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        option.description!,
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _SelectionIndicator extends StatelessWidget {
  const _SelectionIndicator({
    required this.selected,
    required this.multiSelect,
  });

  final bool selected;
  final bool multiSelect;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        shape: multiSelect ? BoxShape.rectangle : BoxShape.circle,
        borderRadius: multiSelect ? BorderRadius.circular(4) : null,
        color: selected ? colors.accentPrimary : Colors.transparent,
        border: selected
            ? null
            : Border.all(
                color: colors.textMuted.withValues(alpha: 0.72),
                width: 1.4,
              ),
      ),
      child: selected
          ? Center(
              child: multiSelect
                  ? Icon(
                      Icons.check_rounded,
                      size: 12,
                      color: colors.accentOnPrimary,
                    )
                  : Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.accentOnPrimary,
                      ),
                    ),
            )
          : null,
    );
  }
}
