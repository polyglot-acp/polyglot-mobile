import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../state/pda_mascot_controller.dart';
import '../../state/pda_mascot_models.dart';
import '../sky_islands/sky_island_tokens.dart';
import 'mascot_composer_anchor.dart';
import 'mascot_top_curtain_actor.dart';

/// Reactive mascot stage host owned by `ChatScreen`.
///
/// Isolates `PdaMascotController`, 1:1 composer drag/spring offset propagation,
/// top-crown tug impulse epochs, and optional workspace-deck subscription so
/// mascot pose changes never rebuild the chat timeline or inflate composer
/// layout geometry.
final class ChatMascotStageHost {
  final PdaMascotController controller = PdaMascotController();
  final ValueNotifier<Offset> composerIslandOffset = ValueNotifier<Offset>(
    Offset.zero,
  );
  final ValueNotifier<int> crownTugPulseEpoch = ValueNotifier<int>(0);

  bool _disposed = false;
  bool isRoomMode = true;
  bool isThinking = false;
  bool isRateLimited429 = false;
  bool overlaysAllowed = true;
  bool overlaysBlockedByBuild = false;
  bool animationsDisabled = false;
  ValueListenable<bool>? _deckOpenListenable;
  VoidCallback? _deckListener;

  bool get isDeckOpen => _deckOpenListenable?.value ?? false;

  void syncInput({
    required PdaMascotPackConfig? pack,
    required bool isComposerFocused,
    required bool hasDraftText,
    required double whisperPeekProgress,
    required bool settingsOpen,
    required bool fleetOpen,
    required bool voiceActive,
    required bool arcRecedeActive,
    required bool notify,
  }) {
    if (_disposed) return;
    final overlaysBlocking =
        overlaysBlockedByBuild ||
        (overlaysAllowed && settingsOpen) ||
        (overlaysAllowed && fleetOpen) ||
        voiceActive ||
        arcRecedeActive ||
        isDeckOpen;
    controller.syncInput(
      PdaMascotStageInput(
        pack: pack,
        isRoomMode: isRoomMode,
        isThinking: isThinking,
        isRateLimited429: isRateLimited429,
        isComposerFocused: isComposerFocused,
        hasDraftText: hasDraftText,
        whisperPeekProgress: whisperPeekProgress,
        overlaysBlocking: overlaysBlocking,
        animationsDisabled: animationsDisabled,
      ),
      notify: notify,
    );
  }

  static bool isRateLimitSummary(String? summary) =>
      PdaMascotController.isRateLimitSummary(summary);

  void attachDeckListenable(
    ValueListenable<bool>? next,
    VoidCallback onChanged,
  ) {
    if (_disposed) return;
    if (identical(_deckOpenListenable, next) &&
        identical(_deckListener, onChanged)) {
      return;
    }
    detachDeckListenable();
    _deckOpenListenable = next;
    _deckListener = next != null ? onChanged : null;
    if (next != null) {
      next.addListener(onChanged);
    }
  }

  /// Detaches from the spatial workspace deck listenable prior to its disposal
  /// so toggling `spatialWorkspaceEnabled` off or tearing down `ChatScreen`
  /// never touches a disposed `ValueNotifier<bool>`.
  void detachDeckListenable() {
    final prev = _deckOpenListenable;
    final listener = _deckListener;
    _deckOpenListenable = null;
    _deckListener = null;
    if (prev != null && listener != null) {
      prev.removeListener(listener);
    }
  }

  List<Widget> buildTopCurtainLayers(
    BuildContext context, {
    required PdaMascotPackConfig? pack,
  }) {
    if (pack == null || !pack.isActive) {
      return const <Widget>[];
    }
    final topAnchorPx =
        MediaQuery.paddingOf(context).top +
        SkyIslandTokens.spaceXs +
        SkyIslandTokens.crownSideSlotExtent -
        2.0;
    return <Widget>[
      Positioned(
        left: 0,
        right: 0,
        top: topAnchorPx,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => MascotTopCurtainActor(
            state: controller.state,
            onCrownTugImpulse: () {
              if (_disposed) return;
              crownTugPulseEpoch.value++;
            },
          ),
        ),
      ),
    ];
  }

  List<Widget> buildComposerLayers(
    BuildContext context, {
    required PdaMascotPackConfig? pack,
    required Size stageSize,
    required double dockHeight,
  }) {
    if (pack == null || !pack.isActive) {
      return const <Widget>[];
    }
    const maxRimOverlap = 24.0;
    final maxSpriteSize = pack.maxComposerSpriteSizeDp;
    final margin = SkyIslandTokens.composerHorizontalMargin;
    final trailingReserve = isThinking
        ? SkyIslandTokens.spaceSm + SkyIslandTokens.composerStopPebbleHitTarget
        : 0.0;
    final usableWidth = stageSize.width - margin * 2.0 - trailingReserve;
    final effectiveWidth = usableWidth > maxSpriteSize
        ? usableWidth
        : maxSpriteSize;
    final maxLeft = margin + effectiveWidth - maxSpriteSize;
    final rawLeft =
        margin + effectiveWidth * pack.composerAlignX - maxSpriteSize * 0.5;
    final spriteLeft = rawLeft.clamp(
      margin,
      maxLeft > margin ? maxLeft : margin,
    );
    final bottomAnchorPx = (dockHeight - SkyIslandTokens.spaceMd).clamp(
      0.0,
      stageSize.height,
    );
    final positionedBottom = (bottomAnchorPx - maxRimOverlap).clamp(
      0.0,
      stageSize.height,
    );
    final effectiveMaxRim = bottomAnchorPx - positionedBottom;

    return <Widget>[
      Positioned(
        left: spriteLeft,
        bottom: positionedBottom,
        width: maxSpriteSize,
        height: maxSpriteSize + 18.0 + effectiveMaxRim,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => MascotComposerAnchor(
            state: controller.state,
            maxRimOverlapDp: effectiveMaxRim,
            islandOffsetListenable: composerIslandOffset,
            onTap: controller.registerTap,
          ),
        ),
      ),
    ];
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    detachDeckListenable();
    controller.dispose();
    composerIslandOffset.dispose();
    crownTugPulseEpoch.dispose();
  }
}
