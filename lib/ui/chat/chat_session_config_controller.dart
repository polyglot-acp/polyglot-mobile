import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:polyglot_core/polyglot_core.dart';

import '../../state/pda_controller.dart';
import '../widgets/chat_settings_constellation_overlay.dart';

/// Resolved session config options grouped by UI role (`model`, `effort`,
/// `mode`, bypass flag, and remaining advanced options).
typedef ChatResolvedSettingsConfig = ({
  HubRemoteConfigOption? modelOption,
  HubRemoteConfigOption? effortOption,
  HubRemoteConfigOption? modeOption,
  bool isBypassPermissions,
  List<HubRemoteConfigOption> extraConfigOptions,
});

typedef _DeferredConfigWrite = ({
  Timer timer,
  Completer<void> completer,
  HubRemoteConfigOption opt,
  String value,
});

/// Owns optimistic config overrides and deferred config-write flushing for a
/// mounted chat session so config toggles (`PERMISSIONS`, `EFFORT`, `MODEL`)
/// animate at 120Hz without rebuilding the chat timeline.
final class ChatSessionConfigController {
  ChatSessionConfigController({
    required this._controller,
    required this._nodeId,
    required this._sessionId,
  });

  static const String bypassPermissionsValue = 'bypass-permissions';

  PdaController _controller;
  String _nodeId;
  String _sessionId;
  bool _disposed = false;

  final ValueNotifier<Map<String, String>> _optimisticConfigNotifier =
      ValueNotifier<Map<String, String>>(const <String, String>{});
  final Map<String, _DeferredConfigWrite> _deferredConfigTimers =
      <String, _DeferredConfigWrite>{};

  ValueListenable<Map<String, String>> get optimisticConfigListenable =>
      _optimisticConfigNotifier;

  static bool isModelOption(HubRemoteConfigOption opt) =>
      opt.category == 'model' || opt.id == 'model';

  static bool isThoughtOption(HubRemoteConfigOption opt) {
    final id = opt.id.toLowerCase();
    return opt.category == 'thought_level' ||
        id.contains('thought') ||
        id.contains('reason') ||
        id.contains('effort');
  }

  static bool isModeOption(HubRemoteConfigOption opt) {
    if (isModelOption(opt)) return false;
    final id = opt.id.toLowerCase();
    return opt.category == 'mode' ||
        id == 'mode' ||
        id == 'permission_mode' ||
        id.contains('permission');
  }

  static int _optionSortRank(HubRemoteConfigOption opt) {
    if (isModelOption(opt)) return 0;
    if (isThoughtOption(opt)) return 1;
    if (isModeOption(opt)) return 2;
    return 3;
  }

  void _setOptimisticOverrides(Map<String, String> value) {
    if (_disposed || _optimisticConfigNotifier.value == value) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed) return;
        if (_optimisticConfigNotifier.value != value) {
          _optimisticConfigNotifier.value = value;
        }
      });
      return;
    }
    _optimisticConfigNotifier.value = value;
  }

  void clearOptimisticOverrides() =>
      _setOptimisticOverrides(const <String, String>{});

  List<HubRemoteConfigOption> effectiveConfigOptions(
    RemoteSessionMirror? mirror,
  ) {
    final overrides = _optimisticConfigNotifier.value;
    final mirrorOpts = mirror?.configOptions ?? const <HubRemoteConfigOption>[];
    final agentId = mirror?.header?.agentId.trim() ?? '';
    final raw = mirrorOpts.isNotEmpty
        ? mirrorOpts
        : (agentId.isNotEmpty
              ? _controller.cachedConfigOptionsForAgent(_nodeId, agentId)
              : const <HubRemoteConfigOption>[]);
    final headerIsBypass =
        mirror?.header?.currentModeId == bypassPermissionsValue;
    final result = <HubRemoteConfigOption>[];
    var hasMode = false;

    for (final opt in raw) {
      final optimistic = overrides[opt.id];
      if (isModeOption(opt)) {
        hasMode = true;
        final hasBypassChoice = opt.options.any(
          (c) => c.value == bypassPermissionsValue,
        );
        final choices = hasBypassChoice
            ? opt.options
            : <HubRemoteConfigChoice>[
                ...opt.options,
                const HubRemoteConfigChoice(
                  value: bypassPermissionsValue,
                  name: 'Bypass Permissions',
                  description:
                      'Auto-approve all permission requests in this session',
                ),
              ];
        final effectiveValue =
            optimistic ??
            (headerIsBypass ? bypassPermissionsValue : opt.currentValue);
        result.add(
          HubRemoteConfigOption(
            id: opt.id,
            name: opt.name,
            category: opt.category ?? 'mode',
            description: opt.description,
            currentValue: effectiveValue,
            options: choices,
          ),
        );
      } else {
        result.add(
          optimistic != null && optimistic != opt.currentValue
              ? HubRemoteConfigOption(
                  id: opt.id,
                  name: opt.name,
                  category: opt.category,
                  description: opt.description,
                  currentValue: optimistic,
                  options: opt.options,
                )
              : opt,
        );
      }
    }

    if (!hasMode) {
      final modeValue =
          overrides['mode'] ??
          (headerIsBypass ? bypassPermissionsValue : 'default');
      result.add(
        HubRemoteConfigOption(
          id: 'mode',
          name: 'Permission',
          category: 'mode',
          currentValue: modeValue,
          options: const <HubRemoteConfigChoice>[
            HubRemoteConfigChoice(
              value: 'default',
              name: 'Ask Permissions',
              description: 'Prompt before risky tool calls',
            ),
            HubRemoteConfigChoice(
              value: bypassPermissionsValue,
              name: 'Bypass Permissions',
              description:
                  'Auto-approve all permission requests in this session',
            ),
          ],
        ),
      );
    }

    result.sort((a, b) => _optionSortRank(a).compareTo(_optionSortRank(b)));
    return result;
  }

  ChatResolvedSettingsConfig resolveSettingsConfig(
    RemoteSessionMirror? mirror,
  ) {
    final effectiveOptions = effectiveConfigOptions(mirror);
    final modelOption = effectiveOptions.where(isModelOption).firstOrNull;
    final effortOption = effectiveOptions.where(isThoughtOption).firstOrNull;
    final modeOption = effectiveOptions.where(isModeOption).firstOrNull;
    final isBypassPermissions =
        modeOption?.currentValue == bypassPermissionsValue;
    final extraConfigOptions = effectiveOptions
        .where(
          (opt) =>
              !isModelOption(opt) &&
              !isThoughtOption(opt) &&
              !isModeOption(opt),
        )
        .toList(growable: false);
    return (
      modelOption: modelOption,
      effortOption: effortOption,
      modeOption: modeOption,
      isBypassPermissions: isBypassPermissions,
      extraConfigOptions: extraConfigOptions,
    );
  }

  String? buildSettingsPreviewSummary(
    RemoteSessionMirror? mirror, {
    required String? fallbackSpeakerLabel,
  }) {
    final config = resolveSettingsConfig(mirror);
    final effortOption = config.effortOption;
    final effortChoices =
        ChatSettingsConstellationOverlay.allowedEffortChoices(effortOption);
    String? effortSummary;
    if (effortOption != null && effortChoices.isNotEmpty) {
      final activeChoice = effortChoices
          .where((c) => c.value == effortOption.currentValue)
          .firstOrNull;
      effortSummary = (activeChoice?.name.trim().isNotEmpty ?? false)
          ? activeChoice!.name.trim()
          : effortChoices.first.name.trim();
    }
    final parts = <String>[
      if (fallbackSpeakerLabel != null && fallbackSpeakerLabel.isNotEmpty)
        fallbackSpeakerLabel,
      if (effortSummary != null && effortSummary.isNotEmpty) effortSummary,
      if (config.isBypassPermissions) 'Bypass',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  bool isSessionBypassPermissions(RemoteSessionMirror? mirror) =>
      resolveSettingsConfig(mirror).isBypassPermissions;

  Future<void> applyConfigOption(
    HubRemoteConfigOption opt,
    String value, {
    Duration deferDispatch = Duration.zero,
    bool disableAnimations = false,
    void Function(String message)? onError,
  }) async {
    _setOptimisticOverrides(
      Map<String, String>.unmodifiable(<String, String>{
        ..._optimisticConfigNotifier.value,
        opt.id: value,
      }),
    );
    final superseded = _deferredConfigTimers.remove(opt.id);
    if (superseded != null) {
      superseded.timer.cancel();
      if (!superseded.completer.isCompleted) {
        superseded.completer.complete();
      }
    }
    if (deferDispatch > Duration.zero && !_disposed && !disableAnimations) {
      final completer = Completer<void>();
      final timer = Timer(deferDispatch, () {
        _deferredConfigTimers.remove(opt.id);
        if (_disposed) {
          if (!completer.isCompleted) completer.complete();
          return;
        }
        unawaited(
          _dispatchConfigOption(opt, value, onError: onError).whenComplete(() {
            if (!completer.isCompleted) completer.complete();
          }),
        );
      });
      _deferredConfigTimers[opt.id] = (
        timer: timer,
        completer: completer,
        opt: opt,
        value: value,
      );
      return completer.future;
    }
    await _dispatchConfigOption(opt, value, onError: onError);
  }

  Future<void> _dispatchConfigOption(
    HubRemoteConfigOption opt,
    String value, {
    void Function(String message)? onError,
  }) async {
    try {
      await _controller.setSessionConfig(
        nodeId: _nodeId,
        sessionId: _sessionId,
        configId: opt.id,
        value: value,
      );
    } catch (err) {
      if (!_disposed) {
        if (_optimisticConfigNotifier.value[opt.id] == value) {
          final next = Map<String, String>.of(_optimisticConfigNotifier.value)
            ..remove(opt.id);
          _setOptimisticOverrides(Map<String, String>.unmodifiable(next));
        }
        onError?.call('Failed to update ${opt.name}: $err');
      }
    }
  }

  void flushDeferredConfigWrites() {
    _flushDeferredFor(
      controller: _controller,
      nodeId: _nodeId,
      sessionId: _sessionId,
    );
  }

  void _flushDeferredFor({
    required PdaController controller,
    required String nodeId,
    required String sessionId,
  }) {
    if (_deferredConfigTimers.isEmpty) return;
    final pending = _deferredConfigTimers.values.toList(growable: false);
    _deferredConfigTimers.clear();
    for (final entry in pending) {
      entry.timer.cancel();
      if (!entry.completer.isCompleted) {
        entry.completer.complete();
      }
      unawaited(
        controller
            .setSessionConfig(
              nodeId: nodeId,
              sessionId: sessionId,
              configId: entry.opt.id,
              value: entry.value,
            )
            .catchError((_) {}),
      );
    }
  }

  void resetForSessionSwitch({
    required String nodeId,
    required String sessionId,
    PdaController? controller,
  }) {
    _flushDeferredFor(
      controller: _controller,
      nodeId: _nodeId,
      sessionId: _sessionId,
    );
    if (controller != null) {
      _controller = controller;
    }
    _nodeId = nodeId;
    _sessionId = sessionId;
    clearOptimisticOverrides();
  }

  void dispose() {
    flushDeferredConfigWrites();
    _disposed = true;
    _optimisticConfigNotifier.dispose();
  }
}
