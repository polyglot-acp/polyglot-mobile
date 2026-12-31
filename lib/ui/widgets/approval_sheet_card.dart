import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_remote_catalog_state.dart';
import 'aerospace_controls.dart';
import 'approval_question_body.dart';

/// Closed local visual/motion constants for the Altitude-2 Interruption Island
/// (ADR 0014 §1 & §4).
const double _kHeroButtonHeight = 44.0;
const double _kSecondaryButtonHeight = 34.0;
const double _kFlickDistanceThreshold = 44.0;
const double _kFlickVelocityThreshold = 260.0;
const double _kMaxFlickVisualDrag = 88.0;
const double _kSkylightBevelStroke = 0.8;
const double _kUndersideLipHeight = 2.5;
const Duration _kFlickSnapDuration = Duration(milliseconds: 180);

/// ADR 0014 Altitude-2 interruption island pinned above the mobile composer
/// whenever a session blocks on permission approval or structured `ask_question`
/// elicitation.
///
/// - **Zero idle tickers:** all feedback animations run strictly on demand.
/// - **Permission fast path:** elevates `Allow Always` into a dual-action hero
///   control (single tap = `Allow Always`; 1 light horizontal flick =
///   `Enable Bypass` + approve), while `Allow Once` and `Deny` sit as
///   lower-weight secondary actions.
/// - **Structured questions:** delegates `kind == 'question'` to
///   [ApprovalQuestionBody] using the canonical `polyglot_core` contract.
final class ApprovalSheetCard extends StatelessWidget {
  const ApprovalSheetCard({
    super.key,
    required this.request,
    required this.onDecide,
    this.onEnableBypassAndDecide,
    this.detailState,
    this.onLoadMoreDetail,
    this.pendingCount = 1,
    this.maxHeight,
  });

  final HubRemoteApprovalRequest request;
  final void Function(HubApprovalOutcome outcome) onDecide;

  /// Optional coordinated escalation callback invoked when the user flicks the
  /// primary `Allow Always` hero control into `Enable Bypass`. When `null`
  /// (e.g., session is already in bypass mode), the hero stays single-action.
  final void Function(HubApprovalOutcome outcome)? onEnableBypassAndDecide;

  /// Optional paginated detail overlay for oversized remote approvals
  /// (`ADR 0007 §4.7`). Decision actions remain immediately clickable even
  /// while additional detail pages remain unloaded.
  final PdaRemoteApprovalDetailState? detailState;

  /// Optional callback invoked when the user taps **Load more** or **Retry**
  /// on an oversized remote approval card.
  final VoidCallback? onLoadMoreDetail;
  final int pendingCount;

  /// Optional viewport-aware maximum height supplied by hosts mounted inside
  /// a [Scaffold] body (where Flutter strips `MediaQuery.viewInsets.bottom`).
  final double? maxHeight;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isQuestion = request.kind == 'question';
    final media = MediaQuery.of(context);
    final usableHeight =
        media.size.height - media.viewInsets.bottom - media.padding.vertical;
    final maxIslandHeight =
        maxHeight ?? (usableHeight * 0.48).clamp(160.0, 380.0);

    return Semantics(
      liveRegion: true,
      label: isQuestion ? 'Input Requested' : 'Permission Required',
      child: _AltitudeTwoIslandSurface(
        accentColor: colors.accentPrimary,
        maxHeight: maxIslandHeight,
        child: Padding(
          padding: const EdgeInsets.all(kApprovalIslandPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildHeader(colors, isQuestion: isQuestion),
              const SizedBox(height: 8),
              Flexible(
                child: isQuestion
                    ? ApprovalQuestionBody(
                        request: request,
                        onDecide: onDecide,
                      )
                    : _buildPermissionBody(context, colors),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(PolyglotColors colors, {required bool isQuestion}) => Row(
    children: [
      // Static Altitude-2 attention beacon (zero idle tickers per ADR 0014).
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: colors.accentPrimary,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          isQuestion ? 'Input Requested' : 'Permission Required',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: PolyglotTypography.uiLabel(
            colors.accentPrimary,
            size: 12,
            weight: FontWeight.w700,
          ),
        ),
      ),
      if (pendingCount > 1)
        KbdBadge(label: '+${pendingCount - 1} more', highlight: true),
    ],
  );

  Widget _buildPermissionBody(BuildContext context, PolyglotColors colors) {
    final perm = request.permission;
    final title = perm?.title ?? perm?.toolName ?? 'Tool execution';
    final detail = detailState;
    final rawPreview = perm?.commandPreview?.trim();
    final preview = (rawPreview != null && rawPreview.isNotEmpty)
        ? rawPreview
        : detail?.commandPreview?.trim();
    final changedFiles = detail?.changedFiles ?? const <ToolFileChangeSummary>[];
    final loadedInlineParts = <String>[
      if (detail != null && detail.loadedText.trim().isNotEmpty)
        detail.loadedText.trim(),
      if (detail != null && detail.loadedTerminalOutput.trim().isNotEmpty)
        detail.loadedTerminalOutput.trim(),
    ];
    final loadedBody = loadedInlineParts.join('\n\n');
    final loadedDiffs = detail?.loadedDiffs ?? const <HubRemoteDiff>[];
    final showPartialBanner =
        detail != null &&
        (detail.hasMoreDetail ||
            detail.isLoadingMore ||
            (detail.loadMoreError?.trim().isNotEmpty ?? false));
    final options = perm?.options ?? const <HubRemotePermissionOption>[];

    final heroOption = _pickHeroAllowOption(options);
    final secondaryOptions = <HubRemotePermissionOption>[
      for (final opt in options)
        if (!identical(opt, heroOption)) opt,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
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
                if (changedFiles.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: [
                      for (final file in changedFiles)
                        if (file.path.trim().isNotEmpty)
                          KbdBadge(
                            label: formatCrossPlatformWorkspaceName(file.path),
                          ),
                    ],
                  ),
                ],
                if (preview != null && preview.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 90),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: PolyglotTypography.codeBlockCanvas(
                        isDark: context.isDark,
                      ),
                      borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                      border: Border.all(color: colors.borderSubtle),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        preview,
                        style: PolyglotTypography.mono(
                          colors.textPrimary,
                          size: 11.5,
                        ),
                      ),
                    ),
                  ),
                ],
                if (loadedBody.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    key: ValueKey<String>(
                      'approval-inline-detail-${request.approvalId}',
                    ),
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 110),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: PolyglotTypography.codeBlockCanvas(
                        isDark: context.isDark,
                      ),
                      borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                      border: Border.all(color: colors.borderSubtle),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        loadedBody,
                        style: PolyglotTypography.mono(
                          colors.textSecondary,
                          size: 11,
                        ),
                      ),
                    ),
                  ),
                ],
                if (loadedDiffs.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  for (final diff in loadedDiffs)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: PolyglotTypography.codeBlockCanvas(
                          isDark: context.isDark,
                        ),
                        borderRadius: BorderRadius.circular(
                          kApprovalInnerRadius,
                        ),
                        border: Border.all(color: colors.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            formatCrossPlatformWorkspaceName(diff.path),
                            style: PolyglotTypography.monoBadge(
                              colors.accentPrimary,
                              size: 10.5,
                            ),
                          ),
                          if (diff.newText.trim().isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              diff.newText.trim(),
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                colors.textSecondary,
                                size: 10.5,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        if (showPartialBanner) ...[
          const SizedBox(height: 6),
          _buildPartialDetailBanner(colors, detail),
        ],
        const SizedBox(height: 8),
        if (heroOption != null) ...[
          _BypassEscalationHeroButton(
            key: const ValueKey<String>('approval-allow-always-hero'),
            approvalId: request.approvalId,
            label: heroOption.name.trim().isNotEmpty
                ? heroOption.name.trim()
                : 'Allow Always',
            onTapAllow: () => onDecide(
              HubApprovalOutcome.permissionSelected(heroOption.optionId),
            ),
            onFlickEnableBypass: onEnableBypassAndDecide == null
                ? null
                : () => onEnableBypassAndDecide!(
                    HubApprovalOutcome.permissionSelected(heroOption.optionId),
                  ),
          ),
          const SizedBox(height: 6),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final option in secondaryOptions)
              _buildSecondaryPermissionButton(colors, option),
            OutlinedButton(
              key: const ValueKey<String>('approval-permission-cancel'),
              onPressed: () =>
                  onDecide(HubApprovalOutcome.permissionCancelled()),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.textMuted,
                side: BorderSide(color: colors.borderSubtle),
                minimumSize: const Size(0, _kSecondaryButtonHeight),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                ),
              ),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPartialDetailBanner(
    PolyglotColors colors,
    PdaRemoteApprovalDetailState detail,
  ) {
    final err = detail.loadMoreError?.trim();
    final hasErr = err != null && err.isNotEmpty;
    final tint = hasErr ? colors.statusDanger : colors.accentSecondary;
    final label = hasErr ? err : 'Content partially shown';
    return Container(
      key: ValueKey<String>('approval-partial-banner-${request.approvalId}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(kApprovalInnerRadius),
        border: Border.all(color: tint.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          if (detail.isLoadingMore)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: colors.accentPrimary,
              ),
            )
          else
            Icon(
              hasErr ? Icons.error_outline_rounded : Icons.info_outline_rounded,
              size: 14,
              color: tint,
            ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              detail.isLoadingMore ? 'Loading more details…' : label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(colors.textSecondary, size: 11),
            ),
          ),
          if (!detail.isLoadingMore && onLoadMoreDetail != null) ...[
            const SizedBox(width: 6),
            InkWell(
              key: ValueKey<String>(
                'approval-load-more-${request.approvalId}',
              ),
              borderRadius: BorderRadius.circular(5),
              onTap: onLoadMoreDetail,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                child: Text(
                  hasErr ? 'Retry' : 'Load more',
                  style: PolyglotTypography.monoBadge(
                    colors.accentPrimary,
                    size: 10.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Elevates canonical `allow_always` to the primary hero slot, falling back
  /// to the first `allow*` option when the provider omits `allow_always`.
  static HubRemotePermissionOption? _pickHeroAllowOption(
    List<HubRemotePermissionOption> options,
  ) {
    for (final opt in options) {
      if (opt.kind.toLowerCase() == 'allow_always') return opt;
    }
    for (final opt in options) {
      if (opt.kind.toLowerCase().startsWith('allow')) return opt;
    }
    return null;
  }

  Widget _buildSecondaryPermissionButton(
    PolyglotColors colors,
    HubRemotePermissionOption option,
  ) {
    final kind = option.kind.toLowerCase();
    final isReject = kind.startsWith('reject') || kind.startsWith('deny');
    return OutlinedButton(
      key: ValueKey<String>('approval-secondary-${option.optionId}'),
      onPressed: () =>
          onDecide(HubApprovalOutcome.permissionSelected(option.optionId)),
      style: OutlinedButton.styleFrom(
        foregroundColor: isReject ? colors.statusDanger : colors.textSecondary,
        backgroundColor: colors.bgSubtle.withValues(alpha: 0.45),
        side: BorderSide(
          color: isReject
              ? colors.statusDanger.withValues(alpha: 0.45)
              : colors.borderSubtle,
        ),
        minimumSize: const Size(0, _kSecondaryButtonHeight),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kApprovalInnerRadius),
        ),
      ),
      child: Text(option.name),
    );
  }
}

/// Smoked-obsidian Altitude-2 Sky Island container with directional top
/// skylight bevel, underside lip, and dual-layer elevation shadows (ADR 0014).
final class _AltitudeTwoIslandSurface extends StatelessWidget {
  const _AltitudeTwoIslandSurface({
    required this.accentColor,
    required this.maxHeight,
    required this.child,
  });

  final Color accentColor;
  final double maxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final radius = BorderRadius.circular(kApprovalOuterRadius);
    final surfaceColor = isDark
        ? colors.bgElevated.withValues(alpha: 0.90)
        : colors.bgElevated.withValues(alpha: 0.96);
    final hairlineColor = accentColor.withValues(alpha: isDark ? 0.48 : 0.56);
    final topBevelColor = isDark
        ? Colors.white.withValues(alpha: 0.14)
        : Colors.white.withValues(alpha: 0.82);
    final undersideLipColor = Colors.black.withValues(
      alpha: isDark ? 0.42 : 0.12,
    );

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: radius,
        border: Border.all(color: hairlineColor, width: 1.0),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.46 : 0.14),
            blurRadius: 24,
            spreadRadius: -4,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        foregroundPainter: _IslandRimPainter(
          outerRadius: kApprovalOuterRadius,
          topBevelColor: topBevelColor,
          undersideLipColor: undersideLipColor,
        ),
        child: child,
      ),
    );
  }
}

final class _IslandRimPainter extends CustomPainter {
  const _IslandRimPainter({
    required this.outerRadius,
    required this.topBevelColor,
    required this.undersideLipColor,
  });

  final double outerRadius;
  final Color topBevelColor;
  final Color undersideLipColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final insetX = math.min(outerRadius * 0.65, size.width * 0.3);
    final startX = insetX;
    final endX = size.width - insetX;
    if (endX <= startX) return;

    final topPaint = Paint()
      ..shader = LinearGradient(
        colors: <Color>[
          topBevelColor.withValues(alpha: 0.0),
          topBevelColor,
          topBevelColor,
          topBevelColor.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.18, 0.82, 1.0],
      ).createShader(Rect.fromLTWH(startX, 0, endX - startX, 2))
      ..strokeWidth = _kSkylightBevelStroke
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(startX, 0.8), Offset(endX, 0.8), topPaint);

    final bottomPaint = Paint()
      ..color = undersideLipColor
      ..style = PaintingStyle.fill;
    canvas.drawRect(
      Rect.fromLTWH(
        0,
        size.height - _kUndersideLipHeight,
        size.width,
        _kUndersideLipHeight,
      ),
      bottomPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _IslandRimPainter oldDelegate) =>
      oldDelegate.outerRadius != outerRadius ||
      oldDelegate.topBevelColor != topBevelColor ||
      oldDelegate.undersideLipColor != undersideLipColor;
}

/// Primary dual-action hero control for permission approvals (ADR 0014 §4):
/// - **Single tap:** commits `Allow Always`.
/// - **Light horizontal flick right:** escalates into `Enable Bypass` + approve
///   in one motion.
final class _BypassEscalationHeroButton extends StatefulWidget {
  const _BypassEscalationHeroButton({
    super.key,
    required this.approvalId,
    required this.label,
    required this.onTapAllow,
    this.onFlickEnableBypass,
  });

  final String approvalId;
  final String label;
  final VoidCallback onTapAllow;
  final VoidCallback? onFlickEnableBypass;

  @override
  State<_BypassEscalationHeroButton> createState() =>
      _BypassEscalationHeroButtonState();
}

final class _BypassEscalationHeroButtonState
    extends State<_BypassEscalationHeroButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _snapController;
  double _dragOffset = 0.0;
  double _snapStartOffset = 0.0;
  bool _crossedThreshold = false;
  bool _dragInvalidated = false;

  bool get _canEscalate => widget.onFlickEnableBypass != null;

  @override
  void initState() {
    super.initState();
    _snapController = AnimationController(
      vsync: this,
      duration: _kFlickSnapDuration,
    )..addListener(_onSnapTick);
  }

  @override
  void didUpdateWidget(covariant _BypassEscalationHeroButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.approvalId != widget.approvalId) {
      _snapController.stop();
      _dragOffset = 0.0;
      _crossedThreshold = false;
      _dragInvalidated = true;
    } else if (!_canEscalate && (_dragOffset != 0.0 || _crossedThreshold)) {
      _snapController.stop();
      _dragOffset = 0.0;
      _crossedThreshold = false;
    }
  }

  @override
  void dispose() {
    _snapController
      ..removeListener(_onSnapTick)
      ..dispose();
    super.dispose();
  }

  void _onSnapTick() {
    final t = Curves.easeOutCubic.transform(_snapController.value);
    setState(() {
      _dragOffset = _snapStartOffset * (1.0 - t);
    });
  }

  void _snapBack() {
    if (_dragOffset == 0.0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() {
        _dragOffset = 0.0;
        _crossedThreshold = false;
      });
      return;
    }
    _snapStartOffset = _dragOffset;
    _crossedThreshold = false;
    _snapController
      ..reset()
      ..forward();
  }

  void _handleDragStart(DragStartDetails details) {
    _dragInvalidated = false;
    if (_snapController.isAnimating) {
      _snapController.stop();
    }
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (!_canEscalate || _dragInvalidated) return;
    final next = (_dragOffset + details.delta.dx).clamp(
      0.0,
      _kMaxFlickVisualDrag,
    );
    final armed = next >= _kFlickDistanceThreshold;
    if (armed && !_crossedThreshold) {
      HapticFeedback.mediumImpact();
    }
    setState(() {
      _dragOffset = next;
      _crossedThreshold = armed;
    });
  }

  void _handleDragEnd(DragEndDetails details) {
    if (!_canEscalate || _dragInvalidated) {
      _dragInvalidated = false;
      return;
    }
    final velocity = details.primaryVelocity ?? 0.0;
    final triggered =
        _dragOffset >= _kFlickDistanceThreshold ||
        (velocity >= _kFlickVelocityThreshold && _dragOffset >= 12.0);
    if (triggered) {
      HapticFeedback.heavyImpact();
      setState(() {
        _dragOffset = 0.0;
        _crossedThreshold = false;
      });
      widget.onFlickEnableBypass?.call();
      return;
    }
    _snapBack();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final progress = (_dragOffset / _kFlickDistanceThreshold).clamp(0.0, 1.0);
    final isArmed = _canEscalate && progress >= 1.0;
    final baseBg = colors.accentPrimary;
    final armedBg = colors.accentSecondary;
    final bgColor = Color.lerp(baseBg, armedBg, progress) ?? baseBg;
    final fgColor = colors.accentOnPrimary;

    return Semantics(
      button: true,
      label: _canEscalate
          ? '${widget.label}. Flick right to enable bypass permissions and approve'
          : widget.label,
      customSemanticsActions: _canEscalate
          ? <CustomSemanticsAction, VoidCallback>{
              const CustomSemanticsAction(label: 'Enable Bypass and approve'):
                  widget.onFlickEnableBypass!,
            }
          : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onTapAllow();
        },
        onHorizontalDragStart: _canEscalate ? _handleDragStart : null,
        onHorizontalDragUpdate: _canEscalate ? _handleDragUpdate : null,
        onHorizontalDragEnd: _canEscalate ? _handleDragEnd : null,
        onHorizontalDragCancel: _canEscalate ? _snapBack : null,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(kApprovalInnerRadius),
          child: SizedBox(
            height: _kHeroButtonHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(kApprovalInnerRadius),
                  ),
                ),
                if (_canEscalate && progress > 0)
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: progress,
                    child: ColoredBox(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Transform.translate(
                    offset: Offset(_dragOffset * 0.18, 0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (isArmed) ...[
                          Icon(Icons.bolt_rounded, size: 17, color: fgColor),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Release · Enable Bypass',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                fgColor,
                                size: 13.5,
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ] else ...[
                          Flexible(
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                fgColor,
                                size: 13.5,
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (_canEscalate) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '· flick → Enable Bypass',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  fgColor.withValues(alpha: 0.84),
                                  size: 11.5,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ],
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
}
