import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';

/// Shared boundary fake for [KeepAlivePlatformBridge].
///
/// Supports immediate mode (default) as well as gated async completion
/// (`holdPendingCalls: true`) and injected failures (`remainingFailures`) for
/// serialization/retry verification.
final class FakeKeepAliveBridge implements KeepAlivePlatformBridge {
  FakeKeepAliveBridge({
    this.nativeStatus = const PdaKeepAliveStatus(
      isIgnoringBatteryOptimizations: false,
    ),
    this.holdPendingCalls = false,
  });

  final List<String> calls = <String>[];
  final List<String> startReasons = <String>[];
  final List<Completer<void>> pendingCalls = <Completer<void>>[];

  PdaKeepAliveStatus nativeStatus;
  bool holdPendingCalls;
  int remainingFailures = 0;
  int inFlight = 0;
  int maxConcurrentInFlight = 0;
  int startCount = 0;
  int stopCount = 0;
  int get startCalls => startCount;
  int get stopCalls => stopCount;
  int batteryRequestCount = 0;
  int appDetailsRequestCount = 0;
  int devOptionsRequestCount = 0;
  int getStatusCount = 0;

  void Function(int? fgsType)? _timeoutHandler;
  void Function(String fgsType)? _fgsTypeHandler;

  void emitNativeTimeout({int? fgsType}) {
    _timeoutHandler?.call(fgsType);
  }

  void emitNativeFgsTypeChanged(String fgsType) {
    _fgsTypeHandler?.call(fgsType);
  }

  void completeNext() {
    expect(
      pendingCalls,
      isNotEmpty,
      reason: 'No in-flight keep-alive bridge call to release',
    );
    pendingCalls.removeAt(0).complete();
  }

  Future<void> _execute(String label) async {
    inFlight++;
    if (inFlight > maxConcurrentInFlight) {
      maxConcurrentInFlight = inFlight;
    }
    calls.add(label);
    try {
      if (holdPendingCalls) {
        final gate = Completer<void>();
        pendingCalls.add(gate);
        await gate.future;
      }
      if (remainingFailures > 0) {
        remainingFailures--;
        throw StateError('Simulated keep-alive platform error');
      }
    } finally {
      inFlight--;
    }
  }

  @override
  Future<PdaKeepAliveStatus> getStatus() async {
    getStatusCount++;
    return nativeStatus;
  }

  @override
  Future<void> requestIgnoreBatteryOptimizations() async {
    batteryRequestCount++;
    calls.add('requestIgnoreBatteryOptimizations');
  }

  @override
  Future<void> openAppDetailsSettings() async {
    appDetailsRequestCount++;
    calls.add('openAppDetailsSettings');
  }

  @override
  Future<void> openDeveloperOptionsSettings() async {
    devOptionsRequestCount++;
    calls.add('openDeveloperOptionsSettings');
  }

  @override
  void setNativeEventHandlers({
    void Function(int? fgsType)? onTimeout,
    void Function(String fgsType)? onFgsTypeChanged,
  }) {
    _timeoutHandler = onTimeout;
    _fgsTypeHandler = onFgsTypeChanged;
  }

  @override
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  }) {
    startCount++;
    startReasons.add(reason);
    return _execute(
      'start(wake=$wakeLock,wifi=$wifiLock,sticky=$sticky,reason=$reason)',
    );
  }

  @override
  Future<void> stopKeepAlive() {
    stopCount++;
    return _execute('stop');
  }
}
