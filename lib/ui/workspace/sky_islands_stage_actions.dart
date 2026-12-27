part of 'sky_islands_stage_controller.dart';

/// Block-level float, full-entry promotion, recall, group fission, and
/// detached-badge tap handlers for [SkyIslandsStageController].
extension SkyIslandsStageActions on SkyIslandsStageController {
  /// Switches the unified `Black Hole ⇄ KB` deck tab without triggering the
  /// empty-stash auto-close side effect while the deck is open.
  void setDeckTab(SingularityDeckTab tab) {
    if (singularity.store.activeDeckTab == tab) return;
    _suppressStoreCallbacks = true;
    try {
      singularity.store.setActiveDeckTab(tab);
    } finally {
      _suppressStoreCallbacks = false;
    }
    _notifyStageChanged();
  }

  /// Toggles between `Black Hole` and `KB` deck tabs safely.
  SingularityDeckTab toggleDeckTab() {
    _suppressStoreCallbacks = true;
    final SingularityDeckTab next;
    try {
      next = singularity.store.toggleDeckTab();
    } finally {
      _suppressStoreCallbacks = false;
    }
    _notifyStageChanged();
    return next;
  }

  /// Reorders an entry inside the Black Hole stash using 0-based storage
  /// indices on [SingularityWorkspaceController.collected].
  bool reorderCollected(int oldStorageIndex, int newStorageIndex) {
    _suppressStoreCallbacks = true;
    final bool moved;
    try {
      moved = singularity.store.reorder(oldStorageIndex, newStorageIndex);
    } finally {
      _suppressStoreCallbacks = false;
    }
    if (moved) {
      _bumpMembership();
      _notifyStageChanged();
    }
    return moved;
  }

  /// Removes a single entry from the Black Hole stash while keeping the deck
  /// open (e.g., so a 3-second Undo pill stays visible even when removing the
  /// last stashed entry).
  SingularityCollectedEntry? removeEntryKeepingDeckOpen(String entryId) {
    _suppressStoreCallbacks = true;
    final SingularityCollectedEntry? removed;
    try {
      removed = singularity.store.removeEntryById(entryId);
    } finally {
      _suppressStoreCallbacks = false;
    }
    if (removed != null) {
      _bumpMembership();
      _notifyStageChanged();
    }
    return removed;
  }

  /// Restores a previously removed entry back into the Black Hole stash
  /// (used by Undo pills).
  bool restoreEntryKeepingDeckOpen(SingularityCollectedEntry entry) {
    _suppressStoreCallbacks = true;
    final bool restored;
    try {
      restored = singularity.store.collectMembers(entry.members);
    } finally {
      _suppressStoreCallbacks = false;
    }
    if (restored) {
      _bumpMembership();
      _notifyStageChanged();
    }
    return restored;
  }

  /// Launches a [WorkspaceCardItem] (including [WorkspaceCardKind.knowledge]
  /// cards adapted via [WorkspaceCardItem.fromKnowledgeCard]) directly onto
  /// the 2D Sky Islands physics canvas so it inherits spring physics, fling,
  /// edge bounce, collision fusion, composer quoting, and Black Hole capture.
  void launchWorkspaceCardViaWhiteHole(
    WorkspaceCardItem item, {
    bool closeDeck = true,
    Offset? originGlobalPos,
  }) {
    if (closeDeck && singularity.deckOpen) {
      singularity.deckOpen = false;
    }

    for (final existing in islands) {
      if (existing.containsCardId(item.id)) {
        if (existing.isAbsorbing) return;
        existing
          ..zOrder = ++_zCounter
          ..scale = 1.07
          ..scaleVelocity = 1.2;
        _emitWave(existing.position, warmAccent, startRadius: 14, maxRadius: 42);
        _ensureTickerRunning();
        _notifyStageChanged();
        return;
      }
    }

    if (isCardInSingularity(item.id)) {
      _suppressStoreCallbacks = true;
      try {
        singularity.store.removeCardsByIds(<String>[item.id]);
      } finally {
        _suppressStoreCallbacks = false;
      }
    }

    if (originGlobalPos != null) {
      floatCard(item, originGlobalPos: originGlobalPos);
      return;
    }

    if (engine.collapseAllExpanded(animateRestore: true)) {
      _ensureTickerRunning();
    }
    _spawnWhiteHoleJetBody(<WorkspaceCardItem>[item]);
  }
  /// One-tap floating spawn used by the paragraph/block `浮起` action bar
  /// (ideal for wide horizontal-scroll code blocks and tables).
  void floatCard(WorkspaceCardItem item, {Offset? originGlobalPos}) {
    for (final existing in islands) {
      if (existing.containsCardId(item.id)) {
        if (existing.isAbsorbing) return;
        existing
          ..zOrder = ++_zCounter
          ..scale = 1.07
          ..scaleVelocity = 1.2;
        _emitWave(existing.position, warmAccent, startRadius: 14, maxRadius: 42);
        _ensureTickerRunning();
        _notifyStageChanged();
        return;
      }
    }
    if (isCardInSingularity(item.id)) {
      if (!singularity.deckOpen) {
        toggleDeck();
      }
      return;
    }
    collapseOverlays();
    final effectiveSize = stageSize.isEmpty ? const Size(390, 844) : stageSize;
    final width = SkyIslandBody.compactWidthForViewport(effectiveSize.width);
    final rawPos = originGlobalPos != null
        ? _globalToStage(originGlobalPos)
        : Offset(effectiveSize.width * 0.5, effectiveSize.height * 0.34);
    final island = SkyIslandBody(
      id: item.id,
      card: item,
      position: rawPos,
      zOrder: ++_zCounter,
      compactWidth: width,
    )
      ..scale = 0.72
      ..scaleVelocity = 4.6;
    final bounds = engine.islandBoundsFor(
      island,
      effectiveSize,
      safePadding,
      bottomDockHeight: bottomDockHeight,
    );
    var spawnPos = Offset(
      rawPos.dx.clamp(bounds.left, bounds.right).toDouble(),
      rawPos.dy.clamp(bounds.top, bounds.bottom).toDouble(),
    );
    // Avoid landing directly on top of another resting capsule.
    for (var attempt = 0; attempt < 6; attempt++) {
      final overlaps = islands.any(
        (other) =>
            !other.isAbsorbing &&
            (other.position.dx - spawnPos.dx).abs() < width * 0.45 &&
            (other.position.dy - spawnPos.dy).abs() <
                SkyIslandBody.compactHeight * 0.85,
      );
      if (!overlaps) break;
      final shiftedY = (spawnPos.dy + SkyIslandBody.compactHeight + 10.0)
          .clamp(bounds.top, bounds.bottom)
          .toDouble();
      if ((shiftedY - spawnPos.dy).abs() < 4.0) {
        spawnPos = Offset(
          (spawnPos.dx + 28.0).clamp(bounds.left, bounds.right).toDouble(),
          bounds.top,
        );
      } else {
        spawnPos = Offset(spawnPos.dx, shiftedY);
      }
    }
    island.position = spawnPos;
    islands.add(island);
    _emitWave(spawnPos, warmAccent, startRadius: 16.0, maxRadius: 48.0);
    if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _bumpMembership();
    _ensureTickerRunning();
    _notifyStageChanged();
  }

  /// Replaces a floating block-excerpt capsule in-place with its full parent
  /// message card (`取整条` fallback action).
  void promoteBlockToFullEntry(
    SkyIslandBody blockIsland,
    WorkspaceCardItem fullItem,
  ) {
    if (blockIsland.isAbsorbing || blockIsland.isGroup) return;
    for (final existing in islands) {
      if (existing.containsCardId(fullItem.id)) {
        if (!existing.isAbsorbing) {
          existing
            ..zOrder = ++_zCounter
            ..scale = 1.07
            ..scaleVelocity = 1.2;
          _emitWave(existing.position, warmAccent, startRadius: 14, maxRadius: 42);
          _ensureTickerRunning();
          _notifyStageChanged();
        }
        return;
      }
    }
    if (isCardInSingularity(fullItem.id)) {
      if (!singularity.deckOpen) toggleDeck();
      return;
    }
    blockIsland
      ..id = fullItem.id
      ..members.clear()
      ..members.add(fullItem)
      ..zOrder = ++_zCounter;
    engine.refreshExpandedLayout(
      stageSize: stageSize,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
    );
    _emitWave(blockIsland.position, warmAccent, startRadius: 14, maxRadius: 46);
    if (hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    _bumpMembership();
    _ensureTickerRunning();
    _notifyStageChanged();
  }

  Offset _resolveReturnTarget(String cardId, Offset fallbackOrigin) {
    final slotBox = _timelineSlotKeys[cardId]?.currentContext
        ?.findRenderObject() as RenderBox?;
    if (slotBox != null && slotBox.attached && slotBox.hasSize) {
      final center = _globalToStage(
        slotBox.localToGlobal(slotBox.size.center(Offset.zero)),
      );
      if (center.dy >= -24.0 && center.dy <= stageSize.height + 24.0) {
        return center;
      }
    }
    final targetX = fallbackOrigin.dx
        .clamp(56.0, math.max(56.0, stageSize.width - 56.0))
        .toDouble();
    return Offset(targetX, -56.0);
  }

  void recallIsland(
    SkyIslandBody island, {
    Offset? target,
    double delaySec = 0.0,
    bool emitHaptic = true,
  }) {
    if (island.isAbsorbing) return;
    if (island.isExpanded) engine.collapseAllExpanded(animateRestore: true);
    _activeJetTargets.remove(island.id);

    if (island.isGroup) {
      final origin = island.position;
      final members = List<WorkspaceCardItem>.of(island.members);
      islands.remove(island);
      for (var i = 0; i < members.length; i++) {
        final m = members[i];
        islands.add(
          SkyIslandBody(
            id: m.id,
            card: m,
            position: origin,
            zOrder: ++_zCounter,
            compactWidth: island.compactWidth,
          )
            ..scale = 1.0
            ..isAbsorbing = true
            ..absorbingIntoHorizon = false
            ..absorbDelaySec = delaySec + i * 0.045
            ..absorbTarget = target ?? _resolveReturnTarget(m.id, origin),
        );
      }
      _emitWave(origin, warmAccent, startRadius: 14, maxRadius: 44);
      if (emitHaptic && hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
      _bumpMembership();
      _ensureTickerRunning();
      _notifyStageChanged();
      return;
    }

    final isDraftDiscard = !island.isGroup && island.card.isComposerDraft;
    island
      ..isAbsorbing = true
      ..absorbingIntoHorizon = false
      ..absorbDelaySec = delaySec
      ..isExpanded = false
      ..smoothTarget = null
      ..absorbTarget =
          target ?? _resolveReturnTarget(island.id, island.position);
    _emitWave(
      island.position,
      isDraftDiscard ? focusAccent : warmAccent,
      startRadius: isDraftDiscard ? 16.0 : 12.0,
      maxRadius: isDraftDiscard ? 56.0 : 34.0,
      durationSec: isDraftDiscard ? 0.34 : 0.44,
    );
    if (emitHaptic && hapticsEnabled) {
      unawaited(
        isDraftDiscard
            ? HapticFeedback.mediumImpact()
            : HapticFeedback.lightImpact(),
      );
    }
    _ensureTickerRunning();
    _notifyStageChanged();
  }

  void onExtractMember(SkyIslandBody group, String memberId, double dir) {
    if (group.isAbsorbing || group.isDragging) return;
    if (engine.extractMemberFromGroup(
          group: group,
          memberId: memberId,
          nextZOrder: ++_zCounter,
          horizontalDirection: dir,
          stageSize: stageSize.isEmpty ? null : stageSize,
        ) !=
        null) {
      engine.refreshExpandedLayout(
        stageSize: stageSize,
        safePadding: safePadding,
        bottomDockHeight: bottomDockHeight,
      );
      _bumpMembership();
      _ensureTickerRunning();
      _notifyStageChanged();
    }
  }

  void onScatterGroup(SkyIslandBody group) {
    if (group.isAbsorbing || group.isDragging) return;
    engine.scatterGroup(
      group: group,
      allocateZOrder: () => ++_zCounter,
      stageSize: stageSize.isEmpty ? null : stageSize,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
    );
    _bumpMembership();
    _ensureTickerRunning();
    _notifyStageChanged();
  }

  void onTapDetachedPlaceholder(WorkspaceCardItem item) {
    for (final island in islands) {
      if (island.containsCardId(item.id)) {
        if (island.isAbsorbing || island.isDragging) return;
        if (island.isGroup) {
          onExtractMember(island, item.id, 0.0);
        } else {
          recallIsland(island);
        }
        return;
      }
    }
    for (final entry in singularity.collected) {
      if (entry.containsCardId(item.id)) {
        if (!singularity.deckOpen) {
          toggleDeck();
        }
        return;
      }
    }
  }

  /// Sucks all currently floating (non-absorbing) capsules on stage back into
  /// the off-screen Black Hole in a smooth nearest-first inward swirl cascade.
  void vacuumAllToSingularity() {
    _salvoTimer?.cancel();
    _salvoTimer = null;
    if (singularity.deckOpen) {
      singularity.deckOpen = false;
    }
    final targets = islands
        .where((body) => !body.isAbsorbing)
        .toList(growable: false);
    if (targets.isEmpty) {
      _notifyStageChanged();
      return;
    }

    if (_handoffPointerId != null) {
      _setHandoffPointer(null, null, null);
    }
    engine
      ..cancelActiveZip(restoreAnchors: false)
      ..collapseAllExpanded(animateRestore: false)
      ..resetProximityState();

    final effectiveSize =
        stageSize.isEmpty ? const Size(390, 844) : stageSize;
    final singCenter = SkyIslandsPhysicsEngine.singularityCenter(
      effectiveSize,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    final sorted = List<SkyIslandBody>.of(targets)
      ..sort((a, b) {
        final da = (singCenter - a.position).distanceSquared;
        final db = (singCenter - b.position).distanceSquared;
        return da.compareTo(db);
      });

    final total = sorted.length;
    for (var i = 0; i < total; i++) {
      final island = sorted[i];
      _activeJetTargets.remove(island.id);
      final toC = singCenter - island.position;
      final dist = math.max(1.0, toC.distance);
      final rHat = toC / dist;
      final tangent = Offset(-rHat.dy, rHat.dx);
      final isBoundaryCard = i == 0 || i == total - 1;
      final staggerSec = total <= 1 ? 0.0 : math.min(i * 0.030, 0.36);

      island
        ..isDragging = false
        ..isAbsorbing = true
        ..absorbingIntoHorizon = true
        ..absorbDelaySec = staggerSec
        ..gravityImmunitySec = 0.0
        ..isExpanded = false
        ..smoothTarget = null
        ..fusionPreheat = 0.0
        ..velocity = rHat * 260.0 + tangent * 220.0
        ..onAbsorbComplete = () {
          singularity.store.collectMembers(island.members);
          singularity
            ..holdFieldSec = 0.44
            ..massPulseVelocity = math.min(
              singularity.massPulseVelocity + (isBoundaryCard ? 3.8 : 1.4),
              8.5,
            );
          if (isBoundaryCard) {
            _emitGiantHorizonWave(warmAccent);
            if (hapticsEnabled) unawaited(HapticFeedback.heavyImpact());
          }
          _bumpMembership();
          _ensureTickerRunning();
        };
    }

    singularity.holdFieldSec = math.max(singularity.holdFieldSec, 0.45);
    _emitGiantHorizonWave(focusAccent);
    if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _bumpMembership();
    _ensureTickerRunning();
    _notifyStageChanged();
  }

  /// Releases the Singularity Black Hole immediately after a successful
  /// zero-modal `Crystallize -> KB` capture, pulsing the horizon rim cleanly.
  void completeSingularityCrystallize() {
    _salvoTimer?.cancel();
    _salvoTimer = null;
    singularity.deckOpen = false;
    singularity.store.clear();
    singularity
      ..holdFieldSec = 0.32
      ..massPulseVelocity = math.max(singularity.massPulseVelocity, 4.2);
    _emitGiantHorizonWave(warmAccent);
    if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _bumpMembership();
    _ensureTickerRunning();
    _notifyStageChanged();
  }
}
