import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:polyglot_mobile/state/local_acpd_service.dart';
import 'package:polyglot_mobile/state/pda_controller.dart';
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pda_settings_store.dart';
import 'package:polyglot_mobile/ui/settings/settings_automation_cards.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import 'support/async_test_helpers.dart';
import 'support/fake_keep_alive_bridge.dart';
import 'support/fake_local_engine.dart';
import 'support/wire_fixtures.dart';

final class _PassthroughHttpOverrides extends HttpOverrides {}

Widget _wrapSettingsCard(Widget child) => PolyglotWindowScope(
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

void main() {
  group('PdaKeepAliveCoordinator tier mapping & lifecycle backbone', () {
    test('maps L0–L3 tiers & round-trips PdaSettings.sleepTier', () {
      final l0 = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l0PowerSaver,
        effectiveBusy: true,
        activeWorkLabel: 'Thinking…',
      );
      expect(l0.runService, isFalse);

      final l1Busy = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l1TaskGuard,
        effectiveBusy: true,
        activeWorkLabel: 'Thinking…',
      );
      final l1Idle = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l1TaskGuard,
        effectiveBusy: false,
        activeWorkLabel: '',
      );
      expect(l1Busy.runService && l1Busy.wakeLock && l1Busy.wifiLock, isTrue);
      expect(l1Idle.runService, isFalse);

      final l2Idle = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l2StandbyNode,
        effectiveBusy: false,
        activeWorkLabel: '',
      );
      final l2Busy = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l2StandbyNode,
        effectiveBusy: true,
        activeWorkLabel: 'Running',
      );
      expect(l2Idle.runService && l2Idle.sticky && !l2Idle.wakeLock, isTrue);
      expect(l2Busy.wakeLock && l2Busy.wifiLock && l2Busy.sticky, isTrue);

      final l3Idle = PdaKeepAliveCoordinator.computeDesired(
        tier: PdaSleepTier.l3Workstation,
        effectiveBusy: false,
        activeWorkLabel: '',
      );
      expect(l3Idle.runService && l3Idle.wakeLock && l3Idle.wifiLock, isTrue);

      const def = PdaSettings();
      expect(PdaSleepTier.fromId(def.sleepTier), PdaSleepTier.l1TaskGuard);
      final roundTrip = PdaSettings.fromJson(
        def.copyWith(sleepTier: 'l2').toJson(),
      );
      expect(PdaSleepTier.fromId(roundTrip.sleepTier), PdaSleepTier.l2StandbyNode);
    });

    testWidgets(
      'canonical lifecycle: grace hold -> cancel flap -> L0 cancel -> native push & cold-start L2 race -> timeout recovery',
      (tester) async {
        var now = DateTime.utc(2026, 12, 23, 12, 0, 0);
        final bridge = FakeKeepAliveBridge()
          ..nativeStatus = const PdaKeepAliveStatus(
            isIgnoringBatteryOptimizations: true,
            serviceRunning: false,
            sdkInt: 35,
          );
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: const Duration(seconds: 5),
          clock: () => now,
        );
        addTearDown(coord.dispose);

        // 1. L1 busy -> idle enters grace window; new work cancels release (no flapping).
        coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Run 1');
        await tester.pump();
        expect(coord.status.serviceRunning, isTrue);

        coord.updateWorkload(hasActiveWork: false);
        await tester.pump(const Duration(seconds: 3));
        expect(coord.status.serviceRunning, isTrue);

        coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Run 2');
        await tester.pump(const Duration(seconds: 6));
        expect(coord.status.serviceRunning, isTrue);
        expect(bridge.stopCount, 0);

        // 2. Idle -> grace expires -> deterministic stop.
        coord.updateWorkload(hasActiveWork: false);
        await tester.pump(const Duration(seconds: 6));
        expect(coord.status.serviceRunning, isFalse);
        expect(bridge.stopCount, 1);

        // 3. Switching to L0 cancels pending grace timer immediately.
        coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Run 3');
        await tester.pump();
        coord.updateWorkload(hasActiveWork: false);
        coord.setTier(PdaSleepTier.l0PowerSaver);
        await tester.pump();
        expect(coord.status.serviceRunning, isFalse);

        // 4. Cold-start L2 refreshPlatformStatus race preserves start until native push confirms,
        // clears on empty push, expires after 3s, and recovers on late confirmation.
        coord.setTier(PdaSleepTier.l2StandbyNode);
        await coord.refreshPlatformStatus();
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.sdkInt, 35);

        bridge.emitNativeFgsTypeChanged('specialUse');
        expect(coord.status.activeFgsType, 'specialUse');

        bridge.emitNativeFgsTypeChanged('');
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.activeFgsType, isEmpty);

        await coord.reconcile();
        expect(coord.status.serviceRunning, isTrue);

        now = now.add(const Duration(seconds: 4));
        await coord.refreshPlatformStatus();
        expect(coord.status.serviceRunning, isFalse);

        bridge.emitNativeFgsTypeChanged('dataSync');
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.activeFgsType, 'dataSync');

        // 5. Native timeout clears FGS state & reconciles cleanly.
        bridge.emitNativeTimeout(fgsType: 1);
        expect(coord.status.timedOut, isTrue);
        expect(coord.status.serviceRunning, isFalse);
        await coord.reconcile();
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.timedOut, isFalse);

        // 6. OEM settings shortcuts forward to platform bridge.
        await coord.requestIgnoreBatteryOptimizations();
        await coord.openAppDetailsSettings();
        await coord.openDeveloperOptionsSettings();
        expect(bridge.batteryRequestCount, 1);
        expect(bridge.appDetailsRequestCount, 1);
        expect(bridge.devOptionsRequestCount, 1);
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
        messenger.setMockMethodCallHandler(
          testChannel,
          (call) async =>
              call.method == 'startKeepAlive' || call.method == 'stopKeepAlive'
              ? true
              : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(testChannel, null));

        final coord1 = PdaKeepAliveCoordinator(
          bridge: MethodChannelKeepAliveBridge(
            channel: testChannel,
            forcePlatformEnabled: true,
          ),
          idleGraceDuration: Duration.zero,
        );
        final coord2 = PdaKeepAliveCoordinator(
          bridge: MethodChannelKeepAliveBridge(
            channel: testChannel,
            forcePlatformEnabled: true,
          ),
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord2.dispose);

        // Disposing older coordinator must NOT detach newer handler.
        coord1.dispose();
        coord2.setTier(PdaSleepTier.l2StandbyNode);
        await coord2.reconcileIdle;

        const codec = StandardMethodCodec();
        await messenger.handlePlatformMessage(
          testChannel.name,
          codec.encodeMethodCall(
            const MethodCall('onKeepAliveFgsTypeChanged', <String, Object?>{
              'fgsType': 'specialUse',
            }),
          ),
          (_) {},
        );
        expect(coord2.status.activeFgsType, 'specialUse');

        await messenger.handlePlatformMessage(
          testChannel.name,
          codec.encodeMethodCall(
            const MethodCall('onKeepAliveTimeout', <String, Object?>{
              'fgsType': 1,
            }),
          ),
          (_) {},
        );
        expect(coord2.status.timedOut, isTrue);

        ByteData? unknownReply;
        await messenger.handlePlatformMessage(
          testChannel.name,
          codec.encodeMethodCall(const MethodCall('unknownMethod')),
          (data) => unknownReply = data,
        );
        expect(unknownReply, isNull);
      },
    );
  });

  group('L1 workload awareness, LocalAcpdService idle guard & maintenance', () {
    test(
      'L1 tracks backgroundTasks, steerBuffer alias, sideBranches, and releases on empty snapshot/delta/MCP delete',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final tmpDir = Directory.systemTemp.createTempSync('ka_workload_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final harness = FakeLocalEngineHarness(supportDir: tmpDir);
        addTearDown(harness.dispose);
        await harness.service.init();

        final bridge = FakeKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        final store = MemoryPdaSettingsStore();
        final controller = PdaController(
          settingsStore: store,
          localAcpdService: harness.service,
          keepAliveCoordinator: coord,
        );
        addTearDown(controller.dispose);

        // 1. Running backgroundTasks holds L1; omitted background_tasks_replace releases L1.
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-ka-1',
            seq: 1,
            extraPayload: <String, Object?>{
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-1',
                  'title': 'Timer',
                  'kind': 'timer',
                  'status': 'running',
                },
              ],
            },
          ),
        );
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);

        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-ka-1',
            seq: 2,
            ops: const <Map<String, Object?>>[
              <String, Object?>{'op': 'background_tasks_replace'},
            ],
          ),
        );
        await coord.reconcileIdle;
        expect(
          controller
              .runtimeStateFor(kLocalPhoneNodeId, 'sess-ka-1')
              .backgroundTasks,
          isEmpty,
        );
        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');

        // 2. steerBuffer alias + running sideBranches hold L1; authoritative snapshot omitting them clears both.
        controller.mirrorStore.handleSessionDelta(
          wireDeltaEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-ka-1',
            seq: 3,
            ops: const <Map<String, Object?>>[
              <String, Object?>{
                'op': 'steer_state_update',
                'steerBuffer': <Object?>[
                  <String, Object?>{'id': 'st-1', 'text': 'redirect'},
                ],
              },
            ],
          ),
        );
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-ka-1',
            seq: 4,
            extraPayload: const <String, Object?>{
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br-1',
                  'anchorEntryId': 'u-1',
                  'agentProfileId': 'demo-acp',
                  'status': 'active',
                  'turnStatus': 'running',
                },
              ],
            },
          ),
        );
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);

        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-ka-1',
            seq: 5,
          ),
        );
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');

        // 3. MCP deleteLocalSession clears mirror and releases L1.
        controller.mirrorStore.handleSessionSnapshot(
          wireSnapshotEnvelope(
            nodeId: kLocalPhoneNodeId,
            sessionId: 'sess-ka-del',
            seq: 1,
            extraPayload: const <String, Object?>{
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-del',
                  'title': 'Active task',
                  'kind': 'timer',
                  'status': 'running',
                },
              ],
            },
          ),
        );
        await coord.reconcileIdle;
        expect(coord.hasActiveWork, isTrue);

        await controller.mcpServer.router.delegate.deleteSession(
          sessionId: 'sess-ka-del',
        );
        await coord.reconcileIdle;
        expect(controller.mirrorFor(kLocalPhoneNodeId, 'sess-ka-del'), isNull);
        expect(coord.hasActiveWork, isFalse);
        expect(bridge.calls.last, 'stop');
      },
    );

    testWidgets(
      'LocalAcpdService suppresses idle disconnect for backgroundTasks/steerBuffer/sideBranches/connecting '
      'and arms disconnect once authoritative snapshot or disconnectSession clears them',
      (tester) async {
        final tmpDir = Directory.systemTemp.createTempSync('ka_idle_guard_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final harness = FakeLocalEngineHarness(
          supportDir: tmpDir,
          idleDisconnectTimeout: const Duration(milliseconds: 80),
        );
        addTearDown(harness.dispose);
        await tester.runAsync(() => harness.service.init());

        try {
          final createFuture = harness.service.createSession(
            agentId: 'demo-acp',
          );
          await tester.pump();
          final created = await createFuture;
          final sid = created.id;
          final promptFuture = harness.service.sendPrompt(
            sessionId: sid,
            prompt: 'Start',
          );
          await tester.pump();
          await promptFuture;

          // Running background task suppresses idle disconnect.
          harness.emitSnapshot(
            sessionId: sid,
            seq: 1,
            extraPayload: const <String, Object?>{
              'backgroundTasks': <Object?>[
                <String, Object?>{
                  'id': 'bg-idle-1',
                  'title': 'Long task',
                  'kind': 'timer',
                  'status': 'running',
                },
              ],
            },
          );
          await tester.pump(const Duration(milliseconds: 140));
          expect(
            harness.sent.where(
              (e) => e.type == LocalHubMessageType.sessionDisconnect,
            ),
            isEmpty,
          );

          // steerBuffer alias and running sideBranches also protect session.
          harness.emitSnapshot(
            sessionId: sid,
            seq: 2,
            extraPayload: const <String, Object?>{
              'sideBranches': <Object?>[
                <String, Object?>{
                  'branchId': 'br-live',
                  'anchorEntryId': 'u-1',
                  'agentProfileId': 'demo-acp',
                  'status': 'active',
                  'turnStatus': 'running',
                },
              ],
            },
          );
          await tester.pump(const Duration(milliseconds: 140));
          expect(
            harness.sent.where(
              (e) => e.type == LocalHubMessageType.sessionDisconnect,
            ),
            isEmpty,
          );

          // Authoritative snapshot omitting empty lists clears tracking & arms idle timer.
          harness.emitSnapshot(sessionId: sid, seq: 3);
          await tester.pump(const Duration(milliseconds: 150));
          expect(
            harness.sent.where(
              (e) => e.type == LocalHubMessageType.sessionDisconnect,
            ),
            hasLength(1),
          );
        } finally {
          var flushed = false;
          unawaited(
            harness.service.flushPersistedSessions().whenComplete(() {
              flushed = true;
            }),
          );
          await pumpUntil(
            tester,
            () => flushed,
            reason: 'local session writes did not flush before teardown',
          );
        }
      },
    );

    test(
      'installLocalLinuxContainer and authenticateLocalProvider coordinate L1 & L2 keep-alive without stopping L2',
      () async {
        final realHttp = _PassthroughHttpOverrides();
        await HttpOverrides.runZoned(() async {
          final tmpDir = Directory.systemTemp.createTempSync('ka_maint_');
          addTearDown(() {
            if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
          });

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          var reqStarted = Completer<void>();
          var reqRelease = Completer<void>();
          server.listen((req) async {
            if (!reqStarted.isCompleted) reqStarted.complete();
            await reqRelease.future;
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
          });

          final authCorr = Completer<String>();
          late FakeLocalEngineHarness harness;
          harness = FakeLocalEngineHarness(
            supportDir: tmpDir,
            customHandler: (env) {
              if (env.type == LocalHubMessageType.providerAuth) {
                if (!authCorr.isCompleted) authCorr.complete(env.id);
              } else {
                harness.emitAck(env.id);
              }
            },
          );
          addTearDown(harness.dispose);
          await harness.service.init();

          final bridge = FakeKeepAliveBridge();
          final coord = PdaKeepAliveCoordinator(
            bridge: bridge,
            idleGraceDuration: Duration.zero,
          );
          final controller = PdaController(
            settingsStore: MemoryPdaSettingsStore(),
            localAcpdService: harness.service,
            keepAliveCoordinator: coord,
          );
          addTearDown(controller.dispose);

          final url = 'http://127.0.0.1:${server.port}/rootfs.tar.gz';

          // L1 install holds FGS and stops cleanly in finally.
          final installL1 = controller.installLocalLinuxContainer(
            url: url,
            expectedSha256: null,
          );
          await reqStarted.future;
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isTrue);
          reqRelease.complete();
          await expectLater(installL1, throwsA(isA<Object>()));
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isFalse);
          expect(bridge.calls.last, 'stop');

          // L2 install + L2 OAuth elevate locks then return to L2 idle without calling stop.
          await controller.setSleepTier(PdaSleepTier.l2StandbyNode);
          await coord.reconcileIdle;
          bridge.calls.clear();
          reqStarted = Completer<void>();
          reqRelease = Completer<void>();
          final installL2 = controller.installLocalLinuxContainer(
            url: url,
            expectedSha256: null,
          );
          await reqStarted.future;
          await coord.reconcileIdle;
          expect(bridge.calls.last, contains('wake=true,wifi=true,sticky=true'));
          reqRelease.complete();
          await expectLater(installL2, throwsA(isA<Object>()));
          await coord.reconcileIdle;
          expect(bridge.calls.where((c) => c == 'stop'), isEmpty);
          expect(
            bridge.calls.last,
            contains('wake=false,wifi=false,sticky=true'),
          );

          final authL2 = controller.authenticateLocalProvider(
            providerId: 'demo-acp',
            methodId: 'oauth',
          );
          final corr = await authCorr.future;
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isTrue);
          expect(bridge.calls.last, contains('wake=true,wifi=true,sticky=true'));
          harness.emitError(corr, code: 'auth_cancelled', message: 'Cancelled');
          await expectLater(authL2, throwsA(isA<HubRelayException>()));
          await coord.reconcileIdle;
          expect(coord.hasActiveWork, isFalse);
          expect(bridge.calls.where((c) => c == 'stop'), isEmpty);
          expect(
            bridge.calls.last,
            contains('wake=false,wifi=false,sticky=true'),
          );
        }, createHttpClient: realHttp.createHttpClient);
      },
    );
  });

  group('SettingsKeepAlivePrimaryCard OEM checklist', () {
    testWidgets(
      'renders OEM checklist actions and timeout recovery banner on 360x792',
      (tester) async {
        useNarrowPhoneViewport(tester);
        final bridge = FakeKeepAliveBridge();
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
              builder: (_, _) =>
                  SettingsKeepAlivePrimaryCard(controller: controller),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('settings-keep-alive-checklist')),
          findsOneWidget,
        );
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
}
