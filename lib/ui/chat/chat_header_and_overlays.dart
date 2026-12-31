import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_controller.dart';
import '../../state/pda_session_mirror.dart';
import '../knowledge/session_curation_sheet.dart';
import '../sky_islands/sky_island_arc_dial.dart';
import '../widgets/chat_floating_header.dart';
import '../widgets/chat_session_actions_sheet.dart';
import '../widgets/chat_settings_constellation_overlay.dart';
import '../widgets/sky_fleet_drawer.dart';
import '../workspace/sky_islands_stage_controller.dart';
import 'chat_composer_controller.dart';
import 'chat_session_config_controller.dart';
import 'chat_status_banners.dart';
import 'chat_timeline_controller.dart';

/// Owns Altitude-2 overlay open/close notifiers (`SETTINGS`, `Fleet Drawer`),
/// top-arc recede preview state, and derived listenables so toggling overlays
/// never rebuilds the chat timeline.
final class ChatOverlayStateController {
  ChatOverlayStateController({
    required ChatSessionConfigController configController,
    required Listenable composerListenable,
  }) {
    overlayRecedeListenable = Listenable.merge(<Listenable>[
      settingsOpenNotifier,
      fleetDrawerOpenNotifier,
      arcRecedeCanvasNotifier,
    ]);
    altitude2OverlayListenable = Listenable.merge(<Listenable>[
      fleetDrawerOpenNotifier,
      settingsOpenNotifier,
    ]);
    headerCrownListenable = Listenable.merge(<Listenable>[
      configController.optimisticConfigListenable,
      settingsOpenNotifier,
    ]);
    settingsOverlayListenable = Listenable.merge(<Listenable>[
      configController.optimisticConfigListenable,
      composerListenable,
    ]);
  }

  static final ValueNotifier<bool> _kAlwaysFalseDeckOpen = ValueNotifier<bool>(
    false,
  );

  final ValueNotifier<bool> settingsOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> fleetDrawerOpenNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> arcRecedeCanvasNotifier = ValueNotifier<bool>(
    false,
  );

  late final Listenable overlayRecedeListenable;
  late final Listenable altitude2OverlayListenable;
  late final Listenable headerCrownListenable;
  late final Listenable settingsOverlayListenable;

  Offset settingsOriginOffset = Offset.zero;
  bool _wasKeyboardOpen = false;
  bool _disposed = false;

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

  Listenable buildPopScopeListenable(
    ValueListenable<bool>? deckOpenListenable,
  ) => Listenable.merge(<Listenable>[
    deckOpenListenable ?? _kAlwaysFalseDeckOpen,
    settingsOpenNotifier,
    fleetDrawerOpenNotifier,
  ]);

  void collapseAll() {
    settingsOpenNotifier.value = false;
    fleetDrawerOpenNotifier.value = false;
  }

  void dismissSettings() {
    if (settingsOpenNotifier.value) {
      settingsOpenNotifier.value = false;
    }
  }

  /// ADR 0014 §6.2 & Altitude-2 Priority: soft keyboard rising or a
  /// high-priority Approval card immediately auto-collapses Altitude-2
  /// overlays.
  void handleAutoCollapse({
    required bool keyboardOpen,
    required bool hasPendingApprovals,
  }) {
    if ((settingsOpenNotifier.value || fleetDrawerOpenNotifier.value) &&
        ((keyboardOpen && !_wasKeyboardOpen) || hasPendingApprovals)) {
      _setNotifier(settingsOpenNotifier, false);
      _setNotifier(fleetDrawerOpenNotifier, false);
    }
    _wasKeyboardOpen = keyboardOpen;
  }

  void toggleSettingsFromOrigin(
    Offset originOffset, {
    required bool hasPendingApprovals,
  }) {
    if (hasPendingApprovals) {
      settingsOpenNotifier.value = false;
      fleetDrawerOpenNotifier.value = false;
      return;
    }
    settingsOriginOffset = originOffset;
    fleetDrawerOpenNotifier.value = false;
    settingsOpenNotifier.value = !settingsOpenNotifier.value;
  }

  void updateArcPreviewRecede(double canvasDepthT) {
    if (_disposed) return;
    final shouldRecede = canvasDepthT > 0.15;
    if (arcRecedeCanvasNotifier.value != shouldRecede) {
      arcRecedeCanvasNotifier.value = shouldRecede;
    }
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
  }) {
    _setNotifier(settingsOpenNotifier, false);
    _setNotifier(fleetDrawerOpenNotifier, false);
    _setNotifier(arcRecedeCanvasNotifier, false);
  }

  void dispose() {
    _disposed = true;
    settingsOpenNotifier.dispose();
    fleetDrawerOpenNotifier.dispose();
    arcRecedeCanvasNotifier.dispose();
  }
}

/// Intercepts Android/system back navigation so active Altitude-2 overlays
/// (`SETTINGS`, `Fleet Drawer`, and the Singularity Deck) dismiss in priority
/// order before popping the chat route.
final class ChatSessionPopScope extends StatelessWidget {
  const ChatSessionPopScope({
    super.key,
    required this.popScopeListenable,
    required this.overlayController,
    required this.workspaceStage,
    required this.overlaysAllowed,
    required this.child,
  });

  final Listenable popScopeListenable;
  final ChatOverlayStateController overlayController;
  final SkyIslandsStageController? workspaceStage;
  final bool overlaysAllowed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: popScopeListenable,
      builder: (context, child) {
        final settingsActive =
            overlaysAllowed && overlayController.settingsOpenNotifier.value;
        final fleetActive =
            overlaysAllowed &&
            !settingsActive &&
            overlayController.fleetDrawerOpenNotifier.value;
        final deckOpen = workspaceStage?.deckOpenListenable.value ?? false;
        return PopScope(
          canPop: !settingsActive && !fleetActive && !deckOpen,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (settingsActive) {
              overlayController.settingsOpenNotifier.value = false;
            } else if (fleetActive) {
              overlayController.fleetDrawerOpenNotifier.value = false;
            } else if (workspaceStage?.deckOpen ?? false) {
              workspaceStage!.closeDeck();
            }
          },
          child: child!,
        );
      },
      child: child,
    );
  }
}

/// Layer 3 (Altitude 1) Spatial Adaptive Top Arc Header listening locally to
/// optimistic config overrides and settings open state.
final class ChatFloatingHeaderLayer extends StatelessWidget {
  const ChatFloatingHeaderLayer({
    super.key,
    required this.controller,
    required this.frame,
    required this.configController,
    required this.overlayController,
    required this.onCollapseWorkspaceOverlays,
  });

  final PdaController controller;
  final ChatSessionFrame frame;
  final ChatSessionConfigController configController;
  final ChatOverlayStateController overlayController;
  final VoidCallback onCollapseWorkspaceOverlays;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: overlayController.headerCrownListenable,
      builder: (context, _) {
        final settingsPreviewSummary = configController
            .buildSettingsPreviewSummary(
              frame.mirror,
              fallbackSpeakerLabel: frame.fallbackSpeakerLabel,
            );
        return ChatFloatingHeader(
          surface: frame.surface,
          isRoomMode: frame.isRoomMode,
          isSettingsOpen:
              frame.overlaysAllowed &&
              overlayController.settingsOpenNotifier.value,
          title: frame.title,
          badgeText: chatCrownAlertBadgeText(frame.resolvedStatus),
          settingsPreviewSummary: settingsPreviewSummary,
          statusDotColor: frame.isRoomMode
              ? frame.roomDotColor
              : frame.statusColor,
          statusPulsing:
              frame.resolvedStatus.isActive ||
              frame.resolvedStatus.isSyncing ||
              frame.resolvedStatus.phase == PdaRunPhase.needsApproval,
          statusAttention: frame.resolvedStatus.isAttention,
          onModeChanged: (mode) => unawaited(
            controller.setUiMode(
              mode == SkyIslandMode.room ? 'room' : 'studio',
            ),
          ),
          onOpenSettings: (originOffset) {
            FocusScope.of(context).unfocus();
            onCollapseWorkspaceOverlays();
            overlayController.toggleSettingsFromOrigin(
              originOffset,
              hasPendingApprovals: frame.pendingApprovals.isNotEmpty,
            );
          },
          onPreviewChanged: (preview) =>
              overlayController.updateArcPreviewRecede(preview.canvasDepthT),
        );
      },
    );
  }
}

/// Layers 4.8 & 5 (Altitude 2) Fleet Drawer & Borderless SETTINGS Constellation
/// isolated behind a single `ListenableBuilder` so toggling either overlay
/// never rebuilds the chat timeline or disrupts outer `Stack` sizing.
final class ChatAltitude2OverlaysLayer extends StatelessWidget {
  const ChatAltitude2OverlaysLayer({
    super.key,
    required this.controller,
    required this.frame,
    required this.configController,
    required this.composerController,
    required this.overlayController,
    required this.mainlineEntries,
    required this.onApplyConfigOption,
    required this.onSessionDeleted,
  });

  final PdaController controller;
  final ChatSessionFrame frame;
  final ChatSessionConfigController configController;
  final ChatComposerController composerController;
  final ChatOverlayStateController overlayController;
  final List<HubRemoteTranscriptEntry> mainlineEntries;
  final Future<void> Function(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch,
  })
  onApplyConfigOption;
  final VoidCallback onSessionDeleted;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: overlayController.altitude2OverlayListenable,
      builder: (context, _) {
        final settingsOpen = overlayController.settingsOpenNotifier.value;
        final fleetOpen =
            !settingsOpen && overlayController.fleetDrawerOpenNotifier.value;
        if (!settingsOpen && !fleetOpen) {
          return const IgnorePointer(ignoring: true, child: SizedBox.shrink());
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            if (fleetOpen)
              SkyFleetDrawerOverlay(
                controller: controller,
                nodeId: frame.nodeId,
                sessionId: frame.sessionId,
                tasks: frame.runtimeState.runningBackgroundTasks,
                parentEntries: frame.allEntries,
                bottomClearance: frame.dockHeight + 8.0,
                onCancelTask: (task) => controller.cancelBackgroundTask(
                  nodeId: frame.nodeId,
                  sessionId: frame.sessionId,
                  taskId: task.id,
                ),
                onClose: () =>
                    overlayController.fleetDrawerOpenNotifier.value = false,
              ),
            if (settingsOpen)
              ListenableBuilder(
                listenable: overlayController.settingsOverlayListenable,
                builder: (context, _) => _buildSettingsOverlay(context),
              ),
          ],
        );
      },
    );
  }

  Widget _buildSettingsOverlay(BuildContext context) {
    final resolvedConfig = configController.resolveSettingsConfig(frame.mirror);
    final modeOption = resolvedConfig.modeOption;
    final sessionOverlay = controller.knowledgeService.findOverlayForSessionId(
      frame.sessionId,
      preferredNodeId: frame.nodeId,
    );
    final sessionFolder =
        (sessionOverlay?.folderId != null &&
            sessionOverlay!.folderId!.trim().isNotEmpty)
        ? controller.knowledgeService.getFolder(sessionOverlay.folderId!.trim())
        : null;
    final organizeLabel = sessionFolder?.name ?? 'Organize';
    return ChatSettingsConstellationOverlay(
      isRoomMode: frame.isRoomMode,
      isBypassPermissions: resolvedConfig.isBypassPermissions,
      canToggleBypassPermissions: modeOption != null,
      modelOption: resolvedConfig.modelOption,
      effortOption: resolvedConfig.effortOption,
      onApplyConfigOption: onApplyConfigOption,
      onSelectUiMode: (studio) =>
          unawaited(controller.setUiMode(studio ? 'studio' : 'room')),
      onToggleBypassPermissions: (bypass) {
        if (modeOption == null) return;
        final fallbackNonBypass = modeOption.options
            .where(
              (c) =>
                  c.value != ChatSessionConfigController.bypassPermissionsValue,
            )
            .firstOrNull;
        final targetValue = bypass
            ? ChatSessionConfigController.bypassPermissionsValue
            : (fallbackNonBypass?.value ?? 'default');
        unawaited(
          onApplyConfigOption(
            modeOption,
            targetValue,
            deferDispatch: const Duration(milliseconds: 260),
          ),
        );
      },
      onCompact: () {
        overlayController.settingsOpenNotifier.value = false;
        unawaited(composerController.handleCompact());
      },
      onDeleteSession: () =>
          unawaited(composerController.handleDeleteCurrentSession()),
      canDeleteSession: controller.canManageSession(frame.nodeId),
      hasNodeAgents: frame.nodeAgents.isNotEmpty,
      currentAgentLabel: frame.currentAgentLabel,
      onSwitchProvider: () => unawaited(
        composerController.handleSwitchProvider(context, frame.currentAgentId),
      ),
      onConfigureFanout: () => unawaited(
        composerController.handleConfigureFanout(context, frame.currentAgentId),
      ),
      armedFanoutCount: composerController.armedFanout?.targets.length ?? 0,
      showDispatchToggle:
          frame.resolvedStatus.isActive && frame.isLocal && !frame.isRoomMode,
      isSteerMode: composerController.dispatchMode == 'steer',
      onToggleDispatchMode: composerController.toggleDispatchMode,
      organizeLabel: organizeLabel,
      onOrganizeSession: () => unawaited(
        showSessionCurationSheet(
          context,
          knowledgeService: controller.knowledgeService,
          nodeId: frame.nodeId,
          sessionId: frame.sessionId,
          sessionTitle: frame.title,
        ),
      ),
      onResync: () => unawaited(
        controller.forceResyncSession(frame.nodeId, frame.sessionId),
      ),
      onOpenMoreActions: () => unawaited(
        showChatSessionActionsSheet(
          context,
          controller: controller,
          nodeId: frame.nodeId,
          sessionId: frame.sessionId,
          title: frame.title,
          nodeName: frame.nodeName,
          workspacePath: frame.workspacePath,
          modelLabel: frame.fallbackSpeakerLabel,
          entryCount: frame.entryCountFor(mainlineEntries.length),
          statusLabel: frame.resolvedStatus.label,
          entries: mainlineEntries,
          onCompact: composerController.handleCompact,
          onDeleted: onSessionDeleted,
          advancedOptions: resolvedConfig.extraConfigOptions,
          onApplyConfigOption: onApplyConfigOption,
        ),
      ),
      originOffset: overlayController.settingsOriginOffset,
      onClose: () => overlayController.settingsOpenNotifier.value = false,
    );
  }
}
