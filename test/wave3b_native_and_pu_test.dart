import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_mobile/state/pda_keep_alive_coordinator.dart';
import 'package:polyglot_mobile/state/pu_screenshot_cache.dart';

import 'support/fake_keep_alive_bridge.dart';

void main() {
  group('ADR 0012 Wave 3B: PdaKeepAliveCoordinator serialization & retry', () {
    test(
      'serializes overlapping transitions (max 1 in flight), coalesces to latest, '
      'retries failed MethodChannel calls without poisoning cache, and re-applies after native stop',
      () async {
        final bridge = FakeKeepAliveBridge(holdPendingCalls: true);
        final coord = PdaKeepAliveCoordinator(
          bridge: bridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(coord.dispose);

        // Phase 1: overlapping transitions coalesce into 1 latest in-flight apply.
        coord.updateWorkload(hasActiveWork: true, activeWorkLabel: 'Turn 1');
        await Future<void>.delayed(Duration.zero);
        expect(bridge.inFlight, 1);
        expect(bridge.calls, hasLength(1));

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
        expect(bridge.maxConcurrentInFlight, 1);
        expect(bridge.calls, hasLength(1));

        bridge.completeNext();
        await Future<void>.delayed(Duration.zero);
        expect(bridge.calls, hasLength(2));
        expect(bridge.calls.last, contains('Turn 3 (final) · L3 Workstation'));
        expect(bridge.calls.last, contains('sticky=true'));

        bridge.completeNext();
        await coord.reconcileIdle;
        expect(bridge.inFlight, 0);
        expect(bridge.maxConcurrentInFlight, 1);
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.wakeLockHeld, isTrue);
        expect(coord.status.wifiLockHeld, isTrue);

        // Phase 2: native FGS stop clears cached applied state so reconcile re-issues start.
        bridge.nativeStatus = const PdaKeepAliveStatus(
          serviceRunning: false,
          timedOut: true,
        );
        await coord.refreshPlatformStatus();
        expect(coord.status.serviceRunning, isFalse);
        expect(coord.status.timedOut, isTrue);

        final reApply = coord.reconcile();
        await Future<void>.delayed(Duration.zero);
        expect(bridge.calls, hasLength(3));
        bridge.completeNext();
        await reApply;
        expect(coord.status.serviceRunning, isTrue);
        expect(coord.status.timedOut, isFalse);

        // Phase 3: failed MethodChannel call never poisons _lastApplied.
        final retryBridge = FakeKeepAliveBridge(holdPendingCalls: true)
          ..remainingFailures = 1;
        final retryCoord = PdaKeepAliveCoordinator(
          bridge: retryBridge,
          idleGraceDuration: Duration.zero,
        );
        addTearDown(retryCoord.dispose);

        retryCoord.updateWorkload(
          hasActiveWork: true,
          activeWorkLabel: 'Critical run',
        );
        await Future<void>.delayed(Duration.zero);
        retryBridge.completeNext();
        await retryCoord.reconcileIdle;
        expect(retryCoord.status.serviceRunning, isFalse);

        final retryFuture = retryCoord.reconcile();
        await Future<void>.delayed(Duration.zero);
        expect(retryBridge.calls, hasLength(2));
        expect(retryBridge.calls.last, contains('Critical run'));
        retryBridge.completeNext();
        await retryFuture;
        expect(retryCoord.status.serviceRunning, isTrue);
        expect(retryCoord.status.wakeLockHeld, isTrue);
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

        for (var i = 0; i < 6; i++) {
          File(
            p.join(tempDir.path, 'pu_shot_$i.jpg'),
          ).writeAsBytesSync(<int>[0xFF, 0xD8, i, 0xD9]);
        }
        File(
          p.join(tempDir.path, 'pu_shot_1700000000000_0.jpg.tmp'),
        ).writeAsBytesSync(<int>[1, 2, 3]);

        var tick = 1700000000000;
        final cache = PuScreenshotCache(
          maxFiles: PuScreenshotCache.defaultMaxFiles,
          clock: () => DateTime.fromMillisecondsSinceEpoch(tick += 5),
        );

        final payloads = List<Uint8List>.generate(
          12,
          (i) => Uint8List.fromList(<int>[0xFF, 0xD8, 0xFE, i, i * 7, 0xD9]),
        );
        final writtenPaths = await Future.wait(
          payloads.map((bytes) => cache.write(tempDir, bytes)),
        );

        final nonNullPaths = writtenPaths.whereType<String>().toList();
        expect(nonNullPaths, hasLength(12));
        expect(nonNullPaths.toSet(), hasLength(12));
        final tsPattern = RegExp(r'^pu_shot_\d+_\d+\.jpg$');
        for (final path in nonNullPaths) {
          expect(tsPattern.hasMatch(p.basename(path)), isTrue);
        }

        final filesAfter = tempDir
            .listSync()
            .whereType<File>()
            .toList(growable: false);
        expect(filesAfter.where((f) => f.path.endsWith('.tmp')), isEmpty);
        for (var i = 0; i < 6; i++) {
          expect(
            File(p.join(tempDir.path, 'pu_shot_$i.jpg')).existsSync(),
            isFalse,
          );
        }
        expect(filesAfter, hasLength(PuScreenshotCache.defaultMaxFiles));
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
}
