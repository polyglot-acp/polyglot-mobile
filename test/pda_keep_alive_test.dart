import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/settings/settings_automation_cards.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

final class _FakeKeepAliveBridge implements KeepAlivePlatformBridge {
  final List<String> calls = <String>[];
  PdaKeepAliveStatus nativeStatus = const PdaKeepAliveStatus(
    isIgnoringBatteryOptimizations: false,
  );
  int batteryRequestCount = 0;
  int appDetailsRequestCount = 0;
  int devOptionsRequestCount = 0;
  void Function(int? fgsType)? _timeoutHandler;

  void emitNativeTimeout({int? fgsType}) {
    _timeoutHandler?.call(fgsType);
  }

  @override
  Future<PdaKeepAliveStatus> getStatus() async => nativeStatus;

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
  void setTimeoutHandler(void Function(int? fgsType)? handler) {
    _timeoutHandler = handler;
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

Widget _wrapSettingsCard(Widget child) {
  return PolyglotWindowScope(
    isWindowFocused: true,
    glowEnabled: false,
    fileIconThemeId: 'catppuccin',
    accentId: 'supernova',
    child: MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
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

    test('refreshes platform battery status and opens OEM settings shortcuts', () async {
      final bridge = _FakeKeepAliveBridge();
      final coord = PdaKeepAliveCoordinator(bridge: bridge);

      await coord.refreshPlatformStatus();
      expect(coord.status.isIgnoringBatteryOptimizations, isFalse);

      await coord.requestIgnoreBatteryOptimizations();
      await coord.openAppDetailsSettings();
      await coord.openDeveloperOptionsSettings();
      expect(bridge.batteryRequestCount, 1);
      expect(bridge.appDetailsRequestCount, 1);
      expect(bridge.devOptionsRequestCount, 1);

      coord.dispose();
    });

    test('native timeout callback clears cached FGS state and allows clean reconcile recovery', () async {
      final bridge = _FakeKeepAliveBridge();
      final coord = PdaKeepAliveCoordinator(
        bridge: bridge,
        idleGraceDuration: Duration.zero,
      );
      addTearDown(coord.dispose);

      coord.setTier(PdaSleepTier.l2StandbyNode);
      await coord.reconcileIdle;
      expect(coord.status.serviceRunning, isTrue);
      expect(bridge.calls, hasLength(1));

      bridge.emitNativeTimeout(fgsType: 1);
      expect(coord.status.serviceRunning, isFalse);
      expect(coord.status.timedOut, isTrue);

      await coord.reconcile();
      expect(bridge.calls, hasLength(2));
      expect(coord.status.serviceRunning, isTrue);
      expect(coord.status.timedOut, isFalse);
    });
  });

  group('L1 background task awareness & LocalAcpdService idle guard', () {
    testWidgets(
      'L1 stays active while local session tracks running backgroundTasks and releases once completed',
      (tester) async {
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: const Duration(seconds: 25),
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          keepAliveCoordinator: coord,
        );
        addTearDown(controller.dispose);

        // Foreground turn ends (status='idle') while a scheduled timer stays running.
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-bg-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'local-bg-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Scheduled Job',
                'agentId': 'agy',
                'status': 'idle',
              },
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'task-1',
                  'title': 'Nightly build poll',
                  'kind': 'timer',
                  'status': 'running',
                },
              ],
              'entries': const <Object?>[],
            },
          ),
        );
        await tester.pump();

        expect(coord.hasActiveWork, isTrue);
        expect(coord.status.serviceRunning, isTrue);
        expect(
          bridge.calls.last,
          contains('Scheduled timer · Nightly build poll'),
        );

        // Background task completes via session.delta `background_tasks_replace`.
        controller.mirrorStore.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-bg-1',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'background_tasks_replace',
                  'tasks': <Object?>[
                    <String, Object?>{
                      'id': 'task-1',
                      'title': 'Nightly build poll',
                      'kind': 'timer',
                      'status': 'completed',
                    },
                  ],
                },
              ],
            },
          ),
        );
        await tester.pump(const Duration(seconds: 26));

        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');
      },
    );

    test(
      'LocalAcpdService suppresses idle disconnect while a detached background task is running',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_bg_idle_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final sent = <HubEnvelope>[];
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final service = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          nativeLibDirProvider: () async => '',
          idleDisconnectTimeout: const Duration(milliseconds: 60),
          testEnvelopeSender: (env) {
            sent.add(env);
            if (env.type == HubMessageType.promptSend) {
              events.add(
                HubEnvelope(
                  type: HubMessageType.ack,
                  nodeId: kLocalPhoneNodeId,
                  correlationId: env.id,
                  payload: const <String, Object?>{'ok': true},
                ).toJson(),
              );
            }
          },
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
        );
        addTearDown(service.dispose);

        await service.sendPrompt(sessionId: 'sess-bg', prompt: 'Schedule check');

        // Turn goes idle while a background task is still running.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-bg',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'background_tasks_replace',
                  'tasks': <Object?>[
                    <String, Object?>{
                      'id': 'timer-1',
                      'title': 'Cron watch',
                      'kind': 'cron',
                      'status': 'running',
                    },
                  ],
                },
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                  'activityState': 'idle',
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // Once the background task completes, idle disconnect arms and fires.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-bg',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'background_tasks_replace',
                  'tasks': <Object?>[
                    <String, Object?>{
                      'id': 'timer-1',
                      'title': 'Cron watch',
                      'kind': 'cron',
                      'status': 'completed',
                    },
                  ],
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          hasLength(1),
        );
      },
    );
  });

  group('SettingsKeepAlivePrimaryCard OEM checklist', () {
    testWidgets(
      'renders OEM keep-alive checklist actions and timeout recovery banner',
      (tester) async {
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          keepAliveCoordinator: coord,
        );
        addTearDown(controller.dispose);

        await coord.refreshPlatformStatus();
        await tester.pumpWidget(
          _wrapSettingsCard(
            ListenableBuilder(
              listenable: coord,
              builder: (context, _) =>
                  SettingsKeepAlivePrimaryCard(controller: controller),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('settings-keep-alive-checklist')),
          findsOneWidget,
        );
        expect(find.text('Disable child process restrictions'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('settings-allow-background-btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('settings-keep-alive-app-info-btn')),
        );
        await tester.tap(
          find.byKey(
            const ValueKey<String>('settings-keep-alive-dev-options-btn'),
          ),
        );
        await tester.pump();

        expect(bridge.batteryRequestCount, 1);
        expect(bridge.appDetailsRequestCount, 1);
        expect(bridge.devOptionsRequestCount, 1);

        // Trigger timeout banner and tap Resume.
        coord.setTier(PdaSleepTier.l2StandbyNode);
        await tester.pump();
        bridge.emitNativeTimeout(fgsType: 1);
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const ValueKey<String>('settings-keep-alive-timeout-banner'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('settings-keep-alive-resume-btn')),
        );
        await tester.pumpAndSettle();
        expect(coord.status.timedOut, isFalse);
      },
    );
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
