import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';

final class _FakeKeepAliveBridge implements KeepAlivePlatformBridge {
  final List<String> calls = <String>[];
  PdaKeepAliveStatus nativeStatus = const PdaKeepAliveStatus(
    isIgnoringBatteryOptimizations: false,
  );
  int batteryRequestCount = 0;

  @override
  Future<PdaKeepAliveStatus> getStatus() async => nativeStatus;

  @override
  Future<void> requestIgnoreBatteryOptimizations() async {
    batteryRequestCount++;
    calls.add('requestIgnoreBatteryOptimizations');
  }

  @override
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  }) async {
    calls.add(
      'start(wake=$wakeLock,wifi=$wifiLock,sticky=$sticky,reason=$reason)',
    );
  }

  @override
  Future<void> stopKeepAlive() async {
    calls.add('stop');
  }
}

void main() {
  group('PdaKeepAliveCoordinator.computeDesired', () {
    test('maps L0–L3 tiers accurately for busy and idle states', () {
      // L0 never starts FGS or acquires locks.
      final l0Busy = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l0PowerSaver,
        effectiveBusy: true,
        activeWorkLabel: 'Thinking…',
      );
      expect(l0Busy.runService, isFalse);
      expect(l0Busy.wakeLock, isFalse);
      expect(l0Busy.wifiLock, isFalse);

      // L1 acquires FGS + WakeLock + WifiLock only when busy.
      final l1Busy = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l1TaskGuard,
        effectiveBusy: true,
        activeWorkLabel: 'Working · bash',
      );
      expect(l1Busy.runService, isTrue);
      expect(l1Busy.wakeLock, isTrue);
      expect(l1Busy.wifiLock, isTrue);
      expect(l1Busy.sticky, isFalse);
      expect(l1Busy.reason, contains('Working · bash'));

      final l1Idle = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l1TaskGuard,
        effectiveBusy: false,
        activeWorkLabel: '',
      );
      expect(l1Idle.runService, isFalse);
      expect(l1Idle.wakeLock, isFalse);

      // L2 keeps sticky FGS in idle, adds WakeLock/WifiLock only when busy.
      final l2Idle = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l2StandbyNode,
        effectiveBusy: false,
        activeWorkLabel: '',
      );
      expect(l2Idle.runService, isTrue);
      expect(l2Idle.sticky, isTrue);
      expect(l2Idle.wakeLock, isFalse);
      expect(l2Idle.wifiLock, isFalse);

      final l2Busy = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l2StandbyNode,
        effectiveBusy: true,
        activeWorkLabel: 'Replying…',
      );
      expect(l2Busy.runService, isTrue);
      expect(l2Busy.sticky, isTrue);
      expect(l2Busy.wakeLock, isTrue);
      expect(l2Busy.wifiLock, isTrue);

      // L3 holds sticky FGS + WakeLock + WifiLock even when idle.
      final l3Idle = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l3Workstation,
        effectiveBusy: false,
        activeWorkLabel: '',
      );
      expect(l3Idle.runService, isTrue);
      expect(l3Idle.sticky, isTrue);
      expect(l3Idle.wakeLock, isTrue);
      expect(l3Idle.wifiLock, isTrue);
    });
  });

  group('PdaKeepAliveCoordinator lifecycle & grace window', () {
    testWidgets(
      'holds L1 lock through grace window then releases deterministically',
      (tester) async {
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: const Duration(seconds: 25),
        );

        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Thinking…',
        );
        await tester.pump();
        expect(bridge.calls, hasLength(1));
        expect(bridge.calls.last, startsWith('start(wake=true,wifi=true'));
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.wakeLockHeld, isTrue);

        // Transition busy -> idle enters 25s grace window; lock stays held.
        coord.updateWorkload(hasActiveWork: false);
        await tester.pump(const Duration(seconds: 20));
        expect(bridge.calls, hasLength(1));
        expect(coord.status.serviceRunning, isTrue);

        // After full 25s grace expires, FGS & locks release cleanly.
        await tester.pump(const Duration(seconds: 6));
        expect(bridge.calls.last, 'stop');
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.wakeLockHeld, isFalse);

        coord.dispose();
      },
    );

    testWidgets(
      'new work during grace window cancels release without flapping',
      (tester) async {
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: const Duration(seconds: 25),
        );

        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Thinking…',
        );
        await tester.pump();
        expect(bridge.calls, hasLength(1));

        coord.updateWorkload(hasActiveWork: false);
        await tester.pump(const Duration(seconds: 10));

        // Next queued turn begins before grace expires.
        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Working · bash',
        );
        await tester.pump(const Duration(seconds: 30));

        // Never called stop!
        expect(bridge.calls.where((c) => c == 'stop'), isEmpty);
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.wakeLockHeld, isTrue);

        coord.dispose();
      },
    );

    testWidgets(
      'tier switch to L0 cancels pending grace timer immediately',
      (tester) async {
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: const Duration(seconds: 25),
        );

        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Thinking…',
        );
        await tester.pump();
        coord.updateWorkload(hasActiveWork: false);
        await tester.pump(const Duration(seconds: 5));

        coord.setTier(PdaSleepTier.l0PowerSaver);
        await tester.pump();
        expect(bridge.calls.last, 'stop');
        expect(coord.status.serviceRunning, isFalse);

        coord.dispose();
      },
    );

    test('refreshes platform battery status and opens exemption settings', () async {
      final bridge = _FakeKeepAliveBridge();
      final coord = PdaKeepAliveCoordinator(bridge: bridge);

      await coord.refreshPlatformStatus();
      expect(coord.status.isIgnoringBatteryOptimizations, isFalse);

      await coord.requestIgnoreBatteryOptimizations();
      expect(bridge.batteryRequestCount, 1);

      coord.dispose();
    });
  });

  group('PdaSettings sleepTier persistence', () {
    test('defaults to l1 and round-trips custom tier in JSON', () {
      const def = PdaSettings();
      expect(def.sleepTier, 'l1');
      expect(PdaSleepTier.fromId(def.sleepTier), PdaSleepTier.l1TaskGuard);

      final custom = def.copyWith(sleepTier: 'l2');
      final decoded = PdaSettings.fromJson(custom.toJson());
      expect(decoded.sleepTier, 'l2');
      expect(PdaSleepTier.fromId(decoded.sleepTier), PdaSleepTier.l2StandbyNode);
    });
  });
}
