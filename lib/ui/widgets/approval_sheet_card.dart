import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

/// Thumb-ergonomic remote approval card pinned above the mobile composer
/// whenever a remote session is blocked on permission or user elicitation.
final class ApprovalSheetCard extends StatefulWidget {
  const ApprovalSheetCard({
    super.key,
    required this.request,
    required this.onDecide,
    this.pendingCount = 1,
  });

  final HubRemoteApprovalRequest request;
  final void Function(HubApprovalOutcome outcome) onDecide;
  final int pendingCount;

  @override
  State<ApprovalSheetCard> createState() => _ApprovalSheetCardState();
}

final class _ApprovalSheetCardState extends State<ApprovalSheetCard> {
  final TextEditingController _answerController = TextEditingController();

  @override
  void didUpdateWidget(covariant ApprovalSheetCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.approvalId != widget.request.approvalId) {
      _answerController.clear();
    }
  }

  @override
  void dispose() {
    _answerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final req = widget.request;
    final isQuestion = req.kind == 'question';

    return Semantics(
      liveRegion: true,
      label: isQuestion ? 'Input Requested' : 'Permission Required',
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        constraints: const BoxConstraints(maxHeight: 260),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.accentPrimary, width: 1.2),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  StatusDot(
                    color: colors.accentPrimary,
                    size: 7,
                    pulsing: true,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isQuestion ? 'Input Requested' : 'Permission Required',
                      style: PolyglotTypography.uiLabel(
                        colors.accentPrimary,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (widget.pendingCount > 1)
                    KbdBadge(
                      label: '+${widget.pendingCount - 1} more',
                      highlight: true,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (isQuestion)
                _buildQuestionBody(context, req)
              else
                _buildPermissionBody(context, req),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPermissionBody(
    BuildContext context,
    HubRemoteApprovalRequest req,
  ) {
    final colors = context.colors;
    final perm = req.permission;
    final title = perm?.title ?? perm?.toolName ?? 'Tool execution';
    final preview = perm?.commandPreview?.trim();
    final options = perm?.options ?? const <HubRemotePermissionOption>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: PolyglotTypography.body(
            colors.textPrimary,
            size: 14,
            weight: FontWeight.w600,
          ),
        ),
        if (preview != null && preview.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 110),
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: PolyglotTypography.codeBlockCanvas(isDark: context.isDark),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                preview,
                style: PolyglotTypography.mono(colors.textPrimary, size: 11.5),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in options)
              _buildPermissionButton(context, option),
            OutlinedButton(
              onPressed: () =>
                  widget.onDecide(HubApprovalOutcome.permissionCancelled()),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.textSecondary,
                side: BorderSide(color: colors.borderStrong),
                minimumSize: const Size(0, 42),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPermissionButton(
    BuildContext context,
    HubRemotePermissionOption option,
  ) {
    final colors = context.colors;
    final kind = option.kind.toLowerCase();
    final isAllow = kind.startsWith('allow');
    final isReject = kind.startsWith('reject') || kind.startsWith('deny');

    if (isAllow) {
      return FilledButton(
        onPressed: () => widget.onDecide(
          HubApprovalOutcome.permissionSelected(option.optionId),
        ),
        style: FilledButton.styleFrom(
          backgroundColor: colors.accentPrimary,
          foregroundColor: colors.accentOnPrimary,
          minimumSize: const Size(0, 42),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Text(option.name),
      );
    }
    return OutlinedButton(
      onPressed: () => widget.onDecide(
        HubApprovalOutcome.permissionSelected(option.optionId),
      ),
      style: OutlinedButton.styleFrom(
        foregroundColor: isReject ? colors.statusDanger : colors.textPrimary,
        side: BorderSide(
          color: isReject ? colors.statusDanger : colors.borderStrong,
        ),
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      child: Text(option.name),
    );
  }

  Widget _buildQuestionBody(
    BuildContext context,
    HubRemoteApprovalRequest req,
  ) {
    final colors = context.colors;
    final q = req.question ?? const <String, Object?>{};
    final message =
        (q['message'] as String?) ??
        (q['prompt'] as String?) ??
        (q['title'] as String?) ??
        'The remote agent is asking for input.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          message,
          style: PolyglotTypography.body(colors.textPrimary, size: 14),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _answerController,
          minLines: 1,
          maxLines: 3,
          style: PolyglotTypography.body(colors.textPrimary, size: 14),
          decoration: InputDecoration(
            hintText: 'Type your answer…',
            hintStyle: PolyglotTypography.body(colors.textMuted, size: 14),
            filled: true,
            fillColor: colors.bgSubtle,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: colors.borderSubtle),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: colors.borderSubtle),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: () {
                final text = _answerController.text.trim();
                widget.onDecide(
                  HubApprovalOutcome.elicitationAccept(
                    text.isEmpty
                        ? const <String, Object?>{}
                        : <String, Object?>{'answer': text, 'text': text},
                  ),
                );
              },
              style: FilledButton.styleFrom(
                backgroundColor: colors.accentPrimary,
                foregroundColor: colors.accentOnPrimary,
                minimumSize: const Size(0, 42),
              ),
              child: const Text('Submit'),
            ),
            OutlinedButton(
              onPressed: () =>
                  widget.onDecide(HubApprovalOutcome.elicitationDecline()),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.textSecondary,
                side: BorderSide(color: colors.borderStrong),
                minimumSize: const Size(0, 42),
              ),
              child: const Text('Decline'),
            ),
            TextButton(
              onPressed: () =>
                  widget.onDecide(HubApprovalOutcome.elicitationCancel()),
              child: Text(
                'Cancel',
                style: PolyglotTypography.uiLabel(colors.textMuted),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
