import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../knowledge/mobile_knowledge_service.dart';
import '../state/pda_controller.dart';
import '../state/pda_self_updater.dart';
import '../state/pda_session_mirror.dart';
import '../state/pda_settings_store.dart';
import '../state/pda_voice_audio_bridge.dart';
import '../state/pda_voice_models.dart';
import '../state/pda_voice_stt.dart';
import '../state/quoted_prompt_parser.dart';
import '../state/singularity_workspace_controller.dart';
import 'chat_screen.dart';
import 'home/home_knowledge_feed.dart';
import 'home/home_omnibar.dart';
import 'home/home_projects_overlay.dart';
import 'home/home_session_feed_rows.dart';
import 'home/home_session_models.dart';
import 'home/home_settings_constellation.dart';
import 'knowledge/chat_knowledge_ui_controller.dart';
import 'knowledge/floating_tag_island.dart';
import 'knowledge/knowledge_card_pill.dart';
import 'knowledge/knowledge_card_sheet.dart';
import 'knowledge/knowledge_compaction_sheet.dart';
import 'knowledge/knowledge_folder_sheet.dart';
import 'knowledge/knowledge_home_filter_bar.dart';
import 'pairing_screen.dart';
import 'settings/settings_automation_cards.dart';
import 'sheets/local_providers_sheet.dart';
import 'sheets/settings_sheet.dart';
import 'sky_islands/sky_island_arc_dial.dart';
import 'sky_islands/sky_island_surface.dart';
import 'sky_islands/sky_island_tokens.dart';
import 'sky_islands/sky_island_top_crown.dart';
import 'widgets/aerospace_controls.dart';
import 'widgets/liquid_spring_physics.dart';
import 'widgets/polyglot_surface_theme.dart';
import 'widgets/room_style.dart';
import 'widgets/session_action_dialogs.dart';
import 'workspace/singularity_mass_slot.dart';
import 'workspace/sky_islands_overlay_layers.dart';
import 'workspace/sky_islands_stage_controller.dart';

part 'nodes_sessions_screen_actions.dart';
part 'nodes_sessions_screen_feed.dart';
part 'nodes_sessions_screen_voice.dart';
part 'nodes_sessions_screen_workspace.dart';

/// Unified Sky Islands Home screen merging Room and Studio into ONE `Scaffold`,
/// ONE `ScrollController`, and ONE canonical session stream (Baton 2).
///
/// - **Top Sky:** Centered translucent [SkyIslandTopCrown] (`• Polyglot`)
///   sharing Baton 1's exact [SkyIslandTopArcDial] muscle memory (Stage-1 drag
///   toggles `ROOM <-> STUDIO`; Tap / Stage-2 drag blooms
///   [HomeSettingsConstellationOverlay] with `DEVICE` filter, `MODE` flip,
///   `PROJECTS` manager, and open-sky buoys).
/// - **Middle Body:** Only Alive (`Running / Needs-Approval / Pinned`) sessions
///   render as elevated `SkyIslandSurface` cards; regular history flows as
///   airy open-canvas editorial rows under `TODAY / YESTERDAY / EARLIER`.
/// - **Bottom Sky:** Translucent lone [HomeOmnibar] anchored to `(Node · Project)`
///   or `General` (`→` / tap sends immediately, `←` morphs inline to Search,
///   `↑` blooms Target Constellation, `160ms` border hold captures voice).
/// - **Cross-Page Black Hole:** Long-press + drag peels any session row into a
///   Floating Session Reference Card that drops into Home's bottom-right Black
///   Hole (persisting into any `ChatScreen` as `@session:<id>`) OR directly
///   onto the Home Omnibar.
final class NodesSessionsScreen extends StatefulWidget {
  const NodesSessionsScreen({super.key, required this.controller});

  final PdaController controller;

  @override
  State<NodesSessionsScreen> createState() => _NodesSessionsScreenState();
}

final class _NodesSessionsScreenState extends State<NodesSessionsScreen>
    with TickerProviderStateMixin {
  static final ValueNotifier<bool> _kAlwaysFalse = ValueNotifier<bool>(false);

  final ScrollController _scrollController = ScrollController();
  final ScrollController _knowledgeScrollController = ScrollController();
  final PageController _worldPageController = PageController(initialPage: 0);
  final TextEditingController _omnibarController = TextEditingController();
  final FocusNode _omnibarFocusNode = FocusNode();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final GlobalKey _stackKey = GlobalKey();

  final ValueNotifier<bool> _settingsOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _projectsOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _targetConstellationOpenNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _searchModeNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _arcRecedeCanvas = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _peelLiftLockedNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<double> _omnibarDockHeightNotifier =
      ValueNotifier<double>(92.0);
  final ValueNotifier<PdaVoiceRecordingSnapshot> _voiceSnapshotNotifier =
      ValueNotifier<PdaVoiceRecordingSnapshot>(
        PdaVoiceRecordingSnapshot.inactive,
      );

  late final AnimationController _crownMorphController;
  int _crownMorphSeq = 0;

  late Listenable _homeListenable;
  late Listenable _overlayRecedeListenable;
  late Listenable _popScopeListenable;

  HomeWorld _activeWorld = HomeWorld.sessions;
  String _searchQuery = '';
  String _selectedDeviceFilter = kHomeDeviceFilterAll;
  KnowledgeHomeFilterState _knowledgeFilter = const KnowledgeHomeFilterState();
  HomeOmnibarTarget? _selectedTarget;
  Offset _settingsOriginOffset = Offset.zero;
  bool _omnibarFocused = false;
  bool _sending = false;
  bool _creatingWorkspaceSession = false;

  final List<WorkspaceCardItem> _attachedSessionRefs = <WorkspaceCardItem>[];
  SkyIslandsStageController? _workspaceStage;
  late ChatKnowledgeUiController _knowledgeUi;

  // Home Omnibar voice capture state.
  PdaVoiceSttSession? _voiceSttSession;
  StreamSubscription<VoicePcmFrame>? _voicePcmSub;
  StreamSubscription<PdaVoiceSttUpdate>? _voiceSttSub;
  bool _voiceStarting = false;
  bool _voicePointerDown = false;
  int _voiceGestureSeq = 0;
  int? _voiceActiveStartSeq;
  Offset? _voiceHoldOrigin;
  PdaStagedVoiceClip? _stagedVoiceClip;
  int _omnibarSwallowEpoch = 0;

  PdaController get _controller => widget.controller;

  PdaVoiceRecordingSnapshot get _voiceSnapshot => _voiceSnapshotNotifier.value;
  set _voiceSnapshot(PdaVoiceRecordingSnapshot value) {
    _voiceSnapshotNotifier.value = value;
  }

  void _updateState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  @override
  void initState() {
    super.initState();
    _crownMorphController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _homeListenable = Listenable.merge(<Listenable>[
      widget.controller.nodesListenable,
      widget.controller.settingsListenable,
      widget.controller.knowledgeService,
      widget.controller.selfUpdater,
    ]);
    _overlayRecedeListenable = Listenable.merge(<Listenable>[
      _settingsOpenNotifier,
      _projectsOpenNotifier,
      _arcRecedeCanvas,
    ]);
    _omnibarFocusNode.addListener(_onOmnibarFocusChanged);
    widget.controller.settingsListenable.addListener(_onWorkspaceSettingChanged);
    widget.controller.voiceCancelEpoch.addListener(
      _handleVoiceBackgroundCancel,
    );
    _syncWorkspaceController();
    _initHomeKnowledgeUi();
  }

  @override
  void didUpdateWidget(covariant NodesSessionsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.settingsListenable.removeListener(
        _onWorkspaceSettingChanged,
      );
      oldWidget.controller.voiceCancelEpoch.removeListener(
        _handleVoiceBackgroundCancel,
      );
      _disposeWorkspaceController();
      _homeListenable = Listenable.merge(<Listenable>[
        widget.controller.nodesListenable,
        widget.controller.settingsListenable,
        widget.controller.knowledgeService,
        widget.controller.selfUpdater,
      ]);
      widget.controller.settingsListenable.addListener(
        _onWorkspaceSettingChanged,
      );
      widget.controller.voiceCancelEpoch.addListener(
        _handleVoiceBackgroundCancel,
      );
      _syncWorkspaceController();
      _disposeHomeKnowledgeUi();
      _initHomeKnowledgeUi();
    }
  }

  @override
  void dispose() {
    widget.controller.settingsListenable.removeListener(
      _onWorkspaceSettingChanged,
    );
    widget.controller.voiceCancelEpoch.removeListener(
      _handleVoiceBackgroundCancel,
    );
    unawaited(_voicePcmSub?.cancel());
    _voicePcmSub = null;
    unawaited(_voiceSttSub?.cancel());
    _voiceSttSub = null;
    if (_voiceSnapshot.isRecording || _voiceStarting) {
      unawaited(_cleanupVoiceCapture(cancelNative: true));
    }
    if (_stagedVoiceClip != null) {
      _deleteOrphanVoiceFileQuietly(_stagedVoiceClip!.artifact.localPath);
      _stagedVoiceClip = null;
    }
    _disposeWorkspaceController();
    _disposeHomeKnowledgeUi();
    _omnibarFocusNode
      ..removeListener(_onOmnibarFocusChanged)
      ..dispose();
    _omnibarController.dispose();
    _searchFocusNode.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    _knowledgeScrollController.dispose();
    _worldPageController.dispose();
    _crownMorphController.dispose();
    _settingsOpenNotifier.dispose();
    _projectsOpenNotifier.dispose();
    _targetConstellationOpenNotifier.dispose();
    _searchModeNotifier.dispose();
    _arcRecedeCanvas.dispose();
    _peelLiftLockedNotifier.dispose();
    _omnibarDockHeightNotifier.dispose();
    _voiceSnapshotNotifier.dispose();
    super.dispose();
  }

  void _pulseCrownMorph() {
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _crownMorphController.value = 0.0;
      return;
    }
    final seq = ++_crownMorphSeq;
    _crownMorphController
      ..stop()
      ..value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: -2.2,
      spring: SkyIslandTokens.springTautDetent,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _crownMorphController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _crownMorphSeq) return;
        _crownMorphController.value = 0.0;
      }),
    );
  }

  void _onOmnibarFocusChanged() {
    final next = _omnibarFocusNode.hasFocus;
    if (next == _omnibarFocused) return;
    setState(() => _omnibarFocused = next);
    if (next && _targetConstellationOpenNotifier.value) {
      _targetConstellationOpenNotifier.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _popScopeListenable,
      builder: (context, child) {
        final hasOpenOverlay =
            _projectsOpenNotifier.value ||
            _settingsOpenNotifier.value ||
            (_workspaceStage?.deckOpen ?? false) ||
            _targetConstellationOpenNotifier.value ||
            _searchModeNotifier.value;
        return PopScope(
          canPop: !hasOpenOverlay,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _handlePopIntercept();
          },
          child: child!,
        );
      },
      child: ListenableBuilder(
        listenable: _homeListenable,
        builder: (context, _) => _buildHomeScaffold(context),
      ),
    );
  }

  Widget _buildHomeScaffold(BuildContext context) {
    final colors = context.colors;
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final roomStyle = RoomStyle.fromPack(
      _controller.roomPack,
      brightness: brightness,
    );
    final isRoomMode = _controller.isRoomMode;
    final surface = context.surfaceThemeFor(
      isRoomMode: isRoomMode,
      roomStyle: roomStyle,
    );
    final nodes = _controller.nodes;
    final connState = _controller.connectionState;
    final isLocalOnly = !_controller.isPaired && _controller.localOnlyMode;

    HubNodeInfo? localNode;
    var totalProjects = 0;
    final canonicalItems = <HomeSessionItem>[];
    for (final node in nodes) {
      if (isHomeLocalNode(node)) localNode = node;
      totalProjects += node.projects.length;
      for (final session in node.sessions) {
        canonicalItems.add(_projectSession(node, session));
      }
    }
    canonicalItems.sort(_compareHomeItems);

    final effectiveDeviceFilter =
        (_selectedDeviceFilter == kHomeDeviceFilterAll ||
            nodes.any((n) => n.nodeId == _selectedDeviceFilter))
        ? _selectedDeviceFilter
        : kHomeDeviceFilterAll;
    final queryLower = _searchQuery.trim().toLowerCase();
    final knowledgeService = _controller.knowledgeService;
    final aliasResolver = knowledgeService.engine.aliasResolver;
    final folders = knowledgeService.listFolders(includeArchived: false);
    final availableTags = knowledgeService.listTags(includePruned: false);
    final tagAliases = knowledgeService.store.listAliases();

    final rawSelectedFolderId = _knowledgeFilter.selectedFolderId?.trim();
    final String? effectiveFolderId;
    if (rawSelectedFolderId == null || rawSelectedFolderId.isEmpty) {
      effectiveFolderId = null;
    } else if (rawSelectedFolderId == kKnowledgeInboxFolderId) {
      effectiveFolderId = kKnowledgeInboxFolderId;
    } else if (folders.any((f) => f.id == rawSelectedFolderId)) {
      effectiveFolderId = rawSelectedFolderId;
    } else {
      effectiveFolderId = null;
    }

    final effectiveFilter = effectiveFolderId == _knowledgeFilter.selectedFolderId
        ? _knowledgeFilter
        : _knowledgeFilter.copyWith(selectedFolderId: effectiveFolderId);

    final allowCrossNodeInRoom =
        effectiveFilter.hasFolderFilter || effectiveFilter.hasTagFilter;

    final baseItems = canonicalItems
        .where((item) {
          if (isRoomMode &&
              !allowCrossNodeInRoom &&
              effectiveDeviceFilter == kHomeDeviceFilterAll &&
              queryLower.isEmpty) {
            if (!item.isLocal && !item.isPinned) return false;
          }
          if (effectiveDeviceFilter != kHomeDeviceFilterAll &&
              item.node.nodeId != effectiveDeviceFilter) {
            return false;
          }
          return _matchesQuery(item, queryLower, aliasResolver: aliasResolver);
        })
        .toList(growable: false);

    final now = DateTime.now();
    final visibleItems = baseItems
        .where(
          (item) => matchesKnowledgeHomeFilter(
            filter: effectiveFilter,
            updatedAt: item.updatedAt,
            overlay: item.knowledgeOverlay,
            aliasResolver: aliasResolver,
            now: now,
          ),
        )
        .toList(growable: false);

    final visibleKnowledgeCards = knowledgeService.searchCards(
      _searchQuery,
      folderId: effectiveFolderId,
      tags: effectiveFilter.effectiveTagIds,
      callerFolderId: effectiveFolderId != null &&
              effectiveFolderId != kKnowledgeInboxFolderId
          ? effectiveFolderId
          : '',
      limit: 100,
    );

    final activeTagChips = effectiveFilter.effectiveTagIds
        .map(
          (id) => FloatingTagChipItem(
            id: id,
            label: displayKnowledgeTagName(knowledgeService, id),
          ),
        )
        .where((chip) => chip.label.isNotEmpty)
        .toList(growable: false);

    final hiddenRemoteCount =
        (isRoomMode &&
            !allowCrossNodeInRoom &&
            effectiveDeviceFilter == kHomeDeviceFilterAll &&
            queryLower.isEmpty)
        ? canonicalItems.length - baseItems.length
        : 0;

    final aliveItems = visibleItems
        .where((item) => item.isAliveIsland)
        .toList(growable: false);
    final editorialItems = visibleItems
        .where((item) => !item.isAliveIsland)
        .toList(growable: false);

    final anyActive = canonicalItems.any((i) => i.isActive);
    final anyApproval = canonicalItems.any((i) => i.needsApproval);
    final isConnecting =
        !isLocalOnly && connState == HubRelayConnectionState.connecting;
    final isConnectionError =
        !isLocalOnly && connState == HubRelayConnectionState.error;
    final isOffline =
        !isLocalOnly &&
        nodes.isEmpty &&
        (connState == HubRelayConnectionState.disconnected ||
            connState == HubRelayConnectionState.error);

    final statusDotColor = anyApproval
        ? colors.accentSecondary
        : isConnectionError
        ? colors.statusDanger
        : (isConnecting || anyActive)
        ? (isRoomMode ? roomStyle.accentWarm : colors.statusOk)
        : colors.textMuted;

    final activeFolderLabel = effectiveFolderId == null
        ? null
        : effectiveFolderId == kKnowledgeInboxFolderId
        ? 'Inbox'
        : knowledgeService.getFolder(effectiveFolderId)?.name;
    final baseSessionsTitle = isRoomMode
        ? roomStyle.text('home.title', fallback: 'Polyglot')
        : 'Polyglot';
    final headerTitle = switch (_activeWorld) {
      HomeWorld.sessions => activeFolderLabel ?? baseSessionsTitle,
      HomeWorld.knowledge =>
        activeFolderLabel != null
            ? '$activeFolderLabel · Knowledge'
            : 'Knowledge',
    };
    final activeDeviceLabel = effectiveDeviceFilter == kHomeDeviceFilterAll
        ? null
        : nodes
              .where((n) => n.nodeId == effectiveDeviceFilter)
              .map(shortHomeNodeLabel)
              .firstOrNull;
    final activeTarget = _resolveActiveTarget(nodes);
    final topClearance = skyIslandTopCrownClearance(context);
    final tagRailClearance = activeTagChips.isNotEmpty
        ? kFloatingTagIslandRailHeight
        : 0.0;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 80.0;

    return Scaffold(
      key: const ValueKey<String>('home-archipelago-scaffold'),
      backgroundColor: surface.paperBackground,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final stageSize = Size(constraints.maxWidth, constraints.maxHeight);
          _workspaceStage?.updateViewport(
            size: stageSize,
            padding: viewPadding,
            bottomDockHeight: _omnibarDockHeightNotifier.value,
            keyboardOpen: keyboardOpen,
            nextWarmAccent: surface.accent,
            nextFocusAccent: surface.accentSecondary,
          );

          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _workspaceStage?.onStagePointerDown,
            onPointerMove: _workspaceStage?.onStagePointerMove,
            onPointerUp: _workspaceStage?.onStagePointerUp,
            onPointerCancel: _workspaceStage?.onStagePointerCancel,
            child: Stack(
              key: _stackKey,
              children: [
                // Altitude-0 canvas feed (recedes subtly when Altitude-2 opens).
                ListenableBuilder(
                  listenable: _overlayRecedeListenable,
                  builder: (context, child) {
                    final receded =
                        _settingsOpenNotifier.value ||
                        _projectsOpenNotifier.value ||
                        _arcRecedeCanvas.value;
                    final scale = receded
                        ? SkyIslandTokens.canvasRecedeScale
                        : 1.0;
                    return AnimatedScale(
                      scale: scale,
                      duration: disableAnimations
                          ? Duration.zero
                          : SkyIslandTokens.chromeMorphDuration,
                      curve: Curves.easeOutCubic,
                      child: child,
                    );
                  },
                  child: NotificationListener<ScrollStartNotification>(
                    onNotification: (_) {
                      if (_targetConstellationOpenNotifier.value) {
                        _targetConstellationOpenNotifier.value = false;
                      }
                      return false;
                    },
                    child: _buildPeerWorldPager(
                      context,
                      surface: surface,
                      roomStyle: roomStyle,
                      isRoomMode: isRoomMode,
                      localNode: localNode,
                      aliveItems: aliveItems,
                      editorialItems: editorialItems,
                      knowledgeCards: visibleKnowledgeCards,
                      isLocalOnly: isLocalOnly,
                      connState: connState,
                      isConnecting: isConnecting && nodes.isEmpty,
                      isOffline: isOffline,
                      isConnectionError: isConnectionError,
                      queryLower: queryLower,
                      hasActiveDeviceFilter:
                          effectiveDeviceFilter != kHomeDeviceFilterAll,
                      hasActiveKnowledgeFilter:
                          effectiveFilter.hasNarrowingFilter,
                      hiddenRemoteCount: hiddenRemoteCount,
                      topClearance: topClearance + tagRailClearance,
                    ),
                  ),
                ),

                // Top Sky — Unified Centered Translucent Crown (morphs cleanly
                // across Sessions ⇄ Knowledge and active folder while keeping
                // the 360° pull dial 100% intact).
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: AnimatedBuilder(
                    animation: _crownMorphController,
                    builder: (context, child) {
                      final morphT = disableAnimations
                          ? 0.0
                          : _crownMorphController.value.clamp(0.0, 1.0);
                      if (morphT <= 0.005) return child!;
                      final scale = LiquidSpringPhysics.squashAndStretch(
                        morphT,
                        compressFactor: 0.035,
                        expandFactor: 0.035,
                      );
                      return Transform(
                        alignment: Alignment.topCenter,
                        transform: Matrix4.diagonal3Values(
                          scale.scaleX,
                          scale.scaleY,
                          1.0,
                        ),
                        child: child,
                      );
                    },
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _settingsOpenNotifier,
                      builder: (context, settingsOpen, _) => SkyIslandTopCrown(
                        dialKey: const ValueKey<String>('home-top-arc-dial'),
                        surface: surface,
                        isRoomMode: isRoomMode,
                        title: headerTitle,
                        badgeText: activeDeviceLabel,
                        statusDotColor: statusDotColor,
                        statusPulsing: isConnecting || anyActive,
                        statusAttention: anyApproval || isConnectionError,
                        isSettingsOpen: settingsOpen,
                        settingsPreviewSummary:
                            '${nodes.length} ${nodes.length == 1 ? 'device' : 'devices'} · $totalProjects projects',
                        onModeChanged: (mode) => unawaited(
                          _controller.setUiMode(
                            mode == SkyIslandMode.studio
                                ? PdaSettings.uiModeStudio
                                : PdaSettings.uiModeRoom,
                          ),
                        ),
                        onOpenSettings: (origin) {
                          _workspaceStage?.closeDeck();
                          _targetConstellationOpenNotifier.value = false;
                          _projectsOpenNotifier.value = false;
                          _settingsOriginOffset = origin;
                          _settingsOpenNotifier.value =
                              !_settingsOpenNotifier.value;
                        },
                        onPreviewChanged: (preview) {
                          final next =
                              preview.active && preview.canvasDepthT > 0.1;
                          if (_arcRecedeCanvas.value != next) {
                            _arcRecedeCanvas.value = next;
                          }
                        },
                      ),
                    ),
                  ),
                ),

                // Gravity-rail Floating Tag Island (multi-tag AND filter).
                if (activeTagChips.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    top: topClearance + 2.0,
                    child: Center(
                      child: FloatingTagIsland(
                        tags: activeTagChips,
                        isRoomMode: isRoomMode,
                        onRemoveTag: _handleRemoveTagFilter,
                        onDismissAll: _handleClearTagFilters,
                      ),
                    ),
                  ),

                // Bottom Sky — Translucent Lone Home Omnibar + Black Hole Slot.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ListenableBuilder(
                    listenable: Listenable.merge(<Listenable>[
                      _searchModeNotifier,
                      _targetConstellationOpenNotifier,
                      _voiceSnapshotNotifier,
                      _workspaceStage?.composerDropArmedListenable ??
                          _kAlwaysFalse,
                    ]),
                    builder: (context, _) => HomeOmnibar(
                      surface: surface,
                      roomStyle: roomStyle,
                      isRoomMode: isRoomMode,
                      nodes: nodes,
                      target: activeTarget,
                      textController: _omnibarController,
                      focusNode: _omnibarFocusNode,
                      isFocused: _omnibarFocused,
                      isSending: _sending,
                      isSearchMode: _searchModeNotifier.value,
                      searchController: _searchController,
                      searchFocusNode: _searchFocusNode,
                      isTargetConstellationOpen:
                          _targetConstellationOpenNotifier.value,
                      attachedSessionRefs: _attachedSessionRefs,
                      voiceSnapshot: _voiceSnapshot,
                      isVoiceStarting: _voiceStarting,
                      voicePlaybackListenable:
                          _controller.voicePlaybackListenable,
                      stagedVoiceClip: _stagedVoiceClip,
                      onToggleStagedVoicePlay: () =>
                          unawaited(_toggleStagedVoicePlayback()),
                      onRemoveStagedVoiceClip: _removeStagedVoiceClip,
                      activeWorld: _activeWorld,
                      availableTags: availableTags,
                      tagAliases: tagAliases,
                      activeTagIds: effectiveFilter.effectiveTagIds,
                      onSelectTagFilter: _handleAddTagFilter,
                      isDropTargetArmed:
                          _workspaceStage?.composerDropArmedListenable.value ??
                          false,
                      swallowPulseEpoch: _omnibarSwallowEpoch,
                      singularitySlot: _buildHomeSingularitySlot(
                        surface: surface,
                        isDark: isDark,
                      ),
                      onHeightChanged: (h) {
                        if ((_omnibarDockHeightNotifier.value - h).abs() > 1.0) {
                          _omnibarDockHeightNotifier.value = h;
                          _workspaceStage?.updateViewport(
                            size: stageSize,
                            padding: viewPadding,
                            bottomDockHeight: h,
                            keyboardOpen: keyboardOpen,
                          );
                        }
                      },
                      onSend: () =>
                          unawaited(_dispatchOmnibarCreateAndSend()),
                      onEnterSearchMode: _enterSearchMode,
                      onExitSearchMode: _exitSearchMode,
                      onSearchChanged: (value) =>
                          setState(() => _searchQuery = value),
                      onToggleTargetConstellation: (open) {
                        if (open) {
                          _workspaceStage?.closeDeck();
                          _settingsOpenNotifier.value = false;
                          _projectsOpenNotifier.value = false;
                          if (_omnibarFocusNode.hasFocus) {
                            _omnibarFocusNode.unfocus();
                          }
                        }
                        _targetConstellationOpenNotifier.value = open;
                      },
                      onSelectTarget: (target) =>
                          setState(() => _selectedTarget = target),
                      onManageProjects: () {
                        _workspaceStage?.closeDeck();
                        _settingsOpenNotifier.value = false;
                        _targetConstellationOpenNotifier.value = false;
                        _projectsOpenNotifier.value = true;
                      },
                      onRemoveAttachedRef: (cardId) => setState(
                        () => _attachedSessionRefs.removeWhere(
                          (c) => c.id == cardId,
                        ),
                      ),
                      onVoiceHoldStart: (globalPos) {
                        _voicePointerDown = true;
                        _voiceHoldOrigin = globalPos;
                        final seq = ++_voiceGestureSeq;
                        unawaited(_startVoiceHoldRecording(seq));
                      },
                      onVoicePointerMove: (event) {
                        final origin = _voiceHoldOrigin;
                        if (origin != null) {
                          _updateVoiceHoldGesture(event.position - origin);
                        }
                      },
                      onVoicePointerUp: (_) {
                        _voicePointerDown = false;
                        unawaited(_endVoiceHoldGesture());
                      },
                      onVoicePointerCancel: (_) {
                        _voicePointerDown = false;
                        unawaited(_abortVoiceHoldGesture());
                      },
                      onVoiceCancel: () => unawaited(_cancelVoiceRecording()),
                      onVoiceSend: () =>
                          unawaited(_finishAndSendVoiceRecording()),
                      onVoiceStageClip: () =>
                          unawaited(_finishAndStageVoiceRecording()),
                      onVoiceLockHandsFree: _lockVoiceHandsFree,
                    ),
                  ),
                ),

                // Compact non-chat Knowledge Card Pill (undo / inspect feedback).
                _buildHomeKnowledgeFeedbackPill(
                  surface: surface,
                  topClearance: topClearance + tagRailClearance,
                ),

                // Cross-page Singularity Deck Sheet above Home Omnibar.
                if (_workspaceStage != null)
                  ValueListenableBuilder<double>(
                    valueListenable: _omnibarDockHeightNotifier,
                    builder: (context, dockHeight, _) =>
                        ValueListenableBuilder<bool>(
                          valueListenable: _knowledgeUi.crystallizingNotifier,
                          builder: (context, crystallizing, _) =>
                              SkyIslandsDeckOverlay(
                                stageController: _workspaceStage!,
                                surface: surface,
                                isDark: isDark,
                                currentSessionId: '',
                                stageSize: stageSize,
                                bottomClearance: dockHeight,
                                onQuoteAll: _handleWorkspaceQuoteAll,
                                onQuoteCards: (cards) =>
                                    _handleAttachWorkspaceCardsToOmnibar(
                                      cards,
                                      consumeFromSingularity: true,
                                    ),
                                onOpenNewSession: () =>
                                    unawaited(_handleWorkspaceNewSession()),
                                creatingNewSession: _creatingWorkspaceSession,
                                onCrystallizeToKb: () =>
                                    unawaited(_handleHomeCrystallizeToKb()),
                                crystallizingToKb: crystallizing,
                                onCopyMarkdown: _handleWorkspaceCopyMarkdown,
                                knowledgeService: _controller.knowledgeService,
                                callerFolderId: _homeKnowledgeCallerFolderId(),
                                sessionTitleResolver: _resolveHomeSessionTitle,
                                onInspectKnowledgeCard: (card) =>
                                    _handleHomeInspectKnowledgeCard(card.id),
                                onJumpToAnchor: _handleHomeJumpToAnchor,
                                onSaveEntryToKb: _saveSingleHomeEntryToKb,
                              ),
                        ),
                  ),

                // Altitude-3 Unclipped Physics Stage (Floating Session & Knowledge Cards).
                if (_workspaceStage != null)
                  SkyIslandsPhysicsStageOverlay(
                    stageController: _workspaceStage!,
                    surface: surface,
                    isDark: isDark,
                    stageSize: stageSize,
                    voicePlaybackListenable:
                        _controller.voicePlaybackListenable,
                    onToggleVoicePlay: (voiceId, path) => unawaited(
                      _controller.toggleVoicePlayback(
                        voiceId: voiceId,
                        localPath: path,
                      ),
                    ),
                    onQuoteCards: _handleAttachWorkspaceCardsToOmnibar,
                    knowledgeService: _controller.knowledgeService,
                    callerFolderId: _homeKnowledgeCallerFolderId(),
                    sessionTitleResolver: _resolveHomeSessionTitle,
                    onInspectKnowledgeCard: (card) =>
                        _handleHomeInspectKnowledgeCard(card.id),
                    onJumpToAnchor: _handleHomeJumpToAnchor,
                  ),

                // Altitude-2 Home Settings Constellation.
                ValueListenableBuilder<bool>(
                  valueListenable: _settingsOpenNotifier,
                  builder: (context, open, _) {
                    if (!open) return const SizedBox.shrink();
                    final updater = _controller.selfUpdater;
                    return HomeSettingsConstellationOverlay(
                      isRoomMode: isRoomMode,
                      nodes: nodes,
                      selectedDeviceFilter: effectiveDeviceFilter,
                      totalProjectCount: totalProjects,
                      folders: folders,
                      selectedFolderId: effectiveFolderId,
                      pendingOutboxCount: knowledgeService.pendingOutboxCount,
                      isPaired: _controller.isPaired,
                      hasUpdateAvailable:
                          updater.status == PdaSelfUpdateStatus.available ||
                          updater.hasCachedVerifiedApk,
                      originOffset: _settingsOriginOffset,
                      onSelectUiMode: (studio) => unawaited(
                        _controller.setUiMode(
                          studio
                              ? PdaSettings.uiModeStudio
                              : PdaSettings.uiModeRoom,
                        ),
                      ),
                      onSelectDeviceFilter: (nodeId) =>
                          setState(() => _selectedDeviceFilter = nodeId),
                      onSelectFolderFilter: _handleSelectFolderFilter,
                      onCreateFolder: _handleOpenCreateFolderSheet,
                      onEditSelectedFolder: _handleOpenEditFolderSheet,
                      onOpenOrganize: _handleOpenOrganizeSheet,
                      onOpenProjects: () {
                        _workspaceStage?.closeDeck();
                        _targetConstellationOpenNotifier.value = false;
                        _settingsOpenNotifier.value = false;
                        _projectsOpenNotifier.value = true;
                      },
                      onOpenProviders: () =>
                          showLocalProvidersSheet(context, _controller),
                      onOpenPairing: _openPairingScreen,
                      onOpenSettings: () =>
                          showPdaSettingsSheet(context, _controller),
                      onOpenAppUpdate: _showAppUpdateDialog,
                      onClose: () => _settingsOpenNotifier.value = false,
                    );
                  },
                ),

                // Altitude-2 Sky Islands Project Management Overlay.
                ValueListenableBuilder<bool>(
                  valueListenable: _projectsOpenNotifier,
                  builder: (context, open, _) {
                    if (!open) return const SizedBox.shrink();
                    return HomeProjectsOverlay(
                      controller: _controller,
                      onClose: () => _projectsOpenNotifier.value = false,
                      onSelectTarget: (target) =>
                          setState(() => _selectedTarget = target),
                    );
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
