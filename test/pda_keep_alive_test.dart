import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_session_mirror_models.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/settings/settings_automation_cards.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

final class _PassthroughHttpOverrides extends HttpOverrides {}

final class _FakeKeepAliveBridge implements KeepAlivePlatformBridge {
  final List<String> calls = <String>[];
  PdaKeepAliveStatus nativeStatus = const PdaKeepAliveStatus(
    isIgnoringBatteryOptimizations: false,
  );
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

    test(
      'activeFgsType updates via native push without racy getStatus polling and clears on stop/cold start',
      () async {
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord.dispose);

        coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Build run');
        await coord.reconcileIdle;
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.activeFgsType, isEmpty);
        expect(bridge.getStatusCount, 0);

        // Native onStartCommand confirms the actual FGS type asynchronously.
        bridge.emitNativeFgsTypeChanged('specialUse');
        expect(coord.status.activeFgsType, 'specialUse');

        // Label updates while already running preserve confirmed activeFgsType
        // without polling getStatus.
        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Running tests',
        );
        await coord.reconcileIdle;
        expect(coord.status.activeFgsType, 'specialUse');
        expect(bridge.getStatusCount, 0);

        // Stopping clears activeFgsType immediately.
        coord.setTier(PdaSleepTier.l0PowerSaver);
        await coord.reconcileIdle;
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.activeFgsType, isEmpty);

        // Cold restart clears activeFgsType until native reports the new type.
        coord.setTier(PdaSleepTier.l2StandbyNode);
        await coord.reconcileIdle;
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.activeFgsType, isEmpty);

        bridge.emitNativeFgsTypeChanged('dataSync');
        expect(coord.status.activeFgsType, 'dataSync');
        expect(bridge.getStatusCount, 0);
      },
    );

    testWidgets(
      'MethodChannelKeepAliveBridge guards overlapping coordinator lifecycles and rejects unknown methods',
      (tester) async {
        const testChannel = MethodChannel(
          'dev.polyglot.polyglot_mobile/keep_alive_test',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(testChannel, (call) async {
          if (call.method == 'startKeepAlive' ||
              call.method == 'stopKeepAlive') {
            return true;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(testChannel, null));

        final bridge1 = MethodChannelKeepAliveBridge(
          channel: testChannel,
          forcePlatformEnabled: true,
        );
        final bridge2 = MethodChannelKeepAliveBridge(
          channel: testChannel,
          forcePlatformEnabled: true,
        );
        final coord1 = PdaKeepAliveCoordinator(
          bridge: bridge1,
          idleGraceDuration: Duration.zero,
        );
        final coord2 = PdaKeepAliveCoordinator(
          bridge: bridge2,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord2.dispose);

        // Disposing the older coordinator must NOT clear the newer handler.
        coord1.dispose();

        coord2.setTier(PdaSleepTier.l2StandbyNode);
        await coord2.reconcileIdle;
        expect(coord2.status.serviceRunning, isTrue);

        const codec = StandardMethodCodec();
        ByteData? fgsTypeReply;
        await messenger.handlePlatformMessage(
          testChannel.name,
          codec.encodeMethodCall(
            const MethodCall('onKeepAliveFgsTypeChanged', <String, Object?>{
              'fgsType': 'specialUse',
            }),
          ),
          (data) => fgsTypeReply = data,
        );
        expect(fgsTypeReply, isNotNull);
        expect(coord2.status.activeFgsType, 'specialUse');

        ByteData? timeoutReply;
        await messenger.handlePlatformMessage(
          testChannel.name,
          codec.encodeMethodCall(
            const MethodCall('onKeepAliveTimeout', <String, Object?>{
              'fgsType': 1,
            }),
          ),
          (data) => timeoutReply = data,
        );
        expect(timeoutReply, isNotNull);
        expect(coord2.status.timedOut, isTrue);
        expect(coord2.status.activeFgsType, isEmpty);

        // Unknown method calls must fail with MissingPluginException (null reply).
        ByteData? unknownReply = ByteData(1);
        await messenger.handlePlatformMessage(
          testChannel.name,
          codec.encodeMethodCall(const MethodCall('unknownMethod')),
          (data) => unknownReply = data,
        );
        expect(unknownReply, isNull);
      },
    );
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

    testWidgets(
      'authoritative session.snapshot omitting empty backgroundTasks/steerBuffer clears stale tasks and releases L1',
      (tester) async {
        // Malformed empty maps must never produce phantom running tasks.
        expect(
          PdaBackgroundTask.listFromJson(<Object?>[
            <String, Object?>{},
            <String, Object?>{'id': '  ', 'title': ''},
          ]),
          isEmpty,
        );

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

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-omit-1',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'local-omit-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Omit Reset',
                'agentId': 'agy',
                'status': 'idle',
              },
              'steerBuffer': <Object?>[
                <String, Object?>{'id': 'st-1', 'text': 'redirect'},
              ],
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-1',
                  'title': 'Timer job',
                  'kind': 'timer',
                  'status': 'running',
                },
              ],
              'entries': const <Object?>[],
            },
          ),
        );
        await tester.pump();

        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'local-omit-1')
              .steerBufferedPrompts,
          hasLength(1),
        );
        expect(coord.hasActiveWork, isTrue);
        expect(coord.status.serviceRunning, isTrue);

        // Authoritative snapshot omits empty `backgroundTasks` & `steerBuffer`
        // (matching `acpd-core` `#[serde(skip_serializing_if = "Vec::is_empty")]`).
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-omit-1',
              'seq': 2,
              'header': <String, Object?>{
                'id': 'local-omit-1',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Omit Reset',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ),
        );
        await tester.pump();

        final rtAfter = controller.runtimeStateFor(
          kLocalPhoneNodeId,
          'local-omit-1',
        );
        expect(rtAfter.backgroundTasks, isEmpty);
        expect(rtAfter.steerBufferedPrompts, isEmpty);
        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');
      },
    );

    test(
      'LocalAcpdService snapshot omitting backgroundTasks clears tracking and arms idle disconnect, and disconnectSession clears stale tracking',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_snap_disc_');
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

        // Case A: snapshot with omitted backgroundTasks clears previous task & arms idle timer.
        await service.sendPrompt(sessionId: 'sess-snap', prompt: 'Start');
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-snap',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'background_tasks_replace',
                  'tasks': <Object?>[
                    <String, Object?>{
                      'id': 'bg-1',
                      'title': 'Timer',
                      'status': 'running',
                    },
                  ],
                },
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        events.add(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-snap',
              'seq': 2,
              'header': <String, Object?>{
                'id': 'sess-snap',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(
          sent.where(
            (e) =>
                e.type == LocalHubMessageType.sessionDisconnect &&
                e.payload['sessionId'] == 'sess-snap',
          ),
          hasLength(1),
        );

        // Case B: explicit disconnectSession clears stale queued & background task sets.
        await service.sendPrompt(sessionId: 'sess-disc', prompt: 'Run 1');
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-disc',
              'seq': 1,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': <Object?>[
                    <String, Object?>{'id': 'q-1', 'text': 'queued'},
                  ],
                },
                <String, Object?>{
                  'op': 'background_tasks_replace',
                  'tasks': <Object?>[
                    <String, Object?>{
                      'id': 'bg-2',
                      'title': 'Daemon',
                      'status': 'running',
                    },
                  ],
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(Duration.zero);
        service.disconnectSession('sess-disc', evict: false);

        final disconnectsBefore = sent
            .where(
              (e) =>
                  e.type == LocalHubMessageType.sessionDisconnect &&
                  e.payload['sessionId'] == 'sess-disc',
            )
            .length;
        expect(disconnectsBefore, 1);

        // Re-warm same session and settle to idle without re-sending empty queue/task ops.
        await service.sendPrompt(sessionId: 'sess-disc', prompt: 'Run 2');
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-disc',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 110));
        final disconnectsAfter = sent
            .where(
              (e) =>
                  e.type == LocalHubMessageType.sessionDisconnect &&
                  e.payload['sessionId'] == 'sess-disc',
            )
            .length;
        expect(disconnectsAfter, 2);
      },
    );

    testWidgets(
      'MCP deleteLocalSession removes mirror, clears CoT override, and releases L1 keep-alive',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_mcp_del_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localService = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          nativeLibDirProvider: () async => '',
          testEnvelopeSender: (env) {
            if (env.type == LocalHubMessageType.sessionDelete) {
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
        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          localAcpdService: localService,
          keepAliveCoordinator: coord,
        );
        addTearDown(controller.dispose);

        await controller.setSessionShowChainOfThought('sess-mcp-del', false);
        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-mcp-del',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-mcp-del',
                'nodeId': kLocalPhoneNodeId,
                'title': 'MCP Delete Target',
                'agentId': 'agy',
                'status': 'idle',
              },
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-del-1',
                  'title': 'Long timer',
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

        await controller.mcpServer.delegate.deleteLocalSession('sess-mcp-del');
        await tester.pump();

        expect(
          controller.mirrorFor(kLocalPhoneNodeId, 'sess-mcp-del'),
          isNull,
        );
        expect(
          store.current.sessionChainOfThoughtOverrides.containsKey(
            'sess-mcp-del',
          ),
          isFalse,
        );
        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');
      },
    );

    testWidgets(
      'background_tasks_replace delta omitting tasks resets backgroundTasks and releases L1',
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

        controller.mirrorStore.handleSessionSnapshot(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-bg-omit',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'local-bg-omit',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Omit Delta',
                'agentId': 'agy',
                'status': 'idle',
              },
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-d1',
                  'title': 'Timer alpha',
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

        // Delta omits `tasks` key (matching serde skip_serializing_if empty Vec).
        controller.mirrorStore.handleSessionDelta(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-bg-omit',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{'op': 'background_tasks_replace'},
              ],
            },
          ),
        );
        await tester.pump();

        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'local-bg-omit')
              .backgroundTasks,
          isEmpty,
        );
        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');
      },
    );

    test(
      'LocalAcpdService tracks steerBuffer independently from queuedPrompts and arms idle disconnect on steer_state_update idle',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_steer_');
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

        await service.sendPrompt(sessionId: 'sess-steer', prompt: 'Start');

        // Snapshot reports idle status but non-empty steerBuffer.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-steer',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-steer',
                'status': 'idle',
              },
              'steerBuffer': <Object?>[
                <String, Object?>{'id': 'st-1', 'text': 'pivot'},
              ],
              'entries': const <Object?>[],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // Empty queue_replace must NOT clear steerBuffer protection.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-steer',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'queue_replace',
                  'queuedPrompts': const <Object?>[],
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 90));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // steer_state_update settling to idle with empty buffer arms disconnect.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-steer',
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'steer_state_update',
                  'phase': 'idle',
                  'bufferedPrompts': const <Object?>[],
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(
          sent.where(
            (e) =>
                e.type == LocalHubMessageType.sessionDisconnect &&
                e.payload['sessionId'] == 'sess-steer',
          ),
          hasLength(1),
        );
      },
    );

    test(
      'PdaController.installLocalLinuxContainer coordinates keep-alive through PdaKeepAliveCoordinator without stopping L2',
      () async {
        final realHttp = _PassthroughHttpOverrides();
        await HttpOverrides.runZoned(() async {
          final tmpDir = Directory.systemTemp.createTempSync(
            'polyglot_container_ka_',
          );
          addTearDown(() {
            if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
          });

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          var releaseGate = Completer<void>();
          var requestStarted = Completer<void>();
          server.listen((req) async {
            if (!requestStarted.isCompleted) {
              requestStarted.complete();
            }
            await releaseGate.future;
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
          });

          final events = StreamController<Map<String, Object?>>.broadcast();
          addTearDown(events.close);
          final localService = LocalAcpdService(
            supportDirProvider: () async => tmpDir,
            nativeLibDirProvider: () async => '',
            testEnvelopeSender: (_) {},
            testEngineEvents: events.stream,
            initialLocalNode: const HubNodeInfo(
              nodeId: kLocalPhoneNodeId,
              name: kLocalPhoneNodeName,
              kind: 'local',
              platform: 'android',
              online: true,
            ),
          );
          await localService.init();

          final bridge = _FakeKeepAliveBridge();
          final coord = PdaKeepAliveCoordinator(
            bridge: bridge,
            idleGraceDuration: Duration.zero,
          );
          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(),
            localAcpdService: localService,
            keepAliveCoordinator: coord,
          );
          addTearDown(controller.dispose);

          final url = 'http://127.0.0.1:${server.port}/rootfs.tar.gz';

          // Case 1 (L1): holds FGS during install, releases cleanly in finally.
          final installFuture1 = controller.installLocalLinuxContainer(
            url: url,
            expectedSha256: null,
          );
          await requestStarted.future;
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isTrue);
          expect(coord.status.serviceRunning, isTrue);
          expect(
            bridge.calls.last,
            contains('Installing embedded Ubuntu 24.04 Linux container'),
          );

          releaseGate.complete();
          await expectLater(installFuture1, throwsA(isA<Object>()));
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isFalse);
          expect(coord.status.serviceRunning, isFalse);
          expect(bridge.calls.last, 'stop');

          // Case 2 (L2): elevates locks during install and returns to L2 idle
          // without calling stopKeepAlive.
          await controller.setSleepTier(PdaSleepTier.l2StandbyNode);
          await coord.reconcileIdle;
          bridge.calls.clear();
          requestStarted = Completer<void>();
          releaseGate = Completer<void>();

          final installFuture2 = controller.installLocalLinuxContainer(
            url: url,
            expectedSha256: null,
          );
          await requestStarted.future;
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isTrue);
          expect(bridge.calls.last, contains('wake=true,wifi=true,sticky=true'));

          releaseGate.complete();
          await expectLater(installFuture2, throwsA(isA<Object>()));
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isFalse);
          expect(coord.status.serviceRunning, isTrue);
          expect(bridge.calls.where((c) => c == 'stop'), isEmpty);
          expect(
            bridge.calls.last,
            contains('wake=false,wifi=false,sticky=true'),
          );
        }, createHttpClient: realHttp.createHttpClient);
      },
    );

    test(
      'PdaController.authenticateLocalProvider coordinates OAuth keep-alive through PdaKeepAliveCoordinator without stopping L2',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_auth_ka_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);
        var authStarted = Completer<String>();
        final localService = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          nativeLibDirProvider: () async => '',
          testEnvelopeSender: (env) {
            if (env.type == LocalHubMessageType.providerAuth &&
                !authStarted.isCompleted) {
              authStarted.complete(env.id);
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
        await localService.init();

        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localService,
          keepAliveCoordinator: coord,
        );
        addTearDown(controller.dispose);

        // Case 1 (L1): holds FGS during OAuth sign-in, releases cleanly on finish.
        final authFuture1 = controller.authenticateLocalProvider(
          providerId: 'agy',
          methodId: 'oauth',
        );
        final corr1 = await authStarted.future;
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);
        expect(coord.status.serviceRunning, isTrue);
        expect(bridge.calls.last, contains('Signing in to agy in browser'));

        events.add(
          HubEnvelope(
            type: HubMessageType.ack,
            nodeId: kLocalPhoneNodeId,
            correlationId: corr1,
            payload: const <String, Object?>{'ok': true},
          ).toJson(),
        );
        await authFuture1;
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isFalse);
        expect(coord.status.serviceRunning, isFalse);
        expect(bridge.calls.last, 'stop');

        // Case 2 (L2): elevates locks during OAuth sign-in and returns to L2 idle
        // without calling stopKeepAlive.
        await controller.setSleepTier(PdaSleepTier.l2StandbyNode);
        await coord.reconcileIdle;
        bridge.calls.clear();
        authStarted = Completer<String>();

        final authFuture2 = controller.authenticateLocalProvider(
          providerId: 'agy',
          methodId: 'oauth',
        );
        final corr2 = await authStarted.future;
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);
        expect(bridge.calls.last, contains('wake=true,wifi=true,sticky=true'));

        events.add(
          HubEnvelope(
            type: HubMessageType.error,
            nodeId: kLocalPhoneNodeId,
            correlationId: corr2,
            payload: const <String, Object?>{
              'code': 'auth_cancelled',
              'message': 'Cancelled',
            },
          ).toJson(),
        );
        await expectLater(authFuture2, throwsA(isA<HubRelayException>()));
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isFalse);
        expect(coord.status.serviceRunning, isTrue);
        expect(bridge.calls.where((c) => c == 'stop'), isEmpty);
        expect(bridge.calls.last, contains('wake=false,wifi=false,sticky=true'));
      },
    );

    test(
      'cold-start refreshPlatformStatus race preserves L2 start until native onKeepAliveFgsTypeChanged confirms, fails cleanly on empty push, and expires after 3s',
      () async {
        var now = DateTime.utc(2026, 12, 23, 12, 0, 0);
        final bridge = _FakeKeepAliveBridge()
          ..nativeStatus = const PdaKeepAliveStatus(
            isIgnoringBatteryOptimizations: true,
            serviceRunning: false,
            sdkInt: 35,
          );
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
          clock: () => now,
        );
        addTearDown(coord.dispose);

        // Simulate cold boot: setTier(L2) followed immediately by refreshPlatformStatus()
        // before AMS runs LocalKeepAliveService.onStartCommand().
        coord.setTier(PdaSleepTier.l2StandbyNode);
        await coord.refreshPlatformStatus();

        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.isIgnoringBatteryOptimizations, isTrue);
        expect(coord.status.sdkInt, 35);

        // Milliseconds later, native onStartCommand pushes active FGS type.
        bridge.emitNativeFgsTypeChanged('specialUse');
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.activeFgsType, 'specialUse');

        // Empty fgsType push (native startForegroundCompat failure) clears state
        // and allows subsequent reconcile() to retry cleanly.
        bridge.emitNativeFgsTypeChanged('');
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.activeFgsType, isEmpty);

        final callsBeforeRetry = bridge.calls.length;
        await coord.reconcile();
        expect(bridge.calls.length, callsBeforeRetry + 1);
        expect(coord.status.serviceRunning, isTrue);

        // If native never confirms and 3s startup window expires, refreshPlatformStatus
        // honestly reports stopped and drops _lastApplied for recovery.
        now = now.add(const Duration(seconds: 4));
        await coord.refreshPlatformStatus();
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.activeFgsType, isEmpty);

        // Late confirmation after window expiry still syncs cleanly while desired is L2.
        bridge.emitNativeFgsTypeChanged('dataSync');
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.activeFgsType, 'dataSync');
      },
    );

    test(
      'steer_state_update supports steerBuffer alias and LocalAcpdService protects running sideBranches and connecting/needs_permission statuses',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_sb_idle_');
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

        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: service,
        );
        addTearDown(controller.dispose);

        await service.sendPrompt(sessionId: 'sess-sb', prompt: 'Fan out');

        // Mainline settles to idle while a side branch is still running.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-sb',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'sess-sb',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Side Branch Run',
                'agentId': 'agy',
                'status': 'idle',
              },
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br-1',
                  'anchorEntryId': 'u-1',
                  'agentProfileId': 'codex',
                  'status': 'active',
                  'turnStatus': 'running',
                },
              ],
              'entries': const <Object?>[],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // steer_state_update using `steerBuffer` alias updates mirror runtime state.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-sb',
              'seq': 2,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'steer_state_update',
                  'phase': 'buffering',
                  'steerBuffer': <Object?>[
                    <String, Object?>{'id': 'st-alias', 'text': 'pivot'},
                  ],
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'sess-sb')
              .steerBufferedPrompts,
          hasLength(1),
        );

        // Clear steer and sideBranches (omitting sideBranches key), while status
        // enters `needs_permission` -> still suppresses idle disconnect.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-sb',
              'seq': 3,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'steer_state_update',
                  'phase': 'idle',
                  'bufferedPrompts': const <Object?>[],
                },
                <String, Object?>{'op': 'side_branches_replace'},
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'needs_permission',
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          controller.runtimeStateFor(kLocalPhoneNodeId, 'sess-sb').sideBranches,
          isEmpty,
        );
        expect(
          sent.where((e) => e.type == LocalHubMessageType.sessionDisconnect),
          isEmpty,
        );

        // Transitioning status back to idle arms and fires disconnect.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionDelta,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'sess-sb',
              'seq': 4,
              'ops': <Object?>[
                <String, Object?>{
                  'op': 'status_update',
                  'status': 'idle',
                },
              ],
            },
          ).toJson(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(
          sent.where(
            (e) =>
                e.type == LocalHubMessageType.sessionDisconnect &&
                e.payload['sessionId'] == 'sess-sb',
          ),
          hasLength(1),
        );
      },
    );

    test(
      'authoritative session.snapshot omitting empty sideBranches resets mirror, local store, and releases L1 keep-alive',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('polyglot_sb_omit_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final events = StreamController<Map<String, Object?>>.broadcast();
        addTearDown(events.close);

        final localService = LocalAcpdService(
          supportDirProvider: () async => tmpDir,
          nativeLibDirProvider: () async => '',
          testEnvelopeSender: (_) {},
          testEngineEvents: events.stream,
          initialLocalNode: const HubNodeInfo(
            nodeId: kLocalPhoneNodeId,
            name: kLocalPhoneNodeName,
            kind: 'local',
            platform: 'android',
            online: true,
          ),
        );
        await localService.init();

        final bridge = _FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        final controller = PdaController(
          settingsStore: MemoryPdaSettingsStore(),
          localAcpdService: localService,
          keepAliveCoordinator: coord,
        );
        addTearDown(controller.dispose);

        events.add(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-sb-omit',
              'seq': 1,
              'header': <String, Object?>{
                'id': 'local-sb-omit',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Side Branch Omit',
                'agentId': 'agy',
                'status': 'idle',
              },
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br-live-1',
                  'anchorEntryId': 'u-1',
                  'agentProfileId': 'codex',
                  'status': 'active',
                  'turnStatus': 'running',
                },
              ],
              'entries': const <Object?>[],
            },
          ).toJson(),
        );
        await Future<void>.delayed(Duration.zero);
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);
        expect(coord.status.serviceRunning, isTrue);
        expect(
          localService.sessionStore.records['local-sb-omit']?.sideBranches,
          hasLength(1),
        );

        // Authoritative resync snapshot omits empty `sideBranches`.
        events.add(
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            nodeId: kLocalPhoneNodeId,
            payload: <String, Object?>{
              'sessionId': 'local-sb-omit',
              'seq': 2,
              'header': <String, Object?>{
                'id': 'local-sb-omit',
                'nodeId': kLocalPhoneNodeId,
                'title': 'Side Branch Omit',
                'agentId': 'agy',
                'status': 'idle',
              },
              'entries': const <Object?>[],
            },
          ).toJson(),
        );
        await Future<void>.delayed(Duration.zero);
        await coord.reconcileIdle;

        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'local-sb-omit')
              .sideBranches,
          isEmpty,
        );
        expect(
          localService.sessionStore.records['local-sb-omit']?.sideBranches,
          isEmpty,
        );
        expect(coord.hasActiveWork, isFalse);
        expect(coord.status.serviceRunning, isFalse);
        expect(bridge.calls.last, 'stop');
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
