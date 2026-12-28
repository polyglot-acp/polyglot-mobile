import 'dart:async';

import 'package:flutter/foundation.dart';

import 'pda_mascot_models.dart';

/// Immutable snapshot of chat-screen signals fed into [PdaMascotController].
/// Pure Dart with zero Flutter widget imports (ADR 0012).
@immutable
final class PdaMascotStageInput {
  const PdaMascotStageInput({
    required this.pack,
    required this.isRoomMode,
    required this.isThinking,
    required this.isRateLimited429,
    required this.isComposerFocused,
    required this.hasDraftText,
    required this.whisperPeekProgress,
    required this.overlaysBlocking,
    required this.animationsDisabled,
  });

  static const PdaMascotStageInput inactive = PdaMascotStageInput(
    pack: null,
    isRoomMode: true,
    isThinking: false,
    isRateLimited429: false,
    isComposerFocused: false,
    hasDraftText: false,
    whisperPeekProgress: 0.0,
    overlaysBlocking: false,
    animationsDisabled: false,
  );

  final PdaMascotPackConfig? pack;
  final bool isRoomMode;
  final bool isThinking;
  final bool isRateLimited429;
  final bool isComposerFocused;
  final bool hasDraftText;
  final double whisperPeekProgress;
  final bool overlaysBlocking;
  final bool animationsDisabled;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaMascotStageInput) return false;
    return pack == other.pack &&
        isRoomMode == other.isRoomMode &&
        isThinking == other.isThinking &&
        isRateLimited429 == other.isRateLimited429 &&
        isComposerFocused == other.isComposerFocused &&
        hasDraftText == other.hasDraftText &&
        whisperPeekProgress == other.whisperPeekProgress &&
        overlaysBlocking == other.overlaysBlocking &&
        animationsDisabled == other.animationsDisabled;
  }

  @override
  int get hashCode => Object.hash(
    pack,
    isRoomMode,
    isThinking,
    isRateLimited429,
    isComposerFocused,
    hasDraftText,
    whisperPeekProgress,
    overlaysBlocking,
    animationsDisabled,
  );
}

/// Resolved mascot presentation state emitted by [PdaMascotController].
@immutable
final class PdaMascotResolvedState {
  const PdaMascotResolvedState({
    required this.composerClip,
    required this.composerVisible,
    required this.clipAtRim,
    required this.overscrollPeekT,
    required this.curtainClip,
    required this.curtainTugActive,
    required this.curtainTugEpoch,
    required this.tapBounceEpoch,
    required this.pokeShakeEpoch,
    required this.baseSizeDp,
  });

  static const PdaMascotResolvedState hidden = PdaMascotResolvedState(
    composerClip: null,
    composerVisible: false,
    clipAtRim: true,
    overscrollPeekT: null,
    curtainClip: null,
    curtainTugActive: false,
    curtainTugEpoch: 0,
    tapBounceEpoch: 0,
    pokeShakeEpoch: 0,
    baseSizeDp: 92.0,
  );

  final PdaMascotClipSpec? composerClip;
  final bool composerVisible;

  /// When `true` (e.g., stealth peek or retracting behind the rim), the stage
  /// clips flush at the island's top rim; when `false`, paws/hems may drape
  /// downward by `composerClip.rimOverlapDp`.
  final bool clipAtRim;

  /// Normalized bottom-overscroll progress (`0.0..1.0`) when driven 1:1 by
  /// Room Mode whisper peek; `null` when driven by spring visibility instead.
  final double? overscrollPeekT;

  final PdaMascotClipSpec? curtainClip;
  final bool curtainTugActive;
  final int curtainTugEpoch;
  final int tapBounceEpoch;
  final int pokeShakeEpoch;
  final double baseSizeDp;

  /// Clamped rendered size in logical pixels for [clip].
  double resolvedSpriteSize(PdaMascotClipSpec clip) =>
      PdaMascotPackConfig.clampSpriteSize(baseSizeDp * clip.scale);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdaMascotResolvedState) return false;
    return composerClip == other.composerClip &&
        composerVisible == other.composerVisible &&
        clipAtRim == other.clipAtRim &&
        overscrollPeekT == other.overscrollPeekT &&
        curtainClip == other.curtainClip &&
        curtainTugActive == other.curtainTugActive &&
        curtainTugEpoch == other.curtainTugEpoch &&
        tapBounceEpoch == other.tapBounceEpoch &&
        pokeShakeEpoch == other.pokeShakeEpoch &&
        baseSizeDp == other.baseSizeDp;
  }

  @override
  int get hashCode => Object.hash(
    composerClip,
    composerVisible,
    clipAtRim,
    overscrollPeekT,
    curtainClip,
    curtainTugActive,
    curtainTugEpoch,
    tapBounceEpoch,
    pokeShakeEpoch,
    baseSizeDp,
  );
}

/// Pure-Dart priority state machine for the optional `room_pack.json` mascot
/// stage (`lib/state/`, zero Flutter UI imports per ADR 0012).
///
/// Priority order on the Composer Island anchor:
/// 1. `tailPoked429` (rapid tap burst or HTTP 429 rate-limit reaction)
/// 2. `stealthPeek` (1:1 finger-coupled bottom overscroll in Room Mode)
/// 3. `thinkingTea` (active assistant thinking / streaming)
/// 4. `watchTyping` (composer focused with active draft text)
/// 5. `stealthPeek` (composer focused before first character)
/// 6. `idleSit` (calm Room Mode idle resting on the island)
///
/// Automatically ducks away whenever high-priority overlays (Approval card,
/// Completion popover, Settings constellation, Fleet drawer, Voice recorder,
/// Arc dial drag) or `MediaQuery.disableAnimationsOf` are active.
final class PdaMascotController extends ChangeNotifier {
  PdaMascotController({
    DateTime Function()? clock,
    Timer Function(Duration, void Function())? timerFactory,
    this.pokeBurstWindow = const Duration(milliseconds: 1400),
    this.pokeBurstThreshold = 2,
    this.tailPokeCooldown = const Duration(milliseconds: 2800),
    this.curtainTugDuration = const Duration(milliseconds: 2600),
  }) : _clock = clock ?? DateTime.now,
       _timerFactory = timerFactory ?? Timer.new;

  final DateTime Function() _clock;
  final Timer Function(Duration, void Function()) _timerFactory;
  final Duration pokeBurstWindow;
  final int pokeBurstThreshold;
  final Duration tailPokeCooldown;
  final Duration curtainTugDuration;

  PdaMascotStageInput _input = PdaMascotStageInput.inactive;
  PdaMascotResolvedState _state = PdaMascotResolvedState.hidden;
  bool _disposed = false;

  int _tapCountInWindow = 0;
  DateTime? _lastTapAt;
  bool _tailPokedActive = false;
  Timer? _tailPokeTimer;

  static final RegExp _http429Re = RegExp(r'\b429\b');

  bool _curtainTugActive = false;
  int _curtainTugEpoch = 0;
  int _lastObservedUiModeEpoch = 0;
  Timer? _curtainTugTimer;

  int _tapBounceEpoch = 0;
  int _pokeShakeEpoch = 0;
  bool _wasRateLimited429 = false;

  PdaMascotResolvedState get state => _state;

  /// Updates the controller with the latest chat-screen signals.
  ///
  /// Only calls [notifyListeners] when [notify] is `true` and the resolved
  /// presentation state changed. Pass `notify: false` when syncing during a
  /// parent widget's `build()` pass so listeners are never notified mid-build.
  void syncInput(PdaMascotStageInput nextInput, {bool notify = true}) {
    if (_disposed) return;
    final rateLimitRisingEdge =
        nextInput.isRateLimited429 && !_wasRateLimited429;
    _wasRateLimited429 = nextInput.isRateLimited429;
    _input = nextInput;

    if (nextInput.pack == null ||
        !nextInput.pack!.isActive ||
        nextInput.animationsDisabled) {
      _clearTransientTimers();
    } else if (rateLimitRisingEdge && !nextInput.overlaysBlocking) {
      _activateTailPoke();
    }

    _recompute(notify: notify);
  }

  /// Registers a direct user tap on the composer mascot.
  ///
  /// Tap #1 triggers a light tactile squash-and-stretch bounce; reaching
  /// [pokeBurstThreshold] rapid taps within [pokeBurstWindow] escalates into
  /// the `tailPoked429` startled reaction with cooldown.
  void registerTap() {
    if (_disposed) return;
    final pack = _input.pack;
    if (pack == null || !pack.isActive || _input.animationsDisabled) return;
    if (_input.overlaysBlocking) return;

    final now = _clock();
    final last = _lastTapAt;
    if (last != null && now.difference(last) <= pokeBurstWindow) {
      _tapCountInWindow++;
    } else {
      _tapCountInWindow = 1;
    }
    _lastTapAt = now;
    _tapBounceEpoch++;

    if (_tapCountInWindow >= pokeBurstThreshold &&
        pack.clipFor(PdaMascotSlot.tailPoked429) != null) {
      _tapCountInWindow = 0;
      _activateTailPoke();
    }

    _recompute(notify: true);
  }

  /// Synchronizes the last observed `PdaController.uiModeTransitionEpoch`
  /// without firing a curtain-tug animation (e.g., on initial mount or when
  /// swapping to a different `PdaController` instance).
  void resetObservedUiModeEpoch(int currentEpoch) {
    _lastObservedUiModeEpoch = currentEpoch;
  }

  /// Observes `PdaController.uiModeTransitionEpoch` and triggers the top crown
  /// curtain-tug actor once per advancing epoch.
  void observeUiModeEpoch(int epoch) {
    if (_disposed || epoch <= _lastObservedUiModeEpoch) return;
    _lastObservedUiModeEpoch = epoch;

    final pack = _input.pack;
    if (pack == null || !pack.isActive || _input.animationsDisabled) return;
    if (pack.clipFor(PdaMascotSlot.curtainTug) == null) return;

    _curtainTugActive = true;
    _curtainTugEpoch++;
    _curtainTugTimer?.cancel();
    _curtainTugTimer = _timerFactory(curtainTugDuration, () {
      _curtainTugTimer = null;
      if (_disposed) return;
      _curtainTugActive = false;
      _recompute(notify: true);
    });
    _recompute(notify: true);
  }

  /// Detects HTTP 429 / rate-limit signals from a session status summary.
  static bool isRateLimitSummary(String? summary) {
    if (summary == null || summary.isEmpty) return false;
    final lower = summary.toLowerCase();
    return _http429Re.hasMatch(lower) ||
        lower.contains('rate limit') ||
        lower.contains('rate_limit') ||
        lower.contains('too many requests');
  }

  void _activateTailPoke() {
    final pack = _input.pack;
    if (pack == null || pack.clipFor(PdaMascotSlot.tailPoked429) == null) {
      return;
    }
    _tailPokedActive = true;
    _pokeShakeEpoch++;
    _tailPokeTimer?.cancel();
    _tailPokeTimer = _timerFactory(tailPokeCooldown, () {
      _tailPokeTimer = null;
      if (_disposed) return;
      _tailPokedActive = false;
      _recompute(notify: true);
    });
  }

  void _clearTransientTimers() {
    _tailPokeTimer?.cancel();
    _tailPokeTimer = null;
    _tailPokedActive = false;
    _tapCountInWindow = 0;
    _lastTapAt = null;

    _curtainTugTimer?.cancel();
    _curtainTugTimer = null;
    _curtainTugActive = false;
  }

  void _recompute({required bool notify}) {
    final next = _resolveState();
    if (next == _state) return;
    _state = next;
    if (notify && !_disposed) {
      notifyListeners();
    }
  }

  PdaMascotResolvedState _resolveState() {
    final pack = _input.pack;
    if (pack == null || !pack.isActive || _input.animationsDisabled) {
      return PdaMascotResolvedState.hidden;
    }

    final curtainClip = pack.clipFor(PdaMascotSlot.curtainTug);
    final showCurtain = _curtainTugActive && curtainClip != null;

    PdaMascotClipSpec? composerClip;
    var composerVisible = false;
    var clipAtRim = true;
    double? overscrollPeekT;

    // Single-character invariant: hide the composer anchor while the top crown
    // curtain-tug actor is on stage so two instances never appear at once.
    if (!_input.overlaysBlocking && !showCurtain) {
      final peekProgress = _input.whisperPeekProgress.clamp(0.0, 1.0);
      final isOverscrollPeeking = peekProgress > 0.02;

      if (_tailPokedActive &&
          pack.clipFor(PdaMascotSlot.tailPoked429) != null) {
        composerClip = pack.clipFor(PdaMascotSlot.tailPoked429);
        composerVisible = true;
        clipAtRim = false;
      } else if (isOverscrollPeeking &&
          pack.clipFor(PdaMascotSlot.stealthPeek) != null) {
        composerClip = pack.clipFor(PdaMascotSlot.stealthPeek);
        composerVisible = true;
        clipAtRim = true;
        overscrollPeekT = peekProgress;
      } else if (_input.isThinking &&
          pack.clipFor(PdaMascotSlot.thinkingTea) != null) {
        composerClip = pack.clipFor(PdaMascotSlot.thinkingTea);
        composerVisible = true;
        clipAtRim = false;
      } else if (_input.isComposerFocused &&
          _input.hasDraftText &&
          pack.clipFor(PdaMascotSlot.watchTyping) != null) {
        composerClip = pack.clipFor(PdaMascotSlot.watchTyping);
        composerVisible = true;
        clipAtRim = false;
      } else if (_input.isComposerFocused &&
          !_input.hasDraftText &&
          pack.clipFor(PdaMascotSlot.stealthPeek) != null) {
        composerClip = pack.clipFor(PdaMascotSlot.stealthPeek);
        composerVisible = true;
        clipAtRim = true;
      } else if (_input.isRoomMode &&
          !_input.isComposerFocused &&
          pack.clipFor(PdaMascotSlot.idleSit) != null) {
        composerClip = pack.clipFor(PdaMascotSlot.idleSit);
        composerVisible = true;
        clipAtRim = false;
      }
    }

    // Retain the last visible clip while hiding so the composer anchor can
    // spring smoothly back behind the rim without popping to blank mid-retract.
    final resolvedComposerClip =
        composerClip ??
        (_state.composerClip != null &&
                pack.clips.values.contains(_state.composerClip)
            ? _state.composerClip
            : null);

    return PdaMascotResolvedState(
      composerClip: resolvedComposerClip,
      composerVisible: composerVisible,
      clipAtRim: composerVisible ? clipAtRim : true,
      overscrollPeekT: overscrollPeekT,
      curtainClip: curtainClip,
      curtainTugActive: showCurtain,
      curtainTugEpoch: _curtainTugEpoch,
      tapBounceEpoch: _tapBounceEpoch,
      pokeShakeEpoch: _pokeShakeEpoch,
      baseSizeDp: pack.baseSizeDp,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _clearTransientTimers();
    super.dispose();
  }
}
