import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'pda_diagnostics_log.dart';

/// Grace cooldown before releasing foreground service / wake locks after the
/// last active local turn completes in L1/L2 tiers, preventing rapid FGS flap
/// between back-to-back turns or queued prompts.
const Duration kKeepAliveIdleGraceDuration = Duration(seconds: 25);

/// Android background keep-alive & OOM protection tiers.
///
/// Origin: Android OOM (`oom_score_adj`) + Doze (`WakeLock` / `WifiLock`)
/// resilience design for Polyglot PDA on-device agents and Linux containers.
enum PdaSleepTier {
  /// L0: No foreground service; OS may sleep or reap in background.
  l0PowerSaver(
    id: 'l0',
    shortLabel: 'L0',
    title: 'Power Saver',
    subtitle: 'No FGS · Android sleeps freely in background',
  ),

  /// L1 (default): Auto-elevates to FGS (`oom_score_adj=200`) + CPU/Wi-Fi wake
  /// locks while a local turn, queue, tracked background task, or terminal
  /// command is active.
  l1TaskGuard(
    id: 'l1',
    shortLabel: 'L1',
    title: 'Task Guard',
    subtitle: 'Auto FGS + WakeLock for active runs, queues & tracked bg tasks',
  ),

  /// L2: Keeps FGS alive continuously (`oom_score_adj=200`) to prevent `lmkd`
  /// kills during standby hosting or long scheduled timers, acquiring WakeLock
  /// while work is actively running.
  l2StandbyNode(
    id: 'l2',
    shortLabel: 'L2',
    title: 'Standby Node',
    subtitle: 'Persistent FGS (OOM 200) · Ideal for standby & scheduled timers',
  ),

  /// L3: Continuous FGS + partial CPU WakeLock + Wi-Fi Lock even when screen
  /// is locked, for uninterrupted workstation workloads & unattended jobs.
  l3Workstation(
    id: 'l3',
    shortLabel: 'L3',
    title: 'Workstation',
    subtitle: 'Always-on FGS + WakeLock + Wi-Fi · Long unattended jobs',
  );

  const PdaSleepTier({
    required this.id,
    required this.shortLabel,
    required this.title,
    required this.subtitle,
  });

  final String id;
  final String shortLabel;
  final String title;
  final String subtitle;

  static PdaSleepTier fromId(String? raw) => switch (raw?.trim().toLowerCase()) {
    'l0' => PdaSleepTier.l0PowerSaver,
    'l2' => PdaSleepTier.l2StandbyNode,
    'l3' => PdaSleepTier.l3Workstation,
    _ => PdaSleepTier.l1TaskGuard,
  };
}

/// Snapshot of Android foreground-service & battery optimization state.
@immutable
final class PdaKeepAliveStatus {
  const PdaKeepAliveStatus({
    this.isIgnoringBatteryOptimizations = true,
    this.serviceRunning = false,
    this.wakeLockHeld = false,
    this.wifiLockHeld = false,
    this.timedOut = false,
    this.activeReason = '',
    this.activeFgsType = '',
    this.sdkInt = 0,
  });

  final bool isIgnoringBatteryOptimizations;
  final bool serviceRunning;
  final bool wakeLockHeld;
  final bool wifiLockHeld;
  final bool timedOut;
  final String activeReason;
  final String activeFgsType;
  final int sdkInt;

  PdaKeepAliveStatus copyWith({
    bool? isIgnoringBatteryOptimizations,
    bool? serviceRunning,
    bool? wakeLockHeld,
    bool? wifiLockHeld,
    bool? timedOut,
    String? activeReason,
    String? activeFgsType,
    int? sdkInt,
  }) => PdaKeepAliveStatus(
    isIgnoringBatteryOptimizations:
        isIgnoringBatteryOptimizations ?? this.isIgnoringBatteryOptimizations,
    serviceRunning: serviceRunning ?? this.serviceRunning,
    wakeLockHeld: wakeLockHeld ?? this.wakeLockHeld,
    wifiLockHeld: wifiLockHeld ?? this.wifiLockHeld,
    timedOut: timedOut ?? this.timedOut,
    activeReason: activeReason ?? this.activeReason,
    activeFgsType: activeFgsType ?? this.activeFgsType,
    sdkInt: sdkInt ?? this.sdkInt,
  );
}

/// Desired native Android keep-alive configuration computed from [PdaSleepTier]
/// and live local workload state.
@immutable
final class KeepAliveDesiredState {
  const KeepAliveDesiredState({
    required this.runService,
    required this.wakeLock,
    required this.wifiLock,
    required this.sticky,
    required this.reason,
  });

  final bool runService;
  final bool wakeLock;
  final bool wifiLock;
  final bool sticky;
  final String reason;

  @override
  bool operator ==(Object other) =>
      other is KeepAliveDesiredState &&
      other.runService == runService &&
      other.wakeLock == wakeLock &&
      other.wifiLock == wifiLock &&
      other.sticky == sticky &&
      other.reason == reason;

  @override
  int get hashCode =>
      Object.hash(runService, wakeLock, wifiLock, sticky, reason);
}

/// Platform bridge for starting/stopping `LocalKeepAliveService` and querying
/// Android battery optimization / OEM background exemptions.
abstract interface class KeepAlivePlatformBridge {
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  });

  Future<void> stopKeepAlive();

  Future<PdaKeepAliveStatus> getStatus();

  Future<void> requestIgnoreBatteryOptimizations();

  Future<void> openAppDetailsSettings();

  Future<void> openDeveloperOptionsSettings();

  void setNativeEventHandlers({
    void Function(int? fgsType)? onTimeout,
    void Function(String fgsType)? onFgsTypeChanged,
  });
}

final class MethodChannelKeepAliveBridge implements KeepAlivePlatformBridge {
  MethodChannelKeepAliveBridge({
    MethodChannel? channel,
    @visibleForTesting this.forcePlatformEnabled = false,
  }) : _channel = channel ?? _defaultChannel;

  static const String channelName = 'dev.polyglot.polyglot_mobile/keep_alive';

  static const MethodChannel _defaultChannel = MethodChannel(channelName);

  // Per-channel ownership guard so overlapping coordinator lifecycles never
  // let an older disposed coordinator clear a newer coordinator's callbacks.
  static final Map<
    String,
    ({
      Object owner,
      void Function(int? fgsType)? onTimeout,
      void Function(String fgsType)? onFgsTypeChanged,
    })
  >
  _activeHandlers =
      <
        String,
        ({
          Object owner,
          void Function(int? fgsType)? onTimeout,
          void Function(String fgsType)? onFgsTypeChanged,
        })
      >{};

  final MethodChannel _channel;
  @visibleForTesting
  final bool forcePlatformEnabled;
  final Object _ownerToken = Object();

  bool get _isAndroidSupported =>
      forcePlatformEnabled || (!kIsWeb && Platform.isAndroid);

  @override
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  }) async {
    if (!_isAndroidSupported) return;
    await _channel.invokeMethod<bool>('startKeepAlive', <String, Object>{
      'reason': reason,
      'wakeLock': wakeLock,
      'wifiLock': wifiLock,
      'sticky': sticky,
    });
  }

  @override
  Future<void> stopKeepAlive() async {
    if (!_isAndroidSupported) return;
    await _channel.invokeMethod<bool>('stopKeepAlive');
  }

  @override
  Future<PdaKeepAliveStatus> getStatus() async {
    if (!_isAndroidSupported) {
      return const PdaKeepAliveStatus();
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getKeepAliveStatus',
      );
      if (raw == null) return const PdaKeepAliveStatus();
      return PdaKeepAliveStatus(
        isIgnoringBatteryOptimizations:
            raw['isIgnoringBatteryOptimizations'] != false,
        serviceRunning: raw['serviceRunning'] == true,
        wakeLockHeld: raw['wakeLockHeld'] == true,
        wifiLockHeld: raw['wifiLockHeld'] == true,
        timedOut: raw['timedOut'] == true,
        activeFgsType: (raw['fgsType'] as String?)?.trim() ?? '',
        sdkInt: raw['sdkInt'] is num ? (raw['sdkInt']! as num).toInt() : 0,
      );
    } catch (_) {
      return const PdaKeepAliveStatus();
    }
  }

  @override
  Future<void> requestIgnoreBatteryOptimizations() async {
    if (!_isAndroidSupported) return;
    await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
  }

  @override
  Future<void> openAppDetailsSettings() async {
    if (!_isAndroidSupported) return;
    await _channel.invokeMethod<bool>('openAppDetailsSettings');
  }

  @override
  Future<void> openDeveloperOptionsSettings() async {
    if (!_isAndroidSupported) return;
    await _channel.invokeMethod<bool>('openDeveloperOptionsSettings');
  }

  @override
  void setNativeEventHandlers({
    void Function(int? fgsType)? onTimeout,
    void Function(String fgsType)? onFgsTypeChanged,
  }) {
    if (!_isAndroidSupported) return;
    final key = _channel.name;
    try {
      if (onTimeout == null && onFgsTypeChanged == null) {
        final current = _activeHandlers[key];
        if (current != null && identical(current.owner, _ownerToken)) {
          _activeHandlers.remove(key);
          _channel.setMethodCallHandler(null);
        }
        return;
      }
      _activeHandlers[key] = (
        owner: _ownerToken,
        onTimeout: onTimeout,
        onFgsTypeChanged: onFgsTypeChanged,
      );
      _channel.setMethodCallHandler((call) async {
        final active = _activeHandlers[key];
        if (call.method == 'onKeepAliveTimeout') {
          if (active?.onTimeout == null) return null;
          final rawArgs = call.arguments;
          final rawType = rawArgs is Map ? rawArgs['fgsType'] : null;
          final fgsType = rawType is num ? rawType.toInt() : null;
          active!.onTimeout!(fgsType);
          return null;
        }
        if (call.method == 'onKeepAliveFgsTypeChanged') {
          if (active?.onFgsTypeChanged == null) return null;
          final rawArgs = call.arguments;
          final rawType = rawArgs is Map ? rawArgs['fgsType'] : null;
          final fgsType = rawType is String ? rawType.trim() : '';
          active!.onFgsTypeChanged!(fgsType);
          return null;
        }
        throw MissingPluginException(
          'Unhandled method ${call.method} on channel $key',
        );
      });
    } catch (_) {
      // Ignore when Flutter bindings are not initialized in pure-Dart tests.
    }
  }
}

/// Event-driven coordinator mapping `(sleepTier, activeLocalWork)` onto Android
/// foreground-service, CPU WakeLock, and Wi-Fi Lock state.
///
/// Zero background polling: only uses a single cancellable one-shot grace
/// timer when transitioning from busy -> idle in L1/L2 tiers.
/// Platform reconciliations are strictly serialized via a single-flight dirty
/// loop so rapid state transitions coalesce without overlapping channel calls,
/// and failed bridge invocations never poison `_lastApplied`.
final class PdaKeepAliveCoordinator extends ChangeNotifier {
  PdaKeepAliveCoordinator({
    KeepAlivePlatformBridge? bridge,
    this.idleGraceDuration = kKeepAliveIdleGraceDuration,
    DateTime Function()? clock,
  }) : _bridge = bridge ?? MethodChannelKeepAliveBridge(),
       _clock = clock ?? DateTime.now {
    _bridge.setNativeEventHandlers(
      onTimeout: (fgsType) => handleNativeTimeout(fgsType: fgsType),
      onFgsTypeChanged: handleNativeFgsTypeChanged,
    );
  }

  /// Grace window after issuing an async Android `startForegroundService()`
  /// during which a concurrent `getKeepAliveStatus()` returning
  /// `serviceRunning: false` does not clobber optimistic state before
  /// `LocalKeepAliveService.onStartCommand()` runs and pushes its FGS type.
  static const Duration kNativeStartConfirmWindow = Duration(seconds: 3);

  final KeepAlivePlatformBridge _bridge;
  final Duration idleGraceDuration;
  final DateTime Function() _clock;

  PdaSleepTier _tier = PdaSleepTier.l1TaskGuard;
  bool _hasActiveWork = false;
  String _activeWorkLabel = '';
  bool _inGraceWindow = false;
  Timer? _graceTimer;
  KeepAliveDesiredState? _lastApplied;
  bool _reconcileInFlight = false;
  bool _reconcileDirty = false;
  bool _startingService = false;
  bool _earlyStartFailed = false;
  bool _awaitingNativeStartConfirm = false;
  DateTime? _lastStartIssuedAt;
  String _earlyStartFgsType = '';
  Completer<void>? _reconcileIdleCompleter;
  PdaKeepAliveStatus _status = const PdaKeepAliveStatus();
  bool _disposed = false;

  PdaSleepTier get tier => _tier;
  bool get hasActiveWork => _hasActiveWork;
  PdaKeepAliveStatus get status => _status;

  /// Resolves once any currently active reconciliation pass finishes.
  @visibleForTesting
  Future<void> get reconcileIdle =>
      _reconcileIdleCompleter?.future ?? Future<void>.value();

  /// Computes the target native lock/FGS state for the given inputs.
  static KeepAliveDesiredState computeDesired({
    required PdaSleepTier tier,
    required bool effectiveBusy,
    required String activeWorkLabel,
  }) {
    final busyReason = activeWorkLabel.trim().isNotEmpty
        ? activeWorkLabel.trim()
        : 'Local agent running';
    return switch (tier) {
      PdaSleepTier.l0PowerSaver => const KeepAliveDesiredState(
        runService: false,
        wakeLock: false,
        wifiLock: false,
        sticky: false,
        reason: '',
      ),
      PdaSleepTier.l1TaskGuard =>
        effectiveBusy
            ? KeepAliveDesiredState(
                runService: true,
                wakeLock: true,
                wifiLock: true,
                sticky: false,
                reason: '$busyReason · L1 Task Guard',
              )
            : const KeepAliveDesiredState(
                runService: false,
                wakeLock: false,
                wifiLock: false,
                sticky: false,
                reason: '',
              ),
      PdaSleepTier.l2StandbyNode =>
        effectiveBusy
            ? KeepAliveDesiredState(
                runService: true,
                wakeLock: true,
                wifiLock: true,
                sticky: true,
                reason: '$busyReason · L2 Standby',
              )
            : const KeepAliveDesiredState(
                runService: true,
                wakeLock: false,
                wifiLock: false,
                sticky: true,
                reason: 'Standby Node active (OOM 200) · L2',
              ),
      PdaSleepTier.l3Workstation => KeepAliveDesiredState(
        runService: true,
        wakeLock: true,
        wifiLock: true,
        sticky: true,
        reason: effectiveBusy
            ? '$busyReason · L3 Workstation'
            : 'Workstation awake (CPU + Wi-Fi) · L3',
      ),
    };
  }

  void setTier(PdaSleepTier nextTier) {
    if (_disposed) return;
    final changed = _tier != nextTier;
    _tier = nextTier;
    if (nextTier == PdaSleepTier.l0PowerSaver ||
        nextTier == PdaSleepTier.l3Workstation) {
      _cancelGraceTimer();
      _inGraceWindow = false;
    }
    if (changed || _lastApplied == null) {
      PdaDiagnosticsLog.instance.info(
        'local',
        'Sleep tier set to ${nextTier.shortLabel} (${nextTier.title})',
      );
    }
    unawaited(_reconcile());
  }

  /// Updates the active local workload summary (active local turns, queued
  /// prompts, auth flows, or running terminal commands).
  void updateWorkload({
    required bool hasActiveWork,
    String activeWorkLabel = '',
  }) {
    if (_disposed) return;
    final wasBusy = _hasActiveWork;
    final prevLabel = _activeWorkLabel;
    _hasActiveWork = hasActiveWork;
    _activeWorkLabel = activeWorkLabel.trim();

    if (hasActiveWork) {
      _cancelGraceTimer();
      _inGraceWindow = false;
      final desired = _computeCurrentDesired();
      if (!wasBusy ||
          prevLabel != _activeWorkLabel ||
          _lastApplied != desired) {
        unawaited(_reconcile());
      }
      return;
    }

    if (wasBusy &&
        (_tier == PdaSleepTier.l1TaskGuard ||
            _tier == PdaSleepTier.l2StandbyNode) &&
        idleGraceDuration > Duration.zero) {
      _inGraceWindow = true;
      _cancelGraceTimer();
      _graceTimer = Timer(idleGraceDuration, () {
        if (_disposed) return;
        _inGraceWindow = false;
        unawaited(_reconcile());
      });
      return;
    }

    if (wasBusy || _lastApplied != _computeCurrentDesired()) {
      unawaited(_reconcile());
    }
  }

  /// Re-evaluates and reconciles the current desired native keep-alive state.
  /// Safe to call after a transient platform error or FGS timeout.
  Future<void> reconcile() => _reconcile();

  Future<void> refreshPlatformStatus() async {
    if (_disposed) return;
    await reconcileIdle;
    if (_disposed) return;
    final native = await _bridge.getStatus();
    if (_disposed) return;
    if (native.serviceRunning) {
      _awaitingNativeStartConfirm = false;
      _lastStartIssuedAt = null;
      _status = native.copyWith(
        activeReason: _lastApplied?.reason ?? _status.activeReason,
        activeFgsType: native.activeFgsType,
      );
      _notify();
      return;
    }

    final withinStartWindow =
        _awaitingNativeStartConfirm &&
        !native.timedOut &&
        (_lastApplied?.runService ?? false) &&
        _lastStartIssuedAt != null &&
        _clock().difference(_lastStartIssuedAt!) < kNativeStartConfirmWindow;
    if (withinStartWindow) {
      // `startForegroundService()` starts asynchronously via AMS Binder IPC;
      // preserve optimistic running state while refreshing battery/SDK fields
      // until `onStartCommand()` confirms via `onKeepAliveFgsTypeChanged`.
      _status = _status.copyWith(
        isIgnoringBatteryOptimizations: native.isIgnoringBatteryOptimizations,
        sdkInt: native.sdkInt,
        timedOut: native.timedOut,
      );
      _notify();
      return;
    }

    _awaitingNativeStartConfirm = false;
    _lastStartIssuedAt = null;
    if (_lastApplied?.runService ?? false) {
      // Android 15+ FGS onTimeout() or system stop cleared the native service;
      // drop cached applied state so the next reconcile re-applies cleanly.
      _lastApplied = null;
    }
    _status = native.copyWith(activeReason: '', activeFgsType: '');
    _notify();
  }

  /// Updates the active Android foreground-service type pushed asynchronously
  /// from `LocalKeepAliveService.onStartCommand()` once `startForeground` runs
  /// (or `""` if `startForegroundCompat` failed and stopped cleanly).
  void handleNativeFgsTypeChanged(String fgsType) {
    if (_disposed) return;
    final clean = fgsType.trim();
    if (_startingService) {
      _earlyStartFgsType = clean;
      if (clean.isNotEmpty) {
        _earlyStartFailed = false;
        _awaitingNativeStartConfirm = false;
        _lastStartIssuedAt = null;
      } else {
        _earlyStartFailed = true;
      }
      if (_status.activeFgsType != clean) {
        _status = _status.copyWith(activeFgsType: clean);
        _notify();
      }
      return;
    }
    if (clean.isEmpty) {
      final wasRunning =
          _status.serviceRunning ||
          _status.activeFgsType.isNotEmpty ||
          (_lastApplied?.runService ?? false) ||
          _awaitingNativeStartConfirm;
      _awaitingNativeStartConfirm = false;
      _lastStartIssuedAt = null;
      if (_lastApplied?.runService ?? false) {
        _lastApplied = null;
      }
      if (!wasRunning) return;
      _status = _status.copyWith(
        serviceRunning: false,
        wakeLockHeld: false,
        wifiLockHeld: false,
        activeReason: '',
        activeFgsType: '',
      );
      _notify();
      return;
    }
    final desired = _computeCurrentDesired();
    if (!_status.serviceRunning &&
        !(_lastApplied?.runService ?? false) &&
        !desired.runService) {
      return;
    }
    _awaitingNativeStartConfirm = false;
    _lastStartIssuedAt = null;
    final nextReason = _status.activeReason.isNotEmpty
        ? _status.activeReason
        : (_lastApplied?.reason.isNotEmpty == true
              ? _lastApplied!.reason
              : desired.reason);
    final nextRunning = true;
    if (_status.serviceRunning == nextRunning &&
        _status.activeFgsType == clean &&
        _status.activeReason == nextReason &&
        !_status.timedOut) {
      return;
    }
    _status = _status.copyWith(
      serviceRunning: nextRunning,
      wakeLockHeld: _lastApplied?.wakeLock ?? desired.wakeLock,
      wifiLockHeld: _lastApplied?.wifiLock ?? desired.wifiLock,
      timedOut: false,
      activeReason: nextReason,
      activeFgsType: clean,
    );
    _notify();
  }

  /// Handles an Android 14/15+ foreground-service `onTimeout` callback pushed
  /// from `LocalKeepAliveService` so Dart state stays in sync with the OS.
  void handleNativeTimeout({int? fgsType}) {
    if (_disposed) return;
    _cancelGraceTimer();
    _inGraceWindow = false;
    _lastApplied = null;
    _awaitingNativeStartConfirm = false;
    _lastStartIssuedAt = null;
    _earlyStartFgsType = '';
    _status = _status.copyWith(
      serviceRunning: false,
      wakeLockHeld: false,
      wifiLockHeld: false,
      timedOut: true,
      activeReason: '',
      activeFgsType: '',
    );
    PdaDiagnosticsLog.instance.warn(
      'local',
      'Native keep-alive service timed out (fgsType=${fgsType ?? 'unknown'}); locks released',
    );
    _notify();
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    if (_disposed) return;
    PdaDiagnosticsLog.instance.info(
      'local',
      'Opening Android battery optimization exemption settings',
    );
    await _bridge.requestIgnoreBatteryOptimizations();
  }

  Future<void> openAppDetailsSettings() async {
    if (_disposed) return;
    PdaDiagnosticsLog.instance.info(
      'local',
      'Opening Android App Info settings for background & auto-start setup',
    );
    await _bridge.openAppDetailsSettings();
  }

  Future<void> openDeveloperOptionsSettings() async {
    if (_disposed) return;
    PdaDiagnosticsLog.instance.info(
      'local',
      'Opening Android Developer Options for child process restriction setup',
    );
    await _bridge.openDeveloperOptionsSettings();
  }

  KeepAliveDesiredState _computeCurrentDesired() {
    final effectiveBusy = _hasActiveWork || _inGraceWindow;
    return computeDesired(
      tier: _tier,
      effectiveBusy: effectiveBusy,
      activeWorkLabel: effectiveBusy ? _activeWorkLabel : '',
    );
  }

  Future<void> _reconcile() async {
    if (_disposed) return;
    _reconcileDirty = true;
    if (_reconcileInFlight) {
      await (_reconcileIdleCompleter?.future ?? Future<void>.value());
      return;
    }

    _reconcileInFlight = true;
    final idleCompleter = Completer<void>();
    _reconcileIdleCompleter = idleCompleter;
    try {
      while (_reconcileDirty && !_disposed) {
        _reconcileDirty = false;
        final desired = _computeCurrentDesired();
        if (desired == _lastApplied) continue;

        try {
          final wasRunning = _status.serviceRunning;
          if (desired.runService) {
            _startingService = true;
            _earlyStartFailed = false;
            _earlyStartFgsType = '';
            try {
              await _bridge.startKeepAlive(
                reason: desired.reason,
                wakeLock: desired.wakeLock,
                wifiLock: desired.wifiLock,
                sticky: desired.sticky,
              );
            } finally {
              _startingService = false;
            }
          } else {
            _earlyStartFailed = false;
            _earlyStartFgsType = '';
            await _bridge.stopKeepAlive();
          }
          if (_disposed) break;
          if (desired.runService && _earlyStartFailed) {
            _earlyStartFailed = false;
            _earlyStartFgsType = '';
            _awaitingNativeStartConfirm = false;
            _lastStartIssuedAt = null;
            _lastApplied = null;
            _status = _status.copyWith(
              serviceRunning: false,
              wakeLockHeld: false,
              wifiLockHeld: false,
              activeReason: '',
              activeFgsType: '',
            );
            _notify();
            continue;
          }
          final nextFgsType = desired.runService
              ? (_earlyStartFgsType.isNotEmpty
                    ? _earlyStartFgsType
                    : (wasRunning ? _status.activeFgsType : ''))
              : '';
          if (desired.runService && !wasRunning && _earlyStartFgsType.isEmpty) {
            _awaitingNativeStartConfirm = true;
            _lastStartIssuedAt = _clock();
          } else if (!desired.runService || _earlyStartFgsType.isNotEmpty) {
            _awaitingNativeStartConfirm = false;
            _lastStartIssuedAt = null;
          }
          _earlyStartFailed = false;
          _earlyStartFgsType = '';
          _lastApplied = desired;
          _status = _status.copyWith(
            serviceRunning: desired.runService,
            wakeLockHeld: desired.wakeLock,
            wifiLockHeld: desired.wifiLock,
            timedOut: false,
            activeReason: desired.reason,
            activeFgsType: nextFgsType,
          );
          _notify();
        } catch (err) {
          // Intentionally keep `_lastApplied` unchanged so the next reconcile
          // retries cleanly instead of thinking the failed state was applied.
          PdaDiagnosticsLog.instance.warn(
            'local',
            'Keep-alive reconcile failed: $err',
          );
        }
      }
    } finally {
      _reconcileInFlight = false;
      if (identical(_reconcileIdleCompleter, idleCompleter)) {
        _reconcileIdleCompleter = null;
      }
      if (!idleCompleter.isCompleted) {
        idleCompleter.complete();
      }
    }
  }

  void _cancelGraceTimer() {
    _graceTimer?.cancel();
    _graceTimer = null;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reconcileDirty = false;
    _cancelGraceTimer();
    _bridge.setNativeEventHandlers();
    super.dispose();
  }
}
