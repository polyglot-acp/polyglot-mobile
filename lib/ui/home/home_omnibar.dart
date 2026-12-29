import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../state/pda_voice_models.dart';
import '../../state/singularity_workspace_controller.dart';
import '../sky_islands/sky_island_composer_intake.dart';
import '../sky_islands/sky_island_solo_composer.dart';
import '../sky_islands/sky_island_surface.dart';
import '../sky_islands/sky_island_tear_off_chip.dart';
import '../sky_islands/sky_island_tokens.dart';
import '../widgets/liquid_spring_physics.dart';
import '../widgets/polyglot_surface_theme.dart';
import '../widgets/room_style.dart';
import 'home_omnibar_solver.dart';
import 'home_omnibar_tag_strip.dart';
import 'home_session_models.dart';
import 'home_target_constellation.dart';

export 'home_omnibar_solver.dart';

part 'home_omnibar_gestures.dart';

/// Solo Translucent Home Omnibar Island (Baton 2).
///
/// Shares identical frosted-glass geometry (`0.60 -> 0.80` dark /
/// `0.72 -> 0.84` light with clipped `BackdropFilter`), sleek squircle (`22dp`)
/// vs Room capsule (`24dp`) curvature, and exterior acoustic halo + in-island
/// voice transcript UX with `SkyIslandSoloComposer`:
/// - Anchored to active `(Node · Project)` or `General` subtly in placeholder.
/// - Tap + type (or `160ms` border long-press voice) + send (`→` swipe right
///   or minimal tap fallback) -> immediately creates a fresh session and
///   dispatches the message.
/// - `←` Swipe Left morphs inline into live session Search filter (`×` clear or
///   `→` swipe right returns to Omnibar).
/// - `↑` Swipe Up blooms [HomeTargetConstellation] in open sky above the bar.
/// - Displays floating `@session` reference chips directly above the island
///   when Home session cards are dropped onto it.
final class HomeOmnibar extends StatefulWidget {
  const HomeOmnibar({
    super.key,
    required this.surface,
    required this.roomStyle,
    required this.isRoomMode,
    required this.nodes,
    required this.target,
    required this.textController,
    required this.focusNode,
    required this.isFocused,
    required this.isSending,
    required this.isSearchMode,
    required this.searchController,
    required this.searchFocusNode,
    required this.isTargetConstellationOpen,
    required this.attachedSessionRefs,
    required this.voiceSnapshot,
    required this.isVoiceStarting,
    required this.voicePlaybackListenable,
    required this.onSend,
    required this.onEnterSearchMode,
    required this.onExitSearchMode,
    required this.onSearchChanged,
    required this.onToggleTargetConstellation,
    required this.onSelectTarget,
    required this.onManageProjects,
    required this.onRemoveAttachedRef,
    required this.onVoiceHoldStart,
    required this.onVoicePointerMove,
    required this.onVoicePointerUp,
    required this.onVoicePointerCancel,
    required this.onVoiceCancel,
    required this.onVoiceSend,
    required this.onVoiceStageClip,
    required this.onVoiceLockHandsFree,
    this.stagedVoiceClip,
    this.onToggleStagedVoicePlay,
    this.onRemoveStagedVoiceClip,
    this.preferredAgentByNode = const <String, String>{},
    this.onSelectProvider,
    this.activeWorld = HomeWorld.sessions,
    this.availableTags = const <TagEntry>[],
    this.tagAliases = const <TagAlias>[],
    this.activeTagIds = const <String>[],
    this.onSelectTagFilter,
    this.isDropTargetArmed = false,
    this.swallowPulseEpoch,
    this.singularitySlot,
    this.onHeightChanged,
  });

  final PolyglotSurfaceTheme surface;
  final RoomStyle roomStyle;
  final bool isRoomMode;
  final List<HubNodeInfo> nodes;
  final HomeOmnibarTarget? target;
  final TextEditingController textController;
  final FocusNode focusNode;
  final bool isFocused;
  final bool isSending;
  final bool isSearchMode;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final bool isTargetConstellationOpen;
  final List<WorkspaceCardItem> attachedSessionRefs;
  final PdaVoiceRecordingSnapshot voiceSnapshot;
  final bool isVoiceStarting;
  final ValueListenable<PdaVoicePlaybackState> voicePlaybackListenable;
  final VoidCallback onSend;
  final VoidCallback onEnterSearchMode;
  final VoidCallback onExitSearchMode;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<bool> onToggleTargetConstellation;
  final ValueChanged<HomeOmnibarTarget> onSelectTarget;
  final VoidCallback onManageProjects;
  final ValueChanged<String> onRemoveAttachedRef;
  final ValueChanged<Offset> onVoiceHoldStart;
  final ValueChanged<PointerMoveEvent> onVoicePointerMove;
  final ValueChanged<PointerUpEvent> onVoicePointerUp;
  final ValueChanged<PointerCancelEvent> onVoicePointerCancel;
  final VoidCallback onVoiceCancel;
  final VoidCallback onVoiceSend;
  final VoidCallback onVoiceStageClip;
  final VoidCallback onVoiceLockHandsFree;
  final PdaStagedVoiceClip? stagedVoiceClip;
  final VoidCallback? onToggleStagedVoicePlay;
  final VoidCallback? onRemoveStagedVoiceClip;
  final Map<String, String> preferredAgentByNode;
  final void Function(String nodeId, String agentId)? onSelectProvider;
  final HomeWorld activeWorld;
  final List<TagEntry> availableTags;
  final List<TagAlias> tagAliases;
  final List<String> activeTagIds;
  final ValueChanged<String>? onSelectTagFilter;
  final bool isDropTargetArmed;
  final int? swallowPulseEpoch;
  final Widget? singularitySlot;
  final ValueChanged<double>? onHeightChanged;

  @override
  State<HomeOmnibar> createState() => HomeOmnibarState();
}

@visibleForTesting
final class HomeOmnibarState extends State<HomeOmnibar>
    with SingleTickerProviderStateMixin {
  final GlobalKey _islandKey = GlobalKey();
  final GlobalKey _actionGlyphKey = GlobalKey();
  final ScrollController _textScrollController = ScrollController();
  final ValueNotifier<HomeOmnibarGesturePose> _poseNotifier =
      ValueNotifier<HomeOmnibarGesturePose>(HomeOmnibarGesturePose.idle);
  late final AnimationController _reboundController;

  int? _activePointerId;
  Offset _downGlobal = Offset.zero;
  HomeOmnibarAxis _axis = HomeOmnibarAxis.none;
  SoloComposerHandsFreeAction _lastHandsFreeAction =
      SoloComposerHandsFreeAction.none;
  bool _downStartedOnRim = false;
  bool _hasTextDraft = false;
  String? _activeHashQuery;
  bool _thresholdHapticFired = false;
  Offset _reboundFrom = Offset.zero;
  int _reboundSeq = 0;
  int _effectiveSwallowEpoch = 0;
  Timer? _voiceHoldTimer;

  double get _textScrollOffset =>
      _textScrollController.hasClients ? _textScrollController.offset : 0.0;

  double get _textMaxScrollExtent => _textScrollController.hasClients
      ? _textScrollController.position.maxScrollExtent
      : 0.0;

  bool get _isRecording =>
      widget.voiceSnapshot.isRecording || widget.voiceSnapshot.isFinalizing;

  bool get _isHandsFree =>
      widget.voiceSnapshot.isRecording && widget.voiceSnapshot.isLocked;

  bool get _hasSendableContent =>
      _hasTextDraft || widget.stagedVoiceClip != null;

  String? _computeActiveHashQuery() {
    final activeText = widget.isSearchMode
        ? widget.searchController.text
        : widget.textController.text;
    return extractTrailingHashQuery(activeText);
  }

  void _onTextChanged() {
    final nextDraft = widget.textController.text.trim().isNotEmpty;
    final nextHash = _computeActiveHashQuery();
    if (nextDraft != _hasTextDraft || nextHash != _activeHashQuery) {
      setState(() {
        _hasTextDraft = nextDraft;
        _activeHashQuery = nextHash;
      });
    }
  }

  void _onSearchTextChanged() {
    final nextHash = _computeActiveHashQuery();
    if (nextHash != _activeHashQuery) {
      setState(() => _activeHashQuery = nextHash);
    }
  }

  void _handleTagSuggestionTap(TagEntry tag) {
    final activeCtrl = widget.isSearchMode
        ? widget.searchController
        : widget.textController;
    final currentText = activeCtrl.text;
    final cleaned = stripTrailingHashToken(currentText);
    if (cleaned != currentText) {
      activeCtrl.value = TextEditingValue(
        text: cleaned,
        selection: TextSelection.collapsed(offset: cleaned.length),
      );
      if (widget.isSearchMode) {
        widget.onSearchChanged(cleaned);
      }
    }
    widget.onSelectTagFilter?.call(tag.id);
  }

  @override
  void initState() {
    super.initState();
    _reboundController = AnimationController.unbounded(vsync: this, value: 0.0);
    _hasTextDraft = widget.textController.text.trim().isNotEmpty;
    _activeHashQuery = _computeActiveHashQuery();
    widget.textController.addListener(_onTextChanged);
    widget.searchController.addListener(_onSearchTextChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) &&
        _reboundController.isAnimating) {
      _reboundController.stop();
      _reboundController.value = 0.0;
      _reboundFrom = Offset.zero;
    }
  }

  @override
  void didUpdateWidget(covariant HomeOmnibar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.textController, widget.textController)) {
      oldWidget.textController.removeListener(_onTextChanged);
      _hasTextDraft = widget.textController.text.trim().isNotEmpty;
      widget.textController.addListener(_onTextChanged);
    }
    if (!identical(oldWidget.searchController, widget.searchController)) {
      oldWidget.searchController.removeListener(_onSearchTextChanged);
      widget.searchController.addListener(_onSearchTextChanged);
    }
    if (oldWidget.isSearchMode != widget.isSearchMode) {
      _activeHashQuery = _computeActiveHashQuery();
    }
    final voiceEndedExternally =
        ((oldWidget.voiceSnapshot.isRecording || oldWidget.isVoiceStarting) &&
            !_isRecording &&
            !widget.isVoiceStarting);
    if (voiceEndedExternally &&
        (_axis == HomeOmnibarAxis.voiceHold ||
            _axis == HomeOmnibarAxis.handsFreeDrag)) {
      _voiceHoldTimer?.cancel();
      _voiceHoldTimer = null;
      _axis = HomeOmnibarAxis.none;
      _lastHandsFreeAction = SoloComposerHandsFreeAction.none;
      _springPoseBackToIdle();
    }

    if (widget.swallowPulseEpoch != null) {
      if (oldWidget.swallowPulseEpoch != null &&
          widget.swallowPulseEpoch! > oldWidget.swallowPulseEpoch!) {
        _effectiveSwallowEpoch++;
      }
    } else {
      final stagedVoiceAdded =
          widget.stagedVoiceClip != null &&
          widget.stagedVoiceClip?.previewVoiceId !=
              oldWidget.stagedVoiceClip?.previewVoiceId;
      final refsAdded =
          widget.attachedSessionRefs.length >
          oldWidget.attachedSessionRefs.length;
      if (stagedVoiceAdded || refsAdded) {
        _effectiveSwallowEpoch++;
      }
    }
  }

  @override
  void dispose() {
    _voiceHoldTimer?.cancel();
    widget.textController.removeListener(_onTextChanged);
    widget.searchController.removeListener(_onSearchTextChanged);
    _textScrollController.dispose();
    _poseNotifier.dispose();
    _reboundController.dispose();
    super.dispose();
  }

  bool _isGlobalPointInsideKey(GlobalKey key, Offset globalPos) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final topLeft = box.localToGlobal(Offset.zero);
    return (topLeft & box.size).contains(globalPos);
  }

  void _springPoseBackToIdle() {
    final current = _poseNotifier.value;
    final startOffset = Offset(current.translateX, current.translateY);
    _poseNotifier.value = HomeOmnibarGesturePose.idle;
    final seq = ++_reboundSeq;
    if (startOffset.distance <= 0.5 || MediaQuery.disableAnimationsOf(context)) {
      _reboundController.stop();
      _reboundController.value = 0.0;
      _reboundFrom = Offset.zero;
      return;
    }
    _reboundFrom = startOffset;
    _reboundController.value = 1.0;
    final sim = LiquidSpringPhysics.createReboundSimulation(
      start: 1.0,
      end: 0.0,
      velocity: -2.0,
      spring: SkyIslandTokens.springBuoyantSettle,
      tolerance: SkyIslandTokens.unitTolerance,
    );
    unawaited(
      _reboundController.animateWith(sim).whenComplete(() {
        if (!mounted || seq != _reboundSeq) return;
        _reboundController.value = 0.0;
        _reboundFrom = Offset.zero;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = SkyIslandPalette.of(context);
    final surface = widget.surface;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final isRecording = _isRecording;
    final isHandsFree = _isHandsFree;
    final rms = isRecording
        ? SoloComposerCompassSolver.computeVoiceRmsLevel(
            widget.voiceSnapshot.livePeaks,
          )
        : 0.0;

    final modeAccent = widget.isRoomMode
        ? palette.roomAccent
        : palette.studioAccent;
    final recordingAccent = widget.voiceSnapshot.inCancelZone
        ? palette.dangerAccent
        : (widget.voiceSnapshot.inLockZone || isHandsFree)
        ? palette.settingsAccent
        : modeAccent;
    final activeAccent = isRecording
        ? recordingAccent
        : widget.isSearchMode
        ? palette.settingsAccent
        : modeAccent;

    final islandRadius = widget.isRoomMode
        ? SkyIslandTokens.composerRoomRadius
        : SkyIslandTokens.composerStudioRadius;
    final engaged =
        widget.isFocused ||
        widget.isSearchMode ||
        widget.isTargetConstellationOpen ||
        isRecording ||
        widget.isDropTargetArmed ||
        _hasSendableContent ||
        widget.attachedSessionRefs.isNotEmpty;

    final innerContent = isRecording
        ? SkyIslandVoiceTranscript(
            snapshot: widget.voiceSnapshot,
            isCancelArmed: widget.voiceSnapshot.inCancelZone,
            isHandsFree: isHandsFree,
            onSendVoice: widget.onVoiceSend,
            onCancelVoice: widget.onVoiceCancel,
            onStageVoice: isHandsFree ? widget.onVoiceStageClip : null,
            onLockHandsFree: !isHandsFree ? widget.onVoiceLockHandsFree : null,
          )
        : widget.isSearchMode
        ? _buildSearchRow(palette: palette, surface: surface)
        : _buildOmnibarRow(
            palette: palette,
            surface: surface,
            activeAccent: activeAccent,
          );

    final showTagSuggestions =
        !isRecording &&
        !widget.isTargetConstellationOpen &&
        widget.onSelectTagFilter != null &&
        widget.availableTags.isNotEmpty &&
        (widget.isFocused || widget.isSearchMode || _activeHashQuery != null);
    final suggestedTags = showTagSuggestions
        ? resolveOmnibarTagSuggestions(
            availableTags: widget.availableTags,
            aliases: widget.tagAliases,
            activeTagIds: widget.activeTagIds,
            hashQuery: _activeHashQuery,
          )
        : const <TagEntry>[];

    return TapRegion(
      onTapOutside: (_) {
        if (widget.isTargetConstellationOpen) {
          widget.onToggleTargetConstellation(false);
        }
        if (widget.isSearchMode &&
            widget.searchController.text.trim().isEmpty) {
          widget.onExitSearchMode();
        }
      },
      child: SkyIslandSoloComposerDockHeightReporter(
        onHeightChanged: widget.onHeightChanged,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.bottomCenter,
          children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            surface.paperBackground.withValues(alpha: 0.0),
                            surface.paperBackground.withValues(
                              alpha: SkyIslandTokens.composerScrimAlphaMid,
                            ),
                            surface.paperBackground.withValues(
                              alpha: SkyIslandTokens.composerScrimAlphaBottom,
                            ),
                          ],
                          stops: const <double>[0.0, 0.45, 1.0],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    top: SkyIslandTokens.spaceMd,
                    bottom: bottomInset + SkyIslandTokens.spaceSm,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.isTargetConstellationOpen &&
                          !isRecording &&
                          !widget.isSearchMode)
                        HomeTargetConstellation(
                          nodes: widget.nodes,
                          currentTarget: widget.target,
                          preferredAgentByNode: widget.preferredAgentByNode,
                          accentColor: modeAccent,
                          onSelectTarget: widget.onSelectTarget,
                          onSelectProvider: widget.onSelectProvider,
                          onClose: () =>
                              widget.onToggleTargetConstellation(false),
                          onManageProjects: widget.onManageProjects,
                        ),
                      if (suggestedTags.isNotEmpty)
                        HomeOmnibarTagStrip(
                          tags: suggestedTags,
                          isRoomMode: widget.isRoomMode,
                          accent: activeAccent,
                          onSelectTag: _handleTagSuggestionTap,
                        ),
                      if ((widget.attachedSessionRefs.isNotEmpty ||
                              widget.stagedVoiceClip != null) &&
                          !isRecording &&
                          !widget.isSearchMode)
                        _buildPreComposerTray(
                          context,
                          palette: palette,
                          accent: modeAccent,
                        ),
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal:
                                  SkyIslandTokens.composerHorizontalMargin,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: _buildLoneIsland(
                                    palette: palette,
                                    activeAccent: activeAccent,
                                    recordingAccent: recordingAccent,
                                    islandRadius: islandRadius,
                                    engaged: engaged,
                                    isRecording: isRecording,
                                    isHandsFree: isHandsFree,
                                    rms: rms,
                                    disableAnimations: disableAnimations,
                                    innerContent: innerContent,
                                  ),
                                ),
                                if (!isRecording &&
                                    widget.singularitySlot != null)
                                  widget.singularitySlot!,
                              ],
                            ),
                          ),
                          Positioned(
                            left: SkyIslandTokens.composerHorizontalMargin,
                            right: SkyIslandTokens.composerHorizontalMargin,
                            top: -(SkyIslandTokens.spaceXl +
                                SkyIslandTokens.spaceSm),
                            child: IgnorePointer(
                              child:
                                  ValueListenableBuilder<
                                    HomeOmnibarGesturePose
                                  >(
                                    valueListenable: _poseNotifier,
                                    builder: (context, pose, _) =>
                                        _buildCompassCue(
                                          pose: pose,
                                          palette: palette,
                                          activeAccent: activeAccent,
                                        ),
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
  }

  Widget _buildPreComposerTray(
    BuildContext context, {
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    final maxTrayHeight = SkyIslandTokens.preComposerTrayMaxHeightFor(context);
    return Padding(
      key: const ValueKey<String>('home-omnibar-staged-tray'),
      padding: const EdgeInsets.fromLTRB(
        SkyIslandTokens.composerHorizontalMargin,
        0.0,
        SkyIslandTokens.composerHorizontalMargin,
        SkyIslandTokens.spaceXs,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxTrayHeight),
        child: SkyIslandVerticalTearOffClip(
          child: SingleChildScrollView(
            key: const ValueKey<String>('home-omnibar-staged-tray-scroll'),
            clipBehavior: Clip.none,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.attachedSessionRefs.isNotEmpty)
                  _buildAttachedSessionChips(
                    palette: palette,
                    accent: accent,
                  ),
                if (widget.attachedSessionRefs.isNotEmpty &&
                    widget.stagedVoiceClip != null)
                  const SizedBox(height: SkyIslandTokens.spaceXs),
                if (widget.stagedVoiceClip != null)
                  SkyIslandStagedVoiceChip(
                    clip: widget.stagedVoiceClip!,
                    accentColor: accent,
                    playbackListenable: widget.voicePlaybackListenable,
                    onTogglePlay: widget.onToggleStagedVoicePlay ?? () {},
                    onRemove: widget.onRemoveStagedVoiceClip ?? () {},
                    allowVerticalScrollCoexistence: true,
                    expandWidth: true,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAttachedSessionChips({
    required SkyIslandPalette palette,
    required Color accent,
  }) {
    return Column(
      key: const ValueKey<String>('home-omnibar-session-refs-strip'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < widget.attachedSessionRefs.length; i++) ...[
          if (i > 0) const SizedBox(height: SkyIslandTokens.spaceXs),
          _buildSessionRefChip(
            palette: palette,
            accent: accent,
            card: widget.attachedSessionRefs[i],
          ),
        ],
      ],
    );
  }

  Widget _buildSessionRefChip({
    required SkyIslandPalette palette,
    required Color accent,
    required WorkspaceCardItem card,
  }) {
    final String label;
    final IconData icon;
    if (card.isSessionReference) {
      final title = card.sessionTitle.trim().isNotEmpty
          ? card.sessionTitle.trim()
          : card.sessionReferenceToken;
      label = '@session · $title';
      icon = Icons.forum_outlined;
    } else if (card.isKnowledgeCard) {
      final title = card.title.trim().isNotEmpty
          ? card.title.trim()
          : 'Knowledge note';
      label = 'Note · $title';
      icon = Icons.auto_stories_outlined;
    } else {
      final fallback = card.preview.trim().isNotEmpty
          ? card.preview.trim()
          : card.roleLabel;
      label = card.title.trim().isNotEmpty ? card.title.trim() : fallback;
      icon = card.isVoice ? Icons.mic_none_rounded : Icons.format_quote_rounded;
    }
    return SkyIslandTearOffChip(
      key: ValueKey<String>('home-omnibar-ref-tear-off-${card.id}'),
      onDismiss: () => widget.onRemoveAttachedRef(card.id),
      dismissSemanticLabel: 'Remove session reference $label',
      allowVerticalScrollCoexistence: true,
      borderRadius: SkyIslandTokens.composerChipRadius,
      child: SkyIslandSurface(
        key: ValueKey<String>('home-omnibar-ref-chip-${card.id}'),
        altitude: SkyIslandAltitude.ephemeralFocus,
        radius: SkyIslandTokens.composerChipRadius,
        baseColor: palette.frostedIslandBase(isRoomMode: widget.isRoomMode),
        accentColor: accent,
        rimStrength: SkyIslandTokens.rimStrengthResting,
        opacity: SkyIslandTokens.surfaceOpacityElevated,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Icon(
              icon,
              size: 13,
              color: accent,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkyIslandTokens.monoStyle(
                  palette.inkPrimary,
                  size: SkyIslandTokens.textMicro,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompassCue({
    required HomeOmnibarGesturePose pose,
    required SkyIslandPalette palette,
    required Color activeAccent,
  }) {
    String? label;
    Color color = activeAccent;

    if (widget.isDropTargetArmed && !_isRecording) {
      label = 'DROP TO ATTACH SESSION';
    } else if (pose.axis == HomeOmnibarAxis.rightSend &&
        pose.sendProgress > 0.25) {
      label = pose.sendProgress >= 1.0 ? 'NEW CHAT →' : 'SEND →';
    } else if (pose.axis == HomeOmnibarAxis.leftSearch &&
        pose.searchProgress > 0.20) {
      label = '← SEARCH SESSIONS';
      color = palette.settingsAccent;
    } else if (pose.axis == HomeOmnibarAxis.rightExitSearch &&
        pose.searchProgress > 0.20) {
      label = 'OMNIBAR →';
    } else if (pose.axis == HomeOmnibarAxis.downExitSearch &&
        pose.searchProgress > 0.20) {
      label = '↓ OMNIBAR';
      color = palette.settingsAccent;
    } else if (pose.axis == HomeOmnibarAxis.upTarget &&
        pose.targetProgress > 0.20) {
      label = '↑ TARGET PROJECT';
    } else if (pose.axis == HomeOmnibarAxis.downCloseTarget &&
        pose.targetProgress > 0.20) {
      label = '↓ CLOSE TARGETS';
    } else if (pose.axis == HomeOmnibarAxis.handsFreeDrag) {
      switch (pose.handsFreeAction) {
        case SoloComposerHandsFreeAction.send:
          label = 'SEND VOICE →';
        case SoloComposerHandsFreeAction.cancel:
          label = '← DISCARD';
          color = palette.dangerAccent;
        case SoloComposerHandsFreeAction.stage:
          label = '↑ STAGE CLIP';
          color = palette.settingsAccent;
        case SoloComposerHandsFreeAction.none:
          break;
      }
    }

    if (label == null) return const SizedBox.shrink();
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        key: widget.isDropTargetArmed
            ? const ValueKey<String>('home-omnibar-drop-hint')
            : const ValueKey<String>('home-omnibar-compass-cue'),
        padding: const EdgeInsets.only(bottom: SkyIslandTokens.spaceXs),
        child: DecoratedBox(
          key: const ValueKey<String>('home-omnibar-compass-cue-pill'),
          decoration: BoxDecoration(
            color: palette.surfaceBase.withValues(
              alpha: SkyIslandTokens.surfaceOpacityElevated,
            ),
            borderRadius: BorderRadius.circular(
              SkyIslandTokens.composerPillRadius,
            ),
            border: Border.all(
              color: palette.hairline,
              width: SkyIslandTokens.lightGlassHairlineWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: palette.shadowColor.withValues(alpha: 0.08),
                blurRadius: SkyIslandTokens.spaceSm,
                offset: const Offset(0.0, 2.0),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 10.0,
              vertical: 4.0,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SkyIslandTokens.monoStyle(
                color,
                size: SkyIslandTokens.textMicro,
                weight: FontWeight.w700,
                letterSpacing: SkyIslandTokens.letterSpacingArmed,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoneIsland({
    required SkyIslandPalette palette,
    required Color activeAccent,
    required Color recordingAccent,
    required double islandRadius,
    required bool engaged,
    required bool isRecording,
    required bool isHandsFree,
    required double rms,
    required bool disableAnimations,
    required Widget innerContent,
  }) {
    final borderRadius = BorderRadius.circular(islandRadius);
    final opacity = SkyIslandTokens.translucentChromeOpacity(
      palette.brightness,
      active: engaged,
    );
    final rimStrength = isRecording
        ? lerpDouble(
            SkyIslandTokens.rimStrengthHero,
            SkyIslandTokens.rimStrengthArmed,
            rms,
          )!
        : widget.isDropTargetArmed
        ? SkyIslandTokens.rimStrengthArmed
        : engaged
        ? SkyIslandTokens.rimStrengthHero
        : SkyIslandTokens.rimStrengthResting;
    final glowStrength = isRecording
        ? lerpDouble(
            SkyIslandTokens.glowStrengthSubtle,
            SkyIslandTokens.glowStrengthActive,
            rms,
          )!
        : widget.isDropTargetArmed
        ? SkyIslandTokens.glowStrengthActive
        : SkyIslandTokens.glowStrengthOff;

    final surfaceWidget = SkyIslandComposerIntake(
      isDropTargetArmed: widget.isDropTargetArmed && !isRecording,
      swallowPulseEpoch: _effectiveSwallowEpoch,
      borderRadius: borderRadius,
      accentColor: activeAccent,
      palette: palette,
      builder: (context, mouthAnimation, intakeForegroundPainter) {
        final morphedContent = SkyIslandComposerMouthLipPadding(
          mouthAnimation: mouthAnimation,
          child: disableAnimations
              ? innerContent
              : AnimatedSize(
                  duration: SkyIslandTokens.composerSurfaceMorphDuration,
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.bottomCenter,
                  child: innerContent,
                ),
        );
        return SkyIslandAcousticHalo(
          key: const ValueKey<String>('home-omnibar-acoustic-halo'),
          active: isRecording,
          borderRadius: borderRadius,
          accentColor: recordingAccent,
          rmsLevel: rms,
          elapsedMs: widget.voiceSnapshot.elapsedMs,
          isCancelArmed: widget.voiceSnapshot.inCancelZone,
          isHandsFree: isHandsFree,
          child: SkyIslandSurface(
            key: const ValueKey<String>('home-omnibar-island'),
            altitude: engaged
                ? SkyIslandAltitude.ephemeralFocus
                : SkyIslandAltitude.anchoredChrome,
            radius: islandRadius,
            baseColor: palette.frostedIslandBase(
              isRoomMode: widget.isRoomMode,
            ),
            accentColor: activeAccent,
            rimStrength: rimStrength,
            rimWidth: engaged
                ? SkyIslandTokens.rimWidthActive
                : SkyIslandTokens.rimWidthDefault,
            skylightTint: engaged
                ? SkyIslandTokens.skylightTintHero
                : SkyIslandTokens.skylightTintDefault,
            glowStrength: glowStrength,
            opacity: opacity,
            frostedBlurSigma: SkyIslandTokens.frostedBlurSigmaChrome,
            foregroundPainter: _HomeOmnibarDynamicRimPainter(
              poseNotifier: _poseNotifier,
              borderRadius: borderRadius,
              palette: palette,
              accentColor: activeAccent,
            ),
            child: CustomPaint(
              foregroundPainter: intakeForegroundPainter,
              child: morphedContent,
            ),
          ),
        );
      },
    );

    return Semantics(
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        if (!widget.isSearchMode)
          const CustomSemanticsAction(label: 'Search sessions'):
              widget.onEnterSearchMode,
        if (widget.isSearchMode)
          const CustomSemanticsAction(label: 'Exit search'):
              widget.onExitSearchMode,
        if (!widget.isSearchMode && widget.nodes.isNotEmpty)
          const CustomSemanticsAction(label: 'Choose target project'): () =>
              widget.onToggleTargetConstellation(
                !widget.isTargetConstellationOpen,
              ),
      },
      child: Listener(
        key: const ValueKey<String>('home-omnibar-gesture-listener'),
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: Listenable.merge(<Listenable>[
              _poseNotifier,
              _reboundController,
            ]),
            child: KeyedSubtree(key: _islandKey, child: surfaceWidget),
            builder: (context, child) {
              final pose = _poseNotifier.value;
              final reboundT = disableAnimations
                  ? 0.0
                  : _reboundController.value.clamp(0.0, 1.0);
              final tx = pose.isDragging
                  ? pose.translateX
                  : _reboundFrom.dx * reboundT;
              final ty = pose.isDragging
                  ? pose.translateY
                  : _reboundFrom.dy * reboundT;
              return Transform.translate(offset: Offset(tx, ty), child: child);
            },
          ),
        ),
      ),
    );
  }
}
