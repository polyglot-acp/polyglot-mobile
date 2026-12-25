import 'dart:async';

import 'package:acp/models.dart';
import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

/// Optional mixin/interface implemented by [LifecycleHookRunner] plugins that
/// react to mainline context resets (such as completed compaction or in-thread
/// provider switches) without requiring extra wire hooks (`ADR 0008`).
abstract interface class ContextResetAwareHookRunner
    implements LifecycleHookRunner {
  /// Records already-completed compaction entry IDs observed during cold
  /// hydration so replayed updates never spuriously re-arm one-shot hooks.
  void seedSeenCompactions(String sessionId, Iterable<String> entryIds);

  /// Records already-applied provider handoff entry IDs observed during cold
  /// hydration so replayed updates never spuriously re-arm one-shot hooks.
  void seedSeenProviderHandoffs(String sessionId, Iterable<String> entryIds);

  /// Notifies the runner that a mainline compaction completed cleanly on
  /// [sessionId], allowing one-shot context hooks to re-arm once.
  void onCompactionCompleted(String sessionId, {String? compactionEntryId});

  /// Notifies the runner that [sessionId] switched to a different upstream
  /// provider in-thread, allowing one-shot context hooks to re-arm once.
  void onProviderSwitched(String sessionId, {String? handoffEntryId});

  /// Reconciles mainline completed compaction and provider handoff IDs
  /// observed in an authoritative `session.snapshot` resync frame.
  void onSnapshotResync(
    String sessionId, {
    required Iterable<String> completedCompactionIds,
    required Iterable<String> providerHandoffIds,
    required bool hasTranscript,
  });
}

/// Host-side ADR 0008 lifecycle hook coordinator for Polyglot Mobile's
/// embedded `acpd-ffi` engine.
///
/// Mirrors Desktop's `SessionHookPipeline` using shared `polyglot_core` wire
/// models: collects deduplicated `hookSubscriptions`, runs Host-direct
/// `SessionStart` / `SessionHydrate` / `SessionEnd` hooks, and evaluates
/// inbound `host.hook.invoke` (`before_prompt`, `on_permission_request`) RPCs
/// with strict timeout budgets and explicit `fail_open` / `fail_closed`
/// semantics.
final class MobileSessionHookPipeline {
  MobileSessionHookPipeline({
    List<LifecycleHookRunner> runners = const <LifecycleHookRunner>[],
    this.maxInjectedChars = defaultMaxHookInjectedChars,
  }) : _runners = List<LifecycleHookRunner>.of(runners);

  static const String _truncationMarker = '\n...[hook context truncated]';

  final List<LifecycleHookRunner> _runners;

  /// Hard character ceiling applied across injected `SessionStart` /
  /// `SessionHydrate` blocks (`ADR 0008 §3`).
  final int maxInjectedChars;

  /// Read-only view of registered hook runners.
  List<LifecycleHookRunner> get runners =>
      List<LifecycleHookRunner>.unmodifiable(_runners);

  /// Registers an additional hook runner dynamically.
  void addRunner(LifecycleHookRunner runner) {
    _runners.add(runner);
  }

  /// Removes all runners matching [id].
  void removeRunnerById(String id) {
    _runners.removeWhere((r) => r.id == id);
  }

  /// Collects deduplicated protocol-boundary hook subscriptions for enabled
  /// runners. Returns an empty list when no runner subscribes so `acpd-core`
  /// incurs zero RPC overhead on the hot path.
  List<HookSubscription> collectProtocolSubscriptions() {
    final merged = <ProtocolHookEvent, HookSubscription>{};
    for (final runner in _runners) {
      if (!runner.enabled) continue;
      for (final sub in runner.protocolSubscriptions) {
        final existing = merged[sub.event];
        if (existing == null) {
          merged[sub.event] = sub;
          continue;
        }
        final policy =
            (existing.failurePolicy == HookFailurePolicy.failClosed ||
                sub.failurePolicy == HookFailurePolicy.failClosed)
            ? HookFailurePolicy.failClosed
            : HookFailurePolicy.failOpen;
        final timeout = existing.resolvedTimeoutMs > sub.resolvedTimeoutMs
            ? existing.resolvedTimeoutMs
            : sub.resolvedTimeoutMs;
        merged[sub.event] = HookSubscription(
          event: sub.event,
          timeoutMs: timeout,
          failurePolicy: policy,
        );
      }
    }
    return List<HookSubscription>.unmodifiable(merged.values);
  }

  /// Serializes active protocol subscriptions to `session.create` /
  /// `session.hydrate` wire JSON.
  List<Map<String, Object?>> collectProtocolSubscriptionsJson() =>
      collectProtocolSubscriptions()
          .map((s) => s.toJson())
          .toList(growable: false);

  /// Runs Host-direct `SessionStart` hooks and returns bounded mutations.
  Future<SessionLifecycleHookResult> runSessionStart(
    SessionLifecycleContext context,
  ) => _runLifecycle(
    context,
    invoke: (runner, ctx) => runner.onSessionStart(ctx),
    phaseLabel: 'SessionStart',
  );

  /// Runs Host-direct `SessionHydrate` hooks and returns bounded mutations.
  Future<SessionLifecycleHookResult> runSessionHydrate(
    SessionLifecycleContext context,
  ) => _runLifecycle(
    context,
    invoke: (runner, ctx) => runner.onSessionHydrate(ctx),
    phaseLabel: 'SessionHydrate',
  );

  Future<SessionLifecycleHookResult> _runLifecycle(
    SessionLifecycleContext context, {
    required Future<SessionLifecycleHookResult?> Function(
      LifecycleHookRunner runner,
      SessionLifecycleContext ctx,
    )
    invoke,
    required String phaseLabel,
  }) async {
    final collectedBlocks = <String>[];
    final envOverrides = <String, String>{};
    var remainingChars = maxInjectedChars > 0 ? maxInjectedChars : 0;

    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      try {
        final result = await invoke(runner, context);
        if (result == null || result.isEmpty) continue;
        envOverrides.addAll(result.envOverrides);
        for (final rawBlock in result.systemPromptBlocks) {
          final block = rawBlock.trim();
          if (block.isEmpty || remainingChars <= 0) continue;
          if (block.length <= remainingChars) {
            collectedBlocks.add(block);
            remainingChars -= block.length;
          } else {
            final keep = remainingChars - _truncationMarker.length;
            if (keep > 0) {
              collectedBlocks.add(
                '${block.substring(0, keep)}$_truncationMarker',
              );
            } else {
              collectedBlocks.add(block.substring(0, remainingChars));
            }
            remainingChars = 0;
          }
        }
      } catch (error) {
        debugPrint(
          'MobileSessionHookPipeline($phaseLabel) runner "${runner.id}" '
          'failed: $error',
        );
      }
    }

    if (collectedBlocks.isEmpty && envOverrides.isEmpty) {
      return SessionLifecycleHookResult.empty;
    }
    return SessionLifecycleHookResult(
      systemPromptBlocks: List<String>.unmodifiable(collectedBlocks),
      envOverrides: Map<String, String>.unmodifiable(envOverrides),
    );
  }

  /// Evaluates an inbound `acpd-core` `host.hook.invoke` RPC sequentially and
  /// produces a deterministic `host.hook.result`.
  Future<HostHookResultPayload> evaluateProtocolHook(
    HostHookInvokePayload invoke,
  ) async {
    switch (invoke.event) {
      case ProtocolHookEvent.beforePrompt:
        return _evaluateBeforePrompt(invoke);
      case ProtocolHookEvent.onPermissionRequest:
        return _evaluatePermission(invoke);
    }
  }

  HookFailurePolicy? _runnerPolicyForEvent(
    LifecycleHookRunner runner,
    ProtocolHookEvent event,
  ) {
    HookFailurePolicy? policy;
    for (final sub in runner.protocolSubscriptions) {
      if (sub.event != event) continue;
      if (sub.failurePolicy == HookFailurePolicy.failClosed) {
        return HookFailurePolicy.failClosed;
      }
      policy ??= sub.failurePolicy;
    }
    return policy;
  }

  Future<HostHookResultPayload> _evaluateBeforePrompt(
    HostHookInvokePayload invoke,
  ) async {
    final totalBudgetMs = clampHookTimeoutMs(invoke.timeoutMs);
    final deadlineWatch = Stopwatch()..start();
    var current = invoke;
    String? mutatedPrompt;
    List<ContentBlock>? mutatedBlocks;

    final candidates =
        <({LifecycleHookRunner runner, HookFailurePolicy policy})>[];
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      final runnerPolicy = _runnerPolicyForEvent(
        runner,
        ProtocolHookEvent.beforePrompt,
      );
      if (runnerPolicy != null) {
        candidates.add((runner: runner, policy: runnerPolicy));
      }
    }

    for (var i = 0; i < candidates.length; i++) {
      final entry = candidates[i];
      final runner = entry.runner;
      final runnerPolicy = entry.policy;

      final remainingMs = totalBudgetMs - deadlineWatch.elapsedMilliseconds;
      if (remainingMs <= 0) {
        final anyRemainingFailClosed = candidates
            .skip(i)
            .any((c) => c.policy == HookFailurePolicy.failClosed);
        if (anyRemainingFailClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            error:
                'before_prompt hook pipeline timed out after ${totalBudgetMs}ms',
            reason:
                'before_prompt hook pipeline timed out after ${totalBudgetMs}ms',
          );
        }
        break;
      }

      try {
        final result = await runner
            .onProtocolHook(
              current.copyWith(timeoutMs: remainingMs.clamp(1, maxHookTimeoutMs)),
            )
            .timeout(Duration(milliseconds: remainingMs));
        if (result == null) continue;
        if (result.error != null && result.error!.trim().isNotEmpty) {
          if (runnerPolicy == HookFailurePolicy.failClosed) {
            return HostHookResultPayload(
              invocationId: invoke.invocationId,
              sessionId: invoke.sessionId,
              action: HookAction.reject,
              error: result.error,
              reason: result.reason ?? result.error,
            );
          }
          continue;
        }
        if (result.action == HookAction.reject ||
            result.action == HookAction.deny) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            reason: result.reason,
          );
        }
        if (result.prompt != null) {
          mutatedPrompt = result.prompt;
          current = current.copyWith(prompt: result.prompt);
        }
        if (result.blocks != null) {
          mutatedBlocks = result.blocks;
          current = current.copyWith(blocks: result.blocks);
        }
      } on TimeoutException {
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            error:
                'before_prompt hook "${runner.id}" timed out after ${totalBudgetMs}ms',
            reason:
                'before_prompt hook "${runner.id}" timed out after ${totalBudgetMs}ms',
          );
        }
      } catch (error) {
        debugPrint(
          'MobileSessionHookPipeline(before_prompt) runner "${runner.id}" '
          'threw: $error',
        );
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.reject,
            error: error.toString(),
          );
        }
      }
    }

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.continueAction,
      prompt: mutatedPrompt,
      blocks: mutatedBlocks,
    );
  }

  Future<HostHookResultPayload> _evaluatePermission(
    HostHookInvokePayload invoke,
  ) async {
    final totalBudgetMs = clampHookTimeoutMs(invoke.timeoutMs);
    final deadlineWatch = Stopwatch()..start();

    final candidates =
        <({LifecycleHookRunner runner, HookFailurePolicy policy})>[];
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      final runnerPolicy = _runnerPolicyForEvent(
        runner,
        ProtocolHookEvent.onPermissionRequest,
      );
      if (runnerPolicy != null) {
        candidates.add((runner: runner, policy: runnerPolicy));
      }
    }

    for (var i = 0; i < candidates.length; i++) {
      final entry = candidates[i];
      final runner = entry.runner;
      final runnerPolicy = entry.policy;

      final remainingMs = totalBudgetMs - deadlineWatch.elapsedMilliseconds;
      if (remainingMs <= 0) {
        final anyRemainingFailClosed = candidates
            .skip(i)
            .any((c) => c.policy == HookFailurePolicy.failClosed);
        if (anyRemainingFailClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.deny,
            error:
                'on_permission_request hook pipeline timed out after ${totalBudgetMs}ms',
            reason:
                'on_permission_request hook pipeline timed out after ${totalBudgetMs}ms',
          );
        }
        break;
      }

      try {
        final result = await runner
            .onProtocolHook(
              invoke.copyWith(timeoutMs: remainingMs.clamp(1, maxHookTimeoutMs)),
            )
            .timeout(Duration(milliseconds: remainingMs));
        if (result == null) continue;
        if (result.error != null && result.error!.trim().isNotEmpty) {
          if (runnerPolicy == HookFailurePolicy.failClosed) {
            return HostHookResultPayload(
              invocationId: invoke.invocationId,
              sessionId: invoke.sessionId,
              action: HookAction.deny,
              error: result.error,
              reason: result.reason ?? result.error,
            );
          }
          continue;
        }
        if (result.action == HookAction.allow ||
            result.action == HookAction.deny ||
            result.action == HookAction.reject) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: result.action == HookAction.reject
                ? HookAction.deny
                : result.action,
            permissionOptionId: result.permissionOptionId,
            reason: result.reason,
          );
        }
      } on TimeoutException {
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.deny,
            error:
                'on_permission_request hook "${runner.id}" timed out after ${totalBudgetMs}ms',
            reason:
                'on_permission_request hook "${runner.id}" timed out after ${totalBudgetMs}ms',
          );
        }
      } catch (error) {
        debugPrint(
          'MobileSessionHookPipeline(on_permission_request) runner '
          '"${runner.id}" threw: $error',
        );
        if (runnerPolicy == HookFailurePolicy.failClosed) {
          return HostHookResultPayload(
            invocationId: invoke.invocationId,
            sessionId: invoke.sessionId,
            action: HookAction.deny,
            error: error.toString(),
          );
        }
      }
    }

    return HostHookResultPayload(
      invocationId: invoke.invocationId,
      sessionId: invoke.sessionId,
      action: HookAction.ask,
    );
  }

  /// Seeds already-completed compaction entry IDs for [sessionId] during cold
  /// hydration so replayed updates never spuriously re-arm one-shot hooks.
  void seedSeenCompactions(String sessionId, Iterable<String> entryIds) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (runner is ContextResetAwareHookRunner) {
        runner.seedSeenCompactions(cleanId, entryIds);
      }
    }
  }

  /// Seeds already-applied provider handoff entry IDs for [sessionId] during
  /// cold hydration so replayed updates never spuriously re-arm one-shot hooks.
  void seedSeenProviderHandoffs(String sessionId, Iterable<String> entryIds) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (runner is ContextResetAwareHookRunner) {
        runner.seedSeenProviderHandoffs(cleanId, entryIds);
      }
    }
  }

  /// Notifies context-reset-aware runners that a mainline compaction completed
  /// cleanly on [sessionId].
  void notifyCompactionCompleted(
    String sessionId, {
    String? compactionEntryId,
  }) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      if (runner is ContextResetAwareHookRunner) {
        runner.onCompactionCompleted(
          cleanId,
          compactionEntryId: compactionEntryId,
        );
      }
    }
  }

  /// Notifies context-reset-aware runners that [sessionId] switched upstream
  /// provider in-thread.
  void notifyProviderSwitched(String sessionId, {String? handoffEntryId}) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      if (runner is ContextResetAwareHookRunner) {
        runner.onProviderSwitched(cleanId, handoffEntryId: handoffEntryId);
      }
    }
  }

  /// Reconciles mainline reset entries from an authoritative `session.snapshot`
  /// resync so missed compaction or provider handoff deltas still re-arm once.
  void notifySnapshotResync(
    String sessionId, {
    required Iterable<String> completedCompactionIds,
    required Iterable<String> providerHandoffIds,
    required bool hasTranscript,
  }) {
    final cleanId = sessionId.trim();
    if (cleanId.isEmpty) return;
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      if (runner is ContextResetAwareHookRunner) {
        runner.onSnapshotResync(
          cleanId,
          completedCompactionIds: completedCompactionIds,
          providerHandoffIds: providerHandoffIds,
          hasTranscript: hasTranscript,
        );
      }
    }
  }

  /// Dispatches async `SessionEnd` observers on session close/deletion.
  Future<void> runSessionEnd(SessionEndHookContext context) async {
    for (final runner in List<LifecycleHookRunner>.of(_runners)) {
      if (!runner.enabled) continue;
      try {
        await runner.onSessionEnd(context);
      } catch (error) {
        debugPrint(
          'MobileSessionHookPipeline(SessionEnd) runner "${runner.id}" '
          'failed: $error',
        );
      }
    }
  }

  /// Formats injected blocks into the canonical ADR 0008 delimited context
  /// envelope.
  static String formatContextEnvelope(List<String> blocks) {
    final nonEmpty = blocks
        .map((b) => b.trim())
        .where((b) => b.isNotEmpty)
        .toList(growable: false);
    if (nonEmpty.isEmpty) return '';
    return '<polyglot_session_context>\n'
        '${nonEmpty.join('\n\n')}\n'
        '</polyglot_session_context>';
  }
}
