import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../state/pda_voice_models.dart';
import '../widgets/polyglot_surface_theme.dart';
import 'singularity_deck_sheet.dart';
import 'sky_islands_capsule_card.dart';
import 'sky_islands_models.dart';
import 'sky_islands_painters.dart';
import 'sky_islands_stage_controller.dart';

/// Renders the physics backdrop (optional Impeller gravitational lens, indirect
/// bottom-right gravity field, and alignment/zip guides) plus all floating
/// 2D capsules. Scoped inside its own [ListenableBuilder] so 60/120Hz physics
/// ticks never rebuild the underlying `ChatScreen` transcript list.
final class SkyIslandsPhysicsStageOverlay extends StatelessWidget {
  const SkyIslandsPhysicsStageOverlay({
    super.key,
    required this.stageController,
    required this.surface,
    required this.isDark,
    required this.stageSize,
    required this.voicePlaybackListenable,
    required this.onToggleVoicePlay,
    required this.onQuoteCards,
  });

  final SkyIslandsStageController stageController;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final Size stageSize;
  final ValueListenable<PdaVoicePlaybackState> voicePlaybackListenable;
  final void Function(String voiceId, String localPath) onToggleVoicePlay;
  final ValueChanged<List<WorkspaceCardItem>> onQuoteCards;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        stageController,
        stageController.composerDropArmedListenable,
        voicePlaybackListenable,
      ]),
      builder: (context, _) {
        final playback = voicePlaybackListenable.value;
        final sorted = stageController.sortedIslands();
        final sing = stageController.singularity;
        final dockHeight = stageController.bottomDockHeight;
        final keyboardOpen = stageController.keyboardOpen;
        return Stack(
          key: const ValueKey<String>('sky-islands-stage-overlay'),
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: GravitationalLensBackdrop(
                  program: stageController.lensProgram,
                  stageSize: stageSize,
                  fieldActivation: sing.fieldActivation,
                  phaseSec: sing.phaseSec,
                  accentColor: surface.accent,
                  bottomDockHeight: dockHeight,
                  keyboardOpen: keyboardOpen,
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: GravitationalFieldPainter(
                    fieldActivation: sing.fieldActivation,
                    phaseSec: sing.phaseSec,
                    waves: stageController.waves,
                    captureBand: stageController.tuning.captureBand,
                    warmAccent: surface.accent,
                    coolAccent: surface.accentSecondary,
                    isDark: isDark,
                    bottomDockHeight: dockHeight,
                    keyboardOpen: keyboardOpen,
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: WorkspaceAffinityPainter(
                    guides: stageController.guides,
                    liveGuides: stageController.engine.liveDragGuides,
                    hints: stageController.hints,
                    isDark: isDark,
                    cardSurface: surface.cardSurface,
                    zipPreview: stageController.engine.activeZipPreview,
                  ),
                ),
              ),
            ),
            for (final island in sorted)
              _buildCapsulePositioned(island, playback),
          ],
        );
      },
    );
  }

  Widget _buildCapsulePositioned(
    SkyIslandBody island,
    PdaVoicePlaybackState playback,
  ) {
    final sz = island.currentSize;
    final card = island.card;
    final voiceId = card.voiceId;
    final localPath = card.voiceLocalPath;
    final isPlayingVoice =
        voiceId != null &&
        voiceId.isNotEmpty &&
        playback.isPlayingVoice(voiceId);
    final canPlayVoice =
        voiceId != null &&
        voiceId.isNotEmpty &&
        localPath != null &&
        localPath.isNotEmpty;

    return Positioned(
      key: ValueKey<String>('capsule-${island.id}'),
      left: island.position.dx - sz.width * 0.5,
      top: island.position.dy - SkyIslandBody.compactHeight * 0.5,
      child: FreeFloatingIslandCard(
        body: island,
        surface: surface,
        isDark: isDark,
        isPlayingVoice: isPlayingVoice,
        isComposerDropArmed:
            island.isDragging && stageController.composerDropArmedListenable.value,
        onToggleVoice: canPlayVoice
            ? () => onToggleVoicePlay(voiceId, localPath)
            : null,
        onTapToggleExpand: () => stageController.toggleIslandExpanded(island),
        onDragStart: (pos) => stageController.onIslandDragStart(island, pos),
        onDragUpdate: (delta) =>
            stageController.onIslandDragUpdate(island, delta),
        onDragEnd: (vel) => stageController.onIslandDragEnd(island, vel),
        onDragCancel: () => stageController.onIslandDragCancel(island),
        onDoubleTap: () => stageController.recallIsland(island),
        onQuoteCards: onQuoteCards,
        onPromoteToFullEntry: (!island.isGroup && card.isBlockExcerpt)
            ? (fullCard) =>
                  stageController.promoteBlockToFullEntry(island, fullCard)
            : null,
        onExtractMember: (memberId, dir) =>
            stageController.onExtractMember(island, memberId, dir),
        onScatterGroup: () => stageController.onScatterGroup(island),
      ),
    );
  }
}

/// Renders the dimmed backdrop scrim and scrollable [SingularityDeckSheet]
/// anchored cleanly above [SkyIslandSoloComposer] when `stageController.deckOpen`.
final class SkyIslandsDeckOverlay extends StatelessWidget {
  const SkyIslandsDeckOverlay({
    super.key,
    required this.stageController,
    required this.surface,
    required this.isDark,
    required this.currentSessionId,
    required this.stageSize,
    required this.bottomClearance,
    required this.onQuoteAll,
    required this.onQuoteCards,
    this.onOpenNewSession,
    this.creatingNewSession = false,
    this.onCrystallizeToKb,
    this.crystallizingToKb = false,
    this.onCopyMarkdown,
  });

  final SkyIslandsStageController stageController;
  final PolyglotSurfaceTheme surface;
  final bool isDark;
  final String currentSessionId;
  final Size stageSize;
  final double bottomClearance;
  final VoidCallback onQuoteAll;
  final ValueChanged<List<WorkspaceCardItem>> onQuoteCards;
  final VoidCallback? onOpenNewSession;
  final bool creatingNewSession;
  final VoidCallback? onCrystallizeToKb;
  final bool crystallizingToKb;
  final VoidCallback? onCopyMarkdown;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: stageController,
      builder: (context, _) {
        if (!stageController.deckOpen) {
          return const SizedBox.shrink();
        }
        final available = math.max(
          120.0,
          stageSize.height - bottomClearance - 24.0,
        );
        final maxSheetHeight = (stageSize.height * 0.52)
            .clamp(math.min(220.0, available), math.min(440.0, available))
            .toDouble();
        return Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              bottom: bottomClearance,
              child: GestureDetector(
                key: const ValueKey<String>('singularity-deck-scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: stageController.closeDeck,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: isDark
                          ? <Color>[
                              Colors.black.withValues(alpha: 0.48),
                              Colors.black.withValues(alpha: 0.64),
                            ]
                          : <Color>[
                              Colors.black.withValues(alpha: 0.22),
                              Colors.black.withValues(alpha: 0.34),
                            ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomClearance,
              child: SingularityDeckSheet(
                items: stageController.singularity.collected,
                surface: surface,
                isDark: isDark,
                currentSessionId: currentSessionId,
                maxHeight: maxSheetHeight,
                floatingCount: stageController.activeFloatingCount,
                remainingEjectSlots: stageController.remainingEjectSlots,
                onEjectViaWhiteHole: (entry) => stageController
                    .launchViaWhiteHoleJet(entry, closeDeck: true),
                onEjectAllViaWhiteHole:
                    stageController.ejectAllFromSingularity,
                onVacuumAllFloating: stageController.vacuumAllToSingularity,
                onQuoteAll: onQuoteAll,
                onQuoteCards: onQuoteCards,
                onOpenNewSession: onOpenNewSession,
                creatingNewSession: creatingNewSession,
                onCrystallizeToKb: onCrystallizeToKb,
                crystallizingToKb: crystallizingToKb,
                onCopyMarkdown: onCopyMarkdown,
                onClearAll: stageController.clearSingularity,
                onClose: stageController.closeDeck,
                onEjectSingleMemberFromGroup:
                    stageController.launchSingleMemberFromCollectedGroup,
              ),
            ),
          ],
        );
      },
    );
  }
}
