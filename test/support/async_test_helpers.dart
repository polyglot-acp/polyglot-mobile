import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Deterministic event-loop turn flush for non-FakeAsync tests (or inside
/// `tester.runAsync`).
///
/// Schedules [turns] zero-delay macro-task turns via [Timer.run] so already
/// queued stream events and microtasks finish without any wall-clock sleep.
Future<void> flushEventQueue({int turns = 3}) async {
  for (var i = 0; i < turns; i++) {
    final done = Completer<void>();
    Timer.run(done.complete);
    await done.future;
  }
}

/// Event-driven waiter that resolves the instant [predicate] becomes true on
/// [listenable], without polling or wall-clock `Future.delayed` sleeps.
///
/// Safe to use with `ChangeNotifier` instances (such as `PdaController` or
/// `PdaVoiceStore`), `Listenable.merge`, or a [TestSignal] driven by a test
/// harness/loopback server.
Future<void> waitForListenable(
  Listenable listenable,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  if (predicate()) return;
  final completer = Completer<void>();
  void check() {
    if (!completer.isCompleted && predicate()) {
      completer.complete();
    }
  }

  listenable.addListener(check);
  try {
    await completer.future.timeout(
      timeout,
      onTimeout: () => throw TimeoutException(
        reason ?? 'Timed out waiting for listenable condition',
        timeout,
      ),
    );
  } finally {
    listenable.removeListener(check);
  }
}

/// Lightweight [ChangeNotifier] for waking [waitForListenable] from test
/// doubles, loopback servers, or callback hooks.
final class TestSignal extends ChangeNotifier {
  bool _disposed = false;

  void emit() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }
}

/// Bridges `FakeAsync` widget tests with multi-step real `dart:io` async chains
/// by alternating zero-duration `tester.pump()` frames (without advancing the
/// `FakeAsync` clock) and zero-delay real event-loop turns until [predicate]
/// holds, with a bounded [timeout] and zero wall-clock sleeps.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
  String? reason,
}) async {
  final sw = Stopwatch()..start();
  while (!predicate()) {
    if (sw.elapsed >= timeout) {
      throw TimeoutException(
        reason ?? 'Timed out waiting for widget/async condition',
        timeout,
      );
    }
    await tester.pump();
    await tester.runAsync(() => flushEventQueue(turns: 1));
  }
}
