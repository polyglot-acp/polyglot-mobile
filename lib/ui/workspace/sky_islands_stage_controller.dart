import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/scheduler.dart' show Ticker, TickerProvider;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'sky_islands_engine.dart';
import 'sky_islands_interactions.dart';
import 'sky_islands_models.dart';

part 'sky_islands_stage_actions.dart';

/// Stage-scoped controller orchestrating the Sky Islands 2D spatial workspace
/// on top of a live `ChatScreen` while delegating cross-session Black Hole
/// persistence to the App-scoped [SingularityWorkspaceController].
///
/// Key engineering invariants:
/// - **Demand-driven Ticker**: sleeps cleanly whenever all bodies, waves,
///   guides, and springs settle so resting CPU cost is 0% and widget tests
///   using `pumpAndSettle()` complete immediately.
/// - **Session isolation**: [resetSessionStage] clears floating capsules,
///   active gestures, and salvo timers when switching sessions without ever
///   clearing the App-scoped [SingularityWorkspaceController].
/// - **Isolated rebuild channels**: 60/120Hz physics ticks notify only the
///   overlay layer via [ChangeNotifier]; timeline placeholders subscribe only
///   to [membershipListenable] (which ticks strictly on peel/swallow/recall).
final class SkyIslandsStageController extends ChangeNotifier {
  SkyIslandsStageController({
    required TickerProvider vsync,
    required SingularityWorkspaceController singularityStore,
    required this.stageKey,
    this.hapticsEnabled = true,
    this.warmAccent = const Color(0xFFCFA97C),
    this.focusAccent = const Color(0xFF8EA6D8),
    this.onDropCardToComposer,
  }) : singularity = SingularityStageState(store: singularityStore) {
    engine = SkyIslandsPhysicsEngine(
      singularity: singularity,
      islands: islands,
      waves: waves,
      guides: guides,
      hints: hints,
      warmAccent: warmAccent,
      onEmitWave: _emitWave,
      onInFlightCapture: swallowIntoSingularity,
      onEdgeFlingRecall: (island, exitTarget) =>
          recallIsland(island, target: exitTarget),
      hapticsEnabled: hapticsEnabled,
    );
    _ticker = vsync.createTicker(_onTick);
    singularity.store.addListener(_onStoreChanged);
    unawaited(_loadLensShader());
  }

  static const String kLensShaderAsset = 'shaders/gravity_lens.frag';

  final GlobalKey stageKey;
  final bool hapticsEnabled;
  Color warmAccent;
  Color focusAccent;
  ValueChanged<List<WorkspaceCardItem>>? onDropCardToComposer;

  final SingularityStageState singularity;
  final List<SkyIslandBody> islands = <SkyIslandBody>[];
  final List<HorizonWaveRipple> waves = <HorizonWaveRipple>[];
  final List<AlignmentGuideLine> guides = <AlignmentGuideLine>[];
  final List<FloatingPhysicsHint> hints = <FloatingPhysicsHint>[];
  late final SkyIslandsPhysicsEngine engine;

  final ValueNotifier<int> _membershipVersion = ValueNotifier<int>(0);
  ValueListenable<int> get membershipListenable => _membershipVersion;
  final ValueNotifier<bool> _scrollLocked = ValueNotifier<bool>(false);
  ValueListenable<bool> get scrollLockedListenable => _scrollLocked;
  final ValueNotifier<bool> _composerDropArmed = ValueNotifier<bool>(false);
  ValueListenable<bool> get composerDropArmedListenable => _composerDropArmed;
  final ValueNotifier<bool> _deckOpenNotifier = ValueNotifier<bool>(false);
  ValueListenable<bool> get deckOpenListenable => _deckOpenNotifier;

  final Map<String, GlobalKey> _timelineSlotKeys = <String, GlobalKey>{};
  final Map<String, Offset> _activeJetTargets = <String, Offset>{};
  final Map<int, VelocityTracker> _pointerTrackers = <int, VelocityTracker>{};
  final Map<int, Offset> _activePointerGlobalPos = <int, Offset>{};

  SkyPhysicsTuning tuning = SkyPhysicsTuning.defaults;
  ui.FragmentProgram? lensProgram;
  Size stageSize = Size.zero;
  EdgeInsets safePadding = EdgeInsets.zero;
  double bottomDockHeight = 96.0;
  bool keyboardOpen = false;

  int _zCounter = 1;
  int _whiteHoleBurstCounter = 0;
  int _idleFrames = 0;
  int? _handoffPointerId;
  String? _handoffIslandId;
  Offset? _handoffLastStagePos;
  Timer? _salvoTimer;
  late final Ticker _ticker;
  Duration? _lastTick;
  bool _disposed = false;
  bool _suppressStoreCallbacks = false;

  bool get isScrollLocked => _handoffPointerId != null;
  int get collectedCardCount => singularity.totalCardCount;
  int get activeFloatingCount =>
      islands.where((body) => !body.isAbsorbing).length;
  int get activeFloatingCardCount => islands
      .where((body) => !body.isAbsorbing)
      .fold<int>(0, (sum, body) => sum + body.groupSize);
  bool get deckOpen => singularity.deckOpen;

  /// Dynamic viewport-aware capacity of capsules fitting cleanly in the upper
  /// half (~50–55%) of the usable physics stage above the composer dock.
  int get maxUpperHalfStageCapacity {
    final effectiveSize =
        stageSize.isEmpty ? const Size(390, 844) : stageSize;
    return SkyIslandsSingularityGeometry.computeUpperHalfStageCapacity(
      stageSize: effectiveSize,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
    );
  }

  /// Remaining open upper-half stage slots after subtracting currently
  /// floating (non-absorbing) bodies.
  int get remainingEjectSlots =>
      math.max(0, maxUpperHalfStageCapacity - activeFloatingCount);

  /// Number of stashed entries that the next `全部喷出` click will eject.
  int get nextSalvoEjectCount =>
      math.min(singularity.store.entryCount, remainingEjectSlots);

  GlobalKey slotKeyForCard(String cardId) =>
      _timelineSlotKeys.putIfAbsent(cardId, GlobalKey.new);

  void updateViewport({
    required Size size,
    required EdgeInsets padding,
    double? bottomDockHeight,
    bool? keyboardOpen,
    Color? nextWarmAccent,
    Color? nextFocusAccent,
  }) {
    final nextDock = bottomDockHeight ?? this.bottomDockHeight;
    final nextKeyboard = keyboardOpen ?? this.keyboardOpen;
    final layoutChanged =
        !size.isEmpty &&
        (stageSize != size ||
            safePadding != padding ||
            (this.bottomDockHeight - nextDock).abs() > 0.5 ||
            this.keyboardOpen != nextKeyboard);
    final prevKeyboardOpen = this.keyboardOpen;
    stageSize = size;
    safePadding = padding;
    this.bottomDockHeight = nextDock;
    this.keyboardOpen = nextKeyboard;
    if (nextWarmAccent != null && nextWarmAccent != warmAccent) {
      warmAccent = nextWarmAccent;
      engine.setWarmAccent(nextWarmAccent);
    }
    if (nextFocusAccent != null) focusAccent = nextFocusAccent;
    if (layoutChanged && (islands.isNotEmpty || singularity.deckOpen)) {
      final responsiveW = SkyIslandBody.compactWidthForViewport(size.width);
      for (final island in islands) {
        island.compactWidth = responsiveW;
        // ADR 0014 §6.2: opening the soft keyboard tucks active 2D floating
        // cards cleanly into the upper half of the visible stage.
        if (nextKeyboard && !island.isAbsorbing && !island.isDragging) {
          final bounds = engine.islandBoundsFor(
            island,
            size,
            padding,
            bottomDockHeight: nextDock,
          );
          final upperHalfMaxY = math.max(
            bounds.top,
            math.min(bounds.bottom, size.height * 0.50),
          );
          final clamped = Offset(
            island.position.dx.clamp(bounds.left, bounds.right).toDouble(),
            island.position.dy.clamp(bounds.top, upperHalfMaxY).toDouble(),
          );
          if (clamped != island.position || !prevKeyboardOpen) {
            island
              ..isExpanded = false
              ..smoothTarget = clamped
              ..velocity = Offset.zero;
          }
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed) return;
        if (islands.isNotEmpty) {
          _ensureTickerRunning();
        }
        if (singularity.deckOpen) {
          notifyListeners();
        }
      });
    }
  }

  bool isCardFloating(String cardId) =>
      islands.any((body) => body.containsCardId(cardId));

  bool isCardInSingularity(String cardId) =>
      singularity.store.containsCardId(cardId);

  List<SkyIslandBody> sortedIslands() =>
      List<SkyIslandBody>.of(islands)
        ..sort((a, b) => a.zOrder.compareTo(b.zOrder));

  Future<void> _loadLensShader() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      final program = await ui.FragmentProgram.fromAsset(kLensShaderAsset);
      if (_disposed) return;
      lensProgram = program;
      notifyListeners();
    } catch (_) {
      // Safe fallback when shader asset is unavailable (e.g. headless tests).
    }
  }

  void _onStoreChanged() {
    if (_disposed || _suppressStoreCallbacks) return;
    if (singularity.store.isEmpty &&
        activeFloatingCount == 0 &&
        singularity.deckOpen) {
      singularity.deckOpen = false;
    }
    _bumpMembership();
    notifyListeners();
  }

  void _setHandoffPointer(int? pointerId, String? islandId, Offset? pos) {
    _handoffPointerId = pointerId;
    _handoffIslandId = islandId;
    _handoffLastStagePos = pos;
    if (!_disposed && _scrollLocked.value != (pointerId != null)) {
      _scrollLocked.value = pointerId != null;
    }
  }

  /// Returns `true` when [stagePos] hovers over the Composer Dock magnetic top
  /// lip while staying clear of the bottom-right Singularity Black Hole band.
  bool isOverComposerDropLip(Offset stagePos) {
    if (onDropCardToComposer == null || stageSize.isEmpty) return false;
    // Trigger strictly over the composer dock surface (plus an 8dp magnetic
    // rim), never inside the timeline region above the dock where bottom-most
    // messages are horizontally peeled.
    final lipTop = (stageSize.height - bottomDockHeight - 8.0)
        .clamp(stageSize.height * 0.52, stageSize.height)
        .toDouble();
    if (stagePos.dy < lipTop) return false;
    // Reserve the right corner for the Singularity (`◉ N`) capture orb.
    if (stagePos.dx > stageSize.width * 0.78) return false;
    final sample = engine.evaluateFieldAt(
      position: stagePos,
      stageSize: stageSize,
      tuning: tuning,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    return !sample.inCaptureBand;
  }

  void _setComposerDropArmed(bool armed, {bool deferNotify = false}) {
    if (_disposed || _composerDropArmed.value == armed) return;
    if (armed && hapticsEnabled) {
      unawaited(HapticFeedback.selectionClick());
    }
    if (deferNotify) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && _composerDropArmed.value != armed) {
          _composerDropArmed.value = armed;
        }
      });
    } else {
      _composerDropArmed.value = armed;
    }
  }

  void _bumpMembership() {
    if (!_disposed) {
      _membershipVersion.value++;
    }
  }

  void _notifyStageChanged() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _ensureTickerRunning() {
    if (_disposed) return;
    _idleFrames = 0;
    if (!_ticker.isActive) {
      _lastTick = null;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    if (_disposed) return;
    final prev = _lastTick;
    _lastTick = elapsed;
    if (prev == null) return;
    final effectiveSize = stageSize.isEmpty ? const Size(390, 844) : stageSize;
    final dt = ((elapsed - prev).inMicroseconds / 1e6).clamp(0.001, 0.033);

    final countBefore = islands.length;
    engine.step(
      dt: dt,
      tuning: tuning,
      stageSize: effectiveSize,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    );
    if (islands.length != countBefore) {
      _bumpMembership();
    }

    notifyListeners();

    if (_handoffPointerId == null &&
        _salvoTimer == null &&
        engine.isPhysicallyIdle) {
      _idleFrames++;
      if (_idleFrames >= 2 && _ticker.isActive) {
        _ticker.stop();
        _lastTick = null;
      }
    } else {
      _idleFrames = 0;
    }
  }

  void _emitWave(
    Offset center,
    Color color, {
    double startRadius = 22.0,
    double maxRadius = 64.0,
    double durationSec = 0.44,
    bool isHorizonWave = false,
  }) {
    waves.add(
      HorizonWaveRipple(
        center: center,
        color: color,
        startRadius: startRadius,
        maxRadius: maxRadius,
        durationSec: durationSec,
        isHorizonWave: isHorizonWave,
      ),
    );
    _ensureTickerRunning();
  }

  void _emitGiantHorizonWave(Color color) {
    if (stageSize.isEmpty) return;
    final rH = SkyIslandsPhysicsEngine.horizonRadius(stageSize);
    _emitWave(
      SkyIslandsPhysicsEngine.singularityCenter(
        stageSize,
        bottomDockHeight: bottomDockHeight,
        keyboardOpen: keyboardOpen,
      ),
      color,
      startRadius: rH,
      maxRadius: rH + tuning.fieldReach * 0.92,
      durationSec: 0.58,
      isHorizonWave: true,
    );
  }

  Offset _globalToStage(Offset globalPos) {
    final box = stageKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return globalPos;
    return box.globalToLocal(globalPos);
  }

  SkyIslandBody? _findIsland(String id) {
    for (final island in islands) {
      if (island.id == id) return island;
    }
    return null;
  }

  /// Commits any cards currently mid-spiral into the Black Hole so switching
  /// sessions, popping `ChatScreen`, or disabling the feature never drops them.
  void _flushPendingHorizonSwallows({bool deferNotify = false}) {
    for (final island in islands) {
      if (island.isAbsorbing && island.absorbingIntoHorizon) {
        island.onAbsorbComplete = null;
        singularity.store.collectMembers(
          island.members,
          deferNotify: deferNotify,
        );
      }
    }
  }

  /// Clears session-local floating capsules, timers, and pointer handoff when
  /// switching chats, while keeping the App-scoped Singularity stash intact!
  void resetSessionStage({bool notify = true}) {
    _suppressStoreCallbacks = !notify;
    try {
      _flushPendingHorizonSwallows(deferNotify: !notify);
    } finally {
      _suppressStoreCallbacks = false;
    }
    _salvoTimer?.cancel();
    _salvoTimer = null;
    _activeJetTargets.clear();
    _timelineSlotKeys.clear();
    _pointerTrackers.clear();
    _activePointerGlobalPos.clear();
    _handoffPointerId = null;
    _handoffIslandId = null;
    _handoffLastStagePos = null;
    _setComposerDropArmed(false, deferNotify: !notify);
    if (!_disposed && _scrollLocked.value) {
      if (notify) {
        _scrollLocked.value = false;
      } else {
        // Defer scrollLock notification past didUpdateWidget build phase.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_disposed && _handoffPointerId == null && _scrollLocked.value) {
            _scrollLocked.value = false;
          }
        });
      }
    }
    islands.clear();
    waves.clear();
    guides.clear();
    hints.clear();
    singularity
      ..deckOpen = false
      ..holdFieldSec = 0.0
      ..fieldActivation = 0.0
      ..massPulse = 0.0
      ..massPulseVelocity = 0.0;
    if (!_disposed && _deckOpenNotifier.value) {
      if (notify) {
        _deckOpenNotifier.value = false;
      } else {
        // Defer deckOpen notification past didUpdateWidget build phase so
        // PopScope never stays wedged with canPop=false after session switch.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_disposed && !singularity.deckOpen && _deckOpenNotifier.value) {
            _deckOpenNotifier.value = false;
          }
        });
      }
    }
    engine
      ..cancelActiveZip(restoreAnchors: false)
      ..collapseAllExpanded(animateRestore: false)
      ..resetProximityState();
    if (_ticker.isActive) {
      _ticker.stop();
      _lastTick = null;
    }
    if (notify) {
      _bumpMembership();
      notifyListeners();
    }
  }

  void collapseOverlays() {
    var changed = false;
    if (singularity.deckOpen) {
      singularity.deckOpen = false;
      changed = true;
    }
    if (engine.collapseAllExpanded(animateRestore: true)) {
      changed = true;
      _ensureTickerRunning();
    }
    if (changed) notifyListeners();
  }

  void toggleDeck() {
    _salvoTimer?.cancel();
    _salvoTimer = null;
    if (hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    if (engine.collapseAllExpanded(animateRestore: true)) {
      _ensureTickerRunning();
    }
    singularity.deckOpen = !singularity.deckOpen;
    notifyListeners();
  }

  void closeDeck() {
    if (!singularity.deckOpen) return;
    singularity.deckOpen = false;
    notifyListeners();
  }

  // ── Zero-Lift Stage Pointer Handoff ──────────────────────────────────────

  int? _findActivePointerClosestTo(Offset globalPos) {
    int? bestId;
    var bestDistSq = double.infinity;
    for (final entry in _activePointerGlobalPos.entries) {
      final d = entry.value - globalPos;
      final distSq = d.dx * d.dx + d.dy * d.dy;
      if (distSq < bestDistSq) {
        bestDistSq = distSq;
        bestId = entry.key;
      }
    }
    return bestId;
  }

  void onStagePointerDown(PointerDownEvent event) {
    _activePointerGlobalPos[event.pointer] = event.position;
    final tracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
    _pointerTrackers[event.pointer] = tracker;
  }

  void onStagePointerMove(PointerMoveEvent event) {
    if (_activePointerGlobalPos.containsKey(event.pointer)) {
      _activePointerGlobalPos[event.pointer] = event.position;
    }
    _pointerTrackers[event.pointer]?.addPosition(
      event.timeStamp,
      event.position,
    );
    if (event.pointer != _handoffPointerId || _handoffIslandId == null) {
      return;
    }
    final island = _findIsland(_handoffIslandId!);
    if (island == null || island.isAbsorbing) {
      _setHandoffPointer(null, null, null);
      return;
    }
    final stagePos = _globalToStage(event.position);
    final prev = _handoffLastStagePos;
    final delta = prev != null ? stagePos - prev : event.delta;
    _handoffLastStagePos = stagePos;
    island.position = stagePos;
    island.velocity = delta * 60.0;
    _setComposerDropArmed(isOverComposerDropLip(stagePos));
    _ensureTickerRunning();
  }

  void onStagePointerUp(PointerUpEvent event) {
    _activePointerGlobalPos.remove(event.pointer);
    final tracker = _pointerTrackers.remove(event.pointer);
    if (event.pointer != _handoffPointerId) return;
    final islandId = _handoffIslandId;
    _setHandoffPointer(null, null, null);
    if (islandId != null) {
      final island = _findIsland(islandId);
      if (island != null) {
        final velocity =
            tracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
        _finishIslandDrag(island, velocity);
      }
    }
    notifyListeners();
  }

  void onStagePointerCancel(PointerCancelEvent event) {
    _activePointerGlobalPos.remove(event.pointer);
    _pointerTrackers.remove(event.pointer);
    if (event.pointer != _handoffPointerId) return;
    final island = _handoffIslandId != null
        ? _findIsland(_handoffIslandId!)
        : null;
    _setHandoffPointer(null, null, null);
    if (island != null) _finishIslandDrag(island, Offset.zero);
    notifyListeners();
  }

  void onPeelStart(WorkspaceCardItem item, Offset globalPos, int pointerId) {
    if (_handoffPointerId != null) return;
    if (isCardFloating(item.id) || isCardInSingularity(item.id)) return;
    collapseOverlays();
    final localPos = _globalToStage(globalPos);
    final width = SkyIslandBody.compactWidthForViewport(stageSize.width);
    final resolvedPointer =
        (pointerId >= 0 && _activePointerGlobalPos.containsKey(pointerId))
            ? pointerId
            : _findActivePointerClosestTo(globalPos);
    final island = SkyIslandBody(
      id: item.id,
      card: item,
      position: localPos,
      zOrder: ++_zCounter,
      compactWidth: width,
    )
      ..isDragging = resolvedPointer != null
      ..scale = 0.84
      ..scaleVelocity = 3.8;
    islands.add(island);

    if (resolvedPointer != null) {
      _setHandoffPointer(resolvedPointer, item.id, localPos);
    }

    _emitWave(localPos, warmAccent, startRadius: 16.0, maxRadius: 48.0);
    if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _bumpMembership();
    _ensureTickerRunning();
    notifyListeners();
  }

  /// Continuously lifts an active composer draft into the 2D spatial stage
  /// without breaking the active touch pointer, enabling seamless mid-air
  /// parking, Black Hole swallowing, or upward fling-to-discard.
  bool onLiftComposerDraft(
    WorkspaceCardItem draftItem,
    Offset globalPos,
    int pointerId,
  ) {
    if (_handoffPointerId != null) return false;
    if (isCardFloating(draftItem.id) || isCardInSingularity(draftItem.id)) {
      return false;
    }
    collapseOverlays();
    final localPos = _globalToStage(globalPos);
    final width = SkyIslandBody.compactWidthForViewport(stageSize.width);
    final resolvedPointer =
        (pointerId >= 0 && _activePointerGlobalPos.containsKey(pointerId))
            ? pointerId
            : _findActivePointerClosestTo(globalPos);
    final island = SkyIslandBody(
      id: draftItem.id,
      card: draftItem,
      position: localPos,
      zOrder: ++_zCounter,
      compactWidth: width,
    )
      ..isDragging = resolvedPointer != null
      ..scale = 0.86
      ..scaleVelocity = 4.2;
    islands.add(island);

    if (resolvedPointer != null) {
      _setHandoffPointer(resolvedPointer, draftItem.id, localPos);
    }

    _emitWave(localPos, focusAccent, startRadius: 18.0, maxRadius: 54.0);
    if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _bumpMembership();
    _ensureTickerRunning();
    notifyListeners();
    return true;
  }

  // ── Capsule Interactions ─────────────────────────────────────────────────

  void onIslandDragStart(SkyIslandBody island, Offset globalPosition) {
    if (island.isAbsorbing) return;
    final wasExpandedGroup = island.isExpanded && island.isGroup;
    singularity.deckOpen = false;
    engine.beginIslandDrag(island);
    island
      ..isExpanded = false
      ..smoothTarget = null
      ..isDragging = true
      ..gravityImmunitySec = 0.0
      ..zOrder = ++_zCounter
      ..velocity = Offset.zero;
    // Collapsing an expanded fused group unmounts its header GestureDetector;
    // hand off the currently active pointer closest to the touch to the root
    // stage Listener seamlessly, or release dragging cleanly if no pointer is
    // currently down (never strand `isDragging = true`).
    if (wasExpandedGroup) {
      final activePtr = _findActivePointerClosestTo(globalPosition);
      if (activePtr != null && _handoffPointerId == null) {
        _setHandoffPointer(activePtr, island.id, _globalToStage(globalPosition));
      } else {
        island.isDragging = false;
      }
    }
    if (hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    _ensureTickerRunning();
    notifyListeners();
  }

  void onIslandDragUpdate(SkyIslandBody island, Offset delta) {
    if (island.isAbsorbing) return;
    island.position += delta;
    island.velocity = delta * 60.0;
    _setComposerDropArmed(isOverComposerDropLip(island.position));
    _ensureTickerRunning();
  }

  void onIslandDragEnd(SkyIslandBody island, Offset velocity) {
    _finishIslandDrag(island, velocity);
  }

  /// Cancels an active single-finger drag cleanly (e.g. when a 2nd finger
  /// lands to pinch-split a fused group) without committing capture or fusion.
  void onIslandDragCancel(SkyIslandBody island) {
    if (island.isAbsorbing) return;
    _setComposerDropArmed(false);
    island
      ..isDragging = false
      ..velocity = Offset.zero;
    engine
      ..cancelActiveZip(restoreAnchors: true)
      ..resetProximityState();
    _ensureTickerRunning();
    notifyListeners();
  }

  void toggleIslandExpanded(SkyIslandBody island) {
    if (island.isAbsorbing) return;
    singularity.deckOpen = false;
    engine.toggleExpandedIsland(
      island,
      stageSize: stageSize,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
    );
    if (island.isExpanded) {
      island.zOrder = ++_zCounter;
    }
    if (hapticsEnabled) unawaited(HapticFeedback.selectionClick());
    _ensureTickerRunning();
    notifyListeners();
  }

  void _finishIslandDrag(SkyIslandBody island, Offset releaseVelocity) {
    _setComposerDropArmed(false);
    if (island.isAbsorbing || !island.isDragging) return;
    island.isDragging = false;
    _ensureTickerRunning();

    final zipped = engine.resolveDragReleaseZip(island);
    if (zipped != null) {
      engine.resetProximityState();
      _bumpMembership();
      notifyListeners();
      return;
    }

    final fusionOutcome = engine.resolveDragReleaseFusion(
      dragged: island,
      releaseVelocity: releaseVelocity,
    );
    engine.resetProximityState();
    if (fusionOutcome == FusionAttemptResult.fused ||
        fusionOutcome == FusionAttemptResult.blockedOverCap) {
      _bumpMembership();
      notifyListeners();
      return;
    }

    if (engine.shouldCaptureOnRelease(
      position: island.position,
      releaseVelocity: releaseVelocity,
      stageSize: stageSize,
      tuning: tuning,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
    )) {
      island.velocity = Offset(
        releaseVelocity.dx.clamp(-1800.0, 1800.0),
        releaseVelocity.dy.clamp(-1800.0, 1800.0),
      );
      swallowIntoSingularity(island);
      return;
    }

    // TD-005: Direct 2D floating card -> Composer Dock magnetic lip attach.
    if (onDropCardToComposer != null && isOverComposerDropLip(island.position)) {
      final members = List<WorkspaceCardItem>.of(island.members);
      final dropPos = island.position;
      _activeJetTargets.remove(island.id);
      islands.remove(island);
      _emitWave(dropPos, warmAccent, startRadius: 18.0, maxRadius: 56.0);
      if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
      _bumpMembership();
      notifyListeners();
      onDropCardToComposer!(members);
      return;
    }

    final edgeExitTarget = engine.resolveEdgeRecallOnRelease(
      island: island,
      releaseVelocity: releaseVelocity,
      stageSize: stageSize,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
    );
    if (edgeExitTarget != null) {
      recallIsland(island, target: edgeExitTarget);
      return;
    }

    island.velocity = Offset(
      releaseVelocity.dx.clamp(-2200.0, 2200.0),
      releaseVelocity.dy.clamp(-2200.0, 2200.0),
    );
    notifyListeners();
  }

  void swallowIntoSingularity(SkyIslandBody island) {
    if (island.isAbsorbing) return;
    if (island.isExpanded) engine.collapseAllExpanded(animateRestore: true);
    _activeJetTargets.remove(island.id);
    island
      ..isDragging = false
      ..isAbsorbing = true
      ..absorbingIntoHorizon = true
      ..isExpanded = false
      ..smoothTarget = null
      ..fusionPreheat = 0.0
      ..onAbsorbComplete = () {
        singularity.store.collectMembers(island.members);
        singularity
          ..holdFieldSec = 0.42
          ..massPulseVelocity += 4.6;
        _emitGiantHorizonWave(warmAccent);
        if (hapticsEnabled) unawaited(HapticFeedback.heavyImpact());
        _bumpMembership();
        _ensureTickerRunning();
      };
    if (hapticsEnabled) unawaited(HapticFeedback.lightImpact());
    _ensureTickerRunning();
    notifyListeners();
  }

  void whiteHoleJetPopLatest() {
    final latest = singularity.store.popLatest();
    if (latest == null) return;
    if (singularity.store.isEmpty) {
      singularity.deckOpen = false;
    }
    _spawnWhiteHoleJetBody(latest.members);
  }

  void launchViaWhiteHoleJet(
    SingularityCollectedEntry entry, {
    required bool closeDeck,
  }) {
    final removed = singularity.store.removeEntryById(entry.id);
    if (removed == null) return;
    if (closeDeck || singularity.store.isEmpty) {
      singularity.deckOpen = false;
    }
    _spawnWhiteHoleJetBody(removed.members);
  }

  void launchSingleMemberFromCollectedGroup(
    SingularityCollectedEntry group,
    WorkspaceCardItem member,
  ) {
    final popped = singularity.store.popMemberFromGroup(group.id, member.id);
    if (popped == null) return;
    singularity.deckOpen = false;
    _spawnWhiteHoleJetBody(<WorkspaceCardItem>[popped]);
  }

  void _spawnWhiteHoleJetBody(List<WorkspaceCardItem> members) {
    if (members.isEmpty) return;
    final stage = stageSize.isEmpty ? const Size(390, 844) : stageSize;
    _activeJetTargets.removeWhere((id, _) {
      final body = _findIsland(id);
      return body == null || body.isAbsorbing || body.gravityImmunitySec <= 0.0;
    });
    final occupied = <Offset>[
      for (final body in islands)
        if (!body.isAbsorbing) _activeJetTargets[body.id] ?? body.position,
    ];
    final launch = SkyIslandsPhysicsEngine.computeWhiteHoleJetLaunch(
      stageSize: stage,
      safePadding: safePadding,
      bottomDockHeight: bottomDockHeight,
      keyboardOpen: keyboardOpen,
      burstIndex: _whiteHoleBurstCounter++,
      occupiedPositions: occupied,
    );

    final id = members.first.id;
    _activeJetTargets[id] = launch.target;
    islands.add(
      SkyIslandBody(
        id: id,
        card: members.first,
        members: members,
        position: launch.origin,
        velocity: launch.velocity,
        zOrder: ++_zCounter,
        compactWidth: SkyIslandBody.compactWidthForViewport(stage.width),
      )
        ..scale = 0.34
        ..scaleVelocity = 5.8
        ..tidalAngle = launch.angleRad
        ..tidalStrength = 0.58
        ..gravityImmunitySec = 0.82
        ..collisionCooldownSec = 0.90,
    );

    singularity.holdFieldSec = 0.38;
    singularity.massPulseVelocity -= 3.2;
    _emitGiantHorizonWave(focusAccent);
    if (hapticsEnabled) unawaited(HapticFeedback.mediumImpact());
    _bumpMembership();
    _ensureTickerRunning();
    notifyListeners();
  }

  /// Launches up to [remainingEjectSlots] entries from the Singularity Deck
  /// as a choreographed 75ms White-Hole Jet salvo filling the upper half
  /// (~50–55%) of the usable physics stage, leaving excess items safely in
  /// the Black Hole (`◉ N`).
  void ejectAllFromSingularity() {
    final budget = nextSalvoEjectCount;
    if (budget <= 0 || singularity.store.isEmpty) return;
    _salvoTimer?.cancel();
    _salvoTimer = null;
    singularity.deckOpen = false;
    var remainingToLaunch = budget;
    whiteHoleJetPopLatest();
    remainingToLaunch--;
    if (remainingToLaunch <= 0 || singularity.store.isEmpty) return;
    _salvoTimer = Timer.periodic(const Duration(milliseconds: 75), (timer) {
      if (_disposed ||
          remainingToLaunch <= 0 ||
          singularity.store.isEmpty) {
        timer.cancel();
        if (identical(_salvoTimer, timer)) _salvoTimer = null;
        return;
      }
      whiteHoleJetPopLatest();
      remainingToLaunch--;
      if (_disposed ||
          remainingToLaunch <= 0 ||
          singularity.store.isEmpty) {
        timer.cancel();
        if (identical(_salvoTimer, timer)) _salvoTimer = null;
      }
    });
  }

  void clearSingularity() {
    _salvoTimer?.cancel();
    _salvoTimer = null;
    singularity
      ..deckOpen = false
      ..holdFieldSec = 0.36
      ..massPulseVelocity -= 3.4;
    singularity.store.clear();
    _emitGiantHorizonWave(warmAccent);
    _ensureTickerRunning();
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    final open = singularity.deckOpen;
    if (_deckOpenNotifier.value != open) {
      _deckOpenNotifier.value = open;
    }
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _salvoTimer?.cancel();
    _salvoTimer = null;
    singularity.store.removeListener(_onStoreChanged);
    _flushPendingHorizonSwallows(deferNotify: true);
    _activePointerGlobalPos.clear();
    _pointerTrackers.clear();
    _ticker.dispose();
    _membershipVersion.dispose();
    _scrollLocked.dispose();
    _composerDropArmed.dispose();
    _deckOpenNotifier.dispose();
    super.dispose();
  }
}
