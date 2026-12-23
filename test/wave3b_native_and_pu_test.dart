import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pu_screenshot_cache.dart';

final class _ControllableKeepAliveBridge implements KeepAlivePlatformBridge {
  final List<String> calls = <String>[];
  final List<Completer<void>> pendingCalls = <Completer<void>>[];

  int inFlight = 0;
  int maxConcurrentInFlight = 0;
  int remainingFailures = 0;
  PdaKeepAliveStatus nativeStatus = const PdaKeepAliveStatus();

  Future<void> _execute(String label) async {
    inFlight++;
    if (inFlight > maxConcurrentInFlight) {
      maxConcurrentInFlight = inFlight;
    }
    calls.add(label);
    final gate = Completer<void>();
    pendingCalls.add(gate);
    try {
      await gate.future;
      if (remainingFailures > 0) {
        remainingFailures--;
        throw StateError('Simulated keep-alive platform error');
      }
    } finally {
      inFlight--;
    }
  }

  void completeNext() {
    expect(pendingCalls, isNotEmpty, reason: 'No in-flight bridge call to release');
    pendingCalls.removeAt(0).complete();
  }

  @override
  Future<void> startKeepAlive({
    required String reason,
    required bool wakeLock,
    required bool wifiLock,
    required bool sticky,
  }) => _execute(
    'start(wake=$wakeLock,wifi=$wifiLock,sticky=$sticky,reason=$reason)',
  );

  @override
  Future<void> stopKeepAlive() => _execute('stop');

  @override
  Future<PdaKeepAliveStatus> getStatus() async => nativeStatus;

  @override
  Future<void> requestIgnoreBatteryOptimizations() async {}

  @override
  Future<void> openAppDetailsSettings() async {}

  @override
  Future<void> openDeveloperOptionsSettings() async {}

  @override
  void setNativeEventHandlers({
    void Function(int? fgsType)? onTimeout,
    void Function(String fgsType)? onFgsTypeChanged,
  }) {}
}

void main() {
  group('ADR 0012 Wave 3B: PdaKeepAliveCoordinator serialization & retry', () {
    test(
      'serializes overlapping state changes (max 1 in flight) and coalesces to latest desired state',
      () async {
        final bridge = _ControllableKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord.dispose);

        // Kick off first call (L1 busy -> start).
        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Turn 1',
        );
        await Future<void>.delayed(Duration.zero);
        expect(bridge.inFlight, 1);
        expect(bridge.calls, hasLength(1));
        expect(bridge.calls.single, contains('Turn 1'));

        // Rapid overlapping transitions while call 1 is still in flight.
        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Turn 2 (superseded)',
        );
        coord.setTier(PdaSleepTier.l2StandbyNode);
        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Turn 3 (final)',
        );
        coord.setTier(PdaSleepTier.l3Workstation);
        await Future<void>.delayed(Duration.zero);

        // Strictly serialized: still only 1 call in flight.
        expect(bridge.inFlight, 1);
        expect(bridge.maxConcurrentInFlight, 1);
        expect(bridge.calls, hasLength(1));

        // Release call 1 -> coordinator immediately runs ONE coalesced call
        // targeting the latest state (L3 + Turn 3), skipping intermediates.
        bridge.completeNext();
        await Future<void>.delayed(Duration.zero);

        expect(bridge.maxConcurrentInFlight, 1);
        expect(bridge.inFlight, 1);
        expect(bridge.calls, hasLength(2));
        expect(
          bridge.calls.last,
          contains('Turn 3 (final) · L3 Workstation'),
        );
        expect(bridge.calls.last, contains('sticky=true'));

        bridge.completeNext();
        await coord.reconcileIdle;

        expect(bridge.inFlight, 0);
        expect(bridge.maxConcurrentInFlight, 1);
        expect(bridge.calls, hasLength(2));
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.wakeLockHeld, isTrue);
        expect(coord.status.wifiLockHeld, isTrue);
        expect(
          coord.status.activeReason,
          contains('Turn 3 (final) · L3 Workstation'),
        );
      },
    );

    test(
      'failed MethodChannel call does not poison _lastApplied and retries cleanly',
      () async {
        final bridge = _ControllableKeepAliveBridge()..remainingFailures = 1;
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord.dispose);

        // Attempt 1 fails inside platform bridge.
        coord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Critical run',
        );
        await Future<void>.delayed(Duration.zero);
        expect(bridge.calls, hasLength(1));
        bridge.completeNext();
        await coord.reconcileIdle;

        // Status must NOT claim the service is running after failure.
        expect(coord.status.serviceRunning, isFalse);

        // Subsequent reconcile with the exact same desired state must retry
        // (proving _lastApplied was NOT poisoned by the failed attempt).
        final retryFuture = coord.reconcile();
        await Future<void>.delayed(Duration.zero);
        expect(bridge.calls, hasLength(2));
        expect(bridge.calls.last, contains('Critical run'));
        bridge.completeNext();
        await retryFuture;

        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.wakeLockHeld, isTrue);
        expect(coord.status.activeReason, contains('Critical run'));
      },
    );

    test(
      'refreshPlatformStatus detecting native FGS stop clears cached applied state for re-apply',
      () async {
        final bridge = _ControllableKeepAliveBridge();
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord.dispose);

        coord.setTier(PdaSleepTier.l2StandbyNode);
        await Future<void>.delayed(Duration.zero);
        bridge.completeNext();
        await coord.reconcileIdle;
        expect(coord.status.serviceRunning, isTrue);
        expect(bridge.calls, hasLength(1));

        // Simulate Android 15 onTimeout() stopping the native FGS.
        bridge.nativeStatus = const PdaKeepAliveStatus(
          serviceRunning: false,
          timedOut: true,
        );
        await coord.refreshPlatformStatus();
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.timedOut, isTrue);

        // Reconciling again must re-issue startKeepAlive rather than no-oping.
        final retryFuture = coord.reconcile();
        await Future<void>.delayed(Duration.zero);
        expect(bridge.calls, hasLength(2));
        bridge.completeNext();
        await retryFuture;
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.timedOut, isFalse);
      },
    );
  });

  group('ADR 0012 Wave 3B: PuScreenshotCache atomic writes & LRU eviction', () {
    test(
      'writes 12 concurrent screenshots atomically, prunes legacy & stray tmp files, and retains exact newest maxFiles intact',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pu_cache_w3b_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        // Seed legacy fixed-slot screenshots and a stray orphaned .tmp file.
        for (var i = 0; i < 6; i++) {
          File(p.join(tempDir.path, 'pu_shot_$i.jpg'))
              .writeAsBytesSync(<int>[0xFF, 0xD8, i, 0xD9]);
        }
        File(p.join(tempDir.path, 'pu_shot_1700000000000_0.jpg.tmp'))
            .writeAsBytesSync(<int>[1, 2, 3]);

        var tick = 1700000000000;
        final cache = PuScreenshotCache(
          maxFiles: PuScreenshotCache.defaultMaxFiles,
          clock: () => DateTime.fromMillisecondsSinceEpoch(tick += 5),
        );

        // Fire 12 concurrent captures with distinct byte payloads.
        final payloads = List<Uint8List>.generate(
          12,
          (i) => Uint8List.fromList(<int>[0xFF, 0xD8, 0xFE, i, i * 7, 0xD9]),
        );
        final writtenPaths = await Future.wait(
          payloads.map((bytes) => cache.write(tempDir, bytes)),
        );

        final nonNullPaths = writtenPaths.whereType<String>().toList();
        expect(nonNullPaths, hasLength(12));
        // Every filename must be unique and timestamped+monotonic.
        expect(nonNullPaths.toSet(), hasLength(12));
        final tsPattern = RegExp(r'^pu_shot_\d+_\d+\.jpg$');
        for (final path in nonNullPaths) {
          expect(tsPattern.hasMatch(p.basename(path)), isTrue);
        }

        final filesAfter = tempDir
            .listSync()
            .whereType<File>()
            .toList(growable: false);

        // Zero leftover .tmp files.
        expect(
          filesAfter.where((f) => f.path.endsWith('.tmp')),
          isEmpty,
        );

        // Legacy pu_shot_0..5.jpg files were all evicted.
        for (var i = 0; i < 6; i++) {
          expect(
            File(p.join(tempDir.path, 'pu_shot_$i.jpg')).existsSync(),
            isFalse,
          );
        }

        // Exactly maxFiles (8) newest files retained.
        expect(filesAfter, hasLength(PuScreenshotCache.defaultMaxFiles));

        // Verify the newest 8 captures exist and have exact intact bytes, while
        // the oldest 4 captures were evicted.
        for (var i = 0; i < 4; i++) {
          expect(File(nonNullPaths[i]).existsSync(), isFalse);
        }
        for (var i = 4; i < 12; i++) {
          final file = File(nonNullPaths[i]);
          expect(file.existsSync(), isTrue);
          expect(file.readAsBytesSync(), orderedEquals(payloads[i]));
        }
      },
    );
  });

  group('ADR 0012 Wave 3B: Kotlin native hardening contracts', () {
    const kotlinDir = 'android/app/src/main/kotlin/dev/polyglot/polyglot_mobile';

    test(
      'LocalKeepAliveService overrides Android 14/15 onTimeout, prefers specialUse with dataSync fallback, and handles START_STICKY null-intent recovery',
      () {
        final content = File('$kotlinDir/LocalKeepAliveService.kt')
            .readAsStringSync();
        final manifest = File('android/app/src/main/AndroidManifest.xml')
            .readAsStringSync();

        expect(content, contains('override fun onTimeout(startId: Int)'));
        expect(
          content,
          contains('override fun onTimeout(startId: Int, fgsType: Int)'),
        );
        expect(
          content,
          contains('private fun startForegroundCompat(notification: Notification): Boolean'),
        );
        expect(content, contains('Fallback dataSync FGS start failed'));
        expect(content, contains('notifyFgsTypeListener("")'));
        expect(content, contains('registerFgsTypeListener'));
        expect(content, contains('unregisterFgsTypeListener'));
        expect(content, contains('FOREGROUND_SERVICE_TYPE_SPECIAL_USE'));
        expect(content, contains('FOREGROUND_SERVICE_TYPE_DATA_SYNC'));
        expect(content, contains('stopSelf(startId)'));
        expect(content, contains('if (intent == null)'));
        expect(content, contains('getSharedPreferences'));
        expect(manifest, contains('FOREGROUND_SERVICE_SPECIAL_USE'));
        expect(manifest, contains('PROPERTY_SPECIAL_USE_FGS_SUBTYPE'));
      },
    );

    test(
      'MainActivity unregisters static service listeners in cleanUpFlutterEngine & onDestroy, avoids unconditional openUrl FGS clobber, and exposes OEM settings shortcuts',
      () {
        final content = File('$kotlinDir/MainActivity.kt').readAsStringSync();

        expect(
          content,
          isNot(contains('PolyglotPhoneUseService.onEmergencyStopListener =')),
        );
        expect(content, contains('registerEmergencyStopListener'));
        expect(content, contains('unregisterEmergencyStopListener'));
        expect(content, contains('override fun cleanUpFlutterEngine'));
        expect(content, contains('override fun onDestroy()'));
        expect(content, contains('"dev.polyglot.polyglot_mobile/keep_alive"'));
        expect(content, contains('registerFgsTypeListener'));
        expect(content, contains('unregisterFgsTypeListener'));
        expect(content, contains('"onKeepAliveFgsTypeChanged"'));
        expect(content, contains('"openAppDetailsSettings"'));
        expect(content, contains('"openDeveloperOptionsSettings"'));
        expect(
          content,
          contains('if (requestKeepAlive && !LocalKeepAliveService.serviceRunning)'),
        );
      },
    );

    test(
      'PolyglotPhoneUseService encodes off main thread, shuts down puWorker in onDestroy, and retries sparse trees non-blockingly',
      () {
        final puContent = File('$kotlinDir/PolyglotPhoneUseService.kt')
            .readAsStringSync();
        final encoderContent = File('$kotlinDir/PhoneUseScreenshotEncoder.kt')
            .readAsStringSync();
        final serializerContent = File('$kotlinDir/PhoneUseTreeSerializer.kt')
            .readAsStringSync();

        expect(puContent, contains('polyglot-pu-worker'));
        expect(puContent, contains('puWorker.shutdownNow()'));
        expect(puContent, isNot(contains('mainExecutor')));
        expect(puContent, isNot(contains('Thread.sleep')));
        expect(puContent, contains('SPARSE_TREE_MAX_ATTEMPTS = 3'));
        expect(puContent, contains('SPARSE_TREE_RETRY_DELAY_MS = 120L'));
        expect(puContent, contains('chosen.nodeCount <= 1'));
        expect(puContent, contains('mainHandler.postDelayed'));
        expect(puContent, contains('WeakReference'));
        expect(encoderContent, contains('hb.close()'));
        expect(encoderContent, contains('recycle()'));
        expect(serializerContent, contains('object PhoneUseTreeSerializer'));
      },
    );
  });
}
