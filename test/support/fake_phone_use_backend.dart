import 'dart:convert';

import 'package:polyglot_mobile/state/phone_use_service.dart';

/// Shared boundary fake for [PhoneUseBackend].
final class FakePhoneUseBackend implements PhoneUseBackend {
  FakePhoneUseBackend({PhoneUseStatus? status})
    : status =
          status ??
          const PhoneUseStatus(
            accessibilityEnabled: true,
            serviceConnected: true,
            sdkInt: 35,
            supportsScreenshot: true,
            screenWidthPx: 1264,
            screenHeightPx: 2780,
            density: 3.0,
            foregroundPackage: 'com.example.notes',
            foregroundClass: 'com.example.notes.MainActivity',
          );

  PhoneUseStatus status;
  void Function(String reason)? _emergencyHandler;
  bool overlayShown = false;
  final List<String> calls = <String>[];
  final List<Map<String, Object?>> clickArgs = <Map<String, Object?>>[];
  final List<Map<String, Object?>> typeArgs = <Map<String, Object?>>[];
  final List<Map<String, Object?>> waitArgs = <Map<String, Object?>>[];
  void Function(int callIndex)? onClickHook;
  void Function(String packageName)? onOpenAppHook;
  Map<String, Object?>? uiTreeResponseOverride;
  Map<String, Object?>? typeTextResponseOverride;

  @override
  String get backendId => 'fake-android-a11y';

  @override
  void setEmergencyStopHandler(void Function(String reason)? handler) {
    _emergencyHandler = handler;
  }

  void simulateOverlayStop(String reason) {
    status = PhoneUseStatus(
      accessibilityEnabled: status.accessibilityEnabled,
      serviceConnected: status.serviceConnected,
      sdkInt: status.sdkInt,
      supportsScreenshot: status.supportsScreenshot,
      screenWidthPx: status.screenWidthPx,
      screenHeightPx: status.screenHeightPx,
      density: status.density,
      foregroundPackage: status.foregroundPackage,
      foregroundClass: status.foregroundClass,
      emergencyStopped: true,
      emergencyStopReason: reason,
    );
    _emergencyHandler?.call(reason);
  }

  @override
  Future<PhoneUseStatus> getStatus() async => status;

  @override
  Future<Map<String, Object?>> inspectUiTree({
    int maxNodes = 160,
    int maxDepth = 18,
  }) async {
    calls.add('inspectUiTree');
    if (uiTreeResponseOverride != null) {
      return Map<String, Object?>.of(uiTreeResponseOverride!);
    }
    return <String, Object?>{
      'ok': true,
      'foregroundPackage': status.foregroundPackage,
      'foregroundClass': status.foregroundClass,
      'nodeCount': 1,
      'nodes': <Map<String, Object?>>[
        <String, Object?>{
          'id': 'e1',
          'text': 'Hello Note',
          'clickable': true,
          'center': <int>[200, 400],
        },
      ],
    };
  }

  @override
  Future<Map<String, Object?>> takeScreenshot({
    int maxWidth = 720,
    int quality = 75,
  }) async {
    calls.add('takeScreenshot');
    return <String, Object?>{
      'ok': true,
      'mimeType': 'image/jpeg',
      'base64': base64Encode(const <int>[0xFF, 0xD8, 0xFF, 0xD9]),
      'bytes': 4,
      'width': 720,
      'height': 1584,
      'foregroundPackage': status.foregroundPackage,
      'foregroundClass': status.foregroundClass,
    };
  }

  @override
  Future<Map<String, Object?>> click({
    String? elementId,
    String? viewId,
    String? text,
    String? desc,
    String? contains,
    int index = 0,
    int? x,
    int? y,
    double? normX,
    double? normY,
    bool longPress = false,
  }) async {
    final callIndex = clickArgs.length;
    clickArgs.add(<String, Object?>{
      'elementId': elementId,
      'viewId': viewId,
      'text': text,
      'desc': desc,
      'contains': contains,
      'index': index,
      'x': x,
      'y': y,
      'normX': normX,
      'normY': normY,
      'longPress': longPress,
    });
    calls.add(
      'click:${elementId ?? viewId ?? text ?? desc ?? contains ?? (normX != null ? "norm:$normX,$normY" : "$x,$y")}',
    );
    onClickHook?.call(callIndex);
    return <String, Object?>{
      'ok': true,
      'method': 'accessibility_click',
      'resolvedId': ?viewId,
    };
  }

  @override
  Future<Map<String, Object?>> swipe({
    int? fromX,
    int? fromY,
    int? toX,
    int? toY,
    String? direction,
    int durationMs = 320,
  }) async {
    calls.add('swipe:${direction ?? "coords"}');
    return <String, Object?>{'ok': true};
  }

  @override
  Future<Map<String, Object?>> typeText({
    required String text,
    String? elementId,
    String? viewId,
    String? targetText,
    String? desc,
    String? contains,
    int index = 0,
    bool clearFirst = false,
    bool submit = false,
  }) async {
    typeArgs.add(<String, Object?>{
      'text': text,
      'elementId': elementId,
      'viewId': viewId,
      'targetText': targetText,
      'desc': desc,
      'contains': contains,
      'index': index,
      'clearFirst': clearFirst,
      'submit': submit,
    });
    calls.add('typeText:${text.length}${submit ? "+submit" : ""}');
    if (typeTextResponseOverride != null) {
      return Map<String, Object?>.of(typeTextResponseOverride!);
    }
    return <String, Object?>{
      'ok': true,
      'charactersWritten': text.length,
      if (submit) 'submitted': true,
    };
  }

  @override
  Future<Map<String, Object?>> waitForWindow({
    String? targetPackage,
    String? waitForChangeFrom,
    int timeoutMs = 3000,
    int settleMs = 250,
  }) async {
    waitArgs.add(<String, Object?>{
      'targetPackage': targetPackage,
      'waitForChangeFrom': waitForChangeFrom,
      'timeoutMs': timeoutMs,
      'settleMs': settleMs,
    });
    calls.add('waitForWindow:${targetPackage ?? waitForChangeFrom ?? "settle"}');
    final matched =
        targetPackage == null || status.foregroundPackage == targetPackage;
    return <String, Object?>{
      'ok': true,
      'matched': matched,
      'elapsedMs': 42,
      'foregroundPackage': status.foregroundPackage,
      'foregroundClass': status.foregroundClass,
    };
  }

  @override
  Future<Map<String, Object?>> globalAction(String action) async {
    calls.add('key:$action');
    return <String, Object?>{'ok': true, 'action': action};
  }

  @override
  Future<Map<String, Object?>> listApps({String? query, int limit = 60}) async {
    calls.add('listApps');
    return <String, Object?>{
      'ok': true,
      'apps': <Map<String, Object?>>[
        <String, Object?>{
          'packageName': 'com.eg.android.AlipayGphone',
          'label': 'Alipay',
        },
        <String, Object?>{
          'packageName': 'com.coloros.calculator',
          'label': 'Calculator',
        },
        <String, Object?>{
          'packageName': 'com.example.notes',
          'label': 'Notes',
        },
      ],
    };
  }

  @override
  Future<Map<String, Object?>> openApp({
    String? packageName,
    String? appName,
  }) async {
    final resolvedPkg =
        packageName ??
        (appName?.toLowerCase() == 'calculator'
            ? 'com.coloros.calculator'
            : 'com.example.notes');
    calls.add('openApp:$resolvedPkg');
    if (onOpenAppHook != null) {
      onOpenAppHook!(resolvedPkg);
    } else {
      status = PhoneUseStatus(
        accessibilityEnabled: status.accessibilityEnabled,
        serviceConnected: status.serviceConnected,
        sdkInt: status.sdkInt,
        supportsScreenshot: status.supportsScreenshot,
        screenWidthPx: status.screenWidthPx,
        screenHeightPx: status.screenHeightPx,
        density: status.density,
        foregroundPackage: resolvedPkg,
        foregroundClass: '$resolvedPkg.MainActivity',
        emergencyStopped: status.emergencyStopped,
        emergencyStopReason: status.emergencyStopReason,
      );
    }
    return <String, Object?>{'ok': true, 'packageName': resolvedPkg};
  }

  @override
  Future<void> showOverlay({
    String label = 'PU Active',
    int autoHideMs = 14000,
  }) async {
    overlayShown = true;
  }

  @override
  Future<void> hideOverlay() async {
    overlayShown = false;
  }

  @override
  Future<void> triggerEmergencyStop(String reason) async {
    status = PhoneUseStatus(
      accessibilityEnabled: status.accessibilityEnabled,
      serviceConnected: status.serviceConnected,
      sdkInt: status.sdkInt,
      supportsScreenshot: status.supportsScreenshot,
      foregroundPackage: status.foregroundPackage,
      foregroundClass: status.foregroundClass,
      emergencyStopped: true,
      emergencyStopReason: reason,
    );
  }

  @override
  Future<void> resetEmergencyStop() async {
    status = PhoneUseStatus(
      accessibilityEnabled: status.accessibilityEnabled,
      serviceConnected: status.serviceConnected,
      sdkInt: status.sdkInt,
      supportsScreenshot: status.supportsScreenshot,
      foregroundPackage: status.foregroundPackage,
      foregroundClass: status.foregroundClass,
      emergencyStopped: false,
    );
  }

  @override
  Future<bool> openAccessibilitySettings() async => true;

  @override
  Future<bool> openAppDetailsSettings() async => true;
}
