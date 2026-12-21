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
  /// locks only while a local turn, queue, or terminal command is active.
  l1TaskGuard(
    id: 'l1',
    shortLabel: 'L1',
    title: 'Task Guard',
    subtitle: 'Auto FGS + WakeLock during active runs (Recommended)',
  ),

  /// L2: Keeps FGS alive continuously (`oom_score_adj=200`) to prevent `lmkd`
  /// kills, acquiring WakeLock only while a turn is actively running.
  l2StandbyNode(
    id: 'l2',
    shortLabel: 'L2',
    title: 'Standby Node',
    subtitle: 'Persistent FGS (OOM 200) · WakeLock on demand',
  ),

  /// L3: Continuous FGS + partial CPU WakeLock + Wi-Fi Lock even when screen
  /// is locked, for uninterrupted workstation workloads.
  l3Workstation(
    id: 'l3',
    shortLabel: 'L3',
    title: 'Workstation',
    subtitle: 'Always-on FGS + WakeLock + Wi-Fi Lock',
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
    this.activeReason = '',
  });

  final bool isIgnoringBatteryOptimizations;
  final bool serviceRunning;
  final bool wakeLockHeld;
  final bool wifiLockHeld;
  final String activeReason;

  PdaKeepAliveStatus copyWith({
    bool? isIgnoringBatteryOptimizations,
    bool? serviceRunning,
    bool? wakeLockHeld,
    bool? wifiLockHeld,
    String? activeReason,
  }) => PdaKeepAliveStatus(
    isIgnoringBatteryOptimizations:
        isIgnoringBatteryOptimizations ?? this.isIgnoringBatteryOptimizations,
    serviceRunning: serviceRunning ?? this.serviceRunning,
    wakeLockHeld: wakeLockHeld ?? this.wakeLockHeld,
    wifiLockHeld: wifiLockHeld ?? this.wifiLockHeld,
    activeReason: activeReason ?? this.activeReason,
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
/// Android battery optimization exemptions.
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
}

final class MethodChannelKeepAliveBridge implements KeepAlivePlatformBridge {
  const MethodChannelKeepAliveBridge();

  static const MethodChannel _channel = MethodChannel(
    'dev.polyglot.polyglot_mobile/browser',
  );

  @override
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return;
    await _channel.invokeMethod<bool>('startKeepAlive', <String, Object>{
      'reason': reason,
      'wakeLock': wakeLock,
      'wifiLock': wifiLock,
      'sticky': sticky,
    });
  }

  @override
  Future<void> stopKeepAlive() async {
    if (kIsWeb || !Platform.isAndroid) return;
    await _channel.invokeMethod<bool>('stopKeepAlive');
  }

  @override
  Future<PdaKeepAliveStatus> getStatus() async {
    if (kIsWeb || !Platform.isAndroid) {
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
      );
    } catch (_) {
      return const PdaKeepAliveStatus();
    }
  }

  @override
  Future<void> requestIgnoreBatteryOptimizations() async {
    if (kIsWeb || !Platform.isAndroid) return;
    await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
  }
}

/// Event-driven coordinator mapping `(sleepTier, activeLocalWork)` onto Android
/// foreground-service, CPU WakeLock, and Wi-Fi Lock state.
///
/// Zero background polling: only uses a single cancellable one-shot grace
/// timer when transitioning from busy -> idle in L1/L2 tiers.
final class PdaKeepAliveCoordinator extends ChangeNotifier {
  PdaKeepAliveCoordinator({
    KeepAlivePlatformBridge? bridge,
    this.idleGraceDuration = kKeepAliveIdleGraceDuration,
  }) : _bridge = bridge ?? const MethodChannelKeepAliveBridge();

  final KeepAlivePlatformBridge _bridge;
  final Duration idleGraceDuration;

  PdaSleepTier _tier = PdaSleepTier.l1TaskGuard;
  bool _hasActiveWork = false;
  String _activeWorkLabel = '';
  bool _inGraceWindow = false;
  Timer? _graceTimer;
  KeepAliveDesiredState? _lastApplied;
  PdaKeepAliveStatus _status = const PdaKeepAliveStatus();
  bool _disposed = false;

  PdaSleepTier get tier => _tier;
  bool get hasActiveWork => _hasActiveWork;
  PdaKeepAliveStatus get status => _status;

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
    if (_tier == nextTier && _lastApplied != null) return;
    _tier = nextTier;
    if (nextTier == PdaSleepTier.l0PowerSaver ||
        nextTier == PdaSleepTier.l3Workstation) {
      _cancelGraceTimer();
      _inGraceWindow = false;
    }
    PdaDiagnosticsLog.instance.info(
      'local',
      'Sleep tier set to ${nextTier.shortLabel} (${nextTier.title})',
    );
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
      if (!wasBusy || prevLabel != _activeWorkLabel) {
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

    if (wasBusy || _lastApplied == null) {
      unawaited(_reconcile());
    }
  }

  Future<void> refreshPlatformStatus() async {
    if (_disposed) return;
    final native = await _bridge.getStatus();
    if (_disposed) return;
    _status = native.copyWith(activeReason: _lastApplied?.reason ?? '');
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

  Future<void> _reconcile() async {
    if (_disposed) return;
    final effectiveBusy = _hasActiveWork || _inGraceWindow;
    final desired = computeDesired(
      tier: _tier,
      effectiveBusy: effectiveBusy,
      activeWorkLabel: effectiveBusy ? _activeWorkLabel : '',
    );
    if (desired == _lastApplied) return;
    _lastApplied = desired;

    try {
      if (desired.runService) {
        await _bridge.startKeepAlive(
          reason: desired.reason,
          wakeLock: desired.wakeLock,
          wifiLock: desired.wifiLock,
          sticky: desired.sticky,
        );
      } else {
        await _bridge.stopKeepAlive();
      }
      _status = _status.copyWith(
        serviceRunning: desired.runService,
        wakeLockHeld: desired.wakeLock,
        wifiLockHeld: desired.wifiLock,
        activeReason: desired.reason,
      );
      _notify();
    } catch (err) {
      PdaDiagnosticsLog.instance.warn(
        'local',
        'Keep-alive reconcile failed: $err',
      );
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
    _cancelGraceTimer();
    super.dispose();
  }
}
