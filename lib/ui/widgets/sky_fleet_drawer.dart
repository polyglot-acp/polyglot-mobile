import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'liquid_spring_physics.dart';
import 'polyglot_session_portal.dart';

export 'sky_fleet_buoy.dart';

/// Altitude-2 (`SkyIslandAltitude.ephemeralFocus`) Fleet Drawer listing active
/// detached background tasks with inline **Peek**, direct **Session Jump**,
/// and small-control-only **Per-Task Cancel** (`session.background_task.cancel`)
/// (ADR 0014 + `TD-002b`).
///
/// Safety invariants:
/// - NEVER attaches outward tear-off gestures to large scrollable cards.
/// - Destructive Cancel is strictly isolated to a dedicated `44×44` small
///   control per task with in-flight deduplication.
/// - Zero idle tickers; entrance uses a single one-shot spring bloom.
final class SkyFleetDrawerOverlay extends StatefulWidget {
  const SkyFleetDrawerOverlay({
    super.key,
    required this.controller,
    required this.nodeId,
    required this.sessionId,
    required this.tasks,
    required this.parentEntries,
    required this.bottomClearance,
    required this.onCancelTask,
    required this.onClose,
    this.onOpenPortal,
  });

  final PdaController controller;
  final String nodeId;
  final String sessionId;
  final List<PdaBackgroundTask> tasks;
  final List<HubRemoteTranscriptEntry> parentEntries;
  final double bottomClearance;
  final Future<void> Function(PdaBackgroundTask task) onCancelTask;
  final VoidCallback onClose;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenPortal;

  @override
  State<SkyFleetDrawerOverlay> createState() => _SkyFleetDrawerOverlayState();
}

final class _SkyFleetDrawerOverlayState extends State<SkyFleetDrawerOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bloomController;
  final Set<String> _cancellingTaskIds = <String>{};
  String? _peekedTaskId;
  String? _cancelError;
  bool _bloomStarted = false;

  @override
  void initState() {
    super.initState();
    _bloomController = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(_onBloomTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_bloomStarted) return;
    _bloomStarted = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _bloomController.value = 1.0;
    } else {
      final sim = LiquidSpringPhysics.createReboundSimulation(
        start: 0.0,
        end: 1.0,
        velocity: 0.35,
        spring: SkyIslandTokens.springBuoyantSettle,
        tolerance: SkyIslandTokens.unitTolerance,
      );
      unawaited(_bloomController.animateWith(sim));
    }
  }

  @override
  void dispose() {
    _bloomController
      ..removeListener(_onBloomTick)
      ..dispose();
    super.dispose();
  }

  void _onBloomTick() {
    if (mounted) setState(() {});
  }

  bool _isKnownSessionId(String candidate) {
    for (final node in widget.controller.nodes) {
      if (node.sessions.any((s) => s.id == candidate)) return true;
      if (widget.controller.mirrorFor(node.nodeId, candidate) != null) {
        return true;
      }
    }
    return false;
  }

  MobileSessionPortalDestination? _resolveTaskDestination(
    PdaBackgroundTask task,
  ) {
    final candidate = task.id.trim();
    if (candidate.isEmpty) return null;
    final cleanToolCallId = (task.toolCallId ?? '').trim();
    final allowUncachedSubagent =
        task.kind == 'subagent' &&
        candidate != widget.sessionId.trim() &&
        candidate != cleanToolCallId;
    if (!allowUncachedSubagent && !_isKnownSessionId(candidate)) {
      return null;
    }
    return resolveMobileSessionPortalForController(
      controller: widget.controller,
      target: PolyglotSessionPortalTarget(sessionId: candidate),
      currentNodeId: widget.nodeId,
      currentSessionId: widget.sessionId,
    );
  }

  void _togglePeek(
    PdaBackgroundTask task,
    MobileSessionPortalDestination? destination,
  ) {
    unawaited(HapticFeedback.selectionClick());
    final nextId = _peekedTaskId == task.id ? null : task.id;
    setState(() => _peekedTaskId = nextId);
    if (nextId != null && destination != null) {
      widget.controller.subscribeSession(
        destination.nodeId,
        destination.sessionId,
        trigger: HubSubscribeTrigger.manual,
      );
    }
  }

  void _jumpToDestination(MobileSessionPortalDestination destination) {
    unawaited(HapticFeedback.selectionClick());
    widget.onClose();
    final target = PolyglotSessionPortalTarget(
      sessionId: destination.sessionId,
      nodeId: destination.nodeId,
    );
    if (widget.onOpenPortal != null) {
      widget.onOpenPortal!(target);
    } else {
      openMobileSessionPortal(context, target: target);
    }
  }

  Future<void> _handleCancel(PdaBackgroundTask task) async {
    if (_cancellingTaskIds.contains(task.id)) return;
    unawaited(HapticFeedback.mediumImpact());
    setState(() {
      _cancellingTaskIds.add(task.id);
      _cancelError = null;
    });
    try {
      await widget.onCancelTask(task);
    } catch (err) {
      if (mounted) {
        setState(() => _cancelError = 'Cancel failed: $err');
      }
    } finally {
      if (mounted) {
        setState(() => _cancellingTaskIds.remove(task.id));
      }
    }
  }

  String _formatElapsed(DateTime? startedAt) {
    if (startedAt == null) return '';
    final diff = DateTime.now().toUtc().difference(startedAt.toUtc());
    if (diff.isNegative || diff.inSeconds < 5) return 'now';
    if (diff.inSeconds < 60) return '${diff.inSeconds}s';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    return '${diff.inHours}h';
  }

  IconData _iconForKind(String kind) => switch (kind) {
    'timer' || 'cron' => Icons.schedule_rounded,
    'subagent' => Icons.hub_outlined,
    'monitor' => Icons.radar_rounded,
    'daemon' => Icons.memory_rounded,
    'terminal' => Icons.terminal_rounded,
    'tool_call' => Icons.build_outlined,
    _ => Icons.bolt_rounded,
  };

  String? _resolveInlineToolSnippet(PdaBackgroundTask task) {
    String? catalogFallback;
    for (var i = widget.parentEntries.length - 1; i >= 0; i--) {
      final entry = widget.parentEntries[i];
      if (entry.type != 'tool_call') continue;
      final matches =
          entry.id == task.id ||
          (entry.toolCallId != null &&
              (entry.toolCallId == task.id ||
                  entry.toolCallId == task.toolCallId));
      if (!matches) continue;
      final out = (entry.output ?? entry.text).trim();
      if (out.isNotEmpty) return out;
      // Remote catalog entries intentionally omit raw output until expanded;
      // synthesize a concise catalog snippet without triggering a detail fetch.
      final title = (entry.title ?? '').trim();
      final status = (entry.status ?? '').trim();
      if (title.isNotEmpty || status.isNotEmpty) {
        catalogFallback ??= status.isNotEmpty && title.isNotEmpty
            ? '$title · $status'
            : (title.isNotEmpty ? title : status);
      }
    }
    final detail = task.detail?.trim() ?? '';
    if (detail.isNotEmpty) return detail;
    return catalogFallback;
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final t = _bloomController.value.clamp(0.0, 1.15);
    final opacity = t.clamp(0.0, 1.0);
    final translateY = (1.0 - t) * 18.0;

    return Positioned.fill(
      key: const ValueKey<String>('sky-fleet-drawer-overlay'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final safeBottom = math.max(
            SkyIslandTokens.spaceMd,
            widget.bottomClearance,
          );
          final topSafeInset = MediaQuery.paddingOf(context).top;
          final availableHeight = math.max(
            0.0,
            constraints.maxHeight -
                safeBottom -
                topSafeInset -
                SkyIslandTokens.spaceSm,
          );
          final preferredHeight = math.min(constraints.maxHeight * 0.56, 380.0);
          final maxCardHeight = availableHeight < 180.0
              ? availableHeight
              : math.min(availableHeight, math.max(180.0, preferredHeight));
          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey<String>('sky-fleet-drawer-scrim'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onClose,
                  child: ColoredBox(
                    color: palette.shadowColor.withValues(
                      alpha:
                          (palette.isDark
                              ? SkyIslandTokens.alphaDimmedLabel
                              : SkyIslandTokens.alphaLightTint) *
                          opacity,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: SkyIslandTokens.spaceMd,
                right: SkyIslandTokens.spaceMd,
                bottom: safeBottom,
                child: Opacity(
                  opacity: opacity,
                  child: Transform.translate(
                    offset: Offset(0.0, translateY),
                    child: SkyIslandSurface(
                      key: const ValueKey<String>('sky-fleet-drawer-surface'),
                      altitude: SkyIslandAltitude.ephemeralFocus,
                      radius: SkyIslandTokens.radiusHero,
                      accentColor: palette.studioAccent,
                      rimStrength: SkyIslandTokens.rimStrengthHero,
                      skylightTint: SkyIslandTokens.skylightTintHero,
                      padding: const EdgeInsets.fromLTRB(
                        SkyIslandTokens.spaceMd,
                        SkyIslandTokens.spaceSm,
                        SkyIslandTokens.spaceSm,
                        SkyIslandTokens.spaceMd,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: maxCardHeight),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildHeader(palette),
                            if (_cancelError != null)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: SkyIslandTokens.spaceXxs,
                                  right: SkyIslandTokens.spaceXs,
                                ),
                                child: Text(
                                  _cancelError!,
                                  key: const ValueKey<String>(
                                    'sky-fleet-cancel-error',
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: SkyIslandTokens.monoStyle(
                                    palette.dangerAccent,
                                    size: SkyIslandTokens.textCaption,
                                  ),
                                ),
                              ),
                            const SizedBox(height: SkyIslandTokens.spaceXs),
                            if (widget.tasks.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: SkyIslandTokens.spaceLg,
                                ),
                                child: Text(
                                  'No running background tasks.',
                                  textAlign: TextAlign.center,
                                  style: SkyIslandTokens.monoStyle(
                                    palette.inkMuted,
                                    size: SkyIslandTokens.textLabel,
                                  ),
                                ),
                              )
                            else
                              Flexible(
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  physics: const ClampingScrollPhysics(),
                                  itemCount: widget.tasks.length,
                                  separatorBuilder: (_, _) => const SizedBox(
                                    height: SkyIslandTokens.spaceSm,
                                  ),
                                  itemBuilder: (context, index) =>
                                      _buildTaskCard(
                                        palette,
                                        widget.tasks[index],
                                      ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeader(SkyIslandPalette palette) {
    return Row(
      children: [
        Icon(
          Icons.bolt_rounded,
          size: SkyIslandTokens.iconSizeMd,
          color: palette.studioAccent,
        ),
        const SizedBox(width: SkyIslandTokens.spaceXs),
        Expanded(
          child: Text(
            'BACKGROUND FLEET · ${widget.tasks.length}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SkyIslandTokens.monoStyle(
              palette.studioAccent,
              size: SkyIslandTokens.textLabel,
              weight: FontWeight.w700,
              letterSpacing: SkyIslandTokens.letterSpacingKicker,
            ),
          ),
        ),
        Semantics(
          button: true,
          label: 'Close fleet drawer',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey<String>('sky-fleet-drawer-close'),
              borderRadius: BorderRadius.circular(999.0),
              onTap: widget.onClose,
              child: SizedBox(
                width: 44.0,
                height: 44.0,
                child: Center(
                  child: Icon(
                    Icons.close_rounded,
                    size: SkyIslandTokens.iconSizeLg,
                    color: palette.inkMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTaskCard(SkyIslandPalette palette, PdaBackgroundTask task) {
    final destination = _resolveTaskDestination(task);
    final isPeeked = _peekedTaskId == task.id;
    final isCancelling = _cancellingTaskIds.contains(task.id);
    final elapsed = _formatElapsed(task.startedAt);
    final meta = elapsed.isNotEmpty
        ? '${task.kind.toUpperCase()} · $elapsed'
        : task.kind.toUpperCase();

    return Container(
      key: ValueKey<String>('sky-fleet-task-${task.id}'),
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.spaceMd,
        SkyIslandTokens.spaceSm,
        SkyIslandTokens.spaceSm,
        SkyIslandTokens.spaceSm,
      ),
      decoration: BoxDecoration(
        color: palette.surfaceRecessed.withValues(
          alpha: palette.isDark
              ? SkyIslandTokens.alphaSecondaryLabel
              : SkyIslandTokens.alphaActiveLabel,
        ),
        borderRadius: BorderRadius.circular(
          SkyIslandTokens.innerRadius(
            SkyIslandTokens.radiusHero,
            SkyIslandTokens.spaceSm,
          ),
        ),
        border: Border.all(
          color: isPeeked
              ? palette.studioAccent.withValues(
                  alpha: SkyIslandTokens.alphaHairlineStrong,
                )
              : palette.hairline,
          width: SkyIslandTokens.strokeHairline,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                _iconForKind(task.kind),
                size: SkyIslandTokens.iconSizeMd,
                color: palette.studioAccent,
              ),
              const SizedBox(width: SkyIslandTokens.spaceSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SkyIslandTokens.monoStyle(
                        palette.inkPrimary,
                        size: SkyIslandTokens.textBody,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2.0),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SkyIslandTokens.monoStyle(
                        palette.inkMuted,
                        size: SkyIslandTokens.textMicro,
                        letterSpacing: SkyIslandTokens.letterSpacingKicker,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (isPeeked) ...[
            const SizedBox(height: SkyIslandTokens.spaceSm),
            _buildPeekPanel(palette, task, destination),
          ],
          const SizedBox(height: SkyIslandTokens.spaceXs),
          Row(
            children: [
              _FleetSmallActionButton(
                key: ValueKey<String>('sky-fleet-peek-${task.id}'),
                icon: isPeeked
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                label: isPeeked ? 'Hide' : 'Peek',
                color: palette.inkSecondary,
                onTap: () => _togglePeek(task, destination),
              ),
              if (destination != null) ...[
                const SizedBox(width: SkyIslandTokens.spaceXs),
                _FleetSmallActionButton(
                  key: ValueKey<String>('sky-fleet-jump-${task.id}'),
                  icon: Icons.north_east_rounded,
                  label: 'Open',
                  color: palette.studioAccent,
                  onTap: () => _jumpToDestination(destination),
                ),
              ],
              const Spacer(),
              // ADR 0014 Safety Invariant: destructive Cancel is strictly a
              // dedicated small control (never outward tear-off on cards).
              _FleetSmallActionButton(
                key: ValueKey<String>('sky-fleet-cancel-${task.id}'),
                icon: Icons.stop_circle_outlined,
                label: isCancelling ? 'Stopping…' : 'Cancel',
                color: palette.dangerAccent,
                loading: isCancelling,
                onTap: isCancelling ? null : () => unawaited(_handleCancel(task)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPeekPanel(
    SkyIslandPalette palette,
    PdaBackgroundTask task,
    MobileSessionPortalDestination? destination,
  ) {
    if (destination != null) {
      return ListenableBuilder(
        listenable: widget.controller.sessionListenableFor(
          destination.nodeId,
          destination.sessionId,
        ),
        builder: (context, _) {
          final childMirror = widget.controller.mirrorFor(
            destination.nodeId,
            destination.sessionId,
          );
          final snippet =
              _extractMirrorSnippet(childMirror) ??
              _resolveInlineToolSnippet(task) ??
              'Subscribed — awaiting child output…';
          return _PeekPreviewBox(
            key: ValueKey<String>('sky-fleet-peek-panel-${task.id}'),
            palette: palette,
            text: snippet,
          );
        },
      );
    }
    final snippet =
        _resolveInlineToolSnippet(task) ?? 'Running in background…';
    return _PeekPreviewBox(
      key: ValueKey<String>('sky-fleet-peek-panel-${task.id}'),
      palette: palette,
      text: snippet,
    );
  }

  static String? _extractMirrorSnippet(RemoteSessionMirror? mirror) {
    if (mirror == null || mirror.entries.isEmpty) return null;
    for (var i = mirror.entries.length - 1; i >= 0; i--) {
      final entry = mirror.entries[i];
      final text = (entry.text.isNotEmpty ? entry.text : (entry.output ?? ''))
          .trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }
}

final class _PeekPreviewBox extends StatelessWidget {
  const _PeekPreviewBox({
    super.key,
    required this.palette,
    required this.text,
  });

  final SkyIslandPalette palette;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SkyIslandTokens.spaceSm,
        vertical: SkyIslandTokens.spaceXs,
      ),
      decoration: BoxDecoration(
        color: palette.surfaceBase.withValues(
          alpha: SkyIslandTokens.alphaSecondaryLabel,
        ),
        borderRadius: BorderRadius.circular(SkyIslandTokens.radiusShardCleaved),
        border: Border.all(
          color: palette.hairline,
          width: SkyIslandTokens.strokeHairline,
        ),
      ),
      child: Text(
        text,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: SkyIslandTokens.monoStyle(
          palette.inkSecondary,
          size: SkyIslandTokens.textCaption,
        ),
      ),
    );
  }
}

final class _FleetSmallActionButton extends StatelessWidget {
  const _FleetSmallActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.loading = false,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(999.0),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44.0, minWidth: 44.0),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SkyIslandTokens.spaceSm,
                vertical: SkyIslandTokens.spaceXs,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (loading)
                    SizedBox(
                      width: SkyIslandTokens.iconSizeSm,
                      height: SkyIslandTokens.iconSizeSm,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: color,
                      ),
                    )
                  else
                    Icon(icon, size: SkyIslandTokens.iconSizeSm, color: color),
                  const SizedBox(width: SkyIslandTokens.spaceXxs),
                  Text(
                    label,
                    style: SkyIslandTokens.monoStyle(
                      color,
                      size: SkyIslandTokens.textCaption,
                      weight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
